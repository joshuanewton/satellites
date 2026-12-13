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
4. Never delete by other means (`rm`, `simctl delete`, Finder). Show the
   person the other items, with their `why_not`.
5. The automatic cleanup is the person's choice. You may tell them about it
   (`satellites setup --auto-cleanup`: it deletes by itself, with no Trash and
   no undo, and setup prints in one line what). Never opt in for them, never
   add `--xcode-caches`, and never run `satellites auto-cleanup --apply`
   yourself. Without `--apply`, `satellites auto-cleanup` only shows what a
   round would delete.

## The person asked you to build or test an app on this Mac

Build in the folder that Satellites gives you, and nowhere else:

```sh
xcodebuild build -scheme MyApp -derivedDataPath "$(satellites build-folder)"
```

`satellites test-change` uses the same folder by itself. Satellites marks
such a folder as its own while it is empty, and the automatic cleanup, if
the person opted in, deletes it when nothing in it changed for 72 hours. A
build folder that you name yourself is not cleaned automatically, and fills
the disk.
Keep nothing of your own in a build folder: everything in it goes with it.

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
