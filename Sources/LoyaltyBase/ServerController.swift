#if RemoteAccess
import AppKit
import Combine
import Foundation
import LoyaltyBaseCore
import LoyaltyBaseServer

enum TailscaleKeychain {
    static let service = "app.loyaltybase.LoyaltyBase"
    static let authKeyAccount = "tailscale-auth-key"

    static var store: KeychainTokenStore {
        KeychainTokenStore(service: service, account: authKeyAccount)
    }
}

enum RemoteAccessPreferences {
    private static let enabledKey = "loyaltybase.remoteAccess.enabled"
    private static let hostnameKey = "loyaltybase.remoteAccess.hostname"
    private static let controlURLKey = "loyaltybase.remoteAccess.controlURL"
    private static let menuBarExtraKey = "loyaltybase.remoteAccess.showMenuBarExtra"

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    static var hostname: String {
        get {
            let stored = UserDefaults.standard.string(forKey: hostnameKey)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return stored.isEmpty ? "loyaltybase" : stored
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            UserDefaults.standard.set(trimmed.isEmpty ? "loyaltybase" : trimmed, forKey: hostnameKey)
        }
    }

    static var controlURL: String {
        get { UserDefaults.standard.string(forKey: controlURLKey) ?? "" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: controlURLKey) }
    }

    static var hasExplicitMenuBarPreference: Bool {
        UserDefaults.standard.object(forKey: menuBarExtraKey) != nil
    }

    static var showMenuBarExtra: Bool {
        get { UserDefaults.standard.bool(forKey: menuBarExtraKey) }
        set { UserDefaults.standard.set(newValue, forKey: menuBarExtraKey) }
    }
}

struct ActivePairingDisplay: Equatable {
    var session: PairingSession
    var uri: PairingURI
    var claimedDeviceName: String?
}

@MainActor
final class ServerController: ObservableObject {
    @Published var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            RemoteAccessPreferences.isEnabled = isEnabled
            if isEnabled && !RemoteAccessPreferences.hasExplicitMenuBarPreference {
                showMenuBarExtra = true
            }
            if isEnabled {
                startServer()
            } else {
                stopServer()
            }
        }
    }

    @Published var hostname: String {
        didSet {
            guard hostname != oldValue else { return }
            RemoteAccessPreferences.hostname = hostname
        }
    }

    @Published var controlURL: String {
        didSet {
            guard controlURL != oldValue else { return }
            RemoteAccessPreferences.controlURL = controlURL
        }
    }

    @Published var showMenuBarExtra: Bool {
        didSet {
            guard showMenuBarExtra != oldValue else { return }
            RemoteAccessPreferences.showMenuBarExtra = showMenuBarExtra
        }
    }

    @Published private(set) var status: EdgeStatus = .stopped
    @Published private(set) var lastError: String?
    @Published private(set) var pairedDevices: [PairedDeviceSummaryDTO] = []
    @Published private(set) var ownerTailscaleLogin: String?
    @Published var activePairing: ActivePairingDisplay?
    @Published var pairingError: String?

    private let store: CardStore?
    private let supervisor: EdgeSupervisor?
    private var cancellables = Set<AnyCancellable>()
    private var lifecycleTask: Task<Void, Never>?
    private var terminationObserver: NSObjectProtocol?

    init(store: CardStore?) {
        self.store = store
        self.isEnabled = RemoteAccessPreferences.isEnabled
        self.hostname = RemoteAccessPreferences.hostname
        self.controlURL = RemoteAccessPreferences.controlURL
        self.showMenuBarExtra = RemoteAccessPreferences.showMenuBarExtra

        if let store {
            let supervisor = EdgeSupervisor(store: store)
            self.supervisor = supervisor
            self.ownerTailscaleLogin = try? store.ownerTailscaleLogin()
            self.pairedDevices = (try? store.pairedDevices()) ?? []

            supervisor.$status
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] newStatus in
                    guard let self else { return }
                    if self.status != newStatus {
                        self.status = newStatus
                    }
                    self.refreshStoreMetadata()
                }
                .store(in: &cancellables)

            supervisor.$lastError
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] newError in
                    guard let self, self.lastError != newError else { return }
                    self.lastError = newError
                }
                .store(in: &cancellables)

            supervisor.onDevicePaired = { [weak self] device in
                guard let self else { return }
                self.refreshPairedDevices()
                if var pairing = self.activePairing {
                    pairing.claimedDeviceName = device.name
                    self.activePairing = pairing
                }
            }

            self.terminationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.shutdownSynchronouslyForAppTermination()
                }
            }

            if isEnabled {
                startServer()
            }
        } else {
            self.supervisor = nil
        }
    }

    var canServe: Bool {
        store != nil
    }

    func startServer() {
        guard let supervisor else { return }
        let config = buildConfiguration()
        lifecycleTask?.cancel()
        lifecycleTask = Task {
            await supervisor.start(configuration: config)
        }
    }

    func stopServer() {
        guard let supervisor else { return }
        activePairing = nil
        pairingError = nil
        lifecycleTask?.cancel()
        lifecycleTask = Task {
            await supervisor.stop()
        }
    }

    func restartServer() {
        guard isEnabled else { return }
        startServer()
    }

    func shutdownSynchronouslyForAppTermination() {
        guard let supervisor else { return }
        lifecycleTask?.cancel()
        supervisor.terminateSynchronouslyForAppExit()
    }

    func beginPairing() {
        guard let supervisor else { return }
        pairingError = nil
        Task {
            do {
                let (session, uri) = try await supervisor.createPairingURI(ttl: PairingManager.defaultTTL)
                activePairing = ActivePairingDisplay(session: session, uri: uri, claimedDeviceName: nil)
            } catch {
                pairingError = "Start Remote Access and sign in to Tailscale before pairing an iOS device."
            }
        }
    }

    func cancelPairing() {
        activePairing = nil
        pairingError = nil
        guard let supervisor else { return }
        Task {
            await supervisor.pairingManager.cancelSession()
        }
    }

    func refreshPairedDevices() {
        guard let store else { return }
        let updated = (try? store.pairedDevices()) ?? []
        if pairedDevices != updated {
            pairedDevices = updated
        }
    }

    func revokeDevice(id: UUID) {
        guard let store else { return }
        do {
            try store.revokeDevice(id: id)
            refreshPairedDevices()
            if let supervisor {
                Task {
                    await supervisor.broadcaster.revokeDevice(id: id)
                }
            }
        } catch {
            lastError = "Could not revoke paired device."
        }
    }

    func signOutTailscale() async {
        guard let supervisor else { return }
        let config = buildConfiguration()
        do {
            try await supervisor.logout(configuration: config)
            try? TailscaleKeychain.store.deleteToken()
            isEnabled = false
            refreshStoreMetadata()
            lastError = nil
        } catch {
            lastError = "Could not sign out of Tailscale: \(error.localizedDescription)"
        }
    }

    private func refreshStoreMetadata() {
        guard let store else { return }
        let updatedOwner = try? store.ownerTailscaleLogin()
        if ownerTailscaleLogin != updatedOwner {
            ownerTailscaleLogin = updatedOwner
        }
        let updatedDevices = (try? store.pairedDevices()) ?? []
        if pairedDevices != updatedDevices {
            pairedDevices = updatedDevices
        }
    }

    private func buildConfiguration() -> EdgeConfiguration {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let baseDir = appSupport.appending(path: "LoyaltyBase", directoryHint: .isDirectory)
        let stateDir = baseDir.appending(path: "tailscale-state", directoryHint: .isDirectory)

        // Keep Unix domain socket path strictly under macOS's 104-byte sun_path limit.
        let preferredSocket = baseDir.appending(path: "run/edge.sock").path
        let socketPath = preferredSocket.utf8.count < 100
            ? preferredSocket
            : "/tmp/loyaltybase-\(getuid())/edge.sock"

        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.1.1"
        let authKey = (try? TailscaleKeychain.store.readToken())
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }

        let trimmedControl = controlURL.trimmingCharacters(in: .whitespacesAndNewlines)

        return EdgeConfiguration(
            hostname: hostname,
            controlURL: trimmedControl.isEmpty ? nil : trimmedControl,
            authKey: authKey,
            stateDirectory: stateDir,
            socketPath: socketPath,
            serverVersion: version,
            helperURL: resolveHelperURL()
        )
    }

    private func resolveHelperURL() -> URL {
        let bundled = EdgeSupervisor.defaultHelperURL()
        if FileManager.default.isExecutableFile(atPath: bundled.path) {
            return bundled
        }
        // Fallback for `swift run` development launches outside a packaged .app bundle.
        let devFallback = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: ".build/helpers/loyaltybase-tsnet-edge")
        if FileManager.default.isExecutableFile(atPath: devFallback.path) {
            return devFallback
        }
        return bundled
    }
}
#endif
