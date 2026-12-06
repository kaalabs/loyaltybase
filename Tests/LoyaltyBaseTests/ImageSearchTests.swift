import CoreGraphics
import CoreImage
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
        XCTAssertEqual(items.first { $0.name == "spellcheck" }?.value, "false")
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

    func testMergeImageSearchResultsInterleavesAndDeduplicates() {
        let a1 = ImageSearchResult(title: "A1", imageURL: URL(string: "https://example.com/a1.jpg")!)
        let a2 = ImageSearchResult(title: "A2", imageURL: URL(string: "https://example.com/shared.jpg")!)
        let b1 = ImageSearchResult(title: "B1", imageURL: URL(string: "https://example.com/shared.jpg")!)
        let b2 = ImageSearchResult(title: "B2", imageURL: URL(string: "https://example.com/b2.jpg")!)
        let c1 = ImageSearchResult(title: "C1", imageURL: URL(string: "https://example.com/c1.jpg")!)

        let merged = mergeImageSearchResults([[a1, a2], [b1, b2], [c1]], limit: 3)
        XCTAssertEqual(merged.map(\.imageURL.absoluteString), [
            "https://example.com/a1.jpg",
            "https://example.com/shared.jpg",
            "https://example.com/c1.jpg",
        ])

        let all = mergeImageSearchResults([[a1, a2], [b1, b2], [c1]], limit: 12)
        XCTAssertEqual(all.map(\.imageURL.absoluteString), [
            "https://example.com/a1.jpg",
            "https://example.com/shared.jpg",
            "https://example.com/c1.jpg",
            "https://example.com/b2.jpg",
        ])
    }

    func testExactProgramNamePrioritizationPrefersBeverOverBeaver() {
        let beaverTitle = ImageSearchResult(title: "Beaver Loyalty Card", imageURL: URL(string: "https://example.com/beaver.jpg")!)
        let beveragesTitle = ImageSearchResult(title: "Beverages Club Card", imageURL: URL(string: "https://example.com/beverages.jpg")!)
        let beverTitle = ImageSearchResult(title: "Bever Klantenkaart", imageURL: URL(string: "https://cdn.example.com/card.jpg")!)
        let beverDomain = ImageSearchResult(title: "Outdoor Club Card", imageURL: URL(string: "https://www.bever.nl/media/card.png")!)

        XCTAssertFalse(matchesExactProgramName("bever", in: beaverTitle))
        XCTAssertFalse(matchesExactProgramName("bever", in: beveragesTitle))
        XCTAssertTrue(matchesExactProgramName("bever", in: beverTitle))
        XCTAssertTrue(matchesExactProgramName("bever", in: beverDomain))

        let merged = mergeImageSearchResults(
            [[beaverTitle, beveragesTitle, beverTitle, beverDomain]],
            limit: 4,
            prioritizingExactProgramName: "bever"
        )
        XCTAssertEqual(merged.map(\.imageURL.absoluteString), [
            "https://cdn.example.com/card.jpg",
            "https://www.bever.nl/media/card.png",
            "https://example.com/beaver.jpg",
            "https://example.com/beverages.jpg",
        ])

        let stenaSlug = ImageSearchResult(title: "More Card", imageURL: URL(string: "https://cdn.stenaline.com/more.png")!)
        XCTAssertTrue(matchesExactProgramName("Stena Line", in: stenaSlug))
    }

    func testLogoSearchRequestAndEnsureCleanLogoQuery() {
        let logoReq = makeLogoSearchRequest(programName: "Bever", token: "secret")
        let items = URLComponents(url: logoReq.url, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(items.first { $0.name == "q" }?.value, "Bever logo")
        XCTAssertEqual(items.first { $0.name == "spellcheck" }?.value, "false")
        XCTAssertEqual(items.first { $0.name == "count" }?.value, "12")

        // Stray double quotes are stripped so Brave Image Search receives clean queries
        let quotedReq = makeImageSearchRequest(rawQuery: "\"Bever\" klantenkaart", count: 12, token: "secret")
        let quotedItems = URLComponents(url: quotedReq.url, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(quotedItems.first { $0.name == "q" }?.value, "Bever klantenkaart")

        let appended = ensureCleanLogoQuery(in: ["Bever klantenkaart", "Bever card design"], programName: "Bever")
        XCTAssertEqual(appended, ["Bever klantenkaart", "Bever card design", "Bever logo"])

        let kept = ensureCleanLogoQuery(in: ["Bever klantenkaart", "Bever logo clean"], programName: "Bever")
        XCTAssertEqual(kept, ["Bever klantenkaart", "Bever logo clean"])
    }

    func testPreparePNGAndRejectGarbage() throws {
        let prepared = try XCTUnwrap(prepareImage(pngBytes()))
        XCTAssertEqual(prepared.fileExtension, "png")
        XCTAssertNil(prepareImage(Data("nope".utf8)))
    }

    func testUsableResultsRejectsNonHTTPURLsAndHandlesOmittedResults() {
        let mixed = #"""
        {
          "results": [
            { "title": "Local", "properties": { "url": "file:///etc/passwd" } },
            { "title": "Data", "properties": { "url": "data:image/png;base64,iVBORw0KGgo=" } },
            { "title": "FTP", "properties": { "url": "ftp://example.com/card.jpg" } },
            { "title": "Relative", "properties": { "url": "/images/card.jpg" } },
            { "title": "HTTP", "properties": { "url": "http://example.com/one.jpg" } },
            { "title": "HTTPS", "properties": { "url": "https://example.com/two.png" } }
          ]
        }
        """#.data(using: .utf8)!
        guard case let .success(results, message) = interpretImageSearch(status: 200, body: mixed) else {
            return XCTFail("expected success")
        }
        XCTAssertNil(message)
        XCTAssertEqual(results.map(\.imageURL.absoluteString), [
            "http://example.com/one.jpg",
            "https://example.com/two.png",
        ])

        let omittedStrict = #"{"query":{"show_strict_warning":true}}"#.data(using: .utf8)!
        guard case let .success(strictResults, strictMessage) = interpretImageSearch(status: 200, body: omittedStrict) else {
            return XCTFail("expected success when results key is omitted")
        }
        XCTAssertTrue(strictResults.isEmpty)
        XCTAssertEqual(strictMessage, Copy.safeSearchHid)

        let nullResults = #"{"query":{"show_strict_warning":false},"results":null}"#.data(using: .utf8)!
        guard case let .success(emptyResults, emptyMessage) = interpretImageSearch(status: 200, body: nullResults) else {
            return XCTFail("expected success when results is null")
        }
        XCTAssertTrue(emptyResults.isEmpty)
        XCTAssertEqual(emptyMessage, Copy.noImages)
    }

    func testImageDownloadResponseValidation() {
        XCTAssertTrue(isAcceptableImageDownload(status: 200, contentLength: -1))
        XCTAssertTrue(isAcceptableImageDownload(status: 206, contentLength: Int64(maxDownloadedImageBytes)))
        XCTAssertFalse(isAcceptableImageDownload(status: 200, contentLength: Int64(maxDownloadedImageBytes) + 1))
        XCTAssertFalse(isAcceptableImageDownload(status: 403, contentLength: 1024))
        XCTAssertFalse(isAcceptableImageDownload(status: 404, contentLength: 1024))
        XCTAssertFalse(isAcceptableImageDownload(status: 500, contentLength: -1))
    }

    func testDecodeImageAppliesAllEightEXIFOrientations() throws {
        let base = asymmetricFourColorImage()
        let ciContext = CIContext()
        for rawValue in UInt32(1)...UInt32(8) {
            let jpeg = try encodeJPEG(base, orientation: rawValue)
            let decoded = try XCTUnwrap(decodeImage(jpeg), "Failed decoding orientation \(rawValue)")
            let expectedCI = CIImage(cgImage: base).oriented(forExifOrientation: Int32(rawValue))
            let expected = try XCTUnwrap(ciContext.createCGImage(expectedCI, from: expectedCI.extent))

            XCTAssertEqual(decoded.width, expected.width, "Width mismatch for orientation \(rawValue)")
            XCTAssertEqual(decoded.height, expected.height, "Height mismatch for orientation \(rawValue)")

            let decodedBytes = rgbaBytes(decoded)
            let expectedBytes = rgbaBytes(expected)
            XCTAssertEqual(decodedBytes.count, expectedBytes.count)
            for i in stride(from: 0, to: decodedBytes.count, by: 4) {
                XCTAssertEqual(Int(decodedBytes[i]), Int(expectedBytes[i]), accuracy: 25, "Red mismatch at orientation \(rawValue)")
                XCTAssertEqual(Int(decodedBytes[i + 1]), Int(expectedBytes[i + 1]), accuracy: 25, "Green mismatch at orientation \(rawValue)")
                XCTAssertEqual(Int(decodedBytes[i + 2]), Int(expectedBytes[i + 2]), accuracy: 25, "Blue mismatch at orientation \(rawValue)")
            }
        }
    }

    private func asymmetricFourColorImage() -> CGImage {
        // 4x2 image with distinct solid color in each 2x1 quadrant (non-square so axis swaps are caught)
        let width = 4
        let height = 2
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        // Bottom-left: Red
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 1))
        // Bottom-right: Green
        context.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        context.fill(CGRect(x: 2, y: 0, width: 2, height: 1))
        // Top-left: Blue
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 1, width: 2, height: 1))
        // Top-right: Yellow
        context.setFillColor(CGColor(red: 1, green: 1, blue: 0, alpha: 1))
        context.fill(CGRect(x: 2, y: 1, width: 2, height: 1))
        return context.makeImage()!
    }

    private func encodeJPEG(_ image: CGImage, orientation: UInt32) throws -> Data {
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation,
            kCGImageDestinationLossyCompressionQuality: 1.0,
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func rgbaBytes(_ image: CGImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = CGContext(
            data: &bytes,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: image.width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return bytes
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
