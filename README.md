# Satellites

**Satellites: run many iOS simulators and Xcode builds at once, without running out of memory or disk.**

You build an iOS app. Agents (Claude Code, Codex or another) build it with Xcode,
run its tests and boot simulators, all day, next to your own work. Satellites
queues and limits that work, keeps the disk free, and stops runaway test runs
that it started, before they can freeze the Mac.

**0.1.0 is an alpha.** The scripts are small rewrites of private scripts that
ran on one agent Mac. The rewrites pass their tests (a fake home folder, stub
commands, harmless processes), and one smoke check on a real Mac (see
[Status](#status)). To keep this first version small and safe, several parts
only report: the cleanup report (`satellites cleanup`) never deletes (you or
an agent delete each listed item with its own checked command, and a folder
goes to the Trash, so it can be put back), `job-sim reap` never stops or
deletes, `test-change` never deletes old results, and `undo` removes only the
files that setup recorded, one by one. memguard starts in observe mode.

## Try it: one disposable, capped test run

No setup, no LaunchAgents, and none of your simulators. In your app's
checkout:

```sh
git clone https://github.com/joshuanewton/satellites.git ~/satellites
cd ~/Developer/MyApp                       # your app's checkout
~/satellites/bin/satellites job-sim run try -- \
  satellites capped-run --time 1800 --mem 12G -- \
  sh -c 'xcodebuild test -scheme MyApp -destination "platform=iOS Simulator,id=$SIM_UDID"'
```

`job-sim` creates a new simulator for this run only (newest iOS runtime) and
gives the run its UDID in `$SIM_UDID`. `capped-run` gives the test run a time
limit (30 minutes) and a memory limit (12 GB for the build and test processes
together). At a limit, every process of the run gets TERM, then KILL, and the
exit code is 124 (time) or 125 (memory); otherwise it is the test run's own.
At the end job-sim deletes the simulator that it created. Besides what
`xcodebuild` itself writes, Satellites writes only small records in
`~/.cache/satellites`.

No memory limit covers the app inside the simulator: the simulator's own
launchd starts it, outside the run's processes. The time limit still ends the
test run.

## Install

Paste this sentence into Claude Code, Codex or another coding agent on the Mac:

> Set up Satellites on this Mac: github.com/joshuanewton/satellites

The agent follows [SETUP.md](SETUP.md). It checks macOS, Xcode and your
simulators. It asks which simulators are yours and protects them. It asks
before it downloads anything (a clone of this repository; simslim only if you
want it). It installs the LaunchAgents, with memguard in observe mode. It asks
before it changes Spotlight or Time Machine. With simslim, it measures one
simulator before and after slimming. It ends with a report of what changed and
how to undo each step. Nothing is deleted without a dry run that you saw and
your "yes".

To install by hand, see [Install by hand](#install-by-hand).

## What it is

A toolkit, not a program: a guide ([docs](docs/)), small scripts, and a setup
file for agents ([SETUP.md](SETUP.md)). One command, `satellites`, runs the
scripts. Everything works without simslim, except the simulator slimming.

## Measured results

These numbers were measured with the private scripts that these scripts were
rewritten from, on one app and two Macs (24 GB and 64 GB of RAM). The
rewritten scripts of 0.1.0 have not been measured yet. Your numbers will
differ: they depend on the app, its tests and the Mac. Each page says what was
measured and how.

| What | Before | After | Measured on |
|---|---|---|---|
| Memory of one simulator while the fast test plan ran | 10.6 GB, 892 tests passed | 5.9 GB (slimmed with simslim), the same 892 tests passed | one reading per simulator, one app, one Mac |
| Test check for each change | about 36 min (the full suite) | about 5 min (the fast plan), plus one build | one app, the 64 GB Mac, 2 test workers |
| Mac restarts caused by runaway test processes | 6 in two days | 0 in the next 7 days, with the memory guard and run limits on and mutation tests off | one app, the 24 GB Mac |

### A smoke check of 0.1.0 (not a benchmark)

The maintainer ran the 0.1.0 scripts once on a real Mac, macOS 27.2 with Xcode
27.2. All 21 protected simulators were untouched. One slim job simulator used
2.35 GB with 76 processes. `capped-run`'s memory limit and time limit both
fired and stopped their runs. This shows that the scripts work on one Mac; it
measures nothing to compare.

## What it does

| # | Do this | Page |
|---|---|---|
| 1 | **Slim the simulators of agent jobs** with [simslim](https://github.com/MobAI-App/simslim): switch off the services that your tests do not use. | [01](docs/01-slim-simulators.md) |
| 2 | **One disposable simulator per job.** Your own simulators are protected. | [02](docs/02-disposable-simulators.md) |
| 3 | **Start heavy jobs by memory, not by count.** Builds, test runs and simulators wait for a slot. | [03](docs/03-heavy-job-queue.md) |
| 4 | **One build lock for `xcodebuild`, and a cap on test workers (set by RAM).** | [04](docs/04-build-lock.md) |
| 5 | **Test each change with a fast plan.** Run the full suite once, on the final commit. | [05](docs/05-fast-test-plan.md) |
| 6 | **A memory guard, and a limit on every test run** (time, and memory of the job's registered process groups; not apps inside a simulator). | [06](docs/06-memory-guard.md) |

Also: [find build output and leaked simulators that you can delete](docs/07-storage-cleanup.md),
[keep Spotlight, Time Machine and cloud sync away from Xcode build output](docs/08-spotlight-and-time-machine.md),
and [check the Mac before heavy work](docs/09-health-check-and-logging.md).

## The `satellites` command

| Command | What it does | Changes things? |
|---|---|---|
| `satellites status` | prerequisites, your simulators, the config, LaunchAgents, slots, leftover job simulators | no |
| `satellites setup [options]` | config, LaunchAgents, optional build lock and Time Machine exclusions | yes; `--dry-run` shows the steps |
| `satellites setup --protect-existing` | lists every simulator; with `--apply`, protects the listed ones (not the simulators that job-sim made, nor the ones whose runtime is not available) | only with `--apply` |
| `satellites health` | OK / WAIT / STOP / UNKNOWN / LOW-DISK before heavy work | no |
| `satellites cleanup [--json]` | what you could delete, each with the command to run by hand; `--json` for agents | no, never |
| `satellites cleanup delete <path>` | moves one folder that the report lists to the Trash, after the same checks again | no; `--apply` moves it to the Trash |
| `satellites undo` | what undo would remove | no; `--apply` removes |
| `satellites <script> ...` | runs one script, for example `satellites heavy-slot -- ...` | see [the scripts](#the-scripts) |

## Safety defaults

The rule: **Satellites stops or deletes only what Satellites itself started,
created or recorded**, or what you listed for it. Everything else is reported.

- **memguard observes** until you switch it on (`satellites setup
  --apply-memguard`). Even then it stops only process groups that `capped-run`,
  `job-sim` or `test-change` started and registered, and only while the record
  proves that the group is the same one. Xcode, Simulator, terminals, builds
  that you start yourself, apps, and any group whose processes name a
  protected simulator (or whose arguments cannot be read) are logged, never
  stopped. It reads `PROTECTED_SIMS` again for every check.
- **The limits have edges.** `capped-run` and memguard see a job's registered
  process groups only. They do not limit apps inside a simulator (the
  simulator's own launchd starts those), and they do not see a tool that
  starts its own process group (some agent CLIs do this for each tool shell):
  wrap the test command itself.
- **The cleanup report deletes nothing.** `satellites cleanup` prints a
  `would-delete` line, with the command to run by hand, only for build folders
  in the shared build folder that Satellites made (or in folders that you
  list), `test-change` runs that finished, and simulators that `job-sim`
  created and recorded. Everything else is reported. It never suggests an
  Xcode archive, a folder in your home folder or above it, a broad folder, a
  git checkout, or a folder that holds a git repository, Swift package
  checkouts or a symlink out of it. It looks only a few levels deep, so a
  repository hidden deep inside build output can still be offered (see Known
  limits in CHANGELOG.md); that is one reason deletes go to the Trash.
  `satellites cleanup --json` gives agents the same list. Automatic cleanup
  comes in a later version.
- **A deleted folder goes to the Trash.** `satellites cleanup delete <path>
  --apply` runs the checks again for that one folder, then moves it into
  `~/.Trash` under a new name, on the same disk, and prints the command that
  puts it back. If that is not possible, it refuses and moves nothing. The
  space comes free when you empty the Trash. Simulators are deleted with
  `simctl delete`, only through `satellites job-sim delete <UDID> --apply`,
  which refuses a simulator that is not shut down, not idle, or in use.
- **Nothing else deletes on its own either.** `test-change` never deletes old
  results (it prints their size). `job-sim reap` only lists leftovers. `job-sim
  run` deletes only the simulator that it created in the same run, after it
  reads `PROTECTED_SIMS` again and only when every process group of the job is
  proven gone.
- **Your simulators are protected** by UDID (`PROTECTED_SIMS`; commas or
  spaces between UDIDs, on one line). A typo in that setting stops the
  scripts; it never switches the protection off. It binds the Satellites
  scripts, not an agent's own `simctl` or `xcodebuild`: deny those in your
  agent CLI (see [page 11](docs/11-background-agents.md)).
- **setup keeps your choices.** A re-run keeps each LaunchAgent's mode and
  prints every mode change. setup never overwrites a file that it did not make
  (also no earlier backup: each copy gets a new name), stops only a
  LaunchAgent label that it installed (if something else was loaded under
  that label later, undo stops it too), and changes the mode only of folders that it
  made. `--time-machine` never excludes your home folder, a broad folder or a
  git checkout.
- **Undo is one command, and never deletes a folder with what is in it.**
  `satellites undo` shows what it would remove. It removes only the files that
  setup recorded, one by one, and only if they are unchanged; then, with
  `rmdir`, the folders that setup made, if they are empty. Never your home
  folder or the config file's folder.
- **No telemetry. No network calls.** The only downloads are the clone (or the
  Homebrew install) and simslim, each only when you agree.

## Requirements

- macOS 14.5 or later (Xcode 16 needs it). The CI workflow runs the tests on
  the macOS runners that GitHub offers; it has not run yet for this release.
  The tests were last run by hand on macOS 27.
- Xcode 16 or later, with an iOS simulator runtime.
- Python 3.9 or later (`/usr/bin/python3` from Xcode's command line tools; the
  slots and the build lock use its `fcntl` module), and the stock `/bin/bash`
  and `zsh`.
- Optional: [simslim](https://github.com/MobAI-App/simslim), for slim simulators.

## Install by hand

### From a clone

```sh
git clone https://github.com/joshuanewton/satellites.git ~/satellites
~/satellites/bin/satellites status              # read-only: what is there
~/satellites/bin/satellites setup --dry-run     # every step setup would take
~/satellites/bin/satellites setup --protect <UDID>   # your own simulator; LaunchAgents in observe mode
```

`<UDID>` is from `xcrun simctl list devices`. Give several, separated by
commas. To protect every simulator that exists now:
`~/satellites/bin/satellites setup --protect-existing` (it lists them; add
`--apply` to save the list).

The LaunchAgents run the scripts from this folder. Keep it where it is, and
not in Documents, Desktop, Downloads or a cloud folder: macOS keeps background
jobs out of those. Call `satellites` by its full path
(`~/satellites/bin/satellites`), or add `~/satellites/bin` to your `PATH`.
Commands that `satellites` runs find `satellites` by themselves, so
`~/satellites/bin/satellites capped-run -- satellites test-change ...` works
without a `PATH` change. Update: `git -C ~/satellites pull`, then `satellites
setup` again.

Options: `--build-lock` (the `xcodebuild` lock in
`~/.local/share/satellites/bin`, first in `PATH` through a marked block in
`~/.zshenv`, `~/.zprofile` and `~/.zshrc`), `--time-machine` (exclude build
output from backups), `--agents memguard,load-logger` or `--no-agents`,
`--apply-memguard` / `--observe-memguard`.

For slim simulators, install simslim (optional, third party):
`brew install mobai-app/tap/simslim`.

### With Homebrew (after the first release)

The formula in [packaging/homebrew](packaging/homebrew/README.md) is a template
until the first release is published in the tap `joshuanewton/homebrew-tap`.
Then:

```sh
brew install joshuanewton/tap/satellites
brew install mobai-app/tap/simslim          # optional: slim simulators
satellites setup --protect <UDID>
```

Update: `brew upgrade satellites`, then `satellites setup` again to reload the
LaunchAgents. They keep their modes.

### Wrap the heavy work

```sh
# A job that builds and tests: a slot, then its own (slim) simulator in $SIM_UDID.
satellites heavy-slot -- satellites job-sim run "$JOB_ID" --slim -- ./agent-job.sh

# Any test run that an agent starts: a time limit and a memory limit.
satellites capped-run --time 3600 --mem 12G -- xcodebuild test-without-building -scheme MyApp ...

# The check for each change: one build, the fast plan, the hosted classes you name.
satellites test-change --sim "$SIM_UDID" --scheme MyApp SettingsHostedTests
```

Wrappers inside each other (`job-sim` around `capped-run`) form one job: the
outer one counts the inner one's memory, stops its processes too, and gives it
a shorter grace. The wrappers start the command in a new session, without the
terminal: use them for jobs that need no keyboard input.

### Undo

```sh
satellites undo            # a dry run: what it would remove
satellites undo --apply    # LaunchAgents, build lock, PATH blocks, Time Machine exclusions
brew uninstall satellites  # or, for a clone: rm -rf ~/satellites
```

`undo` removes the files that setup recorded, one by one, then the empty
folders that setup made. It keeps your config, logs, state and build folders,
and every folder that is not empty.

## The pages

| Page | Topic |
|---|---|
| [01 Slim simulators](docs/01-slim-simulators.md) | simslim, the guard, service groups per job |
| [02 Disposable simulators](docs/02-disposable-simulators.md) | one simulator per job; your own simulators protected |
| [03 Heavy-job queue](docs/03-heavy-job-queue.md) | slots that open by load and compressed memory |
| [04 Build lock](docs/04-build-lock.md) | one lock for `xcodebuild`, a test-worker cap, shared build folders |
| [05 Fast test plan](docs/05-fast-test-plan.md) | a generated plan for each change; the full suite on the final commit |
| [06 Memory guard](docs/06-memory-guard.md) | stop runaway test processes; capped test runs |
| [07 Storage cleanup](docs/07-storage-cleanup.md) | DerivedData, results, simulators, worktrees, with an active-work gate |
| [08 Spotlight, Time Machine and cloud files](docs/08-spotlight-and-time-machine.md) | keep indexers, backups and sync away from Xcode build output |
| [09 Health check and logging](docs/09-health-check-and-logging.md) | check before heavy work; log spikes |
| [10 Instruments from the command line](docs/10-instruments-cli.md) | `xctrace` on a job's simulator |
| [11 Agents never block the chat](docs/11-background-agents.md) | background jobs, worktrees, deny rules, an agent brief |
| [12 Headless Mac settings](docs/12-headless-mac.md) | screen lock, simulator crash dialogs, restarts |
| [13 Sizing the Mac](docs/13-sizing-the-mac.md) | settings by RAM; memory is the limit |

## The scripts

| Script | What it does | Deletes or stops things? |
|---|---|---|
| [setup](scripts/setup) | `satellites setup`, `status`, `undo` | setup adds files and records them; undo removes those (`--apply` only) |
| [simslim-guard](scripts/simslim-guard) | lets only safe simslim commands through; slims only simulators that job-sim created | no |
| [job-sim](scripts/job-sim) | a disposable simulator per job, recorded, deleted after the job; `reap` lists what a killed job left | its own simulator at the end of its own run; `delete` is a dry run without `--apply`, and refuses a simulator that is not shut down, not idle or in use; `reap` only reports |
| [heavy-slot](scripts/heavy-slot) | runs a heavy job in a slot that opens by load and memory | no |
| [xcodebuild-lock](scripts/xcodebuild-lock) | build slots for your user account; caps test workers | no |
| [memguard](scripts/memguard) | stops runaway job work that a Satellites wrapper started | only with `--apply`; observes by default |
| [capped-run](scripts/capped-run) | time and memory limit for one command and the registered process groups of its job | its own job's process groups |
| [health-check](scripts/health-check) | read-only report with an OK / WAIT / STOP / UNKNOWN / LOW-DISK verdict | no |
| [load-logger](scripts/load-logger) | logs what runs when the Mac is busy | no |
| [active-work-gate](scripts/active-work-gate) | says if builds or tests run right now | no |
| [dev-cleanup](scripts/dev-cleanup) | lists idle build output, finished test runs and job simulators that Satellites made, each with the command to delete it by hand; reports the rest; `--json` for agents | the report: no, never; `delete <path> --apply`: one listed folder, checked again, moved to the Trash |
| [fast-test-plan](scripts/fast-test-plan) | generates and checks the fast test plan | rewrites only a fast plan that it made |
| [test-change](scripts/test-change) | the test check for each change | no; it prints the size of old results |

Settings come from environment variables, or from `~/.config/satellites/config`
(see [config.example](scripts/config.example)). An environment variable wins,
except for `PROTECTED_SIMS`: both lists count. A path may start with `~/`; a
relative path stops the script (exit 64).

## Status

Version 0.1.0, an alpha. The scripts are small rewrites of scripts that run
every day on one agent Mac; the numbers above come from those private scripts.
The rewrites pass the tests in [tests/](tests/) (a fake home folder, stub
`simctl`, `simslim`, `launchctl` and `xcodebuild`, harmless processes), and
one smoke check on the maintainer's Mac (macOS 27.2, Xcode 27.2; see
[above](#a-smoke-check-of-010-not-a-benchmark)). They have not yet run on
other Macs. The cleanup report, `job-sim reap` and the result pruning of
`test-change` only report in this version. Keep memguard in observe mode for a week, and
read its log, before you switch it on.

## Credits

- [simslim](https://github.com/MobAI-App/simslim) by MobAI (MIT license) does
  the simulator slimming. It is a separate install. Satellites calls it only
  through `simslim-guard` and does not include its code.
- [Asimov](https://github.com/stevegrunwell/asimov) excludes dependency folders
  from Time Machine (see [page 08](docs/08-spotlight-and-time-machine.md)).

## Contributing, security and conduct

- [CONTRIBUTING.md](CONTRIBUTING.md): how to help, and how to test.
- [SECURITY.md](SECURITY.md): report a vulnerability privately through GitHub.
- [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md): Contributor Covenant 2.1. Report
  a conduct problem privately by email (see the file), not through the
  security form.
- [CHANGELOG.md](CHANGELOG.md).

## License

MIT. See [LICENSE](LICENSE).
