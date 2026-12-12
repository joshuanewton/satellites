# Changelog

All notable changes to this project are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/).

## [Unreleased]

### Changed

- README rewritten: features, example numbers, install, quick start, commands,
  safety and docs, in under 200 lines. The details that left the README
  (install by hand, setup options, wrapping heavy work, the scripts, settings
  and undo) are on a new page, `docs/14-install-and-commands.md`.
- Pages, SETUP.md and CONTRIBUTING.md describe defaults as rules that follow
  the Mac, and label measurements as examples.

## [0.1.0] - 2026-12-11

First public version: an **alpha**. The scripts are small rewrites of
earlier, unpublished scripts. They pass hermetic tests (a fake home folder,
stub commands, harmless processes) and one smoke check on a real Mac (macOS
27.2, Xcode 27.2: 21 protected simulators untouched, one slim job simulator,
capped-run's memory and time limits fired). The measured numbers in the pages
come from the earlier scripts.

### Added

- `satellites` command (zsh) that runs the scripts: `setup`, `status`,
  `health`, `cleanup`, `undo`, and each script by name. It puts its own folder
  first in `PATH` for the scripts, so a clone works without a `PATH` change.
- `SETUP.md` and `AGENTS.md`: an agent sets up Satellites from one sentence,
  asks before each change, and ends with a report and undo commands.
- `setup` script: config, LaunchAgents (memguard in observe mode, the load
  logger), optional build lock (`PATH` blocks in `~/.zshenv`, `~/.zprofile`
  and `~/.zshrc`) and Time Machine exclusions; `--protect-existing` (lists
  every simulator; `--apply` protects the listed ones, not the simulators that
  job-sim made nor the ones whose runtime is not available); `status`
  (read-only) and `undo` (a dry run unless `--apply`).
- Scripts: simslim-guard, job-sim, heavy-slot, xcodebuild-lock, memguard,
  capped-run, health-check, load-logger, active-work-gate, dev-cleanup,
  fast-test-plan, test-change.
- `satellites cleanup --json` (dev-cleanup): one JSON object for agents, with
  one item per report line: `kind`, `path_or_udid`, `name`, `size_bytes`,
  `last_used`, `reason`, `safe_to_delete`, `why_not` and `delete_command`.
  Only the would-delete items (and the records of simulators that are gone)
  are safe to delete and get a command. Each command starts with the full
  path of the `satellites` command, so it also works from a clone that is not
  in `PATH`.
- `satellites cleanup delete <path> [--apply]`: moves one folder that the
  report lists with a would-delete line to the Trash, after it runs the same
  checks again for that one path. It refuses every other path. Without
  `--apply` it is a dry run.
- A "For agents" section in the storage cleanup page and in `AGENTS.md`: read
  `satellites cleanup --json`, choose items, run each item's `delete_command`,
  never delete by other means.
- Thirteen pages on running iOS agents on one Mac.
- Homebrew formula for the tap `joshuanewton/homebrew-tap`: a template until
  the first release; simslim is optional, not a dependency. A release
  workflow runs the checks, builds the tarball and prints its sha256.
- Tests with a fake home folder and stubs; CI with shellcheck, syntax checks
  and the tests; Code of Conduct, security policy, issue and PR templates.

### Deletes go to the Trash

Every folder that Satellites deletes is moved to your Trash instead: one
rename into `~/.Trash`, on the same disk, under a new name (`<name> <date>
<time>`). The command prints that name and the command that puts the
folder back, so a wrong choice can always be undone. That command refuses,
and moves nothing, while something is at the old path again (a build may make
it anew): it never puts the folder inside the new one. If `~/.Trash` is
missing, is not a folder of yours, or is on another disk than the folder, the
command refuses and moves nothing. The disk space comes free when you empty
the Trash. Simulators are the exception: `job-sim` deletes them with `simctl
delete`, so that CoreSimulator knows.

### Report-only in 0.1.0

To keep this version small enough to be safe by construction, these parts
report and never delete or stop on their own:

- `satellites cleanup` (dev-cleanup) deletes nothing. It prints a
  `would-delete` line, with the exact command to run by hand, for idle build
  folders, finished test-change runs and job simulators that Satellites made,
  and reports the rest. The report has no `--apply`, and there is no cleanup
  LaunchAgent; you (or an agent) run the command of each item that you
  choose. A folder that holds a git repository, Swift package checkouts
  (`SourcePackages/checkouts`) or a symlink that resolves outside it is only
  reported. Automatic cleanup comes in a later version.
- `satellites job-sim delete <UDID> --apply` runs the report's checks again:
  it refuses a simulator that is not Shutdown (it never shuts one down), that
  changed in the last `CLEANUP_SIM_IDLE_DAYS` (2) days, or that is in use.
- `job-sim reap` lists the leftovers of a killed job-sim run, the process
  groups of their job that still run, and the command that deletes each
  simulator by hand. `job-sim run` still deletes the simulator that it created,
  at the end of the same run, after it reads `PROTECTED_SIMS` again, and only
  when every process group of the job is proven gone.
- `test-change` never deletes old results; it prints their size.
- `satellites undo` removes only the files that setup recorded, one by one,
  and only if unchanged, then `rmdir`s the empty folders that setup made. It
  never deletes a folder with what is in it, and never touches the home
  folder or the config file's folder.
- memguard starts in observe mode. With `--apply` it stops only process groups
  that a Satellites wrapper registered and that it can prove are the same
  groups (same boot, and the leader alive with the recorded start time, or
  ended but not yet reaped by the wrapper that still runs); other records are
  report-only. A group whose process names a protected simulator's UDID in
  its arguments, or whose arguments cannot be read, is never stopped. It
  reads `PROTECTED_SIMS` again for every check. `MEMGUARD_PROTECT_NAMES` adds
  names to the default list.
- The wrappers (capped-run, job-sim, test-change's runs) signal a process
  group only while it is proven to be the one they started: their own command
  before they reap it, or a registration with the same record as before. A
  wrapper reaps its command only after it has removed the command's
  registration. test-change waits for every process of a registered build or
  test run, not only for `xcodebuild`, before it removes the registration.
- setup stops (`launchctl bootout`) only a LaunchAgent that its manifest says
  it installed, never overwrites a backup (each copy gets a new name), never
  lets a log rotation replace a file that Satellites did not make, and
  `--time-machine` refuses the folders that cleanup refuses as roots.
  `--protect-existing` leaves out simulators whose runtime is not available.
- A config file (or a folder above it) that is a symlink to nothing stops
  every script (exit 64): it may hold protections.

### Known limits

- No memory limit covers an app inside a simulator: the simulator's own
  launchd (`launchd_sim`) starts it, outside every wrapper's process group.
  Neither capped-run nor memguard limits its memory. Only the test run's time
  limit ends it.
- A process group is checked right before each signal. If the group ends in
  the microseconds between that check and the signal, and a new process takes
  its id in that time, the signal could reach the new group. That race is out
  of scope.
- A folder in the Trash still uses its disk space until you empty the Trash.
- `job-sim delete` refuses a job simulator that changed in the last
  `CLEANUP_SIM_IDLE_DAYS` days; `job-sim run` deletes its own simulator at
  the end of the run.
- A job is the process groups that the wrappers (capped-run, job-sim,
  test-change) start and register. A tool that starts its own process group
  without a wrapper, such as the tool shells of some agent CLIs, is not
  counted or stopped.
- `PROTECTED_SIMS` binds the Satellites scripts, not an agent's own `simctl`
  or `xcodebuild`; use your agent CLI's deny rules for those.
- The build lock covers only shells whose start files have its `PATH` line
  (setup prints the line for `bash -lc` and other shells).
- The cleanup report can offer a build folder that holds source code that it
  does not recognize: a bare git repository (it has no `.git` entry),
  handwritten files in a folder named like an Xcode cache
  (`ModuleCache.noindex` and the others), or a `.git` deeper than the check
  looks. Look at each folder before you run its command. If you move such a
  folder, it goes to the Trash, so you can put it back.
- `satellites undo --apply` checks the LaunchAgent file on disk, not the job
  that runs. If something else loads its own job under the same label as a
  Satellites agent after setup installed it, undo stops that job.
- If `tmutil isexcluded` fails for a folder that Time Machine already skips,
  setup counts the exclusion as its own, and `satellites undo --apply`
  removes it. Check the exclusions after undo (`tmutil isexcluded <folder>`).
- Undo removes the whole marked `PATH` block from your shell files, also lines
  that you added inside it (a copy of the old file stays next to it). It
  removes a `.satellites-root` file while its first line is the one that
  Satellites wrote, also when you added lines below it, and it makes no copy.
  A `.satellites-root` file that you rewrote is kept by undo, but the cleanup
  report still takes its name as permission to suggest the folders next to it.
- memguard checks that a group is registered and proven when it reads the
  process list, not again right before it sends SIGKILL (rule 1 and rule 2).
  If the group ends and its process id is reused in that time (about one
  check), the signal can reach someone else's process. In the same way,
  `job-sim delete` reads a simulator's state before the in-use scan and looks
  for recent changes only 8 folder levels deep: a simulator that boots during
  the scan, or that changed only deeper inside, can still be deleted.
- `test-change` reads `PROTECTED_SIMS` once, when it starts. A protection
  that you add while it runs does not stop its next test run on that
  simulator.
- Not yet done: a CI run on GitHub, and most of the release checklist in
  `packaging/homebrew/README.md` (a real `test-change`, a setup re-run with
  launchctl, the build lock's file descriptor after a real build).

[Unreleased]: https://github.com/joshuanewton/satellites/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/joshuanewton/satellites/releases/tag/v0.1.0
