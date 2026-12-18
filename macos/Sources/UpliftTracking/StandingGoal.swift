import Foundation

/// Targets for daily standing time, standing share, and the longest sitting stretch.
///
/// The goal is one row of `desk.db`'s `standing_goal` table, shared with the Python CLI and
/// MCP server. Every day is judged against the current goal, so changing it re-judges past days.
public struct StandingGoal: Equatable, Sendable {
    /// Standing time to reach each day.
    public var dailyStanding: TimeInterval?
    /// Fraction of each day's tracked time to spend standing, in `0...1`.
    public var standingShare: Double?
    /// Longest sitting stretch; the reminder fires past it. Doesn't decide whether a day met the goal.
    public var sittingLimit: TimeInterval?
    /// Key of the preset the goal came from, or nil for a custom goal.
    public var preset: String?

    public init(dailyStanding: TimeInterval? = nil, standingShare: Double? = nil, sittingLimit: TimeInterval? = nil, preset: String? = nil) {
        self.dailyStanding = dailyStanding
        self.standingShare = standingShare
        self.sittingLimit = sittingLimit
        self.preset = preset
    }

    /// At least one target, each in range.
    public var isValid: Bool {
        guard dailyStanding != nil || standingShare != nil || sittingLimit != nil else { return false }
        if let dailyStanding, dailyStanding <= 0 { return false }
        if let standingShare, !(standingShare > 0 && standingShare <= 1) { return false }
        if let sittingLimit, sittingLimit <= 0 { return false }
        return true
    }

    /// Whether the goal has a standing time or share target; a sitting limit alone only drives the reminder.
    public var judgesDays: Bool { dailyStanding != nil || standingShare != nil }

    /// Whether a day with these totals met the standing time and share targets; nil when the goal
    /// has neither target or the day has no tracked time.
    public func isMet(by totals: UsageTotals) -> Bool? {
        guard judgesDays else { return nil }
        let tracked = totals.sitting + totals.standing
        guard tracked > 0 else { return nil }
        if let dailyStanding, totals.standing < dailyStanding { return false }
        if let standingShare, totals.standing / tracked < standingShare { return false }
        return true
    }

    /// The preset's name, or `Custom`.
    public var name: String {
        Self.presets.first { $0.goal.preset == preset }?.name ?? "Custom"
    }

    /// e.g. `2h 00m a day · 25% · sit ≤ 45 min`.
    public var summary: String {
        var parts: [String] = []
        if let dailyStanding { parts.append("\(UsageTotals.durationString(dailyStanding)) a day") }
        if let standingShare { parts.append(Self.percent(standingShare, decimals: Self.decimals(of: standingShare))) }
        if let sittingLimit { parts.append("sit ≤ \(Int((sittingLimit / 60).rounded())) min") }
        return parts.joined(separator: " · ")
    }

    /// Today's standing against the goal, e.g. `Standing 1h 05m / 2h 00m · 22% / 25%`, with a
    /// trailing ✓ once the day has met it.
    public func progress(_ totals: UsageTotals) -> String {
        var text = "Standing \(UsageTotals.durationString(totals.standing))"
        if let dailyStanding { text += " / \(UsageTotals.durationString(dailyStanding))" }
        let tracked = totals.sitting + totals.standing
        if let standingShare {
            // The share at the target's precision, so a shown share at or above the target has met it.
            let decimals = Self.decimals(of: standingShare)
            let share = tracked > 0 ? Self.percent(totals.standing / tracked, decimals: decimals) : "–"
            text += " · \(share) / \(Self.percent(standingShare, decimals: decimals))"
        }
        if isMet(by: totals) == true { text += " ✓" }
        return text
    }

    /// `27%` (or `27.5%` with one decimal), rounded down so a day shown at the target's
    /// percentage has met it.
    public static func percent(_ share: Double, decimals: Int = 0) -> String {
        let scale = decimals == 0 ? 1.0 : 10.0
        let value = (share * 100 * scale + 1e-9).rounded(.down) / scale
        return String(format: "%.\(decimals)f%%", value)
    }

    /// Decimals that show a share target exactly: 0 for a whole percentage, else 1 (the CLI
    /// and MCP server keep targets to tenths of a percent).
    public static func decimals(of target: Double) -> Int {
        abs(target * 100 - (target * 100).rounded()) < 1e-6 ? 0 : 1
    }

    public struct Preset: Sendable, Identifiable {
        public var name: String
        /// Where the ratio comes from, for a tooltip.
        public var detail: String
        public var goal: StandingGoal
        public var id: String { goal.preset ?? name }
    }

    private static func preset(
        _ key: String, _ name: String, _ detail: String, standingMinutes: Double? = nil, share: Double, sittingMinutes: Double
    ) -> Preset {
        Preset(name: name, detail: detail, goal: StandingGoal(
            dailyStanding: standingMinutes.map { $0 * 60 }, standingShare: share, sittingLimit: sittingMinutes * 60, preset: key
        ))
    }

    /// Keep in step with `PRESETS` in `src/uplift_connect/goals.py`. When a preset sets a daily
    /// standing time, it is that preset's share of an 8-hour workday; `balanced` is share-only.
    public static let presets: [Preset] = [
        preset("starter", "Getting started", "Stand 10 minutes an hour; add a few minutes each week", standingMinutes: 80, share: 0.17, sittingMinutes: 50),
        preset("waterloo", "1:3 (Waterloo)", "15 minutes standing per 45 sitting (University of Waterloo)", standingMinutes: 120, share: 0.25, sittingMinutes: 45),
        preset("cornell", "20-8-2 (Cornell)", "Every 30 minutes: sit 20, stand 8, move 2 (Cornell)", standingMinutes: 128, share: 0.27, sittingMinutes: 20),
        preset("over-40", "Over 40", "24 minutes standing per 36 sitting", standingMinutes: 192, share: 0.40, sittingMinutes: 36),
        preset("balanced", "1:1 balanced", "Stand at least as much as you sit; no daily standing floor", share: 0.50, sittingMinutes: 30),
    ]
}
