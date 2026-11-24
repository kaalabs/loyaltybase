import XCTest
@testable import LoyaltyBaseCore

final class EditorModelTests: XCTestCase {
    private func model() -> EditorModel {
        var model = EditorModel()
        model.draft = CardDraft(programName: "Northwind", memberName: "Alex", cardNumber: "1234", expiryMonth: nil, expiryYear: nil, note: "")
        return model
    }

    func testBlankTokenDoesNotClearTheGrid() {
        var model = model()
        model.slots = [DownloadSlot(result: ImageSearchResult(title: "Card", imageURL: URL(string: "https://example.com/a.jpg")!), prepared: nil, failed: false)]
        XCTAssertNil(model.beginSearch(token: "  "))
        XCTAssertEqual(model.searchMessage, "Add a Brave Search API token in Settings to search for card images.")
        XCTAssertEqual(model.slots.count, 1)
    }

    func testFailureKeepsTheGridAndSuccessReplacesIt() {
        var model = model()
        let first = ImageSearchResult(title: "One", imageURL: URL(string: "https://example.com/one.jpg")!)
        model.apply(.success(results: [first], message: nil))
        model.apply(.failure(message: "The image search failed. Check the connection and try again."))
        XCTAssertEqual(model.slots.map(\.result.title), ["One"])
        XCTAssertEqual(model.searchMessage, "The image search failed. Check the connection and try again.")
        let second = ImageSearchResult(title: "Two", imageURL: URL(string: "https://example.com/two.jpg")!)
        model.apply(.success(results: [second], message: nil))
        XCTAssertEqual(model.slots.map(\.result.title), ["Two"])
    }

    func testChooseRequiresADecodedImage() {
        var model = model()
        let url = URL(string: "https://example.com/two.jpg")!
        model.apply(.success(results: [ImageSearchResult(title: "Two", imageURL: url)], message: nil))
        model.choose(url: url)
        XCTAssertNil(model.chosen)
        XCTAssertFalse(model.canSave)
        let prepared = PreparedImage(data: Data([1, 2, 3]), fileExtension: "jpg")
        model.noteDownload(url: url, prepared: prepared)
        model.choose(url: url)
        XCTAssertEqual(model.chosen, prepared)
        XCTAssertTrue(model.canSave)
        XCTAssertNil(model.validationMessage)
    }

    func testDownloadFailureCannotBeChosen() {
        var model = model()
        let url = URL(string: "https://example.com/two.jpg")!
        model.apply(.success(results: [ImageSearchResult(title: "Two", imageURL: url)], message: nil))
        model.noteDownload(url: url, prepared: nil)
        XCTAssertTrue(model.slots[0].failed)
        model.choose(url: url)
        XCTAssertNil(model.chosen)
    }
}
