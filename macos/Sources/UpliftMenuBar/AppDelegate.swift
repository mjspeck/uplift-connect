import AppKit
import ServiceManagement
import SwiftUI
import UpliftHistory
import UpliftProtocol
import UpliftTracking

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
    /// Result of the last Open at Login change, shown in the status line until the menu has shown it.
    private var loginItemMessage: String?
    private var shownLoginItemMessage: String?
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
        presence.requiresExternalDisplay = { [weak self] in self?.requireExternalDisplay ?? false }
        presence.start()
        controller.start()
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
        menu.addItem(NSMenuItem(title: "Quit Uplift Connect", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        for item in menu.items where item.action != nil && item.action != #selector(NSApplication.terminate(_:)) {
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
        shownLoginItemMessage = loginItemMessage
        openAtLoginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        timeAtHeightItem.state = showTimeAtHeight ? .on : .off
        externalDisplayItem.state = requireExternalDisplay ? .on : .off
        todayItem.title = todayTitle()
        refresh()
    }

    func menuDidClose(_ menu: NSMenu) {
        if loginItemMessage == shownLoginItemMessage { loginItemMessage = nil }
        shownLoginItemMessage = nil
    }

    private func todayTitle() -> String {
        do {
            let totals = try tracker.todayTotals()
            let sitting = UsageTotals.durationString(totals.sitting)
            let standing = UsageTotals.durationString(totals.standing)
            let total = UsageTotals.durationString(totals.sitting + totals.standing)
            return "Today: Sitting \(sitting) · Standing \(standing) · Total Time at Desk \(total)"
        } catch {
            return "Today: unavailable (\(error))"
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
            loadTimeline: { start, end in try tracker.timeline(from: start, through: end) }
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
                loginItemMessage = nil
            } else {
                try service.register()
                loginItemMessage = service.status == .requiresApproval
                    ? "Open at Login needs approval in System Settings › General › Login Items"
                    : nil
            }
        } catch {
            loginItemMessage = "Open at Login failed: \(error.localizedDescription)"
        }
        refresh()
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
        statusLineItem.title = loginItemMessage ?? controller.statusLine
        roleItem.title = roleLine ?? ""
        roleItem.isHidden = roleLine == nil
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
