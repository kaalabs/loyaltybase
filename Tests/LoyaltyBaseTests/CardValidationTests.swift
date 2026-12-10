import XCTest
@testable import LoyaltyBaseCore

final class CardValidationTests: XCTestCase {
    private func draft(
        program: String = "Northwind Market",
        member: String = "Alex Lind",
        number: String = "4539 2218 0041",
        month: Int? = nil,
        year: Int? = nil,
        note: String = ""
    ) -> CardDraft {
        CardDraft(programName: program, memberName: member, cardNumber: number, expiryMonth: month, expiryYear: year, note: note)
    }

    func testValidDraftWithImage() {
        let result = validate(draft: draft(month: 8, year: 2028), hasImage: true)
        XCTAssertTrue(result.isValid)
        XCTAssertNil(result.message)
        XCTAssertEqual(expiryDisplay(month: 8, year: 2028), "08/2028")
    }

    func testPastExpiryIsValid() {
        XCTAssertTrue(validate(draft: draft(month: 1, year: 2000), hasImage: true).isValid)
    }

    func testEmptyAndLongNames() {
        XCTAssertEqual(validate(draft: draft(program: "  "), hasImage: true).message, "Enter a program name of 1 to 80 characters.")
        XCTAssertTrue(validate(draft: draft(program: String(repeating: "a", count: 80)), hasImage: true).isValid)
        XCTAssertEqual(validate(draft: draft(program: String(repeating: "a", count: 81)), hasImage: true).message, "Enter a program name of 1 to 80 characters.")
        XCTAssertEqual(validate(draft: draft(member: " "), hasImage: true).message, "Enter a member name of 1 to 80 characters.")
        XCTAssertEqual(validate(draft: draft(member: String(repeating: "b", count: 81)), hasImage: true).message, "Enter a member name of 1 to 80 characters.")
    }

    func testCardNumberRules() {
        XCTAssertEqual(validate(draft: draft(number: "   "), hasImage: true).message, "Use 1 to 48 printable characters.")
        XCTAssertTrue(validate(draft: draft(number: String(repeating: "1", count: 48)), hasImage: true).isValid)
        XCTAssertEqual(validate(draft: draft(number: String(repeating: "1", count: 49)), hasImage: true).message, "Use 1 to 48 printable characters.")
        XCTAssertEqual(validate(draft: draft(number: "12\u{00E5}"), hasImage: true).message, "Use 1 to 48 printable characters.")
    }

    func testNoteLimit() {
        XCTAssertTrue(validate(draft: draft(note: String(repeating: "n", count: 2000)), hasImage: true).isValid)
        XCTAssertEqual(validate(draft: draft(note: String(repeating: "n", count: 2001)), hasImage: true).message, "Use at most 2000 characters for the note.")
    }

    func testExpiryPairs() {
        XCTAssertFalse(validate(draft: draft(month: 8, year: nil), hasImage: true).isValid)
        XCTAssertFalse(validate(draft: draft(month: nil, year: 2028), hasImage: true).isValid)
        XCTAssertFalse(validate(draft: draft(month: 0, year: 2028), hasImage: true).isValid)
        XCTAssertFalse(validate(draft: draft(month: 13, year: 2028), hasImage: true).isValid)
        XCTAssertFalse(validate(draft: draft(month: 8, year: 0), hasImage: true).isValid)
        XCTAssertFalse(validate(draft: draft(month: 8, year: 10000), hasImage: true).isValid)
    }

    func testUnparsableExpiryTextIsNotAbsent() {
        let words = parsedExpiry(monthText: "March", yearText: "next")
        guard case let .invalid(wordMonth, wordYear) = words else {
            return XCTFail("unparsable expiry was treated as \(words)")
        }
        XCTAssertFalse(wordMonth == nil && wordYear == nil)
        XCTAssertEqual(validate(draft: draft(month: wordMonth, year: wordYear), hasImage: true).message, Copy.expiry)

        let mixed = parsedExpiry(monthText: "March", yearText: "2027")
        guard case let .invalid(mixedMonth, mixedYear) = mixed else {
            return XCTFail("unparsable expiry was treated as \(mixed)")
        }
        XCTAssertFalse(mixedMonth == nil && mixedYear == nil)
        XCTAssertEqual(validate(draft: draft(month: mixedMonth, year: mixedYear), hasImage: true).message, Copy.expiry)

        XCTAssertEqual(parsedExpiry(monthText: "  ", yearText: ""), .absent)
        XCTAssertEqual(parsedExpiry(monthText: "8", yearText: "2028"), .date(month: 8, year: 2028))
        XCTAssertEqual(parsedExpiry(monthText: "1", yearText: "1"), .date(month: 1, year: 1))
        XCTAssertEqual(parsedExpiry(monthText: "12", yearText: "9999"), .date(month: 12, year: 9999))
        XCTAssertNotEqual(parsedExpiry(monthText: "8", yearText: ""), .absent)
        XCTAssertNotEqual(parsedExpiry(monthText: "", yearText: "2028"), .absent)
        XCTAssertNotEqual(parsedExpiry(monthText: "13", yearText: "2028"), .absent)
        XCTAssertNotEqual(parsedExpiry(monthText: "8", yearText: "10000"), .absent)
        XCTAssertTrue(validate(draft: draft(month: nil, year: nil), hasImage: true).isValid)
    }

    func testMissingImageIsLast() {
        let result = validate(draft: draft(), hasImage: false)
        XCTAssertEqual(result.message, "Choose a card image.")
        XCTAssertFalse(result.isValid)
    }

    func testFirstFailureWins() {
        let result = validate(draft: draft(program: "", member: "", number: ""), hasImage: false)
        XCTAssertEqual(result.message, "Enter a program name of 1 to 80 characters.")
    }

    func testQRCodeTemplateAllowsLongPayloadsSpacesAndUTF8() throws {
        let url = "https://loyalty.example.com/member/caf\u{00E9}?id=12345&token=abcdef0123456789"
        let qrDraft = CardDraft(
            programName: "Cafe Club",
            memberName: "Alex Lind",
            cardNumber: url,
            expiryMonth: nil,
            expiryYear: nil,
            note: "",
            template: .qrCode
        )
        XCTAssertTrue(validate(draft: qrDraft, hasImage: true).isValid)

        let maxLenDraft = CardDraft(
            programName: "Cafe Club",
            memberName: "Alex Lind",
            cardNumber: String(repeating: "Q", count: maxQRCodePayloadLength),
            expiryMonth: nil,
            expiryYear: nil,
            note: "",
            template: .qrCode
        )
        XCTAssertTrue(validate(draft: maxLenDraft, hasImage: true).isValid)

        let tooLongDraft = CardDraft(
            programName: "Cafe Club",
            memberName: "Alex Lind",
            cardNumber: String(repeating: "Q", count: maxQRCodePayloadLength + 1),
            expiryMonth: nil,
            expiryYear: nil,
            note: "",
            template: .qrCode
        )
        XCTAssertEqual(validate(draft: tooLongDraft, hasImage: true).message, Copy.qrCodePayload)

        let emptyDraft = CardDraft(
            programName: "Cafe Club",
            memberName: "Alex Lind",
            cardNumber: "   ",
            expiryMonth: nil,
            expiryYear: nil,
            note: "",
            template: .qrCode
        )
        XCTAssertEqual(validate(draft: emptyDraft, hasImage: true).message, Copy.qrCodePayload)

        let legacyJSON = Data("""
        {"programName":"Northwind","memberName":"Alex","cardNumber":"1234","note":""}
        """.utf8)
        let decodedLegacy = try JSONDecoder().decode(CardDraft.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.template, .barcode)
    }
}
