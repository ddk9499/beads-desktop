#!/bin/sh
# Downloads the pinned bd (beads) release into Vendor/bd/bd and verifies its checksum. Never runs it: the release job
# calls this script next to the signing certificate. Tests: .github/scripts/test-fetch-tools.sh.
set -eu
BD_VERSION="1.4.2"
BD_SHA256="78456b1e8db1f77033b36237adcb77212c68882d57148eae7d530af0758e7673"  # beads_1.4.2_darwin_arm64.tar.gz
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/Vendor/bd"
# Written last: the sha256 of the release that Vendor/ comes from, of the program and of the licence.
NOTE="$OUT/fetched"
note() { echo "$BD_SHA256"; shasum -a 256 "$OUT/bd" "$OUT/LICENSE" | cut -d ' ' -f 1; }
if [ -x "$OUT/bd" ] && [ -f "$OUT/LICENSE" ] && [ -f "$NOTE" ] && [ "$(cat "$NOTE")" = "$(note)" ]; then
  echo "bd $BD_VERSION already present"; exit 0
fi
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/unpacked"
curl -fsSL -o "$TMP/bd.tar.gz" "https://github.com/gastownhall/beads/releases/download/v${BD_VERSION}/beads_${BD_VERSION}_darwin_arm64.tar.gz"
echo "$BD_SHA256  $TMP/bd.tar.gz" | shasum -a 256 -c -
tar -xzf "$TMP/bd.tar.gz" -C "$TMP/unpacked"
mkdir -p "$OUT"
install -m 0755 "$TMP/unpacked/bd" "$OUT/bd"
install -m 0644 "$TMP/unpacked/LICENSE" "$OUT/LICENSE"
note > "$NOTE"
echo "bd $BD_VERSION fetched"
