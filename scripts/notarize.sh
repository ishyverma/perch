#!/bin/bash
# Sends an app or a disk image to Apple to be notarized, then staples the ticket to it,
# so it opens on a Mac that is offline too.
# Usage: PERCH_NOTARY_PROFILE=<profile> scripts/notarize.sh <Perch.app or Perch.dmg>
# Make the profile once with: xcrun notarytool store-credentials <profile>
set -euo pipefail
item="${1:?Say which app or disk image to notarize}"; item="${item%/}"
profile="${PERCH_NOTARY_PROFILE:?Set this to the name of a notarytool keychain profile}"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
upload="$item"
# Apple takes archives and disk images, not bare app folders.
if [[ -d "$item" ]]; then
  upload="$work/$(basename "$item").zip"
  ditto -c -k --keepParent "$item" "$upload"
fi
echo "Sending $(basename "$item") to Apple. This usually takes a few minutes."
xcrun notarytool submit "$upload" --keychain-profile "$profile" --wait --output-format json > "$work/result.json" || true
# A rejected upload can still exit with success, so read the answer itself.
result=$(plutil -extract status raw "$work/result.json" 2>/dev/null || echo "no answer")
if [[ "$result" != Accepted ]]; then
  echo "Not notarized: $result" >&2
  if id=$(plutil -extract id raw "$work/result.json" 2>/dev/null); then
    xcrun notarytool log "$id" --keychain-profile "$profile" >&2 || true
  else cat "$work/result.json" >&2; fi
  exit 1
fi
xcrun stapler staple "$item"
