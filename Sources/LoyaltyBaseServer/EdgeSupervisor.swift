import Combine
import Foundation
import LoyaltyBaseCore

public struct EdgeEndpointInfo: Equatable, Sendable {
    public var fqdn: String
    public var ownerLogin: String
    public var httpsEnabled: Bool
    public var tailscaleIPs: [String]

    public init(fqdn: String, ownerLogin: String, httpsEnabled: Bool, tailscaleIPs: [String]) {
        self.fqdn = fqdn
        self.ownerLogin = ownerLogin
        self.httpsEnabled = httpsEnabled
        self.tailscaleIPs = tailscaleIPs
    }

    public var baseURL: URL? {
        let cleaned = fqdn.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !cleaned.isEmpty else { return nil }
        return URL(string: "https://\(cleaned)")
    }
}

public enum EdgeStatus: Equatable, Sendable {
    case stopped
    case starting
    case needsLogin(URL)
    case httpsDisabled(message: String, ownerLogin: String?, tailscaleIPs: [String])
    case running(EdgeEndpointInfo)
    case helperMissing(String)
    case failed(String)

    public var isRunning: Bool {
        if case .running = self { return true }
        return false
    }
}

public struct EdgeConfiguration: Equatable, Sendable {
    public var hostname: String
    public var controlURL: String?
    public var authKey: String?
    public var stateDirectory: URL
    public var socketPath: String
    public var serverVersion: String
    public var helperURL: URL?
    public var maxAutoRestarts: Int

    public init(
        hostname: String = "loyaltybase",
        controlURL: String? = nil,
        authKey: String? = nil,
        stateDirectory: URL,
        socketPath: String,
        serverVersion: String,
        helperURL: URL? = nil,
        maxAutoRestarts: Int = 3
    ) {
        self.hostname = hostname
        self.controlURL = controlURL
        self.authKey = authKey
        self.stateDirectory = stateDirectory
        self.socketPath = socketPath
        self.serverVersion = serverVersion
        self.helperURL = helperURL
        self.maxAutoRestarts = max(0, maxAutoRestarts)
    }
}

public struct EdgeHelperEvent: Decodable, Equatable, Sendable {
    public var event: String
    public var authURL: String?
    public var fqdn: String?
    public var ownerLogin: String?
    public var httpsEnabled: Bool?
    public var tailscaleIPs: [String]?
    public var message: String?

    public static func parseLine(_ line: String) -> EdgeHelperEvent? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(EdgeHelperEvent.self, from: data)
    }
}

public enum EdgeSupervisorError: Error, Equatable, Sendable {
    case serverNotRunning
    case invalidEndpointURL
    case helperNotFound(String)
    case logoutFailed(String)
}

#if os(macOS)
@MainActor
public final class EdgeSupervisor: ObservableObject {
    @Published public private(set) var status: EdgeStatus = .stopped
    @Published public private(set) var lastError: String?

    public let store: CardStore
    public let pairingManager: PairingManager
    public let broadcaster: SyncEventBroadcaster
    public private(set) var server: LoyaltyBaseHTTPServer?
    public var onDevicePaired: (@MainActor (PairedDeviceSummaryDTO) -> Void)?

    private var activeConfiguration: EdgeConfiguration?
    private var edgeProcess: Process?
    private var stdinPipe: Pipe?
    private var stdoutReadTask: Task<Void, Never>?
    private var isStopping = false
    private var restartCount = 0

    public init(
        store: CardStore,
        pairingManager: PairingManager = PairingManager(),
        broadcaster: SyncEventBroadcaster = SyncEventBroadcaster()
    ) {
        self.store = store
        self.pairingManager = pairingManager
        self.broadcaster = broadcaster
    }

    public static func defaultHelperURL(bundle: Bundle = .main) -> URL {
        bundle.bundleURL.appending(path: "Contents/Helpers/loyaltybase-tsnet-edge")
    }

    public func start(configuration: EdgeConfiguration) async {
        await stop()
        isStopping = false
        restartCount = 0
        lastError = nil
        activeConfiguration = configuration
        await launchOnce(configuration: configuration)
    }

    public func stop() async {
        isStopping = true
        stdoutReadTask?.cancel()
        stdoutReadTask = nil

        if let pipe = stdinPipe {
            try? pipe.fileHandleForWriting.close()
            stdinPipe = nil
        }

        if let process = edgeProcess {
            edgeProcess = nil
            if process.isRunning {
                process.terminate()
                let deadline = Date().addingTimeInterval(2.0)
                while process.isRunning && Date() < deadline {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                if process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
        }

        if let runningServer = server {
            server = nil
            await runningServer.stop()
        }

        await pairingManager.cancelSession()
        status = .stopped
    }

    /// Synchronous, non-blocking-MainActor cleanup safe to invoke from `NSApplicationDelegate.applicationWillTerminate`.
    public func terminateSynchronouslyForAppExit() {
        isStopping = true
        stdoutReadTask?.cancel()
        stdoutReadTask = nil

        if let pipe = stdinPipe {
            try? pipe.fileHandleForWriting.close()
            stdinPipe = nil
        }

        if let process = edgeProcess {
            edgeProcess = nil
            if process.isRunning {
                process.terminate()
                let deadline = Date().addingTimeInterval(0.75)
                while process.isRunning && Date() < deadline {
                    usleep(20_000)
                }
                if process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
        }

        if let socketPath = activeConfiguration?.socketPath {
            try? FileManager.default.removeItem(atPath: socketPath)
        }
        status = .stopped
    }

    public func createPairingURI(ttl: TimeInterval = PairingManager.defaultTTL) async throws -> (session: PairingSession, uri: PairingURI) {
        guard case let .running(endpoint) = status else {
            throw EdgeSupervisorError.serverNotRunning
        }
        guard let baseURL = endpoint.baseURL else {
            throw EdgeSupervisorError.invalidEndpointURL
        }
        let session = try await pairingManager.createSession(ttl: ttl)
        let serverID = try store.serverID()
        let controlURL: URL?
        if let rawControl = activeConfiguration?.controlURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawControl.isEmpty {
            controlURL = URL(string: rawControl)
        } else {
            controlURL = nil
        }
        let uri = try PairingURI(
            serverURL: baseURL,
            code: session.code,
            serverID: serverID,
            controlURL: controlURL
        )
        return (session, uri)
    }

    public func logout(configuration: EdgeConfiguration) async throws {
        await stop()
        let helperURL = resolvedHelperURL(for: configuration)
        guard FileManager.default.isExecutableFile(atPath: helperURL.path) else {
            throw EdgeSupervisorError.helperNotFound(helperURL.path)
        }
        let process = Process()
        process.executableURL = helperURL
        var arguments = [
            "--logout",
            "--state-dir", configuration.stateDirectory.path,
            "--hostname", sanitizedHostname(configuration.hostname),
        ]
        if let control = configuration.controlURL?.trimmingCharacters(in: .whitespacesAndNewlines), !control.isEmpty {
            arguments.append(contentsOf: ["--control-url", control])
        }
        process.arguments = arguments
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = outPipe
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw EdgeSupervisorError.logoutFailed(output.isEmpty ? "Exit code \(process.terminationStatus)" : output)
        }
        try store.setOwnerTailscaleLogin(nil)
    }

    private func launchOnce(configuration: EdgeConfiguration) async {
        let helperURL = resolvedHelperURL(for: configuration)
        guard FileManager.default.isExecutableFile(atPath: helperURL.path) else {
            let message = "Tailscale edge helper not found at \(helperURL.path)."
            lastError = message
            status = .helperMissing(message)
            return
        }

        do {
            try FileManager.default.createDirectory(
                at: configuration.stateDirectory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let edgeSecret = try generateRandomToken(byteCount: 32)
            let serverConfig = ServerConfiguration(
                edgeSecret: edgeSecret,
                serverVersion: configuration.serverVersion
            )
            let httpServer = LoyaltyBaseHTTPServer(
                store: store,
                pairingManager: pairingManager,
                broadcaster: broadcaster,
                configuration: serverConfig,
                onDevicePaired: { [weak self] device in
                    Task { @MainActor [weak self] in
                        self?.onDevicePaired?(device)
                    }
                }
            )
            _ = try await httpServer.start(bind: .unixSocket(path: configuration.socketPath))
            self.server = httpServer

            status = .starting

            let process = Process()
            process.executableURL = helperURL
            var arguments = [
                "--upstream-unix", configuration.socketPath,
                "--state-dir", configuration.stateDirectory.path,
                "--hostname", sanitizedHostname(configuration.hostname),
            ]
            if let control = configuration.controlURL?.trimmingCharacters(in: .whitespacesAndNewlines), !control.isEmpty {
                arguments.append(contentsOf: ["--control-url", control])
            }
            process.arguments = arguments

            var env = ProcessInfo.processInfo.environment
            env["LB_EDGE_SECRET"] = edgeSecret
            if let authKey = configuration.authKey?.trimmingCharacters(in: .whitespacesAndNewlines), !authKey.isEmpty {
                env["LB_TS_AUTHKEY"] = authKey
            } else {
                env.removeValue(forKey: "LB_TS_AUTHKEY")
            }
            process.environment = env

            let inPipe = Pipe()
            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardInput = inPipe
            process.standardOutput = outPipe
            process.standardError = errPipe

            process.terminationHandler = { [weak self] terminated in
                let code = terminated.terminationStatus
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                let errText = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                Task { @MainActor [weak self] in
                    await self?.handleHelperExit(exitCode: code, stderrOutput: errText)
                }
            }

            try process.run()
            self.edgeProcess = process
            self.stdinPipe = inPipe

            let readHandle = outPipe.fileHandleForReading
            self.stdoutReadTask = Task.detached(priority: .utility) { [weak self] in
                do {
                    for try await line in readHandle.bytes.lines {
                        if Task.isCancelled { break }
                        if let event = EdgeHelperEvent.parseLine(line) {
                            await self?.handle(event: event)
                        }
                    }
                } catch {
                    // Pipe closed on helper exit.
                }
            }
        } catch {
            if let runningServer = server {
                server = nil
                await runningServer.stop()
            }
            let message = "Could not start LoyaltyBase server: \(error.localizedDescription)"
            lastError = message
            status = .failed(message)
        }
    }

    private func handle(event: EdgeHelperEvent) {
        guard !isStopping else { return }
        switch event.event {
        case "starting":
            status = .starting

        case "needs_login":
            if let raw = event.authURL, let url = URL(string: raw) {
                status = .needsLogin(url)
            }

        case "https_disabled":
            if let login = event.ownerLogin {
                persistOwnerLoginIfAppropriate(login, fqdn: event.fqdn)
            }
            let message = event.message ?? "Enable MagicDNS and HTTPS Certificates in your Tailscale admin console."
            status = .httpsDisabled(
                message: message,
                ownerLogin: (try? store.ownerTailscaleLogin()) ?? event.ownerLogin,
                tailscaleIPs: event.tailscaleIPs ?? []
            )

        case "running":
            restartCount = 0
            lastError = nil
            let fqdn = event.fqdn ?? ""
            let emittedOwner = event.ownerLogin ?? ""
            persistOwnerLoginIfAppropriate(emittedOwner, fqdn: fqdn)
            let effectiveOwner = (try? store.ownerTailscaleLogin()) ?? emittedOwner
            let info = EdgeEndpointInfo(
                fqdn: fqdn,
                ownerLogin: effectiveOwner,
                httpsEnabled: event.httpsEnabled ?? true,
                tailscaleIPs: event.tailscaleIPs ?? []
            )
            status = .running(info)

        case "error":
            let message = event.message ?? "Tailscale edge helper reported an error."
            lastError = message
            status = .failed(message)

        default:
            break
        }
    }

    private func handleHelperExit(exitCode: Int32, stderrOutput: String) async {
        guard !isStopping else { return }
        stdoutReadTask?.cancel()
        stdoutReadTask = nil
        if let pipe = stdinPipe {
            try? pipe.fileHandleForWriting.close()
            stdinPipe = nil
        }
        edgeProcess = nil

        if let runningServer = server {
            server = nil
            await runningServer.stop()
        }

        if let config = activeConfiguration, restartCount < config.maxAutoRestarts {
            restartCount += 1
            let delaySeconds = min(10.0, pow(2.0, Double(restartCount - 1)))
            status = .starting
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            guard !isStopping else { return }
            await launchOnce(configuration: config)
            return
        }

        if case .failed = status {
            // Preserve the structured error event already emitted by the helper.
            return
        }
        let message = stderrOutput.isEmpty
            ? "Tailscale edge helper exited unexpectedly (code \(exitCode))."
            : stderrOutput
        lastError = message
        status = .failed(message)
    }

    private func persistOwnerLoginIfAppropriate(_ candidate: String, fqdn: String?) {
        let normalizedFQDN = fqdn?.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: ".")) ?? ""
        let existing = (try? store.ownerTailscaleLogin())?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let existingLooksLikeHostname = isLikelyTailscaleHostname(existing, fqdn: normalizedFQDN)

        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, !isLikelyTailscaleHostname(trimmed, fqdn: normalizedFQDN) {
            if existing.isEmpty || existingLooksLikeHostname {
                try? store.setOwnerTailscaleLogin(trimmed)
            }
            return
        }

        // If the stored value was previously corrupted to a MagicDNS hostname and the helper
        // emitted an empty or hostname-like login on warm restart, self-heal from an existing
        // active paired device (which was already WhoIs-verified during pairing).
        if existingLooksLikeHostname,
           let devices = try? store.pairedDevices(),
           let activeLogin = devices.first(where: {
               $0.revokedAt == nil && !isLikelyTailscaleHostname($0.tailscaleLogin, fqdn: normalizedFQDN) && !$0.tailscaleLogin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
           })?.tailscaleLogin.trimmingCharacters(in: .whitespacesAndNewlines) {
            try? store.setOwnerTailscaleLogin(activeLogin)
        }
    }

    private func isLikelyTailscaleHostname(_ value: String, fqdn: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if !fqdn.isEmpty && trimmed.caseInsensitiveCompare(fqdn) == .orderedSame {
            return true
        }
        return trimmed.lowercased().hasSuffix(".ts.net") && !trimmed.contains("@")
    }

    private func resolvedHelperURL(for configuration: EdgeConfiguration) -> URL {
        configuration.helperURL ?? Self.defaultHelperURL()
    }

    private func sanitizedHostname(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "loyaltybase" : trimmed
    }
}
#endif
