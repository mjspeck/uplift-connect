import AppKit
import OSLog
import UpliftTracking

private let log = Logger(subsystem: "com.mattspeck.uplift-connect", category: "role")

/// Decides which running copy of the app records usage.
///
/// The installed app and a development build (see `AppVariant`) can run at once. Both connect to
/// the desk, but only one may write the usage log and the time at height, or time would be
/// counted twice. That copy, the recorder, holds an exclusive `flock` on `tracking.lock` next to
/// the usage database. The kernel drops the lock when its process exits, however it exits, so
/// another copy takes over within `pollInterval`.
///
/// The installed app comes first: a development build records only while the installed app
/// isn't running, and hands the lock over when it starts.
@MainActor
final class TrackingRole {
    static let pollInterval: TimeInterval = 2
    static let lockURL = UsageStore.defaultURL.deletingLastPathComponent().appending(component: "tracking.lock")

    /// Called when this copy starts or stops recording. When it stops, the lock is released
    /// after the callback returns, so the callback can finish its writes first.
    var onChange: ((_ isRecorder: Bool) -> Void)?
    private(set) var isRecorder = false

    private var lockFD: Int32 = -1
    private var timer: Timer?

    /// Claims the recorder role if it's free, then keeps checking.
    func start() {
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        update()
    }

    /// Stops checking and gives up the role; call when quitting, after the last write.
    func stop() {
        timer?.invalidate()
        timer = nil
        if isRecorder {
            isRecorder = false
            flock(lockFD, LOCK_UN)
        }
    }

    private func update() {
        if AppVariant.isDevelopmentBuild && installedAppIsRunning() {
            guard isRecorder else { return }
            log.notice("Handing usage recording to the installed app")
            isRecorder = false
            onChange?(false)
            flock(lockFD, LOCK_UN)
            return
        }
        guard !isRecorder, openLock(), flock(lockFD, LOCK_EX | LOCK_NB) == 0 else { return }
        log.notice("Recording usage (\(AppVariant.isDevelopmentBuild ? "development build" : "installed app", privacy: .public))")
        isRecorder = true
        onChange?(true)
    }

    private func openLock() -> Bool {
        if lockFD >= 0 { return true }
        let url = Self.lockURL
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            log.error("Can't create \(url.path, privacy: .public): \(error, privacy: .public)")
            return false
        }
        lockFD = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        if lockFD < 0 {
            log.error("Can't open \(url.path, privacy: .public): \(String(cString: strerror(errno)), privacy: .public)")
            return false
        }
        return true
    }

    private func installedAppIsRunning() -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: AppVariant.installedBundleID)
            .contains { !$0.isTerminated }
    }
}
