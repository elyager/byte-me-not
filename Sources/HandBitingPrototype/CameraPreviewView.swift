import AVFoundation
import ByteMeNotCore
import SwiftUI

struct CameraPreviewView: NSViewRepresentable {
    let session: AVCaptureSession
    let result: DetectionResult
    let isPreviewMirrored: Bool
    let isTooClose: Bool

    func makeNSView(context: Context) -> PreviewContainerView {
        let view = PreviewContainerView()
        view.previewLayer.session = session
        view.setPreviewMirrored(isPreviewMirrored)
        return view
    }

    func updateNSView(_ nsView: PreviewContainerView, context: Context) {
        if nsView.previewLayer.session !== session {
            nsView.previewLayer.session = session
        }
        nsView.setPreviewMirrored(isPreviewMirrored)
        nsView.updateOverlay(with: result, isTooClose: isTooClose)
    }

    static func dismantleNSView(_ nsView: PreviewContainerView, coordinator: ()) {
        nsView.previewLayer.session = nil
    }
}

final class PreviewContainerView: NSView {
    let previewLayer = AVCaptureVideoPreviewLayer()
    private let faceLayer = CAShapeLayer()
    private let mouthLayer = CAShapeLayer()
    private let handLayer = CAShapeLayer()
    private let mouthCenterLayer = CAShapeLayer()
    private let nearestHandLayer = CAShapeLayer()
    private let connectorLayer = CAShapeLayer()
    private let mouthZoneLayer = CAShapeLayer()
    private let eatingROILayer = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        previewLayer.videoGravity = .resizeAspectFill
        layer?.addSublayer(previewLayer)

        faceLayer.strokeColor = NSColor.systemGreen.cgColor
        faceLayer.fillColor = NSColor.clear.cgColor
        faceLayer.lineWidth = 2
        layer?.addSublayer(faceLayer)

        mouthLayer.fillColor = NSColor.systemRed.cgColor
        mouthLayer.strokeColor = NSColor.clear.cgColor
        layer?.addSublayer(mouthLayer)

        handLayer.fillColor = NSColor.systemBlue.cgColor
        handLayer.strokeColor = NSColor.clear.cgColor
        layer?.addSublayer(handLayer)

        mouthCenterLayer.fillColor = NSColor.systemOrange.cgColor
        mouthCenterLayer.strokeColor = NSColor.clear.cgColor
        layer?.addSublayer(mouthCenterLayer)

        nearestHandLayer.fillColor = NSColor.systemYellow.cgColor
        nearestHandLayer.strokeColor = NSColor.black.cgColor
        nearestHandLayer.lineWidth = 1
        layer?.addSublayer(nearestHandLayer)

        connectorLayer.fillColor = NSColor.clear.cgColor
        connectorLayer.strokeColor = NSColor.systemYellow.cgColor
        connectorLayer.lineWidth = 2
        connectorLayer.lineDashPattern = [6, 4]
        layer?.addSublayer(connectorLayer)

        mouthZoneLayer.fillColor = NSColor.systemRed.withAlphaComponent(0.12).cgColor
        mouthZoneLayer.strokeColor = NSColor.systemRed.withAlphaComponent(0.8).cgColor
        mouthZoneLayer.lineWidth = 2
        mouthZoneLayer.lineDashPattern = [4, 4]
        layer?.addSublayer(mouthZoneLayer)

        eatingROILayer.fillColor = NSColor.clear.cgColor
        eatingROILayer.strokeColor = NSColor.systemCyan.withAlphaComponent(0.85).cgColor
        eatingROILayer.lineWidth = 2
        eatingROILayer.lineDashPattern = [6, 4]
        layer?.addSublayer(eatingROILayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        previewLayer.frame = bounds
        faceLayer.frame = bounds
        mouthLayer.frame = bounds
        handLayer.frame = bounds
        mouthCenterLayer.frame = bounds
        nearestHandLayer.frame = bounds
        connectorLayer.frame = bounds
        mouthZoneLayer.frame = bounds
        eatingROILayer.frame = bounds
    }

    func setPreviewMirrored(_ mirrored: Bool) {
        guard let connection = previewLayer.connection, connection.isVideoMirroringSupported else {
            return
        }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = mirrored
    }

    func updateOverlay(with result: DetectionResult, isTooClose: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let facePath = NSBezierPath()
        if let face = result.faceBoundingBox {
            facePath.appendRect(rectForNormalizedRect(face))
        }
        faceLayer.strokeColor = isTooClose ? NSColor.systemRed.cgColor : NSColor.systemGreen.cgColor
        faceLayer.lineWidth = isTooClose ? 4 : 2
        faceLayer.path = facePath.cgPath

        mouthLayer.path = pointsPath(for: result.mouthPoints, radius: 4).cgPath
        handLayer.path = pointsPath(for: result.handPoints, radius: 5).cgPath

        mouthCenterLayer.path = singlePointPath(for: result.mouthCenter, radius: 10).cgPath
        nearestHandLayer.path = singlePointPath(for: result.nearestHandPoint, radius: 12).cgPath
        connectorLayer.path = connectorPath(mouthCenter: result.mouthCenter, handPoint: result.nearestHandPoint).cgPath
        let mouthZoneRadius = VisionProcessor.proximityReferenceRadius(forFaceScale: CGFloat(result.faceScale))
        mouthZoneLayer.path = mouthZonePath(center: result.mouthCenter, radius: mouthZoneRadius).cgPath

        let eatingROIPath = NSBezierPath()
        if let roi = result.eatingRegionOfInterest {
            eatingROIPath.appendRect(rectForNormalizedRect(roi))
        }
        eatingROILayer.path = eatingROIPath.cgPath

        CATransaction.commit()
    }

    /// Converts a Vision normalized point (bottom-left origin, unmirrored capture space)
    /// into capture device coordinates (top-left origin) and projects it into the preview
    /// layer's coordinate space (handling aspect-fill crop and mirroring).
    private func project(_ visionPoint: CGPoint) -> CGPoint {
        let devicePoint = CGPoint(x: visionPoint.x, y: 1 - visionPoint.y)
        return previewLayer.layerPointConverted(fromCaptureDevicePoint: devicePoint)
    }

    private func pointsPath(for points: [CGPoint], radius: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        for point in points {
            let converted = project(point)
            let rect = CGRect(x: converted.x - radius / 2, y: converted.y - radius / 2, width: radius, height: radius)
            path.appendOval(in: rect)
        }
        return path
    }

    private func singlePointPath(for point: CGPoint?, radius: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        guard let point else { return path }
        let converted = project(point)
        let rect = CGRect(x: converted.x - radius / 2, y: converted.y - radius / 2, width: radius, height: radius)
        path.appendOval(in: rect)
        return path
    }

    private func connectorPath(mouthCenter: CGPoint?, handPoint: CGPoint?) -> NSBezierPath {
        let path = NSBezierPath()
        guard let mouthCenter, let handPoint else { return path }
        path.move(to: project(mouthCenter))
        path.line(to: project(handPoint))
        return path
    }

    private func mouthZonePath(center: CGPoint?, radius: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        guard let center else { return path }
        let projectedCenter = project(center)
        let edgeX = center.x > 0.5 ? max(0, center.x - radius) : min(1, center.x + radius)
        let edge = project(CGPoint(x: edgeX, y: center.y))
        let projectedRadius = abs(edge.x - projectedCenter.x)
        let rect = CGRect(
            x: projectedCenter.x - projectedRadius,
            y: projectedCenter.y - projectedRadius,
            width: projectedRadius * 2,
            height: projectedRadius * 2
        )
        path.appendOval(in: rect)
        return path
    }

    private func rectForNormalizedRect(_ rect: CGRect) -> CGRect {
        let corners = [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY),
            CGPoint(x: rect.maxX, y: rect.maxY)
        ].map(project(_:))

        let minX = corners.map(\.x).min() ?? 0
        let maxX = corners.map(\.x).max() ?? 0
        let minY = corners.map(\.y).min() ?? 0
        let maxY = corners.map(\.y).max() ?? 0

        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

private extension NSBezierPath {
    var cgPath: CGPath {
        let path = CGMutablePath()
        var points = [NSPoint](repeating: .zero, count: 3)

        for index in 0..<elementCount {
            let type = element(at: index, associatedPoints: &points)
            switch type {
            case .moveTo:
                path.move(to: points[0])
            case .lineTo:
                path.addLine(to: points[0])
            case .curveTo, .cubicCurveTo:
                path.addCurve(to: points[2], control1: points[0], control2: points[1])
            case .quadraticCurveTo:
                path.addQuadCurve(to: points[1], control: points[0])
            case .closePath:
                path.closeSubpath()
            @unknown default:
                break
            }
        }
        return path
    }
}
