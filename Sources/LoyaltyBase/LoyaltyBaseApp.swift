import SwiftUI

@main
struct LoyaltyBaseApp: App {
    @StateObject private var session = LibrarySession()

    var body: some Scene {
        WindowGroup {
            LibraryView(session: session)
        }
        Settings {
            SettingsView()
        }
    }
}
