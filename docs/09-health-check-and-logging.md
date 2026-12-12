# Health check and load logger

## The problem

Your Xcode build is slow, or the simulator hangs. You want to know why
**now**. When it was slow an hour ago, you want to know why **then**.

## How it works

1. **A health check before heavy work.**
   [`health-check`](../scripts/health-check) (`satellites health`) is
   read-only. It shows the load against the core count, RAM, compressed memory,
   swap, the kernel's pressure level, free disk, booted simulators, your running
   builds and test runs, who holds the build slots, and the top CPU users. It
   ends with a verdict: `OK` (exit 0), `WAIT` (exit 1), `STOP` (exit 2),
   `UNKNOWN` (exit 3: a reading could not be read; treat it like STOP) or
   `LOW-DISK` (exit 4: heavy work may start, but free disk space soon, because
   waiting does not free it). The disk lines scale with the disk: LOW-DISK
   below 15% free (at most 50 GB), STOP below 5% (at most 15 GB). Agents and
   people run it before heavy work, and wait on `WAIT`.
2. **A load logger** ([`load-logger`](../scripts/load-logger)) runs every
   minute. When the load is above the core count, or compressed memory is above
   a quarter of RAM, it writes what runs: your top processes, your build and
   test tools, process counts, booted simulators, swap. It writes executable
   names only, never command lines or paths, and only your own processes. After
   a spike, read this log first.

## Example numbers

These examples come from two Macs
([how to read them](../README.md#example-numbers)).

On a 10-core, 24 GB Mac:

- Above load 20 the Mac was struggling, and above 50 remote sessions dropped.
- The worst loads were 349 (two builds and 6-10 simulators) and 1,008 (one
  uncapped test run with 4-5 clones). Swap reached 6-21 GB.

On an 18-core, 64 GB Mac, swap was 0 in the readings of the queue test, and
memory became the limit (see [Heavy-job queue](03-heavy-job-queue.md)).

## How to set it up

1. Run `satellites health`. Read the verdict.
2. In a script, wait on WAIT for at most an hour, go on at LOW-DISK (and say
   so), and stop on STOP or UNKNOWN:

   ```sh
   tries=0
   while :; do
     satellites health -q
     case $? in
       0) break ;;
       4) echo "disk space is low: run satellites cleanup" >&2; break ;;
       1) tries=$((tries + 1)); [ "$tries" -lt 60 ] || { echo "the Mac stayed busy for an hour; not starting" >&2; exit 1; }
          sleep 60 ;;
       *) echo "the Mac is not ready for heavy work; not starting" >&2; exit 1 ;;
     esac
   done
   ```

3. `satellites setup` installs the load logger as a LaunchAgent.
4. After a slow hour, read `~/Library/Logs/satellites/load.log`.
5. Tell agents in their brief: "Before heavy work, run `satellites health`. On
   WAIT, wait or queue. On LOW-DISK, go on, and say that the disk is low. Do
   not boot extra simulators. Shut down the simulators that you booted."

## Pitfalls

- **launchd's `PATH` is `/usr/bin:/bin:/usr/sbin:/sbin`.** Tools in
  `~/.local/bin` or Homebrew are not found, and shims (such as the `xcodebuild`
  lock) are bypassed. The Satellites LaunchAgents use full paths.
- **In zsh, `log` is a built-in command.** Call `/usr/bin/log` for the system log.
- **A permission or password dialog can hang simulators at low load.** Once,
  `simctl bootstatus` and `simctl launch` hung on every simulator for two hours
  while the load was low. The cause was two system dialogs on the screen that
  waited for an answer. Look at the screen first. Only a person should answer
  such a dialog. While one is open, macOS also holds back new permission checks.
- **The kernel's pressure level comes late.** Read compressed memory
  (`sysctl vm.compressor_bytes_used`) yourself. health-check does.
- **Logs that grow without end fill the disk too.** The Satellites logs move to
  `.1` at 1-5 MB.
