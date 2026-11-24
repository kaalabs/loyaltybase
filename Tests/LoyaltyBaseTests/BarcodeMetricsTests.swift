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
}
