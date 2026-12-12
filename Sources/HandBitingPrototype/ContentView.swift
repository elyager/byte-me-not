import AppKit
import SwiftUI

private enum SidePanelTab: String, CaseIterable, Identifiable {
    case statistics = "Statistics"
    case settings = "Settings"

    var id: Self { self }
}

struct ContentView: View {
    @ObservedObject var cameraService: CameraService
    let biteLogStore: BiteLogStore
    @ObservedObject var updaterController: UpdaterController
    @Environment(\.openWindow) private var openWindow

    @State private var selectedTab: SidePanelTab = .statistics
    @State private var isSidePanelVisible = true

    var body: some View {
        HStack(spacing: 0) {
            cameraStage
                .frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity)

            if isSidePanelVisible {
                Divider()

                SidePanelView(
                    cameraService: cameraService,
                    biteLogStore: biteLogStore,
                    selectedTab: $selectedTab,
                    onOpenHistory: openHistoryWindow
                )
                .frame(width: 330)
                .frame(maxHeight: .infinity)
            }
        }
        .frame(minWidth: isSidePanelVisible ? 900 : 600, minHeight: 540)
    }

    private var cameraStage: some View {
        VStack(spacing: 0) {
            CameraHeaderBar(
                cameraService: cameraService,
                biteLogStore: biteLogStore,
                isSidePanelVisible: $isSidePanelVisible,
                onOpenHistory: openHistoryWindow
            )

            Divider()

            CameraPreviewView(
                session: cameraService.session,
                result: cameraService.detectionResult,
                isPreviewMirrored: cameraService.isPreviewMirrored,
                isTooClose: cameraService.behaviorSnapshot.isTooClose
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(.separator.opacity(0.6), lineWidth: 1)
            )
            .padding(12)

            Divider()

            CameraControlBar(
                cameraService: cameraService,
                updaterController: updaterController
            )
        }
    }

    private func openHistoryWindow() {
        biteLogStore.refreshDateBuckets()
        openWindow(id: "history")
        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct CameraHeaderBar: View {
    @ObservedObject var cameraService: CameraService
    let biteLogStore: BiteLogStore
    @Binding var isSidePanelVisible: Bool
    let onOpenHistory: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                Text(cameraService.statusText)
                    .font(.headline)
                    .lineLimit(1)
            }

            StateBadgeView(
                snapshot: cameraService.behaviorSnapshot,
                isAlerting: cameraService.isAlerting
            )

            Spacer()

            Button(action: onOpenHistory) {
                Label("History (\(biteLogStore.todayCount) today)", systemImage: "clock.arrow.circlepath")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    isSidePanelVisible.toggle()
                }
            } label: {
                Image(systemName: "sidebar.right")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(isSidePanelVisible ? "Hide Side Panel" : "Show Side Panel")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var statusColor: Color {
        if cameraService.isAlerting {
            return .red
        }
        switch cameraService.monitoringSnapshot.phase {
        case .monitoring:
            return .green
        case .resting, .paused:
            return .orange
        case .away, .suspended:
            return .secondary
        }
    }
}

private struct CameraControlBar: View {
    @ObservedObject var cameraService: CameraService
    @ObservedObject var updaterController: UpdaterController

    private var isSuspended: Bool {
        cameraService.monitoringSnapshot.phase == .suspended
    }

    var body: some View {
        HStack(spacing: 12) {
            if isSuspended {
                Button {
                    cameraService.start()
                } label: {
                    Label("Start Monitoring", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button {
                    cameraService.stop()
                } label: {
                    Label("Stop Monitoring", systemImage: "stop.fill")
                }
                .buttonStyle(.bordered)
            }

            Divider()
                .frame(height: 18)

            Toggle("Sound Alerts", isOn: $cameraService.isSoundEnabled)
                .toggleStyle(.checkbox)

            Toggle(
                "Mirror",
                isOn: Binding(
                    get: { cameraService.isPreviewMirrored },
                    set: { cameraService.setPreviewMirrored($0) }
                )
            )
            .toggleStyle(.checkbox)

            Spacer()

            Button("Check for Updates…") {
                updaterController.checkForUpdates()
            }
            .buttonStyle(.bordered)
            .disabled(!updaterController.canCheckForUpdates)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

private struct StateBadgeView: View {
    let snapshot: BehaviorSnapshot
    let isAlerting: Bool

    var body: some View {
        Text(label)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(0.16), in: Capsule())
            .foregroundStyle(tint)
    }

    private var label: String {
        if snapshot.isEatingSuppressed {
            let remaining = max(1, Int(ceil(snapshot.eatingCooldownRemaining)))
            return "Eating (\(remaining)s)"
        }
        if isAlerting {
            switch snapshot.activeAlertReason {
            case .handBitingAndTooClose:
                return "Hand Biting · Too Close"
            case .handBiting:
                return "Hand Biting"
            case .tooClose:
                return "Too Close"
            case nil:
                return "Alerting"
            }
        }
        switch snapshot.state {
        case .idle:
            return "Clear"
        case .nearMouth:
            return "Hand Near Mouth"
        case .likelyContact:
            return "Likely Contact"
        }
    }

    private var tint: Color {
        if snapshot.isEatingSuppressed {
            return .cyan
        }
        if isAlerting {
            return .red
        }
        switch snapshot.state {
        case .idle:
            return .secondary
        case .nearMouth:
            return .orange
        case .likelyContact:
            return .red
        }
    }
}

private struct SidePanelView: View {
    @ObservedObject var cameraService: CameraService
    let biteLogStore: BiteLogStore
    @Binding var selectedTab: SidePanelTab
    let onOpenHistory: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Picker("Panel", selection: $selectedTab) {
                ForEach(SidePanelTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(12)

            Divider()

            switch selectedTab {
            case .statistics:
                StatisticsPanelView(
                    cameraService: cameraService,
                    biteLogStore: biteLogStore,
                    onOpenHistory: onOpenHistory
                )
            case .settings:
                SettingsPanelView(cameraService: cameraService)
            }
        }
        .background(.windowBackground)
    }
}

private struct StatisticsPanelView: View {
    @ObservedObject var cameraService: CameraService
    let biteLogStore: BiteLogStore
    let onOpenHistory: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                todayCard
                sessionCard
                detectionCard
                eatingCard
            }
            .padding(12)
        }
    }

    private var todayCard: some View {
        PanelSectionCard(title: "Today (7 AM – 7 AM)") {
            HStack(spacing: 8) {
                MetricTileView(
                    title: "Bites",
                    value: "\(biteLogStore.todayBiteCount)",
                    tint: .orange
                )
                MetricTileView(
                    title: "Too Close",
                    value: "\(biteLogStore.todayTooCloseCount)",
                    tint: .blue
                )
                MetricTileView(
                    title: "All Time",
                    value: "\(biteLogStore.entries.count)",
                    tint: .secondary
                )
            }

            Button(action: onOpenHistory) {
                HStack {
                    Text("Open Activity History…")
                    Spacer()
                    Image(systemName: "arrow.up.right")
                        .font(.caption)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private var sessionCard: some View {
        PanelSectionCard(title: "Session & Power") {
            StatRow(label: "Status", value: cameraService.statusText)
            StatRow(label: "Phase", value: cameraService.monitoringSnapshot.phase.rawValue.capitalized)
            StatRow(label: "Time left", value: formatOptionalSeconds(cameraService.monitoringSnapshot.secondsRemaining))
            if let reason = cameraService.monitoringSnapshot.pauseReason {
                StatRow(label: "Reason", value: reason)
            }
            if cameraService.monitoringSnapshot.phase == .monitoring && cameraService.monitoringSnapshot.noFaceSeconds > 0 {
                StatRow(
                    label: "No face",
                    value: "\(cameraService.monitoringSnapshot.noFaceSeconds)s / \(cameraService.monitoringSnapshot.awayThresholdSeconds)s"
                )
            }
            StatRow(label: "Power", value: powerSummary)
            StatRow(label: "Vision FPS", value: String(format: "%.1f", cameraService.currentTargetFPS))
            StatRow(label: "Cycle", value: "\(cameraService.monitoringSnapshot.cycleIndex)")
        }
    }

    private var detectionCard: some View {
        PanelSectionCard(title: "Detection Telemetry") {
            StatRow(label: "State", value: stateDisplayLabel)
            StatRow(
                label: "Alerting",
                value: cameraService.isAlerting ? "Yes" : "No",
                valueColor: cameraService.isAlerting ? .red : .primary
            )
            StatRow(
                label: "Face visible",
                value: cameraService.detectionResult.faceBoundingBox == nil ? "No" : "Yes"
            )
            StatRow(
                label: "Face scale",
                value: String(
                    format: "%.2f (smooth %.2f)",
                    cameraService.detectionResult.faceScale,
                    cameraService.behaviorSnapshot.smoothedFaceScale
                )
            )
            StatRow(
                label: "Too close",
                value: "\(cameraService.behaviorSnapshot.isTooClose ? "Yes" : "No") (\(cameraService.behaviorSnapshot.framesTooClose)f)",
                valueColor: cameraService.behaviorSnapshot.isTooClose ? .blue : .primary
            )
            StatRow(
                label: "Proximity",
                value: String(
                    format: "%.2f (smooth %.2f)",
                    cameraService.detectionResult.handNearMouthScore,
                    cameraService.behaviorSnapshot.smoothedScore
                )
            )
            StatRow(
                label: "Nearest hand",
                value: cameraService.detectionResult.nearestHandDistance.map { String(format: "%.3f", $0) } ?? "—"
            )
            StatRow(
                label: "Landmarks",
                value: "\(cameraService.detectionResult.mouthPoints.count) mouth · \(cameraService.detectionResult.handPoints.count) hand"
            )
            StatRow(
                label: "Frames (N/C/Clr)",
                value: "\(cameraService.behaviorSnapshot.framesNearMouth) / \(cameraService.behaviorSnapshot.framesInContact) / \(cameraService.behaviorSnapshot.framesClear)"
            )
        }
    }

    private var eatingCard: some View {
        PanelSectionCard(title: "Eating Detection") {
            StatRow(label: "Suppressed", value: eatingSuppressionSummary)
            if let label = cameraService.behaviorSnapshot.lastEatingLabel ?? cameraService.detectionResult.eatingLabel {
                let confidence = cameraService.behaviorSnapshot.lastEatingLabel != nil
                    ? cameraService.behaviorSnapshot.lastEatingConfidence
                    : cameraService.detectionResult.eatingConfidence
                StatRow(label: "Last match", value: String(format: "%@ (%.2f)", label, confidence))
            }
        }
    }

    private var stateDisplayLabel: String {
        switch cameraService.behaviorSnapshot.state {
        case .idle:
            return "Idle"
        case .nearMouth:
            return "Near Mouth"
        case .likelyContact:
            return "Likely Contact"
        }
    }

    private var eatingSuppressionSummary: String {
        guard cameraService.behaviorSnapshot.isEatingSuppressed else { return "No" }
        let remaining = max(1, Int(ceil(cameraService.behaviorSnapshot.eatingCooldownRemaining)))
        return "Yes (\(remaining)s)"
    }

    private var powerSummary: String {
        let context = cameraService.systemContext
        let profile = context.powerProfile.rawValue
        if let level = context.batteryLevel {
            let source = context.isOnACPower ? "AC" : "Bat"
            return "\(source) \(level)% · \(profile)"
        }
        return profile
    }

    private func formatOptionalSeconds(_ totalSeconds: Int?) -> String {
        guard let totalSeconds else {
            return cameraService.monitoringSnapshot.phase == .monitoring ? "Continuous" : "--:--"
        }
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }
}

private struct SettingsPanelView: View {
    @ObservedObject var cameraService: CameraService

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    PanelSectionCard(title: "General") {
                        Toggle("Sound alerts", isOn: $cameraService.isSoundEnabled)
                        Toggle(
                            "Mirror camera preview",
                            isOn: Binding(
                                get: { cameraService.isPreviewMirrored },
                                set: { cameraService.setPreviewMirrored($0) }
                            )
                        )
                    }

                    PanelSectionCard(title: "Hand-Biting Detection") {
                        TuningSliderRow(
                            title: "Near threshold",
                            value: $cameraService.behaviorTuning.nearThreshold,
                            range: 0.30...0.90,
                            step: 0.01,
                            format: "%.2f"
                        )
                        TuningSliderRow(
                            title: "Contact threshold",
                            value: $cameraService.behaviorTuning.contactThreshold,
                            range: 0.40...1.00,
                            step: 0.01,
                            format: "%.2f"
                        )
                        TuningSliderRow(
                            title: "Clear threshold",
                            value: $cameraService.behaviorTuning.clearThreshold,
                            range: 0.10...0.70,
                            step: 0.01,
                            format: "%.2f"
                        )
                        TuningSliderRow(
                            title: "Smoothing (alpha)",
                            value: $cameraService.behaviorTuning.alpha,
                            range: 0.10...0.80,
                            step: 0.01,
                            format: "%.2f"
                        )
                        TuningIntSliderRow(
                            title: "Near frames",
                            value: $cameraService.behaviorTuning.nearFramesRequired,
                            range: 1...12
                        )
                        TuningIntSliderRow(
                            title: "Contact frames",
                            value: $cameraService.behaviorTuning.contactFramesRequired,
                            range: 2...40
                        )
                        TuningIntSliderRow(
                            title: "Clear frames",
                            value: $cameraService.behaviorTuning.clearFramesRequired,
                            range: 1...12
                        )
                    }

                    PanelSectionCard(title: "Too-Close Alarm") {
                        Toggle("Enable too-close alarm", isOn: $cameraService.behaviorTuning.tooCloseEnabled)

                        VStack(alignment: .leading, spacing: 8) {
                            TuningSliderRow(
                                title: "Too close threshold",
                                value: $cameraService.behaviorTuning.tooCloseThreshold,
                                range: 0.30...0.80,
                                step: 0.01,
                                format: "%.2f"
                            )
                            TuningSliderRow(
                                title: "Too close clear",
                                value: $cameraService.behaviorTuning.tooCloseClearThreshold,
                                range: 0.25...0.75,
                                step: 0.01,
                                format: "%.2f"
                            )
                            TuningIntSliderRow(
                                title: "Too close frames",
                                value: $cameraService.behaviorTuning.tooCloseFramesRequired,
                                range: 2...30
                            )
                        }
                        .disabled(!cameraService.behaviorTuning.tooCloseEnabled)
                        .opacity(cameraService.behaviorTuning.tooCloseEnabled ? 1.0 : 0.45)
                    }

                    PanelSectionCard(title: "Eating Exclusion") {
                        Toggle("Exclude eating", isOn: $cameraService.behaviorTuning.eatingExclusionEnabled)

                        VStack(alignment: .leading, spacing: 8) {
                            TuningSliderRow(
                                title: "Confidence threshold",
                                value: $cameraService.behaviorTuning.eatingConfidenceThreshold,
                                range: 0.05...0.80,
                                step: 0.05,
                                format: "%.2f"
                            )
                            TuningSliderRow(
                                title: "Cooldown (s)",
                                value: $cameraService.behaviorTuning.eatingCooldownSeconds,
                                range: 5...120,
                                step: 5,
                                format: "%.0f"
                            )
                        }
                        .disabled(!cameraService.behaviorTuning.eatingExclusionEnabled)
                        .opacity(cameraService.behaviorTuning.eatingExclusionEnabled ? 1.0 : 0.45)
                    }
                }
                .padding(12)
            }

            Divider()

            HStack {
                Button("Reset Defaults") {
                    cameraService.behaviorTuning = .default
                    cameraService.applyBehaviorTuning()
                }
                .buttonStyle(.bordered)

                Spacer()

                Button("Apply Tuning") {
                    cameraService.applyBehaviorTuning()
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(12)
        }
    }
}

private struct PanelSectionCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct MetricTileView: View {
    let title: String
    let value: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.bold().monospacedDigit())
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(.background.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct StatRow: View {
    let label: String
    let value: String
    var valueColor: Color = .primary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.callout.monospacedDigit())
                .foregroundStyle(valueColor)
                .multilineTextAlignment(.trailing)
        }
    }
}

private struct TuningSliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                    .font(.callout)
                Spacer()
                Text(String(format: format, value))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range, step: step)
                .controlSize(.small)
        }
    }
}

private struct TuningIntSliderRow: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                    .font(.callout)
                Spacer()
                Text("\(value)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: Binding(
                    get: { Double(value) },
                    set: { value = Int($0.rounded()) }
                ),
                in: Double(range.lowerBound)...Double(range.upperBound),
                step: 1
            )
            .controlSize(.small)
        }
    }
}
