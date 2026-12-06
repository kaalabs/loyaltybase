import CoreGraphics
import XCTest
@testable import LoyaltyBaseCore

final class CameraGuideTests: XCTestCase {
    func testCardGuideRectIsCenteredID1() {
        let guide = cardGuideRect(in: CGSize(width: 800, height: 500))
        let aspect = printCardWidthMillimetres / printCardHeightMillimetres
        XCTAssertEqual(guide.midX, 400, accuracy: 0.01)
        XCTAssertEqual(guide.midY, 250, accuracy: 0.01)
        XCTAssertEqual(guide.width / guide.height, aspect, accuracy: 0.001)
        XCTAssertLessThanOrEqual(guide.width, 800 * 0.72 + 0.01)
        XCTAssertLessThanOrEqual(guide.height, 500 * 0.72 + 0.01)
        XCTAssertGreaterThan(guide.width, 100)
    }

    func testZoomedVideoRectIsTheCenterHalfAtTwoX() {
        let rect = zoomedVideoRect(
            videoPixelSize: CGSize(width: 1280, height: 720),
            viewSize: CGSize(width: 1280, height: 720),
            zoom: 2
        )
        XCTAssertEqual(rect, CGRect(x: 320, y: 180, width: 640, height: 360))
    }

    func testZoomedVideoRectStaysCenteredWhenTheViewIsTallerThanTheVideo() {
        let video = CGSize(width: 1280, height: 720)
        let rect = zoomedVideoRect(videoPixelSize: video, viewSize: CGSize(width: 780, height: 516), zoom: 2)
        XCTAssertEqual(rect.midX, video.width / 2, accuracy: 1)
        XCTAssertEqual(rect.midY, video.height / 2, accuracy: 1)
        XCTAssertLessThan(rect.width, video.width * 0.6)
        XCTAssertGreaterThan(rect.width, video.width * 0.4)
    }

    func testFittedVideoRectLetterboxesAWideFrame() {
        let fitted = fittedVideoRect(
            videoPixelSize: CGSize(width: 200, height: 100),
            viewSize: CGSize(width: 100, height: 100)
        )
        XCTAssertEqual(fitted, CGRect(x: 0, y: 25, width: 100, height: 50))
    }

    func testCropRectMatchesTheGuideInTopLeftPixels() {
        let crop = cgImageCropRect(
            videoPixelSize: CGSize(width: 200, height: 100),
            viewSize: CGSize(width: 200, height: 100),
            guideRect: CGRect(x: 20, y: 10, width: 80, height: 50)
        )
        XCTAssertEqual(crop, CGRect(x: 20, y: 10, width: 80, height: 50))
    }

    func testCropRectSelectsTheTopOfALetterboxedFrame() {
        let crop = cgImageCropRect(
            videoPixelSize: CGSize(width: 200, height: 100),
            viewSize: CGSize(width: 100, height: 100),
            guideRect: CGRect(x: 0, y: 25, width: 100, height: 25)
        )
        XCTAssertEqual(crop, CGRect(x: 0, y: 0, width: 200, height: 50))
    }

    func testCropRectIsNullWhenTheGuideMissesTheVideo() {
        let crop = cgImageCropRect(
            videoPixelSize: CGSize(width: 200, height: 100),
            viewSize: CGSize(width: 100, height: 100),
            guideRect: CGRect(x: 0, y: 0, width: 20, height: 10)
        )
        XCTAssertTrue(crop.isNull)
    }

    func testCropRectIsolatesTheAlignedRegionOfAnImage() throws {
        let image = twoToneImage(width: 200, height: 100)
        let cropRect = cgImageCropRect(
            videoPixelSize: CGSize(width: 200, height: 100),
            viewSize: CGSize(width: 200, height: 100),
            guideRect: CGRect(x: 0, y: 0, width: 200, height: 50)
        )
        let cropped = try XCTUnwrap(image.cropping(to: cropRect))
        XCTAssertEqual(cropped.width, 200)
        XCTAssertEqual(cropped.height, 50)
        let topPixel = try XCTUnwrap(pixelFromTop(cropped, x: 10, y: 25))
        let bottomRect = cgImageCropRect(
            videoPixelSize: CGSize(width: 200, height: 100),
            viewSize: CGSize(width: 200, height: 100),
            guideRect: CGRect(x: 0, y: 50, width: 200, height: 50)
        )
        let bottom = try XCTUnwrap(image.cropping(to: bottomRect))
        let bottomPixel = try XCTUnwrap(pixelFromTop(bottom, x: 10, y: 25))
        XCTAssertGreaterThan(topPixel.0, topPixel.2)
        XCTAssertGreaterThan(bottomPixel.2, bottomPixel.0)
    }

    func testFullFrameGuideRectMatchesZoomedCropWithoutPreCroppingVideo() {
        let video = CGSize(width: 1920, height: 1080)
        let view = CGSize(width: 780, height: 516)
        let guide = cardGuideRect(in: view)
        let fullGuide = fullFrameGuideRect(videoPixelSize: video, viewSize: view, guideRect: guide, zoom: 2)
        let zoomRect = zoomedVideoRect(videoPixelSize: video, viewSize: view, zoom: 2)
        let subCrop = cgImageCropRect(videoPixelSize: zoomRect.size, viewSize: view, guideRect: guide)
        let expected = subCrop.offsetBy(dx: zoomRect.minX, dy: zoomRect.minY)
        XCTAssertEqual(fullGuide.minX, expected.minX, accuracy: 2)
        XCTAssertEqual(fullGuide.minY, expected.minY, accuracy: 2)
        XCTAssertEqual(fullGuide.width, expected.width, accuracy: 2)
        XCTAssertEqual(fullGuide.height, expected.height, accuracy: 2)
    }

    func testViewPointMapsVideoPixelsToPreviewAndSupportsMirroring() {
        let video = CGSize(width: 1280, height: 720)
        let view = CGSize(width: 1280, height: 720)
        let mapped = viewPoint(
            fromVideoPixel: CGPoint(x: 480, y: 270),
            videoPixelSize: video,
            viewSize: view,
            zoom: 2,
            mirrored: false
        )
        XCTAssertEqual(mapped.x, 320, accuracy: 0.5)
        XCTAssertEqual(mapped.y, 180, accuracy: 0.5)

        let mirrored = viewPoint(
            fromVideoPixel: CGPoint(x: 480, y: 270),
            videoPixelSize: video,
            viewSize: view,
            zoom: 2,
            mirrored: true
        )
        XCTAssertEqual(mirrored.x, 960, accuracy: 0.5)
        XCTAssertEqual(mirrored.y, 180, accuracy: 0.5)
    }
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
