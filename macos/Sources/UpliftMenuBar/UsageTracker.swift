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
        queue.sync {}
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
        let segments = try queue.sync { try store.segments(overlapping: today) }
        return UsageTotals(segments: segments, from: today.start, to: now)
    }

    /// Per-day totals from `firstDay` through `lastDay` (local calendar days, inclusive).
    func dailyUsage(from firstDay: Date, through lastDay: Date) throws -> [UsageBucket] {
        guard let store else { throw UsageStoreError(description: openError ?? "no database") }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: firstDay)
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: lastDay)) ?? lastDay
        let segments = try queue.sync { try store.segments(overlapping: DateInterval(start: start, end: max(start, end))) }
        return UsageBucket.days(from: start, through: lastDay, segments: segments, now: .now, calendar: calendar)
    }

    /// Per-hour totals for `day`'s local calendar day.
    func hourlyUsage(on day: Date) throws -> [UsageBucket] {
        guard let store else { throw UsageStoreError(description: openError ?? "no database") }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start
        let segments = try queue.sync { try store.segments(overlapping: DateInterval(start: start, end: end)) }
        return UsageBucket.hours(of: start, segments: segments, now: .now, calendar: calendar)
    }

    /// Each local calendar day's sitting and standing spans from `firstDay` through `lastDay` (inclusive).
    func timeline(from firstDay: Date, through lastDay: Date) throws -> [TimelineDay] {
        guard let store else { throw UsageStoreError(description: openError ?? "no database") }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: firstDay)
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: lastDay)) ?? lastDay
        let segments = try queue.sync { try store.segments(overlapping: DateInterval(start: start, end: max(start, end))) }
        return TimelineDay.days(from: start, through: lastDay, segments: segments, now: .now, calendar: calendar)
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
        guard !actions.isEmpty, let store else { return }
        queue.async {
            do {
                try store.apply(actions)
            } catch {
                log.error("Usage write failed: \(error, privacy: .public)")
                // Rollbacks restore the previous open row. Finish any close and re-apply any open
                // on this same serial queue before later heartbeats or transitions run, so the
                // store matches the writer the MainActor already advanced.
                var closeEnd: Date?
                var open: (start: Date, heightIn: Double)?
                for action in actions {
                    switch action {
                    case .close(let end):
                        closeEnd = end
                    case .open(let start, let heightIn):
                        open = (start, heightIn)
                    default:
                        break
                    }
                }
                guard closeEnd != nil || open != nil else { return }
                // Two attempts cover ~4s of SQLITE_BUSY (busy timeout is 2s). Stay on this
                // queue so later heartbeats cannot extend the row while the close is pending.
                var recovered = false
                for attempt in 1...2 {
                    do {
                        try store.forceCloseOpenSegment(at: closeEnd ?? .now)
                        if let open {
                            try store.apply([.open(start: open.start, heightIn: open.heightIn)])
                        }
                        recovered = true
                        break
                    } catch {
                        log.error(
                            "Reconciling after a failed write failed (attempt \(attempt)): \(error, privacy: .public)"
                        )
                    }
                }
                if !recovered {
                    log.error("Giving up reconciling after a failed write; open row may still be live")
                }
            }
        }
    }
}
