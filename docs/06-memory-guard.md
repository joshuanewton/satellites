# Stop runaway tests using all your RAM

## The problem

An agent runs your app's tests. One test has a bug that allocates in a loop.
macOS has no automatic killer for a runaway user process on a Mac that nobody
watches. It shows an "out of application memory" dialog and waits for a person.
If nobody answers, the memory compressor fills up and the kernel watchdog
restarts the Mac. With FileVault on, nothing of yours runs again until someone
types the password at the Mac.

Agents make this likely. They start test runs with no time limit and no memory
limit. A mutation test or a fuzzer runs broken code on purpose, and a broken
loop grows without bound.

## How it works

Two tools work together: `capped-run` limits one test run, and `memguard`
watches the whole Mac. Both act only on work that a Satellites wrapper
started, and neither covers an app inside a simulator
([known limits](15-known-limits.md#limits-of-the-tools)), so keep time limits
short for test runs that host UI.

### Stop stuck test runs automatically

[`capped-run`](../scripts/capped-run) gives a test run a time limit and a
memory limit. The run has its own process group, registered under a job id. A
wrapper inside it (`job-sim`, another `capped-run`, the build and test runs
of `test-change`) registers its own group under the same job. Every 2 seconds
capped-run adds up the memory of every process of the job. At a limit, every
group of the job gets TERM, then KILL after the grace. When the command ends,
its leftovers get the same. Wrap the test command itself, not only the agent
CLI. The time limit also counts a wait for a build slot or a heavy slot
inside the run, so set it above your longest wait
([known limits](15-known-limits.md#limits-of-the-tools)).

### Stop a runaway job before the Mac freezes

[`memguard`](../scripts/memguard) runs all the time as a LaunchAgent. It stops
only **process groups that `capped-run`, `job-sim` or `test-change` started
and registered**, and only while the record proves that the group is still
the same one: same boot, and either the group's leader is alive with the
recorded start time, or the leader has ended and the wrapper that registered
the group still runs (its id is still reserved then). A record that cannot
be proven, because the leader and its wrapper are both gone or the Mac has
restarted, is logged, never signalled. Nothing else is ever stopped: Xcode
and its own builds and test runs, Simulator, terminals and the builds that
you start in them, your apps, browsers and agent apps are written to the log
as "observed only".

Every 2 s it reads the memory of your processes from the kernel (libproc; a
check costs a few milliseconds of CPU):

- One process of a registered group over a third of RAM: its whole process
  group is stopped (SIGKILL).
- The whole Mac under pressure (kernel level critical, or compressed memory
  over half of RAM): every group of the largest registered job over 2 GB is
  stopped. Then the guard waits 30 s before the next job.
- Vetoes for both rules: a group is never stopped when a process in it names
  a protected simulator's UDID in its arguments (for example `xcodebuild
  -destination "id=<UDID>"`), still runs with arguments that cannot be read,
  or is Xcode, Simulator, a terminal app, tmux or sshd. If the protected list
  cannot be read, nothing is stopped in that check.
- If the kernel's pressure readings cannot be read, it logs that; `memguard
  --check` (which setup runs first) fails with exit 69. `--check` also fails
  (exit 64) when the log, or its folder, cannot be written: setup does not
  install a guard that could leave nothing to read.

**The guard starts in observe mode.** It logs `WOULD STOP` lines and stops
nothing. You switch it on after you have read its log.

## Example numbers

These examples come from one setup
([how to read them](../README.md#example-numbers)).

- A mutation test ran 6 broken copies of the code in parallel, with no limits.
  The processes grew to 32-84 GB each, about 10 GB every 7 s.
- A 24 GB Mac restarted six times in two days. The panic report said:
  "watchdog timeout: no checkins from watchdogd in 90 seconds", with the
  compressor at 100% of its page limit.
- In the 7 days after a memory guard and run limits were added, and mutation
  tests were switched off: no restart from a runaway test process. That is
  one week on one Mac, not proof that a restart cannot happen.
- Later, two Node.js processes of one agent job reached 22-23 GB before the
  guard stopped them.
- A line at 37.5% of RAM compressed proved too low. On a 64 GB Mac it was
  crossed at 26 GB compressed, while 41% of memory was free, and healthy 2 GB
  test processes were stopped. The line is half of RAM for that reason.
- A check is one process scan, which cost about 4 ms of CPU on a 64 GB Mac
  with about 1,300 processes, and 6 ms on a second Mac. One sample of `top`,
  by comparison, cost about 1.5 s of CPU.

## How to set it up

1. Try the guard once, without stopping anything:
   `satellites memguard --once`. Then read
   `~/Library/Logs/satellites/memguard.log`.
2. Install the LaunchAgent in observe mode: `satellites setup` (or
   `satellites setup --agents memguard`).
3. Wrap agent test runs. The guard acts only on wrapped work:

   ```sh
   satellites capped-run --time 3600 --mem 12G -- xcodebuild test-without-building -scheme MyApp ...
   ```

4. After a week, read the log. If every `WOULD STOP` line is right, switch it
   on: `satellites setup --apply-memguard`.
5. If you want alerts, set a command in the config,
   `MEMGUARD_ALERT_CMD=/path/to/notify-me`. It gets the alert text as its one
   argument.
6. To protect more apps, set `MEMGUARD_PROTECT_NAMES` to the names of their
   processes, in any letter case: the last part of each path that
   `ps -axo comm` shows (WezTerm runs as `wezterm-gui`), which is not always
   the name that Activity Monitor shows. They add to the default list (Xcode,
   Simulator, terminal apps, tmux, sshd, ...); they never replace it. A
   registered group that holds one of them is never stopped.
7. The guard reads `PROTECTED_SIMS` again for every check, so a simulator that
   you protect counts at once. It reads its other settings when it starts.
   After you change one of those, run `satellites setup` again: it checks the
   settings (`satellites memguard --check`) and restarts the LaunchAgents.

To switch the guard off without removing it, `touch
~/.config/satellites/memguard-off`: it then logs and alerts, and stops
nothing. `satellites undo --apply` removes it.

## Pitfalls

- **Never reproduce a memory crash by running the unbounded test again.** Two
  of the six restarts above came from that. Run the test under `capped-run`,
  alone, with a low memory limit.
- **The guard is a net, not a plan.** It stops work. If it stops jobs often,
  run fewer heavy jobs (see [the queue](03-heavy-job-queue.md)).
- **Wrap every test run, and cap its time.** The guard only logs work that no
  wrapper started, so it cannot stop tests that your agents run without
  `capped-run` or `job-sim`.
- **Lines that suit one Mac can be wrong on another.** The guard scales its
  lines with RAM. Check the log after a change of Mac.
- **Test the guard with small harmless processes only** (a few hundred MB, under
  `capped-run`, with a low `MEMGUARD_LIMIT_MB`). Never with a real runaway.
