# Know the limits before you rely on Satellites

Satellites is an alpha.

## What is tested, and what is not

The tests use a fake home folder and stub commands for `simctl`, `launchctl`,
`tmutil` and `xcodebuild`. No tool can set the entry date of a file back, so
most cleanup tests make an item old by its content date alone; the rule that
a moved or copied item is new is tested with real dates. CI runs them on two
GitHub runners, `macos-15` and `macos-latest` (GitHub's default macOS image,
which is not always its newest one), for every pull request and every push
to `main`. No other version of macOS is tested.

One check uses real tools. For every pull request and every push to `main`,
the install check runs on a clean `macos-latest` runner: the read-only
commands, one `job-sim run`, `setup` twice, the automatic cleanup loaded
in watch mode and `undo --apply` with the real `launchctl`, and
`xcodebuild -version` through the build lock. One run by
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
Trash, memguard in acting mode as a LaunchAgent, a round of the automatic
cleanup (`auto-cleanup`) as a LaunchAgent, in either mode, and `setup
--time-machine` with the real `tmutil`.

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
  ([what to do](02-disposable-simulators.md#how-it-works)). The automatic
  cleanup deletes it then, at once and for good, but only when it is shut
  down: nothing shuts a booted leftover down for you.
- **The cleanup checks can miss work of yours.** A folder that `satellites
  cleanup` offers can still hold work that its checks do not recognize: a
  bare repository, a file that you put there by hand, or, in a Swift package
  checkout, a commit of your own that you also gave a tag (a tag counts as
  fetched) or pushed only to the checkout's own origin (that counts as
  saved, but in Xcode that origin is a copy inside the same build folder).
  That is one reason a delete by hand goes to the Trash. The automatic
  cleanup uses the same checks. What it takes in act mode can be put back
  for 24 hours (`satellites auto-cleanup --restore`), and is gone after
  that: opt in only for folders that hold build output and nothing else.
- **Nothing is cleaned automatically until you opt in**, and then only build
  folders, recordings in the folders that you list, and leftover job
  simulators
  ([how](07-storage-cleanup.md#keep-your-disk-from-filling-up)). Test
  results, test clones, worktrees and the folders of agent jobs stay for the
  report.
- **Recordings are known by what Instruments writes.** A `.trace` document
  counts with `form.template` or a `.run` folder at its top, whether
  `xctrace` wrote it or you saved it in the Instruments app. A raw recording
  counts only as a file named `instruments*.ktrace` that starts with one of
  the kernel trace headers that Satellites knows. A recording of another
  tool, or of an Xcode that writes it in another way, is kept, and the
  report says why.
- **The disk line of the heavy-job queue reads one disk:** the one that
  holds your home folder. A build that writes to another disk does not wait
  for that disk.
- **The automatic cleanup waits for a quiet Mac.** It skips a round while a
  build or a test runs or holds a slot, so on a Mac that never rests it does
  nothing: its log shows each skipped round. It knows that work by the names
  of its processes (`xcodebuild`, the test runners, Xcode's build service,
  `swift-build` and the compilers) and by the slots: a build by another
  tool is not seen.
- **In use is what leaves a trace.** For one item, the cleanup sees a
  process of your own user that has a file of the item open, runs in it, or
  names it on its command line. A build without such a trace that starts in
  the seconds between the last check and the move finds its build folder
  gone, and builds from zero; the folder waits in quarantine. An item that
  a tool only reads now and then counts as idle: idle means unchanged.
- **Deletes can free less than their sizes say.** APFS clones share blocks,
  and a local snapshot of Time Machine keeps deleted files for up to a day.
  What waits in quarantine frees nothing until its grace time is over.
  Below its free-space target, the automatic cleanup then takes build
  folders down to its floor and gains little. Its last line shows the free
  space before and after; `CLEANUP_AUTO_FREE_TARGET_GB=0` switches the
  target off.
- **Act mode rests after a change of its settings.** It deletes nothing in
  a folder until a round in watch mode has looked there, to its end, with
  the cleanup settings as they are now. The LaunchAgent in act mode runs no
  such round: run `satellites auto-cleanup` once after each change.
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
- **An item that stays in a quarantine folder.** The automatic cleanup
  removes an item from `<root>/.satellites-quarantine` only while it has its
  own record of the move, and only when every check passes again. An item
  stays there while a process uses it, when something in it changed after
  the move, when a file in it cannot be removed (a locked file, a folder
  without write permission), when its root is no longer opted in, and while
  the automatic cleanup is in watch mode, paused or removed. `satellites
  status` counts those items, and `satellites auto-cleanup --list` says
  where each one is: put it back with `--restore`, or delete it there by
  hand. If you delete `~/.cache/satellites`, the records are gone: move the
  items back by hand.
- **A removal that stops halfway.** A locked file, the time limit or a
  crash leaves the rest of an item in quarantine, and that round's last
  line can say "nothing was deleted". The next round goes on; `--list`
  marks the item as no longer whole.
- **A stop in the middle of one item.** The off file and the active-work
  gate are asked before each item, not during one: a move or a removal that
  has begun goes on, a removal up to the round's time limit.
- **A folder that is moved into an item during its removal** goes with it.
- **A disk that comes back under another number.** An item in quarantine on
  a disk that macOS attaches again under another device number is no longer
  known as the item that was moved, and stays there. Move it back by hand.
- **A power loss right after a move.** The record of a move is written to
  the disk before the move, but its folder entry is not forced there. If
  the record is lost, the item stays in quarantine without one: each round
  names it, and nothing removes it. Move it back by hand.
- **A change of the settings during a round** counts from the next round.
- **A round in watch mode that never reaches its end.** A round that its
  time limit cuts short does not count, so act mode deletes nothing. Raise
  `CLEANUP_BUDGET_SECS`, or list fewer folders.
- **A name with a control character** (a tab, a line break). `lsof` prints
  such a name in a way that cannot be read back, so the automatic cleanup
  keeps the item.
- **A disk that is completely full.** The automatic cleanup writes a record
  before it moves an item, and a line to its log for each step. With no
  space left for those, it moves nothing, and may not be able to run at
  all: free some space by hand first. Below the STOP line of `satellites
  health` it removes what waits in quarantine before the grace time is
  over, so that it rarely comes to this.
- **A clock that was wrong.** Idle time is read from the dates of the files.
  After the Mac ran with a date in the past, what was written at that time
  looks old, and the automatic cleanup can take it before its idle time is
  over: a build folder or a recording, which then waits 24 hours in
  quarantine, or a job simulator, which is deleted at once.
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
