import AVFoundation
import CoreGraphics
import CoreImage
import Vision

final class VisionProcessor {
    // Fraction of frame width/height added on each side when retrying face detection
    // on a padded canvas so very close (large / edge-clipped) faces fit Vision's detector scale.
    private static let closeUpPadFraction: CGFloat = 0.75

    // Only run image classification when the hand is approaching the mouth so idle monitoring
    // incurs zero extra CPU/Neural Engine overhead.
    private static let eatingCheckProximityThreshold: Double = 0.35

    // Curated subset of VNClassifyImageRequest.supportedIdentifiers() representing food,
    // drinks, utensils, and tableware.
    static let eatingIdentifiers: Set<String> = [
        // General food, drink, utensils & tableware
        "food", "drink", "utensil", "tableware", "cookware",
        "cup", "mug", "bottle", "drinking_glass", "straw_drinking", "teapot",
        "fork", "spoon", "knife", "chopsticks", "plate", "bowl",
        // Beverages
        "coffee", "tea_drink", "juice", "soda", "beer", "wine",
        "red_wine", "white_wine", "sparkling_wine", "wine_bottle", "bubble_tea",
        // Meals, breads & savory foods
        "baked_goods", "bread", "white_bread", "bagel", "sandwich", "hamburger",
        "pizza", "pasta", "rice", "soup", "salad", "taco", "burrito", "sushi",
        "fries", "popcorn", "cereal", "oatmeal", "yogurt", "cheese", "pierogi",
        "egg", "fried_egg", "scrambled_eggs", "meat", "steak", "fried_chicken",
        "grilled_chicken", "meatball", "seafood", "shellfish_prepared",
        // Fruits & vegetables
        "fruit", "apple", "banana", "berry", "blackberry", "blueberry",
        "citrus_fruit", "coconut", "cranberry", "grape", "grapefruit", "oranges",
        "passionfruit", "pineapple", "raspberry", "starfruit", "strawberry",
        "watermelon", "vegetable", "eggplant", "pepper_veggie", "radish",
        // Sweets, pastries & snacks
        "dessert", "cake", "cake_regular", "birthday_cake", "cheesecake",
        "cookie", "cupcake", "donut", "frozen_dessert", "fruitcake",
        "gingerbread", "ice_cream", "muffin", "pancake", "pastry", "pie",
        "waffle", "candy", "candy_cane", "candy_other", "chocolate",
        "chocolate_chip", "nut", "peanut", "chestnut"
    ]

    // Reused across frames on the serial visionQueue to avoid per-frame allocations.
    private let faceRectRequest: VNDetectFaceRectanglesRequest = {
        let request = VNDetectFaceRectanglesRequest()
        request.revision = VNDetectFaceRectanglesRequestRevision3
        return request
    }()
    private let faceLandmarksRequest = VNDetectFaceLandmarksRequest()
    private let handRequest: VNDetectHumanHandPoseRequest = {
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 2
        return request
    }()
    private let classifyRequest = VNClassifyImageRequest()

    func process(
        sampleBuffer: CMSampleBuffer,
        orientation: CGImagePropertyOrientation,
        checkForEating: Bool = true
    ) -> DetectionResult {
        autoreleasepool {
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                return .empty
            }

            let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
            let handler = VNImageRequestHandler(
                cvPixelBuffer: pixelBuffer,
                orientation: orientation,
                options: [:]
            )

            // 1. Detect face + mouth landmarks first (using Revision 3 face detector,
            // with a padded-canvas fallback for very close / partially occluded faces).
            guard let detectedFace = detectFace(
                using: handler,
                pixelBuffer: pixelBuffer,
                orientation: orientation
            ) else {
                // Short-circuit: skip hand pose detection completely when no face is visible.
                return emptyResult(timestamp: timestamp)
            }

            // 2. Only run hand pose detection when a face is present.
            do {
                try handler.perform([handRequest])
            } catch {
                // Fall through with empty hand results while preserving face/mouth detection.
            }

            let mouthPoints = detectedFace.mouthPoints
            let mouthCenter = center(of: mouthPoints)
            let handPoints = extractHandPoints(from: handRequest.results ?? [])
            let nearestHand = nearestHandPoint(to: mouthCenter, handPoints: handPoints)
            let nearestDistance = nearestHand.flatMap { hand in
                mouthCenter.map { mouth in hypot(hand.x - mouth.x, hand.y - mouth.y) }
            }
            let faceScale = Double(max(detectedFace.boundingBox.width, detectedFace.boundingBox.height))
            let score = proximityScore(nearestDistance: nearestDistance, faceBoundingBox: detectedFace.boundingBox)

            // 3. Gated food/drink/utensil classification on a mouth+hand ROI only when hand approaches mouth.
            var eatingClassificationRan = false
            var eatingConfidence: Double = 0
            var eatingLabel: String?
            var eatingROI: CGRect?

            if checkForEating,
               score >= Self.eatingCheckProximityThreshold,
               let mouthCenter,
               let nearestHand {
                let roi = eatingRegionOfInterest(
                    mouthCenter: mouthCenter,
                    handPoint: nearestHand,
                    faceScale: CGFloat(faceScale)
                )
                eatingROI = roi
                let classification = classifyEating(using: handler, regionOfInterest: roi)
                eatingClassificationRan = classification.ran
                eatingConfidence = classification.confidence
                eatingLabel = classification.label
            }

            return DetectionResult(
                faceBoundingBox: detectedFace.boundingBox,
                faceScale: faceScale,
                mouthPoints: mouthPoints,
                mouthCenter: mouthCenter,
                handPoints: handPoints,
                nearestHandPoint: nearestHand,
                nearestHandDistance: nearestDistance,
                handNearMouthScore: score,
                eatingClassificationRan: eatingClassificationRan,
                eatingConfidence: eatingConfidence,
                eatingLabel: eatingLabel,
                eatingRegionOfInterest: eatingROI,
                timestamp: timestamp
            )
        }
    }

    private struct DetectedFace {
        let boundingBox: CGRect
        let mouthPoints: [CGPoint]
    }

    private func detectFace(
        using handler: VNImageRequestHandler,
        pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation
    ) -> DetectedFace? {
        if let rawFace = detectFace(on: handler, padFraction: 0) {
            return rawFace
        }

        // Fallback for very close faces that exceed Vision's max face-size anchor:
        // place the frame centered inside a neutral-gray padded canvas scaled back
        // to the original dimensions, then un-map coordinates back to [0, 1].
        let paddedImage = makePaddedImage(
            from: pixelBuffer,
            orientation: orientation,
            padFraction: Self.closeUpPadFraction
        )
        let paddedHandler = VNImageRequestHandler(
            ciImage: paddedImage,
            orientation: .up,
            options: [:]
        )
        return detectFace(on: paddedHandler, padFraction: Self.closeUpPadFraction)
    }

    private func detectFace(on handler: VNImageRequestHandler, padFraction: CGFloat) -> DetectedFace? {
        do {
            try handler.perform([faceRectRequest])
        } catch {
            return nil
        }

        guard let largestFace = faceRectRequest.results?.max(by: { lhs, rhs in
            lhs.boundingBox.width * lhs.boundingBox.height < rhs.boundingBox.width * rhs.boundingBox.height
        }) else {
            return nil
        }

        faceLandmarksRequest.inputFaceObservations = [largestFace]
        let landmarkedFace: VNFaceObservation
        do {
            try handler.perform([faceLandmarksRequest])
            landmarkedFace = faceLandmarksRequest.results?.first ?? largestFace
        } catch {
            landmarkedFace = largestFace
        }
        faceLandmarksRequest.inputFaceObservations = nil

        let rawBox = landmarkedFace.boundingBox
        let rawMouth = mouthPoints(for: landmarkedFace)

        guard padFraction > 0 else {
            return DetectedFace(boundingBox: rawBox, mouthPoints: rawMouth)
        }

        return DetectedFace(
            boundingBox: unmapRect(rawBox, padFraction: padFraction),
            mouthPoints: rawMouth.map { unmapPoint($0, padFraction: padFraction) }
        )
    }

    private func makePaddedImage(
        from pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation,
        padFraction: CGFloat
    ) -> CIImage {
        let oriented = CIImage(cvPixelBuffer: pixelBuffer).oriented(orientation)
        let width = oriented.extent.width
        let height = oriented.extent.height
        let padX = width * padFraction
        let padY = height * padFraction
        let paddedExtent = CGRect(
            x: oriented.extent.minX - padX,
            y: oriented.extent.minY - padY,
            width: width + (2 * padX),
            height: height + (2 * padY)
        )
        let background = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5))
            .cropped(to: paddedExtent)
        let composited = oriented.composited(over: background)
        let scale = 1.0 / (1.0 + (2.0 * padFraction))
        return composited
            .transformed(by: CGAffineTransform(translationX: -paddedExtent.minX, y: -paddedExtent.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    }

    private func unmapRect(_ rect: CGRect, padFraction: CGFloat) -> CGRect {
        let scale = 1.0 + (2.0 * padFraction)
        return CGRect(
            x: (rect.origin.x * scale) - padFraction,
            y: (rect.origin.y * scale) - padFraction,
            width: rect.width * scale,
            height: rect.height * scale
        )
    }

    private func unmapPoint(_ point: CGPoint, padFraction: CGFloat) -> CGPoint {
        let scale = 1.0 + (2.0 * padFraction)
        return CGPoint(
            x: (point.x * scale) - padFraction,
            y: (point.y * scale) - padFraction
        )
    }

    private func emptyResult(timestamp: CFTimeInterval) -> DetectionResult {
        DetectionResult(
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
            timestamp: timestamp
        )
    }

    private func eatingRegionOfInterest(
        mouthCenter: CGPoint,
        handPoint: CGPoint,
        faceScale: CGFloat
    ) -> CGRect {
        // Center between mouth and nearest hand, biased slightly downward (smaller Y in Vision coordinates)
        // to capture cups, utensils, bowls, and food being raised toward the mouth.
        let midX = (mouthCenter.x + handPoint.x) * 0.5
        let midY = ((mouthCenter.y + handPoint.y) * 0.5) - (faceScale * 0.12)

        let spanX = abs(mouthCenter.x - handPoint.x) + (faceScale * 0.5)
        let spanY = abs(mouthCenter.y - handPoint.y) + (faceScale * 0.5)
        let baseSide = max(0.35, faceScale * 1.35)
        let width = min(0.85, max(baseSide, spanX))
        let height = min(0.85, max(baseSide, spanY))

        let clampedX = min(max(0, midX - width * 0.5), 1 - width)
        let clampedY = min(max(0, midY - height * 0.5), 1 - height)

        return CGRect(x: clampedX, y: clampedY, width: width, height: height)
    }

    private func classifyEating(
        using handler: VNImageRequestHandler,
        regionOfInterest: CGRect
    ) -> (ran: Bool, confidence: Double, label: String?) {
        classifyRequest.regionOfInterest = regionOfInterest
        do {
            try handler.perform([classifyRequest])
        } catch {
            return (ran: false, confidence: 0, label: nil)
        }

        guard let observations = classifyRequest.results else {
            return (ran: true, confidence: 0, label: nil)
        }

        var bestConfidence: Double = 0
        var bestLabel: String?
        for observation in observations {
            let confidence = Double(observation.confidence)
            guard confidence > bestConfidence else { continue }
            if Self.eatingIdentifiers.contains(observation.identifier) {
                bestConfidence = confidence
                bestLabel = observation.identifier
            }
        }
        return (ran: true, confidence: bestConfidence, label: bestLabel)
    }

    private func mouthPoints(for face: VNFaceObservation) -> [CGPoint] {
        guard let landmarks = face.landmarks,
              let lips = landmarks.outerLips ?? landmarks.innerLips else {
            return []
        }

        return lips.normalizedPoints.map { point in
            CGPoint(
                x: face.boundingBox.origin.x + CGFloat(point.x) * face.boundingBox.width,
                y: face.boundingBox.origin.y + CGFloat(point.y) * face.boundingBox.height
            )
        }
    }

    private func extractHandPoints(from observations: [VNHumanHandPoseObservation]) -> [CGPoint] {
        let fingerJoints: [VNHumanHandPoseObservation.JointName] = [
            .thumbTip, .indexTip, .middleTip, .ringTip, .littleTip,
            .thumbIP, .indexDIP, .middleDIP, .ringDIP, .littleDIP,
            .thumbMP, .indexPIP, .middlePIP, .ringPIP, .littlePIP
        ]
        let palmJoints: [VNHumanHandPoseObservation.JointName] = [
            .thumbCMC, .indexMCP, .middleMCP, .ringMCP, .littleMCP, .wrist
        ]

        var points: [CGPoint] = []
        for observation in observations {
            guard let recognizedPoints = try? observation.recognizedPoints(.all) else {
                continue
            }

            for joint in fingerJoints {
                guard let point = recognizedPoints[joint], point.confidence > 0.25 else {
                    continue
                }
                points.append(CGPoint(x: point.location.x, y: point.location.y))
            }

            // Include palm/knuckle/wrist joints and their midpoint so biting poses where
            // the back of the hand or wrist covers the mouth (while fingers curl aside)
            // are still detected accurately within the tight mouth radius.
            var palmPoints: [CGPoint] = []
            for joint in palmJoints {
                guard let point = recognizedPoints[joint], point.confidence > 0.25 else {
                    continue
                }
                let cgPoint = CGPoint(x: point.location.x, y: point.location.y)
                points.append(cgPoint)
                palmPoints.append(cgPoint)
            }

            if palmPoints.count >= 2, let palmCenter = center(of: palmPoints) {
                points.append(palmCenter)
            }
        }
        return points
    }

    private func center(of points: [CGPoint]) -> CGPoint? {
        guard !points.isEmpty else { return nil }
        return CGPoint(
            x: points.map(\.x).reduce(0, +) / CGFloat(points.count),
            y: points.map(\.y).reduce(0, +) / CGFloat(points.count)
        )
    }

    private func nearestHandPoint(to mouthCenter: CGPoint?, handPoints: [CGPoint]) -> CGPoint? {
        guard let mouthCenter, !handPoints.isEmpty else { return nil }
        return handPoints.min { lhs, rhs in
            hypot(lhs.x - mouthCenter.x, lhs.y - mouthCenter.y) < hypot(rhs.x - mouthCenter.x, rhs.y - mouthCenter.y)
        }
    }

    private func proximityScore(nearestDistance: CGFloat?, faceBoundingBox: CGRect) -> Double {
        guard let nearestDistance else { return 0 }
        let faceScale = max(faceBoundingBox.width, faceBoundingBox.height)
        let referenceRadius = max(0.10, faceScale * 0.45)
        let clamped = max(0, min(1, 1 - (nearestDistance / referenceRadius)))
        return Double(clamped)
    }
}
