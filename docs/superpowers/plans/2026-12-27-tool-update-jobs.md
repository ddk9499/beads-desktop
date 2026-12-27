# New tool versions run without a write token — implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or
> superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The monthly update runs a new `dolt` or `bd` in a job that can only read, and opens the pull request in another
job that never runs it.

**Architecture:** `update-tools.yml` finds the versions and calls `update-tool.yml` once per tool. There, `test` (macOS)
runs the tool and leaves a report; `pull-request` (Ubuntu) pins the version itself, checks the report as untrusted data
and opens the pull request with `open-update-pr.sh`.

**Tech Stack:** GitHub Actions, sh and bash, `gh`.

**Spec:** `docs/superpowers/specs/2026-12-27-tool-update-jobs-design.md`

## Global Constraints

- The job with a write token never runs the new tool, and never runs or commits a script or a patch from the other job.
- When the pull request is normal, a draft or not opened, and its text, stay as they are today.
- `Tests and build` keeps its name and stays the only required check.
- Values reach scripts through `env`, never as `${{ }}` inside `run`. Actions are pinned by commit, as today:
  `actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7.0.2`,
  `actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333 # v8.0.2`.
- Scripts of the second job work with the tools of both macOS (BSD, bash 3.2) and Ubuntu (GNU, dash as `sh`).
- Texts are in English. No attribution lines in commits. Nothing is pushed and no workflow is started without the
  owner's approval.

## Review Focus

1. A log with long non-ASCII lines or broken bytes: the text of the pull request is still valid UTF-8 (Task 2).
2. The branch `deps/<tool>-<version>` is already on the remote: the job fails and the branch keeps its commits (Task 2).
3. A forged value looks like a workflow command (`::…`): the error names the field, never the value (Task 2).
4. The tests passed, but the log has no summary line: the pull request says "passed", not an empty line (Task 2).
5. The release can't be downloaded: `fetch-<tool>.sh` stays as it was (Task 1).

---

### Task 1: Pin a version without running it

**Files:** Modify `scripts/update-dolt.sh`, `scripts/update-bd.sh`.

**Interfaces:** Produces `scripts/update-<tool>.sh [--pin-only] <version>`. With the option, it changes only
`scripts/fetch-<tool>.sh` and never calls it. Without it, nothing changes.

- [ ] **Step 1: See the check fail.** In a copy, so that `Vendor/` of the repository stays:

```bash
T="$(mktemp -d)" && cp -R scripts "$T/" && cd "$T"
./scripts/update-dolt.sh --pin-only 2.8.6 && ./scripts/update-bd.sh --pin-only 1.4.1
grep -E '^(DOLT|BD)_(VERSION|SHA256)=' scripts/fetch-*.sh
[ ! -e Vendor ] && [ -z "$(ls scripts/*.bak 2>/dev/null)" ] && echo "nothing fetched"
cp -R scripts before && ! ./scripts/update-dolt.sh --pin-only 0.0.1 && diff -r before scripts && echo "unchanged"
```

Expected now: `usage: scripts/update-dolt.sh …`, exit 2.

- [ ] **Step 2: Add the option** to both scripts, first argument only, and to their usage and header comments. The
  comment says why: the job that opens the pull request must not run the tool.
- [ ] **Step 3: Run Step 1 again.** Expected: versions 2.8.6 and 1.4.1 with new sha256 values, `nothing fetched`,
  `unchanged`. Repeat in a container, with the same result:
  `docker run --rm -v "$T:/w" -w /w ubuntu:24.04` after `apt-get install -y curl perl` (`shasum` comes with perl).
- [ ] **Step 4: Run without the option** in a fresh copy: `./scripts/update-dolt.sh 2.8.6`. Expected: `Vendor/dolt/dolt`
  is there and the last line is `dolt pinned to 2.8.6 (sha256 …)`.
- [ ] **Step 5: Commit** "Let the update scripts pin a version without running it".

### Task 2: Open the pull request from an untrusted report

**Files:** Modify `.github/scripts/open-update-pr.sh`, `.github/workflows/ci.yml`. Create
`.github/scripts/test-open-update-pr.sh`.

**Interfaces:** `open-update-pr.sh` runs in a checkout where the version is already pinned. Its environment:

| Variable | From | Accepted |
|---|---|---|
| `TOOL`, `REPOSITORY`, `OLD`, `VERSION` | this job and `check` | trusted |
| `TESTS` | `test` | `success`, `failure` |
| `LICENCES` | `test` | `bd`: `success`, `failure`; `dolt`: `skipped` |
| `OLD_SCHEMA`, `NEW_SCHEMA` | `test` | `^[0-9]{1,6}$` |
| `SHA256` | `test` | equal to the one in `scripts/fetch-$TOOL.sh` |
| `REPORT` | `test` | folder with only regular files and folders; `test.log` always, `licences.log` if `LICENCES=failure`, `bd-libraries-LICENSES.txt` if `LICENCES=success` |

A report that breaks these rules ends with exit 1 and
`::error::The report of the test job is not as expected (<field or file>): no pull request.`, before any commit.

- [ ] **Step 1: Write the test.** A bash script without arguments that runs all cases, prints a line for each and exits 1
  if any failed. `new_case <tool>` makes a small repository with `scripts/fetch-<tool>.sh` (pin changed, not committed)
  and `Resources/Licenses/bd-libraries-LICENSES.txt`, a bare `origin`, a good report, and a `gh` in `PATH` that notes its
  arguments and keeps the `--body-file`. Versions: `dolt` 1.0.0 → 1.1.0, `bd` 1.4.2 → 1.4.3, schema 74.

| Case | Change to the good report | Asserted |
|---|---|---|
| `bd` | – | no `--draft`; the commit has exactly the pin and the report's licences; `gh workflow run ci.yml --ref deps/bd-1.4.3` |
| `dolt` | a licence file is added | the commit has only `scripts/fetch-dolt.sh` |
| `new_schema` | `NEW_SCHEMA=75`, `TESTS=failure` | `--draft`; body has `a new schema, 74 → 75` |
| `new_sql` | `TESTS=failure`, log has `not in the allow-list: CREATE VIEW v` | `--draft`; body has that line |
| `licences_failed` | `LICENCES=failure` | `--draft`; body has the end of `licences.log`; the old licences stay |
| `other_failure` | `TESTS=failure` | exit 1; `gh` not called; no `deps/` branch on `origin` |
| `refused`, once for each | `TESTS=passed`; `LICENCES=skipped`; `OLD_SCHEMA=`; `NEW_SCHEMA=$'75\n::warning::x'`; another `SHA256`; no `test.log`; `test.log` or the licences are a link to a file outside | as `other_failure`; the output has the field or file, and not `::warning::x` |
| `markdown` | failed test named `~~~~`, CR, `~~~~~~~~`, `@everyone` | lines that are only tildes: exactly the two of the quote |
| `summary` | `✔ Test run with 3 tests in 1 suite passed after 1.0 seconds. @everyone` | body has the line up to `seconds.`, and no `@everyone` |
| `no_summary` | log without `Test run with` | body has `- Tests: passed` |
| `bytes` | failed test name of 700 × `é` and a byte `\xff` | `iconv -f UTF-8 -t UTF-8` accepts the body |
| `branch_exists` | `origin` has `deps/bd-1.4.3` with another commit | exit 1; that branch still points to it |

  Cases with a failed test also set `TESTS=failure` and `NEW_SCHEMA=75`, or no pull request would be opened.

- [ ] **Step 2: Run it.** `./.github/scripts/test-open-update-pr.sh`. Expected: `refused`, `markdown`, `summary` and
  others fail, because the script still reads its logs from `RUNNER_TEMP` and checks nothing.
- [ ] **Step 3: Change `open-update-pr.sh`.**
  - Check everything first, in one function `refuse <field or file>`; update the header comment.
  - Read the logs through `iconv -c` (BSD `sed` stops at invalid bytes), and use it again after `cut` in `quote` (GNU
    `cut -c` counts bytes). It may exit with 1 after dropping some.
  - `quote`: turn each `~~~~` into `~~~ ~`, so that no line of a log can close the quote.
  - The summary: only the match of `✔ Test run with [0-9a-z ]+ passed after [0-9.]+ seconds\.`
  - `LC_ALL=C.UTF-8`, which both systems have.
  - Copy the licences from `REPORT` to `Resources/Licenses/` if `LICENCES=success`; `git add` only the files named in
    the spec.
- [ ] **Step 4: Run it on both systems.** On the Mac, and in `ubuntu:24.04` with `git` installed. Expected: all cases
  pass, exit 0. Then remove the check of links from the script: `refused` must fail. Put it back.
- [ ] **Step 5: Add the CI job** `update-scripts`, name `Update scripts`: `ubuntu-latest`, `timeout-minutes: 5`, the same
  checkout as in the other job, and the test. Say in the header comment that it is not a required check.
- [ ] **Step 6: Commit** "Open update pull requests from a report that is not trusted".

### Task 3: Two jobs for each tool

**Files:** Create `.github/workflows/update-tool.yml`. Modify `.github/workflows/update-tools.yml`, `README.md` ("Keeping
dolt and bd up to date", "CI"), `docs/superpowers/specs/2026-12-25-tool-updates-design.md` (last point of "What does not
change": link to the new spec).

**Interfaces:** Consumes `--pin-only` (Task 1) and the environment of `open-update-pr.sh` (Task 2). `update-tool.yml` has
`on: workflow_call` with the required string inputs `tool`, `version`, `repository`.

- [ ] **Step 1: `update-tools.yml`.** Permissions at the top: `contents: read`, `pull-requests: read`. `check` doesn't
  change. `update` keeps its name, `needs`, `if`, `strategy` and `fail-fast: false`, and becomes
  `uses: ./.github/workflows/update-tool.yml` with the three inputs from the matrix. Only this job has
  `contents: write`, `pull-requests: write`, `actions: write`: a called job can't get more than its caller.
- [ ] **Step 2: Job `test`** in `update-tool.yml`, name `Test`, `xcode-27`, 45 minutes, `permissions: contents: read`.
  The steps from "Fetch the pinned tools" to "Debug build" move here unchanged, except:
  - the checkout has `persist-credentials: false`, and no step has `GH_TOKEN`;
  - "Pin the new version" (`id: pin`) writes `old-schema`, `new-schema` and `sha256` (from `scripts/fetch-$TOOL.sh`, after
    the update) to `GITHUB_OUTPUT` instead of `GITHUB_ENV`;
  - `matrix.tool` becomes `inputs.tool`.

  Then "Gather the report" puts `test.log`, and for `bd` `licences.log` and
  `Resources/Licenses/bd-libraries-LICENSES.txt`, into `$RUNNER_TEMP/report`, and `upload-artifact` uploads it:
  `name: report-${{ inputs.tool }}`, `retention-days: 7`, `if-no-files-found: error`, `overwrite: true` (for a second
  attempt). Both run only if nothing failed before them, so a failed build leaves no report.

  Outputs of the job: `tests` and `licences` (`steps.….outcome`), `old-schema`, `new-schema`, `sha256`.
- [ ] **Step 3: Job `pull-request`**, name `Open pull request`, `needs: test`, `ubuntu-latest`, 10 minutes, the three
  write permissions. Steps: checkout; "Pin the new version, without running it" (`OLD` to `GITHUB_ENV`, then
  `--pin-only`); `download-artifact` into `${{ runner.temp }}/report`; "Open pull request" with the environment of
  Task 2; "Close superseded pull requests", unchanged. A comment at the job says what must never be added to it:
  `fetch-*.sh`, `bd-schema.sh`, `collect-bd-licenses.sh`, a build.
- [ ] **Step 4: Check the workflows.** Download the current `actionlint` release into the scratchpad, compare its sha256
  with the release's checksums, and run it with `-ignore 'label "xcode-27" is unknown'`. Expected: no output, exit 0.
  Then `grep -nE 'write|persist|GH_TOKEN' .github/workflows/update-tool*.yml`: write permissions only at `update` and
  `pull-request`, `GH_TOKEN` only in `check` and `pull-request`.
- [ ] **Step 5: README and the old spec.** Three or four sentences: which job does what, that the first one can't write,
  that its results are not proof against a malicious release, so read the release notes and the change before merging.
  "CI" mentions the job `Update scripts`.
- [ ] **Step 6: Commit** "Run new versions of dolt and bd without a write token".

### Task 4: Prove it with real tools

**Files:** None; findings go back to the task they belong to.

**Interfaces:** Consumes everything above.

- [ ] **Step 1: `test`, for both tools.** In two clones of the branch in the scratchpad, run the `run` blocks of the job
  in order, copied from the file: `bash -e`, and `bash --noprofile --norc -eo pipefail` where the step has `shell: bash`.
  `RUNNER_TEMP`, `GITHUB_OUTPUT` and `GITHUB_ENV` point into the scratchpad. Instead of `brew install`: `xcodegen` is
  there, and Go is unpacked from go.dev into the scratchpad, after its sha256 is checked. `dolt` 2.8.4 → 2.8.6. `bd`
  1.4.1 → 1.4.2: first pin 1.4.1, collect its licences and commit both in the clone.
  One after the other: tests that run the tools have time limits, and two suites at once can exceed them.
  Expected: `swift test` and the Debug build pass, and each report has the files of Task 2.
- [ ] **Step 2: `pull-request`, for both reports.** In `ubuntu:24.04`, in fresh clones without `Vendor/`, with a local
  bare `origin` and the `gh` of the test. Expected: two normal pull requests; the `dolt` commit has one file, the `bd`
  commit two; the texts have the same lines as the script on `main` writes for the same reports.
- [ ] **Step 3: No tool ran there.** `find . -path '*/Vendor/*'` in both clones finds nothing.
- [ ] **Step 4: The whole branch.** `git diff main` once more against the spec's table of who fails when, then
  superpowers:finishing-a-development-branch. On the pull request, `Update scripts` and `Tests and build` pass.

After the merge, `beads-desktop-oqj` stays open until a run on GitHub has opened a pull request: by hand with the owner's
consent, or the scheduled one on 2027-01-01. Start it only from `main`: from another branch, the pull request would
contain that branch. "Set up job" of `Test` must list only `Contents: read` (and `Metadata: read`).
