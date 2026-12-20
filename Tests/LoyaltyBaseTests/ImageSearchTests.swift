import CoreGraphics
import CoreImage
import ImageIO
import XCTest
@testable import LoyaltyBaseCore

final class ImageSearchTests: XCTestCase {
    func testUserAgentAndURLFiltering() {
        XCTAssertTrue(webImageUserAgent.contains("Safari/"))
        XCTAssertTrue(isLikelyDownloadableRasterImageURL(URL(string: "https://cdn.example.com/card.png")!))
        XCTAssertTrue(isLikelyDownloadableRasterImageURL(URL(string: "https://upload.wikimedia.org/wikipedia/commons/thumb/a/ab/Logo.svg/800px-Logo.svg.png")!))
        XCTAssertTrue(isLikelyDownloadableRasterImageURL(URL(string: "http://example.com/media/loyalty-card")!))

        // Rejects non-HTTP, SVGs, favicons, and tracking pixels
        XCTAssertFalse(isLikelyDownloadableRasterImageURL(URL(string: "file:///etc/passwd")!))
        XCTAssertFalse(isLikelyDownloadableRasterImageURL(URL(string: "data:image/png;base64,iVBORw0KGgo=")!))
        XCTAssertFalse(isLikelyDownloadableRasterImageURL(URL(string: "ftp://example.com/card.jpg")!))
        XCTAssertFalse(isLikelyDownloadableRasterImageURL(URL(string: "https://example.com/logo.svg")!))
        XCTAssertFalse(isLikelyDownloadableRasterImageURL(URL(string: "https://example.com/favicon.ico")!))
        XCTAssertFalse(isLikelyDownloadableRasterImageURL(URL(string: "https://www.facebook.com/tr?id=123")!))
        XCTAssertFalse(isLikelyDownloadableRasterImageURL(URL(string: "https://stats.doubleclick.net/pixel.png")!))
        XCTAssertFalse(isLikelyDownloadableRasterImageURL(URL(string: "https://example.com/1x1/spacer.gif")!))
    }

    func testExtractImageCandidatesFromHTMLExtractsOGJSONLDAndBrandImages() throws {
        let pageURL = URL(string: "https://www.bever.nl/bever-card.html")!
        let html = """
        <!doctype html>
        <html>
        <head>
          <meta property="og:image" content="/media/bever-card-hero.jpg?w=1200&amp;q=80">
          <meta name="twitter:image" content="https://cdn.bever.nl/social/bever-card.png">
          <link rel="apple-touch-icon" sizes="180x180" href="/icons/apple-touch-icon.png">
          <script type="application/ld+json">
          {
            "@context": "https://schema.org",
            "@type": "Organization",
            "name": "Bever",
            "logo": { "@type": "ImageObject", "url": "https://cdn.bever.nl/brand/bever-logo.png" }
          }
          </script>
        </head>
        <body>
          <img src="/assets/bever-logo.svg" alt="Bever SVG logo">
          <img src="/assets/pixel.gif" width="1" height="1" alt="tracker">
          <img
            src="/media/small-card.png"
            srcset="/media/card-400.png 400w, //cdn.bever.nl/media/bever-klantenkaart-1200.png 1200w"
            alt="Bever klantenkaart"
          >
          <img src="/photos/random-mountain.jpg" alt="Mountain hike">
        </body>
        </html>
        """

        let results = extractImageCandidatesFromHTML(
            html,
            pageURL: pageURL,
            pageTitle: "Bever Card",
            programName: "Bever",
            cardTemplate: .barcode,
            limit: 8
        )
        let urls = results.map(\.imageURL.absoluteString)
        XCTAssertTrue(urls.contains("https://cdn.bever.nl/brand/bever-logo.png"), "Should extract JSON-LD logo")
        XCTAssertTrue(urls.contains("https://www.bever.nl/media/bever-card-hero.jpg?w=1200&q=80"), "Should resolve relative og:image and unescape &amp;")
        XCTAssertTrue(urls.contains("https://cdn.bever.nl/social/bever-card.png"), "Should extract twitter:image")
        XCTAssertTrue(urls.contains("https://cdn.bever.nl/media/bever-klantenkaart-1200.png"), "Should pick highest-res raster srcset candidate and resolve protocol-relative URL")
        XCTAssertTrue(urls.contains("https://www.bever.nl/icons/apple-touch-icon.png"), "Should extract apple-touch-icon")
        XCTAssertFalse(urls.contains(where: { $0.hasSuffix(".svg") }), "Should exclude raw SVG URLs")
        XCTAssertFalse(urls.contains(where: { $0.contains("pixel.gif") }), "Should exclude 1x1 tracking pixels")
        XCTAssertFalse(urls.contains(where: { $0.contains("random-mountain") }), "Should exclude unrelated non-brand images")
        XCTAssertTrue(results.allSatisfy { $0.sourcePageURL == pageURL })

        // QR template boosts apple-touch-icon relative to barcode template
        let qrResults = extractImageCandidatesFromHTML(
            html,
            pageURL: pageURL,
            pageTitle: "Bever Card",
            programName: "Bever",
            cardTemplate: .qrCode,
            limit: 8
        )
        XCTAssertTrue(qrResults.map(\.imageURL.absoluteString).contains("https://www.bever.nl/icons/apple-touch-icon.png"))
    }

    func testExtractImageCandidatesFromHTMLHandlesWikimediaPNGThumbnails() {
        let pageURL = URL(string: "https://commons.wikimedia.org/wiki/File:Albert_Heijn_Logo.svg")!
        let html = """
        <html>
        <head>
          <meta property="og:image" content="https://upload.wikimedia.org/wikipedia/commons/thumb/e/eb/Albert_Heijn_Logo.svg/1200px-Albert_Heijn_Logo.svg.png">
        </head>
        <body>
          <img src="https://upload.wikimedia.org/wikipedia/commons/e/eb/Albert_Heijn_Logo.svg" alt="SVG original">
          <img src="https://upload.wikimedia.org/wikipedia/commons/thumb/e/eb/Albert_Heijn_Logo.svg/640px-Albert_Heijn_Logo.svg.png" alt="Albert Heijn Logo">
        </body>
        </html>
        """
        let results = extractImageCandidatesFromHTML(
            html,
            pageURL: pageURL,
            pageTitle: "Albert Heijn Logo",
            programName: "Albert Heijn"
        )
        XCTAssertEqual(results.map(\.imageURL.absoluteString), [
            "https://upload.wikimedia.org/wikipedia/commons/thumb/e/eb/Albert_Heijn_Logo.svg/1200px-Albert_Heijn_Logo.svg.png",
            "https://upload.wikimedia.org/wikipedia/commons/thumb/e/eb/Albert_Heijn_Logo.svg/640px-Albert_Heijn_Logo.svg.png",
        ])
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
        let beverSourcePage = ImageSearchResult(
            title: "Club Card",
            imageURL: URL(string: "https://cdn.shopify.com/assets/12345.png")!,
            sourcePageURL: URL(string: "https://www.bever.nl/card")!
        )

        XCTAssertFalse(matchesExactProgramName("bever", in: beaverTitle))
        XCTAssertFalse(matchesExactProgramName("bever", in: beveragesTitle))
        XCTAssertTrue(matchesExactProgramName("bever", in: beverTitle))
        XCTAssertTrue(matchesExactProgramName("bever", in: beverDomain))
        XCTAssertTrue(matchesExactProgramName("bever", in: beverSourcePage))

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

    func testPreparePNGAndRejectGarbage() throws {
        let prepared = try XCTUnwrap(prepareImage(pngBytes()))
        XCTAssertEqual(prepared.fileExtension, "png")
        XCTAssertNil(prepareImage(Data("nope".utf8)))
    }

    func testImageDownloadAndHTMLResponseValidation() {
        XCTAssertTrue(isAcceptableImageDownload(status: 200, contentLength: -1))
        XCTAssertTrue(isAcceptableImageDownload(status: 206, contentLength: Int64(maxDownloadedImageBytes)))
        XCTAssertFalse(isAcceptableImageDownload(status: 200, contentLength: Int64(maxDownloadedImageBytes) + 1))
        XCTAssertFalse(isAcceptableImageDownload(status: 403, contentLength: 1024))
        XCTAssertFalse(isAcceptableImageDownload(status: 404, contentLength: 1024))
        XCTAssertFalse(isAcceptableImageDownload(status: 500, contentLength: -1))

        XCTAssertTrue(isAcceptableHTMLResponse(status: 200, contentLength: -1, mimeType: "text/html"))
        XCTAssertTrue(isAcceptableHTMLResponse(status: 200, contentLength: 120_000, mimeType: "application/xhtml+xml"))
        XCTAssertFalse(isAcceptableHTMLResponse(status: 200, contentLength: 120_000, mimeType: "application/pdf"))
        XCTAssertFalse(isAcceptableHTMLResponse(status: 200, contentLength: Int64(maxFetchedPageBytes * 5), mimeType: "text/html"))
        XCTAssertFalse(isAcceptableHTMLResponse(status: 403, contentLength: 1024, mimeType: "text/html"))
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
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 1))
        context.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        context.fill(CGRect(x: 2, y: 0, width: 2, height: 1))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 1, width: 2, height: 1))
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
