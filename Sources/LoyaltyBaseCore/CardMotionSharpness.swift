import CoreGraphics
import Foundation

/// Grayscale guide crop used to judge movement unsharpness.
public struct GuideLuma: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let samples: [UInt8]

    public init?(width: Int, height: Int, samples: [UInt8]) {
        guard width >= 3, height >= 3, width <= 4096, height <= 4096, samples.count == width * height else {
            return nil
        }
        self.width = width
        self.height = height
        self.samples = samples
    }
}

/// Downscales `image` to `analysisWidth` and returns 8-bit luminance.
/// The 480 px width is the calibration size used by on-device document scanners.
public func guideLuma(from image: CGImage, analysisWidth: Int = CardStillnessGate.analysisWidth) -> GuideLuma? {
    let sourceWidth = image.width
    let sourceHeight = image.height
    guard sourceWidth >= 3, sourceHeight >= 3, analysisWidth >= 3 else { return nil }
    let targetWidth = min(sourceWidth, analysisWidth)
    let targetHeight = Int((Double(sourceHeight) * Double(targetWidth) / Double(sourceWidth)).rounded())
    guard targetWidth >= 3, targetHeight >= 3, targetHeight <= 4096 else { return nil }

    guard let context = CGContext(
        data: nil,
        width: targetWidth,
        height: targetHeight,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceGray(),
        bitmapInfo: CGImageAlphaInfo.none.rawValue
    ) else { return nil }
    context.interpolationQuality = .medium
    context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
    guard let raw = context.data else { return nil }

    let bytesPerRow = context.bytesPerRow
    var samples = [UInt8](repeating: 0, count: targetWidth * targetHeight)
    for y in 0..<targetHeight {
        let row = raw.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
        for x in 0..<targetWidth {
            samples[y * targetWidth + x] = row[x]
        }
    }
    return GuideLuma(width: targetWidth, height: targetHeight, samples: samples)
}

/// Variance of the 3×3 Laplacian. High values mean crisp edges; motion blur and defocus
/// both pull the score down. This is the Pech-Pacheco focus measure used by OpenCV
/// (`Laplacian` then population variance).
public func laplacianVariance(_ luma: GuideLuma) -> Double {
    let width = luma.width
    let height = luma.height
    let samples = luma.samples
    guard width >= 3, height >= 3 else { return 0 }

    var sum = 0.0
    var sumOfSquares = 0.0
    var count = 0.0
    for y in 1..<(height - 1) {
        for x in 1..<(width - 1) {
            let index = y * width + x
            let response = Double(samples[index - width])
                + Double(samples[index + width])
                + Double(samples[index - 1])
                + Double(samples[index + 1])
                - 4 * Double(samples[index])
            sum += response
            sumOfSquares += response * response
            count += 1
        }
    }
    guard count > 0 else { return 0 }
    let mean = sum / count
    return max(0, sumOfSquares / count - mean * mean)
}

/// Noise-resistant Tenengrad focus measure: applies a light 3×3 Gaussian pre-blur to suppress
/// high-ISO webcam grain, then computes Sobel gradient energy (`Gx² + Gy²`) on an 8×8 grid of
/// blocks and averages the sharpest 25% of blocks so clean minimalist cards with small logos
/// score just as accurately as busy cards.
public func tenengradSharpness(_ luma: GuideLuma) -> Double {
    let width = luma.width
    let height = luma.height
    let samples = luma.samples
    guard width >= 5, height >= 5 else { return 0 }

    // 3×3 Gaussian pre-smoothing [1,2,1; 2,4,2; 1,2,1] / 16 to suppress sensor grain
    var smooth = [Double](repeating: 0, count: width * height)
    for y in 1..<(height - 1) {
        let row = y * width
        for x in 1..<(width - 1) {
            let idx = row + x
            let val = Double(samples[idx - width - 1]) + 2 * Double(samples[idx - width]) + Double(samples[idx - width + 1])
                + 2 * Double(samples[idx - 1]) + 4 * Double(samples[idx]) + 2 * Double(samples[idx + 1])
                + Double(samples[idx + width - 1]) + 2 * Double(samples[idx + width]) + Double(samples[idx + width + 1])
            smooth[idx] = val / 16.0
        }
    }

    let gridX = min(8, max(1, (width - 4) / 8))
    let gridY = min(8, max(1, (height - 4) / 8))
    var blockSums = [Double](repeating: 0, count: gridX * gridY)
    var blockCounts = [Int](repeating: 0, count: gridX * gridY)

    let innerW = width - 4
    let innerH = height - 4
    for y in 2..<(height - 2) {
        let by = min(gridY - 1, ((y - 2) * gridY) / max(innerH, 1))
        let row = y * width
        for x in 2..<(width - 2) {
            let bx = min(gridX - 1, ((x - 2) * gridX) / max(innerW, 1))
            let idx = row + x
            let gx = -smooth[idx - width - 1] + smooth[idx - width + 1]
                - 2 * smooth[idx - 1] + 2 * smooth[idx + 1]
                - smooth[idx + width - 1] + smooth[idx + width + 1]
            let gy = -smooth[idx - width - 1] - 2 * smooth[idx - width] - smooth[idx - width + 1]
                + smooth[idx + width - 1] + 2 * smooth[idx + width] + smooth[idx + width + 1]
            let blockIdx = by * gridX + bx
            blockSums[blockIdx] += (gx * gx + gy * gy) / 16.0
            blockCounts[blockIdx] += 1
        }
    }

    var blockMeans: [Double] = []
    blockMeans.reserveCapacity(gridX * gridY)
    for i in 0..<(gridX * gridY) where blockCounts[i] > 0 {
        blockMeans.append(blockSums[i] / Double(blockCounts[i]))
    }
    guard !blockMeans.isEmpty else { return 0 }
    blockMeans.sort(by: >)
    let topCount = max(1, (blockMeans.count + 3) / 4)
    let topSum = blockMeans.prefix(topCount).reduce(0, +)
    return topSum / Double(topCount)
}

/// Estimates the fraction of pixels in `image` (outside `excludedRects`, e.g. white barcode bands)
/// that belong to clipped, low-saturation specular glare clusters.
public func artworkGlareFraction(in image: CGImage, excluding excludedRects: [CGRect] = []) -> Double {
    let sourceW = image.width
    let sourceH = image.height
    guard sourceW >= 8, sourceH >= 8 else { return 0 }

    let targetW = min(sourceW, 240)
    let targetH = max(8, Int((Double(sourceH) * Double(targetW) / Double(sourceW)).rounded()))
    let scaleX = Double(targetW) / Double(sourceW)
    let scaleY = Double(targetH) / Double(sourceH)

    var bytes = [UInt8](repeating: 0, count: targetW * targetH * 4)
    guard let context = CGContext(
        data: &bytes,
        width: targetW,
        height: targetH,
        bitsPerComponent: 8,
        bytesPerRow: targetW * 4,
        space: calibratedSRGBColorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return 0 }
    context.interpolationQuality = .low
    context.draw(image, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))

    let scaledExcluded = excludedRects.map { rect in
        CGRect(
            x: rect.minX * scaleX,
            y: rect.minY * scaleY,
            width: rect.width * scaleX,
            height: rect.height * scaleY
        )
    }

    // Mark candidate clipped low-saturation pixels
    var clipped = [Bool](repeating: false, count: targetW * targetH)
    var eligible = [Bool](repeating: false, count: targetW * targetH)
    var eligibleCount = 0

    for y in 0..<targetH {
        for x in 0..<targetW {
            let pt = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
            if scaledExcluded.contains(where: { $0.contains(pt) }) {
                continue
            }
            let idx = y * targetW + x
            eligible[idx] = true
            eligibleCount += 1

            let off = idx * 4
            let r = Double(bytes[off]) / 255.0
            let g = Double(bytes[off + 1]) / 255.0
            let b = Double(bytes[off + 2]) / 255.0
            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let sat = maxC > 1e-4 ? (maxC - minC) / maxC : 0
            if luma > 0.94 && sat < 0.08 {
                clipped[idx] = true
            }
        }
    }
    guard eligibleCount > 0 else { return 0 }

    // Count only clustered glare (pixels with ≥4 clipped 8-neighbors) so thin white text/borders don't count.
    var glarePixels = 0
    for y in 1..<(targetH - 1) {
        for x in 1..<(targetW - 1) {
            let idx = y * targetW + x
            guard clipped[idx] else { continue }
            var neighbors = 0
            for dy in -1...1 {
                for dx in -1...1 where !(dx == 0 && dy == 0) {
                    if clipped[(y + dy) * targetW + (x + dx)] {
                        neighbors += 1
                    }
                }
            }
            if neighbors >= 4 {
                glarePixels += 1
            }
        }
    }
    return Double(glarePixels) / Double(eligibleCount)
}

/// Mean absolute grayscale difference between two crops of the same size.
/// Document scanners use this as the hold-still signal: a moving card scores high.
public func meanAbsoluteDifference(_ current: GuideLuma, _ previous: GuideLuma) -> Double? {
    guard current.width == previous.width,
          current.height == previous.height,
          current.samples.count == previous.samples.count,
          !current.samples.isEmpty else { return nil }
    var sum = 0 as Int64
    for index in 0..<current.samples.count {
        sum += Int64(abs(Int(current.samples[index]) - Int(previous.samples[index])))
    }
    return Double(sum) / Double(current.samples.count)
}

/// Result of comparing one guide crop with the previous one.
public enum CardFrameGate: Equatable, Sendable {
    /// The first crop, or a crop whose size changed, so movement is not known yet.
    case waiting
    /// The card is moving, or its edges are smeared.
    case unsteady(motion: Double, sharpness: Double)
    /// Still and sharp, but not yet held long enough to photograph.
    case settling(framesHeld: Int, motion: Double, sharpness: Double)
    /// Movement unsharpness stayed acceptable for the required hold.
    case still(motion: Double, sharpness: Double)

    public var captureAllowed: Bool {
        if case .still = self { return true }
        return false
    }
}

/// Requires a steady, sharp card before a camera scan is allowed to take the picture.
///
/// Thresholds match the hold-still path used by on-device ID scanners (iapp eKYC, the same
/// Laplacian gate as docuSnap): on a grayscale crop at most 480 px wide, Laplacian variance
/// must be at least 45 and the mean absolute difference from the previous frame at most 8,
/// for 4 frames in a row. One sharp frame during a wobble does not pass.
public struct CardStillnessGate: Sendable {
    public static let analysisWidth = 480
    public static let minimumLaplacianVariance = 45.0
    public static let maximumMeanAbsoluteDifference = 8.0
    public static let requiredStableFrames = 4

    public var minimumLaplacianVariance: Double
    public var maximumMeanAbsoluteDifference: Double
    public var requiredStableFrames: Int
    public private(set) var framesHeld = 0

    private var previous: GuideLuma?

    public init(
        minimumLaplacianVariance: Double = CardStillnessGate.minimumLaplacianVariance,
        maximumMeanAbsoluteDifference: Double = CardStillnessGate.maximumMeanAbsoluteDifference,
        requiredStableFrames: Int = CardStillnessGate.requiredStableFrames
    ) {
        self.minimumLaplacianVariance = minimumLaplacianVariance
        self.maximumMeanAbsoluteDifference = maximumMeanAbsoluteDifference
        self.requiredStableFrames = requiredStableFrames
    }

    public mutating func reset() {
        framesHeld = 0
        previous = nil
    }

    public mutating func observe(_ luma: GuideLuma) -> CardFrameGate {
        let sharpness = laplacianVariance(luma)
        guard let previous, previous.width == luma.width, previous.height == luma.height else {
            self.previous = luma
            framesHeld = 0
            return .waiting
        }
        let motion = meanAbsoluteDifference(luma, previous) ?? .greatestFiniteMagnitude
        self.previous = luma
        if motion <= maximumMeanAbsoluteDifference, sharpness >= minimumLaplacianVariance {
            framesHeld += 1
        } else {
            framesHeld = 0
        }
        if framesHeld >= max(requiredStableFrames, 1) {
            return .still(motion: motion, sharpness: sharpness)
        }
        if framesHeld > 0 {
            return .settling(framesHeld: framesHeld, motion: motion, sharpness: sharpness)
        }
        return .unsteady(motion: motion, sharpness: sharpness)
    }
}

/// The short "hold still" line replaces the alignment guide while the card is moving
/// or the steady hold is already underway. A soft but motionless frame keeps the guide.
public func cardHoldStillPrompt(
    _ gate: CardFrameGate,
    maximumMotion: Double = CardStillnessGate.maximumMeanAbsoluteDifference
) -> Bool {
    switch gate {
    case .waiting:
        return false
    case .unsteady(let motion, _):
        return motion > maximumMotion
    case .settling, .still:
        return true
    }
}

/// Specific, actionable live guidance shown during camera scanning.
public enum CardScanCue: Equatable, Sendable {
    case align
    case moveCloser
    case holdFlatter
    case reduceGlare
    case holdStill
    case capturing
}

/// Evaluates candidate outlines against `guideRect` and live quality signals to pick the most
/// actionable user cue when no valid card lock has been achieved yet (or during a steady hold).
public func cardScanCue(
    selectedOutline: CardOutline?,
    rawCandidates: [CardOutline],
    guideRect: CGRect,
    glareFraction: Double = 0,
    isMoving: Bool = false,
    isSharp: Bool = true,
    burstProgress: Double = 0,
    minGuideAreaFraction: CGFloat = 0.35,
    maxSkewDegrees: Double = 24.0,
    maxGlareFraction: Double = 0.055
) -> CardScanCue {
    if selectedOutline != nil {
        if glareFraction > maxGlareFraction {
            return .reduceGlare
        }
        if burstProgress >= 1.0 {
            return .capturing
        }
        if isMoving || burstProgress > 0 {
            return .holdStill
        }
        return isSharp ? .holdStill : .align
    }

    let guideArea = guideRect.width * guideRect.height
    guard guideArea > 1 else { return .align }
    let expandedGuide = guideRect.insetBy(dx: -guideRect.width * 0.2, dy: -guideRect.height * 0.2)
    let inGuide = rawCandidates.map { $0.canonicalized() }.filter { candidate in
        candidate.corners.allSatisfy { expandedGuide.contains($0) }
    }
    if inGuide.contains(where: { outlineArea($0) >= guideArea * minGuideAreaFraction && outlineMaxSkewDegrees($0) > maxSkewDegrees }) {
        return .holdFlatter
    }
    if inGuide.contains(where: {
        let area = outlineArea($0)
        return area >= guideArea * 0.12 && area < guideArea * minGuideAreaFraction
    }) {
        return .moveCloser
    }
    return .align
}
