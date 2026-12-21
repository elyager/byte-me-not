import CoreGraphics
import CoreML
import Foundation
import Vision

public enum MouthAction: String, Codable, CaseIterable, Sendable {
    case biting
    case eatingOrDrinking
    case neutralPose
    case unknown

    public var displayName: String {
        switch self {
        case .biting: "Biting"
        case .eatingOrDrinking: "Eating / Drinking"
        case .neutralPose: "Neutral Pose"
        case .unknown: "Unknown"
        }
    }

    public var suppressesAlert: Bool {
        self == .eatingOrDrinking || self == .neutralPose
    }
}

public enum MouthActionClassifierMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto = "Auto (CoreML -> Vision)"
    case visionZeroShot = "Vision + Geometry"
    case coreMLOnly = "CoreML Only"

    public var id: String { rawValue }
}

public struct MouthActionContext: Sendable, Equatable {
    public let faceBoundingBox: CGRect
    public let mouthCenter: CGPoint
    public let handPoints: [CGPoint]
    public let nearestHandPoint: CGPoint
    public let handNearMouthScore: Double

    public init(
        faceBoundingBox: CGRect,
        mouthCenter: CGPoint,
        handPoints: [CGPoint],
        nearestHandPoint: CGPoint,
        handNearMouthScore: Double
    ) {
        self.faceBoundingBox = faceBoundingBox
        self.mouthCenter = mouthCenter
        self.handPoints = handPoints
        self.nearestHandPoint = nearestHandPoint
        self.handNearMouthScore = handNearMouthScore
    }
}

public struct MouthActionClassification: Sendable, Equatable {
    public let ran: Bool
    public let action: MouthAction
    public let confidence: Double
    public let label: String?
    public let backend: String
    public let latencyMs: Double
    public let regionOfInterest: CGRect?

    public init(
        ran: Bool,
        action: MouthAction,
        confidence: Double,
        label: String?,
        backend: String,
        latencyMs: Double,
        regionOfInterest: CGRect?
    ) {
        self.ran = ran
        self.action = action
        self.confidence = confidence
        self.label = label
        self.backend = backend
        self.latencyMs = latencyMs
        self.regionOfInterest = regionOfInterest
    }

    public static let notRun = MouthActionClassification(
        ran: false,
        action: .unknown,
        confidence: 0,
        label: nil,
        backend: "None",
        latencyMs: 0,
        regionOfInterest: nil
    )
}

public protocol MouthActionClassifying: Sendable {
    var identifier: String { get }
    func classify(
        handler: VNImageRequestHandler,
        context: MouthActionContext,
        regionOfInterest: CGRect,
        includeNeutralPose: Bool,
        threshold: Double
    ) -> MouthActionClassification
}

/// Curated identifier & geometric heuristics supporting RFC 0001 Stage 2 suppression without heavy VLM bundles.
public enum VisionActionLabelMapper {
    public static let eatingIdentifiers: Set<String> = [
        "food", "drink", "utensil", "tableware", "cookware",
        "cup", "mug", "bottle", "drinking_glass", "straw_drinking", "teapot",
        "fork", "spoon", "knife", "chopsticks", "plate", "bowl",
        "coffee", "tea_drink", "juice", "soda", "beer", "wine",
        "red_wine", "white_wine", "sparkling_wine", "wine_bottle", "bubble_tea",
        "baked_goods", "bread", "white_bread", "bagel", "sandwich", "hamburger",
        "pizza", "pasta", "rice", "soup", "salad", "taco", "burrito", "sushi",
        "fries", "popcorn", "cereal", "oatmeal", "yogurt", "cheese", "pierogi",
        "egg", "fried_egg", "scrambled_eggs", "meat", "steak", "fried_chicken",
        "grilled_chicken", "meatball", "seafood", "shellfish_prepared",
        "fruit", "apple", "banana", "berry", "blackberry", "blueberry",
        "citrus_fruit", "coconut", "cranberry", "grape", "grapefruit", "oranges",
        "passionfruit", "pineapple", "raspberry", "starfruit", "strawberry",
        "watermelon", "vegetable", "eggplant", "pepper_veggie", "radish",
        "dessert", "cake", "cake_regular", "birthday_cake", "cheesecake",
        "cookie", "cupcake", "donut", "frozen_dessert", "fruitcake",
        "gingerbread", "ice_cream", "muffin", "pancake", "pastry", "pie",
        "waffle", "candy", "candy_cane", "candy_other", "chocolate",
        "chocolate_chip", "nut", "peanut", "chestnut"
    ]

    // Keep only explicit transient phone-call objects here; static wearables/desk items
    // (glasses, headphones, microphone, books, pens) stay in the face ROI on every frame
    // and would otherwise permanently suppress hand-biting detection for users wearing them.
    public static let neutralPoseIdentifiers: Set<String> = [
        "mobile_phone", "cellular_telephone", "telephone"
    ]

    public static func mapRawLabel(_ raw: String) -> MouthAction {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "_")
            .replacingOccurrences(of: "-", with: "_")

        if normalized == "biting" || normalized == "nail_biting" || normalized == "hand_biting" {
            return .biting
        }
        if eatingIdentifiers.contains(normalized) ||
            normalized == "eating" ||
            normalized == "drinking" ||
            normalized == "eating_or_drinking" ||
            normalized == "eatingdrinking" {
            return .eatingOrDrinking
        }
        if neutralPoseIdentifiers.contains(normalized) ||
            normalized == "neutral" ||
            normalized == "neutral_pose" ||
            normalized == "chin_rest" ||
            normalized == "resting_chin" ||
            normalized == "adjusting_glasses" {
            return .neutralPose
        }
        return .unknown
    }

    public static func evaluate(
        observations: [(identifier: String, confidence: Double)],
        context: MouthActionContext?,
        includeNeutralPose: Bool,
        threshold: Double
    ) -> (action: MouthAction, confidence: Double, label: String?) {
        var bestEating: (confidence: Double, label: String)?
        var bestNeutral: (confidence: Double, label: String)?
        var bestBiting: (confidence: Double, label: String)?

        for obs in observations {
            switch mapRawLabel(obs.identifier) {
            case .eatingOrDrinking:
                if obs.confidence > (bestEating?.confidence ?? 0) {
                    bestEating = (obs.confidence, obs.identifier)
                }
            case .neutralPose:
                if obs.confidence > (bestNeutral?.confidence ?? 0) {
                    bestNeutral = (obs.confidence, obs.identifier)
                }
            case .biting:
                if obs.confidence > (bestBiting?.confidence ?? 0) {
                    bestBiting = (obs.confidence, obs.identifier)
                }
            case .unknown:
                continue
            }
        }

        if let eating = bestEating, eating.confidence >= threshold {
            return (.eatingOrDrinking, eating.confidence, eating.label)
        }
        if includeNeutralPose, let neutral = bestNeutral, neutral.confidence >= threshold {
            return (.neutralPose, neutral.confidence, neutral.label)
        }
        if let biting = bestBiting, biting.confidence >= threshold {
            return (.biting, biting.confidence, biting.label)
        }

        if includeNeutralPose, let context, isLikelyNeutralChinRest(context) {
            return (.neutralPose, max(threshold, 0.65), "chin_rest_geometry")
        }

        if let eating = bestEating {
            return (.unknown, eating.confidence, eating.label)
        }
        if includeNeutralPose, let neutral = bestNeutral {
            return (.unknown, neutral.confidence, neutral.label)
        }
        return (.unknown, 0, nil)
    }

    /// Distinguishes chin-resting / collar-touching below the jawline when fingers are NOT right on the lips.
    public static func isLikelyNeutralChinRest(_ context: MouthActionContext) -> Bool {
        // Never suppress high-proximity contact right against the mouth to preserve biting recall.
        guard context.handNearMouthScore < 0.72, context.handPoints.count >= 4 else {
            return false
        }
        let faceScale = max(context.faceBoundingBox.width, context.faceBoundingBox.height)
        guard faceScale > 0 else { return false }

        let centroidY = context.handPoints.map(\.y).reduce(0, +) / CGFloat(context.handPoints.count)
        let mouthY = context.mouthCenter.y
        return context.nearestHandPoint.y < (mouthY - faceScale * 0.06) &&
            centroidY < (mouthY - faceScale * 0.14)
    }
}

/// Zero-dependency Stage 2 classifier combining Apple Vision `VNClassifyImageRequest` and hand/jaw geometry.
public final class VisionZeroShotActionClassifier: @unchecked Sendable, MouthActionClassifying {
    public let identifier = "Vision + Geometry"
    private let request = VNClassifyImageRequest()

    public init() {}

    public func classify(
        handler: VNImageRequestHandler,
        context: MouthActionContext,
        regionOfInterest: CGRect,
        includeNeutralPose: Bool,
        threshold: Double
    ) -> MouthActionClassification {
        let start = ContinuousClock.now
        request.regionOfInterest = regionOfInterest
        do {
            try handler.perform([request])
        } catch {
            return MouthActionClassification(
                ran: false,
                action: .unknown,
                confidence: 0,
                label: nil,
                backend: identifier,
                latencyMs: elapsedMilliseconds(since: start),
                regionOfInterest: regionOfInterest
            )
        }

        let pairs: [(identifier: String, confidence: Double)] = (request.results ?? []).map {
            ($0.identifier, Double($0.confidence))
        }
        let result = VisionActionLabelMapper.evaluate(
            observations: pairs,
            context: context,
            includeNeutralPose: includeNeutralPose,
            threshold: threshold
        )
        return MouthActionClassification(
            ran: true,
            action: result.action,
            confidence: result.confidence,
            label: result.label,
            backend: identifier,
            latencyMs: elapsedMilliseconds(since: start),
            regionOfInterest: regionOfInterest
        )
    }
}

/// Optional compiled CoreML classifier (MobileCLIP/FastViT/Create ML `.mlmodelc`) loaded lazily when installed.
public final class CoreMLMouthActionClassifier: @unchecked Sendable, MouthActionClassifying {
    public let identifier = "CoreML"
    private let modelURLOverride: URL?
    private var cachedRequest: VNCoreMLRequest?
    private var didAttemptLoad = false

    public var isAvailable: Bool {
        ensureRequestLoaded() != nil
    }

    public init(modelURL: URL? = nil) {
        self.modelURLOverride = modelURL
    }

    public static func defaultModelSearchURLs() -> [URL] {
        var candidates: [URL] = []
        if let resourceURL = Bundle.main.resourceURL {
            candidates.append(resourceURL.appendingPathComponent("MouthActionClassifier.mlmodelc", isDirectory: true))
        }
        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            candidates.append(
                appSupport
                    .appendingPathComponent("Byte Me Not/Models/MouthActionClassifier.mlmodelc", isDirectory: true)
            )
        }
        return candidates
    }

    private func ensureRequestLoaded() -> VNCoreMLRequest? {
        if didAttemptLoad {
            return cachedRequest
        }
        didAttemptLoad = true

        let candidates = modelURLOverride.map { [$0] } ?? Self.defaultModelSearchURLs()
        guard let found = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            return nil
        }

        do {
            let mlModel = try MLModel(contentsOf: found)
            let vnModel = try VNCoreMLModel(for: mlModel)
            let req = VNCoreMLRequest(model: vnModel)
            req.imageCropAndScaleOption = .centerCrop
            cachedRequest = req
            return req
        } catch {
            return nil
        }
    }

    public func classify(
        handler: VNImageRequestHandler,
        context: MouthActionContext,
        regionOfInterest: CGRect,
        includeNeutralPose: Bool,
        threshold: Double
    ) -> MouthActionClassification {
        let start = ContinuousClock.now
        guard let req = ensureRequestLoaded() else {
            return MouthActionClassification(
                ran: false,
                action: .unknown,
                confidence: 0,
                label: nil,
                backend: "CoreML (Unavailable)",
                latencyMs: elapsedMilliseconds(since: start),
                regionOfInterest: regionOfInterest
            )
        }

        req.regionOfInterest = regionOfInterest
        do {
            try handler.perform([req])
        } catch {
            return MouthActionClassification(
                ran: false,
                action: .unknown,
                confidence: 0,
                label: nil,
                backend: identifier,
                latencyMs: elapsedMilliseconds(since: start),
                regionOfInterest: regionOfInterest
            )
        }

        let pairs: [(identifier: String, confidence: Double)] = (req.results as? [VNClassificationObservation] ?? []).map {
            ($0.identifier, Double($0.confidence))
        }
        let result = VisionActionLabelMapper.evaluate(
            observations: pairs,
            context: nil,
            includeNeutralPose: includeNeutralPose,
            threshold: threshold
        )
        return MouthActionClassification(
            ran: true,
            action: result.action,
            confidence: result.confidence,
            label: result.label,
            backend: identifier,
            latencyMs: elapsedMilliseconds(since: start),
            regionOfInterest: regionOfInterest
        )
    }
}

/// Evaluates Stage 2 labeled samples against RFC 0001 pass criteria (>= 90% suppression, >= 85% biting recall, < 400ms p95).
public struct LabeledActionSample: Sendable, Equatable {
    public let expectedAction: MouthAction
    public let predictedAction: MouthAction
    public let latencyMs: Double

    public init(expectedAction: MouthAction, predictedAction: MouthAction, latencyMs: Double) {
        self.expectedAction = expectedAction
        self.predictedAction = predictedAction
        self.latencyMs = latencyMs
    }
}

public struct RFC0001BenchmarkReport: Sendable, Equatable {
    public let totalSamples: Int
    public let suppressionAccuracy: Double
    public let bitingRecall: Double
    public let p95LatencyMs: Double
    public let meetsRFCCriteria: Bool

    public init(
        totalSamples: Int,
        suppressionAccuracy: Double,
        bitingRecall: Double,
        p95LatencyMs: Double
    ) {
        self.totalSamples = totalSamples
        self.suppressionAccuracy = suppressionAccuracy
        self.bitingRecall = bitingRecall
        self.p95LatencyMs = p95LatencyMs
        self.meetsRFCCriteria = totalSamples > 0 &&
            suppressionAccuracy >= 0.90 &&
            bitingRecall >= 0.85 &&
            p95LatencyMs < 400.0
    }
}

public enum OfflineClassifierEvaluator {
    public static func evaluate(samples: [LabeledActionSample]) -> RFC0001BenchmarkReport {
        guard !samples.isEmpty else {
            return RFC0001BenchmarkReport(totalSamples: 0, suppressionAccuracy: 0, bitingRecall: 0, p95LatencyMs: 0)
        }

        let suppressTargets = samples.filter { $0.expectedAction == .eatingOrDrinking || $0.expectedAction == .neutralPose }
        let suppressCorrect = suppressTargets.filter { $0.predictedAction.suppressesAlert }.count
        let suppressionAccuracy = suppressTargets.isEmpty ? 1.0 : Double(suppressCorrect) / Double(suppressTargets.count)

        let bitingTargets = samples.filter { $0.expectedAction == .biting }
        let bitingNotSuppressed = bitingTargets.filter { !$0.predictedAction.suppressesAlert }.count
        let bitingRecall = bitingTargets.isEmpty ? 1.0 : Double(bitingNotSuppressed) / Double(bitingTargets.count)

        let sortedLatencies = samples.map(\.latencyMs).sorted()
        let p95Index = min(sortedLatencies.count - 1, Int(Double(sortedLatencies.count - 1) * 0.95))
        let p95LatencyMs = sortedLatencies[max(0, p95Index)]

        return RFC0001BenchmarkReport(
            totalSamples: samples.count,
            suppressionAccuracy: suppressionAccuracy,
            bitingRecall: bitingRecall,
            p95LatencyMs: p95LatencyMs
        )
    }
}

private func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Double {
    let elapsed = start.duration(to: ContinuousClock.now)
    let seconds = Double(elapsed.components.seconds)
    let attoseconds = Double(elapsed.components.attoseconds)
    return (seconds * 1_000.0) + (attoseconds / 1_000_000_000_000_000.0)
}
