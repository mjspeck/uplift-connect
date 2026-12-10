import Foundation

/// Which variant of the app is running. `build-app.sh` builds the installed variant; with `--dev`
/// it builds a development variant with its own bundle identifier. A second process with the same
/// bundle identifier gets no notifications from the desk, so only distinct identifiers let both
/// variants show the height at once (see docs/adr/0002-lock-elected-usage-recorder.md).
@MainActor
enum AppVariant {
    static let installedBundleID = "com.mattspeck.uplift-connect"

    /// Anything but the installed variant, including `swift run`.
    static let isDevelopmentBuild = Bundle.main.bundleIdentifier != installedBundleID

    /// Settings shared by every variant: the installed variant's defaults domain, so the time at
    /// height, the remembered desk, and the menu options carry over between variants.
    static let defaults: UserDefaults = isDevelopmentBuild ? UserDefaults(suiteName: installedBundleID)! : .standard
}
