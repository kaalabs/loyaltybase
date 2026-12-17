import AppKit
import LoyaltyBaseCore

final class PrintTemplateAccessoryController: NSViewController, NSPrintPanelAccessorizing {
    private let templates: [PrintTemplate]
    private let candidates: [PrintCandidate]

    @objc dynamic var selectedTemplateID: String
    @objc dynamic var bookletEnabled = false

    private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let bookletCheckbox = NSButton(checkboxWithTitle: "Print as folded booklet", target: nil, action: nil)
    private let summaryLabel = NSTextField(wrappingLabelWithString: "")
    private let warningLabel = NSTextField(wrappingLabelWithString: "")

    init(
        candidates: [PrintCandidate],
        initialTemplate: PrintTemplate,
        templates: [PrintTemplate] = PrintTemplate.builtIn
    ) {
        self.candidates = candidates
        self.templates = templates.isEmpty ? PrintTemplate.builtIn : templates
        self.selectedTemplateID = PrintTemplate.resolve(id: initialTemplate.id, in: self.templates).id
        super.init(nibName: nil, bundle: nil)
        self.title = "Card Template"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    var currentTemplate: PrintTemplate {
        PrintTemplate.resolve(id: selectedTemplateID, in: templates)
    }

    override var representedObject: Any? {
        didSet {
            if let printInfo = representedObject as? NSPrintInfo {
                let template = currentTemplate
                printInfo.printTemplate = template
                printInfo.isBookletEnabled = bookletEnabled && template.supportsBooklet
            }
            refreshStatus()
        }
    }

    override func loadView() {
        let root = NSView(frame: .zero)
        root.translatesAutoresizingMaskIntoConstraints = false

        let templateCaption = NSTextField(labelWithString: "Template:")
        templateCaption.font = .systemFont(ofSize: NSFont.systemFontSize)
        templateCaption.setContentHuggingPriority(.required, for: .horizontal)

        popup.removeAllItems()
        for template in templates {
            popup.addItem(withTitle: template.menuTitle)
            popup.lastItem?.representedObject = template.id
        }
        selectPopupItem(for: selectedTemplateID)
        popup.target = self
        popup.action = #selector(templateSelectionChanged(_:))
        popup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let pickerRow = NSStackView(views: [templateCaption, popup])
        pickerRow.orientation = .horizontal
        pickerRow.alignment = .firstBaseline
        pickerRow.spacing = 8

        bookletCheckbox.target = self
        bookletCheckbox.action = #selector(bookletSelectionChanged(_:))
        bookletCheckbox.state = .off
        bookletCheckbox.toolTip = "Arrange 4 pocket pages per A4 sheet so folding each sheet twice in half and nesting them in order forms a single upright booklet."

        summaryLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.maximumNumberOfLines = 0

        warningLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        warningLabel.textColor = .systemRed
        warningLabel.maximumNumberOfLines = 0
        warningLabel.isHidden = true

        let stack = NSStackView(views: [pickerRow, bookletCheckbox, summaryLabel, warningLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8),
            pickerRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            summaryLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            warningLabel.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])

        self.view = root
        refreshStatus()
    }

    func refreshForCurrentPage() {
        refreshStatus()
    }

    func localizedSummaryItems() -> [[NSPrintPanel.AccessorySummaryKey: String]] {
        var items: [[NSPrintPanel.AccessorySummaryKey: String]] = [
            [
                .itemName: "Card Template",
                .itemDescription: currentTemplate.menuTitle
            ]
        ]
        if currentTemplate.supportsBooklet {
            items.append([
                .itemName: "Booklet Form",
                .itemDescription: bookletEnabled ? "Folded booklet (trim right & bottom to pocket size)" : "Off"
            ])
        }
        return items
    }

    func keyPathsForValuesAffectingPreview() -> Set<String> {
        ["selectedTemplateID", "bookletEnabled"]
    }

    @objc private func templateSelectionChanged(_ sender: NSPopUpButton) {
        guard let id = sender.selectedItem?.representedObject as? String else { return }
        let chosen = PrintTemplate.resolve(id: id, in: templates)
        let nextBooklet = chosen.supportsBooklet ? bookletEnabled : false
        // Update NSPrintInfo before triggering KVO preview refresh so CardPrintView reads the new template.
        if let printInfo = representedObject as? NSPrintInfo {
            printInfo.printTemplate = chosen
            printInfo.isBookletEnabled = nextBooklet
        }
        if bookletEnabled != nextBooklet {
            bookletEnabled = nextBooklet
        }
        selectedTemplateID = chosen.id
        refreshStatus()
    }

    @objc private func bookletSelectionChanged(_ sender: NSButton) {
        let enabled = currentTemplate.supportsBooklet && sender.state == .on
        // Update NSPrintInfo before triggering KVO preview refresh so CardPrintView reads the booklet setting.
        if let printInfo = representedObject as? NSPrintInfo {
            printInfo.isBookletEnabled = enabled
        }
        bookletEnabled = enabled
        refreshStatus()
    }

    private func selectPopupItem(for id: String) {
        if let index = templates.firstIndex(where: { $0.id == id }) {
            popup.selectItem(at: index)
        } else {
            popup.selectItem(at: 0)
        }
    }

    private func refreshStatus() {
        let template = currentTemplate
        selectPopupItem(for: template.id)

        let supportsBooklet = template.supportsBooklet
        let activeBooklet = supportsBooklet && bookletEnabled
        bookletCheckbox.isEnabled = supportsBooklet
        bookletCheckbox.state = activeBooklet ? .on : .off
        bookletCheckbox.title = supportsBooklet
            ? "Print as folded booklet"
            : "Print as folded booklet (Pocket Page only)"

        let summaryText: String
        var warnings: [String] = []

        if let printInfo = representedObject as? NSPrintInfo {
            let sheet = printInfo.printSheetMillimetres
            if let summary = layoutSummary(count: candidates.count, sheet: sheet, template: template, booklet: activeBooklet) {
                summaryText = formatLayoutSummary(summary, template: template)
            } else if activeBooklet {
                summaryText = "Does not fit as a 4-page folded booklet on current paper at real size."
                warnings.append(Copy.paperTooSmallForBooklet)
            } else {
                summaryText = "Does not fit on current paper at real size."
                warnings.append(Copy.paperTooSmallForTemplate)
            }
        } else {
            summaryText = template.dimensionsDescription
        }

        let denseBlocks = printBlocks(candidates, template: template).filter(\.barcodeTooLong)
        if !denseBlocks.isEmpty {
            warnings.append(formatBarcodeDensityWarning(blocks: denseBlocks, template: template))
        }

        summaryLabel.stringValue = summaryText
        if warnings.isEmpty {
            warningLabel.stringValue = ""
            warningLabel.isHidden = true
        } else {
            warningLabel.stringValue = warnings.joined(separator: "\n")
            warningLabel.isHidden = false
        }
    }

    private func formatLayoutSummary(_ summary: PrintLayoutSummary, template: PrintTemplate) -> String {
        let sheetWord = summary.sheetCount == 1 ? "sheet" : "sheets"
        if let pagesPerSheet = summary.targetPagesPerSheet,
           let cardsPerPage = summary.cardsPerTargetPage {
            let pageWord = pagesPerSheet == 1 ? "page" : "pages"
            let cardWord = cardsPerPage == 1 ? "card" : "cards"
            if summary.isBooklet {
                let instructions = summary.sheetCount > 1
                    ? "Fold each sheet horizontally (blank sides together), then vertically, nest in order (sheet 1 outside), and trim right & bottom edges."
                    : "Fold horizontally (blank sides together), then vertically, and trim right & bottom edges."
                return "Booklet: \(pagesPerSheet) \(pageWord)/sheet (2 × 2) • \(cardsPerPage) \(cardWord)/page • \(summary.sheetCount) \(sheetWord)\n\(instructions)"
            }
            return "\(pagesPerSheet) template \(pageWord)/sheet (\(summary.sheetColumns) × \(summary.sheetRows)) • \(cardsPerPage) \(cardWord)/page • \(summary.sheetCount) \(sheetWord)"
        }
        let cardWord = summary.cardsPerSheet == 1 ? "card" : "cards"
        return "\(summary.cardsPerSheet) \(cardWord)/sheet (\(summary.sheetColumns) × \(summary.sheetRows)) • \(summary.sheetCount) \(sheetWord)"
    }

    private func formatBarcodeDensityWarning(blocks: [PrintBlock], template: PrintTemplate) -> String {
        let names = blocks.prefix(2).map { "\($0.programName) — \($0.memberName)" }
        let suffix = blocks.count > 2 ? " and \(blocks.count - 2) more" : ""
        let compatible = compatibleTemplates(for: candidates, in: templates)
        let suggestion: String
        if compatible.isEmpty {
            suggestion = Copy.barcodeTooLong
        } else {
            let list = compatible.map(\.name).joined(separator: " or ")
            suggestion = "Choose \(list)."
        }
        return "Barcode too dense for \(template.name): \(names.joined(separator: ", "))\(suffix). \(suggestion)"
    }
}
