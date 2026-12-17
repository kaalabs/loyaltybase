import CoreGraphics
import Foundation
import XCTest
@testable import LoyaltyBaseCore

final class AIVisionTests: XCTestCase {
    func testParseVisualRankingHandlesFlexibleTypesAndTruncatedJSON() throws {
        // Float scores, string index, missing reason, top-level array
        let flexible = """
        Here is my evaluation (note: {format} ignored):
        [{"index": "1", "score": 0.92}, {"index": 0, "score": 45.6, "rationale": "Storefront photo"}]
        """
        let ranked = try XCTUnwrap(parseVisualRanking(from: flexible, candidateCount: 2))
        XCTAssertEqual(ranked, [
            RankedCandidate(index: 1, score: 92, reason: ""),
            RankedCandidate(index: 0, score: 46, reason: "Storefront photo"),
        ])

        // Truncated mid-array JSON still salvages complete items
        let truncated = #"{"ranked":[{"index":2,"score":95,"reason":"Clean card"},{"index":0,"score":70,"reason":"Okay"},{"index":1,"score":30,"rea"#
        let salvaged = try XCTUnwrap(parseVisualRanking(from: truncated, candidateCount: 3))
        XCTAssertEqual(salvaged.map(\.index), [2, 0])
    }

    func testParseQueryPlanDeduplicatesCapsAndFallsBack() {
        let fenced = """
        Here are the best queries:
        ```json
        {"queries":["  IKEA Family card ","ikea family card","IKEA Family lidmaatschapskaart","IKEA card graphic","Extra fourth"]}
        ```
        """
        XCTAssertEqual(
            parseQueryPlan(from: fenced, fallbackProgramName: "IKEA Family"),
            ["IKEA Family card", "IKEA Family lidmaatschapskaart", "IKEA card graphic"]
        )
        XCTAssertEqual(
            parseQueryPlan(from: "not json at all", fallbackProgramName: "IKEA Family"),
            ["IKEA Family loyalty card"]
        )

        // Translated/autocorrected single-word queries ("beaver" for "bever") are dropped,
        // and stray quotes are stripped so Brave Image Search stays accurate.
        let translated = #"{"queries":["beaver loyalty card","\"Bever\" klantenkaart","beaver rewards card","\"Bever\" logo"]}"#
        XCTAssertEqual(
            parseQueryPlan(from: translated, fallbackProgramName: "bever"),
            ["Bever klantenkaart", "Bever logo"]
        )

        let allTranslated = #"{"queries":["beaver loyalty card","beaver card"]}"#
        XCTAssertEqual(
            parseQueryPlan(from: allTranslated, fallbackProgramName: "bever"),
            ["bever loyalty card"]
        )
    }

    func testParseVisualRankingValidatesClampsAndSorts() throws {
        let text = """
        ```json
        {
          "ranked": [
            {"index": 2, "score": 70, "reason": "Clean card front"},
            {"index": 0, "score": 140, "reason": "Official crisp card"},
            {"index": 0, "score": 10, "reason": "Duplicate ignored"},
            {"index": 99, "score": 99, "reason": "Out of range"},
            {"index": 1, "score": -5, "reason": "Blurry storefront"}
          ]
        }
        ```
        """
        let ranked = try XCTUnwrap(parseVisualRanking(from: text, candidateCount: 3))
        XCTAssertEqual(ranked, [
            RankedCandidate(index: 0, score: 100, reason: "Official crisp card"),
            RankedCandidate(index: 2, score: 70, reason: "Clean card front"),
            RankedCandidate(index: 1, score: 0, reason: "Blurry storefront"),
        ])
        XCTAssertNil(parseVisualRanking(from: "{}", candidateCount: 3))
    }

    func testMakeVisionThumbnailJPEGDownscalesLargeImageAndPreservesSmallImage() throws {
        let large = solidImage(width: 1200, height: 600)
        let largeJPEG = try XCTUnwrap(makeVisionThumbnailJPEG(large, maxDimension: 384))
        let decodedLarge = try XCTUnwrap(decodeImage(largeJPEG))
        XCTAssertEqual(decodedLarge.width, 384)
        XCTAssertEqual(decodedLarge.height, 192)

        let small = solidImage(width: 200, height: 120)
        let smallJPEG = try XCTUnwrap(makeVisionThumbnailJPEG(small, maxDimension: 384))
        let decodedSmall = try XCTUnwrap(decodeImage(smallJPEG))
        XCTAssertEqual(decodedSmall.width, 200)
        XCTAssertEqual(decodedSmall.height, 120)
    }

    func testMakeCardPreviewThumbnailJPEGRendersID1MockupWithBarcodeBand() throws {
        let photo = solidImage(width: 800, height: 500)
        let previewJPEG = try XCTUnwrap(makeCardPreviewThumbnailJPEG(photo, memberName: "Alex", displayNumber: "2621100000004"))
        let decoded = try XCTUnwrap(decodeImage(previewJPEG))
        XCTAssertEqual(decoded.width, Int((printCardWidthMillimetres * 4).rounded()))
        XCTAssertEqual(decoded.height, Int((printCardHeightMillimetres * 4).rounded()))
    }

    func testParseVisualRankingComputesSubScoresAndCapsOffBrandCandidates() throws {
        let json = #"""
        {
          "ranked": [
            {"index": 0, "brand": 5, "clean": 35, "fit": 25, "reason": "Clean blank card wrong brand"},
            {"index": 1, "brand": 36, "clean": 31, "fit": 22, "reason": "Clean official card front"},
            {"index": 2, "brand": 34, "clean": 16, "fit": 18, "reason": "Noisy card with barcode"}
          ]
        }
        """#
        let ranked = try XCTUnwrap(parseVisualRanking(from: json, candidateCount: 3))
        XCTAssertEqual(ranked, [
            RankedCandidate(index: 1, score: 89, reason: "Clean official card front"),
            RankedCandidate(index: 2, score: 68, reason: "Noisy card with barcode"),
            RankedCandidate(index: 0, score: 5, reason: "Clean blank card wrong brand"),
        ])
    }

    func testLocalImageQualityAdjustmentAndScoreCombination() {
        XCTAssertEqual(localImageQualityAdjustment(pixelWidth: 856, pixelHeight: 540), 7)
        XCTAssertEqual(localImageQualityAdjustment(pixelWidth: 180, pixelHeight: 300), -15)

        let candidates = [
            VisionImageInput(index: 0, title: "Tiny blurry", pixelWidth: 200, pixelHeight: 140, jpegBase64: ""),
            VisionImageInput(index: 1, title: "Crisp ID-1", pixelWidth: 900, pixelHeight: 560, jpegBase64: ""),
            VisionImageInput(index: 2, title: "Crisp off-brand", pixelWidth: 1200, pixelHeight: 760, jpegBase64: ""),
        ]
        let visual = [
            RankedCandidate(index: 0, score: 82, reason: "Good brand"),
            RankedCandidate(index: 1, score: 80, reason: "Clean brand"),
            RankedCandidate(index: 2, score: 10, reason: "Wrong brand"),
        ]
        let combined = combineVisualAndLocalScores(visual, candidates: candidates)
        XCTAssertEqual(combined.map(\.index), [1, 0, 2])
        XCTAssertEqual(combined[0].score, 87) // 80 + 7
        XCTAssertEqual(combined[1].score, 75) // 82 - 10 + 3
        XCTAssertEqual(combined[2].score, 10) // off-brand gets no positive bonus

        // QR template rewards square artwork and penalizes extreme wide banners
        XCTAssertEqual(localImageQualityAdjustment(pixelWidth: 600, pixelHeight: 600, cardTemplate: .qrCode), 7)
        XCTAssertEqual(localImageQualityAdjustment(pixelWidth: 1600, pixelHeight: 500, cardTemplate: .qrCode), -1) // +4 res, -5 banner aspect
    }

    private func solidImage(width: Int, height: Int) -> CGImage {
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.1, green: 0.5, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }
}
