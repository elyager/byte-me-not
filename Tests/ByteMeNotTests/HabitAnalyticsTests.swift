import ByteMeNotCore
import Foundation
import Testing

@Suite("Habit Analytics & Bite-Free Streak Tests")
struct HabitAnalyticsTests {
    private var fixedCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func date(year: Int, month: Int, day: Int, hour: Int, minute: Int = 0) -> Date {
        let components = DateComponents(
            timeZone: fixedCalendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute
        )
        return fixedCalendar.date(from: components)!
    }

    @Test("Logical 7 AM day boundary assigns pre-7 AM events to previous logical day")
    func logicalDayBoundaryGrouping() {
        let calendar = fixedCalendar
        let now = date(year: 2026, month: 12, day: 14, hour: 15) // Dec 14, 3:00 PM

        let lateNightBite = BiteLogEntry(
            id: UUID(),
            kind: .handBiting,
            startedAt: date(year: 2026, month: 12, day: 14, hour: 2, minute: 30),
            endedAt: date(year: 2026, month: 12, day: 14, hour: 2, minute: 31),
            peakScore: 0.85
        )
        let morningBite = BiteLogEntry(
            id: UUID(),
            kind: .handBiting,
            startedAt: date(year: 2026, month: 12, day: 14, hour: 9, minute: 0),
            endedAt: date(year: 2026, month: 12, day: 14, hour: 9, minute: 1),
            peakScore: 0.88
        )

        let snapshot = HabitAnalyticsCalculator.compute(
            entries: [lateNightBite, morningBite],
            window: .days7,
            now: now,
            calendar: calendar
        )

        let dec13Start = BiteLogStore.startOfLogicalDay(for: date(year: 2026, month: 12, day: 13, hour: 12), calendar: calendar)
        let dec14Start = BiteLogStore.startOfLogicalDay(for: date(year: 2026, month: 12, day: 14, hour: 12), calendar: calendar)

        let dec13Bucket = snapshot.dailyBuckets.first { $0.logicalDayStart == dec13Start }
        let dec14Bucket = snapshot.dailyBuckets.first { $0.logicalDayStart == dec14Start }

        #expect(dec13Bucket?.handBitingCount == 1)
        #expect(dec14Bucket?.handBitingCount == 1)
        #expect(snapshot.windowHandBitingCount == 2)
    }

    @Test("Too-close events do not break current or longest bite-free streaks")
    func tooCloseDoesNotBreakStreaks() {
        let calendar = fixedCalendar
        let now = date(year: 2026, month: 12, day: 14, hour: 18)

        let earlierBite = BiteLogEntry(
            id: UUID(),
            kind: .handBiting,
            startedAt: date(year: 2026, month: 12, day: 10, hour: 14),
            endedAt: date(year: 2026, month: 12, day: 10, hour: 14, minute: 2),
            peakScore: 0.8
        )
        let recentTooClose = BiteLogEntry(
            id: UUID(),
            kind: .tooClose,
            startedAt: date(year: 2026, month: 12, day: 13, hour: 16),
            endedAt: date(year: 2026, month: 12, day: 13, hour: 16, minute: 1),
            peakScore: 0.9
        )

        let snapshot = HabitAnalyticsCalculator.compute(
            entries: [earlierBite, recentTooClose],
            window: .days7,
            now: now,
            calendar: calendar
        )

        // Dec 11, 12, 13, 14 are all bite-free logical days = 4 days even with a `.tooClose` event on Dec 13.
        #expect(snapshot.streaks.currentBiteFreeDays == 4)
        #expect(snapshot.streaks.longestBiteFreeDays == 4)
        #expect(snapshot.streaks.currentBiteFreeDuration >= 4 * 86_400)
        #expect(snapshot.streaks.longestBiteFreeDuration == snapshot.streaks.currentBiteFreeDuration)
        #expect(snapshot.windowTooCloseCount == 1)
        #expect(snapshot.windowHandBitingCount == 1)
    }

    @Test("Longest vs current bite-free streak and active bite handling")
    func longestVsCurrentStreakAndActiveBite() {
        let calendar = fixedCalendar
        let now = date(year: 2026, month: 12, day: 14, hour: 12)

        let biteDay1 = BiteLogEntry(
            id: UUID(),
            kind: .handBiting,
            startedAt: date(year: 2026, month: 12, day: 1, hour: 10),
            endedAt: date(year: 2026, month: 12, day: 1, hour: 10, minute: 5),
            peakScore: 0.8
        )
        // Dec 2..11 = 10 consecutive bite-free days
        let biteDay12 = BiteLogEntry(
            id: UUID(),
            kind: .handBiting,
            startedAt: date(year: 2026, month: 12, day: 12, hour: 10),
            endedAt: date(year: 2026, month: 12, day: 12, hour: 10, minute: 2),
            peakScore: 0.82
        )

        let snapshot = HabitAnalyticsCalculator.compute(
            entries: [biteDay1, biteDay12],
            window: .days14,
            now: now,
            calendar: calendar
        )

        #expect(snapshot.streaks.currentBiteFreeDays == 2) // Dec 13 & Dec 14
        #expect(snapshot.streaks.longestBiteFreeDays == 10)
        #expect(snapshot.streaks.isHandBitingCurrentlyActive == false)

        // With an active hand-biting event right now, current streak resets to 0 while longest remains 10.
        let activeNow = BiteLogEntry(
            id: UUID(),
            kind: .handBiting,
            startedAt: date(year: 2026, month: 12, day: 14, hour: 11, minute: 59),
            endedAt: nil,
            peakScore: 0.91
        )
        let activeSnapshot = HabitAnalyticsCalculator.compute(
            entries: [biteDay1, biteDay12, activeNow],
            window: .days14,
            now: now,
            calendar: calendar
        )

        #expect(activeSnapshot.streaks.isHandBitingCurrentlyActive == true)
        #expect(activeSnapshot.streaks.currentBiteFreeDuration == 0)
        #expect(activeSnapshot.streaks.currentBiteFreeDays == 0)
        #expect(activeSnapshot.streaks.longestBiteFreeDays == 10)
    }

    @Test("Peak trigger hours rank highest biting hours and weekly rollups aggregate accurately")
    func peakHoursAndWeeklyRollups() {
        let calendar = fixedCalendar
        let now = date(year: 2026, month: 12, day: 14, hour: 20)

        let entries: [BiteLogEntry] = [
            BiteLogEntry(id: UUID(), kind: .handBiting, startedAt: date(year: 2026, month: 12, day: 14, hour: 15, minute: 10), endedAt: date(year: 2026, month: 12, day: 14, hour: 15, minute: 11), peakScore: 0.8),
            BiteLogEntry(id: UUID(), kind: .handBiting, startedAt: date(year: 2026, month: 12, day: 13, hour: 15, minute: 40), endedAt: date(year: 2026, month: 12, day: 13, hour: 15, minute: 41), peakScore: 0.8),
            BiteLogEntry(id: UUID(), kind: .handBiting, startedAt: date(year: 2026, month: 12, day: 12, hour: 15, minute: 50), endedAt: date(year: 2026, month: 12, day: 12, hour: 15, minute: 51), peakScore: 0.8),
            BiteLogEntry(id: UUID(), kind: .handBiting, startedAt: date(year: 2026, month: 12, day: 12, hour: 11, minute: 15), endedAt: date(year: 2026, month: 12, day: 12, hour: 11, minute: 16), peakScore: 0.8),
            BiteLogEntry(id: UUID(), kind: .handBiting, startedAt: date(year: 2026, month: 12, day: 5, hour: 11, minute: 20), endedAt: date(year: 2026, month: 12, day: 5, hour: 11, minute: 21), peakScore: 0.8)
        ]

        let snapshot = HabitAnalyticsCalculator.compute(
            entries: entries,
            window: .days14,
            now: now,
            calendar: calendar
        )

        #expect(snapshot.topTriggerHours.first?.hour == 15)
        #expect(snapshot.topTriggerHours.first?.handBitingCount == 3)
        #expect(snapshot.weeklyBuckets.count == 4)
        #expect(snapshot.weeklyBuckets.last?.handBitingCount == 4) // Dec 8..14
        #expect(snapshot.weeklyBuckets[snapshot.weeklyBuckets.count - 2].handBitingCount == 1) // Dec 1..7
        #expect(snapshot.weekOverWeekDelta == 3)
    }

    @Test("Empty history reports zero streaks without crashing")
    func emptyHistory() {
        let snapshot = HabitAnalyticsCalculator.compute(
            entries: [],
            window: .days7,
            now: date(year: 2026, month: 12, day: 14, hour: 12),
            calendar: fixedCalendar
        )

        #expect(snapshot.streaks.hasAnyHistory == false)
        #expect(snapshot.streaks.currentBiteFreeDays == 0)
        #expect(snapshot.streaks.longestBiteFreeDays == 0)
        #expect(snapshot.streaks.currentBiteFreeDuration == 0)
        #expect(snapshot.topTriggerHours.isEmpty)
        #expect(snapshot.dailyBuckets.count == 7)
    }
}
