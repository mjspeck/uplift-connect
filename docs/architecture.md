# Architecture

uplift-connect has two programs that talk to the desk: the macOS menu-bar app (`macos/`), which stays connected and records sitting and standing time, and the Python package (`src/uplift_connect/`), which provides the CLI, the MCP server, and usage reports. Decisions behind this design are recorded in [`docs/adr/`](adr/).

## The desk link and the usage log

macOS keeps one Bluetooth LE connection per Mac to the desk's adapter and shares it with every app. The adapter stops advertising while anything is connected, so clients that start after the menu-bar app find the desk among the system's connected peripherals (`retrieveConnectedPeripherals` in Swift, `BleakAdapter.get_connected_devices` in Python) instead of by scanning. Sharing works between apps, not between two processes of one app: a second process with the same bundle identifier connects and subscribes but receives no notifications, so it never learns the height. That is why the development build has its own bundle identifier.

```mermaid
flowchart LR
    desk["Uplift desk<br/>BLE adapter (service FE60)"]
    link["macOS Bluetooth<br/>one shared connection"]
    installed["Menu-bar app<br/>installed (com.mattspeck.uplift-connect)"]
    dev["Menu-bar app<br/>development build (….uplift-connect.dev)"]
    py["Python CLI / MCP server"]
    db[("desk.db<br/>SQLite, WAL")]

    desk <--> link
    link <--> installed
    link <--> dev
    link <--> py
    installed -- "writes segments (while recorder)" --> db
    dev -. "writes segments only while recorder" .-> db
    py -- "reads for reports" --> db
```

The installed app, a development build, and every CLI command can read the height and move the desk at the same time. Only writing the usage log has a single owner, the recorder (see [The installed app and a development build](#the-installed-app-and-a-development-build)).

## Inside the menu-bar app

```mermaid
flowchart TB
    subgraph app["UpliftMenuBar: one running copy"]
        dc["DeskController<br/>BLE connection, height, commands"]
        pm["PresenceMonitor<br/>lock, sleep, idle"]
        role["TrackingRole<br/>is this copy the recorder?"]
        ad["AppDelegate"]
        ut["UsageTracker<br/>SegmentWriter + UsageStore"]
        dwell["HeightDwell<br/>time at height"]
        ui["Status item and menu"]
        hv["HistoryView<br/>(UpliftHistory)"]
        dc -- height --> ad
        pm -- "present / away" --> ad
        role -- "start / stop recording" --> ad
        ad -- "if recorder" --> ut
        ad -- "if recorder" --> dwell
        ad --> ui
        ad -- "usage from UsageTracker" --> hv
    end
    ut --> db[("desk.db")]
    dwell --> defaults[("UserDefaults<br/>heightDwell")]
    role -. flock .-> lock[("tracking.lock")]
```

| Type              | Module           | Role                                                                                                             |
| ----------------- | ---------------- | ---------------------------------------------------------------------------------------------------------------- |
| `DeskController`  | `UpliftMenuBar`  | Connects at launch, reconnects after drops and sleep, parses notifications with `UpliftProtocol`, sends commands |
| `PresenceMonitor` | `UpliftMenuBar`  | Reports whether the user is at the Mac: screen unlocked, awake, input within 5 minutes                           |
| `AppVariant`      | `UpliftMenuBar`  | Tells the installed app from a development build and picks the shared `UserDefaults` domain                      |
| `TrackingRole`    | `UpliftMenuBar`  | Elects the one copy that records usage                                                                           |
| `UsageTracker`    | `UpliftMenuBar`  | Feeds presence and height into `SegmentWriter` and writes on a background queue, with a 60-second heartbeat      |
| `SegmentWriter`   | `UpliftTracking` | Pure state machine: a segment is open exactly while the user is present and the height is known                  |
| `UsageStore`      | `UpliftTracking` | The `segments` table in `~/Library/Application Support/uplift-connect/desk.db`, shared with the Python readers   |
| `HeightDwell`     | `UpliftTracking` | Time at the current height, saved to `UserDefaults` so a relaunch or another copy continues it                   |
| `HistoryView`     | `UpliftHistory`  | The history window's charts and totals; `RenderScreenshots` draws the README screenshot with it                  |

## The installed app and a development build

`build-app.sh` builds two variants of the app:

| Variant           | Bundle                                                              | Bundle identifier                  |
| ----------------- | ------------------------------------------------------------------- | ---------------------------------- |
| Installed app     | `~/Applications/Uplift Connect.app`, installed by `app.sh install`  | `com.mattspeck.uplift-connect`     |
| Development build | `macos/build/Uplift Connect Dev.app`, built by `build-app.sh --dev` | `com.mattspeck.uplift-connect.dev` |

The installed app runs all day; a development build runs next to it. Distinct bundle identifiers make macOS treat them as two apps, so both receive the desk's notifications, each has its own Bluetooth permission, and LaunchServices launches and quits each one separately. `AppVariant` tells them apart, and anything that isn't the installed variant, including `swift run`, counts as a development build.

They share data: the development build reads and writes the installed app's `UserDefaults` domain (`AppVariant.defaults`), and both use `desk.db`.

| Resource                                            | Both variants | The recorder only                   |
| --------------------------------------------------- | ------------- | ----------------------------------- |
| Bluetooth link, height, desk commands               | ✓             |                                     |
| Menu-bar icon (the development build's shows `DEV`) | ✓             |                                     |
| Settings: Show Time at Height, the remembered desk  | ✓             |                                     |
| Reading `desk.db` (Today line, history window)      | ✓             |                                     |
| Writing usage segments to `desk.db`                 |               | ✓                                   |
| Changing and saving the time at height              |               | ✓ (the other shows the saved clock) |

**Open at Login** appears only in the installed app, so a development build never becomes a login item.

### Electing the recorder

The recorder holds an exclusive `flock` on `tracking.lock`, next to `desk.db`. Each running copy runs `TrackingRole`, which checks every 2 seconds:

```mermaid
stateDiagram-v2
    [*] --> Waiting
    Waiting --> Recording: lock acquired<br/>(a development build tries only while the installed app isn't running)
    Recording --> Waiting: development build sees the installed app running<br/>closes its open segment, then unlocks
    Recording --> [*]: Quit: closes its segment, unlocks
    Recording --> [*]: killed: the kernel unlocks
    Waiting --> [*]: Quit or killed
```

A copy that becomes the recorder loads the saved time-at-height clock and starts a segment from the current presence and height. The recorder saves a heartbeat (`aliveAt`) in the clock every 30 seconds, so a new recorder can tell a recorder that was killed from one that just handed over: a heartbeat at least 15 minutes old, with no absence recorded, counts as a break and restarts the clock ([ADR 0003](adr/0003-dwell-heartbeat-restarts-after-kill.md)). The installed app comes first: it never gives up the lock while it runs, and a development build hands it over when the installed app starts.

Because the kernel releases a `flock` when its process exits, handover doesn't depend on the old recorder exiting cleanly. That matters for development builds launched by coding agents, which can be killed with `SIGKILL` when the agent's session ends.

```mermaid
sequenceDiagram
    participant I as Installed app
    participant L as tracking.lock
    participant D as Development build

    I->>L: lock at launch
    Note over I: records usage
    D->>L: try lock every 2 s: busy
    Note over D: DEV icon, controls the desk, doesn't record
    Note over I: quit or killed
    Note over L: kernel releases the lock
    D->>L: next try: acquired
    Note over D: continues the saved clock, records usage
    Note over I: relaunched (login, app.sh install)
    D->>D: sees the installed app, closes its segment
    D->>L: unlock
    I->>L: next try: acquired
    Note over I: records usage
```

### Gaps and limits

- A handover leaves up to two polling intervals (about 4 seconds) unrecorded.
- A recorder killed without quitting can't close its segment: the row keeps the end time of its last heartbeat, so up to a minute before the kill is lost.
- A copy that doesn't record reads the time-at-height clock from `UserDefaults`, so its display can lag the recorder's.
- A clock saved by a build without the heartbeat is continued as saved, even if that build was killed long before. Such a build doesn't refresh the heartbeat either: if it records for 15 minutes or more after a killed recorder without saving the clock, the next recorder restarts the stretch. Rebuild development builds that predate the heartbeat.
- Two copies of one variant (for example the development builds of two worktrees) don't both receive notifications: a copy launched while another copy of its variant runs shows no height, even after the other quits. Run one development build at a time.
- A copy that can't open `desk.db` never takes the recorder lock. Restart it after the database is usable again; it does not retry the open on its own.
- An installed app built before this lock (or a rollback to one) writes usage without checking `tracking.lock`. Install this version before running `app.sh dev`, and stop the development build before rolling the installed app back.

## Day-to-day commands

```sh
macos/scripts/app.sh install   # build, then replace and relaunch ~/Applications/Uplift Connect.app
macos/scripts/app.sh dev       # rebuild and relaunch the development build next to it
macos/scripts/app.sh stop      # quit the development build
```

Each command quits only the variant it replaces, with a normal Quit. Don't quit by name (`osascript -e 'quit app "Uplift Connect"'`) or with `pkill UpliftMenuBar`: both variants run the `UpliftMenuBar` executable.
