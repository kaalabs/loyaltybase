import XCTest
@testable import LoyaltyBaseCore

final class BarcodeMetricsTests: XCTestCase {
    func testSpacesAreRemovedAndHyphenStays() {
        XCTAssertEqual(barcodePayload(displayNumber: "4539 2218 0041"), "453922180041")
        XCTAssertEqual(barcodePayload(displayNumber: "12-34 56"), "12-3456")
    }

    func testModuleFormulaAndPrintLimit() {
        let short = barcodeMetrics(displayNumber: String(repeating: "A", count: 26))
        XCTAssertEqual(short.moduleCount, 11 * 26 + 55)
        XCTAssertEqual(short.moduleWidthMillimetres, 85.60 / Double(11 * 26 + 55), accuracy: 0.0000001)
        XCTAssertGreaterThanOrEqual(short.moduleWidthMillimetres, 0.25)
        XCTAssertTrue(short.isPrintable)

        let long = barcodeMetrics(displayNumber: String(repeating: "B", count: 27))
        XCTAssertEqual(long.moduleCount, 11 * 27 + 55)
        XCTAssertLessThan(long.moduleWidthMillimetres, 0.25)
        XCTAssertFalse(long.isPrintable)
    }

    func testValidThirteenDigitsAreEAN13() {
        let plain = barcodeMetrics(displayNumber: "2621100000004")
        XCTAssertEqual(plain.kind, .ean13)
        XCTAssertEqual(plain.payload, "2621100000004")
        XCTAssertEqual(plain.moduleCount, 113)
        XCTAssertEqual(plain.moduleWidthMillimetres, 85.60 / 113, accuracy: 0.0000001)
        XCTAssertTrue(plain.isPrintable)

        let spaced = barcodeMetrics(displayNumber: "2621 1000 0000 4")
        XCTAssertEqual(spaced.kind, .ean13)
        XCTAssertEqual(spaced.payload, "2621100000004")

        let badCheck = barcodeMetrics(displayNumber: "2621100000005")
        XCTAssertEqual(badCheck.kind, .code128)
        XCTAssertEqual(badCheck.moduleCount, 11 * 13 + 55)
        XCTAssertTrue(badCheck.isPrintable)

        let hyphen = barcodeMetrics(displayNumber: "262110000000-4")
        XCTAssertEqual(hyphen.kind, .code128)
        XCTAssertEqual(hyphen.payload, "262110000000-4")
    }
}
