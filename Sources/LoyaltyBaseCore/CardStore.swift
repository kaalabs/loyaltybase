import Foundation
import ImageIO
import SQLite3
import SwiftData

public struct StoredCard: Codable, Equatable, Sendable {
    public var id: UUID
    public var programName: String
    public var memberName: String
    public var cardNumber: String
    public var expiryMonth: Int?
    public var expiryYear: Int?
    public var note: String
    public var template: CardTemplate
    public var imageFilename: String
    public var createdAt: Date
    public var updatedAt: Date
    public var revision: Int64
    public var imageSha256: String
    public var imageByteCount: Int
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
        imageFilename: String,
        createdAt: Date,
        updatedAt: Date,
        revision: Int64 = 0,
        imageSha256: String = "",
        imageByteCount: Int = 0,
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
        self.imageFilename = imageFilename
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.revision = revision
        self.imageSha256 = imageSha256
        self.imageByteCount = imageByteCount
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
        case imageFilename
        case createdAt
        case updatedAt
        case revision
        case imageSha256
        case imageByteCount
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
        imageFilename = try container.decode(String.self, forKey: .imageFilename)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        revision = try container.decodeIfPresent(Int64.self, forKey: .revision) ?? 0
        imageSha256 = try container.decodeIfPresent(String.self, forKey: .imageSha256) ?? ""
        imageByteCount = try container.decodeIfPresent(Int.self, forKey: .imageByteCount) ?? 0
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

    public var imageExtension: String {
        fileExtension(forImageFilename: imageFilename)
    }

    public func syncDTO() -> CardSyncDTO {
        CardSyncDTO(
            id: id,
            programName: programName,
            memberName: memberName,
            cardNumber: cardNumber,
            expiryMonth: expiryMonth,
            expiryYear: expiryYear,
            note: note,
            template: template,
            imageSha256: imageSha256,
            imageExtension: imageExtension,
            imageByteCount: imageByteCount,
            createdAt: createdAt,
            updatedAt: updatedAt,
            revision: revision,
            sortOrder: sortOrder
        )
    }
}

public enum CardStoreError: Error, Equatable, Sendable {
    case invalidDraft(String)
    case missingCard
    case missingDevice
    case invalidPairingData(String)
    case newerDatabaseSchema(found: Int32, supported: Int32)
}

@Model
final class CardEntity {
    var id: UUID
    var programName: String
    var memberName: String
    var cardNumber: String
    var expiryMonth: Int?
    var expiryYear: Int?
    var note: String
    var templateRawValue: String = CardTemplate.barcode.rawValue
    var imageFilename: String
    var createdAt: Date
    var updatedAt: Date
    var revision: Int64 = 0
    var imageSha256: String = ""
    var imageByteCount: Int = 0
    var sortOrder: Int?

    init(
        id: UUID,
        programName: String,
        memberName: String,
        cardNumber: String,
        expiryMonth: Int?,
        expiryYear: Int?,
        note: String,
        templateRawValue: String = CardTemplate.barcode.rawValue,
        imageFilename: String,
        createdAt: Date,
        updatedAt: Date,
        revision: Int64 = 0,
        imageSha256: String = "",
        imageByteCount: Int = 0,
        sortOrder: Int? = nil
    ) {
        self.id = id
        self.programName = programName
        self.memberName = memberName
        self.cardNumber = cardNumber
        self.expiryMonth = expiryMonth
        self.expiryYear = expiryYear
        self.note = note
        self.templateRawValue = templateRawValue
        self.imageFilename = imageFilename
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.revision = revision
        self.imageSha256 = imageSha256
        self.imageByteCount = imageByteCount
        self.sortOrder = sortOrder
    }
}

@Model
final class DeletedCardEntity {
    var id: UUID
    var deletedAt: Date
    var revision: Int64

    init(id: UUID, deletedAt: Date, revision: Int64) {
        self.id = id
        self.deletedAt = deletedAt
        self.revision = revision
    }
}

@Model
final class PairedDeviceEntity {
    var id: UUID
    var name: String
    var platform: String
    var tailscaleLogin: String
    var tailscaleNodeID: String
    var tokenHash: String
    var createdAt: Date
    var lastSeenAt: Date
    var revokedAt: Date?

    init(
        id: UUID,
        name: String,
        platform: String,
        tailscaleLogin: String,
        tailscaleNodeID: String,
        tokenHash: String,
        createdAt: Date,
        lastSeenAt: Date,
        revokedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.platform = platform
        self.tailscaleLogin = tailscaleLogin
        self.tailscaleNodeID = tailscaleNodeID
        self.tokenHash = tokenHash
        self.createdAt = createdAt
        self.lastSeenAt = lastSeenAt
        self.revokedAt = revokedAt
    }
}

@Model
final class ServerStateEntity {
    var key: String
    var serverID: UUID
    var latestRevision: Int64
    var ownerTailscaleLogin: String?

    init(
        key: String = "primary",
        serverID: UUID = UUID(),
        latestRevision: Int64 = 0,
        ownerTailscaleLogin: String? = nil
    ) {
        self.key = key
        self.serverID = serverID
        self.latestRevision = latestRevision
        self.ownerTailscaleLogin = ownerTailscaleLogin
    }
}

@MainActor
public final class CardStore {
    /// Monotonic SQLite `PRAGMA user_version` stamped on `store.sqlite`.
    /// Increment this whenever `@Model` entities add/change stored properties or tables so
    /// older builds refuse destructive downgrade migrations and newer builds take a pre-migration backup.
    public static let currentSchemaVersion: Int32 = 3
    public static let maxRetainedBackups = 5

    private let directory: URL
    private let container: ModelContainer

    public var onRevisionChange: ((Int64) -> Void)?

    public convenience init(directory: URL) throws {
        try self.init(directory: directory, schemaVersion: Self.currentSchemaVersion)
    }

    init(directory: URL, schemaVersion: Int32) throws {
        self.directory = directory
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try fileManager.createDirectory(
            at: directory.appending(path: "images", directoryHint: .isDirectory),
            withIntermediateDirectories: true
        )
        try fileManager.createDirectory(
            at: directory.appending(path: "tmp", directoryHint: .isDirectory),
            withIntermediateDirectories: true
        )
        let tmpDir = directory.appending(path: "tmp", directoryHint: .isDirectory)
        if let stale = try? fileManager.contentsOfDirectory(at: tmpDir, includingPropertiesForKeys: nil) {
            for item in stale {
                try? fileManager.removeItem(at: item)
            }
        }

        let storeURL = directory.appending(path: "store.sqlite")
        let preOpenState = try inspectAndGuardStoreSchema(
            storeURL: storeURL,
            backupsDirectory: directory.appending(path: "backups", directoryHint: .isDirectory),
            supportedVersion: schemaVersion,
            maxBackups: Self.maxRetainedBackups
        )

        let container = try ModelContainer(
            for: CardEntity.self, DeletedCardEntity.self, PairedDeviceEntity.self, ServerStateEntity.self,
            configurations: ModelConfiguration(
                url: storeURL,
                cloudKitDatabase: .none
            )
        )
        // Autosave could persist a new filename before save() returns.
        container.mainContext.autosaveEnabled = false
        self.container = container
        try ensureSyncStateAndBackfill()

        if preOpenState.needsVersionStamp {
            try writeSQLiteUserVersion(schemaVersion, at: storeURL)
        }
    }

    public var backupsDirectory: URL {
        directory.appending(path: "backups", directoryHint: .isDirectory)
    }

    public func allCards() throws -> [StoredCard] {
        try context.fetch(FetchDescriptor<CardEntity>()).map(storedCard).sorted(by: sortBefore)
    }

    public func serverID() throws -> UUID {
        try serverState().serverID
    }

    public func latestRevision() throws -> Int64 {
        try serverState().latestRevision
    }

    public func ownerTailscaleLogin() throws -> String? {
        try serverState().ownerTailscaleLogin
    }

    public func setOwnerTailscaleLogin(_ login: String?) throws {
        let state = try serverState()
        let normalized = login?.trimmingCharacters(in: .whitespacesAndNewlines)
        state.ownerTailscaleLogin = (normalized?.isEmpty == false) ? normalized : nil
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    public func serverInfo(
        serverVersion: String,
        capabilities: [String] = SyncProtocol.defaultCapabilities
    ) throws -> ServerInfoDTO {
        let state = try serverState()
        return ServerInfoDTO(
            serverID: state.serverID,
            serverVersion: serverVersion,
            protocolVersion: SyncProtocol.version,
            latestRevision: state.latestRevision,
            capabilities: capabilities
        )
    }

    public func cardsForSync() throws -> CardsListResponseDTO {
        let state = try serverState()
        let cards = try allCards().map { $0.syncDTO() }
        return CardsListResponseDTO(
            serverID: state.serverID,
            latestRevision: state.latestRevision,
            cards: cards
        )
    }

    public func changes(since revision: Int64) throws -> ChangesResponseDTO {
        let state = try serverState()
        let upserted = try context.fetch(FetchDescriptor<CardEntity>())
            .filter { $0.revision > revision }
            .map { storedCard($0).syncDTO() }
            .sorted { lhs, rhs in
                if lhs.revision != rhs.revision {
                    return lhs.revision < rhs.revision
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        let deleted = try context.fetch(FetchDescriptor<DeletedCardEntity>())
            .filter { $0.revision > revision }
            .map { TombstoneSyncDTO(id: $0.id, deletedAt: $0.deletedAt, revision: $0.revision) }
            .sorted { lhs, rhs in
                if lhs.revision != rhs.revision {
                    return lhs.revision < rhs.revision
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        return ChangesResponseDTO(
            serverID: state.serverID,
            latestRevision: state.latestRevision,
            upserted: upserted,
            deleted: deleted
        )
    }

    public func imageData(forSha256 hash: String) throws -> (data: Data, fileExtension: String)? {
        let normalized = hash.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalized.count == 64,
              normalized.unicodeScalars.allSatisfy({
                  ($0.value >= 48 && $0.value <= 57) || ($0.value >= 97 && $0.value <= 102)
              }) else {
            return nil
        }
        guard let entity = try context.fetch(FetchDescriptor<CardEntity>()).first(where: { $0.imageSha256 == normalized }) else {
            return nil
        }
        let url = imageURL(filename: entity.imageFilename)
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              sha256Hex(data) == normalized else {
            return nil
        }
        return (data: data, fileExtension: fileExtension(forImageFilename: entity.imageFilename))
    }

    public func registerPairedDevice(
        name: String,
        platform: String,
        tailscaleLogin: String,
        tailscaleNodeID: String,
        rawBearerToken: String
    ) throws -> PairedDeviceSummaryDTO {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPlatform = platform.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLogin = tailscaleLogin.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNodeID = tailscaleNodeID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedToken = rawBearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw CardStoreError.invalidPairingData("Device name must not be empty.")
        }
        guard !trimmedPlatform.isEmpty else {
            throw CardStoreError.invalidPairingData("Device platform must not be empty.")
        }
        guard !trimmedLogin.isEmpty else {
            throw CardStoreError.invalidPairingData("Tailscale login must not be empty.")
        }
        guard !trimmedToken.isEmpty else {
            throw CardStoreError.invalidPairingData("Bearer token must not be empty.")
        }
        let now = Date()
        let entity = PairedDeviceEntity(
            id: UUID(),
            name: trimmedName,
            platform: trimmedPlatform,
            tailscaleLogin: trimmedLogin,
            tailscaleNodeID: trimmedNodeID,
            tokenHash: sha256Hex(trimmedToken),
            createdAt: now,
            lastSeenAt: now,
            revokedAt: nil
        )
        context.insert(entity)
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        return pairedDeviceSummary(entity)
    }

    public func authenticateDevice(
        rawBearerToken: String,
        tailscaleLogin: String,
        tailscaleNodeID: String? = nil
    ) throws -> PairedDeviceSummaryDTO? {
        let trimmedToken = rawBearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLogin = tailscaleLogin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty, !trimmedLogin.isEmpty else {
            return nil
        }
        if let owner = try ownerTailscaleLogin(),
           owner.caseInsensitiveCompare(trimmedLogin) != .orderedSame {
            return nil
        }
        let expectedHash = sha256Hex(trimmedToken)
        guard let entity = try context.fetch(FetchDescriptor<PairedDeviceEntity>()).first(where: {
            $0.tokenHash == expectedHash
                && $0.revokedAt == nil
                && $0.tailscaleLogin.caseInsensitiveCompare(trimmedLogin) == .orderedSame
        }) else {
            return nil
        }
        entity.lastSeenAt = Date()
        if let nodeID = tailscaleNodeID?.trimmingCharacters(in: .whitespacesAndNewlines), !nodeID.isEmpty {
            entity.tailscaleNodeID = nodeID
        }
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        return pairedDeviceSummary(entity)
    }

    public func pairedDevices() throws -> [PairedDeviceSummaryDTO] {
        try context.fetch(FetchDescriptor<PairedDeviceEntity>())
            .map(pairedDeviceSummary)
            .sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt > rhs.createdAt
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }
    }

    public func revokeDevice(id: UUID) throws {
        guard let entity = try context.fetch(FetchDescriptor<PairedDeviceEntity>()).first(where: { $0.id == id }) else {
            throw CardStoreError.missingDevice
        }
        guard entity.revokedAt == nil else { return }
        entity.revokedAt = Date()
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    public func writeTempImage(_ image: PreparedImage) throws -> URL {
        let filename = "\(UUID().uuidString).\(image.fileExtension)"
        let url = tempDirectory.appending(path: filename)
        try image.data.write(to: url, options: .atomic)
        return url
    }

    public func removeTempImage(at url: URL) {
        guard url.standardizedFileURL.deletingLastPathComponent() == tempDirectory.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }

    public func save(draft: CardDraft, tempImageURL: URL, replacing id: UUID?) throws -> UUID {
        if let message = validate(draft: draft, hasImage: true).message {
            throw CardStoreError.invalidDraft(message)
        }
        let text = trimmed(draft)
        let ext = tempImageURL.pathExtension.isEmpty ? "png" : tempImageURL.pathExtension
        let imageBytes = try Data(contentsOf: tempImageURL)
        let imageHash = sha256Hex(imageBytes)
        let imageByteCount = imageBytes.count

        if let id {
            guard let entity = try entity(id: id) else {
                throw CardStoreError.missingCard
            }
            let filename = "\(UUID().uuidString).\(ext)"
            let destination = imageURL(filename: filename)
            try FileManager.default.moveItem(at: tempImageURL, to: destination)
            let previous = entity.imageFilename
            let nextRevision = try bumpRevision()
            entity.programName = text.programName
            entity.memberName = text.memberName
            entity.cardNumber = text.cardNumber
            entity.expiryMonth = draft.expiryMonth
            entity.expiryYear = draft.expiryYear
            entity.note = text.note
            entity.templateRawValue = draft.template.rawValue
            entity.imageFilename = filename
            entity.imageSha256 = imageHash
            entity.imageByteCount = imageByteCount
            entity.updatedAt = Date()
            entity.revision = nextRevision
            try removeTombstone(id: id)
            do {
                try context.save()
            } catch {
                context.rollback()
                try? FileManager.default.moveItem(at: destination, to: tempImageURL)
                throw error
            }
            if previous != filename {
                removeImage(filename: previous)
            }
            onRevisionChange?(nextRevision)
            return id
        }

        let cardID = UUID()
        let filename = "\(cardID.uuidString).\(ext)"
        let destination = imageURL(filename: filename)
        try FileManager.default.moveItem(at: tempImageURL, to: destination)
        let now = Date()
        let nextSortOrder = try nextCustomSortOrder()
        let nextRevision = try bumpRevision()
        let entity = CardEntity(
            id: cardID,
            programName: text.programName,
            memberName: text.memberName,
            cardNumber: text.cardNumber,
            expiryMonth: draft.expiryMonth,
            expiryYear: draft.expiryYear,
            note: text.note,
            templateRawValue: draft.template.rawValue,
            imageFilename: filename,
            createdAt: now,
            updatedAt: now,
            revision: nextRevision,
            imageSha256: imageHash,
            imageByteCount: imageByteCount,
            sortOrder: nextSortOrder
        )
        context.insert(entity)
        try removeTombstone(id: cardID)
        do {
            try context.save()
        } catch {
            context.rollback()
            try? FileManager.default.moveItem(at: destination, to: tempImageURL)
            throw error
        }
        onRevisionChange?(nextRevision)
        return cardID
    }

    public func save(draft: CardDraft, keepingExistingImageFor id: UUID) throws -> UUID {
        guard let entity = try entity(id: id) else {
            throw CardStoreError.missingCard
        }
        let hasReadableImage = imageIsReadable(filename: entity.imageFilename)
        if let message = validate(draft: draft, hasImage: hasReadableImage).message {
            throw CardStoreError.invalidDraft(message)
        }
        let text = trimmed(draft)
        let nextRevision = try bumpRevision()
        entity.programName = text.programName
        entity.memberName = text.memberName
        entity.cardNumber = text.cardNumber
        entity.expiryMonth = draft.expiryMonth
        entity.expiryYear = draft.expiryYear
        entity.note = text.note
        entity.templateRawValue = draft.template.rawValue
        entity.updatedAt = Date()
        entity.revision = nextRevision
        if entity.imageSha256.isEmpty || entity.imageByteCount == 0,
           let data = try? Data(contentsOf: imageURL(filename: entity.imageFilename)) {
            entity.imageSha256 = sha256Hex(data)
            entity.imageByteCount = data.count
        }
        try removeTombstone(id: id)
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        onRevisionChange?(nextRevision)
        return id
    }

    public func save(draft: CardDraft, image: PreparedImage, replacing id: UUID?) throws -> UUID {
        if let message = validate(draft: draft, hasImage: true).message {
            throw CardStoreError.invalidDraft(message)
        }
        let text = trimmed(draft)
        let imageHash = sha256Hex(image.data)
        let imageByteCount = image.data.count

        if let id {
            guard let entity = try entity(id: id) else {
                throw CardStoreError.missingCard
            }
            let filename = try writeImage(image)
            let previous = entity.imageFilename
            let nextRevision = try bumpRevision()
            entity.programName = text.programName
            entity.memberName = text.memberName
            entity.cardNumber = text.cardNumber
            entity.expiryMonth = draft.expiryMonth
            entity.expiryYear = draft.expiryYear
            entity.note = text.note
            entity.templateRawValue = draft.template.rawValue
            entity.imageFilename = filename
            entity.imageSha256 = imageHash
            entity.imageByteCount = imageByteCount
            entity.updatedAt = Date()
            entity.revision = nextRevision
            try removeTombstone(id: id)
            do {
                try context.save()
            } catch {
                context.rollback()
                removeImage(filename: filename)
                throw error
            }
            if previous != filename {
                removeImage(filename: previous)
            }
            onRevisionChange?(nextRevision)
            return id
        }

        let cardID = UUID()
        let filename = try writeImage(image, id: cardID)
        let now = Date()
        let nextSortOrder = try nextCustomSortOrder()
        let nextRevision = try bumpRevision()
        let entity = CardEntity(
            id: cardID,
            programName: text.programName,
            memberName: text.memberName,
            cardNumber: text.cardNumber,
            expiryMonth: draft.expiryMonth,
            expiryYear: draft.expiryYear,
            note: text.note,
            templateRawValue: draft.template.rawValue,
            imageFilename: filename,
            createdAt: now,
            updatedAt: now,
            revision: nextRevision,
            imageSha256: imageHash,
            imageByteCount: imageByteCount,
            sortOrder: nextSortOrder
        )
        context.insert(entity)
        try removeTombstone(id: cardID)
        do {
            try context.save()
        } catch {
            context.rollback()
            removeImage(filename: filename)
            throw error
        }
        onRevisionChange?(nextRevision)
        return cardID
    }

    public func reorderCards(orderedIDs: [UUID]) throws {
        let entities = try context.fetch(FetchDescriptor<CardEntity>())
        guard !entities.isEmpty else { return }

        let entityByID = Dictionary(uniqueKeysWithValues: entities.map { ($0.id, $0) })
        var seen = Set<UUID>()
        var finalOrder: [CardEntity] = []
        finalOrder.reserveCapacity(entities.count)

        for id in orderedIDs {
            if seen.insert(id).inserted, let entity = entityByID[id] {
                finalOrder.append(entity)
            }
        }

        let remaining = entities
            .filter { !seen.contains($0.id) }
            .sorted { sortBefore(storedCard($0), storedCard($1)) }
        finalOrder.append(contentsOf: remaining)

        let hasChange = finalOrder.enumerated().contains { index, entity in
            entity.sortOrder != index
        }
        guard hasChange else { return }

        let now = Date()
        let nextRevision = try bumpRevision()
        for (index, entity) in finalOrder.enumerated() where entity.sortOrder != index {
            entity.sortOrder = index
            entity.updatedAt = now
            entity.revision = nextRevision
        }
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        onRevisionChange?(nextRevision)
    }

    public func delete(ids: [UUID]) throws {
        let wanted = Set(ids)
        let entities = try context.fetch(FetchDescriptor<CardEntity>()).filter { wanted.contains($0.id) }
        guard !entities.isEmpty else { return }
        let filenames = entities.map(\.imageFilename)
        let deletedIDs = entities.map(\.id)
        let now = Date()
        let nextRevision = try bumpRevision()
        for entity in entities {
            context.delete(entity)
        }
        let existingTombstones = try context.fetch(FetchDescriptor<DeletedCardEntity>())
        var tombstoneByID: [UUID: DeletedCardEntity] = [:]
        for tombstone in existingTombstones {
            tombstoneByID[tombstone.id] = tombstone
        }
        for deletedID in deletedIDs {
            if let existing = tombstoneByID[deletedID] {
                existing.deletedAt = now
                existing.revision = nextRevision
            } else {
                context.insert(DeletedCardEntity(id: deletedID, deletedAt: now, revision: nextRevision))
            }
        }
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        for filename in filenames {
            removeImage(filename: filename)
        }
        onRevisionChange?(nextRevision)
    }

    public func imageURL(filename: String) -> URL {
        directory.appending(path: "images", directoryHint: .isDirectory).appending(path: filename)
    }

    public var tempDirectory: URL {
        directory.appending(path: "tmp", directoryHint: .isDirectory)
    }

    public func imageIsReadable(filename: String) -> Bool {
        let url = imageURL(filename: filename)
        guard FileManager.default.fileExists(atPath: url.path),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else {
            return false
        }
        return width > 0 && height > 0
    }

    private var context: ModelContext {
        container.mainContext
    }

    private func ensureSyncStateAndBackfill() throws {
        var didMutate = false
        let existingStates = try context.fetch(FetchDescriptor<ServerStateEntity>())
        let state: ServerStateEntity
        if let primary = existingStates.first(where: { $0.key == "primary" }) ?? existingStates.first {
            state = primary
        } else {
            let created = ServerStateEntity()
            context.insert(created)
            state = created
            didMutate = true
        }

        let cards = try context.fetch(FetchDescriptor<CardEntity>()).sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt < rhs.createdAt
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        let tombstones = try context.fetch(FetchDescriptor<DeletedCardEntity>())
        let maxObservedRevision = max(
            state.latestRevision,
            cards.map(\.revision).max() ?? 0,
            tombstones.map(\.revision).max() ?? 0
        )
        if state.latestRevision != maxObservedRevision {
            state.latestRevision = maxObservedRevision
            didMutate = true
        }

        for card in cards {
            if CardTemplate(rawValue: card.templateRawValue) == nil {
                card.templateRawValue = CardTemplate.barcode.rawValue
                didMutate = true
            }
            if card.imageSha256.isEmpty || card.imageByteCount == 0 {
                let url = imageURL(filename: card.imageFilename)
                if let data = try? Data(contentsOf: url) {
                    card.imageSha256 = sha256Hex(data)
                    card.imageByteCount = data.count
                    didMutate = true
                }
            }
            if card.revision == 0 {
                state.latestRevision += 1
                card.revision = state.latestRevision
                didMutate = true
            }
        }

        if didMutate {
            try context.save()
        }
    }

    private func serverState() throws -> ServerStateEntity {
        let states = try context.fetch(FetchDescriptor<ServerStateEntity>())
        if let primary = states.first(where: { $0.key == "primary" }) ?? states.first {
            return primary
        }
        let created = ServerStateEntity()
        context.insert(created)
        return created
    }

    private func bumpRevision() throws -> Int64 {
        let state = try serverState()
        state.latestRevision += 1
        return state.latestRevision
    }

    private func removeTombstone(id: UUID) throws {
        let tombstones = try context.fetch(FetchDescriptor<DeletedCardEntity>()).filter { $0.id == id }
        for tombstone in tombstones {
            context.delete(tombstone)
        }
    }

    private func entity(id: UUID) throws -> CardEntity? {
        try context.fetch(FetchDescriptor<CardEntity>()).first { $0.id == id }
    }

    private func writeImage(_ image: PreparedImage, id: UUID = UUID()) throws -> String {
        let filename = "\(id.uuidString).\(image.fileExtension)"
        try image.data.write(to: imageURL(filename: filename), options: .atomic)
        return filename
    }

    private func removeImage(filename: String) {
        try? FileManager.default.removeItem(at: imageURL(filename: filename))
    }

    private func trimmed(_ draft: CardDraft) -> (programName: String, memberName: String, cardNumber: String, note: String) {
        (
            programName: draft.programName.trimmingCharacters(in: .whitespacesAndNewlines),
            memberName: draft.memberName.trimmingCharacters(in: .whitespacesAndNewlines),
            cardNumber: draft.cardNumber.trimmingCharacters(in: .whitespacesAndNewlines),
            note: draft.note.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private func nextCustomSortOrder() throws -> Int? {
        let existing = try context.fetch(FetchDescriptor<CardEntity>())
        guard let maxOrder = existing.compactMap(\.sortOrder).max() else {
            return nil
        }
        return maxOrder + 1
    }

    private func storedCard(_ entity: CardEntity) -> StoredCard {
        StoredCard(
            id: entity.id,
            programName: entity.programName,
            memberName: entity.memberName,
            cardNumber: entity.cardNumber,
            expiryMonth: entity.expiryMonth,
            expiryYear: entity.expiryYear,
            note: entity.note,
            template: CardTemplate(rawValue: entity.templateRawValue) ?? .barcode,
            imageFilename: entity.imageFilename,
            createdAt: entity.createdAt,
            updatedAt: entity.updatedAt,
            revision: entity.revision,
            imageSha256: entity.imageSha256,
            imageByteCount: entity.imageByteCount,
            sortOrder: entity.sortOrder
        )
    }

    private func pairedDeviceSummary(_ entity: PairedDeviceEntity) -> PairedDeviceSummaryDTO {
        PairedDeviceSummaryDTO(
            id: entity.id,
            name: entity.name,
            platform: entity.platform,
            tailscaleLogin: entity.tailscaleLogin,
            tailscaleNodeID: entity.tailscaleNodeID,
            createdAt: entity.createdAt,
            lastSeenAt: entity.lastSeenAt,
            revokedAt: entity.revokedAt
        )
    }
}

private func fileExtension(forImageFilename filename: String) -> String {
    let ext = URL(fileURLWithPath: filename).pathExtension.lowercased()
    return ext.isEmpty ? "png" : ext
}

private func sortBefore(_ lhs: StoredCard, _ rhs: StoredCard) -> Bool {
    switch (lhs.sortOrder, rhs.sortOrder) {
    case let (left?, right?) where left != right:
        return left < right
    case (_?, nil):
        return true
    case (nil, _?):
        return false
    default:
        break
    }
    let program = lhs.programName.localizedStandardCompare(rhs.programName)
    if program != .orderedSame {
        return program == .orderedAscending
    }
    let member = lhs.memberName.localizedStandardCompare(rhs.memberName)
    if member != .orderedSame {
        return member == .orderedAscending
    }
    return lhs.id.uuidString < rhs.id.uuidString
}

// MARK: - SQLite Schema Version Guard & Pre-Migration Backup

private struct StorePreOpenState {
    var needsVersionStamp: Bool
}

private enum SQLiteGuardError: Error {
    case openFailed(Int32)
    case statementFailed(Int32)
    case backupFailed(Int32)
}

private func inspectAndGuardStoreSchema(
    storeURL: URL,
    backupsDirectory: URL,
    supportedVersion: Int32,
    maxBackups: Int
) throws -> StorePreOpenState {
    let fileManager = FileManager.default
    guard fileManager.fileExists(atPath: storeURL.path) else {
        return StorePreOpenState(needsVersionStamp: true)
    }
    let attrs = try? fileManager.attributesOfItem(atPath: storeURL.path)
    let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    guard fileSize > 0 else {
        return StorePreOpenState(needsVersionStamp: true)
    }

    let storedVersion = try readSQLiteUserVersion(at: storeURL)
    if storedVersion > supportedVersion {
        throw CardStoreError.newerDatabaseSchema(found: storedVersion, supported: supportedVersion)
    }
    if storedVersion < supportedVersion {
        try fileManager.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
        let timestamp = backupTimestampString(Date())
        let shortID = String(UUID().uuidString.prefix(8)).lowercased()
        let backupURL = backupsDirectory.appending(path: "store-v\(storedVersion)-\(timestamp)-\(shortID).sqlite")
        try backupSQLiteDatabase(from: storeURL, to: backupURL)
        pruneOldBackups(in: backupsDirectory, maxBackups: maxBackups)
        return StorePreOpenState(needsVersionStamp: true)
    }
    return StorePreOpenState(needsVersionStamp: false)
}

func readSQLiteUserVersion(at storeURL: URL) throws -> Int32 {
    var db: OpaquePointer?
    // WAL-mode databases without an existing -shm file require READWRITE so SQLite can map -shm.
    var openRC = sqlite3_open_v2(storeURL.path, &db, SQLITE_OPEN_READWRITE, nil)
    if openRC != SQLITE_OK {
        if let db {
            sqlite3_close_v2(db)
        }
        db = nil
        openRC = sqlite3_open_v2(storeURL.path, &db, SQLITE_OPEN_READONLY, nil)
    }
    defer {
        if let db {
            sqlite3_close_v2(db)
        }
    }
    guard openRC == SQLITE_OK, let db else {
        throw SQLiteGuardError.openFailed(openRC)
    }
    sqlite3_busy_timeout(db, 3000)

    var statement: OpaquePointer?
    let prepareRC = sqlite3_prepare_v2(db, "PRAGMA user_version;", -1, &statement, nil)
    defer {
        if let statement {
            sqlite3_finalize(statement)
        }
    }
    guard prepareRC == SQLITE_OK, let statement else {
        throw SQLiteGuardError.statementFailed(prepareRC)
    }
    let stepRC = sqlite3_step(statement)
    guard stepRC == SQLITE_ROW else {
        throw SQLiteGuardError.statementFailed(stepRC)
    }
    return sqlite3_column_int(statement, 0)
}

func writeSQLiteUserVersion(_ version: Int32, at storeURL: URL) throws {
    var db: OpaquePointer?
    let openRC = sqlite3_open_v2(storeURL.path, &db, SQLITE_OPEN_READWRITE, nil)
    defer {
        if let db {
            sqlite3_close_v2(db)
        }
    }
    guard openRC == SQLITE_OK, let db else {
        throw SQLiteGuardError.openFailed(openRC)
    }
    sqlite3_busy_timeout(db, 3000)

    let sql = "PRAGMA user_version = \(version);"
    let execRC = sqlite3_exec(db, sql, nil, nil, nil)
    guard execRC == SQLITE_OK else {
        throw SQLiteGuardError.statementFailed(execRC)
    }
}

private func backupSQLiteDatabase(from sourceURL: URL, to destinationURL: URL) throws {
    let fileManager = FileManager.default
    let stagingURL = destinationURL
        .deletingLastPathComponent()
        .appending(path: ".\(UUID().uuidString).sqlite.tmp")
    defer {
        if fileManager.fileExists(atPath: stagingURL.path) {
            try? fileManager.removeItem(at: stagingURL)
        }
    }

    do {
        var sourceDB: OpaquePointer?
        var srcRC = sqlite3_open_v2(sourceURL.path, &sourceDB, SQLITE_OPEN_READWRITE, nil)
        if srcRC != SQLITE_OK {
            if let sourceDB {
                sqlite3_close_v2(sourceDB)
            }
            sourceDB = nil
            srcRC = sqlite3_open_v2(sourceURL.path, &sourceDB, SQLITE_OPEN_READONLY, nil)
        }
        defer {
            if let sourceDB {
                sqlite3_close_v2(sourceDB)
            }
        }
        guard srcRC == SQLITE_OK, let sourceDB else {
            throw SQLiteGuardError.openFailed(srcRC)
        }
        sqlite3_busy_timeout(sourceDB, 3000)

        var destDB: OpaquePointer?
        let dstRC = sqlite3_open_v2(stagingURL.path, &destDB, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        defer {
            if let destDB {
                sqlite3_close_v2(destDB)
            }
        }
        guard dstRC == SQLITE_OK, let destDB else {
            throw SQLiteGuardError.openFailed(dstRC)
        }

        guard let backup = sqlite3_backup_init(destDB, "main", sourceDB, "main") else {
            throw SQLiteGuardError.backupFailed(sqlite3_errcode(destDB))
        }
        let stepRC = sqlite3_backup_step(backup, -1)
        let finishRC = sqlite3_backup_finish(backup)
        guard stepRC == SQLITE_DONE else {
            throw SQLiteGuardError.backupFailed(stepRC)
        }
        guard finishRC == SQLITE_OK else {
            throw SQLiteGuardError.backupFailed(finishRC)
        }
        // Convert the backup to rollback journal mode so it is a self-contained single file without -wal/-shm.
        _ = sqlite3_exec(destDB, "PRAGMA journal_mode = DELETE;", nil, nil, nil)
    }

    try fileManager.moveItem(at: stagingURL, to: destinationURL)
}

private func pruneOldBackups(in backupsDirectory: URL, maxBackups: Int) {
    guard maxBackups > 0 else { return }
    let fileManager = FileManager.default
    guard let items = try? fileManager.contentsOfDirectory(
        at: backupsDirectory,
        includingPropertiesForKeys: [.contentModificationDateKey],
        options: [.skipsHiddenFiles]
    ) else {
        return
    }
    let backups = items
        .filter { $0.pathExtension.lowercased() == "sqlite" }
        .sorted { lhs, rhs in
            let lhsDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rhsDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if lhsDate != rhsDate {
                return lhsDate > rhsDate
            }
            return lhs.lastPathComponent > rhs.lastPathComponent
        }
    guard backups.count > maxBackups else { return }
    for obsolete in backups.dropFirst(maxBackups) {
        try? fileManager.removeItem(at: obsolete)
    }
}

private func backupTimestampString(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
    return formatter.string(from: date)
}
