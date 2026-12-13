# Changelog

All notable changes to this project are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/).

## [Unreleased]

After you update:

1. **Heavy jobs now wait on a nearly full disk.** `heavy-slot` starts no job
   while less than 10 GB is free on the disk of your home folder
   (`HEAVY_MIN_FREE_GB`), on a disk of any size. A job that 0.1.1 started
   there now waits, holds no slot, and exits 75 after `HEAVY_WAIT_MAX` (6 h).
   Free space with `satellites cleanup`, or set `HEAVY_MIN_FREE_GB` lower;
   `0` switches the line off.
2. **The active-work gate says BUSY more often.** By default it now also
   knows `swift-build`, `swift-frontend`, `clang` and `xctrace`. A script of
   yours that waits for CLEAR waits while one of them runs.
   `ACTIVE_WORK_PROCESSES="xcodebuild xctest XCTestAgent"` gives the list of
   0.1.1.
3. **A check that cannot run is exit 20, not 1,** in `job-sim delete` and in
   `satellites cleanup delete`. A script that reads exit 1 as "refused" must
   read 20 as "nothing is known, nothing was deleted".

### Added

- **Your disk can stay clear by itself.** `satellites setup --auto-cleanup`
  installs an automatic cleanup that runs a round every 15 minutes. It
  clears idle Xcode build folders in the folders that you opted into, and
  nothing else: a build folder that Xcode's own `info.plist` proves, that
  holds nothing at its top that Xcode does not put there, and that passes
  the checks of `satellites cleanup`, checked again right before the move.
  Everything else that the report offers stays for the report. It is off
  until you opt in
  ([how it works](https://github.com/joshuanewton/satellites/blob/main/docs/07-storage-cleanup.md#keep-your-disk-from-filling-up)).
- **It starts in watch mode, and deletes nothing.** Each round logs where it
  looks, what it would delete, what it leaves to the report and why, and
  how much space that would free
  (`~/Library/Logs/satellites/auto-cleanup.log`). `satellites setup
  --apply-auto-cleanup` switches it to act mode once a round in watch mode
  has looked at every folder, to its end. That round stands for the folders
  that it looked in, the cleanup settings, the protected simulators, the
  config file and the version of Satellites. After a change of one of them,
  act mode deletes nothing, and says what changed, until you run
  `satellites auto-cleanup` once. `--watch-auto-cleanup` switches back, and
  `satellites undo --apply` removes it.
- **Nothing is gone for good before 24 hours are over.** Act mode moves a
  build folder into a quarantine folder in its root, and removes it for good
  only after the grace time (`CLEANUP_AUTO_GRACE_HOURS`, 24), however full
  the disk is, when every check passes again. `satellites auto-cleanup
  --list` shows what waits there, and until when, and `satellites
  auto-cleanup --restore <name>` puts one folder back.
- **It skips a round while it sees a build or a test run or hold a slot,**
  and it deletes nothing more in a round in which a check cannot run.
- **You can see what it did.** `satellites status` shows the mode and the
  last run of the automatic cleanup and counts what waits in quarantine,
  and `satellites health` shows its last run in one line. `satellites
  auto-cleanup` runs one round by hand: in watch mode, unless you add
  `--apply`. `satellites auto-cleanup --check` shows where a round looks,
  each folder of your settings that it does not look at, and whether act
  mode deletes there.
- **No heavy job starts on a nearly full disk.** `heavy-slot` waits while
  less than `HEAVY_MIN_FREE_GB` is free: 10 GB by default, and `0` switches
  the line off. Its message names the free space and that setting. It holds
  no slot meanwhile. `satellites status` and `heavy-slot --status` show the
  free space against that line.
- **The report offers build folders that hold only downloaded packages and
  logs.** A build folder with nothing but Xcode's `SourcePackages` and
  `Logs` was kept as "not Xcode DerivedData". In a folder that you opted
  into, the report now offers it like any idle build folder, with the same
  checks (in use, edits in package checkouts), as long as it holds nothing
  next to them that Xcode did not write. The automatic cleanup leaves such
  a folder to the report.
- **The report offers old Instruments recordings.** List the folder where
  you keep them in `CLEANUP_TRACE_ROOTS` (none by default). The report then
  offers each recording there (a `.trace` document, also one that you saved
  in the Instruments app, and a raw `instruments*.ktrace` file that starts
  as a kernel trace file does) once nothing in it has changed for 7 days
  (`CLEANUP_TRACE_IDLE_DAYS`). The temp folders stay untouched unless you
  list one. The automatic cleanup takes no recording.
- The install check in CI also installs the automatic cleanup in watch mode
  on a real Mac, checks that it loads, and removes it again.

### Changed

- **Idle means unchanged, by two dates.** The cleanup report, `cleanup
  delete` and `job-sim delete` now count the newer of a file's content date
  and the date of its entry. A folder that was moved, copied or unpacked
  today is new, however old its files are.
- **In use is told by the file, not by the spelling of its path.** An open
  file, a working folder and a path on a command line (also a relative one,
  or a symlink) keep every folder above them, whatever the letter case, the
  form of an accented letter, or `/System/Volumes/Data` in front of the
  path is. A path that is not there yet, such as a file that a job will
  write, keeps the deepest folder above it that is there. An item with a
  control character in its path counts as in use.
- **More counts as work of yours.** A build folder that holds a `.hg`, `.jj`
  or `.svn` folder is only reported, like one that holds a `.git`.
- **Nothing inside a protected simulator is offered.** The report refuses a
  folder that you list inside the device folder of a protected simulator,
  and keeps a folder that holds one. The device folder counts by where it
  really is, also behind a symlink.
- **The active-work gate knows more work by default:** `swift-build`,
  `swift-frontend`, `clang` and `xctrace`, next to `xcodebuild` and the
  test runners. `ACTIVE_WORK_PROCESSES` sets another list.
- **`job-sim delete` and `cleanup delete` exit 20, not 1, when a check
  cannot run** (simctl, lsof or ps fails): nothing was deleted, and nothing
  is known about the item. A refusal is still exit 1.
- A relative path in `CLEANUP_DERIVED_ROOTS` or `DERIVED_DATA_ROOT` now
  stops `satellites cleanup` before it looks at anything (exit 64).

## [0.1.1] - 2026-12-12

Still an **alpha**: read the [known limits](https://github.com/joshuanewton/satellites/blob/main/docs/15-known-limits.md)
first. After you update:

1. Run `satellites status`. It now stops on a config line that 0.1.0
   ignored, and names the line.
2. Delete `memguard.err` and `load-logger.err` in `~/Library/Logs/satellites`
   if 0.1.0 started them: only an error log that 0.1.1 starts is kept under
   1 MB.
3. Run `satellites setup` again, which reloads the LaunchAgents.

### Added

- A reference page for install, commands and settings
  ([docs/14](https://github.com/joshuanewton/satellites/blob/main/docs/14-install-and-commands.md)), and one page for the
  known limits ([docs/15](https://github.com/joshuanewton/satellites/blob/main/docs/15-known-limits.md)).
- An install check in CI. For every pull request and every push to `main`,
  it installs Satellites from a clone on a clean GitHub Mac, and runs
  `setup`, `undo --apply` and the build lock with the real `launchctl` and
  `xcodebuild`.

### Changed

- **A typo in the config stops the command instead of switching a rule off.**
  A line that names no setting (`PROTECTED_SIM`, say), a setting that stands
  on two lines (in 0.1.0 the first line won without a word), or text after a
  closing quote stops every command that reads the config, and the message
  names the line. Two `PROTECTED_SIMS` lines still add up. `capped-run` and
  `fast-test-plan` do not read the config. A relative `SIMSLIM_BIN` or
  `MEMGUARD_ALERT_CMD` stops the command that uses it.
- **A setting without a value keeps its default, and a yes/no setting takes
  `true` and `yes`.** `JOB_SIM_RUNTIME=` no longer fails, and
  `JOB_SIM_SLIM=true` slims. A yes/no setting takes `1` or `0`, `true` or
  `false`, `yes` or `no`; any other value stops the command.
- **`satellites health` and the heavy-job queue count the kernel's warning,
  and show swap.** The memory pressure level "warning" is a reason to wait:
  `satellites health` says `WAIT`, and the queue opens no slot above its
  floor. Swap in use is shown, but does not count: macOS keeps it long after
  the pressure has passed.
- **A build lock whose folder or `python3` is missing no longer stops your
  builds.** `xcodebuild` then runs without the lock and prints one warning.
  A config error still stops every `xcodebuild` call (exit 64), even
  `xcodebuild -version`, until you fix the line that the message names.
- **The cap on parallel test workers follows RAM:** 1 below 32 GB, else 2.
  `TEST_WORKERS_MAX` still overrides it, and `test-change` uses the same
  number.
- **`satellites cleanup` gives a delete command for a build folder with Swift
  package checkouts**, which most apps have, when every checkout is exactly
  as git made it: no changed, new or ignored file, no commit that is on no
  remote branch and no tag, no stash, and no file that git was told not to
  look at.
- **The fast test plan is marked experimental.** It can wrongly skip a logic
  test class, so run your full suite before you merge.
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
  before the first signal of a stop, `job-sim delete` looks at the simulator
  again right before it deletes it, and `test-change` reads `PROTECTED_SIMS`
  again before the build and before every test run, and again when one of
  them gets its build slot after a wait. What changed since the first look
  is left alone.
- **memguard stops a runaway process with its whole process group**, so its
  child processes no longer run on. It now protects Ghostty, WezTerm and
  Alacritty, whose process names it had wrong, and reads protected names in
  any letter case. Before it stops a whole job, it checks again that the Mac
  is under pressure.
- **`memguard --check` fails when the log or its folder cannot be written**,
  so setup does not install a guard that would leave nothing to read. A
  guard that runs says so once in its error output.
- **Jobs that you start with `nohup` keep running when their terminal
  closes.** `capped-run`, `job-sim` and `test-change` stopped them.
- **`capped-run` keeps its limits when it cannot read its records of the
  job:** it then counts and stops every process that its command started and
  that still has a parent in the job.
- **The time limits of `test-change` start when its build has a build
  slot.** A wait for the slot no longer ends as "build failed". The limits
  of `capped-run` and `job-sim` still count such a wait.
- **heavy-slot ends at once when it cannot write its lock folder** (exit
  73). It waited for 6 hours, and called the wait normal.
- **`satellites health` says `UNKNOWN` when it cannot read the kernel's
  memory pressure level.** It could say `OK`.
- **Setup works over SSH.** With nobody logged in at the screen, it puts the
  LaunchAgents in place, and they load at the next login; setup and
  `satellites status` say so.
- **Setup is stricter.** `--time-machine` keeps a folder in the backup when
  it lies inside a git checkout or holds a git repository at any depth, and
  excludes nothing at all when its check cannot read a folder. `--protect`
  refuses a simulator whose runtime is not available, and two setups that
  protect simulators at once no longer lose one list. `--no-agents` with
  `--agents` or a memguard mode, or an empty list for `--protect` or
  `--agents`, stops setup (exit 64). `satellites status` shows the mode that
  memguard really runs in.
- **Undo is stricter.** `satellites undo --apply --dry-run` is refused; in
  0.1.0 it applied. Undo keeps a LaunchAgent's file while `launchctl` still
  lists its job or cannot say, keeps a `.satellites-root` file that you
  changed, and never removes a Time Machine exclusion of your own. A shell
  start file that setup made, and that holds only the `PATH` block, is
  removed; if you added a line inside the block, a copy is kept first.
- **`satellites cleanup` works on a Mac that has never run parallel tests.**
  It no longer offers a folder that has only the name of an Xcode cache
  folder, and under Homebrew the commands that it prints still work after
  `brew upgrade`. For a record whose simulator is gone, `job-sim reap` says
  that the simulator is gone and prints the command that removes the
  record, as the cleanup report does.
- **Cleanup keeps more of your work.** It runs no command that a
  repository's own git settings name. `cleanup delete` counts a folder as in
  use when a process that started the command names it, as the report does.
  Of two listed folders that lie inside each other, only the one at the top
  gets a command. A test-change run folder is offered only in a build folder
  that you opted into, and Xcode's own DerivedData only when you list it,
  even when it is your `DERIVED_DATA_ROOT`. `cleanup delete --apply` works
  in an account that has no Trash yet: it makes one, for you only.
- **job-sim keeps its simulator, and says so, when `simctl` cannot list the
  simulators at the end of a run.** `job-sim delete` checks idle and in use
  once more right before it deletes. `job-sim run --slim` says once when
  simslim is not installed, and a relative `SIMSLIM_BIN` stops it before it
  makes a simulator.
- **The error logs of the LaunchAgents no longer grow without end.**
  `memguard.err` and `load-logger.err` move to `.1` at 1 MB, once a 0.1.1
  LaunchAgent has started them.
- **The build lock's cap on test workers holds for a worker count of `0` or
  a word too**, and `setup --build-lock` writes its `PATH` lines where zsh
  reads them when `ZDOTDIR` is set.
- **`fast-test-plan` reads a file-level variable as a window helper**, and no
  longer takes a local of the same name for one. A `private` or
  `fileprivate` helper counts only in its own file.
- **The install steps put the clone's `PATH` line in `~/.zshenv`**, so that
  agent shells find `satellites`; if yours is in `~/.zshrc`, move it. The
  first block of `SETUP.md` fails when Xcode, `simctl` or an iOS simulator
  runtime is missing, and step 8 runs the cleanup report only after a
  verdict of `satellites health` (exit code 0 to 4). The profiling recipe
  boots the simulator before it installs the app.
- **A contributor's own name and email address on a commit no longer fail
  the tests.**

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
