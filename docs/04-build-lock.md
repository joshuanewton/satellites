# Build lock and shared build folders

## The problem

Five agents work on your app, and each one runs `xcodebuild`. They do not know
about each other's builds, so five Xcode builds and five test runs start at
the same time. Each `xcodebuild test` can also clone the simulator for
parallel test workers. The Mac stops responding.

Agents also like fresh build folders: `-derivedDataPath /tmp/build-1234`. Each
fresh folder is a full build from zero, and gigabytes that nobody deletes.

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
3. **One shared, reused build folder per checkout.** Pass
   `-derivedDataPath ~/.derived/<checkout>` every time, never a fresh temp
   folder per run. Agents in separate worktrees get one folder per worktree.
   `test-change` does this for you.

`xcodebuild` itself holds the lock. The script opens the lock file on a file
descriptor (16), locks it (`flock`, through Python), and then replaces itself
with the real `xcodebuild` (`exec`), which keeps your umask. The slot frees
when `xcodebuild` and its children exit. `heavy-slot` uses another descriptor
(19), so a build inside a heavy slot keeps both.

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

On one Mac, builds wrote 50-90 GB a day to the disk before shared build
folders and regular cleanup (see [Storage cleanup](07-storage-cleanup.md)).

## How to set it up

1. Install the lock:

   ```sh
   satellites setup --build-lock --no-agents
   ```

   It puts a small `xcodebuild` in `~/.local/share/satellites/bin`, a folder
   of its own. If your shell is zsh, it puts that folder first in `PATH` with
   a marked block in `~/.zshenv` (every zsh reads it, also the non-interactive
   shells that agent CLIs start), in `~/.zprofile` (in a login shell, `zsh
   -l`, macOS's `/etc/zprofile` moves `PATH` entries from `~/.zshenv` behind
   `/usr/bin`; `~/.zprofile` runs after it) and in `~/.zshrc`. Agents that run
   their tools with `bash -lc` or `sh -lc` read `~/.bash_profile` or
   `~/.profile` instead: setup prints the line to add there, and for any shell
   that is not zsh. `satellites undo` removes the blocks in place. setup never
   overwrites an `xcodebuild` that it did not make.
2. Open a new terminal. `which xcodebuild` must show
   `~/.local/share/satellites/bin/xcodebuild`. Check the shells that your
   agents use too, for example `zsh -lc 'command -v xcodebuild'` and
   `bash -lc 'command -v xcodebuild'`. Restart agent sessions, so that they
   get the new `PATH`.
3. Set the slots in `~/.config/satellites/config` if the default is wrong for
   you. The default is 1 slot per 20 GB of RAM, from 1 to 4 (so 1 for 24 GB
   and 3 for 64 GB). See [Sizing the Mac](13-sizing-the-mac.md).
4. Tell agents in their brief: "Use `-derivedDataPath ~/.derived/<checkout>`.
   Do not run `clean`. Run long builds in the background."
5. Check it: start two builds in two terminals with `BUILD_LOCK_SLOTS=1`. The
   second prints `waiting for a build slot`.

## Pitfalls

- **Things the lock does not see:** `xcrun xcodebuild`, a call by absolute path
  (`/usr/bin/xcodebuild`), launchd jobs (their `PATH` is
  `/usr/bin:/bin:/usr/sbin:/sbin`), shells whose start files do not have the
  `PATH` line (for example `bash -lc` without it in `~/.bash_profile`), Xcode's
  own builds, `swift build`, other user accounts, and simulators that a script
  boots directly. Count those when you choose the number of slots.
- **A child that outlives a killed build keeps the slot** until it ends.
- **A broken lock does not stop builds.** If the lock cannot work at all
  (its folder cannot be made or written, `python3` is missing), `xcodebuild`
  runs without the lock and prints one warning line. Two things still stop a
  build: a wrong setting or a config file that does not load (exit 64, with
  the reason), and a wait longer than `BUILD_LOCK_WAIT_MAX` (4 h, exit 75).
- **Two builds into one build folder at the same time fail.** Xcode locks its
  build database. Use one folder per checkout. The lock does not order builds
  per folder.
- **Raise build slots and heavy-job slots together.** If you raise only the
  heavy slots, the extra jobs wait on the build lock.
- **The wait is normal.** The script says so. Agents that see "waiting" must not
  retry, kill or bypass the build. `BUILD_LOCK=0` bypasses the slots for one
  call; keep it for emergencies.
