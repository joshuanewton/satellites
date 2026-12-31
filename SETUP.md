# Set up Satellites on this Mac

This file is for an AI coding agent that a person has asked to set up
Satellites on this Mac. Satellites is a set of small scripts and guides for a
Mac that runs many Xcode builds and iOS simulators at once: they queue heavy
jobs, limit test runs and report what fills the disk. Follow the steps in
order, and talk to the person in plain, short sentences.

## Rules for you

1. **Ask before each step that installs or changes something.** Show the exact
   command first, and wait for a clear "yes".
2. **Never delete anything without a dry run first.** Show the dry run's
   output, then ask. Only a clear "yes" lets you run the same command with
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
7. **If a command fails, stop and show the error.** Do not work around it.
   Two results are not failures: a "not found" line of the tool check in
   step 1, and a verdict of `satellites health` (exit code 0 to 4) in step 8.

## Step 1: check that the Mac is ready (read-only)

Run this block as one command and keep the output. It fails (exit 1) when
something that Satellites needs is missing:

```sh
sw_vers -productVersion
ok=1
xcode-select -p && xcodebuild -version || ok=0
xcrun simctl list devices available || ok=0
xcrun simctl list runtimes available | grep -q iOS || { echo "no iOS simulator runtime"; ok=0; }
python3 --version && python3 -c 'import fcntl; print("locks: ok")' || ok=0
for t in git brew satellites simslim; do command -v "$t" || echo "$t: not found"; done
echo "$SHELL"
[ "$ok" -eq 1 ] || { echo "not ready: Xcode, simctl, an iOS simulator runtime or python3 is missing" >&2; false; }
```

The `for` line prints the path of each tool that is installed and "not found"
for each one that is missing. It never fails, and none of the four tools is
required at this point: `git` is needed only for the download in step 3
(Xcode comes with it), `brew` (Homebrew) only for a Homebrew install and for
simslim, `satellites` is not found until step 3 unless it is installed
already, and `simslim` is optional.

What is required is Xcode with an iOS simulator runtime, and `python3`. Stop
(rule 7) and tell the person what is missing if the block fails, or if its
output shows one of these:

- there is no Xcode, or Xcode is older than 16;
- `xcode-select -p` prints `/Library/Developer/CommandLineTools`: Xcode may
  be installed, but the command line tools are selected instead of it;
- there is no iOS simulator runtime (to add one: Xcode, Settings, Components);
- `python3` is missing or older than 3.9 (`xcode-select --install` gives one).

On a new Mac, or a headless one where nobody has opened Xcode, show the person
these commands. They run them, because each one needs an administrator or a
download (rules 4 and 5), and then you repeat this step:

- `sudo xcode-select -s /Applications/Xcode.app` selects the full Xcode, if
  the command line tools are selected.
- `sudo xcodebuild -license accept` accepts the Xcode license; until then,
  `xcodebuild`, `simctl` and `git` stop with a license message.
- `sudo xcodebuild -runFirstLaunch` installs the components that Xcode adds
  when someone first opens it, which `simctl` needs.
- `xcodebuild -downloadPlatform iOS` downloads an iOS simulator runtime
  (several GB), without which no simulator can be created.

On a macOS older than 15, say that Satellites is untested there, and go on
only if the person agrees.

If `satellites` is already installed, also run `satellites status`, and then
offer only the steps that are still missing.

## Step 2: ask which simulators are the person's own

Show the simulator list from step 1: name, UDID, state. Ask:

> Which of these simulators are your own, for example the one where you are
> signed in? Satellites will never touch them. You can also say "none".

Write down the whole UDIDs that the person names. Do not guess.

If the person says "all of them" (common when the Mac has many simulators),
step 4 uses `satellites setup --protect-existing` instead of `--protect`. It
leaves out the simulators that job-sim made and the ones whose runtime is not
available, so tell the person.

## Step 3: get Satellites (ask first)

- **Satellites is already here:** `satellites --version` works, or you work
  in a clone of this repository (it has `bin/satellites` and `SETUP.md`). Use
  it. Do not download it again.
- **Otherwise, ask:**

  > May I download Satellites with git? The command is:
  > `git clone https://github.com/joshuanewton/satellites.git ~/satellites`

  After a "yes", run it. A clone is not in `PATH`: call it by its full path,
  `~/satellites/bin/satellites`, in place of `satellites` in every step below.
  Or, after a "yes", add the line `export PATH="$HOME/satellites/bin:$PATH"`
  to `~/.zshenv` if the shell from step 1 is zsh (every zsh reads that file,
  including `zsh -c` and the shells that agents start; if `echo "$ZDOTDIR"`
  prints a folder, add the line to `$ZDOTDIR/.zshenv` as well, because a zsh
  that starts with `ZDOTDIR` set reads that file and not `~/.zshenv`), or to
  `~/.bash_profile` if it is bash (login shells read it; a plain `bash -c`
  reads no start file and needs the full path). Commands that `satellites`
  runs find `satellites` by themselves, so
  `~/satellites/bin/satellites capped-run -- satellites simslim-guard ...`
  works. Tell the person to keep the folder where it is, because the
  LaunchAgents run the scripts from it. Do not clone into Documents, Desktop,
  Downloads or a cloud folder (iCloud Drive, Dropbox): macOS keeps background
  jobs out of those ("Operation not permitted", or a permission dialog that
  nobody answers).
- **Homebrew instead:** only if the person asks for it, and only if
  `brew info joshuanewton/tap/satellites` finds the formula. Then ask, and
  run `brew install joshuanewton/tap/satellites`.

Then ask about simslim on its own. It is optional:

> May I install simslim (MIT license, by MobAI)? It switches off simulator
> services that tests do not use, to save memory. Satellites calls it only for
> its own disposable simulators. The command is:
> `brew install mobai-app/tap/simslim`

Run it only after a "yes", and only if Homebrew is there. If there is no
Homebrew, tell the person how to get it (<https://brew.sh>; the installer asks
for their password, so they run it). Without simslim, skip step 7.

Then run `satellites --version` and `satellites status`.

## Step 4: protect the simulators and start the monitors (ask first)

Show the dry run, with the UDIDs from step 2 (leave out `--protect` for "none"):

```sh
satellites setup --dry-run --protect <UDID>,<UDID>
```

For "all of them", first run `satellites setup --protect-existing`, which
lists every simulator and changes nothing. After a "yes", run `satellites
setup --protect-existing --apply`. It only saves that list in the config, so
go on with `satellites setup --dry-run`.

Explain each of these in a sentence or two:

- the config file `~/.config/satellites/config` protects their simulators;
- **memguard** starts in observe mode: it logs what it would stop, and stops
  nothing;
- the **load logger** writes down what runs when the Mac is busy;
- nothing is deleted by itself: `satellites cleanup` only reports, when the
  person runs it. The automatic cleanup is an option of its own (below).

Ask, then run the same command without `--dry-run`. macOS may show a
"Background Items Added" notice for each LaunchAgent; tell the person that it
is expected. If nobody is logged in at the Mac's screen (you work over SSH),
tell the person that the LaunchAgents load at the next login.

Then ask about each option on its own. Show `--dry-run` first, and run
`satellites setup` again with the option only after a "yes".

- `--build-lock`: one build lock for the `xcodebuild` runs of this user, and
  a cap on test workers per test run (1 below 32 GB of RAM, else 2; the number
  of build slots also follows RAM). It puts a small `xcodebuild` in
  `~/.local/share/satellites/bin`. If the shell from step 1 is zsh, it adds
  that folder to the front of `PATH` with a marked block in `~/.zshenv`,
  `~/.zprofile` and `~/.zshrc`. For agents that run `bash -lc`, and for any
  other shell, it prints the line to add; show it to the person. New
  terminals and agent sessions pick the lock up.
- `--auto-cleanup`: the automatic cleanup, one more LaunchAgent. It has no
  trial mode: every hour, from its first round, it deletes for good. It is
  experimental (no long run on a real Mac yet): say so. The dry run prints
  what the person opts in to, in a line that starts with `opt-in`. Read
  that line to the person word for word, and run setup with this option
  only after a clear "yes" to it:

  > Satellites deletes by itself, with no Trash and no undo: the build output
  > in build folders that it made (satellites build-folder, test-change), when
  > nothing in such a folder changed for 72 hours (6 when the disk is nearly
  > full), and simulators that its jobs left behind. The build output is eight
  > folders, with all that is in them: Build/Intermediates.noindex,
  > Build/Products, Index.noindex, ModuleCache.noindex, SDKStatCaches.noindex,
  > SymbolCache.noindex, CompilationCache.noindex and
  > SDKExplicitPrecompiledModules. A file that you saved in one of them goes
  > with it. The build folder itself stays, with everything else in it. It
  > deletes nothing else, and nothing sooner, unless you also opt in to
  > Xcode's own caches (--xcode-caches), or, in the config file, list folders
  > with build folders that Satellites did not make (AUTO_CLEANUP_BUILD_ROOTS)
  > or set the free space below which build output goes after 1 to 24 idle
  > hours (KEEP_FREE_GB). Setup says what the config file names, in a line
  > that starts with note.

  If `~/.derived` was there before, the dry run also has a line that starts
  with `would   adopt`: setup then makes that folder the one in which the
  cleanup deletes. If it prints a `note` line that the automatic cleanup
  will delete nothing in a folder, read that line to the person too. If it
  prints a `note` line that names `AUTO_CLEANUP_BUILD_ROOTS` (the cleanup
  also deletes build output in the build folders in those folders) or
  `KEEP_FREE_GB` (it deletes build output sooner while less than that is
  free), the config file sets that setting: read that line to the person
  word for word too. The cleanup that is installed reads both settings at
  its next round, with no new opt-in. Never write either setting into the
  config file yourself, and never change one: the person chooses the
  folders and the value. If it prints a `note` line that the settings of
  the automatic cleanup are wrong, read it to the person too: setup then
  refuses the LaunchAgent, and a cleanup that is installed already deletes
  nothing until the person fixes the setting. If it
  prints a `note` line that the automatic cleanup lists the checkouts of
  their agents, the config file names repositories in
  `AUTO_CLEANUP_WORKTREE_REPOS`: tell the person that this part only lists
  (experimental, an inventory), and that no round removes a checkout. Never
  add a repository to that list yourself: the person lists them. And never
  remove a checkout that the list names: the list says what a checkout
  holds, not that it can go, and the person decides.
  `satellites auto-cleanup` shows at any time what the next round would
  delete, and deletes nothing. Never run it with `--apply` yourself.
  `satellites setup --no-auto-cleanup` switches it off again: it stops the
  job, removes its file, and does nothing else, so give it no other option.
  Its last line says whether the cleanup is off; if it says "NOT off", read
  the `FAILED` line to the person.
  If setup says that the config file was gone and that it stopped the
  automatic cleanup, read that `note` line to the person: their protected
  simulators must be listed again, and only a new "yes" to the `opt-in`
  line brings the cleanup back. The same holds when setup says that the
  automatic cleanup stays as it is, because the person opted in with
  another config file: only a new "yes" installs it for this one.
- `--xcode-caches`: a second opt-in, only with or after `--auto-cleanup`. Ask
  for it on its own, with the words of its `opt-in` line, and only if the
  person wants Xcode's own build folders cleared too:

  > Also clear Xcode's own caches: the same eight folders in every folder of
  > Xcode's DerivedData that holds Xcode's info.plist, also in one that you
  > named yourself, when nothing in that folder changed for 72 hours; the four
  > cache folders at the top of Xcode's DerivedData (ModuleCache.noindex,
  > SDKStatCaches.noindex, SymbolCache.noindex, CompilationCache.noindex),
  > each when nothing in it changed for 72 hours; and every shut-down
  > simulator in Xcode's testing set that is named "Clone <number> of ..." and
  > was idle 6 hours, whoever made it. A file that you saved in one of those
  > folders goes with it.

  `satellites setup --no-xcode-caches` takes it back.
- `--time-machine`: Time Machine skips Xcode build output (DerivedData,
  `~/.derived`, parallel-test clones). This uses `tmutil addexclusion`, only
  for a folder that setup's safety check says is safe: never the home folder
  or a folder above it, a broad folder, a folder inside a git checkout, or a
  folder that holds a git repository (Swift package checkouts apart). The
  check reads every folder inside, which can take minutes. A folder that it
  refuses stays in the backup, and setup exits 1. If the check cannot read a
  folder to the end, setup excludes nothing at all, says why and exits 1.

## Step 5: keep Spotlight off the build folders (ask first)

Ask:

> Spotlight indexes every file that Xcode builds write, which costs CPU on a
> busy Mac. May I show you how to exclude the build folders and the agents'
> checkouts?

If the answer is yes, the person has to do it, because no supported command
excludes one folder. Open System Settings with
`open -b com.apple.systempreferences`, and tell them to go to Spotlight, then
Search Privacy (the names differ a little between macOS versions), and add:

- `~/Library/Developer/Xcode/DerivedData`
- `~/.derived` (the shared build folders)
- `~/Library/Developer/XCTestDevices`
- the folders where agents keep their checkouts or worktrees

On a Mac that only runs agents, they may instead turn indexing off for the
whole disk with `sudo mdutil -a -i off` (they run it; `-i on` undoes it).

## Step 6: keep build files out of the cloud (ask first)

Do this step only if the Mac runs agents and nobody uses it by hand. Ask
whether Xcode projects are in iCloud Drive (or in synced Desktop and
Documents folders), Dropbox, Google Drive or OneDrive, because sync tools
upload every build file. Suggest keeping projects in a plain folder such as
`~/Developer` and turning the sync tools off on this Mac. The person changes
this in System Settings or in the sync app; do not move their files yourself.

## Step 7: measure what a slim simulator saves (only with simslim; ask first)

Ask:

> May I create one temporary simulator, measure its memory, slim it, measure
> again, and then delete it? Your own simulators are not touched.

Then run it as one job. job-sim creates the simulator, gives the command its
UDID in `$SIM_UDID`, and deletes the simulator when the command ends, even if
a step fails:

```sh
satellites job-sim run setup-measure --time 2400 -- sh -c '
  satellites capped-run --time 900 -- satellites simslim-guard measure "$SIM_UDID" &&
  satellites capped-run --time 300 -- satellites simslim-guard on "$SIM_UDID" &&
  satellites capped-run --time 900 -- satellites simslim-guard measure "$SIM_UDID"'
```

Report the two numbers, and say that this is one reading on this Mac, not a
benchmark. If a step fails, report the error. If job-sim says that it kept
the simulator, show that line to the person and run `satellites job-sim
reap`, which only reports. Do not delete the simulator in any other way.

## Step 8: check the Mac's health and disk space (read-only)

```sh
satellites health; code=$?
if [ "$code" -le 4 ]; then satellites cleanup; else echo "satellites health failed: exit code $code is not a verdict" >&2; false; fi
```

Run the two lines as one command. The exit code of `satellites health` is its
verdict, not a failure: 0 `OK`, 1 `WAIT`, 2 `STOP`, 3 `UNKNOWN`,
4 `LOW-DISK`. Tell the person the verdict line. After `LOW-DISK` the cleanup
report is what they need next. Any other exit code is a failed command: the
second line then says so, skips the cleanup report and fails, so stop there
(rule 7).

When the disk is low, the report of `satellites health` has a line that
points to `satellites hidden-space`. It changes no verdict. Show that line
to the person, and say that the command is a report, and only reads.

`satellites cleanup` only reports; it never deletes. Show its "would-delete"
lines and the "by hand" command under each. Do not run any of those commands
unless the person asks for that one item after reading its line.

## Step 9: tell the person what changed, and how to undo it

End with one table. One row for each change that you made:

| What changed | How to undo it |
|---|---|
| Downloaded Satellites to `~/satellites` (git clone) | after `satellites undo --apply`: look for files of your own with `git -C ~/satellites status --short --ignored`, then move the folder to the Trash (in the Finder, or `mv ~/satellites ~/.Trash/`) |
| `PATH` line for `~/satellites/bin` in `~/.zshenv` (and `$ZDOTDIR/.zshenv`) or `~/.bash_profile` | delete that line |
| Homebrew: installed satellites | `brew uninstall satellites` |
| Homebrew: installed simslim | `brew uninstall simslim` |
| Config `~/.config/satellites/config`, protects: <UDIDs> | kept by undo; the person deletes the file if they no longer want it |
| LaunchAgents memguard (observe), load-logger, and auto-cleanup (with or without Xcode's caches) if the person opted in | `satellites undo`, then `satellites undo --apply`; the automatic cleanup alone: `satellites setup --no-auto-cleanup` |
| Build lock in `~/.local/share/satellites/bin`, PATH block in `~/.zshenv`, `~/.zprofile` and `~/.zshrc` | `satellites undo --apply` |
| Time Machine skips build output | `satellites undo --apply` |
| Spotlight folders (the person added them) | remove them in System Settings |
| One test simulator, created and deleted | nothing to undo |

Leave out the rows for steps that did not happen. Then give the next steps:

- After about a week, read `~/Library/Logs/satellites/memguard.log`. If every
  line is right, run `satellites setup --apply-memguard`. Later runs of setup
  keep that mode, and `satellites setup --observe-memguard` switches back.
- If the automatic cleanup is installed: without the second opt-in it
  cleans only build folders that Satellites made, and the ones in a folder
  that the person listed in `AUTO_CLEANUP_BUILD_ROOTS`, so tell agents to
  build with `-derivedDataPath "$(satellites build-folder)"` or with
  `satellites test-change`. Where the agents name their own build folders,
  tell the person that they can list the folder that holds those, and that
  they can set the free space below which build output goes sooner
  (`KEEP_FREE_GB`): both are theirs to write into the config file
  (`docs/07-storage-cleanup.md` says what each one does).
  `~/Library/Logs/satellites/auto-cleanup.log` has a line for each build
  folder whose build output it deleted, and `satellites auto-cleanup` shows
  what the next round would delete. It deletes eight folders of build
  output in such a build folder, and never the folder itself, its packages,
  its logs or its test results. `satellites cleanup` lists what is left
  of an idle build folder, and offers it for the Trash only while it holds
  no git data (so not with fetched Swift packages in it: the person looks
  at such a folder, and decides). For a build folder in a folder of
  `AUTO_CLEANUP_BUILD_ROOTS`, `satellites cleanup` does so only when the
  person lists that folder in `CLEANUP_DERIVED_ROOTS` too. The automatic
  cleanup removes no checkout. Where the config file lists repositories
  for it, it lists their checkouts, with what each one holds, for the
  person.
- Run `satellites cleanup` when the disk fills up: it lists what could go,
  with a delete command for each item that it can prove is safe, and deletes
  nothing itself. A folder that holds git data never gets a command. A
  folder goes to the Trash, and the space comes free when
  the person empties it (`docs/07-storage-cleanup.md` says how on a Mac
  without a screen).
- When the sizes of the folders do not add up to the space that is gone, run
  `satellites hidden-space`. It only reads, and shows disk space in three
  places that a listing of your own folders does not show: the symbol cache
  of macOS, deleted files that processes still have open, and the swap
  files (`docs/16-hidden-disk-space.md`). What to do about a reading is the
  person's choice.
- Queue and limit heavy agent jobs: see "Queue builds and limit test runs" in
  `docs/14-install-and-commands.md`, and the agent brief in
  `docs/11-background-agents.md`.
