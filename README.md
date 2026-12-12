<img src="docs/assets/satellites-icon.png" width="72" height="72" alt="Satellites icon" align="right">

# Satellites

[![CI](https://github.com/joshuanewton/satellites/actions/workflows/ci.yml/badge.svg)](https://github.com/joshuanewton/satellites/actions/workflows/ci.yml)
[![Release](https://img.shields.io/badge/release-0.1.1%20alpha-orange)](https://github.com/joshuanewton/satellites/releases)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

An open-source command-line toolkit that keeps a Mac responsive while many
Xcode builds, test runs and iOS simulators run at the same time.

> **Status:** alpha (0.1.1). See [Status](#status) and the
> [known limits](docs/15-known-limits.md).

## What's in it

- **Fewer freezes:** builds and test runs queue, so one or two run at once
  and more start only while load and memory leave room.
- **More free disk space:** a cleanup report lists old build output and
  leftover simulators, with sizes. It gives a delete command only for items
  that it can prove are safe, inside folders that you opted into.
- **Less RAM:** a memory guard stops runaway test runs, and simslim, by MobAI,
  switches off the simulator services that tests do not need.
- **Clean test runs:** each job gets its own simulator, deleted when it ends,
  and a time and memory limit stops a stuck run.
- **A health check:** one answer on whether your Mac can take more work.
- **Guides:** Spotlight, iCloud, headless Mac settings, and running agents in
  the background.

## The problem it solves

Satellites grew out of running several AI coding agents on one headless Mac.
Each agent starts Xcode builds, test runs and simulators when it needs them,
and nothing coordinates the agents, so many builds and many simulators can
start in the same minute.

One simulator uses gigabytes of memory, one build uses most of the CPU, and
build output fills the disk. When memory runs out, the Mac stops responding,
and on a headless Mac nobody sees that happen until a person has to restart
it. Satellites puts limits between those jobs and the Mac, so that the agents
can keep working in parallel.

## What you get

**Tools**, most useful first. Rows that name `satellites setup` need it once; the rest work as soon as Satellites is installed.

| | What you get | How it works |
|---|---|---|
| 🚦 | **Stop your Mac freezing when many builds run** | `satellites heavy-slot -- <command>` puts builds and test runs in a queue. The first one or two slots are always open; beyond them, a job starts only while the load and memory readings leave room. ([03](docs/03-heavy-job-queue.md)) |
| 🧹 | **Free up disk space** | `satellites cleanup` lists old build output, test results and leftover simulators, with sizes. It deletes nothing itself, and gives a delete command only for items that it can prove are safe, inside folders that you opted into. ([07](docs/07-storage-cleanup.md)) |
| 🛡️ | **Stop runaway tests using all your RAM** | `memguard` (installed by `satellites setup`) watches memory and stops a runaway job that Satellites started. Until you switch it on, it only logs what it would stop. ([06](docs/06-memory-guard.md)) |
| 🪶 | **Reduce simulator RAM** | With `--slim`, `job-sim` uses the optional tool [simslim](https://github.com/MobAI-App/simslim) to turn off the simulator services that tests do not need. ([01](docs/01-slim-simulators.md)) |
| 📱 | **Give every test run its own simulator** | `satellites job-sim run <name> -- <command>` creates a new simulator for the job and deletes it afterwards, so test runs do not share state. ([02](docs/02-disposable-simulators.md)) |
| ⏱️ | **Stop stuck test runs automatically** | `satellites capped-run -- <command>` ends a run that takes too long or uses too much memory. ([06](docs/06-memory-guard.md#stop-stuck-test-runs-automatically)) |
| 🔒 | **Stop builds competing for the CPU** | `satellites setup --build-lock` makes `xcodebuild` runs take turns and caps their parallel test workers. It is [experimental](docs/15-known-limits.md#what-is-tested-and-what-is-not). ([04](docs/04-build-lock.md)) |
| ⚡ | **Test each change faster** | `satellites test-change` builds once and runs a short test plan, plus the slower test classes that you name. Run the full suite once, at the end. It is [experimental](docs/15-known-limits.md#what-is-tested-and-what-is-not). ([05](docs/05-fast-test-plan.md)) |
| 🩺 | **See if your Mac can take more work** | `satellites health` shows load, memory and disk, then one answer: `OK`, `WAIT`, `STOP`, `UNKNOWN` or `LOW-DISK`. ([09](docs/09-health-check-and-logging.md)) |
| 📈 | **See what slowed your Mac down** | `load-logger` (installed by `satellites setup`) records what was running when load or memory was high. ([09](docs/09-health-check-and-logging.md#see-what-slowed-your-mac-down)) |
| ✅ | **Check nothing is running before you clean up** | `satellites active-work-gate` tells you whether a build or test is running right now. ([07](docs/07-storage-cleanup.md#check-nothing-is-running-before-you-clean-up)) |
| 💾 | **Keep backups small** | `satellites setup --time-machine` leaves build output out of Time Machine. ([08](docs/08-spotlight-and-time-machine.md#keep-backups-small)) |

**Guides** on how to set up the Mac around the tools. You follow these pages
yourself; Satellites does not change these settings.

| | What you get | How it works |
|---|---|---|
| 🔍 | **Give your builds more CPU** | Each build writes thousands of files, and Spotlight indexes every one while the build runs. Exclude the build folders, or turn indexing off on a Mac that only runs agents. ([08](docs/08-spotlight-and-time-machine.md)) |
| ☁️ | **Keep build files out of the cloud** | iCloud Drive and similar tools upload every build file if the project is in a synced folder. Keep projects in a plain folder. ([08](docs/08-spotlight-and-time-machine.md#keep-build-files-out-of-the-cloud)) |
| 📁 | **Speed up repeat builds and save disk space** | Give each checkout one build folder and use it for every build. A new folder for every run means a full build each time, and gigabytes that nobody deletes. ([04](docs/04-build-lock.md#speed-up-repeat-builds-and-save-disk-space)) |
| 🖥️ | **Keep a headless Mac running** | Set sleep, crash dialogs, the screen saver and restarts so that they do not stop the work. ([12](docs/12-headless-mac.md)) |
| 🤖 | **Keep your chat free while agents work** | Start each agent job in the background, on its own copy of the code, with rules for what it may run. The page has a brief to give your agents. ([11](docs/11-background-agents.md)) |
| 🔬 | **Find out why a screen is slow** | An agent records the app with `xctrace` and reports numbers before and after a fix. ([10](docs/10-instruments-cli.md)) |
| 📐 | **Choose limits that fit your Mac** | See the limits that Satellites picks for each memory size, and how to choose your own. ([13](docs/13-sizing-the-mac.md)) |
| 🧩 | **Let your coding agent do the setup** | Your coding agent follows [SETUP.md](SETUP.md), asks before each change, and lists how to undo it. |

## Made for headless development

Satellites suits a Mac that builds and tests with no one at the screen:

- **A headless Mac mini, or a remote Mac that you reach over SSH.** Every
  command runs in a terminal, asks no questions and returns an exit code.
- **Several AI coding agents on one Mac**, each in its own checkout.
- **A self-hosted CI Mac** that runs jobs in parallel.
- **Your own Mac**, when agents or scripts build in the background.

Satellites is less useful if you run one build at a time in Xcode (it does
not see builds that Xcode starts), or if you test only on real devices (it
manages simulators).

## Install

You need Xcode 16 or later with an iOS simulator runtime, and Python 3.9 or
later (Xcode's command line tools include one). On a new or headless Mac,
[three commands](SETUP.md#step-1-look-at-the-mac-read-only) get Xcode ready
first. macOS 15 and GitHub's newest macOS runner are
[tested](docs/15-known-limits.md#what-is-tested-and-what-is-not); older
versions are not.

```sh
git clone https://github.com/joshuanewton/satellites.git ~/satellites
export PATH="$HOME/satellites/bin:$PATH"
satellites status                          # read-only: what is on this Mac
```

Add the `export` line to `~/.zshenv`: zsh reads that file for every shell, so
`zsh -c` and the shells that agents start find `satellites` too. For bash,
add it to `~/.bash_profile`. Keep the clone in a plain folder, not in
Documents, Desktop, Downloads or a cloud folder. Or install the latest
release with Homebrew:

```sh
brew install joshuanewton/tap/satellites
brew install mobai-app/tap/simslim       # optional: slim simulators
```

The wrappers and reports work straight away. The background parts are a
separate, optional step:

```sh
satellites setup --dry-run --protect <UDID>   # prints every step; changes nothing
satellites setup --protect <UDID>
```

`setup` writes a config file (`~/.config/satellites/config`), makes a shared
build folder, and loads two LaunchAgents: `memguard`, which only logs at
first, and `load-logger`. `<UDID>` is a simulator of your own that the scripts
must never touch; `satellites status` lists them. `satellites undo` shows
what it would remove, and `satellites undo --apply` removes it (see
[Safety](#safety)).

**With a coding agent:** point it at [SETUP.md](SETUP.md). Every option is in
the [install and commands reference](docs/14-install-and-commands.md).

## Quick start

Try a disposable simulator. This needs no setup and no app:

```sh
satellites job-sim run demo -- printenv SIM_UDID
```

```text
job-sim: created job-sim-demo-8eda80 (<UDID>) on iOS-27-2
<UDID>
job-sim: deleted job-sim-demo-8eda80 (<UDID>)
```

Then, in your app's checkout, run the tests on a simulator that exists only
for this run, with a time limit and a memory limit:

```sh
satellites job-sim run tests -- \
  satellites capped-run --time 1800 --mem 12G -- \
  sh -c 'xcodebuild test -scheme MyApp -destination "platform=iOS Simulator,id=$SIM_UDID"'
```

- `capped-run` stops the run after 30 minutes or above 12 GB. Without the
  options, the limits are 1 hour and half of the Mac's RAM. The memory limit
  does not cover the app inside the simulator
  ([known limits](docs/15-known-limits.md#limits-of-the-tools)).
- Keep the single quotes: the job must read `$SIM_UDID`, not your shell.
- The exit code is the test run's own, 124 (time limit) or 125 (memory limit).

To queue several such runs, put `satellites heavy-slot --` in front
([more examples](docs/14-install-and-commands.md#wrap-the-heavy-work)). Two
read-only checks are useful at any time:

```sh
satellites health    # load, memory and disk, then a verdict
satellites cleanup   # what you could delete; it deletes nothing
```

## Example numbers

The numbers on these pages come from the setup that Satellites grew out of,
on two Macs. Read them as examples of what such limits do, not as benchmarks
of these scripts. Both rows are from one app on a 64 GB Mac.

| What was measured | Result | What made the difference |
|---|---|---|
| Memory of one booted simulator during the fast test plan (892 tests), read once | 10.6 GB stock, 5.9 GB slim | simslim had switched off the simulator services that the tests did not need. |
| Time of one test run with 2 test workers | About 36 min for the full plan, about 5 min for the fast plan | The fast plan runs fewer tests: it leaves out the hosted UI classes. |

## Commands

| Command | What it does |
|---|---|
| `satellites status` | Shows prerequisites, your simulators, the config, LaunchAgents, slots and leftover job simulators. Read-only. |
| `satellites setup [--dry-run]` | Installs the config and the LaunchAgents. `--dry-run` shows each step first. |
| `satellites setup --protect-existing [--apply]` | Lists every simulator. With `--apply`, protects the listed ones. |
| `satellites undo [--apply]` | Shows what undo would remove. With `--apply`, removes it. |
| `satellites health [-q]` | Says OK, WAIT, STOP, UNKNOWN or LOW-DISK. Read-only. |
| `satellites cleanup [--json]` | Lists what you could delete. Deletes nothing. |
| `satellites cleanup delete <path> [--apply]` | Checks one listed folder again. With `--apply`, moves it to the Trash. |
| `satellites heavy-slot -- <command>` | Waits for a heavy-job slot, then runs the command. |
| `satellites job-sim run <name> -- <command>` | Runs the command with a new simulator in `$SIM_UDID`, then deletes that simulator. |
| `satellites capped-run -- <command>` | Runs the command with a time limit and a memory limit. |
| `satellites test-change --sim <UDID> --scheme MyApp` | Runs one build, the fast plan, and the hosted UI classes that you name. |
| `satellites fast-test-plan [--check]` | Writes the fast test plan. With `--check`, checks it, for CI. |
| `satellites active-work-gate` | Says whether a build or a test run is active. Read-only. |

Every script also runs by name, as `satellites <script> ...`, and prints its
usage with `--help`. The reference lists [what each one may delete or
stop](docs/14-install-and-commands.md#what-each-script-may-delete-or-stop).

## Safety

Satellites stops or deletes only what it started, created or recorded, or
what you listed for it. Everything else is reported.

- **The cleanup report deletes nothing.** You choose each item and run its
  command, which checks the item again first. A folder goes to the Trash, and
  the command prints how to put it back. Only `job-sim` deletes simulators,
  after the same checks.
- **Your simulators are protected** by UDID (`PROTECTED_SIMS`). A malformed
  entry stops the commands instead of switching the protection off. Check the
  list with `satellites status`, and read
  [what it does not cover](docs/15-known-limits.md#limits-of-the-tools).
- **memguard starts in observe mode.** It logs what it would stop. After you
  switch it on, it stops only process groups that a Satellites wrapper
  started.
- **Setup can be removed.** `satellites undo` shows what it would remove.
  `satellites undo --apply` removes only the files that setup recorded, if
  unchanged, and the empty folders that setup made. Config and logs stay.
- **No telemetry, no network calls.** You download only the clone (or the
  Homebrew package) and, if you want it, simslim.

## Docs

Each row of [What you get](#what-you-get) links to its page. Two more pages
are reference: [install and commands](docs/14-install-and-commands.md) and
the [known limits](docs/15-known-limits.md).

## Status

Version 0.1.1 is an alpha. Its tests use a fake home folder, stub commands
and harmless processes. The [known limits](docs/15-known-limits.md) say what
has run on a real Mac, and what has not. Keep memguard in observe mode for a
week, and read its log, before you switch it on.

## Credits

- [simslim](https://github.com/MobAI-App/simslim) by MobAI (MIT license) does
  the simulator slimming. It is a separate install. Satellites calls it only
  through `simslim-guard` and does not include its code.
- [Asimov](https://github.com/stevegrunwell/asimov) excludes dependency folders
  from Time Machine (see [page 08](docs/08-spotlight-and-time-machine.md)).
- The satellite in the icon is from [Lucide](https://lucide.dev) (ISC
  license); its notice is in [docs/assets/NOTICE.md](docs/assets/NOTICE.md).

## Contributing and security

Bug fixes, measurements from your own Mac, and settings that work on other
hardware are all welcome.

- [CONTRIBUTING.md](CONTRIBUTING.md): how to help, and how to test.
- [SECURITY.md](SECURITY.md): report a vulnerability privately through GitHub.
- [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md): Contributor Covenant 2.1. Report
  a conduct problem through the same form, with "Conduct" at the start of the
  title.

## License

MIT. See [LICENSE](LICENSE).

---

Made by [Josh](https://joshua.design) from [Flooben](https://flooben.com) in
east London.
