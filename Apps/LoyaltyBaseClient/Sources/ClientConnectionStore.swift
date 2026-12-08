import Foundation
import LoyaltyBaseCore

enum ClientKeychain {
    static let service = "app.loyaltybase.LoyaltyBaseClient"
    static let deviceTokenAccount = "paired-device-token"
    static let tailscaleAuthKeyAccount = "tailscale-auth-key"

    static var deviceTokenStore: KeychainTokenStore {
        KeychainTokenStore(service: service, account: deviceTokenAccount)
    }

    static var tailscaleAuthKeyStore: KeychainTokenStore {
        KeychainTokenStore(service: service, account: tailscaleAuthKeyAccount)
    }
}

struct PairedServerProfile: Codable, Equatable, Sendable {
    var serverURL: URL
    var serverID: UUID
    var deviceID: UUID
    var controlURL: URL?
}

@MainActor
final class ClientConnectionStore: ObservableObject {
    private static let profileKey = "loyaltybase.client.pairedServerProfile"
    private static let useSystemVPNKey = "loyaltybase.client.useSystemTailscaleVPN"
    private static let customControlURLKey = "loyaltybase.client.customControlURL"

    @Published var profile: PairedServerProfile? {
        didSet {
            if let profile, let data = try? JSONEncoder().encode(profile) {
                UserDefaults.standard.set(data, forKey: Self.profileKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.profileKey)
            }
        }
    }

    @Published var useSystemTailscaleVPN: Bool {
        didSet {
            UserDefaults.standard.set(useSystemTailscaleVPN, forKey: Self.useSystemVPNKey)
        }
    }

    @Published var customControlURL: String {
        didSet {
            UserDefaults.standard.set(customControlURL.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.customControlURLKey)
        }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.profileKey),
           let decoded = try? JSONDecoder().decode(PairedServerProfile.self, from: data) {
            self.profile = decoded
        } else {
            self.profile = nil
        }
        self.useSystemTailscaleVPN = UserDefaults.standard.bool(forKey: Self.useSystemVPNKey)
        self.customControlURL = UserDefaults.standard.string(forKey: Self.customControlURLKey) ?? ""
    }

    var effectiveControlURL: String? {
        let manual = customControlURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !manual.isEmpty {
            return manual
        }
        return profile?.controlURL?.absoluteString
    }

    func readDeviceToken() -> String? {
        guard let token = try? ClientKeychain.deviceTokenStore.readToken(),
              !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return token
    }

    func saveDeviceToken(_ token: String) throws {
        try ClientKeychain.deviceTokenStore.writeToken(token)
    }

    func clearPairing() {
        profile = nil
        try? ClientKeychain.deviceTokenStore.deleteToken()
    }
}
