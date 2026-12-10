import Foundation

/// Controls per-image vision token allocation across providers (Gemini `resolution`, OpenAI `detail`).
public enum AIImageDetail: String, Equatable, Sendable {
    case low
    case high
}

/// Provider-agnostic JSON Schema descriptor for structured LLM outputs.
public struct AIStructuredSchema {
    public let name: String
    public let schema: [String: Any]

    public init(name: String, schema: [String: Any]) {
        self.name = name
        self.schema = schema
    }
}

/// Shared, static system prompts and structured schemas used by both Direct Gemini and OpenCode Zen
/// so prompt behavior stays consistent and prefix-cacheable across providers.
public enum AIPrompts {
    // MARK: - Query Planning

    public static let queryPlanSystemPrompt = """
    You generate web image search queries for a macOS loyalty card app that prints clean ID-1 wallet cards.

    Given a loyalty program name in <program_name>, produce 2 complementary plain-text image search queries:
    1. Official card front query: combine the exact program name with the brand's real local/native loyalty card term when known (otherwise "loyalty card" or "membership card").
    2. Clean graphic query: combine the exact program name with a landscape/wordmark logo term (such as "logo" or "logo horizontal") to retrieve an uncluttered brand graphic when no official card front exists.

    Rules:
    - Keep the exact spelling of the program name verbatim in every query; foreign or brand-specific names must not be translated, anglicized, or autocorrected (for example, "Bever" stays "Bever", not "Beaver").
    - Output plain unquoted keywords only—omit double quotes and search operators like site:, because Brave Image Search returns sparse results with them.

    Examples:
    - Input: Bever -> ["Bever klantenkaart", "Bever logo horizontal"]
    - Input: Albert Heijn -> ["Albert Heijn Bonuskaart", "Albert Heijn logo"]
    - Input: Kroger -> ["Kroger Plus card", "Kroger logo horizontal"]
    """

    public static func queryPlanUserPrompt(programName: String) -> String {
        let trimmed = programName.trimmingCharacters(in: .whitespacesAndNewlines)
        return "<program_name>\(trimmed)</program_name>"
    }

    public static func queryPlanSchema(includeArrayBounds: Bool) -> AIStructuredSchema {
        var queriesProperty: [String: Any] = [
            "type": "array",
            "items": ["type": "string"],
            "description": "Two complementary plain-text web image search queries preserving the exact program name spelling.",
        ]
        if includeArrayBounds {
            queriesProperty["minItems"] = 2
            queriesProperty["maxItems"] = 2
        }
        return AIStructuredSchema(
            name: "loyalty_query_plan",
            schema: [
                "type": "object",
                "properties": [
                    "queries": queriesProperty,
                ],
                "required": ["queries"],
                "additionalProperties": false,
            ]
        )
    }

    // MARK: - Visual Candidate Ranking

    public static let visualRankSystemPrompt = visualRankSystemPrompt(for: .barcode)

    public static func visualRankSystemPrompt(for cardTemplate: CardTemplate) -> String {
        switch cardTemplate {
        case .barcode:
            return """
            You evaluate rendered ID-1 loyalty card previews for a macOS wallet card printer. Each image shows how a candidate graphic actually looks after center-cropping with the white barcode strip and member-name scrim overlaid.

            Evaluate every candidate in ascending index order (0, 1, ..., N-1). Judge primarily from the rendered card pixels; use the image title only as a secondary hint if no brand text is visible.

            For each candidate, first write a concise 3-6 word visual observation in "reason", then assign integer sub-scores using these calibrated anchors:
            - brand (0-40): Exact match to the requested program name (never accept translations or lookalikes such as "Beaver" for "Bever").
              - 0-15: Off-brand, unrelated photo, generic template, or misspelled/translated brand.
              - 20-30: Correct brand, but generic photo, storefront, or secondary visual.
              - 31-40: Unmistakably the exact brand's official card design or crisp logo.
            - clean (0-35): Visual polish alongside the white barcode strip and member-name scrim.
              - 0-15: Cluttered, noisy, watermarked, blurry, or a hand-held/skewed photo.
              - 16-27: Usable with minor background noise or contrast issues.
              - 28-35: Crisp, flat, uncluttered, and high-contrast with the bottom overlay.
            - fit (0-25): Composition and framing in the visible upper card area.
              - 0-10: Clipped/cut-off logo, tiny unreadable icon, or random storefront.
              - 11-18: Acceptable framing with minor crowding near edges or overlay.
              - 19-25: Well-balanced official card front or cleanly centered brand logo/wordmark.
            """
        case .qrCode:
            return """
            You evaluate rendered ID-1 QR loyalty card previews for a macOS wallet card printer. Each image shows how a candidate graphic actually looks after center-cropping into the square left artwork panel (left 60% of the card), with the dark member-name scrim at the bottom-left and the solid white QR code panel along the right 40%.

            Evaluate every candidate in ascending index order (0, 1, ..., N-1). Judge primarily from the rendered card pixels; use the image title only as a secondary hint if no brand text is visible.

            For each candidate, first write a concise 3-6 word visual observation in "reason", then assign integer sub-scores using these calibrated anchors:
            - brand (0-40): Exact match to the requested program name (never accept translations or lookalikes such as "Beaver" for "Bever").
              - 0-15: Off-brand, unrelated photo, generic template, or misspelled/translated brand.
              - 20-30: Correct brand, but generic photo, storefront, or secondary visual.
              - 31-40: Unmistakably the exact brand's official card design or crisp logo.
            - clean (0-35): Visual polish alongside the white right-hand QR panel and bottom-left member-name scrim.
              - 0-15: Cluttered, noisy, watermarked, blurry, or a hand-held/skewed photo.
              - 16-27: Usable with minor background noise or contrast issues.
              - 28-35: Crisp, flat, uncluttered, and high-contrast beside the QR panel and bottom-left overlay.
            - fit (0-25): Composition and framing in the visible square left artwork panel (without slicing off left/right edges of the logo).
              - 0-10: Clipped/cut-off logo or wordmark, tiny unreadable icon, or random storefront.
              - 11-18: Acceptable framing with minor crowding near the square panel edges or bottom-left scrim.
              - 19-25: Well-balanced brand emblem, square badge, or cleanly centered logo/wordmark inside the left artwork panel.
            """
        }
    }

    public static func visualRankCandidateLabel(_ item: ZenImageInput) -> String {
        let ratio = item.pixelHeight > 0 ? String(format: "%.2f", Double(item.pixelWidth) / Double(item.pixelHeight)) : "?"
        let cleanTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let titlePart = cleanTitle.isEmpty ? "untitled" : cleanTitle
        return "Candidate \(item.index): \(item.pixelWidth)x\(item.pixelHeight) (aspect \(ratio)) — \(titlePart)"
    }

    public static func visualRankClosingPrompt(programName: String, candidateCount: Int) -> String {
        let trimmed = programName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lastIndex = max(0, candidateCount - 1)
        return """
        Based on the preceding \(candidateCount) rendered card previews for <program_name>\(trimmed)</program_name>, evaluate every candidate from index 0 to \(lastIndex) in ascending index order.
        """
    }

    public static func visualRankSchema() -> AIStructuredSchema {
        AIStructuredSchema(
            name: "loyalty_visual_ranking",
            schema: [
                "type": "object",
                "properties": [
                    "ranked": [
                        "type": "array",
                        "description": "Evaluation of every candidate in ascending index order (0 through N-1).",
                        "items": [
                            "type": "object",
                            "properties": [
                                "index": [
                                    "type": "integer",
                                    "description": "Zero-based candidate index.",
                                ],
                                "reason": [
                                    "type": "string",
                                    "description": "Concise 3-6 word visual observation of the rendered card preview.",
                                ],
                                "brand": [
                                    "type": "integer",
                                    "description": "Exact brand match score from 0 to 40 (0-15 off-brand, 20-30 secondary, 31-40 official card or crisp logo).",
                                ],
                                "clean": [
                                    "type": "integer",
                                    "description": "Cleanliness and visual polish score from 0 to 35 alongside the barcode strip.",
                                ],
                                "fit": [
                                    "type": "integer",
                                    "description": "Card-front framing and composition score from 0 to 25.",
                                ],
                            ],
                            "required": ["index", "reason", "brand", "clean", "fit"],
                            "additionalProperties": false,
                        ],
                    ],
                ],
                "required": ["ranked"],
                "additionalProperties": false,
            ]
        )
    }

    // MARK: - Card Field Extraction (OCR)

    public static let cardExtractionSystemPrompt = """
    You extract structured loyalty card details from one or more photos or screenshots of a physical or digital loyalty/membership card. Multiple attached images show different sides (front and back) of the same card—combine fields visible across all sides into one record.

    Field rules:
    - programName: Official brand or loyalty program name, preserving exact spelling and accents (e.g. "Albert Heijn", "IKEA Family", "Flying Blue"), max 80 characters. Exclude taglines, slogans, website URLs, and phone numbers.
    - memberName: Actual person's name printed on either side of the card, preserving exact spelling and accents; otherwise null. Exclude generic labels ("Valued Member", "Cardholder"), membership tiers ("Gold", "VIP"), and store or program names.
    - cardNumber: Membership or loyalty number using printable ASCII only (spaces and hyphens allowed), max 48 characters. Exclude phone numbers, postal codes, URLs, and short 3-4 digit PIN or security codes.
      - When <detected_barcodes> contains machine-decoded value(s), choose the value corresponding to the membership barcode (ignoring web URLs) and treat its exact characters as authoritative; keep visual spacing printed on the card only if removing spaces matches that decoded barcode verbatim.
    - expiryMonth & expiryYear: Integer month (1-12) and 4-digit year (expand 2-digit years like 08/28 to 2028) only for an explicit expiration date ("Expires", "Valid Thru", "Exp", "Geldig t/m"). Ignore "Member Since", "Valid From", or issue dates. If either part is absent, set both to null.
    - Grounding: Set any missing, obscured, or unreadable field to null rather than guessing.
    """

    public static func cardSideTitle(index: Int, totalCount: Int) -> String {
        if totalCount == 1 {
            return "Scanned loyalty card"
        } else if index == 0 {
            return "Scanned loyalty card (back / barcode side)"
        } else if index == 1 {
            return "Scanned loyalty card (front / artwork side)"
        } else {
            return "Scanned loyalty card (side \(index + 1))"
        }
    }

    public static func cardExtractionClosingPrompt(sideCount: Int, detectedBarcodes: [String]) -> String {
        let barcodeBlock = detectedBarcodes.isEmpty
            ? "none"
            : detectedBarcodes.joined(separator: "\n")
        let scope = sideCount > 1
            ? "the preceding front and back card images"
            : "the preceding card image"
        return """
        <detected_barcodes>
        \(barcodeBlock)
        </detected_barcodes>

        Based on \(scope) and decoded barcode data, extract and combine the loyalty card fields.
        """
    }

    public static func cardExtractionSchema(useAnyOfNullability: Bool) -> AIStructuredSchema {
        func nullable(_ baseType: String, description: String) -> [String: Any] {
            if useAnyOfNullability {
                return [
                    "anyOf": [
                        ["type": baseType],
                        ["type": "null"],
                    ],
                    "description": description,
                ]
            }
            return [
                "type": [baseType, "null"],
                "description": description,
            ]
        }

        return AIStructuredSchema(
            name: "loyalty_card_extraction",
            schema: [
                "type": "object",
                "properties": [
                    "programName": nullable("string", description: "Official brand or loyalty program name, or null."),
                    "memberName": nullable("string", description: "Printed cardholder's personal name (never a tier or generic label), or null."),
                    "cardNumber": nullable("string", description: "Printable ASCII membership/card number, or null."),
                    "expiryMonth": nullable("integer", description: "Explicit expiration month 1-12 (ignoring Member Since / issue dates), or null."),
                    "expiryYear": nullable("integer", description: "4-digit explicit expiration year (ignoring Member Since / issue dates), or null."),
                ],
                "required": ["programName", "memberName", "cardNumber", "expiryMonth", "expiryYear"],
                "additionalProperties": false,
            ]
        )
    }

    // MARK: - Zen JSON Reminder Helper

    public static func zenSystemPrompt(_ base: String, jsonFormatHint: String) -> String {
        """
        \(base)

        Return only a valid JSON object matching this shape (no markdown fences or commentary):
        \(jsonFormatHint)
        """
    }
}
