#!/bin/bash
# Builds dist/Perch-<version>.dmg. Not notarized: that needs an Apple Developer account.
set -euo pipefail
cd "$(dirname "$0")/.."
# Never share a build that points at this Mac.
export PERCH_SITE_URL="${PERCH_SITE_URL:-live}"
dist=${PERCH_DIST:-dist}
./build.sh
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$dist"/Perch.app/Contents/Info.plist)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
ditto "$dist"/Perch.app "$work/Perch.app"
ln -s /Applications "$work/Applications"
cat > "$work/Read me first.txt" <<'T'
1. Drag Perch to Applications.
2. Open it. macOS will say it cannot check the app, because this early version is not notarized by Apple yet.
3. Go to System Settings > Privacy & Security, scroll down, and click Open Anyway.

Perch lives in the notch. Hover over it to open it.
Needs an Apple silicon Mac with macOS 14 or later.

To remove it: open the panel, click the gear, turn off Show Claude Limits and Open at Login, quit, then delete the app.
T
out="$dist/Perch-$version.dmg"
hdiutil create -volname Perch -srcfolder "$work" -fs HFS+ -format UDZO -ov -quiet "$out"
echo "Built $PWD/$out ($(du -h "$out" | cut -f1 | tr -d ' '))"
