import Foundation

public enum HabitAnalyticsWindow: Int, CaseIterable, Identifiable, Sendable {
    case days7 = 7
    case days14 = 14
    case days30 = 30

    public var id: Int { rawValue }

    public var dayCount: Int { rawValue }

    public var title: String {
        "\(rawValue)D"
    }

    public var fullTitle: String {
        "Last \(rawValue) Days"
    }

    public var weekCount: Int {
        switch self {
        case .days7, .days14:
            return 4
        case .days30:
            return 6
        }
    }
}

public struct DailyHabitBucket: Identifiable, Hashable, Sendable {
    public let id: Date
    public let logicalDayStart: Date
    public let handBitingCount: Int
    public let tooCloseCount: Int
    public let bitingDuration: TimeInterval
    public let isToday: Bool

    public var totalCount: Int {
        handBitingCount + tooCloseCount
    }

    public var isBiteFree: Bool {
        handBitingCount == 0
    }
}

public struct WeeklyHabitBucket: Identifiable, Hashable, Sendable {
    public let id: Date
    public let weekStartLogicalDay: Date
    public let weekEndLogicalDay: Date
    public let handBitingCount: Int
    public let tooCloseCount: Int
    public let bitingDuration: TimeInterval
    public let biteFreeDays: Int

    public var totalCount: Int {
        handBitingCount + tooCloseCount
    }
}

public struct PeakTriggerHour: Identifiable, Hashable, Sendable {
    /// Offset from `BiteLogStore.dayStartHour` (0 = 7 AM, 23 = 6 AM next morning).
    public let id: Int
    /// Clock hour in 0...23.
    public let hour: Int
    public let handBitingCount: Int
    public let tooCloseCount: Int
    /// Share of window `.handBiting` events occurring in this clock hour (`0.0...1.0`).
    public let share: Double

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

public struct BiteFreeStreakSummary: Hashable, Sendable {
    public let currentBiteFreeDuration: TimeInterval
    public let longestBiteFreeDuration: TimeInterval
    public let currentBiteFreeDays: Int
    public let longestBiteFreeDays: Int
    public let isHandBitingCurrentlyActive: Bool
    public let lastHandBitingAt: Date?
    public let hasAnyHistory: Bool
}

public struct HabitAnalyticsSnapshot: Hashable, Sendable {
    public let window: HabitAnalyticsWindow
    public let generatedAt: Date
    public let todayLogicalDayStart: Date
    public let dailyBuckets: [DailyHabitBucket]
    public let weeklyBuckets: [WeeklyHabitBucket]
    public let hourlyDistribution: [PeakTriggerHour]
    public let topTriggerHours: [PeakTriggerHour]
    public let streaks: BiteFreeStreakSummary
    public let windowHandBitingCount: Int
    public let windowTooCloseCount: Int
    public let windowBitingDuration: TimeInterval
    public let windowBiteFreeDays: Int
    public let weekOverWeekDelta: Int?
}

public enum HabitAnalyticsCalculator {
    public static func compute(
        entries: [BiteLogEntry],
        window: HabitAnalyticsWindow = .days14,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> HabitAnalyticsSnapshot {
        let todayStart = BiteLogStore.startOfLogicalDay(for: now, calendar: calendar)
        let windowDayCount = max(1, window.dayCount)
        let windowStart = BiteLogStore.addingLogicalDays(-(windowDayCount - 1), to: todayStart, calendar: calendar)

        let relevantEntries = entries.filter { $0.startedAt <= now }

        var dailyMap: [Date: (bites: Int, close: Int, duration: TimeInterval)] = [:]
        var hourMap: [Int: (bites: Int, close: Int)] = [:]

        var windowHandBitingCount = 0
        var windowTooCloseCount = 0
        var windowBitingDuration: TimeInterval = 0

        for entry in relevantEntries {
            let entryDayStart = BiteLogStore.startOfLogicalDay(for: entry.startedAt, calendar: calendar)
            guard entryDayStart >= windowStart && entryDayStart <= todayStart else {
                continue
            }

            let hourOffset = BiteLogStore.timelineHourOffset(for: entry.startedAt, calendar: calendar)
            let clampedDuration = entryDuration(entry, asOf: now)

            var dayStats = dailyMap[entryDayStart] ?? (0, 0, 0)
            var hourStats = hourMap[hourOffset] ?? (0, 0)

            switch entry.kind {
            case .handBiting:
                dayStats.bites += 1
                dayStats.duration += clampedDuration
                hourStats.bites += 1
                windowHandBitingCount += 1
                windowBitingDuration += clampedDuration
            case .tooClose:
                dayStats.close += 1
                hourStats.close += 1
                windowTooCloseCount += 1
            }

            dailyMap[entryDayStart] = dayStats
            hourMap[hourOffset] = hourStats
        }

        var dailyBuckets: [DailyHabitBucket] = []
        dailyBuckets.reserveCapacity(windowDayCount)
        var windowBiteFreeDays = 0

        for offset in 0..<windowDayCount {
            let day = BiteLogStore.addingLogicalDays(offset, to: windowStart, calendar: calendar)
            let stats = dailyMap[day] ?? (0, 0, 0)
            if stats.bites == 0 {
                windowBiteFreeDays += 1
            }
            dailyBuckets.append(
                DailyHabitBucket(
                    id: day,
                    logicalDayStart: day,
                    handBitingCount: stats.bites,
                    tooCloseCount: stats.close,
                    bitingDuration: stats.duration,
                    isToday: day == todayStart
                )
            )
        }

        // Weekly rollups use 7 logical 7 AM–7 AM days per block, ending on `todayStart`.
        let weekCount = window.weekCount
        let weeklyRangeStart = BiteLogStore.addingLogicalDays(-(weekCount * 7 - 1), to: todayStart, calendar: calendar)
        var weeklyDailyMap: [Date: (bites: Int, close: Int, duration: TimeInterval)] = [:]

        for entry in relevantEntries {
            let entryDayStart = BiteLogStore.startOfLogicalDay(for: entry.startedAt, calendar: calendar)
            guard entryDayStart >= weeklyRangeStart && entryDayStart <= todayStart else {
                continue
            }
            let clampedDuration = entryDuration(entry, asOf: now)
            var stats = weeklyDailyMap[entryDayStart] ?? (0, 0, 0)
            switch entry.kind {
            case .handBiting:
                stats.bites += 1
                stats.duration += clampedDuration
            case .tooClose:
                stats.close += 1
            }
            weeklyDailyMap[entryDayStart] = stats
        }

        var weeklyBuckets: [WeeklyHabitBucket] = []
        weeklyBuckets.reserveCapacity(weekCount)
        for weekIndex in 0..<weekCount {
            let weekStart = BiteLogStore.addingLogicalDays(weekIndex * 7, to: weeklyRangeStart, calendar: calendar)
            let weekEnd = BiteLogStore.addingLogicalDays(6, to: weekStart, calendar: calendar)
            var bites = 0
            var close = 0
            var duration: TimeInterval = 0
            var biteFreeDays = 0

            for dayInWeek in 0..<7 {
                let day = BiteLogStore.addingLogicalDays(dayInWeek, to: weekStart, calendar: calendar)
                let stats = weeklyDailyMap[day] ?? (0, 0, 0)
                bites += stats.bites
                close += stats.close
                duration += stats.duration
                if stats.bites == 0 {
                    biteFreeDays += 1
                }
            }

            weeklyBuckets.append(
                WeeklyHabitBucket(
                    id: weekStart,
                    weekStartLogicalDay: weekStart,
                    weekEndLogicalDay: weekEnd,
                    handBitingCount: bites,
                    tooCloseCount: close,
                    bitingDuration: duration,
                    biteFreeDays: biteFreeDays
                )
            )
        }

        let weekOverWeekDelta: Int?
        if weeklyBuckets.count >= 2 {
            let currentWeek = weeklyBuckets[weeklyBuckets.count - 1].handBitingCount
            let previousWeek = weeklyBuckets[weeklyBuckets.count - 2].handBitingCount
            weekOverWeekDelta = currentWeek - previousWeek
        } else {
            weekOverWeekDelta = nil
        }

        let hourlyDistribution: [PeakTriggerHour] = (0..<24).map { offset in
            let clockHour = (BiteLogStore.dayStartHour + offset) % 24
            let stats = hourMap[offset] ?? (0, 0)
            let share = windowHandBitingCount > 0
                ? Double(stats.bites) / Double(windowHandBitingCount)
                : 0
            return PeakTriggerHour(
                id: offset,
                hour: clockHour,
                handBitingCount: stats.bites,
                tooCloseCount: stats.close,
                share: share
            )
        }

        let topTriggerHours = hourlyDistribution
            .filter { $0.handBitingCount > 0 }
            .sorted { lhs, rhs in
                if lhs.handBitingCount != rhs.handBitingCount {
                    return lhs.handBitingCount > rhs.handBitingCount
                }
                if lhs.tooCloseCount != rhs.tooCloseCount {
                    return lhs.tooCloseCount > rhs.tooCloseCount
                }
                return lhs.id < rhs.id
            }

        let streaks = computeStreaks(
            entries: relevantEntries,
            todayStart: todayStart,
            now: now,
            calendar: calendar
        )

        return HabitAnalyticsSnapshot(
            window: window,
            generatedAt: now,
            todayLogicalDayStart: todayStart,
            dailyBuckets: dailyBuckets,
            weeklyBuckets: weeklyBuckets,
            hourlyDistribution: hourlyDistribution,
            topTriggerHours: Array(topTriggerHours.prefix(3)),
            streaks: streaks,
            windowHandBitingCount: windowHandBitingCount,
            windowTooCloseCount: windowTooCloseCount,
            windowBitingDuration: windowBitingDuration,
            windowBiteFreeDays: windowBiteFreeDays,
            weekOverWeekDelta: weekOverWeekDelta
        )
    }

    public static func formatDuration(_ duration: TimeInterval) -> String {
        let totalSeconds = max(0, Int(duration.rounded(.down)))
        if totalSeconds < 60 {
            return totalSeconds == 0 ? "0m" : "\(totalSeconds)s"
        }
        let days = totalSeconds / 86_400
        let hours = (totalSeconds % 86_400) / 3600
        let minutes = (totalSeconds % 3600) / 60

        if days > 0 {
            return hours > 0 ? "\(days)d \(hours)h" : "\(days)d"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        return "\(minutes)m"
    }

    private static func entryDuration(_ entry: BiteLogEntry, asOf now: Date) -> TimeInterval {
        let clampedEnd = min(now, entry.endedAt ?? now)
        return max(0, clampedEnd.timeIntervalSince(entry.startedAt))
    }

    private static func computeStreaks(
        entries: [BiteLogEntry],
        todayStart: Date,
        now: Date,
        calendar: Calendar
    ) -> BiteFreeStreakSummary {
        guard !entries.isEmpty else {
            return BiteFreeStreakSummary(
                currentBiteFreeDuration: 0,
                longestBiteFreeDuration: 0,
                currentBiteFreeDays: 0,
                longestBiteFreeDays: 0,
                isHandBitingCurrentlyActive: false,
                lastHandBitingAt: nil,
                hasAnyHistory: false
            )
        }

        // Only `.handBiting` events break bite-free streaks; `.tooClose` events establish baseline activity without breaking streaks.
        let bitingEntries = entries.filter { $0.kind == .handBiting }
        let isActiveBite = bitingEntries.contains { $0.endedAt == nil }

        // Logical-day streak calculation across 7 AM–7 AM buckets.
        var biteDayStarts = Set<Date>()
        for entry in bitingEntries {
            biteDayStarts.insert(BiteLogStore.startOfLogicalDay(for: entry.startedAt, calendar: calendar))
            if let endedAt = entry.endedAt {
                biteDayStarts.insert(BiteLogStore.startOfLogicalDay(for: min(now, endedAt), calendar: calendar))
            }
        }

        let earliestEntryDate = entries.map(\.startedAt).min() ?? now
        let earliestDayStart = min(
            BiteLogStore.startOfLogicalDay(for: earliestEntryDate, calendar: calendar),
            todayStart
        )

        var currentBiteFreeDays = 0
        var longestBiteFreeDays = 0
        var dayCursor = earliestDayStart
        var safetyIterations = 0
        let maxTrackedDays = 3650

        let approxDays = calendar.dateComponents([.day], from: earliestDayStart, to: todayStart).day ?? 0
        if approxDays > maxTrackedDays {
            dayCursor = BiteLogStore.addingLogicalDays(-maxTrackedDays, to: todayStart, calendar: calendar)
        }

        while dayCursor <= todayStart && safetyIterations <= maxTrackedDays {
            if biteDayStarts.contains(dayCursor) {
                currentBiteFreeDays = 0
            } else {
                currentBiteFreeDays += 1
                longestBiteFreeDays = max(longestBiteFreeDays, currentBiteFreeDays)
            }
            let nextDay = BiteLogStore.addingLogicalDays(1, to: dayCursor, calendar: calendar)
            if nextDay <= dayCursor {
                break
            }
            dayCursor = nextDay
            safetyIterations += 1
        }

        // Elapsed duration calculation between consecutive hand-biting events.
        if bitingEntries.isEmpty {
            let cleanSpan = max(0, now.timeIntervalSince(earliestEntryDate))
            return BiteFreeStreakSummary(
                currentBiteFreeDuration: cleanSpan,
                longestBiteFreeDuration: cleanSpan,
                currentBiteFreeDays: currentBiteFreeDays,
                longestBiteFreeDays: longestBiteFreeDays,
                isHandBitingCurrentlyActive: false,
                lastHandBitingAt: nil,
                hasAnyHistory: true
            )
        }

        struct Span {
            var start: Date
            var end: Date
        }

        let sortedSpans: [Span] = bitingEntries
            .map { entry in
                let rawEnd = min(now, entry.endedAt ?? now)
                return Span(start: min(entry.startedAt, rawEnd), end: rawEnd)
            }
            .sorted { lhs, rhs in
                if lhs.start != rhs.start {
                    return lhs.start < rhs.start
                }
                return lhs.end < rhs.end
            }

        var mergedSpans: [Span] = []
        for span in sortedSpans {
            if let lastIndex = mergedSpans.indices.last, span.start <= mergedSpans[lastIndex].end {
                mergedSpans[lastIndex].end = max(mergedSpans[lastIndex].end, span.end)
            } else {
                mergedSpans.append(span)
            }
        }

        var longestDuration: TimeInterval = 0
        if mergedSpans.count >= 2 {
            for idx in 1..<mergedSpans.count {
                let gap = max(0, mergedSpans[idx].start.timeIntervalSince(mergedSpans[idx - 1].end))
                longestDuration = max(longestDuration, gap)
            }
        }

        let lastBiteEnd = mergedSpans.last?.end ?? now
        let currentDuration: TimeInterval = isActiveBite ? 0 : max(0, now.timeIntervalSince(lastBiteEnd))
        longestDuration = max(longestDuration, currentDuration)

        return BiteFreeStreakSummary(
            currentBiteFreeDuration: currentDuration,
            longestBiteFreeDuration: longestDuration,
            currentBiteFreeDays: currentBiteFreeDays,
            longestBiteFreeDays: longestBiteFreeDays,
            isHandBitingCurrentlyActive: isActiveBite,
            lastHandBitingAt: isActiveBite ? now : lastBiteEnd,
            hasAnyHistory: true
        )
    }
}
