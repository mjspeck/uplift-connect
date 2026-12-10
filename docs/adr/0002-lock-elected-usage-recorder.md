# 0002. The installed app and a development build run side by side; a file lock elects the one that records usage

**Status:** Accepted, 2026-12-09

## Context

The menu-bar app's installed copy runs all day and records sitting and standing time. Developing the app means running a second copy, a development build, often launched by a coding agent. On 2026-12-09 an agent session that had launched the app exited and killed it with `SIGKILL`; the app stayed down, and tracking stopped, until someone noticed.

Every copy writes to `~/Library/Application Support/uplift-connect/desk.db` and saves the time-at-height clock in `UserDefaults`. Two copies that both write the usage log count the same time twice, and two copies that both save the clock overwrite each other.

macOS shares the desk's Bluetooth connection between apps: the Python CLI reads the height while the menu-bar app is connected. The first version of this design gave both copies the same bundle identifier and told them apart by location. In testing, a copy launched while another copy with the same bundle identifier ran connected and subscribed but never received a notification, so it showed "height unknown", and it stayed that way after the other copy quit.

The handover must survive a copy that is killed without warning, and a development build must not put real history at risk while the installed app runs.

## Decision

`build-app.sh` builds two variants. The installed app, `com.mattspeck.uplift-connect`, is installed to `~/Applications` by `app.sh install`. The development build, `com.mattspeck.uplift-connect.dev`, is built at `macos/build/Uplift Connect Dev.app` by `build-app.sh --dev`. Both variants connect, show a menu-bar icon (marked `DEV` in the development build), and accept desk commands. The development build reads and writes the installed app's `UserDefaults` domain, so settings and the clock carry over.

Only the recorder writes usage segments and saves the time-at-height clock. The recorder is the copy holding an exclusive `flock` on `tracking.lock`, next to `desk.db`; `TrackingRole` checks every 2 seconds. The installed app takes the lock whenever it is free and keeps it until it exits. A development build takes the lock only while the installed app isn't running, and when the installed app starts, it closes its open segment and releases the lock. A copy that becomes the recorder continues the clock the previous recorder saved.

The development build hides **Open at Login**. `macos/scripts/app.sh` launches and quits each variant by its bundle identifier.

## Alternatives

- **One bundle identifier, told apart by location.** Built first and dropped: the second copy gets no Bluetooth notifications (see Context). It also made `open` and quitting by name ambiguous.
- **One active copy.** The newest copy owns everything; older copies hide their icon, disconnect, and wait for it to exit. It gives one icon, but the two copies can't be compared side by side.
- **A background agent that owns Bluetooth and tracking.** A helper registered with `SMAppService.agent` would serve app copies over XPC. It is the cleanest split but a large refactor, and changing tracking or Bluetooth code would mean restarting the agent, which brings the original problem back for that code.
- **The development build records instead.** It exercises development tracking code against real history, but a bug in a development build can damage the log the user relies on.
- **A separate database for development builds.** It keeps real history safe, but a development build would show empty history and never take over recording when the installed app is down.

## Consequences

- A recorder that is killed loses at most the minute since its last heartbeat; its segment keeps the end time of that heartbeat. A handover leaves up to about 4 seconds unrecorded.
- macOS asks for Bluetooth access once for the development build, separately from the installed app.
- A copy that doesn't record reads the clock from `UserDefaults`, so its display can lag the recorder's.
- Two copies of one variant still can't share the desk, so only one development build runs at a time.
