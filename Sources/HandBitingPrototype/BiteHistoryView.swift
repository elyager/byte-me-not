import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct BiteHistoryView: View {
    @Bindable var store: BiteLogStore
    @State private var isConfirmingClear = false
    @State private var exportError: String?

    var body: some View {
        VStack(spacing: 0) {
            BiteHistoryHeaderView(
                todayCount: store.todayCount,
                todayDuration: store.todayDuration,
                last7DaysCount: store.last7DaysCount,
                totalCount: store.entries.count,
                selectedFilter: $store.selectedFilter
            )
            .padding(16)

            Divider()

            if store.filteredSections.isEmpty {
                ContentUnavailableView(
                    "No Hand-Biting Logs",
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
                                Text("\(section.entries.count) \(section.entries.count == 1 ? "event" : "events")")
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
        .frame(minWidth: 520, minHeight: 460)
        .onAppear {
            store.refreshDateBuckets()
        }
        .confirmationDialog(
            "Clear all hand-biting logs?",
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
            return "No hand-biting events have been recorded today."
        case .last7Days:
            return "No hand-biting events have been recorded in the last 7 days."
        case .allTime:
            return "Detected hand-biting events are saved automatically so you can review them later."
        }
    }

    private func dayHeaderTitle(for date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return "Today — \(date.formatted(date: .abbreviated, time: .omitted))"
        }
        if calendar.isDateInYesterday(date) {
            return "Yesterday — \(date.formatted(date: .abbreviated, time: .omitted))"
        }
        return date.formatted(date: .abbreviated, time: .omitted)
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
    let todayDuration: TimeInterval
    let last7DaysCount: Int
    let totalCount: Int
    @Binding var selectedFilter: BiteHistoryFilter

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                BiteStatCardView(
                    title: "Today",
                    value: "\(todayCount)",
                    subtitle: formatDuration(todayDuration)
                )
                BiteStatCardView(
                    title: "Last 7 Days",
                    value: "\(last7DaysCount)",
                    subtitle: last7DaysCount == 1 ? "event" : "events"
                )
                BiteStatCardView(
                    title: "All Time",
                    value: "\(totalCount)",
                    subtitle: totalCount == 1 ? "event" : "events"
                )
            }

            Picker("Range", selection: $selectedFilter) {
                ForEach(BiteHistoryFilter.allCases) { filter in
                    Text(filter.rawValue).tag(filter)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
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
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct BiteLogRowView: View {
    let entry: BiteLogEntry
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: entry.isActive ? "exclamationmark.triangle.fill" : "clock")
                .foregroundStyle(entry.isActive ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.startedAt.formatted(date: .omitted, time: .standard))
                    .font(.body.monospacedDigit())
                Text(String(format: "Peak score: %.2f", entry.peakScore))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Text(entry.isActive ? "In progress" : formatDuration(entry.duration()))
                .font(.callout.monospacedDigit())
                .foregroundStyle(entry.isActive ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))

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
