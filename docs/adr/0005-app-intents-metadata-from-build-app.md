# 0005. build-app.sh generates the App Intents metadata that Siri and Shortcuts read

**Status:** Accepted, 2026-12-10

## Context

The app gains a Shortcuts action that moves the desk to a keypad preset, written with App Intents. macOS doesn't support App Shortcuts, so Siri reaches the action only through a shortcut the user builds and runs by name. Shortcuts doesn't read intents from the binary: it reads `Contents/Resources/Metadata.appintents`, which Xcode's build of an app target generates with `appintentsmetadataprocessor` from constant values the Swift compiler extracts. The app is a SwiftPM executable that `build-app.sh` wraps in a bundle, and SwiftPM doesn't run that step. Without the metadata the intent compiles and links, and the system never sees it.

Running the action needs more than the metadata. `linkd`, the service that connects Shortcuts and Siri to an app, rejects an app whose signature has no Team ID ("Rejecting invalid client due to requiresValidatedBundle"), and Shortcuts then reports that it couldn't communicate with the app. The self-signed "Uplift Connect Local Signing" identity and ad-hoc signing carry no Team ID.

## Decision

`build-app.sh` builds with Swift Build (`swift build --build-system swiftbuild`), which writes the constant values for the App Intents protocols to `UpliftMenuBar-primary.swiftconstvalues` in the module's intermediates. The script then runs `xcrun appintentsmetadataprocessor` on that file and the module's source list, and copies the resulting `Metadata.appintents` into `Contents/Resources`. It fails when the constant values or the metadata are missing, so a toolchain change breaks the build instead of shipping an app without its action.

The intents live in the `UpliftMenuBar` target and reach the app's `DeskController` through `AppDependencyManager`.

`build-app.sh` signs with an Apple Development certificate when the keychain has a valid one, and falls back to the self-signed identity, then to ad-hoc signing. A free Apple ID can create that certificate in Xcode.

## Alternatives

- **An Xcode project for the app.** Xcode generates the metadata itself, but the repo would keep a second build definition next to `Package.swift`, and `build-app.sh`, CI, and the release would move to `xcodebuild`.
- **A URL scheme or AppleScript command, called from a shortcut the user writes.** Needs no metadata, but Shortcuts shows no typed action with a preset picker, and the shortcut can't report why a move failed.
- **Shortcuts' "Run Shell Script" action calling `uplift preset N`.** Works today, but needs the Python tools installed and gives Siri no feedback when the desk is unreachable.

## Consequences

- Every bundle `build-app.sh` builds lists the **Move Desk to Preset** action, including CI's and the release's. Only bundles signed with an Apple Development certificate can run it, so the ad-hoc release lists an action that fails until the release workflow signs with a Developer ID certificate, which needs a paid Apple Developer membership. `swift run` gives an app without the action.
- Switching a Mac's builds to the Apple Development certificate changes the app's signature, so macOS asks once more for Bluetooth access.
- The script depends on Swift Build's intermediates layout (`Intermediates.noindex/UpliftMenuBar.build/Release/UpliftMenuBar-p.build/Objects-normal/<arch>`) and on the processor's command-line options, which Apple doesn't document. A new Xcode can break either; the script then fails with the path or the processor's log.
