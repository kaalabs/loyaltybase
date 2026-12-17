import CoreGraphics
import Foundation
import XCTest
@testable import LoyaltyBaseCore

final class CardExtractionTests: XCTestCase {
    func testCameraBarcodeFillsTheNumberWhenTheArtworkNoLongerContainsIt() {
        XCTAssertEqual(
            mergeBarcodePayloads(preferred: ["2621100000004"], decoded: []),
            ["2621100000004"]
        )
        XCTAssertEqual(
            mergeBarcodePayloads(preferred: ["2621100000004"], decoded: ["2621100000004", "OTHER"]),
            ["2621100000004", "OTHER"]
        )
    }

    func testDetectBarcodesDecodesRenderedEAN13AndCode128Cards() {
        let eanFace = CardFace(
            image: solidImage(width: 20, height: 20),
            memberName: "Alex Lind",
            expiryDisplay: "08/2028",
            displayNumber: "2621 1000 0000 4"
        )
        let eanImage = renderCard(eanFace, pixelsPerMillimetre: 8)
        XCTAssertEqual(detectBarcodes(in: eanImage), ["2621100000004"])

        let code128Face = CardFace(
            image: solidImage(width: 20, height: 20),
            memberName: "Alex Lind",
            expiryDisplay: nil,
            displayNumber: "4539 2218 0041"
        )
        let code128Image = renderCard(code128Face, pixelsPerMillimetre: 8)
        XCTAssertEqual(detectBarcodes(in: code128Image), ["453922180041"])
    }

    func testParseCardExtractionPreservesBarcodeSpacingAndFixesOCRTypos() throws {
        let spacedMatch = """
        ```json
        {
          "programName": "  Albert Heijn ",
          "memberName": "Alex Lind",
          "cardNumber": "2621 1000 0000 4",
          "expiryMonth": 8,
          "expiryYear": 28
        }
        ```
        """
        let extracted = try XCTUnwrap(parseCardExtraction(from: spacedMatch, detectedBarcodes: ["2621100000004"]))
        XCTAssertEqual(extracted.programName, "Albert Heijn")
        XCTAssertEqual(extracted.memberName, "Alex Lind")
        XCTAssertEqual(extracted.cardNumber, "2621 1000 0000 4")
        XCTAssertEqual(extracted.expiryMonth, 8)
        XCTAssertEqual(extracted.expiryYear, 2028)
        XCTAssertTrue(extracted.barcodeDetected)
        XCTAssertEqual(extracted.summary, "Albert Heijn · Alex Lind · 2621 1000 0000 4 · 08/2028")

        // When LLM misreads a digit, the exact machine-decoded barcode wins
        let typoJSON = #"{"programName":"Albert Heijn","memberName":null,"cardNumber":"2621100000008","expiryMonth":8,"expiryYear":null}"#
        let corrected = try XCTUnwrap(parseCardExtraction(from: typoJSON, detectedBarcodes: ["2621100000004"]))
        XCTAssertEqual(corrected.cardNumber, "2621100000004")
        XCTAssertNil(corrected.expiryMonth)
        XCTAssertNil(corrected.expiryYear)

        // When LLM returns non-ASCII or null card number, falls back to barcode or nil
        let nonASCII = #"{"programName":"IKEA Family","memberName":null,"cardNumber":"12\u00e54","expiryMonth":null,"expiryYear":null}"#
        let fallbackToNil = try XCTUnwrap(parseCardExtraction(from: nonASCII, detectedBarcodes: []))
        XCTAssertEqual(fallbackToNil.programName, "IKEA Family")
        XCTAssertNil(fallbackToNil.cardNumber)
        XCTAssertFalse(fallbackToNil.barcodeDetected)

        let fallbackToBarcode = try XCTUnwrap(parseCardExtraction(from: nonASCII, detectedBarcodes: ["99887766"]))
        XCTAssertEqual(fallbackToBarcode.cardNumber, "99887766")
    }

    func testEditorModelApplyExtractedFieldsOnlyOverwritesPresentValues() {
        var model = EditorModel()
        model.draft.memberName = "Existing Name"
        model.draft.note = "Keep note"
        model.applyExtractedFields(ExtractedCardFields(
            programName: "IKEA Family",
            memberName: nil,
            cardNumber: "6275 9801 2345",
            expiryMonth: 11,
            expiryYear: 2029,
            barcodeDetected: true
        ))
        XCTAssertEqual(model.draft.programName, "IKEA Family")
        XCTAssertEqual(model.draft.memberName, "Existing Name")
        XCTAssertEqual(model.draft.cardNumber, "6275 9801 2345")
        XCTAssertEqual(model.draft.expiryMonth, 11)
        XCTAssertEqual(model.draft.expiryYear, 2029)
        XCTAssertEqual(model.draft.note, "Keep note")
        XCTAssertEqual(model.draft.template, .barcode)

        model.applyExtractedFields(ExtractedCardFields(
            programName: "QR Club",
            cardNumber: "https://club.example.com/m/99887766",
            barcodeDetected: true,
            detectedTemplate: .qrCode
        ))
        XCTAssertEqual(model.draft.template, .qrCode)
        XCTAssertEqual(model.draft.cardNumber, "https://club.example.com/m/99887766")
    }

    func testQRCodeDetectionAndExtractionPreservesExactPayloadAndTemplate() throws {
        let qrPayload = "https://loyalty.example.com/card/ABCD-1234-5678-9012-EXTRA-LONG-TOKEN"
        let qrFace = CardFace(
            image: solidImage(width: 20, height: 20),
            memberName: "Alex Lind",
            expiryDisplay: "08/2028",
            displayNumber: qrPayload,
            template: .qrCode
        )
        let qrImage = renderCard(qrFace, pixelsPerMillimetre: 8)
        let located = locateBarcodes(in: qrImage)
        XCTAssertEqual(located.first?.payload, qrPayload)
        XCTAssertEqual(located.first?.template, .qrCode)

        // Parsing AI extraction with a detected QR code preserves exact QR payload & template
        let llmJSON = #"{"programName":"Nordic Club","memberName":"Alex Lind","cardNumber":"WRONG OCR NUMBER","expiryMonth":9,"expiryYear":2030}"#
        let extracted = try XCTUnwrap(parseCardExtraction(
            from: llmJSON,
            detectedBarcodes: [qrPayload],
            detectedTemplate: .qrCode
        ))
        XCTAssertEqual(extracted.cardNumber, qrPayload)
        XCTAssertEqual(extracted.detectedTemplate, .qrCode)
        XCTAssertTrue(extracted.barcodeDetected)
    }

    func testCameraCardGraphicDetectsQRCodeTemplateInsideGuide() throws {
        let qrPayload = "https://loyalty.example.com/member/QR-SCAN-7744"
        let qrFace = CardFace(
            image: solidImage(width: 40, height: 40),
            memberName: "Alex Lind",
            expiryDisplay: nil,
            displayNumber: qrPayload,
            template: .qrCode
        )
        let cardImg = renderCard(qrFace, pixelsPerMillimetre: 6, template: .standardID1)

        // Place the QR card centered on a contrasting frame (simulating a camera frame)
        let frameW = 900
        let frameH = 640
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: frameW,
            height: frameH,
            bitsPerComponent: 8,
            bytesPerRow: frameW * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(red: 0.12, green: 0.12, blue: 0.14, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: frameW, height: frameH))
        let cardDrawRect = CGRect(
            x: (frameW - cardImg.width) / 2,
            y: (frameH - cardImg.height) / 2,
            width: cardImg.width,
            height: cardImg.height
        )
        ctx.draw(cardImg, in: cardDrawRect)
        let scene = try XCTUnwrap(ctx.makeImage())

        let guide = CGRect(
            x: cardDrawRect.minX - 24,
            y: cardDrawRect.minY - 24,
            width: cardDrawRect.width + 48,
            height: cardDrawRect.height + 48
        )
        let capture = try XCTUnwrap(cardGraphic(in: scene, alignedTo: guide, requireBarcode: true))
        XCTAssertEqual(capture.detectedTemplate, .qrCode)
        XCTAssertEqual(capture.barcodes.first, qrPayload)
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
        context.setFillColor(CGColor(red: 0.1, green: 0.3, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }
}
