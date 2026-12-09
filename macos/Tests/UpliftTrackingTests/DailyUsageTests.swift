import Foundation
import Testing
import UpliftTracking

@Suite struct DailyUsageTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    @Test func splitsAtMidnightAndIncludesEmptyDays() {
        let segments = [
            Segment(start: at(5, 23), end: at(6, 1), heightIn: 41.4),
            Segment(start: at(6, 9), end: at(6, 11), heightIn: 27.5),
        ]
        let days = DailyUsage.days(from: at(5, 12), through: at(7, 8), segments: segments, now: at(8, 12), calendar: calendar)
        #expect(days.map(\.day) == [at(5, 0), at(6, 0), at(7, 0)])
        #expect(days.map(\.totals) == [
            UsageTotals(sitting: 0, standing: 3600),
            UsageTotals(sitting: 7200, standing: 3600),
            UsageTotals(sitting: 0, standing: 0),
        ])
    }

    @Test func todayStopsAtNowAndFutureDaysAreEmpty() {
        let segments = [Segment(start: at(8, 9), end: at(8, 9, 30), heightIn: 40, isOpen: true)]
        let days = DailyUsage.days(from: at(8, 0), through: at(9, 0), segments: segments, now: at(8, 10), calendar: calendar)
        #expect(days.map(\.totals) == [UsageTotals(sitting: 0, standing: 3600), UsageTotals(sitting: 0, standing: 0)])
    }

    @Test func spansDaylightSavingChange() {
        // 2026-11-01 is 25 hours long in Los Angeles.
        let start = calendar.date(from: DateComponents(year: 2026, month: 11, day: 1))!
        let end = calendar.date(from: DateComponents(year: 2026, month: 11, day: 2))!
        let segments = [Segment(start: start, end: end, heightIn: 30)]
        let days = DailyUsage.days(from: start, through: start, segments: segments, now: end.addingTimeInterval(3600), calendar: calendar)
        #expect(days.map(\.totals) == [UsageTotals(sitting: 25 * 3600, standing: 0)])
    }
}
