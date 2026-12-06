import CoreGraphics
import Foundation

public enum CardCalibrationSource: Equatable, Sendable {
    case barcodeReference
    case neutralHighlight
    case identity
}

/// Chromatic adaptation gains and glossy-veil black floor estimated for a rectified card image.
public struct CardCalibrationProfile: Equatable, Sendable {
    public var gainR: Double
    public var gainG: Double
    public var gainB: Double
    public var blackFloor: Double
    public var source: CardCalibrationSource

    public static let identity = CardCalibrationProfile(
        gainR: 1,
        gainG: 1,
        gainB: 1,
        blackFloor: 0,
        source: .identity
    )

    public init(
        gainR: Double,
        gainG: Double,
        gainB: Double,
        blackFloor: Double,
        source: CardCalibrationSource
    ) {
        self.gainR = gainR
        self.gainG = gainG
        self.gainB = gainB
        self.blackFloor = blackFloor
        self.source = source
    }
}

/// Estimates room white balance and glossy-plastic veil removal from a rectified card.
///
/// When a high-contrast, near-neutral barcode strip is present, its bright quiet-zone pixels serve
/// as an exact in-scene white reference and its dark bars measure the ambient reflection veil.
/// Falls back to a conservative neutral-highlight white-patch estimate for barcode-less front sides.
public func estimateCardCalibration(
    in rectifiedCard: CGImage,
    barcodeRects: [CGRect]
) -> CardCalibrationProfile {
    let width = rectifiedCard.width
    let height = rectifiedCard.height
    guard width >= 16, height >= 16, let bytes = rgbaBytes(of: rectifiedCard) else {
        return .identity
    }

    // 1. Try barcode quiet-zone white + black bar reference
    let imageBounds = CGRect(x: 0, y: 0, width: width, height: height)
    let padX = -CGFloat(width) * 0.03
    let padY = -CGFloat(height) * 0.015
    let expandedBarcodes: [CGRect] = barcodeRects.map { rect in
        rect.insetBy(dx: padX, dy: padY).intersection(imageBounds)
    }
    let validBarcodes = expandedBarcodes.filter { $0.width >= 12 && $0.height >= 8 }
    if let primaryBarcode = validBarcodes.max(by: { ($0.width * $0.height) < ($1.width * $1.height) }) {
        let minX = max(0, Int(primaryBarcode.minX))
        let maxX = min(width, Int(primaryBarcode.maxX))
        let minY = max(0, Int(primaryBarcode.minY))
        let maxY = min(height, Int(primaryBarcode.maxY))

        let step = max(1, Int(sqrt(Double((maxX - minX) * (maxY - minY)) / 4000.0)))
        var rs: [Double] = []
        var gs: [Double] = []
        var bs: [Double] = []
        var lumas: [Double] = []

        var y = minY
        while y < maxY {
            var x = minX
            while x < maxX {
                let off = (y * width + x) * 4
                let r = Double(bytes[off]) / 255.0
                let g = Double(bytes[off + 1]) / 255.0
                let b = Double(bytes[off + 2]) / 255.0
                rs.append(r)
                gs.append(g)
                bs.append(b)
                lumas.append(0.2126 * r + 0.7152 * g + 0.0722 * b)
                x += step
            }
            y += step
        }

        if lumas.count >= 40 {
            rs.sort()
            gs.sort()
            bs.sort()
            lumas.sort()
            let hiIdx = min(rs.count - 1, Int(Double(rs.count) * 0.92))
            let loIdx = max(0, Int(Double(lumas.count) * 0.08))

            let whiteR = rs[hiIdx]
            let whiteG = gs[hiIdx]
            let whiteB = bs[hiIdx]
            let whiteLuma = 0.2126 * whiteR + 0.7152 * whiteG + 0.0722 * whiteB
            let blackLuma = lumas[loIdx]
            let maxW = max(whiteR, max(whiteG, whiteB))
            let minW = min(whiteR, min(whiteG, whiteB))
            let whiteSat = maxW > 1e-4 ? (maxW - minW) / maxW : 1.0

            // Only calibrate from the barcode if it has crisp dark-on-light contrast and a near-neutral
            // white background (skipping colored-background barcodes so we never invert brand hues).
            if (whiteLuma - blackLuma) >= 0.35 && whiteLuma >= 0.50 && whiteSat < 0.22 {
                let floor = clamp(min(blackLuma, 0.14) * 0.72, 0.0, 0.11)
                let scale = 1.0 / max(1.0 - floor, 0.5)
                let adjR = max(0.45, (whiteR - floor) * scale)
                let adjG = max(0.45, (whiteG - floor) * scale)
                let adjB = max(0.45, (whiteB - floor) * scale)
                let targetWhite = 0.96
                let gainR = clamp(targetWhite / adjR, 0.80, 1.30)
                let gainG = clamp(targetWhite / adjG, 0.80, 1.30)
                let gainB = clamp(targetWhite / adjB, 0.80, 1.30)
                return CardCalibrationProfile(
                    gainR: gainR,
                    gainG: gainG,
                    gainB: gainB,
                    blackFloor: floor,
                    source: .barcodeReference
                )
            }
        }
    }

    // 2. Conservative neutral-highlight fallback for barcode-less front artwork
    let step = max(1, Int(sqrt(Double(width * height) / 6000.0)))
    var totalSamples = 0
    var neutralR: [Double] = []
    var neutralG: [Double] = []
    var neutralB: [Double] = []

    var y = 0
    while y < height {
        var x = 0
        while x < width {
            totalSamples += 1
            let off = (y * width + x) * 4
            let r = Double(bytes[off]) / 255.0
            let g = Double(bytes[off + 1]) / 255.0
            let b = Double(bytes[off + 2]) / 255.0
            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let sat = maxC > 1e-4 ? (maxC - minC) / maxC : 0
            if luma > 0.62 && luma < 0.98 && sat < 0.15 {
                neutralR.append(r)
                neutralG.append(g)
                neutralB.append(b)
            }
            x += step
        }
        y += step
    }

    if totalSamples > 0, Double(neutralR.count) / Double(totalSamples) >= 0.03, neutralR.count >= 30 {
        neutralR.sort()
        neutralG.sort()
        neutralB.sort()
        let hiIdx = min(neutralR.count - 1, Int(Double(neutralR.count) * 0.94))
        let wR = neutralR[hiIdx]
        let wG = neutralG[hiIdx]
        let wB = neutralB[hiIdx]
        let avg = (wR + wG + wB) / 3.0
        guard avg > 0.55 else { return .identity }
        // Only normalize chromatic cast while keeping overall brightness gentle
        let target = min(0.96, max(avg, 0.90))
        return CardCalibrationProfile(
            gainR: clamp(target / max(wR, 0.45), 0.88, 1.15),
            gainG: clamp(target / max(wG, 0.45), 0.88, 1.15),
            gainB: clamp(target / max(wB, 0.45), 0.88, 1.15),
            blackFloor: 0,
            source: .neutralHighlight
        )
    }

    return .identity
}

/// Applies chromatic adaptation, glossy black-floor veil subtraction, and a smooth highlight shoulder
/// so near-white brand details remain crisp without harsh clipping.
public func applyCardColorCalibration(_ image: CGImage, profile: CardCalibrationProfile) -> CGImage {
    guard profile != .identity else { return image }
    let width = image.width
    let height = image.height
    guard width > 0, height > 0, var pixels = rgbaBytes(of: image) else { return image }

    let floor = clamp(profile.blackFloor, 0.0, 0.14)
    let floorScale = 1.0 / max(1.0 - floor, 0.5)
    let count = width * height

    func mapChannel(_ raw: UInt8, gain: Double) -> UInt8 {
        let normalized = max(0.0, (Double(raw) / 255.0 - floor) * floorScale)
        let scaled = normalized * gain
        let toneMapped: Double
        if scaled > 0.92 {
            toneMapped = 0.92 + 0.08 * tanh((scaled - 0.92) / 0.12)
        } else {
            toneMapped = scaled
        }
        return UInt8(clamping: Int((toneMapped * 255.0).rounded()))
    }

    for i in 0..<count {
        let off = i * 4
        pixels[off] = mapChannel(pixels[off], gain: profile.gainR)
        pixels[off + 1] = mapChannel(pixels[off + 1], gain: profile.gainG)
        pixels[off + 2] = mapChannel(pixels[off + 2], gain: profile.gainB)
    }

    return cgImage(rgba: pixels, width: width, height: height) ?? image
}

/// Softly suppresses localized clipped specular glare blobs (`luma > 0.93 && sat < 0.09`) whose
/// surrounding neighborhood is significantly darker (distinguishing real specular reflections on
/// colored/midtone artwork from intentional white card backgrounds).
public func suppressLocalizedGlare(_ image: CGImage, excluding excludedRects: [CGRect] = []) -> CGImage {
    let width = image.width
    let height = image.height
    guard width >= 24, height >= 24, var pixels = rgbaBytes(of: image) else { return image }

    let count = width * height
    var isGlare = [Bool](repeating: false, count: count)
    var lumaBuf = [Double](repeating: 0, count: count)
    var glareCount = 0

    for y in 0..<height {
        for x in 0..<width {
            let idx = y * width + x
            let off = idx * 4
            let r = Double(pixels[off]) / 255.0
            let g = Double(pixels[off + 1]) / 255.0
            let b = Double(pixels[off + 2]) / 255.0
            let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            lumaBuf[idx] = luma

            let pt = CGPoint(x: x, y: y)
            if excludedRects.contains(where: { $0.contains(pt) }) { continue }

            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let sat = maxC > 1e-4 ? (maxC - minC) / maxC : 0
            if luma > 0.93 && sat < 0.09 {
                isGlare[idx] = true
                glareCount += 1
            }
        }
    }

    // If almost none or >45% of the card is white (likely a white card background), skip suppression.
    let fraction = Double(glareCount) / Double(count)
    guard fraction > 0.001, fraction < 0.45 else { return image }

    // For each glare pixel, sample a coarse surrounding ring; if the ring is significantly darker,
    // blend gently toward the ring's color to soften the specular hotspot without dulling white cards.
    let radius = max(8, min(20, width / 40))
    let original = pixels
    var modified = false

    for y in 0..<height {
        for x in 0..<width {
            let idx = y * width + x
            guard isGlare[idx] else { continue }

            var sr = 0.0, sg = 0.0, sb = 0.0, sLuma = 0.0
            var ringCount = 0
            let offsets: [(Int, Int)] = [
                (-radius, 0), (radius, 0), (0, -radius), (0, radius),
                (-radius, -radius), (radius, -radius), (-radius, radius), (radius, radius),
            ]
            for (dx, dy) in offsets {
                let sx = x + dx
                let sy = y + dy
                guard sx >= 0, sx < width, sy >= 0, sy < height else { continue }
                let sIdx = sy * width + sx
                guard !isGlare[sIdx] else { continue }
                let sOff = sIdx * 4
                sr += Double(original[sOff])
                sg += Double(original[sOff + 1])
                sb += Double(original[sOff + 2])
                sLuma += lumaBuf[sIdx]
                ringCount += 1
            }

            guard ringCount >= 4 else { continue }
            let ringLuma = sLuma / Double(ringCount)
            let excess = lumaBuf[idx] - ringLuma
            guard excess > 0.22 else { continue }

            let strength = clamp((excess - 0.22) * 1.1, 0.0, 0.45)
            let inv = 1.0 - strength
            let off = idx * 4
            pixels[off] = UInt8(clamping: Int((Double(original[off]) * inv + (sr / Double(ringCount)) * strength).rounded()))
            pixels[off + 1] = UInt8(clamping: Int((Double(original[off + 1]) * inv + (sg / Double(ringCount)) * strength).rounded()))
            pixels[off + 2] = UInt8(clamping: Int((Double(original[off + 2]) * inv + (sb / Double(ringCount)) * strength).rounded()))
            modified = true
        }
    }

    guard modified else { return image }
    return cgImage(rgba: pixels, width: width, height: height) ?? image
}

private func clamp(_ value: Double, _ lo: Double, _ hi: Double) -> Double {
    min(max(value, lo), hi)
}
