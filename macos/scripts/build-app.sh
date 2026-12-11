#!/usr/bin/env bash
# Builds the menu-bar app and assembles a signed bundle at macos/build/Uplift Connect.app.
# With --dev, builds the development variant instead: macos/build/Uplift Connect Dev.app, bundle
# identifier com.mattspeck.uplift-connect.dev, which can run next to the installed app (see
# docs/adr/0002-lock-elected-usage-recorder.md).
# Signs with an Apple Development certificate when the keychain has one, else with the "Uplift Connect
# Local Signing" identity (see create-signing-identity.sh), so macOS keeps the app's Bluetooth permission
# across rebuilds; otherwise signs ad-hoc. Siri and Shortcuts run the app's actions only with the first.
# --universal builds for both Apple silicon and Intel Macs, as release.yml does for the published app.
# Needs Xcode 26 or later: its actool compiles the app icon, an Icon Composer document (Resources/AppIcon.icon).
set -euo pipefail

cd "$(dirname "$0")/.."

product=UpliftMenuBar
name="Uplift Connect"
bundle_id=com.mattspeck.uplift-connect
dev=false
# Swift Build emits the constant values that Metadata.appintents is generated from; the older
# native build system doesn't.
swift_args=(-c release --build-system swiftbuild)
for arg in "$@"; do
    case $arg in
        --dev)
            name="Uplift Connect Dev"
            bundle_id=com.mattspeck.uplift-connect.dev
            dev=true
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

# The app icon is an Icon Composer document, which only actool 26 or later compiles. The
# Command Line Tools have no actool, so building the app needs Xcode itself.
actool_major=$(xcrun actool --version 2>/dev/null | sed -nE 's:.*<string>([0-9]+)\.[0-9.]*</string>.*:\1:p' | head -n1 || true)
if [[ -z $actool_major || $actool_major -lt 26 ]]; then
    echo "building the app needs Xcode 26 or later (actool ${actool_major:-not found}); install it and run \`sudo xcode-select -s /Applications/Xcode.app\`" >&2
    exit 1
fi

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

# The app icon: Assets.car holds the light, dark, tinted, and clear icons macOS 26 and later
# draw; AppIcon.icns is the flat icon earlier versions show. The development build's icon is
# the same document with Resources/DevBadge's orange DEV corner ribbon in front. It is compiled
# into a temporary directory before the old bundle is removed, so a failure here leaves that
# bundle intact, and each run has its own, so builds of both variants can run at once.
icon_dir=$(mktemp -d "${TMPDIR:-/tmp}/uplift-connect-icon.XXXXXX")
trap 'rm -rf "$icon_dir"' EXIT
mkdir "$icon_dir/compiled"
icon=Resources/AppIcon.icon
if [[ $dev == true ]]; then
    icon=$icon_dir/AppIcon.icon
    cp -R Resources/AppIcon.icon "$icon"
    cp Resources/DevBadge/*.svg "$icon/Assets/"
    plutil -insert groups.0 -json "$(cat Resources/DevBadge/group.json)" "$icon/icon.json"
fi
if ! actool_log=$(xcrun actool "$icon" --compile "$icon_dir/compiled" --app-icon AppIcon \
    --include-all-app-icons --enable-on-demand-resources NO --development-region en \
    --target-device mac --platform macosx --minimum-deployment-target "$min_macos" \
    --output-partial-info-plist "$icon_dir/partial.plist" 2>&1) ||
    [[ ! -f $icon_dir/compiled/Assets.car || ! -f $icon_dir/compiled/AppIcon.icns ]]; then
    printf '%s\n' "$actool_log" >&2
    echo "actool could not compile $icon" >&2
    exit 1
fi

swift build "${swift_args[@]}" --product "$product"
bin_dir=$(swift build "${swift_args[@]}" --show-bin-path)

# Siri and Shortcuts find the app's intents (Sources/UpliftMenuBar/DeskIntents.swift) through
# Contents/Resources/Metadata.appintents. Xcode generates it for an app target; SwiftPM builds a plain
# executable, so generate it here from the constant values Swift Build wrote while compiling the
# module. Every build includes the host architecture, and the metadata doesn't depend on it. The
# intermediates' layout differs between Swift Build versions, so search for the module's source list.
arch=$(uname -m)
intermediates="$(dirname "$(dirname "$bin_dir")")/Intermediates.noindex"
intents_dir=$(mktemp -d "${TMPDIR:-/tmp}/uplift-connect-intents.XXXXXX")
trap 'rm -rf "$icon_dir" "$intents_dir"' EXIT
source_list=$(find "$intermediates/$product.build/Release" -path "*/Objects-normal/$arch/$product.SwiftFileList" 2>/dev/null | head -n1)
if [[ -n $source_list ]]; then
    find "$(dirname "$source_list")" -maxdepth 1 -name '*.swiftconstvalues' > "$intents_dir/const-values.list"
fi
if [[ -z $source_list || ! -s $intents_dir/const-values.list ]]; then
    echo "no App Intents constant values for $product ($arch) in $intermediates; Swift Build wrote:" >&2
    find "$intermediates" -path '*/Release/*' \( -name '*.swiftconstvalues' -o -name '*.SwiftFileList' \) >&2 || true
    exit 1
fi
swiftc=$(xcrun --find swiftc)
if ! intents_log=$(xcrun appintentsmetadataprocessor --output "$intents_dir" \
    --toolchain-dir "${swiftc%/usr/bin/swiftc}" --module-name "$product" \
    --sdk-root "$(xcrun --sdk macosx --show-sdk-path)" \
    --xcode-version "$(xcodebuild -version | awk '/^Build version/ {print $3}')" \
    --platform-family macOS --deployment-target "$min_macos" --target-triple "$arch-apple-macos$min_macos" \
    --source-file-list "$source_list" --swift-const-vals-list "$intents_dir/const-values.list" 2>&1) ||
    [[ ! -f $intents_dir/Metadata.appintents/extract.actionsdata ]]; then
    printf '%s\n' "$intents_log" >&2
    echo "appintentsmetadataprocessor could not generate Metadata.appintents" >&2
    exit 1
fi

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin_dir/$product" "$app/Contents/MacOS/$product"
cp "$icon_dir/compiled/Assets.car" "$icon_dir/compiled/AppIcon.icns" "$app/Contents/Resources/"
cp -R "$intents_dir/Metadata.appintents" "$app/Contents/Resources/"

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
	<key>CFBundleIconFile</key>
	<string>AppIcon</string>
	<key>CFBundleIconName</key>
	<string>AppIcon</string>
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

# Siri and Shortcuts run the app's actions only when its signature carries a Team ID: linkd rejects
# the app otherwise. An Apple Development certificate has one; the self-signed identity and ad-hoc
# signing don't. The self-signed identity isn't trusted, so codesign only finds it by its SHA-1 hash.
identity=$(security find-identity -v -p codesigning | awk '/"Apple Development: / {print $2; exit}')
if [[ -z $identity ]]; then
    identity=$(security find-identity -p codesigning | awk '/"Uplift Connect Local Signing"/ {print $2; exit}')
    echo "warning: no Apple Development certificate; Siri and Shortcuts can't run this build's actions." >&2
    echo "         Add one in Xcode › Settings › Accounts › Manage Certificates (a free Apple ID works)." >&2
fi
if [[ -n $identity ]]; then
    codesign --force -s "$identity" "$app"
else
    echo "warning: signing ad-hoc; macOS will ask for Bluetooth access again after every build." >&2
    echo "         Run scripts/create-signing-identity.sh once to keep the permission across builds." >&2
    codesign --force -s - "$app"
fi
codesign -v "$app"
echo "Built $(pwd)/$app"
