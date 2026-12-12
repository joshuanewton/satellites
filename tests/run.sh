#!/bin/bash
# shellcheck disable=SC2317,SC2329 # test functions are called by name ("test_$t")
# tests/run.sh: hermetic tests for the Satellites scripts.
#
# Every test gets a fake HOME and stub state under tests/.tmp. Stubs stand in
# for xcrun/simctl, simslim, launchctl, tmutil and the real xcodebuild. The
# only real processes are harmless ones that the tests start themselves
# (sleep, small Python programs) and the read-only tools ps, lsof and sysctl.
# The stopping and deleting paths run for real, but only on what the tests
# made: processes that the tests started and registered in the fake HOME, and
# folders and stub simulators under tests/.tmp. Nothing here touches real
# simulators, LaunchAgents or files outside tests/.tmp. Run it under a time
# limit: timeout 600 tests/run.sh. With CI=true, a skipped test is a failure.
# Run one at a time: the in-use checks look at every process on the Mac, so a
# second run (with the same fixture UDIDs) makes the first one refuse deletes.
#
#   tests/run.sh            all tests
#   tests/run.sh NAME...    only the named tests (for example: capped_run memguard)

REPO=$(cd "$(dirname "$0")/.." && pwd -P)
export REPO
S=$REPO/scripts
SAT_BIN=$REPO/bin/satellites # the commands that Satellites prints start with this absolute path
STUBS=$REPO/tests/stubs
TMP_ROOT=$REPO/tests/.tmp/run-$$
BASE_PATH=/usr/bin:/bin:/usr/sbin:/sbin
PROT=AAAAAAAA-0000-4000-8000-000000000001
OTHER=BBBBBBBB-0000-4000-8000-000000000002
JOB=CCCCCCCC-0000-4000-8000-000000000003
LEAK=DDDDDDDD-0000-4000-8000-000000000004
NOREC=EEEEEEEE-0000-4000-8000-000000000005
BUSY=FFFFFFFF-0000-4000-8000-000000000006
pass=0 failed=0 current=""
# The optional deny list of private words (see privacy_scanner), read before new_env clears SATELLITES_*.
PRIVATE_WORDS=${SATELLITES_PRIVATE_WORDS:-}
case $PRIVATE_WORDS in '' | /*) ;; *) PRIVATE_WORDS=$PWD/$PRIVATE_WORDS ;; esac

chmod +x "$STUBS"/* 2>/dev/null

new_env() { # name -> a fresh fake HOME and stub state; clears every setting; cd into it
  current=$1
  T=$TMP_ROOT/$1
  mkdir -p "$T/home" "$T/state"
  mkdir -p "$T/home/.Trash" && chmod 700 "$T/home/.Trash" # every macOS home folder has one
  for v in $(env | sed -n 's/^\([A-Z][A-Z0-9_]*\)=.*/\1/p'); do
    case $v in
      PROTECTED_SIMS | JOB_SIM_* | SATELLITES_* | HEAVY_* | BUILD_LOCK* | TEST_WORKERS_MAX | XCODEBUILD_REAL | \
        MEMGUARD_* | CLEANUP_* | DERIVED_DATA_ROOT | TEST_CHANGE_* | SIMSLIM_* | HEALTH_* | LOAD_LOG_* | STUB_* | \
        ACTIVE_WORK_* | ZDOTDIR) unset "$v" ;;
    esac
  done
  export HOME=$T/home STUB_STATE=$T/state PATH="$STUBS:$BASE_PATH" SHELL=/bin/zsh
  export SATELLITES_LAUNCHCTL=$STUBS/launchctl SATELLITES_TMUTIL=$STUBS/tmutil
  # The gate looks for these process names; none of them runs.
  export ACTIVE_WORK_PROCESSES="satellites-test-none-$$"
  cd "$T" || exit 1 # a relative path that a script wrongly uses lands here, inside tests/.tmp
}

check() { # description command... -> counts a pass or a failure
  local what=$1
  shift
  if "$@"; then pass=$((pass + 1)); else failed=$((failed + 1)); echo "FAIL [$current] $what"; fi
}
skip() { # reason -> a skipped check; with CI=true it counts as a failure
  echo "SKIP [$current] $*"
  if [ "${CI:-}" = true ]; then failed=$((failed + 1)); echo "FAIL [$current] skipped in CI: $*"; fi
}
is() { [ "$1" = "$2" ] || { echo "   got '$1', want '$2'" >&2; return 1; }; }
has() { grep -q -- "$2" "$1" 2>/dev/null || { echo "   '$2' not in $1" >&2; return 1; }; }
hasnt() { ! grep -q -- "$2" "$1" 2>/dev/null || { echo "   '$2' found in $1" >&2; return 1; }; }
gone() { ! kill -0 "$1" 2>/dev/null; }
alive() { kill -0 "$1" 2>/dev/null; }
count() { grep -c -- "$2" "$1" 2>/dev/null; }
waitfor() { # file [pattern] -> waits up to 30 s until the file is not empty (and holds the pattern)
  local n=0
  while [ "$n" -lt 300 ]; do
    [ -s "$1" ] && { [ -z "${2:-}" ] || grep -q -- "$2" "$1"; } && return 0
    sleep 0.1
    n=$((n + 1))
  done
  return 1
}
limit() { # secs command... -> runs the command; TERM after secs (portable: no timeout(1) needed)
  local secs=$1 pid watcher rc
  shift
  "$@" &
  pid=$!
  (sleep "$secs" && kill -TERM "$pid" 2>/dev/null) &
  watcher=$!
  wait "$pid"
  rc=$?
  kill "$watcher" 2>/dev/null
  wait "$watcher" 2>/dev/null
  return "$rc"
}

config() { mkdir -p "$HOME/.config/satellites" && printf '%b' "$1" >"$HOME/.config/satellites/config"; }

mksim() { # udid name [state [unavailable]] -> a fake simulator (device.plist, and in the xcrun stub's list)
  python3 - "$1" "$2" "${3:-Shutdown}" "${4:-}" <<'EOF'
import json, os, plistlib, sys
udid, name, st, avail = sys.argv[1:5]
home, state = os.environ["HOME"], os.environ["STUB_STATE"]
d = os.path.join(home, "Library/Developer/CoreSimulator/Devices", udid)
os.makedirs(d, exist_ok=True)
with open(os.path.join(d, "device.plist"), "wb") as f:
    plistlib.dump({"name": name, "UDID": udid}, f)
p = os.path.join(state, "devices.json")
try:
    devs = json.load(open(p))
except (OSError, ValueError):
    devs = {"default": [], "testing": []}
devs["default"].append({"udid": udid, "name": name, "state": st, "isAvailable": avail != "unavailable"})
json.dump(devs, open(p, "w"))
EOF
}

mkrec() { # udid name [owner pid] -> the record that job-sim writes when it creates a simulator
  python3 - "$@" <<'EOF'
import os, sys
sys.path.insert(0, os.path.join(os.environ["REPO"], "scripts", "lib"))
import satlib
a = sys.argv[1:] + [""]
satlib.write_sim_record(a[0], a[1], "", int(a[2]) if a[2] else None)
EOF
}

mkdd() { # folder -> a folder like Xcode DerivedData: info.plist with WorkspacePath, Build/Intermediates.noindex
  mkdir -p "$1/Build/Intermediates.noindex" &&
    echo x >"$1/Build/Intermediates.noindex/f" &&
    /usr/bin/plutil -create xml1 "$1/info.plist" &&
    /usr/bin/plutil -insert WorkspacePath -string /tmp/MyApp/MyApp.xcodeproj "$1/info.plist"
}

old() { find "$@" -exec touch -h -t 202001010000 {} +; }

mktrash() { mkdir -p "$HOME/.Trash" && chmod 700 "$HOME/.Trash"; } # every macOS home folder has one

# ---------------------------------------------------------------- settings

test_protected_config_variants() {
  local n=0 line
  for line in "PROTECTED_SIMS=\"$PROT\"" "PROTECTED_SIMS = $PROT   # my own phone" \
    "export PROTECTED_SIMS='$(echo "$PROT" | tr 'A-Z' 'a-z')'" "PROTECTED_SIMS=$PROT\r" "  PROTECTED_SIMS=,$OTHER , $PROT" \
    "PROTECTED_SIMS=$OTHER $PROT" "PROTECTED_SIMS=$OTHER\t$PROT"; do
    n=$((n + 1))
    new_env "protected_variant_$n"
    config "$line\n"
    mksim "$PROT" "job-sim-mine"
    mkrec "$PROT" "job-sim-mine"
    "$S/simslim-guard" on "$PROT" >"$T/out" 2>&1
    check "variant $n refused (exit 64)" is "$?" 64
    check "variant $n never reached simslim" hasnt "$STUB_STATE/calls" simslim
  done
  new_env protected_empty_env
  config "PROTECTED_SIMS=$PROT\n"
  mksim "$PROT" "job-sim-mine"
  PROTECTED_SIMS="" "$S/simslim-guard" status "$PROT" >"$T/out" 2>&1
  check "an empty PROTECTED_SIMS variable does not switch protection off" is "$?" 64
  new_env protected_bad_entry
  config "PROTECTED_SIMS=not-a-udid\n"
  "$S/simslim-guard" status "$OTHER" >"$T/out" 2>&1
  check "a bad PROTECTED_SIMS entry stops simslim-guard" is "$?" 64
  "$S/active-work-gate" >"$T/gate" 2>&1
  check "a bad PROTECTED_SIMS entry makes the gate UNCERTAIN" is "$?" 20
  "$S/job-sim" list >"$T/out" 2>&1
  check "a bad PROTECTED_SIMS entry stops job-sim" is "$?" 64
  "$S/test-change" --sim "$OTHER" --scheme X >"$T/out" 2>&1
  check "a bad PROTECTED_SIMS entry stops test-change" is "$?" 64

  # Each UDID in its own quotes: the second one must never be dropped. Every mutating command stops.
  new_env protected_quoted_entries
  config "PROTECTED_SIMS=\"$OTHER\",\"$PROT\"\n"
  mksim "$PROT" "job-sim-mine"
  mkrec "$PROT" "job-sim-mine"
  old "$HOME/Library/Developer/CoreSimulator"
  "$S/simslim-guard" on "$PROT" >"$T/out" 2>&1
  check "quoted entries: simslim-guard on stops (exit 64)" is "$?" 64
  check "  it says why" has "$T/out" "PROTECTED_SIMS has text after its closing quote"
  "$S/job-sim" delete "$PROT" --apply >"$T/out" 2>&1
  check "quoted entries: job-sim delete stops (exit 64)" is "$?" 64
  check "  it says why" has "$T/out" "PROTECTED_SIMS has text after its closing quote"
  "$S/test-change" --sim "$PROT" --scheme X >"$T/out" 2>&1
  check "quoted entries: test-change stops (exit 64)" is "$?" 64
  "$S/dev-cleanup" --json --only simulators >"$T/out" 2>&1
  check "quoted entries: dev-cleanup stops (exit 64)" is "$?" 64
  "$S/memguard" --check >"$T/out" 2>&1
  check "quoted entries: memguard stops (exit 64)" is "$?" 64
  "$S/setup" --no-agents >"$T/out" 2>&1
  check "quoted entries: setup stops (exit 64)" is "$?" 64
  check "  none of them reached simslim" hasnt "$STUB_STATE/calls" simslim
  check "  nor deleted a simulator" hasnt "$STUB_STATE/calls" "simctl delete"

  # A config in a folder that cannot be searched may be there: it is not "no config".
  new_env protected_unsearchable_folder
  config "PROTECTED_SIMS=$PROT\n"
  mksim "$PROT" "job-sim-mine"
  mkrec "$PROT" "job-sim-mine"
  old "$HOME/Library/Developer/CoreSimulator"
  chmod 600 "$HOME/.config/satellites"
  "$S/simslim-guard" on "$PROT" >"$T/out" 2>&1
  check "a config folder that cannot be searched: simslim-guard stops (exit 64)" is "$?" 64
  check "  it says why" has "$T/out" "cannot be read"
  "$S/job-sim" delete "$PROT" --apply >"$T/out" 2>&1
  check "  job-sim stops too (exit 64)" is "$?" 64
  chmod 700 "$HOME/.config/satellites"
  check "  nothing reached simslim" hasnt "$STUB_STATE/calls" simslim
  check "  nothing was deleted" hasnt "$STUB_STATE/calls" "simctl delete"
}

# One table of config files, read by the bash parser (config.sh) and the Python
# parser (satlib.py): both must give the same protected list, the same value of
# HEAVY_MIN, and the same exit code.
config_probe_bash() {
  bash -c '. "$1/scripts/lib/config.sh"; sat_load_config; sat_protected_sims || exit 64
    out=""; for u in $(printf "%s\n" $SAT_PROTECTED | sort); do out="$out$u "; done
    echo "$out|${HEAVY_MIN-unset}"' _ "$REPO" 2>/dev/null
}
config_probe_python() {
  python3 -c 'import os, sys; sys.path.insert(0, os.path.join(sys.argv[1], "scripts", "lib")); import satlib
satlib.load_config(); u = sorted(satlib.protected_sims())
print("".join(x + " " for x in u) + "|" + os.environ.get("HEAVY_MIN", "unset"))' "$REPO" 2>/dev/null
}

test_config_parsing() {
  new_env config_parsing
  local both="$PROT $OTHER |unset" n=0 c want b p rb rp
  # case<TAB>expected output, or "64" for exit 64
  while IFS=$'\t' read -r c want; do
    n=$((n + 1))
    config "$c\n"
    b=$(config_probe_bash) rb=$?
    p=$(config_probe_python) rp=$?
    [ "$want" = 64 ] && check "case $n ($c): bash exits 64" is "$rb" 64 && check "case $n: python exits 64" is "$rp" 64
    if [ "$want" != 64 ]; then
      check "case $n ($c): bash reads it" is "$b" "$want"
      check "case $n: python reads it the same" is "$p" "$want"
    fi
  done <<EOF
PROTECTED_SIMS=$OTHER,$PROT	$both
PROTECTED_SIMS=$OTHER $PROT	$both
PROTECTED_SIMS = "$PROT,  $OTHER"  # mine	$both
PROTECTED_SIMS=\t$(echo "$OTHER" | tr 'A-Z' 'a-z'), $PROT	$both
PROTECTED_SIMS=$OTHER,\n$PROT	64
PROTECTED_SIMS="$OTHER,\n$PROT"	64
PROTECTED_SIMS=$OTHER,not-a-udid	64
PROTECTED_SIMS=$OTHER;$PROT	64
PROTECTED_SIMS="$OTHER","$PROT"	64
PROTECTED_SIMS='$OTHER' '$PROT'	64
PROTECTED_SIMS="$OTHER"#$PROT	64
PROTECTED_SIMS='$OTHER, $PROT' # both	$both
PROTECTED_SIMS= # none\nHEAVY_MIN= # default	|
HEAVY_MIN=2 # two	|2
EOF
  config "PROTECTED_SIMS=$OTHER\n"
  PROTECTED_SIMS="$PROT
" config_probe_bash >/dev/null
  check "a line break in the PROTECTED_SIMS variable: bash exits 64" is "$?" 64
  PROTECTED_SIMS="$PROT
" config_probe_python >/dev/null
  check "a line break in the PROTECTED_SIMS variable: python exits 64" is "$?" 64
  chmod 000 "$HOME/.config/satellites/config"
  config_probe_bash >/dev/null
  check "a config file that cannot be read: bash exits 64" is "$?" 64
  config_probe_python >/dev/null
  check "a config file that cannot be read: python exits 64" is "$?" 64
  chmod 600 "$HOME/.config/satellites/config"
  chmod 600 "$HOME/.config/satellites"
  config_probe_bash >/dev/null
  check "a config folder that cannot be searched: bash exits 64" is "$?" 64
  config_probe_python >/dev/null
  check "a config folder that cannot be searched: python exits 64" is "$?" 64
  chmod 700 "$HOME/.config/satellites"

  # Numeric safety settings: a bad value stops the call (exit 64), never a silent default.
  local v
  for v in BUILD_LOCK_SLOTS=lots BUILD_LOCK_SLOTS=0 TEST_WORKERS_MAX=9 TEST_WORKERS_MAX=two BUILD_LOCK_WAIT_MAX=1h; do
    env "$v" XCODEBUILD_REAL="$STUBS/xcodebuild-real" "$S/xcodebuild-lock" build >"$T/out" 2>&1
    check "xcodebuild-lock: $v exits 64" is "$?" 64
  done
  check "and xcodebuild never ran" hasnt "$STUB_STATE/calls" "xcodebuild-real"
}

test_config_paths() {
  new_env config_paths
  config "HEAVY_DIR=~/locks\nCLEANUP_DERIVED_ROOTS=~/dd\nMEMGUARD_LOG = \"~/logs/mg.log\"\n"
  mkdir -p "$HOME/dd"
  mkdd "$HOME/dd/App-1"
  old "$HOME/dd/App-1"
  "$S/heavy-slot" --status >"$T/out" 2>&1
  check "bash: ~/ in a config value is the home folder" [ -d "$HOME/locks" ]
  check "bash: no literal '~' folder in the current folder" [ ! -e "$T/~" ]
  "$S/dev-cleanup" --only derived-data >"$T/out" 2>&1
  check "python: ~/ in a config list is the home folder" has "$T/out" "would-delete .*$HOME/dd/App-1"
  "$S/memguard" --check >"$T/out" 2>&1
  check "python: ~/ in a quoted value is expanded too" is "$?" 0
  HEAVY_DIR=locks "$S/heavy-slot" --status >"$T/out" 2>&1
  check "a relative HEAVY_DIR exits 64" is "$?" 64
  BUILD_LOCK_DIR=locks XCODEBUILD_REAL=$STUBS/xcodebuild-real "$S/xcodebuild-lock" build >"$T/out" 2>&1
  check "a relative BUILD_LOCK_DIR exits 64" is "$?" 64
  CLEANUP_DERIVED_ROOTS=relative/path "$S/dev-cleanup" --only derived-data >"$T/out" 2>&1
  check "a relative cleanup root exits 64" is "$?" 64
  MEMGUARD_LOG=relative.log "$S/memguard" --check >"$T/out" 2>&1
  check "a relative MEMGUARD_LOG exits 64" is "$?" 64
  check "nothing was made in the current folder" [ ! -e "$T/locks" ]
}

# ---------------------------------------------------------------- simulators

test_simslim_guard() {
  new_env simslim_guard
  mksim "$JOB" "job-sim-build-1a2b3c"
  mkrec "$JOB" "job-sim-build-1a2b3c"
  mksim "$NOREC" "job-sim-stray-9f8e7d"
  mksim "$OTHER" "My iPhone"
  "$S/simslim-guard" on "$JOB" --except widgets >"$T/out" 2>&1
  check "on <recorded disposable simulator> passes" is "$?" 0
  check "simslim got the call" has "$STUB_STATE/calls" "simslim on $JOB --except widgets"
  "$S/simslim-guard" on "$NOREC" >"$T/out" 2>&1
  check "on <prefix, but no job-sim record> is refused" is "$?" 64
  "$S/simslim-guard" on "$JOB" --all >"$T/out" 2>&1
  check "an unknown option is refused" is "$?" 64
  "$S/simslim-guard" on "$JOB" "$OTHER" >"$T/out" 2>&1
  check "a second UDID is refused" is "$?" 64
  "$S/simslim-guard" on "$JOB" --except --all >"$T/out" 2>&1
  check "an option as a list value is refused" is "$?" 64
  check "none of these reached simslim" is "$(count "$STUB_STATE/calls" simslim)" 1
  "$S/simslim-guard" on "$OTHER" >"$T/out" 2>&1
  check "on <a simulator without the prefix> is refused" is "$?" 64
  "$S/simslim-guard" status "$OTHER" >"$T/out" 2>&1
  check "status <any unprotected simulator> passes" is "$?" 0
  "$S/simslim-guard" erase "$JOB" >"$T/out" 2>&1
  check "erase is refused" is "$?" 64
  "$S/simslim-guard" on "${JOB%-*}" >"$T/out" 2>&1
  check "a partial UDID is refused" is "$?" 64
  JOB_SIM_PREFIX="" "$S/simslim-guard" on "$JOB" >"$T/out" 2>&1
  check "an empty JOB_SIM_PREFIX is refused" is "$?" 64
}

test_job_sim() {
  new_env job_sim
  config "PROTECTED_SIMS=$PROT\n"
  mksim "$PROT" "job-sim-looks-like-a-job"
  mkrec "$PROT" "job-sim-looks-like-a-job"
  mksim "$JOB" "job-sim-old-abc123"
  mkrec "$JOB" "job-sim-old-abc123"
  mksim "$NOREC" "job-sim-stray-123456"
  mksim "$OTHER" "iPhone 17"
  old "$HOME/Library/Developer/CoreSimulator" # idle for longer than CLEANUP_SIM_IDLE_DAYS
  "$S/job-sim" list >"$T/out" 2>&1
  check "list marks a prefix simulator without a record" has "$T/out" "$NOREC .*NO RECORD"
  "$S/job-sim" delete "$JOB" >"$T/out" 2>&1
  check "delete without --apply exits 0" is "$?" 0
  check "delete without --apply is a dry run" has "$T/out" "would delete"
  check "the dry run deleted nothing" hasnt "$STUB_STATE/calls" "simctl delete"
  "$S/job-sim" delete "$JOB" --apply >"$T/out" 2>&1
  check "delete --apply deletes a recorded simulator" has "$STUB_STATE/calls" "simctl delete $JOB"
  check "and removes its record" [ ! -e "$HOME/.cache/satellites/sims/$JOB" ]
  "$S/job-sim" delete "$PROT" --apply >"$T/out" 2>&1
  check "a protected simulator is refused" has "$T/out" "protected"
  "$S/job-sim" delete "$NOREC" --apply >"$T/out" 2>&1
  check "a prefix simulator without a record is refused" has "$T/out" "no record"
  "$S/job-sim" delete "$OTHER" --apply >"$T/out" 2>&1
  check "a stock simulator is refused" has "$T/out" "no record"
  check "none of them was deleted" is "$(count "$STUB_STATE/calls" "simctl delete")" 1
  JOB_SIM_PREFIX="" "$S/job-sim" list >"$T/out" 2>&1
  check "an empty JOB_SIM_PREFIX is refused" is "$?" 64

  "$S/job-sim" run t1 -- sh -c 'echo "$SIM_UDID" >"$0"' "$T/udid" >"$T/out" 2>&1
  check "run exits with the command's code" is "$?" 0
  local udid
  udid=$(cat "$T/udid" 2>/dev/null)
  check "the job got SIM_UDID" grep -Eq '^[0-9A-F-]{36}$' "$T/udid"
  check "the name is unique (prefix, name, random part)" grep -Eq "simctl create job-sim-t1-[0-9a-f]{6} " "$STUB_STATE/calls"
  check "the simulator was deleted after the job" has "$STUB_STATE/calls" "simctl delete $udid"
  check "its record is gone" [ ! -e "$HOME/.cache/satellites/sims/$udid" ]
  check "the job's process group was unregistered" is "$(find "$HOME/.cache/satellites/groups" -type f 2>/dev/null | wc -l | tr -d ' ')" 0

  local t0=$SECONDS
  "$S/job-sim" run t2 --time 1 -- sleep 30 >"$T/out" 2>&1
  check "a job over its time limit exits 124" is "$?" 124
  check "the time limit acted quickly" [ $((SECONDS - t0)) -lt 25 ]
  local deletes
  deletes=$(count "$STUB_STATE/calls" 'simctl delete')
  STUB_CREATE_FAIL=1 "$S/job-sim" run t3 -- true >"$T/out" 2>&1
  check "a failed create fails the run" [ "$?" -ne 0 ]
  check "a failed create deletes nothing by name" is "$(count "$STUB_STATE/calls" 'simctl delete')" "$deletes"

  # --slim: the recorded simulator goes through simslim-guard to simslim.
  JOB_SIM_SLIM_EXCEPT=widgets "$S/job-sim" run t9 --slim -- sh -c 'echo "$SIM_UDID" >"$0"' "$T/udid9" >"$T/out" 2>&1
  check "--slim: the job passes" is "$?" 0
  check "--slim: simslim slimmed the job's simulator, through the guard" has "$STUB_STATE/calls" "simslim on $(cat "$T/udid9") --except widgets"
  check "--slim: the simulator is shut down before the job, deleted after it" has "$STUB_STATE/calls" "simctl delete $(cat "$T/udid9")"

  # A job that ignores TERM gets KILL after the grace, before its simulator goes.
  t0=$SECONDS
  JOB_SIM_GRACE=1 "$S/job-sim" run t4 --time 1 -- sh -c 'trap "" TERM; echo $$ >"$0"; exec sleep 60' "$T/pid4" >"$T/out" 2>&1
  check "a job that ignores TERM: exit 124" is "$?" 124
  check "a job that ignores TERM is gone when job-sim returns" gone "$(cat "$T/pid4")"
  check "and that took about the grace, not the job's 60 s" [ $((SECONDS - t0)) -lt 45 ]

  # TERM to job-sim: a bounded cancel, also when the job ignores TERM.
  JOB_SIM_GRACE=1 "$S/job-sim" run t5 -- sh -c 'trap "" TERM; echo $$ >"$0"; exec sleep 60' "$T/pid5" >"$T/out5" 2>&1 &
  local js=$!
  waitfor "$T/pid5"
  kill -TERM "$js"
  wait "$js"
  check "TERM to job-sim: exit 143" is "$?" 143
  check "TERM to job-sim: the job is gone" gone "$(cat "$T/pid5")"
  check "TERM to job-sim: the simulator is deleted" has "$T/out5" "deleted job-sim-t5-"

  # Nested wrappers share one job: job-sim stops the inner capped-run's group too.
  JOB_SIM_GRACE=1 "$S/job-sim" run t6 --time 2 -- "$S/capped-run" --time 60 -- \
    sh -c 'trap "" TERM; echo $$ >"$0"; exec sleep 60' "$T/pid6" >"$T/out" 2>&1
  check "nested: the outer limit wins (124)" is "$?" 124
  check "nested: the inner group is gone before the simulator is deleted" gone "$(cat "$T/pid6")"

  # A failed delete after a passing job: a teardown error, not success.
  STUB_DELETE_FAIL=1 "$S/job-sim" run t7 -- true >"$T/out" 2>&1
  check "a failed teardown after a passing job: exit 70" is "$?" 70
  check "it says so" has "$T/out" "teardown failed"

  # kill -9 of job-sim leaves the job and the simulator. reap only reports; a person deletes by hand.
  "$S/job-sim" run t8 -- sh -c 'echo $$ >"$0"; exec sleep 60' "$T/pid8" >"$T/out8" 2>&1 &
  js=$!
  waitfor "$T/pid8"
  kill -9 "$js"
  wait "$js" 2>/dev/null
  local u8
  u8=$(sed -n 's/.*created job-sim-t8-[0-9a-f]* (\([0-9A-F-]*\)).*/\1/p' "$T/out8")
  "$S/job-sim" reap >"$T/reap" 2>&1
  check "reap exits 0" is "$?" 0
  check "reap lists the leftover" has "$T/reap" "leftover job-sim-t8-"
  check "reap names the job's processes that still run" has "$T/reap" "process group(s) $(cat "$T/pid8")"
  check "reap prints the command that deletes it by hand" has "$T/reap" "satellites job-sim delete $u8 --apply"
  check "reap stops nothing" alive "$(cat "$T/pid8")"
  "$S/job-sim" list >"$T/out" 2>&1
  check "list shows the leftover" has "$T/out" "job-sim-t8-.*LEFTOVER"
  "$S/setup" --status >"$T/out" 2>&1
  check "satellites status shows the leftover" has "$T/out" "job simulator: .*job-sim-t8-.*LEFTOVER"
  deletes=$(count "$STUB_STATE/calls" 'simctl delete')
  "$S/job-sim" reap --apply >"$T/reap" 2>&1
  check "reap --apply is refused (exit 2): reap only reports" is "$?" 2
  check "reap --apply stopped nothing" alive "$(cat "$T/pid8")"
  "$S/job-sim" delete "$u8" --apply >"$T/out" 2>&1
  check "delete by hand is refused while the job's processes run" has "$T/out" "processes of its job may still run"
  check "nothing was deleted by reap or that delete" is "$(count "$STUB_STATE/calls" 'simctl delete')" "$deletes"
  kill "$(cat "$T/pid8")"
  while alive "$(cat "$T/pid8")"; do sleep 0.2; done
  "$S/job-sim" delete "$u8" --apply >"$T/out" 2>&1
  check "a leftover that changed in the last CLEANUP_SIM_IDLE_DAYS is refused, like the report" has "$T/out" "changed recently"
  old "$HOME/Library/Developer/CoreSimulator/Devices/$u8"
  "$S/job-sim" delete "$u8" --apply >"$T/out" 2>&1
  check "after the job's processes are gone, and idle, delete by hand works" has "$STUB_STATE/calls" "simctl delete $u8"
  local u7
  u7=$(sed -n 's/^\([0-9A-F-]\{36\}\) .*job-sim-t7-.*/\1/p' <("$S/job-sim" list 2>&1))
  old "$HOME/Library/Developer/CoreSimulator/Devices/$u7"
  "$S/job-sim" delete "$u7" --apply >"$T/out" 2>&1
  check "the failed delete of t7 can be retried by hand" has "$STUB_STATE/calls" "simctl delete $u7"
  check "only the protected simulator's record is left" is "$(ls "$HOME/.cache/satellites/sims")" "$PROT"

  # A simulator that becomes protected while its job runs is kept at the end.
  "$S/job-sim" run t10 -- sh -c 'echo "$SIM_UDID" >"$0"; while [ ! -e "$1" ]; do sleep 0.2; done' "$T/udid10" "$T/go10" >"$T/out10" 2>&1 &
  js=$!
  waitfor "$T/udid10"
  printf 'PROTECTED_SIMS=%s, %s\n' "$PROT" "$(cat "$T/udid10")" >"$HOME/.config/satellites/config"
  touch "$T/go10"
  wait "$js"
  check "protected during the job: a teardown failure (70)" is "$?" 70
  check "it says that the simulator is protected now" has "$T/out10" "is protected now; it is kept"
  check "it was not deleted" hasnt "$STUB_STATE/calls" "simctl delete $(cat "$T/udid10")"
  config "PROTECTED_SIMS=$PROT\n"

  # A config file that cannot be read at the end keeps the simulator.
  "$S/job-sim" run t11 -- sh -c 'echo "$SIM_UDID" >"$0"; while [ ! -e "$1" ]; do sleep 0.2; done' "$T/udid11" "$T/go11" >"$T/out11" 2>&1 &
  js=$!
  waitfor "$T/udid11"
  chmod 000 "$HOME/.config/satellites/config"
  touch "$T/go11"
  wait "$js"
  check "an unreadable config at the end: exit 70" is "$?" 70
  check "it says why it kept the simulator" has "$T/out11" "cannot read the protected simulators again"
  check "it was not deleted" hasnt "$STUB_STATE/calls" "simctl delete $(cat "$T/udid11")"
  chmod 600 "$HOME/.config/satellites/config"

  # A registered group of the job that cannot be proven (its leader is gone, a member runs)
  # is never signalled, and the simulator is kept.
  "$S/job-sim" run t12 -- python3 -c 'import os, subprocess, sys, time
sys.path.insert(0, os.path.join(os.environ["REPO"], "scripts", "lib"))
import satlib
p = subprocess.Popen(["sh", "-c", "sleep 60 & echo $! >\"$0\"; exec sleep 1", sys.argv[1]], start_new_session=True)
time.sleep(0.3)
satlib.register_group(p.pid, "test leftover", os.environ["SATELLITES_JOB_ID"])
p.wait()' "$T/pid12" >"$T/out12" 2>&1
  check "an unproven group of the job: exit 70" is "$?" 70
  check "it says that the groups are not proven gone" has "$T/out12" "not every process group of the job is proven gone"
  check "the member of the unproven group was never signalled" alive "$(cat "$T/pid12")"
  check "the simulator was kept" hasnt "$STUB_STATE/calls" "simctl delete $(sed -n 's/.*created job-sim-t12-[0-9a-f]* (\([0-9A-F-]*\)).*/\1/p' "$T/out12")"
  kill "$(cat "$T/pid12")" 2>/dev/null

  deletes=$(count "$STUB_STATE/calls" 'simctl create')
  "$S/job-sim" run --slim -- true >"$T/out" 2>&1
  check "a forgotten name ('--slim' as the name) is refused (exit 2)" is "$?" 2
  check "and no simulator was created" is "$(count "$STUB_STATE/calls" 'simctl create')" "$deletes"
  "$S/job-sim" run t13 -- "$T/no-such-command" >"$T/out" 2>&1
  check "a command that cannot start: exit 127" is "$?" 127
  check "no traceback" hasnt "$T/out" Traceback
  check "its simulator was deleted" has "$T/out" "deleted job-sim-t13-"
}

# job-sim delete runs the checks of the cleanup report: Shutdown, idle, not in use.
test_job_sim_delete_checks() {
  new_env job_sim_delete_checks
  local D=$HOME/Library/Developer/CoreSimulator/Devices holder
  mksim "$JOB" "job-sim-booted-aaaaaa" Booted
  mkrec "$JOB" "job-sim-booted-aaaaaa"
  mksim "$LEAK" "job-sim-fresh-bbbbbb"
  mkrec "$LEAK" "job-sim-fresh-bbbbbb"
  mksim "$BUSY" "job-sim-open-cccccc"
  mkrec "$BUSY" "job-sim-open-cccccc"
  old "$D/$JOB" "$D/$BUSY"
  "$S/job-sim" delete "$JOB" --apply >"$T/out" 2>&1
  check "a booted recorded simulator is refused (exit 1)" is "$?" 1
  check "  as not Shutdown" has "$T/out" "it is Booted, not Shutdown"
  "$S/job-sim" delete "$LEAK" --apply >"$T/out" 2>&1
  check "a recorded simulator that changed recently is refused (exit 1)" is "$?" 1
  check "  as not idle" has "$T/out" "changed recently (it must be idle 2 days"
  (exec 3<"$D/$BUSY/device.plist"; echo open >"$T/held"; exec sleep 30) &
  holder=$!
  waitfor "$T/held"
  "$S/job-sim" delete "$BUSY" --apply >"$T/out" 2>&1
  check "a recorded simulator with an open file is refused (exit 1)" is "$?" 1
  check "  as in use" has "$T/out" "in use"
  "$S/job-sim" delete "$BUSY" >"$T/out" 2>&1
  check "the dry run runs the same checks" has "$T/out" "refusing .* in use"
  "$S/dev-cleanup" --json --only simulators >"$T/report.json" 2>/dev/null
  check "the report agrees: none of the three is safe to delete" is \
    "$(jget "$T/report.json" "[it[u]['safe_to_delete'] for u in ('$JOB', '$LEAK', '$BUSY')]")" '[false, false, false]'
  kill "$holder" 2>/dev/null
  wait "$holder" 2>/dev/null
  check "job-sim delete never shut down any of them" hasnt "$STUB_STATE/calls" "simctl shutdown"
  check "  nor deleted any" hasnt "$STUB_STATE/calls" "simctl delete"
  "$S/job-sim" delete "$BUSY" --apply >"$T/out" 2>&1
  check "once nothing uses it, it is deleted" has "$STUB_STATE/calls" "simctl delete $BUSY"
  mkrec "$OTHER" "job-sim-gone-dddddd"
  "$S/job-sim" delete "$OTHER" >"$T/out" 2>&1
  check "the dry run for a gone simulator does not claim that the record is removed" has "$T/out" "--apply would remove its record"
  check "  and keeps it" [ -f "$HOME/.cache/satellites/sims/$OTHER" ]
}

# A clone in a folder whose path holds a space: each printed command runs as it is printed.
test_space_in_path() {
  new_env space_in_path
  local C="$T/my clone" dead line
  mkdir -p "$C"
  cp -R "$REPO/bin" "$REPO/scripts" "$REPO/VERSION" "$C/"
  sleep 60 &
  dead=$!
  mksim "$LEAK" "job-sim-left-aaaaaa"
  mkrec "$LEAK" "job-sim-left-aaaaaa" "$dead"
  mksim "$BUSY" "job-sim-boot-bbbbbb" Booted
  mkrec "$BUSY" "job-sim-boot-bbbbbb" "$dead"
  kill "$dead"
  wait "$dead" 2>/dev/null
  old "$HOME/Library/Developer/CoreSimulator"
  "$C/scripts/dev-cleanup" --only simulators >"$T/report" 2>&1
  line=$(sed -n 's/^attention .*job-sim-boot-bbbbbb.*; see: \(.*\))$/\1/p' "$T/report")
  check "cleanup: the printed reap command quotes the path" is "$line" "'$C/bin/satellites' job-sim reap"
  (eval "$line") >"$T/reap" 2>&1
  check "  it runs as printed (exit 0)" is "$?" 0
  check "  and lists the leftover" has "$T/reap" "leftover job-sim-left-aaaaaa"
  line=$(sed -n "s/^  delete it by hand, when it has been idle CLEANUP_SIM_IDLE_DAYS: \(.*$LEAK.*\)/\1/p" "$T/reap")
  check "reap: the printed delete command quotes the path" is "$line" "'$C/bin/satellites' job-sim delete $LEAK --apply"
  (eval "$line") >"$T/out" 2>&1
  check "  it runs as printed (exit 0)" is "$?" 0
  check "  and deletes the leftover through job-sim (stub)" has "$STUB_STATE/calls" "simctl delete $LEAK"
}

# Every shutdown and delete of job-sim comes right after a new read of PROTECTED_SIMS;
# a config that is a symlink to nothing keeps everything.
test_job_sim_protection() {
  new_env job_sim_protect_slim
  config "PROTECTED_SIMS=$PROT\n"
  # simslim that protects the job's simulator while it slims it (as a person could, at that moment).
  printf '#!/bin/sh\necho "simslim $*" >>"$STUB_STATE/calls"\ncase $1 in\n  on) printf "PROTECTED_SIMS=%%s,%%s\\n" "%s" "$2" >"$HOME/.config/satellites/config" ;;\n  status) echo "slim: on" ;;\nesac\nexit 0\n' "$PROT" >"$T/simslim"
  chmod +x "$T/simslim"
  SIMSLIM_BIN=$T/simslim "$S/job-sim" run ps --slim -- sh -c 'echo "$SIM_UDID" >"$0"' "$T/udid" >"$T/out" 2>&1
  check "protected while slimming: a teardown failure (70)" is "$?" 70
  check "  simslim ran" has "$STUB_STATE/calls" "simslim on $(cat "$T/udid")"
  check "  no shutdown after the slimming" hasnt "$STUB_STATE/calls" "simctl shutdown $(cat "$T/udid")"
  check "  no delete at the end" hasnt "$STUB_STATE/calls" "simctl delete $(cat "$T/udid")"

  new_env job_sim_protect_record
  config "PROTECTED_SIMS=$PROT\n"
  # Right after the create: the new simulator becomes protected, and its record cannot be written.
  printf '#!/bin/sh\nprintf "PROTECTED_SIMS=%%s,%%s\\n" "%s" "$1" >"$HOME/.config/satellites/config"\nmkdir -p "$HOME/.cache/satellites" && : >"$HOME/.cache/satellites/sims"\n' "$PROT" >"$T/hook"
  chmod +x "$T/hook"
  STUB_CREATE_HOOK=$T/hook "$S/job-sim" run pr -- true >"$T/out" 2>&1
  check "a record that cannot be written: the run fails" [ "$?" -ne 0 ]
  check "  the simulator, protected by now, is kept" has "$T/out" "is protected now; it is kept"
  check "  no delete" hasnt "$STUB_STATE/calls" "simctl delete"

  new_env job_sim_dangling_config
  mksim "$JOB" "job-sim-old-eeeeee"
  mkrec "$JOB" "job-sim-old-eeeeee"
  old "$HOME/Library/Developer/CoreSimulator"
  mkdir -p "$HOME/.config/satellites"
  ln -s "$T/no-such-config" "$HOME/.config/satellites/config"
  "$S/job-sim" delete "$JOB" --apply >"$T/out" 2>&1
  check "a config that is a symlink to nothing stops job-sim (exit 64)" is "$?" 64
  check "  it says why" has "$T/out" "symlink to something that is not there"
  "$S/simslim-guard" status "$JOB" >"$T/out" 2>&1
  check "  the shell scripts stop too (exit 64)" is "$?" 64
  rm "$HOME/.config/satellites/config"
  rmdir "$HOME/.config/satellites"
  ln -s "$T/no-such-folder" "$HOME/.config/satellites"
  "$S/job-sim" delete "$JOB" --apply >"$T/out" 2>&1
  check "a config folder that is a symlink to nothing: the same (exit 64)" is "$?" 64
  "$S/simslim-guard" status "$JOB" >"$T/out" 2>&1
  check "  for the shell scripts too" is "$?" 64
  check "nothing was deleted" hasnt "$STUB_STATE/calls" "simctl delete"
}

test_gate() {
  new_env gate
  config "PROTECTED_SIMS=$PROT\n"
  mksim "$PROT" "My iPhone"
  "$S/active-work-gate" >"$T/out" 2>&1
  check "nothing runs: CLEAR (the stub simctl, not the real one)" is "$?" 0
  sleep 30 &
  local sl=$!
  ACTIVE_WORK_PROCESSES="sleep" "$S/active-work-gate" >"$T/out" 2>&1
  check "a named process of this user runs: BUSY" is "$?" 10
  kill "$sl"
  wait "$sl" 2>/dev/null
  rm -rf "$HOME/Library/Developer/CoreSimulator/Devices/$PROT"
  echo '{"default": [], "testing": []}' >"$STUB_STATE/devices.json"
  "$S/active-work-gate" >"$T/out" 2>&1
  check "a protected simulator is missing: UNCERTAIN" is "$?" 20
}

# ---------------------------------------------------------------- slots and limits

test_heavy_slot_and_build_lock() {
  new_env heavy_slot
  # The build holds both slots until the test releases it (STUB_HOLD): no timing involved.
  export HEAVY_MIN=1 HEAVY_MAX=1 BUILD_LOCK_SLOTS=1 XCODEBUILD_REAL=$STUBS/xcodebuild-real STUB_HOLD=$T/release-build
  "$S/heavy-slot" -- "$S/xcodebuild-lock" build -scheme App >"$T/bg" 2>&1 &
  local bg=$!
  waitfor "$STUB_STATE/calls" "xcodebuild-real build -scheme App" # the build runs: it holds both slots
  "$S/heavy-slot" --status >"$T/status" 2>&1
  check "--status shows the slot busy, with its holders" has "$T/status" "busy: .*pid"
  HEAVY_WAIT_MAX=0 "$S/heavy-slot" -- true >"$T/out" 2>&1
  check "heavy-slot -- xcodebuild-lock keeps the heavy slot (no fd clash)" is "$?" 75
  BUILD_LOCK_WAIT_MAX=0 "$S/xcodebuild-lock" build >"$T/out2" 2>&1
  check "a second build waits for the build slot, then gives up (75)" is "$?" 75
  check "the second build never ran" is "$(count "$STUB_STATE/calls" "xcodebuild-real build")" 1
  touch "$T/release-build"
  wait "$bg"
  unset STUB_HOLD
  check "the build ran through both locks" has "$STUB_STATE/calls" "xcodebuild-real build -scheme App"
  HEAVY_WAIT_MAX=0 "$S/heavy-slot" -- true >"$T/out" 2>&1
  check "the slot is free after the build" is "$?" 0

  TEST_WORKERS_MAX=2 "$S/xcodebuild-lock" test -scheme App -parallel-testing-worker-count 8 >"$T/out" 2>&1
  check "test runs get at most TEST_WORKERS_MAX workers" has "$STUB_STATE/calls" "test -scheme App -parallel-testing-worker-count 2 -maximum-concurrent-test-simulator-destinations 1"
  local ramgb want
  ramgb=$(($(/usr/sbin/sysctl -n hw.memsize) / 1073741824))
  want=2
  [ "$ramgb" -ge 32 ] || want=1
  : >"$STUB_STATE/calls"
  "$S/xcodebuild-lock" test -scheme App2 >"$T/out" 2>&1
  check "without TEST_WORKERS_MAX the worker cap follows RAM (${ramgb} GB -> $want)" has "$STUB_STATE/calls" "test -scheme App2 -maximum-parallel-testing-workers $want "

  (umask 022 && "$S/heavy-slot" -- sh -c 'umask >"$0"' "$T/umask1")
  check "the command under heavy-slot keeps the caller's umask" is "$(cat "$T/umask1")" 0022
  printf '#!/bin/sh\numask >"$STUB_STATE/umask2"\n' >"$T/umask-real" && chmod +x "$T/umask-real"
  (umask 022 && XCODEBUILD_REAL=$T/umask-real "$S/xcodebuild-lock" build >/dev/null 2>&1)
  check "xcodebuild under the build lock keeps the caller's umask" is "$(cat "$STUB_STATE/umask2")" 0022

  "$S/heavy-slot" -- "$S/capped-run" --time 60 -- sh -c 'echo $$ >"$0"; while [ ! -e "$1" ]; do sleep 0.1; done' \
    "$T/pid3" "$T/release3" >"$T/bg" 2>&1 &
  bg=$!
  waitfor "$T/pid3"
  kill -9 "$bg"
  wait "$bg" 2>/dev/null
  HEAVY_WAIT_MAX=0 "$S/heavy-slot" -- true >"$T/out" 2>&1
  check "a Python wrapper passes the slot to its command (killed wrapper, slot still held)" is "$?" 75
  touch "$T/release3"
  while alive "$(cat "$T/pid3")"; do sleep 0.2; done
  HEAVY_WAIT_MAX=0 "$S/heavy-slot" -- true >"$T/out" 2>&1
  check "the slot frees when the command ends" is "$?" 0

  # Slots above HEAVY_MIN stay closed for HEAVY_GAP seconds after a start.
  HEAVY_MAX=2 HEAVY_GAP=600 "$S/heavy-slot" -- sh -c 'echo $$ >"$0"; while [ ! -e "$1" ]; do sleep 0.1; done' \
    "$T/pid4" "$T/release4" >"$T/bg" 2>&1 &
  bg=$!
  waitfor "$T/pid4"
  HEAVY_MAX=2 HEAVY_GAP=600 HEAVY_WAIT_MAX=0 "$S/heavy-slot" -- true >"$T/out" 2>&1
  check "slot 2 stays closed during the gap after a start (75)" is "$?" 75
  HEAVY_MAX=2 "$S/heavy-slot" --status >"$T/status" 2>&1
  check "--status lists the slot above the floor" has "$T/status" "slot 2 (opens only with room): free"
  check "--status shows the gap" grep -Eq "next start above slot 1: [1-9][0-9]*" "$T/status"
  touch "$T/release4"
  wait "$bg"
  unset HEAVY_MIN HEAVY_MAX BUILD_LOCK_SLOTS XCODEBUILD_REAL
}

test_capped_run() {
  new_env capped_run
  local t0=$SECONDS
  "$S/capped-run" --time 1 -- sleep 30 >"$T/out" 2>&1
  check "time limit: exit 124" is "$?" 124
  check "time limit: no traceback (EPERM on an unreaped child)" hasnt "$T/out" Traceback
  check "time limit: fast" [ $((SECONDS - t0)) -lt 25 ]
  "$S/capped-run" --mem 100M --time 60 -- python3 -c 'import time; b = b"x" * (300 << 20); time.sleep(30)' >"$T/out" 2>&1
  check "memory limit: exit 125" is "$?" 125
  check "memory limit: says why" has "$T/out" "memory limit"
  "$S/capped-run" --mem 150M --time 60 -- sh -c 'i=0; while [ $i -lt 60 ]; do sleep 30 & i=$((i+1)); done
    exec python3 -c "import time; b = b\"x\" * (300 << 20); time.sleep(30)"' >"$T/out" 2>&1
  check "memory limit counts the whole group (60 sleepers + a big process)" is "$?" 125
  "$S/capped-run" -- sh -c 'exit 3' >"$T/out" 2>&1
  check "the command's own exit code" is "$?" 3
  "$S/capped-run" -- sh -c 'sleep 30 & echo $! >"$0"; exit 0' "$T/leftover" >"$T/out" 2>&1
  sleep 0.5
  check "leftovers in the group are stopped" gone "$(cat "$T/leftover")"
  for bad in "--time -5" "--time nan" "--mem 0" "--mem lots" "--grace inf" "--bogus"; do
    # shellcheck disable=SC2086
    "$S/capped-run" $bad -- true >"$T/out" 2>&1
    check "bad option '$bad' exits 2" is "$?" 2
  done
  "$S/capped-run" --help >"$T/out" 2>&1
  check "--help exits 0" is "$?" 0
  check "--help says that apps inside a simulator are not limited" has "$T/out" "no app inside a"

  # The build that test-change starts joins the job: an outer limit counts and stops it.
  mkdir -p "$T/app/bin"
  printf '#!/bin/sh\necho $$ >"%s"\nexec python3 -c "import time; b = b\\"x\\" * (300 << 20); time.sleep(60)"\n' "$T/build.pid" >"$T/app/bin/xcodebuild"
  chmod +x "$T/app/bin/xcodebuild"
  t0=$SECONDS
  (cd "$T/app" && PATH="$T/app/bin:$PATH" "$S/capped-run" --mem 150M --time 60 --grace 2 -- \
    "$S/test-change" --sim "$OTHER" --scheme App --derived-data "$T/dd" >"$T/out" 2>&1)
  check "a 300 MB build under test-change hits the outer 150 MB limit (125)" is "$?" 125
  check "and quickly, not at the 60 s time limit" [ $((SECONDS - t0)) -lt 40 ]
  check "the build is gone" gone "$(cat "$T/build.pid")"

  # Nested: the outer capped-run counts and stops the inner wrapper's group too.
  "$S/capped-run" --mem 150M --time 60 -- "$S/capped-run" --mem 10G --time 60 -- \
    python3 -c 'import os, sys, time; open(sys.argv[1], "w").write(str(os.getpid())); b = b"x" * (300 << 20); time.sleep(30)' \
    "$T/inner.pid" >"$T/out" 2>&1
  check "nested: the outer memory limit counts the inner group (125)" is "$?" 125
  check "nested: the inner group is stopped" gone "$(cat "$T/inner.pid")"

  # TERM to capped-run, with a command that ignores TERM: KILL after the grace.
  "$S/capped-run" --grace 1 -- sh -c 'trap "" TERM; echo $$ >"$0"; exec sleep 60' "$T/pid9" >"$T/out9" 2>&1 &
  local cr=$!
  waitfor "$T/pid9"
  kill -TERM "$cr"
  wait "$cr"
  check "TERM to capped-run: exit 143" is "$?" 143
  check "TERM to capped-run: the command that ignores TERM is gone" gone "$(cat "$T/pid9")"

  # Memory that cannot be read is not 0: 5 failed reads stop the run.
  t0=$SECONDS
  python3 - "$S/capped-run" >"$T/out" 2>&1 <<'EOF'
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("capped_run", sys.argv[1])
mod = importlib.util.module_from_spec(importlib.util.spec_from_loader("capped_run", loader))
loader.exec_module(mod)
def unreadable(_groups, _procs=None):
    raise OSError("test: unreadable")
mod.satlib.groups_footprint_mb = unreadable
sys.exit(mod.main(["--time", "60", "--", "sleep", "30"]))
EOF
  check "unreadable memory 5 times: exit 125" is "$?" 125
  check "unreadable memory: says why" has "$T/out" "could not be read 5 times"
  check "unreadable memory: about 10 s, not the 60 s limit" [ $((SECONDS - t0)) -lt 30 ]
}

# A group id is signalled only while it is proven to be the group that was started.
test_end_groups() {
  new_env end_groups
  # A reaped child: from then on its id may be someone else's, so it is never signalled.
  python3 - "$REPO" "$T/pid-a" >"$T/out-a" 2>&1 <<'EOF'
import os, subprocess, sys, time
sys.path.insert(0, os.path.join(sys.argv[1], "scripts", "lib"))
import satlib
leader = subprocess.Popen(["sh", "-c", 'trap "" TERM; sleep 60 & echo $! >"$0"; exit 0', sys.argv[2]],
                          start_new_session=True)
leader.wait()
print("ended" if satlib.end_groups([leader.pid], 0.5, leader) else "not proven")
EOF
  check "a reaped child's group: not proven" has "$T/out-a" "^not proven"
  check "  it says why" has "$T/out-a" "is no longer proven"
  check "  its member was never signalled" alive "$(cat "$T/pid-a")"
  kill -9 "$(cat "$T/pid-a")" 2>/dev/null

  # A registered group whose record changes between TERM and KILL never gets the KILL.
  python3 - "$REPO" "$T/pid-b" >"$T/out-b" 2>&1 <<'EOF'
import os, signal, subprocess, sys, time
sys.path.insert(0, os.path.join(sys.argv[1], "scripts", "lib"))
import satlib
g = subprocess.Popen(["sh", "-c", 'trap "" TERM; echo $$ >"$0"; exec sleep 60', sys.argv[2]], start_new_session=True)
while not (os.path.exists(sys.argv[2]) and open(sys.argv[2]).read().strip()):
    time.sleep(0.05)
time.sleep(0.2)  # after the exec
satlib.register_group(g.pid, "test", satlib.job_id())
real, sent = os.killpg, []
def spy(pgid, sig):
    real(pgid, sig)
    if sig:
        sent.append(int(sig))
    if sig == signal.SIGTERM and pgid == g.pid:  # someone else's record holds this id now
        with open(os.path.join(satlib.GROUPS_DIR, str(g.pid)), "w") as f:
            f.write("1 2 3 otherjob - someone else\n")
os.killpg = spy
print("ended" if satlib.end_groups([g.pid], 0.5) else "not proven", sent)
EOF
  check "a record that changed: not proven" has "$T/out-b" "^not proven \[15\]$"
  check "  it got TERM, never KILL" alive "$(cat "$T/pid-b")"
  kill -9 "$(cat "$T/pid-b")" 2>/dev/null
}

# The registry of process groups: a report never removes a file there; a wrapper removes only a record
# in Satellites' own format that is proven stale. A registry that cannot be read is unknown, never "none".
test_group_registry() {
  new_env group_registry
  local G=$HOME/.cache/satellites/groups dead mode
  mkdir -p "$G"
  sh -c 'exit 0' &
  dead=$!
  wait "$dead"
  printf 'note to self: pid 4242 hung the build\n' >"$G/4242" # a person's note under a number
  printf '1 2 3 deadjob - capped-run sh\n' >"$G/$dead"         # a record whose group is gone
  mksim "$JOB" "job-sim-old-aaaaaa"
  python3 - "$REPO" "$JOB" <<'EOF'
import os, sys
sys.path.insert(0, os.path.join(sys.argv[1], "scripts", "lib"))
import satlib
satlib.write_sim_record(sys.argv[2], "job-sim-old-aaaaaa", "abc123def4567890")
EOF
  old "$G" "$HOME/Library/Developer/CoreSimulator"
  "$S/dev-cleanup" --json --only simulators >"$T/report.json" 2>/dev/null
  check "cleanup --json looks at the job's groups: none, so its simulator is safe" is "$(jget "$T/report.json" "it['$JOB']['safe_to_delete']")" true
  check "  it removed no file from the registry: not the note" has "$G/4242" "note to self"
  check "  nor the stale record" [ -f "$G/$dead" ]
  MEMGUARD_LOG=$T/memguard.log "$S/memguard" --once >"$T/out" 2>&1
  check "memguard --once (observe mode) exits 0" is "$?" 0
  check "  it removed no file either: not the note" has "$G/4242" "note to self"
  check "  nor the stale record" [ -f "$G/$dead" ]
  "$S/capped-run" -- true >"$T/out" 2>&1
  check "a wrapper (capped-run) exits 0" is "$?" 0
  check "  it removed the stale record, which is in Satellites' format" [ ! -e "$G/$dead" ]
  check "  and left the note, which is not a record" has "$G/4242" "note to self"

  # A groups folder that cannot be listed (300) or whose files cannot be read (600).
  for mode in 300 600; do
    chmod "$mode" "$G"
    "$S/job-sim" delete "$JOB" --apply >"$T/out" 2>&1
    check "groups folder mode $mode: job-sim delete refuses (exit 1)" is "$?" 1
    check "  it says why" has "$T/out" "the process list or the group records cannot be read"
    "$S/dev-cleanup" --json --only simulators >"$T/report.json" 2>/dev/null
    check "  the report agrees: not safe to delete" is "$(jget "$T/report.json" "it['$JOB']['safe_to_delete']")" false
    chmod 700 "$G"
  done
  check "nothing was deleted" hasnt "$STUB_STATE/calls" "simctl delete"
  "$S/job-sim" delete "$JOB" --apply >"$T/out" 2>&1
  check "once the registry can be read, the delete works" has "$STUB_STATE/calls" "simctl delete $JOB"
}

# A registered build is waited for as a whole: what it leaves running stays counted and stoppable.
test_test_change_group() {
  new_env test_change_group
  mkdir -p "$T/app/bin"
  cat >"$T/app/bin/xcodebuild" <<EOF
#!/bin/sh
# A build that exits at once and leaves a 300 MB worker in its process group.
case \$1 in build-for-testing)
  python3 -c 'import os, sys, time; open(sys.argv[1], "w").write(str(os.getpid())); b = b"x" * (300 << 20); time.sleep(60)' "\$WORKER_PID" &
esac
exit 0
EOF
  chmod +x "$T/app/bin/xcodebuild"
  local t0=$SECONDS
  (cd "$T/app" && WORKER_PID=$T/worker1.pid PATH="$T/app/bin:$PATH" "$S/capped-run" --mem 150M --time 60 --grace 2 -- \
    "$S/test-change" --sim "$OTHER" --scheme App --derived-data "$T/dd" >"$T/out" 2>&1)
  check "a build that leaves a 300 MB worker: the outer 150 MB limit still counts it (125)" is "$?" 125
  check "  quickly, not at the 60 s time limit" [ $((SECONDS - t0)) -lt 40 ]
  check "  the worker is gone" gone "$(cat "$T/worker1.pid")"
  check "  no group registration is left" is "$(find "$HOME/.cache/satellites/groups" -type f 2>/dev/null | wc -l | tr -d ' ')" 0
  (cd "$T/app" && WORKER_PID=$T/worker2.pid TEST_CHANGE_BUILD_TIMEOUT=2 PATH="$T/app/bin:$PATH" \
    "$S/test-change" --sim "$OTHER" --scheme App --derived-data "$T/dd" >"$T/out2" 2>&1)
  check "the build's time limit covers what it left running (the build fails)" is "$?" 1
  check "  it says so" has "$T/out2" "build failed"
  check "  the worker is gone" gone "$(cat "$T/worker2.pid")"
  kill "$(cat "$T/worker1.pid")" "$(cat "$T/worker2.pid")" 2>/dev/null
}

memguard_table() { # json -> runs memguard --once in observe mode with the readings from json
  printf '%s' "$1" >"$T/table.json"
  : >"$T/memguard.log"
  MEMGUARD_TEST_TABLE=$T/table.json MEMGUARD_LOG=$T/memguard.log "$S/memguard" --once
}

test_memguard() {
  new_env memguard
  config "PROTECTED_SIMS=$PROT\n"
  # Work that no Satellites wrapper started is observed only: Xcode's own test run,
  # a build in a terminal, an app.
  memguard_table '{"ram_mb": 16384, "level": 1, "compressed_mb": 100, "processes": [
    {"pid": 100, "pgid": 100, "name": "BigDesktopApp", "mb": 7500},
    {"pid": 199, "ppid": 1, "pgid": 199, "name": "Xcode", "mb": 900},
    {"pid": 200, "ppid": 199, "pgid": 199, "name": "xctest", "mb": 6000},
    {"pid": 208, "ppid": 1, "pgid": 208, "name": "Terminal", "mb": 200},
    {"pid": 209, "ppid": 208, "pgid": 209, "name": "xcodebuild", "mb": 300},
    {"pid": 210, "ppid": 209, "pgid": 209, "name": "swift-frontend", "mb": 6500}]}'
  check "observe mode exits 0 after --once" is "$?" 0
  check "Xcode's own xctest: observed only" has "$T/memguard.log" "observed only: xctest (pid 200)"
  check "a build in a terminal: observed only" has "$T/memguard.log" "observed only: swift-frontend (pid 210)"
  check "an app: observed only" has "$T/memguard.log" "observed only: BigDesktopApp"
  check "nothing unregistered would be stopped" hasnt "$T/memguard.log" "WOULD STOP"

  memguard_table '{"ram_mb": 16384, "level": 1, "compressed_mb": 100, "registered": {"300": ["jobA", "capped-run xcodebuild"]},
    "processes": [{"pid": 300, "pgid": 300, "name": "xcodebuild", "mb": 300}, {"pid": 301, "pgid": 300, "name": "xctest", "mb": 6000}]}'
  check "a registered process over the limit: would stop" has "$T/memguard.log" "WOULD STOP (observe mode): xctest (pid 301)"
  check "observe mode stops nothing" hasnt "$T/memguard.log" "STOPPED"

  # Reviewer case: xctest on a protected simulator, even in a registered group.
  memguard_table "{\"ram_mb\": 16384, \"level\": 1, \"compressed_mb\": 0,
    \"registered\": {\"300\": [\"jobA\", \"job-sim t\"], \"310\": [\"jobB\", \"job-sim u\"]},
    \"args\": {\"701\": [\"$HOME/Library/Developer/CoreSimulator/Devices/$PROT/data/var/run/launchd_bootstrap.plist\"]},
    \"processes\": [
    {\"pid\": 701, \"ppid\": 1, \"pgid\": 701, \"name\": \"launchd_sim\", \"mb\": 50},
    {\"pid\": 700, \"ppid\": 701, \"pgid\": 300, \"name\": \"xctest\", \"mb\": 7000},
    {\"pid\": 801, \"ppid\": 1, \"pgid\": 801, \"name\": \"launchd_sim\", \"mb\": 50},
    {\"pid\": 800, \"ppid\": 801, \"pgid\": 310, \"name\": \"MyApp\", \"mb\": 6000}]}"
  check "a process on a protected simulator is never stopped" has "$T/memguard.log" "runs on protected simulator $PROT; left alone: xctest"
  check "a process on a simulator whose UDID cannot be read is never stopped" has "$T/memguard.log" "cannot be read; left alone: MyApp"
  check "neither would be stopped" hasnt "$T/memguard.log" "WOULD STOP"

  # Reviewer case: rule 1 also respects the protected names (a terminal in the group).
  memguard_table '{"ram_mb": 16384, "level": 1, "compressed_mb": 0, "registered": {"400": ["jobC", "capped-run sh"]},
    "processes": [{"pid": 400, "pgid": 400, "name": "Terminal", "mb": 200}, {"pid": 401, "pgid": 400, "name": "xctest", "mb": 6000}]}'
  check "a registered group that holds Terminal is left alone" has "$T/memguard.log" "holds Terminal; left alone: xctest"

  # A registered build whose arguments name a protected simulator (any letter case) is never stopped.
  memguard_table "{\"ram_mb\": 16384, \"level\": 4, \"compressed_mb\": 9000, \"registered\": {\"420\": [\"jobD\", \"capped-run xcodebuild\"]},
    \"args\": {\"420\": [\"xcodebuild\", \"test\", \"-destination\", \"platform=iOS Simulator,id=$(echo "$PROT" | tr 'A-Z' 'a-z')\"]},
    \"processes\": [{\"pid\": 420, \"pgid\": 420, \"name\": \"xcodebuild\", \"mb\": 600}, {\"pid\": 421, \"pgid\": 420, \"name\": \"xctest\", \"mb\": 7000}]}"
  check "a group whose xcodebuild names a protected simulator is left alone (rule 1)" has "$T/memguard.log" "names protected simulator $PROT in its arguments; left alone: xctest"
  check "and under pressure (rule 2)" has "$T/memguard.log" "job jobD.*names protected simulator $PROT.*left alone"
  check "it is never a WOULD STOP" hasnt "$T/memguard.log" "WOULD STOP"

  # A registration that cannot be proven (its leader is gone) is report-only.
  memguard_table '{"ram_mb": 16384, "level": 4, "compressed_mb": 9000,
    "unproven": {"430": ["jobE", "capped-run sh", "its leader is gone, so the group id may belong to someone else"]},
    "processes": [{"pid": 431, "pgid": 430, "name": "python3", "mb": 7000}]}'
  check "an unproven registration over the limit: report only" has "$T/memguard.log" "cannot be proven (its leader is gone.*report only: python3 (pid 431)"
  check "it is never a WOULD STOP" hasnt "$T/memguard.log" "WOULD STOP"

  # MEMGUARD_PROTECT_NAMES adds names; the default names stay protected.
  export MEMGUARD_PROTECT_NAMES=MyTool
  memguard_table '{"ram_mb": 16384, "level": 1, "compressed_mb": 0,
    "registered": {"400": ["jobC", "capped-run sh"], "410": ["jobF", "capped-run t"]},
    "processes": [{"pid": 400, "pgid": 400, "name": "Terminal", "mb": 200}, {"pid": 401, "pgid": 400, "name": "xctest", "mb": 6000},
                  {"pid": 410, "pgid": 410, "name": "MyTool", "mb": 200}, {"pid": 411, "pgid": 410, "name": "xctest", "mb": 6000}]}'
  unset MEMGUARD_PROTECT_NAMES
  check "MEMGUARD_PROTECT_NAMES set: a default name (Terminal) is still protected" has "$T/memguard.log" "holds Terminal; left alone: xctest (pid 401)"
  check "  and the added name is protected too" has "$T/memguard.log" "holds MyTool; left alone: xctest (pid 411)"
  check "  neither would be stopped" hasnt "$T/memguard.log" "WOULD STOP"

  # Arguments that cannot be read might name a protected simulator: the group is left alone.
  memguard_table '{"ram_mb": 16384, "level": 4, "compressed_mb": 9000, "registered": {"440": ["jobG", "capped-run x"]},
    "args": {"441": null},
    "processes": [{"pid": 440, "pgid": 440, "name": "sh", "mb": 10}, {"pid": 441, "pgid": 440, "name": "xctest", "mb": 7000}]}'
  check "unreadable arguments: left alone (rule 1)" has "$T/memguard.log" "the arguments of xctest (pid 441) cannot be read.*left alone: xctest"
  check "  and under pressure (rule 2)" has "$T/memguard.log" "job jobG.*cannot be read.*left alone"
  check "  never a WOULD STOP" hasnt "$T/memguard.log" "WOULD STOP"

  # PROTECTED_SIMS is read again for every check: a protection added while the guard runs counts.
  printf '%s' "{\"ram_mb\": 16384, \"level\": 1, \"compressed_mb\": 0, \"registered\": {\"450\": [\"jobH\", \"capped-run x\"]},
    \"args\": {\"450\": [\"xcodebuild\", \"-destination\", \"id=$OTHER\"]},
    \"processes\": [{\"pid\": 450, \"pgid\": 450, \"name\": \"xcodebuild\", \"mb\": 6000}]}" >"$T/table.json"
  : >"$T/loop.log"
  MEMGUARD_TEST_TABLE=$T/table.json MEMGUARD_LOG=$T/loop.log MEMGUARD_INTERVAL=0.5 "$S/memguard" >/dev/null 2>&1 &
  local mg=$!
  waitfor "$T/loop.log" "WOULD STOP"
  check "before the change: it would stop the group" has "$T/loop.log" "WOULD STOP (observe mode): xcodebuild (pid 450)"
  config "PROTECTED_SIMS=$PROT,$OTHER\n"
  waitfor "$T/loop.log" "names protected simulator $OTHER"
  check "after PROTECTED_SIMS changed, the running guard leaves it alone" has "$T/loop.log" "names protected simulator $OTHER in its arguments; left alone"
  printf 'PROTECTED_SIMS=not-a-udid\n' >"$HOME/.config/satellites/config"
  waitfor "$T/loop.log" "cannot read the protected simulators"
  check "a config that cannot be read: nothing is stopped" has "$T/loop.log" "cannot read the protected simulators (.*); nothing is stopped until they can be read"
  kill "$mg" 2>/dev/null
  wait "$mg" 2>/dev/null
  config "PROTECTED_SIMS=$PROT\n"

  # proc_args reads exactly the arguments: empty ones are kept, the environment never shows.
  SAT_TEST_SECRET=zzz-secret python3 -c 'import time; time.sleep(30)' "" "x" &
  local pa=$!
  sleep 0.5
  python3 -c 'import os, sys; sys.path.insert(0, os.path.join(sys.argv[1], "scripts", "lib")); import satlib
print("|".join(satlib.proc_args(int(sys.argv[2]))))' "$REPO" "$pa" >"$T/args"
  check "proc_args keeps empty arguments" has "$T/args" 'time.sleep(30)||x$'
  check "proc_args never reads the environment" hasnt "$T/args" "zzz-secret"
  kill "$pa" 2>/dev/null
  wait "$pa" 2>/dev/null

  # Pressure: the largest job, with every group of that job.
  memguard_table '{"ram_mb": 16384, "level": 4, "compressed_mb": 9000,
    "registered": {"300": ["jobA", "job-sim x"], "310": ["jobA.b2c3d4", "capped-run node"], "500": ["jobB", "capped-run tmux"]},
    "processes": [
    {"pid": 300, "pgid": 300, "name": "node", "mb": 1000}, {"pid": 301, "pgid": 300, "name": "node", "mb": 1000},
    {"pid": 310, "pgid": 310, "name": "node", "mb": 1500},
    {"pid": 400, "pgid": 400, "name": "Browser", "mb": 5000},
    {"pid": 500, "pgid": 500, "name": "tmux", "mb": 4000}]}'
  check "pressure: every group of the largest job would stop" has "$T/memguard.log" "WOULD STOP (observe mode): job jobA: process group(s) 300, 310"
  check "pressure: an unregistered group is never chosen" hasnt "$T/memguard.log" "Browser"
  check "pressure: a job that holds a protected name is left alone" has "$T/memguard.log" "job jobB.*holds tmux; left alone"

  MEMGUARD_TEST_TABLE=$T/table.json "$S/memguard" --apply --once >"$T/out" 2>&1
  check "test readings never combine with --apply" is "$?" 64
  "$S/memguard" --bogus >"$T/out" 2>&1
  check "an unknown option exits 64 (and does not start the guard)" is "$?" 64
  "$S/memguard" --help >"$T/out" 2>&1
  check "--help prints help and exits 0" is "$?" 0
  MEMGUARD_LIMIT_MB=lots "$S/memguard" --check >"$T/out" 2>&1
  check "--check: a bad setting exits 64" is "$?" 64
  MEMGUARD_LOG=$T/real.log "$S/memguard" --once >"$T/out" 2>&1
  check "one real observe-mode check runs" is "$?" 0
  check "it logs its mode" has "$T/real.log" "observe mode: stops nothing"
}

test_memguard_apply() {
  new_env memguard_apply
  # Two harmless 400 MB Python processes: one started by capped-run (registered in
  # this fake HOME), one not. memguard --apply may stop only the first.
  local prog='import os, sys, time; b = b"x" * (400 << 20); open(sys.argv[1], "w").write(str(os.getpid())); time.sleep(60)'
  "$S/capped-run" --time 60 -- python3 -c "$prog" "$T/reg.pid" >"$T/cr.out" 2>&1 &
  local cr=$!
  python3 -c "$prog" "$T/plain.pid" &
  local plain=$!
  waitfor "$T/reg.pid" && waitfor "$T/plain.pid"
  sleep 1
  MEMGUARD_LIMIT_MB=300 MEMGUARD_COMP_MB=100000000 MEMGUARD_LOG=$T/apply.log "$S/memguard" --apply --once >"$T/out" 2>&1
  check "memguard --apply --once exits 0" is "$?" 0
  wait "$cr"
  check "the registered process was killed (capped-run reports 128 + 9)" is "$?" 137
  check "the registered process is gone" gone "$(cat "$T/reg.pid")"
  check "the log says STOPPED" has "$T/apply.log" "STOPPED: .*(pid $(cat "$T/reg.pid"))"
  check "the unregistered process still runs" alive "$plain"
  MEMGUARD_LIMIT_MB=300 MEMGUARD_COMP_MB=100000000 MEMGUARD_LOG=$T/apply.log "$S/memguard" --apply --once >"$T/out" 2>&1
  check "a second check: the unregistered process is observed only" has "$T/apply.log" "observed only: .*(pid $plain)"
  check "and still runs" alive "$plain"
  kill "$plain" 2>/dev/null
  wait "$plain" 2>/dev/null
}

# ---------------------------------------------------------------- tests of changes

test_test_change_args() {
  new_env test_change
  local a
  for a in "--scheme" "--sim" "--workers" "--scheme X --sim $OTHER --workers 9" "--scheme X --sim $OTHER Foo/bar"; do
    # shellcheck disable=SC2086
    limit 10 "$S/test-change" $a >"$T/out" 2>&1
    check "'test-change $a' exits 2 at once" is "$?" 2
  done
  config "PROTECTED_SIMS=$PROT\n"
  "$S/test-change" --scheme X --sim "$PROT" >"$T/out" 2>&1
  check "a protected simulator is refused" has "$T/out" "protected"
  "$S/test-change" --help >"$T/out" 2>&1
  check "--help prints the whole header" has "$T/out" "satellites cleanup. lists the complete, idle ones"
}

test_test_change_runs() {
  new_env test_change_runs
  mkdir -p "$T/app/bin"
  ln -s "$STUBS/xcodebuild-real" "$T/app/bin/xcodebuild"
  local R=$T/dd/test-change-runs n kind want
  for n in 1 2 3 4; do mkdir -p "$R/run-20200101-000000-$n"; done
  echo complete >"$R/run-20200101-000000-1/.satellites-run"
  echo complete >"$R/run-20200101-000000-2/.satellites-run"
  echo "running 1" >"$R/run-20200101-000000-3/.satellites-run"
  (cd "$T/app" && PATH="$T/app/bin:$PATH" "$S/test-change" --sim "$OTHER" --scheme App \
    --no-build --derived-data "$T/dd" >"$T/out" 2>&1)
  check "a passing run exits 0" is "$?" 0
  check "test-change ran the fast plan (stub xcodebuild)" has "$STUB_STATE/calls" "xcodebuild-real test-without-building -scheme App -testPlan AppFast"
  check "it prints the result summary" has "$T/out" "fast: 3 tests, 3 passed, 0 failed, 0 skipped"
  check "it reports the space of older results" has "$T/out" "older results: 4 run folders, .* MB in $R"
  for n in 1 2 3 4; do
    check "older run $n is never deleted" [ -d "$R/run-20200101-000000-$n" ]
  done
  local mine="" d
  for d in "$R"/run-*; do case $d in *-20200101-*) ;; *) mine=$d ;; esac; done
  check "this run is marked complete at the end" is "$(cat "$mine/.satellites-run" 2>/dev/null)" complete
  # Every result kind, through the result-tool stub: only a run with passed tests and no failure passes.
  for kind in fail:1 skipped:1 none:1 pass:0; do
    want=${kind#*:} kind=${kind%:*}
    (cd "$T/app" && PATH="$T/app/bin:$PATH" STUB_RESULT=$kind "$S/test-change" --sim "$OTHER" --scheme App \
      --no-build --derived-data "$T/dd" >"$T/out-$kind" 2>&1)
    check "result '$kind': exit $want" is "$?" "$want"
  done
  check "a failing test is named" has "$T/out-fail" "FAIL MathTests/testAdd()"
  check "every test skipped is a failure too" has "$T/out-skipped" "2 tests, 0 passed, 0 failed, 2 skipped"
}

fastplan_cfg() { # key json-value -> edit the fixture config in $P
  python3 -c 'import json, sys
c = json.load(open(sys.argv[1])); c[sys.argv[2]] = json.loads(sys.argv[3]); json.dump(c, open(sys.argv[1], "w"))' \
    "$P/fast-test-plan.json" "$1" "$2"
}

test_fast_test_plan() {
  new_env fast_test_plan
  P=$T/proj
  cp -R "$REPO/tests/fixtures/fastplan" "$P"
  "$S/fast-test-plan" --root "$P" --list >"$T/list" 2>&1
  check "--list works on the fixture" is "$?" 0
  check "a helper in extension XCTestCase makes a class hosted" has "$T/list" "ui    SettingsTests  (uses window helper host"
  check "a local name inside that helper is not a helper" has "$T/list" "fast  LayoutMathTests"
  check "a hosted base class makes a class hosted" has "$T/list" "ui    ProfileScreenTests"
  check "'final @MainActor class' is read" has "$T/list" "fast  ModifierFirstTests"
  check "'package class' is read" has "$T/list" "fast  PackageTests"
  check "an external logic base class is read" has "$T/list" "fast  SnapTests"
  check "a Swift Testing suite does not stop the generator" has "$T/list" "fast  MathSuite"
  check "markers in comments and strings are ignored" has "$T/list" "fast  PriceMathTests"
  "$S/fast-test-plan" --root "$P" >"$T/out" 2>&1
  check "writes the fast plan" is "$?" 0
  check "the fast plan carries its marker" has "$P/MyAppFast.xctestplan" "(fast-test-plan)"
  "$S/fast-test-plan" --root "$P" --check >"$T/out" 2>&1
  check "--check passes right after a write" is "$?" 0
  "$S/fast-test-plan" --root "$P" >"$T/out" 2>&1
  check "it rewrites its own plan" is "$?" 0
  check "the fast plan skips the hosted classes" grep -q '"SettingsTests"' "$P/MyAppFast.xctestplan"
  check "the full plan is unchanged" cmp -s "$P/MyApp.xctestplan" "$REPO/tests/fixtures/fastplan/MyApp.xctestplan"

  fastplan_cfg externalTestBases '[]'
  "$S/fast-test-plan" --root "$P" --list >"$T/out" 2>&1
  check "an unknown base class fails closed" has "$T/out" "unknown base class: SnapTests"
  fastplan_cfg externalTestBases '["SnapshotTestCase"]'

  for bad in '"MyApp.xctestplan"' '"myapp.xctestplan"' '"MYAPP.xctestplan"' '"../outside.xctestplan"' '"/tmp/abs.xctestplan"' '"MyAppFast.json"'; do
    fastplan_cfg fastPlan "$bad"
    "$S/fast-test-plan" --root "$P" >"$T/out" 2>&1
    check "fastPlan $bad is refused" is "$?" 2
  done
  check "nothing was written outside the root" [ ! -e "$T/outside.xctestplan" ]
  check "the full plan is still unchanged" cmp -s "$P/MyApp.xctestplan" "$REPO/tests/fixtures/fastplan/MyApp.xctestplan"
  ln -s "$T/elsewhere.xctestplan" "$P/Link.xctestplan"
  fastplan_cfg fastPlan '"Link.xctestplan"'
  "$S/fast-test-plan" --root "$P" >"$T/out" 2>&1
  check "a symlinked fastPlan is refused" is "$?" 2
  check "nothing was written through the symlink" [ ! -e "$T/elsewhere.xctestplan" ]
  cp "$P/MyApp.xctestplan" "$P/HandMade.xctestplan"
  fastplan_cfg fastPlan '"HandMade.xctestplan"'
  "$S/fast-test-plan" --root "$P" >"$T/out" 2>&1
  check "a plan that it did not make is refused" is "$?" 2
  check "and left as it was" cmp -s "$P/HandMade.xctestplan" "$P/MyApp.xctestplan"
  fastplan_cfg fastPlan '"MyAppFast.xctestplan"'

  printf 'null\n' >"$P/Null.xctestplan"
  fastplan_cfg fastPlan '"Null.xctestplan"'
  "$S/fast-test-plan" --root "$P" >"$T/out" 2>&1
  check "an existing plan file that holds JSON null is refused, not taken as missing" is "$?" 2
  check "and left as it was" is "$(cat "$P/Null.xctestplan")" null
  fastplan_cfg fastPlan '"MyAppFast.xctestplan"'

  printf 'import Testing\nimport UIKit\n@Suite(.tags(.fast)) struct TaggedSuite {\n  @Test func shows() { _ = UIWindow() }\n}\n' >"$P/MyAppTests/TaggedSuite.swift"
  "$S/fast-test-plan" --root "$P" --list >"$T/out" 2>&1
  check "nested parentheses in a one-line attribute: the suite is read" has "$T/out" "Swift Testing suite TaggedSuite"
  rm "$P/MyAppTests/TaggedSuite.swift"
  printf 'import Testing\nimport UIKit\n@Suite struct ScreenSuite {\n  @Test func shows() { _ = UIWindow() }\n}\n' >"$P/MyAppTests/ScreenSuite.swift"
  "$S/fast-test-plan" --root "$P" --list >"$T/out" 2>&1
  check "a Swift Testing suite that names a window type is refused" has "$T/out" "Swift Testing suite ScreenSuite"
}

# ---------------------------------------------------------------- cleanup

test_dev_cleanup() {
  new_env dev_cleanup
  local R=$T/roots/shared L=$T/roots/listed U=$T/roots/unmarked X=$HOME/Library/Developer/Xcode/DerivedData
  mkdir -p "$R" "$L" "$U"
  echo "made by satellites setup" >"$R/.satellites-root"
  mkdd "$R/build-a"
  mkdd "$R/spm-a"
  mkdir -p "$R/spm-a/SourcePackages/checkouts/SomePackage/.git"
  mkdir -p "$R/repo/.git" "$R/repo/Sources" "$R/random/stuff" "$R/lower/build/x" "$R/lower/logs" "$R/fresh/Build/Intermediates.noindex"
  echo x >"$R/repo/Sources/main.swift"
  echo x >"$R/random/stuff/f"
  mkdd "$R/MyApp.xcarchive"
  mkdd "$R/holds-archive"
  mkdir -p "$R/holds-archive/Build/Products/Release/MyApp.xcarchive/dSYMs"
  mkdir -p "$R/archive-like/Products"
  /usr/bin/plutil -create xml1 "$R/archive-like/Info.plist"
  /usr/bin/plutil -insert ApplicationProperties -dictionary "$R/archive-like/Info.plist"
  mkdd "$L/listed-a"
  mkdd "$U/unmarked-a"
  mkdd "$X/App-abc"
  old "$R" "$L" "$U" "$X"
  touch "$R/fresh/Build/Intermediates.noindex"

  DERIVED_DATA_ROOT=$R CLEANUP_DERIVED_ROOTS=$L "$S/dev-cleanup" --only derived-data >"$T/out" 2>&1
  check "a report exits 0" is "$?" 0
  check "it says that it deletes nothing" has "$T/out" "report only, nothing is deleted"
  check "a DerivedData folder in a root that setup made gets a would-delete line" has "$T/out" "would-delete .*build-a"
  check "with the exact command to delete it by hand (absolute)" has "$T/out" "by hand: $SAT_BIN cleanup delete $R/build-a --apply$"
  check "a DerivedData folder in a root that you listed gets one too" has "$T/out" "would-delete .*listed-a"
  check "a build folder with Swift package checkouts is only reported" has "$T/out" "^report .*spm-a (holds Swift package checkouts (SourcePackages/checkouts).*a person decides"
  check "a git checkout is never a candidate" has "$T/out" "keep .*repo (holds source code"
  check "a folder without build markers is left alone" has "$T/out" "keep .*random (not Xcode DerivedData"
  check "lower-case build/ and logs/ are not DerivedData" has "$T/out" "keep .*lower (not Xcode DerivedData"
  check "a fresh build folder is kept" has "$T/out" "keep .*fresh (changed recently"
  check "an .xcarchive is never suggested" has "$T/out" "keep .*MyApp.xcarchive (an Xcode archive folder"
  check "a folder that holds an .xcarchive is never suggested" has "$T/out" "keep .*holds-archive (holds an Xcode archive"
  check "an archive's Info.plist is not a DerivedData info.plist" has "$T/out" "keep .*archive-like (not Xcode DerivedData"
  check "Xcode's own DerivedData is only reported" has "$T/out" "report .*App-abc"
  check "the report deleted nothing" [ -d "$R/build-a" ] && check "nor the listed folder" [ -d "$L/listed-a" ]
  DERIVED_DATA_ROOT=$R "$S/dev-cleanup" --apply --only derived-data >"$T/out" 2>&1
  check "--apply is refused (exit 2): 0.1.0 only reports" is "$?" 2
  check "it says that automatic cleanup comes later" has "$T/out" "Automatic cleanup comes in a later version"
  check "--apply deleted nothing" [ -d "$R/build-a" ]
  DERIVED_DATA_ROOT=$U "$S/dev-cleanup" --only derived-data >"$T/out" 2>&1
  check "a root without the setup file is only reported" has "$T/out" "report .*unmarked-a (idle .*never deleted"
  check "nothing there gets a would-delete line" hasnt "$T/out" "^would-delete"
  DERIVED_DATA_ROOT=$HOME "$S/dev-cleanup" --only derived-data >"$T/out" 2>&1
  check "the home folder as a root is refused" has "$T/out" "refused .*your home folder"
  mkdir -p "$HOME/Developer/App-1"
  mkdd "$HOME/Developer/App-1"
  old "$HOME/Developer"
  CLEANUP_DERIVED_ROOTS=$HOME/developer "$S/dev-cleanup" --only derived-data >"$T/out" 2>&1
  check "a broad folder in another letter case is never suggested" hasnt "$T/out" "would-delete .*App-1"
  if [ -d "$HOME/developer" ]; then
    check "it is refused by file identity" has "$T/out" "refused .*developer"
  fi
  CLEANUP_SHARED_DERIVED_IDLE_HOURS=-5 "$S/dev-cleanup" --only derived-data >"$T/out" 2>&1
  check "a negative idle time is refused" is "$?" 64

  # A root's name is literal: "dd [x]" never matches the sibling "dd x".
  mkdir -p "$T/roots/dd [x]" "$T/roots/dd x"
  echo "made by satellites setup" >"$T/roots/dd [x]/.satellites-root"
  mkdd "$T/roots/dd [x]/in-1"
  mkdd "$T/roots/dd x/sibling-1"
  old "$T/roots/dd [x]" "$T/roots/dd x"
  DERIVED_DATA_ROOT="$T/roots/dd [x]" "$S/dev-cleanup" --only derived-data >"$T/out" 2>&1
  check "a root with [ ] in its name: its own folder is suggested, quoted" has "$T/out" "by hand: $SAT_BIN cleanup delete '$T/roots/dd \[x\]/in-1' --apply"
  check "the sibling that the name would match as a pattern is never seen" hasnt "$T/out" "sibling-1"

  # A non-ASCII folder with an open file is in use, also when the caller's locale is C.
  mkdd "$R/Café-1"
  old "$R/Café-1"
  (exec 3<"$R/Café-1/info.plist"; exec sleep 30) &
  local holder=$!
  sleep 0.5
  LC_ALL=C DERIVED_DATA_ROOT=$R "$S/dev-cleanup" --only derived-data >"$T/out" 2>&1
  check "a non-ASCII folder with an open file is in use (LC_ALL=C)" has "$T/out" "keep .*Café-1 (in use)"
  kill "$holder" 2>/dev/null
  wait "$holder" 2>/dev/null

  DERIVED_DATA_ROOT=$R "$S/dev-cleanup" --only derived-data --log "$T/logs/cleanup.log" >"$T/out" 2>&1
  check "--log writes the report to the log" has "$T/logs/cleanup.log" "done; nothing was deleted"
}

test_dev_cleanup_results() {
  new_env dev_cleanup_results
  local R=$T/dd/App-1234/test-change-runs Q=$T/results
  mkdir -p "$R/run-20200101-000000-1/fast.xcresult" "$R/run-20200101-000000-2" "$R/run-20200101-000000-3" "$Q/old.xcresult"
  echo complete >"$R/run-20200101-000000-1/.satellites-run"
  echo "running 9" >"$R/run-20200101-000000-2/.satellites-run"
  /usr/bin/plutil -create xml1 "$Q/old.xcresult/Info.plist"
  old "$T/dd" "$Q"
  DERIVED_DATA_ROOT=$T/dd CLEANUP_RESULT_ROOTS=$Q "$S/dev-cleanup" --only test-results >"$T/out" 2>&1
  check "a report exits 0" is "$?" 0
  check "a complete test-change run gets a would-delete line" has "$T/out" "would-delete .*run-20200101-000000-1"
  check "with the command to delete it by hand" has "$T/out" "by hand: $SAT_BIN cleanup delete $R/run-20200101-000000-1 --apply$"
  check "and is not deleted" [ -d "$R/run-20200101-000000-1" ]
  check "a run that did not finish is kept" has "$T/out" "keep .*run-20200101-000000-2 (a test-change run that did not finish"
  check "a folder without the test-change marker is kept" has "$T/out" "keep .*run-20200101-000000-3 (not marked"
  check "other result bundles are only reported" has "$T/out" "report .*old.xcresult"
  check "and kept" [ -d "$Q/old.xcresult" ]
}

test_dev_cleanup_simulators() {
  new_env dev_cleanup_simulators
  config "PROTECTED_SIMS=$PROT\nJOB_SIM_PREFIX=iPhone\n"
  sleep 60 &
  local owner=$!
  sleep 60 &
  local dead=$!
  mksim "$PROT" "iPhone mine"
  mkrec "$PROT" "iPhone mine"
  mksim "$JOB" "iPhone-done-aaaaaa"
  mkrec "$JOB" "iPhone-done-aaaaaa"
  mksim "$OTHER" "iPhone 17"
  mksim "$NOREC" "iPhone-stray-bbbbbb"
  mksim "$LEAK" "iPhone-leak-cccccc" Booted
  mkrec "$LEAK" "iPhone-leak-cccccc" "$dead"
  mksim "$BUSY" "iPhone-busy-dddddd"
  mkrec "$BUSY" "iPhone-busy-dddddd" "$owner"
  kill "$dead"
  wait "$dead" 2>/dev/null
  old "$HOME/Library/Developer/CoreSimulator"
  "$S/dev-cleanup" --only simulators >"$T/out" 2>&1
  check "a report exits 0" is "$?" 0
  # A Mac that never ran parallel tests: simctl fails for the "testing" set, and there is no folder.
  STUB_TESTING_SET_FAIL=1 "$S/dev-cleanup" --only test-clones >"$T/noclones" 2>&1
  check "no test clones and no testing set: the report still exits 0" is "$?" 0
  check "and it does not stop" hasnt "$T/noclones" "STOPPED"
  mkdir -p "$HOME/Library/Developer/XCTestDevices"
  STUB_TESTING_SET_FAIL=1 "$S/dev-cleanup" --only test-clones >"$T/clonesfail" 2>&1
  check "a clones folder that simctl cannot list still stops the report" has "$T/clonesfail" "STOPPED: simctl list failed"
  rmdir "$HOME/Library/Developer/XCTestDevices"
  check "a recorded, idle, shut-down simulator gets a would-delete line" has "$T/out" "would-delete .*iPhone-done-aaaaaa"
  check "with the job-sim command that checks it again" has "$T/out" "by hand: $SAT_BIN job-sim delete $JOB --apply"
  check "a stock simulator that matches the prefix is never a candidate" hasnt "$T/out" "would-delete .*iPhone 17"
  check "a prefix simulator without a record is only reported" has "$T/out" "report .*iPhone-stray-bbbbbb"
  check "a booted leftover of a killed job is pointed at reap" has "$T/out" "attention .*iPhone-leak-cccccc.*job-sim reap"
  check "a simulator whose job still runs is kept" has "$T/out" "keep .*iPhone-busy-dddddd .*(its job still runs"
  check "a protected simulator is kept, even with a record" has "$T/out" "keep .*iPhone mine.* (protected"
  "$S/dev-cleanup" --apply --only simulators >"$T/out" 2>&1
  check "--apply is refused (exit 2)" is "$?" 2
  check "no simulator was ever deleted" hasnt "$STUB_STATE/calls" "simctl delete"
  check "no simulator was shut down either" hasnt "$STUB_STATE/calls" "simctl shutdown"
  kill "$owner" 2>/dev/null
  wait "$owner" 2>/dev/null
}

jget() { # file python-expression -> the expression as JSON; d: the object in file, it: its items by path_or_udid
  python3 -c 'import json, sys
d = json.load(open(sys.argv[1]))
it = {i["path_or_udid"]: i for i in d["items"]}
print(json.dumps(eval(sys.argv[2])))' "$@"
}

test_dev_cleanup_json() {
  new_env dev_cleanup_json
  config "PROTECTED_SIMS=$PROT,$BUSY\nJOB_SIM_PREFIX=iPhone\n"
  local R=$T/roots/shared X=$HOME/Library/Developer/Xcode/DerivedData cmd=() a line rc
  mkdir -p "$R/repo/.git"
  echo "made by satellites setup" >"$R/.satellites-root"
  mkdd "$R/build-a"
  mkdd "$X/App-abc"
  mksim "$PROT" "iPhone mine"
  mkrec "$PROT" "iPhone mine"
  mksim "$JOB" "iPhone-done-aaaaaa"
  mkrec "$JOB" "iPhone-done-aaaaaa"
  mksim "$NOREC" "iPhone-stray-bbbbbb"
  mkrec "$LEAK" "iPhone-gone-cccccc"
  mkrec "$BUSY" "iPhone-gone-mine-dddddd" # protected, and its simulator is gone
  mksim "$OTHER" "job-sim-old-eeeeee"     # recorded under an earlier JOB_SIM_PREFIX
  mkrec "$OTHER" "job-sim-old-eeeeee"
  old "$T/roots" "$HOME/Library/Developer"
  export DERIVED_DATA_ROOT=$R
  "$S/dev-cleanup" --json --only derived-data,simulators >"$T/out" 2>"$T/err"
  check "--json exits 0" is "$?" 0
  check "stdout is one JSON object, version 1" is "$(jget "$T/out" 'd["version"]')" 1
  check "with free_gb, complete and stopped" is "$(jget "$T/out" '[type(d["free_gb"]).__name__, d["complete"], d["stopped"]]')" '["float", true, null]'
  check "every item has exactly the documented fields" is "$(jget "$T/out" 'sorted({",".join(sorted(i)) for i in d["items"]})')" \
    '["delete_command,kind,last_used,name,path_or_udid,reason,safe_to_delete,size_bytes,why_not"]'
  check "safe_to_delete, a command and no why_not always go together" is \
    "$(jget "$T/out" 'all(i["safe_to_delete"] == (i["delete_command"] is not None) == (i["why_not"] is None) for i in d["items"])')" true
  check "an idle build folder in a Satellites root is safe to delete" is "$(jget "$T/out" "it['$R/build-a']['safe_to_delete']")" true
  check "its command is the one-path delete, with --apply, from the absolute satellites command" \
    is "$(jget "$T/out" "it['$R/build-a']['delete_command']")" "[\"$SAT_BIN\", \"cleanup\", \"delete\", \"$R/build-a\", \"--apply\"]"
  check "with kind, name, a size and an ISO 8601 last use" is \
    "$(jget "$T/out" "[it['$R/build-a'][k] for k in ('kind', 'name')] + [it['$R/build-a']['size_bytes'] > 0, __import__('re').fullmatch(r'\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ', it['$R/build-a']['last_used']) is not None]")" \
    '["derived-data", "build-a", true, true]'
  check "a git checkout is not safe, says why, and has no command" is "$(jget "$T/out" "[it['$R/repo'][k] for k in ('safe_to_delete', 'delete_command')]")" '[false, null]'
  check "  why" has "$T/out" '"why_not": "holds source code'
  check "Xcode's own DerivedData is not safe and has no command" is "$(jget "$T/out" "[it['$X/App-abc'][k] for k in ('safe_to_delete', 'delete_command')]")" '[false, null]'
  check "a protected simulator is not safe, has no command" is "$(jget "$T/out" "[it['$PROT'][k] for k in ('kind', 'safe_to_delete', 'why_not', 'delete_command')]")" \
    '["simulator", false, "protected", null]'
  check "an unrecorded prefix simulator is not safe, has no command" is "$(jget "$T/out" "[it['$NOREC'][k] for k in ('safe_to_delete', 'delete_command')]")" '[false, null]'
  check "  and says that it has no record" is "$(jget "$T/out" "'no job-sim record' in it['$NOREC']['why_not']")" true
  check "a recorded idle simulator gets the job-sim delete command" is "$(jget "$T/out" "it['$JOB']['delete_command']")" \
    "[\"$SAT_BIN\", \"job-sim\", \"delete\", \"$JOB\", \"--apply\"]"
  check "the record of a gone simulator gets the command that removes the record" is \
    "$(jget "$T/out" "[it['$LEAK'][k] for k in ('kind', 'safe_to_delete')]")" '["simulator-record", true]'
  check "the record of a protected simulator that is gone is not safe and has no command" is \
    "$(jget "$T/out" "[it['$BUSY'][k] for k in ('kind', 'safe_to_delete', 'why_not', 'delete_command')]")" \
    '["simulator-record", false, "protected", null]'
  check "a simulator recorded under an earlier JOB_SIM_PREFIX is not safe and has no command" is \
    "$(jget "$T/out" "[it['$OTHER'][k] for k in ('safe_to_delete', 'delete_command')]")" '[false, null]'
  check "  and says why" is "$(jget "$T/out" "'JOB_SIM_PREFIX' in it['$OTHER']['why_not']")" true
  # safe_to_delete means: the command acts. Each safe item's command passes its own dry run; the others refuse.
  while IFS=$'\t' read -r a line; do
    (eval "$line") >"$T/dry" 2>&1
    rc=$?
    if [ "$a" = safe ]; then
      check "the command of a safe item passes its dry run: ${line#*satellites }" is "$rc" 0
    else
      check "the command of an item that is not safe refuses: ${line#*satellites }" [ "$rc" -ne 0 ]
    fi
  done < <(python3 -c 'import json, shlex, sys
for i in json.load(open(sys.argv[1]))["items"]:
    if i["kind"] in ("simulator", "simulator-record"):
        cmd = [sys.argv[2], "job-sim", "delete", i["path_or_udid"]]
    elif i["safe_to_delete"]:
        cmd = i["delete_command"][:-1]
    else:
        continue
    print("safe" if i["safe_to_delete"] else "no", shlex.join(cmd + ["--dry-run"]), sep="\t")' "$T/out" "$SAT_BIN")
  check "nothing on stderr" is "$(cat "$T/err")" ""
  check "--json deleted nothing" [ -d "$R/build-a" ]
  check "  and touched no simulator" hasnt "$STUB_STATE/calls" "simctl delete"
  "$S/dev-cleanup" --only derived-data >"$T/text" 2>&1
  check "the text report stays the default" has "$T/text" "by hand: $SAT_BIN cleanup delete $R/build-a --apply$"
  "$S/dev-cleanup" --json --log "$T/log" >"$T/out" 2>&1
  check "--json with --log is a usage error" is "$?" 2
  mv "$HOME/.Trash" "$T/trash-away"
  "$S/dev-cleanup" --json --only derived-data >"$T/out" 2>/dev/null
  check "without a usable Trash, a build folder is not safe and has no command" is \
    "$(jget "$T/out" "[it['$R/build-a'][k] for k in ('safe_to_delete', 'delete_command')]")" '[false, null]'
  check "  it says why" is "$(jget "$T/out" "'no Trash folder' in it['$R/build-a']['why_not']")" true
  mv "$T/trash-away" "$HOME/.Trash"

  # An agent runs the delete_command of each safe item, as it is, from a clone that is not in PATH.
  mktrash
  "$S/dev-cleanup" --json --only derived-data,simulators >"$T/report.json" 2>/dev/null
  for a in "$R/build-a" "$JOB"; do
    cmd=()
    while IFS= read -r line; do cmd+=("$line"); done < <(python3 -c 'import json, sys
items = {i["path_or_udid"]: i for i in json.load(open(sys.argv[1]))["items"]}
print("\n".join(items[sys.argv[2]]["delete_command"]))' "$T/report.json" "$a")
    "${cmd[@]}" >"$T/run" 2>&1
    rc=$?
    check "the delete_command for ${a##*/} runs without satellites in PATH (exit 0)" is "$rc" 0
  done
  check "it moved the build folder out of its root" [ ! -e "$R/build-a" ]
  check "  into the Trash, whole" test -d "$HOME/.Trash/build-a "*/Build/Intermediates.noindex
  check "it deleted the simulator through job-sim (stub)" has "$STUB_STATE/calls" "simctl delete $JOB"
  check "it touched no other simulator" is "$(grep -c 'simctl delete' "$STUB_STATE/calls")" 1
}

test_dev_cleanup_delete() {
  new_env dev_cleanup_delete
  local R=$T/roots/shared X=$HOME/Library/Developer/Xcode/DerivedData W holder d
  W=$R/App-1/test-change-runs
  mkdir -p "$R/repo/.git" "$W/run-1" "$W/run-2"
  echo "made by satellites setup" >"$R/.satellites-root"
  for d in a b c d fresh open named; do mkdd "$R/build-$d"; done
  mkdd "$X/App-abc"
  echo complete >"$W/run-1/.satellites-run"
  echo "running 9" >"$W/run-2/.satellites-run"
  ln -s "$R/build-b" "$T/link"
  old "$T/roots" "$X"
  export DERIVED_DATA_ROOT=$R
  mktrash

  "$S/dev-cleanup" delete "$R/build-a" >"$T/out" 2>&1
  check "delete without --apply is a dry run (exit 0)" is "$?" 0
  check "  it says that it would move it to the Trash" has "$T/out" "would move $R/build-a to the Trash (.*idle 72h, not in use"
  check "  and moves nothing" [ -d "$R/build-a" ]
  echo "keep me" >"$R/build-a/Build/notes.txt"
  old "$R/build-a"
  "$S/dev-cleanup" delete "$R/build-a" --apply >"$T/out" 2>&1
  check "delete --apply moves a folder that the report lists to the Trash (exit 0)" is "$?" 0
  check "  it left its root" [ ! -e "$R/build-a" ]
  check "  it is in the Trash, under a new name, whole" has "$HOME/.Trash/build-a "*"/Build/notes.txt" "keep me"
  check "  it says where it is" has "$T/out" "moved $R/build-a to the Trash: $HOME/.Trash/build-a "
  check "  and how to put it back" has "$T/out" "^To put it back: if \[ -e "
  eval "$(sed -n 's/^To put it back: //p' "$T/out")"
  check "the printed command puts it back" has "$R/build-a/Build/notes.txt" "keep me"
  check "  and the Trash is empty again" is "$(find "$HOME/.Trash" -mindepth 1 | wc -l | tr -d ' ')" 0
  old "$R/build-a"
  "$S/dev-cleanup" delete "$R/build-a" --apply >"$T/out" 2>&1
  mkdd "$R/build-a" && old "$R/build-a"
  "$S/dev-cleanup" delete "$R/build-a" --apply >"$T/out" 2>&1
  check "a second folder of the same name gets its own name in the Trash" is "$(find "$HOME/.Trash" -mindepth 1 -maxdepth 1 -name 'build-a *' | wc -l | tr -d ' ')" 2
  "$S/dev-cleanup" delete "$W/run-1" --apply >"$T/out" 2>&1
  check "a complete test-change run goes to the Trash too" [ ! -e "$W/run-1" ]

  # The restore command never puts the folder inside one that a build made anew at the old path.
  mkdd "$R/build x" && old "$R/build x"
  "$S/dev-cleanup" delete "$R/build x" --apply >"$T/out" 2>&1
  check "a folder with a space in its name goes to the Trash" [ ! -e "$R/build x" ]
  check "  the output says when the restore command refuses" has "$T/out" "^That command refuses, and moves nothing, while something is at the old path again"
  mkdir -p "$R/build x" && echo new >"$R/build x/new.txt"
  (eval "$(sed -n 's/^To put it back: //p' "$T/out")") >"$T/back" 2>&1
  check "  with the old path made anew, the restore command refuses (exit 1)" is "$?" 1
  check "  it says why" has "$T/back" "build x exists again; move it aside first"
  check "  the new folder holds only what it held" is "$(ls "$R/build x")" new.txt
  check "  the old folder is still in the Trash" test -d "$HOME/.Trash/build x "*/Build
  mv "$R/build x" "$T/build-x-aside"
  (eval "$(sed -n 's/^To put it back: //p' "$T/out")") >"$T/back" 2>&1
  check "  once that is moved aside, it puts the folder back (exit 0)" is "$?" 0
  check "  whole" [ -d "$R/build x/Build/Intermediates.noindex" ]

  # No usable Trash: refused, nothing moved, nothing deleted.
  mv "$HOME/.Trash" "$HOME/Trash-away"
  "$S/dev-cleanup" delete "$R/build-d" --apply >"$T/out" 2>&1
  check "without ~/.Trash: refused (exit 1)" is "$?" 1
  check "  it says why" has "$T/out" "there is no Trash folder"
  check "  the folder is still there" [ -d "$R/build-d/Build" ]
  ln -s "$HOME/Trash-away" "$HOME/.Trash"
  "$S/dev-cleanup" delete "$R/build-d" --apply >"$T/out" 2>&1
  check "a ~/.Trash that is a symlink: refused (exit 1)" is "$?" 1
  check "  the folder is still there" [ -d "$R/build-d/Build" ]
  rm "$HOME/.Trash" && mv "$HOME/Trash-away" "$HOME/.Trash"
  # A Trash on another disk than the item: refused (a fake device number, through the Python helper).
  python3 - "$REPO" "$R/build-d" >"$T/out" 2>&1 <<'EOF'
import os, sys
sys.path.insert(0, os.path.join(sys.argv[1], "scripts", "lib"))
import satlib
real_lstat, item = os.lstat, sys.argv[2]
class Other:
    def __init__(self, st):
        self.st = st
    def __getattr__(self, name):
        return self.st.st_dev + 1 if name == "st_dev" else getattr(self.st, name)
satlib.os.lstat = lambda p, *a, **k: Other(real_lstat(p)) if p == item else real_lstat(p, *a, **k)
try:
    satlib.move_to_trash(item)
    print("moved")
except satlib.TrashError as e:
    print(f"refused: {e}")
EOF
  check "a Trash on another disk: refused" has "$T/out" "refused: it is on another disk than your Trash"
  check "  the folder is still there" [ -d "$R/build-d/Build" ]

  # Only a path that the report lists with a would-delete line, exactly as it prints it.
  for d in "$X/App-abc" "$R/repo" "$R" "$R/App-1" "$W/run-2" "$R/build-b/" "$R/build-b/Build" "$T/link" "$HOME" \
    "roots/shared/build-b" "$R/nothing-here" "$NOREC"; do
    "$S/dev-cleanup" delete "$d" --apply >"$T/out" 2>&1
    check "refuses ${d#"$T"/} (exit 1)" is "$?" 1
    check "  and says so" has "$T/out" "refusing"
  done
  check "Xcode's DerivedData: never deleted" [ -d "$X/App-abc" ]
  check "a git checkout: kept" [ -d "$R/repo/.git" ]
  check "a run that did not finish: kept" [ -d "$W/run-2" ]
  check "the folder behind a symlink and a trailing /: kept" [ -d "$R/build-b" ]
  check "the root: kept" [ -f "$R/.satellites-root" ]

  # The checks run again at delete time: ownership, idle, in use.
  mv "$R/.satellites-root" "$T/mark"
  "$S/dev-cleanup" delete "$R/build-b" --apply >"$T/out" 2>&1
  check "a root that lost its setup file: refused" is "$?" 1
  check "  as not created by setup" has "$T/out" "not created by satellites setup"
  mv "$T/mark" "$R/.satellites-root"
  touch "$R/build-fresh/Build/Intermediates.noindex/f"
  "$S/dev-cleanup" delete "$R/build-fresh" --apply >"$T/out" 2>&1
  check "a folder that changed since the report: refused" is "$?" 1
  check "  as changed recently" has "$T/out" "changed recently"
  (exec 3<"$R/build-open/info.plist"; exec sleep 30) &
  holder=$!
  python3 -c 'import time; time.sleep(30)' "$R/build-named" &
  local named=$!
  sleep 0.5
  "$S/dev-cleanup" delete "$R/build-open" --apply >"$T/out" 2>&1
  check "a folder with an open file: refused" is "$?" 1
  check "  as in use" has "$T/out" "in use"
  "$S/dev-cleanup" delete "$R/build-named" --apply >"$T/out" 2>&1
  check "a folder that another command line names: refused" is "$?" 1
  check "  as in use" has "$T/out" "in use"
  kill "$holder" "$named" 2>/dev/null
  wait "$holder" "$named" 2>/dev/null
  check "every refused folder is still there" test -d "$R/build-fresh" -a -d "$R/build-open" -a -d "$R/build-named"
  bash -c '"$0" delete "$1" --apply; exit $?' "$S/dev-cleanup" "$R/build-c" >"$T/out" 2>&1
  check "its own command line and the shell that started it do not count as in use" is "$?" 0
  check "  the folder left its root" [ ! -e "$R/build-c" ]

  "$S/dev-cleanup" delete >"$T/out" 2>&1
  check "delete without a path is a usage error" is "$?" 2
  "$S/dev-cleanup" delete "$R/build-b" --force >"$T/out" 2>&1
  check "an unknown option is a usage error" is "$?" 2
  check "  and deletes nothing" [ -d "$R/build-b" ]
}

# Only what Satellites owns is safe to delete: no git repository, no package checkouts and no
# symlink out of the item anywhere inside; nothing reached through a symlink.
test_dev_cleanup_ownership() {
  new_env dev_cleanup_ownership
  mktrash
  local R=$T/roots/shared E=$T/elsewhere d
  mkdir -p "$R" "$E/test-change-runs/run-1" "$T/outside"
  echo "made by satellites setup" >"$R/.satellites-root"
  for d in git spm link-out link-in plain; do mkdd "$R/build-$d"; done
  mkdir -p "$R/build-git/SourcePackages/repositories/Pkg-1/.git"
  mkdir -p "$R/build-spm/SourcePackages/checkouts/Pkg/Sources"
  echo "my local edit" >"$R/build-spm/SourcePackages/checkouts/Pkg/Sources/Edit.swift"
  ln -s "$T/outside" "$R/build-link-out/Build/out"
  ln -s Intermediates.noindex "$R/build-link-in/Build/Products"
  mkdir -p "$R/ModuleCache.noindex/.git/objects" "$R/ModuleCache.noindex/Sources"
  echo complete >"$E/test-change-runs/run-1/.satellites-run"
  echo "my notes" >"$E/test-change-runs/run-1/notes.txt"
  ln -s "$E" "$R/App-link"
  old "$T/roots" "$E" "$T/outside"
  export DERIVED_DATA_ROOT=$R
  "$S/dev-cleanup" --json --only derived-data,test-results >"$T/out" 2>"$T/err"
  check "--json exits 0" is "$?" 0
  for d in build-git build-spm build-link-out ModuleCache.noindex; do
    check "$d is not safe to delete and has no command" is "$(jget "$T/out" "[it['$R/$d'][k] for k in ('safe_to_delete', 'delete_command')]")" '[false, null]'
  done
  check "  a git repository deep inside: why" is "$(jget "$T/out" "it['$R/build-git']['why_not']")" \
    '"holds a git repository (SourcePackages/repositories/Pkg-1/.git); a person decides"'
  check "  package checkouts: why" is "$(jget "$T/out" "it['$R/build-spm']['why_not']")" \
    '"holds Swift package checkouts (SourcePackages/checkouts), which can hold local edits; a person decides"'
  check "  a symlink out of the item: why" is "$(jget "$T/out" "it['$R/build-link-out']['why_not']")" \
    '"holds a symlink that resolves outside it (Build/out); a person decides"'
  check "  a folder named like an Xcode cache that holds a git repository: why" has "$T/out" '"why_not": "holds source code (.git'
  check "a symlink that stays inside the item is fine" is "$(jget "$T/out" "it['$R/build-link-in']['safe_to_delete']")" true
  check "a plain build folder is still safe" is "$(jget "$T/out" "it['$R/build-plain']['safe_to_delete']")" true
  check "nothing outside the root is listed through a symlink" is "$(jget "$T/out" "[k for k in it if k.startswith('$E')]")" '[]'
  DERIVED_DATA_ROOT=$R "$S/dev-cleanup" --only derived-data >"$T/text" 2>&1
  check "the text report shows them as report lines" has "$T/text" "^report .*build-spm (holds Swift package checkouts"
  for d in "$R/build-git" "$R/build-spm" "$R/build-link-out" "$R/ModuleCache.noindex" "$E/test-change-runs/run-1" \
    "$R/App-link/test-change-runs/run-1"; do
    "$S/dev-cleanup" delete "$d" --apply >"$T/del" 2>&1
    check "delete refuses ${d#"$T"/} (exit 1)" is "$?" 1
  done
  check "the local edit in the package checkout is still there" has "$R/build-spm/SourcePackages/checkouts/Pkg/Sources/Edit.swift" "my local edit"
  check "the run folder outside the root is still there" has "$E/test-change-runs/run-1/notes.txt" "my notes"
  check "the git repository is still there" [ -d "$R/build-git/SourcePackages/repositories/Pkg-1/.git" ]
  check "nothing went to the Trash" is "$(find "$HOME/.Trash" -mindepth 1 | wc -l | tr -d ' ')" 0
  "$S/dev-cleanup" delete "$R/build-plain" --apply >"$T/del" 2>&1
  check "the plain build folder can still be moved to the Trash" is "$?" 0
}

# ---------------------------------------------------------------- setup

agent() { echo "$HOME/Library/LaunchAgents/local.satellites.$1.plist"; }

test_setup_and_undo() {
  new_env setup
  mksim "$PROT" "My iPhone"
  "$S/setup" --dry-run --build-lock --time-machine --protect "$PROT" >"$T/out" 2>&1
  check "setup --dry-run exits 0" is "$?" 0
  check "setup --dry-run made no config" [ ! -e "$HOME/.config/satellites" ]
  check "setup --dry-run made no LaunchAgents" [ ! -e "$HOME/Library/LaunchAgents" ]
  check "setup --dry-run made no cache folder" [ ! -e "$HOME/.cache/satellites" ]
  check "setup --dry-run touched no shell file" [ ! -e "$HOME/.zshenv" ]
  "$S/setup" --protect "$OTHER" >"$T/out" 2>&1
  check "--protect refuses a simulator that does not exist" is "$?" 64
  "$S/setup" --protect "$(echo "$PROT" | tr 'A-Z' 'a-z')" >"$T/out" 2>&1
  check "setup exits 0" is "$?" 0
  check "the config holds the protected simulator" has "$HOME/.config/satellites/config" "^PROTECTED_SIMS=$PROT$"
  check "the shared build folder carries the setup file" [ -f "$HOME/.derived/.satellites-root" ]
  local f
  check "there is no cleanup LaunchAgent in 0.1.0" [ ! -e "$(agent dev-cleanup)" ]
  for f in memguard load-logger; do
    check "LaunchAgent $f installed" /usr/bin/plutil -lint -s "$(agent $f)"
    check "LaunchAgent $f has no placeholder left" hasnt "$(agent $f)" "__"
    check "LaunchAgent $f gets the config path" has "$(agent $f)" "<string>$HOME/.config/satellites/config</string>"
    check "LaunchAgent $f loaded" has "$STUB_STATE/calls" "launchctl bootstrap gui/$(id -u) $(agent $f)"
    check "LaunchAgent $f is in the manifest" has "$HOME/.config/satellites/setup-manifest" "$(agent $f)"
  done
  check "memguard starts in observe mode" has "$(agent memguard)" "<string>--dry-run</string>"
  "$S/setup" --protect "$PROT" --no-agents >"$T/out" 2>&1
  check "running setup again keeps one PROTECTED_SIMS line" is "$(grep -c '^PROTECTED_SIMS=' "$HOME/.config/satellites/config")" 1

  mkdir -p "$HOME/.local/share/satellites/bin"
  printf '#!/bin/sh\necho mine\n' >"$HOME/.local/share/satellites/bin/xcodebuild"
  "$S/setup" --no-agents --build-lock >"$T/out" 2>&1
  check "setup never overwrites an xcodebuild that it did not make" is "$?" 64
  check "the other xcodebuild is untouched" has "$HOME/.local/share/satellites/bin/xcodebuild" "echo mine"
  rm "$HOME/.local/share/satellites/bin/xcodebuild"
  mkdir -p "$HOME/dotfiles" "$HOME/Library/Developer/Xcode/DerivedData"
  echo "alias ll='ls -l'" >"$HOME/dotfiles/zshrc"
  chmod 600 "$HOME/dotfiles/zshrc"
  ln -s dotfiles/zshrc "$HOME/.zshrc"
  "$S/setup" --build-lock --time-machine >"$T/tm" 2>&1
  check "setup --build-lock exits 0" is "$?" 0
  "$S/setup" --build-lock >"$T/out" 2>&1
  check "the build lock is installed" has "$HOME/.local/share/satellites/bin/xcodebuild" "satellites-build-lock"
  check "the build lock falls back to /usr/bin/xcodebuild without Satellites" has "$HOME/.local/share/satellites/bin/xcodebuild" "exec /usr/bin/xcodebuild"
  check "the PATH block is in ~/.zshenv once (non-interactive agent shells)" is "$(count "$HOME/.zshenv" '>>> satellites build lock >>>')" 1
  check "the PATH block is in ~/.zprofile once (zsh -l, after path_helper)" is "$(count "$HOME/.zprofile" '>>> satellites build lock >>>')" 1
  check "setup prints the line for bash login shells" has "$T/tm" "bash -lc.*export PATH="
  check "the PATH block is in ~/.zshrc once, through its symlink" is "$(count "$HOME/dotfiles/zshrc" '>>> satellites build lock >>>')" 1
  check "the .zshrc in the home folder is still a symlink" [ -L "$HOME/.zshrc" ]
  check "the rc file keeps its mode" is "$(stat -f %Lp "$HOME/dotfiles/zshrc")" 600
  local zpath
  zpath=$(HOME=$HOME zsh -f -c 'source ~/.zshenv; print -r -- $PATH')
  check "a non-interactive zsh finds the build lock first" is "${zpath%%:*}" "$HOME/.local/share/satellites/bin"
  zpath=$(HOME=$HOME zsh -f -c 'source ~/.zshenv; PATH=/usr/bin:/bin:$PATH; source ~/.zshrc; print -r -- $PATH')
  check "the .zshrc puts it first again, once" is "$(printf '%s' "$zpath" | tr ':' '\n' | grep -cxF "$HOME/.local/share/satellites/bin")" 1
  check "Time Machine exclusions were added" has "$STUB_STATE/calls" "tmutil addexclusion $HOME/Library/Developer/Xcode/DerivedData"
  check "a missing folder is skipped, not created" has "$T/tm" "skip .*XCTestDevices does not exist"
  "$S/setup" --status >"$T/status" 2>&1
  check "status exits 0" is "$?" 0
  check "status marks the protected simulator" has "$T/status" "P My iPhone ($PROT)"
  check "status shows memguard's mode" has "$T/status" "agent memguard: installed, loaded, observe"

  "$S/setup" --undo >"$T/out" 2>&1
  check "undo without --apply is a dry run" [ -f "$(agent memguard)" ]
  check "undo never prints a recursive delete" hasnt "$T/out" "rm -r"
  mkdir -p "$HOME/.derived/MyApp-1234"
  "$S/setup" --undo --apply >"$T/out" 2>&1
  check "undo --apply exits 0" is "$?" 0
  check "undo --apply never prints a recursive delete" hasnt "$T/out" "rm -r"
  check "undo removed the LaunchAgents" [ ! -e "$(agent memguard)" ]
  check "undo unloaded them" has "$STUB_STATE/calls" "launchctl bootout gui/$(id -u)/local.satellites.memguard"
  check "undo removed the build lock" [ ! -e "$HOME/.local/share/satellites/bin/xcodebuild" ]
  check "undo removed the PATH block from ~/.zshenv" hasnt "$HOME/.zshenv" "satellites build lock"
  check "undo removed the PATH block from ~/.zshrc" hasnt "$HOME/dotfiles/zshrc" "satellites build lock"
  check "undo kept ~/.zshrc a symlink" [ -L "$HOME/.zshrc" ]
  check "undo kept the rc file's mode" is "$(stat -f %Lp "$HOME/dotfiles/zshrc")" 600
  check "undo kept the rest of the rc file, as it was" is "$(cat "$HOME/dotfiles/zshrc")" "alias ll='ls -l'"
  check "undo removed the Time Machine exclusions" has "$STUB_STATE/calls" "tmutil removeexclusion"
  check "undo removed the shared folder's setup file" [ ! -e "$HOME/.derived/.satellites-root" ]
  check "undo kept the shared build folder that holds build output" [ -d "$HOME/.derived/MyApp-1234" ]
  check "undo removed the empty folders that setup made (rmdir)" [ ! -e "$HOME/Library/LaunchAgents" ]
  check "and the empty log folder that setup made" [ ! -e "$HOME/Library/Logs/satellites" ]
  check "undo kept the folders that it did not make (the test made ~/.local/share/satellites/bin)" [ -d "$HOME/.local/share/satellites/bin" ]
  check "undo kept the config" [ -f "$HOME/.config/satellites/config" ]
  check "the manifest is empty now" [ ! -e "$HOME/.config/satellites/setup-manifest" ]
}

test_setup_folders() {
  # A config file directly in the home folder: undo never touches the home folder.
  new_env setup_config_in_home
  chmod 755 "$HOME"
  SATELLITES_CONFIG=$HOME/satellites.conf "$S/setup" --no-agents >"$T/out" 2>&1
  check "a config in the home folder: setup exits 0" is "$?" 0
  check "setup did not change the home folder's mode" is "$(stat -f %Lp "$HOME")" 755
  printf 'dir\t-\t%s\n' "$HOME" "$(dirname "$HOME")" >>"$HOME/setup-manifest"
  SATELLITES_CONFIG=$HOME/satellites.conf "$S/setup" --undo >"$T/out" 2>&1
  check "undo (dry run) prints no recursive delete" hasnt "$T/out" "rm -r"
  check "undo (dry run) never offers to rmdir the home folder" hasnt "$T/out" "remove the folder $HOME that setup made"
  check "  nor the folder above it" hasnt "$T/out" "remove the folder $(dirname "$HOME") that setup made"
  check "  it says that it keeps them" has "$T/out" "kept .*'$HOME' (in the manifest): your home folder or a folder above it"
  SATELLITES_CONFIG=$HOME/satellites.conf "$S/setup" --undo --apply >"$T/out" 2>&1
  check "a manifest line for the home folder is refused" has "$T/out" "kept .*'$HOME' (in the manifest): your home folder or a folder above it"
  check "the home folder is still there, with the config" [ -f "$HOME/satellites.conf" ]
  check "the folder above it too" [ -d "$(dirname "$HOME")" ]

  # A config in a folder that setup did not make: its mode stays; a symlinked config stays a symlink.
  new_env setup_dotfiles
  mksim "$PROT" "My iPhone"
  mkdir -p "$HOME/dotfiles" "$HOME/.config/satellites"
  chmod 755 "$HOME/dotfiles"
  printf '# mine\n' >"$HOME/dotfiles/satellites.conf"
  chmod 640 "$HOME/dotfiles/satellites.conf"
  SATELLITES_CONFIG=$HOME/dotfiles/satellites.conf "$S/setup" --no-agents >"$T/out" 2>&1
  check "a config folder that setup did not make keeps its mode" is "$(stat -f %Lp "$HOME/dotfiles")" 755
  ln -s ../../dotfiles/satellites.conf "$HOME/.config/satellites/config"
  "$S/setup" --no-agents --protect "$PROT" >"$T/out" 2>&1
  check "--protect with a symlinked config exits 0" is "$?" 0
  check "the config is still a symlink" [ -L "$HOME/.config/satellites/config" ]
  check "the file it points to holds the protection" has "$HOME/dotfiles/satellites.conf" "^PROTECTED_SIMS=$PROT$"
  check "and keeps its mode" is "$(stat -f %Lp "$HOME/dotfiles/satellites.conf")" 640
}

# setup stops only what it installed, never overwrites a backup, and refuses broad Time Machine roots.
test_setup_safety() {
  new_env setup_foreign_label
  echo local.satellites.memguard >"$STUB_STATE/loaded" # loaded by someone else; no plist, no manifest line
  "$S/setup" >"$T/out" 2>&1
  check "a loaded label that setup did not install: that step fails (exit 1)" is "$?" 1
  check "  it says so" has "$T/out" "FAILED .*local.satellites.memguard: a job with this label is loaded already, and setup did not install it"
  check "  it is never booted out" hasnt "$STUB_STATE/calls" "launchctl bootout gui/$(id -u)/local.satellites.memguard"
  check "  no plist is written for it" [ ! -e "$(agent memguard)" ]
  check "  the other agent is installed" has "$STUB_STATE/calls" "launchctl bootstrap gui/$(id -u) $(agent load-logger)"
  check "  a first install boots out nothing" hasnt "$STUB_STATE/calls" "launchctl bootout"
  "$S/setup" --agents load-logger >"$T/out" 2>&1
  check "a re-run boots out the agent that setup installed" has "$STUB_STATE/calls" "launchctl bootout gui/$(id -u)/local.satellites.load-logger"

  # A symlink to nothing at a destination is someone's file too: never replaced.
  new_env setup_dangling_links
  mkdir -p "$HOME/Library/LaunchAgents" "$HOME/.local/share/satellites/bin"
  ln -s "$T/no-such-plist" "$(agent memguard)"
  ln -s "$T/no-such-shim" "$HOME/.local/share/satellites/bin/xcodebuild"
  "$S/setup" --agents memguard >"$T/out" 2>&1
  check "a dangling symlink in a LaunchAgent's place: that step fails (exit 1)" is "$?" 1
  check "  it says so" has "$T/out" "FAILED .*local.satellites.memguard: .* exists and it is a symlink"
  check "  the symlink is left as it was" is "$(readlink "$(agent memguard)")" "$T/no-such-plist"
  check "  nothing was loaded from it" hasnt "$STUB_STATE/calls" "launchctl bootstrap gui/$(id -u) $(agent memguard)"
  "$S/setup" --no-agents --build-lock >"$T/out" 2>&1
  check "a dangling symlink in the build lock's place: setup refuses (exit 64)" is "$?" 64
  check "  the symlink is left as it was" is "$(readlink "$HOME/.local/share/satellites/bin/xcodebuild")" "$T/no-such-shim"
  check "  no PATH block was added" [ ! -e "$HOME/.zshenv" ]

  new_env setup_backups
  mksim "$PROT" "My iPhone"
  mksim "$OTHER" "Other iPhone"
  local C=$HOME/.config/satellites/config
  "$S/setup" --no-agents >"$T/out" 2>&1
  echo "my own backup" >"$C.bak"
  "$S/setup" --no-agents --protect "$PROT" >"$T/out" 2>&1
  check "--protect exits 0" is "$?" 0
  check "--protect never overwrites an existing config.bak" is "$(cat "$C.bak")" "my own backup"
  check "  the copy of the old config gets a new name" [ -f "$C.bak.2" ]
  check "  it is the config before the change" hasnt "$C.bak.2" "^PROTECTED_SIMS="
  check "  and it says which" has "$T/out" "a copy of the old config: $C.bak.2"
  cp "$C.bak.2" "$T/bak2"
  "$S/setup" --no-agents --protect "$OTHER" >"$T/out" 2>&1
  check "a second --protect keeps the first copy" cmp -s "$C.bak.2" "$T/bak2"
  check "  and makes a third one" has "$C.bak.3" "^PROTECTED_SIMS=$PROT$"
  "$S/setup" --no-agents --build-lock >"$T/out" 2>&1
  echo "my zshenv backup" >"$HOME/.zshenv.satellites-bak"
  echo "my notes" >"$HOME/.derived/.satellites-root"
  "$S/setup" --undo --apply >"$T/out" 2>&1
  check "undo never overwrites an existing .satellites-bak" is "$(cat "$HOME/.zshenv.satellites-bak")" "my zshenv backup"
  check "  its copy of the old file gets a new name" has "$HOME/.zshenv.satellites-bak.2" "satellites build lock"
  check "undo keeps a .satellites-root that no longer holds Satellites' text" is "$(cat "$HOME/.derived/.satellites-root")" "my notes"
  check "  and says so" has "$T/out" "kept $HOME/.derived/.satellites-root: it no longer holds the text that Satellites wrote"

  # --time-machine refuses the roots that cleanup refuses.
  local root
  new_env setup_tm_broad
  mkdir -p "$HOME/Developer" "$T/checkout/.git" "$T/work/MyApp/.git"
  for root in "$HOME" "$HOME/Developer" "$T" / "$T/checkout" "$T/work"; do
    DERIVED_DATA_ROOT=$root "$S/setup" --no-agents --time-machine >"$T/out" 2>&1
    check "--time-machine with DERIVED_DATA_ROOT=${root#"$T"}: that step fails (exit 1)" is "$?" 1
    check "  it is never excluded" hasnt "$STUB_STATE/calls" "^tmutil addexclusion $root\$"
    check "  it says why" has "$T/out" "FAILED  Time Machine: $root is not excluded"
  done
  check "the last one: a folder that holds git checkouts" has "$T/out" "it holds git checkouts"
}

# --protect-existing leaves out simulators whose runtime is gone: the gate could never find them.
test_setup_protect_unavailable() {
  new_env setup_protect_unavailable
  mksim "$PROT" "My iPhone"
  mksim "$OTHER" "Old iPhone" Shutdown unavailable
  "$S/setup" --protect-existing --apply >"$T/out" 2>&1
  check "--protect-existing --apply exits 0" is "$?" 0
  check "it protects only the available simulator" has "$HOME/.config/satellites/config" "^PROTECTED_SIMS=$PROT$"
  check "it says why it leaves the other out" has "$T/out" "$OTHER  Old iPhone.*its runtime is not available, so not protected"
  "$S/active-work-gate" >"$T/gate" 2>&1
  check "the active-work gate still clears" is "$?" 0
  config "PROTECTED_SIMS=$PROT,$OTHER\n"
  "$S/active-work-gate" >"$T/gate" 2>&1
  check "(a protected unavailable simulator would keep the gate UNCERTAIN)" is "$?" 20
}

# A log rotation never replaces a file that Satellites did not make.
test_log_rotation() {
  new_env log_rotation
  local L=$T/logs/cleanup.log
  pad() { dd if=/dev/zero bs=1000000 count=6 2>/dev/null | tr '\0' x >>"$1"; }
  "$S/dev-cleanup" --only derived-data --log "$L" >/dev/null 2>&1
  check "dev-cleanup made the log, with the Satellites first line" is "$(head -1 "$L")" "# Satellites log file. Satellites may move it to <name>.1 when it is large."
  pad "$L"
  echo "my own file" >"$L.1"
  "$S/dev-cleanup" --only derived-data --log "$L" >/dev/null 2>&1
  check "a big log is never moved over a .1 that Satellites did not make" is "$(cat "$L.1")" "my own file"
  check "  the log just grows" has "$L" "done; nothing was deleted"
  mv "$L.1" "$T/mine.1"
  "$S/dev-cleanup" --only derived-data --log "$L" >/dev/null 2>&1
  check "without that file, its own big log moves to .1" is "$(head -1 "$L.1")" "# Satellites log file. Satellites may move it to <name>.1 when it is large."
  check "  and a new log starts" [ "$(wc -c <"$L")" -lt 100000 ]
  echo "my own log" >"$T/logs/mine.log"
  pad "$T/logs/mine.log"
  "$S/dev-cleanup" --only derived-data --log "$T/logs/mine.log" >/dev/null 2>&1
  check "a big log that Satellites did not make is never moved" [ ! -e "$T/logs/mine.log.1" ]
  check "  it keeps its first line" is "$(head -1 "$T/logs/mine.log")" "my own log"
  local M=$T/logs/memguard.log
  MEMGUARD_LOG=$M "$S/memguard" --once >/dev/null 2>&1
  pad "$M"
  echo "my own file" >"$M.1"
  MEMGUARD_LOG=$M "$S/memguard" --once >/dev/null 2>&1
  check "memguard: the same rule" is "$(cat "$M.1")" "my own file"
  local G=$T/logs/load.log
  LOAD_LOG_THRESHOLD=0 LOAD_LOG_FILE=$G "$S/load-logger" >/dev/null 2>&1
  if [ -f "$G" ]; then
    pad "$G"
    echo "my own file" >"$G.1"
    LOAD_LOG_THRESHOLD=0 LOAD_LOG_FILE=$G "$S/load-logger" >/dev/null 2>&1
    check "load-logger: the same rule" is "$(cat "$G.1")" "my own file"
    check "  its log starts with the Satellites first line" is "$(head -1 "$G")" "# Satellites log file. Satellites may move it to <name>.1 when it is large."
  else
    skip "load-logger wrote nothing (the readings were not available)"
  fi
}

test_setup_protect_existing() {
  new_env setup_protect_existing
  mksim "$PROT" "My iPhone"
  mksim "$OTHER" "Other iPhone"
  mksim "$JOB" "job-sim-x-aaaaaa"
  mkrec "$JOB" "job-sim-x-aaaaaa"
  "$S/setup" --protect-existing >"$T/out" 2>&1
  check "--protect-existing without --apply exits 0" is "$?" 0
  check "it shows each simulator that it would protect" has "$T/out" "+  $PROT  My iPhone"
  check "the other one too" has "$T/out" "+  $OTHER  Other iPhone"
  check "a simulator that job-sim made is not protected" has "$T/out" "$JOB  job-sim-x-aaaaaa.*made by job-sim"
  check "without --apply it changes nothing" [ ! -e "$HOME/.config/satellites/config" ]
  "$S/setup" --protect-existing --apply >"$T/out" 2>&1
  check "--protect-existing --apply exits 0" is "$?" 0
  check "the config protects every existing simulator, comma-separated" has "$HOME/.config/satellites/config" "^PROTECTED_SIMS=$PROT,$OTHER$"
  "$S/setup" --protect-existing >"$T/out" 2>&1
  check "a second look shows them protected" has "$T/out" "P  $OTHER  Other iPhone"
  "$S/setup" --protect-existing --bogus >"$T/out" 2>&1
  check "an unknown option exits 64" is "$?" 64
}

test_setup_modes() {
  new_env setup_modes
  mksim "$PROT" "My iPhone"
  mksim "$OTHER" "Other iPhone"
  "$S/setup" --protect "$PROT" >"$T/out" 2>&1
  "$S/setup" --apply-memguard >"$T/out" 2>&1
  check "--apply-memguard: memguard acts" has "$(agent memguard)" "<string>--apply</string>"
  check "the mode change is printed" has "$T/out" "change  memguard: observe mode.* -> acts"
  "$S/setup" --apply-cleanup >"$T/out" 2>&1
  check "--apply-cleanup is gone (exit 64)" is "$?" 64
  check "it says that automatic cleanup comes later" has "$T/out" "Automatic cleanup comes in a later version"
  check "memguard still acts" has "$(agent memguard)" "<string>--apply</string>"
  "$S/setup" >"$T/out" 2>&1
  check "a plain re-run (after brew upgrade) keeps memguard acting" has "$(agent memguard)" "<string>--apply</string>"
  check "a plain re-run changes no mode" hasnt "$T/out" "^change"
  "$S/setup" --observe-memguard >"$T/out" 2>&1
  check "--observe-memguard switches it back, and says so" has "$T/out" "change  memguard: acts.* -> observe mode"
  check "memguard observes again" has "$(agent memguard)" "<string>--dry-run</string>"
  PROTECTED_SIMS=$OTHER "$S/setup" --apply-memguard >"$T/out" 2>&1
  check "acting mode with a protection only in the environment: refused (exit 1)" is "$?" 1
  check "it says why" has "$T/out" "FAILED .*$OTHER is protected in your environment"
  check "memguard still observes" has "$(agent memguard)" "<string>--dry-run</string>"
  "$S/setup" --no-agents >"$T/out" 2>&1
  check "--no-agents leaves the agents alone" hasnt "$T/out" "LaunchAgent"
  rm "$(agent load-logger)"
  sed -i '' '/load-logger/d' "$HOME/.config/satellites/setup-manifest"
  "$S/setup" >"$T/out" 2>&1
  check "a plain re-run reloads only the agents that setup installed" hasnt "$T/out" "load-logger"
  check "and keeps their modes" has "$(agent memguard)" "<string>--dry-run</string>"

  # The hourly cleanup agent of an earlier version is removed (only if setup made it and it is unchanged).
  sed -e "s#__SCRIPTS__#$S#g" -e "s#__HOME__#$HOME#g" -e "s#__MODE__#apply#g" "$S/launchd/local.satellites.load-logger.plist" |
    sed 's/load-logger/dev-cleanup/g' >"$(agent dev-cleanup)"
  printf 'agent\t%s\t%s\n' "$(shasum -a 256 "$(agent dev-cleanup)" | cut -d' ' -f1)" "$(agent dev-cleanup)" >>"$HOME/.config/satellites/setup-manifest"
  "$S/setup" >"$T/out" 2>&1
  check "setup removes the old dev-cleanup LaunchAgent" [ ! -e "$(agent dev-cleanup)" ]
  check "and says so" has "$T/out" "remove the dev-cleanup LaunchAgent of an earlier version"
  check "and unloads it" has "$STUB_STATE/calls" "launchctl bootout gui/$(id -u)/local.satellites.dev-cleanup"

  new_env setup_foreign
  mkdir -p "$HOME/Library/LaunchAgents"
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>Label</key><string>mine</string></dict></plist>\n' >"$(agent load-logger)"
  cp "$(agent load-logger)" "$T/foreign.plist"
  "$S/setup" >"$T/out" 2>&1
  check "a LaunchAgent file that setup did not make: FAILED, exit 1" is "$?" 1
  check "it is left as it was" cmp -s "$(agent load-logger)" "$T/foreign.plist"
  "$S/setup" --undo --apply >"$T/out" 2>&1
  check "undo leaves it too" cmp -s "$(agent load-logger)" "$T/foreign.plist"
  check "undo removed the agents that setup made" [ ! -e "$(agent memguard)" ]
  check "undo kept the LaunchAgents folder that setup did not make" [ -d "$HOME/Library/LaunchAgents" ]
}

test_setup_shells() {
  new_env setup_bash
  SHELL=/bin/bash "$S/setup" --no-agents --build-lock >"$T/out" 2>&1
  check "bash user: setup exits 0" is "$?" 0
  check "bash user: no ~/.zshenv is written" [ ! -e "$HOME/.zshenv" ]
  check "bash user: no ~/.zshrc is written" [ ! -e "$HOME/.zshrc" ]
  check "bash user: setup prints the line to add" has "$T/out" "export PATH=\"$HOME/.local/share/satellites/bin:"

  new_env setup_broken_block
  "$S/setup" --no-agents --build-lock >"$T/out" 2>&1
  sed -i '' '/<<< satellites build lock <<</d' "$HOME/.zshenv"
  cp "$HOME/.zshenv" "$T/zshenv.before"
  "$S/setup" --undo --apply >"$T/out" 2>&1
  check "undo with a missing end marker: exit 1" is "$?" 1
  check "the file is left as it was" cmp -s "$HOME/.zshenv" "$T/zshenv.before"

  new_env setup_tilde
  config "DERIVED_DATA_ROOT=~/builds\n"
  "$S/setup" --no-agents >"$T/out" 2>&1
  check "a leading ~/ in DERIVED_DATA_ROOT: the folder is in the home folder" [ -f "$HOME/builds/.satellites-root" ]
  check "no literal '~' folder" [ ! -e "$T/~" ]
}

# ---------------------------------------------------------------- the rest

test_dispatcher() {
  new_env dispatcher
  "$REPO/bin/satellites" --version >"$T/out" 2>&1
  check "--version" has "$T/out" "satellites $(cat "$REPO/VERSION")"
  "$REPO/bin/satellites" nonsense >"$T/out" 2>&1
  check "an unknown command exits 64" is "$?" 64
  "$REPO/bin/satellites" ../../bin/ls >"$T/out" 2>&1
  check "a path is not a command" is "$?" 64
  ln -s "$REPO/bin/satellites" "$T/satellites"
  "$T/satellites" capped-run --time 5 -- sh -c 'exit 7' >"$T/out" 2>&1
  check "a symlinked dispatcher finds the scripts and passes the exit code" is "$?" 7
  "$REPO/bin/satellites" help >"$T/out" 2>&1
  check "help lists the commands" has "$T/out" "satellites setup"
  "$REPO/bin/satellites" capped-run --time 5 -- sh -c 'command -v satellites' >"$T/out" 2>&1
  check "a command inside finds satellites in a clone that is not in PATH" is "$(cat "$T/out")" "$REPO/bin/satellites"
  BUILD_LOCK=0 XCODEBUILD_REAL=$STUBS/xcodebuild-real "$REPO/bin/satellites" xcodebuild-lock -version >"$T/out" 2>&1
  check "the dispatcher runs xcodebuild-lock" has "$STUB_STATE/calls" "xcodebuild-real -version"
  "$S/setup" --help >"$T/out" 2>&1
  check "setup --help prints the header, not code" hasnt "$T/out" "sat_here"
}

test_health_and_logger() {
  new_env health
  "$S/health-check" -q >"$T/out" 2>&1
  local rc=$?
  check "health-check gives a verdict" has "$T/out" "^verdict: "
  check "health-check exit code is 0-4" [ "$rc" -le 4 ]
  HEALTH_STOP_LOAD=high "$S/health-check" -q >"$T/out" 2>&1
  check "a bad HEALTH_* setting exits 64" is "$?" 64
  HEALTH_STOP_FREE_GB=0 HEALTH_LOW_FREE_GB=99999999 HEALTH_WAIT_LOAD=99999 HEALTH_STOP_LOAD=99999 \
    "$S/health-check" -q >"$T/out" 2>&1
  rc=$?
  check "low disk is not a reason to wait" has "$T/out" "waiting does not free it"
  check "low disk alone is LOW-DISK (4), unless memory says more" grep -Eq "verdict: (LOW-DISK|WAIT|STOP)" "$T/out"
  [ "$rc" -ne 4 ] || check "LOW-DISK exits 4" has "$T/out" "verdict: LOW-DISK"
  LOAD_LOG_THRESHOLD=0 LOAD_LOG_FILE=$T/load.log "$S/load-logger"
  check "load-logger exits 0" is "$?" 0
  if [ -f "$T/load.log" ]; then
    check "load-logger writes names, not paths" hasnt "$T/load.log" "$REPO"
  else
    skip "load-logger wrote nothing (the readings were not available)"
  fi
}

test_doc_links() {
  current=doc_links
  local out=$TMP_ROOT/links.txt
  (cd "$REPO" && python3 - <<'EOF') >"$out"
import os, re, subprocess
files = subprocess.run(["git", "ls-files", "-co", "--exclude-standard", "*.md"], capture_output=True, text=True).stdout.split()
for f in files:
    if f.startswith("tests/") or not os.path.isfile(f):
        continue
    for target in re.findall(r"\]\(([^)\s]+)\)", open(f, encoding="utf-8").read()):
        if re.match(r"^(https?:|mailto:|#)", target):
            continue
        path = os.path.normpath(os.path.join(os.path.dirname(f), target.split("#")[0]))
        if not os.path.exists(path):
            print(f"{f}: broken link {target}")
EOF
  check "every local link in the pages resolves" is "$(wc -l <"$out" | tr -d ' ')" 0
  [ -s "$out" ] && sed 's/^/   /' "$out"
}

# SETUP.md step 1: the tool check must not fail when only optional tools are missing
# (the playbook tells the agent to stop on a failed command).
test_setup_md_tool_check() {
  new_env setup_md_tool_check
  local line t
  line=$(sed -n '/^## Step 1/,/^## Step 2/p' "$REPO/SETUP.md" | grep -F 'git brew satellites simslim')
  check "SETUP.md step 1 has one tool check line" is "$(printf '%s\n' "$line" | grep -c .)" 1
  mkdir -p "$T/bin"
  ln -s /usr/bin/true "$T/bin/git"
  env -i HOME="$HOME" PATH="$T/bin:/usr/bin:/bin" /bin/zsh -f -c "$line" >"$T/out" 2>&1
  check "with only git there, the tool check passes (exit 0) in stock zsh" is "$?" 0
  check "  it prints git's path" has "$T/out" "^$T/bin/git$"
  for t in brew satellites simslim; do
    check "  it says that $t is not found" has "$T/out" "^$t: not found$"
  done
}

# The privacy scan of every tracked file (what a release ships, tests included)
# and of the whole history that a push publishes (git log -p HEAD, with author
# and committer). It runs in the current folder, a git checkout, and prints one
# line per finding: where it is and which rule it broke, never the text.
# Rules: home paths, email addresses (noreply and example.com are fine), UDIDs
# (the synthetic fixture UDIDs of this file, 8 letters A-F then
# -0000-4000-8000-0000000000NN, and the made-up id in the fixture test plan are
# fine), host names, IPv4 addresses, and the owner's account name anywhere but
# in the public GitHub and tap names (the name is read from the formula's
# homepage). This file holds no list of private words. With
# SATELLITES_PRIVATE_WORDS set to an untracked file (one regular expression per
# line, any letter case; blank lines and "#" lines are skipped), each of those
# words is a finding too, also when it is split into string literals ("ab" "cd",
# "ab" + "cd"). Without that variable the rule is skipped.
privacy_scanner() {
  python3 - <<'EOF'
import os, re, subprocess
def git(*args):
    r = subprocess.run(["git", *args], capture_output=True, text=True, errors="replace")
    return r.stdout if r.returncode == 0 else ""
FIXTURE = "tests/fixtures/fastplan/MyApp.xctestplan"
def udid_ok(m, path):
    return bool(re.fullmatch(r"([A-F])\1{7}-0000-4000-8000-0{10}[0-9]{2}", m)) or \
        (path == FIXTURE and m == "-".join(d * n for d, n in (("1", 8), ("2", 4), ("3", 4), ("4", 4), ("5", 12))))
RULES = [
    ("home path", re.compile(r"/Users/[A-Za-z]"), lambda m, p: False),
    ("email address", re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[a-z]{2,}"),
     lambda m, p: "noreply" in m or "@example." in m),
    ("UDID", re.compile(r"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"), udid_ok),
    ("host name", re.compile(r"\b[A-Za-z0-9-]+\.(?:local|ts\.net)\b"), lambda m, p: False),
    ("IPv4 address", re.compile(r"\b(?:[0-9]{1,3}\.){3}[0-9]{1,3}\b"), lambda m, p: m in ("127.0.0.1", "0.0.0.0")),
]
IDENTITY = None
try:
    home = re.search(r'homepage "https://github\.com/([A-Za-z0-9-]+)/',
                     open("packaging/homebrew/Formula/satellites.rb", encoding="utf-8").read())
except OSError:
    home = None
if home:
    owner = re.escape(home.group(1))
    RULES.append(("account name", re.compile(r"(?:\S{0,12})" + owner + r"(?:\S{0,14})", re.I),
                  lambda m, p: bool(re.search(r"github\.com/" + owner + r"(?:[/>)`]|$|\.)|" + owner +
                                              r"/(?:tap|homebrew-tap)\b", m))))
    # A commit identity may be any name with the owner's GitHub noreply address, or GitHub's own
    # committer identity on merges made through GitHub ("GitHub <noreply@github.com>"); nothing else.
    IDENTITY = re.compile(r"^(?:(?:(?:Author|Commit): +|\s*Co-authored-by: +)[^<>]+ <(?:[0-9]+\+)?" + owner + r"@users\.noreply\.github\.com>"
                          r"|Commit: +GitHub <noreply@github\.com>)$")
PRIVATE = []
words = os.environ.get("SATELLITES_PRIVATE_WORDS", "")
if words:
    if subprocess.run(["git", "ls-files", "--error-unmatch", "--", words], capture_output=True).returncode == 0:
        print("SATELLITES_PRIVATE_WORDS: the deny list is a tracked file; keep it out of the repository")
    try:
        lines = open(words, encoding="utf-8").read().splitlines()
    except (OSError, ValueError):
        lines = None
        print("SATELLITES_PRIVATE_WORDS: the deny list cannot be read")
    for n, w in enumerate(lines or [], 1):
        w = w.strip()
        if w and not w.startswith("#"):
            try:
                PRIVATE.append(re.compile(w, re.I))
            except re.error:
                print(f"SATELLITES_PRIVATE_WORDS line {n}: not a valid pattern")
SPLIT = re.compile(r"""["']\s*\+?\s*["']""")  # the seam between two string literals
def scan(path, line, where):
    if IDENTITY is not None and IDENTITY.match(line):
        return
    for rule, rx, ok in RULES:
        if any(not ok(m.group(0), path) for m in rx.finditer(line)):
            print(f"{where}: {rule}")
    joined = SPLIT.sub("", line)
    if any(rx.search(line) for rx in PRIVATE):
        print(f"{where}: private word")
    elif any(rx.search(joined) for rx in PRIVATE):
        print(f"{where}: private word (split)")
for f in filter(None, git("ls-files", "-z").split("\0")):
    try:
        text = open(f, encoding="utf-8", errors="replace").read()
    except (OSError, IsADirectoryError):
        continue
    for n, line in enumerate(text.splitlines(), 1):
        scan(f, line, f"{f}:{n}")
commit, path = "?", "(commit header)"
for n, line in enumerate(git("log", "-p", "--format=fuller", "HEAD").splitlines(), 1):
    if line.startswith("commit "):
        commit, path = line.split()[1][:10], "(commit header)"
    elif line.startswith("+++ b/") or line.startswith("--- a/"):
        path = line[6:]
    scan(path, line, f"git log -p HEAD line {n} (commit {commit}, {path})")
EOF
}

test_privacy_scan() {
  current=privacy_scan
  local out=$TMP_ROOT/privacy.txt
  mkdir -p "$TMP_ROOT"
  (cd "$REPO" && SATELLITES_PRIVATE_WORDS=$PRIVATE_WORDS privacy_scanner) >"$out"
  check "no home paths, email addresses, UDIDs, host names, IP addresses, stray account names (or private words) in tracked files or history" \
    is "$(wc -l <"$out" | tr -d ' ')" 0
  [ -s "$out" ] && sed 's/^/   /' "$out"
  [ -n "$PRIVATE_WORDS" ] || echo "note: SATELLITES_PRIVATE_WORDS is not set; the private-word rule was skipped"
}

# The private-word rule, on a fixture repository: found in any form, and never printed.
test_privacy_words() {
  new_env privacy_words
  local R=$T/repo
  mkdir -p "$R"
  git -C "$R" init -q >/dev/null 2>&1
  printf 'line one\nsee the zebrafish here\n' >"$R/a.txt"
  printf 'x = "zeb" + "rafish"\n' >"$R/b.py"
  printf 'nothing to see\n' >"$R/c.txt"
  git -C "$R" add a.txt b.py c.txt
  printf '# my private words\n\nzebrafish\n' >"$T/words"
  (cd "$R" && SATELLITES_PRIVATE_WORDS=$T/words privacy_scanner) >"$T/out" 2>&1
  check "a private word is found, by path, line and rule" has "$T/out" "^a.txt:2: private word$"
  check "a word split into string literals is found too" has "$T/out" "^b.py:1: private word (split)$"
  check "the word itself is never printed" hasnt "$T/out" "zebra"
  check "a clean file has no finding" hasnt "$T/out" "c.txt"
  (cd "$R" && privacy_scanner) >"$T/out" 2>&1
  check "without SATELLITES_PRIVATE_WORDS the rule is skipped" hasnt "$T/out" "private word"
  printf '[unclosed\n' >"$T/bad-words"
  (cd "$R" && SATELLITES_PRIVATE_WORDS=$T/bad-words privacy_scanner) >"$T/out" 2>&1
  check "a line that is not a valid pattern is a finding" has "$T/out" "^SATELLITES_PRIVATE_WORDS line 1: not a valid pattern$"
  check "  and is not printed either" hasnt "$T/out" "unclosed"
  (cd "$R" && SATELLITES_PRIVATE_WORDS=$T/no-such-file privacy_scanner) >"$T/out" 2>&1
  check "a deny list that cannot be read is a finding" has "$T/out" "the deny list cannot be read"
  cp "$T/words" "$R/words.txt"
  git -C "$R" add words.txt
  (cd "$R" && SATELLITES_PRIVATE_WORDS=$R/words.txt privacy_scanner) >"$T/out" 2>&1
  check "a deny list that is a tracked file is a finding" has "$T/out" "the deny list is a tracked file"
}

# ---------------------------------------------------------------- run

all="protected_config_variants config_parsing config_paths simslim_guard job_sim job_sim_delete_checks space_in_path
  job_sim_protection gate heavy_slot_and_build_lock capped_run end_groups group_registry test_change_group memguard
  memguard_apply test_change_args test_change_runs fast_test_plan dev_cleanup dev_cleanup_results dev_cleanup_simulators
  dev_cleanup_json dev_cleanup_delete dev_cleanup_ownership setup_and_undo setup_folders setup_safety
  setup_protect_existing setup_protect_unavailable setup_modes setup_shells log_rotation dispatcher health_and_logger
  doc_links setup_md_tool_check privacy_scan privacy_words"
mkdir -p "$TMP_ROOT"
# shellcheck disable=SC2086 # the list is split on purpose
[ $# -gt 0 ] || set -- $all
for t in "$@"; do
  echo "== $t"
  "test_$t"
done
cd "$REPO" || exit 1
[ -n "${KEEP_TMP:-}" ] || rm -rf "$TMP_ROOT"
echo "tests: $pass passed, $failed failed"
[ "$failed" -eq 0 ]
