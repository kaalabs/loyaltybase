import CoreGraphics
import CoreText
import XCTest
@testable import LoyaltyBaseCore

final class CardArtworkTests: XCTestCase {
    func testDetailMaskCoversTheBarcodeStripAndLeavesTheLogo() throws {
        let size = CGSize(width: 400, height: 250)
        let barcode = CGRect(x: 40, y: 180, width: 320, height: 40)
        let mask = cardDetailMask(
            imageSize: size,
            barcodeRects: [barcode],
            text: [
                (text: "Harbor", bounds: CGRect(x: 30, y: 24, width: 110, height: 28)),
                (text: "2621 1000 0000 4", bounds: CGRect(x: 50, y: 222, width: 220, height: 16)),
            ]
        )
        let band = try XCTUnwrap(mask.band)
        XCTAssertEqual(band.minX, 0)
        XCTAssertEqual(band.maxX, 400)
        XCTAssertEqual(band.maxY, 250)
        XCTAssertLessThan(band.minY, barcode.minY)
        XCTAssertGreaterThan(band.minY, 150)
        XCTAssertTrue(mask.patches.isEmpty)
        XCTAssertFalse(band.contains(CGPoint(x: 40, y: 30)))
    }

    func testExpiryPrintedInTheArtworkIsPatchedOnItsOwn() {
        let size = CGSize(width: 400, height: 250)
        let barcode = CGRect(x: 40, y: 200, width: 300, height: 30)
        let expiry = CGRect(x: 40, y: 36, width: 72, height: 16)
        let mask = cardDetailMask(
            imageSize: size,
            barcodeRects: [barcode],
            text: [(text: "08/2028", bounds: expiry)]
        )
        XCTAssertEqual(mask.patches.count, 1)
        XCTAssertTrue(mask.patches[0].intersects(expiry))
        XCTAssertFalse(mask.band?.contains(expiry) ?? true)
    }

    func testApplyCardDetailMaskPaintsOverTheBarcodeWithTheArtworkAboveIt() throws {
        let image = artworkOverBarcode()
        let mask = CardDetailMask(band: CGRect(x: 0, y: 80, width: 200, height: 40), patches: [])
        let distilled = applyCardDetailMask(image, mask: mask)
        let kept = try XCTUnwrap(pixelFromTop(distilled, x: 20, y: 20))
        let covered = try XCTUnwrap(pixelFromTop(distilled, x: 20, y: 100))
        XCTAssertGreaterThan(kept.0, 180)
        XCTAssertGreaterThan(covered.0, 180)
        XCTAssertLessThan(covered.2, 40)
    }

    func testSanitizedArtworkKeepsTheBrandAndDropsTheBarcode() throws {
        let scene = cardScene()
        let artwork = try XCTUnwrap(sanitizedCardArtwork(scene.image, outline: scene.outline, barcodeRects: [scene.barcode]))
        try assertBrandArtwork(artwork)
    }

    func testRotationDirectionMovesTheLeftEdgeDown() throws {
        let context = CGContext(
            data: nil, width: 80, height: 80, bitsPerComponent: 8, bytesPerRow: 320,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 80))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 40, y: 0, width: 40, height: 80))
        let image = try XCTUnwrap(context.makeImage())
        let turned = try XCTUnwrap(rotatedCardImage(image, angle: .pi / 2))
        let bottom = try XCTUnwrap(pixelFromTop(turned, x: turned.width / 2, y: turned.height - 8))
        XCTAssertGreaterThan(bottom.0, 180)
    }

    func testUpsideDownCardKeepsTheBrandAboveTheBarcode() throws {
        let width = 400
        let height = 300
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0, green: 0.2, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 80, y: 80, width: 240, height: 150))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 80, y: 180, width: 240, height: 50))
        let image = try XCTUnwrap(context.makeImage())
        let outline = CardOutline(rect: CGRect(x: 80, y: 70, width: 240, height: 150))
        let barcode = CGRect(x: 80, y: 70, width: 240, height: 50)
        let artwork = try XCTUnwrap(sanitizedCardArtwork(image, outline: outline, barcodeRects: [barcode]))
        try assertBrandArtwork(artwork)
    }

    func testTiltedCardStaysAStraightBrandGraphic() throws {
        let scene = cardScene()
        let angle = 12 * CGFloat.pi / 180
        let tilted = try XCTUnwrap(rotatedCardImage(scene.image, angle: angle))
        let size = CGSize(width: scene.image.width, height: scene.image.height)
        let outline = CardOutline(
            topLeft: rotatedCardPoint(scene.outline.topLeft, imageSize: size, angle: angle),
            topRight: rotatedCardPoint(scene.outline.topRight, imageSize: size, angle: angle),
            bottomRight: rotatedCardPoint(scene.outline.bottomRight, imageSize: size, angle: angle),
            bottomLeft: rotatedCardPoint(scene.outline.bottomLeft, imageSize: size, angle: angle)
        )
        let barcode = boundsOf(barcodeCorners(scene.barcode).map { rotatedCardPoint($0, imageSize: size, angle: angle) })
        let artwork = try XCTUnwrap(sanitizedCardArtwork(tilted, outline: outline, barcodeRects: [barcode]))
        try assertBrandArtwork(artwork)
    }

    func testStoredArtworkSharpensARealEdgeAndLeavesFlatNoise() throws {
        let width = 80
        let height = 24
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let level: UInt8 = x < width / 2 ? 40 : 210
                bytes[offset] = level
                bytes[offset + 1] = level
                bytes[offset + 2] = level
            }
        }
        for y in 0..<height {
            let offset = (y * width + 8) * 4
            bytes[offset] = 41
            bytes[offset + 1] = 41
            bytes[offset + 2] = 41
        }

        let image = try XCTUnwrap(rgbaImage(bytes, width: width, height: height))
        let sharpened = sharpenStoredCardArtwork(image)
        let noise = try XCTUnwrap(pixelFromTop(sharpened, x: 8, y: 12))
        let flat = try XCTUnwrap(pixelFromTop(sharpened, x: 4, y: 12))
        let darkEdge = try XCTUnwrap(pixelFromTop(sharpened, x: width / 2 - 1, y: 12))
        let lightEdge = try XCTUnwrap(pixelFromTop(sharpened, x: width / 2, y: 12))

        XCTAssertEqual(noise.0, 41)
        XCTAssertEqual(flat.0, 40)
        XCTAssertLessThan(darkEdge.0, 40)
        XCTAssertGreaterThan(lightEdge.0, 210)
    }

    func testKeystoneTiltedCardRectifiesCleanlyWithoutBackgroundWedges() throws {
        // Draw a red ID-1 card warped as a trapezoid on a bright blue background
        let width = 480
        let height = 360
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0, green: 0.2, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // Top-left coords: top edge narrower than bottom edge (pitched backward ~18°)
        let tl = CGPoint(x: 110, y: 80)
        let tr = CGPoint(x: 370, y: 80)
        let br = CGPoint(x: 410, y: 260)
        let bl = CGPoint(x: 70, y: 260)
        let outline = CardOutline(topLeft: tl, topRight: tr, bottomRight: br, bottomLeft: bl)

        context.setFillColor(CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1))
        context.beginPath()
        context.move(to: CGPoint(x: tl.x, y: CGFloat(height) - tl.y))
        context.addLine(to: CGPoint(x: tr.x, y: CGFloat(height) - tr.y))
        context.addLine(to: CGPoint(x: br.x, y: CGFloat(height) - br.y))
        context.addLine(to: CGPoint(x: bl.x, y: CGFloat(height) - bl.y))
        context.closePath()
        context.fillPath()

        let image = try XCTUnwrap(context.makeImage())
        let rectified = try XCTUnwrap(rectifiedCardImage(image, outline: outline)?.image)
        let aspect = CGFloat(rectified.width) / CGFloat(rectified.height)
        XCTAssertEqual(aspect, CGFloat(printCardWidthMillimetres / printCardHeightMillimetres), accuracy: 0.03)

        // All four corners and edges must be red card, not blue background wedges
        for (x, y) in [(4, 4), (rectified.width - 5, 4), (4, rectified.height - 5), (rectified.width - 5, rectified.height - 5)] {
            let px = try XCTUnwrap(pixelFromTop(rectified, x: x, y: y))
            XCTAssertGreaterThan(px.0, 170, "corner (\(x),\(y)) leaked background: \(px)")
            XCTAssertLessThan(px.2, 60, "corner (\(x),\(y)) leaked background: \(px)")
        }
    }

    func testFullID1SanitizedArtworkPreservesEdgeLogosInCardRenderer() throws {
        // Red card with bright green markers near left and right edges, black barcode at bottom
        let width = 400
        let height = 300
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // Card rect in top-left coords: (40, 50, 320, 202) -> bottom-left y = 300 - 252 = 48
        context.setFillColor(CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 40, y: 48, width: 320, height: 202))
        // Left & right green edge logo markers in upper artwork (top-left y = 80..120 -> bottom-left y = 180..220)
        context.setFillColor(CGColor(red: 0.1, green: 0.9, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 54, y: 180, width: 24, height: 40))
        context.fill(CGRect(x: 322, y: 180, width: 24, height: 40))
        // Bottom black barcode strip
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 60, y: 58, width: 280, height: 45))

        let image = try XCTUnwrap(context.makeImage())
        let outline = CardOutline(rect: CGRect(x: 40, y: 50, width: 320, height: 202))
        let barcode = CGRect(x: 60, y: 197, width: 280, height: 45)
        let extracted = try XCTUnwrap(extractCardArtwork(image, outline: outline, barcodeRects: [barcode], applyTextDetailMask: false))

        // Unmasked rectifiedCard still contains the black barcode for AI OCR
        let rawBottom = try XCTUnwrap(pixelFromTop(extracted.rectifiedCard, x: extracted.rectifiedCard.width / 2, y: extracted.rectifiedCard.height - 20))
        XCTAssertLessThan(rawBottom.0, 50)

        // Render onto an actual ID-1 card and verify left/right edge markers were NOT cropped off
        let face = CardFace(image: extracted.artwork, memberName: "Alex", expiryDisplay: nil, displayNumber: "2621 1000 0000 4")
        let rendered = renderCard(face, pixelsPerMillimetre: 6, template: .standardID1)
        let leftMarker = try XCTUnwrap(pixelFromTop(rendered, x: Int(Double(rendered.width) * 0.07), y: Int(Double(rendered.height) * 0.25)))
        let rightMarker = try XCTUnwrap(pixelFromTop(rendered, x: Int(Double(rendered.width) * 0.93), y: Int(Double(rendered.height) * 0.25)))
        XCTAssertGreaterThan(leftMarker.1, 160, "Left logo marker was cropped off: \(leftMarker)")
        XCTAssertGreaterThan(rightMarker.1, 160, "Right logo marker was cropped off: \(rightMarker)")
    }

    func testLocalizedQRCodeMasksOnlyCornerWithoutWipingFullWidth() throws {
        let size = CGSize(width: 400, height: 252)
        let qr = CGRect(x: 310, y: 160, width: 70, height: 70)
        let mask = cardDetailMask(imageSize: size, barcodeRects: [qr], text: [])
        XCTAssertNil(mask.band)
        XCTAssertEqual(mask.patches.count, 1)
        XCTAssertTrue(mask.patches[0].intersects(qr))
    }

    func testMaskMemberNameRemovesPrintedNameAndKeepsBrandTitle() throws {
        let width = 600
        let height = 378
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        // Light blue card background
        ctx.setFillColor(CGColor(red: 0.88, green: 0.94, blue: 1.0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        func drawText(_ string: String, x: CGFloat, y: CGFloat, size: CGFloat) {
            let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font,
                NSAttributedString.Key(rawValue: kCTForegroundColorAttributeName as String): CGColor(red: 0.05, green: 0.05, blue: 0.05, alpha: 1),
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attrs))
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, ctx)
        }

        // Brand title near top (CoreGraphics bottom-left y = 270)
        drawText("HARBOR CLUB", x: 50, y: 270, size: 42)
        // Member name near lower-left (CoreGraphics bottom-left y = 80)
        drawText("ALEXANDER LIND", x: 50, y: 80, size: 32)

        let cardImage = try XCTUnwrap(ctx.makeImage())
        let masked = maskMemberName("Alexander Lind", in: cardImage)

        // Count dark ink pixels in brand row vs member-name row (single buffer read)
        func darkPixelCount(in image: CGImage, yRange: Range<Int>) throws -> Int {
            let bytes = try XCTUnwrap(rgbaBytes(of: image))
            let imgW = image.width
            var count = 0
            for y in yRange {
                for x in 40..<420 {
                    let off = (y * imgW + x) * 4
                    if bytes[off] < 90 && bytes[off + 1] < 90 && bytes[off + 2] < 90 {
                        count += 1
                    }
                }
            }
            return count
        }

        let brandBefore = try darkPixelCount(in: cardImage, yRange: 60..<125)
        let brandAfter = try darkPixelCount(in: masked, yRange: 60..<125)
        let nameBefore = try darkPixelCount(in: cardImage, yRange: 255..<315)
        let nameAfter = try darkPixelCount(in: masked, yRange: 255..<315)

        XCTAssertGreaterThan(brandBefore, 500)
        XCTAssertGreaterThan(nameBefore, 300)
        XCTAssertEqual(brandAfter, brandBefore, "Brand title must remain untouched")
        XCTAssertLessThan(nameAfter, 20, "Member name ink should be cleanly masked away")
    }
}

private func assertBrandArtwork(_ artwork: CGImage) throws {
    let aspect = CGFloat(artwork.width) / CGFloat(artwork.height)
    let id1 = CGFloat(printCardWidthMillimetres / printCardHeightMillimetres)
    XCTAssertEqual(aspect, id1, accuracy: 0.04)
    let center = try XCTUnwrap(pixelFromTop(artwork, x: artwork.width / 2, y: artwork.height / 3))
    let bottom = try XCTUnwrap(pixelFromTop(artwork, x: artwork.width / 2, y: artwork.height - 6))
    XCTAssertGreaterThan(center.0, 160)
    XCTAssertLessThan(center.2, 50)
    XCTAssertGreaterThan(bottom.0, 160)
    XCTAssertLessThan(bottom.2, 50)
}

private func cardScene() -> (image: CGImage, outline: CardOutline, barcode: CGRect) {
    let width = 400
    let height = 300
    let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(red: 0, green: 0.2, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 80, y: 80, width: 240, height: 150))
    context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 80, y: 80, width: 240, height: 50))
    let outline = CardOutline(rect: CGRect(x: 80, y: 70, width: 240, height: 150))
    return (context.makeImage()!, outline, CGRect(x: 80, y: 170, width: 240, height: 50))
}

private func barcodeCorners(_ rect: CGRect) -> [CGPoint] {
    [
        CGPoint(x: rect.minX, y: rect.minY),
        CGPoint(x: rect.maxX, y: rect.minY),
        CGPoint(x: rect.maxX, y: rect.maxY),
        CGPoint(x: rect.minX, y: rect.maxY),
    ]
}

private func boundsOf(_ points: [CGPoint]) -> CGRect {
    var box = CGRect(origin: points[0], size: .zero)
    for point in points.dropFirst() {
        box = box.union(CGRect(origin: point, size: .zero))
    }
    return box
}

private func artworkOverBarcode() -> CGImage {
    let width = 200
    let height = 120
    let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    // Top-left y 80...120 is the bottom strip in a bottom-left context.
    context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: 40))
    return context.makeImage()!
}

private func rgbaImage(_ bytes: [UInt8], width: Int, height: Int) -> CGImage? {
    let data = Data(bytes)
    return data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return nil }
        guard let context = CGContext(
            data: UnsafeMutableRawPointer(mutating: base),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        return context.makeImage()
    }
}

private func pixelFromTop(_ image: CGImage, x: Int, y: Int) -> (UInt8, UInt8, UInt8, UInt8)? {
    let width = image.width
    let height = image.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    guard let context = CGContext(
        data: &bytes,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    context.interpolationQuality = .none
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let offset = y * width * 4 + x * 4
    return (bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3])
}
