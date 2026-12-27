#!/bin/sh
# Downloads the pinned dolt release into Vendor/dolt/dolt and verifies its checksum. Never runs it: the release job calls
# this script next to the signing certificate. Tests: .github/scripts/test-fetch-tools.sh.
set -eu
DOLT_VERSION="2.8.4"
DOLT_SHA256="88ff2609831cbba73b25d26b6ce72ce77f7b128ee90f955c75a7db0213d9791a"  # dolt-darwin-arm64.tar.gz
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/Vendor/dolt"
# Written last: the sha256 of the release that Vendor/ comes from, of the program and of the licence.
NOTE="$OUT/fetched"
note() { echo "$DOLT_SHA256"; shasum -a 256 "$OUT/dolt" "$OUT/LICENSES" | cut -d ' ' -f 1; }
if [ -x "$OUT/dolt" ] && [ -f "$OUT/LICENSES" ] && [ -f "$NOTE" ] && [ "$(cat "$NOTE")" = "$(note)" ]; then
  echo "dolt $DOLT_VERSION already present"; exit 0
fi
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
curl -fsSL -o "$TMP/dolt.tar.gz" "https://github.com/dolthub/dolt/releases/download/v${DOLT_VERSION}/dolt-darwin-arm64.tar.gz"
echo "$DOLT_SHA256  $TMP/dolt.tar.gz" | shasum -a 256 -c -
tar -xzf "$TMP/dolt.tar.gz" -C "$TMP"
mkdir -p "$OUT"
install -m 0755 "$TMP/dolt-darwin-arm64/bin/dolt" "$OUT/dolt"
cp "$TMP/dolt-darwin-arm64/LICENSES" "$OUT/LICENSES"
note > "$NOTE"
echo "dolt $DOLT_VERSION fetched"
