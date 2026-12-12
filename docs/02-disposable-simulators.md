# Disposable simulators

## The problem

You keep a simulator for your own work, signed in to your test accounts. Your
agents also need simulators. Agents that share simulators get in each other's
way: one agent resets a simulator that another agent tests on. An agent
erases the simulator that you use by hand. Old simulators also fill the disk.

## How it works

- **One new simulator per job.** The job creates it when it gets a heavy slot
  (see [Heavy-job queue](03-heavy-job-queue.md)), and deletes it when it ends.
  A job that waits in the queue holds no simulator.
- **A unique name with a fixed prefix:** `job-sim-<job id>-<random>`. No two
  jobs ever share a name.
- **A record of every simulator that job-sim creates**: its UDID, its name,
  its job and the job-sim process that runs it
  (`~/.cache/satellites/sims`). Satellites slims and deletes only recorded
  simulators. Nothing is ever deleted by name: a simulator with the prefix but
  no record is only reported.
- **The newest iOS runtime** by default. For the full test run on the oldest
  supported iOS, the job asks for the oldest runtime.
- **Your own simulators are protected** (`PROTECTED_SIMS`). Every script
  refuses their UDIDs, in upper and lower case (simctl accepts both). A typo
  in the list stops the scripts; it never switches the protection off. job-sim
  reads the list again right before it shuts down and deletes its simulator:
  protect it during the job and it is kept. If the config file cannot be read
  then, the simulator is kept too. The list binds the Satellites scripts only;
  an agent's own `simctl` call does not read it (see the deny rules in
  [Agents never block the chat](11-background-agents.md)).
- **Delete by whole UDID only.** A script never passes `all`, a name or a
  partial UDID to `simctl delete`, `shutdown` or `erase`.
- **The job runs in its own process group**, registered under a job id. A
  `capped-run` inside the job joins the same job. When the job ends, reaches
  its time limit (6 h by default), or job-sim gets TERM, INT or HUP, every
  group of the job gets TERM, then KILL after 10 s. Only when every registered
  group of the job is proven gone is the simulator shut down and deleted.
  Otherwise the simulator and its record are kept, and job-sim says so.
  Nothing outside the job's proven groups is signalled.
- **A failed teardown is an error.** If the job passed but its simulator could
  not be deleted, job-sim exits 70.
- **A killed job-sim leaves a record.** After `kill -9` or a crash, the job,
  its slot and its simulator stay. `satellites status` and `satellites job-sim
  list` show the leftover. `satellites job-sim reap` only reports, in 0.1.0:
  each leftover, the process groups of its job that still run, and the
  command that deletes the simulator by hand (`satellites job-sim delete
  <UDID> --apply`). That command refuses while a process of the job still
  runs, and runs the checks of the cleanup report again: the simulator must
  be shut down (it never shuts one down), idle for `CLEANUP_SIM_IDLE_DAYS`
  (2 days), and not in use.

## Example numbers

Examples from one setup with many agents. Your numbers will differ.

- The agents ran 70-150 jobs a day. On one day, 83 jobs used a simulator.
- Each such job used about 4-6 GB for its Xcode build, plus its simulator (a
  stock simulator used 10.6 GB while one app's fast test plan ran; see
  [Slim simulators](01-slim-simulators.md)).
- Killed or crashed test runs left parallel-test clones behind. Once, 299 GB
  of them were in `~/Library/Developer/XCTestDevices`.

## How to set it up

1. Find your own simulators' UDIDs: `xcrun simctl list devices` (or
   `satellites status`).
2. Protect them: `satellites setup --protect <UDID>,<UDID>`.
3. Wrap each heavy job in [`job-sim`](../scripts/job-sim):

   ```sh
   satellites heavy-slot -- satellites job-sim run "$JOB_ID" -- ./agent-job.sh
   ```

   The job reads its simulator from `$SIM_UDID`. Tell the agent in its brief to
   use only that UDID, for example
   `-destination "platform=iOS Simulator,id=$SIM_UDID"`.
4. For the oldest iOS: `JOB_SIM_RUNTIME=oldest satellites job-sim run ...`.
5. To delete one disposable simulator by hand: `satellites job-sim delete
   <UDID>` shows what it would do; add `--apply` to delete it. It refuses a
   simulator that is not shut down, that changed in the last 2 days
   (`CLEANUP_SIM_IDLE_DAYS`), or that is in use. For a short-lived simulator,
   use `satellites job-sim run`: it deletes its simulator when the job ends.
6. [`satellites cleanup`](07-storage-cleanup.md) lists leftovers: recorded
   simulators that are shut down and idle for 2 days, whose job ended, each
   with its `satellites job-sim delete` command. It also reports test clones
   and booted leftovers (`satellites job-sim reap` lists the second). It
   deletes nothing.

## Pitfalls

- **Never run `xcrun simctl delete unavailable`.** If the runtime of your own
  simulator goes missing (after an Xcode update), that command deletes it too.
- **Pick simulators by UDID, never by name.** A name such as "iPhone 17 Pro" can
  match your own simulator.
- **Do not give agents a shared simulator "to save memory".** Slim the
  disposable ones instead (see [Slim simulators](01-slim-simulators.md)).
- **A simulator can be in use while it looks idle.** The cleanup report
  suggests only recorded simulators that are shut down, whose job ended, that
  have no open files, and that no process names by UDID.
- **Give every `simctl` call a time limit.** A hung CoreSimulator must not hold
  a heavy slot forever. job-sim uses 120 s per call.
- **Give agents no Xcode MCP device tools.** A deny rule for shell commands does
  not cover MCP tools, so an agent could reach your own simulator or a real
  device through them.
