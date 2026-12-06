import Foundation
import ImageIO
import SwiftData

public struct StoredCard: Equatable, Sendable {
    public var id: UUID
    public var programName: String
    public var memberName: String
    public var cardNumber: String
    public var expiryMonth: Int?
    public var expiryYear: Int?
    public var note: String
    public var imageFilename: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID,
        programName: String,
        memberName: String,
        cardNumber: String,
        expiryMonth: Int?,
        expiryYear: Int?,
        note: String,
        imageFilename: String,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.programName = programName
        self.memberName = memberName
        self.cardNumber = cardNumber
        self.expiryMonth = expiryMonth
        self.expiryYear = expiryYear
        self.note = note
        self.imageFilename = imageFilename
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var displayNumber: String {
        cardNumber.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var payload: String {
        barcodePayload(displayNumber: displayNumber)
    }

    public var expiryDisplay: String? {
        guard let expiryMonth, let expiryYear else { return nil }
        return LoyaltyBaseCore.expiryDisplay(month: expiryMonth, year: expiryYear)
    }
}

enum CardStoreError: Error {
    case invalidDraft(String)
    case missingCard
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
    var imageFilename: String
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID,
        programName: String,
        memberName: String,
        cardNumber: String,
        expiryMonth: Int?,
        expiryYear: Int?,
        note: String,
        imageFilename: String,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.programName = programName
        self.memberName = memberName
        self.cardNumber = cardNumber
        self.expiryMonth = expiryMonth
        self.expiryYear = expiryYear
        self.note = note
        self.imageFilename = imageFilename
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

@MainActor
public final class CardStore {
    private let directory: URL
    private let container: ModelContainer

    public init(directory: URL) throws {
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
        let container = try ModelContainer(
            for: CardEntity.self,
            configurations: ModelConfiguration(
                url: directory.appending(path: "store.sqlite"),
                cloudKitDatabase: .none
            )
        )
        // Autosave could persist a new filename before save() returns.
        container.mainContext.autosaveEnabled = false
        self.container = container
    }

    public func allCards() throws -> [StoredCard] {
        try context.fetch(FetchDescriptor<CardEntity>()).map(storedCard).sorted(by: sortBefore)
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
        if let id {
            guard let entity = try entity(id: id) else {
                throw CardStoreError.missingCard
            }
            let filename = "\(UUID().uuidString).\(ext)"
            let destination = imageURL(filename: filename)
            try FileManager.default.moveItem(at: tempImageURL, to: destination)
            let previous = entity.imageFilename
            entity.programName = text.programName
            entity.memberName = text.memberName
            entity.cardNumber = text.cardNumber
            entity.expiryMonth = draft.expiryMonth
            entity.expiryYear = draft.expiryYear
            entity.note = text.note
            entity.imageFilename = filename
            entity.updatedAt = Date()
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
            return id
        }

        let cardID = UUID()
        let filename = "\(cardID.uuidString).\(ext)"
        let destination = imageURL(filename: filename)
        try FileManager.default.moveItem(at: tempImageURL, to: destination)
        let now = Date()
        let entity = CardEntity(
            id: cardID,
            programName: text.programName,
            memberName: text.memberName,
            cardNumber: text.cardNumber,
            expiryMonth: draft.expiryMonth,
            expiryYear: draft.expiryYear,
            note: text.note,
            imageFilename: filename,
            createdAt: now,
            updatedAt: now
        )
        context.insert(entity)
        do {
            try context.save()
        } catch {
            context.rollback()
            try? FileManager.default.moveItem(at: destination, to: tempImageURL)
            throw error
        }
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
        entity.programName = text.programName
        entity.memberName = text.memberName
        entity.cardNumber = text.cardNumber
        entity.expiryMonth = draft.expiryMonth
        entity.expiryYear = draft.expiryYear
        entity.note = text.note
        entity.updatedAt = Date()
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        return id
    }

    public func save(draft: CardDraft, image: PreparedImage, replacing id: UUID?) throws -> UUID {
        if let message = validate(draft: draft, hasImage: true).message {
            throw CardStoreError.invalidDraft(message)
        }
        let text = trimmed(draft)
        if let id {
            guard let entity = try entity(id: id) else {
                throw CardStoreError.missingCard
            }
            let filename = try writeImage(image)
            let previous = entity.imageFilename
            entity.programName = text.programName
            entity.memberName = text.memberName
            entity.cardNumber = text.cardNumber
            entity.expiryMonth = draft.expiryMonth
            entity.expiryYear = draft.expiryYear
            entity.note = text.note
            entity.imageFilename = filename
            entity.updatedAt = Date()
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
            return id
        }

        let cardID = UUID()
        let filename = try writeImage(image, id: cardID)
        let now = Date()
        let entity = CardEntity(
            id: cardID,
            programName: text.programName,
            memberName: text.memberName,
            cardNumber: text.cardNumber,
            expiryMonth: draft.expiryMonth,
            expiryYear: draft.expiryYear,
            note: text.note,
            imageFilename: filename,
            createdAt: now,
            updatedAt: now
        )
        context.insert(entity)
        do {
            try context.save()
        } catch {
            context.rollback()
            removeImage(filename: filename)
            throw error
        }
        return cardID
    }

    public func delete(ids: [UUID]) throws {
        let wanted = Set(ids)
        let entities = try context.fetch(FetchDescriptor<CardEntity>()).filter { wanted.contains($0.id) }
        let filenames = entities.map(\.imageFilename)
        for entity in entities {
            context.delete(entity)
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

    private func storedCard(_ entity: CardEntity) -> StoredCard {
        StoredCard(
            id: entity.id,
            programName: entity.programName,
            memberName: entity.memberName,
            cardNumber: entity.cardNumber,
            expiryMonth: entity.expiryMonth,
            expiryYear: entity.expiryYear,
            note: entity.note,
            imageFilename: entity.imageFilename,
            createdAt: entity.createdAt,
            updatedAt: entity.updatedAt
        )
    }
}

private func sortBefore(_ lhs: StoredCard, _ rhs: StoredCard) -> Bool {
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
