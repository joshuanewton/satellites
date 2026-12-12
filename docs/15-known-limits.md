# Known limits

This page lists what Satellites does not do, and what it has not yet shown.
Each limit is explained on the page that its line links to. The
[CHANGELOG](../CHANGELOG.md) keeps a short list for each version.

## What has run on a real Mac

The tests use a fake home folder and stub commands for `simctl`, `launchctl`,
`tmutil` and `xcodebuild`. This is what has run without stubs:

- CI runs the tests on GitHub's macOS 15 runner and on its newest macOS
  runner. No older macOS is tested.
- The install check runs once a week on a clean GitHub Mac. It runs `status`,
  `health`, the cleanup report and one `job-sim run`. From a clone it also
  runs `setup` twice and `undo --apply` with the real `launchctl`, and
  `xcodebuild -version` through the build lock in a new zsh.
- Version 0.1.0 had one smoke check on a real Mac (macOS 27.2, Xcode 27.2):
  a slim job simulator, and the time and memory limits of `capped-run`.

These have not run on a real Mac yet:

- `test-change`, and a generated fast test plan in a real project;
- a real build that holds a slot of the build lock (`xcodebuild -version`
  takes no slot);
- `satellites cleanup delete` into the real Trash, and the command that puts
  the folder back;
- memguard in acting mode as a LaunchAgent;
- `satellites setup --time-machine` with the real `tmutil`.

The README marks the first two as experimental. The
[numbers](../README.md#example-numbers) in the pages were not measured with
these scripts.

## Limits of the tools

- **No memory limit covers an app inside a simulator**, or a tool that starts
  its own process group outside a wrapper
  ([Memory guard](06-memory-guard.md#how-it-works)).
- **The first heavy slots open without a look at memory**
  ([Heavy-job queue](03-heavy-job-queue.md#how-it-works)).
- **The build lock sees only the `xcodebuild` calls that find it in `PATH`**
  ([Build lock](04-build-lock.md#pitfalls)).
- **`PROTECTED_SIMS` binds the Satellites scripts only**, and a well-formed
  UDID of no simulator protects nothing
  ([Disposable simulators](02-disposable-simulators.md#how-it-works)).
- **A job simulator can stay behind** when its job is killed, and
  `job-sim delete` refuses it until it has been idle for 2 days
  ([Disposable simulators](02-disposable-simulators.md#how-it-works)).
- **The fast test plan reads names, not types**, so it can keep a hosted
  class ([Fast test plan](05-fast-test-plan.md#pitfalls)).
- **Nothing is cleaned automatically.** `satellites cleanup` only reports,
  and a folder that it offers can hold work that it does not recognize
  ([Storage cleanup](07-storage-cleanup.md#how-it-works)).
- **A signal can reach a reused process id** in the microseconds after the
  last check ([Memory guard](06-memory-guard.md#pitfalls)).
- **Undo acts on what setup recorded**, not on what runs now
  ([what setup changes](14-install-and-commands.md#what-setup-changes-and-what-it-keeps)).
