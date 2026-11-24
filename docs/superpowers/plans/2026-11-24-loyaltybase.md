# LoyaltyBase Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build LoyaltyBase, a native macOS app that stores loyalty cards, fills their faces from a Brave image search, draws a Code 128 barcode from the card number, and prints the cards at real plastic-card size.

**Architecture:** A Swift package with a `LoyaltyBaseCore` library holding validation, barcode math, rendering, print layout, search parsing, and the SwiftData store. A thin `LoyaltyBase` SwiftUI executable draws the library, editor, settings, and print panel. Tests call the library directly and never call the network.

**Tech Stack:** Swift 6.4 toolchain, SwiftPM, SwiftUI, AppKit, SwiftData, Core Image, ImageIO, Security (Keychain). macOS 15 minimum. No Xcode project.

## Global Constraints

- Bundle identifier is `app.loyaltybase.LoyaltyBase`. Minimum system is macOS 15. Xcode is not required.
- Card size is 85.60 mm by 53.98 mm. `points = millimetres * 72 / 25.4`. Scale is never used to fit a card on a page.
- White band is the bottom 18 mm: 1.5 mm padding, 12 mm bars, 4.5 mm display number.
- Code 128 quiet zones are 10 modules on each side. Total modules are `11 * n + 55`. `X = 85.60 / (11 * n + 55)` mm. Printable only when `X >= 0.25` (`n <= 26`).
- Program name and member name are 1 to 80 trimmed characters. Card number is 1 to 48 trimmed printable ASCII characters (U+0020 through U+007E). Note is at most 2000 trimmed characters. Expiry month and year are both present or both absent. Month is 1...12. Year is 1...9999.
- Display number keeps spaces. Payload removes every U+0020. Hyphens stay.
- List order is `localizedStandardCompare` on program name, then member name, then canonical UUID string.
- Brave request: `GET https://api.search.brave.com/res/v1/images/search?q={percent-encoded program name}%20loyalty%20card&count=12&country=ALL&safesearch=strict` with header `X-Subscription-Token`. `search_lang` is omitted. Search timeout is 20 seconds. Download timeout is 30 seconds. Store `properties.url` only.
- Token Keychain service is `app.loyaltybase.LoyaltyBase`, account `brave-search-token`. Do not write the token to UserDefaults or the card store.
- Files live in `~/Library/Application Support/LoyaltyBase/` with `images/` and `tmp/`.
- Copy strings in this plan are exact and must be used unchanged.
- Out of scope: iCloud, sync, barcode types other than Code 128, image cropping or filters, accounts, Apple Wallet, a separate export command, interface localization.
- Tests must not call the live Brave API.

## File structure

| File | Responsibility |
| --- | --- |
| `Package.swift` | Library target, later the app target |
| `Sources/LoyaltyBaseCore/Points.swift` | Millimetre and point conversion |
| `Sources/LoyaltyBaseCore/Copy.swift` | Exact user-facing strings |
| `Sources/LoyaltyBaseCore/CardValidation.swift` | Draft, expiry display, validation |
| `Sources/LoyaltyBaseCore/BarcodeMetrics.swift` | Payload and module width |
| `Sources/LoyaltyBaseCore/PrintEligibility.swift` | Whether a selection may print, delete prompt |
| `Sources/LoyaltyBaseCore/PrintLayout.swift` | Pages, card rects, crop marks, paper mapping |
| `Sources/LoyaltyBaseCore/CardText.swift` | Name truncation to the millimetre limit |
| `Sources/LoyaltyBaseCore/CardRenderer.swift` | Draw one card |
| `Sources/LoyaltyBaseCore/ImageSearch.swift` | Request, JSON interpretation, image bytes |
| `Sources/LoyaltyBaseCore/EditorModel.swift` | Sheet state, search grid retention |
| `Sources/LoyaltyBaseCore/CardStore.swift` | SwiftData records and image files |
| `Sources/LoyaltyBaseCore/TokenStore.swift` | Token store protocol and in-memory fake used by tests |
| `Sources/LoyaltyBase/KeychainTokenStore.swift` | Keychain implementation |
| `Sources/LoyaltyBase/LoyaltyBaseApp.swift` | App and Settings scene |
| `Sources/LoyaltyBase/LibraryView.swift` | List, detail, delete, print |
| `Sources/LoyaltyBase/EditorSheet.swift` | Create and change |
| `Sources/LoyaltyBase/SettingsView.swift` | Token field |
| `Sources/LoyaltyBase/CardPrintView.swift` | Print panel drawing |
| `scripts/Info.plist` | App bundle metadata |
| `scripts/package-app.sh` | Build `LoyaltyBase.app` |
| `Tests/LoyaltyBaseTests/` | One test file per unit, plus Brave JSON fixtures |

---

### Task 1: Package and millimetre conversion

**Files:**
- Create: `Package.swift`
- Create: `Sources/LoyaltyBaseCore/Points.swift`
- Test: `Tests/LoyaltyBaseTests/PointsTests.swift`

**Interfaces:**
- Consumes: nothing
- Produces: `public func points(fromMillimetres mm: Double) -> Double` and `public func millimetres(fromPoints points: Double) -> Double`

- [ ] **Step 1: Write the failing test**

Create `Package.swift`:

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LoyaltyBase",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "LoyaltyBaseCore"),
        .testTarget(name: "LoyaltyBaseTests", dependencies: ["LoyaltyBaseCore"])
    ]
)
```

Create `Sources/LoyaltyBaseCore/LoyaltyBaseCore.swift` containing only a file-level comment `// LoyaltyBaseCore`, so the target has a source file. Create `Tests/LoyaltyBaseTests/PointsTests.swift`:

```swift
import XCTest
@testable import LoyaltyBaseCore

final class PointsTests: XCTestCase {
    func testCardSizeInPoints() {
        XCTAssertEqual(points(fromMillimetres: 85.60), 85.60 * 72 / 25.4, accuracy: 0.001)
        XCTAssertEqual(points(fromMillimetres: 53.98), 53.98 * 72 / 25.4, accuracy: 0.001)
    }

    func testRoundTrip() {
        XCTAssertEqual(millimetres(fromPoints: points(fromMillimetres: 18)), 18, accuracy: 0.001)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter PointsTests`
Expected: compile failure, `points` is not found.

- [ ] **Step 3: Write minimal implementation**

Replace the placeholder file with `Sources/LoyaltyBaseCore/Points.swift` and delete `LoyaltyBaseCore.swift`:

```swift
public func points(fromMillimetres mm: Double) -> Double {
    mm * 72 / 25.4
}

public func millimetres(fromPoints points: Double) -> Double {
    points * 25.4 / 72
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter PointsTests`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add Package.swift Sources/LoyaltyBaseCore/Points.swift Tests/LoyaltyBaseTests/PointsTests.swift
git commit -m "Add millimetre and point conversion."
```

---

### Task 2: Card validation

**Files:**
- Create: `Sources/LoyaltyBaseCore/Copy.swift`
- Create: `Sources/LoyaltyBaseCore/CardValidation.swift`
- Test: `Tests/LoyaltyBaseTests/CardValidationTests.swift`

**Interfaces:**
- Consumes: nothing
- Produces:
  - `public struct CardDraft` with `programName`, `memberName`, `cardNumber`, `expiryMonth: Int?`, `expiryYear: Int?`, `note`
  - `public func expiryDisplay(month: Int, year: Int) -> String`
  - `public func validate(draft: CardDraft, hasImage: Bool) -> CardValidation`
  - `public struct CardValidation` with `message: String?` and `isValid: Bool`

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import LoyaltyBaseCore

final class CardValidationTests: XCTestCase {
    private func draft(
        program: String = "Northwind Market",
        member: String = "Alex Lind",
        number: String = "4539 2218 0041",
        month: Int? = nil,
        year: Int? = nil,
        note: String = ""
    ) -> CardDraft {
        CardDraft(programName: program, memberName: member, cardNumber: number, expiryMonth: month, expiryYear: year, note: note)
    }

    func testValidDraftWithImage() {
        let result = validate(draft: draft(month: 8, year: 2028), hasImage: true)
        XCTAssertTrue(result.isValid)
        XCTAssertNil(result.message)
        XCTAssertEqual(expiryDisplay(month: 8, year: 2028), "08/2028")
    }

    func testPastExpiryIsValid() {
        XCTAssertTrue(validate(draft: draft(month: 1, year: 2000), hasImage: true).isValid)
    }

    func testEmptyAndLongNames() {
        XCTAssertEqual(validate(draft: draft(program: "  "), hasImage: true).message, "Enter a program name of 1 to 80 characters.")
        XCTAssertTrue(validate(draft: draft(program: String(repeating: "a", count: 80)), hasImage: true).isValid)
        XCTAssertEqual(validate(draft: draft(program: String(repeating: "a", count: 81)), hasImage: true).message, "Enter a program name of 1 to 80 characters.")
        XCTAssertEqual(validate(draft: draft(member: " "), hasImage: true).message, "Enter a member name of 1 to 80 characters.")
        XCTAssertEqual(validate(draft: draft(member: String(repeating: "b", count: 81)), hasImage: true).message, "Enter a member name of 1 to 80 characters.")
    }

    func testCardNumberRules() {
        XCTAssertEqual(validate(draft: draft(number: "   "), hasImage: true).message, "Use 1 to 48 printable characters.")
        XCTAssertTrue(validate(draft: draft(number: String(repeating: "1", count: 48)), hasImage: true).isValid)
        XCTAssertEqual(validate(draft: draft(number: String(repeating: "1", count: 49)), hasImage: true).message, "Use 1 to 48 printable characters.")
        XCTAssertEqual(validate(draft: draft(number: "12\u{00E5}"), hasImage: true).message, "Use 1 to 48 printable characters.")
    }

    func testNoteLimit() {
        XCTAssertTrue(validate(draft: draft(note: String(repeating: "n", count: 2000)), hasImage: true).isValid)
        XCTAssertEqual(validate(draft: draft(note: String(repeating: "n", count: 2001)), hasImage: true).message, "Use at most 2000 characters for the note.")
    }

    func testExpiryPairs() {
        XCTAssertFalse(validate(draft: draft(month: 8, year: nil), hasImage: true).isValid)
        XCTAssertFalse(validate(draft: draft(month: nil, year: 2028), hasImage: true).isValid)
        XCTAssertFalse(validate(draft: draft(month: 0, year: 2028), hasImage: true).isValid)
        XCTAssertFalse(validate(draft: draft(month: 13, year: 2028), hasImage: true).isValid)
        XCTAssertFalse(validate(draft: draft(month: 8, year: 0), hasImage: true).isValid)
        XCTAssertFalse(validate(draft: draft(month: 8, year: 10000), hasImage: true).isValid)
    }

    func testMissingImageIsLast() {
        let result = validate(draft: draft(), hasImage: false)
        XCTAssertEqual(result.message, "Choose a card image.")
        XCTAssertFalse(result.isValid)
    }

    func testFirstFailureWins() {
        let result = validate(draft: draft(program: "", member: "", number: ""), hasImage: false)
        XCTAssertEqual(result.message, "Enter a program name of 1 to 80 characters.")
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter CardValidationTests`
Expected: compile failure, `CardDraft` is not found.

- [ ] **Step 3: Write minimal implementation**

`Sources/LoyaltyBaseCore/Copy.swift`:

```swift
public enum Copy {
    public static let programName = "Enter a program name of 1 to 80 characters."
    public static let memberName = "Enter a member name of 1 to 80 characters."
    public static let cardNumber = "Use 1 to 48 printable characters."
    public static let note = "Use at most 2000 characters for the note."
    public static let chooseImage = "Choose a card image."
    public static let expiry = "Enter a complete expiry month and year, or leave both empty."
    public static let tokenMissing = "Add a Brave Search API token in Settings to search for card images."
    public static let searchFailed = "The image search failed. Check the connection and try again."
    public static let noImages = "No card images found. Change the program name and search again."
    public static let safeSearchHid = "No card images found. Strict safe search hid results for this search."
    public static let keychainFailed = "The token could not be saved to the Keychain."
    public static let barcodeTooLong = "This number is too long to print a barcode a scanner can read."
    public static let imageMissing = "The card image is missing."
    public static let paperTooSmall = "This paper is too small for a loyalty card at real size. Choose a larger paper size. The card will not be scaled down."
    public static let saveFailed = "LoyaltyBase could not save the card on this Mac."
    public static let emptyLibrary = "No cards yet"
    public static let privateNote = "Private note"
}
```

`Sources/LoyaltyBaseCore/CardValidation.swift`:

```swift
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
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter CardValidationTests`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add Sources/LoyaltyBaseCore/Copy.swift Sources/LoyaltyBaseCore/CardValidation.swift Tests/LoyaltyBaseTests/CardValidationTests.swift
git commit -m "Validate loyalty card drafts."
```

---

### Task 3: Barcode metrics

**Files:**
- Create: `Sources/LoyaltyBaseCore/BarcodeMetrics.swift`
- Test: `Tests/LoyaltyBaseTests/BarcodeMetricsTests.swift`

**Interfaces:**
- Consumes: nothing
- Produces:
  - `public func barcodePayload(displayNumber: String) -> String`
  - `public struct BarcodeMetrics` with `payload`, `moduleCount`, `moduleWidthMillimetres`, `isPrintable`
  - `public func barcodeMetrics(displayNumber: String) -> BarcodeMetrics`
  - `moduleCount` is `11 * n + 55` where `n` is the payload character count

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import LoyaltyBaseCore

final class BarcodeMetricsTests: XCTestCase {
    func testSpacesAreRemovedAndHyphenStays() {
        XCTAssertEqual(barcodePayload(displayNumber: "4539 2218 0041"), "453922180041")
        XCTAssertEqual(barcodePayload(displayNumber: "12-34 56"), "12-3456")
    }

    func testModuleFormulaAndPrintLimit() {
        let short = barcodeMetrics(displayNumber: String(repeating: "A", count: 26))
        XCTAssertEqual(short.moduleCount, 11 * 26 + 55)
        XCTAssertEqual(short.moduleWidthMillimetres, 85.60 / Double(11 * 26 + 55), accuracy: 0.0000001)
        XCTAssertGreaterThanOrEqual(short.moduleWidthMillimetres, 0.25)
        XCTAssertTrue(short.isPrintable)

        let long = barcodeMetrics(displayNumber: String(repeating: "B", count: 27))
        XCTAssertEqual(long.moduleCount, 11 * 27 + 55)
        XCTAssertLessThan(long.moduleWidthMillimetres, 0.25)
        XCTAssertFalse(long.isPrintable)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter BarcodeMetricsTests`
Expected: compile failure, `barcodePayload` is not found.

- [ ] **Step 3: Write minimal implementation**

```swift
import Foundation

public struct BarcodeMetrics: Equatable, Sendable {
    public var payload: String
    public var moduleCount: Int
    public var moduleWidthMillimetres: Double
    public var isPrintable: Bool
}

public func barcodePayload(displayNumber: String) -> String {
    displayNumber.replacingOccurrences(of: "\u{0020}", with: "")
}

public func barcodeMetrics(displayNumber: String) -> BarcodeMetrics {
    let payload = barcodePayload(displayNumber: displayNumber)
    let moduleCount = 11 * payload.count + 55
    let width = 85.60 / Double(moduleCount)
    return BarcodeMetrics(
        payload: payload,
        moduleCount: moduleCount,
        moduleWidthMillimetres: width,
        isPrintable: width >= 0.25
    )
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter BarcodeMetricsTests`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add Sources/LoyaltyBaseCore/BarcodeMetrics.swift Tests/LoyaltyBaseTests/BarcodeMetricsTests.swift
git commit -m "Compute Code 128 module width from the card number."
```

---

### Task 4: Print eligibility and delete prompt

**Files:**
- Create: `Sources/LoyaltyBaseCore/PrintEligibility.swift`
- Test: `Tests/LoyaltyBaseTests/PrintEligibilityTests.swift`

**Interfaces:**
- Consumes: `barcodeMetrics(displayNumber:)`
- Produces:
  - `public struct PrintCandidate` with `programName`, `memberName`, `imageAvailable`, `displayNumber`
  - `public struct PrintBlock` with `programName`, `memberName`, `imageMissing`, `barcodeTooLong`
  - `public func printBlocks(_ cards: [PrintCandidate]) -> [PrintBlock]`
  - `public func isPrintEligible(_ cards: [PrintCandidate]) -> Bool`
  - `public func deleteConfirmation(programNames: [String]) -> String`

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import LoyaltyBaseCore

final class PrintEligibilityTests: XCTestCase {
    func testReadablePrintableCardIsEligible() {
        let cards = [PrintCandidate(programName: "Northwind", memberName: "Alex", imageAvailable: true, displayNumber: "1234")]
        XCTAssertTrue(isPrintEligible(cards))
        XCTAssertEqual(printBlocks(cards), [])
    }

    func testMissingImageAndLongNumber() {
        let missing = PrintCandidate(programName: "Harbor", memberName: "Mia", imageAvailable: false, displayNumber: "1234")
        let long = PrintCandidate(programName: "Harbor", memberName: "Alex", imageAvailable: true, displayNumber: String(repeating: "9", count: 27))
        XCTAssertFalse(isPrintEligible([missing]))
        XCTAssertFalse(isPrintEligible([long]))
        XCTAssertEqual(printBlocks([missing, long]), [
            PrintBlock(programName: "Harbor", memberName: "Mia", imageMissing: true, barcodeTooLong: false),
            PrintBlock(programName: "Harbor", memberName: "Alex", imageMissing: false, barcodeTooLong: true)
        ])
        XCTAssertFalse(isPrintEligible([
            PrintCandidate(programName: "Ok", memberName: "Alex", imageAvailable: true, displayNumber: "1"),
            long
        ]))
    }

    func testEmptySelectionIsNotEligible() {
        XCTAssertFalse(isPrintEligible([]))
    }

    func testBothFailuresOnOneCard() {
        let card = PrintCandidate(programName: "P", memberName: "M", imageAvailable: false, displayNumber: String(repeating: "9", count: 27))
        XCTAssertEqual(printBlocks([card]), [PrintBlock(programName: "P", memberName: "M", imageMissing: true, barcodeTooLong: true)])
    }

    func testDeleteConfirmation() {
        XCTAssertEqual(deleteConfirmation(programNames: ["Northwind Market"]), "Delete Northwind Market?")
        XCTAssertEqual(deleteConfirmation(programNames: ["A", "B"]), "Delete 2 cards?")
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter PrintEligibilityTests`
Expected: compile failure, `PrintCandidate` is not found.

- [ ] **Step 3: Write minimal implementation**

```swift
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
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter PrintEligibilityTests`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add Sources/LoyaltyBaseCore/PrintEligibility.swift Tests/LoyaltyBaseTests/PrintEligibilityTests.swift
git commit -m "Decide when a selection can print or be deleted."
```

---

### Task 5: Print layout

**Files:**
- Create: `Sources/LoyaltyBaseCore/PrintLayout.swift`
- Test: `Tests/LoyaltyBaseTests/PrintLayoutTests.swift`

**Interfaces:**
- Consumes: `points(fromMillimetres:)`
- Produces:
  - `public struct PageMillimetres` with `width` and `height`
  - `public struct MillimetreRect` with `x`, `y`, `width`, `height` (origin top-left of the imageable area, y downward)
  - `public struct MillimetreSegment` with `x1`, `y1`, `x2`, `y2`
  - `public struct PlacedCard` with `rect` and `cropMarks: [MillimetreSegment]` (8 segments)
  - `public struct PrintPage` with `cards: [PlacedCard]`
  - `public enum PrintLayoutResult` of `.pages([PrintPage])` or `.paperTooSmall`
  - `public func layoutCards(count: Int, page: PageMillimetres) -> PrintLayoutResult`
  - `public func paperRect(_ rect: MillimetreRect, imageableMinX: Double, imageableMaxY: Double) -> (x: Double, y: Double, width: Double, height: Double)` in points, y upward

Page rule: column capacity is `0` when `width < 85.60`, otherwise `floor((width + 12) / (85.60 + 12))`. Row capacity uses `53.98` the same way. A page whose card count is below the column capacity uses that smaller column count, so one card is a 1 by 1 grid and its center is the imageable center. A page with at least as many cards as the column capacity uses the full column capacity, and a short last row stays on the left. The bounding box of that grid is centered in the imageable rectangle. Crop marks are 4 mm long, start 1.5 mm outside the card, and run further outward. They do not touch the card.

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import LoyaltyBaseCore

final class PrintLayoutTests: XCTestCase {
    private let a4 = PageMillimetres(width: 210, height: 297)
    private let letter = PageMillimetres(width: 215.9, height: 279.4)
    private let a4Landscape = PageMillimetres(width: 297, height: 210)

    private func center(of rect: MillimetreRect) -> (Double, Double) {
        (rect.x + rect.width / 2, rect.y + rect.height / 2)
    }

    func testOneCardIsCenteredOnA4() {
        guard case let .pages(pages) = layoutCards(count: 1, page: a4) else {
            return XCTFail("expected pages")
        }
        XCTAssertEqual(pages.count, 1)
        XCTAssertEqual(pages[0].cards.count, 1)
        let card = pages[0].cards[0].rect
        XCTAssertEqual(card.width, 85.60, accuracy: 0.0001)
        XCTAssertEqual(card.height, 53.98, accuracy: 0.0001)
        let cardCenter = center(of: card)
        XCTAssertEqual(points(fromMillimetres: cardCenter.0), points(fromMillimetres: 105), accuracy: 0.001)
        XCTAssertEqual(points(fromMillimetres: cardCenter.1), points(fromMillimetres: 148.5), accuracy: 0.001)
    }

    func testThreeCardsLeaveTheLastOnTheLeft() {
        guard case let .pages(pages) = layoutCards(count: 3, page: a4) else {
            return XCTFail("expected pages")
        }
        XCTAssertEqual(pages.count, 1)
        let cards = pages[0].cards
        XCTAssertEqual(cards.count, 3)
        XCTAssertEqual(cards[2].rect.x, cards[0].rect.x, accuracy: 0.0001)
        XCTAssertLessThan(cards[0].rect.x, cards[1].rect.x)
        XCTAssertEqual(cards[2].rect.y, cards[0].rect.y + 53.98 + 12, accuracy: 0.0001)
    }

    func testEightCardsFillA4AndLetter() {
        guard case let .pages(a4Pages) = layoutCards(count: 8, page: a4) else {
            return XCTFail("expected pages")
        }
        XCTAssertEqual(a4Pages.count, 1)
        XCTAssertEqual(a4Pages[0].cards.count, 8)
        guard case let .pages(letterPages) = layoutCards(count: 8, page: letter) else {
            return XCTFail("expected pages")
        }
        XCTAssertEqual(letterPages.count, 1)
        XCTAssertEqual(letterPages[0].cards.count, 8)
    }

    func testNinthCardIsCenteredOnTheNextPage() {
        guard case let .pages(pages) = layoutCards(count: 9, page: a4) else {
            return XCTFail("expected pages")
        }
        XCTAssertEqual(pages[0].cards.count, 8)
        XCTAssertEqual(pages[1].cards.count, 1)
        let card = pages[1].cards[0].rect
        let cardCenter = center(of: card)
        XCTAssertEqual(points(fromMillimetres: cardCenter.0), points(fromMillimetres: 105), accuracy: 0.001)
        XCTAssertEqual(points(fromMillimetres: cardCenter.1), points(fromMillimetres: 148.5), accuracy: 0.001)
    }

    func testA4LandscapeHoldsNine() {
        guard case let .pages(pages) = layoutCards(count: 9, page: a4Landscape) else {
            return XCTFail("expected pages")
        }
        XCTAssertEqual(pages.count, 1)
        XCTAssertEqual(pages[0].cards.count, 9)
        let xs = Set(pages[0].cards.map { $0.rect.x })
        XCTAssertEqual(xs.count, 3)
    }

    func testNarrowPaperRefuses() {
        XCTAssertEqual(layoutCards(count: 1, page: PageMillimetres(width: 80, height: 297)), .paperTooSmall)
    }

    func testCropMarksSitOutsideTheCard() {
        guard case let .pages(pages) = layoutCards(count: 1, page: a4) else {
            return XCTFail("expected pages")
        }
        let placed = pages[0].cards[0]
        XCTAssertEqual(placed.cropMarks.count, 8)
        for mark in placed.cropMarks {
            let length = hypot(mark.x2 - mark.x1, mark.y2 - mark.y1)
            XCTAssertEqual(length, 4, accuracy: 0.0001)
            XCTAssertFalse(placed.rect.intersects(segment: mark))
        }
        let topLeft = placed.cropMarks[0]
        XCTAssertEqual(topLeft.x1, placed.rect.x - 5.5, accuracy: 0.0001)
        XCTAssertEqual(topLeft.x2, placed.rect.x - 1.5, accuracy: 0.0001)
        XCTAssertEqual(topLeft.y1, placed.rect.y, accuracy: 0.0001)
    }

    func testNeighborMarksDoNotMeet() {
        guard case let .pages(pages) = layoutCards(count: 2, page: a4) else {
            return XCTFail("expected pages")
        }
        let left = pages[0].cards[0]
        let right = pages[0].cards[1]
        for a in left.cropMarks {
            for b in right.cropMarks {
                XCTAssertFalse(a.intersects(b))
            }
        }
    }

    func testPaperRectMapsTheTopLeftDownFromImageableMaxY() {
        let rect = MillimetreRect(x: 0, y: 0, width: 85.60, height: 53.98)
        let paper = paperRect(rect, imageableMinX: 10, imageableMaxY: 400)
        XCTAssertEqual(paper.x, 10, accuracy: 0.001)
        XCTAssertEqual(paper.width, points(fromMillimetres: 85.60), accuracy: 0.001)
        XCTAssertEqual(paper.height, points(fromMillimetres: 53.98), accuracy: 0.001)
        XCTAssertEqual(paper.y + paper.height, 400, accuracy: 0.001)
    }
}

private extension MillimetreRect {
    func intersects(segment: MillimetreSegment) -> Bool {
        let horizontal = segment.y1 == segment.y2
        if horizontal {
            let y = segment.y1
            let minX = min(segment.x1, segment.x2)
            let maxX = max(segment.x1, segment.x2)
            return y >= self.y && y <= self.y + height && maxX >= x && minX <= x + width
        }
        let x = segment.x1
        let minY = min(segment.y1, segment.y2)
        let maxY = max(segment.y1, segment.y2)
        return x >= self.x && x <= self.x + width && maxY >= y && minY <= y + height
    }
}

private extension MillimetreSegment {
    func intersects(_ other: MillimetreSegment) -> Bool {
        let a = CGRect(x: min(x1, x2), y: min(y1, y2), width: abs(x2 - x1), height: abs(y2 - y1))
        let b = CGRect(x: min(other.x1, other.x2), y: min(other.y1, other.y2), width: abs(other.x2 - other.x1), height: abs(other.y2 - other.y1))
        return a.insetBy(dx: -0.0001, dy: -0.0001).intersects(b)
    }
}
```

Add `import CoreGraphics` to that test file. The segment intersection helper treats a shared endpoint as a hit. Marks that do not meet stay more than 0.0001 mm apart, so the inset check passes only when they actually cross or touch.

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter PrintLayoutTests`
Expected: compile failure, `layoutCards` is not found.

- [ ] **Step 3: Write minimal implementation**

`Sources/LoyaltyBaseCore/PrintLayout.swift`:

```swift
import CoreGraphics
import Foundation

public struct PageMillimetres: Equatable, Sendable {
    public var width: Double
    public var height: Double
    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

public struct MillimetreRect: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct MillimetreSegment: Equatable, Sendable {
    public var x1: Double
    public var y1: Double
    public var x2: Double
    public var y2: Double
    public init(x1: Double, y1: Double, x2: Double, y2: Double) {
        self.x1 = x1
        self.y1 = y1
        self.x2 = x2
        self.y2 = y2
    }
}

public struct PlacedCard: Equatable, Sendable {
    public var rect: MillimetreRect
    public var cropMarks: [MillimetreSegment]
    public init(rect: MillimetreRect, cropMarks: [MillimetreSegment]) {
        self.rect = rect
        self.cropMarks = cropMarks
    }
}

public struct PrintPage: Equatable, Sendable {
    public var cards: [PlacedCard]
    public init(cards: [PlacedCard]) {
        self.cards = cards
    }
}

public enum PrintLayoutResult: Equatable, Sendable {
    case pages([PrintPage])
    case paperTooSmall
}

private let cardWidth = 85.60
private let cardHeight = 53.98
private let gutter = 12.0

public func layoutCards(count: Int, page: PageMillimetres) -> PrintLayoutResult {
    let capacityColumns = page.width < cardWidth ? 0 : Int(floor((page.width + gutter) / (cardWidth + gutter)))
    let capacityRows = page.height < cardHeight ? 0 : Int(floor((page.height + gutter) / (cardHeight + gutter)))
    guard count > 0, capacityColumns > 0, capacityRows > 0 else { return .paperTooSmall }

    let perPage = capacityColumns * capacityRows
    var pages: [PrintPage] = []
    var remaining = count
    while remaining > 0 {
        let pageCount = min(remaining, perPage)
        let columns = pageCount < capacityColumns ? pageCount : capacityColumns
        let rows = Int(ceil(Double(pageCount) / Double(columns)))
        let gridWidth = Double(columns) * cardWidth + Double(columns - 1) * gutter
        let gridHeight = Double(rows) * cardHeight + Double(rows - 1) * gutter
        let originX = (page.width - gridWidth) / 2
        let originY = (page.height - gridHeight) / 2
        var cards: [PlacedCard] = []
        for index in 0..<pageCount {
            let column = index % columns
            let row = index / columns
            let rect = MillimetreRect(
                x: originX + Double(column) * (cardWidth + gutter),
                y: originY + Double(row) * (cardHeight + gutter),
                width: cardWidth,
                height: cardHeight
            )
            cards.append(PlacedCard(rect: rect, cropMarks: cropMarks(around: rect)))
        }
        pages.append(PrintPage(cards: cards))
        remaining -= pageCount
    }
    return .pages(pages)
}

private func cropMarks(around rect: MillimetreRect) -> [MillimetreSegment] {
    let left = rect.x
    let right = rect.x + rect.width
    let top = rect.y
    let bottom = rect.y + rect.height
    return [
        MillimetreSegment(x1: left - 5.5, y1: top, x2: left - 1.5, y2: top),
        MillimetreSegment(x1: left, y1: top - 5.5, x2: left, y2: top - 1.5),
        MillimetreSegment(x1: right + 1.5, y1: top, x2: right + 5.5, y2: top),
        MillimetreSegment(x1: right, y1: top - 5.5, x2: right, y2: top - 1.5),
        MillimetreSegment(x1: left - 5.5, y1: bottom, x2: left - 1.5, y2: bottom),
        MillimetreSegment(x1: left, y1: bottom + 1.5, x2: left, y2: bottom + 5.5),
        MillimetreSegment(x1: right + 1.5, y1: bottom, x2: right + 5.5, y2: bottom),
        MillimetreSegment(x1: right, y1: bottom + 1.5, x2: right, y2: bottom + 5.5)
    ]
}

public func paperRect(_ rect: MillimetreRect, imageableMinX: Double, imageableMaxY: Double) -> (x: Double, y: Double, width: Double, height: Double) {
    let width = points(fromMillimetres: rect.width)
    let height = points(fromMillimetres: rect.height)
    let x = imageableMinX + points(fromMillimetres: rect.x)
    let y = imageableMaxY - points(fromMillimetres: rect.y) - height
    return (x, y, width, height)
}
```

The first crop mark must stay the top-left horizontal segment, because the test reads `cropMarks[0]`.

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter PrintLayoutTests`
Expected: PASS. If the neighbor-mark helper reports a touch, check that opposing marks stay 1 mm apart inside the 12 mm gutter before changing the mark geometry.

- [ ] **Step 5: Commit**

```bash
git add Sources/LoyaltyBaseCore/PrintLayout.swift Tests/LoyaltyBaseTests/PrintLayoutTests.swift
git commit -m "Lay out loyalty cards at true size on a page."
```

---

### Task 6: Card renderer

**Files:**
- Create: `Sources/LoyaltyBaseCore/CardText.swift`
- Create: `Sources/LoyaltyBaseCore/CardRenderer.swift`
- Test: `Tests/LoyaltyBaseTests/CardRendererTests.swift`

**Interfaces:**
- Consumes: `barcodeMetrics(displayNumber:)`, `barcodePayload(displayNumber:)`
- Produces:
  - `public func fittedMemberName(_ name: String, width: (String) -> Double, limit: Double) -> String`
  - `public struct CardFace` with `image: CGImage`, `memberName: String`, `expiryDisplay: String?`, `displayNumber: String`. No note field.
  - `public func renderCard(_ face: CardFace, pixelsPerMillimetre: Double) -> CGImage`

`CardFace` has no `note` property. The renderer calls `fittedMemberName`. With an expiry, the name width limit is `85.60 - 4 - 4 - expiryWidth - 8`. Without an expiry, the limit is `85.60 - 8`. The bitmap is RGBA8. Draw in the Core Graphics y-up coordinate system. The test helper flips a copy so `y = 0` is the top of the card before it reads a pixel.

- [ ] **Step 1: Write the failing test**

```swift
import CoreGraphics
import XCTest
@testable import LoyaltyBaseCore

final class CardRendererTests: XCTestCase {
    func testNameTruncatesToTheLimit() {
        let width: (String) -> Double = { Double($0.count) }
        XCTAssertEqual(fittedMemberName("Alex", width: width, limit: 10), "Alex")
        let fitted = fittedMemberName(String(repeating: "N", count: 40), width: width, limit: 10)
        XCTAssertLessThanOrEqual(width(fitted), 10)
        XCTAssertTrue(fitted.hasSuffix("…"))
    }

    func testBarcodeBandAndQuietZone() {
        let face = CardFace(
            image: solidImage(width: 20, height: 20, red: 0, green: 0, blue: 0),
            memberName: "Alex Lind",
            expiryDisplay: "08/2028",
            displayNumber: "4539 2218 0041"
        )
        let image = renderCard(face, pixelsPerMillimetre: 8)
        XCTAssertEqual(image.width, Int((85.60 * 8).rounded()))
        XCTAssertEqual(image.height, Int((53.98 * 8).rounded()))
        let quiet = pixelFromTop(image, x: 8, y: Int((43.48 * 8).rounded()))
        XCTAssertGreaterThan(quiet.0, 250)
        XCTAssertGreaterThan(quiet.1, 250)
        XCTAssertGreaterThan(quiet.2, 250)

        let y = Int((43.48 * 8).rounded())
        let start = Int((Double(image.width) * 0.3).rounded())
        let end = Int((Double(image.width) * 0.7).rounded())
        var foundBlack = false
        for x in start..<end {
            let pixel = pixelFromTop(image, x: x, y: y)
            if pixel.0 < 30 && pixel.1 < 30 && pixel.2 < 30 {
                foundBlack = true
                break
            }
        }
        XCTAssertTrue(foundBlack)
    }
}

private func solidImage(width: Int, height: Int, red: UInt8, green: UInt8, blue: UInt8) -> CGImage {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(red: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()!
}

private func pixelFromTop(_ image: CGImage, x: Int, y: Int) -> (UInt8, UInt8, UInt8, UInt8) {
    let width = image.width
    let height = image.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let context = CGContext(
        data: &bytes,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: 1, y: -1)
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let offset = y * width * 4 + x * 4
    return (bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3])
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter CardRendererTests`
Expected: compile failure, `fittedMemberName` is not found.

- [ ] **Step 3: Write minimal implementation**

`Sources/LoyaltyBaseCore/CardText.swift`:

```swift
public func fittedMemberName(_ name: String, width: (String) -> Double, limit: Double) -> String {
    if width(name) <= limit { return name }
    let ellipsis = "…"
    var count = name.count
    while count > 0 {
        let candidate = String(name.prefix(count)) + ellipsis
        if width(candidate) <= limit { return candidate }
        count -= 1
    }
    return ellipsis
}
```

`Sources/LoyaltyBaseCore/CardRenderer.swift`:

```swift
import CoreGraphics
import CoreImage
import CoreText
import Foundation

public struct CardFace {
    public var image: CGImage
    public var memberName: String
    public var expiryDisplay: String?
    public var displayNumber: String

    public init(image: CGImage, memberName: String, expiryDisplay: String?, displayNumber: String) {
        self.image = image
        self.memberName = memberName
        self.expiryDisplay = expiryDisplay
        self.displayNumber = displayNumber
    }
}

public func renderCard(_ face: CardFace, pixelsPerMillimetre: Double) -> CGImage {
    let width = Int((85.60 * pixelsPerMillimetre).rounded())
    let height = Int((53.98 * pixelsPerMillimetre).rounded())
    let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    drawCard(face, in: CGRect(x: 0, y: 0, width: width, height: height), context: context)
    return context.makeImage()!
}

public func drawCard(_ face: CardFace, in rect: CGRect, context: CGContext) {
    let scaleX = rect.width / 85.60
    let scaleY = rect.height / 53.98
    func dx(_ mm: Double) -> CGFloat { CGFloat(mm) * scaleX }
    func dy(_ mm: Double) -> CGFloat { CGFloat(mm) * scaleY }

    context.saveGState()
    context.clip(to: rect)
    let source = CGSize(width: face.image.width, height: face.image.height)
    let fill = max(rect.width / source.width, rect.height / source.height)
    let drawSize = CGSize(width: source.width * fill, height: source.height * fill)
    context.interpolationQuality = .high
    context.draw(face.image, in: CGRect(x: rect.midX - drawSize.width / 2, y: rect.midY - drawSize.height / 2, width: drawSize.width, height: drawSize.height))
    context.restoreGState()

    let bandHeight = dy(18)
    let bandTop = rect.minY + bandHeight
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: bandHeight))

    let metrics = barcodeMetrics(displayNumber: face.displayNumber)
    let payload = metrics.payload
    if !payload.isEmpty {
        let quietMM = 10 * 85.60 / Double(metrics.moduleCount)
        let barsHeight = dy(12)
        let barsMaxY = bandTop - dy(1.5)
        let barRect = CGRect(x: rect.minX + dx(quietMM), y: barsMaxY - barsHeight, width: rect.width - dx(quietMM) * 2, height: barsHeight)
        if let barcode = code128(payload, pixelHeight: max(1, Int(barsHeight.rounded()))) {
            context.saveGState()
            context.interpolationQuality = .none
            context.draw(barcode, in: barRect)
            context.restoreGState()
        }
    }

    drawScrim(in: context, rect: CGRect(x: rect.minX, y: bandTop, width: rect.width, height: dy(12)))
    let baseline = bandTop + dy(4)
    drawIdentity(face, cardRect: rect, baseline: baseline, scaleX: scaleX, scaleY: scaleY, context: context)
    drawDisplayNumber(face.displayNumber, in: CGRect(x: rect.minX + dx(4), y: rect.minY, width: rect.width - dx(8), height: dy(4.5)), context: context, scaleY: scaleY)
}

private func code128(_ payload: String, pixelHeight: Int) -> CGImage? {
    guard let data = payload.data(using: .ascii),
          let filter = CIFilter(name: "CICode128BarcodeGenerator") else { return nil }
    filter.setValue(data, forKey: "inputMessage")
    filter.setValue(0, forKey: "inputQuietSpace")
    filter.setValue(Float(pixelHeight), forKey: "inputBarcodeHeight")
    guard let output = filter.outputImage else { return nil }
    return CIContext().createCGImage(output, from: output.extent)
}

private func drawScrim(in context: CGContext, rect: CGRect) {
    let colors = [CGColor(gray: 0, alpha: 0.55), CGColor(gray: 0, alpha: 0)] as CFArray
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
    context.drawLinearGradient(gradient, start: CGPoint(x: rect.midX, y: rect.minY), end: CGPoint(x: rect.midX, y: rect.maxY), options: [])
}

private func drawIdentity(_ face: CardFace, cardRect: CGRect, baseline: CGFloat, scaleX: CGFloat, scaleY: CGFloat, context: CGContext) {
    let expiryWidthMM: Double
    if let expiry = face.expiryDisplay {
        expiryWidthMM = textWidth(expiry, capHeightMM: 2.6, weight: .regular, scaleY: scaleY)
    } else {
        expiryWidthMM = 0
    }
    let limit = face.expiryDisplay == nil ? 85.60 - 8 : 85.60 - 4 - 4 - expiryWidthMM - 8
    let name = fittedMemberName(face.memberName, width: { textWidth($0, capHeightMM: 3.2, weight: .semibold, scaleY: scaleY) }, limit: limit)
    drawLine(name, x: cardRect.minX + 4 * scaleX, baseline: baseline, capHeightMM: 3.2, weight: .semibold, color: CGColor(gray: 1, alpha: 1), scaleY: scaleY, context: context)
    if let expiry = face.expiryDisplay {
        let width = textWidth(expiry, capHeightMM: 2.6, weight: .regular, scaleY: scaleY) * Double(scaleX)
        drawLine(expiry, x: cardRect.maxX - 4 * scaleX - CGFloat(width), baseline: baseline, capHeightMM: 2.6, weight: .regular, color: CGColor(gray: 1, alpha: 1), scaleY: scaleY, context: context)
    }
}

private func drawDisplayNumber(_ number: String, in rect: CGRect, context: CGContext, scaleY: CGFloat) {
    var cap = 2.4
    var width = textWidth(number, capHeightMM: cap, weight: .regular, monospaced: true, scaleY: scaleY)
    if width > 77.60 && width > 0 {
        cap *= 77.60 / width
        width = 77.60
    }
    let pixelWidth = CGFloat(width) * scaleY
    drawLine(number, x: rect.midX - pixelWidth / 2, baseline: rect.midY - CGFloat(cap) * scaleY / 2, capHeightMM: cap, weight: .regular, color: CGColor(gray: 0, alpha: 1), monospaced: true, scaleY: scaleY, context: context)
}

private enum TextWeight { case regular, semibold }

private func font(capHeightMM: Double, weight: TextWeight, monospaced: Bool, scaleY: CGFloat) -> CTFont {
    let size = CGFloat(capHeightMM) * scaleY / 0.7
    let name: CFString
    if monospaced { name = "Menlo" as CFString }
    else if weight == .semibold { name = "Helvetica-Bold" as CFString }
    else { name = "Helvetica" as CFString }
    return CTFontCreateWithName(name, size, nil)
}

private func textWidth(_ string: String, capHeightMM: Double, weight: TextWeight, monospaced: Bool = false, scaleY: CGFloat) -> Double {
    let attributes: [NSAttributedString.Key: Any] = [.font: font(capHeightMM: capHeightMM, weight: weight, monospaced: monospaced, scaleY: scaleY)]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
    return Double(CTLineGetTypographicBounds(line, nil, nil, nil)) / Double(scaleY)
}

private func drawLine(_ string: String, x: CGFloat, baseline: CGFloat, capHeightMM: Double, weight: TextWeight, color: CGColor, monospaced: Bool = false, scaleY: CGFloat, context: CGContext) {
    let attributes: [NSAttributedString.Key: Any] = [
        .font: font(capHeightMM: capHeightMM, weight: weight, monospaced: monospaced, scaleY: scaleY),
        .foregroundColor: color
    ]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
    context.textPosition = CGPoint(x: x, y: baseline)
    CTLineDraw(line, context)
}
```

`drawCard` is public so the print view can draw into a print context later. `CardFace` still has no note field. The font size uses cap height times `scaleY / 0.7` as a Helvetica cap-height approximation. The barcode rect is inset by the 10-module quiet zone, and the white band supplies that zone.

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter CardRendererTests`
Expected: PASS. A black quiet-zone pixel means the white band or the quiet inset is missing. No black pixel in the middle means the barcode was not drawn.

- [ ] **Step 5: Commit**

```bash
git add Sources/LoyaltyBaseCore/CardText.swift Sources/LoyaltyBaseCore/CardRenderer.swift Tests/LoyaltyBaseTests/CardRendererTests.swift
git commit -m "Draw a loyalty card with a Code 128 band."
```

---

### Task 7: Image search parsing

**Files:**
- Create: `Sources/LoyaltyBaseCore/ImageSearch.swift`
- Create: `Tests/LoyaltyBaseTests/Fixtures/brave-success.json`
- Create: `Tests/LoyaltyBaseTests/Fixtures/brave-strict.json`
- Test: `Tests/LoyaltyBaseTests/ImageSearchTests.swift`

**Interfaces:**
- Consumes: `Copy` strings
- Produces:
  - `public struct ImageSearchResult` with `title: String` and `imageURL: URL`
  - `public struct ImageSearchRequest` with `url: URL`, `token: String`, `timeout: TimeInterval` (20)
  - `public func makeImageSearchRequest(programName: String, token: String) -> ImageSearchRequest`
  - `public enum ImageSearchInterpretation` of `.success(results:message:)` and `.failure(message:)`
  - `public func interpretImageSearch(status: Int, body: Data) -> ImageSearchInterpretation`
  - `public struct PreparedImage` with `data: Data` and `fileExtension: String`
  - `public func prepareImage(_ data: Data) -> PreparedImage?`
  - User-Agent constant `braveUserAgent` equal to `Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15`

- [ ] **Step 1: Write the failing test**

Save this as `Tests/LoyaltyBaseTests/Fixtures/brave-success.json`:

```json
{
  "query": { "original": "Northwind Market loyalty card", "show_strict_warning": false },
  "results": [
    { "title": "Northwind card", "properties": { "url": "https://example.com/card.jpg" } },
    { "title": "Missing", "properties": {} }
  ]
}
```

Save this as `Tests/LoyaltyBaseTests/Fixtures/brave-strict.json`:

```json
{
  "query": { "show_strict_warning": true },
  "results": []
}
```

`Tests/LoyaltyBaseTests/ImageSearchTests.swift`:

```swift
import XCTest
@testable import LoyaltyBaseCore

final class ImageSearchTests: XCTestCase {
    func testRequestShape() {
        let request = makeImageSearchRequest(programName: "Northwind Market", token: "secret")
        XCTAssertEqual(request.token, "secret")
        XCTAssertEqual(request.timeout, 20)
        XCTAssertEqual(request.url.host, "api.search.brave.com")
        XCTAssertEqual(request.url.path, "/res/v1/images/search")
        let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(items.first { $0.name == "q" }?.value, "Northwind Market loyalty card")
        XCTAssertEqual(items.first { $0.name == "count" }?.value, "12")
        XCTAssertEqual(items.first { $0.name == "country" }?.value, "ALL")
        XCTAssertEqual(items.first { $0.name == "safesearch" }?.value, "strict")
        XCTAssertNil(items.first { $0.name == "search_lang" })
        XCTAssertEqual(braveUserAgent, "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15")
    }

    func testFixtureOmitsResultsWithoutAURL() throws {
        let body = try Data(contentsOf: fixture("brave-success.json"))
        guard case let .success(results, message) = interpretImageSearch(status: 200, body: body) else {
            return XCTFail("expected success")
        }
        XCTAssertEqual(results.map(\.imageURL.absoluteString), ["https://example.com/card.jpg"])
        XCTAssertNil(message)
    }

    func testStrictWarningFixture() throws {
        let body = try Data(contentsOf: fixture("brave-strict.json"))
        guard case let .success(results, message) = interpretImageSearch(status: 200, body: body) else {
            return XCTFail("expected success")
        }
        XCTAssertTrue(results.isEmpty)
        XCTAssertEqual(message, "No card images found. Strict safe search hid results for this search.")
    }

    func testEmptyWithoutWarningAndHTTPFailure() {
        let empty = #"{"query":{"show_strict_warning":false},"results":[]}"#.data(using: .utf8)!
        guard case let .success(_, message) = interpretImageSearch(status: 200, body: empty) else {
            return XCTFail("expected success")
        }
        XCTAssertEqual(message, "No card images found. Change the program name and search again.")
        guard case let .failure(failed) = interpretImageSearch(status: 500, body: Data()) else {
            return XCTFail("expected failure")
        }
        XCTAssertEqual(failed, "The image search failed. Check the connection and try again.")
    }

    func testPreparePNGAndRejectGarbage() throws {
        let prepared = try XCTUnwrap(prepareImage(pngBytes()))
        XCTAssertEqual(prepared.fileExtension, "png")
        XCTAssertNil(prepareImage(Data("nope".utf8)))
    }

    private func fixture(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appending(path: "Fixtures")
            .appending(path: name)
    }

    private func pngBytes() -> Data {
        let image = solidPNG()
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    private func solidPNG() -> CGImage {
        let context = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        return context.makeImage()!
    }
}
```

Add `import CoreGraphics` and `import ImageIO`. SwiftPM does not copy loose test files unless they are resources. In `Package.swift`, set the test target resources so the JSON files are available, and load them with `Bundle.module` instead of `#filePath` if `#filePath` is not reliable. Prefer `Bundle.module` after declaring:

```swift
.testTarget(
    name: "LoyaltyBaseTests",
    dependencies: ["LoyaltyBaseCore"],
    resources: [.process("Fixtures")]
)
```

Change `fixture(_:)` to `Bundle.module.url(forResource:withExtension:subdirectory:)`. For `.process("Fixtures")`, the resource URL is `Bundle.module.url(forResource: "brave-success", withExtension: "json", subdirectory: "Fixtures")` or without subdirectory if the process flattens it. Assert the URL is non-nil and fix the lookup from the built resource layout. Do not skip the fixture test.

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter ImageSearchTests`
Expected: compile failure, `makeImageSearchRequest` is not found.

- [ ] **Step 3: Write minimal implementation**

`makeImageSearchRequest` builds the URL with `URLComponents` and query items `q`, `count` = `12`, `country` = `ALL`, `safesearch` = `strict`. The `q` value is the trimmed program name plus ` loyalty card`. `URLComponents` percent-encodes it. `interpretImageSearch` decodes JSON. A status other than 200, or a body that is not the expected object, returns `.failure(message: Copy.searchFailed)`. On 200, keep results that have a non-empty `properties.url`, in order, at most 12. If that list is empty and `query.show_strict_warning` is true, the message is `Copy.safeSearchHid`. If it is empty otherwise, the message is `Copy.noImages`. If it is not empty, the message is nil and the warning flag is ignored.

`prepareImage` uses `CGImageSourceCreateWithData`. Return nil when that fails. Keep original bytes for `public.jpeg` (`.jpg`), `public.png` (`.png`), `com.compuserve.gif` (`.gif`), `public.tiff` (`.tif`), and `public.heic` (`.heic`). Any other decodable type is re-encoded as PNG through `CGImageDestination` and returned with extension `png`. A multi-frame image uses the image at index 0.

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter ImageSearchTests`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add Package.swift Sources/LoyaltyBaseCore/ImageSearch.swift Tests/LoyaltyBaseTests/ImageSearchTests.swift Tests/LoyaltyBaseTests/Fixtures
git commit -m "Parse Brave image search results into stored images."
```

---

### Task 8: Editor model

**Files:**
- Create: `Sources/LoyaltyBaseCore/EditorModel.swift`
- Test: `Tests/LoyaltyBaseTests/EditorModelTests.swift`

**Interfaces:**
- Consumes: `CardDraft`, `validate`, `ImageSearchInterpretation`, `ImageSearchResult`, `PreparedImage`, `Copy.tokenMissing`
- Produces:
  - `public struct EditorModel` with `draft`, `chosen: PreparedImage?`, `slots`, `searchMessage: String?`, `validationMessage: String?`, `canSave: Bool`
  - `public mutating func beginSearch(token: String) -> ImageSearchRequest?`
  - `public mutating func apply(_ interpretation: ImageSearchInterpretation)`
  - `public mutating func noteDownload(url: URL, prepared: PreparedImage?)`
  - `public mutating func choose(url: URL)`

`beginSearch` with a blank token sets `searchMessage` to `Copy.tokenMissing` and returns nil. It does not clear `slots` or `chosen`. `apply(.failure)` sets the search message and leaves `slots` and `chosen` alone. `apply(.success)` replaces `slots` and the search message, and leaves `chosen` alone. `noteDownload` records a prepared image or `failed = true` on the matching slot. `choose` sets `chosen` only when that slot has a prepared image. `canSave` is true only when `validate(draft:hasImage: chosen != nil).isValid`. `validationMessage` is that validation message.

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import LoyaltyBaseCore

final class EditorModelTests: XCTestCase {
    private func model() -> EditorModel {
        var model = EditorModel()
        model.draft = CardDraft(programName: "Northwind", memberName: "Alex", cardNumber: "1234", expiryMonth: nil, expiryYear: nil, note: "")
        return model
    }

    func testBlankTokenDoesNotClearTheGrid() {
        var model = model()
        model.slots = [DownloadSlot(result: ImageSearchResult(title: "Card", imageURL: URL(string: "https://example.com/a.jpg")!), prepared: nil, failed: false)]
        XCTAssertNil(model.beginSearch(token: "  "))
        XCTAssertEqual(model.searchMessage, "Add a Brave Search API token in Settings to search for card images.")
        XCTAssertEqual(model.slots.count, 1)
    }

    func testFailureKeepsTheGridAndSuccessReplacesIt() {
        var model = model()
        let first = ImageSearchResult(title: "One", imageURL: URL(string: "https://example.com/one.jpg")!)
        model.apply(.success(results: [first], message: nil))
        model.apply(.failure(message: "The image search failed. Check the connection and try again."))
        XCTAssertEqual(model.slots.map(\.result.title), ["One"])
        XCTAssertEqual(model.searchMessage, "The image search failed. Check the connection and try again.")
        let second = ImageSearchResult(title: "Two", imageURL: URL(string: "https://example.com/two.jpg")!)
        model.apply(.success(results: [second], message: nil))
        XCTAssertEqual(model.slots.map(\.result.title), ["Two"])
    }

    func testChooseRequiresADecodedImage() {
        var model = model()
        let url = URL(string: "https://example.com/two.jpg")!
        model.apply(.success(results: [ImageSearchResult(title: "Two", imageURL: url)], message: nil))
        model.choose(url: url)
        XCTAssertNil(model.chosen)
        XCTAssertFalse(model.canSave)
        let prepared = PreparedImage(data: Data([1, 2, 3]), fileExtension: "jpg")
        model.noteDownload(url: url, prepared: prepared)
        model.choose(url: url)
        XCTAssertEqual(model.chosen, prepared)
        XCTAssertTrue(model.canSave)
        XCTAssertNil(model.validationMessage)
    }

    func testDownloadFailureCannotBeChosen() {
        var model = model()
        let url = URL(string: "https://example.com/two.jpg")!
        model.apply(.success(results: [ImageSearchResult(title: "Two", imageURL: url)], message: nil))
        model.noteDownload(url: url, prepared: nil)
        XCTAssertTrue(model.slots[0].failed)
        model.choose(url: url)
        XCTAssertNil(model.chosen)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter EditorModelTests`
Expected: compile failure, `EditorModel` is not found.

- [ ] **Step 3: Write minimal implementation**

Implement `DownloadSlot` as a public struct with `result`, `prepared`, and `failed`, equatable. `EditorModel()` starts from an empty draft (`""` fields, nil expiry) and nil chosen. `beginSearch` trims the token. A non-empty token returns `makeImageSearchRequest(programName: draft.programName, token: token)` using the program name as typed; the request builder trims it. If the trimmed program name is empty, return nil and do not change the message. `apply` and `choose` follow the interface rules above.

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter EditorModelTests`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add Sources/LoyaltyBaseCore/EditorModel.swift Tests/LoyaltyBaseTests/EditorModelTests.swift
git commit -m "Keep the editor search grid until a search succeeds."
```

---

### Task 9: Card store

**Files:**
- Create: `Sources/LoyaltyBaseCore/CardStore.swift`
- Test: `Tests/LoyaltyBaseTests/CardStoreTests.swift`

**Interfaces:**
- Consumes: `CardDraft`, `validate`, `barcodePayload`, `expiryDisplay`
- Produces:
  - `public struct StoredCard` with `id`, `programName`, `memberName`, `cardNumber`, `expiryMonth`, `expiryYear`, `note`, `imageFilename`, `createdAt`, `updatedAt`, plus computed `displayNumber` (trimmed card number), `payload`, and `expiryDisplay: String?`
  - `@MainActor public final class CardStore`
  - `init(directory: URL) throws`
  - `func allCards() throws -> [StoredCard]`
  - `func save(draft: CardDraft, image: PreparedImage, replacing id: UUID?) throws -> UUID`
  - `func delete(ids: [UUID]) throws`
  - `func imageURL(filename: String) -> URL`
  - `func imageIsReadable(filename: String) -> Bool`

Sort `allCards()` by program name, then member name, using `localizedStandardCompare`, then canonical UUID string. `save` trims text fields before writing. It refuses a draft that fails `validate` with `hasImage: true` by throwing. It writes the image into `images/{uuid}.{extension}` before inserting or updating the record. On replace, it deletes the previous image file only after the new file is in place and the context save succeeds. `delete` removes the records first, saves, then deletes their image files. A file-delete failure does not throw and does not restore the record. `imageIsReadable` is true only when the file exists and `prepareImage` returns non-nil. The SwiftData configuration uses the directory URL `store.sqlite` and `cloudKitDatabase: .none`.

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import LoyaltyBaseCore

@MainActor
final class CardStoreTests: XCTestCase {
    private func temporaryStore() throws -> CardStore {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        return try CardStore(directory: directory)
    }

    private func image() -> PreparedImage {
        PreparedImage(data: Data([0x89, 0x50, 0x4E, 0x47]), fileExtension: "png")
    }

    private func draft(_ program: String, _ member: String, number: String = "1234") -> CardDraft {
        CardDraft(programName: program, memberName: member, cardNumber: number, expiryMonth: 8, expiryYear: 2028, note: " private ")
    }

    func testSortAndPayload() throws {
        let store = try temporaryStore()
        _ = try store.save(draft: draft("Harbor", "Mia"), image: image(), replacing: nil)
        _ = try store.save(draft: draft("Harbor", "Alex"), image: image(), replacing: nil)
        _ = try store.save(draft: draft("Northwind", "Zoe", number: "12 34"), image: image(), replacing: nil)
        let cards = try store.allCards()
        XCTAssertEqual(cards.map(\.programName), ["Harbor", "Harbor", "Northwind"])
        XCTAssertEqual(cards.map(\.memberName), ["Alex", "Mia", "Zoe"])
        XCTAssertEqual(cards[2].displayNumber, "12 34")
        XCTAssertEqual(cards[2].payload, "1234")
        XCTAssertEqual(cards[2].expiryDisplay, "08/2028")
        XCTAssertEqual(cards[2].note, "private")
    }

    func testReplaceDeletesTheOldFileOnlyAfterSave() throws {
        let store = try temporaryStore()
        let id = try store.save(draft: draft("Harbor", "Alex"), image: image(), replacing: nil)
        let original = try store.allCards()[0].imageFilename
        let replacement = PreparedImage(data: Data([1, 2, 3, 4]), fileExtension: "jpg")
        _ = try store.save(draft: draft("Harbor", "Alex", number: "999"), image: replacement, replacing: id)
        let cards = try store.allCards()
        XCTAssertEqual(cards.count, 1)
        XCTAssertEqual(cards[0].id, id)
        XCTAssertEqual(cards[0].cardNumber, "999")
        XCTAssertNotEqual(cards[0].imageFilename, original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.imageURL(filename: original).path))
        XCTAssertTrue(store.imageIsReadable(filename: cards[0].imageFilename) || FileManager.default.fileExists(atPath: store.imageURL(filename: cards[0].imageFilename).path))
    }

    func testDeleteRemovesTheRecordEvenIfNoted() throws {
        let store = try temporaryStore()
        let id = try store.save(draft: draft("Harbor", "Alex"), image: image(), replacing: nil)
        let filename = try store.allCards()[0].imageFilename
        try store.delete(ids: [id])
        XCTAssertTrue(try store.allCards().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.imageURL(filename: filename).path))
    }

    func testInvalidDraftDoesNotWrite() throws {
        let store = try temporaryStore()
        XCTAssertThrowsError(try store.save(draft: draft(" ", "Alex"), image: image(), replacing: nil))
        XCTAssertTrue(try store.allCards().isEmpty)
    }
}
```

`imageIsReadable` may be false for the fake bytes `89 50 4E 47` because they are not a full PNG. The replace test allows that and still requires the new file to exist. Use a real tiny PNG from `prepareImage` in the delete and sort tests if `imageIsReadable` must be true there. The sort test does not require `imageIsReadable`.

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter CardStoreTests`
Expected: compile failure, `CardStore` is not found.

- [ ] **Step 3: Write minimal implementation**

Use a `@Model final class CardEntity` that is internal to `CardStore.swift`. Map it to `StoredCard` at the boundary. `init` creates `LoyaltyBase`-style subdirectories `images` and `tmp` inside the given directory and opens `ModelContainer(for: CardEntity.self, configurations: ModelConfiguration(url: directory.appending(path: "store.sqlite"), cloudKitDatabase: .none))`.

`save` copies `image.data` to `images/{UUID}.{fileExtension}` for a new card, using the new card id as that UUID. For replace, write `images/{new UUID}.{extension}`, update the entity, save the context, then delete the old file. Trim `programName`, `memberName`, `cardNumber`, and `note` before storing. Set `createdAt` only on insert. Set `updatedAt` on every successful save.

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter CardStoreTests`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add Sources/LoyaltyBaseCore/CardStore.swift Tests/LoyaltyBaseTests/CardStoreTests.swift
git commit -m "Store loyalty cards and their image files."
```

---

### Task 10: Token store

**Files:**
- Create: `Sources/LoyaltyBaseCore/TokenStore.swift`
- Create: `Sources/LoyaltyBase/KeychainTokenStore.swift` only after the app target exists. In this task, put the Keychain type in `Sources/LoyaltyBaseCore/KeychainTokenStore.swift` so the test target can reach it. Task 11 does not move it.
- Test: `Tests/LoyaltyBaseTests/TokenStoreTests.swift`

**Interfaces:**
- Consumes: `Copy.keychainFailed`
- Produces:
  - `public protocol TokenStoring: Sendable` with `func readToken() throws -> String`, `func writeToken(_ token: String) throws`, `func deleteToken() throws`
  - `public final class MemoryTokenStore: TokenStoring, @unchecked Sendable` with `var shouldFail = false`
  - `public struct SettingsEditor` with `var token: String`, `var message: String?`, `mutating func load(from store: TokenStoring)`, `mutating func save(to store: TokenStoring)`
  - `public struct KeychainTokenStore: TokenStoring` with `init(service: String, account: String)`

`readToken` returns `""` when no item exists. `writeToken("")` deletes. `save` writes the token. On a thrown error, `message` is `Copy.keychainFailed` and the store's previous token is unchanged. An empty token calls `deleteToken`. A successful save clears `message`.

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import LoyaltyBaseCore

final class TokenStoreTests: XCTestCase {
    func testSaveAndClear() {
        let store = MemoryTokenStore()
        var editor = SettingsEditor(token: "secret", message: nil)
        editor.save(to: store)
        XCTAssertEqual(try store.readToken(), "secret")
        XCTAssertNil(editor.message)
        editor.token = "   "
        editor.save(to: store)
        XCTAssertEqual(try store.readToken(), "")
    }

    func testFailedWriteKeepsThePreviousToken() {
        let store = MemoryTokenStore()
        try! store.writeToken("old")
        store.shouldFail = true
        var editor = SettingsEditor(token: "new", message: nil)
        editor.save(to: store)
        XCTAssertEqual(editor.message, "The token could not be saved to the Keychain.")
        store.shouldFail = false
        XCTAssertEqual(try store.readToken(), "old")
    }

    func testKeychainRoundTrip() throws {
        let service = "app.loyaltybase.LoyaltyBase.tests.\(UUID().uuidString)"
        let store = KeychainTokenStore(service: service, account: "brave-search-token")
        defer { try? store.deleteToken() }
        try store.writeToken("abc")
        XCTAssertEqual(try store.readToken(), "abc")
        try store.deleteToken()
        XCTAssertEqual(try store.readToken(), "")
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter TokenStoreTests`
Expected: compile failure, `MemoryTokenStore` is not found.

- [ ] **Step 3: Write minimal implementation**

`MemoryTokenStore` keeps one string. When `shouldFail` is true, `writeToken` and `deleteToken` throw `TokenStoreError.failed` before changing the string. `SettingsEditor.save` catches any error, sets `Copy.keychainFailed`, and does not clear a token that failed to save.

`KeychainTokenStore` uses `SecItemCopyMatching`, `SecItemUpdate`, `SecItemAdd`, and `SecItemDelete` with `kSecClassGenericPassword`, `kSecAttrService`, and `kSecAttrAccount`. Update first. Add only when the status is `errSecItemNotFound`. A failed update must not delete the old item first. `readToken` returns `""` on `errSecItemNotFound`.

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter TokenStoreTests`
Expected: PASS, including the Keychain round trip. If the Keychain test fails because the machine has no Keychain access, stop and report that failure. Do not delete the test.

- [ ] **Step 5: Commit**

```bash
git add Sources/LoyaltyBaseCore/TokenStore.swift Sources/LoyaltyBaseCore/KeychainTokenStore.swift Tests/LoyaltyBaseTests/TokenStoreTests.swift
git commit -m "Store the Brave token in the Keychain."
```

---

### Task 11: Mac app shell

**Files:**
- Modify: `Package.swift`
- Create: `Sources/LoyaltyBase/LoyaltyBaseApp.swift`
- Create: `Sources/LoyaltyBase/LibraryView.swift`
- Create: `Sources/LoyaltyBase/EditorSheet.swift`
- Create: `Sources/LoyaltyBase/SettingsView.swift`
- Create: `Sources/LoyaltyBase/CardPrintView.swift`
- Create: `scripts/Info.plist`
- Create: `scripts/package-app.sh`
- Test: existing `swift test`, plus `swift build`

**Interfaces:**
- Consumes: every public type from the earlier tasks
- Produces: a double-clickable `LoyaltyBase.app`

The app target depends on `LoyaltyBaseCore`. `LoyaltyBaseApp` has a `WindowGroup` of `LibraryView` and a `Settings` scene of `SettingsView`. The support directory is `~/Library/Application Support/LoyaltyBase`. If `CardStore` cannot be created, `LibraryView` shows `Copy.saveFailed` and does not offer a broken editor.

`LibraryView` is a `NavigationSplitView`. The list rows show the stored picture, aspect-filled into an ID-1 frame, the program name, and the member name. The thumbnail is not the rendered barcode card. A missing file shows a gray ID-1 placeholder. The detail pane renders `CardFace` through `renderCard` for the first selected card in `allCards()` order. Under it, show the program name, display number, expiry display when present, and the note labeled `Copy.privateNote`. Then list each `PrintBlock` as `{program name} — {member name}` followed by `Copy.imageMissing`, `Copy.barcodeTooLong`, or both. The toolbar has New, Delete, and Print. Change sits under the preview and also runs on a double-click of that row, editing only the clicked card. Delete uses `confirmationDialog` with `deleteConfirmation`. Print is disabled unless `isPrintEligible` is true for the selected cards in list order. An empty library shows `Copy.emptyLibrary` and a New button.

`EditorSheet` binds an `EditorModel`. Search is disabled when the trimmed program name is empty. Starting a search cancels the previous `Task`. The task calls Brave with `request.timeout` of 20 seconds and header `X-Subscription-Token` plus `User-Agent` `braveUserAgent`. It then downloads each `properties.url` with a 30 second timeout, runs `prepareImage`, and calls `noteDownload`. Ignore the result if a newer search has started. Save calls `CardStore.save` and closes the sheet. A thrown store error shows `Copy.saveFailed` and leaves the sheet open. Cancel closes without saving. Change prefills `chosen` from the existing image file via `prepareImage`.

`SettingsView` loads and saves through `KeychainTokenStore(service: "app.loyaltybase.LoyaltyBase", account: "brave-search-token")` and `SettingsEditor`.

`CardPrintView` is an `NSView` whose frame is the paper size. Set `printInfo.scaling = 1`, `horizontalPagination = .clip`, and `verticalPagination = .clip`. In `knowsPageRange`, convert `imageablePageBounds` width and height with `millimetres(fromPoints:)`, call `layoutCards`, and on `.paperTooSmall` report zero pages and set a flag. After `NSPrintOperation.run()` returns, if the flag is set, show an `NSAlert` with `Copy.paperTooSmall`. On `.pages`, draw each card with `draw` by calling `renderCard` at 8 pixels per millimetre and drawing that image into `paperRect` for the placement. Stroke crop marks at 0.25 pt in black, converting each endpoint with the same top-left-to-paper mapping as `paperRect`. Do not draw a page that has no cards.

`scripts/Info.plist` sets `CFBundleExecutable` to `LoyaltyBase`, `CFBundleIdentifier` to `app.loyaltybase.LoyaltyBase`, `CFBundleName` to `LoyaltyBase`, `CFBundlePackageType` to `APPL`, `CFBundleShortVersionString` to `1.0`, `CFBundleVersion` to `1`, `LSMinimumSystemVersion` to `15.0`, `NSHighResolutionCapable` to true, and `NSPrincipalClass` to `NSApplication`.

`scripts/package-app.sh` runs `swift build -c release`, then creates `LoyaltyBase.app/Contents/MacOS/LoyaltyBase` and copies `scripts/Info.plist` to `LoyaltyBase.app/Contents/Info.plist`. It is executable.

- [ ] **Step 1: Add the app target and write the views**

Modify `Package.swift` to add:

```swift
.executableTarget(
    name: "LoyaltyBase",
    dependencies: ["LoyaltyBaseCore"]
)
```

Write the five Swift files and the two script files described above. Keep view code free of barcode math, Brave JSON parsing, and file-name rules. Those stay in the library.

- [ ] **Step 2: Run the library tests and build the app**

Run: `swift test`
Expected: PASS, every test from Tasks 1 through 10.

Run: `swift build`
Expected: the `LoyaltyBase` executable builds.

Run: `chmod +x scripts/package-app.sh && ./scripts/package-app.sh`
Expected: `LoyaltyBase.app` exists and `LoyaltyBase.app/Contents/Info.plist` contains `app.loyaltybase.LoyaltyBase`.

- [ ] **Step 3: Commit**

```bash
git add Package.swift Sources/LoyaltyBase scripts/Info.plist scripts/package-app.sh
git commit -m "Add the LoyaltyBase Mac app shell."
```

Do not add `LoyaltyBase.app` or `.build/`.

---

## Self-review

Spec coverage:

- Record fields, limits, expiry pairs, payload spaces, and list order are Tasks 2, 3, and 9.
- File location, replace, and delete order are Task 9.
- Brave query, fixture parsing, strict-safe-search message, and image preparation are Task 7.
- Grid retention, token message, and save gating are Task 8.
- Keychain behavior is Task 10.
- Card face, quiet zone, and name truncation are Task 6.
- Page counts, centering, crop marks, and paper that is too small are Task 5.
- Print eligibility and delete copy are Task 4.
- Library, editor, settings, and the print panel are Task 11.
- Live Brave calls are not part of any test.

Placeholder scan: no task uses a to-do marker, "similar to" another task, or an unnamed behavior. Task 6 includes the renderer source. Tasks 7 through 11 give the types, the tests, and the behavior those tests lock. The app shell in Task 11 is wired only through those types.

Type names used later (`CardDraft`, `PreparedImage`, `PrintCandidate`, `layoutCards`, `renderCard`, `EditorModel`, `CardStore`, `KeychainTokenStore`, `Copy`) are produced by an earlier task.
