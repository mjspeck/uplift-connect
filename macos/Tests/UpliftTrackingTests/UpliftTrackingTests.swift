import Foundation
import SQLite3
import Testing
import UpliftTracking

private func t(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + seconds) }

@Suite struct UsageTotalsTests {
    @Test func clipsSegmentsToTheDayAndClassifiesByHeight() {
        let midnight = t(0)
        let segments = [
            Segment(start: t(-600), end: t(300), heightIn: 28),  // spans midnight: 300 s count
            Segment(start: t(1000), end: t(1600), heightIn: 40),
            Segment(start: t(2000), end: t(2100), heightIn: 30),
        ]
        let totals = UsageTotals(segments: segments, from: midnight, to: t(5000))
        #expect(totals == UsageTotals(sitting: 400, standing: 600))
    }

    @Test func thresholdIsInclusiveForStanding() {
        let segments = [
            Segment(start: t(0), end: t(60), heightIn: 34.5),
            Segment(start: t(60), end: t(180), heightIn: 34.4),
            Segment(start: t(180), end: t(200), heightIn: Double(345) / 10),
        ]
        let totals = UsageTotals(segments: segments, from: t(0), to: t(1000))
        #expect(totals == UsageTotals(sitting: 120, standing: 80))
    }

    @Test func openSegmentCountsUpToNowAndClosedOnesStopAtNow() {
        let segments = [
            Segment(start: t(0), end: t(100), heightIn: 30),
            // Stored end lags the heartbeat; the open segment runs to `now`.
            Segment(start: t(100), end: t(130), heightIn: 40, isOpen: true),
        ]
        let totals = UsageTotals(segments: segments, from: t(0), to: t(170))
        #expect(totals == UsageTotals(sitting: 100, standing: 70))

        let early = UsageTotals(segments: segments, from: t(0), to: t(50))
        #expect(early == UsageTotals(sitting: 50, standing: 0))
    }

    @Test func openSegmentStartedYesterdayIsClipped() {
        let segments = [Segment(start: t(-3600), end: t(-30), heightIn: 36, isOpen: true)]
        let totals = UsageTotals(segments: segments, from: t(0), to: t(90))
        #expect(totals == UsageTotals(sitting: 0, standing: 90))
    }

    @Test(arguments: [
        (0, "0h 00m"),
        (59, "0h 00m"),
        (300, "0h 05m"),
        (11579, "3h 12m"),
        (3900, "1h 05m"),
    ] as [(TimeInterval, String)])
    func durationFormatting(seconds: TimeInterval, expected: String) {
        #expect(UsageTotals.durationString(seconds) == expected)
    }
}

@Suite struct SegmentWriterTests {
    @Test func opensOnlyWhenPresentAndHeightKnown() {
        var writer = SegmentWriter()
        #expect(writer.setHeight(28, at: t(0)).isEmpty)
        #expect(writer.setPresent(true, at: t(1)) == [.open(start: t(1), heightIn: 28)])

        var other = SegmentWriter()
        #expect(other.setPresent(true, at: t(0)).isEmpty)
        #expect(other.setHeight(nil, at: t(1)).isEmpty)
        #expect(other.setHeight(30, at: t(2)) == [.open(start: t(2), heightIn: 30)])
    }

    @Test func coalescesHeightChangesWithinFiveSeconds() {
        var writer = SegmentWriter()
        _ = writer.setPresent(true, at: t(0))
        _ = writer.setHeight(28, at: t(0))
        #expect(writer.setHeight(28.5, at: t(0.2)) == [.setHeight(28.5)])
        #expect(writer.setHeight(28.5, at: t(0.4)).isEmpty)
        #expect(writer.setHeight(31, at: t(4.99)) == [.setHeight(31)])
        #expect(writer.setHeight(33, at: t(5)) == [.close(end: t(5)), .open(start: t(5), heightIn: 33)])
        #expect(writer.openSegment == .init(start: t(5), heightIn: 33))
    }

    @Test func closesOnPresenceLossAndDisconnect() {
        var writer = SegmentWriter()
        _ = writer.setHeight(28, at: t(0))
        _ = writer.setPresent(true, at: t(0))
        #expect(writer.setPresent(false, at: t(100)) == [.close(end: t(100))])
        #expect(writer.setHeight(40, at: t(110)).isEmpty)
        #expect(writer.setPresent(true, at: t(120)) == [.open(start: t(120), heightIn: 40)])
        #expect(writer.setHeight(nil, at: t(130)) == [.close(end: t(130))])
        #expect(writer.openSegment == nil)
    }

    @Test func idleClosesAtLastInputButNeverBeforeStart() {
        var writer = SegmentWriter()
        _ = writer.setHeight(28, at: t(0))
        _ = writer.setPresent(true, at: t(0))
        #expect(writer.setPresent(false, at: t(600), lastPresent: t(290)) == [.close(end: t(290))])

        _ = writer.setPresent(true, at: t(700))
        _ = writer.setHeight(40, at: t(710))  // new segment at 710
        #expect(writer.setPresent(false, at: t(1000), lastPresent: t(705)) == [.close(end: t(710))])
    }

    @Test func heartbeatAndQuit() {
        var writer = SegmentWriter()
        #expect(writer.heartbeat(at: t(0)).isEmpty)
        _ = writer.setHeight(28, at: t(0))
        _ = writer.setPresent(true, at: t(0))
        #expect(writer.heartbeat(at: t(60)) == [.extend(end: t(60))])
        #expect(writer.close(at: t(90)) == [.close(end: t(90))])
        #expect(writer.setPresent(true, at: t(95)).isEmpty)
    }
}

@Suite struct UsageStoreTests {
    @Test func appliesWriterActionsAndReportsTheOpenSegment() throws {
        let store = try UsageStore(url: nil)
        var writer = SegmentWriter()
        try store.apply(writer.setHeight(28, at: t(0)))
        try store.apply(writer.setPresent(true, at: t(0)))
        try store.apply(writer.setHeight(28.4, at: t(1)))
        try store.apply(writer.heartbeat(at: t(60)))
        try store.apply(writer.setHeight(40, at: t(100)))
        try store.apply(writer.heartbeat(at: t(160)))

        let day = DateInterval(start: t(0), end: t(200))
        #expect(try store.segments(overlapping: day) == [
            Segment(start: t(0), end: t(100), heightIn: 28.4),
            Segment(start: t(100), end: t(160), heightIn: 40, isOpen: true),
        ])

        try store.apply(writer.setPresent(false, at: t(200), lastPresent: t(180)))
        #expect(try store.segments(overlapping: day).last == Segment(start: t(100), end: t(180), heightIn: 40))
        #expect(try store.segments(overlapping: DateInterval(start: t(180), end: t(300))).isEmpty)
    }

    @Test func persistsInWALModeAtTheGivenPath() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "uplift-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(components: "nested", "desk.db")
        do {
            let store = try UsageStore(url: url)
            try store.apply([.open(start: t(0), heightIn: 30), .close(end: t(50))])
            let wal = url.deletingLastPathComponent().appending(path: "desk.db-wal")
            #expect(FileManager.default.fileExists(atPath: wal.path(percentEncoded: false)))
        }
        let reopened = try UsageStore(url: url)
        #expect(try reopened.segments(overlapping: DateInterval(start: t(0), end: t(60))) == [
            Segment(start: t(0), end: t(50), heightIn: 30),
        ])
    }


    @Test func clearsALeftoverLiveRowWhenAsked() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "uplift-stale-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "desk.db")
        do {
            let store = try UsageStore(url: url)
            try store.apply([.open(start: t(0), heightIn: 30), .extend(end: t(60))])
        }
        // A follower reopening the store must leave the marker; only the recorder clears it.
        let reopened = try UsageStore(url: url)
        #expect(try liveRow(at: url)?.0 == 1)
        try reopened.clearStaleLiveMarker()
        #expect(try liveRow(at: url) == nil)
    }

    @Test func forceCloseOpenSegmentEndsTheOpenRow() throws {
        let store = try UsageStore(url: nil)
        try store.apply([.open(start: t(0), heightIn: 30), .extend(end: t(60))])
        try store.forceCloseOpenSegment(at: t(90))
        let segments = try store.segments(overlapping: DateInterval(start: t(0), end: t(120)))
        #expect(segments == [Segment(start: t(0), end: t(90), heightIn: 30)])
    }

    @Test func forgetOpenSegmentClearsLiveWithoutRewritingEnd() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "uplift-forget-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "desk.db")
        let store = try UsageStore(url: url)
        try store.apply([.open(start: t(0), heightIn: 30), .extend(end: t(60))])
        try store.forgetOpenSegment()
        #expect(try liveRow(at: url) == nil)
        // End stays at the last extend; a later apply must open a new row, not extend the old one.
        try store.apply([.extend(end: t(90))])
        let segments = try store.segments(overlapping: DateInterval(start: t(0), end: t(120)))
        #expect(segments == [Segment(start: t(0), end: t(60), heightIn: 30)])
        try store.apply([.open(start: t(100), heightIn: 40), .extend(end: t(110))])
        let afterOpen = try store.segments(overlapping: DateInterval(start: t(0), end: t(120)))
        #expect(afterOpen == [
            Segment(start: t(0), end: t(60), heightIn: 30),
            Segment(start: t(100), end: t(110), heightIn: 40, isOpen: true),
        ])
    }

    @Test func forgetOpenSegmentWithoutOwnershipLeavesAnotherRecordersLive() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "uplift-forget-follower-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "desk.db")
        do {
            let recorder = try UsageStore(url: url)
            try recorder.apply([.open(start: t(0), heightIn: 30), .extend(end: t(60))])
        }
        // Follower reopen has no openRowID; quitting must not clear the active marker.
        let follower = try UsageStore(url: url)
        #expect(try liveRow(at: url)?.0 == 1)
        try follower.forgetOpenSegment()
        #expect(try liveRow(at: url)?.0 == 1)
        #expect(try liveRow(at: url)?.1 == t(60).timeIntervalSince1970)
    }

    @Test func writesAndClearsTheLiveRowForCrossProcessReaders() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "uplift-live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "desk.db")
        let store = try UsageStore(url: url)
        try store.apply([.open(start: t(0), heightIn: 30)])
        let opened = try liveRow(at: url)
        #expect(opened?.0 == 1)
        #expect(opened?.1 == t(0).timeIntervalSince1970)
        try store.apply([.extend(end: t(60))])
        let extended = try liveRow(at: url)
        #expect(extended?.0 == 1)
        #expect(extended?.1 == t(60).timeIntervalSince1970)
        try store.apply([.close(end: t(90))])
        #expect(try liveRow(at: url) == nil)
    }
}

private func liveRow(at url: URL) throws -> (Int64, Double)? {
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard sqlite3_open_v2(url.path(percentEncoded: false), &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
        throw UsageStoreError(description: "open failed")
    }
    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement) }
    guard sqlite3_prepare_v2(db, "SELECT segment_id, heartbeat FROM live WHERE id = 1", -1, &statement, nil) == SQLITE_OK else {
        throw UsageStoreError(description: "prepare failed")
    }
    switch sqlite3_step(statement) {
    case SQLITE_ROW:
        return (sqlite3_column_int64(statement, 0), sqlite3_column_double(statement, 1))
    case SQLITE_DONE:
        return nil
    default:
        throw UsageStoreError(description: "step failed")
    }
}
