import CoreGraphics
import Foundation
import XCTest
@testable import LoyaltyBaseCore

final class OpenCodeZenTests: XCTestCase {
    func testParseModelsFiltersFreeTextOnlyAndNonChatAndSortsByPrice() {
        let json = #"""
        {
          "object": "list",
          "data": [
            {
              "id": "mimo-v2.6-flash-free",
              "name": "MiMo Free",
              "type": "chat",
              "modalities": { "input": ["text", "image/jpeg"] },
              "cost": { "text": { "input": { "price": 0 }, "output": { "price": 0 } } },
              "api": { "chat-completions": {} },
              "recommended_api": "chat-completions"
            },
            {
              "id": "deepseek-v4-pro",
              "name": "DeepSeek Text Only",
              "type": "chat",
              "modalities": { "input": ["text"] },
              "cost": { "text": { "input": { "price": 1.74 }, "output": { "price": 3.48 } } },
              "api": { "chat-completions": {} },
              "recommended_api": "chat-completions"
            },
            {
              "id": "jev-1.13",
              "name": "Jev Decision",
              "type": "decision",
              "modalities": { "input": ["text", "image/png"] },
              "cost": { "text": { "input": { "price": 0.042 }, "output": { "price": 0 } } },
              "api": { "systemone": {} },
              "recommended_api": "systemone"
            },
            {
              "id": "gemini-3.5-flash-lite",
              "name": "Gemini 3.5 Flash Lite",
              "type": "chat",
              "modalities": { "input": ["text", "image/png", "image/jpeg"] },
              "cost": { "text": { "input": { "price": 0.30 }, "output": { "price": 2.50 } } },
              "api": { "generate-content": {}, "interactions": {} },
              "recommended_api": "interactions"
            },
            {
              "id": "claude-haiku-5-5",
              "name": "Claude Haiku 5.5",
              "type": "chat",
              "modalities": { "input": ["text", "image/jpeg", "image/png"] },
              "cost": { "text": { "input": { "price": 0.10 }, "output": { "price": 0.50 } } },
              "api": { "messages": {} },
              "recommended_api": "messages"
            },
            {
              "id": "deepseek-v4.1-flash",
              "name": "DeepSeek V4.1 Flash",
              "type": "chat",
              "modalities": { "input": ["text", "image/jpeg"] },
              "cost": { "text": { "input": { "price": 0.12 }, "output": { "price": 0.48 } } },
              "api": { "chat-completions": {} },
              "recommended_api": "chat-completions"
            },
            {
              "id": "gpt-6-luna",
              "name": "GPT-6 Luna",
              "type": "chat",
              "modalities": { "input": ["text", "image/png"] },
              "cost": { "text": { "input": { "price": 0.10 }, "output": { "price": 0.50 } } },
              "api": { "responses": {} },
              "recommended_api": "responses"
            }
          ]
        }
        """#.data(using: .utf8)!

        let models = ZenCatalog.parseModels(from: json)
        XCTAssertEqual(models.map(\.id), [
            "claude-haiku-5-5",
            "gpt-6-luna",
            "deepseek-v4.1-flash",
            "gemini-3.5-flash-lite",
        ])
        XCTAssertEqual(models.map(\.apiFamily), [
            .messages,
            .responses,
            .chatCompletions,
            .generateContent,
        ])
    }

    func testQueryPlanRequestsAndResponseExtractionAcrossAllFourAPIFamilies() throws {
        let cases: [(ZenModel, String, Data)] = [
            (
                ZenModel(id: "deepseek-v4.1-flash", name: "DeepSeek", apiFamily: .chatCompletions),
                "https://opencode.ai/inference/openai/v1/chat/completions",
                #"{"choices":[{"message":{"content":"{\"queries\":[\"Albert Heijn Bonuskaart\",\"Albert Heijn loyalty card\"]}"}}]}"#.data(using: .utf8)!
            ),
            (
                ZenModel(id: "gpt-6-luna", name: "GPT-6 Luna", apiFamily: .responses),
                "https://opencode.ai/inference/openai/v1/responses",
                #"{"output":[{"content":[{"type":"output_text","text":"{\"queries\":[\"Albert Heijn Bonuskaart\"]}"}]}]}"#.data(using: .utf8)!
            ),
            (
                ZenModel(id: "claude-haiku-5-5", name: "Claude Haiku", apiFamily: .messages),
                "https://opencode.ai/inference/anthropic/v1/messages",
                #"{"content":[{"type":"text","text":"```json\n{\"queries\":[\"Albert Heijn Bonuskaart\"]}\n```"}]}"#.data(using: .utf8)!
            ),
            (
                ZenModel(id: "gemini-3.5-flash-lite", name: "Gemini", apiFamily: .generateContent),
                "https://opencode.ai/inference/google/v1beta/models/gemini-3.5-flash-lite:generateContent",
                #"{"candidates":[{"content":{"parts":[{"text":"{\"queries\":[\"Albert Heijn Bonuskaart\"]}"}]}}]}"#.data(using: .utf8)!
            ),
        ]

        for (model, expectedURL, responseBody) in cases {
            let request = try makeZenQueryPlanRequest(programName: "Albert Heijn", model: model, token: "oc_sk_test")
            XCTAssertEqual(request.url.absoluteString, expectedURL)
            XCTAssertEqual(request.headers["Authorization"], "Bearer oc_sk_test")
            XCTAssertEqual(request.headers["Content-Type"], "application/json")
            if model.apiFamily == .messages {
                XCTAssertEqual(request.headers["anthropic-version"], "2023-06-01")
            }

            // Verify native strict JSON schema enforcement across all 4 API families
            let reqJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
            switch model.apiFamily {
            case .chatCompletions:
                let rf = try XCTUnwrap(reqJSON["response_format"] as? [String: Any])
                XCTAssertEqual(rf["type"] as? String, "json_schema")
                let js = try XCTUnwrap(rf["json_schema"] as? [String: Any])
                XCTAssertEqual(js["strict"] as? Bool, true)
                let schema = try XCTUnwrap(js["schema"] as? [String: Any])
                XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
            case .responses:
                let textCfg = try XCTUnwrap(reqJSON["text"] as? [String: Any])
                let fmt = try XCTUnwrap(textCfg["format"] as? [String: Any])
                XCTAssertEqual(fmt["type"] as? String, "json_schema")
                XCTAssertEqual(fmt["strict"] as? Bool, true)
                let schema = try XCTUnwrap(fmt["schema"] as? [String: Any])
                XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
            case .messages:
                let outputCfg = try XCTUnwrap(reqJSON["output_config"] as? [String: Any])
                let fmt = try XCTUnwrap(outputCfg["format"] as? [String: Any])
                XCTAssertEqual(fmt["type"] as? String, "json_schema")
                let schema = try XCTUnwrap(fmt["schema"] as? [String: Any])
                XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
                let props = try XCTUnwrap(schema["properties"] as? [String: [String: Any]])
                XCTAssertNil(props["queries"]?["minItems"], "Anthropic strict schema must omit unsupported minItems")
            case .generateContent:
                let genCfg = try XCTUnwrap(reqJSON["generationConfig"] as? [String: Any])
                XCTAssertEqual(genCfg["responseMimeType"] as? String, "application/json")
                let schema = try XCTUnwrap(genCfg["responseJsonSchema"] as? [String: Any])
                XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
            }

            let extracted = extractZenResponseText(apiFamily: model.apiFamily, status: 200, body: responseBody)
            guard case let .success(text) = extracted else {
                return XCTFail("Expected success for \(model.apiFamily), got \(extracted)")
            }
            let queries = parseZenQueryPlan(from: text, fallbackProgramName: "Albert Heijn")
            XCTAssertEqual(queries.first, "Albert Heijn Bonuskaart")
        }
    }

    func testVisualRankRequestEmbedsImagesForAllFourAPIFamilies() throws {
        let candidate = ZenImageInput(
            index: 0,
            title: "AH Bonuskaart",
            pixelWidth: 856,
            pixelHeight: 540,
            jpegBase64: "AAAA"
        )
        let models = [
            ZenModel(id: "deepseek-v4.1-flash", name: "DeepSeek", apiFamily: .chatCompletions),
            ZenModel(id: "gpt-6-luna", name: "GPT", apiFamily: .responses),
            ZenModel(id: "claude-haiku-5-5", name: "Claude", apiFamily: .messages),
            ZenModel(id: "gemini-3.5-flash-lite", name: "Gemini", apiFamily: .generateContent),
        ]
        for model in models {
            let request = try makeZenVisualRankRequest(
                programName: "Albert Heijn",
                candidates: [candidate],
                model: model,
                token: "oc_sk_test"
            )
            let bodyString = try XCTUnwrap(String(data: request.body, encoding: .utf8))
            XCTAssertTrue(bodyString.contains("AAAA"), "Missing base64 image payload for \(model.apiFamily)")
            XCTAssertTrue(bodyString.contains("856x540"), "Missing dimensions metadata for \(model.apiFamily)")

            let reqJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
            switch model.apiFamily {
            case .chatCompletions:
                let messages = try XCTUnwrap(reqJSON["messages"] as? [[String: Any]])
                XCTAssertFalse((messages[0]["content"] as? String ?? "").contains("Albert Heijn"))
                let content = try XCTUnwrap(messages[1]["content"] as? [[String: Any]])
                XCTAssertEqual(content.last?["type"] as? String, "text")
                let img = try XCTUnwrap(content.first { ($0["type"] as? String) == "image_url" }?["image_url"] as? [String: Any])
                XCTAssertEqual(img["detail"] as? String, "low")
            case .responses:
                XCTAssertFalse((reqJSON["instructions"] as? String ?? "").contains("Albert Heijn"))
                let input = try XCTUnwrap(reqJSON["input"] as? [[String: Any]])
                let content = try XCTUnwrap(input.first?["content"] as? [[String: Any]])
                XCTAssertEqual(content.last?["type"] as? String, "input_text")
                let img = try XCTUnwrap(content.first { ($0["type"] as? String) == "input_image" })
                XCTAssertEqual(img["detail"] as? String, "low")
            case .messages:
                XCTAssertFalse((reqJSON["system"] as? String ?? "").contains("Albert Heijn"))
                let messages = try XCTUnwrap(reqJSON["messages"] as? [[String: Any]])
                let content = try XCTUnwrap(messages.first?["content"] as? [[String: Any]])
                XCTAssertEqual(content.last?["type"] as? String, "text")
            case .generateContent:
                let contents = try XCTUnwrap(reqJSON["contents"] as? [[String: Any]])
                let parts = try XCTUnwrap(contents.first?["parts"] as? [[String: Any]])
                XCTAssertNotNil(parts.last?["text"] as? String)
            }
        }
    }

    func testExtractZenResponseErrors() {
        XCTAssertEqual(
            extractZenResponseText(apiFamily: .messages, status: 401, body: Data()),
            .failure(.unauthorized)
        )
        XCTAssertEqual(
            extractZenResponseText(apiFamily: .messages, status: 403, body: Data()),
            .failure(.forbidden)
        )
        XCTAssertEqual(
            extractZenResponseText(apiFamily: .messages, status: 429, body: Data()),
            .failure(.rateLimited)
        )
        XCTAssertEqual(
            extractZenResponseText(apiFamily: .messages, status: 502, body: Data()),
            .failure(.httpError(502, nil))
        )
        let errBody = #"{"error":{"message":"Insufficient credits"}}"#.data(using: .utf8)!
        XCTAssertEqual(
            extractZenResponseText(apiFamily: .messages, status: 402, body: errBody),
            .failure(.httpError(402, "Insufficient credits"))
        )
    }

    func testExtractResponsesAndGeminiSkipReasoningAndThoughtParts() throws {
        let geminiBody = #"""
        {
          "candidates": [{
            "content": {
              "parts": [
                {"text": "Let me analyze {candidate 0} vs {candidate 1}...", "thought": true},
                {"text": "{\"ranked\":[{\"index\":1,\"score\":95,\"reason\":\"Crisp official card\"},{\"index\":0,\"score\":40,\"reason\":\"Blurry\"}]}"}
              ]
            }
          }]
        }
        """#.data(using: .utf8)!
        guard case let .success(geminiText) = extractZenResponseText(apiFamily: .generateContent, status: 200, body: geminiBody) else {
            return XCTFail("Expected Gemini extraction success")
        }
        XCTAssertFalse(geminiText.contains("Let me analyze"))
        let geminiRanked = try XCTUnwrap(parseZenVisualRanking(from: geminiText, candidateCount: 2))
        XCTAssertEqual(geminiRanked.map(\.index), [1, 0])

        let responsesBody = #"""
        {
          "output": [
            {"type": "reasoning", "content": [{"type": "reasoning_text", "text": "Thinking about {index: 0}"}]},
            {"type": "message", "content": [{"type": "output_text", "text": "{\"ranked\":[{\"index\":0,\"score\":88,\"reason\":\"Clean graphic\"}]}"}]}
          ]
        }
        """#.data(using: .utf8)!
        guard case let .success(responsesText) = extractZenResponseText(apiFamily: .responses, status: 200, body: responsesBody) else {
            return XCTFail("Expected Responses extraction success")
        }
        XCTAssertFalse(responsesText.contains("Thinking about"))
        let responsesRanked = try XCTUnwrap(parseZenVisualRanking(from: responsesText, candidateCount: 2))
        XCTAssertEqual(responsesRanked.map(\.index), [0])
    }

    func testResponsesRequestSetsLowReasoningEffortWhenSupported() throws {
        let model = ZenModel(id: "gpt-6-luna", name: "GPT-6 Luna", apiFamily: .responses, lowReasoningEffort: "low")
        let req = try makeZenQueryPlanRequest(programName: "Stena Line", model: model, token: "oc_sk_test")
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: req.body) as? [String: Any])
        let reasoning = try XCTUnwrap(json["reasoning"] as? [String: String])
        XCTAssertEqual(reasoning["effort"], "low")
        XCTAssertEqual(json["max_output_tokens"] as? Int, 1024)
    }

    func testParseZenVisualRankingHandlesFlexibleTypesAndTruncatedJSON() throws {
        // Float scores, string index, missing reason, top-level array
        let flexible = """
        Here is my evaluation (note: {format} ignored):
        [{"index": "1", "score": 0.92}, {"index": 0, "score": 45.6, "rationale": "Storefront photo"}]
        """
        let ranked = try XCTUnwrap(parseZenVisualRanking(from: flexible, candidateCount: 2))
        XCTAssertEqual(ranked, [
            ZenRankedCandidate(index: 1, score: 92, reason: ""),
            ZenRankedCandidate(index: 0, score: 46, reason: "Storefront photo"),
        ])

        // Truncated mid-array JSON still salvages complete items
        let truncated = #"{"ranked":[{"index":2,"score":95,"reason":"Clean card"},{"index":0,"score":70,"reason":"Okay"},{"index":1,"score":30,"rea"#
        let salvaged = try XCTUnwrap(parseZenVisualRanking(from: truncated, candidateCount: 3))
        XCTAssertEqual(salvaged.map(\.index), [2, 0])
    }

    func testResolveModelHonorsSavedAPIFamilyAndQwenMaxInference() {
        XCTAssertEqual(ZenCatalog.inferredAPIFamily(forModelID: "qwen3.8-max"), .chatCompletions)
        XCTAssertEqual(ZenCatalog.inferredAPIFamily(forModelID: "qwen3.8-flash"), .messages)
        let resolved = ZenCatalog.resolveModel(
            id: "custom-model-x",
            in: [],
            savedFamily: .responses,
            savedName: "Custom X",
            savedLowEffort: "minimal"
        )
        XCTAssertEqual(resolved.apiFamily, .responses)
        XCTAssertEqual(resolved.name, "Custom X")
        XCTAssertEqual(resolved.lowReasoningEffort, "minimal")
    }

    func testParseZenQueryPlanDeduplicatesCapsAndFallsBack() {
        let fenced = """
        Here are the best queries:
        ```json
        {"queries":["  IKEA Family card ","ikea family card","IKEA Family lidmaatschapskaart","IKEA card graphic","Extra fourth"]}
        ```
        """
        XCTAssertEqual(
            parseZenQueryPlan(from: fenced, fallbackProgramName: "IKEA Family"),
            ["IKEA Family card", "IKEA Family lidmaatschapskaart", "IKEA card graphic"]
        )
        XCTAssertEqual(
            parseZenQueryPlan(from: "not json at all", fallbackProgramName: "IKEA Family"),
            ["IKEA Family loyalty card"]
        )

        // Translated/autocorrected single-word queries ("beaver" for "bever") are dropped,
        // and stray quotes are stripped so Brave Image Search stays accurate.
        let translated = #"{"queries":["beaver loyalty card","\"Bever\" klantenkaart","beaver rewards card","\"Bever\" logo"]}"#
        XCTAssertEqual(
            parseZenQueryPlan(from: translated, fallbackProgramName: "bever"),
            ["Bever klantenkaart", "Bever logo"]
        )

        let allTranslated = #"{"queries":["beaver loyalty card","beaver card"]}"#
        XCTAssertEqual(
            parseZenQueryPlan(from: allTranslated, fallbackProgramName: "bever"),
            ["bever loyalty card"]
        )
    }

    func testParseZenVisualRankingValidatesClampsAndSorts() throws {
        let text = """
        ```json
        {
          "ranked": [
            {"index": 2, "score": 70, "reason": "Clean card front"},
            {"index": 0, "score": 140, "reason": "Official crisp card"},
            {"index": 0, "score": 10, "reason": "Duplicate ignored"},
            {"index": 99, "score": 99, "reason": "Out of range"},
            {"index": 1, "score": -5, "reason": "Blurry storefront"}
          ]
        }
        ```
        """
        let ranked = try XCTUnwrap(parseZenVisualRanking(from: text, candidateCount: 3))
        XCTAssertEqual(ranked, [
            ZenRankedCandidate(index: 0, score: 100, reason: "Official crisp card"),
            ZenRankedCandidate(index: 2, score: 70, reason: "Clean card front"),
            ZenRankedCandidate(index: 1, score: 0, reason: "Blurry storefront"),
        ])
        XCTAssertNil(parseZenVisualRanking(from: "{}", candidateCount: 3))
    }

    func testMakeVisionThumbnailJPEGDownscalesLargeImageAndPreservesSmallImage() throws {
        let large = solidImage(width: 1200, height: 600)
        let largeJPEG = try XCTUnwrap(makeVisionThumbnailJPEG(large, maxDimension: 384))
        let decodedLarge = try XCTUnwrap(decodeImage(largeJPEG))
        XCTAssertEqual(decodedLarge.width, 384)
        XCTAssertEqual(decodedLarge.height, 192)

        let small = solidImage(width: 200, height: 120)
        let smallJPEG = try XCTUnwrap(makeVisionThumbnailJPEG(small, maxDimension: 384))
        let decodedSmall = try XCTUnwrap(decodeImage(smallJPEG))
        XCTAssertEqual(decodedSmall.width, 200)
        XCTAssertEqual(decodedSmall.height, 120)
    }

    func testMakeCardPreviewThumbnailJPEGRendersID1MockupWithBarcodeBand() throws {
        let photo = solidImage(width: 800, height: 500)
        let previewJPEG = try XCTUnwrap(makeCardPreviewThumbnailJPEG(photo, memberName: "Alex", displayNumber: "2621100000004"))
        let decoded = try XCTUnwrap(decodeImage(previewJPEG))
        XCTAssertEqual(decoded.width, Int((printCardWidthMillimetres * 4).rounded()))
        XCTAssertEqual(decoded.height, Int((printCardHeightMillimetres * 4).rounded()))
    }

    func testParseZenVisualRankingComputesSubScoresAndCapsOffBrandCandidates() throws {
        let json = #"""
        {
          "ranked": [
            {"index": 0, "brand": 5, "clean": 35, "fit": 25, "reason": "Clean blank card wrong brand"},
            {"index": 1, "brand": 36, "clean": 31, "fit": 22, "reason": "Clean official card front"},
            {"index": 2, "brand": 34, "clean": 16, "fit": 18, "reason": "Noisy card with barcode"}
          ]
        }
        """#
        let ranked = try XCTUnwrap(parseZenVisualRanking(from: json, candidateCount: 3))
        XCTAssertEqual(ranked, [
            ZenRankedCandidate(index: 1, score: 89, reason: "Clean official card front"),
            ZenRankedCandidate(index: 2, score: 68, reason: "Noisy card with barcode"),
            ZenRankedCandidate(index: 0, score: 5, reason: "Clean blank card wrong brand"),
        ])
    }

    func testLocalImageQualityAdjustmentAndScoreCombination() {
        XCTAssertEqual(localImageQualityAdjustment(pixelWidth: 856, pixelHeight: 540), 7)
        XCTAssertEqual(localImageQualityAdjustment(pixelWidth: 180, pixelHeight: 300), -15)

        let candidates = [
            ZenImageInput(index: 0, title: "Tiny blurry", pixelWidth: 200, pixelHeight: 140, jpegBase64: ""),
            ZenImageInput(index: 1, title: "Crisp ID-1", pixelWidth: 900, pixelHeight: 560, jpegBase64: ""),
            ZenImageInput(index: 2, title: "Crisp off-brand", pixelWidth: 1200, pixelHeight: 760, jpegBase64: ""),
        ]
        let visual = [
            ZenRankedCandidate(index: 0, score: 82, reason: "Good brand"),
            ZenRankedCandidate(index: 1, score: 80, reason: "Clean brand"),
            ZenRankedCandidate(index: 2, score: 10, reason: "Wrong brand"),
        ]
        let combined = combineVisualAndLocalScores(visual, candidates: candidates)
        XCTAssertEqual(combined.map(\.index), [1, 0, 2])
        XCTAssertEqual(combined[0].score, 87) // 80 + 7
        XCTAssertEqual(combined[1].score, 75) // 82 - 10 + 3
        XCTAssertEqual(combined[2].score, 10) // off-brand gets no positive bonus

        // QR template rewards square artwork and penalizes extreme wide banners
        XCTAssertEqual(localImageQualityAdjustment(pixelWidth: 600, pixelHeight: 600, cardTemplate: .qrCode), 7)
        XCTAssertEqual(localImageQualityAdjustment(pixelWidth: 1600, pixelHeight: 500, cardTemplate: .qrCode), -1) // +4 res, -5 banner aspect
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
        context.setFillColor(CGColor(red: 0.1, green: 0.5, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }
}
