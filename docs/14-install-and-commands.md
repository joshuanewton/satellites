# Install, commands and settings

This page is the reference for install, update, the `satellites` command, the
settings and undo. The [README](../README.md) has the short version. An agent
that sets up Satellites follows [SETUP.md](../SETUP.md) instead.

## Requirements

- macOS 14.5 or later (Xcode 16 needs it).
- Xcode 16 or later, with an iOS simulator runtime.
- Python 3.9 or later (`/usr/bin/python3` from Xcode's command line tools; the
  slots and the build lock use its `fcntl` module), and the stock `/bin/bash`
  and `zsh`.
- Optional: [simslim](https://github.com/MobAI-App/simslim), for slim
  simulators. Everything else works without it.

The CI workflow runs the tests on the macOS runners that GitHub offers. It has
not run yet for 0.1.0. The tests were last run by hand on macOS 27.

## Install with Homebrew

The formula in [packaging/homebrew](../packaging/homebrew/README.md) is a
template until the first release is published in the tap
`joshuanewton/homebrew-tap`. Then:

```sh
brew install joshuanewton/tap/satellites
brew install mobai-app/tap/simslim          # optional: slim simulators
satellites setup --protect <UDID>
```

Update: `brew upgrade satellites`, then `satellites setup` again to reload the
LaunchAgents. They keep their modes.

## Install from a clone

```sh
git clone https://github.com/joshuanewton/satellites.git ~/satellites
~/satellites/bin/satellites status              # read-only: what is there
~/satellites/bin/satellites setup --dry-run     # every step setup would take
~/satellites/bin/satellites setup --protect <UDID>   # your own simulator; LaunchAgents in observe mode
```

`<UDID>` is from `xcrun simctl list devices`. Give several, separated by
commas. To protect every simulator that exists now:
`~/satellites/bin/satellites setup --protect-existing` (it lists them; add
`--apply` to save the list). It leaves out the simulators that job-sim made
and the ones whose runtime is not available.

The LaunchAgents run the scripts from this folder. Keep it where it is, and
not in Documents, Desktop, Downloads or a cloud folder: macOS keeps background
jobs out of those. Call `satellites` by its full path
(`~/satellites/bin/satellites`), or add `~/satellites/bin` to your `PATH`.
Commands that `satellites` runs find `satellites` by themselves, so
`~/satellites/bin/satellites capped-run -- satellites test-change ...` works
without a `PATH` change. Update: `git -C ~/satellites pull`, then `satellites
setup` again.

For slim simulators, install simslim (optional, third party):
`brew install mobai-app/tap/simslim`.

## setup options

- `--protect <UDID>[,<UDID>...]`: add your own simulators to `PROTECTED_SIMS`.
- `--protect-existing [--apply]`: list every simulator; with `--apply`,
  protect the listed ones.
- `--build-lock`: the `xcodebuild` lock in `~/.local/share/satellites/bin`,
  first in `PATH` through a marked block in `~/.zshenv`, `~/.zprofile` and
  `~/.zshrc` (see [Build lock](04-build-lock.md)).
- `--time-machine`: exclude build output from backups (see
  [page 08](08-spotlight-and-time-machine.md)).
- `--agents memguard,load-logger` or `--no-agents`: which LaunchAgents to
  install.
- `--apply-memguard` / `--observe-memguard`: switch memguard on, or back to
  observe mode.
- `--dry-run`: show every step, change nothing.

## What setup changes, and what it keeps

- A re-run keeps each LaunchAgent's mode and prints every mode change.
- setup never overwrites a file that it did not make. It also never
  overwrites an earlier backup: each copy gets a new name.
- It stops only a LaunchAgent label that it installed. If something else was
  loaded under that label later, undo stops it too.
- It changes the mode only of folders that it made.
- `--time-machine` never excludes your home folder, a broad folder or a git
  checkout.

## Wrap the heavy work

```sh
# A job that builds and tests: a slot, then its own (slim) simulator in $SIM_UDID.
satellites heavy-slot -- satellites job-sim run "$JOB_ID" --slim -- ./agent-job.sh

# Any test run that an agent starts: a time limit and a memory limit.
satellites capped-run --time 3600 --mem 12G -- xcodebuild test-without-building -scheme MyApp ...

# The check for each change: one build, the fast plan, the hosted classes you name.
satellites test-change --sim "$SIM_UDID" --scheme MyApp SettingsHostedTests
```

The limits in these commands are examples. Without `--time` and `--mem`,
`capped-run` uses 1 hour and half of RAM.

Wrappers inside each other (`job-sim` around `capped-run`) form one job: the
outer one counts the inner one's memory, stops its processes too, and gives it
a shorter grace. The wrappers start the command in a new session, without the
terminal: use them for jobs that need no keyboard input.

### The first run of the README, step by step

```sh
satellites job-sim run try -- \
  satellites capped-run --time 1800 --mem 12G -- \
  sh -c 'xcodebuild test -scheme MyApp -destination "platform=iOS Simulator,id=$SIM_UDID"'
```

It needs no setup, no LaunchAgents, and none of your simulators.

- `job-sim` creates a new simulator for this run only (newest iOS runtime) and
  gives the run its UDID in `$SIM_UDID`. At the end, it deletes the simulator
  that it created.
- `capped-run` gives the test run a time limit (30 minutes) and a memory limit
  (12 GB for the build and test processes together). At a limit, every
  process of the run gets TERM, then KILL. The exit code is 124 (time) or 125
  (memory); otherwise it is the test run's own.
- Besides what `xcodebuild` itself writes, Satellites writes only small
  records in `~/.cache/satellites`.
- No memory limit covers the app inside the simulator: the simulator's own
  launchd starts it, outside the run's processes. The time limit still ends
  the test run.

## The scripts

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

Run each one through the `satellites` command: `satellites <script> ...`.
`satellites health` runs health-check, and `satellites cleanup` runs
dev-cleanup.

Nothing deletes on its own:

- `test-change` never deletes old results. It prints their size.
- `job-sim reap` only lists leftovers.
- `job-sim run` deletes only the simulator that it created in the same run.
  It reads `PROTECTED_SIMS` again first, and deletes only when every process
  group of the job is proven gone.

## Settings

Settings come from environment variables, or from
`~/.config/satellites/config` (see [config.example](../scripts/config.example)).
An environment variable wins, except for `PROTECTED_SIMS`: both lists count.
`PROTECTED_SIMS` takes whole UDIDs, with commas or spaces between them, on one
line. A path may start with `~/`; a relative path stops the script (exit 64).

The defaults of the limits follow the Mac: RAM, cores and disk size. See
[Sizing the Mac](13-sizing-the-mac.md) for the rules.

## Undo

```sh
satellites undo            # a dry run: what it would remove
satellites undo --apply    # LaunchAgents, build lock, PATH blocks, Time Machine exclusions
brew uninstall satellites  # or, for a clone: rm -rf ~/satellites
```

`undo` removes only the files that setup recorded, one by one, and only if
they are unchanged. Then it removes, with `rmdir`, the empty folders that
setup made. It never deletes a folder with what is in it, and never your home
folder or the config file's folder. It keeps your config, logs, state and
build folders, and every folder that is not empty.
