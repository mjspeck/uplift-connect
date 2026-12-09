import Foundation

/// Sitting/standing totals for one local calendar day.
public struct DailyUsage: Equatable, Sendable, Identifiable {
    /// Local midnight starting the day.
    public var day: Date
    public var totals: UsageTotals

    public var id: Date { day }

    public init(day: Date, totals: UsageTotals) {
        self.day = day
        self.totals = totals
    }

    /// One entry per calendar day from `firstDay` through `lastDay` (inclusive, both normalised to
    /// midnight), including days without data. Days are clipped to `now`; an open segment counts up to `now`.
    public static func days(
        from firstDay: Date,
        through lastDay: Date,
        segments: [Segment],
        now: Date,
        calendar: Calendar = .current,
        threshold: Double = UsageTotals.standingThreshold
    ) -> [DailyUsage] {
        var result: [DailyUsage] = []
        var day = calendar.startOfDay(for: firstDay)
        let last = calendar.startOfDay(for: lastDay)
        while day <= last, let next = calendar.date(byAdding: .day, value: 1, to: day) {
            let end = min(next, now)
            let totals = end > day
                ? UsageTotals(segments: segments, from: day, to: end, threshold: threshold)
                : UsageTotals(sitting: 0, standing: 0)
            result.append(DailyUsage(day: day, totals: totals))
            day = next
        }
        return result
    }
}
