#!/bin/bash
# shellcheck disable=SC2317,SC2329 # test functions are called by name ("test_$t")
# tests/run.sh: the tests of the Satellites scripts.
#
# Every test gets a fake HOME and stub state under tests/.tmp. Stubs stand in
# for xcrun/simctl, simslim, launchctl, tmutil and the real xcodebuild (and,
# where a test gives the readings, for sysctl). One more stub stands in for a
# date that no tool can set: the Python scripts read the entry date (ctime) of
# a file as its content date, so that `touch -t` makes a fixture old
# (tests/stubs/sitecustomize.py; STUB_CTIME=real switches that off). The only
# real processes are harmless ones that the tests start themselves (sleep,
# small Python programs) and the read-only tools ps, lsof and sysctl.
# The stopping and deleting paths run for real, but only on what the tests
# made: processes that the tests started and registered in the fake HOME, and
# folders and stub simulators under tests/.tmp. git commits only in fixture
# repositories that the tests make there. Nothing here touches real
# simulators, LaunchAgents or files outside tests/.tmp. Run it under a time
# limit: timeout 900 tests/run.sh. With CI=true, a skipped test is a failure.
# Run one at a time: the in-use checks look at every process on the Mac, so a
# second run (with the same fixture UDIDs) makes the first one refuse deletes.
#
#   tests/run.sh            all tests
#   tests/run.sh NAME...    only the named tests (for example: capped_run memguard).
#                           A name that is not a test: exit 64, and nothing runs.
#   tests/run.sh --help     this text and the names of the tests
#
# For the maintainer, before a push: SATELLITES_PRIVATE_WORDS=<file> and
# SATELLITES_MAINTAINER_CHECK=1 add two checks to the privacy scan (see
# privacy_scanner).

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
# The optional deny list of private words, and the maintainer's switch for the check of the commit
# identities (see privacy_scanner), read before new_env clears SATELLITES_*.
PRIVATE_WORDS=${SATELLITES_PRIVATE_WORDS:-}
case $PRIVATE_WORDS in '' | /*) ;; *) PRIVATE_WORDS=$PWD/$PRIVATE_WORDS ;; esac
MAINTAINER_CHECK=${SATELLITES_MAINTAINER_CHECK:-}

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
  export PYTHONPATH=$STUBS # every Python script loads the stub for the dates of files (sitecustomize.py)
  export SATELLITES_LAUNCHCTL=$STUBS/launchctl SATELLITES_TMUTIL=$STUBS/tmutil
  # The gate looks for these process names; none of them runs.
  export ACTIVE_WORK_PROCESSES="satellites-test-none-$$"
  # heavy-slot reads the real disk: a test runner low on disk space must not make every queued job wait.
  # test_heavy_slot_disk sets its own line.
  export HEAVY_MIN_FREE_GB=0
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

tgit() { # folder git-arguments... -> git in a fixture repository: no user or system config, never a repository above $T
  local where=$1
  shift
  GIT_CEILING_DIRECTORIES=$T GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null git -C "$where" \
    -c user.name="A Contributor" -c user.email=contributor@example.com -c commit.gpgsign=false "$@"
}

mkpkg() { # folder -> a Swift package checkout as Xcode makes one: a clone, with its one commit on a remote branch, and no other file
  mkdir -p "$1/Sources" && echo "let answer = 42" >"$1/Sources/Lib.swift" && echo "*.log" >"$1/.gitignore" &&
    tgit "$1" init -q >/dev/null 2>&1 && tgit "$1" add -A && tgit "$1" commit -q -m "a package" >/dev/null 2>&1 &&
    tgit "$1" update-ref refs/remotes/origin/main HEAD
}

readings() { # name=value... -> the scripts get these sysctl readings (tests/stubs/sysctl); every other one stays real
  export SATELLITES_SYSCTL=$STUBS/sysctl
  printf '%s\n' "$@" >"$STUB_STATE/sysctl"
}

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
PROTECTED_SIMS= # none\nHEAVY_MIN= # default	|unset
HEAVY_MIN=	|unset
HEAVY_MIN=""	|unset
HEAVY_MIN=1\nHEAVY_MIN=2	64
HEAVY_MIN=2\n# a comment\nexport HEAVY_MIN = 2	64
HEAVY_MIN=\nHEAVY_MIN=2	64
PROTECTED_SIMS=$PROT\nPROTECTED_SIMS=$OTHER	$both
PROTECTED_SIMS=$PROT\nHEAVY_MIN=2\nPROTECTED_SIMS=$OTHER\nHEAVY_MIN=2	64
HEAVY_MIN=2 # two	|2
HEAVY_MIN="2" # two	|2
HEAVY_MIN="2"3	64
MEMGUARD_PROTECT_NAMES="AppOne","AppTwo"	64
protected_sims=$PROT	64
PROTECTED_SIM=$PROT	64
Heavy_Min=2	64
SATELLITES_CONFIG=/tmp/other	64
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

  # A key that stands twice: the first value must not win without a word. Both parsers stop, and
  # name both lines.
  config "HEAVY_MAX=1\n# more slots\nHEAVY_MAX=4\n"
  "$S/heavy-slot" --status >"$T/out" 2>&1
  check "a key that is set twice: a shell script stops (exit 64)" is "$?" 64
  check "  it names both lines" has "$T/out" "line 3 of .*/config sets HEAVY_MAX again (line 1 sets it too)"
  "$S/memguard" --check >"$T/out" 2>&1
  check "  a Python script stops too (exit 64)" is "$?" 64
  check "  with the same words" has "$T/out" "line 3 of .*/config sets HEAVY_MAX again (line 1 sets it too)"
  # A setting without a value is the default, in the config file as in config.example.
  config "HEAVY_MAX= # the default\nJOB_SIM_PREFIX=\nJOB_SIM_RUNTIME= # newest\n"
  readings "hw.memsize=$((16 * 1073741824))"
  "$S/heavy-slot" --status >"$T/out" 2>&1
  check "a setting without a value is the default: HEAVY_MAX= gives the 2 slots of a 16 GB Mac" is "$(grep -c '^slot ' "$T/out")" 2
  "$S/job-sim" run empty -- true >"$T/out" 2>&1
  check "  JOB_SIM_PREFIX= and JOB_SIM_RUNTIME= are the defaults too: the job runs (exit 0)" is "$?" 0
  check "  on a simulator with the default name prefix" has "$T/out" "created job-sim-empty-"
  JOB_SIM_RUNTIME="" "$S/job-sim" run empty2 -- true >"$T/out" 2>&1
  check "  an empty JOB_SIM_RUNTIME variable is the default as well (exit 0)" is "$?" 0
  rm "$HOME/.config/satellites/config" "$STUB_STATE/sysctl"
  unset SATELLITES_SYSCTL

  # A yes/no setting takes 1 or 0, true or false, yes or no, in any letter case. Any other value
  # stops the script: it is never read as "no".
  local v
  for v in 1 true YES; do
    : >"$STUB_STATE/calls"
    JOB_SIM_SLIM=$v "$S/job-sim" run yes -- true >"$T/out" 2>&1
    check "JOB_SIM_SLIM=$v slims the job's simulator" has "$STUB_STATE/calls" "^simslim on "
  done
  for v in 0 false No ""; do
    : >"$STUB_STATE/calls"
    JOB_SIM_SLIM=$v "$S/job-sim" run no -- true >"$T/out" 2>&1
    check "JOB_SIM_SLIM='$v' does not (exit 0)" is "$?" 0
    check "  simslim never ran" hasnt "$STUB_STATE/calls" "^simslim"
  done
  : >"$STUB_STATE/calls"
  JOB_SIM_SLIM=maybe "$S/job-sim" run bad -- true >"$T/out" 2>&1
  check "JOB_SIM_SLIM=maybe stops job-sim (exit 64)" is "$?" 64
  check "  it names the setting and the values that it takes" has "$T/out" "JOB_SIM_SLIM must be 1 or 0 (true or false, yes or no), not 'maybe'"
  check "  no simulator was created" hasnt "$STUB_STATE/calls" "simctl create"
  : >"$STUB_STATE/calls"
  SIMSLIM_BIN=relative/simslim "$S/job-sim" run rel --slim -- true >"$T/out" 2>&1
  check "a relative SIMSLIM_BIN stops job-sim run --slim (exit 64), not only the slimming" is "$?" 64
  check "  no simulator was created" hasnt "$STUB_STATE/calls" "simctl create"
  for v in 0 false no; do
    : >"$STUB_STATE/calls"
    BUILD_LOCK=$v XCODEBUILD_REAL="$STUBS/xcodebuild-real" "$S/xcodebuild-lock" build -scheme "Bypass-$v" >"$T/out" 2>&1
    check "BUILD_LOCK=$v bypasses the build slots: xcodebuild runs" has "$STUB_STATE/calls" "xcodebuild-real build -scheme Bypass-$v"
    check "  and takes no slot" [ ! -e "$HOME/.cache/satellites/build-lock" ]
  done
  BUILD_LOCK=off XCODEBUILD_REAL="$STUBS/xcodebuild-real" "$S/xcodebuild-lock" build -scheme Odd >"$T/out" 2>&1
  check "BUILD_LOCK=off is none of them: the call stops (exit 64)" is "$?" 64
  check "  and xcodebuild never ran" hasnt "$STUB_STATE/calls" "scheme Odd"

  # Numeric safety settings: a bad value stops the call (exit 64), never a silent default.
  : >"$STUB_STATE/calls"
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
  "$S/heavy-slot" -- true >"$T/out" 2>&1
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
  MEMGUARD_ALERT_CMD=relative/alert.sh "$S/memguard" --check >"$T/out" 2>&1
  check "a relative MEMGUARD_ALERT_CMD exits 64" is "$?" 64
  mksim "$OTHER" "My iPhone"
  SIMSLIM_BIN=relative/simslim "$S/simslim-guard" status "$OTHER" >"$T/out" 2>&1
  check "a relative SIMSLIM_BIN exits 64" is "$?" 64
  check "  and simslim never ran" hasnt "$STUB_STATE/calls" simslim
  check "nothing was made in the current folder" [ ! -e "$T/locks" ]

  # The config file and the state folder: a relative path would follow the current folder, and
  # with it the protected simulators. Every script refuses it, shell or Python.
  local v s
  for v in SATELLITES_CONFIG=relative.conf SATELLITES_STATE_DIR=relative-state; do
    env "$v" "$S/simslim-guard" status "$OTHER" >"$T/out" 2>&1
    check "$v: a shell script exits 64" is "$?" 64
    for s in "dev-cleanup --json --only worktrees" "memguard --check" "job-sim list" "capped-run -- true"; do
      # shellcheck disable=SC2086 # the command and its arguments
      env "$v" "$S/"$s >"$T/out" 2>&1
      check "$v: $s exits 64" is "$?" 64
    done
  done
  check "no state folder was made in the current folder" [ ! -e "$T/relative-state" ]
}

# A config line that names no setting, or that would lose part of its value, stops every
# script (exit 64): a typo must never switch a rule off without a word.
test_config_keys() {
  new_env config_keys
  local b p k line
  mksim "$PROT" "job-sim-mine"
  mkrec "$PROT" "job-sim-mine"
  old "$HOME/Library/Developer/CoreSimulator"
  for line in "protected_sims=$PROT" "PROTECTED_SIM=$PROT" "Protected_Sims=$PROT"; do
    config "$line\n"
    "$S/job-sim" delete "$PROT" --apply >"$T/out" 2>&1
    check "'${line%%=*}' is not a setting: job-sim stops (exit 64)" is "$?" 64
    check "  it names the line and the key" has "$T/out" "line 1 of .*: '${line%%=*}' is not a Satellites setting"
    "$S/simslim-guard" on "$PROT" >"$T/out" 2>&1
    check "  simslim-guard stops too (exit 64)" is "$?" 64
    check "  with the same words" has "$T/out" "line 1 of .*: '${line%%=*}' is not a Satellites setting"
  done
  check "the simulator that the mistyped line meant to protect was never deleted" hasnt "$STUB_STATE/calls" "simctl delete"
  check "  nor slimmed" hasnt "$STUB_STATE/calls" simslim
  config 'MEMGUARD_PROTECT_NAMES="AppOne","AppTwo"\n'
  "$S/memguard" --check >"$T/out" 2>&1
  check "a second quoted name after the first: memguard stops (exit 64)" is "$?" 64
  check "  it says that the rest would be lost" has "$T/out" "MEMGUARD_PROTECT_NAMES has text after its closing quote"
  "$S/heavy-slot" --status >"$T/out" 2>&1
  check "  the shell scripts stop too (exit 64)" is "$?" 64
  config 'MEMGUARD_PROTECT_NAMES="AppOne,AppTwo" # two apps\n'
  "$S/memguard" --check >"$T/out" 2>&1
  check "one pair of quotes around the whole list is fine" is "$?" 0

  b=$(bash -c '. "$1/scripts/lib/config.sh"; printf "%s\n" $SAT_KEYS | LC_ALL=C sort | tr "\n" " "' _ "$REPO")
  p=$(python3 -c 'import os, sys; sys.path.insert(0, os.path.join(sys.argv[1], "scripts", "lib")); import satlib
print("".join(k + " " for k in sorted(satlib.KEYS)))' "$REPO")
  check "the shell parser and the Python parser know the same settings" is "$b" "$p"
  check "  and there are some" [ "$(printf '%s' "$b" | wc -w)" -gt 40 ]
  local missing=""
  for k in $(sed -n 's/^# \{0,1\}\([A-Z][A-Z0-9_]*\)=.*/\1/p' "$S/config.example"); do
    case " $b" in *" $k "*) ;; *) missing="$missing $k" ;; esac
  done
  check "every setting that config.example names is a known setting" is "$missing" ""
  # Every setting that a script reads from the environment may also stand in the config file.
  missing=""
  for k in $(grep -ohE '\b(PROTECTED_SIMS|JOB_SIM_[A-Z_]+|SIMSLIM_[A-Z_]+|BUILD_LOCK[A-Z_]*|TEST_WORKERS_MAX|XCODEBUILD_REAL|HEAVY_[A-Z_]+|DERIVED_DATA_ROOT|CLEANUP_[A-Z_]+|MEMGUARD_[A-Z_]+|HEALTH_[A-Z_]+|LOAD_LOG_[A-Z_]+|ACTIVE_WORK_[A-Z_]+|TEST_CHANGE_[A-Z_]+)\b' \
    "$S"/[a-z]* "$S/lib/satlib.py" 2>/dev/null | sort -u); do
    case $k in BUILD_LOCK_HELD | HEAVY_SLOT_HELD | HEAVY_SLOT_FD | MEMGUARD_TEST_TABLE) continue ;; esac # no settings: the scripts set them, the tests do, or (HEAVY_SLOT_FD) it is a constant
    case " $b" in *" $k "*) ;; *) missing="$missing $k" ;; esac
  done
  check "every setting that a script reads is a known setting" is "$missing" ""
  # The pages name no list of all settings: each command's --help describes the ones that it reads.
  for k in setup health cleanup auto-cleanup active-work-gate capped-run fast-test-plan heavy-slot job-sim load-logger memguard \
    simslim-guard test-change xcodebuild-lock; do
    "$REPO/bin/satellites" "$k" --help
  done >"$T/helps" 2>&1
  missing=""
  for k in $b; do
    grep -qw -- "$k" "$T/helps" || missing="$missing $k"
  done
  check "every setting is named in the --help of a command" is "$missing" ""
}

# config.example is the file that setup copies to the config. A person takes a setting into use
# by removing the "# " in front of its line, and nothing more: every example line must load
# like that, as it stands. Each line goes through both parsers and the command that reads its
# setting; at the end, all lines at once go through every command that reads the config.
test_config_example_lines() {
  new_env config_example_lines
  local n=0 line key cmd rc C=$HOME/.config/satellites/config
  export XCODEBUILD_REAL=$STUBS/xcodebuild-real
  mkdir -p "$HOME/.config/satellites"
  loads() { # command... -> the two parsers and these commands take the config; names each one that does not
    local bad=""
    config_probe_bash >/dev/null || bad="$bad the-shell-parser"
    config_probe_python >/dev/null || bad="$bad the-Python-parser"
    for cmd in "$@"; do
      # shellcheck disable=SC2086 # the command and its arguments
      "$S/"$cmd >"$T/out" 2>&1
      rc=$?
      # 64: a bad setting. 20: the gate's answer to a config that does not load.
      if [ "$rc" -eq 64 ] || [ "$rc" -eq 20 ] || grep -q "Nothing was done" "$T/out"; then
        bad="$bad ${cmd%% *}"
        sed 's/^/   /' "$T/out" >&2
      fi
    done
    is "$bad" ""
  }
  while IFS= read -r line; do
    n=$((n + 1))
    printf '%s\n' "${line#\# }" >"$C"
    key=${line#\# }
    case ${key%%=*} in
      BUILD_LOCK* | TEST_WORKERS_MAX) cmd="xcodebuild-lock -version" ;;
      HEAVY_*) cmd="heavy-slot --status" ;;
      MEMGUARD_*) cmd="memguard --check" ;;
      HEALTH_*) cmd="health-check -q" ;;
      JOB_SIM_*) cmd="job-sim list" ;;
      SIMSLIM_* | PROTECTED_SIMS) cmd="simslim-guard profiles" ;;
      CLEANUP_AUTO_*) cmd="auto-cleanup --check" ;;
      *) cmd="dev-cleanup --json --only worktrees" ;;
    esac
    check "config.example, with only the '# ' removed from '$line': the parsers and ${cmd%% *} load it" loads "$cmd"
  done < <(grep -E '^# [A-Z][A-Z0-9_]*=' "$S/config.example")
  check "config.example has example lines (the test read them)" [ "$n" -ge 10 ]
  sed -E 's/^# ([A-Z][A-Z0-9_]*=)/\1/' "$S/config.example" >"$C"
  check "config.example with every example line taken into use at once: every command loads it" loads \
    "xcodebuild-lock -version" "heavy-slot --status" "memguard --check" "health-check -q" "active-work-gate" \
    "dev-cleanup --json --only worktrees" "auto-cleanup --check" "job-sim list" "simslim-guard profiles" "setup --dry-run --no-agents"
  check "  that file holds every example line as a setting" is "$(grep -cE '^[A-Z][A-Z0-9_]*=' "$C")" "$n"
  unset XCODEBUILD_REAL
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
  "$S/job-sim" run t2b --time 0.2 -- sleep 0.95 >"$T/out" 2>&1
  check "a job that ends after its time limit, but before the next look at it, still exits 124, not 0" is "$?" 124
  local deletes
  deletes=$(count "$STUB_STATE/calls" 'simctl create')
  "$S/job-sim" create demo >"$T/out" 2>&1
  check "there is no 'job-sim create' (exit 64): a simulator comes only with a job, which deletes it" is "$?" 64
  check "  no simulator was created" is "$(count "$STUB_STATE/calls" 'simctl create')" "$deletes"
  "$S/job-sim" --help >"$T/out" 2>&1
  check "  the help does not offer it" hasnt "$T/out" "^ *job-sim create "
  deletes=$(count "$STUB_STATE/calls" 'simctl delete')
  STUB_CREATE_FAIL=1 "$S/job-sim" run t3 -- true >"$T/out" 2>&1
  check "a failed create fails the run" [ "$?" -ne 0 ]
  check "a failed create deletes nothing by name" is "$(count "$STUB_STATE/calls" 'simctl delete')" "$deletes"

  # --slim: the recorded simulator goes through simslim-guard to simslim.
  JOB_SIM_SLIM_EXCEPT=widgets "$S/job-sim" run t9 --slim -- sh -c 'echo "$SIM_UDID" >"$0"' "$T/udid9" >"$T/out" 2>&1
  check "--slim: the job passes" is "$?" 0
  check "--slim: simslim slimmed the job's simulator, through the guard" has "$STUB_STATE/calls" "simslim on $(cat "$T/udid9") --except widgets"
  check "--slim: the simulator is shut down before the job, deleted after it" has "$STUB_STATE/calls" "simctl delete $(cat "$T/udid9")"
  # Without simslim the job still runs, on a stock simulator, and job-sim says so once.
  SIMSLIM_BIN=$T/no-simslim-here "$S/job-sim" run t9b --slim -- true >"$T/out" 2>&1
  check "--slim without simslim: the job still passes (exit 0)" is "$?" 0
  check "  it says once that simslim was not found" is "$(count "$T/out" "simslim not found")" 1
  check "  and that the simulator stays stock" has "$T/out" "^job-sim: the simulator stays stock$"
  check "  it switches nothing back on: nothing was switched off" hasnt "$T/out" "switching the services back on"
  # An exit 127 of simslim itself is no "not installed": the services go back on, as for any failure.
  printf '#!/bin/sh\necho "simslim $*" >>"$STUB_STATE/calls"\ncase $1 in\n  on) echo "simslim: a helper is missing" >&2; exit 127 ;;\n  status) echo "slim: off" ;;\nesac\nexit 0\n' >"$T/simslim127"
  chmod +x "$T/simslim127"
  SIMSLIM_BIN=$T/simslim127 "$S/job-sim" run t9c --slim -- sh -c 'echo "$SIM_UDID" >"$0"' "$T/udid9c" >"$T/out" 2>&1
  check "--slim, and simslim itself fails with exit 127: the job still passes (exit 0)" is "$?" 0
  check "  it does not call simslim missing" hasnt "$T/out" "stays stock"
  check "  it switches the services back on" has "$T/out" "^job-sim: slimming failed (exit 127); switching the services back on$"
  check "  through the guard, on the job's simulator" has "$STUB_STATE/calls" "^simslim off $(cat "$T/udid9c")$"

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
  check "reap --apply is refused (exit 64): reap only reports" is "$?" 64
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
  check "a forgotten name ('--slim' as the name) is refused (exit 64)" is "$?" 64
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

  # Idle means that nothing inside changed, at any depth: the whole folder is read.
  mksim "$NOREC" "job-sim-deep-eeeeee"
  mkrec "$NOREC" "job-sim-deep-eeeeee"
  mkdir -p "$D/$NOREC/data/1/2/3/4/5/6/7/8/9/10"
  old "$D/$NOREC"
  : >"$D/$NOREC/data/1/2/3/4/5/6/7/8/9/10/fresh"
  "$S/job-sim" delete "$NOREC" --apply >"$T/out" 2>&1
  check "a change eleven folders deep in a simulator's folder is recent use: refused (exit 1)" is "$?" 1
  check "  as changed recently" has "$T/out" "changed recently"
  "$S/dev-cleanup" --json --only simulators >"$T/report.json" 2>/dev/null
  check "  the report agrees: not safe to delete" is "$(jget "$T/report.json" "it['$NOREC']['safe_to_delete']")" false
  check "  it was not deleted" hasnt "$STUB_STATE/calls" "simctl delete $NOREC"

  # A check that cannot run is no refusal of the simulator: it has an exit code of its own (20).
  old "$D/$LEAK"
  STUB_LIST_FAIL=1 "$S/job-sim" delete "$LEAK" --apply >"$T/out" 2>&1
  check "when simctl cannot list the simulators, job-sim delete exits 20: a check could not run" is "$?" 20
  check "  it says so" has "$T/out" "^job-sim: a check could not run (simctl list failed); nothing was deleted$"
  check "  the simulator was not deleted" hasnt "$STUB_STATE/calls" "simctl delete $LEAK"
}

# job-sim delete looks again after its checks, right before the simulator goes: the walk and the
# process scan take time, and the simulator may have been booted, renamed or taken over meanwhile.
test_job_sim_delete_recheck() {
  new_env job_sim_delete_recheck
  local D=$HOME/Library/Developer/CoreSimulator/Devices R=$HOME/.cache/satellites/sims
  mksim "$JOB" "job-sim-late-aaaaaa"
  mkrec "$JOB" "job-sim-late-aaaaaa"
  old "$D/$JOB"
  after_first_look() { # name commands -> a script that runs the commands once: after the first list of the devices
    printf '#!/bin/sh\n[ ! -e "%s.done" ] || exit 0\n: >"%s.done"\n%s\n' "$T/$1" "$T/$1" "$2" >"$T/$1"
    chmod +x "$T/$1"
  }
  after_first_look boot "simset $JOB state Booted"
  STUB_AFTER_LIST=$T/boot "$S/job-sim" delete "$JOB" --apply >"$T/out" 2>&1
  check "booted while job-sim delete ran its checks: refused (exit 1)" is "$?" 1
  check "  it says what changed" has "$T/out" "it is Booted"
  check "  it was not deleted" hasnt "$STUB_STATE/calls" "simctl delete"
  check "  nor shut down" hasnt "$STUB_STATE/calls" "simctl shutdown"
  simset "$JOB" state Shutdown
  after_first_look rename "simset $JOB name 'My iPhone'"
  STUB_AFTER_LIST=$T/rename "$S/job-sim" delete "$JOB" --apply >"$T/out" 2>&1
  check "renamed while the checks ran: refused (exit 1)" is "$?" 1
  check "  it says what changed" has "$T/out" "its name is now 'My iPhone'"
  simset "$JOB" name job-sim-late-aaaaaa
  cp "$R/$JOB" "$T/record"
  after_first_look unrecord "rm '$R/$JOB'"
  STUB_AFTER_LIST=$T/unrecord "$S/job-sim" delete "$JOB" --apply >"$T/out" 2>&1
  check "its record removed while the checks ran: refused (exit 1)" is "$?" 1
  cp "$T/record" "$R/$JOB"
  after_first_look newjob "sed -i '' 's/^job=.*/job=another-job/' '$R/$JOB'"
  STUB_AFTER_LIST=$T/newjob "$S/job-sim" delete "$JOB" --apply >"$T/out" 2>&1
  check "its record changed while the checks ran: refused (exit 1)" is "$?" 1
  check "  it says so" has "$T/out" "changed while job-sim checked it"
  check "none of them was deleted" hasnt "$STUB_STATE/calls" "simctl delete"
  cp "$T/record" "$R/$JOB"
  # The look at the simulators (simctl list) is slow too. After the last one, right before the
  # delete, the idle check and the look at open files run again: a simulator that was used
  # while simctl listed the devices is kept.
  after_look() { # n name commands -> a script that runs the commands once: after the n-th list of the devices
    printf '#!/bin/sh\necho x >>"%s.count"\n[ "$(wc -l <"%s.count")" -eq %s ] || exit 0\n%s\n' "$T/$2" "$T/$2" "$1" "$3" >"$T/$2"
    chmod +x "$T/$2"
  }
  mkdir -p "$D/$JOB/data"
  old "$D/$JOB"
  after_look 2 fresh ": >'$D/$JOB/data/written-during-the-last-look'"
  STUB_AFTER_LIST=$T/fresh "$S/job-sim" delete "$JOB" --apply >"$T/out" 2>&1
  check "a file written into the simulator during the last look at the devices: refused (exit 1)" is "$?" 1
  check "  it says that the simulator changed recently" has "$T/out" "changed recently"
  check "  and that it changed while job-sim checked it" has "$T/out" "changed while job-sim checked it"
  check "  it was not deleted" hasnt "$STUB_STATE/calls" "simctl delete"
  old "$D/$JOB"
  after_look 2 hold "sh -c 'echo \$\$ >\"\$0\"; exec sleep 30' '$T/holder' 3<'$D/$JOB/device.plist' >/dev/null 2>&1 &"
  STUB_AFTER_LIST=$T/hold "$S/job-sim" delete "$JOB" --apply >"$T/out" 2>&1
  check "a file of the simulator opened during the last look at the devices: refused (exit 1)" is "$?" 1
  check "  as in use" has "$T/out" "in use"
  check "  it was not deleted" hasnt "$STUB_STATE/calls" "simctl delete"
  kill "$(cat "$T/holder")" 2>/dev/null
  while alive "$(cat "$T/holder")"; do sleep 0.1; done
  "$S/job-sim" delete "$JOB" --apply >"$T/out" 2>&1
  check "when nothing changes during the checks, the delete works" has "$STUB_STATE/calls" "simctl delete $JOB"
}

# job-sim says what really happened: a simulator that it could not look at when its job ended
# is kept, and named; a rollback that failed did not "delete it again"; a record that could
# not be removed is not "removed".
test_job_sim_says_what_happened() {
  new_env job_sim_says_what_happened
  local udid R=$HOME/.cache/satellites/sims
  # An xcrun whose `simctl list` fails once the file $T/list-fails is there.
  mkdir -p "$T/bin"
  printf '#!/bin/sh\nif [ -e "%s" ] && [ "$1 $2" = "simctl list" ]; then echo "stub: list failed" >&2; exit 1; fi\nexec "%s/xcrun" "$@"\n' \
    "$T/list-fails" "$STUBS" >"$T/bin/xcrun"
  chmod +x "$T/bin/xcrun"
  PATH="$T/bin:$PATH" "$S/job-sim" run tl -- sh -c 'echo "$SIM_UDID" >"$0"; : >"$1"' "$T/udid" "$T/list-fails" >"$T/out" 2>&1
  check "simctl cannot list the simulators when a job that passed ends: exit 70, as the help says" is "$?" 70
  udid=$(cat "$T/udid")
  check "  job-sim says that it kept the simulator, with its UDID" has "$T/out" "job-sim-tl-[0-9a-f]* ($udid) .*kept"
  check "  it names the command that lists it" has "$T/out" "job-sim reap"
  check "  and it says that the teardown failed" has "$T/out" "teardown failed: job-sim-tl-[0-9a-f]* ($udid) was not deleted"
  check "  no traceback" hasnt "$T/out" Traceback
  check "  the simulator was not deleted" hasnt "$STUB_STATE/calls" "simctl delete"
  check "  its record is kept" [ -f "$R/$udid" ]
  rm "$T/list-fails"
  PATH="$T/bin:$PATH" "$S/job-sim" run tl2 -- sh -c ': >"$0"; exit 3' "$T/list-fails" >"$T/out" 2>&1
  check "the same after a job that failed: the exit code is the job's own (3)" is "$?" 3
  check "  and job-sim still says that it kept the simulator" has "$T/out" "job-sim-tl2-[0-9a-f]* ([0-9A-F-]*) .*kept"
  rm "$T/list-fails"
  "$S/job-sim" reap >"$T/reap" 2>&1
  check "job-sim reap lists both simulators" is "$(grep -c '^leftover job-sim-tl' "$T/reap")" 2

  # A rollback: the new simulator cannot be recorded (a file stands where the folder of the records must be).
  new_env job_sim_rollback
  printf '#!/bin/sh\necho "$1" >"%s"\nmkdir -p "$HOME/.cache/satellites" && : >"$HOME/.cache/satellites/sims"\n' "$T/udid" >"$T/hook"
  chmod +x "$T/hook"
  STUB_CREATE_HOOK=$T/hook "$S/job-sim" run rb -- true >"$T/out" 2>&1
  check "a simulator that cannot be recorded: the run fails" [ "$?" -ne 0 ]
  check "  job-sim deleted it again" has "$STUB_STATE/calls" "simctl delete $(cat "$T/udid")"
  check "  and says so" has "$T/out" "cannot record job-sim-rb-.*; deleted it again"
  : >"$STUB_STATE/calls"
  STUB_CREATE_HOOK=$T/hook STUB_DELETE_FAIL=1 "$S/job-sim" run rb2 -- true >"$T/out" 2>&1
  check "the same, and the delete fails too: the run fails" [ "$?" -ne 0 ]
  check "  job-sim does not say that it deleted the simulator" hasnt "$T/out" "deleted it again"
  check "  it says that the simulator is left, without a record, with its UDID" has "$T/out" \
    "could not delete it again: job-sim-rb2-[0-9a-f]* ($(cat "$T/udid")) is left, without a record"

  # A record whose simulator is gone, in a folder that cannot be written.
  new_env job_sim_stale_record
  R=$HOME/.cache/satellites/sims
  mkrec "$OTHER" "job-sim-gone-dddddd"
  chmod 500 "$R"
  "$S/job-sim" delete "$OTHER" --apply >"$T/out" 2>&1
  check "a record that cannot be removed: job-sim delete fails (exit 1)" is "$?" 1
  check "  it does not say that the record is removed" hasnt "$T/out" "its record is removed"
  check "  it says that the record could not be removed" has "$T/out" "its record could not be removed"
  check "  the record is still there" [ -f "$R/$OTHER" ]
  chmod 700 "$R"
  "$S/job-sim" delete "$OTHER" --apply >"$T/out" 2>&1
  check "once the folder can be written: the record is removed (exit 0)" is "$?" 0
  check "  and job-sim says so" has "$T/out" "its record is removed"
  check "  it is gone" [ ! -e "$R/$OTHER" ]
}

# reap tells a leftover simulator from a record whose simulator is gone, and it never calls a
# simulator gone when it could not read the list of simulators.
test_job_sim_reap() {
  new_env job_sim_reap
  local dead line R=$HOME/.cache/satellites/sims
  sleep 60 &
  dead=$!
  mksim "$LEAK" "job-sim-left-aaaaaa"
  mkrec "$LEAK" "job-sim-left-aaaaaa" "$dead"
  mkrec "$NOREC" "job-sim-gone-bbbbbb" "$dead" # the simulator of this record no longer exists
  kill "$dead"
  wait "$dead" 2>/dev/null
  "$S/job-sim" reap >"$T/reap" 2>&1
  check "reap exits 0" is "$?" 0
  check "a simulator that a killed job left is listed as a leftover" has "$T/reap" "^leftover job-sim-left-aaaaaa ($LEAK)"
  check "a record whose simulator is gone is not listed as a leftover" hasnt "$T/reap" "leftover job-sim-gone-bbbbbb"
  check "  reap says that it is already gone" has "$T/reap" "^already gone: job-sim-gone-bbbbbb ($NOREC)"
  check "  it prints no command that would delete a simulator that is not there" hasnt "$T/reap" "delete it by hand.*$NOREC"
  line=$(sed -n "s/^  only its record is left; this removes the record: \(.*$NOREC.*\)/\1/p" "$T/reap")
  check "  it prints the command that removes the record" is "$line" "$SAT_BIN job-sim delete $NOREC --apply"
  check "  reap itself removes nothing: it only reports" [ -f "$R/$NOREC" ]
  (eval "$line") >"$T/out" 2>&1
  check "  the printed command removes the record (exit 0)" is "$?" 0
  check "  the record is gone" [ ! -e "$R/$NOREC" ]
  check "  no simulator was deleted for it" hasnt "$STUB_STATE/calls" "simctl delete"
  "$S/job-sim" reap >"$T/reap" 2>&1
  check "  after that, reap no longer names it" hasnt "$T/reap" "$NOREC"
  STUB_LIST_FAIL=1 "$S/job-sim" reap >"$T/reap" 2>&1
  check "when simctl cannot list the simulators, reap exits 0" is "$?" 0
  check "  it calls no simulator 'already gone'" hasnt "$T/reap" "already gone"
  check "  it lists the record as a leftover" has "$T/reap" "^leftover job-sim-left-aaaaaa ($LEAK)"
  check "  and says that its state is unknown" has "$T/reap" "its state is unknown"
  rm "$R/$LEAK"
  mkrec "$NOREC" "job-sim-gone-bbbbbb"
  "$S/job-sim" reap >"$T/reap" 2>&1
  check "with only a record of a gone simulator: no leftovers" has "$T/reap" "^no leftovers$"
  check "  and the record is still named as already gone" has "$T/reap" "^already gone: job-sim-gone-bbbbbb ($NOREC)"
  # The simulator is gone, but a process group of its job still runs.
  python3 - "$NOREC" "$T/left" <<'EOF'
import os, subprocess, sys
sys.path.insert(0, os.path.join(os.environ["REPO"], "scripts", "lib"))
import satlib
job = satlib.job_id()
p = subprocess.Popen(["sleep", "60"], start_new_session=True)
assert satlib.register_group(p.pid, "test left", job)
satlib.write_sim_record(sys.argv[1], "job-sim-gone-bbbbbb", job, None)
with open(sys.argv[2], "w") as f:
    f.write(str(p.pid))
EOF
  "$S/job-sim" reap >"$T/reap" 2>&1
  check "a gone simulator whose job left processes: reap names their process group" has "$T/reap" "process group(s) $(cat "$T/left")"
  check "  the gone simulator is still not listed as a leftover" hasnt "$T/reap" "^leftover "
  check "  reap does not claim that only the record is left" hasnt "$T/reap" "only its record is left"
  check "  and reap does not say 'no leftovers' about work that still runs" hasnt "$T/reap" "^no leftovers$"
  check "  reap stopped nothing" alive "$(cat "$T/left")"
  kill "$(cat "$T/left")"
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
  check "protected while slimming: job-sim stops (exit 70)" is "$?" 70
  local udid
  udid=$(sed -n 's/.*created job-sim-ps-[0-9a-f]* (\([0-9A-F-]*\)).*/\1/p' "$T/out")
  check "  simslim ran" has "$STUB_STATE/calls" "simslim on $udid"
  check "  the job never got the simulator: its command did not run" [ ! -e "$T/udid" ]
  check "  it says that the simulator is protected now" has "$T/out" "$udid is protected now; it is kept"
  check "  no shutdown after the slimming" hasnt "$STUB_STATE/calls" "simctl shutdown $udid"
  check "  no delete at the end" hasnt "$STUB_STATE/calls" "simctl delete $udid"

  # Without --slim too: PROTECTED_SIMS is read again right before the command gets the simulator.
  new_env job_sim_protect_start
  config "PROTECTED_SIMS=$PROT\n"
  printf '#!/bin/sh\nprintf "PROTECTED_SIMS=%%s,%%s\\n" "%s" "$1" >"$HOME/.config/satellites/config"\n' "$PROT" >"$T/hook"
  chmod +x "$T/hook"
  STUB_CREATE_HOOK=$T/hook "$S/job-sim" run pc -- sh -c 'echo ran >"$0"' "$T/ran" >"$T/out" 2>&1
  check "protected right after it was created: job-sim stops (exit 70)" is "$?" 70
  check "  the command never ran" [ ! -e "$T/ran" ]
  check "  the simulator is kept" hasnt "$STUB_STATE/calls" "simctl delete"
  config "PROTECTED_SIMS=$PROT\n"
  printf '#!/bin/sh\nchmod 000 "$HOME/.config/satellites/config"\n' >"$T/hook"
  STUB_CREATE_HOOK=$T/hook "$S/job-sim" run pu -- sh -c 'echo ran >"$0"' "$T/ran" >"$T/out" 2>&1
  check "a config that cannot be read right before the command starts: job-sim stops (exit 70)" is "$?" 70
  check "  the command never ran" [ ! -e "$T/ran" ]
  check "  it says why" has "$T/out" "cannot read the protected simulators again"
  check "  the simulator is kept" hasnt "$STUB_STATE/calls" "simctl delete"
  chmod 600 "$HOME/.config/satellites/config"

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

  # A config that does not load, or a switch that is not 0 or 1: the gate has three answers
  # only, and this one is UNCERTAIN (20), never a silent CLEAR.
  new_env gate_settings
  mksim "$OTHER" "My iPhone" Booted
  "$S/active-work-gate" >"$T/out" 2>&1
  check "a booted simulator alone does not make the gate BUSY" is "$?" 0
  ACTIVE_WORK_BLOCK_ON_BOOTED=1 "$S/active-work-gate" >"$T/out" 2>&1
  check "with ACTIVE_WORK_BLOCK_ON_BOOTED=1 it does: BUSY" is "$?" 10
  ACTIVE_WORK_BLOCK_ON_BOOTED=yes "$S/active-work-gate" >"$T/out" 2>&1
  check "  yes and true mean the same: BUSY" is "$?" 10
  ACTIVE_WORK_BLOCK_ON_BOOTED=false "$S/active-work-gate" >"$T/out" 2>&1
  check "  with false it does not: CLEAR" is "$?" 0
  ACTIVE_WORK_BLOCK_ON_BOOTED=maybe "$S/active-work-gate" >"$T/out" 2>&1
  check "ACTIVE_WORK_BLOCK_ON_BOOTED=maybe is no yes and no no: UNCERTAIN, never CLEAR" is "$?" 20
  check "  the last line is the status" is "$(tail -1 "$T/out")" "gate_status=UNCERTAIN"
  check "  it names the setting" has "$T/out" "gate_error=bad_setting name=ACTIVE_WORK_BLOCK_ON_BOOTED"
  config "this line is not a setting\n"
  "$S/active-work-gate" >"$T/out" 2>&1
  check "a config that does not load: UNCERTAIN (20), not exit 64" is "$?" 20
  check "  the last line is the status" is "$(tail -1 "$T/out")" "gate_status=UNCERTAIN"
  rm "$HOME/.config/satellites/config"

  # The names are names: never patterns for the files of the current folder, never options of pgrep.
  sleep 30 &
  sl=$!
  : >"$T/sleepX"
  ACTIVE_WORK_PROCESSES="sleep?" "$S/active-work-gate" >"$T/out" 2>&1
  check "a file in the current folder does not change the name that the gate looks for" has "$T/out" "active_process=sleep? "
  kill "$sl"
  wait "$sl" 2>/dev/null
  ACTIVE_WORK_PROCESSES="-l" "$S/active-work-gate" >"$T/out" 2>&1
  check "a name that starts with '-' is a name, not an option of pgrep" has "$T/out" "^process_clear=-l$"

  local n
  # The default names: xcodebuild and the test runners, swift build, the compilers that all of
  # them start, and xctrace. Not Xcode's build service: Xcode keeps it alive while it is idle, so
  # with it the gate would never clear while Xcode is open. (Stand-ins run here under those
  # names: symlinks to sleep.)
  mkdir -p "$T/bin"
  ln -s /bin/sleep "$T/bin/SWBBuildService"
  "$T/bin/SWBBuildService" 30 &
  sl=$!
  sleep 0.5
  unset ACTIVE_WORK_PROCESSES
  "$S/active-work-gate" >"$T/out" 2>&1
  n=$?
  # (A real build on this Mac, under one of the default names, makes the gate BUSY here: that is not what this checks.)
  check "by default, Xcode's build service (SWBBuildService), which Xcode keeps alive while it is idle, is no work that runs: the gate is CLEAR" \
    is "$n" "$(grep -q '^active_process=' "$T/out" && echo 10 || echo 0)"
  check "  the gate does not look for it" hasnt "$T/out" "SWBBuildService"
  for n in xcodebuild xctest XCTestAgent swift-build swift-frontend clang xctrace; do
    check "  the gate looks for $n" grep -q -e "^process_clear=$n\$" -e "^active_process=$n " "$T/out"
  done
  ACTIVE_WORK_PROCESSES="xcodebuild SWBBuildService" "$S/active-work-gate" >"$T/out" 2>&1
  check "  with its name in ACTIVE_WORK_PROCESSES it is work again: BUSY" is "$?" 10
  kill "$sl"
  wait "$sl" 2>/dev/null
  ln -s /bin/sleep "$T/bin/xctrace"
  "$T/bin/xctrace" 30 &
  sl=$!
  sleep 0.5
  "$S/active-work-gate" >"$T/out" 2>&1
  check "by default, a recording of xctrace is work that runs: BUSY" is "$?" 10
  check "  the gate names it, with its process" has "$T/out" "^active_process=xctrace pids=\(.* \)*$sl "
  mkdir -p "$T/roots/shared"
  echo "made by satellites setup" >"$T/roots/shared/.satellites-root"
  mkdd "$T/roots/shared/build-old" && old "$T/roots/shared"
  DERIVED_DATA_ROOT=$T/roots/shared "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a round of the automatic cleanup is skipped while xctrace records (exit 0)" is "$?" 0
  check "  it names the process" has "$T/out" "^skipped: a build or a test is running (.*xctrace.*); nothing was looked at"
  check "  nothing was deleted" [ -d "$T/roots/shared/build-old/Build" ]
  kill "$sl"
  wait "$sl" 2>/dev/null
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
  : >"$STUB_STATE/calls"
  TEST_WORKERS_MAX=2 "$S/xcodebuild-lock" test -scheme App3 -maximum-parallel-testing-workers 0 \
    -maximum-concurrent-test-simulator-destinations 0 >"$T/out" 2>&1
  check "0 workers and 0 destinations do not get past the cap" has "$STUB_STATE/calls" \
    "test -scheme App3 -maximum-parallel-testing-workers 2 -maximum-concurrent-test-simulator-destinations 1$"
  : >"$STUB_STATE/calls"
  TEST_WORKERS_MAX=2 "$S/xcodebuild-lock" test -scheme App4 -parallel-testing-worker-count auto \
    -maximum-concurrent-test-simulator-destinations 99999999999999999999 >"$T/out" 2>&1
  check "a word, or a number too long to compare, becomes the cap too" has "$STUB_STATE/calls" \
    "test -scheme App4 -parallel-testing-worker-count 2 -maximum-concurrent-test-simulator-destinations 1$"
  : >"$STUB_STATE/calls"
  TEST_WORKERS_MAX=3 "$S/xcodebuild-lock" test -scheme App5 -parallel-testing-worker-count 1 >"$T/out" 2>&1
  check "a worker count under the cap is kept" has "$STUB_STATE/calls" "test -scheme App5 -parallel-testing-worker-count 1 -maximum-concurrent"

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

# --status only looks: it makes no lock folder and no slot file, also through `satellites status`.
test_heavy_slot_status() {
  new_env heavy_slot_status
  local H=$HOME/.cache/satellites/heavy
  "$S/heavy-slot" --status >"$T/out" 2>&1
  check "--status exits 0 before any slot was used" is "$?" 0
  check "  it shows a slot that was never used as free" has "$T/out" "slot 1 (always open): free"
  check "  it made no state folder" [ ! -e "$HOME/.cache/satellites" ]
  mkdir -p "$H"
  "$S/heavy-slot" --status >"$T/out" 2>&1
  check "with a lock folder there, --status makes no slot file" is "$(ls -A "$H")" ""
  "$S/setup" --status >"$T/out" 2>&1
  check "satellites status shows the slots" has "$T/out" "heavy slot 1 (always open): free"
  check "  and makes no slot file either" is "$(ls -A "$H")" ""
  HEAVY_MAX=1 "$S/heavy-slot" -- true >"$T/out" 2>&1
  check "a run makes the slot file" [ -f "$H/slot1" ]
  HEAVY_MAX=1 "$S/heavy-slot" --status >"$T/out" 2>&1
  check "a slot file that nothing holds is free" has "$T/out" "slot 1 (always open): free"
  "$S/heavy-slot" --status --more >"$T/out" 2>&1
  check "--status with another option is a usage error (exit 64)" is "$?" 64

  # A lock folder that cannot be written is no busy slot: heavy-slot says so and ends at once.
  rm -f "$H"/slot* "$H/last-start" "$H/start.lock"
  chmod 500 "$H"
  local t0=$SECONDS
  HEAVY_WAIT_MAX=30 "$S/heavy-slot" -- sh -c 'echo ran >"$0"' "$T/ran-readonly" >"$T/out" 2>&1
  check "a lock folder that cannot be written: heavy-slot fails (exit 73)" is "$?" 73
  check "  at once, not after the longest wait" [ $((SECONDS - t0)) -lt 15 ]
  check "  it says why, and names the folder" has "$T/out" "^heavy-slot: cannot write the lock folder $H"
  check "  it does not call that a normal wait" hasnt "$T/out" "this is normal"
  check "  the command did not run" [ ! -e "$T/ran-readonly" ]
  chmod 700 "$H"
  : >"$T/file"
  HEAVY_DIR=$T/file/locks HEAVY_WAIT_MAX=30 "$S/heavy-slot" -- true >"$T/out" 2>&1
  check "a lock folder that cannot be made: the same (exit 73)" is "$?" 73
  check "  with the reason" has "$T/out" "^heavy-slot: cannot make the lock folder $T/file/locks"
}

# The start rule: slots up to HEAVY_MIN open whatever the readings say; a slot above them opens
# only while the load, the compressed memory and the kernel's pressure level leave room. Swap in
# use is shown, but does not count: macOS keeps it long after the pressure has passed.
test_heavy_slot_room() {
  new_env heavy_slot_room
  local gb=1073741824 bg calm="vm.loadavg={ 1.00 1.00 1.00 }" normal="kern.memorystatus_vm_pressure_level=1"
  local noswap="vm.swapusage=total = 8192.00M  used = 0.00M  free = 8192.00M  (encrypted)"
  export HEAVY_MIN=1 HEAVY_MAX=2 HEAVY_GAP=0 HEAVY_WAIT_MAX=0
  mac() { readings hw.ncpu=8 "hw.memsize=$((16 * gb))" "$@"; } # 8 cores, 16 GB: room up to load 8 and 4 GB compressed
  mac "vm.loadavg={ 20.00 9.00 5.00 }" "vm.compressor_bytes_used=$gb" "$normal" "$noswap"
  "$S/heavy-slot" --status >"$T/status" 2>&1
  check "--status says that there is no room, with the readings" has "$T/status" \
    "^room now: no (load 20.00 of 8 allowed; compressed memory 1 of 4 GB allowed; memory pressure normal; swap in use 0.0 GB, not counted)"
  "$S/heavy-slot" -- true >"$T/out" 2>&1
  check "a slot up to HEAVY_MIN opens without room (exit 0)" is "$?" 0
  "$S/heavy-slot" -- sh -c 'echo $$ >"$0"; while [ ! -e "$1" ]; do sleep 0.1; done' "$T/pid" "$T/release" >"$T/bg" 2>&1 &
  bg=$!
  waitfor "$T/pid" # this job holds slot 1: the next one needs slot 2
  "$S/heavy-slot" -- sh -c 'echo ran >"$0"' "$T/ran-load" >"$T/out" 2>&1
  check "load above the number of cores: the slot above HEAVY_MIN stays closed (exit 75)" is "$?" 75
  check "  the command did not run" [ ! -e "$T/ran-load" ]
  mac "$calm" "vm.compressor_bytes_used=$((5 * gb))" "$normal" "$noswap"
  "$S/heavy-slot" -- sh -c 'echo ran >"$0"' "$T/ran-memory" >"$T/out" 2>&1
  check "compressed memory above RAM / HEAVY_MEM_DIVISOR: it stays closed (exit 75)" is "$?" 75
  check "  the command did not run" [ ! -e "$T/ran-memory" ]
  HEAVY_MEM_DIVISOR=2 "$S/heavy-slot" -- true >"$T/out" 2>&1
  check "  with HEAVY_MEM_DIVISOR=2 the same reading leaves room (exit 0)" is "$?" 0
  # The kernel's "warning" closes the slot, with or without swap in use.
  mac "$calm" "vm.compressor_bytes_used=$((3 * gb))" kern.memorystatus_vm_pressure_level=2 \
    "vm.swapusage=total = 8192.00M  used = 7066.00M  free = 1126.00M  (encrypted)"
  "$S/heavy-slot" --status >"$T/status" 2>&1
  check "16 GB of RAM, 3 GB compressed, 6.9 GB of swap in use, pressure level warning: no room" has "$T/status" \
    "^room now: no (load 1.00 of 8 allowed; compressed memory 3 of 4 GB allowed; memory pressure warning; swap in use 6.9 GB, not counted)"
  "$S/heavy-slot" -- sh -c 'echo ran >"$0"' "$T/ran-swap-warning" >"$T/out" 2>&1
  check "  it stays closed (exit 75)" is "$?" 75
  check "  the command did not run" [ ! -e "$T/ran-swap-warning" ]
  mac "$calm" "vm.compressor_bytes_used=$gb" kern.memorystatus_vm_pressure_level=2 "$noswap"
  "$S/heavy-slot" -- sh -c 'echo ran >"$0"' "$T/ran-warning" >"$T/out" 2>&1
  check "the kernel's pressure level is warning, without swap: it stays closed (exit 75)" is "$?" 75
  check "  the command did not run" [ ! -e "$T/ran-warning" ]
  # A quiet Mac that still holds swap from earlier pressure has room.
  mac "$calm" "vm.compressor_bytes_used=$gb" "$normal" "vm.swapusage=total = 9216.00M  used = 8090.00M  free = 1126.00M  (encrypted)"
  "$S/heavy-slot" --status >"$T/status" 2>&1
  check "16 GB of RAM, 1 GB compressed, 7.9 GB of old swap in use, pressure level normal: room" has "$T/status" \
    "^room now: yes (load 1.00 of 8 allowed; compressed memory 1 of 4 GB allowed; memory pressure normal; swap in use 7.9 GB, not counted)"
  "$S/heavy-slot" -- sh -c 'echo ran >"$0"' "$T/ran-old-swap" >"$T/out" 2>&1
  check "  the slot above HEAVY_MIN opens (exit 0)" is "$?" 0
  check "  the command ran" [ -e "$T/ran-old-swap" ]
  mac "$calm" vm.compressor_bytes_used= "$normal" "$noswap"
  "$S/heavy-slot" -- sh -c 'echo ran >"$0"' "$T/ran-unread" >"$T/out" 2>&1
  check "a reading that cannot be read counts as no room (exit 75)" is "$?" 75
  "$S/heavy-slot" --status >"$T/status" 2>&1
  check "  --status says so" has "$T/status" "^room now: no (the readings could not be read)"
  mac "$calm" "vm.compressor_bytes_used=$gb" "$normal" vm.swapusage=
  "$S/heavy-slot" --status >"$T/status" 2>&1
  check "swap that cannot be read closes nothing: --status shows it as unknown" has "$T/status" \
    "^room now: yes (.*; swap in use unknown, not counted)"
  mac "vm.loadavg={ 8.00 8.00 8.00 }" "vm.compressor_bytes_used=$((4 * gb))" "$normal" \
    "vm.swapusage=total = 8192.00M  used = 1024.00M  free = 7168.00M  (encrypted)"
  "$S/heavy-slot" --status >"$T/status" 2>&1
  check "load at the number of cores, and compressed memory at the line, still leave room" has "$T/status" \
    "^room now: yes (load 8.00 of 8 allowed; compressed memory 4 of 4 GB allowed; memory pressure normal; swap in use 1.0 GB, not counted)"
  "$S/heavy-slot" -- sh -c 'echo ran >"$0"' "$T/ran-room" >"$T/out" 2>&1
  check "with room, the slot above HEAVY_MIN opens (exit 0)" is "$?" 0
  check "  the command ran" [ -e "$T/ran-room" ]
  touch "$T/release"
  wait "$bg"
  unset HEAVY_MIN HEAVY_MAX HEAVY_GAP HEAVY_WAIT_MAX
}

# A heavy job needs free disk space: below HEAVY_MIN_FREE_GB (10 GB by default) no heavy job
# starts, not even in a slot up to HEAVY_MIN. It waits, as it waits for memory, and holds no slot
# meanwhile. The disk is the real one: the settings put the line above or below its free space.
test_heavy_slot_disk() {
  new_env heavy_slot_disk
  unset HEAVY_MIN_FREE_GB
  local H=$HOME/.cache/satellites/heavy bg low="[0-9]* GB free; heavy jobs start at 99999999 GB or more (HEAVY_MIN_FREE_GB)"
  export HEAVY_MIN=1 HEAVY_MAX=2 HEAVY_GAP=0 HEAVY_WAIT_MAX=0
  HEAVY_MIN_FREE_GB=99999999 "$S/heavy-slot" -- sh -c 'echo ran >"$0"' "$T/ran-low" >"$T/out" 2>&1
  check "below HEAVY_MIN_FREE_GB no heavy job starts, not even in slot 1 (exit 75)" is "$?" 75
  check "  the command did not run" [ ! -e "$T/ran-low" ]
  check "  the message says disk, with the reading and the line" has "$T/out" \
    "^heavy-slot: no slot within 0s: too little free disk space ($low); nothing ran$"
  HEALTH_STOP_FREE_GB=99999999 "$S/heavy-slot" --status >"$T/status" 2>&1
  check "without HEAVY_MIN_FREE_GB the line is 10 GB, whatever the STOP line of satellites health is" has "$T/status" \
    "^disk now: [a-z]* ([0-9]* GB free; heavy jobs start at 10 GB or more (HEAVY_MIN_FREE_GB))$"
  HEAVY_MIN_FREE_GB=0 HEALTH_STOP_FREE_GB=99999999 "$S/heavy-slot" -- sh -c 'echo ran >"$0"' "$T/ran-off" >"$T/out" 2>&1
  check "HEAVY_MIN_FREE_GB=0 switches the line off (exit 0)" is "$?" 0
  check "  the command ran" [ -e "$T/ran-off" ]
  HEAVY_MIN_FREE_GB=1 "$S/heavy-slot" -- sh -c 'echo ran >"$0"' "$T/ran-room" >"$T/out" 2>&1
  check "with free space above the line, the job starts (exit 0)" is "$?" 0
  check "  the command ran" [ -e "$T/ran-room" ]
  HEAVY_MIN_FREE_GB=lots "$S/heavy-slot" -- true >"$T/out" 2>&1
  check "a line that is not a whole number of GB is a bad setting (exit 64)" is "$?" 64

  HEAVY_WAIT_MAX=600 HEAVY_MIN_FREE_GB=99999999 "$S/heavy-slot" -- sh -c 'echo ran >"$0"' "$T/ran-wait" >"$T/wait" 2>&1 &
  bg=$!
  waitfor "$T/wait" "waiting for free disk space"
  check "a job that waits for disk space says so, with the free space, the line and the name of its setting" has "$T/wait" \
    "^heavy-slot: waiting for free disk space ($low)"
  check "  and what frees it" has "$T/wait" "Waiting alone does not free it: satellites cleanup"
  check "  and how to start the job anyway" has "$T/wait" "set HEAVY_MIN_FREE_GB lower (0 switches the line off)"
  check "  it does not call that wait normal" hasnt "$T/wait" "this is normal"
  HEAVY_MIN_FREE_GB=0 "$S/heavy-slot" -- true >"$T/out" 2>&1
  check "  it holds no slot while it waits: slot 1 is free for another job (exit 0)" is "$?" 0
  kill "$bg" 2>/dev/null
  wait "$bg" 2>/dev/null
  check "  the waiting command never ran" [ ! -e "$T/ran-wait" ]

  HEAVY_MIN_FREE_GB=99999999 "$S/heavy-slot" --status >"$T/status" 2>&1
  check "--status shows the disk reading and the line" has "$T/status" "^disk now: no ($low)$"
  HEAVY_MIN_FREE_GB=0 "$S/heavy-slot" --status >"$T/status" 2>&1
  check "  and when the line is off" has "$T/status" "^disk now: not checked (HEAVY_MIN_FREE_GB=0)$"
  rm -rf "$H"
  HEAVY_MIN_FREE_GB=99999999 "$S/setup" --status >"$T/out" 2>&1
  check "satellites status shows it, also before any heavy slot was used" has "$T/out" "^heavy disk now: no ($low)$"
  check "  and makes no lock folder" [ ! -e "$H" ]
  # The line is on by default, so it changes what an update does: the CHANGELOG says so where a
  # person who updates looks, not only among the new features.
  check "the CHANGELOG names the line among the things to know after an update" test -n \
    "$(awk '/^## \[/ { n++ } n == 1 && /^After you update/ { on = 1 } n == 1 && /^### / { on = 0 } on' "$REPO/CHANGELOG.md" | grep 'HEAVY_MIN_FREE_GB')"
  unset HEAVY_MIN_FREE_GB
  unset HEAVY_MIN HEAVY_MAX HEAVY_GAP HEAVY_WAIT_MAX
}

# A build lock that cannot work must not stop every build of the user: xcodebuild runs without
# the lock, after one warning line.
test_build_lock_unavailable() {
  new_env build_lock_unavailable
  export XCODEBUILD_REAL=$STUBS/xcodebuild-real TEST_WORKERS_MAX=2
  : >"$T/file" # a file where the lock folder would be made
  BUILD_LOCK_DIR=$T/file/locks "$S/xcodebuild-lock" build -scheme NoFolder >"$T/out" 2>"$T/err"
  check "a lock folder that cannot be made: the build still runs (exit 0)" is "$?" 0
  check "  xcodebuild ran" has "$STUB_STATE/calls" "xcodebuild-real build -scheme NoFolder$"
  check "  after one warning line" is "$(wc -l <"$T/err" | tr -d ' ')" 1
  check "  which says that the build runs without the lock, and why" has "$T/err" \
    "^xcodebuild: the Satellites build lock is unavailable (cannot make $T/file/locks); running xcodebuild without it"
  mkdir "$T/locks" && chmod 500 "$T/locks"
  BUILD_LOCK_DIR=$T/locks "$S/xcodebuild-lock" build -scheme NoWrite >"$T/out" 2>"$T/err"
  check "a lock folder that cannot be written: the build still runs (exit 0)" is "$?" 0
  check "  xcodebuild ran" has "$STUB_STATE/calls" "xcodebuild-real build -scheme NoWrite$"
  check "  after one warning line" is "$(wc -l <"$T/err" | tr -d ' ')" 1
  chmod 700 "$T/locks"
  mkdir "$T/nopython"
  printf '#!/bin/sh\nexit 127\n' >"$T/nopython/python3" && chmod +x "$T/nopython/python3"
  PATH="$T/nopython:$PATH" "$S/xcodebuild-lock" test -scheme NoPython -parallel-testing-worker-count 8 >"$T/out" 2>"$T/err"
  check "without a python3 that can take the lock: the test run still runs (exit 0)" is "$?" 0
  check "  with the cap on test workers" has "$STUB_STATE/calls" \
    "xcodebuild-real test -scheme NoPython -parallel-testing-worker-count 2 -maximum-concurrent-test-simulator-destinations 1$"
  check "  after one warning line" is "$(wc -l <"$T/err" | tr -d ' ')" 1
  check "  which names python3" has "$T/err" "^xcodebuild: the Satellites build lock is unavailable (cannot lock .*python3.*); running xcodebuild without it"
  printf '#!/bin/sh\nexit 3\n' >"$T/real3" && chmod +x "$T/real3"
  XCODEBUILD_REAL=$T/real3 BUILD_LOCK_DIR=$T/file/locks "$S/xcodebuild-lock" build >"$T/out" 2>"$T/err"
  check "the exit code is xcodebuild's own" is "$?" 3
  # The lock script without the file that it loads its settings from (a broken install).
  mkdir "$T/alone" && cp "$S/xcodebuild-lock" "$T/alone/"
  "$T/alone/xcodebuild-lock" build -scheme NoLib >"$T/out" 2>"$T/err"
  check "a lock script whose lib folder is gone: the build still runs (exit 0)" is "$?" 0
  check "  xcodebuild ran" has "$STUB_STATE/calls" "xcodebuild-real build -scheme NoLib$"
  check "  after one warning line" is "$(wc -l <"$T/err" | tr -d ' ')" 1
  check "none of these builds recorded a build slot as taken" [ ! -e "$HOME/.cache/satellites/build-lock/slot1.info" ]
}

# Without settings the limits follow the Mac's memory: the rows of the table in
# docs/13-sizing-the-mac.md. The build slots are seen at work: with one build held, a second
# build finds no slot (exit 75) or runs (exit 0).
test_limits_by_ram() {
  new_env limits_by_ram
  export XCODEBUILD_REAL=$STUBS/xcodebuild-real
  local ram min max second workers limit comp bg
  while read -r ram min max second workers limit comp; do
    readings "hw.memsize=$((ram * 1073741824))"
    "$S/heavy-slot" --status >"$T/out" 2>&1
    check "$ram GB of RAM: $min always-open heavy slot(s), $max at most" is \
      "$(grep -c '^slot [0-9]* (always open)' "$T/out") of $(grep -c '^slot ' "$T/out")" "$min of $max"
    : >"$STUB_STATE/calls"
    "$S/xcodebuild-lock" test -scheme App >"$T/out" 2>&1
    check "  $workers test worker(s) for a test run" has "$STUB_STATE/calls" "test -scheme App -maximum-parallel-testing-workers $workers "
    STUB_HOLD=$T/release-$ram "$S/xcodebuild-lock" build -scheme Held >"$T/bg" 2>&1 &
    bg=$!
    waitfor "$STUB_STATE/calls" "xcodebuild-real build -scheme Held"
    BUILD_LOCK_WAIT_MAX=0 "$S/xcodebuild-lock" build -scheme Second >"$T/out" 2>&1
    check "  with one build held, a second build exits $second (75: the only build slot is taken)" is "$?" "$second"
    touch "$T/release-$ram"
    wait "$bg"
    printf '{"ram_mb": %s}' "$((ram * 1024))" >"$T/table.json"
    MEMGUARD_TEST_TABLE=$T/table.json "$S/memguard" --check >"$T/out" 2>&1
    check "  memguard's lines: one process over $limit MB, compressed memory over $comp MB" has "$T/out" \
      "limit $limit MB, .* compressed $comp MB$"
  done <<EOF
8 1 2 75 1 2730 4096
16 1 2 75 1 5461 8192
24 1 2 75 1 8192 12288
32 2 3 75 2 10922 16384
48 2 3 0 2 16384 24576
64 2 4 0 2 21845 32768
96 2 4 0 2 32768 49152
EOF
}

test_capped_run() {
  new_env capped_run
  local t0=$SECONDS
  "$S/capped-run" --time 1 -- sleep 30 >"$T/out" 2>&1
  check "time limit: exit 124" is "$?" 124
  check "time limit: no traceback (EPERM on an unreaped child)" hasnt "$T/out" Traceback
  check "time limit: fast" [ $((SECONDS - t0)) -lt 25 ]
  "$S/capped-run" --time 0.5 -- sleep 1.9 >"$T/out" 2>&1
  check "a command that ends after its time limit, but before the next look at it, still exits 124, not 0" is "$?" 124
  "$S/capped-run" --time 2 -- sleep 0.3 >"$T/out" 2>&1
  check "a command that ends inside its time limit exits 0" is "$?" 0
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
    check "bad option '$bad' exits 64" is "$?" 64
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

# The registry of process groups can become unreadable while a job runs. capped-run then no
# longer knows the groups of the wrappers inside its job. It must not fall back to "only my
# own command": it counts and stops every process that its command started (found by parent
# pid), says so, and touches nothing else.
test_capped_run_unreadable_registry() {
  new_env capped_run_unreadable_registry
  local G=$HOME/.cache/satellites/groups cr other t0 mode
  # A worker below an inner wrapper: it reports its pid, waits for a go, then takes 300 MB.
  local worker='import os, sys, time
open(sys.argv[1], "w").write(str(os.getpid()))
while not os.path.exists(sys.argv[2]):
    time.sleep(0.1)
b = b"x" * (300 << 20)
time.sleep(40)'
  sleep 300 &
  other=$! # a process of this user that no wrapper started
  for mode in 000 300; do
    rm -f "$T/worker.pid" "$T/go"
    t0=$SECONDS
    "$S/capped-run" --mem 150M --time 60 --grace 2 -- "$S/capped-run" --mem 10G --time 60 -- \
      python3 -c "$worker" "$T/worker.pid" "$T/go" >"$T/out" 2>&1 &
    cr=$!
    waitfor "$T/worker.pid" # both wrappers have registered their groups by now
    chmod "$mode" "$G"
    touch "$T/go"
    wait "$cr"
    check "registry mode $mode during the run: the outer memory limit still counts the inner wrapper's worker (125)" is "$?" 125
    chmod 700 "$G"
    check "  quickly, not when the worker ends by itself" [ $((SECONDS - t0)) -lt 30 ]
    check "  the worker is stopped" gone "$(cat "$T/worker.pid")"
    check "  capped-run says that it cannot read the group records" has "$T/out" "capped-run: cannot read the group records"
    check "  and what it does instead" has "$T/out" "every process that its command started"
    check "  it names the limit that it enforced" has "$T/out" "memory limit"
  done
  check "a process that no wrapper started was never signalled" alive "$other"
  # The time limit and the end of the command stop the same processes.
  rm -f "$T/worker.pid"
  "$S/capped-run" --time 60 --grace 1 -- sh -c 'sleep 60 & echo $! >"$0"; while [ ! -e "$1" ]; do sleep 0.1; done' \
    "$T/worker.pid" "$T/done" >"$T/out" 2>&1 &
  cr=$!
  waitfor "$T/worker.pid"
  chmod 000 "$G"
  touch "$T/done"
  wait "$cr"
  check "registry unreadable when the command ends: capped-run exits with the command's code (0)" is "$?" 0
  chmod 700 "$G"
  sleep 0.5
  check "  what the command left running in its group is still stopped" gone "$(cat "$T/worker.pid")"
  check "the process that no wrapper started still runs" alive "$other"
  kill "$other" 2>/dev/null
  wait "$other" 2>/dev/null
}

# A wrapper that starts with hangups ignored (under nohup, as a background launcher starts it)
# keeps them ignored: the job outlives the terminal that started it, and job-sim keeps its
# simulator. Without nohup a hangup still stops the job.
test_nohup_keeps_jobs() {
  new_env nohup_keeps_jobs
  local w helper job='echo $$ >"$0"; exec sleep 60'
  # The tests may run with hangups ignored themselves: this starts a command with the default again.
  hup_default() { exec python3 -c 'import os, signal, sys
signal.signal(signal.SIGHUP, signal.SIG_DFL)
os.execv(sys.argv[1], sys.argv[1:])' "$@"; }
  nohup "$S/capped-run" --time 60 --grace 1 -- sh -c "$job" "$T/pid1" >"$T/out1" 2>&1 &
  w=$!
  waitfor "$T/pid1"
  kill -HUP "$w"
  sleep 2.5 # capped-run looks at its command every 2 seconds
  check "capped-run under nohup: a hangup does not stop it" alive "$w"
  check "  its command still runs" alive "$(cat "$T/pid1")"
  check "  it does not say that it stops anything" hasnt "$T/out1" "stopping"
  kill -TERM "$w"
  wait "$w"
  check "  TERM still stops it (exit 143)" is "$?" 143
  check "  and its command" gone "$(cat "$T/pid1")"
  (hup_default "$S/capped-run" --time 60 --grace 1 -- sh -c "$job" "$T/pid2" >"$T/out2" 2>&1) &
  w=$!
  waitfor "$T/pid2"
  kill -HUP "$w"
  wait "$w"
  check "capped-run without nohup: a hangup stops it, as before (exit 129)" is "$?" 129
  check "  and its command" gone "$(cat "$T/pid2")"

  JOB_SIM_GRACE=1 nohup "$S/job-sim" run nh -- sh -c "$job" "$T/pid3" >"$T/out3" 2>&1 &
  w=$!
  waitfor "$T/pid3"
  kill -HUP "$w"
  sleep 1.5 # job-sim looks at its command once a second
  check "job-sim under nohup: a hangup does not stop it" alive "$w"
  check "  its job still runs" alive "$(cat "$T/pid3")"
  check "  its simulator is not deleted" hasnt "$STUB_STATE/calls" "simctl delete"
  kill -TERM "$w"
  wait "$w"
  check "  TERM still ends the job (exit 143)" is "$?" 143
  check "  and deletes the simulator" has "$T/out3" "deleted job-sim-nh-"
  (JOB_SIM_GRACE=1 hup_default "$S/job-sim" run hup -- sh -c "$job" "$T/pid4" >"$T/out4" 2>&1) &
  w=$!
  waitfor "$T/pid4"
  kill -HUP "$w"
  wait "$w"
  check "job-sim without nohup: a hangup ends the job, as before (exit 129)" is "$?" 129
  check "  and deletes the simulator" has "$T/out4" "deleted job-sim-hup-"

  # The time-limit helper of the shell scripts (sat_timeout: test-change runs its builds under it).
  # shellcheck disable=SC2016 # the variables are for the shell that nohup starts
  nohup bash -c '. "$1/scripts/lib/config.sh"; sat_timeout 60 sh -c "$2" "$3"; echo "$?" >"$4"' _ \
    "$REPO" "$job" "$T/pid5" "$T/rc5" >"$T/out5" 2>&1 &
  waitfor "$T/pid5"
  helper=$(ps -o ppid= -p "$(cat "$T/pid5")" | tr -d ' ')
  kill -HUP "$helper"
  sleep 1
  check "sat_timeout under nohup: a hangup does not stop it" alive "$helper"
  check "  its command still runs" alive "$(cat "$T/pid5")"
  kill -TERM "$helper"
  waitfor "$T/rc5"
  check "  TERM still stops it (exit 143)" is "$(cat "$T/rc5")" 143
  check "  and its command" gone "$(cat "$T/pid5")"
  wait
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

  # A wrapper chooses the groups of its job, then ends them. The record that proved a group
  # when it was chosen goes with it to the signal: a group id that belongs to another job by
  # then (its group ended, and the id was taken again) is never signalled.
  python3 - "$REPO" "$T/pid-c" >"$T/out-c" 2>&1 <<'EOF'
import os, subprocess, sys, time
sys.path.insert(0, os.path.join(sys.argv[1], "scripts", "lib"))
import satlib
g = subprocess.Popen(["sh", "-c", 'echo $$ >"$0"; exec sleep 60', sys.argv[2]], start_new_session=True)
while not (os.path.exists(sys.argv[2]) and open(sys.argv[2]).read().strip()):
    time.sleep(0.05)
time.sleep(0.2)  # after the exec
mine = satlib.job_id()
satlib.register_group(g.pid, "mine", mine)
chosen = satlib.subtree_proofs(mine)  # what a wrapper does first
print("chosen:", sorted(chosen) == [g.pid])
# Between that choice and the signal, the id is another job's: a record that proves the same id
# for that job (here for the same process, so that it is a proven record).
path = os.path.join(satlib.GROUPS_DIR, str(g.pid))
start = open(path).read().split()[:3]
with open(path, "w") as f:
    f.write(" ".join(start) + " otherjob - someone else\n")
print("other job proven:", satlib.subtree_proofs("otherjob") != {})
real, sent = os.killpg, []
def spy(pgid, sig):
    if sig:
        sent.append(int(sig))
    return real(pgid, sig)
os.killpg = spy
print("ended" if satlib.end_groups(chosen, 0.5) else "not proven", sent)
EOF
  check "the fixture: the wrapper chose its group" has "$T/out-c" "^chosen: True$"
  check "  and the id is proven for another job by the time of the signal" has "$T/out-c" "^other job proven: True$"
  check "a group id that passed to another job after it was chosen: no signal is sent" has "$T/out-c" "^not proven \[\]$"
  check "  it says why" has "$T/out-c" "is no longer proven"
  check "  the other job's process still runs" alive "$(cat "$T/pid-c")"
  kill -9 "$(cat "$T/pid-c")" 2>/dev/null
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
    check "groups folder mode $mode: job-sim delete deletes nothing, and says that a check could not run (exit 20)" is "$?" 20
    check "  it says which" has "$T/out" "^job-sim: a check could not run (the process list or the group records cannot be read); nothing was deleted$"
    "$S/dev-cleanup" --json --only simulators >"$T/report.json" 2>/dev/null
    check "  the report agrees: not safe to delete" is "$(jget "$T/report.json" "it['$JOB']['safe_to_delete']")" false
    chmod 700 "$G"
  done
  check "nothing was deleted" hasnt "$STUB_STATE/calls" "simctl delete"
  "$S/job-sim" delete "$JOB" --apply >"$T/out" 2>&1
  check "once the registry can be read, the delete works" has "$STUB_STATE/calls" "simctl delete $JOB"

  # The files that a wrapper makes in the registry are new files, made exclusively: a file that
  # is there under the name it would take is never opened, emptied, replaced or removed, and a
  # symlink there is never followed.
  echo "keep me" >"$T/target"
  python3 - "$REPO" "$T/target" >"$T/out" 2>&1 <<'EOF'
import os, subprocess, sys
sys.path.insert(0, os.path.join(sys.argv[1], "scripts", "lib"))
import satlib
names = iter(["aaaaaaaa"] * 4)
real = satlib.secrets.token_hex
satlib.secrets.token_hex = lambda n=None: next(names, None) or real(n)
os.makedirs(satlib.GROUPS_DIR, exist_ok=True)
p = subprocess.Popen(["sleep", "30"], start_new_session=True)
# The names that a wrapper takes, or took in an earlier version: with and without a random part.
G, me = satlib.GROUPS_DIR, os.getpid()
files = [os.path.join(G, n) for n in (f".probe.{me}", f".probe.{me}.aaaaaaaa")]
links = [os.path.join(G, n) for n in (f".{p.pid}.{me}", f".{p.pid}.{me}.aaaaaaaa")]
for path in files:
    with open(path, "w") as f:
        f.write("someone's file\n")
for path in links:
    os.symlink(sys.argv[2], path)
try:
    satlib.groups_ready()
    print("registered:", satlib.register_group(p.pid, "test", satlib.job_id()))
except OSError as e:
    print("failed:", e)
print("files kept:", [os.path.isfile(path) and open(path).read().strip() for path in files])
print("links kept:", [os.path.islink(path) for path in links])
print("target:", open(sys.argv[2]).read().strip())
print("record:", os.path.isfile(os.path.join(G, str(p.pid))))
p.kill()
p.wait()
EOF
  check "a file under the name of a wrapper's probe file is left as it was" has "$T/out" "^files kept: \[\"someone's file\", \"someone's file\"\]$"
  check "  and the wrapper can still record its group" has "$T/out" "^registered: True$"
  check "a symlink under the name of a record's first copy is not followed: its target is unchanged" has "$T/out" "^target: keep me$"
  check "  it is still there" has "$T/out" "^links kept: \[True, True\]$"
  check "  and the record is written" has "$T/out" "^record: True$"
  check "no traceback" hasnt "$T/out" Traceback
}

# A wrapper that cannot record its command's process group does not run the command: no outer
# wrapper could count or stop that group, and the memory guard could not act on it.
test_registration_required() {
  new_env registration_required
  mkdir -p "$HOME/.cache/satellites" "$T/app/bin"
  : >"$HOME/.cache/satellites/groups" # a file where the folder of the records must be
  "$S/capped-run" --time 10 -- sh -c 'echo ran >"$0"' "$T/ran1" >"$T/out" 2>&1
  check "capped-run cannot record the process group: exit 125, not 0" is "$?" 125
  check "  it says why" has "$T/out" "cannot record the process group"
  check "  the command never ran" [ ! -e "$T/ran1" ]
  "$S/job-sim" run r1 -- sh -c 'echo ran >"$0"' "$T/ran2" >"$T/out" 2>&1
  check "job-sim run cannot record the process group: it fails" [ "$?" -ne 0 ]
  check "  it says why" has "$T/out" "cannot record the process group"
  check "  the command never ran" [ ! -e "$T/ran2" ]
  check "  no simulator was created" hasnt "$STUB_STATE/calls" "simctl create"
  printf '#!/bin/sh\necho "xcodebuild $*" >>"$STUB_STATE/calls"\n' >"$T/app/bin/xcodebuild"
  chmod +x "$T/app/bin/xcodebuild"
  (cd "$T/app" && PATH="$T/app/bin:$PATH" TEST_CHANGE_BUILD_TIMEOUT=15 "$S/test-change" --sim "$OTHER" --scheme App --derived-data "$T/dd" >"$T/out" 2>&1)
  check "test-change cannot record the build's process group: the build fails (exit 1)" is "$?" 1
  check "  it says why" has "$T/out" "cannot record the process group"
  check "  the build never ran" hasnt "$STUB_STATE/calls" "xcodebuild build-for-testing"
  rm "$HOME/.cache/satellites/groups"

  # The record cannot be written after the command has started (a full disk, say): the command
  # is stopped at once and reaped; it is never left to run without a record.
  python3 - "$S/capped-run" >"$T/out" 2>&1 <<'EOF'
import importlib.machinery, importlib.util, os, sys
loader = importlib.machinery.SourceFileLoader("capped_run", sys.argv[1])
mod = importlib.util.module_from_spec(importlib.util.spec_from_loader("capped_run", loader))
loader.exec_module(mod)
def full_disk(_pgid, _label, _job):
    raise OSError(28, "No space left on device")
mod.satlib.register_group = full_disk
real, started = mod.subprocess.Popen, []
def spy(*args, **kwargs):
    started.append(real(*args, **kwargs))
    return started[-1]
mod.subprocess.Popen = spy
try:
    rc = mod.main(["--time", "60", "--grace", "1", "--", "sleep", "60"])
except BaseException as e:
    rc = f"raised {type(e).__name__}"
print("exit", rc)
print("reaped" if started and started[0].returncode is not None else "not reaped")
try:
    os.killpg(started[0].pid, 0)
    print("still runs")
    os.killpg(started[0].pid, 9)
except ProcessLookupError:
    print("gone")
EOF
  check "a record that cannot be written after the start: exit 125" has "$T/out" "^exit 125$"
  check "  it says why" has "$T/out" "cannot record the process group"
  check "  the command was stopped" has "$T/out" "^gone$"
  check "  and reaped" has "$T/out" "^reaped$"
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

  # xctest on a protected simulator is left alone, even in a registered group.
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

  # Rule 1 also respects the protected names (a terminal in the group).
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

  # Terminal apps are protected under the names of their processes, in any letter case: the
  # process of Ghostty is "ghostty", that of WezTerm "wezterm-gui", that of Alacritty "alacritty".
  local name n=600
  for name in ghostty wezterm-gui alacritty kitty iTerm2 terminal; do
    n=$((n + 10))
    memguard_table "{\"ram_mb\": 16384, \"level\": 1, \"compressed_mb\": 0, \"registered\": {\"$n\": [\"jobT\", \"capped-run sh\"]},
      \"processes\": [{\"pid\": $n, \"pgid\": $n, \"name\": \"$name\", \"mb\": 200}, {\"pid\": $((n + 1)), \"pgid\": $n, \"name\": \"xctest\", \"mb\": 6000}]}"
    check "a registered group that holds the terminal process $name is left alone" has "$T/memguard.log" "holds $name; left alone: xctest"
    check "  it would not be stopped" hasnt "$T/memguard.log" "WOULD STOP"
  done
  export MEMGUARD_PROTECT_NAMES=mytool
  memguard_table '{"ram_mb": 16384, "level": 1, "compressed_mb": 0, "registered": {"410": ["jobF", "capped-run t"]},
    "processes": [{"pid": 410, "pgid": 410, "name": "MyTool", "mb": 200}, {"pid": 411, "pgid": 410, "name": "xctest", "mb": 6000}]}'
  unset MEMGUARD_PROTECT_NAMES
  check "a name in MEMGUARD_PROTECT_NAMES matches in any letter case" has "$T/memguard.log" "holds MyTool; left alone: xctest (pid 411)"

  # A log path that is a folder: memguard could write no line. That is an error, not a quiet run.
  mkdir -p "$T/a-folder"
  MEMGUARD_LOG=$T/a-folder "$S/memguard" --once >"$T/out" 2>&1
  check "MEMGUARD_LOG that is a folder: memguard --once fails (exit 64)" is "$?" 64
  check "  it says why" has "$T/out" "^memguard: MEMGUARD_LOG is a folder ($T/a-folder)"
  MEMGUARD_LOG=$T/a-folder "$S/memguard" --check >"$T/out" 2>&1
  check "  memguard --check fails too, so setup does not install it like that (exit 64)" is "$?" 64

  # A log that cannot be written: --check says so and fails. Without its log, a guard in observe
  # mode leaves nothing to read.
  : >"$T/not-a-folder"
  : >"$T/read-only.log" && chmod 400 "$T/read-only.log"
  mkdir -p "$T/closed" && chmod 500 "$T/closed"
  local log why
  while IFS=$'\t' read -r log why; do
    MEMGUARD_LOG=$log "$S/memguard" --check >"$T/out" 2>&1
    check "MEMGUARD_LOG=${log#"$T"/}: memguard --check fails (exit 64)" is "$?" 64
    check "  it says that the log cannot be written, and why" has "$T/out" "^memguard: MEMGUARD_LOG cannot be written ($why)"
    check "  it does not say that the settings are OK" hasnt "$T/out" "settings OK"
    MEMGUARD_LOG=$log MEMGUARD_TEST_TABLE=$T/table.json "$S/memguard" --once >"$T/out" 2>"$T/err"
    check "  a run with that log says on stderr that it writes none" has "$T/err" "^memguard: cannot write its log $log"
  done <<EOF
$T/not-a-folder/memguard.log	$T/not-a-folder is not a folder that you can write
$T/read-only.log	$T/read-only.log is not a file that you can write
$T/closed/memguard.log	$T/closed is not a folder that you can write
$T/closed/deeper/memguard.log	$T/closed is not a folder that you can write
EOF
  check "  none of these made a file or a folder" [ ! -e "$T/closed/deeper" ] && check "  nor wrote the log" [ ! -s "$T/read-only.log" ]
  chmod 700 "$T/closed"
  MEMGUARD_LOG=$T/new-folder/memguard.log "$S/memguard" --check >"$T/out" 2>&1
  check "a log in a folder that can still be made: --check passes (exit 0)" is "$?" 0
  check "  and makes nothing" [ ! -e "$T/new-folder" ]
  config "PROTECTED_SIMS=$PROT\nMEMGUARD_LOG=$T/not-a-folder/memguard.log\n"
  "$S/setup" --agents memguard >"$T/out" 2>&1
  check "setup does not install a memguard whose log cannot be written (exit 1)" is "$?" 1
  check "  it says why" has "$T/out" "FAILED .*local.satellites.memguard: its settings are wrong (memguard: MEMGUARD_LOG cannot be written"
  check "  no LaunchAgent was loaded" hasnt "$STUB_STATE/calls" "launchctl bootstrap"
  config "PROTECTED_SIMS=$PROT\n"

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
  # The guard runs for weeks: an alert command that has ended must not stay behind as a zombie.
  printf '#!/bin/sh\necho $$ >"%s"\n' "$T/alert.pid" >"$T/alert"
  chmod +x "$T/alert"
  MEMGUARD_ALERT_CMD=$T/alert MEMGUARD_LIMIT_MB=300 MEMGUARD_COMP_MB=100000000 MEMGUARD_INTERVAL=0.5 \
    MEMGUARD_LOG=$T/observe.log "$S/memguard" >/dev/null 2>&1 &
  local mg=$!
  waitfor "$T/alert.pid"
  check "in observe mode the guard runs the alert command" [ -s "$T/alert.pid" ]
  local n=0
  while [ "$n" -lt 50 ] && [ -n "$(ps -o stat= -p "$(cat "$T/alert.pid")" 2>/dev/null)" ]; do
    sleep 0.2
    n=$((n + 1))
  done
  check "an alert command that has ended is reaped, not left as a zombie of the guard" is \
    "$(ps -o stat= -p "$(cat "$T/alert.pid")" 2>/dev/null | tr -d ' ')" ""
  check "  observe mode stopped nothing" alive "$(cat "$T/reg.pid")"
  kill "$mg" 2>/dev/null
  wait "$mg" 2>/dev/null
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

# memguard looks again right before each signal. What changed since the look that chose the
# target (the group's record, the process behind the pid, a protection) keeps it from the signal.
test_memguard_recheck() {
  new_env memguard_recheck
  local rule case
  mg() { # case rule -> runs the helper; its output goes to $T/out, memguard's log to $T/log
    config "PROTECTED_SIMS=$PROT\n"
    : >"$T/log"
    if [ "$2" = process ]; then
      MEMGUARD_LOG=$T/log MEMGUARD_LIMIT_MB=256 MEMGUARD_COMP_MB=100000000 \
        python3 "$REPO/tests/fixtures/memguard/recheck.py" "$REPO" "$1" process "$OTHER" >"$T/out" 2>&1
    else
      MEMGUARD_LOG=$T/log MEMGUARD_LIMIT_MB=100000000 MEMGUARD_GROUP_MIN_MB=64 \
        python3 "$REPO/tests/fixtures/memguard/recheck.py" "$REPO" "$1" job "$OTHER" >"$T/out" 2>&1
    fi
  }
  for rule in process job; do
    mg none "$rule"
    check "$rule rule, nothing changes before the signal: the registered work is stopped" has "$T/out" "^member: gone$"
    check "  the log says STOPPED" has "$T/log" "STOPPED: "
    for case in record protect; do
      mg "$case" "$rule"
      check "$rule rule, '$case' changes after the look that chose the target: no signal is sent" has "$T/out" "^signals: \[\]$"
      check "  the work still runs" has "$T/out" "^member: runs$"
      check "  the log says that it was not stopped" has "$T/log" "NOT STOPPED: "
      check "  and nothing went wrong in the check" hasnt "$T/log" "check failed"
    done
  done
  check "the log names the protection that came after the first look" has "$T/log" "names protected simulator $OTHER"
  mg reused process
  check "process rule, the pid is another process by the time of the signal: no signal is sent" has "$T/out" "^signals: \[\]$"
  check "  the log says why" has "$T/log" "NOT STOPPED: .*is another process now"
  mg joined job
  check "job rule, a group that names a protected simulator joins the job after the first look: no signal is sent" has "$T/out" "^signals: \[\]$"
  check "  the work still runs" has "$T/out" "^member: runs$"
  check "  the log says why" has "$T/log" "NOT STOPPED: .*names protected simulator $PROT"
  # The pressure rule acts on what the new readings say, not on those that chose the job.
  mg recovered job
  check "job rule, the memory pressure is over by the time of the signal: no signal is sent" has "$T/out" "^signals: \[\]$"
  check "  the work still runs" has "$T/out" "^member: runs$"
  check "  the log says why" has "$T/log" "NOT STOPPED: .*the Mac is no longer under memory pressure"
  mg shrunk job
  check "job rule, the job holds little memory by the time of the signal: no signal is sent" has "$T/out" "^signals: \[\]$"
  check "  the work still runs" has "$T/out" "^member: runs$"
  check "  the log says why" has "$T/log" "NOT STOPPED: .*its job is under"
}

# memguard stops whole process groups, and every group that it chose: the members of each one
# are taken before the first signal, so that a group whose only proof is a wrapper in another
# group is not lost when that wrapper is stopped first. A process that ended between two
# readings is no reason to leave a group alone.
test_memguard_groups() {
  new_env memguard_groups
  mg() { # case [limit MB] -> runs the helper; its output goes to $T/out, memguard's log to $T/log
    config "PROTECTED_SIMS=$PROT\n"
    : >"$T/log"
    MEMGUARD_LOG=$T/log MEMGUARD_LIMIT_MB=${2:-100000000} MEMGUARD_COMP_MB=100000000 MEMGUARD_GROUP_MIN_MB=64 \
      python3 "$REPO/tests/fixtures/memguard/groups.py" "$REPO" "$1" >"$T/out" 2>&1
  }
  mg leader 256
  check "a group leader over the limit, with a large child: memguard signals the process group, not one process" has "$T/out" \
    "^signals: \[('group', 'first', 9)\]$"
  check "  the leader is gone" has "$T/out" "^leader: gone$"
  check "  and so is its child, which held 300 MB" has "$T/out" "^child: gone$"
  check "  the log says STOPPED" has "$T/log" "STOPPED: "
  mg nested
  check "a wrapper that owns a second group whose leader has ended: memguard signals both groups of the job" has "$T/out" \
    "^signals: \[('group', 'first', 9), ('group', 'second', 9)\]$"
  check "  the wrapper is gone" has "$T/out" "^wrapper: gone$"
  check "  and so is the worker in the second group, which held the memory" has "$T/out" "^worker: gone$"
  check "  the log says STOPPED, without a group that was held back" has "$T/log" "STOPPED: job " && check "  (no NOT STOPPED)" hasnt "$T/log" "NOT STOPPED"
  mg exited 256
  check "a process of the group that ended between two readings is no reason to leave the group alone: it is stopped" has "$T/out" "^member: gone$"
  check "  the log does not call its arguments unreadable" hasnt "$T/log" "cannot be read"
  check "  the log says STOPPED" has "$T/log" "STOPPED: "
  check "nothing went wrong in a check" hasnt "$T/log" "check failed"
}

# ---------------------------------------------------------------- tests of changes

test_test_change_args() {
  new_env test_change
  local a
  for a in "--scheme" "--sim" "--workers" "--scheme X --sim $OTHER --workers 9" "--scheme X --sim $OTHER Foo/bar"; do
    # shellcheck disable=SC2086
    limit 10 "$S/test-change" $a >"$T/out" 2>&1
    check "'test-change $a' exits 64 at once" is "$?" 64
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

  # The number of test runners follows TEST_WORKERS_MAX and the Mac's memory, like the build lock.
  tc() { (cd "$T/app" && PATH="$T/app/bin:$PATH" "$S/test-change" --sim "$OTHER" --scheme App --no-build --derived-data "$T/dd" "$@" >"$T/out" 2>&1); }
  local ramgb
  ramgb=$(($(/usr/sbin/sysctl -n hw.memsize) / 1073741824))
  want=2
  [ "$ramgb" -ge 32 ] || want=1
  : >"$STUB_STATE/calls"
  tc
  check "without TEST_WORKERS_MAX the number of test runners follows RAM (${ramgb} GB -> $want)" has "$STUB_STATE/calls" "maximum-parallel-testing-workers $want$"
  : >"$STUB_STATE/calls"
  TEST_WORKERS_MAX=1 tc
  check "TEST_WORKERS_MAX=1 in the environment: 1 test runner" has "$STUB_STATE/calls" "maximum-parallel-testing-workers 1$"
  config "TEST_WORKERS_MAX=3\n"
  : >"$STUB_STATE/calls"
  tc
  check "TEST_WORKERS_MAX=3 in the config: 3 test runners" has "$STUB_STATE/calls" "maximum-parallel-testing-workers 3$"
  : >"$STUB_STATE/calls"
  tc --workers 4
  check "--workers above TEST_WORKERS_MAX is lowered to it" has "$STUB_STATE/calls" "maximum-parallel-testing-workers 3$"
  check "  and test-change says so" has "$T/out" "workers 4 is above the limit of 3"
  : >"$STUB_STATE/calls"
  tc --workers 1
  check "--workers under TEST_WORKERS_MAX is kept" has "$STUB_STATE/calls" "maximum-parallel-testing-workers 1$"
  : >"$STUB_STATE/calls"
  TEST_WORKERS_MAX=9 tc
  check "a bad TEST_WORKERS_MAX stops test-change (exit 64)" is "$?" 64
  check "  before any test runs" [ ! -s "$STUB_STATE/calls" ]
  rm "$HOME/.config/satellites/config"
}

# PROTECTED_SIMS is read again before the build and before every test run: a simulator that
# became protected, or a config that cannot be read again, stops test-change.
test_test_change_protection() {
  new_env test_change_protection
  local C=$HOME/.config/satellites/config
  config "PROTECTED_SIMS=$PROT\n"
  mkdir -p "$T/app/bin"
  # An xcodebuild that runs "$T/during-<action>", if it is there, while it "builds" or "tests".
  cat >"$T/app/bin/xcodebuild" <<EOF
#!/bin/sh
echo "xcodebuild \$*" >>"\$STUB_STATE/calls"
[ ! -x "$T/during-\$1" ] || "$T/during-\$1"
exit 0
EOF
  chmod +x "$T/app/bin/xcodebuild"
  tc() { (cd "$T/app" && PATH="$T/app/bin:$PATH" "$S/test-change" --sim "$OTHER" --scheme App --derived-data "$T/dd" "$@" >"$T/out" 2>&1); }
  printf '#!/bin/sh\nprintf "PROTECTED_SIMS=%%s,%%s\\n" "%s" "%s" >"%s"\n' "$PROT" "$OTHER" "$C" >"$T/during-build-for-testing"
  chmod +x "$T/during-build-for-testing"
  tc
  check "protected during the build: test-change stops (exit 64)" is "$?" 64
  check "  it says that the simulator is protected now" has "$T/out" "the simulator $OTHER is protected now"
  check "  the build ran" has "$STUB_STATE/calls" "xcodebuild build-for-testing"
  check "  no test ran on the simulator" hasnt "$STUB_STATE/calls" "test-without-building"
  rm "$T/during-build-for-testing"

  config "PROTECTED_SIMS=$PROT\n"
  : >"$STUB_STATE/calls"
  printf '#!/bin/sh\nprintf "PROTECTED_SIMS=%%s,%%s\\n" "%s" "%s" >"%s"\n' "$PROT" "$OTHER" "$C" >"$T/during-test-without-building"
  chmod +x "$T/during-test-without-building"
  tc --no-build SettingsHostedTests
  check "protected during the fast plan: test-change stops before the next run (exit 64)" is "$?" 64
  check "  only the fast plan ran" is "$(count "$STUB_STATE/calls" "test-without-building")" 1
  rm "$T/during-test-without-building"

  config "PROTECTED_SIMS=$PROT\n"
  : >"$STUB_STATE/calls"
  printf '#!/bin/sh\nchmod 000 "%s"\n' "$C" >"$T/during-build-for-testing"
  chmod +x "$T/during-build-for-testing"
  tc
  check "a config that cannot be read after the build: test-change stops (exit 64)" is "$?" 64
  check "  it says why" has "$T/out" "cannot read the protected simulators again"
  check "  no test ran" hasnt "$STUB_STATE/calls" "test-without-building"
  chmod 600 "$C"
}

# With the build lock, a build of test-change can wait hours for a slot. The simulator that
# test-change tests on is checked again when its build gets the slot: one that became
# protected during the wait is not used. The lock does that only for a Satellites script that
# names its simulator; a person's own xcodebuild on their own simulator is not its business.
test_protection_after_build_slot() {
  new_env protection_after_build_slot
  local held tc n=0 dest="platform=iOS Simulator,id=$OTHER"
  config "PROTECTED_SIMS=$PROT\n"
  export XCODEBUILD_REAL=$STUBS/xcodebuild-real BUILD_LOCK_SLOTS=1
  mkdir -p "$T/app" "$T/shim"
  # The "xcodebuild" that setup --build-lock puts first in PATH.
  printf '#!/bin/bash\nSATELLITES_XCODEBUILD_SHIM=1 exec "%s" "$@"\n' "$S/xcodebuild-lock" >"$T/shim/xcodebuild"
  chmod +x "$T/shim/xcodebuild"
  STUB_HOLD=$T/release "$S/xcodebuild-lock" build -scheme Held >"$T/held" 2>&1 &
  held=$!
  waitfor "$STUB_STATE/calls" "xcodebuild-real build -scheme Held" # this build holds the only slot
  (cd "$T/app" && PATH="$T/shim:$PATH" "$S/test-change" --sim "$OTHER" --scheme App --derived-data "$T/dd" >"$T/out" 2>&1) &
  tc=$!
  while [ "$n" -lt 300 ] && ! grep -qs "waiting for a build slot" "$T"/dd/test-change-runs/run-*/build.log; do
    sleep 0.1
    n=$((n + 1))
  done
  check "the build of test-change waits for the build slot" grep -qs "waiting for a build slot" "$T"/dd/test-change-runs/run-*/build.log
  config "PROTECTED_SIMS=$PROT,$OTHER\n" # the simulator becomes protected while the build waits
  touch "$T/release"
  wait "$held"
  wait "$tc"
  check "protected while its build waited for a slot: test-change stops (exit 64)" is "$?" 64
  check "  it says that the simulator is protected now" has "$T/out" "the simulator $OTHER is protected now"
  check "  the build never started on it" hasnt "$STUB_STATE/calls" "xcodebuild-real build-for-testing"
  check "  nor a test run" hasnt "$STUB_STATE/calls" "test-without-building"
  check "  the build slot is free again" [ -z "$(/usr/sbin/lsof -t -- "$HOME/.cache/satellites/build-lock/slot1" 2>/dev/null)" ]

  # The lock itself, for a call that names its simulator in SATELLITES_TEST_SIM (as test-change does).
  SATELLITES_TEST_SIM=$OTHER "$S/xcodebuild-lock" test -scheme Named -destination "$dest" >"$T/out" 2>&1
  check "the build lock, asked about a simulator that is protected: nothing runs (exit 64)" is "$?" 64
  check "  it says why" has "$T/out" "the simulator $OTHER is protected now"
  check "  xcodebuild never ran" hasnt "$STUB_STATE/calls" "xcodebuild-real test -scheme Named"
  SATELLITES_TEST_SIM=$JOB "$S/xcodebuild-lock" test -scheme Free -destination "platform=iOS Simulator,id=$JOB" >"$T/out" 2>&1
  check "asked about a simulator that is not protected: the test run starts (exit 0)" is "$?" 0
  check "  xcodebuild ran" has "$STUB_STATE/calls" "xcodebuild-real test -scheme Free"
  chmod 000 "$HOME/.config/satellites/config"
  SATELLITES_TEST_SIM=$JOB BUILD_LOCK_HELD=1 "$S/xcodebuild-lock" test -scheme Nested >"$T/out" 2>&1
  check "a nested call does not wait for a slot, so it reads nothing again (exit 0)" is "$?" 0
  chmod 600 "$HOME/.config/satellites/config"
  "$S/xcodebuild-lock" test -scheme Own -destination "$dest" >"$T/out" 2>&1
  check "a person's own xcodebuild on their protected simulator is not the lock's business: it runs (exit 0)" is "$?" 0
  check "  with the destination as given" has "$STUB_STATE/calls" "xcodebuild-real test -scheme Own -destination $dest"
  unset XCODEBUILD_REAL BUILD_LOCK_SLOTS
}

# With the build lock, a step of test-change can wait for a build slot. The step's time limit
# starts when its xcodebuild has the slot: the wait has a limit of its own (BUILD_LOCK_WAIT_MAX).
test_test_change_slot_wait() {
  new_env test_change_slot_wait
  local held tc n=0
  export XCODEBUILD_REAL=$STUBS/xcodebuild-real BUILD_LOCK_SLOTS=1
  mkdir -p "$T/app" "$T/shim"
  # The "xcodebuild" that setup --build-lock puts first in PATH.
  printf '#!/bin/bash\nSATELLITES_XCODEBUILD_SHIM=1 exec "%s" "$@"\n' "$S/xcodebuild-lock" >"$T/shim/xcodebuild"
  chmod +x "$T/shim/xcodebuild"
  tc() { (cd "$T/app" && PATH="$T/shim:$PATH" "$S/test-change" --sim "$OTHER" --scheme App --derived-data "$T/dd" >"$T/out" 2>&1); }
  STUB_HOLD=$T/release "$S/xcodebuild-lock" build -scheme Held >"$T/held" 2>&1 &
  held=$!
  waitfor "$STUB_STATE/calls" "xcodebuild-real build -scheme Held" # this build holds the only slot
  TEST_CHANGE_BUILD_TIMEOUT=5 tc &
  tc=$!
  while [ "$n" -lt 300 ] && ! grep -qs "waiting for a build slot" "$T"/dd/test-change-runs/run-*/build.log; do
    sleep 0.1
    n=$((n + 1))
  done
  sleep 10 # twice the time limit of the build, spent in the wait for the slot
  check "a build of test-change that waits for a build slot for longer than its time limit is not stopped" alive "$tc"
  touch "$T/release"
  wait "$held"
  wait "$tc"
  check "  once it has the slot, test-change builds and tests (exit 0)" is "$?" 0
  check "  the build ran" has "$STUB_STATE/calls" "xcodebuild-real build-for-testing"
  check "  and the fast plan" has "$STUB_STATE/calls" "xcodebuild-real test-without-building"
  check "  no file of the wait is left in the run folder" is "$(find "$T/dd/test-change-runs" -name '*slot-wait*' | wc -l | tr -d ' ')" 0
  # The limit itself still holds: a build that has its slot and runs past the limit is stopped.
  : >"$STUB_STATE/calls"
  STUB_SLEEP=30 TEST_CHANGE_BUILD_TIMEOUT=1 tc
  check "a build that runs past its time limit, with its slot, still fails the run (exit 1)" is "$?" 1
  check "  the limit stopped it" grep -qs "time limit of 1s: stopped" "$T"/dd/test-change-runs/run-*/build.log
  check "  no test ran" hasnt "$STUB_STATE/calls" "test-without-building"
  unset XCODEBUILD_REAL BUILD_LOCK_SLOTS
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
  # A name refers to a window helper only where Swift would read it as that helper.
  check "a local with the name of a helper function is not that helper" has "$T/list" "fast  URLTests "
  check "nor is a member of another value, an argument label or a parameter" has "$T/list" "fast  URLMemberTests "
  check "nor is a closure parameter" has "$T/list" "fast  ClosureHostTests "
  check "a call of the helper on self is a use of it" has "$T/list" "ui    SelfHostTests  (uses window helper host"
  # File-level variables: a window helper like a function, and never text of the class below them.
  check "a file-level let that names a window type makes its user hosted" has "$T/list" "ui    LeakWindowTests  (uses window helper sharedWindow"
  check "a file-level computed var too" has "$T/list" "ui    ComputedWindowTests  (uses window helper keyWindow"
  check "a file-level var with a modifier too" has "$T/list" "ui    ShortNameTests  (uses window helper w;"
  check "a class below a file-level window variable, which it does not use, stays in the fast plan" has "$T/list" "fast  TimeoutTests "
  check "a local with the name of a file-level window variable is the local" has "$T/list" "fast  WidthTests "
  # A private (or fileprivate) name belongs to its file: it is a window helper there, or it is
  # none, whatever a private name of the same spelling is in another file.
  check "a logic test that uses a private integer stays in the fast plan, though another file has a private window of that name" has "$T/list" "fast  PrivateCountTests "
  check "  the test in that other file, which uses the private window, is hosted" has "$T/list" "ui    LeakWindowTests  (uses window helper sharedWindow"
  check "a logic test that calls a private member stays in the fast plan, though another file has a private window helper of that name" has "$T/list" "fast  PrivatePinnedTests "
  check "  the test in that other file, which calls the private window helper, is hosted" has "$T/list" "ui    PinnedScreenTests  (uses window helper pinned"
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
  check "--apply is refused (exit 64): the report only reports" is "$?" 64
  check "  it names the command that moves one folder to the Trash" has "$T/out" "cleanup delete PATH --apply"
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

  # A reader that goes away (satellites cleanup | head -1) ends the report without a word, as it
  # ends any tool: no traceback, and the exit code that a shell gives for SIGPIPE.
  local rc
  DERIVED_DATA_ROOT=$R "$S/dev-cleanup" --only derived-data 2>"$T/err" | head -1 >"$T/first"
  check "satellites cleanup | head -1 prints the first line of the report" has "$T/first" "report only, nothing is deleted"
  check "  and nothing on stderr: no traceback" [ ! -s "$T/err" ]
  DERIVED_DATA_ROOT=$R "$S/dev-cleanup" --only derived-data 2>"$T/err" | true
  rc=${PIPESTATUS[0]}
  check "a report whose reader is gone before the first line ends with exit 141 (128 + SIGPIPE)" is "$rc" 141
  check "  and nothing on stderr" [ ! -s "$T/err" ]
  DERIVED_DATA_ROOT=$R "$S/dev-cleanup" --json --only derived-data 2>"$T/err" | true
  rc=${PIPESTATUS[0]}
  check "--json: the same (exit 141)" is "$rc" 141
  check "  and nothing on stderr" [ ! -s "$T/err" ]
}

test_dev_cleanup_results() {
  new_env dev_cleanup_results
  local R=$T/dd/App-1234/test-change-runs Q=$T/results
  mkdir -p "$R/run-20200101-000000-1/fast.xcresult" "$R/run-20200101-000000-2" "$R/run-20200101-000000-3" "$Q/old.xcresult"
  echo "made by satellites test-change" >"$T/dd/.satellites-root" # test-change made this shared build folder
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
  # The schema of --json is version 1 since 0.1.0, where the kind of a test-change run and of a
  # result bundle is "results": an agent that reads version 1 must still find that value.
  DERIVED_DATA_ROOT=$T/dd CLEANUP_RESULT_ROOTS=$Q "$S/dev-cleanup" --json --only test-results >"$T/json" 2>/dev/null
  check "--json: a test-change run and a result bundle keep the kind results" is \
    "$(jget "$T/json" "[it[p]['kind'] for p in ('$R/run-20200101-000000-1', '$Q/old.xcresult')]")" '["results", "results"]'
  check "  and the schema is still version 1" is "$(jget "$T/json" 'd["version"]')" 1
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
  check "--apply is refused (exit 64)" is "$?" 64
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

# Runs Python code with `mod`: the dev-cleanup script, loaded as a module, so that a test can
# change one of its steps (the temp folder that it reads, a check that cannot run). The code
# must not hold the path of a fixture folder: a folder that a command line names is in use.
dc_py() {
  python3 -c 'import importlib.machinery, importlib.util, os, sys
path = sys.argv[1]
sys.argv = [path]
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("dev_cleanup", path)
mod = importlib.util.module_from_spec(importlib.util.spec_from_loader("dev_cleanup", loader))
loader.exec_module(mod)
'"$1" "$S/dev-cleanup"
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
  check "free_gb is in binary GB (1073741824 bytes), like every other size that Satellites prints" is \
    "$(python3 -c 'import json, os, sys
d, st = json.load(open(sys.argv[1])), os.statvfs(os.path.expanduser("~"))
gib = st.f_bavail * st.f_frsize / 1073741824
print(abs(d["free_gb"] - gib) < max(0.5, gib * 0.03))' "$T/out")" True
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
  check "--json with --log is a usage error (exit 64)" is "$?" 64
  # A home folder without a Trash (an account that never used the Finder): a delete makes one, so
  # the report still offers the folder. The report itself makes nothing.
  mv "$HOME/.Trash" "$T/trash-away"
  "$S/dev-cleanup" --json --only derived-data >"$T/out" 2>/dev/null
  check "without ~/.Trash, a build folder is still safe to delete: the delete command makes the Trash" is \
    "$(jget "$T/out" "it['$R/build-a']['safe_to_delete']")" true
  check "  the report made no Trash folder: it changes nothing" [ ! -e "$HOME/.Trash" ]
  : >"$HOME/.Trash" # a file where the Trash must be
  "$S/dev-cleanup" --json --only derived-data >"$T/out" 2>/dev/null
  check "with a ~/.Trash that is not a folder, a build folder is not safe and has no command" is \
    "$(jget "$T/out" "[it['$R/build-a'][k] for k in ('safe_to_delete', 'delete_command')]")" '[false, null]'
  check "  it says why" is "$(jget "$T/out" "'is not a folder of yours' in it['$R/build-a']['why_not']")" true
  rm "$HOME/.Trash"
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

  # A home folder without a Trash (an account that never used the Finder, on a Mac that is
  # reached over SSH): the dry run makes nothing, the delete makes ~/.Trash, for this user only.
  mv "$HOME/.Trash" "$HOME/Trash-away"
  mkdd "$R/build-first" && old "$R/build-first"
  "$S/dev-cleanup" delete "$R/build-first" >"$T/out" 2>&1
  check "without ~/.Trash: the dry run of delete exits 0" is "$?" 0
  check "  it says that --apply makes the Trash folder first" has "$T/out" "there is no Trash folder yet: --apply makes $HOME/.Trash"
  check "  it made none" [ ! -e "$HOME/.Trash" ]
  check "  and moved nothing" [ -d "$R/build-first/Build" ]
  (umask 022 && "$S/dev-cleanup" delete "$R/build-first" --apply >"$T/out" 2>&1)
  check "without ~/.Trash: delete --apply makes it and moves the folder there (exit 0)" is "$?" 0
  check "  the Trash is a folder for this user only (mode 700), whatever the umask" is "$(stat -f %Lp "$HOME/.Trash")" 700
  check "  the folder is in it, whole" test -d "$HOME/.Trash/build-first "*/Build/Intermediates.noindex
  check "  it says that it made the Trash folder" has "$T/out" "made the Trash folder $HOME/.Trash"
  check "  and how to put the folder back" has "$T/out" "^To put it back: if \[ -e "
  rm -rf "$HOME/.Trash"
  # A home folder in which no Trash can be made: refused, nothing moved, nothing deleted.
  chmod 500 "$HOME"
  "$S/dev-cleanup" delete "$R/build-d" --apply >"$T/out" 2>&1
  check "without ~/.Trash, in a home folder that cannot be written: refused (exit 1)" is "$?" 1
  check "  it says why" has "$T/out" "there is no Trash folder"
  check "  the folder is still there" [ -d "$R/build-d/Build" ]
  chmod 700 "$HOME"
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
  # The process that asks for the delete names the folder too, and so may the shell that runs
  # the command. Only those words, "delete <path>", do not count as a use. Any other mention of
  # the folder counts, in a process that started the command as in any other: the report sees
  # such a process too, and the report and the delete must agree.
  bash -c '"$0" --json --only derived-data >"$2" 2>/dev/null; "$0" delete "$1" --apply; exit $?' \
    "$S/dev-cleanup" "$R/build-c" "$T/parent.json" >"$T/out" 2>&1
  check "a process that started the delete, and that names the folder in its own arguments: refused (exit 1)" is "$?" 1
  check "  as in use" has "$T/out" "refusing $R/build-c: in use"
  check "  the report that the same process ran says the same" is \
    "$(jget "$T/parent.json" "[it['$R/build-c'][k] for k in ('safe_to_delete', 'why_not')]")" '[false, "in use"]'
  check "  the folder is still there" [ -d "$R/build-c/Build" ]
  bash -c "'$S/dev-cleanup' delete '$R/build-c' --apply; exit \$?" >"$T/out" 2>&1
  check "the words of the delete command itself, in the shell that runs it, do not count as in use (exit 0)" is "$?" 0
  check "  the folder left its root" [ ! -e "$R/build-c" ]
  zsh -f -c "eval '\"$S/dev-cleanup\" delete \"$R/build-d\" --apply' </dev/null && true" >"$T/out" 2>&1
  check "  nor in the shell that an agent's tool wraps around the command, with the path in quotes (exit 0)" is "$?" 0
  check "  the folder left its root" [ ! -e "$R/build-d" ]

  # A check that cannot run is no refusal of this folder: exit 20, as the pages say and as the report ends.
  mkdd "$R/build-e" && old "$R/build-e"
  ITEM=$R/build-e dc_py 'def broken(*a, **k):
    raise mod.satlib.ScanFailed("process scan failed: the test broke it")
mod.satlib.InUse = broken
sys.exit(mod.main(["delete", os.environ["ITEM"], "--apply"]))' >"$T/out" 2>&1
  check "when the in-use check cannot run, cleanup delete exits 20, not 1: nothing is known about the folder" is "$?" 20
  check "  it says which check, and that nothing was moved" has "$T/out" \
    "^satellites cleanup: refusing $R/build-e: the in-use check failed (process scan failed: the test broke it)\. Nothing was moved or deleted\.$"
  check "  the folder is still there" [ -d "$R/build-e/Build" ]

  "$S/dev-cleanup" delete >"$T/out" 2>&1
  check "delete without a path is a usage error (exit 64)" is "$?" 64
  "$S/dev-cleanup" delete "$R/build-b" --force >"$T/out" 2>&1
  check "an unknown option is a usage error (exit 64)" is "$?" 64
  check "  and deletes nothing" [ -d "$R/build-b" ]
}

# Only what Satellites owns is safe to delete: no git repository and no symlink out of the item
# anywhere inside; nothing reached through a symlink. (Swift package checkouts have their own
# rule: see the next test.)
test_dev_cleanup_ownership() {
  new_env dev_cleanup_ownership
  mktrash
  local R=$T/roots/shared E=$T/elsewhere d
  mkdir -p "$R" "$E/test-change-runs/run-1" "$T/outside"
  echo "made by satellites setup" >"$R/.satellites-root"
  for d in git link-out link-in plain hg jj svn top-hg; do mkdd "$R/build-$d"; done
  mkdir -p "$R/build-git/SourcePackages/repositories/Pkg-1/.git"
  mkdir -p "$R/build-hg/work/.hg" "$R/build-jj/Build/deep/work/.jj" "$R/build-svn/work/.svn" "$R/build-top-hg/.hg"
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
  for d in build-git build-link-out ModuleCache.noindex; do
    check "$d is not safe to delete and has no command" is "$(jget "$T/out" "[it['$R/$d'][k] for k in ('safe_to_delete', 'delete_command')]")" '[false, null]'
  done
  check "  a git repository deep inside: why" is "$(jget "$T/out" "it['$R/build-git']['why_not']")" \
    '"holds a git repository (SourcePackages/repositories/Pkg-1/.git); a person decides"'
  check "  a symlink out of the item: why" is "$(jget "$T/out" "it['$R/build-link-out']['why_not']")" \
    '"holds a symlink that resolves outside it (Build/out); a person decides"'
  check "  a folder named like an Xcode cache that holds a git repository: why" has "$T/out" '"why_not": "holds source code (.git'
  for d in hg jj svn top-hg; do
    check "a build folder that holds a repository of another tool (build-$d) is not safe to delete" is \
      "$(jget "$T/out" "it['$R/build-$d']['safe_to_delete']")" false
  done
  check "  why" is "$(jget "$T/out" "it['$R/build-jj']['why_not']")" '"holds a repository (Build/deep/work/.jj); a person decides"'
  check "a symlink that stays inside the item is fine" is "$(jget "$T/out" "it['$R/build-link-in']['safe_to_delete']")" true
  check "a plain build folder is still safe" is "$(jget "$T/out" "it['$R/build-plain']['safe_to_delete']")" true
  check "nothing outside the root is listed through a symlink" is "$(jget "$T/out" "[k for k in it if k.startswith('$E')]")" '[]'
  DERIVED_DATA_ROOT=$R "$S/dev-cleanup" --only derived-data >"$T/text" 2>&1
  check "the text report shows them as report lines" has "$T/text" "^report .*build-git (holds a git repository"
  for d in "$R/build-git" "$R/build-link-out" "$R/ModuleCache.noindex" "$E/test-change-runs/run-1" \
    "$R/App-link/test-change-runs/run-1"; do
    "$S/dev-cleanup" delete "$d" --apply >"$T/del" 2>&1
    check "delete refuses ${d#"$T"/} (exit 1)" is "$?" 1
  done
  check "the run folder outside the root is still there" has "$E/test-change-runs/run-1/notes.txt" "my notes"
  check "the git repository is still there" [ -d "$R/build-git/SourcePackages/repositories/Pkg-1/.git" ]
  check "nothing went to the Trash" is "$(find "$HOME/.Trash" -mindepth 1 | wc -l | tr -d ' ')" 0
  "$S/dev-cleanup" delete "$R/build-plain" --apply >"$T/del" 2>&1
  check "the plain build folder can still be moved to the Trash" is "$?" 0

  # The setup file proves a root only when it is a real file with the text that Satellites wrote:
  # a file of that name with other text, or a symlink to such a file, proves nothing.
  new_env dev_cleanup_marker
  mktrash
  local N=$T/roots/notes L=$T/roots/linked G=$T/roots/good
  mkdir -p "$N" "$L" "$G" "$T/elsewhere"
  echo "my notes" >"$N/.satellites-root"
  echo "made by satellites setup" >"$T/elsewhere/marker"
  ln -s "$T/elsewhere/marker" "$L/.satellites-root"
  echo "made by satellites setup; satellites cleanup may suggest deleting idle build folders in here" >"$G/.satellites-root"
  for d in "$N" "$L" "$G"; do mkdd "$d/build-a"; done
  mkdir -p "$G/ModuleCache.noindex/x" "$G/SDKStatCaches.noindex"
  echo "not a cache at all" >"$G/ModuleCache.noindex/x/notes.txt"
  old "$T/roots" "$T/elsewhere"
  for d in "$N" "$L"; do
    DERIVED_DATA_ROOT=$d "$S/dev-cleanup" --json --only derived-data >"$T/out" 2>/dev/null
    check "a .satellites-root that Satellites did not write (${d##*/}): its folders are not safe to delete" is \
      "$(jget "$T/out" "[it['$d/build-a'][k] for k in ('safe_to_delete', 'delete_command')]")" '[false, null]'
    DERIVED_DATA_ROOT=$d "$S/dev-cleanup" delete "$d/build-a" --apply >"$T/del" 2>&1
    check "  delete refuses (exit 1)" is "$?" 1
    check "  the folder is still there" [ -d "$d/build-a/Build" ]
  done
  export DERIVED_DATA_ROOT=$G
  "$S/dev-cleanup" --json --only derived-data >"$T/out" 2>/dev/null
  check "a root with the setup file as Satellites wrote it: its build folder is safe to delete" is "$(jget "$T/out" "it['$G/build-a']['safe_to_delete']")" true
  # A folder that has only the name of an Xcode cache: nothing inside proves what it is.
  for d in ModuleCache.noindex SDKStatCaches.noindex; do
    check "a folder with only the name of an Xcode cache ($d) is not safe to delete and has no command" is \
      "$(jget "$T/out" "[it['$G/$d'][k] for k in ('safe_to_delete', 'delete_command')]")" '[false, null]'
  done
  check "  why: a person decides" is "$(jget "$T/out" "it['$G/ModuleCache.noindex']['why_not'].endswith('a person decides')")" true
  "$S/dev-cleanup" --only derived-data >"$T/text" 2>&1
  check "  the text report shows it as a report line" has "$T/text" "^report .*ModuleCache.noindex (.*a person decides"
  "$S/dev-cleanup" delete "$G/ModuleCache.noindex" --apply >"$T/del" 2>&1
  check "  delete refuses it (exit 1)" is "$?" 1
  check "  what it holds is still there" has "$G/ModuleCache.noindex/x/notes.txt" "not a cache at all"
  check "nothing went to the Trash" is "$(find "$HOME/.Trash" -mindepth 1 | wc -l | tr -d ' ')" 0
}

# An item is safe to delete only inside a root that the person opted into: the shared build
# folder that setup or test-change made, or a folder in CLEANUP_DERIVED_ROOTS. Xcode's own
# DerivedData is opted in only by that list, never by a setup file. The run folders of
# test-change follow the same rule. A folder and a folder inside it never both get a command.
test_dev_cleanup_opt_in() {
  new_env dev_cleanup_opt_in
  mktrash
  local X=$HOME/Library/Developer/Xcode/DerivedData D=$HOME/.derived W n
  DERIVED_DATA_ROOT=$X "$S/setup" --no-agents >"$T/setup" 2>&1
  check "setup with Xcode's own DerivedData as DERIVED_DATA_ROOT exits 0" is "$?" 0
  check "  it makes the folder" [ -d "$X" ]
  check "  it does not say that cleanup may suggest deletes in it" hasnt "$T/setup" "DerivedData (satellites cleanup may suggest deletes in it)"
  check "  it says that cleanup only reports it" has "$T/setup" "shared build folder $X (Xcode's own DerivedData: satellites cleanup only reports it"
  check "  it writes no setup file there" [ ! -e "$X/.satellites-root" ]
  mkdd "$X/App-abc"
  W=$X/App-abc/test-change-runs
  mkdir -p "$W/run-1"
  echo complete >"$W/run-1/.satellites-run"
  old "$X"
  export DERIVED_DATA_ROOT=$X
  for n in 1 2; do
    "$S/dev-cleanup" --json --only derived-data,test-results >"$T/out" 2>/dev/null
    check "Xcode's own DerivedData as the shared build folder ($n): an idle build folder there is not safe to delete" is \
      "$(jget "$T/out" "[it['$X/App-abc'][k] for k in ('safe_to_delete', 'delete_command')]")" '[false, null]'
    check "  why: only CLEANUP_DERIVED_ROOTS opts it in" is "$(jget "$T/out" "it['$X/App-abc']['why_not']")" \
      '"in Xcode'"'"'s own DerivedData, which is not in CLEANUP_DERIVED_ROOTS, so never deleted"'
    check "  nor is a complete test-change run in it" is \
      "$(jget "$T/out" "[it['$W/run-1'][k] for k in ('safe_to_delete', 'delete_command')]")" '[false, null]'
    "$S/dev-cleanup" delete "$X/App-abc" --apply >"$T/del" 2>&1
    check "  delete refuses the build folder (exit 1)" is "$?" 1
    "$S/dev-cleanup" delete "$W/run-1" --apply >"$T/del" 2>&1
    check "  and the run folder (exit 1)" is "$?" 1
    # The second round: with the file that an earlier setup, or test-change, wrote there.
    echo "made by satellites setup; satellites cleanup may suggest deleting idle build folders in here" >"$X/.satellites-root"
    old "$X"
  done
  "$S/dev-cleanup" --only derived-data >"$T/text" 2>&1
  check "the text report has a report line for it, and no command" has "$T/text" "^report .*$X/App-abc (idle 24h; in Xcode's own DerivedData"
  check "  it offers nothing" has "$T/text" " 0 item(s) could be deleted by hand"
  check "everything is still there" [ -d "$X/App-abc/Build" ] && check "  the run folder too" [ -d "$W/run-1" ]
  CLEANUP_DERIVED_ROOTS=$X "$S/dev-cleanup" --json --only derived-data >"$T/out" 2>/dev/null
  check "listed in CLEANUP_DERIVED_ROOTS, Xcode's own DerivedData is opted in: the build folder is safe to delete" is \
    "$(jget "$T/out" "it['$X/App-abc']['safe_to_delete']")" true
  unset DERIVED_DATA_ROOT

  # The run folders of test-change: with a command only in a root that is opted in.
  new_env dev_cleanup_results_opt_in
  mktrash
  D=$HOME/.derived
  "$S/setup" --no-agents >"$T/setup" 2>&1
  W=$D/MyApp-1234/test-change-runs
  mkdir -p "$W/run-1" "$W/run-2"
  echo complete >"$W/run-1/.satellites-run"
  echo complete >"$W/run-2/.satellites-run"
  old "$D"
  "$S/dev-cleanup" --json --only test-results >"$T/out" 2>/dev/null
  check "a complete test-change run in the shared build folder that setup made is safe to delete" is \
    "$(jget "$T/out" "it['$W/run-1']['safe_to_delete']")" true
  "$S/setup" --undo --apply >"$T/undo" 2>&1
  check "undo says that cleanup stops suggesting deletes in that folder" has "$T/undo" "satellites cleanup stops suggesting deletes in $D"
  old "$D"
  "$S/dev-cleanup" --json --only test-results >"$T/out" 2>/dev/null
  check "after undo, the run folder is no longer safe to delete, and has no command" is \
    "$(jget "$T/out" "[it['$W/run-1'][k] for k in ('safe_to_delete', 'delete_command')]")" '[false, null]'
  check "  why" is "$(jget "$T/out" "it['$W/run-1']['why_not']")" \
    '"not created by satellites setup and not in CLEANUP_DERIVED_ROOTS, so never deleted"'
  "$S/dev-cleanup" --only test-results >"$T/text" 2>&1
  check "  the text report has report lines for the runs, and no command" is "$(grep -c "^report .*$W/run-" "$T/text")" 2
  check "  it offers nothing" has "$T/text" " 0 item(s) could be deleted by hand"
  "$S/dev-cleanup" delete "$W/run-1" --apply >"$T/del" 2>&1
  check "  delete refuses it (exit 1)" is "$?" 1
  check "  it is still there" [ -d "$W/run-1" ]
  CLEANUP_DERIVED_ROOTS=$D "$S/dev-cleanup" --json --only test-results >"$T/out" 2>/dev/null
  check "listed in CLEANUP_DERIVED_ROOTS, the folder is opted in again: the run is safe to delete" is \
    "$(jget "$T/out" "it['$W/run-1']['safe_to_delete']")" true

  # A build folder and a run folder inside it: one command, for the build folder.
  new_env dev_cleanup_parent_and_child
  mktrash
  D=$HOME/.derived
  "$S/setup" --no-agents >"$T/setup" 2>&1
  mkdd "$D/MyApp-abc"
  W=$D/MyApp-abc/test-change-runs
  mkdir -p "$W/run-1"
  echo complete >"$W/run-1/.satellites-run"
  old "$D"
  "$S/dev-cleanup" --json >"$T/out" 2>/dev/null
  check "an idle build folder with a complete run in it: the build folder is safe to delete" is \
    "$(jget "$T/out" "it['$D/MyApp-abc']['safe_to_delete']")" true
  check "  the run folder inside it is not listed: it goes with the build folder" is "$(jget "$T/out" "'$W/run-1' in it")" false
  check "  no folder with a command lies inside another one with a command" is \
    "$(jget "$T/out" "[a for a in it for b in it if a != b and a.startswith(b + '/') and it[a]['safe_to_delete'] and it[b]['safe_to_delete']]")" '[]'
  "$S/dev-cleanup" --json --only test-results >"$T/out" 2>/dev/null
  check "  nor is it listed in a report of the test results alone" is "$(jget "$T/out" "'$W/run-1' in it")" false
  "$S/dev-cleanup" >"$T/text" 2>&1
  check "  the text report has one would-delete line" is "$(grep -c '^would-delete' "$T/text")" 1
  check "  for the build folder" has "$T/text" "^would-delete .*$D/MyApp-abc (idle"
  check "  and counts one item" has "$T/text" " 1 item(s) could be deleted by hand"
  "$S/dev-cleanup" delete "$W/run-1" --apply >"$T/del" 2>&1
  check "  delete refuses the run folder (exit 1)" is "$?" 1
  check "  it names the folder that has the command" has "$T/del" "it is inside $D/MyApp-abc, which has a would-delete line of its own"
  check "  the run folder is still there" [ -d "$W/run-1" ]
  : >"$D/MyApp-abc/Build/Intermediates.noindex/fresh" # a build runs in the folder again
  "$S/dev-cleanup" --json >"$T/out" 2>/dev/null
  check "once the build folder is in use again, it is kept" is "$(jget "$T/out" "it['$D/MyApp-abc']['safe_to_delete']")" false
  check "  and the complete run inside it is listed, safe to delete" is "$(jget "$T/out" "it['$W/run-1']['safe_to_delete']")" true
  old "$D"
  "$S/dev-cleanup" delete "$D/MyApp-abc" --apply >"$T/del" 2>&1
  check "the command of the build folder moves it to the Trash, with the run folder (exit 0)" is "$?" 0
  check "  whole" test -f "$HOME/.Trash/MyApp-abc "*/test-change-runs/run-1/.satellites-run

  # Two roots that you listed, one inside a build folder of the other: one command, for the
  # folder at the top. A command for a folder inside it would fail once the first one has run.
  new_env dev_cleanup_nested_roots
  mktrash
  local O=$T/roots/outer I order
  I=$O/App-build/Build
  mkdd "$O/App-build"
  mkdd "$I/Inner-build"
  mkdir -p "$I/Inner-build/test-change-runs/run-1"
  echo complete >"$I/Inner-build/test-change-runs/run-1/.satellites-run"
  old "$O"
  for order in "$O,$I" "$I,$O"; do
    CLEANUP_DERIVED_ROOTS=$order "$S/dev-cleanup" --json --only derived-data,test-results >"$T/out" 2>/dev/null
    check "a root inside a build folder of another root (${order%%,*} first): the folder at the top is safe to delete" is \
      "$(jget "$T/out" "it['$O/App-build']['safe_to_delete']")" true
    check "  no folder with a command lies inside another one with a command" is \
      "$(jget "$T/out" "[a for a in it for b in it if a != b and a.startswith(b + '/') and it[a]['safe_to_delete'] and it[b]['safe_to_delete']]")" '[]'
    check "  the build folder inside it has no command of its own" is "$(jget "$T/out" "it.get('$I/Inner-build', {}).get('safe_to_delete', False)")" false
    check "  the report says that the root inside goes with the folder at the top" is "$(jget "$T/out" "it['$I']['why_not']")" \
      "\"it is inside $O/App-build, which has a would-delete line of its own: that command takes this folder with it\""
  done
  CLEANUP_DERIVED_ROOTS="$O,$I" "$S/dev-cleanup" --only derived-data,test-results >"$T/text" 2>&1
  check "  the text report has one would-delete line" is "$(grep -c '^would-delete' "$T/text")" 1
  check "  for the folder at the top" has "$T/text" "^would-delete .*$O/App-build (idle"
  CLEANUP_DERIVED_ROOTS="$O,$I" "$S/dev-cleanup" delete "$I/Inner-build" --apply >"$T/del" 2>&1
  check "  delete refuses the folder inside (exit 1)" is "$?" 1
  check "  it names the folder that has the command" has "$T/del" "it is inside $O/App-build, which has a would-delete line of its own"
  check "  the folder inside is still there" [ -d "$I/Inner-build/Build" ]
  : >"$O/App-build/Build/Intermediates.noindex/fresh" # the folder at the top is in use again
  CLEANUP_DERIVED_ROOTS="$O,$I" "$S/dev-cleanup" --json --only derived-data >"$T/out" 2>/dev/null
  check "once the folder at the top is kept, the build folder inside it is listed, safe to delete" is \
    "$(jget "$T/out" "[it['$O/App-build']['safe_to_delete'], it['$I/Inner-build']['safe_to_delete']]")" '[false, true]'
  old "$O"
  CLEANUP_DERIVED_ROOTS="$O,$I" "$S/dev-cleanup" delete "$O/App-build" --apply >"$T/del" 2>&1
  check "the command of the folder at the top moves it to the Trash, with the folder inside (exit 0)" is "$?" 0
  check "  whole" test -d "$HOME/.Trash/App-build "*/Build/Inner-build/Build/Intermediates.noindex

  # Parallel-test clones are made by Xcode: reported, never with a command, in the text as in --json.
  new_env dev_cleanup_clones
  local C=$HOME/Library/Developer/XCTestDevices holder
  mkdir -p "$C/$LEAK" "$C/$BUSY"
  echo x >"$C/$LEAK/device.plist"
  echo x >"$C/$BUSY/device.plist"
  python3 - "$LEAK" "$BUSY" <<'EOF'
import json, os, sys
devs = {"default": [], "testing": [{"udid": u, "name": "Clone 1 of iPhone 17", "state": "Shutdown"} for u in sys.argv[1:]]}
json.dump(devs, open(os.path.join(os.environ["STUB_STATE"], "devices.json"), "w"))
EOF
  old "$C"
  (exec 3<"$C/$BUSY/device.plist"; echo open >"$T/held"; exec sleep 30) &
  holder=$!
  waitfor "$T/held"
  "$S/dev-cleanup" --only test-clones >"$T/text" 2>&1
  check "a report of the test clones exits 0" is "$?" 0
  check "an idle clone gets a report line" has "$T/text" "^report .*$LEAK (Shutdown, idle 6h; made by Xcode, not by Satellites, so never deleted by Satellites)"
  check "  the text offers no delete command for a clone" hasnt "$T/text" "simctl.* delete"
  check "a clone with an open file is kept: in use" has "$T/text" "^keep .*$BUSY (in use)"
  "$S/dev-cleanup" --json --only test-clones >"$T/out" 2>/dev/null
  check "--json agrees: no clone is safe to delete, none has a command" is \
    "$(jget "$T/out" "[[it[u][k] for k in ('kind', 'safe_to_delete', 'delete_command')] for u in ('$LEAK', '$BUSY')]")" \
    '[["test-clone", false, null], ["test-clone", false, null]]'
  kill "$holder" 2>/dev/null
  wait "$holder" 2>/dev/null
}

# A build folder with Swift package checkouts (SourcePackages/checkouts: most apps have them)
# gets a delete command when git says that every checkout is as git made it. A checkout with a
# changed, a new or an ignored file, with another repository anywhere inside, with a commit
# that is on no remote branch, a stash, or a file that git was told not to look at, or a folder
# there that is not a git checkout, keeps it report-only.
test_dev_cleanup_package_checkouts() {
  new_env dev_cleanup_package_checkouts
  mktrash
  local R=$T/roots/shared d C P
  mkdir -p "$R"
  echo "made by satellites setup" >"$R/.satellites-root"
  for d in clean edited new ignored excluded nested gitfile plain broken unpushed detached local stash skip assume; do
    mkdd "$R/build-$d"
    C=$R/build-$d/SourcePackages/checkouts
    mkdir -p "$C"
    if ! mkpkg "$C/First" || ! mkpkg "$C/Second"; then
      skip "git cannot make a repository here: the rule for Swift package checkouts was not tested"
      return
    fi
  done
  # Work that git status does not show: a commit that is on no remote branch (on a branch, or on
  # a detached HEAD as Xcode leaves a checkout), a checkout without any remote branch, a stash,
  # and an edit in a file that git was told not to look at.
  P=SourcePackages/checkouts/Second
  echo "let answer = 43 // my fix" >"$R/build-unpushed/$P/Sources/Lib.swift"
  tgit "$R/build-unpushed/$P" commit -q -a -m "my fix, not pushed" >/dev/null 2>&1
  tgit "$R/build-detached/$P" checkout -q --detach >/dev/null 2>&1
  echo "let answer = 44 // my fix" >"$R/build-detached/$P/Sources/Lib.swift"
  tgit "$R/build-detached/$P" commit -q -a -m "my fix, on no branch" >/dev/null 2>&1
  tgit "$R/build-local/$P" update-ref -d refs/remotes/origin/main
  echo "let answer = 45 // work in progress" >"$R/build-stash/$P/Sources/Lib.swift"
  tgit "$R/build-stash/$P" stash -q >/dev/null 2>&1
  tgit "$R/build-skip/$P" update-index --skip-worktree Sources/Lib.swift
  echo "let answer = 46 // the only copy of my edit" >"$R/build-skip/$P/Sources/Lib.swift"
  tgit "$R/build-assume/$P" update-index --assume-unchanged Sources/Lib.swift
  echo "let answer = 47 // the only copy of my edit" >"$R/build-assume/$P/Sources/Lib.swift"
  # A checkout as Xcode makes one: a clone of Xcode's own bare copy of the package, which shares
  # its objects, with the pinned release checked out on no branch. The release here is a tag
  # whose commit is on no branch. All of that is as git made it.
  local U=$T/upstream X=$R/build-xcode/SourcePackages
  mkdd "$R/build-xcode"
  mkdir -p "$X/repositories" "$X/checkouts"
  mkpkg "$U" && echo "let answer = 1 // the release" >"$U/Sources/Lib.swift" &&
    tgit "$U" checkout -q --detach >/dev/null 2>&1 && tgit "$U" commit -q -a -m "release 1.0.0" >/dev/null 2>&1 &&
    tgit "$U" tag 1.0.0 && tgit "$U" checkout -q - >/dev/null 2>&1 &&
    tgit "$T" -c protocol.file.allow=always clone -q --mirror "$U" "$X/repositories/Third-1a2b3c" >/dev/null 2>&1 &&
    tgit "$T" -c protocol.file.allow=always clone -q --no-checkout --shared "$X/repositories/Third-1a2b3c" "$X/checkouts/Third" >/dev/null 2>&1 &&
    tgit "$X/checkouts/Third" checkout -q -f 1.0.0 >/dev/null 2>&1
  check "(the fixture: a shared clone of a bare copy, at a release tag, on no branch)" is \
    "$(tgit "$X/checkouts/Third" describe --tags --exact-match 2>/dev/null) $(tgit "$X/checkouts/Third" symbolic-ref -q HEAD || echo detached) $(wc -l <"$X/checkouts/Third/.git/objects/info/alternates" | tr -d ' ')" \
    "1.0.0 detached 1"
  echo "let answer = 43 // my local edit" >"$R/build-edited/SourcePackages/checkouts/Second/Sources/Lib.swift"
  echo "my new file" >"$R/build-new/SourcePackages/checkouts/Second/Sources/New.swift"
  echo "my notes" >"$R/build-ignored/SourcePackages/checkouts/Second/notes.log" # the package's .gitignore hides it
  # A file that only .git/info/exclude hides: the only copy of a patch, say.
  echo "*.patch" >>"$R/build-excluded/SourcePackages/checkouts/Second/.git/info/exclude"
  echo "my only copy" >"$R/build-excluded/SourcePackages/checkouts/Second/unpublished.patch"
  # A repository four folders down, in a folder that the checkout ignores: git status shows no change.
  echo "work/" >>"$R/build-nested/SourcePackages/checkouts/Second/.git/info/exclude"
  mkdir -p "$R/build-nested/SourcePackages/checkouts/Second/work/a/b/subrepo/.git/objects"
  # A checkout whose .git is a file that names a repository elsewhere.
  mv "$R/build-gitfile/SourcePackages/checkouts/Second/.git" "$T/elsewhere.git"
  echo "gitdir: $T/elsewhere.git" >"$R/build-gitfile/SourcePackages/checkouts/Second/.git"
  mkdir -p "$R/build-plain/SourcePackages/checkouts/Third/Sources"
  echo "not from git" >"$R/build-plain/SourcePackages/checkouts/Third/Sources/Mine.swift"
  mkdir -p "$R/build-broken/SourcePackages/checkouts/Third/.git" # not a repository: git must not look for one above it
  old "$R"
  export DERIVED_DATA_ROOT=$R
  "$S/dev-cleanup" --json --only derived-data >"$T/out" 2>"$T/err"
  check "--json exits 0" is "$?" 0
  check "a build folder whose package checkouts are all clean is safe to delete" is "$(jget "$T/out" "it['$R/build-clean']['safe_to_delete']")" true
  check "a build folder with a checkout as Xcode makes one (a shared clone, at a release tag that is on no branch) is safe to delete too" is \
    "$(jget "$T/out" "it['$R/build-xcode']['safe_to_delete']")" true
  for d in ignored excluded; do
    check "a checkout with a file that git ignores ($d): not safe to delete, no command" is \
      "$(jget "$T/out" "[it['$R/build-$d'][k] for k in ('safe_to_delete', 'delete_command')]")" '[false, null]'
    check "  why" is "$(jget "$T/out" "it['$R/build-$d']['why_not']")" \
      '"holds a Swift package checkout with ignored files (SourcePackages/checkouts/Second); a person decides"'
  done
  check "a checkout with another repository deep inside, in a folder that it ignores: not safe to delete, no command" is \
    "$(jget "$T/out" "[it['$R/build-nested'][k] for k in ('safe_to_delete', 'delete_command')]")" '[false, null]'
  check "  why" is "$(jget "$T/out" "it['$R/build-nested']['why_not']")" \
    '"holds a git repository (SourcePackages/checkouts/Second/work/a/b/subrepo/.git); a person decides"'
  check "a checkout whose .git is a file that names a repository elsewhere: not safe to delete, no command" is \
    "$(jget "$T/out" "[it['$R/build-gitfile'][k] for k in ('safe_to_delete', 'delete_command')]")" '[false, null]'
  check "  why" is "$(jget "$T/out" "it['$R/build-gitfile']['why_not']")" \
    '"holds a Swift package checkout whose .git is not a folder (SourcePackages/checkouts/Second); a person decides"'
  check "  its command moves it to the Trash" is "$(jget "$T/out" "it['$R/build-clean']['delete_command'][1:]")" \
    "[\"cleanup\", \"delete\", \"$R/build-clean\", \"--apply\"]"
  for d in edited new; do
    check "a checkout with a file that is $d: not safe to delete, no command" is \
      "$(jget "$T/out" "[it['$R/build-$d'][k] for k in ('safe_to_delete', 'delete_command')]")" '[false, null]'
    check "  why" is "$(jget "$T/out" "it['$R/build-$d']['why_not']")" \
      '"holds a Swift package checkout with local changes (SourcePackages/checkouts/Second); a person decides"'
  done
  check "a folder among the checkouts that is not a git checkout: not safe to delete, no command" is \
    "$(jget "$T/out" "[it['$R/build-plain'][k] for k in ('safe_to_delete', 'delete_command')]")" '[false, null]'
  check "  why" is "$(jget "$T/out" "it['$R/build-plain']['why_not']")" \
    '"holds a folder among its Swift package checkouts that is not a git checkout (SourcePackages/checkouts/Third); a person decides"'
  check "a checkout whose .git is not a repository: not safe to delete, and git looked at no repository above it" is \
    "$(jget "$T/out" "it['$R/build-broken']['why_not']")" \
    '"git could not say whether a Swift package checkout is clean (SourcePackages/checkouts/Third); a person decides"'
  for d in unpushed detached local stash; do
    check "a checkout with a commit that is on no remote branch, or with a stash ($d): not safe to delete, no command" is \
      "$(jget "$T/out" "[it['$R/build-$d'][k] for k in ('safe_to_delete', 'delete_command')]")" '[false, null]'
    check "  why" is "$(jget "$T/out" "it['$R/build-$d']['why_not']")" \
      '"holds a Swift package checkout with a commit that is on no remote branch and no tag, or with a stash (SourcePackages/checkouts/Second); a person decides"'
  done
  for d in skip assume; do
    check "a checkout with an edit in a file that git was told not to look at ($d): not safe to delete, no command" is \
      "$(jget "$T/out" "[it['$R/build-$d'][k] for k in ('safe_to_delete', 'delete_command')]")" '[false, null]'
    check "  why" is "$(jget "$T/out" "it['$R/build-$d']['why_not']")" \
      '"holds a Swift package checkout with a file that git does not look at (skip-worktree or assume-unchanged, in SourcePackages/checkouts/Second); a person decides"'
  done
  "$S/dev-cleanup" --only derived-data >"$T/text" 2>&1
  check "a second report still finds the clean one idle: the look at the checkouts changed no file" has "$T/text" \
    "^would-delete .*build-clean (idle 72h, not in use)"
  check "  the others are report lines" is "$(grep -c '^report .*a person decides)$' "$T/text")" 14
  for d in edited new ignored excluded nested gitfile plain broken unpushed detached local stash skip assume; do
    "$S/dev-cleanup" delete "$R/build-$d" --apply >"$T/del" 2>&1
    check "delete refuses build-$d (exit 1)" is "$?" 1
  done
  check "the local edit is still there" has "$R/build-edited/SourcePackages/checkouts/Second/Sources/Lib.swift" "my local edit"
  check "  and the file that git ignores" has "$R/build-excluded/SourcePackages/checkouts/Second/unpublished.patch" "my only copy"
  check "  and the edit that git was told not to look at" has "$R/build-skip/$P/Sources/Lib.swift" "the only copy of my edit"
  check "  and the commit that was never pushed" is "$(tgit "$R/build-unpushed/$P" log -1 --format=%s 2>/dev/null)" "my fix, not pushed"
  # A change that comes after the report: the delete command looks at the checkouts again.
  echo "let answer = 44" >"$R/build-clean/SourcePackages/checkouts/First/Sources/Lib.swift"
  old "$R/build-clean"
  "$S/dev-cleanup" delete "$R/build-clean" --apply >"$T/del" 2>&1
  check "a checkout that was edited after the report: delete refuses (exit 1)" is "$?" 1
  check "  it says why" has "$T/del" "holds a Swift package checkout with local changes (SourcePackages/checkouts/First)"
  tgit "$R/build-clean/SourcePackages/checkouts/First" checkout -q -- Sources/Lib.swift
  old "$R/build-clean"
  "$S/dev-cleanup" delete "$R/build-clean" --apply >"$T/del" 2>&1
  check "with the edit undone, the build folder goes to the Trash (exit 0)" is "$?" 0
  check "  with its checkouts" test -f "$HOME/.Trash/build-clean "*/SourcePackages/checkouts/First/Sources/Lib.swift
  check "nothing else went to the Trash" is "$(find "$HOME/.Trash" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" 1
}

# cleanup asks git about folders that it did not make: package checkouts in build output, and
# the worktrees of CLEANUP_REPOS. A repository can name commands for git to run: a filter for
# its files, a file-system monitor, a folder of hooks, a text converter. cleanup never runs one.
# Each fixture command leaves a file behind when it runs.
test_dev_cleanup_runs_no_repo_command() {
  new_env dev_cleanup_runs_no_repo_command
  mktrash
  local R=$T/roots/shared d C P W=$T/repo ran=$T/ran
  ran() { find "$T" -maxdepth 1 -name 'ran-*' | wc -l | tr -d ' '; } # how many of the fixture commands ran
  mkdir -p "$R" "$T/hooks"
  echo "made by satellites setup" >"$R/.satellites-root"
  printf '#!/bin/sh\n: >"%s-$(basename "$0")"\n' "$ran" >"$T/monitor"
  cp "$T/monitor" "$T/hooks/post-index-change"
  chmod +x "$T/monitor" "$T/hooks/post-index-change"
  for d in filter process fsmonitor daemon hooks textconv include plain; do
    mkdd "$R/build-$d"
    C=$R/build-$d/SourcePackages/checkouts
    mkdir -p "$C"
    if ! mkpkg "$C/Pkg"; then
      skip "git cannot make a repository here: the commands that a repository names were not tested"
      return
    fi
  done
  P=SourcePackages/checkouts/Pkg
  # A filter: git status runs it for every file whose date is not the one in its index. The
  # attributes stand in .git/info, so the checkout itself stays as git made it.
  echo "* filter=mark" >"$R/build-filter/$P/.git/info/attributes"
  tgit "$R/build-filter/$P" config filter.mark.clean "touch '$ran-filter'; cat"
  echo "* filter=mark" >"$R/build-process/$P/.git/info/attributes"
  tgit "$R/build-process/$P" config filter.mark.process "touch '$ran-process'; cat"
  tgit "$R/build-fsmonitor/$P" config core.fsmonitor "$T/monitor"
  tgit "$R/build-daemon/$P" config core.fsmonitor true # git's own monitor: a daemon that keeps running
  tgit "$R/build-hooks/$P" config core.hooksPath "$T/hooks"
  echo "* diff=mark" >"$R/build-textconv/$P/.git/info/attributes"
  tgit "$R/build-textconv/$P" config diff.mark.textconv "touch '$ran-textconv'; cat"
  # A setting that names a second config file, which holds the filter.
  echo "* filter=mark" >"$R/build-include/$P/.git/info/attributes"
  printf '[filter "mark"]\n\tclean = touch "%s-include"; cat\n' "$ran" >"$R/build-include/$P/.git/more"
  tgit "$R/build-include/$P" config include.path more
  # What git clone and Xcode write into a package checkout names no command.
  tgit "$R/build-plain/$P" config core.symlinks true
  tgit "$R/build-plain/$P" config core.fsmonitor false
  tgit "$R/build-plain/$P" config core.longpaths true
  tgit "$R/build-plain/$P" config remote.origin.url "$T/a mirror of the package"
  tgit "$R/build-plain/$P" config remote.origin.fetch "+refs/heads/*:refs/remotes/origin/*"
  old "$R"
  export DERIVED_DATA_ROOT=$R
  "$S/dev-cleanup" --json --only derived-data >"$T/out" 2>"$T/err"
  check "--json exits 0" is "$?" 0
  check "no command that a package checkout names ran during the report" is "$(ran)" 0
  while read -r d key; do
    check "a checkout whose git config holds $key: not safe to delete, no command" is \
      "$(jget "$T/out" "[it['$R/build-$d'][k] for k in ('safe_to_delete', 'delete_command')]")" '[false, null]'
    check "  why: git was not run there, with the setting" is "$(jget "$T/out" "it['$R/build-$d']['why_not']")" \
      "\"holds a Swift package checkout whose git config has a setting that could run a command, or that Satellites does not know ($key, in $P), so git was not run there; a person decides\""
  done <<EOF
filter filter.mark.clean
process filter.mark.process
fsmonitor core.fsmonitor
daemon core.fsmonitor
hooks core.hookspath
textconv diff.mark.textconv
include filter.mark.clean
EOF
  check "a checkout with the settings that git clone and Xcode write is still safe to delete" is \
    "$(jget "$T/out" "it['$R/build-plain']['safe_to_delete']")" true
  check "  no daemon of git watches a checkout now" [ -z "$(ps -axo command | grep '[f]smonitor--daemon' | grep -F "$T")" ]
  "$S/dev-cleanup" --only derived-data >"$T/text" 2>&1
  check "the text report shows them as report lines" is "$(grep -c '^report .*so git was not run there; a person decides)$' "$T/text")" 7
  for d in filter process fsmonitor daemon hooks textconv include; do
    "$S/dev-cleanup" delete "$R/build-$d" --apply >"$T/del" 2>&1
    check "delete refuses build-$d (exit 1)" is "$?" 1
  done
  check "no command that a package checkout names ran during the text report or a delete" is "$(ran)" 0
  check "nothing went to the Trash" is "$(find "$HOME/.Trash" -mindepth 1 | wc -l | tr -d ' ')" 0

  # The worktrees of CLEANUP_REPOS: only reported, and git runs no command of the repository there.
  mkdir -p "$W"
  if ! mkpkg "$W" || ! tgit "$W" worktree add -q --detach "$T/wt-plain" >/dev/null 2>&1; then
    skip "git cannot make a worktree here: the commands that a repository names were not tested for worktrees"
    return
  fi
  tgit "$W" config core.fsmonitor "$T/monitor"
  tgit "$W" config core.hooksPath "$T/hooks"
  old "$W" "$T/wt-plain"
  export CLEANUP_REPOS=$W
  "$S/dev-cleanup" --only worktrees >"$T/text" 2>&1
  check "a repository with a file-system monitor and a hooks folder of its own: the worktree report exits 0" is "$?" 0
  check "  neither the monitor nor a hook ran" is "$(ran)" 0
  check "  the old worktree is still reported: the monitor and the hooks are switched off for the look" has "$T/text" \
    "^old .*$T/wt-plain (idle .* 0 changed"
  echo "* filter=mark" >"$W/.git/info/attributes"
  tgit "$W" config filter.mark.clean "touch '$ran-worktree-filter'; cat"
  old "$W"
  "$S/dev-cleanup" --only worktrees >"$T/text" 2>&1
  check "a repository with a filter of its own: the worktree report exits 0" is "$?" 0
  check "  the filter did not run" is "$(ran)" 0
  check "  the report says that it ran no git there, and why" has "$T/text" \
    "^attention .*$W (its git config names a command (filter.mark.clean), so git was not run there"
  "$S/dev-cleanup" --json --only worktrees >"$T/out" 2>/dev/null
  check "  in --json it is an item to look at, not safe to delete" is \
    "$(jget "$T/out" "[it['$W'][k] for k in ('kind', 'safe_to_delete')]")" '["repo", false]'
  check "  and the filter still did not run" is "$(ran)" 0
  unset CLEANUP_REPOS DERIVED_DATA_ROOT
}

# A build folder in which Xcode keeps only the Swift packages that it downloaded and its logs
# (SourcePackages, Logs: no info.plist, no Build) is Xcode build output too. In a root that you
# opted into it is offered like any idle build folder, after the same checks, and the automatic
# cleanup deletes it. A folder that only has those names, or that holds anything else, is kept.
test_cleanup_packages_and_logs() {
  new_env cleanup_packages_and_logs
  mktrash
  local R=$T/roots/shared X=$HOME/Library/Developer/Xcode/DerivedData d holder
  packages() { # folder -> SourcePackages as Xcode leaves it: its workspace state, a bare copy, a clean checkout
    mkdir -p "$1/SourcePackages/repositories/Pkg-1a2b3c" "$1/SourcePackages/checkouts" &&
      echo '{"version": 6}' >"$1/SourcePackages/workspace-state.json" && mkpkg "$1/SourcePackages/checkouts/Pkg"
  }
  logs() { # folder -> Logs as Xcode leaves it: a log store with its manifest
    mkdir -p "$1/Logs/Build" && /usr/bin/plutil -create xml1 "$1/Logs/Build/LogStoreManifest.plist" &&
      echo x >"$1/Logs/Build/1A2B.xcactivitylog"
  }
  mkdir -p "$R"
  echo "made by satellites setup" >"$R/.satellites-root"
  for d in packages both edited open loose loose-co; do
    if ! packages "$R/App-$d"; then
      skip "git cannot make a repository here: build folders with only packages and logs were not tested"
      return
    fi
  done
  logs "$R/App-logs" && logs "$R/App-both" && logs "$R/App-more" && logs "$R/App-loose-log"
  echo "let only = 1" >"$R/App-loose/SourcePackages/OnlyCopy.swift"         # files that Xcode did not write, next to what it wrote
  echo "let only = 2" >"$R/App-loose-co/SourcePackages/checkouts/Loose.swift"
  echo "my notes" >"$R/App-loose-log/Logs/Build/notes.txt"
  echo "let answer = 43 // my fix" >"$R/App-edited/SourcePackages/checkouts/Pkg/Sources/Lib.swift"
  mkdir -p "$R/App-more/Notes" "$R/App-names/SourcePackages" "$R/App-names/Logs/Build"
  echo "my notes" >"$R/App-more/Notes/todo.txt"
  echo x >"$R/App-names/Logs/Build/notes.txt" # only the names: nothing that Xcode writes there
  logs "$X/App-xcode"                         # Xcode's own DerivedData: not opted in
  old "$R" "$X"
  (exec 3<"$R/App-open/SourcePackages/workspace-state.json"; echo open >"$T/held"; exec sleep 120) &
  holder=$!
  waitfor "$T/held"
  export DERIVED_DATA_ROOT=$R
  "$S/dev-cleanup" --only derived-data >"$T/out" 2>&1
  check "a report exits 0" is "$?" 0
  for d in packages logs both; do
    check "a build folder with only Xcode's ${d/both/packages and logs} gets a would-delete line" has "$T/out" \
      "^would-delete derived-data .* $R/App-$d (idle 72h, not in use)$"
  done
  check "  with its command" has "$T/out" "by hand: $SAT_BIN cleanup delete $R/App-packages --apply$"
  check "with an edit of yours in a package checkout it is only reported" has "$T/out" \
    "^report .*App-edited (holds a Swift package checkout with local changes (SourcePackages/checkouts/Pkg)"
  check "in use, it is kept" has "$T/out" "^keep .*App-open (in use)"
  check "a folder that holds something else besides is not build output" has "$T/out" "^keep .*App-more (not Xcode DerivedData"
  check "a folder that only has the names is not build output" has "$T/out" "^keep .*App-names (not Xcode DerivedData"
  for d in loose loose-co loose-log; do
    check "a file that Xcode did not write, next to its packages or its logs (App-$d): not build output, kept" has "$T/out" \
      "^keep .*App-$d (not Xcode DerivedData"
  done
  check "in Xcode's own DerivedData, which you did not list, it is only reported" has "$T/out" "^report .*App-xcode (idle "
  "$S/dev-cleanup" delete "$R/App-packages" --apply >"$T/del" 2>&1
  check "cleanup delete moves one to the Trash (exit 0)" is "$?" 0
  check "  whole, with its package checkout" test -f "$HOME/.Trash/App-packages "*/SourcePackages/checkouts/Pkg/Sources/Lib.swift
  # Such a folder has no info.plist of Xcode's: the automatic cleanup leaves it to this report.
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "the automatic cleanup in watch mode would delete neither of the other two" hasnt "$T/out" "^would-delete"
  check "  it says that it leaves them to the report, and why" is \
    "$(grep -c "^left .*$R/App-[a-z]* (build folder, idle .*; left to $SAT_BIN cleanup: it has no info.plist in which Xcode names a workspace)\$" "$T/out")" 2
  watched
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "in act mode it takes neither" test -d "$R/App-logs/Logs" -a -d "$R/App-both/SourcePackages"
  check "  and nothing else" test "$(grep -c '^quarantined ' "$T/out")" = 0 -a ! -e "$R/.satellites-quarantine"
  kill "$holder" 2>/dev/null
  wait "$holder" 2>/dev/null
  unset DERIVED_DATA_ROOT
}

# Instruments recordings: in a folder that you list in CLEANUP_TRACE_ROOTS, an idle recording
# (a .trace document, a raw instruments*.ktrace file that starts as one does) is offered like an idle
# build folder, and the automatic cleanup takes it. Nothing else in that folder, nothing in a
# folder that is not listed, and nothing in the temp folder unless you list it.
test_cleanup_traces() {
  new_env cleanup_traces
  mktrash
  local P=$HOME/Traces O=$T/other-traces F=$T/tmp holder d
  trace() { # folder -> a .trace document as xctrace writes one: its recording template and a run folder at the top
    mkdir -p "$1/Trace1.run" "$1/instrument_data" && echo x >"$1/form.template" && echo x >"$1/Trace1.run/data"
  }
  ktrace() { printf '\001\001\252\125 the rest of a raw recording\n' >"$1"; } # file -> it starts as a kernel trace file does (0x55aa0101)
  mkdir -p "$P" "$O" "$F"
  for d in slow-screen launch fresh open with-repo two-days; do trace "$P/$d.trace"; done
  mkdir -p "$P/with-repo.trace/work/.git" "$P/MyApp.trace/Sources"
  echo "let answer = 42" >"$P/MyApp.trace/Sources/main.swift" # a .trace name, but not a recording
  ktrace "$P/instruments1A2B.ktrace"
  ktrace "$P/instrumentsC3D4.ktrace"
  echo "my notes on the instruments" >"$P/instruments-notes.ktrace" # the name of a raw recording, but a text of yours
  echo x >"$P/notes.txt"
  trace "$O/old.trace"
  ktrace "$F/instruments9Z.ktrace"
  old "$P" "$O" "$F"
  touch "$P/fresh.trace/Trace1.run/data"
  aged 48 "$P/two-days.trace"
  (exec 3<"$P/open.trace/form.template"; echo open >"$T/held"; exec sleep 120) &
  holder=$!
  waitfor "$T/held"
  "$S/dev-cleanup" --only instruments >"$T/out" 2>&1
  check "without CLEANUP_TRACE_ROOTS no recording gets a would-delete line" hasnt "$T/out" "^would-delete"
  check "  the folder with the recordings is not looked at" hasnt "$T/out" "$P"

  export CLEANUP_TRACE_ROOTS=$P
  "$S/dev-cleanup" --only instruments >"$T/out" 2>&1
  check "a report exits 0" is "$?" 0
  check "an idle .trace document in a folder that you listed gets a would-delete line" has "$T/out" \
    "^would-delete instruments .* $P/slow-screen.trace (idle 168h, not in use)$"
  check "  with its command" has "$T/out" "by hand: $SAT_BIN cleanup delete $P/slow-screen.trace --apply$"
  check "an idle raw recording of xctrace gets one too" has "$T/out" "^would-delete instruments .* $P/instruments1A2B.ktrace (idle "
  check "a file with the name of a raw recording that does not start like one is only reported" has "$T/out" \
    "^report .*$P/instruments-notes.ktrace (has the name of a raw recording, but does not start like one (no kernel trace header); a person decides)$"
  check "a fresh recording is kept" has "$T/out" "^keep .*fresh.trace (changed recently"
  check "a recording in use is kept" has "$T/out" "^keep .*open.trace (in use)"
  check "a recording two days old is kept for CLEANUP_TRACE_IDLE_DAYS (7)" has "$T/out" "^keep .*two-days.trace (changed recently"
  check "a recording that holds a git repository is only reported" has "$T/out" "^report .*with-repo.trace (holds a git repository"
  check "a .trace folder that xctrace did not write is kept" has "$T/out" "^keep .*MyApp.trace (not an Instruments recording"
  check "other files there get no line" hasnt "$T/out" "notes.txt"
  check "a folder that you did not list is not looked at" hasnt "$T/out" "$O"
  CLEANUP_TRACE_IDLE_DAYS=1 "$S/dev-cleanup" --only instruments >"$T/out" 2>&1
  check "CLEANUP_TRACE_IDLE_DAYS=1: the recording two days old gets a would-delete line" has "$T/out" \
    "^would-delete instruments .* $P/two-days.trace (idle 24h, not in use)$"
  "$S/dev-cleanup" --json --only instruments >"$T/json" 2>/dev/null
  check "--json: kind instruments, safe to delete, with the command" is \
    "$(jget "$T/json" "[it['$P/slow-screen.trace'][k] for k in ('kind', 'safe_to_delete')] + it['$P/slow-screen.trace']['delete_command'][1:]")" \
    "[\"instruments\", true, \"cleanup\", \"delete\", \"$P/slow-screen.trace\", \"--apply\"]"
  "$S/dev-cleanup" delete "$P/instruments1A2B.ktrace" --apply >"$T/del" 2>&1
  check "cleanup delete moves a raw recording, a file, to the Trash (exit 0)" is "$?" 0
  check "  it is in the Trash" test -f "$HOME/.Trash/instruments1A2B.ktrace "*
  "$S/dev-cleanup" delete "$P/MyApp.trace" --apply >"$T/del" 2>&1
  check "cleanup delete refuses a .trace folder that xctrace did not write (exit 1)" is "$?" 1
  # Recordings are for the report, and for a person: the automatic cleanup does not look at them.
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "the automatic cleanup in watch mode names no recording" hasnt "$T/out" "\.trace\|\.ktrace\|$P"
  watched
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "in act mode it takes none: not the idle .trace documents" test -d "$P/slow-screen.trace" -a -d "$P/launch.trace"
  check "  and not the raw recording that starts as a kernel trace file does" [ -f "$P/instrumentsC3D4.ktrace" ]
  check "  it makes no quarantine folder in the folder that you listed" [ ! -e "$P/.satellites-quarantine" ]
  mkdir -p "$T/roots/shared/x.trace"
  CLEANUP_TRACE_ROOTS=$T/roots/shared DERIVED_DATA_ROOT=$T/roots/shared "$S/dev-cleanup" --only instruments >"$T/out" 2>&1
  check "a build-folder root is never a folder for recordings too" has "$T/out" "^refused .*$T/roots/shared (a build-folder root"
  kill "$holder" 2>/dev/null
  wait "$holder" 2>/dev/null

  # The user temp folder (here a stand-in for it, given in the environment): its raw recordings
  # are only reported, unless you list it.
  local temp_report='mod.user_temp = lambda: os.environ["FAKE_TEMP"]
sys.exit(mod.main(["--only", "instruments"]))'
  FAKE_TEMP=$F CLEANUP_TRACE_ROOTS=$P dc_py "$temp_report" >"$T/out" 2>&1
  check "a raw recording in the temp folder is only reported" has "$T/out" "^report .*$F/instruments9Z.ktrace (idle 1h; "
  check "  it gets no would-delete line" hasnt "$T/out" "^would-delete .*instruments9Z"
  FAKE_TEMP=$F CLEANUP_TRACE_ROOTS=$P,$F dc_py "$temp_report" >"$T/out" 2>&1
  check "with the temp folder listed, it gets a would-delete line" has "$T/out" "^would-delete instruments .* $F/instruments9Z.ktrace (idle 168h"
  check "  and only that one line" is "$(grep -cE '^(report|would-delete|keep) .*instruments9Z' "$T/out")" 1
  unset CLEANUP_TRACE_ROOTS
}

# The folder of a protected simulator is never offered, and nothing inside it: not in a folder
# that you listed there, and not when a folder that you listed holds it. It is told by where it
# really is: a Devices folder that is a symlink to another place changes nothing.
test_cleanup_protected_sims() {
  new_env cleanup_protected_sims
  mktrash
  local D=$HOME/Library/Developer/CoreSimulator/Devices E=$T/devices-elsewhere P
  config "PROTECTED_SIMS=$PROT\n"
  mksim "$PROT" "My iPhone"
  mksim "$OTHER" "Other iPhone"
  P=$D/$PROT/data/traces
  mkdir -p "$P/kept.trace/Trace1.run" "$D/$OTHER/data/traces/free.trace/Trace1.run"
  echo x >"$P/kept.trace/form.template" && echo x >"$D/$OTHER/data/traces/free.trace/form.template"
  old "$D"
  export CLEANUP_TRACE_ROOTS=$P,$D/$OTHER/data/traces
  "$S/dev-cleanup" --only instruments >"$T/out" 2>&1
  check "a report exits 0" is "$?" 0
  check "a folder that you listed inside the folder of a protected simulator is refused" has "$T/out" "^refused .*$P (inside the folder of a protected simulator)$"
  check "  the recording in it gets no line" hasnt "$T/out" "kept.trace"
  check "  one in the folder of a simulator that is not protected is offered, as before" has "$T/out" "^would-delete instruments .*free.trace (idle "
  "$S/dev-cleanup" --json --only instruments >"$T/json" 2>/dev/null
  check "  --json marks nothing inside the protected simulator as safe to delete" is \
    "$(jget "$T/json" "[i['path_or_udid'] for i in d['items'] if i['safe_to_delete']]")" "[\"$D/$OTHER/data/traces/free.trace\"]"
  "$S/dev-cleanup" delete "$P/kept.trace" --apply >"$T/del" 2>&1
  check "  cleanup delete refuses it (exit 1)" is "$?" 1
  check "  it is still there" [ -f "$P/kept.trace/form.template" ]
  # The Devices folder moved to another place, with a symlink at its old path.
  mv "$D" "$E" && ln -s "$E" "$D"
  CLEANUP_TRACE_ROOTS=$E/$PROT/data/traces "$S/dev-cleanup" --only instruments >"$T/out" 2>&1
  check "with the Devices folder behind a symlink, a folder that you listed by its real path inside the protected simulator is refused too" has "$T/out" \
    "^refused .*$E/$PROT/data/traces (inside the folder of a protected simulator)$"
  check "  the recording in it gets no would-delete line" hasnt "$T/out" "^would-delete"
  # A root that holds the folder of the protected simulator: that folder is never an item, whatever it holds.
  /usr/bin/plutil -create xml1 "$E/$PROT/info.plist" && /usr/bin/plutil -insert WorkspacePath -string /tmp/MyApp/MyApp.xcodeproj "$E/$PROT/info.plist"
  mkdd "$E/build-old"
  old "$E"
  unset CLEANUP_TRACE_ROOTS
  CLEANUP_DERIVED_ROOTS=$E "$S/dev-cleanup" --only derived-data >"$T/out" 2>&1
  check "in a root that holds the folder of a protected simulator, that folder is kept, also when it looks like a build folder" has "$T/out" \
    "^keep .*$E/$PROT (holds the folder of a protected simulator; never deleted)$"
  check "  a build folder next to it is offered" has "$T/out" "^would-delete derived-data .*$E/build-old (idle "
  CLEANUP_DERIVED_ROOTS=$E "$S/dev-cleanup" delete "$E/$PROT" --apply >"$T/del" 2>&1
  check "  cleanup delete refuses the simulator's folder (exit 1)" is "$?" 1
  check "  it is still there" [ -f "$E/$PROT/device.plist" ]
}

# A Homebrew install: the commands that Satellites prints name the stable opt path, not the
# versioned Cellar path, so they still work after `brew upgrade`.
test_homebrew_paths() {
  new_env homebrew_paths
  local B=$T/brew K R=$T/roots/shared sat line
  K=$B/Cellar/satellites/9.9.9
  sat=$B/opt/satellites/libexec/bin/satellites
  mkdir -p "$K/libexec" "$B/opt" "$R"
  cp -R "$REPO/bin" "$REPO/scripts" "$REPO/VERSION" "$K/libexec/"
  ln -s ../Cellar/satellites/9.9.9 "$B/opt/satellites"
  echo "made by satellites setup" >"$R/.satellites-root"
  mkdd "$R/build-a"
  old "$R"
  mktrash
  export DERIVED_DATA_ROOT=$R
  "$B/opt/satellites/libexec/scripts/dev-cleanup" --json --only derived-data >"$T/out" 2>/dev/null
  check "cleanup --json: the delete command starts with the opt path" is "$(jget "$T/out" "it['$R/build-a']['delete_command'][0]")" "\"$sat\""
  # As the command of the Homebrew formula runs it: SATELLITES_ROOT is the opt path.
  SATELLITES_ROOT=$B/opt/satellites/libexec "$K/libexec/bin/satellites" cleanup --only derived-data >"$T/text" 2>&1
  check "the text report prints the opt path too" has "$T/text" "by hand: $sat cleanup delete $R/build-a --apply$"
  check "  and never the versioned Cellar path" hasnt "$T/text" "Cellar"
  sleep 60 &
  local dead=$!
  mksim "$LEAK" "job-sim-left-aaaaaa"
  mkrec "$LEAK" "job-sim-left-aaaaaa" "$dead"
  kill "$dead"
  wait "$dead" 2>/dev/null
  old "$HOME/Library/Developer/CoreSimulator"
  "$K/libexec/scripts/job-sim" reap >"$T/reap" 2>&1
  line=$(sed -n "s/^  delete it by hand, when it has been idle CLEANUP_SIM_IDLE_DAYS: \(.*$LEAK.*\)/\1/p" "$T/reap")
  check "job-sim reap prints the opt path" is "$line" "$sat job-sim delete $LEAK --apply"
  (eval "$line") >"$T/del" 2>&1
  check "  the printed command runs (exit 0)" is "$?" 0
  check "  and deletes the leftover through job-sim (stub)" has "$STUB_STATE/calls" "simctl delete $LEAK"
}

# ---------------------------------------------------------------- the automatic cleanup

# In use is told by identity (device and inode), not by the spelling of a path: an open file and
# a working folder count for every folder above them, and a path on a command line counts as the
# file that it leads to, also when it is relative, a symlink, or spelled in another way.
test_in_use_identity() {
  new_env in_use_identity
  local B=$T/items D=$T/dd nfd nfc firm bell pids="" p
  nfd=$(printf 'Cafe\xcc\x81') nfc=$(printf 'Caf\xc3\xa9') # one name, as the Finder writes it and as a shell does
  uses() { # path -> 0 when the in-use check says that something uses it (the path is not on this command line)
    USED=$1 python3 -c 'import os, sys
sys.path.insert(0, os.path.join(os.environ["REPO"], "scripts", "lib"))
import satlib
sys.exit(0 if satlib.InUse().uses([os.environ["USED"]]) else 1)'
  }
  holds() { # file -> a process that has this file open, and names nothing
    (exec 3<"$1"; exec sleep 120) &
    pids="$pids $!"
  }
  names() { # folder arguments... -> a process that runs in this folder with these arguments, and has no file open in them
    (cd "$1" && shift && exec python3 -c 'import time; time.sleep(120)' "$@") &
    pids="$pids $!"
  }
  bell=$(printf 'bell\007name') # a name with a control character: lsof prints it in a way that cannot be read back
  mkdir -p "$B/idle" "$B/$nfd/open" "$B/$nfd/named" "$B/back\\slash/Build" "$B/rel/named-rel/Build" "$B/rel/named-eq" \
    "$B/rel/other" "$B/target/Build" "$B/cwd/Build" "$B/firm/Build" "$B/rel/will-write/Build" "$B/rel/will-write-eq/Build" \
    "$B/target-new/Build" "$B/$bell/Build" "$B/quiet-$bell"
  for p in "$B/$nfd/open/f" "$B/back\\slash/Build/f" "$B/firm/Build/f" "$B/$bell/Build/f"; do echo x >"$p"; done
  ln -s "$B/target" "$T/alias"
  ln -s "$B/target-new" "$T/alias-new"
  holds "$B/$nfd/open/f"
  holds "$B/back\\slash/Build/f"
  holds "$B/firm/Build/f"
  holds "$B/$bell/Build/f"
  names "$B" "$B/$nfc/named"
  names "$B/rel" named-rel/Build OUT=named-eq
  names "$B" "$T/alias/Build"
  # Files that these commands will write, and that are not there yet: by a relative path, after
  # an "=", through a symlink, and one directly in the folder that holds the items.
  names "$B/rel" will-write/Build/results/out.json --out=will-write-eq/Build/out.json not-there-yet.json
  names "$B" "$T/alias-new/Build/logs/new.log"
  (cd "$B/cwd/Build" && exec sleep 120) &
  pids="$pids $!"
  sleep 1 # until lsof and ps show them
  check "a folder that nothing uses is not in use" [ "$(uses "$B/idle"; echo $?)" = 1 ]
  check "a folder with an open file is in use" uses "$B/firm"
  check "  also under the path that macOS shows the same folder under once more (/System/Volumes/Data)" uses "/System/Volumes/Data$B/firm"
  if [ -d "$B/$nfc" ]; then
    check "  also when its path spells a letter in another way than the disk does (é as one character, or as two)" uses "$B/$nfc/open"
    check "a folder that a command line names with the other spelling is in use" uses "$B/$nfd/named"
  else
    skip "this disk keeps the two spellings of é apart: the spelling of a name was not tested"
  fi
  check "a folder with a backslash in its name, and an open file: in use (lsof prints the name with an escape)" uses "$B/back\\slash"
  check "a folder that a command names by a relative path, from its working folder: in use" uses "$B/rel/named-rel"
  check "  also after the = of an argument" uses "$B/rel/named-eq"
  check "  the folder next to it, which that command does not name, is not" [ "$(uses "$B/rel/other"; echo $?)" = 1 ]
  check "a folder that a command names through a symlink: in use" uses "$B/target"
  check "a folder that is the working folder of a process, or holds it: in use" uses "$B/cwd"
  check "a folder in which a command names a file that is not there yet, by a relative path: in use" uses "$B/rel/will-write"
  check "  also after the = of an argument" uses "$B/rel/will-write-eq"
  check "  also through a symlink" uses "$B/target-new"
  check "  a file that is not there yet, next to the folders: the folder next to it is still not in use" [ "$(uses "$B/rel/other"; echo $?)" = 1 ]
  check "a folder with a control character in its name, and an open file: in use" uses "$B/$bell"
  check "  without an open file too: nothing can prove such a folder unused" uses "$B/quiet-$bell"

  # The report, with a root that the settings name under /System/Volumes/Data.
  firm=/System/Volumes/Data$D
  mkdd "$D/build-open" && mkdd "$D/build-idle" && mkdd "$D/build-$bell" && mkdd "$D/build-will-write" && old "$D"
  holds "$D/build-open/info.plist"
  holds "$D/build-$bell/info.plist"
  names "$D" build-will-write/Build/out.json
  sleep 1
  mktrash
  CLEANUP_DERIVED_ROOTS=$D "$S/dev-cleanup" --only derived-data >"$T/out" 2>&1
  check "the report: a build folder with a control character in its name, and an open file, is kept as in use" has "$T/out" "^keep .*build-bell.name (in use)"
  check "  and so is one in which a running command names a file that is not there yet" has "$T/out" "^keep .*build-will-write (in use)"
  CLEANUP_DERIVED_ROOTS=$D "$S/dev-cleanup" delete "$D/build-$bell" --apply >"$T/del" 2>&1
  check "  cleanup delete refuses the first one (exit 1)" is "$?" 1
  check "  it is still there" [ -f "$D/build-$bell/info.plist" ]
  CLEANUP_DERIVED_ROOTS=$D "$S/auto-cleanup" >"$T/out" 2>&1
  check "  a round of the automatic cleanup offers the idle one, and neither of those two" is \
    "$(sed -n 's/^would-delete .*\(build-[a-z?-]*\) (.*/\1/p' "$T/out" | tr '\n' ' ')" "build-idle "
  if [ -d "$firm" ]; then
    CLEANUP_DERIVED_ROOTS=$firm "$S/dev-cleanup" --only derived-data >"$T/out" 2>&1
    check "the report, for a root under /System/Volumes/Data: a build folder with an open file is kept" has "$T/out" "^keep .*build-open (in use)"
    check "  the idle one next to it gets its would-delete line" has "$T/out" "^would-delete .*build-idle (idle 72h, not in use)$"
  else
    skip "this Mac has no /System/Volumes/Data: a root under that path was not tested"
  fi
  # shellcheck disable=SC2086 # the pids
  kill $pids 2>/dev/null
  # shellcheck disable=SC2086 # the pids
  wait $pids 2>/dev/null
}

# Idle counts from the newest of two dates: when the content last changed (mtime), and when the
# entry itself did (ctime). A move, a copy and an unpacked archive keep the first and renew the
# second, so an old item that just arrived is new. (These checks read the real ctime.)
test_cleanup_changed_dates() {
  new_env cleanup_changed_dates
  mktrash
  local R=$T/roots/shared P=$HOME/Traces E=$T/elsewhere
  export STUB_CTIME=real DERIVED_DATA_ROOT=$R CLEANUP_TRACE_ROOTS=$P
  mkdir -p "$R" "$P" "$E/kept.trace/Trace1.run" "$E/copied.trace/Trace1.run"
  echo "made by satellites setup" >"$R/.satellites-root"
  echo x >"$E/kept.trace/form.template" && echo x >"$E/copied.trace/form.template"
  mkdd "$E/build-cache"
  old "$E"
  sleep 1
  mv "$E/kept.trace" "$P/moved.trace"         # a recording that you kept elsewhere, and moved here today
  cp -Rp "$E/copied.trace" "$P/copied.trace"  # a copy that keeps the old dates of its content
  cp -Rp "$E/build-cache" "$R/build-restored" # a build cache that was put back, as tar x or cp -p does
  check "(the moved recording still has the old date of its content)" [ "$(stat -f %m "$P/moved.trace")" -lt "$(($(date +%s) - 86400))" ]
  "$S/dev-cleanup" --only derived-data,instruments >"$T/out" 2>&1
  check "a report exits 0" is "$?" 0
  check "an old recording that was moved into the folder today is new: kept" has "$T/out" "^keep .*moved.trace (changed recently"
  check "  and so is a copy that kept the old dates" has "$T/out" "^keep .*copied.trace (changed recently"
  check "  and a build folder that was put back with its old dates" has "$T/out" "^keep .*build-restored (changed recently"
  check "  nothing there gets a would-delete line" hasnt "$T/out" "^would-delete"
  "$S/dev-cleanup" delete "$P/moved.trace" --apply >"$T/del" 2>&1
  check "cleanup delete refuses the moved recording (exit 1)" is "$?" 1
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "a round of the automatic cleanup in watch mode does not name the build folder that was put back" hasnt "$T/out" "^would-delete\|^left"
  watched
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a round in act mode leaves it where it is" [ -d "$R/build-restored/Build" ]
  check "  and moves nothing into quarantine" [ ! -e "$R/.satellites-quarantine" ]
  unset STUB_CTIME DERIVED_DATA_ROOT CLEANUP_TRACE_ROOTS
}

aclog() { echo "$HOME/Library/Logs/satellites/auto-cleanup.log"; }
grace_over() { # [hours [name]] -> so many hours (25) have passed since each move into a quarantine folder (or since the move of the item with this name)
  HOURS=${1:-25} ONLY=${2:-} python3 - <<'EOF'
import json, os, time
moved = os.path.join(os.environ["HOME"], ".cache", "satellites", "auto-cleanup", "moved")
back = float(os.environ["HOURS"]) * 3600
for name in os.listdir(moved):
    with open(os.path.join(moved, name)) as f:
        rec = json.load(f)
    if os.environ["ONLY"] and rec["name"] != os.environ["ONLY"]:
        continue
    rec["moved"] -= back
    rec["until"] -= back  # the time before which act mode removes nothing of it
    with open(os.path.join(moved, name), "w") as f:
        json.dump(rec, f)
    # What is in quarantine is that much older too.
    top = os.path.join(rec["root"], ".satellites-quarantine", name)
    paths = [top] + [os.path.join(d, n) for d, dirs, files in os.walk(top) for n in dirs + files]
    for p in paths:
        if os.path.lexists(p):
            st = os.lstat(p)
            os.utime(p, (st.st_atime, st.st_mtime - back), follow_symlinks=False)
EOF
}
# The roots count as looked at by a round in watch mode, to its end, with the settings, the
# protected simulators, the config file and the version as they are now: a round in act mode may
# then delete there. A test of something else says so with this; test_auto_cleanup_watch_gate
# runs those rounds for real.
watched() {
  ac_py 'import json
ac.satlib.load_config()
ac.settings()
os.makedirs(ac.WORK, mode=0o700, exist_ok=True)
roots = {root: list(ac.satlib.identity(root)) for root in ac.opted_roots()[0]}
ac.note(ac.WATCHED, json.dumps({"facts": ac.FACTS, "roots": roots}))'
}
aged() { # hours path... -> everything in the paths was last changed that many hours ago
  local stamp
  stamp=$(date -v-"$1"H +%Y%m%d%H%M.%S)
  shift
  find "$@" -exec touch -h -t "$stamp" {} +
}
on_list() { # n name commands -> a script for STUB_AFTER_LIST that runs the commands once: after the n-th list of the devices
  printf '#!/bin/sh\necho x >>"%s.count"\n[ "$(wc -l <"%s.count")" -eq %s ] || exit 0\n%s\n' "$T/$2" "$T/$2" "$1" "$3" >"$T/$2"
  chmod +x "$T/$2"
}
# Runs Python code with `ac`: the auto-cleanup script, loaded as a module. A test changes one of
# its steps like that (the free space that it reads, its clock, a round that dies between two
# steps), so the script itself holds no switch for the tests. The code must not hold the path of
# a fixture folder (it is on the command line of this process, and a folder that a command line
# names is in use): a test gives such a path in the environment.
AC_LOAD='import importlib.machinery, importlib.util, os, sys
sys.dont_write_bytecode = True
sys.argv = [sys.argv[1]]
loader = importlib.machinery.SourceFileLoader("auto_cleanup", sys.argv[0])
ac = importlib.util.module_from_spec(importlib.util.spec_from_loader("auto_cleanup", loader))
loader.exec_module(ac)
'
ac_py() { python3 -c "$AC_LOAD$1" "$S/auto-cleanup"; }
quarantined() { find "$1/.satellites-quarantine" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l | tr -d ' '; } # root -> how many items are in its quarantine folder
records() { find "$HOME/.cache/satellites/auto-cleanup/moved" -type f 2>/dev/null | wc -l | tr -d ' '; }   # -> how many records of a move there are

# Watch mode, the default: a round writes down what it would delete and how much space that
# frees, and changes nothing in the roots or the simulators.
test_auto_cleanup_watch() {
  new_env auto_cleanup_watch
  local R=$T/roots/shared L=$T/roots/listed D=$HOME/Library/Developer/CoreSimulator/Devices before
  tree() { find "$T/roots" "$D" | LC_ALL=C sort; }
  mkdir -p "$R" "$L"
  echo "made by satellites setup" >"$R/.satellites-root"
  mkdd "$R/build-old" && mkdd "$R/build-fresh" && mkdd "$L/listed-old" && mkdd "$L/listed-locked"
  mksim "$JOB" "job-sim-done-aaaaaa"
  mkrec "$JOB" "job-sim-done-aaaaaa"
  old "$R/build-old" "$L/listed-old" "$L/listed-locked" "$D/$JOB"
  chmod 000 "$L/listed-locked"
  export DERIVED_DATA_ROOT=$R CLEANUP_DERIVED_ROOTS=$L
  before=$(tree 2>/dev/null)
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "a round without --apply exits 0" is "$?" 0
  check "  it names the idle build folder that it would delete, with its size and its idle time" has "$T/out" \
    "^would-delete  *[0-9.]*GB $R/build-old (build folder, idle [0-9]* days)$"
  check "  the one in the folder that you listed" has "$T/out" "^would-delete  *[0-9.]*GB $L/listed-old (build folder, idle "
  check "  it does not name the build folder that is fresh" hasnt "$T/out" "build-fresh"
  check "  nor the leftover simulator of job-sim: the automatic cleanup takes build folders, and nothing else" hasnt "$T/out" "job-sim-done"
  check "  a build folder that it cannot read gets a line: that is not the same as nothing to delete" has "$T/out" \
    "^kept  *$L/listed-locked (cannot read: Permission denied)$"
  check "  the summary: watch mode, what it would free, the free space, and that nothing was deleted" has "$T/out" \
    "^done, watch mode: it would delete 2 items and free [0-9.]* GB (by size); [0-9.]* GB are free\. Nothing was deleted\.$"
  check "the build folders are still there" test -d "$R/build-old/Build" -a -d "$L/listed-old/Build"
  check "no simulator was deleted" hasnt "$STUB_STATE/calls" "simctl delete"
  check "  and none was shut down" hasnt "$STUB_STATE/calls" "simctl shutdown"
  check "nothing changed in the roots and in the simulators: no file is gone, and none is new (no quarantine folder)" is "$(tree 2>/dev/null)" "$before"
  check "the log holds the same lines, each with its time" has "$(aclog)" "^20[0-9-]* [0-9:]* would-delete  *[0-9.]*GB $R/build-old (build folder"
  check "  the summary too" has "$(aclog)" "^20[0-9-]* [0-9:]* done, watch mode: it would delete 2 items"
  check "  it starts with the Satellites first line, so that it can move to .1 when it is large" is "$(head -1 "$(aclog)")" \
    "# Satellites log file. Satellites may move it to <name>.1 when it is large."
  check "the last run is written down for satellites status" has "$HOME/.cache/satellites/auto-cleanup/last-run" \
    "^20[0-9-]* [0-9:]*: done, watch mode: it would delete 2 items"
  "$S/auto-cleanup" --dry-run >"$T/out" 2>&1
  check "--dry-run is watch mode too" has "$T/out" "^done, watch mode: it would delete 2 items"
  check "  and deletes nothing" [ -d "$R/build-old/Build" ]
  "$S/auto-cleanup" --apply --dry-run >"$T/out" 2>&1
  check "--apply with --dry-run is refused (exit 64): they exclude each other" is "$?" 64
  check "  nothing was deleted" [ -d "$R/build-old/Build" ]
  unset CLEANUP_DERIVED_ROOTS
  chmod 755 "$L/listed-locked"
  rm -rf "$R/build-old"
  mkdir -p "$R/build-fresh/work/.git"
  old "$R/build-fresh"
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "with nothing that is safe to delete, the summary says so" has "$T/out" "^done, watch mode: nothing to delete; [0-9.]* GB are free\.$"
  "$S/auto-cleanup" --check >"$T/out" 2>&1
  check "--check exits 0 with good settings" is "$?" 0
  check "  and says what the settings are: the idle time, and the grace time that act mode always waits" has "$T/out" \
    "^satellites auto-cleanup: settings OK: build folders idle 72 h (in Xcode's own DerivedData: 24 h); act mode keeps a build folder in quarantine for 24 h, and then removes it for good$"
  CLEANUP_BUDGET_SECS=never "$S/auto-cleanup" --check >"$T/out" 2>&1
  check "--check with a bad setting exits 64" is "$?" 64
  check "  its message starts with the command that was run" has "$T/out" "^satellites auto-cleanup: CLEANUP_BUDGET_SECS must be a number"
  ACTIVE_WORK_BLOCK_ON_BOOTED=maybe "$S/auto-cleanup" --check >"$T/out" 2>&1
  check "--check with a bad setting of the gate exits 64 too: every round would stop on it" is "$?" 64
  check "  it names the setting" has "$T/out" "^satellites auto-cleanup: ACTIVE_WORK_BLOCK_ON_BOOTED must be 1 or 0"
  # As a LaunchAgent its error output goes to auto-cleanup.err, which it keeps short like the other agents do.
  : >"$HOME/Library/Logs/satellites/auto-cleanup.err"
  CLEANUP_BUDGET_SECS=never "$S/auto-cleanup" 2>>"$HOME/Library/Logs/satellites/auto-cleanup.err"
  check "a round with a bad setting ends with exit 64" is "$?" 64
  check "  its error file, empty until then, starts with the Satellites first line" is \
    "$(head -1 "$HOME/Library/Logs/satellites/auto-cleanup.err")" "# Satellites log file. Satellites may move it to <name>.1 when it is large."
  check "  and holds the error" has "$HOME/Library/Logs/satellites/auto-cleanup.err" "^satellites auto-cleanup: CLEANUP_BUDGET_SECS must be a number"
  # A round that ends before it looks is the last run all the same: status and health must not show an older one.
  check "  the last run says that the round stopped, and on which setting" has "$HOME/.cache/satellites/auto-cleanup/last-run" \
    "^20[0-9-]* [0-9:]*: stopped: CLEANUP_BUDGET_SECS must be a number, not 'never'\. Nothing was looked at\.$"
  "$S/auto-cleanup" >"$T/out" 2>&1
  CLEANUP_BUDGET_SECS=never "$S/auto-cleanup" --check >"$T/out" 2>&1
  check "  --check is no round: with the same bad setting it leaves the last run as it was" has "$HOME/.cache/satellites/auto-cleanup/last-run" \
    ": done, watch mode: nothing to delete"
  unset DERIVED_DATA_ROOT
}

# Act mode takes only what the report's checks call safe, and of that only Xcode build folders in
# the folders that you opted into: they go into quarantine, and for good when their grace time
# is over. Everything else is kept: in use, fresh, with work of yours inside, reached through a
# symlink. It deletes no simulator, whatever job-sim recorded.
test_auto_cleanup_act() {
  new_env auto_cleanup_act
  local R=$T/roots/shared L=$T/roots/listed E=$T/elsewhere X=$HOME/Library/Developer/Xcode/DerivedData
  local D=$HOME/Library/Developer/CoreSimulator/Devices d before owner dead holder named
  tree() { find "$T/roots" "$E" "$HOME/Library/Developer" "$HOME/.Trash" | LC_ALL=C sort; }
  config "PROTECTED_SIMS=$PROT\n"
  mkdir -p "$R" "$L" "$E/outside"
  echo "made by satellites setup" >"$R/.satellites-root"
  for d in old fresh open named git hg link-out archive edited; do mkdd "$R/build-$d"; done
  mkdir -p "$R/build-git/work/.git" "$R/build-hg/work/.hg" "$R/build-archive/Build/Products/MyApp.xcarchive" "$R/notes/drafts"
  # A Swift package checkout with an edit of yours. (Without git the folder there is no checkout at all: kept too.)
  mkdir -p "$R/build-edited/SourcePackages/checkouts"
  mkpkg "$R/build-edited/SourcePackages/checkouts/Pkg"
  mkdir -p "$R/build-edited/SourcePackages/checkouts/Pkg/Sources"
  echo "let answer = 43 // my fix" >"$R/build-edited/SourcePackages/checkouts/Pkg/Sources/Lib.swift"
  echo "my only copy" >"$R/build-git/work/notes.txt"
  echo "not build output" >"$R/notes/drafts/plan.txt"
  echo "outside the roots" >"$E/outside/keep.txt"
  ln -s "$E/outside" "$R/build-link-out/Build/out"
  mkdd "$E/linked-build"
  ln -s "$E/linked-build" "$R/build-link" # a symlink in the root, to a build folder outside it
  mkdd "$L/listed-old"
  mkdd "$X/App-abc" # Xcode's own DerivedData: not opted in
  # What a build folder can hold: all of it must go with the folder, and nothing else.
  mkdir -p "$R/build-old/Build/Products/Debug/deep/er/and/deeper"
  ln -s Intermediates.noindex "$R/build-old/Build/Latest" # a symlink that stays inside
  ln -s nothing-here "$R/build-old/Build/dangling"
  echo x >"$R/build-old/Build/Products/Debug/Café 1 ☕.txt"
  echo x >"$R/build-old/Build/Products/Debug/deep/er/and/deeper/read-only"
  chmod 444 "$R/build-old/Build/Products/Debug/deep/er/and/deeper/read-only"
  mkfifo "$R/build-old/Build/pipe"
  sleep 120 &
  owner=$!
  sleep 120 &
  dead=$!
  mksim "$PROT" "job-sim-mine-aaaaaa" # protected, and recorded
  mkrec "$PROT" "job-sim-mine-aaaaaa"
  mksim "$JOB" "job-sim-done-bbbbbb" # a leftover: its job is gone
  mkrec "$JOB" "job-sim-done-bbbbbb"
  mksim "$LEAK" "job-sim-leak-cccccc" Booted # the booted leftover of a killed job
  mkrec "$LEAK" "job-sim-leak-cccccc" "$dead"
  mksim "$NOREC" "job-sim-stray-dddddd" # the name prefix, but no record
  mksim "$BUSY" "job-sim-busy-eeeeee" # its job still runs
  mkrec "$BUSY" "job-sim-busy-eeeeee" "$owner"
  mksim "$OTHER" "iPhone 17" # a simulator of your own
  kill "$dead"
  wait "$dead" 2>/dev/null
  old "$T/roots" "$E" "$X" "$D"
  touch "$R/build-fresh/Build/Intermediates.noindex/f"
  (exec 3<"$R/build-open/info.plist"; echo open >"$T/held"; exec sleep 120) &
  holder=$!
  waitfor "$T/held"
  python3 -c 'import time; time.sleep(120)' "$R/build-named" &
  named=$!
  sleep 0.5
  export DERIVED_DATA_ROOT=$R CLEANUP_DERIVED_ROOTS=$L
  watched
  before=$(tree)
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a round in act mode exits 0" is "$?" 0
  check "it took the idle build folder in the root that setup made" [ ! -e "$R/build-old" ]
  check "  and the one in the folder that you listed" [ ! -e "$L/listed-old" ]
  check "it deleted no simulator: not the leftover that job-sim recorded, and none of the others" hasnt "$STUB_STATE/calls" "simctl delete"
  check "  and shut none down" hasnt "$STUB_STATE/calls" "simctl shutdown"
  check "  it said nothing about them" hasnt "$T/out" "job-sim-"
  check "a fresh build folder is kept" [ -d "$R/build-fresh/Build" ]
  check "a build folder with an open file is kept: in use" [ -d "$R/build-open/Build" ]
  check "a build folder that a command line names is kept: in use" [ -d "$R/build-named/Build" ]
  check "a build folder that holds a git repository is kept: it may hold work of yours" has "$R/build-git/work/notes.txt" "my only copy"
  check "  and so is one that holds the repository of another tool (.hg)" [ -d "$R/build-hg/work/.hg" ]
  check "a build folder with an edit of yours in a Swift package checkout is kept" has \
    "$R/build-edited/SourcePackages/checkouts/Pkg/Sources/Lib.swift" "my fix"
  check "a build folder that holds an Xcode archive is kept" [ -d "$R/build-archive/Build/Products/MyApp.xcarchive" ]
  check "a build folder with a symlink that leads out of it is kept" [ -L "$R/build-link-out/Build/out" ]
  check "  and so is what the symlink points to" has "$E/outside/keep.txt" "outside the roots"
  check "a symlink in the root is never followed: the build folder behind it is kept" [ -d "$E/linked-build/Build" ]
  check "  and so is the symlink" [ -L "$R/build-link" ]
  check "a folder that is not build output is kept" has "$R/notes/drafts/plan.txt" "not build output"
  check "Xcode's own DerivedData, which is not opted in, is kept" [ -d "$X/App-abc/Build" ]
  check "nothing else is gone: every path that is gone was in one of the two folders that it took" is \
    "$(LC_ALL=C comm -23 <(printf '%s\n' "$before") <(tree) | grep -cv -e "^$R/build-old" -e "^$L/listed-old")" 0
  check "  and nothing is new but the two quarantine folders, in the roots: nothing next to them, nothing in the Trash" is \
    "$(LC_ALL=C comm -13 <(printf '%s\n' "$before") <(tree) | grep -cv -e "^$R/\.satellites-quarantine" -e "^$L/\.satellites-quarantine")" 0
  check "one record of a move for each of the two" is "$(records)" 2
  check "one line for each item: the build folder, with its size, the time before which it is not removed, and the command that puts it back" has "$T/out" \
    "^quarantined  *[0-9.]*GB $R/build-old (build folder, idle [0-9]* days; removed for good not before 20[0-9-]* [0-9:]*; until then: $SAT_BIN auto-cleanup --restore 2[0-9a-f-]*)$"
  check "  the listed one" has "$T/out" "^quarantined  *[0-9.]*GB $L/listed-old (build folder, idle "
  check "  and no line for an item that was kept" is "$(grep -c -e '^deleted ' -e '^quarantined ' "$T/out")" 2
  check "the summary: act mode, what went into quarantine, the free space before and after, and that nothing was deleted yet" has "$T/out" \
    "^done, act mode: moved 2 items into quarantine ([0-9.]* GB); [0-9.]* GB were free before, [0-9.]* GB are free now\. 2 items wait in quarantine ($SAT_BIN auto-cleanup --list)\.$"
  check "the log holds the lines, each with its time" has "$(aclog)" "^20[0-9-]* [0-9:]* quarantined  *[0-9.]*GB $R/build-old"
  check "the last run is written down for satellites status" has "$HOME/.cache/satellites/auto-cleanup/last-run" \
    "^20[0-9-]* [0-9:]*: done, act mode: moved 2 items into quarantine"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a second round finds nothing more to take" has "$T/out" "^done, act mode: nothing was deleted; [0-9.]* GB are free\. 2 items wait in quarantine "
  kill "$holder" "$named" "$owner" 2>/dev/null
  wait "$holder" "$named" "$owner" 2>/dev/null
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "once nothing uses them, the next round takes the two build folders that were in use" test ! -e "$R/build-open" -a ! -e "$R/build-named"
  check "  and nothing else" has "$T/out" "^done, act mode: moved 2 items into quarantine ([0-9.]* GB); [0-9.]* GB were free before"
  check "  the simulator whose job has ended since is not deleted either" hasnt "$STUB_STATE/calls" "simctl delete"
  grace_over
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "when their grace time is over, a round removes the four build folders for good, with all that they hold" has "$T/out" \
    "^done, act mode: deleted 4 items and freed [0-9.]* GB (by size); "
  check "  no quarantine folder is left in the roots" test ! -e "$R/.satellites-quarantine" -a ! -e "$L/.satellites-quarantine"
  check "  and no record of a move" is "$(records)" 0
  check "  what was kept is still there" test -d "$R/build-fresh/Build" -a -d "$R/build-git/work/.git" -a -d "$E/linked-build/Build" -a -d "$X/App-abc/Build"

  # The quarantine folder must be a real folder of yours inside the root: a symlink there is never followed.
  mkdd "$R/build-next" && old "$R/build-next"
  mkdir -p "$T/away"
  ln -s "$T/away" "$R/.satellites-quarantine"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a quarantine folder that is a symlink: the build folder is kept" [ -d "$R/build-next/Build" ]
  check "  nothing was moved through the symlink" is "$(find "$T/away" -mindepth 1 | wc -l | tr -d ' ')" 0
  check "  the round says why" has "$T/out" "^kept  *$R/build-next (the quarantine folder $R/\.satellites-quarantine is not a folder of yours"
  rm "$R/.satellites-quarantine"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "without that symlink, the next round takes the folder" [ ! -e "$R/build-next" ]
  # The command that a line prints runs as it stands, also from a clone that is not in PATH (as here).
  d=$(sed -n 's/^quarantined .*; until then: \(.*\))$/\1/p' "$T/out")
  check "the command that the line prints starts with the full path of this install's satellites command" is "${d%% *}" "$SAT_BIN"
  (eval "$d") >"$T/back" 2>&1
  check "  run as it is printed, with satellites not in PATH, it puts the folder back (exit 0)" is "$?" 0
  check "  whole" [ -f "$R/build-next/Build/Intermediates.noindex/f" ]
  unset DERIVED_DATA_ROOT CLEANUP_DERIVED_ROOTS
}

# What act mode takes is one kind of item: an Xcode build folder, which Xcode's own info.plist
# proves, with nothing at its top that Xcode does not put there and no source file where Xcode
# keeps none. What else the report offers (a folder with only packages and logs, one that has only
# the marks of a build, a recording, a leftover simulator) is left to the report: a round names
# each such folder of a root, with the reason, and takes none. The idle time never shortens.
test_auto_cleanup_scope() {
  new_env auto_cleanup_scope
  mktrash
  local R=$T/roots/shared P=$HOME/Traces D=$HOME/Library/Developer/CoreSimulator/Devices A d
  left() { has "$T/out" "^left  *[0-9.]*GB $R/$1 (build folder, idle [0-9]* days; left to $SAT_BIN cleanup: $2)$"; } # folder, reason
  A=$R/MyApp-1a2b3c4d
  mkdir -p "$R" "$P/old.trace/Trace1.run"
  echo "made by satellites setup" >"$R/.satellites-root"
  echo x >"$P/old.trace/form.template"
  printf '\001\001\252\125 the rest of a raw recording\n' >"$P/instruments1A2B.ktrace" # it starts as a kernel trace file does
  # A build folder as Xcode and test-change leave one: Xcode's info.plist, and what Xcode keeps next to it.
  mkdd "$A"
  mkdir -p "$A/Logs/Build" "$A/Index.noindex/DataStore" "$A/SourcePackages/checkouts" "$A/ModuleCache.noindex" \
    "$A/test-change-runs/run-1" "$A/Build/Intermediates.noindex/MyApp.build/DerivedSources"
  echo "// a source file that Xcode generated, where it keeps those" >"$A/Build/Intermediates.noindex/MyApp.build/DerivedSources/Generated.swift"
  echo complete >"$A/test-change-runs/run-1/.satellites-run"
  : >"$A/.DS_Store"
  if ! mkpkg "$A/SourcePackages/checkouts/Pkg"; then
    skip "git cannot make a repository here: what the automatic cleanup takes was not tested"
    return
  fi
  # The marks of a build, and no info.plist of Xcode's. The second one is a project of yours that builds in its own folder.
  mkdir -p "$R/marks-only/Build/Intermediates.noindex" "$R/project/Build/Intermediates.noindex" "$R/project/Sources" "$R/project/App/MyApp.xcodeproj"
  echo x >"$R/marks-only/Build/Intermediates.noindex/f"
  echo "let mine = 1" >"$R/project/Sources/main.swift"
  # Only the packages that Xcode downloaded, or only its logs.
  mkdir -p "$R/packages-only/SourcePackages/repositories/Pkg-1a2b3c" "$R/packages-only/SourcePackages/checkouts" "$R/logs-only/Logs/Build"
  echo '{"version": 6}' >"$R/packages-only/SourcePackages/workspace-state.json"
  mkpkg "$R/packages-only/SourcePackages/checkouts/Pkg"
  /usr/bin/plutil -create xml1 "$R/logs-only/Logs/Build/LogStoreManifest.plist"
  # Xcode's info.plist, and something that Xcode does not put next to it, or a source file where Xcode keeps none.
  for d in notes sources link folder swift log-source; do mkdd "$R/with-$d"; done
  echo "my notes" >"$R/with-notes/notes.txt"
  mkdir -p "$R/with-sources/Sources" "$R/with-log-source/Logs/Build" "$R/with-folder/scm.plist"
  echo "my notes" >"$R/with-folder/scm.plist/notes.txt" # a folder under the name of a file that Xcode puts there
  echo "let mine = 2" >"$R/with-sources/Sources/Hand.swift"
  ln -s Build "$R/with-link/Latest"
  echo "let mine = 3" >"$R/with-swift/Build/Hand.swift"
  echo "let mine = 4" >"$R/with-log-source/Logs/Build/Hand.swift"
  mkdd "$R/idle-30h"
  mksim "$JOB" "job-sim-done-aaaaaa" && mkrec "$JOB" "job-sim-done-aaaaaa"
  old "$R" "$P" "$D"
  aged 30 "$R/idle-30h"
  export DERIVED_DATA_ROOT=$R CLEANUP_TRACE_ROOTS=$P

  "$S/dev-cleanup" >"$T/report" 2>&1
  check "the report, which a person reads, offers all of them as before: the build folder" has "$T/report" "^would-delete derived-data .* $A (idle 72h, not in use)$"
  for d in marks-only project packages-only logs-only with-notes with-sources with-link with-folder with-swift with-log-source; do
    check "  the report offers $d too" has "$T/report" "^would-delete derived-data .* $R/$d (idle 72h, not in use)$"
  done
  check "  and the recordings in the folder that you listed" is "$(grep -c "^would-delete instruments .* $P/" "$T/report")" 2
  check "  and the leftover simulator" has "$T/report" "^would-delete simulators .*job-sim-done-aaaaaa $JOB "

  "$S/auto-cleanup" >"$T/out" 2>&1
  check "a round in watch mode exits 0" is "$?" 0
  check "it would delete the Xcode build folder, with what Xcode and test-change keep in it" has "$T/out" \
    "^would-delete  *[0-9.]*GB $A (build folder, idle [0-9]* days)$"
  check "  and nothing else" is "$(grep -c '^would-delete ' "$T/out")" 1
  check "it looks in the build-folder root only: not in the folder of recordings, not at the simulators" has "$T/out" \
    "^looks in: $R (build folders, idle 3 days)$"
  check "  no line names a recording or a simulator" hasnt "$T/out" "$P\|job-sim-done"
  for d in marks-only project packages-only logs-only; do
    check "a folder without Xcode's info.plist ($d) is left to the report, and the line says why" left "$d" \
      "it has no info.plist in which Xcode names a workspace"
  done
  check "a build folder with a file of yours at its top is left to the report" left with-notes "it holds notes.txt at its top, which Xcode does not put there"
  check "  and so is one with a folder of sources there" left with-sources "it holds Sources at its top, which Xcode does not put there"
  check "  and one with a symlink there" left with-link "it holds Latest at its top, which Xcode does not put there"
  check "  and one with a folder there under the name of one of Xcode's files" left with-folder "it holds scm.plist at its top, which Xcode does not put there"
  check "a build folder with a source file next to the folders of its build is left to the report" left with-swift \
    "it holds a source file where Xcode keeps none (Build/Hand.swift)"
  check "  and so is one with a source file among its logs" left with-log-source "it holds a source file where Xcode keeps none (Logs/Build/Hand.swift)"
  check "the summary counts the one build folder" has "$T/out" "^done, watch mode: it would delete 1 item and free "
  HEALTH_LOW_FREE_GB=99999999 HEALTH_STOP_FREE_GB=99999999 "$S/auto-cleanup" >"$T/out" 2>&1
  check "far below the free-space lines of satellites health, the idle time is still the one of your settings: a build folder idle 30 hours is not offered" \
    hasnt "$T/out" "idle-30h"
  check "  the round offers what it offered before, and no more" is "$(grep -c '^would-delete ' "$T/out")" 1

  watched
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a round in act mode exits 0" is "$?" 0
  check "it moves the Xcode build folder into quarantine" [ ! -e "$A" ]
  check "  and only that one" is "$(grep -c '^quarantined ' "$T/out")" 1
  check "  whole: with its package checkout, its logs and its test results" test -f "$R/.satellites-quarantine"/2*/SourcePackages/checkouts/Pkg/Sources/Lib.swift \
    -a -d "$R/.satellites-quarantine"/2*/Logs/Build -a -f "$R/.satellites-quarantine"/2*/test-change-runs/run-1/.satellites-run
  check "the folders with only the marks of a build are still there" test -f "$R/marks-only/Build/Intermediates.noindex/f" -a -f "$R/project/Sources/main.swift"
  check "  and the ones with only packages or only logs" test -f "$R/packages-only/SourcePackages/workspace-state.json" -a -f "$R/logs-only/Logs/Build/LogStoreManifest.plist"
  check "  and the ones that hold something of yours" test -f "$R/with-notes/notes.txt" -a -f "$R/with-sources/Sources/Hand.swift" -a -L "$R/with-link/Latest" \
    -a -f "$R/with-folder/scm.plist/notes.txt" -a -f "$R/with-swift/Build/Hand.swift" -a -f "$R/with-log-source/Logs/Build/Hand.swift"
  check "  and the build folder that was idle for 30 hours only" [ -d "$R/idle-30h/Build" ]
  check "the recordings are still there: the .trace document, and the raw one that starts as a kernel trace file does" test -f "$P/old.trace/form.template" -a -f "$P/instruments1A2B.ktrace"
  check "  no quarantine folder was made in the folder of the recordings" [ ! -e "$P/.satellites-quarantine" ]
  check "no simulator was deleted" hasnt "$STUB_STATE/calls" "simctl delete"
  check "the round names the folders that it leaves to the report again" is "$(grep -c '^left ' "$T/out")" 10
  grace_over
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "when its grace time is over, the one build folder is removed for good" has "$T/out" "^done, act mode: deleted 1 item and freed "
  check "  everything else is where it was" test -d "$R/marks-only" -a -d "$R/project" -a -d "$R/packages-only" -a -d "$R/logs-only" -a -d "$R/with-notes" \
    -a -d "$R/with-sources" -a -d "$R/with-link" -a -d "$R/with-folder" -a -d "$R/with-swift" -a -d "$R/with-log-source" -a -d "$R/idle-30h" -a -d "$P/old.trace" -a -f "$P/instruments1A2B.ktrace"
  "$S/dev-cleanup" delete "$R/packages-only" --apply >"$T/del" 2>&1
  check "a person can still move such a folder to the Trash, with the command of the report (exit 0)" is "$?" 0
  check "  it is in the Trash, whole" test -f "$HOME/.Trash/packages-only "*/SourcePackages/workspace-state.json
  unset DERIVED_DATA_ROOT CLEANUP_TRACE_ROOTS
}

# The checks run again right before each move, and once more after the move into the
# quarantine folder: what changed since the round first looked is kept, or put back.
test_auto_cleanup_recheck() {
  new_env auto_cleanup_recheck
  local R=$T/roots/shared Q namer
  Q=$R/.satellites-quarantine
  mkdir -p "$R"
  echo "made by satellites setup" >"$R/.satellites-root"
  export DERIVED_DATA_ROOT=$R
  watched
  # The second list of the devices is the gate's, right before the first move: after the round
  # looked at the folder, and before the checks of the move run.
  mkdd "$R/build-late" && old "$R/build-late"
  on_list 2 fresh ": >'$R/build-late/Build/written-after-the-look'"
  STUB_AFTER_LIST=$T/fresh "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a file written into a build folder after the round looked at it: the round still exits 0" is "$?" 0
  check "  the folder is kept" [ -f "$R/build-late/Build/written-after-the-look" ]
  check "  the round says so: the checks ran again right before the move" has "$T/out" "^kept  *$R/build-late (changed recently)$"
  check "  nothing was deleted" has "$T/out" "^done, act mode: nothing was deleted"
  check "  no quarantine folder is left" [ ! -e "$Q" ]
  rm -rf "$R/build-late"

  # Something that is not Xcode's, put at the top of a build folder after the round looked at it.
  mkdd "$R/build-noted" && old "$R/build-noted"
  on_list 2 noted "echo 'my notes' >'$R/build-noted/notes.txt' && touch -t 202001010000 '$R/build-noted/notes.txt' '$R/build-noted'"
  STUB_AFTER_LIST=$T/noted "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a file of yours that arrives at the top of a build folder after the round looked at it: the folder is kept" has "$R/build-noted/notes.txt" "my notes"
  check "  the round says why" has "$T/out" "^kept  *$R/build-noted (it holds notes.txt at its top, which Xcode does not put there)$"
  rm -rf "$R/build-noted"

  # A change between the last check and the move: seen in the quarantine folder, and put back.
  mkdd "$R/build-moved" && old "$R/build-moved"
  ITEM=$R/build-moved ac_py '
real = ac.rename_excl_at
def late(from_fd, name, to_fd, new):
    if not os.environ.get("DONE"):
        os.environ["DONE"] = "1"
        open(os.path.join(os.environ["ITEM"], "Build", "written-during-the-move"), "w").close()
    return real(from_fd, name, to_fd, new)
ac.rename_excl_at = late
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "a file written into a build folder between the last check and the move: the folder is put back" [ -f "$R/build-moved/Build/written-during-the-move" ]
  check "  whole" [ -f "$R/build-moved/Build/Intermediates.noindex/f" ]
  check "  the round says so" has "$T/out" \
    "^put-back  *$R/build-moved (something in it changed since the checks before its move, seen right after the move into the quarantine folder; it is at its path again)$"
  check "  no quarantine folder is left" [ ! -e "$Q" ]
  check "  and no record of the move" is "$(records)" 0
  rm -rf "$R/build-moved"

  # A build that starts at the moment of the move: it has a file of the folder open, and makes
  # the folder anew at the old path. The folder cannot go back, so it waits in quarantine.
  mkdd "$R/build-taken" && old "$R/build-taken"
  ITEM=$R/build-taken HOLD=$T/holder ac_py '
import subprocess
real = ac.rename_excl_at
def taken(from_fd, name, to_fd, new):
    if os.environ.get("DONE"):
        return real(from_fd, name, to_fd, new)
    os.environ["DONE"] = "1"
    item = os.environ["ITEM"]
    holder = subprocess.Popen(["/bin/sleep", "60"], stdin=open(os.path.join(item, "info.plist")))
    with open(os.environ["HOLD"], "w") as f:
        f.write(str(holder.pid))
    real(from_fd, name, to_fd, new)
    os.mkdir(item)
ac.rename_excl_at = taken
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "a build folder that is in use right after the move, and whose old path exists again: it waits in quarantine, whole" \
    test -f "$Q"/2*/Build/Intermediates.noindex/f
  check "  the folder that was made anew at the old path is left alone" [ -d "$R/build-taken" ]
  check "  the round says that it waits there, and why it could not go back" has "$T/out" \
    "^waiting  *$Q/2[0-9a-f-]* (was $R/build-taken: in use, seen right after its move; it could not go back, because its old path exists again)$"
  check "  the record of the move is kept" is "$(records)" 1
  check "  the summary counts it" has "$T/out" "^done, act mode: moved 1 item into quarantine .* 1 item waits in quarantine ($SAT_BIN auto-cleanup --list)\.$"
  grace_over
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "when its grace time is over, while a process still has a file of it open: the next round leaves it there" test -f "$Q"/2*/Build/Intermediates.noindex/f
  check "  and says so" has "$T/out" "^waiting  *$Q/2[0-9a-f-]* (was $R/build-taken: in use; it is removed when nothing uses it)$"
  kill "$(cat "$T/holder")" 2>/dev/null
  while alive "$(cat "$T/holder")"; do sleep 0.1; done
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "once nothing uses it, the next round in act mode removes it for good" [ ! -e "$Q" ]
  check "  and says so" has "$T/out" "^deleted  *[0-9.]*GB $R/build-taken (in quarantine for 25 h; nothing changed in it)$"
  check "  its record is gone" is "$(records)" 0
  check "  the folder at the old path is still there" [ -d "$R/build-taken" ]
  rmdir "$R/build-taken"

  # A job that names a file that it will write into a build folder, by a relative path from its
  # working folder. The file is not there yet: the folder is in use all the same.
  mkdd "$R/build-out" && old "$R/build-out"
  (cd "$T/roots" && exec python3 -c 'import time; time.sleep(120)' --out=shared/build-out/Build/result.json) &
  namer=$!
  sleep 1 # until ps and lsof show it
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "a build folder in which a running job names a file that is not there yet (a relative path): watch mode does not offer it" hasnt "$T/out" "build-out"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  act mode leaves it where it is" [ -f "$R/build-out/Build/Intermediates.noindex/f" ]
  check "  and moves nothing into quarantine" [ ! -e "$Q" ]
  mktrash
  "$S/dev-cleanup" delete "$R/build-out" --apply >"$T/del" 2>&1
  check "  cleanup delete refuses it too (exit 1)" is "$?" 1
  check "  as in use" has "$T/del" "refusing $R/build-out: in use"
  kill "$namer" 2>/dev/null
  wait "$namer" 2>/dev/null
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "once that job has ended, the next round takes the folder" [ ! -e "$R/build-out" ]
  "$S/auto-cleanup" --restore "$R/build-out" >"$T/out" 2>&1
  rm -rf "$R/build-out"

  # A root that you listed through a symlink: a build names its folders by that path. A command
  # that starts at the moment of the move, and names the folder so, has no file of it open yet:
  # the folder is in use all the same, and goes back.
  mkdir -p "$T/real-root"
  ln -s "$T/real-root" "$T/via-link"
  mkdd "$T/real-root/build-named" && old "$T/real-root/build-named"
  CLEANUP_DERIVED_ROOTS=$T/via-link watched
  CLEANUP_DERIVED_ROOTS=$T/via-link NAMED=$T/via-link/build-named HOLD=$T/namer ac_py '
import subprocess
real = ac.rename_excl_at
def named(from_fd, name, to_fd, new):
    if not os.environ.get("DONE"):
        os.environ["DONE"] = "1"
        namer = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)", os.environ["NAMED"]])
        with open(os.environ["HOLD"], "w") as f:
            f.write(str(namer.pid))
        import time
        time.sleep(1)  # until ps shows it
    return real(from_fd, name, to_fd, new)
ac.rename_excl_at = named
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "a build folder that a command names through the symlink of its root, right at the move: it is put back" \
    [ -f "$T/real-root/build-named/Build/Intermediates.noindex/f" ]
  check "  the round says why" has "$T/out" "^put-back  *$T/real-root/build-named (in use, seen right after the move"
  check "  no quarantine folder is left in that root" [ ! -e "$T/real-root/.satellites-quarantine" ]
  kill "$(cat "$T/namer")" 2>/dev/null
  while alive "$(cat "$T/namer")"; do sleep 0.1; done
  CLEANUP_DERIVED_ROOTS=$T/via-link "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "once that command has ended, the next round takes the folder: found under the real path of the root" [ ! -e "$T/real-root/build-named" ]
  check "  the symlink of the root is still there" [ -L "$T/via-link" ]
  unset DERIVED_DATA_ROOT
}

# A round that dies between two steps leaves the folder either at its path or in the quarantine
# folder of its root, with a record. A later round in act mode goes on from there, and every
# check runs again before the folder is removed for good. A removal starts only after its
# record says so, on the disk, and it is never taken up again: what a removal that did not
# reach its end has left stays until a person puts it back or removes it. Only a folder with
# a record is ever removed from a quarantine folder.
test_auto_cleanup_crash() {
  new_env auto_cleanup_crash
  local R=$T/roots/shared M=$HOME/.cache/satellites/auto-cleanup/moved Q entry f n never
  Q=$R/.satellites-quarantine
  never="the automatic cleanup never removes it: put it back with $SAT_BIN auto-cleanup --restore 2[0-9a-f-]*, or remove it by hand"
  mkdir -p "$R" "$T/outside"
  echo "made by satellites setup" >"$R/.satellites-root"
  echo "outside the roots" >"$T/outside/keep.txt"
  export DERIVED_DATA_ROOT=$R
  watched

  mkdd "$R/build-a" && old "$R/build-a"
  ac_py 'ac.settle = lambda *a: os._exit(9)
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "(a round that dies right after it moved a build folder, before it looked at it there: exit 9)" is "$?" 9
  check "  the folder is in the quarantine folder of its root, whole" test -f "$Q"/2*/Build/Intermediates.noindex/f
  check "  and no longer at its path" [ ! -e "$R/build-a" ]
  check "  one record of the move is there" is "$(records)" 1
  entry=$(ls "$Q")
  mkdir -p "$Q/not-moved-here"
  echo "mine" >"$Q/not-moved-here/keep.txt"
  ln -s "$T/outside" "$Q/$entry/Build/out" # a symlink that leads out of the root
  old "$Q/$entry"                          # (in a test, the date of that new entry can be set back)
  grace_over
  mv "$R/.satellites-root" "$T/mark"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "in a root that is no longer opted in, a round in act mode removes nothing from quarantine" [ -f "$Q/$entry/info.plist" ]
  check "  it says why, and how to put the folder back" has "$T/out" \
    "^waiting  *$Q/$entry (was $R/build-a: its root is no longer a folder that the automatic cleanup looks in; put it back with: $SAT_BIN auto-cleanup --restore $entry)$"
  mv "$T/mark" "$R/.satellites-root"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "when its grace time is over, the next round in act mode removes it for good (exit 0)" is "$?" 0
  check "  the folder is gone" [ ! -e "$Q/$entry" ]
  check "  its record is gone" is "$(records)" 0
  check "  the round says so: every check ran again first" has "$T/out" "^deleted  *[0-9.]*GB $R/build-a (in quarantine for 25 h; nothing changed in it)$"
  check "  a symlink inside it was removed, not followed: what it points to is still there" has "$T/outside/keep.txt" "outside the roots"
  check "a folder in the quarantine folder without a record of a move is never removed" has "$Q/not-moved-here/keep.txt" "mine"
  check "  the round says so" has "$T/out" "^kept  *$Q/not-moved-here (.*no record of a move"
  rm -rf "$Q"

  mkdd "$R/build-b" && mkdir -p "$R/build-b/Build/Products/a/b"
  for f in 1 2 3 4 5 6; do echo x >"$R/build-b/Build/Products/a/b/$f"; done
  old "$R/build-b"
  ac_py 'ac.rename_excl_at = lambda *a: os._exit(9)
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "a round that dies right before the move: the folder is still at its path, whole" [ -f "$R/build-b/Build/Intermediates.noindex/f" ]
  check "  the record of the move that never happened is left" is "$(records)" 1
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "the next round drops that record, and takes the folder like any other" [ ! -e "$R/build-b" ]
  check "  one record is left: that of the move that happened" is "$(records)" 1
  check "  and one folder in quarantine" is "$(quarantined "$R")" 1

  # A round that dies in the middle of a removal (the third file that it would remove ends it).
  grace_over
  ac_py 'real, n = os.unlink, [0]
def dies(*a, **k):
    n[0] += 1
    if n[0] > 2:
        os._exit(9)
    return real(*a, **k)
os.unlink = dies
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "(a round that dies in the middle of a removal: exit 9)" is "$?" 9
  entry=$(ls "$Q")
  n=$(find "$Q/$entry" | wc -l | tr -d ' ')
  check "  a part of the folder is left in quarantine, and a part of it is gone" test "$n" -gt 1 -a "$n" -lt 14
  check "  its record, which was on the disk before the first file went, says that the removal has begun" is "$(grep -l '"removing": true' "$M"/2* | wc -l | tr -d ' ')" 1
  echo "let saved = 1 // after the crash" >"$Q/$entry/Saved.swift"
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "a round in watch mode says that this folder stays" has "$T/out" \
    "^kept  *$Q/$entry (was $R/build-b: its removal began and did not end, so it is no longer whole; $never)$"
  check "  it does not count it as something that act mode would delete" has "$T/out" "^done, watch mode: nothing to delete; "
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "the next round in act mode does not go on with that removal (exit 0)" is "$?" 0
  check "  what was left is still there, and so is a file that was saved into it after the crash" test "$(find "$Q/$entry" | wc -l | tr -d ' ')" = "$((n + 1))" \
    -a -f "$Q/$entry/Saved.swift"
  check "  the round says that it stays, and what to do" has "$T/out" \
    "^kept  *$Q/$entry (was $R/build-b: its removal began and did not end, so it is no longer whole; $never)$"
  check "  its last line counts it" has "$T/out" \
    "^done, act mode: nothing was deleted; [0-9.]* GB are free\. 1 item waits in quarantine ($SAT_BIN auto-cleanup --list)\. 1 item there stays until you put it back or remove it by hand\.$"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a later round leaves it alone too" [ -f "$Q/$entry/Saved.swift" ]
  check "  it does not name it again, but still counts it" test "$(grep -c "^kept " "$T/out")" = 0 -a \
    "$(grep -c "1 item there stays until you put it back or remove it by hand" "$T/out")" = 1
  "$S/auto-cleanup" --list >"$T/list" 2>&1
  check "--list says that it is kept, and why, and gives no time of a removal for it" has "$T/list" \
    "$R/build-b (in $Q/$entry; kept: its removal began and did not end, so it is no longer whole: the automatic cleanup never removes it)$"
  "$S/auto-cleanup" --restore "$entry" >"$T/out" 2>"$T/err"
  check "--restore puts back what is left of it, and says that this is a failure (exit 1): the folder is not whole" is "$?" 1
  check "  what was left is at the old path again, with the file that was saved into it" test -f "$R/build-b/Saved.swift" -a ! -e "$Q/$entry"
  check "  the message says that it is not whole" has "$T/err" \
    "^satellites auto-cleanup: $R/build-b is at its path again, but it is not whole: its removal had begun, and what was removed of it is gone\.$"
  check "  the log line says so too" has "$(aclog)" " restored  *[0-9.]*GB $R/build-b (from its quarantine folder, where it was $entry; its removal had begun, so it is not whole)$"
  check "  its record is gone" is "$(records)" 0
  rm -rf "$R/build-b"

  # TERM in the middle of a removal (launchd stops the job, setup switches the mode): a removal
  # that has begun runs to its end, and then the round ends, and says so in its last line.
  mkdd "$R/build-e" && mkdir -p "$R/build-e/Build/locked" && echo x >"$R/build-e/Build/locked/f"
  mkdd "$R/build-f"
  old "$R/build-e" "$R/build-f"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  grace_over 25 build-f
  PIDFILE=$T/in-removal ac_py 'import time
real = ac.remove_tree
def slow(*a):
    with open(os.environ["PIDFILE"], "w") as f:
        f.write(str(os.getpid()))
    time.sleep(3)
    return real(*a)
ac.remove_tree = slow
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1 &
  f=$!
  waitfor "$T/in-removal"
  kill -TERM "$(cat "$T/in-removal")"
  wait "$f"
  check "a round that gets TERM in the middle of a removal ends with exit 143 (128 + TERM)" is "$?" 143
  check "  the removal that had begun ran to its end first: that folder is gone, whole" is "$(quarantined "$R")" 1
  check "  its line is in the log" has "$T/out" "^deleted  *[0-9.]*GB $R/build-f (in quarantine for 25 h; nothing changed in it)$"
  check "  the last line says that the round was interrupted, and what it had done" has "$T/out" \
    "^stopped: the round was interrupted; nothing more was deleted\. Before that, in act mode: deleted 1 item and freed [0-9.]* GB (by size); .* 1 item waits in quarantine "
  check "  the other folder is in quarantine, whole" test -f "$Q"/2*/Build/locked/f -a -f "$Q"/2*/Build/Intermediates.noindex/f
  check "  no record says that a removal has begun" is "$(grep -l '"removing"' "$M"/2* 2>/dev/null | wc -l | tr -d ' ')" 0

  # A removal starts only once its record says so, on the disk. On a disk so full that the
  # record cannot be written, nothing of the folder is removed.
  grace_over
  ac_py 'def full(fd):
    raise OSError(28, "No space left on device")
ac.synced = full
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "a round that cannot write down that a removal begins (a full disk) exits 0" is "$?" 0
  check "  it removes nothing of the folder" is "$(find "$Q"/2* | wc -l | tr -d ' ')" 7
  check "  and says why" has "$T/out" \
    "^waiting  *$Q/2[0-9a-f-]* (was $R/build-e: the record that its removal begins could not be written (No space left on device): nothing of it was removed)$"
  check "  the record that is there does not say that a removal has begun" is "$(grep -l '"removing"' "$M"/2* 2>/dev/null | wc -l | tr -d ' ')" 0

  # A file that cannot be removed: no mode is changed to remove it. The removal stops there, and
  # is never taken up again, also when the file can be removed later.
  chmod 555 "$Q"/2*/Build/locked
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a round with a file that it cannot remove (in a folder without write permission) exits 0" is "$?" 0
  check "  the file is left where it was" test -f "$Q"/2*/Build/locked/f
  check "  the round names it, and says that the folder stays" has "$T/out" \
    "^kept  *$Q/2[0-9a-f-]* (was $R/build-e: its removal began and stopped at Build/locked/f (Permission denied), so it is no longer whole; $never)$"
  check "  the mode of its folder is as it was" is "$(stat -f %Lp "$Q"/2*/Build/locked)" 555
  chmod 755 "$Q"/2*/Build/locked
  echo "written after the removal stopped" >"$Q/$(ls "$Q")/Build/new.txt"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "once the file can be removed, the next round still does not go on: what is left stays, with what was written into it since" \
    test -f "$Q"/2*/Build/locked/f -a -f "$Q"/2*/Build/new.txt
  "$S/auto-cleanup" --list >"$T/list" 2>&1
  check "  --list says why it is kept" has "$T/list" \
    "$R/build-e (in $Q/2[0-9a-f-]*; kept: its removal began and stopped at Build/locked/f (Permission denied), so it is no longer whole: the automatic cleanup never removes it)$"
  rm -rf "$Q"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "after a person has removed it by hand, the next round drops its record" is "$(records)" 0

  mkdd "$R/build-d" && old "$R/build-d"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  entry=$(ls "$Q")
  mv "$Q/$entry" "$T/moved-away"
  mkdir -p "$Q/$entry"
  echo "another folder" >"$Q/$entry/keep.txt"
  grace_over
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "another folder under the name of a recorded one in the quarantine folder is never removed" has "$Q/$entry/keep.txt" "another folder"
  check "  the round says so" has "$T/out" "^kept  *$Q/$entry (was $R/build-d: it is not the folder that was moved there; $never)$"
  "$S/auto-cleanup" --restore "$entry" >"$T/out" 2>&1
  check "  --restore refuses it too (exit 1)" is "$?" 1
  check "  and leaves it where it is" has "$Q/$entry/keep.txt" "another folder"
  unset DERIVED_DATA_ROOT
}

# A round never runs while a build or a test runs or holds a slot. When a check cannot run, it
# deletes nothing and says why. It ends at its time limit, and the off file stops every delete.
test_auto_cleanup_gate() {
  new_env auto_cleanup_gate
  local R=$T/roots/shared W=$HOME/.cache/satellites/auto-cleanup bg sl
  mkdir -p "$R"
  echo "made by satellites setup" >"$R/.satellites-root"
  mkdd "$R/build-old" && old "$R/build-old"
  export DERIVED_DATA_ROOT=$R
  watched

  HEAVY_MIN=1 HEAVY_MAX=1 "$S/heavy-slot" -- sh -c 'echo $$ >"$0"; while [ ! -e "$1" ]; do sleep 0.1; done' \
    "$T/pid1" "$T/release1" >"$T/bg" 2>&1 &
  bg=$!
  waitfor "$T/pid1"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "while a job holds a heavy slot, a round in act mode is skipped (exit 0)" is "$?" 0
  check "  it says why and how much space is free, in its one line" has "$T/out" \
    "^skipped: a build or a test holds a slot (heavy slot 1); nothing was looked at, and nothing was deleted\. [0-9.]* GB are free\.$"
  check "  and prints no other line" is "$(wc -l <"$T/out" | tr -d ' ')" 1
  check "  nothing was deleted" [ -d "$R/build-old/Build" ]
  check "  the log has the line" has "$(aclog)" "^20[0-9-]* [0-9:]* skipped: a build or a test holds a slot (heavy slot 1)"
  check "  and so has the last run, for satellites status" has "$W/last-run" ": skipped: a build or a test holds a slot"
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "a round in watch mode is skipped too: it does not even look" has "$T/out" "^skipped: .*nothing was looked at"
  touch "$T/release1"
  wait "$bg"
  BUILD_LOCK_SLOTS=1 XCODEBUILD_REAL=$STUBS/xcodebuild-real STUB_HOLD=$T/release2 "$S/xcodebuild-lock" build -scheme App >"$T/bg" 2>&1 &
  bg=$!
  waitfor "$STUB_STATE/calls" "xcodebuild-real build -scheme App"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "while a build holds a build slot, a round is skipped (exit 0)" is "$?" 0
  check "  it says which slot" has "$T/out" "^skipped: a build or a test holds a slot (build slot 1)"
  check "  nothing was deleted" [ -d "$R/build-old/Build" ]
  touch "$T/release2"
  wait "$bg"
  sleep 30 &
  sl=$!
  ACTIVE_WORK_PROCESSES="sleep" "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "while the active-work gate says BUSY, a round is skipped (exit 0)" is "$?" 0
  check "  it names the process" has "$T/out" "^skipped: a build or a test is running (sleep); nothing was looked at"
  check "  nothing was deleted" [ -d "$R/build-old/Build" ]
  kill "$sl"
  wait "$sl" 2>/dev/null

  PROTECTED_SIMS=$PROT "$S/auto-cleanup" --apply >"$T/out" 2>"$T/err"
  check "when the gate cannot tell (a protected simulator is missing), the round stops (exit 20)" is "$?" 20
  check "  it says why" has "$T/out" "^stopped: the active-work gate cannot tell whether work runs (a protected simulator is missing: udid=$PROT); nothing was looked at, and nothing was deleted\. [0-9.]* GB are free\.$"
  check "  on stderr too, for the error log of the LaunchAgent" has "$T/err" "^satellites auto-cleanup: stopped: the active-work gate cannot tell"
  check "  nothing was deleted" [ -d "$R/build-old/Build" ]
  ac_py 'def broken(*a, **k):
    raise ac.satlib.ScanFailed("process scan failed: the test broke it")
ac.satlib.InUse = broken
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "when the in-use check cannot run, the round stops (exit 20)" is "$?" 20
  check "  it says which check, and that nothing was deleted" has "$T/out" \
    "^stopped: a check could not run (process scan failed: the test broke it); nothing was deleted\. [0-9.]* GB are free\.$"
  check "  nothing was deleted" [ -d "$R/build-old/Build" ]
  check "  no quarantine folder was made" [ ! -e "$R/.satellites-quarantine" ]

  # What a round deletes must be written down: without its log, or without the record of a move, nothing goes.
  mv "$(aclog)" "$T/log-aside" && mkdir "$(aclog)"
  "$S/auto-cleanup" --apply >"$T/out" 2>"$T/err"
  check "a log that cannot be written: the round ends before it looks (exit 1)" is "$?" 1
  check "  it says so on stderr" has "$T/err" "^satellites auto-cleanup: cannot write the log $(aclog) "
  check "  nothing was deleted" [ -d "$R/build-old/Build" ]
  check "  the last run says so too: satellites status and health do not show an older round" has "$W/last-run" \
    "^20[0-9-]* [0-9:]*: stopped: the log $(aclog) cannot be written (.*): the round ended there\.$"
  rmdir "$(aclog)" && mv "$T/log-aside" "$(aclog)"
  ac_py 'def full(fd):
    raise OSError(28, "No space left on device")
ac.synced = full
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "a record of the move that cannot be written to the disk (it is full): the build folder is not moved" [ -d "$R/build-old/Build" ]
  check "  the round says why" has "$T/out" "^kept  *$R/build-old (the record of its move could not be written (No space left on device))$"
  check "  no half-written record is left" is "$(records)" 0
  check "  and no quarantine folder" [ ! -e "$R/.satellites-quarantine" ]

  mkdir -p "$HOME/.config/satellites"
  touch "$HOME/.config/satellites/auto-cleanup-off"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "while the off file exists, a round in act mode deletes nothing (exit 0)" is "$?" 0
  check "  the folder is still there" [ -d "$R/build-old/Build" ]
  check "  it says what it would delete" has "$T/out" "^would-delete  *[0-9.]*GB $R/build-old "
  check "  and that it is paused, and by which file" has "$T/out" \
    "^done, act mode, paused by $HOME/.config/satellites/auto-cleanup-off: it would delete 1 item and free .* Nothing was deleted\.$"
  rm "$HOME/.config/satellites/auto-cleanup-off"

  # The time limit: reached after the first folder is in quarantine (the test moves the clock), the round ends there.
  mkdd "$R/build-second" && old "$R/build-second"
  ac_py 'import time
real, jump = ac.settle, [0.0]
ac.clock = lambda: time.monotonic() + jump[0]
def then_late(*a):
    out = real(*a)
    jump[0] = 10.0 ** 6
    return out
ac.settle = then_late
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "a round that reaches its time limit after one folder ends there (exit 0)" is "$?" 0
  check "  the first folder is in quarantine" [ ! -e "$R/build-old" ]
  check "  the second one waits for the next round" [ -d "$R/build-second/Build" ]
  check "  the summary says so" has "$T/out" \
    "^done, act mode: moved 1 item into quarantine .* The time limit of 900 s is reached: the rest waits for the next round\. 1 item waits in quarantine "
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "the next round takes the rest" [ ! -e "$R/build-second" ]

  # Work that starts during a round: the round asks again before each move, and ends there.
  # (The third list of the devices is the gate's, right before the second move.)
  mkdd "$R/build-fourth" && mkdd "$R/build-third" && old "$R/build-fourth" "$R/build-third"
  on_list 3 job "'$S/heavy-slot' -- sh -c 'echo \$\$ >\"\$0\"; while [ ! -e \"\$1\" ]; do sleep 0.1; done' '$T/pid4' '$T/release4' >/dev/null 2>&1 &
while [ ! -s '$T/pid4' ]; do sleep 0.1; done"
  STUB_AFTER_LIST=$T/job HEAVY_MIN=1 HEAVY_MAX=1 "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a job that takes a heavy slot during a round: the round still exits 0" is "$?" 0
  check "  the folder that went into quarantine before that is gone from its path" [ ! -e "$R/build-fourth" ]
  check "  the next one is kept: the round asked again before it took that one" [ -d "$R/build-third/Build" ]
  check "  the summary says why the round ended there" has "$T/out" \
    "^done, act mode: moved 1 item into quarantine .* Then a build or a test holds a slot (heavy slot 1): the rest waits for the next round\. 3 items wait in quarantine "
  touch "$T/release4"
  while alive "$(cat "$T/pid4")"; do sleep 0.1; done

  # The off file while items wait in quarantine: nothing is removed, and each one can still be put back.
  grace_over
  touch "$HOME/.config/satellites/auto-cleanup-off"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "while the off file exists, nothing is removed from quarantine, also after the grace time" is "$(quarantined "$R")" 3
  check "  the round says what act mode would remove" has "$T/out" \
    "^would-delete  *[0-9.]*GB $R/.satellites-quarantine/2[0-9a-f-]* (was $R/build-old: in quarantine for 25 h; its grace time is over and its checks pass, so act mode removes it for good)$"
  "$S/auto-cleanup" --restore "$R/build-old" >"$T/out" 2>&1
  check "  --restore still puts an item back" [ -d "$R/build-old/Build" ]
  rm "$HOME/.config/satellites/auto-cleanup-off"

  # Two rounds at the same moment: the second one does nothing.
  HELD=$T/lock-held RELEASE=$T/release3 ac_py 'import time
lock = ac.take_lock()
with open(os.environ["HELD"], "w") as f:
    f.write("held\n")
while not os.path.exists(os.environ["RELEASE"]):
    time.sleep(0.1)' &
  bg=$!
  waitfor "$T/lock-held"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "while another round runs, a second one does nothing (exit 0)" is "$?" 0
  check "  it says so" has "$T/out" "^satellites auto-cleanup: another round runs now"
  check "  nothing was deleted" [ -d "$R/build-third/Build" ]
  "$S/auto-cleanup" --restore "$R/build-second" >"$T/out" 2>&1
  check "  --restore waits for it too: nothing is moved while a round runs (exit 1)" is "$?" 1
  check "  it says so" has "$T/out" "^satellites auto-cleanup: a round runs now; run this again when it has ended\. Nothing was moved\.$"
  touch "$T/release3"
  wait "$bg"
  unset DERIVED_DATA_ROOT
}

# Act mode makes a wrong delete recoverable. It moves a build folder into the quarantine folder
# of its root and keeps it there for the grace time (24 h), whatever the free space is. Only
# then, and only when every check passes again, is the folder removed for good. --list shows
# what waits there, with the true time of each one, and --restore puts one folder back; neither
# of the two needs the settings of the cleanup.
test_auto_cleanup_grace() {
  new_env auto_cleanup_grace
  local R=$T/roots/shared L=$T/roots/listed M=$HOME/.cache/satellites/auto-cleanup/moved Q entry holder said never n
  Q=$R/.satellites-quarantine
  never="the automatic cleanup never removes it: put it back with $SAT_BIN auto-cleanup --restore 2[0-9a-f-]*, or remove it by hand"
  not_before() { sed -n "s|.*$1.*removed for good not before \(20[0-9-]* [0-9:]*\).*|\1|p" "$2" | head -1; } # old path, file -> the time that its line gives
  within() { # time, from, to -> 0 when the time (YYYY-MM-DD HH:MM) is later than now + from, and not later than now + to (offsets of date -v)
    [ "$1" \> "$(date -v"$2" '+%Y-%m-%d %H:%M')" ] && [ ! "$1" \> "$(date -v"$3" '+%Y-%m-%d %H:%M')" ]
  }
  mkdir -p "$R" "$L/.satellites-quarantine" "$T/cwd"
  echo "made by satellites setup" >"$R/.satellites-root"
  mkdd "$R/build-old" && echo "the only copy" >"$R/build-old/Build/kept.txt"
  mkdd "$L/listed-old"
  old "$T/roots"
  export DERIVED_DATA_ROOT=$R CLEANUP_DERIVED_ROOTS=$L
  watched
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a round in act mode exits 0" is "$?" 0
  check "an idle build folder leaves its path" [ ! -e "$R/build-old" ]
  entry=$(ls "$Q" 2>/dev/null)
  check "  it is in the quarantine folder of its root, whole" has "$Q/$entry/Build/kept.txt" "the only copy"
  check "  the round says so, with the time before which it is not removed and the command that puts it back" has "$T/out" \
    "^quarantined  *[0-9.]*GB $R/build-old (build folder, idle [0-9]* days; removed for good not before 20[0-9-]* [0-9:]*; until then: $SAT_BIN auto-cleanup --restore $entry)$"
  said=$(not_before "$R/build-old" "$T/out")
  check "  that time is 24 hours from now" within "$said" +1435M +24H
  check "the last line counts what waits" has "$T/out" \
    "^done, act mode: moved 2 items into quarantine ([0-9.]* GB); [0-9.]* GB were free before, [0-9.]* GB are free now\. 2 items wait in quarantine ($SAT_BIN auto-cleanup --list)\.$"
  "$S/auto-cleanup" --list >"$T/list" 2>&1
  check "--list exits 0" is "$?" 0
  check "  it names the build folder: its name there, its size, its old path, where it is, and the time before which it is not removed" has "$T/list" \
    "^$entry  *[0-9.]*GB  $R/build-old (in $Q/$entry; removed for good not before 20[0-9-]* [0-9:]*)$"
  check "  that is the time that the round said" is "$(not_before "$R/build-old" "$T/list")" "$said"
  check "  and the command that puts one back, with the full path of satellites" has "$T/list" "^Put one back with: $SAT_BIN auto-cleanup --restore NAME "
  "$S/setup" --status >"$T/status" 2>&1
  check "satellites status counts them, and names the two commands" has "$T/status" \
    "^auto-cleanup: 2 item(s) wait in quarantine ($SAT_BIN auto-cleanup --list names each one; --restore NAME puts one back)$"

  # Put back.
  "$S/auto-cleanup" --restore "$entry" >"$T/out" 2>&1
  check "--restore with the name of an item puts it back (exit 0)" is "$?" 0
  check "  it is at its old path again, whole" has "$R/build-old/Build/kept.txt" "the only copy"
  check "  the command says so" has "$T/out" "^restored  *[0-9.]*GB $R/build-old (from its quarantine folder, where it was $entry)$"
  check "  and so does the log" has "$(aclog)" " restored  *[0-9.]*GB $R/build-old "
  check "  the quarantine folder, which a round made and which is empty again, is gone" [ ! -e "$Q" ]
  check "  the record of that move is gone" is "$(records)" 1
  "$S/auto-cleanup" --restore "$L/listed-old" >"$T/out" 2>&1
  check "--restore takes the old path of an item too (exit 0)" is "$?" 0
  check "  the item is back" [ -d "$L/listed-old/Build" ]
  check "a quarantine folder that was there before the first round is never removed, also when it is empty again" [ -d "$L/.satellites-quarantine" ]
  "$S/auto-cleanup" --restore "$entry" >"$T/out" 2>&1
  check "--restore of a name that is not in quarantine fails (exit 1)" is "$?" 1
  check "  it names --list" has "$T/out" "^satellites auto-cleanup: nothing in quarantine has the name or the old path $entry (see: $SAT_BIN auto-cleanup --list)"
  "$S/auto-cleanup" --list >"$T/list" 2>&1
  check "--list then says that nothing waits" has "$T/list" "^satellites auto-cleanup: nothing waits in quarantine$"

  # The grace time holds whatever the free space is. The STOP line of satellites health is far
  # above the free space of this disk here, and so is its LOW-DISK line.
  mkdd "$R/build-one" && mkdd "$R/build-two" && mkdd "$R/build-three" && old "$R/build-one" "$R/build-two" "$R/build-three"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "(five build folders are in quarantine)" test "$(quarantined "$R")" = 4 -a "$(quarantined "$L")" = 1
  export HEALTH_STOP_FREE_GB=99999999 HEALTH_LOW_FREE_GB=99999999
  watched
  ac_py 'ac.free_bytes = lambda path: 0
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "below the STOP line of satellites health, with no space free at all: a round in act mode exits 0" is "$?" 0
  check "  it removes nothing from quarantine before its grace time is over" test "$(quarantined "$R")" = 4 -a "$(quarantined "$L")" = 1
  check "  and says so" has "$T/out" "^done, act mode: nothing was deleted; [0-9.]* GB are free\. 5 items wait in quarantine "
  grace_over 23
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  one hour before the end of the grace time it still removes nothing" test "$(quarantined "$R")" = 4 -a "$(quarantined "$L")" = 1
  "$S/auto-cleanup" --list >"$T/list" 2>&1
  n=0
  while IFS= read -r said; do
    ! within "$said" +0M +60M || n=$((n + 1))
  done < <(sed -n 's/.*removed for good not before \(20[0-9-]* [0-9:]*\))$/\1/p' "$T/list")
  check "  --list gives each of the five the time before which it is not removed: one hour from now" is "$n" 5
  unset HEALTH_STOP_FREE_GB HEALTH_LOW_FREE_GB
  # A shorter grace time in the settings, later: what is in quarantine keeps the time that its line gave.
  export CLEANUP_AUTO_GRACE_HOURS=1
  watched
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a grace time that is set shorter later does not shorten the time of what waits already: nothing is removed" \
    test "$(quarantined "$R")" = 4 -a "$(quarantined "$L")" = 1
  unset CLEANUP_AUTO_GRACE_HOURS
  watched

  # The grace time passes: every check runs again, and only then is the item removed for good.
  grace_over 2 build-old
  grace_over 2 listed-old
  grace_over 2 build-three
  entry=$(basename "$(grep -l '"name": "build-old"' "$M"/2*)")
  mkdir "$R/build-old" # a build made the folder anew at the old path, and has a file open in it
  echo "new build" >"$R/build-old/in-use"
  (exec 3<"$R/build-old/in-use"; exec sleep 120) &
  holder=$!
  "$S/auto-cleanup" --restore "$R/build-old" >"$T/out" 2>&1
  check "--restore refuses while something is at the old path again (exit 1)" is "$?" 1
  check "  it says what to do" has "$T/out" "^satellites auto-cleanup: $R/build-old exists again (a build may have made it anew): move that aside first\. Nothing was moved"
  check "  the item is still in quarantine" [ -f "$Q/$entry/Build/kept.txt" ]
  # Something changes in one of them after its move.
  n=$(basename "$(grep -l '"name": "build-three"' "$M"/2*)")
  echo "written after the move" >"$Q/$n/Build/Intermediates.noindex/f"
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "a round in watch mode removes nothing from quarantine" test -f "$Q/$entry/Build/kept.txt" -a "$(quarantined "$R")" = 4
  check "  it says what act mode would remove for good now" has "$T/out" \
    "^would-delete  *[0-9.]*GB $Q/$entry (was $R/build-old: in quarantine for 25 h; its grace time is over and its checks pass, so act mode removes it for good)$"
  check "  it runs the same checks as act mode: the folder in which something changed is not among those" has "$T/out" \
    "^kept  *$Q/$n (was $R/build-three: something in it changed since the checks before its move; $never)$"
  check "  and its last line counts only what act mode would remove" has "$T/out" "^done, watch mode: it would delete 2 items and free "
  check "  it says nothing about the items whose grace time runs" hasnt "$T/out" "build-one\|build-two"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "after the grace time, a round in act mode removes the build folder for good" [ ! -e "$Q/$entry" ]
  check "  it says so" has "$T/out" "^deleted  *[0-9.]*GB $R/build-old (in quarantine for 25 h; nothing changed in it)$"
  check "  the folder that a build made anew at the old path, and uses, did not hold that up, and is not touched" has "$R/build-old/in-use" "new build"
  kill "$holder" 2>/dev/null
  wait "$holder" 2>/dev/null
  check "  the quarantine folder that was there before the first round is still there, empty" is "$(ls -A "$L/.satellites-quarantine" | wc -l | tr -d ' ')" 0
  check "an item in which something changed after its move is not removed" has "$Q/$n/Build/Intermediates.noindex/f" "written after the move"
  check "  the round says that it stays, and how to put it back" has "$T/out" \
    "^kept  *$Q/$n (was $R/build-three: something in it changed since the checks before its move; $never)$"
  "$S/auto-cleanup" --list >"$T/list" 2>&1
  check "  --list gives no time of a removal for it: it says that it is kept, and why" has "$T/list" \
    "^$n  *[0-9.]*GB  $R/build-three (in $Q/$n; kept: something in it changed since the checks before its move: the automatic cleanup never removes it)$"
  check "  the two whose grace time runs still have their time there" is "$(grep -c "removed for good not before " "$T/list")" 2
  "$S/auto-cleanup" --restore "$R/build-three" >"$T/out" 2>&1
  check "  --restore puts it back, with what was written into it (exit 0)" is "$?" 0
  check "  it is at its path" has "$R/build-three/Build/Intermediates.noindex/f" "written after the move"

  # --list and --restore work when the settings of the cleanup are bad, and when the config does not load.
  CLEANUP_BUDGET_SECS=never CLEANUP_AUTO_GRACE_HOURS=0 "$S/auto-cleanup" --list >"$T/list" 2>&1
  check "--list with bad settings of the cleanup still lists (exit 0)" is "$?" 0
  check "  the two items that wait" is "$(grep -c "removed for good not before " "$T/list")" 2
  config "this line is not a setting\n"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "(a round with a config that does not load stops: exit 64)" is "$?" 64
  "$S/auto-cleanup" --list >"$T/list" 2>&1
  check "--list with a config that does not load still lists (exit 0)" is "$?" 0
  "$S/auto-cleanup" --restore "$R/build-one" >"$T/out" 2>&1
  check "--restore with a config that does not load still puts the item back (exit 0)" is "$?" 0
  check "  it is at its path" [ -f "$R/build-one/Build/Intermediates.noindex/f" ]
  rm "$HOME/.config/satellites/config"

  # A quarantine folder that vanishes during a round, while the item that was in it lies in the
  # current folder under the same name: nothing outside the root is ever removed. (The second
  # list of the devices is the gate's, right before the removal.)
  grace_over
  entry=$(ls "$Q")
  on_list 2 vanish "mv '$Q/$entry' '$T/cwd/$entry' && rmdir '$Q'"
  (cd "$T/cwd" && STUB_AFTER_LIST=$T/vanish "$S/auto-cleanup" --apply >"$T/out" 2>&1)
  check "a quarantine folder that vanishes during a round: the round still exits 0" is "$?" 0
  check "  the item, which now lies in the current folder, is not touched" [ -f "$T/cwd/$entry/Build/Intermediates.noindex/f" ]
  check "  the round says that it cannot read the item where it was" has "$T/out" "^waiting  *$Q/$entry (was $R/build-two: cannot read it (No such file or directory))$"
  # The steps that look at an item and that remove it, asked without a quarantine folder: they
  # must never take the name from the current folder.
  (cd "$T/cwd" && ENTRY=$entry ac_py 'import json
with open(os.path.join(ac.MOVED, os.environ["ENTRY"])) as f:
    rec = json.load(f)
print(ac.there(None, rec))
print(ac.remove(None, rec))' >"$T/out" 2>&1)
  check "  without a quarantine folder, the look at an item says that it waits" has "$T/out" "^('waiting', 'its quarantine folder is not there')$"
  check "  and the removal removes nothing" is "$(grep -c "^('waiting', 'its quarantine folder is not there')$" "$T/out")" 2
  check "  the item in the current folder is still whole" [ -f "$T/cwd/$entry/Build/Intermediates.noindex/f" ]
  check "  its record does not say that a removal has begun" hasnt "$M/$entry" "removing"
  # The checks read the folder by its path, and the removal goes through the open quarantine folder:
  # the two must be the same folder. (Here the open folder holds the item, and the path leads to a new one.)
  mkdir -p "$Q/$entry"
  (cd "$T/cwd" && ENTRY=$entry ac_py 'import json
with open(os.path.join(ac.MOVED, os.environ["ENTRY"])) as f:
    rec = json.load(f)
print(ac.there(os.open(".", os.O_RDONLY), rec))' >"$T/out" 2>&1)
  check "an item whose path in the quarantine folder leads to another folder than the open one holds: it waits" has "$T/out" \
    "^('waiting', 'its path leads to another folder now')$"
  # A grace time of thousands of years: the time in the record is still one that every step can
  # read, so the folder is listed and can be put back.
  mkdd "$R/build-far" && old "$R/build-far"
  export CLEANUP_AUTO_GRACE_HOURS=99999999
  watched
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "with a grace time of thousands of years, act mode moves an idle build folder, and its line gives a time" has "$T/out" \
    "^quarantined  *[0-9.]*GB $R/build-far (build folder, idle [0-9]* days; removed for good not before [0-9-]* [0-9:]*; until then: "
  "$S/auto-cleanup" --list >"$T/list" 2>&1
  check "  --list shows it, with that time" has "$T/list" "  $R/build-far (in $Q/2[0-9a-f-]*; removed for good not before [0-9-]* [0-9:]*)$"
  "$S/auto-cleanup" --restore "$R/build-far" >"$T/out" 2>&1
  check "  --restore puts it back (exit 0)" is "$?" 0
  check "  it is at its path" [ -f "$R/build-far/Build/Intermediates.noindex/f" ]
  unset DERIVED_DATA_ROOT CLEANUP_DERIVED_ROOTS CLEANUP_AUTO_GRACE_HOURS
}

# Act mode deletes only where a round in watch mode has looked, to its end. That round counts
# for the folder that it looked in (the folder itself, not what is at its path later), and only
# while nothing that decides a delete has changed since: the settings, the protected
# simulators, the config file, the version of Satellites. Any change means that act mode does
# nothing, and says which one, until a new round in watch mode has run. Every round names the
# folders that it looks in, and each folder of the settings that it does not look at, with the
# reason: also two roots of which one lies inside the other.
test_auto_cleanup_watch_gate() {
  new_env auto_cleanup_watch_gate
  local R=$T/roots/shared L=$T/roots/listed G=$T/roots/checkout N=$T/roots/not-there K=$T/roots/locked I=$T/install
  local D=$HOME/Library/Developer/CoreSimulator/Devices entry again
  again="Run one round in watch mode and read its lines: $SAT_BIN auto-cleanup"
  mkdir -p "$R" "$L" "$G/.git" "$K"
  echo "made by satellites setup" >"$R/.satellites-root"
  mkdd "$R/build-old" && mkdd "$L/listed-old" && mkdd "$G/in-checkout"
  old "$T/roots"
  export DERIVED_DATA_ROOT=$R
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "act mode before any round in watch mode: the round exits 0" is "$?" 0
  check "  it deletes nothing" [ -d "$R/build-old/Build" ]
  check "  and moves nothing into quarantine" [ ! -e "$R/.satellites-quarantine" ]
  check "  its last line says why, and what to do" has "$T/out" \
    "^done, act mode: nothing was deleted; [0-9.]* GB are free\. Nothing is deleted: no round in watch mode has run to its end yet\. $again$"
  ac_py 'import time
jump, real = [0.0], ac.look
ac.clock = lambda: time.monotonic() + jump[0]
def then_late(*a, **k):
    out = real(*a, **k)
    jump[0] = 10.0 ** 6
    return out
ac.look = then_late
sys.exit(ac.main([]))' >"$T/out" 2>&1
  check "a round in watch mode that its time limit cuts short says so" has "$T/out" "The time limit of 900 s is reached"
  "$S/auto-cleanup" --check >"$T/out" 2>&1
  check "  it does not count: act mode still deletes nothing" has "$T/out" "^act mode deletes nothing now: no round in watch mode has run to its end yet$"
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "a round in watch mode that runs to its end names where it looks" has "$T/out" "^looks in: $R (build folders, idle 3 days)$"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "after it, act mode moves the idle build folder into quarantine" [ ! -e "$R/build-old" ]

  # More folders in the settings, after that round: one to look in, one that is a git checkout,
  # one that does not exist, one that cannot be read.
  mkdd "$R/build-next" && old "$R/build-next"
  chmod 000 "$K"
  export CLEANUP_DERIVED_ROOTS=$L,$G,$N,$K
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a setting that changed after the round in watch mode (more folders): act mode deletes nothing in the new folder" [ -d "$L/listed-old/Build" ]
  check "  and nothing in the folder that was looked at with the old settings" [ -d "$R/build-next/Build" ]
  check "  its last line names the setting, with its value then and now" has "$T/out" \
    "Nothing is deleted: since the last round in watch mode, this changed: CLEANUP_DERIVED_ROOTS (then: none; now: $L, $G, $N, $K)\. $again$"
  check "  a folder of the settings that does not exist gets a line" has "$T/out" "^not looked at: $N (it does not exist)$"
  check "  and so does one that cannot be read" has "$T/out" "^not looked at: $K (it cannot be read)$"
  check "  and one that is refused" has "$T/out" "^not looked at: $G (a git checkout)$"
  "$S/auto-cleanup" --check >"$T/out" 2>&1
  check "--check exits 0 with these settings" is "$?" 0
  check "  it names the folders that a round looks in" has "$T/out" "^looks in: $L (build folders, idle 3 days); $R (build folders, idle 3 days)$"
  check "  and each one that it does not look at" is "$(grep -c '^not looked at: ' "$T/out")" 3
  check "  and why act mode deletes nothing now" has "$T/out" \
    "^act mode deletes nothing now: since the last round in watch mode, this changed: CLEANUP_DERIVED_ROOTS (then: none; now: $L, $G, $N, $K)$"
  check "  and the file that stops it" has "$T/out" "^stops while this file exists: $HOME/.config/satellites/auto-cleanup-off$"
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "a round in watch mode with the new settings names what act mode would delete there" has "$T/out" "^would-delete  *[0-9.]*GB $L/listed-old "
  "$S/auto-cleanup" --check >"$T/out" 2>&1
  check "--check then says that act mode deletes there" has "$T/out" \
    "^act mode deletes in each of these folders: a round in watch mode has looked there, to its end, with the settings as they are now$"
  chmod 755 "$K"
  mkdd "$K/late-old" && old "$K"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "after it, act mode moves the idle build folders of both into quarantine" test ! -e "$L/listed-old" -a ! -e "$R/build-next"
  check "a folder that no round in watch mode could read: once it can be read, act mode still deletes nothing in it" [ -d "$K/late-old/Build" ]
  check "  and says so" has "$T/out" "Nothing is deleted in $K: no round in watch mode has looked there, to its end, with the settings as they are now\. $again$"
  "$S/auto-cleanup" --check >"$T/out" 2>&1
  check "  --check names that folder" has "$T/out" "^act mode deletes nothing in: $K (no round in watch mode has looked there, to its end, with the settings as they are now)$"
  export CLEANUP_DERIVED_ROOTS=$L
  "$S/auto-cleanup" >"$T/out" 2>&1

  # The round in watch mode counts for the folder that it looked in. Another folder at the same
  # path is not that folder: act mode takes nothing in it, and keeps the records of what it
  # moved in the first one.
  mv "$R" "$T/roots/shared-before"
  mkdir "$R"
  echo "made by satellites setup" >"$R/.satellites-root"
  mkdd "$R/build-other" && old "$R"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "another folder at the path of a root that watch mode looked at: act mode takes nothing in it" [ -d "$R/build-other/Build" ]
  check "  and makes no quarantine folder there" [ ! -e "$R/.satellites-quarantine" ]
  check "  its last line says that no round in watch mode has looked there" has "$T/out" "Nothing is deleted in $R: no round in watch mode has looked there"
  check "  the records of the two folders that it moved in the first one are kept" is "$(grep -l "\"root\": \"$R\"" "$HOME/.cache/satellites/auto-cleanup/moved"/2* | wc -l | tr -d ' ')" 2
  check "  the round says why it does nothing with them, and where each record is" is \
    "$(grep -c "^waiting  *$R/.satellites-quarantine/2[0-9a-f-]* (was $R/build-[a-z]*: $R is not the folder that it was moved in (that one was replaced, or its disk is another one now); its record stays: $HOME/.cache/satellites/auto-cleanup/moved/2[0-9a-f-]*)$" "$T/out")" 2
  "$S/auto-cleanup" --list >"$T/list" 2>&1
  check "  --list names both, and says that they are not there now" is \
    "$(grep -c "  $R/build-[a-z]* (in $R/.satellites-quarantine/2[0-9a-f-]*; not there now; its record waits: " "$T/list")" 2
  "$S/auto-cleanup" --restore "$R/build-old" >"$T/out" 2>&1
  check "  --restore says the same, and moves nothing (exit 1)" is "$?" 1
  check "  with the reason" has "$T/out" "^satellites auto-cleanup: $R/build-old cannot be put back ($R is not the folder that it was moved in"
  mv "$R" "$T/roots/shared-other" && mv "$T/roots/shared-before" "$R"
  "$S/auto-cleanup" --restore "$R/build-old" >"$T/out" 2>&1
  check "  with the first folder at its path again, --restore puts the item back (exit 0)" is "$?" 0
  check "  whole" [ -f "$R/build-old/Build/Intermediates.noindex/f" ]

  # What else a round in watch mode stands for: the protected simulators, the config file, the
  # version. (The grace time of the two build folders in quarantine is over: act mode would remove them.)
  mkdd "$L/listed-next" && old "$L/listed-next"
  grace_over
  mksim "$PROT" "My iPhone"
  PROTECTED_SIMS=$PROT "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a simulator that became protected after the round in watch mode: act mode deletes nothing" test -d "$L/listed-next/Build" -a -d "$R/build-old/Build"
  check "  and removes nothing from quarantine, also after the grace time" test "$(quarantined "$R")" = 1 -a "$(quarantined "$L")" = 1
  check "  its last line says what changed" has "$T/out" \
    "Nothing is deleted: since the last round in watch mode, this changed: PROTECTED_SIMS (then: none; now: $PROT)\. $again$"
  config "PROTECTED_SIMS=$PROT\n"
  "$S/auto-cleanup" >"$T/out" 2>&1
  "$S/auto-cleanup" --check >"$T/out" 2>&1
  check "(a round in watch mode with the config file that protects it counts again)" has "$T/out" "^act mode deletes in each of these folders"
  mv "$HOME/.config/satellites/config" "$T/config-aside"
  PROTECTED_SIMS=$PROT "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a config file that is gone after the round in watch mode: act mode deletes nothing, also when the same simulators are protected" \
    test -d "$L/listed-next/Build" -a -d "$R/build-old/Build"
  check "  its last line says what changed" has "$T/out" \
    "Nothing is deleted: since the last round in watch mode, this changed: the config file (then: $HOME/.config/satellites/config; now: none)\. $again$"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  without the config and without the protection it names both" has "$T/out" \
    "this changed: the config file (then: $HOME/.config/satellites/config; now: none); PROTECTED_SIMS (then: $PROT; now: none)\."
  check "  and deletes nothing" test -d "$L/listed-next/Build" -a -d "$R/build-old/Build"
  mv "$T/config-aside" "$HOME/.config/satellites/config"
  # Another version of Satellites, as after an update: the same scripts in another install folder, with another VERSION.
  mkdir -p "$I"
  cp -R "$REPO/bin" "$REPO/scripts" "$REPO/VERSION" "$I/"
  "$I/scripts/auto-cleanup" --check >"$T/out" 2>&1
  check "(the same version in another folder: the round in watch mode still counts)" has "$T/out" "^act mode deletes in each of these folders"
  echo 9.9.9 >"$I/VERSION"
  "$I/scripts/auto-cleanup" --apply >"$T/out" 2>&1
  check "another version of Satellites than the one of the round in watch mode: act mode deletes nothing" test -d "$L/listed-next/Build" -a -d "$R/build-old/Build"
  check "  its last line says what changed" has "$T/out" \
    "Nothing is deleted: since the last round in watch mode, this changed: the Satellites version (then: $(cat "$REPO/VERSION"); now: 9.9.9)\. Run one round in watch mode and read its lines: $I/bin/satellites auto-cleanup$"
  check "  none of these rounds removed anything from quarantine" test "$(quarantined "$R")" = 1 -a "$(quarantined "$L")" = 1
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "with everything as it was at the round in watch mode, act mode takes the idle build folders" test ! -e "$L/listed-next" -a ! -e "$R/build-old"
  check "  and removes the two whose grace time is over" has "$T/out" "^done, act mode: moved 2 items into quarantine ([0-9.]* GB); deleted 2 items and freed "

  # Two roots, one inside the other: the automatic cleanup looks at neither.
  mkdir -p "$R/nest/dd"
  mkdd "$R/nest/dd/inner-old" && mkdd "$R/build-top" && old "$R/nest" "$R/build-top"
  CLEANUP_DERIVED_ROOTS=$R/nest/dd "$S/auto-cleanup" >"$T/out" 2>&1
  check "a root inside another root is not looked at" has "$T/out" \
    "^not looked at: $R/nest/dd (it is inside the root $R: the automatic cleanup looks at no root that is inside another one, or holds one)$"
  check "  and neither is the root that holds it" has "$T/out" \
    "^not looked at: $R (it holds the root $R/nest/dd: the automatic cleanup looks at no root that is inside another one, or holds one)$"
  check "  the round looks in no folder then" has "$T/out" "^looks in: no folder (none of your settings names one that it may look in)$"
  check "  and offers nothing" hasnt "$T/out" "^would-delete"
  rm -rf "$R/nest"
  # A build folder that holds a quarantine folder of the automatic cleanup (of a root that was inside it once), with a folder that waits there.
  mkdir -p "$R/build-top/Build/Products/dd/.satellites-quarantine/20200101-000000-0a1b2c3d"
  echo "waits here" >"$R/build-top/Build/Products/dd/.satellites-quarantine/20200101-000000-0a1b2c3d/keep.txt"
  old "$R/build-top"
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "a build folder that holds a quarantine folder of the automatic cleanup is left to the report" has "$T/out" \
    "^left  *[0-9.]*GB $R/build-top (build folder, idle [0-9]* days; left to $SAT_BIN cleanup: it holds a quarantine folder of the automatic cleanup (Build/Products/dd/.satellites-quarantine))$"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  act mode does not take it" has "$R/build-top/Build/Products/dd/.satellites-quarantine/20200101-000000-0a1b2c3d/keep.txt" "waits here"

  # Never looked at: a root inside the folders of the simulators. The folder of a protected
  # simulator is told by where it really is: also when the Devices folder is a symlink to
  # another place.
  mkdir -p "$D/$PROT/data/dd" "$D/$OTHER/data/dd"
  CLEANUP_DERIVED_ROOTS=$D/$OTHER/data/dd,$D/$PROT/data/dd "$S/auto-cleanup" --check >"$T/out" 2>&1
  check "a root inside the folder of a simulator is not looked at" has "$T/out" "^not looked at: $D/$OTHER/data/dd (it is inside the folders of the simulators"
  check "  nor one inside the folder of a protected simulator" has "$T/out" "^not looked at: $D/$PROT/data/dd (inside the folder of a protected simulator)$"
  mv "$D" "$T/devices-elsewhere" && ln -s "$T/devices-elsewhere" "$D"
  CLEANUP_DERIVED_ROOTS=$T/devices-elsewhere/$PROT/data/dd,$T/devices-elsewhere/$OTHER/data/dd "$S/auto-cleanup" --check >"$T/out" 2>&1
  check "with the Devices folder moved elsewhere, behind a symlink: a root inside the folder of a protected simulator is still not looked at" has "$T/out" \
    "^not looked at: $T/devices-elsewhere/$PROT/data/dd (inside the folder of a protected simulator)$"
  check "  nor one inside the folder of another simulator there" has "$T/out" "^not looked at: $T/devices-elsewhere/$OTHER/data/dd (it is inside the folders of the simulators"
  CLEANUP_DERIVED_ROOTS=relative/dd "$S/auto-cleanup" --check >"$T/out" 2>&1
  check "a relative folder in CLEANUP_DERIVED_ROOTS fails --check (exit 64)" is "$?" 64
  check "  it names the setting" has "$T/out" "^satellites auto-cleanup: CLEANUP_DERIVED_ROOTS entry 'relative/dd' must be an absolute path"
  DERIVED_DATA_ROOT=relative "$S/auto-cleanup" --check >"$T/out" 2>&1
  check "  and so does a relative DERIVED_DATA_ROOT" is "$?" 64
  unset DERIVED_DATA_ROOT CLEANUP_DERIVED_ROOTS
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
  check "setup names the cleanup report as a person runs it (satellites cleanup), not by its script" hasnt "$T/out" "dev-cleanup"
  "$S/setup" --protect "$OTHER" >"$T/out" 2>&1
  check "--protect refuses a simulator that does not exist" is "$?" 64
  "$S/setup" --protect "$(echo "$PROT" | tr 'A-Z' 'a-z')" >"$T/out" 2>&1
  check "setup exits 0" is "$?" 0
  check "the config holds the protected simulator" has "$HOME/.config/satellites/config" "^PROTECTED_SIMS=$PROT$"
  check "the shared build folder carries the setup file" [ -f "$HOME/.derived/.satellites-root" ]
  local f
  check "setup installs no cleanup LaunchAgent without the opt-in (--auto-cleanup): the cleanup only reports, when a person runs it" \
    test ! -e "$(agent auto-cleanup)" -a ! -e "$(agent dev-cleanup)"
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
  # A real start of zsh, with a clean environment: no file is sourced by hand.
  zpath=$(env -i HOME="$HOME" PATH="$BASE_PATH" zsh -c 'print -r -- $PATH')
  check "a non-interactive zsh finds the build lock first" is "${zpath%%:*}" "$HOME/.local/share/satellites/bin"
  zpath=$(env -i HOME="$HOME" PATH="$BASE_PATH" zsh -l -c 'print -r -- $PATH')
  check "a login zsh finds it first too (after path_helper)" is "${zpath%%:*}" "$HOME/.local/share/satellites/bin"
  zpath=$(HOME=$HOME zsh -f -c 'source ~/.zshenv; PATH=/usr/bin:/bin:$PATH; source ~/.zshrc; print -r -- $PATH')
  check "the .zshrc puts it first again, once" is "$(printf '%s' "$zpath" | tr ':' '\n' | grep -cxF "$HOME/.local/share/satellites/bin")" 1
  env -i HOME="$HOME" PATH="$BASE_PATH" STUB_STATE="$STUB_STATE" XCODEBUILD_REAL="$STUBS/xcodebuild-real" BUILD_LOCK_SLOTS=1 \
    zsh -c 'xcodebuild build -scheme ViaPath; xcodebuild --help' >"$T/out" 2>&1
  check "xcodebuild in that zsh runs through the build lock (stub)" has "$STUB_STATE/calls" "xcodebuild-real build -scheme ViaPath"
  check "  it held a build slot" [ -f "$HOME/.cache/satellites/build-lock/slot1.info" ]
  check "  xcodebuild --help there is a question for xcodebuild, not for Satellites" has "$STUB_STATE/calls" "xcodebuild-real --help"
  check "Time Machine exclusions were added" has "$STUB_STATE/calls" "tmutil addexclusion $HOME/Library/Developer/Xcode/DerivedData"
  check "a missing folder is skipped, not created" has "$T/tm" "skip .*XCTestDevices does not exist"
  "$S/setup" --status >"$T/status" 2>&1
  check "status exits 0" is "$?" 0
  check "status marks the protected simulator" has "$T/status" "P My iPhone ($PROT)"
  check "status shows memguard's mode" has "$T/status" "agent memguard: installed, loaded, observe"
  XCODEBUILD_REAL=$STUBS/xcodebuild-real "$S/setup" --status >"$T/status-tools" 2>&1
  check "status with an xcodebuild that prints no version (the command line tools alone are selected) says that Xcode is not selected" \
    has "$T/status-tools" "^Xcode:        NOT SELECTED (.*sudo xcode-select -s /Applications/Xcode.app)$"
  check "  it does not show an empty version" hasnt "$T/status-tools" "^Xcode: .*()$"

  "$S/setup" --undo >"$T/out" 2>&1
  check "undo without --apply is a dry run" [ -f "$(agent memguard)" ]
  check "  undo names the cleanup report in the same way" has "$T/out" "satellites cleanup stops suggesting deletes in $HOME/.derived"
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
  check "  the copy of the config gets a new name" [ -f "$C.bak.2" ]
  check "  it is the config before the change" hasnt "$C.bak.2" "^PROTECTED_SIMS="
  check "  and it says which" has "$T/out" "a copy of the config as it was before this change: $C.bak.2"
  cp "$C.bak.2" "$T/bak2"
  "$S/setup" --no-agents --protect "$OTHER" >"$T/out" 2>&1
  check "a second --protect keeps the first copy" cmp -s "$C.bak.2" "$T/bak2"
  check "  and makes a third one" has "$C.bak.3" "^PROTECTED_SIMS=$PROT$"
  echo "export EDITOR=vi" >"$HOME/.zshenv" # a file of your own, from before setup
  "$S/setup" --no-agents --build-lock >"$T/out" 2>&1
  echo "my zshenv backup" >"$HOME/.zshenv.satellites-bak"
  echo "my notes" >"$HOME/.derived/.satellites-root"
  "$S/setup" --undo --apply >"$T/out" 2>&1
  check "undo never overwrites an existing .satellites-bak" is "$(cat "$HOME/.zshenv.satellites-bak")" "my zshenv backup"
  check "  its copy of the old file gets a new name" has "$HOME/.zshenv.satellites-bak.2" "satellites build lock"
  check "undo keeps a .satellites-root that no longer holds Satellites' text" is "$(cat "$HOME/.derived/.satellites-root")" "my notes"
  check "  and says so" has "$T/out" "kept $HOME/.derived/.satellites-root: it no longer holds the text that Satellites wrote"
  check "  your own line in ~/.zshenv is still there" is "$(cat "$HOME/.zshenv")" "export EDITOR=vi"

  # A .satellites-root to which you added a line still starts with Satellites' text. It is not
  # the file that setup wrote, so undo never deletes it.
  new_env setup_root_file_edited
  "$S/setup" --no-agents >"$T/out" 2>&1
  echo "note to self: App-1234 holds the release build" >>"$HOME/.derived/.satellites-root"
  cp "$HOME/.derived/.satellites-root" "$T/root-file"
  "$S/setup" --undo >"$T/out" 2>&1
  "$S/setup" --undo --apply >"$T/out" 2>&1
  check "a .satellites-root with a line of your own added: undo keeps it" cmp -s "$HOME/.derived/.satellites-root" "$T/root-file"
  check "  and says so" has "$T/out" "kept $HOME/.derived/.satellites-root: it no longer holds the text that Satellites wrote"
  # A manifest of an earlier version has no checksum for that file: the same rule holds.
  new_env setup_root_file_old_manifest
  "$S/setup" --no-agents >"$T/out" 2>&1
  awk -F'\t' -v OFS='\t' '$1 == "root" { $2 = "-" } { print }' "$HOME/.config/satellites/setup-manifest" >"$T/manifest"
  cp "$T/manifest" "$HOME/.config/satellites/setup-manifest"
  cp "$HOME/.derived/.satellites-root" "$T/root-file"
  echo "my note" >>"$HOME/.derived/.satellites-root"
  "$S/setup" --undo --apply >"$T/out" 2>&1
  check "with a manifest line of an earlier version: an edited .satellites-root is kept too" has "$HOME/.derived/.satellites-root" "my note"
  cp "$T/manifest" "$HOME/.config/satellites/setup-manifest"
  cp "$T/root-file" "$HOME/.derived/.satellites-root"
  "$S/setup" --undo --apply >"$T/out" 2>&1
  check "  and the file as setup wrote it is removed" [ ! -e "$HOME/.derived/.satellites-root" ]

  # On a Mac without zsh start files, setup makes them for its PATH block. undo takes them away
  # again: no empty file is left, and no copy of one.
  new_env setup_made_rc_files
  local f
  echo "alias ll='ls -l'" >"$HOME/.zshrc" # the one start file that was there before
  "$S/setup" --no-agents --build-lock >"$T/out" 2>&1
  check "setup --build-lock on a home folder without ~/.zshenv and ~/.zprofile exits 0" is "$?" 0
  check "  it made them, with the PATH block" has "$HOME/.zshenv" "satellites build lock" && check "  both" has "$HOME/.zprofile" "satellites build lock"
  echo "export LANG=en_GB.UTF-8" >>"$HOME/.zprofile" # a line of your own in a file that setup made
  "$S/setup" --undo >"$T/out" 2>&1
  check "the dry run of undo says that the file setup made goes when nothing else is in it" has "$T/out" \
    "^would   remove the PATH block from $HOME/.zshenv (setup made this file: it goes too when nothing else is in it)"
  "$S/setup" --undo --apply >"$T/out" 2>&1
  check "undo --apply exits 0" is "$?" 0
  check "the file that setup made, and that held only its block, is removed: no empty ~/.zshenv is left" [ ! -e "$HOME/.zshenv" ]
  check "  and no copy of it" is "$(find "$HOME" -maxdepth 1 -name '.zshenv*' | wc -l | tr -d ' ')" 0
  check "  undo says so" has "$T/out" "removed $HOME/.zshenv: setup made it, and it held only the Satellites block"
  check "a file that setup made, with a line of your own in it, is kept with that line" is "$(cat "$HOME/.zprofile")" "export LANG=en_GB.UTF-8"
  check "  with a copy of the file as it was" has "$HOME/.zprofile.satellites-bak" "satellites build lock"
  check "a file that was there before setup is kept, as it was" is "$(cat "$HOME/.zshrc")" "alias ll='ls -l'"
  check "  with a copy" has "$HOME/.zshrc.satellites-bak" "satellites build lock"
  for f in .zshenv .zprofile .zshrc; do rm -f "$HOME/$f" "$HOME/$f.satellites-bak"; done
  "$S/setup" --no-agents --build-lock >"$T/out" 2>&1
  "$S/setup" --undo --apply >"$T/out" 2>&1
  check "a home folder without any zsh start file: after setup --build-lock and undo, none is left, and no copy" is \
    "$(find "$HOME" -maxdepth 1 -name '.z*' | wc -l | tr -d ' ')" 0

  # A start file that setup made is removed without a copy only while it holds exactly what
  # setup wrote. A line of your own, also one inside the block, is kept in a copy.
  new_env setup_made_rc_edited
  "$S/setup" --no-agents --build-lock >"$T/out" 2>&1
  sed -i '' 's/^# <<< satellites build lock <<<$/export MY_SETTING=mine\
&/' "$HOME/.zshenv"
  check "(the fixture: a line of your own inside the block of a file that setup made)" is \
    "$(grep -n 'MY_SETTING\|<<< satellites' "$HOME/.zshenv" | cut -d: -f2 | tr '\n' ' ')" "export MY_SETTING=mine # <<< satellites build lock <<< "
  "$S/setup" --undo --apply >"$T/out" 2>&1
  check "undo --apply exits 0" is "$?" 0
  check "a file that setup made, with a line of your own inside the block: a copy keeps that line" has "$HOME/.zshenv.satellites-bak" "^export MY_SETTING=mine$"
  check "  undo says where the copy is" has "$T/out" "a copy of the old file: $HOME/.zshenv.satellites-bak"
  check "  the block is gone from your start files" [ -z "$(grep -ls 'satellites build lock' "$HOME/.zshenv" "$HOME/.zprofile" "$HOME/.zshrc")" ]
  check "  no empty ~/.zshenv is left" [ ! -e "$HOME/.zshenv" ]
  check "  the files that still held only what setup wrote are removed without a copy" is \
    "$(find "$HOME" -maxdepth 1 \( -name '.zprofile*' -o -name '.zshrc*' \) | wc -l | tr -d ' ')" 0

  # A start file that setup made, and that became a symlink to a file of your own since: undo
  # edits that file in place, never removes it, and forgets the line in its manifest.
  new_env setup_made_rc_symlinked
  "$S/setup" --no-agents --build-lock >"$T/out" 2>&1
  mkdir -p "$HOME/dotfiles"
  mv "$HOME/.zshrc" "$HOME/dotfiles/zshrc"
  ln -s dotfiles/zshrc "$HOME/.zshrc"
  "$S/setup" --undo --apply >"$T/out" 2>&1
  check "a start file that became a symlink after setup: undo --apply exits 0" is "$?" 0
  check "  the file that it points to is kept" [ -f "$HOME/dotfiles/zshrc" ]
  check "  without the block" hasnt "$HOME/dotfiles/zshrc" "satellites build lock"
  check "  with a copy of the file as it was" has "$HOME/dotfiles/zshrc.satellites-bak" "satellites build lock"
  check "  ~/.zshrc is still the symlink" [ -L "$HOME/.zshrc" ]
  check "  no line for it is left in the manifest: the manifest is empty now" [ ! -e "$HOME/.config/satellites/setup-manifest" ]

  # --time-machine refuses the roots that cleanup refuses, and a folder inside a git checkout.
  local root
  new_env setup_tm_broad
  mkdir -p "$HOME/Developer" "$HOME/checkout/.git" "$HOME/work/MyApp/.git"
  for root in "$HOME" "$HOME/Developer" "$T" / "$HOME/checkout" "$HOME/work"; do
    DERIVED_DATA_ROOT=$root "$S/setup" --no-agents --time-machine >"$T/out" 2>&1
    check "--time-machine with DERIVED_DATA_ROOT=${root#"$T"}: that step fails (exit 1)" is "$?" 1
    check "  it is never excluded" hasnt "$STUB_STATE/calls" "^tmutil addexclusion $root\$"
    check "  it says why" has "$T/out" "FAILED  Time Machine: $root is not excluded"
  done
  check "the last one: a folder that holds a git checkout" has "$T/out" "it holds a git repository (MyApp/.git)"
  check "  it tells you to change DERIVED_DATA_ROOT" has "$T/out" "(set DERIVED_DATA_ROOT to a folder for build output only)"
  # A folder inside a checkout holds no .git itself: the repository is above it.
  mkdir -p "$HOME/MyApp/.git" "$HOME/MyApp/Sources/Views" "$T/outside/.git" "$T/outside/build/out"
  echo "let onlyCopy = 1" >"$HOME/MyApp/Sources/Views/Mine.swift"
  for root in "$HOME/MyApp/Sources" "$HOME/MyApp/Sources/Views" "$T/outside/build"; do
    DERIVED_DATA_ROOT=$root "$S/setup" --no-agents --dry-run --time-machine >"$T/out" 2>&1
    check "--time-machine with a folder inside a git checkout (${root#"$T"/}): the dry run fails that step (exit 1)" is "$?" 1
    check "  it does not say that it would exclude it" hasnt "$T/out" "would   Time Machine skips $root"
    DERIVED_DATA_ROOT=$root "$S/setup" --no-agents --time-machine >"$T/out" 2>&1
    check "  setup fails that step too (exit 1)" is "$?" 1
    check "  the folder is never excluded" hasnt "$STUB_STATE/calls" "^tmutil addexclusion $root\$"
  done
  check "  it says where the repository is" has "$T/out" "FAILED  Time Machine: $T/outside/build is not excluded: it is inside a git checkout ($T/outside)"
  DERIVED_DATA_ROOT=$HOME/MyApp/Sources "$S/setup" --no-agents --time-machine >"$T/out" 2>&1
  check "  also for a folder in the home folder" has "$T/out" "$HOME/MyApp/Sources is not excluded: it is inside a git checkout ($HOME/MyApp)"
  # Xcode's own DerivedData that holds a repository: the advice is not to change DERIVED_DATA_ROOT.
  mkdir -p "$HOME/Library/Developer/Xcode/DerivedData/App-abc/work/.git"
  "$S/setup" --no-agents --time-machine >"$T/out" 2>&1
  check "Xcode's own DerivedData with a repository in it: that step fails (exit 1)" is "$?" 1
  check "  it says why" has "$T/out" "Xcode/DerivedData is not excluded: it holds a git repository (App-abc/work/.git)"
  check "  without the advice for another folder" hasnt "$T/out" "Xcode/DerivedData is not excluded.*set DERIVED_DATA_ROOT"

  # A git repository at any depth keeps a folder in the backup: it can hold work that exists
  # nowhere else. The checkouts that Xcode fetches for Swift packages are no such work, while
  # the .git at their top is a folder: a file there names a repository somewhere else.
  new_env setup_tm_repositories
  local D=$HOME/tm
  mkdir -p "$D/deep/team/App/.git" "$D/builds/App-abc/SourcePackages/checkouts/Pkg/.git" \
    "$D/edited/App-abc/SourcePackages/checkouts/Pkg/.git" "$D/edited/App-abc/SourcePackages/checkouts/Pkg/work/mine/.git" \
    "$D/gitfile/App-abc/SourcePackages/checkouts/Pkg"
  echo "gitdir: elsewhere" >"$D/deep/team/App/.git/HEAD"
  echo "gitdir: $D/elsewhere.git" >"$D/gitfile/App-abc/SourcePackages/checkouts/Pkg/.git"
  DERIVED_DATA_ROOT=$D/deep "$S/setup" --no-agents --time-machine >"$T/out" 2>&1
  check "--time-machine with a git repository two folders down in the shared build folder: that step fails (exit 1)" is "$?" 1
  check "  it says where the repository is" has "$T/out" "FAILED  Time Machine: $D/deep is not excluded: it holds a git repository (team/App/.git)"
  check "  the folder is not excluded" hasnt "$STUB_STATE/calls" "tmutil addexclusion $D/deep"
  DERIVED_DATA_ROOT=$D/edited "$S/setup" --no-agents --time-machine >"$T/out" 2>&1
  check "a repository of your own inside a package checkout: that step fails too (exit 1)" is "$?" 1
  check "  it says where" has "$T/out" "it holds a git repository (App-abc/SourcePackages/checkouts/Pkg/work/mine/.git)"
  check "  the folder is not excluded" hasnt "$STUB_STATE/calls" "tmutil addexclusion $D/edited"
  DERIVED_DATA_ROOT=$D/gitfile "$S/setup" --no-agents --time-machine >"$T/out" 2>&1
  check "a package checkout whose .git is a file that names a repository elsewhere: that step fails (exit 1)" is "$?" 1
  check "  it says where" has "$T/out" "it holds a git repository (App-abc/SourcePackages/checkouts/Pkg/.git)"
  check "  the folder is not excluded" hasnt "$STUB_STATE/calls" "tmutil addexclusion $D/gitfile"
  DERIVED_DATA_ROOT=$D/builds "$S/setup" --no-agents --time-machine >"$T/out" 2>&1
  check "a build folder with only the package checkouts that Xcode fetched: setup exits 0" is "$?" 0
  check "  and excludes it" has "$STUB_STATE/calls" "^tmutil addexclusion $D/builds\$"

  # A folder that the check cannot read to the end proves nothing, for itself or for any other
  # folder: nothing at all is excluded.
  new_env setup_tm_unreadable
  mkdir -p "$HOME/Library/Developer/Xcode/DerivedData/App-abc" "$HOME/builds/App-abc/closed"
  chmod 000 "$HOME/builds/App-abc/closed"
  DERIVED_DATA_ROOT=$HOME/builds "$S/setup" --no-agents --time-machine >"$T/out" 2>&1
  check "--time-machine with a folder inside that cannot be read: setup fails (exit 1)" is "$?" 1
  check "  it says that the safety check failed, and where" has "$T/out" \
    "FAILED  Time Machine: the safety check of $HOME/builds failed (.*cannot read all of it ($HOME/builds/App-abc/closed"
  check "  and that nothing was excluded" has "$T/out" "nothing was excluded"
  check "  no other folder is excluded either" hasnt "$STUB_STATE/calls" "tmutil addexclusion"
  check "  no exclusion is recorded for undo" hasnt "$HOME/.config/satellites/setup-manifest" "^tm"
  chmod 700 "$HOME/builds/App-abc/closed"
  DERIVED_DATA_ROOT=$HOME/builds "$S/setup" --no-agents --time-machine >"$T/out" 2>&1
  check "once the folder can be read, both folders are excluded (exit 0)" is "$?" 0
  check "  Xcode's DerivedData" has "$STUB_STATE/calls" "^tmutil addexclusion $HOME/Library/Developer/Xcode/DerivedData\$"
  check "  and the shared build folder" has "$STUB_STATE/calls" "^tmutil addexclusion $HOME/builds\$"

  # The check must say "safe" before a folder is excluded. A check that cannot run (here: a clone
  # without the library that it needs) is no such answer: nothing is excluded, and setup fails.
  new_env setup_tm_checker
  mkdir -p "$T/clone" "$HOME/Library/Developer/Xcode/DerivedData" "$HOME/Library/Developer/XCTestDevices"
  cp -R "$REPO/bin" "$REPO/scripts" "$REPO/VERSION" "$T/clone/"
  rm "$T/clone/scripts/lib/satlib.py"
  DERIVED_DATA_ROOT=$HOME "$T/clone/scripts/setup" --no-agents --time-machine >"$T/out" 2>&1
  check "a safety check that cannot run, with the home folder as DERIVED_DATA_ROOT: setup fails" [ "$?" -ne 0 ]
  check "  the home folder is not excluded from the backup" hasnt "$STUB_STATE/calls" "tmutil addexclusion $HOME\$"
  check "  nothing at all is excluded" hasnt "$STUB_STATE/calls" "tmutil addexclusion"
  check "  setup says that the check failed" has "$T/out" "FAILED  Time Machine: the safety check of .* failed"
  check "  and that nothing was excluded" has "$T/out" "nothing was excluded"
  "$T/clone/scripts/setup" --no-agents --time-machine >"$T/out" 2>&1
  check "the same with the default folders: setup fails" [ "$?" -ne 0 ]
  check "  nothing is excluded" hasnt "$STUB_STATE/calls" "tmutil addexclusion"
  check "  no exclusion is recorded for undo" hasnt "$HOME/.config/satellites/setup-manifest" "^tm"
  "$T/clone/scripts/setup" --dry-run --no-agents --time-machine >"$T/out" 2>&1
  check "  the dry run fails in the same way, and says so" has "$T/out" "FAILED  Time Machine: the safety check of .* failed"
  # A check that answers something else than "safe" or a reason is not a positive answer either.
  printf 'def broad_reason(path, **more):\n    print("all good")\n    return None\nHOME = ""\n' >"$T/clone/scripts/lib/satlib.py"
  "$T/clone/scripts/setup" --no-agents --time-machine >"$T/out" 2>&1
  check "a check that prints more than its answer: setup fails" [ "$?" -ne 0 ]
  check "  nothing is excluded" hasnt "$STUB_STATE/calls" "tmutil addexclusion"

  # Time Machine: an exclusion is added, and recorded for undo, only when tmutil says plainly
  # that the folder is included. An unknown state is left as it is.
  new_env setup_tm_unknown
  local X=$HOME/Library/Developer/Xcode/DerivedData
  mkdir -p "$X"
  STUB_ISEXCLUDED_FAIL=1 "$S/setup" --no-agents --time-machine >"$T/out" 2>&1
  check "tmutil cannot say whether a folder is excluded: that step fails (exit 1)" is "$?" 1
  check "  it says that it cannot tell" has "$T/out" "FAILED  Time Machine: cannot tell whether $X is excluded"
  check "  no exclusion is added" hasnt "$STUB_STATE/calls" "tmutil addexclusion"
  check "  and none is recorded for undo" hasnt "$HOME/.config/satellites/setup-manifest" "^tm"
  STUB_ISEXCLUDED_SAYS="no answer that setup knows" "$S/setup" --no-agents --time-machine >"$T/out" 2>&1
  check "an answer that is neither [Excluded] nor [Included]: the same (exit 1)" is "$?" 1
  check "  no exclusion is added" hasnt "$STUB_STATE/calls" "tmutil addexclusion"
  echo "$X" >"$STUB_STATE/excluded" # your own exclusion, from before Satellites
  "$S/setup" --no-agents --time-machine >"$T/out" 2>&1
  check "a folder that you excluded yourself is kept" has "$T/out" "kept    Time Machine already skips $X"
  check "  and not recorded as setup's" hasnt "$HOME/.config/satellites/setup-manifest" "^tm.*$X\$"
  "$S/setup" --undo --apply >"$T/out" 2>&1
  check "  so undo leaves your exclusion" hasnt "$STUB_STATE/calls" "tmutil removeexclusion $X"
  check "  while it removes the one that setup added" has "$STUB_STATE/calls" "tmutil removeexclusion $HOME/.derived"

  # A path that would run as code inside a file that setup writes is refused.
  new_env setup_path_chars
  local bad
  for bad in 'ho$(touch pwned)me' 'ho`touch pwned`me' "ho
me"; do
    mkdir -p "$T/$bad"
    HOME="$T/$bad" "$S/setup" --no-agents --build-lock >"$T/out" 2>&1
    check "a home folder with \$, \` or a line break in its name is refused (exit 64)" is "$?" 64
    check "  nothing was written there" is "$(find "$T/$bad" -mindepth 1 | wc -l | tr -d ' ')" 0
  done
  "$S/setup" --no-agents --build-lock >"$T/out" 2>&1
  check "in the build lock, every path stands in single quotes (never where the shell reads it as code)" is \
    "$(grep -F "$HOME" "$HOME/.local/share/satellites/bin/xcodebuild" | grep -cv "^[a-z]*='[^']*'\$")" 0
}

# undo reads every option, and removes a LaunchAgent's file and its manifest line only when
# the job is proven unloaded.
test_setup_undo_checks() {
  new_env setup_undo_options
  local M=$HOME/.config/satellites/setup-manifest
  "$S/setup" --agents memguard >"$T/out" 2>&1
  "$S/setup" --undo --dry-run --not-an-option >"$T/out" 2>&1
  check "undo with an unknown second option is a usage error (exit 64)" is "$?" 64
  "$S/setup" --undo --apply --dry-run >"$T/out" 2>&1
  check "undo --apply --dry-run is refused (exit 64): they exclude each other" is "$?" 64
  check "  nothing was removed" [ -f "$(agent memguard)" ]
  "$S/setup" --undo --dry-run --apply >"$T/out" 2>&1
  check "  in the other order too (exit 64)" is "$?" 64
  check "  nothing was removed" [ -f "$(agent memguard)" ]
  check "  nothing was unloaded" hasnt "$STUB_STATE/calls" "launchctl bootout"
  "$S/setup" --apply-memguard --observe-memguard >"$T/out" 2>&1
  check "setup --apply-memguard --observe-memguard is refused (exit 64)" is "$?" 64

  # A bootout that fails: the job still runs, so its file and its manifest line stay.
  STUB_BOOTOUT_FAIL=1 "$S/setup" --undo --apply >"$T/out" 2>&1
  check "a LaunchAgent that cannot be stopped: undo fails (exit 1)" is "$?" 1
  check "  it says so" has "$T/out" "FAILED  stop and remove LaunchAgent local.satellites.memguard"
  check "  its file is kept" [ -f "$(agent memguard)" ]
  check "  its manifest line is kept" has "$M" "$(agent memguard)"
  "$S/setup" --undo --apply >"$T/out" 2>&1
  check "a second undo, once the job can be stopped, removes it (exit 0)" is "$?" 0
  check "  its file is gone" [ ! -e "$(agent memguard)" ]
  check "  the job is not loaded" hasnt "$STUB_STATE/loaded" "local.satellites.memguard"

  # launchctl that cannot answer is no proof that the job is gone: the file and the manifest line
  # stay, undo says so, and fails.
  new_env setup_undo_launchctl_error
  M=$HOME/.config/satellites/setup-manifest
  "$S/setup" --agents memguard >"$T/out" 2>&1
  STUB_BOOTOUT_FAIL=1 STUB_PRINT_FAIL=1 "$S/setup" --undo --apply >"$T/out" 2>&1
  check "launchctl fails for the stop and for the look at the job: undo fails (exit 1)" is "$?" 1
  check "  the job's file is kept" [ -f "$(agent memguard)" ]
  check "  its manifest line is kept" has "$M" "$(agent memguard)"
  check "  undo says that launchctl gave no answer" has "$T/out" "kept $(agent memguard) and its line in the manifest: launchctl could not say whether local.satellites.memguard is still loaded"
  check "  with what launchctl said" has "$T/out" "launchctl stub: print failed"
  check "  the job is still loaded" has "$STUB_STATE/loaded" "local.satellites.memguard"
  STUB_PRINT_FAIL=1 "$S/setup" --undo --apply >"$T/out" 2>&1
  check "the stop works, but launchctl cannot say that the job is gone: undo still fails (exit 1)" is "$?" 1
  check "  the file is kept" [ -f "$(agent memguard)" ]
  "$S/setup" --undo --apply >"$T/out" 2>&1
  check "once launchctl says that there is no such job, undo removes the file (exit 0)" is "$?" 0
  check "  it is gone" [ ! -e "$(agent memguard)" ]
  check "  the manifest is empty now" [ ! -e "$M" ]

  # A plist that someone removed: the job that setup loaded still runs. undo stops it.
  new_env setup_undo_missing_plist
  M=$HOME/.config/satellites/setup-manifest
  "$S/setup" --agents memguard >"$T/out" 2>&1
  rm "$(agent memguard)"
  STUB_BOOTOUT_FAIL=1 "$S/setup" --undo --apply >"$T/out" 2>&1
  check "a LaunchAgent whose file is gone and that cannot be stopped: undo fails (exit 1)" is "$?" 1
  check "  its manifest line is kept" has "$M" "$(agent memguard)"
  "$S/setup" --undo --apply >"$T/out" 2>&1
  check "a LaunchAgent whose file is gone: undo exits 0" is "$?" 0
  check "  and it unloaded the job" hasnt "$STUB_STATE/loaded" "local.satellites.memguard"
  check "  the manifest is empty now" [ ! -e "$M" ]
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

  # The error output of the two LaunchAgents: launchd sends it to <name>.err in the log folder,
  # and a setting that stops the script on every start writes a line each time. The script
  # itself moves that file to .1, under the same rule as its log, before it reads its settings.
  new_env err_rotation
  local E=$HOME/Library/Logs/satellites a head="# Satellites log file. Satellites may move it to <name>.1 when it is large."
  mkdir -p "$E"
  config "MEMGUARD_LIMIT_MB=lots\nLOAD_LOG_THRESHOLD=lots\n" # a bad setting: each start ends with one line of error output
  for a in memguard load-logger; do
    : >"$E/$a.err" # as launchd makes it
    "$S/$a" 2>>"$E/$a.err"
    check "$a with a bad setting ends with exit 64" is "$?" 64
    check "  its error file, empty until then, starts with the Satellites first line" is "$(head -1 "$E/$a.err")" "$head"
    check "  and holds the error" has "$E/$a.err" "^$a: .*must be"
    pad "$E/$a.err"
    "$S/$a" 2>>"$E/$a.err"
    check "$a: its error file over 1 MB moves to .1 when the script starts" [ "$(wc -c <"$E/$a.err.1")" -gt 1000000 ]
    check "  a new error file starts, with the first line" is "$(head -1 "$E/$a.err")" "$head"
    check "  and holds the new error: the script writes to the new file" has "$E/$a.err" "^$a: .*must be"
    check "  it is small" [ "$(wc -c <"$E/$a.err")" -lt 10000 ]
    pad "$E/$a.err"
    echo "my own file" >"$E/$a.err.1"
    "$S/$a" 2>>"$E/$a.err"
    check "$a: a big error file is never moved over a .1 that Satellites did not make" is "$(cat "$E/$a.err.1")" "my own file"
    rm "$E/$a.err.1"
    echo "not made by Satellites" >"$E/$a.err"
    pad "$E/$a.err"
    "$S/$a" 2>>"$E/$a.err"
    check "$a: a big error file without the first line is never moved" [ ! -e "$E/$a.err.1" ]
    rm "$E/$a.err"
    "$S/$a" 2>"$T/elsewhere.err"
    check "$a: with its error output elsewhere, it makes no error file" [ ! -e "$E/$a.err" ]
    check "  and writes no first line to that other place" hasnt "$T/elsewhere.err" "Satellites log file"
  done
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

  # status tells the mode of the job that is loaded (the arguments that it runs with), not only
  # that of its file: after a reload that failed, the old job still runs in its old mode.
  new_env setup_status_loaded_mode
  mksim "$PROT" "My iPhone"
  "$S/setup" --protect "$PROT" --apply-memguard >"$T/out" 2>&1
  "$S/setup" --status >"$T/status" 2>&1
  check "memguard loaded in acting mode: status says that it acts" has "$T/status" "^agent memguard: installed, loaded, acts: stops runaway job work$"
  STUB_BOOTOUT_FAIL=1 STUB_BOOTSTRAP_FAIL=5 "$S/setup" --agents memguard --observe-memguard >"$T/out" 2>&1
  check "a switch to observe mode whose reload fails: setup fails (exit 1)" is "$?" 1
  check "  the file on disk says observe mode now" has "$(agent memguard)" "<string>--dry-run</string>"
  "$S/setup" --status >"$T/status" 2>&1
  check "  status still says that the loaded job acts" has "$T/status" "^agent memguard: installed, loaded, acts: stops runaway job work"
  check "  it does not call the loaded job an observer" hasnt "$T/status" "^agent memguard: installed, loaded, observe mode"
  check "  it says that the file differs, and what to do" has "$T/status" \
    "(the loaded job; its file says: observe mode: logs, stops nothing. They differ: run satellites setup again to load the file)$"
  "$S/setup" --observe-memguard >"$T/out" 2>&1
  "$S/setup" --status >"$T/status" 2>&1
  check "once the reload works, status says observe mode, in one piece" has "$T/status" "^agent memguard: installed, loaded, observe mode: logs, stops nothing$"
  rm -f "$STUB_STATE/jobs/local.satellites.memguard" # a launchctl that shows no arguments for the job
  "$S/setup" --status >"$T/status" 2>&1
  check "a loaded job whose arguments launchctl does not show: status says that its mode cannot be read" has "$T/status" \
    "^agent memguard: installed, loaded (its mode cannot be read from launchctl); its file says: observe mode: logs, stops nothing$"
  "$S/setup" --undo --apply >"$T/out" 2>&1
  "$S/setup" --no-agents >"$T/out" 2>&1
  check "status exits 0 through all of this" is "$("$S/setup" --status >/dev/null 2>&1; echo $?)" 0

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

# The automatic cleanup is a LaunchAgent that setup installs only when you opt in. It starts in
# watch mode; act mode comes only after a round in watch mode has finished. status shows its
# mode and its last run, health shows the last run, and undo removes it.
test_setup_auto_cleanup() {
  new_env setup_auto_cleanup
  local M=$HOME/.config/satellites/setup-manifest W=$HOME/.cache/satellites/auto-cleanup A o
  A=$(agent auto-cleanup)
  round() { "$(/usr/bin/plutil -extract ProgramArguments.0 raw -o - "$A")" "$(/usr/bin/plutil -extract ProgramArguments.1 raw -o - "$A")"; }
  mksim "$PROT" "My iPhone"
  mksim "$OTHER" "Other iPhone"
  "$S/setup" --protect "$PROT" >"$T/out" 2>&1
  check "setup without the opt-in installs no automatic cleanup" [ ! -e "$A" ]
  check "  the two monitors are installed" test -f "$(agent memguard)" -a -f "$(agent load-logger)"
  "$S/setup" --status >"$T/status" 2>&1
  check "  status says that it is not installed, and how to opt in" has "$T/status" \
    "^agent auto-cleanup: not installed (opt in: satellites setup --auto-cleanup; it starts in watch mode and deletes nothing)$"
  "$S/setup" --dry-run --auto-cleanup >"$T/out" 2>&1
  check "the dry run of the opt-in shows the step" has "$T/out" \
    "^would   LaunchAgent local.satellites.auto-cleanup (watch mode: logs what it would delete, deletes nothing)$"
  check "  and installs nothing" [ ! -e "$A" ]
  "$S/setup" --apply-auto-cleanup >"$T/out" 2>&1
  check "act mode before a round in watch mode has finished: that step fails (exit 1)" is "$?" 1
  check "  it says why, and what to do" has "$T/out" \
    "^FAILED  LaunchAgent local.satellites.auto-cleanup in act mode refused: act mode deletes nothing now: no round in watch mode has run to its end yet\. "
  check "  nothing was installed" [ ! -e "$A" ]
  "$S/setup" --auto-cleanup >"$T/out" 2>&1
  check "setup --auto-cleanup exits 0" is "$?" 0
  check "  the LaunchAgent is installed" /usr/bin/plutil -lint -s "$A"
  check "  with no placeholder left" hasnt "$A" "__"
  check "  it runs the auto-cleanup script" has "$A" "<string>$S/auto-cleanup</string>"
  check "  in watch mode" has "$A" "<string>--dry-run</string>"
  check "  with the config path" has "$A" "<string>$HOME/.config/satellites/config</string>"
  check "  on a schedule" is "$(/usr/bin/plutil -extract StartInterval raw -o - "$A")" 900
  check "  it is loaded" has "$STUB_STATE/calls" "launchctl bootstrap gui/$(id -u) $A"
  check "  and in the manifest, for undo" has "$M" "$A"
  check "  the monitors are still there" test -f "$(agent memguard)" -a -f "$(agent load-logger)"
  "$S/setup" --status >"$T/status" 2>&1
  check "status shows its mode" has "$T/status" "^agent auto-cleanup: installed, loaded, watch mode: logs what it would delete, deletes nothing$"
  check "  and that it has not run yet" has "$T/status" "^auto-cleanup last run: none yet"
  "$S/setup" --apply-auto-cleanup >"$T/out" 2>&1
  check "installed, but still without a finished round in watch mode: act mode is still refused (exit 1)" is "$?" 1
  check "  it stays in watch mode" has "$A" "<string>--dry-run</string>"

  # A round, with the arguments that the LaunchAgent gives it.
  mkdd "$HOME/.derived/MyApp-1234" && old "$HOME/.derived/MyApp-1234"
  round >"$T/out" 2>&1
  check "a round with the LaunchAgent's arguments exits 0" is "$?" 0
  check "  it is a round in watch mode: it would delete the idle build folder" has "$T/out" "^would-delete  *[0-9.]*GB $HOME/.derived/MyApp-1234 "
  check "  and deletes nothing" [ -d "$HOME/.derived/MyApp-1234/Build" ]
  "$S/setup" --status >"$T/status" 2>&1
  check "status shows the last run" has "$T/status" "^auto-cleanup last run: 20[0-9-]* [0-9:]*: done, watch mode: it would delete 1 item and free "
  HEALTH_LOW_FREE_GB=0 HEALTH_STOP_FREE_GB=0 "$S/health-check" >"$T/health" 2>&1
  check "satellites health shows the last run, in one line" is "$(grep -c '^== automatic cleanup, last run: 20.*done, watch mode: it would delete 1 item' "$T/health")" 1
  check "  its last line is still the verdict" is "$(tail -1 "$T/health" | cut -c1-9)" "verdict: "
  HEALTH_LOW_FREE_GB=0 HEALTH_STOP_FREE_GB=0 "$S/health-check" -q >"$T/health" 2>&1
  check "  satellites health -q still prints the verdict line only" is "$(sed 's/^verdict: .*/verdict/' "$T/health")" verdict

  "$S/setup" --apply-auto-cleanup >"$T/out" 2>&1
  check "after a round in watch mode, --apply-auto-cleanup switches to act mode (exit 0)" is "$?" 0
  check "  the mode change is printed: what act mode does, and to what" has "$T/out" \
    "^change  auto-cleanup: watch mode: logs what it would delete, deletes nothing -> act mode: moves idle Xcode build folders into quarantine, and removes them for good after the grace time$"
  check "  the LaunchAgent has the argument of act mode" has "$A" "<string>--apply</string>"
  "$S/setup" --status >"$T/status" 2>&1
  check "status says act mode" has "$T/status" "^agent auto-cleanup: installed, loaded, act mode: moves idle Xcode build folders into quarantine, and removes them for good after the grace time$"
  round >"$T/out" 2>&1
  check "a round with the LaunchAgent's arguments now takes the idle build folder into quarantine" \
    test ! -e "$HOME/.derived/MyApp-1234" -a -d "$HOME/.derived/.satellites-quarantine"
  "$S/setup" --status >"$T/status" 2>&1
  check "  status shows that run" has "$T/status" "^auto-cleanup last run: 20[0-9-]* [0-9:]*: done, act mode: moved 1 item into quarantine "
  "$S/setup" >"$T/out" 2>&1
  check "a plain re-run (after brew upgrade) keeps act mode" has "$A" "<string>--apply</string>"
  check "  and prints no mode change" hasnt "$T/out" "^change"
  mkdir -p "$HOME/.config/satellites"
  touch "$HOME/.config/satellites/auto-cleanup-off"
  "$S/setup" --status >"$T/status" 2>&1
  check "with the off file there, status says that it is paused" has "$T/status" \
    "^auto-cleanup: paused by $HOME/.config/satellites/auto-cleanup-off (it deletes nothing while that file exists)$"
  rm "$HOME/.config/satellites/auto-cleanup-off"
  "$S/setup" --watch-auto-cleanup >"$T/out" 2>&1
  check "--watch-auto-cleanup switches back, and says so" has "$T/out" "^change  auto-cleanup: act mode: .* -> watch mode: "
  check "  the LaunchAgent is in watch mode again" has "$A" "<string>--dry-run</string>"
  mkdir -p "$T/more"
  echo "CLEANUP_DERIVED_ROOTS=$T/more" >>"$HOME/.config/satellites/config"
  "$S/setup" --apply-auto-cleanup >"$T/out" 2>&1
  check "act mode after the settings changed (one more folder), before a round in watch mode has looked there: refused (exit 1)" is "$?" 1
  check "  it names the setting that changed since the last round in watch mode, then and now" has "$T/out" \
    "in act mode refused: act mode deletes nothing now: since the last round in watch mode, this changed: CLEANUP_DERIVED_ROOTS (then: none; now: $T/more)\. "
  check "  it stays in watch mode" has "$A" "<string>--dry-run</string>"
  "$S/setup" --dry-run --apply-auto-cleanup >"$T/out" 2>&1
  check "  the dry run says the same" has "$T/out" "^FAILED  LaunchAgent local.satellites.auto-cleanup in act mode refused: act mode deletes nothing now: since the last round in watch mode"
  sed -i '' '/^CLEANUP_DERIVED_ROOTS=/d' "$HOME/.config/satellites/config"
  # A setting that only your shell has. The LaunchAgent reads the config file and not your shell,
  # and setup compares what the round in watch mode ran with to what the agent will run with:
  # it names the setting, and the way out is no loop.
  export CLEANUP_SHARED_DERIVED_IDLE_HOURS=48
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "(a round in watch mode, run by hand in a shell that sets an idle time of its own)" has "$T/out" "^looks in: $HOME/.derived (build folders, idle 2 days)$"
  check "  the round itself says that this setting is the shell's, and what the LaunchAgent reads" has "$T/out" \
    "^from your shell, not from the config file: CLEANUP_SHARED_DERIVED_IDLE_HOURS\. The LaunchAgent reads only $HOME/.config/satellites/config: this round counts for it when that file gives the same values$"
  "$S/setup" --apply-auto-cleanup >"$T/out" 2>&1
  check "act mode after a round in watch mode that ran with a setting of your shell: refused (exit 1)" is "$?" 1
  check "  setup names that setting, with the value of the round and the value that the LaunchAgent would run with" has "$T/out" \
    "in act mode refused: act mode deletes nothing now: since the last round in watch mode, this changed: CLEANUP_SHARED_DERIVED_IDLE_HOURS (then: 48; now: 72)\. "
  check "  and says where the LaunchAgent reads its settings" has "$T/out" \
    "The LaunchAgent reads its settings from $HOME/.config/satellites/config, not from the variables of your shell"
  echo "CLEANUP_SHARED_DERIVED_IDLE_HOURS=48" >>"$HOME/.config/satellites/config"
  "$S/setup" --apply-auto-cleanup >"$T/out" 2>&1
  check "  with that setting saved in the config file, the same round in watch mode counts: setup switches to act mode (exit 0)" is "$?" 0
  check "  the LaunchAgent has the argument of act mode" has "$A" "<string>--apply</string>"
  unset CLEANUP_SHARED_DERIVED_IDLE_HOURS
  sed -i '' '/^CLEANUP_SHARED_DERIVED_IDLE_HOURS=/d' "$HOME/.config/satellites/config"
  "$S/setup" --watch-auto-cleanup >"$T/out" 2>&1
  round >"$T/out" 2>&1
  PROTECTED_SIMS=$OTHER "$S/setup" --apply-auto-cleanup >"$T/out" 2>&1
  check "act mode with a protection that is only in the environment: refused (exit 1)" is "$?" 1
  check "  it says why" has "$T/out" "FAILED .*$OTHER is protected in your environment"
  check "  it stays in watch mode" has "$A" "<string>--dry-run</string>"
  for o in "--no-agents --auto-cleanup" "--no-agents --apply-auto-cleanup" "--watch-auto-cleanup --no-agents" \
    "--apply-auto-cleanup --watch-auto-cleanup"; do
    # shellcheck disable=SC2086 # the options
    "$S/setup" $o >"$T/out" 2>&1
    check "setup $o: the options exclude each other (exit 64)" is "$?" 64
  done
  echo "CLEANUP_AUTO_GRACE_HOURS=0" >>"$HOME/.config/satellites/config"
  "$S/setup" --auto-cleanup >"$T/out" 2>&1
  check "with a bad setting of the automatic cleanup in the config: that step fails (exit 1)" is "$?" 1
  check "  it says which setting" has "$T/out" "^FAILED  LaunchAgent local.satellites.auto-cleanup: its settings are wrong (.*CLEANUP_AUTO_GRACE_HOURS must be 1 or more"
  sed -i '' '/^CLEANUP_AUTO_GRACE_HOURS=/d' "$HOME/.config/satellites/config"

  # The build folder that act mode took still waits in quarantine: nothing strands it there.
  "$S/setup" --status >"$T/status" 2>&1
  check "status counts what waits in quarantine, and gives the commands with the full path of satellites" has "$T/status" \
    "^auto-cleanup: 1 item(s) wait in quarantine ($SAT_BIN auto-cleanup --list names each one; --restore NAME puts one back)$"
  "$S/setup" --undo >"$T/out" 2>&1
  check "the dry run of undo names the LaunchAgent" has "$T/out" "^would   stop and remove LaunchAgent local.satellites.auto-cleanup$"
  check "  and removes nothing" [ -f "$A" ]
  "$S/setup" --undo --apply >"$T/out" 2>&1
  check "undo --apply exits 0" is "$?" 0
  check "  it says that an item is left in quarantine, that nothing removes it now, and how to put it back or to remove it" has "$T/out" \
    "^note    the automatic cleanup left 1 item(s) in quarantine, and nothing removes them now\. Put one back with: $SAT_BIN auto-cleanup --restore NAME\. To remove one for good, delete it where it is, by hand, after a look\. They are:$"
  check "  and where it is" has "$T/out" "  $HOME/.derived/MyApp-1234 (in $HOME/.derived/.satellites-quarantine/2[0-9a-f-]*; removed for good not before "
  check "  it removed the LaunchAgent of the automatic cleanup" [ ! -e "$A" ]
  check "  and unloaded it" has "$STUB_STATE/calls" "launchctl bootout gui/$(id -u)/local.satellites.auto-cleanup"
  check "  the job is no longer loaded" hasnt "$STUB_STATE/loaded" "local.satellites.auto-cleanup"
  check "  no line for it is left in the manifest" hasnt "$M" "auto-cleanup"
  check "  its log is kept" [ -f "$(aclog)" ]
  check "  and so is its state: the last run" [ -f "$W/last-run" ]
  "$S/auto-cleanup" --restore "$HOME/.derived/MyApp-1234" >"$T/out" 2>&1
  check "after undo, --restore still puts the build folder back" [ -d "$HOME/.derived/MyApp-1234/Build" ]
  "$S/setup" >"$T/out" 2>&1
  check "after undo, a plain setup does not bring it back" [ ! -e "$A" ]
  "$S/setup" --agents auto-cleanup >"$T/out" 2>&1
  check "setup --agents auto-cleanup installs it too, in watch mode" has "$A" "<string>--dry-run</string>"
}

# Options that exclude each other stop setup before it changes anything (exit 64); the options
# of --protect-existing may stand in any order; --protect checks what it protects.
test_setup_options() {
  new_env setup_options
  local o before
  # What is in the home folder. Apple's /usr/bin/python3 may write its own bytecode cache under
  # ~/Library/Caches/com.apple.python: that is the system's, not Satellites'.
  tree() { find "$HOME" | grep -Ev '/home/Library(/Caches(/com\.apple\.python(/.*)?)?)?$' | LC_ALL=C sort; }
  mksim "$PROT" "My iPhone"
  mksim "$OTHER" "Old iPhone" Shutdown unavailable
  before=$(tree)
  for o in "--no-agents --apply-memguard" "--apply-memguard --no-agents" "--no-agents --observe-memguard" \
    "--no-agents --agents memguard" "--agents memguard --no-agents" "--agents load-logger --no-agents --dry-run"; do
    # shellcheck disable=SC2086 # the options
    "$S/setup" $o >"$T/out" 2>&1
    check "setup $o: the options exclude each other (exit 64)" is "$?" 64
    check "  it says so" has "$T/out" "^satellites setup: .* exclude each other"
  done
  for o in "" "," " , "; do
    "$S/setup" --dry-run --protect "$o" --apply-memguard >"$T/out" 2>&1
    check "setup --protect '$o': an empty list of UDIDs is refused (exit 64)" is "$?" 64
    check "  it says that --protect needs UDIDs" has "$T/out" "^satellites setup: --protect needs UDIDs"
  done
  "$S/setup" --agents "" >"$T/out" 2>&1
  check "setup --agents '': an empty list is refused (exit 64)" is "$?" 64
  "$S/setup" --protect "$OTHER" >"$T/out" 2>&1
  check "--protect refuses a simulator whose runtime is not available (exit 64)" is "$?" 64
  check "  it says why" has "$T/out" "^satellites setup: the runtime of simulator $OTHER (Old iPhone) is not available"
  "$S/setup" --protect "$PROT,$OTHER" >"$T/out" 2>&1
  check "  also as one of two (exit 64)" is "$?" 64
  STUB_LIST_FAIL=1 "$S/setup" --protect "$PROT" >"$T/out" 2>&1
  check "--protect when simctl cannot list the simulators: refused (exit 64): it cannot check the simulator" is "$?" 64
  check "none of these changed anything" [ "$(tree)" = "$before" ]
  check "  nor loaded a LaunchAgent" hasnt "$STUB_STATE/calls" "launchctl bootstrap"
  "$S/setup" --no-agents --protect "$PROT" >"$T/out" 2>&1
  check "--protect with an available simulator still works (exit 0)" is "$?" 0
  check "  it is in the config" has "$HOME/.config/satellites/config" "^PROTECTED_SIMS=$PROT$"

  # --protect-existing: its options in any order.
  new_env setup_protect_existing_order
  mksim "$PROT" "My iPhone"
  "$S/setup" --dry-run --protect-existing >"$T/out" 2>&1
  check "setup --dry-run --protect-existing (the option second) exits 0" is "$?" 0
  check "  it is the dry run of --protect-existing" has "$T/out" "^Satellites setup --protect-existing (dry run"
  check "  and changes nothing" [ ! -e "$HOME/.config/satellites/config" ]
  "$S/setup" --apply --protect-existing >"$T/out" 2>&1
  check "setup --apply --protect-existing exits 0" is "$?" 0
  check "  and saves the list" has "$HOME/.config/satellites/config" "^PROTECTED_SIMS=$PROT$"
  "$S/setup" --protect-existing --apply --dry-run >"$T/out" 2>&1
  check "--protect-existing --apply --dry-run: they exclude each other (exit 64)" is "$?" 64
  "$S/setup" --protect-existing --no-agents >"$T/out" 2>&1
  check "--protect-existing with an option of setup: refused (exit 64)" is "$?" 64
  "$S/setup" --no-agents --protect-existing >"$T/out" 2>&1
  check "  in the other order too (exit 64)" is "$?" 64

  # A file in the folder of job-sim's records makes a simulator job-sim's own only when it is a
  # record of that simulator, with its name. Anything else there must not keep a simulator of
  # yours out of the protected list.
  new_env setup_protect_existing_records
  local R=$HOME/.cache/satellites/sims
  mksim "$PROT" "My iPhone"
  mksim "$OTHER" "Work iPhone"
  mksim "$LEAK" "Renamed by me"
  mksim "$JOB" "job-sim-x-aaaaaa"
  mkrec "$JOB" "job-sim-x-aaaaaa"
  : >"$R/$PROT"                                 # an empty file under the UDID
  printf 'udid=%s\nname=job-sim-other-bbbbbb\n' "$JOB" >"$R/$OTHER" # the record of another simulator
  mkrec "$LEAK" "job-sim-y-cccccc"              # a record with a name that the simulator no longer has
  "$S/setup" --protect-existing >"$T/out" 2>&1
  check "--protect-existing exits 0" is "$?" 0
  check "an empty file under a simulator's UDID is no record: the simulator is protected" has "$T/out" "+  $PROT  My iPhone"
  check "a record of another simulator under its UDID is none either" has "$T/out" "+  $OTHER  Work iPhone"
  check "a record with another name than the simulator has now is none either" has "$T/out" "+  $LEAK  Renamed by me"
  check "a simulator with a record of its own, under its name, is job-sim's" has "$T/out" "$JOB  job-sim-x-aaaaaa.*made by job-sim"
  check "  three are in the list to protect" has "$T/out" "3 simulator(s) in this list"

  # Two setups at the same moment: each adds its simulator, and neither loses the other's.
  new_env setup_protect_at_once
  local u pids="" all="$PROT $OTHER $JOB $LEAK $NOREC $BUSY" n=0
  for u in $all; do mksim "$u" "iPhone $((n += 1))"; done
  "$S/setup" --no-agents >"$T/out" 2>&1
  # A slow mv: every setup has read the list before the first one writes its own.
  mkdir -p "$T/bin"
  printf '#!/bin/sh\nsleep 0.3\nexec /bin/mv "$@"\n' >"$T/bin/mv"
  chmod +x "$T/bin/mv"
  for u in $all; do
    PATH="$T/bin:$PATH" "$S/setup" --no-agents --protect "$u" >"$T/out-$u" 2>&1 &
    pids="$pids $!"
  done
  n=0
  for u in $pids; do wait "$u" || n=$((n + 1)); done
  check "six setups that each protect one simulator, at the same moment: all exit 0" is "$n" 0
  check "  the config holds all six" is \
    "$(sed -n 's/^PROTECTED_SIMS=//p' "$HOME/.config/satellites/config" | tr ',' '\n' | LC_ALL=C sort | tr '\n' ' ')" \
    "$(printf '%s\n' $all | LC_ALL=C sort | tr '\n' ' ')"
  check "  in one PROTECTED_SIMS line" is "$(grep -c '^PROTECTED_SIMS=' "$HOME/.config/satellites/config")" 1

  # Nobody is logged in at the screen (an SSH session on a headless Mac): macOS cannot load a
  # LaunchAgent now. That is no failure: the files are in place, and setup says so in one line.
  new_env setup_no_login
  export STUB_NO_GUI=1
  "$S/setup" >"$T/out" 2>&1
  check "setup without a login at the screen exits 0" is "$?" 0
  check "  nothing is FAILED" hasnt "$T/out" "FAILED"
  check "  it does not show launchctl's error" hasnt "$T/out" "Bootstrap failed"
  check "  it says in one line that the LaunchAgents load at the next login, and that their files are in place" is \
    "$(grep -c 'nobody is logged in at the screen of this Mac.*their files are in place.*at the next login' "$T/out")" 1
  check "  the files are in place" /usr/bin/plutil -lint -s "$(agent memguard)"
  check "  and recorded for undo" has "$HOME/.config/satellites/setup-manifest" "$(agent load-logger)"
  check "  setup did not try to load them" hasnt "$STUB_STATE/calls" "launchctl bootstrap"
  "$S/setup" --status >"$T/status" 2>&1
  check "status says why they are not loaded" has "$T/status" \
    "^agent memguard: installed, NOT loaded (nobody is logged in at the screen: it loads at the next login), observe mode"
  "$S/setup" --undo --apply >"$T/out" 2>&1
  check "undo without a login at the screen exits 0: no job can be loaded then" is "$?" 0
  check "  the files are gone" [ ! -e "$(agent memguard)" ]
  "$S/setup" --dry-run >"$T/out" 2>&1
  check "the dry run says the same, and that the files would be in place" has "$T/out" \
    "nobody is logged in at the screen of this Mac.*their files would be in place"
  unset STUB_NO_GUI
  # launchctl that shows a gui domain, but answers the load with exit 125 (the domain does not
  # support it): the same case, seen later.
  STUB_BOOTSTRAP_FAIL=125 "$S/setup" >"$T/out" 2>&1
  check "a load that launchctl refuses with exit 125: setup exits 0" is "$?" 0
  check "  nothing is FAILED" hasnt "$T/out" "FAILED"
  check "  it says once that the LaunchAgents load at the next login" is "$(grep -c 'their files are in place.*at the next login' "$T/out")" 1
  check "  the files are in place" /usr/bin/plutil -lint -s "$(agent load-logger)"
  STUB_BOOTSTRAP_FAIL=5 "$S/setup" --agents load-logger >"$T/out" 2>&1
  check "a load that fails for another reason is still a failure (exit 1)" is "$?" 1
  check "  with launchctl's own words" has "$T/out" "Bootstrap failed: 5"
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

  # A zsh that splits words like sh (setopt sh_word_split, which some start files set): the
  # PATH block must not cut a PATH entry with a space in it into two.
  new_env setup_word_split
  local spaced="$T/tools dir/bin" zp
  mkdir -p "$spaced"
  echo "setopt sh_word_split" >"$HOME/.zshenv"
  "$S/setup" --no-agents --build-lock >"$T/out" 2>&1
  zp=$(env -i HOME="$HOME" PATH="/usr/bin:$spaced:/bin" zsh -c 'print -r -- $PATH')
  check "with sh_word_split set, a PATH entry with a space stays one entry" is "$zp" "$HOME/.local/share/satellites/bin:/usr/bin:$spaced:/bin"
  check "  the block names the build lock's folder once" is "$(printf '%s' "$zp" | tr ':' '\n' | grep -cxF "$HOME/.local/share/satellites/bin")" 1

  # With ZDOTDIR set, zsh reads its files from that folder: a zsh that starts with it must find
  # the build lock, and so must a zsh that starts without it.
  new_env setup_zdotdir
  local zpath f
  mkdir -p "$T/zsh"
  ZDOTDIR=$T/zsh "$S/setup" --no-agents --build-lock >"$T/out" 2>&1
  check "with ZDOTDIR set: setup exits 0" is "$?" 0
  zpath=$(env -i HOME="$HOME" ZDOTDIR="$T/zsh" PATH="$BASE_PATH" zsh -c 'print -r -- $PATH')
  check "a non-interactive zsh that starts with ZDOTDIR finds the build lock first" is "${zpath%%:*}" "$HOME/.local/share/satellites/bin"
  zpath=$(env -i HOME="$HOME" ZDOTDIR="$T/zsh" PATH="$BASE_PATH" zsh -l -c 'print -r -- $PATH')
  check "a login zsh with ZDOTDIR finds it first too" is "${zpath%%:*}" "$HOME/.local/share/satellites/bin"
  zpath=$(env -i HOME="$HOME" PATH="$BASE_PATH" zsh -c 'print -r -- $PATH')
  check "a zsh that starts without ZDOTDIR finds it first too (~/.zshenv)" is "${zpath%%:*}" "$HOME/.local/share/satellites/bin"
  ZDOTDIR=$T/zsh "$S/setup" --no-agents --build-lock >"$T/out" 2>&1
  check "a second setup adds no second PATH block" is "$(count "$T/zsh/.zshenv" '>>> satellites build lock >>>')" 1
  ZDOTDIR=$T/zsh "$S/setup" --undo --apply >"$T/out" 2>&1
  check "undo with ZDOTDIR exits 0" is "$?" 0
  for f in "$T/zsh/.zshenv" "$T/zsh/.zprofile" "$T/zsh/.zshrc" "$HOME/.zshenv"; do
    check "undo removed the PATH block from ${f#"$T"/}" hasnt "$f" "satellites build lock"
  done
  ZDOTDIR=zsh "$S/setup" --no-agents --build-lock >"$T/out" 2>&1
  check "a ZDOTDIR that is not an absolute path is refused (exit 64)" is "$?" 64
  check "  no PATH block was written through it" hasnt "$T/zsh/.zshenv" "satellites build lock"
}

# ---------------------------------------------------------------- the rest

# One version everywhere: the VERSION file (what `satellites --version` prints, and what the
# release workflow compares with the tag), the README's release badge and status line, and the
# newest release heading of the CHANGELOG.
test_version_agrees() {
  current=version_agrees
  local v badge status newest
  v=$(cat "$REPO/VERSION")
  badge=$(sed -n 's/.*img\.shields\.io\/badge\/release-\([0-9][0-9.]*\).*/\1/p' "$REPO/README.md" | head -1)
  status=$(sed -n 's/^> \*\*Status:\*\*[^0-9]*\([0-9][0-9.]*[0-9]\).*/\1/p' "$REPO/README.md" | head -1)
  newest=$(sed -n 's/^## \[\([0-9][0-9.]*\)\].*/\1/p' "$REPO/CHANGELOG.md" | head -1)
  check "VERSION holds one version number" grep -Eqx '[0-9]+\.[0-9]+\.[0-9]+' "$REPO/VERSION"
  check "the README's release badge shows the version in VERSION" is "$badge" "$v"
  check "the README's status line names the same version" is "$status" "$v"
  check "the newest release in the CHANGELOG is that version" is "$newest" "$v"
  check "satellites --version prints it" is "$("$REPO/bin/satellites" --version)" "satellites $v"
}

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
  local c
  for c in help --help -h; do
    "$REPO/bin/satellites" "$c" >"$T/out" 2>"$T/err"
    check "satellites $c exits 0" is "$?" 0
    check "  its first line says what the tool does" is "$(head -1 "$T/out")" \
      "satellites: keep a Mac responsive while many Xcode builds and iOS simulators run."
    check "  then comes the usage line" is "$(sed -n 3p "$T/out")" "Usage: satellites <command> [options]"
    check "  nothing is on stderr" [ ! -s "$T/err" ]
  done
  for c in setup status undo health cleanup auto-cleanup heavy-slot job-sim capped-run xcodebuild-lock test-change fast-test-plan \
    memguard simslim-guard load-logger active-work-gate; do
    check "help lists the command $c" has "$T/out" "^  $c "
  done
  check "help names every health verdict" has "$T/out" "OK, WAIT, STOP, UNKNOWN or LOW-DISK"
  check "help says nothing about how the wrapper is built" hasnt "$T/out" "no logic of its own"
  "$REPO/bin/satellites" capped-run --time 5 -- sh -c 'command -v satellites' >"$T/out" 2>&1
  check "a command inside finds satellites in a clone that is not in PATH" is "$(cat "$T/out")" "$REPO/bin/satellites"
  BUILD_LOCK=0 XCODEBUILD_REAL=$STUBS/xcodebuild-real "$REPO/bin/satellites" xcodebuild-lock -version >"$T/out" 2>&1
  check "the dispatcher runs xcodebuild-lock" has "$STUB_STATE/calls" "xcodebuild-real -version"
  "$S/setup" --help >"$T/out" 2>&1
  check "setup --help prints the header, not code" hasnt "$T/out" "sat_here"
}

# Every command answers -h and --help before anything else: usage on stdout, exit 0. It needs no
# config (a broken one does not stop it), makes no file and runs no tool.
test_help() {
  new_env help
  config "this line is not a setting\n" # stops every script, but not its help
  export XCODEBUILD_REAL=$STUBS/xcodebuild-real
  local c flag before
  : >"$STUB_STATE/calls"
  before=$(find "$T" | LC_ALL=C sort)
  for c in setup status undo health cleanup auto-cleanup active-work-gate capped-run dev-cleanup fast-test-plan health-check \
    heavy-slot job-sim load-logger memguard simslim-guard test-change xcodebuild-lock; do
    for flag in --help -h; do
      "$REPO/bin/satellites" "$c" "$flag" >"$T/out" 2>"$T/err"
      check "satellites $c $flag exits 0" is "$?" 0
      check "  its usage is on stdout" [ -s "$T/out" ]
      check "  nothing is on stderr" [ ! -s "$T/err" ]
    done
  done
  # --status takes no command: -h or --help after it is still a question for heavy-slot.
  for flag in --help -h; do
    "$REPO/bin/satellites" heavy-slot --status "$flag" >"$T/out" 2>"$T/err"
    check "satellites heavy-slot --status $flag exits 0: it shows the help, also with a config that does not load" is "$?" 0
    check "  its usage is on stdout" has "$T/out" "^heavy-slot: run a heavy command"
    check "  nothing is on stderr" [ ! -s "$T/err" ]
  done
  rm -f "$T/out" "$T/err"
  # Apple's /usr/bin/python3 may write its own bytecode cache under ~/Library/Caches/com.apple.python
  # (seen on GitHub's runners). That is the system's, not Satellites', so it is left out of the comparison.
  check "no help call made a file, wrote a log or took a lock" is \
    "$(find "$T" | grep -Ev '/home/Library(/Caches(/com\.apple\.python(/.*)?)?)?$' | LC_ALL=C sort)" \
    "$(printf '%s\n' "$before" | grep -Ev '/home/Library(/Caches(/com\.apple\.python(/.*)?)?)?$')"
  check "  none of them ran simctl, xcodebuild, launchctl or tmutil" [ ! -s "$STUB_STATE/calls" ]

  new_env help_options
  export XCODEBUILD_REAL=$STUBS/xcodebuild-real
  "$S/setup" --dry-run --no-agents --help >"$T/out" 2>&1
  check "--help after other options is still help (exit 0)" is "$?" 0
  check "  it is the help, not a setup run" hasnt "$T/out" "dry run: nothing changes"
  "$S/memguard" --bogus --help >"$T/out" 2>&1
  check "  for memguard too" is "$?" 0
  "$S/capped-run" -- sh -c 'echo "got $1"' _ --help >"$T/out" 2>&1
  check "what follows -- belongs to the command: capped-run passes --help on" is "$(cat "$T/out")" "got --help"
  "$S/heavy-slot" -- sh -c 'echo "got $1"' _ -h >"$T/out" 2>&1
  check "  heavy-slot too" is "$(cat "$T/out")" "got -h"
  "$S/heavy-slot" sh -c 'echo "got $1"' _ --help >"$T/out" 2>&1
  check "  also when its command comes without --" is "$(cat "$T/out")" "got --help"
  "$S/xcodebuild-lock" --help >"$T/out" 2>&1
  check "xcodebuild-lock --help prints its own help" has "$T/out" "one build lock for every xcodebuild"
  check "  it took no build slot" [ ! -e "$HOME/.cache/satellites/build-lock" ]
  check "  and did not run xcodebuild" hasnt "$STUB_STATE/calls" "xcodebuild-real"
  SATELLITES_XCODEBUILD_SHIM=1 "$S/xcodebuild-lock" --help >"$T/out" 2>&1
  check "called as xcodebuild (through the PATH entry of setup), --help goes to xcodebuild" has "$STUB_STATE/calls" "xcodebuild-real --help"
  check "  without a wait for a build slot" [ ! -e "$HOME/.cache/satellites/build-lock" ]

  # A usage error is exit 64 everywhere, and its message starts with the command that was run.
  for c in "nonsense" "setup --bogus" "status --bogus" "undo --bogus" "health --bogus" "health -q -q" "cleanup --bogus" \
    "cleanup --apply" "cleanup delete" "cleanup --json --log $T/log" "capped-run" "capped-run --bogus -- true" "job-sim" \
    "job-sim bogus" "job-sim delete" "job-sim delete not-a-udid" "job-sim reap --apply" "job-sim run --slim -- true" \
    "test-change" "test-change --bogus" "test-change --scheme" "fast-test-plan --bogus" "memguard --bogus" "heavy-slot" \
    "heavy-slot --bogus" "simslim-guard" "simslim-guard erase $OTHER" "load-logger --bogus" "active-work-gate --bogus" \
    "auto-cleanup --bogus" "auto-cleanup --apply --dry-run" "auto-cleanup --check --apply" "auto-cleanup --restore" \
    "auto-cleanup --list --apply" "auto-cleanup --restore one two"; do
    # shellcheck disable=SC2086 # the command and its arguments
    "$REPO/bin/satellites" $c >"$T/out" 2>&1
    check "usage error: 'satellites $c' exits 64" is "$?" 64
  done
  check "none of them ran a tool" hasnt "$STUB_STATE/calls" "simctl create\|simctl delete\|launchctl\|tmutil"
  "$REPO/bin/satellites" undo --bogus >"$T/out" 2>&1
  check "an error of undo names undo" has "$T/out" "^satellites undo: unknown option --bogus"
  "$REPO/bin/satellites" status --bogus >"$T/out" 2>&1
  check "an error of status names status" has "$T/out" "^satellites status: "
  "$REPO/bin/satellites" cleanup --apply >"$T/out" 2>&1
  check "an error of cleanup names cleanup" has "$T/out" "^satellites cleanup: the report has no --apply"
  "$REPO/bin/satellites" health --bogus >"$T/out" 2>&1
  check "an error of health names health" has "$T/out" "^satellites health: unknown option --bogus"
  PROTECTED_SIMS=not-a-udid "$REPO/bin/satellites" cleanup --only simulators >"$T/out" 2>&1
  check "a bad setting under cleanup names cleanup too" has "$T/out" "^satellites cleanup: PROTECTED_SIMS holds"
}

# Every verdict of the health check, with its exit code, from readings that the test gives. The
# disk is the real one: HEALTH_LOW_FREE_GB and HEALTH_STOP_FREE_GB put its two lines below or
# above its free space.
test_health_verdicts() {
  new_env health_verdicts
  local gb=1073741824
  swap() { echo "vm.swapusage=total = 8192.00M  used = $1.00M  free = $((8192 - $1)).00M  (encrypted)"; } # MB in use
  health() { # load compressed-GB pressure-level [low-free-GB [stop-free-GB [swap-MB]]] -> the verdict on a Mac with 8 cores and 16 GB
    readings hw.ncpu=8 "hw.memsize=$((16 * gb))" "vm.loadavg={ $1 1.00 1.00 }" "vm.compressor_bytes_used=$(($2 * gb))" \
      "kern.memorystatus_vm_pressure_level=$3" "$(swap "${6:-0}")"
    HEALTH_LOW_FREE_GB=${4:-0} HEALTH_STOP_FREE_GB=${5:-0} "$S/health-check" -q >"$T/out" 2>&1
  }
  health 1.00 1 1
  check "a quiet Mac: exit 0" is "$?" 0
  check "  verdict OK" is "$(cat "$T/out")" "verdict: OK"
  health 8.00 4 1
  check "load at the number of cores, and compressed memory at a quarter of RAM: still OK (exit 0)" is "$?" 0
  # The kernel's "warning" is a reason to wait. Swap in use is shown, but does not count.
  health 1.00 3 2 0 0 7066
  check "16 GB of RAM, 3 GB compressed, 6.9 GB of swap in use, pressure level warning: not OK (exit 1)" is "$?" 1
  check "  verdict WAIT, with the readings" is "$(cat "$T/out")" "verdict: WAIT (memory: compressed 3.0 GB, pressure warning)"
  health 1.00 1 2
  check "the kernel's pressure level is warning, and nothing else: exit 1" is "$?" 1
  check "  verdict WAIT" is "$(cat "$T/out")" "verdict: WAIT (memory: compressed 1.0 GB, pressure warning)"
  health 1.00 1 1 0 0 8090
  check "16 GB of RAM, 1 GB compressed, 7.9 GB of old swap in use, pressure level normal: OK (exit 0)" is "$?" 0
  check "  verdict OK" is "$(cat "$T/out")" "verdict: OK"
  HEALTH_LOW_FREE_GB=0 HEALTH_STOP_FREE_GB=0 "$S/health-check" >"$T/out" 2>&1
  check "  the full report shows the swap, as not counted" has "$T/out" "^== memory: .*; swap in use 7.9 GB (not counted"
  readings hw.ncpu=8 "hw.memsize=$((16 * gb))" "vm.loadavg={ 1.00 1.00 1.00 }" "vm.compressor_bytes_used=$gb" \
    kern.memorystatus_vm_pressure_level=1 vm.swapusage=
  HEALTH_LOW_FREE_GB=0 HEALTH_STOP_FREE_GB=0 "$S/health-check" >"$T/out" 2>&1
  check "swap that cannot be read: still OK (exit 0), as it does not count" is "$?" 0
  check "  the report shows it as unknown" has "$T/out" "^== memory: .*; swap in use unknown (not counted"
  health 9.00 1 1
  check "load above the number of cores: exit 1" is "$?" 1
  check "  verdict WAIT, with the reason" is "$(cat "$T/out")" "verdict: WAIT (load 9.00)"
  health 25.00 1 1
  check "load above 3 x the cores: exit 2" is "$?" 2
  check "  verdict STOP" is "$(cat "$T/out")" "verdict: STOP (load 25.00)"
  health 1.00 5 1
  check "compressed memory above a quarter of RAM: exit 1" is "$?" 1
  check "  verdict WAIT" is "$(cat "$T/out")" "verdict: WAIT (memory: compressed 5.0 GB, pressure normal)"
  health 1.00 9 1
  check "compressed memory above half of RAM: exit 2" is "$?" 2
  check "  verdict STOP" is "$(cat "$T/out")" "verdict: STOP (memory: compressed 9.0 GB, pressure normal)"
  health 1.00 1 4
  check "the kernel's pressure level is critical: exit 2" is "$?" 2
  check "  verdict STOP" is "$(cat "$T/out")" "verdict: STOP (memory: compressed 1.0 GB, pressure critical)"
  health 1.00 1 1 99999999
  check "free disk space below the LOW-DISK line, and nothing else: exit 4" is "$?" 4
  check "  verdict LOW-DISK: waiting does not free disk space" has "$T/out" \
    "^verdict: LOW-DISK (disk: [0-9]* GB free; waiting does not free it: satellites cleanup)$"
  health 9.00 1 1 99999999
  check "a busy Mac that is also low on disk space: WAIT (exit 1), not LOW-DISK" is "$?" 1
  check "  with both reasons" has "$T/out" "^verdict: WAIT (load 9.00; disk: [0-9]* GB free"
  health 1.00 1 1 99999999 99999999
  check "free disk space below the STOP line: exit 2" is "$?" 2
  check "  verdict STOP" has "$T/out" "^verdict: STOP (disk: [0-9]* GB free)$"
  readings hw.ncpu=8 "hw.memsize=$((16 * gb))" "vm.loadavg={ 1.00 1.00 1.00 }" vm.compressor_bytes_used= \
    kern.memorystatus_vm_pressure_level=1 "$(swap 0)"
  HEALTH_LOW_FREE_GB=0 HEALTH_STOP_FREE_GB=0 "$S/health-check" -q >"$T/out" 2>&1
  check "a reading that cannot be read: exit 3" is "$?" 3
  check "  verdict UNKNOWN, with the reading" is "$(cat "$T/out")" "verdict: UNKNOWN (could not read: compressed-memory)"
  # The kernel's pressure level is a required reading too: without it, "critical" could not be seen.
  local level
  for level in "" 7; do
    readings hw.ncpu=8 "hw.memsize=$((16 * gb))" "vm.loadavg={ 1.00 1.00 1.00 }" "vm.compressor_bytes_used=$gb" \
      "kern.memorystatus_vm_pressure_level=$level" "$(swap 0)"
    HEALTH_LOW_FREE_GB=0 HEALTH_STOP_FREE_GB=0 "$S/health-check" -q >"$T/out" 2>&1
    check "a pressure level that ${level:+is not one that the kernel gives (}${level:-cannot be read}${level:+)}, on a Mac that is quiet otherwise: exit 3, not 0" is "$?" 3
    check "  verdict UNKNOWN, with the reading" is "$(cat "$T/out")" "verdict: UNKNOWN (could not read: pressure-level)"
  done
  HEALTH_STOP_LOAD=high "$S/health-check" -q >"$T/out" 2>&1
  check "a bad HEALTH_* setting exits 64" is "$?" 64
  check "  and gives no verdict" hasnt "$T/out" "^verdict: "
}

# One number for the free space of one disk: `satellites cleanup` cuts it to whole GB, as df
# does for `satellites health`.
test_free_space_number() {
  new_env free_space_number
  python3 - "$S/dev-cleanup" >"$T/out" 2>&1 <<'EOF'
import importlib.machinery, importlib.util, sys
path = sys.argv[1]
sys.argv = [path]
loader = importlib.machinery.SourceFileLoader("dev_cleanup", path)
mod = importlib.util.module_from_spec(importlib.util.spec_from_loader("dev_cleanup", loader))
loader.exec_module(mod)
class Disk:  # 311.7 GB free
    f_frsize, f_bavail = 4096, int(311.7 * 1073741824 / 4096)
mod.os.statvfs = lambda _path: Disk()
sys.exit(mod.main(["--only", "worktrees"]))
EOF
  check "with 311.7 GB free, the cleanup report says 311 GB, as df does (not 312)" has "$T/out" "nothing is deleted; 311 GB free$"
  # Both commands on the real disk. Its free space can pass a whole GB between the two: look again then.
  local n=0 c="" h=""
  while [ "$n" -lt 3 ]; do
    c=$("$S/dev-cleanup" --only worktrees 2>&1 | sed -n 's/.*; \([0-9]*\) GB free$/\1/p')
    h=$("$S/health-check" 2>&1 | sed -n 's/^== disk: \([0-9]*\) GB free of .*/\1/p')
    [ -z "$c" ] || [ "$c" != "$h" ] || break
    n=$((n + 1))
  done
  check "satellites cleanup and satellites health give the same free space for the disk" is "cleanup: $c GB" "cleanup: $h GB"
  check "  and it is a number" [ -n "$c" ]
}

test_health_and_logger() {
  new_env health
  # A build is every xcodebuild of this user: with or without an action word (the default action
  # is build), also from a folder with a space in its name. A call that only asks for
  # information is not a build.
  mkdir -p "$T/Xcode Beta/bin"
  ln -s /bin/sleep "$T/Xcode Beta/bin/xcodebuild"
  "$T/Xcode Beta/bin/xcodebuild" 30 &
  local build=$! info
  (exec -a xcodebuild sh -c 'sleep 30; :' -scheme MyApp -showBuildSettings) &
  info=$!
  sleep 1
  "$S/health-check" >"$T/out" 2>&1
  check "an xcodebuild without an action word, in a folder with a space in its name, is listed as a build" has "$T/out" "^$build .*Xcode Beta/bin/xcodebuild 30"
  check "  and counted" has "$T/out" "^== builds and test runs: [1-9]"
  check "an xcodebuild that only asks for information is not a build" hasnt "$T/out" "^$info "
  kill "$build" "$info" 2>/dev/null
  wait "$build" "$info" 2>/dev/null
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
def sections(path):
    """The section names of a page, as a link names them: small letters, no punctuation, "-" for a space."""
    found, code = set(), False
    for line in open(path, encoding="utf-8"):
        code ^= line.startswith("```")
        m = None if code else re.match(r"#{1,6}\s+(.*)", line)
        if m:
            title = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", m.group(1).strip())
            found.add(re.sub(r"[^\w\- ]", "", title.lower()).replace(" ", "-"))
    return found
for f in files:
    if f.startswith("tests/") or not os.path.isfile(f):
        continue
    for target in re.findall(r"\]\(([^)\s]+)\)", open(f, encoding="utf-8").read()):
        if re.match(r"^(https?:|mailto:)", target):
            continue
        name, _, section = target.partition("#")
        path = os.path.normpath(os.path.join(os.path.dirname(f), name)) if name else f
        if not os.path.exists(path):
            print(f"{f}: broken link {target}")
        elif section and path.endswith(".md") and section not in sections(path):
            print(f"{f}: the link {target} names a section that {path} does not have")
EOF
  check "every local link in the pages resolves, to a file and to a section of it" is "$(wc -l <"$out" | tr -d ' ')" 0
  [ -s "$out" ] && sed 's/^/   /' "$out"
}

# The Homebrew formula installs the pages in its documentation folder. Every local link in an
# installed page must lead to something that is installed there too; and the formula's own test
# must hold for this checkout.
test_formula() {
  current=formula
  local out=$TMP_ROOT/formula.txt
  mkdir -p "$TMP_ROOT"
  (cd "$REPO" && python3 - <<'EOF') >"$out"
import os, re, subprocess
rb = open("packaging/homebrew/Formula/satellites.rb", encoding="utf-8").read()
names = lambda text: re.findall(r'"([^"]+)"', text)
libexec = {n for m in re.finditer(r'^\s*libexec\.install\s+((?:"[^"]+",?\s*)+)', rb, re.M) for n in names(m.group(1))}
tops = {n for m in re.finditer(r'^\s*doc\.install\s+((?:"[^"]+",?\s*)+)', rb, re.M) for n in names(m.group(1))}
# (doc/"a/b").install "a/b/file" puts the file in a/b; doc.install_symlink libexec/"x" links x to the installed x.
tops |= {f"{folder}/{os.path.basename(src)}" for folder, src in re.findall(r'\(doc/"([^"]+)"\)\.install\s+"([^"]+)"', rb)}
tops |= {n for n in re.findall(r'doc\.install_symlink\s+libexec/"([^"]+)"', rb) if n in libexec}
def installed(path):
    return any(path == t or path.startswith(t + "/") for t in tops) and os.path.exists(path)
for t in sorted(tops):
    if not os.path.exists(t):
        print(f"the formula installs {t}, which is not in the repository")
files = subprocess.run(["git", "ls-files", "-co", "--exclude-standard", "*.md"], capture_output=True, text=True).stdout.split()
for f in files:
    if not installed(f):
        continue
    text = open(f, encoding="utf-8").read()
    for target in re.findall(r"\]\(([^)\s]+)\)", text) + re.findall(r'(?:src|href)="([^"]+)"', text):
        if re.match(r"^(https?:|mailto:|#)", target):
            continue
        path = os.path.normpath(os.path.join(os.path.dirname(f), target.split("#")[0]))
        if not installed(path):
            print(f"{f}: the link {target} has no destination in the installed pages")
version = open("VERSION", encoding="utf-8").read().strip()
for want, args in re.findall(r'assert_match "([^"]+)", shell_output\("#\{bin\}/satellites ([^"]+)"\)', rb):
    want = want.replace("#{version}", version)
    got = subprocess.run(["bin/satellites", *args.split()], capture_output=True, text=True).stdout
    if want not in got:
        print(f"the formula's test expects 'satellites {args}' to print '{want}', and it does not")
EOF
  check "every local link in a page that the Homebrew formula installs has a destination there, and the formula's test holds" \
    is "$(wc -l <"$out" | tr -d ' ')" 0
  [ -s "$out" ] && sed 's/^/   /' "$out"
}

# The workflows: a job that runs tests/run.sh fetches the whole history (the privacy scan reads it,
# and a shallow checkout is a skipped test), every job tests the default ref (for a pull request:
# the merged result), and a release is checked on the same runners as every push.
test_workflows() {
  current=workflows
  local W=$REPO/.github/workflows f
  for f in ci.yml release.yml; do
    check "$f fetches the whole history for the tests" has "$W/$f" "^ *fetch-depth: 0$"
  done
  for f in ci.yml install.yml release.yml; do
    check "$f checks out the default ref, not a commit that it picks itself" hasnt "$W/$f" "^ *ref:"
  done
  check "a release is checked on the same runners as every push" is "$(sed -n 's/^ *os: *//p' "$W/release.yml")" "$(sed -n 's/^ *os: *//p' "$W/ci.yml")"
  # The pages say that the install check runs on every change, and name the two runners of CI.
  check "the install check runs for every pull request, whatever files it changes" hasnt "$W/install.yml" "^ *paths"
  check "  the trigger is there" has "$W/install.yml" "^  pull_request:$"
  check "  and for every push to main" is "$(awk '/^  push:$/ { on = 1; next } on { print; exit }' "$W/install.yml")" "    branches: [main]"
  check "  its job that installs from the clone runs for every event" is \
    "$(awk '/^  clone:$/ { on = 1; next } on && /^  [a-z]/ { exit } on && /^    if:/' "$W/install.yml")" ""
  # On the real Mac the install check also installs the automatic cleanup: in watch mode only, and undone.
  check "install.yml installs the automatic cleanup from the clone" has "$W/install.yml" "^ *satellites setup --auto-cleanup$"
  check "  it checks that the LaunchAgent is loaded in watch mode" has "$W/install.yml" "agent auto-cleanup: installed, loaded, watch mode"
  check "  it never switches it to act mode, and runs no round with --apply" hasnt "$W/install.yml" \
    "apply-auto-cleanup\|auto-cleanup --apply"
  check "  undo checks that it is gone, like the other LaunchAgents" has "$W/install.yml" \
    "^ *for agent in memguard load-logger auto-cleanup; do$"
  check "CI runs on the two runners that the pages name" is "$(sed -n 's/^ *os: *//p' "$W/ci.yml")" "[macos-15, macos-latest]"
  check "  the known limits name both" has "$REPO/docs/15-known-limits.md" 'macos-15' &&
    check "  (the second one)" has "$REPO/docs/15-known-limits.md" 'macos-latest'
  check "  no page calls a runner GitHub's newest" [ -z "$(grep -li "newest macOS runner" "$REPO"/*.md "$REPO"/docs/*.md)" ]
  # The release notes are the newest section of the CHANGELOG, copied to another page: a link
  # that is relative to this repository leads nowhere there.
  check "the release notes hold no relative link" is \
    "$(awk -v v="$(cat "$REPO/VERSION")" '$0 ~ "^## \\[" v "\\]" { on = 1; next } on && /^## \[/ { exit } on' "$REPO/CHANGELOG.md" |
      grep -o '\]([^)]*)' | grep -cv '^\](https://')" 0
  check "  they do link to the pages" [ "$(awk -v v="$(cat "$REPO/VERSION")" '$0 ~ "^## \\[" v "\\]" { on = 1; next } on && /^## \[/ { exit } on' "$REPO/CHANGELOG.md" |
    grep -c 'https://github.com/[A-Za-z0-9-]*/satellites/blob/main/docs/')" -ge 2 ]

  # The install check runs `satellites health`, whose exit code is its verdict: 0 to 4. Each
  # step that runs it must pass for those five, and fail for every other code (a bad setting, a
  # broken install). The steps run here as the workflow gives them, with a stand-in for
  # `satellites`, in GitHub's two ways to run a step: bash -e, and bash -e -o pipefail.
  new_env workflows_health
  local n code pipefail
  mkdir -p "$T/bin"
  printf '#!/bin/sh\necho "satellites $*" >>"$STUB_STATE/calls"\n[ "$1" != health ] || exit "$STUB_HEALTH_CODE"\n' >"$T/bin/satellites"
  chmod +x "$T/bin/satellites"
  python3 - "$W/install.yml" "$T" >"$T/count" <<'EOF'
import re, sys, textwrap
lines, found = open(sys.argv[1], encoding="utf-8").read().split("\n"), 0
for i, line in enumerate(lines):
    m = re.match(r"^(\s*)run: \|\s*$", line)
    if not m:
        continue
    body = []
    for nxt in lines[i + 1:]:
        if nxt.strip() and len(nxt) - len(nxt.lstrip()) <= len(m.group(1)):
            break
        body.append(nxt)
    if any(re.search(r"\bsatellites health\b", b) for b in body):
        found += 1
        with open(f"{sys.argv[2]}/step-{found}.sh", "w", encoding="utf-8") as f:
            f.write(textwrap.dedent("\n".join(body)) + "\n")
print(found)
EOF
  check "install.yml runs satellites health in two steps (after the Homebrew install, and from the clone)" is "$(cat "$T/count")" 2
  for n in 1 2; do
    for pipefail in "" "-o pipefail"; do
      for code in 0 1 2 3 4; do
        : >"$STUB_STATE/calls"
        # shellcheck disable=SC2086 # no option, or the two words of one
        STUB_HEALTH_CODE=$code PATH="$T/bin:$BASE_PATH" bash -e $pipefail "$T/step-$n.sh" >"$T/out" 2>&1
        check "health step $n (bash -e $pipefail): the verdict code $code passes the step" is "$?" 0
        check "  and the step goes on to the cleanup report" has "$STUB_STATE/calls" "^satellites cleanup$"
      done
      for code in 5 64 70 127; do
        # shellcheck disable=SC2086 # no option, or the two words of one
        STUB_HEALTH_CODE=$code PATH="$T/bin:$BASE_PATH" bash -e $pipefail "$T/step-$n.sh" >"$T/out" 2>&1
        check "health step $n (bash -e $pipefail): exit code $code is not a verdict, and fails the step" [ "$?" -ne 0 ]
      done
    done
  done
}

# SETUP.md is the page that an agent follows to the letter, so its commands run here as the
# page gives them: against the stubs, in stock zsh, with `satellites` in PATH.
test_setup_md() {
  new_env setup_md
  local line t udid
  step() { # heading n -> the n-th sh block below the heading that starts with these words
    awk -v h="## $1" -v n="$2" 'index($0, "## ") == 1 { on = index($0, h) == 1 }
      on && $0 == "```sh" { k++; take = k == n; next }
      $0 == "```" { take = 0 }
      take' "$REPO/SETUP.md"
  }
  page() { # [NAME=value...] -> runs the commands on stdin; launchctl and tmutil stay stubs
    env -i HOME="$HOME" PATH="$REPO/bin:$PATH" STUB_STATE="$STUB_STATE" SHELL=/bin/zsh SATELLITES_LAUNCHCTL="$SATELLITES_LAUNCHCTL" \
      SATELLITES_TMUTIL="$SATELLITES_TMUTIL" "$@" /bin/zsh -f -c "$(cat)"
  }
  # Step 1: the tool check must not fail when only optional tools are missing (the page tells
  # the agent to stop on a failed command).
  line=$(step "Step 1" 1 | grep -F 'git brew satellites simslim')
  check "step 1 has one tool check line" is "$(printf '%s\n' "$line" | grep -c .)" 1
  mkdir -p "$T/bin"
  ln -s /usr/bin/true "$T/bin/git"
  env -i HOME="$HOME" PATH="$T/bin:/usr/bin:/bin" /bin/zsh -f -c "$line" >"$T/out" 2>&1
  check "  with only git there, it passes (exit 0) in stock zsh" is "$?" 0
  check "  it prints git's path" has "$T/out" "^$T/bin/git$"
  for t in brew satellites simslim; do
    check "  it says that $t is not found" has "$T/out" "^$t: not found$"
  done
  mksim "$PROT" "My iPhone"
  mksim "$OTHER" "Other iPhone"
  # Xcode is a stand-in here, like simctl: the block must pass with it, and fail without it.
  mkdir -p "$T/xcode" "$T/no-runtime"
  printf '#!/bin/sh\necho /Applications/Xcode.app/Contents/Developer\n' >"$T/xcode/xcode-select"
  printf '#!/bin/sh\n[ -z "$STUB_NO_XCODE" ] || { echo "xcodebuild: the full Xcode is not selected" >&2; exit 1; }\necho "Xcode 16.0"\n' >"$T/xcode/xcodebuild"
  printf '#!/bin/sh\ncase "$*" in "simctl list runtimes"*) echo "== Runtimes =="; exit 0 ;; esac\nexec "%s/xcrun" "$@"\n' "$STUBS" >"$T/no-runtime/xcrun"
  chmod +x "$T/xcode"/* "$T/no-runtime/xcrun"
  step "Step 1" 1 | PATH="$T/xcode:$PATH" page >"$T/out" 2>&1
  check "step 1: the whole block ends without a failure (exit 0)" is "$?" 0
  check "  it lists the simulators" has "$T/out" "My iPhone ($PROT)"
  check "  and says that locks work" has "$T/out" "^locks: ok$"
  # The page tells the agent to stop on a failed command: the block must fail when Xcode, simctl
  # or an iOS runtime is missing, even though its last lines only print.
  step "Step 1" 1 | PATH="$T/xcode:$PATH" page STUB_NO_XCODE=1 >"$T/out" 2>&1
  check "step 1: without a full Xcode the block fails" [ "$?" -ne 0 ]
  check "  it shows the error of xcodebuild" has "$T/out" "the full Xcode is not selected"
  check "  and says that the Mac is not ready" has "$T/out" "^not ready: "
  check "  it still prints the rest: the shell" has "$T/out" "^/bin/zsh$"
  step "Step 1" 1 | PATH="$T/xcode:$PATH" page STUB_LIST_FAIL=1 >"$T/out" 2>&1
  check "step 1: with a simctl that fails the block fails" [ "$?" -ne 0 ]
  step "Step 1" 1 | PATH="$T/no-runtime:$T/xcode:$PATH" page >"$T/out" 2>&1
  check "step 1: without an iOS simulator runtime the block fails" [ "$?" -ne 0 ]
  check "  it says which" has "$T/out" "^no iOS simulator runtime$"
  check "the page tells the person to run the Xcode commands that need an administrator with sudo" is \
    "$(grep -c '^- `sudo xcode-select -s \|^- `sudo xcodebuild -license accept`\|^- `sudo xcodebuild -runFirstLaunch`' "$REPO/SETUP.md")" 3
  # Step 4: the dry run, with two UDIDs in the place of the page's <UDID>,<UDID>.
  step "Step 4" 1 | sed "s/<UDID>,<UDID>/$PROT,$OTHER/" | page >"$T/out" 2>&1
  check "step 4: the dry run of setup exits 0" is "$?" 0
  check "  it would protect both simulators" has "$T/out" "^would   protect $PROT,$OTHER in "
  check "  and it changes nothing" [ ! -e "$HOME/.config/satellites" ]
  # Step 7: one job creates the simulator, measures it, slims it, measures again, and deletes it.
  step "Step 7" 1 | page >"$T/out" 2>&1
  check "step 7: the measuring job exits 0" is "$?" 0
  udid=$(sed -n 's/.*created job-sim-setup-measure-[0-9a-f]* (\([0-9A-F-]*\)).*/\1/p' "$T/out")
  check "  simslim measured the job's simulator, slimmed it, and measured it again" is \
    "$(grep '^simslim ' "$STUB_STATE/calls" | tr '\n' ';')" "simslim measure $udid;simslim on $udid;simslim measure $udid;"
  check "  job-sim deleted that simulator at the end" has "$STUB_STATE/calls" "simctl delete $udid"
  check "  and no other one" is "$(count "$STUB_STATE/calls" "simctl delete")" 1
  # Step 8: the exit code of `satellites health` is its verdict; the cleanup report follows.
  readings hw.ncpu=8 "hw.memsize=$((16 * 1073741824))" "vm.loadavg={ 9.00 1.00 1.00 }" vm.compressor_bytes_used=0 \
    kern.memorystatus_vm_pressure_level=1 "vm.swapusage=total = 1024.00M  used = 0.00M  free = 1024.00M  (encrypted)"
  step "Step 8" 1 | page SATELLITES_SYSCTL="$SATELLITES_SYSCTL" >"$T/out" 2>&1
  check "step 8: the block ends with the exit code of the cleanup report (0), also after a WAIT verdict" is "$?" 0
  check "  the verdict line is there to show" has "$T/out" "^verdict: WAIT (load 9.00"
  check "  and so is the cleanup report" has "$T/out" "^satellites cleanup: done; nothing was deleted"
  echo "satellites health" | page SATELLITES_SYSCTL="$SATELLITES_SYSCTL" >"$T/out" 2>&1
  check "  WAIT is exit 1, as the page says" is "$?" 1
  # Any other exit code of health is a failed command (rule 7 of the page). A block that reads
  # that exit code must then fail, and must not go on to the cleanup report.
  # shellcheck disable=SC2016 # the text "$?" in the page's block, not a variable of this script
  if step "Step 8" 1 | grep -qF '$?'; then
    step "Step 8" 1 | page SATELLITES_SYSCTL="$SATELLITES_SYSCTL" HEALTH_STOP_LOAD=high >"$T/out" 2>&1
    check "step 8: a health command that fails (exit 64, a bad setting) fails the block" [ "$?" -ne 0 ]
    check "  and the block does not go on to the cleanup report" hasnt "$T/out" "^satellites cleanup: "
  fi
  for t in "0 \`OK\`" "1 \`WAIT\`" "2 \`STOP\`" "3 \`UNKNOWN\`" "4 \`LOW-DISK\`"; do
    check "  the page gives the verdict of exit code $t" has "$REPO/SETUP.md" "$t"
  done
}

# The privacy scan of every tracked file (what a release ships, tests included)
# and of the whole history that a push publishes (git log -p HEAD): every commit
# message and every changed line. It runs in the current folder, a git checkout,
# and prints one line per finding: where it is and which rule it broke, never
# the text. A git call that fails is a finding too, never a clean scan. In a
# shallow checkout it prints a line that starts with "shallow:": the history
# scan is not complete there.
# The identities of the commits (author, committer, and the lines of a message
# that name a person with an address: Signed-off-by, Co-authored-by and the
# like) are scanned only with SATELLITES_MAINTAINER_CHECK=1. That check is for
# the maintainer's own commits, before a push: a contributor's own name and
# email address, or the merge commit of a hosting service, must not fail the
# tests. With it, an identity must be the owner's GitHub noreply address (or
# GitHub's own committer identity), or it is scanned like every other line.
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
class GitFailed(Exception):
    pass
def git(*args):
    r = subprocess.run(["git", *args], capture_output=True, text=True, errors="replace")
    if r.returncode != 0:
        raise GitFailed()
    return r.stdout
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
MAINTAINER = os.environ.get("SATELLITES_MAINTAINER_CHECK", "") == "1"
# A line of a commit message that names a person with an address.
TRAILER = re.compile(r"^\s+[A-Za-z][A-Za-z-]*-by:\s.*<[^<>]*>\s*$")
def scan(path, line, where, identity=False):
    if identity and (not MAINTAINER or (IDENTITY is not None and IDENTITY.match(line))):
        return
    for rule, rx, ok in RULES:
        if any(not ok(m.group(0), path) for m in rx.finditer(line)):
            print(f"{where}: {rule}")
    joined = SPLIT.sub("", line)
    if any(rx.search(line) for rx in PRIVATE):
        print(f"{where}: private word")
    elif any(rx.search(joined) for rx in PRIVATE):
        print(f"{where}: private word (split)")
try:
    files = git("ls-files", "-z")
except GitFailed:
    files = ""
    print("git ls-files failed: the tracked files were not scanned")
for f in filter(None, files.split("\0")):
    try:
        text = open(f, encoding="utf-8", errors="replace").read()
    except (OSError, IsADirectoryError):
        continue
    for n, line in enumerate(text.splitlines(), 1):
        scan(f, line, f"{f}:{n}")
log = ""
if subprocess.run(["git", "rev-parse", "-q", "--verify", "HEAD"], capture_output=True).returncode == 0:
    try:  # a checkout without a commit has no history to scan
        log = git("log", "-p", "--format=fuller", "HEAD")
        if git("rev-parse", "--is-shallow-repository").strip() == "true":
            print("shallow: this checkout holds only a part of the history, so the history scan is not complete")
    except GitFailed:
        print("git log failed: the history was not scanned")
# Each commit: its header (to the first empty line), its message, then its changes.
commit, path, part = "?", "(commit header)", "changes"
for n, line in enumerate(log.splitlines(), 1):
    if line.startswith("commit "):
        commit, path, part = line.split()[1][:10], "(commit header)", "header"
    elif part == "header" and not line:
        part = "message"
    elif line.startswith("diff --git "):
        part = "changes"
    elif line.startswith("+++ b/") or line.startswith("--- a/"):
        path = line[6:]
    identity = (part == "header" and line.startswith(("Author:", "Commit:"))) or \
        (part == "message" and TRAILER.match(line) is not None)
    # A changed line starts with the mark of the diff (+, - or a space), which is no part of the file:
    # scanned without it, the line is scanned as the file holds it.
    text = line[1:] if part == "changes" and line[:1] in ("+", "-", " ") else line
    scan(path, text, f"git log -p HEAD line {n} (commit {commit}, {path})", identity)
EOF
}

test_privacy_scan() {
  current=privacy_scan
  local out=$TMP_ROOT/privacy.txt
  mkdir -p "$TMP_ROOT"
  if ! git -C "$REPO" rev-parse --git-dir >/dev/null 2>&1; then
    skip "this folder is not a git checkout: the privacy scan of the tracked files and of the history cannot run"
    return
  fi
  (cd "$REPO" && SATELLITES_PRIVATE_WORDS=$PRIVATE_WORDS SATELLITES_MAINTAINER_CHECK=$MAINTAINER_CHECK privacy_scanner) >"$out"
  if grep -q '^shallow: ' "$out"; then
    skip "this checkout is shallow: the scan saw only a part of the history (fetch all of it; in a workflow: fetch-depth: 0)"
    grep -v '^shallow: ' "$out" >"$out.rest"
    mv "$out.rest" "$out"
  fi
  check "no home paths, email addresses, UDIDs, host names, IP addresses, stray account names (or private words) in tracked files or history" \
    is "$(wc -l <"$out" | tr -d ' ')" 0
  [ -s "$out" ] && sed 's/^/   /' "$out"
  [ -n "$PRIVATE_WORDS" ] || echo "note: SATELLITES_PRIVATE_WORDS is not set; the private-word rule was skipped"
  [ "$MAINTAINER_CHECK" = 1 ] || echo "note: SATELLITES_MAINTAINER_CHECK is not 1; the identities of the commits were not checked"
}

# The history scan, on a fixture repository with commits of a contributor and the merge commit
# that a hosting service makes for a pull request. (Every git call names the fixture folder, and
# never looks for a repository above the test's folder.)
test_privacy_history() {
  new_env privacy_history
  local R=$T/repo domain=contributor.invalid mail first
  mail="dev@${domain}" # put together here: this file must hold no address that the scan would find
  fgit() { GIT_CEILING_DIRECTORIES=$T GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null git -C "$R" "$@"; }
  as_contributor() { fgit -c user.name="A Contributor" -c user.email="$mail" -c commit.gpgsign=false "$@"; }
  mkdir -p "$R"
  fgit init -q >/dev/null 2>&1
  if [ ! -d "$R/.git" ]; then
    skip "git cannot make a repository here: the history scan was not tested"
    return
  fi
  printf 'line one\n' >"$R/a.txt"
  fgit add a.txt
  as_contributor commit -q -m "first change"
  first=$(fgit symbolic-ref --short HEAD)
  fgit checkout -q -b topic
  printf 'line two\n' >>"$R/a.txt"
  fgit add a.txt
  as_contributor commit -q -m "second change" -m "Signed-off-by: A Contributor <$mail>"
  fgit checkout -q "$first"
  GIT_COMMITTER_NAME="A Hosting Service" GIT_COMMITTER_EMAIL="merge@${domain}" GIT_AUTHOR_NAME="A Maintainer" \
    GIT_AUTHOR_EMAIL="lead@${domain}" fgit -c commit.gpgsign=false merge -q --no-ff -m "Merge topic" topic
  check "the fixture history ends in a merge commit" is "$(fgit rev-list --count --min-parents=2 -1 HEAD)" 1
  (cd "$R" && privacy_scanner) >"$T/out" 2>&1
  check "a contributor's own email address, and a merge commit of a hosting service, pass the scan" is "$(cat "$T/out")" ""
  (cd "$R" && SATELLITES_MAINTAINER_CHECK=1 privacy_scanner) >"$T/out" 2>&1
  check "with SATELLITES_MAINTAINER_CHECK=1 the identities are scanned: an email address is a finding" has "$T/out" "(commit header)): email address$"
  check "  for the author and the committer of every commit, and the sign-off line" is "$(count "$T/out" "email address")" 7
  check "  the address itself is never printed" hasnt "$T/out" "$domain"
  # The mark of the diff in front of a changed line is no part of the file: a Python decorator at
  # the start of a line is no email address, in the history as in the file.
  printf 'import contextlib\n\n\n%s.contextmanager\ndef held():\n    yield\n' "@contextlib" >"$R/c.py"
  fgit add c.py
  as_contributor commit -q -m "a decorator"
  (cd "$R" && privacy_scanner) >"$T/out" 2>&1
  check "a decorator at the start of a changed line is no email address" is "$(cat "$T/out")" ""
  # The text of a change and of a commit message is scanned for everyone.
  printf 'ask %s\n' "$mail" >"$R/b.txt"
  fgit add b.txt
  as_contributor commit -q -m "third change, see $mail"
  (cd "$R" && privacy_scanner) >"$T/out" 2>&1
  check "an email address in a tracked file is a finding without that switch" has "$T/out" "^b.txt:1: email address$"
  check "  in the text of a change too" has "$T/out" "b.txt): email address$"
  check "  and in a commit message" has "$T/out" "(commit header)): email address$"
  # A git that fails, or a checkout with a part of the history, must not look like a clean scan.
  mkdir -p "$T/nogit"
  printf '#!/bin/sh\nexit 1\n' >"$T/nogit/git"
  chmod +x "$T/nogit/git"
  (cd "$R" && PATH="$T/nogit:$PATH" privacy_scanner) >"$T/out" 2>&1
  check "a git that fails is a finding, not a clean scan" has "$T/out" "^git ls-files failed"
  fgit rev-parse HEAD >"$R/.git/shallow"
  (cd "$R" && privacy_scanner) >"$T/out" 2>&1
  check "a shallow checkout is reported: its history scan is not complete" has "$T/out" "^shallow: "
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

# The runner itself: a name that is not a test must fail the run, not pass with "0 failed".
test_runner() {
  new_env runner
  bash "$REPO/tests/run.sh" no_such_test >"$T/out" 2>&1
  check "an unknown test name fails with exit 64" is "$?" 64
  check "  it names the test" has "$T/out" "there is no test 'no_such_test'"
  check "  and runs nothing" hasnt "$T/out" "^== "
  bash "$REPO/tests/run.sh" dispatcher no_such_test >"$T/out" 2>&1
  check "an unknown name among known ones stops the whole run (exit 64)" is "$?" 64
  check "  before any test runs" hasnt "$T/out" "^== "
  bash "$REPO/tests/run.sh" --help >"$T/out" 2>"$T/err"
  check "--help exits 0" is "$?" 0
  check "  it prints the usage and the names of the tests, and runs none" grep -q "^  runner$" "$T/out"
  check "  nothing is on stderr" [ ! -s "$T/err" ]
}

# ---------------------------------------------------------------- run

all="protected_config_variants config_parsing config_paths config_keys config_example_lines simslim_guard job_sim job_sim_delete_checks
  job_sim_delete_recheck job_sim_says_what_happened job_sim_reap space_in_path job_sim_protection gate heavy_slot_and_build_lock heavy_slot_status
  heavy_slot_room heavy_slot_disk build_lock_unavailable limits_by_ram capped_run capped_run_unreadable_registry nohup_keeps_jobs end_groups group_registry registration_required test_change_group memguard memguard_apply
  memguard_recheck memguard_groups test_change_args test_change_runs test_change_protection protection_after_build_slot test_change_slot_wait fast_test_plan dev_cleanup
  dev_cleanup_results dev_cleanup_simulators dev_cleanup_json dev_cleanup_delete dev_cleanup_ownership dev_cleanup_opt_in
  dev_cleanup_package_checkouts dev_cleanup_runs_no_repo_command cleanup_packages_and_logs cleanup_traces cleanup_protected_sims homebrew_paths
  in_use_identity cleanup_changed_dates
  auto_cleanup_watch auto_cleanup_act auto_cleanup_scope auto_cleanup_recheck auto_cleanup_crash auto_cleanup_gate
  auto_cleanup_grace auto_cleanup_watch_gate
  setup_and_undo setup_folders setup_safety setup_undo_checks setup_options setup_protect_existing setup_protect_unavailable
  setup_modes setup_auto_cleanup setup_shells log_rotation version_agrees dispatcher health_verdicts free_space_number health_and_logger help doc_links
  formula workflows
  setup_md privacy_scan privacy_words privacy_history runner"
case ${1:-} in
  -h | --help)
    sed -n '3,29p' "$0" | sed 's/^# \{0,1\}//'
    printf '\nThe tests:\n'
    # shellcheck disable=SC2086 # the list is split on purpose
    printf '  %s\n' $all
    exit 0 ;;
esac
# shellcheck disable=SC2086 # the list is split on purpose
[ $# -gt 0 ] || set -- $all
# A name that is not a test stops the run before any test runs (exit 64).
for t in "$@"; do
  # shellcheck disable=SC2086 # the list is split on purpose
  case " $(echo $all) " in
    *" $t "*) ;;
    *) echo "tests/run.sh: there is no test '$t'. The tests are: $(echo $all)" >&2; exit 64 ;;
  esac
  declare -F "test_$t" >/dev/null || { echo "tests/run.sh: the test '$t' is in the list, but test_$t is not defined" >&2; exit 70; }
done
mkdir -p "$TMP_ROOT"
for t in "$@"; do
  echo "== $t"
  "test_$t"
done
cd "$REPO" || exit 1
[ -n "${KEEP_TMP:-}" ] || rm -rf "$TMP_ROOT"
echo "tests: $pass passed, $failed failed"
[ "$failed" -eq 0 ]
