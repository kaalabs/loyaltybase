import Foundation

public struct DownloadSlot: Equatable, Sendable {
    public var result: ImageSearchResult
    public var prepared: PreparedImage?
    public var failed: Bool

    public init(result: ImageSearchResult, prepared: PreparedImage?, failed: Bool) {
        self.result = result
        self.prepared = prepared
        self.failed = failed
    }
}

public struct EditorModel: Equatable, Sendable {
    public var draft: CardDraft
    public var chosen: PreparedImage?
    public var slots: [DownloadSlot]
    public var searchMessage: String?

    public var validationMessage: String? {
        validation.message
    }

    public var canSave: Bool {
        validation.isValid
    }

    public init() {
        draft = CardDraft(programName: "", memberName: "", cardNumber: "", expiryMonth: nil, expiryYear: nil, note: "")
        chosen = nil
        slots = []
        searchMessage = nil
    }

    public mutating func beginSearch(token: String) -> ImageSearchRequest? {
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedToken.isEmpty {
            searchMessage = Copy.tokenMissing
            return nil
        }
        if draft.programName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return nil
        }
        return makeImageSearchRequest(programName: draft.programName, token: trimmedToken)
    }

    public mutating func apply(_ interpretation: ImageSearchInterpretation) {
        switch interpretation {
        case let .failure(message):
            searchMessage = message
        case let .success(results, message):
            slots = results.map { DownloadSlot(result: $0, prepared: nil, failed: false) }
            searchMessage = message
        }
    }

    public mutating func noteDownload(url: URL, prepared: PreparedImage?) {
        for index in slots.indices where slots[index].result.imageURL == url {
            if let prepared {
                slots[index].prepared = prepared
                slots[index].failed = false
            } else {
                slots[index].prepared = nil
                slots[index].failed = true
            }
        }
    }

    public mutating func choose(url: URL) {
        guard let prepared = slots.first(where: { $0.result.imageURL == url })?.prepared else {
            return
        }
        chosen = prepared
    }

    private var validation: CardValidation {
        validate(draft: draft, hasImage: chosen != nil)
    }
}
