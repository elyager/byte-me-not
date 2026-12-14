import CoreGraphics
import ImageIO

public struct DetectionResult: Sendable {
    public var faceBoundingBox: CGRect?
    public var faceScale: Double
    public var mouthPoints: [CGPoint]
    public var mouthCenter: CGPoint?
    public var handPoints: [CGPoint]
    public var nearestHandPoint: CGPoint?
    public var nearestHandDistance: CGFloat?
    public var handNearMouthScore: Double
    public var eatingClassificationRan: Bool
    public var eatingConfidence: Double
    public var eatingLabel: String?
    public var eatingRegionOfInterest: CGRect?
    public var mouthAction: MouthAction
    public var classifierBackend: String?
    public var classifierLatencyMs: Double?
    public var timestamp: CFTimeInterval

    public var isLikelyNearMouth: Bool {
        handNearMouthScore >= 0.6
    }

    public init(
        faceBoundingBox: CGRect?,
        faceScale: Double,
        mouthPoints: [CGPoint],
        mouthCenter: CGPoint?,
        handPoints: [CGPoint],
        nearestHandPoint: CGPoint?,
        nearestHandDistance: CGFloat?,
        handNearMouthScore: Double,
        eatingClassificationRan: Bool,
        eatingConfidence: Double,
        eatingLabel: String?,
        eatingRegionOfInterest: CGRect?,
        mouthAction: MouthAction = .unknown,
        classifierBackend: String? = nil,
        classifierLatencyMs: Double? = nil,
        timestamp: CFTimeInterval
    ) {
        self.faceBoundingBox = faceBoundingBox
        self.faceScale = faceScale
        self.mouthPoints = mouthPoints
        self.mouthCenter = mouthCenter
        self.handPoints = handPoints
        self.nearestHandPoint = nearestHandPoint
        self.nearestHandDistance = nearestHandDistance
        self.handNearMouthScore = handNearMouthScore
        self.eatingClassificationRan = eatingClassificationRan
        self.eatingConfidence = eatingConfidence
        self.eatingLabel = eatingLabel
        self.eatingRegionOfInterest = eatingRegionOfInterest
        self.mouthAction = mouthAction
        self.classifierBackend = classifierBackend
        self.classifierLatencyMs = classifierLatencyMs
        self.timestamp = timestamp
    }

    public static let empty = DetectionResult(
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
        mouthAction: .unknown,
        classifierBackend: nil,
        classifierLatencyMs: nil,
        timestamp: 0
    )
}

public extension BehaviorState {
    var label: String {
        rawValue
    }
}
