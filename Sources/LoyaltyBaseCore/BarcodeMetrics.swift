import Foundation

public enum BarcodeKind: Equatable, Sendable {
    case ean13
    case code128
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
