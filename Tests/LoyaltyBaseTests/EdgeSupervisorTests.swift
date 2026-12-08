import Foundation
import XCTest
@testable import LoyaltyBaseCore
@testable import LoyaltyBaseServer

@MainActor
final class EdgeSupervisorTests: XCTestCase {
    private func makeTempDir() -> URL {
        let dir = URL(fileURLWithPath: "/tmp/lb-edge-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func writeMockHelper(in dir: URL, script: String) throws -> URL {
        let url = dir.appending(path: "mock-tsnet-edge")
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    func testHelperEventParsingHandlesValidAndInvalidLines() {
        let login = EdgeHelperEvent.parseLine(#"{"event":"needs_login","authURL":"https://login.tailscale.com/a/123"}"#)
        XCTAssertEqual(login?.event, "needs_login")
        XCTAssertEqual(login?.authURL, "https://login.tailscale.com/a/123")

        let running = EdgeHelperEvent.parseLine(#"{"event":"running","fqdn":"loyaltybase.tail123.ts.net","ownerLogin":"me@example.com","httpsEnabled":true,"tailscaleIPs":["100.64.0.1"]}"#)
        XCTAssertEqual(running?.event, "running")
        XCTAssertEqual(running?.fqdn, "loyaltybase.tail123.ts.net")
        XCTAssertEqual(running?.ownerLogin, "me@example.com")
        XCTAssertEqual(running?.httpsEnabled, true)
        XCTAssertEqual(running?.tailscaleIPs, ["100.64.0.1"])

        XCTAssertNil(EdgeHelperEvent.parseLine("plain diagnostic log line"))
        XCTAssertNil(EdgeHelperEvent.parseLine("{broken json"))
    }

    func testSupervisorReportsMissingHelperCleanly() async throws {
        let dir = makeTempDir()
        let store = try CardStore(directory: dir.appending(path: "store"))
        let supervisor = EdgeSupervisor(store: store)
        let config = EdgeConfiguration(
            stateDirectory: dir.appending(path: "ts-state"),
            socketPath: dir.appending(path: "edge.sock").path,
            serverVersion: "2.1.0",
            helperURL: dir.appending(path: "does-not-exist"),
            maxAutoRestarts: 0
        )

        await supervisor.start(configuration: config)
        if case .helperMissing = supervisor.status {
            // Expected.
        } else {
            XCTFail("Expected .helperMissing, got \(supervisor.status)")
        }
    }

    func testSupervisorLifecycleLoginToRunningPairingURIAndCleanStop() async throws {
        let dir = makeTempDir()
        let store = try CardStore(directory: dir.appending(path: "store"))
        let supervisor = EdgeSupervisor(store: store)

        // Mock helper emits starting -> needs_login -> running, verifies LB_EDGE_SECRET is set, and waits on stdin EOF.
        let mockHelper = try writeMockHelper(in: dir, script: """
        #!/bin/sh
        if [ -z "$LB_EDGE_SECRET" ]; then
          echo '{"event":"error","message":"missing secret"}'
          exit 1
        fi
        echo '{"event":"starting"}'
        echo '{"event":"needs_login","authURL":"https://login.tailscale.com/a/test"}'
        sleep 0.1
        echo '{"event":"running","fqdn":"loyaltybase.tail999.ts.net","ownerLogin":"remco@example.com","httpsEnabled":true,"tailscaleIPs":["100.64.0.9"]}'
        cat >/dev/null
        """)

        let socketPath = dir.appending(path: "edge.sock").path
        let config = EdgeConfiguration(
            hostname: "loyaltybase",
            controlURL: "https://headscale.example.com",
            stateDirectory: dir.appending(path: "ts-state"),
            socketPath: socketPath,
            serverVersion: "2.1.0",
            helperURL: mockHelper,
            maxAutoRestarts: 0
        )

        await supervisor.start(configuration: config)

        // Wait up to 3 seconds for supervisor to reach .running.
        let deadline = Date().addingTimeInterval(3.0)
        while !supervisor.status.isRunning && Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        guard case let .running(endpoint) = supervisor.status else {
            return XCTFail("Expected .running status, got \(supervisor.status)")
        }
        XCTAssertEqual(endpoint.fqdn, "loyaltybase.tail999.ts.net")
        XCTAssertEqual(endpoint.ownerLogin, "remco@example.com")
        XCTAssertEqual(endpoint.baseURL?.absoluteString, "https://loyaltybase.tail999.ts.net")
        XCTAssertEqual(try store.ownerTailscaleLogin(), "remco@example.com")

        // Pairing URI should include FQDN, serverID fingerprint, single-use code, and Headscale control URL.
        let (session, uri) = try await supervisor.createPairingURI(ttl: 300)
        XCTAssertEqual(uri.serverURL.absoluteString, "https://loyaltybase.tail999.ts.net")
        XCTAssertEqual(uri.code, session.code)
        XCTAssertEqual(uri.serverID, try store.serverID())
        XCTAssertEqual(uri.controlURL?.absoluteString, "https://headscale.example.com")

        await supervisor.stop()
        XCTAssertEqual(supervisor.status, .stopped)
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath))
    }

    func testSupervisorHandlesHTTPSDisabledDiagnostic() async throws {
        let dir = makeTempDir()
        let store = try CardStore(directory: dir.appending(path: "store"))
        let supervisor = EdgeSupervisor(store: store)

        let mockHelper = try writeMockHelper(in: dir, script: """
        #!/bin/sh
        echo '{"event":"https_disabled","ownerLogin":"remco@example.com","httpsEnabled":false,"tailscaleIPs":["100.64.0.2"],"message":"Enable HTTPS in Tailscale admin."}'
        cat >/dev/null
        """)

        let config = EdgeConfiguration(
            stateDirectory: dir.appending(path: "ts-state"),
            socketPath: dir.appending(path: "edge.sock").path,
            serverVersion: "2.1.0",
            helperURL: mockHelper,
            maxAutoRestarts: 0
        )

        await supervisor.start(configuration: config)

        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            if case .httpsDisabled = supervisor.status { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        if case let .httpsDisabled(message, owner, ips) = supervisor.status {
            XCTAssertEqual(message, "Enable HTTPS in Tailscale admin.")
            XCTAssertEqual(owner, "remco@example.com")
            XCTAssertEqual(ips, ["100.64.0.2"])
        } else {
            XCTFail("Expected .httpsDisabled, got \(supervisor.status)")
        }

        await supervisor.stop()
    }

    func testSupervisorIgnoresHostnameOwnerLoginAndHealsCorruptedStore() async throws {
        let dir = makeTempDir()
        let store = try CardStore(directory: dir.appending(path: "store"))
        // Simulate a corrupted store where a warm restart previously saved the MagicDNS FQDN.
        try store.setOwnerTailscaleLogin("loyaltybase.tail999.ts.net")
        _ = try store.registerPairedDevice(
            name: "iPhone",
            platform: "iOS",
            tailscaleLogin: "remco@github",
            tailscaleNodeID: "node-1",
            rawBearerToken: "token-123"
        )

        let supervisor = EdgeSupervisor(store: store)
        let mockHelper = try writeMockHelper(in: dir, script: """
        #!/bin/sh
        echo '{"event":"running","fqdn":"loyaltybase.tail999.ts.net","ownerLogin":"loyaltybase.tail999.ts.net","httpsEnabled":true,"tailscaleIPs":["100.64.0.9"]}'
        cat >/dev/null
        """)

        let config = EdgeConfiguration(
            stateDirectory: dir.appending(path: "ts-state"),
            socketPath: dir.appending(path: "edge.sock").path,
            serverVersion: "2.1.0",
            helperURL: mockHelper,
            maxAutoRestarts: 0
        )

        await supervisor.start(configuration: config)
        let deadline = Date().addingTimeInterval(2.0)
        while !supervisor.status.isRunning && Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        XCTAssertEqual(try store.ownerTailscaleLogin(), "remco@github")
        if case let .running(endpoint) = supervisor.status {
            XCTAssertEqual(endpoint.ownerLogin, "remco@github")
        } else {
            XCTFail("Expected .running status, got \(supervisor.status)")
        }

        await supervisor.stop()
    }
}
