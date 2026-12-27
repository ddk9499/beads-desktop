#!/bin/bash
# Tests of scripts/fetch-dolt.sh and scripts/fetch-bd.sh, with a stand-in for curl and releases made here. Above all,
# they never run what they fetch: the release job calls them next to the signing certificate. Needs no network; runs on
# macOS and Linux, and in the job "Update scripts" of ci.yml.
#
#   .github/scripts/test-fetch-tools.sh           all cases, for both tools
#   .github/scripts/test-fetch-tools.sh <case>    one of them
set -euo pipefail
SCRIPTS="$(cd "$(dirname "$0")/../../scripts" && pwd)"
ALL="$(mktemp -d)"; trap 'rm -rf "$ALL"' EXIT

mkdir "$ALL/bin"
cat > "$ALL/bin/curl" <<'END'
#!/bin/bash
# Notes the call, and "downloads" the release of the case.
echo "$*" >> "$CASE/curl.log"
while [ $# -gt 0 ]; do
  if [ "$1" = -o ]; then cp "$CASE/release.tar.gz" "$2"; fi
  shift
done
END
chmod +x "$ALL/bin/curl"
export PATH="$ALL/bin:$PATH"

# program <version>: a tool that reports this version, and leaves a trace when it runs.
program() { printf '#!/bin/sh\ntouch "%s/ran"\necho "%s version %s (test)"\n' "$CASE" "$TOOL" "$1"; }
# release <version>: what curl downloads from now on.
release() {
  local files="$CASE/files.$1"
  case "$TOOL" in
    dolt) mkdir -p "$files/dolt-darwin-arm64/bin"; at="dolt-darwin-arm64/bin/dolt" text="dolt-darwin-arm64/LICENSES" ;;
    bd) mkdir -p "$files"; at="bd" text="LICENSE" ;;
  esac
  program "$1" > "$files/$at"; chmod +x "$files/$at"
  echo "licence of $1" > "$files/$text"
  (cd "$files" && tar -czf "$CASE/release.tar.gz" -- *)
}
# pin <version>: as scripts/update-<tool>.sh does, with the sha256 of the current release.
pin() {
  sha="$(shasum -a 256 "$CASE/release.tar.gz" | cut -d ' ' -f 1)"
  sed -i.bak -e "s/^\([A-Z]*_VERSION\)=\".*\"/\1=\"$1\"/" -e "s/^\([A-Z]*_SHA256\)=\"[0-9a-f]*\"/\1=\"$sha\"/" "$FETCH"
}
new_case() {
  export CASE; CASE="$(mktemp -d "$ALL/case.XXXXXX")"
  mkdir "$CASE/scripts"; cp "$SCRIPTS/fetch-$TOOL.sh" "$CASE/scripts/"
  FETCH="$CASE/scripts/fetch-$TOOL.sh" OUT="$CASE/Vendor/$TOOL"
  case "$TOOL" in dolt) licence="$OUT/LICENSES" ;; bd) licence="$OUT/LICENSE" ;; esac
  release 1.0.0; pin 1.0.0
}

fail() { echo "    $1"; exit 1; }
run() { status=0; "$FETCH" > "$CASE/output" 2>&1 || status=$?; [ ! -e "$CASE/ran" ] || fail "ran $TOOL"; }
downloads() { [ "$(cat "$CASE/curl.log" 2>/dev/null | wc -l | tr -d ' ')" = "$1" ] || fail "not $1 downloads"; }
# has <version>: complete, and exactly that release.
has() {
  [ $status = 0 ] || fail "ended with $status: $(tail -3 "$CASE/output")"
  program "$1" | cmp -s - "$OUT/$TOOL" || fail "Vendor/ has another $TOOL"
  [ -x "$OUT/$TOOL" ] || fail "$TOOL is not executable"
  [ "$(cat "$licence")" = "licence of $1" ] || fail "Vendor/ has another licence"
}

case_first() { new_case; run; has 1.0.0; downloads 1; grep -q "/v1.0.0/" "$CASE/curl.log" || fail "another address"; }
case_again() {
  new_case; run; run; has 1.0.0; downloads 1
  grep -qxF "$TOOL 1.0.0 already present" "$CASE/output" || fail "says: $(cat "$CASE/output")"
}
case_new_version() { new_case; run; release 1.1.0; pin 1.1.0; run; has 1.1.0; downloads 2; }
# The same version, but released again: only the sha256 differs.
case_new_sha256() {
  new_case; run
  touch "$CASE/files.1.0.0/more"; (cd "$CASE/files.1.0.0" && tar -czf "$CASE/release.tar.gz" -- *); pin 1.0.0
  run; has 1.0.0; downloads 2
}
case_program_replaced() {
  new_case; run; { program 1.0.0; echo "# changed"; } > "$OUT/$TOOL"
  run; has 1.0.0; downloads 2
}
case_program_missing() { new_case; run; rm "$OUT/$TOOL"; run; has 1.0.0; downloads 2; }
case_not_executable() { new_case; run; chmod -x "$OUT/$TOOL"; run; has 1.0.0; downloads 2; }
# Also what an interrupted run leaves behind.
case_licence_changed() { new_case; run; echo "half a" > "$licence"; run; has 1.0.0; downloads 2; }
case_licence_missing() { new_case; run; rm "$licence"; run; has 1.0.0; downloads 2; }
# Fetched by an earlier version of the script, which asked the program for its version.
case_without_a_note() {
  new_case; mkdir -p "$OUT"; program 1.0.0 > "$OUT/$TOOL"; chmod +x "$OUT/$TOOL"; echo "licence of 1.0.0" > "$licence"
  run; has 1.0.0; downloads 1
}
case_wrong_sha256() {
  new_case; run; release 1.1.0; pin 1.1.0; release 1.2.0 # so it is not the pinned file any more
  run; [ $status != 0 ] || fail "accepts another file"
  status=0; has 1.0.0
}

cases="${1:-$(declare -F | sed -n 's/^declare -f case_//p')}"
count=0 failed=0
for TOOL in dolt bd; do
  for name in $cases; do
    # Not in the condition of an `if`: there, `set -e` has no effect.
    set +e; ( set -e; "case_$name" ); status=$?; set -e
    count=$((count + 1))
    if [ $status = 0 ]; then echo "ok      $TOOL $name"; else echo "FAILED  $TOOL $name"; failed=$((failed + 1)); fi
  done
done
echo "$count cases, $failed failed"
[ $failed = 0 ]
