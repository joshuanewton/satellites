# Changelog

All notable changes to this project are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.1.1] - 2026-12-12

Still an **alpha**: read the [known limits](docs/15-known-limits.md) first.
After you update, run `satellites status`: it now stops on a config line that
0.1.0 ignored, and names the line. Then run `satellites setup` again, which
reloads the LaunchAgents.

### Added

- A reference page for install, commands and settings
  ([docs/14](docs/14-install-and-commands.md)), and one page for the known
  limits ([docs/15](docs/15-known-limits.md)).
- An install check in CI. On every change it installs Satellites from a
  clone on a clean Mac, and runs `setup`, `undo --apply` and the build lock
  with the real `launchctl` and `xcodebuild`.

### Changed

- **A typo in the config stops the command instead of switching a rule off.**
  A line that names no setting (`PROTECTED_SIM`, say), or text after a
  closing quote, stops every command that reads the config. `capped-run` and
  `fast-test-plan` do not read it. A relative `SIMSLIM_BIN` or
  `MEMGUARD_ALERT_CMD` stops the command that uses it.
- **A build lock that cannot work no longer stops your builds.** When its
  folder cannot be written or `python3` is missing, `xcodebuild` runs without
  the lock and prints one warning.
- **The cap on parallel test workers follows RAM:** 1 below 32 GB, else 2.
  `TEST_WORKERS_MAX` still overrides it, and `test-change` uses the same
  number.
- **`satellites cleanup` gives a delete command for a build folder with Swift
  package checkouts**, which most apps have, when every checkout is exactly
  as git made it.
- **Sizes are binary gigabytes everywhere**, so `satellites cleanup` and
  `satellites health` show the same free space for one disk.
- **For scripts that call Satellites:** a usage error exits 64 in every
  command.
- A conduct problem is reported through the repository's private "Report a
  vulnerability" form, with "Conduct" at the start of the title.

### Fixed

- **`--help` and the read-only commands change nothing.** As the first
  argument, `--help` or `-h` prints the usage and exits 0 before the command
  reads the config. In 0.1.0, `xcodebuild-lock --help` took a build slot and
  ran `xcodebuild`, and `heavy-slot --status` and `satellites status` could
  make a file.
- **Protection is checked at the last moment.** memguard looks again right
  before each signal, `job-sim delete` looks at the simulator again right
  before it deletes it, and `test-change` reads `PROTECTED_SIMS` again before
  the build and before every test run, and again when one of them gets its
  build slot after a wait. What changed since the first look is left alone.
- **memguard stops a runaway process with its whole process group**, so its
  child processes no longer run on. It now protects Ghostty, WezTerm and
  Alacritty, whose process names it had wrong, and reads protected names in
  any letter case. Before it stops a whole job, it checks again that the Mac
  is under pressure.
- **Jobs that you start with `nohup` keep running when their terminal
  closes.** `capped-run`, `job-sim` and `test-change` stopped them.
- **`capped-run` keeps its limits when it cannot read its records of the
  job:** it then counts and stops every process that its command started.
- **`satellites health` says `UNKNOWN` when it cannot read the kernel's
  memory pressure level.** It could say `OK`.
- **Setup works over SSH.** With nobody logged in at the screen, it puts the
  LaunchAgents in place, and they load at the next login; setup and
  `satellites status` say so.
- **Setup is stricter.** `--time-machine` keeps a folder in the backup when
  it holds a git repository at any depth, and excludes nothing when its check
  fails. `--protect` refuses a simulator whose runtime is not available, and
  two setups that protect simulators at once no longer lose one list.
  `--no-agents` with `--agents` or a memguard mode, or an empty list for
  `--protect` or `--agents`, stops setup (exit 64). `satellites status` shows
  the mode that memguard really runs in.
- **Undo is stricter.** `satellites undo --apply --dry-run` is refused; in
  0.1.0 it applied. Undo keeps a LaunchAgent's file while `launchctl` still
  lists its job or cannot say, keeps a `.satellites-root` file that you
  changed, and never removes a Time Machine exclusion of your own. A shell
  start file that setup made, and that holds only the `PATH` block, is
  removed.
- **Cleanup.** `satellites cleanup` works on a Mac that has never run
  parallel tests. It no longer offers a folder that has only the name of an
  Xcode cache folder, and under Homebrew the commands that it prints still
  work after `brew upgrade`. `job-sim reap` no longer lists a record whose
  simulator is gone; the cleanup report offers the command that removes it.
- **Cleanup keeps more of your work.** It runs no command that a
  repository's own git settings name. It offers a test-change run folder only
  in a build folder that you opted into, and Xcode's own DerivedData only when
  you list it, also when it is your `DERIVED_DATA_ROOT`. `cleanup delete
  --apply` works in an account that has no Trash yet: it makes one, for you
  only.
- **job-sim keeps its simulator, and says so, when `simctl` cannot list the
  simulators at the end of a run.** `job-sim delete` checks idle and in use
  once more right before it deletes.
- **The error logs of the LaunchAgents no longer grow without end.**
  `memguard.err` and `load-logger.err` move to `.1` at 1 MB.
- **Build lock.** Its cap on test workers also holds for a worker count of
  `0` or a word, and `setup --build-lock` writes its `PATH` lines where zsh
  reads them when `ZDOTDIR` is set.
- **Fast test plan.** `fast-test-plan` reads a file-level variable as a
  window helper, and no longer takes a local of the same name for one. A
  `private` or `fileprivate` helper counts only in its own file.
- **Pages and tests.** The install steps put the clone's `PATH` line in
  `~/.zshenv`, so that agent shells find `satellites`; if yours is in
  `~/.zshrc`, move it. The profiling recipe boots the simulator before it
  installs the app, and step 8 of `SETUP.md` runs the cleanup report only
  after a verdict of `satellites health` (exit code 0 to 4). The tests pass
  for a contributor who commits under their own email address.

### Removed

- `job-sim create`. Use `job-sim run`, which deletes its simulator when the
  job ends.

## [0.1.0] - 2026-12-11

First public version, an **alpha**. It passed its tests (a fake home folder,
stub commands, harmless processes) and one smoke check on a real Mac.

### Added

- The `satellites` command, with `setup`, `status`, `health`, `cleanup` and
  `undo` (a dry run unless `--apply`), and the scripts behind it:
  simslim-guard, job-sim, heavy-slot, xcodebuild-lock, memguard, capped-run,
  health-check, load-logger, active-work-gate, dev-cleanup, fast-test-plan
  and test-change.
- `satellites cleanup --json` for agents, and `satellites cleanup delete
  <path> [--apply]`, which moves one listed folder to the Trash after it
  runs the report's checks again.
- `SETUP.md` and `AGENTS.md`, so that a coding agent can set up Satellites,
  and thirteen pages on running iOS agents on one Mac.
- A Homebrew formula, tests with a fake home folder and stubs, CI, a Code of
  Conduct, a security policy, and issue and PR templates.

[Unreleased]: https://github.com/joshuanewton/satellites/compare/v0.1.1...HEAD
[0.1.1]: https://github.com/joshuanewton/satellites/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/joshuanewton/satellites/releases/tag/v0.1.0
