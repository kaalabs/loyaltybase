import LoyaltyBaseCore
import SafariServices
import SwiftUI

struct WalletListView: View {
    @ObservedObject var syncEngine: SyncEngine

    @State private var searchText = ""
    @State private var showScanner = false
    @State private var showSettings = false
    @State private var activeLoginURL: IdentifiableURL?
    @State private var navigationPath = NavigationPath()

    private var filteredCards: [CardSyncDTO] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return syncEngine.cards }
        return syncEngine.cards.filter { card in
            card.programName.localizedCaseInsensitiveContains(query)
                || card.memberName.localizedCaseInsensitiveContains(query)
                || card.displayNumber.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            Group {
                if syncEngine.status == .deviceRevoked && syncEngine.cards.isEmpty {
                    revokedEmptyState
                } else if syncEngine.cards.isEmpty && syncEngine.connectionStore.profile == nil {
                    unpairedEmptyState
                } else if syncEngine.cards.isEmpty {
                    ContentUnavailableView {
                        Label("No Cards Synced Yet", systemImage: "creditcard")
                    } description: {
                        Text(statusBannerText)
                    } actions: {
                        Button("Sync Now") {
                            Task { await syncEngine.syncNow() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    List {
                        Section {
                            ForEach(filteredCards) { card in
                                NavigationLink(value: card.id) {
                                    cardRow(card)
                                }
                            }
                        } header: {
                            statusHeader
                        }
                    }
                    .listStyle(.insetGrouped)
                    .refreshable {
                        await syncEngine.syncNow()
                    }
                    .searchable(text: $searchText, prompt: "Search cards")
                }
            }
            .navigationDestination(for: UUID.self) { cardID in
                if let card = syncEngine.cards.first(where: { $0.id == cardID }) {
                    CardDetailView(card: card, imageData: syncEngine.imageData(for: card))
                } else {
                    ContentUnavailableView("Card Unavailable", systemImage: "creditcard")
                }
            }
            .navigationTitle("LoyaltyBase")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Connection Settings")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showScanner = true
                    } label: {
                        Image(systemName: "qrcode.viewfinder")
                    }
                    .accessibilityLabel("Pair with Mac")
                }
            }
            .sheet(isPresented: $showScanner) {
                QRScannerSheet { uri in
                    showScanner = false
                    syncEngine.beginPairing(with: uri)
                }
            }
            .sheet(isPresented: $showSettings) {
                ConnectionSettingsView(syncEngine: syncEngine) {
                    showSettings = false
                    showScanner = true
                }
            }
            .sheet(item: $activeLoginURL) { item in
                SafariAuthSheet(url: item.url)
                    .ignoresSafeArea()
            }
            .alert(
                "Pairing Error",
                isPresented: Binding(
                    get: { syncEngine.pairingErrorMessage != nil },
                    set: { if !$0 { syncEngine.pairingErrorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {
                    syncEngine.pairingErrorMessage = nil
                }
            } message: {
                Text(syncEngine.pairingErrorMessage ?? "")
            }
            .onChange(of: syncEngine.status) { _, newStatus in
                if case let .tailscaleLoginRequired(url) = newStatus, let url {
                    if activeLoginURL?.url != url {
                        activeLoginURL = IdentifiableURL(url: url)
                    }
                } else if activeLoginURL != nil {
                    activeLoginURL = nil
                }
                if newStatus == .deviceRevoked {
                    navigationPath = NavigationPath()
                    searchText = ""
                }
            }
        }
    }

    private var revokedEmptyState: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.slash")
                .font(.system(size: 56))
                .foregroundStyle(.orange)
            Text("Device Access Revoked")
                .font(.title2.weight(.semibold))
            Text("This device was revoked on your Mac. Local cards and pairing credentials have been cleared for privacy.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)

            Button {
                showScanner = true
            } label: {
                Label("Scan Pairing QR Code", systemImage: "qrcode.viewfinder")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding()
    }

    private var unpairedEmptyState: some View {
        VStack(spacing: 18) {
            Image(systemName: "creditcard.and.123")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
            Text("Pair with Your Mac")
                .font(.title2.weight(.semibold))
            Text("Open LoyaltyBase on your Mac, enable Remote Access over Tailscale in Settings, and scan the pairing QR code.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)

            if case let .tailscaleLoginRequired(url) = syncEngine.status, let url {
                Button("Sign in to Tailscale…") {
                    activeLoginURL = IdentifiableURL(url: url)
                }
                .buttonStyle(.borderedProminent)
            } else if syncEngine.pendingPairingURI != nil {
                VStack(spacing: 12) {
                    ProgressView("Connecting over Tailscale…")
                    Button("Cancel") {
                        syncEngine.cancelPendingPairing()
                    }
                    .buttonStyle(.bordered)
                }
            } else {
                Button {
                    showScanner = true
                } label: {
                    Label("Scan Pairing QR Code", systemImage: "qrcode.viewfinder")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
        .padding()
    }

    @ViewBuilder
    private var statusHeader: some View {
        HStack(spacing: 6) {
            statusIndicatorDot
            Text(statusBannerText)
                .textCase(nil)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            if case let .tailscaleLoginRequired(url) = syncEngine.status, let url {
                Button("Sign In") {
                    activeLoginURL = IdentifiableURL(url: url)
                }
                .font(.caption.weight(.semibold))
                .textCase(nil)
            }
        }
    }

    @ViewBuilder
    private var statusIndicatorDot: some View {
        switch syncEngine.status {
        case .online:
            Circle().fill(.green).frame(width: 8, height: 8)
        case .syncing, .connectingTailscale:
            ProgressView().controlSize(.mini)
        case .tailscaleLoginRequired, .deviceRevoked, .serverMismatch:
            Circle().fill(.orange).frame(width: 8, height: 8)
        case .offline, .unpaired:
            Circle().fill(.secondary.opacity(0.5)).frame(width: 8, height: 8)
        }
    }

    private var statusBannerText: String {
        switch syncEngine.status {
        case .unpaired:
            return "Not paired"
        case .connectingTailscale:
            return "Connecting to Tailscale…"
        case .tailscaleLoginRequired:
            return "Tailscale sign-in required"
        case .syncing:
            return "Syncing with Mac…"
        case let .online(lastSynced):
            if let lastSynced {
                return "Online · Synced \(lastSynced.formatted(.relative(presentation: .named)))"
            }
            return "Online"
        case let .offline(lastSynced, reason):
            if let lastSynced {
                return "Offline · Last synced \(lastSynced.formatted(.relative(presentation: .named)))"
            }
            if let reason, !reason.isEmpty {
                return "Offline · \(reason)"
            }
            return "Offline"
        case .deviceRevoked:
            return "Device access revoked on Mac — pair again in Settings"
        case .serverMismatch:
            return "Server library changed — re-pair in Settings"
        }
    }

    private func cardRow(_ card: CardSyncDTO) -> some View {
        HStack(spacing: 12) {
            CardArtworkThumbnail(imageData: syncEngine.imageData(for: card), width: 72)
            VStack(alignment: .leading, spacing: 3) {
                Text(card.programName)
                    .font(.headline)
                    .lineLimit(1)
                Text(card.memberName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
}

struct CardArtworkThumbnail: View {
    let imageData: Data?
    let width: CGFloat

    var body: some View {
        let height = width * printCardHeightMillimetres / printCardWidthMillimetres
        Group {
            if let imageData, let cgImage = decodeImage(imageData) {
                Image(uiImage: UIImage(cgImage: cgImage))
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Color.secondary.opacity(0.18)
                    Image(systemName: "creditcard")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

struct IdentifiableURL: Identifiable, Equatable {
    let id = UUID()
    let url: URL
}

struct SafariAuthSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}
