# Give every test run its own simulator

## The problem

You keep a simulator for your own work, signed in to your test accounts. Your
agents need simulators too. When agents share simulators, they get in each
other's way: one agent resets a simulator that another is testing on, or
erases the one that you use by hand. Old simulators also fill the disk.

## How it works

- **One new simulator per job.** The job creates it when it gets a heavy slot
  (see [the queue](03-heavy-job-queue.md)) and deletes it when it ends, so a
  job that waits in the queue holds no simulator.
- **A unique name with a fixed prefix:** `job-sim-<job id>-<random>`. No two
  jobs ever share a name.
- **A record of every simulator that job-sim creates**, kept in
  `~/.cache/satellites/sims`: its UDID, its name, its job and the job-sim
  process that runs it. Satellites slims and deletes only recorded
  simulators, and never by name: a simulator with the prefix but no record is
  only reported. (Xcode's own test clones are another matter: the
  [automatic cleanup](07-storage-cleanup.md#keep-your-disk-from-filling-up)
  deletes them only on its second opt-in.)
- **The newest iOS runtime** by default. `JOB_SIM_RUNTIME=oldest` picks the
  oldest, for the full test run on the oldest iOS that you support.
- **Your own simulators are protected** by `PROTECTED_SIMS`. Every command
  refuses their UDIDs, in upper and lower case (simctl accepts both). job-sim
  reads the list again right before it shuts down and deletes its simulator,
  so a simulator that you protect during the job is kept. It is kept, too, if
  the config file cannot be read at that moment. An entry that is not a whole
  UDID, or a misspelled key such as `PROTECTED_SIM`, stops the commands
  instead of switching the protection off
  ([what the list does not cover](15-known-limits.md#limits-of-the-tools)).
- **Delete by whole UDID only.** A script never passes `all`, a name or a
  partial UDID to `simctl delete`, `shutdown` or `erase`.
- **The job runs in its own process group**, registered under a job id. A
  `capped-run` inside the job joins the same job. When the job ends, reaches
  its time limit (6 h by default), or job-sim gets TERM, INT or HUP (a HUP
  that was already ignored when it started, as under `nohup`, stays ignored),
  every group of the job gets TERM, then KILL after 10 s. The simulator is
  shut down and deleted only when every registered group of the job is proven
  gone. Otherwise the simulator and its record are kept, and job-sim says so.
  Nothing outside the job's proven groups is signalled.
- **A failed teardown is an error.** If the job passed but its simulator could
  not be deleted, job-sim exits 70.
- **A leftover is listed, never lost.** After `kill -9` or a crash, the job,
  its slot and its simulator stay. `satellites status` and `satellites
  job-sim list` show the leftover. `satellites job-sim reap` reports each
  leftover simulator that still exists, the process groups of its job that
  still run, and the command that deletes it by hand (step 4 below). reap
  itself stops and deletes nothing.

## Example numbers

These examples come from one setup with many agents
([how to read them](../README.md#example-numbers)).

- The agents ran 70-150 jobs a day. On one day, 83 jobs used a simulator.
- Each such job needed about 8-10 GB for its Xcode build and its simulator
  together (an estimate; see
  [Choose limits that fit your Mac](13-sizing-the-mac.md#example-numbers)).
  A simulator in a large test run can need more by itself: a stock one used
  10.6 GB while one app's fast test plan ran
  ([Reduce simulator RAM](01-slim-simulators.md#example-numbers)).

## How to set it up

1. Find your own simulators' UDIDs with `satellites status`.
2. Protect them: `satellites setup --protect <UDID>,<UDID>`.
3. Wrap each heavy job in [`job-sim`](../scripts/job-sim):

   ```sh
   satellites heavy-slot -- satellites job-sim run "$JOB_ID" -- ./agent-job.sh
   ```

   The job reads its simulator from `$SIM_UDID`. Tell the agent in its brief to
   use only that UDID, for example
   `-destination "platform=iOS Simulator,id=$SIM_UDID"`.
4. To delete a leftover by hand, run `satellites job-sim delete <UDID>` (it
   shows what it would do), then again with `--apply`. It repeats the
   [checks of the cleanup report](07-storage-cleanup.md#how-it-works), so it
   refuses a leftover that changed in the last 2 days.
5. [`satellites cleanup`](07-storage-cleanup.md) lists the leftovers that
   can go, each with its `satellites job-sim delete` command, and reports
   test clones and booted leftovers. It deletes nothing. The
   [automatic cleanup](07-storage-cleanup.md#keep-your-disk-from-filling-up),
   if you opt in, runs that command every hour for each leftover whose
   job-sim has ended; the command deletes the ones that are shut down and
   idle.

## Pitfalls

- **Never run `xcrun simctl delete unavailable`.** If the runtime of your own
  simulator goes missing (after an Xcode update), that command deletes it too.
- **Pick simulators by UDID, never by name.** A name such as "iPhone 17 Pro" can
  match your own simulator.
- **Do not give agents a shared simulator "to save memory".** Slim the
  disposable ones instead ([Reduce simulator RAM](01-slim-simulators.md)).
- **Give every `simctl` call a time limit.** A hung CoreSimulator must not hold
  a heavy slot forever. job-sim uses 120 s per call.
- **Give agents no Xcode MCP device tools.** A deny rule for shell commands does
  not cover MCP tools, so an agent could reach your own simulator or a real
  device through them.
