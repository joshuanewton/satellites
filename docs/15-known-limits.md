# Know the limits before you rely on Satellites

Satellites is an alpha.

## What is tested, and what is not

The tests use a fake home folder and stub commands for `simctl`, `launchctl`,
`tmutil` and `xcodebuild`. CI runs them on two GitHub runners, `macos-15` and
`macos-latest` (GitHub's default macOS image, which is not always its newest
one), for every pull request and every push to `main`. No other version of
macOS is tested.

One check uses real tools. For every pull request and every push to `main`,
the install check runs on a clean `macos-latest` runner: the read-only
commands, one `job-sim run`, `setup` twice and `undo --apply` with the real
`launchctl`, and `xcodebuild -version` through the build lock. One run by
hand on one Mac, with version 0.1.0, also covered a slim job simulator and the
time and memory limits of `capped-run`.

Three tools are **experimental**, because no test has run them for real:

- **The fast test plan** reads Swift as text. It can put a logic test class
  in the UI group, which the fast plan skips, so run your full suite before
  you merge ([what to check](05-fast-test-plan.md#pitfalls)).
- **`test-change`** has not run with a real project.
- **The build lock** has not held a slot for a real build
  (`xcodebuild -version` takes none).

Nor have these run on a real Mac: `satellites cleanup delete` into the real
Trash, memguard in acting mode as a LaunchAgent, and `setup --time-machine`
with the real `tmutil`.

## Limits of the tools

- **No memory limit covers an app inside a simulator.** The simulator's own
  launchd starts apps and test hosts outside every job, so `capped-run` and
  `memguard` neither count nor stop them. Only a time limit ends such a run.
- **A tool that starts its own process group is outside its job's limits.**
  Some agent CLIs do this for each tool shell, so wrap the test command itself.
- **The wrappers give the command no terminal.** It runs in a new session,
  so use them for jobs that need no keyboard input.
- **A time limit counts the wait for a slot.** The limits of `capped-run` and
  `job-sim` run while a command inside them waits for a build slot or a heavy
  slot. Set the limit above the longest wait for a slot, or take the heavy
  slot first (`heavy-slot -- capped-run ...`). The limits of `test-change`
  itself start when its `xcodebuild` has a build slot.
- **A config edit reaches a running job only in part.** A command that reads
  the config hands its values on to what it starts, so in a `heavy-slot` or
  `job-sim` job a changed line does not reach the commands inside. Two edits
  do reach the commands that start later: a line added for a setting that
  had no value at the job's start, and any edit in a job under `capped-run`
  alone, which reads no config. `PROTECTED_SIMS` is read again by the
  commands that delete, stop or test on a simulator.
- **A signal can reach a reused process id**, if a process group ends and its
  id is reused in the microseconds between the last check and the signal.
- **The first heavy slots open without a look at memory**: one below 32 GB
  of RAM, else two ([the queue](03-heavy-job-queue.md#how-it-works)).
- **Swap in use does not count.** macOS keeps swapped data on disk until its
  process reads it again or ends, so swap in use stays high long after the
  pressure has passed. `satellites health` and the queue show it, but decide
  by compressed memory, the load and the kernel's pressure level.
- **The build lock sees only the `xcodebuild` calls that find it in `PATH`.**
  It misses `xcrun xcodebuild`, a call by absolute path, launchd jobs, a shell
  without the `PATH` line, Xcode's own builds, `swift build` and other users.
- **`PROTECTED_SIMS` binds the Satellites commands only.** An agent's own
  `simctl` needs
  [deny rules](11-background-agents.md#deny-risky-commands-in-agent-shells).
  A well-formed UDID of no simulator protects nothing: check the list with
  `satellites status`.
- **A job simulator can stay behind** when its job is killed, and `job-sim
  delete` refuses it until it has been idle for 2 days
  ([what to do](02-disposable-simulators.md#how-it-works)).
- **Nothing is cleaned automatically.** `satellites cleanup` only reports. A
  folder that it offers can still hold work that its checks do not recognize:
  a bare repository, a file that you put there by hand, or, in a Swift
  package checkout, a commit of your own that you also gave a tag (a tag
  counts as fetched) or pushed only to the checkout's own origin (that counts
  as saved, but in Xcode that origin is a copy inside the same build folder).
  That is one reason a delete goes to the Trash.
- **`setup --time-machine` does not look for your edits in Swift package
  checkouts.** It treats the checkouts that Xcode fetched as build output.
  Keep work that you want in the backup out of build folders.
- **Undo acts on what setup recorded**, not on what runs now: it also stops
  a job that something else loaded under a label that setup installed.
- **LaunchAgents need a logged-in user.** After setup over SSH with nobody
  logged in, they load at the next login. After a restart with FileVault on,
  someone must log in first ([the steps](12-headless-mac.md)).

## Rare cases, and what to do

Each of these needs unusual timing, or a file of Satellites that was moved or
changed by hand.

- **Two first setups at the same moment.** If two `satellites setup
  --protect` commands run before the config file exists, one of the two
  protections can be lost. Run the first setup alone, then check the list
  with `satellites status`.
- **A simulator that you protect while memguard stops a job.** memguard
  reads `PROTECTED_SIMS` right before the first signal of a stop, not again
  for the job's other process groups a moment later. Protect your simulators
  before you switch memguard on.
- **A lock folder that disappears while a build waits.** The build then runs
  without the build lock, like any build whose lock cannot work, and a
  `test-change` build is not checked against `PROTECTED_SIMS` once more.
  Leave `~/.cache/satellites` alone while builds wait.
- **A worker that a job starts in a new session.** It leaves the job's
  process groups, so no limit counts it, and `job-sim` deletes the simulator
  while the worker may still use it. Start workers inside the job, without
  `setsid` or a new session.
- **A record under one simulator's UDID that holds another UDID.** `job-sim`
  ignores such a file, but `simslim-guard` reads only the name in it. Never
  copy or edit the files in `~/.cache/satellites/sims`.
- **Group records that vanish during a job.** If
  `~/.cache/satellites/groups` cannot be read, an outer `capped-run` finds
  the job's processes by parent process id, and misses a process whose
  parents have all ended. If the folder is moved away, the outer wrapper sees
  no records and says nothing. Leave that folder alone while jobs run.
- **A build folder that you move after `setup --time-machine`.** The
  exclusion is recorded by path. `satellites undo --apply` then acts on
  whatever is at that path, and the moved folder stays excluded. Check both
  with `tmutil isexcluded <folder>`.
- **A LaunchAgent whose file was deleted by hand.** `satellites status` reads
  the files, so it says "not installed" while the job still runs.
  `satellites undo --apply` stops the job.
- **A simulator that is only partly slim.** If simslim fails halfway and
  cannot switch the services back on, the job runs on that simulator, and
  `job-sim` prints the slim status that simslim reports. Run a failing test
  again on a stock simulator.
- **A config file that is moved away during a build.** `test-change` reads
  `PROTECTED_SIMS` again before each step, and a config that is gone by then
  counts as no config. Edit the config in place.
- **Error logs that 0.1.0 started.** `memguard.err` and `load-logger.err`
  move to `.1` at 1 MB only when a 0.1.1 LaunchAgent started them. Delete the
  old files once, then run `satellites setup` again.
