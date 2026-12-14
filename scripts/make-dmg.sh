#!/bin/bash
# Builds dist/Perch-<version>.dmg. With PERCH_SIGN_ID and PERCH_NOTARY_PROFILE set, it is
# signed and notarized too. See docs/RELEASING.md.
set -euo pipefail
cd "$(dirname "$0")/.."
# Never share a build that points at this Mac.
export PERCH_SITE_URL="${PERCH_SITE_URL:-live}"
dist=${PERCH_DIST:-dist}
if [[ -n "${PERCH_NOTARY_PROFILE:-}" && -z "${PERCH_SIGN_ID:-}" ]]; then
  echo "Set PERCH_SIGN_ID too: Apple only notarizes signed apps." >&2; exit 1
fi
./build.sh
# The app gets its own ticket, since it leaves the disk image behind.
if [[ -n "${PERCH_NOTARY_PROFILE:-}" ]]; then scripts/notarize.sh "$dist/Perch.app"; fi
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$dist"/Perch.app/Contents/Info.plist)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
ditto "$dist"/Perch.app "$work/Perch.app"
ln -s /Applications "$work/Applications"
if [[ -n "${PERCH_NOTARY_PROFILE:-}" ]]; then steps="2. Open it."
else steps="2. Open it. macOS will say it cannot check the app, because this early version is not notarized by Apple yet.
3. Go to System Settings > Privacy & Security, scroll down, and click Open Anyway."; fi
cat > "$work/Read me first.txt" <<T
1. Drag Perch to Applications.
$steps

Perch lives in the notch. Hover over it to open it.
Needs an Apple silicon Mac with macOS 14 or later.

To remove it: open the panel, click the gear, turn off Show Claude Limits, Show Antigravity Limits, Allow or Deny from the Notch and Open at Login, quit, then delete the app.
T
out="$dist/Perch-$version.dmg"
hdiutil create -volname Perch -srcfolder "$work" -fs HFS+ -format UDZO -ov -quiet "$out"
if [[ -n "${PERCH_SIGN_ID:-}" ]]; then codesign --force --timestamp --sign "$PERCH_SIGN_ID" "$out"; fi
if [[ -n "${PERCH_NOTARY_PROFILE:-}" ]]; then scripts/notarize.sh "$out"; fi
echo "Built $PWD/$out ($(du -h "$out" | cut -f1 | tr -d ' '))"
