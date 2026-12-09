import Foundation
import Testing
import UpliftTracking

@Suite struct UsageBucketTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    @Test func daysSplitAtMidnightAndIncludeEmptyDays() {
        let segments = [
            Segment(start: at(5, 23), end: at(6, 1), heightIn: 41.4),
            Segment(start: at(6, 9), end: at(6, 11), heightIn: 27.5),
        ]
        let days = UsageBucket.days(from: at(5, 12), through: at(7, 8), segments: segments, now: at(8, 12), calendar: calendar)
        #expect(days.map(\.start) == [at(5, 0), at(6, 0), at(7, 0)])
        #expect(days.map(\.totals) == [
            UsageTotals(sitting: 0, standing: 3600),
            UsageTotals(sitting: 7200, standing: 3600),
            UsageTotals(sitting: 0, standing: 0),
        ])
    }

    @Test func todayStopsAtNowAndFutureDaysAreEmpty() {
        let segments = [Segment(start: at(8, 9), end: at(8, 9, 30), heightIn: 40, isOpen: true)]
        let days = UsageBucket.days(from: at(8, 0), through: at(9, 0), segments: segments, now: at(8, 10), calendar: calendar)
        #expect(days.map(\.totals) == [UsageTotals(sitting: 0, standing: 3600), UsageTotals(sitting: 0, standing: 0)])
    }

    @Test func daysSpanADaylightSavingChange() {
        // 2026-11-01 is 25 hours long in Los Angeles.
        let start = at(1, 0, month: 11)
        let end = at(2, 0, month: 11)
        let segments = [Segment(start: start, end: end, heightIn: 30)]
        let days = UsageBucket.days(from: start, through: start, segments: segments, now: end.addingTimeInterval(3600), calendar: calendar)
        #expect(days.map(\.totals) == [UsageTotals(sitting: 25 * 3600, standing: 0)])
    }

    @Test func hoursSplitTheDayAndStopAtNow() {
        let segments = [
            Segment(start: at(8, 0, 51), end: at(8, 1, 50), heightIn: 27.5),
            Segment(start: at(8, 11, 15), end: at(8, 11, 40), heightIn: 41.4, isOpen: true),
        ]
        let hours = UsageBucket.hours(of: at(8, 15), segments: segments, now: at(8, 11, 45), calendar: calendar)
        #expect(hours.count == 24)
        #expect(hours.first?.start == at(8, 0) && hours.last?.start == at(8, 23))
        #expect(hours[0].totals == UsageTotals(sitting: 9 * 60, standing: 0))
        #expect(hours[1].totals == UsageTotals(sitting: 50 * 60, standing: 0))
        #expect(hours[11].totals == UsageTotals(sitting: 0, standing: 30 * 60))  // open segment counts to now
        #expect(hours[12...].allSatisfy { $0.totals == UsageTotals(sitting: 0, standing: 0) })
    }

    @Test func hoursFollowDaylightSavingDays() {
        #expect(UsageBucket.hours(of: at(1, 12, month: 11), segments: [], now: at(3, 0, month: 11), calendar: calendar).count == 25)
        #expect(UsageBucket.hours(of: at(8, 12, month: 3), segments: [], now: at(10, 0, month: 3), calendar: calendar).count == 23)
    }

    @Test func hoursEndADayThatIsNotAWholeNumberOfHoursWithAShortBucket() {
        // Lord Howe Island turns its clocks back 30 minutes on 2026-04-05, a 24.5-hour day.
        var lordHowe = Calendar(identifier: .gregorian)
        lordHowe.timeZone = TimeZone(identifier: "Australia/Lord_Howe")!
        let day = lordHowe.date(from: DateComponents(year: 2026, month: 4, day: 5))!
        let nextDay = lordHowe.date(byAdding: .day, value: 1, to: day)!
        let segments = [
            Segment(start: nextDay.addingTimeInterval(-90 * 60), end: nextDay, heightIn: 41.4),
            Segment(start: nextDay, end: nextDay.addingTimeInterval(3600), heightIn: 41.4),  // the next day: not counted
        ]
        let hours = UsageBucket.hours(of: day, segments: segments, now: nextDay.addingTimeInterval(3600), calendar: lordHowe)
        #expect(hours.count == 25)
        #expect(hours.last?.start == nextDay.addingTimeInterval(-30 * 60))
        #expect(hours.suffix(2).map(\.totals) == [UsageTotals(sitting: 0, standing: 3600), UsageTotals(sitting: 0, standing: 1800)])
    }

    @Test func aDayThatSkipsMidnightEndsAtTheNextMidnight() {
        // Santiago moves its clocks from 00:00 to 01:00 on 2026-09-06, so that day starts at 01:00.
        var santiago = Calendar(identifier: .gregorian)
        santiago.timeZone = TimeZone(identifier: "America/Santiago")!
        let noon = santiago.date(from: DateComponents(year: 2026, month: 9, day: 6, hour: 12))!
        let nextMidnight = santiago.date(from: DateComponents(year: 2026, month: 9, day: 7))!
        let segments = [Segment(start: nextMidnight, end: nextMidnight.addingTimeInterval(3600), heightIn: 41.4)]
        let now = nextMidnight.addingTimeInterval(2 * 3600)

        let hours = UsageBucket.hours(of: noon, segments: segments, now: now, calendar: santiago)
        #expect(hours.count == 23)
        #expect(hours.first?.start == santiago.startOfDay(for: noon))
        #expect(hours.allSatisfy { $0.totals == UsageTotals(sitting: 0, standing: 0) })  // the next day's hour isn't today's

        let days = UsageBucket.days(from: noon, through: nextMidnight, segments: segments, now: now, calendar: santiago)
        #expect(days.map(\.start) == [santiago.startOfDay(for: noon), nextMidnight])
        #expect(days.map(\.totals) == [UsageTotals(sitting: 0, standing: 0), UsageTotals(sitting: 0, standing: 3600)])
    }
}
