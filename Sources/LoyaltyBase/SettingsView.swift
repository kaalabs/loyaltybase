import LoyaltyBaseCore
import SwiftUI

enum BraveTokenKeychain {
    static let service = "app.loyaltybase.LoyaltyBase"
    static let account = "brave-search-token"
}

struct SettingsView: View {
    @State private var editor = SettingsEditor(token: "", message: nil)

    var body: some View {
        Form {
            TextField("Brave Search API token", text: $editor.token)
                .textContentType(.password)
                .autocorrectionDisabled()
            if let message = editor.message {
                Text(message)
            }
            Button("Save") {
                var copy = editor
                copy.save(to: tokenStore)
                editor = copy
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            var copy = editor
            copy.load(from: tokenStore)
            editor = copy
        }
    }

    private var tokenStore: KeychainTokenStore {
        KeychainTokenStore(service: BraveTokenKeychain.service, account: BraveTokenKeychain.account)
    }
}
