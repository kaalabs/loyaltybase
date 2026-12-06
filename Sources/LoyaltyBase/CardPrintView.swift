import AppKit
import LoyaltyBaseCore

enum PrintConfirmBlock {
    case paperTooSmall(PrintTemplate)
    case paperTooSmallForBooklet(PrintTemplate)
    case barcodesTooDense(PrintTemplate, [PrintBlock])
}

final class CardPrintPanel: NSPrintPanel {
    private let candidates: [PrintCandidate]
    private(set) var confirmBlock: PrintConfirmBlock?

    init(candidates: [PrintCandidate]) {
        self.candidates = candidates
        super.init()
        options.insert([.showsPreview, .showsPaperSize, .showsOrientation])
        options.remove(.showsScaling)
    }

    override func runModal(with printInfo: NSPrintInfo) -> Int {
        confirmBlock = nil
        let result = super.runModal(with: printInfo)
        guard result == NSApplication.ModalResponse.OK.rawValue else {
            return result
        }
        let template = printInfo.printTemplate
        let booklet = printInfo.isBookletEnabled
        let sheet = printInfo.printSheetMillimetres
        if case .paperTooSmall = layoutCards(count: candidates.count, sheet: sheet, template: template, booklet: booklet) {
            confirmBlock = booklet ? .paperTooSmallForBooklet(template) : .paperTooSmall(template)
            return NSApplication.ModalResponse.cancel.rawValue
        }
        let denseBlocks = printBlocks(candidates, template: template).filter(\.barcodeTooLong)
        if !denseBlocks.isEmpty {
            confirmBlock = .barcodesTooDense(template, denseBlocks)
            return NSApplication.ModalResponse.cancel.rawValue
        }
        PrintTemplatePreferences.selectedTemplate = template
        return result
    }
}

final class CardPrintView: NSView {
    private let faces: [CardFace]
    private let configuredPrintInfo: NSPrintInfo
    private var pages: [PrintPage] = []
    private(set) var paperTooSmall = false
    var onPageLayoutChange: (() -> Void)?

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
        let sheet = info.printSheetMillimetres
        let template = info.printTemplate
        let booklet = info.isBookletEnabled
        switch layoutCards(count: faces.count, sheet: sheet, template: template, booklet: booklet) {
        case .paperTooSmall:
            paperTooSmall = true
            pages = []
            range.pointee = NSRange(location: 1, length: 0)
        case let .pages(laidOut):
            paperTooSmall = false
            pages = laidOut
            range.pointee = NSRange(location: 1, length: laidOut.count)
        }
        onPageLayoutChange?()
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

        let template = info.printTemplate
        let imageable = info.imageablePageBounds
        let minX = imageable.minX
        let maxY = imageable.maxY
        var cardIndex = pages.prefix(pageIndex).reduce(0) { $0 + $1.cards.count }

        for placed in page.cards {
            guard faces.indices.contains(cardIndex) else { return }
            let rect = paperRect(placed.rect, imageableMinX: minX, imageableMaxY: maxY)
            drawCard(
                faces[cardIndex],
                in: CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height),
                template: template,
                rotation: placed.rotation,
                context: context
            )
            cardIndex += 1
            strokeMarks(placed.cropMarks, gray: 0, imageableMinX: minX, imageableMaxY: maxY, context: context)
        }

        for targetPage in page.targetPages {
            strokeMarks(targetPage.cropMarks, gray: 0, lineWidth: 0.25, imageableMinX: minX, imageableMaxY: maxY, context: context)
        }

        strokeMarks(page.foldMarks, gray: 0.55, lineWidth: 0.5, imageableMinX: minX, imageableMaxY: maxY, context: context)
        strokeMarks(page.trimMarks, gray: 0.25, lineWidth: 0.5, dashPattern: [4, 3], imageableMinX: minX, imageableMaxY: maxY, context: context)
    }

    private func strokeMarks(
        _ marks: [MillimetreSegment],
        gray: CGFloat,
        lineWidth: CGFloat = 0.25,
        dashPattern: [CGFloat] = [],
        imageableMinX minX: Double,
        imageableMaxY maxY: Double,
        context: CGContext
    ) {
        guard !marks.isEmpty else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(gray: gray, alpha: 1)
        context.setLineWidth(lineWidth)
        context.setLineCap(.butt)
        if !dashPattern.isEmpty {
            context.setLineDash(phase: 0, lengths: dashPattern)
        }
        context.beginPath()
        for mark in marks {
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
