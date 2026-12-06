import AppKit
import ApplicationServices
import Foundation
import LoyaltyBaseCore

extension Notification.Name {
    static let loyaltyBasePrintTemplateChanged = Notification.Name("app.loyaltybase.printTemplateChanged")
}

enum PrintTemplatePreferences {
    private static let templateIDKey = "selectedPrintTemplateID"

    static var selectedTemplateID: String {
        get {
            let stored = UserDefaults.standard.string(forKey: templateIDKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return PrintTemplate.resolve(id: stored).id
        }
        set {
            let resolved = PrintTemplate.resolve(id: newValue)
            UserDefaults.standard.set(resolved.id, forKey: templateIDKey)
            NotificationCenter.default.post(name: .loyaltyBasePrintTemplateChanged, object: nil)
        }
    }

    static var selectedTemplate: PrintTemplate {
        get {
            PrintTemplate.resolve(id: selectedTemplateID)
        }
        set {
            selectedTemplateID = newValue.id
        }
    }
}

extension NSPrintInfo {
    static let printTemplateIDKey = NSPrintInfo.AttributeKey("app.loyaltybase.printTemplateID")
    static let printBookletKey = NSPrintInfo.AttributeKey("app.loyaltybase.printBooklet")

    var printTemplate: PrintTemplate {
        get {
            let stored = dictionary()[Self.printTemplateIDKey] as? String
            return PrintTemplate.resolve(id: stored)
        }
        set {
            dictionary()[Self.printTemplateIDKey] = newValue.id
            if !newValue.supportsBooklet {
                dictionary()[Self.printBookletKey] = false
            }
        }
    }

    var isBookletEnabled: Bool {
        get {
            guard printTemplate.supportsBooklet else { return false }
            return (dictionary()[Self.printBookletKey] as? Bool) ?? false
        }
        set {
            dictionary()[Self.printBookletKey] = printTemplate.supportsBooklet ? newValue : false
        }
    }

    var printSheetMillimetres: PrintSheet {
        let paper = PageMillimetres(
            width: millimetres(fromPoints: paperSize.width),
            height: millimetres(fromPoints: paperSize.height)
        )
        let imageable = imageablePageBounds
        let rect = MillimetreRect(
            x: millimetres(fromPoints: imageable.minX),
            y: millimetres(fromPoints: paperSize.height - imageable.maxY),
            width: millimetres(fromPoints: imageable.width),
            height: millimetres(fromPoints: imageable.height)
        )
        return PrintSheet(paper: paper, imageableRect: rect)
    }

    func applyCardPrinterPreset(_ preset: CardPrinterPreset = .default) {
        let ppdContents = currentPrinterPPDContents()
        let entries = resolveCardPrinterSettings(
            ppdContents: ppdContents,
            printerName: printer.name,
            printerType: printer.type.rawValue,
            preset: preset
        )
        guard !entries.isEmpty else { return }

        // Write via PMPrintSettingsSetValue so keys containing literal underscores (like
        // AP_ColorMatchingMode) are not rewritten to dots by NSPrintInfo.printSettings KVC mapping.
        let pmSettings = OpaquePointer(pmPrintSettings())
        for entry in entries {
            PMPrintSettingsSetValue(
                pmSettings,
                entry.key as CFString,
                entry.value as CFString,
                false
            )
        }
        updateFromPMPrintSettings()
    }

    private func currentPrinterPPDContents() -> String? {
        let session = OpaquePointer(pmPrintSession())
        var currentPrinter: PMPrinter?
        guard PMSessionGetCurrentPrinter(session, &currentPrinter) == noErr,
              let currentPrinter else {
            return nil
        }
        var urlRef: Unmanaged<CFURL>?
        guard PMPrinterCopyDescriptionURL(currentPrinter, kPMPPDDescriptionType as CFString, &urlRef) == noErr,
              let url = urlRef?.takeRetainedValue() as URL? else {
            return nil
        }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }
}
