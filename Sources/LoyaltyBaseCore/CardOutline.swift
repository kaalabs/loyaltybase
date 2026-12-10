import CoreGraphics
import CoreImage
import Foundation
import Vision

/// Four corners of a card in image pixels. Origin is the top left, y grows downward.
public struct CardOutline: Equatable, Sendable {
    public var topLeft: CGPoint
    public var topRight: CGPoint
    public var bottomRight: CGPoint
    public var bottomLeft: CGPoint

    public init(topLeft: CGPoint, topRight: CGPoint, bottomRight: CGPoint, bottomLeft: CGPoint) {
        self.topLeft = topLeft
        self.topRight = topRight
        self.bottomRight = bottomRight
        self.bottomLeft = bottomLeft
    }

    public init(rect: CGRect) {
        self.init(
            topLeft: CGPoint(x: rect.minX, y: rect.minY),
            topRight: CGPoint(x: rect.maxX, y: rect.minY),
            bottomRight: CGPoint(x: rect.maxX, y: rect.maxY),
            bottomLeft: CGPoint(x: rect.minX, y: rect.maxY)
        )
    }

    public var corners: [CGPoint] {
        [topLeft, topRight, bottomRight, bottomLeft]
    }

    /// Reorders corners clockwise starting at top-left, with the longer opposite edge pair
    /// assigned to top/bottom so landscape cards are never rotated 90° by vertex-order jitter.
    public func canonicalized() -> CardOutline {
        let pts = corners
        let cx = pts.map(\.x).reduce(0, +) / 4
        let cy = pts.map(\.y).reduce(0, +) / 4
        // In top-left coordinates (y grows downward), ascending atan2 sorts clockwise.
        let ordered = pts.sorted { lhs, rhs in
            atan2(lhs.y - cy, lhs.x - cx) < atan2(rhs.y - cy, rhs.x - cx)
        }
        guard ordered.count == 4 else { return self }

        let pairA = (distance(ordered[0], ordered[1]) + distance(ordered[2], ordered[3])) / 2
        let pairB = (distance(ordered[1], ordered[2]) + distance(ordered[3], ordered[0])) / 2

        let rotated: [CGPoint]
        if pairB > pairA * 1.02 {
            rotated = [ordered[1], ordered[2], ordered[3], ordered[0]]
        } else {
            rotated = ordered
        }

        let topMidY = (rotated[0].y + rotated[1].y) / 2
        let bottomMidY = (rotated[2].y + rotated[3].y) / 2
        let topMidX = (rotated[0].x + rotated[1].x) / 2
        let bottomMidX = (rotated[2].x + rotated[3].x) / 2
        let useFlipped = (bottomMidY < topMidY - 1) || (abs(bottomMidY - topMidY) <= 1 && bottomMidX < topMidX)

        if useFlipped {
            return CardOutline(
                topLeft: rotated[2],
                topRight: rotated[3],
                bottomRight: rotated[0],
                bottomLeft: rotated[1]
            )
        }
        return CardOutline(
            topLeft: rotated[0],
            topRight: rotated[1],
            bottomRight: rotated[2],
            bottomLeft: rotated[3]
        )
    }

    /// Bilinearly insets the quadrilateral inward along its own perspective plane.
    public func insetBy(fractionX: CGFloat, fractionY: CGFloat) -> CardOutline {
        let fx = min(max(fractionX, 0), 0.25)
        let fy = min(max(fractionY, 0), 0.25)
        return CardOutline(
            topLeft: bilinearPoint(u: fx, v: fy),
            topRight: bilinearPoint(u: 1 - fx, v: fy),
            bottomRight: bilinearPoint(u: 1 - fx, v: 1 - fy),
            bottomLeft: bilinearPoint(u: fx, v: 1 - fy)
        )
    }

    /// Evaluates bilinear coordinates `(u, v)` in `[0, 1] × [0, 1]` on the quad.
    public func bilinearPoint(u: CGFloat, v: CGFloat) -> CGPoint {
        let wTL = (1 - u) * (1 - v)
        let wTR = u * (1 - v)
        let wBR = u * v
        let wBL = (1 - u) * v
        return CGPoint(
            x: wTL * topLeft.x + wTR * topRight.x + wBR * bottomRight.x + wBL * bottomLeft.x,
            y: wTL * topLeft.y + wTR * topRight.y + wBR * bottomRight.y + wBL * bottomLeft.y
        )
    }

    /// Bounding box in image coordinates.
    public var boundingBox: CGRect {
        let xs = corners.map(\.x)
        let ys = corners.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else {
            return .zero
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

/// Exact 3×3 projective homography mapping source quad coordinates to canonical rectified pixels.
public struct CardHomography: Equatable, Sendable {
    private let h11: Double
    private let h12: Double
    private let h13: Double
    private let h21: Double
    private let h22: Double
    private let h23: Double
    private let h31: Double
    private let h32: Double

    public static func mapping(quad: CardOutline, to size: CGSize) -> CardHomography? {
        guard size.width > 1, size.height > 1 else { return nil }
        let src = quad.corners
        let dst = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: size.width, y: 0),
            CGPoint(x: size.width, y: size.height),
            CGPoint(x: 0, y: size.height),
        ]

        var matrix = Array(repeating: Array(repeating: 0.0, count: 9), count: 8)
        for i in 0..<4 {
            let x = Double(src[i].x)
            let y = Double(src[i].y)
            let u = Double(dst[i].x)
            let v = Double(dst[i].y)
            matrix[2 * i] = [x, y, 1, 0, 0, 0, -u * x, -u * y, u]
            matrix[2 * i + 1] = [0, 0, 0, x, y, 1, -v * x, -v * y, v]
        }

        // Gaussian elimination with partial pivoting
        for col in 0..<8 {
            var pivotRow = col
            var maxAbs = abs(matrix[col][col])
            for row in (col + 1)..<8 {
                let candidate = abs(matrix[row][col])
                if candidate > maxAbs {
                    maxAbs = candidate
                    pivotRow = row
                }
            }
            guard maxAbs > 1e-10 else { return nil }
            if pivotRow != col {
                matrix.swapAt(col, pivotRow)
            }
            let pivot = matrix[col][col]
            for j in col..<9 {
                matrix[col][j] /= pivot
            }
            for row in 0..<8 where row != col {
                let factor = matrix[row][col]
                guard abs(factor) > 1e-15 else { continue }
                for j in col..<9 {
                    matrix[row][j] -= factor * matrix[col][j]
                }
            }
        }

        return CardHomography(
            h11: matrix[0][8], h12: matrix[1][8], h13: matrix[2][8],
            h21: matrix[3][8], h22: matrix[4][8], h23: matrix[5][8],
            h31: matrix[6][8], h32: matrix[7][8]
        )
    }

    public func apply(to point: CGPoint) -> CGPoint {
        let x = Double(point.x)
        let y = Double(point.y)
        let w = h31 * x + h32 * y + 1.0
        guard abs(w) > 1e-8 else { return .zero }
        return CGPoint(
            x: (h11 * x + h12 * y + h13) / w,
            y: (h21 * x + h22 * y + h23) / w
        )
    }

    public func apply(to rect: CGRect) -> CGRect {
        let mapped = [
            apply(to: CGPoint(x: rect.minX, y: rect.minY)),
            apply(to: CGPoint(x: rect.maxX, y: rect.minY)),
            apply(to: CGPoint(x: rect.maxX, y: rect.maxY)),
            apply(to: CGPoint(x: rect.minX, y: rect.maxY)),
        ]
        let xs = mapped.map(\.x)
        let ys = mapped.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else {
            return .zero
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

func imageRect(fromVisionBoundingBox box: CGRect, imageSize: CGSize) -> CGRect {
    CGRect(
        x: box.origin.x * imageSize.width,
        y: (1 - box.origin.y - box.height) * imageSize.height,
        width: box.width * imageSize.width,
        height: box.height * imageSize.height
    )
}

func imagePoint(fromVision point: CGPoint, imageSize: CGSize) -> CGPoint {
    CGPoint(x: point.x * imageSize.width, y: (1 - point.y) * imageSize.height)
}

/// Maximum interior corner deviation from 90° (in degrees), measuring perspective keystone skew.
public func outlineMaxSkewDegrees(_ outline: CardOutline) -> Double {
    let pts = outline.canonicalized().corners
    var maxDeviation = 0.0
    for i in 0..<4 {
        let prev = pts[(i + 3) % 4]
        let curr = pts[i]
        let next = pts[(i + 1) % 4]
        let ax = Double(prev.x - curr.x)
        let ay = Double(prev.y - curr.y)
        let bx = Double(next.x - curr.x)
        let by = Double(next.y - curr.y)
        let lenA = hypot(ax, ay)
        let lenB = hypot(bx, by)
        guard lenA > 1e-3, lenB > 1e-3 else { return 90 }
        let cosTheta = max(-1.0, min(1.0, (ax * bx + ay * by) / (lenA * lenB)))
        let degrees = acos(cosTheta) * 180.0 / .pi
        maxDeviation = max(maxDeviation, abs(degrees - 90.0))
    }
    return maxDeviation
}

/// Aspect ratio (long side / short side) of a quadrilateral in image pixels.
public func outlineAspectRatio(_ outline: CardOutline) -> Double {
    let c = outline.canonicalized()
    let horizontal = (distance(c.topLeft, c.topRight) + distance(c.bottomLeft, c.bottomRight)) / 2
    let vertical = (distance(c.topLeft, c.bottomLeft) + distance(c.topRight, c.bottomRight)) / 2
    guard horizontal > 1, vertical > 1 else { return 0 }
    return Double(max(horizontal, vertical) / min(horizontal, vertical))
}

/// Area of a quadrilateral in square image pixels.
public func outlineArea(_ outline: CardOutline) -> CGFloat {
    let points = outline.corners
    var sum: CGFloat = 0
    for index in points.indices {
        let next = points[(index + 1) % points.count]
        sum += points[index].x * next.y - next.x * points[index].y
    }
    return abs(sum) / 2
}

/// Picks the outline of the physical card. The whole camera frame, overly skewed trapezoids,
/// undersized inner boxes, and outlines outside the alignment guide are ignored.
public func selectCardOutline(
    _ candidates: [CardOutline],
    imageSize: CGSize,
    barcodeRects: [CGRect],
    guideRect: CGRect,
    barcodeQuads: [CardOutline] = [],
    requireBarcode: Bool = true,
    minGuideAreaFraction: CGFloat = 0.35,
    maxSkewDegrees: Double = 24.0
) -> CardOutline? {
    let target = printCardWidthMillimetres / printCardHeightMillimetres
    let expandedGuide = guideRect.insetBy(dx: -guideRect.width * 0.14, dy: -guideRect.height * 0.14)
    let barcodeCenters = barcodeRects.map { CGPoint(x: $0.midX, y: $0.midY) }
    guard guideRect.width > 1, guideRect.height > 1 else { return nil }
    if requireBarcode && barcodeCenters.isEmpty {
        return nil
    }

    let guideArea = guideRect.width * guideRect.height
    let frameArea = imageSize.width * imageSize.height
    let barcodeAngles = barcodeQuads.map { edgeOrientationMod90($0.canonicalized()) }

    var best: (outline: CardOutline, score: Double, area: CGFloat)?
    for rawCandidate in candidates {
        let candidate = rawCandidate.canonicalized()
        let ratio = outlineAspectRatio(candidate)
        guard ratio.isFinite, ratio > 0 else { continue }
        let aspectError = abs(ratio - target) / target
        guard aspectError <= 0.16 else { continue }
        let skew = outlineMaxSkewDegrees(candidate)
        guard skew <= maxSkewDegrees else { continue }
        guard expandedGuide.contains(candidate.topLeft),
              expandedGuide.contains(candidate.topRight),
              expandedGuide.contains(candidate.bottomRight),
              expandedGuide.contains(candidate.bottomLeft) else { continue }
        if requireBarcode {
            guard barcodeCenters.contains(where: { outlineContains(candidate, point: $0) }) else { continue }
        }
        let area = outlineArea(candidate)
        guard area >= guideArea * minGuideAreaFraction else { continue }
        guard area <= frameArea * 0.96 else { continue }

        // Lower score is better: reward accurate aspect, low skew, larger outer card area, and
        // edges parallel to any decoded barcode polygon.
        var anglePenalty = 0.0
        if !barcodeAngles.isEmpty {
            let cardAngle = edgeOrientationMod90(candidate)
            let minDiff = barcodeAngles.map { angleDifferenceMod90(cardAngle, $0) }.min() ?? 0
            if minDiff > 18.0 {
                anglePenalty = (minDiff - 18.0) * 0.01
            }
        }
        let fillBonus = min(Double(area / max(guideArea, 1)), 1.15) * 0.08
        let score = aspectError + (skew / 90.0) * 0.25 + anglePenalty - fillBonus

        if let current = best {
            if score < current.score - 0.005 || (abs(score - current.score) <= 0.005 && area > current.area) {
                best = (candidate, score, area)
            }
        } else {
            best = (candidate, score, area)
        }
    }
    return best?.outline
}

/// Perspective-rectifies the quadrilateral onto a canonical ID-1 (`85.60 : 53.98`) calibrated sRGB
/// image without upscaling past native quad pixel width. Also cleans dark/colored background
/// wedges that can leak through physical ID-1 rounded corners.
public func rectifiedCardImage(
    _ image: CGImage,
    outline: CardOutline,
    insetFraction: CGFloat = 0.015,
    maxLongSide: Int = 1400
) -> (image: CGImage, insetOutline: CardOutline)? {
    let canonical = outline.canonicalized()
    let insetOutline = canonical.insetBy(fractionX: insetFraction, fractionY: insetFraction)
    let nativeWidth = max(
        distance(insetOutline.topLeft, insetOutline.topRight),
        distance(insetOutline.bottomLeft, insetOutline.bottomRight)
    )
    guard nativeWidth >= 32 else { return nil }

    let clampedMax = max(64, maxLongSide)
    let targetWidth = min(max(Int(nativeWidth.rounded()), 48), clampedMax)
    let id1Aspect = printCardWidthMillimetres / printCardHeightMillimetres
    let targetHeight = max(32, Int((Double(targetWidth) / id1Aspect).rounded()))

    let source = CIImage(cgImage: image)
    let height = CGFloat(image.height)
    guard let filter = CIFilter(name: "CIPerspectiveCorrection") else { return nil }
    filter.setValue(source, forKey: kCIInputImageKey)
    filter.setValue(CIVector(cgPoint: ciPoint(insetOutline.topLeft, imageHeight: height)), forKey: "inputTopLeft")
    filter.setValue(CIVector(cgPoint: ciPoint(insetOutline.topRight, imageHeight: height)), forKey: "inputTopRight")
    filter.setValue(CIVector(cgPoint: ciPoint(insetOutline.bottomLeft, imageHeight: height)), forKey: "inputBottomLeft")
    filter.setValue(CIVector(cgPoint: ciPoint(insetOutline.bottomRight, imageHeight: height)), forKey: "inputBottomRight")

    guard let corrected = filter.outputImage,
          corrected.extent.width >= 16,
          corrected.extent.height >= 16 else { return nil }

    // Fused translate + exact ID-1 scale in the same Core Image graph (single resampling pass).
    let scaleX = CGFloat(targetWidth) / corrected.extent.width
    let scaleY = CGFloat(targetHeight) / corrected.extent.height
    let normalized = corrected
        .transformed(by: CGAffineTransform(translationX: -corrected.extent.minX, y: -corrected.extent.minY))
        .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
    let targetExtent = CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)
    guard let rendered = sharedCardContext.createCGImage(
        normalized.clampedToExtent().cropped(to: targetExtent),
        from: targetExtent,
        format: .RGBA8,
        colorSpace: calibratedSRGBColorSpace
    ) else { return nil }

    let cleaned = cleanRoundedCardCorners(rendered)
    return (cleaned, insetOutline)
}

public func perspectiveCorrectedCardImage(_ image: CGImage, outline: CardOutline) -> CGImage? {
    rectifiedCardImage(image, outline: outline, insetFraction: 0.01)?.image
}

public func uprightCardImage(_ image: CGImage, barcodeMidYFromTop: CGFloat) -> CGImage {
    guard barcodeMidYFromTop < CGFloat(image.height) * 0.45 else { return image }
    return rotated180(image) ?? image
}

/// Artwork saved from a camera scan, the full unmasked rectified ID-1 card (for OCR / AI field
/// extraction), the decoded barcode payloads, and the detected outline in source image coordinates.
public struct CardScanCapture: Sendable {
    public var image: CGImage
    public var rectifiedCard: CGImage
    public var barcodes: [String]
    public var outline: CardOutline
    public var detectedTemplate: CardTemplate

    public init(
        image: CGImage,
        rectifiedCard: CGImage? = nil,
        barcodes: [String],
        outline: CardOutline = CardOutline(rect: .zero),
        detectedTemplate: CardTemplate = .barcode
    ) {
        self.image = image
        self.rectifiedCard = rectifiedCard ?? image
        self.barcodes = barcodes
        self.outline = outline
        self.detectedTemplate = detectedTemplate
    }
}

/// Barcode plus the rectified card face inside `guideRect`. Returns nil until the card outline
/// itself is found, so the saved graphic is not the surrounding camera view.
public func cardGraphic(
    in image: CGImage,
    alignedTo guideRect: CGRect,
    requireBarcode: Bool = true
) -> CardScanCapture? {
    let imageSize = CGSize(width: image.width, height: image.height)
    let barcodes = locateBarcodes(in: image).filter {
        guideRect.insetBy(dx: -guideRect.width * 0.14, dy: -guideRect.height * 0.14)
            .contains(CGPoint(x: $0.bounds.midX, y: $0.bounds.midY))
    }
    if requireBarcode && barcodes.isEmpty {
        return nil
    }
    guard let outline = selectCardOutline(
        detectCardOutlines(in: image),
        imageSize: imageSize,
        barcodeRects: barcodes.map(\.bounds),
        guideRect: guideRect,
        barcodeQuads: barcodes.map(\.corners),
        requireBarcode: requireBarcode
    ) else { return nil }
    guard let extracted = extractCardArtwork(
        image,
        outline: outline,
        barcodeRects: barcodes.map(\.bounds),
        barcodeQuads: barcodes.map(\.corners)
    ) else { return nil }
    return CardScanCapture(
        image: extracted.artwork,
        rectifiedCard: extracted.rectifiedCard,
        barcodes: barcodes.map(\.payload),
        outline: outline,
        detectedTemplate: barcodes.first?.template ?? .barcode
    )
}

/// Attempts to locate and perspective-rectify a physical card inside an imported, pasted, or
/// dropped photo. Returns `nil` when the image is already a full-bleed graphic (area ≥ 92% of the
/// image) or when no clear card rectangle is found, leaving digital assets untouched.
public func extractCardFromPhoto(_ image: CGImage) -> CardScanCapture? {
    let imageSize = CGSize(width: image.width, height: image.height)
    guard imageSize.width >= 120, imageSize.height >= 80 else { return nil }
    let fullRect = CGRect(origin: .zero, size: imageSize)
    let barcodes = locateBarcodes(in: image)
    let candidates = detectCardOutlines(in: image)
    let frameArea = imageSize.width * imageSize.height

    // Only treat as a photographed physical card if the detected quad sits clearly inside the photo
    let boundedCandidates = candidates.filter {
        let area = outlineArea($0)
        return area >= frameArea * 0.16 && area <= frameArea * 0.92
    }
    guard !boundedCandidates.isEmpty else { return nil }

    let selected = selectCardOutline(
        boundedCandidates,
        imageSize: imageSize,
        barcodeRects: barcodes.map(\.bounds),
        guideRect: fullRect,
        barcodeQuads: barcodes.map(\.corners),
        requireBarcode: !barcodes.isEmpty,
        minGuideAreaFraction: 0.16,
        maxSkewDegrees: 28.0
    ) ?? selectCardOutline(
        boundedCandidates,
        imageSize: imageSize,
        barcodeRects: [],
        guideRect: fullRect,
        requireBarcode: false,
        minGuideAreaFraction: 0.18,
        maxSkewDegrees: 28.0
    )
    guard let outline = selected else { return nil }
    let insideBarcodes = barcodes.filter { outlineContains(outline, point: CGPoint(x: $0.bounds.midX, y: $0.bounds.midY)) }
    guard let extracted = extractCardArtwork(
        image,
        outline: outline,
        barcodeRects: insideBarcodes.map(\.bounds),
        barcodeQuads: insideBarcodes.map(\.corners)
    ) else { return nil }

    return CardScanCapture(
        image: extracted.artwork,
        rectifiedCard: extracted.rectifiedCard,
        barcodes: insideBarcodes.map(\.payload),
        outline: outline,
        detectedTemplate: insideBarcodes.first?.template ?? .barcode
    )
}

/// Detects candidate card outlines in `image` using Vision document segmentation, Vision rectangle
/// detection, and a cached Core Image rectangle detector.
public func detectCardOutlines(in image: CGImage) -> [CardOutline] {
    let imageSize = CGSize(width: image.width, height: image.height)
    var outlines: [CardOutline] = []

    let document = VNDetectDocumentSegmentationRequest()
    let rectangles = VNDetectRectanglesRequest()
    rectangles.minimumAspectRatio = 0.45
    rectangles.maximumAspectRatio = 1
    rectangles.minimumSize = 0.18
    rectangles.maximumObservations = 6
    rectangles.minimumConfidence = 0.4
    rectangles.quadratureTolerance = 25
    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    if (try? handler.perform([document, rectangles])) != nil {
        let observations = (document.results ?? []) + (rectangles.results ?? [])
        for observation in observations where observation.confidence >= 0.2 {
            outlines.append(CardOutline(
                topLeft: imagePoint(fromVision: observation.topLeft, imageSize: imageSize),
                topRight: imagePoint(fromVision: observation.topRight, imageSize: imageSize),
                bottomRight: imagePoint(fromVision: observation.bottomRight, imageSize: imageSize),
                bottomLeft: imagePoint(fromVision: observation.bottomLeft, imageSize: imageSize)
            ).canonicalized())
        }
    }

    let source = CIImage(cgImage: image)
    let features = CachedRectangleDetector.shared.detect(in: source)
    for rectangle in features {
        outlines.append(CardOutline(
            topLeft: ciPointToTopLeft(rectangle.topLeft, imageHeight: imageSize.height),
            topRight: ciPointToTopLeft(rectangle.topRight, imageHeight: imageSize.height),
            bottomRight: ciPointToTopLeft(rectangle.bottomRight, imageHeight: imageSize.height),
            bottomLeft: ciPointToTopLeft(rectangle.bottomLeft, imageHeight: imageSize.height)
        ).canonicalized())
    }

    return outlines
}

let calibratedSRGBColorSpace: CGColorSpace =
    CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

let linearSRGBColorSpace: CGColorSpace =
    CGColorSpace(name: CGColorSpace.linearSRGB) ?? calibratedSRGBColorSpace

let sharedCardContext = CIContext(options: [
    .cacheIntermediates: false,
    .workingColorSpace: linearSRGBColorSpace,
    .outputColorSpace: calibratedSRGBColorSpace,
])

private final class CachedRectangleDetector: @unchecked Sendable {
    static let shared = CachedRectangleDetector()
    private let lock = NSLock()
    private lazy var detector: CIDetector? = CIDetector(
        ofType: CIDetectorTypeRectangle,
        context: sharedCardContext,
        options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
    )

    func detect(in image: CIImage) -> [CIRectangleFeature] {
        lock.lock()
        defer { lock.unlock() }
        guard let detector else { return [] }
        let features = detector.features(in: image, options: [
            CIDetectorAspectRatio: printCardWidthMillimetres / printCardHeightMillimetres,
            CIDetectorFocalLength: 0,
        ])
        return features.compactMap { $0 as? CIRectangleFeature }
    }
}

/// Replaces pixels inside the 4 physical ID-1 rounded-corner triangles only when they diverge
/// sharply from the adjacent card interior border (indicating background leakage).
private func cleanRoundedCardCorners(_ image: CGImage) -> CGImage {
    let width = image.width
    let height = image.height
    let cornerW = max(2, Int((Double(width) * 0.026).rounded()))
    let cornerH = max(2, Int((Double(height) * 0.042).rounded()))
    guard width > cornerW * 4, height > cornerH * 4 else { return image }

    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    guard let context = CGContext(
        data: &bytes,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: calibratedSRGBColorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return image }
    context.interpolationQuality = .none
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

    func patchMedian(xRange: Range<Int>, yRange: Range<Int>) -> (UInt8, UInt8, UInt8) {
        var rs: [UInt8] = []
        var gs: [UInt8] = []
        var bs: [UInt8] = []
        for y in yRange {
            for x in xRange {
                let off = (y * width + x) * 4
                rs.append(bytes[off])
                gs.append(bytes[off + 1])
                bs.append(bytes[off + 2])
            }
        }
        guard !rs.isEmpty else { return (255, 255, 255) }
        rs.sort()
        gs.sort()
        bs.sort()
        let mid = rs.count / 2
        return (rs[mid], gs[mid], bs[mid])
    }

    let corners: [(isRight: Bool, isBottom: Bool)] = [
        (false, false),
        (true, false),
        (true, true),
        (false, true),
    ]

    var modified = false
    for corner in corners {
        let refXStart = corner.isRight ? (width - cornerW * 2) : cornerW
        let refYStart = corner.isBottom ? (height - cornerH * 2) : cornerH
        let ref = patchMedian(
            xRange: refXStart..<(refXStart + cornerW),
            yRange: refYStart..<(refYStart + cornerH)
        )

        for dy in 0..<cornerH {
            for dx in 0..<cornerW {
                // Only inspect outside the quarter-ellipse matching an ID-1 rounded corner
                let nx = 1.0 - Double(dx) / Double(cornerW)
                let ny = 1.0 - Double(dy) / Double(cornerH)
                guard nx * nx + ny * ny > 1.0 else { continue }

                let x = corner.isRight ? (width - 1 - dx) : dx
                let y = corner.isBottom ? (height - 1 - dy) : dy
                let off = (y * width + x) * 4
                let dr = Int(bytes[off]) - Int(ref.0)
                let dg = Int(bytes[off + 1]) - Int(ref.1)
                let db = Int(bytes[off + 2]) - Int(ref.2)
                if dr * dr + dg * dg + db * db > 28 * 28 * 3 {
                    bytes[off] = ref.0
                    bytes[off + 1] = ref.1
                    bytes[off + 2] = ref.2
                    bytes[off + 3] = 255
                    modified = true
                }
            }
        }
    }

    guard modified else { return image }
    return context.makeImage() ?? image
}

private func edgeOrientationMod90(_ outline: CardOutline) -> Double {
    let topAngle = atan2(Double(outline.topRight.y - outline.topLeft.y), Double(outline.topRight.x - outline.topLeft.x))
    var degrees = topAngle * 180.0 / .pi
    degrees = degrees.truncatingRemainder(dividingBy: 90.0)
    if degrees < 0 { degrees += 90.0 }
    return degrees
}

private func angleDifferenceMod90(_ a: Double, _ b: Double) -> Double {
    let diff = abs(a - b)
    return min(diff, 90.0 - diff)
}

func outlineContains(_ outline: CardOutline, point: CGPoint) -> Bool {
    let polygon = [outline.topLeft, outline.topRight, outline.bottomRight, outline.bottomLeft]
    var inside = false
    var previous = polygon.count - 1
    for index in polygon.indices {
        let currentPoint = polygon[index]
        let previousPoint = polygon[previous]
        let crosses = (currentPoint.y > point.y) != (previousPoint.y > point.y)
        if crosses {
            let x = (previousPoint.x - currentPoint.x) * (point.y - currentPoint.y) / (previousPoint.y - currentPoint.y) + currentPoint.x
            if point.x < x {
                inside.toggle()
            }
        }
        previous = index
    }
    return inside
}

private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
    hypot(a.x - b.x, a.y - b.y)
}

private func ciPoint(_ point: CGPoint, imageHeight: CGFloat) -> CGPoint {
    CGPoint(x: point.x, y: imageHeight - point.y)
}

private func ciPointToTopLeft(_ point: CGPoint, imageHeight: CGFloat) -> CGPoint {
    CGPoint(x: point.x, y: imageHeight - point.y)
}

public func rotated180(_ image: CGImage) -> CGImage? {
    let width = image.width
    let height = image.height
    guard let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: calibratedSRGBColorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    context.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
    context.rotate(by: .pi)
    context.translateBy(x: -CGFloat(width) / 2, y: -CGFloat(height) / 2)
    context.interpolationQuality = .none
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()
}
