import Foundation
import SQLite3
import Testing
import UpliftTracking

private let hour: TimeInterval = 3600

@Suite struct StandingGoalTests {
    @Test func aDayMeetsTheGoalOnlyWithBothStandingTimeAndShare() {
        let goal = StandingGoal(dailyStanding: 2 * hour, standingShare: 0.25)
        #expect(goal.isMet(by: UsageTotals(sitting: 6 * hour, standing: 2 * hour)) == true)
        #expect(goal.isMet(by: UsageTotals(sitting: 7 * hour, standing: 2 * hour)) == false)
        #expect(goal.isMet(by: UsageTotals(sitting: hour, standing: hour)) == false)
    }

    @Test func untrackedDaysAndLimitOnlyGoalsAreNotJudged() {
        #expect(StandingGoal(standingShare: 0.5).isMet(by: UsageTotals(sitting: 0, standing: 0)) == nil)
        #expect(StandingGoal(sittingLimit: 1800).isMet(by: UsageTotals(sitting: 6 * hour, standing: 2 * hour)) == nil)
    }

    @Test func progressShowsEachTargetAndATickOnceMet() {
        let goal = StandingGoal(dailyStanding: 2 * hour, standingShare: 0.25)
        #expect(goal.progress(UsageTotals(sitting: 3 * hour, standing: 65 * 60)) == "Standing 1h 05m / 2h 00m · 26% / 25%")
        #expect(goal.progress(UsageTotals(sitting: 3 * hour, standing: 2 * hour)) == "Standing 2h 00m / 2h 00m · 40% / 25% ✓")
        #expect(StandingGoal(standingShare: 0.3).progress(UsageTotals(sitting: 0, standing: 0)) == "Standing 0h 00m · – / 30%")
    }

    @Test func percentRoundsDownSoAShownTargetIsMet() {
        #expect(StandingGoal.percent(0.2667) == "26%")
        #expect(StandingGoal.percent(0.27) == "27%")
    }

    @Test func aFractionalShareTargetShowsAtItsPrecision() {
        let goal = StandingGoal(standingShare: 0.305)
        #expect(goal.summary == "30.5%")
        // 30.4% standing has not met 30.5%, and the text doesn't claim it has.
        #expect(goal.progress(UsageTotals(sitting: 0.696 * hour, standing: 0.304 * hour)) == "Standing 0h 18m · 30.4% / 30.5%")
    }

    @Test func rejectsGoalsWithoutTargetsOrOutOfRange() {
        #expect(!StandingGoal().isValid)
        #expect(!StandingGoal(standingShare: 0).isValid)
        #expect(!StandingGoal(standingShare: 1.5).isValid)
        #expect(!StandingGoal(dailyStanding: 0).isValid)
        #expect(StandingGoal.presets.allSatisfy { $0.goal.isValid })
    }

    @Test func namesPresetsAndCustomGoals() {
        #expect(StandingGoal.presets.map(\.id) == ["starter", "waterloo", "cornell", "over-40", "balanced"])
        #expect(StandingGoal.presets[4].goal.name == "1:1 balanced")
        #expect(StandingGoal(standingShare: 0.3).name == "Custom")
        #expect(StandingGoal.presets[1].goal.summary == "2h 00m a day · 25% · sit ≤ 45 min")
    }

    @Test func balancedIsShareOnlyWithNoDailyStandingFloor() {
        let balanced = StandingGoal.presets[4].goal
        #expect(balanced.dailyStanding == nil)
        #expect(balanced.standingShare == 0.5)
        #expect(balanced.sittingLimit == 30 * 60 as TimeInterval)
        #expect(balanced.summary == "50% · sit ≤ 30 min")
        // 1:1 on a short day meets it; under 50% fails even with hours of standing.
        #expect(balanced.isMet(by: UsageTotals(sitting: 20 * 60, standing: 20 * 60)) == true)
        #expect(balanced.isMet(by: UsageTotals(sitting: 3 * hour, standing: 2 * hour)) == false)
    }

    @Test func storesOneGoalAndClearsIt() throws {
        let store = try UsageStore(url: nil)
        #expect(try store.standingGoal() == nil)
        let cornell = StandingGoal.presets[2].goal
        try store.setStandingGoal(cornell, at: .now)
        #expect(try store.standingGoal() == cornell)
        let custom = StandingGoal(standingShare: 0.3)
        try store.setStandingGoal(custom, at: .now)
        #expect(try store.standingGoal() == custom)
        try store.setStandingGoal(nil, at: .now)
        #expect(try store.standingGoal() == nil)
        #expect(throws: UsageStoreError.self) { try store.setStandingGoal(StandingGoal(), at: .now) }
    }

    @Test func readsTheRowThePythonCLIWrites() throws {
        let url = FileManager.default.temporaryDirectory.appending(component: "goal-\(UUID().uuidString).db")
        defer { try? FileManager.default.removeItem(at: url) }
        _ = try UsageStore(url: url)
        // As goals.write_goal stores it: minutes and a fraction, NULL for no target.
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path(percentEncoded: false), &db) == SQLITE_OK)
        #expect(sqlite3_exec(db, "INSERT INTO standing_goal VALUES (1, NULL, 90, NULL, 45, 0)", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        let goal = try UsageStore(url: url).standingGoal()
        #expect(goal == StandingGoal(dailyStanding: 90 * 60, sittingLimit: 45 * 60))
    }

    @Test func timelineDayTotalsSplitByPosture() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let day = TimelineDay(start: start, spans: [
            TimelineSpan(start: start, end: start + 600, clockStart: 0, clockEnd: 600, heightIn: 27.5),
            TimelineSpan(start: start + 600, end: start + 900, clockStart: 600, clockEnd: 900, heightIn: 41.4),
        ])
        #expect(day.totals() == UsageTotals(sitting: 600, standing: 300))
    }
}
