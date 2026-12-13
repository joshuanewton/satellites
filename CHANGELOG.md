# Changelog

All notable changes to this project are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.2.0] - 2026-12-13

Still an **alpha**. The new automatic cleanup is **experimental** and off
until you opt in: read its
[known limits](https://github.com/joshuanewton/satellites/blob/main/docs/15-known-limits.md)
first.

### Added

- **Your disk can stay clear by itself.** `satellites setup --auto-cleanup`
  installs an automatic cleanup that runs every hour. It deletes, for good,
  build folders that Satellites itself made, when nothing in them changed
  for 72 hours (6 when the disk is nearly full), and simulators that
  `job-sim` left behind. It is **experimental**: its tests use a fake home
  folder and stub commands, the install check lets launchd run one round of
  it, and it has had no long run on a real Mac yet. It is off until you opt
  in, setup says in one line what you opt in to (with it, setup adopts a
  `~/.derived` that was there before), and `satellites setup
  --no-auto-cleanup` switches it off again: it stops the job first, also
  when its file was changed by hand, does nothing else, and says that the
  cleanup is off only when no job of it is loaded and no LaunchAgent file
  of it is left. If the config file is gone, setup stops the cleanup, and
  only a new opt-in brings it back; while a job of the cleanup is loaded
  that setup has no record of, setup makes no new config file, and says how
  to stop that job. The opt-in holds for one config file, which names your
  protected simulators: a setup with another one leaves the cleanup as it is
  ([how it works](https://github.com/joshuanewton/satellites/blob/main/docs/07-storage-cleanup.md#keep-your-disk-from-filling-up)).
- **It deletes by origin, not by the look of a folder.** Satellites puts a
  `.satellites-build` file into a build folder that it gets while the folder
  is empty: in `test-change` and in the new `satellites build-folder`. The
  file names its folder, so a copy of it proves nothing. Without the second
  opt-in no other folder is deleted. While a build of Satellites runs in a
  folder, it is locked, and the cleanup keeps it. It also keeps a folder in
  which a process has a file open, or that a command line names, however
  the path of the shared build folder is written, and a folder whose name
  `lsof` prints in another form (a backslash, a tab). Where it deleted a
  folder, it leaves an empty one with a new mark and the mode of that
  folder, so a build that kept the path still gets a folder that is
  cleaned. On a nearly full disk, the folders that were idle 6 hours go
  last, after everything else that a round deletes.
- **`satellites build-folder` prints the build folder of a checkout,** for
  `xcodebuild -derivedDataPath "$(satellites build-folder)"`. Tell your
  agents to use it: a build folder that they name themselves is not cleaned
  automatically. When the folder that it prints will not be cleaned, it
  says why in one line. It answers for the LaunchAgent that is installed,
  which reads the config file and not your shell, and for the job that
  launchd has loaded. Xcode's DerivedData, or a folder in it, is never a
  shared build folder: setup, status, build-folder and the preview say so
  in one line.
- **Xcode's own caches are a second opt-in.** `satellites setup
  --xcode-caches` adds the idle folders in Xcode's DerivedData (not one with
  an open file), as "Delete Derived Data" does, and every shut-down
  simulator in Xcode's testing set that has the name of a test clone
  ("Clone 1 of ..."); `--no-xcode-caches` takes it back.
- **You can see what it does.** `satellites auto-cleanup` shows what the
  next round of the loaded job would delete and deletes nothing. Its last
  line prints the command that deletes what it showed: `satellites
  auto-cleanup --apply` runs that same round, with the LaunchAgent's config
  file and option. A protection only adds: `PROTECTED_SIMS` of your shell
  counts in that round too, and a shell that names another config file or
  state folder gets no round that deletes, and no command for one: the
  preview's last line says why instead. Its log has a line for each
  deleted item and for each part that failed (also a folder that it could
  not open or read), and a round with a failed part ends with exit 1.
  `satellites status` shows the last line of that log, names the file that
  holds the reasons, and says when nothing will be cleaned in your shared
  build folder.
- **No heavy job starts on a nearly full disk.** `heavy-slot` waits, as it
  waits for memory, while less than `HEAVY_MIN_FREE_GB` is free (by default
  the STOP line of `satellites health`), and its message says disk. It holds
  no slot meanwhile. `satellites status` and `heavy-slot --status` show the
  free space against that line.
- **Build folders that hold only downloaded packages and logs are cleaned
  too.** A build folder with nothing but Xcode's `SourcePackages` and `Logs`
  was kept as "not Xcode DerivedData". In a folder that you opted into, the
  report now treats it like any idle build folder, with the same checks (in
  use, edits in package checkouts).
- **Old Instruments recordings can go too.** List the folder where you keep
  them in `CLEANUP_TRACE_ROOTS` (none by default). The report then offers
  each recording that `xctrace` wrote there (a `.trace` document, a raw
  `instruments*.ktrace` file) once it is idle 7 days
  (`CLEANUP_TRACE_IDLE_DAYS`). The temp folders stay untouched unless you
  list one.
- The install check in CI also installs the automatic cleanup on a real
  Mac and lets launchd run one round of it. That round must delete one aged
  build folder, keep the folder next to it, and end without a failure.

### Changed

- **`job-sim delete` tells "could not" from "must not".** It exits 70, not
  1, when a check could not be made (simctl's list, the simulator's folder,
  the processes of its job, the in-use check, the protected simulators) or
  the delete failed. Exit 1 is a refusal. It reads and removes its records
  in their folder, and through no symlink: not one in the place of that
  folder, and not one on the way to it from your home folder.
- **A checkout has one build folder, with a visible name.** Its name comes
  from the checkout's real path: a checkout that you reach through a symlink
  no longer gets a second folder, and a name that starts with a dot gets `_`
  in front. In such a checkout the next build starts from zero once.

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

[Unreleased]: https://github.com/joshuanewton/satellites/compare/v0.2.0...HEAD
[0.2.0]: https://github.com/joshuanewton/satellites/compare/v0.1.1...v0.2.0
[0.1.1]: https://github.com/joshuanewton/satellites/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/joshuanewton/satellites/releases/tag/v0.1.0
