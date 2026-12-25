#!/bin/bash
# Builds the Rust core for macOS, iOS and the iOS Simulator, plus the Swift bindings.
set -euo pipefail
cd "$(dirname "$0")/../core"
mkdir -p ../build
export MACOSX_DEPLOYMENT_TARGET=15.0 IPHONEOS_DEPLOYMENT_TARGET=18.0
TARGETS=(aarch64-apple-darwin aarch64-apple-ios aarch64-apple-ios-sim)
# One invocation lets cargo compile all three in parallel.
cargo build --release --lib "${TARGETS[@]/#/--target=}"

OUT=../build/core
rm -rf "$OUT" ../build/NotedCore.xcframework
mkdir -p "$OUT/headers/noted_coreFFI" ../apps/Shared/Generated
cargo run --quiet --features bindgen --bin uniffi-bindgen -- generate \
  --library ../build/target/aarch64-apple-darwin/release/libnoted_core.a --language swift --no-format --out-dir "$OUT/swift"
cp "$OUT/swift/noted_core.swift" ../apps/Shared/Generated/
cp "$OUT/swift/noted_coreFFI.h" "$OUT/headers/noted_coreFFI/"
cp "$OUT/swift/noted_coreFFI.modulemap" "$OUT/headers/noted_coreFFI/module.modulemap"

ARGS=()
for t in "${TARGETS[@]}"; do ARGS+=(-library "../build/target/$t/release/libnoted_core.a" -headers "$OUT/headers"); done
xcodebuild -create-xcframework "${ARGS[@]}" -output ../build/NotedCore.xcframework
