import AppKit
import ImageIO
import LoyaltyBaseCore
import SwiftUI

@MainActor
final class LibrarySession: ObservableObject {
    @Published private(set) var cards: [StoredCard] = []
    let store: CardStore?
    let storeFailed: Bool

    init() {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            store = nil
            storeFailed = true
            return
        }
        let directory = base.appending(path: "LoyaltyBase", directoryHint: .isDirectory)
        do {
            store = try CardStore(directory: directory)
        } catch {
            store = nil
            storeFailed = true
            return
        }
        storeFailed = false
        cards = (try? store?.allCards()) ?? []
    }

    func reload() {
        guard let store else { return }
        guard let loaded = try? store.allCards() else { return }
        cards = loaded
    }
}

struct LibraryView: View {
    @ObservedObject var session: LibrarySession
    @State private var selection = Set<UUID>()
    @State private var showingEditor = false
    @State private var editorModel = EditorModel()
    @State private var replacingID: UUID?
    @State private var editorIdentity = UUID()
    @State private var confirmDelete = false

    var body: some View {
        Group {
            if session.storeFailed {
                Text(Copy.saveFailed)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if session.cards.isEmpty {
                VStack(spacing: 12) {
                    Text(Copy.emptyLibrary)
                    Button("New", action: openNew)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .toolbar { libraryToolbar }
            } else {
                NavigationSplitView {
                    List(selection: $selection) {
                        ForEach(session.cards, id: \.id) { card in
                            row(card)
                                .tag(card.id)
                        }
                    }
                    .navigationSplitViewColumnWidth(min: 240, ideal: 300)
                } detail: {
                    if let card = selectedCards.first {
                        detail(for: card)
                    }
                }
                .toolbar { libraryToolbar }
            }
        }
        .frame(minWidth: 760, minHeight: 480)
        .confirmationDialog(
            deleteConfirmation(programNames: selectedCards.map(\.programName)),
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive, action: deleteSelected)
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $showingEditor, onDismiss: { session.reload() }) {
            if let store = session.store {
                EditorSheet(editor: $editorModel, store: store, replacing: replacingID) { savedID in
                    session.reload()
                    if let savedID {
                        selection = [savedID]
                    }
                    showingEditor = false
                }
                .id(editorIdentity)
            }
        }
    }

    @ToolbarContentBuilder
    private var libraryToolbar: some ToolbarContent {
        ToolbarItemGroup {
            Button("New", action: openNew)
            Button("Delete") {
                guard !selectedCards.isEmpty else { return }
                confirmDelete = true
            }
            .disabled(selectedCards.isEmpty)
            Button("Print", action: printSelected)
                .disabled(!isPrintEligible(printCandidates))
        }
    }

    private var selectedCards: [StoredCard] {
        session.cards.filter { selection.contains($0.id) }
    }

    private var printCandidates: [PrintCandidate] {
        guard let store = session.store else { return [] }
        return selectedCards.map { card in
            PrintCandidate(
                programName: card.programName,
                memberName: card.memberName,
                imageAvailable: store.imageIsReadable(filename: card.imageFilename),
                displayNumber: card.displayNumber
            )
        }
    }

    private func row(_ card: StoredCard) -> some View {
        HStack(spacing: 8) {
            thumbnail(for: card, width: 85.60)
            VStack(alignment: .leading, spacing: 2) {
                Text(card.programName)
                Text(card.memberName)
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture(count: 2).onEnded { openChange(card) })
    }

    private func detail(for card: StoredCard) -> some View {
        let blocks = printBlocks(printCandidates)
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                preview(for: card)
                Button("Change") { openChange(card) }
                Text(card.programName)
                    .textSelection(.enabled)
                Text(card.displayNumber)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                if let expiry = card.expiryDisplay {
                    Text(expiry)
                        .textSelection(.enabled)
                }
                Text(Copy.privateNote)
                Text(card.note)
                    .textSelection(.enabled)
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(block.programName) — \(block.memberName)")
                        if block.imageMissing {
                            Text(Copy.imageMissing)
                        }
                        if block.barcodeTooLong {
                            Text(Copy.barcodeTooLong)
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func preview(for card: StoredCard) -> some View {
        if let picture = picture(for: card) {
            ID1Thumbnail(image: renderedCard(picture: picture, card: card), width: 360)
        } else {
            ID1Thumbnail(image: nil, width: 360)
        }
    }

    private func renderedCard(picture: CGImage, card: StoredCard) -> CGImage {
        let face = CardFace(
            image: picture,
            memberName: card.memberName,
            expiryDisplay: card.expiryDisplay,
            displayNumber: card.displayNumber
        )
        return renderCard(face, pixelsPerMillimetre: 8)
    }

    private func thumbnail(for card: StoredCard, width: CGFloat) -> some View {
        ID1Thumbnail(image: picture(for: card), width: width)
    }

    private func picture(for card: StoredCard) -> CGImage? {
        guard let store = session.store else { return nil }
        return cardPicture(store: store, filename: card.imageFilename)
    }

    private func openNew() {
        guard session.store != nil else { return }
        editorIdentity = UUID()
        editorModel = EditorModel()
        replacingID = nil
        showingEditor = true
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
            note: card.note
        )
        let url = store.imageURL(filename: card.imageFilename)
        if let data = try? Data(contentsOf: url) {
            model.chosen = prepareImage(data)
        }
        editorIdentity = UUID()
        editorModel = model
        replacingID = card.id
        showingEditor = true
    }

    private func deleteSelected() {
        guard let store = session.store else { return }
        let ids = selectedCards.map(\.id)
        guard !ids.isEmpty else { return }
        do {
            try store.delete(ids: ids)
            selection.subtract(ids)
            session.reload()
        } catch {
            session.reload()
        }
    }

    private func printSelected() {
        guard session.store != nil else { return }
        let chosen = selectedCards
        guard isPrintEligible(printCandidates), !chosen.isEmpty else { return }
        var faces: [CardFace] = []
        faces.reserveCapacity(chosen.count)
        for card in chosen {
            guard let image = picture(for: card) else { return }
            faces.append(CardFace(
                image: image,
                memberName: card.memberName,
                expiryDisplay: card.expiryDisplay,
                displayNumber: card.displayNumber
            ))
        }
        guard faces.count == chosen.count else { return }
        let printInfo = NSPrintInfo.shared.copy() as! NSPrintInfo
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
        let view = CardPrintView(faces: faces, printInfo: printInfo)
        let operation = NSPrintOperation(view: view, printInfo: printInfo)
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        operation.run()
        if view.paperTooSmall {
            let alert = NSAlert()
            alert.messageText = Copy.paperTooSmall
            alert.runModal()
        }
    }
}

struct ID1Thumbnail: View {
    var image: CGImage?
    var width: CGFloat

    var body: some View {
        let height = width * 53.98 / 85.60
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
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          CGImageSourceGetCount(source) > 0 else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

@MainActor
func cardPicture(store: CardStore, filename: String) -> CGImage? {
    let url = store.imageURL(filename: filename)
    guard let data = try? Data(contentsOf: url) else { return nil }
    return cgImage(from: data)
}
