# macOS 27 Runner Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** CI, releases and dolt updates run on GitHub's macOS 27 runner, and nothing in CI depends on macOS 26.

**Architecture:** Only the runner label of the three existing macOS jobs changes, plus the README text about them.

**Tech Stack:** GitHub Actions, `xcode-27` image (macOS 27, Xcode 27).

**Spec:** `docs/superpowers/specs/2026-12-25-xcode-27-runner-design.md`

## Global Constraints

- The label is `xcode-27`; `macos-27` does not exist.
- The job name `Tests and build` in `ci.yml` stays.
- The deployment target stays 26.0 everywhere.
- Push, pull request and release only with the owner's approval.

## Review Focus

- A user on macOS 26 installs a build made with Xcode 27: `LSMinimumSystemVersion` must still be 26.0 (Task 1, step 4).
- The DMG loses its volume icon because Xcode 27 no longer writes `AppIcon.icns`; `build-release.sh` would skip it
  silently (Task 1, step 4).
- The required check changes its name and blocks or no longer gates merges (Task 2, step 2).
- `bd` commands exceed the app's 60 s limit on the new runner: a finding to look into, not to re-run until green
  (Task 2, step 2).

### Task 1: Move the jobs and update the README

**Files:** Modify `.github/workflows/ci.yml`, `.github/workflows/release.yml`, `.github/workflows/update-dolt.yml`,
`README.md`.

- [ ] **Step 1: Check that fails now.** Run `grep -rn "macos-26" .github README.md`. Expected now: 4 lines.
- [ ] **Step 2: Workflows.** `runs-on: xcode-27` in the three macOS jobs. The comment in `release.yml` names macOS 27,
  Apple silicon, Xcode 27 and the macOS 27 SDK.
- [ ] **Step 3: README.** "Requires Xcode 27+" in Build, the `xcode-27` runner in Releases; the CI section names the
  runner and says that CI does not test on macOS 26.
- [ ] **Step 4: Verify.** The grep of step 1 finds nothing, the three files parse as YAML, and the job name is
  unchanged. `scripts/build-release.sh --dmg` with Xcode 27 succeeds, and the app has `LSMinimumSystemVersion` 26.0, a
  `macosx27` SDK and `Contents/Resources/AppIcon.icns`.
- [ ] **Step 5: Commit** as "Run CI and releases on the macOS 27 runner".

### Task 2: Prove it on GitHub (after the owner's approval)

- [ ] **Step 1:** Push `ci/xcode-27-runner` and open a pull request to `main`.
- [ ] **Step 2:** `Tests and build` passes, its log shows macOS 27 and Xcode 27, and `main` still requires it.
