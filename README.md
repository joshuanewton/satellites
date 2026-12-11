# Satellites

[![CI](https://github.com/joshuanewton/satellites/actions/workflows/ci.yml/badge.svg)](https://github.com/joshuanewton/satellites/actions/workflows/ci.yml)
[![Release](https://img.shields.io/badge/release-0.1.0%20alpha-orange)](https://github.com/joshuanewton/satellites/releases)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

**Run many iOS simulators and Xcode builds at once, without running out of memory or disk.**

## Why

Each Xcode build, test run and booted simulator uses gigabytes of memory and
disk. Many of them at once, for example from several AI coding agents or
parallel CI jobs, can freeze the Mac or fill its disk. Satellites queues and
limits that work, gives each job its own simulator, and shows what you can
delete. It is a set of small scripts, one `satellites` command and a guide.

## Features

- **[One disposable simulator per job](docs/02-disposable-simulators.md).**
  `job-sim` creates a simulator for the job and deletes it at the end. With
  `--slim`, [simslim](docs/01-slim-simulators.md) switches off the services
  that tests do not use. `setup --protect` keeps your own simulators safe.
- **[A queue for heavy jobs that reads memory](docs/03-heavy-job-queue.md).**
  `heavy-slot` starts builds, test runs and simulators by the Mac's memory and
  load, not by a fixed count.
- **[A build lock and a test-worker cap](docs/04-build-lock.md).** A small
  `xcodebuild` wrapper (`setup --build-lock`) limits the builds at once and
  the parallel test workers. Both limits follow RAM.
- **[Time and memory limits, and a memory guard](docs/06-memory-guard.md).**
  `capped-run` stops a run at its time or memory limit. `memguard` stops
  runaway jobs that Satellites started; it only logs until you switch it on.
- **[A fast test plan for each change](docs/05-fast-test-plan.md).**
  `fast-test-plan` writes a plan without the hosted UI tests. `test-change`
  runs one build, that plan, and the UI test classes near your change.
- **[A cleanup report](docs/07-storage-cleanup.md).** `cleanup` lists idle
  build output, test results and job simulators that Satellites made.
  `cleanup delete` checks one folder again, then moves it to the Trash.
- **[A health check](docs/09-health-check-and-logging.md).** `health` says OK,
  WAIT, STOP, UNKNOWN or LOW-DISK before heavy work. `load-logger` records
  what ran when the Mac was busy.
- **[Spotlight and Time Machine settings](docs/08-spotlight-and-time-machine.md).**
  `setup --time-machine` keeps build output out of backups. The page shows how
  to keep Spotlight and cloud sync away from it too.
- **[Setup by your coding agent](SETUP.md).** An agent follows `SETUP.md`: it
  asks before each change and ends with a list of undo commands.

## Numbers

Example: one app on two Macs (10 cores and 24 GB of RAM; 18 cores and 64 GB).

| Measurement | Before | After |
|---|---|---|
| Memory of one simulator while the fast test plan ran (one reading each; 892 tests passed both times) | 10.6 GB, stock | 5.9 GB, slimmed with simslim |
| Test check for each change (64 GB Mac, 2 test workers) | about 36 min, full suite | about 5 min, fast plan, plus one build |
| Mac restarts from runaway test processes (24 GB Mac) | 6 in two days | 0 in the next 7 days, with memguard and run limits on and mutation tests off |

Your numbers will differ: they depend on the app, its tests and the Mac. These
numbers come from an earlier, unpublished version of the scripts; 0.1.0 is not
measured yet. Each page says what was measured and how.

## Install

You need macOS 14.5 or later, Xcode 16 or later with an iOS simulator
runtime, and Python 3.9 or later. simslim is optional.

### With Homebrew (after the first release)

```sh
brew install joshuanewton/tap/satellites
brew install mobai-app/tap/simslim       # optional: slim simulators
```

### From a clone

```sh
git clone https://github.com/joshuanewton/satellites.git ~/satellites
```

Keep the clone out of Documents, Desktop, Downloads and cloud folders: the
LaunchAgents run the scripts from it. Add `~/satellites/bin` to your `PATH`,
or call `~/satellites/bin/satellites` by its full path.

### Set up

```sh
satellites status                             # read-only: what is there
satellites setup --dry-run --protect <UDID>   # every step; changes nothing
satellites setup --protect <UDID>             # memguard starts in observe mode
```

`<UDID>` is your own simulator, from `xcrun simctl list devices`. Or paste
"Set up Satellites on this Mac: github.com/joshuanewton/satellites" into a
coding agent: it follows [SETUP.md](SETUP.md). Options, update and undo:
[Install, commands and settings](docs/14-install-and-commands.md).

## Quick start

In your app's checkout, run one test run on a new simulator, with limits. This
needs no setup and does not touch your simulators:

```sh
satellites job-sim run try -- \
  satellites capped-run --time 1800 --mem 12G -- \
  sh -c 'xcodebuild test -scheme MyApp -destination "platform=iOS Simulator,id=$SIM_UDID"'
satellites health        # OK, WAIT, STOP, UNKNOWN or LOW-DISK
satellites cleanup       # what you can delete; it deletes nothing
```

`job-sim` creates a simulator for this run, gives its UDID in `$SIM_UDID`, and
deletes it at the end. `capped-run` stops the run after 30 minutes or above
12 GB (without the options: 1 hour, half of RAM). From a clone, start each
line with `~/satellites/bin/satellites`; a `satellites` inside a command finds
it by itself. To wrap agent jobs:
[Wrap the heavy work](docs/14-install-and-commands.md#wrap-the-heavy-work).

## Commands

| Command | What it does |
|---|---|
| `satellites status` | Shows prerequisites, your simulators, the config, LaunchAgents, slots and leftover job simulators. Read-only. |
| `satellites setup` | Installs the config and the LaunchAgents. `--dry-run` shows each step first. |
| `satellites setup --protect-existing` | Lists every simulator. With `--apply`, protects the listed ones. |
| `satellites health` | Says OK, WAIT, STOP, UNKNOWN or LOW-DISK before heavy work. Read-only. |
| `satellites cleanup [--json]` | Lists what you can delete, each item with its delete command. Deletes nothing. |
| `satellites cleanup delete <path>` | Checks one listed folder again. With `--apply`, moves it to the Trash. |
| `satellites job-sim run <id> -- <command>` | Runs the command with a new simulator in `$SIM_UDID`, then deletes that simulator. |
| `satellites heavy-slot -- <command>` | Waits for a heavy-job slot, then runs the command. |
| `satellites capped-run -- <command>` | Runs the command with a time limit and a memory limit. |
| `satellites test-change --sim <UDID> --scheme MyApp` | Runs one build, the fast plan, and the hosted UI classes that you name. |
| `satellites fast-test-plan` | Writes the fast test plan. `--check` checks it, for CI. |
| `satellites undo` | Shows what undo would remove. With `--apply`, removes it. |

Every script also runs by name: `satellites <script> ...`. What each one may
delete or stop: [the scripts](docs/14-install-and-commands.md#the-scripts).

## Safety

Satellites stops or deletes only what it started, created or recorded, or
what you listed for it. Everything else is reported.

- **The cleanup report deletes nothing.** You choose each item and run its
  command. The command checks the item again first.
- **Deleted folders go to the Trash.** `cleanup delete --apply` moves one
  folder into `~/.Trash` and prints the command that puts it back. Only
  `job-sim` deletes simulators, after the same checks.
- **Your simulators are protected** by UDID (`PROTECTED_SIMS`). A typo in the
  list stops the scripts; it never switches the protection off. The list binds
  Satellites only: also deny `simctl` in your agent CLI
  ([page 11](docs/11-background-agents.md)).
- **memguard starts in observe mode.** It logs what it would stop. After you
  switch it on, it stops only process groups that a Satellites wrapper
  started. No limit covers apps inside a simulator.
- **Undo is one command.** `satellites undo --apply` removes only the files
  that setup recorded, if unchanged, and the empty folders that setup made.
- **No telemetry, no network calls.** You download only the clone (or the
  Homebrew package) and, if you want it, simslim.

## Docs

1. [Slim simulators](docs/01-slim-simulators.md)
2. [Disposable simulators](docs/02-disposable-simulators.md)
3. [Heavy-job queue](docs/03-heavy-job-queue.md)
4. [Build lock and shared build folders](docs/04-build-lock.md)
5. [A fast test plan for every change](docs/05-fast-test-plan.md)
6. [Memory guard and capped test runs](docs/06-memory-guard.md)
7. [Storage cleanup](docs/07-storage-cleanup.md)
8. [Spotlight, Time Machine and cloud files](docs/08-spotlight-and-time-machine.md)
9. [Health check and load logger](docs/09-health-check-and-logging.md)
10. [Instruments from the command line](docs/10-instruments-cli.md)
11. [Agents never block the chat](docs/11-background-agents.md)
12. [Settings for a headless Mac](docs/12-headless-mac.md)
13. [Sizing the Mac](docs/13-sizing-the-mac.md)
14. [Install, commands and settings](docs/14-install-and-commands.md)

## Status

Version 0.1.0 is an alpha. The tests use a fake home folder, stub commands
and harmless processes. One smoke check ran on a real Mac (macOS 27.2, Xcode
27.2). The scripts have not run on other Macs yet, and CI has not run on
GitHub yet. Keep memguard in observe mode for a week, and read its log, before
you switch it on. Known limits are in the [CHANGELOG](CHANGELOG.md).

## Credits

- [simslim](https://github.com/MobAI-App/simslim) by MobAI (MIT license) does
  the simulator slimming. It is a separate install. Satellites calls it only
  through `simslim-guard` and does not include its code.
- [Asimov](https://github.com/stevegrunwell/asimov) excludes dependency folders
  from Time Machine (see [page 08](docs/08-spotlight-and-time-machine.md)).

## Contributing and security

- [CONTRIBUTING.md](CONTRIBUTING.md): how to help, and how to test.
- [SECURITY.md](SECURITY.md): report a vulnerability privately through GitHub.
- [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md): Contributor Covenant 2.1. Report
  a conduct problem by email (see the file), not through the security form.

## License

MIT. See [LICENSE](LICENSE).
