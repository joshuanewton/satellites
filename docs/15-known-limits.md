# Know the limits before you rely on Satellites

Satellites is an alpha. This page says what is tested, what is not, and what
the tools do not do. The other pages link here.

## What is tested, and what is not

The tests use a fake home folder and stub commands for `simctl`, `launchctl`,
`tmutil` and `xcodebuild`. CI runs them on GitHub's macOS 15 runner and on
its newest macOS runner, and on no older macOS. Two checks use real tools:

- From 0.1.1, an install check runs on every change, on a clean GitHub Mac:
  the read-only commands, one `job-sim run`, `setup` twice and `undo --apply`
  with the real `launchctl`, and `xcodebuild -version` through the build lock.
- Version 0.1.0 had one smoke check on a real Mac (macOS 27.2, Xcode 27.2):
  a slim job simulator, and the time and memory limits of `capped-run`.

`test-change` and the build lock are experimental: `test-change` has not run
with a real project, and no real build has held a slot of the build lock
(`xcodebuild -version` takes none). Nor have these run on a real Mac yet:
`satellites cleanup delete` into the real Trash, memguard in acting mode as a
LaunchAgent, and `setup --time-machine` with the real `tmutil`.

## Limits of the tools

- **No memory limit covers an app inside a simulator.** The simulator's own
  launchd starts apps and test hosts outside every job, so `capped-run` and
  `memguard` neither count nor stop them. Only a time limit ends such a run.
- **A tool that starts its own process group is outside its job's limits.**
  Some agent CLIs do this for each tool shell, so wrap the test command itself.
- **The wrappers give the command no terminal.** It runs in a new session,
  so use them for jobs that need no keyboard input.
- **A signal can reach a reused process id**, if a process group ends and its
  id is reused in the microseconds between the last check and the signal.
- **The first heavy slots open without a look at memory**: one below 32 GB
  of RAM, else two ([the queue](03-heavy-job-queue.md#how-it-works)).
- **The build lock sees only the `xcodebuild` calls that find it in `PATH`.**
  It misses `xcrun xcodebuild`, a call by absolute path, launchd jobs, a shell
  without the `PATH` line, Xcode's own builds, `swift build` and other users.
- **`PROTECTED_SIMS` binds the Satellites commands only.** An agent's own
  `simctl` needs
  [deny rules](11-background-agents.md#deny-risky-commands-in-agent-shells).
  A well-formed UDID of no simulator protects nothing: check the list with
  `satellites status`.
- **A job simulator can stay behind** when its job is killed, and `job-sim
  delete` refuses it until it has been idle for 2 days
  ([what to do](02-disposable-simulators.md#how-it-works)).
- **The fast test plan reads names, not types**, so it can keep a hosted
  class ([how to correct it](05-fast-test-plan.md#pitfalls)).
- **Nothing is cleaned automatically.** `satellites cleanup` only reports. A
  folder that it offers can still hold work that its checks do not recognize,
  such as a bare repository or a file that you put there by hand. That is one
  reason a delete goes to the Trash.
- **Undo acts on what setup recorded**, not on what runs now: it also stops
  a job that something else loaded under a label that setup installed.
- **LaunchAgents need a logged-in user.** After setup over SSH with nobody
  logged in, they load at the next login. After a restart with FileVault on,
  someone must log in first ([the steps](12-headless-mac.md)).
