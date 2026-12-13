# Free up disk space

## The problem

Every Xcode build, test run and simulator writes to the disk. With agents, that
is tens of gigabytes a day of build output, test results and simulators. All of
it can be made again. But a cleanup that deletes a build folder, a simulator or
a worktree **while a job uses it** breaks that job, or loses work that exists
nowhere else.

On a Mac with Xcode, most of the "System Data" in System Settings, Storage, is
usually Xcode output: DerivedData, simulators and their runtimes, and test
clones. Look there first: `du -sh ~/Library/Developer/*`.

## How it works

**The report, [`dev-cleanup`](../scripts/dev-cleanup), never deletes
anything.** Run it whenever you want, as `satellites cleanup`. It gives a
delete command only for an item that it can prove is safe to delete: the item
is idle, nothing uses it, and Satellites made it or it is in a folder that
you opted into. Such an item gets a `would-delete` line and, below it, the
exact command that deletes that one item. You look at the item, then run the
command yourself. Every other item gets a line that says why it is kept
(`keep`) or left to you (`report`). The report has no `--apply`. Nothing is
deleted by itself, unless you opt in to the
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
| derived-data | build folders in the folders that you opted into: the shared build folder that `satellites setup` or `test-change` made (`~/.derived`, with a `.satellites-root` file in it), and the folders that you list in `CLEANUP_DERIVED_ROOTS`; idle 72 h (24 h for Xcode's DerivedData, if you list it). This includes a build folder that holds only the packages that Xcode downloaded and its logs | Xcode's own DerivedData, and any other build folder |
| test-results | `test-change` run folders that test-change marked complete, in those build folders; idle 3 days. A run folder gets no line while its build folder has a `would-delete` line: it goes with that folder | run folders in any other build folder; `.xcresult` bundles in `CLEANUP_RESULT_ROOTS` |
| simulators | simulators that `job-sim` created and recorded, by UDID, with the recorded name: shut down, idle 2 days, their job ended. The command is `satellites job-sim delete <UDID> --apply`, which checks all of that again; it never shuts a simulator down | simulators with the job-sim name prefix but no record; a booted leftover of a killed job (`satellites job-sim reap` lists it) |
| test-clones | nothing | parallel-test clones in `XCTestDevices` (Xcode makes them) |
| instruments | Instruments recordings that `xctrace` wrote (a `.trace` document, a raw `instruments*.ktrace` file) in the folders that you list in `CLEANUP_TRACE_ROOTS` (none by default); idle 7 days | raw `xctrace` recordings in the user temp folder (1-4 GB each), unless you list that folder |
| worktrees | nothing | linked git worktrees of the repos in `CLEANUP_REPOS`, idle 14 days |

The checks behind every `would-delete` line:

- **Only safe roots.** A root must be an absolute folder (a relative setting
  stops the run). It is never your home folder or a folder above it, never a
  broad folder (`Library`, `Documents`, `Desktop`, `Downloads`, `Developer`,
  ...), and never a git checkout.
- **Only direct children of the roots.** Real folders only: no symlinks,
  nothing on another disk than the root, and nothing that a symlink leads to
  outside the root.
- **Only Xcode DerivedData.** A build folder must hold an `info.plist` with a
  `WorkspacePath`, or `Build/Intermediates.noindex`, and no source code at
  its top (`.git`, `Package.swift`, an Xcode project). A folder in which
  Xcode keeps only the packages that it downloaded and its logs counts too:
  nothing at its top but `SourcePackages` (with Xcode's
  `workspace-state.json`, `checkouts` or `repositories`) and `Logs` (with
  Xcode's `LogStoreManifest.plist`). A folder that has only the name of one
  of Xcode's cache folders gets a `report` line.
- **Only recordings that `xctrace` wrote.** In a folder that you list in
  `CLEANUP_TRACE_ROOTS`, a `.trace` document must hold the recording
  template (`form.template`) or a run folder (`Trace1.run`) at its top, and a
  raw recording must be a file named `instruments*.ktrace`. Such a folder is
  never a build-folder root, or inside one. Nothing in the temp folders is
  offered unless you list one.
- **Only what holds nothing of yours.** An item that holds a git repository
  (`.git`) anywhere inside, or a symlink that resolves outside the item, gets
  a `report` line instead. Swift package checkouts
  (`SourcePackages/checkouts`, which most apps have) are the exception: the
  item keeps its `would-delete` line while every checkout is as git made it.
  That means: no changed, new or ignored file; no commit that is on no remote
  branch and no tag; no stash; no file that git was told not to look at
  (skip-worktree, assume-unchanged); a `.git` that is a folder, not a file;
  no other repository inside; and no git setting that could run a command
  (cleanup reads the settings first and does not run git there)
  ([what this check can miss](15-known-limits.md#limits-of-the-tools)).
- **One command for folders inside each other.** If you list two roots, and
  one lies inside a build folder of the other, only the folder at the top
  gets a `would-delete` line. Its command takes the rest with it.
- **Never an Xcode archive.** Not a folder named `*.xcarchive` or `Archives`,
  and not a folder that holds an `.xcarchive` anywhere inside.
- **Idle means nothing inside changed**, not only the folder's own date.
- **In use means kept.** A folder with an open file (`lsof`) is kept, and so
  is one that a command line names (`ps`), itself or something inside it.
  The folder is looked for under the path that the kernel gives for it, a
  relative argument counts from the folder that its process works in, and
  a folder whose name `lsof` prints in another form (a backslash, a tab)
  counts as in use.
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
  above again for that one path and refuses (exit 1) if one fails. Without
  `--apply` it is a dry run.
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
   to the person.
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

Setup says what you opt in to, in these words: "Satellites deletes by
itself, with no Trash and no undo: build folders that it made (satellites
build-folder, test-change), when nothing in them changed for 72 hours (6
when the disk is nearly full), and simulators that its jobs left behind. A
file that you saved inside such a build folder goes with it, and so do the
test results that test-change keeps there. It deletes nothing else, unless
you also opt in to Xcode's own caches (--xcode-caches)."

- **It deletes by origin, not by the look of a folder.** Satellites writes
  a file `.satellites-build` into a build folder only while that folder is
  empty, at the moment it hands the folder to `xcodebuild`. Two commands do
  that: `satellites test-change` and `satellites build-folder` (it prints
  the build folder of a checkout, for `-derivedDataPath`). The file names
  its folder, so a copy of it in another folder proves nothing. Everything
  in a marked folder was written after the mark, so nothing in it has to be
  recognized, and all of it goes. Satellites never writes over a file of
  that name that was there before: such a folder is not one that it made.
- **What a round deletes.** Whole folders only: a build folder with that
  file, directly in `~/.derived` (`DERIVED_DATA_ROOT`), in which nothing
  changed for 72 hours. And simulators that a `job-sim` job left behind:
  each one is given to `satellites job-sim delete`, whose checks decide
  (above), if its folder is a real folder of yours that no symlink leads
  to, holds no Xcode archive, and has its `data` folder in it.
- **A deleted folder leaves an empty one.** In the place of a build folder
  that it deleted, a round leaves an empty folder with a new
  `.satellites-build` file, and with the mode of the folder that was there
  (one that only you could open stays so). A build that kept the path, and
  does not ask `satellites build-folder` again, then still builds in a
  folder that is cleaned. A folder that holds nothing but that file stays
  where it is.
- **A nearly full disk shortens the wait.** While less is free than the
  LOW-DISK line of [`satellites health`](09-health-check-and-logging.md),
  build folders in which nothing changed for 6 hours go too: the oldest
  first, and only until enough is free again. They go last in a round,
  after everything else that it deletes. A round without `--apply`
  frees nothing, so it lists all of them, and each line says that the
  folder goes only while the disk stays that full.
- **In use means locked, open or named.** `test-change`, and `xcodebuild`
  through the build lock, hold a lock on their build folder while they run,
  and `satellites build-folder` gives the folder's file the date of now, so
  a folder that is handed out counts as just used. A round reads that date
  first, and takes no lock on a folder that was handed out since. An older
  one it locks alone, or keeps. Then it asks, as the report does, whether a
  process has a file open in the folder or names it on its command line
  (`lsof`, `ps`). If so, or if those tools give no answer, the folder
  stays. It asks under the path that the kernel gives for the folder, so
  the way `DERIVED_DATA_ROOT` is written does not matter. It reads an
  argument of a process without `//` and `/./`, also inside quotes, and a
  relative one as a path from the folder that the process works in. An
  operator of a shell (`;`, `&`, `|`, `>`, `<`, a parenthesis) ends an
  argument like a space, so `ls <folder>;` names the folder too. A
  folder whose name `lsof` prints in another form (a backslash, a tab)
  stays as well: `lsof` could not show a file in it.
  Right before it moves the folder away, it reads the date once more: a
  build that asked for the folder meanwhile keeps it. It does not wait
  for the gate, so a busy Mac does not stop it.
- **Xcode's own caches are a second opt-in.** Setup says: "Also clear
  Xcode's own caches, as Delete Derived Data does: every folder in Xcode's
  DerivedData in which nothing changed for 72 hours, also one that you
  named yourself, and every shut-down simulator in Xcode's testing set that
  is named "Clone <number> of ..." and was idle 6 hours, whoever made it. A
  file that you saved in them goes with them." Then a round also deletes
  those folders in `~/Library/Developer/Xcode/DerivedData`, unless a
  process has a file open in one, and those simulators, with `xcrun simctl
  --set testing delete`. Xcode gives its clones that name, and the name is
  all that tells a clone from another simulator in that set. A round keeps
  a booted clone, one that `PROTECTED_SIMS` names, and one whose `data`
  folder is a symlink that leads out of its folder.
- **What it keeps.** A symlink, anything on another disk, a hidden folder,
  an Xcode archive and a folder that holds one. Without the second opt-in
  also every folder without its own `.satellites-build` file (also in
  `~/.derived`), and every simulator without a job-sim record. It does not
  look for worktrees or recordings, and it does not look in the Trash; what
  you keep inside a build folder goes with that folder. No setting adds a
  folder to it.
- **Where it deletes nothing, it says so.** The shared build folder must be
  one that Satellites made, or that `setup --auto-cleanup` adopted (a
  `.satellites-root` file in it): a real folder of yours that no symlink
  leads to, named without `..`, not a git checkout, not a broad folder.
  Xcode's DerivedData is never one, nor is a folder in it, however its
  path is written (a symlink that leads into it, another letter case),
  with or without the second opt-in. For a folder that is none, setup and
  `satellites status` say so in one line, and why: nothing will be cleaned
  there (in Xcode's DerivedData: only with the second opt-in, as Xcode's
  caches).
  They say the same of the folder of the simulators and, on the second
  opt-in, of a folder of Xcode, when a symlink leads to it or another disk
  is mounted at it. `satellites build-folder` says so for each folder that
  it prints: it answers for the LaunchAgent, which reads
  `DERIVED_DATA_ROOT` from the config file and never from your shell, and
  for the job that launchd has loaded. For a folder in Xcode's DerivedData
  it says whether that job deletes it as one of Xcode's caches (a folder
  deeper in it only with the whole folder that holds it), or that this is
  unknown, when launchctl does not show the job's option. A round with
  `--apply` also deletes nothing while there is no config file, and neither
  does the `job-sim` that it starts.
- **How a folder goes.** One rename in its own folder, to a hidden name
  (`.satellites-deleting-<16 hex digits>`), then the removal, which follows
  no symlink and leaves no disk. There is no Trash and no undo. If a round
  dies halfway, the next one removes what is left under that name, as long
  as the folder's `.satellites-build` file, which goes last, is in it, and
  after the same checks: what is locked or in use by then, or holds an
  Xcode archive, stays, and the round says why. Before the rename, and
  before it removes such a rest, a round asks whether the path of the
  shared build folder still names the folder that it opened: if you moved
  that one away meanwhile, it deletes nothing more in it.
- **You can see it.** `satellites auto-cleanup` shows what the next round
  of the installed cleanup would delete. It shows the job that launchd has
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
  only the config file of your shell protects. Each round appends to
  `~/Library/Logs/satellites/auto-cleanup.log`: one line for each item that
  it deleted, with its size, one for each part that failed (a look that
  could not be made, as at a folder of yours that it cannot open or read;
  a delete that did not work), and a last line. A round with a failed part
  ends with exit 1. `satellites status` shows that last line, and names the
  file that holds the reasons.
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
protect: above all, a file that you save inside a build folder.

### Check nothing is running before you clean up

`satellites active-work-gate` answers one question: is developer work running
right now? It exits 0 (CLEAR), 10 (BUSY) or 20 (UNCERTAIN); treat every code
other than 0 as BUSY. It checks exact process names of your user
(`xcodebuild`, `xctest`, `XCTestAgent`), counts booted simulators, and checks
that each protected simulator still exists. Run it before you delete things
by hand, or from your own scripts.

### Remove old worktrees without losing work

`satellites cleanup` lists old linked worktrees with their changed files,
unpushed commits and ignored files, and never deletes one. It calls git
without optional locks, so it never blocks a job's git command. It runs no
command that a repository's own git settings name: a repository with a filter
of its own is not looked at, and the report says so. A person decides,
because the part that deletes is where work gets lost: `git worktree remove
--force` deletes ignored files such as `.env` without a word, and a write can
land between the last check and the delete.

Before you remove a worktree by hand, run in it: `git status --ignored`,
`git stash list`, and `git log --branches --not --remotes`.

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
- One cleanup there, which also deleted test clones and Xcode's DerivedData,
  took free space from 26 GB to 83 GB.
- Deletes often free less than `du` showed, because APFS clones share blocks.
  Only the change in free space is proof.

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
   `CLEANUP_DERIVED_ROOTS`.
4. [Empty the Trash](#empty-the-trash-to-get-the-space-back) when you are
   sure. Only then is the space free.
5. To watch for low free space, use
   [`satellites health`](09-health-check-and-logging.md), and run the report
   more often when it says LOW-DISK.
6. To let Satellites delete the build folders that it made, and leftover job
   simulators, by itself, opt in: `satellites setup --auto-cleanup`
   ([Keep your disk from filling up](#keep-your-disk-from-filling-up)). Then
   tell your agents to build in `"$(satellites build-folder)"`.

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
  automatically** (the second opt-in clears one in Xcode's DerivedData).
  Only a folder that Satellites got while it was empty has the
  `.satellites-build` file. Give agents `satellites build-folder`.
- **Keep nothing of your own in a build folder.** The automatic cleanup
  deletes such a folder whole.
- **Keep the build folders out of Documents, Desktop, Downloads and cloud
  folders.** macOS keeps background jobs out of those, so the automatic
  cleanup could not read them.
- **Check the effect with free space**, not with the sizes of what you
  deleted.
