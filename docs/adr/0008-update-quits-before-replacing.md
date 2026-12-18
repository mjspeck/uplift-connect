# 0008. A menu update quits the app before install.sh replaces the bundle

**Status:** Accepted, 2026-12-18

## Context

[ADR 0007](0007-update-through-install-script.md) has the menu update run `install.sh`, and has that script quit the running app by matching each `UpliftMenuBar` process to the bundle path. On 2026-12-18 a menu update to 1.14.1 downloaded and installed the new bundle, but the log never recorded a quit. The 1.14.0 process kept running and kept showing the old version and the update button. `install.sh` then opened a second copy. The update looked like it had done nothing.

## Decision

After the user confirms, the app starts `install.sh` with `UPLIFT_QUIT_PID` set to its own pid and then quits. `install.sh` treats that pid as the copy to stop, waits until it has exited, and refuses to replace the bundle or open the app while that pid is still alive. Path matching with `ps`, and `lsof` as a fallback, still quits other copies of the same bundle for a terminal install.

## Alternatives

- **Keep relying on `lsof` alone.** That is the check that missed the running app.
- **Leave the app running until `install.sh` kills it.** A missed quit leaves the old menu on screen, which is the failure this record exists to prevent.
- **Ask the user to quit first.** The menu update is supposed to do that.

## Consequences

- The menu disappears as soon as the update starts, which is the signal that the update is underway.
- A quit during the download loses at most the usage since the last heartbeat, same as the previous `SIGTERM`.
- If the app does not exit, the update fails and leaves the installed bundle in place.
