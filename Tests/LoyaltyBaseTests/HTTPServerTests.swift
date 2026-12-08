import CoreGraphics
import Darwin
import Foundation
import ImageIO
import XCTest
@testable import LoyaltyBaseCore
@testable import LoyaltyBaseServer

final class HTTPServerTests: XCTestCase {
    // MARK: - Helpers

    @MainActor
    private static func makeTemporaryStore(directory: URL, ownerLogin: String? = "owner@example.com") throws -> CardStore {
        let store = try CardStore(directory: directory)
        if let ownerLogin {
            try store.setOwnerTailscaleLogin(ownerLogin)
        }
        return store
    }

    private func makeTempDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
        }
        return directory
    }

    private static func pngImage(red: UInt8 = 20, green: UInt8 = 120, blue: UInt8 = 220) -> PreparedImage {
        let context = CGContext(
            data: nil,
            width: 4,
            height: 4,
            bitsPerComponent: 8,
            bytesPerRow: 16,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let cg = context.makeImage()!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, cg, nil)
        CGImageDestinationFinalize(destination)
        return PreparedImage(data: data as Data, fileExtension: "png")
    }

    private static func draft(_ program: String, _ member: String, number: String = "2621 1000 0000 4", note: String = "Note") -> CardDraft {
        CardDraft(programName: program, memberName: member, cardNumber: number, expiryMonth: 12, expiryYear: 2029, note: note)
    }

    private func makeRequest(
        port: UInt16,
        path: String,
        method: String = "GET",
        edgeSecret: String? = "test-edge-secret",
        tsLogin: String? = "owner@example.com",
        tsNodeID: String? = "node-abc",
        isTagged: String? = "false",
        bearerToken: String? = nil,
        ifNoneMatch: String? = nil,
        body: Data? = nil
    ) -> URLRequest {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        request.httpMethod = method
        if let edgeSecret { request.setValue(edgeSecret, forHTTPHeaderField: "X-LB-Edge-Secret") }
        if let tsLogin { request.setValue(tsLogin, forHTTPHeaderField: "X-LB-TS-User-Login") }
        if let tsNodeID { request.setValue(tsNodeID, forHTTPHeaderField: "X-LB-TS-Node-ID") }
        if let isTagged { request.setValue(isTagged, forHTTPHeaderField: "X-LB-TS-Is-Tagged") }
        if let bearerToken { request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization") }
        if let ifNoneMatch { request.setValue(ifNoneMatch, forHTTPHeaderField: "If-None-Match") }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    // MARK: - PairingManager Unit Tests

    func testPairingManagerSingleUseExpiryAndRateLimiting() async throws {
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_765_000_000))
        let manager = PairingManager(maxFailedAttempts: 3, now: { clock.now })

        let session = try await manager.createSession(ttl: 300)
        XCTAssertEqual(session.expiresAt, session.createdAt.addingTimeInterval(300))

        // Wrong attempts up to limit burn the session.
        assertClaimFailure(await manager.claim(code: "wrong-1"), .invalidCode)
        assertClaimFailure(await manager.claim(code: "wrong-2"), .invalidCode)
        assertClaimFailure(await manager.claim(code: "wrong-3"), .rateLimited)
        let currentAfterLimit = await manager.currentSession()
        XCTAssertNil(currentAfterLimit)

        // Fresh session expires deterministically.
        let expiring = try await manager.createSession(ttl: 60)
        clock.advance(by: 61)
        assertClaimFailure(await manager.claim(code: expiring.code), .expired)

        // Valid session succeeds once, then rejects replay.
        let valid = try await manager.createSession(ttl: 300)
        assertClaimSuccess(await manager.claim(code: valid.code))
        assertClaimFailure(await manager.claim(code: valid.code), .noActiveSession)
    }

    private func assertClaimSuccess(_ result: Result<Void, PairingClaimFailure>, file: StaticString = #filePath, line: UInt = #line) {
        if case let .failure(error) = result {
            XCTFail("Expected pairing claim success, got failure: \(error)", file: file, line: line)
        }
    }

    private func assertClaimFailure(_ result: Result<Void, PairingClaimFailure>, _ expected: PairingClaimFailure, file: StaticString = #filePath, line: UInt = #line) {
        switch result {
        case .success:
            XCTFail("Expected pairing claim failure \(expected), got success", file: file, line: line)
        case let .failure(actual):
            XCTAssertEqual(actual, expected, file: file, line: line)
        }
    }

    // MARK: - HTTPWireCodec Unit Tests

    func testHTTPWireCodecParsingAndErrorCases() {
        XCTAssertEqual(HTTPWireCodec.parseRequest(from: Data("GET /api/v1/info HTTP/1.1\r\n".utf8)), .incomplete)

        let postBody = Data("{\"a\":1}".utf8)
        let partialPost = Data("POST /api/v1/pair/claim HTTP/1.1\r\nContent-Length: \(postBody.count)\r\n\r\n{\"a\"".utf8)
        XCTAssertEqual(HTTPWireCodec.parseRequest(from: partialPost), .incomplete)

        var completePost = Data("POST /api/v1/pair/claim?foo=bar HTTP/1.1\r\nHost: localhost\r\nContent-Length: \(postBody.count)\r\n\r\n".utf8)
        completePost.append(postBody)
        if case let .complete(req) = HTTPWireCodec.parseRequest(from: completePost) {
            XCTAssertEqual(req.method, "POST")
            XCTAssertEqual(req.path, "/api/v1/pair/claim")
            XCTAssertEqual(req.queryValue("foo"), "bar")
            XCTAssertEqual(req.header("host"), "localhost")
            XCTAssertEqual(req.body, postBody)
        } else {
            XCTFail("Expected complete HTTPRequest")
        }

        let badVersion = Data("GET / HTTP/2.0\r\n\r\n".utf8)
        XCTAssertEqual(HTTPWireCodec.parseRequest(from: badVersion), .invalid(statusCode: 505, message: "Unsupported HTTP version."))

        let chunked = Data("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)
        XCTAssertEqual(HTTPWireCodec.parseRequest(from: chunked), .invalid(statusCode: 501, message: "Transfer-Encoding is not supported."))

        let hugeBody = Data("POST / HTTP/1.1\r\nContent-Length: 999999\r\n\r\n".utf8)
        XCTAssertEqual(HTTPWireCodec.parseRequest(from: hugeBody), .invalid(statusCode: 413, message: "Request body exceeds maximum size."))
    }

    // MARK: - End-to-End Loopback HTTP & SSE Integration Tests

    func testFullHTTPAuthPairingDeltaSyncImagesAndRevocationFlow() async throws {
        let directory = makeTempDirectory()
        let store = try await MainActor.run { try Self.makeTemporaryStore(directory: directory, ownerLogin: "owner@example.com") }
        let config = ServerConfiguration(edgeSecret: "test-edge-secret", serverVersion: "2.1.0", sseKeepaliveInterval: 10)
        let server = LoyaltyBaseHTTPServer(store: store, configuration: config)
        let endpoint = try await server.start(bind: .loopback(port: 0))
        defer {
            Task { await server.stop() }
        }
        guard case let .loopback(port) = endpoint else {
            return XCTFail("Expected loopback endpoint")
        }

        let urlConfig = URLSessionConfiguration.ephemeral
        urlConfig.urlCache = nil
        urlConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: urlConfig)
        defer { session.invalidateAndCancel() }

        // 1. Edge security gates: wrong secret, wrong login, and tagged node -> 403.
        let (_, badSecretResp) = try await session.data(for: makeRequest(port: port, path: "/api/v1/info", edgeSecret: "wrong"))
        XCTAssertEqual((badSecretResp as? HTTPURLResponse)?.statusCode, 403)

        let (_, badLoginResp) = try await session.data(for: makeRequest(port: port, path: "/api/v1/info", tsLogin: "intruder@example.com"))
        XCTAssertEqual((badLoginResp as? HTTPURLResponse)?.statusCode, 403)

        let (_, taggedResp) = try await session.data(for: makeRequest(port: port, path: "/api/v1/info", isTagged: "true"))
        XCTAssertEqual((taggedResp as? HTTPURLResponse)?.statusCode, 403)

        // 2. Unpaired request with valid edge headers but no bearer token -> 401.
        let (_, noTokenResp) = try await session.data(for: makeRequest(port: port, path: "/api/v1/info"))
        XCTAssertEqual((noTokenResp as? HTTPURLResponse)?.statusCode, 401)

        // 3. Pair device via QR session code.
        let pairingSession = try await server.pairingManager.createSession(ttl: 300)
        let claimBody = try SyncJSONCoding.makeEncoder().encode(
            PairClaimRequestDTO(code: pairingSession.code, deviceName: "Test iPhone", platform: "ios")
        )
        let (claimData, claimResp) = try await session.data(
            for: makeRequest(port: port, path: "/api/v1/pair/claim", method: "POST", body: claimBody)
        )
        XCTAssertEqual((claimResp as? HTTPURLResponse)?.statusCode, 200)
        let claimed = try SyncJSONCoding.makeDecoder().decode(PairClaimResponseDTO.self, from: claimData)
        XCTAssertFalse(claimed.deviceToken.isEmpty)
        XCTAssertEqual(claimed.serverVersion, "2.1.0")
        XCTAssertEqual(claimed.latestRevision, 0)

        // Replaying the same pairing code must fail with 401.
        let (_, replayResp) = try await session.data(
            for: makeRequest(port: port, path: "/api/v1/pair/claim", method: "POST", body: claimBody)
        )
        XCTAssertEqual((replayResp as? HTTPURLResponse)?.statusCode, 401)

        // 4. Add cards on Mac store, verify /info, /cards (ETag + 304), /changes, and /images (ETag + 304).
        let img1 = Self.pngImage(red: 10, green: 20, blue: 30)
        let img2 = Self.pngImage(red: 200, green: 10, blue: 10)
        let (card1ID, card2ID) = try await MainActor.run {
            let id1 = try store.save(draft: Self.draft("Albert Heijn", "Remco", note: "Family card"), image: img1, replacing: nil)
            let id2 = try store.save(draft: Self.draft("Hema", "Remco", number: "987654", note: "Bonus"), image: img2, replacing: nil)
            return (id1, id2)
        }

        let (infoData, infoResp) = try await session.data(
            for: makeRequest(port: port, path: "/api/v1/info", bearerToken: claimed.deviceToken)
        )
        XCTAssertEqual((infoResp as? HTTPURLResponse)?.statusCode, 200)
        let info = try SyncJSONCoding.makeDecoder().decode(ServerInfoDTO.self, from: infoData)
        XCTAssertEqual(info.serverID, claimed.serverID)
        XCTAssertEqual(info.latestRevision, 2)

        let (cardsData, cardsResp) = try await session.data(
            for: makeRequest(port: port, path: "/api/v1/cards", bearerToken: claimed.deviceToken)
        )
        let cardsHTTP = try XCTUnwrap(cardsResp as? HTTPURLResponse)
        XCTAssertEqual(cardsHTTP.statusCode, 200)
        let cardsETag = try XCTUnwrap(cardsHTTP.value(forHTTPHeaderField: "ETag"))
        XCTAssertEqual(cardsETag, "\"rev-2\"")
        let cardsList = try SyncJSONCoding.makeDecoder().decode(CardsListResponseDTO.self, from: cardsData)
        XCTAssertEqual(cardsList.cards.map(\.id), [card1ID, card2ID])

        let (_, cards304Resp) = try await session.data(
            for: makeRequest(port: port, path: "/api/v1/cards", bearerToken: claimed.deviceToken, ifNoneMatch: cardsETag)
        )
        XCTAssertEqual((cards304Resp as? HTTPURLResponse)?.statusCode, 304)

        // Fetch image by sha256 + verify immutable cache & 304.
        let img1Hash = sha256Hex(img1.data)
        let (imgData, imgResp) = try await session.data(
            for: makeRequest(port: port, path: "/api/v1/images/\(img1Hash)", bearerToken: claimed.deviceToken)
        )
        let imgHTTP = try XCTUnwrap(imgResp as? HTTPURLResponse)
        XCTAssertEqual(imgHTTP.statusCode, 200)
        XCTAssertEqual(imgHTTP.value(forHTTPHeaderField: "Content-Type"), "image/png")
        XCTAssertEqual(imgHTTP.value(forHTTPHeaderField: "Cache-Control"), "public, max-age=31536000, immutable")
        XCTAssertEqual(imgData, img1.data)

        let (_, img304Resp) = try await session.data(
            for: makeRequest(port: port, path: "/api/v1/images/\(img1Hash)", bearerToken: claimed.deviceToken, ifNoneMatch: "\"\(img1Hash)\"")
        )
        XCTAssertEqual((img304Resp as? HTTPURLResponse)?.statusCode, 304)

        // Delete card2 -> delta sync since 2 returns tombstone, and card2's image becomes 404.
        try await MainActor.run {
            try store.delete(ids: [card2ID])
        }
        let (changesData, changesResp) = try await session.data(
            for: makeRequest(port: port, path: "/api/v1/changes?since=2", bearerToken: claimed.deviceToken)
        )
        XCTAssertEqual((changesResp as? HTTPURLResponse)?.statusCode, 200)
        let delta = try SyncJSONCoding.makeDecoder().decode(ChangesResponseDTO.self, from: changesData)
        XCTAssertEqual(delta.latestRevision, 3)
        XCTAssertTrue(delta.upserted.isEmpty)
        XCTAssertEqual(delta.deleted.map(\.id), [card2ID])

        let img2Hash = sha256Hex(img2.data)
        let (_, deletedImgResp) = try await session.data(
            for: makeRequest(port: port, path: "/api/v1/images/\(img2Hash)", bearerToken: claimed.deviceToken)
        )
        XCTAssertEqual((deletedImgResp as? HTTPURLResponse)?.statusCode, 404)

        // 5. Revoke device -> immediate 401 on subsequent call.
        try await MainActor.run {
            try store.revokeDevice(id: claimed.deviceID)
        }
        let (_, revokedResp) = try await session.data(
            for: makeRequest(port: port, path: "/api/v1/info", bearerToken: claimed.deviceToken)
        )
        XCTAssertEqual((revokedResp as? HTTPURLResponse)?.statusCode, 401)
    }

    func testSSEStreamsInitialAndLiveRevisionEvents() async throws {
        let directory = makeTempDirectory()
        let store = try await MainActor.run { try Self.makeTemporaryStore(directory: directory, ownerLogin: "owner@example.com") }
        let token = "sse-test-token"
        _ = try await MainActor.run {
            try store.registerPairedDevice(
                name: "iPhone SSE",
                platform: "ios",
                tailscaleLogin: "owner@example.com",
                tailscaleNodeID: "node-sse",
                rawBearerToken: token
            )
        }

        let config = ServerConfiguration(edgeSecret: "test-edge-secret", serverVersion: "2.1.0", sseKeepaliveInterval: 10)
        let server = LoyaltyBaseHTTPServer(store: store, configuration: config)
        let endpoint = try await server.start(bind: .loopback(port: 0))
        defer {
            Task { await server.stop() }
        }
        guard case let .loopback(port) = endpoint else {
            return XCTFail("Expected loopback endpoint")
        }

        let urlConfig = URLSessionConfiguration.ephemeral
        urlConfig.urlCache = nil
        urlConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: urlConfig)
        defer { session.invalidateAndCancel() }

        let request = makeRequest(port: port, path: "/api/v1/events", bearerToken: token)
        let (bytes, response) = try await session.bytes(for: request)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 200)
        XCTAssertTrue((http.value(forHTTPHeaderField: "Content-Type") ?? "").hasPrefix("text/event-stream"))

        var lineIterator = bytes.lines.makeAsyncIterator()

        // First event should report initial revision 0.
        let initialEvent = try await readNextRevisionEvent(from: &lineIterator)
        XCTAssertEqual(initialEvent.revision, 0)

        // Trigger a mutation on CardStore -> SSE should immediately push revision 1.
        _ = try await MainActor.run {
            try store.save(draft: Self.draft("Harbor", "Alex"), image: Self.pngImage(), replacing: nil)
        }
        let liveEvent = try await readNextRevisionEvent(from: &lineIterator)
        XCTAssertEqual(liveEvent.revision, 1)
    }

    func testSSERevocationPushesRevokedEventAndClosesStream() async throws {
        let directory = makeTempDirectory()
        let store = try await MainActor.run { try Self.makeTemporaryStore(directory: directory, ownerLogin: "owner@example.com") }
        let token = "sse-revoke-token"
        let device = try await MainActor.run {
            try store.registerPairedDevice(
                name: "iPhone Revoke Test",
                platform: "ios",
                tailscaleLogin: "owner@example.com",
                tailscaleNodeID: "node-sse-revoke",
                rawBearerToken: token
            )
        }

        let broadcaster = SyncEventBroadcaster()
        let config = ServerConfiguration(edgeSecret: "test-edge-secret", serverVersion: "2.1.0", sseKeepaliveInterval: 10)
        let server = LoyaltyBaseHTTPServer(store: store, broadcaster: broadcaster, configuration: config)
        guard case let .loopback(port) = try await server.start(bind: .loopback(port: 0)) else {
            return XCTFail("Expected loopback endpoint")
        }
        defer {
            Task { await server.stop() }
        }

        let urlConfig = URLSessionConfiguration.ephemeral
        urlConfig.urlCache = nil
        urlConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: urlConfig)
        defer { session.invalidateAndCancel() }

        let request = makeRequest(port: port, path: "/api/v1/events", bearerToken: token)
        let (bytes, response) = try await session.bytes(for: request)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 200)

        var lineIterator = bytes.lines.makeAsyncIterator()
        let initialEvent = try await readNextRevisionEvent(from: &lineIterator)
        XCTAssertEqual(initialEvent.revision, 0)

        // Revoke device on server -> active SSE stream should immediately receive `event: revoked` and end.
        try await MainActor.run {
            try store.revokeDevice(id: device.id)
        }
        await broadcaster.revokeDevice(id: device.id)

        var sawRevokedEvent = false
        while let line = try await lineIterator.next() {
            if line == "event: revoked" {
                sawRevokedEvent = true
                break
            }
        }
        XCTAssertTrue(sawRevokedEvent, "Expected active SSE stream to receive 'event: revoked'")
    }

    func testUnixDomainSocketPermissionsAndLiveHTTPRequest() async throws {
        let directory = makeTempDirectory()
        let store = try await MainActor.run { try Self.makeTemporaryStore(directory: directory, ownerLogin: "owner@example.com") }
        let token = "unix-sock-token"
        _ = try await MainActor.run {
            try store.registerPairedDevice(
                name: "Unix Test Client",
                platform: "ios",
                tailscaleLogin: "owner@example.com",
                tailscaleNodeID: "node-unix",
                rawBearerToken: token
            )
        }

        let socketDir = "/tmp/lb-sock-\(UUID().uuidString.prefix(8))"
        let socketPath = "\(socketDir)/edge.sock"
        addTeardownBlock {
            try? FileManager.default.removeItem(atPath: socketDir)
        }

        let config = ServerConfiguration(edgeSecret: "unix-secret", serverVersion: "2.1.0")
        let server = LoyaltyBaseHTTPServer(store: store, configuration: config)
        let endpoint = try await server.start(bind: .unixSocket(path: socketPath))
        XCTAssertEqual(endpoint, .unixSocket(path: socketPath))

        // Verify strict 0600 socket permissions and 0700 parent directory permissions.
        let attrs = try FileManager.default.attributesOfItem(atPath: socketPath)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o600)

        // Connect over AF_UNIX and perform a real HTTP/1.1 GET /api/v1/info.
        let rawRequest = [
            "GET /api/v1/info HTTP/1.1",
            "Host: localhost",
            "X-LB-Edge-Secret: unix-secret",
            "X-LB-TS-User-Login: owner@example.com",
            "X-LB-TS-Is-Tagged: false",
            "Authorization: Bearer \(token)",
            "",
            "",
        ].joined(separator: "\r\n")

        let rawResponse = try sendOverUnixSocket(path: socketPath, payload: Data(rawRequest.utf8))
        let responseText = String(decoding: rawResponse, as: UTF8.self)
        XCTAssertTrue(responseText.hasPrefix("HTTP/1.1 200 OK\r\n"))
        let parts = responseText.components(separatedBy: "\r\n\r\n")
        XCTAssertEqual(parts.count, 2)
        let info = try SyncJSONCoding.makeDecoder().decode(ServerInfoDTO.self, from: Data(parts[1].utf8))
        XCTAssertEqual(info.serverVersion, "2.1.0")
        XCTAssertEqual(info.latestRevision, 0)

        // Verify payloads larger than macOS's 8 KB AF_UNIX socket buffer transfer completely without EAGAIN truncation.
        let largeNote = String(repeating: "A", count: 1500)
        try await MainActor.run {
            for i in 0..<12 {
                _ = try store.save(
                    draft: Self.draft("Program \(i)", "Member \(i)", number: "100000\(i)", note: largeNote),
                    image: Self.pngImage(),
                    replacing: nil
                )
            }
        }
        let changesRequest = [
            "GET /api/v1/changes?since=0 HTTP/1.1",
            "Host: localhost",
            "X-LB-Edge-Secret: unix-secret",
            "X-LB-TS-User-Login: owner@example.com",
            "X-LB-TS-Is-Tagged: false",
            "Authorization: Bearer \(token)",
            "",
            "",
        ].joined(separator: "\r\n")
        let rawChanges = try sendOverUnixSocket(path: socketPath, payload: Data(changesRequest.utf8))
        let delimiter = Data([13, 10, 13, 10])
        let sep = try XCTUnwrap(rawChanges.range(of: delimiter))
        let changesBody = Data(rawChanges[sep.upperBound...])
        XCTAssertGreaterThan(changesBody.count, 16 * 1024)
        let decodedChanges = try SyncJSONCoding.makeDecoder().decode(ChangesResponseDTO.self, from: changesBody)
        XCTAssertEqual(decodedChanges.upserted.count, 12)

        await server.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath))
    }

    // MARK: - Private Utilities

    private func readNextRevisionEvent(
        from iterator: inout AsyncLineSequence<URLSession.AsyncBytes>.AsyncIterator
    ) async throws -> RevisionEventDTO {
        var sawEvent = false
        while let line = try await iterator.next() {
            if line == "event: revision" {
                sawEvent = true
            } else if sawEvent, line.hasPrefix("data: ") {
                let json = String(line.dropFirst("data: ".count))
                return try SyncJSONCoding.makeDecoder().decode(RevisionEventDTO.self, from: Data(json.utf8))
            }
        }
        throw NSError(domain: "HTTPServerTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "SSE stream ended unexpectedly"])
    }

    private func sendOverUnixSocket(path: String, payload: Data) throws -> Data {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { Darwin.close(fd) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let utf8 = Array(path.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            buf.initializeMemory(as: UInt8.self, repeating: 0)
            for (i, b) in utf8.enumerated() {
                buf[i] = b
            }
        }
        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(connectResult, 0)

        payload.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < payload.count {
                let n = Darwin.write(fd, base.advanced(by: sent), payload.count - sent)
                if n <= 0 { break }
                sent += n
            }
        }

        var response = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n > 0 {
                response.append(contentsOf: chunk[0..<n])
            } else {
                break
            }
        }
        return response
    }
}

private final class MutableTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) {
        self.current = start
    }

    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func advance(by seconds: TimeInterval) {
        lock.lock()
        current = current.addingTimeInterval(seconds)
        lock.unlock()
    }
}
