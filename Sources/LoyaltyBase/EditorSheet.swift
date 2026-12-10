import AppKit
import LoyaltyBaseCore
import OSLog
import SwiftUI
import UniformTypeIdentifiers
import WebKit

@MainActor
final class SearchGate {
    private(set) var generation = 0
    var task: Task<Void, Never>?

    func advance() -> Int {
        task?.cancel()
        task = nil
        generation += 1
        return generation
    }

    func cancel() {
        _ = advance()
    }
}

struct EditorSheet: View {
    private enum Field {
        case programName
    }

    private struct CachedTemplateArtwork {
        var prepared: PreparedImage
        var image: CGImage
        var caption: String?
        var detail: String?
        var isOriginal: Bool
    }

    var store: CardStore
    var replacing: UUID?
    var onClose: (UUID?) -> Void

    private let originalExistingTemplate: CardTemplate?
    private let originalExistingArtwork: (prepared: PreparedImage, image: CGImage)?

    @State private var editor: EditorModel
    @State private var monthText: String
    @State private var yearText: String
    @State private var saveMessage: String?
    @State private var searchGate = SearchGate()
    @State private var scanGate = SearchGate()
    @State private var artworkGate = SearchGate()
    @State private var searchStatus: String?
    @State private var scanStatus: String?
    @State private var scanNotice: String?
    @State private var scanError: String?
    @State private var artworkStatus: String?
    @State private var artworkError: String?
    @State private var artworkStylePrompt = ""
    @State private var scannedPrepared: PreparedImage?
    @State private var scannedImage: CGImage?
    @State private var scannedOriginalPrepared: PreparedImage?
    @State private var scannedOriginalImage: CGImage?
    @State private var scannedRectifiedPrepared: PreparedImage?
    @State private var scannedRectifiedImage: CGImage?
    @State private var scannedUnmaskedRectifiedImage: CGImage?
    @State private var usingRectifiedPhoto = false
    @State private var scannedBarcodeVerified = false
    @State private var scannedVerifiedTemplate: CardTemplate?
    @State private var showCameraScan = false
    @State private var isDropTargeted = false
    @State private var aiNotice: String?
    @State private var hasAIKey = false
    @State private var hasGeminiKey = false
    @State private var useAISearch = false
    @State private var aiModelName = GeminiPreferences.selectedVisionModel.name
    @State private var aiProviderName = "Gemini"
    @State private var geminiImageModelName = GeminiPreferences.selectedImageModel.name
    @State private var decodedImages: [URL: CGImage] = [:]
    @State private var chosenImage: CGImage?
    @State private var chosenSlotURL: URL?
    @State private var chosenFromScan = false
    @State private var chosenFromGemini = false
    @State private var chosenFromTemplateRework = false
    @State private var chosenGeminiCaption: String?
    @State private var chosenGeminiDetail: String?
    @State private var chosenGeminiGrounding: GeminiGroundingMetadata?
    @State private var templateArtworkCache: [CardTemplate: CachedTemplateArtwork]
    @State private var suppressTemplateAutoRework = false
    @State private var lastSearchedProgramName = ""
    @State private var pendingTempURL: URL?
    @State private var didSave = false
    @FocusState private var focusedField: Field?

    init(initialModel: EditorModel, store: CardStore, replacing: UUID?, onClose: @escaping (UUID?) -> Void) {
        self.store = store
        self.replacing = replacing
        self.onClose = onClose
        _editor = State(initialValue: initialModel)
        let draft = initialModel.draft
        _monthText = State(initialValue: draft.expiryMonth.map(String.init) ?? "")
        _yearText = State(initialValue: draft.expiryYear.map(String.init) ?? "")
        let initialDecoded = initialModel.chosen.flatMap { cgImage(from: $0.data) }
        _chosenImage = State(initialValue: initialDecoded)
        if replacing != nil, let initialPrepared = initialModel.chosen, let initialDecoded {
            self.originalExistingTemplate = draft.template
            self.originalExistingArtwork = (initialPrepared, initialDecoded)
            _templateArtworkCache = State(initialValue: [
                draft.template: CachedTemplateArtwork(
                    prepared: initialPrepared,
                    image: initialDecoded,
                    caption: nil,
                    detail: nil,
                    isOriginal: true
                ),
            ])
        } else {
            self.originalExistingTemplate = nil
            self.originalExistingArtwork = nil
            _templateArtworkCache = State(initialValue: [:])
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            scanBar

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    TextField("Program name", text: $editor.draft.programName)
                        .focused($focusedField, equals: .programName)
                        .onSubmit {
                            if !isProgramNameEmpty {
                                startSearch()
                            }
                        }
                    Button(action: startSearch) {
                        if useAISearch && hasAIKey {
                            Label("AI Search", systemImage: "sparkles")
                        } else {
                            Text("Search")
                        }
                    }
                    .disabled(isProgramNameEmpty)
                    Button(action: startArtworkGeneration) {
                        Label("Generate", systemImage: "wand.and.stars")
                    }
                    .disabled(isProgramNameEmpty || !hasGeminiKey || artworkStatus != nil)
                    .help(hasGeminiKey
                        ? (editor.draft.template == .qrCode
                            ? "Generate custom QR card artwork with \(geminiImageModelName)"
                            : "Generate custom ID-1 card artwork with \(geminiImageModelName)")
                        : Copy.geminiKeyMissingArtwork)
                }
                HStack(spacing: 6) {
                    Toggle("AI-assisted search (\(aiModelName))", isOn: $useAISearch)
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        .disabled(!hasAIKey)
                        .help(hasAIKey
                            ? "Use \(aiProviderName) to refine web queries and visually rank card graphics"
                            : Copy.aiKeyMissingHelp)
                    if !hasAIKey {
                        Text("— add Gemini or OpenCode Zen key in Settings")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if hasGeminiKey {
                    HStack(spacing: 6) {
                        Image(systemName: "wand.and.stars")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Artwork style (optional, e.g. minimalist matte, bold emblem)", text: $artworkStylePrompt)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .onSubmit {
                                if !isProgramNameEmpty && artworkStatus == nil {
                                    startArtworkGeneration()
                                }
                            }
                    }
                }
            }
            if let searchStatus {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text(searchStatus)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            if let status = artworkStatus {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text(status)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") {
                        artworkGate.cancel()
                        artworkStatus = nil
                    }
                    .controlSize(.small)
                }
            }
            if let artworkError {
                Text(artworkError)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            TextField("Member name", text: $editor.draft.memberName)
            HStack(spacing: 10) {
                Text("Card template")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Picker("Card template", selection: $editor.draft.template) {
                    Label("Barcode", systemImage: "barcode").tag(CardTemplate.barcode)
                    Label("QR Code", systemImage: "qrcode").tag(CardTemplate.qrCode)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 240)
            }
            TextField(
                editor.draft.template == .qrCode ? "QR code value" : "Card number",
                text: $editor.draft.cardNumber
            )
            .autocorrectionDisabled()
            HStack {
                TextField("Expiry month (MM)", text: $monthText)
                TextField("Expiry year (YYYY)", text: $yearText)
            }
            Text(Copy.privateNote)
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField(Copy.privateNote, text: $editor.draft.note, axis: .vertical)
                .lineLimit(3...6)
            if let message = editor.validationMessage {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let message = editor.searchMessage {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            if let aiNotice {
                Text(aiNotice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let saveMessage {
                Text(saveMessage)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            if let chosenImage {
                HStack(alignment: .bottom, spacing: 12) {
                    ID1Thumbnail(image: liveCardPreview(for: chosenImage), width: 180)
                        .overlay(Rectangle().stroke(Color.accentColor, lineWidth: 3))
                    if let slot = selectedSlot, let reason = slot.aiReason, !reason.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            if slot.isAIPick {
                                Label("AI Pick", systemImage: "sparkles")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                            }
                            Text(reason)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    } else if chosenFromGemini {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(chosenGeminiCaption ?? "Generated with \(geminiImageModelName)", systemImage: "wand.and.stars")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                            if let detail = chosenGeminiDetail, !detail.isEmpty {
                                Text(detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if let html = chosenGeminiGrounding?.searchSuggestionsHTML, !html.isEmpty {
                                SearchSuggestionsWebView(html: html)
                                    .frame(height: 36)
                            }
                            if hasGeminiKey, artworkStatus == nil {
                                HStack(spacing: 8) {
                                    if chosenFromTemplateRework, let original = originalExistingArtwork {
                                        Button("Re-adapt") {
                                            startTemplateArtworkRework(
                                                from: originalExistingTemplate ?? .barcode,
                                                to: editor.draft.template,
                                                sourceImage: original.image
                                            )
                                        }
                                        .controlSize(.small)
                                        Button("Keep Original") {
                                            restoreOriginalArtwork(original)
                                        }
                                        .controlSize(.small)
                                    } else if !isProgramNameEmpty {
                                        Button("Regenerate", action: startArtworkGeneration)
                                            .controlSize(.small)
                                    }
                                }
                            }
                        }
                    } else if chosenFromScan {
                        Text("Using scanned photo")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else if replacing != nil,
                              let original = originalExistingArtwork,
                              let originalTemplate = originalExistingTemplate,
                              editor.draft.template != originalTemplate,
                              hasGeminiKey,
                              artworkStatus == nil {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Using original \(originalTemplate.displayName.lowercased()) artwork")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button("Adapt for \(editor.draft.template.displayName)") {
                                startTemplateArtworkRework(
                                    from: originalTemplate,
                                    to: editor.draft.template,
                                    sourceImage: original.image
                                )
                            }
                            .controlSize(.small)
                        }
                    }
                }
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
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!editor.canSave)
            }
        }
        .padding(20)
        .frame(minWidth: 600, minHeight: 700)
        .onDrop(of: [.fileURL, .image], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
        .onChange(of: monthText) { _, _ in
            applyExpiryTexts()
        }
        .onChange(of: yearText) { _, _ in
            applyExpiryTexts()
        }
        .onChange(of: editor.draft) { _, _ in
            saveMessage = nil
        }
        .onChange(of: editor.draft.template) { oldTemplate, newTemplate in
            handleTemplateChanged(from: oldTemplate, to: newTemplate)
        }
        .onChange(of: chosenSlotURL) { _, _ in
            saveMessage = nil
        }
        .onAppear {
            focusedField = .programName
            refreshAIAvailability()
        }
        .onReceive(NotificationCenter.default.publisher(for: .loyaltyBaseSettingsChanged)) { _ in
            refreshAIAvailability()
        }
        .onDisappear {
            searchGate.cancel()
            scanGate.cancel()
            artworkGate.cancel()
            searchStatus = nil
            scanStatus = nil
            artworkStatus = nil
            if !didSave {
                cleanupPendingTemp()
            }
        }
        .sheet(isPresented: $showCameraScan) {
            CameraScanSheet { payload in
                showCameraScan = false
                startCardScan(
                    imageData: payload.artworkData,
                    extractionImages: payload.extractionImages,
                    decodedBarcodes: payload.barcodes,
                    detectedTemplate: payload.barcodes.isEmpty ? nil : payload.detectedTemplate
                )
            }
        }
    }

    private var scanBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label("Scan card photo or screenshot", systemImage: "viewfinder")
                    .font(.callout.weight(.medium))
                Spacer()
                Button("Import…", action: importCardPhoto)
                Button("Paste", action: pasteCardPhoto)
                Button("Camera") { showCameraScan = true }
            }
            if let scanStatus {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text(scanStatus)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else if let scanError {
                Text(scanError)
                    .font(.callout)
                    .foregroundStyle(.red)
            } else if let scannedImage {
                HStack(spacing: 10) {
                    ID1Thumbnail(image: scannedImage, width: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                    VStack(alignment: .leading, spacing: 4) {
                        if let scanNotice, !scanNotice.isEmpty {
                            Text(scanNotice)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 8) {
                            if scannedBarcodeVerified {
                                let isQR = scannedVerifiedTemplate == .qrCode
                                Label(
                                    isQR ? "QR code verified" : "Barcode verified",
                                    systemImage: isQR ? "qrcode.viewfinder" : "barcode.viewfinder"
                                )
                                .font(.caption)
                                .foregroundStyle(.green)
                            }
                            if scannedPrepared != nil {
                                Button("Use Photo", action: useScannedPhoto)
                                    .controlSize(.small)
                            }
                            if scannedOriginalPrepared != nil, scannedRectifiedPrepared != nil {
                                Button(usingRectifiedPhoto ? "Use Original Photo" : "Use Cropped Card", action: toggleRectifiedScannedPhoto)
                                    .controlSize(.small)
                            }
                            Button {
                                startScanRestoration()
                            } label: {
                                Label("AI Restore", systemImage: "wand.and.stars")
                            }
                            .controlSize(.small)
                            .disabled(!hasGeminiKey || artworkStatus != nil)
                            .help(hasGeminiKey
                                ? "Clean glare, printed barcodes, and names from this scan using \(geminiImageModelName)"
                                : Copy.geminiKeyMissingArtwork)
                            if !editor.draft.programName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Button("Find Graphic", action: startSearch)
                                    .controlSize(.small)
                            }
                        }
                    }
                }
            } else {
                Text("Drop an image here, import a photo, paste a screenshot, or use the camera to auto-fill card details.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isDropTargeted ? Color.accentColor.opacity(0.1) : Color.secondary.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(
                    isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.25),
                    style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1, dash: isDropTargeted ? [5, 3] : [])
                )
        )
    }

    private var isProgramNameEmpty: Bool {
        editor.draft.programName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var selectedSlot: DownloadSlot? {
        guard let chosenSlotURL else { return nil }
        return editor.slots.first { $0.result.imageURL == chosenSlotURL }
    }

    private func refreshAIAvailability() {
        hasGeminiKey = !GeminiKeychain.effectiveKey().isEmpty
        geminiImageModelName = GeminiPreferences.selectedImageModel.name

        let backend = ActiveAIVisionBackend.resolve()
        let available = backend != nil
        if available && !hasAIKey {
            useAISearch = true
        } else if !available {
            useAISearch = false
        }
        hasAIKey = available
        if let backend {
            aiModelName = backend.modelDisplayName
            aiProviderName = backend.providerDisplayName
        } else {
            aiModelName = GeminiPreferences.selectedVisionModel.name
            aiProviderName = "Gemini"
        }
    }

    private func importCardPhoto() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Scan"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = try? Data(contentsOf: url) else {
            scanError = Copy.scanInvalidImage
            return
        }
        startCardScan(imageData: data)
    }

    private func pasteCardPhoto() {
        guard let data = clipboardImageData() else {
            scanError = Copy.scanNoClipboardImage
            return
        }
        startCardScan(imageData: data)
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url: URL?
                    if let rawURL = item as? URL {
                        url = rawURL
                    } else if let data = item as? Data {
                        url = URL(dataRepresentation: data, relativeTo: nil)
                    } else {
                        url = nil
                    }
                    guard let url, let data = try? Data(contentsOf: url) else {
                        Task { @MainActor in scanError = Copy.scanInvalidImage }
                        return
                    }
                    Task { @MainActor in startCardScan(imageData: data) }
                }
                return true
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data else {
                        Task { @MainActor in scanError = Copy.scanInvalidImage }
                        return
                    }
                    Task { @MainActor in startCardScan(imageData: data) }
                }
                return true
            }
        }
        return false
    }

    private func useScannedPhoto() {
        guard let prepared = scannedPrepared else { return }
        mutate { $0.chosen = prepared }
        chosenSlotURL = nil
        chosenFromScan = true
        chosenFromGemini = false
        chosenFromTemplateRework = false
        chosenGeminiCaption = nil
        chosenGeminiDetail = nil
        chosenGeminiGrounding = nil
        chosenImage = scannedImage ?? cgImage(from: prepared.data)
        saveMessage = nil
        cleanupPendingTemp()
        pendingTempURL = try? store.writeTempImage(prepared)
    }

    private func stageGeminiArtwork(
        prepared: PreparedImage,
        image: CGImage,
        caption: String,
        detail: String? = nil,
        grounding: GeminiGroundingMetadata? = nil,
        fromTemplateRework: Bool = false
    ) {
        mutate { $0.chosen = prepared }
        chosenSlotURL = nil
        chosenFromScan = false
        chosenFromGemini = true
        chosenFromTemplateRework = fromTemplateRework
        chosenGeminiCaption = caption
        chosenGeminiDetail = detail
        chosenGeminiGrounding = grounding
        chosenImage = image
        saveMessage = nil
        cleanupPendingTemp()
        pendingTempURL = try? store.writeTempImage(prepared)
    }

    private func restoreOriginalArtwork(_ original: (prepared: PreparedImage, image: CGImage)) {
        artworkGate.cancel()
        artworkStatus = nil
        artworkError = nil
        mutate { $0.chosen = original.prepared }
        chosenSlotURL = nil
        chosenFromScan = false
        chosenFromGemini = false
        chosenFromTemplateRework = false
        chosenGeminiCaption = nil
        chosenGeminiDetail = nil
        chosenGeminiGrounding = nil
        chosenImage = original.image
        saveMessage = nil
        cleanupPendingTemp()
    }

    private func handleTemplateChanged(from oldTemplate: CardTemplate, to newTemplate: CardTemplate) {
        guard oldTemplate != newTemplate else { return }
        if suppressTemplateAutoRework {
            suppressTemplateAutoRework = false
            return
        }
        artworkGate.cancel()
        artworkStatus = nil
        artworkError = nil

        if let cached = templateArtworkCache[newTemplate] {
            if cached.isOriginal {
                restoreOriginalArtwork((cached.prepared, cached.image))
            } else {
                stageGeminiArtwork(
                    prepared: cached.prepared,
                    image: cached.image,
                    caption: cached.caption ?? "Adapted for \(newTemplate.displayName) with \(geminiImageModelName)",
                    detail: cached.detail,
                    fromTemplateRework: true
                )
            }
            return
        }

        guard replacing != nil, let original = originalExistingArtwork else { return }
        let apiKey = GeminiKeychain.effectiveKey()
        hasGeminiKey = !apiKey.isEmpty
        guard !apiKey.isEmpty else { return }

        startTemplateArtworkRework(
            from: originalExistingTemplate ?? oldTemplate,
            to: newTemplate,
            sourceImage: original.image
        )
    }

    private func startTemplateArtworkRework(
        from fromTemplate: CardTemplate,
        to toTemplate: CardTemplate,
        sourceImage: CGImage
    ) {
        let apiKey = GeminiKeychain.effectiveKey()
        hasGeminiKey = !apiKey.isEmpty
        guard !apiKey.isEmpty else {
            artworkError = Copy.geminiKeyMissingArtwork
            return
        }

        let imageModel = GeminiPreferences.selectedImageModel
        geminiImageModelName = imageModel.name
        let programName = editor.draft.programName.trimmingCharacters(in: .whitespacesAndNewlines)
        let stylePrompt = artworkStylePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let generation = artworkGate.advance()
        artworkError = nil
        artworkStatus = "Adapting artwork for \(toTemplate.displayName) with \(imageModel.name)…"

        artworkGate.task = Task { @MainActor in
            let result = await GeminiClient.reworkCardArtwork(
                from: sourceImage,
                programName: programName,
                fromTemplate: fromTemplate,
                toTemplate: toTemplate,
                stylePrompt: stylePrompt,
                modelID: imageModel.id,
                apiKey: apiKey
            )
            guard !Task.isCancelled, artworkGate.generation == generation else { return }
            artworkStatus = nil

            guard let result else { return }
            switch result {
            case let .success(reworked):
                let decoded: (PreparedImage, CGImage)? = await Task.detached(priority: .userInitiated) {
                    guard let prepared = prepareImage(reworked.data),
                          let cg = decodeImage(prepared.data) else { return nil }
                    return (prepared, cg)
                }.value
                guard !Task.isCancelled, artworkGate.generation == generation else { return }
                if let (prepared, cg) = decoded {
                    let caption = "Adapted for \(toTemplate.displayName) with \(imageModel.name)"
                    let detail = "Styled from existing card artwork"
                    templateArtworkCache[toTemplate] = CachedTemplateArtwork(
                        prepared: prepared,
                        image: cg,
                        caption: caption,
                        detail: detail,
                        isOriginal: false
                    )
                    if editor.draft.template == toTemplate {
                        stageGeminiArtwork(
                            prepared: prepared,
                            image: cg,
                            caption: caption,
                            detail: detail,
                            fromTemplateRework: true
                        )
                    }
                } else {
                    artworkError = Copy.geminiArtworkFailed
                }
            case let .failure(error):
                artworkError = error.userSummary ?? Copy.geminiArtworkFailed
            }
        }
    }

    private func startArtworkGeneration() {
        let programName = editor.draft.programName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !programName.isEmpty else { return }

        let apiKey = GeminiKeychain.effectiveKey()
        hasGeminiKey = !apiKey.isEmpty
        guard !apiKey.isEmpty else {
            artworkError = Copy.geminiKeyMissingArtwork
            return
        }

        let imageModel = GeminiPreferences.selectedImageModel
        geminiImageModelName = imageModel.name
        let visionModelID = GeminiPreferences.selectedVisionModel.id
        let stylePrompt = artworkStylePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let cardTemplate = editor.draft.template
        let generation = artworkGate.advance()
        artworkError = nil

        // Capture any already-downloaded visual references for this exact program name.
        var preloadedReferences: [(title: String, image: CGImage)] = []
        if lastSearchedProgramName.caseInsensitiveCompare(programName) == .orderedSame {
            var seenURLs = Set<URL>()
            if let selectedURL = chosenSlotURL,
               let selectedImage = decodedImages[selectedURL],
               let slot = editor.slots.first(where: { $0.result.imageURL == selectedURL }),
               seenURLs.insert(selectedURL).inserted {
                preloadedReferences.append((slot.result.title, selectedImage))
            }
            for slot in editor.slots where slot.prepared != nil {
                guard preloadedReferences.count < 3 else { break }
                let url = slot.result.imageURL
                guard matchesExactProgramName(programName, in: slot.result),
                      let img = decodedImages[url],
                      seenURLs.insert(url).inserted else { continue }
                preloadedReferences.append((slot.result.title, img))
            }
            if preloadedReferences.isEmpty {
                for slot in editor.slots where slot.prepared != nil {
                    guard preloadedReferences.count < 3 else { break }
                    let url = slot.result.imageURL
                    guard let img = decodedImages[url],
                          seenURLs.insert(url).inserted else { continue }
                    preloadedReferences.append((slot.result.title, img))
                }
            }
        }

        let braveToken = (try? KeychainTokenStore(
            service: BraveTokenKeychain.service,
            account: BraveTokenKeychain.account
        ).readToken())?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let modelSupportsNativeSearch = geminiImageModelSupportsGoogleSearch(imageModel.id)
        artworkStatus = preloadedReferences.isEmpty && !braveToken.isEmpty
            ? "Researching \(programName) brand visuals…"
            : "Generating on-brand artwork with \(imageModel.name)…"

        artworkGate.task = Task { @MainActor in
            var rawRefs = preloadedReferences

            // If no references are already loaded and Brave Search is configured, fetch exact-name
            // logo & card visual references so the generator sees real brand colors, fonts, and marks.
            if rawRefs.isEmpty && !braveToken.isEmpty {
                let brandRequests = [
                    makeLogoSearchRequest(programName: programName, count: 8, token: braveToken),
                    makeImageSearchRequest(rawQuery: "\(programName) loyalty card", count: 8, token: braveToken),
                ]
                if let interpretation = await fetchMergedInterpretation(brandRequests, programName: programName),
                   case let .success(results, _) = interpretation {
                    guard !Task.isCancelled, artworkGate.generation == generation else { return }
                    let exactMatches = results.filter { matchesExactProgramName(programName, in: $0) }
                    let candidates = Array((exactMatches.isEmpty ? results : exactMatches).prefix(5))
                    if !candidates.isEmpty {
                        let downloadSession = ImageDownloadSession(timeout: 15)
                        defer { downloadSession.invalidate() }
                        var downloadedByURL: [URL: CGImage] = [:]
                        await withTaskGroup(of: (URL, CGImage?).self) { group in
                            for candidate in candidates {
                                group.addTask {
                                    guard let data = await downloadSession.download(url: candidate.imageURL),
                                          !Task.isCancelled,
                                          let prepared = prepareImage(data),
                                          let image = decodeImage(prepared.data),
                                          image.width >= 120, image.height >= 80 else {
                                        return (candidate.imageURL, nil)
                                    }
                                    return (candidate.imageURL, image)
                                }
                            }
                            for await (url, image) in group {
                                if let image {
                                    downloadedByURL[url] = image
                                }
                            }
                        }
                        guard !Task.isCancelled, artworkGate.generation == generation else { return }
                        for candidate in candidates {
                            guard rawRefs.count < 3 else { break }
                            if let image = downloadedByURL[candidate.imageURL] {
                                rawRefs.append((candidate.title, image))
                            }
                        }
                    }
                }
            }

            guard !Task.isCancelled, artworkGate.generation == generation else { return }

            let encodedRefs: [GeminiArtworkReference] = await Task.detached(priority: .userInitiated) {
                rawRefs.compactMap { makeGeminiArtworkReference(title: $0.title, image: $0.image) }
            }.value
            guard !Task.isCancelled, artworkGate.generation == generation else { return }

            // For image models without native Google Search (e.g. Nano Banana 2 Lite), run a quick
            // Google-Search-grounded brand brief lookup first so colors, fonts, and logos stay recognizable.
            var brandBrief: GeminiBrandStyleBrief?
            if !modelSupportsNativeSearch {
                artworkStatus = "Researching \(programName) colors, fonts & logo…"
                if let briefResult = await GeminiClient.lookupBrandStyle(
                    programName: programName,
                    modelID: visionModelID,
                    apiKey: apiKey
                ), case let .success(fetchedBrief) = briefResult {
                    brandBrief = fetchedBrief
                }
                guard !Task.isCancelled, artworkGate.generation == generation else { return }
            }

            artworkStatus = "Generating on-brand artwork with \(imageModel.name)…"
            let result = await GeminiClient.generateCardArtwork(
                programName: programName,
                stylePrompt: stylePrompt,
                cardTemplate: cardTemplate,
                references: encodedRefs,
                brandBrief: brandBrief,
                useGoogleSearch: modelSupportsNativeSearch,
                modelID: imageModel.id,
                apiKey: apiKey
            )
            guard !Task.isCancelled, artworkGate.generation == generation else { return }
            artworkStatus = nil

            guard let result else { return }
            switch result {
            case let .success(generated):
                let decoded: (PreparedImage, CGImage)? = await Task.detached(priority: .userInitiated) {
                    guard let prepared = prepareImage(generated.data),
                          let cg = decodeImage(prepared.data) else { return nil }
                    return (prepared, cg)
                }.value
                guard !Task.isCancelled, artworkGate.generation == generation else { return }
                if let (prepared, cg) = decoded {
                    let effectiveGrounding = generated.grounding.isEmpty
                        ? (brandBrief?.grounding ?? GeminiGroundingMetadata())
                        : generated.grounding
                    let usedWebSearch = !effectiveGrounding.isEmpty || modelSupportsNativeSearch || brandBrief != nil
                    let detail: String?
                    switch (usedWebSearch, encodedRefs.count) {
                    case (true, let n) where n > 0:
                        detail = "Grounded in web search & \(n) brand reference\(n == 1 ? "" : "s")"
                    case (true, _):
                        detail = "Grounded in web search brand cues"
                    case (false, let n) where n > 0:
                        detail = "Styled from \(n) brand reference\(n == 1 ? "" : "s")"
                    default:
                        detail = nil
                    }
                    stageGeminiArtwork(
                        prepared: prepared,
                        image: cg,
                        caption: "Generated with \(imageModel.name)",
                        detail: detail,
                        grounding: effectiveGrounding.isEmpty ? nil : effectiveGrounding
                    )
                } else {
                    artworkError = Copy.geminiArtworkFailed
                }
            case let .failure(error):
                artworkError = error.userSummary ?? Copy.geminiArtworkFailed
            }
        }
    }

    private func startScanRestoration() {
        guard let sourceImage = scannedUnmaskedRectifiedImage ?? scannedOriginalImage ?? scannedImage else {
            return
        }
        let apiKey = GeminiKeychain.effectiveKey()
        hasGeminiKey = !apiKey.isEmpty
        guard !apiKey.isEmpty else {
            artworkError = Copy.geminiKeyMissingArtwork
            return
        }

        let imageModel = GeminiPreferences.selectedImageModel
        geminiImageModelName = imageModel.name
        let programName = editor.draft.programName.trimmingCharacters(in: .whitespacesAndNewlines)
        let memberName = editor.draft.memberName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cardTemplate = editor.draft.template
        let generation = artworkGate.advance()
        artworkError = nil
        artworkStatus = "Restoring card artwork with \(imageModel.name)…"

        artworkGate.task = Task { @MainActor in
            let result = await GeminiClient.restoreCardArtwork(
                from: sourceImage,
                programName: programName,
                memberName: memberName,
                cardTemplate: cardTemplate,
                modelID: imageModel.id,
                apiKey: apiKey
            )
            guard !Task.isCancelled, artworkGate.generation == generation else { return }
            artworkStatus = nil

            guard let result else { return }
            switch result {
            case let .success(restored):
                let decoded: (PreparedImage, CGImage)? = await Task.detached(priority: .userInitiated) {
                    guard let prepared = prepareImage(restored.data),
                          let cg = decodeImage(prepared.data) else { return nil }
                    return (prepared, cg)
                }.value
                guard !Task.isCancelled, artworkGate.generation == generation else { return }
                if let (prepared, cg) = decoded {
                    stageGeminiArtwork(
                        prepared: prepared,
                        image: cg,
                        caption: "Restored with \(imageModel.name)"
                    )
                } else {
                    artworkError = Copy.geminiRestoreFailed
                }
            case let .failure(error):
                artworkError = error.userSummary ?? Copy.geminiRestoreFailed
            }
        }
    }

    private func toggleRectifiedScannedPhoto() {
        guard let originalPrepared = scannedOriginalPrepared,
              let originalImage = scannedOriginalImage,
              let rectifiedPrepared = scannedRectifiedPrepared,
              let rectifiedImage = scannedRectifiedImage else { return }
        usingRectifiedPhoto.toggle()
        scannedPrepared = usingRectifiedPhoto ? rectifiedPrepared : originalPrepared
        scannedImage = usingRectifiedPhoto ? rectifiedImage : originalImage
        if chosenFromScan {
            useScannedPhoto()
        }
    }

    private func startCardScan(
        imageData: Data,
        extractionImages: [CGImage] = [],
        decodedBarcodes: [String] = [],
        detectedTemplate: CardTemplate? = nil
    ) {
        let generation = scanGate.advance()
        scanError = nil
        scanNotice = nil
        scannedBarcodeVerified = false
        scannedVerifiedTemplate = nil
        scannedOriginalPrepared = nil
        scannedOriginalImage = nil
        scannedRectifiedPrepared = nil
        scannedRectifiedImage = nil
        scannedUnmaskedRectifiedImage = nil
        usingRectifiedPhoto = false

        guard let prepared = prepareImage(imageData), let decoded = decodeImage(prepared.data) else {
            scannedPrepared = nil
            scannedImage = nil
            scanStatus = nil
            scanError = Copy.scanInvalidImage
            return
        }

        scannedPrepared = prepared
        scannedImage = decoded
        let fromCamera = !extractionImages.isEmpty

        refreshAIAvailability()
        let activeBackend = ActiveAIVisionBackend.resolve()

        scanStatus = fromCamera ? "Decoding card code…" : "Inspecting card photo…"

        let preferredCodes = decodedBarcodes.map {
            DetectedCardCode(payload: $0, template: detectedTemplate ?? .barcode)
        }

        scanGate.task = Task { @MainActor in
            let preparedScan: (codes: [DetectedCardCode], ocrImages: [CGImage], rectifiedPrepared: PreparedImage?, rectifiedImage: CGImage?, unmaskedRectified: CGImage?) = await Task.detached(priority: .userInitiated) {
                if !extractionImages.isEmpty {
                    let decodedFromSides = extractionImages.flatMap { detectCardCodes(in: $0) }
                    let codes = mergeDetectedCodes(preferred: preferredCodes, decoded: decodedFromSides)
                    let preferredUnmasked = extractionImages.count > 1 ? extractionImages[1] : extractionImages.first
                    return (codes, extractionImages, nil, nil, preferredUnmasked)
                }
                if let extracted = extractCardFromPhoto(decoded),
                   let png = encodePNGData(from: extracted.image),
                   let rectifiedPrepared = prepareImage(png) {
                    let extractedCodes = extracted.barcodes.map {
                        DetectedCardCode(payload: $0, template: extracted.detectedTemplate)
                    }
                    let codes = mergeDetectedCodes(
                        preferred: extractedCodes,
                        decoded: detectCardCodes(in: extracted.rectifiedCard)
                    )
                    return (codes, [extracted.rectifiedCard], rectifiedPrepared, extracted.image, extracted.rectifiedCard)
                }
                let codes = mergeDetectedCodes(preferred: preferredCodes, decoded: detectCardCodes(in: decoded))
                return (codes, [decoded], nil, nil, decoded)
            }.value
            guard !Task.isCancelled, scanGate.generation == generation else { return }

            scannedUnmaskedRectifiedImage = preparedScan.unmaskedRectified
            if let rectifiedPrepared = preparedScan.rectifiedPrepared,
               let rectifiedImage = preparedScan.rectifiedImage {
                scannedOriginalPrepared = prepared
                scannedOriginalImage = decoded
                scannedRectifiedPrepared = rectifiedPrepared
                scannedRectifiedImage = rectifiedImage
                usingRectifiedPhoto = true
                scannedPrepared = rectifiedPrepared
                scannedImage = rectifiedImage
            }

            let codes = preparedScan.codes
            let barcodes = codes.map(\.payload)
            let resolvedTemplate: CardTemplate? = codes.first?.template ?? detectedTemplate
            let ocrImages = preparedScan.ocrImages
            scannedBarcodeVerified = !barcodes.isEmpty
            scannedVerifiedTemplate = barcodes.isEmpty ? nil : resolvedTemplate

            guard let activeBackend else {
                scanStatus = nil
                if let primary = barcodes.first {
                    applyExtracted(ExtractedCardFields(
                        cardNumber: primary,
                        barcodeDetected: true,
                        detectedTemplate: resolvedTemplate
                    ))
                    scanNotice = Copy.scanBarcodeOnlyNoKey
                } else {
                    scanNotice = Copy.aiKeyMissingHelp
                }
                return
            }

            scanStatus = "Reading card with \(activeBackend.modelDisplayName)…"
            let result = await activeBackend.extractCardFields(
                from: ocrImages,
                detectedBarcodes: barcodes,
                detectedTemplate: resolvedTemplate
            )
            guard !Task.isCancelled, scanGate.generation == generation else { return }
            scanStatus = nil

            guard let result else { return }
            switch result {
            case let .success(extracted):
                if extracted.isEmpty {
                    scanNotice = Copy.scanNothingFound
                } else {
                    applyExtracted(extracted)
                    scanNotice = "Extracted: \(extracted.summary)"
                    // Clean printed member name off scanned artwork so CardRenderer does not draw it twice.
                    if let memberName = extracted.memberName,
                       !memberName.isEmpty,
                       (fromCamera || usingRectifiedPhoto),
                       let currentArtwork = scannedImage {
                        let cleaned: (PreparedImage, CGImage)? = await Task.detached(priority: .userInitiated) {
                            let masked = maskMemberName(memberName, in: currentArtwork)
                            guard masked !== currentArtwork,
                                  let png = encodePNGData(from: masked),
                                  let updatedPrepared = prepareImage(png) else { return nil }
                            return (updatedPrepared, masked)
                        }.value
                        guard !Task.isCancelled, scanGate.generation == generation else { return }
                        if let (updatedPrepared, maskedImage) = cleaned {
                            if usingRectifiedPhoto {
                                scannedRectifiedPrepared = updatedPrepared
                                scannedRectifiedImage = maskedImage
                            }
                            scannedPrepared = updatedPrepared
                            scannedImage = maskedImage
                            if chosenFromScan {
                                useScannedPhoto()
                            }
                        }
                    }
                }
            case let .failure(error):
                if let primary = barcodes.first {
                    applyExtracted(ExtractedCardFields(
                        cardNumber: primary,
                        barcodeDetected: true,
                        detectedTemplate: resolvedTemplate
                    ))
                    let detail = error.userSummary ?? "AI text extraction failed."
                    let codeLabel = resolvedTemplate == .qrCode ? "QR code" : "Barcode"
                    scanNotice = "\(codeLabel) decoded (\(primary)). \(detail)"
                } else {
                    scanError = error.userSummary ?? Copy.scanAIFailed
                }
            }
        }
    }

    private func applyExtracted(_ extracted: ExtractedCardFields) {
        if let detected = extracted.detectedTemplate, detected != editor.draft.template {
            suppressTemplateAutoRework = true
        }
        mutate { $0.applyExtractedFields(extracted) }
        if let month = extracted.expiryMonth, let year = extracted.expiryYear {
            monthText = String(format: "%02d", month)
            yearText = String(format: "%04d", year)
        }
    }

    private func slotButton(_ slot: DownloadSlot) -> some View {
        let preparedImage = decodedImages[slot.result.imageURL]
        let isChosen = slot.prepared != nil && chosenSlotURL == slot.result.imageURL
        let helpText: String
        if slot.failed {
            helpText = "Image could not be downloaded"
        } else if let reason = slot.aiReason, !reason.isEmpty {
            helpText = "\(slot.result.title.isEmpty ? "Card candidate" : slot.result.title) — \(reason)"
        } else {
            helpText = slot.result.title
        }

        return Button {
            selectSlot(slot)
        } label: {
            ID1Thumbnail(image: preparedImage, width: 140)
                .overlay {
                    if slot.failed {
                        Image(systemName: "photo.badge.exclamationmark")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                    } else if slot.prepared == nil {
                        ProgressView()
                            .controlSize(.small)
                    } else if isChosen {
                        Rectangle().stroke(Color.accentColor, lineWidth: 3)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if slot.isAIPick && slot.prepared != nil {
                        Label("AI Pick", systemImage: "sparkles")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(4)
                    }
                }
        }
        .buttonStyle(.plain)
        .disabled(slot.prepared == nil)
        .help(helpText)
        .accessibilityLabel(slot.isAIPick ? "AI Pick: \(slot.result.title)" : slot.result.title)
    }

    private func selectSlot(_ slot: DownloadSlot) {
        guard let prepared = slot.prepared else { return }
        mutate { $0.choose(url: slot.result.imageURL) }
        stageChosen(url: slot.result.imageURL, prepared: prepared)
    }

    private func stageChosen(url: URL, prepared: PreparedImage) {
        chosenSlotURL = url
        chosenFromScan = false
        chosenFromGemini = false
        chosenFromTemplateRework = false
        chosenGeminiCaption = nil
        chosenGeminiDetail = nil
        chosenGeminiGrounding = nil
        chosenImage = decodedImages[url] ?? cgImage(from: prepared.data)
        cleanupPendingTemp()
        pendingTempURL = try? store.writeTempImage(prepared)
    }

    private func cleanupPendingTemp() {
        if let tempURL = pendingTempURL {
            store.removeTempImage(at: tempURL)
            pendingTempURL = nil
        }
    }

    private func startSearch() {
        let generation = searchGate.advance()
        searchStatus = nil
        aiNotice = nil

        let braveToken: String
        do {
            braveToken = try KeychainTokenStore(
                service: BraveTokenKeychain.service,
                account: BraveTokenKeychain.account
            ).readToken()
        } catch {
            mutate { $0.searchMessage = Copy.keychainReadFailed }
            return
        }

        var model = editor
        guard let standardRequest = model.beginSearch(token: braveToken) else {
            editor = model
            return
        }
        editor = model

        refreshAIAvailability()
        let activeBackend = ActiveAIVisionBackend.resolve()
        let runAI = useAISearch && activeBackend != nil
        let programName = editor.draft.programName.trimmingCharacters(in: .whitespacesAndNewlines)
        lastSearchedProgramName = programName

        searchGate.task = Task { @MainActor in
            var aiAuthFailed = false
            let searchRequests: [ImageSearchRequest]

            let logoRequest = makeLogoSearchRequest(programName: programName, count: 12, token: standardRequest.token)

            if runAI, let activeBackend {
                searchStatus = "Planning search with \(activeBackend.modelDisplayName)…"
                if let planResult = await activeBackend.planQueries(programName: programName) {
                    guard !Task.isCancelled, searchGate.generation == generation else { return }
                    switch planResult {
                    case let .success(queries):
                        let withLogo = ensureCleanLogoQuery(in: queries, programName: programName)
                        // Keep at most 2 queries (1 card query + 1 logo query) to stay fast and
                        // respect Brave's 1 QPS rate limit.
                        let cardQuery = withLogo.first { !$0.lowercased().contains("logo") }
                        let logoQuery = withLogo.first { $0.lowercased().contains("logo") }
                        var planned: [ImageSearchRequest] = []
                        if let cardQuery {
                            planned.append(makeImageSearchRequest(rawQuery: cardQuery, count: 20, token: standardRequest.token))
                        } else {
                            planned.append(makeImageSearchRequest(rawQuery: "\(programName) loyalty card", count: 20, token: standardRequest.token))
                        }
                        if let logoQuery {
                            planned.append(makeImageSearchRequest(rawQuery: logoQuery, count: 12, token: standardRequest.token))
                        } else {
                            planned.append(logoRequest)
                        }
                        searchRequests = planned
                    case let .failure(error):
                        if error.isAuthError {
                            aiAuthFailed = true
                            aiNotice = activeBackend.authFailureNotice
                        }
                        searchRequests = [
                            makeImageSearchRequest(rawQuery: "\(programName) loyalty card", count: 20, token: standardRequest.token),
                            logoRequest,
                        ]
                    }
                } else {
                    return
                }
            } else {
                searchRequests = [
                    makeImageSearchRequest(rawQuery: "\(programName) loyalty card", count: 20, token: standardRequest.token),
                    logoRequest,
                ]
            }

            guard !Task.isCancelled, searchGate.generation == generation else { return }
            searchStatus = "Searching web…"

            let interpretation = await fetchMergedInterpretation(searchRequests, programName: programName)
            guard !Task.isCancelled, searchGate.generation == generation else { return }
            guard let interpretation else {
                searchStatus = nil
                return
            }

            var applied = editor
            applied.apply(interpretation)
            editor = applied
            guard case let .success(results, _) = interpretation, !results.isEmpty else {
                searchStatus = nil
                return
            }

            decodedImages = [:]
            chosenSlotURL = nil
            var seen = Set<URL>()
            let urls = results.map(\.imageURL).filter { seen.insert($0).inserted }

            searchStatus = "Downloading \(urls.count) images…"
            let downloadSession = ImageDownloadSession(timeout: 30)
            defer { downloadSession.invalidate() }
            await withTaskGroup(of: (URL, PreparedImage?, CGImage?).self) { group in
                for url in urls {
                    group.addTask {
                        guard let data = await downloadSession.download(url: url),
                              !Task.isCancelled,
                              let prepared = prepareImage(data) else {
                            return (url, nil, nil)
                        }
                        let image = decodeImage(prepared.data)
                        return (url, prepared, image)
                    }
                }
                for await (url, prepared, image) in group {
                    guard !Task.isCancelled, searchGate.generation == generation else {
                        group.cancelAll()
                        break
                    }
                    if let image {
                        decodedImages[url] = image
                    }
                    var current = editor
                    current.noteDownload(url: url, prepared: prepared)
                    editor = current
                }
            }

            guard !Task.isCancelled, searchGate.generation == generation else { return }

            guard runAI && !aiAuthFailed, let activeBackend else {
                searchStatus = nil
                return
            }

            var downloadedSlotIndices: [Int] = []
            var rawCandidates: [(index: Int, title: String, image: CGImage)] = []
            for (slotIndex, slot) in editor.slots.enumerated() {
                guard slot.prepared != nil, let image = decodedImages[slot.result.imageURL] else { continue }
                let candidateIndex = downloadedSlotIndices.count
                downloadedSlotIndices.append(slotIndex)
                rawCandidates.append((candidateIndex, slot.result.title, image))
            }

            guard !rawCandidates.isEmpty else {
                searchStatus = nil
                return
            }

            searchStatus = "Ranking \(rawCandidates.count) graphics with \(activeBackend.rankingModelDisplayName)…"

            let previewMember = editor.draft.memberName.trimmingCharacters(in: .whitespacesAndNewlines)
            let previewNumber = editor.draft.cardNumber.trimmingCharacters(in: .whitespacesAndNewlines)
            let previewExpiry: String?
            if let month = editor.draft.expiryMonth, let year = editor.draft.expiryYear,
               (1...12).contains(month), (1...9999).contains(year) {
                previewExpiry = expiryDisplay(month: month, year: year)
            } else {
                previewExpiry = "08/2028"
            }

            let previewTemplate = editor.draft.template
            let visionInputs: [ZenImageInput] = await Task.detached(priority: .userInitiated) {
                rawCandidates.compactMap { item in
                    guard let jpeg = makeCardPreviewThumbnailJPEG(
                        item.image,
                        memberName: previewMember,
                        displayNumber: previewNumber,
                        expiryDisplay: previewExpiry,
                        cardTemplate: previewTemplate
                    ) else { return nil }
                    return ZenImageInput(
                        index: item.index,
                        title: item.title,
                        pixelWidth: item.image.width,
                        pixelHeight: item.image.height,
                        jpegBase64: jpeg.base64EncodedString()
                    )
                }
            }.value

            guard !Task.isCancelled, searchGate.generation == generation else { return }
            guard !visionInputs.isEmpty else {
                searchStatus = nil
                return
            }

            let rankResult = await activeBackend.rankCandidates(
                programName: programName,
                candidates: visionInputs,
                cardTemplate: previewTemplate
            )
            guard !Task.isCancelled, searchGate.generation == generation else { return }
            searchStatus = nil

            guard let rankResult else { return }
            switch rankResult {
            case let .success(ranking):
                var rankedModel = editor
                let bestURL = rankedModel.applyAIRanking(ranking, downloadedIndices: downloadedSlotIndices)
                editor = rankedModel
                if let bestURL, let bestPrepared = rankedModel.chosen {
                    stageChosen(url: bestURL, prepared: bestPrepared)
                }
            case let .failure(error):
                aiNotice = error.userSummary ?? Copy.aiRankingFallback
            }
        }
    }

    private func save() {
        applyExpiryTexts()
        guard editor.canSave, let image = editor.chosen else { return }
        do {
            let id: UUID
            if let tempURL = pendingTempURL {
                id = try store.save(draft: editor.draft, tempImageURL: tempURL, replacing: replacing)
                pendingTempURL = nil
            } else if let replacing, chosenSlotURL == nil, !chosenFromScan, !chosenFromGemini {
                id = try store.save(draft: editor.draft, keepingExistingImageFor: replacing)
            } else {
                id = try store.save(draft: editor.draft, image: image, replacing: replacing)
            }
            didSave = true
            searchGate.cancel()
            scanGate.cancel()
            artworkGate.cancel()
            searchStatus = nil
            scanStatus = nil
            artworkStatus = nil
            onClose(id)
        } catch {
            saveMessage = Copy.saveFailed
        }
    }

    private func cancel() {
        searchGate.cancel()
        scanGate.cancel()
        artworkGate.cancel()
        searchStatus = nil
        scanStatus = nil
        artworkStatus = nil
        cleanupPendingTemp()
        onClose(nil)
    }

    private func liveCardPreview(for artwork: CGImage) -> CGImage {
        let member = editor.draft.memberName.trimmingCharacters(in: .whitespacesAndNewlines)
        let number = editor.draft.cardNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        let expiry: String?
        if let month = editor.draft.expiryMonth, let year = editor.draft.expiryYear,
           (1...12).contains(month), (1...9999).contains(year) {
            expiry = expiryDisplay(month: month, year: year)
        } else {
            expiry = nil
        }
        let face = CardFace(
            image: artwork,
            memberName: member.isEmpty ? "Member Name" : member,
            expiryDisplay: expiry,
            displayNumber: number,
            template: editor.draft.template
        )
        return renderCard(face, pixelsPerMillimetre: 6)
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

private func clipboardImageData() -> Data? {
    let pasteboard = NSPasteboard.general
    if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
        for url in urls {
            if let data = try? Data(contentsOf: url), decodeImage(data) != nil {
                return data
            }
        }
    }
    let candidateTypes: [NSPasteboard.PasteboardType] = [
        .png,
        NSPasteboard.PasteboardType(UTType.jpeg.identifier),
        NSPasteboard.PasteboardType(UTType.heic.identifier),
        .tiff,
    ]
    for type in candidateTypes {
        if let data = pasteboard.data(forType: type), !data.isEmpty {
            return data
        }
    }
    return nil
}

private let imageSearchLogger = Logger(subsystem: "app.loyaltybase.LoyaltyBase", category: "ImageSearch")

private func fetchMergedInterpretation(_ requests: [ImageSearchRequest], programName: String) async -> ImageSearchInterpretation? {
    guard !requests.isEmpty else { return nil }

    var batches: [[ImageSearchResult]] = []
    var sawSuccess = false
    var emptyMessage: String?

    // Execute sequentially with pacing (~1.1s between requests) so Brave's 1 QPS rate limit
    // does not drop the logo query with HTTP 429.
    let minInterval: Duration = .milliseconds(1100)
    var lastRequestStart: ContinuousClock.Instant?

    for request in requests {
        if Task.isCancelled { return nil }
        if let previousStart = lastRequestStart {
            let elapsed = previousStart.duration(to: .now)
            if elapsed < minInterval {
                try? await Task.sleep(for: minInterval - elapsed)
            }
            if Task.isCancelled { return nil }
        }
        lastRequestStart = .now
        guard let result = await fetchInterpretation(request) else {
            return nil
        }
        switch result {
        case let .success(results, message):
            sawSuccess = true
            if !results.isEmpty {
                batches.append(results)
            } else if emptyMessage == nil || message == Copy.safeSearchHid {
                emptyMessage = message
            }
        case .failure:
            break
        }
    }

    if Task.isCancelled { return nil }
    let merged = mergeImageSearchResults(batches, limit: 12, prioritizingExactProgramName: programName)
    if !merged.isEmpty {
        return .success(results: merged, message: nil)
    }
    if sawSuccess {
        return .success(results: [], message: emptyMessage ?? Copy.noImages)
    }
    return .failure(message: Copy.searchFailed)
}

private func fetchInterpretation(_ request: ImageSearchRequest) async -> ImageSearchInterpretation? {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = request.timeout
    configuration.timeoutIntervalForResource = request.timeout
    let session = URLSession(configuration: configuration)
    defer { session.finishTasksAndInvalidate() }
    var urlRequest = URLRequest(url: request.url, timeoutInterval: request.timeout)
    urlRequest.setValue(request.token, forHTTPHeaderField: "X-Subscription-Token")
    urlRequest.setValue(braveUserAgent, forHTTPHeaderField: "User-Agent")
    urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")

    for attempt in 0..<2 {
        do {
            let (data, response) = try await session.data(for: urlRequest)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 429 && attempt == 0 {
                imageSearchLogger.warning("Brave image search hit 429; retrying after 1.1s")
                try await Task.sleep(for: .milliseconds(1100))
                continue
            }
            if status != 200 {
                let preview = String(data: data.prefix(200), encoding: .utf8) ?? ""
                imageSearchLogger.error("Brave image search HTTP \(status): \(preview, privacy: .public)")
            }
            return interpretImageSearch(status: status, body: data)
        } catch is CancellationError {
            return nil
        } catch let error as URLError where error.code == .cancelled {
            return nil
        } catch {
            imageSearchLogger.error("Brave image search error: \(error.localizedDescription, privacy: .public)")
            return .failure(message: Copy.searchFailed)
        }
    }
    return .failure(message: Copy.searchFailed)
}

private final class ImageDownloadSession: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private final class Entry {
        var data = Data()
        var continuation: CheckedContinuation<Data?, Never>?
        var finished = false
    }

    private let maxBytes: Int
    private let timeout: TimeInterval
    private let lock = NSLock()
    private var entries: [Int: Entry] = [:]
    private var session: URLSession!

    init(timeout: TimeInterval, maxBytes: Int = maxDownloadedImageBytes) {
        self.timeout = timeout
        self.maxBytes = maxBytes
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        self.session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    func invalidate() {
        session.invalidateAndCancel()
    }

    func download(url: URL) async -> Data? {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue(braveUserAgent, forHTTPHeaderField: "User-Agent")
        let task = session.dataTask(with: request)
        let id = task.taskIdentifier
        let entry = Entry()
        lock.withLock {
            entries[id] = entry
        }

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
                let alreadyFinished = lock.withLock {
                    if !entry.finished {
                        entry.continuation = continuation
                    }
                    return entry.finished
                }
                if alreadyFinished {
                    continuation.resume(returning: nil)
                } else {
                    task.resume()
                }
            }
        } onCancel: {
            task.cancel()
            finish(taskID: id, with: nil)
        }
    }

    private func finish(taskID: Int, with result: Data?) {
        lock.lock()
        guard let entry = entries[taskID], !entry.finished else {
            lock.unlock()
            return
        }
        entry.finished = true
        let pending = entry.continuation
        entry.continuation = nil
        entry.data = Data()
        entries.removeValue(forKey: taskID)
        lock.unlock()
        pending?.resume(returning: result)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse,
              isAcceptableImageDownload(status: http.statusCode, contentLength: http.expectedContentLength) else {
            finish(taskID: dataTask.taskIdentifier, with: nil)
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        let id = dataTask.taskIdentifier
        lock.lock()
        guard let entry = entries[id], !entry.finished else {
            lock.unlock()
            dataTask.cancel()
            return
        }
        if entry.data.count + chunk.count > maxBytes {
            lock.unlock()
            dataTask.cancel()
            finish(taskID: id, with: nil)
            return
        }
        entry.data.append(chunk)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let id = task.taskIdentifier
        if error != nil {
            finish(taskID: id, with: nil)
            return
        }
        lock.lock()
        let payload = entries[id].flatMap { $0.finished ? nil : $0.data }
        lock.unlock()
        finish(taskID: id, with: payload)
    }
}

private struct SearchSuggestionsWebView: NSViewRepresentable {
    let html: String

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        context.coordinator.lastHTML = html
        webView.loadHTMLString(wrappedHTML(html), baseURL: nil)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        guard context.coordinator.lastHTML != html else { return }
        context.coordinator.lastHTML = html
        webView.loadHTMLString(wrappedHTML(html), baseURL: nil)
    }

    private func wrappedHTML(_ snippet: String) -> String {
        """
        <!doctype html>
        <html>
        <head>
        <meta name="color-scheme" content="light dark">
        <style>
        html, body { margin: 0; padding: 0; background: transparent; overflow-x: auto; overflow-y: hidden; }
        </style>
        </head>
        <body>\(snippet)</body>
        </html>
        """
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastHTML: String?

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.navigationType == .linkActivated,
               let url = navigationAction.request.url,
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
