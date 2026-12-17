#if RemoteAccess
import AppKit
import LoyaltyBaseServer
#endif
import SwiftUI

#if RemoteAccess
final class LoyaltyBaseAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
#endif

@main
struct LoyaltyBaseApp: App {
    #if RemoteAccess
    @NSApplicationDelegateAdaptor(LoyaltyBaseAppDelegate.self) private var appDelegate
    #endif
    @StateObject private var session: LibrarySession
    #if RemoteAccess
    @StateObject private var serverController: ServerController
    #endif

    init() {
        let librarySession = LibrarySession()
        _session = StateObject(wrappedValue: librarySession)
        #if RemoteAccess
        _serverController = StateObject(wrappedValue: ServerController(store: librarySession.store))
        #endif
    }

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

        #if RemoteAccess
        Window("Pair iOS Device", id: "pair-device") {
            PairDeviceWindowContent(serverController: serverController)
        }
        .windowResizability(.contentSize)

        Settings {
            SettingsView(serverController: serverController)
        }

        MenuBarExtra(
            isInserted: Binding(
                get: { serverController.showMenuBarExtra },
                set: { newValue in
                    guard serverController.showMenuBarExtra != newValue else { return }
                    serverController.showMenuBarExtra = newValue
                }
            )
        ) {
            ServerMenuBarContent(serverController: serverController)
        } label: {
            Label("LoyaltyBase", systemImage: menuBarSymbolName)
        }
        #else
        Settings {
            SettingsView()
        }
        #endif
    }

    #if RemoteAccess
    private var menuBarSymbolName: String {
        switch serverController.status {
        case .running:
            return "creditcard.fill"
        case .needsLogin, .httpsDisabled, .failed, .helperMissing:
            return "exclamationmark.triangle.fill"
        case .starting:
            return "dot.radiowaves.left.and.right"
        case .stopped:
            return "creditcard"
        }
    }
    #endif
}

#if RemoteAccess
private struct PairDeviceWindowContent: View {
    @ObservedObject var serverController: ServerController
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        QRPairingView(serverController: serverController) {
            dismissWindow(id: "pair-device")
        }
    }
}

private struct ServerMenuBarContent: View {
    @ObservedObject var serverController: ServerController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(statusSummary)
            .font(.headline)

        if case let .running(endpoint) = serverController.status {
            if let urlString = endpoint.baseURL?.absoluteString {
                Text(urlString)
                    .font(.caption.monospaced())
            }
            Button("Pair iOS Device…") {
                serverController.beginPairing()
                openWindow(id: "pair-device")
                NSApp.activate(ignoringOtherApps: true)
            }
        } else if case let .needsLogin(url) = serverController.status {
            Button("Open Tailscale Sign-In…") {
                NSWorkspace.shared.open(url)
            }
        } else if case .httpsDisabled = serverController.status {
            Button("Open Tailscale DNS Settings…") {
                if let url = URL(string: "https://login.tailscale.com/admin/dns") {
                    NSWorkspace.shared.open(url)
                }
            }
        }

        Toggle("Serve over Tailscale", isOn: $serverController.isEnabled)
            .disabled(!serverController.canServe)

        Divider()

        Button("Open LoyaltyBase") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }

        SettingsLink {
            Text("Settings…")
        }

        Divider()

        Button("Quit LoyaltyBase") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    private var statusSummary: String {
        switch serverController.status {
        case .stopped:
            return "LoyaltyBase Server: Stopped"
        case .starting:
            return "LoyaltyBase Server: Starting…"
        case .needsLogin:
            return "Tailscale Sign-In Required"
        case .httpsDisabled:
            return "Enable Tailscale HTTPS"
        case .running:
            return "LoyaltyBase Server: Online"
        case .helperMissing:
            return "Tailscale Helper Missing"
        case .failed:
            return "LoyaltyBase Server: Error"
        }
    }
}
#endif
