# Install Satellites, and look up its commands and settings

This page is the reference for install, update, setup, the scripts, the
settings and undo. The [README](../README.md) has the short version, and an
agent that sets up Satellites follows [SETUP.md](../SETUP.md) instead.

## What you need

- Xcode 16 or later, with an iOS simulator runtime. On a new or headless Mac,
  [three commands](../SETUP.md#step-1-look-at-the-mac-read-only) get Xcode
  ready.
- Python 3.9 or later (`/usr/bin/python3` from Xcode's command line tools; the
  slots and the build lock use its `fcntl` module), and the stock `/bin/bash`
  and `zsh`.
- Optional: [simslim](https://github.com/MobAI-App/simslim), for slim
  simulators (`brew install mobai-app/tap/simslim`). Everything else works
  without it.

macOS 15 and GitHub's newest macOS runner are tested, and older versions are
not ([what is tested](15-known-limits.md#what-is-tested-and-what-is-not)).

## Install with Homebrew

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

## Install from a clone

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
and the ones whose runtime is not available.

The LaunchAgents run the scripts from this folder. Keep it where it is, and
not in Documents, Desktop, Downloads or a cloud folder: macOS keeps background
jobs out of those. To call `satellites` by its name, add this line to
`~/.zshenv`, which zsh reads for every shell, including `zsh -c` and the
shells that agents start. For bash, add it to `~/.bash_profile`:

```sh
export PATH="$HOME/satellites/bin:$PATH"
```

Commands that `satellites` runs find `satellites` by themselves, so
`~/satellites/bin/satellites capped-run -- satellites test-change ...` works
without that line. To update, run `git -C ~/satellites pull` and then
`satellites setup` again.

## What each `setup` option does

- `--protect <UDID>[,<UDID>...]`: add your own simulators to `PROTECTED_SIMS`.
- `--protect-existing [--apply]`: list every simulator; with `--apply`,
  protect the listed ones.
- `--build-lock`: the `xcodebuild` lock in `~/.local/share/satellites/bin`,
  first in `PATH` through a marked block in `~/.zshenv`, `~/.zprofile` and
  `~/.zshrc` ([Stop builds competing for the CPU](04-build-lock.md)).
- `--time-machine`: exclude build output from backups
  ([Keep backups small](08-spotlight-and-time-machine.md#keep-backups-small)).
- `--agents memguard,load-logger` or `--no-agents`: which LaunchAgents to
  install.
- `--apply-memguard` / `--observe-memguard`: switch memguard on, or back to
  observe mode.
- `--dry-run`: show every step, change nothing.

## What setup changes, and what it keeps

- A re-run keeps each LaunchAgent's mode and prints every mode change.
- setup never overwrites a file that it did not make. It also never
  overwrites an earlier backup: each copy gets a new name.
- It stops only a LaunchAgent label that it installed
  ([with one limit](15-known-limits.md#limits-of-the-tools)).
- Undo removes the whole marked `PATH` block, with any line that you added
  inside it; a copy of the old file stays next to it. A start file that setup
  made, and that holds only the block, is removed instead, without a copy.
- It changes the mode only of folders that it made.
- `--time-machine` excludes only a folder that its safety check finds safe
  ([which ones](08-spotlight-and-time-machine.md#keep-backups-small)).

## Wrap the heavy work

```sh
# A job that builds and tests: a slot, then its own (slim) simulator in $SIM_UDID.
satellites heavy-slot -- satellites job-sim run "$JOB_ID" --slim -- ./agent-job.sh

# Any test run that an agent starts: a time limit and a memory limit.
satellites capped-run --time 3600 --mem 12G -- xcodebuild test-without-building -scheme MyApp ...

# The check for each change: one build, the fast plan, the hosted classes you name.
satellites test-change --sim "$SIM_UDID" --scheme MyApp SettingsHostedTests
```

None of these commands needs `satellites setup`. The limits in them are
examples: without `--time` and `--mem`, `capped-run` uses 1 hour and half of
RAM. At a limit, every process of the run gets TERM, then KILL, and the exit
code is 124 (time) or 125 (memory).

Wrappers inside each other (`job-sim` around `capped-run`) form one job: the
outer one counts the inner one's memory, stops its processes too, and gives it
a shorter grace. What the limits do not cover is in the
[known limits](15-known-limits.md#limits-of-the-tools).

## What each script may delete or stop

| Script | What it does | Deletes or stops things? |
|---|---|---|
| [setup](../scripts/setup) | `satellites setup`, `status`, `undo` | setup adds files and records them; undo removes those (`--apply` only) |
| [simslim-guard](../scripts/simslim-guard) | lets only safe simslim commands through; slims only simulators that job-sim created | no |
| [job-sim](../scripts/job-sim) | a disposable simulator per job, recorded, deleted after the job; `reap` lists what a killed job left | its own simulator at the end of its own run; `delete` is a dry run without `--apply`, and refuses a simulator that is not shut down, not idle or in use; `reap` only reports |
| [heavy-slot](../scripts/heavy-slot) | runs a heavy job in a slot that opens by load and memory | no |
| [xcodebuild-lock](../scripts/xcodebuild-lock) | build slots for your user account; caps test workers | no |
| [memguard](../scripts/memguard) | stops runaway job work that a Satellites wrapper started | only with `--apply`; observes by default |
| [capped-run](../scripts/capped-run) | time and memory limit for one command and the registered process groups of its job | its own job's process groups |
| [health-check](../scripts/health-check) | read-only report with an OK / WAIT / STOP / UNKNOWN / LOW-DISK verdict | no |
| [load-logger](../scripts/load-logger) | logs what runs when the Mac is busy | no |
| [active-work-gate](../scripts/active-work-gate) | says if builds or tests run right now | no |
| [dev-cleanup](../scripts/dev-cleanup) | lists idle build output, finished test runs and job simulators that Satellites made, each with the command to delete it by hand; reports the rest; `--json` for agents | the report: no, never; `delete <path> --apply`: one listed folder, checked again, moved to the Trash |
| [fast-test-plan](../scripts/fast-test-plan) | generates and checks the fast test plan | rewrites only a fast plan that it made |
| [test-change](../scripts/test-change) | the test check for each change | no; it prints the size of old results |

Run each one through the `satellites` command, as `satellites <script> ...`.
`satellites health` runs health-check, and `satellites cleanup` runs
dev-cleanup. Each command prints its usage when `--help` or `-h` is its first
argument, and changes nothing; a usage error exits 64.

## Settings

Settings come from environment variables, or from
`~/.config/satellites/config` (see [config.example](../scripts/config.example)).
These commands read that file: `setup`, `status`, `health`, `cleanup`,
`heavy-slot`, `job-sim`, `simslim-guard`, `test-change`, `xcodebuild-lock`,
`memguard`, `load-logger` and `active-work-gate`. `undo`, `capped-run` and
`fast-test-plan` do not: `capped-run` takes only options, and
`fast-test-plan` reads `fast-test-plan.json` in your repo.

An environment variable wins, except for `PROTECTED_SIMS`: both lists count.
`PROTECTED_SIMS` takes whole UDIDs, with commas or spaces between them, on one
line. A line that is not `KEY=value`, or a key that is not a setting, stops
every command that reads the file (exit 64; the gate answers UNCERTAIN), so a
typo never switches a rule off. A relative path for one of Satellites' own
files or folders stops the commands that use it; a path may start with `~/`.
Each command's `--help` describes the settings that it reads. Sizes in GB are
binary everywhere (1 GB is 1,073,741,824 bytes).

The defaults of the limits follow the Mac: RAM, cores and disk size
([Choose limits that fit your Mac](13-sizing-the-mac.md) has the rules).

## Remove what setup installed

```sh
satellites undo            # a dry run: what it would remove
satellites undo --apply    # LaunchAgents, build lock, PATH blocks, Time Machine exclusions
brew uninstall satellites  # or, for a clone: rm -rf ~/satellites
```

`undo --apply` removes only the files that setup recorded, one by one, and
only if they are unchanged. Then it removes, with `rmdir`, the empty folders
that setup made. It never deletes a folder with what is in it, and never your
home folder or the config file's folder. It keeps your config, logs, state
and build folders, and every folder that is not empty.
