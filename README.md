# BeadsDesktop

Native macOS app for [beads](https://github.com/gastownhall/beads) issue trackers, working only from a git
remote URL over SSH — no local checkout of the project. It shows the issues and makes quick edits to them. Drag the
projects in the sidebar up or down to put them in your order; it is kept on this Mac.

- Bundle ID `uz.dkamaloff.beads`; display name set in `Config/App.xcconfig` (`APP_DISPLAY_NAME`).
- macOS 26+ (supported: 26 and 27 — the two latest majors), Apple Silicon.
- `dolt` and `bd` come inside the app, nothing else to install. The app is about 265 MB, most of it these two.
- Reads beads schema 60–74; edits schema 74 only.
- Design notes: `docs/spike-dolt-data-ref.md`, `docs/mvp-plan.md`,
  `docs/superpowers/specs/2026-12-24-issue-editing-design.md`.

## Editing

**What you can change:** priority, status, type, assignee and labels, in the inspector or from a card's context menu
on Board and Focus (which also has Copy ID). Selecting an issue in List, Epics or Graph opens the inspector. On the
Board you can also drag a card to another column:

| Drop on | What happens |
|---|---|
| Ready | status `open` (releases, undefers or reopens the issue) |
| In Progress | you claim it |
| Backlog | it is deferred |
| Done | it is closed |

Nothing can be dropped on Blocked, and a blocked card with open blockers cannot go to Ready. The app asks first before
it takes work away from somebody else or closes an issue with open blockers or children. An issue taken by someone else
cannot be claimed until you reassign it.

Some values belong to tools: an issue with status `hooked` or `pinned` keeps its status and assignee (and cannot be
dragged), and one of a system type (message, molecule, gate, event) keeps its type.

**Sending.** An edit shows at once and is sent in the background; the card is marked "sending" until it is on the
remote. If somebody changed the same field first, your change is not applied and a message says so. Offline or after a
remote error, edits wait and are retried (also after a restart), with **Retry** and **Discard** in a banner. If a
project becomes read-only while edits wait, they are dropped, and a message lists them with the reason.

The SSH key needs write access to the repository. After a push was refused for lack of it, the project stays read-only
("no write access"). Once the key has got access, restart the app. To use another key, right-click the project in the
sidebar and choose "SSH key…", or add the repository again with that key.

**Your name.** beads records who made each change, so use the same name as your terminal and agents. It is set per
project: if a known name (the one used in another project, or your global git `user.name`) already occurs in the
project's data, the app uses it; otherwise it asks once, on the first edit. To change it, right-click the project in the
sidebar → **Name in beads…**. The name is visible to everyone who can read the repository. Because the name is shared,
the app cannot tell you from your own agents and does not ask before changing what they work on.

**Which projects can be edited:** only those at the schema of the bundled `bd` (74, `bd` 1.4.x). Older ones are
read-only; see beads'
[upgrading guide](https://github.com/gastownhall/beads/blob/main/docs/getting-started/upgrading.md). A project whose
database contains SQL that `bd` did not create (a trigger, for example) is read-only too, because an edit could run it.
The app learns that with the first edit after each start; the edit is dropped with a message. The inspector shows why a
project is read-only. The app never upgrades a schema and never merges.

## Build

Requires Xcode 27+, [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
./scripts/fetch-dolt.sh          # pinned dolt → Vendor/dolt/dolt (checksum-verified, gitignored)
./scripts/fetch-bd.sh            # pinned bd   → Vendor/bd/bd     (checksum-verified, gitignored)
xcodegen generate                # BeadsDesktop.xcodeproj (generated, gitignored)
open BeadsDesktop.xcodeproj      # Run → "BeadsDesktop Debug" (the scheme uses Debug for every action)
```

**Production (Release) builds only by command:**

```sh
./scripts/build-release.sh            # → dist/BeadsDesktop.app
./scripts/build-release.sh --dmg      # … and the installer dist/BeadsDesktop-<version>.dmg (+ .sha256)
./scripts/build-release.sh --install  # … and copy to /Applications
BEADS_VERSION=0.2.0 BEADS_BUILD_NUMBER=12 ./scripts/build-release.sh --dmg   # set version/build number
```

A Release build started any other way (Xcode UI, plain `xcodebuild -configuration Release`) fails on purpose in the
"Guard Release builds" phase, so the production app is never launched by accident from Xcode.

## Releases

**GitHub Actions (main way, free for this public repo):** Actions → **Release** → Run workflow with a new tag such
as `v0.2.0` (or `gh workflow run release.yml -f tag=v0.2.0`). The workflow (`.github/workflows/release.yml`,
`xcode-27` runner) checks the tag, imports your signing certificate into a temporary keychain, builds the DMG with
`scripts/build-release.sh --dmg` (version = tag without `v`, build number = run number, Team ID verified), creates
the tag on the built commit and a GitHub Release with `BeadsDesktop-<version>.dmg` and its `.sha256`, then deletes the
keychain. It embeds and signs `dolt` and `bd` but never runs them, because the certificate is in the same job; only the
step that publishes gets a token that may write. If GitHub has no runner for it, it starts again by itself, so the release
may appear up to about four hours later (how to stop it: see "CI"). It doesn't if you start another release in the
meantime, whatever its tag. Repository secrets it needs:

| Secret | Value |
|---|---|
| `APPLE_CERT_P12_BASE64` | `base64 -i cert.p12` of the exported "Apple Development" certificate **with its private key** |
| `APPLE_CERT_PASSWORD` | the password chosen when exporting the `.p12` |
| `APPLE_TEAM_ID` | the certificate's Team ID |

Builds must be signed by the same team as the installed app, otherwise the in-app updater refuses them.

**Locally (fallback):**

```sh
scripts/release.sh v0.2.0 --dry-run     # checks + build, publishes nothing
scripts/release.sh v0.2.0               # build, show a summary, ask, then publish
```

It refuses to run with uncommitted changes, an unpushed commit, or an existing tag, and signs with
`Config/Signing.xcconfig`.

Without notarization (needs a paid Developer ID), macOS on another Mac asks to allow the app on first launch:
System Settings → Privacy & Security → "Open Anyway".

## In-app updates

The release app checks GitHub Releases of `ddk9499/beads-desktop` at launch (Settings → Updates; also
BeadsDesktop → Check for Updates…). If a release with a higher version (SemVer; pre-releases only when enabled) has
`BeadsDesktop-<version>.dmg`, it offers Install & Relaunch / Later / Skip This Version. Installing:

1. downloads the DMG in the background with progress (token: Keychain from Settings, else `gh auth token`; the token is
   sent only to api.github.com, never to the storage redirect);
2. verifies the SHA-256 from the release's `.sha256`, then the app inside: same bundle id, the release's version, valid
   code signature, and the same Team ID as the running app;
3. quits; a small script swaps the `.app` in place (restoring the old one if anything fails) and relaunches it.

The Debug app can check but never installs. End-to-end test without publishing anything: build an older release
(`BEADS_VERSION=0.0.9 scripts/build-release.sh`), copy `dist/BeadsDesktop.app` somewhere writable and run
`open --env BEADS_UPDATE_TEST_AUTOINSTALL=1 --stderr /tmp/upd.log <copy>` — it installs the newest release and logs each step.

## Keeping dolt and bd up to date

Both tools are pinned (version + sha256), in `scripts/fetch-dolt.sh` and `scripts/fetch-bd.sh`. These scripts never run
what they fetch; they compare checksums, also to see whether `Vendor/` is up to date.

- **Automatically:** `.github/workflows/update-tools.yml` runs on the 1st of each month (and via Actions → Update tools →
  Run workflow, e.g. before a release). For each tool, if the newest stable release that is at least 7 days old is newer
  than the pinned one, it pins it, runs the tests and a Debug build on macOS, and opens a pull request
  `deps/dolt-<version>` or `deps/bd-<version>` assigned to the repository owner, closing the older ones it replaces (not
  those that somebody else has pushed to). Merge it; users get it with the next app release. Release right away only for
  an urgent fix. Needs Settings → Actions → General → "Allow GitHub Actions to create and approve pull requests".
  If GitHub has no macOS runner for it, it is started again like CI (see [CI](#ci)).

  Until it is merged, a new release never runs next to a token that may write. In `update-tool.yml`, the job "Test" runs
  it and can only read; "Open pull request" can write, pins the version itself and never runs it. The second job takes
  the logs, the results and the licences from the first one, but a malicious release could forge those: green tests
  don't prove that it is harmless. Read the release notes and the change before merging.
- **dolt by hand:** `scripts/update-dolt.sh 2.8.0` (downloads, records the sha256, fetches), then `swift test`.
- **bd by hand:** see the next section.

`dolt` and `bd` (which has its own Dolt engine built in) write the same working copy, so the tests that alternate them
must pass before an update of either is merged. If updates of both are open, merge one and then update the branch of the
other, so that CI tests the two new versions together.

## Updating bd

A pull request for a new `bd` is a **draft** if something has to be decided or done by a person first; its text says what.
Check out its branch, do the steps below that it names, push, and mark it as ready. By hand, do all of them:

1. `scripts/update-bd.sh 1.4.2` (downloads, checks and records the sha256, fetches).
2. `swift test`. If `reportsTheSchemaItWrites` fails with "not in the allow-list", the new `bd` creates SQL (a view, a
   default, a constraint) that the app would refuse in every project. Look at what is new and what it does, then extend
   `StoredSQL.createdByBd`. With "not created by this bd", a new database no longer has something from the list: remove
   it. If databases that the new `bd` migrated from the old schema still have it, keep it and make the test allow that.
3. `scripts/collect-bd-licenses.sh` (needs Go: `brew install go`), and commit `Resources/Licenses/`: the licences of the
   libraries in `bd` ship with the app. The build fails if they are those of another version. The script can't see all of
   them: check that the ones it adds by hand (zstd, for example) are still those of the versions in this `bd`.
4. `scripts/bd-schema.sh` prints the schema that `bd` writes. If it is new, the app will edit only projects at that
   schema: projects still on the old one become read-only for users until they upgrade them. Say so in the release notes,
   change the number in the tests, and extend `BeadsReader.testedSchemaVersions` if it is above the tested range.

## Debug and Release are separate apps

| Configuration | App | Bundle ID | Icon |
|---|---|---|---|
| Release | `BeadsDesktop.app` | `uz.dkamaloff.beads` | `Resources/Icon/AppIcon.icon` |
| Debug | `BeadsDesktop Debug.app` | `uz.dkamaloff.beads.debug` | `Resources/Icon/AppIcon-Debug.icon` (orange) |

Both can be installed and run at the same time on one Mac. Everything keyed by the bundle id is separate:
Application Support data (projects, snapshots), preferences, notification permission, saved windows, and the ssh
control-socket folder (`/tmp/beads-<tag>-<uid>`). Identity lives in `Config/Debug.xcconfig` / `Config/Release.xcconfig`
on top of the shared `Config/App.xcconfig`.

## Signing (needed for notifications)

Builds are ad-hoc signed by default. macOS doesn't list ad-hoc apps in System Settings → Notifications and denies them,
so for notifications sign with an Apple Development certificate (free Apple ID is enough):

1. Xcode → Settings → Accounts → add your Apple ID → Manage Certificates → **+ Apple Development**.
2. `cp Config/Signing.example.xcconfig Config/Signing.xcconfig` and put your Team ID there.
3. `xcodegen generate` and rebuild.

## CI

`.github/workflows/ci.yml` fetches `dolt` and `bd`, then runs the BeadsKit tests, a Debug build and the tests of the app
model on every pull request to `main`. "Tests and build" is a required status check for merging into `main`. The workflow
that opens the PRs for new tools starts it for them (a bot's PR doesn't trigger workflows). CI doesn't run again after the
merge: `main` then has the files that were just tested, as long as the branch was up to date. Settings → Branches →
"Require branches to be up to date before merging" makes sure of that. To check `main` anyway, run
`gh workflow run ci.yml`.

GitHub doesn't always have a macOS runner: after 15 minutes it ends the job with "not acquired by Runner", and nothing has
run. Then `.github/workflows/rerun.yml` starts CI, Release or Update tools again, after 5, 10, 20, 40 and 80 minutes,
unless there is a newer run for the same branch. Failed tests and builds are not repeated. To stop it, cancel the run
"Rerun: …" in Actions, and then the run that it follows if that one is waiting or running: it goes on without "Rerun".

A second job of CI, "Update scripts", tests the script that opens the PRs for new tools, the two that fetch the tools and
the one that starts runs again. By hand: `.github/scripts/test-open-update-pr.sh`, `test-fetch-tools.sh` and
`test-rerun-without-runner.sh` in the same folder.

All macOS jobs use GitHub's macOS 27 image (label `xcode-27`) with its default Xcode. The app also supports macOS 26,
but nothing in CI tests it there: check a release on macOS 26 by hand.

## Tests

There are two sets: BeadsKit (`Packages/BeadsKit/Tests`) and the app model (`Tests/AppModelTests`).

```sh
cd Packages/BeadsKit
swift test                                            # unit and offline tests

# integration tests against real GitHub repos over SSH
BEADS_IT_DOLT=$PWD/../../Vendor/dolt/dolt \
BEADS_IT_SSH_KEY=~/.ssh/<key GitHub accepts> \
BEADS_IT_PRIVATE=git@github.com:<owner>/<private repo with beads data>.git \
BEADS_IT_OTHER_KEY=~/.ssh/<key GitHub does NOT accept> \
swift test

# one real edit and push; only to a disposable repository with `beads-write-test` in its name
BEADS_IT_WRITE_REPO=git@github.com:<owner>/beads-write-test.git \
BEADS_IT_SSH_KEY=~/.ssh/<key with write access> \
swift test --filter WorkingCopyRealHostTests
```

Suites that need `Vendor/dolt/dolt` or `Vendor/bd/bd` are skipped without them: run both fetch scripts first.
Mark a new suite that runs either tool with `.toolTurns`: only a few such tests run at once, because on a Mac with few
cores many of them together run into the app's own time limits.

The app model decides when to sync, send, ask and notify. Its tests run in Xcode with ⌘U, or, from the repository's
folder after `xcodegen generate`:

```sh
xcodebuild -project BeadsDesktop.xcodeproj -scheme BeadsDesktop -destination "platform=macOS,arch=arm64" \
  -derivedDataPath build/DerivedData test
```

They take seconds, never start the app, and need no network, `dolt` or `bd` (but the command builds the app as well, which
needs both). The remote, the tools, the notifications and the time are fakes (`Tests/AppModelTests/Fakes.swift`); each
test has a data folder and settings of its own. What the model gets from outside is listed in `App/AppServices.swift`: put
anything new that it talks to there, too, and the real one into `App/LiveServices.swift`, which the tests don't compile.

## How it works

1. `git ls-remote <repo> refs/dolt/data` (SSH, multiplexed) — cheap change check.
2. On change: `git fetch --depth=1` of that single ref into `Application Support/uz.dkamaloff.beads/projects/<id>/data.git`.
3. The ref's tree *is* a Dolt store: its files are laid out into `snapshots/<commit>/.dolt/noms/`.
4. The bundled `dolt sql -r json` reads beads tables (schema-adaptive; tested on schema 60–74).

Sending edits uses a hidden working copy per project (`projects/<id>/workspace/`), separate from the snapshots:

1. `dolt` fetches and hard-resets it to the remote's `main` (or clones it), then checks it: tables, foreign SQL, schema
   version.
2. The bundled `bd` re-applies each pending edit, unless somebody else changed what it depends on. `bd` has no network.
3. `dolt` repeats the whole check, makes sure that nothing is left uncommitted, and pushes; if someone else pushed
   first, start again from 1. A copy that has grown by more than 10 MB is compacted afterwards.
4. A normal sync follows. The app never merges and never upgrades a schema.

Data from the remote is untrusted:
- tree entries are validated (plain files only, strict names, size/count limits, known manifest format);
- only base tables are read — if a beads table is replaced by a SQL VIEW (code dolt would run) the snapshot is refused;
- reading with `dolt` and every `bd` command run under `sandbox-exec`: no network, writes only to the app's own
  snapshot or working copy and private config folders. They can read only those, macOS itself (system programs and
  libraries, the time zone), their own program and, for `bd`, the git of Xcode or the Command Line Tools; everything else
  on the Mac is closed. Collected output is capped and runaway processes are killed (SIGTERM → SIGKILL). Only `git` and
  `dolt` clone, fetch and push reach the remote, and these run without a sandbox;
- `bd` gets a cleared environment and a private `HOME`. Before it opens the working copy, all SQL that `bd` itself does
  not create is refused: views, triggers, procedures, events, generated columns, expression defaults, expression indexes
  and CHECK constraints, and also nonlocal tables (they live on another branch). Such a project is read-only;
- SQL never interpolates unvalidated strings;
- bead text is shown as inline markdown with http(s) links only (no HTML, images or other URL schemes);
- github.com host keys are pinned (the user's known_hosts is not consulted for it; the 2023 RSA key is revoked);
- dolt and bd metrics and dolt's version checks are disabled.

`scripts/verify-graph-vendor.sh [--upstream]` checks the vendored graph libraries against their recorded sha256
(and against the npm packages).

## Debugging the UI from a script (Debug builds only)

```sh
open "build/DerivedData/Build/Products/Debug/BeadsDesktop Debug.app" --args \
  -debugSelectProject gastownhall/beads -debugSelectIssue bd-7vb13 -debugPlainDetail YES \
  -debugSnapshot /tmp/shot.png -debugSnapshotDelay 8
```
Writes a PNG of the main window and quits; no screen-recording permission needed. Launch via
`open <app> --args …` (a directly started binary may get no window). In Graph mode (`-debugMode graph`)
`-debugGraphSnapshot <png>` also captures the web view.

To try the app without touching your own data, build it with its own bundle id
(`xcodebuild … PRODUCT_BUNDLE_IDENTIFIER=local.beads-write-test.app`) and start it with
`open --env CFFIXED_USER_HOME=<empty folder> <app> --args -debugNoNotifications YES`: its data goes to that folder, it
posts no notifications, and it does not ask macOS for permission on its own (**Allow Notifications…** in Settings still
does). The preferences are not redirected: they go to a domain named like the bundle id
(`defaults delete local.beads-write-test.app` removes them).
