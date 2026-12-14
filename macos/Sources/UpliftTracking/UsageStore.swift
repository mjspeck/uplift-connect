import Foundation
import SQLite3

public struct UsageStoreError: Error, CustomStringConvertible {
    public let description: String

    public init(description: String) {
        self.description = description
    }
}

/// The `segments` database shared with the Python readers (see the tracking contract).
///
/// Not thread-safe: confine each instance to one serial queue.
public final class UsageStore: @unchecked Sendable {
    /// `~/Library/Application Support/uplift-connect/desk.db`
    public static var defaultURL: URL {
        URL.applicationSupportDirectory.appending(components: "uplift-connect", "desk.db")
    }

    private var db: OpaquePointer?
    /// Row id of the segment this instance opened and has not closed yet.
    private var openRowID: Int64?

    /// Opens (creating if needed) the database at `url`, or a private in-memory database when nil.
    public init(url: URL?) throws {
        let path: String
        if let url {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            path = url.path(percentEncoded: false)
        } else {
            path = ":memory:"
        }
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "out of memory"
            sqlite3_close(db)
            db = nil
            throw UsageStoreError(description: "Couldn't open \(path): \(message)")
        }
        sqlite3_busy_timeout(db, 2000)
        try execute("PRAGMA journal_mode=WAL")
        try execute("PRAGMA synchronous=NORMAL")
        try execute("""
            CREATE TABLE IF NOT EXISTS segments (
              id INTEGER PRIMARY KEY,
              start REAL NOT NULL,
              "end" REAL NOT NULL,
              height_in REAL NOT NULL
            )
            """)
        try execute("CREATE INDEX IF NOT EXISTS segments_start ON segments(start)")
        // Cross-process readers (Python) treat the pointed-at segment as open while this row's
        // heartbeat is fresh; cleared on close. Stale rows mean the writer died.
        try execute("""
            CREATE TABLE IF NOT EXISTS live (
              id INTEGER PRIMARY KEY CHECK (id = 1),
              segment_id INTEGER NOT NULL,
              heartbeat REAL NOT NULL
            )
            """)
        // The standing goal, written by any copy of the app and by the Python CLI and MCP server.
        try execute("""
            CREATE TABLE IF NOT EXISTS standing_goal (
              id INTEGER PRIMARY KEY CHECK (id = 1),
              preset TEXT,
              daily_standing_min REAL,
              standing_share REAL,
              sitting_limit_min REAL,
              set_at REAL NOT NULL
            )
            """)
    }

    /// The current standing goal, or nil when none is set.
    public func standingGoal() throws -> StandingGoal? {
        let statement = try prepare(
            "SELECT preset, daily_standing_min, standing_share, sitting_limit_min FROM standing_goal WHERE id = 1"
        )
        defer { sqlite3_finalize(statement) }
        switch sqlite3_step(statement) {
        case SQLITE_ROW:
            func real(_ column: Int32) -> Double? {
                sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : sqlite3_column_double(statement, column)
            }
            return StandingGoal(
                dailyStanding: real(1).map { $0 * 60 },
                standingShare: real(2),
                sittingLimit: real(3).map { $0 * 60 },
                preset: sqlite3_column_text(statement, 0).map { String(cString: $0) }
            )
        case SQLITE_DONE:
            return nil
        default:
            throw lastError()
        }
    }

    /// Sets the standing goal, or clears it when `goal` is nil.
    public func setStandingGoal(_ goal: StandingGoal?, at time: Date) throws {
        guard let goal else {
            try execute("DELETE FROM standing_goal")
            return
        }
        guard goal.isValid else { throw UsageStoreError(description: "A goal needs at least one target, each above zero") }
        try execute(
            """
            INSERT OR REPLACE INTO standing_goal
              (id, preset, daily_standing_min, standing_share, sitting_limit_min, set_at)
            VALUES (1, ?1, ?2, ?3, ?4, ?5)
            """,
            goal.preset.map(Value.text) ?? .null,
            goal.dailyStanding.map { .real($0 / 60) } ?? .null,
            goal.standingShare.map(Value.real) ?? .null,
            goal.sittingLimit.map { .real($0 / 60) } ?? .null,
            .real(time.timeIntervalSince1970)
        )
    }

    /// Drops a `live` marker left by a crashed previous recorder. Call only after acquiring the
    /// exclusive recorder role so a follower opening the store cannot clear the active marker.
    public func clearStaleLiveMarker() throws {
        try execute("DELETE FROM live")
    }

    /// Forgets the open row for local readers without rewriting its end (recorder handoff).
    /// No-ops when this instance owns no open row, so a follower quit cannot clear the
    /// active recorder's shared `live` marker. When owned, deletes only that segment's marker.
    public func forgetOpenSegment() throws {
        guard let rowID = openRowID else { return }
        openRowID = nil
        try execute("DELETE FROM live WHERE segment_id = ?1", .integer(rowID))
    }

    /// Closes the open segment at `end` and clears `live` in one transaction, for recovery after a
    /// rolled-back apply. Leaves `openRowID` unchanged if the transaction fails.
    public func forceCloseOpenSegment(at end: Date) throws {
        let rowID = openRowID
        try execute("BEGIN IMMEDIATE")
        do {
            if let rowID {
                try execute(
                    #"UPDATE segments SET "end" = ?1 WHERE id = ?2"#,
                    .real(end.timeIntervalSince1970), .integer(rowID)
                )
            }
            try execute("DELETE FROM live")
            try execute("COMMIT")
            openRowID = nil
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    deinit {
        sqlite3_close(db)
    }

    /// Performs `SegmentWriter` actions in one transaction (segment + live row stay in sync).
    public func apply(_ actions: [SegmentWriter.Action]) throws {
        guard !actions.isEmpty else { return }
        let previousOpen = openRowID
        try execute("BEGIN IMMEDIATE")
        do {
            for action in actions {
                try apply(action)
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            openRowID = previousOpen
            throw error
        }
    }

    private func apply(_ action: SegmentWriter.Action) throws {
        switch action {
        case .open(let start, let heightIn):
            let time = start.timeIntervalSince1970
            try execute(#"INSERT INTO segments (start, "end", height_in) VALUES (?1, ?1, ?2)"#, .real(time), .real(heightIn))
            let rowID = sqlite3_last_insert_rowid(db)
            openRowID = rowID
            try execute(
                "INSERT OR REPLACE INTO live (id, segment_id, heartbeat) VALUES (1, ?1, ?2)",
                .integer(rowID), .real(time)
            )
        case .setHeight(let heightIn):
            guard let openRowID else { return }
            try execute("UPDATE segments SET height_in = ?1 WHERE id = ?2", .real(heightIn), .integer(openRowID))
        case .extend(let end):
            guard let openRowID else { return }
            let time = end.timeIntervalSince1970
            try execute(#"UPDATE segments SET "end" = ?1 WHERE id = ?2"#, .real(time), .integer(openRowID))
            try execute(
                "INSERT OR REPLACE INTO live (id, segment_id, heartbeat) VALUES (1, ?1, ?2)",
                .integer(openRowID), .real(time)
            )
        case .close(let end):
            guard let rowID = openRowID else { return }
            openRowID = nil
            try execute(#"UPDATE segments SET "end" = ?1 WHERE id = ?2"#, .real(end.timeIntervalSince1970), .integer(rowID))
            try execute("DELETE FROM live")
        }
    }

    /// Segments overlapping `interval`, oldest first. The segment still open in this instance is
    /// always included (its stored end may lag behind) and marked `isOpen`.
    public func segments(overlapping interval: DateInterval) throws -> [Segment] {
        let sql = #"""
            SELECT id, start, "end", height_in FROM segments
            WHERE start < ?1 AND ("end" > ?2 OR id = ?3)
            ORDER BY start
            """#
        let statement = try prepare(
            sql, .real(interval.end.timeIntervalSince1970), .real(interval.start.timeIntervalSince1970),
            .integer(openRowID ?? -1)
        )
        defer { sqlite3_finalize(statement) }
        var result: [Segment] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                result.append(Segment(
                    start: Date(timeIntervalSince1970: sqlite3_column_double(statement, 1)),
                    end: Date(timeIntervalSince1970: sqlite3_column_double(statement, 2)),
                    heightIn: sqlite3_column_double(statement, 3),
                    isOpen: sqlite3_column_int64(statement, 0) == openRowID
                ))
            case SQLITE_DONE:
                return result
            default:
                throw lastError()
            }
        }
    }

    // MARK: SQLite helpers

    private enum Value {
        case real(Double)
        case integer(Int64)
        case text(String)
        case null
    }

    /// Tells SQLite to copy bound text before the call returns.
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func execute(_ sql: String, _ values: Value...) throws {
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        var code = sqlite3_step(statement)
        while code == SQLITE_ROW { code = sqlite3_step(statement) }
        guard code == SQLITE_DONE else { throw lastError() }
    }

    private func prepare(_ sql: String, _ values: Value...) throws -> OpaquePointer? {
        try prepare(sql, values)
    }

    private func prepare(_ sql: String, _ values: [Value]) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw lastError() }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let code = switch value {
            case .real(let number): sqlite3_bind_double(statement, index, number)
            case .integer(let number): sqlite3_bind_int64(statement, index, number)
            case .text(let string): sqlite3_bind_text(statement, index, string, -1, Self.transient)
            case .null: sqlite3_bind_null(statement, index)
            }
            guard code == SQLITE_OK else {
                sqlite3_finalize(statement)
                throw lastError()
            }
        }
        return statement
    }

    private func lastError() -> UsageStoreError {
        UsageStoreError(description: String(cString: sqlite3_errmsg(db)))
    }
}
