# Free up disk space

## The problem

Every Xcode build, test run and simulator writes to the disk. With agents, that
is tens of gigabytes a day of build output, test results and simulators. All of
it can be made again. But a cleanup that deletes a build folder, a simulator or
a worktree **while a job uses it** breaks that job, or loses work that exists
nowhere else.

On a Mac with Xcode, most of the "System Data" in System Settings, Storage, is
usually Xcode output: DerivedData, simulators and their runtimes, and test
clones. Look there first: `du -sh ~/Library/Developer/*`. When the sizes of
your folders do not add up to the space that is gone, look in three places
that a listing of your own folders does not show
([See three places where disk space hides](16-hidden-disk-space.md)).

## How it works

**A cleanup is aimed at build output and job simulators, never at your code
or your git data.** No cleanup here runs a git command that deletes: none
removes a worktree, a branch, a commit or a stash that way. The automatic
cleanup deletes only build output that the next build makes again, and test
simulators that Satellites itself made for a job. The report deletes
nothing, and the commands it prints move a folder to the Trash. Before a
folder of build output goes, a look at names keeps it when it holds a git
repository: a `.git`, or `HEAD` next to `objects`. Two places are not
covered by that look. A file that you save by hand inside one of the eight
build-output folders goes with that folder, as with Xcode's own Clean, and
so does git data there under any other name
([limits of the tools](15-known-limits.md#limits-of-the-tools)). And a
simulator that a cleanup deletes goes with all that is in it, also a git
repository: no cleanup looks for git data in a simulator
([rare cases](15-known-limits.md#rare-cases-and-what-to-do)).

**The report, [`dev-cleanup`](../scripts/dev-cleanup), never deletes
anything.** Run it whenever you want, as `satellites cleanup`. It gives a
delete command only for an item that it can prove is safe to delete: the item
is idle, nothing uses it, it holds no git data, and Satellites made it or it
is in a folder that you opted into. Such an item gets a `would-delete` line
and, below it, the exact command that deletes that one item. You look at the
item, then run the command yourself. Every other item gets a line that says
why it is kept (`keep`) or left to you (`report`). The report has no
`--apply`. Nothing is deleted by itself, unless you opt in to the
[automatic cleanup](#keep-your-disk-from-filling-up), which has rules of its
own.

**A folder goes to your Trash, never straight to deletion.** The command for
a folder is `satellites cleanup delete <path> --apply`. It runs all the
checks again (see below), then renames the folder into `~/.Trash` on the same
disk, under a new name (`<name> <date> <time>`), and prints that name and the
command that puts the folder back. That command refuses while something is at
the old path again, because a build may have made it anew. If your home
folder has no Trash yet, `--apply` makes `~/.Trash` first, for you only (mode
700). If the Trash is not a folder of yours, or is on another disk than the
folder, the delete refuses and moves nothing. The space comes free when you
[empty the Trash](#empty-the-trash-to-get-the-space-back). Simulators are the
exception: `satellites job-sim delete` uses `simctl delete`, so that
CoreSimulator knows. That cannot be undone, so it has the strictest checks
(below).

| Category | `would-delete`, with the command | Only reported |
|---|---|---|
| derived-data | build folders in the shared build folder (`~/.derived`) while it holds the `.satellites-root` file of Satellites (`satellites setup`, `test-change` or `satellites build-folder` made that folder, or `satellites setup --auto-cleanup` adopted it), and in the folders that you list in `CLEANUP_DERIVED_ROOTS`; idle 72 h (24 h for Xcode's DerivedData, if you list it), and without git data in them. This includes a build folder that holds only Xcode's logs | Xcode's own DerivedData, any other build folder, and a build folder that holds git data or the sources of a package: so one with the Swift packages that Xcode fetched |
| test-results | `test-change` run folders that test-change marked complete, in those build folders; idle 3 days. A run folder gets no line while its build folder has a `would-delete` line: it goes with that folder | run folders in any other build folder; `.xcresult` bundles in `CLEANUP_RESULT_ROOTS` |
| simulators | simulators that `job-sim` created and recorded, by UDID, with the recorded name: shut down, idle 2 days, their job ended. The command is `satellites job-sim delete <UDID> --apply`, which checks all of that again; it never shuts a simulator down | simulators with the job-sim name prefix but no record; a booted leftover of a killed job (`satellites job-sim reap` lists it) |
| test-clones | nothing | parallel-test clones in `XCTestDevices` (Xcode makes them) |
| instruments | Instruments recordings that `xctrace` wrote (a `.trace` document, a raw `instruments*.ktrace` file) in the folders that you list in `CLEANUP_TRACE_ROOTS` (none by default); idle 7 days | raw `xctrace` recordings in the user temp folder (1-4 GB each), unless you list that folder |
| worktrees | nothing | linked git worktrees of the repos in `CLEANUP_REPOS`, idle 14 days, each with whether it holds uncommitted files and unpushed commits (yes, no or unknown) |

The checks behind every `would-delete` line:

- **Only safe roots.** A root must be an absolute folder (a relative setting
  stops the run). It is never your home folder or a folder above it, never a
  broad folder (`Library`, `Documents`, `Desktop`, `Downloads`, `Developer`,
  ...), and never a git checkout. Nor is anything offered in a root that
  lies inside a git checkout (a `.git` in a folder above it, up to your
  home folder): a file in it can be a file of that checkout, so what is in
  it gets `report` lines only.
- **Only direct children of the roots.** Real folders only: no symlinks,
  nothing on another disk than the root, and nothing that a symlink leads to
  outside the root.
- **Only Xcode DerivedData.** A build folder must hold an `info.plist` with a
  `WorkspacePath`, or `Build/Intermediates.noindex`, and no source code at
  its top (`.git`, `Package.swift`, an Xcode project). A folder in which
  Xcode keeps only the packages that it downloaded and its logs counts too:
  nothing at its top but `SourcePackages` (with Xcode's
  `workspace-state.json`, `checkouts` or `repositories`) and `Logs` (with
  Xcode's `LogStoreManifest.plist`). Like any build folder, it is offered
  only while it holds no git data (below). A folder that has only the name
  of one of Xcode's cache folders gets a `report` line.
- **Only recordings that `xctrace` wrote.** In a folder that you list in
  `CLEANUP_TRACE_ROOTS`, a `.trace` document must hold the recording
  template (`form.template`) or a run folder (`Trace1.run`) at its top, and a
  raw recording must be a file named `instruments*.ktrace`. Such a folder is
  never a build-folder root, or inside one. Nothing in the temp folders is
  offered unless you list one.
- **Only what holds no git data.** An item that holds git data anywhere
  inside gets a `report` line instead, and so does one with a symlink that
  resolves outside the item. The report tells git data by its name, as the
  automatic cleanup does, and asks git nothing: an entry named `.git`, at
  any depth and in any letter case (a repository, a linked worktree, a
  submodule), and a folder that holds both `HEAD` and `objects` (a
  repository without a checkout). So a build folder with the Swift packages
  that Xcode fetched, which most apps have, is only reported, with its
  size: each checkout in `SourcePackages/checkouts` has a `.git`, and
  `SourcePackages/repositories` holds a repository for each package. A
  folder in any folder of `SourcePackages` that is no git data by those
  names keeps its build folder report-only too: the sources of a package
  from a registry, which never had a `.git`, or a checkout whose git
  folder is gone. No name says whether someone edited them.
  Nothing but a look at such a checkout says whether it may go: it can
  hold an edit, a commit that was never pushed, a rebase that waits. Look
  at the folder, and move it to the Trash yourself
  ([what this check can miss](15-known-limits.md#limits-of-the-tools)).
- **The look is made twice.** The report looks into an item, then lists
  the processes (`lsof`, `ps`) and measures the item (`du`), which takes
  seconds to minutes. Right before the `would-delete` line it looks once
  more: into the item (git data by its names, a change, a symlink that
  leads out) and at the folders above it (a `.git` in its root, or in a
  folder above that one). Git data that arrived meanwhile gets a `report`
  line.
- **One command for folders inside each other.** If you list two roots, and
  one lies inside a build folder of the other, only the folder at the top
  gets a `would-delete` line. Its command takes the rest with it.
- **Never an Xcode archive.** Not a folder named `*.xcarchive` or `Archives`,
  and not a folder that holds an `.xcarchive` anywhere inside.
- **Idle means nothing inside changed**, not only the folder's own date.
- **In use means kept.** A folder with an open file (`lsof`) is kept, and so
  is one that a command line names (`ps`), itself or something inside it.
  The folder is looked for under the path that the kernel gives for it, a
  relative argument counts from the folder that its process works in, one
  that starts with `~/` from your home folder, and a folder whose name
  `lsof` prints in another form (a backslash, a tab) counts as in use.
  That holds for the delete command's own parents too: a script that was
  given the folder as an argument uses it, in the report and in the delete
  alike. Only the words of the delete command itself, `delete <path>`, do not
  count. If `lsof` or `ps` fails, the run stops and suggests nothing more.
- **Simulators** are deleted only through `satellites job-sim delete <UDID>
  --apply`. It takes one whole UDID with a job-sim record of the same name,
  whose job no longer runs, and it repeats the report's own checks: Shutdown
  (it never shuts a simulator down), nothing changed in its folder for
  `CLEANUP_SIM_IDLE_DAYS` (2), not in use. It reads `PROTECTED_SIMS` again
  right before the delete. A name prefix alone is never enough.
- **One time budget per run:** about 15 minutes.
- **The commands check again.** A report can be hours old when you read it.
  `satellites cleanup delete <path>` takes one path, exactly as the report
  prints it, and only a path with a `would-delete` line. It runs the checks
  above again for that one path and refuses (exit 1) if one fails. Right
  before the move to the Trash it looks once more into the folder, and at
  the folders above it. Without `--apply` it is a dry run.
- **The commands work from a clone.** Each printed command starts with the
  full path of this install's `satellites` command, so it runs even when
  `satellites` is not in your `PATH`.

### Let your agent free disk space

Satellites proposes; the agent (or the person) chooses, item by item.

1. Read the report as JSON: `satellites cleanup --json` (add `--only
   derived-data,simulators` to limit it). It prints one JSON object:
   `version` (1), `free_gb` (binary GB), `complete`, `stopped` and `items`.
2. Each item has `kind`, `path_or_udid`, `name`, `size_bytes`, `last_used`,
   `reason`, `safe_to_delete`, `why_not` and `delete_command`.
3. Choose only items with `"safe_to_delete": true`. Read their `reason`.
4. Run the `delete_command` of each chosen item, exactly as given, one item at
   a time. It is `<satellites> cleanup delete <path> --apply` for a folder or
   a recording,
   and `<satellites> job-sim delete <UDID> --apply` for a simulator, where
   `<satellites>` is the full path of the `satellites` command. If it refuses
   (exit 1), or fails (`job-sim delete` exits 70 when a check could not be
   made), keep the item and report the reason. "In use" can mean the
   process that runs the command: one that was given the folder as an
   argument of its own counts as a user of it.
5. Never delete by other means: no `rm`, no `simctl delete`, no Finder. An
   item with `"safe_to_delete": false` has a `why_not` and no command. Show it
   to the person. A build folder with fetched Swift packages is such an
   item: it holds git data, so the person looks at it, and decides.
6. Tell the person what went to the Trash, and that the disk space comes free
   only when they [empty it](#empty-the-trash-to-get-the-space-back). Each
   command prints the folder's new name and the command that puts it back.
   Do not empty the Trash yourself.

```json
{"version": 1, "free_gb": 83.2, "complete": true, "stopped": null, "items": [
  {"kind": "derived-data", "path_or_udid": "$HOME/.derived/MyApp-abc", "name": "MyApp-abc",
   "size_bytes": 4294967296, "last_used": "2026-12-01T09:30:00Z",
   "reason": "a folder in a build-folder root that Satellites made or that you listed; idle 72h, not in use",
   "safe_to_delete": true, "why_not": null,
   "delete_command": ["$HOME/satellites/bin/satellites", "cleanup", "delete", "$HOME/.derived/MyApp-abc", "--apply"]},
  {"kind": "simulator", "path_or_udid": "<UDID>", "name": "job-sim-ui-3f2a1c", "size_bytes": null, "last_used": null,
   "reason": "a simulator that job-sim created and recorded", "safe_to_delete": false,
   "why_not": "protected", "delete_command": null}]}
```

The paths in the real output are absolute, including the first element of
`delete_command`. Exit 0 means one JSON object; `complete` is false when the
time budget ran out before every category was checked. Exit 20 means that
the run stopped, and `stopped` says why. Other exit codes print no JSON; the
reason is on stderr.

Give these commands to the agent that the person asks to free space, not to
background jobs: the
[deny rules](11-background-agents.md#deny-risky-commands-in-agent-shells)
keep `cleanup` and `job-sim` from job agents.

### Empty the Trash to get the space back

A deleted folder keeps its disk space until the Trash is emptied. With a
screen, empty the Trash in the Finder. On a Mac that you reach only over SSH
there is no Finder to do it, so remove the one item by the name that the
delete command printed (`moved <path> to the Trash: <name in the Trash>`):

```sh
ls -d ~/.Trash/*                                 # what is in the Trash
rm -rf ~/.Trash/"MyApp-abc 2026-12-12 09.30.00"  # one item, by its whole name
```

This is the step that cannot be undone, and the one place where `rm -rf` is
the tool. A person runs it, not an agent, after a look at the name. Never
run it with a pattern, or on `~/.Trash` itself. If macOS answers "Operation
not permitted", the SSH session may not read the Trash: allow full disk
access for remote logins (System Settings, General, Sharing, Remote Login),
or empty the Trash in a screen-sharing session.

### Keep your disk from filling up

**Experimental.** The automatic cleanup has had no long run on a real Mac
yet. Its tests use a fake home folder and stub commands, and the install
check lets launchd run one round of it
([what is tested](15-known-limits.md#what-is-tested-and-what-is-not)).

The report needs a person to read it. On a Mac that builds all day with
nobody at the screen, the **automatic cleanup**
([`auto-cleanup`](../scripts/auto-cleanup)) deletes by itself, in a round
every hour. It is off until you opt in:

```sh
satellites auto-cleanup                  # what the next round would delete; it deletes nothing
satellites setup --auto-cleanup          # opt in: from now on it deletes, every hour
satellites setup --xcode-caches          # a second opt-in: Xcode's own caches too
satellites setup --no-xcode-caches       # take the second one back
satellites setup --no-auto-cleanup       # switch it off: removes this one LaunchAgent, nothing else
```

Two settings in the config file change where and when it deletes. No
option of setup stands for them, and an installed cleanup reads them at its
next round, with no new opt-in.

```sh
# in ~/.config/satellites/config
AUTO_CLEANUP_BUILD_ROOTS=~/agent-builds   # folders with build folders that Satellites did not make
KEEP_FREE_GB=100                          # GB of 2^30 bytes, as df -g prints; choose a value that deleting build output can reach
```

To choose `KEEP_FREE_GB`, set it, run `satellites auto-cleanup` without
`--apply`, and compare the GB that its `done` line would delete with the GB
that it says are missing. To switch a setting off, remove it from the config
file, or leave its value empty. Without `AUTO_CLEANUP_BUILD_ROOTS`, the next
round looks in no listed folder; without `KEEP_FREE_GB`, build output waits
72 hours again (6 on a nearly full disk). `KEEP_FREE_GB=0` is not off: it is
a bad value, and every round stops (exit 64).

Setup says what you opt in to, in these words: "Satellites deletes by
itself, with no Trash and no undo: the build output in build folders that it
made (satellites build-folder, test-change), when nothing in such a folder
changed for 72 hours (6 when the disk is nearly full), and simulators that
its jobs left behind. The build output is eight folders, with all that is in
them: Build/Intermediates.noindex, Build/Products, Index.noindex,
ModuleCache.noindex, SDKStatCaches.noindex, SymbolCache.noindex,
CompilationCache.noindex and SDKExplicitPrecompiledModules. A file that you
saved in one of them goes with it. The build folder itself stays, with
everything else in it. It deletes nothing else, and nothing sooner, unless
you also opt in to Xcode's own caches (--xcode-caches), or, in the config
file, list folders with build folders that Satellites did not make
(AUTO_CLEANUP_BUILD_ROOTS) or set the free space below which build output
goes after 1 to 24 idle hours (KEEP_FREE_GB). Setup says what the config
file names, in a line that starts with note."

- **It deletes build output by its place.** In a build folder, a round
  deletes eight folders, under exactly these names, and nothing else:
  `Build/Intermediates.noindex`, `Build/Products`, `Index.noindex`,
  `ModuleCache.noindex`, `SDKStatCaches.noindex`, `SymbolCache.noindex`,
  `CompilationCache.noindex` and `SDKExplicitPrecompiledModules`. That is
  where Xcode writes what the next build makes again (the last name since
  version 0.5.0: Xcode 27 was seen to write that folder, in 10 of the 16
  build folders that were looked at on one Mac). The list is fixed in the
  code, and no setting adds to it. A round never deletes the build folder
  itself, a file at its top, `Logs`, `test-change-runs` (the results of
  `test-change`), `SourcePackages` (the packages that Xcode fetched), or a
  folder of any other name.
- **In a build folder that Satellites made.** Satellites writes a file
  `.satellites-build` into a build folder only while that folder is empty,
  at the moment it hands the folder to `xcodebuild`. Two commands do that:
  `satellites test-change` and `satellites build-folder` (it prints the
  build folder of a checkout, for `-derivedDataPath`). The file names its
  folder, so a copy of it in another folder proves nothing. Satellites
  never writes over a file of that name that was there before: such a
  folder is not one that it made. The folder must be directly in
  `~/.derived` (`DERIVED_DATA_ROOT`), and nothing in the whole folder may
  have changed for 72 hours.
- **Or in a build folder in a folder that you list.** Set
  `AUTO_CLEANUP_BUILD_ROOTS` to the folders in which your agents name their
  own build folders (`xcodebuild -derivedDataPath <folder>/<name>`),
  comma-separated; none by default. In every folder directly in a listed
  folder that holds Xcode's `info.plist` (a property list with a
  `WorkspacePath`), a round deletes the same eight folders after 72 idle
  hours, or sooner with `KEEP_FREE_GB`. Remove the setting to switch it
  off. It is the one setting that adds folders in which a round deletes,
  and it adds no name that it deletes there. A round deletes there by the
  rules of Xcode's own DerivedData (the second opt-in, below): nothing in
  the build folder changed for 72 hours, no process has a file open in it
  or names it, and none of the eight folders holds git data, an Xcode
  archive or a build folder. No build holds a lock in such a folder. The
  build folder itself stays, with its packages, its logs and its test
  results. A folder without that `info.plist` is not looked at, nor is a
  hidden one, nor one deeper in the listed folder: a branch name with a
  slash (`feature/login`) makes a folder inside a folder, which no round
  cleans, so have your agents name their build folders without a slash
  (`feature-login`). Listing `<folder>/feature` as well does not help: a
  round refuses two listed folders of which one lies in the other, and
  then cleans neither. A listed folder must pass the checks of the
  shared build folder: a real folder of yours that no symlink leads to,
  named without `..`; not your home folder, a folder above it or a broad
  folder (`Developer`, `Documents`, ...), not a git checkout and not inside
  one, not your Trash, not Xcode's DerivedData (that takes the second
  opt-in), not the shared build folder of Satellites, a folder in it or one
  that holds it, not a folder that lies in another listed folder or holds
  one (both are refused), and not a build folder itself. An entry that ends
  with a space (`~/jobs `) is refused too. One that fails gets a `kept`
  line with the reason, and nothing in it is cleaned; setup and
  `satellites status` say so too. A relative path stops every round (exit
  64). In the shared build folder, a round cleans only the build folders
  that Satellites made: to have the others there cleaned, set
  `DERIVED_DATA_ROOT` to a different folder, and list the old one in
  `AUTO_CLEANUP_BUILD_ROOTS`. A copy of a build folder in a listed folder
  is cleaned too
  ([known limits](15-known-limits.md#limits-of-the-tools)).
- **It asks git nothing before a delete, and git data stays.** A round
  deletes first. It starts git only for the list of the checkouts, which
  comes last in a round, and no answer of git decides a delete. The only
  git data that Xcode writes into a build folder is in `SourcePackages`:
  the checkouts and the repositories of Swift packages. That is no part,
  so no round reaches it, whatever a package checkout holds: an edit, a
  commit that was never pushed, a rebase that waits. For the parts
  themselves a round looks at names: a part goes only when no folder above
  it holds a `.git` (the build folder, `Build`, the shared build folder,
  and the folders above that one up to your home folder), and when nothing
  in it is named `.git`, no folder in it holds both `HEAD` and `objects` (a
  repository without a checkout), and no folder in it is named
  `*.xcarchive`. A `.git` in `Build` keeps the parts next to `Build` too.
  Nor may anything in it be named `.satellites-build` or
  `.satellites-root`: that is a build folder of Satellites inside the part
  (a `DERIVED_DATA_ROOT` that names a folder in a part), and no round
  deletes one whole. The same holds for a build folder inside a part that
  nobody marked, one that was named for a build (`xcodebuild
  -derivedDataPath`, `test-change --derived-data`). A round tells it by
  what a build leaves in its folder: Xcode's `info.plist` (a property list
  with a `WorkspacePath`; the `Info.plist` of an app names no workspace,
  and is none; one that a round does not examine, because it is over 1 MB
  or folded too deep, counts as Xcode's), a `SourcePackages` folder, a
  `test-change-runs` folder or
  a `.satellites-run` file. What a round cannot read, it keeps. When one part
  fails that look, no part of that build folder goes, and the round names
  the folder and the reason in a `kept` line. A file that you saved inside
  a part, in no repository, is not looked for: it goes with the part, as it
  does with Xcode's "Clean Build Folder".
- **What stays in a cleaned build folder.** The folder, its
  `.satellites-build` file, Xcode's `info.plist`, `SourcePackages`, `Logs`
  and the results of `test-change`. The next build in it fetches no package
  again. Nothing removes these by itself: when the folder is idle,
  `satellites cleanup` lists it with its size, and offers it for the Trash
  by [its own checks](#how-it-works). It looks in the shared build folder,
  and in the folders of `CLEANUP_DERIVED_ROOTS`: for the build folders in
  a folder of `AUTO_CLEANUP_BUILD_ROOTS`, list that folder there too.
  Those offer no folder that holds git data, so not one with the packages
  that Xcode fetched in it: you delete such a folder by hand, after a
  look. And to them the folder must still be Xcode build output, which
  what is left is only with Xcode's `info.plist`
  (with a `WorkspacePath`) in it; without that file the report keeps the
  folder, and you delete it by hand. How much of a build folder the eight
  parts are has not been measured for this page: look at your own with `du
  -sh "$(satellites build-folder)"/* "$(satellites build-folder)"/Build/*`.
- **Simulators that a job left behind** go too: each one is given to
  `satellites job-sim delete`, whose checks decide (above), if its folder
  is a real folder of yours that no symlink leads to, holds no Xcode
  archive, and has its `data` folder in it.
- **A nearly full disk shortens the wait.** While less is free than the
  LOW-DISK line of [`satellites health`](09-health-check-and-logging.md),
  the parts of build folders in which nothing changed for 6 hours go too:
  the oldest folder first, and only until enough is free again. They go
  after everything else that a round deletes. A round without
  `--apply` frees nothing, so it lists all of them, and each line says
  that the folder is cleaned only while the disk stays that full. Once enough
  is free, no more folders go by this rule in that round. This rule holds
  for the build folders that Satellites made, and for no other ones.
- **`KEEP_FREE_GB` shortens the wait before the disk is nearly full.** Set
  `KEEP_FREE_GB` to the GB that should stay free on the volume of your home
  folder (GB of 2^30 bytes, as `df -g` counts them). While less is free,
  build output goes after 1 to 24 idle hours, not 72, in the build folders
  that Satellites made and in those of a listed folder. Remove the setting
  to switch it off. The wait is 24 hours just below that value, falling in
  proportion to 1 hour at the LOW-DISK line and below it: with
  `KEEP_FREE_GB=100` and a LOW-DISK line of 50 GB, it is 12.5 hours while
  75 GB are free. At that value or above it, 72 hours: the wait drops from
  72 to 24 hours the moment less is free. The folder that was idle longest
  goes first, after everything else that a round deletes, and only until
  that much is free. Xcode's own DerivedData keeps its 72 hours, also with
  the second opt-in: that is where you work with Xcode yourself. On the
  volume of your home folder this rule takes the place of the 6 hours of a
  nearly full disk (previous item): below the LOW-DISK line the wait is 1
  hour. A value that is no number, that is not above the LOW-DISK line (so
  also `0`), or that is not below the size of the volume stops every round
  (exit 64), and setup then installs no LaunchAgent. A round prints a
  `keep-free` line with the free space, the value of `KEEP_FREE_GB` and the
  idle time that follows from the two; where that line says that enough is
  free, no folder goes sooner in that round. Its `done` line says how much is
  still missing ([when a round cannot free that much](#pitfalls)). Every
  other check of a build folder holds as it does after 72 hours. How a
  round reads the free space while it deletes, and what holds on another
  volume, is in the
  [known limits](15-known-limits.md#limits-of-the-tools).
- **In use means locked, open or named.** `test-change`, and `xcodebuild`
  through the build lock, hold a lock on their build folder while they run,
  and `satellites build-folder` gives the folder's file the date of now, so
  a folder that is handed out counts as just used. A round reads that date
  first, and takes no lock on a folder that was handed out since. An older
  one it locks alone, or leaves alone. Then it asks, as the report does,
  whether a process has a file open in the folder or names it on its
  command line (`lsof`, `ps`). If so, or if those tools give no answer,
  nothing in the folder goes. It asks under the path that the kernel gives
  for the folder, so the way `DERIVED_DATA_ROOT` is written does not
  matter. It reads an argument of a process without `//` and `/./`, also
  inside quotes, and a relative one (also one that starts with `-`) as a
  path from the folder that the process works in. A name is read up to
  each space, quote or operator of a shell that follows it, so it can hold
  any number of them, and a `..` in a later argument takes nothing away
  from it. Where a command line does not show which of these words is the
  name, each one counts, and its folder stays. A listing of `lsof` or `ps`
  that is empty, cut off (also within an entry of `lsof`), or that does
  not show the round itself counts as no
  answer. An operator of a shell (`;`, `&`, `|`, `>`, `<`, a
  parenthesis) ends an argument like a space, so `ls <folder>;` names the
  folder too. An argument that starts with `~/` is read from your home
  folder, as a shell reads it. A folder whose name `lsof` prints in
  another form (a backslash, a tab) stays as it is: `lsof` could not show
  a file in it. It does not wait for the gate, so a busy Mac does not stop
  it.
- **How a part goes.** In this order: the lock, the dates, the look at
  each part, the processes. Of each file and folder the newer of two dates
  counts: the change of its content (mtime) and the change of its record
  (ctime). A copy that keeps the old dates of what it copied (`cp -p`,
  `rsync -a`) is new by its ctime; a file another name of which the round
  itself removed (a hard link) counts by its mtime alone. A date in the
  future keeps the build folder, with a `kept` line: also one of its
  `.satellites-build` file, and one in a cache folder of Xcode or in a test
  clone. Right before the first rename, the round
  reads the dates of the whole build folder once more, and asks once more
  whether it is a build folder (its `.satellites-build` file, or Xcode's
  `info.plist`): what changed since the first look keeps it, with a line.
  Then one rename for each part, inside its own
  build folder, to a hidden name at the top of that folder
  (`.satellites-deleting-part-<16 hex digits>`). From then on no path of a
  build names the part. Under that name the round looks at the part once
  more (also at the dates in it: a file that was written into it since the
  round read the dates keeps it), asks once more whether a process uses
  the folder, and reads the date of the folder's file once more. If any of
  that finds something,
  every part goes back under its own name, and a line says why (a build
  that asked for the folder meanwhile gets it as it was, without a line).
  Only then
  comes the removal, which follows no symlink and leaves no disk; a build
  that asks for the folder meanwhile gets it at once. There is no Trash
  and no undo. A round that is told to end (`SIGTERM`, the signal with
  which launchd stops a job; `SIGHUP`; Ctrl-C) puts the parts back under
  their own names first: all but one whose removal has begun. If a round
  dies halfway, a later one removes what is left
  under such a hidden name, but only directly in a build folder, and after
  the same look: what holds git data or an Xcode archive by then, or is in
  use, stays, and the round says why. A part that cannot go back under its
  own name (a build made that folder anew meanwhile) gets the name
  `.satellites-kept-part-<16 hex digits>`, which no round removes, and a
  line that starts with `failed` says where it is: you look at it, and
  move it back or delete it. Every later round names it again in a `kept`
  line, with the command that moves it to the Trash. One round with
  `--apply` runs at a time: it takes a lock for the whole round, without
  waiting, before it opens its log, and a second one that starts meanwhile
  deletes nothing, and says so. A lock that cannot be taken for another
  reason is a `failed` line, exit 1, and no delete; `--check`, and so
  setup, finds that first.
- **It asks once more right before each rename and each removal.** The
  looks read every file, and `lsof` and `ps` take seconds: by then you, or
  a tool, can have moved a folder (into a checkout, to the Trash), or made
  a `.git`. So right before it renames a part, and right before it removes
  one (or what an earlier round left of one), a round asks whether every
  folder on the way is still the one that it opened, at its place: the
  shared build folder at its path, the build folder in it, `Build` in the
  build folder, and the part. It asks whether a folder above the part
  holds a `.git` by now, or the `Build` folder next to it, and right
  before a removal it looks into the part once more, also at its dates.
  That look reads every
  file of the part, so after it the round asks the first question a last
  time: only the removal itself comes after that. If a folder was moved
  away or replaced, or git data is there
  by then, nothing more is deleted in that build folder: the parts that
  are still there go back under their own names, and a `kept` line says
  why. Where the shared build folder itself was moved away, or is no
  longer one in which a round deletes (a `.git` above it by now), the
  round deletes nothing more in it, and a line that starts with `failed`
  says so.
- **Xcode's own caches are a second opt-in.** Setup says: "Also clear
  Xcode's own caches: the same eight folders in every folder of Xcode's
  DerivedData that holds Xcode's info.plist, also in one that you named
  yourself, when nothing in that folder changed for 72 hours; the four
  cache folders at the top of Xcode's DerivedData (ModuleCache.noindex,
  SDKStatCaches.noindex, SymbolCache.noindex, CompilationCache.noindex),
  each when nothing in it changed for 72 hours; and every shut-down
  simulator in Xcode's testing set that is named "Clone <number> of ..."
  and was idle 6 hours, whoever made it. A file that you saved in one of
  those folders goes with it." Then a round also cleans, in
  `~/Library/Developer/Xcode/DerivedData`, each folder that holds Xcode's
  `info.plist` (a property list with a `WorkspacePath`), by the same rules:
  the folder stays, with its packages and logs. A folder there without
  that file is not looked at. And it deletes those simulators, with `xcrun
  simctl --set testing delete`. Xcode gives its clones that name, and the
  name is all that tells a clone from another simulator in that set. A
  round keeps a booted clone, one that `PROTECTED_SIMS` names, and one
  whose `data` folder is a symlink that leads out of its folder. A folder
  `SDKExplicitPrecompiledModules` at the top of Xcode's DerivedData stays:
  the cache folders that go there are those four.
- **What it keeps.** A symlink, anything on another disk, a hidden folder,
  and everything in a build folder but the eight parts. Without the second
  opt-in also everything in a folder without its own `.satellites-build`
  file (also in `~/.derived`), unless you listed the folder that holds it,
  and every simulator without a job-sim record. It does not look for
  recordings, and it does not look in the Trash. No setting adds a part to
  what it deletes. One setting adds folders, `AUTO_CLEANUP_BUILD_ROOTS`:
  the build folders directly in the folders that it lists, and nothing
  else. `KEEP_FREE_GB` adds no folder: it shortens a wait. It removes
  no checkout: for the repositories that you list, it only says what their
  checkouts hold
  ([below](#see-what-the-checkouts-of-your-agents-hold)).
- **Where it deletes nothing, it says so.** The shared build folder must be
  one that Satellites made, or that `setup --auto-cleanup` adopted (a
  `.satellites-root` file in it): a real folder of yours that no symlink
  leads to, named without `..`, not a git checkout and not inside one, not
  a broad folder. Xcode's DerivedData is never one, nor is a folder in it,
  however its path is written (a symlink that leads into it, another
  letter case), with or without the second opt-in. For a folder that is
  none, setup and `satellites status` say so in one line, and why: nothing
  will be cleaned there (in Xcode's DerivedData: only with the second
  opt-in, in the folders of Xcode that are directly in it).
  They say the same of the folder of the simulators and, on the second
  opt-in, of a folder of Xcode, when a symlink leads to it or another disk
  is mounted at it (and of Xcode's DerivedData when it lies in a git
  checkout). `satellites build-folder` says so for each folder that it
  prints: it answers for the LaunchAgent, which reads `DERIVED_DATA_ROOT`
  from the config file and never from your shell, and for the job that
  launchd has loaded. For a folder directly in Xcode's DerivedData it says
  whether that job cleans it as a folder of Xcode (once Xcode's
  `info.plist` is in it), or that this is unknown, when launchctl does not
  show the job's option; a folder deeper in it is never cleaned, and a
  round keeps every part of the folder of Xcode around it while one of
  them holds it. A round
  with `--apply` also deletes nothing while there is no config file, and
  neither does the `job-sim` that it starts.
- **You can see it.** `satellites auto-cleanup` shows what the next round
  of the installed cleanup would delete: one line for each build folder,
  with the parts that would go. With `KEEP_FREE_GB`, a `keep-free` line
  gives the free space, the value of `KEEP_FREE_GB` and the idle time that
  follows from the two, and each folder that would go by that rule says
  so. It shows the job that launchd has
  loaded, and its first line says when the LaunchAgent's file holds another
  option, when no job is loaded, or when launchctl does not show the option
  (it is unknown then). Its last line prints the command that deletes what
  it showed: `satellites auto-cleanup --apply` runs that same round now,
  with the LaunchAgent's config file and option, not with the settings of
  your shell. A protection only adds: `PROTECTED_SIMS` of your shell counts
  in such a round too, and in a shell that names another config file or
  state folder than the LaunchAgent's, the first line says so, and
  `--apply` deletes nothing. The last line prints no command there, and
  says why: one with the LaunchAgent's config file would not keep what
  only the config file of your shell protects. Where no cleanup is
  installed, or you name an option for Xcode's caches, the round is the
  one of your shell, and the printed command holds every setting that the
  shell gave it: also one that is empty (it takes the place of the one in
  the config file), and a value with a tab or a line break in it, written
  as `$'...'` so that the command stays on one line. Every value that
  holds more than letters, digits and `_ . / -` stands in single quotes,
  so that bash and zsh read the command alike. Each round appends to
  `~/Library/Logs/satellites/auto-cleanup.log`: one line for each build
  folder whose parts it deleted, with their names and their size, one for
  each folder that it kept for a reason that you may want to know (git
  data or an Xcode archive in a part), one for each part that failed (a
  look that could not be made, as at a folder of yours that it cannot open
  or read; a delete that did not work), and a last line. A round with a
  failed part ends with exit 1. `satellites status` shows that last line;
  the lines with the reasons are in that log. Status also shows the
  option of the loaded job, the folders that you listed with what the
  cleanup deletes in them, each one in which it deletes nothing, and the
  value of `KEEP_FREE_GB`: as that job reads them, from its own config
  file. Where a round would stop at a setting (a `KEEP_FREE_GB` that is
  larger than the volume, a listed folder without an absolute path), it
  deletes nothing at all until you fix that: status says so in a line that
  starts with `auto-cleanup settings`, with the reason.
- **You can switch it off at any time.** `satellites setup
  --no-auto-cleanup` stops the job first, also when its file was changed by
  hand, and then removes the file if it is still the one that setup wrote.
  It does nothing else. Its last line says whether the cleanup is off:
  only when no job with its label is loaded, and no LaunchAgent file of it
  is left (a symlink to nothing in its place is such a file). The opt-in
  holds for one config file, the one that names your protected simulators:
  a setup with another config file leaves the cleanup as it is, and
  installs it for that file only with `--auto-cleanup`. And if the config
  file is gone while the cleanup is installed, `satellites setup` stops the
  cleanup before it makes a new config file, because nothing says anymore
  which simulators are protected. Only `--auto-cleanup`, with its opt-in
  line, installs it again. Setup asks launchd too: while a job of the
  cleanup is loaded that setup has no record of, it makes no new config
  file, and says how to stop that job. Nor does `setup --protect-existing
  --apply`.

`satellites auto-cleanup --help` has every rule, and the
[known limits](15-known-limits.md#limits-of-the-tools) say what it does not
protect: above all, a file that you save inside one of the eight parts.

### See what the checkouts of your agents hold

**Experimental, an inventory.** The automatic cleanup removes no checkout:
not with `--apply`, and no option or setting makes it remove one. It lists
them, with what it found in each, and you decide. It prints no command that
removes a checkout, and no line of it says that one can go. Its tests run
it on git repositories that they make themselves; it has had no long run on
a real Mac yet
([what is tested](15-known-limits.md#what-is-tested-and-what-is-not)).

A coding agent makes a checkout of its own for each of its threads: a linked
git worktree (`git worktree add`), in a folder such as
`<repository>/.worktrees/<name>`, or next to the repository. When the
thread ends, nothing removes it. A round of the automatic cleanup looks at
these checkouts in the repositories that you list in the config file (none
by default):

```sh
# in ~/.config/satellites/config: the main checkout of each repository
AUTO_CLEANUP_WORKTREE_REPOS=~/Developer/MyApp,~/Developer/MyLibrary
```

```sh
satellites auto-cleanup    # one line for each checkout; nothing is removed
```

```text
checkout       0.3GB $HOME/Developer/MyApp/.worktrees/fix-login (checkout of $HOME/Developer/MyApp: branch fix-login, at 0123abc; last activity 2026-12-02 (12 days ago); uncommitted: yes (only what git ignores: DerivedData/, build/); unpushed: no)
checkout       1.1GB $HOME/Developer/MyApp/.worktrees/new-icons (checkout of $HOME/Developer/MyApp: branch new-icons, at 4567def; last activity 2026-12-13 (1 day ago); uncommitted: yes (3 changed or new: Sources/Icons.swift, ...); unpushed: yes (2 commits of it on no remote-tracking branch))
checkout       0.2GB $HOME/Developer/MyApp/.worktrees/try-cache (checkout of $HOME/Developer/MyApp: branch try-cache, at 89ab012; last activity 2026-11-20 (24 days ago); uncommitted: unknown (a rebase is in progress in it (rebase-merge in its git folder)); unpushed: unknown (a rebase is in progress in it (rebase-merge in its git folder)))
checkouts: 3 listed, 1.6 GB by size. This is an inventory (experimental): a round removes no checkout, and says of none that it can go. ...
```

What each part of a line means:

- **Its size** is what its files hold on the disk. **Its last activity** is
  the newest date of a file or folder in it, or of its `HEAD`, its index
  and its own git settings in the repository. A tool that only reads the
  checkout leaves no date.
- **uncommitted: yes** when `git status` shows a file that is changed,
  staged or new. It is also `yes` when git shows only files that it
  ignores: the answer then says "only what git ignores". In both cases it
  names the first three that git ignores. Build output is such a file, and
  so is an `.env`: the names tell you which. A folder that git ignores as a
  whole is named as that folder: a round does not look into it. **no**
  means that `git status` shows nothing at all, also no ignored file.
- **unpushed: yes** when the commit of the checkout is on no
  remote-tracking branch of the repository (`refs/remotes`), or when its
  private git folder names such a commit: its reflog (the list of the
  commits that it was at), `ORIG_HEAD`, `REBASE_HEAD` or `FETCH_HEAD`. A
  commit that it was at does not count when a commit on a remote-tracking
  branch holds exactly the same files, or makes the same change to the
  same files. A squash merge leaves that: the remote makes one new commit
  of the branch, and deletes the branch. The answer is then `no`, and
  says so ([when it stays `yes`](15-known-limits.md#limits-of-the-tools)).
  A round makes no fetch, because Satellites makes no network calls: the
  answer goes by what the repository knew at its last fetch or push.
- **unknown**, with the reason, wherever a round has a doubt. It never
  turns a doubt into a `no`. For either answer: git fails when it is asked
  for it, or gives no answer in time. For both answers: git cannot read
  the settings of the checkout, or they name a command; the folder is
  gone, or the checkout and the repository do not name each other; a
  merge, rebase, cherry-pick, revert or bisect is in progress, or the
  private git folder holds anything else that a checkout at rest does not
  have. For `uncommitted`: a file in the checkout that git named neither as
  a file of its commit nor as a new or an ignored one (for a path that is
  too long for it, `git status` has a warning and no line; a round reads
  the folder itself, and compares); a file that git was told not to look at
  (skip-worktree, assume-unchanged); something in the folder of a
  submodule; a folder that cannot be read. For `unpushed`: a commit that
  git cannot read; a reflog that cannot be read.

How a round makes the list:

- **The LaunchAgent writes the list to a file.** A round with `--apply`,
  which is what the LaunchAgent runs every hour, removes no checkout
  either. It writes the same lines to
  `~/Library/Logs/satellites/auto-cleanup-checkouts.txt`, in the place of
  the list before, and the second line of that file says when it was
  written: at the end of the round, after the deletes. Its log
  gets no line for a checkout: only one for a repository whose checkouts
  git could not list (it starts with `failed`), and its last line counts
  the checkouts, when the list was written. `satellites status` shows that
  line, the repositories, and where the list is.
- **A list costs a look at every checkout.** Each round asks git about
  each checkout of the listed repositories, and reads every file in it.
  The list comes last in a round, after everything that the round
  deletes, also on a nearly full disk: no git is started before the last
  delete. It starts no look after 15 minutes (`CLEANUP_BUDGET_SECS`): it
  looks at the checkouts that were made first at the head, and a line says
  how many it did not look at.
- **Every round asks the same git, in the same way:** the one in the
  LaunchAgent's `PATH` (`/usr/bin/git`), also when you start the round in
  a shell with another git, without the `GIT_*` variables of your shell,
  and without your own git config, ignore file and attributes file
  (`~/.config/git`). So the list on your screen is the list of the
  LaunchAgent, and a file that only your own ignore file hides is a new
  file. That git must be 2.36 or newer, and the last line of the list
  names it. git is asked questions only, without optional locks: it
  writes nothing in a checkout.
- **git runs no command that a repository names,** as in the report
  ([below](#remove-old-worktrees-without-losing-work)): its file-system
  monitor and its hooks are switched off for every call. Where the
  settings of a repository name a filter, as `git lfs install --local`
  writes one, git is not run, and the checkouts of that repository are not
  listed. Nor are the ones of a repository with a grafts file.
- **To switch this part off,** remove the line from the config file: the
  next round with `--apply` then removes the list that the last one
  wrote, and says so. A list that it cannot remove is a line that starts
  with `failed`, and exit 1. When you switch the whole cleanup off
  (`satellites setup --no-auto-cleanup`), that list stays where it is,
  with its date in its second line.
- **The report has a list of its own.** `satellites cleanup` reports the
  worktrees of the repositories in `CLEANUP_REPOS` in which nothing
  changed for 14 days. It makes the same look, with the same git, so its
  lines give the same two answers for a checkout: `uncommitted` and
  `unpushed`, each yes, no or unknown. This list is for the repositories
  in `AUTO_CLEANUP_WORKTREE_REPOS`. Neither one removes a checkout.

**Why there is no verdict.** A checkout is not Satellites' own, and nothing
but what it holds says whether it may go. Some of that no look can prove:
a thread that only reads its checkout and will come back to it, a branch
that the remote deleted after the last fetch, a file that git ignores and
that exists nowhere else
([the reasons, one by one](15-known-limits.md#why-the-automatic-cleanup-removes-no-checkout)).
So the list gives facts, and a person decides. Before you remove a checkout
yourself, read
[Remove old worktrees without losing work](#remove-old-worktrees-without-losing-work).

`satellites auto-cleanup --help` has every rule.

### Check nothing is running before you clean up

`satellites active-work-gate` answers one question: is developer work running
right now? It exits 0 (CLEAR), 10 (BUSY) or 20 (UNCERTAIN); treat every code
other than 0 as BUSY. It checks exact process names of your user
(`xcodebuild`, `xctest`, `XCTestAgent`), counts booted simulators, and checks
that each protected simulator still exists. Run it before you delete things
by hand, or from your own scripts.

### Remove old worktrees without losing work

`satellites cleanup` lists old linked worktrees, and never deletes one. For
each it says whether it holds uncommitted files and unpushed commits: yes,
no or unknown, with the reason. That is the look of the automatic
cleanup's inventory
([what each answer means](#see-what-the-checkouts-of-your-agents-hold)),
so a doubt is `unknown`, never a count of zero: a file that git was told
not to look at, a rebase that waits. A commit that only the reflog of a
worktree names counts as unpushed, unless a commit on a remote-tracking
branch holds the same files or makes the same change to the same files, as
after a squash merge.
A worktree counts as old by the date of every file in it. It calls git
without optional locks, so it never blocks a job's git command. It runs no
command that a repository's own git settings name: a repository with a filter
of its own is not looked at, and the report says so. A person decides,
because the part that deletes is where work gets lost: `git worktree remove`
deletes ignored files such as `.env` without a word (with `--force` also
changed and new files), and a write can land between the last check and the
delete. The automatic cleanup removes no worktree either. For the
repositories that you list for it, it says
[what each checkout holds](#see-what-the-checkouts-of-your-agents-hold),
and gives no command and no verdict.

Before you remove a worktree by hand, run in it: `git status --ignored
--untracked-files=all`, `git stash list`, `git reflog`, and `git log
--branches --not --remotes`. That status names every file that git ignores,
also in a folder that git ignores as a whole. Of a folder that is a git
repository of its own (a clone in a `build` folder, a submodule) it names
only the folder: run the same commands in that folder too.

A commit to a private ref (for example `refs/jobs/<id>`) saves tracked and
untracked files, but **not ignored files**. Copy any ignored file that you
need (local config, secrets, data) before you remove the worktree, and check
that the copy opens.

## Example numbers

These examples come from one setup
([how to read them](../README.md#example-numbers)).

- Builds wrote 50-90 GB a day. Build output alone was 40-80 GB a day.
- Killed test runs left 299 GB of test clones in `XCTestDevices`.
- Finished agent worktrees (200-400 MB each): 243 of them filled 92 GB in three
  days.
- In one month, agent threads left 255 linked worktrees on one Mac (86 GB).
  197 of them were clean, had been idle for 3 days or more, and had every
  commit on the remote. `git worktree remove`, run by hand for those, freed
  40 GB. No loss was noticed afterwards, which is no proof that nothing
  was lost.
- One cleanup there, which also deleted test clones and Xcode's DerivedData,
  took free space from 26 GB to 83 GB.
- Deletes often free less than `du` showed, because APFS clones share blocks.
  Only the change in free space is proof.

The next four items come from one Mac with a 1 TB disk, on which 5 to 10
agent threads built and tested iOS apps at once. Their numbers were
measured there; the idle time in the third follows from them by the rule
of `KEEP_FREE_GB`. A GB here is 2^30 bytes, the unit of `KEEP_FREE_GB` and
of `df -g`. These numbers are why version 0.5.0 has `KEEP_FREE_GB`, listed
folders and an eighth folder of build output. None of them is a result of
that version: no round of it has run on that Mac.

- The agents named their own build folders (`xcodebuild -derivedDataPath
  <one folder>/<name of the branch>`). 16 such folders held about 90 GB,
  as `du` counts it, and each had been used within the day: no round of
  version 0.4.0 would have deleted anything in them.
- In 49 hours the free space fell from 238 GB to 99 GB.
- The person of that Mac wanted about 450 GB free. With `KEEP_FREE_GB=450`
  and 99 GB free, on a disk whose LOW-DISK line is 50 GB, a build folder
  goes after 3.8 idle hours. And a round could not have freed that much
  then: 351 GB were missing, and the 16 build folders held about 90 GB in
  all. What held the rest of the disk, a round does not delete.
- 10 of the 16 build folders also held `SDKExplicitPrecompiledModules`,
  with 0.3 to 0.6 GB in each.

## How to set it up

1. Protect your own simulators: `satellites setup --protect <UDID>`. It also
   makes the shared build folder (`~/.derived`) whose build folders the
   report may suggest. (`satellites setup --protect-existing --apply`
   protects every simulator that exists, and nothing more: run `satellites
   setup` after it.) Optional settings in
   `~/.config/satellites/config`: `CLEANUP_DERIVED_ROOTS` (more build folders;
   Xcode's DerivedData is `~/Library/Developer/Xcode/DerivedData`),
   `CLEANUP_TRACE_ROOTS` (the folder where you keep Instruments recordings),
   `CLEANUP_RESULT_ROOTS`, `CLEANUP_REPOS`, `DERIVED_DATA_ROOT`.
2. Run the report and read every line:

   ```sh
   satellites cleanup
   satellites cleanup --only derived-data,simulators
   satellites cleanup --log ~/Library/Logs/satellites/dev-cleanup.log
   satellites cleanup --json            # for an agent: see the section above
   ```

3. For each `would-delete` line that you agree with, look at the item, then run
   the `by hand:` command below it. For the `report` lines: delete test
   clones with `xcrun simctl --set testing delete <UDID>`, after a check, and
   clean Xcode's own DerivedData in Xcode, or list it in
   `CLEANUP_DERIVED_ROOTS`. A build folder that is only reported because
   it holds git data (the packages that Xcode fetched): look at what its
   package checkouts hold, then move the folder to the Trash yourself.
4. [Empty the Trash](#empty-the-trash-to-get-the-space-back) when you are
   sure. Only then is the space free.
5. To watch for low free space, use
   [`satellites health`](09-health-check-and-logging.md), and run the report
   more often when it says LOW-DISK.
6. To let Satellites delete the build output in the build folders that it
   made, and leftover job simulators, by itself, opt in: `satellites setup
   --auto-cleanup`
   ([Keep your disk from filling up](#keep-your-disk-from-filling-up)). Then
   tell your agents to build in `"$(satellites build-folder)"`. Where they
   name their own build folders, list the folder that holds those in
   `AUTO_CLEANUP_BUILD_ROOTS` in the config file. To have build output go
   sooner while less than a given amount is free, set `KEEP_FREE_GB` there
   too. After each change,
   `satellites auto-cleanup` shows what the next round would delete, and
   deletes nothing.
7. To see what the checkouts of your agents hold, list their repositories
   in `AUTO_CLEANUP_WORKTREE_REPOS`, and run `satellites auto-cleanup`
   ([See what the checkouts of your agents hold](#see-what-the-checkouts-of-your-agents-hold)).
   It removes none of them.

## Pitfalls

- **Never use `rm -rf` on simulator folders.** Use `simctl delete`, so that
  CoreSimulator knows.
- **Never delete Xcode archives or `iOS DeviceSupport` automatically.** Report
  them. They are expensive to get back. Old simulator runtimes
  (`xcrun simctl runtime list`) are large too; remove the ones you do not need
  in Xcode's settings, by hand.
- **A gate that never clears does no work.** If you wait for CLEAR before you
  delete, and it never comes, the gate is too strict for a Mac that never
  rests. Use the per-item checks of the report instead. The automatic cleanup
  does not wait for that gate: it keeps a build folder that is locked or in
  use.
- **A build folder that an agent names itself is not cleaned
  automatically**, unless you list the folder that holds it
  (`AUTO_CLEANUP_BUILD_ROOTS`; the second opt-in cleans one directly in
  Xcode's DerivedData). In both cases Xcode's `info.plist` must be in it.
  Only a folder that Satellites got while it was empty has the
  `.satellites-build` file: it is locked while a build of Satellites runs
  in it, and counts as just used when it is handed out. A build folder in
  a listed folder has neither: a build there is seen by its open files
  and its command line. Give agents `satellites build-folder` where you
  can.
- **Keep nothing of your own in a build folder.** The automatic cleanup
  deletes eight folders in it, with all that is in them. Git data, an
  Xcode archive or a second build folder in one of those keeps the whole
  folder, and then nothing in it is cleaned until you take that out. With
  `KEEP_FREE_GB`, a file in one of those folders can go an hour
  after the last change in its build folder, not after 72: the result of
  a test that was told to write there (`-resultBundlePath`), an exported
  app, what a tool wrote by a relative path. Xcode keeps the results of
  tests in `Logs/Test`, which no round deletes: leave them there, or
  name a folder outside the build folder.
- **List a folder that holds build folders, and nothing else.** A round
  takes every folder directly in a listed folder that holds Xcode's
  `info.plist` for a build folder, also a copy of one that you keep
  there. It deletes the eight folders in it by their names, whoever made
  them.
- **Choose a `KEEP_FREE_GB` that a round can reach.** Build output is one
  of the things that fill a disk. Where simulators, runtimes, checkouts or
  other data hold the space, or deletes free less than their sizes (APFS
  clones, a local snapshot of Time Machine), a round cannot free that
  much. It then takes the build output of every build folder that was idle
  for the short time, every hour, and each build in those folders starts
  from nothing: that costs time and load, and the value stays out of reach
  ([one Mac](#example-numbers)). The `done` line of a round, which
  `satellites status` shows, says how much is missing. Lower the value, or
  free the space elsewhere (`satellites cleanup`,
  [`satellites hidden-space`](16-hidden-disk-space.md)).
- **A cleaned build folder is not an empty one.** Its packages, logs and
  test results stay, and nothing removes them by itself. Run `satellites
  cleanup` from time to time: it lists the idle build folders with their
  sizes, in the shared build folder and in the folders of
  `CLEANUP_DERIVED_ROOTS` (list a folder of `AUTO_CLEANUP_BUILD_ROOTS`
  there too). It offers one for the Trash while it holds no git data; one with
  fetched packages in it you delete by hand, after a look.
- **Keep the build folders out of a git checkout.** A build folder with a
  `.git` in a folder above it (up to your home folder) is not cleaned. The
  same holds for every build folder while your home folder itself holds a
  `.git`.
- **Keep the build folders out of Documents, Desktop, Downloads and cloud
  folders.** macOS keeps background jobs out of those, so the automatic
  cleanup could not read them. The same holds for a repository whose
  checkouts it is to list.
- **The list of checkouts is a look at one moment.** It can be an hour old,
  and a thread can come back to its checkout at any time. `unpushed: no`
  is what the repository knew at its last fetch, and a thread that only
  reads its checkout looks idle. Look again before you remove one.
- **An agent that comes back to an old thread finds no checkout** once you
  removed it. Where the checkout was in the folder of the repository
  (`<repository>/.worktrees/<name>`), a tool that makes that folder again
  and runs git in it works in the main checkout, with your own changes. To
  bring a checkout back, use `git -C <repository> worktree add <path>
  <branch>`.
- **A file that git ignores goes with its checkout** when you remove it,
  whatever it holds: `git worktree remove` deletes ignored files without
  a word. The list names the first three that git ignores for each
  checkout, a folder that git ignores as a whole by the name of that
  folder. `git status --ignored --untracked-files=all` in the checkout
  names every file, except in a folder that is a git repository of its
  own: it names that folder only, so run it there too.
- **Check the effect with free space**, not with the sizes of what you
  deleted.
