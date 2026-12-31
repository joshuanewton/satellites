# AGENTS.md

Notes for AI coding agents that open this repository.

## The person asked you to set up Satellites

Follow [SETUP.md](SETUP.md), step by step. It says what to check, what to ask,
what to install, and what to report. Do not install or change anything that
SETUP.md does not name.

## The person asked you to free disk space

Satellites proposes; you choose, item by item. See "Let your agent free disk
space" in [docs/07-storage-cleanup.md](docs/07-storage-cleanup.md).

1. Read `satellites cleanup --json`.
2. Choose only items with `"safe_to_delete": true`. Read their `reason`.
3. Run each chosen item's `delete_command` exactly as given, one at a time. It
   checks the item again. If it refuses, keep the item and report the reason.
   A folder goes to the Trash (the command prints where, and how to put it
   back); tell the person that the space comes free when they empty the Trash.
   Do not empty it yourself. On a Mac without a screen, the same page says
   how the person does it.
4. Never delete by other means (`rm`, `simctl delete`, `git worktree
   remove`, Finder). Show the person the other items, with their `why_not`.
   A folder that holds git data is never `safe_to_delete`: so not a build
   folder with fetched Swift packages. The person looks at it, and decides.
5. The automatic cleanup is the person's choice. You may tell them about it
   (`satellites setup --auto-cleanup`: it deletes by itself, with no Trash and
   no undo, and setup prints in one line what). Never opt in for them, never
   add `--xcode-caches`, and never run `satellites auto-cleanup --apply`
   yourself. Without `--apply`, `satellites auto-cleanup` only shows what a
   round would delete.
   Two settings of the config file make it delete more, or sooner, and are
   the person's to write: `AUTO_CLEANUP_BUILD_ROOTS` (folders with build
   folders that Satellites did not make) and `KEEP_FREE_GB` (the free
   space below which build output goes after 1 to 24 idle hours, not
   after 72). You may tell them about both. Never write or change either
   one yourself, and never add a folder to that list.
6. Checkouts (linked git worktrees) are the person's to remove. The
   automatic cleanup removes none. For the repositories that the person
   listed in `AUTO_CLEANUP_WORKTREE_REPOS`, `satellites auto-cleanup` has a
   `checkout` line for each one: where it is, its size, its last activity,
   and whether it holds uncommitted files or unpushed commits (yes, no or
   unknown). That is an inventory: no line says that a checkout can go,
   and none holds a command. Show those lines to the person. Never run `git
   worktree remove` for one yourself, and never add a repository to that
   list.

## The person asked you where the disk space went

When the sizes of the folders do not add up to the space that is gone, run
`satellites hidden-space` (for you: `satellites hidden-space --json`; its
`--help` has the shape). Run it as the person's user, never as root. It only
reads: the disk as `df` counts it, and three readings, each with its size
and its share of that disk: the symbol cache of macOS, deleted files that
processes still have open, and the swap files. See "Let your agent read the
report" in [docs/16-hidden-disk-space.md](docs/16-hidden-disk-space.md).

1. Tell the person what it shows: the disk, each reading with its size and
   its share, the largest first, what the line under a reading says that a
   person can do by hand, and what the report did not look at. It has no
   warning levels: give the numbers. A size of the deleted files is the
   length of a file: the space on the disk can be smaller, or larger.
2. When the deleted files list processes in exit (`in_exit`), say how many
   there are, and that a deleted file that only such a process holds is
   not in the total.
3. A reading that is unknown is not a number. Say that it is unknown, and
   why; do not guess one. Inside a sandbox the deleted files can be
   unknown: then say so, and do not report "none".
4. What to do about a reading is the person's choice. By yourself, never run
   `sudo`, never delete or empty a cache (not with `symbolscache` either),
   and never stop a process that you did not start: not a process that the
   report lists, and no service of macOS.

## The person asked you to build or test an app on this Mac

Build in the folder that Satellites gives you, and nowhere else:

```sh
xcodebuild build -scheme MyApp -derivedDataPath "$(satellites build-folder)"
```

`satellites test-change` uses the same folder by itself. Satellites marks
such a folder as its own while it is empty, and the automatic cleanup, if
the person opted in, deletes the build output in it when nothing in it
changed for 72 hours: eight folders by name (`Build/Products`,
`Build/Intermediates.noindex`, `Index.noindex`, the cache folders and
`SDKExplicitPrecompiledModules`), and never the folder itself. Where the
person set `KEEP_FREE_GB`, that can be 1 hour while less than that is
free. A build folder that you name yourself
is not cleaned automatically, and fills the disk, unless the person
listed the folder that holds it (`AUTO_CLEANUP_BUILD_ROOTS`).
Keep nothing of your own in a build folder: what is in one of those eight
folders goes with it. Write the result of a test (`-resultBundlePath`), a
recording or a log to a folder outside the build folder, never into its
build output. Make no git repository and no worktree in a build
folder either, and name no second build folder inside one: one in its
build output keeps the whole folder, and it is then never cleaned.

## The person asked you to change Satellites itself

- Read [CONTRIBUTING.md](CONTRIBUTING.md) first.
- Run the checks before you say that you are done:

  ```sh
  tests/lint.sh
  tests/run.sh        # or: timeout 900 tests/run.sh
  ```

- The tests use a fake home folder and stubs. Never test a script against real
  simulators, real LaunchAgents or real files outside `tests/.tmp`. Never run
  `--apply` outside the tests.
- Shell scripts run on the stock `/bin/bash` 3.2. Python scripts run on Python
  3.9 with the standard library only. The `satellites` command is zsh.
- No personal data in any file: no names, email addresses, home paths, host
  names, simulator UDIDs, team IDs or bundle IDs. Use `$HOME`, `<UDID>` and
  `MyApp`.
