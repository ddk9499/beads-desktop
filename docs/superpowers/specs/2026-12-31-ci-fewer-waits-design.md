# Less waiting for CI — design

Approved 2026-12-31. Update tools added on 2027-01-01.

## Why

From 24 to 27 December, GitHub gave no macOS runner to 12 of the 31 attempts of CI and Release that waited for one: it
ends such a job after 15 minutes with "The job was not acquired by Runner of type hosted even after multiple attempts".
Nothing had been tested or built, and each time a person had to notice it and press "Re-run". A release waited about
eight hours for that. These refusals come in bursts: 7 of the 12 within an hour and a half.

CI also ran again after each merge, on exactly the files that the pull request had been tested with (8 of 8 merges).

The repository is public, so standard runners are free. The goal is less waiting, not fewer minutes.

## What changes

1. **CI doesn't run on a push to `main`.** It still runs for every pull request to `main` and by hand
   (`workflow_dispatch`), which `update-tool.yml` uses for its pull requests.
2. **A new workflow, `rerun.yml`, runs CI, Release and Update tools again if GitHub had no runner for them.**
   - Only if every job that did not succeed has never got a runner. Failed tests, a failed build and a cancelled run
     stay as they are.
   - After a pause of 5, 10, 20, 40 and 80 minutes: at most five times, over about four hours. Then it fails and says so.
   - Not if there is a newer run of the same workflow for the same branch: running the old one again would cancel it. A run
     by hand also takes the place of a scheduled one, but not of one for a pull request, where CI tests the merge result.
   - If a person runs it again first, that attempt counts, and there is no second one. An attempt that a person starts
     later, for example after a real failure, is followed in the same way.

## Approaches

| Question | Considered | Chosen, and why |
|---|---|---|
| Runs on `main` | none; skip if the same files were tested; keep | none: comparing files is one more job with its own logic |
| Who runs it again | one job that follows the run to its end; one job per failed attempt | one job: GitHub's documentation doesn't say whether an attempt started with a workflow's token triggers `workflow_run` again |
| What "no runner" is | the state of the jobs (`cancelled`, `runner_id` 0 or null, in a run that failed); the text of the annotation | the state: the text is for people and may change |

## What it costs

- If the update of one tool fails for a real reason and the other one had no runner, both stay as they are, like any run
  with a real failure. A person runs the failed jobs again, or the second update waits for the next month.
- Two pull requests that work alone but not together are noticed only if the second one is updated before its merge.
  The setting "Require branches to be up to date before merging" (Settings → Branches) makes sure of that.
- The job of `rerun.yml` may wait for hours, on a standard Ubuntu runner, which is free for a public repository.
- A release may appear up to about four hours after it was started. To stop that, cancel the run of `rerun.yml` and then
  the release, if it is waiting or running. A newer release, whatever its tag, takes the place of one that waits.

## Security

`rerun.yml` holds a token with `actions: write`. `workflow_run` always takes the workflow from `main`, and its checkout
is `main` too: nothing from a pull request runs there. The name of the branch, which a fork chooses, is only sent as an
encoded parameter of a request.

## Not now

Draft pull requests without CI (GitHub counts a skipped check as passed), faster tests, another runner label, a runner
of our own.

## How it is proved

- The script: tests with a stand-in for `gh` that answers as GitHub's API did for these runs (job "Update scripts").
- Another public project has the same problem and sends the same request with a workflow's token: its jobs without a
  runner ran again and passed at the third attempt (run 52820320202 of `marketcalls/openalgo`). GitHub names
  `github-actions[bot]` as the one who started such attempts, which is how `rerun.yml` leaves them out.
- Update tools calls a workflow for each tool from a matrix. In other public projects that do the same, a second attempt
  ran only the failed part of the matrix again and kept the rest (runs 52835280184 of `pytorch/rl` and 53057256756 of
  `vercel/next.js`). So a pull request that is already open is not opened twice.
- `workflow_run` works only from `main`. So the rest is seen after the merge: no CI run for the merge itself, and the
  next attempt without a runner is followed by another one. GitHub's documentation doesn't say whether `workflow_run`
  starts for the CI of the pull requests for new tools, which a workflow's token starts. If not, they are not covered.
  Nor does it mention runs on a schedule: the first one of Update tools after the merge will show it.
