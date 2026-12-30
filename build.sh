#!/bin/bash
# Builds dist/Perch.app. Pass --run to launch it.
# Set PERCH_SIGN_ID to a "Developer ID Application" certificate to sign it for other Macs.
set -euo pipefail
cd "$(dirname "$0")"
# The macOS 27 SDK needs a SwiftUI plugin that ships only with full Xcode.
# With just the Command Line Tools, build against the macOS 26 SDK instead.
sdk26=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk
if [[ "$(xcode-select -p)" == */CommandLineTools && -d "$sdk26" ]]; then export SDKROOT="$sdk26"; fi
scripts/config.sh
swift build -c release
app=${PERCH_DIST:-dist}/Perch.app
mkdir -p "$app/Contents/MacOS"
cp .build/release/Perch "$app/Contents/MacOS/Perch"
cp .build/release/PerchStatus "$app/Contents/MacOS/perch-status"
mkdir -p "$app/Contents/Resources"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
{ cat THIRD_PARTY.md; printf '\n\n--- Libraries.dev ---\n\n'; cat .build/checkouts/Libraries.dev/LICENSE
  printf '\n\n--- LobeHub Icons ---\n\n'; cat Resources/LobeHub-LICENSE.txt; } > "$app/Contents/Resources/Licenses.txt"
# Debug symbols add size and hold paths from the machine that built it.
strip -x "$app/Contents/MacOS/Perch" "$app/Contents/MacOS/perch-status"
cat > "$app/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Perch</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIdentifier</key><string>dev.perch.prototype</string>
<key>CFBundleName</key><string>Perch</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>VERSION</string>
<key>CFBundleVersion</key><string>BUILD</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>Perch sign-in</string><key>CFBundleURLSchemes</key><array><string>perch</string></array></dict></array>
<key>NSAppleEventsUsageDescription</key><string>Perch types your messages into the terminal your agent runs in, and opens the right tab.</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
P
read -r version build < VERSION
plutil -replace CFBundleShortVersionString -string "$version" "$app/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$build" "$app/Contents/Info.plist"
# The hardened runtime is on in every build, so a problem with it shows up before a release.
sign=(codesign --force --options runtime --sign "${PERCH_SIGN_ID:--}")
# Apple only notarizes signatures with a timestamp from its server.
if [[ -n "${PERCH_SIGN_ID:-}" ]]; then sign+=(--timestamp); fi
"${sign[@]}" "$app/Contents/MacOS/perch-status"
# Lets it ask to type replies into Terminal and iTerm.
"${sign[@]}" --entitlements Resources/Perch.entitlements "$app"
codesign --verify --deep --strict "$app"
echo "Built $PWD/$app"
if [[ "${1:-}" == "--run" ]]; then open "$app"; fi
