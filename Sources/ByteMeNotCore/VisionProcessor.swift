import AVFoundation
import CoreGraphics
import CoreImage
import Vision

public final class VisionProcessor {
    // Fraction of frame width/height added on each side when retrying face detection
    // on a padded canvas so very close (large / edge-clipped) faces fit Vision's detector scale.
    private static let closeUpPadFraction: CGFloat = 0.75

    // Minimum Vision joint confidence for hand landmarks; kept low enough to retain
    // partially occluded or motion-blurred hands near the mouth while BehaviorEngine
    // smoothing + frame hold filter single-frame noise.
    public static let handJointConfidenceThreshold: VNConfidence = 0.15

    public static func proximityReferenceRadius(forFaceScale faceScale: CGFloat) -> CGFloat {
        max(0.10, faceScale * 0.45)
    }

    // Only run image classification when the hand is near the mouth so idle monitoring
    // and distant hand movements incur zero extra CPU/Neural Engine overhead or false triggers.
    private static let eatingCheckProximityThreshold: Double = 0.45

    private let visionClassifier = VisionZeroShotActionClassifier()
    private let coreMLClassifier: CoreMLMouthActionClassifier

    public init(coreMLModelURL: URL? = nil) {
        self.coreMLClassifier = CoreMLMouthActionClassifier(modelURL: coreMLModelURL)
    }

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

    public func process(
        sampleBuffer: CMSampleBuffer,
        orientation: CGImagePropertyOrientation,
        checkForEating: Bool = true,
        includeNeutralPose: Bool = true,
        classifierMode: MouthActionClassifierMode = .auto,
        confidenceThreshold: Double = 0.45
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

            // 3. Gated Stage-2 classifier on mouth+hand ROI only when hand approaches mouth.
            var classification = MouthActionClassification.notRun

            if checkForEating,
               score >= Self.eatingCheckProximityThreshold,
               let mouthCenter,
               let nearestHand {
                let roi = eatingRegionOfInterest(
                    mouthCenter: mouthCenter,
                    handPoint: nearestHand,
                    faceScale: CGFloat(faceScale)
                )
                let context = MouthActionContext(
                    faceBoundingBox: detectedFace.boundingBox,
                    mouthCenter: mouthCenter,
                    handPoints: handPoints,
                    nearestHandPoint: nearestHand,
                    handNearMouthScore: score
                )
                classification = runStage2Classifier(
                    using: handler,
                    context: context,
                    regionOfInterest: roi,
                    includeNeutralPose: includeNeutralPose,
                    mode: classifierMode,
                    threshold: confidenceThreshold
                )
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
                eatingClassificationRan: classification.ran,
                eatingConfidence: classification.confidence,
                eatingLabel: classification.label,
                eatingRegionOfInterest: classification.regionOfInterest,
                mouthAction: classification.action,
                classifierBackend: classification.ran ? classification.backend : nil,
                classifierLatencyMs: classification.ran ? classification.latencyMs : nil,
                timestamp: timestamp
            )
        }
    }

    private func runStage2Classifier(
        using handler: VNImageRequestHandler,
        context: MouthActionContext,
        regionOfInterest: CGRect,
        includeNeutralPose: Bool,
        mode: MouthActionClassifierMode,
        threshold: Double
    ) -> MouthActionClassification {
        switch mode {
        case .visionZeroShot:
            return visionClassifier.classify(
                handler: handler,
                context: context,
                regionOfInterest: regionOfInterest,
                includeNeutralPose: includeNeutralPose,
                threshold: threshold
            )
        case .coreMLOnly:
            return coreMLClassifier.classify(
                handler: handler,
                context: context,
                regionOfInterest: regionOfInterest,
                includeNeutralPose: includeNeutralPose,
                threshold: threshold
            )
        case .auto:
            if coreMLClassifier.isAvailable {
                let mlResult = coreMLClassifier.classify(
                    handler: handler,
                    context: context,
                    regionOfInterest: regionOfInterest,
                    includeNeutralPose: includeNeutralPose,
                    threshold: threshold
                )
                if mlResult.ran, mlResult.action != .unknown {
                    return mlResult
                }
            }
            return visionClassifier.classify(
                handler: handler,
                context: context,
                regionOfInterest: regionOfInterest,
                includeNeutralPose: includeNeutralPose,
                threshold: threshold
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

        let spanX = abs(mouthCenter.x - handPoint.x) + (faceScale * 0.35)
        let spanY = abs(mouthCenter.y - handPoint.y) + (faceScale * 0.35)
        let baseSide = max(0.25, faceScale * 0.85)
        let width = min(0.60, max(baseSide, spanX))
        let height = min(0.60, max(baseSide, spanY))

        let clampedX = min(max(0, midX - width * 0.5), 1 - width)
        let clampedY = min(max(0, midY - height * 0.5), 1 - height)

        return CGRect(x: clampedX, y: clampedY, width: width, height: height)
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
                guard let point = recognizedPoints[joint], point.confidence > Self.handJointConfidenceThreshold else {
                    continue
                }
                points.append(CGPoint(x: point.location.x, y: point.location.y))
            }

            // Include palm/knuckle/wrist joints and their midpoint so biting poses where
            // the back of the hand or wrist covers the mouth (while fingers curl aside)
            // are still detected accurately within the tight mouth radius.
            var palmPoints: [CGPoint] = []
            for joint in palmJoints {
                guard let point = recognizedPoints[joint], point.confidence > Self.handJointConfidenceThreshold else {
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
        let referenceRadius = Self.proximityReferenceRadius(forFaceScale: faceScale)
        let clamped = max(0, min(1, 1 - (nearestDistance / referenceRadius)))
        return Double(clamped)
    }
}
