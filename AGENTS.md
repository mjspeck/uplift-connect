# Agent instructions for uplift-connect

uplift-connect controls an Uplift standing desk over Bluetooth LE and tracks sitting and standing time. It is an unofficial project, not affiliated with UPLIFT Desk.

| Path                  | What                                                                                                                            | Stack                                           |
| --------------------- | ------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------- |
| `src/uplift_connect/` | Python package: `protocol.py` (wire format), `desk.py` (API), `usage.py` (reports), `cli.py`, `history_tui.py`, `mcp_server.py` | Python 3.13+, uv, bleak, Textual, MCP           |
| `macos/`              | Menu-bar app: `UpliftProtocol`, `UpliftTracking` (SQLite height log), `UpliftMenuBar`                                           | Swift 6, SwiftPM, AppKit/SwiftUI, CoreBluetooth |
| `tests/`              | Python tests                                                                                                                    | pytest                                          |

The README's "Bluetooth protocol" section is the reference for frames, opcodes, and units. Python and Swift each implement it; change both together.

## Rules that always apply

- **Never move the desk without the human's go-ahead in the current conversation.** A person may be sitting at it. Reading the height, scanning, and subscribing to notifications are fine; movement commands (`01`, `02`, presets, `1B`) and `uplift up/down/preset/height` are not. Before a movement test, tell the human what will move and how far, and have them stand by the keypad, which stops the desk.
- Tests never touch Bluetooth. Test the protocol parser and the usage math with captured bytes and temp SQLite files.
- Heights on the wire are tenths of the desk's display unit. Everything here assumes the desk displays inches; set to centimeters, heights and usage reports are wrong. Preset values (`25`–`28` notifications) are raw motor counts, not heights.
- The adapter stops advertising while anything is connected. The menu-bar app stays connected; other clients on the same Mac reach the desk through `BleakAdapter.get_connected_devices`. Keep that path working.
- Python: `uv run …`; add dependencies with `uv add`. Swift: `swift build` / `swift test` from `macos/`. Build the app with `macos/scripts/build-app.sh`; run `macos/scripts/create-signing-identity.sh` once per Mac so macOS keeps the Bluetooth permission across builds.
- Keep pinned versions in step: the ruff pin in `pyproject.toml` with the ruff-pre-commit `rev`, and the gitleaks `rev` in `.pre-commit-config.yaml` with the gitleaks image in `.github/workflows/security.yml`.

## Commits

- Write [Conventional Commits](https://www.conventionalcommits.org/) (`feat`, `fix`, `docs`, `style`, `refactor`, `perf`, `test`, `build`, `ci`, `chore`, `revert`). The `commit-msg` hook and the `Conventional Commits` check enforce it, for PR titles too.
- One logical change per commit: a fix, a refactor, a dependency bump, and a feature are four commits. Keep formatting in its own commit. Put the tests and docs a change needs in the same commit as the change.
- Install the hooks once per clone with `uv run pre-commit install`. Never bypass them with `--no-verify` unless the human asks.
- Every PR bumps `version` in `pyproject.toml` (shared by the package and the app) by the largest bump its commits call for: a breaking change (`type!:` or a `BREAKING CHANGE:` footer) is major, `feat` minor, `fix` patch, and any other type none. Two `fix` commits and a `feat` make one minor bump. Set it with `uv version <x.y.z>`, commit `pyproject.toml` and `uv.lock` in their own commit, and don't bump in a PR whose commits need none. The `Version matches commits` check enforces this; merging a bump to `main` tags and releases it.

## Pull requests

- `main` is protected: changes land through a pull request, and merging needs `CI result`, `CodeQL result`, `Version matches commits`, `Conventional Commits`, `Secrets (gitleaks)`, and `Dependency review` to pass. Use a `type/description` branch name and merge with a merge commit.
- CI and CodeQL skip work a PR doesn't touch (Python, Swift, workflows). A new job in `ci.yml` goes in the `result` job's `needs` and, if it is path-specific, in the `changes` filter; otherwise it can fail without blocking the merge. A new CodeQL language goes in `codeql.yml`'s `all` list and its language selection, not in `needs`: languages are entries of the `analyze` matrix, which `result` already needs.
- Before merging, read every CodeRabbit comment. Fix the valid ones and reply to each with the fix or the reason it doesn't apply. Merge only when the checks on the final commit pass and CodeRabbit has approved it; `.coderabbit.yaml` has it approve once its findings are resolved.
- Fix a failing check instead of skipping it. Don't weaken lint rules, the coverage floor, or a test to get a check to pass unless the human asks.
