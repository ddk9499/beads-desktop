# Less Waiting for CI Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** CI doesn't repeat itself after a merge, and nobody has to restart CI or Release when GitHub had no runner.

**Architecture:** `ci.yml` loses its `push` trigger. A new workflow, `rerun.yml`, starts when CI or Release has failed; its
only job runs a script that follows the run and asks GitHub for another attempt while the reason is a missing runner.

**Tech Stack:** GitHub Actions, bash (3.2 on macOS, 5 on Ubuntu), `gh`, `jq` (tests only).

**Spec:** `docs/superpowers/specs/2026-12-31-ci-fewer-waits-design.md`

## Global Constraints

- The job name `Tests and build` stays: it is the required check of `main`.
- `workflow_dispatch` of `ci.yml` stays: `open-update-pr.sh` starts CI with it.
- Pauses: 5, 10, 20, 40, 80 minutes. At most five new attempts.
- Actions are pinned by commit, inputs go through `env`, `permissions: {}` at the top of `rerun.yml`.
- Push and pull request only with the owner's approval.

## Review Focus

- A new push during a pause: the old run must not start again, it would cancel the new one (`newer_run`).
- A request to GitHub fails, and `gh` prints the error where the answer should be: ask again (`requests_fail`).
- GitHub still shows the old attempt right after the new one was requested: don't count it twice (in the stand-in, always).
- One job failed and another got no runner: a person has to look anyway, so leave it (`one_real_failure`).
- Somebody renames CI or Release: `workflow_run` finds them by name and would silently never start (`names`).

### Task 1: No CI after a merge

**Files:** Modify `.github/workflows/ci.yml` (header, `on`), `README.md` (section "CI").

- [ ] **Step 1: Check that fails now.** `grep -n 'push:' .github/workflows/ci.yml` finds a line; it must find none.
- [ ] **Step 2:** Remove `push` from `on`. The header says why there is no run on `main`.
- [ ] **Step 3: README.** Runs on every pull request to `main`, not after the merge; names the setting "Require branches
  to be up to date before merging".
- [ ] **Step 4: Verify.** The grep finds nothing, `actionlint` accepts the file, `workflow_dispatch` and `Tests and
  build` are still there.
- [ ] **Step 5: Commit** as "Don't run CI again after a merge".

### Task 2: Another attempt when there was no runner

**Files:** Create `.github/scripts/rerun-without-runner.sh`, `.github/scripts/test-rerun-without-runner.sh`,
`.github/workflows/rerun.yml`. Modify `.github/workflows/ci.yml` (job "Update scripts"), `README.md` ("Releases", "CI").

**Interfaces:** the script reads `GITHUB_REPOSITORY`, `RUN_ID`, `RUN_ATTEMPT` and `GH_TOKEN`; exit 0 if there is nothing more to do, 1 if
it gives up. It calls only `gh api` and `sleep`.

- [ ] **Step 1: Tests**, in the style of `test-open-update-pr.sh`, with stand-ins for `gh` and `sleep`. Each case lists how
  the attempts end, and checks the number of new attempts, the pauses in seconds and the exit status:

  | Case | Attempts end with | New attempts | Exit |
  |---|---|---|---|
  | `second_attempt_passes` | no runner, success | 1, after 300 | 0 |
  | `third_attempt_passes` | no runner, no runner, success | 2, after 300 and 600 | 0 |
  | `tests_fail` | failure with a runner | 0 | 0 |
  | `tests_hang` | cancelled by the time limit, on a runner | 0 | 0 |
  | `tests_fail_later` | no runner, failure with a runner | 1 | 0 |
  | `cancelled` | cancelled in the queue | 0 | 0 |
  | `one_real_failure` | one job without a runner, one failed | 0 | 0 |
  | `gives_up` | six times no runner | 5, after 300, 600, 1200, 2400, 4800 | 1, with `::error::` |
  | `newer_run` | no runner; a newer run appears in the pause | 0 | 0 |
  | `newer_run_after_a_refusal` | no runner; the newer run appears while GitHub refuses a new attempt | 0 | 0 |
  | `newer_run_of_a_fork` | no runner; the newer run has the same branch name in another repository | 1 | 0 |
  | `person_was_first` | no runner; a person runs it again in the pause; success | 0 by the script | 0 |
  | `requests_fail` | no runner, success; each request fails the first time, with JSON on stdout | 1 | 0 |
  | `new_attempt_refused` | no runner; GitHub answers, but starts no new attempt | 0 | 1, with `::error::` |
  | `answer_lost` | no runner, success; the new attempt starts, but its request reports a failure | 1 | 0 |
  | `github_is_down` | every request fails | 0 | 1, with `::error::` |
  | `after_an_attempt_by_a_person` | a real failure; a person starts attempt 2: no runner; success | 1 | 0 |
  | `another_script_was_there` | the event was for attempt 2, but attempt 3 has ended as well | 0 | 0 |
  | `which_attempts` | – | `rerun.yml` leaves out the attempts of the script, and has one group for each run | – |
  | `names` | – | every workflow named in `rerun.yml` exists | – |

- [ ] **Step 2:** Run them: all fail, the script doesn't exist.
- [ ] **Step 3: Script.** It waits for the end of an attempt newer than the last one it saw, asking once a minute; a failed
  request is asked again, up to 30 times.
- [ ] **Step 4: Workflow.** `workflow_run` of `[CI, Release]`, `completed`; the job runs only for `conclusion == 'failure'`,
  and not for attempts that the script has started; `ubuntu-latest`, 330 minutes; `actions: write` and `contents: read`.
- [ ] **Step 5:** All cases pass on macOS and in an Ubuntu container; `actionlint` and `shellcheck` accept the new files.
  "Update scripts" in `ci.yml` runs the tests. README describes the attempts, and how to stop them.
- [ ] **Step 6: Commit** as "Run CI and Release again when GitHub had no runner".

### Task 3: Prove it on GitHub (after the owner's approval)

- [ ] **Step 1:** Push `ci/fewer-waits` and open a pull request; "Tests and build" and "Update scripts" pass.
- [ ] **Step 2:** After the merge, no CI run starts for `main`.
- [ ] **Step 3:** When GitHub next has no runner for CI or Release, a new attempt starts after five minutes.
- [ ] **Step 4:** See whether "Rerun" also starts for a failed CI run of a pull request for a new tool.
