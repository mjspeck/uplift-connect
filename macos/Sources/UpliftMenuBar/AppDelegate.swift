import AppKit
import OSLog
import ServiceManagement
import SwiftUI
import UpliftHistory
import UpliftProtocol
import UpliftTracking
import UserNotifications

private let log = Logger(subsystem: "com.mattspeck.uplift-connect", category: "goal")

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let controller: DeskController
    private let presence = PresenceMonitor()
    private let tracker = UsageTracker()
    /// Whether this copy records usage and the time at height; see `TrackingRole`.
    private let role = TrackingRole()
    private var statusItem: NSStatusItem?
    private let statusLineItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    /// Says which copy records usage; shown only in a development build or a copy that doesn't record.
    private let roleItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let todayItem = NSMenuItem(title: "", action: #selector(showHistory), keyEquivalent: "")
    private var historyWindow: NSWindow?
    private let openAtLoginItem = NSMenuItem(title: "Open at Login", action: nil, keyEquivalent: "")
    private let timeAtHeightItem = NSMenuItem(title: "Show Time at Height", action: nil, keyEquivalent: "")
    private let externalDisplayItem = NSMenuItem(title: "Pause Tracking Without External Display", action: nil, keyEquivalent: "")
    private let goalItem = NSMenuItem(title: "Standing Goal", action: nil, keyEquivalent: "")
    private let noGoalItem = NSMenuItem(title: "None", action: nil, keyEquivalent: "")
    private let customGoalItem = NSMenuItem(title: "Custom…", action: nil, keyEquivalent: "")
    private let reminderItem = NSMenuItem(title: "Remind Me to Stand Up", action: nil, keyEquivalent: "")
    private let updater = AppUpdater()
    /// Shown once `updater` finds a newer release.
    private let updateItem = NSMenuItem(title: "", action: #selector(installUpdate), keyEquivalent: "")
    private var goalWindow: NSWindow?
    /// The standing goal as last read from desk.db: on launch, when the menu opens, every 30
    /// seconds while reminders are on, and when this copy sets it.
    private var goal: StandingGoal? {
        didSet { goalRevision += 1 }
    }
    /// Counts changes to `goal`, so a background read that started before one is dropped.
    private var goalRevision = 0
    /// Result of the last Open at Login or reminder change, shown in the status line until the menu has shown it.
    private var statusMessage: String?
    private var shownStatusMessage: String?
    /// The time at height. Each launch starts from the clock the previous run saved, so
    /// presence events and quitting update it in full before the first height arrives.
    /// Only the recorder changes and saves it; other copies show the recorder's saved clock.
    private var dwell = AppDelegate.loadDwell()?.clamped(to: .now) ?? HeightDwell()
    private var clockTimer: Timer?

    private static let showTimeAtHeightKey = "showTimeAtHeight"
    private var showTimeAtHeight: Bool {
        get { AppVariant.defaults.bool(forKey: Self.showTimeAtHeightKey) }
        set { AppVariant.defaults.set(newValue, forKey: Self.showTimeAtHeightKey) }
    }

    private static let requireExternalDisplayKey = "requireExternalDisplay"
    private var requireExternalDisplay: Bool {
        get { AppVariant.defaults.bool(forKey: Self.requireExternalDisplayKey) }
        set { AppVariant.defaults.set(newValue, forKey: Self.requireExternalDisplayKey) }
    }

    private static let remindersKey = "standReminders"
    private var remindersOn: Bool {
        get { AppVariant.defaults.bool(forKey: Self.remindersKey) }
        set { AppVariant.defaults.set(newValue, forKey: Self.remindersKey) }
    }

    /// The sitting stretch (its start) the last delivered reminder was for, so each stretch gets one.
    /// Saved, so a relaunch or a new recorder doesn't remind again for the same stretch.
    private static let remindedStretchKey = "remindedSittingStretch"
    private var remindedStretch: Date? {
        get { AppVariant.defaults.object(forKey: Self.remindedStretchKey) as? Date }
        set { AppVariant.defaults.set(newValue, forKey: Self.remindedStretchKey) }
    }

    /// The stretch a reminder is being sent for, and when the send began. Shared, so a recorder
    /// that takes over mid-send doesn't send the same stretch again. A send that a quit abandons
    /// leaves it behind, so it counts only for `pendingReminderTimeout`; then a later check retries.
    private static let pendingStretchKey = "pendingSittingStretch"
    private static let pendingSinceKey = "pendingSittingStretchSince"
    private static let pendingReminderTimeout: TimeInterval = 60
    private var pendingStretch: Date? {
        get { AppVariant.defaults.object(forKey: Self.pendingStretchKey) as? Date }
        set {
            AppVariant.defaults.set(newValue, forKey: Self.pendingStretchKey)
            AppVariant.defaults.set(newValue == nil ? nil : Date.now, forKey: Self.pendingSinceKey)
        }
    }

    private func isPending(_ stretch: Date, at now: Date) -> Bool {
        guard pendingStretch == stretch, let since = AppVariant.defaults.object(forKey: Self.pendingSinceKey) as? Date
        else { return false }
        return now.timeIntervalSince(since) < Self.pendingReminderTimeout
    }

    /// Notifications need a bundle identifier, which `swift run` doesn't have.
    private let notificationsAvailable = Bundle.main.bundleIdentifier != nil

    private static let dwellKey = "heightDwell"
    private static func loadDwell() -> HeightDwell? {
        AppVariant.defaults.data(forKey: dwellKey).flatMap { try? JSONDecoder().decode(HeightDwell.self, from: $0) }
    }

    init(controller: DeskController) {
        self.controller = controller
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.menu = makeMenu()
        statusItem = item
        controller.onChange = { [weak self] in
            guard let self else { return }
            if self.role.isRecorder {
                self.observeHeight()
                self.tracker.setHeight(self.controller.liveHeight?.inches)
            }
            self.refresh()
        }
        presence.onChange = { [weak self] isPresent, time in
            guard let self else { return }
            if self.role.isRecorder {
                self.tracker.setPresent(isPresent, at: time)
                self.updateDwell { $0.setPresent(isPresent, at: time) }
            }
            self.refresh()
        }
        role.onChange = { [weak self] isRecorder in
            guard let self else { return }
            if isRecorder { self.startRecording() } else { self.tracker.pause() }
            self.refresh()
        }
        updater.onChange = { [weak self] in self?.refresh() }
        updater.onFailure = { [weak self] message in
            self?.statusMessage = message
            self?.refresh()
        }
        presence.requiresExternalDisplay = { [weak self] in self?.requireExternalDisplay ?? false }
        if notificationsAvailable {
            UNUserNotificationCenter.current().delegate = self
        }
        goal = try? tracker.standingGoal()
        presence.start()
        controller.start()
        updater.start()
        // A copy that can't open desk.db must not take the recorder lock: it would
        // advertise recording and drop every write until restarted with a working store.
        if tracker.openError == nil {
            role.start()
        }
        // Keeps the time at height current and heartbeats aliveAt so a kill without
        // terminate still leaves a gap the next launch can treat as a break.
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refresh()
                if self.role.isRecorder {
                    self.updateDwell { $0.touch(at: .now) }
                    if self.remindersOn {
                        // Picks up a goal set from the CLI or another copy, unless this copy
                        // changed or reread the goal while the read was queued.
                        let revision = self.goalRevision
                        self.tracker.readStandingGoal { [weak self] goal in
                            guard let self, self.goalRevision == revision else { return }
                            self.goal = goal
                            self.checkSittingReminder()
                        }
                    }
                }
            }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        clockTimer = timer
        refresh()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if role.isRecorder {
            // Quitting starts an absence: if the next launch comes after a break, the clock restarts.
            updateDwell { $0.setPresent(false, at: .now) }
        }
        tracker.finish()
        role.stop()
        controller.shutdown()
    }

    /// Takes over from the previous recorder: continue its saved clock and record from now on.
    private func startRecording() {
        dwell = Self.loadDwell()?.clamped(to: .now) ?? HeightDwell()
        tracker.clearStaleLiveMarker()
        // recoverAfterRelaunch runs before setPresent so a SIGKILL gap restarts the clock
        // even when awaySince was never written.
        updateDwell {
            $0.recoverAfterRelaunch(at: .now)
            $0.setPresent(presence.isPresent, at: .now)
        }
        observeHeight()
        tracker.setPresent(presence.isPresent, at: .now)
        tracker.setHeight(controller.liveHeight?.inches)
    }

    // MARK: Menu

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self

        // The status line stays enabled (disabled items draw grey and read as broken); with no
        // action, clicking it just closes the menu. The Today line opens the history chart.
        menu.addItem(statusLineItem)
        menu.addItem(roleItem)
        todayItem.image = NSImage(systemSymbolName: "chart.bar.xaxis", accessibilityDescription: "Show history")
        menu.addItem(todayItem)
        menu.addItem(.separator())

        for number in 1...4 {
            let preset = NSMenuItem(title: "Preset \(number)", action: #selector(goToPreset(_:)), keyEquivalent: "\(number)")
            preset.tag = number
            menu.addItem(preset)
        }
        menu.addItem(.separator())
        menu.addItem(action("Nudge Up", #selector(nudgeUp), key: "k", symbol: "arrow.up"))
        menu.addItem(action("Nudge Down", #selector(nudgeDown), key: "j", symbol: "arrow.down"))
        menu.addItem(action("Stop", #selector(stop), key: ".", symbol: "stop.fill"))
        menu.addItem(.separator())
        openAtLoginItem.action = #selector(toggleOpenAtLogin)
        timeAtHeightItem.action = #selector(toggleTimeAtHeight)
        externalDisplayItem.action = #selector(toggleExternalDisplay)
        externalDisplayItem.toolTip = """
            Stop recording sitting and standing time while no external display is connected. \
            Locking the screen, sleep, and 5 minutes without keyboard or mouse input still stop it too. \
            A monitor that is asleep or mirroring counts as connected.
            """
        goalItem.submenu = makeGoalMenu()
        menu.addItem(goalItem)
        menu.addItem(timeAtHeightItem)
        menu.addItem(externalDisplayItem)
        menu.addItem(openAtLoginItem)
        // A development build would point the login item at a bundle that every rebuild replaces.
        openAtLoginItem.isHidden = AppVariant.isDevelopmentBuild
        menu.addItem(.separator())
        // build-app.sh writes the release version into Info.plist; `swift run` has none.
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
            let versionItem = NSMenuItem(title: "Version \(version)", action: nil, keyEquivalent: "")
            versionItem.isEnabled = false
            menu.addItem(versionItem)
        }
        updateItem.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)
        updateItem.isHidden = true
        menu.addItem(updateItem)
        menu.addItem(NSMenuItem(title: "Quit Uplift Connect", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        for item in menu.items where item.action != nil && item.action != #selector(NSApplication.terminate(_:)) {
            item.target = self
        }
        return menu
    }

    /// None, the presets, Custom…, and the reminder switch.
    private func makeGoalMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        noGoalItem.action = #selector(chooseGoalPreset(_:))
        menu.addItem(noGoalItem)
        for preset in StandingGoal.presets {
            let item = NSMenuItem(
                title: "\(preset.name) (\(preset.goal.summary))", action: #selector(chooseGoalPreset(_:)), keyEquivalent: ""
            )
            item.representedObject = preset.id
            item.toolTip = preset.detail
            menu.addItem(item)
        }
        customGoalItem.action = #selector(showGoalSettings)
        menu.addItem(customGoalItem)
        menu.addItem(.separator())
        reminderItem.action = #selector(toggleReminders)
        reminderItem.isHidden = !notificationsAvailable
        menu.addItem(reminderItem)
        for item in menu.items where item.action != nil {
            item.target = self
        }
        return menu
    }

    private func action(_ title: String, _ selector: Selector, key: String, symbol: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return item
    }

    func menuWillOpen(_ menu: NSMenu) {
        controller.ensureConnected()
        shownStatusMessage = statusMessage
        openAtLoginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        timeAtHeightItem.state = showTimeAtHeight ? .on : .off
        externalDisplayItem.state = requireExternalDisplay ? .on : .off
        do {
            goal = try tracker.standingGoal()
        } catch {
            log.error("Reading the standing goal failed: \(error, privacy: .public)")
        }
        updateGoalMenu()
        todayItem.title = todayTitle()
        refresh()
    }

    func menuDidClose(_ menu: NSMenu) {
        if statusMessage == shownStatusMessage { statusMessage = nil }
        shownStatusMessage = nil
    }

    private func todayTitle() -> String {
        do {
            let totals = try tracker.todayTotals()
            let sitting = UsageTotals.durationString(totals.sitting)
            let standing = goal?.progress(totals) ?? "Standing \(UsageTotals.durationString(totals.standing))"
            let total = UsageTotals.durationString(totals.sitting + totals.standing)
            return "Today: Sitting \(sitting) · \(standing) · Total Time at Desk \(total)"
        } catch {
            return "Today: unavailable (\(error))"
        }
    }

    /// Checks the current goal's item and describes the reminder.
    private func updateGoalMenu() {
        let presetIDs = Set(StandingGoal.presets.map(\.id))
        noGoalItem.state = goal == nil ? .on : .off
        for item in goalItem.submenu?.items ?? [] {
            guard let id = item.representedObject as? String else { continue }
            item.state = goal?.preset == id ? .on : .off
        }
        let isCustom = goal.map { $0.preset.map { !presetIDs.contains($0) } ?? true } ?? false
        customGoalItem.state = isCustom ? .on : .off
        customGoalItem.title = isCustom ? "Custom (\(goal?.summary ?? ""))…" : "Custom…"
        goalItem.title = goal.map { "Standing Goal: \($0.name)" } ?? "Standing Goal"
        if let limit = goal?.sittingLimit {
            reminderItem.title = "Remind Me to Stand Up After \(Int((limit / 60).rounded())) min Sitting"
            reminderItem.isEnabled = true
        } else {
            reminderItem.title = "Remind Me to Stand Up (needs a sitting limit)"
            reminderItem.isEnabled = false
        }
        reminderItem.state = remindersOn ? .on : .off
    }

    @objc private func chooseGoalPreset(_ sender: NSMenuItem) {
        let id = sender.representedObject as? String
        saveGoal(StandingGoal.presets.first { $0.id == id }?.goal)
    }

    @objc private func showGoalSettings() {
        goalWindow?.close()
        let view = GoalSettingsView(
            current: goal,
            save: { [weak self] goal in
                // On failure the window stays open, so the user can try again.
                if self?.saveGoal(goal) == true { self?.goalWindow?.close() }
            },
            cancel: { [weak self] in self?.goalWindow?.close() }
        )
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "Custom Standing Goal"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        goalWindow = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// Returns whether the goal was saved; on failure the status line says why.
    @discardableResult
    private func saveGoal(_ goal: StandingGoal?) -> Bool {
        defer { refresh() }
        do {
            try tracker.setStandingGoal(goal)
            self.goal = goal
            // A save that worked replaces an earlier failure; other messages stay.
            if statusMessage?.hasPrefix(Self.goalSaveFailure) == true { statusMessage = nil }
            return true
        } catch {
            statusMessage = "\(Self.goalSaveFailure): \(error)"
            return false
        }
    }

    private static let goalSaveFailure = "Couldn't save the goal"

    @objc private func toggleReminders() {
        remindersOn.toggle()
        guard remindersOn else { return }
        Task {
            let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
            if !granted {
                statusMessage = "Reminders need permission in System Settings › Notifications › Uplift Connect"
                refresh()
            }
        }
    }

    /// The sitting stretch (its start) that is past the goal's limit while reminders apply, with the limit.
    private func dueStretch(at now: Date) -> (stretch: Date, limit: TimeInterval)? {
        guard role.isRecorder, remindersOn, notificationsAvailable, presence.isPresent,
              let limit = goal?.sittingLimit, let stretch = dwell.sittingSince,
              now.timeIntervalSince(stretch) >= limit
        else { return nil }
        return (stretch, limit)
    }

    /// Sends one notification per sitting stretch that passes the goal's limit while the user is
    /// at the Mac. Only the recorder sends it, so two running copies don't both remind.
    private func checkSittingReminder() {
        guard let (stretch, _) = dueStretch(at: .now), stretch != remindedStretch, !isPending(stretch, at: .now)
        else { return }
        pendingStretch = stretch
        Task {
            // Not sent: the stretch stays unreminded, so a later check reminds once permission is given.
            defer { if pendingStretch == stretch { pendingStretch = nil } }
            let center = UNUserNotificationCenter.current()
            let status = await center.notificationSettings().authorizationStatus
            // Reminders, the goal, presence, or the recorder role can change during the lookup,
            // so the notification uses what holds now.
            let now = Date.now
            guard let (current, limit) = dueStretch(at: now), current == stretch else { return }
            switch status {
            case .authorized, .provisional:
                let content = UNMutableNotificationContent()
                content.title = "Time to stand up"
                content.body = "You've been sitting for \(HeightDwell.compactString(now.timeIntervalSince(stretch))). "
                    + "Your goal is to sit at most \(Int((limit / 60).rounded())) min at a stretch."
                content.sound = .default
                do {
                    try await center.add(UNNotificationRequest(identifier: "sitting-limit", content: content, trigger: nil))
                    remindedStretch = stretch
                } catch {
                    log.error("Sending the sitting reminder failed: \(error, privacy: .public)")
                }
            default:
                break
            }
        }
    }

    @objc private func goToPreset(_ sender: NSMenuItem) {
        guard let opcode = Opcode.preset(sender.tag) else { return }
        controller.perform(opcode)
    }

    @objc private func nudgeUp() { controller.perform(.up) }
    @objc private func nudgeDown() { controller.perform(.down) }
    @objc private func stop() { controller.perform(.stop) }

    @objc private func showHistory() {
        let tracker = tracker
        let view = HistoryView(
            loadDays: { start, end in try tracker.dailyUsage(from: start, through: end) },
            loadHours: { day in try tracker.hourlyUsage(on: day) },
            loadTimeline: { start, end in try tracker.timeline(from: start, through: end) },
            loadGoal: { try tracker.standingGoal() }
        )
        let window = historyWindow ?? {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 720, height: 480),
                styleMask: [.titled, .closable, .resizable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            window.title = "Desk History"
            window.isReleasedWhenClosed = false
            window.center()
            historyWindow = window
            return window
        }()
        // A fresh view on every open reloads the data.
        window.contentViewController = NSHostingController(rootView: view)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func toggleOpenAtLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
                statusMessage = nil
            } else {
                try service.register()
                statusMessage = service.status == .requiresApproval
                    ? "Open at Login needs approval in System Settings › General › Login Items"
                    : nil
            }
        } catch {
            statusMessage = "Open at Login failed: \(error.localizedDescription)"
        }
        refresh()
    }

    @objc private func installUpdate() {
        guard let version = updater.available else { return }
        guard updater.canInstallInPlace else {
            // install.sh would add a second copy in Applications rather than replace this one.
            if let page = updater.releasePage { NSWorkspace.shared.open(page) }
            return
        }
        let alert = NSAlert()
        alert.messageText = "Update Uplift Connect to version \(version)?"
        alert.informativeText = """
            Uplift Connect will quit, install the update, and reopen. \
            macOS then asks for Bluetooth access again. \
            To update the uplift commands too, run install.sh from the README instead.
            """
        alert.addButton(withTitle: "Update")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        updater.install()
        // Quit now so this menu cannot keep showing the old version while the installer runs.
        // install.sh reopens the app. If the installer never started, stay up and show the error.
        if updater.installing != nil {
            NSApp.terminate(nil)
        }
    }

    @objc private func toggleTimeAtHeight() {
        showTimeAtHeight.toggle()
        refresh()
    }

    @objc private func toggleExternalDisplay() {
        requireExternalDisplay.toggle()
        presence.refresh()
    }

    /// Restarts the time at height when the desk reports a new height (or a different desk
    /// connects). Every reported height counts, whether or not anyone is at the Mac.
    private func observeHeight() {
        guard let height = controller.liveHeight?.inches else { return }
        updateDwell { $0.observe(heightIn: height, deskID: controller.deskID, at: .now) }
    }

    /// Applies `change` to the time at height and saves the result, so a relaunch can resume it.
    private func updateDwell(_ change: (inout HeightDwell) -> Void) {
        let before = dwell
        change(&dwell)
        dwell.touch(at: .now)
        if dwell != before, let data = try? JSONEncoder().encode(dwell) {
            AppVariant.defaults.set(data, forKey: Self.dwellKey)
        }
    }

    // MARK: Display

    private func refresh() {
        if !role.isRecorder {
            dwell = Self.loadDwell()?.clamped(to: .now) ?? HeightDwell()
        }
        statusLineItem.title = statusMessage ?? controller.statusLine
        roleItem.title = roleLine ?? ""
        roleItem.isHidden = roleLine == nil
        if let installing = updater.installing {
            updateItem.title = "Updating to Version \(installing)…"
            updateItem.isEnabled = false
        } else if let available = updater.available {
            updateItem.title = updater.canInstallInPlace
                ? "Update to Version \(available)…"
                : "Download Version \(available)…"
            updateItem.isEnabled = true
        }
        updateItem.isHidden = updater.installing == nil && updater.available == nil
        guard let button = statusItem?.button else { return }
        let badge = AppVariant.isDevelopmentBuild ? "DEV " : ""
        if let height = controller.height {
            button.image = nil
            button.title = badge + height.displayString + timeAtHeightSuffix()
        } else {
            let image = NSImage(systemSymbolName: "arrow.up.and.down", accessibilityDescription: "Desk height unknown")
            image?.isTemplate = true
            button.image = image
            button.imagePosition = .imageTrailing
            button.title = badge
        }
        button.toolTip = controller.statusLine
    }

    private var roleLine: String? {
        if tracker.openError != nil {
            return AppVariant.isDevelopmentBuild
                ? "Development build — usage database unavailable"
                : "Usage database unavailable"
        }
        return switch (AppVariant.isDevelopmentBuild, role.isRecorder) {
        case (true, true): "Development build — recording usage"
        case (true, false): "Development build — another copy records usage"
        case (false, true): nil
        case (false, false): "Another copy records usage"
        }
    }

    /// ` · 1h 05m` when the option is on and the time is known.
    private func timeAtHeightSuffix() -> String {
        guard showTimeAtHeight, let duration = dwell.duration(at: .now) else { return "" }
        return " · " + HeightDwell.compactString(duration)
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    /// Shows the reminder while the app is active too (the history window is open).
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
