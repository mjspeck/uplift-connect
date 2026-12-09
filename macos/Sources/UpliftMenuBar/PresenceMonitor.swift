import AppKit
import CoreGraphics

/// Tracks whether the user is at the Mac: screen unlocked, Mac awake, and keyboard/mouse input
/// within the last `idleThreshold`.
@MainActor
final class PresenceMonitor: NSObject {
    static let idleThreshold: TimeInterval = 300
    static let pollInterval: TimeInterval = 15

    /// Called with the new presence and, when presence is lost, the moment it ended
    /// (the last input time for idle, otherwise now). Also called once from `start()`.
    var onChange: ((_ isPresent: Bool, _ at: Date) -> Void)?

    private(set) var isPresent = false
    private var isLocked = false
    private var isAsleep = false
    private var isIdle = false
    private var pollTimer: Timer?

    func start() {
        // AppKit suspends distributed notifications while the app is inactive, which a menu-bar
        // app nearly always is, so ask for immediate delivery.
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(
            self, selector: #selector(screenLocked), name: .init("com.apple.screenIsLocked"), object: nil,
            suspensionBehavior: .deliverImmediately
        )
        distributed.addObserver(
            self, selector: #selector(screenUnlocked), name: .init("com.apple.screenIsUnlocked"), object: nil,
            suspensionBehavior: .deliverImmediately
        )
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)

        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update {} }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer

        isLocked = Self.screenIsLocked()
        update {}
        onChange?(isPresent, .now)
    }

    @objc private func screenLocked(_ notification: Notification) { update { isLocked = true } }
    @objc private func screenUnlocked(_ notification: Notification) { update { isLocked = false } }
    @objc private func willSleep(_ notification: Notification) { update { isAsleep = true } }
    @objc private func didWake(_ notification: Notification) { update { isAsleep = false } }

    /// Applies `change`, re-samples idle time, and reports a presence change.
    private func update(_ change: () -> Void) {
        change()
        let now = Date.now
        let idleSeconds = CGEventSource.secondsSinceLastEventType(
            .combinedSessionState, eventType: CGEventType(rawValue: ~0)!
        )
        isIdle = idleSeconds >= Self.idleThreshold
        let present = !isLocked && !isAsleep && !isIdle
        guard present != isPresent else { return }
        isPresent = present
        let endedAt = !present && isIdle ? now.addingTimeInterval(-idleSeconds) : now
        onChange?(present, endedAt)
    }

    private static func screenIsLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return session["CGSSessionScreenIsLocked"] as? Bool ?? false
    }
}
