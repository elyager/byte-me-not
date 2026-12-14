import ByteMeNotCore
import Charts
import SwiftUI

struct AnalyticsDashboardView: View {
    let entries: [BiteLogEntry]
    @State private var selectedWindow: HabitAnalyticsWindow = .days14

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let snapshot = HabitAnalyticsCalculator.compute(
                entries: entries,
                window: selectedWindow,
                now: context.date
            )

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headerControls(snapshot: snapshot)
                    streakCards(snapshot: snapshot)
                    dailyTrendCard(snapshot: snapshot)
                    weeklyRollupCard(snapshot: snapshot)
                    peakTriggerHoursCard(snapshot: snapshot)
                }
                .padding(16)
            }
        }
    }

    private func headerControls(snapshot: HabitAnalyticsSnapshot) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Habit Trends & Streaks")
                    .font(.headline)
                Text("Logical days reset at 7:00 AM · Too-close reminders do not break bite-free streaks")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Picker("Window", selection: $selectedWindow) {
                ForEach(HabitAnalyticsWindow.allCases) { window in
                    Text(window.title).tag(window)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 170)
        }
    }

    private func streakCards(snapshot: HabitAnalyticsSnapshot) -> some View {
        let streaks = snapshot.streaks

        return LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: 10),
                GridItem(.flexible(), spacing: 10),
                GridItem(.flexible(), spacing: 10)
            ],
            spacing: 10
        ) {
            AnalyticsMetricCard(
                title: "Current Bite-Free Streak",
                primaryValue: streaks.hasAnyHistory
                    ? HabitAnalyticsCalculator.formatDuration(streaks.currentBiteFreeDuration)
                    : "No history",
                secondaryValue: streakDaysLabel(
                    days: streaks.currentBiteFreeDays,
                    isActiveBite: streaks.isHandBitingCurrentlyActive,
                    hasHistory: streaks.hasAnyHistory
                ),
                tint: streaks.isHandBitingCurrentlyActive ? .red : .green
            )

            AnalyticsMetricCard(
                title: "Longest Bite-Free Streak",
                primaryValue: streaks.hasAnyHistory
                    ? HabitAnalyticsCalculator.formatDuration(streaks.longestBiteFreeDuration)
                    : "0m",
                secondaryValue: "\(streaks.longestBiteFreeDays) \(streaks.longestBiteFreeDays == 1 ? "day" : "days") best run",
                tint: .mint
            )

            AnalyticsMetricCard(
                title: "\(snapshot.window.fullTitle)",
                primaryValue: "\(snapshot.windowHandBitingCount) \(snapshot.windowHandBitingCount == 1 ? "bite" : "bites")",
                secondaryValue: windowSecondarySummary(snapshot: snapshot),
                tint: snapshot.windowHandBitingCount == 0 ? .green : .orange
            )
        }
    }

    private func dailyTrendCard(snapshot: HabitAnalyticsSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Daily Alerts (\(snapshot.window.fullTitle))")
                        .font(.subheadline.weight(.semibold))
                    Text("\(snapshot.windowBiteFreeDays) of \(snapshot.window.dayCount) days completely bite-free")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 12) {
                    LegendDot(color: .red, label: "Hand Biting")
                    LegendDot(color: .yellow, label: "Too Close")
                }
            }

            if !snapshot.streaks.hasAnyHistory {
                emptySectionHint("Daily charts populate automatically as hand-biting or too-close events are logged.")
            } else {
                Chart {
                    ForEach(snapshot.dailyBuckets) { bucket in
                        BarMark(
                            x: .value("Day", bucket.logicalDayStart, unit: .day),
                            y: .value("Hand Biting", bucket.handBitingCount)
                        )
                        .foregroundStyle(Color.red.opacity(0.85))
                        .position(by: .value("Kind", "Hand Biting"))

                        if bucket.tooCloseCount > 0 {
                            BarMark(
                                x: .value("Day", bucket.logicalDayStart, unit: .day),
                                y: .value("Too Close", bucket.tooCloseCount)
                            )
                            .foregroundStyle(Color.yellow.opacity(0.85))
                            .position(by: .value("Kind", "Too Close"))
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day, count: selectedWindow == .days30 ? 5 : (selectedWindow == .days14 ? 2 : 1))) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day(), centered: true)
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading)
                }
                .frame(height: 165)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func weeklyRollupCard(snapshot: HabitAnalyticsSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Weekly Hand-Biting Rollup (7 AM Weeks)")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let delta = snapshot.weekOverWeekDelta {
                    Text(weekDeltaText(delta))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(delta <= 0 ? .green : .orange)
                }
            }

            Chart(snapshot.weeklyBuckets) { week in
                BarMark(
                    x: .value("Week", weekLabel(week)),
                    y: .value("Hand Biting Alerts", week.handBitingCount)
                )
                .foregroundStyle(Color.red.opacity(0.8))
                .cornerRadius(4)
                .annotation(position: .top, spacing: 2) {
                    Text("\(week.handBitingCount)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading)
            }
            .frame(height: 135)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func peakTriggerHoursCard(snapshot: HabitAnalyticsSnapshot) -> some View {
        let topIDs = Set(snapshot.topTriggerHours.map(\.id))

        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Peak Trigger Hours (\(snapshot.window.fullTitle))")
                    .font(.subheadline.weight(.semibold))
                Text("Grouped from 7:00 AM to 6:59 AM across your selected window")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if snapshot.topTriggerHours.isEmpty {
                emptySectionHint("No hand-biting events in this window — no peak risk hours detected.")
            } else {
                HStack(spacing: 8) {
                    ForEach(Array(snapshot.topTriggerHours.enumerated()), id: \.element.id) { index, peak in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("#\(index + 1) · \(peak.hourRangeLabel)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text("\(peak.handBitingCount) \(peak.handBitingCount == 1 ? "bite" : "bites") (\(Int((peak.share * 100).rounded()))%)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.orange.opacity(0.14))
                        )
                    }
                    Spacer()
                }

                Chart(snapshot.hourlyDistribution) { bucket in
                    BarMark(
                        x: .value("Hour", bucket.shortLabel),
                        y: .value("Hand Biting", bucket.handBitingCount)
                    )
                    .foregroundStyle(topIDs.contains(bucket.id) ? Color.orange : Color.red.opacity(0.55))
                    .cornerRadius(3)
                }
                .chartXAxis {
                    AxisMarks(values: snapshot.hourlyDistribution.compactMap { $0.id % 3 == 0 ? $0.shortLabel : nil })
                }
                .chartYAxis {
                    AxisMarks(position: .leading)
                }
                .frame(height: 120)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func streakDaysLabel(days: Int, isActiveBite: Bool, hasHistory: Bool) -> String {
        if !hasHistory {
            return "Starts after first logged event"
        }
        if isActiveBite {
            return "Bite active right now"
        }
        return "\(days) consecutive bite-free \(days == 1 ? "day" : "days")"
    }

    private func windowSecondarySummary(snapshot: HabitAnalyticsSnapshot) -> String {
        let durationText = HabitAnalyticsCalculator.formatDuration(snapshot.windowBitingDuration)
        return "\(durationText) active · \(snapshot.windowTooCloseCount) too close"
    }

    private func weekDeltaText(_ delta: Int) -> String {
        if delta == 0 {
            return "Same as previous week"
        }
        if delta < 0 {
            return "\(abs(delta)) fewer vs previous week"
        }
        return "+\(delta) more vs previous week"
    }

    private func weekLabel(_ bucket: WeeklyHabitBucket) -> String {
        bucket.weekStartLogicalDay.formatted(.dateTime.month(.abbreviated).day())
    }

    private func emptySectionHint(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
    }
}

private struct AnalyticsMetricCard: View {
    let title: String
    let primaryValue: String
    let secondaryValue: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(primaryValue)
                .font(.title3.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
            Text(secondaryValue)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(tint.opacity(0.24), lineWidth: 1)
        )
    }
}

private struct LegendDot: View {
    let color: Color
    let label: String

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}
