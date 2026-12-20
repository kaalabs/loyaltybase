import CoreGraphics
import Foundation

public struct GeminiModel: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var subtitle: String

    public init(id: String, name: String, subtitle: String) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
    }

    public var displayLabel: String {
        subtitle.isEmpty ? name : "\(name) — \(subtitle)"
    }
}

public struct GeminiAPIKeyResolution: Equatable, Sendable {
    public var key: String
    public var source: String

    public init(key: String, source: String) {
        self.key = key
        self.source = source
    }
}

/// Resolves the active Gemini API key, preferring a Keychain-stored key and falling back to
/// `GEMINI_AI_API_KEY` or `GEMINI_API_KEY` in the process environment.
public func resolveGeminiAPIKey(
    keychainToken: String?,
    environment: [String: String] = ProcessInfo.processInfo.environment
) -> GeminiAPIKeyResolution? {
    if let stored = keychainToken?.trimmingCharacters(in: .whitespacesAndNewlines), !stored.isEmpty {
        return GeminiAPIKeyResolution(key: stored, source: "Keychain")
    }
    for envName in ["GEMINI_AI_API_KEY", "GEMINI_API_KEY"] {
        if let value = environment[envName]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
            return GeminiAPIKeyResolution(key: value, source: envName)
        }
    }
    return nil
}

public enum GeminiCatalog {
    public static let interactionsURL = URL(string: "https://generativelanguage.googleapis.com/v1beta/interactions")!
    public static let decisionsURL = URL(string: "https://generativelanguage.googleapis.com/v1beta/decisions")!
    public static let interactionsAPIRevision = "2026-05-20"

    public static let defaultVisionModelID = "gemini-4-hydrogen"
    public static let defaultImageModelID = "gemini-nano-banana-3"
    public static let decisionModelID = "gemini-decision-2"

    public static let deprecatedVisionModelMigrations: [String: String] = [
        "gemini-4-argon": "gemini-4-carbon",
        "gemini-3.7-flash": "gemini-4-hydrogen",
        "gemini-3.5-flash": "gemini-4-hydrogen",
        "gemini-3-pro-preview": "gemini-4-neon",
        "gemini-2.5-pro": "gemini-4-neon",
        "gemini-2.5-flash": "gemini-4-hydrogen",
        "gemini-2.5-flash-lite": "gemini-3.5-flash-lite",
        "gemini-2.0-flash": "gemini-4-hydrogen",
        "gemini-2.0-flash-lite": "gemini-3.5-flash-lite",
        "gemini-1.5-pro": "gemini-4-hydrogen",
        "gemini-1.5-flash": "gemini-4-hydrogen",
    ]

    public static let legacyImageModelIDs: Set<String> = [
        "gemini-3.1-flash-image",
        "gemini-3.1-flash-image-preview",
        "gemini-2.5-flash-image",
        "gemini-2.5-flash-image-preview",
    ]

    public static let visionModels: [GeminiModel] = [
        GeminiModel(id: "gemini-4-hydrogen", name: "Gemini 4 Hydrogen", subtitle: "Fast, balanced"),
        GeminiModel(id: "gemini-3.5-flash-lite", name: "Gemini 3.5 Flash-Lite", subtitle: "Fastest, lowest cost"),
        GeminiModel(id: "gemini-4-neon", name: "Gemini 4 Neon", subtitle: "Frontier intelligence"),
        GeminiModel(id: "gemini-4-carbon", name: "Gemini 4 Carbon", subtitle: "Strongest reasoning"),
    ]

    public static let imageModels: [GeminiModel] = [
        GeminiModel(id: "gemini-nano-banana-3", name: "Nano Banana 3", subtitle: "Default, precision editing"),
        GeminiModel(id: "gemini-nano-banana-2.1", name: "Nano Banana 2.1", subtitle: "High efficiency, web & image search"),
        GeminiModel(id: "gemini-3-pro-image", name: "Nano Banana Pro", subtitle: "High quality"),
        GeminiModel(id: "gemini-3.1-flash-lite-image", name: "Nano Banana 2 Lite", subtitle: "Ultra-fast"),
    ]

    public static func resolveVisionModel(id: String) -> GeminiModel {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let effectiveID: String
        if trimmed.isEmpty {
            effectiveID = defaultVisionModelID
        } else if let migrated = deprecatedVisionModelMigrations[lower] {
            effectiveID = migrated
        } else if lower.hasPrefix("gemini-2.5-") || lower.hasPrefix("gemini-2.0-") || lower.hasPrefix("gemini-1.5-") {
            effectiveID = defaultVisionModelID
        } else {
            effectiveID = trimmed
        }
        if let match = visionModels.first(where: { $0.id == effectiveID }) {
            return match
        }
        return GeminiModel(id: effectiveID, name: effectiveID, subtitle: "")
    }

    public static func resolveImageModel(id: String) -> GeminiModel {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let effectiveID = (trimmed.isEmpty
            || legacyImageModelIDs.contains(lower)
            || lower.hasPrefix("imagen-"))
            ? defaultImageModelID
            : trimmed
        if let match = imageModels.first(where: { $0.id == effectiveID }) {
            return match
        }
        return GeminiModel(id: effectiveID, name: effectiveID, subtitle: "")
    }
}

public struct GeminiHTTPRequest: Equatable, Sendable {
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

public struct GeminiGroundingSource: Equatable, Sendable {
    public var title: String
    public var url: URL

    public init(title: String, url: URL) {
        self.title = title
        self.url = url
    }
}

public struct GeminiGroundingMetadata: Equatable, Sendable {
    public var searchQueries: [String]
    public var searchSuggestionsHTML: String?
    public var citations: [GeminiGroundingSource]

    public init(
        searchQueries: [String] = [],
        searchSuggestionsHTML: String? = nil,
        citations: [GeminiGroundingSource] = []
    ) {
        self.searchQueries = searchQueries
        self.searchSuggestionsHTML = searchSuggestionsHTML
        self.citations = citations
    }

    public var isEmpty: Bool {
        searchQueries.isEmpty && (searchSuggestionsHTML?.isEmpty ?? true) && citations.isEmpty
    }
}

public struct GeminiArtworkReference: Equatable, Sendable {
    public var title: String
    public var jpegBase64: String

    public init(title: String, jpegBase64: String) {
        self.title = title
        self.jpegBase64 = jpegBase64
    }
}

public func makeGeminiArtworkReference(title: String, image: CGImage) -> GeminiArtworkReference? {
    guard let jpeg = makeVisionThumbnailJPEG(image, maxDimension: 768, quality: 0.82) else {
        return nil
    }
    return GeminiArtworkReference(title: title, jpegBase64: jpeg.base64EncodedString())
}

public struct GeminiBrandStyleBrief: Equatable, Sendable {
    public var foundOnWeb: Bool
    public var colors: [String]
    public var typography: String
    public var logoDescription: String
    public var designCues: String
    public var grounding: GeminiGroundingMetadata

    public init(
        foundOnWeb: Bool = true,
        colors: [String] = [],
        typography: String = "",
        logoDescription: String = "",
        designCues: String = "",
        grounding: GeminiGroundingMetadata = GeminiGroundingMetadata()
    ) {
        self.foundOnWeb = foundOnWeb
        self.colors = colors
        self.typography = typography
        self.logoDescription = logoDescription
        self.designCues = designCues
        self.grounding = grounding
    }

    public var isEmpty: Bool {
        colors.isEmpty
            && typography.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && logoDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && designCues.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var promptSummary: String {
        var lines: [String] = []
        if !colors.isEmpty {
            lines.append("- Signature brand colors: \(colors.joined(separator: ", "))")
        }
        let typo = typography.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typo.isEmpty {
            lines.append("- Typography & wordmark style: \(typo)")
        }
        let logo = logoDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if !logo.isEmpty {
            lines.append("- Recognizable logo / emblem: \(logo)")
        }
        let cues = designCues.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cues.isEmpty {
            lines.append("- Familiar card & brand design cues: \(cues)")
        }
        return lines.joined(separator: "\n")
    }
}

public struct GeminiGeneratedImage: Equatable, Sendable {
    public var data: Data
    public var mimeType: String
    public var grounding: GeminiGroundingMetadata

    public init(data: Data, mimeType: String, grounding: GeminiGroundingMetadata = GeminiGroundingMetadata()) {
        self.data = data
        self.mimeType = mimeType
        self.grounding = grounding
    }
}

public func geminiImageModelSupportsGoogleSearch(_ modelID: String) -> Bool {
    geminiImageGroundingTools(forModelID: modelID) != nil
}

func geminiImageGroundingTools(forModelID modelID: String) -> [[String: Any]]? {
    let lower = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let effective = lower.isEmpty ? GeminiCatalog.defaultImageModelID : lower
    if effective.contains("nano-banana-3")
        || effective.contains("nano-banana-2.1")
        || (effective.contains("3.1-flash-image") && !effective.contains("lite")) {
        return [["type": "google_search", "search_types": ["web_search", "image_search"]]]
    }
    if effective.contains("3-pro-image") {
        return [["type": "google_search"]]
    }
    return nil
}

func geminiImageResponseFormat(
    aspectRatio: String,
    imageSize: String = "1K",
    modelID: String
) -> [String: Any] {
    var format: [String: Any] = [
        "type": "image",
        "aspect_ratio": aspectRatio,
        "image_size": imageSize,
    ]
    let lower = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let effective = lower.isEmpty ? GeminiCatalog.defaultImageModelID : lower
    if effective.contains("nano-banana-3") {
        format["background"] = "opaque"
        format["mime_type"] = "image/png"
    }
    return format
}

public enum GeminiError: Error, Equatable, Sendable {
    case unauthorized
    case forbidden
    case rateLimited
    case httpError(Int, String? = nil)
    case networkError(String)
    case invalidResponse
    case noImageReturned

    public var userSummary: String? {
        switch self {
        case .unauthorized, .forbidden:
            return Copy.geminiUnauthorized
        case .rateLimited:
            return Copy.geminiRateLimited
        case let .httpError(status, detail):
            if let detail, !detail.isEmpty {
                return "Gemini request failed (HTTP \(status): \(detail))."
            }
            return "Gemini request failed (HTTP \(status))."
        case let .networkError(detail):
            return detail.isEmpty ? nil : "Gemini request failed (\(detail))."
        case .invalidResponse:
            return nil
        case .noImageReturned:
            return Copy.geminiNoImageReturned
        }
    }
}

// MARK: - Interactions API Request Builders

public struct GeminiWebImageSearchOutput: Equatable, Sendable {
    public var imageCandidates: [ImageSearchResult]
    public var sourcePages: [GeminiGroundingSource]
    public var grounding: GeminiGroundingMetadata

    public init(
        imageCandidates: [ImageSearchResult] = [],
        sourcePages: [GeminiGroundingSource] = [],
        grounding: GeminiGroundingMetadata = GeminiGroundingMetadata()
    ) {
        self.imageCandidates = imageCandidates
        self.sourcePages = sourcePages
        self.grounding = grounding
    }
}

enum GeminiThinkingTask {
    case webImageSearch
    case visualRank(candidateCount: Int)
    case cardExtraction
    case brandStyleBrief
}

func geminiThinkingLevel(forModelID modelID: String, task: GeminiThinkingTask) -> String? {
    let lower = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let effective = lower.isEmpty ? GeminiCatalog.defaultVisionModelID : lower

    // Flash-Lite / 3.0 Flash models support "minimal" thinking for low-latency structured tasks.
    if effective.contains("flash-lite") || effective.hasPrefix("gemini-3-flash") || effective.hasPrefix("gemini-3.6-flash") {
        switch task {
        case .webImageSearch, .cardExtraction, .brandStyleBrief:
            return "minimal"
        case .visualRank:
            return "low"
        }
    }

    // Gemini 4 models and Gemini 3.8 Flash support low / medium / high (not minimal).
    if effective.hasPrefix("gemini-4") || effective.hasPrefix("gemini-3.8") {
        switch task {
        case .webImageSearch, .cardExtraction, .brandStyleBrief:
            return "low"
        case let .visualRank(candidateCount):
            return candidateCount > 12 ? "medium" : "low"
        }
    }

    return nil
}

/// Builds a Google-Search-grounded Gemini Interactions request that discovers authentic loyalty
/// card graphics, brand logos, and official brand/Wikimedia web pages for `programName`.
public func makeGeminiWebImageSearchRequest(
    programName: String,
    cardTemplate: CardTemplate = .barcode,
    modelID: String = GeminiCatalog.defaultVisionModelID,
    apiKey: String
) throws -> GeminiHTTPRequest {
    let trimmed = programName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw GeminiError.invalidResponse }

    let structured = AIPrompts.webImageSearchSchema()
    return try makeGeminiInteractionRequest(
        modelID: modelID,
        apiKey: apiKey,
        systemInstruction: AIPrompts.webImageSearchSystemPrompt(for: cardTemplate),
        input: AIPrompts.webImageSearchUserPrompt(programName: trimmed),
        tools: [["type": "google_search"]],
        responseFormat: [
            "type": "text",
            "mime_type": "application/json",
            "schema": structured.schema,
        ],
        thinkingLevel: geminiThinkingLevel(forModelID: modelID, task: .webImageSearch),
        maxOutputTokens: nil,
        timeout: 35
    )
}

/// Parses a Google-Search-grounded Gemini image discovery response into direct raster image
/// candidates, verified source pages for HTML image extraction, and grounding metadata.
public func extractGeminiWebImageSearch(
    status: Int,
    body: Data,
    programName: String
) -> Result<GeminiWebImageSearchOutput, GeminiError> {
    switch extractGeminiInteractionTextWithGrounding(status: status, body: body) {
    case let .failure(error):
        return .failure(error)
    case let .success((text, grounding)):
        var directImages: [ImageSearchResult] = []
        var seenImageURLs = Set<URL>()
        var pages: [GeminiGroundingSource] = []
        var seenPageURLs = Set<URL>()

        func appendPage(title: String, rawURL: String) {
            let cleanedURL = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: cleanedURL),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  let host = url.host,
                  !host.isEmpty else { return }
            let ext = url.pathExtension.lowercased()
            let directRasterExts: Set<String> = ["png", "jpg", "jpeg", "webp", "gif", "heic", "avif"]
            if directRasterExts.contains(ext), isLikelyDownloadableRasterImageURL(url) {
                if seenImageURLs.insert(url).inserted {
                    let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    directImages.append(ImageSearchResult(
                        title: cleanTitle.isEmpty ? programName : cleanTitle,
                        imageURL: url
                    ))
                }
                return
            }
            if seenPageURLs.insert(url).inserted {
                let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                pages.append(GeminiGroundingSource(
                    title: cleanTitle.isEmpty ? host : cleanTitle,
                    url: url
                ))
            }
        }

        if let jsonData = extractJSONObjectData(from: text),
           let decoded = try? JSONDecoder().decode(GeminiWebImageSearchPayload.self, from: jsonData) {
            for item in decoded.images ?? [] {
                let rawImageURL = item.imageUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard let imageURL = URL(string: rawImageURL),
                      isLikelyDownloadableRasterImageURL(imageURL),
                      seenImageURLs.insert(imageURL).inserted else { continue }
                let sourceURL = item.sourceUrl
                    .flatMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                    .flatMap { url -> URL? in
                        guard let s = url.scheme?.lowercased(), s == "http" || s == "https", url.host != nil else { return nil }
                        return url
                    }
                let cleanTitle = item.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                directImages.append(ImageSearchResult(
                    title: cleanTitle.isEmpty ? programName : cleanTitle,
                    imageURL: imageURL,
                    sourcePageURL: sourceURL
                ))
                if let sourceURL {
                    appendPage(title: cleanTitle, rawURL: sourceURL.absoluteString)
                }
            }
            for page in decoded.pages ?? [] {
                if let urlString = page.url {
                    appendPage(title: page.title ?? "", rawURL: urlString)
                }
            }
        }

        // Always incorporate verified Google Search url_citation sources as fallback/enrichment pages.
        for citation in grounding.citations {
            appendPage(title: citation.title, rawURL: citation.url.absoluteString)
        }

        let prioritizedImages = mergeImageSearchResults(
            [directImages],
            limit: 12,
            prioritizingExactProgramName: programName
        )

        return .success(GeminiWebImageSearchOutput(
            imageCandidates: prioritizedImages,
            sourcePages: Array(pages.prefix(8)),
            grounding: grounding
        ))
    }
}

public func makeGeminiVisualRankRequest(
    programName: String,
    candidates: [VisionImageInput],
    cardTemplate: CardTemplate = .barcode,
    modelID: String = GeminiCatalog.defaultVisionModelID,
    apiKey: String
) throws -> GeminiHTTPRequest {
    guard !candidates.isEmpty else { throw GeminiError.invalidResponse }

    // Place rendered candidate images before the concluding task instructions with low media resolution
    // (280 tokens/image vs 1,120 default) since thumbnails are 300x189 rendered previews.
    var inputBlocks: [[String: Any]] = []
    inputBlocks.reserveCapacity(candidates.count * 2 + 1)
    for item in candidates {
        inputBlocks.append(["type": "text", "text": AIPrompts.visualRankCandidateLabel(item)])
        inputBlocks.append([
            "type": "image",
            "data": item.jpegBase64,
            "mime_type": "image/jpeg",
            "resolution": AIImageDetail.low.rawValue,
        ])
    }
    inputBlocks.append([
        "type": "text",
        "text": AIPrompts.visualRankClosingPrompt(programName: programName, candidateCount: candidates.count),
    ])

    let structured = AIPrompts.visualRankSchema()

    return try makeGeminiInteractionRequest(
        modelID: modelID,
        apiKey: apiKey,
        systemInstruction: AIPrompts.visualRankSystemPrompt(for: cardTemplate),
        input: inputBlocks,
        responseFormat: [
            "type": "text",
            "mime_type": "application/json",
            "schema": structured.schema,
        ],
        thinkingLevel: geminiThinkingLevel(forModelID: modelID, task: .visualRank(candidateCount: candidates.count)),
        maxOutputTokens: nil,
        timeout: 60
    )
}

// MARK: - Decisions API (Gemini Decision 2) Visual Ranking

/// Builds a `POST /v1beta/decisions` request for `gemini-decision-2` that evaluates every rendered
/// card preview across 3 calibrated linear rubrics (`brand`, `clean`, `fit`) in a single pass with
/// zero output tokens.
public func makeGeminiDecisionVisualRankRequest(
    programName: String,
    candidates: [VisionImageInput],
    cardTemplate: CardTemplate = .barcode,
    modelID: String = GeminiCatalog.decisionModelID,
    apiKey: String
) throws -> GeminiHTTPRequest {
    guard !candidates.isEmpty else { throw GeminiError.invalidResponse }
    let trimmed = programName.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedModel = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
    let effectiveModel = trimmedModel.isEmpty ? GeminiCatalog.decisionModelID : trimmedModel

    // Decisions API supports up to 1,000 questions per call (3 questions per candidate -> max 333).
    let cappedCandidates = Array(candidates.prefix(333))

    let introText: String
    let cleanCriteria: [String]
    let fitCriteria: [String]
    let cleanInstructionSuffix: String
    let fitInstructionSuffix: String

    switch cardTemplate {
    case .barcode:
        introText = "Rendered ID-1 loyalty card previews for program \"\(trimmed)\". Each preview already shows the final center-crop with the white barcode strip and member-name overlay applied.\n"
        cleanCriteria = [
            "Cluttered, noisy, watermarked, blurry, or a hand-held or skewed photo.",
            "Noticeable background clutter, low contrast, or visual artifacts near the barcode strip.",
            "Mostly clean, legible, and usable alongside the white barcode strip.",
            "Crisp, flat, uncluttered, and high-contrast with the white barcode strip and member-name scrim.",
        ]
        fitCriteria = [
            "Clipped or cut-off logo, tiny unreadable icon, or random storefront.",
            "Awkward framing or logo crowded against the card edges or bottom overlay.",
            "Acceptable card-front composition in the visible upper card area.",
            "Well-balanced official card front or cleanly centered brand logo/wordmark in the upper area.",
        ]
        cleanInstructionSuffix = "as a printed card with the white barcode strip and member-name overlay?"
        fitInstructionSuffix = "as a loyalty card front in the visible upper area above the barcode strip?"
    case .qrCode:
        introText = "Rendered ID-1 QR loyalty card previews for program \"\(trimmed)\". Each preview already shows the final center-crop inside the square left artwork panel (left 60%) with the bottom-left member-name scrim and the white QR code panel along the right 40%.\n"
        cleanCriteria = [
            "Cluttered, noisy, watermarked, blurry, or a hand-held or skewed photo.",
            "Noticeable background clutter, low contrast, or visual artifacts beside the QR panel.",
            "Mostly clean, legible, and usable alongside the white right-side QR panel.",
            "Crisp, flat, uncluttered, and high-contrast beside the white QR panel and bottom-left member-name scrim.",
        ]
        fitCriteria = [
            "Clipped or cut-off logo or wordmark, tiny unreadable icon, or random storefront.",
            "Awkward framing or logo crowded against the square left panel edges or bottom-left overlay.",
            "Acceptable composition in the visible square left artwork panel.",
            "Well-balanced brand emblem, square badge, or cleanly centered logo/wordmark inside the square left artwork panel.",
        ]
        cleanInstructionSuffix = "as a printed QR card beside the white right-side QR panel and bottom-left member-name overlay?"
        fitInstructionSuffix = "inside the visible square left artwork panel without clipping the logo?"
    }

    var inputBlocks: [[String: Any]] = [
        [
            "type": "text",
            "text": introText,
        ],
    ]
    var questions: [String: Any] = [:]
    questions.reserveCapacity(cappedCandidates.count * 3)

    let brandCriteria = [
        "Off-brand, unrelated photo, generic template, or a misspelled/translated brand name.",
        "Ambiguous or only tangentially related to the requested brand.",
        "Matches the exact requested brand, but shows a storefront, generic photo, or secondary graphic.",
        "Unmistakably the exact requested brand's official loyalty card design or crisp official logo.",
    ]

    for item in cappedCandidates {
        inputBlocks.append([
            "type": "text",
            "text": "\n\(AIPrompts.visualRankCandidateLabel(item))\n",
        ])
        inputBlocks.append([
            "type": "image",
            "data": item.jpegBase64,
            "mime_type": "image/jpeg",
            "resolution": AIImageDetail.low.rawValue,
        ])

        // Decision models never see question keys, so each instruction explicitly names the candidate and program.
        questions["c\(item.index)_brand"] = [
            "type": "score",
            "instructions": "Evaluate Candidate \(item.index) visually (using its title only as a secondary hint if no brand text is visible). How well does Candidate \(item.index) match the exact loyalty program name \"\(trimmed)\" without accepting translations or lookalike spellings?",
            "criteria": brandCriteria,
        ]
        questions["c\(item.index)_clean"] = [
            "type": "score",
            "instructions": "Evaluate Candidate \(item.index) visually. How clean, sharp, flat, and uncluttered does Candidate \(item.index) look \(cleanInstructionSuffix)",
            "criteria": cleanCriteria,
        ]
        questions["c\(item.index)_fit"] = [
            "type": "score",
            "instructions": "Evaluate Candidate \(item.index) visually. How well framed and composed is Candidate \(item.index) \(fitInstructionSuffix)",
            "criteria": fitCriteria,
        ]
    }

    let payload: [String: Any] = [
        "model": effectiveModel,
        "input": inputBlocks,
        "questions": questions,
    ]
    let body = try JSONSerialization.data(withJSONObject: payload)
    let headers: [String: String] = [
        "x-goog-api-key": trimmedKey,
        "Content-Type": "application/json",
        "Accept": "application/json",
        "Api-Revision": GeminiCatalog.interactionsAPIRevision,
    ]
    return GeminiHTTPRequest(
        url: GeminiCatalog.decisionsURL,
        headers: headers,
        body: body,
        timeout: 45
    )
}

public func extractGeminiDecisionVisualRanking(
    status: Int,
    body: Data,
    candidateCount: Int
) -> Result<[RankedCandidate], GeminiError> {
    if let httpFailure = geminiHTTPFailure(status: status, body: body) {
        return .failure(httpFailure)
    }
    guard candidateCount > 0,
          let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
          let answers = json["answers"] as? [String: [String: Any]] else {
        return .failure(.invalidResponse)
    }

    var scored: [(candidate: RankedCandidate, rawTotal: Double, confidence: Double)] = []
    scored.reserveCapacity(candidateCount)

    for index in 0..<candidateCount {
        guard let brandRaw = parseDecisionScore(answers["c\(index)_brand"]),
              let cleanRaw = parseDecisionScore(answers["c\(index)_clean"]),
              let fitRaw = parseDecisionScore(answers["c\(index)_fit"]) else {
            continue
        }
        let brandNorm = min(1.0, max(0.0, brandRaw / 3.0))
        let cleanNorm = min(1.0, max(0.0, cleanRaw / 3.0))
        let fitNorm = min(1.0, max(0.0, fitRaw / 3.0))

        let brand = brandNorm * 40.0
        let clean = cleanNorm * 35.0
        let fit = fitNorm * 25.0
        var total = brand + clean + fit
        // Match the on-brand gate used by Interactions ranking so off-brand graphics never outrank real cards.
        if brand < 20.0 {
            total = min(total, brand)
        }

        let avgConfidence = (
            (parseDecisionConfidence(answers["c\(index)_brand"]) ?? 0.5)
                + (parseDecisionConfidence(answers["c\(index)_clean"]) ?? 0.5)
                + (parseDecisionConfidence(answers["c\(index)_fit"]) ?? 0.5)
        ) / 3.0

        let intScore = min(100, max(0, Int(total.rounded())))
        let reason = decisionVisualReason(brand: brand, clean: clean, fit: fit)
        scored.append((RankedCandidate(index: index, score: intScore, reason: reason), total, avgConfidence))
    }

    guard !scored.isEmpty else {
        return .failure(.invalidResponse)
    }

    let sorted = scored.sorted { lhs, rhs in
        if lhs.candidate.score != rhs.candidate.score {
            return lhs.candidate.score > rhs.candidate.score
        }
        if abs(lhs.rawTotal - rhs.rawTotal) > 0.0001 {
            return lhs.rawTotal > rhs.rawTotal
        }
        if abs(lhs.confidence - rhs.confidence) > 0.0001 {
            return lhs.confidence > rhs.confidence
        }
        return lhs.candidate.index < rhs.candidate.index
    }
    return .success(sorted.map(\.candidate))
}

private func parseDecisionScore(_ answer: [String: Any]?) -> Double? {
    guard let answer else { return nil }
    if let val = answer["score"] as? Double, val.isFinite {
        return val
    }
    if let num = answer["score"] as? NSNumber {
        let d = num.doubleValue
        return d.isFinite ? d : nil
    }
    return nil
}

private func parseDecisionConfidence(_ answer: [String: Any]?) -> Double? {
    guard let answer else { return nil }
    if let val = answer["confidence"] as? Double, val.isFinite {
        return val
    }
    if let num = answer["confidence"] as? NSNumber {
        let d = num.doubleValue
        return d.isFinite ? d : nil
    }
    return nil
}

private func decisionVisualReason(brand: Double, clean: Double, fit: Double) -> String {
    if brand < 20.0 {
        return "Off-brand or unrelated graphic"
    }
    if brand >= 30.0 && clean >= 26.0 && fit >= 18.0 {
        return "Crisp on-brand card design"
    }
    if brand >= 30.0 && clean >= 22.0 {
        return "Clean brand graphic, slight crop"
    }
    if brand >= 30.0 && clean < 22.0 {
        return "Exact brand, cluttered or noisy"
    }
    if clean >= 26.0 && fit >= 18.0 {
        return "Clean framing, secondary brand cue"
    }
    return "Usable brand graphic, minor flaws"
}

public func makeGeminiCardExtractionRequest(
    images: [CGImage],
    detectedBarcodes: [String],
    modelID: String = GeminiCatalog.defaultVisionModelID,
    apiKey: String
) throws -> GeminiHTTPRequest {
    guard !images.isEmpty else { throw GeminiError.invalidResponse }

    var encodedImages: [(index: Int, title: String, jpegBase64: String)] = []
    encodedImages.reserveCapacity(images.count)
    for (idx, image) in images.enumerated() {
        guard let jpeg = makeVisionThumbnailJPEG(image, maxDimension: 1280, quality: 0.82) else {
            throw GeminiError.invalidResponse
        }
        let title = AIPrompts.cardSideTitle(index: idx, totalCount: images.count)
        encodedImages.append((idx, title, jpeg.base64EncodedString()))
    }

    // Place card scan image(s) before the closing barcode context and task instruction, with explicit
    // high media resolution for small printed names, numbers, and expiry dates.
    var inputBlocks: [[String: Any]] = []
    inputBlocks.reserveCapacity(encodedImages.count * 2 + 1)
    for item in encodedImages {
        inputBlocks.append(["type": "text", "text": "\(item.title):"])
        inputBlocks.append([
            "type": "image",
            "data": item.jpegBase64,
            "mime_type": "image/jpeg",
            "resolution": AIImageDetail.high.rawValue,
        ])
    }
    inputBlocks.append([
        "type": "text",
        "text": AIPrompts.cardExtractionClosingPrompt(sideCount: encodedImages.count, detectedBarcodes: detectedBarcodes),
    ])

    let structured = AIPrompts.cardExtractionSchema()

    return try makeGeminiInteractionRequest(
        modelID: modelID,
        apiKey: apiKey,
        systemInstruction: AIPrompts.cardExtractionSystemPrompt,
        input: inputBlocks,
        responseFormat: [
            "type": "text",
            "mime_type": "application/json",
            "schema": structured.schema,
        ],
        thinkingLevel: geminiThinkingLevel(forModelID: modelID, task: .cardExtraction),
        maxOutputTokens: nil,
        timeout: 45
    )
}

public func makeGeminiBrandStyleBriefRequest(
    programName: String,
    modelID: String = GeminiCatalog.defaultVisionModelID,
    apiKey: String
) throws -> GeminiHTTPRequest {
    let trimmed = programName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw GeminiError.invalidResponse }

    let systemInstruction = """
    You are a brand design researcher producing concise, drawable visual briefs for a flat 2D loyalty-card image generator.

    Use Google Search to inspect the exact brand and loyalty program provided in <program_name> (preserve its exact spelling verbatim; never translate or respell it).

    Populate each field with concrete, visual, print-design details (1-2 concise sentences per text field):
    - foundOnWeb: true if you verified this specific brand's visual identity via web search; false if the brand is obscure or personal and the visual direction is inferred.
    - colors: 2 to 4 signature colors with hex codes and surface roles (e.g. "primary background: Albert Heijn cyan (#00ADE6)", "wordmark: pure white (#FFFFFF)", "accent: deep navy (#003B73)").
    - typography: wordmark lettering traits (serif vs geometric/rounded sans-serif, weight, casing, distinctive letterforms).
    - logoDescription: simple geometric description of the official mark, monogram, or icon so an illustrator can draw it accurately.
    - designCues: signature flat graphic motifs, patterns, or official loyalty-card surface styling (focus on background, color blocks, and emblem styling rather than barcodes or card numbers).

    If foundOnWeb is false, provide a tasteful, fitting visual direction from the name without inventing false historical facts.
    """

    let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "foundOnWeb": [
                "type": "boolean",
                "description": "True if the brand's real visual identity was verified via web search; false if inferred.",
            ],
            "colors": [
                "type": "array",
                "items": ["type": "string"],
                "description": "2-4 signature brand colors with hex codes and surface roles.",
            ],
            "typography": [
                "type": "string",
                "description": "Concise visual description of brand wordmark and font style.",
            ],
            "logoDescription": [
                "type": "string",
                "description": "Concise geometric visual description of the official logo or emblem.",
            ],
            "designCues": [
                "type": "string",
                "description": "Recognizable flat graphic motifs or loyalty card styling cues.",
            ],
        ],
        "required": ["foundOnWeb", "colors", "typography", "logoDescription", "designCues"],
        "additionalProperties": false,
    ]

    return try makeGeminiInteractionRequest(
        modelID: modelID,
        apiKey: apiKey,
        systemInstruction: systemInstruction,
        input: "<program_name>\(trimmed)</program_name>\nResearch the official brand colors, typography, logo, and loyalty card styling for this program.",
        tools: [["type": "google_search"]],
        responseFormat: [
            "type": "text",
            "mime_type": "application/json",
            "schema": schema,
        ],
        thinkingLevel: geminiThinkingLevel(forModelID: modelID, task: .brandStyleBrief),
        maxOutputTokens: nil,
        timeout: 30
    )
}

public func parseGeminiBrandStyleBrief(
    from text: String,
    grounding: GeminiGroundingMetadata = GeminiGroundingMetadata()
) -> GeminiBrandStyleBrief? {
    guard let jsonData = extractJSONObjectData(from: text),
          let decoded = try? JSONDecoder().decode(GeminiBrandStyleBriefPayload.self, from: jsonData) else {
        return nil
    }
    let colors = (decoded.colors ?? [])
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
    let brief = GeminiBrandStyleBrief(
        foundOnWeb: decoded.foundOnWeb ?? true,
        colors: Array(colors.prefix(5)),
        typography: decoded.typography?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
        logoDescription: decoded.logoDescription?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
        designCues: decoded.designCues?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
        grounding: grounding
    )
    return brief.isEmpty ? nil : brief
}

public func makeGeminiCardArtworkRequest(
    programName: String,
    stylePrompt: String = "",
    cardTemplate: CardTemplate = .barcode,
    references: [GeminiArtworkReference] = [],
    brandBrief: GeminiBrandStyleBrief? = nil,
    useGoogleSearch: Bool = true,
    modelID: String = GeminiCatalog.defaultImageModelID,
    apiKey: String
) throws -> GeminiHTTPRequest {
    let trimmedProgram = programName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedProgram.isEmpty else { throw GeminiError.invalidResponse }

    let trimmedModel = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
    let effectiveModelID = trimmedModel.isEmpty ? GeminiCatalog.defaultImageModelID : trimmedModel
    let clampedRefs = Array(references.prefix(3))
    let groundingTools = useGoogleSearch ? geminiImageGroundingTools(forModelID: effectiveModelID) : nil

    let trimmedStyle = stylePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
    let openZoneSummary = cardTemplate == .qrCode ? "open bottom 25%" : "open lower 55%"
    let styleClause = trimmedStyle.isEmpty
        ? "Clean, authentic, contemporary retail loyalty-card graphic design with crisp flat edges and balanced contrast."
        : "Interpret this aesthetic preference while keeping the flat full-bleed canvas, \(openZoneSummary), and recognizable brand identity: <style_preference>\(trimmedStyle)</style_preference>."

    var brandContextSections: [String] = []
    if groundingTools != nil {
        brandContextSections.append(
            "Use Google Search and Image Search to inspect the authentic visual identity of \"\(trimmedProgram)\" (preserving the exact spelling \"\(trimmedProgram)\")—its official logo mark, signature color palette, wordmark typography, and retail card styling."
        )
    }
    if let brandBrief, !brandBrief.isEmpty {
        let heading = brandBrief.foundOnWeb
            ? "Verified brand visual identity from web search:"
            : "Suggested visual direction (brand not found on web):"
        brandContextSections.append("\(heading)\n\(brandBrief.promptSummary)")
    }
    if !clampedRefs.isEmpty {
        let refDescriptions = clampedRefs.enumerated().map { idx, ref in
            let cleanTitle = ref.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return "Reference \(idx + 1): \(cleanTitle.isEmpty ? "brand visual reference" : cleanTitle)"
        }.joined(separator: "\n")
        brandContextSections.append("""
        The preceding reference image(s) show authentic brand visuals for "\(trimmedProgram)". Extract only their true brand colors, logo mark geometry, and wordmark typography style; ignore any photo environments, hands, shadows, or existing printed card numbers in those references:
        \(refDescriptions)
        """)
    }

    let brandBlock = brandContextSections.isEmpty ? "" : "\n\n" + brandContextSections.joined(separator: "\n\n")

    let prompt: String
    let aspectRatio: String
    switch cardTemplate {
    case .barcode:
        aspectRatio = "3:2"
        // Semantic positive prompting aligned with Nano Banana guidelines and CardRenderer's actual
        // ID-1 barcode overlay geometry (bottom ~55-59% is covered by the white barcode band + dark member-name scrim).
        prompt = """
        Create flat, orthographic, print-ready 2D digital artwork for the background layer of a physical loyalty card for "\(trimmedProgram)".\(brandBlock)

        Step-by-step composition:
        1. Full-bleed background: Fill 100% of the rectangular canvas edge-to-edge with sharp 90-degree corners, rendered as a direct flat 2D vector-style print export. Use \(trimmedProgram)'s signature brand background color, subtle tonal motif, or smooth gradient.
        2. Upper focal zone (10% to 45% from the top edge, with generous 10% left and right margins): Compose the recognizable brand emblem and crisp, high-contrast wordmark reading exactly "\(trimmedProgram)" (preserving exact spelling verbatim) in the brand's authentic typographic style so the card is immediately recognizable in a wallet.
        3. Open lower field (bottom 55% of the canvas): Continue the background color or smooth gradient as a completely blank, uninterrupted, visually calm surface reserved for the app to print member details and a white barcode strip over it later.

        Aesthetic direction:
        \(styleClause)
        """
    case .qrCode:
        aspectRatio = "1:1"
        // In the QR card template, the artwork fills the left 60% of the ID-1 card (~0.95:1 square),
        // with a bottom ~22% dark scrim for member name + expiry, while the right 40% is a separate
        // solid white panel rendered by CardRenderer for the QR code and compact number.
        prompt = """
        Create flat, orthographic, print-ready 2D digital artwork for the square left artwork panel (left 60% of a physical ID-1 QR loyalty card) for "\(trimmedProgram)". The app will render a separate solid white QR code panel to the right of this square artwork and a subtle member-name scrim along its bottom edge.\(brandBlock)

        Step-by-step composition:
        1. Full-bleed square background: Fill 100% of the 1:1 square canvas edge-to-edge with sharp 90-degree corners, rendered as a direct flat 2D vector-style print export. Use \(trimmedProgram)'s signature brand background color, subtle tonal motif, or smooth gradient. Do not draw any QR code, barcode, white side strip, border, card number, or member name.
        2. Upper-to-middle focal zone (10% to 72% from the top edge, with generous 10% left and right margins): Compose the recognizable brand emblem and crisp, high-contrast wordmark reading exactly "\(trimmedProgram)" (preserving exact spelling verbatim) in the brand's authentic typographic style, stacked or proportioned cleanly for a square frame so nothing is cropped at the left or right edges.
        3. Open bottom edge (bottom 25% of the canvas): Continue the background color or smooth gradient as a completely blank, uninterrupted, visually calm surface reserved for the app to print the member name and expiry date over a subtle dark gradient scrim later.

        Aesthetic direction:
        \(styleClause)
        """
    }

    let input: Any
    if clampedRefs.isEmpty {
        input = prompt
    } else {
        // Place reference images before the generation instructions so Nano Banana grounds visual cues first.
        var blocks: [[String: Any]] = []
        blocks.reserveCapacity(clampedRefs.count * 2 + 1)
        for (idx, ref) in clampedRefs.enumerated() {
            let cleanTitle = ref.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = cleanTitle.isEmpty ? "Brand reference \(idx + 1):" : "Brand reference \(idx + 1) (\(cleanTitle)):"
            blocks.append(["type": "text", "text": label])
            blocks.append([
                "type": "image",
                "data": ref.jpegBase64,
                "mime_type": "image/jpeg",
            ])
        }
        blocks.append(["type": "text", "text": prompt])
        input = blocks
    }

    return try makeGeminiInteractionRequest(
        modelID: effectiveModelID,
        apiKey: apiKey,
        systemInstruction: nil,
        input: input,
        tools: groundingTools,
        responseFormat: geminiImageResponseFormat(
            aspectRatio: aspectRatio,
            imageSize: "1K",
            modelID: effectiveModelID
        ),
        thinkingLevel: nil,
        maxOutputTokens: nil,
        timeout: 120
    )
}

public func makeGeminiRestoreArtworkRequest(
    image: CGImage,
    programName: String = "",
    memberName: String = "",
    cardTemplate: CardTemplate = .barcode,
    modelID: String = GeminiCatalog.defaultImageModelID,
    apiKey: String
) throws -> GeminiHTTPRequest {
    guard let jpeg = makeVisionThumbnailJPEG(image, maxDimension: 1400, quality: 0.88) else {
        throw GeminiError.invalidResponse
    }

    let trimmedProgram = programName.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedMember = memberName.trimmingCharacters(in: .whitespacesAndNewlines)

    let programClause = trimmedProgram.isEmpty
        ? ""
        : " for \"\(trimmedProgram)\" (keep the exact spelling \"\(trimmedProgram)\")"
    let memberClause = trimmedMember.isEmpty
        ? ""
        : " (including \"\(trimmedMember)\")"

    let prompt: String
    let aspectRatio: String
    switch cardTemplate {
    case .barcode:
        aspectRatio = "3:2"
        prompt = """
        Restore the preceding loyalty card scan into a crisp, flat, print-ready 2D full-bleed background graphic filling 100% of the rectangular canvas with sharp 90-degree corners.

        Preserve faithfully:
        - Keep the card's authentic brand artwork, graphic motifs, true printed colors (normalized under even, neutral studio lighting), and exact logo/wordmark spelling\(programClause).
        - Maintain the authentic layout and placement of the brand artwork within the upper half of the card rather than inventing a new design.

        Restore and clean:
        - Remove glare, specular reflections, uneven shadows, dust, scratches, scuffs, moiré, and camera grain so logos and typography are razor-sharp.
        - If any perspective skew, rounded corner gaps, outer borders, fingers, or table surfaces remain around the card, straighten and extend the card surface edge-to-edge across the full rectangular frame.
        - Seamlessly inpaint and remove all variable and personal markings—including printed barcodes, QR codes, membership numbers, expiry or "member since" dates, signature or magnetic strips, and any printed cardholder name\(memberClause)—extending the card's natural background color, gradient, or subtle texture smoothly across the lower 55% of the canvas so the app can print a fresh barcode strip and member name cleanly over it.
        """
    case .qrCode:
        aspectRatio = "1:1"
        prompt = """
        Restore the preceding loyalty card scan into a crisp, flat, print-ready 2D full-bleed 1:1 square artwork graphic filling 100% of the square canvas with sharp 90-degree corners. This square graphic will fill the left 60% artwork panel of an ID-1 QR loyalty card while the app renders a separate solid white QR code panel along the right 40% edge.

        Preserve faithfully:
        - Keep the card's authentic brand artwork, graphic motifs, true printed colors (normalized under even, neutral studio lighting), and exact logo/wordmark spelling\(programClause).
        - Reframe the authentic brand logo and focal artwork cleanly inside the upper 72% of the square canvas with comfortable 10% left and right margins so nothing is clipped on a square panel, rather than inventing an unrelated design.

        Restore and clean:
        - Remove glare, specular reflections, uneven shadows, dust, scratches, scuffs, moiré, and camera grain so logos and typography are razor-sharp.
        - If any perspective skew, rounded corner gaps, outer borders, fingers, or table surfaces remain around the card, straighten and extend the card surface edge-to-edge across the full square frame.
        - Seamlessly inpaint and remove all variable and personal markings—including printed QR codes, barcodes, white code panels, membership numbers, expiry or "member since" dates, signature or magnetic strips, and any printed cardholder name\(memberClause)—extending the card's natural background color, gradient, or subtle texture smoothly across the bottom 25% of the square canvas so the app can print the member name and expiry over a subtle bottom scrim cleanly.
        """
    }

    // Place the source image first, followed by the editing instructions (official Nano Banana editing pattern).
    let inputBlocks: [[String: Any]] = [
        [
            "type": "image",
            "data": jpeg.base64EncodedString(),
            "mime_type": "image/jpeg",
        ],
        ["type": "text", "text": prompt],
    ]

    let trimmedModel = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
    let effectiveModelID = trimmedModel.isEmpty ? GeminiCatalog.defaultImageModelID : trimmedModel

    return try makeGeminiInteractionRequest(
        modelID: effectiveModelID,
        apiKey: apiKey,
        systemInstruction: nil,
        input: inputBlocks,
        responseFormat: geminiImageResponseFormat(
            aspectRatio: aspectRatio,
            imageSize: "1K",
            modelID: effectiveModelID
        ),
        thinkingLevel: nil,
        maxOutputTokens: nil,
        timeout: 120
    )
}

public func makeGeminiReworkArtworkRequest(
    existingArtwork: CGImage,
    programName: String = "",
    fromTemplate: CardTemplate,
    toTemplate: CardTemplate,
    stylePrompt: String = "",
    modelID: String = GeminiCatalog.defaultImageModelID,
    apiKey: String
) throws -> GeminiHTTPRequest {
    guard let jpeg = makeVisionThumbnailJPEG(existingArtwork, maxDimension: 1400, quality: 0.88) else {
        throw GeminiError.invalidResponse
    }

    let trimmedProgram = programName.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedStyle = stylePrompt.trimmingCharacters(in: .whitespacesAndNewlines)

    let programClause = trimmedProgram.isEmpty
        ? ""
        : " for \"\(trimmedProgram)\" (preserve the exact spelling \"\(trimmedProgram)\" verbatim)"
    let styleLine = trimmedStyle.isEmpty
        ? ""
        : "\nAdditional aesthetic direction: <style_preference>\(trimmedStyle)</style_preference>."

    let prompt: String
    let aspectRatio: String
    switch toTemplate {
    case .qrCode:
        aspectRatio = "1:1"
        prompt = """
        Use the preceding existing loyalty card artwork as the exact visual styling guide and rework it into a flat, orthographic, print-ready 2D 1:1 square artwork graphic\(programClause). This square graphic fills the left 60% artwork panel of an ID-1 QR loyalty card while the app renders a separate solid white QR code panel along the right 40% edge.

        Preserve the existing artwork's visual identity:
        - Keep the exact brand color palette, background gradient or subtle texture, graphic motifs, logo emblem, and wordmark typography style from the existing artwork rather than inventing an unrelated design.

        Recompose for the 1:1 square QR card template geometry:
        1. Full-bleed square canvas: Fill 100% of the 1:1 square canvas edge-to-edge with sharp 90-degree corners. Do not draw any QR code, barcode, white side strip, border, card number, expiry date, or member name.
        2. Upper-to-middle focal zone (10% to 72% from the top edge, with generous 10% left and right margins): Rebalance and center the brand emblem and wordmark cleanly for a square frame—stacking or tightening wide horizontal lockups naturally so nothing gets clipped near the left or right edges.
        3. Open bottom edge (bottom 25% of the canvas): Continue the existing artwork's background color, gradient, or calm texture smoothly across the bottom 25% so the app can overlay the member name and expiry date over a subtle dark gradient scrim cleanly.\(styleLine)
        """
    case .barcode:
        aspectRatio = "3:2"
        prompt = """
        Use the preceding existing loyalty card artwork as the exact visual styling guide and rework it into a flat, orthographic, print-ready 2D 3:2 landscape background graphic\(programClause). This landscape graphic fills the full ID-1 loyalty card while the app overlays a dark member-name scrim and solid white barcode strip along the bottom edge.

        Preserve the existing artwork's visual identity:
        - Keep the exact brand color palette, background gradient or subtle texture, graphic motifs, logo emblem, and wordmark typography style from the existing artwork rather than inventing an unrelated design.

        Recompose for the 3:2 landscape barcode card template geometry:
        1. Full-bleed landscape canvas: Fill 100% of the 3:2 rectangular canvas edge-to-edge with sharp 90-degree corners. Do not draw any barcode, QR code, white strip, border, card number, expiry date, or member name.
        2. Upper focal zone (10% to 45% from the top edge, with generous 10% left and right margins): Rebalance and center the brand emblem and wordmark cleanly across the upper header band so the card is immediately recognizable in a wallet.
        3. Open lower field (bottom 55% of the canvas): Extend the existing artwork's background color, smooth gradient, or calm texture cleanly as a completely blank, uninterrupted surface across the bottom 55% reserved for the app's member-name scrim and white barcode strip.\(styleLine)
        """
    }

    let inputBlocks: [[String: Any]] = [
        [
            "type": "image",
            "data": jpeg.base64EncodedString(),
            "mime_type": "image/jpeg",
        ],
        ["type": "text", "text": prompt],
    ]

    let trimmedModel = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
    let effectiveModelID = trimmedModel.isEmpty ? GeminiCatalog.defaultImageModelID : trimmedModel

    return try makeGeminiInteractionRequest(
        modelID: effectiveModelID,
        apiKey: apiKey,
        systemInstruction: nil,
        input: inputBlocks,
        responseFormat: geminiImageResponseFormat(
            aspectRatio: aspectRatio,
            imageSize: "1K",
            modelID: effectiveModelID
        ),
        thinkingLevel: nil,
        maxOutputTokens: nil,
        timeout: 120
    )
}

// MARK: - Response Extractors

public func extractGeminiInteractionTextWithGrounding(
    status: Int,
    body: Data
) -> Result<(text: String, grounding: GeminiGroundingMetadata), GeminiError> {
    if let httpFailure = geminiHTTPFailure(status: status, body: body) {
        return .failure(httpFailure)
    }
    guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
        return .failure(.invalidResponse)
    }
    if let interactionFailure = geminiInteractionFailure(in: json) {
        return .failure(interactionFailure)
    }
    guard let steps = json["steps"] as? [[String: Any]] else {
        return .failure(.invalidResponse)
    }

    let grounding = extractGeminiGroundingMetadata(from: steps)

    // Match SDK `output_text`: last consecutive run of text from trailing model_output steps.
    var trailingTexts: [String] = []
    for step in steps.reversed() {
        guard (step["type"] as? String) == "model_output" else {
            if !trailingTexts.isEmpty { break }
            continue
        }
        guard let content = step["content"] as? [[String: Any]] else { continue }
        var stepTexts: [String] = []
        for block in content {
            if (block["type"] as? String) == "text", let text = block["text"] as? String {
                stepTexts.append(text)
            }
        }
        if !stepTexts.isEmpty {
            trailingTexts.insert(contentsOf: stepTexts, at: 0)
        } else if !trailingTexts.isEmpty {
            break
        }
    }

    let combined = trailingTexts.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    guard !combined.isEmpty else {
        return .failure(.invalidResponse)
    }
    return .success((combined, grounding))
}

public func extractGeminiInteractionText(status: Int, body: Data) -> Result<String, GeminiError> {
    extractGeminiInteractionTextWithGrounding(status: status, body: body).map(\.text)
}

public func extractGeminiInteractionImage(status: Int, body: Data) -> Result<GeminiGeneratedImage, GeminiError> {
    if let httpFailure = geminiHTTPFailure(status: status, body: body) {
        return .failure(httpFailure)
    }
    guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
        return .failure(.invalidResponse)
    }
    if let interactionFailure = geminiInteractionFailure(in: json) {
        return .failure(interactionFailure)
    }
    guard let steps = json["steps"] as? [[String: Any]] else {
        return .failure(.invalidResponse)
    }

    let grounding = extractGeminiGroundingMetadata(from: steps)

    // Match SDK `output_image`: last image block in model_output steps.
    for step in steps.reversed() {
        guard (step["type"] as? String) == "model_output",
              let content = step["content"] as? [[String: Any]] else { continue }
        for block in content.reversed() {
            guard (block["type"] as? String) == "image",
                  let base64 = block["data"] as? String,
                  let decoded = Data(base64Encoded: base64, options: .ignoreUnknownCharacters),
                  !decoded.isEmpty else { continue }
            let mimeType = (block["mime_type"] as? String) ?? "image/png"
            return .success(GeminiGeneratedImage(data: decoded, mimeType: mimeType, grounding: grounding))
        }
    }
    return .failure(.noImageReturned)
}

// MARK: - Private Helpers

private struct GeminiBrandStyleBriefPayload: Decodable {
    var foundOnWeb: Bool?
    var colors: [String]?
    var typography: String?
    var logoDescription: String?
    var designCues: String?
}

private struct GeminiWebImageSearchPayload: Decodable {
    struct ImageItem: Decodable {
        var title: String?
        var imageUrl: String?
        var sourceUrl: String?
    }

    struct PageItem: Decodable {
        var title: String?
        var url: String?
    }

    var images: [ImageItem]?
    var pages: [PageItem]?
}

private func extractGeminiGroundingMetadata(from steps: [[String: Any]]) -> GeminiGroundingMetadata {
    var queries: [String] = []
    var seenQueries = Set<String>()
    var suggestionsHTML: String?
    var citations: [GeminiGroundingSource] = []
    var seenURLs = Set<URL>()

    for step in steps {
        let type = step["type"] as? String
        if type == "google_search_call",
           let arguments = step["arguments"] as? [String: Any],
           let rawQueries = arguments["queries"] as? [String] {
            for raw in rawQueries {
                let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty, seenQueries.insert(cleaned.lowercased()).inserted {
                    queries.append(cleaned)
                }
            }
        } else if type == "google_search_result" {
            if let direct = step["search_suggestions"] as? String,
               !direct.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                suggestionsHTML = direct
            }
            if let results = step["result"] as? [[String: Any]] {
                for item in results {
                    if let html = item["search_suggestions"] as? String,
                       !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        suggestionsHTML = html
                    }
                    if let urlString = item["url"] as? String,
                       let url = URL(string: urlString),
                       let scheme = url.scheme?.lowercased(),
                       scheme == "http" || scheme == "https",
                       seenURLs.insert(url).inserted {
                        let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        citations.append(GeminiGroundingSource(title: title.isEmpty ? (url.host ?? urlString) : title, url: url))
                    }
                }
            }
        } else if type == "model_output", let content = step["content"] as? [[String: Any]] {
            for block in content {
                guard let annotations = block["annotations"] as? [[String: Any]] else { continue }
                for annotation in annotations {
                    guard (annotation["type"] as? String) == "url_citation",
                          let urlString = annotation["url"] as? String,
                          let url = URL(string: urlString),
                          let scheme = url.scheme?.lowercased(),
                          scheme == "http" || scheme == "https",
                          seenURLs.insert(url).inserted else { continue }
                    let title = (annotation["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    citations.append(GeminiGroundingSource(title: title.isEmpty ? (url.host ?? urlString) : title, url: url))
                }
            }
        }
    }

    return GeminiGroundingMetadata(
        searchQueries: queries,
        searchSuggestionsHTML: suggestionsHTML,
        citations: citations
    )
}

private func makeGeminiInteractionRequest(
    modelID: String,
    apiKey: String,
    systemInstruction: String?,
    input: Any,
    tools: [[String: Any]]? = nil,
    responseFormat: [String: Any],
    thinkingLevel: String? = nil,
    maxOutputTokens: Int?,
    timeout: TimeInterval
) throws -> GeminiHTTPRequest {
    let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedModel = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
    let effectiveModel = trimmedModel.isEmpty ? GeminiCatalog.defaultVisionModelID : trimmedModel

    let headers: [String: String] = [
        "x-goog-api-key": trimmedKey,
        "Content-Type": "application/json",
        "Accept": "application/json",
        "Api-Revision": GeminiCatalog.interactionsAPIRevision,
    ]

    var payload: [String: Any] = [
        "model": effectiveModel,
        "input": input,
        "store": false,
        "response_format": responseFormat,
    ]
    if let systemInstruction, !systemInstruction.isEmpty {
        payload["system_instruction"] = systemInstruction
    }
    if let tools, !tools.isEmpty {
        payload["tools"] = tools
    }
    var generationConfig: [String: Any] = [:]
    if let thinkingLevel, !thinkingLevel.isEmpty {
        generationConfig["thinking_level"] = thinkingLevel
    }
    if let maxOutputTokens {
        generationConfig["max_output_tokens"] = maxOutputTokens
    }
    if !generationConfig.isEmpty {
        payload["generation_config"] = generationConfig
    }

    let body = try JSONSerialization.data(withJSONObject: payload)
    return GeminiHTTPRequest(
        url: GeminiCatalog.interactionsURL,
        headers: headers,
        body: body,
        timeout: timeout
    )
}

private func geminiHTTPFailure(status: Int, body: Data) -> GeminiError? {
    if status == 401 { return .unauthorized }
    if status == 403 { return .forbidden }
    if status == 429 { return .rateLimited }
    guard (200...299).contains(status) else {
        return .httpError(status, extractGeminiErrorDetail(from: body))
    }
    return nil
}

private func geminiInteractionFailure(in json: [String: Any]) -> GeminiError? {
    let status = (json["status"] as? String)?.lowercased()
    if status == "failed" || status == "cancelled" {
        if let errors = json["errors"] as? [[String: Any]],
           let firstMessage = errors.compactMap({ $0["message"] as? String }).first,
           let concise = conciseGeminiError(firstMessage) {
            return .httpError(500, concise)
        }
        return .invalidResponse
    }
    return nil
}

private func extractGeminiErrorDetail(from body: Data) -> String? {
    guard !body.isEmpty else { return nil }
    if let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
        if let err = json["error"] as? [String: Any], let msg = err["message"] as? String {
            return conciseGeminiError(msg)
        }
        if let msg = json["error"] as? String {
            return conciseGeminiError(msg)
        }
        if let msg = json["message"] as? String {
            return conciseGeminiError(msg)
        }
    }
    if let raw = String(data: body, encoding: .utf8) {
        return conciseGeminiError(raw)
    }
    return nil
}

private func conciseGeminiError(_ raw: String) -> String? {
    let cleaned = raw
        .replacingOccurrences(of: "\n", with: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleaned.isEmpty else { return nil }
    return cleaned.count <= 120 ? cleaned : String(cleaned.prefix(117)) + "…"
}
