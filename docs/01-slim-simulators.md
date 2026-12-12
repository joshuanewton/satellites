# Slim simulators

## The problem

Your agents each test the app on their own simulator. A booted iOS simulator
runs many background services: widgets, Siri, Spotlight, iCloud, the App
Store, health, photos, messaging and more. Most tests use few of them. Each
service costs memory. With several agents, each with its own simulator,
memory runs out first.

## How it works

Satellites uses **simslim** to switch off the services that your tests do not
use.

- simslim is a third-party, open-source tool (MIT license) by MobAI:
  <https://github.com/MobAI-App/simslim>. All credit for it goes to its
  authors. Satellites does not include or change its code. It is a separate
  install, and optional: `brew install mobai-app/tap/simslim`.
- Satellites slims only **disposable** simulators: the ones that a job
  creates and deletes (see
  [Disposable simulators](02-disposable-simulators.md)).
- Keep release test runs on stock simulators.
- Satellites calls simslim only through a guard,
  [`simslim-guard`](../scripts/simslim-guard). It refuses `on`, `off` and
  `measure` for any simulator that `job-sim` did not create and record, every
  option except `--except` and `--keep`, and every command for a protected
  simulator.
- Agents cannot run simslim themselves. The job runner slims the simulator
  before the agent starts. The agent gets one line in its brief that says
  which services are off.

### Keep services on per job

simslim groups the services. `simslim profiles` lists the groups and what stops
when a group is off. At the time of writing, the groups are: widgets, siri,
search, icloud, store, pim (contacts, calendar, reminders), web, family,
health, photos, apps, messaging, connectivity, telemetry, mdm, other.

Keep on the groups that your app uses, with `--except`. Keep single services on
with `--keep`. For example, an app with a widget and in-app purchases keeps
`widgets,store` on.

Before you start a job, look at what its tests or screens use. Keep those
groups on for that job only:

| The job tests... | Also keep on |
|---|---|
| Siri, Shortcuts or App Intents | `siri` |
| the photo picker, or import from Photos | `photos` |
| a share extension or Messages | `messaging` |
| web views or a web sign-in | `web` |

If you are not sure which group a test needs, use a stock simulator for that
job. Do not guess twice.

## Example numbers

Example: one app's fast test plan, on one Mac, on the same commit, with an
earlier, unpublished version of Satellites. One reading for each simulator,
taken once while the tests ran, not repeated. Treat it as one example, not a
benchmark; step 3 below shows how to measure your own:

| | Stock simulator | Slim simulator |
|---|---|---|
| Tests passed | 892 | 892 |
| Memory used by the simulator | 10.6 GB | 5.9 GB |
| Test time | about the same | about the same |

- `simslim on` took 19 s on a fresh simulator.
- The slim state stayed after a shutdown and the next boot.

That is 4.7 GB less for one simulator in this measurement. Your app and tests
will give other numbers: measure your own (below).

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

5. Run your fast tests on a slim and on a stock simulator. Compare the pass
   counts. Only then slim the simulators of that repo by default.

## Pitfalls

- **Measure per repo.** A keep list that works for one app can break another.
  Run the tests on a stock simulator until the slim run has passed.
- **A failure on a slim simulator is not yet a real failure.** Run the test
  again on a stock simulator before you call it a bug.
- **simslim ignores SIGALRM** (it is a Go program). A plain `alarm` timeout does
  not stop it. Run it in its own process group, and send TERM, then KILL, to
  the group after a time limit. `job-sim` does this (default 150 s).
- **Never let slimming stop a job.** If simslim fails, switch the services back
  on (`off`) and continue with a stock simulator. Write down which one the job
  got. `job-sim` does this.
- **Parallel test clones are not slimmed.** `xcodebuild` clones the simulator
  for parallel test workers, and the clones are stock.
- **Never run the dangerous commands.** The guard refuses `watch`, `erase`,
  `delete`, `clone`, a partial UDID, any other option, any argument that
  contains a protected UDID, slimming a simulator that job-sim did not create,
  and runs as root.
