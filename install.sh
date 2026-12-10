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
# The app goes to /Applications, or to ~/Applications when /Applications isn't writable. The
# commands are installed with `uv tool install`, after installing uv if it's missing.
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


# Quits UpliftMenuBar processes whose main binary is $1 (absolute path). Leaves every
# other copy alone (source builds, the other Applications folder).
quit_bin() {
    dest=$1
    [ -e "$dest" ] || return 0
    dest=$(realpath "$dest")
    pids=
    for pid in $(pgrep -x "$executable" || true); do
        if lsof -a -p "$pid" -d txt -Fn 2>/dev/null |
            awk -v d="$dest" '/^n\// { if (substr($0, 2) == d) found = 1 } END { exit !found }'; then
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
            die "Uplift Connect is still running at $dest; quit it from its menu and run this again"
        fi
        sleep 1
        waited=$((waited + 1))
    done
}

# Remove a stale install.lock by renaming it aside and deleting only when the aside still
# carries the observed owner identity (or is still empty for incomplete init). On mismatch,
# restore — never delete a displaced live lock. Callers must plant lock_marker inside a
# freshly mkdir'd lock and abort if that marker disappears (peer displaced them).
clear_stale_lock() {
    observed_owner=${1:-}
    [ -d "$lock_dir" ] || return 1
    aside=${lock_dir}.aside.$$
    if [ -n "$observed_owner" ]; then
        owner_now=$(cat "$lock_dir/pid" 2>/dev/null || true)
        [ "$owner_now" = "$observed_owner" ] || return 1
        mv "$lock_dir" "$aside" 2>/dev/null || return 1
        aside_owner=$(cat "$aside/pid" 2>/dev/null || true)
        if [ "$aside_owner" = "$observed_owner" ]; then
            rm -rf "$aside"
            return 0
        fi
        mv "$aside" "$lock_dir" 2>/dev/null || true
        return 1
    fi
    # Incomplete init: expect missing or empty pid.
    owner_now=$(cat "$lock_dir/pid" 2>/dev/null || true)
    [ -z "$owner_now" ] || return 1
    mv "$lock_dir" "$aside" 2>/dev/null || return 1
    aside_owner=$(cat "$aside/pid" 2>/dev/null || true)
    if [ -z "$aside_owner" ]; then
        rm -rf "$aside"
        return 0
    fi
    mv "$aside" "$lock_dir" 2>/dev/null || true
    return 1
}

# After mkdir succeeds: plant a private marker, then write pid. If a peer renamed the lock
# aside under us, the marker path vanishes and we fail instead of installing without a lock.
finish_lock_acquire() {
    lock_marker=$lock_dir/marker.$$
    echo x >"$lock_marker"
    echo $$ >"$lock_dir/pid"
    if [ ! -f "$lock_marker" ]; then
        unset lock_marker
        return 1
    fi
    return 0
}

hold_install_lock() {
    [ -n "${lock_marker:-}" ] && [ -f "$lock_marker" ] ||
        die "lost the install lock; another installer may be running"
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
    # Only the holder that still owns the lock inode removes it (marker must still be present).
    if [ -n "${lock_marker:-}" ] && [ -f "$lock_marker" ] &&
        [ -n "${lock_dir:-}" ] && [ -f "$lock_dir/pid" ] && [ "$(cat "$lock_dir/pid")" = "$$" ]; then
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

    quit_bin "$app_dir/$app_name/Contents/MacOS/$executable"

    # Stage next to the destination, move the old bundle aside, then put the new one in
    # place. The backup keeps a stable name so a later run can restore it if this one was
    # interrupted between the two renames. The EXIT trap puts it back if the new one never
    # lands; it stays until open succeeds. Re-check the lock marker immediately before each
    # rename so a displaced holder aborts instead of racing another installer.
    staged="$app_dir/.$app_name.new.$$"
    old="$app_dir/.$app_name.bak"
    hold_install_lock
    if [ ! -e "$app_dir/$app_name" ] && [ -d "$old" ]; then
        say "Restoring the previous Uplift Connect left by an interrupted install..."
        mv "$old" "$app_dir/$app_name"
    fi
    hold_install_lock
    rm -rf "$staged"
    mv "$tmp/app/$app_name" "$staged"
    restore_app() {
        if [ -d "$old" ] && [ ! -e "$app_dir/$app_name" ]; then
            mv "$old" "$app_dir/$app_name" || return
        fi
        rm -rf "$staged"
        # Leave $old in place if restore failed so a later run can try again.
        cleanup
    }
    trap restore_app EXIT
    hold_install_lock
    if [ -e "$app_dir/$app_name" ]; then
        rm -rf "$old"
        mv "$app_dir/$app_name" "$old"
    fi
    hold_install_lock
    mv "$staged" "$app_dir/$app_name"
    trap cleanup EXIT

    hold_install_lock
    say "Installed $app_dir/$app_name"
    open "$app_dir/$app_name"
    rm -rf "$old"

    # One installed-variant bundle only: remove a leftover copy in the other Applications
    # folder so Bluetooth and Open at Login are not split across two same-id apps.
    if [ "$app_dir" = /Applications ]; then
        other=$HOME/Applications
    else
        other=/Applications
    fi
    if [ -d "$other/$app_name" ]; then
        hold_install_lock
        quit_bin "$other/$app_name/Contents/MacOS/$executable"
        # Best-effort: an undeletable system copy must not abort before the CLI step.
        if rm -rf "${other:?}/$app_name" 2>/dev/null; then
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

    # Serialize installs on this Mac. mkdir is the atomic claim. A private marker file in
    # the lock directory ties this process to the lock inode: if a peer's stale-clear
    # renames the lock aside, the marker path disappears and we abort instead of installing
    # without exclusion. Stale locks (dead owner or incomplete init after a grace period)
    # are removed via identity-preserving rename-aside, then we mkdir again.
    mkdir -p "${HOME}/Library/Caches/uplift-connect"
    lock_dir=${HOME}/Library/Caches/uplift-connect/install.lock
    waited=0
    while true; do
        if mkdir "$lock_dir" 2>/dev/null; then
            if finish_lock_acquire; then
                break
            fi
            sleep 0.5
            continue
        fi
        if [ -f "$lock_dir/pid" ]; then
            owner=$(cat "$lock_dir/pid" 2>/dev/null || true)
            # Empty PID file: redirection truncated it but the write never landed. Treat as
            # incomplete initialization — wait the grace period before clearing.
            if [ -z "$owner" ]; then
                if [ "$waited" -ge 5 ]; then
                    clear_stale_lock || true
                    sleep 0.5
                    waited=0
                    continue
                fi
                sleep 0.5
                waited=$((waited + 1))
                continue
            fi
            if kill -0 "$owner" 2>/dev/null; then
                die "another uplift-connect install is already running"
            fi
            # Owner is gone. Identity-preserving clear, then retry mkdir.
            clear_stale_lock "$owner" || true
            sleep 0.5
            waited=0
            continue
        fi
        # Directory exists but has no PID file yet: wait for the owner to write one.
        if [ "$waited" -ge 5 ]; then
            # Still empty after ~2.5s — a crash between mkdir and the PID write.
            clear_stale_lock || true
            sleep 0.5
            waited=0
            continue
        fi
        sleep 0.5
        waited=$((waited + 1))
    done

    # PATH as the user's shells see it, before this script adds uv's directory.
    user_path=$PATH
    tmp=$(mktemp -d)
    trap cleanup EXIT
    trap 'exit 130' INT TERM

    say "Installing uplift-connect $version"
    hold_install_lock
    install_app
    if [ -z "${UPLIFT_NO_CLI:-}" ]; then
        hold_install_lock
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
