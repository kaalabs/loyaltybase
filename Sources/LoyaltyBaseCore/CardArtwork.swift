import CoreGraphics
import CoreImage
import Foundation
import Vision

/// Regions of a scanned card that the app will draw itself: the barcode, the number under it,
/// and the name or expiry printed beside it. `band` is a full-width strip. `patches` are leftover
/// details (or localized 2D/vertical barcodes) that sit in the artwork.
public struct CardDetailMask: Equatable, Sendable {
    public var band: CGRect?
    public var patches: [CGRect]

    public init(band: CGRect?, patches: [CGRect]) {
        self.band = band
        self.patches = patches
    }

    public var isEmpty: Bool {
        band == nil && patches.isEmpty
    }
}

public func cardDetailMask(
    imageSize: CGSize,
    barcodeRects: [CGRect],
    text: [(text: String, bounds: CGRect)]
) -> CardDetailMask {
    guard imageSize.width > 1, imageSize.height > 1 else {
        return CardDetailMask(band: nil, patches: [])
    }
    let imageBounds = CGRect(origin: .zero, size: imageSize)
    let reach = imageSize.height * 0.16
    let validBarcodes = barcodeRects
        .map { $0.intersection(imageBounds) }
        .filter { $0.width > 1 && $0.height > 1 }

    // Separate wide horizontal barcodes (which own a bottom strip) from localized 2D/vertical codes
    // that should be patched locally without wiping full-height side artwork.
    let wideBarcodes = validBarcodes.filter {
        $0.width >= imageSize.width * 0.36 && $0.width > $0.height * 1.15
    }
    let localBarcodes = validBarcodes.filter {
        !($0.width >= imageSize.width * 0.36 && $0.width > $0.height * 1.15)
    }

    var cluster: [CGRect] = wideBarcodes
    var patches: [CGRect] = localBarcodes.map {
        $0.insetBy(dx: -max(4, imageSize.width * 0.01), dy: -max(4, imageSize.height * 0.015))
            .intersection(imageBounds)
    }

    for item in text {
        let bounds = item.bounds.intersection(imageBounds)
        guard bounds.width > 1, bounds.height > 1 else { continue }
        let nearWideBarcode = cluster.contains { verticalGap($0, bounds) <= reach }
        let nearLocalBarcode = localBarcodes.contains {
            verticalGap($0, bounds) <= reach * 0.7 && horizontalGap($0, bounds) <= imageSize.width * 0.12
        }
        let personal = isPrintedCardNumber(item.text) || isPrintedExpiry(item.text)
        if nearWideBarcode || (personal && !cluster.isEmpty && bounds.midY > imageSize.height * 0.45) {
            cluster.append(bounds)
        } else if personal || nearLocalBarcode {
            patches.append(bounds.insetBy(dx: -4, dy: -3).intersection(imageBounds))
        }
    }

    guard let clusterTop = cluster.map(\.minY).min() else {
        let validPatches = patches.filter { $0.width > 1 && $0.height > 1 }
        return CardDetailMask(band: nil, patches: validPatches)
    }

    let padding = imageSize.height * 0.025
    let minimumArtwork = imageSize.height * 0.34
    let bandTop = min(max(clusterTop - padding, minimumArtwork), imageSize.height - 1)
    let detailBand = CGRect(x: 0, y: bandTop, width: imageSize.width, height: imageSize.height - bandTop)

    let uncovered = cluster.filter { !detailBand.contains($0.insetBy(dx: 1, dy: 1)) }
    patches.append(contentsOf: uncovered.map { $0.insetBy(dx: -4, dy: -3).intersection(imageBounds) })
    let visiblePatches = patches.filter { patch in
        guard patch.width > 1, patch.height > 1 else { return false }
        return !detailBand.contains(patch)
    }
    return CardDetailMask(band: detailBand, patches: visiblePatches)
}

/// Replaces masked barcode bands and personal-detail patches cleanly while preserving full ID-1
/// dimensions. Bands use a horizontally smoothed boundary median fill with a soft feathered seam;
/// localized patches use surrounding border-ring median fill with feathered edges.
public func applyCardDetailMask(_ image: CGImage, mask: CardDetailMask) -> CGImage {
    guard !mask.isEmpty else { return image }
    let width = image.width
    let height = image.height
    guard width >= 4, height >= 4, var pixels = rgbaBytes(of: image) else { return image }

    if let rawBand = mask.band {
        let band = rawBand.integral.intersection(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        let startY = Int(band.minY)
        let endY = Int(band.maxY)
        if startY >= 2 && endY > startY {
            fillDetailBand(&pixels, width: width, height: height, startY: startY, endY: endY)
        }
    }

    for rawPatch in mask.patches {
        let patch = rawPatch.integral.intersection(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        let minX = Int(patch.minX)
        let maxX = Int(patch.maxX)
        let minY = Int(patch.minY)
        let maxY = Int(patch.maxY)
        guard maxX > minX + 1, maxY > minY + 1 else { continue }
        fillDetailPatch(&pixels, width: width, height: height, minX: minX, maxX: maxX, minY: minY, maxY: maxY)
    }

    return cgImage(rgba: pixels, width: width, height: height) ?? image
}

/// Rectifies a scanned card to canonical full ID-1 aspect (`85.60 : 53.98`), orients it upright,
/// and returns both the clean sanitized artwork (for storage & `CardRenderer`) and the full
/// unmasked rectified card (for OCR / AI field extraction).
public func extractCardArtwork(
    _ image: CGImage,
    outline: CardOutline,
    barcodeRects: [CGRect],
    barcodeQuads: [CardOutline] = [],
    applyTextDetailMask: Bool = true
) -> (artwork: CGImage, rectifiedCard: CGImage)? {
    guard let rectified = rectifiedCardImage(image, outline: outline, insetFraction: 0.015, maxLongSide: 1400) else {
        return nil
    }
    let cardImage = rectified.image
    let cardSize = CGSize(width: cardImage.width, height: cardImage.height)
    let homography = CardHomography.mapping(quad: rectified.insetOutline, to: cardSize)

    let mappedBarcodes: [CGRect]
    if !barcodeQuads.isEmpty, let homography {
        mappedBarcodes = barcodeQuads.compactMap { quad in
            let pts = quad.corners.map { homography.apply(to: $0) }
            let projected = boundingBox(of: pts).intersection(CGRect(origin: .zero, size: cardSize))
            return projected.isNull ? nil : projected
        }
    } else {
        mappedBarcodes = barcodeRects.compactMap { rect in
            guard let homography else { return nil }
            let projected = homography.apply(to: rect).intersection(CGRect(origin: .zero, size: cardSize))
            return projected.isNull ? nil : projected
        }
    }
    let usableHints = mappedBarcodes.filter { saneBarcode($0, imageSize: cardSize) }
    var (oriented, hints) = barcodeAtBottom(cardImage, barcodeRects: usableHints)
    var detected = detectedBarcodes(in: oriented)
    let wideDetected = wideHorizontalBarcodes(detected, imageSize: CGSize(width: oriented.width, height: oriented.height))
    if !wideDetected.isEmpty,
       wideDetected.allSatisfy({ $0.midY < CGFloat(oriented.height) * 0.5 }),
       let turned = rotated180(oriented) {
        oriented = turned
        detected = detectedBarcodes(in: oriented)
        hints = flipRects180(hints, imageSize: CGSize(width: oriented.width, height: oriented.height))
    }

    let activeBarcodes = detected.isEmpty ? hints : detected
    let sanitized = sanitizeRectifiedCard(
        oriented,
        barcodeRects: activeBarcodes,
        applyTextDetailMask: applyTextDetailMask
    )
    return (artwork: sanitized, rectifiedCard: oriented)
}

/// Extracts sanitized full-ID-1 artwork and unmasked rectified card from a multi-frame burst result.
public func extractCardArtwork(
    fromBurst burst: CardBurstResult,
    applyTextDetailMask: Bool = true
) -> CardScanCapture? {
    let cardImage = burst.stackedRectifiedCard
    let cardSize = CGSize(width: cardImage.width, height: cardImage.height)
    let homography = CardHomography.mapping(quad: burst.insetOutline, to: cardSize)

    let mappedBarcodes: [CGRect] = burst.bestSample.barcodes.compactMap { hit in
        guard let homography else { return nil }
        let pts = hit.corners.corners.map { homography.apply(to: $0) }
        let projected = boundingBox(of: pts).intersection(CGRect(origin: .zero, size: cardSize))
        return projected.isNull ? nil : projected
    }
    let usableHints = mappedBarcodes.filter { saneBarcode($0, imageSize: cardSize) }
    var (oriented, hints) = barcodeAtBottom(cardImage, barcodeRects: usableHints)
    var detected = detectedBarcodes(in: oriented)
    let wideDetected = wideHorizontalBarcodes(detected, imageSize: CGSize(width: oriented.width, height: oriented.height))
    if !wideDetected.isEmpty,
       wideDetected.allSatisfy({ $0.midY < CGFloat(oriented.height) * 0.5 }),
       let turned = rotated180(oriented) {
        oriented = turned
        detected = detectedBarcodes(in: oriented)
        hints = flipRects180(hints, imageSize: CGSize(width: oriented.width, height: oriented.height))
    }

    let activeBarcodes = detected.isEmpty ? hints : detected
    let sanitized = sanitizeRectifiedCard(
        oriented,
        barcodeRects: activeBarcodes,
        applyTextDetailMask: applyTextDetailMask,
        isStacked: burst.stackedFrameCount >= 2
    )
    let mergedCodes = mergeDetectedCodes(
        preferred: burst.bestSample.barcodes.map(\.detectedCode),
        decoded: detectCardCodes(in: oriented)
    )
    return CardScanCapture(
        image: sanitized,
        rectifiedCard: oriented,
        barcodes: mergedCodes.map(\.payload),
        outline: burst.consensusOutline,
        detectedTemplate: mergedCodes.first?.template ?? .barcode
    )
}

/// Sanitizes an already-rectified upright ID-1 card image (used for single-frame scans, imported
/// photos, and multi-frame stacked bursts):
/// 1. Gentle single-frame denoising (skipped when already multi-frame stacked)
/// 2. Barcode-calibrated white balance & glossy black-floor veil removal
/// 3. Localized specular glare suppression
/// 4. Full-ID-1 barcode & personal-detail masking
/// 5. Lanczos downscale (never artificially upscaling soft frames)
/// 6. Luminance-only thresholded sharpening
public func sanitizeRectifiedCard(
    _ rectified: CGImage,
    barcodeRects: [CGRect],
    applyTextDetailMask: Bool = true,
    isStacked: Bool = false
) -> CGImage {
    let denoised = isStacked ? rectified : denoiseSingleFrame(rectified)
    let calibration = estimateCardCalibration(in: denoised, barcodeRects: barcodeRects)
    let calibrated = applyCardColorCalibration(denoised, profile: calibration)
    let deglared = suppressLocalizedGlare(calibrated, excluding: barcodeRects)

    let imageSize = CGSize(width: deglared.width, height: deglared.height)
    let textItems = applyTextDetailMask ? recognizeCardText(in: deglared) : []
    let mask = cardDetailMask(imageSize: imageSize, barcodeRects: barcodeRects, text: textItems)
    let masked = applyCardDetailMask(deglared, mask: mask)
    let scaled = downscaleArtworkIfNeeded(masked, maxLongSide: 1400)
    return sharpenStoredCardArtwork(scaled)
}

private func denoiseSingleFrame(_ image: CGImage) -> CGImage {
    guard image.width >= 320, image.height >= 200 else { return image }
    guard let filter = CIFilter(name: "CINoiseReduction") else { return image }
    let source = CIImage(cgImage: image)
    filter.setValue(source, forKey: kCIInputImageKey)
    filter.setValue(0.014, forKey: "inputNoiseLevel")
    filter.setValue(0.25, forKey: "inputSharpness")
    guard let output = filter.outputImage,
          let result = artworkContext.createCGImage(
              output,
              from: source.extent,
              format: .RGBA8,
              colorSpace: calibratedSRGBColorSpace
          ) else { return image }
    return result
}

/// Straight, full-ID-1 recognizable card artwork with perspective rectified and the barcode/personal
/// details cleanly removed so `CardRenderer` maps it 1:1 with zero horizontal logo cropping.
public func sanitizedCardArtwork(
    _ image: CGImage,
    outline: CardOutline,
    barcodeRects: [CGRect]
) -> CGImage? {
    extractCardArtwork(image, outline: outline, barcodeRects: barcodeRects)?.artwork
}

func rotatedCardImage(_ image: CGImage, angle: CGFloat) -> CGImage? {
    let imageHeight = CGFloat(image.height)
    let center = CGPoint(x: CGFloat(image.width) / 2, y: imageHeight / 2)
    let turned = CIImage(cgImage: image).transformed(by: rotationAround(center, angle: angle))
    guard let output = artworkContext.createCGImage(
        turned,
        from: turned.extent,
        format: .RGBA8,
        colorSpace: calibratedSRGBColorSpace
    ) else { return nil }
    return output
}

func rotatedCardPoint(_ point: CGPoint, imageSize: CGSize, angle: CGFloat) -> CGPoint {
    let imageHeight = imageSize.height
    let center = CGPoint(x: imageSize.width / 2, y: imageHeight / 2)
    let transform = rotationAround(center, angle: angle)
    let extent = boundingBox(of: rectCorners(CGRect(origin: .zero, size: imageSize)).map {
        ciImagePoint($0, imageHeight: imageHeight).applying(transform)
    })
    let rotated = ciImagePoint(point, imageHeight: imageHeight).applying(transform)
    return CGPoint(x: rotated.x - extent.minX, y: extent.maxY - rotated.y)
}

/// Removes the barcode and the personal details printed on a scanned card. The app draws those
/// again as overlays, so the stored picture keeps the artwork.
public func distillCardArtwork(_ image: CGImage) -> CGImage {
    let imageSize = CGSize(width: image.width, height: image.height)
    let barcodes = locateBarcodes(in: image).map(\.bounds)
    let mask = cardDetailMask(imageSize: imageSize, barcodeRects: barcodes, text: recognizeCardText(in: image))
    return applyCardDetailMask(image, mask: mask)
}

/// Masks OCR text regions matching an extracted `memberName` (e.g. printed on the front of a
/// two-sided card) using surrounding border-ring median fill so the name is not duplicated when
/// `CardRenderer` draws its own member-name overlay.
public func maskMemberName(_ memberName: String, in image: CGImage) -> CGImage {
    let nameTokens = normalizedNameTokens(memberName)
    guard !nameTokens.isEmpty else { return image }
    let imageSize = CGSize(width: image.width, height: image.height)
    let imageBounds = CGRect(origin: .zero, size: imageSize)
    let observations = recognizeCardText(in: image, accurate: true)
    let padX = max(5, imageSize.width * 0.01)
    let padY = max(4, imageSize.height * 0.012)

    let patches: [CGRect] = observations.compactMap { item in
        guard textMatchesMemberName(item.text, nameTokens: nameTokens) else { return nil }
        let expanded = item.bounds.insetBy(dx: -padX, dy: -padY).intersection(imageBounds)
        guard expanded.width > 1, expanded.height > 1 else { return nil }
        return expanded
    }
    guard !patches.isEmpty else { return image }
    return applyCardDetailMask(image, mask: CardDetailMask(band: nil, patches: patches))
}

func textMatchesMemberName(_ text: String, nameTokens: [String]) -> Bool {
    let textTokens = normalizedNameTokens(text)
    guard !textTokens.isEmpty, !nameTokens.isEmpty else { return false }
    if textTokens == nameTokens {
        return true
    }
    let nameSet = Set(nameTokens)
    let matched = textTokens.filter { token in
        nameSet.contains(token) || (token.count >= 4 && nameTokens.contains { $0.hasPrefix(token) || token.hasPrefix($0) })
    }
    if nameTokens.count == 1 {
        return nameTokens[0].count >= 4 && matched.count == 1 && textTokens.count == 1
    }
    // Match multi-word names (or a line holding first/last name tokens) without false-matching unrelated copy.
    let matchedFraction = Double(matched.count) / Double(textTokens.count)
    return (matched.count >= 2 && matchedFraction >= 0.5)
        || (matched.count == 1 && textTokens.count == 1 && matched[0].count >= 4)
}

private func normalizedNameTokens(_ raw: String) -> [String] {
    raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        .components(separatedBy: CharacterSet.alphanumerics.inverted)
        .filter { $0.count >= 2 }
}

func isPrintedCardNumber(_ text: String) -> Bool {
    let stripped = text.filter { !$0.isWhitespace && $0 != "-" }
    guard !stripped.isEmpty else { return false }
    let digits = stripped.filter(\.isNumber).count
    return digits >= 6 && digits * 10 >= stripped.count * 6
}

func isPrintedExpiry(_ text: String) -> Bool {
    let pattern = #"(?i)\b(0?[1-9]|1[0-2])\s*[/\-.]\s*(\d{2}|\d{4})\b"#
    if text.range(of: pattern, options: .regularExpression) != nil { return true }
    let lower = text.lowercased()
    return lower.contains("valid") && (lower.contains("thru") || lower.contains("through") || lower.contains("until"))
}

private func recognizeCardText(in image: CGImage, accurate: Bool = false) -> [(text: String, bounds: CGRect)] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = accurate ? .accurate : .fast
    request.usesLanguageCorrection = false
    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    guard (try? handler.perform([request])) != nil, let observations = request.results else { return [] }
    let imageSize = CGSize(width: image.width, height: image.height)
    return observations.compactMap { observation in
        guard let text = observation.topCandidates(1).first?.string else { return nil }
        return (text, imageRect(fromVisionBoundingBox: observation.boundingBox, imageSize: imageSize))
    }
}

private func verticalGap(_ a: CGRect, _ b: CGRect) -> CGFloat {
    if a.maxY < b.minY { return b.minY - a.maxY }
    if b.maxY < a.minY { return a.minY - b.maxY }
    return 0
}

private func horizontalGap(_ a: CGRect, _ b: CGRect) -> CGFloat {
    if a.maxX < b.minX { return b.minX - a.maxX }
    if b.maxX < a.minX { return a.minX - b.maxX }
    return 0
}

private let artworkContext = CIContext(options: [
    .cacheIntermediates: false,
    .workingColorSpace: linearSRGBColorSpace,
    .outputColorSpace: calibratedSRGBColorSpace,
])

private func detectedBarcodes(in image: CGImage) -> [CGRect] {
    let size = CGSize(width: image.width, height: image.height)
    return locateBarcodes(in: image).map(\.bounds).filter { saneBarcode($0, imageSize: size) }
}

private func saneBarcode(_ rect: CGRect, imageSize: CGSize) -> Bool {
    rect.width > 12
        && rect.height > 8
        && rect.height < imageSize.height * 0.72
        && rect.width <= imageSize.width + 1
        && rect.midY > 0
        && rect.midY < imageSize.height
        && rect.midX > 0
        && rect.midX < imageSize.width
}

private func wideHorizontalBarcodes(_ rects: [CGRect], imageSize: CGSize) -> [CGRect] {
    rects.filter { $0.width >= imageSize.width * 0.36 && $0.width > $0.height * 1.15 }
}

private func barcodeAtBottom(_ image: CGImage, barcodeRects: [CGRect]) -> (CGImage, [CGRect]) {
    let imageSize = CGSize(width: image.width, height: image.height)
    let wide = wideHorizontalBarcodes(barcodeRects, imageSize: imageSize)
    let midY = wide.map(\.midY).reduce(0, +) / CGFloat(max(wide.count, 1))
    guard !wide.isEmpty, midY < CGFloat(image.height) * 0.5, let turned = rotated180(image) else {
        return (image, barcodeRects)
    }
    let flipped = flipRects180(barcodeRects, imageSize: imageSize)
    return (turned, flipped)
}

private func flipRects180(_ rects: [CGRect], imageSize: CGSize) -> [CGRect] {
    rects.map { rect in
        CGRect(
            x: imageSize.width - rect.maxX,
            y: imageSize.height - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }
}

/// Fills the lower barcode band using a horizontally smoothed median color profile sampled just
/// above `startY`, with a feathered vertical transition so solid and gradient backgrounds look seamless.
private func fillDetailBand(_ pixels: inout [UInt8], width: Int, height: Int, startY: Int, endY: Int) {
    let sampleTop = max(0, startY - 12)
    let sampleHeight = startY - sampleTop
    guard sampleHeight > 0 else { return }

    // Per-column vertical median across the clean strip directly above the band
    var colR = [Double](repeating: 0, count: width)
    var colG = [Double](repeating: 0, count: width)
    var colB = [Double](repeating: 0, count: width)
    var rBuf = [UInt8](repeating: 0, count: sampleHeight)
    var gBuf = [UInt8](repeating: 0, count: sampleHeight)
    var bBuf = [UInt8](repeating: 0, count: sampleHeight)

    for x in 0..<width {
        for dy in 0..<sampleHeight {
            let off = ((sampleTop + dy) * width + x) * 4
            rBuf[dy] = pixels[off]
            gBuf[dy] = pixels[off + 1]
            bBuf[dy] = pixels[off + 2]
        }
        rBuf.sort()
        gBuf.sort()
        bBuf.sort()
        let mid = sampleHeight / 2
        colR[x] = Double(rBuf[mid])
        colG[x] = Double(gBuf[mid])
        colB[x] = Double(bBuf[mid])
    }

    // Smooth horizontally with a wide box filter to suppress logo edges/noise along the cut line
    let smoothRadius = max(4, min(32, width / 20))
    var smoothR = [UInt8](repeating: 0, count: width)
    var smoothG = [UInt8](repeating: 0, count: width)
    var smoothB = [UInt8](repeating: 0, count: width)
    for x in 0..<width {
        let lo = max(0, x - smoothRadius)
        let hi = min(width - 1, x + smoothRadius)
        let count = Double(hi - lo + 1)
        var sr = 0.0, sg = 0.0, sb = 0.0
        for sx in lo...hi {
            sr += colR[sx]
            sg += colG[sx]
            sb += colB[sx]
        }
        smoothR[x] = UInt8(clamping: Int((sr / count).rounded()))
        smoothG[x] = UInt8(clamping: Int((sg / count).rounded()))
        smoothB[x] = UInt8(clamping: Int((sb / count).rounded()))
    }

    let feather = min(10, max(1, (endY - startY) / 4))
    for y in startY..<endY {
        let dy = y - startY
        let alpha = dy < feather ? Double(dy + 1) / Double(feather + 1) : 1.0
        let inv = 1.0 - alpha
        for x in 0..<width {
            let off = (y * width + x) * 4
            if alpha >= 1.0 {
                pixels[off] = smoothR[x]
                pixels[off + 1] = smoothG[x]
                pixels[off + 2] = smoothB[x]
                pixels[off + 3] = 255
            } else {
                pixels[off] = UInt8(clamping: Int((Double(pixels[off]) * inv + Double(smoothR[x]) * alpha).rounded()))
                pixels[off + 1] = UInt8(clamping: Int((Double(pixels[off + 1]) * inv + Double(smoothG[x]) * alpha).rounded()))
                pixels[off + 2] = UInt8(clamping: Int((Double(pixels[off + 2]) * inv + Double(smoothB[x]) * alpha).rounded()))
                pixels[off + 3] = 255
            }
        }
    }
}

/// Fills a localized detail/QR patch with the median RGB of its surrounding 4 px border ring and
/// a 3 px feathered boundary blend.
private func fillDetailPatch(
    _ pixels: inout [UInt8],
    width: Int,
    height: Int,
    minX: Int,
    maxX: Int,
    minY: Int,
    maxY: Int
) {
    let ring = 4
    var rs: [UInt8] = []
    var gs: [UInt8] = []
    var bs: [UInt8] = []

    let outerMinX = max(0, minX - ring)
    let outerMaxX = min(width, maxX + ring)
    let outerMinY = max(0, minY - ring)
    let outerMaxY = min(height, maxY + ring)

    for y in outerMinY..<outerMaxY {
        for x in outerMinX..<outerMaxX {
            if x >= minX && x < maxX && y >= minY && y < maxY { continue }
            let off = (y * width + x) * 4
            rs.append(pixels[off])
            gs.append(pixels[off + 1])
            bs.append(pixels[off + 2])
        }
    }
    guard !rs.isEmpty else { return }
    rs.sort()
    gs.sort()
    bs.sort()
    let mid = rs.count / 2
    let fillR = Double(rs[mid])
    let fillG = Double(gs[mid])
    let fillB = Double(bs[mid])

    let feather = 3
    for y in minY..<maxY {
        for x in minX..<maxX {
            let edgeDist = min(min(x - minX, maxX - 1 - x), min(y - minY, maxY - 1 - y))
            let alpha = edgeDist < feather ? Double(edgeDist + 1) / Double(feather + 1) : 1.0
            let inv = 1.0 - alpha
            let off = (y * width + x) * 4
            pixels[off] = UInt8(clamping: Int((Double(pixels[off]) * inv + fillR * alpha).rounded()))
            pixels[off + 1] = UInt8(clamping: Int((Double(pixels[off + 1]) * inv + fillG * alpha).rounded()))
            pixels[off + 2] = UInt8(clamping: Int((Double(pixels[off + 2]) * inv + fillB * alpha).rounded()))
            pixels[off + 3] = 255
        }
    }
}

/// Luminance-only thresholded unsharp mask (`Y` channel in BT.709, preserving `Cb/Cr` chroma).
/// Avoids RGB color fringing on high-contrast brand logos while leaving flat ±2 camera noise untouched.
func sharpenStoredCardArtwork(_ image: CGImage) -> CGImage {
    luminanceUnsharpMask(image, radius: 1.0, percent: 75, threshold: 2.0)
}

private func luminanceUnsharpMask(_ image: CGImage, radius: Double, percent: Int, threshold: Double) -> CGImage {
    guard percent > 0, radius > 0, image.width >= 3, image.height >= 3 else { return image }
    guard var pixels = rgbaBytes(of: image) else { return image }
    let width = image.width
    let height = image.height
    let count = width * height

    // Extract BT.709 luma (single channel — 3× less blur work than RGB and zero chroma halos)
    var luma = [Double](repeating: 0, count: count)
    for i in 0..<count {
        let off = i * 4
        luma[i] = 0.2126 * Double(pixels[off]) + 0.7152 * Double(pixels[off + 1]) + 0.0722 * Double(pixels[off + 2])
    }

    let kernel = gaussianKernel(sigma: radius)
    let tapRadius = kernel.count / 2
    var horizontal = [Double](repeating: 0, count: count)
    var blurred = [Double](repeating: 0, count: count)

    for y in 0..<height {
        let rowStart = y * width
        for x in 0..<width {
            var acc = 0.0
            for tap in 0..<kernel.count {
                let sx = min(max(x + tap - tapRadius, 0), width - 1)
                acc += luma[rowStart + sx] * kernel[tap]
            }
            horizontal[rowStart + x] = acc
        }
    }

    for y in 0..<height {
        for x in 0..<width {
            var acc = 0.0
            for tap in 0..<kernel.count {
                let sy = min(max(y + tap - tapRadius, 0), height - 1)
                acc += horizontal[sy * width + x] * kernel[tap]
            }
            blurred[y * width + x] = acc
        }
    }

    let gain = Double(percent) / 100.0
    for i in 0..<count {
        let delta = luma[i] - blurred[i]
        guard abs(delta) > threshold else { continue }
        let shift = delta * gain
        let off = i * 4
        pixels[off] = UInt8(clamping: Int((Double(pixels[off]) + shift).rounded()))
        pixels[off + 1] = UInt8(clamping: Int((Double(pixels[off + 1]) + shift).rounded()))
        pixels[off + 2] = UInt8(clamping: Int((Double(pixels[off + 2]) + shift).rounded()))
    }

    return cgImage(rgba: pixels, width: width, height: height) ?? image
}

private func gaussianKernel(sigma: Double) -> [Double] {
    let taps = max(1, Int((sigma * 3).rounded(.up)))
    var weights: [Double] = []
    var sum = 0.0
    for offset in -taps...taps {
        let weight = exp(-0.5 * Double(offset * offset) / (sigma * sigma))
        weights.append(weight)
        sum += weight
    }
    return weights.map { $0 / sum }
}

func rgbaBytes(of image: CGImage) -> [UInt8]? {
    let width = image.width
    let height = image.height
    guard width > 0, height > 0 else { return nil }
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    guard let context = CGContext(
        data: &bytes,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: calibratedSRGBColorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    context.interpolationQuality = .none
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return bytes
}

func cgImage(rgba bytes: [UInt8], width: Int, height: Int) -> CGImage? {
    guard bytes.count == width * height * 4 else { return nil }
    let data = Data(bytes)
    return data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return nil }
        guard let context = CGContext(
            data: UnsafeMutableRawPointer(mutating: base),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: calibratedSRGBColorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        return context.makeImage()
    }
}

/// Downscales oversized high-resolution captures using `CILanczosScaleTransform` while never
/// artificially upscaling low-resolution webcam frames past their native detail.
private func downscaleArtworkIfNeeded(_ image: CGImage, maxLongSide: CGFloat) -> CGImage {
    let width = CGFloat(image.width)
    let height = CGFloat(image.height)
    let longSide = max(width, height)
    guard longSide > maxLongSide + 1 else { return image }
    let scale = maxLongSide / longSide
    let source = CIImage(cgImage: image)
    guard let filter = CIFilter(name: "CILanczosScaleTransform") else { return image }
    filter.setValue(source, forKey: kCIInputImageKey)
    filter.setValue(scale, forKey: kCIInputScaleKey)
    filter.setValue(1.0, forKey: kCIInputAspectRatioKey)
    guard let output = filter.outputImage,
          let result = artworkContext.createCGImage(
              output,
              from: output.extent.integral,
              format: .RGBA8,
              colorSpace: calibratedSRGBColorSpace
          ) else { return image }
    return result
}

private func rotationAround(_ center: CGPoint, angle: CGFloat) -> CGAffineTransform {
    CGAffineTransform(translationX: center.x, y: center.y)
        .rotated(by: angle)
        .translatedBy(x: -center.x, y: -center.y)
}

private func ciImagePoint(_ point: CGPoint, imageHeight: CGFloat) -> CGPoint {
    CGPoint(x: point.x, y: imageHeight - point.y)
}

private func rectCorners(_ rect: CGRect) -> [CGPoint] {
    [
        CGPoint(x: rect.minX, y: rect.minY),
        CGPoint(x: rect.maxX, y: rect.minY),
        CGPoint(x: rect.maxX, y: rect.maxY),
        CGPoint(x: rect.minX, y: rect.maxY),
    ]
}

private func boundingBox(of points: [CGPoint]) -> CGRect {
    guard let first = points.first else { return .null }
    var box = CGRect(origin: first, size: .zero)
    for point in points.dropFirst() {
        box = box.union(CGRect(origin: point, size: .zero))
    }
    return box
}
