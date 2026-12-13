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
[automatic cleanup](#keep-your-disk-from-filling-up).

**A folder goes to your Trash, never straight to deletion.** The command for
a folder, or for a raw recording (a file), is `satellites cleanup delete
<path> --apply`. It runs all the checks again (see below), then renames the
item into `~/.Trash` on the same disk, under a new name (`<name> <date>
<time>`), and prints that name and the command that puts the item back. That command refuses while something is at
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
| instruments | Instruments recordings in the folders that you list in `CLEANUP_TRACE_ROOTS` (none by default): `.trace` documents, from `xctrace` or saved in the Instruments app, and raw `instruments*.ktrace` files; idle 7 days | raw recordings in the user temp folder (1-4 GB each), unless you list that folder; a file that only has the name of a raw recording |
| worktrees | nothing | linked git worktrees of the repos in `CLEANUP_REPOS`, idle 14 days |

The checks behind every `would-delete` line:

- **Only safe roots.** A root must be an absolute folder (a relative setting
  stops the run). It is never your home folder or a folder above it, never a
  broad folder (`Library`, `Documents`, `Desktop`, `Downloads`, `Developer`,
  ...), never a git checkout, and never a folder inside the device folder of
  a protected simulator. That device folder counts by where it really is,
  also when `Devices` is a symlink to another place. The automatic cleanup
  also looks in no folder inside the simulators' folders, and in no root
  that lies inside another root, or holds one.
- **Only direct children of the roots.** Real folders only: no symlinks,
  nothing on another disk than the root, nothing that a symlink leads to
  outside the root, and never a folder that holds the device folder of a
  protected simulator.
- **Only Xcode DerivedData.** A build folder must hold an `info.plist` with a
  `WorkspacePath`, or `Build/Intermediates.noindex`, and no source code at
  its top (`.git`, `Package.swift`, an Xcode project). A folder in which
  Xcode keeps only the packages that it downloaded and its logs counts too:
  nothing at its top but `SourcePackages` (with Xcode's
  `workspace-state.json`, `checkouts` or `repositories`) and `Logs` (with
  Xcode's `LogStoreManifest.plist`), and in those two only what Xcode writes
  there. One file of yours next to them (a source file, your notes) keeps
  the folder. A folder that has only the name of one of Xcode's cache
  folders gets a `report` line.
- **Only Instruments recordings.** In a folder that you list in
  `CLEANUP_TRACE_ROOTS`, a `.trace` document must hold the recording
  template (`form.template`) or a run folder (`Trace1.run`) at its top. A
  document that you saved in the Instruments app has them too, so list only
  a folder whose recordings you can make again. A raw recording must be a
  file named `instruments*.ktrace` that starts as a kernel trace file does;
  a file with only that name gets a `report` line. Such a folder is never a
  build-folder root, or inside one. Nothing in the temp folders is offered
  unless you list one.
- **Only what holds nothing of yours.** An item that holds a git repository
  (`.git`) anywhere inside, the folder of another repository (`.hg`, `.jj`,
  `.svn`), or a symlink that resolves outside the item, gets a `report` line
  instead. Swift package checkouts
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
- **Idle means that nothing inside changed.** Every file and folder inside
  is read, not only the folder's own date. A change is the newer of two
  dates: when the content was written, and when the entry itself changed.
  A move, a copy and an unpacked archive renew the second one, so an old
  folder that arrived today is new. Reading is no change: a folder that a
  tool only reads counts as idle, unless the tool has it open or names it.
- **In use means kept.** An item is kept when a process has a file open in
  it (`lsof`), runs in it, or names it or something inside it on its command
  line (`ps`). This is told by the file itself, not by the spelling of its
  path: a relative path, a symlink, another letter case or
  `/System/Volumes/Data` in front changes nothing. A path that is not there
  yet, such as a file that a job will write, counts as the deepest folder
  above it that is there. That holds for the delete command's own parents
  too: a script that was given the folder as an argument uses it, in the
  report and in the delete alike. Only the words of the delete command
  itself, `delete <path>`, do not count. An item with a control character
  in its path counts as in use, because `lsof` cannot say what is open in
  it. If `lsof` or `ps` fails, the report stops and suggests nothing more,
  and a delete command moves nothing (exit 20).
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
  above again for that one path and refuses (exit 1) if one fails; if a
  check cannot run, it moves nothing and exits 20. Without `--apply` it is
  a dry run.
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
   (exit 1), or cannot run one of its checks (exit 20), keep the item and
   report the reason. "In use" can mean the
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

The report needs a person to read it. On a Mac that builds all day with
nobody at the screen, the **automatic cleanup**
([`auto-cleanup`](../scripts/auto-cleanup)) clears idle Xcode build folders
by itself, in a round every 15 minutes. It takes nothing else, and nothing
is gone for good before a grace time is over. It is off until you opt in,
and it starts in watch mode, in which it deletes nothing:

```sh
satellites setup --auto-cleanup          # opt in: watch mode, it only logs
satellites setup --apply-auto-cleanup    # later: act mode
satellites setup --watch-auto-cleanup    # back to watch mode
satellites auto-cleanup --list           # what act mode took, and still keeps
satellites auto-cleanup --restore <name> # put one of those folders back
```

- **It takes one kind of item, and nothing else:** an Xcode build folder in
  a folder that you opted into, idle for 72 hours (24 in Xcode's own
  DerivedData, if you list it). The report's checks above decide first, and
  they run again right before the move. Of the folders that the report
  offers, the automatic cleanup takes only one that is proven to be Xcode's:
  it holds the `info.plist` in which Xcode names the workspace of the
  build, nothing at its top that Xcode does not put there, and no source
  file where Xcode keeps none. Every other folder that the report offers
  stays for the report, and each round names it in a `left` line, with the
  reason: a folder with only Xcode's packages and logs, one with only the
  marks of a build, one with a file of yours at its top. Recordings, job
  simulators, test results, test clones and worktrees are never taken
  automatically; delete them with the commands of the report. (A result
  bundle inside a build folder goes with that folder. The automatic cleanup
  needs no Trash, so it also takes a build folder that `satellites cleanup`
  keeps only because your Trash is on another disk than the folder.)
- **Watch mode shows you first.** Each round writes to
  `~/Library/Logs/satellites/auto-cleanup.log`: where it looks, each folder
  of your settings that it does not look at (with the reason), one line for
  each build folder that it would delete (with its size), one for each
  folder that it leaves to the report, and a last line with the space that
  this would free. Read that log for a few days. The first round comes 15
  minutes after setup; `satellites auto-cleanup` runs one at once.
- **Act mode acts only where watch mode has looked.** Setup switches to act
  mode only after a round in watch mode has looked at every folder, to its
  end. That round stands for the folder itself (another folder at the same
  path is not that folder), for the cleanup settings, for your protected
  simulators, for the config file and for the version of Satellites. Each
  round in act mode asks the same again. When one of them has changed, act
  mode deletes nothing, and its last line names what changed, with the
  value then and now, until you run one round in watch mode and read its
  lines: `satellites auto-cleanup`. The LaunchAgent reads the config file,
  not the variables of your shell: keep the cleanup settings in that file,
  so that a round that you run by hand counts for it.
- **Nothing is gone for good before the grace time is over.** Act mode does
  not use the Trash, which would free no space, and it deletes nothing at
  once. It renames a build folder into a quarantine folder in its own root
  (`.satellites-quarantine`), and keeps it there for the grace time
  (`CLEANUP_AUTO_GRACE_HOURS`, 24; 1 or more), however little space is
  free. The line of the move gives the time before which the folder is not
  removed, and `satellites auto-cleanup --list` gives the same time;
  `satellites auto-cleanup --restore <name>` puts one folder back at its
  old path. After that time, a round removes the folder for good, but only
  when every check passes again: it is the folder that was moved, in the
  root that it was moved in; that root is still opted in, and is as the
  round in watch mode saw it; no work runs; nothing uses the folder;
  nothing in it has changed since its move; and it is idle for as long as
  your settings ask now. A folder in use waits. A folder in which something
  changed, and what a removal that could not finish has left, is never
  removed by the automatic cleanup: `--list` shows it as kept, without a
  time, until you put it back or remove it by hand.
- **A full disk changes nothing.** The idle time and the grace time are the
  same on a full disk as on an empty one. What waits in quarantine frees no
  space until its time has come: when the disk is nearly full now, free
  space with the report.
- **It stays out of the way of the work that it can see.** A round does
  nothing while a build or a test runs or holds a slot. It asks the
  [active-work gate](#check-nothing-is-running-before-you-clean-up), which
  knows `xcodebuild`, the test runners, `swift-build`, the compilers and
  `xctrace` by name, and it looks at the build slots and the heavy slots,
  again before each item. A
  [heavy job that waits for disk space](03-heavy-job-queue.md#how-it-works)
  holds no slot, so a round can run then. A round ends after about 15
  minutes. It first tries every check; if one cannot run, then or later, it
  deletes nothing more, and its log says why.
- **You can see it, and stop it.** `satellites status` shows its mode, its
  last run and how many items wait in quarantine. Three things stop it.
  `satellites setup --watch-auto-cleanup` switches it back to watch mode. A
  file named `auto-cleanup-off` next to the config file (`touch
  ~/.config/satellites/auto-cleanup-off`; `satellites auto-cleanup --check`
  prints its path) stops it from the next item on. `satellites undo --apply`
  removes it (`satellites undo` alone only shows what it would remove). In
  each case, what waits in quarantine stays there until you put it back or
  remove it. `--list` and `--restore` work without the settings, also when
  the config file does not load.

`satellites auto-cleanup --help` has every rule, and the
[known limits](15-known-limits.md#limits-of-the-tools) say what its checks
cannot see.

### Check nothing is running before you clean up

`satellites active-work-gate` answers one question: is developer work running
right now? It exits 0 (CLEAR), 10 (BUSY) or 20 (UNCERTAIN); treat every code
other than 0 as BUSY. It checks exact process names of your user
(`xcodebuild`, `xctest`, `XCTestAgent`, `swift-build`, `swift-frontend`,
`clang` and `xctrace`; a build by another tool is not seen), counts booted
simulators, and checks that each protected simulator still exists. Xcode's
own build service (`SWBBuildService`) is not in that list, because Xcode
keeps it alive while it is idle: a build inside Xcode shows as its
compilers. Run the gate before you delete things by hand, or from your own
scripts.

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
6. To let Satellites clear idle Xcode build folders by itself, opt in:
   `satellites setup --auto-cleanup`
   ([Keep your disk from filling up](#keep-your-disk-from-filling-up)).
   Everything else stays for the report.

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
  waits for that gate too: when its log shows only skipped rounds, your Mac
  gives it no quiet moment.
- **Keep the build folders out of Documents, Desktop, Downloads and cloud
  folders.** macOS keeps background jobs out of those, so the automatic
  cleanup could not read them: its log then names the folder in a "not
  looked at" line.
- **List only a folder of recordings that you can make again.** Every
  Instruments recording in a folder of `CLEANUP_TRACE_ROOTS` is offered by
  the report once nothing in it has changed for 7 days, also one that you
  saved by hand. Keep the recordings that you want to keep in another
  folder.
- **Keep nothing of yours in a build folder.** The automatic cleanup leaves
  a build folder with a file of yours at its top to the report. Deeper
  inside, among the files that Xcode wrote, it cannot tell your file from
  Xcode's.
- **Check the effect with free space**, not with the sizes of what you
  deleted.
