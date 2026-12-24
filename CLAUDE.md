# BeadsDesktop — instructions for Claude

Native macOS viewer for beads issue trackers. Build, releases, CI and tests: `README.md`.
Design notes: `docs/mvp-plan.md`, `docs/spike-dolt-data-ref.md`.

## Beads + Superpowers

Superpowers drives the process: brainstorming → spec → plan → execution → finishing the branch.
Don't skip its skills or replace them with `bd` commands. Beads (`bd`) keeps task status across
sessions and the project's long-term memory. `bd prime` hints are subordinate to this section.

1. **Registering a plan.** Right after writing-plans and before execution:
   - epic: `bd create --type=epic --title="<plan title>" --description="docs/superpowers/plans/<file>.md"`;
   - for each `### Task N` in the plan, a task:
     `bd create --parent <epic> --title="Task N: <title>" --description="docs/superpowers/plans/<file>.md, Task N"`.
     The description only links to the section; don't copy the plan text into bd;
   - order: `bd dep add <Task N+1> <Task N>`, unless the plan says the tasks are independent.
2. **Execution** (executing-plans / subagent-driven-development):
   - before a task: `bd update <id> --claim`;
   - steps inside a task are tracked in TodoWrite, as the skill requires;
   - task verified and committed: `bd close <id> --reason "<commit sha>"`;
   - next task: `bd ready`.
   Checkboxes in the plan file are optional: status lives in bd.
3. **Found along the way.** Work outside the current task becomes a new task:
   `bd create --title="..." --deps discovered-from:<current>`. Don't fix it silently and don't add it to the plan.
4. **No plan.** A typo or a one-liner needs no bead. Work longer than one session starts with a
   Superpowers spec and plan, not with tasks created directly in bd.
5. **Memory.** Lasting project facts and pitfalls: `bd remember --key <topic> "<1–3 sentences, link to the source>"`.
   Behaviour rules go here, in CLAUDE.md. Don't keep a MEMORY.md.
6. **Everything in bd is public.** This repository is public, and `bd dolt push` publishes issues, comments and
   memories to `refs/dolt/data`, history included. Never put secrets (tokens, passwords, certificates, API keys)
   or private details (other private projects, personal data) in bd or in commits.
7. **Git and sync.** Commits, branches and PRs follow the Superpowers skills. `bd dolt push` at the end of a session,
   if tasks or memory changed, is allowed without asking. If work happened on another machine, start with `bd dolt pull`.
   `.beads/config.yaml` holds the plain `github.com` URL; a machine that reaches GitHub through an SSH host alias
   overrides it in the gitignored `.beads/.env`: `BD_SYNC_REMOTE=git+ssh://git@<alias>/ddk9499/beads-desktop.git`.
8. **No `bd`** (for example, a claude.ai/code cloud session). Follow Superpowers as usual and don't track tasks in
   markdown. At the end, list the beads to create or close.
