import Foundation

public struct HTTPRequest: Equatable, Sendable {
    public var method: String
    public var target: String
    public var path: String
    public var queryItems: [URLQueryItem]
    public var headers: [String: String]
    public var body: Data

    public init(
        method: String,
        target: String,
        path: String,
        queryItems: [URLQueryItem],
        headers: [String: String],
        body: Data
    ) {
        self.method = method
        self.target = target
        self.path = path
        self.queryItems = queryItems
        self.headers = headers
        self.body = body
    }

    public func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }

    public func queryValue(_ name: String) -> String? {
        queryItems.first(where: { $0.name == name })?.value
    }
}

public struct HTTPResponse: Equatable, Sendable {
    public var statusCode: Int
    public var reasonPhrase: String
    public var headers: [(String, String)]
    public var body: Data

    public init(
        statusCode: Int,
        reasonPhrase: String? = nil,
        headers: [(String, String)] = [],
        body: Data = Data()
    ) {
        self.statusCode = statusCode
        self.reasonPhrase = reasonPhrase ?? HTTPWireCodec.reasonPhrase(for: statusCode)
        self.headers = headers
        self.body = body
    }

    public static func == (lhs: HTTPResponse, rhs: HTTPResponse) -> Bool {
        lhs.statusCode == rhs.statusCode
            && lhs.reasonPhrase == rhs.reasonPhrase
            && lhs.body == rhs.body
            && lhs.headers.count == rhs.headers.count
            && zip(lhs.headers, rhs.headers).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
    }

    public static func json(
        status: Int = 200,
        body: Data,
        extraHeaders: [(String, String)] = []
    ) -> HTTPResponse {
        var headers: [(String, String)] = [
            ("Content-Type", "application/json; charset=utf-8"),
        ]
        headers.append(contentsOf: extraHeaders)
        return HTTPResponse(statusCode: status, headers: headers, body: body)
    }

    public static func error(status: Int, code: String, message: String) -> HTTPResponse {
        struct ErrorPayload: Encodable {
            var error: String
            var message: String
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(ErrorPayload(error: code, message: message))) ?? Data()
        return .json(status: status, body: data, extraHeaders: [("Cache-Control", "no-store")])
    }

    public static func binary(
        status: Int = 200,
        contentType: String,
        body: Data,
        extraHeaders: [(String, String)] = []
    ) -> HTTPResponse {
        var headers: [(String, String)] = [("Content-Type", contentType)]
        headers.append(contentsOf: extraHeaders)
        return HTTPResponse(statusCode: status, headers: headers, body: body)
    }

    public static func notModified(etag: String, cacheControl: String? = nil) -> HTTPResponse {
        var headers: [(String, String)] = [("ETag", etag)]
        if let cacheControl {
            headers.append(("Cache-Control", cacheControl))
        }
        return HTTPResponse(statusCode: 304, headers: headers, body: Data())
    }

    public static func noContent() -> HTTPResponse {
        HTTPResponse(statusCode: 204, headers: [], body: Data())
    }

    public func serialized() -> Data {
        var text = "HTTP/1.1 \(statusCode) \(reasonPhrase)\r\n"
        var hasContentLength = false
        var hasConnection = false
        for (name, value) in headers {
            let lower = name.lowercased()
            if lower == "content-length" { hasContentLength = true }
            if lower == "connection" { hasConnection = true }
            text += "\(name): \(value)\r\n"
        }
        if !hasContentLength && statusCode != 204 && statusCode != 304 {
            text += "Content-Length: \(body.count)\r\n"
        }
        if !hasConnection {
            text += "Connection: close\r\n"
        }
        text += "\r\n"
        var result = Data(text.utf8)
        if statusCode != 204 && statusCode != 304 {
            result.append(body)
        }
        return result
    }
}

public enum HTTPParseResult: Equatable, Sendable {
    case incomplete
    case complete(HTTPRequest)
    case invalid(statusCode: Int, message: String)
}

public enum HTTPWireCodec {
    public static let maxHeaderBytes = 16 * 1024
    public static let defaultMaxBodyBytes = 64 * 1024

    private static let headerDelimiter = Data([13, 10, 13, 10]) // \r\n\r\n

    public static func parseRequest(
        from buffer: Data,
        maxBodyBytes: Int = defaultMaxBodyBytes
    ) -> HTTPParseResult {
        guard let delimiterRange = buffer.range(of: headerDelimiter) else {
            if buffer.count > maxHeaderBytes {
                return .invalid(statusCode: 431, message: "Request headers exceed limit.")
            }
            return .incomplete
        }

        let headerData = buffer[..<delimiterRange.lowerBound]
        if headerData.count > maxHeaderBytes {
            return .invalid(statusCode: 431, message: "Request headers exceed limit.")
        }
        guard let headerString = String(data: headerData, encoding: .utf8) else {
            return .invalid(statusCode: 400, message: "Malformed UTF-8 in HTTP headers.")
        }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else {
            return .invalid(statusCode: 400, message: "Missing HTTP request line.")
        }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3 else {
            return .invalid(statusCode: 400, message: "Malformed HTTP request line.")
        }

        let method = String(parts[0]).uppercased()
        let target = String(parts[1])
        let version = String(parts[2])

        guard !method.isEmpty, target.hasPrefix("/") else {
            return .invalid(statusCode: 400, message: "Invalid HTTP method or request target.")
        }
        guard version == "HTTP/1.1" || version == "HTTP/1.0" else {
            return .invalid(statusCode: 505, message: "Unsupported HTTP version.")
        }
        guard target.utf8.count <= 4096 else {
            return .invalid(statusCode: 414, message: "Request URI too long.")
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else {
                return .invalid(statusCode: 400, message: "Malformed HTTP header line.")
            }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else {
                return .invalid(statusCode: 400, message: "Empty HTTP header name.")
            }
            if let existing = headers[name] {
                headers[name] = "\(existing), \(value)"
            } else {
                headers[name] = value
            }
        }

        if let transferEncoding = headers["transfer-encoding"],
           !transferEncoding.trimmingCharacters(in: .whitespaces).isEmpty {
            return .invalid(statusCode: 501, message: "Transfer-Encoding is not supported.")
        }

        let contentLength: Int
        if let rawLength = headers["content-length"] {
            guard let parsed = Int(rawLength.trimmingCharacters(in: .whitespaces)), parsed >= 0 else {
                return .invalid(statusCode: 400, message: "Invalid Content-Length header.")
            }
            guard parsed <= maxBodyBytes else {
                return .invalid(statusCode: 413, message: "Request body exceeds maximum size.")
            }
            contentLength = parsed
        } else {
            contentLength = 0
        }

        let bodyStart = delimiterRange.upperBound
        let availableBodyBytes = buffer.count - bodyStart
        guard availableBodyBytes >= contentLength else {
            return .incomplete
        }

        let body = contentLength > 0
            ? Data(buffer[bodyStart..<(bodyStart + contentLength)])
            : Data()

        guard let components = URLComponents(string: "http://localhost" + target) else {
            return .invalid(statusCode: 400, message: "Invalid request target URI.")
        }

        let request = HTTPRequest(
            method: method,
            target: target,
            path: components.path,
            queryItems: components.queryItems ?? [],
            headers: headers,
            body: body
        )
        return .complete(request)
    }

    public static func sseResponseHead() -> Data {
        let head = [
            "HTTP/1.1 200 OK",
            "Content-Type: text/event-stream; charset=utf-8",
            "Cache-Control: no-cache, no-store",
            "Connection: keep-alive",
            "X-Accel-Buffering: no",
            "",
            "",
        ].joined(separator: "\r\n")
        return Data(head.utf8)
    }

    public static func sseEventFrame(event: String, data: Data) -> Data {
        let payload = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var frame = "event: \(event)\n"
        for line in payload.split(separator: "\n", omittingEmptySubsequences: false) {
            frame += "data: \(line)\n"
        }
        frame += "\n"
        return Data(frame.utf8)
    }

    public static func sseKeepaliveFrame() -> Data {
        Data(": keepalive\n\n".utf8)
    }

    public static func contentType(forImageExtension ext: String) -> String {
        switch ext.lowercased() {
        case "jpg", "jpeg":
            return "image/jpeg"
        case "png":
            return "image/png"
        case "gif":
            return "image/gif"
        case "tif", "tiff":
            return "image/tiff"
        case "heic":
            return "image/heic"
        default:
            return "application/octet-stream"
        }
    }

    public static func reasonPhrase(for statusCode: Int) -> String {
        switch statusCode {
        case 200: return "OK"
        case 201: return "Created"
        case 204: return "No Content"
        case 304: return "Not Modified"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 409: return "Conflict"
        case 413: return "Payload Too Large"
        case 414: return "URI Too Long"
        case 429: return "Too Many Requests"
        case 431: return "Request Header Fields Too Large"
        case 500: return "Internal Server Error"
        case 501: return "Not Implemented"
        case 503: return "Service Unavailable"
        case 505: return "HTTP Version Not Supported"
        default: return "Status \(statusCode)"
        }
    }
}
