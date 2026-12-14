import Foundation
import Testing
import UpliftTracking

private func t(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + seconds) }

private let deskA = "A6B1F7A0-0000-0000-0000-00000000000A"
private let deskB = "A6B1F7A0-0000-0000-0000-00000000000B"

private func dwell(at height: Double, desk: String = deskA, since: TimeInterval) -> HeightDwell {
    var dwell = HeightDwell()
    dwell.observe(heightIn: height, deskID: desk, at: t(since))
    return dwell
}

/// What the next launch starts from: the clock as the app saves it.
private func relaunched(_ dwell: HeightDwell) throws -> HeightDwell {
    try JSONDecoder().decode(HeightDwell.self, from: JSONEncoder().encode(dwell))
}

@Suite struct HeightDwellTests {
    @Test func newHeightsRestartTheClockAndRepeatsDoNot() {
        var dwell = HeightDwell()
        #expect(dwell.duration(at: t(0)) == nil)
        dwell.observe(heightIn: 41.4, deskID: deskA, at: t(100))
        #expect(dwell.duration(at: t(1300)) == 1200)

        // The same desk reporting the same height (also after a reconnect) keeps the clock.
        dwell.observe(heightIn: 41.4, deskID: deskA, at: t(2000))
        #expect(dwell.since == t(100))

        // A brief move and back still restarts the clock: the desk did move.
        dwell.observe(heightIn: 41.5, deskID: deskA, at: t(3000))
        dwell.observe(heightIn: 41.4, deskID: deskA, at: t(3002))
        #expect(dwell.since == t(3002))
    }

    @Test func aDifferentDeskRestartsTheClockEvenAtTheSameHeight() {
        var dwell = dwell(at: 27.5, since: 100)
        dwell.observe(heightIn: 27.5, deskID: deskB, at: t(500))
        #expect(dwell.deskID == deskB)
        #expect(dwell.since == t(500))
    }

    @Test func aBreakOfFifteenMinutesRestartsTheClockOnReturn() {
        var dwell = dwell(at: 41.4, since: 0)
        dwell.setPresent(false, at: t(1000))
        dwell.setPresent(false, at: t(1200))  // later reports don't move the start of the absence
        dwell.setPresent(true, at: t(1000 + 15 * 60))
        #expect(dwell.since == t(1000 + 15 * 60))
        #expect(dwell.awaySince == nil)
    }

    @Test func aShorterAbsenceKeepsTheClock() {
        var dwell = dwell(at: 41.4, since: 0)
        dwell.setPresent(false, at: t(1000))
        dwell.setPresent(true, at: t(1000 + 15 * 60 - 1))
        #expect(dwell.since == t(0))

        var unknown = HeightDwell()  // no height yet: nothing to restart
        unknown.setPresent(false, at: t(0))
        unknown.setPresent(true, at: t(3600))
        #expect(unknown.since == nil && unknown.awaySince == nil)
    }

    @Test func aQuickRelaunchKeepsTheClockEvenIfTheHeightArrivesLate() throws {
        var dwell = dwell(at: 27.5, since: 0)
        dwell.setPresent(false, at: t(1000))  // quit
        dwell = try relaunched(dwell)
        dwell.setPresent(true, at: t(1060))  // back at the Mac a minute later
        dwell.observe(heightIn: 27.5, deskID: deskA, at: t(2000))  // Bluetooth is slow
        #expect(dwell.since == t(0))
    }

    @Test func aRelaunchAfterABreakRestartsAtTheReturnNotTheFirstHeight() throws {
        var dwell = dwell(at: 27.5, since: 0)
        dwell.setPresent(false, at: t(1000))  // quit
        dwell = try relaunched(dwell)
        dwell.setPresent(true, at: t(1000 + 20 * 60))
        dwell.observe(heightIn: 27.5, deskID: deskA, at: t(1000 + 25 * 60))
        #expect(dwell.since == t(1000 + 20 * 60))
    }

    @Test func quittingBeforeAHeightArrivesKeepsTheSavedClock() throws {
        var dwell = dwell(at: 27.5, since: 0)
        dwell.setPresent(false, at: t(1000))  // quit
        dwell = try relaunched(dwell)
        dwell.setPresent(true, at: t(1060))
        dwell.setPresent(false, at: t(1100))  // quit again before Bluetooth reports
        dwell = try relaunched(dwell)
        #expect(dwell.heightIn == 27.5 && dwell.deskID == deskA && dwell.since == t(0))
        dwell.setPresent(true, at: t(1160))
        dwell.observe(heightIn: 27.5, deskID: deskA, at: t(1170))
        #expect(dwell.since == t(0))
    }

    @Test func anAbsenceSurvivesARelaunchAndAHeightChangeWhileAway() throws {
        var dwell = dwell(at: 27.5, since: 0)
        dwell.setPresent(false, at: t(1000))  // quit
        dwell = try relaunched(dwell)
        dwell.setPresent(false, at: t(1600))  // relaunched while locked
        dwell.observe(heightIn: 41.4, deskID: deskA, at: t(1601))
        #expect(dwell.awaySince == t(1000))
        dwell.setPresent(true, at: t(2000))  // 1000 s after the absence began
        #expect(dwell.since == t(2000))
    }

    @Test func aRelaunchOnAnotherDeskOrHeightRestarts() throws {
        let saved = try relaunched(dwell(at: 27.5, since: 0))
        var otherDesk = saved
        otherDesk.observe(heightIn: 27.5, deskID: deskB, at: t(500))
        #expect(otherDesk.since == t(500))
        var moved = saved
        moved.observe(heightIn: 41.4, deskID: deskA, at: t(500))
        #expect(moved.since == t(500))
    }

    @Test func aSavedClockFromTheFutureStartsCountingAgain() throws {
        // The system clock moved back between runs: the saved times are later than now.
        var future = dwell(at: 27.5, since: 5000)
        future.setPresent(false, at: t(6000))
        var restored = try relaunched(future).clamped(to: t(1000))
        #expect(restored.since == t(1000) && restored.awaySince == t(1000))
        restored.setPresent(true, at: t(1010))
        restored.observe(heightIn: 27.5, deskID: deskA, at: t(1020))
        #expect(restored.duration(at: t(1300)) == 300)

        let valid = dwell(at: 27.5, since: 100)
        #expect(valid.clamped(to: t(1000)) == valid)
    }

    @Test func aStaleHeartbeatAfterKillRestartsTheClock() throws {
        var dwell = dwell(at: 41.4, since: 0)
        dwell.touch(at: t(1000))
        dwell = try relaunched(dwell)
        dwell.recoverAfterRelaunch(at: t(1000 + 15 * 60))
        #expect(dwell.since == t(1000 + 15 * 60))
        #expect(dwell.aliveAt == t(1000 + 15 * 60))
    }

    @Test func aFreshHeartbeatAfterKillKeepsTheClock() throws {
        var dwell = dwell(at: 41.4, since: 0)
        dwell.touch(at: t(1000))
        dwell = try relaunched(dwell)
        dwell.recoverAfterRelaunch(at: t(1000 + 15 * 60 - 1))
        #expect(dwell.since == t(0))
        #expect(dwell.aliveAt == t(1000 + 15 * 60 - 1))
    }

    @Test func aLegacySaveWithoutHeartbeatKeepsTheClock() throws {
        var restored = try relaunched(dwell(at: 41.4, since: 0))
        #expect(restored.aliveAt == nil)
        restored.recoverAfterRelaunch(at: t(3 * 3600))
        #expect(restored.since == t(0))  // may be a live handover from an older build
        #expect(restored.aliveAt == t(3 * 3600))
    }

    @Test func recoverLeavesAnExplicitAbsenceForSetPresent() throws {
        var dwell = dwell(at: 41.4, since: 0)
        dwell.setPresent(false, at: t(1000))
        dwell.touch(at: t(1000))
        dwell = try relaunched(dwell)
        dwell.recoverAfterRelaunch(at: t(1000 + 20 * 60))
        #expect(dwell.since == t(0))  // absence still owns the break decision
        #expect(dwell.awaySince == t(1000))
        dwell.setPresent(true, at: t(1000 + 20 * 60))
        #expect(dwell.since == t(1000 + 20 * 60))
    }

    @Test func aSittingStretchContinuesThroughMovesBetweenSittingHeights() {
        var dwell = dwell(at: 27.5, since: 0)
        dwell.observe(heightIn: 28.8, deskID: deskA, at: t(600))  // nudged, still sitting
        #expect(dwell.since == t(600))
        #expect(dwell.sittingSince == t(0))
        #expect(dwell.sittingDuration(at: t(1800)) == 1800)
    }

    @Test func standingEndsTheSittingStretchAndSittingAgainStartsANewOne() {
        var dwell = dwell(at: 27.5, since: 0)
        dwell.observe(heightIn: 41.4, deskID: deskA, at: t(600))
        #expect(dwell.sittingSince == nil && dwell.sittingDuration(at: t(700)) == nil)
        dwell.observe(heightIn: 27.5, deskID: deskA, at: t(900))
        #expect(dwell.sittingSince == t(900))
    }

    @Test func aBreakOrAKillRestartsTheSittingStretch() throws {
        var away = dwell(at: 27.5, since: 0)
        away.observe(heightIn: 28.8, deskID: deskA, at: t(100))
        away.setPresent(false, at: t(1000))
        away.setPresent(true, at: t(1000 + 15 * 60))
        #expect(away.sittingSince == t(1000 + 15 * 60))

        var killed = dwell(at: 27.5, since: 0)
        killed.observe(heightIn: 28.8, deskID: deskA, at: t(100))
        killed.touch(at: t(1000))
        killed = try relaunched(killed)
        killed.recoverAfterRelaunch(at: t(1000 + 15 * 60))
        #expect(killed.sittingSince == t(1000 + 15 * 60))
    }

    @Test func aSaveWithoutThePostureClockCountsFromTheHeightClock() throws {
        // Older saves have no postureSince; decode one by dropping the key.
        let saved = try JSONEncoder().encode(dwell(at: 27.5, since: 0))
        var object = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        object["postureSince"] = nil
        var legacy = try JSONDecoder().decode(HeightDwell.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(legacy.postureSince == nil && legacy.sittingSince == t(0))
        legacy.observe(heightIn: 28.8, deskID: deskA, at: t(600))
        #expect(legacy.sittingSince == t(0))
    }

    static let durations: [(seconds: TimeInterval, expected: String)] = [
        (0, "0m"), (59, "0m"), (45 * 60, "45m"), (60 * 60, "1h 00m"),
        (125 * 60, "2h 05m"), (24 * 3600 - 1, "23h 59m"), (76 * 3600, "3d 4h"), (-30, "0m"),
    ]

    @Test(arguments: durations)
    func compactDurations(seconds: TimeInterval, expected: String) {
        #expect(HeightDwell.compactString(seconds) == expected)
    }
}
