# Set up Satellites on this Mac

This file is for an AI coding agent (Claude Code, Codex or another).
The person asked you to set up Satellites on this Mac. Satellites lets many iOS
simulators and Xcode builds run at once, without running out of memory or
disk space: a guide, small scripts and this file. Follow the steps in order. Talk to the person in plain, short
sentences.

## Rules for you

1. **Ask before each step that installs or changes something.** Show the exact
   command first. Wait for a clear "yes".
2. **Never delete anything without a dry run first.** Show the dry run's
   output. Then ask. Only a clear "yes" lets you run the same command with
   `--apply`.
3. **Never touch the person's own simulators.** Never run `xcrun simctl erase`,
   `delete`, `shutdown all` or `delete unavailable`. Create and delete only the
   one test simulator in step 7, and only through `satellites job-sim`.
4. **Never run `sudo`, and never answer a macOS password or permission
   dialog.** If a step needs an administrator, show the command and let the
   person run it.
5. **No downloads except the ones in step 3** (a `git clone` of Satellites,
   or a Homebrew install, and simslim if the person wants it). Ask for each
   one on its own and wait for a "yes". Satellites itself makes no network
   calls and has no telemetry.
6. **Keep a list of every change** and its undo command. You give it to the
   person in step 9.
7. If a command fails, stop. Show the error. Do not try a workaround that
   these rules do not allow. (A "not found" line of the tool check in step 1
   is not a failure: it only reports a tool that is not required there.)

## Step 1: look at the Mac (read-only)

Run these and keep the output:

```sh
sw_vers -productVersion
xcode-select -p && xcodebuild -version
xcrun simctl list devices available
python3 --version
python3 -c 'import fcntl; print("locks: ok")'
for t in git brew satellites simslim; do command -v "$t" || echo "$t: not found"; done
echo "$SHELL"
```

The `for` line checks four tools, one at a time. It prints the path of each
tool that is there and "not found" for each one that is not, and it does not
fail. A "not found" there is not a failed command. None of the four is
required in this step:

- `git` is needed only to download Satellites in step 3 (Xcode comes with it);
- `brew` (Homebrew) is needed only for a Homebrew install and for simslim;
- `satellites` is not found until step 3, unless Satellites is installed already;
- `simslim` is optional (step 3 asks about it).

Required are macOS, Xcode with an iOS simulator runtime, and `python3`.
Stop and tell the person what is missing if:

- macOS is older than 14.5, or there is no Xcode, or Xcode is older than 16;
- there is no iOS simulator runtime (they install one in Xcode, Settings,
  Components);
- `python3` is missing or older than 3.9 (`xcode-select --install` gives one).

If `satellites` is already installed, also run `satellites status`. Then only
offer the steps that are still missing.

## Step 2: ask which simulators are the person's own

Show the simulator list from step 1: name, UDID, state. Ask:

> Which of these simulators are your own, for example the one where you are
> signed in? Satellites will never touch them. You can also say "none".

Write down the whole UDIDs that the person names. Do not guess.

If the person says "all of them" (common when the Mac has many simulators),
use `satellites setup --protect-existing` in step 4 instead of `--protect`: it
lists every simulator first and changes nothing; with `--apply` it adds the
UDIDs of the listed ones to the config. It leaves out the simulators that
job-sim made and the ones whose runtime is not available; tell the person.

## Step 3: get Satellites (ask first)

- **Satellites is already here:** `satellites --version` works, or you work
  in a clone of this repository (it has `bin/satellites` and `SETUP.md`). Use
  it. Do not download it again.
- **Otherwise, ask:**

  > May I download Satellites with git? The command is:
  > `git clone https://github.com/joshuanewton/satellites.git ~/satellites`

  After a "yes", run it. A clone is not in `PATH`: call it by its full path,
  `~/satellites/bin/satellites`, in place of `satellites` in every step below
  (or, after a "yes", add `~/satellites/bin` to `PATH` in the person's shell
  file). Commands that `satellites` runs find `satellites` by themselves, so
  `~/satellites/bin/satellites capped-run -- satellites simslim-guard ...`
  works. Tell the person: keep the folder where it is; the LaunchAgents run
  the scripts from it. Do not clone into Documents, Desktop, Downloads or a
  cloud folder (iCloud Drive, Dropbox): macOS keeps background jobs out of
  those ("Operation not permitted", or a permission dialog that nobody
  answers).
- **Homebrew instead:** only if the person asks for it, and only if
  `brew info joshuanewton/tap/satellites` works (the tap exists after the
  first release). Then ask, and run `brew install joshuanewton/tap/satellites`.

Then ask about simslim on its own. It is optional:

> May I install simslim (MIT license, by MobAI)? It switches off simulator
> services that tests do not use, to save memory. Satellites calls it only for
> its own disposable simulators. The command is:
> `brew install mobai-app/tap/simslim`

Run it only after a "yes", and only if Homebrew is there. If there is no
Homebrew, tell the person how to get it (<https://brew.sh>; the installer asks
for their password, so they run it). Without simslim, skip step 7.

Then run `satellites --version` and `satellites status`.

## Step 4: install the user-level parts (ask first)

Show the dry run, with the UDIDs from step 2 (leave out `--protect` for "none"):

```sh
satellites setup --dry-run --protect <UDID>,<UDID>
```

For "all of them": first `satellites setup --protect-existing` (shows the
list, changes nothing), then, after a "yes", `satellites setup
--protect-existing --apply`, then `satellites setup --dry-run`.

Explain in one or two sentences each:

- the config file `~/.config/satellites/config` protects their simulators;
- **memguard** starts in observe mode: it logs what it would stop, and stops
  nothing;
- the **load logger** writes down what runs when the Mac is busy;
- there is no cleanup LaunchAgent: `satellites cleanup` only reports, when the
  person runs it.

Ask, then run the same command without `--dry-run`. macOS may show a
"Background Items Added" notice for each LaunchAgent; tell the person that it
is expected.

Then ask about each option on its own. Run `satellites setup` again with the
option only after a "yes". Show `--dry-run` first.

- `--build-lock`: one build lock for every `xcodebuild` of this user, and a
  cap on test workers per test run (1 below 32 GB of RAM, else 2; the number
  of build slots also follows RAM). It puts a small `xcodebuild` in
  `~/.local/share/satellites/bin`. If the shell from step 1 is zsh, it adds
  that folder to the front of `PATH` with a marked block in `~/.zshenv` (also
  read by the shells that agents start), `~/.zprofile` (login shells) and
  `~/.zshrc`. For agents that run `bash -lc`, and for another shell, it prints
  the line to add; show it to the person. New terminals and agent sessions
  use it.
- `--time-machine`: Time Machine skips Xcode build output (DerivedData,
  `~/.derived`, parallel-test clones). This uses `tmutil addexclusion`.

## Step 5: Spotlight for Xcode projects (ask first)

Spotlight indexes every file that Xcode builds write. That costs CPU on a
busy Mac. Ask:

> Spotlight indexes Xcode build output and agent checkouts. May I show you
> how to exclude those folders?

If yes: there is no supported command to exclude one folder, so the person
does it. Open System Settings with `open -b com.apple.systempreferences`. Tell
them to go to Spotlight, then Search Privacy (the names differ a little
between macOS versions), and add:

- `~/Library/Developer/Xcode/DerivedData`
- `~/.derived` (the shared build folders)
- `~/Library/Developer/XCTestDevices`
- the folders where agents keep their checkouts or worktrees

On a Mac that only runs agents, they may instead turn indexing off for the
whole disk: `sudo mdutil -a -i off` (they run it; undo: `sudo mdutil -a -i on`).

## Step 6: cloud files on a Mac that only runs agents (ask first)

Only if the Mac runs agents and nobody uses it by hand: ask if Xcode projects
are in iCloud Drive (or in synced Desktop and Documents folders), Dropbox,
Google Drive or OneDrive. Sync tools upload every build file. Suggest:
projects in a plain folder such as `~/Developer`, and the sync tools off on
this Mac. The person changes this in System Settings or in the sync app.
Do not move their files yourself.

## Step 7: measure one simulator (only with simslim; ask first)

Ask:

> May I create one temporary simulator, measure its memory, slim it, measure
> again, and then delete it? Your own simulators are not touched.

Then run it as one job. job-sim creates the simulator, gives the command its
UDID in `$SIM_UDID`, and deletes the simulator when the command ends (also
when a step fails):

```sh
satellites job-sim run setup-measure --time 2400 -- sh -c '
  satellites capped-run --time 900 -- satellites simslim-guard measure "$SIM_UDID" &&
  satellites capped-run --time 300 -- satellites simslim-guard on "$SIM_UDID" &&
  satellites capped-run --time 900 -- satellites simslim-guard measure "$SIM_UDID"'
```

Report the two numbers. Say that this is one reading on this Mac, not a
benchmark. If a step fails, report the error. If job-sim says that it kept
the simulator, show that line to the person, and run `satellites job-sim
reap` (a report). Do not delete it another way.

## Step 8: a first look (read-only)

```sh
satellites health
satellites cleanup
```

`satellites cleanup` only reports; it never deletes. Show its "would-delete"
lines and the "by hand" command under each. Do not run any of those commands
unless the person asks for that one item after reading its line.

## Step 9: the report

End with one table. One row for each change that you made:

| What changed | How to undo it |
|---|---|
| Downloaded Satellites to `~/satellites` (git clone) | after `satellites undo --apply`: `rm -rf ~/satellites` |
| Homebrew: installed satellites | `brew uninstall satellites` |
| Homebrew: installed simslim | `brew uninstall simslim` |
| Config `~/.config/satellites/config`, protects: <UDIDs> | kept by undo; the person deletes the file if they no longer want it |
| LaunchAgents memguard (observe), load-logger | `satellites undo`, then `satellites undo --apply` |
| Build lock in `~/.local/share/satellites/bin`, PATH block in `~/.zshenv`, `~/.zprofile` and `~/.zshrc` | `satellites undo --apply` |
| Time Machine skips build output | `satellites undo --apply` |
| Spotlight folders (the person added them) | remove them in System Settings |
| One test simulator, created and deleted | nothing to undo |

Leave out the rows for steps that did not happen. Then give the next steps:

- After about a week, read `~/Library/Logs/satellites/memguard.log`. If every
  line is right, switch it on: `satellites setup --apply-memguard`. Later runs
  of `satellites setup` keep this mode. Back to observing:
  `satellites setup --observe-memguard`.
- Run `satellites cleanup` when the disk fills up. It lists what can go, with
  the command for each item; it deletes nothing. Automatic cleanup comes in a
  later version.
- Wrap heavy agent jobs: see "Wrap the heavy work" in
  `docs/14-install-and-commands.md`, and the agent brief in
  `docs/11-background-agents.md`.
