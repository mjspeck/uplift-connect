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
# CI skips the job when this commit's screenshot inputs, docs/ included, are unchanged from
# the base branch or from a commit where it passed: the committed screenshots already match.
# It also skips it when the job deciding that fails, which proves nothing.
IFS='|' read -r changes screenshots < <(gh run view "$run" --json jobs --jq '
    [(.jobs | map(select(.name == "Detect changed paths")) | .[0].conclusion // ""),
        (.jobs | map(select(.name == "README screenshots")) | .[0].conclusion // "")] | join("|")')
if [ "$screenshots" = skipped ]; then
    if [ "$changes" != success ]; then
        echo "CI run $run skipped the README screenshots job because Detect changed paths didn't succeed; re-run CI." >&2
        exit 1
    fi
    echo "CI run $run skipped the README screenshots job: docs/ already matches CI's render." >&2
    exit 0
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
