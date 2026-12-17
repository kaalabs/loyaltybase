import CoreGraphics
import Foundation
import ImageIO

public struct VisionImageInput: Equatable, Sendable {
    public var index: Int
    public var title: String
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var jpegBase64: String

    public init(index: Int, title: String, pixelWidth: Int, pixelHeight: Int, jpegBase64: String) {
        self.index = index
        self.title = title
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.jpegBase64 = jpegBase64
    }
}

public struct RankedCandidate: Equatable, Sendable {
    public var index: Int
    public var score: Int
    public var reason: String

    public init(index: Int, score: Int, reason: String) {
        self.index = index
        self.score = score
        self.reason = reason
    }
}

public func makeVisionThumbnailJPEG(_ image: CGImage, maxDimension: Int = 288, quality: Double = 0.68) -> Data? {
    let sourceWidth = image.width
    let sourceHeight = image.height
    guard sourceWidth > 0, sourceHeight > 0 else { return nil }

    let limit = max(32, maxDimension)
    let longest = max(sourceWidth, sourceHeight)
    let targetWidth: Int
    let targetHeight: Int
    if longest > limit {
        let scale = Double(limit) / Double(longest)
        targetWidth = max(1, Int((Double(sourceWidth) * scale).rounded()))
        targetHeight = max(1, Int((Double(sourceHeight) * scale).rounded()))
    } else {
        targetWidth = sourceWidth
        targetHeight = sourceHeight
    }

    guard let context = CGContext(
        data: nil,
        width: targetWidth,
        height: targetHeight,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
    guard let resized = context.makeImage() else { return nil }

    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else {
        return nil
    }
    let clampedQuality = min(1.0, max(0.2, quality))
    let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: clampedQuality]
    CGImageDestinationAddImage(destination, resized, options as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return output as Data
}

public func makeCardPreviewThumbnailJPEG(
    _ image: CGImage,
    memberName: String = "Alex Lind",
    displayNumber: String = "4539 2218 0041",
    expiryDisplay: String? = "08/2028",
    cardTemplate: CardTemplate = .barcode,
    quality: Double = 0.72
) -> Data? {
    let name = memberName.trimmingCharacters(in: .whitespacesAndNewlines)
    let number = displayNumber.trimmingCharacters(in: .whitespacesAndNewlines)
    let face = CardFace(
        image: image,
        memberName: name.isEmpty ? "Alex Lind" : name,
        expiryDisplay: expiryDisplay,
        displayNumber: number.isEmpty ? "4539 2218 0041" : number,
        template: cardTemplate
    )
    // 4 px/mm produces an exact 300x189 preview with the real crop, scrim, and code region.
    let rendered = renderCard(face, pixelsPerMillimetre: 4)
    return makeVisionThumbnailJPEG(rendered, maxDimension: 360, quality: quality)
}

public func localImageQualityAdjustment(
    pixelWidth: Int,
    pixelHeight: Int,
    cardTemplate: CardTemplate = .barcode
) -> Int {
    guard pixelWidth > 0, pixelHeight > 0 else { return -15 }
    var adjustment = 0

    // Resolution quality for print card artwork region
    switch cardTemplate {
    case .barcode:
        if pixelWidth >= 600 && pixelHeight >= 350 {
            adjustment += 4
        } else if pixelWidth < 250 || pixelHeight < 160 {
            adjustment -= 10
        } else if pixelWidth < 400 || pixelHeight < 240 {
            adjustment -= 4
        }
    case .qrCode:
        if pixelWidth >= 450 && pixelHeight >= 450 {
            adjustment += 4
        } else if pixelWidth < 220 || pixelHeight < 220 {
            adjustment -= 10
        } else if pixelWidth < 340 || pixelHeight < 340 {
            adjustment -= 4
        }
    }

    // Aspect ratio match: ID-1 landscape (~1.586:1) for barcode vs ~0.95:1 square left panel for QR
    let aspect = Double(pixelWidth) / Double(pixelHeight)
    switch cardTemplate {
    case .barcode:
        if (1.25...2.10).contains(aspect) {
            adjustment += 3
        } else if aspect < 0.80 || aspect > 3.20 {
            adjustment -= 5
        }
    case .qrCode:
        if (0.75...1.45).contains(aspect) {
            adjustment += 3
        } else if aspect < 0.55 || aspect > 2.40 {
            adjustment -= 5
        }
    }

    return adjustment
}

public func combineVisualAndLocalScores(
    _ ranked: [RankedCandidate],
    candidates: [VisionImageInput],
    cardTemplate: CardTemplate = .barcode
) -> [RankedCandidate] {
    let byIndex = Dictionary(uniqueKeysWithValues: candidates.map { ($0.index, $0) })
    let adjusted = ranked.map { item -> RankedCandidate in
        guard let candidate = byIndex[item.index] else { return item }
        let delta = localImageQualityAdjustment(
            pixelWidth: candidate.pixelWidth,
            pixelHeight: candidate.pixelHeight,
            cardTemplate: cardTemplate
        )
        // Only grant positive print-quality bonuses to on-brand candidates.
        let appliedDelta = (item.score < 40 && delta > 0) ? 0 : delta
        let finalScore = min(100, max(0, item.score + appliedDelta))
        return RankedCandidate(index: item.index, score: finalScore, reason: item.reason)
    }
    return adjusted.sorted { lhs, rhs in
        if lhs.score != rhs.score { return lhs.score > rhs.score }
        return lhs.index < rhs.index
    }
}

public func parseQueryPlan(from text: String, fallbackProgramName: String) -> [String] {
    let trimmedProgram = fallbackProgramName.trimmingCharacters(in: .whitespacesAndNewlines)
    let fallback = trimmedProgram + " loyalty card"
    let programTokens = queryTokens(in: trimmedProgram)

    for candidateData in extractJSONCandidateDatas(from: text) {
        guard let object = try? JSONSerialization.jsonObject(with: candidateData) else { continue }
        let rawList: [String]?
        if let dict = object as? [String: Any], let arr = dict["queries"] as? [Any] {
            rawList = arr.compactMap { $0 as? String }
        } else if let arr = object as? [Any] {
            rawList = arr.compactMap { $0 as? String }
        } else {
            rawList = nil
        }
        guard let rawList else { continue }

        var seen = Set<String>()
        var exactMatches: [String] = []
        var partialMatches: [String] = []
        for raw in rawList {
            let cleaned = raw
                .replacingOccurrences(of: "\"", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, cleaned.count <= 120 else { continue }
            let key = cleaned.lowercased()
            guard seen.insert(key).inserted else { continue }

            let qTokens = queryTokens(in: cleaned)
            if queryContainsExactSequence(programTokens, in: qTokens) {
                exactMatches.append(cleaned)
            } else if programTokens.count > 1, programTokens.contains(where: { qTokens.contains($0) }) {
                // Multi-word program: keep partial brand match only after exact full-name queries.
                partialMatches.append(cleaned)
            }
            // Single-word translations/respellings (e.g. "beaver" for "bever") are dropped.
        }
        let ordered = Array((exactMatches + partialMatches).prefix(3))
        if !ordered.isEmpty {
            return ordered
        }
    }
    return [fallback]
}

public func parseVisualRanking(from text: String, candidateCount: Int) -> [RankedCandidate]? {
    guard candidateCount > 0 else { return nil }

    for candidateData in extractJSONCandidateDatas(from: text) {
        guard let json = try? JSONSerialization.jsonObject(with: candidateData) else { continue }
        let rawItems: [[String: Any]]?
        if let dict = json as? [String: Any] {
            rawItems = (dict["ranked"] as? [[String: Any]])
                ?? (dict["rankings"] as? [[String: Any]])
                ?? (dict["results"] as? [[String: Any]])
                ?? (dict["candidates"] as? [[String: Any]])
        } else if let array = json as? [[String: Any]] {
            rawItems = array
        } else {
            rawItems = nil
        }
        if let rawItems, let parsed = parseRankedItems(rawItems, candidateCount: candidateCount) {
            return parsed
        }
    }

    // Salvage complete candidate objects if the model hit a token limit mid-JSON.
    let salvaged = salvageTruncatedRankingItems(from: text)
    return parseRankedItems(salvaged, candidateCount: candidateCount)
}

// MARK: - Internal JSON & Parsing Helpers

private func queryTokens(in text: String) -> [String] {
    text.lowercased()
        .components(separatedBy: CharacterSet.alphanumerics.inverted)
        .filter { !$0.isEmpty }
}

private func queryContainsExactSequence(_ needle: [String], in haystack: [String]) -> Bool {
    guard !needle.isEmpty, haystack.count >= needle.count else { return false }
    if needle.count == 1 {
        return haystack.contains(needle[0])
    }
    for start in 0...(haystack.count - needle.count) {
        if (0..<needle.count).allSatisfy({ haystack[start + $0] == needle[$0] }) {
            return true
        }
    }
    return false
}

private func parseRankedItems(_ items: [[String: Any]], candidateCount: Int) -> [RankedCandidate]? {
    var seen = Set<Int>()
    var ranked: [RankedCandidate] = []
    for (position, item) in items.enumerated() {
        let rawIndex = item["index"] ?? item["candidate"] ?? item["candidate_index"] ?? item["id"]
        guard let index = parseFlexibleInt(rawIndex),
              (0..<candidateCount).contains(index),
              seen.insert(index).inserted else {
            continue
        }
        let score: Int
        if let subScore = parseSubScores(item) {
            score = subScore
        } else if let parsedScore = parseFlexibleScore(item["score"] ?? item["rating"]) {
            score = parsedScore
        } else {
            score = max(0, 100 - position * 5)
        }
        let rawReason = (item["reason"] as? String)
            ?? (item["rationale"] as? String)
            ?? (item["explanation"] as? String)
            ?? (item["note"] as? String)
            ?? ""
        let reason = rawReason.trimmingCharacters(in: .whitespacesAndNewlines)
        ranked.append(RankedCandidate(index: index, score: score, reason: reason))
    }
    guard !ranked.isEmpty else { return nil }
    return ranked.sorted { lhs, rhs in
        if lhs.score != rhs.score { return lhs.score > rhs.score }
        return lhs.index < rhs.index
    }
}

private func parseSubScores(_ item: [String: Any]) -> Int? {
    guard let rawBrand = parseFlexibleInt(item["brand"]),
          let rawClean = parseFlexibleInt(item["clean"]),
          let rawFit = parseFlexibleInt(item["fit"]) else {
        return nil
    }
    let brand = min(40, max(0, rawBrand))
    let clean = min(35, max(0, rawClean))
    let fit = min(25, max(0, rawFit))
    let total = brand + clean + fit
    // Prevent a clean off-brand/blank image from outranking a genuine brand card.
    if brand < 20 {
        return min(total, brand)
    }
    return total
}

private func parseFlexibleInt(_ value: Any?) -> Int? {
    switch value {
    case let intVal as Int:
        return intVal
    case let num as NSNumber:
        return num.intValue
    case let str as String:
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        if let i = Int(trimmed) { return i }
        if let d = Double(trimmed) { return Int(d.rounded()) }
        return nil
    default:
        return nil
    }
}

private func parseFlexibleScore(_ value: Any?) -> Int? {
    let doubleVal: Double?
    switch value {
    case let intVal as Int:
        return min(100, max(0, intVal))
    case let num as NSNumber:
        doubleVal = num.doubleValue
    case let str as String:
        doubleVal = Double(str.trimmingCharacters(in: .whitespacesAndNewlines))
    default:
        doubleVal = nil
    }
    guard let doubleVal, doubleVal.isFinite else { return nil }
    let scaled = (doubleVal > 0 && doubleVal <= 1.0) ? doubleVal * 100.0 : doubleVal
    return min(100, max(0, Int(scaled.rounded())))
}

private func salvageTruncatedRankingItems(from text: String) -> [[String: Any]] {
    var results: [[String: Any]] = []
    let chars = Array(text)
    var index = 0
    while index < chars.count {
        if chars[index] == "{" {
            if let end = findMatchingBrace(in: chars, start: index) {
                let slice = String(chars[index...end])
                if let data = slice.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   obj["index"] != nil || obj["candidate"] != nil || obj["candidate_index"] != nil {
                    results.append(obj)
                }
                index = end + 1
                continue
            }
        }
        index += 1
    }
    return results
}

func extractJSONObjectData(from text: String) -> Data? {
    for data in extractJSONCandidateDatas(from: text) {
        if (try? JSONSerialization.jsonObject(with: data)) is [String: Any] {
            return data
        }
    }
    return nil
}

func extractJSONCandidateDatas(from text: String) -> [Data] {
    var results: [Data] = []
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

    // 1. Direct parse
    if let direct = trimmed.data(using: .utf8),
       (try? JSONSerialization.jsonObject(with: direct)) != nil {
        results.append(direct)
        return results
    }

    // 2. Markdown code fences (```json ... ``` or ``` ... ```)
    if trimmed.contains("```") {
        let segments = trimmed.components(separatedBy: "```")
        for idx in stride(from: 1, to: segments.count, by: 2) {
            var block = segments[idx].trimmingCharacters(in: .whitespacesAndNewlines)
            if let newline = block.firstIndex(of: "\n") {
                let firstLine = block[..<newline].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if firstLine == "json" || firstLine == "javascript" {
                    block = String(block[block.index(after: newline)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            if let data = block.data(using: .utf8),
               (try? JSONSerialization.jsonObject(with: data)) != nil {
                results.append(data)
            }
        }
    }

    // 3. Balanced top-level {...} or [...] spans (preferring later blocks first)
    let chars = Array(trimmed)
    var balanced: [Data] = []
    var i = 0
    while i < chars.count {
        if chars[i] == "{" || chars[i] == "[" {
            if let end = findMatchingDelimiter(in: chars, start: i) {
                let slice = String(chars[i...end])
                if let data = slice.data(using: .utf8),
                   (try? JSONSerialization.jsonObject(with: data)) != nil {
                    balanced.append(data)
                }
                i = end + 1
                continue
            }
        }
        i += 1
    }
    results.append(contentsOf: balanced.reversed())
    return results
}

private func findMatchingBrace(in chars: [Character], start: Int) -> Int? {
    guard start < chars.count, chars[start] == "{" else { return nil }
    return findMatchingDelimiter(in: chars, start: start)
}

private func findMatchingDelimiter(in chars: [Character], start: Int) -> Int? {
    guard start < chars.count else { return nil }
    let open = chars[start]
    let close: Character = (open == "{") ? "}" : "]"
    var depth = 0
    var inString = false
    var escaped = false
    for idx in start..<chars.count {
        let ch = chars[idx]
        if inString {
            if escaped {
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "\"" {
                inString = false
            }
            continue
        }
        if ch == "\"" {
            inString = true
        } else if ch == open {
            depth += 1
        } else if ch == close {
            depth -= 1
            if depth == 0 {
                return idx
            }
        }
    }
    return nil
}
