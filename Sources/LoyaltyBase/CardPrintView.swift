import AppKit
import LoyaltyBaseCore

final class CardPrintView: NSView {
    private let faces: [CardFace]
    private let configuredPrintInfo: NSPrintInfo
    private var pages: [PrintPage] = []
    private(set) var paperTooSmall = false

    init(faces: [CardFace], printInfo: NSPrintInfo) {
        self.faces = faces
        self.configuredPrintInfo = printInfo
        super.init(frame: NSRect(origin: .zero, size: printInfo.paperSize))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var pageHeader: NSAttributedString {
        NSAttributedString(string: "")
    }

    override var pageFooter: NSAttributedString {
        NSAttributedString(string: "")
    }

    // The paper-sized view origin is the bottom-left of the sheet, matching paperRect.
    override func locationOfPrintRect(_ rect: NSRect) -> NSPoint {
        .zero
    }

    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        let info = NSPrintOperation.current?.printInfo ?? configuredPrintInfo
        info.scalingFactor = 1
        info.horizontalPagination = .clip
        info.verticalPagination = .clip
        let paper = info.paperSize
        setFrameSize(paper)
        let imageable = info.imageablePageBounds
        let page = PageMillimetres(
            width: millimetres(fromPoints: imageable.width),
            height: millimetres(fromPoints: imageable.height)
        )
        switch layoutCards(count: faces.count, page: page) {
        case .paperTooSmall:
            paperTooSmall = true
            pages = []
            range.pointee = NSRange(location: 1, length: 0)
        case let .pages(laidOut):
            paperTooSmall = false
            pages = laidOut
            range.pointee = NSRange(location: 1, length: laidOut.count)
        }
        return true
    }

    override func rectForPage(_ page: Int) -> NSRect {
        guard pages.indices.contains(page - 1), !pages[page - 1].cards.isEmpty else {
            return .zero
        }
        let info = NSPrintOperation.current?.printInfo ?? configuredPrintInfo
        return NSRect(origin: .zero, size: info.paperSize)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let info = NSPrintOperation.current?.printInfo ?? configuredPrintInfo
        info.scalingFactor = 1
        let pageNumber = NSPrintOperation.current?.currentPage ?? 1
        let pageIndex = pageNumber - 1
        guard pages.indices.contains(pageIndex) else { return }
        let page = pages[pageIndex]
        guard !page.cards.isEmpty else { return }

        let imageable = info.imageablePageBounds
        let minX = imageable.minX
        let maxY = imageable.maxY
        var cardIndex = pages.prefix(pageIndex).reduce(0) { $0 + $1.cards.count }

        for placed in page.cards {
            guard faces.indices.contains(cardIndex) else { return }
            let rendered = renderCard(faces[cardIndex], pixelsPerMillimetre: 8)
            cardIndex += 1
            let rect = paperRect(placed.rect, imageableMinX: minX, imageableMaxY: maxY)
            context.saveGState()
            context.interpolationQuality = .high
            context.draw(
                rendered,
                in: CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
            )
            context.restoreGState()

            context.setStrokeColor(gray: 0, alpha: 1)
            context.setLineWidth(0.25)
            context.setLineCap(.butt)
            context.beginPath()
            for mark in placed.cropMarks {
                context.move(
                    to: CGPoint(
                        x: minX + points(fromMillimetres: mark.x1),
                        y: maxY - points(fromMillimetres: mark.y1)
                    )
                )
                context.addLine(
                    to: CGPoint(
                        x: minX + points(fromMillimetres: mark.x2),
                        y: maxY - points(fromMillimetres: mark.y2)
                    )
                )
            }
            context.strokePath()
        }
    }
}
