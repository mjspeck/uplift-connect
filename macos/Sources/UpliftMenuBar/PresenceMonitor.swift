import AppKit
import CoreGraphics

/// Tracks whether the user is at the Mac: screen unlocked, Mac awake, keyboard/mouse input
/// within the last `idleThreshold`, and, when `requiresExternalDisplay` says so, an external
/// display connected.
@MainActor
final class PresenceMonitor: NSObject {
    static let idleThreshold: TimeInterval = 300
    static let pollInterval: TimeInterval = 15

    /// Called with the new presence and, when presence is lost, the moment it ended
    /// (the last input time for idle, otherwise now). Also called once from `start()`.
    var onChange: ((_ isPresent: Bool, _ at: Date) -> Void)?
    /// Whether the user counts as away while no external display is connected. Read on every
    /// update, so a setting changed by another copy of the app applies by the next poll.
    var requiresExternalDisplay: () -> Bool = { false }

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
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil
        )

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
    @objc private func screensChanged(_ notification: Notification) { update {} }

    /// Re-evaluates presence now, for example after `requiresExternalDisplay` changes.
    func refresh() { update {} }

    /// Applies `change`, re-samples idle time and displays, and reports a presence change.
    private func update(_ change: () -> Void) {
        change()
        let now = Date.now
        let idleSeconds = CGEventSource.secondsSinceLastEventType(
            .combinedSessionState, eventType: CGEventType(rawValue: ~0)!
        )
        isIdle = idleSeconds >= Self.idleThreshold
        let displayMissing = requiresExternalDisplay() && !Self.hasExternalDisplay()
        let present = !isLocked && !isAsleep && !isIdle && !displayMissing
        guard present != isPresent else { return }
        isPresent = present
        let endedAt = !present && isIdle ? now.addingTimeInterval(-idleSeconds) : now
        onChange?(present, endedAt)
    }

    /// Whether any connected display is external. Online displays include sleeping and
    /// mirrored ones, so a monitor that is asleep or mirroring the built-in screen still counts.
    private static func hasExternalDisplay() -> Bool {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return false }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &displays, &count) == .success else { return false }
        return displays.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) == 0 }
    }

    private static func screenIsLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return session["CGSSessionScreenIsLocked"] as? Bool ?? false
    }
}
