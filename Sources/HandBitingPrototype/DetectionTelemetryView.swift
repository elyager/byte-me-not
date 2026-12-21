import ByteMeNotCore
import SwiftUI

struct DetectionTelemetryCard: View {
    let result: DetectionResult
    let snapshot: BehaviorSnapshot
    let tuning: BehaviorTuning

    var body: some View {
        PanelSectionCard(title: "Detection Telemetry") {
            HandBitingMeterBlock(
                rawScore: result.handNearMouthScore,
                smoothedScore: snapshot.smoothedScore,
                state: snapshot.state,
                framesInContact: snapshot.framesInContact,
                framesClear: snapshot.framesClear,
                isEatingSuppressed: snapshot.isEatingSuppressed,
                lastSuppressedAction: snapshot.lastSuppressedAction,
                nearThreshold: tuning.nearThreshold,
                contactThreshold: tuning.contactThreshold,
                contactFramesRequired: tuning.contactFramesRequired,
                clearFramesRequired: tuning.clearFramesRequired
            )

            TooCloseMeterBlock(
                rawFaceScale: result.faceScale,
                smoothedFaceScale: snapshot.smoothedFaceScale,
                isTooClose: snapshot.isTooClose,
                framesTooClose: snapshot.framesTooClose,
                framesTooCloseClear: snapshot.framesTooCloseClear,
                enabled: tuning.tooCloseEnabled,
                clearThreshold: tuning.tooCloseClearThreshold,
                activationThreshold: tuning.tooCloseThreshold,
                framesRequired: tuning.tooCloseFramesRequired,
                clearFramesRequired: tuning.tooCloseClearFramesRequired
            )

            Divider()
                .padding(.vertical, 2)

            StatRow(
                label: "Face visible",
                value: result.faceBoundingBox == nil ? "No" : "Yes"
            )
            StatRow(
                label: "Nearest hand",
                value: result.nearestHandDistance.map { String(format: "%.3f", $0) } ?? "—"
            )
            StatRow(
                label: "Landmarks",
                value: "\(result.mouthPoints.count) mouth · \(result.handPoints.count) hand"
            )
            StatRow(
                label: "Frames (N/C/Clr)",
                value: "\(snapshot.framesNearMouth) / \(snapshot.framesInContact) / \(snapshot.framesClear)"
            )
        }
    }
}

private struct HandBitingMeterBlock: View {
    let rawScore: Double
    let smoothedScore: Double
    let state: BehaviorState
    let framesInContact: Int
    let framesClear: Int
    let isEatingSuppressed: Bool
    let lastSuppressedAction: MouthAction
    let nearThreshold: Double
    let contactThreshold: Double
    let contactFramesRequired: Int
    let clearFramesRequired: Int

    private var isActive: Bool {
        !isEatingSuppressed && state == .likelyContact
    }

    private var statusLabel: String {
        if isEatingSuppressed {
            return lastSuppressedAction == .neutralPose ? "Neutral" : "Eating"
        }
        switch state {
        case .likelyContact:
            return "Active"
        case .nearMouth:
            return smoothedScore >= contactThreshold ? "Triggering" : "Near"
        case .idle:
            return smoothedScore >= nearThreshold ? "Approaching" : "Clear"
        }
    }

    private var statusColor: Color {
        if isEatingSuppressed {
            return .cyan
        }
        if isActive || smoothedScore >= contactThreshold {
            return .red
        }
        if state == .nearMouth || smoothedScore >= nearThreshold {
            return .orange
        }
        return .secondary
    }

    private var barTint: Color {
        if isEatingSuppressed {
            return .cyan
        }
        if isActive || smoothedScore >= contactThreshold {
            return .red
        }
        if smoothedScore >= nearThreshold {
            return .orange
        }
        return .green
    }

    private var holdProgress: Double {
        if isEatingSuppressed {
            return 0
        }
        if isActive {
            return 1.0
        }
        guard contactFramesRequired > 0 else { return 0 }
        return min(1.0, max(0.0, Double(framesInContact) / Double(contactFramesRequired)))
    }

    private var holdLabel: String {
        if isActive && framesClear > 0 {
            return "Clearing"
        }
        return "Trigger hold"
    }

    private var holdValueText: String {
        if isEatingSuppressed {
            return "Paused"
        }
        if isActive {
            if framesClear > 0 {
                return "\(framesClear) / \(clearFramesRequired)f"
            }
            return "Triggered"
        }
        let percent = Int((holdProgress * 100).rounded())
        return "\(framesInContact)/\(contactFramesRequired)f (\(percent)%)"
    }

    private var holdTint: Color {
        if isEatingSuppressed {
            return .cyan
        }
        if isActive || framesInContact > 0 {
            return .red
        }
        return .secondary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Hand-Biting")
                    .font(.caption.weight(.semibold))
                Spacer()
                MeterStatusPill(label: statusLabel, tint: statusColor)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("Proximity")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%.2f", smoothedScore))
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(isActive || smoothedScore >= contactThreshold ? .red : .primary)
                    Text(String(format: "/ %.2f limit", contactThreshold))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                ThresholdGaugeBar(
                    value: smoothedScore,
                    rawValue: rawScore,
                    warningThreshold: nearThreshold,
                    activationThreshold: contactThreshold,
                    fillTint: barTint,
                    activationTint: .red
                )
            }

            HoldProgressBar(
                label: holdLabel,
                valueText: holdValueText,
                progress: holdProgress,
                tint: holdTint
            )
        }
        .padding(8)
        .background(.background.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(isActive ? Color.red.opacity(0.65) : Color.clear, lineWidth: 1)
        )
    }
}

private struct TooCloseMeterBlock: View {
    let rawFaceScale: Double
    let smoothedFaceScale: Double
    let isTooClose: Bool
    let framesTooClose: Int
    let framesTooCloseClear: Int
    let enabled: Bool
    let clearThreshold: Double
    let activationThreshold: Double
    let framesRequired: Int
    let clearFramesRequired: Int

    private var statusLabel: String {
        guard enabled else { return "Off" }
        if isTooClose {
            return "Active"
        }
        if smoothedFaceScale >= activationThreshold {
            return "Triggering"
        }
        if smoothedFaceScale >= clearThreshold {
            return "Approaching"
        }
        return "Clear"
    }

    private var statusColor: Color {
        guard enabled else { return .secondary }
        if isTooClose || smoothedFaceScale >= activationThreshold {
            return .blue
        }
        if smoothedFaceScale >= clearThreshold {
            return .orange
        }
        return .secondary
    }

    private var barTint: Color {
        if isTooClose || smoothedFaceScale >= activationThreshold {
            return .blue
        }
        if smoothedFaceScale >= clearThreshold {
            return .orange
        }
        return .green
    }

    private var holdProgress: Double {
        guard enabled else { return 0 }
        if isTooClose {
            return 1.0
        }
        guard framesRequired > 0 else { return 0 }
        return min(1.0, max(0.0, Double(framesTooClose) / Double(framesRequired)))
    }

    private var holdLabel: String {
        if isTooClose && framesTooCloseClear > 0 {
            return "Clearing"
        }
        return "Trigger hold"
    }

    private var holdValueText: String {
        guard enabled else { return "Disabled" }
        if isTooClose {
            if framesTooCloseClear > 0 {
                return "\(framesTooCloseClear) / \(clearFramesRequired)f"
            }
            return "Triggered"
        }
        let percent = Int((holdProgress * 100).rounded())
        return "\(framesTooClose)/\(framesRequired)f (\(percent)%)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Too Close")
                    .font(.caption.weight(.semibold))
                Spacer()
                MeterStatusPill(label: statusLabel, tint: statusColor)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("Face scale")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%.2f", smoothedFaceScale))
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(isTooClose || smoothedFaceScale >= activationThreshold ? .blue : .primary)
                    Text(String(format: "/ %.2f limit", activationThreshold))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                ThresholdGaugeBar(
                    value: smoothedFaceScale,
                    rawValue: rawFaceScale,
                    warningThreshold: clearThreshold,
                    activationThreshold: activationThreshold,
                    fillTint: barTint,
                    activationTint: .blue
                )
            }

            HoldProgressBar(
                label: holdLabel,
                valueText: holdValueText,
                progress: holdProgress,
                tint: (isTooClose || framesTooClose > 0) ? .blue : .secondary
            )
        }
        .padding(8)
        .background(.background.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder((enabled && isTooClose) ? Color.blue.opacity(0.65) : Color.clear, lineWidth: 1)
        )
        .opacity(enabled ? 1.0 : 0.45)
    }
}

private struct MeterStatusPill: View {
    let label: String
    let tint: Color

    var body: some View {
        Text(label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.16), in: Capsule())
            .foregroundStyle(tint)
    }
}

private struct ThresholdGaugeBar: View {
    let value: Double
    let rawValue: Double
    let warningThreshold: Double
    let activationThreshold: Double
    let fillTint: Color
    let activationTint: Color

    private var clampedValue: Double { min(1.0, max(0.0, value)) }
    private var clampedRaw: Double { min(1.0, max(0.0, rawValue)) }
    private var clampedWarning: Double { min(1.0, max(0.0, warningThreshold)) }
    private var clampedActivation: Double { min(1.0, max(0.0, activationThreshold)) }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let barHeight: CGFloat = 10
            let fillWidth = width * clampedValue
            let warningX = width * clampedWarning
            let activationX = width * clampedActivation
            let rawX = width * clampedRaw

            ZStack(alignment: .leading) {
                // Base track with shaded activation zone to the right of the limit.
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.quaternary)

                    Rectangle()
                        .fill(activationTint.opacity(0.16))
                        .frame(width: max(0, width - activationX))
                        .offset(x: activationX)

                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [fillTint.opacity(0.75), fillTint],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(0, fillWidth))
                }
                .frame(height: barHeight)
                .clipShape(Capsule())

                // Subtle warning / near threshold tick.
                if clampedWarning > 0 && clampedWarning < clampedActivation {
                    Capsule()
                        .fill(Color.orange.opacity(0.7))
                        .frame(width: 1.5, height: barHeight)
                        .offset(x: max(0, warningX - 0.75))
                }

                // Instantaneous raw score indicator pip when active.
                if clampedRaw > 0.01 {
                    Circle()
                        .fill(Color.primary.opacity(0.75))
                        .frame(width: 4, height: 4)
                        .offset(x: min(max(0, rawX - 2), max(0, width - 4)))
                }

                // Prominent activation limit line.
                Capsule()
                    .fill(activationTint)
                    .frame(width: 2.5, height: barHeight + 4)
                    .offset(x: min(max(0, activationX - 1.25), max(0, width - 2.5)))
            }
            .frame(height: barHeight + 4)
            .animation(.easeOut(duration: 0.12), value: clampedValue)
            .animation(.easeOut(duration: 0.08), value: clampedRaw)
        }
        .frame(height: 14)
    }
}

private struct HoldProgressBar: View {
    let label: String
    let valueText: String
    let progress: Double
    let tint: Color

    private var clampedProgress: Double { min(1.0, max(0.0, progress)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(valueText)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(clampedProgress > 0 ? tint : .secondary)
            }

            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.quaternary)

                    Capsule()
                        .fill(tint)
                        .frame(width: proxy.size.width * clampedProgress)
                }
                .animation(.easeOut(duration: 0.12), value: clampedProgress)
            }
            .frame(height: 5)
        }
    }
}
