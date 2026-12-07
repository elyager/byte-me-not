import AVFoundation
import CoreGraphics
import Vision

final class VisionProcessor {
    func process(sampleBuffer: CMSampleBuffer, orientation: CGImagePropertyOrientation) -> DetectionResult {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return .empty
        }

        let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds

        let faceRequest = VNDetectFaceLandmarksRequest()
        let handRequest = VNDetectHumanHandPoseRequest()
        handRequest.maximumHandCount = 2

        let handler = VNImageRequestHandler(
            cvPixelBuffer: pixelBuffer,
            orientation: orientation,
            options: [:]
        )

        do {
            try handler.perform([faceRequest, handRequest])
        } catch {
            return DetectionResult(
                faceBoundingBox: nil,
                mouthPoints: [],
                mouthCenter: nil,
                handPoints: [],
                nearestHandPoint: nil,
                nearestHandDistance: nil,
                handNearMouthScore: 0,
                timestamp: timestamp
            )
        }

        let face = faceRequest.results?.max { lhs, rhs in
            lhs.boundingBox.width * lhs.boundingBox.height < rhs.boundingBox.width * rhs.boundingBox.height
        }

        let mouthPoints = face.flatMap(mouthPoints(for:)) ?? []
        let mouthCenter = center(of: mouthPoints)
        let handPoints = extractHandPoints(from: handRequest.results ?? [])
        let nearestHand = nearestHandPoint(to: mouthCenter, handPoints: handPoints)
        let nearestDistance = nearestHand.flatMap { hand in
            mouthCenter.map { mouth in hypot(hand.x - mouth.x, hand.y - mouth.y) }
        }
        let score = proximityScore(nearestDistance: nearestDistance)

        return DetectionResult(
            faceBoundingBox: face?.boundingBox,
            mouthPoints: mouthPoints,
            mouthCenter: mouthCenter,
            handPoints: handPoints,
            nearestHandPoint: nearestHand,
            nearestHandDistance: nearestDistance,
            handNearMouthScore: score,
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
        let joints: [VNHumanHandPoseObservation.JointName] = [
            .thumbTip, .indexTip, .middleTip, .ringTip, .littleTip,
            .thumbIP, .indexDIP, .middleDIP, .ringDIP, .littleDIP,
            .wrist
        ]

        var points: [CGPoint] = []
        for observation in observations {
            guard let recognizedPoints = try? observation.recognizedPoints(.all) else {
                continue
            }

            for joint in joints {
                guard let point = recognizedPoints[joint], point.confidence > 0.25 else {
                    continue
                }
                points.append(CGPoint(x: point.location.x, y: point.location.y))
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

    private func proximityScore(nearestDistance: CGFloat?) -> Double {
        guard let nearestDistance else { return 0 }
        let clamped = max(0, min(1, 1 - (nearestDistance / 0.25)))
        return Double(clamped)
    }
}
