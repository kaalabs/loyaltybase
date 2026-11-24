import Foundation

public struct CardDraft: Equatable, Sendable {
    public var programName: String
    public var memberName: String
    public var cardNumber: String
    public var expiryMonth: Int?
    public var expiryYear: Int?
    public var note: String

    public init(programName: String, memberName: String, cardNumber: String, expiryMonth: Int?, expiryYear: Int?, note: String) {
        self.programName = programName
        self.memberName = memberName
        self.cardNumber = cardNumber
        self.expiryMonth = expiryMonth
        self.expiryYear = expiryYear
        self.note = note
    }
}

public struct CardValidation: Equatable, Sendable {
    public var message: String?
    public var isValid: Bool { message == nil }
}

public func expiryDisplay(month: Int, year: Int) -> String {
    String(format: "%02d/%04d", month, year)
}

public func validate(draft: CardDraft, hasImage: Bool) -> CardValidation {
    let program = draft.programName.trimmingCharacters(in: .whitespacesAndNewlines)
    let member = draft.memberName.trimmingCharacters(in: .whitespacesAndNewlines)
    let number = draft.cardNumber.trimmingCharacters(in: .whitespacesAndNewlines)
    let note = draft.note.trimmingCharacters(in: .whitespacesAndNewlines)

    if program.isEmpty || program.count > 80 { return CardValidation(message: Copy.programName) }
    if member.isEmpty || member.count > 80 { return CardValidation(message: Copy.memberName) }
    if !isPrintableCardNumber(number) { return CardValidation(message: Copy.cardNumber) }
    if !isValidExpiry(month: draft.expiryMonth, year: draft.expiryYear) { return CardValidation(message: Copy.expiry) }
    if note.count > 2000 { return CardValidation(message: Copy.note) }
    if !hasImage { return CardValidation(message: Copy.chooseImage) }
    return CardValidation(message: nil)
}

private func isPrintableCardNumber(_ number: String) -> Bool {
    guard (1...48).contains(number.count) else { return false }
    return number.unicodeScalars.allSatisfy { (32...126).contains($0.value) }
}

private func isValidExpiry(month: Int?, year: Int?) -> Bool {
    switch (month, year) {
    case (nil, nil):
        return true
    case let (month?, year?):
        return (1...12).contains(month) && (1...9999).contains(year)
    default:
        return false
    }
}
