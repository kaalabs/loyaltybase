import CoreGraphics
import CoreImage
import XCTest
@testable import LoyaltyBaseCore

final class CardRendererTests: XCTestCase {
    func testNameTruncatesToTheLimit() {
        let width: (String) -> Double = { Double($0.count) }
        XCTAssertEqual(fittedMemberName("Alex", width: width, limit: 10), "Alex")
        let fitted = fittedMemberName(String(repeating: "N", count: 40), width: width, limit: 10)
        XCTAssertLessThanOrEqual(width(fitted), 10)
        XCTAssertTrue(fitted.hasSuffix("…"))
    }

    func testBarcodeBandAndQuietZone() {
        let face = CardFace(
            image: solidImage(width: 20, height: 20, red: 0, green: 0, blue: 0),
            memberName: "Alex Lind",
            expiryDisplay: "08/2028",
            displayNumber: "4539 2218 0041"
        )
        let image = renderCard(face, pixelsPerMillimetre: 8)
        XCTAssertEqual(image.width, Int((85.60 * 8).rounded()))
        XCTAssertEqual(image.height, Int((53.98 * 8).rounded()))
        let quiet = pixelFromTop(image, x: 8, y: Int((43.48 * 8).rounded()))
        XCTAssertGreaterThan(quiet.0, 250)
        XCTAssertGreaterThan(quiet.1, 250)
        XCTAssertGreaterThan(quiet.2, 250)

        let y = Int((43.48 * 8).rounded())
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

    func testQuietZoneMatchesMeasuredCode128Modules() {
        let payload = "453922180041"
        let face = CardFace(
            image: solidImage(width: 20, height: 20, red: 0, green: 0, blue: 0),
            memberName: "Alex Lind",
            expiryDisplay: "08/2028",
            displayNumber: payload
        )
        let image = renderCard(face, pixelsPerMillimetre: 8)
        let moduleCount = code128ModuleCount(payload)
        let expectedQuiet = 10.0 * Double(image.width) / Double(moduleCount + 20)
        let y = Int((43.48 * 8).rounded())
        let whiteRun = leadingWhiteRun(image, y: y)
        XCTAssertEqual(Double(whiteRun), expectedQuiet, accuracy: 2)

        let symbolModules = 11 * payload.count + 35
        if moduleCount < symbolModules {
            let legacyInset = 10.0 * Double(image.width) / Double(11 * payload.count + 55)
            XCTAssertGreaterThan(Double(whiteRun), legacyInset)
        }
    }

    func testEAN13QuietZonesAreElevenAndSevenModules() {
        let payload = "2621100000004"
        let face = CardFace(
            image: solidImage(width: 20, height: 20, red: 255, green: 255, blue: 255),
            memberName: "Alex",
            expiryDisplay: nil,
            displayNumber: payload
        )
        let image = renderCard(face, pixelsPerMillimetre: 8)
        let modules = ean13ModuleCount(payload)
        XCTAssertEqual(modules, 95)
        let y = Int((43.48 * 8).rounded())
        let left = 11.0 * Double(image.width) / Double(modules + 18)
        let right = 7.0 * Double(image.width) / Double(modules + 18)
        XCTAssertEqual(Double(leadingWhiteRun(image, y: y)), left, accuracy: 2)
        XCTAssertEqual(Double(trailingWhiteRun(image, y: y)), right, accuracy: 2)
        let firstBar = min(image.width - 1, Int(left.rounded(.up)))
        let pixel = pixelFromTop(image, x: firstBar, y: y)
        XCTAssertLessThan(pixel.0, 40)
    }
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
