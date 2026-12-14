import AppKit
import ByteMeNotCore
import SwiftUI
import UniformTypeIdentifiers

private enum HistoryWindowTab: String, CaseIterable, Identifiable {
    case log = "Activity Log"
    case analytics = "Trends & Streaks"

    var id: String { rawValue }
}

struct BiteHistoryView: View {
    @Bindable var store: BiteLogStore
    @State private var selectedTab: HistoryWindowTab = .log
    @State private var isConfirmingClear = false
    @State private var exportError: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("View", selection: $selectedTab) {
                    ForEach(HistoryWindowTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 280)

                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            if selectedTab == .analytics {
                AnalyticsDashboardView(entries: store.entries)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                BiteHistoryHeaderView(
                todayCount: store.todayCount,
                todayBiteCount: store.todayBiteCount,
                todayTooCloseCount: store.todayTooCloseCount,
                todayDuration: store.todayDuration,
                last7DaysCount: store.last7DaysCount,
                last7DaysBiteCount: store.last7DaysBiteCount,
                last7DaysTooCloseCount: store.last7DaysTooCloseCount,
                totalCount: store.entries.count,
                totalBiteCount: store.totalBiteCount,
                totalTooCloseCount: store.totalTooCloseCount,
                hourlyTimeline: store.hourlyTimeline,
                selectedFilter: $store.selectedFilter,
                selectedKindFilter: $store.selectedKindFilter
            )
            .padding(16)

            Divider()

            if store.filteredSections.isEmpty {
                ContentUnavailableView(
                    "No Activity Logs",
                    systemImage: "hand.raised",
                    description: Text(emptyDescription)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(store.filteredSections) { section in
                        Section {
                            ForEach(section.entries) { entry in
                                BiteLogRowView(entry: entry) {
                                    store.deleteEntry(id: entry.id)
                                }
                            }
                        } header: {
                            HStack {
                                Text(dayHeaderTitle(for: section.id))
                                Spacer()
                                Text(sectionSummary(for: section))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }

            if let errorMessage = exportError ?? store.lastSaveError {
                Divider()
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
            }

            Divider()

            HStack(spacing: 12) {
                Button("Reveal Log File") {
                    store.ensureLogFileExists()
                    NSWorkspace.shared.activateFileViewerSelecting([store.logFileURL])
                }

                Button("Export CSV…") {
                    exportCSV()
                }
                .disabled(store.filteredEntries.isEmpty)

                Spacer()

                Button("Clear History…", role: .destructive) {
                    isConfirmingClear = true
                }
                .disabled(store.entries.isEmpty)
            }
            .padding(12)
        }
        .frame(minWidth: 620, minHeight: 580)
        .onAppear {
            store.refreshDateBuckets()
        }
        .confirmationDialog(
            "Clear all activity logs?",
            isPresented: $isConfirmingClear,
            titleVisibility: .visible
        ) {
            Button("Clear All Logs", role: .destructive) {
                store.clearAll()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently deletes all saved events from \(store.logFileURL.lastPathComponent).")
        }
    }

    private var emptyDescription: String {
        switch store.selectedFilter {
        case .today:
            return "No events have been recorded for today (since 7:00 AM)."
        case .last7Days:
            return "No events have been recorded in the last 7 days."
        case .allTime:
            return "Detected hand-biting and too-close events are saved automatically so you can review them later."
        }
    }

    private func dayHeaderTitle(for logicalDayStart: Date) -> String {
        let todayStart = store.currentLogicalDayStart
        let yesterdayStart = BiteLogStore.addingLogicalDays(-1, to: todayStart)
        let dateText = logicalDayStart.formatted(date: .abbreviated, time: .omitted)

        if logicalDayStart == todayStart {
            return "Today — \(dateText) (7 AM – 7 AM)"
        }
        if logicalDayStart == yesterdayStart {
            return "Yesterday — \(dateText) (7 AM – 7 AM)"
        }
        return "\(dateText) (7 AM – 7 AM)"
    }

    private func sectionSummary(for section: BiteDaySection) -> String {
        let bites = section.handBitingCount
        let close = section.tooCloseCount
        if bites > 0 && close > 0 {
            return "\(bites) \(bites == 1 ? "bite" : "bites") · \(close) too close"
        }
        if bites > 0 {
            return "\(bites) \(bites == 1 ? "bite" : "bites")"
        }
        if close > 0 {
            return "\(close) too close"
        }
        return "0 events"
    }

    private func exportCSV() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "byte-me-not-logs.csv"

        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        let csv = store.csvString(for: store.filteredEntries)
        do {
            try csv.write(to: url, atomically: true, encoding: .utf8)
            exportError = nil
        } catch {
            exportError = "Failed to export CSV: \(error.localizedDescription)"
        }
    }
}

private struct BiteHistoryHeaderView: View {
    let todayCount: Int
    let todayBiteCount: Int
    let todayTooCloseCount: Int
    let todayDuration: TimeInterval
    let last7DaysCount: Int
    let last7DaysBiteCount: Int
    let last7DaysTooCloseCount: Int
    let totalCount: Int
    let totalBiteCount: Int
    let totalTooCloseCount: Int
    let hourlyTimeline: [BiteHourlyBucket]
    @Binding var selectedFilter: BiteHistoryFilter
    @Binding var selectedKindFilter: BiteEventKindFilter

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                BiteStatCardView(
                    title: "Today (7 AM – 7 AM)",
                    value: "\(todayCount)",
                    subtitle: "\(todayBiteCount) \(todayBiteCount == 1 ? "bite" : "bites") · \(todayTooCloseCount) too close · \(formatDuration(todayDuration))"
                )
                BiteStatCardView(
                    title: "Last 7 Days",
                    value: "\(last7DaysCount)",
                    subtitle: "\(last7DaysBiteCount) \(last7DaysBiteCount == 1 ? "bite" : "bites") · \(last7DaysTooCloseCount) too close"
                )
                BiteStatCardView(
                    title: "All Time",
                    value: "\(totalCount)",
                    subtitle: "\(totalBiteCount) \(totalBiteCount == 1 ? "bite" : "bites") · \(totalTooCloseCount) too close"
                )
            }

            DayTimelineView(
                buckets: hourlyTimeline,
                title: timelineTitle
            )

            HStack(spacing: 12) {
                Picker("Range", selection: $selectedFilter) {
                    ForEach(BiteHistoryFilter.allCases) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Picker("Event Type", selection: $selectedKindFilter) {
                    ForEach(BiteEventKindFilter.allCases) { kindFilter in
                        Text(kindFilter.rawValue).tag(kindFilter)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 240)
            }
        }
    }

    private var timelineTitle: String {
        switch selectedFilter {
        case .today:
            return "Today's Timeline (7 AM – 7 AM)"
        case .last7Days:
            return "Day Timeline — Last 7 Days (7 AM – 7 AM)"
        case .allTime:
            return "Day Timeline — All Time (7 AM – 7 AM)"
        }
    }
}

private struct DayTimelineView: View {
    let buckets: [BiteHourlyBucket]
    let title: String

    private var maxCount: Int {
        max(1, buckets.map(\.totalCount).max() ?? 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 10) {
                    LegendDot(color: .orange, label: "Hand Biting")
                    LegendDot(color: .blue, label: "Too Close")
                }
            }

            HStack(alignment: .bottom, spacing: 3) {
                ForEach(buckets) { bucket in
                    VStack(spacing: 0) {
                        if bucket.totalCount == 0 {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(.quaternary.opacity(0.6))
                                .frame(height: 3)
                        } else {
                            let maxBarHeight: CGFloat = 56
                            let totalHeight = max(6, maxBarHeight * CGFloat(bucket.totalCount) / CGFloat(maxCount))
                            let tooCloseHeight = totalHeight * CGFloat(bucket.tooCloseCount) / CGFloat(bucket.totalCount)
                            let biteHeight = totalHeight - tooCloseHeight

                            VStack(spacing: 1) {
                                if bucket.tooCloseCount > 0 {
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(.blue)
                                        .frame(height: max(2, tooCloseHeight))
                                }
                                if bucket.handBitingCount > 0 {
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(.orange)
                                        .frame(height: max(2, biteHeight))
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 56, alignment: .bottom)
                    .overlay(alignment: .leading) {
                        if bucket.hour == 0 {
                            Rectangle()
                                .fill(.secondary.opacity(0.35))
                                .frame(width: 1)
                                .offset(x: -1.5)
                        }
                    }
                    .help(tooltip(for: bucket))
                }
            }

            HStack {
                Text("7a")
                Spacer()
                Text("10a")
                Spacer()
                Text("1p")
                Spacer()
                Text("4p")
                Spacer()
                Text("7p")
                Spacer()
                Text("10p")
                Spacer()
                Text("1a")
                Spacer()
                Text("4a")
                Spacer()
                Text("7a")
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }

    private func tooltip(for bucket: BiteHourlyBucket) -> String {
        if bucket.totalCount == 0 {
            return "\(bucket.hourRangeLabel): No events"
        }
        return "\(bucket.hourRangeLabel): \(bucket.handBitingCount) \(bucket.handBitingCount == 1 ? "bite" : "bites"), \(bucket.tooCloseCount) too close"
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

private struct BiteStatCardView: View {
    let title: String
    let value: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title2.bold().monospacedDigit())
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct BiteLogRowView: View {
    let entry: BiteLogEntry
    let onDelete: () -> Void

    private var iconName: String {
        if entry.isActive {
            return "exclamationmark.triangle.fill"
        }
        switch entry.kind {
        case .handBiting:
            return "hand.raised.fill"
        case .tooClose:
            return "eye.trianglebadge.exclamationmark"
        }
    }

    private var iconStyle: AnyShapeStyle {
        switch entry.kind {
        case .handBiting:
            return AnyShapeStyle(.orange)
        case .tooClose:
            return AnyShapeStyle(.blue)
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: iconName)
                .foregroundStyle(iconStyle)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.startedAt.formatted(date: .omitted, time: .standard))
                        .font(.body.monospacedDigit())
                    Text(entry.kind.displayName)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            entry.kind == .handBiting ? AnyShapeStyle(.orange.opacity(0.16)) : AnyShapeStyle(.blue.opacity(0.16)),
                            in: Capsule()
                        )
                        .foregroundStyle(iconStyle)
                }
                Text(String(format: "%@: %.2f", entry.kind.metricLabel, entry.peakScore))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Text(entry.isActive ? "In progress" : formatDuration(entry.duration()))
                .font(.callout.monospacedDigit())
                .foregroundStyle(entry.isActive ? iconStyle : AnyShapeStyle(.secondary))

            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Delete entry")
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button("Delete Entry", role: .destructive, action: onDelete)
        }
    }
}

private func formatDuration(_ seconds: TimeInterval) -> String {
    let rounded = Int(seconds.rounded())
    if rounded < 60 {
        return "\(rounded)s"
    }
    let minutes = rounded / 60
    let remainingSeconds = rounded % 60
    return "\(minutes)m \(remainingSeconds)s"
}
