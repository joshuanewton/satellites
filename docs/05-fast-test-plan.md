# A fast test plan for every change

## The problem

The full test suite of a mature iOS app can take most of an hour: in one
measured app, 36-69 minutes, depending on the number of test workers. Agents
that run it after every small change hold a simulator and a build slot for an
hour, so the queue grows and the feedback comes late. Agents that run only
"the tests they think matter" miss broken callers elsewhere.

## How it works

There are two test plans, and two moments to run tests:

1. **For each change, run the fast check.** Its budget is 10 minutes.
   - One `build-for-testing` of the whole scheme. This catches broken callers
     anywhere.
   - The **fast plan**: every logic test class, plus "golden master" classes
     that compare whole outputs. It skips the classes that put a real view in a
     window ("hosted" UI tests).
   - Plus the hosted UI classes **near the change**, by name, from the full plan.
2. **On the final commit only, run the full plan**, on the newest **and** the
   oldest iOS version that you support. Never run it on code that still
   changes.

A script, [`fast-test-plan`](../scripts/fast-test-plan), generates the fast
plan from the test sources by a fixed rule, so nobody edits it by hand. Each
of its configurations is named "... (fast-test-plan)": the script rewrites
only a file with that mark, and never any other file or the full plan. CI
checks that it is up to date.

A class counts as hosted UI when:

- its name contains `Hosted`; or
- it inherits from a hosted base class (that you name), directly or not; or
- its code names a window marker (`UIWindow`, `UIHostingController`, your
  harness types), or uses a helper that does: a function, a type or a
  file-level variable. Helpers in an `extension XCTestCase` count too. A name
  that only looks like a helper does not count: one that the class declares
  itself (a local `host`), or a property of another value (`url.host`).

The generator reads Swift as text; it does not compile it. Where it cannot
read the sources it stops instead of guessing: when braces do not balance,
when a core logic class (that you name) would be skipped, when a name in its
config no longer exists, when a test class has a base class that it does not
know (one from another module: name it in `externalTestBases` or
`hostedBases`), and when it cannot read a class that inherits `XCTestCase`.
Matching names can still go wrong in two ways; see the first pitfall.

Swift Testing suites (`import Testing`, `@Suite`, `@Test`) always run in the
fast plan, because the generator cannot skip them yet. It stops if a Swift
Testing suite names a window type, unless you list the suite in `alwaysFast`.

## Example numbers

One app, on an 18-core, 64 GB Mac, with 2 test workers
([how to read these numbers](../README.md#example-numbers)):

- The full plan took about 36 minutes, and the fast plan about 5.
- The check for each change (one build, the fast plan, a few hosted classes)
  took under 10 minutes.
- Build and fix jobs that ran the whole suite themselves were one reason a
  simple fix took about 12 hours of serial agent jobs.

## How to set it up

1. Make a full plan that runs every test, for example `MyApp.xctestplan`. Turn
   code coverage off in it: coverage slows every run.
2. Write `fast-test-plan.json` at the repo root:

   ```json
   {
     "testsDir": "MyAppTests",
     "fullPlan": "MyApp.xctestplan",
     "fastPlan": "MyAppFast.xctestplan",
     "alwaysFast": ["GoldenMasterTests"],
     "neverSkip": ["PriceMathTests", "DateMathTests"],
     "hostedBases": ["HostedTestCase"],
     "externalTestBases": [],
     "markers": ["UIWindow", "UIHostingController", "MyViewHarness"]
   }
   ```

   `fastPlan` must be a `.xctestplan` inside the repo, and never the full plan
   (compared by file identity, so `myapp.xctestplan` cannot stand for
   `MyApp.xctestplan`). The generator writes it in one step (a temporary file,
   then a rename), and never through a symlink.
3. Generate the plan and read the list:

   ```sh
   satellites fast-test-plan --list
   satellites fast-test-plan
   ```

4. Add the fast plan to the scheme in Xcode (Edit Scheme, Test, Test Plans).
5. In CI, run `satellites fast-test-plan --check`. It exits 1 when the plan
   is out of date.
6. For each change (Xcode 16 or later):

   ```sh
   satellites test-change --sim "$SIM_UDID" --scheme MyApp SettingsHostedTests
   ```

   It runs as many test workers as the build lock allows (1 below 32 GB of
   RAM, else 2; `TEST_WORKERS_MAX` changes it), also when the lock is not
   installed. It keeps its results and logs in the build folder, in
   `test-change-runs/run-<time>-<pid>`, and never deletes old runs: it prints
   how much space they use, and `satellites cleanup` lists the finished, idle
   ones. The build and the test runs join the job of an outer `capped-run` or
   `job-sim`, so an outer limit counts their memory and stops them.
7. On the final commit: `xcodebuild test -scheme MyApp -testPlan MyApp ...` on
   the newest and the oldest iOS.

The [brief for agent jobs](11-background-agents.md#a-brief-for-ios-agent-jobs)
has the lines that tell your agents to work this way.

## Pitfalls

- **The rule reads names, not types, so read `--list` after you change the
  tests.** In doubt it keeps a class in the fast plan: a class that declares
  a name that a window helper also has (a local `host`, say) keeps that name
  for itself, also where it calls the helper. If a hosted class stays in the
  fast plan, put `Hosted` in its name or name its base class in
  `hostedBases`. If a logic class leaves it, list the class in `alwaysFast`.
- **Zero tests is not a pass.** A hosted class named under the fast plan runs
  zero tests, and `xcodebuild` still exits 0. `test-change` reads the result
  bundle and fails a run in which no test passed, also when every test was
  skipped.
- **Keep window code out of shared logic helpers.** If a logic helper starts to
  create a window, every logic test that uses it becomes "hosted". The
  `neverSkip` list catches this.
- **The full plan must skip nothing.** The generator refuses a full plan that
  skips or selects tests in the target.
- **Two checkouts with the same folder name get separate build folders.**
  `test-change` adds a short hash of the full path to the folder name.
