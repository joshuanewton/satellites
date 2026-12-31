# Known limits

Satellites is an alpha.

## What is tested, and what is not

The tests use a fake home folder and stub commands for `simctl`, `launchctl`,
`tmutil` and `xcodebuild`. CI runs them on two GitHub runners, `macos-15` and
`macos-latest` (GitHub's default macOS image, which is not always its newest
one), for every pull request and every push to `main`. No other version of
macOS is tested.

One check uses real tools. For every pull request and every push to `main`,
the install check runs on a clean `macos-latest` runner: the read-only
commands, the report of `satellites hidden-space` as text and as JSON, one
`job-sim run`, `setup` twice, one round of the automatic
cleanup that launchd starts (it must keep the build output of a build
folder from `satellites build-folder` whose files `touch` dated years back,
leave the folder next to it alone, delete nothing, and end with exit 0; a
dry run that reads the ctime of a file as its mtime, as the tests do, must
name that build folder)
and `undo --apply` with the real `launchctl`, and `xcodebuild -version`
through the build lock. One run by
hand on one Mac, with version 0.1.0, also covered a slim job simulator and the
time and memory limits of `capped-run`.

`satellites hidden-space` reads what five tools of macOS print (`df`,
`symbolscache`, `lsof`, `ps` and `sysctl`), and Apple does not document what
`symbolscache` prints. Its tests give it made-up text through stand-ins for
those tools, and one test reads the real `lsof` and `ps` on three harmless
processes. No test has a real process in exit: the tests give that state
through the stand-in for `ps`, and one check by hand had such a process
([what was measured](16-hidden-disk-space.md#what-was-measured-on-one-mac)).
The real tools were read on one Mac, with macOS 27.2.1, where
the disk and each reading had their numbers. On the `macos-latest` runner
the install check asks for exit 0 and for JSON with the disk and the three
readings, and for no number: it passes when a reading is unknown there.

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
  run one round of it, which deletes nothing there: `touch` cannot make the
  ctime of a file old, so the build output that the check makes is not idle.
  The eight folders that it deletes in a build folder
  are named after what Xcode writes there; the tests make folders of those
  names themselves, so no test has shown them against the build folder of
  a real build, and how much of such a folder they hold has not been
  measured. Its list of checkouts has had no run on the checkouts of a
  real project. The tests run it on repositories that they make
  themselves, with the one `git` of the Mac that runs them: an older `git`
  (2.36 is the oldest that it takes) has had no test. What version 0.5.0
  added to it, `KEEP_FREE_GB` and the folders that you list
  (`AUTO_CLEANUP_BUILD_ROOTS`), has run in those tests only. The tests fake
  the free space of the disk, and they fake the ctime of a file as its
  mtime; two tests run a round with the real ctime, one of them the step of
  the install check.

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
  (`CLEANUP_SIM_IDLE_DAYS`;
  [what to do](02-disposable-simulators.md#how-it-works)). The automatic
  cleanup deletes it then, with that command (so that setting is its idle
  time too), but only when it is shut down: nothing shuts a
  booted leftover down for you. And it deletes none while a symlink leads
  to the folder of the simulators (`~/Library/Developer/CoreSimulator/Devices`).
- **The report tells git data by its name, and looks for nothing else of
  yours.** A folder that `satellites cleanup` offers holds no entry named
  `.git`, no folder with both `HEAD` and `objects`, and no folder in any
  folder of `SourcePackages` (the sources of a package: a checkout
  without its `.git`, a package from a registry). That rule names no
  folder for a registry: no real build has shown where Xcode keeps such
  a package.
  It can still hold work that those names do not show: a file that you put
  there by hand, or git data in another shape (a folder of git objects
  without a `HEAD` next to it, a bundle, a patch file). That is one reason
  a delete by hand goes to the Trash. The automatic cleanup looks for the
  same names in the eight folders that it deletes (next items).
- **The report looks twice, and the second look takes time too.** It
  looks into a folder, lists the processes, measures the folder, and looks
  once more right before the `would-delete` line; `satellites cleanup
  delete` looks a third time right before the move to the Trash. Each look
  reads every file of the folder. Git data that arrives in a folder that
  the last look has passed already, or in the instant between that look
  and the move, goes to the Trash with it: put the folder back with the
  command that the delete prints.
- **The report offers no build folder with fetched packages in it.** The
  checkouts and the repositories of the Swift packages that Xcode fetched
  are git data, so such a build folder is only listed, with its size, also
  when nobody ever worked in a package checkout: no look at names can tell
  that, and git is not asked. The same holds for one with a package from
  a registry, whose sources hold no git data. You delete it by hand,
  after a look. The report offers no folder and no recording in a root
  that lies inside a git checkout either: so none in your home folder
  while that itself holds a `.git`. A leftover job simulator still gets
  its line then, with its `job-sim delete` command.
- **Nothing is cleaned automatically until you opt in**, and then only
  build output in what Satellites itself made: eight folders in its build
  folders, and leftover job simulators
  ([how](07-storage-cleanup.md#keep-your-disk-from-filling-up)). A second
  opt-in adds the same folders in Xcode's own DerivedData, and test clones.
  A folder that you list in the config file adds the build folders directly
  in it (`AUTO_CLEANUP_BUILD_ROOTS`), and `KEEP_FREE_GB` shortens the wait
  of a build folder while less than that is free: the installed cleanup
  reads both at its next round, with no new opt-in at setup.
  Worktrees, recordings and every other folder stay for the report. No
  opt-in and no setting makes the automatic cleanup remove a worktree: it
  lists them, with what each one holds, and a person decides
  ([how](07-storage-cleanup.md#see-what-the-checkouts-of-your-agents-hold),
  [why](#why-the-automatic-cleanup-removes-no-checkout)).
- **The automatic cleanup deletes eight folders by their names, and looks
  in them for git data, Xcode archives and a second build folder only.** A
  file that you saved inside one of them (`Build/Products`,
  `Build/Intermediates.noindex`, `Index.noindex`, the four cache folders,
  `SDKExplicitPrecompiledModules`),
  in no repository, goes with it, and does not go to the Trash. Xcode's
  "Clean Build Folder" deletes the same without a check, and no check can
  tell whether someone still wants a file. A command-line tool that you
  run from Xcode is such a case: it works in a folder of `Build/Products`
  unless its scheme names another working directory, so what it writes by
  a relative path lands in a part (Xcode is known for this; no test here
  has shown it). The look knows git data by three names: an entry named
  `.git`, and a folder that holds both `HEAD` and `objects`. Git data in
  another shape goes with its part: a folder of git objects without a
  `HEAD` next to it, a bundle or a patch file. With `--xcode-caches` the
  same holds for the folders of Xcode's DerivedData, and with
  `AUTO_CLEANUP_BUILD_ROOTS` for the build folders in the folders that you
  listed. Keep your work in a checkout of its own, never in a build
  folder.
- **With `KEEP_FREE_GB` such a file goes sooner.** A build folder of your
  agents is then cleaned after 1 to 24 idle hours while less than that is
  free, not after 72. What someone
  saved in one of the eight folders has that much less time: the result of
  a test that was told to write there (`xcodebuild -resultBundlePath`), a
  recording, an exported app, a log that an agent wrote next to the
  products. A round looks for none of these. Xcode's own DerivedData,
  where a tool that you run from Xcode writes, keeps its 72 hours.
- **A build folder in a listed folder is told by Xcode's `info.plist`
  alone.** In a folder of `AUTO_CLEANUP_BUILD_ROOTS`, every folder
  directly in it that holds a property list `info.plist` with a
  `WorkspacePath` is a build folder to a round, whoever made it: also a
  copy of a build folder that you keep there, and a folder into which
  someone copied that file. The eight folders in it go by their names.
  Such a folder has no `.satellites-build` file, so a build in it holds no
  lock, and no date says that it was handed out ("A build that Satellites
  did not start holds no lock", below). A
  folder deeper in the listed folder is not looked at: build folders
  that are named after a branch with a slash in its name (`feature/login`)
  are never cleaned automatically. Listing `<folder>/feature` too does not
  change that: two listed folders of which one lies in the other are both
  refused, and nothing in either is cleaned. Name such build folders
  without a slash (`feature-login`). A build folder
  whose `info.plist` cannot be read gets a line that starts with `failed`,
  and a folder that is listed twice is looked at once, under the first
  spelling that is not refused.
- **A build folder inside a part is told by four names.** A round keeps a
  part that holds Xcode's `info.plist` (a property list with a
  `WorkspacePath`), a folder `SourcePackages`, a folder
  `test-change-runs` or a `.satellites-run` file: what a build leaves in a
  build folder that someone named for it. An `info.plist` that a round
  does not examine counts as Xcode's: one of over 1 MB, and one that is
  folded deeper than its Python follows (some hundreds of lists inside
  each other). A build folder inside a part
  that holds none of the four goes with the part: one of an app without
  packages that `xcodebuild` built alone, if that Xcode writes no
  `info.plist` into a folder that it gets with `-derivedDataPath` (no test
  has shown which do). Its own `Build` and `Logs` folders are no sign: a
  `Build` folder is also what Xcode is known to keep inside its index. And
  no real build has shown that Xcode writes none of these four names into
  a part by itself: where one does, that build folder is never cleaned,
  and each round says why in a `kept` line.
- **The eight names are fixed.** A round deletes a folder of one of these
  names in a build folder, whoever made it, and no folder of another name.
  Build output that an Xcode writes under another name (an older one keeps
  its index in `Index`) stays, and so does everything that another tool
  builds there (`swift build --build-path`). The eighth name,
  `SDKExplicitPrecompiledModules`, was seen on one Mac, in build folders
  that were named for a build: 10 of the 16 that were looked at held it,
  with 0.3 to 0.6 GB in each. No build has
  shown what an Xcode keeps under that name at the top of its own
  DerivedData, so a folder of that name there stays, also with
  `--xcode-caches`.
- **A cleaned build folder is not empty.** Its `SourcePackages` (the
  packages that Xcode fetched, with their repositories), its `Logs`, the
  results of `test-change`, Xcode's `info.plist` and the folder itself
  stay, for every checkout that ever built. No round removes them, so the
  disk can still fill up with them: `satellites cleanup` lists an idle
  build folder, and offers it for the Trash when it holds no git data and
  is still Xcode build output to its checks. It looks in the shared build
  folder and in the folders of `CLEANUP_DERIVED_ROOTS`, not in the ones of
  `AUTO_CLEANUP_BUILD_ROOTS`: list such a folder in both. With the packages that Xcode
  fetched in it, it holds git data, and you delete it by hand, after a
  look. And what a round leaves is Xcode build output only with Xcode's
  `info.plist` (with a `WorkspacePath`) in it: without that file the
  report keeps the folder,
  because of the empty `Build` folder in it, and you delete it by hand. No
  test has shown that every Xcode writes that file into a folder that it
  gets with `-derivedDataPath`. How much space the eight parts hold, and
  how much stays, has not been measured: it depends on the app and its
  packages. Measure your own with `du -sh "$(satellites build-folder)"/*`.
- **A build folder with git data in a part, or inside a git checkout, is
  never cleaned automatically.** One `.git`, one folder with `HEAD` and
  `objects`, one Xcode archive, or one build folder (one of Satellites,
  with its `.satellites-build` or `.satellites-root` file, or one that
  nobody marked, by the four names above) in one of the eight
  parts keeps every part of that build folder. So does a `.git` at the
  top of the build folder, in its `Build` folder (also for the parts next
  to `Build`), in the shared build
  folder, or in a folder above that one, up to your home folder, also
  one that appears while a round looks at the folder. So while your home
  folder itself holds a `.git` (a repository for your settings files),
  nothing is cleaned in a shared build folder inside it, and nothing in
  Xcode's DerivedData: every round, `satellites status` and `satellites
  build-folder` say so. A folder that cannot be read keeps its build
  folder too, and so does an `info.plist` in a part that cannot be read,
  each with a line that starts with `failed`. Every round names
  such a folder, with the `.git` that keeps it. Take that out of the
  folder, or delete the folder by hand, after a look.
- **A `.git` above your home folder is not looked for.** For a build folder
  inside your home folder, the look for a checkout above it ends at the
  home folder (for one outside, it goes up to `/`). A repository in
  `/Users` or in `/` that held files of a build folder would not keep it.
- **In the shared build folder, only a folder that Satellites got empty
  is cleaned automatically.** A build folder that was there before (the
  folders that `~/.derived` held before this version), one that an agent
  names itself there, and a copy of a build folder (a restore from a
  backup) have no `.satellites-build` file of their own, and stay for the
  report. `AUTO_CLEANUP_BUILD_ROOTS` does not take the shared build folder,
  or a folder in it: to have such folders cleaned, set `DERIVED_DATA_ROOT`
  to a different folder, and list the old one in
  `AUTO_CLEANUP_BUILD_ROOTS`. Agents get a folder that is
  cleaned from `satellites build-folder` or `test-change`, or by building
  in a folder that you listed. (The second opt-in cleans the folders of
  Xcode's own DerivedData.)
- **A build that Satellites did not start holds no lock.** `test-change`,
  and `xcodebuild` through the build lock, lock their build folder. A build
  that starts another way (Xcode itself, `xcrun xcodebuild`, a Mac without
  the build lock, an `xcodebuild` that runs on after its `test-change` was
  killed) is seen by its open files and its command line, and by the idle
  time, which starts anew each time `satellites build-folder` hands the
  folder out. A round asks for the open files and the command lines
  twice: before it renames the parts, and once more when they have their
  hidden names (it then puts them back). The dates of all files in the
  build folder it reads twice: before the first of those two looks, and
  right before the first rename; the dates in a part once more in each
  look under its hidden name, the last one right before its removal. A file that such a build writes into a
  part before that last look keeps the parts: they go back under their
  own names. One that it writes there after that look, in the moment
  before the removal or during it, goes with the part. That moment is not
  short: for a part of 20,000 files, on one Mac, the last look took 0.1
  seconds and the removal 0.7 to 3.4 seconds. What changes between the
  look right before the first rename and that rename (a log that a build
  writes outside the parts, Xcode's `info.plist` that is removed, space
  that comes free) is not seen: the parts go. If such a build
  starts more than 72
  hours (6 on a nearly full disk) after the folder was handed out, in the
  seconds after that second look, it finds its build output gone, and
  fails or builds from zero: run it again. And one that starts between
  the two looks can fail in the
  moment in which the parts are away. The same holds for a build in
  Xcode's DerivedData, and for a test run that boots a clone in the
  seconds between a round's last look at it and its delete. It holds for
  every build in a folder that you listed: no such build holds a lock,
  and the folder is never handed out. With `KEEP_FREE_GB` the time is 1
  to 24 hours while less is free: a build folder that is used every few
  hours is then a folder that a round cleans between two builds, and each such
  round has those seconds. A build that starts in the fraction of a
  second between the second listing of open files (`lsof`) and the second
  listing of command lines (`ps`), and names its build folder by a
  relative path, is not seen there: no listing shows yet the folder that
  it works in. If it is the first build in that folder, its build output
  goes.
- **In use is read from `lsof` and `ps`, as your user.** A file that a
  process of another user has open is not seen; its command line is, but a
  relative path in it is not resolved. A path that a command line builds
  in another way is not seen: with a variable (`cd $HOME/folder` is not
  read as `cd ~/folder` is), with `\` before a space, or with quotes
  inside it (`~/folder/"name"`). A name is read up to each space, quote or
  operator that follows it, within 1024 characters of where it starts (the
  longest path that macOS takes): a relative name that is longer than that
  as written (with many `../` in it) is not seen. Where a command line
  does not show which word is the name, each one counts: a word that is
  the name of a build folder, from the folder in which its process works,
  keeps that folder, whatever it means to the process (`python3 -u
  worker.py`, run in a listed folder, keeps a build folder named `-u`
  there).
- **A process that only names a folder must name it as the kernel or the
  setting does.** One that names it another way (through
  `/System/Volumes/Data`, in the other Unicode form, through a symlink to a
  folder above it), and has no file open in it, is not seen. In a folder
  that you listed even a build through the build lock of Satellites holds
  no lock (its build folder has no `.satellites-build` file): while such a
  build has no file open yet, and names its folder through a symlink, a
  round can delete its build output.
- **A build folder whose path `lsof` prints in another form is never
  cleaned automatically**: one with a backslash, a tab, or a character that
  `lsof` takes for unprintable, in its name or in the name of a folder
  above it. Each round names it in a `kept` line.
- **The report does not know every such name.** `satellites cleanup` and
  `satellites job-sim delete` count a folder as in use when its path holds
  a backslash or an ASCII control character (a tab), because `lsof` prints
  those in another form. They do not know the other characters that `lsof`
  prints in another form, such as the control characters above ASCII
  (U+0080 to U+009F): a file that a process has open in a folder with such
  a name is not seen, and the folder can get a `would-delete` line while
  it is in use. A round of the automatic cleanup holds each folder open
  and looks for it in the listing, so it keeps such a folder (previous
  item).
- **The automatic cleanup defends against accidents, not against intent.**
  It follows no symlink and enters no other disk, and right before each
  rename and each removal it asks whether a folder on the way was moved or
  replaced, or a `.git` was made above the part, since its looks: before a
  removal once more after its last look into the part. A
  process of your own user that swaps a folder on purpose, in the instant
  between that question and the rename, is not its case. Nor is a
  repository that was put into a part under names that the look does not
  know, or a move or a `.git` that comes while a part is being removed:
  the removal of a large part takes minutes, and asks nothing more.
- **The list of checkouts is a look at one moment.** The file that the
  LaunchAgent writes can be an hour old. A thread that comes back to its
  checkout after that, and commits or changes a file there, still has the
  line of before in that list. Look again before you remove a checkout:
  `satellites auto-cleanup` makes the list anew. Within one round the
  commit in a line (`at <commit>`) is the one that the repository named
  when the round listed its checkouts, before it looked at the first one:
  for a commit that was made during those looks, the line still names the
  commit before it. Its `unpushed` is then `yes` by the reflog of the
  checkout; in a repository that keeps no reflog
  (`core.logAllRefUpdates=false`) it can be a `no` that is out of date.
- **The list stays when the cleanup is switched off.** A round removes its
  list once no repository is listed anymore. `satellites setup
  --no-auto-cleanup` and `satellites undo` remove the LaunchAgent, and
  leave the list in the logs folder: its second line says when it was
  written. Delete the file when you no longer want it.
- **Whether a commit is pushed is read from the repository, not from the
  remote.** A round makes no fetch. A remote-tracking branch counts as it
  was at the last fetch or push, also when the remote has deleted or moved
  that branch since. So `unpushed: no` can be out of date: fetch (`git
  fetch --prune`), and look at the list again.
- **`unpushed` asks for a remote-tracking branch, and for nothing else.** A
  commit that is on a local branch or a tag of the repository, and on no
  remote-tracking branch, counts as unpushed, though that branch stays in
  the repository when a checkout goes. A stash is not in the list at all:
  it is kept in the repository, not in a checkout.
- **After a squash merge, `unpushed` can stay `yes`.** When the remote
  squash-merges a branch and deletes it, the commits of that branch are on
  no remote-tracking branch after the next `git fetch --prune`. A commit
  that a checkout was at then counts as pushed only when a commit on a
  remote-tracking branch holds exactly the same files, or changes every
  file that it changed from the same content to the same content. That is
  not so for commits of one branch that changed the same file in turn
  (the squash holds only its last content), nor where another change to
  that file came to the remote before the merge: such a checkout keeps
  `unpushed: yes`, with the number of all the commits that it was at and
  that are on no remote-tracking branch. A round looks for the other
  commit among the commits of the remote-tracking branches that are dated
  from one day before the oldest of those commits on, and only in the
  first 5000 of them; where a checkout was at more than 5000 such commits,
  it does not look at all. And the commit that a checkout is at now must be
  on a remote-tracking branch itself: a checkout that still stands at the
  last commit of a merged branch keeps `unpushed: yes`.
- **The list does not tell build output from other files that git
  ignores.** `uncommitted` is `yes` for a checkout with any ignored file,
  and its line names the first three: a `build` folder, an `.env`, a file
  with notes. It does not look into a folder that git ignores as a whole,
  so it does not see an `.env` in a folder named `build`. `git status
  --ignored --untracked-files=all` in the checkout names every one, except
  in a folder that is a git repository of its own (a clone in that `build`
  folder, a submodule): it names that folder only, so run it there too.
- **`unpushed` counts the commits of the checkout itself.** A repository
  that someone cloned into a folder of the checkout (the folder of a
  submodule, a folder that git ignores) has commits of its own: the line
  then has `uncommitted: yes` or `unknown`, and its `unpushed` says
  nothing about them.
- **A line of a round prints a name as text, without quotes.** A control
  character, or a byte that is no text, in the name of a folder or a
  checkout is printed as `?`: two such names can look the same, and a name
  can hold words that read like a part of the line. Only the `--apply`
  command of the last line names each value as a shell reads it back,
  bash and zsh alike: in single quotes, or as `$'...'`.
- **What git does not keep in a commit is not looked at.** `uncommitted: no`
  is what git says. The extended attributes of a file (a resource fork, a
  Finder comment) are in no commit. Nor is a change that the rules of the
  repository for line endings hide (`core.autocrlf`, a `text` attribute),
  or one that leaves the size and all the dates of a file as they were.
  And an empty folder is in no commit: the list does not show one.
- **Many checkouts have an `unknown`.** One with a merge, rebase,
  cherry-pick, revert or bisect in progress, or with the lock of a git
  command that died, in its private git folder. One with a submodule that
  is checked out, with a sparse checkout of its own, with a split index
  (`core.splitIndex`), with a ref of its own
  (`git bisect` makes some), or in a repository that keeps its refs in the
  reftable format. One with a file that git was told not to look at, with
  something in the folder of a submodule, or with a file whose path git
  cannot open. One whose reflog names a commit that git cannot read: its
  file is gone or cannot be read, or a pack of the repository has no
  index. One whose own git settings name a filter. And for a repository
  whose settings name a filter (git-lfs, set up with `--local`), or that
  has a grafts file (`.git/info/grafts`), no checkout is listed at all. A
  round never guesses: it says `unknown`, with the reason. One file is
  counted as new that you may not expect: a `.DS_Store` of the Finder, or
  another file that only your own git settings ignore (your git config, or
  `~/.config/git/ignore`), because git is asked without them.
  `satellites cleanup` lists the worktrees too, when their repository is
  also in `CLEANUP_REPOS`: it makes the same look, so its lines have the
  same two answers, and every limit of this list holds for that one. It
  lists only the worktrees in which nothing changed for 14 days.
- **A repository without a main checkout is not listed.** That is a bare
  repository, also where the folder that you list holds a `.git` file that
  names it and the checkouts stand next to it. The line of such a path
  says that its `.git` is not a folder.
- **A repository that is listed twice is looked at once, under its first
  entry.** Where that first entry is one that a round refuses (a symlink
  to the repository, a path with `..`), the second, plain one is not
  looked at either: list the repository once, by its own path.
- **A checkout whose folder is gone keeps its record in the repository.**
  git calls it prunable, and a round only says so. `git worktree prune`
  drops the records of all such checkouts of a repository at once: the
  commit that each one was at, its staged files and its reflog. A commit
  that was made there without a branch is then held by nothing. Look
  first: `git -C <repository> worktree prune --dry-run --verbose` names
  each record, and the `HEAD` file in `.git/worktrees/<name>` of the
  repository names its commit. Where the folder is still there, and only
  its `.git` file is gone, `git -C <repository> worktree repair <path>`
  connects the two again.
- **Last activity counts writes only.** A tool that only reads a checkout
  leaves its dates as they are, and a process that works in it, or has a
  file open in it, is not looked for: the list has dates, and no look at
  the processes. A plain `git status` in a checkout can be a write (git
  may save the index of the checkout anew). The look of a round asks git
  not to: it leaves the index as it is, and writes nothing in a checkout.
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
  On a nearly full disk the automatic cleanup then deletes the build
  output of every build folder of its own that was idle 6 hours, and gains
  little. And no cleanup helps when the work in progress is larger than
  the disk: `heavy-slot` then holds new jobs back.
- **A round cannot always free as much as `KEEP_FREE_GB` asks.** The
  setting shortens the wait of build folders, and of nothing else. Where
  other things hold the space (simulators and their runtimes, checkouts,
  the three places of [`satellites hidden-space`](16-hidden-disk-space.md)),
  where deletes free less than their sizes (previous item), or where the
  build output is in use, less than that stays free. A round then deletes,
  every hour, the build output of every build folder of your agents that
  was idle for the time that follows from the free space: 1 hour below
  the LOW-DISK line. Each build in such a folder starts from nothing, and
  the value stays out of reach
  ([one Mac](07-storage-cleanup.md#example-numbers)). A round does not
  notice that and does not stop: its `done` line says how much is
  missing, and `satellites status` shows that line. Lower the value then.
- **`KEEP_FREE_GB` counts one volume, as `df` counts it.** It counts the
  free space of the volume that holds your home folder, without the space
  that macOS could still clear by itself. For a build folder on another
  volume it does not count, also when the two volumes share the space of
  one disk: one in a listed folder there keeps its 72 hours, and one that
  Satellites made there goes by the LOW-DISK line of its own volume, with
  6 hours, as without the setting. A value that fits the disk today is a
  bad value on a smaller disk: after a move of the config file to another
  Mac, a round can stop with exit 64.
- **The idle time follows the free space of the moment.** The folders
  that go sooner wait in a queue, the one that was idle longest first. A
  round reads the free space for its `keep-free` line, before each of
  them, and once more right before its first rename. Once one of these
  readings finds enough free, or a time that the folder at the head was
  not idle for, the queue ends for that round: that folder stays, without
  a line, and so does every folder after it, also where less is free again
  a moment later. The queue ends too after a folder that was cleaned only
  in part. A folder at the head of the queue is read once
  more: one that was idle for a shorter time than the next one goes back
  into the queue at its place, and one whose dates cannot be read stays,
  with a line. A folder that goes back into the queue is asked again with
  the free space of that later moment: where less is free by then, it and
  the folders after it can go, where a round that had read its real time
  first would have ended the queue. Where the space of a delete shows
  late, or not at all (a local snapshot keeps the blocks), a round deletes
  more folders than were needed. And a build that fills the disk while a round runs
  shortens the idle time during that round.
- **A build folder of Satellites in a folder that you listed goes by the
  rules of the listed folder.** That is one in a shared build folder of
  before, after you set `DERIVED_DATA_ROOT` to a different folder and
  listed the old one, or one in a folder that only your shell names in
  `DERIVED_DATA_ROOT`. Its lock still counts. The date at which it was
  handed out does not: only a change in the folder, an open file or a
  command line shows a build there. And `satellites build-folder`, which
  says in one line on stderr when the installed cleanup will not clean
  the folder that it prints, does not read `AUTO_CLEANUP_BUILD_ROOTS`: for
  such a folder its line can say that the automatic cleanup will not
  clean it, while a round cleans it as a folder in a listed folder.
- **`satellites hidden-space` reads three places, as your user:** the
  symbol cache of macOS, deleted files that processes of yours still have
  open, and the swap files. It lists a deleted file only when a process of
  yours has it open. One that only a process of another user or a service
  of macOS holds is not in its total: `lsof` shows those to an
  administrator only. So when the file of the symbol cache was removed, and
  only the service of macOS still has it open, that file is not listed as a
  deleted file. The report does not run as root: as root it would read for
  root, and not for you. It names six places that it does not read
  ([the list](16-hidden-disk-space.md#see-what-the-report-did-not-look-at)).
- **Of the symbol cache it knows the size only.** The file of the cache is
  in a folder that only root can read. The report has the size and the
  number of entries that `symbolscache status` prints, as that tool rounds
  them. It does not measure the file, it does not list the entries, and it
  does not say which programs they are for.
- **The size of a deleted file is its length.** `lsof` gives the length of
  a file, not its space on the disk. A file with holes in it (a sparse
  file), or a clone of another file, takes less space than its length. A
  file with blocks that are reserved past its end takes more. So the total
  can be more than the space that comes free, or less.
- **A deleted file that only a process in exit holds is not seen.** `lsof`
  lists no file of a process that `ps` shows in exit (`E` in its state;
  seen on macOS 27.2.1), and such a process can still hold the space of a
  deleted file
  ([one test](16-hidden-disk-space.md#what-was-measured-on-one-mac)). The
  report cannot count such a file. It says how many processes of yours `ps`
  shows in exit, and that their files are not in the total. Whether one of
  them holds a deleted file, it does not know.
- **The deleted files are unknown where the report cannot show that it
  sees the other processes.** `ps` is its witness: when `ps` does not
  start, fails, or lists no `launchd`, the reading is `unknown`. A sandbox
  in which `ps` lists `launchd` and which still hides processes of yours
  is not told apart: the total is then too small. The other way round, in
  one check on one Mac `ps` did not start inside a sandbox of
  `sandbox-exec` whose profile allows everything (`ps` is a setuid
  program). The deleted files are `unknown` there, though `lsof` listed
  files in that sandbox.
- **A share is one of the disk that holds your home folder,** in the size
  that `df` prints for it. Where macOS keeps its caches on another volume
  than your home folder, the symbol cache and the swap files get no share,
  and the report says so. It goes by the volume, and does not look whether
  that volume shares the disk: with a home folder on a volume of its own,
  those two readings get no share, also when both volumes are on one disk.
  A deleted file on another volume is not in the total: the report counts
  such files apart.
- **One command under "not looked at" was not seen to print a file.**
  `pmset -g | grep hibernatefile` printed nothing on the one Mac where it
  was run, a Mac without that setting. `man pmset` names the setting as
  the place of the hibernation image.
- **The readings follow what the tools print on one macOS.** The script
  knows the text of `df`, `symbolscache`, `lsof`, `ps` and `sysctl
  vm.swapusage` on macOS 27.2.1. Apple does not document what
  `symbolscache` prints. Text that the script does not know makes a reading
  `unknown`, with the reason, and never a number: on another macOS, expect
  that before a wrong size.
- **The report is one look.** It keeps no history, so it does not say how
  fast a reading grows: run it again later. A process that it counts as in
  exit was in exit at that one look: every process is in exit for a moment
  when it ends. One that began to exit while the report looked can be named
  twice: as the holder of a file that `lsof` still listed, and as a process
  in exit.
- **`setup --time-machine` does not look for your edits in Swift package
  checkouts.** It treats the checkouts that Xcode fetched as build output.
  Keep work that you want in the backup out of build folders.
- **Undo acts on what setup recorded**, not on what runs now: it also stops
  a job that something else loaded under a label that setup installed.
- **LaunchAgents need a logged-in user.** After setup over SSH with nobody
  logged in, they load at the next login. After a restart with FileVault on,
  someone must log in first ([the steps](12-headless-mac.md)).

## Why the automatic cleanup removes no checkout

A round lists the checkouts of your agents, with what it found in each, and
a person decides
([how](07-storage-cleanup.md#see-what-the-checkouts-of-your-agents-hold)).
No option and no setting makes a round remove one, it prints no command
that removes one, and no line of it says that a checkout can go. Losing work
is the one result that is not acceptable, and these are the ways in which a
removal can still lose some, whatever a list says. They hold for you as well
when you remove a checkout by hand, so look first.

- **A write can land after the last look.** git removes a checkout in
  place, file by file. For a checkout with a large build folder that takes
  seconds to minutes. A file that a process writes there after git's own
  look goes with the rest: a new source file, an ignored file such as an
  `.env`, an archive in the build folder.
- **A thread that only reads its checkout looks idle.** An agent that read
  the files of its checkout and waits for an answer has no file open
  there, and need not name the checkout on a command line. Reads change no
  date.
- **The remote can delete a branch after the last fetch.** A round makes no
  network call, so it cannot ask the remote. A commit that only a
  remote-tracking branch holds is gone after the next `git fetch --prune`,
  once the checkout that was at it is gone too.
- **Some things go with a checkout for good.** The reflog of the checkout
  (the list of the commits that it was at), its `ORIG_HEAD`, its own git
  settings (`config.worktree`), its empty folders and every file that git
  ignores are in no commit, and `git worktree add` brings none of them
  back. `git worktree remove` deletes ignored files without a word.
- **Git does not always say what it did not read.** For a file whose path
  is too long, `git status` prints a warning and no line. For a reflog
  that it cannot read, git counts no commit. For a pack without its index,
  it calls a commit missing that is still there. A round reads the folder
  and the reflog itself, and says `unknown` where they and git differ; a
  `git status` by hand shows nothing there.
- **A list of repositories covers every linked worktree in them.** That is
  also a checkout that you made yourself, for work that lasts (a release
  branch). Nothing in the list tells it from the checkout of an agent.
- **A removal can stop halfway.** If git cannot remove a file, it stops
  there, and drops its own record of the checkout all the same: what is
  left is a folder that git no longer knows. If the Mac shuts down while
  git removes a checkout, a checkout with a part of its files is left.
- **A thread can come back to a checkout that is gone.** Where the
  checkout was inside the folder of the repository
  (`<repository>/.worktrees/<name>`), a tool that makes the folder again
  and runs git there works in the main checkout: a `git reset` or `git
  clean` of that thread would hit your own changes.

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
- **More checkouts than a round can look at.** A round starts no look
  at a checkout after `CLEANUP_BUDGET_SECS` seconds, and begins with the
  ones that were made first in every round. Where that time ends before
  the last one every time, the newest ones are never looked at: the list
  says how many, so raise the setting. A look that has begun is not cut
  short: a checkout with a very large build folder can take a round past
  that time. A checkout that git cannot answer for in 60 seconds has
  `unknown` in its line, every hour.
- **A list of checkouts that cannot be written** (a full disk, or a
  file of yours at its path) fails that part of the round every hour, with
  a line in the log. The list that was there before stays as it is: its
  second line says when it was written. So does a list that a round cannot
  remove once no repository is listed anymore (a locked file, a file of
  yours that it cannot read): that fails the round every hour too, with a
  line that starts with `failed`, until you remove the file.
- **The list of the checkouts waits for the deletes.** It is the last part
  of a round, after everything that the round deletes, so that no git
  starts before the last delete. Where the deletes take long (a very
  large build folder, a slow disk), the list is written late: its second
  line says when.
- **A folder named `.satellites-deleting-part-<16 hex digits>` in a build
  folder.** The automatic cleanup renames a part to such a hidden name, at
  the top of its build folder, before it removes it. One stays behind when
  a round dies, or when a file in it cannot be removed (a locked file): the
  log names it in a line that starts with `failed`, and a later round
  removes it, after the looks that every part gets. While that file stays
  locked (`chflags uchg`), every round fails on it again, with such a
  line, until you unlock or remove it. It stays for good when
  that look finds git data, an Xcode archive or a build folder in it by
  then: the log
  names it in a `kept` line, and you delete it by hand, after a look. One
  also stays when a look after the rename finds something, and the part
  cannot go back under its own name because a build made that folder anew
  in that instant: its `failed` line says so, and the `kept` line of the
  build folder says that not every part is back. That part then gets the
  name `.satellites-kept-part-<16 hex digits>`, which no round removes:
  the `failed` line names it there, and you look at it, and move it back
  or delete it by hand. Each later round names it again in a `kept` line,
  with the command that moves it to the Trash. With `--xcode-caches` such
  a part can be a whole cache folder at the top of Xcode's DerivedData,
  with all that Xcode kept in it: its space stays taken until you remove
  it. Only where that rename fails too does it keep its
  hidden name, and a later round looks at it like at any such rest. Where
  a build made an empty folder of that name meanwhile, the part goes back
  all the same, in the place of that empty folder (a rename replaces an
  empty folder): a build that holds the empty folder open writes into a
  folder that is gone, and the round says that nothing was deleted. A
  round that is told to end puts its parts
  back under their own names first (`SIGTERM`, the signal with which
  launchd stops a job; `SIGHUP`; Ctrl-C): only a part whose removal had
  begun stays behind then, and the parts of that build folder that went
  before it have no line in the log, as after a round that died. The
  tests send those signals themselves: none
  has come from launchd. A round that is killed (`SIGKILL`, a crash, a
  power cut) leaves every part that had its hidden name. A folder of such
  a name that
  is not directly in a build folder (or, with `--xcode-caches`, at the top
  of Xcode's DerivedData) is never removed. If you switch the automatic
  cleanup off, or take `--xcode-caches` back, nothing removes such a
  folder in that place anymore.
- **A folder named `.satellites-deleting-<16 hex digits>`, without
  `part`.** Version 0.2.0 renamed a whole build folder so before it
  removed it. What a round of that version left under such a name, in the
  shared build folder or in Xcode's DerivedData, is never removed now: each
  round names it in a `kept` line. Look at it, and delete it by hand. The
  same holds for the empty folders that version 0.2.0 left in the place of
  a build folder that it deleted: they hold nothing but a
  `.satellites-build` file, and no round has a line for them.
- **A build that waits for the cleanup.** While a round looks at a build
  folder of Satellites that is old enough to be cleaned (it locks the
  folder for that, also without `--apply`, and reads every file in it), a
  build of Satellites that wants that folder waits, at most a minute.
  After that it runs without the lock on the folder. The round sees that
  the folder was handed out, and deletes nothing in it; parts that it had
  renamed by then go back under their names first. The round gives the
  lock back before it removes the parts, which can take minutes.
- **A disk that gets another device number.** The `.satellites-build` file
  names its folder by device and inode. If macOS gives the disk another
  device number after a restart or an update, the folders that were marked
  before are no longer cleaned automatically: `satellites build-folder`
  says so for each (its line names another cause: a folder that held
  something before), and `satellites cleanup` lists them. Delete such a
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
- **A round's own work counts as a change of the build folder.** When a
  round finishes the rest of a part, or puts parts back under their names,
  the folder's own date is the date of now: its build output goes 72
  hours later at the earliest (6 on a nearly full disk).
- **Two rounds at the same time.** launchd runs one round at a time, and a
  round with `--apply` takes a lock for the whole round: one that you start
  by hand meanwhile deletes nothing, says so in one line, and ends with
  exit 0. A round without `--apply` takes no such lock. It leaves a build
  folder alone that the other one looks at, because it is locked, and has
  no line for it; a part that the other one is removing under its hidden
  name has a lock of its own, and the round says that it is locked. The
  lock is on the folder of the log: where a round cannot make that folder
  (a full disk), or it is moved away while a round runs, two rounds take
  the locks of two folders, and both delete.
- **Git data that arrives during the last look.** Right before a removal a
  round reads every file of the part once more, and then asks once more
  whether the way to it is still the one that it opened. A folder with a
  `.git` that someone moves into a part, into a folder that this last look
  has read already, in the moment between that look and the end of the
  removal, goes with the part. For a part of 20,000 files, on one Mac,
  the look took 0.1 seconds and the removal 0.7 to 3.4 seconds.
- **A folder of build folders that is moved in the instant of the last
  question.**
  Right before each rename and each removal a round asks whether the
  folder that holds the build folder is still the one that it opened, at
  its path, and still one in which it deletes. A folder that is moved into
  a checkout after that question, while the removal runs (seconds for a
  large part, above), with a new folder made at its old path, can still
  lose the parts that the round checked.
- **A change of the record of a file counts.** The idle time counts the
  newer of two dates of each file: the change of its content (mtime) and
  the change of its record (ctime). A tool that only sets the mode, a flag
  or an extended attribute of a file in a build folder (a tag of Finder, a
  backup tool that marks what it saved) makes that folder new, and its
  build output stays longer. The round's own removal of a file that has a
  second name in a part (a hard link) sets the ctime of that name too:
  for such a file only the mtime counts in the rest of that round.
- **A build folder that is moved into place is as old as before.** A move
  on one disk (`mv`, a drag in Finder, Put Back from the Trash) changes
  the ctime of the moved folder alone, and no date of what it holds. A
  round counts only the mtime of a build folder itself (its own renames
  set the ctime), so a build folder with old files that you move into a
  listed folder, into the shared build folder or into Xcode's
  DerivedData can lose its build output in the next round, with what you
  saved in it. Copy it instead (`cp -Rp`): a copy is new.
- **A process that names one of Xcode's cache folders in the instant of
  its rename.** With `--xcode-caches`, a round renames a cache folder at
  the top of Xcode's DerivedData to its hidden name, and then asks once
  more which processes use it, under that hidden name. A file that a
  process has open in it is seen. A process that started in that instant,
  and only names the folder on its command line, by its own name, is not.
  For the parts of a build folder that question names the build folder,
  which keeps its name.
- **A clock that was wrong.** Idle time is read from the dates of the files.
  After the Mac ran with a date in the past, build output from that time
  looks old, and the automatic cleanup can delete the build output of a
  build folder of its own before its idle time is over. Only build output
  is lost.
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
- **A file that appears in a part while a round removes it goes with the
  part.** The removal reads a folder of the part, and removes what it read.
  A file that arrives in a folder that it has not come to yet is removed
  with the rest, and the round says nothing of it. One that arrives in a
  folder that it has read already stays: that folder is not empty then,
  so the rest of the part stays under its hidden name, with a line that
  starts with `failed`, and the next round removes it, with that file.
- **A folder of another user inside a part** (a build with `sudo`) goes
  with the part when you may remove what it holds. Else the round fails on
  it every hour, with a line in its log, until you remove it. A part that
  itself belongs to another user is not looked at.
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
- **A tool of `satellites hidden-space` that does not end.** The report
  ends a tool that has not ended within its time limit, or that prints more
  than 32 MB. One that still does not end within a second is left behind:
  its reading is `unknown`, and the report goes on without it. The report
  ends the tool itself, and not a process that the tool started. `lsof`
  starts one helper process of its own: in 15 checks on one Mac, that
  helper had ended within 0.3 seconds after `lsof` was ended. Where such a
  process keeps the output of the tool open, the reading is `unknown` at
  the time limit.
- **A log that would move to a pipe.** If `auto-cleanup.log.1` is a pipe, or
  a symlink to one, the round that wants to move its full log there hangs.
- **A build folder for every checkout that ever built.** A round never
  deletes a build folder itself, so `~/.derived` keeps one for each
  checkout, with its packages and logs: `satellites cleanup` lists the
  idle ones, and offers the ones without git data for the Trash.
- **Old results of `test-change` are never deleted automatically.** They
  pile up in `test-change-runs` of each build folder: `satellites cleanup`
  lists the idle ones.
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
- **A `CLEANUP_REPOS` entry that names a folder inside a checkout**, not
  the folder of the checkout itself, has a line that it is no git
  repository: git is given that place, and looks for no repository above
  it. And the report asks the git in `/usr/bin`, as the automatic cleanup
  does: with one older than 2.36 it lists no worktree, and says so.
- **"The oldest first" can go by the hand-out date.** On a nearly full disk,
  a folder that was handed out less than 72 hours ago is put in order by
  that date, not by its newest file: one idle 7 hours can go before one
  idle 30 hours.
- **A folder of yours that a round cannot open or read** (one without read
  permission, in the shared build folder or inside a build folder) fails
  that round every hour, with a `failed` line in its log, until you change
  its mode or remove it. So does a build folder with folders more than
  about 250 deep, under launchd's limit of open files.
- **A disk that is mounted at the shared build folder** is cleaned like
  that folder: the look for another disk starts in the folders below it.
  At Xcode's DerivedData, or at a folder of the simulators, such a disk
  stops the cleanup there, and the round says so.
- **A build folder deeper in Xcode's DerivedData** (a `DERIVED_DATA_ROOT`
  inside it) is never cleaned automatically: the second opt-in looks at
  the folders directly in Xcode's DerivedData that hold Xcode's
  `info.plist`, and at none below them. `satellites build-folder` says so.
  Where it lies in one of the eight parts of such a folder of Xcode (a
  `DERIVED_DATA_ROOT` of `<folder>/Build/Products`), its
  `.satellites-build` file keeps that part, and with it every part of the
  folder of Xcode around it: each round names that folder in a `kept`
  line, and cleans nothing in it.
- **A log file with a second name.** A round opens its log through no
  symlink, and does not look for a hard link: where the log's file has
  another name elsewhere, the lines of a round are in that file too.
- **In the folder of a simulator a round looks for Xcode archives only.**
  Git data in a leftover job simulator, or in a test clone, does not keep
  it: the checks of `job-sim delete`, and the rules for a clone, decide.
- **Only a round looks for an Xcode archive in the folder of a job
  simulator, and for a `data` folder that leads out of it.** Before it
  hands a leftover to `job-sim delete`, a round keeps a simulator with
  either one. `satellites cleanup` and a `satellites job-sim delete` by
  hand look for neither: they go by the record, the name, the state, the
  idle time and the use of the simulator. Such a simulator gets a
  `would-delete` line, and its command deletes it.
- **Idle time is clock time.** After the Mac was off or asleep for 72
  hours, the first round deletes the build output of every build folder of
  Satellites. On a disk that stays below the LOW-DISK line, that of each
  one that was idle 6 hours goes, every hour.
- **The log repeats itself.** A folder that a round keeps for a lasting
  reason (git data, an Xcode archive or a build folder in a part, a `.git`
  above it) gets
  its `kept` line in the log every hour; a build folder that is locked
  gets no line at all.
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
  folder. The same holds for one inside a git checkout, also when
  `satellites build-folder` or `test-change` makes it.
- **A build folder in Xcode's DerivedData that is a symlink.** `satellites
  build-folder` says that the second opt-in cleans it, but every round
  leaves a symlink alone.
- **A setup that adopts the shared build folder has no note for the other
  folders** in which nothing is cleaned (the simulators or Xcode's folders
  behind a symlink): `satellites status` has those lines.
- **A shared build folder that setup cannot write to.** The step that
  adopts it fails, and the LaunchAgent is installed all the same:
  `satellites status` says that nothing is cleaned there.
- **A LaunchAgent that setup refuses.** Its note can still say that `setup
  --auto-cleanup` adopts the shared build folder: fix what the `FAILED`
  line names first.
- **The dry run of setup shows the step of the LaunchAgent also where the
  run itself refuses it.** It reads the settings and the log of the
  automatic cleanup, and says in a `note` line when a round would stop at
  a setting, or delete nothing because it cannot write its log or take
  the lock of its rounds; the run itself then refuses the LaunchAgent.
- **The dry run of setup asks a shared build folder that is not there yet
  by its place alone.** It says that the folder gets no `.satellites-root`
  file where its place is inside a git checkout, or in Xcode's
  DerivedData. That a symlink leads to the folder, or that it is a broad
  folder, shows only once it is made: the run itself then writes no file,
  and its line says why.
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
