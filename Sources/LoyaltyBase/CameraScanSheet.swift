import AppKit
import AVFoundation
import LoyaltyBaseCore
import SwiftUI

struct CameraScanSheet: View {
    var onDetected: (CameraScanPayload) -> Void

    @StateObject private var scanner = CameraCardScanner()
    @State private var reviewPayload: CameraScanPayload?
    @State private var preservedBackPayload: CameraScanPayload?
    @State private var usingFrontArtwork = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if let review = reviewPayload {
                    reviewStage(review)
                } else {
                    switch scanner.availability {
                    case .starting:
                        ProgressView("Starting camera…")
                            .controlSize(.small)
                            .foregroundStyle(.white)
                    case .ready:
                        cameraStage
                    case .denied:
                        message(Copy.cameraDenied, showsSettings: true)
                    case .unavailable:
                        message(Copy.cameraUnavailable, showsSettings: false)
                    case .failed:
                        message(Copy.cameraFailed, showsSettings: false)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            bottomBar
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(Color(white: 0.1))
        }
        .frame(width: 780, height: 560)
        .preferredColorScheme(.dark)
        .onAppear {
            scanner.onDetected = { payload in
                handleCaptured(payload)
            }
            scanner.start(mode: .barcodeAndArtwork)
        }
        .onDisappear {
            scanner.stop()
        }
    }

    private var cameraStage: some View {
        let prompt = promptText(for: scanner.scanCue, mode: scanner.mode)
        let mirrorPreview = scanner.isUsingBuiltInFrontCamera
        return GeometryReader { geo in
            let guide = cardGuideRect(in: geo.size)
            ZStack {
                CameraPreview(
                    session: scanner.session,
                    zoom: scanner.activeZoom,
                    mirrored: mirrorPreview
                )
                CameraGuideOverlay(
                    guide: guide,
                    holdProgress: scanner.holdProgress,
                    cue: scanner.scanCue
                )
                if let outline = scanner.detectedOutline,
                   scanner.videoFrameSize.width > 1,
                   scanner.videoFrameSize.height > 1 {
                    CardQuadOverlay(
                        outline: outline,
                        videoSize: scanner.videoFrameSize,
                        viewSize: geo.size,
                        zoom: scanner.activeZoom,
                        mirrored: mirrorPreview,
                        cue: scanner.scanCue,
                        holdProgress: scanner.holdProgress
                    )
                }

                VStack(spacing: 6) {
                    if scanner.mode == .artworkOnly {
                        Label("Front Side Artwork", systemImage: "photo.on.rectangle")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.blue.opacity(0.75), in: Capsule())
                    }
                    Spacer()
                }
                .padding(.top, 14)

                Text(prompt)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(cuePillColor(for: scanner.scanCue), in: Capsule())
                    .position(x: guide.midX, y: min(guide.maxY + 30, geo.size.height - 22))
            }
            .onAppear { scanner.updatePreviewSize(geo.size) }
            .onChange(of: geo.size) { _, newSize in
                scanner.updatePreviewSize(newSize)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(prompt)
    }

    private func reviewStage(_ payload: CameraScanPayload) -> some View {
        let renderedPreview = renderedCardPreview(for: payload)
        return VStack(spacing: 16) {
            Text(usingFrontArtwork ? "Review Combined Card" : "Review Scanned Card")
                .font(.headline)
                .foregroundStyle(.white)

            ID1Thumbnail(image: renderedPreview, width: 460)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(.white.opacity(0.22), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.55), radius: 14, y: 6)

            HStack(spacing: 12) {
                if let primaryBarcode = payload.barcodes.first {
                    let isQR = payload.detectedTemplate == .qrCode
                    Label(
                        isQR ? "QR Code: \(primaryBarcode)" : "Barcode: \(primaryBarcode)",
                        systemImage: isQR ? "qrcode.viewfinder" : "barcode.viewfinder"
                    )
                    .font(.caption.monospaced())
                    .foregroundStyle(.green)
                    .lineLimit(1)
                    .truncationMode(.middle)
                } else {
                    Label("No code decoded", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if payload.stackedFrameCount > 1 {
                    Text("· \(payload.stackedFrameCount)-frame denoised")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if usingFrontArtwork {
                    Text("· Front artwork")
                        .font(.caption)
                        .foregroundStyle(.blue)
                }
            }
        }
        .padding(24)
    }

    @ViewBuilder
    private var bottomBar: some View {
        if let review = reviewPayload {
            HStack(spacing: 10) {
                Button("Retake") {
                    retakeCurrentMode()
                }
                Button {
                    rotateReviewArtwork180(review)
                } label: {
                    Label("Rotate 180°", systemImage: "arrow.triangle.2.circlepath")
                }
                Button {
                    startFrontArtworkScan(keeping: review)
                } label: {
                    Label(usingFrontArtwork ? "Rescan Front Side" : "Scan Front Side for Artwork", systemImage: "rectangle.portrait.rotate")
                }
                Spacer()
                Button("Cancel", action: close)
                    .keyboardShortcut(.cancelAction)
                Button("Use Scan") {
                    acceptReview(review)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        } else {
            HStack(spacing: 10) {
                if scanner.availableDevices.count > 1 {
                    Picker("Camera", selection: Binding(
                        get: { scanner.selectedDeviceID ?? "" },
                        set: { scanner.selectDevice(id: $0) }
                    )) {
                        ForEach(scanner.availableDevices) { device in
                            Text(device.name).tag(device.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 250)
                } else if let device = scanner.availableDevices.first {
                    Label(device.name, systemImage: "camera")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if scanner.mode == .artworkOnly, let back = preservedBackPayload {
                    Button("Back to Review") {
                        scanner.pauseForReview()
                        reviewPayload = back
                    }
                }
                Spacer()
                if scanner.availability == .ready {
                    Button("Capture Now") {
                        scanner.triggerManualCapture()
                    }
                    .keyboardShortcut(.space, modifiers: [])
                }
                Button("Cancel", action: close)
                    .keyboardShortcut(.cancelAction)
            }
        }
    }

    private func handleCaptured(_ payload: CameraScanPayload) {
        scanner.pauseForReview()
        if scanner.mode == .artworkOnly, let back = preservedBackPayload {
            // Merge pristine front artwork with both rectified sides for AI extraction (so member
            // name, program name, and expiry printed on EITHER front or back are captured).
            let backCodes = back.barcodes.map { DetectedCardCode(payload: $0, template: back.detectedTemplate) }
            let frontCodes = payload.barcodes.map { DetectedCardCode(payload: $0, template: payload.detectedTemplate) }
            let mergedCodes = mergeDetectedCodes(preferred: backCodes, decoded: frontCodes)
            reviewPayload = CameraScanPayload(
                artworkData: payload.artworkData,
                artworkImage: payload.artworkImage,
                rectifiedCard: back.rectifiedCard,
                extractionImages: [back.rectifiedCard, payload.rectifiedCard],
                barcodes: mergedCodes.map(\.payload),
                detectedTemplate: mergedCodes.first?.template ?? back.detectedTemplate,
                stackedFrameCount: payload.stackedFrameCount
            )
            usingFrontArtwork = true
        } else {
            reviewPayload = payload
            preservedBackPayload = payload
            usingFrontArtwork = false
        }
    }

    private func retakeCurrentMode() {
        let resumeMode: CameraScanMode = usingFrontArtwork ? .artworkOnly : .barcodeAndArtwork
        reviewPayload = nil
        scanner.resume(mode: resumeMode)
    }

    private func startFrontArtworkScan(keeping current: CameraScanPayload) {
        if preservedBackPayload == nil {
            preservedBackPayload = current
        }
        reviewPayload = nil
        scanner.resume(mode: .artworkOnly)
    }

    private func rotateReviewArtwork180(_ current: CameraScanPayload) {
        guard let flipped = rotated180(current.artworkImage),
              let png = encodePNGData(from: flipped) else { return }
        var updatedExtraction = current.extractionImages
        if usingFrontArtwork, updatedExtraction.count >= 2, let flippedFront = rotated180(updatedExtraction[1]) {
            updatedExtraction[1] = flippedFront
        } else if !usingFrontArtwork, !updatedExtraction.isEmpty, let flippedBack = rotated180(updatedExtraction[0]) {
            updatedExtraction[0] = flippedBack
        }
        reviewPayload = CameraScanPayload(
            artworkData: png,
            artworkImage: flipped,
            rectifiedCard: current.rectifiedCard,
            extractionImages: updatedExtraction,
            barcodes: current.barcodes,
            detectedTemplate: current.detectedTemplate,
            stackedFrameCount: current.stackedFrameCount
        )
    }

    private func acceptReview(_ payload: CameraScanPayload) {
        scanner.stop()
        onDetected(payload)
        dismiss()
    }

    private func renderedCardPreview(for payload: CameraScanPayload) -> CGImage {
        let face = CardFace(
            image: payload.artworkImage,
            memberName: "Member Name",
            expiryDisplay: nil,
            displayNumber: payload.barcodes.first ?? "",
            template: payload.detectedTemplate
        )
        return renderCard(face, pixelsPerMillimetre: 8)
    }

    private func promptText(for cue: CardScanCue, mode: CameraScanMode) -> String {
        switch cue {
        case .align:
            return mode == .artworkOnly ? Copy.cameraFrontArtworkGuide : Copy.cameraGuide
        case .moveCloser:
            return Copy.cameraMoveCloser
        case .holdFlatter:
            return Copy.cameraHoldFlatter
        case .reduceGlare:
            return Copy.cameraReduceGlare
        case .holdStill:
            return Copy.cameraHoldStill
        case .capturing:
            return Copy.cameraCapturing
        }
    }

    private func cuePillColor(for cue: CardScanCue) -> Color {
        switch cue {
        case .holdStill, .capturing:
            return Color.green.opacity(0.72)
        case .reduceGlare, .holdFlatter, .moveCloser:
            return Color.orange.opacity(0.78)
        case .align:
            return Color.black.opacity(0.6)
        }
    }

    private func message(_ text: String, showsSettings: Bool) -> some View {
        VStack(spacing: 12) {
            Text(text)
                .font(.callout)
                .multilineTextAlignment(.center)
                .foregroundStyle(.white)
                .frame(maxWidth: 420)
            if showsSettings {
                Button("Open System Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
        .padding(24)
    }

    private func close() {
        scanner.stop()
        dismiss()
    }
}

private struct CameraPreview: NSViewRepresentable {
    var session: AVCaptureSession
    var zoom: CGFloat
    var mirrored: Bool

    func makeNSView(context: Context) -> CameraPreviewView {
        let view = CameraPreviewView()
        view.zoom = zoom
        view.mirrored = mirrored
        view.previewLayer.session = session
        return view
    }

    func updateNSView(_ nsView: CameraPreviewView, context: Context) {
        if nsView.previewLayer.session !== session {
            nsView.previewLayer.session = session
        }
        if nsView.zoom != zoom || nsView.mirrored != mirrored {
            nsView.zoom = zoom
            nsView.mirrored = mirrored
            nsView.needsLayout = true
        }
    }
}

private final class CameraPreviewView: NSView {
    let previewLayer = AVCaptureVideoPreviewLayer()
    var zoom: CGFloat = builtInCardCameraZoom
    var mirrored = true

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        previewLayer.videoGravity = .resizeAspect
        layer?.addSublayer(previewLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    override func layout() {
        super.layout()
        previewLayer.bounds = bounds
        previewLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        previewLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        let factor = max(zoom, 1)
        previewLayer.transform = CATransform3DMakeScale(factor, factor, 1)
        if let connection = previewLayer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = mirrored
        }
    }
}

private struct CardQuadOverlay: View {
    var outline: CardOutline
    var videoSize: CGSize
    var viewSize: CGSize
    var zoom: CGFloat
    var mirrored: Bool
    var cue: CardScanCue
    var holdProgress: Double

    var body: some View {
        Canvas { context, _ in
            let pts = outline.corners.map {
                viewPoint(
                    fromVideoPixel: $0,
                    videoPixelSize: videoSize,
                    viewSize: viewSize,
                    zoom: zoom,
                    mirrored: mirrored
                )
            }
            guard pts.count == 4 else { return }
            var path = Path()
            path.move(to: pts[0])
            path.addLine(to: pts[1])
            path.addLine(to: pts[2])
            path.addLine(to: pts[3])
            path.closeSubpath()

            let tint: Color = switch cue {
            case .holdStill, .capturing:
                .green
            case .reduceGlare, .holdFlatter, .moveCloser:
                .orange
            case .align:
                .white
            }
            context.fill(path, with: .color(tint.opacity(holdProgress > 0 ? 0.14 : 0.06)))
            context.stroke(path, with: .color(tint.opacity(0.95)), lineWidth: holdProgress > 0 ? 2.5 : 1.75)
        }
        .allowsHitTesting(false)
    }
}

private struct CameraGuideOverlay: View {
    var guide: CGRect
    var holdProgress: Double
    var cue: CardScanCue

    var body: some View {
        Canvas { context, size in
            var dim = Path()
            dim.addRect(CGRect(origin: .zero, size: size))
            dim.addRoundedRect(in: guide, cornerSize: CGSize(width: 14, height: 14))
            context.fill(dim, with: .color(.black.opacity(0.55)), style: FillStyle(eoFill: true))

            let outline = Path(roundedRect: guide, cornerRadius: 14)
            context.stroke(outline, with: .color(.white.opacity(0.75)), lineWidth: 1.5)

            if holdProgress > 0 {
                let trimmed = outline.trimmedPath(from: 0, to: min(1, holdProgress))
                context.stroke(trimmed, with: .color(.green), lineWidth: 3.5)
            }

            let cornerColor: Color = switch cue {
            case .holdStill, .capturing:
                .green
            case .reduceGlare, .holdFlatter, .moveCloser:
                .orange
            case .align:
                .white
            }
            context.stroke(cornerPath(in: guide), with: .color(cornerColor), lineWidth: 3)
        }
        .allowsHitTesting(false)
    }

    private func cornerPath(in guide: CGRect) -> Path {
        let length = min(28, min(guide.width * 0.12, guide.height * 0.18))
        var path = Path()
        path.move(to: CGPoint(x: guide.minX, y: guide.minY + length))
        path.addLine(to: CGPoint(x: guide.minX, y: guide.minY))
        path.addLine(to: CGPoint(x: guide.minX + length, y: guide.minY))

        path.move(to: CGPoint(x: guide.maxX - length, y: guide.minY))
        path.addLine(to: CGPoint(x: guide.maxX, y: guide.minY))
        path.addLine(to: CGPoint(x: guide.maxX, y: guide.minY + length))

        path.move(to: CGPoint(x: guide.maxX, y: guide.maxY - length))
        path.addLine(to: CGPoint(x: guide.maxX, y: guide.maxY))
        path.addLine(to: CGPoint(x: guide.maxX - length, y: guide.maxY))

        path.move(to: CGPoint(x: guide.minX + length, y: guide.maxY))
        path.addLine(to: CGPoint(x: guide.minX, y: guide.maxY))
        path.addLine(to: CGPoint(x: guide.minX, y: guide.maxY - length))
        return path
    }
}
