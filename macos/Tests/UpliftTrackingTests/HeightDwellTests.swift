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

    @Test func resumesASavedClockOnlyForTheSameDeskAndHeight() {
        let saved = dwell(at: 27.5, since: 100)

        var same = HeightDwell()
        same.observe(heightIn: 27.5, deskID: deskA, at: t(5000), resuming: saved)
        #expect(same.since == t(100))

        var moved = HeightDwell()
        moved.observe(heightIn: 41.4, deskID: deskA, at: t(5000), resuming: saved)
        #expect(moved.since == t(5000))

        var otherDesk = HeightDwell()
        otherDesk.observe(heightIn: 27.5, deskID: deskB, at: t(5000), resuming: saved)
        #expect(otherDesk.since == t(5000))

        // Only the first height resumes; later changes always restart.
        same.observe(heightIn: 41.4, deskID: deskA, at: t(6000), resuming: saved)
        same.observe(heightIn: 27.5, deskID: deskA, at: t(7000), resuming: saved)
        #expect(same.since == t(7000))
    }

    @Test func ignoresAnEmptyOrFutureSavedClock() {
        var empty = HeightDwell()
        empty.observe(heightIn: 30, deskID: deskA, at: t(500), resuming: HeightDwell())
        #expect(empty.since == t(500))

        var future = HeightDwell()
        future.observe(heightIn: 30, deskID: deskA, at: t(500), resuming: dwell(at: 30, since: 900))
        #expect(future.since == t(500))
    }

    @Test func survivesEncoding() throws {
        let saved = dwell(at: 41.4, since: 100)
        let decoded = try JSONDecoder().decode(HeightDwell.self, from: JSONEncoder().encode(saved))
        #expect(decoded == saved)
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
