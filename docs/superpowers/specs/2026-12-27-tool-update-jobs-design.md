# New tool versions run without a write token — design

Bead: `beads-desktop-oqj`. Approved 2026-12-27. Items marked **[call]** are the author's choices, not the owner's.

## Why

The macOS job of `update-tools.yml` runs a freshly downloaded `dolt` or `bd`: the schema check, the tests, the Debug
build. The same job holds a token that may push, open pull requests and start workflows, and the checkout saves it on
disk. A compromised release could take it. The design of 2026-12-25 left this for later; this one replaces its last
point under "What does not change".

GitHub's runners are thrown away after each job, so it is enough that the new tool and the token never share a job.

## What changes

`update-tools.yml` still finds the new versions, now with read access only. For each tool it calls a new workflow,
`update-tool.yml`, with two jobs:

| | `test` (macOS) | `pull-request` (Ubuntu) |
|---|---|---|
| Token | read only, not saved by the checkout | write |
| Runs the new tool | yes | never |
| Does | pin, schema, licences, tests, Debug build | pin, commit, pull request, closes the older ones |

Each tool has its own pair of jobs, so a failing `dolt` still doesn't stop the pull request for `bd`.

**What the second job takes from the first.** Everything there may be forged, so it is data, never a patch or a script:

- the outcome of the tests and of the licence script: `success`, `failure` or `skipped`, nothing else;
- the two schema numbers: digits only;
- the sha256 of the tested file: it must equal the one that the second job finds itself **[call]**;
- the logs and the text of the licences: regular files. The licences are committed only for `bd`, and only if collected.

Anything else stops the job without a pull request. Text from the logs can't become Markdown in the pull request.

**The second job pins the version itself**, in its own checkout: `scripts/update-<tool>.sh --pin-only <version>`
downloads the release, records the sha256 (for `bd`, compared with `checksums.txt` as before), and stops before
unpacking or running it. So the first job cannot change `scripts/fetch-<tool>.sh`, which later runs on developers' Macs
and in the release job.

**A test of `open-update-pr.sh`**, with a stand-in for `gh` and forged reports. It runs in a small Ubuntu job of
`ci.yml` **[call]**: the script moves from macOS to Ubuntu, and otherwise a mistake would show only at the next update.

**README**, "Keeping dolt and bd up to date": which job does what, and why.

## What does not change

- When the pull request is normal, a draft, or not opened at all; its text; which older ones are closed.
- A person merges every update. That is also the only protection against a tool that forges its own test results: the
  first job runs it, so its logs and outcomes prove nothing against an attacker.
- `Tests and build` stays the only required check.

Who fails when there is no pull request:

| What fails | Where it stops |
|---|---|
| Download, schema check, Debug build; tests of `dolt` | `test`; `pull-request` is skipped |
| Tests of `bd`, not because of a new schema or SQL | `pull-request`, as `open-update-pr.sh` decides today |
| A report that is not as described above | `pull-request` |

## Added to the same pull request

The owner asked for the two tasks that this work had left over.

**The release job runs neither tool** (`beads-desktop-20w`). It holds the signing certificate, and it ran both tools
only because the fetch scripts asked them for their version. Now `fetch-dolt.sh` and `fetch-bd.sh` never run what they
fetch, anywhere **[call]**. To see whether `Vendor/` is up to date, they note the sha256 of the release, of the program
and of the licence, and compare. A `Vendor/` from before is fetched once more. Fetching before the certificate is
imported was the other way, and protects less: a tool that has run can leave a process behind and wait. The token that
may write goes only to the step that publishes, and the checkout doesn't save it.

**Two leftovers of forged reports** (`beads-desktop-a5r`):

- A text longer than GitHub takes stops `open-update-pr.sh` before it commits. Before, the branch was already pushed and
  blocked the next runs. Honest logs fit, because every quote is cut by lines and bytes.
- The second job downloads the report by the id that its own first job gives, not by name. The other tool's job can still
  delete it: then there is no pull request, but never one with a swapped report.

## Approaches

1. **A called workflow with two jobs for each tool** — chosen. One more file, but the jobs of a tool depend only on
   each other.
2. Two matrix jobs in one file. When one tool fails, GitHub skips the second job for both, unless conditions work around
   it, and the outputs of a matrix overwrite each other.
3. One job that gets the token only in its last steps. Almost free, but no protection: the tool can leave a process
   behind or replace `gh`, and wait.

## How it is proved

Before merging:

- The test of `open-update-pr.sh`, on macOS and Ubuntu: every kind of pull request, and forged reports (another schema
  text, an unknown outcome, a link instead of a file, another sha256, Markdown in a log).
- `actionlint` on the workflows.
- On this Mac, the steps of both jobs with real tools: `dolt` 2.8.4 → 2.8.6 and `bd` 1.4.1 → 1.4.2. The second job runs
  in a Linux container without `Vendor/`, with the stand-in for `gh`.

- For the release job: the test of the fetch scripts, and `scripts/build-release.sh --dmg` on this Mac with stand-ins for
  both tools that leave a trace when they run.

After merging, on GitHub: the next release (the certificate and publishing can't be tried before), and the first run, by hand with the owner's consent, or the one scheduled for 2027-01-01. It opens
a real pull request for `dolt`. Its log shows the permissions of each job.
