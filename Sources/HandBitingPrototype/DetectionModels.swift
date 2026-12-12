import CoreGraphics
import ImageIO

struct DetectionResult: Sendable {
    var faceBoundingBox: CGRect?
    var faceScale: Double
    var mouthPoints: [CGPoint]
    var mouthCenter: CGPoint?
    var handPoints: [CGPoint]
    var nearestHandPoint: CGPoint?
    var nearestHandDistance: CGFloat?
    var handNearMouthScore: Double
    var eatingClassificationRan: Bool
    var eatingConfidence: Double
    var eatingLabel: String?
    var eatingRegionOfInterest: CGRect?
    var timestamp: CFTimeInterval

    var isLikelyNearMouth: Bool {
        handNearMouthScore >= 0.6
    }

    static let empty = DetectionResult(
        faceBoundingBox: nil,
        faceScale: 0,
        mouthPoints: [],
        mouthCenter: nil,
        handPoints: [],
        nearestHandPoint: nil,
        nearestHandDistance: nil,
        handNearMouthScore: 0,
        eatingClassificationRan: false,
        eatingConfidence: 0,
        eatingLabel: nil,
        eatingRegionOfInterest: nil,
        timestamp: 0
    )
}

extension BehaviorState {
    var label: String {
        rawValue
    }
}
