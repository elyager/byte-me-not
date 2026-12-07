import AVFoundation
import Combine
import Foundation

final class CameraService: NSObject, ObservableObject, @unchecked Sendable {
    @Published private(set) var detectionResult: DetectionResult = .empty
    @Published private(set) var behaviorSnapshot: BehaviorSnapshot = .initial
    @Published private(set) var authorizationStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @Published private(set) var statusText: String = "Idle"
    @Published private(set) var isAlerting = false
    @Published private(set) var monitoringSnapshot: MonitoringSnapshot = .suspended
    @Published var behaviorTuning: BehaviorTuning = .default
    let visionOrientation: CGImagePropertyOrientation = .leftMirrored
    @Published var isPreviewMirrored: Bool = true

    let session = AVCaptureSession()

    private let visionProcessor = VisionProcessor()
    private let behaviorEngine = BehaviorEngine()
    private let soundAlertManager = SoundAlertManager()
    private let monitoringScheduler = MonitoringScheduler()
    private let sessionQueue = DispatchQueue(label: "camera.session.queue")
    private let visionQueue = DispatchQueue(label: "camera.vision.queue")
    private var isConfigured = false
    private weak var videoOutput: AVCaptureVideoDataOutput?

    override init() {
        super.init()
        monitoringScheduler.onSnapshotChange = { [weak self] snapshot in
            self?.monitoringSnapshot = snapshot
            if snapshot.phase == .monitoring {
                self?.statusText = "Monitoring"
            } else if snapshot.phase == .resting {
                self?.statusText = "Resting"
                self?.stopAlerting()
                self?.behaviorEngine.reset()
                self?.behaviorSnapshot = .initial
            } else {
                self?.statusText = "Idle"
            }
        }
        monitoringScheduler.onMonitoringActiveChange = { [weak self] isActive in
            if isActive {
                self?.configureIfNeededAndStart()
            } else {
                self?.pauseCameraForRestWindow()
            }
        }
    }

    func start() {
        switch authorizationStatus {
        case .authorized:
            monitoringScheduler.start()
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
        stopAlerting()
        behaviorEngine.reset()
        behaviorSnapshot = .initial
        monitoringSnapshot = .suspended
        statusText = "Stopped"
        sessionQueue.async {
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    func applyBehaviorTuning() {
        behaviorEngine.tuning = behaviorTuning
        behaviorEngine.reset()
        behaviorSnapshot = .initial
        stopAlerting()
    }

    func setPreviewMirrored(_ mirrored: Bool) {
        isPreviewMirrored = mirrored
        sessionQueue.async {
            self.videoOutput?.connection(with: .video).map {
                if $0.isVideoMirroringSupported {
                    $0.automaticallyAdjustsVideoMirroring = false
                    $0.isVideoMirrored = mirrored
                }
            }
        }
    }

    private func requestAccessAndStart() {
        AVCaptureDevice.requestAccess(for: .video) { granted in
            DispatchQueue.main.async {
                self.authorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
                if granted {
                    self.monitoringScheduler.start()
                } else {
                    self.statusText = "Camera access denied"
                }
            }
        }
    }

    private func configureIfNeededAndStart() {
        if isConfigured {
            sessionQueue.async {
                if !self.session.isRunning {
                    self.session.startRunning()
                }
            }
            statusText = "Running"
            return
        }

        sessionQueue.async {
            self.configureSession()
            if self.isConfigured, !self.session.isRunning {
                self.session.startRunning()
            }
            DispatchQueue.main.async {
                self.statusText = self.isConfigured ? "Running" : "Configuration failed"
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
        isAlerting = soundAlertManager.isAlerting
    }

    private func stopAlerting() {
        soundAlertManager.stopAlerting()
        isAlerting = soundAlertManager.isAlerting
    }

    private func pauseCameraForRestWindow() {
        sessionQueue.async {
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    private func configureSession() {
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
                connection.isVideoMirrored = isPreviewMirrored
            }
        }

        isConfigured = true
    }
}

extension CameraService: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let result = visionProcessor.process(sampleBuffer: sampleBuffer, orientation: visionOrientation)

        DispatchQueue.main.async {
            self.detectionResult = result
            let snapshot = self.behaviorEngine.process(result)
            self.behaviorSnapshot = snapshot
            self.updateAlertState(for: snapshot)
        }
    }
}
