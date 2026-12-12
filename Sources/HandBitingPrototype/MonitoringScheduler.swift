import Foundation

enum MonitoringPhase: String, Sendable {
    case monitoring
    case resting
    case away
    case paused
    case suspended
}

struct MonitoringSnapshot: Sendable, Equatable {
    var phase: MonitoringPhase
    var secondsRemaining: Int?
    var cycleIndex: Int
    var powerProfile: PowerProfile
    var pauseReason: String?
    var noFaceSeconds: Int
    var awayThresholdSeconds: Int
    var isExtended: Bool

    static let suspended = MonitoringSnapshot(
        phase: .suspended,
        secondsRemaining: nil,
        cycleIndex: 0,
        powerProfile: .acPower,
        pauseReason: nil,
        noFaceSeconds: 0,
        awayThresholdSeconds: 35,
        isExtended: false
    )
}

struct MonitoringPolicy: Sendable {
    var batteryBalancedOnSeconds: Int = 2 * 60
    var batteryBalancedOffSeconds: Int = 8 * 60
    var batterySaverOnSeconds: Int = 1 * 60
    var batterySaverOffSeconds: Int = 9 * 60
    var suspicionExtensionSeconds: Int = 60
    var maxSuspicionExtensions: Int = 2
    var awayNoFaceSeconds: Int = 35
    var awayACFallbackCheckSeconds: Int = 8 * 60

    static let `default` = MonitoringPolicy()
}

@MainActor
final class MonitoringScheduler {
    private let policy: MonitoringPolicy
    private var timer: Timer?
    private var secondsRemaining: Int?
    private var cycleIndex: Int = 0
    private var noFaceSeconds: Int = 0
    private var awayElapsedSeconds: Int = 0
    private var extensionCount: Int = 0
    private var lastFaceVisible: Bool = true
    private var isSuspicious: Bool = false
    private var isAlerting: Bool = false
    private var isCameraActive: Bool = false
    private var currentContext: SystemContextSnapshot = .initial
    private(set) var phase: MonitoringPhase = .suspended

    var onSnapshotChange: ((MonitoringSnapshot) -> Void)?
    var onMonitoringActiveChange: ((Bool) -> Void)?
    var secondsSinceLastUserInput: (() -> TimeInterval)?

    init(policy: MonitoringPolicy = .default) {
        self.policy = policy
    }

    func start(with context: SystemContextSnapshot) {
        currentContext = context
        stopTimer()
        resetCycleTracking()

        if context.shouldPauseMonitoring {
            transitionToPaused(reason: context.pauseReason)
        } else {
            enterMonitoring()
        }

        startTimer()
    }

    func stop() {
        stopTimer()
        phase = .suspended
        secondsRemaining = nil
        resetCycleTracking()
        setCameraActive(false)
        emitState()
    }

    func updateContext(_ context: SystemContextSnapshot) {
        let previousProfile = currentContext.powerProfile
        currentContext = context

        guard phase != .suspended else {
            emitState()
            return
        }

        if context.shouldPauseMonitoring {
            transitionToPaused(reason: context.pauseReason)
            return
        }

        if phase == .paused {
            enterMonitoring()
            return
        }

        let newProfile = context.powerProfile
        if newProfile != previousProfile {
            switch (phase, newProfile) {
            case (.resting, .acPower), (.resting, .batteryContinuous):
                // Plugged in or switched to continuous mode during a rest window -> resume immediately.
                enterMonitoring()
            case (.monitoring, .acPower), (.monitoring, .batteryContinuous):
                // Switched to continuous profile while monitoring -> drop the countdown.
                secondsRemaining = nil
                extensionCount = 0
                emitState()
            case (.monitoring, .batteryBalanced), (.monitoring, .batterySaver):
                // Switched to duty-cycled battery profile -> cap remaining time to the new ON window.
                let onDuration = onWindowSeconds(for: newProfile)
                if let current = secondsRemaining {
                    secondsRemaining = min(current, onDuration)
                } else {
                    secondsRemaining = onDuration
                }
                emitState()
            default:
                emitState()
            }
        } else {
            emitState()
        }
    }

    func reportDetection(faceVisible: Bool, isSuspicious: Bool, isAlerting: Bool) {
        self.lastFaceVisible = faceVisible
        self.isSuspicious = isSuspicious
        self.isAlerting = isAlerting
        if faceVisible {
            self.noFaceSeconds = 0
        }
    }

    private func enterMonitoring() {
        phase = .monitoring
        noFaceSeconds = 0
        awayElapsedSeconds = 0
        extensionCount = 0
        lastFaceVisible = true
        secondsRemaining = onWindowSecondsIfTimed(for: currentContext.powerProfile)
        setCameraActive(true)
        emitState()
    }

    private func enterResting() {
        phase = .resting
        noFaceSeconds = 0
        extensionCount = 0
        secondsRemaining = offWindowSeconds(for: currentContext.powerProfile)
        setCameraActive(false)
        emitState()
    }

    private func enterAway() {
        phase = .away
        noFaceSeconds = policy.awayNoFaceSeconds
        awayElapsedSeconds = 0
        extensionCount = 0
        secondsRemaining = currentContext.powerProfile == .acPower
            ? policy.awayACFallbackCheckSeconds
            : nil
        setCameraActive(false)
        emitState()
    }

    private func transitionToPaused(reason: String?) {
        phase = .paused
        secondsRemaining = nil
        noFaceSeconds = 0
        extensionCount = 0
        setCameraActive(false)
        emitState(pauseReasonOverride: reason)
    }

    private func setCameraActive(_ active: Bool) {
        guard isCameraActive != active else { return }
        isCameraActive = active
        onMonitoringActiveChange?(active)
    }

    private func resetCycleTracking() {
        noFaceSeconds = 0
        awayElapsedSeconds = 0
        extensionCount = 0
        lastFaceVisible = true
        isSuspicious = false
        isAlerting = false
    }

    private func startTimer() {
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard phase != .suspended, phase != .paused else { return }

        switch phase {
        case .monitoring:
            tickMonitoring()
        case .resting:
            tickResting()
        case .away:
            tickAway()
        case .paused, .suspended:
            break
        }
    }

    private func tickMonitoring() {
        // 1. Face-absence early stop applies to BOTH plugged-in and battery modes.
        if !lastFaceVisible && !isAlerting {
            noFaceSeconds += 1
            if noFaceSeconds >= policy.awayNoFaceSeconds {
                enterAway()
                return
            }
        } else {
            noFaceSeconds = 0
        }

        // 2. Duty-cycle countdown applies only when on battery.
        if let remaining = secondsRemaining {
            let nextRemaining = max(0, remaining - 1)
            if nextRemaining == 0 {
                if isAlerting {
                    // Alert override: never cut off while actively alerting.
                    secondsRemaining = 1
                } else if isSuspicious && extensionCount < policy.maxSuspicionExtensions {
                    // Suspicion extension: give extra time before resting.
                    extensionCount += 1
                    secondsRemaining = policy.suspicionExtensionSeconds
                } else {
                    enterResting()
                    return
                }
            } else {
                secondsRemaining = nextRemaining
            }
        }

        emitState()
    }

    private func tickResting() {
        guard let remaining = secondsRemaining else {
            enterMonitoring()
            return
        }

        let nextRemaining = max(0, remaining - 1)
        if nextRemaining == 0 {
            cycleIndex += 1
            enterMonitoring()
            return
        }

        secondsRemaining = nextRemaining
        emitState()
    }

    private func tickAway() {
        awayElapsedSeconds += 1

        // Wake immediately as soon as the user touches the mouse or keyboard
        // (after at least 2s in away state so the input wasn't from right before leaving).
        if awayElapsedSeconds >= 2,
           let idle = secondsSinceLastUserInput?(),
           idle < 2.0 {
            cycleIndex += 1
            enterMonitoring()
            return
        }

        // On AC power, run a gentle periodic fallback check in case the user returned
        // to watch a video or read without touching the keyboard/mouse.
        if currentContext.powerProfile == .acPower, let remaining = secondsRemaining {
            let nextRemaining = max(0, remaining - 1)
            if nextRemaining == 0 {
                cycleIndex += 1
                enterMonitoring()
                return
            }
            secondsRemaining = nextRemaining
        }

        emitState()
    }

    private func onWindowSecondsIfTimed(for profile: PowerProfile) -> Int? {
        switch profile {
        case .acPower, .batteryContinuous:
            return nil
        case .batteryBalanced:
            return policy.batteryBalancedOnSeconds
        case .batterySaver:
            return policy.batterySaverOnSeconds
        case .batteryPaused:
            return nil
        }
    }

    private func onWindowSeconds(for profile: PowerProfile) -> Int {
        switch profile {
        case .batterySaver:
            return policy.batterySaverOnSeconds
        case .batteryBalanced, .batteryContinuous, .acPower, .batteryPaused:
            return policy.batteryBalancedOnSeconds
        }
    }

    private func offWindowSeconds(for profile: PowerProfile) -> Int {
        switch profile {
        case .batterySaver:
            return policy.batterySaverOffSeconds
        case .batteryBalanced, .batteryContinuous, .acPower, .batteryPaused:
            return policy.batteryBalancedOffSeconds
        }
    }

    private func emitState(pauseReasonOverride: String? = nil) {
        let reason: String? = switch phase {
        case .paused:
            pauseReasonOverride ?? currentContext.pauseReason
        case .away:
            "No face for \(policy.awayNoFaceSeconds)s (waiting for input)"
        default:
            nil
        }

        onSnapshotChange?(MonitoringSnapshot(
            phase: phase,
            secondsRemaining: secondsRemaining,
            cycleIndex: cycleIndex,
            powerProfile: currentContext.powerProfile,
            pauseReason: reason,
            noFaceSeconds: noFaceSeconds,
            awayThresholdSeconds: policy.awayNoFaceSeconds,
            isExtended: extensionCount > 0 || (isAlerting && secondsRemaining == 1)
        ))
    }
}
