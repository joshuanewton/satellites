<img src="docs/assets/satellites-icon.png" width="72" height="72" alt="Satellites icon" align="right">

# Satellites

[![CI](https://github.com/joshuanewton/satellites/actions/workflows/ci.yml/badge.svg)](https://github.com/joshuanewton/satellites/actions/workflows/ci.yml)
[![Release](https://img.shields.io/badge/release-0.5.0%20alpha-orange)](https://github.com/joshuanewton/satellites/releases)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

An open-source command-line toolkit that keeps a Mac responsive while many
Xcode builds, test runs and iOS simulators run at the same time.

> **Status:** alpha (0.5.0). See [Status](#status) and the
> [known limits](docs/15-known-limits.md).

**Example results** from one app on a 64 GB Mac: a test simulator used
44% less memory (5.9 GB instead of 10.6 GB), and a test run for one change
took about 5 minutes instead of 36. See [Example numbers](#example-numbers).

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
| 🚦 | **No more freezes** | Your Mac stays responsive when many builds and test runs start at once. `satellites heavy-slot -- <command>` puts builds and test runs in a queue. The first one or two slots are always open; beyond them, a job starts only while the load and memory readings leave room. No job starts while the disk is nearly full: it waits until space is free. ([03](docs/03-heavy-job-queue.md)) |
| 🧹 | **Free up disk space** | You see what is safe to delete, and how much space it frees. A cleanup is aimed at build output that the next build makes again, and at test simulators that Satellites made, never at your code or git data ([safety](#safety) says what protects them, and where that ends). `satellites cleanup` lists old build output, test results, Instruments recordings and leftover simulators, with sizes. It deletes nothing itself, and gives a delete command only for items that it can prove are safe, inside folders that you opted into: never for a folder that holds git data, such as a build folder with fetched Swift packages, which it only lists. The automatic cleanup is opt-in (`satellites setup --auto-cleanup`). Experimental: its tests use a fake home folder and stub commands, and it has had no long run on a real Mac yet ([what is tested](docs/15-known-limits.md#what-is-tested-and-what-is-not)). Every hour it deletes, for good, the build output in the build folders that Satellites itself made (eight folders by name, such as `Build/Products`; never the build folder itself, its packages or its logs), once nothing in such a folder changed for 72 hours (6 when the disk is nearly full), and simulators that its jobs left behind. Two settings widen that: a list of folders that hold the build folders which your agents named themselves (`AUTO_CLEANUP_BUILD_ROOTS`), and the free space (`KEEP_FREE_GB`) below which a build folder is cleaned after 1 to 24 idle hours, the one that was idle longest first, until that much is free again. A second opt-in (`--xcode-caches`) adds the same folders in Xcode's own DerivedData, and test clones, and `satellites setup --no-auto-cleanup` switches it off again. It deletes first, and starts no git before its last delete; it removes no checkout of yours. For the repositories that you list, `satellites auto-cleanup` lists the checkouts of your agents (linked git worktrees) with what each one holds: its size, its last activity, uncommitted files and unpushed commits (experimental, an inventory). ([07](docs/07-storage-cleanup.md)) |
| 🛡️ | **Stop runaway tests** | A runaway test is stopped before it uses all your RAM. `memguard` (installed by `satellites setup`) watches memory and stops a runaway job that Satellites started. Until you switch it on, it only logs what it would stop. ([06](docs/06-memory-guard.md)) |
| 🪶 | **Slimmer simulators (44% less RAM in one test)** | In one test, a test simulator used 5.9 GB instead of 10.6 GB. Your numbers will differ ([example numbers](#example-numbers)). With `--slim`, `job-sim` uses the optional tool [simslim](https://github.com/MobAI-App/simslim) to turn off the simulator services that tests do not need. ([01](docs/01-slim-simulators.md)) |
| 📱 | **A clean simulator per run** | Every test run starts on a simulator of its own. `satellites job-sim run <name> -- <command>` creates a new simulator for the job and deletes it afterwards, so test runs do not share state. ([02](docs/02-disposable-simulators.md)) |
| ⏱️ | **Unstick test runs** | A stuck test run is stopped for you. `satellites capped-run -- <command>` ends a run that takes too long or uses too much memory. ([06](docs/06-memory-guard.md#stop-stuck-test-runs-automatically)) |
| 🔒 | **Builds share the CPU** | Builds no longer fight over the CPU. Experimental. `satellites setup --build-lock` makes `xcodebuild` runs take turns and caps their parallel test workers. ([04](docs/04-build-lock.md), [what is tested](docs/15-known-limits.md#what-is-tested-and-what-is-not)) |
| ⚡ | **Faster test runs (5 min, not 36, in one test)** | In one test, with one app, each change got its test results in about 5 minutes instead of 36. Your numbers will differ ([example numbers](#example-numbers)). Experimental. `satellites test-change` builds once and runs a short test plan, which `satellites fast-test-plan` writes, plus the slower test classes that you name. The plan can wrongly leave a logic test out, so run your full suite before you merge. ([05](docs/05-fast-test-plan.md), [what is tested](docs/15-known-limits.md#what-is-tested-and-what-is-not)) |
| 🩺 | **Know if your Mac has room** | You know whether your Mac can take more work. `satellites health` shows load, memory and disk, then one answer: `OK`, `WAIT`, `STOP`, `UNKNOWN` or `LOW-DISK`. ([09](docs/09-health-check-and-logging.md)) |
| 📈 | **See what slowed your Mac** | You can see afterwards what slowed it down. `load-logger` (installed by `satellites setup`) records what was running when load or memory was high. ([09](docs/09-health-check-and-logging.md#see-what-slowed-your-mac-down)) |
| 🔦 | **See three places where disk space hides** | You see disk space in three places that a listing of your own folders does not show, when the sizes of your folders do not add up to the space that is gone. `satellites hidden-space` shows the disk as `df` counts it, and three readings, the largest first, each with its share of the disk: the symbol cache of macOS, deleted files that processes of yours still have open, and the swap files. Then it lists six places that it did not look at. It only reads: it deletes nothing, and each reading says what you can do by hand. ([16](docs/16-hidden-disk-space.md)) |
| ✅ | **Clean up safely** | You know that nothing is running before you clean up. `satellites active-work-gate` tells you whether a build or test is running right now. ([07](docs/07-storage-cleanup.md#check-nothing-is-running-before-you-clean-up)) |
| 💾 | **Smaller backups** | Build output stays out of Time Machine. In one test, build output held 49 GB; yours depends on your projects ([example numbers](#example-numbers)). `satellites setup --time-machine` leaves build output out of Time Machine. ([08](docs/08-spotlight-and-time-machine.md#keep-backups-small)) |

**Guides** on how to set up the Mac around the tools. You follow these pages
yourself; Satellites does not change these settings.

| | What you get | How it works |
|---|---|---|
| 🔍 | **Spotlight off your builds** | Spotlight no longer takes CPU from your builds: in one test, that was about 860,000 build files that it no longer indexes. Each build writes thousands of files, and Spotlight indexes every one while the build runs. Exclude the build folders, or turn indexing off on a Mac that only runs agents. ([08](docs/08-spotlight-and-time-machine.md#give-your-builds-more-cpu)) |
| ☁️ | **Build files out of iCloud** | Your build files stay out of cloud sync. iCloud Drive and similar tools upload every build file if the project is in a synced folder. Keep projects in a plain folder. ([08](docs/08-spotlight-and-time-machine.md#keep-build-files-out-of-the-cloud)) |
| 📁 | **Faster rebuilds (12 s, not 86 s, in one test)** | In one test, with one app, a one-file change rebuilt in 12 s in the checkout's own build folder. A new folder meant a full 86 s build and 6.7 GB more on disk. Give each checkout one build folder and use it for every build. A new folder for every run means a full build each time, and gigabytes that nobody deletes. ([04](docs/04-build-lock.md#speed-up-repeat-builds-and-save-disk-space)) |
| 🖥️ | **Run a Mac headless** | Your Mac keeps working with no one at the screen. Set sleep, crash dialogs, the screen saver and restarts so that they do not stop the work. ([12](docs/12-headless-mac.md)) |
| 🤖 | **Keep your chat free** | Your chat stays free while your agents work. Start each agent job in the background, on its own copy of the code, with rules for what it may run. The page has a brief to give your agents. ([11](docs/11-background-agents.md)) |
| 🔬 | **Profile with Instruments CLI** | Find out from the terminal why your iOS app is slow in the Simulator, and compare before and after a fix. An agent records your app in the iOS Simulator with Instruments (`xctrace`) and reports numbers before and after a fix. ([10](docs/10-instruments-cli.md)) |
| 📐 | **Size your Mac** | You know which limits fit your Mac, and how much Mac you need. See the limits that Satellites picks for each memory size, and how to choose your own. ([13](docs/13-sizing-the-mac.md)) |
| 🧩 | **Let your agent set it up** | Your coding agent sets Satellites up for you. Your coding agent follows [SETUP.md](SETUP.md), asks before each change, and lists how to undo it. |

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
[a few commands](SETUP.md#step-1-check-that-the-mac-is-ready-read-only) get
Xcode ready first. The tests run on GitHub's `macos-15` and `macos-latest`
runners, and on no other version of macOS
([what is tested](docs/15-known-limits.md#what-is-tested-and-what-is-not)).

```sh
git clone https://github.com/joshuanewton/satellites.git ~/satellites
export PATH="$HOME/satellites/bin:$PATH"
satellites status                          # read-only: what is on this Mac
```

Add the `export` line to `~/.zshenv`: zsh reads that file for every shell, so
`zsh -c` and the shells that agents start find `satellites` too. If you set
`ZDOTDIR`, add the line to `$ZDOTDIR/.zshenv` as well: a zsh that starts with
`ZDOTDIR` set reads that file, and not `~/.zshenv`. For bash, add it to
`~/.bash_profile`, which login shells read (`bash -lc`); a plain `bash -c`
reads no start file, so use the full path there. Keep the clone in a plain
folder, not in Documents, Desktop, Downloads or a cloud folder. Or install
the latest release with Homebrew:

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
build folder, and loads two LaunchAgents, `memguard` and `load-logger`. The
automatic cleanup is a third one, which setup installs only when you ask for
it (`--auto-cleanup`).
`<UDID>` is a simulator of your own that the scripts must never touch;
`satellites status` lists them. `satellites undo` shows what it would remove,
and `satellites undo --apply` removes it (see [Safety](#safety)).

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
([more examples](docs/14-install-and-commands.md#queue-builds-and-limit-test-runs)).
Three read-only checks are useful at any time:

```sh
satellites health         # load, memory and disk, then a verdict
satellites cleanup        # what you could delete to free disk space
satellites hidden-space   # disk space in three places that a listing of your own folders does not show
```

`satellites help` lists every command, and each command prints its options
with `--help`. The reference says [what each one may delete or
stop](docs/14-install-and-commands.md#what-each-script-may-delete-or-stop).

## Example numbers

These numbers are examples from tests on my own Mac (64 GB, 18 cores), with
one app, run with the setup that Satellites grew out of. They show what such
settings can do; they are not benchmarks of these scripts, and your numbers
will differ with your Mac and your projects.

| What was measured | Result | What made the difference |
|---|---|---|
| Memory of one booted simulator during the fast test plan (892 tests), read once | 10.6 GB stock, 5.9 GB slim | simslim had switched off the simulator services that the tests did not need. |
| Time of one test run with 2 test workers | About 36 min for the full plan, about 5 min for the fast plan | The fast plan runs fewer tests: it leaves out the hosted UI classes. |
| Build after a one-file change (one app, Simulator build, 18-core Mac) | 12 s in the same build folder; 86 s and 6.7 GB in a new one | Xcode reuses the earlier build output in the same folder. |
| Build output on my Mac, one day | 49 GB in about 860,000 files | What Time Machine and Spotlight skip once the build folders are excluded. |

## Safety

Satellites stops or deletes only what it started, created or recorded, or
what you listed or opted in for it. Everything else is reported.

- **A cleanup is aimed at build output and job simulators, never at your
  code or your git data.** No cleanup runs a git command that deletes: none
  removes a worktree, a branch, a commit or a stash that way. What the
  automatic cleanup deletes is build output that the next build makes
  again, and test simulators that Satellites itself made for a job. A
  folder that the cleanup report offers goes to the Trash, so you can put
  it back. Before a folder of build output goes, a look at names keeps it
  when it holds a git repository: a `.git`, or `HEAD` next to `objects`.
  Two places are not covered by that look. A file that you save by hand
  inside one of the eight build-output folders goes with that folder, as
  it does with Xcode's own Clean, and so does git data there under any
  other name
  ([limits of the tools](docs/15-known-limits.md#limits-of-the-tools)).
  And a simulator that a cleanup deletes goes with all that is in it, also
  a git repository: no cleanup looks for git data in a simulator
  ([rare cases](docs/15-known-limits.md#rare-cases-and-what-to-do)).
- **The cleanup report deletes nothing.** You choose each item and run its
  command, which checks the item again first. A folder goes to the Trash, and
  the command prints how to put it back. Only `job-sim` deletes simulators,
  after the same checks. No folder that holds git data gets a command: a
  `.git` at any depth, or a repository without a checkout, keeps it
  report-only, and so does a place inside a git checkout. Git is not asked.
- **The automatic cleanup (experimental) is off until you opt in, and
  deletes build output by its place.**
  It deletes for good, with no Trash: eight folders of build output, by
  their names, in the build folders that Satellites itself made, and
  simulators that its jobs left behind. It never deletes a build folder
  itself, a file at its top, its logs, its test results, or the packages
  that Xcode fetched. A file that you save inside one of the eight folders
  goes with it. It deletes nothing in a folder that is locked, or in which
  a process has a file open. Two settings in the config file widen this:
  `AUTO_CLEANUP_BUILD_ROOTS` adds folders in which it looks for build
  folders, and `KEEP_FREE_GB` shortens the wait of 72 idle hours to
  between 1 and 24 while less than that much is free. Xcode's own caches
  are a second opt-in, and `satellites setup --no-auto-cleanup` switches
  it off again.
  [The known limits](docs/15-known-limits.md#limits-of-the-tools) say what
  it does not protect.
- **The automatic cleanup asks git nothing before a delete.** A round
  deletes first, and starts git only for the list of the checkouts, which
  comes last. The folder in which Xcode keeps Swift package checkouts is
  not one that it deletes. A look at names keeps a build folder whose
  build output holds a `.git`, a repository without a checkout, an Xcode
  archive or another build folder (one of Satellites, or one that someone
  named for a build), or that lies inside a git
  checkout. Right before each rename and each removal, a round asks once
  more whether a folder was moved, or a `.git` was made, since that look.
- **No round removes a checkout of yours.** A checkout holds work, and
  nothing but its contents says whether it may go. For the repositories
  that you list, the automatic cleanup lists the checkouts of your agents
  (experimental, an inventory): where each one is, its branch, its size,
  its last activity, and whether it holds uncommitted files or unpushed
  commits. Each answer is yes, no or unknown, and any doubt is unknown. It
  prints no command that removes a checkout, and no line of it says that
  one can go
  ([why](docs/15-known-limits.md#why-the-automatic-cleanup-removes-no-checkout)).
- **Your simulators are protected** by UDID (`PROTECTED_SIMS`). A malformed
  entry stops the commands instead of switching the protection off. Check the
  list with `satellites status`, and read
  [what it does not cover](docs/15-known-limits.md#limits-of-the-tools).
- **memguard starts in observe mode.** It logs what it would stop. Read that
  log for a week before you switch it on. Then it stops only process groups
  that a Satellites wrapper started.
- **Setup can be removed.** `satellites undo` shows what it would remove.
  `satellites undo --apply` removes only the files that setup recorded, if
  unchanged, and the empty folders that setup made. Config and logs stay.
- **No telemetry, no network calls.** You download only the clone (or the
  Homebrew package) and, if you want it, simslim.

## Where to read more

Each row of [What you get](#what-you-get) links to its page. Two more pages
are reference: [install and commands](docs/14-install-and-commands.md) and
the [known limits](docs/15-known-limits.md).

When the disk fills up and the sizes of your folders do not explain it, read
[See three places where disk space hides](docs/16-hidden-disk-space.md). It
says what `satellites hidden-space` reads, what was measured on one Mac, and
what other people report of the symbol cache of macOS.

## Status

Version 0.5.0 is an alpha. Its tests use a fake home folder, stub commands
and harmless processes. The [known limits](docs/15-known-limits.md) say what
has run on a real Mac, and what has not.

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
