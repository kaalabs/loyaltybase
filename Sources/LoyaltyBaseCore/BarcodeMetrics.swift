import Foundation

public struct BarcodeMetrics: Equatable, Sendable {
    public var payload: String
    public var moduleCount: Int
    public var moduleWidthMillimetres: Double
    public var isPrintable: Bool
}

public func barcodePayload(displayNumber: String) -> String {
    displayNumber.replacingOccurrences(of: "\u{0020}", with: "")
}

public func barcodeMetrics(displayNumber: String) -> BarcodeMetrics {
    let payload = barcodePayload(displayNumber: displayNumber)
    let moduleCount = 11 * payload.count + 55
    let width = 85.60 / Double(moduleCount)
    return BarcodeMetrics(
        payload: payload,
        moduleCount: moduleCount,
        moduleWidthMillimetres: width,
        isPrintable: width >= 0.25
    )
}
