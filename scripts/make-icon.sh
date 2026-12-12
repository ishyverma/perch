#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
sdk26=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk
if [[ "$(xcode-select -p)" == */CommandLineTools && -d "$sdk26" ]]; then export SDKROOT="$sdk26"; fi
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
mkdir "$work/AppIcon.iconset"
swiftc -o "$work/draw" scripts/make-icon.swift
"$work/draw" "$work/AppIcon.iconset"
iconutil -c icns "$work/AppIcon.iconset" -o Resources/AppIcon.icns
