import Foundation
import XCTest
@testable import LoyaltyBaseCore

final class PrintTemplateTests: XCTestCase {
    func testBuiltInCatalogHasUniqueValidTemplates() {
        let templates = PrintTemplate.builtIn
        XCTAssertEqual(templates.count, 3)
        XCTAssertEqual(Set(templates.map(\.id)).count, templates.count)

        for template in templates {
            XCTAssertTrue(template.isValid, "Expected valid template: \(template.id)")
            XCTAssertTrue(template.isBuiltIn, template.id)
            XCTAssertFalse(template.menuTitle.isEmpty, template.id)
            XCTAssertGreaterThan(template.cardWidthMillimetres, 0)
            XCTAssertGreaterThan(template.cardHeightMillimetres, 0)

            let face = template.faceMetrics
            XCTAssertEqual(
                face.barcodeTopPaddingMillimetres + face.barcodeHeightMillimetres + face.displayNumberBandHeightMillimetres,
                face.bandHeightMillimetres,
                accuracy: 0.001,
                template.id
            )
            XCTAssertGreaterThanOrEqual(face.barcodeHeightMillimetres, 8.5, template.id)
            XCTAssertGreaterThanOrEqual(face.barcodeTopPaddingMillimetres, 1.5, template.id)
        }
    }

    func testPocketPageTargetDimensionsAndCapacity() throws {
        let pocket = PrintTemplate.pocketPage
        let target = try XCTUnwrap(pocket.targetPage)
        XCTAssertEqual(target.pageWidthMillimetres, 90.0, accuracy: 0.0001)
        XCTAssertEqual(target.pageHeightMillimetres, 140.0, accuracy: 0.0001)
        XCTAssertEqual(target.columns, 1)
        XCTAssertEqual(target.rows, 3)
        XCTAssertEqual(target.cardsPerPage, 3)
        XCTAssertTrue(target.showsPageCropMarks)
        XCTAssertFalse(target.showsCardCropMarks)
        XCTAssertLessThan(
            2 * (target.pageCropMarkGapMillimetres + target.pageCropMarkLengthMillimetres),
            target.pageGutterMillimetres
        )
    }

    func testResolveReturnsMatchOrFallsBackToDefault() {
        XCTAssertEqual(PrintTemplate.resolve(id: "standard-id1"), .standardID1)
        XCTAssertEqual(PrintTemplate.resolve(id: "pocket-90x140"), .pocketPage)
        XCTAssertEqual(PrintTemplate.resolve(id: "  compact \n"), .compact)
        XCTAssertEqual(PrintTemplate.resolve(id: "unknown-template"), .default)
        XCTAssertEqual(PrintTemplate.resolve(id: nil), .default)
    }

    func testWidestTemplateIsStandardID1() {
        XCTAssertEqual(PrintTemplate.widest(), .standardID1)
    }

    func testCodableRoundTripForDirectAndTargetPageTemplates() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        for template in PrintTemplate.builtIn {
            let data = try encoder.encode(template)
            let decoded = try decoder.decode(PrintTemplate.self, from: data)
            XCTAssertEqual(decoded, template)
        }
    }

    func testValidationRejectsCardsOverflowingTargetPageOrOverlappingCropMarks() {
        var overflowing = PrintTemplate.pocketPage
        overflowing.cardHeightMillimetres = 50.0 // 3 * 50 > 140
        XCTAssertFalse(overflowing.isValid)

        var overlappingCardMarks = PrintTemplate.compact
        overlappingCardMarks.cropMarkLengthMillimetres = 4.0 // 2 * (1 + 4) = 10 > 8 gutter
        XCTAssertFalse(overlappingCardMarks.isValid)

        var overlappingPageMarks = PrintTemplate.pocketPage
        overlappingPageMarks.targetPage?.pageCropMarkLengthMillimetres = 3.0 // 2 * (1 + 3) = 8 > 6 gutter
        XCTAssertFalse(overlappingPageMarks.isValid)
    }

    func testSupportsBookletIsOnlyTrueForTargetPageTemplates() {
        XCTAssertTrue(PrintTemplate.pocketPage.supportsBooklet)
        XCTAssertFalse(PrintTemplate.compact.supportsBooklet)
        XCTAssertFalse(PrintTemplate.standardID1.supportsBooklet)
    }

    func testScaledFaceMetricsRespectScannerMinimums() {
        let tiny = CardFaceMetrics.scaled(cardWidthMillimetres: 40, cardHeightMillimetres: 25)
        XCTAssertGreaterThanOrEqual(tiny.barcodeHeightMillimetres, 8.5)
        XCTAssertEqual(
            tiny.barcodeTopPaddingMillimetres + tiny.barcodeHeightMillimetres + tiny.displayNumberBandHeightMillimetres,
            tiny.bandHeightMillimetres,
            accuracy: 0.001
        )
    }
}
