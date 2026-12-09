import Foundation

/// Sitting/standing totals for one calendar span: a local day, or an hour of a day.
public struct UsageBucket: Equatable, Sendable, Identifiable {
    /// Start of the span (local midnight for a day, the top of the hour for an hour).
    public var start: Date
    public var totals: UsageTotals

    public var id: Date { start }

    public init(start: Date, totals: UsageTotals) {
        self.start = start
        self.totals = totals
    }

    /// One bucket per calendar day from `firstDay` through `lastDay` (inclusive), including days
    /// without data. Each bucket covers the calendar's whole day, which starts after midnight when
    /// a daylight-saving change skips it. Days are clipped to `now`; an open segment counts up to `now`.
    public static func days(
        from firstDay: Date,
        through lastDay: Date,
        segments: [Segment],
        now: Date,
        calendar: Calendar = .current,
        threshold: Double = UsageTotals.standingThreshold
    ) -> [UsageBucket] {
        guard let stop = calendar.dateInterval(of: .day, for: lastDay)?.end else { return [] }
        return buckets(
            from: calendar.startOfDay(for: firstDay), before: stop, segments: segments, now: now, threshold: threshold
        ) { calendar.dateInterval(of: .day, for: $0)?.end }
    }

    /// One bucket per hour of `day`'s local calendar day, including empty hours. Daylight-saving
    /// days have 23 or 25 buckets, and a day that isn't a whole number of hours ends with a
    /// shorter one. Hours are clipped to `now`; an open segment counts up to `now`.
    public static func hours(
        of day: Date,
        segments: [Segment],
        now: Date,
        calendar: Calendar = .current,
        threshold: Double = UsageTotals.standingThreshold
    ) -> [UsageBucket] {
        guard let interval = calendar.dateInterval(of: .day, for: day) else { return [] }
        return buckets(from: interval.start, before: interval.end, segments: segments, now: now, threshold: threshold) {
            calendar.date(byAdding: .hour, value: 1, to: $0)
        }
    }

    /// Buckets from `first` until `stop` (exclusive), each running to the date `next` gives for
    /// its start; the last bucket ends at `stop` even if that cuts it short.
    private static func buckets(
        from first: Date,
        before stop: Date,
        segments: [Segment],
        now: Date,
        threshold: Double,
        next: (Date) -> Date?
    ) -> [UsageBucket] {
        var result: [UsageBucket] = []
        var start = first
        while start < stop, let next = next(start) {
            let end = min(next, stop, now)
            let totals = end > start
                ? UsageTotals(segments: segments, from: start, to: end, threshold: threshold)
                : UsageTotals(sitting: 0, standing: 0)
            result.append(UsageBucket(start: start, totals: totals))
            start = min(next, stop)
        }
        return result
    }
}
