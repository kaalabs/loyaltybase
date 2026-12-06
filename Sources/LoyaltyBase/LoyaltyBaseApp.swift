import SwiftUI

@main
struct LoyaltyBaseApp: App {
    @StateObject private var session = LibrarySession()

    var body: some Scene {
        Window("LoyaltyBase", id: "main") {
            LibraryView(session: session)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Card") {
                    session.triggerNewCard()
                }
                .keyboardShortcut("n")
                .disabled(session.storeFailed)
            }
            CommandGroup(replacing: .printItem) {
                Button("Print…") {
                    session.triggerPrint()
                }
                .keyboardShortcut("p")
                .disabled(!session.canPrint)
            }
        }
        Settings {
            SettingsView()
        }
    }
}
