# 0004. The app icon is an Icon Composer document that build-app.sh compiles with actool

**Status:** Accepted, 2026-12-09

## Context

The menu-bar app had no icon, so Finder, Spotlight, Launchpad, and the Bluetooth permission prompt showed the generic one. The icon should follow the system appearance: macOS 26 and later draw light, dark, tinted, and clear app icons, but only from an Icon Composer document compiled into an asset catalog (`Assets.car`). A `.icns` file has one appearance.

Only `actool` from Xcode 26 or later compiles an Icon Composer document; the Command Line Tools don't include `actool` at all. The compiled `Assets.car` is about 1.8 MB, over the repository's 1000 KB `check-added-large-files` limit.

## Decision

The icon's source is the Icon Composer document `macos/Resources/AppIcon.icon`: SVG layers for the desk and the sitting and standing bars, with light and dark fills. `build-app.sh` compiles it on every build into `Contents/Resources/Assets.car`, which macOS 26 and later draw from, and a flat `AppIcon.icns` for macOS 14 and 15, and sets `CFBundleIconName` and `CFBundleIconFile`. It fails before building when `actool` 26 or later is missing.

The development build's icon is the same document with the group in `macos/Resources/DevBadge` (an orange corner ribbon reading `DEV`, in Fira Code Bold outlines) added in front by `plutil` at build time, so the design has one source.

`macos/scripts/render-icon.sh` renders the README's light and dark PNGs with `ictool`, Icon Composer's command-line tool.

## Alternatives

- **A light-only `.icns`, drawn by code or committed.** Works with any toolchain but gives up the dark icon.
- **Committed `.icns` files as a fallback for builds without Xcode 26.** A second copy of the icon that can drift from the document, and still light-only.
- **Committing `Assets.car`.** A build output, and over the size limit.
- **A separate committed document for the development build.** Duplicates the SVGs and drifts from the real icon.

## Consequences

- Building the app needs Xcode 26 or later. CI and the release workflow already select the latest stable Xcode.
- Editing the icon means opening `macos/Resources/AppIcon.icon` in Icon Composer, then running `render-icon.sh` and committing the README PNGs. CI doesn't compare them.
