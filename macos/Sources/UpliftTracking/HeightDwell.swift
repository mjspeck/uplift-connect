import Foundation

/// How long the desk has stayed at its current height during the current stretch at the desk.
///
/// A stretch ends when the desk moves, or when the user comes back from a break of at least
/// `breakLength` (screen locked, Mac asleep, idle, no external display when the app requires
/// one, or the app quit). The app saves this whenever it changes and starts each launch from
/// the saved value, so presence events and quitting always update the full record, and a
/// break is judged at the actual return.
///
/// A process that dies without running terminate (SIGKILL, crash) never writes `awaySince`.
/// `aliveAt` is a heartbeat written while the app runs; after a relaunch, a heartbeat older
/// than `breakLength` counts as the same kind of break.
public struct HeightDwell: Codable, Equatable, Sendable {
    /// Heights are reported in tenths of an inch; closer than this counts as the same height.
    static let tolerance = 0.05
    /// Coming back after at least this long away starts a new stretch.
    public static let breakLength: TimeInterval = 15 * 60

    /// The desk the height came from (its Bluetooth identifier), so another desk's clock is
    /// never carried over.
    public private(set) var deskID: String?
    public private(set) var heightIn: Double?
    /// When the current stretch at `heightIn` began.
    public private(set) var since: Date?
    /// When the user's current absence began; nil while they're at the Mac.
    public private(set) var awaySince: Date?
    /// When this process last saved the clock while running. Missing in older saves.
    public private(set) var aliveAt: Date?
    /// When the current stretch at this posture (sitting or standing, split at
    /// `UsageTotals.standingThreshold`) began. Moving to another height of the same posture keeps
    /// it; a break restarts it like `since`. Missing in older saves, which count from `since`.
    public private(set) var postureSince: Date?

    public init() {}

    /// Records whether the user is at the Mac. Leaving marks when the absence began (the
    /// earliest report wins); coming back after at least `breakLength` restarts the clock at
    /// `time`.
    public mutating func setPresent(_ present: Bool, at time: Date) {
        if !present {
            if awaySince == nil { awaySince = time }
            return
        }
        if let awaySince, since != nil, time.timeIntervalSince(awaySince) >= Self.breakLength {
            since = time
            postureSince = time
        }
        awaySince = nil
    }

    /// Records a height reported by `deskID`. A different height or a different desk restarts
    /// the clock at `now`; repeats from the same desk change nothing, including the first
    /// report after a relaunch and reconnects. The absence, if any, is kept either way.
    public mutating func observe(heightIn newHeight: Double, deskID newDesk: String?, at now: Date) {
        if let heightIn, newDesk == deskID, Self.same(heightIn, newHeight) { return }
        let samePosture = newDesk == deskID && heightIn.map { Self.isStanding($0) == Self.isStanding(newHeight) } == true
        postureSince = samePosture ? postureSince ?? since : now
        heightIn = newHeight
        deskID = newDesk
        since = now
    }

    /// Heartbeat while the process is alive, so a kill without terminate still leaves a gap.
    public mutating func touch(at time: Date) {
        aliveAt = time
    }

    /// After loading a saved clock: if the previous recorder stopped heartbeating without
    /// recording an absence (killed or crashed), a gap of at least `breakLength` is a break,
    /// so the clock restarts at `now`. A save without `aliveAt`, written before the heartbeat
    /// existed, is continued: it can't tell a kill from a recorder that handed over the lock
    /// while still running.
    public mutating func recoverAfterRelaunch(at now: Date) {
        if awaySince == nil, since != nil, let aliveAt,
            now.timeIntervalSince(aliveAt) >= Self.breakLength
        {
            since = now
            postureSince = now
        }
        aliveAt = now
    }

    /// The saved clock as of `now`: a start, absence, or heartbeat later than `now` (the
    /// system clock moved backwards between runs) is moved to `now`, so the clock counts up
    /// again.
    public func clamped(to now: Date) -> HeightDwell {
        var copy = self
        if let since, since > now { copy.since = now }
        if let awaySince, awaySince > now { copy.awaySince = now }
        if let aliveAt, aliveAt > now { copy.aliveAt = now }
        if let postureSince, postureSince > now { copy.postureSince = now }
        return copy
    }

    /// Time at the current height, or nil before any height is recorded.
    public func duration(at now: Date) -> TimeInterval? {
        since.map { max(0, now.timeIntervalSince($0)) }
    }

    /// Time sitting in the current stretch, through moves between sitting heights; nil while
    /// standing or before any height is recorded.
    public func sittingDuration(at now: Date) -> TimeInterval? {
        sittingSince.map { max(0, now.timeIntervalSince($0)) }
    }

    /// When the current sitting stretch began (identifies it); nil while standing.
    public var sittingSince: Date? {
        guard let heightIn, !Self.isStanding(heightIn) else { return nil }
        return postureSince ?? since
    }

    private static func isStanding(_ height: Double) -> Bool { height >= UsageTotals.standingThreshold }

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
