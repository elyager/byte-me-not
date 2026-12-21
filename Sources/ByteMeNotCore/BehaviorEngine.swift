import CoreGraphics
import Foundation

public enum BehaviorState: String, Sendable {
    case idle
    case nearMouth
    case likelyContact
}

public enum AlertReason: String, Equatable, Sendable {
    case handBiting
    case tooClose
    case handBitingAndTooClose
}

public struct BehaviorSnapshot: Sendable {
    public var state: BehaviorState
    public var smoothedScore: Double
    public var framesNearMouth: Int
    public var framesInContact: Int
    public var framesClear: Int
    public var smoothedFaceScale: Double
    public var framesTooClose: Int
    public var framesTooCloseClear: Int
    public var isTooClose: Bool
    public var isEatingSuppressed: Bool
    public var eatingCooldownRemaining: Double
    public var lastEatingLabel: String?
    public var lastEatingConfidence: Double
    public var lastSuppressedAction: MouthAction
    public var consecutiveSuppressFrames: Int
    public var lastTransitionTimestamp: CFTimeInterval

    public var activeAlertReason: AlertReason? {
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

    public init(
        state: BehaviorState,
        smoothedScore: Double,
        framesNearMouth: Int,
        framesInContact: Int,
        framesClear: Int,
        smoothedFaceScale: Double,
        framesTooClose: Int,
        framesTooCloseClear: Int,
        isTooClose: Bool,
        isEatingSuppressed: Bool,
        eatingCooldownRemaining: Double,
        lastEatingLabel: String?,
        lastEatingConfidence: Double,
        lastSuppressedAction: MouthAction = .unknown,
        consecutiveSuppressFrames: Int = 0,
        lastTransitionTimestamp: CFTimeInterval
    ) {
        self.state = state
        self.smoothedScore = smoothedScore
        self.framesNearMouth = framesNearMouth
        self.framesInContact = framesInContact
        self.framesClear = framesClear
        self.smoothedFaceScale = smoothedFaceScale
        self.framesTooClose = framesTooClose
        self.framesTooCloseClear = framesTooCloseClear
        self.isTooClose = isTooClose
        self.isEatingSuppressed = isEatingSuppressed
        self.eatingCooldownRemaining = eatingCooldownRemaining
        self.lastEatingLabel = lastEatingLabel
        self.lastEatingConfidence = lastEatingConfidence
        self.lastSuppressedAction = lastSuppressedAction
        self.consecutiveSuppressFrames = consecutiveSuppressFrames
        self.lastTransitionTimestamp = lastTransitionTimestamp
    }

    public static let initial = BehaviorSnapshot(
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
        lastSuppressedAction: .unknown,
        consecutiveSuppressFrames: 0,
        lastTransitionTimestamp: 0
    )
}

public struct BehaviorTuning: Sendable {
    public var nearThreshold: Double = 0.45
    public var contactThreshold: Double = 0.62
    public var clearThreshold: Double = 0.30
    public var alpha: Double = 0.35
    public var nearFramesRequired: Int = 4
    public var contactFramesRequired: Int = 18
    public var clearFramesRequired: Int = 5
    public var tooCloseEnabled: Bool = true
    public var tooCloseThreshold: Double = 0.50
    public var tooCloseClearThreshold: Double = 0.44
    public var tooCloseFramesRequired: Int = 12
    public var tooCloseClearFramesRequired: Int = 5
    public var eatingExclusionEnabled: Bool = true
    public var neutralPoseExclusionEnabled: Bool = true
    public var classifierMode: MouthActionClassifierMode = .auto
    public var eatingConfidenceThreshold: Double = 0.45
    public var eatingCooldownSeconds: Double = 30.0
    public var neutralPoseCooldownSeconds: Double = 4.0
    public var actionSuppressionFramesRequired: Int = 3

    public init() {}

    public static let `default` = BehaviorTuning()
}

public final class BehaviorEngine {
    public private(set) var snapshot: BehaviorSnapshot = .initial
    public var tuning: BehaviorTuning = .default
    private var eatingSuppressedUntil: CFTimeInterval = 0

    public init(tuning: BehaviorTuning = .default) {
        self.tuning = tuning
    }

    public func reset() {
        snapshot = .initial
        eatingSuppressedUntil = 0
    }

    public func process(_ result: DetectionResult) -> BehaviorSnapshot {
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
            let inferredAction: MouthAction = {
                if result.mouthAction != .unknown {
                    return result.mouthAction
                }
                if result.eatingClassificationRan,
                   result.eatingConfidence >= tuning.eatingConfidenceThreshold {
                    if let label = result.eatingLabel {
                        return VisionActionLabelMapper.mapRawLabel(label)
                    }
                    return .eatingOrDrinking
                }
                return .unknown
            }()

            let actionAllowed = inferredAction == .eatingOrDrinking ||
                (tuning.neutralPoseExclusionEnabled && inferredAction == .neutralPose)
            let meetsConfidence = result.eatingClassificationRan &&
                result.eatingConfidence >= tuning.eatingConfidenceThreshold &&
                actionAllowed

            // If neutral-pose suppression (e.g., chin-rest) was active while the hand was rising,
            // immediately release it once the hand reaches direct lip contact or an explicit biting pose
            // without neutral/eating evidence.
            let shouldBreakNeutralSuppression = snapshot.isEatingSuppressed &&
                snapshot.lastSuppressedAction == .neutralPose &&
                !meetsConfidence &&
                (inferredAction == .biting || rawScore >= tuning.contactThreshold)

            if shouldBreakNeutralSuppression {
                eatingSuppressedUntil = 0
                next.consecutiveSuppressFrames = 0
            } else if meetsConfidence {
                next.consecutiveSuppressFrames += 1
                if next.consecutiveSuppressFrames >= max(1, tuning.actionSuppressionFramesRequired) {
                    let cooldown = inferredAction == .neutralPose
                        ? tuning.neutralPoseCooldownSeconds
                        : tuning.eatingCooldownSeconds
                    eatingSuppressedUntil = max(eatingSuppressedUntil, result.timestamp + cooldown)
                    next.lastEatingLabel = result.eatingLabel
                    next.lastEatingConfidence = result.eatingConfidence
                    next.lastSuppressedAction = inferredAction
                }
            } else if inferredAction == .biting {
                next.consecutiveSuppressFrames = 0
            } else {
                next.consecutiveSuppressFrames = max(0, next.consecutiveSuppressFrames - 1)
            }

            let remaining = result.timestamp > 0 ? max(0, eatingSuppressedUntil - result.timestamp) : 0
            next.isEatingSuppressed = remaining > 0
            next.eatingCooldownRemaining = remaining
            if !next.isEatingSuppressed {
                next.lastEatingLabel = nil
                next.lastEatingConfidence = 0
                next.lastSuppressedAction = .unknown
            }
        } else {
            eatingSuppressedUntil = 0
            next.isEatingSuppressed = false
            next.eatingCooldownRemaining = 0
            next.lastEatingLabel = nil
            next.lastEatingConfidence = 0
            next.lastSuppressedAction = .unknown
            next.consecutiveSuppressFrames = 0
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
