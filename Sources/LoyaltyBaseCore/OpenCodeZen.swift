import CoreGraphics
import Foundation
import ImageIO

public enum ZenAPIFamily: String, Codable, Equatable, Sendable {
    case chatCompletions = "chat-completions"
    case responses = "responses"
    case messages = "messages"
    case generateContent = "generate-content"
}

public struct ZenModel: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var apiFamily: ZenAPIFamily
    public var inputPricePerMillion: Double?
    public var outputPricePerMillion: Double?
    public var lowReasoningEffort: String?

    public init(
        id: String,
        name: String,
        apiFamily: ZenAPIFamily,
        inputPricePerMillion: Double? = nil,
        outputPricePerMillion: Double? = nil,
        lowReasoningEffort: String? = nil
    ) {
        self.id = id
        self.name = name
        self.apiFamily = apiFamily
        self.inputPricePerMillion = inputPricePerMillion
        self.outputPricePerMillion = outputPricePerMillion
        self.lowReasoningEffort = lowReasoningEffort
    }

    public var displayLabel: String {
        if let input = inputPricePerMillion {
            return String(format: "%@ ($%.2f/M in)", name, input)
        }
        return name
    }
}

public struct ZenImageInput: Equatable, Sendable {
    public var index: Int
    public var title: String
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var jpegBase64: String

    public init(index: Int, title: String, pixelWidth: Int, pixelHeight: Int, jpegBase64: String) {
        self.index = index
        self.title = title
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.jpegBase64 = jpegBase64
    }
}

public struct ZenHTTPRequest: Equatable, Sendable {
    public var url: URL
    public var headers: [String: String]
    public var body: Data
    public var timeout: TimeInterval

    public init(url: URL, headers: [String: String], body: Data, timeout: TimeInterval) {
        self.url = url
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }
}

public struct ZenRankedCandidate: Equatable, Sendable {
    public var index: Int
    public var score: Int
    public var reason: String

    public init(index: Int, score: Int, reason: String) {
        self.index = index
        self.score = score
        self.reason = reason
    }
}

public enum ZenError: Error, Equatable, Sendable {
    case unauthorized
    case forbidden
    case rateLimited
    case httpError(Int, String? = nil)
    case networkError(String)
    case invalidResponse

    public var userSummary: String? {
        switch self {
        case .unauthorized, .forbidden:
            return Copy.aiUnauthorized
        case .rateLimited:
            return Copy.aiRateLimited
        case let .httpError(status, detail):
            if let detail, !detail.isEmpty {
                return "AI request failed (HTTP \(status): \(detail))."
            }
            return "AI request failed (HTTP \(status))."
        case let .networkError(detail):
            return detail.isEmpty ? nil : "AI request failed (\(detail))."
        case .invalidResponse:
            return nil
        }
    }
}

public enum ZenCatalog {
    public static let inferenceBaseURL = "https://opencode.ai/inference"
    public static let modelsURL = URL(string: "https://opencode.ai/inference/v1/models")!
    public static let defaultModelID = "claude-haiku-5-5"

    public static let fallbackModels: [ZenModel] = [
        ZenModel(id: "claude-haiku-5-5", name: "Claude Haiku 5.5", apiFamily: .messages, inputPricePerMillion: 0.10, outputPricePerMillion: 0.50),
        ZenModel(id: "gpt-6-luna", name: "GPT-6 Luna", apiFamily: .responses, inputPricePerMillion: 0.10, outputPricePerMillion: 0.50, lowReasoningEffort: "low"),
        ZenModel(id: "deepseek-v4.1-flash", name: "DeepSeek V4.1 Flash", apiFamily: .chatCompletions, inputPricePerMillion: 0.12, outputPricePerMillion: 0.48),
        ZenModel(id: "glm-5.3-flash", name: "GLM-5.3 Flash", apiFamily: .chatCompletions, inputPricePerMillion: 0.15, outputPricePerMillion: 0.50),
        ZenModel(id: "gpt-5.4-nano", name: "GPT-5.4 Nano", apiFamily: .responses, inputPricePerMillion: 0.20, outputPricePerMillion: 1.25, lowReasoningEffort: "low"),
        ZenModel(id: "gemini-3.5-flash-lite", name: "Gemini 3.5 Flash Lite", apiFamily: .generateContent, inputPricePerMillion: 0.30, outputPricePerMillion: 2.50),
        ZenModel(id: "gemini-3.8-flash", name: "Gemini 3.8 Flash", apiFamily: .generateContent, inputPricePerMillion: 0.75, outputPricePerMillion: 3.75),
        ZenModel(id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5", apiFamily: .messages, inputPricePerMillion: 2.00, outputPricePerMillion: 10.00),
    ]

    /// Parses OpenCode Zen's `/inference/v1/models` catalog, returning paid vision-capable chat models
    /// whose API family is supported by LoyaltyBase.
    public static func parseModels(from data: Data) -> [ZenModel] {
        guard let decoded = try? JSONDecoder().decode(ZenModelListResponse.self, from: data) else {
            return []
        }
        var models: [ZenModel] = []
        for entry in decoded.data {
            guard entry.type == nil || entry.type == "chat" else { continue }
            let inputModalities = Set(entry.modalities?.input ?? [])
            guard inputModalities.contains("image/jpeg") || inputModalities.contains("image/png") else {
                continue
            }
            // Free-tier models on OpenCode Zen return 403 for non-OpenCode clients.
            guard let inputPrice = entry.cost?.text?.input?.price, inputPrice > 0 else {
                continue
            }
            guard let family = resolveAPIFamily(entry: entry) else {
                continue
            }
            let lowEffort = preferredLowEffort(entry.capabilities?.reasoning?.effort)
            models.append(ZenModel(
                id: entry.id,
                name: entry.name ?? entry.id,
                apiFamily: family,
                inputPricePerMillion: inputPrice,
                outputPricePerMillion: entry.cost?.text?.output?.price,
                lowReasoningEffort: family == .responses ? lowEffort : nil
            ))
        }
        return models.sorted { lhs, rhs in
            let lp = lhs.inputPricePerMillion ?? .greatestFiniteMagnitude
            let rp = rhs.inputPricePerMillion ?? .greatestFiniteMagnitude
            if lp != rp { return lp < rp }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    public static func resolveModel(
        id: String,
        in catalog: [ZenModel],
        savedFamily: ZenAPIFamily? = nil,
        savedName: String? = nil,
        savedLowEffort: String? = nil
    ) -> ZenModel {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveID = trimmed.isEmpty ? defaultModelID : trimmed
        if let found = catalog.first(where: { $0.id == effectiveID }) {
            return found
        }
        if let fallback = fallbackModels.first(where: { $0.id == effectiveID }) {
            return fallback
        }
        let family = savedFamily ?? inferredAPIFamily(forModelID: effectiveID)
        let name = (savedName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? effectiveID
        return ZenModel(
            id: effectiveID,
            name: name,
            apiFamily: family,
            lowReasoningEffort: family == .responses ? savedLowEffort : nil
        )
    }

    public static func inferredAPIFamily(forModelID id: String) -> ZenAPIFamily {
        let lower = id.lowercased()
        if lower.hasPrefix("claude") {
            return .messages
        }
        if lower.hasPrefix("qwen") && !lower.contains("max") {
            return .messages
        }
        if lower.hasPrefix("gpt") || lower.hasPrefix("grok") || lower.hasPrefix("muse") {
            return .responses
        }
        if lower.hasPrefix("gemini") {
            return .generateContent
        }
        return .chatCompletions
    }

    private static func preferredLowEffort(_ efforts: [String]?) -> String? {
        guard let efforts, !efforts.isEmpty else { return nil }
        for preferred in ["low", "minimal", "none"] {
            if efforts.contains(preferred) {
                return preferred
            }
        }
        return nil
    }

    private static func resolveAPIFamily(entry: ZenModelEntry) -> ZenAPIFamily? {
        if let recommended = entry.recommendedAPI, let direct = ZenAPIFamily(rawValue: recommended) {
            return direct
        }
        guard let apis = entry.api else { return nil }
        if apis["messages"] != nil { return .messages }
        if apis["responses"] != nil { return .responses }
        if apis["chat-completions"] != nil { return .chatCompletions }
        if apis["generate-content"] != nil { return .generateContent }
        return nil
    }
}

public func makeVisionThumbnailJPEG(_ image: CGImage, maxDimension: Int = 288, quality: Double = 0.68) -> Data? {
    let sourceWidth = image.width
    let sourceHeight = image.height
    guard sourceWidth > 0, sourceHeight > 0 else { return nil }

    let limit = max(32, maxDimension)
    let longest = max(sourceWidth, sourceHeight)
    let targetWidth: Int
    let targetHeight: Int
    if longest > limit {
        let scale = Double(limit) / Double(longest)
        targetWidth = max(1, Int((Double(sourceWidth) * scale).rounded()))
        targetHeight = max(1, Int((Double(sourceHeight) * scale).rounded()))
    } else {
        targetWidth = sourceWidth
        targetHeight = sourceHeight
    }

    guard let context = CGContext(
        data: nil,
        width: targetWidth,
        height: targetHeight,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
    guard let resized = context.makeImage() else { return nil }

    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else {
        return nil
    }
    let clampedQuality = min(1.0, max(0.2, quality))
    let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: clampedQuality]
    CGImageDestinationAddImage(destination, resized, options as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return output as Data
}

public func makeCardPreviewThumbnailJPEG(
    _ image: CGImage,
    memberName: String = "Alex Lind",
    displayNumber: String = "4539 2218 0041",
    expiryDisplay: String? = "08/2028",
    cardTemplate: CardTemplate = .barcode,
    quality: Double = 0.72
) -> Data? {
    let name = memberName.trimmingCharacters(in: .whitespacesAndNewlines)
    let number = displayNumber.trimmingCharacters(in: .whitespacesAndNewlines)
    let face = CardFace(
        image: image,
        memberName: name.isEmpty ? "Alex Lind" : name,
        expiryDisplay: expiryDisplay,
        displayNumber: number.isEmpty ? "4539 2218 0041" : number,
        template: cardTemplate
    )
    // 4 px/mm produces an exact 300x189 preview with the real crop, scrim, and code region.
    let rendered = renderCard(face, pixelsPerMillimetre: 4)
    return makeVisionThumbnailJPEG(rendered, maxDimension: 360, quality: quality)
}

public func localImageQualityAdjustment(
    pixelWidth: Int,
    pixelHeight: Int,
    cardTemplate: CardTemplate = .barcode
) -> Int {
    guard pixelWidth > 0, pixelHeight > 0 else { return -15 }
    var adjustment = 0

    // Resolution quality for print card artwork region
    switch cardTemplate {
    case .barcode:
        if pixelWidth >= 600 && pixelHeight >= 350 {
            adjustment += 4
        } else if pixelWidth < 250 || pixelHeight < 160 {
            adjustment -= 10
        } else if pixelWidth < 400 || pixelHeight < 240 {
            adjustment -= 4
        }
    case .qrCode:
        if pixelWidth >= 450 && pixelHeight >= 450 {
            adjustment += 4
        } else if pixelWidth < 220 || pixelHeight < 220 {
            adjustment -= 10
        } else if pixelWidth < 340 || pixelHeight < 340 {
            adjustment -= 4
        }
    }

    // Aspect ratio match: ID-1 landscape (~1.586:1) for barcode vs ~0.95:1 square left panel for QR
    let aspect = Double(pixelWidth) / Double(pixelHeight)
    switch cardTemplate {
    case .barcode:
        if (1.25...2.10).contains(aspect) {
            adjustment += 3
        } else if aspect < 0.80 || aspect > 3.20 {
            adjustment -= 5
        }
    case .qrCode:
        if (0.75...1.45).contains(aspect) {
            adjustment += 3
        } else if aspect < 0.55 || aspect > 2.40 {
            adjustment -= 5
        }
    }

    return adjustment
}

public func combineVisualAndLocalScores(
    _ ranked: [ZenRankedCandidate],
    candidates: [ZenImageInput],
    cardTemplate: CardTemplate = .barcode
) -> [ZenRankedCandidate] {
    let byIndex = Dictionary(uniqueKeysWithValues: candidates.map { ($0.index, $0) })
    let adjusted = ranked.map { item -> ZenRankedCandidate in
        guard let candidate = byIndex[item.index] else { return item }
        let delta = localImageQualityAdjustment(
            pixelWidth: candidate.pixelWidth,
            pixelHeight: candidate.pixelHeight,
            cardTemplate: cardTemplate
        )
        // Only grant positive print-quality bonuses to on-brand candidates.
        let appliedDelta = (item.score < 40 && delta > 0) ? 0 : delta
        let finalScore = min(100, max(0, item.score + appliedDelta))
        return ZenRankedCandidate(index: item.index, score: finalScore, reason: item.reason)
    }
    return adjusted.sorted { lhs, rhs in
        if lhs.score != rhs.score { return lhs.score > rhs.score }
        return lhs.index < rhs.index
    }
}

public func makeZenQueryPlanRequest(programName: String, model: ZenModel, token: String) throws -> ZenHTTPRequest {
    let systemPrompt = AIPrompts.zenSystemPrompt(
        AIPrompts.queryPlanSystemPrompt,
        jsonFormatHint: #"{"queries":["query 1","query 2"]}"#
    )
    return try makeZenInferenceRequest(
        model: model,
        token: token,
        systemPrompt: systemPrompt,
        userText: AIPrompts.queryPlanUserPrompt(programName: programName),
        images: [],
        maxTokens: 1024,
        timeout: 25,
        preferJSON: true,
        jsonSchema: AIPrompts.queryPlanSchema(includeArrayBounds: false)
    )
}

public func makeZenVisualRankRequest(
    programName: String,
    candidates: [ZenImageInput],
    cardTemplate: CardTemplate = .barcode,
    model: ZenModel,
    token: String
) throws -> ZenHTTPRequest {
    let systemPrompt = AIPrompts.zenSystemPrompt(
        AIPrompts.visualRankSystemPrompt(for: cardTemplate),
        jsonFormatHint: #"{"ranked":[{"index":0,"reason":"Crisp official card front","brand":36,"clean":30,"fit":22}]}"#
    )
    let userPrompt = AIPrompts.visualRankClosingPrompt(
        programName: programName,
        candidateCount: candidates.count
    )

    return try makeZenInferenceRequest(
        model: model,
        token: token,
        systemPrompt: systemPrompt,
        userText: userPrompt,
        images: candidates,
        imageDetail: .low,
        imageLabel: AIPrompts.visualRankCandidateLabel,
        maxTokens: 4096,
        timeout: 60,
        preferJSON: true,
        jsonSchema: AIPrompts.visualRankSchema()
    )
}

public func extractZenResponseText(apiFamily: ZenAPIFamily, status: Int, body: Data) -> Result<String, ZenError> {
    if status == 401 { return .failure(.unauthorized) }
    if status == 403 { return .failure(.forbidden) }
    if status == 429 { return .failure(.rateLimited) }
    guard (200...299).contains(status) else {
        return .failure(.httpError(status, extractErrorDetail(from: body)))
    }

    guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
        return .failure(.invalidResponse)
    }

    let extracted: String?
    switch apiFamily {
    case .chatCompletions:
        extracted = extractChatCompletionsText(json)
    case .responses:
        extracted = extractResponsesText(json)
    case .messages:
        extracted = extractAnthropicMessagesText(json)
    case .generateContent:
        extracted = extractGeminiText(json)
    }

    guard let text = extracted?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
        return .failure(.invalidResponse)
    }
    return .success(text)
}

public func parseZenQueryPlan(from text: String, fallbackProgramName: String) -> [String] {
    let trimmedProgram = fallbackProgramName.trimmingCharacters(in: .whitespacesAndNewlines)
    let fallback = trimmedProgram + " loyalty card"
    let programTokens = queryTokens(in: trimmedProgram)

    for candidateData in extractJSONCandidateDatas(from: text) {
        guard let object = try? JSONSerialization.jsonObject(with: candidateData) else { continue }
        let rawList: [String]?
        if let dict = object as? [String: Any], let arr = dict["queries"] as? [Any] {
            rawList = arr.compactMap { $0 as? String }
        } else if let arr = object as? [Any] {
            rawList = arr.compactMap { $0 as? String }
        } else {
            rawList = nil
        }
        guard let rawList else { continue }

        var seen = Set<String>()
        var exactMatches: [String] = []
        var partialMatches: [String] = []
        for raw in rawList {
            let cleaned = raw
                .replacingOccurrences(of: "\"", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, cleaned.count <= 120 else { continue }
            let key = cleaned.lowercased()
            guard seen.insert(key).inserted else { continue }

            let qTokens = queryTokens(in: cleaned)
            if queryContainsExactSequence(programTokens, in: qTokens) {
                exactMatches.append(cleaned)
            } else if programTokens.count > 1, programTokens.contains(where: { qTokens.contains($0) }) {
                // Multi-word program: keep partial brand match only after exact full-name queries.
                partialMatches.append(cleaned)
            }
            // Single-word translations/respellings (e.g. "beaver" for "bever") are dropped.
        }
        let ordered = Array((exactMatches + partialMatches).prefix(3))
        if !ordered.isEmpty {
            return ordered
        }
    }
    return [fallback]
}

private func queryTokens(in text: String) -> [String] {
    text.lowercased()
        .components(separatedBy: CharacterSet.alphanumerics.inverted)
        .filter { !$0.isEmpty }
}

private func queryContainsExactSequence(_ needle: [String], in haystack: [String]) -> Bool {
    guard !needle.isEmpty, haystack.count >= needle.count else { return false }
    if needle.count == 1 {
        return haystack.contains(needle[0])
    }
    for start in 0...(haystack.count - needle.count) {
        if (0..<needle.count).allSatisfy({ haystack[start + $0] == needle[$0] }) {
            return true
        }
    }
    return false
}

public func parseZenVisualRanking(from text: String, candidateCount: Int) -> [ZenRankedCandidate]? {
    guard candidateCount > 0 else { return nil }

    for candidateData in extractJSONCandidateDatas(from: text) {
        guard let json = try? JSONSerialization.jsonObject(with: candidateData) else { continue }
        let rawItems: [[String: Any]]?
        if let dict = json as? [String: Any] {
            rawItems = (dict["ranked"] as? [[String: Any]])
                ?? (dict["rankings"] as? [[String: Any]])
                ?? (dict["results"] as? [[String: Any]])
                ?? (dict["candidates"] as? [[String: Any]])
        } else if let array = json as? [[String: Any]] {
            rawItems = array
        } else {
            rawItems = nil
        }
        if let rawItems, let parsed = parseRankedItems(rawItems, candidateCount: candidateCount) {
            return parsed
        }
    }

    // Salvage complete candidate objects if the model hit a token limit mid-JSON.
    let salvaged = salvageTruncatedRankingItems(from: text)
    return parseRankedItems(salvaged, candidateCount: candidateCount)
}

// MARK: - Private Builders & Extractors

func makeZenInferenceRequest(
    model: ZenModel,
    token: String,
    systemPrompt: String,
    userText: String,
    images: [ZenImageInput],
    imageDetail: AIImageDetail = .high,
    imageLabel: (ZenImageInput) -> String = { item in
        let clean = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "Image \(item.index):" : "\(clean):"
    },
    maxTokens: Int,
    timeout: TimeInterval,
    preferJSON: Bool = false,
    jsonSchema: AIStructuredSchema? = nil
) throws -> ZenHTTPRequest {
    let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
    var headers: [String: String] = [
        "Authorization": "Bearer \(trimmedToken)",
        "Content-Type": "application/json",
        "Accept": "application/json",
    ]

    let url: URL
    var payload: [String: Any]

    switch model.apiFamily {
    case .chatCompletions:
        url = URL(string: "\(ZenCatalog.inferenceBaseURL)/openai/v1/chat/completions")!
        // Place labeled images before the concluding task text (recommended for multimodal models).
        var userContent: [[String: Any]] = []
        for image in images {
            userContent.append(["type": "text", "text": imageLabel(image)])
            userContent.append([
                "type": "image_url",
                "image_url": [
                    "url": "data:image/jpeg;base64,\(image.jpegBase64)",
                    "detail": imageDetail.rawValue,
                ],
            ])
        }
        userContent.append(["type": "text", "text": userText])
        let userMessageContent: Any = images.isEmpty ? userText : userContent
        payload = [
            "model": model.id,
            "max_tokens": maxTokens,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userMessageContent],
            ],
        ]
        if let jsonSchema {
            payload["response_format"] = [
                "type": "json_schema",
                "json_schema": [
                    "name": jsonSchema.name,
                    "strict": true,
                    "schema": jsonSchema.schema,
                ],
            ]
        } else if preferJSON {
            payload["response_format"] = ["type": "json_object"]
        }

    case .responses:
        url = URL(string: "\(ZenCatalog.inferenceBaseURL)/openai/v1/responses")!
        var content: [[String: Any]] = []
        for image in images {
            content.append(["type": "input_text", "text": imageLabel(image)])
            content.append([
                "type": "input_image",
                "image_url": "data:image/jpeg;base64,\(image.jpegBase64)",
                "detail": imageDetail.rawValue,
            ])
        }
        content.append(["type": "input_text", "text": userText])
        payload = [
            "model": model.id,
            "instructions": systemPrompt,
            "max_output_tokens": maxTokens,
            "input": [
                ["role": "user", "content": content],
            ],
        ]
        if let effort = model.lowReasoningEffort {
            payload["reasoning"] = ["effort": effort]
        }
        if let jsonSchema {
            payload["text"] = [
                "format": [
                    "type": "json_schema",
                    "name": jsonSchema.name,
                    "strict": true,
                    "schema": jsonSchema.schema,
                ],
            ]
        }

    case .messages:
        url = URL(string: "\(ZenCatalog.inferenceBaseURL)/anthropic/v1/messages")!
        headers["anthropic-version"] = "2023-06-01"
        var content: [[String: Any]] = []
        for image in images {
            content.append(["type": "text", "text": imageLabel(image)])
            content.append([
                "type": "image",
                "source": [
                    "type": "base64",
                    "media_type": "image/jpeg",
                    "data": image.jpegBase64,
                ],
            ])
        }
        content.append(["type": "text", "text": userText])
        let userMessageContent: Any = images.isEmpty ? userText : content
        payload = [
            "model": model.id,
            "max_tokens": maxTokens,
            "system": systemPrompt,
            "messages": [
                ["role": "user", "content": userMessageContent],
            ],
        ]
        if let jsonSchema {
            payload["output_config"] = [
                "format": [
                    "type": "json_schema",
                    "schema": jsonSchema.schema,
                ],
            ]
        }

    case .generateContent:
        let encodedID = model.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? model.id
        url = URL(string: "\(ZenCatalog.inferenceBaseURL)/google/v1beta/models/\(encodedID):generateContent")!
        var parts: [[String: Any]] = []
        for image in images {
            parts.append(["text": imageLabel(image)])
            parts.append([
                "inlineData": [
                    "mimeType": "image/jpeg",
                    "data": image.jpegBase64,
                ],
            ])
        }
        parts.append(["text": userText])
        var generationConfig: [String: Any] = ["maxOutputTokens": maxTokens]
        if let jsonSchema {
            generationConfig["responseMimeType"] = "application/json"
            generationConfig["responseJsonSchema"] = jsonSchema.schema
        } else if preferJSON {
            generationConfig["responseMimeType"] = "application/json"
        }
        payload = [
            "systemInstruction": ["parts": [["text": systemPrompt]]],
            "contents": [
                ["role": "user", "parts": parts],
            ],
            "generationConfig": generationConfig,
        ]
    }

    let body = try JSONSerialization.data(withJSONObject: payload)
    return ZenHTTPRequest(url: url, headers: headers, body: body, timeout: timeout)
}

private func extractErrorDetail(from body: Data) -> String? {
    guard !body.isEmpty else { return nil }
    if let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
        if let err = json["error"] as? [String: Any], let msg = err["message"] as? String {
            return conciseError(msg)
        }
        if let msg = json["error"] as? String {
            return conciseError(msg)
        }
        if let msg = json["message"] as? String {
            return conciseError(msg)
        }
    }
    if let raw = String(data: body, encoding: .utf8) {
        return conciseError(raw)
    }
    return nil
}

private func conciseError(_ raw: String) -> String? {
    let cleaned = raw
        .replacingOccurrences(of: "\n", with: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleaned.isEmpty else { return nil }
    return cleaned.count <= 100 ? cleaned : String(cleaned.prefix(97)) + "…"
}

private func extractChatCompletionsText(_ json: [String: Any]) -> String? {
    guard let choices = json["choices"] as? [[String: Any]],
          let message = choices.first?["message"] as? [String: Any] else { return nil }
    if let text = message["content"] as? String {
        return text
    }
    if let parts = message["content"] as? [[String: Any]] {
        let joined = parts.compactMap { part -> String? in
            if let type = part["type"] as? String, type != "text" && type != "output_text" {
                return nil
            }
            return part["text"] as? String
        }.joined(separator: "\n")
        return joined.isEmpty ? nil : joined
    }
    return nil
}

private func extractResponsesText(_ json: [String: Any]) -> String? {
    if let outputText = json["output_text"] as? String, !outputText.isEmpty {
        return outputText
    }
    guard let output = json["output"] as? [[String: Any]] else { return nil }
    var chunks: [String] = []
    for item in output {
        if let type = item["type"] as? String, type == "reasoning" {
            continue
        }
        if let content = item["content"] as? [[String: Any]] {
            for part in content {
                if let type = part["type"] as? String, type != "output_text" && type != "text" {
                    continue
                }
                if let text = part["text"] as? String {
                    chunks.append(text)
                }
            }
        }
    }
    return chunks.isEmpty ? nil : chunks.joined(separator: "\n")
}

private func extractAnthropicMessagesText(_ json: [String: Any]) -> String? {
    guard let content = json["content"] as? [[String: Any]] else { return nil }
    let chunks = content.compactMap { part -> String? in
        guard (part["type"] as? String) == "text" else { return nil }
        return part["text"] as? String
    }
    return chunks.isEmpty ? nil : chunks.joined(separator: "\n")
}

private func extractGeminiText(_ json: [String: Any]) -> String? {
    guard let candidates = json["candidates"] as? [[String: Any]],
          let content = candidates.first?["content"] as? [String: Any],
          let parts = content["parts"] as? [[String: Any]] else { return nil }
    let chunks = parts.compactMap { part -> String? in
        if (part["thought"] as? Bool) == true { return nil }
        return part["text"] as? String
    }
    return chunks.isEmpty ? nil : chunks.joined(separator: "\n")
}

private func parseRankedItems(_ items: [[String: Any]], candidateCount: Int) -> [ZenRankedCandidate]? {
    var seen = Set<Int>()
    var ranked: [ZenRankedCandidate] = []
    for (position, item) in items.enumerated() {
        let rawIndex = item["index"] ?? item["candidate"] ?? item["candidate_index"] ?? item["id"]
        guard let index = parseFlexibleInt(rawIndex),
              (0..<candidateCount).contains(index),
              seen.insert(index).inserted else {
            continue
        }
        let score: Int
        if let subScore = parseSubScores(item) {
            score = subScore
        } else if let parsedScore = parseFlexibleScore(item["score"] ?? item["rating"]) {
            score = parsedScore
        } else {
            score = max(0, 100 - position * 5)
        }
        let rawReason = (item["reason"] as? String)
            ?? (item["rationale"] as? String)
            ?? (item["explanation"] as? String)
            ?? (item["note"] as? String)
            ?? ""
        let reason = rawReason.trimmingCharacters(in: .whitespacesAndNewlines)
        ranked.append(ZenRankedCandidate(index: index, score: score, reason: reason))
    }
    guard !ranked.isEmpty else { return nil }
    return ranked.sorted { lhs, rhs in
        if lhs.score != rhs.score { return lhs.score > rhs.score }
        return lhs.index < rhs.index
    }
}

private func parseSubScores(_ item: [String: Any]) -> Int? {
    guard let rawBrand = parseFlexibleInt(item["brand"]),
          let rawClean = parseFlexibleInt(item["clean"]),
          let rawFit = parseFlexibleInt(item["fit"]) else {
        return nil
    }
    let brand = min(40, max(0, rawBrand))
    let clean = min(35, max(0, rawClean))
    let fit = min(25, max(0, rawFit))
    let total = brand + clean + fit
    // Prevent a clean off-brand/blank image from outranking a genuine brand card.
    if brand < 20 {
        return min(total, brand)
    }
    return total
}

private func parseFlexibleInt(_ value: Any?) -> Int? {
    switch value {
    case let intVal as Int:
        return intVal
    case let num as NSNumber:
        return num.intValue
    case let str as String:
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        if let i = Int(trimmed) { return i }
        if let d = Double(trimmed) { return Int(d.rounded()) }
        return nil
    default:
        return nil
    }
}

private func parseFlexibleScore(_ value: Any?) -> Int? {
    let doubleVal: Double?
    switch value {
    case let intVal as Int:
        return min(100, max(0, intVal))
    case let num as NSNumber:
        doubleVal = num.doubleValue
    case let str as String:
        doubleVal = Double(str.trimmingCharacters(in: .whitespacesAndNewlines))
    default:
        doubleVal = nil
    }
    guard let doubleVal, doubleVal.isFinite else { return nil }
    let scaled = (doubleVal > 0 && doubleVal <= 1.0) ? doubleVal * 100.0 : doubleVal
    return min(100, max(0, Int(scaled.rounded())))
}

private func salvageTruncatedRankingItems(from text: String) -> [[String: Any]] {
    var results: [[String: Any]] = []
    let chars = Array(text)
    var index = 0
    while index < chars.count {
        if chars[index] == "{" {
            if let end = findMatchingBrace(in: chars, start: index) {
                let slice = String(chars[index...end])
                if let data = slice.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   obj["index"] != nil || obj["candidate"] != nil || obj["candidate_index"] != nil {
                    results.append(obj)
                }
                index = end + 1
                continue
            }
        }
        index += 1
    }
    return results
}

func extractJSONObjectData(from text: String) -> Data? {
    for data in extractJSONCandidateDatas(from: text) {
        if (try? JSONSerialization.jsonObject(with: data)) is [String: Any] {
            return data
        }
    }
    return nil
}

func extractJSONCandidateDatas(from text: String) -> [Data] {
    var results: [Data] = []
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

    // 1. Direct parse
    if let direct = trimmed.data(using: .utf8),
       (try? JSONSerialization.jsonObject(with: direct)) != nil {
        results.append(direct)
        return results
    }

    // 2. Markdown code fences (```json ... ``` or ``` ... ```)
    if trimmed.contains("```") {
        let segments = trimmed.components(separatedBy: "```")
        for idx in stride(from: 1, to: segments.count, by: 2) {
            var block = segments[idx].trimmingCharacters(in: .whitespacesAndNewlines)
            if let newline = block.firstIndex(of: "\n") {
                let firstLine = block[..<newline].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if firstLine == "json" || firstLine == "javascript" {
                    block = String(block[block.index(after: newline)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            if let data = block.data(using: .utf8),
               (try? JSONSerialization.jsonObject(with: data)) != nil {
                results.append(data)
            }
        }
    }

    // 3. Balanced top-level {...} or [...] spans (preferring later blocks first)
    let chars = Array(trimmed)
    var balanced: [Data] = []
    var i = 0
    while i < chars.count {
        if chars[i] == "{" || chars[i] == "[" {
            if let end = findMatchingDelimiter(in: chars, start: i) {
                let slice = String(chars[i...end])
                if let data = slice.data(using: .utf8),
                   (try? JSONSerialization.jsonObject(with: data)) != nil {
                    balanced.append(data)
                }
                i = end + 1
                continue
            }
        }
        i += 1
    }
    results.append(contentsOf: balanced.reversed())
    return results
}

private func findMatchingBrace(in chars: [Character], start: Int) -> Int? {
    guard start < chars.count, chars[start] == "{" else { return nil }
    return findMatchingDelimiter(in: chars, start: start)
}

private func findMatchingDelimiter(in chars: [Character], start: Int) -> Int? {
    guard start < chars.count else { return nil }
    let open = chars[start]
    let close: Character = (open == "{") ? "}" : "]"
    var depth = 0
    var inString = false
    var escaped = false
    for idx in start..<chars.count {
        let ch = chars[idx]
        if inString {
            if escaped {
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "\"" {
                inString = false
            }
            continue
        }
        if ch == "\"" {
            inString = true
        } else if ch == open {
            depth += 1
        } else if ch == close {
            depth -= 1
            if depth == 0 {
                return idx
            }
        }
    }
    return nil
}

private struct ZenModelListResponse: Decodable {
    var data: [ZenModelEntry]
}

private struct ZenModelEntry: Decodable {
    var id: String
    var name: String?
    var type: String?
    var modalities: ZenModalities?
    var capabilities: ZenCapabilities?
    var cost: ZenCost?
    var api: [String: ZenAPIEntry]?
    var recommendedAPI: String?

    enum CodingKeys: String, CodingKey {
        case id, name, type, modalities, capabilities, cost, api
        case recommendedAPI = "recommended_api"
    }
}

private struct ZenCapabilities: Decodable {
    var reasoning: ZenReasoningCapability?
}

private struct ZenReasoningCapability: Decodable {
    var effort: [String]?
}

private struct ZenModalities: Decodable {
    var input: [String]?
}

private struct ZenCost: Decodable {
    var text: ZenTextCost?
}

private struct ZenTextCost: Decodable {
    var input: ZenPriceEntry?
    var output: ZenPriceEntry?
}

private struct ZenPriceEntry: Decodable {
    var price: Double?
}

private struct ZenAPIEntry: Decodable {}
