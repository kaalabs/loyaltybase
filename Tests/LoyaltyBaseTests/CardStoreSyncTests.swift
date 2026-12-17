import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import LoyaltyBaseCore

@MainActor
final class CardStoreSyncTests: XCTestCase {
    private func temporaryStore() throws -> (store: CardStore, directory: URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
        }
        return (try CardStore(directory: directory), directory)
    }

    private func pngImage(red: UInt8 = 10, green: UInt8 = 20, blue: UInt8 = 30) -> PreparedImage {
        PreparedImage(data: encodedImage(type: "public.png", red: red, green: green, blue: blue), fileExtension: "png")
    }

    private func jpegImage(red: UInt8 = 200, green: UInt8 = 100, blue: UInt8 = 50) -> PreparedImage {
        PreparedImage(data: encodedImage(type: "public.jpeg", red: red, green: green, blue: blue), fileExtension: "jpg")
    }

    private func encodedImage(type: String, red: UInt8, green: UInt8, blue: UInt8) -> Data {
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
        let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, cg, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    private func draft(_ program: String, _ member: String, number: String = "1234", note: String = " private ") -> CardDraft {
        CardDraft(programName: program, memberName: member, cardNumber: number, expiryMonth: 8, expiryYear: 2028, note: note)
    }

    func testRevisionsTombstonesAndDeltaChanges() throws {
        let (store, _) = try temporaryStore()
        var observedRevisions: [Int64] = []
        store.onRevisionChange = { observedRevisions.append($0) }

        XCTAssertEqual(try store.latestRevision(), 0)

        let firstImg = pngImage(red: 10, green: 20, blue: 30)
        let firstID = try store.save(draft: draft("Harbor", "Alex", note: "Main card"), image: firstImg, replacing: nil)

        let tempURL = try store.writeTempImage(jpegImage(red: 90, green: 80, blue: 70))
        let secondID = try store.save(draft: draft("Northwind", "Mia", note: "Second note"), tempImageURL: tempURL, replacing: nil)

        // Invalid draft and deleting an unknown ID must not bump revisions.
        XCTAssertThrowsError(try store.save(draft: draft(" ", "Alex"), image: firstImg, replacing: nil))
        try store.delete(ids: [UUID()])

        // Edit keeping existing image bumps revision.
        _ = try store.save(draft: draft("Harbor", "Alex", number: "9999", note: "Updated note"), keepingExistingImageFor: firstID)

        // Delete second card creates a tombstone.
        try store.delete(ids: [secondID])

        XCTAssertEqual(observedRevisions, [1, 2, 3, 4])
        XCTAssertEqual(try store.latestRevision(), 4)

        let fullSnapshot = try store.changes(since: 0)
        XCTAssertEqual(fullSnapshot.serverID, try store.serverID())
        XCTAssertEqual(fullSnapshot.latestRevision, 4)
        XCTAssertEqual(fullSnapshot.upserted.map(\.id), [firstID])
        XCTAssertEqual(fullSnapshot.upserted[0].note, "Updated note")
        XCTAssertEqual(fullSnapshot.upserted[0].revision, 3)
        XCTAssertEqual(fullSnapshot.upserted[0].imageSha256, sha256Hex(firstImg.data))
        XCTAssertEqual(fullSnapshot.upserted[0].imageByteCount, firstImg.data.count)
        XCTAssertEqual(fullSnapshot.upserted[0].imageExtension, "png")
        XCTAssertEqual(fullSnapshot.deleted.map(\.id), [secondID])
        XCTAssertEqual(fullSnapshot.deleted[0].revision, 4)

        let deltaSince3 = try store.changes(since: 3)
        XCTAssertTrue(deltaSince3.upserted.isEmpty)
        XCTAssertEqual(deltaSince3.deleted.map(\.id), [secondID])

        let deltaSince4 = try store.changes(since: 4)
        XCTAssertTrue(deltaSince4.upserted.isEmpty)
        XCTAssertTrue(deltaSince4.deleted.isEmpty)
    }

    func testImageLookupBySha256OnlyServesActiveVerifiedImages() throws {
        let (store, _) = try temporaryStore()
        let img = pngImage(red: 40, green: 50, blue: 60)
        let expectedHash = sha256Hex(img.data)
        let id = try store.save(draft: draft("Harbor", "Alex"), image: img, replacing: nil)

        let fetched = try store.imageData(forSha256: expectedHash.uppercased())
        XCTAssertEqual(fetched?.data, img.data)
        XCTAssertEqual(fetched?.fileExtension, "png")

        // Reject invalid/traversal strings and unknown hashes.
        XCTAssertNil(try store.imageData(forSha256: "../store.sqlite"))
        XCTAssertNil(try store.imageData(forSha256: String(repeating: "0", count: 64)))

        // Tampering with disk bytes fails integrity verification.
        let filename = try store.allCards()[0].imageFilename
        try Data([0, 1, 2, 3]).write(to: store.imageURL(filename: filename))
        XCTAssertNil(try store.imageData(forSha256: expectedHash))

        // Restore bytes, then delete card -> deleted card image must no longer be served.
        try img.data.write(to: store.imageURL(filename: filename))
        XCTAssertNotNil(try store.imageData(forSha256: expectedHash))
        try store.delete(ids: [id])
        XCTAssertNil(try store.imageData(forSha256: expectedHash))
    }

    func testReopeningStorePreservesServerIdentityAndRevision() throws {
        let (store, directory) = try temporaryStore()
        let originalServerID = try store.serverID()
        try store.setOwnerTailscaleLogin("user@example.com")
        _ = try store.save(draft: draft("Harbor", "Alex"), image: pngImage(), replacing: nil)

        let reopened = try CardStore(directory: directory)
        XCTAssertEqual(try reopened.serverID(), originalServerID)
        XCTAssertEqual(try reopened.latestRevision(), 1)
        XCTAssertEqual(try reopened.ownerTailscaleLogin(), "user@example.com")

        let info = try reopened.serverInfo(serverVersion: "2.1.0")
        XCTAssertEqual(info.serverID, originalServerID)
        XCTAssertEqual(info.latestRevision, 1)
        XCTAssertEqual(info.protocolVersion, SyncProtocol.version)
        XCTAssertEqual(info.capabilities, SyncProtocol.defaultCapabilities)
    }

    func testPairedDeviceRegistrationAuthenticationOwnerLockAndRevocation() throws {
        let (store, _) = try temporaryStore()
        try store.setOwnerTailscaleLogin("owner@example.com")

        let token = "raw-device-token-256bit"
        let registered = try store.registerPairedDevice(
            name: "Remco's iPhone",
            platform: "ios",
            tailscaleLogin: "owner@example.com",
            tailscaleNodeID: "node-123",
            rawBearerToken: token
        )
        XCTAssertFalse(registered.isRevoked)
        XCTAssertEqual(try store.pairedDevices().count, 1)

        // Matching bearer token + case-insensitive Tailscale login succeeds.
        let authed = try store.authenticateDevice(
            rawBearerToken: token,
            tailscaleLogin: "OWNER@example.com",
            tailscaleNodeID: "node-456"
        )
        XCTAssertEqual(authed?.id, registered.id)
        XCTAssertEqual(authed?.tailscaleNodeID, "node-456")

        // Wrong token fails.
        XCTAssertNil(try store.authenticateDevice(rawBearerToken: "wrong-token", tailscaleLogin: "owner@example.com"))

        // Different Tailscale login fails even with the right bearer token.
        XCTAssertNil(try store.authenticateDevice(rawBearerToken: token, tailscaleLogin: "other@example.com"))

        // Revoking immediately rejects authentication.
        try store.revokeDevice(id: registered.id)
        XCTAssertNil(try store.authenticateDevice(rawBearerToken: token, tailscaleLogin: "owner@example.com"))
        XCTAssertTrue(try store.pairedDevices().first?.isRevoked == true)

        // Unknown device revocation throws missingDevice.
        XCTAssertThrowsError(try store.revokeDevice(id: UUID())) { error in
            XCTAssertEqual(error as? CardStoreError, .missingDevice)
        }
    }

    func testReorderCardsBumpsRevisionOnceAndSyncsSortOrder() throws {
        let (store, _) = try temporaryStore()
        var observedRevisions: [Int64] = []
        store.onRevisionChange = { observedRevisions.append($0) }

        let firstID = try store.save(draft: draft("Alpha", "Alex"), image: pngImage(), replacing: nil)
        let secondID = try store.save(draft: draft("Beta", "Mia"), image: pngImage(), replacing: nil)
        XCTAssertEqual(observedRevisions, [1, 2])

        try store.reorderCards(orderedIDs: [secondID, firstID])
        XCTAssertEqual(observedRevisions, [1, 2, 3])

        // Repeating the exact same order is a no-op and does not bump revision.
        try store.reorderCards(orderedIDs: [secondID, firstID])
        XCTAssertEqual(observedRevisions, [1, 2, 3])

        let list = try store.cardsForSync()
        XCTAssertEqual(list.latestRevision, 3)
        XCTAssertEqual(list.cards.map(\.id), [secondID, firstID])
        XCTAssertEqual(list.cards.map(\.sortOrder), [0, 1])

        let delta = try store.changes(since: 2)
        XCTAssertEqual(delta.latestRevision, 3)
        XCTAssertEqual(Set(delta.upserted.map(\.id)), Set([firstID, secondID]))
        XCTAssertEqual(delta.upserted.first(where: { $0.id == secondID })?.sortOrder, 0)
        XCTAssertEqual(delta.upserted.first(where: { $0.id == firstID })?.sortOrder, 1)
    }
}
