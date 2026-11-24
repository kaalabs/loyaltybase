import CoreGraphics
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
