import CoreGraphics
import ImageIO

struct DetectionResult: Sendable {
    var faceBoundingBox: CGRect?
    var mouthPoints: [CGPoint]
    var mouthCenter: CGPoint?
    var handPoints: [CGPoint]
    var nearestHandPoint: CGPoint?
    var nearestHandDistance: CGFloat?
    var handNearMouthScore: Double
    var timestamp: CFTimeInterval

    var isLikelyNearMouth: Bool {
        handNearMouthScore >= 0.6
    }

    static let empty = DetectionResult(
        faceBoundingBox: nil,
        mouthPoints: [],
        mouthCenter: nil,
        handPoints: [],
        nearestHandPoint: nil,
        nearestHandDistance: nil,
        handNearMouthScore: 0,
        timestamp: 0
    )
}

extension BehaviorState {
    var label: String {
        rawValue
    }
}
