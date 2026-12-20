import LoyaltyBaseCore
import SwiftUI

struct SettingsView: View {
    #if RemoteAccess
    @ObservedObject var serverController: ServerController
    #endif

    @State private var geminiEditor = SettingsEditor(token: "", message: nil)
    @State private var revealGeminiKey = false
    @State private var geminiStatus: String?
    @State private var geminiVisionModelID = GeminiPreferences.visionModelID
    @State private var geminiImageModelID = GeminiPreferences.imageModelID
    @State private var geminiUseDecisionRanking = GeminiPreferences.useDecisionRanking

    var body: some View {
        #if RemoteAccess
        TabView {
            RemoteAccessSettingsView(serverController: serverController)
                .tabItem {
                    Label("Remote Access", systemImage: "network")
                }

            googleAIForm
                .tabItem {
                    Label("Google AI", systemImage: "sparkles")
                }
        }
        .frame(minWidth: 580, idealWidth: 580, minHeight: 460)
        #else
        googleAIForm
            .frame(minWidth: 540, idealWidth: 540, minHeight: 300)
        #endif
    }

    private var googleAIForm: some View {
        Form {
            Section("Google Gemini (Search, Scanning & Artwork Studio)") {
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

                Toggle("Use Gemini Decision 2 for visual ranking", isOn: $geminiUseDecisionRanking)
                Text("Evaluates card search candidates in one calibrated 0-output-token pass (automatically falls back to the vision model if unavailable).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
        }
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
}
