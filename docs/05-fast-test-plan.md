# A fast test plan for every change

## The problem

The full test suite of a mature iOS app can take most of an hour: in one
measured app, 36-69 minutes, by the number of test workers. Agents that run it
after every small change hold a simulator and a build slot for an hour. The
queue grows, and the feedback comes late. Agents that run only "the tests they
think matter" miss broken callers elsewhere.

## How it works

Two test plans, and two moments to run tests:

1. **For each change: the fast check. Budget: under 10 minutes.**
   - One `build-for-testing` of the whole scheme. This catches broken callers
     anywhere.
   - The **fast plan**: every logic test class, plus "golden master" classes
     that compare whole outputs. It skips the classes that put a real view in a
     window ("hosted" UI tests).
   - Plus the hosted UI classes **near the change**, by name, from the full plan.
2. **On the final commit only: the full plan**, on the newest **and** the
   oldest iOS version that you support. Never on code that is still changing.

A script, [`fast-test-plan`](../scripts/fast-test-plan), generates the fast
plan from the test sources, by a fixed rule. Nobody edits it by hand. Each of
its configurations is named "... (fast-test-plan)": the script rewrites only a
file with that mark, and never any other file or the full plan. CI checks
that it is up to date.

A class counts as hosted UI when:

- its name contains `Hosted`; or
- it inherits from a hosted base class (that you name), directly or not; or
- its code names a window marker (`UIWindow`, `UIHostingController`, your
  harness types), or a helper function or type that does. Helpers in an
  `extension XCTestCase` count too.

The generator reads Swift as text, so it refuses to guess. It stops when braces
do not balance, when a core logic class (that you name) would be skipped, when
a name in its config no longer exists, when a test class has a base class that
it does not know (one from another module: name it in `externalTestBases` or
`hostedBases`), and when it cannot read a class that inherits `XCTestCase`.

Swift Testing suites (`import Testing`, `@Suite`, `@Test`) always run in the
fast plan. The generator cannot skip them yet. It stops if a Swift Testing
suite names a window type, unless you list the suite in `alwaysFast`.

## Example numbers

Example: one app, on an 18-core, 64 GB Mac, with 2 test workers. Your numbers
will differ.

- Full plan: about 36 minutes. Fast plan: about 5 minutes.
- The check for each change (one build, the fast plan, a few hosted classes):
  under 10 minutes.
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
   then a rename), never through a symlink, and never over a file that it did
   not make.
3. Generate the plan and read the list:

   ```sh
   satellites fast-test-plan --list
   satellites fast-test-plan
   ```

4. Add the fast plan to the scheme in Xcode (Edit Scheme, Test, Test Plans).
5. In CI: `satellites fast-test-plan --check` (or
   `<clone>/bin/satellites fast-test-plan --check`). It exits 1 when the plan
   is out of date.
6. For each change (Xcode 16 or later):

   ```sh
   satellites test-change --sim "$SIM_UDID" --scheme MyApp SettingsHostedTests
   ```

   It keeps its results and logs in the build folder, in
   `test-change-runs/run-<time>-<pid>`. It never deletes old runs: it prints
   how much space they use. `satellites cleanup` lists the finished, idle
   ones with the command that deletes each one by hand. The build and the
   test runs join the job of an outer `capped-run` or `job-sim`, so an outer
   limit counts their memory and stops them.
7. On the final commit: `xcodebuild test -scheme MyApp -testPlan MyApp ...` on
   the newest and the oldest iOS.

Tell agents in their brief:

- "Run only the tests near your change: one build-for-testing, then
  `test-without-building` with `-only-testing:` for the new tests and the
  classes that use the changed code. Do not run the full suite. Do not run
  `clean`."
- "If you add, rename or split a test class, run `satellites fast-test-plan`
  and keep the new plan."

## Pitfalls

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
- **Two test points only.** Run the fast check for each change and the full
  plan on the final commit. A full run on code that still changes is wasted.
