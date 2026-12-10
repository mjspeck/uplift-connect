# Contributing to uplift-connect

Thanks for helping. uplift-connect is an unofficial project, not affiliated with UPLIFT Desk. Bug reports, desk-compatibility reports, and pull requests are all welcome.

## Before you start

- **Bugs and ideas:** open an [issue](https://github.com/mjspeck/uplift-connect/issues/new/choose) first, so we can agree on the change before you write it. Small fixes (typos, an obvious bug) can go straight to a pull request.
- **Security problems:** don't open a public issue. Follow [SECURITY.md](SECURITY.md).
- **Your desk isn't detected or behaves differently:** use the desk compatibility issue form, and include the adapter name it advertises (`uplift scan`, or a Bluetooth scanner app such as LightBlue if `uplift scan` finds nothing; write `unknown` if neither shows it) and the desk's display unit.

## Safety: the desk moves

The desk can move with someone sitting at it. Reading the height, scanning, and subscribing to notifications are harmless; movement commands and `uplift up`/`down`/`preset`/`height` are not. When you test movement, stand by the keypad (pressing any button stops the desk). Automated tests never touch Bluetooth: test the protocol parser and the usage math with captured bytes and temporary SQLite files.

## Set up

You need macOS for the menu-bar app and Bluetooth. The Python tests run on macOS or Linux (on Windows, use WSL: they call `time.tzset`, which is Unix-only).
Install [uv](https://docs.astral.sh/uv/) for the Python commands, and Xcode 26 or later for `swift test` and the app (`macos/Package.swift` needs Swift tools 6.2). See [Requirements](README.md#requirements).

```sh
uv sync && uv run pre-commit install   # dependencies, plus the lint, format, type, and commit-message hooks
uv run pytest                          # Python tests
uv run pre-commit run --all-files      # every check CI's lint job runs
(cd macos && swift test)               # Swift tests
```

To run your build of the menu-bar app next to the installed one, run `macos/scripts/create-signing-identity.sh` once (so macOS keeps the Bluetooth permission across rebuilds), then `macos/scripts/app.sh dev`. The README's [Running a development build](README.md#running-a-development-build) explains how the two copies share the desk.

[`docs/architecture.md`](docs/architecture.md) describes how the pieces fit together, and [`docs/adr/`](docs/adr/) records why.

## Making a change

- **Protocol changes:** the README's "Bluetooth protocol" section is the reference. Python (`src/uplift_connect/protocol.py`) and Swift (`macos/Sources/UpliftProtocol`) each implement it; change both together.
- **Architecture:** keep `docs/architecture.md` accurate in the same pull request, and add an [ADR](docs/adr/0001-record-architecture-decisions.md) for a decision worth recording.
- **UI changes:** the README screenshots are rendered by CI from fixed sample data, and CI fails when the committed ones are out of date. After changing the history window or `uplift history`, push and open your pull request (CI runs on pull requests, not on pushes to other branches), wait for its `README screenshots` job, then run (with the [GitHub CLI](https://cli.github.com/) installed and signed in through `gh auth login`) `scripts/screenshots/fetch.sh` to copy CI's renders into `docs/`, and commit them with the change. From a fork, run it as `GH_REPO=mjspeck/uplift-connect scripts/screenshots/fetch.sh`, since your pull request's CI runs in this repository.
- **Tests:** add or update tests for any behavior you change. Don't weaken lint rules, the coverage floor, or a test to get a check to pass.

## Commits

Commits and pull request titles follow [Conventional Commits](https://www.conventionalcommits.org/), with a type and, optionally, a scope from the `conventional-pre-commit` hook in [`.pre-commit-config.yaml`](.pre-commit-config.yaml): its arguments list the types, and its `--scopes` the scopes, with a comment saying what each scope covers. The `commit-msg` hook and CI check this.

- One logical change per commit: a fix, a refactor, and a dependency bump are three commits. Keep formatting in its own commit.
- Put the tests and docs a change needs in the same commit as the change.
- Don't bump the version. Releases are cut automatically when changes merge to `main`, and the commit type decides the bump: a breaking change (`type!:` or a `BREAKING CHANGE:` footer) is major, `feat` minor, `fix` patch, and the rest none. Pick the type for what the change does to users.

## Pull requests

- Branch from `main` with a `type/description` name, such as `fix/reconnect-after-sleep`.
- Fill in the pull request template. Say how you tested it, including on a real desk if your change touches Bluetooth or tracking.
- Merging needs the CI, CodeQL, Conventional Commits, secret-scanning, and dependency-review checks to pass. CodeRabbit reviews every pull request: fix what's valid, and reply to each comment with the fix or why it doesn't apply.
- Pull requests merge with a merge commit, so keep your commits tidy: squash `fixup!` commits before review rather than pushing them.

## License

By contributing, you agree that your contributions are licensed under the [MIT License](LICENSE).
