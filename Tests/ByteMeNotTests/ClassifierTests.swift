import CoreGraphics
import Foundation
import Testing
@testable import ByteMeNotCore

@Suite("Stage 2 Mouth Action Classifier Tests")
struct ClassifierTests {
    @Test("VisionActionLabelMapper distinguishes food/drink, neutral poses, and CoreML action labels")
    func mapsActionIdentifiers() {
        #expect(VisionActionLabelMapper.mapRawLabel("coffee") == .eatingOrDrinking)
        #expect(VisionActionLabelMapper.mapRawLabel("sandwich") == .eatingOrDrinking)
        #expect(VisionActionLabelMapper.mapRawLabel("eyeglasses") == .neutralPose)
        #expect(VisionActionLabelMapper.mapRawLabel("chin-rest") == .neutralPose)
        #expect(VisionActionLabelMapper.mapRawLabel("nail_biting") == .biting)
        #expect(VisionActionLabelMapper.mapRawLabel("hand_biting") == .biting)
        #expect(VisionActionLabelMapper.mapRawLabel("keyboard") == .unknown)
    }

    @Test("Geometric neutral-pose disambiguation suppresses chin-resting while protecting finger-at-lip recall")
    func geometricChinRestSuppression() {
        let chinRestContext = MouthActionContext(
            faceBoundingBox: CGRect(x: 0.3, y: 0.3, width: 0.4, height: 0.4),
            mouthCenter: CGPoint(x: 0.5, y: 0.48),
            handPoints: [
                CGPoint(x: 0.48, y: 0.44),
                CGPoint(x: 0.49, y: 0.38),
                CGPoint(x: 0.50, y: 0.35),
                CGPoint(x: 0.51, y: 0.32),
            ],
            nearestHandPoint: CGPoint(x: 0.48, y: 0.44),
            handNearMouthScore: 0.55
        )
        let neutralOutcome = VisionActionLabelMapper.evaluate(
            observations: [("person", 0.90)],
            context: chinRestContext,
            includeNeutralPose: true,
            threshold: 0.25
        )
        #expect(neutralOutcome.action == .neutralPose)
        #expect(neutralOutcome.label == "chin_rest_geometry")

        // High proximity right at the mouth must NEVER be suppressed as a chin rest.
        let directBiteContext = MouthActionContext(
            faceBoundingBox: CGRect(x: 0.3, y: 0.3, width: 0.4, height: 0.4),
            mouthCenter: CGPoint(x: 0.5, y: 0.48),
            handPoints: [
                CGPoint(x: 0.50, y: 0.475),
                CGPoint(x: 0.50, y: 0.40),
                CGPoint(x: 0.50, y: 0.36),
                CGPoint(x: 0.50, y: 0.33),
            ],
            nearestHandPoint: CGPoint(x: 0.50, y: 0.475),
            handNearMouthScore: 0.88
        )
        let bitingOutcome = VisionActionLabelMapper.evaluate(
            observations: [("person", 0.90)],
            context: directBiteContext,
            includeNeutralPose: true,
            threshold: 0.25
        )
        #expect(bitingOutcome.action == .unknown)
    }

    @Test("BehaviorEngine applies distinct cooldowns for eating vs neutral poses and never suppresses biting predictions")
    func behaviorEngineSuppressionAndCooldowns() {
        let engine = BehaviorEngine()
        engine.tuning.eatingCooldownSeconds = 30
        engine.tuning.neutralPoseCooldownSeconds = 4

        let base = DetectionResult(
            faceBoundingBox: CGRect(x: 0.3, y: 0.3, width: 0.3, height: 0.3),
            faceScale: 0.3,
            mouthPoints: [CGPoint(x: 0.45, y: 0.4)],
            mouthCenter: CGPoint(x: 0.45, y: 0.4),
            handPoints: [CGPoint(x: 0.45, y: 0.41)],
            nearestHandPoint: CGPoint(x: 0.45, y: 0.41),
            nearestHandDistance: 0.01,
            handNearMouthScore: 0.85,
            eatingClassificationRan: true,
            eatingConfidence: 0.70,
            eatingLabel: "chin_rest_geometry",
            eatingRegionOfInterest: nil,
            mouthAction: .neutralPose,
            timestamp: 100
        )

        let suppressed = engine.process(base)
        #expect(suppressed.isEatingSuppressed == true)
        #expect(suppressed.lastSuppressedAction == .neutralPose)
        #expect(suppressed.eatingCooldownRemaining == 4.0)

        var bitingFrame = base
        bitingFrame.timestamp = 105 // past 4s neutral cooldown
        bitingFrame.mouthAction = .biting
        bitingFrame.eatingLabel = "nail_biting"
        let active = engine.process(bitingFrame)
        #expect(active.isEatingSuppressed == false)
    }

    @Test("OfflineClassifierEvaluator checks RFC 0001 pass criteria")
    func offlineSpikeEvaluatorThresholds() {
        let passing = [
            LabeledActionSample(expectedAction: .biting, predictedAction: .biting, latencyMs: 12),
            LabeledActionSample(expectedAction: .biting, predictedAction: .biting, latencyMs: 18),
            LabeledActionSample(expectedAction: .eatingOrDrinking, predictedAction: .eatingOrDrinking, latencyMs: 25),
            LabeledActionSample(expectedAction: .neutralPose, predictedAction: .neutralPose, latencyMs: 14),
        ]
        let report = OfflineClassifierEvaluator.evaluate(samples: passing)
        #expect(report.suppressionAccuracy == 1.0)
        #expect(report.bitingRecall == 1.0)
        #expect(report.p95LatencyMs < 400.0)
        #expect(report.meetsRFCCriteria == true)

        let failingLatency = [
            LabeledActionSample(expectedAction: .biting, predictedAction: .biting, latencyMs: 450),
            LabeledActionSample(expectedAction: .eatingOrDrinking, predictedAction: .biting, latencyMs: 420),
        ]
        #expect(OfflineClassifierEvaluator.evaluate(samples: failingLatency).meetsRFCCriteria == false)
    }
}
