import CryptoKit
import Foundation

public enum SyncProtocol {
    public static let version = 1
    public static let pairingScheme = "loyaltybase"
    public static let pairingHost = "pair"
    public static let defaultCapabilities = ["cards.read"]
    public static let readWriteCapabilities = ["cards.read", "cards.write"]
}

public func sha256Hex(_ data: Data) -> String {
    let digest = SHA256.hash(data: data)
    var hex = String()
    hex.reserveCapacity(64)
    for byte in digest {
        let hi = byte >> 4
        let lo = byte & 0x0F
        hex.append(hexDigit(hi))
        hex.append(hexDigit(lo))
    }
    return hex
}

public func sha256Hex(_ string: String) -> String {
    sha256Hex(Data(string.utf8))
}

private func hexDigit(_ nibble: UInt8) -> Character {
    let scalar: UInt8 = nibble < 10 ? (48 + nibble) : (87 + nibble)
    return Character(UnicodeScalar(scalar))
}

public struct CardSyncDTO: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var programName: String
    public var memberName: String
    public var cardNumber: String
    public var expiryMonth: Int?
    public var expiryYear: Int?
    public var note: String
    public var template: CardTemplate
    public var imageSha256: String
    public var imageExtension: String
    public var imageByteCount: Int
    public var createdAt: Date
    public var updatedAt: Date
    public var revision: Int64
    public var sortOrder: Int?

    public init(
        id: UUID,
        programName: String,
        memberName: String,
        cardNumber: String,
        expiryMonth: Int?,
        expiryYear: Int?,
        note: String,
        template: CardTemplate = .barcode,
        imageSha256: String,
        imageExtension: String,
        imageByteCount: Int,
        createdAt: Date,
        updatedAt: Date,
        revision: Int64,
        sortOrder: Int? = nil
    ) {
        self.id = id
        self.programName = programName
        self.memberName = memberName
        self.cardNumber = cardNumber
        self.expiryMonth = expiryMonth
        self.expiryYear = expiryYear
        self.note = note
        self.template = template
        self.imageSha256 = imageSha256
        self.imageExtension = imageExtension
        self.imageByteCount = imageByteCount
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.revision = revision
        self.sortOrder = sortOrder
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case programName
        case memberName
        case cardNumber
        case expiryMonth
        case expiryYear
        case note
        case template
        case imageSha256
        case imageExtension
        case imageByteCount
        case createdAt
        case updatedAt
        case revision
        case sortOrder
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        programName = try container.decode(String.self, forKey: .programName)
        memberName = try container.decode(String.self, forKey: .memberName)
        cardNumber = try container.decode(String.self, forKey: .cardNumber)
        expiryMonth = try container.decodeIfPresent(Int.self, forKey: .expiryMonth)
        expiryYear = try container.decodeIfPresent(Int.self, forKey: .expiryYear)
        note = try container.decode(String.self, forKey: .note)
        template = try container.decodeIfPresent(CardTemplate.self, forKey: .template) ?? .barcode
        imageSha256 = try container.decode(String.self, forKey: .imageSha256)
        imageExtension = try container.decode(String.self, forKey: .imageExtension)
        imageByteCount = try container.decode(Int.self, forKey: .imageByteCount)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        revision = try container.decode(Int64.self, forKey: .revision)
        sortOrder = try container.decodeIfPresent(Int.self, forKey: .sortOrder)
    }

    public var displayNumber: String {
        cardNumber.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var payload: String {
        switch template {
        case .barcode:
            return barcodePayload(displayNumber: displayNumber)
        case .qrCode:
            return qrCodePayload(displayNumber: displayNumber)
        }
    }

    public var expiryDisplay: String? {
        guard let expiryMonth, let expiryYear else { return nil }
        return LoyaltyBaseCore.expiryDisplay(month: expiryMonth, year: expiryYear)
    }
}

public struct TombstoneSyncDTO: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var deletedAt: Date
    public var revision: Int64

    public init(id: UUID, deletedAt: Date, revision: Int64) {
        self.id = id
        self.deletedAt = deletedAt
        self.revision = revision
    }
}

public struct ChangesResponseDTO: Codable, Equatable, Sendable {
    public var serverID: UUID
    public var latestRevision: Int64
    public var upserted: [CardSyncDTO]
    public var deleted: [TombstoneSyncDTO]

    public init(
        serverID: UUID,
        latestRevision: Int64,
        upserted: [CardSyncDTO],
        deleted: [TombstoneSyncDTO]
    ) {
        self.serverID = serverID
        self.latestRevision = latestRevision
        self.upserted = upserted
        self.deleted = deleted
    }
}

public struct CardsListResponseDTO: Codable, Equatable, Sendable {
    public var serverID: UUID
    public var latestRevision: Int64
    public var cards: [CardSyncDTO]

    public init(serverID: UUID, latestRevision: Int64, cards: [CardSyncDTO]) {
        self.serverID = serverID
        self.latestRevision = latestRevision
        self.cards = cards
    }
}

public struct ServerInfoDTO: Codable, Equatable, Sendable {
    public var serverID: UUID
    public var serverVersion: String
    public var protocolVersion: Int
    public var latestRevision: Int64
    public var capabilities: [String]

    public init(
        serverID: UUID,
        serverVersion: String,
        protocolVersion: Int = SyncProtocol.version,
        latestRevision: Int64,
        capabilities: [String] = SyncProtocol.defaultCapabilities
    ) {
        self.serverID = serverID
        self.serverVersion = serverVersion
        self.protocolVersion = protocolVersion
        self.latestRevision = latestRevision
        self.capabilities = capabilities
    }
}

public struct PairClaimRequestDTO: Codable, Equatable, Sendable {
    public var code: String
    public var deviceName: String
    public var platform: String

    public init(code: String, deviceName: String, platform: String) {
        self.code = code
        self.deviceName = deviceName
        self.platform = platform
    }
}

public struct PairClaimResponseDTO: Codable, Equatable, Sendable {
    public var deviceID: UUID
    public var deviceToken: String
    public var serverID: UUID
    public var serverVersion: String
    public var protocolVersion: Int
    public var latestRevision: Int64
    public var capabilities: [String]

    public init(
        deviceID: UUID,
        deviceToken: String,
        serverID: UUID,
        serverVersion: String,
        protocolVersion: Int = SyncProtocol.version,
        latestRevision: Int64,
        capabilities: [String] = SyncProtocol.defaultCapabilities
    ) {
        self.deviceID = deviceID
        self.deviceToken = deviceToken
        self.serverID = serverID
        self.serverVersion = serverVersion
        self.protocolVersion = protocolVersion
        self.latestRevision = latestRevision
        self.capabilities = capabilities
    }
}

public struct PairedDeviceSummaryDTO: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var platform: String
    public var tailscaleLogin: String
    public var tailscaleNodeID: String
    public var createdAt: Date
    public var lastSeenAt: Date
    public var revokedAt: Date?

    public init(
        id: UUID,
        name: String,
        platform: String,
        tailscaleLogin: String,
        tailscaleNodeID: String,
        createdAt: Date,
        lastSeenAt: Date,
        revokedAt: Date?
    ) {
        self.id = id
        self.name = name
        self.platform = platform
        self.tailscaleLogin = tailscaleLogin
        self.tailscaleNodeID = tailscaleNodeID
        self.createdAt = createdAt
        self.lastSeenAt = lastSeenAt
        self.revokedAt = revokedAt
    }

    public var isRevoked: Bool {
        revokedAt != nil
    }
}

public struct RevisionEventDTO: Codable, Equatable, Sendable {
    public var revision: Int64

    public init(revision: Int64) {
        self.revision = revision
    }
}

public enum PairingURIError: Error, Equatable, Sendable {
    case invalidURL
    case unsupportedScheme
    case unsupportedHost
    case unsupportedVersion(Int?)
    case invalidServerURL
    case missingCode
    case invalidServerID
    case invalidControlURL
}

public struct PairingURI: Equatable, Sendable {
    public var version: Int
    public var serverURL: URL
    public var code: String
    public var serverID: UUID
    public var controlURL: URL?

    public init(
        serverURL: URL,
        code: String,
        serverID: UUID,
        controlURL: URL? = nil,
        version: Int = SyncProtocol.version
    ) throws {
        guard version == SyncProtocol.version else {
            throw PairingURIError.unsupportedVersion(version)
        }
        guard let normalizedServer = Self.validatedHTTPSURL(serverURL) else {
            throw PairingURIError.invalidServerURL
        }
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCode.isEmpty else {
            throw PairingURIError.missingCode
        }
        let normalizedControl: URL?
        if let controlURL {
            guard let validControl = Self.validatedHTTPSURL(controlURL) else {
                throw PairingURIError.invalidControlURL
            }
            normalizedControl = validControl
        } else {
            normalizedControl = nil
        }

        self.version = version
        self.serverURL = normalizedServer
        self.code = trimmedCode
        self.serverID = serverID
        self.controlURL = normalizedControl
    }

    public init(parsing string: String) throws {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else {
            throw PairingURIError.invalidURL
        }
        try self.init(parsing: url)
    }

    public init(parsing url: URL) throws {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw PairingURIError.invalidURL
        }
        guard components.scheme?.lowercased() == SyncProtocol.pairingScheme else {
            throw PairingURIError.unsupportedScheme
        }
        guard components.host?.lowercased() == SyncProtocol.pairingHost else {
            throw PairingURIError.unsupportedHost
        }

        let queryItems = components.queryItems ?? []
        func value(for name: String) -> String? {
            queryItems.first(where: { $0.name == name })?.value
        }

        let rawVersion = value(for: "v").flatMap(Int.init)
        guard rawVersion == SyncProtocol.version else {
            throw PairingURIError.unsupportedVersion(rawVersion)
        }
        guard let rawServerURL = value(for: "url"),
              let parsedServerURL = URL(string: rawServerURL) else {
            throw PairingURIError.invalidServerURL
        }
        guard let rawCode = value(for: "code") else {
            throw PairingURIError.missingCode
        }
        guard let rawFP = value(for: "fp"),
              let parsedServerID = UUID(uuidString: rawFP) else {
            throw PairingURIError.invalidServerID
        }

        let parsedControlURL: URL?
        if let rawControl = value(for: "control"),
           !rawControl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let control = URL(string: rawControl) else {
                throw PairingURIError.invalidControlURL
            }
            parsedControlURL = control
        } else {
            parsedControlURL = nil
        }

        try self.init(
            serverURL: parsedServerURL,
            code: rawCode,
            serverID: parsedServerID,
            controlURL: parsedControlURL,
            version: SyncProtocol.version
        )
    }

    public var url: URL {
        var components = URLComponents()
        components.scheme = SyncProtocol.pairingScheme
        components.host = SyncProtocol.pairingHost
        var items = [
            URLQueryItem(name: "v", value: String(version)),
            URLQueryItem(name: "url", value: serverURL.absoluteString),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "fp", value: serverID.uuidString),
        ]
        if let controlURL {
            items.append(URLQueryItem(name: "control", value: controlURL.absoluteString))
        }
        components.queryItems = items
        return components.url!
    }

    public var rawString: String {
        url.absoluteString
    }

    private static func validatedHTTPSURL(_ url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              let host = components.host,
              !host.isEmpty else {
            return nil
        }
        components.scheme = "https"
        if components.path == "/" {
            components.path = ""
        }
        components.fragment = nil
        return components.url
    }
}

public enum SyncJSONCoding {
    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            var container = encoder.singleValueContainer()
            try container.encode(formatter.string(from: date))
        }
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractional.date(from: string) {
                return date
            }
            let whole = ISO8601DateFormatter()
            whole.formatOptions = [.withInternetDateTime]
            if let date = whole.date(from: string) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO-8601 date: \(string)"
            )
        }
        return decoder
    }
}
