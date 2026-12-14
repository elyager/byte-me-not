import AppKit
import Foundation
import Observation

public enum BiteLogEventKind: String, Codable, CaseIterable, Hashable, Sendable {
    case handBiting
    case tooClose

    public var displayName: String {
        switch self {
        case .handBiting:
            return "Hand Biting"
        case .tooClose:
            return "Too Close"
        }
    }

    public var metricLabel: String {
        switch self {
        case .handBiting:
            return "Peak score"
        case .tooClose:
            return "Peak face scale"
        }
    }
}

public enum BiteEventKindFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case handBiting = "Hand Biting"
    case tooClose = "Too Close"

    public var id: String { rawValue }

    public func matches(_ kind: BiteLogEventKind) -> Bool {
        switch self {
        case .all:
            return true
        case .handBiting:
            return kind == .handBiting
        case .tooClose:
            return kind == .tooClose
        }
    }
}

public struct BiteLogEntry: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let kind: BiteLogEventKind
    public let startedAt: Date
    public var endedAt: Date?
    public var peakScore: Double

    enum CodingKeys: String, CodingKey {
        case id
        case kind
        case startedAt
        case endedAt
        case peakScore
    }

    public init(
        id: UUID,
        kind: BiteLogEventKind = .handBiting,
        startedAt: Date,
        endedAt: Date? = nil,
        peakScore: Double
    ) {
        self.id = id
        self.kind = kind
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.peakScore = peakScore
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        kind = try container.decodeIfPresent(BiteLogEventKind.self, forKey: .kind) ?? .handBiting
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        endedAt = try container.decodeIfPresent(Date.self, forKey: .endedAt)
        peakScore = try container.decode(Double.self, forKey: .peakScore)
    }

    public var isActive: Bool {
        endedAt == nil
    }

    public func duration(asOf referenceDate: Date = Date()) -> TimeInterval {
        let end = endedAt ?? referenceDate
        return max(0, end.timeIntervalSince(startedAt))
    }
}

public struct BiteDaySection: Identifiable, Hashable, Sendable {
    public let id: Date
    public let entries: [BiteLogEntry]

    public var handBitingCount: Int {
        entries.reduce(0) { $0 + ($1.kind == .handBiting ? 1 : 0) }
    }

    public var tooCloseCount: Int {
        entries.reduce(0) { $0 + ($1.kind == .tooClose ? 1 : 0) }
    }
}

public struct BiteHourlyBucket: Identifiable, Hashable, Sendable {
    /// Offset from `BiteLogStore.dayStartHour` (0 = 7 AM, 17 = 12 AM next morning, 23 = 6 AM next morning).
    public let id: Int
    /// Clock hour in 0...23.
    public let hour: Int
    public let handBitingCount: Int
    public let tooCloseCount: Int

    public var totalCount: Int {
        handBitingCount + tooCloseCount
    }

    public var shortLabel: String {
        switch hour {
        case 0:
            return "12a"
        case 1..<12:
            return "\(hour)a"
        case 12:
            return "12p"
        default:
            return "\(hour - 12)p"
        }
    }

    public var hourRangeLabel: String {
        let nextHour = (hour + 1) % 24
        return "\(Self.formattedHour(hour)) – \(Self.formattedHour(nextHour))"
    }

    private static func formattedHour(_ hour: Int) -> String {
        switch hour {
        case 0:
            return "12 AM"
        case 1..<12:
            return "\(hour) AM"
        case 12:
            return "12 PM"
        default:
            return "\(hour - 12) PM"
        }
    }
}

public enum BiteHistoryFilter: String, CaseIterable, Identifiable, Sendable {
    case today = "Today"
    case last7Days = "Last 7 Days"
    case allTime = "All Time"

    public var id: String { rawValue }
}

@MainActor
@Observable
public final class BiteLogStore {
    /// Logical days run from 7:00 AM to 7:00 AM the next morning.
    /// Early-morning events (12:00 AM – 6:59 AM) count toward the previous day.
    nonisolated public static let dayStartHour = 7

    public let logFileURL: URL

    public private(set) var entries: [BiteLogEntry] = []
    public private(set) var activeEntryIDs: [BiteLogEventKind: UUID] = [:]
    public private(set) var currentLogicalDayStart: Date = BiteLogStore.startOfLogicalDay(for: Date())
    public private(set) var todayCount: Int = 0
    public private(set) var todayBiteCount: Int = 0
    public private(set) var todayTooCloseCount: Int = 0
    public private(set) var todayDuration: TimeInterval = 0
    public private(set) var last7DaysCount: Int = 0
    public private(set) var last7DaysBiteCount: Int = 0
    public private(set) var last7DaysTooCloseCount: Int = 0
    public private(set) var totalBiteCount: Int = 0
    public private(set) var totalTooCloseCount: Int = 0
    public private(set) var filteredEntries: [BiteLogEntry] = []
    public private(set) var filteredSections: [BiteDaySection] = []
    public private(set) var hourlyTimeline: [BiteHourlyBucket] = []
    public private(set) var lastSaveError: String?

    public var activeEntryID: UUID? {
        activeEntryIDs[.handBiting]
    }

    public var selectedFilter: BiteHistoryFilter = .today {
        didSet {
            if selectedFilter != oldValue {
                recomputeDerived()
            }
        }
    }

    public var selectedKindFilter: BiteEventKindFilter = .all {
        didSet {
            if selectedKindFilter != oldValue {
                recomputeDerived()
            }
        }
    }

    @ObservationIgnored private nonisolated(unsafe) var rolloverTimer: Timer?
    @ObservationIgnored private nonisolated(unsafe) var systemObservers: [NSObjectProtocol] = []

    public init(fileURL: URL? = nil) {
        self.logFileURL = fileURL ?? Self.defaultLogFileURL()
        load()
        registerSystemObservers()
        scheduleNextDayRolloverRefresh()
    }

    deinit {
        rolloverTimer?.invalidate()
        for observer in systemObservers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    public static func defaultLogFileURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Byte Me Not", isDirectory: true)
            .appendingPathComponent("bite-logs.json")
    }

    /// Returns the 7:00 AM start timestamp of the logical day containing `date`.
    /// For times before 7:00 AM (00:00–06:59), returns 7:00 AM of the previous calendar day.
    nonisolated public static func startOfLogicalDay(for date: Date, calendar: Calendar = .current) -> Date {
        let midnight = calendar.startOfDay(for: date)
        let boundaryToday = calendar.date(bySettingHour: dayStartHour, minute: 0, second: 0, of: midnight)
            ?? midnight.addingTimeInterval(TimeInterval(dayStartHour * 3600))
        if date >= boundaryToday {
            return boundaryToday
        }
        let previousMidnight = calendar.date(byAdding: .day, value: -1, to: midnight)
            ?? midnight.addingTimeInterval(-86_400)
        return calendar.date(bySettingHour: dayStartHour, minute: 0, second: 0, of: previousMidnight)
            ?? previousMidnight.addingTimeInterval(TimeInterval(dayStartHour * 3600))
    }

    /// Returns the logical day start offset by `days` calendar days from `logicalDayStart`, anchored at 7:00 AM.
    nonisolated public static func addingLogicalDays(_ days: Int, to logicalDayStart: Date, calendar: Calendar = .current) -> Date {
        let anchorMidnight = calendar.startOfDay(for: logicalDayStart)
        let targetMidnight = calendar.date(byAdding: .day, value: days, to: anchorMidnight) ?? anchorMidnight
        return calendar.date(bySettingHour: dayStartHour, minute: 0, second: 0, of: targetMidnight)
            ?? targetMidnight.addingTimeInterval(TimeInterval(dayStartHour * 3600))
    }

    /// Returns the 0...23 bucket offset within a 7 AM – 7 AM logical day.
    nonisolated public static func timelineHourOffset(for date: Date, calendar: Calendar = .current) -> Int {
        let hour = calendar.component(.hour, from: date)
        return (hour - dayStartHour + 24) % 24
    }

    public func activeEntryID(for kind: BiteLogEventKind) -> UUID? {
        activeEntryIDs[kind]
    }

    public func recordEventStarted(_ kind: BiteLogEventKind, at date: Date = Date(), score: Double) {
        if activeEntryIDs[kind] != nil {
            updateActiveEvent(kind, score: score)
            return
        }

        let entry = BiteLogEntry(
            id: UUID(),
            kind: kind,
            startedAt: date,
            endedAt: nil,
            peakScore: score
        )
        entries.insert(entry, at: 0)
        activeEntryIDs[kind] = entry.id
        recomputeDerived(now: date)
        save()
    }

    public func updateActiveEvent(_ kind: BiteLogEventKind, score: Double) {
        guard let activeID = activeEntryIDs[kind],
              let index = entries.firstIndex(where: { $0.id == activeID }) else {
            return
        }
        if score > entries[index].peakScore {
            entries[index].peakScore = score
            recomputeDerived()
        }
    }

    public func recordEventEnded(_ kind: BiteLogEventKind, at date: Date = Date()) {
        guard let activeID = activeEntryIDs[kind],
              let index = entries.firstIndex(where: { $0.id == activeID }) else {
            activeEntryIDs.removeValue(forKey: kind)
            return
        }
        entries[index].endedAt = max(entries[index].startedAt, date)
        activeEntryIDs.removeValue(forKey: kind)
        recomputeDerived(now: date)
        save()
    }

    public func recordAllActiveEventsEnded(at date: Date = Date()) {
        guard !activeEntryIDs.isEmpty else { return }
        for kind in Array(activeEntryIDs.keys) {
            recordEventEnded(kind, at: date)
        }
    }

    public func recordBiteStarted(at date: Date = Date(), score: Double) {
        recordEventStarted(.handBiting, at: date, score: score)
    }

    public func updateActiveBite(score: Double) {
        updateActiveEvent(.handBiting, score: score)
    }

    public func recordBiteEnded(at date: Date = Date()) {
        recordEventEnded(.handBiting, at: date)
    }

    public func deleteEntry(id: UUID) {
        for (kind, activeID) in activeEntryIDs where activeID == id {
            activeEntryIDs.removeValue(forKey: kind)
        }
        entries.removeAll { $0.id == id }
        recomputeDerived()
        save()
    }

    public func clearAll() {
        activeEntryIDs.removeAll()
        entries.removeAll()
        recomputeDerived()
        save()
    }

    public func refreshDateBuckets(now: Date = Date()) {
        recomputeDerived(now: now)
        scheduleNextDayRolloverRefresh(from: now)
    }

    public func ensureLogFileExists() {
        if !FileManager.default.fileExists(atPath: logFileURL.path) {
            save()
        }
    }

    public func csvString(for items: [BiteLogEntry]? = nil) -> String {
        let source = items ?? filteredEntries
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        var lines: [String] = ["id,kind,started_at,ended_at,duration_seconds,peak_score"]
        lines.reserveCapacity(source.count + 1)

        for entry in source {
            let startText = formatter.string(from: entry.startedAt)
            let endText = entry.endedAt.map { formatter.string(from: $0) } ?? ""
            let durationText = String(format: "%.1f", entry.duration())
            let scoreText = String(format: "%.3f", entry.peakScore)
            lines.append("\(entry.id.uuidString),\(entry.kind.rawValue),\(startText),\(endText),\(durationText),\(scoreText)")
        }

        return lines.joined(separator: "\n") + "\n"
    }

    private func registerSystemObservers() {
        systemObservers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.refreshDateBuckets()
                }
            }
        )
        systemObservers.append(
            NotificationCenter.default.addObserver(
                forName: .NSSystemClockDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.refreshDateBuckets()
                }
            }
        )
        systemObservers.append(
            NotificationCenter.default.addObserver(
                forName: .NSSystemTimeZoneDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.refreshDateBuckets()
                }
            }
        )
    }

    private func scheduleNextDayRolloverRefresh(from now: Date = Date()) {
        rolloverTimer?.invalidate()
        let todayStart = Self.startOfLogicalDay(for: now)
        let nextDayStart = Self.addingLogicalDays(1, to: todayStart)
        let interval = max(1, nextDayStart.timeIntervalSince(now) + 1)
        rolloverTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.refreshDateBuckets()
            }
        }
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
        let startOfToday = Self.startOfLogicalDay(for: now, calendar: calendar)
        let startOfTomorrow = Self.addingLogicalDays(1, to: startOfToday, calendar: calendar)
        let sevenDaysAgo = Self.addingLogicalDays(-6, to: startOfToday, calendar: calendar)

        currentLogicalDayStart = startOfToday

        var todayBites = 0
        var todayTooClose = 0
        var todaySeconds: TimeInterval = 0
        var weekBites = 0
        var weekTooClose = 0
        var allBites = 0
        var allTooClose = 0

        for entry in entries {
            switch entry.kind {
            case .handBiting:
                allBites += 1
            case .tooClose:
                allTooClose += 1
            }

            if entry.startedAt >= startOfToday && entry.startedAt < startOfTomorrow {
                switch entry.kind {
                case .handBiting:
                    todayBites += 1
                case .tooClose:
                    todayTooClose += 1
                }
                todaySeconds += entry.duration(asOf: now)
            }

            if entry.startedAt >= sevenDaysAgo && entry.startedAt < startOfTomorrow {
                switch entry.kind {
                case .handBiting:
                    weekBites += 1
                case .tooClose:
                    weekTooClose += 1
                }
            }
        }

        todayBiteCount = todayBites
        todayTooCloseCount = todayTooClose
        todayCount = todayBites + todayTooClose
        todayDuration = todaySeconds
        last7DaysBiteCount = weekBites
        last7DaysTooCloseCount = weekTooClose
        last7DaysCount = weekBites + weekTooClose
        totalBiteCount = allBites
        totalTooCloseCount = allTooClose

        let rangeMatching: [BiteLogEntry]
        switch selectedFilter {
        case .today:
            rangeMatching = entries.filter { $0.startedAt >= startOfToday && $0.startedAt < startOfTomorrow }
        case .last7Days:
            rangeMatching = entries.filter { $0.startedAt >= sevenDaysAgo && $0.startedAt < startOfTomorrow }
        case .allTime:
            rangeMatching = entries
        }

        let matching = rangeMatching.filter { selectedKindFilter.matches($0.kind) }
        filteredEntries = matching

        var grouped: [Date: [BiteLogEntry]] = [:]
        var biteByOffset = Array(repeating: 0, count: 24)
        var tooCloseByOffset = Array(repeating: 0, count: 24)

        for entry in matching {
            let logicalDay = Self.startOfLogicalDay(for: entry.startedAt, calendar: calendar)
            grouped[logicalDay, default: []].append(entry)

            let offset = Self.timelineHourOffset(for: entry.startedAt, calendar: calendar)
            switch entry.kind {
            case .handBiting:
                biteByOffset[offset] += 1
            case .tooClose:
                tooCloseByOffset[offset] += 1
            }
        }

        filteredSections = grouped
            .map { BiteDaySection(id: $0.key, entries: $0.value) }
            .sorted { $0.id > $1.id }

        hourlyTimeline = (0..<24).map { offset in
            BiteHourlyBucket(
                id: offset,
                hour: (Self.dayStartHour + offset) % 24,
                handBitingCount: biteByOffset[offset],
                tooCloseCount: tooCloseByOffset[offset]
            )
        }
    }
}
