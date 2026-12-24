# Issue Editing (stage 1) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Change priority, status, type, assignee and labels of beads issues in BeadsDesktop, by menus and by dragging cards, and publish the changes safely.

**Architecture:** Pure value types in `BeadsKit/Editing` decide what an edit means (`EditRules`), show it early (`EditOverlay`) and queue it (`EditQueue`). `EditSender` re-applies queued edits on a fresh hidden working copy: the bundled `dolt` clones, fetches and pushes, the bundled `bd` edits offline in a sandbox. The app model drives the queue; the views only call `IssueEditing.perform`.

**Tech Stack:** Swift 6.2, SwiftUI (macOS 26), Swift Testing, `bd` 1.4.2, `dolt` 2.8.4, XcodeGen.

**Spec:** `docs/superpowers/specs/2026-12-24-issue-editing-design.md`. It is the authority; read the sections a task names.

## Global Constraints

- `bd` 1.4.2 (`beads_1.4.2_darwin_arm64.tar.gz`, sha256 `78456b1e8db1f77033b36237adcb77212c68882d57148eae7d530af0758e7673`), schema 74; `dolt` 2.8.4.
- `bd` never uses the network and always runs under `sandbox-exec` with a cleared environment, a private `HOME` and `--sandbox`. `BD_ALLOW_MIGRATE` and `BD_ALLOW_REMOTE_MIGRATE` are never set.
- The app never merges: refresh, re-apply, push. Nothing is pushed if the schema version changed.
- No shell. Values are passed as `--flag=value`. Issue ids pass `BeadsReader.isSafeIssueID` and do not start with `-`.
- `dolt push` and `bd init` run with git author and committer `BeadsDesktop <beadsdesktop@localhost>`.
- UI texts and code comments are English. No new package dependencies. Follow the style of the neighbouring code.
- **Never touch real data:** tests and experiments use temporary directories, a private `HOME` and local or loopback remotes. Never run `bd` in this repository, never push anywhere, never read or write `~/Library/Application Support/uz.dkamaloff.beads*`.
- Commits: plain message, no co-author or attribution lines, no `git push`.
- `swift test` output stays free of warnings.

## Parallel work

Task 1 adds every new type and signature as a compiling stub. After it, Tasks 2–8 run at the same time, each in its own git worktree, and **each file has exactly one owner**. Change only the files your task lists. If you need a change in someone else's file or in a shared signature, stop and report it. Another task's function may still be a stub in your worktree: do not implement it and do not test through it.

| Task | Needs | Files it owns (`E/` = `Packages/BeadsKit/Sources/BeadsKit/Editing/`, `T/` = `Packages/BeadsKit/Tests/BeadsKitTests/`) |
|---|---|---|
| 1 Contract | – | `E/*` stubs, `E/EditTypes.swift`, `App/IssueEditing.swift`, `Models`, `Projects`, `Environment` |
| 2 Bundle | 1 | `scripts/fetch-bd.sh`, `scripts/embed-tool.sh` (replaces `embed-dolt.sh`), `scripts/build-release.sh`, `project.yml`, `.github/workflows/*`, `README.md` |
| 3 Rules | 1 | `E/EditRules.swift`, `E/EditMessages.swift`, `T/EditRulesTests.swift`; after the review also `BeadsReader.swift`, `Models.swift`, `Board.swift`, `E/EditOverlay.swift` and their tests for hidden obstacles |
| 4 Overlay | 1 | `E/EditOverlay.swift`, `T/EditOverlayTests.swift` |
| 5 Queue | 1 | `E/EditQueue.swift`, `E/ActorName.swift`, `T/EditQueueTests.swift` |
| 6 Tools | 1 | `E/BdClient.swift`, `E/WorkingCopy.swift`, `T/WorkingCopyTests.swift`, `T/EditingFixtures.swift`, `T/LoopbackSSH.swift` |
| 7 Views | 1 | `App/EditControls.swift` (new), `App/IssueDetailView.swift`, `App/BoardView.swift`, `App/EpicsFocusViews.swift` |
| 8 App model | 1 | `App/AppModel.swift`, `App/AppModel+Editing.swift` (new), `App/EditDialogs.swift` (new), `App/ProjectView.swift`, `App/BeadsDesktopApp.swift` |
| 9 Sender | 3, 6 | `E/EditSender.swift`, `T/EditSenderTests.swift` |
| 10 Whole app | all | fixes found on the way, `App/DebugSnapshot.swift` |

## Review Focus

1. Labels and names with spaces, quotes, emoji or a leading `-` reach the remote unchanged and are never read as flags (Task 9).
2. A damaged or newer `pending-edits.json` does not crash the app or block editing; the file is set aside, not deleted (Task 5).
3. The app dies, or the push times out, after the push landed but before the result was saved: the next run reports success, not "changed by someone else", and adds no second commit (Task 9).
4. A project is removed while its edits are being sent: the send stops, no tool keeps running, the folder does not come back (Tasks 8 and 9).
5. Several quick edits of one issue while the first is still on its way: later edits are not reported as conflicts with the user's own earlier ones (Tasks 5 and 9).

---

### Task 1: Contract

**Files:** see the table. `Issue` and `Label` get memberwise initialisers, `Project` gets `actorName: String?`, `ToolEnvironment` gets `bdExecutable: URL?`, `.gitignore` gets `/Vendor/bd/`.

**Interfaces:**
- Produces: every signature used below, with doc comments. The stubs are the reference for names and types.

- [ ] **Step 1:** Write the stubs so that `swift build` in `Packages/BeadsKit` passes and `swift test` still passes.
- [ ] **Step 2:** Commit.

---

### Task 2: Ship `bd` with the app

**Files:** Create `scripts/fetch-bd.sh`. Rename `scripts/embed-dolt.sh` to `scripts/embed-tool.sh`. Modify `scripts/build-release.sh`, `project.yml`, `.github/workflows/{ci,update-dolt,release}.yml` (release only if it fetches tools itself), `README.md`.

**Interfaces:**
- Produces: `Vendor/bd/bd`, `Vendor/bd/LICENSE`; in the app `Contents/Helpers/bd` and `Contents/Resources/Licenses/bd-LICENSE.txt`.

- [ ] **Step 1: `scripts/fetch-bd.sh`.** Same structure as `fetch-dolt.sh`: `BD_VERSION="1.4.2"`, `BD_SHA256` from Global Constraints, URL `https://github.com/gastownhall/beads/releases/download/v${BD_VERSION}/beads_${BD_VERSION}_darwin_arm64.tar.gz`, verify, install `bd` (0755) and `LICENSE` into `Vendor/bd/`. "Already present" is decided by comparing `bd version` with the pinned version, run with a throwaway `HOME` and from an empty temporary directory, so it can neither read nor create any beads workspace.
  Run it twice. Expected: the first run installs or reports it present, the second prints `bd 1.4.2 already present`. Then corrupt the checksum in a copy of the script: it must exit non-zero and install nothing.
- [ ] **Step 2: `scripts/embed-tool.sh <name>`.** The current embed script generalised to `Vendor/<name>/<name>` → `Helpers/<name>`, same signing, plus copying `Vendor/bd/LICENSE`. Two build phases in `project.yml`, "Embed dolt" and "Embed bd", each with its own input and output files.
- [ ] **Step 3: Build and check.**
  Run: `xcodegen generate --quiet && xcodebuild -project BeadsDesktop.xcodeproj -scheme BeadsDesktop -destination "platform=macOS,arch=arm64" -derivedDataPath build/DerivedData CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= build -quiet`
  Expected: exit 0; `codesign --verify --strict` passes for both helpers and the app; `codesign -dv` shows the `runtime` flag for `bd`; the embedded `bd version` prints 1.4.2.
- [ ] **Step 4: CI.** `ci.yml` and the update job of `update-dolt.yml` run `./scripts/fetch-bd.sh` before the tests; `build-release.sh` fetches both. In `update-dolt.yml` name the test step so it is clear that it also covers writing with `dolt` and `bd` in turns, and add that to the pull request text. No automatic `bd` updates.
- [ ] **Step 5: README.** Setup needs both fetch scripts. New section "Editing" for users: what can be edited and how; edits show at once and are sent in the background; the name; only projects at the schema of the bundled `bd` (74) can be edited, older ones are read-only with a link to beads' `docs/getting-started/upgrading.md`; the app never upgrades a schema or merges. "How it works" gets the send steps in 5–7 lines. Updating `bd` by hand: change version and sha256, run the tests, and what a new schema means for users. Remove "Read-only for now". Update the size and the tested schemas (60–74).
- [ ] **Step 6: Commit.**

---

### Task 3: Rules and messages

**Files:** `E/EditRules.swift`, `E/EditMessages.swift`, `T/EditRulesTests.swift`. Spec: "What the user sees" up to "Forcing", and step 3 of "How edits are sent".

**Interfaces:**
- Consumes: `EditTypes.swift`, `BoardIndex`.
- Produces: all functions in the two stubs.

**Decisions**
- Core types in this order: task, bug, feature, chore, epic, decision, spike, story, milestone. System types: message, molecule, gate, event. Tool statuses: hooked, pinned.
- `statusOptions`: open, in_progress, blocked, deferred, closed, then the project's custom statuses sorted, without tool statuses or duplicates. `typeOptions`: core types, then other non-system types in use, sorted.
- `canEdit`: status and assignee are false for a tool status; type is false for a system type; everything else is true.
- `normalizedLabel`: trimmed; `nil` if empty or if it contains a comma, a newline or a control character.
- "Closing" means status `closed` or a custom status of category `done`.
- Reasons: `inProgressUnder(holder)` when the issue is `in_progress`, its assignee is not nil and not the actor, and the edit closes, sets `open`, sets `deferred` or changes the assignee. `openBlocker` for each `board.blockers(of:)` and `openChild` for each child whose status is not `closed` (a custom `done` status counts as open, as in `bd`), when closing.
- `decide` returns `.refused` for: a field that `canEdit` forbids; a system type as the new type; a tool status as the new status; an invalid label; wanting `in_progress` on an issue assigned to another name ("Taken by alice"); closing an issue with `pinned == true`; closing a `gate` that has reasons (both would need `--force`, which is never used there); closing an issue with a hidden obstacle (something `bd` checks but the board does not show) when the command would need `--force`; a new assignee that `ActorName.normalized` would change or refuse; removing a label that `normalizedLabel` would change (`bd` trims the value and would remove another label). `.nothing` if the value is already there; for status that means the same status string.
- `isSatisfied` for `.status("in_progress")` also needs `assignee == actor`; other statuses compare the status only.
- `check`, in this order: unsafe id → `.drop(.notAllowed)`; issue missing → `.gone`; `isSatisfied` → `.done`; conflict → `.changed`; then `decide` on the fresh board: `.refused(text)` → `.notAllowed(text)`, `.nothing` → `.done`, reasons not all in `edit.confirmed` → `.needsConfirmation(the new ones)`, otherwise `.run`. Conflict: priority and type compare themselves with `seen`; status and assignee edits compare both status and assignee (status is reported first); labels never conflict. `now` is `P0`, the raw status or type, or the name (`nobody` if none).
- Hidden obstacle: a dependency of a blocking type (not parent-child) with `depends_on_external`, or a parent-child dependency on the issue from an id that is not in `issues`. `BeadsReader` passes the ids of issues with such an external dependency on in `BeadsData` (schemas without that column: none), `EditOverlay` keeps the field, and the board's columns do not change.
- Label values are CSV to `bd`: a value that contains `"` is quoted (`a"b` → `--add-label="a""b"`), for adding and removing.
- Commands, with `--force` appended only if there are reasons, and only to the ones marked F:

| Edit | Steps |
|---|---|
| priority / type | `update <id> --priority=1` / `update <id> --type=bug` |
| assignee | `update <id> --assignee=alice` F (`--assignee=` for nobody) |
| labels | `update <id> --add-label=x` / `update <id> --remove-label=x` |
| → open | from in_progress with an assignee `unclaim <id>` F, without one `update <id> --status=open`; from deferred `undefer <id>`; from closed `reopen <id>`; else `update <id> --status=open` |
| → in_progress | the steps to `open` if the status is not `open`, then `update <id> --claim` |
| → deferred / closed | `defer <id>` / `close <id>` F |
| → other | `update <id> --status=<s>` (for category `done`: F only if there are open blockers or children, because `bd` does not refuse it for the holder) |

- `wantedStatus(dropping:on:in:)`: `nil` for Blocked, for the card's own column, for tool statuses, and for Ready when the card is in Blocked and has open blockers. Otherwise ready → `open`, inProgress → `in_progress`, backlog → `deferred`, done → `closed`.
- Texts (exact):
  - `.changed`: `bd-12: priority is now P0 (changed by someone else). Your change was not applied.` with the field names priority, type, status, assignee.
  - `.gone`: `bd-12 no longer exists. Your change was not applied.` `.notAllowed(t)`: `bd-12: t. Your change was not applied.` `.refusedByBd(t)`: `bd-12: beads refused the change: t`. `.notWritten`: `bd-12: beads did not apply the change.` `.needsConfirmation`: `bd-12 changed in the meantime: <reasons>. Your change was not applied.` `.projectReadOnly(r)`: `bd-12: your change was not saved. <readOnly(r)>`
  - Reasons, joined with `; `: `alice is working on it`, `blocked by bd-3, bd-7`, `2 children are still open: bd-4, bd-5` (one: `1 child is still open: bd-4`). Ids sorted; at most five, then `and 3 more`.
  - `readOnly`: `Read-only: this project uses beads schema 66, the app edits schema 74.` / `Read-only: the bundled bd does not work. <detail>` / `Read-only: this database contains <detail>, which could run code.` / `Read-only: your SSH key has no write access to this repository.`
  - `droppedAll`: first line `3 changes were not saved. <readOnly>`, then one line per edit: `• bd-12: priority P1`, `• bd-12: status closed`, `• bd-12: assignee nobody`, `• bd-12: add label ios`, `• bd-12: remove label ios`, `• bd-12: type bug`. Singular: `1 change was not saved.`
  - `confirmation`: title `Close bd-12?` / `Release bd-12?` / `Postpone bd-12?` / `Reassign bd-12?` / `Set bd-12 to shipped?`; message = one sentence per kind of reason, capitalised, each ending with a period; a sentence that starts with a person's name keeps the name as it is (`alice is working on it.`).

- [ ] **Step 1: Failing tests.** Table tests (`@Test(arguments:)`) that cover: every cell of the spec's drag table, including a card in Blocked by status with and without open blockers; every pair of current status (open, in_progress mine / nobody's / alice's, blocked, deferred, closed, custom wip, custom done) and wanted status (open, in_progress, deferred, closed, blocked, custom done) → exact `[BdStep]`, `.nothing` or `.refused`; each reason alone and all together; confirmed set equal, larger, smaller; a new blocker after confirmation; `hooked`, `pinned`, gate; label rules (`" ios "` → `ios`, `"a,b"`, `""`, `"a\nb"`, `"-x"` stays); each `check` branch; every text above.
- [ ] **Step 2:** Run `swift test --filter EditRules`. Expected: failures from the stubs.
- [ ] **Step 3:** Implement. Keep one private function that returns steps with a "may be forced" flag, so the force rule lives in one place.
- [ ] **Step 4:** Run the filter, then the full `swift test`. Expected: pass.
- [ ] **Step 5: Commit.**

---

### Task 4: Show edits early, ignore own changes

**Files:** `E/EditOverlay.swift`, `T/EditOverlayTests.swift`. Spec: "Showing edits early", "Change detection".

**Interfaces:**
- Consumes: `IssueEdit`, `BeadsData`, `ChangeDetector.changes`. Not `EditRules` (it may still be a stub).
- Produces: `EditOverlay.apply(_:to:)`, `ChangeDetector.foreignChanges(from:to:saved:pending:)`.

**Decisions**
- Edits apply in order. Every applied edit sets `updatedAt` to `edit.createdAt`. Unknown issue ids are skipped. Everything else in `BeadsData` is kept.
- Status: `in_progress` sets the assignee to `edit.actor`; `open` from `in_progress` clears the assignee; `closed` sets `closedAt = createdAt`; any other status clears `closedAt`. Labels: no duplicates; removing a missing one does nothing.
- One pass over the issues, not one per edit.
- `foreignChanges`: baseline = `old` + `saved` + the landed `pending` edits; the result is `changes(baseline → new)`. Landed = for each issue, the longest run of its pending edits, from the first one on, that `new` contains. "Contains" = applying the whole run in order to `new` would not change status, assignee, priority, type or labels. Whether `old` already contained them does not matter: applying them to the baseline then changes nothing.

- [ ] **Step 1: Failing tests.** Each action's effect, including columns through `BoardIndex` (closing a blocker moves the dependent from Blocked to Ready; epic progress grows); a chain P2 → P1 → P0; empty edits return equal data; own saved close → no change reported, including the "unblocked" of the dependent; a pending edit that landed → none; a pending edit that did not land plus a foreign change on another issue → only the foreign one; own claim saved, then an agent closed it before the sync → `closed` is reported; own close saved, agent reopened → `reopened` is reported.
- [ ] **Step 2:** Run `swift test --filter EditOverlay`. Expected: fail. **Step 3:** Implement. **Step 4:** Filter, then full `swift test`: pass. **Step 5: Commit.**

---

### Task 5: Queue, storage, name

**Files:** `E/EditQueue.swift`, `E/ActorName.swift`, `T/EditQueueTests.swift`. Spec: "Pending, saved, failed", "The user's name".

**Interfaces:**
- Consumes: `EditTypes.swift`; `EditMessages` for notice texts (possibly still a stub: compare with its result, never with literal text).
- Produces: `EditQueue`, `EditNotice`, `PendingEditsStore`, `ActorName`.

**Decisions**
- `add` appends and makes the queue due at once even after a failure (`nextAttempt = nil`); the failure count stays.
- `isDue`: not sending, something waits, `nextAttempt` is nil or reached.
- `finish`: saved → from `waiting` to `saved`; dropped → removed plus one notice `EditMessages.dropped`; without an outcome → stays, keeping `attemptedCommit`. `retryLater` sets `failure` and `nextAttempt = now + min(30 · 2^(n-1), 600)` s for the n-th failure in a row. `readOnly` drops everything left with one notice `EditMessages.droppedAll`. No stop resets failure and count.
- `overlay` = saved, then waiting, oldest first. `discard` keeps in-flight edits, clears the failure, adds no notice. `note` appends a notice with that text.
- `PendingEditsStore`: JSON `{"version":1,"edits":[…]}`, written atomically, readable only by the user (0600); saving an empty list removes the file. If the file cannot be decoded or has another version, rename it to `pending-edits.unreadable.json` (replacing an older one) and return `[]`.
- `ActorName.normalized`: trimmed, 1–100 characters, no control characters. `namesInUse`: by number of uses over creators and assignees, ties alphabetical. `automatic`: the normalized candidate if it is in `namesInUse`. `gitGlobal`: `git config --global --get user.name` with the user's real home and without `GIT_CONFIG_GLOBAL`; `nil` on any failure. Give it an internal variant with a `home` parameter for the test.

- [ ] **Step 1: Failing tests.** Each rule above; delays 30, 60, 120, 240, 480, 600, 600; an edit added during a send stays waiting and becomes due after `finish`; `willPush` then an outcome-less `finish` keeps the commit and it survives save and load; `synced` removes only the given ids; relaunch: a queue made from stored edits is due at once; store round trip with every `EditAction` and reason; damaged JSON, version 2 and an empty file are set aside; names with emoji and quotes; `"  "` and `"a\nb"` are refused.
- [ ] **Step 2:** Run `swift test --filter EditQueue`. Expected: fail. **Step 3:** Implement. **Step 4:** Filter, then full `swift test`: pass. **Step 5: Commit.**

---

### Task 6: `bd` and the working copy

**Files:** `E/BdClient.swift`, `E/WorkingCopy.swift`, `T/WorkingCopyTests.swift`, `T/EditingFixtures.swift`, `T/LoopbackSSH.swift`. Spec: "How edits are sent" steps 1, 2, 4, 5, "`bd` never uses the network", "Security". Read the report of the SSH proof named in your dispatch first.

**Interfaces:**
- Consumes: `ToolEnvironment`, `ProcessRunner`, `DoltClient`, `BeadsReader`.
- Produces: `BdClient`, `BdInfo`, `BdError`, `DoltRemote`, `WorkingCopy`, `WorkingCopyError` as in the stubs. For tests: `enum EditingFixtures { static var bdURL: URL?; static var hasTools: Bool; static func makeEnv() throws -> (ToolEnvironment, URL); static func makeRemote(in root: URL, env: ToolEnvironment, issues: [String]) async throws -> (url: String, ids: [String]); struct Agent { init(cloning url: String, in dir: URL, name: String) throws; @discardableResult func bd(_ args: String...) throws -> String; func pull() throws; func push() throws } }`. `bdURL` is `Vendor/bd/bd` or `BEADS_IT_BD`.

**Decisions**
- `BdClient` environment: `PATH=/usr/bin:/bin:/usr/sbin:/sbin`, `HOME=<app root>/bd-home`, `TMPDIR`, `LANG`, `BD_NON_INTERACTIVE=1`, `DO_NOT_TRACK=1`, `GIT_CONFIG_NOSYSTEM=1`, `GIT_CONFIG_GLOBAL=/dev/null`, `GIT_TERMINAL_PROMPT=0`, the neutral git author. Nothing else is inherited. Switch usage metrics off in the private home as well.
- Sandbox: like `DoltClient.sandboxProfile`, writable only the workspace, the private home, `/dev/null` and `/private/var/folders`. Global flags: `--sandbox`, `--actor=<name>`. Timeout 60 s.
- `BdError.failed`: the first stderr line that is neither empty nor a warning or notice, without `Error: ` or `Error updating <id>: `.
- `info()`: `bd version --json`, fields `version` and `latest_schema_migration`.
- `initWorkspace`: `bd init` with `--skip-hooks --skip-agents --non-interactive --role=maintainer` and a fixed prefix, so the database directory name is known.
- `refresh`: with a usable copy `dolt fetch origin`, then `dolt reset --hard remotes/origin/main`, also dropping uncommitted changes; if that fails for a reason other than network or access, or if the stored remote URL differs, delete and clone. Clone: `initWorkspace`, `dolt clone` next to it, swap the database directory in, write the `_project_id` value of table `metadata` into `project_id` of `metadata.json`. Build in a temporary sibling directory and rename, so a killed clone never leaves a half-made workspace.
- `dolt` network commands get `doltEnvironment` + `gitEnvironment(identity, host:)` + the neutral git author, timeout 600 s, no sandbox. A missing key file is reported like in `GitClient`.
- `inspect`: any trigger, routine, event or generated column, any view, expression default or CHECK constraint whose text is not one that the bundled `bd` creates, or a missing beads table → `.readOnly(.unsafeDatabase("the view x"))`; anything in `dolt_status` → `.failed`, because a push publishes only commits; another schema → `.readOnly(.schema)`. Uses only `DoltClient.query`, before any `bd` command.
- Sandbox, additionally: no reading in shared temporary folders (except its own `TMPDIR`), `/Volumes` and `/Users`; no writing to `.dolt/git-remote-cache` and `.dolt/repo_state.json` of the database, and no renaming of the folders above them. The same write rules hold for `DoltClient` on the working copy.
- A `bd` ended by a signal throws a `ProcessError`, not `BdError.failed`.
- `push`: compares the copy's push address with the remote first; a non-fast-forward → `.rejected`; no write access → `.readOnly(.noWriteAccess)`; everything else → `.failed` with the text of `RemoteError.classify`.

- [ ] **Step 1: Fixtures and failing tests** (suite enabled if `hasTools`, serialized): `info` reports 1.4.2 and 74, inside `BeadsReader.testedSchemaVersions`, and equals the schema of a database that this `bd` creates; clone, edit with `bd`, push, and an agent's pull sees it; alternate `dolt` and `bd` on one copy (clone, edit, push, agent pushes, fetch and reset, edit, push), nothing lost; push after an agent's push → `.rejected`, remote ref unchanged; `reset(to:)` undoes an edit; `remoteContains` is true for a pushed and false for a local commit; schema 66 (from `Fixtures/schema66`) → `.readOnly(.schema(found: 66, supported: 74))`, remote ref unchanged; an extra view, a view in place of a table, a trigger, a procedure → `.unsafeDatabase`; `bd` cannot read a file in the home folder and cannot open a network connection; refusal text for closing a blocked issue starts with `cannot close blocked issue`; pushed git commits on `refs/dolt/data` and `refs/heads/__dolt_remote_info__` have author `BeadsDesktop`; a workspace with garbage in it is cloned again.
- [ ] **Step 2:** Run `swift test --filter WorkingCopy`. Expected: fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Loopback SSH.** `LoopbackSSH`: starts `/usr/sbin/sshd` on 127.0.0.1 and a free high port with throwaway keys and a forced command that only runs `git-upload-pack` and `git-receive-pack` for a repository below its temporary root (path `/o/r.git`); a mode that refuses writes with GitHub's text; stops exactly its own process and closes its ssh master connection. The host key is appended to `env.paths.knownHostsFile` after `prepare()`; `~/.ssh/known_hosts` is never written. Tests with a real `Project(remote: RemoteURL)` and the app's ssh options: clone, edit, push, second push over the shared connection (print timings), `.rejected`, `.readOnly(.noWriteAccess)`, server down → `.failed`. Skip the suite if `sshd` cannot start.
- [ ] **Step 5: Real host, opt-in.** One test enabled only by `BEADS_IT_WRITE_REPO` + `BEADS_IT_SSH_KEY`; it refuses to run unless the repository name contains `beads-write-test`.
- [ ] **Step 6:** Full `swift test`: pass, no process or directory left behind. **Step 7: Commit.**

---

### Task 7: Views

**Files:** `App/EditControls.swift` (new), `App/IssueDetailView.swift`, `App/BoardView.swift`, `App/EpicsFocusViews.swift`. Spec: "Inspector", "Card context menu", "Dragging on the Board", "Read-only projects".

**Interfaces:**
- Consumes: `@Environment(\.issueEditing)`, `EditRules` (stubs return empty lists and `nil` for now; call them, never copy their logic), `board.labelOptions`, `board.assigneeOptions`.
- Produces: the views only. Every edit goes through `editing.perform(action, issue)`. No dialogs for confirmation or name here (Task 8).

**Decisions**
- `EditControls.swift` holds the menu contents once, used by the inspector and the card menu: `PriorityMenuItems`, `StatusMenuItems`, `TypeMenuItems`, `AssigneeMenuItems`, `LabelMenuItems`, each `(issue:board:)`, with a checkmark on the current value. Assignee: "Me" (if a name is known), "Nobody", the names in use, "Other…". Labels: toggles for `labelOptions`, "New label…". "Other…" and "New label…" open one small text-field popover or alert; the field shows why a value is refused.
- Inspector: rows look like today's text and show a control on hover and keyboard focus; the priority badge is a menu; labels are chips with ×, plus "+". The Assignee and Labels rows are always shown when the project is editable (value "Nobody", or only "+"). A field with `canEdit == false` stays plain text. The read-only line with the help link is shown under the header if `readOnlyText` is not empty.
- Card: context menu Priority, Status, Type, Assignee, Labels, divider, Copy ID; in a read-only project only Copy ID. Issues in `pendingIssueIDs` carry a small `arrow.up.circle` with the help "Sending…", also in the inspector header.
- Drag: a card can be dragged if the project is editable and at least one column accepts it. While dragging, columns with `wantedStatus != nil` get an accent border, stronger under the pointer; others do not react. An empty Ready, In Progress, Backlog or Done column accepts drops over its full height. A cancelled drag clears the highlight. Dragging works only on the Board, not in Focus. Clicking a card still selects it. A drag from another project's window or another app is ignored.
- VoiceOver: controls have labels with field and value ("Priority, P1"); the context menu is the accessible alternative to dragging.

- [ ] **Step 1:** Implement the menus and the inspector. **Step 2:** Implement the card menu, pending mark and drag.
- [ ] **Step 3:** Build with the command of Task 2, Step 3 (keep `Vendor/dolt`; if the project does not embed `bd` yet, that is fine). Expected: exit 0, no new warnings. Add `#Preview`s for a small sample board: editable, read-only, with a pending card.
- [ ] **Step 4: Commit.** List in the report what could not be tried because the rules are still stubs.

---

### Task 8: App model, dialogs, notices

**Files:** `App/AppModel.swift`, `App/AppModel+Editing.swift` (new), `App/EditDialogs.swift` (new), `App/ProjectView.swift`, `App/BeadsDesktopApp.swift`. Spec: "When the app asks first", "Pending, saved, failed", "The user's name", "Read-only projects", step 6 and the paragraphs after it.

**Interfaces:**
- Consumes: `EditQueue`, `PendingEditsStore`, `ActorName`, `EditRules.decide`, `EditMessages`, `EditOverlay.apply`, `ChangeDetector.foreignChanges`, `BdClient.info`, `EditSender.send`.
- Produces: `.environment(\.issueEditing, …)` in `ProjectView` for board, focus and inspector.

**Decisions**
- `start()` passes `bdExecutable` = `Contents/Helpers/bd` (or `nil` if it is not executable) to `ToolEnvironment`.
- `ProjectState` keeps the raw `data: BeadsData` of the snapshot; `board` = `BoardIndex(EditOverlay.apply(queue.overlay, to: data))`. It is rebuilt when a snapshot arrives and whenever the queue changes. A rebuild that finishes late never replaces a newer one.
- `AppModel.edits: [UUID: EditQueue]`, loaded from disk in `start()` before the first snapshot is shown. Every change of `waiting` is saved to disk; for `willPush` the save finishes before the closure returns. If saving fails, the edit is still sent and the error is shown as a notice.
- `perform`: `decide` on the shown board. `.refused` → `EditQueue.note` with `bd-12: <text>.`; reasons → confirmation dialog (buttons with the verb of the title, and Cancel); no name → first `ActorName.automatic(candidate: last used name ?? gitGlobal)`, otherwise the name dialog; then queue, rebuild, send. `seen` is taken from the shown board. `perform` checks again after a dialog, because the board may have changed.
- Name dialog: title "Which name do you use here?", the names in use as choices, a text field, the text "The name is stored with your changes and is visible to everyone who can read this repository." Saved in `Project.actorName`; the last used one also in `UserDefaults` (`lastActorName`). The project's context menu in the sidebar gets "Name in beads…", which opens the same dialog.
- One send per project at a time, projects independent; edits made meanwhile start the next round. After a send with saved edits, sync until a sync that started after it has finished, then call `synced` with the ids that were saved when that sync started.
- The existing 15 s loop also starts due sends, in manual mode too; `appDidBecomeActive` calls `retryNow`.
- `performSync` reports `foreignChanges(from: old raw data, to: new raw data, saved:, pending:)`.
- Read-only: `BdClient.info()` runs in `checkTools`. Reasons, first match: `bd` missing or failed, schema of the snapshot ≠ `BdInfo.schema`, `noWriteAccess` or `unsafeDatabase` seen since launch (memory only). While `bd` is being checked, editing is off without a text. When a project turns out read-only and edits wait, `dropAll`. Help link for the schema reason: `https://github.com/gastownhall/beads/blob/main/docs/getting-started/upgrading.md`.
- `ProjectView`: the subtitle shows `sending 2 changes…` while anything waits; a banner with the failure, **Retry** and **Discard** if `failure != nil`; notices as a dismissible bar above the view, newest first, at most three visible, plus "and 2 more".
- `removeProject` with waiting edits asks first ("Remove … and discard 2 unsent changes?"); it cancels the send, waits for it, and only then deletes the folder.

- [ ] **Step 1:** Implement the model extension. **Step 2:** Dialogs, banner, notices, environment. **Step 3:** Sidebar actions.
- [ ] **Step 4:** Build as in Task 7. Expected: exit 0, no new warnings; `swift test` still passes.
- [ ] **Step 5: Commit.** Keep `AppModel.swift` free of editing logic beyond the calls into the extension.

---

### Task 9: Sender

**Files:** `E/EditSender.swift`, `T/EditSenderTests.swift`. Spec: "How edits are sent", complete.

**Interfaces:**
- Consumes: `EditRules.check`, `EditRules.isSatisfied`, `WorkingCopy`, `BdClient.run`, `BeadsReader.read(snapshot:commit:)` on `WorkingCopy.database`, `EditingFixtures`, `LoopbackSSH`.
- Produces: `EditSender.send(_:project:willPush:)`. An internal initialiser takes a `DoltRemote` provider, so tests can use `git+file://`.

**Decisions**
- One round: `refresh`, then edits whose `attemptedCommit` the remote contains are `.saved` and skipped (before `inspect`, so they count even if the project became read-only), then `inspect`; apply the rest in order; if HEAD moved, `inspect` again, `willPush`, `push`. Outcomes of a round count only if its push succeeded or was not needed (HEAD did not move). `.rejected` → a new round from the start, at most 3 rounds, then `.retryLater("Others keep changing this project. Will try again.")`.
- If a step fails with `BdError.failed`, the copy is reset and one harmless `bd` read runs on it (`bd info`, because `bd show` also succeeds with a wrong project id); if that fails too, `bd` or the copy is broken, not the edit: delete the copy, `.retryLater`.
- As soon as any step ran, `inspect` runs before any outcome of the round counts, even if HEAD did not move: a value that is in the table but not committed is not saved.
- An edit is judged by reading the data back, not by the exit code. If it is not satisfied afterwards: `reset(to:)` the commit before this edit, then `.refusedByBd(message)` if a step failed, else `.notWritten`. Steps after a failed one are not run.
- If the second `inspect` fails: delete the copy, `stop = .readOnly`, nothing pushed.
- `WorkingCopyError.failed` and process timeouts → `.retryLater`; edits already found on the remote keep `.saved`. `BdError.missing` → `.readOnly(.bdUnavailable)`. Cancellation stops the running tool and returns `.retryLater`.

- [ ] **Step 1: Failing tests** (real tools, local remote, an `Agent` as the other side; `@Suite(.serialized)`, tests independent of each other): every action end to end, checked in the agent's clone; the two-step claims from blocked, deferred and closed; a confirmed close with an open blocker, and one with a second, unconfirmed blocker; the agent changed the same field first → `.changed`, nothing pushed; the agent pushes inside `willPush` once → one repeat, both changes and the agent's comment survive; the agent pushes in every `willPush` → `.retryLater` after 3; a refused edit between two good ones → the good ones are saved; edit already there → `.saved` without a new remote commit; `attemptedCommit` landed and the agent changed the field afterwards → `.saved`, no new commit; P2 → P1 → P0 in one batch; labels `-x y "z" 🚀` and actor `O'Brien "Ünal"` round trip; the agent merges with a same-field conflict afterwards and the app's label survives; a fake `bd` script that also bumps `schema_migrations` → `.readOnly(.schema)`, remote ref unchanged; cancelling during a send returns within 10 s and leaves no child process; one full send over `LoopbackSSH`.
- [ ] **Step 2:** Run `swift test --filter EditSender`. Expected: fail. **Step 3:** Implement. **Step 4:** Filter, then full `swift test`: pass. **Step 5: Commit.**

---

### Task 10: The whole app

**Files:** `App/DebugSnapshot.swift` if needed; small fixes anywhere, each reported.

- [ ] **Step 1: Isolated run.** Build the Debug app. Give the test build its own bundle id (for example `local.beads-write-test.app`), because `CFFIXED_USER_HOME` does not redirect `UserDefaults`; delete that defaults domain at the end. Start its executable with `CFFIXED_USER_HOME=<temporary home>`, so its data folder and `~/.ssh/known_hosts` are throwaway; prove the isolation by the files that appear under the temporary home. Do not list or read the real `~/Library/Application Support`. Its `projects.json` points at a loopback SSH remote (as in `LoopbackSSH`) with about 12 issues in all columns.
- [ ] **Step 2: Try it.** With the GUI, or through debug-only launch arguments that call the same `perform`: each field; every column pair of the drag table; the name dialog; a confirmation; "Taken by alice"; an agent changing the same field first; server stopped (banner, Retry, Discard); quit during a push and relaunch; a schema 66 project; removing a project with waiting edits. Save screenshots of the board, inspector, context menu, dialogs, banner and read-only line.
- [ ] **Step 3:** Fix what is broken, with a test where the code is in `BeadsKit`.
- [ ] **Step 4:** Full `swift test`, also with `LIBDISPATCH_COOPERATIVE_POOL_STRICT=1`, and the Debug build. Compare the README with the behaviour. **Step 5: Commit.**
