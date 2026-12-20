import CoreGraphics
import Foundation
import XCTest
@testable import LoyaltyBaseCore

final class GeminiTests: XCTestCase {
    func testCatalogDefaultsAndResolution() {
        XCTAssertEqual(GeminiCatalog.defaultVisionModelID, "gemini-4-hydrogen")
        XCTAssertEqual(GeminiCatalog.defaultImageModelID, "gemini-nano-banana-3")
        XCTAssertEqual(GeminiCatalog.decisionModelID, "gemini-decision-2")
        XCTAssertEqual(GeminiCatalog.interactionsAPIRevision, "2026-05-20")
        XCTAssertEqual(
            GeminiCatalog.interactionsURL.absoluteString,
            "https://generativelanguage.googleapis.com/v1beta/interactions"
        )
        XCTAssertEqual(
            GeminiCatalog.decisionsURL.absoluteString,
            "https://generativelanguage.googleapis.com/v1beta/decisions"
        )

        XCTAssertEqual(GeminiCatalog.resolveVisionModel(id: "").id, "gemini-4-hydrogen")
        XCTAssertEqual(GeminiCatalog.resolveVisionModel(id: "gemini-3.5-flash-lite").name, "Gemini 3.5 Flash-Lite")
        XCTAssertEqual(GeminiCatalog.resolveVisionModel(id: "gemini-4-carbon").name, "Gemini 4 Carbon")
        // Deprecated models automatically migrate to current replacements
        XCTAssertEqual(GeminiCatalog.resolveVisionModel(id: "gemini-4-argon").id, "gemini-4-carbon")
        XCTAssertEqual(GeminiCatalog.resolveVisionModel(id: "gemini-2.5-flash").id, "gemini-4-hydrogen")
        XCTAssertEqual(GeminiCatalog.resolveVisionModel(id: "gemini-2.5-flash-lite").id, "gemini-3.5-flash-lite")
        XCTAssertEqual(GeminiCatalog.resolveVisionModel(id: "gemini-custom-test").name, "gemini-custom-test")

        XCTAssertEqual(GeminiCatalog.resolveImageModel(id: "").id, "gemini-nano-banana-3")
        XCTAssertEqual(GeminiCatalog.resolveImageModel(id: "").name, "Nano Banana 3")
        XCTAssertEqual(GeminiCatalog.resolveImageModel(id: "gemini-nano-banana-2.1").id, "gemini-nano-banana-2.1")
        XCTAssertEqual(GeminiCatalog.resolveImageModel(id: "gemini-nano-banana-2.1").name, "Nano Banana 2.1")
        XCTAssertEqual(GeminiCatalog.resolveImageModel(id: "gemini-3.1-flash-image").id, "gemini-nano-banana-3")
        XCTAssertEqual(GeminiCatalog.resolveImageModel(id: "imagen-4.0-generate-001").id, "gemini-nano-banana-3")
        XCTAssertEqual(GeminiCatalog.resolveImageModel(id: "gemini-3-pro-image").name, "Nano Banana Pro")
        XCTAssertEqual(GeminiCatalog.resolveImageModel(id: "gemini-custom-image").name, "gemini-custom-image")
    }

    func testResolveGeminiAPIKeyPrefersKeychainThenEnvVars() {
        XCTAssertEqual(
            resolveGeminiAPIKey(
                keychainToken: "kc_key",
                environment: ["GEMINI_AI_API_KEY": "env_ai_key", "GEMINI_API_KEY": "env_key"]
            ),
            GeminiAPIKeyResolution(key: "kc_key", source: "Keychain")
        )
        XCTAssertEqual(
            resolveGeminiAPIKey(
                keychainToken: "   ",
                environment: ["GEMINI_AI_API_KEY": " env_ai_key ", "GEMINI_API_KEY": "env_key"]
            ),
            GeminiAPIKeyResolution(key: "env_ai_key", source: "GEMINI_AI_API_KEY")
        )
        XCTAssertEqual(
            resolveGeminiAPIKey(
                keychainToken: nil,
                environment: ["GEMINI_API_KEY": "env_key"]
            ),
            GeminiAPIKeyResolution(key: "env_key", source: "GEMINI_API_KEY")
        )
        XCTAssertNil(resolveGeminiAPIKey(keychainToken: nil, environment: [:]))
    }

    func testLiveGeminiInteractionsEndToEndIfEnabled() async throws {
        guard ProcessInfo.processInfo.environment["LOYALTYBASE_RUN_LIVE_GEMINI_TESTS"] == "1" else {
            return
        }
        let resolved = try XCTUnwrap(
            resolveGeminiAPIKey(keychainToken: nil),
            "GEMINI_AI_API_KEY or GEMINI_API_KEY must be set when LOYALTYBASE_RUN_LIVE_GEMINI_TESTS=1"
        )

        // 1. Google-Search-grounded image discovery with gemini-4-hydrogen
        let searchReq = try makeGeminiWebImageSearchRequest(
            programName: "Bever",
            modelID: GeminiCatalog.defaultVisionModelID,
            apiKey: resolved.key
        )
        let (qStatus, qData) = try await performLive(searchReq)
        let searchResult = extractGeminiWebImageSearch(status: qStatus, body: qData, programName: "Bever")
        guard case let .success(found) = searchResult else {
            return XCTFail("Web image search failed HTTP \(qStatus): \(searchResult) body=\(String(data: qData.prefix(500), encoding: .utf8) ?? "")")
        }
        XCTAssertFalse(found.imageCandidates.isEmpty && found.sourcePages.isEmpty, "Expected grounded images or pages for Bever")

        // 2. Card extraction with gemini-4-hydrogen on a rendered ID-1 card
        let syntheticCard = renderCard(
            CardFace(
                image: solidImage(width: 400, height: 250),
                memberName: "Alex Lind",
                expiryDisplay: "08/2028",
                displayNumber: "2621 1000 0000 4"
            ),
            pixelsPerMillimetre: 6
        )
        let extractReq = try makeGeminiCardExtractionRequest(
            images: [syntheticCard],
            detectedBarcodes: ["2621100000004"],
            modelID: GeminiCatalog.defaultVisionModelID,
            apiKey: resolved.key
        )
        let (eStatus, eData) = try await performLive(extractReq)
        let eTextResult = extractGeminiInteractionText(status: eStatus, body: eData)
        guard case let .success(eText) = eTextResult else {
            return XCTFail("Card extraction failed HTTP \(eStatus): \(eTextResult) body=\(String(data: eData.prefix(500), encoding: .utf8) ?? "")")
        }
        let extracted = try XCTUnwrap(parseCardExtraction(from: eText, detectedBarcodes: ["2621100000004"]))
        XCTAssertEqual(extracted.memberName, "Alex Lind")
        XCTAssertEqual(extracted.expiryMonth, 8)
        XCTAssertEqual(extracted.expiryYear, 2028)
        XCTAssertEqual(barcodePayload(displayNumber: extracted.cardNumber ?? ""), "2621100000004")

        // 3. Artwork generation with gemini-nano-banana-3 (3:2, 1K, opaque)
        let artReq = try makeGeminiCardArtworkRequest(
            programName: "Nordic Coffee Club",
            stylePrompt: "minimalist warm terracotta",
            modelID: GeminiCatalog.defaultImageModelID,
            apiKey: resolved.key
        )
        let (aStatus, aData) = try await performLive(artReq)
        let aImgResult = extractGeminiInteractionImage(status: aStatus, body: aData)
        guard case let .success(generated) = aImgResult else {
            return XCTFail("Artwork generation failed HTTP \(aStatus): \(aImgResult) body=\(String(data: aData.prefix(500), encoding: .utf8) ?? "")")
        }
        let preparedArt = try XCTUnwrap(prepareImage(generated.data))
        let decodedArt = try XCTUnwrap(decodeImage(preparedArt.data))
        XCTAssertGreaterThan(decodedArt.width, decodedArt.height, "Expected landscape 3:2 card artwork, got \(decodedArt.width)x\(decodedArt.height)")

        // 4. Scan restoration with gemini-nano-banana-3
        let restoreReq = try makeGeminiRestoreArtworkRequest(
            image: syntheticCard,
            programName: "Nordic Coffee Club",
            memberName: "Alex Lind",
            modelID: GeminiCatalog.defaultImageModelID,
            apiKey: resolved.key
        )
        let (rStatus, rData) = try await performLive(restoreReq)
        let rImgResult = extractGeminiInteractionImage(status: rStatus, body: rData)
        guard case let .success(restored) = rImgResult else {
            return XCTFail("Artwork restore failed HTTP \(rStatus): \(rImgResult) body=\(String(data: rData.prefix(500), encoding: .utf8) ?? "")")
        }
        let preparedRestore = try XCTUnwrap(prepareImage(restored.data))
        let decodedRestore = try XCTUnwrap(decodeImage(preparedRestore.data))
        XCTAssertGreaterThan(decodedRestore.width, decodedRestore.height)
    }

    private func performLive(_ req: GeminiHTTPRequest) async throws -> (Int, Data) {
        var urlRequest = URLRequest(url: req.url, timeoutInterval: req.timeout)
        urlRequest.httpMethod = "POST"
        urlRequest.httpBody = req.body
        for (header, value) in req.headers {
            urlRequest.setValue(value, forHTTPHeaderField: header)
        }
        let (data, response) = try await URLSession.shared.data(for: urlRequest)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (status, data)
    }

    func testWebImageSearchRequestUsesGoogleSearchToolAndStructuredSchema() throws {
        XCTAssertThrowsError(try makeGeminiWebImageSearchRequest(programName: "   ", apiKey: "AIzaTestKey123"))

        let request = try makeGeminiWebImageSearchRequest(
            programName: "Albert Heijn",
            modelID: "gemini-4-hydrogen",
            apiKey: "  AIzaTestKey123  "
        )
        XCTAssertEqual(request.url.absoluteString, "https://generativelanguage.googleapis.com/v1beta/interactions")
        XCTAssertEqual(request.headers["x-goog-api-key"], "AIzaTestKey123")
        XCTAssertEqual(request.headers["Content-Type"], "application/json")
        XCTAssertEqual(request.headers["Api-Revision"], "2026-05-20")

        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "gemini-4-hydrogen")
        XCTAssertEqual(json["store"] as? Bool, false)
        let systemInstruction = try XCTUnwrap(json["system_instruction"] as? String)
        let otherReq = try makeGeminiWebImageSearchRequest(
            programName: "Stena Line",
            modelID: "gemini-4-hydrogen",
            apiKey: "AIzaTestKey123"
        )
        let otherJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: otherReq.body) as? [String: Any])
        XCTAssertEqual(systemInstruction, otherJSON["system_instruction"] as? String, "System prompt should remain byte-identical across program names for prefix caching")
        XCTAssertFalse(systemInstruction.contains("Stena Line"))
        let inputText = try XCTUnwrap(json["input"] as? String)
        XCTAssertTrue(inputText.contains("<program_name>Albert Heijn</program_name>"))

        let tools = try XCTUnwrap(json["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.first?["type"] as? String, "google_search")

        let genConfig = try XCTUnwrap(json["generation_config"] as? [String: Any])
        XCTAssertEqual(genConfig["thinking_level"] as? String, "low")
        XCTAssertNil(genConfig["max_output_tokens"], "Gemini 4 should not set low hardcoded max_output_tokens")

        let format = try XCTUnwrap(json["response_format"] as? [String: Any])
        XCTAssertEqual(format["type"] as? String, "text")
        XCTAssertEqual(format["mime_type"] as? String, "application/json")
        let schema = try XCTUnwrap(format["schema"] as? [String: Any])
        XCTAssertEqual(schema["required"] as? [String], ["images", "pages"])
        XCTAssertEqual(schema["additionalProperties"] as? Bool, false)

        // Flash-Lite uses "minimal" thinking for low-latency Google-grounded image search
        let liteReq = try makeGeminiWebImageSearchRequest(
            programName: "Albert Heijn",
            modelID: "gemini-3.5-flash-lite",
            apiKey: "AIzaTestKey123"
        )
        let liteJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: liteReq.body) as? [String: Any])
        let liteConfig = try XCTUnwrap(liteJSON["generation_config"] as? [String: Any])
        XCTAssertEqual(liteConfig["thinking_level"] as? String, "minimal")

        // QR template request guides discovery toward square marks/badges
        let qrReq = try makeGeminiWebImageSearchRequest(
            programName: "Albert Heijn",
            cardTemplate: .qrCode,
            modelID: "gemini-4-hydrogen",
            apiKey: "AIzaTestKey123"
        )
        let qrJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: qrReq.body) as? [String: Any])
        let qrSys = try XCTUnwrap(qrJSON["system_instruction"] as? String)
        XCTAssertTrue(qrSys.contains("square left artwork panel"))
    }

    func testExtractGeminiWebImageSearchFiltersURLsMergesCitationsAndCapturesSuggestions() throws {
        let body = #"""
        {
          "id": "v1_search_1",
          "status": "completed",
          "steps": [
            {
              "type": "google_search_call",
              "id": "gs_1",
              "arguments": {"queries": ["Bever klantenkaart", "Bever logo"]}
            },
            {
              "type": "google_search_result",
              "call_id": "gs_1",
              "result": [
                {
                  "search_suggestions": "<div class=\"container\"><a href=\"https://www.google.com/search?q=Bever\">Bever</a></div>"
                }
              ]
            },
            {
              "type": "model_output",
              "content": [
                {
                  "type": "text",
                  "text": "{\"images\":[{\"title\":\"Beaver photo\",\"imageUrl\":\"https://example.com/beaver.jpg\",\"sourceUrl\":null},{\"title\":\"Bever SVG\",\"imageUrl\":\"https://www.bever.nl/logo.svg\",\"sourceUrl\":\"https://www.bever.nl\"},{\"title\":\"Bever Card\",\"imageUrl\":\"https://cdn.bever.nl/media/bever-card.png\",\"sourceUrl\":\"https://www.bever.nl/bever-card.html\"}],\"pages\":[{\"title\":\"Bever Card\",\"url\":\"https://www.bever.nl/bever-card.html\"}]}",
                  "annotations": [
                    {"type": "url_citation", "title": "Wikipedia Bever", "url": "https://nl.wikipedia.org/wiki/Bever_(winkel)"}
                  ]
                }
              ]
            }
          ]
        }
        """#.data(using: .utf8)!

        guard case let .success(output) = extractGeminiWebImageSearch(status: 200, body: body, programName: "Bever") else {
            return XCTFail("Expected web image search extraction success")
        }
        // SVG is excluded and exact brand ("Bever") is prioritized ahead of "Beaver"
        XCTAssertEqual(output.imageCandidates.map(\.imageURL.absoluteString), [
            "https://cdn.bever.nl/media/bever-card.png",
            "https://example.com/beaver.jpg",
        ])
        XCTAssertEqual(output.imageCandidates[0].sourcePageURL?.absoluteString, "https://www.bever.nl/bever-card.html")
        // Source pages merge structured pages + verified url_citation pages without duplicates
        XCTAssertEqual(output.sourcePages.map(\.url.absoluteString), [
            "https://www.bever.nl/bever-card.html",
            "https://nl.wikipedia.org/wiki/Bever_(winkel)",
        ])
        XCTAssertEqual(output.grounding.searchQueries, ["Bever klantenkaart", "Bever logo"])
        XCTAssertTrue(output.grounding.searchSuggestionsHTML?.contains("google.com/search") == true)
    }

    func testVisualRankRequestEmbedsInlineImagesAndSchema() throws {
        let candidates = [
            VisionImageInput(index: 0, title: "AH Bonuskaart", pixelWidth: 856, pixelHeight: 540, jpegBase64: "AAAA"),
            VisionImageInput(index: 1, title: "AH Logo", pixelWidth: 600, pixelHeight: 400, jpegBase64: "BBBB"),
        ]
        let request = try makeGeminiVisualRankRequest(
            programName: "Albert Heijn",
            candidates: candidates,
            modelID: "gemini-3.5-flash-lite",
            apiKey: "AIzaTest"
        )
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "gemini-3.5-flash-lite")
        XCTAssertEqual(json["store"] as? Bool, false)
        let systemInstruction = try XCTUnwrap(json["system_instruction"] as? String)
        XCTAssertFalse(systemInstruction.contains("Albert Heijn"), "Visual rank system prompt should remain static")

        let genConfig = try XCTUnwrap(json["generation_config"] as? [String: Any])
        XCTAssertEqual(genConfig["thinking_level"] as? String, "low")
        XCTAssertNil(genConfig["max_output_tokens"])

        let input = try XCTUnwrap(json["input"] as? [[String: Any]])
        let imageBlocks = input.filter { ($0["type"] as? String) == "image" }
        XCTAssertEqual(imageBlocks.count, 2)
        XCTAssertEqual(imageBlocks[0]["mime_type"] as? String, "image/jpeg")
        XCTAssertEqual(imageBlocks[0]["resolution"] as? String, "low")
        XCTAssertEqual(imageBlocks[0]["data"] as? String, "AAAA")
        XCTAssertEqual(imageBlocks[1]["resolution"] as? String, "low")
        XCTAssertEqual(imageBlocks[1]["data"] as? String, "BBBB")

        // Concluding instruction block appears after the images
        let closingText = try XCTUnwrap(input.last?["text"] as? String)
        XCTAssertTrue(closingText.contains("<program_name>Albert Heijn</program_name>"))
        XCTAssertTrue(closingText.contains("ascending index order"))

        let format = try XCTUnwrap(json["response_format"] as? [String: Any])
        XCTAssertEqual(format["mime_type"] as? String, "application/json")
        let schema = try XCTUnwrap(format["schema"] as? [String: Any])
        XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
    }

    func testDecisionVisualRankRequestAndCalibratedExtraction() throws {
        let candidates = [
            VisionImageInput(index: 0, title: "Random beaver photo", pixelWidth: 800, pixelHeight: 500, jpegBase64: "AAAA"),
            VisionImageInput(index: 1, title: "Bever klantenkaart", pixelWidth: 856, pixelHeight: 540, jpegBase64: "BBBB"),
            VisionImageInput(index: 2, title: "Bever logo", pixelWidth: 700, pixelHeight: 450, jpegBase64: "CCCC"),
        ]
        let request = try makeGeminiDecisionVisualRankRequest(
            programName: "Bever",
            candidates: candidates,
            apiKey: "  AIzaDecision  "
        )
        XCTAssertEqual(request.url.absoluteString, "https://generativelanguage.googleapis.com/v1beta/decisions")
        XCTAssertEqual(request.headers["x-goog-api-key"], "AIzaDecision")

        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "gemini-decision-2")

        let input = try XCTUnwrap(json["input"] as? [[String: Any]])
        let imageBlocks = input.filter { ($0["type"] as? String) == "image" }
        XCTAssertEqual(imageBlocks.count, 3)
        XCTAssertTrue(imageBlocks.allSatisfy { ($0["resolution"] as? String) == "low" })

        let questions = try XCTUnwrap(json["questions"] as? [String: [String: Any]])
        XCTAssertEqual(questions.count, 9)
        let q1Brand = try XCTUnwrap(questions["c1_brand"])
        XCTAssertEqual(q1Brand["type"] as? String, "score")
        XCTAssertEqual((q1Brand["criteria"] as? [String])?.count, 4)
        XCTAssertTrue((q1Brand["instructions"] as? String)?.contains("Candidate 1") == true)
        XCTAssertTrue((q1Brand["instructions"] as? String)?.contains("Bever") == true)

        // Parse calibrated Decision 2 answers:
        // Candidate 0 is very clean/well-framed but off-brand (brand score 0.3/3 -> 4/40 -> capped at 4)
        // Candidate 1 is an official card (2.9/3 brand, 2.8/3 clean, 2.7/3 fit -> ~94)
        // Candidate 2 is a clean logo (2.6/3 brand, 2.5/3 clean, 2.4/3 fit -> ~84)
        let responseBody = #"""
        {
          "answers": {
            "c0_brand": {"type": "score", "score": 0.3, "confidence": 0.91},
            "c0_clean": {"type": "score", "score": 2.9, "confidence": 0.94},
            "c0_fit":   {"type": "score", "score": 2.8, "confidence": 0.89},
            "c1_brand": {"type": "score", "score": 2.9, "confidence": 0.95},
            "c1_clean": {"type": "score", "score": 2.8, "confidence": 0.90},
            "c1_fit":   {"type": "score", "score": 2.7, "confidence": 0.88},
            "c2_brand": {"type": "score", "score": 2.6, "confidence": 0.82},
            "c2_clean": {"type": "score", "score": 2.5, "confidence": 0.84},
            "c2_fit":   {"type": "score", "score": 2.4, "confidence": 0.80}
          }
        }
        """#.data(using: .utf8)!

        guard case let .success(ranked) = extractGeminiDecisionVisualRanking(status: 200, body: responseBody, candidateCount: 3) else {
            return XCTFail("Expected decision ranking success")
        }
        XCTAssertEqual(ranked.map(\.index), [1, 2, 0])
        XCTAssertGreaterThanOrEqual(ranked[0].score, 90)
        XCTAssertLessThan(ranked[2].score, 10, "Off-brand card should be capped by the brand < 20 gate")
        XCTAssertEqual(ranked[2].reason, "Off-brand or unrelated graphic")
        XCTAssertEqual(ranked[0].reason, "Crisp on-brand card design")

        // Decision 2 clustering confidence breaks ties when expected scores match identically
        let tieBody = #"""
        {
          "answers": {
            "c0_brand": {"type": "score", "score": 2.5, "confidence": 0.60},
            "c0_clean": {"type": "score", "score": 2.5, "confidence": 0.60},
            "c0_fit":   {"type": "score", "score": 2.5, "confidence": 0.60},
            "c1_brand": {"type": "score", "score": 2.5, "confidence": 0.92},
            "c1_clean": {"type": "score", "score": 2.5, "confidence": 0.90},
            "c1_fit":   {"type": "score", "score": 2.5, "confidence": 0.88}
          }
        }
        """#.data(using: .utf8)!
        guard case let .success(tieRanked) = extractGeminiDecisionVisualRanking(status: 200, body: tieBody, candidateCount: 2) else {
            return XCTFail("Expected tie ranking success")
        }
        XCTAssertEqual(tieRanked.map(\.index), [1, 0])

        XCTAssertEqual(
            extractGeminiDecisionVisualRanking(status: 401, body: Data(), candidateCount: 3),
            .failure(.unauthorized)
        )
    }

    func testCardExtractionRequestSupportsTwoSidesAndNullableSchema() throws {
        let back = solidImage(width: 400, height: 250)
        let front = solidImage(width: 400, height: 250)
        let request = try makeGeminiCardExtractionRequest(
            images: [back, front],
            detectedBarcodes: ["2621100000004"],
            modelID: "gemini-4-hydrogen",
            apiKey: "AIzaScan"
        )
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        let genConfig = try XCTUnwrap(json["generation_config"] as? [String: Any])
        XCTAssertEqual(genConfig["thinking_level"] as? String, "low")
        XCTAssertNil(genConfig["max_output_tokens"])

        let input = try XCTUnwrap(json["input"] as? [[String: Any]])
        let imageBlocks = input.filter { ($0["type"] as? String) == "image" }
        XCTAssertEqual(imageBlocks.count, 2)
        XCTAssertTrue(imageBlocks.allSatisfy { ($0["resolution"] as? String) == "high" })

        let textJoined = input.compactMap { $0["text"] as? String }.joined(separator: "\n")
        XCTAssertTrue(textJoined.contains("2621100000004"))
        XCTAssertTrue(textJoined.contains("back / barcode side"))
        XCTAssertTrue(textJoined.contains("front / artwork side"))
        // Closing barcode/extraction prompt appears after images
        let lastText = try XCTUnwrap(input.last?["text"] as? String)
        XCTAssertTrue(lastText.contains("<detected_barcodes>"))

        let format = try XCTUnwrap(json["response_format"] as? [String: Any])
        let schema = try XCTUnwrap(format["schema"] as? [String: Any])
        XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
        let properties = try XCTUnwrap(schema["properties"] as? [String: [String: Any]])
        XCTAssertEqual(properties["programName"]?["type"] as? [String], ["string", "null"])
        XCTAssertEqual(properties["expiryMonth"]?["type"] as? [String], ["integer", "null"])
    }

    func testCardArtworkGenerationRequestUsesNanoBanana3To2FormatAndGoogleSearchGrounding() throws {
        XCTAssertThrowsError(try makeGeminiCardArtworkRequest(programName: "   ", apiKey: "AIzaArt"))

        let request = try makeGeminiCardArtworkRequest(
            programName: "Bever",
            stylePrompt: "minimalist dark green",
            modelID: "gemini-nano-banana-3",
            apiKey: "AIzaArt"
        )
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "gemini-nano-banana-3")
        XCTAssertEqual(json["store"] as? Bool, false)

        let prompt = try XCTUnwrap(json["input"] as? String)
        XCTAssertTrue(prompt.contains("Bever"))
        XCTAssertTrue(prompt.contains("minimalist dark green"))

        let tools = try XCTUnwrap(json["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.first?["type"] as? String, "google_search")
        XCTAssertEqual(tools.first?["search_types"] as? [String], ["web_search", "image_search"])

        let format = try XCTUnwrap(json["response_format"] as? [String: Any])
        XCTAssertEqual(format["type"] as? String, "image")
        XCTAssertEqual(format["aspect_ratio"] as? String, "3:2")
        XCTAssertEqual(format["image_size"] as? String, "1K")
        XCTAssertEqual(format["background"] as? String, "opaque")
        XCTAssertEqual(format["mime_type"] as? String, "image/png")

        // Empty modelID falls back to defaultImageModelID (Nano Banana 3), not vision default
        let defaultModelReq = try makeGeminiCardArtworkRequest(
            programName: "Bever",
            modelID: "   ",
            apiKey: "AIzaArt"
        )
        let defaultModelJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: defaultModelReq.body) as? [String: Any])
        XCTAssertEqual(defaultModelJSON["model"] as? String, "gemini-nano-banana-3")
        let defaultModelFormat = try XCTUnwrap(defaultModelJSON["response_format"] as? [String: Any])
        XCTAssertEqual(defaultModelFormat["background"] as? String, "opaque")
        XCTAssertEqual(defaultModelFormat["mime_type"] as? String, "image/png")

        // Nano Banana 2.1 supports web + image search grounding and omits NB3-only v1beta fields
        let nb21Req = try makeGeminiCardArtworkRequest(
            programName: "Bever",
            modelID: "gemini-nano-banana-2.1",
            apiKey: "AIzaArt"
        )
        let nb21JSON = try XCTUnwrap(JSONSerialization.jsonObject(with: nb21Req.body) as? [String: Any])
        let nb21Tools = try XCTUnwrap(nb21JSON["tools"] as? [[String: Any]])
        XCTAssertEqual(nb21Tools.first?["type"] as? String, "google_search")
        XCTAssertEqual(nb21Tools.first?["search_types"] as? [String], ["web_search", "image_search"])
        let nb21Format = try XCTUnwrap(nb21JSON["response_format"] as? [String: Any])
        XCTAssertNil(nb21Format["background"])
        XCTAssertNil(nb21Format["mime_type"])

        // Nano Banana Pro uses standard google_search without image_search and omits Nano Banana 3 background field
        let proRequest = try makeGeminiCardArtworkRequest(
            programName: "Bever",
            modelID: "gemini-3-pro-image",
            apiKey: "AIzaArt"
        )
        let proJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: proRequest.body) as? [String: Any])
        let proTools = try XCTUnwrap(proJSON["tools"] as? [[String: Any]])
        XCTAssertEqual(proTools.first?["type"] as? String, "google_search")
        XCTAssertNil(proTools.first?["search_types"])
        let proFormat = try XCTUnwrap(proJSON["response_format"] as? [String: Any])
        XCTAssertNil(proFormat["background"])

        // Flash-Lite Image omits google_search tool and Nano Banana 3 background field
        let liteRequest = try makeGeminiCardArtworkRequest(
            programName: "Bever",
            modelID: "gemini-3.1-flash-lite-image",
            apiKey: "AIzaArt"
        )
        let liteJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: liteRequest.body) as? [String: Any])
        XCTAssertNil(liteJSON["tools"])
        let liteFormat = try XCTUnwrap(liteJSON["response_format"] as? [String: Any])
        XCTAssertNil(liteFormat["background"])
    }

    func testCardArtworkRequestIncludesBrandReferencesAndStyleBrief() throws {
        let refs = [
            GeminiArtworkReference(title: "Bever logo", jpegBase64: "REF1"),
            GeminiArtworkReference(title: "Bever klantenkaart", jpegBase64: "REF2"),
            GeminiArtworkReference(title: "Bever store badge", jpegBase64: "REF3"),
            GeminiArtworkReference(title: "Extra fourth ignored", jpegBase64: "REF4"),
        ]
        let brief = GeminiBrandStyleBrief(
            colors: ["Deep forest green (#005A3C)", "Warm orange (#F36F21)", "White"],
            typography: "Bold geometric sans-serif wordmark",
            logoDescription: "Stylized outdoor trail emblem next to clean Bever wordmark",
            designCues: "Clean outdoor retail aesthetic with solid forest green backdrop"
        )
        let request = try makeGeminiCardArtworkRequest(
            programName: "Bever",
            stylePrompt: "",
            references: refs,
            brandBrief: brief,
            useGoogleSearch: true,
            modelID: "gemini-nano-banana-3",
            apiKey: "AIzaArt"
        )
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        let input = try XCTUnwrap(json["input"] as? [[String: Any]])
        let imageBlocks = input.filter { ($0["type"] as? String) == "image" }
        XCTAssertEqual(imageBlocks.count, 3, "Should cap visual references at 3")
        XCTAssertEqual(imageBlocks.compactMap { $0["data"] as? String }, ["REF1", "REF2", "REF3"])

        let promptText = try XCTUnwrap(input.last?["text"] as? String)
        XCTAssertTrue(promptText.contains("#005A3C"))
        XCTAssertTrue(promptText.contains("Bold geometric sans-serif wordmark"))
        XCTAssertTrue(promptText.contains("Bever klantenkaart"))
        XCTAssertTrue(promptText.contains("Verified brand visual identity from web search:"))
        XCTAssertTrue(promptText.contains("bottom 55%"))

        // Inferred (non-web) brief should not claim web verification
        let inferredBrief = GeminiBrandStyleBrief(
            foundOnWeb: false,
            colors: ["Warm slate (#334155)"],
            typography: "Clean sans-serif",
            logoDescription: "Minimal monogram",
            designCues: "Subtle geometric grid"
        )
        let inferredReq = try makeGeminiCardArtworkRequest(
            programName: "Local Book Club",
            brandBrief: inferredBrief,
            useGoogleSearch: false,
            modelID: "gemini-3.1-flash-lite-image",
            apiKey: "AIzaArt"
        )
        let inferredJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: inferredReq.body) as? [String: Any])
        let inferredPrompt = try XCTUnwrap(inferredJSON["input"] as? String)
        XCTAssertTrue(inferredPrompt.contains("Suggested visual direction"))
        XCTAssertFalse(inferredPrompt.contains("Verified brand visual identity"))
    }

    func testBrandStyleBriefRequestAndParser() throws {
        let req = try makeGeminiBrandStyleBriefRequest(programName: "Albert Heijn", apiKey: "AIzaBrief")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: req.body) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "gemini-4-hydrogen")
        let sys = try XCTUnwrap(json["system_instruction"] as? String)
        let otherBriefReq = try makeGeminiBrandStyleBriefRequest(programName: "Stena Line", apiKey: "AIzaBrief")
        let otherBriefJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: otherBriefReq.body) as? [String: Any])
        XCTAssertEqual(sys, otherBriefJSON["system_instruction"] as? String, "Brand brief system prompt should be byte-identical across program names")
        XCTAssertFalse(sys.contains("Stena Line"))
        let genConfig = try XCTUnwrap(json["generation_config"] as? [String: Any])
        XCTAssertEqual(genConfig["thinking_level"] as? String, "low")
        XCTAssertNil(genConfig["max_output_tokens"])
        let tools = try XCTUnwrap(json["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.first?["type"] as? String, "google_search")

        let briefJSON = #"""
        {
          "foundOnWeb": true,
          "colors": ["Cyan blue (#00ADE6)", "White", "Dark navy"],
          "typography": "Friendly rounded lowercase sans-serif",
          "logoDescription": "Interlocking 'ah' monogram inside a rounded blue badge",
          "designCues": "Bright cyan card front with white 'Bonus' wordmark"
        }
        """#
        let parsed = try XCTUnwrap(parseGeminiBrandStyleBrief(from: briefJSON))
        XCTAssertTrue(parsed.foundOnWeb)
        XCTAssertEqual(parsed.colors.count, 3)
        XCTAssertTrue(parsed.promptSummary.contains("#00ADE6"))
        XCTAssertTrue(parsed.promptSummary.contains("Interlocking 'ah' monogram"))

        let inferredJSON = #"""
        {
          "foundOnWeb": false,
          "colors": ["Forest green (#1B4332)"],
          "typography": "Clean sans-serif",
          "logoDescription": "Simple pine leaf emblem",
          "designCues": "Solid forest green backdrop"
        }
        """#
        let parsedInferred = try XCTUnwrap(parseGeminiBrandStyleBrief(from: inferredJSON))
        XCTAssertFalse(parsedInferred.foundOnWeb)
    }

    func testExtractInteractionImageCapturesGoogleSearchGroundingMetadata() throws {
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47])
        let body = """
        {
          "id": "v1_grounded_1",
          "status": "completed",
          "steps": [
            {
              "type": "google_search_call",
              "id": "gs_1",
              "arguments": {"queries": ["Albert Heijn logo colors", "Albert Heijn Bonuskaart"]}
            },
            {
              "type": "google_search_result",
              "call_id": "gs_1",
              "result": [
                {
                  "title": "Albert Heijn",
                  "url": "https://www.ah.nl/bonuskaart",
                  "search_suggestions": "<div class=\\"container\\"><a class=\\"chip\\" href=\\"https://www.google.com/search?q=Albert+Heijn\\">Albert Heijn</a></div>"
                }
              ]
            },
            {
              "type": "model_output",
              "content": [
                {
                  "type": "text",
                  "text": "Generated on-brand card artwork.",
                  "annotations": [
                    {"type": "url_citation", "title": "AH Brand", "url": "https://www.ah.nl"}
                  ]
                },
                {
                  "type": "image",
                  "mime_type": "image/png",
                  "data": "\(pngBytes.base64EncodedString())"
                }
              ]
            }
          ]
        }
        """.data(using: .utf8)!

        guard case let .success(image) = extractGeminiInteractionImage(status: 200, body: body) else {
            return XCTFail("Expected grounded image extraction success")
        }
        XCTAssertEqual(image.data, pngBytes)
        XCTAssertEqual(image.grounding.searchQueries, ["Albert Heijn logo colors", "Albert Heijn Bonuskaart"])
        XCTAssertTrue(image.grounding.searchSuggestionsHTML?.contains("google.com/search") == true)
        XCTAssertEqual(image.grounding.citations.map(\.url.absoluteString), [
            "https://www.ah.nl/bonuskaart",
            "https://www.ah.nl",
        ])
    }

    func testRestoreArtworkRequestIncludesScanImageAndMemberNameRemoval() throws {
        let scan = solidImage(width: 500, height: 320)
        let request = try makeGeminiRestoreArtworkRequest(
            image: scan,
            programName: "IKEA Family",
            memberName: "Alex Lind",
            modelID: "gemini-nano-banana-3",
            apiKey: "AIzaRestore"
        )
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "gemini-nano-banana-3")

        let input = try XCTUnwrap(json["input"] as? [[String: Any]])
        XCTAssertEqual(input.first?["type"] as? String, "image", "Source scan image should precede editing prompt")
        let text = try XCTUnwrap(input.last?["text"] as? String)
        XCTAssertTrue(text.contains("IKEA Family"))
        XCTAssertTrue(text.contains("Alex Lind"))
        XCTAssertTrue(text.contains("lower 55%"))
        let imageBlock = try XCTUnwrap(input.first { ($0["type"] as? String) == "image" })
        XCTAssertEqual(imageBlock["mime_type"] as? String, "image/jpeg")
        XCTAssertFalse((imageBlock["data"] as? String ?? "").isEmpty)

        let format = try XCTUnwrap(json["response_format"] as? [String: Any])
        XCTAssertEqual(format["type"] as? String, "image")
        XCTAssertEqual(format["aspect_ratio"] as? String, "3:2")
        XCTAssertEqual(format["background"] as? String, "opaque")
    }

    func testQRCodeTemplateUsesSquareAspectRatioAndQRSpecificPromptsAcrossAIRequests() throws {
        // 1. Artwork generation for QR template uses 1:1 aspect ratio and left-panel / bottom-25% layout rules
        let artReq = try makeGeminiCardArtworkRequest(
            programName: "Nordic Coffee",
            stylePrompt: "matte espresso brown",
            cardTemplate: .qrCode,
            modelID: "gemini-nano-banana-3",
            apiKey: "AIzaArt"
        )
        let artJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: artReq.body) as? [String: Any])
        let artFormat = try XCTUnwrap(artJSON["response_format"] as? [String: Any])
        XCTAssertEqual(artFormat["aspect_ratio"] as? String, "1:1")
        XCTAssertEqual(artFormat["background"] as? String, "opaque")
        let artPrompt = try XCTUnwrap(artJSON["input"] as? String)
        XCTAssertTrue(artPrompt.contains("1:1 square"))
        XCTAssertTrue(artPrompt.contains("left 60%"))
        XCTAssertTrue(artPrompt.contains("bottom 25%"))
        XCTAssertFalse(artPrompt.contains("bottom 55%"))
        XCTAssertFalse(artPrompt.contains("white barcode strip"))

        // 2. Scan restoration for QR template uses 1:1 aspect ratio and QR panel framing
        let scan = solidImage(width: 500, height: 320)
        let restoreReq = try makeGeminiRestoreArtworkRequest(
            image: scan,
            programName: "Nordic Coffee",
            memberName: "Alex Lind",
            cardTemplate: .qrCode,
            modelID: "gemini-nano-banana-3",
            apiKey: "AIzaRestore"
        )
        let restoreJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: restoreReq.body) as? [String: Any])
        let restoreFormat = try XCTUnwrap(restoreJSON["response_format"] as? [String: Any])
        XCTAssertEqual(restoreFormat["aspect_ratio"] as? String, "1:1")
        XCTAssertEqual(restoreFormat["background"] as? String, "opaque")
        let restoreInput = try XCTUnwrap(restoreJSON["input"] as? [[String: Any]])
        let restoreText = try XCTUnwrap(restoreInput.last?["text"] as? String)
        XCTAssertTrue(restoreText.contains("1:1 square"))
        XCTAssertTrue(restoreText.contains("bottom 25%"))
        XCTAssertFalse(restoreText.contains("lower 55%"))

        // 3. Visual ranking (Interactions + Decision 1) for QR template describes right-side QR panel & square left artwork
        let candidates = [
            VisionImageInput(index: 0, title: "Nordic Coffee badge", pixelWidth: 600, pixelHeight: 600, jpegBase64: "AAAA"),
        ]
        let rankReq = try makeGeminiVisualRankRequest(
            programName: "Nordic Coffee",
            candidates: candidates,
            cardTemplate: .qrCode,
            apiKey: "AIzaRank"
        )
        let rankJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: rankReq.body) as? [String: Any])
        let rankSys = try XCTUnwrap(rankJSON["system_instruction"] as? String)
        XCTAssertTrue(rankSys.contains("square left artwork panel"))
        XCTAssertTrue(rankSys.contains("QR code panel"))

        let decisionReq = try makeGeminiDecisionVisualRankRequest(
            programName: "Nordic Coffee",
            candidates: candidates,
            cardTemplate: .qrCode,
            apiKey: "AIzaDecision"
        )
        let decisionJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: decisionReq.body) as? [String: Any])
        let decisionInput = try XCTUnwrap(decisionJSON["input"] as? [[String: Any]])
        let intro = try XCTUnwrap(decisionInput.first?["text"] as? String)
        XCTAssertTrue(intro.contains("square left artwork panel"))
        let questions = try XCTUnwrap(decisionJSON["questions"] as? [String: [String: Any]])
        let fitInstruction = try XCTUnwrap(questions["c0_fit"]?["instructions"] as? String)
        XCTAssertTrue(fitInstruction.contains("square left artwork panel"))
    }

    func testReworkArtworkRequestUsesExistingArtworkAsStylingGuideForBothTemplateDirections() throws {
        let existing = solidImage(width: 600, height: 400)

        // Barcode -> QR Code: 1:1 square output with existing artwork first
        let toQR = try makeGeminiReworkArtworkRequest(
            existingArtwork: existing,
            programName: "Albert Heijn",
            fromTemplate: .barcode,
            toTemplate: .qrCode,
            stylePrompt: "crisp flat matte",
            modelID: "gemini-nano-banana-3",
            apiKey: "AIzaRework"
        )
        let toQRJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: toQR.body) as? [String: Any])
        XCTAssertEqual(toQRJSON["model"] as? String, "gemini-nano-banana-3")
        let toQRFormat = try XCTUnwrap(toQRJSON["response_format"] as? [String: Any])
        XCTAssertEqual(toQRFormat["aspect_ratio"] as? String, "1:1")
        XCTAssertEqual(toQRFormat["background"] as? String, "opaque")
        let toQRInput = try XCTUnwrap(toQRJSON["input"] as? [[String: Any]])
        XCTAssertEqual(toQRInput.first?["type"] as? String, "image")
        XCTAssertEqual(toQRInput.first?["mime_type"] as? String, "image/jpeg")
        let toQRPrompt = try XCTUnwrap(toQRInput.last?["text"] as? String)
        XCTAssertTrue(toQRPrompt.contains("visual styling guide"))
        XCTAssertTrue(toQRPrompt.contains("Albert Heijn"))
        XCTAssertTrue(toQRPrompt.contains("1:1 square"))
        XCTAssertTrue(toQRPrompt.contains("bottom 25%"))
        XCTAssertTrue(toQRPrompt.contains("crisp flat matte"))

        // QR Code -> Barcode: 3:2 landscape output with existing artwork first
        let toBarcode = try makeGeminiReworkArtworkRequest(
            existingArtwork: existing,
            programName: "Albert Heijn",
            fromTemplate: .qrCode,
            toTemplate: .barcode,
            modelID: "gemini-nano-banana-3",
            apiKey: "AIzaRework"
        )
        let toBarcodeJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: toBarcode.body) as? [String: Any])
        XCTAssertEqual(toBarcodeJSON["model"] as? String, "gemini-nano-banana-3")
        let toBarcodeFormat = try XCTUnwrap(toBarcodeJSON["response_format"] as? [String: Any])
        XCTAssertEqual(toBarcodeFormat["aspect_ratio"] as? String, "3:2")
        XCTAssertEqual(toBarcodeFormat["background"] as? String, "opaque")
        let toBarcodeInput = try XCTUnwrap(toBarcodeJSON["input"] as? [[String: Any]])
        XCTAssertEqual(toBarcodeInput.first?["type"] as? String, "image")
        let toBarcodePrompt = try XCTUnwrap(toBarcodeInput.last?["text"] as? String)
        XCTAssertTrue(toBarcodePrompt.contains("visual styling guide"))
        XCTAssertTrue(toBarcodePrompt.contains("3:2 landscape"))
        XCTAssertTrue(toBarcodePrompt.contains("bottom 55%"))
    }

    func testExtractInteractionTextSkipsThoughtsAndParsesTrailingModelOutput() throws {
        let responseBody = #"""
        {
          "id": "v1_test_123",
          "status": "completed",
          "steps": [
            {
              "type": "thought",
              "summary": [{"type": "text", "text": "Considering candidates..."}],
              "signature": "sig_1"
            },
            {
              "type": "model_output",
              "content": [
                {"type": "text", "text": "{\"ranked\":[{\"index\":0,\"brand\":38,\"clean\":32,\"fit\":22,\"reason\":\"Official Bever card\"}]}"}
              ]
            }
          ]
        }
        """#.data(using: .utf8)!

        guard case let .success(text) = extractGeminiInteractionText(status: 200, body: responseBody) else {
            return XCTFail("Expected text extraction success")
        }
        XCTAssertFalse(text.contains("Considering candidates"))
        let ranked = try XCTUnwrap(parseVisualRanking(from: text, candidateCount: 1))
        XCTAssertEqual(ranked, [RankedCandidate(index: 0, score: 92, reason: "Official Bever card")])
    }

    func testExtractInteractionTextHandlesErrorsAndFailedStatus() {
        XCTAssertEqual(extractGeminiInteractionText(status: 401, body: Data()), .failure(.unauthorized))
        XCTAssertEqual(extractGeminiInteractionText(status: 403, body: Data()), .failure(.forbidden))
        XCTAssertEqual(extractGeminiInteractionText(status: 429, body: Data()), .failure(.rateLimited))

        let errBody = #"{"error":{"message":"API key expired"}}"#.data(using: .utf8)!
        XCTAssertEqual(
            extractGeminiInteractionText(status: 400, body: errBody),
            .failure(.httpError(400, "API key expired"))
        )

        let failedInteraction = #"{"id":"v1_fail","status":"failed","errors":[{"message":"Safety filter"}]}"#.data(using: .utf8)!
        XCTAssertEqual(
            extractGeminiInteractionText(status: 200, body: failedInteraction),
            .failure(.httpError(500, "Safety filter"))
        )
    }

    func testExtractInteractionImageReturnsLastGeneratedImageOrNoImageError() throws {
        let firstBytes = Data([0x01, 0x02, 0x03])
        let lastBytes = Data([0x89, 0x50, 0x4E, 0x47])
        let body = """
        {
          "id": "v1_img_1",
          "status": "completed",
          "steps": [
            {
              "type": "model_output",
              "content": [
                {"type": "image", "mime_type": "image/jpeg", "data": "\(firstBytes.base64EncodedString())"}
              ]
            },
            {
              "type": "model_output",
              "content": [
                {"type": "text", "text": "Here is your card graphic."},
                {"type": "image", "mime_type": "image/png", "data": "\(lastBytes.base64EncodedString())"}
              ]
            }
          ]
        }
        """.data(using: .utf8)!

        guard case let .success(image) = extractGeminiInteractionImage(status: 200, body: body) else {
            return XCTFail("Expected image extraction success")
        }
        XCTAssertEqual(image.data, lastBytes)
        XCTAssertEqual(image.mimeType, "image/png")

        let textOnlyBody = #"""
        {
          "id": "v1_text_only",
          "status": "completed",
          "steps": [
            {"type": "model_output", "content": [{"type": "text", "text": "Unable to draw"}]}
          ]
        }
        """#.data(using: .utf8)!
        XCTAssertEqual(
            extractGeminiInteractionImage(status: 200, body: textOnlyBody),
            .failure(.noImageReturned)
        )
    }

    private func solidImage(width: Int, height: Int) -> CGImage {
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }
}
