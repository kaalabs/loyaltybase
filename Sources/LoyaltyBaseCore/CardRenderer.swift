import CoreGraphics
import CoreImage
import CoreText
import Foundation

public struct CardFace {
    public var image: CGImage
    public var memberName: String
    public var expiryDisplay: String?
    public var displayNumber: String
    public var template: CardTemplate

    public init(
        image: CGImage,
        memberName: String,
        expiryDisplay: String?,
        displayNumber: String,
        template: CardTemplate = .barcode
    ) {
        self.image = image
        self.memberName = memberName
        self.expiryDisplay = expiryDisplay
        self.displayNumber = displayNumber
        self.template = template
    }
}

private let deviceGrayColorSpace = CGColorSpaceCreateDeviceGray()
private let deviceGrayWhite = CGColor(colorSpace: deviceGrayColorSpace, components: [1, 1])!
private let deviceGrayBlack = CGColor(colorSpace: deviceGrayColorSpace, components: [0, 1])!

public func renderCard(
    _ face: CardFace,
    pixelsPerMillimetre: Double,
    template: PrintTemplate = .default
) -> CGImage {
    let safePPM = pixelsPerMillimetre.isFinite && pixelsPerMillimetre > 0 ? pixelsPerMillimetre : 1
    let width = max(1, Int((template.cardWidthMillimetres * safePPM).rounded()))
    let height = max(1, Int((template.cardHeightMillimetres * safePPM).rounded()))
    let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    // Screen previews have no physical ink/toner spread, so disable BWR on bitmap renders.
    drawCard(
        face,
        in: CGRect(x: 0, y: 0, width: width, height: height),
        template: template,
        barWidthReductionMillimetres: 0,
        context: context
    )
    return context.makeImage()!
}

public func drawCard(
    _ face: CardFace,
    in rect: CGRect,
    template: PrintTemplate = .default,
    rotation: CardRotation = .degrees0,
    barWidthReductionMillimetres: Double = defaultBarWidthReductionMillimetres,
    context: CGContext
) {
    guard rect.width > 0, rect.height > 0,
          template.cardWidthMillimetres > 0, template.cardHeightMillimetres > 0 else { return }
    context.saveGState()
    defer { context.restoreGState() }

    if rotation == .degrees180 {
        context.concatenate(CGAffineTransform(
            a: -1, b: 0, c: 0, d: -1,
            tx: 2 * rect.midX,
            ty: 2 * rect.midY
        ))
    }

    let cardWidthMM = template.cardWidthMillimetres
    let cardHeightMM = template.cardHeightMillimetres
    let faceMetrics = template.faceMetrics
    let scaleX = rect.width / cardWidthMM
    let scaleY = rect.height / cardHeightMM
    func dx(_ mm: Double) -> CGFloat { CGFloat(mm) * scaleX }
    func dy(_ mm: Double) -> CGFloat { CGFloat(mm) * scaleY }

    switch face.template {
    case .barcode:
        drawBarcodeCardFace(
            face,
            in: rect,
            template: template,
            cardWidthMM: cardWidthMM,
            faceMetrics: faceMetrics,
            scaleX: scaleX,
            scaleY: scaleY,
            barWidthReductionMillimetres: barWidthReductionMillimetres,
            context: context
        )
    case .qrCode:
        drawQRCodeCardFace(
            face,
            in: rect,
            template: template,
            cardWidthMM: cardWidthMM,
            faceMetrics: faceMetrics,
            scaleX: scaleX,
            scaleY: scaleY,
            context: context
        )
    }
}

private func drawArtworkAspectFill(_ image: CGImage, in rect: CGRect, context: CGContext) {
    guard rect.width > 0, rect.height > 0, image.width > 0, image.height > 0 else { return }
    context.saveGState()
    context.clip(to: rect)
    context.setFillColor(deviceGrayWhite)
    context.fill(rect)
    let source = CGSize(width: image.width, height: image.height)
    let fill = max(rect.width / source.width, rect.height / source.height)
    let drawSize = CGSize(width: source.width * fill, height: source.height * fill)
    context.interpolationQuality = .high
    context.draw(
        image,
        in: CGRect(
            x: rect.midX - drawSize.width / 2,
            y: rect.midY - drawSize.height / 2,
            width: drawSize.width,
            height: drawSize.height
        )
    )
    context.restoreGState()
}

private func drawBarcodeCardFace(
    _ face: CardFace,
    in rect: CGRect,
    template: PrintTemplate,
    cardWidthMM: Double,
    faceMetrics: CardFaceMetrics,
    scaleX: CGFloat,
    scaleY: CGFloat,
    barWidthReductionMillimetres: Double,
    context: CGContext
) {
    func dx(_ mm: Double) -> CGFloat { CGFloat(mm) * scaleX }
    func dy(_ mm: Double) -> CGFloat { CGFloat(mm) * scaleY }

    drawArtworkAspectFill(face.image, in: rect, context: context)

    let bandHeight = dy(faceMetrics.bandHeightMillimetres)
    let bandTop = rect.minY + bandHeight
    context.setFillColor(deviceGrayWhite)
    context.fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: bandHeight))

    let metrics = barcodeMetrics(displayNumber: face.displayNumber, template: template)
    if !metrics.payload.isEmpty {
        let barsHeight = dy(faceMetrics.barcodeHeightMillimetres)
        let barsMaxY = bandTop - dy(faceMetrics.barcodeTopPaddingMillimetres)
        let modules: [Bool]?
        switch metrics.kind {
        case .ean13:
            modules = ean13Modules(metrics.payload)
        case .code128:
            modules = code128Modules(metrics.payload)
                ?? barcodeModules(filterName: "CICode128BarcodeGenerator", payload: metrics.payload)
        case .qrCode:
            modules = nil
        }
        if let modules, !modules.isEmpty,
           let placement = barcodePlacement(
               kind: metrics.kind,
               symbolModuleCount: modules.count,
               cardWidthMillimetres: cardWidthMM
           ) {
            let barRect = CGRect(
                x: rect.minX + dx(placement.leftQuietMillimetres),
                y: barsMaxY - barsHeight,
                width: dx(placement.barsWidthMillimetres),
                height: barsHeight
            )
            let bwr = dx(max(0, barWidthReductionMillimetres))
            drawBarcodeModules(modules, in: barRect, barWidthReduction: bwr, context: context)
        }
    }

    drawScrim(in: context, rect: CGRect(x: rect.minX, y: bandTop, width: rect.width, height: dy(faceMetrics.scrimHeightMillimetres)))
    let baseline = bandTop + dy(faceMetrics.identityBaselineOffsetMillimetres)
    drawIdentity(
        face,
        regionRect: rect,
        regionWidthMM: cardWidthMM,
        baseline: baseline,
        template: template,
        scaleX: scaleX,
        scaleY: scaleY,
        context: context
    )
    let numberInset = faceMetrics.horizontalInsetMillimetres
    drawDisplayNumber(
        face.displayNumber,
        in: CGRect(
            x: rect.minX + dx(numberInset),
            y: rect.minY,
            width: rect.width - dx(numberInset * 2),
            height: dy(faceMetrics.displayNumberBandHeightMillimetres)
        ),
        template: template,
        context: context,
        scaleY: scaleY
    )
}

private func drawQRCodeCardFace(
    _ face: CardFace,
    in rect: CGRect,
    template: PrintTemplate,
    cardWidthMM: Double,
    faceMetrics: CardFaceMetrics,
    scaleX: CGFloat,
    scaleY: CGFloat,
    context: CGContext
) {
    func dx(_ mm: Double) -> CGFloat { CGFloat(mm) * scaleX }
    func dy(_ mm: Double) -> CGFloat { CGFloat(mm) * scaleY }

    let panelWidthMM = min(faceMetrics.qrPanelWidthMillimetres, cardWidthMM * 0.6)
    let artworkWidthMM = max(0, cardWidthMM - panelWidthMM)
    let panelWidth = dx(panelWidthMM)
    let artworkRect = CGRect(x: rect.minX, y: rect.minY, width: max(0, rect.width - panelWidth), height: rect.height)
    let panelRect = CGRect(x: artworkRect.maxX, y: rect.minY, width: panelWidth, height: rect.height)

    context.setFillColor(deviceGrayWhite)
    context.fill(rect)

    drawArtworkAspectFill(face.image, in: artworkRect, context: context)
    drawScrim(
        in: context,
        rect: CGRect(x: artworkRect.minX, y: artworkRect.minY, width: artworkRect.width, height: dy(faceMetrics.scrimHeightMillimetres))
    )
    let baseline = artworkRect.minY + dy(faceMetrics.identityBaselineOffsetMillimetres)
    drawIdentity(
        face,
        regionRect: artworkRect,
        regionWidthMM: artworkWidthMM,
        baseline: baseline,
        template: template,
        gapOverrideMM: min(faceMetrics.identityGapMillimetres, 4.0),
        scaleX: scaleX,
        scaleY: scaleY,
        context: context
    )

    context.setFillColor(deviceGrayWhite)
    context.fill(panelRect)

    let numberBandHeight = dy(faceMetrics.qrNumberBandHeightMillimetres)
    let qrRegionRect = CGRect(
        x: panelRect.minX,
        y: panelRect.minY + numberBandHeight,
        width: panelRect.width,
        height: max(0, panelRect.height - numberBandHeight)
    )

    let payload = qrCodePayload(displayNumber: face.displayNumber)
    if !payload.isEmpty,
       let matrix = qrCodeMatrix(payload),
       let placement = qrCodePlacement(
           symbolModuleCount: matrix.size,
           availableSideMillimetres: qrCodeAvailableSideMillimetres(template: template)
       ) {
        let symbolW = dx(placement.symbolSideMillimetres)
        let symbolH = dy(placement.symbolSideMillimetres)
        let symbolRect = CGRect(
            x: qrRegionRect.midX - symbolW / 2,
            y: qrRegionRect.midY - symbolH / 2,
            width: symbolW,
            height: symbolH
        )
        drawQRCodeMatrix(matrix, in: symbolRect, context: context)
    }

    let numberInsetMM = faceMetrics.qrHorizontalInsetMillimetres
    let numberRect = CGRect(
        x: panelRect.minX + dx(numberInsetMM),
        y: panelRect.minY,
        width: max(0, panelRect.width - dx(numberInsetMM * 2)),
        height: numberBandHeight
    )
    let maxNumberWidthMM = max(1, panelWidthMM - numberInsetMM * 2)
    drawCompactQRDisplayNumber(
        face.displayNumber,
        in: numberRect,
        maxWidthMM: maxNumberWidthMM,
        template: template,
        context: context,
        scaleY: scaleY
    )
}

public func drawQRCodeMatrix(
    _ matrix: QRCodeMatrix,
    in symbolRect: CGRect,
    context: CGContext
) {
    guard matrix.size > 0, symbolRect.width > 0, symbolRect.height > 0 else { return }
    let moduleW = symbolRect.width / CGFloat(matrix.size)
    let moduleH = symbolRect.height / CGFloat(matrix.size)
    var rects: [CGRect] = []
    rects.reserveCapacity(matrix.size * matrix.size / 3)

    for row in 0..<matrix.size {
        let y = symbolRect.maxY - CGFloat(row + 1) * moduleH
        var runStart: Int?
        for col in 0..<matrix.size {
            if matrix.isDark(row: row, column: col) {
                if runStart == nil {
                    runStart = col
                }
            } else if let start = runStart {
                rects.append(CGRect(
                    x: symbolRect.minX + CGFloat(start) * moduleW,
                    y: y,
                    width: CGFloat(col - start) * moduleW,
                    height: moduleH
                ))
                runStart = nil
            }
        }
        if let start = runStart {
            rects.append(CGRect(
                x: symbolRect.minX + CGFloat(start) * moduleW,
                y: y,
                width: CGFloat(matrix.size - start) * moduleW,
                height: moduleH
            ))
        }
    }

    guard !rects.isEmpty else { return }
    context.saveGState()
    context.setShouldAntialias(false)
    context.setFillColor(deviceGrayBlack)
    context.fill(rects)
    context.restoreGState()
}

private let sharedCIContext = CIContext(options: [.cacheIntermediates: false])

func barcodeModules(filterName: String, payload: String) -> [Bool]? {
    guard let data = payload.data(using: .ascii),
          let filter = CIFilter(name: filterName) else { return nil }
    filter.setValue(data, forKey: "inputMessage")
    filter.setValue(0, forKey: "inputQuietSpace")
    filter.setValue(Float(1), forKey: "inputBarcodeHeight")
    guard let output = filter.outputImage else { return nil }
    let width = Int(output.extent.width.rounded())
    guard width > 0 else { return nil }
    let sampleY = floor(output.extent.midY)
    var row = [UInt8](repeating: 255, count: width)
    sharedCIContext.render(
        output,
        toBitmap: &row,
        rowBytes: width,
        bounds: CGRect(x: output.extent.minX, y: sampleY, width: CGFloat(width), height: 1),
        format: .L8,
        colorSpace: CGColorSpaceCreateDeviceGray()
    )
    return row.map { $0 < 128 }
}

private func drawBarcodeModules(
    _ modules: [Bool],
    in barRect: CGRect,
    barWidthReduction: CGFloat,
    context: CGContext
) {
    guard !modules.isEmpty, barRect.width > 0, barRect.height > 0 else { return }
    let moduleWidth = barRect.width / CGFloat(modules.count)
    let clampedBWR = min(max(0, barWidthReduction), moduleWidth * 0.08)
    let edgeInset = clampedBWR / 2
    var rects: [CGRect] = []
    var runStart: Int?
    for index in modules.indices {
        if modules[index] {
            if runStart == nil {
                runStart = index
            }
        } else if let start = runStart {
            let rawWidth = CGFloat(index - start) * moduleWidth
            rects.append(CGRect(
                x: barRect.minX + CGFloat(start) * moduleWidth + edgeInset,
                y: barRect.minY,
                width: max(0.01, rawWidth - clampedBWR),
                height: barRect.height
            ))
            runStart = nil
        }
    }
    if let start = runStart {
        let rawWidth = CGFloat(modules.count - start) * moduleWidth
        rects.append(CGRect(
            x: barRect.minX + CGFloat(start) * moduleWidth + edgeInset,
            y: barRect.minY,
            width: max(0.01, rawWidth - clampedBWR),
            height: barRect.height
        ))
    }
    guard !rects.isEmpty else { return }
    context.saveGState()
    context.setShouldAntialias(false)
    context.setFillColor(deviceGrayBlack)
    context.fill(rects)
    context.restoreGState()
}

func ean13FallbackSymbol(payload: String, pixelHeight: Int) -> (image: CGImage, moduleCount: Int)? {
    guard let modules = ean13Modules(payload) else { return nil }
    let width = modules.count
    let height = max(1, pixelHeight)
    var row = [UInt8](repeating: 255, count: width)
    for (index, isBar) in modules.enumerated() where isBar {
        row[index] = 0
    }
    var bytes = [UInt8]()
    bytes.reserveCapacity(width * height)
    for _ in 0..<height {
        bytes.append(contentsOf: row)
    }
    guard let provider = CGDataProvider(data: Data(bytes) as CFData),
          let image = CGImage(
              width: width,
              height: height,
              bitsPerComponent: 8,
              bitsPerPixel: 8,
              bytesPerRow: width,
              space: CGColorSpaceCreateDeviceGray(),
              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
              provider: provider,
              decode: nil,
              shouldInterpolate: false,
              intent: .defaultIntent
          ) else { return nil }
    return (image, width)
}

private func drawScrim(in context: CGContext, rect: CGRect) {
    // A print context paints a gradient's transparent black as solid black.
    // Bake a high-resolution 1px-wide vertical fade strip so the photo stays visible
    // under the name without banding on high-DPI printers.
    let height = max(64, Int((rect.height * 4).rounded(.up)))
    guard let bitmap = CGContext(
        data: nil,
        width: 1,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return }
    let colors = [CGColor(gray: 0, alpha: 0.55), CGColor(gray: 0, alpha: 0)] as CFArray
    guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) else { return }
    bitmap.drawLinearGradient(
        gradient,
        start: CGPoint(x: 0.5, y: 0),
        end: CGPoint(x: 0.5, y: CGFloat(height)),
        options: []
    )
    guard let image = bitmap.makeImage() else { return }
    context.saveGState()
    context.interpolationQuality = .high
    context.draw(image, in: rect)
    context.restoreGState()
}

private func drawIdentity(
    _ face: CardFace,
    regionRect: CGRect,
    regionWidthMM: Double,
    baseline: CGFloat,
    template: PrintTemplate,
    gapOverrideMM: Double? = nil,
    scaleX: CGFloat,
    scaleY: CGFloat,
    context: CGContext
) {
    let faceMetrics = template.faceMetrics
    let insetMM = faceMetrics.horizontalInsetMillimetres
    let gapMM = gapOverrideMM ?? faceMetrics.identityGapMillimetres
    let nameCapMM = faceMetrics.memberNameCapHeightMillimetres
    let expiryCapMM = faceMetrics.expiryCapHeightMillimetres
    let expiryWidthMM: Double
    if let expiry = face.expiryDisplay {
        expiryWidthMM = textWidth(expiry, capHeightMM: expiryCapMM, weight: .regular, scaleY: scaleY)
    } else {
        expiryWidthMM = 0
    }
    let limit = face.expiryDisplay == nil
        ? regionWidthMM - insetMM * 2
        : regionWidthMM - insetMM * 2 - expiryWidthMM - gapMM
    let name = fittedMemberName(face.memberName, width: { textWidth($0, capHeightMM: nameCapMM, weight: .semibold, scaleY: scaleY) }, limit: max(0, limit))
    drawLine(name, x: regionRect.minX + CGFloat(insetMM) * scaleX, baseline: baseline, capHeightMM: nameCapMM, weight: .semibold, color: deviceGrayWhite, scaleY: scaleY, context: context)
    if let expiry = face.expiryDisplay {
        let width = textWidth(expiry, capHeightMM: expiryCapMM, weight: .regular, scaleY: scaleY) * Double(scaleY)
        drawLine(expiry, x: regionRect.maxX - CGFloat(insetMM) * scaleX - CGFloat(width), baseline: baseline, capHeightMM: expiryCapMM, weight: .regular, color: deviceGrayWhite, scaleY: scaleY, context: context)
    }
}

private func drawCompactQRDisplayNumber(
    _ number: String,
    in rect: CGRect,
    maxWidthMM: Double,
    template: PrintTemplate,
    context: CGContext,
    scaleY: CGFloat
) {
    let singleLine = number
        .replacingOccurrences(of: "\r\n", with: " ")
        .replacingOccurrences(of: "\n", with: " ")
        .replacingOccurrences(of: "\r", with: " ")
        .replacingOccurrences(of: "\t", with: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !singleLine.isEmpty, rect.width > 0, rect.height > 0 else { return }

    let baseCap = template.faceMetrics.displayNumberCapHeightMillimetres * 0.85
    let minCap = max(1.1, baseCap * 0.60)
    var cap = baseCap
    var width = textWidth(singleLine, capHeightMM: cap, weight: .regular, monospaced: true, scaleY: scaleY)
    if width > maxWidthMM && width > 0 {
        cap = max(minCap, baseCap * (maxWidthMM / width))
        width = textWidth(singleLine, capHeightMM: cap, weight: .regular, monospaced: true, scaleY: scaleY)
    }

    let renderedText: String
    if width > maxWidthMM {
        renderedText = middleTruncated(
            singleLine,
            width: { textWidth($0, capHeightMM: cap, weight: .regular, monospaced: true, scaleY: scaleY) },
            limit: maxWidthMM
        )
        width = textWidth(renderedText, capHeightMM: cap, weight: .regular, monospaced: true, scaleY: scaleY)
    } else {
        renderedText = singleLine
    }

    let pixelWidth = CGFloat(width) * scaleY
    drawLine(
        renderedText,
        x: rect.midX - pixelWidth / 2,
        baseline: rect.midY - CGFloat(cap) * scaleY / 2,
        capHeightMM: cap,
        weight: .regular,
        color: deviceGrayBlack,
        monospaced: true,
        scaleY: scaleY,
        context: context
    )
}

private func middleTruncated(_ text: String, width: (String) -> Double, limit: Double) -> String {
    guard limit > 0 else { return "" }
    if width(text) <= limit { return text }
    let chars = Array(text)
    guard chars.count > 2 else { return "…" }

    var low = 1
    var high = chars.count - 1
    var best = "…"
    while low <= high {
        let keep = (low + high) / 2
        let headCount = (keep + 1) / 2
        let tailCount = keep - headCount
        let candidate = String(chars.prefix(headCount)) + "…" + String(chars.suffix(tailCount))
        if width(candidate) <= limit {
            best = candidate
            low = keep + 1
        } else {
            high = keep - 1
        }
    }
    return best
}

private func drawDisplayNumber(
    _ number: String,
    in rect: CGRect,
    template: PrintTemplate,
    context: CGContext,
    scaleY: CGFloat
) {
    let faceMetrics = template.faceMetrics
    var cap = faceMetrics.displayNumberCapHeightMillimetres
    let maxWidthMM = max(1, template.cardWidthMillimetres - faceMetrics.horizontalInsetMillimetres * 2)
    var width = textWidth(number, capHeightMM: cap, weight: .regular, monospaced: true, scaleY: scaleY)
    if width > maxWidthMM && width > 0 {
        cap *= maxWidthMM / width
        width = maxWidthMM
    }
    let pixelWidth = CGFloat(width) * scaleY
    drawLine(number, x: rect.midX - pixelWidth / 2, baseline: rect.midY - CGFloat(cap) * scaleY / 2, capHeightMM: cap, weight: .regular, color: deviceGrayBlack, monospaced: true, scaleY: scaleY, context: context)
}

private enum TextWeight { case regular, semibold }

private func font(capHeightMM: Double, weight: TextWeight, monospaced: Bool, scaleY: CGFloat) -> CTFont {
    let targetCapHeight = CGFloat(capHeightMM) * scaleY
    let probeSize: CGFloat = 100
    let probe: CTFont
    if monospaced {
        probe = CTFontCreateWithName("Menlo" as CFString, probeSize, nil)
    } else if let system = CTFontCreateUIFontForLanguage(.system, probeSize, nil) {
        if weight == .semibold {
            let traits: [CFString: Any] = [kCTFontWeightTrait: 0.3]
            let attributes: [CFString: Any] = [kCTFontTraitsAttribute: traits as CFDictionary]
            let descriptor = CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(system), attributes as CFDictionary)
            probe = CTFontCreateWithFontDescriptor(descriptor, probeSize, nil)
        } else {
            probe = system
        }
    } else {
        let name = (weight == .semibold ? "Helvetica-Bold" : "Helvetica") as CFString
        probe = CTFontCreateWithName(name, probeSize, nil)
    }
    let measuredCap = CTFontGetCapHeight(probe)
    let ratio = measuredCap > 0 ? measuredCap / probeSize : 0.7
    return CTFontCreateCopyWithAttributes(probe, targetCapHeight / ratio, nil, nil)
}

private func textWidth(_ string: String, capHeightMM: Double, weight: TextWeight, monospaced: Bool = false, scaleY: CGFloat) -> Double {
    let attributes: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font(capHeightMM: capHeightMM, weight: weight, monospaced: monospaced, scaleY: scaleY)
    ]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
    return Double(CTLineGetTypographicBounds(line, nil, nil, nil)) / Double(scaleY)
}

private func drawLine(_ string: String, x: CGFloat, baseline: CGFloat, capHeightMM: Double, weight: TextWeight, color: CGColor, monospaced: Bool = false, scaleY: CGFloat, context: CGContext) {
    let attributes: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font(capHeightMM: capHeightMM, weight: weight, monospaced: monospaced, scaleY: scaleY),
        NSAttributedString.Key(rawValue: kCTForegroundColorAttributeName as String): color
    ]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
    context.textMatrix = .identity
    context.textPosition = CGPoint(x: x, y: baseline)
    CTLineDraw(line, context)
}
