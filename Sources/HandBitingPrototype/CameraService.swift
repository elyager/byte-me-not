import AppKit
@preconcurrency import AVFoundation
import Combine
import Foundation
import os

@MainActor
final class CameraService: NSObject, ObservableObject {
    @Published private(set) var detectionResult: DetectionResult = .empty
    @Published private(set) var behaviorSnapshot: BehaviorSnapshot = .initial
    @Published private(set) var authorizationStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @Published private(set) var statusText: String = "Idle"
    @Published private(set) var isAlerting = false
    @Published private(set) var monitoringSnapshot: MonitoringSnapshot = .suspended
    @Published private(set) var systemContext: SystemContextSnapshot = .initial
    @Published private(set) var currentTargetFPS: Double = CameraService.idleProcessingFPS
    @Published var behaviorTuning: BehaviorTuning = .default
    let visionOrientation: CGImagePropertyOrientation = .leftMirrored
    @Published var isPreviewMirrored: Bool = true

    nonisolated static let idleProcessingFPS: Double = 1.5
    nonisolated static let activeProcessingFPS: Double = 7.0

    nonisolated(unsafe) let session = AVCaptureSession()

    private nonisolated(unsafe) let visionProcessor = VisionProcessor()
    private let behaviorEngine = BehaviorEngine()
    private let soundAlertManager = SoundAlertManager()
    private let alertOverlayManager = AlertOverlayManager()
    private let monitoringScheduler = MonitoringScheduler()
    private let contextMonitor = SystemContextMonitor()
    private nonisolated let sessionQueue = DispatchQueue(label: "camera.session.queue")
    private nonisolated let visionQueue = DispatchQueue(label: "camera.vision.queue")
    private nonisolated let frameThrottleLock = OSAllocatedUnfairLock(initialState: FrameThrottleState(
        targetInterval: 1.0 / CameraService.idleProcessingFPS,
        lastProcessedTimestamp: 0
    ))

    private struct FrameThrottleState: Sendable {
        var targetInterval: CFTimeInterval
        var lastProcessedTimestamp: CFTimeInterval
    }

    private nonisolated(unsafe) var isConfigured = false
    private nonisolated(unsafe) weak var videoOutput: AVCaptureVideoDataOutput?
    private var sessionObservers: [NSObjectProtocol] = []

    override init() {
        super.init()
        systemContext = contextMonitor.snapshot

        monitoringScheduler.secondsSinceLastUserInput = { [weak contextMonitor] in
            contextMonitor?.secondsSinceLastUserInput() ?? .greatestFiniteMagnitude
        }

        monitoringScheduler.onSnapshotChange = { [weak self] snapshot in
            guard let self else { return }
            self.monitoringSnapshot = snapshot
            switch snapshot.phase {
            case .monitoring:
                self.statusText = snapshot.isExtended ? "Monitoring (Extended)" : "Monitoring"
            case .resting:
                self.statusText = "Resting (Battery Saver)"
                self.resetDetectionState()
            case .away:
                self.statusText = "Away (Camera Off)"
                self.resetDetectionState()
            case .paused:
                self.statusText = snapshot.pauseReason.map { "Paused: \($0)" } ?? "Paused"
                self.resetDetectionState()
            case .suspended:
                self.statusText = "Stopped"
                self.resetDetectionState()
            }
        }

        monitoringScheduler.onMonitoringActiveChange = { [weak self] isActive in
            guard let self else { return }
            if isActive {
                self.configureIfNeededAndStart()
            } else {
                self.pauseCameraForInactiveWindow()
            }
        }

        contextMonitor.onSnapshotChange = { [weak self] context in
            guard let self else { return }
            self.systemContext = context
            self.monitoringScheduler.updateContext(context)
        }

        registerSessionInterruptionObservers()
        registerAppTerminationObserver()
    }

    func start() {
        contextMonitor.start()
        systemContext = contextMonitor.snapshot

        switch authorizationStatus {
        case .authorized:
            monitoringScheduler.start(with: contextMonitor.snapshot)
        case .notDetermined:
            requestAccessAndStart()
        case .denied, .restricted:
            statusText = "Camera access denied"
        @unknown default:
            statusText = "Unknown camera permission state"
        }
    }

    func stop() {
        monitoringScheduler.stop()
        contextMonitor.stop()
        resetDetectionState()
        monitoringSnapshot = .suspended
        statusText = "Stopped"
        sessionQueue.async { [session] in
            if session.isRunning {
                session.stopRunning()
            }
        }
    }

    func stopSynchronously() {
        monitoringScheduler.stop()
        contextMonitor.stop()
        resetDetectionState()
        monitoringSnapshot = .suspended
        statusText = "Stopped"
        sessionQueue.sync { [session] in
            if session.isRunning {
                session.stopRunning()
            }
        }
    }

    func applyBehaviorTuning() {
        behaviorEngine.tuning = behaviorTuning
        behaviorEngine.reset()
        behaviorSnapshot = .initial
        stopAlerting()
        setProcessingFPS(Self.idleProcessingFPS)
    }

    func setPreviewMirrored(_ mirrored: Bool) {
        isPreviewMirrored = mirrored
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.videoOutput?.connection(with: .video).map {
                if $0.isVideoMirroringSupported {
                    $0.automaticallyAdjustsVideoMirroring = false
                    $0.isVideoMirrored = mirrored
                }
            }
        }
    }

    private func resetDetectionState() {
        stopAlerting()
        behaviorEngine.reset()
        behaviorSnapshot = .initial
        detectionResult = .empty
        setProcessingFPS(Self.idleProcessingFPS)
        frameThrottleLock.withLock { $0.lastProcessedTimestamp = 0 }
    }

    private func setProcessingFPS(_ fps: Double) {
        currentTargetFPS = fps
        let interval = 1.0 / max(0.5, fps)
        frameThrottleLock.withLock { $0.targetInterval = interval }
    }

    private func registerAppTerminationObserver() {
        sessionObservers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.stopSynchronously()
                }
            }
        )
    }

    private func registerSessionInterruptionObservers() {
        let center = NotificationCenter.default
        sessionObservers.append(
            center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.contextMonitor.setCameraInterrupted(true)
                }
            }
        )
        sessionObservers.append(
            center.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.contextMonitor.setCameraInterrupted(false)
                }
            }
        )
    }

    private func requestAccessAndStart() {
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            Task { @MainActor in
                guard let self else { return }
                self.authorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
                if granted {
                    self.monitoringScheduler.start(with: self.contextMonitor.snapshot)
                } else {
                    self.statusText = "Camera access denied"
                }
            }
        }
    }

    private func configureIfNeededAndStart() {
        let mirrored = isPreviewMirrored
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if !self.isConfigured {
                self.configureSession(mirrored: mirrored)
            }
            if self.isConfigured, !self.session.isRunning {
                self.session.startRunning()
            }
            let configured = self.isConfigured
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !configured {
                    self.statusText = "Configuration failed"
                }
            }
        }
    }

    private func updateAlertState(for snapshot: BehaviorSnapshot) {
        switch snapshot.state {
        case .likelyContact:
            startAlerting()
        case .idle, .nearMouth:
            stopAlerting()
        }
    }

    private func startAlerting() {
        soundAlertManager.startAlerting()
        alertOverlayManager.show()
        isAlerting = soundAlertManager.isAlerting
    }

    private func stopAlerting() {
        soundAlertManager.stopAlerting()
        alertOverlayManager.hide()
        isAlerting = soundAlertManager.isAlerting
    }

    private func pauseCameraForInactiveWindow() {
        sessionQueue.async { [session] in
            if session.isRunning {
                session.stopRunning()
            }
        }
    }

    private nonisolated func configureSession(mirrored: Bool) {
        session.beginConfiguration()
        session.sessionPreset = .vga640x480

        defer {
            session.commitConfiguration()
        }

        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) ??
                AVCaptureDevice.default(for: .video) else {
            return
        }

        do {
            try device.lockForConfiguration()
            if device.activeFormat.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= 10 && $0.maxFrameRate >= 10 }) {
                device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 10)
                device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 10)
            }
            device.unlockForConfiguration()
        } catch {
            // continue with defaults
        }

        guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
            return
        }
        session.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        ]
        output.setSampleBufferDelegate(self, queue: visionQueue)

        guard session.canAddOutput(output) else {
            return
        }
        session.addOutput(output)
        videoOutput = output

        if let connection = output.connection(with: .video) {
            connection.isEnabled = true
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = mirrored
            }
        }

        isConfigured = true
    }

    private func handleDetectionResult(_ result: DetectionResult) {
        guard monitoringSnapshot.phase == .monitoring else { return }

        detectionResult = result
        let snapshot = behaviorEngine.process(result)
        behaviorSnapshot = snapshot
        updateAlertState(for: snapshot)

        // Adaptive FPS: idle at 1.5 FPS, escalate to 7 FPS when hand approaches mouth or alert is active.
        let shouldEscalate = snapshot.state != .idle || result.handNearMouthScore >= 0.30
        let desiredFPS = shouldEscalate ? Self.activeProcessingFPS : Self.idleProcessingFPS
        if currentTargetFPS != desiredFPS {
            setProcessingFPS(desiredFPS)
        }

        monitoringScheduler.reportDetection(
            faceVisible: result.faceBoundingBox != nil,
            isSuspicious: snapshot.state == .nearMouth || result.handNearMouthScore >= 0.40,
            isAlerting: isAlerting
        )
    }
}

extension CameraService: AVCaptureVideoDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        let shouldProcess = frameThrottleLock.withLock { state -> Bool in
            if state.lastProcessedTimestamp == 0 || (timestamp - state.lastProcessedTimestamp) >= state.targetInterval {
                state.lastProcessedTimestamp = timestamp
                return true
            }
            return false
        }

        guard shouldProcess else { return }

        let result = visionProcessor.process(sampleBuffer: sampleBuffer, orientation: visionOrientation)

        Task { @MainActor [weak self] in
            self?.handleDetectionResult(result)
        }
    }
}
