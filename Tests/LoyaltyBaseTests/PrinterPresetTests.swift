import Foundation
import XCTest
@testable import LoyaltyBaseCore

final class PrinterPresetTests: XCTestCase {
    private static let canonPro1000PPD = """
    *PPD-Adobe: "4.3"
    *ModelName: "Canon PRO-1000 series"
    *OpenUI *CNIJMediaType/Media Type: PickOne
    *DefaultCNIJMediaType: 51
    *CNIJMediaType 0/Plain Paper: ""
    *CNIJMediaType 51/Photo Paper Pro Platinum: ""
    *CNIJMediaType 28/Matte Photo Paper: ""
    *CloseUI: *CNIJMediaType
    *OpenUI *CNIJMediaSupply/Paper Source: PickOne
    *DefaultCNIJMediaSupply: 7
    *CNIJMediaSupply 38/Manual Feed: ""
    *CNIJMediaSupply 7/Top Feed: ""
    *CloseUI: *CNIJMediaSupply
    *OpenUI *CNIJPrintQuality/Quality: PickOne
    *DefaultCNIJPrintQuality: 10
    *CNIJPrintQuality 0/Super Fine: ""
    *CNIJPrintQuality 5/Fine: ""
    *CNIJPrintQuality 10/Normal(Fine): ""
    *CNIJPrintQuality 15/Normal(Fast): ""
    *CNIJPrintQuality 20/Fast: ""
    *CloseUI: *CNIJPrintQuality
    *OpenUI *CNIJGrayScale/Black and White Photo Print: PickOne
    *DefaultCNIJGrayScale: 0
    *CNIJGrayScale 0/OFF: ""
    *CNIJGrayScale 1/ON: ""
    *CloseUI: *CNIJGrayScale
    *OpenUI *CNIJIntent2/Rendering Intent: PickOne
    *DefaultCNIJIntent2: 5
    *CNIJIntent2 5/Perceptual (Photo): ""
    *CNIJIntent2 1001/No Color Correction: ""
    *CloseUI: *CNIJIntent2
    *OpenUI *ColorModel/Color Model: PickOne
    *DefaultColorModel: RGB16
    *ColorModel RGB16/RGB16: ""
    *CloseUI: *ColorModel
    *OpenUI *CNIJPrintMode2/Print Quality: PickOne
    *DefaultCNIJPrintMode2: 2
    *CNIJPrintMode2 1/Highest: ""
    *CNIJPrintMode2 2/High: ""
    *CNIJPrintMode2 3/Standard: ""
    *CNIJPrintMode2 5/Custom: ""
    *CloseUI: *CNIJPrintMode2
    *OpenUI *CNIJGrayScaleCheckBox/Black and White Photo Print: PickOne
    *DefaultCNIJGrayScaleCheckBox: 0
    *CNIJGrayScaleCheckBox 0/OFF: ""
    *CNIJGrayScaleCheckBox 1/ON: ""
    *CloseUI: *CNIJGrayScaleCheckBox
    *OpenUI *CNIJPQualitySlider/Quality: PickOne
    *DefaultCNIJPQualitySlider: 3
    *CNIJPQualitySlider 1/Fast: ""
    *CNIJPQualitySlider 2/Normal(Fast): ""
    *CNIJPQualitySlider 3/Normal(Fine): ""
    *CNIJPQualitySlider 4/Fine: ""
    *CNIJPQualitySlider 5/Super Fine: ""
    *CloseUI: *CNIJPQualitySlider
    *OpenUI *CNIJRGB2GrayConvert/RGB2GrayConvert: PickOne
    *DefaultCNIJRGB2GrayConvert: 0
    *CNIJRGB2GrayConvert 0/0: ""
    *CNIJRGB2GrayConvert 1/1: ""
    *CloseUI: *CNIJRGB2GrayConvert
    """

    private static let airPrintPPD = """
    *PPD-Adobe: "4.3"
    *NickName: "Canon PRO-1000 series-AirPrint"
    *OpenUI *ColorModel/Color Mode: PickOne
    *DefaultColorModel: RGB
    *ColorModel Gray/Grayscale: ""
    *ColorModel RGB/Color: ""
    *ColorModel DeviceRGB/Device Color: ""
    *CloseUI: *ColorModel
    *OpenUI *cupsPrintQuality/Quality: PickOne
    *DefaultcupsPrintQuality: Normal
    *cupsPrintQuality Normal: ""
    *cupsPrintQuality High: ""
    *CloseUI: *cupsPrintQuality
    *OpenUI *MediaType/MediaType: PickOne
    *MediaType stationery: ""
    *MediaType photographic: ""
    *MediaType any/Any: ""
    *DefaultMediaType: any
    *CloseUI: *MediaType
    *OpenUI *InputSlot: PickOne
    *InputSlot auto: ""
    *InputSlot top: ""
    *InputSlot by-pass-tray: ""
    *DefaultInputSlot: Unknown
    *CloseUI: *InputSlot
    """

    func testResolvesDefaultCardPresetForCanonPro1000PPD() {
        let entries = resolveCardPrinterSettings(ppdContents: Self.canonPro1000PPD)
        let values = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0.value) })

        XCTAssertEqual(values["CNIJMediaType"], "0")
        XCTAssertEqual(values["CNIJClearInkMode"], "0")
        XCTAssertEqual(values["CNIJMediaSupply"], "7")
        XCTAssertEqual(values["CNIJPrintMode2"], "2")
        XCTAssertEqual(values["CNIJPrintMode"], "2")
        XCTAssertEqual(values["CNIJPrintQuality"], "10")
        XCTAssertEqual(values["CNIJPQualitySlider"], "3")
        XCTAssertEqual(values["CNIJGrayScale"], "0")
        XCTAssertEqual(values["CNIJGrayScaleCheckBox"], "0")
        XCTAssertEqual(values["CNIJRGB2GrayConvert"], "0")
        XCTAssertEqual(values["AP_ColorMatchingMode"], "AP_VendorColorMatching")
        XCTAssertEqual(values["CNIJColorMatchingMode"], "0")
        XCTAssertEqual(values["CNIJIntent2"], "1001")
        XCTAssertNil(values["ColorModel"])
    }

    func testResolvesDynamicCanonOptionIDsFromPPDLabels() {
        let customIDsPPD = """
        *OpenUI *CNIJMediaType/Media Type: PickOne
        *CNIJMediaType 99/Plain Paper: ""
        *CloseUI: *CNIJMediaType
        *OpenUI *CNIJMediaSupply/Paper Source: PickOne
        *CNIJMediaSupply 42/Top Feed: ""
        *CloseUI: *CNIJMediaSupply
        *OpenUI *CNIJPrintMode2/Print Quality: PickOne
        *CNIJPrintMode2 8/High: ""
        *CloseUI: *CNIJPrintMode2
        *OpenUI *CNIJGrayScale/Black and White Photo Print: PickOne
        *CNIJGrayScale 11/OFF: ""
        *CNIJGrayScale 12/ON: ""
        *CloseUI: *CNIJGrayScale
        *OpenUI *CNIJIntent2/Rendering Intent: PickOne
        *CNIJIntent2 2002/No Color Correction: ""
        *CloseUI: *CNIJIntent2
        """

        let entries = resolveCardPrinterSettings(ppdContents: customIDsPPD)
        let values = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0.value) })

        XCTAssertEqual(values["CNIJMediaType"], "99")
        XCTAssertEqual(values["CNIJMediaSupply"], "42")
        XCTAssertEqual(values["CNIJPrintMode2"], "8")
        XCTAssertEqual(values["CNIJPrintMode"], "8")
        XCTAssertEqual(values["CNIJGrayScale"], "11")
        XCTAssertEqual(values["CNIJIntent2"], "2002")
    }

    func testResolvesStandardAirPrintPPDOptions() {
        let entries = resolveCardPrinterSettings(ppdContents: Self.airPrintPPD)
        let values = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0.value) })

        XCTAssertEqual(values["MediaType"], "stationery")
        XCTAssertEqual(values["InputSlot"], "top")
        XCTAssertEqual(values["cupsPrintQuality"], "High")
        XCTAssertEqual(values["ColorModel"], "RGB")
        XCTAssertNil(values["CNIJMediaType"])
    }

    func testFallbackWithoutPPDOnlyAppliesToCanonIJPrinters() {
        let canonIJ = resolveCardPrinterSettings(
            ppdContents: nil,
            printerName: "Canon PRO-1000",
            printerType: "Canon PRO-1000 series"
        )
        let canonValues = Dictionary(uniqueKeysWithValues: canonIJ.map { ($0.key, $0.value) })
        XCTAssertEqual(canonValues["CNIJMediaType"], "0")
        XCTAssertEqual(canonValues["CNIJMediaSupply"], "7")
        XCTAssertEqual(canonValues["CNIJPrintMode2"], "2")
        XCTAssertEqual(canonValues["CNIJGrayScale"], "0")
        XCTAssertEqual(canonValues["CNIJIntent2"], "1001")
        XCTAssertEqual(canonValues["AP_ColorMatchingMode"], "AP_VendorColorMatching")

        let airPrint = resolveCardPrinterSettings(
            ppdContents: nil,
            printerName: "Canon PRO-1000 3",
            printerType: "Canon PRO-1000 series-AirPrint"
        )
        XCTAssertTrue(airPrint.isEmpty)

        let generic = resolveCardPrinterSettings(
            ppdContents: nil,
            printerName: "Office Laser",
            printerType: "Generic PostScript"
        )
        XCTAssertTrue(generic.isEmpty)
    }

    func testParsePPDOptionsIgnoresCommentsAndDefaultLines() {
        let ppd = """
        *% Comment line
        *OpenUI *CNIJIntent2/Rendering Intent: PickOne
        *DefaultCNIJIntent2: 5
        *OrderDependency: 10 AnySetup *CNIJIntent2
        *CNIJIntent2 5/Perceptual (Photo): ""
        *CNIJIntent2 1001/No Color Correction: ""
        *CloseUI: *CNIJIntent2
        """

        let options = parsePPDOptions(ppd)
        let intent = options["CNIJIntent2"]
        XCTAssertEqual(intent?.label, "Rendering Intent")
        XCTAssertEqual(
            intent?.choices,
            [
                PPDChoice(key: "5", label: "Perceptual (Photo)"),
                PPDChoice(key: "1001", label: "No Color Correction"),
            ]
        )
    }
}
