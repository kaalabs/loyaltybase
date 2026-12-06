import CoreGraphics
import Foundation

/// One candidate frame collected during a steady hold burst.
public struct CardBurstSample: Sendable {
    public var image: CGImage
    public var outline: CardOutline
    public var sharpness: Double
    public var glareFraction: Double
    public var barcodes: [LocatedBarcode]

    public init(
        image: CGImage,
        outline: CardOutline,
        sharpness: Double,
        glareFraction: Double = 0,
        barcodes: [LocatedBarcode] = []
    ) {
        self.image = image
        self.outline = outline.canonicalized()
        self.sharpness = sharpness
        self.glareFraction = glareFraction
        self.barcodes = barcodes
    }

    public var qualityScore: Double {
        sharpness * max(0.15, 1.0 - 2.0 * glareFraction)
    }
}

/// Output of merging a steady burst of card frames into a single denoised, rectified ID-1 image.
public struct CardBurstResult: Sendable {
    public var stackedRectifiedCard: CGImage
    public var consensusOutline: CardOutline
    public var bestSample: CardBurstSample
    public var insetOutline: CardOutline
    public var stackedFrameCount: Int
}

/// Component-wise median of four card corners across a burst of canonicalized outlines.
public func medianCardOutline(_ outlines: [CardOutline]) -> CardOutline? {
    guard !outlines.isEmpty else { return nil }
    let canonical = outlines.map { $0.canonicalized() }
    func median(_ values: [CGFloat]) -> CGFloat {
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[mid - 1] + sorted[mid]) / 2
        }
        return sorted[mid]
    }
    return CardOutline(
        topLeft: CGPoint(x: median(canonical.map(\.topLeft.x)), y: median(canonical.map(\.topLeft.y))),
        topRight: CGPoint(x: median(canonical.map(\.topRight.x)), y: median(canonical.map(\.topRight.y))),
        bottomRight: CGPoint(x: median(canonical.map(\.bottomRight.x)), y: median(canonical.map(\.bottomRight.y))),
        bottomLeft: CGPoint(x: median(canonical.map(\.bottomLeft.x)), y: median(canonical.map(\.bottomLeft.y)))
    )
}

/// Maximum corner displacement (in pixels) between any outline in the burst and the median outline.
public func outlineMaxSpread(_ outlines: [CardOutline]) -> CGFloat {
    guard outlines.count >= 2, let consensus = medianCardOutline(outlines) else { return 0 }
    let ref = consensus.corners
    var maxDist: CGFloat = 0
    for outline in outlines {
        let pts = outline.canonicalized().corners
        for i in 0..<4 {
            let d = hypot(pts[i].x - ref[i].x, pts[i].y - ref[i].y)
            if d > maxDist { maxDist = d }
        }
    }
    return maxDist
}

/// Pixel-wise multi-frame stacker for aligned canonical-size rectified card frames.
/// When 4 or more frames are provided, computes an unbiased symmetric trimmed mean at each pixel
/// (dropping both the brightest and darkest sample) to cut random sensor grain while rejecting
/// transient specular glints and dark outlier noise with zero brightness bias.
public func stackRectifiedCardFrames(_ frames: [CGImage]) -> CGImage? {
    guard let first = frames.first else { return nil }
    guard frames.count > 1 else { return first }

    let width = first.width
    let height = first.height
    let sameSize = frames.filter { $0.width == width && $0.height == height }
    guard sameSize.count > 1 else { return first }

    let buffers = sameSize.compactMap { rgbaBytes(of: $0) }
    guard buffers.count > 1 else { return first }

    let count = buffers.count
    let pixelCount = width * height
    var output = [UInt8](repeating: 255, count: pixelCount * 4)
    let symmetricTrim = count >= 4
    let divisor = symmetricTrim ? (count - 2) : count

    for i in 0..<pixelCount {
        let off = i * 4
        if symmetricTrim {
            var sumR = 0, sumG = 0, sumB = 0
            var maxLuma = -1
            var minLuma = Int.max
            var brightestIndex = 0
            var darkestIndex = 0
            for f in 0..<count {
                let buf = buffers[f]
                let r = Int(buf[off])
                let g = Int(buf[off + 1])
                let b = Int(buf[off + 2])
                let luma = r * 54 + g * 183 + b * 19
                if luma > maxLuma {
                    maxLuma = luma
                    brightestIndex = f
                }
                if luma < minLuma {
                    minLuma = luma
                    darkestIndex = f
                }
                sumR += r
                sumG += g
                sumB += b
            }
            if brightestIndex == darkestIndex {
                darkestIndex = (brightestIndex + 1) % count
            }
            let dropHi = buffers[brightestIndex]
            let dropLo = buffers[darkestIndex]
            sumR -= Int(dropHi[off]) + Int(dropLo[off])
            sumG -= Int(dropHi[off + 1]) + Int(dropLo[off + 1])
            sumB -= Int(dropHi[off + 2]) + Int(dropLo[off + 2])
            output[off] = UInt8(clamping: (sumR + divisor / 2) / divisor)
            output[off + 1] = UInt8(clamping: (sumG + divisor / 2) / divisor)
            output[off + 2] = UInt8(clamping: (sumB + divisor / 2) / divisor)
        } else {
            var sumR = 0, sumG = 0, sumB = 0
            for f in 0..<count {
                let buf = buffers[f]
                sumR += Int(buf[off])
                sumG += Int(buf[off + 1])
                sumB += Int(buf[off + 2])
            }
            output[off] = UInt8(clamping: (sumR + divisor / 2) / divisor)
            output[off + 1] = UInt8(clamping: (sumG + divisor / 2) / divisor)
            output[off + 2] = UInt8(clamping: (sumB + divisor / 2) / divisor)
        }
    }

    return cgImage(rgba: output, width: width, height: height)
}

/// Selects the sharpest, lowest-glare frames from a steady burst, rectifies them onto the same
/// canonical ID-1 pixel grid, and stacks them into a clean denoised card image.
public func mergeCardBurst(
    _ samples: [CardBurstSample],
    maxFramesToStack: Int = 4,
    maxLongSide: Int = 1400
) -> CardBurstResult? {
    guard !samples.isEmpty else { return nil }
    let outlines = samples.map(\.outline)
    guard let consensus = medianCardOutline(outlines) else { return nil }

    let ranked = samples.sorted { $0.qualityScore > $1.qualityScore }
    guard let best = ranked.first else { return nil }

    let cardWidth = max(
        hypot(consensus.topRight.x - consensus.topLeft.x, consensus.topRight.y - consensus.topLeft.y),
        hypot(consensus.bottomRight.x - consensus.bottomLeft.x, consensus.bottomRight.y - consensus.bottomLeft.y)
    )
    let spread = outlineMaxSpread(outlines)
    let allowStacking = samples.count >= 2 && spread <= max(10.0, cardWidth * 0.025)

    // Rectify the best frame first to establish canonical target dimensions
    let primaryOutline = allowStacking ? consensus : best.outline
    guard let primaryRectified = rectifiedCardImage(
        best.image,
        outline: primaryOutline,
        insetFraction: 0.015,
        maxLongSide: maxLongSide
    ) else { return nil }

    guard allowStacking else {
        return CardBurstResult(
            stackedRectifiedCard: primaryRectified.image,
            consensusOutline: primaryOutline,
            bestSample: best,
            insetOutline: primaryRectified.insetOutline,
            stackedFrameCount: 1
        )
    }

    let targetWidth = primaryRectified.image.width
    var rectifiedFrames: [CGImage] = [primaryRectified.image]
    let topCandidates = ranked.dropFirst().prefix(max(0, maxFramesToStack - 1))
    for sample in topCandidates {
        // Use each frame's own outline to align sub-pixel hand micro-shifts onto the exact same grid
        if let warped = rectifiedCardImage(
            sample.image,
            outline: sample.outline,
            insetFraction: 0.015,
            maxLongSide: targetWidth
        ), warped.image.width == targetWidth, warped.image.height == primaryRectified.image.height {
            rectifiedFrames.append(warped.image)
        }
    }

    let stacked = stackRectifiedCardFrames(rectifiedFrames) ?? primaryRectified.image
    return CardBurstResult(
        stackedRectifiedCard: stacked,
        consensusOutline: consensus,
        bestSample: best,
        insetOutline: primaryRectified.insetOutline,
        stackedFrameCount: rectifiedFrames.count
    )
}
