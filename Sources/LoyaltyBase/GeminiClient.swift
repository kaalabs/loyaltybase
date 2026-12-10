import CoreGraphics
import Foundation
import LoyaltyBaseCore
import OSLog

enum GeminiKeychain {
    static let service = "app.loyaltybase.LoyaltyBase"
    static let account = "gemini-api-key"

    static var store: KeychainTokenStore {
        KeychainTokenStore(service: service, account: account)
    }

    static func resolvedKey() -> GeminiAPIKeyResolution? {
        let stored = try? store.readToken()
        return resolveGeminiAPIKey(keychainToken: stored)
    }

    static func effectiveKey() -> String {
        resolvedKey()?.key ?? ""
    }
}

enum AIVisionProvider: String, CaseIterable, Identifiable, Sendable {
    case gemini = "gemini"
    case openCodeZen = "opencode-zen"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .gemini:
            return "Gemini API (Direct)"
        case .openCodeZen:
            return "OpenCode Zen"
        }
    }
}

enum GeminiPreferences {
    private static let visionModelIDKey = "geminiVisionModelID"
    private static let imageModelIDKey = "geminiImageModelID"
    private static let preferredVisionProviderKey = "preferredAIVisionProvider"
    private static let useDecisionRankingKey = "geminiUseDecisionRanking"

    static var visionModelID: String {
        get {
            let stored = UserDefaults.standard.string(forKey: visionModelIDKey)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return stored.isEmpty ? GeminiCatalog.defaultVisionModelID : stored
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: visionModelIDKey)
            } else {
                UserDefaults.standard.set(trimmed, forKey: visionModelIDKey)
            }
        }
    }

    static var imageModelID: String {
        get {
            let stored = UserDefaults.standard.string(forKey: imageModelIDKey)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return GeminiCatalog.resolveImageModel(id: stored).id
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: imageModelIDKey)
            } else {
                UserDefaults.standard.set(trimmed, forKey: imageModelIDKey)
            }
        }
    }

    static var preferredVisionProvider: AIVisionProvider {
        get {
            guard let raw = UserDefaults.standard.string(forKey: preferredVisionProviderKey),
                  let parsed = AIVisionProvider(rawValue: raw) else {
                return .gemini
            }
            return parsed
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: preferredVisionProviderKey)
        }
    }

    static var useDecisionRanking: Bool {
        get {
            guard UserDefaults.standard.object(forKey: useDecisionRankingKey) != nil else {
                return true
            }
            return UserDefaults.standard.bool(forKey: useDecisionRankingKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: useDecisionRankingKey)
        }
    }

    static var selectedVisionModel: GeminiModel {
        GeminiCatalog.resolveVisionModel(id: visionModelID)
    }

    static var selectedImageModel: GeminiModel {
        GeminiCatalog.resolveImageModel(id: imageModelID)
    }
}

struct AIBackendError: Error, Equatable, Sendable {
    var isAuthError: Bool
    var userSummary: String?

    init(zen error: ZenError) {
        self.isAuthError = (error == .unauthorized || error == .forbidden)
        self.userSummary = error.userSummary
    }

    init(gemini error: GeminiError) {
        self.isAuthError = (error == .unauthorized || error == .forbidden)
        self.userSummary = error.userSummary
    }
}

enum ActiveAIVisionBackend: Sendable {
    case gemini(model: GeminiModel, apiKey: String, useDecisionRanking: Bool)
    case openCodeZen(model: ZenModel, token: String)

    var modelDisplayName: String {
        switch self {
        case let .gemini(model, _, _):
            return model.name
        case let .openCodeZen(model, _):
            return model.name
        }
    }

    var rankingModelDisplayName: String {
        switch self {
        case let .gemini(model, _, useDecisionRanking):
            return useDecisionRanking ? "Gemini Decision 1" : model.name
        case let .openCodeZen(model, _):
            return model.name
        }
    }

    var providerDisplayName: String {
        switch self {
        case .gemini:
            return "Gemini"
        case .openCodeZen:
            return "OpenCode Zen"
        }
    }

    var authFailureNotice: String {
        switch self {
        case .gemini:
            return Copy.geminiUnauthorized
        case .openCodeZen:
            return Copy.aiUnauthorized
        }
    }

    @MainActor
    static func resolve() -> ActiveAIVisionBackend? {
        let geminiKey = GeminiKeychain.effectiveKey()
        let zenToken = (try? OpenCodeZenKeychain.store.readToken())?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let hasGemini = !geminiKey.isEmpty
        let hasZen = !zenToken.isEmpty

        switch (hasGemini, hasZen, GeminiPreferences.preferredVisionProvider) {
        case (true, true, .gemini), (true, false, _):
            return .gemini(
                model: GeminiPreferences.selectedVisionModel,
                apiKey: geminiKey,
                useDecisionRanking: GeminiPreferences.useDecisionRanking
            )
        case (true, true, .openCodeZen), (false, true, _):
            return .openCodeZen(model: OpenCodeZenPreferences.selectedModel, token: zenToken)
        case (false, false, _):
            return nil
        }
    }

    func planQueries(programName: String) async -> Result<[String], AIBackendError>? {
        switch self {
        case let .gemini(model, apiKey, _):
            return await GeminiClient.planQueries(
                programName: programName,
                modelID: model.id,
                apiKey: apiKey
            )?.mapError(AIBackendError.init(gemini:))
        case let .openCodeZen(model, token):
            return await OpenCodeZenClient.planQueries(
                programName: programName,
                model: model,
                token: token
            )?.mapError(AIBackendError.init(zen:))
        }
    }

    func rankCandidates(
        programName: String,
        candidates: [ZenImageInput],
        cardTemplate: CardTemplate = .barcode
    ) async -> Result<[ZenRankedCandidate], AIBackendError>? {
        switch self {
        case let .gemini(model, apiKey, useDecisionRanking):
            return await GeminiClient.rankCandidates(
                programName: programName,
                candidates: candidates,
                cardTemplate: cardTemplate,
                modelID: model.id,
                apiKey: apiKey,
                useDecisionModel: useDecisionRanking
            )?.mapError(AIBackendError.init(gemini:))
        case let .openCodeZen(model, token):
            return await OpenCodeZenClient.rankCandidates(
                programName: programName,
                candidates: candidates,
                cardTemplate: cardTemplate,
                model: model,
                token: token
            )?.mapError(AIBackendError.init(zen:))
        }
    }

    func extractCardFields(
        from images: [CGImage],
        detectedBarcodes: [String],
        detectedTemplate: CardTemplate? = nil
    ) async -> Result<ExtractedCardFields, AIBackendError>? {
        switch self {
        case let .gemini(model, apiKey, _):
            return await GeminiClient.extractCardFields(
                from: images,
                detectedBarcodes: detectedBarcodes,
                detectedTemplate: detectedTemplate,
                modelID: model.id,
                apiKey: apiKey
            )?.mapError(AIBackendError.init(gemini:))
        case let .openCodeZen(model, token):
            return await OpenCodeZenClient.extractCardFields(
                from: images,
                detectedBarcodes: detectedBarcodes,
                detectedTemplate: detectedTemplate,
                model: model,
                token: token
            )?.mapError(AIBackendError.init(zen:))
        }
    }
}

enum GeminiClient {
    private static let logger = Logger(subsystem: "app.loyaltybase.LoyaltyBase", category: "Gemini")

    static func planQueries(
        programName: String,
        modelID: String,
        apiKey: String
    ) async -> Result<[String], GeminiError>? {
        guard let httpRequest = try? makeGeminiQueryPlanRequest(
            programName: programName,
            modelID: modelID,
            apiKey: apiKey
        ) else {
            return .failure(.invalidResponse)
        }
        guard let textResult = await sendForText(httpRequest, modelID: modelID, operation: "planQueries") else {
            return nil
        }
        return textResult.map { text in
            parseZenQueryPlan(from: text, fallbackProgramName: programName)
        }
    }

    static func rankCandidates(
        programName: String,
        candidates: [ZenImageInput],
        cardTemplate: CardTemplate = .barcode,
        modelID: String,
        apiKey: String,
        useDecisionModel: Bool = true
    ) async -> Result<[ZenRankedCandidate], GeminiError>? {
        guard !candidates.isEmpty else { return .failure(.invalidResponse) }

        if useDecisionModel,
           let decisionRequest = try? makeGeminiDecisionVisualRankRequest(
               programName: programName,
               candidates: candidates,
               cardTemplate: cardTemplate,
               apiKey: apiKey
           ) {
            guard let raw = await perform(decisionRequest, modelID: GeminiCatalog.decisionModelID, operation: "rankCandidatesDecision") else {
                return nil
            }
            switch raw {
            case let .success((status, data)):
                let decisionResult = extractGeminiDecisionVisualRanking(
                    status: status,
                    body: data,
                    candidateCount: candidates.count
                )
                switch decisionResult {
                case let .success(ranked):
                    return .success(combineVisualAndLocalScores(ranked, candidates: candidates, cardTemplate: cardTemplate))
                case .failure(.unauthorized), .failure(.forbidden), .failure(.rateLimited):
                    return decisionResult
                case let .failure(error):
                    let preview = String(data: data.prefix(240), encoding: .utf8) ?? ""
                    logger.notice("gemini-decision-1 unavailable (\(String(describing: error), privacy: .public), HTTP \(status)); falling back to \(modelID, privacy: .public). body=\(preview, privacy: .public)")
                }
            case let .failure(error):
                logger.notice("gemini-decision-1 network error (\(String(describing: error), privacy: .public)); falling back to \(modelID, privacy: .public)")
            }
        }

        guard let httpRequest = try? makeGeminiVisualRankRequest(
            programName: programName,
            candidates: candidates,
            cardTemplate: cardTemplate,
            modelID: modelID,
            apiKey: apiKey
        ) else {
            return .failure(.invalidResponse)
        }
        guard let textResult = await sendForText(httpRequest, modelID: modelID, operation: "rankCandidates") else {
            return nil
        }
        switch textResult {
        case let .success(text):
            if let ranked = parseZenVisualRanking(from: text, candidateCount: candidates.count) {
                return .success(combineVisualAndLocalScores(ranked, candidates: candidates, cardTemplate: cardTemplate))
            }
            logger.error("rankCandidates parse failed for \(modelID, privacy: .public); snippet: \(String(text.prefix(240)), privacy: .public)")
            return .failure(.invalidResponse)
        case let .failure(error):
            return .failure(error)
        }
    }

    static func extractCardFields(
        from images: [CGImage],
        detectedBarcodes: [String],
        detectedTemplate: CardTemplate? = nil,
        modelID: String,
        apiKey: String
    ) async -> Result<ExtractedCardFields, GeminiError>? {
        guard let httpRequest = try? makeGeminiCardExtractionRequest(
            images: images,
            detectedBarcodes: detectedBarcodes,
            modelID: modelID,
            apiKey: apiKey
        ) else {
            return .failure(.invalidResponse)
        }
        guard let textResult = await sendForText(httpRequest, modelID: modelID, operation: "extractCardFields") else {
            return nil
        }
        switch textResult {
        case let .success(text):
            if let extracted = parseZenCardExtraction(
                from: text,
                detectedBarcodes: detectedBarcodes,
                detectedTemplate: detectedTemplate
            ) {
                return .success(extracted)
            }
            logger.error("extractCardFields parse failed for \(modelID, privacy: .public); snippet: \(String(text.prefix(240)), privacy: .public)")
            return .failure(.invalidResponse)
        case let .failure(error):
            return .failure(error)
        }
    }

    static func lookupBrandStyle(
        programName: String,
        modelID: String,
        apiKey: String
    ) async -> Result<GeminiBrandStyleBrief, GeminiError>? {
        guard let httpRequest = try? makeGeminiBrandStyleBriefRequest(
            programName: programName,
            modelID: modelID,
            apiKey: apiKey
        ) else {
            return .failure(.invalidResponse)
        }
        guard let raw = await perform(httpRequest, modelID: modelID, operation: "lookupBrandStyle") else {
            return nil
        }
        switch raw {
        case let .success((status, data)):
            let textResult = extractGeminiInteractionTextWithGrounding(status: status, body: data)
            switch textResult {
            case let .success((text, grounding)):
                if let brief = parseGeminiBrandStyleBrief(from: text, grounding: grounding) {
                    return .success(brief)
                }
                logger.error("lookupBrandStyle parse failed for \(modelID, privacy: .public); snippet: \(String(text.prefix(240)), privacy: .public)")
                return .failure(.invalidResponse)
            case let .failure(error):
                return .failure(error)
            }
        case let .failure(error):
            return .failure(error)
        }
    }

    static func generateCardArtwork(
        programName: String,
        stylePrompt: String,
        cardTemplate: CardTemplate = .barcode,
        references: [GeminiArtworkReference] = [],
        brandBrief: GeminiBrandStyleBrief? = nil,
        useGoogleSearch: Bool = true,
        modelID: String,
        apiKey: String
    ) async -> Result<GeminiGeneratedImage, GeminiError>? {
        guard let httpRequest = try? makeGeminiCardArtworkRequest(
            programName: programName,
            stylePrompt: stylePrompt,
            cardTemplate: cardTemplate,
            references: references,
            brandBrief: brandBrief,
            useGoogleSearch: useGoogleSearch,
            modelID: modelID,
            apiKey: apiKey
        ) else {
            return .failure(.invalidResponse)
        }
        return await sendForImage(httpRequest, modelID: modelID, operation: "generateCardArtwork")
    }

    static func restoreCardArtwork(
        from image: CGImage,
        programName: String,
        memberName: String,
        cardTemplate: CardTemplate = .barcode,
        modelID: String,
        apiKey: String
    ) async -> Result<GeminiGeneratedImage, GeminiError>? {
        guard let httpRequest = try? makeGeminiRestoreArtworkRequest(
            image: image,
            programName: programName,
            memberName: memberName,
            cardTemplate: cardTemplate,
            modelID: modelID,
            apiKey: apiKey
        ) else {
            return .failure(.invalidResponse)
        }
        return await sendForImage(httpRequest, modelID: modelID, operation: "restoreCardArtwork")
    }

    static func reworkCardArtwork(
        from existingArtwork: CGImage,
        programName: String,
        fromTemplate: CardTemplate,
        toTemplate: CardTemplate,
        stylePrompt: String = "",
        modelID: String,
        apiKey: String
    ) async -> Result<GeminiGeneratedImage, GeminiError>? {
        guard let httpRequest = try? makeGeminiReworkArtworkRequest(
            existingArtwork: existingArtwork,
            programName: programName,
            fromTemplate: fromTemplate,
            toTemplate: toTemplate,
            stylePrompt: stylePrompt,
            modelID: modelID,
            apiKey: apiKey
        ) else {
            return .failure(.invalidResponse)
        }
        return await sendForImage(httpRequest, modelID: modelID, operation: "reworkCardArtwork")
    }

    private static func sendForText(
        _ request: GeminiHTTPRequest,
        modelID: String,
        operation: String
    ) async -> Result<String, GeminiError>? {
        guard let raw = await perform(request, modelID: modelID, operation: operation) else {
            return nil
        }
        switch raw {
        case let .success((status, data)):
            let result = extractGeminiInteractionText(status: status, body: data)
            if case let .failure(err) = result {
                let preview = String(data: data.prefix(240), encoding: .utf8) ?? ""
                logger.error("\(operation, privacy: .public) failed for \(modelID, privacy: .public) HTTP \(status): \(String(describing: err), privacy: .public) body=\(preview, privacy: .public)")
            }
            return result
        case let .failure(error):
            return .failure(error)
        }
    }

    private static func sendForImage(
        _ request: GeminiHTTPRequest,
        modelID: String,
        operation: String
    ) async -> Result<GeminiGeneratedImage, GeminiError>? {
        guard let raw = await perform(request, modelID: modelID, operation: operation) else {
            return nil
        }
        switch raw {
        case let .success((status, data)):
            let result = extractGeminiInteractionImage(status: status, body: data)
            if case let .failure(err) = result {
                let preview = String(data: data.prefix(240), encoding: .utf8) ?? ""
                logger.error("\(operation, privacy: .public) failed for \(modelID, privacy: .public) HTTP \(status): \(String(describing: err), privacy: .public) body=\(preview, privacy: .public)")
            }
            return result
        case let .failure(error):
            return .failure(error)
        }
    }

    private static func perform(
        _ geminiRequest: GeminiHTTPRequest,
        modelID: String,
        operation: String
    ) async -> Result<(Int, Data), GeminiError>? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = geminiRequest.timeout
        configuration.timeoutIntervalForResource = geminiRequest.timeout
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        var urlRequest = URLRequest(url: geminiRequest.url, timeoutInterval: geminiRequest.timeout)
        urlRequest.httpMethod = "POST"
        urlRequest.httpBody = geminiRequest.body
        for (header, value) in geminiRequest.headers {
            urlRequest.setValue(value, forHTTPHeaderField: header)
        }

        do {
            let (data, response) = try await session.data(for: urlRequest)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            return .success((status, data))
        } catch is CancellationError {
            return nil
        } catch let error as URLError where error.code == .cancelled {
            return nil
        } catch let error as URLError where error.code == .timedOut {
            logger.error("\(operation, privacy: .public) timed out for \(modelID, privacy: .public)")
            return .failure(.networkError("timed out"))
        } catch {
            logger.error("\(operation, privacy: .public) network error for \(modelID, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return .failure(.networkError(error.localizedDescription))
        }
    }
}
