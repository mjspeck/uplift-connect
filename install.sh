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

latest_version() {
    # releases/latest redirects to releases/tag/vX.Y.Z. Unlike the API, it isn't rate-limited.
    latest_url=$(curl -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/$repo/releases/latest") ||
        die "could not reach GitHub to look up the latest release"
    latest_tag=${latest_url##*/}
    printf '%s\n' "${latest_tag#v}"
}

install_app() {
    zip="Uplift-Connect-$version.zip"
    say "Downloading $zip..."
    curl -fL --progress-bar -o "$tmp/$zip" "https://github.com/$repo/releases/download/v$version/$zip" ||
        die "could not download $zip: v$version doesn't exist, or predates the prebuilt app"
    ditto -x -k "$tmp/$zip" "$tmp/app"
    [ -d "$tmp/app/$app_name" ] || die "$zip doesn't contain $app_name"

    if [ -w /Applications ]; then
        app_dir=/Applications
    else
        app_dir=$HOME/Applications
        mkdir -p "$app_dir"
    fi

    # Replace a running copy. A quit Apple event would close the current tracking segment
    # cleanly, but needs the user's Automation consent; SIGTERM loses at most the minute
    # since the app's last heartbeat.
    if pgrep -xq "$executable"; then
        say "Quitting the running Uplift Connect..."
        pkill -x "$executable" || true
        waited=0
        while pgrep -xq "$executable"; do
            if [ "$waited" -ge 10 ]; then
                die "Uplift Connect is still running; quit it from its menu and run this again"
            fi
            sleep 1
            waited=$((waited + 1))
        done
    fi

    rm -rf "${app_dir:?}/$app_name"
    mv "$tmp/app/$app_name" "$app_dir/"
    say "Installed $app_dir/$app_name"
    open "$app_dir/$app_name"
}

install_cli() {
    if ! command -v uv >/dev/null 2>&1; then
        say "Installing uv (https://docs.astral.sh/uv/)..."
        curl -fsSL -o "$tmp/uv-install.sh" https://astral.sh/uv/install.sh ||
            die "could not download the uv installer"
        sh "$tmp/uv-install.sh"
        # The uv installer puts its directory on new shells' PATH; this one needs it now.
        PATH="${UV_INSTALL_DIR:-${XDG_BIN_HOME:-$HOME/.local/bin}}:$PATH"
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

    # PATH as the user's shells see it, before this script adds uv's directory.
    user_path=$PATH
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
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
