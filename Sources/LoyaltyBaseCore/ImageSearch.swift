import CoreGraphics
import Foundation
import ImageIO

public let braveUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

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
    var components = URLComponents()
    components.scheme = "https"
    components.host = "api.search.brave.com"
    components.path = "/res/v1/images/search"
    components.queryItems = [
        URLQueryItem(name: "q", value: name + " loyalty card"),
        URLQueryItem(name: "count", value: "12"),
        URLQueryItem(name: "country", value: "ALL"),
        URLQueryItem(name: "safesearch", value: "strict"),
    ]
    return ImageSearchRequest(url: components.url!, token: token, timeout: 20)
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

public func prepareImage(_ data: Data) -> PreparedImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          CGImageSourceGetCount(source) > 0,
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        return nil
    }
    if let type = CGImageSourceGetType(source) as String?, let fileExtension = keptExtensions[type] {
        return PreparedImage(data: data, fileExtension: fileExtension)
    }
    let encoded = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(encoded, "public.png" as CFString, 1, nil) else {
        return nil
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return PreparedImage(data: encoded as Data, fileExtension: "png")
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
    var results: [BraveResult]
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
    response.results.compactMap { result in
        guard let raw = result.properties?.url?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let imageURL = URL(string: raw) else { return nil }
        return ImageSearchResult(title: result.title ?? "", imageURL: imageURL)
    }
}
