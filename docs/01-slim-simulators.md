# Reduce simulator RAM

## The problem

Your agents each test the app on their own simulator. A booted iOS simulator
runs many background services: widgets, Siri, Spotlight, iCloud, the App
Store, health, photos, messaging and more. Most tests use few of them, and
each one costs memory. With several agents, each with its own simulator,
memory is the first thing to run out.

## How it works

Satellites uses **simslim** to switch off the services that your tests do not
use.

- simslim is a third-party, open-source tool (MIT license) by MobAI:
  <https://github.com/MobAI-App/simslim>. All credit for it goes to its
  authors. It is a separate, optional install, and Satellites does not
  include or change its code.
- Satellites slims only **disposable** simulators, the ones that a job
  creates and deletes (see
  [Give every test run its own simulator](02-disposable-simulators.md)). Keep
  release test runs on stock simulators.
- Satellites calls simslim only through a guard,
  [`simslim-guard`](../scripts/simslim-guard). The guard refuses `on`, `off`
  and `measure` for any simulator that `job-sim` did not create and record,
  every option except `--except` and `--keep`, and every command for a
  protected simulator. It also refuses to run as root.
- Agents should not run simslim themselves
  ([deny it](11-background-agents.md#deny-risky-commands-in-agent-shells)).
  The job runner slims the simulator before the agent starts, and one line in
  the agent's brief says which services are off.

### Keep the services that a job needs

simslim sorts the services into groups, and `simslim profiles` lists the
groups and what stops when one is off. At the time of writing they are
widgets, siri, search, icloud, store, pim (contacts, calendar, reminders),
web, family, health, photos, apps, messaging, connectivity, telemetry, mdm
and other.

Use `--except` to keep on the groups that your app uses, and `--keep` for
single services. An app with a widget and in-app purchases, for example,
keeps `widgets,store` on.

Before you start a job, look at what its tests or screens use, and keep those
groups on for that job only:

| The job tests... | Also keep on |
|---|---|
| Siri, Shortcuts or App Intents | `siri` |
| the photo picker, or import from Photos | `photos` |
| a share extension or Messages | `messaging` |
| web views or a web sign-in | `web` |

If you are not sure which group a test needs, give that job a stock simulator
instead of guessing.

## Example numbers

One app's fast test plan, run on the same commit on one Mac
([how to read these numbers](../README.md#example-numbers)). Each simulator
was read once, while the tests ran:

| | Stock simulator | Slim simulator |
|---|---|---|
| Tests passed | 892 | 892 |
| Memory used by the simulator | 10.6 GB | 5.9 GB |
| Test time | about the same | about the same |

That is 4.7 GB less for one simulator. `simslim on` took 19 s on a fresh
simulator, and the slim state survived a shutdown and the next boot. Your app
and tests will give other numbers, and step 3 below measures them.

## How to set it up

1. Install simslim (optional, third party): `brew install mobai-app/tap/simslim`.
2. Protect your own simulators: `satellites setup --protect <UDID>`.
3. Measure one disposable simulator, stock and slim. job-sim deletes it when
   the command ends:

   ```sh
   satellites job-sim run measure -- sh -c '
     satellites simslim-guard measure "$SIM_UDID" &&
     satellites simslim-guard on "$SIM_UDID" --except widgets,store &&
     satellites simslim-guard measure "$SIM_UDID"'
   ```

4. Slim the simulator of each job with job-sim:

   ```sh
   JOB_SIM_SLIM_EXCEPT=widgets,store satellites job-sim run my-job --slim -- ./run-tests.sh
   ```

5. Run your fast tests on a slim simulator and on a stock one, and compare
   the pass counts. Only then slim that repo's simulators by default.

## Pitfalls

- **Measure per repo.** A keep list that works for one app can break another.
  Run the tests on a stock simulator until the slim run has passed.
- **A failure on a slim simulator is not yet a real failure.** Run the test
  again on a stock simulator before you call it a bug.
- **simslim ignores SIGALRM** (it is a Go program), so a plain `alarm` timeout
  does not stop it. Run it in its own process group and, at a time limit,
  send TERM and then KILL to the group. `job-sim` does this (after 150 s by
  default).
- **Never let slimming stop a job.** If simslim fails, switch the services
  back on (`off`), continue with a stock simulator, and note which kind the
  job got. `job-sim` does this, and prints the slim status that simslim
  reports before the job starts. If simslim is not installed, it says so
  once and the simulator stays stock. If switching back fails too, the job
  runs on a partly slim simulator
  ([known limits](15-known-limits.md#rare-cases-and-what-to-do)).
- **Parallel test clones are not slimmed.** `xcodebuild` clones the simulator
  for parallel test workers, and the clones are stock.
- **Never call simslim directly.** Only the guard keeps `watch`, `erase`,
  `delete` and `clone`, partial UDIDs and protected simulators away from it.
