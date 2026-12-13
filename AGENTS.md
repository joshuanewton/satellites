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
   (`satellites setup --auto-cleanup`: it starts in watch mode and deletes
   nothing). Never switch it to act mode (`--apply-auto-cleanup`) and never
   run `satellites auto-cleanup --apply` yourself: act mode takes idle Xcode
   build folders, and nothing else, and removes each one for good after a
   grace time (24 hours) in a quarantine folder. You may run `satellites
   auto-cleanup --list`, and `satellites auto-cleanup --restore <name>` when
   the person asks you to put a build folder back.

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
