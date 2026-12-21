import AppKit
import LoyaltyBaseCore
import OSLog
import SwiftUI

private let libraryLogger = Logger(subsystem: "app.loyaltybase.LoyaltyBase", category: "CardStore")

private struct RenderCacheKey: Hashable {
    var id: UUID
    var imageFilename: String
    var memberName: String
    var expiryDisplay: String?
    var displayNumber: String
    var template: CardTemplate
}

@MainActor
final class LibrarySession: ObservableObject {
    @Published private(set) var cards: [StoredCard] = []
    @Published var errorMessage: String?
    @Published var canPrint = false
    let store: CardStore?
    let storeFailed: Bool
    let storeFailureMessage: String?

    var onNewCard: (() -> Void)?
    var onPrint: (() -> Void)?

    private var imageCache: [String: CGImage?] = [:]
    private var readableCache: [String: Bool] = [:]
    private var renderedCache: [RenderCacheKey: CGImage] = [:]

    init() {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            store = nil
            storeFailed = true
            storeFailureMessage = Copy.storeLoadFailed
            return
        }
        let directory = base.appending(path: "LoyaltyBase", directoryHint: .isDirectory)
        let opened: CardStore
        do {
            opened = try CardStore(directory: directory)
        } catch CardStoreError.newerDatabaseSchema(let found, let supported) {
            libraryLogger.error("Refusing to open store with newer schema version \(found) (supported: \(supported))")
            store = nil
            storeFailed = true
            storeFailureMessage = Copy.storeNewerSchema
            return
        } catch {
            libraryLogger.error("Failed to open CardStore: \(error.localizedDescription, privacy: .public)")
            store = nil
            storeFailed = true
            storeFailureMessage = Copy.storeLoadFailed
            return
        }
        store = opened
        do {
            cards = try opened.allCards()
            storeFailed = false
            storeFailureMessage = nil
        } catch {
            libraryLogger.error("Failed to read cards from CardStore: \(error.localizedDescription, privacy: .public)")
            cards = []
            storeFailed = true
            storeFailureMessage = Copy.storeLoadFailed
        }
    }

    func reload() {
        guard let store else { return }
        imageCache.removeAll()
        readableCache.removeAll()
        renderedCache.removeAll()
        do {
            cards = try store.allCards()
        } catch {
            errorMessage = Copy.storeLoadFailed
        }
    }

    func moveCards(fromOffsets source: IndexSet, toOffset destination: Int) {
        guard let store else { return }
        var reordered = cards
        reordered.move(fromOffsets: source, toOffset: destination)
        let orderedIDs = reordered.map(\.id)
        guard orderedIDs != cards.map(\.id) else { return }
        do {
            try store.reorderCards(orderedIDs: orderedIDs)
            cards = try store.allCards()
        } catch {
            errorMessage = Copy.reorderFailed
        }
    }

    func triggerNewCard() {
        onNewCard?()
    }

    func triggerPrint() {
        onPrint?()
    }

    func isImageReadable(filename: String) -> Bool {
        if let cached = readableCache[filename] {
            return cached
        }
        guard let store else { return false }
        let readable = store.imageIsReadable(filename: filename)
        readableCache[filename] = readable
        return readable
    }

    func picture(filename: String) -> CGImage? {
        if let cached = imageCache[filename] {
            return cached
        }
        guard let store else { return nil }
        let decoded = cardPicture(store: store, filename: filename)
        imageCache[filename] = decoded
        return decoded
    }

    func renderedCard(for card: StoredCard) -> CGImage? {
        let key = RenderCacheKey(
            id: card.id,
            imageFilename: card.imageFilename,
            memberName: card.memberName,
            expiryDisplay: card.expiryDisplay,
            displayNumber: card.displayNumber,
            template: card.template
        )
        if let cached = renderedCache[key] {
            return cached
        }
        guard let picture = picture(filename: card.imageFilename) else { return nil }
        let face = CardFace(
            image: picture,
            memberName: card.memberName,
            expiryDisplay: card.expiryDisplay,
            displayNumber: card.displayNumber,
            template: card.template
        )
        let rendered = renderCard(face, pixelsPerMillimetre: 8)
        renderedCache[key] = rendered
        return rendered
    }
}

private struct EditorRequest: Identifiable {
    let id = UUID()
    let initialModel: EditorModel
    let replacingID: UUID?
}

struct LibraryView: View {
    @ObservedObject var session: LibrarySession
    @State private var selection = Set<UUID>()
    @State private var hoveredCardID: UUID?
    @State private var editorRequest: EditorRequest?
    @State private var confirmDelete = false
    @State private var pendingDeleteCards: [StoredCard] = []
    @State private var preferredPrintTemplate = PrintTemplatePreferences.selectedTemplate

    var body: some View {
        let selected = selectedCards
        let candidates = printCandidates(for: selected)
        let eligible = isPrintActionAvailable(candidates)
        Group {
            if session.storeFailed {
                Text(session.storeFailureMessage ?? Copy.storeLoadFailed)
                    .multilineTextAlignment(.center)
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if session.cards.isEmpty {
                VStack(spacing: 12) {
                    Text(Copy.emptyLibrary)
                        .foregroundStyle(.secondary)
                    Button("New", action: openNew)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .toolbar { libraryToolbar(selected: selected, eligible: eligible) }
            } else {
                NavigationSplitView {
                    List(selection: $selection) {
                        ForEach(session.cards, id: \.id) { card in
                            row(card)
                                .tag(card.id)
                                .onHover { hovering in
                                    if hovering {
                                        hoveredCardID = card.id
                                    } else if hoveredCardID == card.id {
                                        hoveredCardID = nil
                                    }
                                }
                        }
                        .onMove(perform: moveCards)
                    }
                    .onDeleteCommand {
                        requestDelete(selectedCards)
                    }
                    .contextMenu(forSelectionType: UUID.self, menu: { ids in
                        let targets = cards(for: ids)
                        if targets.count == 1, let card = targets.first {
                            Button("Change") { openChange(card) }
                        }
                        if !targets.isEmpty {
                            Button("Print") { printCards(targets) }
                                .disabled(!isPrintActionAvailable(printCandidates(for: targets)))
                            Divider()
                            Button("Delete", role: .destructive) {
                                requestDelete(targets)
                            }
                        }
                    }, primaryAction: { ids in
                        guard let card = primaryActionCard(for: ids) else { return }
                        openChange(card)
                    })
                    .navigationSplitViewColumnWidth(min: 240, ideal: 300)
                } detail: {
                    if let card = selected.first {
                        detail(for: card, selectedCount: selected.count, candidates: candidates)
                    } else {
                        ContentUnavailableView("Select a card", systemImage: "creditcard")
                    }
                }
                .toolbar { libraryToolbar(selected: selected, eligible: eligible) }
            }
        }
        .frame(minWidth: 760, minHeight: 480)
        .onAppear {
            preferredPrintTemplate = PrintTemplatePreferences.selectedTemplate
            syncCommandHandlers(eligible: eligible)
        }
        .onReceive(NotificationCenter.default.publisher(for: .loyaltyBasePrintTemplateChanged)) { _ in
            preferredPrintTemplate = PrintTemplatePreferences.selectedTemplate
        }
        .onChange(of: selection) { _, _ in
            syncCommandHandlers(eligible: isPrintActionAvailable(printCandidates))
        }
        .onChange(of: session.cards) { _, _ in
            let validIDs = Set(session.cards.map(\.id))
            selection.formIntersection(validIDs)
            syncCommandHandlers(eligible: isPrintActionAvailable(printCandidates))
        }
        .confirmationDialog(
            deleteConfirmation(programNames: pendingDeleteCards.map(\.programName)),
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive, action: deletePending)
            Button("Cancel", role: .cancel) {
                pendingDeleteCards = []
            }
        }
        .alert(
            session.errorMessage ?? "",
            isPresented: Binding(
                get: { session.errorMessage != nil },
                set: { if !$0 { session.errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                session.errorMessage = nil
            }
        }
        .sheet(item: $editorRequest, onDismiss: { session.reload() }) { request in
            if let store = session.store {
                EditorSheet(
                    initialModel: request.initialModel,
                    store: store,
                    replacing: request.replacingID
                ) { savedID in
                    session.reload()
                    if let savedID {
                        selection = [savedID]
                    }
                    editorRequest = nil
                }
            }
        }
    }

    private func syncCommandHandlers(eligible: Bool) {
        session.onNewCard = { openNew() }
        session.onPrint = { printSelected() }
        if session.canPrint != eligible {
            session.canPrint = eligible
        }
    }

    @ToolbarContentBuilder
    private func libraryToolbar(selected: [StoredCard], eligible: Bool) -> some ToolbarContent {
        ToolbarItemGroup {
            Button("New", action: openNew)
            Button("Delete") {
                requestDelete(selected)
            }
            .disabled(selected.isEmpty)
            Button("Print", action: printSelected)
                .disabled(!eligible)
        }
    }

    private var selectedCards: [StoredCard] {
        cards(for: selection)
    }

    private func cards(for ids: Set<UUID>) -> [StoredCard] {
        session.cards.filter { ids.contains($0.id) }
    }

    private func primaryActionCard(for ids: Set<UUID>) -> StoredCard? {
        if ids.count == 1, let id = ids.first {
            return session.cards.first { $0.id == id }
        }
        if let hoveredCardID, ids.contains(hoveredCardID),
           let hovered = session.cards.first(where: { $0.id == hoveredCardID }) {
            return hovered
        }
        return session.cards.first { ids.contains($0.id) }
    }

    private var printCandidates: [PrintCandidate] {
        printCandidates(for: selectedCards)
    }

    private func printCandidates(for cards: [StoredCard]) -> [PrintCandidate] {
        guard session.store != nil else { return [] }
        return cards.map { card in
            PrintCandidate(
                programName: card.programName,
                memberName: card.memberName,
                imageAvailable: session.isImageReadable(filename: card.imageFilename),
                displayNumber: card.displayNumber,
                template: card.template
            )
        }
    }

    private func moveCards(fromOffsets source: IndexSet, toOffset destination: Int) {
        session.moveCards(fromOffsets: source, toOffset: destination)
    }

    private func row(_ card: StoredCard) -> some View {
        HStack(spacing: 8) {
            thumbnail(for: card, width: 85.60)
            VStack(alignment: .leading, spacing: 2) {
                Text(card.programName)
                Text(card.memberName)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Image(systemName: "line.3.horizontal")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .opacity(hoveredCardID == card.id ? 1 : 0.35)
                .accessibilityHidden(true)
        }
        .help("Drag to reorder cards for printing")
    }

    private func detail(for card: StoredCard, selectedCount: Int, candidates: [PrintCandidate]) -> some View {
        let blocks = printBlocks(candidates, template: PrintTemplate.widest())
        let preferredDenseBlocks = printBlocks(candidates, template: preferredPrintTemplate).filter(\.barcodeTooLong)
        let compatible = compatibleTemplates(for: candidates)
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if selectedCount > 1 {
                    Text("Showing first of \(selectedCount) selected cards")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                preview(for: card)
                Button("Change") { openChange(card) }
                Text(card.programName)
                    .font(.title2.weight(.semibold))
                    .textSelection(.enabled)
                Text(card.displayNumber)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                if let expiry = card.expiryDisplay {
                    Text(expiry)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if !card.note.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(Copy.privateNote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(card.note)
                            .textSelection(.enabled)
                    }
                }
                if !blocks.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                            VStack(alignment: .leading, spacing: 2) {
                                Label("\(block.programName) — \(block.memberName)", systemImage: "exclamationmark.triangle.fill")
                                    .font(.callout.weight(.medium))
                                if block.imageMissing {
                                    Text(Copy.imageMissing)
                                        .font(.callout)
                                }
                                if block.barcodeTooLong {
                                    Text(Copy.barcodeTooLong)
                                        .font(.callout)
                                }
                            }
                            .foregroundStyle(.red)
                        }
                    }
                    .padding(.top, 4)
                } else if !preferredDenseBlocks.isEmpty, !compatible.isEmpty {
                    let alternatives = compatible.map(\.name).joined(separator: " or ")
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Too dense for \(preferredPrintTemplate.name)", systemImage: "info.circle")
                            .font(.callout.weight(.medium))
                        Text("Choose \(alternatives) when printing.")
                            .font(.callout)
                    }
                    .foregroundStyle(.orange)
                    .padding(.top, 4)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func preview(for card: StoredCard) -> some View {
        ID1Thumbnail(image: session.renderedCard(for: card), width: 360)
    }

    private func thumbnail(for card: StoredCard, width: CGFloat) -> some View {
        ID1Thumbnail(image: session.picture(filename: card.imageFilename), width: width)
    }

    private func openNew() {
        guard session.store != nil else { return }
        editorRequest = EditorRequest(initialModel: EditorModel(), replacingID: nil)
    }

    private func openChange(_ card: StoredCard) {
        guard let store = session.store else { return }
        var model = EditorModel()
        model.draft = CardDraft(
            programName: card.programName,
            memberName: card.memberName,
            cardNumber: card.cardNumber,
            expiryMonth: card.expiryMonth,
            expiryYear: card.expiryYear,
            note: card.note,
            template: card.template
        )
        let url = store.imageURL(filename: card.imageFilename)
        if let data = try? Data(contentsOf: url) {
            model.chosen = prepareImage(data)
        }
        editorRequest = EditorRequest(initialModel: model, replacingID: card.id)
    }

    private func requestDelete(_ targets: [StoredCard]) {
        guard !targets.isEmpty else { return }
        pendingDeleteCards = targets
        confirmDelete = true
    }

    private func deletePending() {
        guard let store = session.store else { return }
        let ids = pendingDeleteCards.map(\.id)
        pendingDeleteCards = []
        guard !ids.isEmpty else { return }
        do {
            try store.delete(ids: ids)
            selection.subtract(ids)
            session.reload()
        } catch {
            session.reload()
            session.errorMessage = Copy.deleteFailed
        }
    }

    private func printSelected() {
        printCards(selectedCards)
    }

    private func printCards(_ chosen: [StoredCard]) {
        guard let store = session.store else { return }
        let candidates = printCandidates(for: chosen)
        guard isPrintActionAvailable(candidates), !chosen.isEmpty else { return }
        var faces: [CardFace] = []
        faces.reserveCapacity(chosen.count)
        for card in chosen {
            // Re-read fresh from disk at print time so a newly missing file is caught accurately.
            guard let image = cardPicture(store: store, filename: card.imageFilename) else {
                session.reload()
                session.errorMessage = Copy.imageMissing
                return
            }
            faces.append(CardFace(
                image: image,
                memberName: card.memberName,
                expiryDisplay: card.expiryDisplay,
                displayNumber: card.displayNumber,
                template: card.template
            ))
        }
        guard faces.count == chosen.count else { return }
        let printInfo = NSPrintInfo.shared.copy() as! NSPrintInfo
        printInfo.applyCardPrinterPreset()
        printInfo.scalingFactor = 1
        printInfo.horizontalPagination = .clip
        printInfo.verticalPagination = .clip
        printInfo.isHorizontallyCentered = false
        printInfo.isVerticallyCentered = false
        printInfo.topMargin = 0
        printInfo.bottomMargin = 0
        printInfo.leftMargin = 0
        printInfo.rightMargin = 0
        printInfo.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] = false
        let initialTemplate = PrintTemplatePreferences.selectedTemplate
        printInfo.printTemplate = initialTemplate
        printInfo.isBookletEnabled = false

        let view = CardPrintView(faces: faces, printInfo: printInfo)
        let operation = NSPrintOperation(view: view, printInfo: printInfo)
        let panel = CardPrintPanel(candidates: candidates)
        panel.options = operation.printPanel.options
            .union([.showsPreview, .showsPaperSize, .showsOrientation])
            .subtracting([.showsScaling])
        let accessoryController = PrintTemplateAccessoryController(
            candidates: candidates,
            initialTemplate: initialTemplate
        )
        panel.addAccessoryController(accessoryController)
        view.onPageLayoutChange = { [weak accessoryController] in
            accessoryController?.refreshForCurrentPage()
        }
        operation.printPanel = panel
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        operation.run()

        if let block = panel.confirmBlock {
            let alert = NSAlert()
            switch block {
            case let .paperTooSmall(template):
                alert.messageText = Copy.paperTooSmallForTemplate
                alert.informativeText = "Selected template: \(template.menuTitle)."
            case let .paperTooSmallForBooklet(template):
                alert.messageText = Copy.paperTooSmallForBooklet
                alert.informativeText = "Selected template: \(template.menuTitle) (Folded booklet)."
            case let .barcodesTooDense(template, blocks):
                alert.messageText = Copy.barcodeTooDenseForTemplate
                let affected = blocks.map { "\($0.programName) — \($0.memberName)" }.joined(separator: "\n")
                let compatible = compatibleTemplates(for: candidates).map(\.name).joined(separator: " or ")
                if compatible.isEmpty {
                    alert.informativeText = "Selected template: \(template.name).\n\n\(affected)"
                } else {
                    alert.informativeText = "Selected template: \(template.name). Choose \(compatible).\n\n\(affected)"
                }
            }
            alert.runModal()
        }
    }
}

struct ID1Thumbnail: View {
    var image: CGImage?
    var width: CGFloat

    var body: some View {
        let height = width * printCardHeightMillimetres / printCardWidthMillimetres
        Group {
            if let image {
                Image(nsImage: NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)))
                    .resizable()
                    .scaledToFill()
            } else {
                Color.gray
            }
        }
        .frame(width: width, height: height)
        .clipped()
    }
}

func cgImage(from data: Data) -> CGImage? {
    decodeImage(data)
}

@MainActor
func cardPicture(store: CardStore, filename: String) -> CGImage? {
    let url = store.imageURL(filename: filename)
    guard let data = try? Data(contentsOf: url) else { return nil }
    return cgImage(from: data)
}
