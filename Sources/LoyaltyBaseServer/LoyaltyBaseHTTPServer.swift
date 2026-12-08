import Darwin
import Foundation
import LoyaltyBaseCore
import Network

public enum ServerEdgeHeaders {
    public static let edgeSecret = "x-lb-edge-secret"
    public static let tailscaleUserLogin = "x-lb-ts-user-login"
    public static let tailscaleUserID = "x-lb-ts-user-id"
    public static let tailscaleNodeID = "x-lb-ts-node-id"
    public static let tailscaleNodeName = "x-lb-ts-node-name"
    public static let tailscaleIsTagged = "x-lb-ts-is-tagged"
}

public struct ServerConfiguration: Equatable, Sendable {
    public var edgeSecret: String
    public var serverVersion: String
    public var capabilities: [String]
    public var sseKeepaliveInterval: TimeInterval

    public init(
        edgeSecret: String,
        serverVersion: String,
        capabilities: [String] = SyncProtocol.defaultCapabilities,
        sseKeepaliveInterval: TimeInterval = 25
    ) {
        self.edgeSecret = edgeSecret
        self.serverVersion = serverVersion
        self.capabilities = capabilities
        self.sseKeepaliveInterval = max(0.05, sseKeepaliveInterval)
    }
}

public enum ServerBindAddress: Equatable, Sendable {
    case loopback(port: UInt16 = 0)
    case unixSocket(path: String)
}

public enum ServerBoundEndpoint: Equatable, Sendable {
    case loopback(port: UInt16)
    case unixSocket(path: String)
}

public enum LoyaltyBaseHTTPServerError: Error, Equatable, Sendable {
    case alreadyRunning
    case invalidSocketPath(String)
    case socketSetupFailed(Int32)
    case listenerFailed(String)
}

enum RouteOutcome: Sendable {
    case response(HTTPResponse)
    case sse(initialRevision: Int64, deviceID: UUID)
}

private struct TrustedEdgeIdentity: Sendable {
    var userLogin: String
    var nodeID: String
}

public final class LoyaltyBaseRequestRouter: Sendable {
    private let store: CardStore
    private let pairingManager: PairingManager
    private let configuration: ServerConfiguration
    private let onDevicePaired: (@Sendable (PairedDeviceSummaryDTO) -> Void)?

    public init(
        store: CardStore,
        pairingManager: PairingManager,
        configuration: ServerConfiguration,
        onDevicePaired: (@Sendable (PairedDeviceSummaryDTO) -> Void)? = nil
    ) {
        self.store = store
        self.pairingManager = pairingManager
        self.configuration = configuration
        self.onDevicePaired = onDevicePaired
    }

    func route(_ request: HTTPRequest) async -> RouteOutcome {
        guard let identity = await authenticateEdge(request) else {
            return .response(.error(status: 403, code: "forbidden", message: "Forbidden."))
        }

        if request.path == "/api/v1/pair/claim" {
            guard request.method == "POST" else {
                return .response(.error(status: 405, code: "method_not_allowed", message: "Method not allowed."))
            }
            return .response(await handlePairClaim(request, identity: identity))
        }

        // All other routes require a valid, non-revoked per-device bearer token.
        guard let bearerToken = extractBearerToken(from: request) else {
            return .response(.error(status: 401, code: "unauthorized", message: "Missing bearer token."))
        }

        let authenticatedDevice: PairedDeviceSummaryDTO?
        do {
            authenticatedDevice = try await MainActor.run {
                try store.authenticateDevice(
                    rawBearerToken: bearerToken,
                    tailscaleLogin: identity.userLogin,
                    tailscaleNodeID: identity.nodeID
                )
            }
        } catch {
            return .response(.error(status: 500, code: "internal_error", message: "Failed to authenticate device."))
        }
        guard let authenticatedDevice else {
            return .response(.error(status: 401, code: "unauthorized", message: "Invalid or revoked device token."))
        }

        switch request.path {
        case "/api/v1/info":
            guard request.method == "GET" else {
                return .response(.error(status: 405, code: "method_not_allowed", message: "Method not allowed."))
            }
            return .response(await handleInfo())

        case "/api/v1/changes":
            guard request.method == "GET" else {
                return .response(.error(status: 405, code: "method_not_allowed", message: "Method not allowed."))
            }
            return .response(await handleChanges(request))

        case "/api/v1/cards":
            guard request.method == "GET" else {
                return .response(.error(status: 405, code: "method_not_allowed", message: "Method not allowed."))
            }
            return .response(await handleCards(request))

        case "/api/v1/events":
            guard request.method == "GET" else {
                return .response(.error(status: 405, code: "method_not_allowed", message: "Method not allowed."))
            }
            do {
                let latest = try await MainActor.run { try store.latestRevision() }
                return .sse(initialRevision: latest, deviceID: authenticatedDevice.id)
            } catch {
                return .response(.error(status: 500, code: "internal_error", message: "Failed to read revision."))
            }

        default:
            if request.path.hasPrefix("/api/v1/images/") {
                guard request.method == "GET" else {
                    return .response(.error(status: 405, code: "method_not_allowed", message: "Method not allowed."))
                }
                let remainder = String(request.path.dropFirst("/api/v1/images/".count))
                guard !remainder.isEmpty, !remainder.contains("/") else {
                    return .response(.error(status: 404, code: "not_found", message: "Image not found."))
                }
                return .response(await handleImage(sha256: remainder, request: request))
            }
            return .response(.error(status: 404, code: "not_found", message: "Not found."))
        }
    }

    private func authenticateEdge(_ request: HTTPRequest) async -> TrustedEdgeIdentity? {
        guard !configuration.edgeSecret.isEmpty,
              let suppliedSecret = request.header(ServerEdgeHeaders.edgeSecret),
              constantTimeEquals(suppliedSecret, configuration.edgeSecret) else {
            return nil
        }

        if let isTagged = request.header(ServerEdgeHeaders.tailscaleIsTagged)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
           isTagged == "true" || isTagged == "1" {
            return nil
        }

        guard let rawLogin = request.header(ServerEdgeHeaders.tailscaleUserLogin)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !rawLogin.isEmpty else {
            return nil
        }

        let ownerLogin: String?
        do {
            ownerLogin = try await MainActor.run { try store.ownerTailscaleLogin() }
        } catch {
            return nil
        }
        guard let ownerLogin, !ownerLogin.isEmpty else {
            // Fail closed until owner Tailscale identity is locked.
            return nil
        }
        guard ownerLogin.caseInsensitiveCompare(rawLogin) == .orderedSame else {
            return nil
        }

        let nodeID = request.header(ServerEdgeHeaders.tailscaleNodeID)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return TrustedEdgeIdentity(userLogin: rawLogin, nodeID: nodeID)
    }

    private func handlePairClaim(_ request: HTTPRequest, identity: TrustedEdgeIdentity) async -> HTTPResponse {
        let claimRequest: PairClaimRequestDTO
        do {
            claimRequest = try SyncJSONCoding.makeDecoder().decode(PairClaimRequestDTO.self, from: request.body)
        } catch {
            return .error(status: 400, code: "invalid_json", message: "Invalid pairing claim payload.")
        }

        let trimmedName = claimRequest.deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPlatform = claimRequest.platform.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !trimmedPlatform.isEmpty else {
            return .error(status: 400, code: "invalid_device", message: "Device name and platform are required.")
        }

        switch await pairingManager.claim(code: claimRequest.code) {
        case .success:
            break
        case .failure(.expired):
            return .error(status: 401, code: "pairing_expired", message: "Pairing code has expired.")
        case .failure(.noActiveSession), .failure(.invalidCode):
            return .error(status: 401, code: "invalid_pairing_code", message: "Invalid pairing code.")
        case .failure(.rateLimited):
            return .error(status: 429, code: "pairing_rate_limited", message: "Too many failed pairing attempts.")
        }

        let rawToken: String
        do {
            rawToken = try generateRandomToken(byteCount: 32)
        } catch {
            return .error(status: 500, code: "token_generation_failed", message: "Could not mint device token.")
        }

        do {
            let result: (device: PairedDeviceSummaryDTO, info: ServerInfoDTO) = try await MainActor.run {
                let device = try store.registerPairedDevice(
                    name: trimmedName,
                    platform: trimmedPlatform,
                    tailscaleLogin: identity.userLogin,
                    tailscaleNodeID: identity.nodeID,
                    rawBearerToken: rawToken
                )
                let info = try store.serverInfo(
                    serverVersion: configuration.serverVersion,
                    capabilities: configuration.capabilities
                )
                return (device, info)
            }
            let responseDTO = PairClaimResponseDTO(
                deviceID: result.device.id,
                deviceToken: rawToken,
                serverID: result.info.serverID,
                serverVersion: result.info.serverVersion,
                protocolVersion: result.info.protocolVersion,
                latestRevision: result.info.latestRevision,
                capabilities: result.info.capabilities
            )
            let data = try SyncJSONCoding.makeEncoder().encode(responseDTO)
            onDevicePaired?(result.device)
            return .json(status: 200, body: data, extraHeaders: [("Cache-Control", "no-store")])
        } catch {
            return .error(status: 500, code: "internal_error", message: "Could not register paired device.")
        }
    }

    private func handleInfo() async -> HTTPResponse {
        do {
            let info = try await MainActor.run {
                try store.serverInfo(
                    serverVersion: configuration.serverVersion,
                    capabilities: configuration.capabilities
                )
            }
            let data = try SyncJSONCoding.makeEncoder().encode(info)
            return .json(status: 200, body: data, extraHeaders: [("Cache-Control", "no-store")])
        } catch {
            return .error(status: 500, code: "internal_error", message: "Could not load server info.")
        }
    }

    private func handleChanges(_ request: HTTPRequest) async -> HTTPResponse {
        let since: Int64
        if let rawSince = request.queryValue("since") {
            guard let parsed = Int64(rawSince.trimmingCharacters(in: .whitespacesAndNewlines)), parsed >= 0 else {
                return .error(status: 400, code: "invalid_since", message: "Query parameter 'since' must be a non-negative integer.")
            }
            since = parsed
        } else {
            since = 0
        }

        do {
            let changes = try await MainActor.run { try store.changes(since: since) }
            let data = try SyncJSONCoding.makeEncoder().encode(changes)
            return .json(status: 200, body: data, extraHeaders: [("Cache-Control", "no-store")])
        } catch {
            return .error(status: 500, code: "internal_error", message: "Could not load sync changes.")
        }
    }

    private func handleCards(_ request: HTTPRequest) async -> HTTPResponse {
        do {
            let list = try await MainActor.run { try store.cardsForSync() }
            let etag = "\"rev-\(list.latestRevision)\""
            if matchesIfNoneMatch(request.header("if-none-match"), etag: etag) {
                return .notModified(etag: etag, cacheControl: "no-cache")
            }
            let data = try SyncJSONCoding.makeEncoder().encode(list)
            return .json(status: 200, body: data, extraHeaders: [
                ("ETag", etag),
                ("Cache-Control", "no-cache"),
            ])
        } catch {
            return .error(status: 500, code: "internal_error", message: "Could not load cards.")
        }
    }

    private func handleImage(sha256: String, request: HTTPRequest) async -> HTTPResponse {
        do {
            let imageResult = try await MainActor.run { try store.imageData(forSha256: sha256) }
            guard let imageResult else {
                return .error(status: 404, code: "not_found", message: "Image not found.")
            }
            let normalized = sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let etag = "\"\(normalized)\""
            let cacheControl = "public, max-age=31536000, immutable"
            if matchesIfNoneMatch(request.header("if-none-match"), etag: etag) {
                return .notModified(etag: etag, cacheControl: cacheControl)
            }
            return .binary(
                status: 200,
                contentType: HTTPWireCodec.contentType(forImageExtension: imageResult.fileExtension),
                body: imageResult.data,
                extraHeaders: [
                    ("ETag", etag),
                    ("Cache-Control", cacheControl),
                ]
            )
        } catch {
            return .error(status: 500, code: "internal_error", message: "Could not read image.")
        }
    }

    private func extractBearerToken(from request: HTTPRequest) -> String? {
        guard let auth = request.header("authorization") else { return nil }
        let trimmed = auth.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 7,
              trimmed.prefix(7).caseInsensitiveCompare("Bearer ") == .orderedSame else {
            return nil
        }
        let token = String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }

    private func matchesIfNoneMatch(_ header: String?, etag: String) -> Bool {
        guard let header else { return false }
        let candidates = header.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for candidate in candidates {
            if candidate == "*" || candidate == etag || candidate == "W/\(etag)" {
                return true
            }
        }
        return false
    }
}

private protocol ConnectionChannel: Sendable {
    func receiveChunk(maxBytes: Int) async throws -> Data?
    func send(_ data: Data) async throws
    func close()
}

private final class NWConnectionChannel: ConnectionChannel, @unchecked Sendable {
    private let connection: NWConnection
    private let lock = NSLock()
    private var isClosed = false

    init(connection: NWConnection) {
        self.connection = connection
    }

    func receiveChunk(maxBytes: Int) async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: maxBytes) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if isComplete {
                    continuation.resume(returning: nil)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }

    func close() {
        lock.lock()
        let shouldCancel = !isClosed
        isClosed = true
        lock.unlock()
        if shouldCancel {
            connection.cancel()
        }
    }
}

private final class POSIXSocketChannel: ConnectionChannel, @unchecked Sendable {
    private let fd: Int32
    private let ioQueue: DispatchQueue
    private let lock = NSLock()
    private var isClosed = false

    init(fd: Int32, ioQueue: DispatchQueue) {
        self.fd = fd
        self.ioQueue = ioQueue
        // Accepted AF_UNIX sockets inherit O_NONBLOCK from the listener on macOS/BSD.
        // Clear O_NONBLOCK so blocking read/write on ioQueue drains payloads > 8 KB cleanly.
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0, (flags & O_NONBLOCK) != 0 {
            _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
        }
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
    }

    deinit {
        close()
    }

    func receiveChunk(maxBytes: Int) async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async { [self] in
                if closedState() {
                    continuation.resume(returning: nil)
                    return
                }
                var buffer = [UInt8](repeating: 0, count: maxBytes)
                while true {
                    let count = Darwin.read(fd, &buffer, maxBytes)
                    if count > 0 {
                        continuation.resume(returning: Data(buffer[0..<count]))
                        return
                    } else if count == 0 {
                        continuation.resume(returning: nil)
                        return
                    } else {
                        let err = errno
                        if err == EINTR {
                            continue
                        }
                        continuation.resume(throwing: POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO))
                        return
                    }
                }
            }
        }
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            ioQueue.async { [self] in
                if closedState() {
                    continuation.resume(throwing: POSIXError(.EPIPE))
                    return
                }
                let result: Result<Void, Error> = data.withUnsafeBytes { rawBuffer in
                    guard let base = rawBuffer.baseAddress else { return .success(()) }
                    var sent = 0
                    while sent < data.count {
                        let written = Darwin.write(fd, base.advanced(by: sent), data.count - sent)
                        if written > 0 {
                            sent += written
                        } else if written < 0 {
                            let err = errno
                            if err == EINTR {
                                continue
                            }
                            return .failure(POSIXError(POSIXErrorCode(rawValue: err) ?? .EPIPE))
                        } else {
                            return .failure(POSIXError(.EPIPE))
                        }
                    }
                    return .success(())
                }
                continuation.resume(with: result)
            }
        }
    }

    func close() {
        lock.lock()
        let shouldClose = !isClosed
        isClosed = true
        lock.unlock()
        if shouldClose {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
    }

    private func closedState() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return isClosed
    }
}

public actor LoyaltyBaseHTTPServer {
    private let store: CardStore
    public let pairingManager: PairingManager
    public let broadcaster: SyncEventBroadcaster
    public let configuration: ServerConfiguration
    private let router: LoyaltyBaseRequestRouter

    private let listenerQueue = DispatchQueue(label: "app.loyaltybase.http-server.listener")
    private let socketIOQueue = DispatchQueue(label: "app.loyaltybase.http-server.socket-io", attributes: .concurrent)

    private var nwListener: NWListener?
    private var unixListenFD: Int32 = -1
    private var unixAcceptSource: DispatchSourceRead?
    private var unixSocketPath: String?
    private var activeConnections: [UUID: Task<Void, Never>] = [:]
    private var boundEndpointValue: ServerBoundEndpoint?

    public init(
        store: CardStore,
        pairingManager: PairingManager = PairingManager(),
        broadcaster: SyncEventBroadcaster = SyncEventBroadcaster(),
        configuration: ServerConfiguration,
        onDevicePaired: (@Sendable (PairedDeviceSummaryDTO) -> Void)? = nil
    ) {
        self.store = store
        self.pairingManager = pairingManager
        self.broadcaster = broadcaster
        self.configuration = configuration
        self.router = LoyaltyBaseRequestRouter(
            store: store,
            pairingManager: pairingManager,
            configuration: configuration,
            onDevicePaired: onDevicePaired
        )
    }

    public var boundEndpoint: ServerBoundEndpoint? {
        boundEndpointValue
    }

    public func start(bind address: ServerBindAddress) async throws -> ServerBoundEndpoint {
        guard boundEndpointValue == nil else {
            throw LoyaltyBaseHTTPServerError.alreadyRunning
        }

        // Wire CardStore revision mutations straight into the SSE broadcaster.
        let broadcaster = self.broadcaster
        await MainActor.run {
            store.onRevisionChange = { revision in
                Task {
                    await broadcaster.broadcast(revision: revision)
                }
            }
        }

        switch address {
        case let .loopback(port):
            let endpoint = try await startLoopbackListener(port: port)
            boundEndpointValue = endpoint
            return endpoint
        case let .unixSocket(path):
            let endpoint = try startUnixSocketListener(path: path)
            boundEndpointValue = endpoint
            return endpoint
        }
    }

    public func stop() async {
        nwListener?.cancel()
        nwListener = nil

        unixAcceptSource?.cancel()
        unixAcceptSource = nil
        if unixListenFD >= 0 {
            Darwin.close(unixListenFD)
            unixListenFD = -1
        }
        if let path = unixSocketPath {
            try? FileManager.default.removeItem(atPath: path)
            unixSocketPath = nil
        }

        await broadcaster.finishAll()

        let tasks = activeConnections.values
        activeConnections.removeAll()
        for task in tasks {
            task.cancel()
        }
        boundEndpointValue = nil
    }

    private func startLoopbackListener(port: UInt16) async throws -> ServerBoundEndpoint {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let nwPort: NWEndpoint.Port = port == 0 ? .any : (NWEndpoint.Port(rawValue: port) ?? .any)
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)

        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw LoyaltyBaseHTTPServerError.listenerFailed(error.localizedDescription)
        }

        listener.newConnectionHandler = { [weak self] connection in
            guard let self else {
                connection.cancel()
                return
            }
            connection.start(queue: self.listenerQueue)
            let channel = NWConnectionChannel(connection: connection)
            Task {
                await self.accept(channel: channel)
            }
        }

        let boundPort: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let resumed = LockedFlag()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if resumed.setIfFalse() {
                        let actualPort = listener.port?.rawValue ?? 0
                        continuation.resume(returning: actualPort)
                    }
                case let .failed(error):
                    if resumed.setIfFalse() {
                        continuation.resume(throwing: LoyaltyBaseHTTPServerError.listenerFailed(error.localizedDescription))
                    }
                case .cancelled:
                    if resumed.setIfFalse() {
                        continuation.resume(throwing: LoyaltyBaseHTTPServerError.listenerFailed("Listener cancelled."))
                    }
                default:
                    break
                }
            }
            listener.start(queue: listenerQueue)
        }

        self.nwListener = listener
        return .loopback(port: boundPort)
    }

    private func startUnixSocketListener(path: String) throws -> ServerBoundEndpoint {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LoyaltyBaseHTTPServerError.invalidSocketPath("Socket path cannot be empty.")
        }
        var addr = sockaddr_un()
        let maxPathBytes = MemoryLayout.size(ofValue: addr.sun_path)
        let pathUTF8 = Array(trimmed.utf8)
        guard pathUTF8.count < maxPathBytes else {
            throw LoyaltyBaseHTTPServerError.invalidSocketPath("Unix socket path exceeds \(maxPathBytes - 1) bytes.")
        }

        let parentURL = URL(fileURLWithPath: trimmed).deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parentURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        Darwin.chmod(parentURL.path, 0o700)
        try? FileManager.default.removeItem(atPath: trimmed)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw LoyaltyBaseHTTPServerError.socketSetupFailed(errno)
        }

        var flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            flags |= O_NONBLOCK
            _ = fcntl(fd, F_SETFL, flags)
        }

        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
            rawBuf.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in pathUTF8.enumerated() {
                rawBuf[index] = byte
            }
        }
        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, addrLen)
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw LoyaltyBaseHTTPServerError.socketSetupFailed(err)
        }

        guard Darwin.chmod(trimmed, 0o600) == 0 else {
            let err = errno
            Darwin.close(fd)
            try? FileManager.default.removeItem(atPath: trimmed)
            throw LoyaltyBaseHTTPServerError.socketSetupFailed(err)
        }

        guard Darwin.listen(fd, 64) == 0 else {
            let err = errno
            Darwin.close(fd)
            try? FileManager.default.removeItem(atPath: trimmed)
            throw LoyaltyBaseHTTPServerError.socketSetupFailed(err)
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: listenerQueue)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            while true {
                var clientAddr = sockaddr_storage()
                var clientLen = socklen_t(MemoryLayout<sockaddr_storage>.size)
                let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                        Darwin.accept(fd, sockPtr, &clientLen)
                    }
                }
                if clientFD < 0 {
                    let err = errno
                    if err == EAGAIN || err == EWOULDBLOCK || err == EINTR {
                        break
                    }
                    break
                }
                let channel = POSIXSocketChannel(fd: clientFD, ioQueue: self.socketIOQueue)
                Task {
                    await self.accept(channel: channel)
                }
            }
        }
        source.resume()

        self.unixListenFD = fd
        self.unixAcceptSource = source
        self.unixSocketPath = trimmed
        return .unixSocket(path: trimmed)
    }

    private func accept(channel: any ConnectionChannel) {
        let id = UUID()
        let router = self.router
        let broadcaster = self.broadcaster
        let keepaliveInterval = self.configuration.sseKeepaliveInterval

        let task = Task { [weak self] in
            defer {
                channel.close()
            }
            await Self.handleConnection(
                channel: channel,
                router: router,
                broadcaster: broadcaster,
                keepaliveInterval: keepaliveInterval
            )
            await self?.removeConnection(id: id)
        }
        activeConnections[id] = task
    }

    private func removeConnection(id: UUID) {
        activeConnections.removeValue(forKey: id)
    }

    private static func handleConnection(
        channel: any ConnectionChannel,
        router: LoyaltyBaseRequestRouter,
        broadcaster: SyncEventBroadcaster,
        keepaliveInterval: TimeInterval
    ) async {
        var buffer = Data()
        let maxBufferBytes = HTTPWireCodec.maxHeaderBytes + HTTPWireCodec.defaultMaxBodyBytes + 4096

        let parsedRequest: HTTPRequest
        while true {
            switch HTTPWireCodec.parseRequest(from: buffer) {
            case let .complete(request):
                parsedRequest = request
                break
            case let .invalid(statusCode, message):
                let response = HTTPResponse.error(status: statusCode, code: "bad_request", message: message)
                try? await channel.send(response.serialized())
                return
            case .incomplete:
                do {
                    guard let chunk = try await channel.receiveChunk(maxBytes: 16 * 1024), !chunk.isEmpty else {
                        return
                    }
                    buffer.append(chunk)
                    if buffer.count > maxBufferBytes {
                        let response = HTTPResponse.error(status: 413, code: "payload_too_large", message: "Request exceeds limit.")
                        try? await channel.send(response.serialized())
                        return
                    }
                } catch {
                    return
                }
                continue
            }
            break
        }

        let outcome = await router.route(parsedRequest)
        switch outcome {
        case let .response(response):
            try? await channel.send(response.serialized())
        case let .sse(initialRevision, deviceID):
            await streamSSE(
                initialRevision: initialRevision,
                deviceID: deviceID,
                channel: channel,
                broadcaster: broadcaster,
                keepaliveInterval: keepaliveInterval
            )
        }
    }

    private static func streamSSE(
        initialRevision: Int64,
        deviceID: UUID,
        channel: any ConnectionChannel,
        broadcaster: SyncEventBroadcaster,
        keepaliveInterval: TimeInterval
    ) async {
        // Subscribe BEFORE writing the initial revision so no mutation is missed between snapshot and stream.
        let stream = await broadcaster.subscribe(deviceID: deviceID)

        do {
            try await channel.send(HTTPWireCodec.sseResponseHead())
            let initialPayload = try SyncJSONCoding.makeEncoder().encode(RevisionEventDTO(revision: initialRevision))
            try await channel.send(HTTPWireCodec.sseEventFrame(event: "revision", data: initialPayload))
        } catch {
            return
        }

        let keepaliveNanos = UInt64(max(0.05, keepaliveInterval) * 1_000_000_000)

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await event in stream {
                    if Task.isCancelled { break }
                    do {
                        switch event {
                        case let .revision(revision):
                            let payload = try SyncJSONCoding.makeEncoder().encode(RevisionEventDTO(revision: revision))
                            try await channel.send(HTTPWireCodec.sseEventFrame(event: "revision", data: payload))
                        case .revoked:
                            try await channel.send(HTTPWireCodec.sseEventFrame(event: "revoked", data: Data("{}".utf8)))
                            return
                        }
                    } catch {
                        break
                    }
                }
            }
            group.addTask {
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(nanoseconds: keepaliveNanos)
                    } catch {
                        break
                    }
                    do {
                        try await channel.send(HTTPWireCodec.sseKeepaliveFrame())
                    } catch {
                        break
                    }
                }
            }
            group.addTask {
                // Detect client EOF/disconnect immediately instead of waiting for the next keepalive.
                while !Task.isCancelled {
                    do {
                        let chunk = try await channel.receiveChunk(maxBytes: 64)
                        if chunk == nil {
                            break
                        }
                    } catch {
                        break
                    }
                }
            }
            // Wait for the first task to exit (disconnect, stream finish, or cancellation), then cancel siblings.
            _ = await group.next()
            group.cancelAll()
        }
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func setIfFalse() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if flag { return false }
        flag = true
        return true
    }
}
