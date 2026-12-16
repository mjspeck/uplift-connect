import Foundation

/// A stretch at one height, placed on its day's 00:00–24:00 clock-time axis.
public struct TimelineSpan: Equatable, Sendable, Identifiable {
    public var start: Date
    public var end: Date
    /// Clock time of `start`, in seconds since 00:00 of the span's day.
    public var clockStart: TimeInterval
    /// Clock time of `end`; 24 hours when the span runs to the end of the day.
    public var clockEnd: TimeInterval
    public var heightIn: Double

    /// Spans don't overlap, so their starts are unique.
    public var id: Date { start }

    public init(start: Date, end: Date, clockStart: TimeInterval, clockEnd: TimeInterval, heightIn: Double) {
        self.start = start
        self.end = end
        self.clockStart = clockStart
        self.clockEnd = clockEnd
        self.heightIn = heightIn
    }
}

/// One local calendar day's spans, for drawing as a row of a timeline.
public struct TimelineDay: Equatable, Sendable, Identifiable {
    /// Start of the day (after midnight when a daylight-saving change skips it).
    public var start: Date
    /// In the order they happened.
    public var spans: [TimelineSpan]

    public var id: Date { start }

    public init(start: Date, spans: [TimelineSpan]) {
        self.start = start
        self.spans = spans
    }

    /// The day's sitting and standing time.
    public func totals(threshold: Double = UsageTotals.standingThreshold) -> UsageTotals {
        var totals = UsageTotals(sitting: 0, standing: 0)
        for span in spans {
            let duration = span.end.timeIntervalSince(span.start)
            if span.heightIn >= threshold { totals.standing += duration } else { totals.sitting += duration }
        }
        return totals
    }

    /// One row per calendar day from `firstDay` through `lastDay` (inclusive), including days
    /// without data. A segment across midnight is split between its two days; days are clipped to
    /// `now`, and an open segment runs up to `now`.
    ///
    /// Spans sit at their clock times, so every row lines up on the same 00:00–24:00 axis: a day
    /// that skips an hour (or its midnight) leaves that stretch empty, and a day that repeats an
    /// hour draws both passes over the same stretch.
    public static func days(
        from firstDay: Date,
        through lastDay: Date,
        segments: [Segment],
        now: Date,
        calendar: Calendar = .current
    ) -> [TimelineDay] {
        guard let stop = calendar.dateInterval(of: .day, for: lastDay)?.end else { return [] }
        var result: [TimelineDay] = []
        var dayStart = calendar.startOfDay(for: firstDay)
        while dayStart < stop, let dayEnd = calendar.dateInterval(of: .day, for: dayStart)?.end {
            let end = min(dayEnd, now)
            // Between daylight-saving transitions, clock time advances with real time.
            var edges = [dayStart]
            var transition = calendar.timeZone.nextDaylightSavingTimeTransition(after: dayStart)
            while let next = transition, next < end {
                edges.append(next)
                transition = calendar.timeZone.nextDaylightSavingTimeTransition(after: next)
            }
            edges.append(end)

            var spans: [TimelineSpan] = []
            for (lower, upper) in zip(edges, edges.dropFirst()) where upper > lower {
                let clock = clockTime(of: lower, calendar: calendar)
                for segment in segments {
                    let start = max(segment.start, lower)
                    let end = min(segment.isOpen ? now : segment.end, upper)
                    guard end > start else { continue }
                    spans.append(TimelineSpan(
                        start: start,
                        end: end,
                        clockStart: clock + start.timeIntervalSince(lower),
                        clockEnd: clock + end.timeIntervalSince(lower),
                        heightIn: segment.heightIn
                    ))
                }
            }
            result.append(TimelineDay(start: dayStart, spans: spans))
            dayStart = dayEnd
        }
        return result
    }

    /// Seconds since 00:00 on `date`'s wall clock.
    private static func clockTime(of date: Date, calendar: Calendar) -> TimeInterval {
        let time = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: date)
        let hours = TimeInterval(time.hour ?? 0)
        let minutes = TimeInterval(time.minute ?? 0)
        let seconds = TimeInterval(time.second ?? 0)
        let nanoseconds = TimeInterval(time.nanosecond ?? 0)
        return hours * 3600 + minutes * 60 + seconds + nanoseconds / 1_000_000_000
    }
}
