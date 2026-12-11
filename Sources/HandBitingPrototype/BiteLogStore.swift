import Foundation
import Observation

struct BiteLogEntry: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let startedAt: Date
    var endedAt: Date?
    var peakScore: Double

    var isActive: Bool {
        endedAt == nil
    }

    func duration(asOf referenceDate: Date = Date()) -> TimeInterval {
        let end = endedAt ?? referenceDate
        return max(0, end.timeIntervalSince(startedAt))
    }
}

struct BiteDaySection: Identifiable, Hashable, Sendable {
    let id: Date
    let entries: [BiteLogEntry]
}

enum BiteHistoryFilter: String, CaseIterable, Identifiable, Sendable {
    case today = "Today"
    case last7Days = "Last 7 Days"
    case allTime = "All Time"

    var id: String { rawValue }
}

@MainActor
@Observable
final class BiteLogStore {
    let logFileURL: URL

    private(set) var entries: [BiteLogEntry] = []
    private(set) var activeEntryID: UUID?
    private(set) var todayCount: Int = 0
    private(set) var todayDuration: TimeInterval = 0
    private(set) var last7DaysCount: Int = 0
    private(set) var filteredEntries: [BiteLogEntry] = []
    private(set) var filteredSections: [BiteDaySection] = []
    private(set) var lastSaveError: String?

    var selectedFilter: BiteHistoryFilter = .allTime {
        didSet {
            if selectedFilter != oldValue {
                recomputeDerived()
            }
        }
    }

    init(fileURL: URL? = nil) {
        self.logFileURL = fileURL ?? Self.defaultLogFileURL()
        load()
    }

    static func defaultLogFileURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Byte Me Not", isDirectory: true)
            .appendingPathComponent("bite-logs.json")
    }

    func recordBiteStarted(at date: Date = Date(), score: Double) {
        if activeEntryID != nil {
            updateActiveBite(score: score)
            return
        }

        let entry = BiteLogEntry(
            id: UUID(),
            startedAt: date,
            endedAt: nil,
            peakScore: score
        )
        entries.insert(entry, at: 0)
        activeEntryID = entry.id
        recomputeDerived(now: date)
        save()
    }

    func updateActiveBite(score: Double) {
        guard let activeID = activeEntryID,
              let index = entries.firstIndex(where: { $0.id == activeID }) else {
            return
        }
        if score > entries[index].peakScore {
            entries[index].peakScore = score
            recomputeDerived()
        }
    }

    func recordBiteEnded(at date: Date = Date()) {
        guard let activeID = activeEntryID,
              let index = entries.firstIndex(where: { $0.id == activeID }) else {
            activeEntryID = nil
            return
        }
        entries[index].endedAt = max(entries[index].startedAt, date)
        activeEntryID = nil
        recomputeDerived(now: date)
        save()
    }

    func deleteEntry(id: UUID) {
        if activeEntryID == id {
            activeEntryID = nil
        }
        entries.removeAll { $0.id == id }
        recomputeDerived()
        save()
    }

    func clearAll() {
        activeEntryID = nil
        entries.removeAll()
        recomputeDerived()
        save()
    }

    func refreshDateBuckets(now: Date = Date()) {
        recomputeDerived(now: now)
    }

    func ensureLogFileExists() {
        if !FileManager.default.fileExists(atPath: logFileURL.path) {
            save()
        }
    }

    func csvString(for items: [BiteLogEntry]? = nil) -> String {
        let source = items ?? filteredEntries
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        var lines: [String] = ["id,started_at,ended_at,duration_seconds,peak_score"]
        lines.reserveCapacity(source.count + 1)

        for entry in source {
            let startText = formatter.string(from: entry.startedAt)
            let endText = entry.endedAt.map { formatter.string(from: $0) } ?? ""
            let durationText = String(format: "%.1f", entry.duration())
            let scoreText = String(format: "%.3f", entry.peakScore)
            lines.append("\(entry.id.uuidString),\(startText),\(endText),\(durationText),\(scoreText)")
        }

        return lines.joined(separator: "\n") + "\n"
    }

    private func load() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: logFileURL.path) else {
            entries = []
            recomputeDerived()
            return
        }

        do {
            let data = try Data(contentsOf: logFileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            var decoded = try decoder.decode([BiteLogEntry].self, from: data)

            // Finalize any entry left open if the app previously terminated unexpectedly.
            var repaired = false
            for idx in decoded.indices where decoded[idx].endedAt == nil {
                decoded[idx].endedAt = decoded[idx].startedAt
                repaired = true
            }

            decoded.sort { $0.startedAt > $1.startedAt }
            entries = decoded
            recomputeDerived()
            if repaired {
                save()
            }
        } catch {
            lastSaveError = "Failed to load logs: \(error.localizedDescription)"
            entries = []
            recomputeDerived()
        }
    }

    private func save() {
        do {
            let directory = logFileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(entries)
            try data.write(to: logFileURL, options: [.atomic])
            lastSaveError = nil
        } catch {
            lastSaveError = "Failed to save logs: \(error.localizedDescription)"
        }
    }

    private func recomputeDerived(now: Date = Date()) {
        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: now)
        let sevenDaysAgo = calendar.date(byAdding: .day, value: -6, to: startOfToday) ?? startOfToday

        var todayEvents = 0
        var todaySeconds: TimeInterval = 0
        var weekEvents = 0

        for entry in entries {
            if entry.startedAt >= startOfToday {
                todayEvents += 1
                todaySeconds += entry.duration(asOf: now)
            }
            if entry.startedAt >= sevenDaysAgo {
                weekEvents += 1
            }
        }

        todayCount = todayEvents
        todayDuration = todaySeconds
        last7DaysCount = weekEvents

        let matching: [BiteLogEntry]
        switch selectedFilter {
        case .today:
            matching = entries.filter { $0.startedAt >= startOfToday }
        case .last7Days:
            matching = entries.filter { $0.startedAt >= sevenDaysAgo }
        case .allTime:
            matching = entries
        }

        filteredEntries = matching

        var grouped: [Date: [BiteLogEntry]] = [:]
        for entry in matching {
            let day = calendar.startOfDay(for: entry.startedAt)
            grouped[day, default: []].append(entry)
        }

        filteredSections = grouped
            .map { BiteDaySection(id: $0.key, entries: $0.value) }
            .sorted { $0.id > $1.id }
    }
}
