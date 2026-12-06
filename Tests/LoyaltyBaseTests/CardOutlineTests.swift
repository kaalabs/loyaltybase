import CoreGraphics
import XCTest
@testable import LoyaltyBaseCore

final class CardOutlineTests: XCTestCase {
    func testVisionBoundingBoxUsesTopLeftPixels() {
        let rect = imageRect(
            fromVisionBoundingBox: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4),
            imageSize: CGSize(width: 100, height: 100)
        )
        XCTAssertEqual(rect, CGRect(x: 10, y: 40, width: 30, height: 40))
    }

    func testSelectCardOutlinePrefersTheCardOverTheCameraFrame() {
        let image = CGSize(width: 1280, height: 720)
        let guide = CGRect(x: 200, y: 120, width: 634, height: 400)
        let card = CardOutline(rect: CGRect(x: 280, y: 180, width: 397, height: 250))
        let frame = CardOutline(rect: CGRect(x: 0, y: 0, width: 1280, height: 720))
        let barcode = CGRect(x: 320, y: 360, width: 200, height: 40)

        let chosen = selectCardOutline([frame, card], imageSize: image, barcodeRects: [barcode], guideRect: guide)
        XCTAssertEqual(chosen, card)
    }

    func testSelectCardOutlineRejectsTheCameraFrame() {
        let chosen = selectCardOutline(
            [CardOutline(rect: CGRect(x: 0, y: 0, width: 1280, height: 720))],
            imageSize: CGSize(width: 1280, height: 720),
            barcodeRects: [CGRect(x: 500, y: 400, width: 180, height: 40)],
            guideRect: CGRect(x: 200, y: 120, width: 634, height: 400)
        )
        XCTAssertNil(chosen)
    }

    func testSelectCardOutlineRejectsARectangleThatMissesTheBarcode() {
        let guide = CGRect(x: 200, y: 120, width: 634, height: 400)
        let card = CardOutline(rect: CGRect(x: 280, y: 180, width: 397, height: 250))
        let barcodeOutside = CGRect(x: 220, y: 140, width: 40, height: 20)
        let chosen = selectCardOutline(
            [card],
            imageSize: CGSize(width: 1280, height: 720),
            barcodeRects: [barcodeOutside],
            guideRect: guide
        )
        XCTAssertNil(chosen)
    }

    func testPerspectiveCorrectionDropsTheSurroundings() throws {
        let image = surroundedCardImage()
        let outline = CardOutline(rect: CGRect(x: 40, y: 30, width: 120, height: 76))
        let corrected = try XCTUnwrap(perspectiveCorrectedCardImage(image, outline: outline))
        XCTAssertLessThan(corrected.width, image.width - 20)
        XCTAssertLessThan(corrected.height, image.height - 20)
        let pixel = try XCTUnwrap(pixelFromTop(corrected, x: corrected.width / 2, y: corrected.height / 2))
        XCTAssertGreaterThan(pixel.0, pixel.2)
        XCTAssertGreaterThan(pixel.0, 180)
    }

    func testUprightCardImageRotatesWhenTheBarcodeIsAtTheTop() throws {
        let image = twoToneImage(width: 80, height: 40)
        let rotated = uprightCardImage(image, barcodeMidYFromTop: 4)
        let top = try XCTUnwrap(pixelFromTop(rotated, x: 10, y: 4))
        XCTAssertGreaterThan(top.2, top.0)
    }

    func testCanonicalizedOrdersRotatedCornersClockwiseWithLongTopEdge() {
        let scrambled = CardOutline(
            topLeft: CGPoint(x: 300, y: 200),
            topRight: CGPoint(x: 100, y: 100),
            bottomRight: CGPoint(x: 100, y: 200),
            bottomLeft: CGPoint(x: 300, y: 100)
        )
        let canonical = scrambled.canonicalized()
        XCTAssertEqual(canonical.topLeft, CGPoint(x: 100, y: 100))
        XCTAssertEqual(canonical.topRight, CGPoint(x: 300, y: 100))
        XCTAssertEqual(canonical.bottomRight, CGPoint(x: 300, y: 200))
        XCTAssertEqual(canonical.bottomLeft, CGPoint(x: 100, y: 200))
    }

    func testHomographyMapsQuadCornersAndCenterAccurately() throws {
        let quad = CardOutline(
            topLeft: CGPoint(x: 120, y: 80),
            topRight: CGPoint(x: 360, y: 80),
            bottomRight: CGPoint(x: 400, y: 240),
            bottomLeft: CGPoint(x: 80, y: 240)
        )
        let target = CGSize(width: 300, height: 189)
        let homography = try XCTUnwrap(CardHomography.mapping(quad: quad, to: target))
        let mappedTL = homography.apply(to: quad.topLeft)
        let mappedBR = homography.apply(to: quad.bottomRight)
        XCTAssertEqual(mappedTL.x, 0, accuracy: 0.5)
        XCTAssertEqual(mappedTL.y, 0, accuracy: 0.5)
        XCTAssertEqual(mappedBR.x, target.width, accuracy: 0.5)
        XCTAssertEqual(mappedBR.y, target.height, accuracy: 0.5)
    }

    func testSelectCardOutlineRejectsSeverelySkewedAndTinyInnerBoxes() {
        let image = CGSize(width: 1280, height: 720)
        let guide = CGRect(x: 200, y: 120, width: 634, height: 400)
        let tinyInner = CardOutline(rect: CGRect(x: 400, y: 260, width: 200, height: 126))
        let skewed = CardOutline(
            topLeft: CGPoint(x: 360, y: 150),
            topRight: CGPoint(x: 680, y: 150),
            bottomRight: CGPoint(x: 820, y: 470),
            bottomLeft: CGPoint(x: 220, y: 470)
        )
        let barcode = CGRect(x: 440, y: 310, width: 120, height: 30)
        XCTAssertNil(selectCardOutline([tinyInner, skewed], imageSize: image, barcodeRects: [barcode], guideRect: guide))

        let validCard = CardOutline(rect: CGRect(x: 260, y: 160, width: 475, height: 300))
        XCTAssertEqual(
            selectCardOutline([validCard], imageSize: image, barcodeRects: [], guideRect: guide, requireBarcode: false),
            validCard
        )
    }

    func testExtractCardFromPhotoRectifiesCardOnDeskAndSkipsFullBleedGraphic() throws {
        // 1. Physical red ID-1 card photographed on a dark desk background (~38% of photo area)
        let photoW = 640
        let photoH = 480
        let ctx = CGContext(
            data: nil, width: photoW, height: photoH, bitsPerComponent: 8, bytesPerRow: photoW * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(red: 0.12, green: 0.15, blue: 0.22, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: photoW, height: photoH))
        // Crisp white-bordered red card centered in the photo (ID-1: 380 × 240)
        ctx.setFillColor(CGColor(red: 0.92, green: 0.18, blue: 0.18, alpha: 1))
        ctx.fill(CGRect(x: 130, y: 120, width: 380, height: 240))
        let deskPhoto = try XCTUnwrap(ctx.makeImage())

        let extracted = try XCTUnwrap(extractCardFromPhoto(deskPhoto))
        let aspect = CGFloat(extracted.image.width) / CGFloat(extracted.image.height)
        XCTAssertEqual(aspect, CGFloat(printCardWidthMillimetres / printCardHeightMillimetres), accuracy: 0.05)
        let center = try XCTUnwrap(pixelFromTop(extracted.image, x: extracted.image.width / 2, y: extracted.image.height / 2))
        XCTAssertGreaterThan(center.0, 170)
        XCTAssertLessThan(center.2, 80)

        // 2. Full-bleed solid graphic with no desk surround must return nil (left untouched)
        let fullCtx = CGContext(
            data: nil, width: 400, height: 252, bitsPerComponent: 8, bytesPerRow: 400 * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        fullCtx.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1))
        fullCtx.fill(CGRect(x: 0, y: 0, width: 400, height: 252))
        let fullBleed = try XCTUnwrap(fullCtx.makeImage())
        XCTAssertNil(extractCardFromPhoto(fullBleed))
    }

    func testCardGraphicAllowsBarcodeFreeFrontArtworkMode() throws {
        let photoW = 640
        let photoH = 480
        let ctx = CGContext(
            data: nil, width: photoW, height: photoH, bitsPerComponent: 8, bytesPerRow: photoW * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(red: 0.08, green: 0.08, blue: 0.1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: photoW, height: photoH))
        ctx.setFillColor(CGColor(red: 0.1, green: 0.72, blue: 0.35, alpha: 1))
        ctx.fill(CGRect(x: 130, y: 120, width: 380, height: 240))
        let image = try XCTUnwrap(ctx.makeImage())
        let guide = CGRect(x: 100, y: 90, width: 440, height: 280)

        XCTAssertNil(cardGraphic(in: image, alignedTo: guide, requireBarcode: true))
        let front = try XCTUnwrap(cardGraphic(in: image, alignedTo: guide, requireBarcode: false))
        XCTAssertTrue(front.barcodes.isEmpty)
        let center = try XCTUnwrap(pixelFromTop(front.image, x: front.image.width / 2, y: front.image.height / 2))
        XCTAssertGreaterThan(center.1, 140)
    }
}

private func surroundedCardImage() -> CGImage {
    let width = 240
    let height = 160
    let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    // Top-left pixel rect (40, 30, 120, 76) is this bottom-left rectangle.
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 40, y: height - 30 - 76, width: 120, height: 76))
    return context.makeImage()!
}

private func twoToneImage(width: Int, height: Int) -> CGImage {
    let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: height / 2, width: width, height: height / 2))
    return context.makeImage()!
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
