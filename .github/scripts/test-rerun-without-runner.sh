#!/bin/bash
# Tests of rerun-without-runner.sh, with stand-ins for gh and sleep: nothing is asked of GitHub, and no time passes.
# Needs only jq; runs on macOS and Linux, and in the job "Update scripts" of ci.yml.
#
#   .github/scripts/test-rerun-without-runner.sh           all cases
#   .github/scripts/test-rerun-without-runner.sh <case>    one of them
set -euo pipefail
SCRIPT="$(cd "$(dirname "$0")" && pwd)/rerun-without-runner.sh"
WORKFLOWS="$(cd "$(dirname "$0")/../workflows" && pwd)"
ALL="$(mktemp -d)"; trap 'rm -rf "$ALL"' EXIT

mkdir "$ALL/bin"
cat > "$ALL/bin/gh" <<'EOF'
#!/bin/bash
# GitHub with one run, 1000. The files of the case: `attempts` has a line for each attempt, how it ends; `attempt` is
# the number of the current one; `event` has started the run; `newer` holds newer runs. The answers have the fields that
# GitHub's API gave for real runs.
set -euo pipefail
echo "$*" >> "$CASE/gh.log"
[ "$1" = api ]; shift
method=GET filter=. path="" only=""
while [ $# -gt 0 ]; do
  case "$1" in
    -X) method="$2"; shift ;;
    --jq) filter="$2"; shift ;;
    -f) case "$2" in event=*) only="${2#event=}" ;; esac; shift ;;
    -*) echo "unknown option $1" >&2; exit 1 ;;
    *) path="$1" ;;
  esac
  shift
done
# As the real one: the answer to a failed request goes to stdout, unfiltered.
broken() {
  if [ "$method" = POST ] && [ -e "$CASE/after-refusal" ]; then mv "$CASE/after-refusal" "$CASE/newer"; fi
  echo '{"message":"Server Error","status":"502"}'; echo "gh: Server Error (HTTP 502)" >&2; exit 1
}
answer() { jq -r "$filter"; }

asked="$CASE/asked.$(cksum <<< "$method $path $filter" | tr -d ' ')"; echo >> "$asked"
case "$(cat "$CASE/trouble" 2>/dev/null)" in
  always) broken ;;
  every-first-time) [ $(($(wc -l < "$asked") % 2)) = 0 ] || broken ;; # and works when asked again
  no-new-attempts) [ "$method" != POST ] || broken ;;
esac

attempt="$(cat "$CASE/attempt")" event="$(cat "$CASE/event")" run="repos/owner/app/actions/runs/1000"
case "$method $path" in
  "GET $run")
    # At first after the request GitHub shows the old attempt, a minute later the new one, and then its end.
    lag="$(cat "$CASE/lag")" status=completed
    [ "$lag" != 2 ] || attempt=$((attempt - 1))
    end="$(sed -n "${attempt}p" "$CASE/attempts")"
    [ "$lag" != 1 ] || status=queued end=""
    case "$end" in no-runner | no-runner-null | tests-fail | tests-hang | mixed) end=failure ;; esac
    jq -n --argjson attempt "$attempt" --arg status "$status" --arg end "$end" --arg event "$event" '{id: 1000,
      run_attempt: $attempt, status: $status, conclusion: (if $end == "" then null else $end end), workflow_id: 7,
      event: $event, head_branch: "feat/a&b=c", head_repository: {id: 5}}' | answer ;;
  "GET $run/jobs")
    case "$(sed -n "${attempt}p" "$CASE/attempts")" in
      no-runner) jobs='[["success", 11], ["skipped", 0], ["cancelled", 0]]' ;;
      no-runner-null) jobs='[["success", 11], ["skipped", null], ["cancelled", null]]' ;;
      tests-fail) jobs='[["success", 11], ["failure", 12]]' ;;
      tests-hang) jobs='[["success", 11], ["cancelled", 12]]' ;;
      mixed) jobs='[["failure", 11], ["cancelled", 0]]' ;;
      cancelled) jobs='[["success", 11], ["cancelled", 0]]' ;;
      success) jobs='[["success", 11], ["success", 12]]' ;;
    esac
    jq -n --argjson jobs "$jobs" '{jobs: ($jobs | map({conclusion: .[0], runner_id: .[1]}))}' | answer ;;
  "GET repos/owner/app/actions/workflows/7/runs")
    jq -n --slurpfile newer "$CASE/newer" --arg event "$event" --arg only "$only" '{workflow_runs: ($newer +
      [{id: 1000, event: $event, head_repository: {id: 5}}, {id: 999, event: $event, head_repository: {id: 5}}]
      | map(select($only == "" or .event == $only)))}' | answer ;;
  "POST $run/rerun-failed-jobs")
    echo "$((attempt + 1))" > "$CASE/attempt"; echo 2 > "$CASE/lag"
    [ ! -e "$CASE/lose-answer" ] || { rm "$CASE/lose-answer"; broken; } ;;
  *) echo "unknown request $method $path" >&2; exit 1 ;;
esac
EOF
cat > "$ALL/bin/sleep" <<'EOF'
#!/bin/bash
# Notes the pause. Meanwhile GitHub goes on, and in a long pause something may happen.
echo "$1" >> "$CASE/sleep.log"
lag="$(cat "$CASE/lag")"; [ "$lag" = 0 ] || echo $((lag - 1)) > "$CASE/lag"
if [ "$1" -gt 60 ] && [ -e "$CASE/meanwhile" ]; then bash "$CASE/meanwhile"; rm "$CASE/meanwhile"; fi
EOF
chmod +x "$ALL/bin/gh" "$ALL/bin/sleep"
export PATH="$ALL/bin:$PATH"
[ "$(command -v gh)" = "$ALL/bin/gh" ] || { echo "the real gh would be called" >&2; exit 1; }

# new_case <how each attempt ends>...
new_case() {
  export CASE GITHUB_REPOSITORY=owner/app RUN_ID=1000 RUN_ATTEMPT=1
  CASE="$(mktemp -d "$ALL/case.XXXXXX")"
  printf '%s\n' "$@" > "$CASE/attempts"
  echo 1 > "$CASE/attempt"; echo 0 > "$CASE/lag"; echo pull_request > "$CASE/event"
  touch "$CASE/newer" "$CASE/gh.log" "$CASE/sleep.log"
}
# newer_run <id of a repository> <event>: starts during the first pause.
newer_run() {
  echo "echo '{\"id\": 1001, \"event\": \"$2\", \"head_repository\": {\"id\": $1}}' > '$CASE/newer'" > "$CASE/meanwhile"
}

fail() { echo "    $1"; sed 's/^/    | /' "$CASE/output" | tail -5; exit 1; }
# ends <status>
ends() {
  status=0; "$SCRIPT" > "$CASE/output" 2>&1 || status=$?
  [ $status = "$1" ] || fail "ended with $status instead of $1"
  if [ "$1" = 0 ]; then ! grep -q "::error::" "$CASE/output" || fail "reports an error"
  else grep -q "^::error::" "$CASE/output" || fail "doesn't say what is wrong"; fi
}
new_attempts() {
  is="$(grep -c "rerun-failed-jobs" "$CASE/gh.log" || true)"
  [ "$is" = "$1" ] || fail "$is new attempts instead of $1"
}
# pauses <seconds>...: without the minutes between two questions.
pauses() {
  is="$(awk '$1 > 60' "$CASE/sleep.log" | tr '\n' ' ')"
  [ "$is" = "${*:+$* }" ] || fail "pauses: $is"
}

case_second_attempt_passes() { new_case no-runner success; ends 0; new_attempts 1; pauses 300; }
# For jobs that never started, also in called workflows such as update-tool.yml, GitHub gives 0 or null.
case_runner_is_null() { new_case no-runner-null success; ends 0; new_attempts 1; pauses 300; }
case_third_attempt_passes() { new_case no-runner no-runner success; ends 0; new_attempts 2; pauses 300 600; }
case_tests_fail() { new_case tests-fail; ends 0; new_attempts 0; pauses; }
# Longer than timeout-minutes: cancelled as well, but on a runner.
case_tests_hang() { new_case tests-hang; ends 0; new_attempts 0; pauses; }
case_tests_fail_later() { new_case no-runner tests-fail; ends 0; new_attempts 1; pauses 300; }
# By a newer push, or by a person: this job had no runner either.
case_cancelled() { new_case cancelled; ends 0; new_attempts 0; pauses; }
case_one_real_failure() { new_case mixed; ends 0; new_attempts 0; pauses; }
case_gives_up() {
  new_case no-runner no-runner no-runner no-runner no-runner no-runner
  ends 1; new_attempts 5; pauses 300 600 1200 2400 4800
}
case_newer_run() {
  new_case no-runner; newer_run 5 pull_request; ends 0; new_attempts 0
  grep -qF -- "-X GET -f branch=feat/a&b=c " "$CASE/gh.log" || fail "doesn't ask for this branch"
}
# Update tools runs each month, and a person doesn't wait for it: that run does the same, and opens the pull requests.
case_newer_run_by_hand() {
  new_case no-runner success; echo schedule > "$CASE/event"; newer_run 5 workflow_dispatch; ends 0; new_attempts 0
}
# For a pull request CI tests what the merge would give, and by hand only the branch.
case_newer_run_by_hand_for_a_pull_request() {
  new_case no-runner success; newer_run 5 workflow_dispatch; ends 0; new_attempts 1
}
# The push comes while GitHub refuses the new attempt, and not in the pause before.
case_newer_run_after_a_refusal() {
  new_case no-runner; echo every-first-time > "$CASE/trouble"
  cat > "$CASE/after-refusal" <<< '{"id": 1001, "event": "pull_request", "head_repository": {"id": 5}}'
  ends 0; new_attempts 1
  [ "$(cat "$CASE/attempt")" = 1 ] || fail "started another attempt"
}
case_newer_run_of_a_fork() { new_case no-runner success; newer_run 6 pull_request; ends 0; new_attempts 1; }
case_person_was_first() {
  new_case no-runner success
  echo "echo 2 > '$CASE/attempt'" > "$CASE/meanwhile"
  ends 0; new_attempts 0; pauses 300
}
# A request for a new attempt may fail as well, so what counts is how many GitHub has started.
case_requests_fail() {
  new_case no-runner success; echo every-first-time > "$CASE/trouble"; ends 0; pauses 300
  [ "$(cat "$CASE/attempt")" = 2 ] || fail "ends at attempt $(cat "$CASE/attempt")"
}
case_answer_lost() { new_case no-runner success; touch "$CASE/lose-answer"; ends 0; new_attempts 1; pauses 300; }
case_github_is_down() { new_case no-runner; echo always > "$CASE/trouble"; ends 1; new_attempts 0; pauses; }
# For example without the permission.
case_new_attempt_refused() { new_case no-runner; echo no-new-attempts > "$CASE/trouble"; ends 1; pauses 300; }
# A person has started attempt 2 after a real failure: the script begins with that one.
case_after_an_attempt_by_a_person() {
  new_case tests-fail no-runner success; echo 2 > "$CASE/attempt"; RUN_ATTEMPT=2; ends 0; new_attempts 1; pauses 300
}
# A person has started attempt 2 while another script was at work. That one has followed it, and gave up after attempt 3.
case_another_script_was_there() {
  new_case no-runner no-runner no-runner success; echo 3 > "$CASE/attempt"; RUN_ATTEMPT=2; ends 0; new_attempts 0; pauses
}
# The conditions of rerun.yml. It must not follow the attempts of the script: another five after each would never end.
case_which_attempts() {
  new_case; touch "$CASE/output"
  condition="$(sed -n '/^    if: /,/^    [a-z-]*: /p' "$WORKFLOWS/rerun.yml" | tr -s ' \n' ' ')"
  for part in "conclusion == 'failure' && (" "run_attempt == 1 || " "triggering_actor.login != 'github-actions[bot]')"; do
    [[ $condition == *"$part"* ]] || fail "the condition lacks: $part"
  done
  # Two scripts for one run would start two attempts.
  # shellcheck disable=SC2016 # GitHub's expression, not one of the shell
  grep -qxF '      group: rerun-${{ github.event.workflow_run.id }}' "$WORKFLOWS/rerun.yml" || fail "no group for each run"
  grep -qxF '      cancel-in-progress: false' "$WORKFLOWS/rerun.yml" || fail "a new one stops the old one"
}
# workflow_run finds workflows by name: after a renaming it would never start, without an error.
case_names() {
  new_case; touch "$CASE/output"
  names="$(sed -n 's/^    workflows: \[\(.*\)\].*/\1/p' "$WORKFLOWS/rerun.yml")"
  [ "$names" = "CI, Release, Update tools" ] || fail "rerun.yml follows: $names"
  while read -r name; do
    grep -qx "name: $name" "$WORKFLOWS"/*.yml || fail "no workflow is named $name"
  done < <(tr , '\n' <<< "$names")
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
