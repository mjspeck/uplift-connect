#!/bin/sh
# Installs uplift-connect on a Mac: the Uplift Connect menu-bar app, and the `uplift` and
# `uplift-mcp` commands.
#
#   curl -fsSL https://raw.githubusercontent.com/mjspeck/uplift-connect/main/install.sh | sh
#
# Run it again to update. Options go in the environment of `sh`:
#
#   curl -fsSL .../install.sh | UPLIFT_VERSION=1.4.0 sh   install that release, not the latest
#   curl -fsSL .../install.sh | UPLIFT_NO_CLI=1 sh        only the app: no uv, no commands
#
# The menu-bar update also sets UPLIFT_QUIT_PID to the running app's pid.
#
# The app updates an existing install in place (preferring ~/Applications over /Applications).
# Otherwise it goes to /Applications when writable, else ~/Applications. The commands are
# installed with `uv tool install`, after installing uv if it's missing.
#
# Everything runs from main, called on the last line, so a partial download runs nothing.

set -eu

repo=mjspeck/uplift-connect
app_name="Uplift Connect.app"
executable=UpliftMenuBar
# Keep in step with `platforms: [.macOS(.vNN)]` in macos/Package.swift.
min_macos=14

say() { printf '%s\n' "$*"; }
die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}


# The executable path of pid $1, from ps. lsof is the fallback when ps prints nothing.
bin_of() {
    ps -p "$1" -ww -o command= 2>/dev/null | sed 's/^[[:space:]]*//'
}

# A replaced bundle is renamed to .Uplift Connect.app.bak. A process that survived that
# rename keeps running the backup binary, so its lsof path no longer matches the live app.
bak_bin() {
    dest=$1
    app=${dest%/Contents/MacOS/$executable}
    printf '%s/.%s.bak/Contents/MacOS/%s\n' "${app%/*}" "${app##*/}" "$executable"
}

path_is() {
    pid=$1
    want=$2
    cmd=$(bin_of "$pid")
    [ "$cmd" = "$want" ] && return 0
    lsof -a -p "$pid" -d txt -Fn 2>/dev/null |
        awk -v d="$want" '/^n\// { if (substr($0, 2) == d) found = 1 } END { exit !found }'
}

runs_bin() {
    pid=$1
    dest=$2
    path_is "$pid" "$dest" && return 0
    path_is "$pid" "$(bak_bin "$dest")"
}

# Quits every UpliftMenuBar process of the install at $1, including a copy still running
# the backup binary from an earlier update. Leaves other copies alone (source builds, the
# other Applications folder).
# UPLIFT_QUIT_PID, set by the menu-bar update, is that app's pid: quit it even if the
# path match misses, and do not continue while it is still running.
quit_bin() {
    dest=$1
    [ -e "$dest" ] || [ -e "$(bak_bin "$dest")" ] || return 0
    dest=$(realpath "$dest" 2>/dev/null || printf '%s\n' "$dest")
    bak=$(bak_bin "$dest")
    pids=
    if [ -n "${UPLIFT_QUIT_PID:-}" ] && kill -0 "$UPLIFT_QUIT_PID" 2>/dev/null; then
        cmd=$(bin_of "$UPLIFT_QUIT_PID")
        case $cmd in
            "$dest"|"$bak"|*/$executable) pids=$UPLIFT_QUIT_PID ;;
        esac
    fi
    for pid in $(pgrep -x "$executable" || true); do
        case " $pids " in
            *" $pid "*) continue ;;
        esac
        if runs_bin "$pid" "$dest"; then
            pids="${pids:+$pids }$pid"
        fi
    done
    [ -n "$pids" ] || return 0
    # A quit Apple event would close the tracking segment cleanly, but needs the user's
    # Automation consent; SIGTERM loses at most the minute since the last heartbeat.
    say "Quitting the running Uplift Connect..."
    # Intentional word-splitting of the PID list.
    # shellcheck disable=SC2086
    kill $pids 2>/dev/null || true
    waited=0
    while true; do
        still=
        for pid in $pids; do
            if kill -0 "$pid" 2>/dev/null; then
                still=1
                break
            fi
        done
        [ -z "$still" ] && break
        if [ "$waited" -ge 10 ]; then
            return 1
        fi
        sleep 1
        waited=$((waited + 1))
    done
}

latest_version() {
    # releases/latest redirects to releases/tag/vX.Y.Z. Unlike the API, it isn't rate-limited.
    latest_url=$(curl -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/$repo/releases/latest") ||
        die "could not reach GitHub to look up the latest release"
    latest_tag=${latest_url##*/}
    printf '%s\n' "${latest_tag#v}"
}

cleanup() {
    rm -rf "${tmp:-}"
    # Only the owner removes the lock.
    if [ -n "${lock_dir:-}" ] && [ -f "$lock_dir/pid" ] && [ "$(cat "$lock_dir/pid")" = "$$" ]; then
        rm -rf "$lock_dir"
    fi
}

install_app() {
    zip="Uplift-Connect-$version.zip"
    say "Downloading $zip..."
    curl -fL --progress-bar -o "$tmp/$zip" "https://github.com/$repo/releases/download/v$version/$zip" ||
        die "could not download $zip: v$version doesn't exist, or predates the prebuilt app"
    ditto -x -k "$tmp/$zip" "$tmp/app"
    [ -d "$tmp/app/$app_name" ] || die "$zip doesn't contain $app_name"

    # Prefer an existing install so we update it in place instead of creating a second
    # copy with the same bundle identifier in the other Applications folder. Only keep a
    # system install when /Applications is writable; otherwise fall back to ~/Applications.
    if [ -d "$HOME/Applications/$app_name" ]; then
        app_dir=$HOME/Applications
    elif [ -d "/Applications/$app_name" ] && [ -w /Applications ]; then
        app_dir=/Applications
    elif [ -w /Applications ]; then
        app_dir=/Applications
    else
        app_dir=$HOME/Applications
        mkdir -p "$app_dir"
    fi

    live_bin="$app_dir/$app_name/Contents/MacOS/$executable"
    quit_bin "$live_bin" ||
        die "Uplift Connect is still running at $app_dir/$app_name; quit it from its menu and run this again"
    # Replacing the bundle while any copy of this install still runs leaves the old menu
    # on screen and starts a second copy.
    for pid in $(pgrep -x "$executable" || true); do
        if runs_bin "$pid" "$live_bin"; then
            die "Uplift Connect (pid $pid) is still running; quit it from its menu and run this again"
        fi
    done
    if [ -n "${UPLIFT_QUIT_PID:-}" ] && kill -0 "$UPLIFT_QUIT_PID" 2>/dev/null; then
        die "Uplift Connect (pid $UPLIFT_QUIT_PID) is still running; quit it from its menu and run this again"
    fi

    # Stage next to the destination, move the old bundle aside, then put the new one in
    # place. The backup keeps a stable name so a later run can restore it if this one was
    # interrupted between the two renames. The EXIT trap puts it back if the new one never
    # lands; it stays until open succeeds.
    staged="$app_dir/.$app_name.new.$$"
    old="$app_dir/.$app_name.bak"
    if [ ! -e "$app_dir/$app_name" ] && [ -d "$old" ]; then
        say "Restoring the previous Uplift Connect left by an interrupted install..."
        mv "$old" "$app_dir/$app_name"
    fi
    rm -rf "$staged"
    mv "$tmp/app/$app_name" "$staged"
    restore_app() {
        if [ -d "$old" ] && [ ! -e "$app_dir/$app_name" ]; then
            # Keep $old if this fails so a later run can try again; still release tmp + lock.
            mv "$old" "$app_dir/$app_name" || true
        fi
        rm -rf "$staged"
        cleanup
    }
    trap restore_app EXIT
    if [ -e "$app_dir/$app_name" ]; then
        # A leftover root-owned .bak can block rm; park it so the swap can proceed.
        if [ -e "$old" ] && ! rm -rf "$old" 2>/dev/null; then
            kept=$app_dir/.$app_name.bak.old.$$
            mv "$old" "$kept" 2>/dev/null ||
                die "could not clear previous backup at $old (try: sudo rm -rf \"$old\")"
            say "warning: could not remove previous app backup; left it at $kept"
        fi
        mv "$app_dir/$app_name" "$old"
    fi
    mv "$staged" "$app_dir/$app_name"
    trap cleanup EXIT

    say "Installed $app_dir/$app_name"
    # -n: launch this path even if another same-bundle copy is already running.
    open -n "$app_dir/$app_name"
    # Renames can succeed against a root-owned bundle while rm fails; don't abort the CLI
    # step or leave a fixed .bak path that blocks the next run.
    if [ -e "$old" ] && ! rm -rf "$old" 2>/dev/null; then
        kept=$app_dir/.$app_name.bak.old.$$
        if mv "$old" "$kept" 2>/dev/null; then
            say "warning: could not remove previous app backup; left it at $kept"
        else
            say "warning: could not remove previous app backup at $old; continuing"
        fi
    fi

    # One installed-variant bundle only: remove a leftover copy in the other Applications
    # folder so Bluetooth and Open at Login are not split across two same-id apps.
    if [ "$app_dir" = /Applications ]; then
        other=$HOME/Applications
    else
        other=/Applications
    fi
    if [ -d "$other/$app_name" ]; then
        # ~/Applications may be a symlink to /Applications — same bundle, not a duplicate.
        dest_real=$(realpath "$app_dir/$app_name")
        other_real=$(realpath "$other/$app_name")
        if [ "$dest_real" = "$other_real" ]; then
            :
        # Best-effort: a stuck duplicate must not abort before the CLI step.
        elif ! quit_bin "$other/$app_name/Contents/MacOS/$executable"; then
            say "warning: could not quit $other/$app_name; left it in place and kept $app_dir/$app_name"
        elif rm -rf "${other:?}/$app_name" 2>/dev/null; then
            say "Removed the other copy at $other/$app_name"
        else
            say "warning: could not remove $other/$app_name; left it in place and kept $app_dir/$app_name"
        fi
    fi
}

install_cli() {
    if ! command -v uv >/dev/null 2>&1; then
        say "Installing uv (https://docs.astral.sh/uv/)..."
        curl -fsSL -o "$tmp/uv-install.sh" https://astral.sh/uv/install.sh ||
            die "could not download the uv installer"
        # Tell the bootstrap where to put uv so this shell finds it afterward. That also
        # skips its XDG_DATA_HOME/../bin branch, which our previous PATH guess missed.
        if [ -z "${UV_INSTALL_DIR:-}" ]; then
            UV_INSTALL_DIR=${XDG_BIN_HOME:-$HOME/.local/bin}
        fi
        export UV_INSTALL_DIR
        sh "$tmp/uv-install.sh"
        PATH="$UV_INSTALL_DIR:$PATH"
        command -v uv >/dev/null 2>&1 || die "installed uv, but can't find it on PATH"
    fi

    wheel="uplift_connect-$version-py3-none-any.whl"
    say "Installing the uplift and uplift-mcp commands..."
    uv tool install "https://github.com/$repo/releases/download/v$version/$wheel"

    tool_bin=$(uv tool dir --bin)
    case ":$user_path:" in
        *":$tool_bin:"*) ;;
        *)
            uv tool update-shell
            say "Open a new terminal to use the uplift command."
            ;;
    esac
}

main() {
    [ "$(uname -s)" = Darwin ] || die "uplift-connect runs on macOS only"
    macos=$(sw_vers -productVersion)
    [ "${macos%%.*}" -ge "$min_macos" ] || die "uplift-connect needs macOS $min_macos or later; this Mac runs $macos"

    if [ -n "${UPLIFT_VERSION:-}" ]; then
        version=${UPLIFT_VERSION#v}
    else
        version=$(latest_version)
    fi
    printf '%s\n' "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || die "not a release version: $version"

    # Serialize installs on this Mac. mkdir is the only atomic exclusion available in
    # portable sh — automatic stale-lock reclaim races with live holders, so we fail closed
    # instead and tell the user how to clear a leftover lock from a crashed install.
    mkdir -p "${HOME}/Library/Caches/uplift-connect"
    lock_dir=${HOME}/Library/Caches/uplift-connect/install.lock
    if ! mkdir "$lock_dir" 2>/dev/null; then
        owner=$(cat "$lock_dir/pid" 2>/dev/null || true)
        # Winner writes pid after mkdir; a missing pid is not proof the owner is dead.
        if [ -z "$owner" ]; then
            sleep 1
            owner=$(cat "$lock_dir/pid" 2>/dev/null || true)
        fi
        if [ -n "$owner" ] && kill -0 "$owner" 2>/dev/null; then
            die "another uplift-connect install is already running"
        fi
        if [ -z "$owner" ]; then
            die "install lock exists at $lock_dir with no owner pid yet (another install may be starting). Wait for it to finish. If you are sure no installer is running: stop starting new ones, then remove the lock and re-run:
  rm -rf \"$lock_dir\""
        fi
        die "install lock exists at $lock_dir (previous owner pid $owner is not running). Stop any uplift-connect installers and do not start new ones, then remove the lock and re-run:
  rm -rf \"$lock_dir\""
    fi
    printf '%s\n' "$$" >"$lock_dir/pid"

    # PATH as the user's shells see it, before this script adds uv's directory.
    user_path=$PATH
    # Register before mktemp so a failed temp dir still releases this run's lock.
    trap cleanup EXIT
    trap 'exit 130' INT TERM
    tmp=$(mktemp -d)

    say "Installing uplift-connect $version"
    install_app
    if [ -z "${UPLIFT_NO_CLI:-}" ]; then
        install_cli
    fi

    say ""
    say "Uplift Connect is in your menu bar. Click Allow when macOS asks for Bluetooth access"
    say "(it asks again after each update), then turn on Open at Login in the app's menu."
    if [ -z "${UPLIFT_NO_CLI:-}" ]; then
        say "Try \`uplift status\` or \`uplift history\`; for AI agents: claude mcp add uplift-desk -- uplift-mcp"
    fi
}

main "$@"
