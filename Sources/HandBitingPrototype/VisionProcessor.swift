import AVFoundation
import CoreGraphics
import Vision

final class VisionProcessor {
    // Reused across frames on the serial visionQueue to avoid per-frame allocations.
    private let faceRequest = VNDetectFaceLandmarksRequest()
    private let handRequest: VNDetectHumanHandPoseRequest = {
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 2
        return request
    }()

    func process(sampleBuffer: CMSampleBuffer, orientation: CGImagePropertyOrientation) -> DetectionResult {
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

            // 1. Detect face + mouth landmarks first.
            do {
                try handler.perform([faceRequest])
            } catch {
                return emptyResult(timestamp: timestamp)
            }

            guard let face = faceRequest.results?.max(by: { lhs, rhs in
                lhs.boundingBox.width * lhs.boundingBox.height < rhs.boundingBox.width * rhs.boundingBox.height
            }) else {
                // Short-circuit: skip hand pose detection completely when no face is visible.
                return emptyResult(timestamp: timestamp)
            }

            // 2. Only run hand pose detection when a face is present.
            do {
                try handler.perform([handRequest])
            } catch {
                // Fall through with empty hand results while preserving face/mouth detection.
            }

            let mouthPoints = mouthPoints(for: face)
            let mouthCenter = center(of: mouthPoints)
            let handPoints = extractHandPoints(from: handRequest.results ?? [])
            let nearestHand = nearestHandPoint(to: mouthCenter, handPoints: handPoints)
            let nearestDistance = nearestHand.flatMap { hand in
                mouthCenter.map { mouth in hypot(hand.x - mouth.x, hand.y - mouth.y) }
            }
            let faceScale = Double(max(face.boundingBox.width, face.boundingBox.height))
            let score = proximityScore(nearestDistance: nearestDistance, faceBoundingBox: face.boundingBox)

            return DetectionResult(
                faceBoundingBox: face.boundingBox,
                faceScale: faceScale,
                mouthPoints: mouthPoints,
                mouthCenter: mouthCenter,
                handPoints: handPoints,
                nearestHandPoint: nearestHand,
                nearestHandDistance: nearestDistance,
                handNearMouthScore: score,
                timestamp: timestamp
            )
        }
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
            timestamp: timestamp
        )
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
