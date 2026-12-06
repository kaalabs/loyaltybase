import CoreGraphics
import XCTest
@testable import LoyaltyBaseCore

final class CardColorCalibrationTests: XCTestCase {
    func testBarcodeReferenceCorrectsWarmTungstenCastAndMilkyVeil() throws {
        let width = 320
        let height = 200
        var bytes = [UInt8](repeating: 255, count: width * height * 4)

        // Warm-tinted white card background: RGB (230, 212, 180)
        for y in 0..<height {
            for x in 0..<width {
                let off = (y * width + x) * 4
                bytes[off] = 230
                bytes[off + 1] = 212
                bytes[off + 2] = 180
            }
        }
        // Barcode in bottom band with milky black bars (RGB 30, 28, 25) on warm white (230, 212, 180)
        let barcode = CGRect(x: 40, y: 130, width: 240, height: 50)
        for y in 135..<175 {
            for x in 50..<270 where (x / 6) % 2 == 0 {
                let off = (y * width + x) * 4
                bytes[off] = 30
                bytes[off + 1] = 28
                bytes[off + 2] = 25
            }
        }

        let image = try XCTUnwrap(cgImage(rgba: bytes, width: width, height: height))
        let profile = estimateCardCalibration(in: image, barcodeRects: [barcode])
        XCTAssertEqual(profile.source, .barcodeReference)
        XCTAssertGreaterThan(profile.gainB, profile.gainR, "Blue gain should boost warm tungsten tint")
        XCTAssertGreaterThan(profile.blackFloor, 0.05, "Should detect milky glossy veil floor")

        let corrected = applyCardColorCalibration(image, profile: profile)
        let outBytes = try XCTUnwrap(rgbaBytes(of: corrected))
        let bgOff = (40 * width + 160) * 4
        let spread = max(outBytes[bgOff], max(outBytes[bgOff + 1], outBytes[bgOff + 2]))
            - min(outBytes[bgOff], min(outBytes[bgOff + 1], outBytes[bgOff + 2]))
        XCTAssertLessThan(spread, 16, "Warm background should become neutral white: RGB=(\(outBytes[bgOff]), \(outBytes[bgOff+1]), \(outBytes[bgOff+2]))")

        // Black bar should get darker after veil subtraction
        let barOff = (150 * width + 52) * 4
        XCTAssertLessThan(outBytes[barOff], 18)
    }

    func testColoredBarcodeBackgroundSkipsBarcodeWhiteBalance() throws {
        let width = 300
        let height = 188
        var bytes = [UInt8](repeating: 255, count: width * height * 4)

        // Bright yellow card with black barcode printed directly on yellow (245, 220, 40)
        for i in 0..<(width * height) {
            let off = i * 4
            bytes[off] = 245
            bytes[off + 1] = 220
            bytes[off + 2] = 40
        }
        let barcode = CGRect(x: 40, y: 120, width: 220, height: 48)
        for y in 124..<164 {
            for x in 50..<250 where (x / 6) % 2 == 0 {
                let off = (y * width + x) * 4
                bytes[off] = 10
                bytes[off + 1] = 10
                bytes[off + 2] = 10
            }
        }
        let image = try XCTUnwrap(cgImage(rgba: bytes, width: width, height: height))
        let profile = estimateCardCalibration(in: image, barcodeRects: [barcode])
        XCTAssertEqual(profile.source, .identity)
    }

    func testSuppressLocalizedGlareSoftensSpecularHotspotWithoutDullingWhiteCard() throws {
        // 1. Dark blue card with a small specular white glare blob in the center
        let width = 160
        let height = 100
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let off = (y * width + x) * 4
                let inBlob = (x - 80) * (x - 80) + (y - 50) * (y - 50) <= 36
                if inBlob {
                    bytes[off] = 252
                    bytes[off + 1] = 252
                    bytes[off + 2] = 252
                } else {
                    bytes[off] = 25
                    bytes[off + 1] = 65
                    bytes[off + 2] = 160
                }
            }
        }
        let glared = try XCTUnwrap(cgImage(rgba: bytes, width: width, height: height))
        let fixed = suppressLocalizedGlare(glared)
        let out = try XCTUnwrap(rgbaBytes(of: fixed))
        let centerOff = (50 * width + 80) * 4
        XCTAssertLessThan(out[centerOff], 210, "Specular hotspot on dark blue card should be softened")

        // 2. Pure white card stays bright white
        let whiteBytes = [UInt8](repeating: 250, count: width * height * 4)
        let whiteCard = try XCTUnwrap(cgImage(rgba: whiteBytes, width: width, height: height))
        let keptWhite = suppressLocalizedGlare(whiteCard)
        let whiteOut = try XCTUnwrap(rgbaBytes(of: keptWhite))
        XCTAssertGreaterThanOrEqual(whiteOut[centerOff], 248)
    }
}
