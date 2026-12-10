import Foundation
import Testing
import UpliftTracking

@Suite struct TimelineTests {
    private func calendar(_ zone: String = "America/Los_Angeles") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func at(
        _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, in calendar: Calendar, repeatedHour: Bool = false
    ) -> Date {
        let date = calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
        guard repeatedHour else { return date }
        // DateComponents resolve a repeated wall-clock time to its first pass; the second comes after the transition.
        let transition = calendar.timeZone.nextDaylightSavingTimeTransition(after: date)!
        return date.addingTimeInterval(TimeInterval(
            calendar.timeZone.secondsFromGMT(for: date) - calendar.timeZone.secondsFromGMT(for: transition)
        ))
    }

    /// `(start, end)` clock times of a day's spans, as `HH:MM`.
    private func clock(_ day: TimelineDay) -> [String] {
        func hhmm(_ seconds: TimeInterval) -> String {
            let minutes = Int((seconds / 60).rounded())
            return String(format: "%02d:%02d", minutes / 60, minutes % 60)
        }
        return day.spans.map { "\(hhmm($0.clockStart))–\(hhmm($0.clockEnd))" }
    }

    @Test func spansSplitAtMidnightAndIncludeEmptyDays() {
        let la = calendar()
        let segments = [
            Segment(start: at(12, 6, 23, in: la), end: at(12, 7, 0, 30, in: la), heightIn: 41.4),  // from before the range
            Segment(start: at(12, 7, 9, in: la), end: at(12, 7, 9, in: la).addingTimeInterval(3), heightIn: 27.5),
            Segment(start: at(12, 7, 23, 30, in: la), end: at(12, 8, 0, 45, in: la), heightIn: 41.4),
        ]
        let days = TimelineDay.days(
            from: at(12, 7, 12, in: la), through: at(12, 9, 8, in: la), segments: segments, now: at(12, 10, 0, in: la), calendar: la
        )
        #expect(days.map(\.start) == [at(12, 7, 0, in: la), at(12, 8, 0, in: la), at(12, 9, 0, in: la)])
        #expect(clock(days[0]) == ["00:00–00:30", "09:00–09:00", "23:30–24:00"])
        #expect(days[0].spans[1].clockEnd == 9 * 3600 + 3)
        #expect(days[0].spans.map(\.heightIn) == [41.4, 27.5, 41.4])
        #expect(days[0].spans[2].end == at(12, 8, 0, in: la))  // real times are clipped too
        #expect(clock(days[1]) == ["00:00–00:45"])
        #expect(days[2].spans.isEmpty)
    }

    @Test func todayRunsTheOpenSpanUpToNow() {
        let la = calendar()
        let segments = [Segment(start: at(12, 8, 9, in: la), end: at(12, 8, 9, 30, in: la), heightIn: 40, isOpen: true)]
        let now = at(12, 8, 10, 15, in: la)
        let days = TimelineDay.days(from: now, through: now, segments: segments, now: now, calendar: la)
        #expect(days.count == 1)
        #expect(clock(days[0]) == ["09:00–10:15"])
    }

    @Test func aRepeatedHourIsDrawnTwiceOverTheSameStretch() {
        // Los Angeles turns its clocks back from 02:00 to 01:00 on 2026-11-01, a 25-hour day.
        let la = calendar()
        let segments = [
            Segment(start: at(11, 1, 0, 30, in: la), end: at(11, 1, 2, 30, in: la), heightIn: 27.5),  // three hours
            Segment(start: at(11, 1, 23, in: la), end: at(11, 2, 1, in: la), heightIn: 41.4),
        ]
        let days = TimelineDay.days(
            from: at(11, 1, 12, in: la), through: at(11, 1, 12, in: la), segments: segments, now: at(11, 3, 0, in: la), calendar: la
        )
        #expect(clock(days[0]) == ["00:30–02:00", "01:00–02:30", "23:00–24:00"])
    }

    @Test func aSkippedHourIsLeftEmpty() {
        // Los Angeles moves its clocks from 02:00 to 03:00 on 2026-03-08, a 23-hour day.
        let la = calendar()
        let segments = [Segment(start: at(3, 8, 1, 30, in: la), end: at(3, 8, 3, 30, in: la), heightIn: 41.4)]  // one hour
        let days = TimelineDay.days(
            from: at(3, 8, 12, in: la), through: at(3, 8, 12, in: la), segments: segments, now: at(3, 9, 0, in: la), calendar: la
        )
        #expect(clock(days[0]) == ["01:30–02:00", "03:00–03:30"])
    }

    @Test func aHalfHourRollbackIsPlacedOnTheClock() {
        // Lord Howe Island turns its clocks back from 02:00 to 01:30 on 2026-04-05, a 24.5-hour day.
        let lordHowe = calendar("Australia/Lord_Howe")
        let segments = [
            Segment(start: at(4, 5, 1, 45, in: lordHowe), end: at(4, 5, 1, 45, in: lordHowe, repeatedHour: true), heightIn: 41.4),
            Segment(start: at(4, 5, 23, in: lordHowe), end: at(4, 6, 0, in: lordHowe), heightIn: 27.5),
        ]
        let day = at(4, 5, 12, in: lordHowe)
        let days = TimelineDay.days(from: day, through: day, segments: segments, now: at(4, 7, 0, in: lordHowe), calendar: lordHowe)
        #expect(clock(days[0]) == ["01:45–02:00", "01:30–01:45", "23:00–24:00"])
    }

    @Test func aDayThatSkipsMidnightStartsAtTheFirstRealHour() {
        // Santiago moves its clocks from 00:00 to 01:00 on 2026-09-06, so that day starts at 01:00.
        let santiago = calendar("America/Santiago")
        let segments = [Segment(start: at(9, 5, 23, in: santiago), end: at(9, 6, 2, in: santiago), heightIn: 41.4)]  // two hours
        let days = TimelineDay.days(
            from: at(9, 5, 12, in: santiago), through: at(9, 6, 12, in: santiago), segments: segments,
            now: at(9, 7, 0, in: santiago), calendar: santiago
        )
        #expect(days.map(\.start) == [at(9, 5, 0, in: santiago), at(9, 6, 1, in: santiago)])
        #expect(clock(days[0]) == ["23:00–24:00"])
        #expect(clock(days[1]) == ["01:00–02:00"])
    }
}
