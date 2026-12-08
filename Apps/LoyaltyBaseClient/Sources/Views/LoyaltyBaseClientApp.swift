import LoyaltyBaseCore
import SwiftUI

@main
struct LoyaltyBaseClientApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var syncEngine = SyncEngine()

    var body: some Scene {
        WindowGroup {
            WalletListView(syncEngine: syncEngine)
                .onOpenURL { url in
                    if let uri = try? PairingURI(parsing: url) {
                        syncEngine.beginPairing(with: uri)
                    }
                }
        }
        .onChange(of: scenePhase, initial: true) { _, newPhase in
            switch newPhase {
            case .active:
                syncEngine.handleScenePhaseActive()
            case .background:
                syncEngine.handleScenePhaseBackground()
            default:
                break
            }
        }
    }
}
