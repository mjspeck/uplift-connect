import Foundation
import OSLog
import UpliftTracking

private let log = Logger(subsystem: "com.mattspeck.uplift-connect", category: "usage")

/// Feeds presence and desk height into a `SegmentWriter` and writes its actions to the usage
/// database on a serial background queue, so the BLE delegate path never waits on disk I/O.
@MainActor
final class UsageTracker {
    private static let heartbeatInterval: TimeInterval = 60

    private var writer = SegmentWriter()
    private let store: UsageStore?
    private let queue = DispatchQueue(label: "com.mattspeck.uplift-connect.usage-store")
    private var heartbeatTimer: Timer?
    /// Close/open actions not yet persisted; touched only on `queue`.
    private var pendingTransition: [SegmentWriter.Action] = []
    /// Why the database couldn't be opened, if it couldn't.
    let openError: String?

    init() {
        do {
            store = try UsageStore(url: UsageStore.defaultURL)
            openError = nil
        } catch {
            store = nil
            openError = "\(error)"
            log.error("Usage tracking disabled: \(error, privacy: .public)")
        }
        let timer = Timer(timeInterval: Self.heartbeatInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.record(self.writer.heartbeat(at: .now))
            }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        heartbeatTimer = timer
    }

    func setPresent(_ isPresent: Bool, at time: Date) {
        record(writer.setPresent(isPresent, at: .now, lastPresent: time))
    }

    /// The live desk height, or nil while disconnected or before the height is known.
    func setHeight(_ heightIn: Double?) {
        record(writer.setHeight(heightIn, at: .now))
    }

    /// Closes the open segment and waits for the write to land. A segment opens again once
    /// presence and height are both reported again.
    func pause() {
        record(writer.close(at: .now))
        queue.sync {
            guard let store else { return }
            // Drain the close (and any earlier pending transition) before handing off.
            self.drainPendingLocked(store: store)
            // Relinquishing the recorder: even if the close never committed, stop treating a
            // local open row as live so history cannot extend into the successor's recording.
            try? store.forgetOpenSegment()
            pendingTransition = []
        }
    }

    /// Stops the heartbeat, closes the open segment, and waits for all writes; call when quitting.
    func finish() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        pause()
    }

    /// Sitting/standing time since local midnight, counting the open segment up to now.
    func todayTotals() throws -> UsageTotals {
        guard let store else { throw UsageStoreError(description: openError ?? "no database") }
        let now = Date.now
        let today = DateInterval(start: Calendar.current.startOfDay(for: now), end: now)
        let segments = try queue.sync {
            try self.requireSettledForReadLocked()
            return try store.segments(overlapping: today)
        }
        return UsageTotals(segments: segments, from: today.start, to: now)
    }

    /// Per-day totals from `firstDay` through `lastDay` (local calendar days, inclusive).
    func dailyUsage(from firstDay: Date, through lastDay: Date) throws -> [UsageBucket] {
        guard let store else { throw UsageStoreError(description: openError ?? "no database") }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: firstDay)
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: lastDay)) ?? lastDay
        let interval = DateInterval(start: start, end: max(start, end))
        let segments = try queue.sync {
            try self.requireSettledForReadLocked()
            return try store.segments(overlapping: interval)
        }
        return UsageBucket.days(from: start, through: lastDay, segments: segments, now: .now, calendar: calendar)
    }

    /// Per-hour totals for `day`'s local calendar day.
    func hourlyUsage(on day: Date) throws -> [UsageBucket] {
        guard let store else { throw UsageStoreError(description: openError ?? "no database") }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start
        let interval = DateInterval(start: start, end: end)
        let segments = try queue.sync {
            try self.requireSettledForReadLocked()
            return try store.segments(overlapping: interval)
        }
        return UsageBucket.hours(of: start, segments: segments, now: .now, calendar: calendar)
    }

    /// Each local calendar day's sitting and standing spans from `firstDay` through `lastDay` (inclusive).
    func timeline(from firstDay: Date, through lastDay: Date) throws -> [TimelineDay] {
        guard let store else { throw UsageStoreError(description: openError ?? "no database") }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: firstDay)
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: lastDay)) ?? lastDay
        let interval = DateInterval(start: start, end: max(start, end))
        let segments = try queue.sync {
            try self.requireSettledForReadLocked()
            return try store.segments(overlapping: interval)
        }
        return TimelineDay.days(from: start, through: lastDay, segments: segments, now: .now, calendar: calendar)
    }

    /// The standing goal, read fresh so a change from the CLI or another copy shows at once.
    func standingGoal() throws -> StandingGoal? {
        guard let store else { throw UsageStoreError(description: openError ?? "no database") }
        return try queue.sync { try store.standingGoal() }
    }

    /// Reads the standing goal on the store queue and hands it to `deliver` on the main actor, so
    /// a timer never waits behind a write that is retrying a busy database.
    func readStandingGoal(_ deliver: @escaping @MainActor @Sendable (StandingGoal?) -> Void) {
        guard let store else { return }
        queue.async {
            do {
                let goal = try store.standingGoal()
                DispatchQueue.main.async { deliver(goal) }
            } catch {
                log.error("Reading the standing goal failed: \(error, privacy: .public)")
            }
        }
    }

    func setStandingGoal(_ goal: StandingGoal?) throws {
        guard let store else { throw UsageStoreError(description: openError ?? "no database") }
        try queue.sync { try store.setStandingGoal(goal, at: .now) }
    }

    /// Drops a `live` marker left by a crashed previous recorder. Call only after this copy
    /// has acquired the exclusive recorder role.
    func clearStaleLiveMarker() {
        guard let store else { return }
        queue.sync {
            do {
                try store.clearStaleLiveMarker()
            } catch {
                log.error("Clearing stale live marker failed: \(error, privacy: .public)")
            }
        }
    }

    private func record(_ actions: [SegmentWriter.Action]) {
        guard let store else { return }
        queue.async {
            // Drain any uncommitted close/open before new writes (including heartbeats).
            if !self.pendingTransition.isEmpty {
                if self.applyWithRetries(self.pendingTransition, store: store) {
                    self.pendingTransition = []
                } else if actions.allSatisfy({
                    if case .extend = $0 { return true }
                    return false
                }) {
                    // Do not extend a row the writer has already left.
                    return
                }
            }

            guard !actions.isEmpty else { return }
            let batch: [SegmentWriter.Action]
            if self.pendingTransition.isEmpty {
                batch = actions
            } else {
                batch = self.pendingTransition + actions.filter {
                    if case .extend = $0 { return false }
                    return true
                }
            }

            if self.applyWithRetries(batch, store: store) {
                self.pendingTransition = []
                return
            }

            let recovery = batch.filter {
                switch $0 {
                case .close, .open: true
                default: false
                }
            }
            if !recovery.isEmpty {
                self.pendingTransition = recovery
            }
        }
    }

    /// Must run on `queue`. Menu reads must not retry writes under `queue.sync` (a held write
    /// lock can stall the main actor for seconds). Recovery stays on the background `record` path.
    private func requireSettledForReadLocked() throws {
        guard pendingTransition.isEmpty else {
            throw UsageStoreError(description: "pending usage write")
        }
    }

    /// Must run on `queue`. Retries a held close/open until it commits (or attempts are exhausted).
    private func drainPendingLocked(store: UsageStore) {
        guard !pendingTransition.isEmpty else { return }
        if applyWithRetries(pendingTransition, store: store) {
            pendingTransition = []
        }
    }

    /// Three attempts (~6s of SQLITE_BUSY) for a batch on the store queue.
    private func applyWithRetries(_ actions: [SegmentWriter.Action], store: UsageStore) -> Bool {
        guard !actions.isEmpty else { return true }
        for attempt in 1...3 {
            do {
                try store.apply(actions)
                return true
            } catch {
                log.error("Usage write failed (attempt \(attempt)): \(error, privacy: .public)")
            }
        }
        return false
    }
}
