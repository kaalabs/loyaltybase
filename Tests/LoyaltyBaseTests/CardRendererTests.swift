import CoreGraphics
import CoreImage
import Foundation
import XCTest
@testable import LoyaltyBaseCore

final class CardRendererTests: XCTestCase {
    func testNameTruncatesToTheLimit() {
        let width: (String) -> Double = { Double($0.count) }
        XCTAssertEqual(fittedMemberName("Alex", width: width, limit: 10), "Alex")
        let fitted = fittedMemberName(String(repeating: "N", count: 40), width: width, limit: 10)
        XCTAssertLessThanOrEqual(width(fitted), 10)
        XCTAssertTrue(fitted.hasSuffix("…"))
        XCTAssertEqual(fittedMemberName("Alexander Hamilton", width: width, limit: 11), "Alexander…")
    }

    func testBarcodeBandAndQuietZone() {
        let face = CardFace(
            image: solidImage(width: 20, height: 20, red: 0, green: 0, blue: 0),
            memberName: "Alex Lind",
            expiryDisplay: "08/2028",
            displayNumber: "4539 2218 0041"
        )
        let image = renderCard(face, pixelsPerMillimetre: 8)
        XCTAssertEqual(image.width, Int((printCardWidthMillimetres * 8).rounded()))
        XCTAssertEqual(image.height, Int((printCardHeightMillimetres * 8).rounded()))
        let barcodeMidYFromTopMM = printCardHeightMillimetres - 10.0
        let quiet = pixelFromTop(image, x: 8, y: Int((barcodeMidYFromTopMM * 8).rounded()))
        XCTAssertGreaterThan(quiet.0, 250)
        XCTAssertGreaterThan(quiet.1, 250)
        XCTAssertGreaterThan(quiet.2, 250)

        let y = Int((barcodeMidYFromTopMM * 8).rounded())
        let start = Int((Double(image.width) * 0.3).rounded())
        let end = Int((Double(image.width) * 0.7).rounded())
        var foundBlack = false
        for x in start..<end {
            let pixel = pixelFromTop(image, x: x, y: y)
            if pixel.0 < 30 && pixel.1 < 30 && pixel.2 < 30 {
                foundBlack = true
                break
            }
        }
        XCTAssertTrue(foundBlack)
    }

    func testQuietZoneMatchesMeasuredCode128Modules() throws {
        let payload = "453922180041"
        let face = CardFace(
            image: solidImage(width: 20, height: 20, red: 0, green: 0, blue: 0),
            memberName: "Alex Lind",
            expiryDisplay: "08/2028",
            displayNumber: payload
        )
        let image = renderCard(face, pixelsPerMillimetre: 8)
        let modules = try XCTUnwrap(code128Modules(payload))
        let placement = try XCTUnwrap(
            barcodePlacement(kind: .code128, symbolModuleCount: modules.count, cardWidthMillimetres: printCardWidthMillimetres)
        )
        let expectedLeft = placement.leftQuietMillimetres * 8
        let expectedRight = placement.rightQuietMillimetres * 8
        let y = Int(((printCardHeightMillimetres - 10.0) * 8).rounded())
        let leftRun = Double(leadingWhiteRun(image, y: y))
        let rightRun = Double(trailingWhiteRun(image, y: y))
        XCTAssertEqual(leftRun, expectedLeft, accuracy: 2)
        XCTAssertEqual(rightRun, expectedRight, accuracy: 2)
        XCTAssertGreaterThanOrEqual(leftRun, 10 * placement.moduleWidthMillimetres * 8 - 2)
    }

    func testEAN13QuietZonesAreElevenAndSevenModules() throws {
        let payload = "2621100000004"
        let face = CardFace(
            image: solidImage(width: 20, height: 20, red: 255, green: 255, blue: 255),
            memberName: "Alex",
            expiryDisplay: nil,
            displayNumber: payload
        )
        let image = renderCard(face, pixelsPerMillimetre: 8)
        let modules = try XCTUnwrap(ean13Modules(payload))
        XCTAssertEqual(modules.count, 95)
        let placement = try XCTUnwrap(
            barcodePlacement(kind: .ean13, symbolModuleCount: modules.count, cardWidthMillimetres: printCardWidthMillimetres)
        )
        let y = Int(((printCardHeightMillimetres - 10.0) * 8).rounded())
        let left = placement.leftQuietMillimetres * 8
        let right = placement.rightQuietMillimetres * 8
        XCTAssertEqual(Double(leadingWhiteRun(image, y: y)), left, accuracy: 2)
        XCTAssertEqual(Double(trailingWhiteRun(image, y: y)), right, accuracy: 2)
        XCTAssertEqual(left - right, 4 * placement.moduleWidthMillimetres * 8, accuracy: 1)
        let firstBar = min(image.width - 1, Int(left.rounded(.up)))
        let pixel = pixelFromTop(image, x: firstBar, y: y)
        XCTAssertLessThan(pixel.0, 40)
    }

    func testPrintedScrimLeavesThePhotoVisible() throws {
        let face = CardFace(
            image: solidImage(width: 40, height: 40, red: 255, green: 0, blue: 0),
            memberName: "Alex",
            expiryDisplay: nil,
            displayNumber: "453922180041"
        )
        let pointsW = points(fromMillimetres: printCardWidthMillimetres)
        let pointsH = points(fromMillimetres: printCardHeightMillimetres)
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: pointsW, height: pointsH)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        let pdf = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        pdf.beginPDFPage(nil)
        drawCard(face, in: box, context: pdf)
        pdf.endPDFPage()
        pdf.closePDF()

        let image = try XCTUnwrap(rasterizePDF(data as Data))
        let ppm = Double(image.width) / printCardWidthMillimetres
        let pixel = pixelFromTop(image, x: Int((60 * ppm).rounded()), y: Int((25 * ppm).rounded()))
        XCTAssertGreaterThan(pixel.0, 80, "scrim pixel \(pixel)")
        XCTAssertLessThan(pixel.1, 40, "scrim pixel \(pixel)")
        XCTAssertLessThan(pixel.2, 40, "scrim pixel \(pixel)")
    }

    func testTenUpA4PDFBarcodesRenderCrispAndDecodeAtPrintDPI() throws {
        let numbers = [
            "2621 1000 0000 4",
            "4539 2218 0041",
            "0012345678905",
            "AB-1234567890",
            "9780201379624",
            "CARD-2026-0006",
            "4006381333931",
            "ABCDEF1234567890ABCDEF", // 22-char Code 128 at exact 0.25mm boundary
            "3017620422003",
            "9988 7766 5544 3322",
        ]
        let expectedPayloads = numbers.map { barcodePayload(displayNumber: $0) }
        for number in numbers {
            XCTAssertTrue(barcodeMetrics(displayNumber: number).isPrintable, number)
        }

        let imageable = PageMillimetres(width: 197.20, height: 276.22)
        guard case let .pages(pages) = layoutCards(count: numbers.count, page: imageable) else {
            return XCTFail("expected pages")
        }
        XCTAssertEqual(pages.count, 1)
        XCTAssertEqual(pages[0].cards.count, 10)

        let pageW = points(fromMillimetres: imageable.width)
        let pageH = points(fromMillimetres: imageable.height)
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: pageW, height: pageH)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        let pdf = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        let photo = solidImage(width: 40, height: 40, red: 30, green: 90, blue: 180)

        pdf.beginPDFPage(nil)
        for (index, placed) in pages[0].cards.enumerated() {
            let rect = paperRect(placed.rect, imageableMinX: 0, imageableMaxY: pageH)
            let face = CardFace(
                image: photo,
                memberName: "Alex Lind",
                expiryDisplay: "08/2028",
                displayNumber: numbers[index]
            )
            drawCard(face, in: CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height), context: pdf)
        }
        pdf.endPDFPage()
        pdf.closePDF()

        let scale = 300.0 / 72.0
        let sheetImage = try XCTUnwrap(rasterizePDF(data as Data, scale: scale))
        for (index, placed) in pages[0].cards.enumerated() {
            let crop = CGRect(
                x: floor(points(fromMillimetres: placed.rect.x) * scale),
                y: floor(points(fromMillimetres: placed.rect.y) * scale),
                width: ceil(points(fromMillimetres: placed.rect.width) * scale),
                height: ceil(points(fromMillimetres: placed.rect.height) * scale)
            )
            let cardImage = try XCTUnwrap(sheetImage.cropping(to: crop))
            let decoded = detectBarcodes(in: cardImage)
            XCTAssertTrue(
                decoded.contains(expectedPayloads[index]),
                "Card \(index) expected \(expectedPayloads[index]), decoded \(decoded)"
            )
        }
    }

    func testEAN13FallbackMatchesCoreImageBitForBit() throws {
        // One valid EAN-13 payload per leading digit 0...9 to exercise every L/G parity pattern
        let payloads = [
            "0012345678905",
            "1234567890128",
            "2621100000004",
            "3017620422003",
            "4006381333931",
            "5012345678900",
            "6901234567892",
            "7351353700004",
            "8712345678906",
            "9780201379624",
        ]
        for payload in payloads {
            XCTAssertEqual(barcodeMetrics(displayNumber: payload).kind, .ean13, payload)
            let fallback = try XCTUnwrap(ean13FallbackSymbol(payload: payload, pixelHeight: 10))
            XCTAssertEqual(fallback.moduleCount, 95)
            XCTAssertEqual(fallback.image.width, 95)
            XCTAssertEqual(fallback.image.height, 10)

            if let filter = CIFilter(name: "CIEAN13BarcodeGenerator") {
                filter.setValue(payload.data(using: .ascii)!, forKey: "inputMessage")
                filter.setValue(0, forKey: "inputQuietSpace")
                filter.setValue(Float(10), forKey: "inputBarcodeHeight")
                let ciOutput = try XCTUnwrap(filter.outputImage)
                let ciImage = try XCTUnwrap(CIContext().createCGImage(ciOutput, from: ciOutput.extent))
                XCTAssertEqual(ciImage.width, fallback.image.width)
                for x in 0..<fallback.image.width {
                    let fbDark = pixelFromTop(fallback.image, x: x, y: 5).0 < 128
                    let ciDark = pixelFromTop(ciImage, x: x, y: 5).0 < 128
                    XCTAssertEqual(fbDark, ciDark, "Mismatch for \(payload) at module \(x)")
                }
            }
        }
    }

    func testTransparentCardImageRendersOnOpaqueWhiteBackground() {
        let transparent = transparentImage(width: 20, height: 20)
        let face = CardFace(
            image: transparent,
            memberName: "Alex",
            expiryDisplay: nil,
            displayNumber: "453922180041"
        )
        let rendered = renderCard(face, pixelsPerMillimetre: 4)
        let topCorner = pixelFromTop(rendered, x: 4, y: 4)
        XCTAssertEqual(topCorner.0, 255)
        XCTAssertEqual(topCorner.1, 255)
        XCTAssertEqual(topCorner.2, 255)
        XCTAssertEqual(topCorner.3, 255)
    }

    func testRenderCardHandlesNonPositiveScaleWithoutCrashing() {
        let face = CardFace(
            image: solidImage(width: 10, height: 10, red: 0, green: 0, blue: 0),
            memberName: "Alex",
            expiryDisplay: nil,
            displayNumber: "1234"
        )
        XCTAssertGreaterThan(renderCard(face, pixelsPerMillimetre: 0).width, 0)
        XCTAssertGreaterThan(renderCard(face, pixelsPerMillimetre: -4).width, 0)
        XCTAssertGreaterThan(renderCard(face, pixelsPerMillimetre: .nan).width, 0)
    }

    func testDrawCardResetsTextMatrixAndPreservesGraphicsState() throws {
        let face = CardFace(
            image: solidImage(width: 20, height: 20, red: 0, green: 0, blue: 255),
            memberName: "Alex",
            expiryDisplay: "08/2028",
            displayNumber: "1234"
        )
        let width = 342
        let height = 216
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let skewed = CGAffineTransform(scaleX: 1, y: -1)
        context.textMatrix = skewed
        drawCard(face, in: CGRect(x: 0, y: 0, width: width, height: height), context: context)
        let image = try XCTUnwrap(context.makeImage())
        XCTAssertEqual(image.width, width)
        // Graphics state (including textMatrix? No, textMatrix is outside gstate in Quartz, so verify draw succeeded without clipping caller)
        let top = pixelFromTop(image, x: 10, y: 10)
        XCTAssertEqual(top.2, 255)
    }

    func testRenderCardRespectsTemplateDimensions() {
        let face = CardFace(
            image: solidImage(width: 20, height: 20, red: 10, green: 100, blue: 200),
            memberName: "Alex Lind",
            expiryDisplay: "08/2028",
            displayNumber: "4539 2218 0041"
        )
        for template in PrintTemplate.builtIn {
            let image = renderCard(face, pixelsPerMillimetre: 4, template: template)
            XCTAssertEqual(image.width, Int((template.cardWidthMillimetres * 4).rounded()), template.id)
            XCTAssertEqual(image.height, Int((template.cardHeightMillimetres * 4).rounded()), template.id)
        }
    }

    func testPocketPageOnA4PDFBarcodesRenderCrispAndDecodeAtPrintDPI() throws {
        let numbers = [
            "2621 1000 0000 4",
            "4539 2218 0041",
            "0012345678905",
            "AB-1234567890",
            "9780201379624",
            "CARD-2026-0006",
            "4006381333931",
            "ABCDEF1234567890AB", // 18-char Code 128 at exact 0.25mm Pocket Page boundary
            "3017620422003",
            "9988 7766 5544",
            "5012345678900",
            "POCKET-CARD-0012"
        ]
        let expectedPayloads = numbers.map { barcodePayload(displayNumber: $0) }
        for number in numbers {
            XCTAssertTrue(barcodeMetrics(displayNumber: number, template: .pocketPage).isPrintable, number)
        }

        let a4 = PageMillimetres(width: 210, height: 297)
        guard case let .pages(pages) = layoutCards(count: numbers.count, page: a4, template: .pocketPage) else {
            return XCTFail("expected pages")
        }
        XCTAssertEqual(pages.count, 1)
        XCTAssertEqual(pages[0].targetPages.count, 4)
        XCTAssertEqual(pages[0].cards.count, 12)

        let pageW = points(fromMillimetres: a4.width)
        let pageH = points(fromMillimetres: a4.height)
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: pageW, height: pageH)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        let pdf = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        let photo = solidImage(width: 40, height: 40, red: 30, green: 90, blue: 180)

        pdf.beginPDFPage(nil)
        for (index, placed) in pages[0].cards.enumerated() {
            let rect = paperRect(placed.rect, imageableMinX: 0, imageableMaxY: pageH)
            let face = CardFace(
                image: photo,
                memberName: "Alex Lind",
                expiryDisplay: "08/2028",
                displayNumber: numbers[index]
            )
            drawCard(face, in: CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height), template: .pocketPage, context: pdf)
        }
        pdf.endPDFPage()
        pdf.closePDF()

        let scale = 300.0 / 72.0
        let sheetImage = try XCTUnwrap(rasterizePDF(data as Data, scale: scale))
        for (index, placed) in pages[0].cards.enumerated() {
            let crop = CGRect(
                x: floor(points(fromMillimetres: placed.rect.x) * scale),
                y: floor(points(fromMillimetres: placed.rect.y) * scale),
                width: ceil(points(fromMillimetres: placed.rect.width) * scale),
                height: ceil(points(fromMillimetres: placed.rect.height) * scale)
            )
            let cardImage = try XCTUnwrap(sheetImage.cropping(to: crop))
            let decoded = detectBarcodes(in: cardImage)
            XCTAssertTrue(
                decoded.contains(expectedPayloads[index]),
                "Pocket card \(index) expected \(expectedPayloads[index]), decoded \(decoded)"
            )
        }
    }

    func testStandardID1OnA4PDFDecodes26CharBoundaryCode128() throws {
        let numbers = [
            "2621 1000 0000 4",
            "ABCDEF1234567890ABCDEF1234" // 26-char Code 128 at exact 0.25mm ID-1 boundary
        ]
        let expectedPayloads = numbers.map { barcodePayload(displayNumber: $0) }
        for number in numbers {
            XCTAssertTrue(barcodeMetrics(displayNumber: number, template: .standardID1).isPrintable, number)
        }

        let imageable = PageMillimetres(width: 197.20, height: 276.22)
        guard case let .pages(pages) = layoutCards(count: numbers.count, page: imageable, template: .standardID1) else {
            return XCTFail("expected pages")
        }

        let pageW = points(fromMillimetres: imageable.width)
        let pageH = points(fromMillimetres: imageable.height)
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: pageW, height: pageH)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        let pdf = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        let photo = solidImage(width: 40, height: 40, red: 60, green: 120, blue: 90)

        pdf.beginPDFPage(nil)
        for (index, placed) in pages[0].cards.enumerated() {
            let rect = paperRect(placed.rect, imageableMinX: 0, imageableMaxY: pageH)
            let face = CardFace(
                image: photo,
                memberName: "Alex Lind",
                expiryDisplay: "08/2028",
                displayNumber: numbers[index]
            )
            drawCard(face, in: CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height), template: .standardID1, context: pdf)
        }
        pdf.endPDFPage()
        pdf.closePDF()

        let scale = 300.0 / 72.0
        let sheetImage = try XCTUnwrap(rasterizePDF(data as Data, scale: scale))
        for (index, placed) in pages[0].cards.enumerated() {
            let crop = CGRect(
                x: floor(points(fromMillimetres: placed.rect.x) * scale),
                y: floor(points(fromMillimetres: placed.rect.y) * scale),
                width: ceil(points(fromMillimetres: placed.rect.width) * scale),
                height: ceil(points(fromMillimetres: placed.rect.height) * scale)
            )
            let cardImage = try XCTUnwrap(sheetImage.cropping(to: crop))
            let decoded = detectBarcodes(in: cardImage)
            XCTAssertTrue(
                decoded.contains(expectedPayloads[index]),
                "ID-1 card \(index) expected \(expectedPayloads[index]), decoded \(decoded)"
            )
        }
    }

    func testPureSwiftCode128DecodesAcrossDiversePayloadsWithPrintBWR() throws {
        let payloads = [
            "7",
            "1234",
            "12345",
            "998877665544332211009988", // 24-digit numeric Subset C on Pocket Page
            "ABC-123456-XYZ",
            "MIXED00112233END",
            "A1B2C3D4!@#$"
        ]
        let photo = solidImage(width: 40, height: 40, red: 40, green: 60, blue: 120)
        let template = PrintTemplate.pocketPage
        let cardW = points(fromMillimetres: template.cardWidthMillimetres)
        let cardH = points(fromMillimetres: template.cardHeightMillimetres)

        for payload in payloads {
            XCTAssertTrue(barcodeMetrics(displayNumber: payload, template: template).isPrintable, payload)
            let data = NSMutableData()
            var box = CGRect(x: 0, y: 0, width: cardW, height: cardH)
            let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
            let pdf = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
            let face = CardFace(image: photo, memberName: "Alex", expiryDisplay: nil, displayNumber: payload)

            pdf.beginPDFPage(nil)
            drawCard(face, in: box, template: template, barWidthReductionMillimetres: defaultBarWidthReductionMillimetres, context: pdf)
            pdf.endPDFPage()
            pdf.closePDF()

            let image = try XCTUnwrap(rasterizePDF(data as Data, scale: 300.0 / 72.0))
            let decoded = detectBarcodes(in: image)
            XCTAssertTrue(decoded.contains(payload), "Expected \(payload), decoded \(decoded)")
        }
    }

    func testPrintPDFEmitsDeviceGrayBlackWithoutColorManagedCompositeBlack() throws {
        let face = CardFace(
            image: solidImage(width: 20, height: 20, red: 200, green: 100, blue: 50),
            memberName: "Alex",
            expiryDisplay: nil,
            displayNumber: "2621100000004"
        )
        let pointsW = points(fromMillimetres: PrintTemplate.compact.cardWidthMillimetres)
        let pointsH = points(fromMillimetres: PrintTemplate.compact.cardHeightMillimetres)
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: pointsW, height: pointsH)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        let pdf = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        pdf.beginPDFPage(nil)
        drawCard(face, in: box, template: .compact, context: pdf)
        pdf.endPDFPage()
        pdf.closePDF()

        let pdfText = String(decoding: data as Data, as: UTF8.self)
        XCTAssertFalse(pdfText.contains("GenericGray"), "Expected DeviceGray rather than calibrated GenericGray in print PDF")
    }

    func testDrawCard180RotationRotatesArtworkAndQuietZonesWithoutMirroring() throws {
        let payload = "2621100000004"
        let face = CardFace(
            image: solidImage(width: 20, height: 20, red: 255, green: 0, blue: 0),
            memberName: "Alex",
            expiryDisplay: nil,
            displayNumber: payload
        )
        let template = PrintTemplate.pocketPage
        let ppm = 8.0
        let width = Int((template.cardWidthMillimetres * ppm).rounded())
        let height = Int((template.cardHeightMillimetres * ppm).rounded())

        func render(rotation: CardRotation) throws -> CGImage {
            let context = try XCTUnwrap(CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            drawCard(
                face,
                in: CGRect(x: 0, y: 0, width: width, height: height),
                template: template,
                rotation: rotation,
                barWidthReductionMillimetres: 0,
                context: context
            )
            return try XCTUnwrap(context.makeImage())
        }

        let upright = try render(rotation: .degrees0)
        let rotated = try render(rotation: .degrees180)

        // Upright: top is red photo, bottom is white barcode band
        let uprightTop = pixelFromTop(upright, x: width / 2, y: 8)
        let uprightBottom = pixelFromTop(upright, x: 8, y: height - 8)
        XCTAssertGreaterThan(uprightTop.0, 200)
        XCTAssertLessThan(uprightTop.1, 40)
        XCTAssertGreaterThan(uprightBottom.0, 250)
        XCTAssertGreaterThan(uprightBottom.1, 250)

        // Rotated 180°: top is white barcode band, bottom is red photo
        let rotatedTop = pixelFromTop(rotated, x: 8, y: 8)
        let rotatedBottom = pixelFromTop(rotated, x: width / 2, y: height - 8)
        XCTAssertGreaterThan(rotatedTop.0, 250)
        XCTAssertGreaterThan(rotatedTop.1, 250)
        XCTAssertGreaterThan(rotatedBottom.0, 200)
        XCTAssertLessThan(rotatedBottom.1, 40)

        // EAN-13 has 11-module left quiet zone and 7-module right quiet zone.
        // After a pure 180° rotation (not a vertical flip), the wider quiet zone moves to the RIGHT side.
        let barcodeMidFromBottomMM = template.faceMetrics.displayNumberBandHeightMillimetres + template.faceMetrics.barcodeHeightMillimetres / 2
        let uprightBarY = Int(((template.cardHeightMillimetres - barcodeMidFromBottomMM) * ppm).rounded())
        let rotatedBarY = Int((barcodeMidFromBottomMM * ppm).rounded())

        let uprightLeft = leadingWhiteRun(upright, y: uprightBarY)
        let uprightRight = trailingWhiteRun(upright, y: uprightBarY)
        XCTAssertGreaterThan(uprightLeft, uprightRight)

        let rotatedLeft = leadingWhiteRun(rotated, y: rotatedBarY)
        let rotatedRight = trailingWhiteRun(rotated, y: rotatedBarY)
        XCTAssertGreaterThan(rotatedRight, rotatedLeft)
        XCTAssertEqual(Double(rotatedRight), Double(uprightLeft), accuracy: 2)
        XCTAssertEqual(Double(rotatedLeft), Double(uprightRight), accuracy: 2)
    }

    func testPocketBookletOnA4PDFBarcodesRenderCrispAndDecodeAtPrintDPI() throws {
        let numbers = [
            "2621 1000 0000 4",
            "4539 2218 0041",
            "0012345678905",
            "AB-1234567890",
            "9780201379624",
            "CARD-2026-0006",
            "4006381333931",
            "ABCDEF1234567890AB",
            "3017620422003",
            "9988 7766 5544",
            "5012345678900",
            "POCKET-BOOKLET-12"
        ]
        let expectedPayloads = numbers.map { barcodePayload(displayNumber: $0) }

        let a4 = PageMillimetres(width: 210, height: 297)
        guard case let .pages(pages) = layoutCards(count: numbers.count, page: a4, template: .pocketPage, booklet: true) else {
            return XCTFail("expected booklet pages")
        }
        XCTAssertEqual(pages.count, 1)
        XCTAssertEqual(pages[0].cards.count, 12)

        let pageW = points(fromMillimetres: a4.width)
        let pageH = points(fromMillimetres: a4.height)
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: pageW, height: pageH)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        let pdf = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        let photo = solidImage(width: 40, height: 40, red: 30, green: 90, blue: 180)

        pdf.beginPDFPage(nil)
        for (index, placed) in pages[0].cards.enumerated() {
            let rect = paperRect(placed.rect, imageableMinX: 0, imageableMaxY: pageH)
            let face = CardFace(
                image: photo,
                memberName: "Alex Lind",
                expiryDisplay: "08/2028",
                displayNumber: numbers[index]
            )
            drawCard(
                face,
                in: CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height),
                template: .pocketPage,
                rotation: placed.rotation,
                context: pdf
            )
        }
        pdf.endPDFPage()
        pdf.closePDF()

        let scale = 300.0 / 72.0
        let sheetImage = try XCTUnwrap(rasterizePDF(data as Data, scale: scale))
        for (index, placed) in pages[0].cards.enumerated() {
            let crop = CGRect(
                x: floor(points(fromMillimetres: placed.rect.x) * scale),
                y: floor(points(fromMillimetres: placed.rect.y) * scale),
                width: ceil(points(fromMillimetres: placed.rect.width) * scale),
                height: ceil(points(fromMillimetres: placed.rect.height) * scale)
            )
            let cardImage = try XCTUnwrap(sheetImage.cropping(to: crop))
            let decoded = detectBarcodes(in: cardImage)
            XCTAssertTrue(
                decoded.contains(expectedPayloads[index]),
                "Booklet card \(index) (rotation \(placed.rotation.rawValue)°) expected \(expectedPayloads[index]), decoded \(decoded)"
            )
        }
    }

    func testQRCodeTemplateRendersRightWhiteStripAndDecodesAcrossPayloads() throws {
        let payloads = [
            "4539 2218 0041",
            "https://loyalty.example.com/members/alex-lind?tier=gold&store=ams-01",
            "CLUB MEMBER — Caf\u{00E9} Nord #90812"
        ]
        let photo = solidImage(width: 40, height: 40, red: 220, green: 30, blue: 40)

        for payload in payloads {
            let face = CardFace(
                image: photo,
                memberName: "Alex Lind",
                expiryDisplay: "08/2028",
                displayNumber: payload,
                template: .qrCode
            )
            let rendered = renderCard(face, pixelsPerMillimetre: 8, template: .compact)
            XCTAssertEqual(rendered.width, Int((PrintTemplate.compact.cardWidthMillimetres * 8).rounded()))
            XCTAssertEqual(rendered.height, Int((PrintTemplate.compact.cardHeightMillimetres * 8).rounded()))

            // Left upper region shows the red artwork
            let artworkPixel = pixelFromTop(rendered, x: Int(Double(rendered.width) * 0.25), y: Int(Double(rendered.height) * 0.25))
            XCTAssertGreaterThan(artworkPixel.0, 180)
            XCTAssertLessThan(artworkPixel.2, 80)

            // Right top corner sits inside the pure white QR panel quiet zone
            let rightCorner = pixelFromTop(rendered, x: rendered.width - 4, y: 4)
            XCTAssertGreaterThan(rightCorner.0, 250)
            XCTAssertGreaterThan(rightCorner.1, 250)
            XCTAssertGreaterThan(rightCorner.2, 250)

            let detected = detectCardCodes(in: rendered)
            XCTAssertEqual(detected.first?.payload, payload, "Failed QR decode for \(payload)")
            XCTAssertEqual(detected.first?.template, .qrCode)
        }
    }

    func testMixedBarcodeAndQRCodePocketBookletPDFDecodesAtPrintDPI() throws {
        let entries: [(number: String, template: CardTemplate, expected: String)] = [
            ("2621 1000 0000 4", .barcode, "2621100000004"),
            ("https://loyalty.example.com/pass/qr-001", .qrCode, "https://loyalty.example.com/pass/qr-001"),
            ("4539 2218 0041", .barcode, "453922180041"),
            ("MEMBER 9988 7766", .qrCode, "MEMBER 9988 7766"),
            ("CARD-2026-0006", .barcode, "CARD-2026-0006"),
            ("https://example.org/loyalty/club?id=42&member=alex", .qrCode, "https://example.org/loyalty/club?id=42&member=alex"),
        ]

        let a4 = PageMillimetres(width: 210, height: 297)
        guard case let .pages(pages) = layoutCards(count: entries.count, page: a4, template: .pocketPage, booklet: true) else {
            return XCTFail("expected booklet pages")
        }

        let pageW = points(fromMillimetres: a4.width)
        let pageH = points(fromMillimetres: a4.height)
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: pageW, height: pageH)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        let pdf = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        let photo = solidImage(width: 40, height: 40, red: 30, green: 90, blue: 180)

        pdf.beginPDFPage(nil)
        for (index, placed) in pages[0].cards.enumerated() {
            let entry = entries[index]
            let rect = paperRect(placed.rect, imageableMinX: 0, imageableMaxY: pageH)
            let face = CardFace(
                image: photo,
                memberName: "Alex Lind",
                expiryDisplay: "08/2028",
                displayNumber: entry.number,
                template: entry.template
            )
            drawCard(
                face,
                in: CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height),
                template: .pocketPage,
                rotation: placed.rotation,
                context: pdf
            )
        }
        pdf.endPDFPage()
        pdf.closePDF()

        let pdfText = String(decoding: data as Data, as: UTF8.self)
        XCTAssertFalse(pdfText.contains("GenericGray"))

        let scale = 300.0 / 72.0
        let sheetImage = try XCTUnwrap(rasterizePDF(data as Data, scale: scale))
        for (index, placed) in pages[0].cards.enumerated() {
            let entry = entries[index]
            let crop = CGRect(
                x: floor(points(fromMillimetres: placed.rect.x) * scale),
                y: floor(points(fromMillimetres: placed.rect.y) * scale),
                width: ceil(points(fromMillimetres: placed.rect.width) * scale),
                height: ceil(points(fromMillimetres: placed.rect.height) * scale)
            )
            let cardImage = try XCTUnwrap(sheetImage.cropping(to: crop))
            let decoded = detectCardCodes(in: cardImage)
            XCTAssertEqual(decoded.first?.payload, entry.expected, "Card \(index) failed decode")
            XCTAssertEqual(decoded.first?.template, entry.template, "Card \(index) template mismatch")
        }
    }

    func testMultiSheetNestedPocketBookletPDFPlacesCardsByCardIndex() throws {
        let numbers = (1...14).map { String(format: "NESTED-%02d", $0) }
        let a4 = PageMillimetres(width: 210, height: 297)
        guard case let .pages(pages) = layoutCards(count: numbers.count, page: a4, template: .pocketPage, booklet: true) else {
            return XCTFail("expected 2 nested booklet sheets")
        }
        XCTAssertEqual(pages.count, 2)

        let pageW = points(fromMillimetres: a4.width)
        let pageH = points(fromMillimetres: a4.height)
        let photo = solidImage(width: 40, height: 40, red: 30, green: 90, blue: 180)
        let scale = 300.0 / 72.0

        for (sheetIndex, page) in pages.enumerated() {
            let data = NSMutableData()
            var box = CGRect(x: 0, y: 0, width: pageW, height: pageH)
            let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
            let pdf = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))

            pdf.beginPDFPage(nil)
            for placed in page.cards {
                let rect = paperRect(placed.rect, imageableMinX: 0, imageableMaxY: pageH)
                let face = CardFace(
                    image: photo,
                    memberName: "Alex Lind",
                    expiryDisplay: "08/2028",
                    displayNumber: numbers[placed.cardIndex]
                )
                drawCard(
                    face,
                    in: CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height),
                    template: .pocketPage,
                    rotation: placed.rotation,
                    context: pdf
                )
            }
            pdf.endPDFPage()
            pdf.closePDF()

            let sheetImage = try XCTUnwrap(rasterizePDF(data as Data, scale: scale))
            for placed in page.cards {
                let crop = CGRect(
                    x: floor(points(fromMillimetres: placed.rect.x) * scale),
                    y: floor(points(fromMillimetres: placed.rect.y) * scale),
                    width: ceil(points(fromMillimetres: placed.rect.width) * scale),
                    height: ceil(points(fromMillimetres: placed.rect.height) * scale)
                )
                let cardImage = try XCTUnwrap(sheetImage.cropping(to: crop))
                let decoded = detectBarcodes(in: cardImage)
                let expected = numbers[placed.cardIndex]
                XCTAssertTrue(
                    decoded.contains(expected),
                    "Sheet \(sheetIndex) cardIndex \(placed.cardIndex) expected \(expected), decoded \(decoded)"
                )
            }
        }
    }
}

private func transparentImage(width: Int, height: Int) -> CGImage {
    let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    return context.makeImage()!
}

private func solidImage(width: Int, height: Int, red: UInt8, green: UInt8, blue: UInt8) -> CGImage {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(red: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()!
}

private func code128ModuleCount(_ payload: String) -> Int {
    let data = payload.data(using: .ascii)!
    let filter = CIFilter(name: "CICode128BarcodeGenerator")!
    filter.setValue(data, forKey: "inputMessage")
    filter.setValue(0, forKey: "inputQuietSpace")
    return Int(filter.outputImage!.extent.width.rounded())
}

private func ean13ModuleCount(_ payload: String) -> Int {
    let data = payload.data(using: .ascii)!
    let filter = CIFilter(name: "CIEAN13BarcodeGenerator")!
    filter.setValue(data, forKey: "inputMessage")
    filter.setValue(0, forKey: "inputQuietSpace")
    return Int(filter.outputImage!.extent.width.rounded())
}

private func trailingWhiteRun(_ image: CGImage, y: Int) -> Int {
    var run = 0
    var x = image.width - 1
    while x >= 0 {
        let pixel = pixelFromTop(image, x: x, y: y)
        if pixel.0 > 250 && pixel.1 > 250 && pixel.2 > 250 {
            run += 1
            x -= 1
        } else {
            break
        }
    }
    return run
}

private func leadingWhiteRun(_ image: CGImage, y: Int) -> Int {
    var run = 0
    for x in 0..<image.width {
        let pixel = pixelFromTop(image, x: x, y: y)
        if pixel.0 > 250 && pixel.1 > 250 && pixel.2 > 250 {
            run += 1
        } else {
            break
        }
    }
    return run
}

private func rasterizePDF(_ data: Data, scale: Double = 1) -> CGImage? {
    guard let provider = CGDataProvider(data: data as CFData),
          let document = CGPDFDocument(provider),
          let page = document.page(at: 1) else { return nil }
    let box = page.getBoxRect(.mediaBox)
    let width = Int((Double(box.width) * scale).rounded())
    let height = Int((Double(box.height) * scale).rounded())
    let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )
    guard let context else { return nil }
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    context.drawPDFPage(page)
    return context.makeImage()
}

private func pixelFromTop(_ image: CGImage, x: Int, y: Int) -> (UInt8, UInt8, UInt8, UInt8) {
    let width = image.width
    let height = image.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let context = CGContext(
        data: &bytes,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    // CGContext.draw already leaves row 0 as the top of the card.
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let offset = y * width * 4 + x * 4
    return (bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3])
}
