import CoreGraphics
import Foundation

enum BehaviorState: String, Sendable {
    case idle
    case nearMouth
    case likelyContact
}

enum AlertReason: String, Equatable, Sendable {
    case handBiting
    case tooClose
    case handBitingAndTooClose
}

struct BehaviorSnapshot: Sendable {
    var state: BehaviorState
    var smoothedScore: Double
    var framesNearMouth: Int
    var framesInContact: Int
    var framesClear: Int
    var smoothedFaceScale: Double
    var framesTooClose: Int
    var framesTooCloseClear: Int
    var isTooClose: Bool
    var isEatingSuppressed: Bool
    var eatingCooldownRemaining: Double
    var lastEatingLabel: String?
    var lastEatingConfidence: Double
    var lastTransitionTimestamp: CFTimeInterval

    var activeAlertReason: AlertReason? {
        switch (state == .likelyContact, isTooClose) {
        case (true, true):
            return .handBitingAndTooClose
        case (true, false):
            return .handBiting
        case (false, true):
            return .tooClose
        case (false, false):
            return nil
        }
    }

    static let initial = BehaviorSnapshot(
        state: .idle,
        smoothedScore: 0,
        framesNearMouth: 0,
        framesInContact: 0,
        framesClear: 0,
        smoothedFaceScale: 0,
        framesTooClose: 0,
        framesTooCloseClear: 0,
        isTooClose: false,
        isEatingSuppressed: false,
        eatingCooldownRemaining: 0,
        lastEatingLabel: nil,
        lastEatingConfidence: 0,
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
    var tooCloseEnabled: Bool = true
    var tooCloseThreshold: Double = 0.50
    var tooCloseClearThreshold: Double = 0.44
    var tooCloseFramesRequired: Int = 12
    var tooCloseClearFramesRequired: Int = 5
    var eatingExclusionEnabled: Bool = true
    var eatingConfidenceThreshold: Double = 0.25
    var eatingCooldownSeconds: Double = 30.0

    static let `default` = BehaviorTuning()
}

final class BehaviorEngine {
    private(set) var snapshot: BehaviorSnapshot = .initial
    var tuning: BehaviorTuning = .default
    private var eatingSuppressedUntil: CFTimeInterval = 0

    func reset() {
        snapshot = .initial
        eatingSuppressedUntil = 0
    }

    func process(_ result: DetectionResult) -> BehaviorSnapshot {
        let rawScore = normalizedScore(from: result)
        let previous = snapshot.smoothedScore
        let alpha = tuning.alpha
        let smoothed = previous == 0 ? rawScore : ((alpha * rawScore) + ((1 - alpha) * previous))

        let rawFaceScale = result.faceScale
        let previousFaceScale = snapshot.smoothedFaceScale
        let smoothedFaceScale = previousFaceScale == 0
            ? rawFaceScale
            : ((alpha * rawFaceScale) + ((1 - alpha) * previousFaceScale))

        var next = snapshot
        next.smoothedScore = smoothed
        next.smoothedFaceScale = smoothedFaceScale

        if tuning.eatingExclusionEnabled {
            if result.eatingClassificationRan,
               result.eatingConfidence >= tuning.eatingConfidenceThreshold {
                eatingSuppressedUntil = max(eatingSuppressedUntil, result.timestamp + tuning.eatingCooldownSeconds)
                next.lastEatingLabel = result.eatingLabel
                next.lastEatingConfidence = result.eatingConfidence
            }

            let remaining = result.timestamp > 0 ? max(0, eatingSuppressedUntil - result.timestamp) : 0
            next.isEatingSuppressed = remaining > 0
            next.eatingCooldownRemaining = remaining
            if !next.isEatingSuppressed {
                next.lastEatingLabel = nil
                next.lastEatingConfidence = 0
            }
        } else {
            eatingSuppressedUntil = 0
            next.isEatingSuppressed = false
            next.eatingCooldownRemaining = 0
            next.lastEatingLabel = nil
            next.lastEatingConfidence = 0
        }

        if next.isEatingSuppressed {
            next.framesNearMouth = 0
            next.framesInContact = 0
            next.framesClear = 0
            if snapshot.state != .idle {
                next.state = .idle
                next.lastTransitionTimestamp = result.timestamp
            }
        } else {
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
        }

        if tuning.tooCloseEnabled {
            if smoothedFaceScale >= tuning.tooCloseThreshold {
                next.framesTooClose += 1
                next.framesTooCloseClear = 0
            } else if smoothedFaceScale <= tuning.tooCloseClearThreshold {
                next.framesTooCloseClear += 1
                next.framesTooClose = 0
            } else {
                next.framesTooClose = max(0, next.framesTooClose - 1)
            }

            if !snapshot.isTooClose {
                if next.framesTooClose >= tuning.tooCloseFramesRequired {
                    next.isTooClose = true
                    next.lastTransitionTimestamp = result.timestamp
                }
            } else if next.framesTooCloseClear >= tuning.tooCloseClearFramesRequired {
                next.isTooClose = false
                next.lastTransitionTimestamp = result.timestamp
            }
        } else {
            next.framesTooClose = 0
            next.framesTooCloseClear = 0
            next.isTooClose = false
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
