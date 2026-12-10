#!/usr/bin/env bash
# Runs the menu-bar app's two variants: the installed app in ~/Applications, which you use every
# day, and the development build, macos/build/Uplift Connect Dev.app. They have different bundle
# identifiers and run side by side; the installed app records usage while it runs (see
# docs/architecture.md).
#
#   app.sh dev       quit the development build if it runs, rebuild it, and launch it
#   app.sh stop      quit the development build
#   app.sh install   build, then replace and relaunch the installed app
#
# Each command quits only the variant it replaces, with a normal Quit, so it closes its open
# usage segment first.
set -euo pipefail

cd "$(dirname "$0")/.."

installed_id=com.mattspeck.uplift-connect
installed_app="$HOME/Applications/Uplift Connect.app"
dev_id=$installed_id.dev
dev_app="build/Uplift Connect Dev.app"

# Quits every running app with bundle identifier $1 and waits for each to exit.
quit_app() {
    local pids pid
    pids=$(osascript -l JavaScript -e '
        function run(argv) {
            ObjC.import("AppKit");
            const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier(argv[0]);
            const pids = [];
            for (let i = 0; i < apps.count; i++) {
                const app = apps.objectAtIndex(i);
                if (app.terminate) pids.push(app.processIdentifier);
            }
            return pids.join(" ");
        }' "$1")
    for pid in $pids; do
        for _ in {1..50}; do
            kill -0 "$pid" 2>/dev/null || continue 2
            sleep 0.2
        done
        echo "$1 (pid $pid) didn't quit within 10 seconds" >&2
        exit 1
    done
}

case ${1:-} in
dev)
    quit_app "$dev_id"
    scripts/build-app.sh --dev
    open "$dev_app"
    ;;
stop)
    quit_app "$dev_id"
    ;;
install)
    scripts/build-app.sh
    quit_app "$installed_id"
    mkdir -p "$(dirname "$installed_app")"
    # Stage the new bundle, then swap: if the final move fails, put the old one back.
    staging="${installed_app}.new"
    rm -rf "$staging"
    # Move rather than copy, so no second installed-variant bundle stays behind in macos/build.
    mv "build/Uplift Connect.app" "$staging"
    if [[ -e "$installed_app" ]]; then
        backup="${installed_app}.old"
        rm -rf "$backup"
        mv "$installed_app" "$backup"
        if mv "$staging" "$installed_app"; then
            rm -rf "$backup"
        else
            mv "$backup" "$installed_app" || true
            echo "Install failed; restored previous app at $installed_app" >&2
            exit 1
        fi
    else
        mv "$staging" "$installed_app"
    fi
    open "$installed_app"
    echo "Installed $installed_app"
    ;;
*)
    sed -n '2,12s/^# \{0,1\}//p' "$0" >&2
    exit 2
    ;;
esac
