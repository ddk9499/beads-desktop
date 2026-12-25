# Editing issues from the app (stage 1: quick edits)

Date: 2026-12-24, updated 2026-12-25 for `bd` 1.4.2 and `dolt` 2.8.4. Status: approved by the owner on 2026-12-25,
amended during implementation, implemented.
Builds on `docs/mvp-plan.md` and `docs/spike-dolt-data-ref.md`.

Markers used below: **[owner]** = decided by the owner; **[call]** = the author's call, open to correction.

## Intent

BeadsDesktop only shows issues today. The owner wants to change them in the app: edit fields such as priority and
status, and move cards across the board **[owner]**.

Stage 1 is the set of small, frequent edits. After it, triaging a board (re-prioritise, pick up, postpone, close,
relabel) no longer needs a terminal.

## Goals

1. Change priority, status, type, assignee and labels from the inspector and from a card's context menu **[owner]**.
2. Drag cards between board columns; each drop runs the matching beads action **[owner]**.
3. Edits show up at once and reach the remote in the background.
4. The app never damages shared data: no schema upgrade is published, no foreign change is overwritten silently,
   no foreign comment is lost.

## Non-goals (later stages)

- Creating issues, comments, editing title/description/design/acceptance/notes (stage 2).
- Dependencies, changing the epic, dates, estimates, bulk edits (stage 3).
- Deleting issues; undo; manual card order inside a column (beads has no such field).
- Upgrading a project's beads schema from the app.
- Editing from the List, Epics and Graph views directly. Selecting an issue there opens the inspector, which edits.

## Anti-goals

The feature has failed, even if it "works", if any of these happens:

- somebody's `bd` stops working because the app pushed a newer schema;
- an agent's change or comment disappears because of an edit made in the app;
- the user believes an edit was saved when it was not.

## Approaches considered

| | How | Trade-off |
|---|---|---|
| A. The Mac's own `bd` | find and run the installed `bd` | same version as local agents, no extra size; without `bd` the app stays read-only; many versions to support |
| **B. Bundled `bd`** | ship a pinned `bd` next to `dolt` | works out of the box, one known version; about +145 MB and a second pinned binary; writes only to databases with that version's schema |
| C. SQL through the bundled `dolt` | write beads tables directly | no `bd` needed, but beads' rules (claims, close checks, event log, blocked flags) would have to be re-implemented and re-checked on every schema change |

The author recommended A; the owner picked **B [owner]**.

## Which `bd` to bundle

**`bd` 1.4.2 [owner]** (darwin arm64), pinned by version and sha256 like `dolt` (`beads_1.4.2_darwin_arm64.tar.gz`,
`78456b1e8db1f77033b36237adcb77212c68882d57148eae7d530af0758e7673`). It works next to the bundled `dolt` 2.8.4.

- beads databases carry a schema version: `bd` 1.3.x uses 66, 1.4.0–1.4.2 use 74. The owner has moved to 1.4.2, and this
  repository's own beads data is at 74. The app already reads both.
- 1.4.0 fixed the merge bug that lost labels and comments with 1.3.x (see "What other `bd` users do to the app's
  edits").
- 1.4.x no longer upgrades an existing database without consent (`bd migrate schema` or `BD_ALLOW_MIGRATE=1`). In a test
  it refused a schema 66 database and wrote nothing. The app never gives that consent.

**A project is editable only if its schema is exactly the one the bundled `bd` writes.** The app asks for that number at
launch: `bd version --json` reports it as `latest_schema_migration` (74).

A project still at schema 66 is read-only in the app, and the app does not upgrade it. The upgrade is one-way, locks out
older `bd`, and has an order when several machines share the project: back up, every machine pushes and pulls with its
old `bd`, one machine migrates and pushes, the others pull. The read-only line links to beads' upgrading guide instead
of suggesting a command.

There is no automatic update for `bd` (unlike `dolt`): a new schema decides which projects can be edited, so a person
makes that change **[call]**. (Since 2026-12-25 a workflow prepares the pull request:
`2026-12-25-tool-updates-design.md`.)

## What the user sees

### Inspector

The existing Status, Type, Assignee, Labels rows and the priority badge become controls. They look like the current text
until hovered **[call]**.

```
 ▣ bd-7vb13  ⧉                         [P1 ▾]  ✕
 Fix login redirect loop
 ◐ In Progress                      Show in Graph
 Status     in_progress ▾
 Type       bug ▾
 Assignee   alice ▾
 Labels     (auth ×) (ios ×) (+)
```

- **Priority:** P0–P4.
- **Status:** `open`, `in_progress`, `blocked`, `deferred`, `closed`, plus the project's custom statuses (already read
  into `BeadsData.customStatuses`).
- **Status `hooked` or `pinned`:** tools set these, so they cannot be chosen, and an issue that has one keeps its status
  and assignee read-only (no dragging either). Its priority, type and labels stay editable **[call]**.
- **Type:** the nine core types (task, bug, feature, chore, epic, decision, spike, story, milestone) plus custom types
  already used in the project. System types (message, molecule, gate, event) are shown read-only.
- **Assignee:** "Me" (once the app knows the user's name for this project), "Nobody", names already used in the project (creators, too), "Other…" with a text field.
- **Labels:** remove with ×; add from the project's labels or type a new one. Labels are trimmed and must not be empty
  or contain a comma (`bd` splits on commas).

### Card context menu (Board and Focus)

Priority ▸, Status ▸, Type ▸, Assignee ▸, Labels ▸, with the same options, and Copy ID.

### Dragging on the Board

The target column decides the action. Dropping on the card's own column does nothing. While dragging, columns that
accept the card are highlighted; the others are not drop targets.

| From ↓ / To → | Ready | In Progress | Backlog | Done |
|---|---|---|---|---|
| Ready | – | claim | defer | close |
| In Progress | release | – | defer | close |
| Blocked, status `blocked` | set `open` | set `open`, claim | defer | close |
| Blocked, status `open` (dependency) | not allowed | claim | defer | close |
| Backlog | undefer | undefer, claim | – | close |
| Done | reopen | reopen, claim | defer | – |

- **Nothing can be dropped on Blocked** **[owner]**. The column normally follows from dependencies. The `blocked` status
  can still be set from the Status menu **[call]**.
- **Ready is not a target for any card with open blockers** that is in the Blocked column, whatever its status. The
  reason is on the card already ("Blocked by …").
- Undeferring or reopening an issue that has open blockers puts it in Blocked, where the board rules place it.
- Empty Blocked stays hidden as today; it is not a target anyway.

### One rule for drag and menu

A drop on Ready, In Progress, Backlog or Done means "make the status `open`, `in_progress`, `deferred` or `closed`". The
Status menu does the same for those four values and simply sets any other status. What runs depends on the issue's
current status, not on its column, so custom statuses need no separate table. If the status already is the wanted one,
nothing happens.

| Wanted status | Commands |
|---|---|
| `open` | from `in_progress`: `unclaim` (clears the assignee), or `update --status=open` if nobody is assigned; from `deferred`: `undefer`; from `closed`: `reopen`; from anything else: `update --status=open` |
| `in_progress` | first reach `open` as above if the status is not `open`, then `update --claim` (assigns the issue to the user) |
| `deferred` | `defer` |
| `closed` | `close` |
| any other | `update --status=<status>` |

- `undefer` is used instead of `update --status=open` because the latter leaves an old "defer until" date behind.
- The two-step claim is needed because `bd` refuses to claim `blocked`, `deferred` and `closed` issues.
- From the menu, `open` can be chosen for an issue with open blockers: the status changes, the card stays in Blocked.

### When the app asks first

The app asks before it takes work away from somebody else or closes something unfinished. One dialog lists every reason:

- **The issue is `in_progress` under another name**, and the edit closes, releases, defers or reassigns it. See "The
  user's name" for whose work this protects.
- **Closing with open blockers or open children.** The same goes for a custom status of category "done". As in `bd`, a
  child or blocker is open until its own status is `closed`; a custom "done" status is not enough.

An issue that is only assigned to another name, without being in progress, closes without a question; `bd` allows that
since 1.4.1.

Claiming an issue assigned to another name is refused, not confirmed: "Taken by alice". The user can reassign it first.

**Forcing.** `bd` has one `--force` that switches off all of its checks at once. So the app works out the reasons again
on the fresh working copy:

- nothing there that `bd` would refuse: the command runs without `--force`;
- every reason found, including which blockers and children, was in the dialog the user confirmed: it runs with
  `--force`;
- anything else: the edit is dropped with an explanation.

`--force` would also switch off checks the user could not have confirmed, because the board does not show what they are
about: a blocking dependency on another project (`external:`), or a child the app leaves out (templates, ephemeral
issues, rows it cannot read). Closing such an issue is never forced. If it would need `--force`, the edit is refused;
otherwise the plain command runs and `bd` decides.

Pinned issues and gates are never force-closed. If `bd` refuses for a reason the app did not foresee, the edit is
dropped and `bd`'s reason is shown. One known case: since 1.4.0 `bd` does not claim or close an issue that waits for a
capability of another project (an `external:` dependency). `bd` may print warnings before the reason, so the app must
not simply show the first line.

### Pending, saved, failed

- The card changes immediately and carries a small "sending" mark until the edit is on the remote.
- The window subtitle shows "sending N changes…" while anything is pending.
- **Someone changed the same thing first:** the edit is dropped, the card shows the new value, and a message says so:
  "bd-12: priority is now P0 (changed by someone else). Your change was not applied."
- **Offline or a remote error:** edits stay pending and are retried after 30 s, then at doubling intervals up to 10
  minutes, and when the app comes to the front. This timer is separate from polling and also runs in "Only manually"
  mode. A banner offers **Retry** and **Discard**.
- **The project becomes read-only** while edits wait (the key has no write access, another schema, the bundled `bd` does
  not work, an app update supports a different schema): the edits are dropped, and a message lists them with the reason
  **[call]**. After "no write access" the project stays read-only until the app restarts or the project
  gets another SSH key.
- **While another project is on screen**, the project's row in the sidebar has a mark if there are messages or edits
  that could not be sent. Its help text says which, with the first line of the error. The mark goes away when the
  messages are closed and sending works again.
- **Quitting with pending edits** is allowed: they are saved on disk and sent after the next launch **[call]**.
  Edits that were pushed but not synced yet are saved as well, so that the next sync doesn't announce them as news.
- **Removing a project with pending edits** asks first, because they would be lost.

The user's own edits produce no notifications and no "changed" highlight.

### The user's name

`bd` records who made each change. The app writes under **the same name as the owner's terminal and agents [owner]**.

The app cannot simply look that name up. In a terminal `bd` takes `BEADS_ACTOR`, then git's `user.name` for that
repository, then the macOS login. The app has no checkout, so it sees only a global git name, and that may be missing:
on the owner's Mac the name is set only inside the repository. A wrong guess would quietly create a second name. So the
name belongs to the project **[call]**:

- The app has a candidate: the name last used in another project, or else git's global `user.name`. If the candidate
  already occurs in this project's data (creator or assignee of some issue), the app uses it without asking.
- Otherwise it asks once, on the first edit in that project: "Which name do you use here?", with the names found in the
  project's data and a text field. The dialog says that the name is visible to everyone who can read the repository.
- The macOS login is never used without asking. The name can be changed with "Name in beads…" in
  the project's context menu in the sidebar.

What follows from sharing a name, accepted by the owner:

- The app cannot tell the owner's agents from the owner. Closing, releasing or postponing a card that an own agent is
  working on raises no question. Questions are only about other people's names.
- An agent can claim a card the owner has already claimed in the app: `bd` sees its own name and agrees.

### Read-only projects

If a project cannot be edited, its controls look like today's text, dragging does not start, and the inspector shows one
line with the reason, for example: "Read-only: this project uses beads schema 66, the app edits schema 74. How to
upgrade a project…", where the last part links to the guide.

## How edits are sent

One serial queue per project; projects are independent. Each project has a hidden **working copy** (a beads workspace)
at `projects/<id>/workspace/`, separate from the read snapshots. It is created on the first edit, can be deleted at any
time, and never holds anything that exists nowhere else.

**The app never merges.** It takes the remote's current state, re-applies the user's edits and pushes. When two sides
changed the same field, `bd`'s own merge keeps the later edit and only prints a notice. In a test an issue that an agent
had closed went back to in progress that way. Re-applying lets the app see the conflict and tell the user.

For all pending edits of a project:

1. **Refresh** the working copy with the bundled `dolt`: fetch and hard-reset to the remote's `main`, or clone if there
   is no copy. A copy that cannot be refreshed is cloned again and replaced when the clone is complete: the reason
   may also be git or the connection. A clone or a fetch may take 30 minutes, a push 10. A complete clone is kept if `bd init` fails after it, and the next try only fetches into it.
2. **Check** with `dolt`, before any `bd` command runs, that beads tables are real tables, not views (the reader's
   rule), and that the schema version is the supported one. beads' own views `ready_issues` and `blocked_issues` are
   expected, with exactly the text `bd` gives them. If the check fails, stop: the project becomes read-only.
3. **Apply** each edit in order:
   - read the issue from the copy; if it is gone, drop the edit and say so;
   - if it already has the wanted value, the edit is done;
   - if a field the edit depends on differs from what the user saw, drop the edit and say so. Priority and type depend
     on themselves; assignee and status changes depend on both status and assignee. Adding or removing a label depends
     on nothing;
   - check the reasons for confirmation again (see "Forcing");
   - run the commands, then read the issue back. The result counts, not the exit code: `undefer` and `reopen` exit 0
     even when they did nothing. If the wanted value is not there, return the copy to its state before this edit and
     report the reason;
   - a `bd` that crashed, timed out or no longer works on the copy has not refused anything: the edit stays pending.
4. **Check the copy again**, with `dolt`: everything from step 2, and that nothing is left uncommitted, because a push
   publishes only commits. `bd` 1.4.2 should not upgrade a database without consent; this is
   the second safety net. If the version changed, delete the copy and stop. Nothing has been published at this point.
5. **Push** with `dolt`. If it is rejected because someone else pushed, go back to step 1. After 3 rejections in a row,
   treat it as a remote error. Whether there is anything to push is decided by the remote's `main`: a commit left in the
   copy by a failed push is not saved. If the push fails and neither the remote nor the connection is to blame, the copy
   is deleted. After a push, a copy with more than 10 MB of new data is compacted with `DOLT_GC` (100 to 180 edits,
   less than a second).
6. **Sync** the project the normal way. The edits stop being "pending" with the first sync that starts after the push.

**`bd` never uses the network.** `dolt` clones, fetches and pushes; `bd` only edits the local copy. Tested offline with
`bd` 1.4.2 and `dolt` 2.8.4: a workspace made by a local `bd init`, its database replaced by a `dolt` clone, and the
`project_id` in `metadata.json` set to the one stored in the database. Another `bd` 1.4.2 pulled the result without
problems. So the database is checked before `bd` opens it, and a clone cannot upgrade the schema (`bd init --remote`
still can, without asking).

Edits made while a push is running go together into the next round. Several edits of one field are compared with each
other in order, so P2 → P1 → P0 is not a conflict with itself. If a push times out but did arrive, step 3 finds the
wanted values already there.

**Showing edits early.** Pending edits are applied to the last `BeadsData` before the `BoardIndex` is built, so columns,
blockers, epic progress and filters all follow from the existing rules. New snapshots arriving meanwhile get the same
treatment.

**Change detection** (notifications, highlights) compares snapshots without pending edits. Before comparing, the user's
own edits are applied to the old one: those saved since then, and pending ones that the new snapshot already contains
(their push landed, but the app did not learn it). Pending edits of one issue are judged together, in order: a claim
followed by a close counts as contained when the issue is closed under the user's name. What is left is other people's
changes; an edit that was dropped never shows up as a change.

**Speed.** A local command takes about 0.4 s. Over SSH, `dolt` 2.8.4 cloned this repository's beads data in 6 s and
fetched in 6 s, using the Mac's own ssh setup. In the spike a push to GitHub took about 12 s with a shared connection,
which the app uses, and 23 s without.

In the spike `bd` pushed; pushing with the bundled `dolt` over SSH has not been tried, only to a local git remote. **The
plan's first task is to prove clone, fetch, reset and push over SSH the way the app connects** (project key, pinned host
keys, shared connection), against a disposable private repository, with timings.

### What other `bd` users do to the app's edits

An agent with unsent changes merges when it pulls. With `bd` 1.3.x such a merge could drop labels and comments that
others had pushed. That is fixed since 1.4.0 (beads #7811): with 1.4.2 on both sides, labels survived in 6 of 6 runs and
comments in 2 of 2, in the scenarios that lost them with 1.3.x. A `bd` 1.3.x with an embedded database, the usual setup,
refuses schema 74, so it cannot bring the bug back to a project the app edits.

What remains: if an agent changed the same field at about the same time, the later edit wins, and that can be the
agent's. The next sync shows it as an ordinary change by someone else. Labels added on both sides are all kept.

## Constraints

### Security

The database comes from an untrusted repository, and `bd` is a new program that opens it.

- `bd` runs with a cleared environment, a private `HOME` inside the app's data folder, metrics off and `--sandbox` (no
  automatic push). It must not read the user's own `bd` or git configuration, or run hooks. `BD_ALLOW_MIGRATE` and
  `BD_ALLOW_REMOTE_MIGRATE` are never set. The user's name is passed with `--actor`.
- Every `bd` command runs under `sandbox-exec` with no network and the same file limits as `dolt` reads today. Tested
  with 1.4.2.
- Only `dolt` clone, fetch and push get network access. They use the project's SSH key, pinned host keys and options
  exactly as existing `git` calls do.
- The check before `bd` opens the copy also refuses all SQL that `bd` itself did not put there, because writes could run
  it: triggers, stored procedures, events, generated columns, and any expression default, CHECK constraint or view whose
  text is not one that `bd` 1.4.2 creates. This matters: a generated column with `LOAD_FILE('…')` made an ordinary edit
  publish a file from the user's Mac (reproduced).
- As a second line, `bd` and the `dolt` that reads the data can read only what they need: their own folders and program,
  Apple's system folders and the time zone (dolt fills in dates in local time). `bd` gets the real git, found with
  `xcrun --find git`, because `/usr/bin/git` looks for it in places that are closed. Amended after stage 1: at first only
  the usual places for the user's files were closed.
- What runs in the sandbox must not reach the unsandboxed `dolt` that follows. The git repository `dolt` keeps inside the
  database folder and the file with the push address are not writable from the sandbox, and the address is compared again
  before each push.
- No shell. Issue ids are validated with the reader's rule and must not start with `-`. Values are passed as
  `--flag=value`, so a value starting with `-` is not taken for a flag.
- **Git author.** `dolt push` makes git commits on `refs/dolt/data` and on a small branch `__dolt_remote_info__` that
  `bd` pushes maintain as well. Without a git identity they carry the macOS user's full name and the computer's name,
  visible to everyone who can read the repository. The app sets `GIT_AUTHOR_*` and `GIT_COMMITTER_*` to a neutral
  "BeadsDesktop" identity **[call]** for `dolt push`, and for the commit `bd init` makes in the hidden workspace's own
  git repository (tested for `dolt push`). That repository has no remote and is never pushed.

### Bundle and build

- `bd` goes to `Contents/Helpers/bd`, signed with the app's identity and hardened runtime like `dolt` (an ad-hoc signed
  copy with hardened runtime ran fine). Its MIT licence ships with it.
- The app grows by about 145 MB, to roughly 265 MB; the compressed download by about 49 MB.
- CI and release builds fetch the pinned `bd` the way they fetch `dolt`. So does the weekly dolt update workflow.
- **Two Dolt engines write the same working copy:** `bd` 1.4.2 has Dolt 2.6.0 built in, the bundled `dolt` is 2.8.4 and
  gets weekly updates. The two worked together in the tests. An offline test that alternates `dolt` and `bd` on one copy
  (clone, edit, push, fetch and reset, edit, push) must pass before a `dolt` update is merged.
- A test compares the schema the bundled `bd` reports with the database it creates, and checks that the app's reader
  supports that schema.
- README changes: no longer "read-only", the second bundled binary, how to update it, how editing works, which projects
  can be edited and how to upgrade an older one.

### Compatibility

- Reading keeps working for every schema it reads today; only editing needs an exact match.
- No missing-`bd` mode: if the bundled `bd` fails its self-check, projects are read-only with a warning, like today's
  `toolWarning`.

## Verification

- **Unit:** every cell of the drag table and every current/wanted status pair maps to the right commands; the
  confirmation reasons; when `--force` is allowed; own and dropped edits produce no change notifications; what an edit
  depends on; when the app asks for the user's name and when it does not; applying pending edits to `BeadsData`; queue
  behaviour (order, grouping, retry, restart from disk).
- **Offline integration** (bundled `bd` + a local git remote, runs in CI): each action end to end; an agent changes the
  same field first; an agent pushes between refresh and push; both sides comment and edit, and no comment is lost; the
  app's labels survive an agent's merge with a conflict; a schema 66 database is refused and the remote ref does not
  move; `bd` refusing a command leaves earlier edits intact; pushed git commits carry the neutral author.
- **Over SSH** (opt-in through environment variables, against a disposable private repository only): one edit end to
  end, with timings. It must never write to a repository not named for this purpose.
- **By hand:** drag every column pair in the Debug app; quit during a push and relaunch; edit offline and reconnect.

## Left to the builder

- Module and type names, file formats, how the drag and menus are built in SwiftUI, exact wording and icons.
- How the working copy is returned to the state before a failed edit. Each `bd` command makes one Dolt commit, and
  `dolt reset --hard` to the commit before the edit worked in a test.
- Whether network steps can also run under a file-limited sandbox, given ssh's shared connections.
