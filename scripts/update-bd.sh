#!/bin/sh
# Pins a new bd release: downloads beads_<version>_darwin_arm64.tar.gz from GitHub, compares its sha256 with the
# release's checksums.txt, records it in scripts/fetch-bd.sh and fetches bd into Vendor/bd/. What to do afterwards is in
# the README, section "Updating bd".
#
#   scripts/update-bd.sh 1.4.2               (or v1.4.2)
#   scripts/update-bd.sh --pin-only 1.4.2    records the version and the sha256, but doesn't fetch or run bd
#
# --pin-only is for the job that opens the update pull request: it holds a write token, so the new bd must not run
# there.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PIN_ONLY=NO
if [ "${1:-}" = --pin-only ]; then PIN_ONLY=YES; shift; fi
VERSION="${1:-}"
VERSION="${VERSION#v}"
printf '%s' "$VERSION" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || { echo "usage: scripts/update-bd.sh [--pin-only] <version, e.g. 1.4.2>" >&2; exit 2; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
ASSET="beads_${VERSION}_darwin_arm64.tar.gz"
RELEASE="https://github.com/gastownhall/beads/releases/download/v${VERSION}"
curl -fsSL -o "$TMP/bd.tar.gz" "$RELEASE/$ASSET"
curl -fsSL -o "$TMP/checksums.txt" "$RELEASE/checksums.txt"
SHA="$(shasum -a 256 "$TMP/bd.tar.gz" | cut -d' ' -f1)"
grep -qxF "$SHA  $ASSET" "$TMP/checksums.txt" || { echo "sha256 $SHA of $ASSET is not the one in checksums.txt" >&2; exit 1; }

FILE="$ROOT/scripts/fetch-bd.sh"
sed -i.bak -e "s/^BD_VERSION=\".*\"/BD_VERSION=\"$VERSION\"/" \
           -e "s/^BD_SHA256=\".*/BD_SHA256=\"$SHA\"  # $ASSET/" "$FILE"
rm -f "$FILE.bak"
grep -q "^BD_VERSION=\"$VERSION\"" "$FILE" && grep -q "^BD_SHA256=\"$SHA\"" "$FILE" \
  || { echo "failed to update $FILE" >&2; exit 1; }

[ "$PIN_ONLY" = YES ] || "$ROOT/scripts/fetch-bd.sh"
echo "bd pinned to $VERSION (sha256 $SHA)"
