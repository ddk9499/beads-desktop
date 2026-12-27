#!/bin/bash
# The step "Open pull request" of update-tool.yml: commits the new version of a tool, which is already pinned here, and
# opens the pull request.
#
# A new bd may need a person: another schema, SQL that the app doesn't expect from it, or licences that could not be
# collected. Then the pull request is a draft that says so. Tests that fail for any other reason stop the update here.
#
# From this job: TOOL, REPOSITORY (of the tool), OLD and VERSION.
#
# From the job that ran the new tool: TESTS and LICENCES (outcomes of these steps), OLD_SCHEMA and NEW_SCHEMA (that bd
# writes), SHA256 (of the tested release), and the folder REPORT with test.log and, for bd, licences.log and
# bd-libraries-LICENSES.txt. A malicious tool can forge all of it. So it is only checked, quoted, or copied as a text for
# a person to review, and never run. Tests: test-open-update-pr.sh.
set -euo pipefail
export LC_ALL=C.UTF-8
fetch="scripts/fetch-$TOOL.sh"
branch="deps/$TOOL-$VERSION"
body="$RUNNER_TEMP/body.md"
tests="$RUNNER_TEMP/test.log"
licences="bd-libraries-LICENSES.txt"

# Names the field or file, but doesn't repeat it: GitHub takes some lines of the output for commands.
refuse() {
  echo "::error::The report of the test job is not as expected ($1): no pull request."
  exit 1
}
# Without bytes that are not UTF-8 (cut and sed on macOS stop at them) and without control characters except tabs and line
# ends: grep takes a text with zero bytes for a binary file, and bash drops them, which would join what they separate.
# iconv reports what it leaves out as a failure.
readable() { { iconv -c -f UTF-8 -t UTF-8 || true; } | LC_ALL=C tr -d '\000-\010\013\014\016-\037\177'; }
# Text from a log, so that it can't be taken for Markdown: no line of it ends the quote.
quote() {
  printf '\n~~~~\n'
  # By bytes, so that the quotes can't fill the pull request. This may leave half a character, which `readable` drops.
  LC_ALL=C cut -b1-600 | readable | sed 's/~~~~/~~~ ~/g' | awk 'NR <= 40; END { if (NR > 40) print "… and " NR - 40 " more" }'
  printf '~~~~\n'
}

# A link could lead to any file of this job, such as the saved token.
[ -z "$(find "$REPORT" ! -type f ! -type d)" ] || refuse links
case "$TESTS" in success | failure) ;; *) refuse TESTS ;; esac
case "$TOOL $LICENCES" in "bd success" | "bd failure" | "dolt skipped") ;; *) refuse LICENCES ;; esac
[[ $OLD_SCHEMA =~ ^[0-9]{1,6}$ ]] || refuse OLD_SCHEMA
[[ $NEW_SCHEMA =~ ^[0-9]{1,6}$ ]] || refuse NEW_SCHEMA
# Otherwise the release was replaced after the tests.
[ "$SHA256" = "$(sed -n 's/^[A-Z]*_SHA256="\([0-9a-f]*\)".*/\1/p' "$fetch")" ] || refuse SHA256
[ -f "$REPORT/test.log" ] || refuse test.log
[ "$LICENCES" != failure ] || [ -f "$REPORT/licences.log" ] || refuse licences.log
[ "$LICENCES" != success ] || [ -f "$REPORT/$licences" ] || refuse "$licences"
readable < "$REPORT/test.log" > "$tests"

sql="$(grep -Eo 'not (in the allow-list|created by this bd): .*' "$tests" | sort -u || true)"
if [ "$TESTS" = failure ] && [ "$OLD_SCHEMA" = "$NEW_SCHEMA" ] && [ -z "$sql" ]; then
  echo "::error::Tests fail with $TOOL $VERSION, and not because of a new schema or new SQL: no pull request."
  exit 1
fi

decide=""
if [ -n "$sql" ]; then
  decide+="
### Step 2: SQL that the app doesn't expect from bd

The app refuses to edit projects with SQL that is not in the allow-list.
$(quote <<< "$sql")
"
fi
if [ "$LICENCES" = failure ]; then
  decide+="
### Step 3: the licences of the libraries are not collected

\`scripts/collect-bd-licenses.sh\` ended with:
$(tail -20 "$REPORT/licences.log" | readable | quote)
"
fi
if [ "$OLD_SCHEMA" != "$NEW_SCHEMA" ]; then
  decide+="
### Step 4: a new schema, $OLD_SCHEMA → $NEW_SCHEMA

With this \`bd\` the app edits only projects at schema $NEW_SCHEMA. Projects still at $OLD_SCHEMA become read-only for users until
they upgrade them.
"
fi

{
  echo "Bumps the bundled $TOOL from **$OLD** to **$VERSION** ([release notes](https://github.com/$REPOSITORY/releases/tag/v$VERSION))."
  if [ -n "$decide" ]; then
    echo
    echo "## To decide before merging"
    echo
    echo "The steps are those of [Updating bd](https://github.com/$GITHUB_REPOSITORY/blob/main/README.md#updating-bd) in the README."
    echo "CI fails until they are done."
    echo "$decide"
    echo "## What was checked"
  fi
  echo
  sed -n 's/^[A-Z]*_SHA256="\(.*\)" *# \(.*\)$/- `\2` sha256: `\1`/p' "$fetch"
  if [ "$TESTS" = failure ]; then
    echo "- Tests fail ([log](https://github.com/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID)):"
    sed -nE '/Test run with/d; s/^✘ Test (.*) failed after .*/\1/p' "$tests" | sort -u | quote
    echo
  else
    # Only numbers from the log: this line is not quoted.
    known='✔ Test run with [0-9]{1,6} tests?( in [0-9]{1,6} suites?)? passed after [0-9.]{1,12} seconds\.'
    summary="$(grep -Eo "$known" "$tests" | tail -1 || true)"
    echo "- Tests: ${summary:-passed}"
    echo "- The tests include writing one working copy with the bundled \`dolt\` and \`bd\` in turns."
  fi
  if [ "$TOOL" = bd ] && [ "$OLD_SCHEMA" = "$NEW_SCHEMA" ]; then echo "- It writes schema $NEW_SCHEMA, like the old one."; fi
  if [ "$LICENCES" = success ]; then echo "- The licences of its libraries are collected again."; fi
  if [ "$LICENCES" != failure ]; then echo "- Debug app builds and embeds the new binary."; fi
  echo
  case "$TOOL" in
    dolt)
      echo "Before merging: skim the release notes for storage-format changes (the app checks the manifest"
      echo "format \`5:__DOLT__\` in \`SnapshotStore.supportedManifest\`)." ;;
    bd)
      echo "Before merging: skim the release notes for changes of the commands that the app runs (\`update\`, \`close\`,"
      echo "\`reopen\`, \`defer\`, \`undefer\`, \`unclaim\`: see \`EditRules.swift\`), and check that the licences added by hand in"
      echo "\`scripts/collect-bd-licenses.sh\` (zstd, for example) are still those of the versions in this \`bd\`." ;;
  esac
  echo "Users get it with the next app release; release right away only for an urgent fix."
} > "$body"
# GitHub takes at most 65536 characters, which are never more than the bytes. Later it would be too late: the pushed branch
# would stay behind without a pull request, and stop the next runs.
[ "$(wc -c < "$body")" -le 65536 ] || refuse "too long"

git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
git switch -c "$branch"
git add "$fetch"
if [ "$LICENCES" = success ]; then
  cp "$REPORT/$licences" "Resources/Licenses/$licences"
  git add "Resources/Licenses/$licences"
fi
git commit -m "Bump bundled $TOOL from $OLD to $VERSION"
git push origin "$branch"
# Assigned to the repository owner so it shows up in their "Assigned" list and notifications.
gh pr create --base main --head "$branch" --title "Bump bundled $TOOL to $VERSION" --body-file "$body" \
  --assignee "$GITHUB_REPOSITORY_OWNER" ${decide:+--draft}
# PRs opened with GITHUB_TOKEN don't trigger other workflows; start CI explicitly so the
# required "Tests and build" check shows up on the PR.
gh workflow run ci.yml --ref "$branch"
