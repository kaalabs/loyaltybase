import Foundation

public enum BarcodeKind: Equatable, Sendable {
    case ean13
    case code128
    case qrCode
}

public struct BarcodeMetrics: Equatable, Sendable {
    public var payload: String
    public var kind: BarcodeKind
    public var moduleCount: Int
    public var moduleWidthMillimetres: Double
    public var isPrintable: Bool
}

public func barcodePayload(displayNumber: String) -> String {
    displayNumber.replacingOccurrences(of: "\u{0020}", with: "")
}

public func qrCodePayload(displayNumber: String) -> String {
    displayNumber.trimmingCharacters(in: .whitespacesAndNewlines)
}

public func qrCodeAvailableSideMillimetres(template: PrintTemplate) -> Double {
    let face = template.faceMetrics
    let panelWidth = min(face.qrPanelWidthMillimetres, template.cardWidthMillimetres)
    let panelHeight = max(0, template.cardHeightMillimetres - face.qrNumberBandHeightMillimetres)
    return max(0, min(panelWidth, panelHeight))
}

public func barcodeMetrics(
    displayNumber: String,
    cardWidthMillimetres: Double = PrintTemplate.default.cardWidthMillimetres
) -> BarcodeMetrics {
    let safeWidth = cardWidthMillimetres.isFinite && cardWidthMillimetres > 0 ? cardWidthMillimetres : 0
    let payload = barcodePayload(displayNumber: displayNumber)
    if let _ = ean13CheckDigit(payload) {
        let width = safeWidth / 113
        return BarcodeMetrics(
            payload: payload,
            kind: .ean13,
            moduleCount: 113,
            moduleWidthMillimetres: width,
            isPrintable: width >= minimumPrintableModuleWidthMillimetres
        )
    }
    let symbolModules = code128Modules(payload)?.count ?? (11 * payload.count + 35)
    let moduleCount = symbolModules + 20
    let width = safeWidth / Double(moduleCount)
    return BarcodeMetrics(
        payload: payload,
        kind: .code128,
        moduleCount: moduleCount,
        moduleWidthMillimetres: width,
        isPrintable: width >= minimumPrintableModuleWidthMillimetres
    )
}

public func barcodeMetrics(displayNumber: String, template: PrintTemplate) -> BarcodeMetrics {
    barcodeMetrics(displayNumber: displayNumber, cardWidthMillimetres: template.cardWidthMillimetres)
}

public func barcodeMetrics(
    displayNumber: String,
    cardTemplate: CardTemplate,
    template: PrintTemplate = .default
) -> BarcodeMetrics {
    switch cardTemplate {
    case .barcode:
        return barcodeMetrics(displayNumber: displayNumber, template: template)
    case .qrCode:
        let payload = qrCodePayload(displayNumber: displayNumber)
        let availableSide = qrCodeAvailableSideMillimetres(template: template)
        guard !payload.isEmpty, availableSide > 0, let matrix = qrCodeMatrix(payload) else {
            return BarcodeMetrics(
                payload: payload,
                kind: .qrCode,
                moduleCount: 0,
                moduleWidthMillimetres: 0,
                isPrintable: false
            )
        }
        let totalModules = matrix.size + 2 * qrCodeQuietModules
        let width = availableSide / Double(totalModules)
        return BarcodeMetrics(
            payload: payload,
            kind: .qrCode,
            moduleCount: totalModules,
            moduleWidthMillimetres: width,
            isPrintable: width >= minimumPrintableModuleWidthMillimetres
        )
    }
}

private func ean13CheckDigit(_ payload: String) -> Int? {
    guard payload.count == 13, payload.allSatisfy(\.isASCIIDigit) else { return nil }
    let digits = payload.compactMap(\.wholeNumberValue)
    guard digits.count == 13 else { return nil }
    let sum = digits.prefix(12).enumerated().reduce(0) { partial, item in
        partial + item.element * (item.offset % 2 == 0 ? 1 : 3)
    }
    let expected = (10 - (sum % 10)) % 10
    guard digits[12] == expected else { return nil }
    return expected
}

private extension Character {
    var isASCIIDigit: Bool {
        unicodeScalars.count == 1 && ("0"..."9").contains(self)
    }
}
