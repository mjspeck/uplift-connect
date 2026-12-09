import Foundation

/// A row of the `segments` table.
public struct Segment: Equatable, Sendable {
    public var start: Date
    public var end: Date
    public var heightIn: Double
    /// The segment this process is still writing; its stored `end` lags by up to one heartbeat.
    public var isOpen: Bool

    public init(start: Date, end: Date, heightIn: Double, isOpen: Bool = false) {
        self.start = start
        self.end = end
        self.heightIn = heightIn
        self.isOpen = isOpen
    }
}

/// Time spent sitting and standing within an interval.
public struct UsageTotals: Equatable, Sendable {
    /// Heights at or above this many inches count as standing.
    public static let standingThreshold = 34.5

    public var sitting: TimeInterval
    public var standing: TimeInterval

    public init(sitting: TimeInterval, standing: TimeInterval) {
        self.sitting = sitting
        self.standing = standing
    }

    /// Sums `segments` clipped to `start..<now`; an open segment counts up to `now`.
    public init(segments: [Segment], from start: Date, to now: Date, threshold: Double = standingThreshold) {
        var sitting: TimeInterval = 0
        var standing: TimeInterval = 0
        for segment in segments {
            let lower = max(segment.start, start)
            let upper = min(segment.isOpen ? now : segment.end, now)
            guard upper > lower else { continue }
            let duration = upper.timeIntervalSince(lower)
            if segment.heightIn >= threshold {
                standing += duration
            } else {
                sitting += duration
            }
        }
        self.init(sitting: sitting, standing: standing)
    }

    /// e.g. `3h 12m`, `0h 05m` (whole minutes, rounded down).
    public static func durationString(_ interval: TimeInterval) -> String {
        let minutes = max(0, Int(interval / 60))
        let remainder = minutes % 60
        return "\(minutes / 60)h \(remainder < 10 ? "0" : "")\(remainder)m"
    }
}
