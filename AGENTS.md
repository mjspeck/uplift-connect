# Agent instructions for uplift-connect

uplift-connect controls an Uplift standing desk over Bluetooth LE and tracks sitting and standing time. It is an unofficial project, not affiliated with UPLIFT Desk.

| Path                  | What                                                                                                                            | Stack                                           |
| --------------------- | ------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------- |
| `src/uplift_connect/` | Python package: `protocol.py` (wire format), `desk.py` (API), `usage.py` (reports), `cli.py`, `history_tui.py`, `mcp_server.py` | Python 3.13+, uv, bleak, Textual, MCP           |
| `macos/`              | Menu-bar app: `UpliftProtocol`, `UpliftTracking` (SQLite height log), `UpliftHistory` (history window), `UpliftMenuBar`         | Swift 6, SwiftPM, AppKit/SwiftUI, CoreBluetooth |
| `tests/`              | Python tests                                                                                                                    | pytest                                          |
| `docs/`               | `architecture.md` (how the pieces fit), `adr/` (architecture decision records)                                                  | Markdown, Mermaid                               |

The README's "Bluetooth protocol" section is the reference for frames, opcodes, and units. Python and Swift each implement it; change both together. `docs/architecture.md` describes the system as it is: update it in the same commit as a change that makes it wrong. Record architecture decisions in `docs/adr/` as described in `docs/adr/0001-record-architecture-decisions.md`.

## Rules that always apply

- **Never move the desk without the human's go-ahead in the current conversation.** A person may be sitting at it. Reading the height, scanning, and subscribing to notifications are fine; movement commands (`01`, `02`, presets, `1B`) and `uplift up/down/preset/height` are not. Before a movement test, tell the human what will move and how far, and have them stand by the keypad, which stops the desk.
- Tests never touch Bluetooth. Test the protocol parser and the usage math with captured bytes and temp SQLite files.
- Heights on the wire are tenths of the desk's display unit. Everything here assumes the desk displays inches; set to centimeters, heights and usage reports are wrong. Preset values (`25`–`28` notifications) are raw motor counts, not heights.
- The adapter stops advertising while anything is connected. The menu-bar app stays connected; other clients on the same Mac reach the desk through `BleakAdapter.get_connected_devices`. Keep that path working.
- Python: `uv run …`; add dependencies with `uv add`. Swift: `swift build` / `swift test` from `macos/`. Build and run the app with `macos/scripts/app.sh` (`dev`, `stop`, `install`); run `macos/scripts/create-signing-identity.sh` once per Mac so macOS keeps the Bluetooth permission across builds.
- **The installed app (`com.mattspeck.uplift-connect`, in `~/Applications` or `/Applications`) is the human's.** Don't quit, kill, or relaunch it, and don't run `app.sh install`, unless the human asks. When you do run `app.sh install`, ask the human to quit the app from its menu and reopen it from Spotlight or Finder: an app your shell launched can be killed when your session ends. Test with `app.sh dev`, which runs the development build (`com.mattspeck.uplift-connect.dev`) next to it; the installed app keeps recording usage, and the development build may be killed with your session. Run one development build at a time, across worktrees too: a second one gets no height. Never quit the app by name (`osascript -e 'quit app "Uplift Connect"'`) or with `pkill`/`killall`, which can hit the installed app.
- The README screenshots (`docs/history-window.png`, `docs/history-tui.png`) are rendered from fixed sample data by CI's `README screenshots` job, which fails when the committed ones are out of date. After changing the history window or `uplift history`, push, run `scripts/screenshots/fetch.sh` to copy CI's renders into `docs/`, and fold them into the change's commit: `git commit --fixup=<sha> docs/`, then `GIT_SEQUENCE_EDITOR=: git rebase -i --autosquash origin/main` and `git push --force-with-lease`. Never push the `fixup!` commit itself; the `Conventional Commits` check rejects its subject. `scripts/screenshots/render.sh` renders a local preview; don't commit it, since other macOS versions draw differently.
- Keep pinned versions in step: the ruff pin in `pyproject.toml` with the ruff-pre-commit `rev`, and the gitleaks `rev` in `.pre-commit-config.yaml` with the gitleaks image in `.github/workflows/security.yml`.

## Commits

- Write [Conventional Commits](https://www.conventionalcommits.org/) (`feat`, `fix`, `docs`, `style`, `refactor`, `perf`, `test`, `build`, `ci`, `chore`, `revert`). The `commit-msg` hook and the `Conventional Commits` check enforce it, for PR titles too.
- One logical change per commit: a fix, a refactor, a dependency bump, and a feature are four commits. Keep formatting in its own commit. Put the tests and docs a change needs in the same commit as the change.
- Install the hooks once per clone with `uv run pre-commit install`. Never bypass them with `--no-verify` unless the human asks.
- Never bump a version by hand. The package and the app take their version from the latest `vX.Y.Z` tag, and merging to `main` tags the next one from the Conventional Commits since the last tag: a breaking change (`type!:` or a `BREAKING CHANGE:` footer) is major, `feat` minor, `fix` patch, and any other type none (`release.yml`). So the commit type decides the release: pick it for what the change does to users.

## Pull requests

- `main` is protected: changes land through a pull request, and merging needs `CI result`, `CodeQL result`, `Conventional Commits`, `Secrets (gitleaks)`, and `Dependency review` to pass. Use a `type/description` branch name and merge with a merge commit.
- CI and CodeQL skip work a PR doesn't touch (Python, Swift, workflows). A new job in `ci.yml` goes in the `result` job's `needs` and, if it is path-specific, in the `changes` job's `inputs`, the loop that writes the filter's outputs, and the job's `outputs`; otherwise it can fail or skip without blocking the merge. A new CodeQL language goes in `codeql.yml`'s `all` list and its language selection, not in `needs`: languages are entries of the `analyze` matrix, which `result` already needs.
- On a PR from this repository, the slow CI jobs (`macOS app`, `README screenshots`) also skip when their inputs match a commit they already passed on, in the PR or on `main`; a fork's PR always runs them. The `changes` job hashes each job's `inputs` pathspecs into a cache key, and the job saves a marker under that key when it passes. A file a job reads that isn't in its `inputs` can change without rerunning it, so keep the lists complete.
- Before merging, read every CodeRabbit comment. Fix the valid ones and reply to each with the fix or the reason it doesn't apply. Merge only when the checks on the final commit pass and CodeRabbit has approved it; `.coderabbit.yaml` has it approve once its findings are resolved.
- Fix a failing check instead of skipping it. Don't weaken lint rules, the coverage floor, or a test to get a check to pass unless the human asks.
