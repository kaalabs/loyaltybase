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
    public var detectedTemplate: CardTemplate?

    public init(
        programName: String? = nil,
        memberName: String? = nil,
        cardNumber: String? = nil,
        expiryMonth: Int? = nil,
        expiryYear: Int? = nil,
        barcodeDetected: Bool = false,
        detectedTemplate: CardTemplate? = nil
    ) {
        self.programName = programName
        self.memberName = memberName
        self.cardNumber = cardNumber
        self.expiryMonth = expiryMonth
        self.expiryYear = expiryYear
        self.barcodeDetected = barcodeDetected
        self.detectedTemplate = detectedTemplate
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

public struct DetectedCardCode: Equatable, Sendable {
    public var payload: String
    public var template: CardTemplate

    public init(payload: String, template: CardTemplate = .barcode) {
        self.payload = payload
        self.template = template
    }
}

/// Runs on-device Vision barcode detection on a card photo or screenshot, returning unique
/// payloads suitable for LoyaltyBase (1...48 printable ASCII for 1D barcodes; 1...512 chars for QR codes).
public struct LocatedBarcode: Equatable, Sendable {
    public var payload: String
    public var bounds: CGRect
    public var corners: CardOutline
    public var template: CardTemplate

    public init(
        payload: String,
        bounds: CGRect,
        corners: CardOutline? = nil,
        template: CardTemplate = .barcode
    ) {
        self.payload = payload
        self.bounds = bounds
        self.corners = corners ?? CardOutline(rect: bounds)
        self.template = template
    }

    public var detectedCode: DetectedCardCode {
        DetectedCardCode(payload: payload, template: template)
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
        let template: CardTemplate = observation.symbology == .qr ? .qrCode : .barcode
        guard let raw = observation.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              isValidCardNumber(raw, for: template) else { continue }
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
                corners: corners,
                template: template
            ))
        }
    }
    return hits
}

public func detectBarcodes(in image: CGImage) -> [String] {
    locateBarcodes(in: image).map(\.payload)
}

public func detectCardCodes(in image: CGImage) -> [DetectedCardCode] {
    locateBarcodes(in: image).map(\.detectedCode)
}

/// Camera scans decode the barcode before the artwork crop removes it. Those values stay first.
/// A photo or screenshot still contributes whatever Vision can read from the image itself.
public func mergeBarcodePayloads(
    preferred: [String],
    decoded: [String],
    template: CardTemplate = .barcode
) -> [String] {
    var seen = Set<String>()
    var result: [String] = []
    for raw in preferred + decoded {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidCardNumber(value, for: template), seen.insert(value).inserted else { continue }
        result.append(value)
    }
    return result
}

public func mergeDetectedCodes(
    preferred: [DetectedCardCode],
    decoded: [DetectedCardCode]
) -> [DetectedCardCode] {
    var seen = Set<String>()
    var result: [DetectedCardCode] = []
    for entry in preferred + decoded {
        let value = entry.payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidCardNumber(value, for: entry.template), seen.insert(value).inserted else { continue }
        result.append(DetectedCardCode(payload: value, template: entry.template))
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
        let title = AIPrompts.cardSideTitle(index: idx, totalCount: images.count)
        inputs.append(ZenImageInput(
            index: idx,
            title: title,
            pixelWidth: image.width,
            pixelHeight: image.height,
            jpegBase64: jpeg.base64EncodedString()
        ))
    }

    let systemPrompt = AIPrompts.zenSystemPrompt(
        AIPrompts.cardExtractionSystemPrompt,
        jsonFormatHint: """
        {
          "programName": "string or null",
          "memberName": "string or null",
          "cardNumber": "string or null",
          "expiryMonth": integer 1-12 or null,
          "expiryYear": 4-digit integer or null
        }
        """
    )

    let userPrompt = AIPrompts.cardExtractionClosingPrompt(
        sideCount: inputs.count,
        detectedBarcodes: detectedBarcodes
    )

    return try makeZenInferenceRequest(
        model: model,
        token: token,
        systemPrompt: systemPrompt,
        userText: userPrompt,
        images: inputs,
        imageDetail: .high,
        imageLabel: { "\($0.title):" },
        maxTokens: 1536,
        timeout: 45,
        preferJSON: true,
        jsonSchema: AIPrompts.cardExtractionSchema(useAnyOfNullability: true)
    )
}

public func parseZenCardExtraction(
    from text: String,
    detectedBarcodes: [String],
    detectedTemplate: CardTemplate? = nil
) -> ExtractedCardFields? {
    guard let jsonData = extractJSONObjectData(from: text),
          let payload = try? JSONDecoder().decode(ZenCardExtractionPayload.self, from: jsonData) else {
        return nil
    }

    let programName = sanitizedName(payload.programName)
    let memberName = sanitizedName(payload.memberName)
    let cardNumber = resolvedCardNumber(
        llmNumber: payload.cardNumber,
        detectedBarcodes: detectedBarcodes,
        detectedTemplate: detectedTemplate
    )
    let (expiryMonth, expiryYear) = resolvedExpiry(month: payload.expiryMonth, year: payload.expiryYear)

    return ExtractedCardFields(
        programName: programName,
        memberName: memberName,
        cardNumber: cardNumber,
        expiryMonth: expiryMonth,
        expiryYear: expiryYear,
        barcodeDetected: !detectedBarcodes.isEmpty,
        detectedTemplate: detectedTemplate
    )
}

private func symbologyPriority(_ symbology: VNBarcodeSymbology) -> Int {
    switch symbology {
    case .ean13: return 0
    case .code128: return 1
    case .ean8, .upce: return 2
    case .code39, .code93, .i2of5, .itf14, .codabar: return 3
    case .qr: return 4
    default: return 5
    }
}

private func sanitizedName(_ raw: String?) -> String? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
          !trimmed.isEmpty else { return nil }
    return trimmed.count <= 80 ? trimmed : String(trimmed.prefix(80)).trimmingCharacters(in: .whitespacesAndNewlines)
}

private func resolvedCardNumber(
    llmNumber: String?,
    detectedBarcodes: [String],
    detectedTemplate: CardTemplate?
) -> String? {
    let template = detectedTemplate ?? .barcode
    let primaryBarcode = detectedBarcodes.first { isValidCardNumber($0, for: template) }
    let trimmedLLM = llmNumber?.trimmingCharacters(in: .whitespacesAndNewlines)
    let validLLM = trimmedLLM.flatMap { isValidCardNumber($0, for: template) ? $0 : nil }

    if let primaryBarcode {
        if template == .qrCode {
            // Preserve exact machine-decoded QR payload without letting OCR reformat spaces/casing.
            return primaryBarcode
        }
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

private struct ZenCardExtractionPayload: Decodable {
    var programName: String?
    var memberName: String?
    var cardNumber: String?
    var expiryMonth: Int?
    var expiryYear: Int?
}
