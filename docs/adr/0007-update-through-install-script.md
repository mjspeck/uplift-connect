# 0007. The app updates itself by running install.sh for the latest release

**Status:** Superseded by 0008, 2026-12-18

## Context

The installed app only learns of a new release if the user reruns `install.sh`. The user asked for a menu button that updates the app when it is behind the latest release. An update replaces the bundle the app runs from, so the app must quit before the swap, and something outside it must finish the job and reopen it. `install.sh` already does that swap: it updates the copy in `~/Applications` or `/Applications` in place, keeps a backup until the new bundle lands, serializes installs with a lock, and removes a duplicate copy in the other Applications folder.

## Decision

The installed variant's `AppUpdater` asks GitHub for the latest release at launch and every 6 hours, with a `HEAD` request to `github.com/mjspeck/uplift-connect/releases/latest`, which redirects to `releases/tag/vX.Y.Z`. That is the lookup `install.sh` makes. It is not subject to the REST API's rate limit. When that version is above the app's `CFBundleShortVersionString`, the menu shows **Update to Version X.Y.Z…**.

After the user confirms, the app downloads `install.sh` from `main` and runs it with `UPLIFT_VERSION=X.Y.Z` and `UPLIFT_NO_CLI=1`. It spawns `/bin/sh` with `posix_spawn` in a new session (`POSIX_SPAWN_SETSID`), with stdin from `/dev/null`, output to `~/Library/Logs/uplift-connect/update.log`, and no other inherited file descriptors (`POSIX_SPAWN_CLOEXEC_DEFAULT`). The script outlives the app it quits. It holds neither `tracking.lock` nor `desk.db`, so the new app can take the recorder lock at once. If the script fails, the wrapper reopens the app's bundle. If the app is still running when the script exits with an error, its status line points to the log.

A development build doesn't check: it comes from a checkout, and `app.sh` updates it. An installed copy outside both Applications folders shows **Download Version X.Y.Z…**, which opens the release page, because `install.sh` would add a second copy instead of replacing it.

## Alternatives

- **Download and swap the bundle in Swift.** It duplicates `install.sh`'s staging, backup, lock, and duplicate-copy handling, which would then need to be kept in step. A helper process would still have to replace the bundle after the app quits.
- **Sparkle.** It needs an appcast feed, EdDSA signing keys in the release workflow, and a framework that the SwiftPM-built bundle would have to embed and sign. Release builds are signed ad hoc, so its code-signing checks add nothing.
- **The GitHub REST API (`/releases/latest`).** It returns the same tag. Unauthenticated callers share 60 requests an hour per IP address.
- **Update the CLI too.** The app runs with launchd's minimal `PATH`, so `install.sh` wouldn't find `uv`, and it would install uv and the commands for users who chose `UPLIFT_NO_CLI=1`.
- **Show only a link to the release.** The user asked for a button that updates the app.

## Consequences

- An update needs no tool beyond the ones `install.sh` already requires.
- The app runs the `install.sh` on `main` at the time of the update. A change to its options (`UPLIFT_VERSION`, `UPLIFT_NO_CLI`) or its in-place behavior changes the button too.
- `install.sh` quits the running app with `SIGTERM`, so up to a minute of usage since the last heartbeat is lost, as with a manual rerun.
- Release builds are signed ad hoc, so macOS asks for Bluetooth access again after each update. An installed app built from source becomes the release build, which has no Team ID, so its Shortcuts action stops working until it is rebuilt.
- The `uplift` and `uplift-mcp` commands keep their version until `install.sh` is rerun from a terminal.
