import CoreGraphics
import Foundation
import LoyaltyBaseCore
import OSLog

extension Notification.Name {
    static let loyaltyBaseSettingsChanged = Notification.Name("app.loyaltybase.settingsChanged")
}

enum OpenCodeZenKeychain {
    static let service = "app.loyaltybase.LoyaltyBase"
    static let account = "opencode-zen-token"

    static var store: KeychainTokenStore {
        KeychainTokenStore(service: service, account: account)
    }
}

@MainActor
final class OpenCodeZenCatalogCache {
    static let shared = OpenCodeZenCatalogCache()
    private(set) var models: [ZenModel] = ZenCatalog.fallbackModels
    private(set) var loadedLive = false

    func update(_ fetched: [ZenModel]) {
        guard !fetched.isEmpty else { return }
        models = fetched
        loadedLive = true
        if let current = fetched.first(where: { $0.id == OpenCodeZenPreferences.selectedModelID }) {
            OpenCodeZenPreferences.saveMetadata(for: current)
        }
    }
}

enum OpenCodeZenPreferences {
    private static let modelIDKey = "opencodeZenModelID"
    private static let modelFamilyKey = "opencodeZenModelFamily"
    private static let modelNameKey = "opencodeZenModelName"
    private static let modelLowEffortKey = "opencodeZenModelLowEffort"

    static var selectedModelID: String {
        get {
            let stored = UserDefaults.standard.string(forKey: modelIDKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return stored.isEmpty ? ZenCatalog.defaultModelID : stored
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: modelIDKey)
            } else {
                UserDefaults.standard.set(trimmed, forKey: modelIDKey)
            }
        }
    }

    static func saveMetadata(for model: ZenModel) {
        UserDefaults.standard.set(model.apiFamily.rawValue, forKey: modelFamilyKey)
        UserDefaults.standard.set(model.name, forKey: modelNameKey)
        if let effort = model.lowReasoningEffort {
            UserDefaults.standard.set(effort, forKey: modelLowEffortKey)
        } else {
            UserDefaults.standard.removeObject(forKey: modelLowEffortKey)
        }
    }

    static func selectModel(_ model: ZenModel) {
        selectedModelID = model.id
        saveMetadata(for: model)
    }

    @MainActor
    static var selectedModel: ZenModel {
        let savedFamily = UserDefaults.standard.string(forKey: modelFamilyKey).flatMap(ZenAPIFamily.init(rawValue:))
        let savedName = UserDefaults.standard.string(forKey: modelNameKey)
        let savedLowEffort = UserDefaults.standard.string(forKey: modelLowEffortKey)
        return ZenCatalog.resolveModel(
            id: selectedModelID,
            in: OpenCodeZenCatalogCache.shared.models,
            savedFamily: savedFamily,
            savedName: savedName,
            savedLowEffort: savedLowEffort
        )
    }
}

enum OpenCodeZenClient {
    private static let logger = Logger(subsystem: "app.loyaltybase.LoyaltyBase", category: "OpenCodeZen")

    static func fetchModels() async -> [ZenModel]? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 15
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: ZenCatalog.modelsURL, timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            let parsed = ZenCatalog.parseModels(from: data)
            return parsed.isEmpty ? nil : parsed
        } catch {
            return nil
        }
    }

    static func planQueries(
        programName: String,
        model: ZenModel,
        token: String
    ) async -> Result<[String], ZenError>? {
        guard let httpRequest = try? makeZenQueryPlanRequest(programName: programName, model: model, token: token) else {
            return .failure(.invalidResponse)
        }
        guard let textResult = await send(httpRequest, model: model, operation: "planQueries") else {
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
        model: ZenModel,
        token: String
    ) async -> Result<[ZenRankedCandidate], ZenError>? {
        guard !candidates.isEmpty else { return .failure(.invalidResponse) }
        guard let httpRequest = try? makeZenVisualRankRequest(
            programName: programName,
            candidates: candidates,
            cardTemplate: cardTemplate,
            model: model,
            token: token
        ) else {
            return .failure(.invalidResponse)
        }
        guard let textResult = await send(httpRequest, model: model, operation: "rankCandidates") else {
            return nil
        }
        switch textResult {
        case let .success(text):
            if let ranked = parseZenVisualRanking(from: text, candidateCount: candidates.count) {
                return .success(combineVisualAndLocalScores(ranked, candidates: candidates, cardTemplate: cardTemplate))
            }
            logger.error("rankCandidates parse failed for \(model.id, privacy: .public); snippet: \(String(text.prefix(240)), privacy: .public)")
            return .failure(.invalidResponse)
        case let .failure(error):
            return .failure(error)
        }
    }

    static func extractCardFields(
        from image: CGImage,
        detectedBarcodes: [String],
        detectedTemplate: CardTemplate? = nil,
        model: ZenModel,
        token: String
    ) async -> Result<ExtractedCardFields, ZenError>? {
        await extractCardFields(
            from: [image],
            detectedBarcodes: detectedBarcodes,
            detectedTemplate: detectedTemplate,
            model: model,
            token: token
        )
    }

    static func extractCardFields(
        from images: [CGImage],
        detectedBarcodes: [String],
        detectedTemplate: CardTemplate? = nil,
        model: ZenModel,
        token: String
    ) async -> Result<ExtractedCardFields, ZenError>? {
        guard let httpRequest = try? makeZenCardExtractionRequest(
            images: images,
            detectedBarcodes: detectedBarcodes,
            model: model,
            token: token
        ) else {
            return .failure(.invalidResponse)
        }
        guard let textResult = await send(httpRequest, model: model, operation: "extractCardFields") else {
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
            logger.error("extractCardFields parse failed for \(model.id, privacy: .public); snippet: \(String(text.prefix(240)), privacy: .public)")
            return .failure(.invalidResponse)
        case let .failure(error):
            return .failure(error)
        }
    }

    private static func send(_ zenRequest: ZenHTTPRequest, model: ZenModel, operation: String) async -> Result<String, ZenError>? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = zenRequest.timeout
        configuration.timeoutIntervalForResource = zenRequest.timeout
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        var urlRequest = URLRequest(url: zenRequest.url, timeoutInterval: zenRequest.timeout)
        urlRequest.httpMethod = "POST"
        urlRequest.httpBody = zenRequest.body
        for (header, value) in zenRequest.headers {
            urlRequest.setValue(value, forHTTPHeaderField: header)
        }

        do {
            let (data, response) = try await session.data(for: urlRequest)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let result = extractZenResponseText(apiFamily: model.apiFamily, status: status, body: data)
            if case let .failure(err) = result {
                let preview = String(data: data.prefix(240), encoding: .utf8) ?? ""
                logger.error("\(operation, privacy: .public) failed for \(model.id, privacy: .public) [\(model.apiFamily.rawValue, privacy: .public)] HTTP \(status): \(String(describing: err), privacy: .public) body=\(preview, privacy: .public)")
            }
            return result
        } catch is CancellationError {
            return nil
        } catch let error as URLError where error.code == .cancelled {
            return nil
        } catch let error as URLError where error.code == .timedOut {
            logger.error("\(operation, privacy: .public) timed out for \(model.id, privacy: .public)")
            return .failure(.networkError("timed out"))
        } catch {
            logger.error("\(operation, privacy: .public) network error for \(model.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return .failure(.networkError(error.localizedDescription))
        }
    }
}
