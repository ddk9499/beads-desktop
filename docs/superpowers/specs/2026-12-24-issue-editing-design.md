# Editing issues from the app (stage 1: quick edits)

Date: 2026-12-24. Status: draft, waiting for the owner's approval.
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

**`bd` 1.3.4** (darwin arm64), pinned by version and sha256 like `dolt` **[call]**.

- beads databases carry a schema version. All 1.3.x releases use 66; 1.4.0–1.4.2 use 74.
- The owner's installed `bd` is 1.3.1, and all projects in the owner's app are at 66. 1.3.4 is the newest release with
  that schema, and 1.3.1 pulled from and pushed to a database written by 1.3.4 without problems.
- 1.4.2 would be harmful today: cloning a schema 66 database with it upgraded the copy to 74 without asking, and
  after a push `bd` 1.3.1 refused to work with that database ("schema version mismatch").

Consequence: a project whose schema is not 66 is read-only in the app, with the reason shown. When the owner moves
their machines to 1.4.x, the app has to ship a newer `bd` in a new release. There is no automatic update for `bd` (unlike
`dolt`): changing its schema decides which projects can be edited, so a person makes that change **[call]**.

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
- **Assignee:** "Me", "Nobody", names already used in the project, "Other…" with a text field.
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

The app asks before it takes work away from somebody or closes something unfinished. One dialog lists every reason:

- **The issue is `in_progress` under another name**, and the edit closes, releases, defers or reassigns it. See "The
  user's name" for how this tells agents from the user.
- **Closing with open blockers or open children.** The same goes for a custom status of category "done".
- **Closing an issue assigned to another name**, in any status: `bd` refuses that too.

Claiming an issue assigned to another name is refused, not confirmed: "Taken by alice". The user can reassign it first.

**Forcing.** `bd` has one `--force` that switches off all of its checks at once. So the app works out the reasons again on
the fresh working copy:

- nothing there that `bd` would refuse: the command runs without `--force`;
- every reason found, including which blockers and children, was in the dialog the user confirmed: it runs with `--force`;
- anything else: the edit is dropped with an explanation.

Pinned issues and gates are never force-closed. If `bd` refuses for a reason the app did not foresee, the edit is dropped and `bd`'s reason is shown.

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
  **[call]**. After "no write access" the project stays read-only until the app restarts.
- **Quitting with pending edits** is allowed: they are saved on disk and sent after the next launch **[call]**.
- **Removing a project with pending edits** asks first, because they would be lost.

The user's own edits produce no notifications and no "changed" highlight.

### The user's name

`bd` records who made each change. The app needs one name for all projects: Settings → "Your name in beads" **[call]**.

- It is asked for on the first edit and should **differ from the name used in the terminal** **[call, needs the owner's
  view]**. `bd` in a terminal uses `git user.name`, so the owner's agents already work under the owner's name. With the
  same name in the app, taking a card away from an agent would raise no question, and an agent could take over a card the
  owner has claimed, because `bd` would see its own name on it.
- The field is prefilled with `<git user.name> (app)`, with a line explaining why. Any name is accepted.
- The dialog says that the name becomes part of the project's history, visible to everyone who can read the repository.
- It is not optional: without a name there is no editing.

### Read-only projects

If a project cannot be edited, its controls look like today's text, dragging does not start, and the inspector shows one
line with the reason, for example: "Read-only: this project uses beads schema 74, this version of the app edits
schema 66."

## How edits are sent

One serial queue per project; projects are independent. Each project has a hidden **working copy** (a beads workspace) at
`projects/<id>/workspace/`, separate from the read snapshots. It is created on the first edit, can be deleted at any
time, and never holds anything that exists nowhere else.

**The app never merges.** It takes the remote's current state, re-applies the user's edits and pushes. Reason: when both
sides had edited the same fields and commented, letting `bd` 1.3.1 and 1.3.4 merge on the app's side lost the agent's
comment in every run (4 of 4), and later syncs did not bring it back. Taking a fresh copy and re-applying kept both comments (3 of 3).

For all pending edits of a project:

1. **Refresh** the working copy with the bundled `dolt`: fetch and hard-reset to the remote's `main`, or clone if there is
   no copy. A copy that cannot be refreshed is deleted and cloned again.
2. **Check** with `dolt`, before any `bd` command runs, that beads tables are real tables, not views (the reader's rule),
   and that the schema version is the supported one. If not, stop: the project becomes read-only.
3. **Apply** each edit in order:
   - read the issue from the copy; if it is gone, drop the edit and say so;
   - if it already has the wanted value, the edit is done;
   - if a field the edit depends on differs from what the user saw, drop the edit and say so. Priority and type depend on
     themselves; assignee and status changes depend on both status and assignee. Adding or removing a label depends on
     nothing;
   - check the reasons for confirmation again (see "Forcing");
   - run the commands, then read the issue back. The result counts, not the exit code: `undefer` and `reopen` exit 0 even
     when they did nothing. If the wanted value is not there, return the copy to its state before this edit and report
     the reason.
4. **Check the schema version again**, with `dolt`. `bd` may upgrade a database when it opens it. If the version changed,
   delete the copy and stop. Nothing has been published at this point.
5. **Push** with `dolt`. If it is rejected because someone else pushed, go back to step 1. After 3 rejections in a row,
   treat it as a remote error.
6. **Sync** the project the normal way. The edits stop being "pending" with the first sync that starts after the push.

**`bd` never uses the network.** `dolt` clones, fetches and pushes; `bd` only edits the local copy. Tested offline with
1.3.4: a workspace made by a local `bd init`, its database replaced by a `dolt` clone, and the `project_id` in
`metadata.json` set to the one stored in the database. `bd` 1.3.1 on the other side pulled the result without problems.
So the database is checked before `bd` opens it, and a clone cannot upgrade the schema (cloning with `bd` itself can).

Edits made while a push is running go together into the next round. Several edits of one field are compared with each
other in order, so P2 → P1 → P0 is not a conflict with itself. If a push times out but did arrive, step 3 finds the wanted
values already there.

**Showing edits early.** Pending edits are applied to the last `BeadsData` before the `BoardIndex` is built, so columns,
blockers, epic progress and filters all follow from the existing rules. New snapshots arriving meanwhile get the same
treatment.

**Change detection** (notifications, highlights) compares snapshots without pending edits. Before comparing, edits that
the new snapshot contains for the first time are applied to the old one. What is left is other people's changes; an edit
that was dropped never shows up as a change.

**Speed.** Local commands take about 0.3 s. In the spike a push to GitHub over SSH took about 12 s with a shared
connection, which the app uses, and 23 s without.

In the spike `bd` pushed; pushing with the bundled `dolt` over SSH has not been tried, only to a local git remote. **The
plan's first task is to prove clone, fetch, reset and push over SSH** against a disposable private repository, with timings.

**A label can disappear after it was saved.** If an agent with unsent changes pulls, and it had changed the same field of
the same issue as somebody else, `bd` 1.3.x merges badly: labels and comments that others pushed in the meantime, on any
issue, go missing on the remote. In tests labels came back when that same agent copy wrote again (3 of 3); if the copy is
deleted first, they are gone. Without such a collision nothing was lost. This is a `bd` bug between any two `bd` users (seen with 1.3.1 and 1.3.4), and
the app cannot prevent it. Fields such as priority are not lost this way; the later edit wins.

The app therefore remembers labels it added for 24 hours. If a later snapshot lacks one, it says so and offers **Add
again**: "bd-12: the label auth is gone after someone else's push." It does not re-add on its own, because somebody may
have removed the label on purpose **[call, needs the owner's view]**.

## Constraints

### Security

The database comes from an untrusted repository, and `bd` is a new program that opens it.

- `bd` runs with a cleared environment, a private `HOME` inside the app's data folder, metrics off and `--sandbox` (no
  automatic push). It must not read the user's own `bd` or git configuration, or run hooks.
- Every `bd` command runs under `sandbox-exec` with no network and the same file limits as `dolt` reads today. Tested with
  1.3.4.
- Only `dolt` clone, fetch and push get network access. They use the project's SSH key, pinned host keys and options
  exactly as existing `git` calls do.
- The check before `bd` opens the copy also refuses SQL triggers and stored procedures, because writes could run them.
  Databases made by `bd` 1.3.x have none.
- No shell. Issue ids are validated with the reader's rule and must not start with `-`. Values are passed as
  `--flag=value`, so a value starting with `-` is not taken for a flag.
- `bd init` makes a commit in the hidden workspace's own git repository. It must use a neutral author, not the Mac
  user's name. That repository has no remote and is never pushed.

### Bundle and build

- `bd` goes to `Contents/Helpers/bd`, signed with the app's identity and hardened runtime like `dolt` (an ad-hoc signed
  copy with hardened runtime ran fine). Its MIT licence ships with it.
- The app grows from about 118 MB to about 260 MB; the compressed download by about 48 MB.
- CI and release builds fetch the pinned `bd` the way they fetch `dolt`. So does the weekly dolt update workflow: `dolt`
  now writes too, so its pull requests must pass the offline write tests.
- `bd` 1.3.4 cannot report its schema version. The supported number (66) is recorded next to the pinned version, and a
  test creates a database with the bundled `bd` and compares.
- README changes: no longer "read-only", the second bundled binary, how to update it, how editing works.

### Compatibility

- Reading keeps working for every schema it reads today; only editing needs an exact match.
- No missing-`bd` mode: if the bundled `bd` fails its self-check, projects are read-only with a warning, like today's
  `toolWarning`.

## Verification

- **Unit:** every cell of the drag table and every current/wanted status pair maps to the right commands; the confirmation
  reasons; when `--force` is allowed; own and dropped edits produce no change notifications; what an edit depends on;
  applying pending edits to `BeadsData`; queue behaviour (order, grouping, retry, restart from disk).
- **Offline integration** (bundled `bd` + a local git remote, runs in CI): each action end to end; an agent changes the same
  field first; an agent pushes between refresh and push; both sides comment and edit, and no comment is lost; a database at
  another schema is refused and the remote ref does not move; `bd` refusing a command leaves earlier edits intact; a
  label lost by an agent's merge is reported.
- **Over SSH** (opt-in through environment variables, against a disposable private repository only): one edit end to end,
  with timings. It must never write to a repository not named for this purpose.
- **By hand:** drag every column pair in the Debug app; quit during a push and relaunch; edit offline and reconnect.

## Left to the builder

- Module and type names, file formats, how the drag and menus are built in SwiftUI, exact wording and icons.
- How the working copy is returned to the state before a failed edit (each `bd` command makes one Dolt commit).
- Whether network steps can also run under a file-limited sandbox, given ssh's shared connections.
