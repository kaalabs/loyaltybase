public struct PrintCandidate: Equatable, Sendable {
    public var programName: String
    public var memberName: String
    public var imageAvailable: Bool
    public var displayNumber: String

    public init(programName: String, memberName: String, imageAvailable: Bool, displayNumber: String) {
        self.programName = programName
        self.memberName = memberName
        self.imageAvailable = imageAvailable
        self.displayNumber = displayNumber
    }
}

public struct PrintBlock: Equatable, Sendable {
    public var programName: String
    public var memberName: String
    public var imageMissing: Bool
    public var barcodeTooLong: Bool

    public init(programName: String, memberName: String, imageMissing: Bool, barcodeTooLong: Bool) {
        self.programName = programName
        self.memberName = memberName
        self.imageMissing = imageMissing
        self.barcodeTooLong = barcodeTooLong
    }
}

public func printBlocks(_ cards: [PrintCandidate]) -> [PrintBlock] {
    cards.compactMap { card in
        let tooLong = !barcodeMetrics(displayNumber: card.displayNumber).isPrintable
        let missing = !card.imageAvailable
        guard missing || tooLong else { return nil }
        return PrintBlock(programName: card.programName, memberName: card.memberName, imageMissing: missing, barcodeTooLong: tooLong)
    }
}

public func isPrintEligible(_ cards: [PrintCandidate]) -> Bool {
    !cards.isEmpty && printBlocks(cards).isEmpty
}

public func deleteConfirmation(programNames: [String]) -> String {
    if programNames.count == 1 {
        return "Delete \(programNames[0])?"
    }
    return "Delete \(programNames.count) cards?"
}
