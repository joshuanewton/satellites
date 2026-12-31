# Changelog

All notable changes to this project are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/).

## [Unreleased]

A safer way to end jobs is planned for a later version.

## [0.5.0] - 2026-12-30

This version changes the automatic cleanup only: two new settings, both
off by default, and an eighth folder of build output. Without the
settings, a round differs from 0.4.0 by that folder, its output and the
fixes below. The settings are for agents that name their own build
folders, or use each one within a day. They have run only in tests with a
fake home folder; no round with them has run on a real Mac
([what is tested](https://github.com/joshuanewton/satellites/blob/main/docs/15-known-limits.md#what-is-tested-and-what-is-not)).

### Added

- **`KEEP_FREE_GB`: build output goes sooner while less than this is
  free.** The GB (2^30 bytes, as `df -g` counts them) that should stay free on the volume of
  your home folder. While less is free, build output goes after 24 idle
  hours just below the value, falling in proportion to 1 hour at the
  LOW-DISK line of `satellites health` (15% of the disk, at most 50 GB)
  and below it; at the value or above it, after 72. The folder that was
  idle longest goes first, until that much is free. To switch it off,
  remove it or leave it empty. It holds for the build folders that
  Satellites made and those in a listed folder, on that volume, in the
  place of the 6 hours of a nearly full disk; not in Xcode's DerivedData.
  - A file that you saved in one of the eight folders can go after 1 idle
    hour.
  - Where other things fill the disk, every round deletes all build output
    that was idle for the short time, and each build there starts from
    nothing
    ([pitfalls](https://github.com/joshuanewton/satellites/blob/main/docs/07-storage-cleanup.md#pitfalls)).
  - A value that is no number, not above the LOW-DISK line (so also `0`),
    or not below the size of the volume stops every round (exit 64).
- **`AUTO_CLEANUP_BUILD_ROOTS`: folders with build folders that Satellites
  did not make**, named by agents (`xcodebuild -derivedDataPath
  <folder>/<name>`). In each folder directly in a listed folder that holds
  Xcode's `info.plist`, a round deletes the same eight folders after 72
  idle hours (sooner with `KEEP_FREE_GB`), by the rules of Xcode's own
  DerivedData. To switch it off, remove it. It is the first setting that
  adds folders in which a round deletes. No build holds a lock there, a
  copy of a build folder there is cleaned too, and deeper folders are not
  looked at. A listed folder must pass the checks of the shared build
  folder; one that fails gets a `kept` line with the reason. A relative
  path stops every round (exit 64). `satellites cleanup` lists what is
  left there only when `CLEANUP_DERIVED_ROOTS` names the folder too.
- **No new opt-in.** An installed cleanup reads both settings at its next
  round; `satellites auto-cleanup` shows what that round would delete.
  `satellites status` shows them (`auto-cleanup build roots:`,
  `auto-cleanup keep-free:`), setup in `note` lines. Setup's first
  `opt-in` line, which `SETUP.md` quotes, names both and the eighth
  folder.

### Changed

- **Eight folders, not seven.** `SDKExplicitPrecompiledModules`, which
  Xcode 27 was seen to write into build folders named for a build, goes by
  the rules of the other seven; with `--xcode-caches` also in the folders
  of Xcode's DerivedData, not at its top. A file that you saved in it goes
  with it. Without the settings, this is the only change that deletes
  more.
- **Output.** Idle hours have one decimal (`idle 12.4 h`). `satellites
  auto-cleanup --check` ends with exit 1, not 64, for a log that cannot be
  written, and also for a lock of the rounds that cannot be taken. Status
  and the dry run of setup, which now reads the settings, say when a round
  stops at a setting, cannot write its log or cannot take its lock.
- **The install check expects a round that keeps.** `touch` dates the
  build output there years back, but cannot set back its ctime, so the
  round that launchd runs must keep it and delete nothing. A dry run that
  reads the ctime as the mtime, as the tests do, must name that build
  folder. The check waits for the round as long as the runner takes.

### Fixed

- **One round with `--apply` at a time.** A second one deletes nothing
  (exit 0), and moves no log aside. A lock that cannot be taken for
  another reason is one `failed` line, exit 1, and no delete.
- **A new copy is not idle.** The newer of mtime and ctime counts, so a
  copy by `cp -p` or `rsync -a` no longer looks old, and the dates are
  read again right before anything in a build folder is deleted.
- **Deletes on a nearly full disk stop once enough is free**, and go in
  the order of their idle time. Each reading of the free space ends them
  when it finds enough: the one of the `keep-free` line, and the one right
  before the first rename of a folder. So does a folder that was cleaned
  only in part.
- **A folder that cannot be put back waits for you.** A folder that a
  round moved aside and cannot put back under its own name is named
  `.satellites-kept-part-<16 hex digits>`; a `failed` line says where, and
  every later round names it in a `kept` line, with the command that
  moves it to the Trash. Before, the next round removed it.
- **The look at the processes misses less.** A relative path that starts
  with `-`, a path with any number of spaces, quotes or parentheses before
  an argument with `..`, and an empty or cut-off listing of `lsof` or `ps`
  (also one of `lsof` that ends within an entry) keep the folder.
- **New lines.** A file dated in the future keeps its build folder, a
  cache folder of Xcode or a test clone (`kept`); so does a
  `.satellites-build` file dated in the future. An unreadable
  `info.plist` in a listed folder, a failed lock
  that nobody holds, and free space that cannot be read give a line and
  exit 1.

## [0.4.0] - 2026-12-28

This version adds one report, `satellites hidden-space`, which only reads,
and one line in the report of `satellites health`. The other commands work
as in 0.3.0.

### Added

- **A report of disk space in three places outside your own folders.**
  On a Mac that builds and tests all day, the sizes of the folders can stay
  far below the space that is gone. `satellites hidden-space` first shows
  the disk that holds your home folder, as `df` counts it. Then it shows
  three readings, the largest first, each with its size and its share of
  that disk: the symbol cache of macOS (the file of `coresymbolicationd`,
  in a folder that only root can read), deleted files that processes of
  yours still have open, and the swap files. Under each reading, one line
  says what you can do by hand. It names six places that it did not
  look at, each with the command to look there by hand, where there is
  one. There are no warning levels: the report gives the numbers. The size
  of a deleted file is its length, as `lsof` gives it: the space on the
  disk can be smaller, or larger. `lsof` lists no files of a process in
  exit, so a deleted file that only such a process holds is not in the
  total: when `ps` shows processes of yours in exit, the report says how
  many there are. A reading whose tool fails, takes longer than
  `HIDDEN_SPACE_TOOL_SECS` (10 seconds), prints more than 32 MB, or prints
  something that the script does not know says `unknown`, with the reason,
  and is never a number. So do the deleted files where the report cannot
  show that it sees the other processes of the Mac, as it can be inside a
  sandbox. `--json` prints the same for an agent. The report only reads, as
  your user, and it does not run as root: it deletes nothing, empties no
  cache, and stops no process but a tool of its own. It has read the real
  tools on one Mac, with macOS 27.2.1
  ([what it shows](https://github.com/joshuanewton/satellites/blob/main/docs/16-hidden-disk-space.md),
  [known limits](https://github.com/joshuanewton/satellites/blob/main/docs/15-known-limits.md#limits-of-the-tools)).
- **The health report points to it when the disk is low.** Where the full
  report of `satellites health` says that the disk is low, it has one line
  that names `satellites hidden-space`. It runs nothing of that report,
  and `satellites health -q` prints what it printed before
  ([the report](https://github.com/joshuanewton/satellites/blob/main/docs/09-health-check-and-logging.md#how-it-works)).

## [0.3.0] - 2026-12-16

This version changes the storage cleanup only. `capped-run`, `job-sim`,
`test-change` and `memguard` run, end and stop jobs as in 0.2.0.

### Changed

- **The automatic cleanup deletes build output by its place, and never a
  build folder.** In 0.2.0 a round deleted a build folder that Satellites
  made whole, with everything in it: also a Swift package checkout that
  was edited in place, a linked worktree or a repository that someone put
  there, and the results of `test-change`. Now a round deletes seven
  folders in such a build folder, under exactly these names, and nothing
  else: `Build/Intermediates.noindex`, `Build/Products`, `Index.noindex`,
  `ModuleCache.noindex`, `SDKStatCaches.noindex`, `SymbolCache.noindex`
  and `CompilationCache.noindex`. The list is fixed: no setting adds to
  it. The build folder itself stays, with its `SourcePackages` (the
  packages that Xcode fetched), its `Logs`, its `test-change-runs`, every
  file at its top and every folder of another name. `satellites cleanup`
  lists what is left of an idle build folder, and offers it for the Trash
  while it holds no git data. How much
  space the seven folders hold has not been measured
  ([how it works](https://github.com/joshuanewton/satellites/blob/main/docs/07-storage-cleanup.md#keep-your-disk-from-filling-up),
  [known limits](https://github.com/joshuanewton/satellites/blob/main/docs/15-known-limits.md#limits-of-the-tools)).
- **It asks git nothing before a delete.** A round deletes first, and
  starts git only for the list of the checkouts, which comes last. No
  answer of git decides what a round deletes. The only git data that Xcode
  writes into a build folder
  is in `SourcePackages`, which no round reaches. For the seven folders a
  round looks at names: one goes only when no folder above it holds a
  `.git` (up to your home folder), and when nothing in it is named `.git`,
  no folder in it holds both `HEAD` and `objects`, no folder in it is
  named `*.xcarchive`, and nothing in it is named `.satellites-build` or
  `.satellites-root` (a build folder of Satellites inside it: no round
  deletes one whole). A build folder inside it that nobody marked, one
  that was named for a build, keeps it too: a round tells it by Xcode's
  `info.plist` (with a `WorkspacePath`; one that it does not examine,
  over 1 MB or folded too deep, counts as such), a `SourcePackages`
  folder, a `test-change-runs` folder or a `.satellites-run` file. A
  `.git` in `Build` keeps the folders next to `Build` as well. What it
  cannot read, it keeps. Else no part of
  that build folder goes, and a `kept` line says why. So a shared build
  folder inside a git checkout is not cleaned, and none is while your home
  folder itself holds a `.git`: setup, `satellites status` and `satellites
  build-folder` say so.
- **A part is renamed, looked at again, and only then removed.** A round
  takes the lock of the build folder, reads its dates, looks at each part
  and asks whether a process uses the folder. Then it renames each part to
  a hidden name inside its own build folder
  (`.satellites-deleting-part-<16 hex digits>`), looks at it once more
  under that name, and removes it; a finding puts every part back. Each
  look under that name reads the dates in the part once more: a file that
  was written into it meanwhile keeps it. A round that is told to end
  (`SIGTERM`, `SIGHUP`, Ctrl-C) puts the parts back first, all but one
  whose removal has begun. Right
  before each rename and each removal it asks once more whether every
  folder on the way is still the one that it opened, at its place (the
  shared build folder, the build folder in it, `Build`, the part), and
  whether a `.git` was made above the part or in it: a build folder that
  you moved into a checkout while the round looked keeps its parts. Before
  a removal it asks that a last time after its last look into the part,
  which reads every file of it: only the removal itself comes after that
  question. What a
  round that died left under such a name is finished only directly in a
  build folder. A folder that 0.2.0 left under
  `.satellites-deleting-<16 hex digits>` is named in a `kept` line, and
  never removed: delete it by hand, after a look. A round leaves no empty
  folder in the place of a build folder anymore, because the folder stays.
- **Xcode's own caches, the second opt-in, follow the same rule.** With
  `--xcode-caches` a round deletes the same seven folders in each folder
  of Xcode's DerivedData that holds Xcode's `info.plist`, and the four
  cache folders at the top of Xcode's DerivedData. In 0.2.0 it deleted
  every idle folder there whole. A folder without that `info.plist` is no
  longer looked at. Setup's two `opt-in` lines name the folders.
- **The report offers no folder that holds git data.** `satellites
  cleanup` gave a build folder with Swift package checkouts a delete
  command when git said that every checkout was as git made it. That
  check missed work: a commit that only the reflog still names, a rebase
  that waits with its autostash, the staged files of a linked worktree
  whose repository is a package checkout, the repository of a submodule.
  Now the report goes by the names that the automatic cleanup goes by,
  and asks git nothing: an entry named `.git`, at any depth, or a folder
  with both `HEAD` and `objects`, keeps a folder report-only. So does a
  folder in a folder of `SourcePackages` without git data: the sources of
  a package (a checkout without its `.git`, a package from a registry),
  which someone can have edited. So a build
  folder with the packages that Xcode fetched is only listed, with its
  size, and you delete it by hand, after a look. Nothing is offered in a
  root inside a git checkout either, and setup, `satellites build-folder`
  and `test-change` write no `.satellites-root` file into a shared build
  folder that they make inside one: setup's line for the folder says so,
  and the report names the checkout as its reason. And the report makes
  its look twice:
  once more after it listed the processes and measured a folder, right
  before the `would-delete` line, and `satellites cleanup delete` a third
  time right before the move to the Trash. Git data that arrived in a
  folder meanwhile, or a `.git` above it, keeps the folder where it is
  ([the checks](https://github.com/joshuanewton/satellites/blob/main/docs/07-storage-cleanup.md#how-it-works)).
- **The worktrees of the report get the look of the inventory.** For the
  repositories in `CLEANUP_REPOS`, `satellites cleanup` counted changed
  files and unpushed commits, and printed "0 changed, 0 unpushed commits"
  for a worktree whose work git status does not show: a file that git was
  told not to look at (skip-worktree, assume-unchanged), a new file in a
  repository that hides new files, a commit that only the reflog names, a
  rebase that waits with its autostash. It also read a file name outside
  ASCII wrong, so a worktree with a fresh edit in such a file counted as
  idle. Now each worktree gets the look that the automatic cleanup gives
  a checkout (below), with the same git: its line says `uncommitted` and
  `unpushed`, each yes, no or unknown, with the reason (a doubt is
  unknown, never a count of zero), and a worktree is old by the date of
  every file in it. A commit that a worktree was at does not count once
  a commit on a remote-tracking branch holds the same files, or makes the
  same change to the same files: after a squash merge on a remote that
  then deleted the branch, the answer is `no`, where 0.2.0 counted 0. The
  lines have a new form, and the report asks the
  git in `/usr/bin` (2.36 or newer), without your own git config.

### Added

- **An inventory of the checkouts of your agents (experimental).** A coding
  agent makes a linked git worktree for each of its threads, and nothing
  removes them. List a repository in `AUTO_CLEANUP_WORKTREE_REPOS` in the
  config file (none by default), and `satellites auto-cleanup` has one
  line for each of its checkouts: where it is, its branch, its size, its
  last activity, and whether it holds uncommitted files and unpushed
  commits. Each of those two answers is yes, no or unknown, and any doubt
  is unknown: a file that git skipped, a commit that git cannot read, a
  reflog that cannot be read, a rebase in progress. A line names the
  first three files that git ignores in a checkout. **No round removes a
  checkout**, the list holds no command that removes one, and no line of
  it says that a checkout can go: a person decides
  ([why](https://github.com/joshuanewton/satellites/blob/main/docs/15-known-limits.md#why-the-automatic-cleanup-removes-no-checkout)).
  A round makes no fetch, and asks git without your own git config and
  without the git variables of your shell. The installed cleanup writes
  the same list every hour, to
  `~/Library/Logs/satellites/auto-cleanup-checkouts.txt`, and removes it
  once no repository is listed anymore (a list that it cannot remove is a
  `failed` line); setup has a note about it, and `satellites status` shows
  the repositories and that file
  ([how it works](https://github.com/joshuanewton/satellites/blob/main/docs/07-storage-cleanup.md#see-what-the-checkouts-of-your-agents-hold)).

### Fixed

- **The command that a preview prints runs the same round.** The last
  line of `satellites auto-cleanup` left out a setting that is empty in
  your shell, though such a setting takes the place of the one in the
  config file, and printed a tab or a line break in a value as `?`. The
  printed command now holds every setting that the shell gave the round,
  and names such a value as `$'...'`, on one line. And zsh, the default
  shell of macOS, read some values of that command in another way than
  bash: `=word` at the start of a value, or after a colon in it, as the
  path of the command `word`. With a shared build folder of such a name,
  the pasted command cleaned another folder than the preview showed. Every
  value that holds more than letters, digits and `_ . / -` now stands in
  single quotes.
- **An `info.plist` that is cut off in the middle stops nothing.** Such a
  file in one folder of Xcode's DerivedData ended that part of a round
  with a line that starts with `failed`, every hour, and ended the report
  of `satellites cleanup` with an error. The folder is now one without
  Xcode's `info.plist`: not looked at by a round, and for the report a
  build folder only while it holds `Build/Intermediates.noindex`; without
  that the report keeps it.
- **git is asked without your own ignore and attributes files.** The
  cleanups asked git without your git config, but git still read
  `~/.config/git/ignore` and `~/.config/git/attributes` (or the ones in
  the folder that `XDG_CONFIG_HOME` names). A new file that only your own
  ignore file hides now counts as a new file: in the worktrees that the
  report lists, and in the checkouts that the automatic cleanup lists.
- **The report gives no advice to prune.** For a worktree whose folder is
  gone, `satellites cleanup` suggested `git worktree prune`, which drops
  the record of every such worktree of a repository at once, with the
  commit that each one was at. It now says to look at that record by hand.
- **A process that names a folder with `~/` counts as a user of it.** The
  cleanups read a command line such as `sh -c 'cd ~/folder && ...'` as a
  shell does, from the home folder. Such a folder is in use: for the
  report, for `satellites cleanup delete`, for `satellites job-sim delete`
  and for the automatic cleanup.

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

[Unreleased]: https://github.com/joshuanewton/satellites/compare/v0.5.0...HEAD
[0.5.0]: https://github.com/joshuanewton/satellites/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/joshuanewton/satellites/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/joshuanewton/satellites/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/joshuanewton/satellites/compare/v0.1.1...v0.2.0
[0.1.1]: https://github.com/joshuanewton/satellites/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/joshuanewton/satellites/releases/tag/v0.1.0
