import CoreGraphics
import CoreImage
import CoreText
import Foundation

public struct CardFace {
    public var image: CGImage
    public var memberName: String
    public var expiryDisplay: String?
    public var displayNumber: String

    public init(image: CGImage, memberName: String, expiryDisplay: String?, displayNumber: String) {
        self.image = image
        self.memberName = memberName
        self.expiryDisplay = expiryDisplay
        self.displayNumber = displayNumber
    }
}

public func renderCard(_ face: CardFace, pixelsPerMillimetre: Double) -> CGImage {
    let width = Int((85.60 * pixelsPerMillimetre).rounded())
    let height = Int((53.98 * pixelsPerMillimetre).rounded())
    let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    drawCard(face, in: CGRect(x: 0, y: 0, width: width, height: height), context: context)
    return context.makeImage()!
}

public func drawCard(_ face: CardFace, in rect: CGRect, context: CGContext) {
    let scaleX = rect.width / 85.60
    let scaleY = rect.height / 53.98
    func dx(_ mm: Double) -> CGFloat { CGFloat(mm) * scaleX }
    func dy(_ mm: Double) -> CGFloat { CGFloat(mm) * scaleY }

    context.saveGState()
    context.clip(to: rect)
    let source = CGSize(width: face.image.width, height: face.image.height)
    let fill = max(rect.width / source.width, rect.height / source.height)
    let drawSize = CGSize(width: source.width * fill, height: source.height * fill)
    context.interpolationQuality = .high
    context.draw(face.image, in: CGRect(x: rect.midX - drawSize.width / 2, y: rect.midY - drawSize.height / 2, width: drawSize.width, height: drawSize.height))
    context.restoreGState()

    let bandHeight = dy(18)
    let bandTop = rect.minY + bandHeight
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: bandHeight))

    let metrics = barcodeMetrics(displayNumber: face.displayNumber)
    if !metrics.payload.isEmpty {
        let barsHeight = dy(12)
        let barsMaxY = bandTop - dy(1.5)
        let filterName = metrics.kind == .ean13 ? "CIEAN13BarcodeGenerator" : "CICode128BarcodeGenerator"
        if let symbol = barcodeSymbol(filterName: filterName, payload: metrics.payload, pixelHeight: max(1, Int(barsHeight.rounded()))) {
            let barRect: CGRect
            switch metrics.kind {
            case .ean13:
                let leftMM = 85.60 * 11 / Double(symbol.moduleCount + 18)
                let rightMM = 85.60 * 7 / Double(symbol.moduleCount + 18)
                barRect = CGRect(
                    x: rect.minX + dx(leftMM),
                    y: barsMaxY - barsHeight,
                    width: rect.width - dx(leftMM) - dx(rightMM),
                    height: barsHeight
                )
            case .code128:
                let quietMM = 85.60 * 10 / Double(symbol.moduleCount + 20)
                barRect = CGRect(x: rect.minX + dx(quietMM), y: barsMaxY - barsHeight, width: rect.width - dx(quietMM) * 2, height: barsHeight)
            }
            context.saveGState()
            context.interpolationQuality = .none
            context.draw(symbol.image, in: barRect)
            context.restoreGState()
        }
    }

    drawScrim(in: context, rect: CGRect(x: rect.minX, y: bandTop, width: rect.width, height: dy(12)))
    let baseline = bandTop + dy(4)
    drawIdentity(face, cardRect: rect, baseline: baseline, scaleX: scaleX, scaleY: scaleY, context: context)
    drawDisplayNumber(face.displayNumber, in: CGRect(x: rect.minX + dx(4), y: rect.minY, width: rect.width - dx(8), height: dy(4.5)), context: context, scaleY: scaleY)
}

private func barcodeSymbol(filterName: String, payload: String, pixelHeight: Int) -> (image: CGImage, moduleCount: Int)? {
    guard let data = payload.data(using: .ascii),
          let filter = CIFilter(name: filterName) else { return nil }
    filter.setValue(data, forKey: "inputMessage")
    filter.setValue(0, forKey: "inputQuietSpace")
    filter.setValue(Float(pixelHeight), forKey: "inputBarcodeHeight")
    guard let output = filter.outputImage else { return nil }
    let moduleCount = Int(output.extent.width.rounded())
    guard moduleCount > 0, let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
    return (image, moduleCount)
}

private func drawScrim(in context: CGContext, rect: CGRect) {
    let colors = [CGColor(gray: 0, alpha: 0.55), CGColor(gray: 0, alpha: 0)] as CFArray
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
    context.saveGState()
    context.clip(to: rect)
    context.drawLinearGradient(gradient, start: CGPoint(x: rect.midX, y: rect.minY), end: CGPoint(x: rect.midX, y: rect.maxY), options: [])
    context.restoreGState()
}

private func drawIdentity(_ face: CardFace, cardRect: CGRect, baseline: CGFloat, scaleX: CGFloat, scaleY: CGFloat, context: CGContext) {
    let expiryWidthMM: Double
    if let expiry = face.expiryDisplay {
        expiryWidthMM = textWidth(expiry, capHeightMM: 2.6, weight: .regular, scaleY: scaleY)
    } else {
        expiryWidthMM = 0
    }
    let limit = face.expiryDisplay == nil ? 85.60 - 8 : 85.60 - 4 - 4 - expiryWidthMM - 8
    let name = fittedMemberName(face.memberName, width: { textWidth($0, capHeightMM: 3.2, weight: .semibold, scaleY: scaleY) }, limit: limit)
    drawLine(name, x: cardRect.minX + 4 * scaleX, baseline: baseline, capHeightMM: 3.2, weight: .semibold, color: CGColor(gray: 1, alpha: 1), scaleY: scaleY, context: context)
    if let expiry = face.expiryDisplay {
        let width = textWidth(expiry, capHeightMM: 2.6, weight: .regular, scaleY: scaleY) * Double(scaleX)
        drawLine(expiry, x: cardRect.maxX - 4 * scaleX - CGFloat(width), baseline: baseline, capHeightMM: 2.6, weight: .regular, color: CGColor(gray: 1, alpha: 1), scaleY: scaleY, context: context)
    }
}

private func drawDisplayNumber(_ number: String, in rect: CGRect, context: CGContext, scaleY: CGFloat) {
    var cap = 2.4
    var width = textWidth(number, capHeightMM: cap, weight: .regular, monospaced: true, scaleY: scaleY)
    if width > 77.60 && width > 0 {
        cap *= 77.60 / width
        width = 77.60
    }
    let pixelWidth = CGFloat(width) * scaleY
    drawLine(number, x: rect.midX - pixelWidth / 2, baseline: rect.midY - CGFloat(cap) * scaleY / 2, capHeightMM: cap, weight: .regular, color: CGColor(gray: 0, alpha: 1), monospaced: true, scaleY: scaleY, context: context)
}

private enum TextWeight { case regular, semibold }

private func font(capHeightMM: Double, weight: TextWeight, monospaced: Bool, scaleY: CGFloat) -> CTFont {
    let size = CGFloat(capHeightMM) * scaleY / 0.7
    let name: CFString
    if monospaced { name = "Menlo" as CFString }
    else if weight == .semibold { name = "Helvetica-Bold" as CFString }
    else { name = "Helvetica" as CFString }
    return CTFontCreateWithName(name, size, nil)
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
    context.textPosition = CGPoint(x: x, y: baseline)
    CTLineDraw(line, context)
}
