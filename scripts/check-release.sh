#!/bin/bash
# Checks a disk image the way another Mac will: the signature, Apple's ticket, and Gatekeeper.
# Usage: scripts/check-release.sh <Perch.dmg>
set -euo pipefail
dmg="${1:?Say which disk image to check}"
mount=$(mktemp -d)
trap 'hdiutil detach "$mount" -quiet 2>/dev/null || true; rmdir "$mount" 2>/dev/null || true' EXIT
failed=0
check() {
  local name="$1" answer; shift
  if answer=$("$@" 2>&1); then echo "ok    $name"; else echo "FAIL  $name"; echo "$answer" | sed 's/^/      /'; failed=1; fi
}
hdiutil attach "$dmg" -mountpoint "$mount" -nobrowse -readonly -quiet
app="$mount/Perch.app"
check "The app's signature is whole" codesign --verify --deep --strict "$app"
check "The app has Apple's ticket" xcrun stapler validate "$app"
check "Gatekeeper lets the app open" spctl --assess --type execute "$app"
check "The disk image has Apple's ticket" xcrun stapler validate "$dmg"
check "Gatekeeper lets the disk image open" spctl --assess --type open --context context:primary-signature "$dmg"
exit $failed
