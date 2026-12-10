import XCTest
@testable import LoyaltyBaseCore

final class BarcodeMetricsTests: XCTestCase {
    func testSpacesAreRemovedAndHyphenStays() {
        XCTAssertEqual(barcodePayload(displayNumber: "4539 2218 0041"), "453922180041")
        XCTAssertEqual(barcodePayload(displayNumber: "12-34 56"), "12-3456")
    }

    func testModuleFormulaAndPrintLimit() {
        let short = barcodeMetrics(displayNumber: String(repeating: "A", count: 22))
        XCTAssertEqual(short.moduleCount, 11 * 22 + 55)
        XCTAssertEqual(short.moduleWidthMillimetres, printCardWidthMillimetres / Double(11 * 22 + 55), accuracy: 0.0000001)
        XCTAssertGreaterThanOrEqual(short.moduleWidthMillimetres, 0.25)
        XCTAssertTrue(short.isPrintable)

        let long = barcodeMetrics(displayNumber: String(repeating: "B", count: 23))
        XCTAssertEqual(long.moduleCount, 11 * 23 + 55)
        XCTAssertLessThan(long.moduleWidthMillimetres, 0.25)
        XCTAssertFalse(long.isPrintable)
    }

    func testValidThirteenDigitsAreEAN13() {
        let plain = barcodeMetrics(displayNumber: "2621100000004")
        XCTAssertEqual(plain.kind, .ean13)
        XCTAssertEqual(plain.payload, "2621100000004")
        XCTAssertEqual(plain.moduleCount, 113)
        XCTAssertEqual(plain.moduleWidthMillimetres, printCardWidthMillimetres / 113, accuracy: 0.0000001)
        XCTAssertTrue(plain.isPrintable)

        let spaced = barcodeMetrics(displayNumber: "2621 1000 0000 4")
        XCTAssertEqual(spaced.kind, .ean13)
        XCTAssertEqual(spaced.payload, "2621100000004")

        let badCheck = barcodeMetrics(displayNumber: "2621100000005")
        XCTAssertEqual(badCheck.kind, .code128)
        XCTAssertEqual(badCheck.moduleCount, 143) // Start C + 6 pairs + Latch B + 1 digit + check + stop + 20 quiet
        XCTAssertTrue(badCheck.isPrintable)

        let hyphen = barcodeMetrics(displayNumber: "262110000000-4")
        XCTAssertEqual(hyphen.kind, .code128)
        XCTAssertEqual(hyphen.payload, "262110000000-4")
    }

    func testCode128SubsetCAllowsLongNumericLoyaltyNumbers() {
        let twentyDigits = "99887766554433221100"
        let pocketMetrics = barcodeMetrics(displayNumber: twentyDigits, template: .pocketPage)
        XCTAssertEqual(pocketMetrics.kind, .code128)
        // Start C (1) + 10 pairs (10) + check (1) = 12 * 11 + 13 stop + 20 quiet = 165 modules
        XCTAssertEqual(pocketMetrics.moduleCount, 165)
        XCTAssertGreaterThan(pocketMetrics.moduleWidthMillimetres, 0.38)
        XCTAssertTrue(pocketMetrics.isPrintable)

        // 48 digits (max validated card number length): Start C + 24 pairs + check = 26 * 11 + 13 + 20 = 319 modules
        let fortyEightDigits = String(repeating: "7", count: 48)
        let id1Metrics = barcodeMetrics(displayNumber: fortyEightDigits, template: .standardID1)
        XCTAssertEqual(id1Metrics.moduleCount, 319)
        XCTAssertTrue(id1Metrics.isPrintable) // 85.60 / 319 = 0.268 mm
        XCTAssertFalse(barcodeMetrics(displayNumber: fortyEightDigits, template: .compact).isPrintable) // 75 / 319 = 0.235 mm
    }

    func testBarcodePlacementSnapsToPrinterDotGridAndCapsGS1Magnification() throws {
        let dot300MM = 25.4 / 300.0
        for template in PrintTemplate.builtIn {
            let placement = try XCTUnwrap(
                barcodePlacement(kind: .ean13, symbolModuleCount: 95, cardWidthMillimetres: template.cardWidthMillimetres)
            )
            XCTAssertLessThanOrEqual(placement.moduleWidthMillimetres, ean13MaxModuleWidthMillimetres + 0.0001, template.id)
            XCTAssertGreaterThanOrEqual(placement.moduleWidthMillimetres, minimumPrintableModuleWidthMillimetres, template.id)
            let dotsAt300 = placement.moduleWidthMillimetres / dot300MM
            XCTAssertEqual(dotsAt300, dotsAt300.rounded(), accuracy: 0.0001, template.id)
            XCTAssertGreaterThanOrEqual(placement.leftQuietMillimetres, 11 * placement.moduleWidthMillimetres - 0.0001)
            XCTAssertGreaterThanOrEqual(placement.rightQuietMillimetres, 7 * placement.moduleWidthMillimetres - 0.0001)
            XCTAssertEqual(
                placement.leftQuietMillimetres - placement.rightQuietMillimetres,
                4 * placement.moduleWidthMillimetres,
                accuracy: 0.0001
            )
            XCTAssertEqual(
                placement.leftQuietMillimetres + placement.barsWidthMillimetres + placement.rightQuietMillimetres,
                template.cardWidthMillimetres,
                accuracy: 0.0001
            )
        }

        // Short Code 128 on Standard ID-1 caps at <= 0.60 mm and centers symmetrically
        let shortModules = try XCTUnwrap(code128Modules("1234"))
        let code128 = try XCTUnwrap(
            barcodePlacement(kind: .code128, symbolModuleCount: shortModules.count, cardWidthMillimetres: PrintTemplate.standardID1.cardWidthMillimetres)
        )
        XCTAssertLessThanOrEqual(code128.moduleWidthMillimetres, code128MaxModuleWidthMillimetres + 0.0001)
        XCTAssertEqual(code128.leftQuietMillimetres, code128.rightQuietMillimetres, accuracy: 0.0001)
        XCTAssertGreaterThanOrEqual(code128.leftQuietMillimetres, 10 * code128.moduleWidthMillimetres - 0.0001)
    }

    func testCode128PatternTableIntegrity() {
        XCTAssertEqual(code128Patterns.count, 107)
        let dataPatterns = code128Patterns.prefix(106)
        XCTAssertEqual(Set(dataPatterns).count, 106)
        for (index, pattern) in dataPatterns.enumerated() {
            XCTAssertEqual(pattern.count, 6, "Pattern \(index)")
            XCTAssertEqual(pattern.reduce(0, +), 11, "Pattern \(index)")
        }
        XCTAssertEqual(code128Patterns[106], [2, 3, 3, 1, 1, 1, 2])
        XCTAssertEqual(code128Patterns[106].reduce(0, +), 13)
    }

    func testPrintabilityThresholdsPerTemplate() {
        // Standard ID-1 (85.60 mm): 26 chars ok, 27 chars too long
        XCTAssertTrue(barcodeMetrics(displayNumber: String(repeating: "A", count: 26), template: .standardID1).isPrintable)
        XCTAssertFalse(barcodeMetrics(displayNumber: String(repeating: "A", count: 27), template: .standardID1).isPrintable)

        // Compact (75.00 mm): 22 chars ok, 23 chars too long
        XCTAssertTrue(barcodeMetrics(displayNumber: String(repeating: "A", count: 22), template: .compact).isPrintable)
        XCTAssertFalse(barcodeMetrics(displayNumber: String(repeating: "A", count: 23), template: .compact).isPrintable)

        // Pocket Page card (64.00 mm): 18 chars ok, 19 chars too long
        let pocketOk = barcodeMetrics(displayNumber: String(repeating: "A", count: 18), template: .pocketPage)
        XCTAssertTrue(pocketOk.isPrintable)
        XCTAssertGreaterThanOrEqual(pocketOk.moduleWidthMillimetres, 0.25)

        let pocketLong = barcodeMetrics(displayNumber: String(repeating: "A", count: 19), template: .pocketPage)
        XCTAssertFalse(pocketLong.isPrintable)
        XCTAssertLessThan(pocketLong.moduleWidthMillimetres, 0.25)

        // EAN-13 is printable on every built-in template
        for template in PrintTemplate.builtIn {
            let ean = barcodeMetrics(displayNumber: "2621100000004", template: template)
            XCTAssertEqual(ean.kind, .ean13)
            XCTAssertEqual(ean.moduleWidthMillimetres, template.cardWidthMillimetres / 113, accuracy: 0.0000001)
            XCTAssertTrue(ean.isPrintable, template.id)
        }
    }

    func testQRCodeMatrixOrientationAndMetricsAcrossTemplates() throws {
        XCTAssertEqual(qrCodePayload(displayNumber: "  MEMBER 123 \u{00E9}  "), "MEMBER 123 \u{00E9}")

        let payload = "https://loyalty.example.com/members/4539-2218-0041?tier=gold"
        let matrix = try XCTUnwrap(qrCodeMatrix(payload))
        XCTAssertGreaterThanOrEqual(matrix.size, 21)
        XCTAssertEqual(matrix.modules.count, matrix.size * matrix.size)

        // Verify the 3 QR finder pattern outer borders sit at top-left, top-right, and bottom-left
        // (and NOT bottom-right), confirming upright non-mirrored row ordering.
        func hasFinderCenter(row: Int, col: Int) -> Bool {
            matrix.isDark(row: row, column: col)
                && matrix.isDark(row: row - 1, column: col)
                && matrix.isDark(row: row + 1, column: col)
                && matrix.isDark(row: row, column: col - 1)
                && matrix.isDark(row: row, column: col + 1)
                && !matrix.isDark(row: row - 2, column: col)
                && !matrix.isDark(row: row + 2, column: col)
                && matrix.isDark(row: row - 3, column: col)
                && matrix.isDark(row: row + 3, column: col)
        }
        XCTAssertTrue(hasFinderCenter(row: 3, col: 3), "Top-left finder missing")
        XCTAssertTrue(hasFinderCenter(row: 3, col: matrix.size - 4), "Top-right finder missing")
        XCTAssertTrue(hasFinderCenter(row: matrix.size - 4, col: 3), "Bottom-left finder missing")
        XCTAssertFalse(hasFinderCenter(row: matrix.size - 4, col: matrix.size - 4), "Bottom-right should not have a finder")

        let dot300MM = 25.4 / 300.0
        for template in PrintTemplate.builtIn {
            let metrics = barcodeMetrics(displayNumber: payload, cardTemplate: .qrCode, template: template)
            XCTAssertEqual(metrics.kind, .qrCode, template.id)
            XCTAssertEqual(metrics.payload, payload, template.id)
            XCTAssertEqual(metrics.moduleCount, matrix.size + 2 * qrCodeQuietModules, template.id)
            XCTAssertTrue(metrics.isPrintable, template.id)

            let placement = try XCTUnwrap(
                qrCodePlacement(
                    symbolModuleCount: matrix.size,
                    availableSideMillimetres: qrCodeAvailableSideMillimetres(template: template)
                )
            )
            XCTAssertGreaterThanOrEqual(placement.moduleWidthMillimetres, minimumPrintableModuleWidthMillimetres, template.id)
            XCTAssertLessThanOrEqual(placement.moduleWidthMillimetres, qrCodeMaxModuleWidthMillimetres + 0.0001, template.id)
            let dotsAt300 = placement.moduleWidthMillimetres / dot300MM
            XCTAssertEqual(dotsAt300, dotsAt300.rounded(), accuracy: 0.0001, template.id)
            XCTAssertEqual(placement.quietZoneMillimetres, 4 * placement.moduleWidthMillimetres, accuracy: 0.0001, template.id)
        }
    }
}
