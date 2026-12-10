#!/usr/bin/env bash
# Renders the README's app icons from macos/Resources/AppIcon.icon with ictool, Icon Composer's
# command-line tool (in Xcode 26 or later): docs/app-icon-light.png and docs/app-icon-dark.png,
# 256x256 pixels, shown at 128 points. Run it after editing the icon (open
# macos/Resources/AppIcon.icon in Icon Composer) and commit the PNGs with the change.
set -euo pipefail

cd "$(dirname "$0")/.."

ictool="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"
[[ -x $ictool ]] || { echo "ictool not found at $ictool; install Xcode 26 or later" >&2; exit 1; }

for pair in Default:light Dark:dark; do
    rendition=${pair%%:*}
    out="../docs/app-icon-${pair#*:}.png"
    rm -f "$out"
    "$ictool" Resources/AppIcon.icon --export-image --output-file "$out" --platform macOS \
        --rendition "$rendition" --width 256 --height 256 --scale 1 > /dev/null
    # ictool exits 0 even when it can't render, so check for the file.
    [[ -s $out ]] || { echo "ictool did not render the $rendition icon" >&2; exit 1; }
done
echo "Rendered docs/app-icon-light.png and docs/app-icon-dark.png"
