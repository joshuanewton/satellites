# Agents never block the chat

## The problem

You talk to one agent (the orchestrator) in a chat about your app. It hands
work to other agents: an Xcode build, a review, a test run. If it runs them in
the foreground, the chat freezes until they finish. If they share one
checkout, their edits mix.

## What to do

- **Every agent job runs in the background.** A small launcher starts the job
  detached (`nohup ... &`) and returns in under a second. The chat keeps
  working. To wait for a job, the orchestrator uses a background wait, or just
  checks the job's status later.
- **Every edit job gets its own git worktree**, made from the current commit,
  with a unique name. Uncommitted work is copied in as a local base commit, so
  the job's diff shows only the job's own edits.
- **Every job gets a job folder**: the prompt, the output, a `status.json`
  (state, start, end, exit code), and `diff.patch` for edit jobs.
- **Jobs never commit, push or touch shared branches.** A person (or the
  orchestrator) reviews `diff.patch`, applies it and commits.
- **Jobs run under `caffeinate -ims`**, so the Mac does not sleep, and under a
  time limit. A heavy job takes its slot first, then keeps the Mac awake.
- **A job's worktree is saved before it is removed.** The cleanup commits the
  final content to a private ref first. Ignored files are not in such a commit:
  jobs keep nothing important in ignored files.

### Deny rules for agent shells

Agent CLIs let you deny shell commands. Deny these for every job:

- git commands that change history or remotes: `push`, `commit`, `reset`,
  `rebase`, `checkout`, `switch`, `branch`, `stash`, `worktree`, `clean`, ...
- `xcrun simctl erase`, `delete`, `shutdown all`, `runtime`; `killall`, `pkill`
  (`PROTECTED_SIMS` binds the Satellites scripts only, so these rules are what
  keeps an agent's own `simctl` away from your simulators);
  `simslim`, and the `satellites` commands that change the Mac (`setup`,
  `undo`, `cleanup`, `job-sim`, `simslim-guard`, `memguard`): the job runner
  uses those, not the agent. Agents keep `health`, `capped-run`, `test-change`
  and `fast-test-plan`;
- `sudo`, `security`, `osascript`, `open`, `launchctl`, `defaults`, `ssh`;
- other agent CLIs;
- network tools, unless the job needs them.

A job that needs a simulator gets `xcodebuild` and `simctl` back, but only for
its own disposable simulator (see
[Disposable simulators](02-disposable-simulators.md)). Its brief names the UDID.

### Heavy and light

- **Light** (no queue): reviews, plans, research, text edits.
- **Heavy** (queue, see [Heavy-job queue](03-heavy-job-queue.md)): jobs that
  build, test, or boot a simulator.
- **Reviewers get no simulator.** They read the whole repo and attach a failing
  test (code and exact test name) to each finding. Someone else runs the test.
  A finding that its test reproduces blocks the change.

## Example numbers

Examples from one setup with many agents. Your numbers will differ.

- A foreground agent run once froze the chat for 10 minutes.
- In one week, heavy jobs waited 103 hours in the queue against 133 hours of
  work (median wait 74 minutes). Reviews were about 60% of the heavy jobs.
- One feature took 9 review rounds and 9 fix jobs in about 33 hours. Each round
  found one more small gap. The lesson: after 3 review rounds, stop and look
  at the design again from the start.
- Fix jobs took 1.5-3 hours, of which the tests took about 20 minutes. Each
  started a new agent session and read the code again.
- A dead job's leftovers kept running: one `xctest` ran at 360% CPU fifteen
  minutes after its job died. `capped-run` and `job-sim` now stop a job's whole
  process group when it ends.

## How to set it up

A minimal background launcher:

```sh
#!/bin/bash
# run-job <name> <prompt-file> [heavy]: start one agent job in the background.
set -e
name=$1 prompt=$2 heavy=${3:-}
id=$(date +%Y%m%d-%H%M%S)-$name
jobdir=~/agent-jobs/$id
mkdir -p "$jobdir"
git worktree add -q --detach ~/agent-worktrees/"$id" HEAD
cp "$prompt" "$jobdir/prompt.txt"
run=(caffeinate -ims satellites capped-run --time 7200 --mem 16G --
     your-agent-cli --cwd ~/agent-worktrees/"$id" --prompt-file "$jobdir/prompt.txt")
[ -z "$heavy" ] || run=(satellites heavy-slot -- satellites job-sim run "$id" -- "${run[@]}")
nohup "${run[@]}" >"$jobdir/output" 2>"$jobdir/stderr" </dev/null &
echo "started $id: $jobdir"
```

Replace `your-agent-cli` and its options with the real command of your agent
CLI (Claude Code, Codex or another). A heavy job gets a slot first, then its own
simulator in `$SIM_UDID`, then `caffeinate` and the limits.

`job-sim` and the `capped-run` inside it form one job (they pass a job id
down). At the end of the job, at a limit, or on TERM, the outer wrapper stops
every process group of the job, the inner one's too: TERM, then KILL after its
grace. The inner wrapper gets a shorter grace, so it ends its own work first.
Only then is the simulator deleted. If the launcher itself is killed with
`kill -9`, the job and its simulator stay: `satellites status` shows them, and
`satellites job-sim reap` lists them with the command that deletes each
simulator by hand (it deletes nothing itself).

**The limits cover the job's registered process groups, not every process
that the agent starts.** In the launcher above, `capped-run` limits the agent
CLI's own group. Some agent CLIs start each tool shell in a new process group;
a build that such a shell starts is then outside the job: not counted, not
stopped. Have the agent run its builds and tests through `satellites
capped-run` or `satellites test-change` (the brief below says so), so that
they join the job. No limit covers the apps inside a simulator.

The wrappers start the job in a new session, without a terminal. They fit
jobs that run on their own, like these; not a program that waits for your
keyboard.

Then:

- Keep 3-4 jobs per chat at most, so that you can review the diffs.
- Start all reviewers of a round together. Fix every reproduced finding in one
  fix job.
- Clean up a finished job: save its worktree to a ref (and copy any ignored
  file that it needs), then remove the worktree.

### A brief for iOS agent jobs

Put this in your app repo's agent instructions (`AGENTS.md`, `CLAUDE.md` or
your agent CLI's equivalent). Adjust the names.

```markdown
## Building and testing on this Mac (Satellites)

- Use only your own simulator: `-destination "platform=iOS Simulator,id=$SIM_UDID"`.
  Never use, erase, reset or delete another simulator. Never run `simctl erase`,
  `simctl delete` or `simctl shutdown all`.
- Before heavy work, run `satellites health`. On WAIT, wait (at most an hour). On LOW-DISK, go on and say so. On STOP or UNKNOWN, stop and say so.
- Use the shared build folder: `-derivedDataPath ~/.derived/<checkout>`. Never run `clean`.
- Run tests through a limit: `satellites capped-run --time 3600 --mem 12G -- xcodebuild ...`.
- For each change, run `satellites test-change --sim "$SIM_UDID" --scheme MyApp <hosted classes near the change>`.
  Do not run the full suite; it runs once, on the final commit.
- If `xcodebuild` says "waiting for a build slot", that is normal. Do not retry, kill or bypass it.
- If you add, rename or split a test class, run `satellites fast-test-plan` and keep the new plan.
- Run long builds in the background. Shut down any simulator that you booted.
- Do not commit, push, or change branches. Leave your changes as a diff.
```

## Pitfalls

- **Never run the agent CLI in the foreground of the chat.**
- **Deny rules and worktrees are not a sandbox.** Do not run agents on code from
  outside contributors (pull requests from forks) on this Mac, under your
  account. Use a disposable, unprivileged runner for that.
- **A dead job's builds keep running** if they left its process group. Stop
  your own leftovers by path (the job's worktree or build folder), confirm with
  `ps`, then clean up.
- **On a busy Mac, an agent CLI can fail its sign-in.** One CLI failed with a
  token lookup timeout under heavy load. The sign-in was fine; the process did
  not get CPU in time. Wait for the load to drop, then resume the session.
- **Do not paste diffs into a review prompt.** Give the reviewer the whole repo.
  A reviewer that sees only a diff cannot check the callers and raises false
  alarms.
- **Never give a job secrets**, `.env` files, or your agent CLI's own auth files.
- **Filter an agent's diff before you apply it.** A diff can hold build output
  or binary files. Keep only source paths, then check `git status`.
- **Builds can rewrite tracked files.** An Xcode build can update tracked
  `.xcstrings` String Catalogs. Do not commit catalog changes that a build made.
- **Watch where agents put new files.** A `README.md` inside an app target's
  synchronized folder is copied into the app; a second one breaks the build
  (duplicate resource).
