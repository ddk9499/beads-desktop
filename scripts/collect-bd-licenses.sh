#!/bin/sh
# Collects the licences of the libraries in the pinned bd into Resources/Licenses/bd-libraries-LICENSES.txt, which ships
# with the app. Run it after changing the version in scripts/fetch-bd.sh; the build fails until then.
#
# Needs Go (`brew install go`), only to read the list of modules in the binary and to download exactly those.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BD="$ROOT/Vendor/bd/bd"
OUT="$ROOT/Resources/Licenses/bd-libraries-LICENSES.txt"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export GOPATH="$TMP/go" GOENV=off GOTOOLCHAIN=local GOFLAGS=-modcacherw
fail() { echo "error: $1" >&2; exit 1; }
command -v go >/dev/null || fail "go is missing (brew install go)"

"$ROOT/scripts/fetch-bd.sh"
VERSION="$(sed -n 's/^BD_VERSION="\(.*\)"/\1/p' "$ROOT/scripts/fetch-bd.sh")"
go version -m "$BD" > "$TMP/info"
GO_VERSION="$(sed -n '1s/.*: //p' "$TMP/info")"
awk '$1 == "=>"' "$TMP/info" | grep -q . && fail "bd replaces a module, which this script doesn't know how to follow"
awk '$1 == "dep" { print $2, $3, $4 }' "$TMP/info" | LC_ALL=C sort > "$TMP/modules"
[ -s "$TMP/modules" ] || fail "no modules found in $BD"

# One process for many modules, and a few of them at once. Lines: path, version, checksum, folder.
mkdir "$TMP/work" "$TMP/texts" "$TMP/owners"
(cd "$TMP/work" && awk '{ print $1 "@" $2 }' "$TMP/modules" | xargs -P 8 -n 30 sh -c 'go mod download -json "$@" > "$(mktemp ./XXXXXX)"' sh)
cat "$TMP"/work/* | awk -F '"' '
  $2 == "Path" { path = $4 } $2 == "Version" { version = $4 } $2 == "Dir" { dir = $4 }
  $2 == "Sum" { print path, version, $4, dir }' | LC_ALL=C sort > "$TMP/downloaded"
cut -d ' ' -f 1-3 "$TMP/downloaded" | cmp -s - "$TMP/modules" || fail "the downloaded modules are not the ones in bd"

# add <owner> <file>: equal texts are printed once, after the names of everything they belong to.
add() {
  hash="$(shasum -a 256 "$2" | cut -d ' ' -f 1)"
  [ -f "$TMP/texts/$hash" ] || { cp "$2" "$TMP/texts/$hash"; echo "$hash" >> "$TMP/order"; }
  echo "$1" >> "$TMP/owners/$hash"
}
# add_url <owner> <sha256> <url>
add_url() {
  curl -fsSL -o "$TMP/text" "$3"
  [ "$(shasum -a 256 "$TMP/text" | cut -d ' ' -f 1)" = "$2" ] || fail "$3 has changed: $(shasum -a 256 "$TMP/text")"
  add "$1" "$TMP/text"
}

# What the list of modules doesn't show. A new version of bd or Go may need other versions here.
add_url "Go standard library and runtime, $GO_VERSION" 911f8f5782931320f5b8d1160a76365b83aea6447ee6c04fa6d5591467db9dad \
  "https://raw.githubusercontent.com/golang/go/$GO_VERSION/LICENSE"
add_url "Go standard library and runtime, $GO_VERSION (PATENTS)" 96f408bfae65bf137fc2525d3ecb030271c50c1e90799f87abf8846d8dd505cc \
  "https://raw.githubusercontent.com/golang/go/$GO_VERSION/PATENTS"
add_url "zstd 1.5.6, in github.com/dolthub/gozstd" 7055266497633c9025b777c78eb7235af13922117480ed5c674677adc381c9d8 \
  "https://raw.githubusercontent.com/facebook/zstd/v1.5.6/LICENSE"
# The licence came to its repository after the version in bd.
add_url "github.com/dolthub/eventkit" c71d239df91726fc519c6eb72d318ec65820627232b2f796219e87dcf35d0ab4 \
  "https://raw.githubusercontent.com/dolthub/eventkit/4c64d587ef68c533f4794fa10eab674fd72a9882/LICENSE"
# The LGPL adds to it, and wants both to be there.
add_url "GNU GPL, which the licence of github.com/dolthub/fslock refers to" fb981668c18a279e285fc4d83fba1e836cc84dd4daa73c9697d3cfd2d8aca6e0 \
  "https://raw.githubusercontent.com/spdx/license-list-data/v3.29.0/text/GPL-3.0-only.txt"

while read -r path version _ dir; do
  found=no
  # In a subfolder, only if bd contains code from there.
  (cd "$dir" && find . -type f ! -name '*.go' ! -name '*.sh' ! -name '*.yml' | LC_ALL=C sort |
    grep -iE '/([^/]*[-_])?(licen[cs]es?|copying|notice|patents|copyright|unlicense|authors|credits)([-._][^/]*)?$' || true) > "$TMP/files"
  while read -r file; do
    file="${file#./}"
    case "$file" in
      */*) LC_ALL=C grep -aqF -e "$path/${file%/*}." -e "$path/${file%/*}/" "$BD" || continue ;;
      *) found=yes ;;
    esac
    add "$path $version ($file)" "$dir/$file"
  done < "$TMP/files"
  [ $found = yes ] || [ "$path" = github.com/dolthub/eventkit ] || fail "$path has no licence file: look for it and add it above"
done < "$TMP/downloaded"

mkdir -p "$(dirname "$OUT")"
{
  echo "Licences of the libraries in bd $VERSION, collected by scripts/collect-bd-licenses.sh."
  echo "The source of a library is at its address, in the version given here."
  while read -r hash; do
    printf '\n%s\n' "================================================================================"
    cat "$TMP/owners/$hash"
    printf '%s\n\n' "================================================================================"
    cat "$TMP/texts/$hash"
  done < "$TMP/order"
} > "$OUT"
echo "$(wc -l < "$TMP/modules" | tr -d ' ') modules, $(wc -l < "$TMP/order" | tr -d ' ') texts: $OUT"
