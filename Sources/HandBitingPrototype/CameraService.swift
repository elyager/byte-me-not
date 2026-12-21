import AppKit
@preconcurrency import AVFoundation
import ByteMeNotCore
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
    @Published private(set) var appliedBehaviorTuning: BehaviorTuning = .default
    let visionOrientation: CGImagePropertyOrientation = .up
    @Published var isPreviewMirrored: Bool = true
    @Published var isSoundEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isSoundEnabled, forKey: Self.soundEnabledDefaultsKey)
            if isSoundEnabled {
                if isAlerting {
                    soundAlertManager.startAlerting()
                }
            } else {
                soundAlertManager.stopAlerting()
            }
        }
    }
    @Published var isContinuousOnBattery: Bool {
        didSet {
            UserDefaults.standard.set(isContinuousOnBattery, forKey: Self.continuousOnBatteryDefaultsKey)
            contextMonitor.setContinuousOnBattery(isContinuousOnBattery)
        }
    }
    let biteLogStore: BiteLogStore

    private static let soundEnabledDefaultsKey = "soundAlertsEnabled"
    private static let continuousOnBatteryDefaultsKey = "continuousOnBattery"

    nonisolated static let idleProcessingFPS: Double = 1.5
    nonisolated static let activeProcessingFPS: Double = 7.0
    private nonisolated static let desiredHardwareCaptureFPS: Double = 10.0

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
        lastProcessedTimestamp: 0,
        eatingExclusionEnabled: BehaviorTuning.default.eatingExclusionEnabled,
        neutralPoseExclusionEnabled: BehaviorTuning.default.neutralPoseExclusionEnabled,
        classifierMode: BehaviorTuning.default.classifierMode,
        eatingConfidenceThreshold: BehaviorTuning.default.eatingConfidenceThreshold
    ))

    private struct FrameThrottleState: Sendable {
        var targetInterval: CFTimeInterval
        var lastProcessedTimestamp: CFTimeInterval
        var eatingExclusionEnabled: Bool
        var neutralPoseExclusionEnabled: Bool
        var classifierMode: MouthActionClassifierMode
        var eatingConfidenceThreshold: Double
    }

    private nonisolated(unsafe) var isConfigured = false
    private nonisolated(unsafe) var captureDevice: AVCaptureDevice?
    private nonisolated(unsafe) weak var videoOutput: AVCaptureVideoDataOutput?
    private var sessionObservers: [NSObjectProtocol] = []

    init(biteLogStore: BiteLogStore = BiteLogStore()) {
        self.biteLogStore = biteLogStore
        self.isSoundEnabled = UserDefaults.standard.object(forKey: Self.soundEnabledDefaultsKey) as? Bool ?? true
        let continuousOnBattery = UserDefaults.standard.object(forKey: Self.continuousOnBatteryDefaultsKey) as? Bool ?? true
        self.isContinuousOnBattery = continuousOnBattery
        super.init()
        contextMonitor.setContinuousOnBattery(continuousOnBattery)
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
        appliedBehaviorTuning = behaviorTuning
        behaviorEngine.reset()
        behaviorSnapshot = .initial
        stopAlerting()
        setProcessingFPS(Self.idleProcessingFPS)
        let tuning = behaviorTuning
        frameThrottleLock.withLock {
            $0.eatingExclusionEnabled = tuning.eatingExclusionEnabled
            $0.neutralPoseExclusionEnabled = tuning.neutralPoseExclusionEnabled
            $0.classifierMode = tuning.classifierMode
            $0.eatingConfidenceThreshold = tuning.eatingConfidenceThreshold
        }
    }

    func setPreviewMirrored(_ mirrored: Bool) {
        isPreviewMirrored = mirrored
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
                if let device = self.captureDevice {
                    self.applyHardwareFrameRateCap(to: device)
                }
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
        if snapshot.state == .likelyContact {
            if biteLogStore.activeEntryID(for: .handBiting) == nil {
                biteLogStore.recordEventStarted(.handBiting, score: snapshot.smoothedScore)
            } else {
                biteLogStore.updateActiveEvent(.handBiting, score: snapshot.smoothedScore)
            }
        } else {
            biteLogStore.recordEventEnded(.handBiting)
        }

        if snapshot.isTooClose {
            if biteLogStore.activeEntryID(for: .tooClose) == nil {
                biteLogStore.recordEventStarted(.tooClose, score: snapshot.smoothedFaceScale)
            } else {
                biteLogStore.updateActiveEvent(.tooClose, score: snapshot.smoothedFaceScale)
            }
        } else {
            biteLogStore.recordEventEnded(.tooClose)
        }

        if let reason = snapshot.activeAlertReason {
            startAlerting(reason: reason)
        } else {
            stopAlerting()
        }
    }

    private func startAlerting(reason: AlertReason) {
        if isSoundEnabled {
            soundAlertManager.startAlerting()
        }
        alertOverlayManager.show(reason: reason)
        isAlerting = true
    }

    private func stopAlerting() {
        biteLogStore.recordAllActiveEventsEnded()
        soundAlertManager.stopAlerting()
        alertOverlayManager.hide()
        isAlerting = false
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

        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) ??
                AVCaptureDevice.default(for: .video) else {
            session.commitConfiguration()
            return
        }

        guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
            session.commitConfiguration()
            return
        }
        session.addInput(input)
        captureDevice = device

        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        ]
        output.setSampleBufferDelegate(self, queue: visionQueue)

        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            return
        }
        session.addOutput(output)
        videoOutput = output

        if let connection = output.connection(with: .video) {
            connection.isEnabled = true
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            }
        }

        session.commitConfiguration()
        applyHardwareFrameRateCap(to: device)
        isConfigured = true
    }

    private nonisolated func applyHardwareFrameRateCap(to device: AVCaptureDevice) {
        let ranges = device.activeFormat.videoSupportedFrameRateRanges
        guard !ranges.isEmpty else { return }

        let targetFPS = Self.desiredHardwareCaptureFPS
        let targetDuration: CMTime
        if ranges.contains(where: { $0.minFrameRate <= targetFPS && $0.maxFrameRate >= targetFPS }) {
            targetDuration = CMTime(value: 1, timescale: CMTimeScale(targetFPS))
        } else if let lowestAboveTarget = ranges
            .filter({ $0.minFrameRate > targetFPS })
            .min(by: { $0.minFrameRate < $1.minFrameRate }) {
            // Clamp to the camera's lowest supported rate (e.g., 15 FPS on FaceTime HD)
            // instead of falling back to 30 FPS.
            targetDuration = lowestAboveTarget.maxFrameDuration
        } else if let highestBelowTarget = ranges.max(by: { $0.maxFrameRate < $1.maxFrameRate }) {
            targetDuration = highestBelowTarget.minFrameDuration
        } else {
            return
        }

        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }

            let currentMax = device.activeVideoMaxFrameDuration
            if currentMax.isValid, CMTimeCompare(currentMax, targetDuration) < 0 {
                device.activeVideoMaxFrameDuration = targetDuration
                device.activeVideoMinFrameDuration = targetDuration
            } else {
                device.activeVideoMinFrameDuration = targetDuration
                device.activeVideoMaxFrameDuration = targetDuration
            }
        } catch {
            // continue with defaults
        }
    }

    private func handleDetectionResult(_ result: DetectionResult) {
        guard monitoringSnapshot.phase == .monitoring else { return }

        detectionResult = result
        let snapshot = behaviorEngine.process(result)
        behaviorSnapshot = snapshot
        updateAlertState(for: snapshot)

        if snapshot.isEatingSuppressed {
            let remainingSeconds = max(1, Int(ceil(snapshot.eatingCooldownRemaining)))
            let prefix = snapshot.lastSuppressedAction == .neutralPose ? "Neutral" : "Eating"
            statusText = "Monitoring (\(prefix) · \(remainingSeconds)s)"
        } else {
            statusText = monitoringSnapshot.isExtended ? "Monitoring (Extended)" : "Monitoring"
        }

        // Adaptive FPS: idle at 1.5 FPS, escalate to 7 FPS when hand approaches mouth, face is too close, or alert is active.
        let isApproachingTooClose = behaviorEngine.tuning.tooCloseEnabled && (
            snapshot.isTooClose ||
            snapshot.smoothedFaceScale >= behaviorEngine.tuning.tooCloseClearThreshold ||
            result.faceScale >= behaviorEngine.tuning.tooCloseClearThreshold
        )
        let isHardEatingSuppressed = snapshot.isEatingSuppressed && snapshot.lastSuppressedAction != .neutralPose
        let shouldEscalate = isApproachingTooClose || (
            !isHardEatingSuppressed && (snapshot.state != .idle || result.handNearMouthScore >= 0.20)
        )
        let desiredFPS = shouldEscalate ? Self.activeProcessingFPS : Self.idleProcessingFPS
        if currentTargetFPS != desiredFPS {
            setProcessingFPS(desiredFPS)
        }

        monitoringScheduler.reportDetection(
            faceVisible: result.faceBoundingBox != nil,
            isSuspicious: isApproachingTooClose || (
                !snapshot.isEatingSuppressed && (snapshot.state == .nearMouth || result.handNearMouthScore >= 0.40)
            ),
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
        let throttle = frameThrottleLock.withLock { state -> (
            shouldProcess: Bool,
            checkForEating: Bool,
            includeNeutralPose: Bool,
            mode: MouthActionClassifierMode,
            threshold: Double
        ) in
            if state.lastProcessedTimestamp == 0 || (timestamp - state.lastProcessedTimestamp) >= state.targetInterval {
                state.lastProcessedTimestamp = timestamp
                return (
                    true,
                    state.eatingExclusionEnabled,
                    state.neutralPoseExclusionEnabled,
                    state.classifierMode,
                    state.eatingConfidenceThreshold
                )
            }
            return (false, false, false, .auto, BehaviorTuning.default.eatingConfidenceThreshold)
        }

        guard throttle.shouldProcess else { return }

        let result = visionProcessor.process(
            sampleBuffer: sampleBuffer,
            orientation: visionOrientation,
            checkForEating: throttle.checkForEating,
            includeNeutralPose: throttle.includeNeutralPose,
            classifierMode: throttle.mode,
            confidenceThreshold: throttle.threshold
        )

        Task { @MainActor [weak self] in
            self?.handleDetectionResult(result)
        }
    }
}
