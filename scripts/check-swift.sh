#!/bin/bash
# Type-checks both apps without building them. Much faster than a full build.
set -uo pipefail
cd "$(dirname "$0")/.."
check() { # sdk target slice folder
  xcrun --sdk "$1" swiftc -typecheck -swift-version 5 -target "$2" -I "build/NotedCore.xcframework/$3/Headers/noted_coreFFI" \
    $(find apps/Shared "apps/$4" -name '*.swift') 2>&1 | grep -E 'error:' | grep -v '`-' | sort -u | head -40
  echo "$4 checked"
}
check macosx arm64-apple-macos15.0 macos-arm64 macOS & check iphonesimulator arm64-apple-ios18.0-simulator ios-arm64-simulator iOS & wait
