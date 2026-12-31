# Install and commands

This page is the reference for install, update, setup, the scripts, the
settings and undo. The [README](../README.md) has the short version, and an
agent that sets up Satellites follows [SETUP.md](../SETUP.md) instead.

## What you need

- Xcode 16 or later, with an iOS simulator runtime. On a new or headless Mac,
  [a few commands](../SETUP.md#step-1-check-that-the-mac-is-ready-read-only)
  get Xcode ready.
- Python 3.9 or later (`/usr/bin/python3` from Xcode's command line tools; the
  slots and the build lock use its `fcntl` module), and the stock `/bin/bash`
  and `zsh`.
- Optional: [simslim](https://github.com/MobAI-App/simslim), for slim
  simulators (`brew install mobai-app/tap/simslim`). Everything else works
  without it.

The tests run on GitHub's `macos-15` and `macos-latest` runners, and on no
other version of macOS
([what is tested](15-known-limits.md#what-is-tested-and-what-is-not)).

## Install the latest release with Homebrew

```sh
brew install joshuanewton/tap/satellites
brew install mobai-app/tap/simslim          # optional: slim simulators
satellites setup --protect <UDID>
```

Homebrew installs the latest release, and a clone follows `main`. The formula
is in the tap `joshuanewton/homebrew-tap`
([how a release updates it](../packaging/homebrew/README.md)). To update, run
`brew upgrade satellites` and then `satellites setup` again, which reloads
the LaunchAgents. They keep their modes.

## Follow `main` from a clone

```sh
git clone https://github.com/joshuanewton/satellites.git ~/satellites
~/satellites/bin/satellites status              # read-only: what is there
~/satellites/bin/satellites setup --dry-run     # every step setup would take
~/satellites/bin/satellites setup --protect <UDID>   # your own simulator; LaunchAgents in observe mode
```

`<UDID>` is from `xcrun simctl list devices`. Give several, separated by
commas. To protect every simulator that exists now, run
`~/satellites/bin/satellites setup --protect-existing` (it lists them; add
`--apply` to save the list). It leaves out the simulators that job-sim made
and the ones whose runtime is not available. It only saves the list in the
config: run `satellites setup` after it for the build folder and the
LaunchAgents.

The LaunchAgents run the scripts from this folder. Keep it where it is, and
not in Documents, Desktop, Downloads or a cloud folder: macOS keeps background
jobs out of those. To call `satellites` by its name, add this line to
`~/.zshenv`, which zsh reads for every shell, including `zsh -c` and the
shells that agents start. If you set `ZDOTDIR`, add it to `$ZDOTDIR/.zshenv`
as well: a zsh that starts with `ZDOTDIR` set reads that file, and not
`~/.zshenv`. For bash, add it to `~/.bash_profile`, which login shells read
(`bash -lc`); a plain `bash -c` reads no start file, so use the full path
there:

```sh
export PATH="$HOME/satellites/bin:$PATH"
```

Commands that `satellites` runs find `satellites` by themselves, so
`~/satellites/bin/satellites capped-run -- satellites test-change ...` works
without that line. To update, run `git -C ~/satellites pull` and then
`satellites setup` again.

## Choose what setup installs

- `--protect <UDID>[,<UDID>...]`: add your own simulators to `PROTECTED_SIMS`.
- `--protect-existing [--apply]`: list every simulator; with `--apply`,
  save the listed ones as protected in the config. It does nothing else: no
  build folder, no LaunchAgents.
- `--build-lock`: the `xcodebuild` lock in `~/.local/share/satellites/bin`,
  first in `PATH` through a marked block in `~/.zshenv`, `~/.zprofile` and
  `~/.zshrc` ([Builds share the CPU](04-build-lock.md)).
- `--time-machine`: exclude build output from backups
  ([Keep backups small](08-spotlight-and-time-machine.md#keep-backups-small)).
- `--agents memguard,load-logger` or `--no-agents`: which LaunchAgents to
  install.
- `--apply-memguard` / `--observe-memguard`: switch memguard on, or back to
  observe mode.
- `--auto-cleanup`: the automatic cleanup, a third LaunchAgent, which setup
  installs only when you ask for it. Every hour it deletes, for good, the
  build output in the build folders that Satellites made (eight folders by
  name; never the build folder itself), and leftover job simulators; setup
  prints what you opt in to
  ([Keep your disk from filling up](07-storage-cleanup.md#keep-your-disk-from-filling-up)).
  Two settings of the config file change where and when a round deletes,
  with no option of setup: `AUTO_CLEANUP_BUILD_ROOTS` lists folders with
  build folders that Satellites did not make, and `KEEP_FREE_GB` is the
  free space below which build output goes sooner. The installed cleanup
  reads them at its next round. Setup says what they name in a line that
  starts with `note`; `satellites status` in lines that start with
  `auto-cleanup build roots:` and `auto-cleanup keep-free:`, and names each
  listed folder in which nothing is cleaned in a line that starts with
  `auto-cleanup root:`.
  It deletes first, and starts no git before its last delete; it never
  deletes the packages that Xcode fetched. It removes no checkout of your
  agents, and has no option
  for that: it lists them, with what each one holds, for the repositories
  that you name in `AUTO_CLEANUP_WORKTREE_REPOS` in the config file
  ([See what the checkouts of your agents hold](07-storage-cleanup.md#see-what-the-checkouts-of-your-agents-hold)).
  `--no-auto-cleanup` stops that one job and removes its LaunchAgent again,
  and does nothing else: give it no other option.
- `--xcode-caches` / `--no-xcode-caches`: a second opt-in for the automatic
  cleanup: also delete the build output in the idle folders of Xcode's
  DerivedData, the cache folders at its top, and shut-down test clones; or
  take that back.
- `--dry-run`: show every step, change nothing.

## What setup changes, and what it keeps

- A re-run keeps each LaunchAgent's mode and prints every mode change.
- setup never overwrites a file that it did not make. It also never
  overwrites an earlier backup: each copy gets a new name.
- It stops only a LaunchAgent label that it installed
  ([with one limit](15-known-limits.md#limits-of-the-tools)).
- Undo removes the whole marked `PATH` block, with any line that you added
  inside it; a copy of the old file stays next to it. A start file that setup
  made, and that holds nothing outside the block, is removed instead: without
  a copy while it is exactly what setup wrote, with a copy if you added a line
  inside the block.
- It changes the mode only of folders that it made.
- `--time-machine` excludes only a folder that its safety check finds safe
  ([which ones](08-spotlight-and-time-machine.md#keep-backups-small)).

## Queue builds and limit test runs

```sh
# A job that builds and tests: a slot, then its own (slim) simulator in $SIM_UDID.
satellites heavy-slot -- satellites job-sim run "$JOB_ID" --slim -- ./agent-job.sh

# Any test run that an agent starts: a time limit and a memory limit.
satellites capped-run --time 3600 --mem 12G -- xcodebuild test-without-building -scheme MyApp ...

# The check for each change: one build, the fast plan, the hosted classes you name.
satellites test-change --sim "$SIM_UDID" --scheme MyApp SettingsHostedTests

# Any other build: in the build folder of this checkout, which Satellites can clean up later.
xcodebuild build -scheme MyApp -derivedDataPath "$(satellites build-folder)"
```

None of these commands needs `satellites setup`. The limits in them are
examples: without `--time` and `--mem`, `capped-run` uses 1 hour and half of
RAM. At a limit, every process of the run gets TERM, then KILL, and the exit
code is 124 (time) or 125 (memory). A time limit counts a wait for a slot
inside it, so set it above your longest wait.

Wrappers inside each other (`job-sim` around `capped-run`) form one job. The
outer one stops the inner one's processes too, and gives it a shorter grace.
An outer `capped-run` also counts the inner one's memory; `job-sim` has a time
limit and no memory limit. What the limits do not cover is in the
[known limits](15-known-limits.md#limits-of-the-tools).

## What each script may delete or stop

| Script | What it does | Deletes or stops things? |
|---|---|---|
| [setup](../scripts/setup) | `satellites setup`, `status`, `undo` | setup adds files and records them; undo removes those (`--apply` only) |
| [simslim-guard](../scripts/simslim-guard) | lets only safe simslim commands through; slims only simulators that job-sim created | no |
| [job-sim](../scripts/job-sim) | a disposable simulator per job, recorded, deleted after the job; `reap` lists what a killed job left | its own simulator at the end of its own run; `delete` is a dry run without `--apply`, and refuses a simulator that is not shut down, not idle or in use; `reap` only reports |
| [heavy-slot](../scripts/heavy-slot) | runs a heavy job in a slot that opens by load and memory; no job starts on a nearly full disk | no |
| [xcodebuild-lock](../scripts/xcodebuild-lock) | build slots for your user account; caps test workers (experimental) | no |
| [memguard](../scripts/memguard) | stops runaway job work that a Satellites wrapper started | only with `--apply`; observes by default |
| [capped-run](../scripts/capped-run) | time and memory limit for one command and the registered process groups of its job | its own job's process groups |
| [health-check](../scripts/health-check) | read-only report with an OK / WAIT / STOP / UNKNOWN / LOW-DISK verdict | no |
| [hidden-space](../scripts/hidden-space) | read-only report of disk space in three places that a listing of your own folders does not show: the disk as `df` counts it, then the symbol cache of macOS, deleted files that processes of yours still have open, and the swap files, the largest first, each with its share of the disk, and a list of six places that it did not look at; `--json` for agents ([See three places where disk space hides](16-hidden-disk-space.md)) | no: it deletes nothing and empties no cache; the one kind of process that it ever stops is a tool that it started itself: one that passed its time limit or printed more than 32 MB, and, when a signal ends the report, every one that still runs |
| [load-logger](../scripts/load-logger) | logs what runs when the Mac is busy | no |
| [active-work-gate](../scripts/active-work-gate) | says if builds or tests run right now | no |
| [auto-cleanup](../scripts/auto-cleanup) | the automatic cleanup (experimental): one round deletes eight folders of build output, by their names, in the build folders that Satellites made and that were idle 72 hours (6 on a nearly full disk), and simulators that a job left behind; in the folders of `AUTO_CLEANUP_BUILD_ROOTS` also those eight folders in each build folder with Xcode's `info.plist`; while less than `KEEP_FREE_GB` is free, after 1 to 24 idle hours, the folder that was idle longest first; with `--xcode-caches` also those folders in the folders of Xcode's DerivedData, the cache folders at its top, and shut-down test clones; for the repositories of `AUTO_CLEANUP_WORKTREE_REPOS` it lists the linked worktrees with what each one holds (experimental, an inventory, without a verdict and without a command); a LaunchAgent only when you opt in | only with `--apply`, and then for good; never a build folder itself, and nothing in it but those eight folders; without `--xcode-caches` and a listed folder nothing in a folder without its own `.satellites-build` file; in no case in a folder that a build of Satellites holds locked, in which a process has a file open, or that lies inside a git checkout, and no part of a build folder whose build output holds git data, an Xcode archive or another build folder; never a linked worktree; it starts no git before its last delete (the list of the checkouts comes last); without `--apply` it prints what it would delete |
| [build-folder](../scripts/build-folder) | prints the build folder of a checkout for `-derivedDataPath`, makes it, marks it as made by Satellites while it is empty, and says when the automatic cleanup will not clean it | no |
| [dev-cleanup](../scripts/dev-cleanup) | lists idle build output, finished test runs, Instruments recordings in the folders that you list, and job simulators that Satellites made, each with the command to delete it by hand; reports the rest, also every folder that holds git data (a build folder with fetched Swift packages) or that lies inside a git checkout, and the old worktrees of the repositories that you list, each with whether it holds uncommitted files and unpushed commits (yes, no or unknown); `--json` for agents | the report: no, never; `delete <path> --apply`: one listed folder or recording, checked again, moved to the Trash |
| [fast-test-plan](../scripts/fast-test-plan) | generates and checks the fast test plan (experimental) | rewrites only a fast plan that it made |
| [test-change](../scripts/test-change) | the test check for each change (experimental) | no; it prints the size of old results |

Run each one through the `satellites` command, as `satellites <script> ...`.
`satellites health` runs health-check, and `satellites cleanup` runs
dev-cleanup. Each command prints its usage when `--help` or `-h` is its first
argument, and changes nothing; a usage error exits 64.

## Change a limit or a path

Settings come from environment variables, or from
`~/.config/satellites/config` (see [config.example](../scripts/config.example)).
These commands read that file: `setup`, `status`, `health`, `cleanup`,
`auto-cleanup`, `hidden-space`, `build-folder`, `heavy-slot`, `job-sim`,
`simslim-guard`, `test-change`, `xcodebuild-lock`, `memguard`, `load-logger`
and `active-work-gate`. `undo`,
`capped-run` and `fast-test-plan` do not: `capped-run` takes only options,
and `fast-test-plan` reads `fast-test-plan.json` in your repo.

An environment variable wins, except for `PROTECTED_SIMS`: both lists count.
`PROTECTED_SIMS` takes whole UDIDs, with commas or spaces between them, on one
line. A line that is not `KEY=value`, a key that is not a setting, or a key
that stands on two lines stops every command that reads the file (exit 64,
with the line numbers; the gate answers UNCERTAIN), so a typo never switches a
rule off and no line wins over another without a word. Only `PROTECTED_SIMS`
may stand on two lines: both lists count. A setting without a value (`KEY=`)
keeps its default. A yes/no setting (`JOB_SIM_SLIM`, `BUILD_LOCK`,
`ACTIVE_WORK_BLOCK_ON_BOOTED`) takes `1` or `0`, `true` or `false`, `yes` or
`no`; any other value stops the command, like any bad setting. A relative path
for one of Satellites' own files or folders stops the commands that use it; a
path may start with `~/`. Each command's `--help` describes the settings that
it reads. Sizes in GB are binary everywhere (1 GB is 1,073,741,824 bytes).

The defaults of the limits follow the Mac: RAM, cores and disk size
([Size your Mac](13-sizing-the-mac.md) has the rules).

## Remove what setup installed

```sh
satellites undo            # a dry run: what it would remove
satellites undo --apply    # LaunchAgents, build lock, PATH blocks, Time Machine exclusions
brew uninstall satellites  # a Homebrew install
```

`undo --apply` removes only the files that setup recorded, one by one, and
only if they are unchanged. Then it removes, with `rmdir`, the empty folders
that setup made. It never deletes a folder that still holds something, and
never your home folder or the config file's folder. It keeps your config,
logs, state and build folders.

To remove a clone, first look for files of your own in it, then move it to
the Trash (in the Finder, or with `mv`):

```sh
git -C ~/satellites status --short --ignored   # anything listed here is yours
mv ~/satellites ~/.Trash/
```
