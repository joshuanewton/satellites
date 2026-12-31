# Know if your Mac has room

## The problem

Your Xcode build is slow, or the simulator hangs. You want to know why
**now**. When it was slow an hour ago, you want to know why **then**.

## How it works

`satellites health` ([`health-check`](../scripts/health-check)) is read-only.
Run it before heavy work. It shows the load against the core count, RAM,
compressed memory, swap, the kernel's pressure level, free disk, booted
simulators, your running builds and test runs, who holds the build slots, and the top CPU users. It ends with a
verdict:

| Verdict | Exit code | What it means |
|---|---|---|
| `OK` | 0 | Start the work. |
| `WAIT` | 1 | The Mac is busy: wait, or queue the work. The load is above the core count, compressed memory is above a quarter of RAM, or the kernel's memory pressure level is "warning". Swap in use is shown, but does not count: macOS keeps it long after the pressure has passed. |
| `STOP` | 2 | The Mac is overloaded (the load is above three times the core count, compressed memory is above half of RAM, or the pressure level is "critical"), or less than 5% of the disk is free (a line of at most 15 GB): fix that first. Below this disk line `heavy-slot` starts no heavy job (`HEAVY_MIN_FREE_GB`). |
| `UNKNOWN` | 3 | A reading could not be read: treat it like `STOP`. |
| `LOW-DISK` | 4 | Less than 15% of the disk is free (a line of at most 50 GB): start, but free space soon, because waiting does not free it. Below this line the [automatic cleanup](07-storage-cleanup.md#keep-your-disk-from-filling-up), if you opted in, deletes the build output in its build folders after 6 idle hours instead of 72 (after 1 hour, where you set `KEEP_FREE_GB`). |

When the disk is low, the full report has one more line under its disk
line. It points to `satellites hidden-space`, a report of disk space in
three places that a listing of your own folders does not show
([See three places where disk space hides](16-hidden-disk-space.md)). The
disk is low when the verdict names it: below the `LOW-DISK` line, or below
the `STOP` line. `satellites health` runs nothing of that report, and
`satellites health -q` has no such line.

### See what slowed your Mac down

[`load-logger`](../scripts/load-logger) runs every minute. When the load is
above the core count, or compressed memory is above a quarter of RAM, it
writes what runs: your top processes, your build and test tools, process
counts, booted simulators, swap. It writes executable names only, never
command lines or paths, and only your own processes. After a spike, read this
log first.

## Example numbers

One 10-core, 24 GB Mac
([how to read this example](../README.md#example-numbers)) was struggling
above load 20, and its remote sessions dropped above 50. Its worst loads were
349 and 1,008 ([what caused them](04-build-lock.md#example-numbers)), and
swap reached 6-21 GB.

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

3. `satellites setup` installs the load logger as a LaunchAgent. After a slow
   hour, read `~/Library/Logs/satellites/load.log`.
4. Tell agents in their brief: "Before heavy work, run `satellites health`. On
   WAIT, wait or queue. On LOW-DISK, go on, and say that the disk is low. Do
   not boot extra simulators. Shut down the simulators that you booted."

## Pitfalls

- **launchd's `PATH` is `/usr/bin:/bin:/usr/sbin:/sbin`.** Tools in
  `~/.local/bin` or Homebrew are not found there. The Satellites LaunchAgents
  use full paths.
- **In zsh, `log` is a built-in command.** Call `/usr/bin/log` for the system log.
- **When simulators hang at low load, look at the screen first.** A password
  or permission dialog may be waiting for an answer
  ([Run a Mac headless](12-headless-mac.md)).
- **The kernel's pressure level comes late.** Read compressed memory
  (`sysctl vm.compressor_bytes_used`) yourself. health-check does, and counts
  the level too. Swap in use (`sysctl vm.swapusage`) stays high long after
  the pressure has passed, so health-check shows it but does not count it.
- **Logs that grow without end fill the disk too.** The logs that Satellites
  writes itself (`memguard.log`, `load.log`, `auto-cleanup.log`, a cleanup
  log) move to `.1` at 1-5 MB. The list of checkouts
  (`auto-cleanup-checkouts.txt`) does not grow: while a repository is
  listed for it, every round with `--apply` writes it anew, and such a
  round removes it once none is listed anymore.
