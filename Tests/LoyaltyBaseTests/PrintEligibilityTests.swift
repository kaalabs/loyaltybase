import XCTest
@testable import LoyaltyBaseCore

final class PrintEligibilityTests: XCTestCase {
    func testReadablePrintableCardIsEligible() {
        let cards = [PrintCandidate(programName: "Northwind", memberName: "Alex", imageAvailable: true, displayNumber: "1234")]
        XCTAssertTrue(isPrintEligible(cards))
        XCTAssertEqual(printBlocks(cards), [])
    }

    func testMissingImageAndLongNumber() {
        let missing = PrintCandidate(programName: "Harbor", memberName: "Mia", imageAvailable: false, displayNumber: "1234")
        let long = PrintCandidate(programName: "Harbor", memberName: "Alex", imageAvailable: true, displayNumber: String(repeating: "9", count: 27))
        XCTAssertFalse(isPrintEligible([missing]))
        XCTAssertFalse(isPrintEligible([long]))
        XCTAssertEqual(printBlocks([missing, long]), [
            PrintBlock(programName: "Harbor", memberName: "Mia", imageMissing: true, barcodeTooLong: false),
            PrintBlock(programName: "Harbor", memberName: "Alex", imageMissing: false, barcodeTooLong: true)
        ])
        XCTAssertFalse(isPrintEligible([
            PrintCandidate(programName: "Ok", memberName: "Alex", imageAvailable: true, displayNumber: "1"),
            long
        ]))
    }

    func testEmptySelectionIsNotEligible() {
        XCTAssertFalse(isPrintEligible([]))
    }

    func testBothFailuresOnOneCard() {
        let card = PrintCandidate(programName: "P", memberName: "M", imageAvailable: false, displayNumber: String(repeating: "9", count: 27))
        XCTAssertEqual(printBlocks([card]), [PrintBlock(programName: "P", memberName: "M", imageMissing: true, barcodeTooLong: true)])
    }

    func testDeleteConfirmation() {
        XCTAssertEqual(deleteConfirmation(programNames: ["Northwind Market"]), "Delete Northwind Market?")
        XCTAssertEqual(deleteConfirmation(programNames: ["A", "B"]), "Delete 2 cards?")
    }

    func testEAN13IsNotTooLong() {
        let card = PrintCandidate(programName: "Albert Heijn", memberName: "Alex", imageAvailable: true, displayNumber: "2621100000004")
        XCTAssertTrue(isPrintEligible([card]))
        XCTAssertEqual(printBlocks([card]), [])
    }
}
