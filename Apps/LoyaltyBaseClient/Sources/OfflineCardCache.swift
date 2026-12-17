import Foundation
import LoyaltyBaseCore

struct OfflineCacheSnapshot: Codable, Equatable, Sendable {
    var serverID: UUID?
    var localRevision: Int64
    var lastSyncedAt: Date?
    var cards: [CardSyncDTO]

    static let empty = OfflineCacheSnapshot(serverID: nil, localRevision: 0, lastSyncedAt: nil, cards: [])
}

@MainActor
final class OfflineCardCache {
    private let baseDirectory: URL
    private let imagesDirectory: URL
    private let snapshotURL: URL

    private(set) var snapshot: OfflineCacheSnapshot = .empty

    init(baseDirectory: URL? = nil) {
        let root: URL
        if let baseDirectory {
            root = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            root = appSupport.appending(path: "LoyaltyBaseClient/Cache", directoryHint: .isDirectory)
        }
        self.baseDirectory = root
        self.imagesDirectory = root.appending(path: "images", directoryHint: .isDirectory)
        self.snapshotURL = root.appending(path: "cards-cache.json")
        ensureDirectories()
        loadFromDisk()
    }

    func loadFromDisk() {
        guard let data = try? Data(contentsOf: snapshotURL),
              let decoded = try? SyncJSONCoding.makeDecoder().decode(OfflineCacheSnapshot.self, from: data) else {
            snapshot = .empty
            return
        }
        snapshot = OfflineCacheSnapshot(
            serverID: decoded.serverID,
            localRevision: decoded.localRevision,
            lastSyncedAt: decoded.lastSyncedAt,
            cards: Self.sortedCards(decoded.cards)
        )
    }

    func imageURL(sha256: String, ext: String) -> URL {
        let safeExt = ext.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let finalExt = safeExt.isEmpty ? "png" : safeExt
        return imagesDirectory.appending(path: "\(sha256.lowercased()).\(finalExt)")
    }

    func hasVerifiedImage(sha256: String, ext: String) -> Bool {
        guard !sha256.isEmpty else { return false }
        let url = imageURL(sha256: sha256, ext: ext)
        return FileManager.default.fileExists(atPath: url.path)
    }

    func imageData(for card: CardSyncDTO) -> Data? {
        guard !card.imageSha256.isEmpty else { return nil }
        let url = imageURL(sha256: card.imageSha256, ext: card.imageExtension)
        return try? Data(contentsOf: url)
    }

    func apply(
        changes: ChangesResponseDTO,
        downloadedImages: [(sha256: String, ext: String, data: Data)]
    ) throws {
        ensureDirectories()

        for image in downloadedImages {
            let normalized = image.sha256.lowercased()
            guard sha256Hex(image.data) == normalized else { continue }
            let destination = imageURL(sha256: normalized, ext: image.ext)
            try image.data.write(to: destination, options: .atomic)
        }

        var cardsByID: [UUID: CardSyncDTO] = [:]
        for card in snapshot.cards {
            cardsByID[card.id] = card
        }
        for upserted in changes.upserted {
            cardsByID[upserted.id] = upserted
        }
        for tombstone in changes.deleted {
            cardsByID.removeValue(forKey: tombstone.id)
        }

        let updated = OfflineCacheSnapshot(
            serverID: changes.serverID,
            localRevision: max(snapshot.localRevision, changes.latestRevision),
            lastSyncedAt: Date(),
            cards: Self.sortedCards(Array(cardsByID.values))
        )

        let encoded = try SyncJSONCoding.makeEncoder().encode(updated)
        try encoded.write(to: snapshotURL, options: .atomic)
        snapshot = updated

        pruneUnreferencedImages(activeCards: updated.cards)
    }

    func clearAll() {
        snapshot = .empty
        try? FileManager.default.removeItem(at: snapshotURL)
        if let files = try? FileManager.default.contentsOfDirectory(at: imagesDirectory, includingPropertiesForKeys: nil) {
            for file in files {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private func ensureDirectories() {
        try? FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: imagesDirectory, withIntermediateDirectories: true)
    }

    private func pruneUnreferencedImages(activeCards: [CardSyncDTO]) {
        let keptNames = Set(activeCards.map { card in
            imageURL(sha256: card.imageSha256, ext: card.imageExtension).lastPathComponent
        })
        guard let files = try? FileManager.default.contentsOfDirectory(at: imagesDirectory, includingPropertiesForKeys: nil) else {
            return
        }
        for file in files where !keptNames.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func sortedCards(_ cards: [CardSyncDTO]) -> [CardSyncDTO] {
        cards.sorted { lhs, rhs in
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
    }
}
