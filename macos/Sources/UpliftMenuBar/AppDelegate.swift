import AppKit
import ServiceManagement
import SwiftUI
import UpliftProtocol
import UpliftTracking

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let controller = DeskController()
    private let presence = PresenceMonitor()
    private let tracker = UsageTracker()
    private var statusItem: NSStatusItem?
    private let statusLineItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let todayItem = NSMenuItem(title: "", action: #selector(showHistory), keyEquivalent: "")
    private var historyWindow: NSWindow?
    private let openAtLoginItem = NSMenuItem(title: "Open at Login", action: nil, keyEquivalent: "")
    /// Result of the last Open at Login change, shown in the status line until the menu has shown it.
    private var loginItemMessage: String?
    private var shownLoginItemMessage: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.menu = makeMenu()
        statusItem = item
        controller.onChange = { [weak self] in
            guard let self else { return }
            self.refresh()
            self.tracker.setHeight(self.controller.liveHeight?.inches)
        }
        presence.onChange = { [weak self] isPresent, time in
            self?.tracker.setPresent(isPresent, at: time)
        }
        presence.start()
        controller.start()
        refresh()
    }

    func applicationWillTerminate(_ notification: Notification) {
        tracker.finish()
        controller.shutdown()
    }

    // MARK: Menu

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self

        // The status line stays enabled (disabled items draw grey and read as broken); with no
        // action, clicking it just closes the menu. The Today line opens the history chart.
        menu.addItem(statusLineItem)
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
        menu.addItem(openAtLoginItem)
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
            return "Today: Sitting \(sitting) · Standing \(standing)"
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
        let view = HistoryView { start, end in try tracker.dailyUsage(from: start, through: end) }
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

    // MARK: Display

    private func refresh() {
        statusLineItem.title = loginItemMessage ?? controller.statusLine
        guard let button = statusItem?.button else { return }
        if let height = controller.height {
            button.image = nil
            button.title = height.displayString
        } else {
            let image = NSImage(systemSymbolName: "arrow.up.and.down", accessibilityDescription: "Desk height unknown")
            image?.isTemplate = true
            button.image = image
            button.title = ""
        }
        button.toolTip = controller.statusLine
    }
}
