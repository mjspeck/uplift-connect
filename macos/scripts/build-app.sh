#!/usr/bin/env bash
# Builds the menu-bar app and assembles a signed bundle at macos/build/Uplift Connect.app.
# With --dev, builds the development variant instead: macos/build/Uplift Connect Dev.app, bundle
# identifier com.mattspeck.uplift-connect.dev, which can run next to the installed app (see
# docs/adr/0002-lock-elected-usage-recorder.md).
# Signs with the "Uplift Connect Local Signing" identity (see create-signing-identity.sh) when it exists,
# so macOS keeps the app's Bluetooth permission across rebuilds; otherwise signs ad-hoc.
# --universal builds for both Apple silicon and Intel Macs, as release.yml does for the published app.
set -euo pipefail

cd "$(dirname "$0")/.."

product=UpliftMenuBar
name="Uplift Connect"
bundle_id=com.mattspeck.uplift-connect
swift_args=(-c release)
for arg in "$@"; do
    case $arg in
        --dev)
            name="Uplift Connect Dev"
            bundle_id=com.mattspeck.uplift-connect.dev
            ;;
        --universal) swift_args+=(--arch arm64 --arch x86_64) ;;
        *)
            echo "usage: $0 [--dev] [--universal]" >&2
            exit 2
            ;;
    esac
done
app="build/$name.app"

# Keep LSMinimumSystemVersion in sync with `platforms: [.macOS(.vNN)]` in Package.swift.
min_macos=$(sed -nE 's/.*\.macOS\(\.v([0-9]+)(_([0-9]+))?\).*/\1.\3/p' Package.swift | head -n1)
min_macos=${min_macos%.}
[[ -n $min_macos ]] || { echo "could not read macOS platform from Package.swift" >&2; exit 1; }
[[ $min_macos == *.* ]] || min_macos+=".0"

# The app and the Python package share one version: the latest vX.Y.Z release tag, which
# release.yml creates when releasable commits merge to main. SETUPTOOLS_SCM_PRETEND_VERSION
# overrides it, as it does for the Python build: for a release built before its tag exists,
# or a source download without git history.
if [[ -n ${SETUPTOOLS_SCM_PRETEND_VERSION:-} ]]; then
    version=$SETUPTOOLS_SCM_PRETEND_VERSION
else
    version=$(git describe --tags --abbrev=0 --match 'v[0-9]*.[0-9]*.[0-9]*' 2>/dev/null) ||
        { echo "no vX.Y.Z release tag found; run \`git fetch --tags\`, or set SETUPTOOLS_SCM_PRETEND_VERSION=X.Y.Z" >&2; exit 1; }
    version=${version#v}
fi
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "version $version is not X.Y.Z" >&2; exit 1; }

swift build "${swift_args[@]}" --product "$product"
bin_dir=$(swift build "${swift_args[@]}" --show-bin-path)

rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$bin_dir/$product" "$app/Contents/MacOS/$product"

cat > "$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleDisplayName</key>
	<string>$name</string>
	<key>CFBundleExecutable</key>
	<string>$product</string>
	<key>CFBundleIdentifier</key>
	<string>$bundle_id</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>$name</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>$version</string>
	<key>CFBundleVersion</key>
	<string>$version</string>
	<key>LSMinimumSystemVersion</key>
	<string>$min_macos</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSBluetoothAlwaysUsageDescription</key>
	<string>Uplift Connect uses Bluetooth to read your desk's height and move it.</string>
</dict>
</plist>
EOF
plutil -lint "$app/Contents/Info.plist" >/dev/null

# The self-signed identity isn't trusted, so codesign only finds it by its SHA-1 hash, not its name.
identity=$(security find-identity -p codesigning | awk '/"Uplift Connect Local Signing"/ {print $2; exit}')
if [[ -n $identity ]]; then
    codesign --force -s "$identity" "$app"
else
    echo "warning: signing ad-hoc; macOS will ask for Bluetooth access again after every build." >&2
    echo "         Run scripts/create-signing-identity.sh once to keep the permission across builds." >&2
    codesign --force -s - "$app"
fi
codesign -v "$app"
echo "Built $(pwd)/$app"
