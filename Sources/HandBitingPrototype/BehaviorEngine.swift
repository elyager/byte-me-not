import CoreGraphics
import Foundation

enum BehaviorState: String, Sendable {
    case idle
    case nearMouth
    case likelyContact
}

struct BehaviorSnapshot: Sendable {
    var state: BehaviorState
    var smoothedScore: Double
    var framesNearMouth: Int
    var framesInContact: Int
    var framesClear: Int
    var lastTransitionTimestamp: CFTimeInterval

    static let initial = BehaviorSnapshot(
        state: .idle,
        smoothedScore: 0,
        framesNearMouth: 0,
        framesInContact: 0,
        framesClear: 0,
        lastTransitionTimestamp: 0
    )
}

struct BehaviorTuning: Sendable {
    var nearThreshold: Double = 0.45
    var contactThreshold: Double = 0.62
    var clearThreshold: Double = 0.30
    var alpha: Double = 0.35
    var nearFramesRequired: Int = 4
    var contactFramesRequired: Int = 18
    var clearFramesRequired: Int = 5

    static let `default` = BehaviorTuning()
}

final class BehaviorEngine {
    private(set) var snapshot: BehaviorSnapshot = .initial
    var tuning: BehaviorTuning = .default

    func reset() {
        snapshot = .initial
    }

    func process(_ result: DetectionResult) -> BehaviorSnapshot {
        let rawScore = normalizedScore(from: result)
        let previous = snapshot.smoothedScore
        let alpha = tuning.alpha
        let smoothed = previous == 0 ? rawScore : ((alpha * rawScore) + ((1 - alpha) * previous))

        var next = snapshot
        next.smoothedScore = smoothed

        if smoothed >= tuning.nearThreshold {
            next.framesNearMouth += 1
            next.framesClear = 0
        } else if smoothed <= tuning.clearThreshold {
            next.framesClear += 1
            next.framesNearMouth = 0
        }

        if smoothed >= tuning.contactThreshold {
            next.framesInContact += 1
        } else if smoothed <= tuning.clearThreshold {
            next.framesInContact = 0
        } else {
            next.framesInContact = max(0, next.framesInContact - 1)
        }

        switch snapshot.state {
        case .idle:
            if next.framesNearMouth >= tuning.nearFramesRequired {
                next.state = .nearMouth
                next.lastTransitionTimestamp = result.timestamp
            }
        case .nearMouth:
            if next.framesInContact >= tuning.contactFramesRequired {
                next.state = .likelyContact
                next.lastTransitionTimestamp = result.timestamp
            } else if next.framesClear >= tuning.clearFramesRequired {
                next.state = .idle
                next.lastTransitionTimestamp = result.timestamp
            }
        case .likelyContact:
            if next.framesClear >= tuning.clearFramesRequired {
                next.state = .idle
                next.lastTransitionTimestamp = result.timestamp
            }
        }

        snapshot = next
        return next
    }

    private func normalizedScore(from result: DetectionResult) -> Double {
        guard result.faceBoundingBox != nil,
              result.mouthCenter != nil,
              !result.handPoints.isEmpty else {
            return 0
        }

        let proximity = result.handNearMouthScore
        let densityFactor = 0.90 + (0.10 * min(1.0, Double(result.handPoints.count) / 6.0))
        return min(1.0, proximity * densityFactor)
    }
}
