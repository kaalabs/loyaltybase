#if RemoteAccess
import AppKit
import CoreImage
import LoyaltyBaseCore
import SwiftUI

struct QRPairingView: View {
    @ObservedObject var serverController: ServerController
    var onDismiss: () -> Void

    @State private var copiedLink = false

    var body: some View {
        VStack(spacing: 16) {
            Text("Pair iOS Device")
                .font(.title3.weight(.semibold))

            if let pairing = serverController.activePairing {
                if let claimedName = pairing.claimedDeviceName {
                    VStack(spacing: 12) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 48))
                            .foregroundStyle(.green)
                        Text("Paired with \(claimedName)")
                            .font(.headline)
                        Text("Your iOS device is now syncing your loyalty cards over Tailscale.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("Done") {
                            serverController.activePairing = nil
                            onDismiss()
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                    .padding(.vertical, 24)
                } else {
                    Text("Scan this QR code from the LoyaltyBase iOS app. Each code works once and expires after 5 minutes.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let remaining = Int(ceil(pairing.session.expiresAt.timeIntervalSince(context.date)))
                        VStack(spacing: 12) {
                            if remaining > 0 {
                                QRCodeImage(payload: pairing.uri.rawString, size: 220)
                                    .padding(14)
                                    .background(Color.white)
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                                    .shadow(color: .black.opacity(0.08), radius: 6, y: 2)

                                Text("Expires in \(formattedCountdown(seconds: remaining))")
                                    .font(.callout.monospacedDigit())
                                    .foregroundStyle(remaining <= 30 ? .orange : .secondary)
                            } else {
                                VStack(spacing: 10) {
                                    Image(systemName: "clock.badge.exclamationmark")
                                        .font(.system(size: 40))
                                        .foregroundStyle(.orange)
                                    Text("Pairing code expired")
                                        .font(.headline)
                                    Button("Generate New Code") {
                                        copiedLink = false
                                        serverController.beginPairing()
                                    }
                                    .buttonStyle(.borderedProminent)
                                }
                                .frame(width: 248, height: 248)
                                .background(Color.secondary.opacity(0.08))
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                            }
                        }
                    }

                    Text(pairing.uri.serverURL.absoluteString)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)

                    HStack(spacing: 10) {
                        Button("New Code") {
                            copiedLink = false
                            serverController.beginPairing()
                        }
                        Button(copiedLink ? "Copied Link" : "Copy Pairing Link") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(pairing.uri.rawString, forType: .string)
                            copiedLink = true
                        }
                        Spacer()
                        Button("Close") {
                            serverController.cancelPairing()
                            onDismiss()
                        }
                        .keyboardShortcut(.cancelAction)
                    }
                }
            } else if let error = serverController.pairingError {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 36))
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Close", action: onDismiss)
                        .keyboardShortcut(.cancelAction)
                }
                .padding(.vertical, 20)
            } else {
                ProgressView("Generating pairing code…")
                    .padding(.vertical, 40)
            }
        }
        .padding(24)
        .frame(width: 380)
        .onAppear {
            if serverController.activePairing == nil {
                serverController.beginPairing()
            }
        }
        .onDisappear {
            if serverController.activePairing?.claimedDeviceName == nil {
                serverController.cancelPairing()
            } else {
                serverController.activePairing = nil
            }
        }
    }

    private func formattedCountdown(seconds: Int) -> String {
        let clamped = max(0, seconds)
        let mins = clamped / 60
        let secs = clamped % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

private struct QRCodeImage: View {
    let payload: String
    let size: CGFloat

    var body: some View {
        Group {
            if let cgImage = makeQRCodeImage(payload) {
                Image(nsImage: NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)))
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "qrcode")
                    .font(.system(size: 64))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
    }

    private func makeQRCodeImage(_ text: String) -> CGImage? {
        guard let data = text.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else {
            return nil
        }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let context = CIContext(options: [.cacheIntermediates: false])
        return context.createCGImage(output, from: output.extent)
    }
}
#endif
