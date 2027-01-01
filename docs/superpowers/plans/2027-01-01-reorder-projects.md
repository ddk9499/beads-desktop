# Reorder Projects Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Projects in the sidebar can be dragged up and down, and the order is kept after a restart.

**Architecture:** `.onMove` on the sidebar's `ForEach` calls a new method of `AppModel`, which reorders a copy of the
list and saves it through the existing `save(_:)`. The order is the order of the array in `projects.json`.

**Tech Stack:** SwiftUI (macOS 26+), Swift 6, Swift Testing, XcodeGen.

**Spec:** `docs/superpowers/specs/2027-01-01-reorder-projects-design.md`

## Global Constraints

- No new file format and no new field in `projects.json`.
- What can't be saved is not done: the list changes only through `AppModel.save(_:)`.
- No "Move to Top", sorting, groups or pinned projects.
- The repository is public: no names of private projects in code, tests, commits or `bd`.
- Push and pull request only after the owner has tried the Debug build and agreed.

## Review Focus

- A sync that was running during the move ends after it and saves its commit: the new order stays (Task 1, step 2).
- A sync begins or ends while a row is being dragged, which happens with every poll: the drag goes on and the project
  lands where it is dropped (Task 2, step 3).
- A project is dropped in the empty space below the list: it goes to the end or stays, and nothing else happens
  (Task 2, step 3).
- A project is dropped on the board, or a card on the sidebar: nothing happens (Task 2, step 3).
- The selected project is moved, or another one past it: the same project stays open (Task 2, step 3).

### Task 1: The order in the app model

**Files:**
- Modify: `App/AppModel.swift` (section "Projects", after `removeProject`)
- Create: `Tests/AppModelTests/ProjectOrderTests.swift`
- Modify: `Tests/AppModelTests/ProjectListTests.swift`

**Interfaces:**
- Produces: `AppModel.moveProjects(from offsets: IndexSet, to destination: Int)`, not throwing. The parameters mean what
  they mean in `onMove` and `Array.move(fromOffsets:toOffset:)`: `destination` is an index in the list before the move.

- [ ] **Step 1: Prove `.onMove` in the real app (throwaway).** Add `.onMove` to the sidebar's `ForEach` and a method
  that only reorders `projects`. Build with `PRODUCT_BUNDLE_IDENTIFIER=local.beads-reorder-test.app` and start it on an
  empty data folder with three public repositories (README, "Debugging the UI from a script"). Expected: a drag moves a
  row, a click selects a project, a right click opens the menu. If not, stop: the fallback is the owner's decision.
  Then `git checkout App`.
- [ ] **Step 2: Write the failing tests.** In `ProjectOrderTests`, each with the projects `o/r`, `o/second`, `o/third`
  (`TestApp` plus two `addProject`), compared by `remote.description`:
  - `aNewOrderIsKept`: `moveProjects(from: [2], to: 0)` gives `o/third, o/r, o/second`; then `(from: [0], to: 2)` gives
    `o/r, o/third, o/second`; the same after `relaunch()`.
  - `aSyncThatEndsLaterKeepsTheNewOrder`: a sync of `o/r` with new data waits at `syncGate`; `moveProjects(from: [0],
    to: 3)`; the gate opens. Then `o/r` has the new `lastCommit`, and the order is `o/second, o/third, o/r`, also after
    `relaunch()`.
  - `aProjectDroppedWhereItWasChangesNothing`: with `canSaveProjects = false`, `(from: [1], to: 1)` and
    `(from: [1], to: 2)` leave the order and give no notice, because nothing is written.

  In `ProjectListTests`, `anOrderThatCantBeSavedIsNotUsed`: with `canSaveProjects = false`, moving `o/r` below another
  project leaves the order, and the only notice of `o/r` begins with `"o/r was not moved. \(problem)"`. With `true`
  again the same move works.
- [ ] **Step 3: Run them.** `xcodegen generate`, then the `xcodebuild … test` command from the README ("Tests").
  Expected: the build fails because `moveProjects` does not exist. Add it with an empty body and run again. Expected: the
  new tests fail on the order or the missing notice, except `aProjectDroppedWhereItWasChangesNothing`, which guards
  against a needless write and is seen failing in step 4.
- [ ] **Step 4: Implement `moveProjects`.** Reorder a copy, return if it equals `projects`, `save` it. If that throws,
  `note("<displayName> was not moved. <error>", in: <id>)` for the moved project, as in `removeProject`. Write the
  early return last: without it `aProjectDroppedWhereItWasChangesNothing` must fail.
- [ ] **Step 5: Run all app model tests.** The same command. Expected: `TEST SUCCEEDED`.
- [ ] **Step 6: Commit** as "Let the app model reorder projects".

### Task 2: Dragging in the sidebar

**Files:**
- Modify: `App/BeadsDesktopApp.swift` (`RootView`, the `ForEach` over `model.projects`)
- Modify: `README.md` (the introduction)

**Interfaces:**
- Consumes: `AppModel.moveProjects(from:to:)` of Task 1.

- [ ] **Step 1: Sidebar.** `.onMove(perform: model.moveProjects)` on the `ForEach`.
- [ ] **Step 2: README.** One sentence in the introduction: projects can be dragged up and down in the sidebar, and the
  order is kept on this Mac.
- [ ] **Step 3: Check it in the isolated app of Task 1, step 1,** with "Check for changes: every 15 seconds". Expected:
  - a project can be dragged up, down and to the end; `projects.json` has the new order; so has the sidebar after a
    restart;
  - the open project stays open when it or another one is moved; a click still selects and a right click still opens the
    menu;
  - a drag held for 20 seconds, while the app polls, ends where it is dropped;
  - a project dropped below the list or on the board, and a card dropped on the sidebar, break nothing;
  - with the data folder read-only the row goes back, and the project's page says why.
- [ ] **Step 4: Run all tests:** the app model's as above, and `swift test` in `Packages/BeadsKit`. Expected: all pass.
- [ ] **Step 5: Commit** as "Drag projects in the sidebar to reorder them".

### Task 3: The owner tries it

- [ ] **Step 1:** Build the normal Debug app and open it with at least three projects in its own list.
- [ ] **Step 2:** After the owner's approval: push `feat/reorder-projects` and open a pull request to `main`. Expected:
  `Tests and build` passes.
