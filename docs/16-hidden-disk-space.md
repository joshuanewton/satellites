# See three places where disk space hides

## The problem

The disk of a Mac that builds and tests all day fills up, and the sizes of
your folders do not add up to the space that is gone. `du` and the Finder
count the files that have a name in a folder that you may read. `df` counts
what a volume holds, in a folder or not. A part of the difference can be in
three places that a listing of your own folders does not show:

- a cache of macOS, in a folder that only root can read;
- files that were deleted while a process still has them open;
- the swap files of macOS, on a volume of their own.

On one Mac, on one day, the first of these held 160 GB, and 62 GB of swap
were in use, on a disk that `df` gives as 926.3 GB
([what was measured](#what-was-measured-on-one-mac)).

`satellites cleanup` lists folders, so it shows none of these
([Free up disk space](07-storage-cleanup.md)).

## How it works

`satellites hidden-space` ([`hidden-space`](../scripts/hidden-space)) is a
report. It asks five tools of macOS as your user (`df`, `symbolscache`,
`lsof`, `ps` and `sysctl`). It only reads: it deletes nothing, empties no
cache, stops no process of yours, needs no admin rights, and writes nothing
but its report.

```sh
satellites hidden-space
```

This is one run of it on one Mac (macOS 27.2.1, 28 December 2026). The path
of each deleted file is replaced by `<path>`:

```text
satellites hidden-space: report only; it reads, and changes nothing
== disk: 926.3 GB in size, 645.9 GB used, 224.4 GB free, as df counts them for the volume of your home folder (/System/Volumes/Data)
   df counts as used what the volume of your home folder holds, in a folder or not. Other volumes can share the disk (macOS itself and the swap files, on the disk of macOS), so used and free need not add up to the size.
== swap files: 5.0 GB (0.5% of the disk), 3.7 GB of it in use
   macOS writes memory that does not fit in RAM to these files, and keeps them long after the pressure has passed. They are on a volume of their own, which shares the space of the disk of macOS. By hand: quit what uses much memory. A restart of the Mac removes the swap files.
== symbol cache: 1.2 GB (0.1% of the disk) in 1315 entries, as symbolscache status reports them
   macOS keeps symbol data of programs in this cache, in a folder that only root can read. It can grow fast while tests run. Its size is known here, and not what is in it. By hand: Apple's `symbolscache list` lists entries, and `symbolscache delete` deletes entries. In one reading on one Mac, `symbolscache list` showed a normal user only entries of that user. This report runs neither.
== deleted files still open: 390.4 MB by length (less than 0.1% of the disk), in 178 files
   A deleted file keeps its space until no process has it open anymore. Each size is the length of the file, as lsof gives it: the space on the disk can be smaller (a file with holes, a clone of another file) or larger (blocks that are reserved past the end of the file). Only processes of your user are seen. By hand: end the app or the run that such a process belongs to.
      36.0 MB  <path>
               held by pid 43349 SpringBoard (started 27 minutes ago), pid 43386 backboardd (started 27 minutes ago)
      24.7 MB  <path>
               held by pid 43349 SpringBoard (started 27 minutes ago)
      23.4 MB  <path>
               held by pid 9207 corespotlightd (started 11.8 days ago)
      12.6 MB  <path>
               held by pid 67023 Messages Assistant Extension (started 4.6 hours ago)
      12.5 MB  <path>
               held by pid 54319 NotificationsSettingsIntents (started 11.8 days ago), pid 90067 linkd (started 6.5 hours ago), pid 57223 StartupDiskWidgetExtension (started 3.9 hours ago), 25 more processes
   and 173 smaller files: 281.2 MB together
   2 processes of yours are in exit (E in the state that ps gives): pid 58722 xctest (started 8.5 days ago), pid 95892 xctest (started 8.3 days ago). lsof lists no files of a process in exit, so a deleted file that only such a process holds is not in the total.
== not looked at: space can hide in these places too, and this report reads none of them
   local snapshots of the disk: tmutil listlocalsnapshots /
   the sleep image of a Mac that sleeps to its disk (the setting of pmset that names its file; nothing is printed on a Mac without it): pmset -g | grep hibernatefile
   other volumes that share the disk, and other disks: df -h
   deleted files that only processes of other users, or of macOS, hold open (an administrator sees them): sudo lsof +L1
   folders that only root can read (an administrator sees into them): sudo du -sh FOLDER
   space that macOS counts as purgeable: this report knows no command for it
satellites hidden-space: done; nothing was changed. The largest reading: swap files, 5.0 GB.
```

The report has four parts:

- **The disk** that holds your home folder comes first: its size, the space
  used and the space free, as `df` counts them. `df` counts as used what the
  volume of your home folder holds. Other volumes can share the disk, so
  the three numbers need not add up
  ([an example](#what-was-measured-on-one-mac)).
- **Three readings** follow, the largest first. Each has a line with its
  size and its share of that disk. The line under it says what the reading
  is, and what you can do by hand.
- **Not looked at** lists six places that the report does not read, each
  with the command to look by hand where there is one
  ([the list](#see-what-the-report-did-not-look-at)).
- **The last line** names the largest reading, and says how many readings
  are unknown.

| Reading | What it is | By hand |
|---|---|---|
| `symbol cache` | a cache file of macOS, in a folder that only root can read | Apple's `symbolscache` lists and deletes entries; the report runs neither ([what is known](#see-how-large-the-symbol-cache-of-macos-is)) |
| `deleted files still open` | files without a name in any folder, which a running process of yours still holds | end the app or the run that holds them ([more](#find-deleted-files-that-your-processes-still-hold-open)) |
| `swap files` | memory that macOS wrote to the disk, on a volume of its own | quit what uses much memory, or restart the Mac ([more](#see-how-much-of-the-disk-the-swap-files-take)) |

- **There are no warning levels.** The report gives each size and its share
  of the disk, and you judge.
- **Sizes are in units of 1024**, as `df -h` and Apple's `symbolscache`
  count them: 1 GB is 1024 MB. The numbers under
  [What was measured on one Mac](#what-was-measured-on-one-mac) are in the
  same units: the disk of that Mac is sold as 1 TB, and `df` gives it as
  926.3 GB.
- **`unknown`** stands for a reading whose tool is not on this Mac, does not
  start, fails, prints something that the script does not know, prints more
  than 32 MB, or has not ended within its time limit. The line says why.
  Any other error inside a reading makes that reading unknown too. An
  unknown reading is never a number, and the other readings are still
  shown.
- **The time limit** of each tool is 10 seconds
  (`HIDDEN_SPACE_TOOL_SECS`). The tools are asked at the same time, and a
  tool that passes its limit is ended. So the report waits for its tools
  for 12 seconds at most with that default: the limit, and 2 seconds more.
- **The exit code** is 0 when the report ran, also with unknown readings.
  It is 64 for a bad option, a bad setting, or a run as root.
  `satellites hidden-space --help` has the other ones.

### See how large the symbol cache of macOS is

- **What it is.** The service `coresymbolicationd` of macOS keeps symbol
  data of programs in one cache file,
  `/System/Library/Caches/com.apple.coresymbolicationd/data`.
- **Why `du` and the Finder do not show it.** Only root can read the folder
  of that file. A `du` that you run cannot look into it, and neither can the
  Finder.
- **What makes it grow.** Not proven. In an 8-minute sample of the log of
  the service on one Mac, 21 of 34 client connections came from the crash
  report service of macOS, and the cache gained 16 entries
  ([the numbers](#what-was-measured-on-one-mac)). Which programs those
  entries were for was not measured.
- **What the report prints.** The size of the cache (`bytes total`) and its
  number of entries (`used entries`), as `symbolscache status` reports
  them. `/usr/bin/symbolscache` is Apple's tool for this cache, and any user
  can ask it for its status. The report runs no other subcommand of it. In
  one test on a private cache file, `bytes total` followed the space that
  the file took on the disk, not the length of the file
  ([the numbers](#what-was-measured-on-one-mac)).
- **By hand.** `symbolscache list` lists entries, and `symbolscache delete`
  deletes entries. The report runs neither, and this page recommends no
  routine delete. What is known of the list, and of a delete:
  - As a normal user, `symbolscache list` showed only entries of that
    user, in one reading on one Mac. `symbolscache list --replaced` showed
    more entries of that user. The entries that neither listing showed
    held 32% of the bytes that `symbolscache status` counted at the same
    moment. After the cache file was removed, at most 1 entry was not
    listed in the next 70 minutes. The usage text of the tool says:
    "There is a default user id filter, which root may override".
    In an earlier test on that Mac, a `symbolscache delete` by a normal user
    removed entries of that user, and `symbolscache delete --uid` was
    refused for a normal user
    ([the numbers](#what-was-measured-on-one-mac)).
  - In two tests a delete gave the space back at once: one on a private
    cache file, one on the cache of macOS, with entries that the test had
    added itself ([the numbers](#what-was-measured-on-one-mac)).
  - In one test, a tool that was reading an entry lost its function names
    when that entry was deleted: `sample` printed addresses for that
    program, in two runs of two. A `sample` that started after the delete
    had the names. A crash report that is written at the moment of a
    delete was not tested.
  - Apple's own usage text for `symbolscache` says: "The cache cannot
    reliably recover space during deletes." It names a subcommand `compact`
    for that. In one test on a private cache file, `compact` printed
    "Target compacted", and the file then had 0 entries where it had 4.
    This page does not recommend `compact`.
  - With admin rights, the cache file itself can be removed. On the one Mac
    where root removed it while the service ran, the service went on with
    its data for some minutes, and then started an empty cache.
  - Two other projects have a change to their CI that removes the cache as
    root: one removes the content of the cache folder in a nightly job, one
    deletes the cache file when no job runs
    ([Reports by other people](#reports-by-other-people)).
- **Whether macOS clears it by itself.** Not known. On one Mac the cache
  counted as purgeable space at some times, and not at others, and it had
  reached 160 GB while 84 GB of the disk were free
  ([the numbers](#what-was-measured-on-one-mac)).

### Find deleted files that your processes still hold open

- **What it is.** A file that was deleted while a process has it open. It
  has no name in any folder anymore, and it keeps its space on the disk
  until no process has it open anymore.
- **Why `du` and the Finder do not show it.** Both go by the names in
  folders, and such a file has none. `df` still counts its space as used.
- **What makes it grow.** A process that runs on after one of its files was
  deleted. The file keeps its space, and it grows while the process still
  writes to it: a log or a temp file, for example. macOS can also go on
  using its symbol cache in a file that was deleted.
- **What the report prints.** The total and the number of files, from
  `lsof +L1`, for the processes of your user. A file counts once, however
  many processes hold it. Under the total are the five largest files of
  1 MB and more. Each has up to three of the processes that hold it, the
  oldest first, with pid, name, and when each started (from `ps`), and the
  number of the other ones. One line has the rest of the files.
- **Every size is a length.** `lsof` gives the length of a file, not its
  space on the disk. That space can be smaller: a file with holes in it, or
  a clone of another file. It can be larger: blocks that are reserved past
  the end of the file. So the space that comes free can be less than the
  report says, or more
  ([one test of each](#what-was-measured-on-one-mac)).
- **Only the volume of your home folder is in the total.** Deleted files
  on other volumes are counted apart, in a line of their own.
- **"none seen" is not "none".** When `lsof` lists no such file, the
  reading says `none seen`. The reading is `unknown` when `ps`, in the same
  run, does not start, fails, or does not list `launchd` (process 1). The
  report then cannot show that it sees the other processes of the Mac, and
  what `lsof` lists is no total. Inside a sandbox that can be so
  ([what the report tells apart](15-known-limits.md#limits-of-the-tools)).
- **A process in exit is not seen.** `lsof` lists no file of a process that
  `ps` shows in exit (`E` in its state). A deleted file that only such a
  process holds is not in the total. When `ps` shows processes of yours in
  exit, the reading has one more line. It says how many there are, names
  the three oldest (pid, name, and when each started, all from `ps`), and
  says that their files are not in the total. In one test a `SIGKILL`
  changed nothing for a process in exit, and the space of its deleted file
  came free when the process had ended
  ([the numbers](#what-was-measured-on-one-mac)).
- **A name can be cut.** `lsof` gives the first 31 characters of the name
  of a process (seen on macOS 27.2.1, with its option for whole names and
  without it).
- **The file of the symbol cache is marked.** When a listed file is the
  file of the symbol cache, its line says that the reading of the symbol
  cache may count the same space.
- **By hand.** End the app or the run that such a process belongs to. The
  space comes free when no process holds the file anymore.

### See how much of the disk the swap files take

- **What it is.** macOS writes memory that does not fit in RAM to swap
  files, and keeps them long after the pressure has passed.
- **Why `du` and the Finder do not show it.** The swap files are on a volume
  of their own, `/System/Volumes/VM`. That volume shares the space of the
  disk with the volume of your files, so the swap files take from your free
  space, and they are in no folder of yours. `df` does not count them as
  used on the volume of your home folder.
- **What makes it grow.** More memory in use than the Mac has RAM: many
  simulators, builds and test runs at once
  ([No more freezes](03-heavy-job-queue.md)).
- **What the report prints.** How large the swap files are on the disk, and
  how much of them is in use, from `sysctl vm.swapusage`. The share of the
  disk is the one of their size, not of what is in use.
- **By hand.** Quit what uses much memory. A restart of the Mac removes the
  swap files. `satellites health` shows the swap in use, and does not count
  it ([why](09-health-check-and-logging.md#pitfalls)).

### See what the report did not look at

The report reads three places. Space can hide in other places too, and the
report names six of them, each with the command to look by hand where
there is one:

| Place | By hand |
|---|---|
| local snapshots of the disk | `tmutil listlocalsnapshots /` |
| the sleep image of a Mac that sleeps to its disk | `pmset -g \| grep hibernatefile` prints the setting of `pmset` that names its file, and nothing on a Mac without that setting ([not seen to print a file](15-known-limits.md#limits-of-the-tools)) |
| other volumes that share the disk, and other disks | `df -h` |
| deleted files that only processes of other users, or of macOS, hold open | `sudo lsof +L1`, as an administrator |
| folders that only root can read | `sudo du -sh FOLDER`, as an administrator |
| space that macOS counts as purgeable | the report knows no command for it |

The report runs none of these commands, and never `sudo`.

### What Satellites does not do

This version only reports.

- **It deletes nothing here.** Not an entry of the symbol cache, not the
  cache file, not a swap file. They belong to macOS, and Satellites deletes
  only what it made itself, or what you opted in for
  ([Safety](../README.md#safety)).
- **It ends no process of yours, and no service of macOS.** Not a process
  that holds a deleted file either.
- **It never runs `sudo`, and it does not run as root.** As root it would
  read for root, and the files that your processes hold would not be seen.
  Run it as the user whose space is missing.
- **It stops one kind of process only:** a tool that it started itself. It
  ends one that passed its time limit or printed more than 32 MB. A signal
  that ends the report (Ctrl-C, `kill`) first ends every tool that still
  runs, also one that is inside its time limit.
- **It gives no verdict.** There is no warning level, and
  `satellites health` runs nothing of this report.
- **It keeps no history.** Each run is one look.

### Let your agent read the report

1. The agent reads the report as JSON: `satellites hidden-space --json`. It
   prints one object, with `version` (1), `disk`, `readings`
   (`symbol_cache`, `deleted_open_files` and `swap_files`), `largest_first`
   and `not_looked_at`.
2. The disk and each reading have `status` (`ok` or `unknown`) and
   `why_unknown`. A reading also has `means` and `by_hand`, the two halves
   of the line under it. A size is in bytes, a time in seconds, and a share
   in percent of the size of the disk. A number that is unknown is `null`,
   and so is a list. The numbers of the deleted files are lengths, and are
   named so: `length_bytes` and `length_percent_of_disk`. Their `in_exit`
   has the processes of your user that `ps` shows in exit (`processes`),
   and what they mean for the total (`means`).
   `satellites hidden-space --help` has every key.
3. The agent tells the person what the report shows: the disk, each reading
   with its size and its share, and what `by_hand` says. For an unknown
   reading it says that it is unknown, and why. It does not guess a number.
   It calls a size of the deleted files a length: the space on the disk can
   be smaller, or larger.
4. When `in_exit` lists processes, the agent says how many processes are in
   exit, and that a deleted file that only such a process holds is not in
   the total.
5. Inside a sandbox the deleted files can be `unknown`. The agent then says
   so, and does not report "none".
6. What to do about a reading is the person's choice. By itself the agent
   never runs `sudo`, never deletes or empties a cache (not with
   `symbolscache` either), and never stops a process that it did not start:
   not one that the report lists, and no service of macOS.

## Example numbers

### What was measured on one Mac

These numbers are from one Mac
([how to read them](../README.md#example-numbers)): a headless Mac mini with
Apple silicon and a 1 TB disk, on macOS 27.2.1. Several coding agents use it
all day, and build and test one iOS app in parallel. Where no other date is
given, a number is from 28 December 2026, when that Mac had run for more
than 11 days.

- **The disk.** 84 GB were free on that day, and the sizes of the folders
  did not explain it.
- **Used and free did not add up to the size.** In the run above, `df`
  counts 645.9 GB as used and 224.4 GB as free, of 926.3 GB. At the same
  moment, `df -k` listed five more volumes on that disk (macOS itself,
  Preboot, Recovery, Update, and VM with the swap files), with 55.8 GB
  together.
- **The symbol cache held 160 GB on that day.** Four days before, it had
  held 122 GB on the same Mac.
- **After a removal, it grew by 2 to 3 GB an hour on that day.** The cache
  file was removed three times on that day, as root. After the first
  removal, `symbolscache status` showed 1.68 GB after 55 minutes, and
  5.39 GB in 2,327 entries after 2 hours 16 minutes. After the third, it
  showed 3.00 GB in 3,217 entries after 62 minutes. Coding agents built and
  tested on that Mac in those hours. On that Mac `symbolscache status`
  answered in under 0.01 s, for a normal user.
- **Large entries.** On that day `symbolscache list` showed that the large
  entries were about 72 MB each, with about 339,000 symbols each.
- **`symbolscache list` showed a normal user only entries of that user,
  and not the whole cache.** One reading on that day, about 4 hours after
  the cache file had been removed: `symbolscache status` counted 6,369
  entries with 7.26 GB. Run as the normal user at the same moment,
  `symbolscache list` showed 4,717 entries with 4.71 GB (65% of the bytes),
  and `symbolscache list --replaced` showed 67 more with 0.23 GB (3%). The
  two listings shared no row, and every row had the id of that user. So
  1,585 entries with 2.32 GB, 32% of the bytes, were not listed for the
  normal user. Whose entries those were was not measured. Two minutes after
  the cache file had been removed once more, the three commands agreed: 483
  entries in the status, and 468 and 15 in the two listings. In eight
  readings over the next 70 minutes, at most 1 entry was not listed. In an
  earlier test on that Mac, a `symbolscache delete` by a normal user removed
  entries of that user, and `symbolscache delete --uid` was refused for a
  normal user. In one more check, a normal user ran `symbolscache list --uid 0`:
  it printed "Only the root user may set --uid", and listed no entry.
- **Who asked the service.** In an 8-minute sample of the log of the
  service, while tests ran, there were 34 client connections: 21 from the
  crash report service of macOS, 9 from `symbolscache` itself (the readings
  of that test), 1 from a test runner, 1 from the app under test, and 2 from
  processes that had ended. In those 8 minutes the cache went from 672
  entries (491 MB) to 688 entries (566 MB).
- **A delete on a private cache file gave the blocks back at once.** The
  test file was made with `symbolscache --target`, and was never the cache
  of macOS. Four binaries were added: 6 entries, `bytes total` 30.80 MB,
  and the file was 30.80 MB long, with 30.80 MB on the disk. One entry of
  24.58 MB from the middle was deleted: `bytes total` was 6.22 MB, the file
  was still 30.80 MB long, and it took 6.22 MB on the disk. After a delete
  of every entry it took 16 KB on the disk, and was still 30.80 MB long. An
  entry that was added after that was written after the old end of the
  file. So in that test the file kept its length, and `bytes total`
  followed the space on the disk.
- **A delete on the cache of macOS gave the space back at once, in one
  test.** With no admin rights, 16 entries (679 MB) were added with
  `symbolscache add --tag`, and then deleted with
  `symbolscache delete --tag`. In that test the delete took 0.015 s, and
  the free space of the disk rose by 679 MB within one second, while the
  service ran.
- **A delete while a tool read the entry cost that tool its function
  names, in one test.** A small test program ran in a loop, and `sample`
  read it for 16 seconds. After 5 seconds the one cache entry of that
  program was deleted, with `symbolscache delete` and its UUID. In two runs
  of two, the report of `sample` then had no function name of that program:
  38 and 26 lines with `???` and an address. Without the delete, the same
  sample named the functions. So did a sample that started right after a
  delete: the entry was made again when the tool asked for it. `sample`
  ended normally each time, the service ran on, and the frames of system
  libraries kept their names.
- **`compact` left no entry, in one test.** On a private cache file with 4
  entries, `symbolscache compact` printed "Target compacted", and the file
  then had 0 entries.
- **The service went on after its file was removed.** When root removed the
  cache file while the service ran, the service kept its data for 14 minutes
  on that Mac. It then logged "data does not exist, resetting cache", and
  started an empty cache. It was the same process: it did not restart.
- **The cache counted as purgeable at some times, and not at others.** The
  system log showed the service marking its file as purgeable. Two capacity
  values of the volume were read every 20 seconds: the space available, and
  the space available for important use. Their difference is what macOS
  counts as purgeable. With a cache of 566 MB the difference was 33.23 GB.
  Within a minute of a test adding 601 MB to the cache it was 32.68 GB. It
  stayed 32.68 GB for 20 minutes, while the cache grew to 1.19 GB. Then,
  with no action by anyone, it was 33.90 GB. Whether macOS ever removes the
  cache when the disk is full was not tested.
- **A process in exit kept the space of a deleted file, and `lsof` listed
  nothing for it.** A test process held a deleted file that took 1.0 GB on
  the disk, and was then made to stay in exit for 6 seconds. In those
  seconds `ps` showed `E` in its state, `lsof -a -p <pid>` printed nothing,
  `lsof +L1` had no row for the process or for the file, and the free space
  of the disk stayed 1.0 GB lower. The report did not list the file then,
  and counted the process as one in exit. A `SIGKILL` that was sent in
  those seconds changed nothing: the process was in exit for the same 6
  seconds as without it. When it had ended, the space was free again. On
  the same day, `ps` showed two processes of the user in exit that had
  started more than 8 days before: `lsof -a -p <pid>` printed nothing for
  them, and `lsof +L1` had no row for them.
- **A deleted file took more space than its length, or less.** Three files
  were made for the check, and deleted while a process had them open. One
  was 1 byte long, with 5 MB reserved past its end (`F_PREALLOCATE`):
  `fstat` gave 5,246,976 bytes on the disk for it, and `lsof +L1` gave its
  size as 1. One was 64 MB long, with no byte written (a hole): it took 0
  bytes on the disk, and `lsof +L1` gave 67,108,864. One was a clone of a
  file of 256 MB (`cp -c`): the free space of the disk did not change by
  more than 2 MB when the clone was made, nor when it was closed, and
  `lsof +L1` gave 268,435,456.
- **Swap files.** 62 GB of swap were in use on the morning of that day
  (`sysctl vm.swapusage`). macOS removed the swap files by itself, when it
  ended 211 services for low swap space on that Mac. Swap files are on the
  same disk, and take from its free space.

Satellites freed none of this space. The cache file was removed as root, and
macOS removed the swap files itself.

### Reports by other people

Other people who build and test on Macs report the symbol cache. Each item
says only what its source says, and the quotes are theirs. None is a
measurement of this project.

- [oven-sh/bun#49830](https://github.com/oven-sh/bun/pull/49830), a change
  to that project's CI (December 2026). Its text says that the symbol cache
  held 112 to 155 GiB on the six macOS agents that it read, "59 to 73 % of
  the used disk", and that neither macOS nor the nightly job of those
  agents removed it. The change removes the content of the cache folder as
  root, in a nightly job that then restarts the Mac. The text also says
  that a `symbolscache delete` without root removes only the entries of its
  own user, and that a delete left about half of the bytes behind where it
  was tried.
- [JuliaCI/sandboxed-buildkite-agent#205](https://github.com/JuliaCI/sandboxed-buildkite-agent/pull/205),
  a change to that project's CI Macs (November 2026). It says of the cache
  file: "Fresh Julia builds keep adding symbols and nothing evicts it." It
  says that the file had grown again to 175 GB on one of those Macs. When no
  job runs, the change deletes the file once it is larger than 2 GiB, with
  `sudo`, and then ends the processes that have it open: its text says that
  only that releases the space.
- [mozilla-platform-ops/ronin_puppet#1329](https://github.com/mozilla-platform-ops/ronin_puppet/pull/1329),
  a change to that project's macOS workers (August 2026). It names the folder
  of the symbol cache as one of two caches of macOS "that the worker cannot
  see", with 31 GB in it on one worker. It says that workers with too little
  free disk space took no work.
- [A comment in pytorch/pytorch#88968](https://github.com/pytorch/pytorch/issues/88968#issuecomment-1312770539),
  of 13 November 2022, on an issue about a CI runner (a Mac) that ran out
  of disk space. It shows `sudo du -sh` of the cache folder at `36G`, under
  the words "Good old coresymbolicationd".

## How to set it up

1. Run `satellites hidden-space`, as the user whose space is missing. It
   needs no setup and no admin rights.
2. Read the first line that starts with `==`: the disk. Then read the three
   readings, the largest first. The line under each says what you can do by
   hand. The sections above say more.
3. Read the list under `not looked at`. Where the readings do not explain
   the space that is gone, look there by hand.
4. To see what grows, run the report again later, and compare.
5. `satellites health` runs nothing of this report. When the disk is low,
   its full report has one line that points here
   ([Know if your Mac has room](09-health-check-and-logging.md)).
6. To give the tools more time, or less, set `HIDDEN_SPACE_TOOL_SECS` in
   `~/.config/satellites/config`, or in the environment
   ([config.example](../scripts/config.example) has the line). It is a
   number above 0, and at most 1000000. A bad value stops the report (exit
   64).
7. For an agent, see
   [Let your agent read the report](#let-your-agent-read-the-report).

## Pitfalls

- **The largest reading is where to look, not what to delete.** What to do
  about a reading is your choice. Satellites takes no step here.
- **Check the effect with free space.** After you ended a process or deleted
  entries, read `df -h ~` again. The sizes in the report are not proof, and
  the ones of the deleted files are lengths, not space on the disk.
- **Two readings can show the same space.** macOS can go on using its
  symbol cache in a file that was deleted. The report says so in the line of
  that file.
- **A restart of a headless Mac needs a person.** A restart removes the
  swap files, and a process that stays in exit. With FileVault on, nothing
  of yours runs afterwards until someone unlocks the disk and logs in
  ([Run a Mac headless](12-headless-mac.md)).
- **Inside a sandbox the report can be blind.** Where a sandbox hides other
  processes, `lsof` lists no file of theirs. The report says `unknown` for
  the deleted files, and not "none", when `ps` does not start there, fails,
  or lists no `launchd`. A sandbox in which `ps` lists `launchd`, and which
  still hides processes of yours, is not told apart
  ([known limits](15-known-limits.md#limits-of-the-tools)).
- **The report does not see everything.** It runs as you, with no admin
  rights, and it reads three places. It lists six other places
  ([known limits](15-known-limits.md#limits-of-the-tools)).
- **Another macOS can print other text.** The script knows what the tools
  print on macOS 27.2.1. Apple does not document what `symbolscache` prints.
  Where a tool prints something else, the reading says `unknown`, and is not
  a wrong number
  ([what is tested](15-known-limits.md#what-is-tested-and-what-is-not)).
