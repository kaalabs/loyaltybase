import Foundation
import OSLog
import TailscaleKit
import UIKit

private let tailscaleLogger = Logger(subsystem: "app.loyaltybase.LoyaltyBaseClient", category: "Tailscale")

protocol ServerTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
    func bytes(for request: URLRequest) async throws -> (URLSession.AsyncBytes, URLResponse)
}

enum TransportError: Error, LocalizedError {
    case tailscaleNotReady
    case tailscaleLoginRequired(URL)

    var errorDescription: String? {
        switch self {
        case .tailscaleNotReady:
            return "Tailscale connection is still starting."
        case .tailscaleLoginRequired:
            return "Sign in to Tailscale to connect to your Mac."
        }
    }
}

final class DirectURLSessionTransport: ServerTransport, @unchecked Sendable {
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        self.session = URLSession(configuration: config)
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }

    func bytes(for request: URLRequest) async throws -> (URLSession.AsyncBytes, URLResponse) {
        try await session.bytes(for: request)
    }
}

enum EmbeddedTailscaleState: Equatable, Sendable {
    case stopped
    case starting
    case needsLogin(URL?)
    case running
    case failed(String)
}

private actor IPNBusObserver: MessageConsumer {
    private let onNotify: @Sendable (Ipn.Notify) -> Void
    private let onError: @Sendable (any Error) -> Void

    init(
        onNotify: @escaping @Sendable (Ipn.Notify) -> Void,
        onError: @escaping @Sendable (any Error) -> Void
    ) {
        self.onNotify = onNotify
        self.onError = onError
    }

    func notify(_ notify: Ipn.Notify) async {
        onNotify(notify)
    }

    func error(_ error: any Error) {
        onError(error)
    }
}

@MainActor
final class TailscaleSessionManager: ObservableObject {
    @Published private(set) var state: EmbeddedTailscaleState = .stopped
    @Published private(set) var loginURL: URL?

    private var node: TailscaleNode?
    private var localAPI: LocalAPIClient?
    private var busProcessor: MessageProcessor?
    private var proxiedSession: URLSession?
    private var upTask: Task<Void, Never>?
    private var activeControlURL: String?

    var stateDirectoryURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport.appending(path: "LoyaltyBaseClient/tailscale-state", directoryHint: .isDirectory)
    }

    func isRunning(forControlURL controlURL: String?) -> Bool {
        guard case .running = state, node != nil, proxiedSession != nil else {
            return false
        }
        return activeControlURL == Self.normalizedControlURL(controlURL)
    }

    func start(controlURL: String?, authKey: String?) async {
        let resolvedControl = Self.normalizedControlURL(controlURL)

        // Already started/running with matching control server.
        if node != nil, activeControlURL == resolvedControl {
            return
        }

        await stop()
        state = .starting
        loginURL = nil
        activeControlURL = resolvedControl
        tailscaleLogger.info("Starting embedded Tailscale node (controlURL: \(resolvedControl, privacy: .public))")

        do {
            try prepareStateDirectory()
            let deviceHostname = sanitizedHostname(from: UIDevice.current.name)
            let config = TailscaleKit.Configuration(
                hostName: deviceHostname,
                path: stateDirectoryURL.path,
                authKey: authKey,
                controlURL: resolvedControl,
                ephemeral: false
            )
            let createdNode = try TailscaleNode(config: config, logger: nil)
            let api = LocalAPIClient(localNode: createdNode, logger: nil)
            self.node = createdNode
            self.localAPI = api

            await startWatchingIPNBus(api: api, node: createdNode)

            // Bring node up in background; watchIPNBus will report NeedsLogin or Running.
            self.upTask = Task { [weak self] in
                do {
                    try await createdNode.up()
                    tailscaleLogger.info("Embedded TailscaleNode.up() succeeded")
                    await self?.establishProxiedSession(for: createdNode)
                } catch {
                    tailscaleLogger.error("Embedded TailscaleNode.up() failed: \(error.localizedDescription, privacy: .public)")
                    await MainActor.run {
                        guard let self, self.node === createdNode else { return }
                        if case .needsLogin = self.state { return }
                        self.state = .failed(error.localizedDescription)
                    }
                }
            }
        } catch {
            tailscaleLogger.error("Could not start embedded Tailscale: \(error.localizedDescription, privacy: .public)")
            state = .failed("Could not start embedded Tailscale: \(error.localizedDescription)")
        }
    }

    private func startWatchingIPNBus(api: LocalAPIClient, node watchedNode: TailscaleNode) async {
        let consumer = IPNBusObserver(
            onNotify: { [weak self] notify in
                Task { @MainActor [weak self] in
                    await self?.handleIPNNotify(notify)
                }
            },
            onError: { [weak self] error in
                Task { @MainActor [weak self] in
                    guard let self, self.node === watchedNode else { return }
                    tailscaleLogger.info("IPNBus stream ended while state=\(String(describing: self.state), privacy: .public): \(error.localizedDescription, privacy: .public)")
                    // watch-ipn-bus long-poll can time out after 60s while waiting for interactive login;
                    // quietly re-subscribe instead of failing the node.
                    if case .running = self.state { return }
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard self.node === watchedNode, let currentAPI = self.localAPI else { return }
                    await self.startWatchingIPNBus(api: currentAPI, node: watchedNode)
                }
            }
        )

        do {
            self.busProcessor = try await api.watchIPNBus(
                mask: [.initialState, .noPrivateKeys],
                consumer: consumer
            )
        } catch {
            tailscaleLogger.error("Failed to start IPNBus watcher: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func normalizedControlURL(_ controlURL: String?) -> String {
        let trimmed = controlURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? kDefaultControlURL : trimmed
    }

    func stop() async {
        upTask?.cancel()
        upTask = nil

        if let processor = busProcessor {
            busProcessor = nil
            await processor.cancel()
        }

        proxiedSession?.invalidateAndCancel()
        proxiedSession = nil
        localAPI = nil

        if let existingNode = node {
            node = nil
            try? await existingNode.close()
        }

        state = .stopped
        loginURL = nil
        activeControlURL = nil
    }

    func signOutAndResetState() async {
        await stop()
        try? FileManager.default.removeItem(at: stateDirectoryURL)
        try? ClientKeychain.tailscaleAuthKeyStore.deleteToken()
    }

    func makeTransport() throws -> any ServerTransport {
        if case let .needsLogin(url) = state, let url {
            throw TransportError.tailscaleLoginRequired(url)
        }
        guard case .running = state, let session = proxiedSession else {
            throw TransportError.tailscaleNotReady
        }
        return ProxiedURLSessionTransport(session: session)
    }

    private func handleIPNNotify(_ notify: Ipn.Notify) async {
        if let rawURL = notify.BrowseToURL, !rawURL.isEmpty, let parsed = URL(string: rawURL) {
            loginURL = parsed
            state = .needsLogin(parsed)
        }

        if let ipnState = notify.State {
            switch ipnState {
            case .NeedsLogin:
                state = .needsLogin(loginURL)
                if loginURL == nil, let api = localAPI {
                    try? await api.startLoginInteractive()
                }
            case .Running:
                loginURL = nil
                if let node {
                    await establishProxiedSession(for: node)
                }
            case .Starting:
                if case .stopped = state {
                    state = .starting
                }
            case .Stopped:
                if node != nil {
                    state = .starting
                }
            default:
                break
            }
        }
    }

    private func establishProxiedSession(for node: TailscaleNode) async {
        guard self.node === node else { return }
        if proxiedSession != nil {
            state = .running
            return
        }
        do {
            let (sessionConfig, _) = try await URLSessionConfiguration.tailscaleSession(node)
            sessionConfig.urlCache = nil
            sessionConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
            sessionConfig.timeoutIntervalForRequest = 15
            self.proxiedSession = URLSession(configuration: sessionConfig)
            self.state = .running
        } catch {
            self.state = .failed("Failed to configure Tailscale proxy session: \(error.localizedDescription)")
        }
    }

    private func prepareStateDirectory() throws {
        var dir = stateDirectoryURL
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
    }

    private func sanitizedHostname(from deviceName: String) -> String {
        let lower = deviceName.lowercased()
        let allowed = lower.map { char -> Character in
            if char.isASCII && (char.isLetter || char.isNumber) {
                return char
            }
            return "-"
        }
        let collapsed = String(allowed)
            .split(separator: "-")
            .joined(separator: "-")
        let prefix = collapsed.isEmpty ? "ios" : String(collapsed.prefix(32))
        return "loyaltybase-\(prefix)"
    }
}

private final class ProxiedURLSessionTransport: ServerTransport, @unchecked Sendable {
    private let session: URLSession

    init(session: URLSession) {
        self.session = session
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }

    func bytes(for request: URLRequest) async throws -> (URLSession.AsyncBytes, URLResponse) {
        try await session.bytes(for: request)
    }
}
