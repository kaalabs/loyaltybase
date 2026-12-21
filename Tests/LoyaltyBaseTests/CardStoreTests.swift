import CoreGraphics
import ImageIO
import XCTest
@testable import LoyaltyBaseCore

@MainActor
final class CardStoreTests: XCTestCase {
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

    private func draft(_ program: String, _ member: String, number: String = "1234") -> CardDraft {
        CardDraft(programName: program, memberName: member, cardNumber: number, expiryMonth: 8, expiryYear: 2028, note: " private ")
    }

    func testSortAndPayload() throws {
        let (store, _) = try temporaryStore()
        _ = try store.save(draft: draft("Harbor", "Mia"), image: pngImage(), replacing: nil)
        _ = try store.save(draft: draft("Harbor", "Alex"), image: pngImage(), replacing: nil)
        _ = try store.save(draft: draft("Northwind", "Zoe", number: "12 34"), image: pngImage(), replacing: nil)
        let cards = try store.allCards()
        XCTAssertEqual(cards.map(\.programName), ["Harbor", "Harbor", "Northwind"])
        XCTAssertEqual(cards.map(\.memberName), ["Alex", "Mia", "Zoe"])
        XCTAssertEqual(cards[2].displayNumber, "12 34")
        XCTAssertEqual(cards[2].payload, "1234")
        XCTAssertEqual(cards[2].expiryDisplay, "08/2028")
        XCTAssertEqual(cards[2].note, "private")
    }

    func testReplaceDeletesTheOldFileOnlyAfterSave() throws {
        let (store, _) = try temporaryStore()
        let id = try store.save(draft: draft("Harbor", "Alex"), image: pngImage(), replacing: nil)
        let original = try store.allCards()[0].imageFilename
        let replacement = jpegImage()
        _ = try store.save(draft: draft("Harbor", "Alex", number: "999"), image: replacement, replacing: id)
        let cards = try store.allCards()
        XCTAssertEqual(cards.count, 1)
        XCTAssertEqual(cards[0].id, id)
        XCTAssertEqual(cards[0].cardNumber, "999")
        XCTAssertNotEqual(cards[0].imageFilename, original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.imageURL(filename: original).path))
        XCTAssertTrue(store.imageIsReadable(filename: cards[0].imageFilename))
    }

    func testTempImageMovesIntoImagesOnSaveAndRemovesOnCancel() throws {
        let (store, _) = try temporaryStore()
        let cancelled = try store.writeTempImage(pngImage())
        XCTAssertTrue(FileManager.default.fileExists(atPath: cancelled.path))
        store.removeTempImage(at: cancelled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelled.path))

        let savedTemp = try store.writeTempImage(jpegImage())
        XCTAssertTrue(FileManager.default.fileExists(atPath: savedTemp.path))
        let id = try store.save(draft: draft("Harbor", "Alex"), tempImageURL: savedTemp, replacing: nil)
        XCTAssertFalse(FileManager.default.fileExists(atPath: savedTemp.path))
        let cards = try store.allCards()
        XCTAssertEqual(cards.count, 1)
        XCTAssertEqual(cards[0].id, id)
        XCTAssertTrue(store.imageIsReadable(filename: cards[0].imageFilename))
        XCTAssertTrue(cards[0].imageFilename.hasSuffix(".jpg"))
    }

    func testEditKeepingExistingImageDoesNotRewriteImageFile() throws {
        let (store, _) = try temporaryStore()
        let id = try store.save(draft: draft("Harbor", "Alex"), image: pngImage(), replacing: nil)
        let originalFilename = try store.allCards()[0].imageFilename
        let originalURL = store.imageURL(filename: originalFilename)
        let originalInode = try FileManager.default.attributesOfItem(atPath: originalURL.path)[.systemFileNumber] as? NSNumber

        _ = try store.save(draft: draft("Harbor", "Alex", number: "5678"), keepingExistingImageFor: id)
        let updated = try store.allCards()[0]
        XCTAssertEqual(updated.cardNumber, "5678")
        XCTAssertEqual(updated.imageFilename, originalFilename)
        let updatedInode = try FileManager.default.attributesOfItem(atPath: originalURL.path)[.systemFileNumber] as? NSNumber
        XCTAssertEqual(updatedInode, originalInode)
    }

    func testInitSweepsStaleFilesFromTempDirectory() throws {
        let (store, directory) = try temporaryStore()
        let stale = try store.writeTempImage(pngImage())
        XCTAssertTrue(FileManager.default.fileExists(atPath: stale.path))
        _ = try CardStore(directory: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
    }

    func testImageIsReadableRejectsCorruptFile() throws {
        let (store, _) = try temporaryStore()
        let badFilename = "corrupt.jpg"
        try Data([1, 2, 3, 4]).write(to: store.imageURL(filename: badFilename))
        XCTAssertFalse(store.imageIsReadable(filename: badFilename))
    }

    func testDeleteRemovesTheRecordEvenIfNoted() throws {
        let (store, _) = try temporaryStore()
        let id = try store.save(draft: draft("Harbor", "Alex"), image: pngImage(), replacing: nil)
        let filename = try store.allCards()[0].imageFilename
        try store.delete(ids: [id])
        XCTAssertTrue(try store.allCards().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.imageURL(filename: filename).path))
    }

    func testInvalidDraftDoesNotWrite() throws {
        let (store, _) = try temporaryStore()
        XCTAssertThrowsError(try store.save(draft: draft(" ", "Alex"), image: pngImage(), replacing: nil))
        XCTAssertTrue(try store.allCards().isEmpty)
    }

    func testQRCodeTemplatePersistsAndSyncsExactPayload() throws {
        let (store, directory) = try temporaryStore()
        let qrPayload = "https://loyalty.example.com/u/Alex Lind?id=9988"
        let qrDraft = CardDraft(
            programName: "Coffee Co",
            memberName: "Alex",
            cardNumber: qrPayload,
            expiryMonth: 5,
            expiryYear: 2029,
            note: "QR pass",
            template: .qrCode
        )
        let cardID = try store.save(draft: qrDraft, image: pngImage(), replacing: nil)

        let reopened = try CardStore(directory: directory)
        let saved = try XCTUnwrap(try reopened.allCards().first { $0.id == cardID })
        XCTAssertEqual(saved.template, .qrCode)
        XCTAssertEqual(saved.payload, qrPayload)
        XCTAssertEqual(saved.syncDTO().template, .qrCode)
        XCTAssertEqual(saved.syncDTO().payload, qrPayload)

        // Switching template while keeping existing image updates persistence and revision
        var switchedDraft = qrDraft
        switchedDraft.cardNumber = "4539 2218 0041"
        switchedDraft.template = .barcode
        _ = try reopened.save(draft: switchedDraft, keepingExistingImageFor: cardID)

        let updated = try XCTUnwrap(try reopened.allCards().first { $0.id == cardID })
        XCTAssertEqual(updated.template, .barcode)
        XCTAssertEqual(updated.payload, "453922180041")
    }

    func testReorderCardsPersistsAcrossReopenAndPreservesOrderOnEditAddDelete() throws {
        let (store, directory) = try temporaryStore()
        let harborID = try store.save(draft: draft("Harbor", "Alex"), image: pngImage(), replacing: nil)
        let alphaID = try store.save(draft: draft("Alpha", "Mia"), image: pngImage(), replacing: nil)
        let northwindID = try store.save(draft: draft("Northwind", "Zoe"), image: pngImage(), replacing: nil)

        // Default alphabetical order before any custom reorder.
        XCTAssertEqual(try store.allCards().map(\.id), [alphaID, harborID, northwindID])

        // Reorder to [Northwind, Alpha, Harbor] and verify persistence across reopening the store.
        try store.reorderCards(orderedIDs: [northwindID, alphaID, harborID])
        XCTAssertEqual(try store.allCards().map(\.id), [northwindID, alphaID, harborID])
        XCTAssertEqual(try store.allCards().map(\.sortOrder), [0, 1, 2])

        let reopened = try CardStore(directory: directory)
        XCTAssertEqual(try reopened.allCards().map(\.id), [northwindID, alphaID, harborID])
        XCTAssertEqual(try reopened.allCards().map(\.sortOrder), [0, 1, 2])

        // Editing a card keeps its custom position regardless of its new alphabetical name.
        _ = try reopened.save(draft: draft("Zeta", "Mia", number: "9999"), keepingExistingImageFor: alphaID)
        XCTAssertEqual(try reopened.allCards().map(\.id), [northwindID, alphaID, harborID])

        _ = try reopened.save(draft: draft("Aardvark", "Zoe"), image: jpegImage(), replacing: northwindID)
        XCTAssertEqual(try reopened.allCards().map(\.id), [northwindID, alphaID, harborID])

        // Adding a new card after custom ordering appends it to the end.
        let addedID = try reopened.save(draft: draft("AAA First Alphabetically", "Sam"), image: pngImage(), replacing: nil)
        XCTAssertEqual(try reopened.allCards().map(\.id), [northwindID, alphaID, harborID, addedID])
        XCTAssertEqual(try reopened.allCards().map(\.sortOrder), [0, 1, 2, 3])

        // Deleting a card preserves the relative order of remaining cards.
        try reopened.delete(ids: [alphaID])
        XCTAssertEqual(try reopened.allCards().map(\.id), [northwindID, harborID, addedID])

        // Reordering with a partial ID list places specified cards first and appends remaining cards.
        try reopened.reorderCards(orderedIDs: [addedID])
        let finalStore = try CardStore(directory: directory)
        XCTAssertEqual(try finalStore.allCards().map(\.id), [addedID, northwindID, harborID])
        XCTAssertEqual(try finalStore.allCards().map(\.sortOrder), [0, 1, 2])
    }

    func testNewStoreStampsCurrentSchemaVersionWithoutCreatingBackup() throws {
        let directory = makeTemporaryDirectory()
        let store = try CardStore(directory: directory)
        _ = try store.save(draft: draft("Harbor", "Alex"), image: pngImage(), replacing: nil)

        let storeURL = directory.appending(path: "store.sqlite")
        XCTAssertEqual(try readSQLiteUserVersion(at: storeURL), CardStore.currentSchemaVersion)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.backupsDirectory.path))

        // Reopening at the same schema version does not create redundant backups.
        _ = try CardStore(directory: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.backupsDirectory.path))
    }

    func testUpgradingOlderOrUnversionedStoreCreatesReadableBackupAndPreservesCustomFields() throws {
        let directory = makeTemporaryDirectory()
        let storeURL = directory.appending(path: "store.sqlite")

        let initial = try CardStore(directory: directory)
        var qrDraft = draft("The Butchery Club", "Alex")
        qrDraft.template = .qrCode
        let firstID = try initial.save(draft: qrDraft, image: pngImage(), replacing: nil)
        let secondID = try initial.save(draft: draft("Alpha", "Alex"), image: pngImage(), replacing: nil)
        try initial.reorderCards(orderedIDs: [firstID, secondID])

        // Simulate a pre-safeguard store (PRAGMA user_version = 0).
        try writeSQLiteUserVersion(0, at: storeURL)
        XCTAssertEqual(try readSQLiteUserVersion(at: storeURL), 0)

        // Opening at currentSchemaVersion takes a standalone backup and stamps currentSchemaVersion.
        let upgraded = try CardStore(directory: directory)
        XCTAssertEqual(try readSQLiteUserVersion(at: storeURL), CardStore.currentSchemaVersion)

        let cards = try upgraded.allCards()
        XCTAssertEqual(cards.map(\.id), [firstID, secondID])
        XCTAssertEqual(cards.map(\.sortOrder), [0, 1])
        XCTAssertEqual(cards[0].template, .qrCode)

        let backups = try FileManager.default.contentsOfDirectory(
            at: upgraded.backupsDirectory,
            includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "sqlite" }
        XCTAssertEqual(backups.count, 1)
        XCTAssertTrue(backups[0].lastPathComponent.hasPrefix("store-v0-"))

        // Verify the standalone backup itself is a valid SQLite copy containing all cards.
        let restoreDir = makeTemporaryDirectory()
        try FileManager.default.createDirectory(at: restoreDir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: backups[0], to: restoreDir.appending(path: "store.sqlite"))
        let restored = try CardStore(directory: restoreDir)
        let restoredCards = try restored.allCards()
        XCTAssertEqual(restoredCards.map(\.programName), ["The Butchery Club", "Alpha"])
        XCTAssertEqual(restoredCards[0].template, .qrCode)
        XCTAssertEqual(restoredCards.map(\.sortOrder), [0, 1])
    }

    func testOpeningNewerSchemaRefusesDowngradeAndLeavesStoreUntouched() throws {
        let directory = makeTemporaryDirectory()
        let storeURL = directory.appending(path: "store.sqlite")

        let modern = try CardStore(directory: directory, schemaVersion: CardStore.currentSchemaVersion + 1)
        var qrDraft = draft("The Butchery Club", "Alex")
        qrDraft.template = .qrCode
        let id = try modern.save(draft: qrDraft, image: pngImage(), replacing: nil)
        try modern.reorderCards(orderedIDs: [id])
        XCTAssertEqual(try readSQLiteUserVersion(at: storeURL), CardStore.currentSchemaVersion + 1)

        // An older build (supporting only currentSchemaVersion) must refuse to open it.
        XCTAssertThrowsError(try CardStore(directory: directory, schemaVersion: CardStore.currentSchemaVersion)) { error in
            XCTAssertEqual(
                error as? CardStoreError,
                .newerDatabaseSchema(
                    found: CardStore.currentSchemaVersion + 1,
                    supported: CardStore.currentSchemaVersion
                )
            )
        }

        // Database remains untouched and opens cleanly with the newer build.
        let reopened = try CardStore(directory: directory, schemaVersion: CardStore.currentSchemaVersion + 1)
        let cards = try reopened.allCards()
        XCTAssertEqual(cards.count, 1)
        XCTAssertEqual(cards[0].template, .qrCode)
        XCTAssertEqual(cards[0].sortOrder, 0)
    }

    func testPreMigrationBackupsArePrunedToRetentionLimit() throws {
        let directory = makeTemporaryDirectory()
        let storeURL = directory.appending(path: "store.sqlite")
        let initial = try CardStore(directory: directory, schemaVersion: 1)
        _ = try initial.save(draft: draft("Harbor", "Alex"), image: pngImage(), replacing: nil)

        for version in Int32(2)...Int32(8) {
            _ = try CardStore(directory: directory, schemaVersion: version)
            XCTAssertEqual(try readSQLiteUserVersion(at: storeURL), version)
        }

        let backups = try FileManager.default.contentsOfDirectory(
            at: initial.backupsDirectory,
            includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "sqlite" }
        XCTAssertEqual(backups.count, CardStore.maxRetainedBackups)
    }

    private func makeTemporaryDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
        }
        return directory
    }
}
