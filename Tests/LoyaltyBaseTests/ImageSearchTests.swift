import CoreGraphics
import ImageIO
import XCTest
@testable import LoyaltyBaseCore

final class ImageSearchTests: XCTestCase {
    func testRequestShape() {
        let request = makeImageSearchRequest(programName: "Northwind Market", token: "secret")
        XCTAssertEqual(request.token, "secret")
        XCTAssertEqual(request.timeout, 20)
        XCTAssertEqual(request.url.host, "api.search.brave.com")
        XCTAssertEqual(request.url.path, "/res/v1/images/search")
        let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(items.first { $0.name == "q" }?.value, "Northwind Market loyalty card")
        XCTAssertEqual(items.first { $0.name == "count" }?.value, "12")
        XCTAssertEqual(items.first { $0.name == "country" }?.value, "ALL")
        XCTAssertEqual(items.first { $0.name == "safesearch" }?.value, "strict")
        XCTAssertNil(items.first { $0.name == "search_lang" })
        XCTAssertEqual(braveUserAgent, "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15")
    }

    func testFixtureOmitsResultsWithoutAURL() throws {
        let body = try Data(contentsOf: fixture("brave-success.json"))
        guard case let .success(results, message) = interpretImageSearch(status: 200, body: body) else {
            return XCTFail("expected success")
        }
        XCTAssertEqual(results.map(\.imageURL.absoluteString), ["https://example.com/card.jpg"])
        XCTAssertNil(message)
    }

    func testStrictWarningFixture() throws {
        let body = try Data(contentsOf: fixture("brave-strict.json"))
        guard case let .success(results, message) = interpretImageSearch(status: 200, body: body) else {
            return XCTFail("expected success")
        }
        XCTAssertTrue(results.isEmpty)
        XCTAssertEqual(message, "No card images found. Strict safe search hid results for this search.")
    }

    func testEmptyWithoutWarningAndHTTPFailure() {
        let empty = #"{"query":{"show_strict_warning":false},"results":[]}"#.data(using: .utf8)!
        guard case let .success(_, message) = interpretImageSearch(status: 200, body: empty) else {
            return XCTFail("expected success")
        }
        XCTAssertEqual(message, "No card images found. Change the program name and search again.")
        guard case let .failure(failed) = interpretImageSearch(status: 500, body: Data()) else {
            return XCTFail("expected failure")
        }
        XCTAssertEqual(failed, "The image search failed. Check the connection and try again.")
    }

    func testPreparePNGAndRejectGarbage() throws {
        let prepared = try XCTUnwrap(prepareImage(pngBytes()))
        XCTAssertEqual(prepared.fileExtension, "png")
        XCTAssertNil(prepareImage(Data("nope".utf8)))
    }

    private func fixture(_ name: String) throws -> URL {
        let file = URL(fileURLWithPath: name)
        // `.process("Fixtures")` copies these JSON files to the test bundle root.
        let url = Bundle.module.url(
            forResource: file.deletingPathExtension().lastPathComponent,
            withExtension: file.pathExtension
        )
        return try XCTUnwrap(url, "Missing test fixture \(name)")
    }

    private func pngBytes() -> Data {
        let image = solidPNG()
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    private func solidPNG() -> CGImage {
        let context = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        return context.makeImage()!
    }
}
