import CoreGraphics
import XCTest
@testable import LoyaltyBaseCore

final class PrintLayoutTests: XCTestCase {
    private let a4 = PageMillimetres(width: 210, height: 297)
    private let a4PrinterImageable = PageMillimetres(width: 197.20, height: 276.22)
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
        XCTAssertEqual(card.width, printCardWidthMillimetres, accuracy: 0.0001)
        XCTAssertEqual(card.height, printCardHeightMillimetres, accuracy: 0.0001)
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
        XCTAssertEqual(cards[2].rect.y, cards[0].rect.y + printCardHeightMillimetres + printGutterMillimetres, accuracy: 0.0001)
    }

    func testTenCardsFillA4AndLetter() {
        guard case let .pages(a4Pages) = layoutCards(count: 10, page: a4) else {
            return XCTFail("expected pages")
        }
        XCTAssertEqual(a4Pages.count, 1)
        XCTAssertEqual(a4Pages[0].cards.count, 10)
        XCTAssertEqual(Set(a4Pages[0].cards.map { $0.rect.x }).count, 2)
        XCTAssertEqual(Set(a4Pages[0].cards.map { $0.rect.y }).count, 5)

        guard case let .pages(printerA4Pages) = layoutCards(count: 10, page: a4PrinterImageable) else {
            return XCTFail("expected pages")
        }
        XCTAssertEqual(printerA4Pages.count, 1)
        XCTAssertEqual(printerA4Pages[0].cards.count, 10)
        for placed in printerA4Pages[0].cards {
            XCTAssertGreaterThanOrEqual(placed.rect.x, 0)
            XCTAssertGreaterThanOrEqual(placed.rect.y, 0)
            XCTAssertLessThanOrEqual(placed.rect.x + placed.rect.width, a4PrinterImageable.width)
            XCTAssertLessThanOrEqual(placed.rect.y + placed.rect.height, a4PrinterImageable.height)
            for mark in placed.cropMarks {
                XCTAssertGreaterThanOrEqual(min(mark.x1, mark.x2), 0)
                XCTAssertGreaterThanOrEqual(min(mark.y1, mark.y2), 0)
                XCTAssertLessThanOrEqual(max(mark.x1, mark.x2), a4PrinterImageable.width)
                XCTAssertLessThanOrEqual(max(mark.y1, mark.y2), a4PrinterImageable.height)
            }
        }

        guard case let .pages(letterPages) = layoutCards(count: 10, page: letter) else {
            return XCTFail("expected pages")
        }
        XCTAssertEqual(letterPages.count, 1)
        XCTAssertEqual(letterPages[0].cards.count, 10)
    }

    func testEleventhCardIsCenteredOnTheNextPage() {
        guard case let .pages(pages) = layoutCards(count: 11, page: a4) else {
            return XCTFail("expected pages")
        }
        XCTAssertEqual(pages.count, 2)
        XCTAssertEqual(pages[0].cards.count, 10)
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
        XCTAssertEqual(layoutCards(count: 1, page: PageMillimetres(width: 70, height: 297)), .paperTooSmall)
    }

    func testCropMarksSitOutsideTheCard() {
        guard case let .pages(pages) = layoutCards(count: 1, page: a4) else {
            return XCTFail("expected pages")
        }
        let placed = pages[0].cards[0]
        XCTAssertEqual(placed.cropMarks.count, 8)
        for mark in placed.cropMarks {
            let length = hypot(mark.x2 - mark.x1, mark.y2 - mark.y1)
            XCTAssertEqual(length, printCropMarkLengthMillimetres, accuracy: 0.0001)
            XCTAssertFalse(placed.rect.intersects(segment: mark))
        }
        let far = printCropMarkGapMillimetres + printCropMarkLengthMillimetres
        let topLeft = placed.cropMarks[0]
        XCTAssertEqual(topLeft.x1, placed.rect.x - far, accuracy: 0.0001)
        XCTAssertEqual(topLeft.x2, placed.rect.x - printCropMarkGapMillimetres, accuracy: 0.0001)
        XCTAssertEqual(topLeft.y1, placed.rect.y, accuracy: 0.0001)
    }

    func testNeighborMarksDoNotMeet() {
        guard case let .pages(pages) = layoutCards(count: 4, page: a4) else {
            return XCTFail("expected pages")
        }
        let cards = pages[0].cards
        for i in cards.indices {
            for j in (i + 1)..<cards.count {
                for a in cards[i].cropMarks {
                    for b in cards[j].cropMarks {
                        XCTAssertFalse(a.intersects(b))
                    }
                }
            }
        }
    }

    func testPaperRectMapsTheTopLeftDownFromImageableMaxY() {
        let rect = MillimetreRect(x: 0, y: 0, width: printCardWidthMillimetres, height: printCardHeightMillimetres)
        let paper = paperRect(rect, imageableMinX: 10, imageableMaxY: 400)
        XCTAssertEqual(paper.x, 10, accuracy: 0.001)
        XCTAssertEqual(paper.width, points(fromMillimetres: printCardWidthMillimetres), accuracy: 0.001)
        XCTAssertEqual(paper.height, points(fromMillimetres: printCardHeightMillimetres), accuracy: 0.001)
        XCTAssertEqual(paper.y + paper.height, 400, accuracy: 0.001)
    }

    func testStandardID1TemplateFitsEightOnA4AndPrinterImageable() {
        guard case let .pages(a4Pages) = layoutCards(count: 8, page: a4, template: .standardID1) else {
            return XCTFail("expected pages")
        }
        XCTAssertEqual(a4Pages.count, 1)
        XCTAssertEqual(a4Pages[0].cards.count, 8)
        XCTAssertTrue(a4Pages[0].targetPages.isEmpty)
        XCTAssertEqual(a4Pages[0].cards[0].rect.width, 85.60, accuracy: 0.0001)
        XCTAssertEqual(a4Pages[0].cards[0].rect.height, 53.98, accuracy: 0.0001)

        guard case let .pages(printerPages) = layoutCards(count: 8, page: a4PrinterImageable, template: .standardID1) else {
            return XCTFail("expected pages")
        }
        XCTAssertEqual(printerPages.count, 1)
        XCTAssertEqual(printerPages[0].cards.count, 8)
        let cards = printerPages[0].cards
        for i in cards.indices {
            for j in (i + 1)..<cards.count {
                for a in cards[i].cropMarks {
                    for b in cards[j].cropMarks {
                        XCTAssertFalse(a.intersects(b))
                    }
                }
            }
        }
    }

    func testPocketPageSingleCardCenters90x140PageOnA4() {
        guard case let .pages(pages) = layoutCards(count: 1, page: a4, template: .pocketPage) else {
            return XCTFail("expected pages")
        }
        XCTAssertEqual(pages.count, 1)
        XCTAssertEqual(pages[0].targetPages.count, 1)
        XCTAssertEqual(pages[0].cards.count, 1)

        let targetPage = pages[0].targetPages[0]
        XCTAssertEqual(targetPage.rect.width, 90.0, accuracy: 0.0001)
        XCTAssertEqual(targetPage.rect.height, 140.0, accuracy: 0.0001)
        let targetCenter = center(of: targetPage.rect)
        XCTAssertEqual(targetCenter.0, 105.0, accuracy: 0.001)
        XCTAssertEqual(targetCenter.1, 148.5, accuracy: 0.001)
        XCTAssertEqual(targetPage.cropMarks.count, 8)
        for mark in targetPage.cropMarks {
            XCTAssertFalse(targetPage.rect.intersects(segment: mark))
        }

        let card = pages[0].cards[0]
        XCTAssertTrue(card.cropMarks.isEmpty)
        XCTAssertEqual(card.rect.width, PrintTemplate.pocketPage.cardWidthMillimetres, accuracy: 0.0001)
        XCTAssertEqual(card.rect.height, PrintTemplate.pocketPage.cardHeightMillimetres, accuracy: 0.0001)
        // Top slot inside the 90x140 pocket page: horizontal margin 13mm, vertical margin 5.46mm
        XCTAssertEqual(card.rect.x - targetPage.rect.x, 13.0, accuracy: 0.01)
        XCTAssertEqual(card.rect.y - targetPage.rect.y, 5.46, accuracy: 0.01)
    }

    func testPocketPageHoldsThreeCardsInside90x140AndImposesFourPagesOnA4() {
        guard case let .pages(pages) = layoutCards(count: 12, page: a4, template: .pocketPage) else {
            return XCTFail("expected pages")
        }
        XCTAssertEqual(pages.count, 1)
        XCTAssertEqual(pages[0].targetPages.count, 4)
        XCTAssertEqual(pages[0].cards.count, 12)

        // Every card lies strictly inside its corresponding target page
        for (pageIndex, targetPage) in pages[0].targetPages.enumerated() {
            let pageCards = Array(pages[0].cards[(pageIndex * 3)..<(pageIndex * 3 + 3)])
            for card in pageCards {
                XCTAssertTrue(card.cropMarks.isEmpty)
                XCTAssertGreaterThanOrEqual(card.rect.x, targetPage.rect.x)
                XCTAssertGreaterThanOrEqual(card.rect.y, targetPage.rect.y)
                XCTAssertLessThanOrEqual(card.rect.x + card.rect.width, targetPage.rect.x + targetPage.rect.width)
                XCTAssertLessThanOrEqual(card.rect.y + card.rect.height, targetPage.rect.y + targetPage.rect.height)
            }
            // Equal vertical spacing between stacked cards
            XCTAssertEqual(
                pageCards[1].rect.y - (pageCards[0].rect.y + pageCards[0].rect.height),
                PrintTemplate.pocketPage.cardGutterMillimetres,
                accuracy: 0.001
            )
            XCTAssertEqual(
                pageCards[2].rect.y - (pageCards[1].rect.y + pageCards[1].rect.height),
                PrintTemplate.pocketPage.cardGutterMillimetres,
                accuracy: 0.001
            )
        }

        // Neighbor target page cut marks never intersect
        let targetPages = pages[0].targetPages
        for i in targetPages.indices {
            for j in (i + 1)..<targetPages.count {
                for a in targetPages[i].cropMarks {
                    for b in targetPages[j].cropMarks {
                        XCTAssertFalse(a.intersects(b))
                    }
                }
            }
        }
    }

    func testPocketPageThirteenthCardStartsSecondA4Sheet() {
        guard case let .pages(pages) = layoutCards(count: 13, page: a4, template: .pocketPage) else {
            return XCTFail("expected pages")
        }
        XCTAssertEqual(pages.count, 2)
        XCTAssertEqual(pages[0].targetPages.count, 4)
        XCTAssertEqual(pages[0].cards.count, 12)
        XCTAssertEqual(pages[1].targetPages.count, 1)
        XCTAssertEqual(pages[1].cards.count, 1)
    }

    func testPocketPageAcrossSourceMediaSizes() {
        // High-margin A4 printer imageable (197.20 x 276.22 mm): 2x1 pocket pages = 6 cards/sheet
        guard case let .pages(printerPages) = layoutCards(count: 6, page: a4PrinterImageable, template: .pocketPage) else {
            return XCTFail("expected pages")
        }
        XCTAssertEqual(printerPages.count, 1)
        XCTAssertEqual(printerPages[0].targetPages.count, 2)
        XCTAssertEqual(printerPages[0].cards.count, 6)
        for tp in printerPages[0].targetPages {
            for mark in tp.cropMarks {
                XCTAssertGreaterThanOrEqual(min(mark.x1, mark.x2), 0)
                XCTAssertGreaterThanOrEqual(min(mark.y1, mark.y2), 0)
                XCTAssertLessThanOrEqual(max(mark.x1, mark.x2), a4PrinterImageable.width)
                XCTAssertLessThanOrEqual(max(mark.y1, mark.y2), a4PrinterImageable.height)
            }
        }

        // US Letter: 2x1 pocket pages = 6 cards/sheet
        guard case let .pages(letterPages) = layoutCards(count: 6, page: letter, template: .pocketPage) else {
            return XCTFail("expected pages")
        }
        XCTAssertEqual(letterPages.count, 1)
        XCTAssertEqual(letterPages[0].targetPages.count, 2)

        // A4 Landscape: 3x1 pocket pages = 9 cards/sheet
        guard case let .pages(landscapePages) = layoutCards(count: 9, page: a4Landscape, template: .pocketPage) else {
            return XCTFail("expected pages")
        }
        XCTAssertEqual(landscapePages.count, 1)
        XCTAssertEqual(landscapePages[0].targetPages.count, 3)

        // A5 (148 x 210 mm): 1x1 pocket page = 3 cards/sheet
        guard case let .pages(a5Pages) = layoutCards(count: 3, page: PageMillimetres(width: 148, height: 210), template: .pocketPage) else {
            return XCTFail("expected pages")
        }
        XCTAssertEqual(a5Pages.count, 1)
        XCTAssertEqual(a5Pages[0].targetPages.count, 1)

        // Too small for 90 x 140 mm target page
        XCTAssertEqual(layoutCards(count: 1, page: PageMillimetres(width: 85, height: 200), template: .pocketPage), .paperTooSmall)
        XCTAssertEqual(layoutCards(count: 1, page: PageMillimetres(width: 100, height: 135), template: .pocketPage), .paperTooSmall)
    }

    func testLayoutSummaryReportsDirectAndTargetPageCounts() {
        let compactSummary = layoutSummary(count: 11, page: a4, template: .compact)
        XCTAssertEqual(
            compactSummary,
            PrintLayoutSummary(sheetColumns: 2, sheetRows: 5, sheetCount: 2, cardsPerSheet: 10)
        )

        let pocketSummary = layoutSummary(count: 13, page: a4, template: .pocketPage)
        XCTAssertEqual(
            pocketSummary,
            PrintLayoutSummary(
                sheetColumns: 2,
                sheetRows: 2,
                sheetCount: 2,
                cardsPerSheet: 12,
                targetPagesPerSheet: 4,
                targetPageCount: 5,
                cardsPerTargetPage: 3
            )
        )

        XCTAssertNil(layoutSummary(count: 1, page: PageMillimetres(width: 70, height: 100), template: .pocketPage))
    }

    func testPocketBookletImposesFourPagesInFrenchFoldOrderAndOrientation() {
        guard case let .pages(pages) = layoutCards(count: 12, page: a4, template: .pocketPage, booklet: true) else {
            return XCTFail("expected booklet pages")
        }
        XCTAssertEqual(pages.count, 1)
        let sheet = pages[0]
        XCTAssertEqual(sheet.targetPages.count, 4)
        XCTAssertEqual(sheet.cards.count, 12)
        XCTAssertEqual(sheet.foldMarks.count, 6)
        XCTAssertEqual(sheet.trimMarks.count, 4)

        // Trimmed 90 × 140 mm pages anchored to both folds (vertical spine x = 105, horizontal top fold y = 148.5):
        // Page 1 (Front Cover): TL, 180°, x ∈ [15, 105], y ∈ [8.5, 148.5]
        XCTAssertEqual(sheet.targetPages[0].rect, MillimetreRect(x: 15, y: 8.5, width: 90, height: 140))
        XCTAssertEqual(sheet.targetPages[0].rotation, .degrees180)
        XCTAssertTrue(sheet.targetPages[0].cropMarks.isEmpty)

        // Page 2 (Inside Left): BL, 0°, x ∈ [15, 105], y ∈ [148.5, 288.5]
        XCTAssertEqual(sheet.targetPages[1].rect, MillimetreRect(x: 15, y: 148.5, width: 90, height: 140))
        XCTAssertEqual(sheet.targetPages[1].rotation, .degrees0)
        XCTAssertTrue(sheet.targetPages[1].cropMarks.isEmpty)

        // Page 3 (Inside Right): BR, 0°, x ∈ [105, 195], y ∈ [148.5, 288.5]
        XCTAssertEqual(sheet.targetPages[2].rect, MillimetreRect(x: 105, y: 148.5, width: 90, height: 140))
        XCTAssertEqual(sheet.targetPages[2].rotation, .degrees0)
        XCTAssertTrue(sheet.targetPages[2].cropMarks.isEmpty)

        // Page 4 (Back Cover): TR, 180°, x ∈ [105, 195], y ∈ [8.5, 148.5]
        XCTAssertEqual(sheet.targetPages[3].rect, MillimetreRect(x: 105, y: 8.5, width: 90, height: 140))
        XCTAssertEqual(sheet.targetPages[3].rotation, .degrees180)
        XCTAssertTrue(sheet.targetPages[3].cropMarks.isEmpty)

        // Check card containment, centering inside 90 × 140 mm trimmed page (13.0 mm H, 5.46 mm V),
        // rotation, and top-to-bottom slot ordering when folded
        for pageIndex in 0..<4 {
            let tp = sheet.targetPages[pageIndex]
            let pageCards = Array(sheet.cards[(pageIndex * 3)..<(pageIndex * 3 + 3)])
            for card in pageCards {
                XCTAssertEqual(card.rotation, tp.rotation)
                XCTAssertTrue(card.cropMarks.isEmpty)
                XCTAssertEqual(card.rect.width, PrintTemplate.pocketPage.cardWidthMillimetres, accuracy: 0.0001)
                XCTAssertEqual(card.rect.height, PrintTemplate.pocketPage.cardHeightMillimetres, accuracy: 0.0001)
                XCTAssertEqual(card.rect.x - tp.rect.x, 13.0, accuracy: 0.01)
                XCTAssertEqual((tp.rect.x + tp.rect.width) - (card.rect.x + card.rect.width), 13.0, accuracy: 0.01)
                XCTAssertGreaterThanOrEqual(card.rect.y, tp.rect.y)
                XCTAssertLessThanOrEqual(card.rect.y + card.rect.height, tp.rect.y + tp.rect.height)
            }
            if tp.rotation == .degrees180 {
                // On rotated top-row pages, slot 0 (top of page when folded) sits 5.46 mm below the top fold y = 148.5
                XCTAssertGreaterThan(pageCards[0].rect.y, pageCards[1].rect.y)
                XCTAssertGreaterThan(pageCards[1].rect.y, pageCards[2].rect.y)
                XCTAssertEqual(pageCards[2].rect.y - tp.rect.y, 5.46, accuracy: 0.01)
                XCTAssertEqual((tp.rect.y + tp.rect.height) - (pageCards[0].rect.y + pageCards[0].rect.height), 5.46, accuracy: 0.01)
            } else {
                // On upright bottom-row pages, slot 0 (top of page when folded) sits 5.46 mm below the top fold y = 148.5
                XCTAssertLessThan(pageCards[0].rect.y, pageCards[1].rect.y)
                XCTAssertLessThan(pageCards[1].rect.y, pageCards[2].rect.y)
                XCTAssertEqual(pageCards[0].rect.y - tp.rect.y, 5.46, accuracy: 0.01)
                XCTAssertEqual((tp.rect.y + tp.rect.height) - (pageCards[2].rect.y + pageCards[2].rect.height), 5.46, accuracy: 0.01)
            }
        }

        // Trim lines lie strictly on x = 15, x = 195 (right trim) and y = 8.5, y = 288.5 (bottom trim),
        // inside A4, and never intersect any card or fold mark
        for mark in sheet.trimMarks {
            let onLeftTrim = abs(mark.x1 - 15.0) < 0.001 && abs(mark.x2 - 15.0) < 0.001
            let onRightTrim = abs(mark.x1 - 195.0) < 0.001 && abs(mark.x2 - 195.0) < 0.001
            let onTopHalfBottomTrim = abs(mark.y1 - 8.5) < 0.001 && abs(mark.y2 - 8.5) < 0.001
            let onBottomHalfBottomTrim = abs(mark.y1 - 288.5) < 0.001 && abs(mark.y2 - 288.5) < 0.001
            XCTAssertTrue(onLeftTrim || onRightTrim || onTopHalfBottomTrim || onBottomHalfBottomTrim, "Unexpected trim line \(mark)")
            XCTAssertGreaterThanOrEqual(min(mark.x1, mark.x2), 0)
            XCTAssertGreaterThanOrEqual(min(mark.y1, mark.y2), 0)
            XCTAssertLessThanOrEqual(max(mark.x1, mark.x2), a4.width)
            XCTAssertLessThanOrEqual(max(mark.y1, mark.y2), a4.height)
            for card in sheet.cards {
                XCTAssertFalse(card.rect.intersects(segment: mark))
            }
            for foldMark in sheet.foldMarks {
                XCTAssertFalse(mark.intersects(foldMark))
            }
        }

        // Verify exact mirror symmetry across both folds (y' = 297 - y and x' = 210 - x):
        // Front cover card 0 lands identically on Inside Left card 0 after folding horizontally,
        // and Inside Left card 0 lands identically on Inside Right card 0 after folding vertically.
        XCTAssertEqual(a4.height - (sheet.cards[0].rect.y + sheet.cards[0].rect.height), sheet.cards[3].rect.y, accuracy: 0.001)
        XCTAssertEqual(a4.width - (sheet.cards[3].rect.x + sheet.cards[3].rect.width), sheet.cards[6].rect.x, accuracy: 0.001)

        // Fold marks lie strictly on the A4 midlines (x = 105 or y = 148.5), inside the sheet, and never intersect cards
        for mark in sheet.foldMarks {
            let onVerticalFold = abs(mark.x1 - 105.0) < 0.001 && abs(mark.x2 - 105.0) < 0.001
            let onHorizontalFold = abs(mark.y1 - 148.5) < 0.001 && abs(mark.y2 - 148.5) < 0.001
            XCTAssertTrue(onVerticalFold || onHorizontalFold, "Fold mark \(mark) not on midline")
            XCTAssertGreaterThanOrEqual(min(mark.x1, mark.x2), 0)
            XCTAssertGreaterThanOrEqual(min(mark.y1, mark.y2), 0)
            XCTAssertLessThanOrEqual(max(mark.x1, mark.x2), a4.width)
            XCTAssertLessThanOrEqual(max(mark.y1, mark.y2), a4.height)
            for card in sheet.cards {
                XCTAssertFalse(card.rect.intersects(segment: mark))
            }
        }
    }

    func testPocketBookletSingleCardSitsAtTopOfFrontCoverWhenFolded() {
        guard case let .pages(pages) = layoutCards(count: 1, page: a4, template: .pocketPage, booklet: true) else {
            return XCTFail("expected booklet page")
        }
        XCTAssertEqual(pages.count, 1)
        XCTAssertEqual(pages[0].targetPages.count, 1)
        XCTAssertEqual(pages[0].cards.count, 1)
        XCTAssertEqual(pages[0].foldMarks.count, 6)
        XCTAssertEqual(pages[0].trimMarks.count, 4)

        let card = pages[0].cards[0]
        XCTAssertEqual(card.rotation, .degrees180)
        // Sits 5.46 mm below the top fold (y = 148.5) and 13.0 mm from spine (x = 105) & trimmed right edge (x = 15)
        XCTAssertEqual(148.5 - (card.rect.y + card.rect.height), 5.46, accuracy: 0.01)
        XCTAssertEqual(card.rect.x - 15.0, 13.0, accuracy: 0.01)
    }

    func testPocketBookletThirteenthCardStartsSecondSheetNestedInsideFirst() {
        guard case let .pages(pages) = layoutCards(count: 13, page: a4, template: .pocketPage, booklet: true) else {
            return XCTFail("expected 2 booklet sheets")
        }
        XCTAssertEqual(pages.count, 2)
        // Outer sheet (Sheet 0): Front cover (Page 1: cards 0..2) and Inside Left (Page 2: cards 3..5);
        // Pages 7 & 8 (BR & TR) are blank trailing pages at the back of the nested booklet.
        XCTAssertEqual(pages[0].targetPages.map(\.pageIndex), [0, 1])
        XCTAssertEqual(pages[0].cards.map(\.cardIndex), [0, 1, 2, 3, 4, 5])
        XCTAssertEqual(pages[0].foldMarks.count, 6)

        // Inner sheet (Sheet 1, nested inside Sheet 0):
        // TL (Page 3: cards 6..8), BL (Page 4: cards 9..11), BR (Page 5: card 12 upright); TR (Page 6) is blank.
        XCTAssertEqual(pages[1].targetPages.map(\.pageIndex), [2, 3, 4])
        XCTAssertEqual(pages[1].cards.map(\.cardIndex), [6, 7, 8, 9, 10, 11, 12])
        XCTAssertEqual(pages[1].cards.last?.rotation, .degrees0)
        XCTAssertEqual(pages[1].foldMarks.count, 6)
    }

    func testPocketBookletTwoAndThreeSheetNestedImpositionMatchesSaddleStitchOrder() {
        // 24 cards = 8 full pages across 2 nested A4 sheets
        guard case let .pages(twoSheets) = layoutCards(count: 24, page: a4, template: .pocketPage, booklet: true) else {
            return XCTFail("expected 2 booklet sheets")
        }
        XCTAssertEqual(twoSheets.count, 2)
        // Outer sheet (Sheet 0): pages 0 (TL), 1 (BL), 6 (BR), 7 (TR)
        XCTAssertEqual(twoSheets[0].targetPages.map(\.pageIndex), [0, 1, 6, 7])
        XCTAssertEqual(twoSheets[0].cards.map(\.cardIndex), [0, 1, 2, 3, 4, 5, 18, 19, 20, 21, 22, 23])
        // Inner sheet (Sheet 1): pages 2 (TL), 3 (BL), 4 (BR), 5 (TR)
        XCTAssertEqual(twoSheets[1].targetPages.map(\.pageIndex), [2, 3, 4, 5])
        XCTAssertEqual(twoSheets[1].cards.map(\.cardIndex), [6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17])

        // 36 cards = 12 full pages across 3 nested A4 sheets
        guard case let .pages(threeSheets) = layoutCards(count: 36, page: a4, template: .pocketPage, booklet: true) else {
            return XCTFail("expected 3 booklet sheets")
        }
        XCTAssertEqual(threeSheets.count, 3)
        XCTAssertEqual(threeSheets[0].targetPages.map(\.pageIndex), [0, 1, 10, 11])
        XCTAssertEqual(threeSheets[0].cards.map(\.cardIndex), [0, 1, 2, 3, 4, 5, 30, 31, 32, 33, 34, 35])
        XCTAssertEqual(threeSheets[1].targetPages.map(\.pageIndex), [2, 3, 8, 9])
        XCTAssertEqual(threeSheets[1].cards.map(\.cardIndex), [6, 7, 8, 9, 10, 11, 24, 25, 26, 27, 28, 29])
        XCTAssertEqual(threeSheets[2].targetPages.map(\.pageIndex), [4, 5, 6, 7])
        XCTAssertEqual(threeSheets[2].cards.map(\.cardIndex), [12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23])
    }

    func testPocketBookletPhysicalFoldAndNestSimulationPreservesUIListOrderForAllCardCounts() {
        let midX = a4.width / 2
        let midY = a4.height / 2

        enum Quadrant { case topLeft, bottomLeft, bottomRight, topRight }

        func quadrant(of card: PlacedCard) -> Quadrant {
            let cx = card.rect.x + card.rect.width / 2
            let cy = card.rect.y + card.rect.height / 2
            switch (cx < midX, cy < midY) {
            case (true, true): return .topLeft
            case (true, false): return .bottomLeft
            case (false, false): return .bottomRight
            case (false, true): return .topRight
            }
        }

        func foldedTopDistance(of card: PlacedCard, in quad: Quadrant) -> Double {
            switch quad {
            case .topLeft, .topRight:
                return midY - (card.rect.y + card.rect.height)
            case .bottomLeft, .bottomRight:
                return card.rect.y - midY
            }
        }

        for count in 1...50 {
            guard case let .pages(sheets) = layoutCards(count: count, page: a4, template: .pocketPage, booklet: true) else {
                return XCTFail("expected booklet sheets for count \(count)")
            }

            // Classify cards on each sheet strictly from their physical A4 coordinates
            // and verify upright orientation after horizontal blank-to-blank + vertical spine folds.
            var bySheetAndQuad: [[Quadrant: [PlacedCard]]] = []
            for sheet in sheets {
                var grouped: [Quadrant: [PlacedCard]] = [
                    .topLeft: [],
                    .bottomLeft: [],
                    .bottomRight: [],
                    .topRight: []
                ]
                for card in sheet.cards {
                    let quad = quadrant(of: card)
                    let expectedRotation: CardRotation = (quad == .topLeft || quad == .topRight) ? .degrees180 : .degrees0
                    XCTAssertEqual(card.rotation, expectedRotation, "Wrong rotation for count \(count), card \(card.cardIndex)")
                    grouped[quad, default: []].append(card)
                }
                for quad in [Quadrant.topLeft, .bottomLeft, .bottomRight, .topRight] {
                    grouped[quad]?.sort { foldedTopDistance(of: $0, in: quad) < foldedTopDistance(of: $1, in: quad) }
                }
                bySheetAndQuad.append(grouped)
            }

            // Physically turn pages through the nested stack (sheet 0 outermost .. sheet S-1 innermost):
            // Front half: for s = 0 ..< S, turn sheet s front-outer (TL) then inside-left (BL).
            // Back half:  for s = S-1 down to 0, turn sheet s inside-right (BR) then back-outer (TR).
            var turnedPages: [[PlacedCard]] = []
            for s in 0..<sheets.count {
                turnedPages.append(bySheetAndQuad[s][.topLeft] ?? [])
                turnedPages.append(bySheetAndQuad[s][.bottomLeft] ?? [])
            }
            for s in stride(from: sheets.count - 1, through: 0, by: -1) {
                turnedPages.append(bySheetAndQuad[s][.bottomRight] ?? [])
                turnedPages.append(bySheetAndQuad[s][.topRight] ?? [])
            }

            // Trailing blanks only: once an empty page appears, every remaining page must also be empty.
            var sawEmptyPage = false
            var readingOrder: [Int] = []
            for pageCards in turnedPages {
                if pageCards.isEmpty {
                    sawEmptyPage = true
                } else {
                    XCTAssertFalse(sawEmptyPage, "Found non-empty page after blank page for count \(count)")
                    readingOrder.append(contentsOf: pageCards.map(\.cardIndex))
                }
            }

            XCTAssertEqual(readingOrder, Array(0..<count), "Nested booklet reading order mismatch for count \(count)")
        }
    }

    func testDirectAndNonBookletLayoutsAssignSequentialCardIndicesAcrossSheets() {
        guard case let .pages(directPages) = layoutCards(count: 13, page: a4, template: .compact) else {
            return XCTFail("expected direct pages")
        }
        XCTAssertEqual(directPages.flatMap { $0.cards.map(\.cardIndex) }, Array(0..<13))

        guard case let .pages(pocketPages) = layoutCards(count: 15, page: a4, template: .pocketPage, booklet: false) else {
            return XCTFail("expected pocket pages")
        }
        XCTAssertEqual(pocketPages.flatMap { $0.targetPages.map(\.pageIndex) }, Array(0..<5))
        XCTAssertEqual(pocketPages.flatMap { $0.cards.map(\.cardIndex) }, Array(0..<15))
    }

    func testPocketBookletFitsHighMarginA4PrinterSymmetricallyAndRejectsTooSmallMedia() {
        let a4HighMarginSheet = PrintSheet(
            paper: a4,
            imageableRect: MillimetreRect(
                x: (a4.width - a4PrinterImageable.width) / 2,
                y: (a4.height - a4PrinterImageable.height) / 2,
                width: a4PrinterImageable.width,
                height: a4PrinterImageable.height
            )
        )
        guard case let .pages(pages) = layoutCards(count: 12, sheet: a4HighMarginSheet, template: .pocketPage, booklet: true) else {
            return XCTFail("expected booklet to fit high-margin A4 printer")
        }
        XCTAssertEqual(pages.count, 1)
        let sheet = pages[0]
        XCTAssertEqual(sheet.targetPages.count, 4)
        XCTAssertEqual(sheet.cards.count, 12)

        for card in sheet.cards {
            XCTAssertGreaterThanOrEqual(card.rect.x, 0)
            XCTAssertGreaterThanOrEqual(card.rect.y, 0)
            XCTAssertLessThanOrEqual(card.rect.x + card.rect.width, a4HighMarginSheet.imageableRect.width + 0.001)
            XCTAssertLessThanOrEqual(card.rect.y + card.rect.height, a4HighMarginSheet.imageableRect.height + 0.001)
        }
        for mark in sheet.foldMarks {
            XCTAssertGreaterThanOrEqual(min(mark.x1, mark.x2), 0)
            XCTAssertGreaterThanOrEqual(min(mark.y1, mark.y2), 0)
            XCTAssertLessThanOrEqual(max(mark.x1, mark.x2), a4HighMarginSheet.imageableRect.width + 0.001)
            XCTAssertLessThanOrEqual(max(mark.y1, mark.y2), a4HighMarginSheet.imageableRect.height + 0.001)
        }
        // On a 10.39 mm top/bottom margin printer, y = 8.5 and y = 288.5 fall outside the printable area,
        // while the vertical right-trim lines (x = 15, 195) remain inside and all 12 cards sit un-clamped at 5.46 mm from the top fold.
        XCTAssertEqual(sheet.trimMarks.count, 2)
        for mark in sheet.trimMarks {
            XCTAssertGreaterThanOrEqual(min(mark.x1, mark.x2), 0)
            XCTAssertGreaterThanOrEqual(min(mark.y1, mark.y2), 0)
            XCTAssertLessThanOrEqual(max(mark.x1, mark.x2), a4HighMarginSheet.imageableRect.width + 0.001)
            XCTAssertLessThanOrEqual(max(mark.y1, mark.y2), a4HighMarginSheet.imageableRect.height + 0.001)
            for card in sheet.cards {
                XCTAssertFalse(card.rect.intersects(segment: mark))
            }
            for foldMark in sheet.foldMarks {
                XCTAssertFalse(mark.intersects(foldMark))
            }
        }

        // Physical fold line in imageable-relative y is (148.5 - imageableRect.y)
        let foldY = 148.5 - a4HighMarginSheet.imageableRect.y
        let frontCoverTopDist = foldY - (sheet.cards[0].rect.y + sheet.cards[0].rect.height)
        let insideLeftTopDist = sheet.cards[3].rect.y - foldY
        XCTAssertEqual(frontCoverTopDist, 5.46, accuracy: 0.01)
        XCTAssertEqual(insideLeftTopDist, 5.46, accuracy: 0.01)

        // US Letter (half-height 139.7 < 140), Landscape A4, and Portrait A5 cannot trim to a 90 × 140 mm booklet
        XCTAssertEqual(layoutCards(count: 1, page: letter, template: .pocketPage, booklet: true), .paperTooSmall)
        XCTAssertEqual(layoutCards(count: 1, page: a4Landscape, template: .pocketPage, booklet: true), .paperTooSmall)
        XCTAssertEqual(layoutCards(count: 1, page: PageMillimetres(width: 148, height: 210), template: .pocketPage, booklet: true), .paperTooSmall)
    }

    func testLayoutSummaryReportsBookletAndIgnoresBookletForDirectTemplates() {
        let bookletSummary = layoutSummary(count: 13, page: a4, template: .pocketPage, booklet: true)
        XCTAssertEqual(
            bookletSummary,
            PrintLayoutSummary(
                sheetColumns: 2,
                sheetRows: 2,
                sheetCount: 2,
                cardsPerSheet: 12,
                targetPagesPerSheet: 4,
                targetPageCount: 5,
                cardsPerTargetPage: 3,
                isBooklet: true
            )
        )

        let compactWithBooklet = layoutSummary(count: 10, page: a4, template: .compact, booklet: true)
        XCTAssertEqual(
            compactWithBooklet,
            PrintLayoutSummary(sheetColumns: 2, sheetRows: 5, sheetCount: 1, cardsPerSheet: 10, isBooklet: false)
        )

        XCTAssertNil(layoutSummary(count: 1, page: a4Landscape, template: .pocketPage, booklet: true))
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
