# Memory guard and capped test runs

## The problem

An agent runs your app's tests. One test has a bug that allocates in a loop.
macOS has no automatic killer for a runaway user process on a Mac that nobody
watches. It shows an "out of application memory" dialog and waits for a person.
If nobody answers, the memory compressor fills up and the kernel watchdog
restarts the Mac. With FileVault on, nothing of yours runs again until someone
types the password at the Mac.

Agents make this likely. They start test runs with no time limit and no memory
limit. A mutation test or a fuzzer runs broken code on purpose; a broken loop
grows without bound.

## How it works

**First, what none of this does: it does not limit the memory of an app that
runs inside a simulator.** iOS apps and their test hosts in a simulator are
started by the simulator's own launchd (`launchd_sim`), outside every process
group that a Satellites wrapper starts. Neither `capped-run` nor `memguard`
counts or stops them. A runaway app in a simulator ends only when the test
run's time limit ends the test run, or when you shut the simulator down. Keep
time limits short for test runs that host UI.

1. **A limit on every test run** ([`capped-run`](../scripts/capped-run)). Every
   test run that an agent starts gets a time limit and a memory limit. The run
   has its own process group, registered under a job id. A wrapper inside it
   (`job-sim`, another `capped-run`, the build and test runs of `test-change`)
   registers its own group under the same job. Every 2 seconds capped-run adds
   up the memory of every process of the job (one process snapshot per
   check). At a limit, every group of the job gets TERM, then KILL after the
   grace. When the command ends, its leftovers get the same. A job is only
   these registered groups: a tool that starts its own process group without
   a wrapper (some agent CLIs do this for each tool shell) is outside the job.
   Wrap the test command itself, not only the agent CLI.
2. **A memory guard** ([`memguard`](../scripts/memguard)) runs all the time as a
   LaunchAgent. It stops only **process groups that `capped-run`, `job-sim` or
   `test-change` started and registered**, and only while the record proves
   that the group is still the same one (same boot; the group's leader alive
   with the recorded start time). A record that cannot be proven (the leader
   is gone, so the group id may belong to someone else now) is report-only: it
   is logged, never signalled. Nothing else is ever stopped: Xcode and its own
   builds and test runs, Simulator and every app in a simulator, terminals and
   the builds that you start in them, your apps, browsers and agent apps are
   written to the log as "observed only".

   Every 2 s it reads the memory of your processes from the kernel (libproc;
   a check costs a few milliseconds of CPU):
   - One process of a registered group over a third of RAM: it is stopped
     (SIGKILL).
   - The whole Mac under pressure (kernel level critical, or compressed memory
     over half of RAM): every group of the largest registered job over 2 GB is
     stopped. Then the guard waits 30 s before the next job.
   - Vetoes for both rules: a group is never stopped when a process in it
     names a protected simulator's UDID in its arguments (for example
     `xcodebuild -destination "id=<UDID>"`), or when Xcode, Simulator, a
     terminal app, tmux or sshd is in it.
   - If the kernel's pressure readings cannot be read, it logs that; `memguard
     --check` (which setup runs first) fails with exit 69.
3. **The guard starts in observe mode.** It logs `WOULD STOP` lines and stops
   nothing. You switch it on after you have read its log.
4. **A heap cap for Node.js** in agent jobs that run Node tools, for example
   8 GB: `NODE_OPTIONS=--max-old-space-size=8192`. A runaway then fails by
   itself first.
5. **Mutation tests are off by default** and need an explicit opt-in.

## Example numbers

Examples from an earlier, unpublished version of memguard and capped-run. That
version also stopped build tools by name; 0.1.0 does not. Your numbers will
differ.

- A mutation test ran 6 broken copies of the code in parallel, with no limits.
  The processes grew to 32-84 GB each, about 10 GB every 7 s.
- A 24 GB Mac restarted six times in two days. The panic report said:
  "watchdog timeout: no checkins from watchdogd in 90 seconds", with the
  compressor at 100% of its page limit.
- Two of the six restarts happened during the diagnosis, when someone ran the
  test again to reproduce it.
- In the 7 days after the memory guard and the run limits were added, and
  mutation tests were switched off by default: no restart from a runaway test
  process (one app, one Mac). That is one week on one Mac, not proof that a
  restart cannot happen.
- Later, two Node.js processes of one agent job reached 22-23 GB before the
  guard stopped them. That is the reason for the Node heap cap above.
- The first version of the guard acted at 37.5% of RAM compressed. On a 64 GB
  Mac it stopped healthy 2 GB test apps at 26 GB compressed, while 41% of
  memory was free. The line is now half of RAM.
- The draft of the guard read memory with `top`. In a review, one `top` sample
  cost about 1.5 s of CPU: about 0.4 of a core, all day, for each guard and each
  capped run. The guard and capped-run now read the kernel's numbers directly:
  one process scan costs a few milliseconds of CPU (4 ms on a 64 GB Mac with
  about 1,300 processes; a reviewer measured 6 ms on another Mac). Each check
  takes one scan.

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
5. Optional: an alert command in the config,
   `MEMGUARD_ALERT_CMD=/path/to/notify-me`. It gets the alert text as its one
   argument.
6. Optional: protect more apps: `MEMGUARD_PROTECT_NAMES` (the names as
   Activity Monitor shows them). They add to the default list (Xcode,
   Simulator, terminal apps, tmux, sshd, ...); they never replace it. A
   registered group that holds one of them is never stopped.
7. The guard reads `PROTECTED_SIMS` again for every check: a simulator that
   you protect counts at once. It reads its other settings when it starts.
   After a change of those, run `satellites setup` again: it restarts the
   LaunchAgents (and checks the settings first: `satellites memguard
   --check`).

Off switch: `touch ~/.config/satellites/memguard-off` (it then logs and alerts,
and stops nothing). Remove: `satellites undo --apply`.

## Pitfalls

- **Never reproduce a memory crash by running the unbounded test again.** Run
  it under `capped-run`, alone, with a low memory limit.
- **The guard is a net, not a plan.** It stops work. If it stops jobs often,
  run fewer heavy jobs (see [Heavy-job queue](03-heavy-job-queue.md)).
- **Work that no wrapper started is only logged.** If your agents run tests
  without `capped-run` or `job-sim`, the guard cannot stop them. It cannot stop
  a runaway app in a simulator either (`launchd_sim` starts it, outside the
  job's groups). Wrap every test run, and cap each test run's time.
- **Lines that suit one Mac can be wrong on another.** The guard scales its
  lines with RAM. Check the log after a change of Mac.
- **The kernel's pressure level comes too late.** It said "normal" at 24 GB
  compressed on 64 GB. The guard also reads compressed memory itself.
- **`capped-run` cannot see everything.** Processes that start their own
  process group (other than a Satellites wrapper), for example the tool shells
  of some agent CLIs, and every app inside a simulator (`launchd_sim` starts
  them), are not counted or stopped by it, or by the guard.
- **The wrappers have no terminal.** They start the command in a new session,
  so it cannot read the keyboard. Use them for jobs that need no input.
- **Test the guard with small harmless processes only** (a few hundred MB, under
  `capped-run`, with a low `MEMGUARD_LIMIT_MB`). Never with a real runaway.
- **It fails closed.** A group with a process whose arguments cannot be read
  is left alone (the arguments might name a protected simulator). So is every
  group while the protected list cannot be read.
- **One race is out of scope.** The guard and the wrappers check a process
  group right before each signal. If the group ends in the microseconds
  between that check and the signal, and a new process takes its id in that
  time, the signal could reach the new group.
