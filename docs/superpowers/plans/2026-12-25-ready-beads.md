# Ready beads in one pull request

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Finish all beads that were ready on 2026-12-25, except the security review `vsn`, on
`feat/sandbox-read-allow-list`, next to the sandbox change `08a`. One commit per bead; the beads stay in progress until
the pull request is merged.

**Spec:** the beads themselves, and `docs/superpowers/specs/2026-12-24-issue-editing-design.md` for editing. What they left
open was decided by the owner on 2026-12-25 and is marked **[owner]** below.

## Global Constraints

- macOS 26+, Swift 6, no new dependencies. Texts of the UI, code and documents are in English.
- Tests never touch the user's data, settings, notifications or repositories, and need no network.
- A new command that runs without a sandbox is not allowed: `git` and `dolt` clone, fetch and push stay the only ones.
- `swift test` stays green in normal and in strict mode (`LIBDISPATCH_COOPERATIVE_POOL_STRICT=1`). A worktree has no
  `Vendor/`: copy it, or the tests with real tools are skipped. 224 tests ran before this plan.
- Nothing is pushed without the owner's approval.

## Lanes

A `u1t`, `6dx` · B `jlp` → `tj9` → `sf5` (all in `AppModel`) · C `57f` → `bdi` (`WorkingCopy.swift`) · D `jzb`, `nub`
(views). Lanes share no files except `README.md`, so they run at the same time.

### Task 1 (`u1t`): A failing test stops the dolt update

`shell: bash` on the test step of `update-dolt.yml`, which adds `pipefail`. Checked with GitHub's two command lines on a
failing test. The steps themselves run only when there is a new dolt.

### Task 2 (`6dx`): dolt's licences in the app

`embed-tool.sh` copies `Vendor/dolt/LICENSES` to `Contents/Resources/Licenses/dolt-LICENSES.txt`; `fetch-dolt.sh` fetches
again if the file is missing. Checked in a Debug build.

### Task 3 (`jlp`): Tests of the app model

**[owner]** A test target of its own in Xcode, `AppModelTests`, without a host app: `AppModel`, `AppModel+Editing`,
`EditDialogs`, `IssueEditing` and what they need are compiled into it as well. So the app is never started.

- `AppModel` gets what it talks to from outside: sync, send, the check of `bd`, notifications, `UserDefaults`, the data
  folder and the pauses between checks of `bd`. The app passes the real ones; the behaviour of the app doesn't change.
- The 21 scenarios of `.superpowers/app-model-harness` become tests with fakes that live in the test target.
- CI runs them in the job "Tests and build", whose name must stay (required check). README, section on tests.

### Task 4 (`tj9`): Saved edits survive a restart

- `pending-edits.json` also keeps the edits that are on the remote but not in the shown snapshot, in a new optional field.
  The version stays 1: another one would make an older app set the file aside and report edits as lost.
- At launch they are shown on the board and wait for a sync, as before the restart; that sync neither highlights nor
  announces them. They are never sent again and never reported as "not saved".
- Test through the model: push, quit before the sync, start again, sync: no news, no file left.

### Task 5 (`sf5`): Another SSH key for a project

- **[owner]** "SSH key…" in the project's context menu opens a sheet with the key picker and the access check of the Add
  sheet. Adding a repository that is already in the list with another key changes its key too, and the button says so.
- Changing the key lifts "no write access", syncs and sends what waits. The result of a sync or send that still ran with
  the old key must not bring the old verdict back.

### Task 6 (`57f`): Look after the hidden working copy

- Compaction: `CALL DOLT_GC()` in the existing SQL sandbox, after a push, when the files directly in `.dolt/noms` exceed
  10 MB. Measured over 200 sends with 500 issues: 0.13 MB for each send alone, 0.27 MB with another agent pushing; a
  compaction took 0.3 s and left 5.7 of 17 MB. Dolt cleans its git cache of the remote once a day by itself.
- A clone or a fetch may take longer than a push: 30 minutes instead of 10.
- A clone that is complete survives a failing `bd init` and is brought up to date at the next try, not downloaded again.
- A push that fails for a local reason leads to a new clone at the next try; a failure of the network or a refusal doesn't.
- An old copy is deleted only when the new clone is there.
- "Nothing to push" compares with the remote's `main`, not with the start of the round.

### Task 7 (`bdi`): Databases started by old versions of bd

Make databases with real old releases, migrate them with the bundled `bd`, and compare their SQL with
`StoredSQL.createdByBd`. Texts that `bd` itself wrote are added exactly, by name and text; the check gets no looser.

Result: nothing to add. Databases of 15 releases from 0.56.1 to 1.4.1, migrated to schema 74 in 23 ways, pass
`WorkingCopy.inspect`; one with a planted view does not. Releases before 0.56 make no Dolt database on macOS.

### Task 8 (`jzb`): The board and the drag

The drag state moves out of `BoardView.body` into an observable object that only the highlights and the drop delegates read.
Measured before and after with 3000 issues (19–39 ms before); the drag itself is tried in the running app.

### Task 9 (`nub`): Creators in the assignee menu

**[owner]** Assignees and creators in one alphabetical list, the same names that the question for the user's own name offers.

### Tasks 10–15: Found on the way

Six beads that came out of the tasks above, one commit each. `vgu` (keep a finished download if a step after `bd init`
fails) was closed instead: a first download takes about 10 s, and a kept one could be the broken database itself.

- `i00`: the access check asks for the account on the address's own port, and knows the greetings of Gitea, Forgejo and
  GitLab as well as GitHub's.
- `8jl`: a stand-in for dolt holds the clone, so the test stops the download and not `bd init`.
- `y4w`: `AppPaths.root` is a path without links, because the rules of the sandbox hold real paths.
- `zqu`: cancelling the caller of `SyncService.sync` stops the sync itself.
- `ozg`: a change of the list of projects that can't be saved is not made, and the app says so. A sync whose snapshot can't
  be noted in the list counts as failed and is repeated, so the list in memory is never ahead of the one on disk, and
  edits are not forgotten too early.
- `0gd`: `scripts/collect-bd-licenses.sh` collects the licences of the libraries in the pinned `bd` into
  `Resources/Licenses/`. The build fails if they are for another version.

### Task 16: The whole branch

Both test modes, the CI commands as they are in `ci.yml`, a review of the whole diff, and a run of the test copy of the app:
sync, an edit from the menu, a drag, a change of the key.
