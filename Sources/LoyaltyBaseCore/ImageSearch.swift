import CoreGraphics
import Foundation
import ImageIO

public let webImageUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
public let maxDownloadedImageBytes = 25 * 1024 * 1024
public let maxFetchedPageBytes = 512 * 1024

public func isAcceptableImageDownload(status: Int, contentLength: Int64) -> Bool {
    guard (200...299).contains(status) else { return false }
    if contentLength > Int64(maxDownloadedImageBytes) {
        return false
    }
    return true
}

public func isAcceptableHTMLResponse(status: Int, contentLength: Int64, mimeType: String?) -> Bool {
    guard (200...299).contains(status) else { return false }
    if contentLength > Int64(maxFetchedPageBytes * 4) {
        return false
    }
    if let mime = mimeType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !mime.isEmpty {
        return mime.contains("html") || mime.contains("xhtml") || mime == "text/plain"
    }
    return true
}

public struct ImageSearchResult: Equatable, Sendable {
    public var title: String
    public var imageURL: URL
    public var sourcePageURL: URL?

    public init(title: String, imageURL: URL, sourcePageURL: URL? = nil) {
        self.title = title
        self.imageURL = imageURL
        self.sourcePageURL = sourcePageURL
    }
}

public enum ImageSearchInterpretation: Equatable, Sendable {
    case success(results: [ImageSearchResult], message: String?)
    case failure(message: String)
}

public struct PreparedImage: Equatable, Sendable {
    public var data: Data
    public var fileExtension: String

    public init(data: Data, fileExtension: String) {
        self.data = data
        self.fileExtension = fileExtension
    }
}

/// Validates that a URL is an http(s) URL suitable for raster image downloading (rejecting
/// SVGs, favicons, tracking pixels, and non-image page/script extensions).
public func isLikelyDownloadableRasterImageURL(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          let host = url.host?.lowercased(),
          !host.isEmpty else {
        return false
    }

    let blockedHosts = [
        "doubleclick.net",
        "google-analytics.com",
        "googletagmanager.com",
        "googlesyndication.com",
        "googleadservices.com",
        "adservice.google.com",
        "scorecardresearch.com",
        "quantserve.com",
        "bat.bing.com",
        "pixel.wp.com",
        "gravatar.com",
    ]
    if blockedHosts.contains(where: { host == $0 || host.hasSuffix(".\($0)") }) {
        return false
    }

    let pathLower = url.path.lowercased()
    if host.contains("facebook.com") && pathLower.hasPrefix("/tr") {
        return false
    }

    let ext = url.pathExtension.lowercased()
    let rejectedExtensions: Set<String> = [
        "svg", "svgz", "ico", "cur", "pdf", "js", "mjs", "css",
        "html", "htm", "xhtml", "xml", "json", "txt", "mp4", "webm", "mov",
    ]
    if rejectedExtensions.contains(ext) {
        return false
    }

    let fullLower = url.absoluteString.lowercased()
    let blockedMarkers = [
        "1x1", "spacer.", "blank.gif", "pixel.gif", "pixel.png",
        "tracking", "beacon", "/favicon", "favicon.", "sprite",
        "spinner", "loading.", "placeholder",
    ]
    if blockedMarkers.contains(where: { fullLower.contains($0) }) {
        return false
    }

    return true
}

/// Extracts high-signal raster image candidates (Open Graph, Twitter Card, JSON-LD logos/images,
/// touch icons, and brand/card `<img>` tags) from a Google-grounded web page's HTML.
public func extractImageCandidatesFromHTML(
    _ html: String,
    pageURL: URL,
    pageTitle: String = "",
    programName: String = "",
    cardTemplate: CardTemplate = .barcode,
    limit: Int = 8
) -> [ImageSearchResult] {
    guard limit > 0, !html.isEmpty else { return [] }

    struct ScoredCandidate {
        var result: ImageSearchResult
        var priority: Int
        var order: Int
    }

    let trimmedPageTitle = pageTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    let fallbackTitle = trimmedPageTitle.isEmpty ? (pageURL.host ?? "") : trimmedPageTitle
    let programTokens = alphanumericTokens(in: programName)
    let brandKeywords = [
        "logo", "card", "kaart", "bonus", "loyalty", "member",
        "pass", "club", "reward", "brand", "wordmark", "emblem", "badge",
    ]

    var candidates: [ScoredCandidate] = []
    var seen = Set<URL>()
    var order = 0

    func consider(rawURL: String, title: String, basePriority: Int) {
        guard let resolved = resolveWebImageURL(rawURL, relativeTo: pageURL),
              isLikelyDownloadableRasterImageURL(resolved) else {
            return
        }
        let cleanedTitle = decodeHTMLEntities(title).trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTitle = cleanedTitle.isEmpty ? fallbackTitle : cleanedTitle
        let candidate = ImageSearchResult(title: effectiveTitle, imageURL: resolved, sourcePageURL: pageURL)

        var priority = basePriority
        if !programTokens.isEmpty && matchesExactProgramName(programName, in: candidate) {
            priority += 20
        }
        let combinedLower = (effectiveTitle + " " + resolved.absoluteString).lowercased()
        if brandKeywords.contains(where: { combinedLower.contains($0) }) {
            priority += 10
        }
        if resolved.host?.lowercased() == "upload.wikimedia.org" {
            priority += 15
        }
        let ext = resolved.pathExtension.lowercased()
        if ext == "png" || ext == "webp" || ext == "jpg" || ext == "jpeg" {
            priority += 4
        }

        if seen.insert(resolved).inserted {
            candidates.append(ScoredCandidate(result: candidate, priority: priority, order: order))
            order += 1
        }
    }

    // 1. Open Graph & Twitter Card meta tags
    for tag in findHTMLTags(named: "meta", in: html) {
        let attrs = parseHTMLAttributes(in: tag)
        let key = (attrs["property"] ?? attrs["name"] ?? "").lowercased()
        guard let content = attrs["content"], !content.isEmpty else { continue }
        switch key {
        case "og:image", "og:image:secure_url", "og:image:url":
            consider(rawURL: content, title: fallbackTitle, basePriority: 85)
        case "twitter:image", "twitter:image:src":
            consider(rawURL: content, title: fallbackTitle, basePriority: 80)
        default:
            break
        }
    }

    // 2. JSON-LD Organization / Brand logo & image URLs
    for jsonBlock in extractJSONLDBlocks(in: html) {
        guard let data = jsonBlock.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else { continue }
        for (kind, rawURL) in extractJSONLDImageURLs(from: object) {
            let base = (kind == "logo") ? 92 : 78
            let title = (kind == "logo") ? "\(fallbackTitle) logo" : fallbackTitle
            consider(rawURL: rawURL, title: title, basePriority: base)
        }
    }

    // 3. Apple touch icons (usually clean square high-res brand marks; extra valuable for QR template)
    for tag in findHTMLTags(named: "link", in: html) {
        let attrs = parseHTMLAttributes(in: tag)
        let rel = (attrs["rel"] ?? "").lowercased()
        guard rel.contains("apple-touch-icon"),
              let href = attrs["href"], !href.isEmpty else { continue }
        let base = cardTemplate == .qrCode ? 82 : 62
        consider(rawURL: href, title: "\(fallbackTitle) icon", basePriority: base)
    }

    // 4. Relevant <img> tags (preferring highest-width raster srcset candidate or src / data-src)
    for tag in findHTMLTags(named: "img", in: html) {
        let attrs = parseHTMLAttributes(in: tag)
        if let widthStr = attrs["width"], let w = Int(widthStr), w > 0, w < 48 { continue }
        if let heightStr = attrs["height"], let h = Int(heightStr), h > 0, h < 48 { continue }

        let rawURL = bestRasterURLFromSrcset(attrs["srcset"] ?? attrs["data-srcset"])
            ?? attrs["data-src"]
            ?? attrs["data-original"]
            ?? attrs["src"]
        guard let rawURL, !rawURL.isEmpty else { continue }

        let alt = attrs["alt"] ?? ""
        let imgTitle = alt.isEmpty ? (attrs["title"] ?? fallbackTitle) : alt
        let metaText = [alt, attrs["class"] ?? "", attrs["id"] ?? "", rawURL].joined(separator: " ").lowercased()
        let hasBrandSignal = brandKeywords.contains(where: { metaText.contains($0) })
            || (!programTokens.isEmpty && containsExactTokenSequence(programTokens, in: alphanumericTokens(in: metaText)))
        let isWikimedia = rawURL.lowercased().contains("upload.wikimedia.org")
        guard hasBrandSignal || isWikimedia else { continue }

        let base = (metaText.contains("logo") || metaText.contains("card") || metaText.contains("kaart")) ? 84 : 68
        consider(rawURL: rawURL, title: imgTitle, basePriority: base)
    }

    return candidates
        .sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            return lhs.order < rhs.order
        }
        .prefix(limit)
        .map(\.result)
}

/// Returns true when the result's title or URL contains the exact program name on token boundaries
/// (so e.g. "bever" matches "Bever klantenkaart" and "bever.nl", but NOT "beaver" or "beverages").
public func matchesExactProgramName(_ programName: String, in result: ImageSearchResult) -> Bool {
    let tokens = alphanumericTokens(in: programName)
    guard !tokens.isEmpty else { return false }
    if containsExactTokenSequence(tokens, in: alphanumericTokens(in: result.title)) {
        return true
    }
    let urlString = result.imageURL.absoluteString.removingPercentEncoding ?? result.imageURL.absoluteString
    let urlTokens = alphanumericTokens(in: urlString)
    if containsExactTokenSequence(tokens, in: urlTokens) {
        return true
    }
    if let sourceURL = result.sourcePageURL {
        let sourceString = sourceURL.absoluteString.removingPercentEncoding ?? sourceURL.absoluteString
        let sourceTokens = alphanumericTokens(in: sourceString)
        if containsExactTokenSequence(tokens, in: sourceTokens) {
            return true
        }
        if tokens.count > 1, sourceTokens.contains(tokens.joined()) {
            return true
        }
    }
    if tokens.count > 1 {
        let joined = tokens.joined()
        if urlTokens.contains(joined) {
            return true
        }
    }
    return false
}

/// Round-robin interleaves results across multiple query batches while deduplicating by image URL.
/// When `prioritizingExactProgramName` is provided, results matching the exact program name are placed
/// ahead of loose/translated matches before capping at `limit`.
public func mergeImageSearchResults(
    _ batches: [[ImageSearchResult]],
    limit: Int = 12,
    prioritizingExactProgramName programName: String? = nil
) -> [ImageSearchResult] {
    guard limit > 0 else { return [] }
    var interleaved: [ImageSearchResult] = []
    var seen = Set<URL>()
    let maxBatchLength = batches.map(\.count).max() ?? 0
    let collectCap = programName == nil ? limit : max(limit * 3, limit)
    for index in 0..<maxBatchLength {
        for batch in batches {
            guard index < batch.count else { continue }
            let item = batch[index]
            if seen.insert(item.imageURL).inserted {
                interleaved.append(item)
                if interleaved.count >= collectCap {
                    break
                }
            }
        }
        if interleaved.count >= collectCap {
            break
        }
    }
    guard let programName, !programName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        return Array(interleaved.prefix(limit))
    }
    let exact = interleaved.filter { matchesExactProgramName(programName, in: $0) }
    let other = interleaved.filter { !matchesExactProgramName(programName, in: $0) }
    return Array((exact + other).prefix(limit))
}

public func decodeImage(_ data: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          CGImageSourceGetCount(source) > 0,
          let raw = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        return nil
    }
    let orientation = imageOrientation(from: source)
    return orientedImage(raw, orientation: orientation)
}

public func prepareImage(_ data: Data) -> PreparedImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          CGImageSourceGetCount(source) > 0,
          let raw = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        return nil
    }
    if let type = CGImageSourceGetType(source) as String?, let fileExtension = keptExtensions[type] {
        return PreparedImage(data: data, fileExtension: fileExtension)
    }
    let image = orientedImage(raw, orientation: imageOrientation(from: source))
    let encoded = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(encoded, "public.png" as CFString, 1, nil) else {
        return nil
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return PreparedImage(data: encoded as Data, fileExtension: "png")
}

// MARK: - Private HTML & URL Helpers

private func resolveWebImageURL(_ raw: String, relativeTo pageURL: URL) -> URL? {
    let decoded = decodeHTMLEntities(raw).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !decoded.isEmpty,
          !decoded.lowercased().hasPrefix("data:"),
          !decoded.lowercased().hasPrefix("javascript:") else {
        return nil
    }
    if decoded.hasPrefix("//") {
        let scheme = pageURL.scheme ?? "https"
        return URL(string: "\(scheme):\(decoded)")
    }
    if let url = URL(string: decoded, relativeTo: pageURL)?.absoluteURL {
        return url
    }
    if let encoded = decoded.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
       let url = URL(string: encoded, relativeTo: pageURL)?.absoluteURL {
        return url
    }
    return nil
}

private func decodeHTMLEntities(_ text: String) -> String {
    guard text.contains("&") else { return text }
    return text
        .replacingOccurrences(of: "&amp;", with: "&")
        .replacingOccurrences(of: "&#38;", with: "&")
        .replacingOccurrences(of: "&#x26;", with: "&")
        .replacingOccurrences(of: "&quot;", with: "\"")
        .replacingOccurrences(of: "&#39;", with: "'")
        .replacingOccurrences(of: "&apos;", with: "'")
        .replacingOccurrences(of: "&lt;", with: "<")
        .replacingOccurrences(of: "&gt;", with: ">")
}

private func findHTMLTags(named tagName: String, in html: String) -> [String] {
    let pattern = "<\(tagName)\\b[^>]*>"
    guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
        return []
    }
    let ns = html as NSString
    let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
    return matches.map { ns.substring(with: $0.range) }
}

private func parseHTMLAttributes(in tag: String) -> [String: String] {
    let pattern = #"([a-zA-Z0-9_:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))"#
    guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
        return [:]
    }
    let ns = tag as NSString
    let matches = regex.matches(in: tag, range: NSRange(location: 0, length: ns.length))
    var result: [String: String] = [:]
    for match in matches {
        guard match.numberOfRanges >= 5 else { continue }
        let name = ns.substring(with: match.range(at: 1)).lowercased()
        let valueRange: NSRange
        if match.range(at: 2).location != NSNotFound {
            valueRange = match.range(at: 2)
        } else if match.range(at: 3).location != NSNotFound {
            valueRange = match.range(at: 3)
        } else if match.range(at: 4).location != NSNotFound {
            valueRange = match.range(at: 4)
        } else {
            continue
        }
        result[name] = decodeHTMLEntities(ns.substring(with: valueRange)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return result
}

private func extractJSONLDBlocks(in html: String) -> [String] {
    let pattern = #"<script\b[^>]*type\s*=\s*["']application/ld\+json["'][^>]*>(.*?)</script>"#
    guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
        return []
    }
    let ns = html as NSString
    return regex.matches(in: html, range: NSRange(location: 0, length: ns.length)).compactMap { match in
        guard match.numberOfRanges >= 2, match.range(at: 1).location != NSNotFound else { return nil }
        return ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private func extractJSONLDImageURLs(from value: Any) -> [(kind: String, url: String)] {
    var results: [(String, String)] = []
    if let dict = value as? [String: Any] {
        for key in ["logo", "image", "thumbnailUrl"] {
            if let prop = dict[key] {
                let kind = (key == "logo") ? "logo" : "image"
                for url in extractURLStrings(fromJSONLDProperty: prop) {
                    results.append((kind, url))
                }
            }
        }
        for (_, child) in dict {
            if child is [String: Any] || child is [Any] {
                results.append(contentsOf: extractJSONLDImageURLs(from: child))
            }
        }
    } else if let array = value as? [Any] {
        for item in array {
            results.append(contentsOf: extractJSONLDImageURLs(from: item))
        }
    }
    return results
}

private func extractURLStrings(fromJSONLDProperty value: Any) -> [String] {
    if let str = value as? String {
        return [str]
    }
    if let dict = value as? [String: Any] {
        if let url = (dict["url"] as? String) ?? (dict["contentUrl"] as? String) {
            return [url]
        }
    }
    if let arr = value as? [Any] {
        return arr.flatMap { extractURLStrings(fromJSONLDProperty: $0) }
    }
    return []
}

private func bestRasterURLFromSrcset(_ srcset: String?) -> String? {
    guard let srcset, !srcset.isEmpty else { return nil }
    var bestURL: String?
    var bestWeight: Double = -1

    for rawEntry in srcset.split(separator: ",") {
        let parts = rawEntry.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
        guard let first = parts.first else { continue }
        let candidate = String(first)
        if candidate.lowercased().hasSuffix(".svg") { continue }

        var weight: Double = 1.0
        if parts.count >= 2 {
            let descriptor = parts[1].lowercased()
            if descriptor.hasSuffix("w"), let w = Double(descriptor.dropLast()) {
                // Prefer crisp 400..1600px renders over tiny thumbs or gigantic 4000px raw uploads
                weight = w <= 1600 ? w : (1600.0 - (w - 1600.0) * 0.05)
            } else if descriptor.hasSuffix("x"), let scale = Double(descriptor.dropLast()) {
                weight = scale * 400.0
            }
        }
        if weight > bestWeight {
            bestWeight = weight
            bestURL = candidate
        }
    }
    return bestURL
}

private func alphanumericTokens(in text: String) -> [String] {
    text.lowercased()
        .components(separatedBy: CharacterSet.alphanumerics.inverted)
        .filter { !$0.isEmpty }
}

private func containsExactTokenSequence(_ needle: [String], in haystack: [String]) -> Bool {
    guard !needle.isEmpty, haystack.count >= needle.count else { return false }
    if needle.count == 1 {
        return haystack.contains(needle[0])
    }
    let lastStart = haystack.count - needle.count
    for start in 0...lastStart {
        var matched = true
        for offset in 0..<needle.count {
            if haystack[start + offset] != needle[offset] {
                matched = false
                break
            }
        }
        if matched { return true }
    }
    return false
}

private func imageOrientation(from source: CGImageSource) -> CGImagePropertyOrientation {
    guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let rawValue = (properties[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value,
          let orientation = CGImagePropertyOrientation(rawValue: rawValue) else {
        return .up
    }
    return orientation
}

func orientedImage(_ image: CGImage, orientation: CGImagePropertyOrientation) -> CGImage {
    guard orientation != .up else { return image }
    let width = image.width
    let height = image.height
    let swapsAxes: Bool
    switch orientation {
    case .left, .leftMirrored, .right, .rightMirrored:
        swapsAxes = true
    default:
        swapsAxes = false
    }
    let outWidth = swapsAxes ? height : width
    let outHeight = swapsAxes ? width : height
    guard let context = CGContext(
        data: nil,
        width: outWidth,
        height: outHeight,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) ?? CGContext(
        data: nil,
        width: outWidth,
        height: outHeight,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        return image
    }

    let fw = CGFloat(width)
    let fh = CGFloat(height)
    switch orientation {
    case .up:
        break
    case .upMirrored:
        context.translateBy(x: fw, y: 0)
        context.scaleBy(x: -1, y: 1)
    case .down:
        context.translateBy(x: fw, y: fh)
        context.rotate(by: .pi)
    case .downMirrored:
        context.translateBy(x: 0, y: fh)
        context.scaleBy(x: 1, y: -1)
    case .leftMirrored:
        context.translateBy(x: fh, y: fw)
        context.rotate(by: -.pi / 2)
        context.scaleBy(x: 1, y: -1)
    case .right:
        context.translateBy(x: 0, y: fw)
        context.rotate(by: -.pi / 2)
    case .rightMirrored:
        context.rotate(by: .pi / 2)
        context.scaleBy(x: 1, y: -1)
    case .left:
        context.translateBy(x: fh, y: 0)
        context.rotate(by: .pi / 2)
    }

    context.draw(image, in: CGRect(x: 0, y: 0, width: fw, height: fh))
    return context.makeImage() ?? image
}

private let keptExtensions = [
    "public.jpeg": "jpg",
    "public.png": "png",
    "com.compuserve.gif": "gif",
    "public.tiff": "tif",
    "public.heic": "heic",
]
