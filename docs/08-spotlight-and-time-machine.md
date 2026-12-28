# Keep Spotlight, backups and cloud off your build files

## The problem

Each Xcode build writes tens of thousands of files into DerivedData. Each test
run writes simulator data and result bundles. Agents add worktrees and shared
build folders. Spotlight indexes each new file, Time Machine copies it, and a
sync tool (iCloud Drive, Dropbox, Google Drive, OneDrive) uploads it if the
project is in a synced folder. None of this has value for build output, and
all of it costs CPU and disk while your builds run.

## What to do

### Give your builds more CPU

Spotlight indexes every file that a build writes, while the build runs. It
should skip the Xcode build folders and the agents' checkouts.
There is no supported command to exclude one folder, so do it in System
Settings: Spotlight, then Search Privacy (the names differ a little between
macOS versions). Add:

- `~/Library/Developer/Xcode/DerivedData`
- `~/.derived` (the shared build folders)
- `~/Library/Developer/XCTestDevices`
- the folders where agents keep their checkouts or worktrees

A folder whose name ends in `.noindex` is not indexed either. Xcode uses this
for its own caches (`ModuleCache.noindex`).

On a headless Mac that only runs agents, nobody searches, so turn indexing
off for the whole disk (as an administrator):

```sh
sudo mdutil -a -i off    # stop indexing on every volume (-i on undoes this)
sudo mdutil -a -E        # erase the existing indexes
mdutil -s /System/Volumes/Data    # must say: Indexing disabled.
```

### Keep backups small

Time Machine can skip the build output that can be made again:

```sh
satellites setup --time-machine --no-agents
```

This runs `tmutil addexclusion` for DerivedData, `~/.derived` and
`XCTestDevices`, and records them in setup's manifest; `satellites undo
--apply` removes exactly those again. It excludes a folder only when its
safety check says that it is safe. The check refuses your home folder and
the folders above it, a broad folder (`Documents`, `Developer`, ...), a
folder inside a git checkout (it looks for a `.git` in the folders above, as
far as your home folder), and a folder that holds a git repository at any
depth. The checkouts that Xcode fetches for Swift packages do not count,
while the `.git` at their top is a folder. A folder that the check refuses
stays in the backup, and setup exits 1. If the check cannot read a folder to
the end, it proves nothing: setup then excludes nothing at all, says why and
exits 1. To do it by hand, use `tmutil addexclusion <folder>`;
`tmutil isexcluded <folder>` shows the result.

For dependency folders inside your projects (CocoaPods `Pods`, Carthage
builds, `.build` of Swift packages, `node_modules`), use
[Asimov](https://github.com/stevegrunwell/asimov). It finds such folders and
excludes them from Time Machine, and keeps doing so as new ones appear.

Keep these in the backup: source code, worktrees with work that is not
pushed, and your own simulators if their data matters to you
(`~/Library/Developer/CoreSimulator/Devices`).

### Keep build files out of the cloud

- Keep Xcode projects in a plain folder (for example `~/Developer`), not in
  iCloud Drive, and not in Desktop or Documents if "Desktop & Documents
  Folders" sync is on.
- On a Mac that only runs agents, sign out of the sync apps or turn them off,
  and turn off iCloud Drive in System Settings. Do this by hand; it can move
  files.
- On a Mac that you also use, keep your sync, but keep the projects that agents
  build in a folder that does not sync.

## Example numbers

These come from one Mac that ran many agents
([how to read them](../README.md#example-numbers)).

- Spotlight had indexed more than 50,000 files in each of these folders: the
  agents' worktrees, the shared build folders, Xcode's DerivedData, and
  `CoreSimulator/Devices`.
- The Spotlight indexer was among the top processes in 17% of the snapshots
  that the load logger took when the Mac was busy.
- `.metadata_never_index` marker files in those folders did not show a clear
  effect.

## Pitfalls

- **Search Privacy is per folder.** A new agent folder is indexed until you add
  it. On a headless Mac, turning indexing off for the whole disk is simpler.
- **Turning indexing off does not free space at once.** Erase the index too
  (`mdutil -E`), then read the storage numbers again.
- **`mdutil` needs an administrator.** If the agent account is not an
  administrator, an administrator runs these commands.
- **Exclude only what you can make again.** A worktree can hold commits that
  exist nowhere else. Push or save them before you exclude the folder.
- **"System Data" is mostly Xcode on an Xcode Mac.** Before you suspect the
  system, measure `~/Library/Developer` (see
  [Free up disk space](07-storage-cleanup.md)). When the folders do not add
  up to the space that is gone, read
  [See three places where disk space hides](16-hidden-disk-space.md).
