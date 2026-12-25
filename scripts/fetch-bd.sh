#!/bin/sh
# Downloads the pinned bd (beads) release into Vendor/bd/bd and verifies its checksum.
set -eu
BD_VERSION="1.4.2"
BD_SHA256="78456b1e8db1f77033b36237adcb77212c68882d57148eae7d530af0758e7673"  # beads_1.4.2_darwin_arm64.tar.gz
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/Vendor/bd"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/home" "$TMP/cwd" "$TMP/unpacked"
# bd writes settings and a usage-metrics queue into HOME and looks for a beads workspace around the current
# directory: give it empty ones and metrics off, so asking for its version touches nothing of the caller's.
bd_version() {
  (cd "$TMP/cwd" && env -i HOME="$TMP/home" PATH=/usr/bin:/bin BD_DISABLE_METRICS=1 DO_NOT_TRACK=1 "$OUT/bd" version)
}
if [ -x "$OUT/bd" ] && [ -f "$OUT/LICENSE" ] && bd_version 2>/dev/null | grep -qF "bd version $BD_VERSION "; then
  echo "bd $BD_VERSION already present"; exit 0
fi
curl -fsSL -o "$TMP/bd.tar.gz" "https://github.com/gastownhall/beads/releases/download/v${BD_VERSION}/beads_${BD_VERSION}_darwin_arm64.tar.gz"
echo "$BD_SHA256  $TMP/bd.tar.gz" | shasum -a 256 -c -
tar -xzf "$TMP/bd.tar.gz" -C "$TMP/unpacked"
mkdir -p "$OUT"
install -m 0755 "$TMP/unpacked/bd" "$OUT/bd"
install -m 0644 "$TMP/unpacked/LICENSE" "$OUT/LICENSE"
bd_version
