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
  ([what to do](02-disposable-simulators.md#how-it-works)). Nothing deletes
  it for you, and nothing shuts a booted leftover down: the automatic
  cleanup takes no simulator.
- **The cleanup checks can miss work of yours.** A folder that `satellites
  cleanup` offers can still hold work that its checks do not recognize: a
  bare repository, a file that you put there by hand, or, in a Swift package
  checkout, a commit of your own that you also gave a tag (a tag counts as
  fetched) or pushed only to the checkout's own origin (that counts as
  saved, but in Xcode that origin is a copy inside the same build folder).
  That is one reason a delete by hand goes to the Trash. The automatic
  cleanup runs the same checks, and takes less: only a build folder that
  Xcode's own `info.plist` proves, with nothing at its top that Xcode does
  not put there. Deeper inside such a folder, among the files that Xcode
  wrote (in `Build`, `Index.noindex` and `SourcePackages`), it cannot tell
  a file of yours from Xcode's. What it takes in act mode can be put back
  during the grace time (24 hours; `satellites auto-cleanup --restore`),
  and can be gone for good after that: opt in only for folders that hold
  build output and nothing else.
- **Nothing is cleaned automatically until you opt in**, and then only idle
  Xcode build folders
  ([how](07-storage-cleanup.md#keep-your-disk-from-filling-up)). Build
  folders that hold only packages and logs, recordings, leftover job
  simulators, test results, test clones, worktrees and the folders of agent
  jobs stay for the report.
- **The automatic cleanup knows a build folder by the names at its top.** It
  takes one that holds only names of a fixed list there: `info.plist`,
  `Build`, `Index.noindex`, `Logs`, `SourcePackages`, `TextIndex`, Xcode's
  cache folders and a few more (`satellites auto-cleanup --help` has the
  list). That list was written from Xcode's folders as they are known, not
  checked against every Xcode: one that puts another file or folder there
  makes the automatic cleanup leave those build folders to the report, and
  its `left` lines name the entry.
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
  of its processes (`xcodebuild`, the test runners, `swift-build`, the
  compilers and `xctrace`) and by the slots: a build by another tool is not
  seen. Xcode's own build service is not among those names, because Xcode
  keeps it alive while it is idle: a build inside Xcode is seen while its
  compilers run.
- **In use is what leaves a trace.** For one item, the cleanup sees a
  process of your own user that has a file of the item open, runs in it, or
  names it on its command line. It does not see what a process of another
  user, or of root, has open. A build without such a trace that starts in
  the seconds between the last check and the move finds its build folder
  gone, and builds from zero; the folder waits in quarantine. An item that
  a tool only reads now and then counts as idle: idle means unchanged.
- **Deletes can free less than their sizes say.** APFS clones share blocks,
  and a local snapshot of Time Machine keeps deleted files for up to a day.
  The last line of a round shows the free space before and after.
- **The automatic cleanup does not rescue a disk that is full now.** What it
  moves into quarantine frees nothing until its grace time is over, however
  little space is free. Free space by hand with `satellites cleanup`. A
  heavy job that waits for disk space gives up after 6 hours
  ([the queue](03-heavy-job-queue.md#how-it-works)).
- **Act mode rests after a change, and nothing alerts you.** It deletes
  nothing until a round in watch mode has looked at each folder, to its
  end, with the cleanup settings, the protected simulators, the config file
  and the version of Satellites as they are now. The LaunchAgent in act
  mode runs no such round: run `satellites auto-cleanup` once after a
  change of a cleanup setting or of `PROTECTED_SIMS`, and after every
  update of Satellites. Until then the last line of each round, which
  `satellites status` shows, says what changed. The verdict of `satellites
  health` does not change, also when every round is skipped for days.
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
  removes a build folder from `<root>/.satellites-quarantine` only while it
  has its own record of the move, and only when every check passes again.
  A folder waits there while a process uses it, while its root is not opted
  in, and while the automatic cleanup is in watch mode, paused or removed.
  It stays there for good when something in it changed after the move, when
  it is not the folder that was moved, and when its removal began and did
  not end. `satellites status` counts those folders, and `satellites
  auto-cleanup --list` says where each one is, and which ones are kept: put
  one back with `--restore`, or delete it there by hand. If you delete
  `~/.cache/satellites`, the records are gone: move the folders back by
  hand.
- **A removal that stops halfway.** A removal starts only after its record
  says so, on the disk, and it is not cut by the time limit of the round or
  by TERM. A file that cannot be removed (a locked file, a folder without
  write permission), a kill, a crash or a power loss still stops it. launchd
  kills a job that it stops after 20 seconds: at a logout, and when
  `satellites setup` changes the mode, a removal that takes longer is cut.
  What is left then stays in quarantine for good: the automatic cleanup
  never goes on with it, because it could not tell what is new in it.
  `--list` marks it, and `--restore` puts back what is left (exit 1: it is
  not whole). Delete it there by hand when you do not want it back.
- **A stop in the middle of one item.** The off file and the active-work
  gate are asked before each item, not during one: a move or a removal that
  has begun goes on. A removal gets the round's time limit once more for
  itself; one that still runs after that is stopped, and what is left
  stays.
- **A folder that is moved into an item during its removal** goes with it.
  One that is moved out of it at that moment can still lose what it holds.
- **A root that is replaced, or a disk that comes back under another
  number.** A folder in quarantine is known by its root's device and inode.
  When another folder is at the root's path, or macOS attaches the disk
  under another device number, nothing is removed and nothing is put back
  there, and the record stays: each round, `--list` and `--restore` say so.
  Move the folder back by hand, and delete the record that those lines name
  once the folder is gone for good.
- **A power loss during a round.** The record of a move, and the record
  that a removal begins, are forced to the disk before the move or the
  removal. After a power loss a build folder is at its path, or in
  quarantine with its record; a removal that had begun is not taken up
  again.
- **A change of the settings during a round** counts from the next round.
- **A round in watch mode that never reaches its end.** A round that its
  time limit cuts short does not count, so act mode deletes nothing. Raise
  `CLEANUP_BUDGET_SECS`, or list fewer folders.
- **A name with a control character** (a tab, a line break). `lsof` prints
  such a name in a way that cannot be read back, so the item counts as in
  use: the report and the automatic cleanup keep it.
- **A command that starts at the moment of a move.** Right after a move the
  automatic cleanup looks for a process that names the build folder's old
  path, and puts the folder back when it finds one. A command that started
  in that moment and names the folder only by a relative path is not found
  then: the folder stays in quarantine, and the command finds it gone. So
  does a job that takes a slot while a round reads a large build folder:
  the gate is asked before those checks, not once more before the move.
- **A disk that does not answer** (a network disk that is gone). `lsof` and
  the look at a folder on it hang. The round then ends with exit 20 or at
  its time limit, or waits for the disk; it deletes nothing meanwhile. Keep
  the build-folder roots on local disks.
- **A build-folder root on an external disk.** macOS may keep a background
  job out of it, as it does for Documents: the log of the automatic cleanup
  then says that it cannot read the folder. This is not verified.
- **A log that fails right after a move or a removal.** That step is done,
  and its line is missing: the round ends there with exit 1, and the folder
  that was moved is in quarantine with its record.
- **A disk that is completely full.** The automatic cleanup writes a record
  to the disk before it moves a build folder and before it removes one, and
  a line to its log for each step. With no space left for those, it moves
  and removes nothing, and may not be able to run at all: free some space
  by hand first.
- **A clock that was wrong, or that jumps.** Idle time is read from the
  dates of the files. After the Mac ran with a date in the past, what was
  written at that time looks old, and the automatic cleanup can move it
  into quarantine before its idle time is over. The time before which a
  folder in quarantine is not removed is a time of the clock too: a clock
  that jumps forward ends the grace time early.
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
