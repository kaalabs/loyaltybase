import Combine
import Foundation
import LoyaltyBaseCore
import OSLog
import UIKit

private let syncLogger = Logger(subsystem: "app.loyaltybase.LoyaltyBaseClient", category: "Sync")

enum WalletSyncStatus: Equatable {
    case unpaired
    case connectingTailscale
    case tailscaleLoginRequired(URL?)
    case syncing
    case online(lastSynced: Date?)
    case offline(lastSynced: Date?, reason: String?)
    case deviceRevoked
    case serverMismatch
}

@MainActor
final class SyncEngine: ObservableObject {
    @Published private(set) var cards: [CardSyncDTO] = []
    @Published private(set) var status: WalletSyncStatus = .unpaired
    @Published var pendingPairingURI: PairingURI?
    @Published var pairingErrorMessage: String?

    let cache: OfflineCardCache
    let connectionStore: ClientConnectionStore
    let tailscaleManager: TailscaleSessionManager

    private let directTransport = DirectURLSessionTransport()
    private var sseTask: Task<Void, Never>?
    private var syncTask: Task<Void, Never>?
    private var claimTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()
    private var isActiveInForeground = false

    init(
        cache: OfflineCardCache = OfflineCardCache(),
        connectionStore: ClientConnectionStore = ClientConnectionStore(),
        tailscaleManager: TailscaleSessionManager = TailscaleSessionManager()
    ) {
        self.cache = cache
        self.connectionStore = connectionStore
        self.tailscaleManager = tailscaleManager
        self.cards = cache.snapshot.cards

        if connectionStore.profile == nil {
            self.status = .unpaired
        } else {
            self.status = .offline(lastSynced: cache.snapshot.lastSyncedAt, reason: nil)
        }

        tailscaleManager.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] tsState in
                self?.handleTailscaleStateChange(tsState)
            }
            .store(in: &cancellables)
    }

    func imageData(for card: CardSyncDTO) -> Data? {
        cache.imageData(for: card)
    }

    func handleScenePhaseActive() {
        isActiveInForeground = true
        guard connectionStore.profile != nil || pendingPairingURI != nil else {
            if status != .deviceRevoked {
                status = .unpaired
            }
            return
        }
        startTransportAndSync()
    }

    func handleScenePhaseBackground() {
        isActiveInForeground = false
        sseTask?.cancel()
        sseTask = nil
        syncTask?.cancel()
        syncTask = nil
        claimTask?.cancel()
        claimTask = nil

        if !connectionStore.useSystemTailscaleVPN {
            Task {
                await tailscaleManager.stop()
            }
        }
    }

    func startTransportAndSync() {
        if connectionStore.useSystemTailscaleVPN {
            if let uri = pendingPairingURI {
                triggerClaimPairing(uri: uri)
            } else if connectionStore.profile != nil {
                triggerSyncAndSSE()
            }
            return
        }

        let controlURL = pendingPairingURI?.controlURL?.absoluteString ?? connectionStore.effectiveControlURL
        if tailscaleManager.isRunning(forControlURL: controlURL) {
            if let uri = pendingPairingURI {
                triggerClaimPairing(uri: uri)
            } else if connectionStore.profile != nil {
                triggerSyncAndSSE()
            }
            return
        }

        let authKey = (try? ClientKeychain.tailscaleAuthKeyStore.readToken())
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }

        Task {
            await tailscaleManager.start(controlURL: controlURL, authKey: authKey)
        }
    }

    func beginPairing(with uri: PairingURI) {
        pairingErrorMessage = nil
        pendingPairingURI = uri
        if let control = uri.controlURL {
            connectionStore.customControlURL = control.absoluteString
        }
        startTransportAndSync()
    }

    func cancelPendingPairing() {
        claimTask?.cancel()
        claimTask = nil
        pendingPairingURI = nil
        pairingErrorMessage = nil
        status = connectionStore.profile == nil
            ? .unpaired
            : .offline(lastSynced: cache.snapshot.lastSyncedAt, reason: nil)
    }

    func syncNow() async {
        guard let profile = connectionStore.profile,
              let token = connectionStore.readDeviceToken() else {
            status = .unpaired
            return
        }

        let transport: any ServerTransport
        do {
            transport = try activeTransport()
        } catch TransportError.tailscaleLoginRequired(let url) {
            status = .tailscaleLoginRequired(url)
            return
        } catch {
            status = .offline(lastSynced: cache.snapshot.lastSyncedAt, reason: error.localizedDescription)
            return
        }

        status = .syncing

        do {
            // 1. Verify server info & fingerprint match.
            let infoURL = profile.serverURL.appending(path: "api/v1/info")
            let (infoData, infoHTTP) = try await performAuthenticatedGET(url: infoURL, token: token, transport: transport)
            if infoHTTP.statusCode == 401 {
                handleDeviceRevoked()
                return
            }
            guard infoHTTP.statusCode == 200 else {
                status = .offline(lastSynced: cache.snapshot.lastSyncedAt, reason: "Server returned HTTP \(infoHTTP.statusCode)")
                return
            }
            let info = try SyncJSONCoding.makeDecoder().decode(ServerInfoDTO.self, from: infoData)
            guard info.serverID == profile.serverID else {
                status = .serverMismatch
                return
            }

            // 2. Fetch delta changes since localRevision (or full snapshot if serverID wasn't cached yet).
            let sinceRevision: Int64 = (cache.snapshot.serverID == profile.serverID) ? cache.snapshot.localRevision : 0
            var components = URLComponents(url: profile.serverURL.appending(path: "api/v1/changes"), resolvingAgainstBaseURL: false)!
            components.queryItems = [URLQueryItem(name: "since", value: String(sinceRevision))]
            let (changesData, changesHTTP) = try await performAuthenticatedGET(url: components.url!, token: token, transport: transport)
            if changesHTTP.statusCode == 401 {
                handleDeviceRevoked()
                return
            }
            guard changesHTTP.statusCode == 200 else {
                status = .offline(lastSynced: cache.snapshot.lastSyncedAt, reason: "Sync failed (HTTP \(changesHTTP.statusCode))")
                return
            }
            let changes = try SyncJSONCoding.makeDecoder().decode(ChangesResponseDTO.self, from: changesData)

            // 3. Download any missing card images by content-addressed SHA-256.
            var downloadedImages: [(sha256: String, ext: String, data: Data)] = []
            var requestedHashes = Set<String>()
            for card in changes.upserted {
                let hash = card.imageSha256.lowercased()
                guard !hash.isEmpty,
                      !cache.hasVerifiedImage(sha256: hash, ext: card.imageExtension),
                      requestedHashes.insert(hash).inserted else {
                    continue
                }
                let imgURL = profile.serverURL.appending(path: "api/v1/images/\(hash)")
                let (imgData, imgHTTP) = try await performAuthenticatedGET(url: imgURL, token: token, transport: transport)
                if imgHTTP.statusCode == 401 {
                    handleDeviceRevoked()
                    return
                }
                if imgHTTP.statusCode == 200 {
                    downloadedImages.append((sha256: hash, ext: card.imageExtension, data: imgData))
                }
            }

            // 4. Commit atomically to offline cache & refresh published card list.
            try cache.apply(changes: changes, downloadedImages: downloadedImages)
            cards = cache.snapshot.cards
            status = .online(lastSynced: cache.snapshot.lastSyncedAt)
        } catch {
            status = .offline(lastSynced: cache.snapshot.lastSyncedAt, reason: "Mac server unreachable")
        }
    }

    func unpairAndClearCache() async {
        clearLocalStateAndCredentials(newStatus: .unpaired)
    }

    private func handleDeviceRevoked() {
        syncLogger.warning("Device access revoked by Mac server — clearing local card database and pairing credentials")
        clearLocalStateAndCredentials(newStatus: .deviceRevoked)
    }

    private func clearLocalStateAndCredentials(newStatus: WalletSyncStatus) {
        sseTask?.cancel()
        sseTask = nil
        syncTask?.cancel()
        syncTask = nil
        claimTask?.cancel()
        claimTask = nil
        pendingPairingURI = nil
        pairingErrorMessage = nil
        connectionStore.clearPairing()
        cache.clearAll()
        cards = []
        status = newStatus
    }

    private func handleTailscaleStateChange(_ tsState: EmbeddedTailscaleState) {
        guard !connectionStore.useSystemTailscaleVPN else { return }
        switch tsState {
        case .stopped:
            if connectionStore.profile != nil {
                status = .offline(lastSynced: cache.snapshot.lastSyncedAt, reason: nil)
            } else if status != .deviceRevoked {
                status = .unpaired
            }
        case .starting:
            status = .connectingTailscale
        case let .needsLogin(url):
            status = .tailscaleLoginRequired(url)
        case .running:
            if let uri = pendingPairingURI {
                triggerClaimPairing(uri: uri)
            } else if connectionStore.profile != nil, isActiveInForeground {
                triggerSyncAndSSE()
            }
        case let .failed(message):
            if connectionStore.profile != nil {
                status = .offline(lastSynced: cache.snapshot.lastSyncedAt, reason: message)
            } else {
                pairingErrorMessage = message
            }
        }
    }

    private func triggerClaimPairing(uri: PairingURI) {
        claimTask?.cancel()
        claimTask = Task { [weak self] in
            await self?.claimPairing(uri: uri)
        }
    }

    private func claimPairing(uri: PairingURI) async {
        let transport: any ServerTransport
        do {
            transport = try activeTransport()
        } catch {
            return
        }

        status = .syncing
        pairingErrorMessage = nil

        let maxAttempts = 4
        var lastTransportError: Error?

        for attempt in 1...maxAttempts {
            if Task.isCancelled { return }
            do {
                syncLogger.info("Claiming pairing code from \(uri.serverURL.absoluteString, privacy: .public) (attempt \(attempt)/\(maxAttempts))")
                var request = URLRequest(url: uri.serverURL.appending(path: "api/v1/pair/claim"))
                request.httpMethod = "POST"
                request.timeoutInterval = 20
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                let platform = UIDevice.current.userInterfaceIdiom == .pad ? "ipados" : "ios"
                let payload = PairClaimRequestDTO(
                    code: uri.code,
                    deviceName: UIDevice.current.name,
                    platform: platform
                )
                request.httpBody = try SyncJSONCoding.makeEncoder().encode(payload)

                let (data, response) = try await transport.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    pairingErrorMessage = "Unexpected response from Mac server."
                    pendingPairingURI = nil
                    status = connectionStore.profile == nil ? .unpaired : .offline(lastSynced: cache.snapshot.lastSyncedAt, reason: nil)
                    return
                }
                guard http.statusCode == 200 else {
                    syncLogger.error("Pairing claim rejected with HTTP \(http.statusCode)")
                    pairingErrorMessage = "Pairing failed (HTTP \(http.statusCode)). Generate a fresh QR code on your Mac and try again."
                    pendingPairingURI = nil
                    status = connectionStore.profile == nil ? .unpaired : .offline(lastSynced: cache.snapshot.lastSyncedAt, reason: nil)
                    return
                }

                let claimed = try SyncJSONCoding.makeDecoder().decode(PairClaimResponseDTO.self, from: data)
                guard claimed.serverID == uri.serverID else {
                    pairingErrorMessage = "Server fingerprint mismatch."
                    pendingPairingURI = nil
                    status = connectionStore.profile == nil ? .unpaired : .offline(lastSynced: cache.snapshot.lastSyncedAt, reason: nil)
                    return
                }

                try connectionStore.saveDeviceToken(claimed.deviceToken)
                if cache.snapshot.serverID != claimed.serverID {
                    cache.clearAll()
                    cards = []
                }
                connectionStore.profile = PairedServerProfile(
                    serverURL: uri.serverURL,
                    serverID: claimed.serverID,
                    deviceID: claimed.deviceID,
                    controlURL: uri.controlURL
                )
                pendingPairingURI = nil
                syncLogger.info("Pairing succeeded for device \(claimed.deviceID.uuidString, privacy: .public)")
                triggerSyncAndSSE()
                return
            } catch {
                if Task.isCancelled { return }
                lastTransportError = error
                syncLogger.warning("Pairing attempt \(attempt) failed: \(error.localizedDescription, privacy: .public)")
                if attempt < maxAttempts {
                    // tsnet's SOCKS5 dialer has a 5s connect timeout; the first WireGuard peer handshake
                    // right after Tailscale login can exceed 5s before succeeding on retry.
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                }
            }
        }

        let detail = lastTransportError?.localizedDescription ?? "Unknown error"
        pairingErrorMessage = "Could not reach Mac server over Tailscale: \(detail)"
        pendingPairingURI = nil
        status = connectionStore.profile == nil ? .unpaired : .offline(lastSynced: cache.snapshot.lastSyncedAt, reason: nil)
    }

    private func triggerSyncAndSSE() {
        syncTask?.cancel()
        syncTask = Task {
            await syncNow()
        }
        startSSEListener()
    }

    private func startSSEListener() {
        sseTask?.cancel()
        guard let profile = connectionStore.profile,
              let token = connectionStore.readDeviceToken() else {
            return
        }
        sseTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled && self.isActiveInForeground {
                do {
                    let transport = try self.activeTransport()
                    var request = URLRequest(url: profile.serverURL.appending(path: "api/v1/events"))
                    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    let (bytes, response) = try await transport.bytes(for: request)
                    guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                        if let http = response as? HTTPURLResponse, http.statusCode == 401 {
                            self.handleDeviceRevoked()
                            return
                        }
                        try await Task.sleep(nanoseconds: 5_000_000_000)
                        continue
                    }

                    var currentEvent: String?
                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        if line.hasPrefix("event: ") {
                            currentEvent = String(line.dropFirst("event: ".count))
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            if currentEvent == "revoked" {
                                self.handleDeviceRevoked()
                                return
                            }
                        } else if line.hasPrefix("data: "), let eventName = currentEvent {
                            currentEvent = nil
                            if eventName == "revision" {
                                let json = String(line.dropFirst("data: ".count))
                                if let ev = try? SyncJSONCoding.makeDecoder().decode(RevisionEventDTO.self, from: Data(json.utf8)),
                                   ev.revision > self.cache.snapshot.localRevision {
                                    await self.syncNow()
                                }
                            }
                        } else if line.isEmpty {
                            currentEvent = nil
                        }
                    }
                } catch {
                    if Task.isCancelled { break }
                }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    private func activeTransport() throws -> any ServerTransport {
        if connectionStore.useSystemTailscaleVPN {
            return directTransport
        }
        return try tailscaleManager.makeTransport()
    }

    private func performAuthenticatedGET(
        url: URL,
        token: String,
        transport: any ServerTransport
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await transport.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, http)
    }
}
