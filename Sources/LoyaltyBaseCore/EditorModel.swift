import Foundation

public struct DownloadSlot: Equatable, Sendable {
    public var result: ImageSearchResult
    public var prepared: PreparedImage?
    public var failed: Bool
    public var aiScore: Int?
    public var aiReason: String?
    public var isAIPick: Bool

    public init(
        result: ImageSearchResult,
        prepared: PreparedImage?,
        failed: Bool,
        aiScore: Int? = nil,
        aiReason: String? = nil,
        isAIPick: Bool = false
    ) {
        self.result = result
        self.prepared = prepared
        self.failed = failed
        self.aiScore = aiScore
        self.aiReason = aiReason
        self.isAIPick = isAIPick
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

    /// Validates that a Gemini API key and non-empty program name are available to start a
    /// Google-grounded image search, returning the trimmed program name if ready.
    public mutating func beginSearch(apiKey: String) -> String? {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedKey.isEmpty {
            searchMessage = Copy.tokenMissing
            return nil
        }
        let trimmedProgram = draft.programName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedProgram.isEmpty {
            return nil
        }
        searchMessage = nil
        return trimmedProgram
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

    /// Reorders slots by AI visual ranking over the downloaded slots, marks the best
    /// graphic as the AI pick, auto-selects it as `chosen`, and returns the selected slot's URL.
    @discardableResult
    public mutating func applyAIRanking(_ ranking: [RankedCandidate], downloadedIndices: [Int]) -> URL? {
        var scoreBySlotIndex: [Int: (score: Int, reason: String)] = [:]
        var rankOrder: [Int] = []
        for entry in ranking {
            guard downloadedIndices.indices.contains(entry.index) else { continue }
            let slotIndex = downloadedIndices[entry.index]
            guard slots.indices.contains(slotIndex), slots[slotIndex].prepared != nil else { continue }
            if scoreBySlotIndex[slotIndex] == nil {
                scoreBySlotIndex[slotIndex] = (entry.score, entry.reason)
                rankOrder.append(slotIndex)
            }
        }
        guard !rankOrder.isEmpty else { return nil }

        let rankedSet = Set(rankOrder)
        let unrankedReady = slots.indices.filter { !rankedSet.contains($0) && slots[$0].prepared != nil }
        let failedOrPending = slots.indices.filter { !rankedSet.contains($0) && slots[$0].prepared == nil }
        let orderedIndices = rankOrder + unrankedReady + failedOrPending

        let topSlotIndex = rankOrder[0]
        var reordered: [DownloadSlot] = []
        reordered.reserveCapacity(slots.count)
        for index in orderedIndices {
            var slot = slots[index]
            if let meta = scoreBySlotIndex[index] {
                slot.aiScore = meta.score
                slot.aiReason = meta.reason
                slot.isAIPick = (index == topSlotIndex)
            } else {
                slot.aiScore = nil
                slot.aiReason = nil
                slot.isAIPick = false
            }
            reordered.append(slot)
        }
        slots = reordered

        if let best = slots.first, let bestPrepared = best.prepared {
            chosen = bestPrepared
            return best.result.imageURL
        }
        return nil
    }

    public mutating func applyExtractedFields(_ extracted: ExtractedCardFields) {
        if let programName = extracted.programName {
            draft.programName = programName
        }
        if let memberName = extracted.memberName {
            draft.memberName = memberName
        }
        if let cardNumber = extracted.cardNumber {
            draft.cardNumber = cardNumber
        }
        if let month = extracted.expiryMonth, let year = extracted.expiryYear {
            draft.expiryMonth = month
            draft.expiryYear = year
        }
        if let template = extracted.detectedTemplate {
            draft.template = template
        }
    }

    private var validation: CardValidation {
        validate(draft: draft, hasImage: chosen != nil)
    }
}
