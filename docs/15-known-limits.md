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
commands, one `job-sim run`, `setup` twice, one round of the automatic
cleanup that launchd starts (it must delete one aged build folder from
`satellites build-folder`, keep the folder next to it, and end with exit 0)
and `undo --apply` with the real `launchctl`, and `xcodebuild -version`
through the build lock. One run by
hand on one Mac, with version 0.1.0, also covered a slim job simulator and the
time and memory limits of `capped-run`.

Four tools are **experimental**, because no test has run them for real, or
not for long:

- **The fast test plan** reads Swift as text. It can put a logic test class
  in the UI group, which the fast plan skips, so run your full suite before
  you merge ([what to check](05-fast-test-plan.md#pitfalls)).
- **`test-change`** has not run with a real project.
- **The build lock** has not held a slot for a real build
  (`xcodebuild -version` takes none).
- **The automatic cleanup** has had no long run on a real Mac. Its tests use
  a fake home folder and stub commands, and the install check lets launchd
  run one round of it.

Nor have these run on a real Mac: `satellites cleanup delete` into the real
Trash, memguard in acting mode as a LaunchAgent, a round of the automatic
cleanup (`auto-cleanup`) that deletes the output of a real build or a real
test clone, and `setup --time-machine` with the real `tmutil`. No real build has
shown that the `.satellites-build` file stays in its build folder through
every kind of build; where a build removes it, that folder is no longer
cleaned automatically, and `satellites build-folder` says so.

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
  cleanup deletes it then, but only when it is shut down: nothing shuts a
  booted leftover down for you. And it deletes none while a symlink leads
  to the folder of the simulators (`~/Library/Developer/CoreSimulator/Devices`).
- **The cleanup checks can miss work of yours.** A folder that `satellites
  cleanup` offers can still hold work that its checks do not recognize: a
  bare repository, a file that you put there by hand, or, in a Swift package
  checkout, a commit of your own that you also gave a tag (a tag counts as
  fetched) or pushed only to the checkout's own origin (that counts as
  saved, but in Xcode that origin is a copy inside the same build folder).
  That is one reason a delete by hand goes to the Trash.
- **Nothing is cleaned automatically until you opt in**, and then only what
  Satellites itself made: its build folders and leftover job simulators
  ([how](07-storage-cleanup.md#keep-your-disk-from-filling-up)). A second
  opt-in adds Xcode's own DerivedData and test clones. Worktrees,
  recordings and every other folder stay for the report.
- **The automatic cleanup does not judge a folder by what it holds.** It
  deletes a build folder because Satellites made it, and for no other
  reason (it looks for one thing, an Xcode archive, and keeps that folder).
  So a file that you saved in such a folder goes with it, and so does a
  repository or a worktree that you put there, and a Swift package checkout
  that you edited in place. It does not go to the Trash. Xcode's "Delete
  Derived Data" deletes the same without a check, and no check can tell
  whether someone still wants a file. With `--xcode-caches` the same holds
  for every folder in Xcode's DerivedData. Keep your work in a checkout,
  never in a build folder.
- **Only a folder that Satellites got empty is cleaned automatically**
  (the second opt-in aside). A build folder that was there before (the
  folders that `~/.derived` held before this version), one that an agent
  names itself, and a copy of a build folder (a restore from a backup) have
  no `.satellites-build` file of their own, and stay for the report. Agents
  get a folder that is cleaned from `satellites build-folder` or
  `test-change`.
- **A build that Satellites did not start holds no lock.** `test-change`,
  and `xcodebuild` through the build lock, lock their build folder. A build
  that starts another way (Xcode itself, `xcrun xcodebuild`, a Mac without
  the build lock, an `xcodebuild` that runs on after its `test-change` was
  killed) is seen by its open files and its command line, and by the idle
  time, which starts anew each time `satellites build-folder` hands the
  folder out. If such a build starts more than 72 hours (6 on a nearly full
  disk) after that, in the seconds between a round's look for open files
  and its delete, it fails or builds from zero: run it again. The same
  holds for a build in Xcode's DerivedData, and for a test run that boots a
  clone in the seconds between a round's last look at it and its delete.
- **In use is read from `lsof` and `ps`, as your user.** A file that a
  process of another user has open is not seen; its command line is, but a
  relative path in it is not resolved. A path that a command line builds
  in another way (with a variable, or with `\` before a space) is not seen.
- **A process that only names a folder must name it as the kernel or the
  setting does.** One that names it another way (through
  `/System/Volumes/Data`, in the other Unicode form), and has no file open
  in it, is not seen.
- **A build folder whose path `lsof` prints in another form is never
  cleaned automatically**: one with a backslash, a tab, or a character that
  `lsof` takes for unprintable, in its name or in the name of a folder
  above it. Each round names it in a `kept` line.
- **The automatic cleanup defends against accidents, not against intent.**
  It follows no symlink and enters no other disk. A process of your own
  user that swaps a folder on purpose, between the check and the rename, is
  not its case.
- **Recordings are known by the names that xctrace writes.** A `.trace`
  document counts only with `form.template` or a `.run` folder at its top, and
  a raw recording only as `instruments*.ktrace`. A recording of another tool,
  or of an Xcode that writes other names, is kept, and the report says why.
- **The disk line of the heavy-job queue reads one disk:** the one that
  holds your home folder. A build that writes to another disk does not wait
  for that disk. It reads the free space as `df` shows it, without the
  space that macOS could still clear by itself.
- **Deletes can free less than their sizes say.** APFS clones share blocks,
  and a local snapshot of Time Machine keeps deleted files for up to a day.
  On a nearly full disk the automatic cleanup then deletes every build
  folder of its own that was idle 6 hours, and gains little. And no cleanup
  helps when the work in progress is larger than the disk: `heavy-slot`
  then holds new jobs back.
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
- **A folder named `.satellites-deleting-<16 hex digits>`.** The automatic
  cleanup renames a folder to such a hidden name before it removes it. One
  stays behind when a round dies, or when a file in it cannot be removed (a
  locked file): the next round tries again while the folder still holds its
  `.satellites-build` file, and the log names it in a line that starts with
  `failed`. One also stays when the shared build folder is moved away in
  that instant. A folder with such a name that is locked, in use or holds an
  Xcode archive by then, or that has no such file, is not removed: the log
  names it in a `kept` line, and you delete it by hand, after a look. If
  you switch the automatic cleanup off, or take `--xcode-caches` back,
  nothing removes such a folder in that place anymore.
- **A build that waits for the cleanup.** While a round looks at a build
  folder of Satellites that is old enough to go (it locks the folder for
  that, also without `--apply`), a build of Satellites that wants that
  folder waits, at most a minute. After that it runs without the lock on
  the folder. The round sees that the folder was handed out, and keeps it.
- **A disk that gets another device number.** The `.satellites-build` file
  names its folder by device and inode. If macOS gives the disk another
  device number after a restart or an update, the folders that were marked
  before are no longer cleaned automatically: `satellites build-folder`
  says so for each (its line names another cause: a folder that held
  something before), and `satellites cleanup` offers them. Delete such a
  folder, with its hidden file: `satellites build-folder` then makes a new
  one, with a new file.
- **A simulator that you protect while a round deletes test clones.** The
  round reads `PROTECTED_SIMS` again right before each delete, after
  simctl's last list. A line that you add in the instant after that read
  comes too late for that one clone.
- **A disk so full that the cleanup's log takes no line.** The round
  deletes all the same, because that frees the space, and ends with exit 1:
  `satellites status` shows that, but the lines of that round are lost.
- **A disk that does not answer.** A round of the automatic cleanup reads
  every file of the folders that it looks at, and has no time limit of its
  own. On a mount that hangs, it hangs too, and launchd starts no other
  round meanwhile.
- **Two rounds at the same time.** launchd runs one round at a time. A
  round that you start by hand meanwhile keeps a folder that the other one
  is removing, because it is locked, and says so.
- **A clock that was wrong.** Idle time is read from the dates of the files.
  After the Mac ran with a date in the past, build output from that time
  looks old, and the automatic cleanup can delete a build folder of its own
  before its idle time is over. Only build output is lost.
- **A LaunchAgent whose file was deleted by hand.** `satellites status` reads
  the files, so it says "not installed" while the job still runs, and
  `satellites build-folder` and the preview answer as if no cleanup were
  installed. `satellites undo --apply` stops the job.
- **A LaunchAgent file that was changed by hand.** `setup --no-auto-cleanup`
  and `undo --apply` stop its job and keep the file, so macOS loads it
  again at the next login: remove the file, then run the command again.
  The same holds for a symlink in its place, also one to nothing.
- **Two first builds in one new build folder at the same moment**, or one
  that is killed in the instant it marks the folder, can leave it without a
  valid `.satellites-build` file: `satellites build-folder` then says that
  it is not cleaned.
- **A file that appears in a folder while a round removes it** leaves the
  rest under its hidden name, without the `.satellites-build` file: the log
  names it in a `kept` line, and you delete it by hand.
- **A folder of another user inside a build folder** (a build with `sudo`)
  goes with the build folder when you may remove what it holds. Else the
  round fails on it every hour, with a line in its log, until you remove it.
- **A disk that ignores ownership** shows every folder as yours, so the
  automatic cleanup cannot tell another user's folder there.
- **A setup that runs more often than once an hour** reloads the
  LaunchAgent each time, which can start its hour anew: then no round runs.
- **A test clone that is used, but not booted, while simctl lists the
  testing set for the last time** is deleted all the same.
- **Records of job-sim that cannot be listed** (`~/.cache/satellites/sims`
  without read permission, or with a symlink in its place or in the place
  of a folder above it, up to your home folder) look like no records: a
  round then deletes no leftover simulator, and says nothing. `job-sim run`
  makes no simulator then. A `SATELLITES_STATE_DIR` outside your home
  folder must be a path without any symlink (so not one in `/tmp`).
  `simslim-guard` still reads a record through such a symlink.
- **A state folder under `/tmp` or `/var` is refused.** macOS makes those
  two names symlinks (to `/private/tmp` and `/private/var`), and job-sim
  keeps no record through a symlink: with such a `SATELLITES_STATE_DIR`,
  `job-sim run` makes no simulator. Name the folder by its real path.
- **A record of job-sim that is not text** fails that part of a round, and
  stops `satellites cleanup` and `job-sim list` with an error: remove it.
- **The preview has no line for a folder that it will never delete**, such
  as a build folder without a `.satellites-build` file: `satellites
  cleanup` lists those.
- **A tool that hangs and leaves its output open** (`simctl`, `lsof`,
  `job-sim`) can make a round wait longer than the time limit of that call.
- **A log that would move to a pipe.** If `auto-cleanup.log.1` is a pipe, or
  a symlink to one, the round that wants to move its full log there hangs.
- **An empty folder for every checkout.** The empty folder that a round
  leaves where it deleted a build folder is never deleted, so `~/.derived`
  gathers one for each checkout that ever built: remove them by hand.
- **Old results in a build folder that stays in use.** `test-change`
  results go only with their whole build folder, so they pile up in a
  checkout that builds every day: `satellites cleanup` lists the idle ones.
- **A round without an option for Xcode's caches reads the LaunchAgent's
  files.** While the cleanup is installed, `satellites auto-cleanup` uses
  the config file and the state folder that the LaunchAgent's file names.
  When your shell names other ones, its first line says so, its last line
  prints no command, and `--apply` deletes nothing.
- **`PROTECTED_SIMS` of your shell protects only in rounds that you start
  there.** The LaunchAgent reads its config file alone: save a protection
  with `satellites setup --protect <UDID>`.
- **The preview leaves out what only your shell protects.** Its first
  line calls the list the LaunchAgent's next round, but a simulator that
  only `PROTECTED_SIMS` of your shell names is not in it, and `satellites
  status` shows it as protected. The LaunchAgent's own round does not
  keep it.
- **A LaunchAgent that was not loaded again after its config path
  changed.** The preview reads the paths in the LaunchAgent's file; the
  job that launchd still has loaded reads the old ones until `satellites
  setup` loads the file.
- **Two config files in one folder share one record of setup.** The
  opt-in to the automatic cleanup holds for the file that it was given
  with. A setup with a config file in another folder has no record of the
  cleanup: it leaves it alone, and its `--auto-cleanup` and
  `--no-auto-cleanup` fail with a line that says so.
- **A first setup with a second config file next to the first one** (a
  `SATELLITES_CONFIG` in the same folder that is not there yet) stops the
  automatic cleanup, as if its own config file were gone. That file is
  intact: opt in again with it (`satellites setup --auto-cleanup`).
- **The opt-in holds for the path of the config file, also when a symlink
  is at that path** (a config profile that you switch). A plain setup
  through a symlink to the config file writes the symlink's path into the
  LaunchAgent. Once the symlink leads to another file, the hourly round
  reads that file, with its protected simulators, and nothing asks for a
  new opt-in.
- **A shared build folder that is not there yet**, or that is a file or a
  symlink to nothing, gets no line from setup and status that nothing will
  be cleaned in it: `satellites build-folder` says so once it is there.
- **`satellites build-folder` in a checkout whose own folder was deleted**
  gives every such checkout the same build folder.
- **A `CLEANUP_TRACE_ROOTS` entry that names the shared build folder in
  another letter case** is not recognized as that folder, and the report
  offers the recordings inside it.
- **"The oldest first" can go by the hand-out date.** On a nearly full disk,
  a folder that was handed out less than 72 hours ago is put in order by
  that date, not by its newest file: one idle 7 hours can go before one
  idle 30 hours.
- **A folder of yours that a round cannot open or read** (one without read
  permission, in the shared build folder or inside a build folder) fails
  that round every hour, with a `failed` line in its log, until you change
  its mode or remove it. So does a build folder with folders more than
  about 250 deep, under launchd's limit of open files.
- **On a full disk the empty folder can be missing** where a round deleted
  a build folder, or be there without its `.satellites-build` file, without
  a word. A build that kept the path then builds in a folder that is not
  cleaned: `satellites build-folder` says so.
- **A disk that is mounted at the shared build folder** is cleaned like
  that folder: the look for another disk starts in the folders below it.
  At Xcode's DerivedData, or at a folder of the simulators, such a disk
  stops the cleanup there, and the round says so.
- **A build folder deeper in Xcode's DerivedData** (a `DERIVED_DATA_ROOT`
  inside it) goes only with the whole folder that holds it, once nothing in
  that folder changed for 72 hours, and only with the second opt-in.
- **Idle time is clock time.** After the Mac was off or asleep for 72
  hours, the first round deletes every build folder of Satellites. On a
  disk that stays below the LOW-DISK line, each one that was idle 6 hours
  goes, every hour.
- **The log repeats itself.** A folder that a round keeps for a lasting
  reason (an Xcode archive in it) gets its `kept` line in the log every
  hour; a build folder that is locked gets no line at all.
- **A shared build folder on a removable or a network disk** has had no
  test: macOS may ask for permission there, or keep the LaunchAgent out.
- **Sizes count a file with two names twice.** The size in a `deleted`
  line adds up every name of a hard-linked file.
- **A simulator whose data simctl keeps in another place than its folder**
  is judged by its folder in the folder of the simulators alone.
- **A folder of the simulators that is swapped during a round.** A round
  checks that folder first; simctl deletes by UDID a moment later, wherever
  the folder is by then.
- **A build that writes into the empty folder in the instant before it
  gets its `.satellites-build` file** makes a folder that holds something
  older than its file. It is still a folder that Satellites made.
- **A symlink deeper in a simulator's folder that leads out of it** is not
  followed, and what it leads to is not looked at. Only a `data` folder
  that is such a symlink keeps the simulator.
- **Xcode's testing set behind a symlink.** A round deletes no clone there,
  but it asks `simctl` for the list first, and `simctl` follows the symlink.
- **A simulator of Xcode's testing set cannot be protected with `setup
  --protect`**, which looks in the default set. Listed by hand in
  `PROTECTED_SIMS`, it is kept, but the active-work gate stays UNCERTAIN.
- **A shared build folder behind a symlink, or inside Xcode's DerivedData,
  which setup makes.** Setup's line says that `satellites cleanup` may
  suggest deletes in it, but setup writes no `.satellites-root` file there:
  the report suggests none, and no round cleans it as a shared build
  folder. One inside Xcode's DerivedData still goes with the second
  opt-in, with the whole folder that holds it.
- **A build folder in Xcode's DerivedData that is a symlink.** `satellites
  build-folder` says that the second opt-in deletes it, but every round
  keeps a symlink.
- **A setup that adopts the shared build folder has no note for the other
  folders** in which nothing is cleaned (the simulators or Xcode's folders
  behind a symlink): `satellites status` has those lines.
- **A shared build folder that setup cannot write to.** The step that
  adopts it fails, and the LaunchAgent is installed all the same:
  `satellites status` says that nothing is cleaned there.
- **A LaunchAgent that setup refuses.** Its note can still say that `setup
  --auto-cleanup` adopts the shared build folder: fix what the `FAILED`
  line names first.
- **The dry run of setup does not read the settings and the log of the
  automatic cleanup.** The run itself does, and can refuse the LaunchAgent
  where the dry run showed the step.
- **`setup --agents auto-cleanup`, run again, prints no opt-in line and
  adopts no folder**: use `setup --auto-cleanup`.
- **`--xcode-caches` with `--agents <list>`** needs `auto-cleanup` in the
  list, also when it is installed: else setup says that it is not.
- **A watch-mode LaunchAgent of an unreleased version** is one that deletes
  in the words of `satellites status`. It deletes nothing, and setup never
  makes it one that does without the opt-in.
- **`test-change` does not say when its build folder is not cleaned.**
  `satellites build-folder`, run in the checkout, says so.
- **`satellites build-folder` that waited a minute for a lock in vain**
  prints the folder, and nothing about whether it is cleaned.
- **A build through the build lock in the instant a round moves its folder
  away** can make the folder anew before the round leaves its empty one:
  that folder is not cleaned, and `satellites build-folder` says so.
- **The date of now can be written through a symlink**, if one takes the
  place of the `.satellites-build` file in the instant after its check.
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
