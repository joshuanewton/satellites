# Builds share the CPU

**Experimental.** No real build has held a slot of the build lock in a test
([what is tested](15-known-limits.md#what-is-tested-and-what-is-not)).

## The problem

Five agents work on your app, and each one runs `xcodebuild`. They do not know
about each other's builds, so five Xcode builds and five test runs start at
the same time. Each `xcodebuild test` can also clone the simulator for
parallel test workers. The Mac stops responding.

## How it works

1. **One build lock for `xcodebuild`, for your user account.** A small script
   named `xcodebuild` sits before `/usr/bin` in `PATH`. It gives a build a
   slot or makes it wait; info queries (`-list`, `-showBuildSettings`,
   `-version`, ...) never wait. If Satellites is gone (uninstalled without
   `undo`), the script runs `/usr/bin/xcodebuild` and says so. The lock
   folder is in your home folder, so other user accounts on the Mac have
   their own lock.
2. **A cap on test workers.** Every `test` and `test-without-building` run gets
   at most 2 parallel test workers (1 on a Mac with less than 32 GB of RAM;
   `TEST_WORKERS_MAX` changes it) and one simulator destination at a time.
   Higher values from the caller are lowered.

`xcodebuild` itself holds the lock. The script opens the lock file on a file
descriptor (16), locks it (`flock`, through Python), and then replaces itself
with the real `xcodebuild` (`exec`), which keeps your umask. The slot frees
when `xcodebuild` and its children exit. `heavy-slot` uses another descriptor
(19), so a build inside a heavy slot keeps both.

## Speed up repeat builds and save disk space

Agents like fresh build folders: `-derivedDataPath /tmp/build-1234`. Each
fresh folder is a full build from zero, and gigabytes that nobody deletes.
Give each checkout one build folder instead, and reuse it: pass
`-derivedDataPath "$(satellites build-folder)"` every time. It prints one
folder per checkout, in `~/.derived`, so agents in separate worktrees get one
folder per worktree. `test-change` does this for you, and
[`satellites cleanup`](07-storage-cleanup.md) lists the folders that have
gone idle.

Satellites marks such a folder as its own (a `.satellites-build` file, which
names the folder) while the folder is empty: in `satellites build-folder`
and in `test-change`. Each call gives that file the date of now, so a folder
that is handed out counts as just used. With the build lock, `xcodebuild`
also holds a lock on a marked folder while it runs (descriptor 20), and
`test-change` holds one until it ends. The
[automatic cleanup](07-storage-cleanup.md#keep-your-disk-from-filling-up),
if you opt in, deletes the build output in a marked folder only when it
gets that lock alone, and no process has a file open in the folder or
names it. It never deletes the folder itself, or the packages that Xcode
fetched into it. A folder that you name yourself gets no mark and no lock:
the automatic cleanup cleans it only when you list the folder that holds
it, and then sees a build in it by its open files and its command line.

## Example numbers

These examples come from two Macs
([how to read them](../README.md#example-numbers)).

On a 10-core, 24 GB Mac, before the lock:

- Two parallel builds plus 6-10 simulators took the load to 349. Every remote
  session dropped.
- One uncapped test run started 4-5 simulator clones and took the load to 1,008.
- Even a run with 2 clones reached load 620-790. On a Mac with this much RAM,
  the defaults are 1 test worker and 1 build slot.

On an 18-core, 64 GB Mac with 3 build slots (the default for 64 GB), going
from 1 to 2 test workers, on the same app and commit:

| | 1 worker | 2 workers |
|---|---|---|
| Full test suite | 68.7 min | 35.5 min |
| Fast test plan | 8.5 min | 5.0 min |

The load stayed at 40-70 and the memory guard stopped nothing. This compares
1 and 2 test workers; it does not measure the lock itself.

## How to set it up

1. Install the lock:

   ```sh
   satellites setup --build-lock --no-agents
   ```

   It puts a small `xcodebuild` in `~/.local/share/satellites/bin`, a folder
   of its own. If your shell is zsh, it puts that folder first in `PATH` with
   a marked block in three files: `~/.zshenv` (every zsh reads it, including
   the non-interactive shells that agent CLIs start), `~/.zprofile` (in a
   login shell, macOS's `/etc/zprofile` moves `PATH` entries from `~/.zshenv`
   behind `/usr/bin`, and `~/.zprofile` runs after it) and `~/.zshrc`. Agents
   that run their tools with `bash -lc` or `sh -lc` read `~/.bash_profile` or
   `~/.profile` instead: setup prints the line to add there, and for any shell
   that is not zsh. `satellites undo --apply` removes the blocks in place.
   setup never overwrites an `xcodebuild` that it did not make.
2. Open a new terminal. `which xcodebuild` must show
   `~/.local/share/satellites/bin/xcodebuild`. Check the shells that your
   agents use too, for example `zsh -lc 'command -v xcodebuild'` and
   `bash -lc 'command -v xcodebuild'`. Restart agent sessions, so that they
   get the new `PATH`.
3. Set the slots in `~/.config/satellites/config` if the default is wrong for
   you. The default is 1 slot per 20 GB of RAM, from 1 to 4 (so 1 for 24 GB
   and 3 for 64 GB). See
   [Size your Mac](13-sizing-the-mac.md).
4. Tell agents in their brief: "Use `-derivedDataPath "$(satellites
   build-folder)"`. Do not run `clean`. Run long builds in the background."
5. Check it: start two builds in two terminals with `BUILD_LOCK_SLOTS=1`. The
   second prints `waiting for a build slot`.

## Pitfalls

- **Count the builds that the lock does not see** when you choose the number
  of slots: Xcode's own builds, `swift build`, and
  [the other calls that miss it](15-known-limits.md#limits-of-the-tools).
- **A child that outlives a killed build keeps the slot** until it ends.
- **A config error stops every `xcodebuild`; a missing lock folder or
  `python3` does not.** With the lock installed, a config file that does not
  load, or a wrong setting, stops each `xcodebuild` call with exit 64 and the
  reason, even a call that only asks for information (`xcodebuild -version`).
  Fix the line that the message names, or call `/usr/bin/xcodebuild` until
  then. A wait longer than `BUILD_LOCK_WAIT_MAX` (4 h) ends with exit 75. If
  the lock itself cannot work (its folder cannot be made or written, or
  `python3` is missing), `xcodebuild` runs without the lock and prints one
  warning line.
- **Two builds into one build folder at the same time fail.** Xcode locks its
  build database. Use one folder per checkout. The lock does not order builds
  per folder.
- **Raise build slots and heavy-job slots together.** If you raise only the
  heavy slots, the extra jobs wait on the build lock.
- **The wait is normal.** The script says so. Agents that see "waiting" must not
  retry, kill or bypass the build. A time limit around the build
  (`capped-run --time`) counts the wait, so set it above your longest wait;
  the limits of `test-change` start when its build has the slot.
  `BUILD_LOCK=0` bypasses the slots for one call; keep it for emergencies.
