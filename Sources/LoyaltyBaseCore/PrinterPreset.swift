import Foundation

public struct CardPrinterPreset: Sendable, Equatable {
    public var mediaTypeLabel: String
    public var paperSourceLabel: String
    public var printQualityLabel: String
    public var blackAndWhitePhotoPrint: Bool
    public var renderingIntentLabel: String

    public init(
        mediaTypeLabel: String,
        paperSourceLabel: String,
        printQualityLabel: String,
        blackAndWhitePhotoPrint: Bool,
        renderingIntentLabel: String
    ) {
        self.mediaTypeLabel = mediaTypeLabel
        self.paperSourceLabel = paperSourceLabel
        self.printQualityLabel = printQualityLabel
        self.blackAndWhitePhotoPrint = blackAndWhitePhotoPrint
        self.renderingIntentLabel = renderingIntentLabel
    }

    public static let `default` = CardPrinterPreset(
        mediaTypeLabel: "Plain Paper",
        paperSourceLabel: "Top Feed",
        printQualityLabel: "High",
        blackAndWhitePhotoPrint: false,
        renderingIntentLabel: "No Color Correction"
    )
}

public struct PrintSettingEntry: Sendable, Equatable {
    public var key: String
    public var value: String

    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }
}

public struct PPDChoice: Sendable, Equatable {
    public var key: String
    public var label: String?

    public init(key: String, label: String?) {
        self.key = key
        self.label = label
    }
}

public struct PPDOption: Sendable, Equatable {
    public var key: String
    public var label: String?
    public var choices: [PPDChoice]

    public init(key: String, label: String?, choices: [PPDChoice]) {
        self.key = key
        self.label = label
        self.choices = choices
    }

    public func choiceKey(matchingLabels labels: [String], fallbackKeys: [String] = []) -> String? {
        for label in labels {
            let normalized = normalizePPDToken(label)
            if let match = choices.first(where: {
                if let choiceLabel = $0.label, normalizePPDToken(choiceLabel) == normalized {
                    return true
                }
                return false
            }) {
                return match.key
            }
        }
        for key in fallbackKeys {
            let normalized = normalizePPDToken(key)
            if let match = choices.first(where: { normalizePPDToken($0.key) == normalized }) {
                return match.key
            }
        }
        return nil
    }
}

public func parsePPDOptions(_ ppdContents: String) -> [String: PPDOption] {
    var options: [String: PPDOption] = [:]
    var currentKey: String?
    var currentLabel: String?
    var currentChoices: [PPDChoice] = []

    func flushCurrent() {
        guard let key = currentKey else { return }
        options[key] = PPDOption(key: key, label: currentLabel, choices: currentChoices)
        currentKey = nil
        currentLabel = nil
        currentChoices = []
    }

    for rawLine in ppdContents.split(whereSeparator: \.isNewline) {
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        guard line.hasPrefix("*") else { continue }
        if line.hasPrefix("*%") { continue }

        if line.hasPrefix("*OpenUI") {
            flushCurrent()
            if let parsed = parseOpenUILine(line) {
                currentKey = parsed.key
                currentLabel = parsed.label
                currentChoices = []
            }
            continue
        }

        if line.hasPrefix("*CloseUI") {
            flushCurrent()
            continue
        }

        guard let activeKey = currentKey else { continue }
        if let choice = parseChoiceLine(line, optionKey: activeKey) {
            currentChoices.append(choice)
        }
    }

    flushCurrent()
    return options
}

public func resolveCardPrinterSettings(
    ppdContents: String?,
    printerName: String? = nil,
    printerType: String? = nil,
    preset: CardPrinterPreset = .default
) -> [PrintSettingEntry] {
    guard let ppdContents else {
        return fallbackSettingsWithoutPPD(printerName: printerName, printerType: printerType, preset: preset)
    }

    let options = parsePPDOptions(ppdContents)
    var entries: [PrintSettingEntry] = []

    let isCanonIJ = options.keys.contains(where: { $0.hasPrefix("CNIJ") })
    if isCanonIJ {
        entries.append(contentsOf: resolveCanonIJSettings(options: options, preset: preset))
    }

    entries.append(contentsOf: resolveStandardCUPSSettings(options: options, preset: preset, isCanonIJ: isCanonIJ))
    return entries
}

private func resolveCanonIJSettings(
    options: [String: PPDOption],
    preset: CardPrinterPreset
) -> [PrintSettingEntry] {
    var entries: [PrintSettingEntry] = []
    let isPlainPaper = normalizePPDToken(preset.mediaTypeLabel) == normalizePPDToken("Plain Paper")

    if let mediaOption = options["CNIJMediaType"],
       let value = mediaOption.choiceKey(matchingLabels: [preset.mediaTypeLabel]) {
        entries.append(PrintSettingEntry(key: "CNIJMediaType", value: value))
        if isPlainPaper {
            entries.append(PrintSettingEntry(key: "CNIJClearInkMode", value: "0"))
        }
    }

    if let supplyOption = options["CNIJMediaSupply"],
       let value = supplyOption.choiceKey(matchingLabels: [preset.paperSourceLabel]) {
        entries.append(PrintSettingEntry(key: "CNIJMediaSupply", value: value))
    }

    if let modeOption = options["CNIJPrintMode2"],
       let value = modeOption.choiceKey(matchingLabels: [preset.printQualityLabel]) {
        entries.append(PrintSettingEntry(key: "CNIJPrintMode2", value: value))
        entries.append(PrintSettingEntry(key: "CNIJPrintMode", value: value))

        if let qualityLabels = canonQualityLevelLabels(
            mediaTypeLabel: preset.mediaTypeLabel,
            printQualityLabel: preset.printQualityLabel
        ) {
            if let qualityOption = options["CNIJPrintQuality"],
               let qualityValue = qualityOption.choiceKey(matchingLabels: qualityLabels) {
                entries.append(PrintSettingEntry(key: "CNIJPrintQuality", value: qualityValue))
            }
            if let sliderOption = options["CNIJPQualitySlider"],
               let sliderValue = sliderOption.choiceKey(matchingLabels: qualityLabels) {
                entries.append(PrintSettingEntry(key: "CNIJPQualitySlider", value: sliderValue))
            }
        }
    }

    let bwLabels = preset.blackAndWhitePhotoPrint ? ["ON"] : ["OFF"]
    let bwFallback = preset.blackAndWhitePhotoPrint ? ["1"] : ["0"]
    if let grayOption = options["CNIJGrayScale"],
       let value = grayOption.choiceKey(matchingLabels: bwLabels, fallbackKeys: bwFallback) {
        entries.append(PrintSettingEntry(key: "CNIJGrayScale", value: value))
    }
    if let grayCheckOption = options["CNIJGrayScaleCheckBox"],
       let value = grayCheckOption.choiceKey(matchingLabels: bwLabels, fallbackKeys: bwFallback) {
        entries.append(PrintSettingEntry(key: "CNIJGrayScaleCheckBox", value: value))
    }
    if let rgb2GrayOption = options["CNIJRGB2GrayConvert"],
       let value = rgb2GrayOption.choiceKey(matchingLabels: bwFallback, fallbackKeys: bwFallback) {
        entries.append(PrintSettingEntry(key: "CNIJRGB2GrayConvert", value: value))
    }

    if let intentOption = options["CNIJIntent2"],
       let value = intentOption.choiceKey(matchingLabels: [preset.renderingIntentLabel]) {
        // Canon's Rendering Intent option applies under Canon Color Matching (vendor color matching).
        entries.append(PrintSettingEntry(key: "AP_ColorMatchingMode", value: "AP_VendorColorMatching"))
        entries.append(PrintSettingEntry(key: "CNIJColorMatchingMode", value: "0"))
        entries.append(PrintSettingEntry(key: "CNIJIntent2", value: value))
    }

    return entries
}

private func resolveStandardCUPSSettings(
    options: [String: PPDOption],
    preset: CardPrinterPreset,
    isCanonIJ: Bool
) -> [PrintSettingEntry] {
    var entries: [PrintSettingEntry] = []

    if !isCanonIJ {
        if let mediaOption = options["MediaType"] {
            let labels = [preset.mediaTypeLabel, "Plain"]
            let fallbacks = normalizePPDToken(preset.mediaTypeLabel) == normalizePPDToken("Plain Paper")
                ? ["stationery", "Plain", "PlainPaper", "plain"]
                : [preset.mediaTypeLabel]
            if let value = mediaOption.choiceKey(matchingLabels: labels, fallbackKeys: fallbacks) {
                entries.append(PrintSettingEntry(key: "MediaType", value: value))
            }
        }

        if let slotOption = options["InputSlot"] {
            let labels = [preset.paperSourceLabel, "Top"]
            let fallbacks = normalizePPDToken(preset.paperSourceLabel) == normalizePPDToken("Top Feed")
                ? ["top", "TopFeed", "Top"]
                : [preset.paperSourceLabel]
            if let value = slotOption.choiceKey(matchingLabels: labels, fallbackKeys: fallbacks) {
                entries.append(PrintSettingEntry(key: "InputSlot", value: value))
            }
        }

        if let qualityOption = options["cupsPrintQuality"],
           let value = qualityOption.choiceKey(
            matchingLabels: [preset.printQualityLabel],
            fallbackKeys: [preset.printQualityLabel]
           ) {
            entries.append(PrintSettingEntry(key: "cupsPrintQuality", value: value))
        }

        if let colorOption = options["ColorModel"], colorOption.choices.count > 1 {
            if preset.blackAndWhitePhotoPrint {
                if let value = colorOption.choiceKey(
                    matchingLabels: ["Grayscale", "Gray", "Black and White"],
                    fallbackKeys: ["Gray", "Grayscale", "DeviceGray"]
                ) {
                    entries.append(PrintSettingEntry(key: "ColorModel", value: value))
                }
            } else {
                if let value = colorOption.choiceKey(
                    matchingLabels: ["Color", "RGB"],
                    fallbackKeys: ["RGB", "DeviceRGB", "Color"]
                ) {
                    entries.append(PrintSettingEntry(key: "ColorModel", value: value))
                }
            }
        }
    }

    return entries
}

private func fallbackSettingsWithoutPPD(
    printerName: String?,
    printerType: String?,
    preset: CardPrinterPreset
) -> [PrintSettingEntry] {
    let combined = [printerName, printerType]
        .compactMap { $0?.lowercased() }
        .joined(separator: " ")
    guard combined.contains("canon"), !combined.contains("airprint") else {
        return []
    }
    guard preset == .default else {
        return []
    }
    return [
        PrintSettingEntry(key: "CNIJMediaType", value: "0"),
        PrintSettingEntry(key: "CNIJClearInkMode", value: "0"),
        PrintSettingEntry(key: "CNIJMediaSupply", value: "7"),
        PrintSettingEntry(key: "CNIJPrintMode2", value: "2"),
        PrintSettingEntry(key: "CNIJPrintMode", value: "2"),
        PrintSettingEntry(key: "CNIJPrintQuality", value: "10"),
        PrintSettingEntry(key: "CNIJPQualitySlider", value: "3"),
        PrintSettingEntry(key: "CNIJGrayScale", value: "0"),
        PrintSettingEntry(key: "CNIJGrayScaleCheckBox", value: "0"),
        PrintSettingEntry(key: "CNIJRGB2GrayConvert", value: "0"),
        PrintSettingEntry(key: "AP_ColorMatchingMode", value: "AP_VendorColorMatching"),
        PrintSettingEntry(key: "CNIJColorMatchingMode", value: "0"),
        PrintSettingEntry(key: "CNIJIntent2", value: "1001"),
    ]
}

private func canonQualityLevelLabels(
    mediaTypeLabel: String,
    printQualityLabel: String
) -> [String]? {
    let media = normalizePPDToken(mediaTypeLabel)
    let quality = normalizePPDToken(printQualityLabel)
    if media == normalizePPDToken("Plain Paper") {
        switch quality {
        case normalizePPDToken("High"):
            return ["Normal(Fine)"]
        case normalizePPDToken("Standard"):
            return ["Normal(Fast)"]
        default:
            return nil
        }
    }
    return nil
}

private func parseOpenUILine(_ line: String) -> (key: String, label: String?)? {
    // Format: *OpenUI *Key/Label: PickOne  or  *OpenUI *Key: PickOne
    let remainder = line.dropFirst("*OpenUI".count).trimmingCharacters(in: .whitespaces)
    guard remainder.hasPrefix("*"),
          let colonIndex = remainder.firstIndex(of: ":") else {
        return nil
    }
    let spec = remainder[remainder.index(after: remainder.startIndex)..<colonIndex]
    return splitPPDKeyAndLabel(spec)
}

private func parseChoiceLine(_ line: String, optionKey: String) -> PPDChoice? {
    let prefix = "*\(optionKey)"
    guard line.hasPrefix(prefix) else { return nil }
    let afterPrefix = line.dropFirst(prefix.count)
    guard let first = afterPrefix.first, first == " " || first == "\t" else { return nil }
    let remainder = afterPrefix.trimmingCharacters(in: .whitespaces)
    guard let colonIndex = remainder.firstIndex(of: ":") else { return nil }
    let spec = remainder[..<colonIndex]
    guard let parsed = splitPPDKeyAndLabel(spec) else { return nil }
    return PPDChoice(key: parsed.key, label: parsed.label)
}

private func splitPPDKeyAndLabel(_ spec: Substring) -> (key: String, label: String?)? {
    if let slashIndex = spec.firstIndex(of: "/") {
        let key = spec[..<slashIndex].trimmingCharacters(in: .whitespaces)
        let label = spec[spec.index(after: slashIndex)...].trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return nil }
        return (key, label.isEmpty ? nil : label)
    } else {
        let key = spec.trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return nil }
        return (key, nil)
    }
}

private func normalizePPDToken(_ value: String) -> String {
    value
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
}
