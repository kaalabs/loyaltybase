import XCTest
@testable import LoyaltyBaseCore

@MainActor
final class CardStoreTests: XCTestCase {
    private func temporaryStore() throws -> CardStore {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        return try CardStore(directory: directory)
    }

    private func image() -> PreparedImage {
        PreparedImage(data: Data([0x89, 0x50, 0x4E, 0x47]), fileExtension: "png")
    }

    private func draft(_ program: String, _ member: String, number: String = "1234") -> CardDraft {
        CardDraft(programName: program, memberName: member, cardNumber: number, expiryMonth: 8, expiryYear: 2028, note: " private ")
    }

    func testSortAndPayload() throws {
        let store = try temporaryStore()
        _ = try store.save(draft: draft("Harbor", "Mia"), image: image(), replacing: nil)
        _ = try store.save(draft: draft("Harbor", "Alex"), image: image(), replacing: nil)
        _ = try store.save(draft: draft("Northwind", "Zoe", number: "12 34"), image: image(), replacing: nil)
        let cards = try store.allCards()
        XCTAssertEqual(cards.map(\.programName), ["Harbor", "Harbor", "Northwind"])
        XCTAssertEqual(cards.map(\.memberName), ["Alex", "Mia", "Zoe"])
        XCTAssertEqual(cards[2].displayNumber, "12 34")
        XCTAssertEqual(cards[2].payload, "1234")
        XCTAssertEqual(cards[2].expiryDisplay, "08/2028")
        XCTAssertEqual(cards[2].note, "private")
    }

    func testReplaceDeletesTheOldFileOnlyAfterSave() throws {
        let store = try temporaryStore()
        let id = try store.save(draft: draft("Harbor", "Alex"), image: image(), replacing: nil)
        let original = try store.allCards()[0].imageFilename
        let replacement = PreparedImage(data: Data([1, 2, 3, 4]), fileExtension: "jpg")
        _ = try store.save(draft: draft("Harbor", "Alex", number: "999"), image: replacement, replacing: id)
        let cards = try store.allCards()
        XCTAssertEqual(cards.count, 1)
        XCTAssertEqual(cards[0].id, id)
        XCTAssertEqual(cards[0].cardNumber, "999")
        XCTAssertNotEqual(cards[0].imageFilename, original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.imageURL(filename: original).path))
        XCTAssertTrue(store.imageIsReadable(filename: cards[0].imageFilename) || FileManager.default.fileExists(atPath: store.imageURL(filename: cards[0].imageFilename).path))
    }

    func testDeleteRemovesTheRecordEvenIfNoted() throws {
        let store = try temporaryStore()
        let id = try store.save(draft: draft("Harbor", "Alex"), image: image(), replacing: nil)
        let filename = try store.allCards()[0].imageFilename
        try store.delete(ids: [id])
        XCTAssertTrue(try store.allCards().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.imageURL(filename: filename).path))
    }

    func testInvalidDraftDoesNotWrite() throws {
        let store = try temporaryStore()
        XCTAssertThrowsError(try store.save(draft: draft(" ", "Alex"), image: image(), replacing: nil))
        XCTAssertTrue(try store.allCards().isEmpty)
    }
}
