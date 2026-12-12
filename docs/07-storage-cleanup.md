# Storage cleanup: a report, and commands you run by hand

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
anything.** Run it whenever you want, as `satellites cleanup`. For each item
that Satellites made, that is idle and that nothing uses, it prints a
`would-delete` line and, below it, the exact command that deletes that one
item. You look at the item, then run the command yourself. For a folder the
command is `satellites cleanup delete <path> --apply`, which runs all the
checks again (see below) and then moves the folder to your Trash. The report
has no `--apply`, and there is no cleanup LaunchAgent: a delete has to be
right every time, and a report cannot lose work.

**A folder goes to your Trash, never straight to deletion.** `satellites
cleanup delete` renames it into `~/.Trash` on the same disk, under a new name
(`<name> <date> <time>`), and prints that name and the command that puts the
folder back. That command refuses while something is at the old path again,
because a build may have made it anew. If `~/.Trash` is missing, or is on
another disk than the folder, the delete refuses and moves nothing. The space
comes free when you empty the Trash. Simulators are the exception:
`satellites job-sim delete` uses `simctl delete`, so that CoreSimulator
knows. That cannot be undone, so it has the strictest checks (below).

The rule is that **only what Satellites made, or what you listed for it, gets
a `would-delete` line.** Everything else gets a `report` line, for you to
decide.

| Category | `would-delete`, with the command | Only reported |
|---|---|---|
| derived-data | build folders in the shared build folder that `satellites setup` or `test-change` made (`~/.derived`, with a `.satellites-root` file in it), and in folders that you list in `CLEANUP_DERIVED_ROOTS`; idle 72 h (24 h for Xcode's DerivedData, if you list it) | Xcode's own DerivedData, and any other build folder |
| test-results | `test-change` run folders that test-change marked complete; idle 3 days | `.xcresult` bundles in `CLEANUP_RESULT_ROOTS` |
| simulators | simulators that `job-sim` created and recorded, by UDID, with the recorded name: shut down, idle 2 days, their job ended. The command is `satellites job-sim delete <UDID> --apply`, which checks all of that again; it never shuts a simulator down | simulators with the job-sim name prefix but no record; a booted leftover of a killed job (`satellites job-sim reap` lists it) |
| test-clones | nothing | parallel-test clones in `XCTestDevices` (Xcode makes them) |
| instruments | nothing | raw `xctrace` recordings in the user temp folder (1-4 GB each) |
| worktrees | nothing | linked git worktrees of the repos in `CLEANUP_REPOS`, idle 14 days |

The checks behind every `would-delete` line:

- **Only safe roots.** A root must be an absolute folder (a relative setting
  stops the run). It is never your home folder or a folder above it, never a
  broad folder (`Library`, `Documents`, `Desktop`, `Downloads`, `Developer`,
  ...), and never a git checkout. The check compares the folders themselves,
  not their names, so `~/developer` does not get past it on a disk that
  ignores letter case. A root's name is taken literally: a root named
  `dd [x]` never matches a folder named `dd x`.
- **Only direct children of the roots.** Real folders only: no symlinks,
  nothing on another disk than the root. Each item, and each
  `test-change-runs` folder, must be inside its root by its real path: a
  symlink is never followed out of the root.
- **Only Xcode DerivedData.** A build folder must hold an `info.plist` with a
  `WorkspacePath`, or `Build/Intermediates.noindex` (exact letter case), and
  no source code at its top (`.git`, `Package.swift`, an Xcode project). A
  folder that has only the name of one of Xcode's cache folders
  (`ModuleCache.noindex` and the like) gets a `report` line: a name proves
  nothing.
- **Only what holds nothing of yours.** An item that holds a git repository
  (`.git`) anywhere inside, Swift package checkouts
  (`SourcePackages/checkouts`, which can hold local edits), or a symlink that
  resolves outside the item, gets a `report` line instead, and you decide.
  Many build folders of apps with Swift packages hold checkouts, so expect
  `report` lines for them. The check reads every folder inside, but it knows
  a repository only by its `.git` entry, so a bare repository inside build
  output can still get a `would-delete` line (see the known limits in the
  [CHANGELOG](../CHANGELOG.md#known-limits)). That is one reason a delete
  goes to the Trash.
- **Never an Xcode archive.** Not a folder named `*.xcarchive` or `Archives`,
  and not a folder that holds an `.xcarchive` anywhere inside.
- **Idle means nothing inside changed**, not only the folder's own date.
- **In use means kept.** One listing of open files (`lsof`) and of command lines
  (`ps`), taken after the folder walk, in a UTF-8 locale (in the C locale
  `lsof` prints a name such as `Café` with escapes, and it would never match),
  compared in any letter case. A folder with an open file, or named on a
  command line, is kept. If `lsof` or `ps` fails, or the listing does not even
  show the cleanup's own process, the run stops and suggests nothing more.
- **Simulators** are deleted only through `satellites job-sim delete <UDID>
  --apply`. It takes one whole UDID with a job-sim record of the same name,
  whose job no longer runs (its job-sim, and every registered process group
  of its job), and it repeats the report's own checks: Shutdown (it never
  shuts a simulator down), nothing changed in its folder for
  `CLEANUP_SIM_IDLE_DAYS` (2), not in use. It reads `PROTECTED_SIMS` again
  right before the delete. A name prefix alone is never enough: a
  `JOB_SIM_PREFIX` of `iPhone` does not make your stock iPhone simulators
  candidates.
- **One time budget per run:** about 15 minutes. It is soft: the step that
  runs when it ends can take up to two more minutes.
- **The commands check again.** A report can be hours old when you read it.
  `satellites cleanup delete <path>` takes one path, exactly as the report
  prints it, and only a path with a `would-delete` line. It runs the checks
  above again for that one path (root, markers, what it holds, idle, in use)
  and refuses (exit 1) if one fails. Without `--apply` it is a dry run. Its
  own command line, and the shell that started it, do not count as "in use".
- **The commands work from a clone.** Each printed command starts with the
  full path of this install's `satellites` command, so it runs also when
  `satellites` is not in your `PATH`.

### For agents

Satellites proposes; the agent (or the person) chooses, item by item.

1. Read the report as JSON: `satellites cleanup --json` (add `--only
   derived-data,simulators` to limit it). It prints one JSON object:
   `version` (1), `free_gb` (binary GB), `complete`, `stopped` and `items`.
2. Each item has `kind`, `path_or_udid`, `name`, `size_bytes`, `last_used`,
   `reason`, `safe_to_delete`, `why_not` and `delete_command`.
3. Choose only items with `"safe_to_delete": true`. Read their `reason`.
4. Run the `delete_command` of each chosen item, exactly as given, one item at
   a time. It is `<satellites> cleanup delete <path> --apply` for a folder,
   and `<satellites> job-sim delete <UDID> --apply` for a simulator, where
   `<satellites>` is the full path of the `satellites` command. If it refuses
   (exit 1), keep the item and report the reason.
5. Never delete by other means: no `rm`, no `simctl delete`, no Finder. An
   item with `"safe_to_delete": false` has a `why_not` and no command. Show it
   to the person.
6. Tell the person what went to the Trash, and that the disk space comes free
   only when they empty it. Each command prints the folder's new name and
   the command that puts it back.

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
background jobs: the deny rules in
[Agents never block the chat](11-background-agents.md) keep `cleanup` and
`job-sim` from job agents.

### The active-work gate

`active-work-gate` answers one question: is developer work running right now?
It exits 0 (CLEAR), 10 (BUSY) or 20 (UNCERTAIN); treat every code other than
0 as BUSY. It checks exact process names of your user (`xcodebuild`,
`xctest`, `XCTestAgent`), counts booted simulators, and checks that each
protected simulator still exists. Run it before you delete things by hand,
or from your own scripts.

### Worktrees: report, never delete

`dev-cleanup` lists old linked worktrees with their changed files, unpushed
commits and ignored files. It calls git without optional locks, so it never
blocks a job's git command. A person decides, because the part that deletes
is where work gets lost: `git worktree remove --force` deletes ignored files
such as `.env` without a word, and a write can land between the last check
and the delete. The space at stake is small (about 5 GB in one example); the
work is not.

Before you remove a worktree by hand, run in it: `git status --ignored`,
`git stash list`, and `git log --branches --not --remotes`.

A commit to a private ref (for example `refs/jobs/<id>`) saves tracked and
untracked files, but **not ignored files**. Copy any ignored file that you
need (local config, secrets, data) before you remove the worktree, and check
that the copy opens.

## Example numbers

These examples come from one setup
([how to read them](../README.md#example-numbers)). The cleanup there ran
automatically and also deleted test clones and Xcode's DerivedData, which
this report leaves to you.

- Builds wrote 50-90 GB a day. Build output alone was 40-80 GB a day.
- Killed test runs left 299 GB of test clones in `XCTestDevices`.
- Finished agent worktrees (200-400 MB each): 243 of them filled 92 GB in three
  days.
- One cleanup took free space from 26 GB to 83 GB.
- Deletes often free less than `du` showed, because APFS clones share blocks.
  Only the change in free space is proof.

## How to set it up

1. Protect your own simulators: `satellites setup --protect <UDID>` (or
   `satellites setup --protect-existing`, which lists every simulator first).
   setup also makes the shared build folder (`~/.derived`) whose build
   folders the report may suggest. Optional settings in
   `~/.config/satellites/config`: `CLEANUP_DERIVED_ROOTS` (more build folders;
   Xcode's DerivedData is `~/Library/Developer/Xcode/DerivedData`),
   `CLEANUP_RESULT_ROOTS`, `CLEANUP_REPOS`, `DERIVED_DATA_ROOT`.
2. Run the report and read every line:

   ```sh
   satellites cleanup
   satellites cleanup --only derived-data,simulators
   satellites cleanup --log ~/Library/Logs/satellites/dev-cleanup.log
   satellites cleanup --json            # for agents: see "For agents"
   ```

3. For each `would-delete` line that you agree with, look at the item, then run
   the `by hand:` command below it. For the `report` lines: delete test
   clones with `xcrun simctl --set testing delete <UDID>`, after a check, and
   clean Xcode's own DerivedData in Xcode, or list it in
   `CLEANUP_DERIVED_ROOTS`.
4. Empty the Trash when you are sure. Only then is the space free.
5. To watch for low free space, use `satellites health`: it says LOW-DISK
   below 15% free (at most 50 GB), a line that follows the disk size (see
   [Health check](09-health-check-and-logging.md)). Run the report more often
   when free space is low.

## Pitfalls

- **Never use `rm -rf` on simulator folders.** Use `simctl delete`, so that
  CoreSimulator knows.
- **Never `xcrun simctl delete unavailable`.** It can delete your own
  simulator after an Xcode update.
- **Never delete Xcode archives or `iOS DeviceSupport` automatically.** Report
  them. They are expensive to get back. Old simulator runtimes
  (`xcrun simctl runtime list`) are large too; remove the ones you do not need
  in Xcode's settings, by hand.
- **A gate that never clears does no work.** If you wait for CLEAR before you
  delete, and it never comes, the gate is too strict for a Mac that never
  rests. Use the per-item checks of the report instead.
- **Check the effect with free space**, not with the sizes of what you
  deleted.
- **A leftover of a killed job cannot be deleted at once.** `job-sim delete`
  refuses a simulator that changed in the last `CLEANUP_SIM_IDLE_DAYS` (2)
  days, as the report does.
