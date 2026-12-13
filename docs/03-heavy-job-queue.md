# Stop your Mac freezing when many builds run

## The problem

An agent job that builds the app, runs its tests or boots a simulator is
**heavy**: about 8-10 GB of memory and many CPU cores. Reviews, plans and text
edits are **light**. If every heavy job starts at once, the Mac swaps, the load
goes past 100, and remote sessions drop. A fixed number of heavy jobs is wrong
most of the time: too low when the Mac is quiet, too high when your own Xcode
builds also run.

## How it works

The queue has a floor, a ceiling, and a look at the Mac in between:

- **Floor (`HEAVY_MIN`):** this many heavy jobs can always run, whatever the
  load and the memory readings say; only a nearly full disk holds them back
  (see "Disk" below). When one ends, the next starts at once. The default
  is 1 below 32 GB of RAM, and 2 from there.
- **Ceiling (`HEAVY_MAX`):** at most this many heavy jobs run. The default is
  2 below 32 GB, 3 below 64 GB, and 4 from there
  ([Choose limits that fit your Mac](13-sizing-the-mac.md) says how to change
  it).
- **Between:** a waiting job takes a slot above the floor only while the Mac
  has room:
  - the 1-minute load average is at or under the number of CPU cores, **and**
  - compressed memory is at or under a quarter of RAM, **and**
  - the kernel's memory pressure level is normal.
  - A reading that cannot be read counts as "no room".
  - Swap in use is shown, but does not count: macOS keeps it long after the
    pressure has passed.
- **Gap:** after any heavy start, the next start above the floor waits 10
  minutes, because a new job needs that long to show in the readings.
- **Disk:** no heavy job starts while the disk is nearly full, not even within
  the floor, because a build on a full disk fails halfway. The line is
  `HEAVY_MIN_FREE_GB`: 10 GB by default, on a disk of any size, and apart
  from the lines of [`satellites health`](09-health-check-and-logging.md);
  `0` switches it off. The job waits, and its message names the free space,
  the line and this setting. It holds no slot while it waits, so the
  [automatic cleanup](07-storage-cleanup.md#keep-your-disk-from-filling-up)
  can run meanwhile; what that moves aside frees space a day later.
- **Light jobs never queue.**
- The rule only decides starts. It never stops or slows a running job; the
  [memory guard](06-memory-guard.md) stays the safety net.

Each slot is a kernel lock (`flock`, taken through Python's `fcntl` module) on
an open file, held by the job and its children. The kernel frees the slot when
the last of them exits, even after a crash or `kill -9`. A child that outlives
the job (a server it started) keeps the slot until it exits;
`satellites heavy-slot --status` lists every process that holds a slot.

## Example numbers

These come from one setup ([how to read them](../README.md#example-numbers)).

**Memory is the limit, not the load.** On a 64 GB, 18-core Mac with a fixed
limit of 4 heavy jobs, 279 readings were taken, one every 15 s:

| Booted simulators | Readings over the memory guard's line |
|---|---|
| 5 | 55 of 57 |
| 4 | 9 of 166 |
| 3 | 0 of 56 |

- For 10 minutes compressed memory stood at 29-32 GB while the load was mostly
  under 10. The load did not show the problem.
- When a fifth simulator booted, compressed memory rose by 5 GB in 2 minutes.
  When two simulators shut down, it fell from 31 to 18 GB in about a minute.
- The kernel's own pressure level said "normal" at 24 GB and "warning" only at
  27 GB. That is too late to decide a start alone, so the queue reads
  compressed memory first, and closes at "warning" as well.
- With 6 heavy jobs: about 60 of 64 GB in use, about 55 GB of data compressed
  into about 25 GB, about 5 GB free. Swap was 0 during those readings; it is
  not 0 on every day. The jobs wanted about 75-80 GB (an estimate).

**More slots cut the wait more than a smarter order.** A replay of one month
of real launch times (238 heavy jobs) on an older Mac:

| Heavy slots | Jobs that waited | Wait of the jobs that waited |
|---|---|---|
| 2 | 44% | median 83 min |
| 3 | 15% | mean 11 min |
| 4 | 5% | mean 3 min |

The replay reported a median for 2 slots and means for 3 and 4 slots, so the
rows compare only roughly. Shortest-job-first ordering helped far less than
one more slot.

**Heavy jobs held their slot much longer than they used it.** A heavy job held
its slot for about 106 min on average, but built or tested for only 26% of that
time. Reviews were about 60% of the heavy jobs of one week, and 16 of 20
checked reviews never built or tested on their simulator. So give **reviewers,
planners and research jobs no simulator**: they read the code and attach a
failing test to each finding, and someone else runs the test.

## How to set it up

1. Start every heavy job through [`heavy-slot`](../scripts/heavy-slot):

   ```sh
   satellites heavy-slot -- satellites job-sim run "$JOB_ID" -- ./agent-job.sh
   ```

2. Look at the queue with `satellites heavy-slot --status`, or with
   `satellites status`. It shows each slot, the processes that hold it, the
   readings, and the free disk space against the disk line.
3. Tune `HEAVY_MIN`, `HEAVY_MAX`, `HEAVY_GAP`, `HEAVY_MEM_DIVISOR` and
   `HEAVY_MIN_FREE_GB` in `~/.config/satellites/config`.
   [Choose limits that fit your Mac](13-sizing-the-mac.md) has the table by RAM.
4. Raise the build slots together with the heavy slots
   ([Stop builds competing for the CPU](04-build-lock.md)). In one example
   with one build slot, 3-4 heavy jobs waited for the build lock for about a
   quarter of their time.

## Pitfalls

- **Keep the memory start line at half of the memory guard's line.** The guard
  acts at half of RAM compressed. The queue opens slots only up to a quarter.
  The gap between the two is the room for one more job. Change the two
  together.
- **Do not raise the floor to hurry a queue.** Make jobs lighter instead: one
  shared build folder, slim simulators, simulators shut down after the tests.
- **The queue does not see your own work.** Your own Xcode builds and your own
  simulators use the same memory. That is why the rule reads the Mac, not a
  count of jobs.
- **A job that waits too long should fail, not hang.** heavy-slot gives up after
  `HEAVY_WAIT_MAX` (6 h) with exit code 75: nothing ran, so start it again
  later.
- **Waiting does not free disk space.** A job that waits for disk starts only
  once someone deletes something: run `satellites cleanup`. The automatic
  cleanup does not help in time, because what it moves aside frees space
  only a day later. Below 10 GB free, a build is likely to fail halfway:
  set `HEAVY_MIN_FREE_GB` lower, or to `0`, only when your builds are small.
- **heavy-slot needs python3**, because it takes its lock through Python's
  `fcntl` module. It checks this at start and exits 69 if it cannot lock. If
  it cannot make or write its lock folder, it says so and exits 73 at once.
