import LoyaltyBaseCore
import SwiftUI
import UIKit

struct CheckoutBarcodeSheet: View {
    let card: CardSyncDTO

    @Environment(\.dismiss) private var dismiss
    @State private var previousBrightness: CGFloat?

    var body: some View {
        ZStack {
            Color.white.ignoresSafeArea()

            VStack(spacing: 24) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(card.programName)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.black)
                        Text(card.memberName)
                            .font(.subheadline)
                            .foregroundStyle(.black.opacity(0.65))
                    }
                    Spacer()
                    Button("Done") {
                        dismiss()
                    }
                    .font(.headline)
                    .foregroundStyle(.black)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.08))
                    .clipShape(Capsule())
                }
                .padding(.horizontal, 24)
                .padding(.top, 16)

                Spacer()

                VStack(spacing: 16) {
                    if card.template == .qrCode {
                        if let qrCG = makeCheckoutQRCodeImage(payload: card.payload) {
                            Image(uiImage: UIImage(cgImage: qrCG))
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: 280, maxHeight: 280)
                        } else {
                            Text("Unable to render QR code")
                                .foregroundStyle(.red)
                        }

                        Text(card.displayNumber)
                            .font(card.displayNumber.count > 28 ? .callout.monospaced() : .title2.monospaced().weight(.medium))
                            .foregroundStyle(.black)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .truncationMode(.middle)
                            .minimumScaleFactor(0.6)
                    } else {
                        if let barcodeCG = makeCheckoutBarcodeImage(displayNumber: card.displayNumber) {
                            Image(uiImage: UIImage(cgImage: barcodeCG))
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: .infinity)
                                .frame(height: 180)
                        } else {
                            Text("Unable to render barcode")
                                .foregroundStyle(.red)
                        }

                        Text(card.displayNumber)
                            .font(.title2.monospaced().weight(.medium))
                            .foregroundStyle(.black)
                            .minimumScaleFactor(0.5)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 20)

                Spacer()

                if let expiry = card.expiryDisplay {
                    Text("Expires \(expiry)")
                        .font(.footnote)
                        .foregroundStyle(.black.opacity(0.55))
                        .padding(.bottom, 16)
                }
            }
        }
        .statusBarHidden(true)
        .onAppear {
            boostBrightness()
        }
        .onDisappear {
            restoreBrightness()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            restoreBrightness()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            boostBrightness()
        }
    }

    private func boostBrightness() {
        guard let screen = activeWindowScreen() else { return }
        if previousBrightness == nil {
            previousBrightness = screen.brightness
        }
        screen.brightness = 1.0
    }

    private func restoreBrightness() {
        guard let saved = previousBrightness, let screen = activeWindowScreen() else { return }
        screen.brightness = saved
        previousBrightness = nil
    }

    private func activeWindowScreen() -> UIScreen? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })?
            .screen
    }

    private func makeCheckoutBarcodeImage(displayNumber: String) -> CGImage? {
        let metrics = barcodeMetrics(displayNumber: displayNumber)
        guard !metrics.payload.isEmpty else { return nil }
        let modules: [Bool]?
        let leftQuiet: Int
        let rightQuiet: Int
        switch metrics.kind {
        case .ean13:
            modules = ean13Modules(metrics.payload)
            leftQuiet = 11
            rightQuiet = 7
        case .code128:
            modules = code128Modules(metrics.payload)
            leftQuiet = 10
            rightQuiet = 10
        case .qrCode:
            return nil
        }
        guard let modules, !modules.isEmpty else { return nil }

        let totalModules = leftQuiet + modules.count + rightQuiet
        let scale = max(4, 1024 / max(1, totalModules))
        let width = totalModules * scale
        let height = 240

        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        context.setShouldAntialias(false)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        for (index, isBar) in modules.enumerated() where isBar {
            let x = (leftQuiet + index) * scale
            context.fill(CGRect(x: x, y: 0, width: scale, height: height))
        }
        return context.makeImage()
    }

    private func makeCheckoutQRCodeImage(payload: String) -> CGImage? {
        guard let matrix = qrCodeMatrix(payload) else { return nil }
        let totalModules = matrix.size + 2 * qrCodeQuietModules
        let scale = max(6, 768 / max(1, totalModules))
        let side = totalModules * scale

        guard let context = CGContext(
            data: nil,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        context.setShouldAntialias(false)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))

        let quietPx = CGFloat(qrCodeQuietModules * scale)
        let symbolPx = CGFloat(matrix.size * scale)
        let symbolRect = CGRect(x: quietPx, y: quietPx, width: symbolPx, height: symbolPx)
        drawQRCodeMatrix(matrix, in: symbolRect, context: context)
        return context.makeImage()
    }
}
