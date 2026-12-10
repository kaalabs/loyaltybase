import AVFoundation
import CoreImage
import CoreMedia
import Foundation
import ImageIO
import LoyaltyBaseCore
import OSLog
import UniformTypeIdentifiers

enum CameraAvailability: Equatable {
    case starting
    case ready
    case denied
    case unavailable
    case failed
}

enum CameraScanMode: Equatable, Sendable {
    /// Requires a barcode + card outline (initial scan of a card).
    case barcodeAndArtwork
    /// Requires only a crisp card outline (e.g. clean front side of a two-sided card).
    case artworkOnly
}

struct CameraDeviceOption: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var isBuiltInFront: Bool
    var defaultZoom: CGFloat
}

struct CameraScanPayload: Sendable {
    var artworkData: Data
    var artworkImage: CGImage
    var rectifiedCard: CGImage
    var extractionImages: [CGImage]
    var barcodes: [String]
    var detectedTemplate: CardTemplate
    var stackedFrameCount: Int

    init(
        artworkData: Data,
        artworkImage: CGImage,
        rectifiedCard: CGImage,
        extractionImages: [CGImage]? = nil,
        barcodes: [String],
        detectedTemplate: CardTemplate = .barcode,
        stackedFrameCount: Int
    ) {
        self.artworkData = artworkData
        self.artworkImage = artworkImage
        self.rectifiedCard = rectifiedCard
        self.extractionImages = extractionImages ?? [rectifiedCard]
        self.barcodes = barcodes
        self.detectedTemplate = detectedTemplate
        self.stackedFrameCount = stackedFrameCount
    }
}

struct CameraLiveTrackingState: Equatable, Sendable {
    var cue: CardScanCue
    var detectedOutline: CardOutline?
    var videoFrameSize: CGSize
    var holdProgress: Double
}

private enum CameraScannerPreferences {
    private static let selectedDeviceKey = "cameraScannerDeviceID"

    static var selectedDeviceID: String? {
        get { UserDefaults.standard.string(forKey: selectedDeviceKey) }
        set {
            if let newValue, !newValue.isEmpty {
                UserDefaults.standard.set(newValue, forKey: selectedDeviceKey)
            } else {
                UserDefaults.standard.removeObject(forKey: selectedDeviceKey)
            }
        }
    }
}

@MainActor
final class CameraCardScanner: ObservableObject {
    @Published private(set) var availability: CameraAvailability = .starting
    @Published private(set) var scanCue: CardScanCue = .align
    @Published private(set) var detectedOutline: CardOutline?
    @Published private(set) var videoFrameSize: CGSize = .zero
    @Published private(set) var holdProgress: Double = 0
    @Published private(set) var availableDevices: [CameraDeviceOption] = []
    @Published private(set) var selectedDeviceID: String?
    @Published private(set) var activeZoom: CGFloat = builtInCardCameraZoom
    @Published private(set) var isUsingBuiltInFrontCamera = true
    @Published private(set) var mode: CameraScanMode = .barcodeAndArtwork

    let session: AVCaptureSession
    var onDetected: ((CameraScanPayload) -> Void)?

    private let engine: CameraEngine

    init() {
        let engine = CameraEngine()
        self.engine = engine
        self.session = engine.session
        engine.onAvailability = { [weak self] availability in
            self?.availability = availability
        }
        engine.onDetected = { [weak self] payload in
            self?.onDetected?(payload)
        }
        engine.onTracking = { [weak self] tracking in
            self?.scanCue = tracking.cue
            self?.detectedOutline = tracking.detectedOutline
            self?.videoFrameSize = tracking.videoFrameSize
            self?.holdProgress = tracking.holdProgress
        }
        engine.onDevicesChanged = { [weak self] devices, active in
            self?.availableDevices = devices
            self?.selectedDeviceID = active?.id
            self?.activeZoom = active?.defaultZoom ?? builtInCardCameraZoom
            self?.isUsingBuiltInFrontCamera = active?.isBuiltInFront ?? true
        }
    }

    func updatePreviewSize(_ size: CGSize) {
        engine.updatePreviewSize(size)
    }

    func selectDevice(id: String) {
        CameraScannerPreferences.selectedDeviceID = id
        engine.selectDevice(id: id)
    }

    func start(mode: CameraScanMode = .barcodeAndArtwork) {
        self.mode = mode
        scanCue = .align
        detectedOutline = nil
        holdProgress = 0
        engine.start(preferredDeviceID: CameraScannerPreferences.selectedDeviceID, mode: mode)
    }

    func resume(mode: CameraScanMode) {
        self.mode = mode
        scanCue = .align
        detectedOutline = nil
        holdProgress = 0
        engine.resume(mode: mode)
    }

    func pauseForReview() {
        detectedOutline = nil
        holdProgress = 0
        engine.pause()
    }

    func triggerManualCapture() {
        engine.requestManualCapture()
    }

    func stop() {
        onDetected = nil
        engine.stop()
    }
}

/// Digital magnification for built-in wide-angle MacBook webcams so cards can be held inside
/// the camera's sharp hyperfocal range. Continuity Camera and external autofocus webcams use 1×.
let builtInCardCameraZoom: CGFloat = 1.6

func encodePNGData(from image: CGImage) -> Data? {
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else {
        return nil
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return output as Data
}

private final class CameraEngine: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()

    var onAvailability: (@Sendable @MainActor (CameraAvailability) -> Void)?
    var onDetected: (@Sendable @MainActor (CameraScanPayload) -> Void)?
    var onTracking: (@Sendable @MainActor (CameraLiveTrackingState) -> Void)?
    var onDevicesChanged: (@Sendable @MainActor ([CameraDeviceOption], CameraDeviceOption?) -> Void)?

    /// ~15 Hz analysis gives responsive live quad tracking and gathers a 6-frame stack in ~0.4 s.
    private let sampleInterval = 0.065
    private let requiredBurstFrames = 6
    private let minTenengradSharpness = 18.0
    private let maxMotionMAD = 8.5
    private let maxGlareFraction = 0.055

    private let sessionQueue = DispatchQueue(label: "app.loyaltybase.camera.session")
    private let sampleQueue = DispatchQueue(label: "app.loyaltybase.camera.samples")
    private let context = CIContext(options: [
        .cacheIntermediates: false,
        .workingColorSpace: CGColorSpace(name: CGColorSpace.linearSRGB) ?? CGColorSpaceCreateDeviceRGB(),
        .outputColorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
    ])
    private let output = AVCaptureVideoDataOutput()
    private let stateLock = NSLock()
    private var previewSize = CGSize.zero
    private var activeDevice: AVCaptureDevice?
    private var activeInput: AVCaptureDeviceInput?
    private var activeZoom: CGFloat = builtInCardCameraZoom
    private var activeMode: CameraScanMode = .barcodeAndArtwork
    private var outputAdded = false
    private var lastSampleTime = 0.0
    private var acceptFrames = true
    private var manualCaptureRequested = false
    private var resetBurst = true

    // Sample-queue-only state
    private var previousLuma: GuideLuma?
    private var burstSamples: [CardBurstSample] = []
    private var lastPublishedTracking: CameraLiveTrackingState?

    private var savedCenterStageEnabled: Bool?
    private var savedCenterStageControlMode: AVCaptureDevice.CenterStageControlMode?

    func updatePreviewSize(_ size: CGSize) {
        stateLock.lock()
        previewSize = size
        stateLock.unlock()
    }

    func start(preferredDeviceID: String?, mode: CameraScanMode) {
        stateLock.lock()
        activeMode = mode
        acceptFrames = true
        manualCaptureRequested = false
        resetBurst = true
        stateLock.unlock()
        sessionQueue.async { [weak self] in
            self?.startOnSessionQueue(preferredDeviceID: preferredDeviceID)
        }
    }

    func resume(mode: CameraScanMode) {
        stateLock.lock()
        activeMode = mode
        acceptFrames = true
        manualCaptureRequested = false
        resetBurst = true
        stateLock.unlock()
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    func pause() {
        stateLock.lock()
        acceptFrames = false
        manualCaptureRequested = false
        resetBurst = true
        stateLock.unlock()
    }

    func requestManualCapture() {
        stateLock.lock()
        if acceptFrames {
            manualCaptureRequested = true
        }
        stateLock.unlock()
    }

    func selectDevice(id: String) {
        stateLock.lock()
        resetBurst = true
        stateLock.unlock()
        sessionQueue.async { [weak self] in
            self?.configureAndRun(preferredDeviceID: id)
        }
    }

    func stop() {
        stateLock.lock()
        acceptFrames = false
        manualCaptureRequested = false
        stateLock.unlock()
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
            self.output.setSampleBufferDelegate(nil, queue: nil)
            self.restoreCenterStageIfNeeded()
        }
    }

    private func startOnSessionQueue(preferredDeviceID: String?) {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndRun(preferredDeviceID: preferredDeviceID)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard let engine = self else { return }
                engine.sessionQueue.async {
                    if granted {
                        engine.configureAndRun(preferredDeviceID: preferredDeviceID)
                    } else {
                        engine.publish(.denied)
                    }
                }
            }
        case .denied, .restricted:
            publish(.denied)
        @unknown default:
            publish(.failed)
        }
    }

    private let logger = Logger(subsystem: "app.loyaltybase.LoyaltyBase", category: "CameraScanner")

    private func configureAndRun(preferredDeviceID: String?) {
        let devices = discoverCameras()
        let options = devices.map(cameraOption(for:))
        guard !devices.isEmpty else {
            publishDevices(options, active: nil)
            publish(.unavailable)
            return
        }

        // Order candidates: preferred device first (if present), then remaining cameras as fallback.
        var orderedDevices: [AVCaptureDevice] = []
        if let preferredID = preferredDeviceID,
           let preferred = devices.first(where: { $0.uniqueID == preferredID }) {
            orderedDevices.append(preferred)
        }
        for device in devices where !orderedDevices.contains(where: { $0.uniqueID == device.uniqueID }) {
            orderedDevices.append(device)
        }

        for device in orderedDevices {
            if tryConfigureAndStart(device: device, allOptions: options) {
                return
            }
        }
        publish(.failed)
    }

    private func tryConfigureAndStart(device: AVCaptureDevice, allOptions: [CameraDeviceOption]) -> Bool {
        let chosenOption = cameraOption(for: device)
        let needsReconfigure = activeDevice?.uniqueID != device.uniqueID || !outputAdded

        if needsReconfigure {
            session.beginConfiguration()
            // Always reset to a universally supported preset BEFORE adding input, because
            // canSetSessionPreset(.hd4K3840x2160) returns true on an empty session and would
            // cause canAddInput() to reject 1080p/720p cameras.
            if session.canSetSessionPreset(.high) {
                session.sessionPreset = .high
            }

            if let existingInput = activeInput {
                session.removeInput(existingInput)
                activeInput = nil
                activeDevice = nil
            }
            do {
                let input = try AVCaptureDeviceInput(device: device)
                guard session.canAddInput(input) else {
                    logger.error("Cannot add input for camera \(device.localizedName, privacy: .public)")
                    session.commitConfiguration()
                    return false
                }
                session.addInput(input)
                activeInput = input
                activeDevice = device

                if !outputAdded {
                    guard session.canAddOutput(output) else {
                        logger.error("Cannot add video output for camera \(device.localizedName, privacy: .public)")
                        session.commitConfiguration()
                        return false
                    }
                    output.videoSettings = [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                    ]
                    output.alwaysDiscardsLateVideoFrames = true
                    session.addOutput(output)
                    outputAdded = true
                }

                // Now that the device input is attached, pick the highest preset this camera supports.
                if session.canSetSessionPreset(.hd4K3840x2160) {
                    session.sessionPreset = .hd4K3840x2160
                } else if session.canSetSessionPreset(.hd1920x1080) {
                    session.sessionPreset = .hd1920x1080
                } else if session.canSetSessionPreset(.hd1280x720) {
                    session.sessionPreset = .hd1280x720
                } else if session.canSetSessionPreset(.high) {
                    session.sessionPreset = .high
                }

                if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
                    connection.automaticallyAdjustsVideoMirroring = false
                    connection.isVideoMirrored = false
                }
                session.commitConfiguration()
                configureDeviceOptics(device)
            } catch {
                logger.error("Failed to create input for \(device.localizedName, privacy: .public): \(error.localizedDescription, privacy: .public)")
                session.commitConfiguration()
                return false
            }
        }

        disableCenterStageForScanning(on: device)
        stateLock.lock()
        activeZoom = chosenOption.defaultZoom
        stateLock.unlock()
        publishDevices(allOptions, active: chosenOption)

        output.setSampleBufferDelegate(self, queue: sampleQueue)
        if !session.isRunning {
            session.startRunning()
        }
        guard session.isRunning else {
            logger.error("AVCaptureSession did not start for \(device.localizedName, privacy: .public)")
            return false
        }
        publish(.ready)
        return true
    }

    private func discoverCameras() -> [AVCaptureDevice] {
        let types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .external, .continuityCamera]
        let discovered = AVCaptureDevice.DiscoverySession(
            deviceTypes: types,
            mediaType: .video,
            position: .unspecified
        ).devices
        // Prefer built-in or wired external cameras by default so scanning starts instantly;
        // Continuity Camera remains one click away in the camera picker.
        return discovered.sorted { lhs, rhs in
            devicePriority(lhs.deviceType) < devicePriority(rhs.deviceType)
        }
    }

    private func devicePriority(_ type: AVCaptureDevice.DeviceType) -> Int {
        if type == .builtInWideAngleCamera { return 0 }
        if type == .external { return 1 }
        return 2
    }

    private func cameraOption(for device: AVCaptureDevice) -> CameraDeviceOption {
        let isBuiltIn = device.deviceType == .builtInWideAngleCamera
        return CameraDeviceOption(
            id: device.uniqueID,
            name: device.localizedName,
            isBuiltInFront: isBuiltIn,
            defaultZoom: isBuiltIn ? builtInCardCameraZoom : 1.0
        )
    }

    private func configureDeviceOptics(_ device: AVCaptureDevice) {
        guard (try? device.lockForConfiguration()) != nil else { return }
        defer { device.unlockForConfiguration() }

        let center = CGPoint(x: 0.5, y: 0.5)
        if device.isFocusPointOfInterestSupported {
            device.focusPointOfInterest = center
        }
        if device.isFocusModeSupported(.continuousAutoFocus) {
            device.focusMode = .continuousAutoFocus
        }
        if device.isExposurePointOfInterestSupported {
            device.exposurePointOfInterest = center
        }
        if device.isExposureModeSupported(.continuousAutoExposure) {
            device.exposureMode = .continuousAutoExposure
        }
        if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
            device.whiteBalanceMode = .continuousAutoWhiteBalance
        }
    }

    private func disableCenterStageForScanning(on device: AVCaptureDevice) {
        guard device.activeFormat.isCenterStageSupported else { return }
        if savedCenterStageControlMode == nil {
            savedCenterStageControlMode = AVCaptureDevice.centerStageControlMode
            savedCenterStageEnabled = AVCaptureDevice.isCenterStageEnabled
        }
        AVCaptureDevice.centerStageControlMode = .cooperative
        AVCaptureDevice.isCenterStageEnabled = false
    }

    private func restoreCenterStageIfNeeded() {
        if let previousMode = savedCenterStageControlMode {
            AVCaptureDevice.centerStageControlMode = previousMode
            if let previousEnabled = savedCenterStageEnabled, previousMode != .user {
                AVCaptureDevice.isCenterStageEnabled = previousEnabled
            }
            savedCenterStageControlMode = nil
            savedCenterStageEnabled = nil
        }
    }

    private func publish(_ availability: CameraAvailability) {
        let callback = onAvailability
        Task { @MainActor in
            callback?(availability)
        }
    }

    private func publishDevices(_ options: [CameraDeviceOption], active: CameraDeviceOption?) {
        let callback = onDevicesChanged
        Task { @MainActor in
            callback?(options, active)
        }
    }

    private func publishTracking(_ state: CameraLiveTrackingState) {
        if let last = lastPublishedTracking, last == state { return }
        lastPublishedTracking = state
        let callback = onTracking
        Task { @MainActor in
            callback?(state)
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let now = CFAbsoluteTimeGetCurrent()
        stateLock.lock()
        let accepting = acceptFrames
        let size = previewSize
        let zoom = activeZoom
        let mode = activeMode
        let device = activeDevice
        let manual = manualCaptureRequested
        let due = manual || (now - lastSampleTime >= sampleInterval)
        let shouldReset = resetBurst
        if accepting, due, size.width > 1, size.height > 1 {
            lastSampleTime = now
            if manual {
                manualCaptureRequested = false
            }
            if shouldReset {
                resetBurst = false
            }
        }
        stateLock.unlock()

        guard accepting, due, size.width > 1, size.height > 1 else { return }
        if shouldReset {
            previousLuma = nil
            burstSamples.removeAll()
        }

        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let videoSize = CGSize(width: width, height: height)
        let guide = cardGuideRect(in: size)
        let fullGuideRect = fullFrameGuideRect(
            videoPixelSize: videoSize,
            viewSize: size,
            guideRect: guide,
            zoom: zoom
        )
        guard !fullGuideRect.isNull, fullGuideRect.width >= 32, fullGuideRect.height >= 32 else { return }

        let source = CIImage(cvPixelBuffer: buffer)
        let fullBounds = CGRect(origin: .zero, size: videoSize)
        guard let fullImage = context.createCGImage(source, from: fullBounds) else { return }

        // Manual shutter escape hatch: capture immediately using detected outline or guide rect
        if manual {
            performManualCapture(fullImage: fullImage, guideRect: fullGuideRect, videoSize: videoSize)
            return
        }

        // Wait until autofocus/exposure/white-balance finish hunting
        if let device, device.isAdjustingFocus || device.isAdjustingExposure || device.isAdjustingWhiteBalance {
            burstSamples.removeAll()
            previousLuma = nil
            publishTracking(CameraLiveTrackingState(
                cue: .align,
                detectedOutline: nil,
                videoFrameSize: videoSize,
                holdProgress: 0
            ))
            return
        }

        let expandedGuide = fullGuideRect.insetBy(dx: -fullGuideRect.width * 0.14, dy: -fullGuideRect.height * 0.14)
        let barcodes: [LocatedBarcode]
        if mode == .barcodeAndArtwork {
            barcodes = locateBarcodes(in: fullImage).filter {
                expandedGuide.contains(CGPoint(x: $0.bounds.midX, y: $0.bounds.midY))
            }
        } else {
            barcodes = []
        }

        let candidates = detectCardOutlines(in: fullImage)
        let requireBarcode = (mode == .barcodeAndArtwork)
        let selectedOutline = selectCardOutline(
            candidates,
            imageSize: videoSize,
            barcodeRects: barcodes.map(\.bounds),
            guideRect: fullGuideRect,
            barcodeQuads: barcodes.map(\.corners),
            requireBarcode: requireBarcode
        )

        guard let outline = selectedOutline else {
            burstSamples.removeAll()
            previousLuma = nil
            let cue = cardScanCue(
                selectedOutline: nil,
                rawCandidates: candidates,
                guideRect: fullGuideRect
            )
            publishTracking(CameraLiveTrackingState(
                cue: cue,
                detectedOutline: nil,
                videoFrameSize: videoSize,
                holdProgress: 0
            ))
            return
        }

        let cardBox = outline.boundingBox.integral.intersection(fullBounds)
        guard !cardBox.isNull, cardBox.width >= 32, cardBox.height >= 32,
              let cardRegion = fullImage.cropping(to: cardBox),
              let luma = guideLuma(from: cardRegion) else {
            burstSamples.removeAll()
            return
        }

        let sharpness = tenengradSharpness(luma)
        let motion: Double
        if let prev = previousLuma, prev.width == luma.width, prev.height == luma.height {
            motion = meanAbsoluteDifference(luma, prev) ?? .greatestFiniteMagnitude
        } else {
            motion = 0
        }
        previousLuma = luma

        let localBarcodeRects = barcodes.map { $0.bounds.offsetBy(dx: -cardBox.minX, dy: -cardBox.minY) }
        let glare = artworkGlareFraction(in: cardRegion, excluding: localBarcodeRects)

        let isMoving = motion > maxMotionMAD
        let isSharp = sharpness >= minTenengradSharpness

        if glare > maxGlareFraction || isMoving || !isSharp {
            burstSamples.removeAll()
            let cue = cardScanCue(
                selectedOutline: outline,
                rawCandidates: candidates,
                guideRect: fullGuideRect,
                glareFraction: glare,
                isMoving: isMoving,
                isSharp: isSharp,
                burstProgress: 0,
                maxGlareFraction: maxGlareFraction
            )
            publishTracking(CameraLiveTrackingState(
                cue: cue,
                detectedOutline: outline,
                videoFrameSize: videoSize,
                holdProgress: 0
            ))
            return
        }

        burstSamples.append(CardBurstSample(
            image: fullImage,
            outline: outline,
            sharpness: sharpness,
            glareFraction: glare,
            barcodes: barcodes
        ))

        // Check corner stability across the burst; if corners shifted noticeably, restart from latest frame
        if burstSamples.count >= 2 {
            let spread = outlineMaxSpread(burstSamples.map(\.outline))
            if spread > max(10.0, cardBox.width * 0.025) {
                burstSamples = [burstSamples.last!]
            }
        }

        let progress = min(1.0, Double(burstSamples.count) / Double(requiredBurstFrames))
        let cue = cardScanCue(
            selectedOutline: outline,
            rawCandidates: candidates,
            guideRect: fullGuideRect,
            glareFraction: glare,
            isMoving: false,
            isSharp: true,
            burstProgress: progress,
            maxGlareFraction: maxGlareFraction
        )
        publishTracking(CameraLiveTrackingState(
            cue: cue,
            detectedOutline: outline,
            videoFrameSize: videoSize,
            holdProgress: progress
        ))

        guard burstSamples.count >= requiredBurstFrames else { return }

        let capturedBurst = burstSamples
        burstSamples.removeAll()
        previousLuma = nil

        guard let merged = mergeCardBurst(capturedBurst, maxFramesToStack: 4, maxLongSide: 1400),
              let card = extractCardArtwork(fromBurst: merged, applyTextDetailMask: true),
              let png = encodePNGData(from: card.image) else {
            return
        }

        deliverCapture(
            CameraScanPayload(
                artworkData: png,
                artworkImage: card.image,
                rectifiedCard: card.rectifiedCard,
                barcodes: card.barcodes,
                detectedTemplate: card.detectedTemplate,
                stackedFrameCount: merged.stackedFrameCount
            )
        )
    }

    private func performManualCapture(fullImage: CGImage, guideRect: CGRect, videoSize: CGSize) {
        burstSamples.removeAll()
        previousLuma = nil

        let expandedGuide = guideRect.insetBy(dx: -guideRect.width * 0.14, dy: -guideRect.height * 0.14)
        let barcodes = locateBarcodes(in: fullImage).filter {
            expandedGuide.contains(CGPoint(x: $0.bounds.midX, y: $0.bounds.midY))
        }
        let candidates = detectCardOutlines(in: fullImage)
        let outline = selectCardOutline(
            candidates,
            imageSize: videoSize,
            barcodeRects: barcodes.map(\.bounds),
            guideRect: guideRect,
            barcodeQuads: barcodes.map(\.corners),
            requireBarcode: false,
            minGuideAreaFraction: 0.25,
            maxSkewDegrees: 28.0
        ) ?? CardOutline(rect: guideRect)

        guard let extracted = extractCardArtwork(
            fullImage,
            outline: outline,
            barcodeRects: barcodes.map(\.bounds),
            barcodeQuads: barcodes.map(\.corners),
            applyTextDetailMask: true
        ), let png = encodePNGData(from: extracted.artwork) else { return }

        let mergedCodes = mergeDetectedCodes(
            preferred: barcodes.map(\.detectedCode),
            decoded: detectCardCodes(in: extracted.rectifiedCard)
        )

        deliverCapture(
            CameraScanPayload(
                artworkData: png,
                artworkImage: extracted.artwork,
                rectifiedCard: extracted.rectifiedCard,
                barcodes: mergedCodes.map(\.payload),
                detectedTemplate: mergedCodes.first?.template ?? .barcode,
                stackedFrameCount: 1
            )
        )
    }

    private func deliverCapture(_ payload: CameraScanPayload) {
        stateLock.lock()
        let stillAccepting = acceptFrames
        if stillAccepting {
            acceptFrames = false
        }
        stateLock.unlock()
        guard stillAccepting else { return }

        let callback = onDetected
        Task { @MainActor in
            callback?(payload)
        }
    }
}
