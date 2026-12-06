import CoreGraphics
import Foundation
import Vision

public struct ExtractedCardFields: Equatable, Sendable {
    public var programName: String?
    public var memberName: String?
    public var cardNumber: String?
    public var expiryMonth: Int?
    public var expiryYear: Int?
    public var barcodeDetected: Bool

    public init(
        programName: String? = nil,
        memberName: String? = nil,
        cardNumber: String? = nil,
        expiryMonth: Int? = nil,
        expiryYear: Int? = nil,
        barcodeDetected: Bool = false
    ) {
        self.programName = programName
        self.memberName = memberName
        self.cardNumber = cardNumber
        self.expiryMonth = expiryMonth
        self.expiryYear = expiryYear
        self.barcodeDetected = barcodeDetected
    }

    public var isEmpty: Bool {
        programName == nil && memberName == nil && cardNumber == nil && expiryMonth == nil && expiryYear == nil
    }

    public var summary: String {
        var parts: [String] = []
        if let programName { parts.append(programName) }
        if let memberName { parts.append(memberName) }
        if let cardNumber { parts.append(cardNumber) }
        if let month = expiryMonth, let year = expiryYear {
            parts.append(expiryDisplay(month: month, year: year))
        }
        return parts.joined(separator: " · ")
    }
}

/// Runs on-device Vision barcode detection on a card photo or screenshot, returning unique
/// printable-ASCII payloads suitable for LoyaltyBase (1...48 chars).
public struct LocatedBarcode: Equatable, Sendable {
    public var payload: String
    public var bounds: CGRect
    public var corners: CardOutline

    public init(payload: String, bounds: CGRect, corners: CardOutline? = nil) {
        self.payload = payload
        self.bounds = bounds
        self.corners = corners ?? CardOutline(rect: bounds)
    }
}

public func locateBarcodes(in image: CGImage) -> [LocatedBarcode] {
    let request = VNDetectBarcodesRequest()
    request.symbologies = [
        .ean13,
        .code128,
        .upce,
        .ean8,
        .code39,
        .code93,
        .i2of5,
        .itf14,
        .codabar,
        .qr,
        .pdf417,
        .aztec,
        .dataMatrix,
    ]
    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    do {
        try handler.perform([request])
    } catch {
        return []
    }
    guard let observations = request.results else { return [] }

    // Prefer 1D retail loyalty symbologies (EAN-13, Code 128, etc.) ahead of 2D codes when multiple exist.
    let prioritized = observations.sorted { lhs, rhs in
        symbologyPriority(lhs.symbology) < symbologyPriority(rhs.symbology)
    }

    let imageSize = CGSize(width: image.width, height: image.height)
    var seen = Set<String>()
    var hits: [LocatedBarcode] = []
    for observation in prioritized {
        guard let raw = observation.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              isValidExtractedCardNumber(raw) else { continue }
        if seen.insert(raw).inserted {
            let corners = CardOutline(
                topLeft: imagePoint(fromVision: observation.topLeft, imageSize: imageSize),
                topRight: imagePoint(fromVision: observation.topRight, imageSize: imageSize),
                bottomRight: imagePoint(fromVision: observation.bottomRight, imageSize: imageSize),
                bottomLeft: imagePoint(fromVision: observation.bottomLeft, imageSize: imageSize)
            )
            hits.append(LocatedBarcode(
                payload: raw,
                bounds: imageRect(fromVisionBoundingBox: observation.boundingBox, imageSize: imageSize),
                corners: corners
            ))
        }
    }
    return hits
}

public func detectBarcodes(in image: CGImage) -> [String] {
    locateBarcodes(in: image).map(\.payload)
}

/// Camera scans decode the barcode before the artwork crop removes it. Those values stay first.
/// A photo or screenshot still contributes whatever Vision can read from the image itself.
public func mergeBarcodePayloads(preferred: [String], decoded: [String]) -> [String] {
    var seen = Set<String>()
    var result: [String] = []
    for raw in preferred + decoded {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidExtractedCardNumber(value), seen.insert(value).inserted else { continue }
        result.append(value)
    }
    return result
}

public func makeZenCardExtractionRequest(
    image: CGImage,
    detectedBarcodes: [String],
    model: ZenModel,
    token: String
) throws -> ZenHTTPRequest {
    try makeZenCardExtractionRequest(
        images: [image],
        detectedBarcodes: detectedBarcodes,
        model: model,
        token: token
    )
}

public func makeZenCardExtractionRequest(
    images: [CGImage],
    detectedBarcodes: [String],
    model: ZenModel,
    token: String
) throws -> ZenHTTPRequest {
    guard !images.isEmpty else { throw ZenError.invalidResponse }
    var inputs: [ZenImageInput] = []
    inputs.reserveCapacity(images.count)
    for (idx, image) in images.enumerated() {
        guard let jpeg = makeVisionThumbnailJPEG(image, maxDimension: 1280, quality: 0.82) else {
            throw ZenError.invalidResponse
        }
        let title: String
        if images.count == 1 {
            title = "Scanned loyalty card"
        } else if idx == 0 {
            title = "Scanned loyalty card (back / barcode side)"
        } else if idx == 1 {
            title = "Scanned loyalty card (front / artwork side)"
        } else {
            title = "Scanned loyalty card (side \(idx + 1))"
        }
        inputs.append(ZenImageInput(
            index: idx,
            title: title,
            pixelWidth: image.width,
            pixelHeight: image.height,
            jpegBase64: jpeg.base64EncodedString()
        ))
    }

    let systemPrompt = """
    You extract structured loyalty card details from one or more photos or screenshots of a physical or digital loyalty/membership card.
    Return ONLY a valid JSON object with these exact keys:
    {
      "programName": "string or null",
      "memberName": "string or null",
      "cardNumber": "string or null",
      "expiryMonth": integer 1-12 or null,
      "expiryYear": 4-digit integer or null
    }
    Rules:
    - If multiple images are attached, they show different sides (front and back) of the SAME loyalty card; combine details visible on either side (for example, member name or brand on the front with barcode/number on the back).
    - programName: official brand/program name (e.g. "Albert Heijn", "IKEA Family", "Flying Blue"), max 80 characters.
    - memberName: cardholder's name if printed on either side of the card, otherwise null. Never invent a name.
    - cardNumber: membership/card number using printable ASCII only (spaces and hyphens allowed), max 48 characters. If a machine-decoded barcode value is supplied below, treat its characters as authoritative; you may include visual spacing printed on the card only if removing spaces matches the decoded barcode exactly.
    - expiryMonth & expiryYear: provide both if an expiry / valid-thru date is visible on either side (expand 2-digit years like 08/28 to 2028), otherwise set both to null.
    - Set any field that is not clearly visible to null. Do not guess or fabricate values.
    """

    let barcodeNote: String
    if detectedBarcodes.isEmpty {
        barcodeNote = "On-device barcode scanner: no barcode detected."
    } else {
        barcodeNote = "On-device barcode scanner decoded: \(detectedBarcodes.joined(separator: ", "))"
    }

    let sideNote: String
    if images.count > 1 {
        let sideLabels = inputs.map { "Candidate \($0.index): \($0.title)" }.joined(separator: "\n")
        sideNote = """
        Extract and combine the loyalty card fields from the attached front and back card images:
        \(sideLabels)
        """
    } else {
        sideNote = "Extract the loyalty card fields from the attached image."
    }

    let userPrompt = """
    \(sideNote)
    \(barcodeNote)
    """

    return try makeZenInferenceRequest(
        model: model,
        token: token,
        systemPrompt: systemPrompt,
        userText: userPrompt,
        images: inputs,
        maxTokens: 1536,
        timeout: 45,
        preferJSON: true
    )
}

public func parseZenCardExtraction(from text: String, detectedBarcodes: [String]) -> ExtractedCardFields? {
    guard let jsonData = extractJSONObjectData(from: text),
          let payload = try? JSONDecoder().decode(ZenCardExtractionPayload.self, from: jsonData) else {
        return nil
    }

    let programName = sanitizedName(payload.programName)
    let memberName = sanitizedName(payload.memberName)
    let cardNumber = resolvedCardNumber(llmNumber: payload.cardNumber, detectedBarcodes: detectedBarcodes)
    let (expiryMonth, expiryYear) = resolvedExpiry(month: payload.expiryMonth, year: payload.expiryYear)

    return ExtractedCardFields(
        programName: programName,
        memberName: memberName,
        cardNumber: cardNumber,
        expiryMonth: expiryMonth,
        expiryYear: expiryYear,
        barcodeDetected: !detectedBarcodes.isEmpty
    )
}

private func symbologyPriority(_ symbology: VNBarcodeSymbology) -> Int {
    switch symbology {
    case .ean13: return 0
    case .code128: return 1
    case .ean8, .upce: return 2
    case .code39, .code93, .i2of5, .itf14, .codabar: return 3
    default: return 4
    }
}

private func sanitizedName(_ raw: String?) -> String? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
          !trimmed.isEmpty else { return nil }
    return trimmed.count <= 80 ? trimmed : String(trimmed.prefix(80)).trimmingCharacters(in: .whitespacesAndNewlines)
}

private func resolvedCardNumber(llmNumber: String?, detectedBarcodes: [String]) -> String? {
    let primaryBarcode = detectedBarcodes.first { isValidExtractedCardNumber($0) }
    let trimmedLLM = llmNumber?.trimmingCharacters(in: .whitespacesAndNewlines)
    let validLLM = trimmedLLM.flatMap { isValidExtractedCardNumber($0) ? $0 : nil }

    if let primaryBarcode {
        if let validLLM, barcodePayload(displayNumber: validLLM) == barcodePayload(displayNumber: primaryBarcode) {
            // Keep visually spaced formatting when its payload matches the machine-decoded barcode exactly.
            return validLLM
        }
        // Prefer the machine-decoded barcode over a conflicting LLM OCR guess to avoid digit typos.
        return primaryBarcode
    }
    return validLLM
}

private func resolvedExpiry(month: Int?, year: Int?) -> (Int?, Int?) {
    guard let month, let year, (1...12).contains(month) else {
        return (nil, nil)
    }
    let normalizedYear: Int
    if (0...99).contains(year) {
        normalizedYear = 2000 + year
    } else {
        normalizedYear = year
    }
    guard (1...9999).contains(normalizedYear) else {
        return (nil, nil)
    }
    return (month, normalizedYear)
}

private func isValidExtractedCardNumber(_ value: String) -> Bool {
    guard (1...48).contains(value.count) else { return false }
    return value.unicodeScalars.allSatisfy { (32...126).contains($0.value) }
}

private struct ZenCardExtractionPayload: Decodable {
    var programName: String?
    var memberName: String?
    var cardNumber: String?
    var expiryMonth: Int?
    var expiryYear: Int?
}
