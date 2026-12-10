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
        let long = PrintCandidate(programName: "Harbor", memberName: "Alex", imageAvailable: true, displayNumber: String(repeating: "A", count: 27))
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
        let card = PrintCandidate(programName: "P", memberName: "M", imageAvailable: false, displayNumber: String(repeating: "A", count: 27))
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

    func testEligibilityAndCompatibleTemplatesVaryByTemplateWidth() {
        let twentyAlpha = PrintCandidate(
            programName: "Club",
            memberName: "Alex",
            imageAvailable: true,
            displayNumber: String(repeating: "A", count: 20)
        )
        XCTAssertFalse(isPrintEligible([twentyAlpha], template: .pocketPage))
        XCTAssertTrue(isPrintEligible([twentyAlpha], template: .compact))
        XCTAssertTrue(isPrintEligible([twentyAlpha], template: .standardID1))
        XCTAssertEqual(compatibleTemplates(for: [twentyAlpha]), [.compact, .standardID1])
        XCTAssertTrue(isPrintActionAvailable([twentyAlpha]))

        let twentyFourDigits = PrintCandidate(
            programName: "Numeric Club",
            memberName: "Alex",
            imageAvailable: true,
            displayNumber: String(repeating: "5", count: 24)
        )
        XCTAssertEqual(compatibleTemplates(for: [twentyFourDigits]), PrintTemplate.builtIn)

        let twentySixAlpha = PrintCandidate(
            programName: "Club",
            memberName: "Alex",
            imageAvailable: true,
            displayNumber: String(repeating: "A", count: 26)
        )
        XCTAssertEqual(compatibleTemplates(for: [twentySixAlpha]), [.standardID1])
        XCTAssertTrue(isPrintActionAvailable([twentySixAlpha]))

        let twentySevenAlpha = PrintCandidate(
            programName: "Club",
            memberName: "Alex",
            imageAvailable: true,
            displayNumber: String(repeating: "A", count: 27)
        )
        XCTAssertEqual(compatibleTemplates(for: [twentySevenAlpha]), [])
        XCTAssertFalse(isPrintActionAvailable([twentySevenAlpha]))

        let missingImage = PrintCandidate(
            programName: "Club",
            memberName: "Alex",
            imageAvailable: false,
            displayNumber: "1234"
        )
        XCTAssertEqual(compatibleTemplates(for: [missingImage]), [])
        XCTAssertFalse(isPrintActionAvailable([missingImage]))

        let qrLongURL = PrintCandidate(
            programName: "QR Club",
            memberName: "Alex",
            imageAvailable: true,
            displayNumber: "https://loyalty.example.com/members/alex-lind?id=1234567890&tier=platinum",
            template: .qrCode
        )
        XCTAssertEqual(compatibleTemplates(for: [qrLongURL]), PrintTemplate.builtIn)
        XCTAssertTrue(isPrintActionAvailable([qrLongURL]))
    }
}
