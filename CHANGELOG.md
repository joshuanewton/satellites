# Changelog

All notable changes to this project are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.1.1] - 2026-12-12

Still an **alpha**. This version is stricter about settings and signals,
repairs `--help`, and corrects the pages.

### Added

- `docs/14-install-and-commands.md`: the reference for install, update, setup
  options, wrapping heavy work, the scripts, settings and undo. These details
  moved out of the README.
- `docs/15-known-limits.md`: the known limits, which were a section of this
  file, and what has run on a real Mac.
- A "What's in it" list at the top of the README, and an icon. The notice for
  the Lucide glyph in the icon is in `docs/assets/NOTICE.md`.
- An install check (`.github/workflows/install.yml`). Once a week it installs
  Satellites with Homebrew and from a clone on a clean macOS runner, then
  runs the read-only commands and the disposable-simulator demo. From the
  clone it also runs `setup` twice and `undo --apply` with the real
  `launchctl`, and `xcodebuild -version` through the build lock.

### Changed

- A config line that names no setting stops every script (exit 64), and so
  does text after a closing quote. Both were ignored, so a typo such as
  `PROTECTED_SIM` switched the protection off without a word. A relative
  `SIMSLIM_BIN` or `MEMGUARD_ALERT_CMD` stops its script too.
- A build lock that cannot work (its folder cannot be made or written,
  `python3` is missing) no longer stops every build: `xcodebuild` runs
  without the lock, after one warning line. It exited 75.
- `satellites cleanup` gives a build folder with Swift package checkouts a
  delete command when git shows every checkout clean. It only reported such
  folders, which most apps have.
- The cap on parallel test workers follows RAM: 1 below 32 GB, else 2. It was
  2 on every Mac. `TEST_WORKERS_MAX` still overrides it, and `test-change`
  uses the same number.
- A usage error exits 64 in every command. Some exited 2.
- Sizes are binary gigabytes everywhere (1 GB is 1,073,741,824 bytes), and
  `satellites cleanup` cuts free disk space to whole GB as `satellites
  health` does. The two gave different numbers for one disk.
- In `satellites cleanup --json`, the kind of a test-change run or a result
  bundle is `test-result`. It was `results`.
- `satellites cleanup --help` is shorter: `docs/07-storage-cleanup.md`
  describes the checks.
- The privacy scan in `tests/run.sh` checks the email addresses of commits
  only with `SATELLITES_MAINTAINER_CHECK=1`, so the tests pass for a
  contributor who commits under their own address.
- The README is rewritten around what the tools do. It states the limits
  next to its claims, marks `test-change` and the build lock as experimental,
  and says which macOS versions CI tests. The pages state each caveat once
  and label measurements as examples.
- A conduct problem is reported through the repository's private "Report a
  vulnerability" form, with "Conduct" at the start of the title.

### Fixed

- Every command prints its usage for `-h` and `--help` on stdout and exits 0,
  before it reads the config or changes anything. Seven did not:
  `xcodebuild-lock --help` took a build slot and ran the real `xcodebuild`,
  `load-logger --help` could write a log entry, `status` and
  `active-work-gate` ran their checks, and `undo`, `simslim-guard` and
  `test-change` reported an error.
- memguard looks again right before each signal, and signals nothing that
  changed since it chose its target: the group's record, the process behind
  the pid, or a protection.
- `job-sim delete` reads the whole folder of the simulator, and looks at the
  simulator again right before it deletes it. `test-change` reads
  `PROTECTED_SIMS` again before the build and before every test run.
- `satellites undo --apply --dry-run` is refused. It applied, because undo
  read only its first option. Undo also keeps a LaunchAgent's file while
  `launchctl` still lists its job.
- `setup --build-lock` writes its `PATH` lines where zsh reads them when
  `ZDOTDIR` is set. `setup --time-machine` leaves a folder alone when `tmutil`
  cannot say whether it is excluded, so undo never removes an exclusion of
  your own.
- The build lock's cap also holds for a worker count of `0` or a word.
- `heavy-slot --status` and `satellites status` make no file.
- `satellites cleanup` works on a Mac that has never run parallel tests. It
  stopped there, because `simctl` fails for a device set that does not exist.
- The cleanup report no longer offers a folder that has only the name of an
  Xcode cache folder, and a `.satellites-root` file counts only when it holds
  the text that Satellites wrote. Under Homebrew, the commands that it prints
  still work after `brew upgrade`.
- `job-sim reap` no longer lists a record whose simulator is already gone.
  `satellites cleanup` offers the command that removes such a record.
- `fast-test-plan` reads a file-level variable as a window helper, and no
  longer takes a local of the same name for one.
- Pages: the tables in `docs/13-sizing-the-mac.md` are repaired; the profiling
  recipe in `docs/10-instruments-cli.md` boots the simulator before it
  installs the app; `SETUP.md` step 8 reads the exit code of `satellites
  health` as a verdict; and `docs/11-background-agents.md` promises only what
  its launcher does.

### Removed

- `job-sim create`. It made a simulator that `job-sim delete` then refused for
  two days and that `job-sim reap` never listed. Use `job-sim run`, which
  deletes its simulator when the job ends.

### Known limits

This is the short list; [docs/15-known-limits.md](docs/15-known-limits.md)
gives the reason for each limit.

- `test-change`, a real build under the build lock, `cleanup delete` into the
  real Trash and memguard's acting mode have not run on a real Mac.
- No memory limit covers an app inside a simulator.
- The first heavy slots open without a look at memory.
- The build lock sees only the `xcodebuild` calls that find it in `PATH`.
- `PROTECTED_SIMS` binds the Satellites scripts only.
- Nothing is cleaned automatically: `satellites cleanup` only reports.

## [0.1.0] - 2026-12-11

First public version: an **alpha**. It passed its tests (a fake home folder,
stub commands, harmless processes) and one smoke check on a real Mac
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

What this version may delete or stop is in the README, under
[Safety](README.md#safety). Its known limits were those of 0.1.1, and what
0.1.1 changed and fixed.

[Unreleased]: https://github.com/joshuanewton/satellites/compare/v0.1.1...HEAD
[0.1.1]: https://github.com/joshuanewton/satellites/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/joshuanewton/satellites/releases/tag/v0.1.0
