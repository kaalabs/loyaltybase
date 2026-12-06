import CoreGraphics
import XCTest
@testable import LoyaltyBaseCore

final class CardBurstStackerTests: XCTestCase {
    func testMedianCardOutlineRejectsSingleFrameCornerOutlier() throws {
        let normal = CardOutline(rect: CGRect(x: 100, y: 80, width: 400, height: 252))
        let shifted = CardOutline(rect: CGRect(x: 102, y: 81, width: 400, height: 252))
        let outlier = CardOutline(
            topLeft: CGPoint(x: 160, y: 120),
            topRight: CGPoint(x: 500, y: 80),
            bottomRight: CGPoint(x: 500, y: 332),
            bottomLeft: CGPoint(x: 100, y: 332)
        )
        let consensus = try XCTUnwrap(medianCardOutline([normal, shifted, normal, outlier, shifted]))
        XCTAssertEqual(consensus.topLeft.x, 102, accuracy: 2.5)
        XCTAssertEqual(consensus.topLeft.y, 81, accuracy: 2.5)
    }

    func testStackRectifiedCardFramesReducesRandomNoiseAndSuppressesTransientGlint() throws {
        let width = 80
        let height = 50
        let trueLevel = 110
        var frames: [CGImage] = []

        // Create 5 noisy frames with deterministic zero-mean noise per pixel + 1 bright transient glint in frame 2
        let offsets = [-18, 16, -14, 18, -2]
        for (frameIndex, baseNoise) in offsets.enumerated() {
            var bytes = [UInt8](repeating: 255, count: width * height * 4)
            for y in 0..<height {
                for x in 0..<width {
                    let sign = ((x + y) % 2 == 0) ? 1 : -1
                    var val = trueLevel + baseNoise * sign
                    // Inject a localized specular glint only in frame 2 around (40, 25)
                    if frameIndex == 2 && abs(x - 40) <= 3 && abs(y - 25) <= 3 {
                        val = 252
                    }
                    let clamped = UInt8(clamping: val)
                    let off = (y * width + x) * 4
                    bytes[off] = clamped
                    bytes[off + 1] = clamped
                    bytes[off + 2] = clamped
                }
            }
            frames.append(try XCTUnwrap(cgImage(rgba: bytes, width: width, height: height)))
        }

        let stacked = try XCTUnwrap(stackRectifiedCardFrames(frames))
        let singleBytes = try XCTUnwrap(rgbaBytes(of: frames[0]))
        let stackedBytes = try XCTUnwrap(rgbaBytes(of: stacked))

        func meanAbsError(_ bytes: [UInt8]) -> Double {
            var sum = 0.0
            for i in 0..<(width * height) {
                sum += abs(Double(bytes[i * 4]) - Double(trueLevel))
            }
            return sum / Double(width * height)
        }

        let singleError = meanAbsError(singleBytes)
        let stackedError = meanAbsError(stackedBytes)
        XCTAssertLessThan(stackedError, singleError * 0.5, "Stacking should cut noise error by >2x")

        // Glint pixel (40, 25) should be rejected by upper-trimmed mean and stay close to trueLevel
        let glintOff = (25 * width + 40) * 4
        XCTAssertLessThan(abs(Int(stackedBytes[glintOff]) - trueLevel), 20)
    }

    func testMergeCardBurstSelectsSharpestFramesAndProducesCanonicalID1() throws {
        let width = 360
        let height = 240
        let outline = CardOutline(rect: CGRect(x: 40, y: 30, width: 280, height: 176))
        let base = solidCardImage(width: width, height: height, cardRect: CGRect(x: 40, y: 30, width: 280, height: 176))

        let samples = [
            CardBurstSample(image: base, outline: outline, sharpness: 120, glareFraction: 0.01),
            CardBurstSample(image: base, outline: outline, sharpness: 260, glareFraction: 0.0),
            CardBurstSample(image: base, outline: outline, sharpness: 210, glareFraction: 0.02),
            CardBurstSample(image: base, outline: outline, sharpness: 190, glareFraction: 0.01),
        ]
        let merged = try XCTUnwrap(mergeCardBurst(samples, maxFramesToStack: 4))
        XCTAssertEqual(merged.stackedFrameCount, 4)
        XCTAssertEqual(merged.bestSample.sharpness, 260)
        let aspect = Double(merged.stackedRectifiedCard.width) / Double(merged.stackedRectifiedCard.height)
        XCTAssertEqual(aspect, printCardWidthMillimetres / printCardHeightMillimetres, accuracy: 0.03)
    }

    private func solidCardImage(width: Int, height: Int, cardRect: CGRect) -> CGImage {
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: calibratedSRGBColorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(red: 0.85, green: 0.25, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: cardRect.minX, y: CGFloat(height) - cardRect.maxY, width: cardRect.width, height: cardRect.height))
        return ctx.makeImage()!
    }
}
