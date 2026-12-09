#!/usr/bin/env bash
# Renders the README screenshots from fixed sample data (macOS only):
#   history-window.png  the menu-bar history window (macos/Sources/RenderScreenshots)
#   history-tui.png     `uplift history` (scripts/screenshots/tui.py)
# Usage: scripts/screenshots/render.sh [output dir, default docs/]
# CI's README screenshots job runs this and compares the result with docs/. Commit CI's
# renders (scripts/screenshots/fetch.sh), not your own: other macOS versions draw controls
# differently, so a local render is a preview.
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
out=${1:-$root/docs}
mkdir -p "$out"
out=$(cd "$out" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# The sample data is in local time; pin the zone so every machine draws the same days.
export TZ=America/Los_Angeles

# Both images are rendered into $work first and moved into $out only when both exist, so a
# failed render never leaves $out with one new image and one old one.
swift run --package-path "$root/macos" -q RenderScreenshots "$work/history-window.png"

uv run --project "$root" --no-sync python "$root/scripts/screenshots/tui.py" "$work/history-tui.svg"
# Quick Look renders the SVG into a 1400x1400 square with the terminal centred vertically;
# the crop keeps the 1400x856 terminal.
qlmanage -t -s 1400 -o "$work" "$work/history-tui.svg" > /dev/null
sips -c 856 1400 --cropOffset 272 0 "$work/history-tui.svg.png" --out "$work/history-tui.png" > /dev/null

mv "$work/history-window.png" "$work/history-tui.png" "$out/"
echo "Rendered $out/history-window.png and $out/history-tui.png"
