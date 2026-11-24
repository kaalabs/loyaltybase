import LoyaltyBaseCore
import SwiftUI

@MainActor
final class SearchGate {
    private(set) var generation = 0
    var task: Task<Void, Never>?

    func advance() -> Int {
        task?.cancel()
        generation += 1
        return generation
    }
}

struct EditorSheet: View {
    @Binding var editor: EditorModel
    var store: CardStore
    var replacing: UUID?
    var onClose: (UUID?) -> Void

    @State private var monthText: String
    @State private var yearText: String
    @State private var saveMessage: String?
    @State private var searchGate = SearchGate()

    init(editor: Binding<EditorModel>, store: CardStore, replacing: UUID?, onClose: @escaping (UUID?) -> Void) {
        _editor = editor
        self.store = store
        self.replacing = replacing
        self.onClose = onClose
        let draft = editor.wrappedValue.draft
        _monthText = State(initialValue: draft.expiryMonth.map(String.init) ?? "")
        _yearText = State(initialValue: draft.expiryYear.map(String.init) ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                TextField("Program name", text: $editor.draft.programName)
                Button("Search", action: startSearch)
                    .disabled(editor.draft.programName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            TextField("Member name", text: $editor.draft.memberName)
            TextField("Card number", text: $editor.draft.cardNumber)
                .autocorrectionDisabled()
            HStack {
                TextField("Expiry month", text: $monthText)
                TextField("Expiry year", text: $yearText)
            }
            Text(Copy.privateNote)
            TextField(Copy.privateNote, text: $editor.draft.note, axis: .vertical)
                .lineLimit(3...6)
            if let message = editor.validationMessage {
                Text(message)
            }
            if let message = editor.searchMessage {
                Text(message)
            }
            if let saveMessage {
                Text(saveMessage)
            }
            if let chosen = editor.chosen, let image = cgImage(from: chosen.data) {
                ID1Thumbnail(image: image, width: 180)
                    .overlay(Rectangle().stroke(Color.accentColor, lineWidth: 3))
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12)], spacing: 12) {
                    ForEach(Array(editor.slots.enumerated()), id: \.offset) { _, slot in
                        slotButton(slot)
                    }
                }
                .padding(.vertical, 4)
            }
            HStack {
                Spacer()
                Button("Cancel", action: cancel)
                Button("Save", action: save)
                    .disabled(!editor.canSave)
            }
        }
        .padding(20)
        .frame(minWidth: 560, minHeight: 640)
        .onChange(of: monthText) { _, _ in
            applyExpiryTexts()
        }
        .onChange(of: yearText) { _, _ in
            applyExpiryTexts()
        }
        .onDisappear {
            searchGate.task?.cancel()
        }
    }

    private func slotButton(_ slot: DownloadSlot) -> some View {
        let preparedImage = slot.prepared.flatMap { cgImage(from: $0.data) }
        let chosen = slot.prepared != nil && slot.prepared == editor.chosen
        return Button {
            mutate { $0.choose(url: slot.result.imageURL) }
        } label: {
            ID1Thumbnail(image: preparedImage, width: 140)
                .overlay {
                    if chosen {
                        Rectangle().stroke(Color.accentColor, lineWidth: 3)
                    }
                }
        }
        .buttonStyle(.plain)
        .disabled(slot.prepared == nil)
        .accessibilityLabel(slot.result.title)
    }

    private func startSearch() {
        let generation = searchGate.advance()
        let token: String
        do {
            token = try KeychainTokenStore(
                service: BraveTokenKeychain.service,
                account: BraveTokenKeychain.account
            ).readToken()
        } catch {
            mutate { $0.searchMessage = Copy.keychainFailed }
            return
        }
        var model = editor
        guard let request = model.beginSearch(token: token) else {
            editor = model
            return
        }
        editor = model
        searchGate.task = Task { @MainActor in
            let interpretation = await fetchInterpretation(request)
            guard searchGate.generation == generation else { return }
            var applied = editor
            applied.apply(interpretation)
            editor = applied
            guard case let .success(results, _) = interpretation else { return }
            let urls = results.map(\.imageURL)
            await withTaskGroup(of: (URL, PreparedImage?).self) { group in
                for url in urls {
                    group.addTask {
                        let prepared = await downloadImage(url)
                        return (url, prepared)
                    }
                }
                for await (url, prepared) in group {
                    guard !Task.isCancelled, searchGate.generation == generation else {
                        group.cancelAll()
                        break
                    }
                    var current = editor
                    current.noteDownload(url: url, prepared: prepared)
                    editor = current
                }
            }
        }
    }

    private func save() {
        applyExpiryTexts()
        guard editor.canSave, let image = editor.chosen else { return }
        do {
            let id = try store.save(draft: editor.draft, image: image, replacing: replacing)
            searchGate.task?.cancel()
            onClose(id)
        } catch {
            saveMessage = Copy.saveFailed
        }
    }

    private func cancel() {
        searchGate.task?.cancel()
        onClose(nil)
    }

    private func mutate(_ body: (inout EditorModel) -> Void) {
        var model = editor
        body(&model)
        editor = model
    }

    private func applyExpiryTexts() {
        let month: Int?
        let year: Int?
        switch parsedExpiry(monthText: monthText, yearText: yearText) {
        case .absent:
            month = nil
            year = nil
        case let .date(parsedMonth, parsedYear):
            month = parsedMonth
            year = parsedYear
        case let .invalid(parsedMonth, parsedYear):
            month = parsedMonth
            year = parsedYear
        }
        mutate {
            $0.draft.expiryMonth = month
            $0.draft.expiryYear = year
        }
    }
}

private func fetchInterpretation(_ request: ImageSearchRequest) async -> ImageSearchInterpretation {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = request.timeout
    configuration.timeoutIntervalForResource = request.timeout
    let session = URLSession(configuration: configuration)
    defer { session.finishTasksAndInvalidate() }
    var urlRequest = URLRequest(url: request.url, timeoutInterval: request.timeout)
    urlRequest.setValue(request.token, forHTTPHeaderField: "X-Subscription-Token")
    urlRequest.setValue(braveUserAgent, forHTTPHeaderField: "User-Agent")
    urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
    do {
        let (data, response) = try await session.data(for: urlRequest)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return interpretImageSearch(status: status, body: data)
    } catch {
        return .failure(message: Copy.searchFailed)
    }
}

private func downloadImage(_ url: URL) async -> PreparedImage? {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 30
    configuration.timeoutIntervalForResource = 30
    let session = URLSession(configuration: configuration)
    defer { session.finishTasksAndInvalidate() }
    let request = URLRequest(url: url, timeoutInterval: 30)
    do {
        let (data, _) = try await session.data(for: request)
        return prepareImage(data)
    } catch {
        return nil
    }
}
