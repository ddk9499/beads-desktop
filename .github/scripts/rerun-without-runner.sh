#!/bin/bash
# The step "Run again" of rerun.yml: while GitHub has no runner for a run, starts its failed jobs again, after longer
# and longer pauses. Follows the run to its end, because GitHub doesn't promise to report the end of an attempt that was
# started with the token of a workflow.
#
# From this job: GITHUB_REPOSITORY, RUN_ID, RUN_ATTEMPT (that has ended) and GH_TOKEN (actions: write).
# Tests: test-rerun-without-runner.sh.
set -euo pipefail
run="repos/$GITHUB_REPOSITORY/actions/runs/$RUN_ID"

# To stderr, because `ask` is called in $(…). GitHub reads both.
give_up() { echo "::error::$1" >&2; exit 1; }

# ask <arguments of gh api>: prints the answer. A failed request is asked again: when runners are missing, GitHub may
# have other trouble, too. What gh prints then is the error, so it is dropped.
ask() {
  local answer
  for _ in {1..30}; do
    if answer="$(gh api "$@")"; then printf '%s\n' "$answer"; return; fi
    sleep 60
  done
  give_up "GitHub doesn't answer: look at run $RUN_ID yourself."
}

# Waits for the end of an attempt after $attempt. Sets attempt, conclusion and no_runner.
attempt=0
wait_for_end() {
  local state number status
  while :; do
    state="$(ask "$run" --jq '"\(.run_attempt) \(.status) \(.conclusion)"')"
    read -r number status conclusion <<< "$state"
    if [ "$number" -gt "$attempt" ] && [ "$status" = completed ]; then break; fi
    sleep 60
  done
  attempt="$number" no_runner=false
  # Jobs that GitHub gives up on are cancelled, in a run that failed. If a person or a newer push cancels them, the run
  # is cancelled as well. Without a runner, its id is 0 or null.
  if [ "$conclusion" = failure ]; then
    no_runner="$(ask "$run/jobs" --jq '[.jobs[] | select(.conclusion != "success" and .conclusion != "skipped")]
      | length > 0 and all(.conclusion == "cancelled" and (.runner_id // 0) == 0)')"
  fi
}

# Starts the next attempt, or ends the script if there is a newer run.
start_next() {
  local number newer
  for _ in {1..30}; do
    number="$(ask "$run" --jq .run_attempt)"
    # A person was first, or the answer to the last request got lost.
    if [ "$number" != "$attempt" ]; then return; fi
    # It has the newer code, and CI would cancel it for this one. A fork may use the same name for its branch. Runs by
    # hand and on a schedule do the same, but for a pull request CI tests something else: what the merge would give.
    newer="$(ask "repos/$GITHUB_REPOSITORY/actions/workflows/$workflow/runs" \
      -X GET -f "branch=$branch" \
      --jq "[.workflow_runs[] | select(.id > $RUN_ID and .head_repository.id == $repository
        and (.event == \"pull_request\") == (\"$event\" == \"pull_request\"))] | length")"
    if [ "$newer" != 0 ]; then echo "There is a newer run: this one stays as it is."; exit 0; fi
    if gh api -X POST "$run/rerun-failed-jobs" > /dev/null; then return; fi
    sleep 60
  done
  give_up "GitHub doesn't start another attempt of run $RUN_ID: do it yourself."
}

wait_for_end
if [ "$attempt" != "$RUN_ATTEMPT" ]; then echo "There is a later attempt already: nothing more to do."; exit 0; fi
details="$(ask "$run" --jq '"\(.workflow_id) \(.event) \(.head_repository.id) \(.head_branch)"')"
read -r workflow event repository branch <<< "$details"

for minutes in 5 10 20 40 80; do
  if [ "$no_runner" != true ]; then break; fi
  echo "Attempt $attempt got no runner. The next one is in $minutes minutes."
  sleep $((minutes * 60))
  start_next
  wait_for_end
done

if [ "$no_runner" = true ]; then
  give_up "GitHub had no runner for run $RUN_ID, $attempt times. Start it yourself later."
fi
echo "Attempt $attempt ended with \"$conclusion\": nothing more to do."
