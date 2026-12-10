public struct PrintCandidate: Equatable, Sendable {
    public var programName: String
    public var memberName: String
    public var imageAvailable: Bool
    public var displayNumber: String
    public var template: CardTemplate

    public init(
        programName: String,
        memberName: String,
        imageAvailable: Bool,
        displayNumber: String,
        template: CardTemplate = .barcode
    ) {
        self.programName = programName
        self.memberName = memberName
        self.imageAvailable = imageAvailable
        self.displayNumber = displayNumber
        self.template = template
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

public func printBlocks(_ cards: [PrintCandidate], template: PrintTemplate = .default) -> [PrintBlock] {
    cards.compactMap { card in
        let tooLong = !barcodeMetrics(displayNumber: card.displayNumber, cardTemplate: card.template, template: template).isPrintable
        let missing = !card.imageAvailable
        guard missing || tooLong else { return nil }
        return PrintBlock(programName: card.programName, memberName: card.memberName, imageMissing: missing, barcodeTooLong: tooLong)
    }
}

public func isPrintEligible(_ cards: [PrintCandidate], template: PrintTemplate = .default) -> Bool {
    !cards.isEmpty && printBlocks(cards, template: template).isEmpty
}

public func compatibleTemplates(
    for cards: [PrintCandidate],
    in templates: [PrintTemplate] = PrintTemplate.builtIn
) -> [PrintTemplate] {
    guard !cards.isEmpty else { return [] }
    return templates.filter { isPrintEligible(cards, template: $0) }
}

public func isPrintActionAvailable(
    _ cards: [PrintCandidate],
    templates: [PrintTemplate] = PrintTemplate.builtIn
) -> Bool {
    !compatibleTemplates(for: cards, in: templates).isEmpty
}

public func deleteConfirmation(programNames: [String]) -> String {
    if programNames.count == 1 {
        return "Delete \(programNames[0])?"
    }
    return "Delete \(programNames.count) cards?"
}
