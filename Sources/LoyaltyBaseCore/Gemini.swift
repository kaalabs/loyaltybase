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

    public static let defaultVisionModelID = "gemini-4-hydrogen"
    public static let defaultImageModelID = "gemini-nano-banana-2.1"

    public static let visionModels: [GeminiModel] = [
        GeminiModel(id: "gemini-4-hydrogen", name: "Gemini 4 Hydrogen", subtitle: "Fast, balanced"),
        GeminiModel(id: "gemini-3.5-flash-lite", name: "Gemini 3.5 Flash-Lite", subtitle: "Fastest, lowest cost"),
        GeminiModel(id: "gemini-4-argon", name: "Gemini 4 Argon", subtitle: "Efficient reasoning"),
        GeminiModel(id: "gemini-4-neon", name: "Gemini 4 Neon", subtitle: "Frontier intelligence"),
    ]

    public static let imageModels: [GeminiModel] = [
        GeminiModel(id: "gemini-nano-banana-2.1", name: "Nano Banana 2.1", subtitle: "Default, high efficiency"),
        GeminiModel(id: "gemini-3-pro-image", name: "Nano Banana Pro", subtitle: "High quality"),
        GeminiModel(id: "gemini-3.1-flash-lite-image", name: "Nano Banana 2 Lite", subtitle: "Ultra-fast"),
    ]

    public static func resolveVisionModel(id: String) -> GeminiModel {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveID = trimmed.isEmpty ? defaultVisionModelID : trimmed
        if let match = visionModels.first(where: { $0.id == effectiveID }) {
            return match
        }
        return GeminiModel(id: effectiveID, name: effectiveID, subtitle: "")
    }

    public static func resolveImageModel(id: String) -> GeminiModel {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveID = trimmed.isEmpty ? defaultImageModelID : trimmed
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
    public var colors: [String]
    public var typography: String
    public var logoDescription: String
    public var designCues: String
    public var grounding: GeminiGroundingMetadata

    public init(
        colors: [String] = [],
        typography: String = "",
        logoDescription: String = "",
        designCues: String = "",
        grounding: GeminiGroundingMetadata = GeminiGroundingMetadata()
    ) {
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
    if lower.contains("nano-banana-2.1") || (lower.contains("3.1-flash-image") && !lower.contains("lite")) {
        return [["type": "google_search", "search_types": ["web_search", "image_search"]]]
    }
    if lower.contains("3-pro-image") {
        return [["type": "google_search"]]
    }
    return nil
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

public func makeGeminiQueryPlanRequest(
    programName: String,
    modelID: String = GeminiCatalog.defaultVisionModelID,
    apiKey: String
) throws -> GeminiHTTPRequest {
    let trimmed = programName.trimmingCharacters(in: .whitespacesAndNewlines)
    let systemInstruction = """
    You help a macOS loyalty card app find the cleanest loyalty card graphic for a program.
    CRITICAL: Preserve the EXACT spelling of the program name in every query. NEVER translate, anglicize, respell, or autocorrect it (for example, keep "Bever" literally as "Bever", NEVER "Beaver").
    Provide 2 complementary plain unquoted search queries (NO double quotes inside queries and NO site: operators):
    1. Exact program name + official loyalty/membership card front (use the brand's local/native card term if non-English, e.g. "Bever klantenkaart", "Albert Heijn Bonuskaart", "IKEA Family card").
    2. Exact program name + clean official logo (e.g. "\(trimmed) logo").
    """
    let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "queries": [
                "type": "array",
                "items": ["type": "string"],
                "description": "Two complementary web image search queries preserving the exact program name spelling.",
            ],
        ],
        "required": ["queries"],
    ]
    return try makeGeminiInteractionRequest(
        modelID: modelID,
        apiKey: apiKey,
        systemInstruction: systemInstruction,
        input: "Loyalty program name (keep exact spelling): \(trimmed)",
        responseFormat: [
            "type": "text",
            "mime_type": "application/json",
            "schema": schema,
        ],
        maxOutputTokens: 1024,
        timeout: 25
    )
}

public func makeGeminiVisualRankRequest(
    programName: String,
    candidates: [ZenImageInput],
    modelID: String = GeminiCatalog.defaultVisionModelID,
    apiKey: String
) throws -> GeminiHTTPRequest {
    guard !candidates.isEmpty else { throw GeminiError.invalidResponse }
    let trimmed = programName.trimmingCharacters(in: .whitespacesAndNewlines)
    let systemInstruction = """
    Each attached image is an actual rendered preview of a printed loyalty card for "\(trimmed)" (already center-cropped to ID-1 card size with the white barcode strip and name overlaid).
    Score each rendered card preview on 3 criteria:
    - brand (0-40): Must match the EXACT brand name "\(trimmed)" (0 if wrong brand, unrelated, or a translation/lookalike spelling such as "Beaver" when asked for "Bever").
    - clean (0-35): Looks clean, sharp, and uncluttered with the barcode strip (penalize busy/noisy backgrounds, clipped logos, watermarks, or hand-held photos).
    - fit (0-25): Looks like a sharp, well-composed loyalty card front — BOTH clean official card designs AND clean, well-framed brand logos on an uncluttered background score high here (penalize clipped/cut-off logos, tiny unreadable icons, or random storefronts).
    Include every candidate index from 0 to \(max(0, candidates.count - 1)) sorted best to worst, with a short 3-6 word reason.
    """

    let metadataLines = candidates.map { item in
        let ratio = item.pixelHeight > 0 ? String(format: "%.2f", Double(item.pixelWidth) / Double(item.pixelHeight)) : "?"
        let cleanTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let titlePart = cleanTitle.isEmpty ? "untitled" : cleanTitle
        return "Candidate \(item.index): \(item.pixelWidth)x\(item.pixelHeight) (aspect \(ratio)) — \(titlePart)"
    }.joined(separator: "\n")

    var inputBlocks: [[String: Any]] = [
        [
            "type": "text",
            "text": """
            Program: \(trimmed)
            Candidates attached in index order:
            \(metadataLines)
            """,
        ],
    ]
    for item in candidates {
        inputBlocks.append(["type": "text", "text": "Candidate \(item.index):"])
        inputBlocks.append([
            "type": "image",
            "data": item.jpegBase64,
            "mime_type": "image/jpeg",
        ])
    }

    let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "ranked": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": [
                        "index": ["type": "integer"],
                        "brand": ["type": "integer"],
                        "clean": ["type": "integer"],
                        "fit": ["type": "integer"],
                        "reason": ["type": "string"],
                    ],
                    "required": ["index", "brand", "clean", "fit", "reason"],
                ],
            ],
        ],
        "required": ["ranked"],
    ]

    return try makeGeminiInteractionRequest(
        modelID: modelID,
        apiKey: apiKey,
        systemInstruction: systemInstruction,
        input: inputBlocks,
        responseFormat: [
            "type": "text",
            "mime_type": "application/json",
            "schema": schema,
        ],
        maxOutputTokens: 4096,
        timeout: 60
    )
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
        encodedImages.append((idx, title, jpeg.base64EncodedString()))
    }

    let systemInstruction = """
    You extract structured loyalty card details from one or more photos or screenshots of a physical or digital loyalty/membership card.
    Rules:
    - If multiple images are attached, they show different sides (front and back) of the SAME loyalty card; combine details visible on either side (for example, member name or brand on the front with barcode/number on the back).
    - programName: official brand/program name (e.g. "Albert Heijn", "IKEA Family", "Flying Blue"), max 80 characters.
    - memberName: cardholder's name if printed on either side of the card, otherwise null. Never invent a name.
    - cardNumber: membership/card number using printable ASCII only (spaces and hyphens allowed), max 48 characters. If a machine-decoded barcode value is supplied below, treat its characters as authoritative; you may include visual spacing printed on the card only if removing spaces matches the decoded barcode exactly.
    - expiryMonth & expiryYear: provide both if an expiry / valid-thru date is visible on either side (expand 2-digit years like 08/28 to 2028), otherwise set both to null.
    - Set any field that is not clearly visible to null. Do not guess or fabricate values.
    """

    let barcodeNote = detectedBarcodes.isEmpty
        ? "On-device barcode scanner: no barcode detected."
        : "On-device barcode scanner decoded: \(detectedBarcodes.joined(separator: ", "))"

    let sideNote: String
    if encodedImages.count > 1 {
        let sideLabels = encodedImages.map { "Side \($0.index): \($0.title)" }.joined(separator: "\n")
        sideNote = """
        Extract and combine the loyalty card fields from the attached front and back card images:
        \(sideLabels)
        """
    } else {
        sideNote = "Extract the loyalty card fields from the attached image."
    }

    var inputBlocks: [[String: Any]] = [
        ["type": "text", "text": "\(sideNote)\n\(barcodeNote)"],
    ]
    for item in encodedImages {
        inputBlocks.append(["type": "text", "text": "\(item.title):"])
        inputBlocks.append([
            "type": "image",
            "data": item.jpegBase64,
            "mime_type": "image/jpeg",
        ])
    }

    let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "programName": ["type": ["string", "null"], "description": "Official brand or loyalty program name, or null."],
            "memberName": ["type": ["string", "null"], "description": "Printed cardholder name, or null."],
            "cardNumber": ["type": ["string", "null"], "description": "Printable ASCII membership/card number, or null."],
            "expiryMonth": ["type": ["integer", "null"], "description": "Expiry month 1-12, or null."],
            "expiryYear": ["type": ["integer", "null"], "description": "4-digit expiry year, or null."],
        ],
        "required": ["programName", "memberName", "cardNumber", "expiryMonth", "expiryYear"],
    ]

    return try makeGeminiInteractionRequest(
        modelID: modelID,
        apiKey: apiKey,
        systemInstruction: systemInstruction,
        input: inputBlocks,
        responseFormat: [
            "type": "text",
            "mime_type": "application/json",
            "schema": schema,
        ],
        maxOutputTokens: 1536,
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
    You are a brand design researcher helping a loyalty card app create recognizable, on-brand card artwork.
    Use Google Search to inspect the real brand and loyalty program "\(trimmed)" (preserve the EXACT spelling; never translate or respell it).
    Summarize its authentic visual identity concisely so an image generator can reproduce familiar brand cues:
    - colors: 2 to 4 signature brand colors (include hex codes or exact color names, e.g. "Albert Heijn cyan blue (#00ADE6)", "white", "deep navy").
    - typography: wordmark/font style (serif vs geometric sans-serif, weight, casing, distinctive letterforms).
    - logoDescription: concise visual description of the official logo mark, emblem, or icon.
    - designCues: familiar patterns, shapes, or layout style used on its official loyalty card, app, or storefronts.
    If the brand is obscure or personal and not found on the web, infer a tasteful, fitting visual direction from the name without inventing false facts.
    """

    let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "colors": [
                "type": "array",
                "items": ["type": "string"],
                "description": "2-4 signature brand colors.",
            ],
            "typography": [
                "type": "string",
                "description": "Brand wordmark and font style.",
            ],
            "logoDescription": [
                "type": "string",
                "description": "Visual description of the official logo or emblem.",
            ],
            "designCues": [
                "type": "string",
                "description": "Recognizable visual motifs or loyalty card styling cues.",
            ],
        ],
        "required": ["colors", "typography", "logoDescription", "designCues"],
    ]

    return try makeGeminiInteractionRequest(
        modelID: modelID,
        apiKey: apiKey,
        systemInstruction: systemInstruction,
        input: "Research the official brand colors, typography, logo, and loyalty card styling for: \(trimmed)",
        tools: [["type": "google_search"]],
        responseFormat: [
            "type": "text",
            "mime_type": "application/json",
            "schema": schema,
        ],
        maxOutputTokens: 1024,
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
    references: [GeminiArtworkReference] = [],
    brandBrief: GeminiBrandStyleBrief? = nil,
    useGoogleSearch: Bool = true,
    modelID: String = GeminiCatalog.defaultImageModelID,
    apiKey: String
) throws -> GeminiHTTPRequest {
    let trimmedProgram = programName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedProgram.isEmpty else { throw GeminiError.invalidResponse }

    let clampedRefs = Array(references.prefix(3))
    let groundingTools = useGoogleSearch ? geminiImageGroundingTools(forModelID: modelID) : nil

    let trimmedStyle = stylePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
    let styleClause = trimmedStyle.isEmpty
        ? "Keep the design faithful to the brand's authentic modern retail loyalty-card visual identity."
        : "Apply this extra user style direction while preserving the brand's recognizable colors, logo cues, and typography feel: \(trimmedStyle)."

    var brandContextSections: [String] = []
    if groundingTools != nil {
        brandContextSections.append(
            "First use Google Search / Image Search to inspect the real brand \"\(trimmedProgram)\" (exact spelling — NEVER translate or respell it): study its official logo, signature color palette, wordmark typography, and loyalty/membership card styling."
        )
    }
    if let brandBrief, !brandBrief.isEmpty {
        brandContextSections.append("Verified brand design cues from web search:\n\(brandBrief.promptSummary)")
    }
    if !clampedRefs.isEmpty {
        let refDescriptions = clampedRefs.enumerated().map { idx, ref in
            let cleanTitle = ref.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return "Reference \(idx + 1): \(cleanTitle.isEmpty ? "brand visual reference" : cleanTitle)"
        }.joined(separator: "\n")
        brandContextSections.append("""
        Visual web-search references for "\(trimmedProgram)" are attached below. Draw directly from their authentic color palette, font/wordmark style, logo mark, and visual motifs so the card is immediately recognizable to someone who knows "\(trimmedProgram)":
        \(refDescriptions)
        """)
    }

    let brandBlock = brandContextSections.isEmpty ? "" : "\n" + brandContextSections.joined(separator: "\n\n") + "\n"

    let prompt = """
    Create a crisp, print-ready, full-bleed edge-to-edge loyalty card background artwork for "\(trimmedProgram)".\(brandBlock)
    Brand recognition requirements:
    - Preserve the EXACT spelling of "\(trimmedProgram)" on any wordmark or label (never anglicize or respell it).
    - Use the program's familiar signature brand colors, typography/wordmark character, logo/emblem cues, and distinctive graphic motifs so a user recognizes "\(trimmedProgram)" immediately at a glance in their wallet.
    - \(styleClause)

    Layout requirements:
    - Compose the main emblem, recognizable wordmark "\(trimmedProgram)", and primary brand visual identity comfortably inside the upper 60% of the frame with generous margins from the left, right, and top edges.
    - Keep the bottom 35% of the frame visually calm, smooth, and uncluttered (a clean solid or soft gradient continuation of the brand background) so a printed white barcode strip and member name overlay sit cleanly over it without clipping any artwork or text.
    - Flat, straight-on, edge-to-edge graphic design filling 100% of the canvas — NO rounded card borders, NO mockup table, NO drop shadows, NO perspective tilt.
    - Do NOT draw any barcode, QR code, card number, expiry date, chip, magnetic stripe, or person's name.
    """

    let input: Any
    if clampedRefs.isEmpty {
        input = prompt
    } else {
        var blocks: [[String: Any]] = [["type": "text", "text": prompt]]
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
        input = blocks
    }

    return try makeGeminiInteractionRequest(
        modelID: modelID,
        apiKey: apiKey,
        systemInstruction: nil,
        input: input,
        tools: groundingTools,
        responseFormat: [
            "type": "image",
            "aspect_ratio": "3:2",
            "image_size": "1K",
        ],
        maxOutputTokens: nil,
        timeout: 90
    )
}

public func makeGeminiRestoreArtworkRequest(
    image: CGImage,
    programName: String = "",
    memberName: String = "",
    modelID: String = GeminiCatalog.defaultImageModelID,
    apiKey: String
) throws -> GeminiHTTPRequest {
    guard let jpeg = makeVisionThumbnailJPEG(image, maxDimension: 1400, quality: 0.88) else {
        throw GeminiError.invalidResponse
    }

    let trimmedProgram = programName.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedMember = memberName.trimmingCharacters(in: .whitespacesAndNewlines)

    var detailClauses: [String] = []
    if !trimmedProgram.isEmpty {
        detailClauses.append("This card belongs to the loyalty program \"\(trimmedProgram)\" — preserve its exact brand logo, spelling, colors, and design.")
    }
    if !trimmedMember.isEmpty {
        detailClauses.append("Completely remove the printed cardholder name \"\(trimmedMember)\" and fill seamlessly with the card's background.")
    }

    let prompt = """
    Restore this scanned loyalty card photo into a crisp, clean, print-ready, full-bleed edge-to-edge card background graphic.
    \(detailClauses.joined(separator: " "))
    Restoration requirements:
    - Straighten to a flat, perfectly rectangular edge-to-edge graphic filling 100% of the frame (remove any table, fingers, rounded corner gaps, or outer borders).
    - Remove all glare, harsh reflections, shadows, dust, scratches, and camera grain while keeping logos and brand artwork razor-sharp and true to the original colors.
    - Remove any printed barcodes, QR codes, membership numbers, expiry dates, and cardholder names, seamlessly extending the card's natural background texture or color across the bottom 35% of the frame so the app can print a fresh barcode strip cleanly over it.
    - Keep the brand logo and main visual elements centered cleanly in the upper 60% of the canvas.
    """

    let inputBlocks: [[String: Any]] = [
        ["type": "text", "text": prompt],
        [
            "type": "image",
            "data": jpeg.base64EncodedString(),
            "mime_type": "image/jpeg",
        ],
    ]

    return try makeGeminiInteractionRequest(
        modelID: modelID,
        apiKey: apiKey,
        systemInstruction: nil,
        input: inputBlocks,
        responseFormat: [
            "type": "image",
            "aspect_ratio": "3:2",
            "image_size": "1K",
        ],
        maxOutputTokens: nil,
        timeout: 90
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
    var colors: [String]?
    var typography: String?
    var logoDescription: String?
    var designCues: String?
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
    if let maxOutputTokens {
        payload["generation_config"] = [
            "max_output_tokens": maxOutputTokens,
        ]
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
