#!/bin/bash
# Fetches the two MIT-licensed renderers used for formulas and diagrams. They run offline inside the app.
set -euo pipefail
cd "$(dirname "$0")/.."
DEST=apps/Shared/Web
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
mkdir -p "$DEST/fonts"
get() { # name version folder sha512
  curl -fsSL "https://registry.npmjs.org/$1/-/$1-$2.tgz" -o "$TMP/$3.tgz"
  [ "$(openssl dgst -sha512 -binary "$TMP/$3.tgz" | base64 | tr -d '\n')" = "$4" ] || { echo "$1: checksum mismatch" >&2; exit 1; }
  mkdir "$TMP/$3"; tar -xzf "$TMP/$3.tgz" -C "$TMP/$3"
}
get katex 0.16.22 k XCHRdUw4lf3SKBaJe4EvgqIuWwkPSo9XoeO8GjQW94Bp7TWv9hNhzZjZ+OH9yf1UmLygb7DIT5GSFQiyt16zYg== &
A=$!
get mermaid 11.12.0 m ZudVx73BwrMJfCFmSSJT84y6u5brEoV8DOItdHomNLz32uBjNrelm7mg95X7g+C6UoQH/W6mBLGDEDv73JdxBg== &
wait $A; wait $!
cp "$TMP"/k/package/dist/katex.min.{js,css} "$DEST/"
cp "$TMP"/k/package/dist/fonts/*.woff2 "$DEST/fonts/"
cp "$TMP/m/package/dist/mermaid.min.js" "$DEST/"
cp "$TMP/k/package/LICENSE" "$DEST/LICENSE-katex.txt"; cp "$TMP/m/package/LICENSE" "$DEST/LICENSE-mermaid.txt"
