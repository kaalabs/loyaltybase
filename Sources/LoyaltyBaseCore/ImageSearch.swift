import CoreGraphics
import Foundation
import ImageIO

public let braveUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
public let maxDownloadedImageBytes = 25 * 1024 * 1024

public func isAcceptableImageDownload(status: Int, contentLength: Int64) -> Bool {
    guard (200...299).contains(status) else { return false }
    if contentLength > Int64(maxDownloadedImageBytes) {
        return false
    }
    return true
}

public struct ImageSearchResult: Equatable, Sendable {
    public var title: String
    public var imageURL: URL

    public init(title: String, imageURL: URL) {
        self.title = title
        self.imageURL = imageURL
    }
}

public struct ImageSearchRequest: Equatable, Sendable {
    public var url: URL
    public var token: String
    public var timeout: TimeInterval

    public init(url: URL, token: String, timeout: TimeInterval) {
        self.url = url
        self.token = token
        self.timeout = timeout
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

public func makeImageSearchRequest(programName: String, token: String) -> ImageSearchRequest {
    let name = programName.trimmingCharacters(in: .whitespacesAndNewlines)
    return makeImageSearchRequest(rawQuery: name + " loyalty card", count: 12, token: token)
}

public func makeLogoSearchRequest(programName: String, count: Int = 12, token: String) -> ImageSearchRequest {
    let name = programName.trimmingCharacters(in: .whitespacesAndNewlines)
    return makeImageSearchRequest(rawQuery: "\(name) logo", count: count, token: token)
}

/// Ensures an explicit exact-name clean logo search query is always included in a query list.
public func ensureCleanLogoQuery(in queries: [String], programName: String) -> [String] {
    let name = programName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return queries }
    let hasLogoQuery = queries.contains { query in
        let lower = query.lowercased()
        return lower.contains("logo") && lower.contains(name.lowercased())
    }
    if hasLogoQuery {
        return queries
    }
    return queries + ["\(name) logo"]
}

public func makeImageSearchRequest(rawQuery: String, count: Int = 12, token: String) -> ImageSearchRequest {
    let query = rawQuery
        .replacingOccurrences(of: "\"", with: "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let clampedCount = min(20, max(1, count))
    var components = URLComponents()
    components.scheme = "https"
    components.host = "api.search.brave.com"
    components.path = "/res/v1/images/search"
    components.queryItems = [
        URLQueryItem(name: "q", value: query),
        URLQueryItem(name: "count", value: String(clampedCount)),
        URLQueryItem(name: "country", value: "ALL"),
        URLQueryItem(name: "safesearch", value: "strict"),
        URLQueryItem(name: "spellcheck", value: "false"),
    ]
    return ImageSearchRequest(url: components.url!, token: token, timeout: 20)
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

public func interpretImageSearch(status: Int, body: Data) -> ImageSearchInterpretation {
    guard status == 200, let response = try? JSONDecoder().decode(BraveSearchBody.self, from: body) else {
        return .failure(message: Copy.searchFailed)
    }
    let results = Array(usableResults(response).prefix(12))
    guard !results.isEmpty else {
        let message = response.query?.showStrictWarning == true ? Copy.safeSearchHid : Copy.noImages
        return .success(results: [], message: message)
    }
    return .success(results: results, message: nil)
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

private struct BraveSearchBody: Decodable {
    var query: BraveQuery?
    var results: [BraveResult]?
}

private struct BraveQuery: Decodable {
    var showStrictWarning: Bool?

    enum CodingKeys: String, CodingKey {
        case showStrictWarning = "show_strict_warning"
    }
}

private struct BraveResult: Decodable {
    var title: String?
    var properties: BraveProperties?
}

private struct BraveProperties: Decodable {
    var url: String?
}

private func usableResults(_ response: BraveSearchBody) -> [ImageSearchResult] {
    (response.results ?? []).compactMap { result in
        guard let raw = result.properties?.url?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let imageURL = URL(string: raw),
              let scheme = imageURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = imageURL.host,
              !host.isEmpty else { return nil }
        return ImageSearchResult(title: result.title ?? "", imageURL: imageURL)
    }
}
