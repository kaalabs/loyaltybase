#if RemoteAccess
import AppKit
import LoyaltyBaseCore
import LoyaltyBaseServer
import SwiftUI

struct RemoteAccessSettingsView: View {
    @ObservedObject var serverController: ServerController
    @Environment(\.openWindow) private var openWindow

    @State private var hostnameDraft = ""
    @State private var controlURLDraft = ""
    @State private var authKeyEditor = SettingsEditor(token: "", message: nil)
    @State private var revealAuthKey = false
    @State private var authKeyStatus: String?
    @State private var showAdvanced = false
    @State private var confirmSignOut = false
    @State private var pendingRevokeDevice: PairedDeviceSummaryDTO?
    @State private var copiedEndpoint = false

    var body: some View {
        Form {
            Section("Tailscale Server") {
                Toggle("Serve cards over Tailscale", isOn: $serverController.isEnabled)
                    .disabled(!serverController.canServe)

                Text("Runs a private built-in Tailscale node inside LoyaltyBase. Keeps serving whenever LoyaltyBase is open, even if you close the main window.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                statusView

                Toggle("Show server status in menu bar", isOn: $serverController.showMenuBarExtra)

                HStack {
                    TextField("Tailnet hostname", text: $hostnameDraft)
                        .autocorrectionDisabled()
                        .onSubmit(applyConnectionSettings)
                    Button("Apply", action: applyConnectionSettings)
                        .disabled(!hasPendingConnectionChanges)
                }
            }

            Section("Paired iOS Devices") {
                if serverController.pairedDevices.isEmpty {
                    Text("No iOS devices paired yet. Enable Tailscale serving and click Pair iOS Device to scan a QR code.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(serverController.pairedDevices) { device in
                        deviceRow(device)
                    }
                }
            }

            Section {
                DisclosureGroup("Advanced (Headscale & Auth Key)", isExpanded: $showAdvanced) {
                    VStack(alignment: .leading, spacing: 10) {
                        TextField("Custom Control URL (optional, e.g. https://headscale.example.com)", text: $controlURLDraft)
                            .autocorrectionDisabled()
                            .onSubmit(applyConnectionSettings)

                        HStack {
                            if revealAuthKey {
                                TextField("Tailscale Auth Key (optional)", text: $authKeyEditor.token)
                                    .autocorrectionDisabled()
                                    .onSubmit(saveAuthKey)
                            } else {
                                SecureField("Tailscale Auth Key (optional)", text: $authKeyEditor.token)
                                    .textContentType(.password)
                                    .onSubmit(saveAuthKey)
                            }
                            Button {
                                revealAuthKey.toggle()
                            } label: {
                                Image(systemName: revealAuthKey ? "eye.slash" : "eye")
                            }
                            .buttonStyle(.borderless)
                            .help(revealAuthKey ? "Hide auth key" : "Show auth key")
                            Button("Save Key", action: saveAuthKey)
                        }

                        if let msg = authKeyEditor.message {
                            Text(msg)
                                .font(.caption)
                                .foregroundStyle(.red)
                        } else if let authKeyStatus {
                            Text(authKeyStatus)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        HStack {
                            Button("Apply & Restart Server", action: applyConnectionSettings)
                                .disabled(!serverController.isEnabled && !hasPendingConnectionChanges)
                            Spacer()
                            Button("Sign Out of Tailscale…", role: .destructive) {
                                confirmSignOut = true
                            }
                            .disabled(serverController.ownerTailscaleLogin == nil && !serverController.status.isRunning)
                        }
                        .padding(.top, 4)
                    }
                    .padding(.top, 6)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            hostnameDraft = serverController.hostname
            controlURLDraft = serverController.controlURL
            var copy = authKeyEditor
            copy.load(from: TailscaleKeychain.store)
            authKeyEditor = copy
            authKeyStatus = nil
            serverController.refreshPairedDevices()
        }
        .confirmationDialog(
            "Sign out LoyaltyBase from Tailscale?",
            isPresented: $confirmSignOut,
            titleVisibility: .visible
        ) {
            Button("Sign Out", role: .destructive) {
                Task { await serverController.signOutTailscale() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This disconnects the built-in LoyaltyBase Tailscale node and clears the locked owner login.")
        }
        .confirmationDialog(
            pendingRevokeDevice.map { "Revoke access for \($0.name)?" } ?? "Revoke device?",
            isPresented: Binding(
                get: { pendingRevokeDevice != nil },
                set: { if !$0 { pendingRevokeDevice = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Revoke", role: .destructive) {
                if let device = pendingRevokeDevice {
                    serverController.revokeDevice(id: device.id)
                }
                pendingRevokeDevice = nil
            }
            Button("Cancel", role: .cancel) {
                pendingRevokeDevice = nil
            }
        } message: {
            Text("The device will immediately lose access to sync updates. Cached cards already on the device remain until cleared.")
        }
    }

    @ViewBuilder
    private var statusView: some View {
        switch serverController.status {
        case .stopped:
            Label("Stopped", systemImage: "circle.fill")
                .foregroundStyle(.secondary)

        case .starting:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Starting built-in Tailscale node…")
                    .foregroundStyle(.secondary)
            }

        case let .needsLogin(url):
            VStack(alignment: .leading, spacing: 8) {
                Label("Tailscale sign-in required", systemImage: "person.badge.key.fill")
                    .foregroundStyle(.orange)
                    .font(.callout.weight(.medium))
                HStack {
                    Button("Open Tailscale Sign-In…") {
                        NSWorkspace.shared.open(url)
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Copy Sign-In Link") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url.absoluteString, forType: .string)
                    }
                }
            }

        case let .httpsDisabled(message, _, _):
            VStack(alignment: .leading, spacing: 8) {
                Label("HTTPS Certificates Required", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout.weight(.medium))
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Open Tailscale DNS Settings…") {
                        if let url = URL(string: "https://login.tailscale.com/admin/dns") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    Button("Retry") {
                        serverController.restartServer()
                    }
                }
            }

        case let .running(endpoint):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Online", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.callout.weight(.semibold))
                    Spacer()
                    Button("Pair iOS Device…") {
                        serverController.beginPairing()
                        openWindow(id: "pair-device")
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    .buttonStyle(.borderedProminent)
                }
                if let urlString = endpoint.baseURL?.absoluteString {
                    HStack(spacing: 6) {
                        Text(urlString)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                        Button(copiedEndpoint ? "Copied" : "Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(urlString, forType: .string)
                            copiedEndpoint = true
                        }
                        .controlSize(.small)
                    }
                }
                if !endpoint.ownerLogin.isEmpty {
                    Text("Owner account: \(endpoint.ownerLogin)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

        case let .helperMissing(message):
            VStack(alignment: .leading, spacing: 6) {
                Label("Tailscale edge helper unavailable", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        case let .failed(message):
            VStack(alignment: .leading, spacing: 8) {
                Label("Server Error", systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Retry") {
                    serverController.restartServer()
                }
            }
        }
    }

    private func deviceRow(_ device: PairedDeviceSummaryDTO) -> some View {
        HStack {
            Image(systemName: device.platform.lowercased().contains("ipad") ? "ipad" : "iphone")
                .foregroundStyle(device.isRevoked ? .secondary : .primary)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(device.isRevoked ? .secondary : .primary)
                HStack(spacing: 6) {
                    Text(device.tailscaleLogin)
                    Text("·")
                    Text("Last seen \(device.lastSeenAt.formatted(.relative(presentation: .named)))")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if device.isRevoked {
                Text("Revoked")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.12))
                    .clipShape(Capsule())
            } else {
                Button("Revoke", role: .destructive) {
                    pendingRevokeDevice = device
                }
                .controlSize(.small)
            }
        }
    }

    private var hasPendingConnectionChanges: Bool {
        let trimmedHost = hostnameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedHost = trimmedHost.isEmpty ? "loyaltybase" : trimmedHost
        let trimmedControl = controlURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalizedHost != serverController.hostname || trimmedControl != serverController.controlURL
    }

    private func applyConnectionSettings() {
        let trimmedHost = hostnameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        serverController.hostname = trimmedHost.isEmpty ? "loyaltybase" : trimmedHost
        hostnameDraft = serverController.hostname
        serverController.controlURL = controlURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        controlURLDraft = serverController.controlURL
        copiedEndpoint = false
        if serverController.isEnabled {
            serverController.restartServer()
        }
    }

    private func saveAuthKey() {
        var copy = authKeyEditor
        copy.save(to: TailscaleKeychain.store)
        authKeyEditor = copy
        if copy.message == nil {
            authKeyStatus = copy.token.isEmpty ? "Auth key removed." : "Auth key saved to Keychain."
        } else {
            authKeyStatus = nil
        }
    }
}
#endif
