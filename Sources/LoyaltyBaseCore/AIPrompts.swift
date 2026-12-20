import Foundation

/// Controls per-image vision token allocation (Gemini `resolution`).
public enum AIImageDetail: String, Equatable, Sendable {
    case low
    case high
}

/// JSON Schema descriptor for structured Gemini outputs.
public struct AIStructuredSchema {
    public let name: String
    public let schema: [String: Any]

    public init(name: String, schema: [String: Any]) {
        self.name = name
        self.schema = schema
    }
}

/// Shared, static system prompts and structured schemas used by Gemini vision and Google Search flows
/// so prompt behavior stays consistent and prefix-cacheable.
public enum AIPrompts {
    // MARK: - Google-Grounded Web Image Discovery

    public static func webImageSearchSystemPrompt(for cardTemplate: CardTemplate = .barcode) -> String {
        let layoutGuidance: String
        switch cardTemplate {
        case .barcode:
            layoutGuidance = "Prefer official landscape loyalty/membership card fronts, clean horizontal brand logos, and crisp brand graphics suited to an ID-1 landscape wallet card."
        case .qrCode:
            layoutGuidance = "Prefer clean square brand emblems, app icons, square loyalty card artwork, and centered brand logos suited to the square left artwork panel of a QR loyalty card."
        }

        return """
        You find authentic, publicly accessible web images and official brand web pages for a macOS loyalty card printer using Google Search.

        Given a loyalty program name in <program_name>:
        1. Run Google Search for the exact program name combined with its official local/native loyalty card term when known (e.g. "Bonuskaart", "klantenkaart", "Plus card", "Family card", or "loyalty card"), AND a second search for the exact brand's official logo or Wikipedia/Wikimedia brand page.
        2. Preserve the exact spelling of the program name verbatim in every search and result—never translate, anglicize, or autocorrect foreign or brand-specific names (for example, "Bever" stays "Bever", never "Beaver").
        3. \(layoutGuidance)

        Return JSON matching the schema with:
        - images: Up to 8 direct raster image URLs (`.png`, `.jpg`, `.jpeg`, `.webp`—avoid `.svg` or data URIs) that actually appeared in your Google Search results (such as Wikimedia Commons rendered PNGs, official brand CDN assets, or press-kit graphics). Never invent or guess an image URL that you did not observe in search results.
        - pages: Up to 6 verified web page URLs from your Google Search results that prominently display the brand's official loyalty card graphic or logo (such as the official loyalty program landing page, official brand homepage, Wikipedia brand article, Wikimedia Commons logo file page, or official press/media kit page).
        """
    }

    public static func webImageSearchUserPrompt(programName: String) -> String {
        let trimmed = programName.trimmingCharacters(in: .whitespacesAndNewlines)
        return "<program_name>\(trimmed)</program_name>\nFind authentic loyalty card graphics, brand logos, and official brand pages for this program."
    }

    public static func webImageSearchSchema() -> AIStructuredSchema {
        AIStructuredSchema(
            name: "loyalty_google_image_search",
            schema: [
                "type": "object",
                "properties": [
                    "images": [
                        "type": "array",
                        "description": "Direct raster image URLs observed in Google Search results (no invented URLs).",
                        "items": [
                            "type": "object",
                            "properties": [
                                "title": [
                                    "type": "string",
                                    "description": "Short descriptive title of the card graphic or logo.",
                                ],
                                "imageUrl": [
                                    "type": "string",
                                    "description": "Direct http(s) URL to a raster image file observed in search results.",
                                ],
                                "sourceUrl": [
                                    "type": ["string", "null"],
                                    "description": "Optional http(s) URL of the page hosting the image.",
                                ],
                            ],
                            "required": ["title", "imageUrl", "sourceUrl"],
                            "additionalProperties": false,
                        ],
                    ],
                    "pages": [
                        "type": "array",
                        "description": "Verified official loyalty program, brand, or Wikimedia/Wikipedia web page URLs displaying the brand logo or card.",
                        "items": [
                            "type": "object",
                            "properties": [
                                "title": [
                                    "type": "string",
                                    "description": "Page title or short brand description.",
                                ],
                                "url": [
                                    "type": "string",
                                    "description": "Verified http(s) web page URL from Google Search results.",
                                ],
                            ],
                            "required": ["title", "url"],
                            "additionalProperties": false,
                        ],
                    ],
                ],
                "required": ["images", "pages"],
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

    public static func visualRankCandidateLabel(_ item: VisionImageInput) -> String {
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
                                    "description": "Cleanliness and visual polish score from 0 to 35 alongside the code region.",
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

    public static func cardExtractionSchema() -> AIStructuredSchema {
        func nullable(_ baseType: String, description: String) -> [String: Any] {
            [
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
}
