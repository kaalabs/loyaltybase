import Foundation

public struct CardFaceMetrics: Equatable, Hashable, Codable, Sendable {
    public var bandHeightMillimetres: Double
    public var barcodeTopPaddingMillimetres: Double
    public var barcodeHeightMillimetres: Double
    public var displayNumberBandHeightMillimetres: Double
    public var scrimHeightMillimetres: Double
    public var identityBaselineOffsetMillimetres: Double
    public var horizontalInsetMillimetres: Double
    public var identityGapMillimetres: Double
    public var memberNameCapHeightMillimetres: Double
    public var expiryCapHeightMillimetres: Double
    public var displayNumberCapHeightMillimetres: Double
    public var qrPanelWidthMillimetres: Double
    public var qrNumberBandHeightMillimetres: Double
    public var qrHorizontalInsetMillimetres: Double

    public init(
        bandHeightMillimetres: Double,
        barcodeTopPaddingMillimetres: Double,
        barcodeHeightMillimetres: Double,
        displayNumberBandHeightMillimetres: Double,
        scrimHeightMillimetres: Double,
        identityBaselineOffsetMillimetres: Double,
        horizontalInsetMillimetres: Double,
        identityGapMillimetres: Double,
        memberNameCapHeightMillimetres: Double,
        expiryCapHeightMillimetres: Double,
        displayNumberCapHeightMillimetres: Double,
        qrPanelWidthMillimetres: Double = 30.0,
        qrNumberBandHeightMillimetres: Double = 6.2,
        qrHorizontalInsetMillimetres: Double = 2.2
    ) {
        self.bandHeightMillimetres = bandHeightMillimetres
        self.barcodeTopPaddingMillimetres = barcodeTopPaddingMillimetres
        self.barcodeHeightMillimetres = barcodeHeightMillimetres
        self.displayNumberBandHeightMillimetres = displayNumberBandHeightMillimetres
        self.scrimHeightMillimetres = scrimHeightMillimetres
        self.identityBaselineOffsetMillimetres = identityBaselineOffsetMillimetres
        self.horizontalInsetMillimetres = horizontalInsetMillimetres
        self.identityGapMillimetres = identityGapMillimetres
        self.memberNameCapHeightMillimetres = memberNameCapHeightMillimetres
        self.expiryCapHeightMillimetres = expiryCapHeightMillimetres
        self.displayNumberCapHeightMillimetres = displayNumberCapHeightMillimetres
        self.qrPanelWidthMillimetres = qrPanelWidthMillimetres
        self.qrNumberBandHeightMillimetres = qrNumberBandHeightMillimetres
        self.qrHorizontalInsetMillimetres = qrHorizontalInsetMillimetres
    }

    private enum CodingKeys: String, CodingKey {
        case bandHeightMillimetres
        case barcodeTopPaddingMillimetres
        case barcodeHeightMillimetres
        case displayNumberBandHeightMillimetres
        case scrimHeightMillimetres
        case identityBaselineOffsetMillimetres
        case horizontalInsetMillimetres
        case identityGapMillimetres
        case memberNameCapHeightMillimetres
        case expiryCapHeightMillimetres
        case displayNumberCapHeightMillimetres
        case qrPanelWidthMillimetres
        case qrNumberBandHeightMillimetres
        case qrHorizontalInsetMillimetres
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bandHeightMillimetres = try container.decode(Double.self, forKey: .bandHeightMillimetres)
        barcodeTopPaddingMillimetres = try container.decode(Double.self, forKey: .barcodeTopPaddingMillimetres)
        barcodeHeightMillimetres = try container.decode(Double.self, forKey: .barcodeHeightMillimetres)
        displayNumberBandHeightMillimetres = try container.decode(Double.self, forKey: .displayNumberBandHeightMillimetres)
        scrimHeightMillimetres = try container.decode(Double.self, forKey: .scrimHeightMillimetres)
        identityBaselineOffsetMillimetres = try container.decode(Double.self, forKey: .identityBaselineOffsetMillimetres)
        horizontalInsetMillimetres = try container.decode(Double.self, forKey: .horizontalInsetMillimetres)
        identityGapMillimetres = try container.decode(Double.self, forKey: .identityGapMillimetres)
        memberNameCapHeightMillimetres = try container.decode(Double.self, forKey: .memberNameCapHeightMillimetres)
        expiryCapHeightMillimetres = try container.decode(Double.self, forKey: .expiryCapHeightMillimetres)
        displayNumberCapHeightMillimetres = try container.decode(Double.self, forKey: .displayNumberCapHeightMillimetres)
        qrPanelWidthMillimetres = try container.decodeIfPresent(Double.self, forKey: .qrPanelWidthMillimetres) ?? 30.0
        qrNumberBandHeightMillimetres = try container.decodeIfPresent(Double.self, forKey: .qrNumberBandHeightMillimetres) ?? 6.2
        qrHorizontalInsetMillimetres = try container.decodeIfPresent(Double.self, forKey: .qrHorizontalInsetMillimetres) ?? 2.2
    }

    public static let standardID1 = CardFaceMetrics(
        bandHeightMillimetres: 18.0,
        barcodeTopPaddingMillimetres: 1.5,
        barcodeHeightMillimetres: 12.0,
        displayNumberBandHeightMillimetres: 4.5,
        scrimHeightMillimetres: 12.0,
        identityBaselineOffsetMillimetres: 4.0,
        horizontalInsetMillimetres: 4.0,
        identityGapMillimetres: 8.0,
        memberNameCapHeightMillimetres: 3.2,
        expiryCapHeightMillimetres: 2.6,
        displayNumberCapHeightMillimetres: 2.4,
        qrPanelWidthMillimetres: 34.0,
        qrNumberBandHeightMillimetres: 7.0,
        qrHorizontalInsetMillimetres: 2.5
    )

    public static let compact = CardFaceMetrics(
        bandHeightMillimetres: 17.5,
        barcodeTopPaddingMillimetres: 1.5,
        barcodeHeightMillimetres: 12.0,
        displayNumberBandHeightMillimetres: 4.0,
        scrimHeightMillimetres: 10.5,
        identityBaselineOffsetMillimetres: 3.5,
        horizontalInsetMillimetres: 3.5,
        identityGapMillimetres: 7.0,
        memberNameCapHeightMillimetres: 2.8,
        expiryCapHeightMillimetres: 2.3,
        displayNumberCapHeightMillimetres: 2.2,
        qrPanelWidthMillimetres: 30.0,
        qrNumberBandHeightMillimetres: 6.2,
        qrHorizontalInsetMillimetres: 2.2
    )

    public static let pocketPage = CardFaceMetrics(
        bandHeightMillimetres: 14.9,
        barcodeTopPaddingMillimetres: 1.5,
        barcodeHeightMillimetres: 10.0,
        displayNumberBandHeightMillimetres: 3.4,
        scrimHeightMillimetres: 9.0,
        identityBaselineOffsetMillimetres: 3.0,
        horizontalInsetMillimetres: 3.0,
        identityGapMillimetres: 6.0,
        memberNameCapHeightMillimetres: 2.4,
        expiryCapHeightMillimetres: 2.0,
        displayNumberCapHeightMillimetres: 1.9,
        qrPanelWidthMillimetres: 25.6,
        qrNumberBandHeightMillimetres: 5.4,
        qrHorizontalInsetMillimetres: 2.0
    )

    public static func scaled(cardWidthMillimetres: Double, cardHeightMillimetres: Double) -> CardFaceMetrics {
        let safeW = cardWidthMillimetres.isFinite && cardWidthMillimetres > 0 ? cardWidthMillimetres : 75.00
        let safeH = cardHeightMillimetres.isFinite && cardHeightMillimetres > 0 ? cardHeightMillimetres : 47.30
        let scale = min(safeW / 75.00, safeH / 47.30)

        func roundTenth(_ value: Double) -> Double {
            (value * 10.0).rounded() / 10.0
        }

        let topPad = max(1.5, roundTenth(1.5 * scale))
        let bars = max(8.5, roundTenth(12.0 * scale))
        let numberBand = max(2.6, roundTenth(4.0 * scale))
        let band = roundTenth(topPad + bars + numberBand)

        return CardFaceMetrics(
            bandHeightMillimetres: band,
            barcodeTopPaddingMillimetres: topPad,
            barcodeHeightMillimetres: bars,
            displayNumberBandHeightMillimetres: numberBand,
            scrimHeightMillimetres: max(6.0, roundTenth(10.5 * scale)),
            identityBaselineOffsetMillimetres: max(2.0, roundTenth(3.5 * scale)),
            horizontalInsetMillimetres: max(2.0, roundTenth(3.5 * scale)),
            identityGapMillimetres: max(4.0, roundTenth(7.0 * scale)),
            memberNameCapHeightMillimetres: max(1.8, roundTenth(2.8 * scale)),
            expiryCapHeightMillimetres: max(1.5, roundTenth(2.3 * scale)),
            displayNumberCapHeightMillimetres: max(1.4, roundTenth(2.2 * scale)),
            qrPanelWidthMillimetres: max(16.0, min(roundTenth(safeW * 0.40), roundTenth(safeH * 0.72))),
            qrNumberBandHeightMillimetres: max(4.2, roundTenth(6.2 * scale)),
            qrHorizontalInsetMillimetres: max(1.5, roundTenth(2.2 * scale))
        )
    }
}

public struct TargetPageLayout: Equatable, Hashable, Codable, Sendable {
    public var pageWidthMillimetres: Double
    public var pageHeightMillimetres: Double
    public var columns: Int
    public var rows: Int
    public var pageGutterMillimetres: Double
    public var pageCropMarkGapMillimetres: Double
    public var pageCropMarkLengthMillimetres: Double
    public var showsPageCropMarks: Bool
    public var showsCardCropMarks: Bool

    public var cardsPerPage: Int {
        max(0, columns) * max(0, rows)
    }

    public init(
        pageWidthMillimetres: Double,
        pageHeightMillimetres: Double,
        columns: Int,
        rows: Int,
        pageGutterMillimetres: Double,
        pageCropMarkGapMillimetres: Double,
        pageCropMarkLengthMillimetres: Double,
        showsPageCropMarks: Bool = true,
        showsCardCropMarks: Bool = false
    ) {
        self.pageWidthMillimetres = pageWidthMillimetres
        self.pageHeightMillimetres = pageHeightMillimetres
        self.columns = columns
        self.rows = rows
        self.pageGutterMillimetres = pageGutterMillimetres
        self.pageCropMarkGapMillimetres = pageCropMarkGapMillimetres
        self.pageCropMarkLengthMillimetres = pageCropMarkLengthMillimetres
        self.showsPageCropMarks = showsPageCropMarks
        self.showsCardCropMarks = showsCardCropMarks
    }
}

public struct PrintTemplate: Identifiable, Equatable, Hashable, Codable, Sendable {
    public var id: String
    public var name: String
    public var cardWidthMillimetres: Double
    public var cardHeightMillimetres: Double
    public var cardGutterMillimetres: Double
    public var cropMarkGapMillimetres: Double
    public var cropMarkLengthMillimetres: Double
    public var showsCropMarks: Bool
    public var targetPage: TargetPageLayout?
    public var faceMetrics: CardFaceMetrics
    public var isBuiltIn: Bool

    public init(
        id: String,
        name: String,
        cardWidthMillimetres: Double,
        cardHeightMillimetres: Double,
        cardGutterMillimetres: Double,
        cropMarkGapMillimetres: Double,
        cropMarkLengthMillimetres: Double,
        showsCropMarks: Bool = true,
        targetPage: TargetPageLayout? = nil,
        faceMetrics: CardFaceMetrics? = nil,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.cardWidthMillimetres = cardWidthMillimetres
        self.cardHeightMillimetres = cardHeightMillimetres
        self.cardGutterMillimetres = cardGutterMillimetres
        self.cropMarkGapMillimetres = cropMarkGapMillimetres
        self.cropMarkLengthMillimetres = cropMarkLengthMillimetres
        self.showsCropMarks = showsCropMarks
        self.targetPage = targetPage
        self.faceMetrics = faceMetrics ?? CardFaceMetrics.scaled(
            cardWidthMillimetres: cardWidthMillimetres,
            cardHeightMillimetres: cardHeightMillimetres
        )
        self.isBuiltIn = isBuiltIn
    }

    public var supportsBooklet: Bool {
        targetPage != nil
    }

    public var dimensionsDescription: String {
        if let targetPage {
            let pageSize = "\(Self.formatMillimetres(targetPage.pageWidthMillimetres)) × \(Self.formatMillimetres(targetPage.pageHeightMillimetres)) mm"
            let cardCount = targetPage.cardsPerPage
            let unit = cardCount == 1 ? "card" : "cards"
            return "\(pageSize) (\(cardCount) \(unit))"
        }
        return "\(Self.formatMillimetres(cardWidthMillimetres)) × \(Self.formatMillimetres(cardHeightMillimetres)) mm"
    }

    public var menuTitle: String {
        "\(name) — \(dimensionsDescription)"
    }

    public var isValid: Bool {
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              cardWidthMillimetres.isFinite, cardWidthMillimetres > 0,
              cardHeightMillimetres.isFinite, cardHeightMillimetres > 0,
              cardGutterMillimetres.isFinite, cardGutterMillimetres >= 0,
              cropMarkGapMillimetres.isFinite, cropMarkGapMillimetres >= 0,
              cropMarkLengthMillimetres.isFinite, cropMarkLengthMillimetres >= 0 else {
            return false
        }

        if let targetPage {
            guard targetPage.pageWidthMillimetres.isFinite, targetPage.pageWidthMillimetres > 0,
                  targetPage.pageHeightMillimetres.isFinite, targetPage.pageHeightMillimetres > 0,
                  targetPage.columns > 0, targetPage.rows > 0,
                  targetPage.pageGutterMillimetres.isFinite, targetPage.pageGutterMillimetres >= 0,
                  targetPage.pageCropMarkGapMillimetres.isFinite, targetPage.pageCropMarkGapMillimetres >= 0,
                  targetPage.pageCropMarkLengthMillimetres.isFinite, targetPage.pageCropMarkLengthMillimetres >= 0 else {
                return false
            }

            let innerWidth = Double(targetPage.columns) * cardWidthMillimetres
                + Double(targetPage.columns - 1) * cardGutterMillimetres
            let innerHeight = Double(targetPage.rows) * cardHeightMillimetres
                + Double(targetPage.rows - 1) * cardGutterMillimetres
            guard innerWidth <= targetPage.pageWidthMillimetres,
                  innerHeight <= targetPage.pageHeightMillimetres else {
                return false
            }

            if targetPage.showsPageCropMarks {
                let pageReach = 2 * (targetPage.pageCropMarkGapMillimetres + targetPage.pageCropMarkLengthMillimetres)
                guard pageReach < targetPage.pageGutterMillimetres else { return false }
            }
            if targetPage.showsCardCropMarks {
                let cardReach = 2 * (cropMarkGapMillimetres + cropMarkLengthMillimetres)
                guard cardReach < cardGutterMillimetres else { return false }
            }
        } else if showsCropMarks {
            let cardReach = 2 * (cropMarkGapMillimetres + cropMarkLengthMillimetres)
            guard cardReach < cardGutterMillimetres else { return false }
        }

        return true
    }

    public static let compact = PrintTemplate(
        id: "compact",
        name: "Full-Sheet Compact",
        cardWidthMillimetres: 75.00,
        cardHeightMillimetres: 47.30,
        cardGutterMillimetres: 8.0,
        cropMarkGapMillimetres: 1.0,
        cropMarkLengthMillimetres: 2.5,
        showsCropMarks: true,
        targetPage: nil,
        faceMetrics: .compact,
        isBuiltIn: true
    )

    public static let standardID1 = PrintTemplate(
        id: "standard-id1",
        name: "Full-Sheet Standard (ID-1)",
        cardWidthMillimetres: 85.60,
        cardHeightMillimetres: 53.98,
        cardGutterMillimetres: 12.0,
        cropMarkGapMillimetres: 1.5,
        cropMarkLengthMillimetres: 4.0,
        showsCropMarks: true,
        targetPage: nil,
        faceMetrics: .standardID1,
        isBuiltIn: true
    )

    public static let pocketPage = PrintTemplate(
        id: "pocket-90x140",
        name: "Pocket Page",
        cardWidthMillimetres: 64.00,
        cardHeightMillimetres: 40.36,
        cardGutterMillimetres: 4.0,
        cropMarkGapMillimetres: 0.0,
        cropMarkLengthMillimetres: 0.0,
        showsCropMarks: false,
        targetPage: TargetPageLayout(
            pageWidthMillimetres: 90.0,
            pageHeightMillimetres: 140.0,
            columns: 1,
            rows: 3,
            pageGutterMillimetres: 6.0,
            pageCropMarkGapMillimetres: 1.0,
            pageCropMarkLengthMillimetres: 1.8,
            showsPageCropMarks: true,
            showsCardCropMarks: false
        ),
        faceMetrics: .pocketPage,
        isBuiltIn: true
    )

    public static let builtIn: [PrintTemplate] = [.compact, .standardID1, .pocketPage]

    public static let `default`: PrintTemplate = .compact

    public static func resolve(id: String?, in catalog: [PrintTemplate] = builtIn) -> PrintTemplate {
        guard let trimmed = id?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let match = catalog.first(where: { $0.id == trimmed }) else {
            return catalog.first(where: { $0.id == Self.default.id }) ?? catalog.first ?? .default
        }
        return match
    }

    public static func widest(in catalog: [PrintTemplate] = builtIn) -> PrintTemplate {
        catalog.max(by: { $0.cardWidthMillimetres < $1.cardWidthMillimetres }) ?? .default
    }

    private static func formatMillimetres(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        if abs(rounded - rounded.rounded()) < 0.001 {
            return String(Int(rounded.rounded()))
        }
        return String(format: "%.1f", rounded)
    }
}
