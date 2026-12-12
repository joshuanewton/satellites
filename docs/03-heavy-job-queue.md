# Heavy-job queue

## The problem

An agent job that builds the app, runs its tests or boots a simulator is
**heavy**: about 8-10 GB of memory and many CPU cores. Reviews, plans and text
edits are **light**. If every heavy job starts at once, the Mac swaps, the load
goes past 100, and remote sessions drop. If you fix the number of heavy jobs,
the number is wrong most of the time: too low when the Mac is quiet, too high
when your own Xcode builds also run.

## How it works

A queue with a floor, a ceiling and a look at the Mac in between:

- **Floor (`HEAVY_MIN`):** these heavy jobs can always run. When one ends, the
  next starts at once. Default: 1 below 32 GB of RAM, else 2.
- **Ceiling (`HEAVY_MAX`):** at most this many heavy jobs. Default: 2 below
  32 GB of RAM, 3 below 64 GB, else 4. To change it, see
  [Sizing the Mac](13-sizing-the-mac.md).
- **Between:** a waiting job takes a slot above the floor only while the Mac
  has room:
  - the 1-minute load average is at or under the number of CPU cores, **and**
  - compressed memory is at or under a quarter of RAM.
  - A reading that cannot be read counts as "no room".
- **Gap:** after any heavy start, the next start above the floor waits 10
  minutes. A new job needs that long to show in the readings.
- **Light jobs never queue.**
- The rule only decides starts. It never stops or slows a running job. The
  [memory guard](06-memory-guard.md) stays the safety net.

This is what build tools do too: `make -j 6 -l 18`, or GNU parallel with
`--load` and `--memfree`.

Each slot is a kernel lock (`flock`, taken through Python's `fcntl` module) on
an open file. The job and its children hold it.
The kernel frees the slot when the last of them exits, also after a crash or
`kill -9`. A child that outlives the job (a server it started) keeps the slot
until it exits; `satellites heavy-slot --status` lists every process that holds a slot.

## Example numbers

These examples come from one setup. Your numbers will differ.

**Memory is the limit, not the load.** Example: on a 64 GB, 18-core Mac, 279
readings, one every 15 s, with a fixed limit of 4 heavy jobs:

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
  27 GB. That is too late to use for a start decision.
- With 6 heavy jobs: about 60 of 64 GB in use, about 55 GB of data compressed
  into about 25 GB, about 5 GB free. Swap was 0 during those readings; it is
  not 0 on every day. The jobs wanted about 75-80 GB (an estimate).

**More slots cut the wait more than a smarter order.** Example: a replay of one
month of real launch times (238 heavy jobs) on an older Mac:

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
time. In one week, reviews were about 60% of heavy jobs, and 16 of 20 checked
reviews never built or tested on their simulator. So: **reviewers, planners
and research jobs get no simulator.** They read the code and attach a failing
test to each finding. Someone else runs the test.

## How to set it up

1. Start every heavy job through [`heavy-slot`](../scripts/heavy-slot):

   ```sh
   satellites heavy-slot -- satellites job-sim run "$JOB_ID" -- ./agent-job.sh
   ```

2. Look at the queue: `satellites heavy-slot --status`. It shows each slot, the
   processes that hold it, and the readings.
3. Tune in `~/.config/satellites/config`: `HEAVY_MIN`, `HEAVY_MAX`,
   `HEAVY_GAP`, `HEAVY_MEM_DIVISOR`. See the table by RAM in
   [Sizing the Mac](13-sizing-the-mac.md).
4. Raise the build slots together with the heavy slots
   (see [Build lock](04-build-lock.md)). In one example with one build slot,
   3-4 heavy jobs waited for the build lock for about a quarter of their time.

## Pitfalls

- **Keep the memory start line at half of the memory guard's line.** The guard
  acts at half of RAM compressed. The queue opens slots only up to a quarter.
  The gap between the two is the room for one more job. Change the two together.
- **Do not raise the floor to hurry a queue.** Make jobs lighter instead: one
  shared build folder, slim simulators, simulators shut down after the tests.
- **The queue does not see your own work.** Your own Xcode builds and your own
  simulators use the same memory. That is why the rule reads the Mac, not a
  count of jobs.
- **A job that waits too long should fail, not hang.** heavy-slot gives up after
  `HEAVY_WAIT_MAX` (6 h) with exit code 75: nothing ran, so start it again
  later.
- **heavy-slot needs python3.** It takes its lock through Python's `fcntl`
  module. It checks this at start and exits 69 if it cannot lock. The command
  runs with your own umask and environment.
- **An idea that is not built yet:** take the slot at a job's first build
  instead of at its start. In the replay above, that cut the mean wait of
  building jobs from 89 to 27 minutes.
