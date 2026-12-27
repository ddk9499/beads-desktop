#!/bin/bash
# Tests of open-update-pr.sh, with a stand-in for gh, a repository in a temporary folder and forged reports. Needs only
# git; runs on macOS and Linux, and in the job "Update scripts" of ci.yml.
#
#   .github/scripts/test-open-update-pr.sh           all cases
#   .github/scripts/test-open-update-pr.sh <case>    one of them
set -euo pipefail
SCRIPT="$(cd "$(dirname "$0")" && pwd)/open-update-pr.sh"
ALL="$(mktemp -d)"; trap 'rm -rf "$ALL"' EXIT
SHA_OLD="$(printf '%064d' 1)"; SHA_NEW="$(printf '%064d' 2)"
# Nothing of the caller's git settings (signing, hooks, a default branch).
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

mkdir "$ALL/bin"
cat > "$ALL/bin/gh" <<'EOF'
#!/bin/bash
# Notes the call, and keeps the text of the pull request.
echo "$*" >> "$CASE/gh.log"
while [ $# -gt 0 ]; do
  if [ "$1" = --body-file ]; then cp "$2" "$CASE/body.md"; fi
  shift
done
EOF
chmod +x "$ALL/bin/gh"
export PATH="$ALL/bin:$PATH"
[ "$(command -v gh)" = "$ALL/bin/gh" ] || { echo "the real gh would be called" >&2; exit 1; }

# new_case <tool>: a checkout with the new version pinned, its remote, and the report of an update without surprises.
new_case() {
  export TOOL="$1" CASE RUNNER_TEMP REPORT
  CASE="$(mktemp -d "$ALL/case.XXXXXX")"
  RUNNER_TEMP="$CASE/temp" REPORT="$CASE/temp/report"
  export GITHUB_REPOSITORY=owner/app GITHUB_REPOSITORY_OWNER=owner GITHUB_RUN_ID=1
  export TESTS=success OLD_SCHEMA=74 NEW_SCHEMA=74 SHA256="$SHA_NEW"
  case "$TOOL" in
    dolt) export REPOSITORY=dolthub/dolt OLD=1.0.0 VERSION=1.1.0 LICENCES=skipped; name=DOLT asset=dolt.tar.gz ;;
    bd) export REPOSITORY=gastownhall/beads OLD=1.4.2 VERSION=1.4.3 LICENCES=success; name=BD asset=beads.tar.gz ;;
  esac
  mkdir -p "$REPORT"
  git init -q --bare "$CASE/origin"
  git init -q "$CASE/work"
  cd "$CASE/work"
  git remote add origin "$CASE/origin"
  mkdir -p scripts Resources/Licenses
  printf '%s_VERSION="%s"\n%s_SHA256="%s"  # %s\n' $name "$OLD" $name "$SHA_OLD" $asset > "scripts/fetch-$TOOL.sh"
  echo "the old licences" > Resources/Licenses/bd-libraries-LICENSES.txt
  git add .
  git -c user.name=test -c user.email=test@example.com commit -qm "Before the update"
  printf '%s_VERSION="%s"\n%s_SHA256="%s"  # %s\n' $name "$VERSION" $name "$SHA_NEW" $asset > "scripts/fetch-$TOOL.sh"
  echo "✔ Test run with 241 tests in 41 suites passed after 321.869 seconds." > "$REPORT/test.log"
  if [ "$TOOL" = bd ]; then
    echo "300 modules, 90 texts" > "$REPORT/licences.log"
    echo "the new licences" > "$REPORT/bd-libraries-LICENSES.txt"
  fi
}

fail() { echo "    $1"; exit 1; }
run() { status=0; "$SCRIPT" > "$CASE/output" 2>&1 || status=$?; }
opens() {
  run
  [ $status = 0 ] || fail "ended with $status: $(tail -3 "$CASE/output")"
  grep -q "^pr create .*--head deps/$TOOL-$VERSION " "$CASE/gh.log" || fail "no pull request"
  grep -qxF "workflow run ci.yml --ref deps/$TOOL-$VERSION" "$CASE/gh.log" || fail "CI is not started"
}
stops() {
  run
  [ $status = 1 ] || fail "ended with $status instead of 1"
  [ ! -e "$CASE/gh.log" ] || fail "called gh: $(cat "$CASE/gh.log")"
}
no_branch() { [ -z "$(git -C "$CASE/origin" branch --list)" ] || fail "pushed a branch"; }
draft() { grep -q '^pr create .*--draft' "$CASE/gh.log" || fail "not a draft"; }
not_draft() { ! grep -q -e --draft "$CASE/gh.log" || fail "a draft"; }
says() { grep -qF -e "$1" "$CASE/body.md" || fail "the text doesn't say: $1"; }
says_not() { ! grep -qF -e "$1" "$CASE/body.md" || fail "the text says: $1"; }
commits() {
  files="$(git -C "$CASE/origin" diff-tree --no-commit-id --name-only -r "deps/$TOOL-$VERSION" | tr '\n' ' ')"
  [ "$files" = "$1 " ] || fail "the commit has: $files"
}
licences() {
  is="$(git -C "$CASE/origin" show "deps/$TOOL-$VERSION:Resources/Licenses/bd-libraries-LICENSES.txt")"
  [ "$is" = "$1" ] || fail "the licences are: $is"
}
# refused <field or file>: names what is wrong, but doesn't repeat it.
refused() {
  stops
  no_branch
  grep -qF "::error::The report of the test job is not as expected ($1): no pull request." "$CASE/output" \
    || fail "the error doesn't name $1: $(tail -3 "$CASE/output")"
  ! grep -qF "::warning::x" "$CASE/output" || fail "repeats a forged value"
}

case_bd() {
  new_case bd; opens; not_draft
  commits "Resources/Licenses/bd-libraries-LICENSES.txt scripts/fetch-bd.sh"
  licences "the new licences"
  says "from **1.4.2** to **1.4.3**"
  says "- \`beads.tar.gz\` sha256: \`$SHA_NEW\`"
  says "- Tests: ✔ Test run with 241 tests in 41 suites passed after 321.869 seconds."
}
case_dolt() {
  new_case dolt; echo "not asked for" > "$REPORT/bd-libraries-LICENSES.txt"
  opens; not_draft; commits "scripts/fetch-dolt.sh"
}
case_new_schema() {
  new_case bd; TESTS=failure NEW_SCHEMA=75
  opens; draft; says "a new schema, 74 → 75"
}
case_new_sql() {
  new_case bd; TESTS=failure; echo "not in the allow-list: CREATE VIEW v" >> "$REPORT/test.log"
  opens; draft; says "not in the allow-list: CREATE VIEW v"
}
case_licences_failed() {
  new_case bd; LICENCES=failure; echo "error: example.com/x has no licence file" >> "$REPORT/licences.log"
  opens; draft; says "error: example.com/x has no licence file"
  commits "scripts/fetch-bd.sh"; licences "the old licences"
}
case_other_failure() { new_case bd; TESTS=failure; stops; no_branch; }

case_refused_tests() { new_case bd; TESTS=passed; refused TESTS; }
case_refused_licences() { new_case bd; LICENCES=skipped; refused LICENCES; }
case_refused_licences_of_dolt() { new_case dolt; LICENCES=success; refused LICENCES; }
case_refused_old_schema() { new_case bd; OLD_SCHEMA=; refused OLD_SCHEMA; }
case_refused_new_schema() { new_case bd; NEW_SCHEMA=$'75\n::warning::x'; refused NEW_SCHEMA; }
case_refused_sha256() { new_case bd; SHA256="$SHA_OLD"; refused SHA256; }
case_refused_no_log() { new_case bd; rm "$REPORT/test.log"; refused test.log; }
case_refused_no_licences() { new_case bd; rm "$REPORT/bd-libraries-LICENSES.txt"; refused bd-libraries-LICENSES.txt; }
case_refused_no_licence_log() { new_case bd; LICENCES=failure; rm "$REPORT/licences.log"; refused licences.log; }
# A link would put a file of the runner into the pull request: the saved token, for example.
case_refused_linked_log() {
  new_case bd; TESTS=failure; mv "$REPORT/test.log" "$CASE/secret"; ln -s "$CASE/secret" "$REPORT/test.log"
  refused links
}
case_refused_linked_licences() {
  new_case bd; echo "a token" > "$CASE/secret"; ln -sf "$CASE/secret" "$REPORT/bd-libraries-LICENSES.txt"
  refused links
}
case_refused_linked_report() {
  new_case bd; mv "$REPORT" "$CASE/elsewhere"; ln -s "$CASE/elsewhere" "$REPORT"
  refused links
}

# failed_test <name>: in the log of a new bd that needs a decision, or there would be no pull request.
failed_test() {
  new_case bd; TESTS=failure NEW_SCHEMA=75
  printf '✘ Test %s failed after 0.1 seconds with 1 issue.\n' "$1" > "$REPORT/test.log"
}
case_markdown() {
  failed_test "one"
  printf '✘ Test %s failed after 0.1 seconds.\n' '~~~~' $'a\r~~~~\r@everyone' '~~~~~~~~' >> "$REPORT/test.log"
  opens; says "@everyone"
  # In Markdown, a line also ends with a carriage return.
  [ "$(tr '\r' '\n' < "$CASE/body.md" | grep -cE '^ {0,3}~{4,} *$')" = 2 ] || fail "the log can close its quote"
}
# bash drops zero bytes, so that the rest of such a line would end the quote.
case_markdown_with_zero_bytes() {
  new_case bd; LICENCES=failure
  printf '~~\0~~\n\n@everyone\n\n~~\0~~\n' > "$REPORT/licences.log"
  opens; says "@everyone"
  [ "$(grep -cE '^ {0,3}~{4,} *$' "$CASE/body.md")" = 2 ] || fail "the log can close its quote"
}
# grep takes a text with a zero byte for a binary file.
case_new_sql_with_zero_bytes() {
  new_case bd; TESTS=failure; printf '\0\nnot in the allow-list: CREATE VIEW v\n' >> "$REPORT/test.log"
  opens; draft; says "not in the allow-list: CREATE VIEW v"
}
case_summary() {
  new_case bd
  echo "✔ Test run with 3 tests in 1 suite passed after 1.0 seconds. @everyone" > "$REPORT/test.log"
  opens; says "- Tests: ✔ Test run with 3 tests in 1 suite passed after 1.0 seconds."; says_not "@everyone"
}
case_summary_with_words() {
  new_case bd
  echo "✔ Test run with a review by the owner merge it now has passed after 1.0 seconds." > "$REPORT/test.log"
  opens; says "- Tests: passed"; says_not "merge it now"
}
case_no_summary() {
  new_case bd; echo "nothing known" > "$REPORT/test.log"
  opens; grep -qx -e "- Tests: passed" "$CASE/body.md" || fail "the text doesn't say that the tests passed"
}
case_bytes() {
  long="a"; for _ in $(seq 700); do long+="é"; done # byte 600 is inside a character
  failed_test "$long"$'\xff'
  opens; says "ééé"
  # Not by the exit status: iconv on macOS also fails on valid texts.
  iconv -c -f UTF-8 -t UTF-8 < "$CASE/body.md" | cmp -s - "$CASE/body.md" || fail "the text is not valid UTF-8"
}
# long_logs <text>: each quote of the pull request gets as many lines as it can have, filled with the text.
long_logs() {
  new_case bd; TESTS=failure LICENCES=failure NEW_SCHEMA=75
  line="$(printf "$1%.0s" $(seq 700))"
  for i in $(seq 50); do
    echo "not in the allow-list: $i $line" >> "$REPORT/test.log"
    echo "✘ Test $i $line failed after 0.1 seconds." >> "$REPORT/test.log"
    echo "$i $line" >> "$REPORT/licences.log"
  done
}
case_long_logs() {
  long_logs "some words "; opens; draft
  [ "$(wc -c < "$CASE/body.md")" -gt 60000 ] || fail "the logs are not as long as they can be"
}
# As long as the others in bytes, whatever `cut` takes for a character.
case_long_logs_with_accents() { long_logs "日本"; opens; draft; }
# GitHub takes 65536 characters at most.
case_longest() {
  new_case bd; opens
  room="$(printf 'x%.0s' $(seq $((65536 - $(wc -c < "$CASE/body.md")))))"
  new_case bd; REPOSITORY+="$room"; opens
  [ "$(wc -c < "$CASE/body.md" | tr -d ' ')" = 65536 ] || fail "not the longest text"
  new_case bd; REPOSITORY+="${room}x"; refused "too long"
}
# The quote makes this text longer: it must be measured after that.
case_too_long() { long_logs "~~~~"; refused "too long"; }
case_branch_exists() {
  new_case bd
  theirs="$(git -c user.name=test -c user.email=test@example.com commit-tree "HEAD^{tree}" -m "Work of a person")"
  git push -q origin "$theirs:refs/heads/deps/bd-1.4.3"
  stops
  [ "$(git -C "$CASE/origin" rev-parse deps/bd-1.4.3)" = "$theirs" ] || fail "the branch has changed"
}

cases="${1:-$(declare -F | sed -n 's/^declare -f case_//p')}"
failed=0
for name in $cases; do
  # Not in the condition of an `if`: there, `set -e` has no effect.
  set +e; ( set -e; "case_$name" ); status=$?; set -e
  if [ $status = 0 ]; then echo "ok      $name"; else echo "FAILED  $name"; failed=$((failed + 1)); fi
done
echo "$(wc -w <<< "$cases" | tr -d ' ') cases, $failed failed"
[ $failed = 0 ]
