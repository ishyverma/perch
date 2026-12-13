#!/bin/bash
# Runs the tests. With only the Command Line Tools, Swift needs help finding its test plugin.
set -euo pipefail
cd "$(dirname "$0")"
tools=/Library/Developer/CommandLineTools
flags=()
if [[ "$(xcode-select -p)" == "$tools" ]]; then
  export SDKROOT="$tools/SDKs/MacOSX26.sdk"
  frameworks="$tools/Library/Developer/Frameworks"
  flags=(-Xswiftc -plugin-path -Xswiftc "$tools/usr/lib/swift/host/plugins/testing"
         -Xswiftc -F -Xswiftc "$frameworks" -Xlinker -F -Xlinker "$frameworks"
         -Xlinker -rpath -Xlinker "$frameworks" -Xlinker -rpath -Xlinker "$tools/Library/Developer/usr/lib")
fi
scripts/config.sh
swift test ${flags[@]+"${flags[@]}"}
scripts/test-status.sh
