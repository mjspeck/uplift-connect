<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/app-icon-dark.png"><img src="docs/app-icon-light.png" alt="Uplift Connect app icon" width="128" height="128"></picture></p>

# Uplift Connect

[![CI](https://github.com/mjspeck/uplift-connect/actions/workflows/ci.yml/badge.svg)](https://github.com/mjspeck/uplift-connect/actions/workflows/ci.yml)
[![CodeQL](https://github.com/mjspeck/uplift-connect/actions/workflows/codeql.yml/badge.svg)](https://github.com/mjspeck/uplift-connect/actions/workflows/codeql.yml)
[![Security](https://github.com/mjspeck/uplift-connect/actions/workflows/security.yml/badge.svg)](https://github.com/mjspeck/uplift-connect/actions/workflows/security.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
[![Release](https://img.shields.io/github/v/release/mjspeck/uplift-connect)](https://github.com/mjspeck/uplift-connect/releases)
![Python 3.13](https://img.shields.io/badge/python-3.13-3776AB?logo=python&logoColor=white)
![Swift 6](https://img.shields.io/badge/swift-6-F05138?logo=swift&logoColor=white)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white)
![Bluetooth LE](https://img.shields.io/badge/Bluetooth-LE-0082FC?logo=bluetooth&logoColor=white)
![MCP server](https://img.shields.io/badge/MCP-server-7C3AED)
![uv](https://img.shields.io/badge/managed%20with-uv-DE5FE9?logo=uv&logoColor=white)
![Textual TUI](https://img.shields.io/badge/TUI-Textual-0C7A6E)

Control your **Uplift standing desk from your Mac** over its Bluetooth adapter, and **see how much of your day you spend sitting and standing**.

> [!IMPORTANT]
> **Unofficial.** uplift-connect is an independent project. It is not made, endorsed, or supported by UPLIFT Desk, and its author is not affiliated with UPLIFT Desk in any way. The Bluetooth protocol it uses was worked out by observing the desk, not from official documentation, so a firmware update could break it. For help with your desk, contact UPLIFT Desk; for help with this project, [open an issue](https://github.com/mjspeck/uplift-connect/issues).

- **Menu-bar app**: current height at a glance, one-click presets, a chart of your sitting/standing history, and a [standing goal](#standing-goals) with an optional reminder to stand up.
- **`uplift` CLI**: move the desk, read its height, and browse your history in an interactive terminal chart.
- **MCP server**: let an AI agent read the height, move the desk, and answer "how much did I stand this week?"
- **Python API**: `async with Desk.connect() as desk: await desk.move_to_height(41)`.

| Menu-bar history window                    | `uplift history` in the terminal     |
| ------------------------------------------ | ------------------------------------ |
| ![History window](docs/history-window.png) | ![History TUI](docs/history-tui.png) |

<sub>Screenshots use sample data.</sub>

## Requirements

- An Uplift desk with the **[Uplift Bluetooth adapter](https://www.upliftdesk.com/bluetooth-adapter-for-uplift-desk)** (it advertises as `BLE Device XXXXXX`; GATT service `FE60`)
- macOS 14 or later with Bluetooth on
- To build from source: [uv](https://docs.astral.sh/uv/) for the Python tools; Xcode 26 or later for the menu-bar app (its icon is compiled by Xcode's `actool`, which the Command Line Tools don't include)

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/mjspeck/uplift-connect/main/install.sh | sh
```

This installs the latest release: the menu-bar app and the `uplift` and `uplift-mcp` commands through [uv](https://docs.astral.sh/uv/), which it installs first if you don't have it. If `~/Applications/Uplift Connect.app` already exists, the installer updates that copy in place (even when `/Applications` is writable); otherwise it installs to `/Applications` when writable, or to `~/Applications`. Then it starts the app: click **Allow** when macOS asks for Bluetooth access, then turn on **Open at Login** in the app's menu. When a newer release is out, the app's menu offers **Update to Version…**. The menu then shows **Updating to Version…** until this script quits the app, installs that release, and reopens it. Run the script again yourself to update the commands too. Release builds are signed ad hoc, so macOS asks for Bluetooth access again after each update.

Options go before `sh`: `… | UPLIFT_VERSION=1.4.0 sh` installs that release, and `… | UPLIFT_NO_CLI=1 sh` installs only the app.

```sh
uplift scan        # find your desk
uplift status      # 27.5"
uplift preset 2    # go to keypad preset 2
```

Only the commands, without the menu-bar app:

```sh
uv tool install git+https://github.com/mjspeck/uplift-connect   # installs `uplift` and `uplift-mcp` into uv's tool bin directory
```

The commands work from any directory. If `uplift` is not found, run `uv tool update-shell`, then open a new terminal. Update a Git install with `uv tool upgrade uplift-connect`; if you installed with `install.sh`, run that script again to update the app and the commands.

## Build from source

```sh
git clone git@github.com:mjspeck/uplift-connect.git && cd uplift-connect
uv sync
uv tool install --editable .   # so `uplift` runs this checkout's code from any directory
```

Then build and install the menu-bar app in `~/Applications` so your sitting/standing time gets recorded. If a release install already lives in `/Applications`, remove or relocate that copy first so Launchpad and Spotlight don't open the older app:

```sh
rm -rf "/Applications/Uplift Connect.app"   # or move it aside
macos/scripts/create-signing-identity.sh   # once: local signing certificate, so macOS remembers Bluetooth access
macos/scripts/app.sh install
```

Click **Allow** when macOS asks for Bluetooth access, then turn on **Open at Login** in the app's menu.

## Menu-bar app

The status item shows the desk height (e.g. `41.4″`), and optionally how long you've been at that height in the current stretch (`41.4″ · 1h 05m`). Its menu has:

| Item                                                                    | What it does                                                                                                                                                                                                                                                 |
| ----------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Height · connection status                                              | Live height and Bluetooth state                                                                                                                                                                                                                              |
| Development build — …                                                   | Only in the development build, or a copy that doesn't record usage: which copy records (see [Running a development build](#running-a-development-build))                                                                                                     |
| **Today: Sitting 3h 12m · Standing 1h 05m · Total Time at Desk 4h 17m** | Click to open the history chart                                                                                                                                                                                                                              |
| Preset 1–4                                                              | Same as the keypad's memory buttons (shortcuts `1`–`4` while the menu is open)                                                                                                                                                                               |
| Nudge Up / Nudge Down                                                   | One ~1.3″ step (`k` / `j`)                                                                                                                                                                                                                                   |
| Stop                                                                    | Halt any movement (`.`)                                                                                                                                                                                                                                      |
| Standing Goal                                                           | Pick a [preset](#standing-goals) or **Custom…**; the Today line then shows progress (`Standing 1h 05m / 2h 00m · 26% / 25%`). **Remind Me to Stand Up** notifies you once a sitting stretch passes the goal's limit                                          |
| Show Time at Height                                                     | Add the time at the current height to the menu bar. It restarts when the desk moves or when you come back from a break of 15 minutes or more (screen locked, Mac asleep, idle, Quit, or the app being killed); it survives short relaunches                  |
| Pause Tracking Without External Display                                 | Count you as away while no external display is connected, so time on the laptop away from the desk isn't recorded. A monitor that is asleep or mirroring still counts as connected. Off by default; hover over it for a summary                              |
| Open at Login                                                           | Start the app when you log in, so tracking never misses a day. Not in the development build                                                                                                                                                                  |
| Version 1.2.3                                                           | The app's version (the release tag it was built from)                                                                                                                                                                                                        |
| Update to Version 1.3.0…                                                | Only when a newer release is out: the menu shows **Updating to Version…**, then `install.sh` quits the app, installs that release, and reopens it. The `uplift` commands keep their version; rerun `install.sh` to update them. Not in the development build |

The **history window** charts sitting vs standing time hour by hour for today, or per day for the last 7, 30, or 90 days, a year, or any custom date range, with sitting, standing, and total time at the desk, standing share, and average standing time per tracked day. Ranges longer than about three months are shown per week.

The bars stack standing time on top of sitting time. With a [standing goal](#standing-goals), the per-day chart draws the goal's daily standing time as a dashed line, marks each day that met the goal with ✓, and counts the days met.

Switch **Totals | Timeline** to see _when_ you sat and stood instead: one row per day on a 00:00–24:00 axis, with a blue block for each stretch of sitting, a green one for standing, and blank space while you were away. Hover over a block for its start, end, duration, and height. Spans across midnight continue on the next day's row, and daylight-saving days stay on the clock: a skipped hour stays blank, and a repeated hour is drawn twice over the same stretch. The timeline covers ranges of up to 31 days; longer ranges show totals, and days that met the goal have ✓ after their date. The window remembers the choice.

### Siri and Shortcuts

The app adds a **Move Desk to Preset** action to the Shortcuts app. Siri runs any shortcut by its name, so build one shortcut per preset and name each after what you'd say. For example, make a "Stand up" shortcut whose only action is **Move Desk to Preset** with preset 2, then say "Hey Siri, stand up". macOS doesn't support built-in Siri phrases for apps (App Shortcuts), so a phrase like "Move Uplift Connect to preset 2" doesn't work. If the app isn't running, the shortcut starts it and waits for the desk to connect. If the desk is out of range or Bluetooth is off, the shortcut fails and says why.

The action appears after the app's first launch. Only apps built by `macos/scripts/build-app.sh` have it, since that script writes the metadata Shortcuts reads. macOS runs it only when the app is signed with a certificate that carries an Apple Team ID. The release from `install.sh` is signed ad hoc, so Shortcuts reports that it "couldn't communicate with the app". To use the action, add an Apple Development certificate, then [build from source](#build-from-source); `build-app.sh` signs with the certificate when the keychain has one. A free Apple ID works: in Xcode › Settings › Accounts, sign in, select the team, then choose **Manage Certificates…** › **+** › **Apple Development**.

## Command line

```sh
uplift status               # current height
uplift preset 1             # keypad preset 1-4
uplift height 41            # move to 41", lands within ~0.3"
uplift up                   # one ~1.3" step (also: down)
uplift stop
uplift watch                # print every height change, including keypad moves
uplift history              # interactive sitting/standing chart
uplift report --days 7      # the same totals as a plain table, with a Goal column
uplift goal                 # the standing goal and today's progress
uplift goal presets         # the preset goals
uplift goal set balanced    # a preset; add --standing 3h, --share 40, or --sit-limit 45m to change a target
uplift goal clear
```

In `uplift history`, press `t` for today (hour by hour), `1`–`4` for 7 days / 30 days / 90 days / 1 year, `c` to type a custom `YYYY-MM-DD` range (Enter to apply, Esc to close), `v` to switch between totals and the timeline (up to 31 days, one row per day, one column per few minutes), `r` to refresh, and `q` to quit.

Global options go before the command, e.g. `uplift --timeout 5 status`. With more than one desk nearby, set `UPLIFT_DESK_ADDRESS` to the address `uplift scan` prints (on macOS this is a Bluetooth UUID, not a MAC address).

## AI agents (MCP)

Add the server to Claude Code (or any MCP client that runs stdio servers):

```sh
claude mcp add uplift-desk -- uplift-mcp                                          # installed with install.sh or uv tool install
claude mcp add uplift-desk -- uv --directory /path/to/uplift-connect run uplift-mcp  # from a source checkout without uv tool install
```

| Tool                  | Description                                                                                 |
| --------------------- | ------------------------------------------------------------------------------------------- |
| `get_desk_height`     | Current height in inches                                                                    |
| `move_desk_to_preset` | Go to preset 1–4                                                                            |
| `move_desk_to_height` | Go to a height between 20″ and 55″                                                          |
| `nudge_desk`          | One step up or down                                                                         |
| `get_desk_usage`      | Sitting and standing minutes per day for the last N days, and whether each day met the goal |
| `get_standing_goal`   | The standing goal and the presets                                                           |
| `set_standing_goal`   | Set the goal from a preset, custom targets, or both                                         |
| `clear_standing_goal` | Remove the goal                                                                             |

Movement tools wait until the desk stops and return the final height. The server tells agents to move the desk, or change the goal, only when you ask.

## Python API

Install the package into the project where you will import it:

```sh
uv add git+https://github.com/mjspeck/uplift-connect
```

```python
import asyncio
from uplift_connect import Desk

async def main():
    async with Desk.connect() as desk:          # finds the desk, reads its height
        print(desk.height)                      # 27.5
        await desk.go_to_preset(2)
        await desk.move_to_height(41.0)
        async for height in desk.heights():     # follow keypad moves
            print(height)

asyncio.run(main())
```

Usage data: `uplift_connect.usage.daily_usage(days=7)` and `usage_between(first, last)` return per-day `sitting` / `standing` durations; `timeline(first, last)` returns each day's spans, placed on the clock. `uplift_connect.goals.read_goal()` returns the standing goal, and its `met(sitting, standing)` judges a day.

## Standing goals

A standing goal sets up to three targets: **standing time** each day, **standing share** of the time tracked that day, and the **longest sitting stretch**. A day meets the goal when it reaches the standing time and the standing share. The sitting limit doesn't decide that; it drives the reminder. Days with no tracked time aren't judged, and today counts as "behind" until it meets the goal.

Set the goal from the menu bar's **Standing Goal** submenu, with `uplift goal set`, or through the MCP server. All three read and write the same goal, so a change in one shows in the others. Every day is judged against the current goal, so changing it re-judges your whole history.

Ergonomics guidance has no single agreed ratio. Researchers commonly point to a 1:1 to 1:3 stand-to-sit balance, changing position every 30 to 60 minutes. Changing position often matters more than standing for hours, which can cause low back pain, leg fatigue, and sore feet. The presets follow that guidance. When a preset sets a daily standing time, that time is its share of an 8-hour workday; **1:1 balanced** is share-only.

| Preset (`uplift goal set …`) | Standing a day | Standing share | Sit at most | Based on                                                                                                                                                                                                    |
| ---------------------------- | -------------- | -------------- | ----------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Getting started (`starter`)  | 1h 20m         | 17%            | 50 min      | Start with 10 to 20 minutes standing an hour and add a few minutes each week ([Uplift](https://www.upliftdesk.com/standing-desk-news-product-info-health-tips-uplift-desk-blog/sitting-to-standing-ratio/)) |
| 1:3 (`waterloo`)             | 2h 00m         | 25%            | 45 min      | 15 minutes standing per 45 sitting, 2 to 4 hours a workday ([University of Waterloo](https://uwaterloo.ca/news/how-long-should-you-stand-rather-sit-your-work-station))                                     |
| 20-8-2 (`cornell`)           | 2h 08m         | 27%            | 20 min      | Every 30 minutes: sit 20, stand 8, move 2 ([Upwise](https://upwiseposture.com/blog/posts/sit-stand-cycling-ratio.html), after Cornell ergonomics guidance)                                                  |
| Over 40 (`over-40`)          | 3h 12m         | 40%            | 36 min      | 24 minutes standing per 36 sitting, gentler than 1:1 over age 40 ([Luxor](https://www.luxorworkspaces.com/blog/ideal-sitting-and-standing-ratio/))                                                          |
| 1:1 balanced (`balanced`)    | —              | 50%            | 30 min      | Stand at least as much as you sit; no daily standing floor ([iMovR](https://www.imovr.com/pages/what-is-the-ideal-sit-stand-ratio))                                                                         |

For a custom goal, choose **Custom…** in the submenu, or give the targets to `uplift goal set`. For example, `uplift goal set --standing 2h --share 30 --sit-limit 1h` sets all three, and `uplift goal set waterloo --sit-limit 30m` starts from a preset and changes one target. Times are rounded to whole minutes and the share to tenths of a percent. A goal with only a sitting limit drives the reminder but doesn't judge days.

**Remind Me to Stand Up** sends a macOS notification once a sitting stretch passes the goal's limit, once per stretch, and only while you're at the Mac. The stretch runs from when you last sat down, through moves between sitting heights, and restarts after a break of 15 minutes or more. Reminders are off until you turn them on. Focus modes silence them like any other notification. Only the copy of the app that records usage sends them. A build run with `swift run` has no bundle identifier, so it can't send notifications and hides the item.

## How tracking works

The menu-bar app stays connected to the desk and records how long it spends at each height, **but only while you're at your Mac**: the screen is unlocked, the Mac is awake, and there's been keyboard or mouse input within the last 5 minutes. With **Pause Tracking Without External Display** on, an external display must also be connected. A desk left standing overnight doesn't count as standing.

A height of **34.5″ or more counts as standing**. Classification happens when a report is built, so `uplift report --threshold 38` re-sorts your whole history.

The log lives in `~/Library/Application Support/uplift-connect/desk.db` (SQLite, table `segments(start, end, height_in)`) and never leaves your Mac. The standing goal is the one row of its `standing_goal` table.

## Troubleshooting

| Symptom                                                     | Fix                                                                                                                                                                                                                                                                                                                                                                  |
| ----------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `could not find an Uplift desk`                             | Make sure the desk has power and is in Bluetooth range. If a phone (e.g. the Uplift app) is connected to the adapter, disconnect it: the adapter stops advertising while another device holds a connection.                                                                                                                                                          |
| The menu bar says Bluetooth access denied                   | System Settings › Privacy & Security › Bluetooth › enable **Uplift Connect**.                                                                                                                                                                                                                                                                                        |
| macOS asks for Bluetooth access again after every rebuild   | Run `macos/scripts/create-signing-identity.sh` once and rebuild. Without it the app is signed ad-hoc, and each build looks like a new app to macOS. Apps from `install.sh` are signed ad hoc too, so macOS asks once after each update.                                                                                                                              |
| Shortcuts or Siri says it couldn't communicate with the app | The app's signature has no Team ID; see [Siri and Shortcuts](#siri-and-shortcuts). If Xcode lists your Apple Development certificate but `security find-identity -v -p codesigning` finds no valid identity, the keychain lacks Apple's current intermediate: install [AppleWWDRCAG3.cer](https://www.apple.com/certificateauthority/AppleWWDRCAG3.cer) and rebuild. |
| The menu-bar icon is missing                                | macOS may have tucked it into the overflow (`«`) area of the menu bar.                                                                                                                                                                                                                                                                                               |
| Heights look wrong                                          | The desk must display inches; heights are read in the desk's display unit.                                                                                                                                                                                                                                                                                           |

## Development

```sh
uv sync && uv run pre-commit install   # hooks: lint, format, ty, and Conventional Commit messages
uv run pytest                          # Python tests
uv run pre-commit run --all-files      # every check CI's lint job runs
(cd macos && swift test)               # Swift tests
scripts/screenshots/render.sh          # preview the README screenshots (macOS)
macos/scripts/render-icon.sh           # re-render the README's app icons after editing macos/Resources/AppIcon.icon
```

The README screenshots are drawn by the real history window and `uplift history` from fixed sample data. CI's `README screenshots` job renders them on a pinned macOS runner, fails when the committed ones are out of date, and uploads its renders as the run's `screenshots` artifact. After a UI change, push, then run `scripts/screenshots/fetch.sh` to copy CI's renders into `docs/` and commit them. A local render is only a preview, because other macOS versions draw controls differently.

Commits and pull request titles follow [Conventional Commits](https://www.conventionalcommits.org/). Changes reach `main` through pull requests, and merging requires the CI, Conventional Commits, security, CodeQL, and dependency review checks to pass. See [CONTRIBUTING.md](CONTRIBUTING.md) to contribute and [SECURITY.md](SECURITY.md) to report a vulnerability.

[`docs/architecture.md`](docs/architecture.md) describes how the pieces fit together, and [`docs/adr/`](docs/adr/) records the decisions behind them.

### Running a development build

The development build of the menu-bar app, `macos/build/Uplift Connect Dev.app`, has its own bundle identifier (`com.mattspeck.uplift-connect.dev`), so it runs next to the installed app. Both connect to the desk and show an icon; the development build's reads `DEV`, and macOS asks once for its Bluetooth access. The installed app keeps recording usage while it runs, and the development build takes over only while the installed app isn't running, including after the installed app crashes or is killed. Run one development build at a time: a second one gets no height from the desk.

```sh
macos/scripts/app.sh dev       # rebuild and relaunch the development build
macos/scripts/app.sh stop      # quit the development build
macos/scripts/app.sh install   # build, then replace and relaunch the installed app
```

Each command quits only the variant it replaces. [ADR 0002](docs/adr/0002-lock-elected-usage-recorder.md) explains the design.

### Versions and releases

The Python package and the macOS app share one [semantic version](https://semver.org/), taken from the latest `vX.Y.Z` git tag. Nobody bumps it by hand: when commits merge to `main`, the release workflow works out the bump from the commits merged since the last tag:

| Commits since the last release                             | Bump  | Example         |
| ---------------------------------------------------------- | ----- | --------------- |
| A breaking change: `type!:` or a `BREAKING CHANGE:` footer | major | `1.4.2 → 2.0.0` |
| `feat`                                                     | minor | `1.4.2 → 1.5.0` |
| `fix`                                                      | patch | `1.4.2 → 1.4.3` |
| Only other types, such as `docs` or `chore`                | none  |                 |

The largest bump wins, so two `fix` commits and a `feat` make one minor release. The new version is tagged `vX.Y.Z` and published as a [GitHub release](https://github.com/mjspeck/uplift-connect/releases) with generated notes, the Python wheel and sdist, and the menu-bar app as `Uplift-Connect-X.Y.Z.zip` (universal, signed ad hoc), which `install.sh` downloads.

Between releases, a checkout reports the last release plus the commits since, e.g. `1.2.0.post1.dev3+g1a2b3c4`. To build from a source download without git history, set the version yourself: `SETUPTOOLS_SCM_PRETEND_VERSION=1.2.0 macos/scripts/build-app.sh` (the Python build honors the same variable).

| Path                  | Contents                                                                                                                        |
| --------------------- | ------------------------------------------------------------------------------------------------------------------------------- |
| `src/uplift_connect/` | Python package: `protocol.py` (wire format), `desk.py` (API), `usage.py` (reports), `cli.py`, `history_tui.py`, `mcp_server.py` |
| `macos/`              | SwiftPM package: `UpliftProtocol`, `UpliftTracking` (SQLite log), `UpliftHistory` (history window), `UpliftMenuBar` (the app)   |
| `docs/`               | [Architecture](docs/architecture.md) and [architecture decision records](docs/adr/)                                             |

<details>
<summary>Bluetooth protocol</summary>

Commands are written to characteristic `FE61`; notifications arrive on `FE62`. Frames are `F1 F1 | opcode | len | payload | checksum | 7E` (notifications start with `F2 F2`), with `checksum = (opcode + len + sum(payload)) & 0xFF`. Frame boundaries come from the length byte, because `7E` can also appear as a checksum.

| Opcode              | Direction    | Meaning                                                            |
| ------------------- | ------------ | ------------------------------------------------------------------ |
| `00`                | command      | wake (sent 3× before each action)                                  |
| `01` / `02`         | command      | move up / down: one ~1.3″ step, continuous if resent every 200 ms  |
| `05` `06` `27` `28` | command      | go to preset 1–4                                                   |
| `07`                | command      | sync: the desk replies with its presets and current height         |
| `2B`                | command      | stop (the desk coasts a further ~0.5–0.9″)                         |
| `01`                | notification | height: big-endian u16 in tenths of an inch, then one unknown byte |
| `25`–`28`           | notification | presets 1–4 as raw motor counts                                    |

While anything is connected the adapter stops advertising; other programs on the same Mac reach it through the existing connection.

</details>

## License

[MIT](LICENSE)

UPLIFT and UPLIFT Desk are trademarks of their respective owner. They are used here only to identify the desks this project works with, and their use does not imply any affiliation with or endorsement by the trademark owner.
