## What and why

<!-- What does this change, and why? Link the issue it closes, e.g. "Closes #12". -->

## How I tested it

<!-- Commands you ran, and anything you checked by hand. Say whether you tested on a real desk. -->

## Checklist

- [ ] The title and commits follow [Conventional Commits](https://www.conventionalcommits.org/). The commits' types, not the title, decide the release, so each type matches what that commit does to users.
- [ ] `uv run pytest`, `uv run pre-commit run --all-files`, and `(cd macos && swift test)` pass, as far as this change touches them.
- [ ] Tests and docs are updated in the same commits as the change.
- [ ] Protocol changes are made in both Python and Swift.
- [ ] UI changes include CI's re-rendered README screenshots (`scripts/screenshots/fetch.sh`).
- [ ] Nothing in automated tests talks to Bluetooth or moves the desk.
