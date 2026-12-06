import CoreGraphics
import XCTest
@testable import LoyaltyBaseCore

final class CardMotionSharpnessTests: XCTestCase {
    func testLaplacianVarianceDropsWhenBarcodeEdgesAreSmeared() {
        let sharp = barcodeLuma()
        let smeared = horizontalBoxBlur(sharp, radius: 8)
        let sharpScore = laplacianVariance(sharp)
        let smearedScore = laplacianVariance(smeared)

        XCTAssertGreaterThan(sharpScore, CardStillnessGate.minimumLaplacianVariance)
        XCTAssertLessThan(smearedScore, CardStillnessGate.minimumLaplacianVariance)
        XCTAssertGreaterThan(sharpScore, smearedScore * 4)
    }

    func testMeanAbsoluteDifferenceStaysLowForASteadyCardAndRisesWhenItShifts() {
        let frame = barcodeLuma()
        XCTAssertEqual(meanAbsoluteDifference(frame, frame), 0)

        let exposureFlicker = offset(frame, by: 3)
        let flicker = meanAbsoluteDifference(exposureFlicker, frame)
        XCTAssertEqual(flicker ?? -1, 3, accuracy: 0.001)
        XCTAssertLessThanOrEqual(flicker ?? 999, CardStillnessGate.maximumMeanAbsoluteDifference)

        let shifted = translate(frame, by: 12)
        let motion = meanAbsoluteDifference(shifted, frame) ?? 0
        XCTAssertGreaterThan(motion, CardStillnessGate.maximumMeanAbsoluteDifference)
    }

    func testCaptureWaitsForASteadySharpHold() {
        var gate = CardStillnessGate()
        let frame = barcodeLuma()
        let sharpness = laplacianVariance(frame)

        XCTAssertEqual(gate.observe(frame), .waiting)
        XCTAssertFalse(gate.observe(frame).captureAllowed)

        gate.reset()
        XCTAssertEqual(gate.observe(frame), .waiting)
        for expected in 1..<CardStillnessGate.requiredStableFrames {
            let decision = gate.observe(frame)
            XCTAssertEqual(
                decision,
                .settling(framesHeld: expected, motion: 0, sharpness: sharpness)
            )
            XCTAssertFalse(decision.captureAllowed)
        }

        let ready = gate.observe(frame)
        XCTAssertEqual(ready, .still(motion: 0, sharpness: sharpness))
        XCTAssertTrue(ready.captureAllowed)
    }

    func testAShiftDuringTheHoldCancelsTheCapture() {
        var gate = CardStillnessGate()
        let frame = barcodeLuma()
        XCTAssertEqual(gate.observe(frame), .waiting)
        XCTAssertFalse(gate.observe(frame).captureAllowed)
        XCTAssertFalse(gate.observe(frame).captureAllowed)

        let shifted = translate(frame, by: 12)
        let rejected = gate.observe(shifted)
        guard case .unsteady(let motion, _) = rejected else {
            return XCTFail("expected an unsteady frame, got \(rejected)")
        }
        XCTAssertGreaterThan(motion, CardStillnessGate.maximumMeanAbsoluteDifference)
        XCTAssertFalse(rejected.captureAllowed)

        guard case .settling(let framesHeld, _, _) = gate.observe(shifted) else {
            return XCTFail("the hold should start again after the card stops")
        }
        XCTAssertEqual(framesHeld, 1)
    }

    func testAStillBlurryFrameIsNeverPhotographed() {
        var gate = CardStillnessGate()
        let smeared = horizontalBoxBlur(barcodeLuma(), radius: 8)
        XCTAssertEqual(gate.observe(smeared), .waiting)
        for _ in 0..<8 {
            let decision = gate.observe(smeared)
            XCTAssertFalse(decision.captureAllowed)
            guard case .unsteady(_, let sharpness) = decision else {
                return XCTFail("expected a blurry frame, got \(decision)")
            }
            XCTAssertLessThan(sharpness, CardStillnessGate.minimumLaplacianVariance)
        }
    }

    func testAResizeDropsThePreviousFrame() throws {
        var gate = CardStillnessGate()
        XCTAssertEqual(gate.observe(barcodeLuma()), .waiting)
        let resized = try XCTUnwrap(GuideLuma(width: 32, height: 24, samples: [UInt8](repeating: 140, count: 32 * 24)))
        XCTAssertEqual(gate.observe(resized), .waiting)
        XCTAssertEqual(gate.framesHeld, 0)
    }

    func testHoldStillPromptTracksMovementRatherThanASoftStillFrame() {
        XCTAssertFalse(cardHoldStillPrompt(.waiting))
        XCTAssertFalse(cardHoldStillPrompt(.unsteady(motion: 2, sharpness: 10)))
        XCTAssertTrue(cardHoldStillPrompt(.unsteady(motion: 20, sharpness: 80)))
        XCTAssertTrue(cardHoldStillPrompt(.settling(framesHeld: 2, motion: 1, sharpness: 90)))
        XCTAssertTrue(cardHoldStillPrompt(.still(motion: 1, sharpness: 90)))
    }

    func testGuideLumaUsesTheCalibratedWidthAndKeepsSharpEdges() throws {
        let wide = try XCTUnwrap(guideLuma(from: barImage(width: 960, height: 320)))
        XCTAssertEqual(wide.width, CardStillnessGate.analysisWidth)
        XCTAssertEqual(wide.height, 160)

        let native = try XCTUnwrap(guideLuma(from: barImage(width: 480, height: 160)))
        XCTAssertEqual(native.width, 480)
        XCTAssertEqual(native.height, 160)
        XCTAssertGreaterThan(laplacianVariance(native), CardStillnessGate.minimumLaplacianVariance)
    }

    func testTenengradSharpnessPrefersCleanMinimalistLogoOverNoisyBlurredFrame() throws {
        // Minimalist sharp card: solid 200 gray with one crisp dark logo block in the middle
        let width = 320
        let height = 200
        var minimalist = [UInt8](repeating: 200, count: width * height)
        for y in 75..<125 {
            for x in 120..<200 {
                minimalist[y * width + x] = 30
            }
        }
        let sharpMinimal = try XCTUnwrap(GuideLuma(width: width, height: height, samples: minimalist))

        // Out-of-focus blurry frame with heavy ±18 high-ISO pixel checkerboard noise
        var noisyBlurry = [UInt8](repeating: 140, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let jitter = ((x + y) % 2 == 0) ? 18 : -18
                noisyBlurry[y * width + x] = UInt8(clamping: 140 + jitter)
            }
        }
        let noisy = try XCTUnwrap(GuideLuma(width: width, height: height, samples: noisyBlurry))

        XCTAssertGreaterThan(tenengradSharpness(sharpMinimal), tenengradSharpness(noisy) * 3)
    }

    func testArtworkGlareFractionDetectsClusteredHotspotAndIgnoresExcludedBarcode() throws {
        let width = 200
        let height = 126
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let off = (y * width + x) * 4
                let inGlare = x >= 60 && x < 120 && y >= 20 && y < 60
                let inBarcode = y >= 85
                if inGlare || inBarcode {
                    bytes[off] = 252
                    bytes[off + 1] = 252
                    bytes[off + 2] = 252
                } else {
                    bytes[off] = 40
                    bytes[off + 1] = 90
                    bytes[off + 2] = 170
                }
            }
        }
        let image = try XCTUnwrap(cgImage(rgba: bytes, width: width, height: height))
        let glare = artworkGlareFraction(in: image, excluding: [CGRect(x: 0, y: 85, width: 200, height: 41)])
        XCTAssertGreaterThan(glare, 0.08)
    }

    func testCardScanCuePrioritizesGlareSkewAndDistanceCorrectly() {
        let guide = CGRect(x: 100, y: 80, width: 500, height: 315)
        let good = CardOutline(rect: CGRect(x: 140, y: 105, width: 420, height: 265))
        let tiny = CardOutline(rect: CGRect(x: 240, y: 170, width: 200, height: 126))
        let skewed = CardOutline(
            topLeft: CGPoint(x: 270, y: 100),
            topRight: CGPoint(x: 430, y: 100),
            bottomRight: CGPoint(x: 590, y: 370),
            bottomLeft: CGPoint(x: 110, y: 370)
        )

        XCTAssertEqual(cardScanCue(selectedOutline: good, rawCandidates: [good], guideRect: guide, glareFraction: 0.12), .reduceGlare)
        XCTAssertEqual(cardScanCue(selectedOutline: good, rawCandidates: [good], guideRect: guide, burstProgress: 0.5), .holdStill)
        XCTAssertEqual(cardScanCue(selectedOutline: good, rawCandidates: [good], guideRect: guide, burstProgress: 1.0), .capturing)
        XCTAssertEqual(cardScanCue(selectedOutline: nil, rawCandidates: [skewed], guideRect: guide), .holdFlatter)
        XCTAssertEqual(cardScanCue(selectedOutline: nil, rawCandidates: [tiny], guideRect: guide), .moveCloser)
        XCTAssertEqual(cardScanCue(selectedOutline: nil, rawCandidates: [], guideRect: guide), .align)
    }
}

private func barcodeLuma() -> GuideLuma {
    let width = 480
    let height = 160
    var samples = [UInt8](repeating: 180, count: width * height)
    for y in 0..<height {
        for x in 0..<width where x % 8 < 3 {
            samples[y * width + x] = 70
        }
    }
    return GuideLuma(width: width, height: height, samples: samples)!
}

private func horizontalBoxBlur(_ luma: GuideLuma, radius: Int) -> GuideLuma {
    var output = [UInt8](repeating: 0, count: luma.samples.count)
    for y in 0..<luma.height {
        for x in 0..<luma.width {
            let start = max(0, x - radius)
            let end = min(luma.width - 1, x + radius)
            var sum = 0
            for sampleX in start...end {
                sum += Int(luma.samples[y * luma.width + sampleX])
            }
            output[y * luma.width + x] = UInt8(sum / (end - start + 1))
        }
    }
    return GuideLuma(width: luma.width, height: luma.height, samples: output)!
}

private func translate(_ luma: GuideLuma, by dx: Int) -> GuideLuma {
    var output = [UInt8](repeating: 180, count: luma.samples.count)
    for y in 0..<luma.height {
        for x in 0..<luma.width {
            let sourceX = x - dx
            let sample: UInt8
            if sourceX >= 0, sourceX < luma.width {
                sample = luma.samples[y * luma.width + sourceX]
            } else {
                sample = 70
            }
            output[y * luma.width + x] = sample
        }
    }
    return GuideLuma(width: luma.width, height: luma.height, samples: output)!
}

private func offset(_ luma: GuideLuma, by delta: Int) -> GuideLuma {
    let samples = luma.samples.map { sample -> UInt8 in
        UInt8(min(255, max(0, Int(sample) + delta)))
    }
    return GuideLuma(width: luma.width, height: luma.height, samples: samples)!
}

private func barImage(width: Int, height: Int) -> CGImage {
    let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(gray: 220 / 255, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(CGColor(gray: 30 / 255, alpha: 1))
    var x = 0
    while x < width {
        context.fill(CGRect(x: x, y: 0, width: min(6, width - x), height: height))
        x += 16
    }
    return context.makeImage()!
}
