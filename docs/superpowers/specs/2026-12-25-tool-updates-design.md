# Monthly update pull requests for dolt and bd — design

Bead: `beads-desktop-kzk`, pull request #4. Approved 2026-12-25. Items marked **[call]** are the author's choices, not
the owner's.

## Why

The app ships two pinned tools. `dolt` already gets update pull requests; `bd` is updated by hand, so a new release is
easy to miss and every update repeats the same steps. The workflow should prepare the `bd` update as well.

The issue editing design (2026-12-24) ruled out automatic `bd` updates, because a new schema decides which projects can
be edited, and a person has to make that change. That stays true: the workflow only prepares a pull request, never
merges it, and says clearly when there is something to decide. This design replaces that paragraph.

## What changes

**One workflow for both tools.** `update-dolt.yml` becomes `update-tools.yml` ("Update tools") **[call]**. It runs on the
1st of each month and by hand. For each tool it takes the newest stable release that is at least 7 days old; if that is
newer than the pinned one and has no pull request yet, it prepares one: `deps/dolt-<version>` or `deps/bd-<version>`.
The two run side by side and don't stop each other. They change different files, so both can be open at once. A newer
pull request closes the older ones of the same tool, except those that a person has pushed to.

**`scripts/update-bd.sh <version>`**, like `update-dolt.sh`: pins the version and the sha256 in `fetch-bd.sh` and fetches
the tool. It also compares the sha256 with the release's `checksums.txt`.

**What happens with a new `bd`:**

| Result | Outcome |
|---|---|
| Same schema, same SQL, licences collected, tests and Debug build pass | normal pull request |
| The schema number differs from the pinned `bd`'s | **draft** |
| `bd` creates SQL that is not in `StoredSQL.createdByBd`, or no longer creates some of it | **draft** |
| `collect-bd-licenses.sh` fails (a library without a licence file, a changed text) | **draft**, without a Debug build |
| Anything else fails | no pull request, the workflow fails, as for `dolt` |

A draft starts with what has to be decided: the old and new schema number, the SQL that differs, or the message of the
licence script. Then come the failed tests and the matching steps of "Updating bd" in the README. CI runs on it too. With
a new schema or new SQL it fails until a person has made the change, so the draft cannot be merged by accident:
`Tests and build` is a required check.

Every `bd` pull request contains the pin and the new `Resources/Licenses/bd-libraries-LICENSES.txt`. The licence script
needs Go, which the job installs with Homebrew, as the README says.

**The version is written down once.** `reportsTheSchemaItWrites` expects the text `1.4.2`, so today it fails after every
update. It will check only the schema: `fetch-bd.sh` already verifies the version. The setup commands in the README lose
their version numbers.

**README:** "Keeping dolt up to date" and "Updating bd" describe the new workflow, what a draft means and what to do with
it. The steps by hand stay.

## What does not change

- A person merges every update, and users get it with the next app release.
- For `dolt`, a failing test still means no pull request.
- The app still edits only projects at the schema of the bundled `bd`, and never upgrades a schema.
- The new tool runs in a job that holds a token with write access to the repository. That is already so for `dolt`.
  Running it in a job without the token is worth doing, but separately: it gets its own bead **[call]**. Done since, see
  [the design of 2026-12-27](2026-12-27-tool-update-jobs-design.md).

## Approaches

1. **The workflow prepares a pull request, a person decides** — chosen. The most work, but the routine is automatic and
   the decision stays with a person.
2. Only a notice: the workflow opens an issue with the checklist. Simpler, but every update is still done by hand.
3. `bd` stays manual. No work, and releases are easy to miss.

## How it is proved

Before merging, on this Mac, with `gh` replaced by a stub that records the calls:

- Pinned to 1.4.1, updated to 1.4.2 with the real script: same schema, all tests, licences, Debug build, normal pull
  request.
- Schema and SQL: no two releases report different schemas (1.4.0 and older don't report one). So the tests run in copies
  that expect schema 73, or whose allow-list lacks what `bd` creates. The draft is made from their real output.
- The licence script fails: draft. An unrelated test fails: no pull request.
- Closing old pull requests: only the bot's, only of the same tool, only older versions, and none with commits by a person.

After merging, on GitHub: one run by hand, with the owner's consent, because it opens a real pull request (`dolt` 2.8.4 is
no longer the newest). It cannot be tried from the branch: a new workflow file can be started only once it is on `main`.
The first real `bd` pull request comes with the first release after 1.4.2.
