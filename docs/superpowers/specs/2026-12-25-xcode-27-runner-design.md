# CI and releases on the macOS 27 runner — design

Bead: `beads-desktop-6rm`. Approved 2026-12-25.

## Why

Every macOS job runs on `macos-26` with Xcode 26.6, while development happens on macOS 27. The app supports both, but
CI never tests on 27. CI and releases should not depend on macOS 26 at all.

## What changes

- `ci.yml`, `release.yml` and `update-dolt.yml`: the macOS jobs run on `xcode-27` (GitHub's label for its macOS 27
  image; there is no `macos-27`). They use the image's default Xcode.
- The CI job keeps the name `Tests and build`: it is the required status check on `main`.
- `README.md`: the runner's name, Xcode 27+ as the build requirement, and a note that CI does not test on macOS 26.

## What does not change

- The app still supports macOS 26: the deployment target stays 26.0 in `Config/App.xcconfig`, `project.yml` and
  `Package.swift`. Dropping it would break installed copies on macOS 26, because the in-app updater does not check the
  minimum system version of an update.
- Other problems of `update-dolt.yml` have their own beads (`beads-desktop-126`, `beads-desktop-u1t`).

## Approaches

1. **Everything on `xcode-27`** — chosen. One job per workflow, no branch rule change. Nothing tests on macOS 26 any
   more, so a problem that shows only there is found by hand.
2. Tests on both systems with a gate job named `Tests and build`. Covers macOS 26, but keeps CI tied to it.
3. Tests on both systems as two separate jobs. The same, and the second one blocks merges only after a branch rule
   change.

## How it is proved

- CI on the pull request passes on `xcode-27`, and `Tests and build` is still the required check.
- The macOS job of `update-dolt.yml` runs only when there is a new dolt. Its test and build steps are the ones in
  `ci.yml`, so the CI run stands in for it.
- `release.yml` can be proved only by a release. The bead stays open until the first one built this way is signed,
  starts on macOS 26 and 27, and is accepted by the updater of an installed older version.
