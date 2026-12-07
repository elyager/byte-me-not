import AVFoundation
import SwiftUI

struct CameraPreviewView: NSViewRepresentable {
    let session: AVCaptureSession
    let result: DetectionResult
    let isPreviewMirrored: Bool

    func makeNSView(context: Context) -> PreviewContainerView {
        let view = PreviewContainerView()
        view.previewLayer.session = session
        view.setPreviewMirrored(isPreviewMirrored)
        return view
    }

    func updateNSView(_ nsView: PreviewContainerView, context: Context) {
        nsView.previewLayer.session = session
        nsView.setPreviewMirrored(isPreviewMirrored)
        nsView.updateOverlay(with: result)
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
    }

    func setPreviewMirrored(_ mirrored: Bool) {
        guard let connection = previewLayer.connection, connection.isVideoMirroringSupported else {
            return
        }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = mirrored
    }

    func updateOverlay(with result: DetectionResult) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let transform = makeOverlayTransform()

        let facePath = NSBezierPath()
        if let face = result.faceBoundingBox {
            facePath.appendRect(rectForNormalizedRect(face, transform: transform))
        }
        faceLayer.path = facePath.cgPath

        mouthLayer.path = pointsPath(for: result.mouthPoints, radius: 4, transform: transform).cgPath
        handLayer.path = pointsPath(for: result.handPoints, radius: 5, transform: transform).cgPath

        mouthCenterLayer.path = singlePointPath(for: result.mouthCenter, radius: 10, transform: transform).cgPath
        nearestHandLayer.path = singlePointPath(for: result.nearestHandPoint, radius: 12, transform: transform).cgPath
        connectorLayer.path = connectorPath(mouthCenter: result.mouthCenter, handPoint: result.nearestHandPoint, transform: transform).cgPath
        mouthZoneLayer.path = mouthZonePath(center: result.mouthCenter, radius: 0.12, transform: transform).cgPath

        CATransaction.commit()
    }

    private func pointsPath(for points: [CGPoint], radius: CGFloat, transform: OverlayTransform) -> NSBezierPath {
        let path = NSBezierPath()
        for point in points {
            let converted = transform.project(point)
            let rect = CGRect(x: converted.x - radius / 2, y: converted.y - radius / 2, width: radius, height: radius)
            path.appendOval(in: rect)
        }
        return path
    }

    private func singlePointPath(for point: CGPoint?, radius: CGFloat, transform: OverlayTransform) -> NSBezierPath {
        let path = NSBezierPath()
        guard let point else { return path }
        let converted = transform.project(point)
        let rect = CGRect(x: converted.x - radius / 2, y: converted.y - radius / 2, width: radius, height: radius)
        path.appendOval(in: rect)
        return path
    }

    private func connectorPath(mouthCenter: CGPoint?, handPoint: CGPoint?, transform: OverlayTransform) -> NSBezierPath {
        let path = NSBezierPath()
        guard let mouthCenter, let handPoint else { return path }
        path.move(to: transform.project(mouthCenter))
        path.line(to: transform.project(handPoint))
        return path
    }

    private func mouthZonePath(center: CGPoint?, radius: CGFloat, transform: OverlayTransform) -> NSBezierPath {
        let path = NSBezierPath()
        guard let center else { return path }
        let projectedCenter = transform.project(center)
        let edge = transform.project(CGPoint(x: min(center.x + radius, 1), y: center.y))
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

    private func rectForNormalizedRect(_ rect: CGRect, transform: OverlayTransform) -> CGRect {
        let corners = [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY),
            CGPoint(x: rect.maxX, y: rect.maxY)
        ].map(transform.project(_:))

        let minX = corners.map(\.x).min() ?? 0
        let maxX = corners.map(\.x).max() ?? 0
        let minY = corners.map(\.y).min() ?? 0
        let maxY = corners.map(\.y).max() ?? 0

        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func makeOverlayTransform() -> OverlayTransform {
        let imageSize = CGSize(width: 480, height: 640)
        return OverlayTransform(
            imageSize: imageSize,
            viewSize: bounds.size,
            mirrored: isActuallyMirrored
        )
    }

    private var isActuallyMirrored: Bool {
        previewLayer.connection?.isVideoMirrored ?? false
    }
}

private struct OverlayTransform {
    let imageSize: CGSize
    let viewSize: CGSize
    let mirrored: Bool

    func project(_ point: CGPoint) -> CGPoint {
        let normalizedX = mirrored ? (1 - point.x) : point.x
        let normalizedY = 1 - point.y

        let imageAspect = imageSize.width / imageSize.height
        let viewAspect = viewSize.width / viewSize.height

        let scale: CGFloat
        let displayedSize: CGSize

        if viewAspect > imageAspect {
            scale = viewSize.width / imageSize.width
            displayedSize = CGSize(width: viewSize.width, height: imageSize.height * scale)
        } else {
            scale = viewSize.height / imageSize.height
            displayedSize = CGSize(width: imageSize.width * scale, height: viewSize.height)
        }

        let origin = CGPoint(
            x: (viewSize.width - displayedSize.width) / 2,
            y: (viewSize.height - displayedSize.height) / 2
        )

        return CGPoint(
            x: origin.x + normalizedX * displayedSize.width,
            y: origin.y + normalizedY * displayedSize.height
        )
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
