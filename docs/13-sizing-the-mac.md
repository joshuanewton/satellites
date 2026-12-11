# Sizing the Mac

## The problem

You want more agents building and testing your app at once. Do you need more
cores, more memory or a faster chip? And which Satellites settings fit the Mac
that you have? Apple silicon memory cannot be upgraded later.

## What we learnt

**Memory ran out before CPU did.** The evidence is in the
[heavy-job queue readings](03-heavy-job-queue.md): with 5 booted simulators,
memory passed the guard's line in 55 of 57 readings, while the load stayed
under 10.

| | Mac A | Mac B |
|---|---|---|
| CPU | 10 cores (4 performance) | 18 cores |
| RAM | 24 GB | 64 GB |
| Disk | 512 GB | 1 TB |
| Typical peak we saw | load 100+, swap 6-21 GB | load 40-70; swap 0 during the queue readings |
| Heavy jobs at once | 2 | 2-6 (decided by memory, see [queue](03-heavy-job-queue.md)) |

- One heavy job (Xcode build plus simulator) needed about 8-10 GB. Everything
  else (agent apps, sessions, a browser, design tools) needed about 15-20 GB.
  Both are estimates from our load logs, not careful measurements.
- With 6 heavy jobs, the jobs wanted about 75-80 GB on the 64 GB Mac (an
  estimate: memory in use plus compressed data).
- The GPU barely mattered for builds and tests.
- Swap is not always 0 on Mac B. On another day we saw 5.1 GB of swap in use.
  Watch compressed memory and the guard's log, not only swap.

## Settings by RAM

The defaults follow RAM. These are the values to start with. The 16 GB and
32-48 GB rows are estimates: we ran only the 24 GB and 64 GB Macs.

| RAM | Heavy slots, floor and ceiling (`HEAVY_MIN`, `HEAVY_MAX`) | Build slots (`BUILD_LOCK_SLOTS`) | Test workers (`TEST_WORKERS_MAX`) | memguard: one process / compressed |
|---|---|---|---|---|
| 16 GB | 1, 2 (default) | 1 (default) | 1 (default) | 5.3 GB / 8 GB |
| 24 GB | 1, 2 (default) | 1 (default) | 1 (default) | 8 GB / 12 GB |
| 32-48 GB | 2, 3 (default) | 1-2 (default) | 2 (default) | a third / half of RAM |
| 64 GB | 2, 4 (default); we use 2, 6 | 3 (default) | 2 (default) | 21 GB / 32 GB |

"Default" means Satellites picks the value from RAM; change it in
`~/.config/satellites/config`. Use slim simulators
([page 01](01-slim-simulators.md)) before you raise any limit.

## Rule of thumb (estimates)

These are our estimates, not measurements:

1. Measure first. Run the [load logger](09-health-check-and-logging.md) for a
   week. Note peak swap and peak compressed memory.
2. Peak memory need = RAM + peak swap. More RAM than that gives room to grow.
3. Count about 10 GB per heavy job you want to run at once, plus 20 GB.
   (Less with [slim simulators](01-slim-simulators.md).)
4. Cores: builds use many. For 4 or more heavy jobs at once, we would want at
   least 14-18 cores.
5. Disk: at least 1 TB. Build output alone can be 40-80 GB a day; keep 150 GB
   free.
6. After a change of Mac, run your normal load for about 10 days. Good: swap
   stays near 0 most of the time, the load stays under about 40 (or your own
   line), and memguard's log stays quiet.

## Pitfalls

- **Load average hides memory trouble.** Compressed memory went to 29-32 GB
  while the load was under 10.
- **Swap 0 does not mean "fine".** On the 64 GB Mac, the memory guard had to
  stop processes while swap was 0. Watch compressed memory and the guard's log.
- **More slots on a bigger Mac still need tuning.** We raised the heavy-job
  limit from 2 to 6 on the new Mac, saw the memory guard act, and went back to
  a rule that reads memory.
- **Raise limits one step at a time.** Run each step for a few days. Keep it
  only if swap, load and the guard's log stay quiet.
