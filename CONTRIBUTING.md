# Contributing

Thank you for helping. Issues and pull requests are welcome.

## What helps most

- **Measurements.** A number from your own Mac (model, RAM, cores, Xcode
  version, what ran, before and after) is worth more than an opinion. Use the
  "Share a measurement" issue form.
- **Fixes for the scripts**, with a test that fails without the fix.
- **Corrections** where a page is wrong or out of date for a new macOS or Xcode.

## Before you open a pull request

Run the checks. Both must pass:

```sh
tests/lint.sh     # bash -n, zsh -n, Python 3.9 syntax, plutil; shellcheck if installed
tests/run.sh      # the script tests, about eight minutes; each test has its own time limits
```

To bound the whole run, use `timeout 900 tests/run.sh`. Run one
`tests/run.sh` at a time, because the in-use checks look at every process on
the Mac. CI runs the same checks, plus shellcheck, on macOS. The tests also
scan every tracked file and every commit for personal data; your own name and
email address as a commit's author are fine.

## Rules for scripts

- Keep each script small and readable. One job per script. The `satellites`
  command only picks a script; it holds no logic.
- Shell scripts run on the stock `/bin/bash` (3.2). The `satellites` command is
  zsh. Python scripts run on Python 3.9 or later, standard library only.
- A script reads its settings from the environment or the config file, through
  `scripts/lib/config.sh` or `scripts/lib/satlib.py`. A bad value of a safety
  setting stops the script (exit 64). It never switches a rule off.
- Every script answers `--help` or `-h` as its first argument: usage on stdout,
  exit 0, before it reads the config or changes anything. Usage errors exit 64.
- **Satellites stops or deletes only what Satellites itself started, created
  or recorded**, or what the user listed for it. Everything else is reported.
  If a feature cannot be made safe that simply, make it report-only.
- Anything that deletes must default to a dry run, must carry an ownership
  record (a record file, a marker file, a manifest line), must check right
  before the delete that the item is not in use, and must never touch a
  protected simulator. A folder that a person deletes with a command is never
  removed: it is moved to the user's Trash (`satlib.move_to_trash`), so a
  wrong choice can be undone. The one exception is the automatic cleanup in
  act mode (`scripts/auto-cleanup`), which a person must switch on: it
  removes an Xcode build folder for good, after the report's checks and a
  grace time in a quarantine folder that nothing shortens, from which
  `--restore` puts it back, as its `--help` says. It takes no other kind of
  item. Do not add a second exception, and do not widen this one.
- A process group is signalled only while it is proven to be the one that a
  wrapper started and registered (`satlib.end_groups` checks this right before
  each signal). A wrapper reaps its command only after it has removed the
  registration. A script that stops processes must observe by default.
- No network calls and no telemetry.
- **Test with a fake `HOME`, stub commands and harmless processes only.** Never
  test a deleting or stopping change on a Mac with real work on it. The stubs
  are in `tests/stubs`; add a case to `tests/run.sh`. One stub is for file
  dates: no tool can set the entry date (ctime) of a file back, so in the
  tests it reads as the content date, and `touch -t` makes a fixture old.

## Rules for pages

- Start from an iOS developer's day: Xcode builds, simulators, test runs.
- Give each page and section a title that says the result for the reader. The
  mechanism and the tool name go in the text under it.
- Each page has the same five parts, under the same five titles, so that a
  reader finds them: "The problem", "How it works" (or "What to do"),
  "Example numbers", "How to set it up" and "Pitfalls". Only these titles
  name a part instead of a result.
- Write plain, natural English in full sentences: no hype, no filler, and no
  history of the page. Shorter is better.
- Give numbers with their unit, what was measured, and on what (one app, one
  Mac). Label them as examples, and say when something is an estimate.
- State each caveat once, in [docs/15](docs/15-known-limits.md), and link to it.
- Describe defaults as rules that follow the Mac (RAM, cores, disk), not as
  one person's choice. Write for any reader's Mac: no "we use" or "our Mac".
- No personal data: no names, email addresses, home paths, host names,
  simulator UDIDs, team IDs or bundle IDs from your own setup. Use `$HOME`,
  `<UDID>` and `MyApp`. Remove them from logs before you paste logs in an issue.

## Pull requests

1. Fork the repository, make a branch, and make one change per pull request.
2. Say what you changed, why, and how you tested it.
3. Add a line for users to [CHANGELOG.md](CHANGELOG.md), under "Unreleased".

By contributing you agree that your contribution is under this project's MIT
license, and that you follow the [Code of Conduct](CODE_OF_CONDUCT.md).
