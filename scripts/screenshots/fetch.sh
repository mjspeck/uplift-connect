#!/usr/bin/env bash
# Downloads the README screenshots that CI rendered for the current branch's latest commit
# into docs/, ready to commit. CI renders the committed copies, because macOS versions draw
# controls and fonts differently: a render from your Mac would not match CI's.
# Usage: scripts/screenshots/fetch.sh   (needs the GitHub CLI, logged in)
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
head=$(git -C "$root" rev-parse HEAD)
run=$(gh run list --workflow CI --commit "$head" --limit 1 --json databaseId --jq '.[0].databaseId')
if [ -z "$run" ]; then
    echo "No CI run for ${head:0:7} yet; push the branch and wait for the README screenshots job." >&2
    exit 1
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
if ! gh run download "$run" --name screenshots --dir "$work"; then
    echo "CI run $run has no screenshots artifact yet; wait for its README screenshots job." >&2
    exit 1
fi
# Replace both images or neither, so docs/ never mixes a new render with an old one.
for name in history-window.png history-tui.png; do
    if ! [ -s "$work/$name" ]; then
        echo "CI run $run's screenshots artifact has no $name; docs/ is unchanged. Check its README screenshots job." >&2
        exit 1
    fi
done
cp "$work"/history-window.png "$work"/history-tui.png "$root/docs/"
echo "Copied CI run $run's screenshots into docs/."
