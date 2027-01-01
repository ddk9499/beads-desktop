# Reordering projects in the sidebar — design

## Why

The sidebar shows projects in the order they were added. The user wants the project they work on now at the top, and
the ones they rarely open at the bottom. This changes rarely, so setting the order by hand is enough.

## What changes

- **Sidebar** (`RootView` in `App/BeadsDesktopApp.swift`): a project can be dragged up and down in the list, with the
  system's own insertion line (`.onMove` on the existing `ForEach`).
- **`AppModel`**: a method that moves projects in a copy of the list and saves it through `save(_:)`, like every other
  change to the list. Dropping a project where it was writes nothing.
- **Storage**: no new format. `projects.json` holds the projects in an array, and its order is the order in the sidebar.
  Files from older versions keep working, and older versions can read the new ones.
- **`README.md`**: a sentence that says so.

## How it behaves

- The order is kept after a restart. It belongs to this Mac, like the list itself.
- The selected project stays selected, wherever it or another one is moved. Running syncs, sends and open questions go
  on: they are tied to the project's id, not to its place.
- A new project is added at the end, as before.
- If the list can't be saved, the order stays as it was and the row goes back. A notice says so on the page of the
  project that was dragged, as for a removal that fails. If another project is open, the dragged one gets the orange mark
  in the sidebar.

## What is not included

- "Move to Top" in the context menu: with a handful of projects, dragging is as quick.
- Sorting by activity, groups, pinned projects, and the same order on several Macs.

## Approaches

1. **`.onMove`** — chosen. Little code, and it looks and works as in other Mac apps.
2. Own drag and drop, as for the cards on the board. Much more code; worth it only for dragging between groups. It is
   the fallback if `.onMove` gets in the way of selecting a project or of its context menu.
3. Sorting by activity. The list would move by itself, and the user wants to decide.

## How it is proved

- Tests of the app model: a new order is shown and is still there after a restart; an order that can't be saved is not
  used, and a notice says so; a project dropped where it was changes nothing.
- First in the real app, before anything else is built on it: dragging works, and a click still selects a project, a
  right click still opens its menu, and the selected project stays selected after a move.
- The user tries the Debug build, which has its own list of projects, before anything is pushed. Then a pull request.
