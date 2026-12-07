import Foundation

enum MonitoringPhase: String, Sendable {
    case monitoring
    case resting
    case suspended
}

struct MonitoringSnapshot: Sendable {
    var phase: MonitoringPhase
    var secondsRemaining: Int
    var cycleIndex: Int

    static let suspended = MonitoringSnapshot(phase: .suspended, secondsRemaining: 0, cycleIndex: 0)
}

final class MonitoringScheduler {
    private let monitoringDuration: Int
    private let restingDuration: Int
    private var timer: Timer?
    private var secondsRemaining: Int = 0
    private var cycleIndex: Int = 0
    private(set) var phase: MonitoringPhase = .suspended

    var onSnapshotChange: ((MonitoringSnapshot) -> Void)?
    var onMonitoringActiveChange: ((Bool) -> Void)?

    init(monitoringDuration: Int = 5 * 60, restingDuration: Int = 10 * 60) {
        self.monitoringDuration = monitoringDuration
        self.restingDuration = restingDuration
    }

    func start() {
        stopTimer()
        phase = .monitoring
        secondsRemaining = monitoringDuration
        emitState()
        onMonitoringActiveChange?(true)
        startTimer()
    }

    func stop() {
        stopTimer()
        phase = .suspended
        secondsRemaining = 0
        emitState()
        onMonitoringActiveChange?(false)
    }

    private func startTimer() {
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard phase != .suspended else { return }
        secondsRemaining = max(0, secondsRemaining - 1)

        if secondsRemaining == 0 {
            switch phase {
            case .monitoring:
                phase = .resting
                secondsRemaining = restingDuration
                onMonitoringActiveChange?(false)
            case .resting:
                cycleIndex += 1
                phase = .monitoring
                secondsRemaining = monitoringDuration
                onMonitoringActiveChange?(true)
            case .suspended:
                break
            }
        }

        emitState()
    }

    private func emitState() {
        onSnapshotChange?(MonitoringSnapshot(
            phase: phase,
            secondsRemaining: secondsRemaining,
            cycleIndex: cycleIndex
        ))
    }
}
