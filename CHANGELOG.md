# Changelog

All notable changes to this project are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.1.1] - 2026-12-12

Still an **alpha**. This version fixes `--help`, the size units and the pages.

### Added

- `docs/14-install-and-commands.md`, a fourteenth page: the reference for
  install, update, setup options, wrapping heavy work, the scripts, settings
  and undo. These details moved out of the README.
- A "What's in it" list at the top of the README, and an icon. The notice for
  the Lucide glyph in the icon is in `docs/assets/NOTICE.md`.
- An install check (`.github/workflows/install.yml`). Once a week it installs
  Satellites with Homebrew and from a clone on a clean macOS runner, then
  runs the read-only commands and the disposable-simulator demo.

### Changed

- The cap on parallel test workers follows RAM: 1 below 32 GB, else 2. It was
  2 on every Mac. `TEST_WORKERS_MAX` still overrides it.
- A usage error exits 64 in every command. Some exited 2.
- Sizes are binary gigabytes everywhere (1 GB is 1,073,741,824 bytes).
  `satellites cleanup` counted free disk space in decimal gigabytes, so it
  disagreed with `satellites health`.
- The privacy scan in `tests/run.sh` checks the email addresses of commits
  only with `SATELLITES_MAINTAINER_CHECK=1`, so the tests pass for a
  contributor who commits under their own address.
- The README is rewritten around what the tools do, and states the limits of
  the queue, the disposable simulators and `PROTECTED_SIMS` next to its
  claims. The pages state each caveat once, describe defaults as rules that
  follow the Mac, and label measurements as examples.

### Fixed

- Every command prints its usage for `-h` and `--help` on stdout and exits 0,
  before it reads the config or changes anything. Seven did not:
  `xcodebuild-lock --help` took a build slot and ran the real `xcodebuild`,
  `load-logger --help` could write a log entry, `status` and
  `active-work-gate` ran their checks, and `undo`, `simslim-guard` and
  `test-change` reported an error.
- `satellites cleanup` works on a Mac that has never run parallel tests. It
  stopped there, because `simctl` fails for a device set that does not exist.
- `job-sim reap` no longer lists a record whose simulator is already gone.
  `satellites cleanup` offers the command that removes such a record.
- Pages: the tables in `docs/13-sizing-the-mac.md` are repaired; the profiling
  recipe in `docs/10-instruments-cli.md` boots the simulator before it
  installs the app; `SETUP.md` step 8 reads the exit code of `satellites
  health` as a verdict; `docs/11-background-agents.md` promises only what its
  launcher does; and `docs/06-memory-guard.md` no longer says that memguard
  checks a group again right before it signals.

### Removed

- `job-sim create`. It made a simulator that `job-sim delete` then refused for
  two days and that `job-sim reap` never listed. Use `job-sim run`, which
  deletes its simulator when the job ends.

### Known limits

- **Little has run on real Macs.** The numbers in the pages predate the
  published scripts ([README](README.md#example-numbers)). One smoke check of
  0.1.0 ran on a real Mac. A real `test-change` run, a second `satellites
  setup` under launchd, and the build lock after a real build are still
  unchecked ([the list](packaging/homebrew/README.md#checks-on-a-real-mac)).
- **No automatic cleanup.** `satellites cleanup` only reports. Automatic
  cleanup comes in a later version.
- **No memory limit covers an app inside a simulator**, and a tool that starts
  its own process group without a wrapper is outside the job: neither is
  counted or stopped ([page 06](docs/06-memory-guard.md)).
- **A signal can reach a reused process id.** The wrappers check a process
  group right before each signal, which leaves only microseconds. memguard
  does not check again before SIGKILL, later in the same check.
- **The first slots of the queue (`HEAVY_MIN`) open without a look at
  memory** ([page 03](docs/03-heavy-job-queue.md)).
- **A job simulator can stay behind**: when job-sim is killed, when it cannot
  prove that the job's processes are gone, or when `simctl delete` fails.
  `job-sim delete` refuses it until it has been idle for
  `CLEANUP_SIM_IDLE_DAYS`. That command reads the simulator's state before
  its in-use scan and looks for recent changes only 8 folders deep, so a
  simulator that boots during the scan, or that changed only deeper down, can
  still be deleted ([page 02](docs/02-disposable-simulators.md)).
- **`PROTECTED_SIMS` binds the Satellites scripts**, not an agent's own
  `simctl` or `xcodebuild`. A well-formed UDID of no simulator, or a
  misspelled key, protects nothing and stops nothing. `test-change` reads the
  list once, when it starts.
- **The build lock** covers only shells whose start files have its `PATH`
  line. With `ZDOTDIR` exported, setup still writes the line for
  non-interactive shells to `~/.zshenv`, which zsh then does not read. The
  cap lowers a caller's worker count only when it is above the cap (`0`
  passes through), and `test-change` asks for 2 workers unless you pass
  `--workers` or the lock lowers it.
- **The fast test plan matches names**, so it can skip a logic class or keep a
  hosted one ([page 05](docs/05-fast-test-plan.md#pitfalls)).
- **The cleanup report can offer a build folder that holds source code** that
  it does not recognize: a bare git repository, handwritten files in a folder
  named like an Xcode cache, or a `.git` deeper than the check looks. It also
  takes any file named `.satellites-root` as permission to suggest the
  folders next to it. Look at each folder first. It goes to the Trash, where
  it still uses its disk space until you empty the Trash. Under Homebrew the
  printed commands name the installed version's folder, so make a new report
  after `brew upgrade`.
- **Undo** checks the LaunchAgent file on disk, not the job that runs: if
  something else loaded a job under the same label after setup, undo stops
  it. It removes the whole marked `PATH` block, with any lines that you added
  inside it (a copy of the old file stays next to it). If `tmutil isexcluded`
  fails for a folder that Time Machine already skips, setup counts the
  exclusion as its own and undo removes it. `undo` reads only its first
  option.
- **Config values.** Text after a closing quote is lost without an error,
  except in `PROTECTED_SIMS`. `SIMSLIM_BIN` and `MEMGUARD_ALERT_CMD` are not
  checked for a relative path.
- **`satellites status`** creates empty slot files when the queue's lock folder
  exists.

## [0.1.0] - 2026-12-11

First public version: an **alpha**. It passed hermetic tests (a fake home
folder, stub commands, harmless processes) and one smoke check on a real Mac
(macOS 27.2, Xcode 27.2: 21 protected simulators untouched, one slim job
simulator, capped-run's memory and time limits fired).

### Added

- `satellites` command (zsh) that runs the scripts: `setup`, `status`,
  `health`, `cleanup`, `undo`, and each script by name. It puts its own folder
  first in `PATH` for the scripts, so a clone works without a `PATH` change.
- `SETUP.md` and `AGENTS.md`: an agent sets up Satellites from one sentence,
  asks before each change, and ends with a report and undo commands.
- `setup` script: config, LaunchAgents (memguard in observe mode, the load
  logger), optional build lock (`PATH` blocks in `~/.zshenv`, `~/.zprofile`
  and `~/.zshrc`) and Time Machine exclusions; `--protect-existing`; `status`
  (read-only) and `undo` (a dry run unless `--apply`).
- Scripts: simslim-guard, job-sim, heavy-slot, xcodebuild-lock, memguard,
  capped-run, health-check, load-logger, active-work-gate, dev-cleanup,
  fast-test-plan, test-change.
- `satellites cleanup --json`, one JSON object for agents, and `satellites
  cleanup delete <path> [--apply]`, which moves one listed folder to the
  Trash after it runs the report's checks again
  ([Storage cleanup](docs/07-storage-cleanup.md), with a section for agents).
- Thirteen pages on running iOS agents on one Mac (`docs/01` to `docs/13`).
- Homebrew formula for the tap `joshuanewton/homebrew-tap`; simslim is
  optional, not a dependency. A release workflow runs the checks, builds the
  tarball and prints its sha256.
- Tests with a fake home folder and stubs; CI with shellcheck, syntax checks
  and the tests; Code of Conduct, security policy, issue and PR templates.

### What it deletes and stops

- Every folder that Satellites deletes goes to your Trash. Only `job-sim`
  deletes simulators ([Storage cleanup](docs/07-storage-cleanup.md)).
- `satellites cleanup`, `job-sim reap` and `test-change` only report. `job-sim
  run` deletes the simulator that it created, at the end of the same run,
  after it reads `PROTECTED_SIMS` again, and only when every process group of
  the job is proven gone.
- memguard starts in observe mode. With `--apply` it stops only process groups
  that a Satellites wrapper registered and that it can prove are the same
  groups; other records are report-only ([page 06](docs/06-memory-guard.md)).
- The wrappers (capped-run, job-sim, test-change's runs) signal a process
  group only while it is proven to be the one they started. A wrapper reaps
  its command only after it has removed the command's registration, and
  test-change waits for every process of a registered build or test run, not
  only for `xcodebuild`.
- setup stops only a LaunchAgent that its manifest says it installed, never
  overwrites a backup, and never lets a log rotation replace a file that
  Satellites did not make. `satellites undo` removes only the files that
  setup recorded, if unchanged, and then the empty folders that setup made
  ([page 14](docs/14-install-and-commands.md#undo)).
- A config file (or a folder above it) that is a symlink to nothing stops
  every script (exit 64), because it may hold protections.

[Unreleased]: https://github.com/joshuanewton/satellites/compare/v0.1.1...HEAD
[0.1.1]: https://github.com/joshuanewton/satellites/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/joshuanewton/satellites/releases/tag/v0.1.0
