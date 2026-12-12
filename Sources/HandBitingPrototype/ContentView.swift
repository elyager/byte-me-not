import SwiftUI

struct ContentView: View {
    @ObservedObject var cameraService: CameraService
    let biteLogStore: BiteLogStore
    @ObservedObject var updaterController: UpdaterController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 16) {
            CameraPreviewView(
                session: cameraService.session,
                result: cameraService.detectionResult,
                isPreviewMirrored: cameraService.isPreviewMirrored,
                isTooClose: cameraService.behaviorSnapshot.isTooClose
            )
            .frame(minWidth: 960, minHeight: 640)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(alignment: .topLeading) {
                debugPanel
                    .padding(16)
            }

            HStack {
                Button("Start") {
                    cameraService.start()
                }
                Button("Stop") {
                    cameraService.stop()
                }
                Button("History (\(biteLogStore.todayCount) today)") {
                    biteLogStore.refreshDateBuckets()
                    openWindow(id: "history")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Toggle("Sound Alerts", isOn: $cameraService.isSoundEnabled)
                Spacer()
                Button("Check for Updates…") {
                    updaterController.checkForUpdates()
                }
                .disabled(!updaterController.canCheckForUpdates)
            }
        }
        .padding()
    }

    private var debugPanel: some View {
        ViewThatFits(in: .vertical) {
            debugPanelContent
            ScrollView {
                debugPanelContent
            }
        }
        .frame(maxWidth: 420, alignment: .topLeading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var debugPanelContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Milestone 2 Prototype")
                .font(.headline)

            Group {
                Text("Status: \(cameraService.statusText)")
                Text("Power: \(powerSummary)")
                Text("Phase: \(cameraService.monitoringSnapshot.phase.rawValue)")
                Text("Time left: \(formatOptionalSeconds(cameraService.monitoringSnapshot.secondsRemaining))")
                if let reason = cameraService.monitoringSnapshot.pauseReason {
                    Text("Reason: \(reason)")
                }
                if cameraService.monitoringSnapshot.phase == .monitoring && cameraService.monitoringSnapshot.noFaceSeconds > 0 {
                    Text("No face: \(cameraService.monitoringSnapshot.noFaceSeconds)s / \(cameraService.monitoringSnapshot.awayThresholdSeconds)s")
                }
                Text(String(format: "Vision FPS: %.1f", cameraService.currentTargetFPS))
                Text("Cycle: \(cameraService.monitoringSnapshot.cycleIndex)")
                Text("Alerting: \(cameraService.isAlerting ? "Yes" : "No")")
                Text("Today (7 AM–7 AM): \(biteLogStore.todayBiteCount) \(biteLogStore.todayBiteCount == 1 ? "bite" : "bites"), \(biteLogStore.todayTooCloseCount) too close (total: \(biteLogStore.entries.count))")
                Text("Face visible: \(cameraService.detectionResult.faceBoundingBox == nil ? "No" : "Yes")")
                Text(String(format: "Face scale: %.2f (smoothed: %.2f)", cameraService.detectionResult.faceScale, cameraService.behaviorSnapshot.smoothedFaceScale))
                Text("Too close: \(cameraService.behaviorSnapshot.isTooClose ? "Yes" : "No") (frames: \(cameraService.behaviorSnapshot.framesTooClose))")
                Text("Mouth points: \(cameraService.detectionResult.mouthPoints.count)")
                Text("Hand points: \(cameraService.detectionResult.handPoints.count)")
                Text(String(format: "Nearest hand distance: %.3f", cameraService.detectionResult.nearestHandDistance ?? -1))
                Text(String(format: "Raw proximity score: %.2f", cameraService.detectionResult.handNearMouthScore))
                Text(String(format: "Smoothed score: %.2f", cameraService.behaviorSnapshot.smoothedScore))
                Text("State: \(cameraService.behaviorSnapshot.state.label)")
                Text("Near frames: \(cameraService.behaviorSnapshot.framesNearMouth)")
                Text("Contact frames: \(cameraService.behaviorSnapshot.framesInContact)")
                Text("Clear frames: \(cameraService.behaviorSnapshot.framesClear)")
                Text("Eating suppressed: \(eatingSuppressionSummary)")
                if let label = cameraService.behaviorSnapshot.lastEatingLabel ?? cameraService.detectionResult.eatingLabel {
                    let confidence = cameraService.behaviorSnapshot.lastEatingLabel != nil
                        ? cameraService.behaviorSnapshot.lastEatingConfidence
                        : cameraService.detectionResult.eatingConfidence
                    Text(String(format: "Eating match: %@ (%.2f)", label, confidence))
                }
            }

            Divider()

            Group {
                tuningRow(
                    title: "Near threshold",
                    value: cameraService.behaviorTuning.nearThreshold,
                    range: 0.3...0.9,
                    step: 0.01,
                    format: "%.2f"
                ) { cameraService.behaviorTuning.nearThreshold = $0 }

                tuningRow(
                    title: "Contact threshold",
                    value: cameraService.behaviorTuning.contactThreshold,
                    range: 0.4...1.0,
                    step: 0.01,
                    format: "%.2f"
                ) { cameraService.behaviorTuning.contactThreshold = $0 }

                tuningRow(
                    title: "Clear threshold",
                    value: cameraService.behaviorTuning.clearThreshold,
                    range: 0.1...0.7,
                    step: 0.01,
                    format: "%.2f"
                ) { cameraService.behaviorTuning.clearThreshold = $0 }

                tuningRow(
                    title: "Smoothing",
                    value: cameraService.behaviorTuning.alpha,
                    range: 0.1...0.8,
                    step: 0.01,
                    format: "%.2f"
                ) { cameraService.behaviorTuning.alpha = $0 }

                tuningIntRow(
                    title: "Near frames",
                    value: cameraService.behaviorTuning.nearFramesRequired,
                    range: 1...12
                ) { cameraService.behaviorTuning.nearFramesRequired = $0 }

                tuningIntRow(
                    title: "Contact frames",
                    value: cameraService.behaviorTuning.contactFramesRequired,
                    range: 2...40
                ) { cameraService.behaviorTuning.contactFramesRequired = $0 }

                tuningIntRow(
                    title: "Clear frames",
                    value: cameraService.behaviorTuning.clearFramesRequired,
                    range: 1...12
                ) { cameraService.behaviorTuning.clearFramesRequired = $0 }

                Divider()

                Toggle("Too close alarm", isOn: Binding(
                    get: { cameraService.behaviorTuning.tooCloseEnabled },
                    set: { cameraService.behaviorTuning.tooCloseEnabled = $0 }
                ))

                tuningRow(
                    title: "Too close threshold",
                    value: cameraService.behaviorTuning.tooCloseThreshold,
                    range: 0.30...0.80,
                    step: 0.01,
                    format: "%.2f"
                ) { cameraService.behaviorTuning.tooCloseThreshold = $0 }

                tuningRow(
                    title: "Too close clear",
                    value: cameraService.behaviorTuning.tooCloseClearThreshold,
                    range: 0.25...0.75,
                    step: 0.01,
                    format: "%.2f"
                ) { cameraService.behaviorTuning.tooCloseClearThreshold = $0 }

                tuningIntRow(
                    title: "Too close frames",
                    value: cameraService.behaviorTuning.tooCloseFramesRequired,
                    range: 2...30
                ) { cameraService.behaviorTuning.tooCloseFramesRequired = $0 }

                Divider()

                Toggle("Exclude eating", isOn: Binding(
                    get: { cameraService.behaviorTuning.eatingExclusionEnabled },
                    set: { cameraService.behaviorTuning.eatingExclusionEnabled = $0 }
                ))

                tuningRow(
                    title: "Eating confidence",
                    value: cameraService.behaviorTuning.eatingConfidenceThreshold,
                    range: 0.05...0.80,
                    step: 0.05,
                    format: "%.2f"
                ) { cameraService.behaviorTuning.eatingConfidenceThreshold = $0 }

                tuningRow(
                    title: "Eating cooldown (s)",
                    value: cameraService.behaviorTuning.eatingCooldownSeconds,
                    range: 5...120,
                    step: 5,
                    format: "%.0f"
                ) { cameraService.behaviorTuning.eatingCooldownSeconds = $0 }
            }

            HStack {
                Button("Apply tuning") {
                    cameraService.applyBehaviorTuning()
                }
                Toggle("Preview mirrored", isOn: Binding(
                    get: { cameraService.isPreviewMirrored },
                    set: { cameraService.setPreviewMirrored($0) }
                ))
            }
        }
        .font(.system(.body, design: .monospaced))
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func tuningRow(
        title: String,
        value: Double,
        range: ClosedRange<Double>,
        step: Double,
        format: String,
        onChange: @escaping (Double) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(title): \(String(format: format, value))")
            Slider(
                value: Binding(
                    get: { value },
                    set: { onChange($0) }
                ),
                in: range,
                step: step
            )
        }
    }

    private func tuningIntRow(
        title: String,
        value: Int,
        range: ClosedRange<Int>,
        onChange: @escaping (Int) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(title): \(value)")
            Slider(
                value: Binding(
                    get: { Double(value) },
                    set: { onChange(Int($0.rounded())) }
                ),
                in: Double(range.lowerBound)...Double(range.upperBound),
                step: 1
            )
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
