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
