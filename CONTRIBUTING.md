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
  or recorded**, or what the user listed or opted in for it. Everything else
  is reported.
  If a feature cannot be made safe that simply, make it report-only.
- Anything that deletes must default to a dry run, must carry an ownership
  record (a record file, a marker file, a manifest line), must check right
  before the delete that the item is not in use, and must never touch a
  protected simulator. A folder that a person deletes with a command is never
  removed: it is moved to the user's Trash (`satlib.move_to_trash`), so a
  wrong choice can be undone. The one exception is the automatic cleanup
  (`scripts/auto-cleanup`), which a person must opt in to: it removes for
  good eight folders of build output, by their names (`PARTS` in that
  script), inside a build folder that Satellites made (the folder holds
  the `.satellites-build` file that Satellites wrote while it was empty,
  and that names it), inside a build folder with Xcode's `info.plist`
  directly in a folder that the person listed
  (`AUTO_CLEANUP_BUILD_ROOTS`) and, on a second opt-in, inside a folder
  of Xcode's own DerivedData. It is correct by what it cannot reach, not
  by what it checks. Keep it so:
  - The list of parts is a constant. No setting, option or code path adds
    a part, and a round never deletes a build folder itself, a file at its
    top, `SourcePackages`, `Logs`, `test-change-runs`, or a name that is
    not on the list. One setting adds folders in which a round looks for
    build folders (`AUTO_CLEANUP_BUILD_ROOTS`), and none adds a name that
    it deletes there. Such a folder must pass the checks of the shared
    build folder (`satlib.build_root_trouble`), at the start of a round
    and again right before each rename and each removal.
  - `KEEP_FREE_GB` changes when a build folder is cleaned, never what is
    deleted in it or which looks it gets: a folder that goes sooner passes
    every look of one that goes after 72 hours (`Round.sooner` calls
    `Round.folder`).
  - The code that deletes starts no git, and no answer of git decides a
    delete. A round deletes first: the inventory, which alone asks git,
    is its last part. It looks at names: a `.git` above a part or in it,
    a folder with `HEAD` and `objects`, an `*.xcarchive`, the file that
    marks a build folder of Satellites, and what a build leaves in a
    build folder that nobody marked (`nested`). What it cannot read, it
    keeps. Do not add a check that asks git whether something may go. The
    report (`scripts/dev-cleanup`) goes by the same names
    (`satlib.git_name`) before it offers a folder for the Trash, and asks
    git nothing either.
    It makes that look once more after its scans, right before the
    would-delete line, and `cleanup delete` once more right before the
    move (`Reporter.again`).
  - A part is renamed to a hidden name inside its own build folder, looked
    at once more under that name, and only then removed. Right before
    each rename and each removal, the way to the part is asked once more
    (`Round.chain`): every folder on it is still the one that the round
    opened, by device and inode, at its place, and none above the part
    holds a `.git`. Before a removal that question comes once more after
    the last look into the part, so that nothing but the removal itself
    follows it. Keep every delete behind that question.
  - A git checkout is never removed: nothing but its contents says whether
    it may go. The automatic cleanup lists checkouts as an inventory
    (yes, no or unknown for uncommitted files and unpushed commits; any
    doubt is unknown), prints no git or remove command, and gives no
    verdict. Its git calls, which only the inventory makes, keep the
    sealed environment (`satlib.git` and `satlib.GIT_ENV`). The look at
    one checkout is in `satlib` (`checkout_look`), and the report makes
    the same one for the worktrees of `CLEANUP_REPOS`: change it there,
    for both lists, and never turn a doubt into a count or a "no".
  - `tests/run.sh auto_cleanup_invariant` holds the invariant: after a
    round with `--apply`, every byte outside the listed parts is as it
    was, and the round started no git. Add a fixture there for every new
    way in which work could sit in a build folder. `auto_cleanup_chain`
    holds the same for what changes while a round looks: a folder that is
    moved into a checkout, a `.git` that appears, a file that is written
    into a part, a signal that ends the round.
- A process group is signalled only while it is proven to be the one that a
  wrapper started and registered (`satlib.end_groups` checks this right before
  each signal). A wrapper reaps its command only after it has removed the
  registration. A script that stops processes must observe by default.
- No network calls and no telemetry.
- **Test with a fake `HOME`, stub commands and harmless processes only.** Never
  test a deleting or stopping change on a Mac with real work on it. The stubs
  are in `tests/stubs`; add a case to `tests/run.sh`. A test ages a file with
  `touch`, which cannot make its ctime old: in the Python processes of the
  tests the ctime of a file reads as its mtime
  (`tests/fixtures/ctime/sitecustomize.py`, through `PYTHONPATH`). The
  install check runs on a real disk, without it: its round keeps what
  `touch` aged.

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
