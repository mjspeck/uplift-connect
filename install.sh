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

# Move a leftover reclaiming/ aside only when it still carries the observed identity; delete
# the aside only on match. On mismatch, restore — never delete a displaced live claim.
clear_stale_reclaiming() {
    claim=$lock_dir/reclaiming
    [ -d "$claim" ] || return 1
    reclaimer=$(cat "$claim/pid" 2>/dev/null || true)
    aside=$lock_dir/.reclaiming.aside.$$
    if [ -n "$reclaimer" ]; then
        kill -0 "$reclaimer" 2>/dev/null && return 1
        [ "$(cat "$claim/pid" 2>/dev/null)" = "$reclaimer" ] || return 1
        mv "$claim" "$aside" 2>/dev/null || return 1
        if [ "$(cat "$aside/pid" 2>/dev/null)" = "$reclaimer" ]; then
            rm -rf "$aside"
            return 0
        fi
        mv "$aside" "$claim" 2>/dev/null || true
        return 1
    fi
    # No reclaimer pid: only age out incomplete claims (crash between mkdir and pid write).
    now=$(date +%s)
    mtime=$(stat -f %m "$claim" 2>/dev/null || echo 0)
    [ $((now - mtime)) -ge 3 ] || return 1
    mv "$claim" "$aside" 2>/dev/null || return 1
    if [ ! -f "$aside/pid" ]; then
        rm -rf "$aside"
        return 0
    fi
    mv "$aside" "$claim" 2>/dev/null || true
    return 1
}

# Take ownership of a stale lock without removing lock_dir, so there is never a gap where
# a third installer can mkdir a new lock. The reclaiming/ child is an exclusive gate. A
# private marker file ties this process to the claim inode: if a peer's stale-clear renames
# us aside, the marker path disappears and we refuse to publish the lock pid or rm the path
# (which may now be someone else's claim). Pass the observed owner PID to reclaim a dead
# owner; pass nothing for incomplete init (missing/empty pid) after the grace period.
reclaim_lock() {
    observed_owner=${1:-}
    claim=$lock_dir/reclaiming
    if ! mkdir "$claim" 2>/dev/null; then
        clear_stale_reclaiming || true
        return 1
    fi
    # Identify this reclaimer and plant a private marker before touching the lock pid.
    # If a peer renames this claim aside, $marker disappears and we must not publish or
    # rm -rf the path (it may already be a different installer's claim).
    echo $$ >"$claim/pid"
    marker=$claim/marker.$$
    echo x >"$marker"
    owner_now=$(cat "$lock_dir/pid" 2>/dev/null || true)
    if [ -n "$observed_owner" ]; then
        if [ "$owner_now" != "$observed_owner" ] || [ ! -f "$marker" ]; then
            [ -f "$marker" ] && rm -rf "$claim"
            return 1
        fi
    elif [ -n "$owner_now" ] || [ ! -f "$marker" ]; then
        # Incomplete-init reclaim: abort if a PID appeared, or if we were displaced.
        [ -f "$marker" ] && rm -rf "$claim"
        return 1
    fi
    # Final check: still our claim inode before publishing ownership.
    if [ ! -f "$marker" ]; then
        return 1
    fi
    echo $$ >"$lock_dir/pid"
    [ -f "$marker" ] && rm -rf "$claim"
    return 0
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
    # Only the owner removes the lock; remove the PID file first so rmdir can succeed.
    if [ -n "${lock_dir:-}" ] && [ -f "$lock_dir/pid" ] && [ "$(cat "$lock_dir/pid")" = "$$" ]; then
        rm -rf "$lock_dir/reclaiming"
        rm -f "$lock_dir/pid"
        rmdir "$lock_dir" 2>/dev/null || rm -rf "$lock_dir"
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
            mv "$old" "$app_dir/$app_name" || return
        fi
        rm -rf "$staged"
        # Leave $old in place if restore failed so a later run can try again.
        cleanup
    }
    trap restore_app EXIT
    if [ -e "$app_dir/$app_name" ]; then
        rm -rf "$old"
        mv "$app_dir/$app_name" "$old"
    fi
    mv "$staged" "$app_dir/$app_name"
    trap cleanup EXIT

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

    # Serialize installs on this Mac. mkdir is the atomic claim; the PID is written
    # immediately after. A missing PID is not treated as stale until we've waited — the
    # owner may still be between mkdir and the write. Stale locks are reclaimed in place
    # via an exclusive reclaiming/ child so the lock directory never disappears.
    mkdir -p "${HOME}/Library/Caches/uplift-connect"
    lock_dir=${HOME}/Library/Caches/uplift-connect/install.lock
    waited=0
    while true; do
        if mkdir "$lock_dir" 2>/dev/null; then
            echo $$ >"$lock_dir/pid"
            break
        fi
        if [ -f "$lock_dir/pid" ]; then
            owner=$(cat "$lock_dir/pid" 2>/dev/null || true)
            # Empty PID file: redirection truncated it but the write never landed. Treat as
            # incomplete initialization — wait the grace period before reclaiming.
            if [ -z "$owner" ]; then
                if [ "$waited" -ge 5 ]; then
                    if reclaim_lock; then
                        break
                    fi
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
            # Owner is gone. Take ownership in place (no gap where a third installer can mkdir).
            if reclaim_lock "$owner"; then
                break
            fi
            sleep 0.5
            waited=0
            continue
        fi
        # Directory exists but has no PID file yet: wait for the owner to write one.
        if [ "$waited" -ge 5 ]; then
            # Still empty after ~2.5s — a crash between mkdir and the PID write.
            if reclaim_lock; then
                break
            fi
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
