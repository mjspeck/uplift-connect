# 0008. A menu update stays visible until install.sh quits the app

**Status:** Accepted, 2026-12-18

## Context

[ADR 0007](0007-update-through-install-script.md) has the menu update run `install.sh`, and has that script quit the running app by matching each `UpliftMenuBar` process to the bundle path. On 2026-12-18 a menu update to 1.14.1 downloaded and installed the new bundle, but the log never recorded a quit. The 1.14.0 process kept running. When the installer exited, the menu dropped the in-progress state and offered the update again, so the update looked like it had done nothing. `install.sh` had also opened a second copy.

## Decision

After the user confirms, the app starts `install.sh` with `UPLIFT_QUIT_PID` set to its own pid and stays running. The menu's status line and the update item both read **Updating to Version X.Y.Z…** until `install.sh` quits the app. `install.sh` treats that pid as the copy to stop, and refuses to replace the bundle or open the app while any copy of that install is still alive. A copy matches when `ps` or `lsof` shows the live binary or the backup binary left by an earlier replace. If the installer exits while this app is still running, the status line says the update did not restart the app.

## Alternatives

- **Quit the app as soon as the update starts.** The menu disappears, so there is no in-progress indication.
- **Keep relying on `lsof` alone.** That check can miss the running app, and a clean installer exit then hides the failure.
- **Ask the user to quit first.** The menu update is supposed to do that.

## Consequences

- Opening the menu during an update shows that the update is underway.
- `install.sh` still quits the app with `SIGTERM`, which loses at most the usage since the last heartbeat.
- If the app does not exit, the update fails and leaves the installed bundle in place.
