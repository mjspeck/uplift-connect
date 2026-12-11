import AppIntents
import AppKit

@main
@MainActor
enum UpliftMenuBarApp {
    static func main() {
        let app = NSApplication.shared
        let controller = DeskController()
        // The Siri and Shortcuts intents (DeskIntents.swift) reach the desk through this connection.
        AppDependencyManager.shared.add(dependency: controller)
        let delegate = AppDelegate(controller: controller)
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
