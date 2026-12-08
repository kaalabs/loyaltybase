import LoyaltyBaseCore
import SwiftUI

struct ConnectionSettingsView: View {
    @ObservedObject var syncEngine: SyncEngine
    @ObservedObject var connectionStore: ClientConnectionStore
    @ObservedObject var tailscaleManager: TailscaleSessionManager
    var onRequestQRScan: () -> Void

    init(syncEngine: SyncEngine, onRequestQRScan: @escaping () -> Void) {
        self.syncEngine = syncEngine
        self.connectionStore = syncEngine.connectionStore
        self.tailscaleManager = syncEngine.tailscaleManager
        self.onRequestQRScan = onRequestQRScan
    }

    @Environment(\.dismiss) private var dismiss
    @State private var controlURLDraft = ""
    @State private var authKeyDraft = ""
    @State private var showAdvanced = false
    @State private var activeLoginURL: IdentifiableURL?
    @State private var confirmUnpair = false
    @State private var confirmTailscaleReset = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Paired Mac Server") {
                    if let profile = syncEngine.connectionStore.profile {
                        LabeledContent("Server") {
                            Text(profile.serverURL.absoluteString)
                                .font(.caption.monospaced())
                                .lineLimit(1)
                        }
                        LabeledContent("Cached Cards", value: "\(syncEngine.cards.count)")
                        if let lastSynced = syncEngine.cache.snapshot.lastSyncedAt {
                            LabeledContent("Last Synced", value: lastSynced.formatted(.relative(presentation: .named)))
                        }
                        Button("Sync Now") {
                            Task { await syncEngine.syncNow() }
                        }
                    } else {
                        Text("Not paired with a Mac server.")
                            .foregroundStyle(.secondary)
                    }

                    Button("Scan New Pairing QR Code…") {
                        onRequestQRScan()
                    }
                }

                Section("Built-in Tailscale") {
                    LabeledContent("Status", value: tailscaleStatusLabel)

                    if case let .needsLogin(url) = syncEngine.tailscaleManager.state, let url {
                        Button("Sign in to Tailscale…") {
                            activeLoginURL = IdentifiableURL(url: url)
                        }
                        .buttonStyle(.borderedProminent)
                    }

                    DisclosureGroup("Advanced (Headscale & VPN Mode)", isExpanded: $showAdvanced) {
                        TextField("Custom Control URL (optional)", text: $controlURLDraft)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)

                        SecureField("Tailscale Auth Key (optional)", text: $authKeyDraft)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        Toggle("Use System Tailscale VPN App Instead", isOn: $connectionStore.useSystemTailscaleVPN)

                        Button("Save & Reconnect") {
                            syncEngine.connectionStore.customControlURL = controlURLDraft
                            let trimmedKey = authKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            try? ClientKeychain.tailscaleAuthKeyStore.writeToken(trimmedKey)
                            syncEngine.startTransportAndSync()
                        }

                        Button("Sign Out of Embedded Tailscale…", role: .destructive) {
                            confirmTailscaleReset = true
                        }
                    }
                }

                if syncEngine.connectionStore.profile != nil {
                    Section {
                        Button("Unpair & Clear Offline Cache…", role: .destructive) {
                            confirmUnpair = true
                        }
                    }
                }
            }
            .navigationTitle("Connection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                controlURLDraft = syncEngine.connectionStore.customControlURL
                authKeyDraft = (try? ClientKeychain.tailscaleAuthKeyStore.readToken()) ?? ""
            }
            .sheet(item: $activeLoginURL) { item in
                SafariAuthSheet(url: item.url)
                    .ignoresSafeArea()
            }
            .confirmationDialog(
                "Unpair from your Mac and remove cached cards?",
                isPresented: $confirmUnpair,
                titleVisibility: .visible
            ) {
                Button("Unpair & Clear Cache", role: .destructive) {
                    Task { await syncEngine.unpairAndClearCache() }
                }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog(
                "Sign out of built-in Tailscale?",
                isPresented: $confirmTailscaleReset,
                titleVisibility: .visible
            ) {
                Button("Sign Out", role: .destructive) {
                    Task { await syncEngine.tailscaleManager.signOutAndResetState() }
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    private var tailscaleStatusLabel: String {
        if syncEngine.connectionStore.useSystemTailscaleVPN {
            return "Using System Tailscale VPN"
        }
        switch syncEngine.tailscaleManager.state {
        case .stopped: return "Stopped"
        case .starting: return "Starting…"
        case .needsLogin: return "Sign-in required"
        case .running: return "Connected"
        case let .failed(msg): return "Error: \(msg)"
        }
    }
}
