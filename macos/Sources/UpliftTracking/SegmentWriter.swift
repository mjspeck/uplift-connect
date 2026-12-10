import Foundation

/// The segment-writing rules of the tracking contract as a pure state machine.
///
/// A segment is open exactly while the user is present and the desk height is known. Every input
/// returns the database actions it implies; `UsageStore.apply(_:)` performs them.
public struct SegmentWriter: Sendable {
    /// A height change within this long of a segment's start updates that segment instead of
    /// starting a new one, so the ~5 Hz height updates during motion collapse into few rows.
    public static let coalesceWindow: TimeInterval = 5

    public enum Action: Equatable, Sendable {
        /// Insert a row with `start = end = start`.
        case open(start: Date, heightIn: Double)
        /// Set the open row's `height_in`.
        case setHeight(Double)
        /// Heartbeat: set the open row's `end`; the row stays open.
        case extend(end: Date)
        /// Set the open row's `end`; the row is no longer open.
        case close(end: Date)
    }

    public struct OpenSegment: Equatable, Sendable {
        public var start: Date
        public var heightIn: Double

        public init(start: Date, heightIn: Double) {
            self.start = start
            self.heightIn = heightIn
        }
    }

    public private(set) var openSegment: OpenSegment?
    private var isPresent = false
    private var heightIn: Double?

    public init() {}

    /// Presence changed. When presence is lost, the open segment ends at `lastPresent`
    /// (the last input time for idle; `now` otherwise).
    public mutating func setPresent(_ present: Bool, at now: Date, lastPresent: Date? = nil) -> [Action] {
        isPresent = present
        return reconcile(at: now, closingAt: lastPresent ?? now)
    }

    /// Desk height in inches, or nil when the desk is disconnected or its height is not yet known.
    public mutating func setHeight(_ heightIn: Double?, at now: Date) -> [Action] {
        self.heightIn = heightIn
        return reconcile(at: now, closingAt: now)
    }

    public func heartbeat(at now: Date) -> [Action] {
        openSegment == nil ? [] : [.extend(end: now)]
    }

    /// Drops the in-memory open segment but keeps presence and height, so `reopenIfNeeded`
    /// can open again from the latest inputs after a failed write was rolled back.
    public mutating func discardOpenSegment() {
        openSegment = nil
    }

    /// Opens a segment when present with a known height and none is open.
    public mutating func reopenIfNeeded(at now: Date) -> [Action] {
        reconcile(at: now, closingAt: now)
    }

    /// Recording stops (the app quits or another copy takes over): close the open segment and
    /// forget presence and height, so a segment opens again only once both are reported again.
    public mutating func close(at now: Date) -> [Action] {
        isPresent = false
        heightIn = nil
        return reconcile(at: now, closingAt: now)
    }

    private mutating func reconcile(at now: Date, closingAt end: Date) -> [Action] {
        let height = isPresent ? heightIn : nil
        switch (openSegment, height) {
        case (nil, nil):
            return []
        case (nil, let height?):
            openSegment = OpenSegment(start: now, heightIn: height)
            return [.open(start: now, heightIn: height)]
        case (let segment?, nil):
            openSegment = nil
            return [.close(end: max(end, segment.start))]
        case (let segment?, let height?):
            if height == segment.heightIn { return [] }
            if now.timeIntervalSince(segment.start) < Self.coalesceWindow {
                openSegment?.heightIn = height
                return [.setHeight(height)]
            }
            openSegment = OpenSegment(start: now, heightIn: height)
            return [.close(end: now), .open(start: now, heightIn: height)]
        }
    }
}
