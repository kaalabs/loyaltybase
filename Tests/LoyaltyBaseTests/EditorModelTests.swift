import XCTest
@testable import LoyaltyBaseCore

final class EditorModelTests: XCTestCase {
    private func model() -> EditorModel {
        var model = EditorModel()
        model.draft = CardDraft(programName: "Northwind", memberName: "Alex", cardNumber: "1234", expiryMonth: nil, expiryYear: nil, note: "")
        return model
    }

    func testBlankAPIKeyDoesNotClearTheGrid() {
        var model = model()
        model.slots = [DownloadSlot(result: ImageSearchResult(title: "Card", imageURL: URL(string: "https://example.com/a.jpg")!), prepared: nil, failed: false)]
        XCTAssertNil(model.beginSearch(apiKey: "  "))
        XCTAssertEqual(model.searchMessage, "Add a Gemini API key in Settings to search for card images.")
        XCTAssertEqual(model.slots.count, 1)
    }

    func testBeginSearchClearsPreviousSearchMessage() {
        var model = model()
        model.searchMessage = Copy.tokenMissing
        let program = model.beginSearch(apiKey: "AIzaValidKey")
        XCTAssertEqual(program, "Northwind")
        XCTAssertNil(model.searchMessage)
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

    func testApplyAIRankingReordersMarksBestAndAutoSelects() {
        var model = model()
        let u0 = URL(string: "https://example.com/0.jpg")!
        let u1 = URL(string: "https://example.com/1.jpg")!
        let u2 = URL(string: "https://example.com/2.jpg")!
        model.apply(.success(results: [
            ImageSearchResult(title: "Low", imageURL: u0),
            ImageSearchResult(title: "Broken", imageURL: u1),
            ImageSearchResult(title: "Best", imageURL: u2),
        ], message: nil))

        let img0 = PreparedImage(data: Data([1, 2]), fileExtension: "jpg")
        let img2 = PreparedImage(data: Data([3, 4]), fileExtension: "png")
        model.noteDownload(url: u0, prepared: img0)
        model.noteDownload(url: u1, prepared: nil)
        model.noteDownload(url: u2, prepared: img2)

        // downloadedIndices maps candidate 0 -> slot 0, candidate 1 -> slot 2
        let picked = model.applyAIRanking([
            RankedCandidate(index: 1, score: 94, reason: "Official flat card art"),
            RankedCandidate(index: 0, score: 40, reason: "Cluttered photo"),
        ], downloadedIndices: [0, 2])

        XCTAssertEqual(picked, u2)
        XCTAssertEqual(model.chosen, img2)
        XCTAssertEqual(model.slots.map(\.result.imageURL), [u2, u0, u1])
        XCTAssertTrue(model.slots[0].isAIPick)
        XCTAssertEqual(model.slots[0].aiScore, 94)
        XCTAssertEqual(model.slots[0].aiReason, "Official flat card art")
        XCTAssertFalse(model.slots[1].isAIPick)
        XCTAssertEqual(model.slots[1].aiScore, 40)
        XCTAssertTrue(model.slots[2].failed)
    }
}
