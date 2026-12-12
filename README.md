<img src="docs/assets/satellites-icon.png" width="72" height="72" alt="Satellites icon" align="right">

# Satellites

[![CI](https://github.com/joshuanewton/satellites/actions/workflows/ci.yml/badge.svg)](https://github.com/joshuanewton/satellites/actions/workflows/ci.yml)
[![Release](https://img.shields.io/badge/release-0.1.1%20alpha-orange)](https://github.com/joshuanewton/satellites/releases)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

An open-source command-line toolkit that keeps a Mac responsive while many
Xcode builds, test runs and iOS simulators run at the same time.

> **Status:** alpha (0.1.1). See [Status](#status) and the
> [known limits](CHANGELOG.md#known-limits).

## What's in it

- **A build queue:** builds and test runs wait until the Mac has free memory.
- **Throwaway simulators:** each job gets its own, deleted when it ends.
- **Slimmer simulators:** simslim, by MobAI, switches off the simulator
  services that tests do not need.
- **Limits:** a time cap and a memory cap stop a stuck or runaway test run.
- **A health check and a cleanup report.**
- **Guides:** Spotlight, iCloud, headless Mac settings, and running agents in
  the background.

## Why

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

**Tools.** The first eight work as soon as Satellites is installed. The last
four are optional and start with `satellites setup`.

| | What you get | How it works |
|---|---|---|
| 🚦 | **Run many builds at once without freezing your Mac** | `satellites heavy-slot -- <command>` puts builds and test runs in a queue. The first one or two slots are always open; beyond them, a job starts only while the load and memory readings leave room. ([03](docs/03-heavy-job-queue.md)) |
| 📱 | **Give every test run its own simulator** | `satellites job-sim run <name> -- <command>` creates a new simulator for the job and deletes it afterwards, so test runs do not share state. If job-sim is killed, or cannot confirm that the job's processes have ended, the simulator stays and `satellites job-sim reap` lists it. ([02](docs/02-disposable-simulators.md)) |
| 🪶 | **Fit more simulators into the same memory** | With `--slim`, the optional tool [simslim](https://github.com/MobAI-App/simslim) turns off the simulator services that tests do not need. ([01](docs/01-slim-simulators.md)) |
| ⏱️ | **Stop stuck test runs automatically** | `satellites capped-run -- <command>` ends a run that takes too long or uses too much memory. ([06](docs/06-memory-guard.md)) |
| ⚡ | **Test each change faster** | `satellites test-change` builds once and runs a short test plan, plus the slower test classes that you name. Run the full suite once, at the end. ([05](docs/05-fast-test-plan.md)) |
| 🩺 | **Check whether your Mac can take more work** | `satellites health` shows load, memory and disk, then one answer: `OK`, `WAIT`, `STOP`, `UNKNOWN` or `LOW-DISK`. ([09](docs/09-health-check-and-logging.md)) |
| 🧹 | **Free up disk space** | `satellites cleanup` lists old build output, test results and leftover simulators, with sizes. It deletes nothing on its own, and folders you remove go to the Trash. ([07](docs/07-storage-cleanup.md)) |
| ✅ | **Check for running work before you delete by hand** | `satellites active-work-gate` tells you whether a build or test is running right now. ([07](docs/07-storage-cleanup.md)) |
| 🛡️ | **Keep your Mac running when memory gets low** | `memguard` watches memory and stops a runaway job that Satellites started. Until you switch it on, it only logs what it would stop. ([06](docs/06-memory-guard.md)) |
| 🔒 | **Stop builds competing for the CPU** | `satellites setup --build-lock` makes `xcodebuild` runs take turns and caps their parallel test workers. ([04](docs/04-build-lock.md)) |
| 📈 | **See what slowed your Mac down** | `load-logger` records what was running when load or memory was high. ([09](docs/09-health-check-and-logging.md)) |
| 💾 | **Keep backups small** | `satellites setup --time-machine` leaves build output out of Time Machine. ([08](docs/08-spotlight-and-time-machine.md)) |

**Guides.** How to set up the Mac around the tools. You follow these pages
yourself; Satellites does not change these settings.

| | What you get | How it works |
|---|---|---|
| 🔍 | **Give your builds more CPU** | Each build writes thousands of files, and Spotlight indexes every one while the build runs. Exclude the build folders, or turn indexing off on a Mac that only runs agents. ([08](docs/08-spotlight-and-time-machine.md)) |
| ☁️ | **Keep build files out of the cloud** | iCloud Drive and similar tools upload every build file if the project is in a synced folder. Keep projects in a plain folder. ([08](docs/08-spotlight-and-time-machine.md)) |
| 📁 | **Speed up repeat builds and save disk space** | Reuse one build folder for each checkout instead of creating a new one for every run. ([04](docs/04-build-lock.md)) |
| 🖥️ | **Keep a headless Mac running** | Settings for sleep, crash dialogs, the screen saver and restarts. ([12](docs/12-headless-mac.md)) |
| 🤖 | **Keep your chat free while agents work** | Start each agent job in the background, on its own copy of the code, with rules for what it may run. Includes a brief to give your agents. ([11](docs/11-background-agents.md)) |
| 🔬 | **Find out why a screen is slow** | An agent records the app with Instruments from the command line (`xctrace`) and reports numbers before and after a fix. ([10](docs/10-instruments-cli.md)) |
| 📐 | **Choose limits that fit your Mac** | Recommended starting values for each memory size. ([13](docs/13-sizing-the-mac.md)) |
| 🧩 | **Let your coding agent do the setup** | Your coding agent follows [SETUP.md](SETUP.md), asks before each change, and lists how to undo it. |

The queue, the build lock and memguard take their limits from the Mac's
memory, and the config can override each one. `capped-run` takes its limits
from its options, and `test-change` runs two test workers unless you pass
`--workers`. Above 64 GB the defaults stay conservative, because larger
settings have not been measured ([Sizing the Mac](docs/13-sizing-the-mac.md)).

## Made for headless development

Satellites suits a Mac that builds and tests with no one at the screen:

- **A headless Mac mini, or a remote Mac that you reach over SSH.** Every
  command runs in a terminal, asks no questions and returns an exit code.
- **Several AI coding agents on one Mac**, each in its own checkout.
- **A self-hosted CI Mac** that runs jobs in parallel.
- **Your own Mac**, when agents or scripts build in the background.

One limitation: LaunchAgents start only after the user logs in, so a restart
with FileVault on needs a person ([page 12](docs/12-headless-mac.md)).

Satellites is less useful if you run one build at a time in Xcode (it does
not see builds that Xcode starts), or if you test only on real devices (it
manages simulators).

## Install

You need macOS 14.5 or later, Xcode 16 or later with an iOS simulator
runtime, and Python 3.9 or later (Xcode's command line tools include one).

```sh
git clone https://github.com/joshuanewton/satellites.git ~/satellites
export PATH="$HOME/satellites/bin:$PATH"   # add this line to ~/.zshrc too
satellites status                          # read-only: what is on this Mac
```

Keep the clone in a plain folder, not in Documents, Desktop, Downloads or a
cloud folder. Or install with Homebrew:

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
must never touch; `satellites status` lists them. `satellites undo` removes
what setup installed (see [Safety](#safety)).

**With a coding agent:** point it at [SETUP.md](SETUP.md). It follows the
same steps and asks before each change. Every option is described in
[Install, commands and settings](docs/14-install-and-commands.md).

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
  counts `xcodebuild` and its processes, not the app inside the simulator
  ([page 06](docs/06-memory-guard.md) explains why).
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

The numbers on these pages come from one setup, on two Macs, measured with an
earlier, unpublished version of the scripts. The published scripts have not
been measured yet, so read the numbers as examples, not as benchmarks.

| What was measured | Result | Where |
|---|---|---|
| Memory of one simulator while 892 tests ran (one reading each) | 10.6 GB stock; 5.9 GB slimmed with simslim | 64 GB Mac |
| Time to check one change | About 36 min for the full suite; about 5 min plus one build for the short plan, which runs fewer tests | 64 GB Mac, 2 test workers |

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

Every script also runs by name, as `satellites <script> ...`, and prints its
usage with `--help`. [The scripts](docs/14-install-and-commands.md#the-scripts)
lists what each one may delete or stop.

## Safety

Satellites stops or deletes only what it started, created or recorded, or
what you listed for it. Everything else is reported.

- **The cleanup report deletes nothing.** You choose each item and run its
  command, which checks the item again first. A folder goes to the Trash, and
  the command prints how to put it back. Only `job-sim` deletes simulators,
  after the same checks.
- **Your simulators are protected** by UDID (`PROTECTED_SIMS`). A malformed
  entry stops the scripts instead of switching the protection off, but a
  well-formed UDID of no simulator protects nothing: check the list with
  `satellites status`. The list binds Satellites only, so also deny `simctl`
  in your agent CLI ([page 11](docs/11-background-agents.md)).
- **memguard starts in observe mode.** It logs what it would stop. After you
  switch it on, it stops only process groups that a Satellites wrapper
  started.
- **Setup can be removed.** `satellites undo` shows what it would remove.
  `satellites undo --apply` removes only the files that setup recorded, if
  unchanged, and the empty folders that setup made. Config and logs stay.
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

Version 0.1.1 is an alpha. Its tests are hermetic (a fake home folder, stub
commands, harmless processes). CI runs them on GitHub's macOS 15 and newest
macOS runners, and a weekly check installs Satellites with Homebrew and from
a clone on a clean runner. On a real Mac the scripts have had one smoke check
(macOS 27.2, Xcode 27.2), so keep memguard in observe mode for a week, and
read its log, before you switch it on. The
[CHANGELOG](CHANGELOG.md#known-limits) lists the known limits.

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
  a conduct problem by email (see the file), not through the security form.

## License

MIT. See [LICENSE](LICENSE).

---

Made by [Josh](https://joshua.design) from [Flooben](https://flooben.com) in
east London.
