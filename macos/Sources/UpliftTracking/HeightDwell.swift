import Foundation

/// How long the desk has stayed at its current height.
///
/// The app saves this whenever it changes and passes the saved value back after a relaunch,
/// so the time survives restarts. It records every height the desk reports, whether or not
/// anyone is at the Mac, which the presence-filtered usage log cannot do.
public struct HeightDwell: Codable, Equatable, Sendable {
    /// Heights are reported in tenths of an inch; closer than this counts as the same height.
    static let tolerance = 0.05

    /// The desk the height came from (its Bluetooth identifier), so another desk's clock is
    /// never carried over.
    public private(set) var deskID: String?
    public private(set) var heightIn: Double?
    /// When the desk arrived at `heightIn`.
    public private(set) var since: Date?

    public init() {}

    /// Records a height reported by `deskID`. A different height or a different desk restarts
    /// the clock at `now`; repeats from the same desk change nothing, including across
    /// reconnects. The first height recorded resumes `saved` when it came from the same desk
    /// at the same height and didn't start in the future, so a relaunch keeps the time.
    public mutating func observe(heightIn newHeight: Double, deskID newDesk: String?, at now: Date, resuming saved: HeightDwell? = nil) {
        if let heightIn, newDesk == deskID, Self.same(heightIn, newHeight) { return }
        let isFirst = heightIn == nil
        heightIn = newHeight
        deskID = newDesk
        if isFirst, let saved, saved.deskID == newDesk, let savedHeight = saved.heightIn, let savedSince = saved.since,
            Self.same(savedHeight, newHeight), savedSince <= now
        {
            since = savedSince
        } else {
            since = now
        }
    }

    /// Time at the current height, or nil before any height is recorded.
    public func duration(at now: Date) -> TimeInterval? {
        since.map { max(0, now.timeIntervalSince($0)) }
    }

    /// Compact duration for the menu bar: `0m`, `45m`, `2h 05m`, `3d 4h` (rounded down).
    public static func compactString(_ interval: TimeInterval) -> String {
        let minutes = max(0, Int(interval / 60))
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h \(minutes % 60 < 10 ? "0" : "")\(minutes % 60)m" }
        return "\(hours / 24)d \(hours % 24)h"
    }

    private static func same(_ a: Double, _ b: Double) -> Bool { abs(a - b) < tolerance }
}
