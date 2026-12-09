#!/usr/bin/env bash
# Builds the menu-bar app and assembles an ad-hoc signed bundle at macos/build/Uplift Connect.app.
set -euo pipefail

cd "$(dirname "$0")/.."

product=UpliftMenuBar
app="build/Uplift Connect.app"

# Keep LSMinimumSystemVersion in sync with `platforms: [.macOS(.vNN)]` in Package.swift.
min_macos=$(sed -nE 's/.*\.macOS\(\.v([0-9]+)(_([0-9]+))?\).*/\1.\3/p' Package.swift | head -n1)
min_macos=${min_macos%.}
[[ -n $min_macos ]] || { echo "could not read macOS platform from Package.swift" >&2; exit 1; }
[[ $min_macos == *.* ]] || min_macos+=".0"

swift build -c release --product "$product"
bin_dir=$(swift build -c release --show-bin-path)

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
	<string>Uplift Connect</string>
	<key>CFBundleExecutable</key>
	<string>$product</string>
	<key>CFBundleIdentifier</key>
	<string>com.mattspeck.uplift-connect</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>Uplift Connect</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>0.1.0</string>
	<key>CFBundleVersion</key>
	<string>1</string>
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

codesign --force -s - "$app"
codesign -v "$app"
echo "Built $(pwd)/$app"
