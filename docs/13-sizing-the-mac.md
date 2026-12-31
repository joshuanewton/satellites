# Size your Mac

## The problem

You want more agents building and testing your app at once. Do you need more
cores, more memory or a faster chip? And which Satellites settings fit the Mac
that you have? Apple silicon memory cannot be upgraded later.

## Example numbers

These examples come from two Macs
([how to read them](../README.md#example-numbers)). They show what to look
at; they are not settings to copy.

**Memory ran out before CPU did.** The evidence is in the
[readings of the queue](03-heavy-job-queue.md#example-numbers): with 5 booted
simulators, memory passed the guard's line in 55 of 57 readings, while the
load stayed under 10.

| | Mac A | Mac B |
|---|---|---|
| CPU | 10 cores (4 performance) | 18 cores |
| RAM | 24 GB | 64 GB |
| Disk | 512 GB | 1 TB |
| Typical peak | load 100+, swap 6-21 GB | load 40-70; swap 0 during the queue readings, 5.1 GB on another day |
| Heavy jobs at once in these examples | 2 | 2-6 (decided by memory) |

- One heavy job (Xcode build plus simulator) needed about 8-10 GB. Everything
  else (agent apps, sessions, a browser, design tools) needed about 15-20 GB.
  Both are estimates from the load logs, not careful measurements. A job in
  a large test run can need more: one stock simulator alone used 10.6 GB
  while one app's fast test plan ran
  ([44% less simulator RAM](01-slim-simulators.md#example-numbers)).
- With 6 heavy jobs, the jobs wanted about 75-80 GB on Mac B (an estimate:
  memory in use plus compressed data).
- The GPU barely mattered for builds and tests.

## The limits that Satellites picks, by RAM

Every value in this table is a default that Satellites picks from RAM. Only
the 24 GB and 64 GB rows were tried on a real Mac; the others follow from the
same rules. By the estimates below, a Mac with 8 or 16 GB has room for one
heavy job at most. Above 64 GB the defaults barely grow, because nothing
larger was measured.

| RAM | Heavy slots: floor, ceiling (`HEAVY_MIN`, `HEAVY_MAX`) | Build slots (`BUILD_LOCK_SLOTS`) | Test workers (`TEST_WORKERS_MAX`) | memguard: one process / compressed |
|---|---|---|---|---|
| 8 GB | 1, 2 | 1 | 1 | 2.7 GB / 4 GB |
| 16 GB | 1, 2 | 1 | 1 | 5.3 GB / 8 GB |
| 24 GB | 1, 2 | 1 | 1 | 8 GB / 12 GB |
| 32-48 GB | 2, 3 | 1 below 40 GB, else 2 | 2 | a third / half of RAM |
| 64 GB | 2, 4 | 3 | 2 | 21 GB / 32 GB |
| 65-79 GB | 2, 4 | 3 | 2 | a third / half of RAM |
| 80 GB and above | 2, 4 | 4 | 2 | a third / half of RAM |

To change a value, set it in `~/.config/satellites/config`. Use
[slim simulators](01-slim-simulators.md) before you raise any limit.

## How much Mac you need (estimates)

1. Measure first: run the
   [load logger](09-health-check-and-logging.md#see-what-slowed-your-mac-down)
   for a week, and note peak swap and peak compressed memory.
2. Your peak memory need is RAM plus peak swap. More RAM than that gives room
   to grow.
3. Count about 10 GB for each heavy job that you want to run at once, plus
   20 GB (less with slim simulators).
4. Builds use many cores. For 4 or more heavy jobs at once, plan for at least
   14-18 cores.
5. Plan for a disk of at least 1 TB. Build output alone can be 40-80 GB a day
   ([Free up disk space](07-storage-cleanup.md#example-numbers)). Keep free
   space above the LOW-DISK line of `satellites health`; below it the
   [automatic cleanup](07-storage-cleanup.md#keep-your-disk-from-filling-up),
   if you opted in, deletes the build output in its build folders sooner.
   To have it delete sooner, set `KEEP_FREE_GB` to the GB that should stay
   free: while less is free, the build output of your agents' build folders
   goes after 1 to 24 idle hours.
6. After a change of Mac, run your normal load for about 10 days. The Mac is
   large enough if swap stays near 0 most of the time, the load stays under
   about 40 (or your own line), and memguard's log stays quiet.

## Pitfalls

- **Swap 0 does not mean "fine".** On Mac B, the memory guard had to stop
  processes while swap was 0. Watch compressed memory and the guard's log.
- **More slots on a bigger Mac still need tuning.** On a new 64 GB Mac,
  raising a fixed heavy-job limit from 2 to 6 made the memory guard act. That
  is why the queue reads memory instead of counting jobs.
- **Raise limits one step at a time.** Run each step for a few days, and keep
  it only if swap, load and the guard's log stay quiet.
