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

public struct PrintSheet: Equatable, Sendable {
    public var paper: PageMillimetres
    public var imageableRect: MillimetreRect

    public init(paper: PageMillimetres, imageableRect: MillimetreRect? = nil) {
        self.paper = paper
        self.imageableRect = imageableRect ?? MillimetreRect(x: 0, y: 0, width: paper.width, height: paper.height)
    }
}

public enum CardRotation: Int, Equatable, Hashable, Codable, Sendable {
    case degrees0 = 0
    case degrees180 = 180
}

public struct PlacedCard: Equatable, Sendable {
    public var cardIndex: Int
    public var rect: MillimetreRect
    public var cropMarks: [MillimetreSegment]
    public var rotation: CardRotation
    public init(
        cardIndex: Int = 0,
        rect: MillimetreRect,
        cropMarks: [MillimetreSegment],
        rotation: CardRotation = .degrees0
    ) {
        self.cardIndex = cardIndex
        self.rect = rect
        self.cropMarks = cropMarks
        self.rotation = rotation
    }
}

public struct PlacedTargetPage: Equatable, Sendable {
    public var pageIndex: Int
    public var rect: MillimetreRect
    public var cropMarks: [MillimetreSegment]
    public var rotation: CardRotation
    public init(
        pageIndex: Int = 0,
        rect: MillimetreRect,
        cropMarks: [MillimetreSegment],
        rotation: CardRotation = .degrees0
    ) {
        self.pageIndex = pageIndex
        self.rect = rect
        self.cropMarks = cropMarks
        self.rotation = rotation
    }
}

public struct PrintPage: Equatable, Sendable {
    public var cards: [PlacedCard]
    public var targetPages: [PlacedTargetPage]
    public var foldMarks: [MillimetreSegment]
    public var trimMarks: [MillimetreSegment]
    public init(
        cards: [PlacedCard],
        targetPages: [PlacedTargetPage] = [],
        foldMarks: [MillimetreSegment] = [],
        trimMarks: [MillimetreSegment] = []
    ) {
        self.cards = cards
        self.targetPages = targetPages
        self.foldMarks = foldMarks
        self.trimMarks = trimMarks
    }
}

public struct PrintLayoutSummary: Equatable, Sendable {
    public var sheetColumns: Int
    public var sheetRows: Int
    public var sheetCount: Int
    public var cardsPerSheet: Int
    public var targetPagesPerSheet: Int?
    public var targetPageCount: Int?
    public var cardsPerTargetPage: Int?
    public var isBooklet: Bool

    public init(
        sheetColumns: Int,
        sheetRows: Int,
        sheetCount: Int,
        cardsPerSheet: Int,
        targetPagesPerSheet: Int? = nil,
        targetPageCount: Int? = nil,
        cardsPerTargetPage: Int? = nil,
        isBooklet: Bool = false
    ) {
        self.sheetColumns = sheetColumns
        self.sheetRows = sheetRows
        self.sheetCount = sheetCount
        self.cardsPerSheet = cardsPerSheet
        self.targetPagesPerSheet = targetPagesPerSheet
        self.targetPageCount = targetPageCount
        self.cardsPerTargetPage = cardsPerTargetPage
        self.isBooklet = isBooklet
    }
}

public enum PrintLayoutResult: Equatable, Sendable {
    case pages([PrintPage])
    case paperTooSmall
}

public let printCardWidthMillimetres = PrintTemplate.default.cardWidthMillimetres
public let printCardHeightMillimetres = PrintTemplate.default.cardHeightMillimetres
public let printGutterMillimetres = PrintTemplate.default.cardGutterMillimetres
public let printCropMarkGapMillimetres = PrintTemplate.default.cropMarkGapMillimetres
public let printCropMarkLengthMillimetres = PrintTemplate.default.cropMarkLengthMillimetres

public func layoutCards(
    count: Int,
    page: PageMillimetres,
    template: PrintTemplate = .default,
    booklet: Bool = false
) -> PrintLayoutResult {
    layoutCards(count: count, sheet: PrintSheet(paper: page), template: template, booklet: booklet)
}

public func layoutCards(
    count: Int,
    sheet: PrintSheet,
    template: PrintTemplate = .default,
    booklet: Bool = false
) -> PrintLayoutResult {
    guard count > 0, template.isValid else { return .paperTooSmall }
    if let target = template.targetPage {
        if booklet {
            return layoutBooklet(count: count, sheet: sheet, template: template, target: target)
        }
        let imageablePage = PageMillimetres(width: sheet.imageableRect.width, height: sheet.imageableRect.height)
        return layoutTargetPages(count: count, page: imageablePage, template: template, target: target)
    }
    let imageablePage = PageMillimetres(width: sheet.imageableRect.width, height: sheet.imageableRect.height)
    return layoutDirectSheet(count: count, page: imageablePage, template: template)
}

public func layoutSummary(
    count: Int,
    page: PageMillimetres,
    template: PrintTemplate = .default,
    booklet: Bool = false
) -> PrintLayoutSummary? {
    layoutSummary(count: count, sheet: PrintSheet(paper: page), template: template, booklet: booklet)
}

public func layoutSummary(
    count: Int,
    sheet: PrintSheet,
    template: PrintTemplate = .default,
    booklet: Bool = false
) -> PrintLayoutSummary? {
    guard count > 0, template.isValid else { return nil }
    if let target = template.targetPage {
        if booklet {
            guard bookletGeometry(sheet: sheet, template: template, target: target) != nil else { return nil }
            let cardsPerTarget = target.cardsPerPage
            guard cardsPerTarget > 0 else { return nil }
            let targetPagesPerSheet = bookletSlots.count
            let targetPageCount = (count + cardsPerTarget - 1) / cardsPerTarget
            let sheetCount = (targetPageCount + targetPagesPerSheet - 1) / targetPagesPerSheet
            return PrintLayoutSummary(
                sheetColumns: 2,
                sheetRows: 2,
                sheetCount: sheetCount,
                cardsPerSheet: targetPagesPerSheet * cardsPerTarget,
                targetPagesPerSheet: targetPagesPerSheet,
                targetPageCount: targetPageCount,
                cardsPerTargetPage: cardsPerTarget,
                isBooklet: true
            )
        }
        let page = PageMillimetres(width: sheet.imageableRect.width, height: sheet.imageableRect.height)
        let cols = gridCapacity(available: page.width, item: target.pageWidthMillimetres, gutter: target.pageGutterMillimetres)
        let rows = gridCapacity(available: page.height, item: target.pageHeightMillimetres, gutter: target.pageGutterMillimetres)
        let cardsPerTarget = target.cardsPerPage
        guard cols > 0, rows > 0, cardsPerTarget > 0 else { return nil }
        let targetPagesPerSheet = cols * rows
        let targetPageCount = (count + cardsPerTarget - 1) / cardsPerTarget
        let sheetCount = (targetPageCount + targetPagesPerSheet - 1) / targetPagesPerSheet
        return PrintLayoutSummary(
            sheetColumns: cols,
            sheetRows: rows,
            sheetCount: sheetCount,
            cardsPerSheet: targetPagesPerSheet * cardsPerTarget,
            targetPagesPerSheet: targetPagesPerSheet,
            targetPageCount: targetPageCount,
            cardsPerTargetPage: cardsPerTarget,
            isBooklet: false
        )
    }

    let page = PageMillimetres(width: sheet.imageableRect.width, height: sheet.imageableRect.height)
    let cols = gridCapacity(available: page.width, item: template.cardWidthMillimetres, gutter: template.cardGutterMillimetres)
    let rows = gridCapacity(available: page.height, item: template.cardHeightMillimetres, gutter: template.cardGutterMillimetres)
    guard cols > 0, rows > 0 else { return nil }
    let perSheet = cols * rows
    let sheetCount = (count + perSheet - 1) / perSheet
    return PrintLayoutSummary(
        sheetColumns: cols,
        sheetRows: rows,
        sheetCount: sheetCount,
        cardsPerSheet: perSheet,
        isBooklet: false
    )
}

private func gridCapacity(available: Double, item: Double, gutter: Double) -> Int {
    guard available.isFinite, item.isFinite, gutter.isFinite, item > 0, gutter >= 0, available >= item else {
        return 0
    }
    return Int(floor((available + gutter) / (item + gutter)))
}

private func layoutDirectSheet(
    count: Int,
    page: PageMillimetres,
    template: PrintTemplate
) -> PrintLayoutResult {
    let cardWidth = template.cardWidthMillimetres
    let cardHeight = template.cardHeightMillimetres
    let gutter = template.cardGutterMillimetres

    let capacityColumns = gridCapacity(available: page.width, item: cardWidth, gutter: gutter)
    let capacityRows = gridCapacity(available: page.height, item: cardHeight, gutter: gutter)
    guard capacityColumns > 0, capacityRows > 0 else { return .paperTooSmall }

    let perPage = capacityColumns * capacityRows
    var pages: [PrintPage] = []
    var remaining = count
    var nextCardIndex = 0
    while remaining > 0 {
        let pageCount = min(remaining, perPage)
        let columns = pageCount < capacityColumns ? pageCount : capacityColumns
        let rows = Int(ceil(Double(pageCount) / Double(columns)))
        let gridWidth = Double(columns) * cardWidth + Double(columns - 1) * gutter
        let gridHeight = Double(rows) * cardHeight + Double(rows - 1) * gutter
        let originX = (page.width - gridWidth) / 2
        let originY = (page.height - gridHeight) / 2
        var cards: [PlacedCard] = []
        cards.reserveCapacity(pageCount)
        for index in 0..<pageCount {
            let column = index % columns
            let row = index / columns
            let rect = MillimetreRect(
                x: originX + Double(column) * (cardWidth + gutter),
                y: originY + Double(row) * (cardHeight + gutter),
                width: cardWidth,
                height: cardHeight
            )
            let marks = template.showsCropMarks
                ? cropMarks(around: rect, gap: template.cropMarkGapMillimetres, length: template.cropMarkLengthMillimetres)
                : []
            cards.append(PlacedCard(cardIndex: nextCardIndex, rect: rect, cropMarks: marks))
            nextCardIndex += 1
        }
        pages.append(PrintPage(cards: cards))
        remaining -= pageCount
    }
    return .pages(pages)
}

private func layoutTargetPages(
    count: Int,
    page: PageMillimetres,
    template: PrintTemplate,
    target: TargetPageLayout
) -> PrintLayoutResult {
    let pageWidth = target.pageWidthMillimetres
    let pageHeight = target.pageHeightMillimetres
    let pageGutter = target.pageGutterMillimetres
    let cardsPerTargetPage = target.cardsPerPage

    let capacityColumns = gridCapacity(available: page.width, item: pageWidth, gutter: pageGutter)
    let capacityRows = gridCapacity(available: page.height, item: pageHeight, gutter: pageGutter)
    guard capacityColumns > 0, capacityRows > 0, cardsPerTargetPage > 0 else { return .paperTooSmall }

    let targetPagesPerSheet = capacityColumns * capacityRows
    let totalTargetPages = (count + cardsPerTargetPage - 1) / cardsPerTargetPage

    let cardWidth = template.cardWidthMillimetres
    let cardHeight = template.cardHeightMillimetres
    let cardGutter = template.cardGutterMillimetres
    let innerGridWidth = Double(target.columns) * cardWidth + Double(target.columns - 1) * cardGutter
    let innerGridHeight = Double(target.rows) * cardHeight + Double(target.rows - 1) * cardGutter
    let innerOffsetX = (pageWidth - innerGridWidth) / 2
    let innerOffsetY = (pageHeight - innerGridHeight) / 2

    var sheets: [PrintPage] = []
    var remainingTargetPages = totalTargetPages
    var remainingCards = count
    var nextTargetPageIndex = 0
    var nextCardIndex = 0

    while remainingTargetPages > 0 {
        let sheetTargetCount = min(remainingTargetPages, targetPagesPerSheet)
        let columns = sheetTargetCount < capacityColumns ? sheetTargetCount : capacityColumns
        let rows = Int(ceil(Double(sheetTargetCount) / Double(columns)))
        let gridWidth = Double(columns) * pageWidth + Double(columns - 1) * pageGutter
        let gridHeight = Double(rows) * pageHeight + Double(rows - 1) * pageGutter
        let originX = (page.width - gridWidth) / 2
        let originY = (page.height - gridHeight) / 2

        var placedTargetPages: [PlacedTargetPage] = []
        placedTargetPages.reserveCapacity(sheetTargetCount)
        var placedCards: [PlacedCard] = []

        for tpIndex in 0..<sheetTargetCount {
            let tpCol = tpIndex % columns
            let tpRow = tpIndex / columns
            let tpRect = MillimetreRect(
                x: originX + Double(tpCol) * (pageWidth + pageGutter),
                y: originY + Double(tpRow) * (pageHeight + pageGutter),
                width: pageWidth,
                height: pageHeight
            )
            let tpMarks = target.showsPageCropMarks
                ? cropMarks(around: tpRect, gap: target.pageCropMarkGapMillimetres, length: target.pageCropMarkLengthMillimetres)
                : []
            placedTargetPages.append(PlacedTargetPage(pageIndex: nextTargetPageIndex, rect: tpRect, cropMarks: tpMarks))
            nextTargetPageIndex += 1

            let cardsOnThisPage = min(remainingCards, cardsPerTargetPage)
            for slot in 0..<cardsOnThisPage {
                let cardCol = slot % target.columns
                let cardRow = slot / target.columns
                let cardRect = MillimetreRect(
                    x: tpRect.x + innerOffsetX + Double(cardCol) * (cardWidth + cardGutter),
                    y: tpRect.y + innerOffsetY + Double(cardRow) * (cardHeight + cardGutter),
                    width: cardWidth,
                    height: cardHeight
                )
                let cardMarks = target.showsCardCropMarks
                    ? cropMarks(around: cardRect, gap: template.cropMarkGapMillimetres, length: template.cropMarkLengthMillimetres)
                    : []
                placedCards.append(PlacedCard(cardIndex: nextCardIndex, rect: cardRect, cropMarks: cardMarks))
                nextCardIndex += 1
            }
            remainingCards -= cardsOnThisPage
        }

        sheets.append(PrintPage(cards: placedCards, targetPages: placedTargetPages))
        remainingTargetPages -= sheetTargetCount
    }

    return .pages(sheets)
}

private struct BookletSlot {
    let col: Int
    let row: Int
    let rotation: CardRotation
}

// Standard single-sided French-fold booklet (fold horizontally blank-to-blank with fold at top,
// then vertically with spine on the left):
// - Page 1 (Front Cover):  Top-Left, rotated 180°
// - Page 2 (Inside Left):  Bottom-Left, upright (0°)
// - Page 3 (Inside Right): Bottom-Right, upright (0°)
// - Page 4 (Back Cover):   Top-Right, rotated 180°
private let bookletSlots: [BookletSlot] = [
    BookletSlot(col: 0, row: 0, rotation: .degrees180),
    BookletSlot(col: 0, row: 1, rotation: .degrees0),
    BookletSlot(col: 1, row: 1, rotation: .degrees0),
    BookletSlot(col: 1, row: 0, rotation: .degrees180),
]

private struct BookletQuadrantPlacement {
    let slot: BookletSlot
    let pageRect: MillimetreRect
    let innerOriginX: Double
    let innerOriginY: Double
}

private struct BookletGeometry {
    let quadrants: [BookletQuadrantPlacement]
    let foldMarks: [MillimetreSegment]
    let trimMarks: [MillimetreSegment]
}

private func bookletGeometry(
    sheet: PrintSheet,
    template: PrintTemplate,
    target: TargetPageLayout
) -> BookletGeometry? {
    let paperW = sheet.paper.width
    let paperH = sheet.paper.height
    let img = sheet.imageableRect
    guard paperW.isFinite, paperW > 0,
          paperH.isFinite, paperH > 0,
          img.x.isFinite, img.y.isFinite,
          img.width.isFinite, img.width > 0,
          img.height.isFinite, img.height > 0,
          target.columns > 0, target.rows > 0 else {
        return nil
    }

    let printMinX = max(0, img.x)
    let printMinY = max(0, img.y)
    let printMaxX = min(paperW, img.x + img.width)
    let printMaxY = min(paperH, img.y + img.height)
    guard printMaxX > printMinX, printMaxY > printMinY else { return nil }

    let halfW = paperW / 2
    let halfH = paperH / 2
    let pageW = target.pageWidthMillimetres
    let pageH = target.pageHeightMillimetres

    // Each folded quadrant must be at least as large as the target pocket page so the user can
    // trim the folded right and top edges down to pageW × pageH.
    guard halfW >= pageW - 1e-9, halfH >= pageH - 1e-9 else {
        return nil
    }

    let cardWidth = template.cardWidthMillimetres
    let cardHeight = template.cardHeightMillimetres
    let cardGutter = template.cardGutterMillimetres
    let innerWidth = Double(target.columns) * cardWidth + Double(target.columns - 1) * cardGutter
    let innerHeight = Double(target.rows) * cardHeight + Double(target.rows - 1) * cardGutter

    var quadrants: [BookletQuadrantPlacement] = []
    quadrants.reserveCapacity(bookletSlots.count)

    var minClearanceX = Double.infinity
    var minClearanceY = Double.infinity

    for slot in bookletSlots {
        // After folding horizontally (blank sides together, fold at top) and vertically (spine on left),
        // the user trims the right (outer) edge and bottom (open) edge to pageW × pageH while keeping
        // both folds intact. Therefore each final pocket page is anchored to the vertical spine
        // (x = halfW) and to the horizontal top fold (y = halfH).
        let pageX = slot.col == 0 ? (halfW - pageW) : halfW
        let pageY = slot.row == 0 ? (halfH - pageH) : halfH

        let safeMinX = max(pageX, printMinX)
        let safeMaxX = min(pageX + pageW, printMaxX)
        let safeMinY = max(pageY, printMinY)
        let safeMaxY = min(pageY + pageH, printMaxY)

        guard safeMaxX - safeMinX >= innerWidth - 1e-9,
              safeMaxY - safeMinY >= innerHeight - 1e-9 else {
            return nil
        }

        let idealX = pageX + (pageW - innerWidth) / 2
        let idealY = pageY + (pageH - innerHeight) / 2
        let originX = min(max(idealX, safeMinX), safeMaxX - innerWidth)
        let originY = min(max(idealY, safeMinY), safeMaxY - innerHeight)

        let clearanceX = slot.col == 0 ? (halfW - (originX + innerWidth)) : (originX - halfW)
        let clearanceY = slot.row == 0 ? (halfH - (originY + innerHeight)) : (originY - halfH)
        minClearanceX = min(minClearanceX, clearanceX)
        minClearanceY = min(minClearanceY, clearanceY)

        let pageRect = MillimetreRect(
            x: pageX - img.x,
            y: pageY - img.y,
            width: pageW,
            height: pageH
        )
        quadrants.append(BookletQuadrantPlacement(
            slot: slot,
            pageRect: pageRect,
            innerOriginX: originX - img.x,
            innerOriginY: originY - img.y
        ))
    }

    let foldMarks = bookletFoldMarks(
        midX: halfW,
        midY: halfH,
        pageW: pageW,
        pageH: pageH,
        printMinX: printMinX,
        printMinY: printMinY,
        printMaxX: printMaxX,
        printMaxY: printMaxY,
        imageableOriginX: img.x,
        imageableOriginY: img.y,
        minClearanceX: minClearanceX,
        minClearanceY: minClearanceY
    )

    let trimMarks = bookletTrimMarks(
        halfW: halfW,
        halfH: halfH,
        pageW: pageW,
        pageH: pageH,
        printMinX: printMinX,
        printMinY: printMinY,
        printMaxX: printMaxX,
        printMaxY: printMaxY,
        imageableOriginX: img.x,
        imageableOriginY: img.y
    )

    return BookletGeometry(quadrants: quadrants, foldMarks: foldMarks, trimMarks: trimMarks)
}

private func bookletTrimMarks(
    halfW: Double,
    halfH: Double,
    pageW: Double,
    pageH: Double,
    printMinX: Double,
    printMinY: Double,
    printMaxX: Double,
    printMaxY: Double,
    imageableOriginX: Double,
    imageableOriginY: Double
) -> [MillimetreSegment] {
    var marks: [MillimetreSegment] = []

    func segment(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> MillimetreSegment {
        MillimetreSegment(
            x1: x1 - imageableOriginX,
            y1: y1 - imageableOriginY,
            x2: x2 - imageableOriginX,
            y2: y2 - imageableOriginY
        )
    }

    // Vertical right-edge trim lines (halfW ± pageW) for both left and right folded halves
    if halfW - pageW > 0.5 {
        let leftTrimX = halfW - pageW
        if leftTrimX >= printMinX && leftTrimX <= printMaxX {
            marks.append(segment(leftTrimX, printMinY, leftTrimX, printMaxY))
        }
        let rightTrimX = halfW + pageW
        if rightTrimX >= printMinX && rightTrimX <= printMaxX {
            marks.append(segment(rightTrimX, printMinY, rightTrimX, printMaxY))
        }
    }

    // Horizontal bottom-edge trim lines (halfH ± pageH) for both top and bottom folded halves
    if halfH - pageH > 0.5 {
        let topHalfTrimY = halfH - pageH
        if topHalfTrimY >= printMinY && topHalfTrimY <= printMaxY {
            marks.append(segment(printMinX, topHalfTrimY, printMaxX, topHalfTrimY))
        }
        let bottomHalfTrimY = halfH + pageH
        if bottomHalfTrimY >= printMinY && bottomHalfTrimY <= printMaxY {
            marks.append(segment(printMinX, bottomHalfTrimY, printMaxX, bottomHalfTrimY))
        }
    }

    return marks
}

private func bookletFoldMarks(
    midX: Double,
    midY: Double,
    pageW: Double,
    pageH: Double,
    printMinX: Double,
    printMinY: Double,
    printMaxX: Double,
    printMaxY: Double,
    imageableOriginX: Double,
    imageableOriginY: Double,
    minClearanceX: Double,
    minClearanceY: Double
) -> [MillimetreSegment] {
    var marks: [MillimetreSegment] = []
    let edgeInset = 2.0
    let tickLength = 6.0
    let crossHalfX = min(4.0, max(1.0, minClearanceX - 1.0))
    let crossHalfY = min(4.0, max(1.0, minClearanceY - 1.0))
    let hasRightTrim = midX - pageW > 0.5
    let hasBottomTrim = midY - pageH > 0.5

    func segment(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> MillimetreSegment {
        MillimetreSegment(
            x1: x1 - imageableOriginX,
            y1: y1 - imageableOriginY,
            x2: x2 - imageableOriginX,
            y2: y2 - imageableOriginY
        )
    }

    // Left edge tick along horizontal midline (stays clear of vertical trim line when present)
    let leftStart = printMinX + edgeInset
    let leftLimit = hasRightTrim ? min(midX - crossHalfX - 2.0, (midX - pageW) - 2.0) : (midX - crossHalfX - 2.0)
    let leftEnd = min(leftStart + tickLength, leftLimit)
    if leftEnd - leftStart > 0.5 {
        marks.append(segment(leftStart, midY, leftEnd, midY))
    }

    // Right edge tick along horizontal midline (stays clear of vertical trim line when present)
    let rightEnd = printMaxX - edgeInset
    let rightLimit = hasRightTrim ? max(midX + crossHalfX + 2.0, (midX + pageW) + 2.0) : (midX + crossHalfX + 2.0)
    let rightStart = max(rightEnd - tickLength, rightLimit)
    if rightEnd - rightStart > 0.5 {
        marks.append(segment(rightStart, midY, rightEnd, midY))
    }

    // Top edge tick along vertical midline (stays clear of horizontal bottom-trim line when present)
    let topStart = printMinY + edgeInset
    let topLimit = hasBottomTrim ? min(midY - crossHalfY - 2.0, (midY - pageH) - 2.0) : (midY - crossHalfY - 2.0)
    let topEnd = min(topStart + tickLength, topLimit)
    if topEnd - topStart > 0.5 {
        marks.append(segment(midX, topStart, midX, topEnd))
    }

    // Bottom edge tick along vertical midline (stays clear of horizontal bottom-trim line when present)
    let bottomEnd = printMaxY - edgeInset
    let bottomLimit = hasBottomTrim ? max(midY + crossHalfY + 2.0, (midY + pageH) + 2.0) : (midY + crossHalfY + 2.0)
    let bottomStart = max(bottomEnd - tickLength, bottomLimit)
    if bottomEnd - bottomStart > 0.5 {
        marks.append(segment(midX, bottomStart, midX, bottomEnd))
    }

    // Center fold intersection crosshair
    marks.append(segment(midX - crossHalfX, midY, midX + crossHalfX, midY))
    marks.append(segment(midX, midY - crossHalfY, midX, midY + crossHalfY))

    return marks
}

private func layoutBooklet(
    count: Int,
    sheet: PrintSheet,
    template: PrintTemplate,
    target: TargetPageLayout
) -> PrintLayoutResult {
    guard let geometry = bookletGeometry(sheet: sheet, template: template, target: target) else {
        return .paperTooSmall
    }

    let cardsPerTargetPage = target.cardsPerPage
    guard cardsPerTargetPage > 0 else { return .paperTooSmall }

    let targetPagesPerSheet = geometry.quadrants.count
    let totalTargetPages = (count + cardsPerTargetPage - 1) / cardsPerTargetPage
    let sheetCount = (totalTargetPages + targetPagesPerSheet - 1) / targetPagesPerSheet
    let totalBookletPages = sheetCount * targetPagesPerSheet
    let cardWidth = template.cardWidthMillimetres
    let cardHeight = template.cardHeightMillimetres
    let cardGutter = template.cardGutterMillimetres

    var sheets: [PrintPage] = []
    sheets.reserveCapacity(sheetCount)

    // Saddle-stitch nested imposition: sheet 0 is outermost, sheet (sheetCount - 1) is innermost.
    // Folding each A4 sheet individually (horizontally blank-to-blank with fold at top, then
    // vertically with spine on the left) and nesting sheet 1 inside sheet 0, sheet 2 inside
    // sheet 1, etc. orders all booklet pages 0..<(4 * sheetCount) sequentially as pages are turned:
    // - Quadrant 0 (TL, 180°, front outer):  2 * s
    // - Quadrant 1 (BL, 0°,   inside left):  2 * s + 1
    // - Quadrant 2 (BR, 0°,   inside right): totalBookletPages - 2 - 2 * s
    // - Quadrant 3 (TR, 180°, back outer):   totalBookletPages - 1 - 2 * s
    for sheetIndex in 0..<sheetCount {
        let quadrantPageIndices = [
            2 * sheetIndex,
            2 * sheetIndex + 1,
            totalBookletPages - 2 - 2 * sheetIndex,
            totalBookletPages - 1 - 2 * sheetIndex,
        ]
        var placedTargetPages: [PlacedTargetPage] = []
        placedTargetPages.reserveCapacity(targetPagesPerSheet)
        var placedCards: [PlacedCard] = []

        for (quadrantIndex, bookletPageIndex) in quadrantPageIndices.enumerated() {
            let firstCardIndex = bookletPageIndex * cardsPerTargetPage
            guard firstCardIndex < count else { continue }

            let placement = geometry.quadrants[quadrantIndex]
            let rotation = placement.slot.rotation
            placedTargetPages.append(PlacedTargetPage(
                pageIndex: bookletPageIndex,
                rect: placement.pageRect,
                cropMarks: [],
                rotation: rotation
            ))

            let cardsOnThisPage = min(count - firstCardIndex, cardsPerTargetPage)
            for slotIndex in 0..<cardsOnThisPage {
                let uprightCol = slotIndex % target.columns
                let uprightRow = slotIndex / target.columns
                let placedCol = rotation == .degrees180 ? (target.columns - 1 - uprightCol) : uprightCol
                let placedRow = rotation == .degrees180 ? (target.rows - 1 - uprightRow) : uprightRow

                let cardRect = MillimetreRect(
                    x: placement.innerOriginX + Double(placedCol) * (cardWidth + cardGutter),
                    y: placement.innerOriginY + Double(placedRow) * (cardHeight + cardGutter),
                    width: cardWidth,
                    height: cardHeight
                )
                placedCards.append(PlacedCard(
                    cardIndex: firstCardIndex + slotIndex,
                    rect: cardRect,
                    cropMarks: [],
                    rotation: rotation
                ))
            }
        }

        sheets.append(PrintPage(
            cards: placedCards,
            targetPages: placedTargetPages,
            foldMarks: geometry.foldMarks,
            trimMarks: geometry.trimMarks
        ))
    }

    return .pages(sheets)
}

private func cropMarks(around rect: MillimetreRect, gap: Double, length: Double) -> [MillimetreSegment] {
    let left = rect.x
    let right = rect.x + rect.width
    let top = rect.y
    let bottom = rect.y + rect.height
    let near = gap
    let far = gap + length
    return [
        MillimetreSegment(x1: left - far, y1: top, x2: left - near, y2: top),
        MillimetreSegment(x1: left, y1: top - far, x2: left, y2: top - near),
        MillimetreSegment(x1: right + near, y1: top, x2: right + far, y2: top),
        MillimetreSegment(x1: right, y1: top - far, x2: right, y2: top - near),
        MillimetreSegment(x1: left - far, y1: bottom, x2: left - near, y2: bottom),
        MillimetreSegment(x1: left, y1: bottom + near, x2: left, y2: bottom + far),
        MillimetreSegment(x1: right + near, y1: bottom, x2: right + far, y2: bottom),
        MillimetreSegment(x1: right, y1: bottom + near, x2: right, y2: bottom + far)
    ]
}

public func paperRect(_ rect: MillimetreRect, imageableMinX: Double, imageableMaxY: Double) -> (x: Double, y: Double, width: Double, height: Double) {
    let width = points(fromMillimetres: rect.width)
    let height = points(fromMillimetres: rect.height)
    let x = imageableMinX + points(fromMillimetres: rect.x)
    let y = imageableMaxY - points(fromMillimetres: rect.y) - height
    return (x, y, width, height)
}
