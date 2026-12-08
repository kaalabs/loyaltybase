import LoyaltyBaseCore
import SwiftUI

enum BraveTokenKeychain {
    static let service = "app.loyaltybase.LoyaltyBase"
    static let account = "brave-search-token"
}

struct SettingsView: View {
    @ObservedObject var serverController: ServerController

    @State private var braveEditor = SettingsEditor(token: "", message: nil)
    @State private var revealBraveToken = false
    @State private var braveStatus: String?

    @State private var geminiEditor = SettingsEditor(token: "", message: nil)
    @State private var revealGeminiKey = false
    @State private var geminiStatus: String?
    @State private var geminiVisionModelID = GeminiPreferences.visionModelID
    @State private var geminiImageModelID = GeminiPreferences.imageModelID
    @State private var geminiUseDecisionRanking = GeminiPreferences.useDecisionRanking
    @State private var preferredVisionProvider = GeminiPreferences.preferredVisionProvider

    @State private var zenEditor = SettingsEditor(token: "", message: nil)
    @State private var revealZenToken = false
    @State private var zenStatus: String?

    @State private var selectedModelID = OpenCodeZenPreferences.selectedModelID
    @State private var models: [ZenModel] = OpenCodeZenCatalogCache.shared.models
    @State private var isLoadingModels = false
    @State private var catalogNote: String?

    var body: some View {
        TabView {
            RemoteAccessSettingsView(serverController: serverController)
                .tabItem {
                    Label("Remote Access", systemImage: "network")
                }

            aiAndSearchForm
                .tabItem {
                    Label("AI & Search", systemImage: "sparkles")
                }
        }
        .frame(minWidth: 580, idealWidth: 580, minHeight: 500)
    }

    private var aiAndSearchForm: some View {
        Form {
            Section("Gemini API (Artwork Studio, Scanning & Search)") {
                HStack {
                    if revealGeminiKey {
                        TextField("Gemini API key", text: $geminiEditor.token)
                            .autocorrectionDisabled()
                            .onSubmit(saveGeminiKey)
                    } else {
                        SecureField("Gemini API key", text: $geminiEditor.token)
                            .textContentType(.password)
                            .onSubmit(saveGeminiKey)
                    }
                    Button {
                        revealGeminiKey.toggle()
                    } label: {
                        Image(systemName: revealGeminiKey ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .help(revealGeminiKey ? "Hide key" : "Show key")
                    .accessibilityLabel(revealGeminiKey ? "Hide Gemini API key" : "Show Gemini API key")
                }
                HStack {
                    if let message = geminiEditor.message {
                        Text(message)
                            .foregroundStyle(.red)
                            .font(.callout)
                    } else if let geminiStatus {
                        Text(geminiStatus)
                            .foregroundStyle(.secondary)
                            .font(.callout)
                    }
                    Spacer()
                    Button("Save", action: saveGeminiKey)
                }

                Picker("Vision & search model", selection: $geminiVisionModelID) {
                    ForEach(GeminiCatalog.visionModels) { model in
                        Text(model.displayLabel).tag(model.id)
                    }
                }

                Picker("Artwork studio model", selection: $geminiImageModelID) {
                    ForEach(GeminiCatalog.imageModels) { model in
                        Text(model.displayLabel).tag(model.id)
                    }
                }

                Toggle("Use Gemini Decision 1 for visual ranking", isOn: $geminiUseDecisionRanking)
                Text("Evaluates card search candidates in one calibrated 0-output-token pass (automatically falls back to the vision model if unavailable).")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker("Scanning & search provider", selection: $preferredVisionProvider) {
                    ForEach(AIVisionProvider.allCases) { provider in
                        Text(provider.label).tag(provider)
                    }
                }
                Text("Used when both Gemini and OpenCode Zen keys are configured. Artwork generation & scan restoration always use Gemini.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Brave Search (Web Image Search)") {
                HStack {
                    if revealBraveToken {
                        TextField("Brave Search API token", text: $braveEditor.token)
                            .autocorrectionDisabled()
                            .onSubmit(saveBraveToken)
                    } else {
                        SecureField("Brave Search API token", text: $braveEditor.token)
                            .textContentType(.password)
                            .onSubmit(saveBraveToken)
                    }
                    Button {
                        revealBraveToken.toggle()
                    } label: {
                        Image(systemName: revealBraveToken ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .help(revealBraveToken ? "Hide token" : "Show token")
                    .accessibilityLabel(revealBraveToken ? "Hide Brave token" : "Show Brave token")
                }
                HStack {
                    if let message = braveEditor.message {
                        Text(message)
                            .foregroundStyle(.red)
                            .font(.callout)
                    } else if let braveStatus {
                        Text(braveStatus)
                            .foregroundStyle(.secondary)
                            .font(.callout)
                    }
                    Spacer()
                    Button("Save", action: saveBraveToken)
                }
            }

            Section("OpenCode Zen (AI Search & Card Scanning)") {
                HStack {
                    if revealZenToken {
                        TextField("OpenCode Zen API key", text: $zenEditor.token)
                            .autocorrectionDisabled()
                            .onSubmit(saveZenToken)
                    } else {
                        SecureField("OpenCode Zen API key", text: $zenEditor.token)
                            .textContentType(.password)
                            .onSubmit(saveZenToken)
                    }
                    Button {
                        revealZenToken.toggle()
                    } label: {
                        Image(systemName: revealZenToken ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .help(revealZenToken ? "Hide key" : "Show key")
                    .accessibilityLabel(revealZenToken ? "Hide OpenCode Zen key" : "Show OpenCode Zen key")
                }
                HStack {
                    if let message = zenEditor.message {
                        Text(message)
                            .foregroundStyle(.red)
                            .font(.callout)
                    } else if let zenStatus {
                        Text(zenStatus)
                            .foregroundStyle(.secondary)
                            .font(.callout)
                    }
                    Spacer()
                    Button("Save", action: saveZenToken)
                }

                HStack {
                    Picker("Vision model", selection: $selectedModelID) {
                        ForEach(availableModels) { model in
                            Text(model.displayLabel).tag(model.id)
                        }
                    }
                    Button {
                        Task { await refreshModels() }
                    } label: {
                        if isLoadingModels {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(isLoadingModels)
                    .help("Refresh model catalog from OpenCode Zen")
                    .accessibilityLabel("Refresh OpenCode Zen models")
                }
                if let catalogNote {
                    Text(catalogNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: geminiEditor.token) { _, _ in
            geminiStatus = nil
        }
        .onChange(of: geminiVisionModelID) { _, newValue in
            GeminiPreferences.visionModelID = newValue
            NotificationCenter.default.post(name: .loyaltyBaseSettingsChanged, object: nil)
        }
        .onChange(of: geminiImageModelID) { _, newValue in
            GeminiPreferences.imageModelID = newValue
            NotificationCenter.default.post(name: .loyaltyBaseSettingsChanged, object: nil)
        }
        .onChange(of: geminiUseDecisionRanking) { _, newValue in
            GeminiPreferences.useDecisionRanking = newValue
            NotificationCenter.default.post(name: .loyaltyBaseSettingsChanged, object: nil)
        }
        .onChange(of: preferredVisionProvider) { _, newValue in
            GeminiPreferences.preferredVisionProvider = newValue
            NotificationCenter.default.post(name: .loyaltyBaseSettingsChanged, object: nil)
        }
        .onChange(of: braveEditor.token) { _, _ in
            braveStatus = nil
        }
        .onChange(of: zenEditor.token) { _, _ in
            zenStatus = nil
        }
        .onChange(of: selectedModelID) { _, newValue in
            let resolved = ZenCatalog.resolveModel(id: newValue, in: availableModels)
            OpenCodeZenPreferences.selectModel(resolved)
            NotificationCenter.default.post(name: .loyaltyBaseSettingsChanged, object: nil)
        }
        .onAppear {
            var geminiCopy = geminiEditor
            geminiCopy.load(from: GeminiKeychain.store)
            geminiEditor = geminiCopy
            if geminiCopy.token.isEmpty,
               let resolved = GeminiKeychain.resolvedKey(),
               resolved.source != "Keychain" {
                geminiStatus = "Using \(resolved.source) from environment (save here to override)."
            } else {
                geminiStatus = nil
            }
            geminiVisionModelID = GeminiPreferences.visionModelID
            geminiImageModelID = GeminiPreferences.imageModelID
            geminiUseDecisionRanking = GeminiPreferences.useDecisionRanking
            preferredVisionProvider = GeminiPreferences.preferredVisionProvider

            var braveCopy = braveEditor
            braveCopy.load(from: braveTokenStore)
            braveEditor = braveCopy
            braveStatus = nil

            var zenCopy = zenEditor
            zenCopy.load(from: OpenCodeZenKeychain.store)
            zenEditor = zenCopy
            zenStatus = nil

            selectedModelID = OpenCodeZenPreferences.selectedModelID
            models = OpenCodeZenCatalogCache.shared.models
            if !OpenCodeZenCatalogCache.shared.loadedLive {
                Task { await refreshModels() }
            }
        }
    }

    private var availableModels: [ZenModel] {
        if models.contains(where: { $0.id == selectedModelID }) {
            return models
        }
        let resolved = ZenCatalog.resolveModel(id: selectedModelID, in: models)
        return [resolved] + models
    }

    private func saveGeminiKey() {
        var copy = geminiEditor
        copy.save(to: GeminiKeychain.store)
        geminiEditor = copy
        if copy.message == nil {
            geminiStatus = copy.token.isEmpty ? "Key removed." : "Saved."
            NotificationCenter.default.post(name: .loyaltyBaseSettingsChanged, object: nil)
        } else {
            geminiStatus = nil
        }
    }

    private func saveBraveToken() {
        var copy = braveEditor
        copy.save(to: braveTokenStore)
        braveEditor = copy
        if copy.message == nil {
            braveStatus = copy.token.isEmpty ? "Token removed." : "Saved."
        } else {
            braveStatus = nil
        }
    }

    private func saveZenToken() {
        var copy = zenEditor
        copy.save(to: OpenCodeZenKeychain.store)
        zenEditor = copy
        if copy.message == nil {
            zenStatus = copy.token.isEmpty ? "Key removed." : "Saved."
            NotificationCenter.default.post(name: .loyaltyBaseSettingsChanged, object: nil)
        } else {
            zenStatus = nil
        }
    }

    private func refreshModels() async {
        guard !isLoadingModels else { return }
        isLoadingModels = true
        defer { isLoadingModels = false }
        if let fetched = await OpenCodeZenClient.fetchModels() {
            OpenCodeZenCatalogCache.shared.update(fetched)
            models = fetched
            catalogNote = "\(fetched.count) paid vision models available from OpenCode Zen."
        } else {
            catalogNote = "Using built-in vision model list (could not reach OpenCode Zen)."
        }
    }

    private var braveTokenStore: KeychainTokenStore {
        KeychainTokenStore(service: BraveTokenKeychain.service, account: BraveTokenKeychain.account)
    }
}
