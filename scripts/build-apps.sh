#!/bin/bash
# Generates the Xcode project and builds both apps in parallel. Usage: build-apps.sh [Debug|Release]
set -uo pipefail
cd "$(dirname "$0")/.."
CONF=${1:-Debug}
mkdir -p build || exit 1
# build 可以是指向别处的链接;Xcode 需要真实路径。
OUT=$(cd build && pwd -P)
xcodegen generate --quiet
one() { # scheme destination name
  xcodebuild -project Noted.xcodeproj -scheme "$1" -configuration "$CONF" -destination "$2" \
    -derivedDataPath "$OUT/$3" build > "build/$3.log" 2>&1
  local r=$?
  grep -E "error:|warning: .*(apps/|deprecated)" "build/$3.log" | sort -u | head -40
  [ $r = 0 ] && echo "$3: ok" || echo "$3: FAILED (see build/$3.log)"
  return $r
}
one Noted-macOS "platform=macOS,arch=arm64" mac & A=$!
one Noted-iOS "generic/platform=iOS Simulator" ios & B=$!
wait $A; RA=$?; wait $B; RB=$?
exit $((RA + RB))
