#!/bin/bash
# shellcheck disable=SC2317,SC2329 # test functions are called by name ("test_$t")
# tests/run.sh: the tests of the Satellites scripts.
#
# Every test gets a fake HOME and stub state under tests/.tmp. Stubs stand in
# for xcrun/simctl, simslim, launchctl, tmutil and the real xcodebuild (and,
# where a test gives the readings, for sysctl), and for the other tools that
# hidden-space reads: symbolscache, lsof, ps and df (one test of it reads
# the real lsof and ps). The only real processes are harmless ones that the
# tests start themselves (sleep, small Python programs) and the read-only
# tools ps, lsof and sysctl.
# The stopping and deleting paths run for real, but only on what the tests
# made: processes that the tests started and registered in the fake HOME, and
# folders and stub simulators under tests/.tmp. git commits only in fixture
# repositories that the tests make there. Nothing here touches real
# simulators, LaunchAgents or files outside tests/.tmp. Run it under a time
# limit: timeout 900 tests/run.sh. With CI=true, a skipped test is a failure.
# Run one at a time: the in-use checks look at every process on the Mac. (The
# UDIDs of the fixture simulators differ from run to run, so a second run does
# not make the first one refuse deletes; it still makes both slower.)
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
# The UDIDs of the fixture simulators are made up, and hold the process id of this run: two runs on one Mac
# never share one. (An in-use check reads the arguments of every process, also those of another run.)
fixture_udid() { printf '%s-0000-4000-8000-%012X\n' "$1$1$1$1$1$1$1$1" "$(($$ * 100 + $2))"; } # letter number
PROT=$(fixture_udid A 1)
OTHER=$(fixture_udid B 2)
JOB=$(fixture_udid C 3)
LEAK=$(fixture_udid D 4)
NOREC=$(fixture_udid E 5)
BUSY=$(fixture_udid F 6)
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
  # XDG_CONFIG_HOME goes too: git reads your own ignore and attributes files there, and no fixture may depend on them.
  for v in $(env | sed -n 's/^\([A-Z][A-Z0-9_]*\)=.*/\1/p'); do
    case $v in
      PROTECTED_SIMS | JOB_SIM_* | SATELLITES_* | HEAVY_* | BUILD_LOCK* | TEST_WORKERS_MAX | XCODEBUILD_REAL | \
        MEMGUARD_* | CLEANUP_* | AUTO_CLEANUP_* | DERIVED_DATA_ROOT | TEST_CHANGE_* | SIMSLIM_* | HEALTH_* | LOAD_LOG_* | STUB_* | \
        HIDDEN_SPACE_* | ACTIVE_WORK_* | ZDOTDIR | XDG_CONFIG_HOME) unset "$v" ;;
    esac
  done
  export HOME=$T/home STUB_STATE=$T/state PATH="$STUBS:$BASE_PATH" SHELL=/bin/zsh
  export SATELLITES_LAUNCHCTL=$STUBS/launchctl SATELLITES_TMUTIL=$STUBS/tmutil
  # hidden-space asks a stand-in for four of its tools (its fifth one, sysctl, is the real one until a test gives the
  # readings). The stand-in prints nothing until a test gives it a text (hs_tool). The one test that reads the real
  # lsof and ps unsets their two names. Only hidden-space reads these names: the in-use checks of the cleanups
  # always ask the real lsof and ps. The folder that stands for the one where macOS keeps its caches is the fake
  # home folder, so both are on one volume, wherever this repository is.
  export SATELLITES_SYMBOLSCACHE=$STUBS/hidden-tool SATELLITES_LSOF=$STUBS/hidden-tool SATELLITES_PS=$STUBS/hidden-tool \
    SATELLITES_DF=$STUBS/hidden-tool SATELLITES_MACOS_FOLDER=$T/home
  # The gate looks for these process names; none of them runs.
  export ACTIVE_WORK_PROCESSES="satellites-test-none-$$"
  # heavy-slot reads the real disk: a test runner low on disk space must not make every queued job wait.
  # test_heavy_slot_disk sets its own line.
  export HEAVY_MIN_FREE_GB=0
  # The tests age files with touch, which cannot make the ctime of a file old: in their Python processes the ctime of a
  # file reads as its mtime (tests/fixtures/ctime/sitecustomize.py). test_auto_cleanup_ctime runs a round without it, and
  # so does test_workflows, with the step of the install check.
  export PYTHONPATH=$REPO/tests/fixtures/ctime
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

# What hidden-space reads. Every text and number that these helpers and their tests give is made up.
hs_tool() { # status | lsof | ps | df | swap [how] -> that tool prints the text on stdin, in the way that tests/stubs/hidden-tool names
  mkdir -p "$STUB_STATE/hidden" && cat >"$STUB_STATE/hidden/$1" && echo "${2:-}" >"$STUB_STATE/hidden/$1.how"
}
hs_status() { # number unit [entries] -> what `symbolscache status` prints for a cache of that size
  printf 'Target Status\n    version:           1\n    uptime:            120 secs\n    max entries:       4096\n' &&
    printf '    used entries:      %s\n    bytes total:       %s %s\n' "${3:-640}" "$1" "$2"
}
hs_df() { # [size used free [mount-point]], in GB -> what `df -kP` prints for the disk of the home folder: 1000 GB, 700 used, 200 free
  printf 'Filesystem   1024-blocks      Used Available Capacity  Mounted on\n/dev/disk3s5   %s %s %s    78%%    %s\n' \
    "$((${1:-1000} * 1048576))" "$((${2:-700} * 1048576))" "$((${3:-200} * 1048576))" "${4:-/System/Volumes/Data}"
}
hs_ps() { # line... -> what ps prints: launchd (process 1), which every look at all processes holds, and these lines
  printf '%s\n' "    1     0 Ss   20-00:00:00 /sbin/launchd" "$@"
}
hs_proc() { # pid command uid -> the start of a process in the field output of lsof
  printf 'p%s\nc%s\nu%s\n' "$1" "$2" "$3"
}
hs_file() { # descriptor bytes file-number links path [type [volume]] -> one open file of that process, on the volume of the fake home folder
  printf 'f%s\nt%s\nD%s\ns%s\ni%s\nk%s\nn%s\n' "$1" "${6:-REG}" "${7:-$HS_DEV}" "$2" "$3" "$4" "$5"
}
hs_usual() { # -> every tool gives a usual answer: a disk of 1000 GB, a symbol cache of 1.3 GB, no deleted file, a process table with launchd, 2 GB of swap files
  HS_DEV=$(printf '0x%x' "$(stat -f %d "$HOME")") # the volume of the fake home folder, as lsof names one
  rm -rf "$STUB_STATE/hidden"
  hs_df | hs_tool df
  hs_status 1.30 GB | hs_tool status
  : | hs_tool lsof
  hs_ps | hs_tool ps
  readings "vm.swapusage=total = 2048.00M  used = 512.50M  free = 1535.50M  (encrypted)"
}
hs() { # options... -> runs hidden-space: its report in $T/out, its messages in $T/err
  "$S/hidden-space" "$@" >"$T/out" 2>"$T/err"
}
hs_within() { # seconds options... -> runs hidden-space as hs does; when it has not ended by itself after so many seconds, it is ended: exit 142
  local secs=$1 pid n=0
  shift
  "$S/hidden-space" "$@" >"$T/out" 2>"$T/err" &
  pid=$!
  while [ "$n" -lt $((secs * 10)) ] && kill -0 "$pid" 2>/dev/null; do
    sleep 0.1
    n=$((n + 1))
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill -KILL "$pid"
    wait "$pid" 2>/dev/null
    return 142
  fi
  wait "$pid"
}
hs_json() { # print | len, key... -> one value of the --json report in $T/out: a reading is named without "readings" in front
  python3 -c 'import json, sys
value = json.load(open(sys.argv[1], encoding="utf-8"))
keys = sys.argv[3:]
if keys and keys[0] not in value:
    value = value["readings"]
for key in keys:
    value = value[int(key) if isinstance(value, list) else key]
print(len(value) if sys.argv[2] == "len" else json.dumps(value))' "$T/out" "$@"
}
hs_value() { hs_json print "$@"; } # key... -> that value as JSON: null, 3, "ok"
hs_len() { hs_json len "$@"; }     # key... -> how many that list holds
hs_named() { # name pid... -> waits up to 60 s until each of these processes runs under that name
  local name=$1 n=0 pid
  shift
  for pid in "$@"; do
    while [ "$n" -lt 600 ] && [ "$(ps -o comm= -p "$pid" 2>/dev/null | sed 's#.*/##')" != "$name" ]; do
      sleep 0.1
      n=$((n + 1))
    done
  done
  [ "$n" -lt 600 ]
}
hs_ended() { # pid [seconds] -> waits up to 60 s until the process has ended: it is gone, or it only waits for its parent to take its exit code
  local n=0
  while [ "$n" -lt $((${2:-60} * 10)) ]; do
    case $(ps -o state= -p "$1" 2>/dev/null) in '' | Z*) return 0 ;; esac
    sleep 0.1
    n=$((n + 1))
  done
  return 1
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
  for k in $(grep -ohE '\b(PROTECTED_SIMS|JOB_SIM_[A-Z_]+|SIMSLIM_[A-Z_]+|BUILD_LOCK[A-Z_]*|TEST_WORKERS_MAX|XCODEBUILD_REAL|HEAVY_[A-Z_]+|DERIVED_DATA_ROOT|CLEANUP_[A-Z_]+|AUTO_CLEANUP_[A-Z_]+|MEMGUARD_[A-Z_]+|HEALTH_[A-Z_]+|HIDDEN_SPACE_[A-Z_]+|LOAD_LOG_[A-Z_]+|ACTIVE_WORK_[A-Z_]+|TEST_CHANGE_[A-Z_]+|KEEP_FREE_GB)\b' \
    "$S"/[a-z]* "$S/lib/satlib.py" 2>/dev/null | sort -u); do
    case $k in BUILD_LOCK_HELD | HEAVY_SLOT_HELD | HEAVY_SLOT_FD | MEMGUARD_TEST_TABLE) continue ;; esac # no settings: the scripts set them, the tests do, or (HEAVY_SLOT_FD) it is a constant
    case " $b" in *" $k "*) ;; *) missing="$missing $k" ;; esac
  done
  check "every setting that a script reads is a known setting" is "$missing" ""
  # The pages name no list of all settings: each command's --help describes the ones that it reads.
  for k in setup health cleanup auto-cleanup active-work-gate capped-run fast-test-plan heavy-slot hidden-space job-sim load-logger memguard \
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
      HIDDEN_SPACE_*) cmd="hidden-space --json" ;;
      JOB_SIM_*) cmd="job-sim list" ;;
      SIMSLIM_* | PROTECTED_SIMS) cmd="simslim-guard profiles" ;;
      AUTO_CLEANUP_* | KEEP_FREE_GB) cmd="auto-cleanup --check" ;;
      *) cmd="dev-cleanup --json --only worktrees" ;;
    esac
    check "config.example, with only the '# ' removed from '$line': the parsers and ${cmd%% *} load it" loads "$cmd"
  done < <(grep -E '^# [A-Z][A-Z0-9_]*=' "$S/config.example")
  check "config.example has example lines (the test read them)" [ "$n" -ge 10 ]
  # hidden-space: a line for its one setting, with the default of the script as its value, so a person who takes it
  # into use as it stands changes no time limit. The warning levels that it once had are no settings.
  python3 -B - "$S/hidden-space" "$S/config.example" >"$T/hidden-lines" 2>&1 <<'EOF'
import importlib.machinery, importlib.util, re, sys
path, example = sys.argv[1:3]
sys.argv = [path]
loader = importlib.machinery.SourceFileLoader("hidden_space", path)
mod = importlib.util.module_from_spec(importlib.util.spec_from_loader("hidden_space", loader))
loader.exec_module(mod)
lines = re.findall(r"(?m)^# (HIDDEN_SPACE_[A-Z_]+)=(.*)$", open(example, encoding="utf-8").read())
print([key for key, _ in lines], [float(value) == mod.TOOL_SECS for _, value in lines])
EOF
  check "config.example has a line for the one setting of hidden-space, and its value is the default of the script" is \
    "$(cat "$T/hidden-lines")" "['HIDDEN_SPACE_TOOL_SECS'] [True]"
  sed -E 's/^# ([A-Z][A-Z0-9_]*=)/\1/' "$S/config.example" >"$C"
  check "config.example with every example line taken into use at once: every command loads it" loads \
    "xcodebuild-lock -version" "heavy-slot --status" "memguard --check" "health-check -q" "active-work-gate" \
    "dev-cleanup --json --only worktrees" "auto-cleanup --check" "job-sim list" "simslim-guard profiles" "setup --dry-run --no-agents" \
    "hidden-space --json"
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
  check "a record that cannot be removed: job-sim delete fails (exit 70: that is no refusal)" is "$?" 70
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

# A heavy job needs free disk space: below HEAVY_MIN_FREE_GB (by default the STOP line of
# `satellites health`) no heavy job starts, not even in a slot up to HEAVY_MIN. It waits, as it
# waits for memory, and holds no slot meanwhile. The disk is the real one: the settings put the
# line above or below its free space.
test_heavy_slot_disk() {
  new_env heavy_slot_disk
  unset HEAVY_MIN_FREE_GB
  local H=$HOME/.cache/satellites/heavy bg low="[0-9]* GB free; heavy jobs start at 99999999 GB or more"
  export HEAVY_MIN=1 HEAVY_MAX=2 HEAVY_GAP=0 HEAVY_WAIT_MAX=0
  HEAVY_MIN_FREE_GB=99999999 "$S/heavy-slot" -- sh -c 'echo ran >"$0"' "$T/ran-low" >"$T/out" 2>&1
  check "below HEAVY_MIN_FREE_GB no heavy job starts, not even in slot 1 (exit 75)" is "$?" 75
  check "  the command did not run" [ ! -e "$T/ran-low" ]
  check "  the message says disk, with the reading and the line" has "$T/out" \
    "^heavy-slot: no slot within 0s: too little free disk space ($low); nothing ran$"
  HEALTH_STOP_FREE_GB=99999999 "$S/heavy-slot" -- sh -c 'echo ran >"$0"' "$T/ran-health" >"$T/out" 2>&1
  check "without HEAVY_MIN_FREE_GB the line is the STOP line of health (HEALTH_STOP_FREE_GB): exit 75" is "$?" 75
  check "  the command did not run" [ ! -e "$T/ran-health" ]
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
  waitfor "$T/wait" "this is normal"
  check "a job that waits for disk space says so, with the reading and the line" has "$T/wait" \
    "^heavy-slot: waiting for free disk space ($low)"
  check "  and what frees it" has "$T/wait" "waiting alone does not free it: satellites cleanup"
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
  unset HEAVY_MIN_FREE_GB
  "$S/heavy-slot" --status >"$T/status" 2>&1
  HEALTH_LOW_FREE_GB=0 "$S/health-check" >"$T/health" 2>&1
  check "by default, the line is the STOP line of satellites health for this disk" is \
    "$(sed -n 's/^disk now: .*heavy jobs start at \([0-9]*\) GB or more)$/\1/p' "$T/status")" \
    "$(sed -n 's/^== disk: .*, STOP below \([0-9]*\)$/\1/p' "$T/health")"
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
    check "groups folder mode $mode: job-sim delete deletes nothing, and says that a check could not be made (exit 70): that is no refusal" is "$?" 70
    check "  it says why" has "$T/out" "the process list or the group records cannot be read"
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
  local R=$HOME/roots/shared L=$HOME/roots/listed U=$HOME/roots/unmarked X=$HOME/Library/Developer/Xcode/DerivedData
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
  mkdir -p "$R/cut-plist/Build" && printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>WorkspacePath</key><string>/tmp/My' >"$R/cut-plist/info.plist"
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
  check "an info.plist that is cut off in the middle proves nothing, and does not end the report" has "$T/out" "keep .*cut-plist (not Xcode DerivedData"
  check "Xcode's own DerivedData is only reported" has "$T/out" "report .*App-abc"
  check "the report deleted nothing" [ -d "$R/build-a" ] && check "nor the listed folder" [ -d "$L/listed-a" ]
  DERIVED_DATA_ROOT=$R "$S/dev-cleanup" --apply --only derived-data >"$T/out" 2>&1
  check "--apply is refused (exit 64): the report only reports" is "$?" 64
  check "  it names the command that moves one folder to the Trash" has "$T/out" "cleanup delete PATH --apply"
  check "--apply deleted nothing" [ -d "$R/build-a" ]
  DERIVED_DATA_ROOT=$U "$S/dev-cleanup" --only derived-data >"$T/out" 2>&1
  check "a root without the setup file is only reported" has "$T/out" "report .*unmarked-a (idle .*so the report gives no delete command for it)"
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
  mkdir -p "$HOME/roots/dd [x]" "$HOME/roots/dd x"
  echo "made by satellites setup" >"$HOME/roots/dd [x]/.satellites-root"
  mkdd "$HOME/roots/dd [x]/in-1"
  mkdd "$HOME/roots/dd x/sibling-1"
  old "$HOME/roots/dd [x]" "$HOME/roots/dd x"
  DERIVED_DATA_ROOT="$HOME/roots/dd [x]" "$S/dev-cleanup" --only derived-data >"$T/out" 2>&1
  check "a root with [ ] in its name: its own folder is suggested, quoted" has "$T/out" "by hand: $SAT_BIN cleanup delete '$HOME/roots/dd \[x\]/in-1' --apply"
  check "the sibling that the name would match as a pattern is never seen" hasnt "$T/out" "sibling-1"

  # A non-ASCII folder with an open file is in use, also when the caller's locale is C.
  mkdd "$R/Café-1"
  old "$R/Café-1"
  (exec 3<"$R/Café-1/info.plist"; echo open >"$T/held"; exec sleep 30) &
  local holder=$!
  waitfor "$T/held"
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
  local D=$HOME/dd R=$HOME/dd/App-1234/test-change-runs Q=$T/results
  mkdir -p "$R/run-20200101-000000-1/fast.xcresult" "$R/run-20200101-000000-2" "$R/run-20200101-000000-3" "$Q/old.xcresult"
  echo "made by satellites test-change" >"$D/.satellites-root" # test-change made this shared build folder
  echo complete >"$R/run-20200101-000000-1/.satellites-run"
  echo "running 9" >"$R/run-20200101-000000-2/.satellites-run"
  /usr/bin/plutil -create xml1 "$Q/old.xcresult/Info.plist"
  old "$D" "$Q"
  DERIVED_DATA_ROOT=$D CLEANUP_RESULT_ROOTS=$Q "$S/dev-cleanup" --only test-results >"$T/out" 2>&1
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
  DERIVED_DATA_ROOT=$D CLEANUP_RESULT_ROOTS=$Q "$S/dev-cleanup" --json --only test-results >"$T/json" 2>/dev/null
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

# Runs Python code with `mod`: the dev-cleanup script, loaded as a module. A test changes one of its readings like
# that (the user temp folder), or watches which programs it starts, so the script holds no switch for the tests.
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
# One report, as `satellites cleanup` with these options, that also says which programs it started: its last line is
# "started: <their names>".
DC_SPY='started = []
class Spy(mod.subprocess.Popen):
    def __init__(self, args, *a, **k):
        started.append(os.path.basename(args if isinstance(args, str) else args[0]))
        super().__init__(args, *a, **k)
mod.subprocess.Popen = Spy
code = mod.main(os.environ["DC_ARGS"].split())
print("started:", *sorted(set(started)))
sys.exit(code)'

jget() { # file python-expression -> the expression as JSON; d: the object in file, it: its items by path_or_udid
  python3 -c 'import json, sys
d = json.load(open(sys.argv[1]))
it = {i["path_or_udid"]: i for i in d["items"]}
print(json.dumps(eval(sys.argv[2])))' "$@"
}

test_dev_cleanup_json() {
  new_env dev_cleanup_json
  config "PROTECTED_SIMS=$PROT,$BUSY\nJOB_SIM_PREFIX=iPhone\n"
  local R=$HOME/roots/shared X=$HOME/Library/Developer/Xcode/DerivedData cmd=() a line rc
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
  old "$HOME/roots" "$HOME/Library/Developer"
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
  local R=$HOME/roots/shared X=$HOME/Library/Developer/Xcode/DerivedData W holder d
  W=$R/App-1/test-change-runs
  mkdir -p "$R/repo/.git" "$W/run-1" "$W/run-2"
  echo "made by satellites setup" >"$R/.satellites-root"
  for d in a b c d fresh open named; do mkdd "$R/build-$d"; done
  mkdd "$X/App-abc"
  echo complete >"$W/run-1/.satellites-run"
  echo "running 9" >"$W/run-2/.satellites-run"
  ln -s "$R/build-b" "$T/link"
  old "$HOME/roots" "$X"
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
    "home/roots/shared/build-b" "$R/nothing-here" "$NOREC"; do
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
  check "  as a folder in a shared build folder without that file: the line does not say who made the folder" test \
    "$(grep -c "in a shared build folder without the .satellites-root file of Satellites, which is not in CLEANUP_DERIVED_ROOTS" "$T/out")" = 1 -a "$(grep -c "not created by" "$T/out")" = 0
  mv "$T/mark" "$R/.satellites-root"
  touch "$R/build-fresh/Build/Intermediates.noindex/f"
  "$S/dev-cleanup" delete "$R/build-fresh" --apply >"$T/out" 2>&1
  check "a folder that changed since the report: refused" is "$?" 1
  check "  as changed recently" has "$T/out" "changed recently"
  (exec 3<"$R/build-open/info.plist"; echo open >"$T/held-open"; exec sleep 30) &
  holder=$!
  python3 -c 'import sys, time; open(sys.argv[2], "w").write("up"); time.sleep(30)' "$R/build-named" "$T/named.up" &
  local named=$!
  waitfor "$T/held-open" && waitfor "$T/named.up" # the file is open, and the other process runs its program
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

  "$S/dev-cleanup" delete >"$T/out" 2>&1
  check "delete without a path is a usage error (exit 64)" is "$?" 64
  "$S/dev-cleanup" delete "$R/build-b" --force >"$T/out" 2>&1
  check "an unknown option is a usage error (exit 64)" is "$?" 64
  check "  and deletes nothing" [ -d "$R/build-b" ]
}

# Only what Satellites owns is safe to delete: no git repository and no symlink out of the item
# anywhere inside; nothing reached through a symlink. (A Swift package checkout is git data like
# any other: see test_dev_cleanup_package_checkouts.)
test_dev_cleanup_ownership() {
  new_env dev_cleanup_ownership
  mktrash
  local R=$HOME/roots/shared E=$T/elsewhere d
  mkdir -p "$R" "$E/test-change-runs/run-1" "$T/outside"
  echo "made by satellites setup" >"$R/.satellites-root"
  for d in git link-out link-in plain; do mkdd "$R/build-$d"; done
  mkdir -p "$R/build-git/SourcePackages/repositories/Pkg-1/.git"
  ln -s "$T/outside" "$R/build-link-out/Build/out"
  ln -s Intermediates.noindex "$R/build-link-in/Build/Products"
  mkdir -p "$R/ModuleCache.noindex/.git/objects" "$R/ModuleCache.noindex/Sources"
  echo complete >"$E/test-change-runs/run-1/.satellites-run"
  echo "my notes" >"$E/test-change-runs/run-1/notes.txt"
  ln -s "$E" "$R/App-link"
  old "$HOME/roots" "$E" "$T/outside"
  export DERIVED_DATA_ROOT=$R
  "$S/dev-cleanup" --json --only derived-data,test-results >"$T/out" 2>"$T/err"
  check "--json exits 0" is "$?" 0
  for d in build-git build-link-out ModuleCache.noindex; do
    check "$d is not safe to delete and has no command" is "$(jget "$T/out" "[it['$R/$d'][k] for k in ('safe_to_delete', 'delete_command')]")" '[false, null]'
  done
  check "  a git repository deep inside: why" is "$(jget "$T/out" "it['$R/build-git']['why_not']")" \
    '"holds a git repository or checkout (SourcePackages/repositories/Pkg-1/.git); a person decides"'
  check "  a symlink out of the item: why" is "$(jget "$T/out" "it['$R/build-link-out']['why_not']")" \
    '"holds a symlink that resolves outside it (Build/out); a person decides"'
  check "  a folder named like an Xcode cache that holds a git repository: why" has "$T/out" '"why_not": "holds source code (.git'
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
  local N=$HOME/roots/notes L=$HOME/roots/linked G=$HOME/roots/good
  mkdir -p "$N" "$L" "$G" "$T/elsewhere"
  echo "my notes" >"$N/.satellites-root"
  echo "made by satellites setup" >"$T/elsewhere/marker"
  ln -s "$T/elsewhere/marker" "$L/.satellites-root"
  echo "made by satellites setup; satellites cleanup may suggest deleting idle build folders in here" >"$G/.satellites-root"
  for d in "$N" "$L" "$G"; do mkdd "$d/build-a"; done
  mkdir -p "$G/ModuleCache.noindex/x" "$G/SDKStatCaches.noindex"
  echo "not a cache at all" >"$G/ModuleCache.noindex/x/notes.txt"
  old "$HOME/roots" "$T/elsewhere"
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
      '"in Xcode'"'"'s own DerivedData, which is not in CLEANUP_DERIVED_ROOTS, so the report gives no delete command for it"'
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
    '"in a shared build folder without the .satellites-root file of Satellites, which is not in CLEANUP_DERIVED_ROOTS, so the report gives no delete command for it"'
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
  local O=$HOME/roots/outer I order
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
  check "an idle clone gets a report line" has "$T/text" "^report .*$LEAK (Shutdown, idle 6h; made by Xcode, not by Satellites, so the report gives no delete command for it)"
  check "  the text offers no delete command for a clone" hasnt "$T/text" "simctl.* delete"
  check "a clone with an open file is kept: in use" has "$T/text" "^keep .*$BUSY (in use)"
  "$S/dev-cleanup" --json --only test-clones >"$T/out" 2>/dev/null
  check "--json agrees: no clone is safe to delete, none has a command" is \
    "$(jget "$T/out" "[[it[u][k] for k in ('kind', 'safe_to_delete', 'delete_command')] for u in ('$LEAK', '$BUSY')]")" \
    '[["test-clone", false, null], ["test-clone", false, null]]'
  kill "$holder" 2>/dev/null
  wait "$holder" 2>/dev/null
}

# Git data keeps a folder out of the would-delete lines, by its name alone, as in the automatic cleanup: an entry
# named .git, at any depth and in any letter case (a repository, a checkout: so also the Swift package checkouts
# that Xcode keeps in SourcePackages/checkouts, which most apps have), and a folder that holds both HEAD and
# objects (a repository without a checkout, as Xcode keeps one for each package in SourcePackages/repositories).
# So does a folder in a folder of SourcePackages that is no git data: the sources of a package from a registry, or
# of a checkout without its .git.
# The report asks git nothing about such a folder: no answer of git says that work in it may go to the Trash.
# Nor is anything offered in a root that lies inside a git checkout: its files can be files of that checkout.
test_dev_cleanup_package_checkouts() {
  new_env dev_cleanup_package_checkouts
  mktrash
  local R=$HOME/roots/shared N=$HOME/enclosing d P=SourcePackages/checkouts/Lib
  mkdir -p "$R"
  echo "made by satellites setup" >"$R/.satellites-root"
  for d in clean edited ignored unpushed reflog rebase wtadmin modules gitfile; do
    mkdd "$R/build-$d" && mkdir -p "$R/build-$d/SourcePackages/checkouts"
    if ! mkpkg "$R/build-$d/$P"; then
      skip "git cannot make a repository here: the rule for git data in a build folder was not tested"
      return
    fi
  done
  # Work in a package checkout, as a person leaves it there: an edit, a file that git ignores, a commit that was
  # not pushed, one that only the reflog still names, a rebase that waits with its autostash, a linked worktree
  # outside the build folder whose staged files are in the .git of the checkout, the repository of a submodule
  # in .git/modules, and a checkout whose .git is a file that names a repository elsewhere.
  echo "let answer = 43 // my fix" >"$R/build-edited/$P/Sources/Lib.swift"
  echo "my notes" >"$R/build-ignored/$P/notes.log"
  echo "let answer = 44 // my fix" >"$R/build-unpushed/$P/Sources/Lib.swift" && tgit "$R/build-unpushed/$P" commit -q -a -m "my fix, not pushed" >/dev/null 2>&1
  echo "let answer = 45 // my fix" >"$R/build-reflog/$P/Sources/Lib.swift" && tgit "$R/build-reflog/$P" commit -q -a -m "my fix, reset away" >/dev/null 2>&1 &&
    tgit "$R/build-reflog/$P" reset -q --hard HEAD~1
  echo "let answer = 49" >"$R/build-rebase/$P/Sources/Lib.swift" && tgit "$R/build-rebase/$P" commit -q -a -m "second" >/dev/null 2>&1 &&
    tgit "$R/build-rebase/$P" update-ref refs/remotes/origin/main HEAD && echo "let answer = 50 // in progress" >"$R/build-rebase/$P/Sources/Lib.swift" &&
    GIT_SEQUENCE_EDITOR="sed -i '' 's/^pick/edit/'" tgit "$R/build-rebase/$P" rebase -q -i --autostash HEAD~1 >/dev/null 2>&1
  check "(the fixture: a rebase that waits, with an autostash)" [ -f "$R/build-rebase/$P/.git/rebase-merge/autostash" ]
  tgit "$R/build-wtadmin/$P" worktree add -q --detach "$T/lib-fix" >/dev/null 2>&1 && echo "staged" >"$T/lib-fix/Sources/Lib.swift" &&
    tgit "$T/lib-fix" add -A && echo "working" >"$T/lib-fix/Sources/Lib.swift"
  mkpkg "$T/vendor" && echo "let answer = 48 // only here" >"$T/vendor/Sources/Lib.swift" && tgit "$T/vendor" commit -q -a -m "not pushed" >/dev/null 2>&1 &&
    mkdir -p "$R/build-modules/$P/.git/modules" && mv "$T/vendor/.git" "$R/build-modules/$P/.git/modules/vendor"
  mv "$R/build-gitfile/$P/.git" "$T/elsewhere.git" && echo "gitdir: $T/elsewhere.git" >"$R/build-gitfile/$P/.git"
  # What Xcode keeps for a package besides its checkout: a repository without a checkout. A .git in other letter
  # case, deep in the build output. And a build folder without git data.
  mkdd "$R/build-bare" && tgit "$T" init -q --bare "$R/build-bare/SourcePackages/repositories/Lib-1a2b3c" >/dev/null 2>&1
  mkdd "$R/build-case" && mkdir -p "$R/build-case/Build/Products/Deep/.GIT"
  mkdd "$R/build-plain" && mkdir -p "$R/build-plain/SourcePackages/artifacts" && echo '{"version": 6}' >"$R/build-plain/SourcePackages/workspace-state.json"
  # A folder among the package checkouts without a .git: the sources of a package whose git folder is gone (a copy, a
  # restore from a backup). No name says whether someone edited them: such a folder keeps the build folder report-only
  # too, and git is not asked. Once in a build folder, once in a folder that holds only what Xcode keeps of its packages.
  mkdd "$R/build-sources" && mkdir -p "$R/build-sources/SourcePackages/checkouts/Lib/Sources" "$R/only-sources/SourcePackages/checkouts/Lib/Sources" &&
    echo '{"version": 6}' >"$R/only-sources/SourcePackages/workspace-state.json"
  for d in build-sources only-sources; do
    echo "// swift-tools-version:5.9" >"$R/$d/SourcePackages/checkouts/Lib/Package.swift" && echo "let answer = 43 // my fix" >"$R/$d/SourcePackages/checkouts/Lib/Sources/Lib.swift"
  done
  # The sources of a package that came from a package registry: SwiftPM keeps them in registry/downloads, and they
  # never had a .git. They keep the build folder report-only like a checkout without one, and so does a folder in a
  # folder of SourcePackages under any other name: a build folder with a fetched package gets no command.
  mkdd "$R/build-registry" && mkdir -p "$R/build-registry/SourcePackages/registry/downloads/example/lib/1.0.0/Sources" &&
    echo '{"version": 6}' >"$R/build-registry/SourcePackages/workspace-state.json" && echo "let answer = 43 // my fix" >"$R/build-registry/SourcePackages/registry/downloads/example/lib/1.0.0/Sources/Lib.swift"
  mkdd "$R/build-other" && mkdir -p "$R/build-other/SourcePackages/elsewhere/Lib/Sources" && echo "let answer = 43 // my fix" >"$R/build-other/SourcePackages/elsewhere/Lib/Sources/Lib.swift"
  old "$R" "$T/lib-fix" "$T/elsewhere.git"
  export DERIVED_DATA_ROOT=$R
  "$S/dev-cleanup" --json --only derived-data >"$T/out" 2>"$T/err"
  check "--json exits 0" is "$?" 0
  check "a build folder without git data is safe to delete, also with what Xcode keeps of its packages besides their repositories" is \
    "$(jget "$T/out" "it['$R/build-plain']['safe_to_delete']")" true
  for d in build-sources only-sources; do
    check "a folder among the package checkouts that holds no .git, with sources in it ($d): not safe to delete, no command" is \
      "$(jget "$T/out" "[it['$R/$d'][k] for k in ('safe_to_delete', 'delete_command', 'why_not')]")" \
      '[false, null, "holds a folder among its Swift packages that is not a git checkout (SourcePackages/checkouts/Lib); a person decides"]'
  done
  check "the sources of a package from a registry, which hold no .git: not safe to delete, no command" is \
    "$(jget "$T/out" "[it['$R/build-registry'][k] for k in ('safe_to_delete', 'delete_command', 'why_not')]")" \
    '[false, null, "holds a folder among its Swift packages that is not a git checkout (SourcePackages/registry/downloads); a person decides"]'
  check "  nor is a build folder with a folder in any other folder of SourcePackages" is \
    "$(jget "$T/out" "[it['$R/build-other'][k] for k in ('safe_to_delete', 'delete_command', 'why_not')]")" \
    '[false, null, "holds a folder among its Swift packages that is not a git checkout (SourcePackages/elsewhere/Lib); a person decides"]'
  check "a build folder that is only reported because of its git data is listed with its size" is \
    "$(jget "$T/out" "[it['$R/build-clean']['size_bytes'] > 0, it['$R/build-sources']['size_bytes'] > 0]")" '[true, true]'
  for d in clean edited ignored unpushed reflog rebase wtadmin modules gitfile; do
    check "a build folder with a Swift package checkout ($d): not safe to delete, no command, whatever the checkout holds" is \
      "$(jget "$T/out" "[it['$R/build-$d'][k] for k in ('safe_to_delete', 'delete_command', 'why_not')]")" \
      "[false, null, \"holds a git repository or checkout ($P/.git); a person decides\"]"
  done
  check "a build folder with a repository without a checkout, as Xcode keeps one for each package: not safe to delete, no command" is \
    "$(jget "$T/out" "[it['$R/build-bare'][k] for k in ('safe_to_delete', 'delete_command', 'why_not')]")" \
    '[false, null, "holds what looks like a git repository (SourcePackages/repositories/Lib-1a2b3c has HEAD and objects); a person decides"]'
  check "a .git in other letter case, deep in the build output: not safe to delete either" is "$(jget "$T/out" "it['$R/build-case']['why_not']")" \
    '"holds a git repository or checkout (Build/Products/Deep/.GIT); a person decides"'
  DC_ARGS="--only derived-data" dc_py "$DC_SPY" >"$T/text" 2>&1
  check "the text report shows them as report lines" is "$(grep -c '^report .*a person decides)$' "$T/text")" 15
  check "  each with its size" is "$(grep -c '^report  *derived-data  *[0-9.]*GB .*a person decides)$' "$T/text")" 15
  check "  and offers the one without git data" has "$T/text" "^would-delete .*build-plain (idle 72h, not in use)"
  check "the report started no git: git data is told by its name" test "$(grep -c '^started: ' "$T/text")" = 1 -a "$(grep '^started: ' "$T/text" | grep -c git)" = 0
  for d in clean edited ignored unpushed reflog rebase wtadmin modules gitfile bare case registry other sources; do
    "$S/dev-cleanup" delete "$R/build-$d" --apply >"$T/del" 2>&1
    check "delete refuses build-$d (exit 1)" is "$?" 1
  done
  check "  it says why" has "$T/del" "refusing $R/build-sources: holds a folder among its Swift packages that is not a git checkout (SourcePackages/checkouts/Lib); a person decides"
  check "  the sources without a .git are still there" has "$R/build-sources/SourcePackages/checkouts/Lib/Sources/Lib.swift" "my fix"
  check "  and so are the ones from a registry" has "$R/build-registry/SourcePackages/registry/downloads/example/lib/1.0.0/Sources/Lib.swift" "my fix"
  "$S/dev-cleanup" delete "$R/build-case" --apply >"$T/del" 2>&1
  check "  and for one with a .git in other letter case" has "$T/del" "refusing $R/build-case: holds a git repository or checkout (Build/Products/Deep/.GIT); a person decides"
  check "the edit in a package checkout is still there" has "$R/build-edited/$P/Sources/Lib.swift" "my fix"
  check "  and the commit that only the reflog names" is "$(tgit "$R/build-reflog/$P" log -1 --format=%s 'HEAD@{1}' 2>/dev/null)" "my fix, reset away"
  check "  the rebase still waits, with its autostash" [ -f "$R/build-rebase/$P/.git/rebase-merge/autostash" ]
  check "  the linked worktree outside the build folder still has its staged file and its change: git reads its index in the package checkout" is \
    "$(tgit "$T/lib-fix" status --porcelain 2>/dev/null)" "MM Sources/Lib.swift"
  check "  the repository of the submodule still has its commit" is \
    "$(tgit "$T" --git-dir "$R/build-modules/$P/.git/modules/vendor" log -1 --format=%s 2>/dev/null)" "not pushed"
  check "nothing went to the Trash" is "$(find "$HOME/.Trash" -mindepth 1 | wc -l | tr -d ' ')" 0
  "$S/dev-cleanup" delete "$R/build-plain" --apply >"$T/del" 2>&1
  check "the build folder without git data goes to the Trash (exit 0)" test "$?" = 0 -a -f "$HOME/.Trash/build-plain "*/SourcePackages/workspace-state.json

  # A root inside a git checkout: its build folders can hold files of that checkout. Nothing in it is offered,
  # and Satellites writes its file into no such folder that it makes.
  tgit "$T" init -q "$N" >/dev/null 2>&1 && mkdir -p "$N/derived" && echo "made by satellites setup" >"$N/derived/.satellites-root" && mkdd "$N/derived/app" &&
    echo "a file of the repository" >"$N/derived/app/Build/Tracked.swift" && tgit "$N" add -f derived/app/Build/Tracked.swift &&
    echo "changed since" >"$N/derived/app/Build/Tracked.swift" && old "$N/derived"
  DERIVED_DATA_ROOT=$N/derived "$S/dev-cleanup" --json --only derived-data >"$T/out" 2>/dev/null
  check "a build folder in a shared build folder that lies inside a git checkout, with a staged and changed file of that checkout in it: not safe to delete, no command" is \
    "$(jget "$T/out" "[it['$N/derived/app'][k] for k in ('safe_to_delete', 'delete_command', 'why_not')]")" \
    "[false, null, \"inside a git checkout ($N holds a .git), so the report gives no delete command for it\"]"
  DERIVED_DATA_ROOT=$N/derived "$S/dev-cleanup" delete "$N/derived/app" --apply >"$T/del" 2>&1
  check "  delete refuses it (exit 1)" is "$?" 1
  check "  the file is as it was, and git still shows it as staged and changed" test "$(cat "$N/derived/app/Build/Tracked.swift" 2>/dev/null)" = "changed since" -a \
    "$(tgit "$N" status --porcelain 2>/dev/null | grep -c '^AM derived/app/Build/Tracked.swift$')" = 1
  CLEANUP_DERIVED_ROOTS=$N/derived "$S/dev-cleanup" --json --only derived-data >"$T/out" 2>/dev/null
  check "  nor is it safe to delete when you list that folder in CLEANUP_DERIVED_ROOTS" is "$(jget "$T/out" "it['$N/derived/app']['safe_to_delete']")" false
  DERIVED_DATA_ROOT=$N/made "$S/setup" --no-agents --dry-run >"$T/setup" 2>&1
  check "a dry run of setup for a shared build folder inside a git checkout (exit 0): it makes nothing, and says already that the folder gets no .satellites-root file, and why" test "$?" = 0 -a ! -e "$N/made" -a \
    "$(grep -c "^would  *shared build folder $N/made\$" "$T/setup")" = 1 -a \
    "$(grep -c "^skip  *no .satellites-root file in $N/made, so satellites cleanup only reports what is in it: it is inside a git checkout ($N holds a .git)\$" "$T/setup")" = 1
  DERIVED_DATA_ROOT=$N/made "$S/setup" --no-agents >"$T/setup" 2>&1
  check "setup makes a shared build folder inside a git checkout (exit 0), and writes no .satellites-root file into it" test "$?" = 0 -a -d "$N/made" -a ! -e "$N/made/.satellites-root"
  mkdir -p "$T/Co" && (cd "$T/Co" && DERIVED_DATA_ROOT=$N/handed "$S/build-folder" >/dev/null 2>&1)
  check "  nor does build-folder, when it makes one there" test -d "$N/handed" -a ! -e "$N/handed/.satellites-root"
  check "  the lines of setup say so, with the reason: none of them says that satellites cleanup may suggest deletes there" test "$(grep -c "^done  *shared build folder $N/made\$" "$T/setup")" = 1 -a \
    "$(grep -c "^skip  *no .satellites-root file in $N/made, so satellites cleanup only reports what is in it: it is inside a git checkout ($N holds a .git)\$" "$T/setup")" = 1 -a \
    "$(grep -c "may suggest deletes" "$T/setup")" = 0
  mkdd "$N/made/app" && old "$N/made"
  DERIVED_DATA_ROOT=$N/made "$S/dev-cleanup" --json --only derived-data >"$T/out" 2>/dev/null
  check "  and the report agrees: a build folder there has no command, for the same reason, and no word says that setup did not make the folder" is \
    "$(jget "$T/out" "[it['$N/made/app'][k] for k in ('safe_to_delete', 'delete_command', 'why_not')]")" \
    "[false, null, \"inside a git checkout ($N holds a .git), so the report gives no delete command for it\"]"
  DERIVED_DATA_ROOT=$N/made "$S/setup" --no-agents >"$T/setup" 2>&1
  check "  a second setup, for which the folder is there without the file: its line says the same, and neither that setup did not make the folder nor that the list of CLEANUP_DERIVED_ROOTS would get delete commands there" test \
    "$(grep -c "^skip  *shared build folder $N/made has no .satellites-root file, so satellites cleanup only reports what is in it: it is inside a git checkout ($N holds a .git)\$" "$T/setup")" = 1 -a \
    "$(grep -c "did not make it\|CLEANUP_DERIVED_ROOTS" "$T/setup")" = 0
  DERIVED_DATA_ROOT=$HOME/plain-derived "$S/setup" --no-agents >"$T/setup" 2>&1
  check "outside a git checkout setup writes the file, and says in its line what the file is for" test -f "$HOME/plain-derived/.satellites-root" -a \
    "$(grep -c "^done  *its .satellites-root file (with it, satellites cleanup may suggest deletes in $HOME/plain-derived)\$" "$T/setup")" = 1
  unset DERIVED_DATA_ROOT
}

# The report asks git nothing about a build folder: a package checkout in it keeps it out of the would-delete
# lines by the name of its .git. So no command that such a checkout names can run: a filter for its files, a
# file-system monitor, a folder of hooks. About the worktrees of CLEANUP_REPOS, which it only reports, cleanup
# does ask git, and never runs such a command. Each fixture command leaves a file behind when it runs.
test_dev_cleanup_runs_no_repo_command() {
  new_env dev_cleanup_runs_no_repo_command
  mktrash
  local R=$HOME/roots/shared d P W=$T/repo ran=$T/ran
  ran() { find "$T" -maxdepth 1 -name 'ran-*' | wc -l | tr -d ' '; } # how many of the fixture commands ran
  mkdir -p "$R" "$T/hooks"
  echo "made by satellites setup" >"$R/.satellites-root"
  printf '#!/bin/sh\n: >"%s-$(basename "$0")"\n' "$ran" >"$T/monitor"
  cp "$T/monitor" "$T/hooks/post-index-change"
  chmod +x "$T/monitor" "$T/hooks/post-index-change"
  P=SourcePackages/checkouts/Pkg
  for d in filter fsmonitor hooks; do
    mkdd "$R/build-$d" && mkdir -p "$R/build-$d/SourcePackages/checkouts"
    if ! mkpkg "$R/build-$d/$P"; then
      skip "git cannot make a repository here: the commands that a repository names were not tested"
      return
    fi
  done
  # A filter: git status would run it for every file whose date is not the one in its index.
  echo "* filter=mark" >"$R/build-filter/$P/.git/info/attributes"
  tgit "$R/build-filter/$P" config filter.mark.clean "touch '$ran-filter'; cat"
  tgit "$R/build-fsmonitor/$P" config core.fsmonitor "$T/monitor"
  tgit "$R/build-hooks/$P" config core.hooksPath "$T/hooks"
  old "$R"
  export DERIVED_DATA_ROOT=$R
  "$S/dev-cleanup" --json --only derived-data >"$T/out" 2>"$T/err"
  check "--json exits 0" is "$?" 0
  check "no command that a package checkout names ran during the report" is "$(ran)" 0
  for d in filter fsmonitor hooks; do
    check "a build folder with a package checkout whose git config names a command ($d): not safe to delete, no command, by the name of its .git" is \
      "$(jget "$T/out" "[it['$R/build-$d'][k] for k in ('safe_to_delete', 'delete_command', 'why_not')]")" \
      "[false, null, \"holds a git repository or checkout ($P/.git); a person decides\"]"
  done
  "$S/dev-cleanup" --only derived-data >"$T/text" 2>&1
  check "the text report shows them as report lines" is "$(grep -c '^report .*a person decides)$' "$T/text")" 3
  for d in filter fsmonitor hooks; do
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
  tgit "$W" worktree add -q --detach "$T/wt-gone" >/dev/null 2>&1 && rm -r "$T/wt-gone" # git still has its record
  tgit "$W" config core.fsmonitor "$T/monitor"
  tgit "$W" config core.hooksPath "$T/hooks"
  old "$W" "$T/wt-plain"
  export CLEANUP_REPOS=$W
  "$S/dev-cleanup" --only worktrees >"$T/text" 2>&1
  check "a repository with a file-system monitor and a hooks folder of its own: the worktree report exits 0" is "$?" 0
  check "  neither the monitor nor a hook ran" is "$(ran)" 0
  check "  the old worktree is still reported: the monitor and the hooks are switched off for the look" has "$T/text" \
    "^old .*$T/wt-plain (idle [0-9]* days, no branch, at [0-9a-f]\{7\}; uncommitted: no; unpushed: no)\$"
  check "  a worktree whose folder is gone has a line to look at its record, and no advice to prune: git worktree prune drops the record of every such worktree at once" test \
    "$(grep -c "^attention .*$T/wt-gone (not a usable worktree: git has a record of it, " "$T/text")" = 1 -a "$(grep -c "worktree prune" "$T/text")" = 0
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

# The worktrees of the report (CLEANUP_REPOS) get the look that the automatic cleanup gives a checkout
# (satlib.checkout_look), so the two lists say the same of one checkout: whether it holds uncommitted files, and
# unpushed commits, is yes, no or unknown, and any doubt is unknown. No line counts "0 changed" or "0 unpushed" where
# git status shows nothing while work is there: a file that git was told not to look at, a new file in a repository
# that hides new files from git status, a commit that only the reflog names, a rebase that waits with its autostash.
# git is asked with -z: a name outside ASCII is the name on the disk, and its date counts.
test_dev_cleanup_worktrees() {
  new_env dev_cleanup_worktrees
  local W=$T/repo d
  # worktree uncommitted unpushed -> the report has an old line for the worktree with these two answers (each as a pattern)
  old_line() { has "$T/out" "^old  *worktrees  *[0-9.]*GB $T/$1 (idle [0-9]* days, branch $1, at [0-9a-f]\{7\}; uncommitted: $2; unpushed: $3)\$"; }
  if ! mkrepo "$W" || ! mkwt "$W" "$T/wt-clean"; then
    skip "git cannot make a repository with a linked worktree here: the worktrees of the report were not tested"
    return
  fi
  tgit "$W" config status.showUntrackedFiles no # the repository hides new files from git status
  for d in skip assume new reflog rebase utf8 fresh; do mkwt "$W" "$T/wt-$d"; done
  tgit "$T/wt-skip" update-index --skip-worktree App.swift && echo "let answer = 98" >"$T/wt-skip/App.swift"
  tgit "$T/wt-assume" update-index --assume-unchanged App.swift && echo "let answer = 99" >"$T/wt-assume/App.swift"
  echo x >"$T/wt-new/New.swift"
  echo x >"$T/wt-reflog/Mine.swift" && tgit "$T/wt-reflog" add -A && tgit "$T/wt-reflog" commit -q -m "left behind" >/dev/null 2>&1 && tgit "$T/wt-reflog" reset -q --hard main
  # A rebase that waits at its one commit, which is pushed, with the work that was in progress in its autostash.
  echo "let answer = 49" >"$T/wt-rebase/App.swift" && tgit "$T/wt-rebase" commit -q -a -m "second" >/dev/null 2>&1 &&
    tgit "$W" update-ref refs/remotes/origin/wt-rebase "$(tgit "$T/wt-rebase" rev-parse HEAD)" && echo "let answer = 50 // in progress" >"$T/wt-rebase/App.swift" &&
    GIT_SEQUENCE_EDITOR="sed -i '' 's/^pick/edit/'" tgit "$T/wt-rebase" rebase -q -i --autostash HEAD~1 >/dev/null 2>&1
  check "(the fixture: a rebase that waits, with an autostash, in a worktree in which git status shows nothing)" test -f "$W/.git/worktrees/wt-rebase/rebase-merge/autostash" -a \
    -z "$(tgit "$T/wt-rebase" status --porcelain 2>/dev/null)"
  echo x >"$T/wt-utf8/Café.swift" # a new file whose name is not ASCII
  old "$W" "$T"/wt-*
  echo "edited now" >"$T/wt-fresh/Café.swift" && touch -h -t 202001010000 "$T/wt-fresh" # only the date of that file says that someone works here
  export CLEANUP_REPOS=$W
  "$S/dev-cleanup" --only worktrees >"$T/out" 2>&1
  check "a report of the worktrees exits 0" is "$?" 0
  check "a worktree in which git status shows nothing, at a pushed commit: uncommitted and unpushed are no" old_line wt-clean no no
  check "a file that git was told not to look at (skip-worktree), with an edit in it: uncommitted is unknown, and the line says why" old_line wt-skip \
    "unknown (git was told not to look at a file in it (skip-worktree or assume-unchanged: App.swift))" no
  check "  and so with assume-unchanged" old_line wt-assume "unknown (git was told not to look at a file in it (skip-worktree or assume-unchanged: App.swift))" no
  check "a new file, in a repository that hides new files from git status: uncommitted is yes, with the file" old_line wt-new "yes (1 changed or new: New.swift)" no
  check "a commit that only the reflog of the worktree still names: unpushed is yes" old_line wt-reflog no \
    "yes (1 commit that it was at, on no remote-tracking branch: its reflog, ORIG_HEAD, REBASE_HEAD or FETCH_HEAD names them)"
  check "a rebase that waits, with its autostash: both answers are unknown" has "$T/out" \
    "^old  *worktrees .* $T/wt-rebase (idle [0-9]* days, no branch, at [0-9a-f]\{7\}; uncommitted: unknown (a rebase is in progress in it (rebase-merge in its git folder)); unpushed: unknown (a rebase is in progress in it (rebase-merge in its git folder)))\$"
  check "a new file whose name is not ASCII: the line has its name as it is on the disk" old_line wt-utf8 "yes (1 changed or new: Café.swift)" no
  check "a worktree in which such a file was changed just now is not idle: it has no line" hasnt "$T/out" "$T/wt-fresh"
  check "no line counts changed files or unpushed commits: each answer is yes, no or unknown" hasnt "$T/out" "[0-9] changed,\|[0-9?] unpushed commits"
  # The automatic cleanup says the same of each of them, word for word.
  AUTO_CLEANUP_WORKTREE_REPOS=$W HEALTH_LOW_FREE_GB=0 "$S/auto-cleanup" >"$T/inventory" 2>&1
  for d in clean skip assume new reflog rebase utf8; do
    check "the report and the inventory of the automatic cleanup give the same two answers for wt-$d" test -n "$(sed -n "s|^old .* $T/wt-$d (.*; \(uncommitted: .*\))\$|\1|p" "$T/out")" -a \
      "$(sed -n "s|^old .* $T/wt-$d (.*; \(uncommitted: .*\))\$|\1|p" "$T/out")" = "$(sed -n "s|^checkout .* $T/wt-$d (.*; \(uncommitted: .*\))\$|\1|p" "$T/inventory")"
  done
  "$S/dev-cleanup" --json --only worktrees >"$T/json" 2>/dev/null
  check "--json: such a worktree is an item that is not safe to delete, without a command, and its reason has the two answers" is \
    "$(jget "$T/json" "[it['$T/wt-skip'][k] for k in ('kind', 'safe_to_delete', 'delete_command')] + ['uncommitted: unknown (git was told not to look at a file in it' in it['$T/wt-skip']['reason'], it['$T/wt-skip']['size_bytes'] > 0]")" \
    '["worktree", false, null, true, true]'
  CLEANUP_REPOS=$T/wt-clean "$S/dev-cleanup" --only worktrees >"$T/out" 2>&1
  check "a repository that is listed by the folder of one of its linked worktrees: its worktrees are reported all the same" old_line wt-new "yes (1 changed or new: New.swift)" no
  # Where the look cannot be made, the report says so for the repository, and has no line for a worktree.
  : >"$W/.git/info/grafts"
  "$S/dev-cleanup" --only worktrees >"$T/out" 2>&1
  rm "$W/.git/info/grafts"
  check "a repository with a grafts file, in which nothing shows which commits are pushed: no worktree is listed, and one line says why" test "$(grep -c "^old " "$T/out")" = 0 -a \
    "$(grep -c "^attention  *worktrees  *$W (it has a grafts file (info/grafts in its git folder), .*; look at its worktrees by hand)\$" "$T/out")" = 1
  dc_py 'real = mod.satlib.git
def older(args, *a):
    return (0, "git version 2.30.1\n", "") if args == ["--version"] else real(args, *a)
mod.satlib.git = older
sys.exit(mod.main(["--only", "worktrees"]))' >"$T/out" 2>&1
  check "a git that is older than 2.36: no worktree is looked at (exit 0), and one line says so" test "$?" = 0 -a "$(grep -c "^old " "$T/out")" = 0 -a \
    "$(grep -c "^attention  *worktrees  *$W (its worktrees were not looked at: that takes git 2\.36 or newer, and the report asks git version 2\.30\.1 (/usr/bin/git); look at them by hand)\$" "$T/out")" = 1
  unset CLEANUP_REPOS
}

# Between the look into a folder and its would-delete line, the report lists every open file and every command line
# (lsof, ps) and measures the folder (du): that takes seconds to minutes. Git data that arrives in the folder
# meanwhile, or a .git that is made above it, must keep it out of the would-delete lines. So the report looks once
# more after those scans, right before it offers the folder: into the folder, and at the folders above it. And
# `cleanup delete` looks once more right before the move to the Trash.
test_dev_cleanup_late_git() {
  new_env dev_cleanup_late_git
  mktrash
  local R=$HOME/roots/shared d rc lib=SourcePackages/checkouts/Lib
  # when command arguments... -> dev-cleanup with these arguments, in which the shell command runs once: "scan" when it lists the processes, after its first look into the
  # folders; "size" when it measures the folder $AT; "offer" right after it gave a folder its would-delete line (the checks of the report are over then)
  late() {
    WHEN=$1 THEN=$2 DC_ARGS="${*:3}" dc_py 'import subprocess
ran = []
def once():
    if not ran:
        ran.append(1)
        subprocess.run(["/bin/bash", "-c", os.environ["THEN"]], check=True)
def first(real):
    def call(self, *a, **k):
        if not a or a[0] == os.environ.get("AT", a[0]):
            once()
        return real(self, *a, **k)
    return call
def then(real):
    def call(self, action, *a, **k):
        real(self, action, *a, **k)
        if action == "would-delete":
            once()
    return call
when = os.environ["WHEN"]
if when == "scan":
    mod.Reporter.scan = first(mod.Reporter.scan)
elif when == "size":
    mod.Reporter.size = first(mod.Reporter.size)
else:
    mod.Reporter.emit = then(mod.Reporter.emit)
sys.exit(mod.main(os.environ["DC_ARGS"].split()))'
  }
  # folder -> the shell command that puts the checkout of a package, with a draft, into a build folder, under the dates of long ago
  arrives() { echo "mkdir -p '$1/$lib/.git' && echo 'a draft' >'$1/$lib/Draft.swift' && find '$1' -exec touch -h -t 202001010000 {} +"; }
  mkdir -p "$R" && echo "made by satellites setup" >"$R/.satellites-root"
  for d in scan size plain del-scan del-offer del-above del-plain; do mkdd "$R/build-$d"; done
  old "$HOME/roots"
  export DERIVED_DATA_ROOT=$R
  late scan "$(arrives "$R/build-scan")" --json --only derived-data >"$T/out" 2>"$T/err"
  check "a report in which the checkout of a package arrives in a build folder while the report lists the processes: it exits 0" is "$?" 0
  check "  that build folder is not safe to delete and has no command: the report looked into it once more, after that scan" is \
    "$(jget "$T/out" "[it['$R/build-scan'][k] for k in ('safe_to_delete', 'delete_command', 'why_not')]")" \
    "[false, null, \"holds a git repository or checkout ($lib/.git); a person decides\"]"
  check "  the build folders in which nothing changed are still safe to delete" is "$(jget "$T/out" "[it['$R/build-plain']['safe_to_delete'], it['$R/build-size']['safe_to_delete']]")" '[true, true]'
  AT=$R/build-size late size "$(arrives "$R/build-size")" --json --only derived-data >"$T/out" 2>"$T/err"
  check "  nor is one in which that arrives while the report measures it: the look comes after that too" is \
    "$(jget "$T/out" "[it['$R/build-size'][k] for k in ('safe_to_delete', 'delete_command', 'why_not')]")" \
    "[false, null, \"holds a git repository or checkout ($lib/.git); a person decides\"]"
  rm -rf "$R/build-scan/SourcePackages" "$R/build-size/SourcePackages" && old "$R"
  late scan "mkdir '$R/.git'" --json --only derived-data >"$T/out" 2>"$T/err"
  rmdir "$R/.git"
  check "a .git that is made in the folder above the build folders while the report lists the processes: none of the seven is safe to delete" is \
    "$(jget "$T/out" "[len(d['items']), all([i['safe_to_delete'], i['delete_command'], i['why_not']] == [False, None, 'its root is a git checkout by now ($R holds a .git), so the report gives no delete command for it'] for i in d['items'])]")" \
    "[7, true]"
  late scan "mkdir '$HOME/roots/.git'" --only derived-data >"$T/text" 2>&1
  rmdir "$HOME/roots/.git"
  check "  nor with a .git that is made in a folder above that one: the text report has report lines, and no command" test \
    "$(grep -c "^report  *derived-data .* (inside a git checkout by now ($HOME/roots holds a .git), so the report gives no delete command for it)\$" "$T/text")" = 7 -a \
    "$(grep -c "^would-delete\|by hand:" "$T/text")" = 0
  # cleanup delete runs the same checks, and one more look right before the move to the Trash.
  old "$HOME/roots"
  late scan "$(arrives "$R/build-del-scan")" delete "$R/build-del-scan" --apply >"$T/out" 2>&1
  check "cleanup delete of a build folder in which the checkout of a package arrives while it lists the processes: refused (exit 1), with the reason" test "$?" = 1 -a \
    "$(grep -c "refusing $R/build-del-scan: holds a git repository or checkout ($lib/.git); a person decides\. Nothing was moved or deleted\.\$" "$T/out")" = 1
  check "  the folder is still in its root, with the draft" has "$R/build-del-scan/$lib/Draft.swift" "a draft"
  late offer "$(arrives "$R/build-del-offer")" delete "$R/build-del-offer" --apply >"$T/out" 2>&1
  check "  and of one in which that arrives after the last check of the report: the look right before the move to the Trash refuses it (exit 1)" test "$?" = 1 -a \
    "$(grep -c "refusing $R/build-del-offer: holds a git repository or checkout ($lib/.git); a person decides\. Nothing was moved or deleted\.\$" "$T/out")" = 1
  check "    that folder is still in its root, with the draft" has "$R/build-del-offer/$lib/Draft.swift" "a draft"
  late offer "mkdir '$R/.git'" delete "$R/build-del-above" --apply >"$T/out" 2>&1
  rc=$?
  rmdir "$R/.git"
  check "  a .git that is made above the build folder after the last check of the report: refused too (exit 1)" test "$rc" = 1 -a -d "$R/build-del-above/Build" -a \
    "$(grep -c "refusing $R/build-del-above: its root is a git checkout by now ($R holds a .git), so the report gives no delete command for it\. Nothing was moved or deleted\.\$" "$T/out")" = 1
  check "nothing went to the Trash" is "$(find "$HOME/.Trash" -mindepth 1 | wc -l | tr -d ' ')" 0
  late offer "true" delete "$R/build-del-plain" --apply >"$T/out" 2>&1
  check "a build folder in which nothing changed still goes to the Trash (exit 0)" test "$?" = 0 -a ! -e "$R/build-del-plain" -a -d "$HOME/.Trash/build-del-plain "*/Build/Intermediates.noindex
  unset DERIVED_DATA_ROOT
}

# A build folder in which Xcode keeps only the Swift packages that it downloaded and its logs
# (SourcePackages, Logs: no info.plist, no Build) is Xcode build output too. In a root that you
# opted into it is offered like any idle build folder, after the same checks: so not while it holds
# git data, as the checkouts and the repositories of its packages are. A folder that only has those
# names, or that holds anything else, is kept. The automatic cleanup deletes nothing in such a
# folder: SourcePackages and Logs are no parts.
test_cleanup_packages_and_logs() {
  new_env cleanup_packages_and_logs
  mktrash
  local R=$HOME/roots/shared X=$HOME/Library/Developer/Xcode/DerivedData d holder
  packages() { # folder -> SourcePackages as Xcode leaves it: its workspace state, a folder for its bare copies, a checkout
    mkdir -p "$1/SourcePackages/repositories/Pkg-1a2b3c" "$1/SourcePackages/checkouts" &&
      echo '{"version": 6}' >"$1/SourcePackages/workspace-state.json" && mkpkg "$1/SourcePackages/checkouts/Pkg"
  }
  logs() { # folder -> Logs as Xcode leaves it: a log store with its manifest
    mkdir -p "$1/Logs/Build" && /usr/bin/plutil -create xml1 "$1/Logs/Build/LogStoreManifest.plist" &&
      echo x >"$1/Logs/Build/1A2B.xcactivitylog"
  }
  mkdir -p "$R"
  echo "made by satellites setup" >"$R/.satellites-root"
  config "# a round of the automatic cleanup that deletes needs a config file\n"
  for d in packages both marked; do
    if ! packages "$R/App-$d"; then
      skip "git cannot make a repository here: build folders with only packages and logs were not tested"
      return
    fi
  done
  mkmark "$R/App-marked" build-folder # as satellites build-folder leaves a folder in which only packages were resolved
  logs "$R/App-logs" && logs "$R/App-both" && logs "$R/App-more" && logs "$R/App-open"
  # What Xcode keeps of its packages without a checkout or a repository of one: no git data.
  mkdir -p "$R/App-state/SourcePackages/artifacts" && echo '{"version": 6}' >"$R/App-state/SourcePackages/workspace-state.json" && echo x >"$R/App-state/SourcePackages/artifacts/a.zip"
  mkdir -p "$R/App-more/Notes" "$R/App-names/SourcePackages" "$R/App-names/Logs/Build"
  echo "my notes" >"$R/App-more/Notes/todo.txt"
  echo x >"$R/App-names/Logs/Build/notes.txt" # only the names: nothing that Xcode writes there
  logs "$X/App-xcode"                         # Xcode's own DerivedData: not opted in
  old "$R" "$X"
  (exec 3<"$R/App-open/Logs/Build/1A2B.xcactivitylog"; echo open >"$T/held"; exec sleep 120) &
  holder=$!
  waitfor "$T/held"
  export DERIVED_DATA_ROOT=$R
  "$S/dev-cleanup" --only derived-data >"$T/out" 2>&1
  check "a report exits 0" is "$?" 0
  check "a build folder with only Xcode's logs gets a would-delete line" has "$T/out" "^would-delete derived-data .* $R/App-logs (idle 72h, not in use)$"
  check "  with its command" has "$T/out" "by hand: $SAT_BIN cleanup delete $R/App-logs --apply$"
  check "  and so does one with only what Xcode keeps of its packages besides their checkouts and repositories" has "$T/out" \
    "^would-delete derived-data .* $R/App-state (idle 72h, not in use)$"
  for d in packages both marked; do
    check "with the checkout of a package in it, which is git data, such a folder is only reported (App-$d)" has "$T/out" \
      "^report .*App-$d (holds a git repository or checkout (SourcePackages/checkouts/Pkg/.git); a person decides)$"
  done
  check "in use, it is kept" has "$T/out" "^keep .*App-open (in use)"
  check "a folder that holds something else besides is not build output" has "$T/out" "^keep .*App-more (not Xcode DerivedData"
  check "a folder that only has the names is not build output" has "$T/out" "^keep .*App-names (not Xcode DerivedData"
  check "in Xcode's own DerivedData, which you did not list, it is only reported" has "$T/out" "^report .*App-xcode (idle "
  "$S/dev-cleanup" delete "$R/App-packages" --apply >"$T/del" 2>&1
  check "cleanup delete refuses the one with a package checkout (exit 1), and it is still there" test "$?" = 1 -a -f "$R/App-packages/SourcePackages/checkouts/Pkg/Sources/Lib.swift"
  "$S/dev-cleanup" delete "$R/App-state" --apply >"$T/del" 2>&1
  check "cleanup delete moves one without git data to the Trash (exit 0)" is "$?" 0
  check "  whole" test -f "$HOME/.Trash/App-state "*/SourcePackages/workspace-state.json
  HEALTH_LOW_FREE_GB=0 "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "the automatic cleanup deletes nothing in a build folder that holds only packages, also with the origin file of Satellites: SourcePackages is no part" \
    test -d "$R/App-marked/SourcePackages/checkouts/Pkg/.git" -a -f "$R/App-marked/SourcePackages/workspace-state.json"
  check "  and nothing in the ones without it" test -d "$R/App-logs/Logs/Build" -a -d "$R/App-both/SourcePackages"
  kill "$holder" 2>/dev/null
  wait "$holder" 2>/dev/null
  unset DERIVED_DATA_ROOT
}

# Instruments recordings: in a folder that you list in CLEANUP_TRACE_ROOTS, an idle recording
# that xctrace wrote (a .trace document, a raw instruments*.ktrace file) is offered like an idle
# build folder. Nothing else in that folder, nothing in a folder that is not listed, and nothing
# in the temp folder unless you list it. The automatic cleanup never deletes a recording.
test_cleanup_traces() {
  new_env cleanup_traces
  mktrash
  local P=$HOME/traces O=$HOME/other-traces F=$HOME/tmp holder d
  trace() { # folder -> a .trace document as xctrace writes one: its recording template and a run folder at the top
    mkdir -p "$1/Trace1.run" "$1/instrument_data" && echo x >"$1/form.template" && echo x >"$1/Trace1.run/data"
  }
  mkdir -p "$P" "$O" "$F"
  for d in slow-screen launch fresh open with-repo two-days; do trace "$P/$d.trace"; done
  mkdir -p "$P/with-repo.trace/work/.git" "$P/MyApp.trace/Sources"
  echo "let answer = 42" >"$P/MyApp.trace/Sources/main.swift" # a .trace name, but not a recording
  echo x >"$P/instruments1A2B.ktrace"
  echo x >"$P/instrumentsC3D4.ktrace"
  echo x >"$P/notes.txt"
  trace "$O/old.trace"
  echo x >"$F/instruments9Z.ktrace"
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
  CLEANUP_TRACE_ROOTS="$P,$P/" "$S/dev-cleanup" --json --only instruments >"$T/json" 2>/dev/null
  check "a folder that is listed twice is looked at once: one item for each recording" is \
    "$(jget "$T/json" "len([i for i in d['items'] if i['path_or_udid'] == '$P/slow-screen.trace'])")" 1
  config "# a round of the automatic cleanup that deletes needs a config file\n"
  HEALTH_LOW_FREE_GB=0 "$S/auto-cleanup" --apply --xcode-caches >"$T/out" 2>&1
  check "the automatic cleanup does not look for recordings: a round (exit 0) deletes none in a folder that you listed" \
    test "$?" = 0 -a -d "$P/slow-screen.trace" -a -f "$P/instrumentsC3D4.ktrace"
  mkdir -p "$HOME/roots/shared/x.trace"
  CLEANUP_TRACE_ROOTS=$HOME/roots/shared DERIVED_DATA_ROOT=$HOME/roots/shared "$S/dev-cleanup" --only instruments >"$T/out" 2>&1
  check "a build-folder root is never a folder for recordings too" has "$T/out" "^refused .*$HOME/roots/shared (a build-folder root"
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

# A Homebrew install: the commands that Satellites prints name the stable opt path, not the
# versioned Cellar path, so they still work after `brew upgrade`.
test_homebrew_paths() {
  new_env homebrew_paths
  local B=$T/brew K R=$HOME/roots/shared sat line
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

aclog() { echo "$HOME/Library/Logs/satellites/auto-cleanup.log"; }
aged() { # hours path... -> everything in the paths was last changed that many hours ago
  local stamp
  stamp=$(date -v-"$1"H +%Y%m%d%H%M.%S)
  shift
  find "$@" -exec touch -h -t "$stamp" {} +
}
mkroot() { mkdir -p "$1" && echo "made by satellites setup; a test wrote this" >"$1/.satellites-root"; } # the shared build folder, as setup makes it
mkmark() { echo "made by satellites ${2:-test-change}: build folder $(stat -f '%d:%i' "$1")" >"$1/.satellites-build"; } # folder [who] -> the origin file, as Satellites writes it: it names the folder by device and inode
mkbuilt() { # folder [hours] -> a build folder with the origin file, last changed so many hours ago (default: long ago)
  mkdir -p "$1/Build/Products" && echo x >"$1/Build/Products/app" && mkmark "$1"
  if [ -n "${2:-}" ]; then aged "$2" "$1"; else old "$1"; fi
}
bfkey() { (cd "$1" && pwd -P | shasum -a 256 | cut -c1-8); } # checkout -> the hash of its path, which ends the name of its build folder
hold() { # folder name [alone] -> a process that holds a shared lock on the folder, as a build of Satellites does (alone: the lock that a round takes while it looks at the folder); its pid is in $T/name.pid
  python3 -c 'import fcntl, os, sys, time
fd = os.open(sys.argv[1], os.O_RDONLY)
fcntl.flock(fd, fcntl.LOCK_EX if sys.argv[3:] else fcntl.LOCK_SH)
open(sys.argv[2], "w").write(str(os.getpid()))
time.sleep(300)' "$1" "$T/$2.pid" ${3:+alone} &
  waitfor "$T/$2.pid"
}
unhold() { kill "$(cat "$T/$1.pid")" && wait "$(cat "$T/$1.pid")" 2>/dev/null; rm -f "$T/$1.pid"; } # name -> ends the process of hold
# folder -> 0 when a round deleted the build output in a build folder: no part is left in it, and none under a hidden name; the folder itself is there, with its own origin file
PART_NAMES="Build/Intermediates.noindex Build/Products Index.noindex ModuleCache.noindex SDKStatCaches.noindex SymbolCache.noindex CompilationCache.noindex SDKExplicitPrecompiledModules"
cleaned() {
  local part
  for part in $PART_NAMES; do [ ! -e "$1/$part" ] || { echo "   $1/$part is still there" >&2; return 1; }; done
  [ -z "$(find "$1" -maxdepth 1 -name '.satellites-deleting-*')" ] && grep -q "^made by satellites [a-z-]*: build folder $(stat -f '%d:%i' "$1")$" "$1/.satellites-build"
}
# folder -> a folder as Xcode makes one in its DerivedData: its info.plist, and build output in two parts
xdd() { mkdd "$1" && mkdir -p "$1/Build/Products" && echo x >"$1/Build/Products/app"; }
mkagent() { # [mode] -> the LaunchAgent file of the automatic cleanup, as setup writes it (not loaded)
  mkdir -p "$HOME/Library/LaunchAgents" &&
    sed -e "s#__SCRIPTS__#$S#g" -e "s#__HOME__#$HOME#g" -e "s#__MODE__#${1:-no-xcode-caches}#g" -e "s#__CONFIG__#$HOME/.config/satellites/config#g" \
      -e "s#__STATE__#$HOME/.cache/satellites#g" "$S/launchd/local.satellites.auto-cleanup.plist" >"$HOME/Library/LaunchAgents/local.satellites.auto-cleanup.plist"
}
# Runs Python code with `ac`: the auto-cleanup script, loaded as a module. A test changes one of
# its readings like that (the free space of the disk), so the script holds no switch for the tests.
AC_LOAD='import importlib.machinery, importlib.util, os, sys
sys.dont_write_bytecode = True
sys.argv = [sys.argv[1]]
loader = importlib.machinery.SourceFileLoader("auto_cleanup", sys.argv[0])
ac = importlib.util.module_from_spec(importlib.util.spec_from_loader("auto_cleanup", loader))
loader.exec_module(ac)
'
ac_py() { python3 -c "$AC_LOAD$1" "$S/auto-cleanup"; }

# The origin file. Satellites writes .satellites-build into a build folder only while that folder
# is empty, and only in two commands: satellites build-folder and test-change. The file names its
# folder (device and inode), so a copy of it in another folder proves nothing. The xcodebuild of
# the build lock marks nothing: a folder that you name yourself stays yours. It locks a folder
# that has the file while xcodebuild runs there, and the cleanup keeps a locked folder.
test_build_folder_marker() {
  new_env build_folder_marker
  local R=$HOME/.derived X=$HOME/Library/Developer/Xcode/DerivedData B bg key n
  export XCODEBUILD_REAL=$STUBS/xcodebuild-real BUILD_LOCK_SLOTS=4 HEALTH_LOW_FREE_GB=0
  config "# a round that deletes needs a config file\n"
  mkdir -p "$T/My App"
  B=$(cd "$T/My App" && "$REPO/bin/satellites" build-folder 2>"$T/err")
  check "satellites build-folder exits 0" is "$?" 0
  key=$(bfkey "$T/My App")
  check "  it prints the build folder of this checkout: its name and a hash of its path, in the shared build folder" is "$B" "$R/My App-$key"
  check "  it made that folder, with the origin file in it, which names the folder: its device and inode" has "$B/.satellites-build" \
    "^made by satellites build-folder: build folder $(stat -f '%d:%i' "$B")$"
  check "  and the shared build folder, with the file of setup and test-change" has "$R/.satellites-root" "^made by satellites "
  check "  it says nothing else" [ ! -s "$T/err" ]
  mkdir -p "$T/Quiet" && mkdir -p "$R/Quiet-$(bfkey "$T/Quiet")/Build"
  (cd "$T/Quiet" && "$S/build-folder" >/dev/null 2>"$T/err")
  check "without the automatic cleanup installed, build-folder says nothing about a folder it will not clean" [ ! -s "$T/err" ]
  mkagent
  built() { mkdir -p "$1/Build/Products" && echo x >"$1/Build/Products/app"; } # folder -> build output in it, in one of the parts that a round deletes
  built "$B"
  old "$B"
  check "a second call prints the same folder" is "$(cd "$T/My App" && "$S/build-folder" 2>/dev/null)" "$B"
  check "  and gives the origin file the date of now: the folder counts as just used" [ -n "$(find "$B/.satellites-build" -mmin -5)" ]
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  so a round deletes nothing in a folder that was idle for long, and is handed out again" [ -f "$B/Build/Products/app" ]
  mkdir -p "$T/Other"
  mkdir -p "$R/Other-$(bfkey "$T/Other")/Build"
  B=$(cd "$T/Other" && "$S/build-folder" 2>"$T/err")
  check "a folder that held something before Satellites got it: build-folder prints it (exit 0)" is "$?" 0
  check "  it gets no origin file: Satellites did not see it empty" [ ! -e "$B/.satellites-build" ]
  check "  and build-folder says that the automatic cleanup will not clean it, and why" has "$T/err" \
    "^build-folder: the automatic cleanup will not clean $B: it has no .satellites-build file that Satellites wrote for it"
  # A copy of the origin file (a restore, two folders merged into one) names another folder.
  mkdir -p "$T/Copy"
  B=$R/Copy-$(bfkey "$T/Copy")
  mkdir -p "$B" && cp "$R/My App-$key/.satellites-build" "$B/" && echo "my file" >"$B/mine.txt" && old "$B"
  (cd "$T/Copy" && "$S/build-folder" >"$T/out" 2>"$T/err")
  check "a folder with a copy of another folder's origin file: build-folder says that the cleanup will not clean it" has "$T/err" \
    "^build-folder: the automatic cleanup will not clean $B: it has no .satellites-build file that Satellites wrote for it"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  and a round keeps it, however old" has "$B/mine.txt" "my file"
  # A file of that name that is there already is not ours, whatever it holds: it is never written again.
  mkdir -p "$T/Half"
  B=$R/Half-$(bfkey "$T/Half")
  mkdir -p "$B" && : >"$B/.satellites-build"
  (cd "$T/Half" && "$S/build-folder" >"$T/out" 2>"$T/err")
  check "an empty file with the name of the origin file, in a folder that holds nothing else: build-folder does not write it" [ ! -s "$B/.satellites-build" ]
  check "  it says that the cleanup will not clean the folder" has "$T/err" \
    "^build-folder: the automatic cleanup will not clean $B: it has no .satellites-build file that Satellites wrote for it"
  mkdir -p "$T/Theirs"
  B=$R/Theirs-$(bfkey "$T/Theirs")
  mkdir -p "$B" && echo "my notes, and nothing of Satellites" >"$T/notes" && ln "$T/notes" "$B/.satellites-build"
  (cd "$T/Theirs" && "$S/build-folder" >"$T/out" 2>"$T/err")
  check "a file of your own with that name, which is the folder's only entry: build-folder leaves it as it is" is "$(cat "$B/.satellites-build")" "my notes, and nothing of Satellites"
  check "  also under its other name (a hard link): nothing was written through it" is "$(cat "$T/notes")" "my notes, and nothing of Satellites"
  check "  and the folder is not one that the cleanup deletes" has "$T/err" "^build-folder: the automatic cleanup will not clean $B: it has no .satellites-build file"
  python3 -c 'import os, sys
sys.path.insert(0, sys.argv[1])
import satlib
fd = os.open(sys.argv[2], os.O_RDONLY)
try:
    satlib.write_build_mark(fd, "test")
except FileExistsError:
    sys.exit(7)' "$S/lib" "$B" 2>/dev/null
  check "the origin file is made exclusively: where a file of that name is, the write fails" is "$?" 7
  check "  and leaves that file as it is" is "$(cat "$T/notes")" "my notes, and nothing of Satellites"
  "$S/build-folder" extra >"$T/out" 2>&1
  check "build-folder takes no argument (exit 64)" is "$?" 64
  mkdir -p "$T/.dot-app"
  ln -s "$T/.dot-app" "$T/link-app"
  B=$(cd "$T/.dot-app" && "$S/build-folder" 2>/dev/null)
  check "a checkout whose name starts with a dot gets a build folder that is not hidden" is "$B" "$R/_.dot-app-$(bfkey "$T/.dot-app")"
  check "  reached through a symlink, the checkout has the same build folder" is "$(cd "$T/link-app" && "$S/build-folder" 2>/dev/null)" "$B"
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "  a round has no line for a build folder that holds nothing but its origin file: it would free nothing" hasnt "$T/out" "$B"
  built "$B" && old "$B"
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "  and sees that folder once a build wrote into it" has "$T/out" "^would-delete .* $B (build output in a build folder that Satellites made, idle [0-9.]* h: Build/Products)$"

  # A shared build folder in which the automatic cleanup deletes nothing: build-folder says so.
  # It answers for the LaunchAgent that is installed: that one reads its config file, never the variables of a shell.
  mkdir -p "$HOME/pre" "$T/Warn"
  config "DERIVED_DATA_ROOT=$HOME/pre\n"
  B=$(cd "$T/Warn" && "$S/build-folder" 2>"$T/err")
  check "in a shared build folder that was there before, without the file of setup: build-folder prints the folder, with its origin file" \
    test "$B" = "$HOME/pre/Warn-$(bfkey "$T/Warn")" -a -f "$B/.satellites-build"
  check "  and says that the automatic cleanup will not clean it, and what adopts the shared folder" has "$T/err" \
    "^build-folder: the automatic cleanup will not clean $B: nothing in $HOME/pre is cleaned: it has no .satellites-root file of Satellites (satellites setup --auto-cleanup adopts it)"
  config "# a round that deletes needs a config file\n"
  mkroot "$HOME/pre"
  B=$(cd "$T/Warn" && DERIVED_DATA_ROOT=$HOME/pre "$S/build-folder" 2>"$T/err")
  check "a DERIVED_DATA_ROOT that only this shell has, which the LaunchAgent does not see: build-folder prints the folder there (exit 0)" \
    test "$?" = 0 -a "$B" = "$HOME/pre/Warn-$(bfkey "$T/Warn")"
  check "  and says that the automatic cleanup will not clean it: its LaunchAgent looks in another folder" has "$T/err" \
    "^build-folder: the automatic cleanup will not clean $B: its LaunchAgent looks in $R, not in $HOME/pre (it reads DERIVED_DATA_ROOT from its config file $HOME/.config/satellites/config, not from this shell)"
  config "DERIVED_DATA_ROOT=$HOME/pre\n"
  (cd "$T/Warn" && "$S/build-folder" >/dev/null 2>"$T/err")
  check "  with that folder in the config file, build-folder says nothing: a round cleans it" [ ! -s "$T/err" ]
  mkdir -p "$T/wt-real/inner" && ln -s "$T/wt-real/inner" "$T/worktrees" && mkroot "$T/wt-real/cache" && mkroot "$T/cache"
  config "DERIVED_DATA_ROOT=$T/worktrees/../cache\n"
  B=$(cd "$T/Warn" && "$S/build-folder" 2>"$T/err")
  check "a DERIVED_DATA_ROOT with .. in it, behind a symlink: build-folder prints the folder that the disk resolves it to" [ "$B" -ef "$T/wt-real/cache/Warn-$(bfkey "$T/Warn")" ]
  check "  and says that nothing there is cleaned: such a path can name two folders" has "$T/err" \
    "^build-folder: the automatic cleanup will not clean $B: nothing in $T/worktrees/../cache is cleaned: its path holds \"..\""
  config "DERIVED_DATA_ROOT=$X/\n"
  B=$(cd "$T/Warn" && "$S/build-folder" 2>"$T/err")
  check "DERIVED_DATA_ROOT names Xcode's own DerivedData, with a slash at its end: build-folder writes no file of setup there" test -d "$X" -a ! -e "$X/.satellites-root"
  check "  the path that it prints has one slash before the name" is "$B" "$X/Warn-$(bfkey "$T/Warn")"
  check "  and it says why the automatic cleanup will not clean that folder" has "$T/err" \
    "^build-folder: the automatic cleanup will not clean $B: nothing in $X is cleaned: it is in Xcode's own DerivedData"
  check "    in one line" is "$(wc -l <"$T/err" | tr -d ' ')" 1
  mkagent xcode-caches
  (cd "$T/Warn" && "$S/build-folder" >/dev/null 2>"$T/err")
  check "  with the second opt-in, which clears Xcode's DerivedData by its own rule: build-folder does not say that the cleanup will not clean the folder" \
    hasnt "$T/err" "will not clean"
  check "    it says, in one line, that the folder is cleaned as a folder of Xcode once Xcode's info.plist is in it, and that Xcode's DerivedData is no shared build folder of Satellites" test \
    "$(grep -c "^build-folder: the automatic cleanup cleans $B as a folder of Xcode's DerivedData (--xcode-caches), once Xcode's info.plist is in it, and not as a build folder of Satellites: it is in Xcode's own DerivedData, which is never a shared build folder of Satellites" "$T/err")" = 1 -a "$(wc -l <"$T/err" | tr -d ' ')" = 1
  # In Xcode's DerivedData that rule alone answers: also for a folder that held something before, where only this shell names Xcode's DerivedData.
  mkdir -p "$T/Held" && mkdir -p "$X/Held-$(bfkey "$T/Held")/Build"
  config "# a round that deletes needs a config file\n"
  B=$(cd "$T/Held" && DERIVED_DATA_ROOT=$X "$S/build-folder" 2>"$T/err")
  check "    for a folder there that held something before, and that only this shell names: the same line, with no other reason" test \
    "$(grep -c "^build-folder: the automatic cleanup cleans $B as a folder of Xcode's DerivedData (--xcode-caches), once Xcode's info.plist is in it, and not as a build folder of Satellites: it is in Xcode's own DerivedData, which is never a shared build folder of Satellites" "$T/err")" = 1 -a "$(wc -l <"$T/err" | tr -d ' ')" = 1
  # A folder inside Xcode's DerivedData, and a symlink that leads into it, are no shared build folder either.
  mkdir -p "$X/shared" && ln -s "$X/shared" "$HOME/dd-link"
  for n in "$X/shared" "$HOME/dd-link"; do
    config "DERIVED_DATA_ROOT=$n\n"
    B=$(cd "$T/Warn" && "$S/build-folder" 2>"$T/err")
    check "DERIVED_DATA_ROOT=$n, with the second opt-in: build-folder says that nothing in it is cleaned, as it is in Xcode's own DerivedData, in one line" test \
      "$(grep -c "^build-folder: the automatic cleanup will not clean $B: nothing in $n is cleaned: it is in Xcode's own DerivedData, which is never a shared build folder of Satellites" "$T/err")" = 1 -a "$(wc -l <"$T/err" | tr -d ' ')" = 1
    check "  it does not say that the folder is cleaned as a folder of Xcode: the second opt-in looks at the folders directly in Xcode's DerivedData, and at none deeper in it" hasnt "$T/err" "cleans $B"
    check "  and writes no file of setup there" [ ! -e "$X/shared/.satellites-root" ]
  done
  # The option is the one of the job that launchd has loaded. Where launchctl does not show it, build-folder does not guess.
  echo local.satellites.auto-cleanup >>"$STUB_STATE/loaded" # loaded, and launchctl shows no arguments for it
  config "DERIVED_DATA_ROOT=$X\n"
  B=$(cd "$T/Warn" && "$S/build-folder" 2>"$T/err")
  check "a loaded job whose option launchctl does not show, and a build folder in Xcode's DerivedData: build-folder says that it is unknown whether the cleanup deletes it" \
    has "$T/err" "^build-folder: it is unknown whether the automatic cleanup cleans $B as a folder of Xcode's DerivedData (launchctl does not show the option of its loaded job)"
  mkdir -p "$STUB_STATE/jobs" && printf '%s\n' "$S/auto-cleanup" --apply --no-xcode-caches >"$STUB_STATE/jobs/local.satellites.auto-cleanup"
  (cd "$T/Warn" && "$S/build-folder" >/dev/null 2>"$T/err")
  check "a loaded job that runs without Xcode's caches, while its file has them (a reload that failed): build-folder answers for the loaded job" \
    has "$T/err" "^build-folder: the automatic cleanup will not clean $B: nothing in $X is cleaned: it is in Xcode's own DerivedData"
  mkagent
  printf '%s\n' "$S/auto-cleanup" --apply --xcode-caches >"$STUB_STATE/jobs/local.satellites.auto-cleanup"
  (cd "$T/Warn" && "$S/build-folder" >/dev/null 2>"$T/err")
  check "  and the other way round (the file without them, the loaded job with them): it does not say that the cleanup will not clean the folder" test \
    "$(grep -c "will not clean" "$T/err")" = 0 -a "$(grep -c "^build-folder: the automatic cleanup cleans $B as a folder of Xcode's DerivedData (--xcode-caches), once Xcode's info.plist is in it" "$T/err")" = 1
  : >"$STUB_STATE/loaded" && rm -f "$STUB_STATE/jobs/local.satellites.auto-cleanup" "$HOME/dd-link"
  # With the second opt-in a round deletes folders directly in Xcode's DerivedData, and none while a symlink leads to
  # that folder (it was moved to another disk): build-folder does not say then that the folder goes.
  mkagent xcode-caches
  mv "$X" "$T/dd-moved" && ln -s "$T/dd-moved" "$X"
  config "DERIVED_DATA_ROOT=$X\n"
  B=$(cd "$T/Warn" && "$S/build-folder" 2>"$T/err")
  check "Xcode's DerivedData is a symlink, and the shared build folder, with the second opt-in: build-folder says that the cleanup will not clean the folder, and why" has "$T/err" \
    "^build-folder: the automatic cleanup will not clean $B: nothing in $X is cleaned: it is not a real folder, or a symlink leads to it ($T/dd-moved)\. satellites cleanup lists it\.$"
  check "  in one line" is "$(wc -l <"$T/err" | tr -d ' ')" 1
  rm "$X" && mv "$T/dd-moved" "$X"
  mkagent
  config "# a round that deletes needs a config file\n"

  # The xcodebuild of the build lock marks nothing.
  "$S/xcodebuild-lock" build -scheme App -derivedDataPath "$R/mine" >"$T/out" 2>&1
  check "xcodebuild through the build lock, with a build folder that you name yourself, directly in the shared build folder: it runs (exit 0)" is "$?" 0
  check "  with its arguments as they were" has "$STUB_STATE/calls" "xcodebuild-real build -scheme App -derivedDataPath $R/mine$"
  check "  the build lock makes no folder there, and no origin file: the folder is yours, and is not cleaned" [ ! -e "$R/mine" ]
  mkdir -p "$R/empty"
  "$S/xcodebuild-lock" -resolvePackageDependencies -derivedDataPath "$R/empty" >"$T/out" 2>&1
  check "  nor does an empty folder of yours get an origin file" [ -z "$(ls -A "$R/empty")" ]

  # In use: xcodebuild through the build lock holds a lock on a folder that has the origin file,
  # however its path is written, and the cleanup keeps a locked folder.
  B=$(cd "$T/My App" && "$S/build-folder" 2>/dev/null)
  STUB_HOLD=$T/release "$S/xcodebuild-lock" build -scheme Long -derivedDataPath "$B//" >"$T/bg" 2>&1 &
  bg=$!
  waitfor "$STUB_STATE/calls" "xcodebuild-real build -scheme Long"
  old "$B"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "while xcodebuild runs in a build folder of Satellites, the cleanup keeps it, however old its files are" [ -f "$B/Build/Products/app" ]
  touch "$T/release"
  wait "$bg"
  old "$B"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "once xcodebuild has ended, and the folder is idle again, a round deletes the build output in it" [ ! -e "$B/Build/Products" ]
  # A build that kept the path, and does not ask build-folder again, still builds in a folder that is cleaned: the folder is the same one.
  check "  the folder itself is still there, with its origin file" cleaned "$B"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  a later round has no line for it: nothing is left in it that a round deletes" test -d "$B" -a "$(grep -c "$B" "$T/out")" = 0
  "$S/xcodebuild-lock" build -scheme Again -derivedDataPath "$B" >"$T/out" 2>&1
  built "$B" && old "$B" # what that build wrote, long ago
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  a build that named the path again wrote into it: once that is idle, a round deletes it too" has "$T/out" "^deleted .* $B (build output in a build folder that Satellites made, idle [0-9.]* h: Build/Products)$"
  check "    and leaves the folder again" cleaned "$B"
  "$S/dev-cleanup" --only derived-data >"$T/out" 2>&1
  check "  satellites cleanup offers nothing for what is left of it, an empty Build folder and the origin file: that is no build output by its rules" has "$T/out" "^keep .* $B (not Xcode DerivedData"

  # A round holds the lock of a folder alone while it looks at it. A build that asks for the folder then gives the
  # origin file the date of now before it waits for that lock: the round reads the date again before it moves the folder away.
  mkdir -p "$T/Waits"
  B=$(cd "$T/Waits" && "$S/build-folder" 2>/dev/null)
  old "$B"
  hold "$B" look alone
  (cd "$T/Waits" && "$S/build-folder" >"$T/waits-out" 2>&1) &
  bg=$!
  n=0
  until [ -n "$(find "$B/.satellites-build" -mmin -5)" ] || [ "$n" -ge 100 ]; do sleep 0.1 && n=$((n + 1)); done
  check "while a round holds the lock of a build folder, build-folder gives the origin file the date of now before it waits for the lock" \
    [ -n "$(find "$B/.satellites-build" -mmin -5)" ]
  check "  and waits for the lock" alive "$bg"
  unhold look
  wait "$bg"
  check "  once the lock is free, it prints the folder (exit 0)" test "$?" = 0 -a "$(cat "$T/waits-out")" = "$B"
  # Both together: a round whose look at the folder takes seconds, and a build that asks for the folder meanwhile.
  built "$B" && old "$B"
  SLOW=$(stat -f %i "$B") LOOKING=$T/looking ac_py 'import time
real = ac.look
def slow(fd, *more):
    out = real(fd, *more)
    if os.fstat(fd).st_ino == int(os.environ["SLOW"]):
        with open(os.environ["LOOKING"], "w") as f:
            f.write("the round looks at the folder\n")
        time.sleep(3)
    return out
ac.look = slow
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1 &
  bg=$!
  waitfor "$T/looking"
  check "a build that asks for its folder while a round looks at that folder gets it (exit 0)" is "$(cd "$T/Waits" && "$S/build-folder" 2>/dev/null)" "$B"
  wait "$bg"
  check "  with all that was in it: the round saw that the folder was handed out, and deleted nothing in it" [ -f "$B/Build/Products/app" ]

  # test-change: its build folder gets the origin file, and stays locked until test-change ends.
  mkdir -p "$T/app/bin"
  ln -s "$STUBS/xcodebuild-real" "$T/app/bin/xcodebuild"
  (cd "$T/app" && PATH="$T/app/bin:$PATH" STUB_HOLD=$T/release2 "$S/test-change" --sim "$OTHER" --scheme App --no-build >"$T/tc" 2>&1) &
  bg=$!
  waitfor "$STUB_STATE/calls" "xcodebuild-real test-without-building"
  B=$R/app-$(bfkey "$T/app")
  check "test-change puts the origin file in the build folder that it makes" has "$B/.satellites-build" \
    "^made by satellites test-change: build folder $(stat -f '%d:%i' "$B")$"
  old "$B"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  while test-change runs, the cleanup keeps that folder" [ -d "$B/test-change-runs" ]
  touch "$T/release2"
  wait "$bg"
  check "  test-change passes (exit 0)" is "$?" 0
  mkdir -p "$T/given/Build"
  (cd "$T/app" && PATH="$T/app/bin:$PATH" "$S/test-change" --sim "$OTHER" --scheme App --no-build --derived-data "$T/given" >"$T/tc" 2>&1)
  check "a build folder that held something before test-change got it gets no origin file" [ ! -e "$T/given/.satellites-build" ]
  (cd "$T/app" && PATH="$T/app/bin:$PATH" "$S/test-change" --sim "$OTHER" --scheme App --no-build --derived-data "$T/named" >"$T/tc" 2>&1)
  check "a build folder that you name yourself (--derived-data), which was not there: test-change runs in it (exit 0)" test "$?" = 0 -a -d "$T/named/test-change-runs"
  check "  and writes no origin file there: nothing says that such a folder is cleaned" [ ! -e "$T/named/.satellites-build" ]
  unset XCODEBUILD_REAL BUILD_LOCK_SLOTS HEALTH_LOW_FREE_GB
}

# One round. Without --apply it only says what it would delete. With --apply it deletes the
# build output (the listed parts: auto_cleanup_parts) in build folders with the origin file, in
# which nothing changed for 72 hours, and nothing else: nothing in a folder without that file or
# with a copy of it, no symlink, no archive, nothing in use, and never the build folder itself.
test_auto_cleanup_folders() {
  new_env auto_cleanup_folders
  local R=$HOME/.derived E=$T/elsewhere before d n holder
  tree() { find "$HOME/.derived" "$E" "$HOME/.Trash" 2>/dev/null | LC_ALL=C sort; }
  export HEALTH_LOW_FREE_GB=0
  config "# a round that deletes needs a config file\n"
  mkroot "$R"
  mkdir -p "$E/outside" "$E/shut"
  for d in old open archive Release.xcarchive; do mkbuilt "$R/$d"; done
  cp -Rp "$R/old" "$R/copied" # a copy of a build folder: its origin file names the other folder
  mkbuilt "$R/fresh" 10
  mkbuilt "$R/three-days" 71
  mkdir -p "$R/unmarked/Build" "$R/notes" "$R/old/Build/Products/deep/er" "$R/archive/Build/Products/MyApp.xcarchive" "$R/forged/Build" "$R/old/Build/Products/ro/inner" \
    "$R/old/Logs" "$R/old/SourcePackages/artifacts" "$R/old/test-change-runs/run-1"
  echo "a log" >"$R/old/Logs/build.log" && echo "kept" >"$R/old/SourcePackages/artifacts/a" && echo complete >"$R/old/test-change-runs/run-1/.satellites-run" && echo "top" >"$R/old/top.txt"
  echo "my only copy" >"$R/notes/plan.txt"
  echo "not from satellites" >"$R/forged/.satellites-build" # a file of that name with other words proves nothing
  echo "outside" >"$E/outside/keep.txt"
  mkbuilt "$E/target"
  ln -s "$E/target" "$R/link"                    # a symlink in the shared build folder
  ln -s "$E/outside" "$R/old/Build/Products/out"          # a symlink inside a part that goes
  ln -s "$E/shut" "$R/old/Build/Products/shut"            # one to a folder that cannot be opened
  ln -s nothing-here "$R/old/Build/Products/dangling"
  echo x >"$R/old/Build/Products/deep/er/read-only" && chmod 444 "$R/old/Build/Products/deep/er/read-only"
  echo x >"$R/old/Build/Products/ro/inner/f" && chmod 555 "$R/old/Build/Products/ro/inner" "$R/old/Build/Products/ro" # folders without write permission, as some package tools leave them
  mkfifo "$R/old/Build/Products/pipe"
  chmod 000 "$E/shut"
  old "$R/unmarked" "$R/notes" "$R/old" "$R/archive" "$R/forged" "$R/copied"
  hold "$R/open" open
  before=$(tree)
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "a round without --apply exits 0" is "$?" 0
  check "  it names the idle build folder that it would delete, with its size and its idle time" has "$T/out" \
    "^would-delete  *[0-9.]*GB $R/old (build output in a build folder that Satellites made, idle [0-9.]* h: Build/Products)$"
  check "  and nothing else" is "$(grep -c '^would-delete ' "$T/out")" 1
  check "  it says why a folder with an Xcode archive in a part stays" has "$T/out" "^kept  *$R/archive (it holds an Xcode archive (Build/Products/MyApp.xcarchive): no part of this build folder goes while that is there)$"
  check "  and why a folder that is one stays" has "$T/out" "^kept  *$R/Release.xcarchive (it is an Xcode archive, by its name)$"
  check "  the last line: what it would delete, the free space, that nothing was deleted, and the command that deletes it (with the setting that this shell gave the round)" has "$T/out" \
    "^done: would delete 1 item, [0-9.]* GB by size; [0-9.]* GB free\. Nothing was deleted\. This deletes it: HEALTH_LOW_FREE_GB=0 $SAT_BIN auto-cleanup --apply --no-xcode-caches$"
  check "  nothing changed on the disk" is "$(tree)" "$before"
  check "  and no log was written: a round that deletes nothing writes none" [ ! -e "$(aclog)" ]
  "$S/auto-cleanup" --dry-run >"$T/out" 2>&1
  check "--dry-run is the same round" has "$T/out" "^done: would delete 1 item"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a round with --apply exits 0" is "$?" 0
  check "it deleted the build output in the build folder that Satellites made, idle for more than 72 hours, also the folders in it without write permission" [ ! -e "$R/old/Build/Products" ]
  check "  the build folder itself is still there, with its origin file: a build that kept the path gets a folder that is cleaned again" cleaned "$R/old"
  check "  and so is everything else in it: its logs, its packages, the results of test-change, a file at its top" test \
    "$(cat "$R/old/Logs/build.log" "$R/old/SourcePackages/artifacts/a" "$R/old/test-change-runs/run-1/.satellites-run" "$R/old/top.txt" | tr '\n' ' ')" = "a log kept complete top "
  check "  what a symlink inside it pointed to is still there" has "$E/outside/keep.txt" "outside"
  check "a folder without the origin file is never touched, however old" [ -d "$R/unmarked/Build" ]
  check "  nor one that is not build output" has "$R/notes/plan.txt" "my only copy"
  check "  nor one whose file of that name holds other words" [ -d "$R/forged/Build" ]
  check "  nor a copy of a build folder, whose origin file names the other folder" [ -d "$R/copied/Build/Products" ]
  check "a build folder that changed 10 hours ago is kept" [ -d "$R/fresh/Build/Products" ]
  check "  and one that changed 71 hours ago" [ -d "$R/three-days/Build/Products" ]
  check "a build folder that is locked is kept: in use" [ -d "$R/open/Build/Products" ]
  check "a build folder that holds an Xcode archive in a part keeps that part, and every other one" [ -f "$R/archive/Build/Products/app" ] && check "  (the archive)" [ -d "$R/archive/Build/Products/MyApp.xcarchive" ]
  check "  and so is one that is an Xcode archive, by its name" [ -d "$R/Release.xcarchive/Build/Products" ]
  check "a symlink in the shared build folder is never followed" test -L "$R/link" -a -d "$E/target/Build/Products"
  check "nothing else is gone, and nothing is new: no hidden folder is left, and nothing is in the Trash" is \
    "$(tree)" "$(printf '%s\n' "$before" | grep -v "^$R/old/Build/Products")"
  check "one line for the deleted folder, with its size" has "$T/out" "^deleted  *[0-9.]*GB $R/old (build output in a build folder that Satellites made, idle [0-9.]* h: Build/Products)$"
  check "  the last line: what was deleted, and the free space" has "$T/out" "^done: deleted 1 item, [0-9.]* GB by size; [0-9.]* GB free\.$"
  check "the log holds the lines, each with its time" has "$(aclog)" "^20[0-9-]* [0-9:]* deleted  *[0-9.]*GB $R/old "
  check "  it starts with the Satellites first line" is "$(head -1 "$(aclog)")" "# Satellites log file. Satellites may move it to <name>.1 when it is large."
  unhold open
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "once nothing holds the lock, the next round deletes the build output in that folder" cleaned "$R/open"

  # In use: a process that has a file open in a build folder of Satellites, or names it, keeps it, as it keeps a folder of Xcode.
  mkbuilt "$R/reader"
  (exec 3<"$R/reader/Build/Products/app"; echo open >"$T/held"; exec sleep 120) & # a reader: it holds no lock, and the dates of the files stay old
  holder=$!
  waitfor "$T/held"
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "a build folder of Satellites in which a process has a file open: a round without --apply does not name it" hasnt "$T/out" "^would-delete .* $R/reader "
  check "  it says why the folder stays" has "$T/out" "^kept  *$R/reader (a process has a file open in it, or names it)$"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  a round with --apply keeps it, however old its files are" [ -f "$R/reader/Build/Products/app" ]
  kill "$holder"
  wait "$holder" 2>/dev/null
  ac_py 'def broken(*a, **k):
    raise ac.satlib.ScanFailed("process scan failed: a test")
ac.satlib.InUse = broken
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "when the look at the open files and the processes cannot be made: the round ends with exit 1" is "$?" 1
  check "  the folder is kept" [ -f "$R/reader/Build/Products/app" ]
  check "  a line that starts with failed says so" has "$T/out" "^failed  *build folders that Satellites made (ScanFailed: process scan failed: a test"
  check "  and the log has it" has "$(aclog)" " failed  *build folders that Satellites made (ScanFailed"
  # The date of the origin file is read first: a folder that was handed out since then is no candidate,
  # so the round takes no lock on it, and does not read it.
  mkbuilt "$R/handed" && touch "$R/handed/.satellites-build"
  mkbuilt "$R/idle-now"
  ac_py 'import fcntl
touched = []
def spy(real, kind):
    def call(fd, *a):
        touched.append(kind + " " + os.path.basename(fcntl.fcntl(fd, fcntl.F_GETPATH, bytes(1024)).split(b"\0")[0].decode()))
        return real(fd, *a)
    return call
ac.fcntl.flock, ac.look = spy(ac.fcntl.flock, "lock"), spy(ac.look, "read")
rc = ac.main([])
print("touched:", *sorted(set(touched)))
sys.exit(rc)' >"$T/out" 2>&1
  check "a round locks and reads a folder that is idle by the date of its origin file" has "$T/out" "^touched: .*lock idle-now.*read idle-now"
  check "  not one that was handed out since, though every other file in it is old: no lock is held on a folder that is no candidate" hasnt "$T/out" "^touched: .* handed"
  # A build that asks for the folder while the round looks at it waits for the lock, and the origin file has the
  # date of now by then (build_folder_marker): the round reads that date again right before it moves the folder away.
  mkbuilt "$R/asked-late"
  ac_py 'real = ac.Round.in_use
def late(self, path, *folder):
    used = real(self, path, *folder)
    if path.endswith("asked-late"):
        os.utime(os.path.join(path, ".satellites-build"))
    return used
ac.Round.in_use = late
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "a folder whose origin file got the date of now while the round looked at it (a build waits for its lock): the round keeps it" [ -f "$R/asked-late/Build/Products/app" ]
  check "  the folders that nobody uses went in that round" test ! -e "$R/reader/Build/Products" -a ! -e "$R/idle-now/Build/Products"

  # While less than the LOW-DISK line of satellites health is free: 6 hours, the oldest first.
  mkbuilt "$R/two-hours" 2
  HEALTH_LOW_FREE_GB=99999999 "$S/auto-cleanup" >"$T/out" 2>&1
  check "below the LOW-DISK line a round would delete what was idle 6 hours, the oldest first; never what changed 2 hours ago" is \
    "$(sed -n "s|^would-delete .* $R/\([a-z-]*\) (.*|\1|p" "$T/out" | tr '\n' ' ')" "three-days fresh "
  check "  each of those lines says that it holds only while the disk stays that full: a round frees space as it goes" is \
    "$(grep -c "^would-delete .* (build output in a build folder that Satellites made, idle [0-9.]* h; only while less is free than the LOW-DISK line: the oldest first, until enough is free: Build/Products)$" "$T/out")" 2
  check "  and the last line counts them apart" has "$T/out" "^done: would delete 2 items (2 of them only while the disk is nearly full), "
  HEALTH_LOW_FREE_GB=1 ac_py 'low = [True]
ac.free_bytes = lambda path: 0 if low[0] else 10 ** 15
real = ac.remove_tree
def then_enough(*a):
    real(*a)
    low[0] = False
ac.remove_tree = then_enough
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "with --apply the oldest one goes; once enough is free again, the next one stays" test ! -e "$R/three-days/Build/Products" -a -d "$R/fresh/Build/Products"
  check "  its line says which rule deleted it" has "$T/out" "^deleted .* $R/three-days (build output in a build folder that Satellites made, idle [0-9.]* h; less is free than the LOW-DISK line: Build/Products)$"
  HEALTH_LOW_FREE_GB=99999999 "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "far below the line: everything idle 6 hours goes, and the folder that changed 2 hours ago stays" test ! -e "$R/fresh/Build/Products" -a -d "$R/two-hours/Build/Products"

  # The listed parts only: nothing else goes from inside a build folder, whether its parts stay or go.
  local L=$R/two-hours/Logs/Test U=$R/two-hours/test-change-runs
  mkdir -p "$L/old.xcresult/Data" "$U/run-1"
  echo complete >"$U/run-1/.satellites-run"
  old "$L/old.xcresult" "$U/run-1"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a round deletes the listed parts only: an old test result in the logs of a build folder is kept" [ -d "$L/old.xcresult/Data" ]
  check "  and so is a finished test-change run" [ -f "$U/run-1/.satellites-run" ]

  # A delete that dies halfway leaves the part under its hidden name, in its own build folder: the next round finishes it.
  mkbuilt "$R/dies"
  ac_py 'real = ac.os.unlink
def dies(name, *a, **k):
    if name == "app":
        raise OSError(5, "a test stops the delete here")
    real(name, *a, **k)
ac.os.unlink = dies
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "a delete that dies halfway: the round ends with exit 1" is "$?" 1
  d=$(ls -d "$R"/dies/.satellites-deleting-part-*)
  check "  the part is left under its hidden name, at the top of its own build folder" test -f "$d/app" -a "$(printf '%s' "${d##*/}" | grep -c '^\.satellites-deleting-part-[0-9a-f]\{16\}$')" = 1
  check "  a line that starts with failed says so, and names the part that it was" has "$T/out" "^failed  *$d (was Build/Products: it could not be removed ("
  check "  the last line counts it" has "$T/out" "^done: deleted 0 items, [0-9.]* GB by size; [0-9.]* GB free\. 1 failed "
  check "  the log ends with both lines" is "$(tail -2 "$(aclog)" | grep -c " failed  *$d \| done: deleted 0 items.* 1 failed ")" 2
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "  a round without --apply names what is left, with its size" has "$T/out" "^would-delete  *[0-9.]*GB $d (the rest of a delete that an earlier round began)$"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  the next round removes it (exit 0)" test "$?" = 0 -a ! -e "$d"
  check "  and its line has the size too" has "$T/out" "^deleted  *[0-9.]*GB $d (the rest of a delete that an earlier round began)$"
  # What an earlier round left under a hidden name is looked at like any part before it goes: a lock that another round
  # holds on it, an Xcode archive that is in it now, or a file that is open in its build folder keeps it, and the round
  # says so. It is never removed then.
  mkbuilt "$R/rests"
  d=$R/rests/.satellites-deleting-part-00000000000000
  for n in aa bb cc; do mkdir -p "$d$n/Debug" && echo x >"$d$n/Debug/app"; done
  mkdir -p "${d}bb/New.xcarchive" && old "$R/rests"
  hold "${d}aa" rest alone
  (exec 3<"${d}cc/Debug/app"; echo open >"$T/held-rest"; exec sleep 120) &
  holder=$!
  waitfor "$T/held-rest"
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "the rest of a delete that another round has locked, that holds an Xcode archive now, or in whose build folder a file is open: a round without --apply names none of them" \
    is "$(grep -c "^would-delete .* ${d}[abc]* " "$T/out")" 0
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  a round with --apply removes none of them" test -f "${d}aa/Debug/app" -a -d "${d}bb/New.xcarchive" -a -f "${d}cc/Debug/app"
  check "  it says why the locked one stays" has "$T/out" "^kept  *${d}aa (the rest of a delete that an earlier round began: it is locked: another round removes it now)$"
  check "  and the one with the archive, for a person to look at" has "$T/out" "^kept  *${d}bb (the rest of a delete that an earlier round began: it holds an Xcode archive (New.xcarchive)\. Look at it, and delete it by hand)$"
  check "  and the one with the open file" has "$T/out" "^kept  *${d}cc (the rest of a delete that an earlier round began: a process has a file open in it, or names it)$"
  unhold rest
  kill "$holder"
  wait "$holder" 2>/dev/null
  rmdir "${d}bb/New.xcarchive"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  once nothing holds them, the next round removes them" test -z "$(ls -d "$d"?? 2>/dev/null)" -a -d "$R/rests"
  # A hidden name alone proves nothing. A rest is finished only directly in a build folder. A folder with the hidden
  # name of version 0.2.0, which renamed whole build folders, is named, and never deleted.
  mkdir -p "$R/.satellites-deleting-0123456789abcdef/Build/Products" "$R/.satellites-deleting-short" "$R/.hidden/Build" "$E/away" \
    "$R/.satellites-deleting-part-0123456789abcdef" "$R/unmarked/.satellites-deleting-part-0123456789abcdef"
  echo "mine" >"$R/.satellites-deleting-0123456789abcdef/Build/Products/f"
  echo "mine" >"$R/.satellites-deleting-part-0123456789abcdef/f" && echo "mine" >"$R/unmarked/.satellites-deleting-part-0123456789abcdef/f"
  mkmark "$R/.satellites-deleting-0123456789abcdef" auto-cleanup # as version 0.2.0 left a build folder that it began to delete: with its own origin file
  ln -s "$E/away" "$R/.satellites-deleting-00000000000000ff"
  old "$R/.hidden" "$R/.satellites-deleting-0123456789abcdef" "$R/.satellites-deleting-part-0123456789abcdef" "$R/unmarked"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a folder with the hidden name that version 0.2.0 gave a whole build folder: a round never deletes it, or anything in it" has "$R/.satellites-deleting-0123456789abcdef/Build/Products/f" "mine"
  check "  it names the folder, for a person to look at" has "$T/out" \
    "^kept  *$R/.satellites-deleting-0123456789abcdef (it has the name of a delete that version 0\.2\.0 began, of a whole folder: a round deletes parts of a build folder only, and finishes no such delete\. Look at it, and delete it by hand)$"
  check "a folder with the hidden name of a part that is not directly in a build folder (in the shared build folder itself, in a folder without the origin file) stays" \
    test -f "$R/.satellites-deleting-part-0123456789abcdef/f" -a -f "$R/unmarked/.satellites-deleting-part-0123456789abcdef/f"
  check "  a symlink with such a name is never followed, and any other hidden folder stays" \
    test -d "$E/away" -a -d "$R/.satellites-deleting-short" -a -d "$R/.hidden/Build"

  # The log is never opened through a symlink; what a round deletes must be written down.
  mkbuilt "$R/next"
  mv "$(aclog)" "$T/log-aside" && ln -s "$T/victim" "$(aclog)"
  "$S/auto-cleanup" --apply >"$T/out" 2>"$T/err"
  check "a log that is a symlink: the round ends before it deletes (exit 1)" is "$?" 1
  check "  it says so" has "$T/err" "^satellites auto-cleanup: cannot write the log $(aclog) "
  check "  nothing was written through the symlink" [ ! -e "$T/victim" ]
  check "  nothing was deleted" [ -d "$R/next/Build/Products" ]
  "$S/auto-cleanup" --check >"$T/out" 2>&1
  check "  --check says the same before a round runs (exit 1: it is no bad setting): setup then installs no LaunchAgent" is "$?" 1
  check "  with the reason" has "$T/out" "^satellites auto-cleanup: the log $(aclog) cannot be written (it is not a file of yours, or it is a symlink)$"
  rm "$(aclog)" && mv "$T/log-aside" "$(aclog)"
  mv "$HOME/Library/Logs" "$T/logs-moved" && ln -s "$T/logs-moved" "$HOME/Library/Logs"
  "$S/auto-cleanup" --apply >"$T/out" 2>"$T/err"
  check "a log in a folder that a symlink leads to: the round ends before it deletes (exit 1)" is "$?" 1
  check "  nothing was deleted" [ -d "$R/next/Build/Products" ]
  check "  and no line went through the symlink" hasnt "$T/logs-moved/satellites/auto-cleanup.log" "$R/next "
  rm "$HOME/Library/Logs" && mv "$T/logs-moved" "$HOME/Library/Logs"
  # A full disk takes no line of the log. The round deletes all the same: that frees the space.
  ac_py 'import errno
real = ac.os.open
def full(path, *a, **k):
    if path == ac.LOG:
        raise OSError(errno.ENOSPC, "No space left on device")
    return real(path, *a, **k)
ac.os.open = full
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>"$T/err"
  check "a log that cannot be opened on a full disk: the round still deletes (and exits 1)" test "$?" = 1 -a ! -e "$R/next/Build/Products"
  check "  it says how many of its lines the log did not take" has "$T/err" "^satellites auto-cleanup: [0-9]* line(s) of this round could not be written to the log "

  # Where a round deletes nothing, it says why.
  mkbuilt "$R/next"
  rm "$R/.satellites-root"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a shared build folder without the file of setup: nothing in it is deleted" [ -d "$R/next/Build/Products" ]
  check "  the round says so, and what adopts the folder" has "$T/out" \
    "^kept  *$R (nothing in it is cleaned: it has no .satellites-root file of Satellites (satellites setup --auto-cleanup adopts it))$"
  mkroot "$R"
  mkdir -p "$T/place" && ln -s "$T/place" "$HOME/via" && mkroot "$HOME/via/derived" && mkbuilt "$HOME/via/derived/app"
  DERIVED_DATA_ROOT=$HOME/via/derived "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a shared build folder that a symlink leads to (a folder above it is one): nothing in it is deleted" [ -d "$T/place/derived/app/Build/Products" ]
  check "  the round says why" has "$T/out" "^kept  *$HOME/via/derived (nothing in it is cleaned: it is not a real folder, or a symlink leads to it ($T/place/derived))$"
  mkdir -p "$T/wt-real/inner" && ln -s "$T/wt-real/inner" "$T/worktrees" && mkroot "$T/wt-real/cache" && mkroot "$T/cache"
  mkbuilt "$T/wt-real/cache/app" && mkbuilt "$T/cache/app"
  DERIVED_DATA_ROOT=$T/worktrees/../cache "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a DERIVED_DATA_ROOT with .. in it, behind a symlink: the disk resolves it to one folder, its text names another. Nothing is deleted in either" \
    test -d "$T/wt-real/cache/app/Build/Products" -a -d "$T/cache/app/Build/Products"
  check "  the round says why" has "$T/out" "^kept  *$T/worktrees/../cache (nothing in it is cleaned: its path holds \"..\""
  mkroot "$HOME/Developer" && mkbuilt "$HOME/Developer/app"
  DERIVED_DATA_ROOT=$HOME/Developer/ "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a broad folder as the shared build folder: nothing in it is deleted, also with the file of setup in it" [ -d "$HOME/Developer/app/Build/Products" ]
  check "  the round says why" has "$T/out" "^kept  *$HOME/Developer (nothing in it is cleaned: it is your home folder, a folder above it, or a broad folder)$"

  # A shared build folder that is moved away while a round looks at it (a rename, a backup). What the round holds
  # open is that folder, at its new place: before it moves a folder away, and before it removes the rest of a
  # delete, it asks whether the path of the shared build folder still names the folder that it opened.
  moved() { # one round with --apply in the shared build folder $T/moves, which is renamed to $T/moved after the look at its first folder
    DERIVED_DATA_ROOT=$HOME/moves ASIDE=$HOME/moved ac_py 'real = ac.Round.in_use
def then_moved(self, path, *folder):
    used = real(self, path, *folder)
    if not os.path.lexists(os.environ["ASIDE"]):
        os.rename(os.environ["DERIVED_DATA_ROOT"], os.environ["ASIDE"])
    return used
ac.Round.in_use = then_moved
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  }
  mkroot "$HOME/moves" && mkbuilt "$HOME/moves/app-a" && mkbuilt "$HOME/moves/app-b"
  moved
  check "a shared build folder that is moved away while a round looks at it: the round ends with exit 1" is "$?" 1
  check "  it deletes nothing in the folder at its new place" test -f "$HOME/moved/app-a/Build/Products/app" -a -f "$HOME/moved/app-b/Build/Products/app"
  check "  and leaves nothing there under a hidden name" [ -z "$(ls -d "$HOME/moved"/.satellites-deleting-* 2>/dev/null)" ]
  check "  a line that starts with failed says that the folder is no longer the one that the round opened" has "$T/out" \
    "^failed  *build folders that Satellites made (.*$HOME/moves is not the folder that this round opened"
  mv "$HOME/moved" "$HOME/moves" && mv "$HOME/moves/app-a/Build/Products" "$HOME/moves/app-a/.satellites-deleting-part-00000000000000ab"
  moved
  check "  the rest of a delete, in a shared build folder that is moved away meanwhile: it is not removed either (exit 1)" \
    test "$?" = 1 -a -f "$HOME/moved/app-a/.satellites-deleting-part-00000000000000ab/app"

  # A round that deletes needs the config file: without it, nothing says which simulators are protected.
  mv "$HOME/.config/satellites/config" "$T/config-aside"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a round with --apply and no config file deletes nothing (exit 64)" test "$?" = 64 -a -d "$R/next/Build/Products"
  check "  it says why" has "$T/out" "^satellites auto-cleanup: there is no config file ($HOME/.config/satellites/config)"
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "  a round without --apply still shows what would go" has "$T/out" "^would-delete .* $R/next (build output in a build folder that Satellites made"
  mv "$T/config-aside" "$HOME/.config/satellites/config"
  for d in "--bogus" "--apply --dry-run" "--xcode-caches --no-xcode-caches"; do
    # shellcheck disable=SC2086 # the options
    "$S/auto-cleanup" $d >"$T/out" 2>&1
    check "auto-cleanup $d: exit 64" is "$?" 64
  done
  PROTECTED_SIMS=not-a-udid "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a PROTECTED_SIMS that cannot be read stops the round before anything (exit 64)" is "$?" 64
  check "  the message starts with the command that was run" has "$T/out" "^satellites auto-cleanup: PROTECTED_SIMS holds"
  CLEANUP_SIM_IDLE_DAYS=soon "$S/auto-cleanup" --check >"$T/out" 2>&1
  check "--check with a bad setting of job-sim delete, which a round runs: exit 64" is "$?" 64
  check "  it names the setting" has "$T/out" "^satellites auto-cleanup: CLEANUP_SIM_IDLE_DAYS must be a number"
  "$S/auto-cleanup" --check >"$T/out" 2>&1
  check "--check with settings that are right, and a log that can be written: exit 0" is "$?" 0

  # A build folder keeps its mode: a round changes nothing about the folder itself.
  mkbuilt "$R/private" && mkbuilt "$R/group" && chmod 700 "$R/private" && chmod 775 "$R/group"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a build folder that only you could open (mode 700) is deleted like any other" cleaned "$R/private"
  check "  the folder has that mode after the round too" is "$(stat -f %Lp "$R/private")" 700
  check "  and so for one that your group could write (mode 775), whatever the umask is" is "$(stat -f %Lp "$R/group")" 775
  # A folder of yours that a round cannot open, or cannot read all of, is a look that could not be made: a line that
  # starts with failed, in the log too, and exit 1. Such a round is not a clean one.
  mkbuilt "$R/closed" && mkbuilt "$R/half" && mkdir "$R/half/Build/shut" && old "$R/half" && chmod 000 "$R/closed" "$R/half/Build/shut"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a folder in the shared build folder that cannot be opened, and a build folder with a folder in it that cannot be read: the round ends with exit 1" is "$?" 1
  check "  a line that starts with failed names the first one" has "$T/out" "^failed  *$R/closed (it cannot be opened (Permission denied): it was not looked at, and is kept)$"
  check "  and one names the second" has "$T/out" "^failed  *$R/half (cannot read all of it (shut: Permission denied): it is kept)$"
  check "  the log has both lines" is "$(grep -c " failed  *$R/closed (it cannot be opened\| failed  *$R/half (cannot read all of it" "$(aclog)")" 2
  check "  and the last line counts them" has "$T/out" "^done: deleted 0 items, [0-9.]* GB by size; [0-9.]* GB free\. 2 failed "
  chmod 700 "$R/closed" "$R/half/Build/shut"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  once both can be read, the next round deletes them (exit 0)" test "$?" = 0 -a ! -e "$R/closed/Build/Products" -a ! -e "$R/half/Build/Products"
  # A reader that goes away (satellites auto-cleanup | head -1) ends the round without a word, as it ends any tool:
  # no traceback, and the exit code that a shell gives for SIGPIPE.
  local rc
  mkbuilt "$R/piped-a" && mkbuilt "$R/piped-b"
  "$S/auto-cleanup" 2>"$T/err" | true
  rc=${PIPESTATUS[0]}
  check "a round without --apply whose reader is gone ends with exit 141 (128 + SIGPIPE)" is "$rc" 141
  check "  and nothing on stderr: no traceback" [ ! -s "$T/err" ]
  "$S/auto-cleanup" --apply 2>"$T/err" | true
  rc=${PIPESTATUS[0]}
  check "  a round with --apply ends in the same way" test "$rc" = 141 -a ! -s "$T/err"
  check "    its log has no line that starts with failed for the reader that went away" hasnt "$(aclog)" "BrokenPipe"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "    the next round deletes what that one did not get to (exit 0)" test "$?" = 0 -a ! -e "$R/piped-a/Build/Products" -a ! -e "$R/piped-b/Build/Products"
  chmod 700 "$E/shut"
  unset HEALTH_LOW_FREE_GB
}

# In use, by identity. A round asks for a folder under the path that the kernel gives for it, which
# is the one that lsof prints for what is open in it: the answer does not depend on how the shared
# build folder is written. A folder whose name lsof prints in another form is kept, and a relative
# argument of a process counts from the folder that the process works in, also where an operator
# of a shell ends it or starts it. One that starts with "~/" counts from the home folder.
test_auto_cleanup_in_use() {
  new_env auto_cleanup_in_use
  local R=$HOME/.derived D holder w1 w2 n nfc nfd tab words
  nfc=$(printf 'Caf\303\251') nfd=$(printf 'Cafe\314\201') tab=$(printf 'tab\tname') # one name in both Unicode forms; a name with a tab
  export HEALTH_LOW_FREE_GB=0
  config "# a round that deletes needs a config file\n"
  reader() { # file name -> a process that has the file open: it holds no lock, and the dates of the files stay old
    (exec 3<"$1"; echo open >"$T/$2"; exec sleep 120) &
    holder=$!
    waitfor "$T/$2"
  }
  closed() { kill "$holder"; wait "$holder" 2>/dev/null; }
  mkroot "$R"
  mkbuilt "$R/app-data" && mkbuilt "$R/app-named"
  D=/System/Volumes/Data$R
  if [ "$D" -ef "$R" ]; then
    reader "$R/app-data/Build/Products/app" held-data
    python3 -c 'import time; time.sleep(120)' "$R/app-named" &
    w1=$!
    n=0
    until ps -o args= -p "$w1" 2>/dev/null | grep -q 'app-named' || [ "$n" -ge 100 ]; do sleep 0.1 && n=$((n + 1)); done
    DERIVED_DATA_ROOT=$D "$S/auto-cleanup" --apply >"$T/out" 2>&1
    check "the shared build folder named through /System/Volumes/Data, and a file open in a build folder there: the round keeps that folder" \
      [ -f "$R/app-data/Build/Products/app" ]
    check "  it says why" has "$T/out" "^kept  *$D/app-data (a process has a file open in it, or names it)$"
    check "  and it keeps one that a process names by its usual path" [ -f "$R/app-named/Build/Products/app" ]
    closed
    kill "$w1" && wait "$w1" 2>/dev/null
    DERIVED_DATA_ROOT=$D "$S/auto-cleanup" --apply >"$T/out" 2>&1
    check "  once nothing uses them, the next round deletes both" test ! -e "$R/app-data/Build/Products" -a ! -e "$R/app-named/Build/Products"
  else
    skip "this checkout is not on the disk that /System/Volumes/Data names: the round with that spelling of the shared build folder was not tested"
  fi
  # The same folder in the other Unicode form than the disk holds: the disk opens it, but its text is another one.
  mkroot "$HOME/$nfc-a" && mkbuilt "$HOME/$nfc-a/app-uni"
  mkroot "$HOME/$nfd-b" && mkbuilt "$HOME/$nfd-b/app-uni"
  if [ "$HOME/$nfd-a" -ef "$HOME/$nfc-a" ] && [ "$HOME/$nfc-b" -ef "$HOME/$nfd-b" ]; then
    reader "$HOME/$nfc-a/app-uni/Build/Products/app" held-uni
    DERIVED_DATA_ROOT=$HOME/$nfd-a "$S/auto-cleanup" --apply >"$T/out" 2>&1
    check "the shared build folder named in the other Unicode form than the disk holds (decomposed), and a file open in a build folder there: kept" \
      [ -f "$HOME/$nfc-a/app-uni/Build/Products/app" ]
    check "  the round says why" has "$T/out" "^kept  *.*/app-uni (a process has a file open in it, or names it)$"
    closed
    DERIVED_DATA_ROOT=$HOME/$nfd-a "$S/auto-cleanup" --apply >"$T/out" 2>&1
    check "  once the file is closed, the next round deletes that folder" [ ! -e "$HOME/$nfc-a/app-uni/Build/Products" ]
    reader "$HOME/$nfd-b/app-uni/Build/Products/app" held-uni2
    DERIVED_DATA_ROOT=$HOME/$nfc-b "$S/auto-cleanup" --apply >"$T/out" 2>&1
    check "  the other way round (the disk holds the decomposed form, the setting the composed one): kept too" \
      [ -f "$HOME/$nfd-b/app-uni/Build/Products/app" ]
    closed
    DERIVED_DATA_ROOT=$HOME/$nfc-b "$S/auto-cleanup" --apply >"$T/out" 2>&1
    check "    once that file is closed, the folder goes, or the round says that lsof cannot show what is open in it" \
      test ! -e "$HOME/$nfd-b/app-uni/Build/Products" -o "$(grep -c "^kept .*/app-uni (lsof prints its name in another form" "$T/out")" = 1
  else
    skip "this disk tells the two Unicode forms of a name apart: a shared build folder named in the other form was not tested"
  fi
  # lsof prints a backslash, a tab and what it takes for unprintable in another form: such a name never matches
  # what lsof lists, so nothing shows whether a file is open in the folder. It is kept.
  mkbuilt "$R/back\\slash" && mkbuilt "$R/$tab"
  reader "$R/back\\slash/Build/Products/app" held-odd
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "a build folder whose name holds a backslash, with a file open in it: a round without --apply does not name it" hasnt "$T/out" "^would-delete .*back"
  check "  nor one whose name holds a tab" hasnt "$T/out" "^would-delete .*tab"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  a round with --apply keeps the folder with the open file" [ -f "$R/back\\slash/Build/Products/app" ]
  check "  it says why: lsof prints such a name in another form" has "$T/out" "^kept  *$R/back.slash (lsof prints its name in another form"
  check "  and it keeps the one with the tab, which nobody uses: nothing could show a file that is open in it" [ -f "$R/$tab/Build/Products/app" ]
  check "  with the same reason, on one line" has "$T/out" "^kept  *$R/tab?name (lsof prints its name in another form"
  closed
  # The listing must show the folder that the round holds open, under the path that the kernel gives for it. Where
  # it does not, lsof spells that folder in a way that this round cannot know: nothing shows what is open in it.
  mkbuilt "$R/app-echo"
  ac_py 'real = ac.satlib.kernel_path
ac.satlib.kernel_path = lambda where: real(where) + (" in a form that lsof does not print" if isinstance(where, int) else "")
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "a folder that the listing does not show under the path that the kernel gives for it, though the round holds it open: it is kept" \
    [ -f "$R/app-echo/Build/Products/app" ]
  check "  with that reason" has "$T/out" "^kept  *$R/app-echo (lsof prints its name in another form"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  the same folder, which the listing shows as the kernel names it, goes in the next round" cleaned "$R/app-echo"
  # A process that names a build folder by a relative path: the path counts from the folder that the process works in.
  mkbuilt "$R/app-rel" && mkbuilt "$R/app-up" && mkbuilt "$R/app-idle" && mkdir -p "$HOME/Library"
  (cd "$R" && exec python3 -c 'import time; time.sleep(120)' app-rel/Build) &
  w1=$!
  (cd "$HOME/Library" && exec python3 -c 'import time; time.sleep(120)' --into=../.derived/app-up) &
  w2=$!
  n=0
  until [ "$(ps -o args= -p "$w1" -p "$w2" 2>/dev/null | grep -c 'app-rel/Build\|\.derived/app-up')" = 2 ] || [ "$n" -ge 100 ]; do sleep 0.1 && n=$((n + 1)); done
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a process that waits in the shared build folder, and names a build folder there by a relative path: the round keeps that folder" \
    [ -f "$R/app-rel/Build/Products/app" ]
  check "  it says why" has "$T/out" "^kept  *$R/app-rel (a process has a file open in it, or names it)$"
  check "  and one that a process in another folder names with .. in an option (--into=../.derived/...)" [ -f "$R/app-up/Build/Products/app" ]
  check "  the folder next to them, which nobody names, goes in that round" cleaned "$R/app-idle"
  kill "$w1" "$w2" && wait "$w1" "$w2" 2>/dev/null
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  once those processes have ended, the next round deletes both folders" test ! -e "$R/app-rel/Build/Products" -a ! -e "$R/app-up/Build/Products"
  # A process can write the same path in other ways: an absolute one with "/./" or "//" in it, a relative one inside the
  # quotes of a shell's words (sh -c), or one at the end of a line of such words (ps prints the line break as \012).
  mkbuilt "$R/app-dot" && mkbuilt "$R/app-slash" && mkbuilt "$R/My App-quoted" && mkbuilt "$R/app-line" && mkbuilt "$R/app-free"
  python3 -c 'import time; time.sleep(120)' "$HOME/./.derived/app-dot" "$R//app-slash/Build" &
  w1=$!
  (cd "$HOME" && exec python3 -c 'import time; time.sleep(120)' sh -c 'xcodebuild -derivedDataPath ".derived/My App-quoted"' "cd .derived/app-line
xcodebuild build") &
  w2=$!
  n=0
  until [ "$(ps -o args= -p "$w1" -p "$w2" 2>/dev/null | grep -c 'app-slash/Build\|My App-quoted')" = 2 ] || [ "$n" -ge 100 ]; do sleep 0.1 && n=$((n + 1)); done
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a process that names a build folder by an absolute path with /./ in it: the round keeps that folder" [ -f "$R/app-dot/Build/Products/app" ]
  check "  and one that is named with // in its path" [ -f "$R/app-slash/Build/Products/app" ]
  check "  and one that a relative path names inside quotes, in the words of a shell (sh -c)" [ -f "$R/My App-quoted/Build/Products/app" ]
  check "  and one that a relative path names at the end of a line of such words" [ -f "$R/app-line/Build/Products/app" ]
  check "  the round says why, for each of the four" is "$(grep -c "^kept  *$R/[A-Za-z -]* (a process has a file open in it, or names it)$" "$T/out")" 4
  check "  the folder next to them, which nobody names, goes in that round" cleaned "$R/app-free"
  kill "$w1" "$w2" && wait "$w1" "$w2" 2>/dev/null
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  once those processes have ended, the next round deletes the four folders" \
    test ! -e "$R/app-dot/Build/Products" -a ! -e "$R/app-slash/Build/Products" -a ! -e "$R/My App-quoted/Build/Products" -a ! -e "$R/app-line/Build/Products"
  # A shell reads "~/" as the home folder when it runs a word. A process whose words name a build folder like that
  # (sh -c 'cd ~/.derived/...') uses the folder, wherever the process itself works.
  mkbuilt "$R/app-home" && mkbuilt "$R/app-away"
  (cd / && exec python3 -c 'import time; time.sleep(120)' sh -c 'cd ~/.derived/app-home && xcodebuild build') &
  w1=$!
  (cd / && exec python3 -c 'import time; time.sleep(120)' sh -c 'cp -R app-away ~/') & # its last word is the home folder itself, and its app-away is not this one
  w2=$!
  n=0
  until [ "$(ps -o args= -p "$w1" -p "$w2" 2>/dev/null | grep -c 'app-home\|app-away')" = 2 ] || [ "$n" -ge 100 ]; do sleep 0.1 && n=$((n + 1)); done
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a process that names a build folder from the home folder, with ~/ (sh -c 'cd ~/.derived/...'), and works somewhere else: the round keeps that folder (exit 0)" \
    test "$?" = 0 -a -f "$R/app-home/Build/Products/app"
  check "  it says why" has "$T/out" "^kept  *$R/app-home (a process has a file open in it, or names it)$"
  check "  the folder next to it goes in that round: a process that names only the home folder (cp -R app-away ~/), from another folder, does not use it" cleaned "$R/app-away"
  kill "$w1" "$w2" && wait "$w1" "$w2" 2>/dev/null
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  once that process has ended, the next round deletes that folder" [ ! -e "$R/app-home/Build/Products" ]
  # An operator of a shell ends a word like a space, and starts the next one: ; & | && || > < and parentheses. A
  # build folder that the words of a shell name right before or right after one of them is named: "ls op-semi;"
  # names it like "cd op-space ;".
  words='cd op-space ; ls op-semi; ls op-bg& ls op-and&&ls op-pipe|wc; ls op-or||(cd op-sub); cat op-out>/dev/null; cat op-in</dev/null'
  words="$words; (op-paren/run); echo>op-into/log; cat<op-from/data; true;op-next/run; true&op-after/run; true&&op-then/run; true|op-filter/run; true||op-else/run"
  mkbuilt "$R/op-space" && mkbuilt "$R/op-semi" && mkbuilt "$R/op-idle"
  (cd "$R" && exec python3 -c 'import time; time.sleep(120)' sh -c "$words") &
  w1=$!
  n=0
  until ps -o args= -p "$w1" 2>/dev/null | grep -q 'op-else' || [ "$n" -ge 100 ]; do sleep 0.1 && n=$((n + 1)); done
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a build folder that the words of a shell name right before a ; (ls op-semi;): the round keeps it, like the one that is named with a space before the ;" \
    test -f "$R/op-semi/Build/Products/app" -a -f "$R/op-space/Build/Products/app"
  check "  it says why, for both" is "$(grep -c "^kept  *$R/op-\(semi\|space\) (a process has a file open in it, or names it)$" "$T/out")" 2
  check "  the folder next to them, which nobody names, goes in that round" cleaned "$R/op-idle"
  for n in $(printf '%s\n' "$words" | grep -o 'op-[a-z]*'); do [ -d "$R/$n" ] || mkbuilt "$R/$n"; done
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "  and so for every operator of a shell, right before the name or right after it (& && | || > < and parentheses): a round without --apply keeps each of the 17 folders, and names none" is \
    "$(grep -c "^kept  *$R/op-[a-z]* (a process has a file open in it, or names it)$" "$T/out"):$(grep -c "^would-delete .* $R/op-" "$T/out")" "17:0"
  kill "$w1" && wait "$w1" 2>/dev/null
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "  once that process has ended, a round names all of them" is "$(grep -c "^would-delete .* $R/op-[a-z]* (build output in a build folder that Satellites made, idle " "$T/out")" 17
  # A listing that is empty, cut off, or that does not show the process of the round itself is a failed listing: nothing
  # is unused then. Each one is made here from a real listing. "lsof entry": cut after the line of a descriptor, before its name.
  rm -rf "${R:?}"/op-* && mkbuilt "$R/scanned"
  for how in "ps empty" "ps own" "ps cut" "lsof cut" "lsof entry"; do
    HOW=$how ac_py 'real = ac.satlib.subprocess.run
def run(args, **kw):
    found, (tool, how) = real(args, **kw), os.environ["HOW"].split()
    if os.path.basename(args[0]) == tool:
        lines = found.stdout.splitlines(True)
        found.stdout = "" if how == "empty" else found.stdout[:-5] if how == "cut" else "".join(lines[:-1]) if how == "entry" else \
            "".join(l for l in lines if l.split()[:1] != [str(os.getpid())])
    return found
ac.satlib.subprocess.run = run
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
    check "$how: the round fails that part (exit 1), and the build output stays" test "$?" = 1 -a -f "$R/scanned/Build/Products/app" -a \
      "$(grep -c "^failed  *build folders that Satellites made (ScanFailed: process scan incomplete (lsof exit 0, ps exit 0); the rest of this part was not done)\$" "$T/out")" = 1
  done
  unset HEALTH_LOW_FREE_GB
}

# Simulators that a job left behind go through `job-sim delete`, with its checks.
test_auto_cleanup_sims() {
  new_env auto_cleanup_sims
  local D=$HOME/Library/Developer/CoreSimulator/Devices owner dead n GONE_SIM
  GONE_SIM=$(fixture_udid A 7)
  export HEALTH_LOW_FREE_GB=0
  config "PROTECTED_SIMS=$PROT\n"
  sleep 120 &
  owner=$!
  sleep 120 &
  dead=$!
  mksim "$PROT" "job-sim-mine-aaaaaa" && mkrec "$PROT" "job-sim-mine-aaaaaa"   # protected, and recorded
  mksim "$JOB" "job-sim-done-bbbbbb" && mkrec "$JOB" "job-sim-done-bbbbbb"     # a leftover: its job is gone
  mksim "$LEAK" "job-sim-leak-cccccc" Booted && mkrec "$LEAK" "job-sim-leak-cccccc" "$dead" # booted, left by a killed job
  mksim "$NOREC" "job-sim-stray-dddddd"                                         # the name prefix, but no record
  mksim "$BUSY" "job-sim-busy-eeeeee" && mkrec "$BUSY" "job-sim-busy-eeeeee" "$owner" # its job still runs
  mksim "$OTHER" "iPhone 17"                                                    # a simulator of your own
  mkrec "$GONE_SIM" "job-sim-gone-ffffff"                                       # a record whose simulator is gone
  kill "$dead"
  wait "$dead" 2>/dev/null
  old "$D"
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "a round without --apply names the leftover simulator" has "$T/out" "^would-delete  *job-sim-done-bbbbbb $JOB (simulator that a job left behind)$"
  check "  it says why the booted leftover stays, in the words of job-sim" has "$T/out" "^kept  *job-sim-leak-cccccc $LEAK (job-sim delete refused it: .*it is Booted, not Shutdown"
  check "  a record whose simulator is gone is no simulator that it would delete: it names the record" has "$T/out" \
    "^would-forget  *job-sim-gone-ffffff $GONE_SIM (the record of a simulator that is gone)$"
  check "  it counts one item" has "$T/out" "^done: would delete 1 item, "
  check "  and deletes nothing" test -f "$HOME/.cache/satellites/sims/$GONE_SIM" -a "$(count "$STUB_STATE/calls" "simctl delete")" = 0
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "with --apply the leftover simulator is deleted, through job-sim (stub)" has "$STUB_STATE/calls" "simctl delete $JOB"
  check "  and no other one: not the protected one, the booted one, the one without a record, the one whose job runs" is \
    "$(count "$STUB_STATE/calls" "simctl delete")" 1
  check "  none was shut down" hasnt "$STUB_STATE/calls" "simctl shutdown"
  check "  its line" has "$T/out" "^deleted  *job-sim-done-bbbbbb $JOB (simulator that a job left behind)$"
  check "  the record of the simulator that is gone is removed" [ ! -e "$HOME/.cache/satellites/sims/$GONE_SIM" ]
  check "  with a line of its own, which says that no simulator was deleted" has "$T/out" \
    "^forgot  *job-sim-gone-ffffff $GONE_SIM (the record of a simulator that is gone)$"
  check "  the last line counts the one simulator" has "$T/out" "^done: deleted 1 item, "
  check "  the log has both lines, and no line for a simulator that stays" is "$(grep -c "job-sim-" "$(aclog)")" 2
  kill "$owner"
  wait "$owner" 2>/dev/null
  # A check that cannot be made, or a delete that fails, is no refusal: the round writes it down, and ends with exit 1.
  STUB_LIST_FAIL=1 "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "when simctl cannot list the simulators: the round ends with exit 1" is "$?" 1
  check "  a line that starts with failed names the leftover that could not be looked at" has "$T/out" "^failed  *job-sim-busy-eeeeee $BUSY (job-sim delete failed: simctl list failed)$"
  check "  the log has it" has "$(aclog)" " failed  *job-sim-busy-eeeeee $BUSY (job-sim delete failed: simctl list failed)$"
  check "  and the last line counts it" has "$T/out" "^done: deleted 0 items, .* failed "
  STUB_LIST_FAIL=1 "$S/job-sim" delete "$BUSY" --apply >"$T/out" 2>&1
  check "  job-sim delete itself tells a check that could not be made (exit 70) from a refusal (exit 1)" is "$?" 70
  STUB_DELETE_FAIL=1 "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "when simctl cannot delete the simulator: the round ends with exit 1" is "$?" 1
  check "  with a line that starts with failed" has "$T/out" "^failed  *job-sim-busy-eeeeee $BUSY (job-sim delete failed: could not delete "
  : >"$STUB_STATE/calls"
  # The folder of a simulator is checked like the folder of a test clone, before job-sim is asked: a real folder
  # of this user, on the disk of the folder of the simulators, and no symlink on the way to it.
  mv "$D/$BUSY" "$T/moved-sim" && ln -s "$T/moved-sim" "$D/$BUSY"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a leftover whose folder is a symlink (moved to another place): the round does not ask job-sim to delete it" hasnt "$STUB_STATE/calls" "simctl delete $BUSY"
  check "  it says why" has "$T/out" "^kept  *job-sim-busy-eeeeee $BUSY (its folder is not a real folder of yours on the disk of the folder of the simulators)$"
  rm "$D/$BUSY" && mv "$T/moved-sim" "$D/$BUSY"
  FOLDER=$BUSY ac_py 'import fcntl
real_fstat = ac.os.fstat
class OtherDisk:
    def __init__(self, st):
        self.st = st
    def __getattr__(self, name):
        return 12345 if name == "st_dev" else getattr(self.st, name)
def fstat(fd):
    st = real_fstat(fd)
    try:
        inside = fcntl.fcntl(fd, fcntl.F_GETPATH, bytes(1024)).split(b"\0")[0].decode().endswith(os.environ["FOLDER"])
    except OSError:
        inside = False  # a pipe has no path
    return OtherDisk(st) if inside else st
ac.os.fstat = fstat
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "  and so is one whose folder is on another disk than the folder of the simulators" hasnt "$STUB_STATE/calls" "simctl delete $BUSY"
  mv "$HOME/Library/Developer/CoreSimulator" "$T/core-moved" && ln -s "$T/core-moved" "$HOME/Library/Developer/CoreSimulator"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "the folder of the simulators behind a symlink (the folder above it is one): no simulator is deleted" hasnt "$STUB_STATE/calls" "simctl delete $BUSY"
  check "  the round says why" has "$T/out" "^kept  *$D (nothing in it is cleaned: it is not a real folder, or a symlink leads to it ($T/core-moved/Devices))$"
  rm "$HOME/Library/Developer/CoreSimulator" && mv "$T/core-moved" "$HOME/Library/Developer/CoreSimulator"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "once its job has ended, and its folder is where simctl made it, the next round deletes that simulator too" has "$STUB_STATE/calls" "simctl delete $BUSY"
  # A job-sim that cannot run is a part of the round that failed: written down, and exit 1.
  mksim "$JOB" "job-sim-again-bbbbbb" && mkrec "$JOB" "job-sim-again-bbbbbb"
  old "$D"
  ac_py 'ac.HERE = "/no-such-folder"
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "a job-sim delete that cannot run: the round ends with exit 1" is "$?" 1
  check "  a line that starts with failed names the simulator" has "$T/out" "^failed  *job-sim-again-bbbbbb $JOB (job-sim delete could not run: "
  check "  and the log has it" has "$(aclog)" " failed  *job-sim-again-bbbbbb $JOB "

  # A check that cannot be read is no refusal: job-sim delete ends with exit 70, and the round writes it down.
  : >"$STUB_STATE/calls"
  mkdir -p "$D/$JOB/data/closed" && old "$D/$JOB" && chmod 000 "$D/$JOB/data/closed"
  "$S/job-sim" delete "$JOB" --apply >"$T/out" 2>&1
  check "job-sim delete of a simulator with a folder that cannot be read: a check that could not be made (exit 70), not a refusal" is "$?" 70
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  a round then ends with exit 1" is "$?" 1
  check "  with a line that starts with failed" has "$T/out" "^failed  *job-sim-again-bbbbbb $JOB (job-sim delete failed: .*cannot read"
  check "  which the log has too" has "$(aclog)" " failed  *job-sim-again-bbbbbb $JOB (job-sim delete failed: .*cannot read"
  chmod 700 "$D/$JOB/data/closed"
  chmod 000 "$D/$JOB"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  and so for a simulator whose folder cannot be opened at all: it goes to job-sim, which says so (exit 1, a line that starts with failed)" \
    test "$?" = 1 -a "$(grep -c "^failed  *job-sim-again-bbbbbb $JOB (job-sim delete failed: .*cannot read" "$T/out")" = 1
  chmod 700 "$D/$JOB"
  sed -i '' 's/^job=$/job=a1b2c3d4e5f60718/' "$HOME/.cache/satellites/sims/$JOB"
  mkdir -p "$HOME/.cache/satellites/groups" && chmod 000 "$HOME/.cache/satellites/groups"
  "$S/job-sim" delete "$JOB" --apply >"$T/out" 2>&1
  check "job-sim delete when the records of its job's process groups cannot be read: exit 70 too" is "$?" 70
  chmod 700 "$HOME/.cache/satellites/groups"
  sed -i '' 's/^job=.*/job=/' "$HOME/.cache/satellites/sims/$JOB"
  # Before a round gives a simulator to job-sim, its folder gets the look of a build folder: an Xcode archive in
  # it keeps it. And its data folder must be in it: behind a symlink that leads out, nothing here shows what is in use.
  mkdir -p "$D/$JOB/data/Library/MyApp.xcarchive" && old "$D/$JOB"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a leftover simulator that holds an Xcode archive: the round does not give it to job-sim" hasnt "$STUB_STATE/calls" "simctl delete $JOB"
  check "  it says why" has "$T/out" "^kept  *job-sim-again-bbbbbb $JOB (it holds an Xcode archive)$"
  rmdir "$D/$JOB/data/Library/MyApp.xcarchive"
  mkdir -p "$T/live-data" && echo "written a moment ago" >"$T/live-data/f"
  mv "$D/$JOB/data" "$T/data-aside" && ln -s "$T/live-data" "$D/$JOB/data" && old "$D/$JOB"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a leftover simulator whose data folder is a symlink that leads out of its folder: the round does not give it to job-sim" \
    hasnt "$STUB_STATE/calls" "simctl delete $JOB"
  check "  it says why" has "$T/out" "^kept  *job-sim-again-bbbbbb $JOB (its data folder is a symlink that leads out of its folder"
  rm "$D/$JOB/data" && mv "$T/data-aside" "$D/$JOB/data" && old "$D/$JOB"
  # The folder of the records is opened as a real folder, never through a symlink: each record is read, and
  # removed, in that open folder.
  mkrec "$GONE_SIM" "job-sim-gone-ffffff"
  mv "$HOME/.cache/satellites/sims" "$T/sims-backup" && ln -s "$T/sims-backup" "$HOME/.cache/satellites/sims"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "the folder of the records is a symlink (to a backup): a round removes no record through it" [ -f "$T/sims-backup/$GONE_SIM" ]
  check "  and deletes no simulator by a record that it read through it" hasnt "$STUB_STATE/calls" "simctl delete"
  "$S/job-sim" delete "$GONE_SIM" --apply >"$T/out" 2>&1
  check "  job-sim delete reads no record through it either: it refuses (exit 1), and the record stays" test "$?" = 1 -a -f "$T/sims-backup/$GONE_SIM"
  n=$(ls -A "$T/sims-backup")
  "$S/job-sim" run demo -- true >"$T/out" 2>&1
  check "  job-sim run writes no record through it: the simulator that it cannot record is deleted again, and no job runs" \
    test "$?" != 0 -a "$(grep -c "cannot record .*deleted it again" "$T/out")" = 1 -a "$(ls -A "$T/sims-backup")" = "$n"
  rm "$HOME/.cache/satellites/sims" && mv "$T/sims-backup" "$HOME/.cache/satellites/sims"
  # The way to that folder is opened folder by folder, from the home folder on, and no symlink on it is followed: a
  # state folder that was moved away, with a symlink left in its place, gives no record either.
  for n in .cache/satellites .cache; do
    mv "$HOME/$n" "$T/state-backup" && ln -s "$T/state-backup" "$HOME/$n"
    "$S/auto-cleanup" >"$T/out" 2>&1
    check "$n is a symlink (to a backup of it): a round without --apply names no simulator, and no record, that it would read through it" \
      is "$(grep -c "^would-delete \|^would-forget " "$T/out")" 0
    "$S/auto-cleanup" --apply >"$T/out" 2>&1
    check "  a round with --apply removes no record through it" [ -f "$HOME/.cache/satellites/sims/$GONE_SIM" ]
    check "  and deletes no simulator by a record that it read through it" hasnt "$STUB_STATE/calls" "simctl delete $JOB"
    "$S/job-sim" delete "$GONE_SIM" --apply >"$T/out" 2>&1
    check "  job-sim delete reads no record through it either: it refuses (exit 1), and the record stays" test "$?" = 1 -a -f "$HOME/.cache/satellites/sims/$GONE_SIM"
    rm "$HOME/$n" && mv "$T/state-backup" "$HOME/$n"
  done
  rm "$HOME/.cache/satellites/sims/$GONE_SIM"
  # A round with --apply needs the config file, and so does the job-sim that it starts: without it, nothing
  # says which simulators are protected.
  : >"$STUB_STATE/calls"
  CONFIG_FILE=$HOME/.config/satellites/config ac_py 'real = ac.Round.roots
def then_gone(self, *a, **k):
    real(self, *a, **k)
    if os.path.exists(os.environ["CONFIG_FILE"]):
        os.rename(os.environ["CONFIG_FILE"], os.environ["CONFIG_FILE"] + ".aside")
ac.Round.roots = then_gone
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "a config file that goes away during a round, before its simulators: the round ends with exit 1" is "$?" 1
  check "  the job-sim that the round starts deletes no simulator without it" hasnt "$STUB_STATE/calls" "simctl delete"
  check "  a line that starts with failed says so" has "$T/out" "^failed  *job-sim-again-bbbbbb $JOB (job-sim delete failed: .*was there and is gone now"
  mv "$HOME/.config/satellites/config.aside" "$HOME/.config/satellites/config"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "with the config file back, and nothing else in the way, the next round deletes that simulator" has "$STUB_STATE/calls" "simctl delete $JOB"
  unset HEALTH_LOW_FREE_GB
}

# The second opt-in. Only with --xcode-caches: the build output in the folders directly in Xcode's
# DerivedData that hold Xcode's info.plist, idle 72 hours and without an open file; the cache folders
# at its top; and the shut-down clones of Xcode's testing set, idle 6 hours.
test_auto_cleanup_xcode() {
  new_env auto_cleanup_xcode
  local X=$HOME/Library/Developer/Xcode/DerivedData C=$HOME/Library/Developer/XCTestDevices R=$HOME/.derived u holder again
  local C1 C2 C3 C4 C5 C6 C7 C8 C9
  C1=$(fixture_udid A 11) C2=$(fixture_udid B 12) C3=$(fixture_udid C 13) C4=$(fixture_udid D 14)
  C5=$(fixture_udid E 15) C6=$(fixture_udid F 16) C7=$(fixture_udid A 17) C8=$(fixture_udid B 18) C9=$(fixture_udid C 19)
  export HEALTH_LOW_FREE_GB=0
  clone() { # udid state [hours [name]] -> a device in the testing set of the xcrun stub, with its folder; named as Xcode names a clone
    mkdir -p "$C/$1/data" && echo x >"$C/$1/data/f" && aged "${3:-100}" "$C/$1"
    python3 -c 'import json, os, sys
p = os.path.join(os.environ["STUB_STATE"], "devices.json")
try:
    d = json.load(open(p))
except (OSError, ValueError):
    d = {"default": [], "testing": []}
d["testing"].append({"udid": sys.argv[1], "name": sys.argv[3], "state": sys.argv[2], "isAvailable": True})
json.dump(d, open(p, "w"))' "$1" "$2" "${4:-Clone 1 of iPhone 17}"
  }
  deletes() { count "$STUB_STATE/calls" "testing delete"; }
  for u in App-old App-fresh App-archive App-open; do xdd "$X/$u"; done
  mkdir -p "$X/ModuleCache.noindex/x" "$X/App-archive/Build/Products/MyApp.xcarchive" "$X/Release.xcarchive/Products" "$X/Archives/2026" "$X/App-plain/Build/Products" \
    "$X/App-old/SourcePackages/checkouts" "$X/App-old/Logs" "$T/else"
  echo "saved here by hand" >"$X/App-old/notes.txt" && echo "a log" >"$X/App-old/Logs/build.log" && echo x >"$X/ModuleCache.noindex/x/m.pcm"
  echo x >"$X/App-plain/Build/Products/app" # a folder without Xcode's info.plist: no build folder of Xcode
  mkdir -p "$X/App-cut/Build/Products" && echo x >"$X/App-cut/Build/Products/app" && # one whose info.plist is cut off in the middle: no property list
    printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>WorkspacePath</key><string>/tmp/My' >"$X/App-cut/info.plist"
  ln -s "$T/else" "$X/App-link"
  old "$X"
  aged 10 "$X/App-fresh"
  (exec 3<"$X/App-open/Build/Products/app"; echo open >"$T/held"; exec sleep 120) & # a reader: the dates of the files stay old
  holder=$!
  waitfor "$T/held"
  clone "$C1" Shutdown
  clone "$C2" Booted
  clone "$C3" Shutdown 2
  clone "$C4" Shutdown
  clone "$C5" Shutdown
  clone "$C7" Shutdown 100 "My test iPhone" # in the testing set, shut down and idle, but not named as Xcode names a clone
  clone "$C8" Shutdown # its data folder is a symlink that leads out of its folder: what is in use there, its own folder does not show
  rm -rf "${C:?}/$C8/data" && mkdir -p "$T/clone-data" && echo "written a moment ago" >"$T/clone-data/f" && ln -s "$T/clone-data" "$C/$C8/data" && aged 100 "$C/$C8"
  rm -rf "${C:?}/$C5" # a clone that simctl lists, without a folder: nothing proves it idle
  config "PROTECTED_SIMS=$C4\n"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "without --xcode-caches nothing of Xcode's own is touched: not its DerivedData" [ -d "$X/App-old/Build/Products" ]
  check "  and no test clone" hasnt "$STUB_STATE/calls" "simctl --set testing"
  "$S/auto-cleanup" --xcode-caches >"$T/out" 2>&1
  check "with --xcode-caches, without --apply: it names the idle folder of Xcode in its DerivedData, with the parts that would go" has "$T/out" \
    "^would-delete .* $X/App-old (build output in a folder of Xcode's DerivedData, idle [0-9.]* h: Build/Intermediates.noindex, Build/Products)$"
  check "  and the idle cache folder at the top of Xcode's DerivedData; and nothing else there" is \
    "$(grep -c "^would-delete .* $X/ModuleCache.noindex (cache folder at the top of Xcode's DerivedData, idle [0-9.]* h)$" "$T/out"):$(grep -c "^would-delete .* $X/" "$T/out")" "1:2"
  check "  and the shut-down clone that was idle 6 hours" has "$T/out" "^would-delete  *[0-9.]*GB Clone 1 of iPhone 17 $C1 (shut-down test clone, idle [0-9.]* h)$"
  check "  and no other clone" is "$(grep -c "^would-delete .*(shut-down test clone" "$T/out")" 1
  check "  and deletes nothing" test -d "$X/App-old" -a "$(deletes)" = 0
  "$S/auto-cleanup" --apply --xcode-caches >"$T/out" 2>&1
  check "with --apply --xcode-caches the build output of the idle folder of Xcode goes, and the idle cache folder at the top of Xcode's DerivedData" \
    test ! -e "$X/App-old/Build/Products" -a ! -e "$X/App-old/Build/Intermediates.noindex" -a ! -e "$X/ModuleCache.noindex"
  check "  the folder of Xcode itself stays, with its info.plist, its packages, its logs, and a file that someone saved at its top" test \
    -f "$X/App-old/info.plist" -a -d "$X/App-old/SourcePackages/checkouts" -a "$(cat "$X/App-old/Logs/build.log" "$X/App-old/notes.txt" | tr '\n' ' ')" = "a log saved here by hand "
  check "  a folder without Xcode's info.plist is not looked at: nothing in it goes" [ -f "$X/App-plain/Build/Products/app" ]
  check "  nor is one whose info.plist is cut off in the middle, and the round goes on after it: no line starts with failed" test \
    -f "$X/App-cut/Build/Products/app" -a "$(grep -c '^failed ' "$T/out")" = 0
  check "  one that changed 10 hours ago keeps its build output" [ -d "$X/App-fresh/Build/Products" ]
  check "  one that holds an Xcode archive in a part keeps every part" test -d "$X/App-archive/Build/Products/MyApp.xcarchive" -a -d "$X/App-archive/Build/Intermediates.noindex"
  check "  a folder that is an Xcode archive stays, and so does a folder named Archives" test -d "$X/Release.xcarchive/Products" -a -d "$X/Archives/2026"
  check "  one in which a process has a file open keeps its build output, however old its files are" [ -f "$X/App-open/Build/Products/app" ]
  check "    with a line that says why" has "$T/out" "^kept  *$X/App-open (a process has a file open in it, or names it)$"
  check "  a symlink there is never followed" test -L "$X/App-link" -a -d "$T/else"
  check "  nothing is left under a hidden name" [ -z "$(find "$X" -maxdepth 2 -name '.satellites-deleting-*')" ]
  check "the shut-down, idle clone is deleted with simctl, in the testing set (stub)" has "$STUB_STATE/calls" "simctl --set testing delete $C1$"
  check "  and no other one: not the booted one, the one that changed 2 hours ago, the protected one, the one without a folder, the one that is no clone by its name, the one whose data folder is a symlink out of its folder" is \
    "$(deletes)" 1
  check "  no simulator of the default set was touched" is "$(grep -c "simctl delete\|simctl shutdown" "$STUB_STATE/calls")" 0
  check "  its line" has "$T/out" "^deleted  *[0-9.]*GB Clone 1 of iPhone 17 $C1 (shut-down test clone, idle [0-9.]* h)$"
  kill "$holder" 2>/dev/null
  wait "$holder" 2>/dev/null
  # PROTECTED_SIMS is read again right before each delete: a config that cannot be read keeps every clone.
  : >"$STUB_STATE/calls"
  clone "$C1" Shutdown
  printf '#!/bin/sh\necho "this line is not a setting" >"%s"\n' "$HOME/.config/satellites/config" >"$T/break"
  chmod +x "$T/break"
  STUB_AFTER_LIST=$T/break "$S/auto-cleanup" --apply --xcode-caches >"$T/out" 2>&1
  check "a config that breaks during the round: no clone is deleted, and the round ends with exit 1" is "$?:$(deletes)" "1:0"
  check "  a line that starts with failed says why" has "$T/out" "^failed  *Clone 1 of iPhone 17 $C1 (PROTECTED_SIMS cannot be read again"
  config "PROTECTED_SIMS=$C4\n"
  printf '#!/bin/sh\n"%s/simset-testing" "%s" Booted\n' "$T" "$C1" >"$T/boot"
  printf '#!/usr/bin/env python3\nimport json, os, sys\np = os.path.join(os.environ["STUB_STATE"], "devices.json")\nd = json.load(open(p))\nfor x in d["testing"]:\n    if x["udid"] == sys.argv[1]:\n        x["state"] = sys.argv[2]\njson.dump(d, open(p, "w"))\n' >"$T/simset-testing"
  chmod +x "$T/boot" "$T/simset-testing"
  STUB_AFTER_LIST=$T/boot "$S/auto-cleanup" --apply --xcode-caches >"$T/out" 2>&1
  check "a clone that boots after the first look: it is looked at again right before the delete, and kept" is "$(deletes)" 0
  "$T/simset-testing" "$C1" Shutdown
  # The list of the protected simulators is read after that second look, which can take minutes:
  # a simulator that became protected while simctl listed the clones is kept.
  printf '#!/bin/sh\nif [ -e "%s/listed" ]; then echo "PROTECTED_SIMS=%s" >>"%s"; else : >"%s/listed"; fi\n' \
    "$T" "$C1" "$HOME/.config/satellites/config" "$T" >"$T/protect"
  chmod +x "$T/protect"
  STUB_AFTER_LIST=$T/protect "$S/auto-cleanup" --apply --xcode-caches >"$T/out" 2>&1
  check "a clone that is protected while simctl lists the clones for the second look: it is kept" is "$(deletes)" 0
  config "PROTECTED_SIMS=$C4\n"
  ac_py 'real, calls = ac.testing_set, []
def second_fails():
    calls.append(1)
    return real() if len(calls) == 1 else None
ac.testing_set = second_fails
sys.exit(ac.main(["--apply", "--xcode-caches"]))' >"$T/out" 2>&1
  check "when simctl cannot list the testing set again, right before a delete: the clone is kept, and the round ends with exit 1" is "$?:$(deletes)" "1:0"
  check "  a line that starts with failed says so" has "$T/out" "^failed  *Clone 1 of iPhone 17 $C1 (simctl could not list the testing set again"
  STUB_DELETE_FAIL=1 "$S/auto-cleanup" --apply --xcode-caches >"$T/out" 2>&1
  check "when simctl cannot delete a clone: the round ends with exit 1" is "$?" 1
  check "  a line that starts with failed says so, and the log has it" test "$(grep -c "^failed  *Clone 1 of iPhone 17 $C1 (simctl could not delete it: " "$T/out")" = 1 -a \
    "$(grep -c " failed  *Clone 1 of iPhone 17 $C1 (simctl could not delete it: " "$(aclog)")" = 1
  : >"$STUB_STATE/calls"
  STUB_TESTING_SET_FAIL=1 "$S/auto-cleanup" --apply --xcode-caches >"$T/out" 2>&1
  check "when simctl cannot list the testing set, no clone is deleted, and the round ends with exit 1: that part failed" is "$?:$(deletes)" "1:0"
  check "  a line that starts with failed says so" has "$T/out" "^failed  *Xcode's test clones (simctl could not list the testing set"
  check "  the last line counts it" has "$T/out" "^done: deleted 0 items, [0-9.]* GB by size; [0-9.]* GB free\. 1 failed "
  check "  and the log has that line" has "$(aclog)" " failed  *Xcode's test clones "
  # A clone folder that is a mount of another disk, or belongs to another user. The test has no
  # second disk and no second user: fstat and lstat give those answers for the folder and all in it.
  other() { # attribute value -> one round with --apply --xcode-caches in which the folder of the clone C6 has that attribute
    ATTR=$1 VALUE=$2 UDID=$C6 ac_py 'import fcntl
real_fstat, real_lstat = ac.os.fstat, ac.os.lstat
class Changed:
    def __init__(self, st):
        self.st = st
    def __getattr__(self, name):
        return int(os.environ["VALUE"]) if name == os.environ["ATTR"] else getattr(self.st, name)
def inside(fd):
    try:
        return os.environ["UDID"] in fcntl.fcntl(fd, fcntl.F_GETPATH, bytes(1024)).split(b"\0")[0].decode()
    except OSError:
        return False  # a pipe has no path
def fstat(fd):
    return Changed(real_fstat(fd)) if inside(fd) else real_fstat(fd)
def lstat(name, dir_fd=None):
    st = real_lstat(name, dir_fd=dir_fd)
    return Changed(st) if dir_fd is not None and inside(dir_fd) else st
ac.os.fstat, ac.os.lstat = fstat, lstat
sys.exit(ac.main(["--apply", "--xcode-caches"]))' >"$T/out" 2>&1
  }
  : >"$STUB_STATE/calls"
  clone "$C6" Shutdown
  other st_dev 12345
  check "a clone whose folder is on another disk than the folder of the clones is kept" hasnt "$STUB_STATE/calls" "testing delete $C6"
  other st_uid 0
  check "  and so is one whose folder belongs to another user" hasnt "$STUB_STATE/calls" "testing delete $C6"
  "$S/auto-cleanup" --apply --xcode-caches >"$T/out" 2>&1
  check "  the same clone, on the same disk and of this user, is deleted" has "$STUB_STATE/calls" "testing delete $C6$"
  # A clone whose folder cannot be opened is a look that could not be made: a line that starts with failed, and exit 1.
  clone "$C6" Shutdown && chmod 000 "$C/$C6"
  : >"$STUB_STATE/calls"
  "$S/auto-cleanup" --apply --xcode-caches >"$T/out" 2>&1
  check "a clone whose folder cannot be opened: it is kept, and the round ends with exit 1" is "$?:$(deletes)" "1:0"
  check "  a line that starts with failed names it" has "$T/out" "^failed  *Clone 1 of iPhone 17 $C6 (its folder cannot be read ($C6: Permission denied): it is kept)$"
  chmod 700 "$C/$C6"

  # One part of a round that fails does not end the parts after it.
  xdd "$X/App-later" && mkdir -p "$HOME/.cache/satellites/sims" && old "$X/App-later"
  printf '\377\376 not text\n' >"$HOME/.cache/satellites/sims/$C2"
  "$S/auto-cleanup" --apply --xcode-caches >"$T/out" 2>&1
  check "a record of job-sim that cannot be read: the round ends with exit 1" is "$?" 1
  check "  it says which part failed" has "$T/out" "^failed  *simulators that jobs left behind ("
  check "  the parts after it ran all the same: the build output of the idle folder in Xcode's DerivedData is gone" [ ! -e "$X/App-later/Build/Products" ]
  rm "$HOME/.cache/satellites/sims/$C2"
  # A delete in Xcode's DerivedData that dies halfway leaves the part under its hidden name, in its own folder: the
  # next round finishes it.
  xdd "$X/App-dies" && old "$X/App-dies"
  ac_py 'real = ac.os.unlink
def dies(name, *a, **k):
    if name == "app":
        raise OSError(5, "a test stops the delete here")
    real(name, *a, **k)
ac.os.unlink = dies
sys.exit(ac.main(["--apply", "--xcode-caches"]))' >"$T/out" 2>&1
  u=$(ls -d "$X"/App-dies/.satellites-deleting-part-*)
  check "a delete in Xcode's DerivedData that dies halfway leaves the part under its hidden name, in the folder of Xcode that it was in" [ -f "$u/app" ]
  "$S/auto-cleanup" --apply --xcode-caches >"$T/out" 2>&1
  check "  the next round removes the rest (exit 0)" test "$?" = 0 -a ! -e "$u"
  # Below the LOW-DISK line the build folders of Satellites that were idle 6 hours go last: after everything else that
  # the round deletes, which may free enough. A folder that a build may use again soon is the last to go.
  mkroot "$R" && mkbuilt "$R/app-week" && mkbuilt "$R/app-ten" 10
  xdd "$X/App-stale" && old "$X/App-stale"
  clone "$C1" Shutdown
  mksim "$JOB" "job-sim-done-bbbbbb" && mkrec "$JOB" "job-sim-done-bbbbbb" && old "$HOME/Library/Developer/CoreSimulator/Devices"
  HEALTH_LOW_FREE_GB=99999999 "$S/auto-cleanup" --xcode-caches >"$T/out" 2>&1
  check "below the LOW-DISK line, a round names the build folder that was idle 10 hours last: after the one that was idle 72 hours, the simulator that a job left behind, and Xcode's caches" is \
    "$(sed -n -e "s|^would-delete .* $R/\(app-[a-z]*\) (.*|\1|p" -e "s|^would-delete .* $JOB (\(simulator\) that a job left behind)$|\1|p" \
      -e "s|^would-delete .* $X/\(App-stale\) (.*|\1|p" -e "s|^would-delete .* $C1 (shut-down test \(clone\), .*|\1|p" "$T/out" | tr '\n' ' ')" \
    "app-week simulator App-stale clone app-ten "
  STALE=$X/App-stale/Build/Products HEALTH_LOW_FREE_GB=1 ac_py 'ac.free_bytes = lambda path: 0 if os.path.exists(os.environ["STALE"]) else 10 ** 15
sys.exit(ac.main(["--apply", "--xcode-caches"]))' >"$T/out" 2>&1
  check "with --apply, what the other parts delete can free enough: the build folder that was idle 10 hours then stays" test ! -e "$X/App-stale/Build/Products" -a -d "$R/app-ten/Build/Products"
  check "  the one that was idle 72 hours went, as always" cleaned "$R/app-week"
  # A date in the future keeps what holds it, with a line: how long it was idle cannot be told. So too the date of the
  # origin file of a build folder of Satellites, of a file in a cache folder at the top of Xcode's DerivedData, and of a
  # file in the folder of a test clone.
  mkbuilt "$R/handed-future" && touch -t 203501010000 "$R/handed-future/.satellites-build"
  mkdir -p "$X/SymbolCache.noindex" && echo x >"$X/SymbolCache.noindex/s" && old "$X/SymbolCache.noindex" && touch -t 203501010000 "$X/SymbolCache.noindex/s"
  clone "$C9" Shutdown && touch -t 203501010000 "$C/$C9/data/f"
  # A cache folder at the top of Xcode's DerivedData that a round could not put back under its own name has the name that
  # no round removes: each round names it, with the command that moves it to the Trash.
  u=$X/.satellites-kept-part-00000000000000ab
  mkdir -p "$u/sub" && echo pcm >"$u/sub/m.pcm" && old "$u"
  "$S/auto-cleanup" --apply --xcode-caches >"$T/out" 2>&1
  check "a build folder of Satellites whose origin file is dated in the future, and a cache folder of Xcode and a test clone with such a file: each one is kept (exit 0)" \
    test "$?" = 0 -a -f "$R/handed-future/Build/Products/app" -a -f "$X/SymbolCache.noindex/s" -a "$(grep -c "testing delete $C9" "$STUB_STATE/calls")" = 0
  check "  each one with a line that says why" test \
    "$(grep -c "^kept  *$R/handed-future (its file .satellites-build is dated 2035-01-01 00:00, in the future: how long it was idle cannot be told)\$" "$T/out")" = 1 -a \
    "$(grep -c "^kept  *$X/SymbolCache.noindex (something in it is dated 2035-01-01 00:00, in the future: how long it was idle cannot be told)\$" "$T/out")" = 1 -a \
    "$(grep -c "^kept  *Clone 1 of iPhone 17 $C9 (something in its folder is dated 2035-01-01 00:00, in the future: how long it was idle cannot be told)\$" "$T/out")" = 1
  check "a cache folder of Xcode that a round could not put back under its own name: it stays, with what it holds" [ -f "$u/sub/m.pcm" ]
  check "  the round names it, with the command that moves it to the Trash" has "$T/out" \
    "^kept  *$u (a part that a round could not put back under its own name, and that no round removes\. Look at what it holds, keep what you need, and remove it by hand: mv .*\.satellites-kept-part-00000000000000ab'\{0,1\} ~/\.Trash/ (its space comes free when you empty the Trash))\$"
  rm -rf "$u" "$X/SymbolCache.noindex" "${C:?}/$C9" "$R/handed-future"
  # A shared build folder of Satellites inside Xcode's DerivedData is not one: only the second opt-in clears that folder.
  mkroot "$X/shared" && mkbuilt "$X/shared/app"
  DERIVED_DATA_ROOT=$X/shared "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a shared build folder inside Xcode's DerivedData: without --xcode-caches nothing in it is deleted" [ -d "$X/shared/app/Build/Products" ]
  check "  the round says why" has "$T/out" "^kept  *$X/shared (it is in Xcode's own DerivedData, which is never a shared build folder of Satellites "
  # With --xcode-caches too, it is no shared build folder of Satellites: the round says so in the same line, for
  # Xcode's DerivedData itself, for a folder in it, and for a symlink that leads into it. That line does not say
  # that nothing is cleaned there: what is in Xcode's DerivedData goes with the second opt-in, as Xcode's caches.
  ln -s "$X/shared" "$HOME/dd-link"
  for u in "$X" "$X/shared" "$HOME/dd-link"; do
    DERIVED_DATA_ROOT=$u "$S/auto-cleanup" --xcode-caches >"$T/out" 2>&1
    check "DERIVED_DATA_ROOT=$u, with --xcode-caches: one line says that it is in Xcode's own DerivedData, which is never a shared build folder of Satellites" is \
      "$(grep -c "^kept  *$u (it is in Xcode's own DerivedData, which is never a shared build folder of Satellites " "$T/out")" 1
    check "  it does not say that nothing is cleaned in it" hasnt "$T/out" "^kept  *$u (nothing in it is cleaned"
  done
  # What counts is what the folder is (its device and inode, and those of the folders above it), not how its path is written.
  u=/System/Volumes/Data$X/shared
  if [ "$u" -ef "$X/shared" ]; then
    DERIVED_DATA_ROOT=$u "$S/auto-cleanup" --apply >"$T/out" 2>&1
    check "the same folder in Xcode's DerivedData, named through /System/Volumes/Data: nothing in it is deleted" [ -d "$X/shared/app/Build/Products" ]
    check "  the round says why" has "$T/out" "^kept  *$u (it is in Xcode's own DerivedData, which is never a shared build folder of Satellites "
  else
    skip "this checkout is not on the disk that /System/Volumes/Data names: a shared build folder in Xcode's DerivedData with that spelling was not tested"
  fi
  rm "$HOME/dd-link"
  # A disk that is mounted at one of Xcode's two folders: what it holds is not what Xcode keeps there, and a round deletes
  # nothing in it. The test has no second disk: lstat gives that answer for the folder above each of the two.
  xdd "$X/App-mounted" && old "$X/App-mounted" && clone "$C1" Shutdown
  : >"$STUB_STATE/calls"
  ABOVE="$HOME/Library/Developer/Xcode:$HOME/Library/Developer" ac_py 'real = ac.os.lstat
class OtherDisk:
    def __init__(self, st):
        self.st = st
    def __getattr__(self, name):
        return 12345 if name == "st_dev" else getattr(self.st, name)
def lstat(path, *a, **k):
    st = real(path, *a, **k)
    return OtherDisk(st) if path in os.environ["ABOVE"].split(":") else st
ac.os.lstat = lstat
sys.exit(ac.main(["--apply", "--xcode-caches"]))' >"$T/out" 2>&1
  check "another disk mounted at Xcode's DerivedData: a round deletes nothing in it" [ -d "$X/App-mounted/Build/Products" ]
  check "  it says why" has "$T/out" "^kept  *$X (nothing in it is cleaned: another disk is mounted at it)$"
  check "  and so at the folder of Xcode's test clones: no clone is deleted" is \
    "$(deletes):$(grep -c "^kept  *$C (nothing in it is cleaned: another disk is mounted at it)$" "$T/out")" "0:1"
  "$S/auto-cleanup" --apply --xcode-caches >"$T/out" 2>&1
  check "  the same folders, on the disk of the folder above them, are cleaned" test ! -e "$X/App-mounted/Build/Products" -a "$(deletes)" = 1
  # Xcode's folders behind a symlink: a round follows none, also not on the way to a folder.
  mv "$HOME/Library/Developer/Xcode" "$T/xcode-moved" && ln -s "$T/xcode-moved" "$HOME/Library/Developer/Xcode"
  xdd "$X/App-behind" && old "$X/App-behind"
  "$S/auto-cleanup" --apply --xcode-caches >"$T/out" 2>&1
  check "Xcode's DerivedData behind a symlink (the folder above it is one): nothing in it is deleted" [ -d "$T/xcode-moved/DerivedData/App-behind/Build/Products" ]
  check "  the round says why" has "$T/out" "^kept  *$X (nothing in it is cleaned: it is not a real folder, or a symlink leads to it ($T/xcode-moved/DerivedData))$"

  # While the LaunchAgent of the automatic cleanup is installed, a round by hand without an option for Xcode's caches is
  # its round, with its config file. A protection only adds: the simulators that PROTECTED_SIMS of the shell names are
  # kept as well, a list that cannot be read stops the round, and a shell with another config file or state folder
  # gets no round that deletes, and no command for one.
  new_env auto_cleanup_protections
  C=$HOME/Library/Developer/XCTestDevices
  config "PROTECTED_SIMS=$PROT\n"
  mkagent xcode-caches
  mksim "$JOB" "job-sim-done-bbbbbb" && mkrec "$JOB" "job-sim-done-bbbbbb"
  mksim "$LEAK" "job-sim-left-cccccc" && mkrec "$LEAK" "job-sim-left-cccccc"
  old "$HOME/Library/Developer/CoreSimulator/Devices"
  clone "$C1" Shutdown
  clone "$C2" Shutdown
  PROTECTED_SIMS=$JOB,$C1 "$S/auto-cleanup" >"$T/out" 2>&1
  check "with the LaunchAgent installed, and simulators that only PROTECTED_SIMS of this shell names: the preview names neither the leftover of a job nor the test clone" \
    is "$(grep -c "^would-delete .* \($JOB\|$C1\) " "$T/out")" 0
  check "  it names the two that nothing protects" is "$(grep -c "^would-delete .* \($LEAK\|$C2\) " "$T/out")" 2
  check "  its first line says that the list of this shell counts as well, and that the LaunchAgent does not see it" has "$T/out" \
    "^satellites auto-cleanup: what the installed LaunchAgent would delete in its next round (it runs with --xcode-caches.*); PROTECTED_SIMS of this shell counts as well, here only: the LaunchAgent does not see it$"
  check "  its last line prints the command for that round, with that list in single quotes: it holds a comma" is \
    "$(sed -n 's/^done: would delete .* Nothing was deleted\. This deletes it: //p' "$T/out")" "PROTECTED_SIMS='$JOB,$C1' $SAT_BIN auto-cleanup --apply"
  PROTECTED_SIMS=$JOB,$C1 "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a round with --apply keeps them too (exit 0): no delete is asked for either" is "$?:$(grep -c "simctl delete $JOB\|testing delete $C1" "$STUB_STATE/calls")" "0:0"
  check "  it deletes the two that nothing protects" is "$(grep -c "simctl delete $LEAK\|testing delete $C2" "$STUB_STATE/calls")" 2
  PROTECTED_SIMS=not-a-udid "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a PROTECTED_SIMS of this shell that cannot be read stops that round before anything (exit 64)" is "$?" 64
  check "  it says so" has "$T/out" "^satellites auto-cleanup: PROTECTED_SIMS holds "
  check "  and nothing is deleted" is "$(grep -c "simctl delete $JOB\|testing delete $C1" "$STUB_STATE/calls")" 0
  PROTECTED_SIMS=not-a-udid "$S/auto-cleanup" >"$T/out" 2>&1
  check "  it stops the preview too (exit 64)" is "$?" 64
  printf 'PROTECTED_SIMS=%s\n' "$JOB" >"$T/other-config"
  SATELLITES_CONFIG=$T/other-config "$S/auto-cleanup" >"$T/out" 2>&1
  check "a shell with another config file than the LaunchAgent's: the preview is still the round of the LaunchAgent (exit 0), with the simulator that only the other file protects" \
    is "$?:$(grep -c "^would-delete  *job-sim-done-bbbbbb $JOB " "$T/out")" "0:1"
  check "  its first line says that the two differ, and that --apply is refused in this shell" has "$T/out" \
    "^satellites auto-cleanup: what the installed LaunchAgent would delete in its next round (.*); this shell differs from the LaunchAgent in SATELLITES_CONFIG (it reads $HOME/.config/satellites/config, and keeps its records in $HOME/.cache/satellites): this is the LaunchAgent's round, and --apply is refused in this shell$"
  # A command for that round would name the config file of the LaunchAgent in the place of the one of this shell, and
  # so drop the protection that only this shell's file holds: the preview prints none, and says why in plain words.
  check "  it prints no command: none with --apply, and none that names a config file or a state folder" \
    hasnt "$T/out" "This deletes it\|auto-cleanup --apply\|SATELLITES_CONFIG=\|SATELLITES_STATE_DIR="
  check "  its last line says in plain words why not, and how the LaunchAgent keeps such a simulator" is "$(sed -n 's/^done: would delete .* Nothing was deleted\. //p' "$T/out")" \
    "This shell names another config file than the LaunchAgent's, so no command is printed for this round: it is the LaunchAgent's, and does not keep a simulator that only the config file of this shell protects. To have the LaunchAgent keep such a simulator, add it to PROTECTED_SIMS in its config file ($HOME/.config/satellites/config)."
  SATELLITES_CONFIG=$T/other-config "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  --apply in that shell is refused (exit 64)" is "$?" 64
  check "    it says why, and what runs a round with the settings of this shell" has "$T/out" \
    "^satellites auto-cleanup: this shell differs from the LaunchAgent in SATELLITES_CONFIG (.*), so the protected simulators and the records of the two can differ: nothing was deleted\. For a round with the settings of this shell, add --no-xcode-caches or --xcode-caches\.$"
  check "    and nothing is deleted" is "$(grep -c "simctl delete $JOB\|testing delete $C1" "$STUB_STATE/calls")" 0
  SATELLITES_STATE_DIR=$T/other-state "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  and so in a shell with another state folder, where the records are (exit 64)" is "$?:$(grep -c "simctl delete $JOB\|testing delete $C1" "$STUB_STATE/calls")" "64:0"
  check "    its message names that variable" has "$T/out" "^satellites auto-cleanup: this shell differs from the LaunchAgent in SATELLITES_STATE_DIR ("
  SATELLITES_STATE_DIR=$T/other-state "$S/auto-cleanup" >"$T/out" 2>&1
  check "    the preview in that shell prints no command either" hasnt "$T/out" "This deletes it\|auto-cleanup --apply\|SATELLITES_CONFIG=\|SATELLITES_STATE_DIR="
  check "    its last line says why not" is "$(sed -n 's/^done: would delete .* Nothing was deleted\. //p' "$T/out")" \
    "This shell names another state folder than the LaunchAgent's, so no command is printed for this round: it is the LaunchAgent's, and goes by its records of job simulators, not by the ones of this shell."
  ln -s "$HOME/.config/satellites/config" "$T/config-link"
  SATELLITES_CONFIG=$T/config-link "$S/auto-cleanup" >"$T/out" 2>&1
  check "  the LaunchAgent's own config file under another name (a symlink to it) is the same file: the first line names no difference" hasnt "$T/out" "this shell differs"
  again=$(sed -n 's/^done: would delete .* Nothing was deleted\. This deletes it: //p' "$T/out")
  check "    no protection can differ there: its last line prints the command for that round, which names no config file" is "$again" "$SAT_BIN auto-cleanup --apply"
  (export SATELLITES_CONFIG=$T/config-link && eval "$again") >"$T/out" 2>&1
  check "    that command runs the LaunchAgent's round from that shell (exit 0)" is "$?:$(grep -c "simctl delete $JOB\|testing delete $C1" "$STUB_STATE/calls")" "0:2"
  unset HEALTH_LOW_FREE_GB
}

# What a round deletes in a build folder is told by its place, and by nothing else: eight folders, under their
# names, in a folder with the origin file of Satellites (or, with the second opt-in, with Xcode's info.plist).
# Everything else in the folder stays, and the folder itself. The repositories here are real ones, which the
# test makes in its own folder.
mkrepo() { # folder -> a repository with three commits on its branch main, the last one on a remote-tracking branch; git ignores build output, .env and logs/ in it; vendor/lib is a submodule that is not checked out, and tools/build is a folder with a file of the repository
  mkdir -p "$1/tools/build" && echo "let answer = 41" >"$1/App.swift" && echo "#!/bin/sh" >"$1/tools/build/release.sh" &&
    printf '%s\n' build/ DerivedData/ .build/ node_modules/ '*.xcresult' .env logs/ >"$1/.gitignore" &&
    tgit "$1" init -q -b main >/dev/null 2>&1 && tgit "$1" add -A && tgit "$1" add -f tools/build/release.sh && tgit "$1" commit -q -m "an app" >/dev/null 2>&1 &&
    echo "let answer = 42" >"$1/App.swift" && tgit "$1" commit -q -am "a change" >/dev/null 2>&1 &&
    tgit "$1" update-index --add --cacheinfo "160000,$(tgit "$1" rev-parse HEAD),vendor/lib" &&
    tgit "$1" commit -q -m "a submodule" >/dev/null 2>&1 && tgit "$1" update-ref refs/remotes/origin/main HEAD
}
mkwt() { # repository folder [options of git worktree add] -> a linked worktree: without options on a new branch with the name of its folder
  local repo=$1 path=$2
  shift 2
  [ $# -gt 0 ] || set -- -b "${path##*/}"
  tgit "$repo" worktree add -q "$path" "$@" >/dev/null 2>&1
}
wtlist() { tgit "$1" worktree list --porcelain | sed -n 's/^worktree //p'; } # repository -> the folders of its checkouts, as git lists them
mkparts() { # folder -> a build folder of Satellites with every part, and with all that a round never deletes; everything in it is old
  local part
  mkdir -p "$1" && mkmark "$1"
  for part in $PART_NAMES; do mkdir -p "$1/$part/sub" && echo "built" >"$1/$part/sub/out.o"; done
  mkdir -p "$1/Logs/Build" "$1/test-change-runs/run-1" "$1/SourcePackages/artifacts" "$1/Build/Other" "$1/Extra"
  echo "a log" >"$1/Logs/Build/build.log" && echo complete >"$1/test-change-runs/run-1/.satellites-run" && echo "an artifact" >"$1/SourcePackages/artifacts/a.zip" &&
    echo "next to the parts" >"$1/Build/Other/keep.txt" && echo "a file in Build" >"$1/Build/notes.txt" && echo "of another name" >"$1/Extra/keep.txt" &&
    echo "at the top" >"$1/notes.txt" && /usr/bin/plutil -create xml1 "$1/info.plist" &&
    /usr/bin/plutil -insert WorkspacePath -string /tmp/MyApp/MyApp.xcodeproj "$1/info.plist" && old "$1"
}
deep() { # folder file -> a file beneath twelve folders with names of 94 letters, all of them old: its path is longer than a path may be, and git status has no line for it
  python3 -c 'import os, sys
fds = [os.open(sys.argv[1], os.O_RDONLY)]
for _ in range(12):
    os.mkdir("d" * 94, dir_fd=fds[-1])
    fds.append(os.open("d" * 94, os.O_RDONLY, dir_fd=fds[-1]))
with open(os.open(sys.argv[2], os.O_WRONLY | os.O_CREAT, 0o644, dir_fd=fds[-1]), "w") as f:
    f.write("only here\n")
os.utime(sys.argv[2], (1577836800, 1577836800), dir_fd=fds[-1])
for fd in reversed(fds[1:]):
    os.utime(fd, (1577836800, 1577836800))' "$1" "$2"
}
# folder... -> every entry in these folders, at any depth: its path and kind; the mode of a folder; the mode, size, date and
# the hash of the bytes of a file; where a symlink leads. Without the entries whose path fits $SNAP_SKIP (a regular
# expression). It reads from open folder to open folder, so a path may be longer than a path may be.
snap() {
  python3 -c 'import hashlib, os, re, stat, sys
skip = re.compile(os.environ.get("SNAP_SKIP") or "$^")
def fail(err):
    raise err
for top in sys.argv[1:]:
    for folder, dirs, files, fd in os.fwalk(top, onerror=fail):
        real = []
        for name in sorted(dirs + files):
            path = os.path.join(folder, name)
            if skip.search(path):
                continue
            st = os.lstat(name, dir_fd=fd)
            if stat.S_ISDIR(st.st_mode):
                real.append(name)
                print(path, "folder", oct(st.st_mode))
            elif stat.S_ISLNK(st.st_mode):
                print(path, "symlink", os.readlink(name, dir_fd=fd))
            elif stat.S_ISREG(st.st_mode):
                try:
                    with open(os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=fd), "rb") as f:
                        digest = hashlib.sha256(f.read()).hexdigest()
                except OSError as e:
                    digest = "unreadable"
                print(path, "file", oct(st.st_mode), st.st_size, int(st.st_mtime), digest)
            else:
                print(path, "other", oct(st.st_mode))
        dirs[:] = real' "$@"
}
# One round, as `satellites auto-cleanup` with these options, that also says which programs it started: its last
# line is "started: <their names>". A round that deletes build output starts lsof and ps, and no git.
AC_SPY='started = []
class Spy(ac.subprocess.Popen):
    def __init__(self, args, *a, **k):
        started.append(os.path.basename(args if isinstance(args, str) else args[0]))
        super().__init__(args, *a, **k)
ac.subprocess.Popen = Spy
code = ac.main(os.environ["AC_ARGS"].split())
print("started:", *sorted(set(started)))
sys.exit(code)'
ac_spy() { AC_ARGS="$*" ac_py "$AC_SPY"; }

test_auto_cleanup_parts() {
  new_env auto_cleanup_parts
  local R=$HOME/.derived X=$HOME/Library/Developer/Xcode/DerivedData E=$T/elsewhere before d rc stays="no part of this build folder goes while that is there"
  kept() { has "$T/out" "^kept  *$1 ($2)\$"; } # folder reason -> the round says that this folder is kept, with this reason
  export HEALTH_LOW_FREE_GB=0
  config "# a round that deletes needs a config file\n"
  mkroot "$R" && mkdir -p "$E/target"
  # Rule 1: the eight parts, and nothing else. Not the folder, not a file at its top, not Logs, not test-change-runs,
  # not SourcePackages, not a name that is not on the list, also not next to a part in Build.
  mkparts "$R/full"
  before=$(SNAP_SKIP="^$R/full/(Build/Intermediates|Build/Products|Index|ModuleCache|SDKStatCaches|SymbolCache|CompilationCache|SDKExplicitPrecompiledModules)(\.noindex)?(/|\$)" snap "$R/full")
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "a round without --apply names the build folder once, with the eight parts that would go, in their order: the folder of the explicit modules of the SDK is the last one" has "$T/out" \
    "^would-delete  *[0-9.]*GB $R/full (build output in a build folder that Satellites made, idle [0-9.]* h: Build/Intermediates.noindex, Build/Products, Index.noindex, ModuleCache.noindex, SDKStatCaches.noindex, SymbolCache.noindex, CompilationCache.noindex, SDKExplicitPrecompiledModules)\$"
  check "  and deletes nothing" [ -f "$R/full/Build/Products/sub/out.o" ]
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a round with --apply exits 0" is "$?" 0
  check "it deletes the eight parts of the build folder" cleaned "$R/full"
  check "  and nothing else in it: its logs, the results of test-change, SourcePackages, a folder and a file next to the parts in Build, a folder of another name, the files at its top and its origin file are as they were, byte for byte" \
    is "$(snap "$R/full")" "$before"
  check "  the build folder itself is still there" [ -d "$R/full" ]
  check "  its line names the parts that went" has "$T/out" "^deleted  *[0-9.]*GB $R/full (build output in a build folder that Satellites made, idle [0-9.]* h: Build/Intermediates.noindex, .*, CompilationCache.noindex, SDKExplicitPrecompiledModules)\$"
  old "$R/full"
  "$S/dev-cleanup" --only derived-data >"$T/out" 2>&1
  check "satellites cleanup offers what is left of that build folder for the Trash, once it is idle: with Xcode's info.plist in it, it is Xcode build output by its rules" has "$T/out" \
    "^would-delete derived-data .* $R/full (idle 72h, not in use)\$"
  # A part is a real folder under exactly its name: a file or a symlink of that name is none.
  mkbuilt "$R/odd" && echo "a file with the name of a part" >"$R/odd/SymbolCache.noindex" && ln -s "$E/target" "$R/odd/ModuleCache.noindex" &&
    mkdir -p "$R/odd/Build/Products.old" "$R/odd/Index" && echo x >"$R/odd/Build/Products.old/app" && echo x >"$E/target/keep" && old "$R/odd" "$E"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a file and a symlink with the name of a part, and folders with nearly such a name: a round deletes the one real part, and leaves these" test \
    ! -e "$R/odd/Build/Products" -a -f "$R/odd/SymbolCache.noindex" -a -L "$R/odd/ModuleCache.noindex" -a -f "$E/target/keep" -a -f "$R/odd/Build/Products.old/app" -a -d "$R/odd/Index"
  check "  its line names that one part" has "$T/out" "^deleted .* $R/odd (.*: Build/Products)\$"
  mkbuilt "$R/ro" && chmod 555 "$R/ro/Build/Products"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a part that may not be written (mode 555) goes like any other" test "$?" = 0 -a ! -e "$R/ro/Build/Products"
  # No setting adds a part, and a setting of the report adds no folder. (One setting of the automatic cleanup adds folders
  # with build folders, and no name that a round deletes there: auto_cleanup_build_roots.)
  mkparts "$R/set"
  AUTO_CLEANUP_PARTS=Logs,Extra AUTO_CLEANUP_EXTRA_PARTS=Logs CLEANUP_DERIVED_ROOTS=$R/set "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "no setting adds a part: with variables that name Logs and another folder, both are still there" test -f "$R/set/Logs/Build/build.log" -a -f "$R/set/Extra/keep.txt"

  # Rule 2: git data keeps the whole build folder, by its name alone. The round starts no git for that.
  for d in git-dir git-file git-case bare bare-top archive git-top git-build; do mkbuilt "$R/$d" && mkdir -p "$R/$d/Index.noindex" && echo x >"$R/$d/Index.noindex/i"; done
  mkdir -p "$R/git-dir/Build/Products/Lib/.git" && echo "gitdir: $E/target" >"$R/git-file/Index.noindex/.git"
  mkdir -p "$R/git-case/Build/Products/Deep/Er/.GIT" "$R/bare/Build/Products/repo/objects" && echo "ref: refs/heads/main" >"$R/bare/Build/Products/repo/HEAD"
  mkdir -p "$R/bare-top/Index.noindex/objects" && echo "ref: refs/heads/main" >"$R/bare-top/Index.noindex/HEAD"
  mkdir -p "$R/archive/Index.noindex/MyApp.xcarchive" "$R/git-top/.git" "$R/git-build/Build/.git"
  # A .git in Build keeps the parts next to Build too: here no part is in Build, only the index next to it.
  mkdir -p "$R/git-beside/Build/.git" "$R/git-beside/Index.noindex" && echo x >"$R/git-beside/Index.noindex/i" && mkmark "$R/git-beside"
  for d in git-dir git-file git-case bare bare-top archive git-top git-build git-beside; do old "$R/$d"; done
  before=$(snap "$R")
  ac_spy --apply >"$T/out" 2>&1
  check "a round over build folders with git data in a part, or above one: exit 0" is "$?" 0
  check "a .git folder in a part keeps the build folder: the line names it" kept "$R/git-dir" "it holds a git repository or checkout (Build/Products/Lib/.git): $stays"
  check "  and so does a .git file, as a linked worktree and a submodule have one" kept "$R/git-file" "it holds a git repository or checkout (Index.noindex/.git): $stays"
  check "  and one in other letter case, at any depth" kept "$R/git-case" "it holds a git repository or checkout (Build/Products/Deep/Er/.GIT): $stays"
  check "a folder in a part that holds HEAD and objects (a repository without a checkout) keeps the build folder" kept "$R/bare" \
    "it holds what looks like a git repository (Build/Products/repo has HEAD and objects): $stays"
  check "  and so does a part that holds them itself" kept "$R/bare-top" "it holds what looks like a git repository (Index.noindex has HEAD and objects): $stays"
  check "an Xcode archive in a part keeps the build folder" kept "$R/archive" "it holds an Xcode archive (Index.noindex/MyApp.xcarchive): $stays"
  check "a .git at the top of the build folder keeps it: its parts lie in a checkout" kept "$R/git-top" "it holds a .git at its top: it is a git checkout itself, or a repository: $stays"
  check "  and so does one in Build, above two of the parts" kept "$R/git-build" "its Build folder holds a .git: that folder is a git checkout, or a repository: $stays"
  check "  also where no part is in Build: the part next to Build stays" test -f "$R/git-beside/Index.noindex/i" -a \
    "$(grep -c "^kept  *$R/git-beside (its Build folder holds a .git: that folder is a git checkout, or a repository: $stays)\$" "$T/out")" = 1
  check "  no part of any of them went, also not a part without git data in it: every file is as it was" is "$(snap "$R")" "$before"
  check "the round started no git for these looks, and no other program: a look at names starts nothing" has "$T/out" "^started: *\$"
  # What cannot be read keeps the folder: a failed line, and exit 1.
  mkbuilt "$R/shut" && mkdir -p "$R/shut/Index.noindex/closed" "$R/shut/SymbolCache.noindex" && old "$R/shut" && chmod 000 "$R/shut/Index.noindex/closed"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  rc=$?
  check "a folder in a part that cannot be read: no part of the build folder goes, and that look failed (exit 1)" test "$rc" = 1 -a -f "$R/shut/Build/Products/app" -a -d "$R/shut/SymbolCache.noindex"
  check "  a line that starts with failed says so" has "$T/out" "^failed  *$R/shut (cannot read all of it (closed: Permission denied): it is kept)\$"
  chmod 700 "$R/shut/Index.noindex/closed"
  # A folder above the parts that holds a .git, up to the home folder: nothing is cleaned in such a shared build folder.
  mkdir -p "$HOME/co/.git" && mkroot "$HOME/co/derived" && mkbuilt "$HOME/co/derived/app"
  DERIVED_DATA_ROOT=$HOME/co/derived "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a shared build folder inside a git checkout: nothing in it is deleted (exit 0)" test "$?" = 0 -a -f "$HOME/co/derived/app/Build/Products/app"
  check "  the round says why" kept "$HOME/co/derived" "nothing in it is cleaned: it is inside a git checkout ($HOME/co holds a .git)"
  # The same in Xcode's DerivedData, with the second opt-in: a cache folder at its top is a part of that folder, and what
  # an earlier round left of one under a hidden name is finished there. A folder with the hidden name of version 0.2.0 is not.
  xdd "$X/App-home" && mkdir -p "$X/SymbolCache.noindex/sub/.git" "$X/SDKStatCaches.noindex" "$X/.satellites-deleting-part-00000000000000cc/d" \
    "$X/.satellites-deleting-0123456789abcdef/Build" "$X/CompilationCache.noindex.bak" "$X/App-home/SDKExplicitPrecompiledModules/x" "$X/SDKExplicitPrecompiledModules/x" &&
    echo x >"$X/SDKStatCaches.noindex/s" && echo x >"$X/.satellites-deleting-part-00000000000000cc/d/f" && echo m >"$X/App-home/SDKExplicitPrecompiledModules/x/m.pcm" &&
    echo m >"$X/SDKExplicitPrecompiledModules/x/m.pcm" && old "$X"
  "$S/auto-cleanup" --apply --xcode-caches >"$T/out" 2>&1
  check "with --xcode-caches: a cache folder at the top of Xcode's DerivedData goes, and what an earlier round left of one under a hidden name; and the build output of a folder of Xcode" test \
    ! -e "$X/SDKStatCaches.noindex" -a ! -e "$X/.satellites-deleting-part-00000000000000cc" -a ! -e "$X/App-home/Build/Products" -a -f "$X/App-home/info.plist"
  check "  the folder of the explicit modules of the SDK is a part of a folder of Xcode too: it goes with the other parts, and the line names it" test ! -e "$X/App-home/SDKExplicitPrecompiledModules" -a \
    "$(grep -c "^deleted .* $X/App-home (build output in a folder of Xcode's DerivedData, idle [0-9.]* h: Build/Intermediates.noindex, Build/Products, SDKExplicitPrecompiledModules)\$" "$T/out")" = 1
  check "  a folder of that name at the top of Xcode's DerivedData stays: a round clears four cache folders there, and this is none of them" [ -f "$X/SDKExplicitPrecompiledModules/x/m.pcm" ]
  check "  a cache folder with a .git in it stays, and the round says why" test -d "$X/SymbolCache.noindex/sub/.git" -a \
    "$(grep -c "^kept  *$X/SymbolCache.noindex (it holds a git repository or checkout (sub/.git))\$" "$T/out")" = 1
  check "  a folder with the hidden name of version 0.2.0 there is named, and stays; so does a folder with nearly the name of a cache folder" test -d "$X/.satellites-deleting-0123456789abcdef/Build" -a \
    -d "$X/CompilationCache.noindex.bak" -a "$(grep -c "^kept  *$X/.satellites-deleting-0123456789abcdef (it has the name of a delete that version 0\.2\.0 began" "$T/out")" = 1
  mkbuilt "$R/home-git" && xdd "$X/App-git" && old "$X/App-git" && : >"$HOME/.git"
  "$S/auto-cleanup" --apply --xcode-caches >"$T/out" 2>&1
  check "a home folder that is a git checkout itself (a .git in it): nothing is cleaned in the shared build folder" [ -f "$R/home-git/Build/Products/app" ]
  check "  the round says why" kept "$R" "nothing in it is cleaned: it is inside a git checkout ($HOME holds a .git)"
  check "  nor in Xcode's DerivedData, with the second opt-in: the round says so too" test -f "$X/App-git/Build/Products/app" -a \
    "$(grep -c "^kept  *$X (nothing in it is cleaned: it is inside a git checkout ($HOME holds a .git))\$" "$T/out")" = 1
  mkagent
  mkdir -p "$T/Co" && (cd "$T/Co" && "$S/build-folder" >/dev/null 2>"$T/err")
  check "  and satellites build-folder says so for the folder that it hands out" has "$T/err" \
    "^build-folder: the automatic cleanup will not clean $R/Co-$(bfkey "$T/Co"): nothing in $R is cleaned: it is inside a git checkout ($HOME holds a .git)\. satellites cleanup lists it\.\$"
  rm "$HOME/.git" "$HOME/Library/LaunchAgents/local.satellites.auto-cleanup.plist"
  mkdir -p "$T/outside" && mkroot "$T/outside/derived" && mkbuilt "$T/outside/derived/app" && mkdir -p "$T/outside/.git"
  DERIVED_DATA_ROOT=$T/outside/derived "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a shared build folder outside the home folder, with a .git in a folder above it: nothing is cleaned there either" test -f "$T/outside/derived/app/Build/Products/app" -a \
    "$(grep -c "^kept  *$T/outside/derived (nothing in it is cleaned: it is inside a git checkout ($T/outside holds a .git))\$" "$T/out")" = 1
  ac_py 'real = ac.os.lstat
def shut(path, *a, **k):
    if str(path).endswith("/.git") and "dir_fd" not in k:
        raise PermissionError(13, "Permission denied", path)
    return real(path, *a, **k)
ac.os.lstat = shut
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "when a folder above cannot be asked whether it holds a .git: nothing is cleaned (the folder with the lone .git above it aside, every build folder is as it was)" \
    test -f "$R/home-git/Build/Products/app" -a "$(grep -c "^kept  *$R (nothing in it is cleaned: it cannot be read (Permission denied))\$" "$T/out")" = 1

  # Rule 3: lock, idle, in use; then the rename to a hidden name in the build folder; then one more look; then the removal.
  mkroot "$HOME/one" && mkparts "$HOME/one/order"
  DERIVED_DATA_ROOT=$HOME/one ac_py 'import fcntl
seen = []
def name(fd):
    found = os.path.basename(fcntl.fcntl(fd, fcntl.F_GETPATH, bytes(1024)).split(b"\0")[0].decode())
    return "hidden" if ac.REST.fullmatch(found) else found
def spy(real, word, at):
    def call(*a, **k):
        seen.append(word + " " + name(a[at]))
        return real(*a, **k)
    return call
def renamed(real):
    def call(old, new, **k):
        seen.append("rename " + old + " to " + ("hidden in " + name(k["dst_dir_fd"]) if ac.REST.fullmatch(new) else new))
        return real(old, new, **k)
    return call
def removed(real):
    def call(parent, hidden, ident):
        seen.append("remove " + ("hidden in " + name(parent) if ac.REST.fullmatch(hidden) else hidden))
        return real(parent, hidden, ident)
    return call
ac.fcntl.flock, ac.look, ac.Round.in_use = spy(ac.fcntl.flock, "lock", 0), spy(ac.look, "look", 0), spy(ac.Round.in_use, "use", 2)
ac.os.rename, ac.remove_tree = renamed(ac.os.rename), removed(ac.remove_tree)
code = ac.main(["--apply"])
print("steps:", "; ".join(seen))
sys.exit(code)' >"$T/out" 2>&1
  check "the order of a delete: the lock of the whole round (on the folder of its log), the lock of the build folder, the look at its dates, the look at each part, the processes, the look at its dates once more; then each part is renamed to a hidden name in its own build folder, locked and looked at once more; the processes once more; then each part is looked at once more right before its removal, and the lock of the build folder is given back before the first removal" \
    has "$T/out" "^steps: lock satellites; lock order; look order; look Intermediates.noindex; look Products; look Index.noindex; look ModuleCache.noindex; look SDKStatCaches.noindex; look SymbolCache.noindex; look CompilationCache.noindex; look SDKExplicitPrecompiledModules; use order; look order; rename Intermediates.noindex to hidden in order; lock hidden; look hidden; rename Products to hidden in order; lock hidden; look hidden; .*rename SDKExplicitPrecompiledModules to hidden in order; lock hidden; look hidden; use order; look hidden; lock order; remove hidden in order; look hidden; remove hidden in order; .*look hidden; remove hidden in order\$"
  check "  eight removals, each right after a look at that part" is "$(grep '^steps: ' "$T/out" | grep -o 'look hidden; \(lock order; \)\{0,1\}remove hidden in order' | wc -l | tr -d ' ')" 8
  check "  eight renames, each before the first removal" is "$(grep '^steps: ' "$T/out" | sed 's/; remove hidden.*//' | grep -o 'rename [A-Za-z.]* to hidden in order' | wc -l | tr -d ' ')" 8
  check "  and the parts went" cleaned "$HOME/one/order"
  # Right before the first rename the round reads the dates of the whole build folder once more: here a .git that
  # appears in a part after the first look at it, while the round asks for the processes. Nothing is renamed.
  mkbuilt "$R/late" && mkdir -p "$R/late/Index.noindex" && echo x >"$R/late/Index.noindex/i" && old "$R/late"
  LATE=$R/late ac_py 'real = ac.Round.in_use
def then_git(self, path, *more):
    used = real(self, path, *more)
    if path == os.environ["LATE"] and not os.path.exists(path + "/Build/Products/Lib"):
        os.makedirs(path + "/Build/Products/Lib/.git")
    return used
ac.Round.in_use = then_git
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "a .git that appears in a part after the first look at it, and before its rename: the look right before the first rename sees that the build folder changed, and nothing is deleted (exit 0)" \
    test "$?" = 0 -a -f "$R/late/Build/Products/app" -a -d "$R/late/Build/Products/Lib/.git" -a -f "$R/late/Index.noindex/i"
  check "  nothing was renamed: nothing is under a hidden name" [ -z "$(find "$R/late" -name '.satellites-*-part-*')" ]
  check "  the round says why" kept "$R/late" "something in it changed since the round read its dates: $stays"
  # And so for a file that names the build folder (Xcode's info.plist) that is gone by then, in a folder that the person listed.
  xdd "$HOME/listed/gone-plist" && old "$HOME/listed"
  AUTO_CLEANUP_BUILD_ROOTS=$HOME/listed during "$HOME/listed/gone-plist" 1 "mv '$HOME/listed/gone-plist/info.plist' '$T/saved.plist' && touch -t 202001010000 '$HOME/listed/gone-plist'"
  check "the info.plist of a build folder in a listed folder, moved away while the round asks for the processes: nothing is deleted (exit 0)" test "$?" = 0 -a \
    -f "$HOME/listed/gone-plist/Build/Products/app" -a -z "$(find "$HOME/listed/gone-plist" -name '.satellites-*-part-*')"
  check "  the round says why" kept "$HOME/listed/gone-plist" "it is no build folder anymore (the file that showed it is gone): $stays"
  # And so does a process that uses the folder by then.
  mkbuilt "$R/busy"
  BUSY_BF=$R/busy ac_py 'real, calls = ac.Round.in_use, []
def second(self, path, *more):
    used = real(self, path, *more)
    if path == os.environ["BUSY_BF"]:
        calls.append(1)
        return used if len(calls) == 1 else "a process has a file open in it, or names it"
    return used
ac.Round.in_use = second
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "a process that uses the build folder once its parts have their hidden names: every part goes back, and nothing is deleted" \
    test -f "$R/busy/Build/Products/app" -a -z "$(find "$R/busy" -name '.satellites-deleting-*')"
  check "  the round says why" kept "$R/busy" "a process has a file open in it, or names it: every part of it is back under its own name, and nothing in it was deleted"
  # The rest of an interrupted delete is finished in a build folder also while that folder is in use again by its date.
  mkbuilt "$R/again" && mkdir -p "$R/again/.satellites-deleting-part-00000000000000aa/Debug" "$R/again/.satellites-deleting-part-00000000000000bb/Lib/.git" &&
    echo x >"$R/again/.satellites-deleting-part-00000000000000aa/Debug/app" && old "$R/again" && touch "$R/again/.satellites-build"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "what an earlier round left of a part, in a build folder that was handed out again since: the round removes it, and leaves the build output of now" \
    test ! -e "$R/again/.satellites-deleting-part-00000000000000aa" -a -f "$R/again/Build/Products/app"
  check "  a rest that holds a .git is not removed: the round names it, for a person to look at" test -d "$R/again/.satellites-deleting-part-00000000000000bb/Lib/.git" -a \
    "$(grep -c "^kept  *$R/again/.satellites-deleting-part-00000000000000bb (the rest of a delete that an earlier round began: it holds a git repository or checkout (Lib/.git)\. Look at it, and delete it by hand)\$" "$T/out")" = 1
  # The eighth part gets the same look as the other seven.
  mkbuilt "$R/eighth-git" && mkdir -p "$R/eighth-git/SDKExplicitPrecompiledModules/x/.git" && old "$R/eighth-git"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a .git in SDKExplicitPrecompiledModules: no part of that build folder goes (exit 0)" test "$?" = 0 -a -d "$R/eighth-git/SDKExplicitPrecompiledModules/x/.git" -a \
    -f "$R/eighth-git/Build/Products/app"
  check "  the round says why" kept "$R/eighth-git" "it holds a git repository or checkout (SDKExplicitPrecompiledModules/x/.git): $stays"
  chmod -R u+rwx "$R" 2>/dev/null
  unset HEALTH_LOW_FREE_GB
}

# Between a look and a delete, minutes can pass: a round reads every file of a build folder, and asks lsof and ps.
# By then a person, or a tool, can have moved the build folder or its Build folder (into a checkout), or made a
# .git. So right before each rename, and right before each removal, a round asks once more: every folder on the
# way to the part is still the one that it opened, at its place (the shared build folder, the build folder in it,
# Build in that, the part), no folder above the part holds a .git, and the part holds no git data. Else nothing
# more goes in that build folder, the parts that are still there are back under their own names, and a line says
# why. And a part that holds a build folder of Satellites (its .satellites-build file, or the .satellites-root
# file of a shared one) is kept like a part with git data: no round deletes a marked build folder whole.
during() { # folder nth command -> one round with --apply (or with the options in $AC_ARGS), in which the shell command runs right after the nth look at the processes that use that folder (1: before its parts are renamed; 2: once they have their hidden names)
  DURING=$1 NTH=$2 THEN=$3 ac_py 'import subprocess
real, calls = ac.Round.in_use, []
def then(self, path, *more):
    used = real(self, path, *more)
    if path == os.environ["DURING"]:
        calls.append(1)
        if len(calls) == int(os.environ["NTH"]):
            subprocess.run(["/bin/bash", "-c", os.environ["THEN"]], check=True)
    return used
ac.Round.in_use = then
sys.exit(ac.main(os.environ.get("AC_ARGS", "--apply").split()))' >"$T/out" 2>&1
}
looking() { # folder nth command -> one round with --apply, in which the shell command runs at the end of the nth look into what the round removes in that build folder. For a part: 1 the look under its own name, 2 the one under its hidden name, 3 the last one, right before its removal. For what an earlier round left of a part: 1 its first look, 2 the last one, right before its removal
  LOOKING=$1 NTH=$2 THEN=$3 ac_py 'import subprocess
real, calls = ac.look, []
def then(fd, keeps=ac.ARCHIVES, at=""):
    found = real(fd, keeps, at)
    if keeps & ac.REPOS and os.path.dirname(ac.satlib.kernel_path(fd) or "") in (os.environ["LOOKING"], os.environ["LOOKING"] + "/Build"):
        calls.append(1)
        if len(calls) == int(os.environ["NTH"]):
            subprocess.run(["/bin/bash", "-c", os.environ["THEN"]], check=True)
    return found
ac.look = then
sys.exit(ac.main(os.environ.get("AC_ARGS", "--apply").split()))' >"$T/out" 2>&1
}
test_auto_cleanup_chain() {
  new_env auto_cleanup_chain
  local R=$HOME/.derived X=$HOME/Library/Developer/Xcode/DerivedData W=$HOME/work/repo B before rc stays="no part of this build folder goes while that is there"
  local git="GIT_CEILING_DIRECTORIES=$T GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null git"
  local back="every part of it is back under its own name, and nothing in it was deleted" gone="is not the folder that this round opened anymore (it was moved away, or replaced)"
  kept() { has "$T/out" "^kept  *$1 ($2)\$"; } # folder reason -> the round says that this folder is kept, with this reason
  staged() { tgit "$W" status --porcelain 2>/dev/null | grep -c "^$1\$"; } # line -> how often git status of the repository has this line
  export HEALTH_LOW_FREE_GB=0
  config "# a round that deletes needs a config file\n"
  mkroot "$R" && mkdir -p "$HOME/work"
  if ! mkrepo "$W"; then
    skip "git cannot make a repository here: the last looks of a round before a delete were not tested"
    return
  fi
  # The build folder itself, moved into a checkout while the round asks for the processes: a file of it is staged there.
  mkbuilt "$R/moved-out" && echo "saved" >"$R/moved-out/Build/Products/important.bin" && old "$R/moved-out"
  during "$R/moved-out" 1 "mv '$R/moved-out' '$W/saved-build' && $git -C '$W' add -f saved-build/Build/Products/important.bin"
  check "a build folder that is moved into a checkout while a round asks which processes use it, with a file of it staged there: the round goes on (exit 0)" is "$?" 0
  check "  nothing in it is deleted at its new place: the file is there, and git still shows it as staged" test \
    "$(cat "$W/saved-build/Build/Products/important.bin" 2>/dev/null)" = saved -a "$(staged 'A  saved-build/Build/Products/important.bin')" = 1
  check "  nothing is left there under a hidden name" [ -z "$(find "$W/saved-build" -name '.satellites-deleting-*' 2>&1)" ]
  check "  the round says why" kept "$R/moved-out" "$R/moved-out $gone: $back"
  check "  and its log has that line" has "$(aclog)" " kept  *$R/moved-out ($R/moved-out $gone: $back)\$"
  # Its Build folder, moved into a checkout meanwhile: a file in a part is staged there, and changed again.
  mkbuilt "$R/build-out" && echo "a draft" >"$R/build-out/Build/Products/Draft.swift" && old "$R/build-out"
  during "$R/build-out" 1 "mv '$R/build-out/Build' '$W/Build' && $git -C '$W' add -f Build/Products/Draft.swift && echo 'changed since' >'$W/Build/Products/Draft.swift'"
  check "the Build folder of a build folder, moved into a checkout meanwhile, with a file in a part staged there and changed again: nothing in it is deleted (exit 0)" test "$?" = 0 -a \
    "$(cat "$W/Build/Products/Draft.swift" 2>/dev/null)" = "changed since" -a "$(staged 'AM Build/Products/Draft.swift')" = 1 -a -f "$W/Build/Products/app"
  check "  the round says why: the look right before the first rename sees that the build folder changed" kept "$R/build-out" "something in it changed since the round read its dates: $stays"
  # A .git that is made above a part meanwhile.
  mkbuilt "$R/git-late"
  during "$R/git-late" 1 "mkdir '$R/git-late/Build/.git'"
  check "a .git that is made in the Build folder while a round asks which processes use the build folder: no part goes (exit 0)" test "$?" = 0 -a \
    -f "$R/git-late/Build/Products/app" -a -z "$(find "$R/git-late" -name '.satellites-deleting-*')"
  check "  the round says why: it asks for a .git above the parts once more after that look" kept "$R/git-late" "its Build folder holds a .git: that folder is a git checkout, or a repository: $stays"
  # The same once the parts have their hidden names: the round asks for the processes once more then, and looks
  # right before each removal. Every part that is still there goes back under its own name.
  mkbuilt "$R/moved-late" && mkdir -p "$R/moved-late/Index.noindex" && echo x >"$R/moved-late/Index.noindex/i" && old "$R/moved-late"
  during "$R/moved-late" 2 "mv '$R/moved-late' '$W/late-build'"
  check "a build folder that is moved into a checkout once its parts have their hidden names: every part is back under its own name there, and nothing is deleted (exit 0)" test "$?" = 0 -a \
    -f "$W/late-build/Build/Products/app" -a -f "$W/late-build/Index.noindex/i" -a -z "$(find "$W/late-build" -name '.satellites-deleting-*' 2>&1)"
  check "  the round says why" kept "$R/moved-late" "$R/moved-late $gone: $back"
  mkbuilt "$R/git-hidden"
  during "$R/git-hidden" 2 "for d in '$R/git-hidden'/.satellites-deleting-part-*; do mkdir -p \"\$d/Lib/.git\"; done"
  check "a .git that is made in a part once it has its hidden name: the look right before the removal finds it, the part is back under its own name with it, and nothing is deleted (exit 0)" test "$?" = 0 -a \
    -d "$R/git-hidden/Build/Products/Lib/.git" -a -f "$R/git-hidden/Build/Products/app" -a -z "$(find "$R/git-hidden" -name '.satellites-deleting-*')"
  check "  the round says why" kept "$R/git-hidden" "it holds a git repository or checkout (Build/Products/Lib/.git): $back"
  # The folder that held a part counts too, once the part has its hidden name: the part goes back into it.
  mkbuilt "$R/build-late"
  during "$R/build-late" 2 "mv '$R/build-late/Build' '$W/LateBuild'"
  check "the Build folder of a build folder, moved into a checkout once its part has its hidden name: the part goes back into it under its own name, and nothing is deleted (exit 0)" test "$?" = 0 -a \
    -f "$W/LateBuild/Products/app" -a -z "$(find "$R/build-late" -name '.satellites-deleting-*')"
  check "  the round says why" kept "$R/build-late" "$R/build-late/Build $gone: $back"
  mkbuilt "$R/git-above"
  during "$R/git-above" 2 "mkdir '$R/git-above/Build/.git'"
  check "a .git that is made in the Build folder once its part has its hidden name: the part goes back into it, and nothing is deleted (exit 0)" test "$?" = 0 -a \
    -f "$R/git-above/Build/Products/app" -a -z "$(find "$R/git-above" -name '.satellites-deleting-*')"
  check "  the round says why" kept "$R/git-above" "$R/git-above/Build holds a .git by now: $back"
  # A build folder that build-folder hands out once its parts have their hidden names: the date of its file is read once more then.
  mkbuilt "$R/handed-late" && mkdir -p "$R/handed-late/Index.noindex" && echo x >"$R/handed-late/Index.noindex/i" && old "$R/handed-late"
  during "$R/handed-late" 2 "touch '$R/handed-late/.satellites-build'"
  check "a build folder whose file gets the date of now once its parts have their hidden names (it was handed out): every part is back under its own name, and nothing is deleted (exit 0)" \
    test "$?" = 0 -a -f "$R/handed-late/Build/Products/app" -a -f "$R/handed-late/Index.noindex/i" -a -z "$(find "$R/handed-late" -name '.satellites-*-part-*')"
  check "  without a line: the build gets the folder as it was" is "$(grep -c "$R/handed-late" "$T/out")" 0
  # The Build folder counts for the parts next to it too: here the one part is the index, at the top of the build folder.
  mkdir -p "$R/beside-late/Build" "$R/beside-late/Index.noindex" && echo x >"$R/beside-late/Index.noindex/i" && mkmark "$R/beside-late" && old "$R/beside-late"
  during "$R/beside-late" 2 "mkdir '$R/beside-late/Build/.git'"
  check "a .git that is made in the Build folder once a part next to Build has its hidden name: the part goes back under its own name, and nothing is deleted (exit 0)" test "$?" = 0 -a \
    -f "$R/beside-late/Index.noindex/i" -a -z "$(find "$R/beside-late" -name '.satellites-deleting-*')"
  check "  the round says why" kept "$R/beside-late" "$R/beside-late/Build holds a .git by now: $back"
  # A part that cannot go back, because its own name is taken again: the line of the build folder does not say that it is back.
  mkbuilt "$R/stuck"
  during "$R/stuck" 2 "for d in '$R/stuck'/.satellites-deleting-part-*; do mkdir -p \"\$d/Lib/.git\"; done; mkdir -p '$R/stuck/Build/Products' && echo new >'$R/stuck/Build/Products/new'"
  check "a part that must go back under its own name, where a build made that folder anew meanwhile: it gets a name that no round removes, what the build made is as it was, and that part of the round failed (exit 1)" test "$?" = 1 -a \
    -n "$(find "$R/stuck" -maxdepth 1 -name '.satellites-kept-part-*')" -a -z "$(find "$R/stuck" -maxdepth 1 -name '.satellites-deleting-part-*')" -a "$(cat "$R/stuck/Build/Products/new" 2>/dev/null)" = new
  check "  a line that starts with failed names the part where it is, and the line of the build folder does not say that every part is back" test \
    "$(grep -c "^failed  *$R/stuck/.satellites-kept-part-[0-9a-f]* (was Build/Products: it could not be put back under its own name (.*), and no round removes it under this name\. Look at it, and move it back or delete it by hand)\$" "$T/out")" = 1 -a \
    "$(grep -c "^kept  *$R/stuck (it holds a git repository or checkout (Build/Products/Lib/.git): it is kept, but not every part of it is back under its own name: see the line above that starts with \"failed\")\$" "$T/out")" = 1
  rm -rf "$R/stuck/Build/Products" && old "$R/stuck" && "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  the next round leaves that part as it is, with what it holds, though its own name is free again: it waits for a person" test \
    -d "$(find "$R/stuck" -maxdepth 1 -name '.satellites-kept-part-*')/Lib/.git" -a -f "$(find "$R/stuck" -maxdepth 1 -name '.satellites-kept-part-*')/app"
  check "  and names it in a kept line, with the command that moves it to the Trash" has "$T/out" \
    "^kept  *$R/stuck/\.satellites-kept-part-[0-9a-f]\{16\} (a part that a round could not put back under its own name, and that no round removes\. Look at what it holds, keep what you need, and remove it by hand: mv .*\.satellites-kept-part-[0-9a-f]\{16\}'\{0,1\} ~/\.Trash/ (its space comes free when you empty the Trash))\$"
  # Two parts that cannot go back, and a reader of the lines that is gone: every part gets its name first, and the lines
  # come after. So the second part gets it too, though the line of the first one could not be printed.
  B=$HOME/piped && mkroot "$B" && mkbuilt "$B/two" && mkdir -p "$B/two/Build/Intermediates.noindex" && echo x >"$B/two/Build/Intermediates.noindex/o" && old "$B/two"
  DURING=$B/two DERIVED_DATA_ROOT=$B ac_py 'real, calls = ac.Round.in_use, []
def then(self, path, *more):
    used = real(self, path, *more)
    if path == os.environ["DURING"]:
        calls.append(1)
        if len(calls) == 2:  # the parts have their hidden names: a .git in each keeps them, and a build makes both folders anew
            for name in filter(ac.REST.fullmatch, os.listdir(path)):
                os.makedirs(os.path.join(path, name, "Lib", ".git"))
            for part in ("Build/Products", "Build/Intermediates.noindex"):
                os.makedirs(os.path.join(path, part))
                open(os.path.join(path, part, "new"), "w").write("new\n")
    return used
ac.Round.in_use = then
reader, writer = os.pipe()
os.close(reader)
os.dup2(writer, 1)  # the reader of the lines is gone
try:
    ac.main(["--apply"])
except BrokenPipeError:
    os._exit(141)
os._exit(0)' 2>"$T/err"
  check "two parts that cannot go back under their own names, and a reader of the lines that is gone: the round ends at its first line (exit 141)" is "$?" 141
  check "  both parts have the name that no round removes, and none is left under the hidden name that a later round removes" test \
    "$(find "$B/two" -maxdepth 1 -name '.satellites-kept-part-*' | wc -l | tr -d ' ')" = 2 -a -z "$(find "$B/two" -maxdepth 1 -name '.satellites-deleting-part-*')"
  DERIVED_DATA_ROOT=$B "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  the next round keeps both, and names each one in a kept line (exit 0)" test "$?" = 0 -a \
    "$(find "$B/two" -maxdepth 2 -path '*/.satellites-kept-part-*/Lib' | wc -l | tr -d ' ')" = 2 -a \
    "$(grep -c "^kept  *$B/two/\.satellites-kept-part-[0-9a-f]\{16\} (a part that a round could not put back under its own name, and that no round removes\. " "$T/out")" = 2
  # A file that a build writes into a part after the round read the dates of the build folder: each look at a part
  # under its hidden name reads the dates in it once more, the last one right before the removal.
  mkbuilt "$R/written-late" && mkdir -p "$R/written-late/Index.noindex" && echo x >"$R/written-late/Index.noindex/i" && old "$R/written-late"
  during "$R/written-late" 1 "echo new >'$R/written-late/Build/Products/new.o'"
  check "a file that is written into a part while a round asks which processes use the build folder, after it read the dates: every part stays under its own name, with that file, and nothing is deleted (exit 0)" test "$?" = 0 -a \
    "$(cat "$R/written-late/Build/Products/new.o" 2>/dev/null)" = new -a -f "$R/written-late/Build/Products/app" -a -f "$R/written-late/Index.noindex/i" -a -z "$(find "$R/written-late" -name '.satellites-deleting-*')"
  check "  the round says why: the look right before the first rename reads the dates of the whole build folder once more" kept "$R/written-late" "something in it changed since the round read its dates: $stays"
  mkbuilt "$R/written-last"
  looking "$R/written-last" 2 "for d in '$R/written-last'/.satellites-deleting-part-*; do echo new >\"\$d/new.o\"; done"
  check "  and so with a file that is written into a part at the end of the look under its hidden name: the last look, right before the removal, reads the dates once more (exit 0)" test "$?" = 0 -a \
    "$(cat "$R/written-last/Build/Products/new.o" 2>/dev/null)" = new -a -f "$R/written-last/Build/Products/app" -a -z "$(find "$R/written-last" -name '.satellites-deleting-*')"
  check "    the round says why" kept "$R/written-last" "something in its Build/Products changed since the round read its dates: $back"
  # A round that is told to end: SIGTERM (launchd stops the job, as when the cleanup is switched off) and SIGHUP end
  # it as Ctrl-C does, by an exception. So every part that has its hidden name, and in which no removal has begun,
  # goes back under its own name first.
  told() { # folder signal [removing] -> one round with --apply that gets the signal in that build folder of two parts: with the second look at the processes that use it, once the parts have their hidden names; with "removing", as the removal of its first part begins
    mkbuilt "$1" && mkdir -p "$1/Index.noindex" && echo x >"$1/Index.noindex/i" && old "$1"
    TOLD=$1 SIG=SIG$2 AT=${3:-used} ac_py 'import signal
signal.signal(signal.SIGHUP, signal.SIG_DFL)  # also where the tests themselves run with an ignored hangup (nohup)
used, remove, asked = ac.Round.in_use, ac.remove_tree, []
def end(at):
    if at == os.environ["AT"]:
        os.kill(os.getpid(), getattr(signal, os.environ["SIG"]))
def in_use(self, path, *more):
    found = used(self, path, *more)
    asked.append(path)
    if path == os.environ["TOLD"] and asked.count(path) == 2:
        end("used")
    return found
def removing(parent, name, ident):
    if os.path.samestat(os.fstat(parent), os.stat(os.environ["TOLD"])):
        end("removing")
    remove(parent, name, ident)
ac.Round.in_use, ac.remove_tree = in_use, removing
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  }
  whole() { [ -f "$1/Build/Products/app" ] && [ -f "$1/Index.noindex/i" ] && [ -z "$(find "$1" -name '.satellites-deleting-*')" ]; } # folder -> its two parts are under their own names, and nothing in it has a hidden one
  for d in TERM HUP; do
    told "$R/told-$d" "$d"
    check "a round that gets SIG$d once the parts of a build folder have their hidden names ends there (exit 128 + the signal)" is "$?" "$((128 + $(kill -l "$d")))"
    check "  every part is back under its own name first, and nothing was deleted" whole "$R/told-$d"
  done
  mkbuilt "$R/told-look" && mkdir -p "$R/told-look/Index.noindex" && echo x >"$R/told-look/Index.noindex/i" && old "$R/told-look"
  looking "$R/told-look" 5 "kill -TERM \$PPID"
  check "  and so with a signal during the last look into the first part, right before its removal (the fifth look into the two parts; exit 143)" is "$?" 143
  check "    every part is back under its own name first, and nothing was deleted" whole "$R/told-look"
  told "$R/told-removing" TERM removing
  check "a round that is told to end as the removal of the first part begins: that part stays under its hidden name, for a later round, and the part after it is back under its own name" test "$?" = 143 -a \
    ! -e "$R/told-removing/Build/Products" -a -f "$R/told-removing"/.satellites-deleting-part-*/app -a -f "$R/told-removing/Index.noindex/i" -a \
    "$(find "$R/told-removing" -maxdepth 1 -name '.satellites-deleting-*' | wc -l | tr -d ' ')" = 1
  # A build folder that is moved away while its first part is removed, which can take minutes: the look before the next removal.
  mkbuilt "$R/moved-between" && mkdir -p "$R/moved-between/Index.noindex" && echo x >"$R/moved-between/Index.noindex/i" && old "$R/moved-between"
  MOVED=$R/moved-between ASIDE=$W/between-build ac_py 'real = ac.remove_tree
def then_moved(parent, name, ident):
    real(parent, name, ident)
    if os.path.isdir(os.environ["MOVED"]) and os.path.samestat(os.fstat(parent), os.stat(os.environ["MOVED"])):
        os.rename(os.environ["MOVED"], os.environ["ASIDE"])
ac.remove_tree = then_moved
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "a build folder that is moved into a checkout while its first part is removed: the part after it is back under its own name there, and is not deleted (exit 0)" test "$?" = 0 -a \
    ! -e "$W/between-build/Build/Products" -a -f "$W/between-build/Index.noindex/i" -a -z "$(find "$W/between-build" -name '.satellites-deleting-*' 2>&1)"
  check "  the round says why, and has a line for the part that went before" test \
    "$(grep -c "^kept  *$R/moved-between ($R/moved-between $gone: the parts that were not removed yet are back under their own names, and nothing more in it was deleted)\$" "$T/out")" = 1 -a \
    "$(grep -c "^deleted .* $R/moved-between (.*: Build/Products)\$" "$T/out")" = 1
  # What an earlier round left of a part is removed after the same looks.
  mkbuilt "$R/rest-moved" && mkdir -p "$R/rest-moved/.satellites-deleting-part-00000000000000dd/Debug" && echo x >"$R/rest-moved/.satellites-deleting-part-00000000000000dd/Debug/app" &&
    old "$R/rest-moved" && touch "$R/rest-moved/.satellites-build"
  during "$R/rest-moved" 1 "mv '$R/rest-moved' '$W/rest-build'"
  check "what an earlier round left of a part, in a build folder that is moved into a checkout while the round asks which processes use it: it is not removed (exit 0)" test "$?" = 0 -a \
    -f "$W/rest-build/.satellites-deleting-part-00000000000000dd/Debug/app"
  check "  the round says why" kept "$R/rest-moved/.satellites-deleting-part-00000000000000dd" "the rest of a delete that an earlier round began: $R/rest-moved $gone"
  check "  and its log has that line" has "$(aclog)" " kept  *$R/rest-moved/.satellites-deleting-part-00000000000000dd (the rest of a delete that an earlier round began: $R/rest-moved $gone)\$"
  # The last look into a part reads every file of it, which can take minutes too: the way to the part is asked once
  # more after that look, right before the removal. Here the folder is moved, or a .git is made, at the end of that look.
  mkbuilt "$R/look-moved" && echo "a draft" >"$R/look-moved/Build/Products/Draft.swift" && old "$R/look-moved"
  looking "$R/look-moved" 3 "mv '$R/look-moved' '$W/look-build'"
  check "a build folder that is moved into a checkout during the last look into its part: nothing in it is deleted at its new place (exit 0)" test "$?" = 0 -a \
    "$(cat "$W/look-build/Build/Products/Draft.swift" 2>/dev/null)" = "a draft" -a -f "$W/look-build/Build/Products/app"
  check "  the part is back under its own name there: nothing is left under a hidden one" [ -z "$(find "$W/look-build" -name '.satellites-deleting-*' 2>&1)" ]
  check "  the round says why" kept "$R/look-moved" "$R/look-moved $gone: $back"
  mkbuilt "$R/look-git" && echo "a draft" >"$R/look-git/Build/Products/Draft.swift" && old "$R/look-git"
  looking "$R/look-git" 3 "mkdir '$R/look-git/.git'"
  check "a .git that is made at the top of a build folder during the last look into its part: the part is back under its own name, and nothing is deleted (exit 0)" test "$?" = 0 -a \
    "$(cat "$R/look-git/Build/Products/Draft.swift" 2>/dev/null)" = "a draft" -a -z "$(find "$R/look-git" -name '.satellites-deleting-*')"
  check "  the round says why" kept "$R/look-git" "$R/look-git holds a .git by now: $back"
  mkbuilt "$R/look-build-git" && echo "a draft" >"$R/look-build-git/Build/Products/Draft.swift" && old "$R/look-build-git"
  looking "$R/look-build-git" 3 "mkdir '$R/look-build-git/Build/.git'"
  check "  and so with a .git that is made in its Build folder during that look (exit 0)" test "$?" = 0 -a \
    "$(cat "$R/look-build-git/Build/Products/Draft.swift" 2>/dev/null)" = "a draft" -a -z "$(find "$R/look-build-git" -name '.satellites-deleting-*')"
  check "    the round says why" kept "$R/look-build-git" "$R/look-build-git/Build holds a .git by now: $back"
  # The same for what an earlier round left of a part: its last look, right before its removal.
  rested() { # folder -> a build folder that was handed out again, with what an earlier round left of a part in it
    mkbuilt "$1" && mkdir -p "$1/.satellites-deleting-part-00000000000000ee/Debug" && echo "a draft" >"$1/.satellites-deleting-part-00000000000000ee/Debug/Draft.swift" &&
      old "$1" && touch "$1/.satellites-build"
  }
  rested "$R/rest-look"
  looking "$R/rest-look" 2 "mv '$R/rest-look' '$W/rest-look-build'"
  check "what an earlier round left of a part, in a build folder that is moved into a checkout during the last look into it: it is not removed (exit 0)" test "$?" = 0 -a \
    "$(cat "$W/rest-look-build/.satellites-deleting-part-00000000000000ee/Debug/Draft.swift" 2>/dev/null)" = "a draft"
  check "  the round says why" kept "$R/rest-look/.satellites-deleting-part-00000000000000ee" "the rest of a delete that an earlier round began: $R/rest-look $gone"
  rested "$R/rest-look-git"
  looking "$R/rest-look-git" 2 "mkdir '$R/rest-look-git/.git'"
  check "  nor is it where a .git is made at the top of its build folder during that look (exit 0)" test "$?" = 0 -a \
    "$(cat "$R/rest-look-git/.satellites-deleting-part-00000000000000ee/Debug/Draft.swift" 2>/dev/null)" = "a draft"
  check "    the round says why" kept "$R/rest-look-git/.satellites-deleting-part-00000000000000ee" "the rest of a delete that an earlier round began: $R/rest-look-git holds a .git by now"
  # A .git that appears above the shared build folder ends the work in it: the folder is asked as at the start of the round.
  mkbuilt "$R/home-git"
  during "$R/home-git" 2 ": >'$HOME/.git'"
  rc=$?
  rm -f "$HOME/.git"
  check "a .git that appears in the home folder once the parts have their hidden names: every part is back, nothing is deleted, and that part of the round failed (exit 1)" test "$rc" = 1 -a \
    -f "$R/home-git/Build/Products/app" -a -z "$(find "$R/home-git" -name '.satellites-deleting-*')"
  check "  a line that starts with failed says why" has "$T/out" \
    "^failed  *build folders that Satellites made (RuntimeError: nothing more is cleaned in $R: it is inside a git checkout ($HOME holds a .git); the rest of this part was not done)\$"

  # The same in Xcode's DerivedData, with the second opt-in: a folder of Xcode, and a cache folder at its top.
  xdd "$X/App-moved" && old "$X"
  AC_ARGS="--apply --xcode-caches" during "$X/App-moved" 1 "mv '$X/App-moved' '$W/xcode-build'"
  check "a folder of Xcode's DerivedData that is moved into a checkout while a round with the second opt-in asks which processes use it: nothing in it is deleted (exit 0)" test "$?" = 0 -a \
    -f "$W/xcode-build/Build/Products/app" -a -f "$W/xcode-build/Build/Intermediates.noindex/f"
  check "  the round says why" kept "$X/App-moved" "$X/App-moved $gone: $back"
  mkdir -p "$X/SymbolCache.noindex" && echo x >"$X/SymbolCache.noindex/s" && old "$X"
  AC_ARGS="--apply --xcode-caches" during "$X/SymbolCache.noindex" 1 "mv '$X/SymbolCache.noindex' '$W/symbols'"
  check "a cache folder at the top of Xcode's DerivedData that is moved away meanwhile: it is not deleted at its new place (exit 0)" test "$?" = 0 -a -f "$W/symbols/s"
  check "  the round says why" kept "$X" "$X/SymbolCache.noindex $gone: $back"

  # A build folder of Satellites inside a part: no round deletes a marked build folder whole.
  mkbuilt "$R/outer" && mkdir -p "$R/outer/Build/Products/inner" && mkmark "$R/outer/Build/Products/inner" build-folder && echo "my notes" >"$R/outer/Build/Products/inner/notes.txt" && old "$R/outer"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a build folder of Satellites inside a part of another one: the part stays, and that folder with it, whole (exit 0)" test "$?" = 0 -a \
    "$(cat "$R/outer/Build/Products/inner/notes.txt" 2>/dev/null)" = "my notes" -a -f "$R/outer/Build/Products/inner/.satellites-build" -a -f "$R/outer/Build/Products/app"
  check "  the round says why" kept "$R/outer" "it holds a folder that Satellites marked as a build folder, or as a shared one (Build/Products/inner/.satellites-build): $stays"
  # A build folder inside a part that nobody marked: one that someone named for a build (xcodebuild -derivedDataPath,
  # test-change --derived-data), which Satellites marks in no way. A round tells it by what a build leaves in its
  # folder: Xcode's info.plist (a property list with a WorkspacePath), a SourcePackages folder, the test-change-runs
  # folder of test-change, the .satellites-run file of one of its runs. Each one keeps its part, and with it every
  # part of the build folder around it.
  nest() { # folder part -> a build folder of Satellites with a folder "inner" in that part, which holds a draft, and with one more part
    mkbuilt "$1" && mkdir -p "$1/$2/inner" "$1/SymbolCache.noindex" && echo "a draft" >"$1/$2/inner/Draft.swift" && echo x >"$1/SymbolCache.noindex/s"
  }
  nest "$R/nest-plist" Build/Products && /usr/bin/plutil -create binary1 "$R/nest-plist/Build/Products/inner/info.plist" &&
    /usr/bin/plutil -insert WorkspacePath -string /tmp/MyApp/MyApp.xcodeproj "$R/nest-plist/Build/Products/inner/info.plist"
  nest "$R/nest-packages" Index.noindex && mkdir -p "$R/nest-packages/Index.noindex/inner/SourcePackages"
  nest "$R/nest-runs" Build/Intermediates.noindex && mkdir -p "$R/nest-runs/Build/Intermediates.noindex/inner/test-change-runs"
  nest "$R/nest-run" ModuleCache.noindex && mkdir -p "$R/nest-run/ModuleCache.noindex/inner/run-1" && echo complete >"$R/nest-run/ModuleCache.noindex/inner/run-1/.satellites-run"
  # What a build writes into a part anyway is no such sign: the Info.plist of an app, which names no workspace; an
  # info.plist that is cut off in the middle; files with the names of those two folders.
  nest "$R/nest-none" Build/Products && mkdir -p "$R/nest-none/Build/Products/MyApp.app" "$R/nest-none/Build/Products/cut" &&
    /usr/bin/plutil -create xml1 "$R/nest-none/Build/Products/MyApp.app/Info.plist" && /usr/bin/plutil -insert CFBundleName -string MyApp "$R/nest-none/Build/Products/MyApp.app/Info.plist" &&
    printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>WorkspacePath</key><string>/tmp/My' >"$R/nest-none/Build/Products/cut/info.plist" &&
    echo x >"$R/nest-none/Build/Products/SourcePackages" && echo x >"$R/nest-none/Build/Products/test-change-runs"
  mkbuilt "$R/nest-shut" && mkdir -p "$R/nest-shut/Build/Products/inner" && echo "a draft" >"$R/nest-shut/Build/Products/inner/Draft.swift" && echo "who knows" >"$R/nest-shut/Build/Products/inner/info.plist"
  mkbuilt "$R/nest-rest" && mkdir -p "$R/nest-rest/.satellites-deleting-part-00000000000000ff/inner/SourcePackages" && echo "a draft" >"$R/nest-rest/.satellites-deleting-part-00000000000000ff/inner/Draft.swift"
  # An info.plist that a round does not examine is no proof that its folder is no build folder. Two property lists
  # with a WorkspacePath: one of over 1 MB, which a round does not examine, and one with five hundred lists inside
  # each other, which plutil reads and Python 3.9 cannot follow (a newer Python can: it then finds the WorkspacePath).
  nest "$R/nest-large" Build/Products && nest "$R/nest-folded" Build/Products && python3 -c 'import plistlib, struct, sys
path = "/tmp/MyApp/MyApp.xcodeproj"
with open(sys.argv[1], "wb") as f:
    plistlib.dump({"WorkspacePath": path, "Padding": b"x" * 1000000}, f, fmt=plistlib.FMT_BINARY)
objects = [b"\xd2" + struct.pack(">4H", 1, 3, 2, 4), b"\x5dWorkspacePath", b"\x5f\x10" + bytes([len(path)]) + path.encode(), b"\x56Folded"]
objects += [b"\xa1" + struct.pack(">H", 5 + n) for n in range(500)] + [b"\xa0"]
data, offsets = b"bplist00", []
for one in objects:
    offsets.append(len(data))
    data += one
with open(sys.argv[2], "wb") as f:
    f.write(data + struct.pack(f">{len(offsets)}H", *offsets) + struct.pack(">6xBBQQQ", 2, 2, len(objects), 0, len(data)))' \
    "$R/nest-large/Build/Products/inner/info.plist" "$R/nest-folded/Build/Products/inner/info.plist"
  check "(the fixture: plutil reads both as property lists that name a workspace, and the first one is over 1 MB)" test \
    "$(/usr/bin/plutil -extract WorkspacePath raw "$R/nest-large/Build/Products/inner/info.plist")" = /tmp/MyApp/MyApp.xcodeproj -a \
    "$(stat -f %z "$R/nest-large/Build/Products/inner/info.plist")" -gt 1000000 -a \
    "$(/usr/bin/plutil -extract WorkspacePath raw "$R/nest-folded/Build/Products/inner/info.plist")" = /tmp/MyApp/MyApp.xcodeproj
  for d in plist packages runs run none shut rest large folded; do old "$R/nest-$d"; done
  touch "$R/nest-rest/.satellites-build" && chmod 000 "$R/nest-shut/Build/Products/inner/info.plist"
  before=$(snap "$R/nest-plist" "$R/nest-packages" "$R/nest-runs" "$R/nest-run" "$R/nest-rest" "$R/nest-large" "$R/nest-folded")
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  rc=$?
  chmod 644 "$R/nest-shut/Build/Products/inner/info.plist"
  check "build folders that nobody marked, inside a part of a build folder of Satellites: every part stays, and the folder inside with it, byte for byte" test \
    -n "$before" -a "$(snap "$R/nest-plist" "$R/nest-packages" "$R/nest-runs" "$R/nest-run" "$R/nest-rest" "$R/nest-large" "$R/nest-folded")" = "$before"
  check "  Xcode's info.plist in a folder of a part, a property list with a WorkspacePath: the round says why" kept "$R/nest-plist" \
    "it holds what looks like a build folder of its own (Build/Products/inner/info.plist: Xcode's info.plist, with a WorkspacePath): $stays"
  check "  an info.plist of over 1 MB, which a round does not examine: nothing shows that it is not Xcode's, so the round says why" kept "$R/nest-large" \
    "it holds what looks like a build folder of its own (Build/Products/inner/info.plist: an info.plist that is too large or folded too deep to examine, which may be Xcode's): $stays"
  check "  and one that is folded deeper than a round can follow (a newer Python follows it, and finds its WorkspacePath)" has "$T/out" \
    "^kept  *$R/nest-folded (it holds what looks like a build folder of its own (Build/Products/inner/info.plist: .*): $stays)\$"
  check "  a SourcePackages folder" kept "$R/nest-packages" "it holds what looks like a build folder of its own (Index.noindex/inner/SourcePackages: the packages that Xcode fetched): $stays"
  check "  the test-change-runs folder of test-change" kept "$R/nest-runs" \
    "it holds what looks like a build folder of its own (Build/Intermediates.noindex/inner/test-change-runs: the results of test-change): $stays"
  check "  the .satellites-run file of a run of test-change" kept "$R/nest-run" \
    "it holds what looks like a build folder of its own (ModuleCache.noindex/inner/run-1/.satellites-run: the results of test-change): $stays"
  check "  and what an earlier round left of a part is not removed with such a folder in it: the round names it, for a person to look at" kept "$R/nest-rest/.satellites-deleting-part-00000000000000ff" \
    "the rest of a delete that an earlier round began: it holds what looks like a build folder of its own (inner/SourcePackages: the packages that Xcode fetched). Look at it, and delete it by hand"
  check "what a build writes into a part anyway is no such sign (the Info.plist of an app, an info.plist that is cut off, files with the names of those folders): the parts go" test \
    ! -e "$R/nest-none/Build/Products" -a ! -e "$R/nest-none/SymbolCache.noindex" -a "$(grep -c "^deleted .* $R/nest-none (.*: Build/Products, SymbolCache.noindex)\$" "$T/out")" = 1
  check "an info.plist in a part that cannot be read: nothing shows what it is, so no part goes, and that look failed (exit 1)" test "$rc" = 1 -a \
    "$(cat "$R/nest-shut/Build/Products/inner/Draft.swift" 2>/dev/null)" = "a draft" -a "$(grep -c "^failed  *$R/nest-shut (cannot read all of it (info.plist: Permission denied): it is kept)\$" "$T/out")" = 1
  # The same where the shared build folder is a part of a folder of Xcode's DerivedData, which the second opt-in cleans.
  xdd "$X/MyApp-xyz" && mkdir -p "$T/Nested"
  mkagent xcode-caches
  config "DERIVED_DATA_ROOT=$X/MyApp-xyz/Build/Products\n"
  B=$(cd "$T/Nested" && "$S/build-folder" 2>"$T/err")
  check "a shared build folder that is a part of a folder of Xcode's DerivedData: build-folder hands out a folder in it, with its origin file" test \
    "$B" = "$X/MyApp-xyz/Build/Products/Nested-$(bfkey "$T/Nested")" -a -f "$B/.satellites-build"
  check "  and says that the automatic cleanup will not clean it" has "$T/err" \
    "^build-folder: the automatic cleanup will not clean $B: nothing in $X/MyApp-xyz/Build/Products is cleaned: it is in Xcode's own DerivedData"
  mkdir -p "$B/Logs" "$B/test-change-runs/run-1" "$B/SourcePackages" && echo "my notes" >"$B/notes.txt" && echo "a log" >"$B/Logs/build.log" &&
    echo complete >"$B/test-change-runs/run-1/.satellites-run" && echo '{"version": 6}' >"$B/SourcePackages/workspace-state.json" && old "$X"
  before=$(snap "$B")
  "$S/auto-cleanup" --apply --xcode-caches >"$T/out" 2>&1
  check "a round with the second opt-in keeps that folder whole (exit 0): its notes, its logs, its test results and its packages are as they were, byte for byte" test "$?" = 0 -a \
    -n "$before" -a "$(snap "$B" 2>/dev/null)" = "$before"
  check "  it says why the folder of Xcode around it keeps every part" kept "$X/MyApp-xyz" \
    "it holds a folder that Satellites marked as a build folder, or as a shared one (Build/Products/Nested-$(bfkey "$T/Nested")/.satellites-build): $stays"
  rm -f "$HOME/Library/LaunchAgents/local.satellites.auto-cleanup.plist"
  unset HEALTH_LOW_FREE_GB
}

# The command that the last line of a round without --apply prints must run that same round: with every setting
# that the shell gave the round, also one that is empty (it takes the place of the one in the config file), and
# with a value that holds a tab or a line break written so that a shell reads it back as it was, on one line.
test_auto_cleanup_command() {
  new_env auto_cleanup_command
  local R=$HOME/.derived O=$HOME/other again tab nl
  printed() { sed -n 's/^done: would delete .* Nothing was deleted\. This deletes it: //p' "$T/out"; } # the command of the last line
  export HEALTH_LOW_FREE_GB=0
  mkroot "$R" && mkroot "$O" && mkbuilt "$O/app"
  config "DERIVED_DATA_ROOT=$O\n"
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "(the fixture: the shared build folder of the config file holds a build folder that a round would clean)" has "$T/out" "^would-delete .* $O/app "
  DERIVED_DATA_ROOT='' "$S/auto-cleanup" >"$T/out" 2>&1
  check "a round in a shell whose DERIVED_DATA_ROOT is empty looks in the default folder, not in the one of the config file: it names nothing there" hasnt "$T/out" "$O/app"
  again=$(printed)
  check "  the command that it prints holds that empty setting" is "$again" "DERIVED_DATA_ROOT='' HEALTH_LOW_FREE_GB=0 $SAT_BIN auto-cleanup --apply --no-xcode-caches"
  (eval "$again") >"$T/out" 2>&1
  check "  run as it is printed, it is the same round (exit 0): it deletes nothing in the folder of the config file" test "$?" = 0 -a -f "$O/app/Build/Products/app"
  mkbuilt "$O/app"
  tab=$(printf '%s\t%s' "$PROT" "$OTHER")
  PROTECTED_SIMS=$tab "$S/auto-cleanup" >"$T/out" 2>&1
  again=$(printed)
  check "a setting with a tab in it (two protected simulators, with a tab between them): the printed command is on one line, with the tab as a shell reads it back" is "$again" \
    "HEALTH_LOW_FREE_GB=0 PROTECTED_SIMS=\$'$PROT\\t$OTHER' $SAT_BIN auto-cleanup --apply --no-xcode-caches"
  (eval "$again") >"$T/out" 2>&1
  check "  run as it is printed, it is that round (exit 0): it deletes what the preview named" test "$?" = 0 -a ! -e "$O/app/Build/Products"
  nl=$(printf 'line\nbreak')
  mkroot "$HOME/$nl" && mkbuilt "$HOME/$nl/app"
  DERIVED_DATA_ROOT=$HOME/$nl "$S/auto-cleanup" >"$T/out" 2>&1
  again=$(printed)
  check "a shared build folder with a line break in its name: the printed command is on one line too" is "$again" \
    "DERIVED_DATA_ROOT=\$'$HOME/line\\nbreak' HEALTH_LOW_FREE_GB=0 $SAT_BIN auto-cleanup --apply --no-xcode-caches"
  (eval "$again") >"$T/out" 2>&1
  check "  run as it is printed, the round looks in that folder: it has a line for the build folder there" has "$T/out" "^kept  *$HOME/line?break/app (lsof prints its name in another form"
  # bash and zsh must read the printed command alike. zsh reads "=word" at the start of a value, and after a colon
  # in it, as the path of the command of that name (=sh is /bin/sh), and refuses to run a line with such a word
  # that names no command. So every word that holds more than letters, digits and _ . / - stands in single
  # quotes, the value of a setting too. Here the command names a stand-in for the satellites command, which
  # writes down the settings that the shell gave it.
  mkdir -p "$T/probe/bin" && printf '#!/bin/sh\n/usr/bin/env >"%s"\n' "$T/got" >"$T/probe/bin/satellites" && chmod +x "$T/probe/bin/satellites"
  SATELLITES_ROOT=$T/probe JOB_SIM_RUNTIME='=ls' JOB_SIM_DEVICE_TYPE=':=ls' JOB_SIM_SLIM_EXCEPT='==' JOB_SIM_SLIM_KEEP='a:=sh,~/b c' "$S/auto-cleanup" >"$T/out" 2>&1
  again=$(printed)
  check "settings whose values start with =, := and ==, and one with := and ~ in it: the printed command has each value in single quotes" is "$again" \
    "HEALTH_LOW_FREE_GB=0 JOB_SIM_DEVICE_TYPE=':=ls' JOB_SIM_RUNTIME='=ls' JOB_SIM_SLIM_EXCEPT='==' JOB_SIM_SLIM_KEEP='a:=sh,~/b c' $T/probe/bin/satellites auto-cleanup --apply --no-xcode-caches"
  for sh in "/bin/bash" "/bin/zsh -f"; do
    rm -f "$T/got"
    # shellcheck disable=SC2086 # the shell and its option, as words
    $sh -c "$again" >"$T/replay" 2>&1
    check "  $sh runs the command as it is printed (exit 0)" is "$?" 0
    check "    and gives the round each of those values byte for byte" is "$(grep '^JOB_SIM_[A-Z_]*=' "$T/got" 2>/dev/null | LC_ALL=C sort | tr '\n' '|')" \
      "JOB_SIM_DEVICE_TYPE=:=ls|JOB_SIM_RUNTIME==ls|JOB_SIM_SLIM_EXCEPT===|JOB_SIM_SLIM_KEEP=a:=sh,~/b c|"
  done
  # And the round that the command runs is the one of the preview. Two shared build folders: the name of the first
  # ends with ":=sh", and the second is the folder that zsh reads into that value when it is not quoted.
  mkroot "$HOME/dd:=sh" && mkroot "$HOME/dd:/bin/sh" && mkbuilt "$HOME/dd:=sh/app" && mkbuilt "$HOME/dd:/bin/sh/app"
  DERIVED_DATA_ROOT="$HOME/dd:=sh" "$S/auto-cleanup" >"$T/out" 2>&1
  again=$(printed)
  check "a shared build folder with := in its name: the preview names the build folder in it, and the printed command has the path in single quotes" test \
    "$(grep -c "^would-delete .* $HOME/dd:=sh/app " "$T/out")" = 1 -a "$again" = "DERIVED_DATA_ROOT='$HOME/dd:=sh' HEALTH_LOW_FREE_GB=0 $SAT_BIN auto-cleanup --apply --no-xcode-caches"
  for sh in "/bin/zsh -f" "/bin/bash"; do
    # shellcheck disable=SC2086 # the shell and its option, as words
    $sh -c "$again" >"$T/replay" 2>&1
    check "  run by $sh as it is printed, it is that round (exit 0): it deletes what the preview named, and nothing in the other folder" test "$?" = 0 -a \
      ! -e "$HOME/dd:=sh/app/Build/Products" -a -f "$HOME/dd:/bin/sh/app/Build/Products/app"
    mkbuilt "$HOME/dd:=sh/app" && mkbuilt "$HOME/dd:/bin/sh/app"
  done
  unset HEALTH_LOW_FREE_GB
}

# The invariant of the automatic cleanup, over every way in which a round of an earlier version lost work, or could
# have: after a round with --apply, with both opt-ins and on a nearly full disk, every byte outside the listed parts
# of a build folder is as it was, and the round started no git. The fixtures are the ones of those earlier tests
# (work in a Swift package checkout: a changed, a new or an ignored file, a commit that was not pushed, one that only
# the reflog names, a stash, a file that git was told not to look at, a filter, a .git file, a submodule, a grafts
# file; a linked worktree, a repository and a checkout in a build folder; the same in Xcode's DerivedData; what
# version 0.2.0 left of a delete) and the ones of the third review: a fix that was pushed only to Xcode's own copy
# of the package; a linked worktree outside the build folder whose repository is a package checkout, with staged
# work; the repository of a submodule in .git/modules; a rebase that waits, with its autostash; a file whose path
# git cannot open; a reflog that cannot be read; a pack without its index; a build folder inside a checkout,
# with a changed file of that checkout in a part. And the one of the fourth: a build folder of Satellites inside a
# part. And the one of the fifth: a build folder inside a part that nobody marked (one that was named for a build),
# with the results of test-change in it. And the one of version 0.5.0: a folder that the person listed, with build
# folders that Satellites did not make, a package checkout with an edit in one of them, and a linked worktree next
# to them. (What changes while a round looks, a folder that is moved or a .git that appears, is in
# auto_cleanup_chain.)
test_auto_cleanup_invariant() {
  new_env auto_cleanup_invariant
  local R=$HOME/.derived X=$HOME/Library/Developer/Xcode/DerivedData W=$T/repo P=SourcePackages/checkouts U=$T/upstream K N=$HOME/enclosing G=$HOME/listed d before parts
  export HEALTH_LOW_FREE_GB=0
  mkroot "$R" && mkdir -p "$X"
  if ! mkrepo "$W" || ! mkpkg "$U" || ! mkrepo "$N"; then
    skip "git cannot make a repository here: the invariant of the automatic cleanup was not tested"
    return
  fi
  config "# a round that deletes needs a config file\n"
  for d in plain clean edited new ignored unpushed reflog stash assume filter gitfile submodule grafts wtadmin modules rebase toolong unread noindex; do
    mkbuilt "$R/$d" && mkdir -p "$R/$d/Index.noindex" "$R/$d/Logs" && echo x >"$R/$d/Index.noindex/i" && echo "a log" >"$R/$d/Logs/l"
    [ "$d" = plain ] || { mkdir -p "$R/$d/$P" && mkpkg "$R/$d/$P/First" && mkpkg "$R/$d/$P/Lib"; }
  done
  # A checkout as Xcode makes one: a clone of Xcode's own bare copy of the package, which shares its objects, with the
  # pinned release checked out on no branch. A fix in it that was pushed only to that bare copy, in the same build folder.
  K=$R/xcode/SourcePackages
  mkbuilt "$R/xcode" && mkdir -p "$K/repositories" "$K/checkouts"
  echo "let answer = 1 // the release" >"$U/Sources/Lib.swift" && tgit "$U" checkout -q --detach >/dev/null 2>&1 &&
    tgit "$U" commit -q -a -m "release 1.0.0" >/dev/null 2>&1 && tgit "$U" tag 1.0.0 && tgit "$U" checkout -q - >/dev/null 2>&1 &&
    tgit "$T" -c protocol.file.allow=always clone -q --mirror "$U" "$K/repositories/Third-1a2b3c" >/dev/null 2>&1 &&
    tgit "$T" -c protocol.file.allow=always clone -q --no-checkout --shared "$K/repositories/Third-1a2b3c" "$K/checkouts/Third" >/dev/null 2>&1 &&
    tgit "$K/checkouts/Third" checkout -q -f 1.0.0 >/dev/null 2>&1 &&
    echo "let answer = 2 // my fix" >"$K/checkouts/Third/Sources/Lib.swift" && tgit "$K/checkouts/Third" commit -q -a -m "my fix" >/dev/null 2>&1 &&
    tgit "$K/checkouts/Third" -c protocol.file.allow=always push -q origin HEAD:refs/heads/my-fix >/dev/null 2>&1
  check "(the fixture: a fix in a package checkout that is pushed only to the bare copy in the same build folder)" is \
    "$(tgit "$T" --git-dir "$K/repositories/Third-1a2b3c" log -1 --format=%s my-fix 2>/dev/null)" "my fix"
  echo "let answer = 43 // my fix" >"$R/edited/$P/Lib/Sources/Lib.swift"
  echo "my new file" >"$R/new/$P/Lib/Sources/New.swift"
  echo "my notes" >"$R/ignored/$P/Lib/notes.log"
  echo "let answer = 44 // my fix" >"$R/unpushed/$P/Lib/Sources/Lib.swift" && tgit "$R/unpushed/$P/Lib" commit -q -a -m "my fix, not pushed" >/dev/null 2>&1
  echo "let answer = 45 // my fix" >"$R/reflog/$P/Lib/Sources/Lib.swift" && tgit "$R/reflog/$P/Lib" commit -q -a -m "my fix, reset away" >/dev/null 2>&1 &&
    tgit "$R/reflog/$P/Lib" reset -q --hard HEAD~1
  echo "let answer = 46 // work in progress" >"$R/stash/$P/Lib/Sources/Lib.swift" && tgit "$R/stash/$P/Lib" stash -q >/dev/null 2>&1
  tgit "$R/assume/$P/Lib" update-index --assume-unchanged Sources/Lib.swift && echo "let answer = 47 // the only copy of my edit" >"$R/assume/$P/Lib/Sources/Lib.swift"
  echo "* filter=mark" >"$R/filter/$P/Lib/.git/info/attributes" && tgit "$R/filter/$P/Lib" config filter.mark.clean "touch '$T/ran-filter'; cat"
  mv "$R/gitfile/$P/Lib/.git" "$T/elsewhere.git" && echo "gitdir: $T/elsewhere.git" >"$R/gitfile/$P/Lib/.git"
  mkdir -p "$R/submodule/$P/Lib/vendor/lib" && echo "my notes" >"$R/submodule/$P/Lib/vendor/lib/notes.txt"
  : >"$R/grafts/$P/Lib/.git/info/grafts"
  # The third review. A linked worktree outside the build folder whose repository is a package checkout: its index, with
  # a staged file, is in the .git of that checkout. And the repository of a submodule, with a commit, in .git/modules.
  tgit "$R/wtadmin/$P/Lib" worktree add -q --detach "$T/lib-fix" >/dev/null 2>&1 && echo "staged" >"$T/lib-fix/Sources/Lib.swift" &&
    tgit "$T/lib-fix" add -A && echo "working" >"$T/lib-fix/Sources/Lib.swift"
  mkpkg "$T/vendor" && echo "let answer = 48 // only here" >"$T/vendor/Sources/Lib.swift" && tgit "$T/vendor" commit -q -a -m "not pushed" >/dev/null 2>&1 &&
    mkdir -p "$R/modules/$P/Lib/.git/modules" && mv "$T/vendor/.git" "$R/modules/$P/Lib/.git/modules/vendor"
  # A rebase that waits at its one commit, with the work that was in progress in its autostash.
  echo "let answer = 49" >"$R/rebase/$P/Lib/Sources/Lib.swift" && tgit "$R/rebase/$P/Lib" commit -q -a -m "second" >/dev/null 2>&1 &&
    tgit "$R/rebase/$P/Lib" update-ref refs/remotes/origin/main HEAD && echo "let answer = 50 // in progress" >"$R/rebase/$P/Lib/Sources/Lib.swift" &&
    GIT_SEQUENCE_EDITOR="sed -i '' 's/^pick/edit/'" tgit "$R/rebase/$P/Lib" rebase -q -i --autostash HEAD~1 >/dev/null 2>&1
  check "(the fixture: a rebase that waits, with an autostash)" [ -f "$R/rebase/$P/Lib/.git/rebase-merge/autostash" ]
  deep "$R/toolong/$P/Lib/Sources" Draft.swift
  echo "let answer = 51" >"$R/unread/$P/Lib/Sources/Lib.swift" && tgit "$R/unread/$P/Lib" commit -q -a -m "reset away" >/dev/null 2>&1 &&
    tgit "$R/unread/$P/Lib" reset -q --hard HEAD~1 && chmod 000 "$R/unread/$P/Lib/.git/logs/HEAD"
  echo "let answer = 52" >"$R/noindex/$P/Lib/Sources/Lib.swift" && tgit "$R/noindex/$P/Lib" commit -q -a -m "packed" >/dev/null 2>&1 &&
    tgit "$R/noindex/$P/Lib" repack -q -a -d >/dev/null 2>&1 && rm -f "$R/noindex/$P/Lib/.git/objects/pack/"*.idx
  # Work that is no package checkout: a linked worktree of a repository (locked, with a file that is nowhere else), a
  # repository of its own, three folders down, and a build folder that is a checkout itself. Each also inside a part.
  for d in worktree repo own inpart nested unmarked; do mkbuilt "$R/$d"; done
  mkwt "$W" "$R/worktree/thread-1" && echo "only here" >"$R/worktree/thread-1/Draft.swift" && tgit "$W" worktree lock "$R/worktree/thread-1"
  mkdir -p "$R/repo/Tools" && mkrepo "$R/repo/Tools/mine" && echo "only here" >"$R/repo/Tools/mine/Draft.swift"
  tgit "$R/own" init -q >/dev/null 2>&1 && echo "only here" >"$R/own/Draft.swift"
  mkwt "$W" "$R/inpart/Build/Products/thread-4" && echo "only here" >"$R/inpart/Build/Products/thread-4/Draft.swift"
  # A build folder of Satellites inside a part (a shared build folder that was named there), with a file that is nowhere else.
  mkdir -p "$R/nested/Build/Products/inner" && mkmark "$R/nested/Build/Products/inner" build-folder && echo "only here" >"$R/nested/Build/Products/inner/Draft.swift"
  # A build folder inside a part that nobody marked, as test-change leaves one that was named for it (--derived-data): Xcode's
  # info.plist, the packages that Xcode fetched (no repository among them here), and the results of a run, which are nowhere else.
  mkdd "$R/unmarked/Build/Products/inner" && mkdir -p "$R/unmarked/Build/Products/inner/SourcePackages/artifacts" "$R/unmarked/Build/Products/inner/test-change-runs/run-1/fast.xcresult" &&
    echo complete >"$R/unmarked/Build/Products/inner/test-change-runs/run-1/.satellites-run" && echo "only here" >"$R/unmarked/Build/Products/inner/test-change-runs/run-1/fast.log"
  # The same in Xcode's DerivedData: folders of Xcode with a package checkout, one with an edit; a linked worktree
  # directly in that folder; and what version 0.2.0 left of a delete, with an edit in a package checkout.
  for d in MyApp-clean MyApp-edited; do xdd "$X/$d" && mkdir -p "$X/$d/$P" "$X/$d/Logs" && mkpkg "$X/$d/$P/Lib" && echo "a log" >"$X/$d/Logs/l"; done
  echo "let answer = 53 // my fix" >"$X/MyApp-edited/$P/Lib/Sources/Lib.swift"
  mkwt "$W" "$X/thread-2" && echo "only here" >"$X/thread-2/Draft.swift"
  mkdir -p "$X/ModuleCache.noindex" && echo x >"$X/ModuleCache.noindex/m.pcm"
  mkbuilt "$R/begun" && mkdir -p "$R/begun/$P" && mkpkg "$R/begun/$P/Lib" && echo "let answer = 54 // my fix" >"$R/begun/$P/Lib/Sources/Lib.swift" &&
    mv "$R/begun" "$R/.satellites-deleting-0123456789abcdef"
  # A build folder inside a checkout: a file of that checkout in a part, staged and then changed again.
  mkroot "$N/derived" && mkbuilt "$N/derived/app" && echo "a file of the repository" >"$N/derived/app/Build/Products/Tracked.swift" &&
    tgit "$N" add -f derived/app/Build/Products/Tracked.swift && echo "changed since" >"$N/derived/app/Build/Products/Tracked.swift"
  # A folder that the person listed (AUTO_CLEANUP_BUILD_ROOTS), with build folders that agents named for a build: each
  # with a package checkout, one with an edit in it; and a linked worktree directly in the listed folder.
  for d in Agent-clean Agent-edited; do xdd "$G/$d" && mkdir -p "$G/$d/$P" "$G/$d/Logs" && mkpkg "$G/$d/$P/Lib" && echo "a log" >"$G/$d/Logs/l"; done
  echo "let answer = 55 // my fix" >"$G/Agent-edited/$P/Lib/Sources/Lib.swift"
  mkwt "$W" "$G/thread-5" && echo "only here" >"$G/thread-5/Draft.swift"
  export AUTO_CLEANUP_BUILD_ROOTS=$G
  # On a nearly full disk a build folder is cleaned after 6 idle hours: these were idle 7.
  old "$R" "$X" "$W" "$N" "$G" "$T/elsewhere.git" "$T/lib-fix" 2>/dev/null
  mkbuilt "$R/low-plain" 7
  mkbuilt "$R/low" && mkwt "$W" "$R/low/thread-3" && echo "only here" >"$R/low/thread-3/Draft.swift" && aged 7 "$R/low" "$W/.git/worktrees/thread-3"
  parts=$(printf '%s' "$PART_NAMES" | sed -e 's/\./\\./g' -e 's/ /|/g')
  export SNAP_SKIP="^($R|$X|$N/derived|$G)/[^/]+/($parts)(/|\$)|^$X/(ModuleCache|SDKStatCaches|SymbolCache|CompilationCache)\.noindex(/|\$)"
  before=$(snap "$R" "$X" "$W" "$N" "$G" "$T/elsewhere.git" "$T/lib-fix")
  HEALTH_LOW_FREE_GB=99999999 ac_spy --apply --xcode-caches >"$T/out" 2>&1
  check "a round with --apply, with both opt-ins, a listed folder, and on a nearly full disk: it ends (exit 0 or 1)" test "$?" -le 1
  HEALTH_LOW_FREE_GB=99999999 DERIVED_DATA_ROOT=$N/derived ac_spy --apply --xcode-caches >"$T/out2" 2>&1
  check "  and so does one whose shared build folder lies inside a checkout" test "$?" -le 1
  check "THE INVARIANT: every byte outside the listed parts of a build folder is as it was: every file, folder and symlink, in the build folders, in Xcode's DerivedData, in the folder that the person listed, in the repository and its checkouts" \
    is "$(snap "$R" "$X" "$W" "$N" "$G" "$T/elsewhere.git" "$T/lib-fix")" "$before"
  check "  and the round started no git: it started lsof and ps, and nothing else" test "$(grep -c '^started: lsof ps$' "$T/out")" = 1 -a "$(grep -h '^started: ' "$T/out" "$T/out2" | grep -c git)" = 0
  check "the round did delete: the parts of the folder with nothing but build output, of the ones with package checkouts, whatever is in those, and of such a folder of Xcode" test \
    ! -e "$R/plain/Build/Products" -a ! -e "$R/edited/Build/Products" -a ! -e "$R/xcode/Build/Products" -a ! -e "$R/rebase/Index.noindex" -a ! -e "$X/MyApp-edited/Build/Products" \
    -a ! -e "$X/ModuleCache.noindex" -a ! -e "$R/low-plain/Build/Products" -a ! -e "$G/Agent-edited/Build/Products" -a ! -e "$G/Agent-clean/Build/Intermediates.noindex"
  check "  the edit in a package checkout of a build folder in the listed folder is still there, and git still answers for the checkout" test \
    "$(grep -c "my fix" "$G/Agent-edited/$P/Lib/Sources/Lib.swift")" = 1 -a "$(tgit "$G/Agent-edited/$P/Lib" status --porcelain 2>/dev/null)" = " M Sources/Lib.swift"
  for d in edited new ignored unpushed reflog stash assume filter gitfile submodule grafts wtadmin modules rebase toolong unread noindex xcode; do
    check "  the build folder $d has a line for its parts, and none that it is kept: what its packages hold decides nothing" test \
      "$(grep -c "^deleted .* $R/$d (" "$T/out"):$(grep -c "^kept  *$R/$d (" "$T/out")" = "1:0"
  done
  check "the edit in a package checkout is still there, and git still answers for the checkout" test "$(grep -c "my fix" "$R/edited/$P/Lib/Sources/Lib.swift")" = 1 -a \
    "$(tgit "$R/edited/$P/Lib" status --porcelain 2>/dev/null)" = " M Sources/Lib.swift"
  check "  the fix that only Xcode's own copy of the package holds is still in both" is \
    "$(tgit "$K/checkouts/Third" log -1 --format=%s 2>/dev/null):$(tgit "$T" --git-dir "$K/repositories/Third-1a2b3c" log -1 --format=%s my-fix 2>/dev/null)" "my fix:my fix"
  check "  the linked worktree outside the build folder still has its staged file and its change: git reads its index in the package checkout" is \
    "$(tgit "$T/lib-fix" status --porcelain 2>/dev/null)" "MM Sources/Lib.swift"
  check "  the repository of the submodule in .git/modules still has its commit" is "$(tgit "$R/modules/$P/Lib" --git-dir "$R/modules/$P/Lib/.git/modules/vendor" log -1 --format=%s 2>/dev/null)" "not pushed"
  check "  the rebase still waits, and its autostash still names a commit that is there" is \
    "$(tgit "$R/rebase/$P/Lib" cat-file -t "$(cat "$R/rebase/$P/Lib/.git/rebase-merge/autostash" 2>/dev/null)" 2>/dev/null)" commit
  check "  the linked worktrees in a build folder, in a part, in Xcode's DerivedData and in the listed folder are still checkouts of their repository" is "$(wtlist "$W" | grep -c "/thread-[12345]\$")" 5
  check "  a build folder with a checkout in a part kept every part" kept_part "$R/inpart"
  check "  and so did one with a build folder of Satellites in a part: that folder is there, whole" test "$(cat "$R/nested/Build/Products/inner/Draft.swift" 2>/dev/null)" = "only here" -a \
    -f "$R/nested/Build/Products/inner/.satellites-build" -a -f "$R/nested/Build/Products/app" -a -z "$(find "$R/nested" -maxdepth 1 -name '.satellites-deleting-*')"
  check "  and one with a build folder in a part that nobody marked: that folder is there, whole, with the results of test-change in it" test \
    "$(cat "$R/unmarked/Build/Products/inner/test-change-runs/run-1/fast.log" 2>/dev/null)" = "only here" -a -f "$R/unmarked/Build/Products/inner/info.plist" -a \
    -d "$R/unmarked/Build/Products/inner/SourcePackages/artifacts" -a -f "$R/unmarked/Build/Products/inner/Build/Intermediates.noindex/f" -a -f "$R/unmarked/Build/Products/app" -a \
    -z "$(find "$R/unmarked" -maxdepth 1 -name '.satellites-deleting-*')"
  check "  the folder that version 0.2.0 left of a delete is named, and as it was" has "$T/out" "^kept  *$R/.satellites-deleting-0123456789abcdef (it has the name of a delete that version 0\.2\.0 began"
  check "  the build folder inside a checkout was not cleaned: the changed file of that checkout is as it was, and git still shows it as staged and changed" test \
    "$(cat "$N/derived/app/Build/Products/Tracked.swift")" = "changed since" -a "$(tgit "$N" status --porcelain 2>/dev/null | grep -c '^AM derived/app/Build/Products/Tracked.swift$')" = 1
  check "    the round said why" has "$T/out2" "^kept  *$N/derived (nothing in it is cleaned: it is inside a git checkout ($N holds a .git))\$"
  check "  the filter of a package checkout did not run" [ ! -e "$T/ran-filter" ]
  chmod 644 "$R/unread/$P/Lib/.git/logs/HEAD"
  unset HEALTH_LOW_FREE_GB SNAP_SKIP AUTO_CLEANUP_BUILD_ROOTS
}
kept_part() { [ -f "$1/Build/Products/app" ] && [ -z "$(find "$1" -maxdepth 1 -name '.satellites-deleting-*')" ]; } # build folder -> its build output is there, and nothing under a hidden name

# The free space that a person chooses (KEEP_FREE_GB). While less than that is free on the disk of the home folder,
# the build output of a build folder goes sooner than after 72 hours: after 24 idle hours just below KEEP_FREE_GB,
# after 1 hour at the LOW-DISK line and below it, and in a straight line between the two. The folder that was idle
# longest goes first, whoever made it, and only until that much is free again. At KEEP_FREE_GB itself, and above it,
# the 72 hours hold, and in Xcode's own DerivedData they always hold. Each test says itself how much is free
# (ac.free_bytes: the script holds no switch for that).
# KEEP_FREE_GB is 20 GB here, and the LOW-DISK line 10 GB.
keep_round() { # free-GB [options: else --apply] -> one round on a disk with so many GB free (a number with a point is fine)
  local free=$1
  shift
  FREE_GB=$free AC_ARGS="${*:---apply}" ac_py 'ac.free_bytes = lambda path: int(float(os.environ["FREE_GB"]) * ac.GB)
sys.exit(ac.main(os.environ["AC_ARGS"].split()))' >"$T/out" 2>&1
}
test_auto_cleanup_keep_free() {
  new_env auto_cleanup_keep_free
  local R=$HOME/.derived L=$HOME/agent-builds X=$HOME/Library/Developer/Xcode/DerivedData d h
  local ours="build output in a build folder that Satellites made" under="sooner than 72 h because less than KEEP_FREE_GB is free"
  export HEALTH_LOW_FREE_GB=10 KEEP_FREE_GB=20
  config "# a round that deletes needs a config file\n"
  mkroot "$R"
  fill() { for h in "$@"; do mkbuilt "$R/idle-$h" "$h"; done; } # hours... -> a build folder of Satellites for each number, idle for so many hours
  there() { [ -f "$R/idle-$1/Build/Products/app" ]; }            # hours -> the build output of that folder is there
  went() { cleaned "$R/idle-$1"; }                               # hours -> a round deleted it, and left the folder
  # Above KEEP_FREE_GB, and at it: the 72 hours hold.
  fill 80 30 2
  keep_round 25
  check "more is free than KEEP_FREE_GB (25 GB; KEEP_FREE_GB is 20): a round ends with exit 0" is "$?" 0
  check "  the build output of a folder that was idle 80 hours goes, as it does without KEEP_FREE_GB" went 80
  check "  that of one that was idle 30 hours stays: the 72 hours hold" there 30
  check "  the round says how much is free, what KEEP_FREE_GB is, and the idle time that follows from the two" has "$T/out" \
    "^keep-free: 25\.0 GB are free, and KEEP_FREE_GB is 20 GB: enough is free\. Build output goes once it was idle 72 h\.$"
  check "  its last line names nothing that is missing" has "$T/out" "^done: deleted 1 item, [0-9.]* GB by size; 25\.0 GB free\.$"
  check "  and the log has no keep-free line: nothing went by it" hasnt "$(aclog)" " keep-free: "
  keep_round 20
  check "exactly as much is free as KEEP_FREE_GB names (20 GB): the 72 hours hold, and the folder that was idle 30 hours stays" there 30
  # Just below KEEP_FREE_GB: 24 hours.
  fill 24 23
  keep_round 19.9
  check "just below KEEP_FREE_GB (19.9 GB free): a folder that was idle 30 hours goes" went 30
  check "  and so does one that was idle 24 hours: that is the idle time just below KEEP_FREE_GB" went 24
  check "  one that was idle 23 hours stays" there 23
  check "  each of the two lines says which rule let the folder go" is \
    "$(grep -c "^deleted .* $R/idle-[0-9]* ($ours, idle [0-9.]* h, $under: Build/Products)$" "$T/out")" 2
  check "  the folder that was idle longest went first" is "$(sed -n "s|^deleted .* $R/idle-\([0-9]*\) .*|\1|p" "$T/out" | tr '\n' ' ')" "30 24 "
  # Between KEEP_FREE_GB and the LOW-DISK line: a straight line. Half way (15 GB free) it is 12.5 hours.
  fill 13 12
  keep_round 15
  check "half way between KEEP_FREE_GB and the LOW-DISK line (15 GB free): the idle time is 12.5 hours: a folder that was idle 13 hours goes" went 13
  check "  and one that was idle 12 hours stays" there 12
  check "  the round says how much is free, how much is missing, and the idle time that follows: with the two ends of the straight line" has "$T/out" \
    "^keep-free: 15\.0 GB are free, 5\.0 GB less than KEEP_FREE_GB (20 GB)\. In the build folders that Satellites made, and in those of the listed folders, build output goes once it was idle 12\.5 h (24 h just below KEEP_FREE_GB, 1 h at the LOW-DISK line of 10 GB and below it): the folder that was idle longest first, until 20 GB are free\.$"
  check "  the log has that line: it is why a folder went before its 72 hours were over" has "$(aclog)" " keep-free: 15\.0 GB are free, 5\.0 GB less than KEEP_FREE_GB (20 GB)\. "
  check "  and the last line says what is still missing" has "$T/out" \
    "^done: deleted 2 items, [0-9.]* GB by size; 15\.0 GB free, 5\.0 GB less than KEEP_FREE_GB (20 GB)\.$"
  # At the LOW-DISK line, and below it: 1 hour, and never less.
  fill 0
  keep_round 10
  check "as much is free as the LOW-DISK line names (10 GB): the idle time is 1 hour: the folders that were idle 12 and 2 hours go" test \
    "$(went 12 2>&1 && went 2 2>&1 && echo both)" = both
  check "  one that was changed a moment ago stays" there 0
  fill 2
  keep_round 3
  check "far below the LOW-DISK line (3 GB free): the idle time is still 1 hour: a folder that was idle 2 hours goes" went 2
  check "  and the one that was changed within the hour stays, however little is free" there 0
  check "  the round names that hour" has "$T/out" "^keep-free: 3\.0 GB are free, 17\.0 GB less than KEEP_FREE_GB (20 GB)\. .* once it was idle 1 h (24 h just below KEEP_FREE_GB"

  # The folder that was idle longest goes first, whoever made it: a build folder of Satellites, or one in a folder
  # that the person listed. And a round deletes only until that much is free again: here the first two deletes
  # free what was missing, and three folders that were idle long enough stay. A folder of Xcode's own DerivedData
  # keeps its 72 hours, however little is free: the second opt-in promises them, and a person works there.
  export AUTO_CLEANUP_BUILD_ROOTS=$L
  mkbuilt "$R/five-60" 60 && xdd "$L/five-50" && aged 50 "$L/five-50" && mkbuilt "$R/five-40" 40 && xdd "$L/five-30" && aged 30 "$L/five-30" &&
    mkbuilt "$R/five-25" 25 && xdd "$X/xcode-55" && aged 55 "$X/xcode-55"
  ac_py 'free, went = [19.9], []
ac.free_bytes = lambda path: int(free[0] * ac.GB)
real = ac.Round.gone
def gone(self, label, *more):
    real(self, label, *more)
    went.append(label)
    if len(went) == 2:
        free[0] = 20.0  # those two deletes freed what was missing
ac.Round.gone = gone
sys.exit(ac.main(["--apply", "--xcode-caches"]))' >"$T/out" 2>&1
  check "five build folders that were idle long enough, of Satellites and in a listed folder, and enough is free again after two deletes: exit 0" is "$?" 0
  check "  the two that were idle longest went, and in that order: the one of Satellites (60 hours), then the one in the listed folder (50 hours)" is \
    "$(sed -n "s|^deleted .*/five-\([0-9]*\) .*|\1|p" "$T/out" | tr '\n' ' ')" "60 50 "
  check "  the other three stay, though each was idle for more than the 24 hours" test \
    -f "$R/five-40/Build/Products/app" -a -f "$L/five-30/Build/Products/app" -a -f "$R/five-25/Build/Products/app"
  check "  the line of the folder in the listed folder names its place, and the rule" has "$T/out" \
    "^deleted .* $L/five-50 (build output in a build folder in a folder that you listed, idle 50 h, $under: Build/Intermediates.noindex, Build/Products)$"
  check "  the last line says that nothing is missing anymore" has "$T/out" "^done: deleted 2 items, [0-9.]* GB by size; 20\.0 GB free\.$"
  check "  the folder of Xcode's own DerivedData stays, though it was idle longer than one that went: KEEP_FREE_GB does not shorten its 72 hours" [ -f "$X/xcode-55/Build/Products/app" ]
  # A round without --apply frees nothing: it names every folder that was idle for the time that follows from the
  # free space of now, each as one that goes only while less is free than KEEP_FREE_GB.
  keep_round 19.9 --xcode-caches
  check "a round without --apply, below KEEP_FREE_GB: it names the three folders, the one that was idle longest first, each as one that goes sooner because less is free" is \
    "$(sed -n "s|^would-delete .*/five-\([0-9]*\) (.*, $under: .*|\1|p" "$T/out" | tr '\n' ' ')" "40 30 25 "
  check "  and not the folder of Xcode's own DerivedData" hasnt "$T/out" "xcode-55"
  check "  its keep-free line says that such a round frees nothing" has "$T/out" \
    "^keep-free: 19\.9 GB are free, 0\.1 GB less than KEEP_FREE_GB (20 GB)\. .*until 20 GB are free\. A round without --apply frees nothing: it names every folder that was idle for so long\.$"
  check "  the last line counts them apart, says what is missing, and prints the command with the KEEP_FREE_GB of this shell" has "$T/out" \
    "^done: would delete 3 items (3 of them only while less is free than KEEP_FREE_GB), [0-9.]* GB by size; 19\.9 GB free, 0\.1 GB less than KEEP_FREE_GB (20 GB)\. Nothing was deleted\. This deletes it: AUTO_CLEANUP_BUILD_ROOTS=$L HEALTH_LOW_FREE_GB=10 KEEP_FREE_GB=20 $SAT_BIN auto-cleanup --apply --xcode-caches$"
  check "  and nothing was deleted" test -f "$R/five-40/Build/Products/app" -a -f "$L/five-30/Build/Products/app" -a -f "$R/five-25/Build/Products/app"
  # KEEP_FREE_GB counts on the disk that holds the home folder. A build folder on another disk keeps its 72 hours: a
  # delete there frees nothing here. (For one that Satellites made, the rule of the LOW-DISK line of its own disk holds.)
  FREE_GB=12 ac_py 'ac.free_bytes = lambda path: int(float(os.environ["FREE_GB"]) * ac.GB)
ac.home_disk = lambda path: False
sys.exit(ac.main(["--apply", "--xcode-caches"]))' >"$T/out" 2>&1
  check "build folders on another disk than the home folder, and less free than KEEP_FREE_GB: none goes before its 72 hours are over" test \
    -f "$R/five-40/Build/Products/app" -a -f "$L/five-30/Build/Products/app" -a -f "$R/five-25/Build/Products/app"
  # Without the setting, a round does what version 0.4.0 does: below the LOW-DISK line, 6 hours for the build
  # folders that Satellites made, and for no other ones.
  unset KEEP_FREE_GB
  keep_round 5 --apply --xcode-caches
  check "without KEEP_FREE_GB, below the LOW-DISK line: the build folders of Satellites that were idle 40 and 25 hours go, by the rule of version 0.4.0" test \
    "$(cleaned "$R/five-40" 2>&1 && cleaned "$R/five-25" 2>&1 && echo both)" = both
  check "  each line names that rule, as before" is "$(grep -c "^deleted .* $R/five-[0-9]* ($ours, idle [0-9.]* h; less is free than the LOW-DISK line: Build/Products)$" "$T/out")" 2
  check "  a build folder in a listed folder, and one of Xcode's DerivedData, keep their 72 hours" test -f "$L/five-30/Build/Products/app" -a -f "$X/xcode-55/Build/Products/app"
  check "  the round has no keep-free line, and its last line is the one of version 0.4.0" test "$(grep -c "^keep-free: \|KEEP_FREE_GB" "$T/out")" = 0 -a \
    "$(grep -c "^done: deleted 2 items, [0-9.]* GB by size; 5\.0 GB free\.$" "$T/out")" = 1
  unset AUTO_CLEANUP_BUILD_ROOTS

  # A bad value stops the round, as a bad value of any setting does: one that is no number, one that is not above
  # the LOW-DISK line (the idle time falls from KEEP_FREE_GB to that line), one that is larger than the disk.
  for d in soon 0 -5 inf 10 5 99999999; do
    KEEP_FREE_GB=$d "$S/auto-cleanup" --check >"$T/out" 2>&1
    check "KEEP_FREE_GB=$d: --check ends with exit 64" is "$?" 64
    check "  the message names the setting, and says that nothing was done" has "$T/out" "^satellites auto-cleanup: KEEP_FREE_GB must be .*\. Nothing was done\.$"
  done
  KEEP_FREE_GB=soon "$S/auto-cleanup" --check >"$T/out" 2>&1
  check "a KEEP_FREE_GB that is no number: the message says so" has "$T/out" "^satellites auto-cleanup: KEEP_FREE_GB must be a number, not 'soon'"
  KEEP_FREE_GB=10 "$S/auto-cleanup" --check >"$T/out" 2>&1
  check "a KEEP_FREE_GB that is not above the LOW-DISK line: the message names that line, and why the two differ" has "$T/out" \
    "^satellites auto-cleanup: KEEP_FREE_GB must be above the LOW-DISK line of satellites health, which is 10 GB here (HEALTH_LOW_FREE_GB, or 15% of the disk, at most 50 GB), not '10'"
  KEEP_FREE_GB=99999999 "$S/auto-cleanup" --check >"$T/out" 2>&1
  check "a KEEP_FREE_GB that is larger than the disk: the message names the size of the disk" has "$T/out" \
    "^satellites auto-cleanup: KEEP_FREE_GB must be below the size of the disk that holds your home folder, which is [0-9]* GB, not '99999999': so much is never free"
  mkbuilt "$R/bad-line"
  KEEP_FREE_GB=5 "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a round with a bad KEEP_FREE_GB deletes nothing (exit 64): not even what was idle for more than 72 hours" test "$?" = 64 -a -f "$R/bad-line/Build/Products/app"
  KEEP_FREE_GB='' "$S/auto-cleanup" >"$T/out" 2>&1
  check "a KEEP_FREE_GB without a value is no setting: the round runs (exit 0), and prints no keep-free line" test "$?" = 0 -a "$(grep -c "^keep-free: " "$T/out")" = 0
  KEEP_FREE_GB=20.5 "$S/auto-cleanup" --check >"$T/out" 2>&1
  check "a KEEP_FREE_GB with a point in it (20.5) is fine: --check ends with exit 0" is "$?" 0

  # Idle means that nothing in the folder changed. Of a build folder of Satellites a round first knows only when it
  # was handed out, and a build writes into the folder after that: before such a folder gets its place among the
  # other ones, the round reads its newest change. Here a build folder of Satellites was handed out 60 hours ago
  # and written into 30 hours ago, and one in a listed folder was idle 50 hours: that one goes first, and it frees
  # what was missing.
  export AUTO_CLEANUP_BUILD_ROOTS=$L KEEP_FREE_GB=20
  mkbuilt "$R/order-handed" 60 && aged 30 "$R/order-handed/Build/Products/app" && xdd "$L/order-steady" && aged 50 "$L/order-steady"
  ac_py 'free = [19.9]
ac.free_bytes = lambda path: int(free[0] * ac.GB)
real = ac.Round.gone
def gone(self, label, *more):
    real(self, label, *more)
    if "/order-" in label:
        free[0] = 20.0  # that delete freed what was missing
ac.Round.gone = gone
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "a build folder of Satellites that was handed out 60 hours ago and written into 30 hours ago, and one in a listed folder that was idle 50 hours: the one that was idle longer goes (exit 0)" \
    test "$?" = 0 -a ! -e "$L/order-steady/Build/Products" -a -f "$L/order-steady/info.plist"
  check "  the other one stays, with enough free again: its time counts from its newest change, not from when it was handed out" [ -f "$R/order-handed/Build/Products/app" ]
  keep_round 19.9 --dry-run
  check "  a round without --apply names it with the time since its newest change (30 hours)" has "$T/out" \
    "^would-delete .* $R/order-handed ($ours, idle 30 h, $under: "
  unset AUTO_CLEANUP_BUILD_ROOTS KEEP_FREE_GB

  # The LaunchAgent reads KEEP_FREE_GB from its config file, and so does the preview of its round.
  unset HEALTH_LOW_FREE_GB
  config "HEALTH_LOW_FREE_GB=10\nKEEP_FREE_GB=20\n"
  mkagent
  KEEP_FREE_GB=30 "$S/auto-cleanup" >"$T/out" 2>&1
  check "with the cleanup installed, the preview is the round of its LaunchAgent: its KEEP_FREE_GB is the one of the config file (20 GB), not the one of this shell (30)" has "$T/out" \
    "^keep-free: [0-9.]* GB are free, .*KEEP_FREE_GB \(is \|(\)20 GB"
  check "  the first line says that the KEEP_FREE_GB of this shell is left out" has "$T/out" "left out: KEEP_FREE_GB of this shell, which the LaunchAgent does not see"
}

# The row of the last deletes of a round, while too little of the disk is free: by the LOW-DISK line alone, and by
# KEEP_FREE_GB. The folder that was idle longest goes first, and none before one that was idle longer. The free space
# and the rule are read before each folder, and once more right before its first rename. Once enough is free for a
# rule, the row ends for that rule in this round. Each test says itself how much is free (ac.free_bytes).
test_auto_cleanup_row() {
  new_env auto_cleanup_row
  local R=$HOME/.derived L=$HOME/agent-builds h namer n=0
  local ours="build output in a build folder that Satellites made" under="less is free than KEEP_FREE_GB"
  local sooner="sooner than 72 h because less than KEEP_FREE_GB is free"
  config "# a round that deletes needs a config file\n"
  mkroot "$R" && mkdir -p "$L"
  fresh() { rm -rf "${R:?}"/* "${L:?}"/*; }               # -> no build folder in either folder
  there() { [ -f "$1/Build/Products/app" ]; }             # build folder -> its build output is there
  went() { [ -d "$1" ] && [ ! -e "$1/Build/Products" ]; }  # build folder -> a round deleted its build output, and left the folder
  three() { fresh && for h in 60 50 40; do mkbuilt "$R/idle-$h" "$h"; done; }
  dip() { # free free-after -> one round with --apply: so many GB are free until the first delete, the second number at the first reading after it, and the first one again at every later one (a build fills the disk again)
    FREE0=$1 FREE1=$2 ac_py 'free0, free1, state = float(os.environ["FREE0"]), float(os.environ["FREE1"]), {"deleted": 0, "reads": 0}
def free_bytes(path):
    if state["deleted"]:
        state["reads"] += 1
    return int((free1 if state["reads"] == 1 else free0) * ac.GB)
ac.free_bytes = free_bytes
gone = ac.Round.gone
def went(self, label, *more):
    gone(self, label, *more)
    state["deleted"] += 1
ac.Round.gone = went
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  }
  export HEALTH_LOW_FREE_GB=10

  # Once enough is free, the row ends: a folder that comes after it does not go when less is free again a moment later.
  three && dip 9.9 10.5
  check "no new setting, below the LOW-DISK line (9.9 GB free, the line at 10), folders idle 60, 50 and 40 hours: the first delete reaches the line (exit 0)" \
    test "$?" = 0 -a "$(went "$R/idle-60" && echo gone)" = gone
  check "  the row ends there: when less is free again at the next folder, neither the one idle 50 hours nor the one idle 40 goes" test \
    "$(there "$R/idle-50" && there "$R/idle-40" && echo both)" = both
  export KEEP_FREE_GB=20
  three && dip 19.9 20.5
  check "the same with KEEP_FREE_GB (20 GB): once that much is free, the row ends, and the folders idle 50 and 40 hours stay" test "$?" = 0 -a \
    "$(went "$R/idle-60" && there "$R/idle-50" && there "$R/idle-40" && echo yes)" = yes

  # The free space and the rule, asked once more right before the first rename.
  fresh && mkbuilt "$R/two" 2
  ac_py 'free = [9.0]
ac.free_bytes = lambda path: int(free[0] * ac.GB)
used = ac.Round.in_use
def then(self, path, *more):
    found = used(self, path, *more)
    free[0] = 15.0  # space came free while the round asked for the processes
    return found
ac.Round.in_use = then
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "KEEP_FREE_GB: a folder idle 2 hours, 9 GB free (1 hour), and 15 GB free by the time of its first rename (12.5 hours): it stays (exit 0)" test "$?" = 0 -a \
    "$(there "$R/two" && echo there)" = there
  check "  without a line" hasnt "$T/out" "$R/two"
  unset KEEP_FREE_GB
  fresh && mkbuilt "$R/eight" 8
  ac_py 'free = [9.0]
ac.free_bytes = lambda path: int(free[0] * ac.GB)
used = ac.Round.in_use
def then(self, path, *more):
    found = used(self, path, *more)
    free[0] = 11.0
    return found
ac.Round.in_use = then
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "no new setting: a folder idle 8 hours, below the LOW-DISK line, and enough free by the time of its first rename: it stays, without a line (exit 0)" test "$?" = 0 -a \
    "$(there "$R/eight" && echo there)" = there -a "$(grep -c "$R/eight" "$T/out")" = 0
  # Where that look finds enough free, the row ends there: no folder after it goes, also where less is free again a moment later.
  swing() { # free free-at-the-last-look -> one round with --apply: so many GB are free, and the second number from the look at the processes of the folder idle 60 hours until the round is done with it
    FREE0=$1 FREE1=$2 FIRST=$R/idle-60 ac_py 'free0, free1, first = float(os.environ["FREE0"]), float(os.environ["FREE1"]), os.environ["FIRST"]
free = [free0]
ac.free_bytes = lambda path: int(free[0] * ac.GB)
used, folder = ac.Round.in_use, ac.Round.folder
def in_use(self, path, *more):
    found = used(self, path, *more)
    if path == first:
        free[0] = free1  # space came free while the round asked for the processes of that folder
    return found
def one(self, *more):
    back = folder(self, *more)
    free[0] = free0  # and a build took it again once the round was done with that folder
    return back
ac.Round.in_use, ac.Round.folder = in_use, one
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  }
  three && swing 9.9 10.5
  check "no new setting, folders idle 60, 50 and 40 hours, 9.9 GB free, and 10.5 GB at the look right before the first rename of the one idle 60: none goes (exit 0)" test "$?" = 0 -a \
    "$(there "$R/idle-60" && there "$R/idle-50" && there "$R/idle-40" && echo all)" = all
  check "  and no line names one of them" is "$(grep -c "$R/idle-" "$T/out")" 0
  export KEEP_FREE_GB=20
  three && swing 19.9 20.5
  check "the same with KEEP_FREE_GB (20 GB): 19.9 GB free, and 20.5 GB at that look: none goes (exit 0)" test "$?" = 0 -a \
    "$(there "$R/idle-60" && there "$R/idle-50" && there "$R/idle-40" && echo all)" = all
  # The reading of the keep-free line is the first look of the row: where it says that enough is free, no folder goes sooner in that round.
  fresh && mkbuilt "$R/idle-60" 60
  ac_py 'reads = iter([21.0])  # the reading of the keep-free line; every later one: 19 GB
ac.free_bytes = lambda path: int(next(reads, 19.0) * ac.GB)
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "KEEP_FREE_GB: 21 GB free at the reading of the keep-free line, and 19 GB at every later one: a folder idle 60 hours stays (exit 0)" test "$?" = 0 -a \
    "$(there "$R/idle-60" && echo there)" = there
  check "  the keep-free line says that enough is free, and no line names the folder" test \
    "$(grep -c "^keep-free: 21\.0 GB are free, and KEEP_FREE_GB is 20 GB: enough is free\. Build output goes once it was idle 72 h\.\$" "$T/out")" = 1 -a "$(grep -c "$R/idle-60" "$T/out")" = 0
  unset KEEP_FREE_GB
  # A folder of the row that is cleaned only in part ends the row too: no younger folder goes before it is cleaned whole.
  fresh && mkbuilt "$R/part-60" 60 && mkdir -p "$R/part-60/Index.noindex" && echo x >"$R/part-60/Index.noindex/i" && aged 60 "$R/part-60" && mkbuilt "$R/idle-50" 50 &&
    chflags uchg "$R/part-60/Index.noindex/i"
  keep_round 9
  n=$?
  chflags -R nouchg "$R/part-60"
  check "no new setting, below the LOW-DISK line: a folder idle 60 hours with a file in its index that cannot be removed (chflags uchg), and one idle 50 hours: its products go, and the round fails on its index (exit 1)" \
    test "$n" = 1 -a ! -e "$R/part-60/Build/Products" -a "$(grep -c "^failed  *$R/part-60/\.satellites-deleting-part-[0-9a-f]* (was Index\.noindex: it could not be removed " "$T/out")" = 1
  check "  the folder idle 50 hours stays: the row ends with the one that was cleaned only in part" test "$(there "$R/idle-50" && echo there)" = there
  n=0

  # A folder at the head of the row must have been idle at least as long as the one after it: it is read once more there.
  export KEEP_FREE_GB=20 AUTO_CLEANUP_BUILD_ROOTS=$L
  fresh && mkbuilt "$R/handed" 60 && aged 5 "$R/handed/Build/Products/app" && xdd "$L/steady" && aged 30 "$L/steady"
  FIRST=$R/handed ac_py 'free = [9.0]
ac.free_bytes = lambda path: int(free[0] * ac.GB)
walk, failed = ac.satlib.walk, []
def once(fd):
    if not failed and os.path.samestat(os.fstat(fd), os.stat(os.environ["FIRST"])):
        failed.append(1)
        raise OSError(5, "a test makes this read fail", os.environ["FIRST"])
    yield from walk(fd)
ac.satlib.walk = once
gone = ac.Round.gone
def went(self, label, *more):
    gone(self, label, *more)
    free[0] = 20.0  # that delete freed what was missing
ac.Round.gone = went
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "a build folder of Satellites handed out 60 hours ago and written into 5 hours ago, whose first read fails, and one idle 30 hours: the one idle 30 hours goes (exit 1)" \
    test "$?" = 1 -a "$(went "$L/steady" && there "$R/handed" && echo yes)" = yes
  check "  the one whose time could not be read stays, with a line" has "$T/out" "^failed  *$R/handed (cannot read all of it ($R/handed: a test makes this read fail): it is kept)\$"
  fresh && xdd "$L/first" && aged 60 "$L/first" && xdd "$L/second" && aged 30 "$L/second" && xdd "$HOME/copy" && aged 5 "$HOME/copy"
  FIRST=$L/first COPY=$HOME/copy ac_py 'free = [9.0]
ac.free_bytes = lambda path: int(free[0] * ac.GB)
sooner, gone = ac.Round.sooner, ac.Round.gone
def swap(self):  # before the last deletes: another folder, idle 5 hours, takes the place of the one that was idle 60
    os.rename(os.environ["FIRST"], os.environ["FIRST"] + ".before")
    os.rename(os.environ["COPY"], os.environ["FIRST"])
    return sooner(self)
def went(self, label, *more):
    gone(self, label, *more)
    free[0] = 20.0
ac.Round.sooner, ac.Round.gone = swap, went
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "a folder idle 60 hours that another one, idle 5 hours, replaces before the last deletes: it goes back into the row, the one idle 30 hours goes first and frees enough (exit 0)" \
    test "$?" = 0 -a "$(went "$L/second" && there "$L/first" && echo yes)" = yes
  unset KEEP_FREE_GB AUTO_CLEANUP_BUILD_ROOTS
  fresh && mkbuilt "$R/handed" 60 && aged 7 "$R/handed/Build/Products/app" && mkbuilt "$R/idle-50" 50
  dip 5 12
  check "no new setting, below the LOW-DISK line: a folder handed out 60 hours ago and written into 7 hours ago comes after one that was idle 50 hours, which goes and frees enough (exit 0)" \
    test "$?" = 0 -a "$(went "$R/idle-50" && there "$R/handed" && echo yes)" = yes

  # What an earlier round left of a part is looked at once in a round, also in a folder that goes sooner.
  export KEEP_FREE_GB=20
  fresh && mkbuilt "$R/rest" 30 && mkdir -p "$R/rest/.satellites-deleting-part-00000000000000aa" && echo x >"$R/rest/.satellites-deleting-part-00000000000000aa/f" && aged 30 "$R/rest"
  keep_round 15 --dry-run
  check "a folder idle 30 hours with what an earlier round left of a part, 15 GB free, without --apply: that rest is named once" \
    is "$(grep -c "^would-delete .* $R/rest/.satellites-deleting-part-00000000000000aa " "$T/out")" 1
  check "  and the round counts two items: the rest, and the build output" has "$T/out" "^done: would delete 2 items (1 of them only while $under), "

  # Each line names the rule that lets its folder go, the last line counts the two rules apart, and hours are written one way.
  export AUTO_CLEANUP_BUILD_ROOTS=$L
  fresh && mkbuilt "$R/other-disk" 8 && xdd "$L/home-disk" && aged 13 "$L/home-disk"
  L=$L FREE=25 ac_py 'ac.home_disk = lambda path: path == os.environ["L"]  # the shared build folder is on another disk
ac.free_bytes = lambda path: int((float(os.environ["FREE"]) if path == ac.satlib.HOME else 5.0) * ac.GB)
sys.exit(ac.main(["--dry-run"]))' >"$T/out" 2>&1
  check "25 GB free on the disk of the home folder (KEEP_FREE_GB 20), and 5 GB on another disk with a build folder of Satellites idle 8 hours: that one is named by the rule of the LOW-DISK line" \
    has "$T/out" "^would-delete .* $R/other-disk ($ours, idle 8 h; only while less is free than the LOW-DISK line: the oldest first, until enough is free: Build/Products)\$"
  check "  and the last line says so" has "$T/out" "^done: would delete 1 item (1 of them only while the disk is nearly full), "
  L=$L FREE=15 ac_py 'ac.home_disk = lambda path: path == os.environ["L"]
ac.free_bytes = lambda path: int((float(os.environ["FREE"]) if path == ac.satlib.HOME else 5.0) * ac.GB)
sys.exit(ac.main(["--dry-run"]))' >"$T/out" 2>&1
  check "  with 15 GB free on the disk of the home folder, the folder idle 13 hours in the listed folder goes by KEEP_FREE_GB: the last line counts the two rules apart" has "$T/out" \
    "^done: would delete 2 items (1 of them only while $under, 1 of them only while the disk is nearly full), "
  fresh && mkbuilt "$R/half" && find "$R/half" -exec touch -h -t "$(date -v-744M +%Y%m%d%H%M.%S)" {} +
  keep_round 14.9
  check "14.9 GB free (12.3 hours), and a folder idle 12.4 hours: it goes, and both lines write the hours alike" test \
    "$(grep -c "^keep-free: 14\.9 GB are free, .* once it was idle 12\.3 h (" "$T/out")" = 1 -a \
    "$(grep -c "^deleted .* $R/half ($ours, idle 12\.4 h, $sooner: Build/Products)\$" "$T/out")" = 1
  # The process look holds for a folder that goes sooner, and the idle time rises as space comes free.
  fresh && xdd "$L/named" && aged 30 "$L/named"
  python3 -c 'import time; time.sleep(120)' "$L/named" &
  namer=$!
  until ps -o args= -p "$namer" 2>/dev/null | grep -q "agent-builds/named" || [ "$n" -ge 100 ]; do sleep 0.1 && n=$((n + 1)); done
  keep_round 15
  check "below the line, a folder idle 30 hours that a process names on its command line: it stays (exit 0)" test "$?" = 0 -a "$(there "$L/named" && echo there)" = there
  check "  with a line that says why" has "$T/out" "^kept  *$L/named (a process has a file open in it, or names it)\$"
  kill "$namer" && wait "$namer" 2>/dev/null
  fresh && mkbuilt "$R/idle-18" 18 && mkbuilt "$R/idle-16" 16
  ac_py 'free = [15.0]
ac.free_bytes = lambda path: int(free[0] * ac.GB)
gone = ac.Round.gone
def went(self, label, *more):
    gone(self, label, *more)
    free[0] = 18.0  # that delete freed 3 GB
ac.Round.gone = went
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "15 GB free (12.5 hours): the folder idle 18 hours goes; then 18 GB are free (19.4 hours), and the one idle 16 hours stays (exit 0)" test "$?" = 0 -a \
    "$(went "$R/idle-18" && there "$R/idle-16" && echo yes)" = yes
  ac_py 'print(ac.home_disk(ac.satlib.HOME + "/.derived"), ac.home_disk("/dev"), ac.home_disk(ac.satlib.HOME + "/not-there"))' >"$T/out" 2>&1
  check "a folder is on the disk of the home folder by its device number: the shared build folder is, /dev (another file system) is not, and a folder that is not there is not" \
    is "$(cat "$T/out")" "True False False"
  unset KEEP_FREE_GB AUTO_CLEANUP_BUILD_ROOTS

  # One round with --apply at a time: a second one that starts while the first works deletes nothing, and says so.
  fresh && mkbuilt "$R/a" && mkbuilt "$R/b"
  during "$R/a" 1 "'$S/auto-cleanup' --apply >'$T/second' 2>&1; echo \"exit \$?\" >>'$T/second'"
  check "a second round with --apply while the first one asks which processes use a folder: it ends with exit 0, and deletes nothing" test \
    "$(tail -1 "$T/second")" = "exit 0" -a "$(grep -c '^deleted ' "$T/second")" = 0
  check "  its line says why" has "$T/second" "^done: another round with --apply runs now (it holds the lock of $HOME/Library/Logs/satellites): this one deleted nothing\.\$"
  check "  and the log has that line" has "$(aclog)" " done: another round with --apply runs now "
  check "  the first round deleted the build output of both folders" test "$(cleaned "$R/a" && cleaned "$R/b" && echo both)" = both
  # The lock first, then the log: a round that does not run moves no log aside, also where the log grew over 1 MB meanwhile.
  fresh && mkbuilt "$R/a" && mkbuilt "$R/b" && rm -f "$(aclog).1" && head -c 1100000 /dev/zero | tr '\0' x >"$T/filler" && echo >>"$T/filler"
  during "$R/a" 1 "cat '$T/filler' >>'$(aclog)' && '$S/auto-cleanup' --apply >'$T/second' 2>&1; echo \"exit \$?\" >>'$T/second'"
  check "a second round with --apply while the first one runs, and a log that grew over 1 MB meanwhile: the second one deletes nothing (exit 0), and moves no log to .1" test \
    "$(tail -1 "$T/second")" = "exit 0" -a ! -e "$(aclog).1"
  check "  the log has its line, and after it the last line of the first round" test "$(grep -c " done: another round with --apply runs now " "$(aclog)")" -ge 1 -a \
    "$(tail -1 "$(aclog)" | grep -c " done: deleted 2 items, ")" = 1
  # A lock of the rounds that cannot be taken for another reason: here a folder of the log that you may write in, but not read.
  fresh && mkbuilt "$R/unlocked" && chmod 300 "$HOME/Library/Logs/satellites"
  "$S/auto-cleanup" --check >"$T/check" 2>&1
  n=$?
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  h=$?
  chmod 700 "$HOME/Library/Logs/satellites"
  check "a folder of the log that you may write in but not read, which holds the lock of the rounds: --check ends with exit 1, and says why" test "$n" = 1 -a \
    "$(grep -c "^satellites auto-cleanup: the lock of a round with --apply cannot be taken on $HOME/Library/Logs/satellites (Permission denied)\$" "$T/check")" = 1
  check "  a round with --apply deletes nothing, and ends with exit 1" test "$h" = 1 -a "$(there "$R/unlocked" && echo there)" = there
  check "  its one line starts with failed, and names the folder and the cause" test "$(wc -l <"$T/out" | tr -d ' ')" = 1 -a \
    "$(grep -c "^failed  *$HOME/Library/Logs/satellites (the lock of a round with --apply cannot be taken on this folder (Permission denied): this round deleted nothing)\$" "$T/out")" = 1
  check "  and the log has that line" has "$(aclog)" " failed  *$HOME/Library/Logs/satellites (the lock of a round with --apply cannot be taken on this folder (Permission denied): "
  n=0

  # The last line is written also when the free space cannot be read for it.
  fresh && mkbuilt "$R/last"
  ac_py 'def free_bytes(path):
    raise OSError(5, "Input/output error")
ac.free_bytes = free_bytes
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  check "the free space cannot be read for the last line: the round ends with exit 1, after its delete" test "$?" = 1 -a "$(went "$R/last" && echo gone)" = gone
  check "  its last line says so" has "$T/out" "^done: deleted 1 item, [0-9.]* GB by size; the free space cannot be read (Input/output error)\.\$"
  check "  and the log has that line" has "$(aclog)" " done: deleted 1 item, [0-9.]* GB by size; the free space cannot be read (Input/output error)\.\$"
  unset HEALTH_LOW_FREE_GB
}

# The newest change of an entry is the newer of its two dates: the change of its content (mtime) and the change of its
# record (ctime). A copy that keeps the old dates of what it copies (cp -p, rsync -a) has the ctime of the moment it
# was made, so it is not idle. The tests cannot make a ctime old: everywhere else it reads as the mtime (new_env).
test_auto_cleanup_ctime() {
  new_env auto_cleanup_ctime
  local L=$HOME/agent-builds R=$HOME/.derived cut
  config "# a round that deletes needs a config file\n"
  export HEALTH_LOW_FREE_GB=0 AUTO_CLEANUP_BUILD_ROOTS=$L
  xdd "$HOME/saved/app" && echo "the result of a test" >"$HOME/saved/app/Build/Products/result.txt" && old "$HOME/saved" && mkdir -p "$L" &&
    cp -Rp "$HOME/saved/app" "$L/app"
  check "(the fixture: the copy has the old dates of what it copied)" is "$(stat -f %m "$L/app/Build/Products/result.txt")" "$(stat -f %m "$HOME/saved/app/Build/Products/result.txt")"
  env -u PYTHONPATH "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a build folder in a listed folder, copied a moment ago with the old dates of its files: a round keeps its build output (exit 0)" test "$?" = 0 -a \
    -f "$L/app/Build/Products/result.txt"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  where the ctime reads as the mtime (the stand-in of the tests), the same round deletes it: the ctime kept it" test "$?" = 0 -a ! -e "$L/app/Build/Products"
  # The round's own removal of a file that has a second name in another part sets the ctime of that name: that is no new
  # work. On a nearly full disk the older folder goes whole, which frees enough, and the younger one stays. The clock of
  # the round stands a little over 6 hours after the fixture was made: its ctimes are real, and cannot be made old.
  unset AUTO_CLEANUP_BUILD_ROOTS
  mkroot "$R" && mkbuilt "$R/older" && mkdir -p "$R/older/Build/Intermediates.noindex" && ln "$R/older/Build/Products/app" "$R/older/Build/Intermediates.noindex/app" &&
    mkbuilt "$R/younger" && sleep 1
  cut=$(python3 -c 'import time; print(time.time())')
  sleep 1
  CUT=$cut OLDER=$R/older HEALTH_LOW_FREE_GB=10 env -u PYTHONPATH python3 -c "$AC_LOAD"'now = float(os.environ["CUT"]) + ac.IDLE_LOW
ac.time.time = lambda: now  # every date of the fixture is over 6 hours old to the round, and its own removals are not
ac.free_bytes = lambda path: (9 if os.path.exists(os.environ["OLDER"] + "/Build/Products/app") else 11) * ac.GB
sys.exit(ac.main(["--apply"]))' "$S/auto-cleanup" >"$T/out" 2>&1
  check "below the LOW-DISK line, two build folders idle 6 hours, and in the older one a file with a name in two parts: the older one is cleaned whole (exit 0)" test "$?" = 0 -a \
    "$(cleaned "$R/older" && echo whole)" = whole
  check "  its line names both parts" has "$T/out" "^deleted .* $R/older (build output in a build folder that Satellites made, idle 6 h; less is free than the LOW-DISK line: Build/Intermediates.noindex, Build/Products)\$"
  check "  that frees enough: the younger one stays" [ -f "$R/younger/Build/Products/app" ]
  unset HEALTH_LOW_FREE_GB AUTO_CLEANUP_BUILD_ROOTS
}

# Build folders that Satellites did not make. An agent names its own (xcodebuild -derivedDataPath <folder>/<name>):
# such a folder holds Xcode's info.plist, and no origin file of Satellites. A round cleans it only when the person
# listed the folder that it is in (AUTO_CLEANUP_BUILD_ROOTS): then the same parts go, by the rules and looks of a
# folder of Xcode's DerivedData. A listed folder is asked with the care of the shared build folder: where it is no
# folder in which a round deletes, the round deletes nothing in it, and says why.
test_auto_cleanup_build_roots() {
  new_env auto_cleanup_build_roots
  local R=$HOME/.derived L=$HOME/agent-builds X=$HOME/Library/Developer/Xcode/DerivedData E=$T/elsewhere M before d rc holder namer why lead
  local listed="build output in a build folder in a folder that you listed" nothing="nothing in it is cleaned"
  kept() { has "$T/out" "^kept  *$1 ($2)\$"; } # folder reason -> the round says that this folder is kept, with this reason
  export HEALTH_LOW_FREE_GB=0
  config "# a round that deletes needs a config file\n"
  mkroot "$R" && mkdir -p "$E"
  # What agents leave in the folder of their build folders: two build folders that were named for a build, each
  # with every kind of build output, and with what a round never deletes.
  for d in fix-login new-icons; do
    xdd "$L/$d" && mkdir -p "$L/$d/Index.noindex" "$L/$d/SDKExplicitPrecompiledModules/x" "$L/$d/SourcePackages/artifacts" "$L/$d/Logs/Test/run.xcresult" &&
      echo i >"$L/$d/Index.noindex/i" && echo m >"$L/$d/SDKExplicitPrecompiledModules/x/m.pcm" && echo "an artifact" >"$L/$d/SourcePackages/artifacts/a" &&
      echo "the result of a test" >"$L/$d/Logs/Test/run.xcresult/data" && echo "saved at its top" >"$L/$d/notes.txt"
  done
  # And what is no such build folder, or must stay as it is.
  mkdir -p "$L/no-plist/Build/Products" && echo x >"$L/no-plist/Build/Products/app" # a folder without Xcode's info.plist
  mkdir -p "$L/app-plist/Build/Products" && echo x >"$L/app-plist/Build/Products/app" && /usr/bin/plutil -create xml1 "$L/app-plist/info.plist" &&
    /usr/bin/plutil -insert CFBundleName -string MyApp "$L/app-plist/info.plist" # one whose info.plist names no workspace: the Info.plist of an app
  xdd "$L/.hidden"                                # a folder whose name starts with a dot
  xdd "$L/feature/login"                          # a build folder deeper in the listed folder: a branch name with a slash
  xdd "$E/target" && ln -s "$E/target" "$L/link"  # a symlink in the listed folder
  xdd "$L/fresh"                                  # idle for too short
  xdd "$L/open" && xdd "$L/named" && xdd "$L/locked" # in use: a file is open in it; a process names it; a build of Satellites holds its lock
  xdd "$L/with-git" && mkdir -p "$L/with-git/Build/Products/Lib/.git"
  xdd "$L/Release.xcarchive"
  mkdir -p "$L/ModuleCache.noindex/x" && echo x >"$L/ModuleCache.noindex/x/m.pcm" # a folder with the name of a cache folder, at the top of the listed folder
  mkdir -p "$L/.satellites-deleting-part-0123456789abcdef" && echo "mine" >"$L/.satellites-deleting-part-0123456789abcdef/f" # a hidden name of a round, at its top
  old "$L" "$E"
  aged 10 "$L/fresh"
  (exec 3<"$L/open/Build/Products/app"; echo open >"$T/held"; exec sleep 120) &
  holder=$!
  waitfor "$T/held"
  python3 -c 'import time; time.sleep(120)' "$L/named" &
  namer=$!
  d=0
  until ps -o args= -p "$namer" 2>/dev/null | grep -q "agent-builds/named" || [ "$d" -ge 100 ]; do sleep 0.1 && d=$((d + 1)); done
  hold "$L/locked" lock
  before=$(snap "$L" "$E")
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "without the setting, a round deletes nothing in a folder with build folders that Satellites did not make (exit 0): every file is as it was" test "$?" = 0 -a \
    "$(snap "$L" "$E")" = "$before"
  check "  and it has no line for that folder" hasnt "$T/out" "$L"
  export AUTO_CLEANUP_BUILD_ROOTS=$L
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "with the folder listed, a round without --apply exits 0" is "$?" 0
  check "  it names the two idle build folders in it, each with the parts that would go: also the folder of the explicit modules of the SDK" is \
    "$(grep -c "^would-delete  *[0-9.]*GB $L/[a-z-]* ($listed, idle [0-9.]* h: Build/Intermediates.noindex, Build/Products, Index.noindex, SDKExplicitPrecompiledModules)\$" "$T/out")" 2
  check "  and no other folder there" is "$(grep -c "^would-delete .* $L/" "$T/out")" 2
  check "  the command of its last line holds the setting" has "$T/out" "This deletes it: AUTO_CLEANUP_BUILD_ROOTS=$L HEALTH_LOW_FREE_GB=0 $SAT_BIN auto-cleanup --apply --no-xcode-caches\$"
  check "  and nothing was deleted" is "$(snap "$L" "$E")" "$before"
  before=$(SNAP_SKIP="^$L/(fix-login|new-icons)/(Build/Intermediates\.noindex|Build/Products|Index\.noindex|SDKExplicitPrecompiledModules)(/|\$)" snap "$L" "$E")
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a round with --apply exits 0" is "$?" 0
  check "  the build output of the two build folders is gone" test ! -e "$L/fix-login/Build/Products" -a ! -e "$L/fix-login/Build/Intermediates.noindex" -a \
    ! -e "$L/fix-login/Index.noindex" -a ! -e "$L/fix-login/SDKExplicitPrecompiledModules" -a ! -e "$L/new-icons/Build/Products"
  check "  each folder itself stays, with Xcode's info.plist, its packages, its logs with the result of a test, and the file at its top" test \
    "$(cat "$L/fix-login/SourcePackages/artifacts/a" "$L/fix-login/Logs/Test/run.xcresult/data" "$L/fix-login/notes.txt" | tr '\n' ' ')" = "an artifact the result of a test saved at its top " \
    -a -f "$L/fix-login/info.plist"
  check "  and everything else in the listed folder is as it was, byte for byte: nothing but those parts went" is \
    "$(SNAP_SKIP="^$L/(fix-login|new-icons)/(Build/Intermediates\.noindex|Build/Products|Index\.noindex|SDKExplicitPrecompiledModules)(/|\$)" snap "$L" "$E")" "$before"
  check "  one line for each, with the parts that went" is "$(grep -c "^deleted  *[0-9.]*GB $L/[a-z-]* ($listed, idle [0-9.]* h: Build/Intermediates.noindex, .*, SDKExplicitPrecompiledModules)\$" "$T/out")" 2
  check "  and the log has them" is "$(grep -c " deleted  *[0-9.]*GB $L/[a-z-]* ($listed, idle " "$(aclog)")" 2
  check "a folder without Xcode's info.plist is not looked at: its build output stays" [ -f "$L/no-plist/Build/Products/app" ]
  check "  nor is one whose info.plist names no workspace (the Info.plist of an app)" [ -f "$L/app-plist/Build/Products/app" ]
  check "  nor one whose name starts with a dot" [ -f "$L/.hidden/Build/Products/app" ]
  check "  nor a build folder deeper in the listed folder: a round looks at the folders directly in it" [ -f "$L/feature/login/Build/Products/app" ]
  check "a symlink in the listed folder is never followed" test -L "$L/link" -a -f "$E/target/Build/Products/app"
  check "a build folder that changed 10 hours ago keeps its build output" [ -f "$L/fresh/Build/Products/app" ]
  check "one in which a process has a file open keeps it, however old its files are" [ -f "$L/open/Build/Products/app" ]
  check "  with a line that says why" kept "$L/open" "a process has a file open in it, or names it"
  check "  and so does one that a process names on its command line" test -f "$L/named/Build/Products/app" -a \
    "$(grep -c "^kept  *$L/named (a process has a file open in it, or names it)\$" "$T/out")" = 1
  check "  and one whose lock a build of Satellites holds" [ -f "$L/locked/Build/Products/app" ]
  check "one that holds git data in a part keeps every part, and the round says why" test -f "$L/with-git/Build/Products/app" -a \
    "$(grep -c "^kept  *$L/with-git (it holds a git repository or checkout (Build/Products/Lib/.git): no part of this build folder goes while that is there)\$" "$T/out")" = 1
  check "one that is an Xcode archive by its name stays" kept "$L/Release.xcarchive" "it is an Xcode archive, by its name"
  check "a folder with the name of a cache folder at the top of the listed folder stays: Xcode keeps such folders at the top of its own DerivedData only" \
    [ -f "$L/ModuleCache.noindex/x/m.pcm" ]
  check "  and so does a folder there with the hidden name of a round: a round finishes a delete only directly in a build folder" has "$L/.satellites-deleting-part-0123456789abcdef/f" "mine"
  check "nothing is left under a hidden name of this round" is "$(find "$L" -name '.satellites-deleting-*')" "$L/.satellites-deleting-part-0123456789abcdef"
  kill "$holder" "$namer"
  wait "$holder" "$namer" 2>/dev/null
  unhold lock
  aged 80 "$L/fresh"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "once nothing uses them, and the last one was idle 72 hours too, the next round deletes the build output of those four" test \
    ! -e "$L/open/Build/Products" -a ! -e "$L/named/Build/Products" -a ! -e "$L/locked/Build/Products" -a ! -e "$L/fresh/Build/Products"
  # A delete that dies halfway leaves the part under its hidden name, in its own build folder: the next round finishes it.
  xdd "$L/dies" && old "$L/dies"
  ac_py 'real = ac.os.unlink
def dies(name, *a, **k):
    if name == "app":
        raise OSError(5, "a test stops the delete here")
    real(name, *a, **k)
ac.os.unlink = dies
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  rc=$?
  d=$(ls -d "$L"/dies/.satellites-deleting-part-* 2>/dev/null)
  check "a delete in a listed folder that dies halfway (exit 1): the part is left under its hidden name, at the top of its own build folder" test "$rc" = 1 -a -f "$d/app"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  the next round removes it (exit 0)" test "$?" = 0 -a ! -e "$d"

  # A listed folder that is no folder in which a round deletes: nothing in it goes, and the round says why. Each one
  # holds a build folder that was named for a build, idle for long: it must be as it was after a round with --apply.
  refused() { # listed-folder build-folder-in-it reason -> a round with that folder listed deletes nothing in it, and says why
    local snapped
    snapped=$(snap "$2")
    AUTO_CLEANUP_BUILD_ROOTS=$1 "$S/auto-cleanup" --apply >"$T/out" 2>&1
    [ "$?" -le 1 ] && [ "$(snap "$2")" = "$snapped" ] && kept "$1" "$nothing: $3"
  }
  xdd "$HOME/at-home" && old "$HOME/at-home"
  check "the home folder as a listed folder: nothing in it is cleaned, and the round says why" refused "$HOME" "$HOME/at-home" "it is your home folder, a folder above it, or a broad folder"
  check "  and so for a folder above it" refused "$T" "$HOME/at-home" "it is your home folder, a folder above it, or a broad folder"
  xdd "$HOME/Developer/app" && old "$HOME/Developer"
  check "a broad folder (Developer)" refused "$HOME/Developer" "$HOME/Developer/app" "it is your home folder, a folder above it, or a broad folder"
  mkdir -p "$HOME/work/repo/.git" && xdd "$HOME/work/repo/app" && xdd "$HOME/work/repo/builds/app" && old "$HOME/work"
  check "a git checkout" refused "$HOME/work/repo" "$HOME/work/repo/app" "it is a git checkout"
  check "a folder inside a git checkout" refused "$HOME/work/repo/builds" "$HOME/work/repo/builds/app" "it is inside a git checkout ($HOME/work/repo holds a .git)"
  xdd "$X/MyApp-abc" && xdd "$X/sub/app" && old "$X" && ln -s "$X/sub" "$HOME/into-xcode"
  why="it is Xcode's own DerivedData, or a folder in it: in there, only the second opt-in clears build output (satellites setup --xcode-caches)"
  check "Xcode's own DerivedData" refused "$X" "$X/MyApp-abc" "$why"
  check "  a folder in it" refused "$X/sub" "$X/sub/app" "$why"
  check "  and a symlink that leads into it" refused "$HOME/into-xcode" "$X/sub/app" "$why"
  xdd "$R/agent" && xdd "$R/sub/agent" && old "$R/agent" "$R/sub"
  why="it is the shared build folder of Satellites (DERIVED_DATA_ROOT), or a folder in it: a build folder there is cleaned only when Satellites made it\. To have the other ones there cleaned too, set DERIVED_DATA_ROOT to a different folder, and list this one in AUTO_CLEANUP_BUILD_ROOTS"
  check "the shared build folder of Satellites itself: a build folder there that Satellites did not make stays" refused "$R" "$R/agent" "$why"
  check "  and a folder in it" refused "$R/sub" "$R/sub/agent" "$why"
  xdd "$E/real-root/app" && old "$E/real-root" && ln -s "$E/real-root" "$HOME/link-root"
  check "a symlink to a folder" refused "$HOME/link-root" "$E/real-root/app" "it is not a real folder, or a symlink leads to it ($E/real-root)"
  mkdir -p "$E/up" && xdd "$E/up/builds/app" && old "$E/up" && ln -s "$E/up" "$HOME/up-link"
  check "  a symlink to a folder above it" refused "$HOME/up-link/builds" "$E/up/builds/app" "it is not a real folder, or a symlink leads to it ($E/up/builds)"
  mkdir -p "$HOME/builds/inner" && xdd "$HOME/builds/app" && old "$HOME/builds"
  check "a path with .. in it" refused "$HOME/builds/inner/.." "$HOME/builds/app" "its path holds \"..\", which can name two folders: name the folder itself in AUTO_CLEANUP_BUILD_ROOTS"
  xdd "$HOME/single" && old "$HOME/single"
  check "a build folder itself (it holds Xcode's info.plist): the folder to list is the one that it is in" refused "$HOME/single" "$HOME/single" \
    "it holds Xcode's info.plist, so it is a build folder itself: list the folder that it is in, and a round cleans the build folders in that one"
  xdd "$HOME/big-plist/app" && python3 -c 'import sys; open(sys.argv[1], "w").write("<!-- " + "x" * 1100000 + " -->")' "$HOME/big-plist/info.plist" && old "$HOME/big-plist"
  check "  and so one whose info.plist was not examined (over 1 MB): it may be Xcode's" refused "$HOME/big-plist" "$HOME/big-plist/app" \
    "it holds Xcode's info.plist, so it is a build folder itself: list the folder that it is in, and a round cleans the build folders in that one"
  xdd "$HOME/.Trash/old-builds/app" && old "$HOME/.Trash/old-builds"
  check "a folder in the Trash: no round looks there" refused "$HOME/.Trash/old-builds" "$HOME/.Trash/old-builds/app" "it is your Trash, or a folder in it: no round looks in the Trash"
  : >"$(aclog)"
  AUTO_CLEANUP_BUILD_ROOTS=$HOME/not-made-yet "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a listed folder that is not there: the round says so (exit 0)" test "$?" = 0 -a "$(grep -c "^kept  *$HOME/not-made-yet ($nothing: it is not there)\$" "$T/out")" = 1
  check "  and does not write that to its log every hour" hasnt "$(aclog)" "not-made-yet"
  AUTO_CLEANUP_BUILD_ROOTS=$HOME "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  a folder in which nothing is cleaned for a lasting reason is in the log" has "$(aclog)" " kept  *$HOME ($nothing: it is your home folder"
  AUTO_CLEANUP_BUILD_ROOTS=agent-builds "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a listed folder that is no absolute path stops the round (exit 64)" is "$?" 64
  check "  the message names the setting and the entry" has "$T/out" "^satellites auto-cleanup: AUTO_CLEANUP_BUILD_ROOTS entry 'agent-builds' must be an absolute path"
  AUTO_CLEANUP_BUILD_ROOTS=agent-builds "$S/auto-cleanup" --check >"$T/out" 2>&1
  check "  and --check says the same (exit 64)" is "$?" 64
  AUTO_CLEANUP_BUILD_ROOTS=$HOME,$L "$S/auto-cleanup" --check >"$T/out" 2>&1
  check "a listed folder in which a round deletes nothing is no bad setting: --check ends with exit 0" is "$?" 0
  # One folder that is refused does not stop the other ones; a folder that is listed twice is looked at once; and a
  # "~/" at the start of an entry is the home folder.
  xdd "$L/again" && old "$L/again"
  # shellcheck disable=SC2088 # the text "~/" itself, as a person writes it in the config file
  AUTO_CLEANUP_BUILD_ROOTS="$HOME, ~/agent-builds,$L/" "$S/auto-cleanup" >"$T/out" 2>&1
  check "a list with a folder in which nothing is cleaned, and the same folder twice (once with ~/, once with a slash at its end): the round names the build folder once" is \
    "$(grep -c "^would-delete .* $L/again ($listed, " "$T/out")" 1
  check "  and says of the other folder why nothing in it is cleaned" kept "$HOME" "$nothing: it is your home folder, a folder above it, or a broad folder"

  # Right before each rename and each removal, a round asks once more whether the listed folder is still one in
  # which it deletes: a .git that appears in it while the round looks ends the work there.
  export AC_ARGS="--apply"
  during "$L/again" 2 "mkdir '$L/.git'"
  check "a .git that appears in the listed folder once the parts of a build folder there have their hidden names: the round ends with exit 1" is "$?" 1
  check "  nothing in that build folder was deleted: its parts are back under their own names" test -f "$L/again/Build/Products/app" -a -z "$(find "$L/again" -name '.satellites-deleting-*')"
  check "  a line that starts with failed says that nothing more is cleaned in the listed folder, and why" has "$T/out" \
    "^failed  *build folders in $L (RuntimeError: nothing more is cleaned in $L: it is a git checkout; the rest of this part was not done)\$"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  the next round deletes nothing in it either, and says why" test -f "$L/again/Build/Products/app" -a "$(grep -c "^kept  *$L ($nothing: it is a git checkout)\$" "$T/out")" = 1
  rmdir "$L/.git"
  # A build folder that is moved into a checkout while the round looks: it is not the folder that the round opened.
  # (The round before put the parts back under their names, which counts as a change of the build folder: so it is aged again.)
  mkdir -p "$HOME/work/other/.git" && old "$L/again"
  during "$L/again" 1 "mv '$L/again' '$HOME/work/other/again' && mkdir '$L/again'"
  check "a build folder in a listed folder that is moved into a checkout while a round looks at it: nothing in it is deleted" [ -f "$HOME/work/other/again/Build/Products/app" ]
  check "  the round says that it is not the folder that it opened" has "$T/out" "^kept  *$L/again ($L/again is not the folder that this round opened anymore (it was moved away, or replaced): "
  unset AC_ARGS

  # Listed folders that lie in one another, or around the shared build folder, are refused: a part of a build folder
  # in the one could hold build folders of the other.
  xdd "$HOME/nest/app" && xdd "$HOME/nest/inner/app" && old "$HOME/nest"
  AUTO_CLEANUP_BUILD_ROOTS="$HOME/nest,$HOME/nest/inner" "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "two listed folders, one inside the other: nothing in either is cleaned (exit 0)" test "$?" = 0 -a -f "$HOME/nest/app/Build/Products/app" -a -f "$HOME/nest/inner/app/Build/Products/app"
  check "  each one has a line that names the other" test \
    "$(grep -c "^kept  *$HOME/nest ($nothing: it lies in another folder that you listed ($HOME/nest/inner), or holds it: list only one of the two)\$" "$T/out")" = 1 -a \
    "$(grep -c "^kept  *$HOME/nest/inner ($nothing: it lies in another folder that you listed ($HOME/nest), or holds it: list only one of the two)\$" "$T/out")" = 1
  xdd "$HOME/jobs/app" && mkroot "$HOME/jobs/app/Build" && mkdir -p "$HOME/jobs/app/Build/Products/Logs/Test/only.xcresult" &&
    echo "the result of a test" >"$HOME/jobs/app/Build/Products/Logs/Test/only.xcresult/data" && old "$HOME/jobs"
  DERIVED_DATA_ROOT=$HOME/jobs/app/Build AUTO_CLEANUP_BUILD_ROOTS=$HOME/jobs "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a listed folder that holds the shared build folder (here the Build folder of a build folder in it): nothing in it is cleaned (exit 0)" test "$?" = 0 -a \
    -f "$HOME/jobs/app/Build/Products/Logs/Test/only.xcresult/data"
  check "  the round says why" kept "$HOME/jobs" "$nothing: it holds the shared build folder of Satellites (DERIVED_DATA_ROOT), which a part of a build folder in it could hold too: list a folder that does not hold it"
  # A folder listed twice: only a spelling that a round takes stands for it. An entry that ends with a space is refused.
  xdd "$HOME/real-builds/app" && old "$HOME/real-builds" && ln -s "$HOME/real-builds" "$HOME/builds-link"
  AUTO_CLEANUP_BUILD_ROOTS="$HOME/builds-link,$HOME/real-builds" "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a folder listed first through a symlink, then by its own path: the round cleans it (exit 0)" test "$?" = 0 -a ! -e "$HOME/real-builds/app/Build/Products"
  check "  and says why nothing is cleaned behind the symlink" kept "$HOME/builds-link" "$nothing: it is not a real folder, or a symlink leads to it ($HOME/real-builds)"
  xdd "$HOME/spaced/app" && xdd "$HOME/spaced /app" && old "$HOME/spaced" "$HOME/spaced "
  AUTO_CLEANUP_BUILD_ROOTS="$HOME/spaced " "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "an entry that ends with a space: nothing is cleaned in the folder of that name, nor in the one without the space (exit 0)" test "$?" = 0 -a \
    -f "$HOME/spaced/app/Build/Products/app" -a -f "$HOME/spaced /app/Build/Products/app"
  check "  a line names the entry, and why" kept "$HOME/spaced" "$nothing: its entry '$HOME/spaced ' ends with a space, which can be a part of a name: write it without"

  # In a folder of its own: names on a command line, an info.plist that cannot be read, a date in the future, a .git at the top.
  M=$HOME/more && mkdir -p "$M" "$HOME/work/wt"
  for d in -fix-login "My App" "Feature One (Main) (Debug) - Build 2" " Lead" closed future checkout build-git; do xdd "$M/$d"; done
  echo x >"$M/future/notes.txt" && mkdir "$M/checkout/.git" "$M/build-git/Build/.git" && old "$M" && touch -t 203501010000 "$M/future/notes.txt" && chmod 000 "$M/closed/info.plist"
  (cd "$M" && exec python3 -c 'import time; time.sleep(120)' xcodebuild -derivedDataPath -fix-login) &
  holder=$!
  (cd "$HOME/work/wt" && exec python3 -c 'import time; time.sleep(120)' xcodebuild -derivedDataPath "../../more/My App" -resultBundlePath "./../out.xcresult") &
  namer=$!
  (cd "$HOME/work/wt" && exec python3 -c 'import time; time.sleep(120)' xcodebuild -derivedDataPath "../../more/Feature One (Main) (Debug) - Build 2" -scheme MyApp \
    -destination generic/platform=iOS) &
  why=$!
  (cd "$M" && exec python3 -c 'import time; time.sleep(120)' xcodebuild -derivedDataPath " Lead" -scheme MyApp) &
  lead=$!
  d=0
  until { ps -o args= -p "$holder" | grep -q fix-login && ps -o args= -p "$namer" | grep -q out.xcresult && ps -o args= -p "$why" | grep -q platform=iOS &&
    ps -o args= -p "$lead" | grep -q Lead; } 2>/dev/null || [ "$d" -ge 100 ]; do sleep 0.1 && d=$((d + 1)); done
  AUTO_CLEANUP_BUILD_ROOTS=$M "$S/auto-cleanup" --apply >"$T/out" 2>&1
  rc=$?
  kill "$holder" "$namer" "$why" "$lead" && wait "$holder" "$namer" "$why" "$lead" 2>/dev/null
  chmod 644 "$M/closed/info.plist"
  check "a process that names a build folder by a relative name that starts with a dash (-fix-login), from the folder that it works in: it keeps its build output" \
    kept "$M/-fix-login" "a process has a file open in it, or names it"
  check "  and so one that names it with a space in its name, before a later argument with .. in it" kept "$M/My App" "a process has a file open in it, or names it"
  check "  and one whose name holds ten spaces and parentheses, before more arguments: each word that it could end at counts" \
    kept "$M/Feature One (Main) (Debug) - Build 2" "a process has a file open in it, or names it"
  check "  and one whose name starts with a space, which the command line cannot tell from the space before it" kept "$M/ Lead" "a process has a file open in it, or names it"
  check "a build folder whose info.plist cannot be read: it is kept, with a line that starts with failed (exit 1)" test "$rc" = 1 -a -f "$M/closed/Build/Products/app" -a \
    "$(grep -c "^failed  *$M/closed (cannot read all of it (info.plist: Permission denied): it is kept)\$" "$T/out")" = 1
  check "a build folder with a file dated in the future: it is kept, with a line that says so" kept "$M/future" \
    "something in it is dated 2035-01-01 00:00, in the future: how long it was idle cannot be told"
  M=$M ac_py 'import errno
real = ac.fcntl.flock
def flock(fd, how):  # a disk without locks (made up here): any other error than a lock that someone holds
    if ac.satlib.kernel_path(fd) == os.environ["M"] + "/future":
        raise OSError(errno.ENOTSUP, "Operation not supported")
    return real(fd, how)
ac.fcntl.flock = flock
os.environ["AUTO_CLEANUP_BUILD_ROOTS"] = os.environ["M"]
sys.exit(ac.main(["--apply"]))' >"$T/lock-out" 2>&1
  check "a build folder whose lock fails for another reason than a lock that someone holds: it is kept, with a line that starts with failed (exit 1)" test "$?" = 1 -a \
    "$(grep -c "^failed  *$M/future (cannot read all of it ($M/future: Operation not supported): it is kept)\$" "$T/lock-out")" = 1
  check "a build folder with a .git at its top, and one whose Build folder holds a .git: each keeps its build output, with a line" test \
    -f "$M/checkout/Build/Products/app" -a -f "$M/build-git/Build/Products/app" -a \
    "$(grep -c "^kept  *$M/checkout (it holds a .git at its top: it is a git checkout itself, or a repository: no part of this build folder goes while that is there)\$" "$T/out")" = 1 -a \
    "$(grep -c "^kept  *$M/build-git (its Build folder holds a .git: that folder is a git checkout, or a repository: no part of this build folder goes while that is there)\$" "$T/out")" = 1
  unset AUTO_CLEANUP_BUILD_ROOTS HEALTH_LOW_FREE_GB
}

# The checkouts of your agents (experimental, an inventory). A round lists the linked git worktrees of the
# repositories in AUTO_CLEANUP_WORKTREE_REPOS, and of no other one. It removes none of them, with --apply or
# without. Each line holds where the checkout is, its branch, its size, its last activity, and two answers:
# whether it holds uncommitted files, and unpushed commits. Each is yes, no or unknown, and any doubt is unknown.
# No line holds a command, and none says that a checkout can go. The repositories here are real ones, which the
# test makes in its own folder.
test_auto_cleanup_checkouts() {
  new_env auto_cleanup_checkouts
  local W=$T/repo A=$T/repo/.git/worktrees L=$HOME/Library/Logs/satellites/auto-cleanup-checkouts.txt Q=$T/merged d rc sha before ran=$T/ran
  # checkout branch uncommitted unpushed -> the round has this line for the checkout (each of the three as a pattern)
  listed() { has "$T/out" "^checkout  *[0-9.]*GB $T/$1 (checkout of $W: $2; last activity 20[0-9-]* ([a-z0-9 ]* ago); uncommitted: $3; unpushed: $4)\$"; }
  ran() { find "$T" -maxdepth 1 -name 'ran-*' | wc -l | tr -d ' '; } # how many of the commands that a repository names ran
  snapshot() { find "$W" "$T"/wt-* -exec stat -f '%N %HT %z %m %Mp%Lp %Sf' {} + | LC_ALL=C sort; } # every file of the repository and of its checkouts: its kind, size, date, mode and flags
  export HEALTH_LOW_FREE_GB=0
  if ! mkrepo "$W" || ! mkrepo "$T/other" || ! mkwt "$T/other" "$T/other-wt"; then
    skip "git cannot make a repository with a linked worktree here: the inventory of the checkouts was not tested"
    return
  fi
  tgit "$W" config status.showUntrackedFiles no # the repository hides new files from git status: a round must see them all the same
  for d in clean modified staged new ignored unpushed reflog rebase assume submodule unread missing locked gone lock; do mkwt "$W" "$T/wt-$d"; done
  mkwt "$W" "$T/wt-detached" --detach HEAD~1 && mkwt "$W" "$T/deep-wt"
  echo "let answer = 0" >"$T/wt-modified/App.swift"
  echo x >"$T/wt-staged/Staged.swift" && tgit "$T/wt-staged" add Staged.swift
  echo x >"$T/wt-new/New.swift" && echo "TOKEN=only-here" >"$T/wt-new/.env" && mkdir -p "$T/wt-new/build" && echo x >"$T/wt-new/build/local.txt" # a new file, next to files that git ignores
  mkdir -p "$T/wt-ignored/build/x" && echo x >"$T/wt-ignored/build/x/a.o" && echo "TOKEN=only-here" >"$T/wt-ignored/.env"
  for d in unpushed rebase; do echo x >"$T/wt-$d/Mine.swift" && tgit "$T/wt-$d" add -A && tgit "$T/wt-$d" commit -q -m "not pushed" >/dev/null 2>&1; done
  GIT_SEQUENCE_EDITOR="sed -i '' 's/^pick/edit/'" tgit "$T/wt-rebase" rebase -q -i HEAD~1 >/dev/null 2>&1 # a rebase that waits at its one commit
  for d in reflog unread missing; do # a commit that only the reflog of its checkout names
    echo "$d" >"$T/wt-$d/Mine.swift" && tgit "$T/wt-$d" add -A && tgit "$T/wt-$d" commit -q -m "left behind" >/dev/null 2>&1 &&
      tgit "$T/wt-$d" rev-parse HEAD >"$T/sha-$d" && tgit "$T/wt-$d" reset -q --hard main
  done
  chmod 000 "$A/wt-unread/logs/HEAD" # a reflog that cannot be read
  sha=$(cat "$T/sha-missing") && rm -f "$W/.git/objects/$(printf '%s' "$sha" | cut -c1-2)/$(printf '%s' "$sha" | cut -c3-)" # a commit that git cannot read
  tgit "$T/wt-assume" update-index --assume-unchanged App.swift && echo "let answer = 99" >"$T/wt-assume/App.swift"
  mkdir -p "$T/wt-submodule/vendor/lib" && echo "my notes" >"$T/wt-submodule/vendor/lib/notes.txt"
  tgit "$W" worktree lock "$T/wt-locked"
  rm -r "$T/wt-gone"
  : >"$A/wt-lock/index.lock" # the lock of a git command that runs, or that died
  deep "$T/deep-wt" Draft.swift # a new file whose path git cannot open: git status has a warning, and no line for it
  old "$W" "$T"/wt-* "$T/other" "$T/other-wt" 2>/dev/null
  sha=$(tgit "$T/wt-clean" rev-parse HEAD | cut -c1-7)

  config "# a round that deletes needs a config file\n"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "without AUTO_CLEANUP_WORKTREE_REPOS a round with --apply exits 0" is "$?" 0
  check "  it has no line for a checkout, and writes no list of them" test "$(grep -c "$T" "$T/out")" = 0 -a ! -e "$L"
  config "AUTO_CLEANUP_WORKTREE_REPOS=$W\n"
  before=$(snapshot)
  GIT_DIR=$T/other/.git GIT_WORK_TREE=$T/other GIT_INDEX_FILE=$T/no-index "$S/auto-cleanup" >"$T/out" 2>&1
  check "with the repository listed in the config file, a round without --apply exits 0, also in a shell whose GIT_DIR and GIT_WORK_TREE name another repository" is "$?" 0
  check "a checkout in which git status shows nothing, at a pushed commit: its line has its repository, its branch and commit, its size, its last activity, and no for both answers" \
    listed wt-clean "branch wt-clean, at $sha" no no
  check "  one without a branch says so" listed wt-detached "no branch, at [0-9a-f]\{7\}" no no
  check "a checkout with a changed file: uncommitted is yes, with the file" listed wt-modified "branch wt-modified, at $sha" "yes (1 changed or new: App.swift)" no
  check "  and so with a staged file" listed wt-staged ".*" "yes (1 changed or new: Staged.swift)" no
  check "  and with a new file, though the repository hides new files from git status; what git ignores next to it is named too, a folder that it ignores as a whole by the name of the folder" \
    listed wt-new ".*" "yes (1 changed or new: New.swift; and 2 that git ignores: .env, build/)" no
  check "a checkout with nothing but files that git ignores: uncommitted is yes too, and the answer names them" listed wt-ignored ".*" "yes (only what git ignores: .env, build/)" no
  check "a checkout with a commit that is on no remote-tracking branch: unpushed is yes" listed wt-unpushed ".*" no "yes (1 commit of it on no remote-tracking branch)"
  check "  also when only its reflog still names that commit" listed wt-reflog ".*" no \
    "yes (1 commit that it was at, on no remote-tracking branch: its reflog, ORIG_HEAD, REBASE_HEAD or FETCH_HEAD names them)"
  check "a doubt is unknown, for both answers: a rebase in progress, whose state no status shows" listed wt-rebase ".*" \
    "unknown (a rebase is in progress in it (rebase-merge in its git folder))" "unknown (a rebase is in progress in it (rebase-merge in its git folder))"
  check "  and the lock of a git command in its private git folder" listed wt-lock ".*" "unknown (its git folder holds index.lock, .*)" "unknown (its git folder holds index.lock, .*)"
  check "uncommitted is unknown for a file that git was told not to look at" listed wt-assume ".*" \
    "unknown (git was told not to look at a file in it (skip-worktree or assume-unchanged: App.swift))" no
  check "  and for something in the folder of a submodule, which no status looks into" listed wt-submodule ".*" \
    "unknown (the folder of its submodule vendor/lib holds something, and no git status looks into it)" no
  check "  and for a path that git skipped: a file in the checkout that git named neither as one of its commit nor as new or ignored" has "$T/out" \
    "^checkout  *[0-9.]*GB $T/deep-wt (checkout of $W: branch deep-wt, at $sha; last activity .*; uncommitted: unknown (it holds a file that git did not name: d*/.*Draft.swift); unpushed: no)\$"
  check "unpushed is unknown for a reflog that cannot be read" listed wt-unread ".*" no "unknown (cannot read $A/wt-unread/logs/HEAD: Permission denied)"
  check "  and for a commit that git cannot read: nothing says that it is gone" listed wt-missing ".*" no "unknown (git cannot read a commit that ORIG_HEAD names ($(cut -c1-7 "$T/sha-missing")))"
  check "a checkout whose folder is gone has a line too, with unknown for all that a round cannot read" has "$T/out" \
    "^checkout  *$T/wt-gone (checkout of $W: branch wt-gone, at $sha; last activity unknown; uncommitted: unknown (git has a record of it, but its folder is not there, or is not this checkout anymore); unpushed: unknown (git has .*))\$"
  check "a locked checkout says so" has "$T/out" "^checkout .* $T/wt-locked (.*; uncommitted: no; unpushed: no; locked)\$"
  check "every linked checkout of the repository has one line: 17 of them" is "$(grep -c "^checkout .* (checkout of $W: " "$T/out")" 17
  check "  the main checkout has none, and no checkout of a repository that is not listed" test "$(grep -c " $W (" "$T/out")" = 0 -a "$(grep -c "$T/other" "$T/out")" = 0
  check "no line holds a command, and none says that a checkout can go: no git, no remove, no candidate, no word that it is safe" is \
    "$(grep '^checkout ' "$T/out" | grep -ci "git -C\|git worktree\|worktree remove\|worktree prune\|rm -\|look first\|then remove\|candidate\|safe\|can go\|may go"):$(grep -ci "candidate\|worktree remove\|look first\|then remove" "$T/out")" "0:0"
  check "the last line of the list counts them, and says what the list is, and what its answers go by" has "$T/out" \
    "^checkouts: 17 listed, [0-9.]* GB by size\. This is an inventory (experimental): a round removes no checkout, and says of none that it can go\. \"unpushed\" goes by what the repository knew at its last fetch or push (a round makes no fetch), \"last activity\" by the dates of the files (a tool that only reads leaves none), and \"unknown\" stands where a round has a doubt\. git: git version [0-9][0-9.]*.* (/usr/bin/git)\.\$"
  check "  nothing was changed in the repository or in a checkout: every file has its kind, size, date, mode and flags; and no list was written" test "$(snapshot)" = "$before" -a ! -e "$L"
  # A round with --apply removes no checkout either: it writes the same list to a file of its own.
  ac_py 'real, asked = ac.git, set()
def watched(args, *a):
    words = list(args)
    while words[0] in ("-c", "--git-dir", "--work-tree"):
        words = words[2:]
    asked.add(" ".join(words[:2]) if words[0] == "worktree" else words[0])
    return real(args, *a)
ac.git = watched
code = ac.main(["--apply"])
print("git was asked:", ", ".join(sorted(asked)))
sys.exit(code)' >"$T/out" 2>&1
  check "a round with --apply exits 0, and changes nothing in the repository and its checkouts either" test "$?" = 0 -a "$(snapshot)" = "$before"
  check "  git lists every checkout as before" is "$(wtlist "$W" | wc -l | tr -d ' ')" 18
  check "  it asks git questions only: no call of it removes, prunes, moves or changes a checkout" has "$T/out" \
    "^git was asked: --version, cat-file, config, diff-tree, ls-files, rev-list, rev-parse, status, worktree list\$"
  check "  its last line counts the checkouts, says that a round removes none, and where the list is" has "$T/out" \
    "^done: deleted 0 items, 0\.0 GB by size; [0-9.]* GB free\. Checkouts: 17 listed; a round removes none (the list: $L)\.\$"
  check "it wrote the list to a file of its own, which says what it is" is "$(head -1 "$L")" \
    "# Satellites: the checkouts in the repositories that you listed for the automatic cleanup. It lists them, and removes none (satellites auto-cleanup --help)."
  check "  that file has every line about them that the round printed" is "$(sed 1,2d "$L")" "$(grep -v '^done: \|^git was asked: ' "$T/out")"
  check "  the log has the last line of the round, and no line for a checkout: a round would write those every hour" is \
    "$(grep -c " checkout \|checkouts: " "$(aclog)"):$(grep -c " done: deleted 0 items, .* Checkouts: 17 listed; " "$(aclog)")" "0:1"
  # The second line of the list says when the list was written. The list is the last part of a round, so that is
  # later than the start of the round: here the round began half an hour before it came to the checkouts.
  ac_py 'real = ac.Round.checkouts
def late(self):
    self.now -= 1800
    return real(self)
ac.Round.checkouts = late
sys.exit(ac.main(["--apply"]))' >"$T/out" 2>&1
  d=$(sed -n '2s/^# A round with --apply wrote it at \([0-9-]* [0-9:]*\)\. .*/\1/p' "$L")
  check "the second line of the list names the time at which the list was written, not the one at which the round began: here half an hour before" test \
    -n "$d" -a "$(($(date +%s) - $(date -j -f '%Y-%m-%d %H:%M:%S' "${d:-1970-01-01 00:00:00}" +%s)))" -lt 900
  # The option of a development version before 0.3.0 that looked at one checkout before git removed it is gone (no
  # release had it): the command that such a list printed ends there, before its git.
  for d in "--candidate" "--candidate $T/wt-clean" "--candidate $T/wt-clean --apply"; do
    # shellcheck disable=SC2086 # the options, as words
    ("$S/auto-cleanup" $d && echo "git would run") >"$T/out" 2>&1
    check "auto-cleanup $d: it exits 64, with one short line, and what follows it in a command does not run" test "$?" = 64 -a "$(wc -l <"$T/out" | tr -d ' ')" = 1 -a \
      "$(grep -c "^satellites auto-cleanup: --candidate is gone: a round lists the checkouts, and no look of it says that one can go" "$T/out")" = 1
  done
  check "  it looked at nothing, and removed nothing" test -d "$T/wt-clean" -a "$(snapshot)" = "$before"
  "$S/auto-cleanup" --help >"$T/out" 2>&1
  check "  the help says where that option was: in a development version before 0.3.0, and in no release" test \
    "$(grep -c "The option --candidate is gone (exit 64)\. No release had it" "$T/out")" = 1 -a "$(grep -c "^was an option of a development version before 0\.3\.0\." "$T/out")" = 1 -a \
    "$(grep -c "unreleased" "$T/out")" = 0
  # git runs no command that the settings of a repository name. A file-system monitor and a folder of hooks are
  # switched off for every call. A filter cannot be: git is not run there, and its checkouts are not listed.
  mkdir -p "$T/hooks" && printf '#!/bin/sh\n: >"%s-$(basename "$0")"\n' "$ran" >"$T/monitor" && cp "$T/monitor" "$T/hooks/post-index-change"
  chmod +x "$T/monitor" "$T/hooks/post-index-change"
  tgit "$W" config core.fsmonitor "$T/monitor" && tgit "$W" config core.hooksPath "$T/hooks"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a repository with a file-system monitor and a folder of hooks of its own: the round lists its checkouts (exit 0), and neither the monitor nor a hook ran" \
    test "$?" = 0 -a "$(grep -c "^checkout " "$T/out")" = 17 -a "$(ran)" = 0
  tgit "$W" config --unset core.fsmonitor && tgit "$W" config --unset core.hooksPath
  echo "* filter=mark" >"$W/.git/info/attributes" && tgit "$W" config filter.mark.clean "touch '$ran-filter'; cat"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a repository with a filter of its own: its checkouts are not listed (exit 0), one line says why, and the filter did not run" test "$?" = 0 -a "$(grep -c '^checkout ' "$T/out")" = 0 -a "$(ran)" = 0 -a \
    "$(grep -c "^skipped  *$W (its checkouts are not listed: its git config names a command (filter.mark.clean), and git is not run where it would run one)\$" "$T/out")" = 1
  tgit "$W" config --unset filter.mark.clean && rm "$W/.git/info/attributes"
  # A git that fails for one checkout is a doubt about that checkout: unknown, and no failed round.
  BROKEN=$T/wt-clean ac_py 'real = ac.git
def breaks(args, *a):
    return (128, "", "fatal: a test breaks this call") if "status" in args and os.environ["BROKEN"] in args else real(args, *a)
ac.git = breaks
sys.exit(ac.main([]))' >"$T/out" 2>&1
  check "when git status fails for one checkout: uncommitted is unknown, with what git said, and the round goes on (exit 0)" test "$?" = 0 -a \
    "$(grep -c "^checkout .* $T/wt-clean (.*; uncommitted: unknown (git status failed (fatal: a test breaks this call)); unpushed: no)\$" "$T/out")" = 1
  ac_py 'real = ac.git
def older(args, *a):
    return (0, "git version 2.30.1\n", "") if args == ["--version"] else real(args, *a)
ac.git = older
sys.exit(ac.main([]))' >"$T/out" 2>&1
  check "a git that is older than 2.36: no checkout is looked at, and that part failed (exit 1)" test "$?" = 1 -a "$(grep -c "^checkout " "$T/out")" = 0 -a \
    "$(grep -c "^failed  *checkouts (no checkout was looked at: that takes git 2\.36 or newer, and a round asks git version 2\.30\.1 (/usr/bin/git))\$" "$T/out")" = 1
  CLEANUP_BUDGET_SECS=1 ac_py 'real = ac.Round.checkout
def slow(self, *a):
    ac.time.sleep(1.5)
    return real(self, *a)
ac.Round.checkout = slow
sys.exit(ac.main([]))' >"$T/out" 2>&1
  check "a round whose time for the checkouts is over after the first one (CLEANUP_BUDGET_SECS=1): it starts no other look (exit 0), and one line says how many it did not look at" \
    test "$?" = 0 -a "$(grep -c "^checkout " "$T/out")" -le 1 -a "$(grep -c "^skipped  *[0-9]* more checkouts (not looked at: the time for the checkouts is over (CLEANUP_BUDGET_SECS, 1 s)\. " "$T/out")" = 1
  ln -s "$W" "$T/repo-link" && tgit "$T" init -q --bare "$T/bare.git" >/dev/null 2>&1
  AUTO_CLEANUP_WORKTREE_REPOS="$T/wt-clean, $T/no-such-repo,$T/repo-link,$T/bare.git" "$S/auto-cleanup" >"$T/out" 2>&1
  check "paths in the list that are no main checkout of a repository: no checkout is listed (exit 0), and each path has a line that says why" test "$?" = 0 -a "$(grep -c '^checkout ' "$T/out")" = 0 -a \
    "$(grep -c "^skipped  *$T/wt-clean (its checkouts are not listed: its .git is not a folder: \|^skipped  *$T/no-such-repo (its checkouts are not listed: it is not there)\|^skipped  *$T/repo-link (its checkouts are not listed: it is not a real folder, or a symlink leads to it ($W))\|^skipped  *$T/bare.git (its checkouts are not listed: it holds no .git folder, " "$T/out")" = 4
  for d in "AUTO_CLEANUP_WORKTREE_REPOS=repo" "CLEANUP_BUDGET_SECS=0"; do
    env "$d" "$S/auto-cleanup" --apply >"$T/out" 2>&1
    check "$d: the round stops (exit 64), and names the setting" test "$?" = 64 -a "$(grep -c "^satellites auto-cleanup: ${d%%=*} " "$T/out")" = 1
  done
  # The list of a round goes when no repository is listed anymore. A list that cannot be removed is never left
  # without a word: that part of the round failed.
  config "# no repository is listed anymore\n"
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "once no repository is listed, a round without --apply leaves the list of the last round alone (exit 0)" test "$?" = 0 -a -f "$L"
  chflags uchg "$L"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  rc=$?
  chflags nouchg "$L"
  check "a list that cannot be removed (it is locked: chflags uchg): the round ends with exit 1, and the list is still there" test "$rc" = 1 -a -f "$L"
  check "  a line that starts with failed says so; the log has it" test \
    "$(grep -c "^failed  *checkouts (no repository is listed anymore, and the list that an earlier round wrote could not be removed ($L: Operation not permitted): its lines are out of date)\$" "$T/out")" = 1 -a \
    "$(grep -c " failed  *checkouts (no repository is listed anymore, " "$(aclog)")" = 1
  chmod 000 "$L"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  rc=$?
  chmod 600 "$L"
  check "a list of yours that cannot be read, so that nothing shows whether a round wrote it: exit 1 too, with a line that starts with failed" test "$rc" = 1 -a -f "$L" -a \
    "$(grep -c "^failed  *checkouts (no repository is listed anymore, and the list that an earlier round wrote could not be removed ($L: Permission denied)" "$T/out")" = 1
  chmod 400 "$L"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a list without write permission is removed like any list of a round (exit 0): one line says so, and the log has it" test "$?" = 0 -a ! -e "$L" -a \
    "$(grep -c "^checkouts: no repository is listed anymore (AUTO_CLEANUP_WORKTREE_REPOS): the list that an earlier round wrote was removed ($L)\$" "$T/out")" = 1 -a \
    "$(grep -c " checkouts: no repository is listed anymore " "$(aclog)")" = 1
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  the round after that has no such line (exit 0)" test "$?" = 0 -a "$(grep -c "^checkouts: " "$T/out")" = 0
  echo "my own notes" >"$L"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "a file in the place of the list that no round wrote stays as it is (exit 0)" test "$?" = 0 -a "$(cat "$L")" = "my own notes"
  config "AUTO_CLEANUP_WORKTREE_REPOS=$W\n"
  "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "  and a round never writes its list over such a file: that part failed (exit 1), and the round still printed the list" test "$?" = 1 -a "$(cat "$L")" = "my own notes" -a \
    "$(grep -c "^failed  *checkouts (their list could not be written to $L (a file is there that no round wrote): the lines that this round printed are all of it)\$" "$T/out")" = 1 -a "$(grep -c '^checkout ' "$T/out")" = 17
  rm "$L"
  # A round deletes first, and lists the checkouts last: it starts no git before its last delete, also not before
  # the deletes of a nearly full disk, which come after everything else that it deletes.
  mkroot "$HOME/.derived" && mkbuilt "$HOME/.derived/idle" && mkbuilt "$HOME/.derived/young" 7
  HEALTH_LOW_FREE_GB=99999999 ac_py 'order = []
def spy(real, word):
    def call(*a, **k):
        order.append(word)
        return real(*a, **k)
    return call
ac.git, ac.remove_tree = spy(ac.git, "git"), spy(ac.remove_tree, "delete")
code = ac.main(["--apply"])
print("order:", *[word for n, word in enumerate(order) if n == 0 or order[n - 1] != word])
sys.exit(code)' >"$T/out" 2>&1
  check "a round with a repository listed, on a nearly full disk (exit 0): the build output of both build folders goes, of the one that was idle 7 hours too" test "$?" = 0 -a \
    ! -e "$HOME/.derived/idle/Build/Products" -a ! -e "$HOME/.derived/young/Build/Products"
  check "  every delete comes before the first git: the round lists the checkouts last" has "$T/out" "^order: delete git\$"
  # A split index (core.splitIndex) keeps a second file in the private git folder: its reason names it as what it is.
  mkdir -p "$T/admin" && : >"$T/admin/HEAD" && : >"$T/admin/index" && : >"$T/admin/sharedindex.0123456789abcdef0123456789abcdef01234567"
  check "a checkout with a split index: both answers are unknown, and the reason names the split index, not a git command at work" is \
    "$(ADMIN=$T/admin ac_py 'print(ac.satlib.at_rest(os.environ["ADMIN"])[0])')" \
    "its index is split in two files (core.splitIndex; sharedindex in its git folder), and a round reads the checkout only with a whole index"
  # A branch that the remote squash-merged, and then deleted. After a fetch with --prune no remote-tracking branch
  # holds the commits of that branch, and a checkout that moved on to a pushed commit still names them (its
  # reflog, ORIG_HEAD). Such a commit does not count once a commit on a remote-tracking branch holds the same
  # files, or makes the same change to the same files. Work that the remote never got still counts: a commit
  # that was never pushed, and a commit of a branch before its last one, whose files are in no commit there.
  # The remote is a repository in the test's own folder; "elsewhere" is a clone of it that merges as a remote does.
  merged() { # branch... -> the remote squash-merges each of these branches into its main, in this order, and deletes the branch
    local b
    tgit "$Q-elsewhere" fetch -q origin >/dev/null 2>&1 || return 1
    for b in "$@"; do
      tgit "$Q-elsewhere" merge -q --squash "origin/$b" >/dev/null 2>&1 && tgit "$Q-elsewhere" commit -q -m "$b (#1)" >/dev/null 2>&1 &&
        tgit "$Q-elsewhere" push -q origin main ":$b" >/dev/null 2>&1 || return 1
    done
  }
  was_at() { has "$T/out" "^checkout  *[0-9.]*GB $T/$1 (checkout of $Q: .*; uncommitted: no; unpushed: $2)\$"; } # checkout, its answer for unpushed (a pattern)
  tgit "$T" init -q --bare -b main "$Q.git" >/dev/null 2>&1 && tgit "$T" init -q -b main "$Q" >/dev/null 2>&1 && tgit "$Q" remote add origin "$Q.git" &&
    echo "let answer = 41" >"$Q/App.swift" && printf '[submodule "vendor/lib"]\n\tpath = vendor/lib\n\turl = ../lib.git\n\tignore = all\n' >"$Q/.gitmodules" &&
    tgit "$Q" add -A && tgit "$Q" commit -q -m "an app" >/dev/null 2>&1 && tgit "$Q" update-index --add --cacheinfo "160000,$(tgit "$Q" rev-parse HEAD),vendor/lib" &&
    tgit "$Q" commit -q -m "a submodule, which the repository tells git to ignore" >/dev/null 2>&1 && tgit "$Q" push -q origin main >/dev/null 2>&1 &&
    tgit "$T" clone -q "$Q.git" "$Q-elsewhere" >/dev/null 2>&1
  for d in one late mixed turns updated; do
    mkwt "$Q" "$T/sq-$d" && echo "let $d = 1" >"$T/sq-$d/$d.swift" && tgit "$T/sq-$d" add -A && tgit "$T/sq-$d" commit -q -m "$d" >/dev/null 2>&1
  done
  echo "let turns = 2" >"$T/sq-turns/turns.swift" && tgit "$T/sq-turns" commit -q -am "turns, once more" >/dev/null 2>&1 # a second commit, which changes the file of the first one
  for d in one late mixed turns; do tgit "$T/sq-$d" push -q origin "sq-$d" >/dev/null 2>&1; done
  echo "let mine = 1" >"$T/sq-mixed/mine.swift" && tgit "$T/sq-mixed" add -A && tgit "$T/sq-mixed" commit -q -m "never pushed" >/dev/null 2>&1 # after the push: the remote never gets it
  # The commit of sq-module is never pushed either. The remote gets its file in a commit of its own, but not the other commit of the submodule that it names.
  mkwt "$Q" "$T/sq-module" && echo "let module = 1" >"$T/sq-module/module.swift" && tgit "$T/sq-module" add module.swift &&
    tgit "$T/sq-module" update-index --cacheinfo "160000,$(tgit "$Q" rev-parse HEAD),vendor/lib" && tgit "$T/sq-module" commit -q -m "a file, and another commit of the submodule" >/dev/null 2>&1
  # The branch of sq-updated is brought up to date by a merge before the remote merges it: the squash then holds the files of that merge commit.
  merged sq-one && tgit "$T/sq-updated" fetch -q origin main >/dev/null 2>&1 && tgit "$T/sq-updated" merge -q --no-edit origin/main >/dev/null 2>&1 &&
    tgit "$T/sq-updated" push -q origin sq-updated >/dev/null 2>&1 && merged sq-updated sq-late sq-mixed sq-turns &&
    echo "let module = 1" >"$Q-elsewhere/module.swift" && tgit "$Q-elsewhere" add module.swift && tgit "$Q-elsewhere" commit -q -m "the file alone" >/dev/null 2>&1 &&
    tgit "$Q-elsewhere" push -q origin main >/dev/null 2>&1 && tgit "$Q" fetch -q --prune origin >/dev/null 2>&1
  for d in one mixed turns updated module; do tgit "$T/sq-$d" reset -q --hard origin/main; done
  tgit "$T/sq-late" checkout -q --detach origin/main >/dev/null 2>&1
  check "(the fixture: after the squash merges and the fetch with --prune, no remote-tracking branch is left of the branches, each checkout is at a pushed commit, and the commit that sq-one was at is on no remote-tracking branch)" test \
    "$(tgit "$Q" for-each-ref 'refs/remotes/origin/sq-*' | wc -l | tr -d ' ')" = 0 -a \
    "$(for d in one late mixed turns updated module; do tgit "$T/sq-$d" rev-list --count HEAD --not --remotes; done | tr -d '\n')" = 000000 -a \
    "$(tgit "$Q" rev-list --count "$(cat "$Q/.git/worktrees/sq-one/ORIG_HEAD")" --not --remotes)" = 1
  AUTO_CLEANUP_WORKTREE_REPOS=$Q "$S/auto-cleanup" >"$T/out" 2>&1
  check "a round over that repository exits 0, with a line for each of its six checkouts" test "$?" = 0 -a "$(grep -c "^checkout .* (checkout of $Q: " "$T/out")" = 6
  check "a checkout whose branch the remote squash-merged and deleted, and that moved on to a pushed commit: unpushed is no, and the answer says in which form the commit that it was at is on the remote" \
    was_at sq-one "no (1 commit that it was at is on a remote-tracking branch as another commit, with the same files or the same change to the same files)"
  check "  also when other commits came to the remote before the merge, so that the squash holds other files: it makes the same change to the same file" \
    was_at sq-late "no (1 commit that it was at is on a remote-tracking branch as another commit, with the same files or the same change to the same files)"
  check "  and for a branch that a merge brought up to date before that: the squash holds the files of the merge commit" \
    was_at sq-updated "no (2 commits that it was at are on a remote-tracking branch as other commits, with the same files or the same change to the same files)"
  check "a commit that was never pushed still counts, next to one that was merged: unpushed is yes" \
    was_at sq-mixed "yes (2 commits that it was at, on no remote-tracking branch: its reflog, ORIG_HEAD, REBASE_HEAD or FETCH_HEAD names them)"
  check "  and so do two commits that changed one file in turn: the squash holds its last content only, and no commit of the remote holds the first" \
    was_at sq-turns "yes (2 commits that it was at, on no remote-tracking branch: its reflog, ORIG_HEAD, REBASE_HEAD or FETCH_HEAD names them)"
  check "  and a commit that names another commit of a submodule, next to a file that a commit of the remote holds: no commit there names that one, though the repository tells git to leave the submodule out of its lists" \
    was_at sq-module "yes (1 commit that it was at, on no remote-tracking branch: its reflog, ORIG_HEAD, REBASE_HEAD or FETCH_HEAD names them)"
  for d in fails "prints a line that it could not read"; do
    BROKEN=$d AUTO_CLEANUP_WORKTREE_REPOS=$Q ac_py 'real = ac.git
def breaks(args, *a):
    answer = (128, "", "fatal: a test breaks this call") if os.environ["BROKEN"] == "fails" else (0, "no commit\n", "")
    return answer if "diff-tree" in args else real(args, *a)
ac.git = breaks
sys.exit(ac.main([]))' >"$T/out" 2>&1
    check "when the git that compares the changes $d (exit 0): nothing says that the commit is there in another form, so it counts" test "$?" = 0 -a \
      "$(grep -c "^checkout .* $T/sq-late (.*; unpushed: yes (1 commit that it was at, on no remote-tracking branch: .*))\$" "$T/out")" = 1
  done
  # The look for that other commit is bounded, so that it stays short in a repository that gets thousands of commits:
  # it goes through the first commits that came to the remote-tracking branches since. Here the bound is three: the
  # two commits that the repository began with, and the first squash.
  AUTO_CLEANUP_WORKTREE_REPOS=$Q ac_py 'ac.satlib.NEAR = 3
sys.exit(ac.main([]))' >"$T/out" 2>&1
  check "with a bound of three commits (exit 0): the squash that came first to the remote is found, and the one that came after it is not, so its checkout keeps unpushed: yes" test "$?" = 0 -a \
    "$(grep -c "^checkout .* $T/sq-one (.*; unpushed: no (1 commit that it was at is on a remote-tracking branch as another commit, .*))\$" "$T/out")" = 1 -a \
    "$(grep -c "^checkout .* $T/sq-late (.*; unpushed: yes (1 commit that it was at, on no remote-tracking branch: .*))\$" "$T/out")" = 1
  chmod 644 "$A/wt-unread/logs/HEAD"
  unset HEALTH_LOW_FREE_GB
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
  check "setup --dry-run says what the shared build folder will get, though it is not there yet: its file, in a place where a cleanup may delete" has "$T/out" \
    "^would  *its .satellites-root file (with it, satellites cleanup may suggest deletes in $HOME/.derived)\$"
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
  check "  it says so" has "$T/out" "FAILED  stop LaunchAgent local.satellites.memguard"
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

# What setup says when you opt in: to the automatic cleanup, and to Xcode's own caches for it. The tests hold the
# words: a change of them is a change of what a person agrees to.
AC_OWN="Satellites deletes by itself, with no Trash and no undo: the build output in build folders that it made (satellites build-folder, test-change), when nothing in such a folder changed for 72 hours (6 when the disk is nearly full), and simulators that its jobs left behind. The build output is eight folders, with all that is in them: Build/Intermediates.noindex, Build/Products, Index.noindex, ModuleCache.noindex, SDKStatCaches.noindex, SymbolCache.noindex, CompilationCache.noindex and SDKExplicitPrecompiledModules. A file that you saved in one of them goes with it. The build folder itself stays, with everything else in it. It deletes nothing else, and nothing sooner, unless you also opt in to Xcode's own caches (--xcode-caches), or, in the config file, list folders with build folders that Satellites did not make (AUTO_CLEANUP_BUILD_ROOTS) or set the free space below which build output goes after 1 to 24 idle hours (KEEP_FREE_GB). Setup says what the config file names, in a line that starts with note."
AC_XCODE="Also clear Xcode's own caches: the same eight folders in every folder of Xcode's DerivedData that holds Xcode's info.plist, also in one that you named yourself, when nothing in that folder changed for 72 hours; the four cache folders at the top of Xcode's DerivedData (ModuleCache.noindex, SDKStatCaches.noindex, SymbolCache.noindex, CompilationCache.noindex), each when nothing in it changed for 72 hours; and every shut-down simulator in Xcode's testing set that is named \"Clone <number> of ...\" and was idle 6 hours, whoever made it. A file that you saved in one of those folders goes with it."
# The automatic cleanup is a LaunchAgent that setup installs only when you opt in, and setup
# says in so many words what it then deletes. Xcode's own caches are a second opt-in. status
# shows it, --no-auto-cleanup removes it alone, and undo removes it with the rest.
test_setup_auto_cleanup() {
  new_env setup_auto_cleanup
  local M=$HOME/.config/satellites/setup-manifest A o D=$HOME/.derived X=$HOME/Library/Developer/Xcode/DerivedData before
  local own=$AC_OWN xcode=$AC_XCODE
  local lists="lists the checkouts of your agents (linked git worktrees) in the repositories of AUTO_CLEANUP_WORKTREE_REPOS, and removes none of them (experimental, an inventory)\. satellites auto-cleanup shows the list: where each one is, its size and last activity, and whether it holds uncommitted files or unpushed commits\. The repositories:"
  A=$(agent auto-cleanup)
  round() { # one round, with the arguments that the LaunchAgent gives it
    local n=0 a
    local -a cmd=()
    while a=$(/usr/bin/plutil -extract "ProgramArguments.$n" raw -o - "$A" 2>/dev/null); do cmd+=("$a"); n=$((n + 1)); done
    HEALTH_LOW_FREE_GB=0 "${cmd[@]}"
  }
  mksim "$PROT" "My iPhone"
  mksim "$OTHER" "Other iPhone"
  "$S/setup" --protect "$PROT" >"$T/out" 2>&1
  check "setup without the opt-in installs no automatic cleanup" [ ! -e "$A" ]
  check "  and says none of the opt-in words" hasnt "$T/out" "deletes by itself"
  "$S/setup" --status >"$T/status" 2>&1
  check "  status says that it is not installed, and how to opt in" has "$T/status" \
    "^agent auto-cleanup: not installed (opt in: satellites setup --auto-cleanup; it then deletes by itself, with no Trash and no undo)$"
  "$S/setup" --dry-run --auto-cleanup >"$T/out" 2>&1
  check "the dry run of the opt-in says what you opt in to, in these words: the eight folders by their names, that a file saved in one of them goes with it, that the build folder itself stays, and what else can make it delete more" has "$T/out" "^opt-in  $own$"
  check "  not the words for Xcode's caches" hasnt "$T/out" "Xcode's own caches, as"
  check "  it shows the step" has "$T/out" "^would   LaunchAgent local.satellites.auto-cleanup (deletes the build output in the build folders that Satellites made, and leftover job simulators)$"
  check "  and installs nothing" [ ! -e "$A" ]
  "$S/setup" --xcode-caches >"$T/out" 2>&1
  check "--xcode-caches without the automatic cleanup is refused (exit 64): it is a second opt-in, not the first" is "$?" 64
  "$S/setup" --auto-cleanup >"$T/out" 2>&1
  check "setup --auto-cleanup exits 0" is "$?" 0
  check "  it says the words" has "$T/out" "^opt-in  $own$"
  check "  the LaunchAgent is installed" /usr/bin/plutil -lint -s "$A"
  check "  with no placeholder left" hasnt "$A" "__"
  check "  it runs the auto-cleanup script, with --apply, without Xcode's caches" is \
    "$(for o in 0 1 2; do /usr/bin/plutil -extract "ProgramArguments.$o" raw -o - "$A"; done | tr '\n' ' ')" "$S/auto-cleanup --apply --no-xcode-caches "
  check "  and with nothing else" is "$(/usr/bin/plutil -extract ProgramArguments raw -o - "$A")" 3
  check "  with the config path" has "$A" "<string>$HOME/.config/satellites/config</string>"
  check "  every hour" is "$(/usr/bin/plutil -extract StartInterval raw -o - "$A")" 3600
  check "  it is loaded" has "$STUB_STATE/calls" "launchctl bootstrap gui/$(id -u) $A"
  check "  and in the manifest, for undo" has "$M" "$A"
  check "  its file says how to switch it off again" has "$A" "setup's option no-auto-cleanup"
  "$S/setup" --status >"$T/status" 2>&1
  check "status shows what it deletes" has "$T/status" "^agent auto-cleanup: installed, loaded, deletes the build output in the build folders that Satellites made, and leftover job simulators$"
  check "  and no line about a folder in which nothing is cleaned" hasnt "$T/status" "^auto-cleanup root:"
  STUB_PRINT_FAIL=1 "$S/setup" --status >"$T/status" 2>&1
  check "status while launchctl cannot say whether the job is loaded: it says that this is unknown, not that the job is not loaded" has "$T/status" \
    "^agent auto-cleanup: installed, unknown whether loaded (launchctl cannot say) (its mode cannot be read from launchctl); its file says: deletes the build output in the build folders that Satellites made, and leftover job simulators$"
  # A round, with the arguments that the LaunchAgent gives it.
  mkbuilt "$D/MyApp-1234"
  mkdd "$X/App-old" && old "$X"
  round >"$T/out" 2>&1
  check "a round with the LaunchAgent's arguments exits 0" is "$?" 0
  check "  it deletes the build output in the idle build folder that Satellites made" cleaned "$D/MyApp-1234"
  check "  and nothing in Xcode's DerivedData" [ -d "$X/App-old/Build/Intermediates.noindex" ]
  "$S/setup" --status >"$T/status" 2>&1
  check "status shows the last line of its log" has "$T/status" "^auto-cleanup log: 20[0-9-]* [0-9:]* done: deleted 1 item, "
  STUB_LAST_EXIT=1 "$S/setup" --status >"$T/status" 2>&1
  check "status after a round that ended with exit 1 names the file that holds the reasons: the log, in its lines that start with failed" has "$T/status" \
    "^agent auto-cleanup: installed, loaded, but its last run ended with exit 1 (see the lines that start with \"failed\" in $(aclog); if it has none, $HOME/Library/Logs/satellites/auto-cleanup.err), deletes "
  STUB_LAST_EXIT=64 "$S/setup" --status >"$T/status" 2>&1
  check "  after exit 64 (a setting that stopped the round) it names the error log" has "$T/status" \
    "^agent auto-cleanup: installed, loaded, but its last run ended with exit 64 (see $HOME/Library/Logs/satellites/auto-cleanup.err), deletes "
  "$S/setup" --dry-run --xcode-caches >"$T/out" 2>&1
  check "the dry run of the second opt-in says its own words: the folders of Xcode that it clears, by their names, and that every shut-down simulator of Xcode's testing set with the name of a clone goes, whoever made it" has "$T/out" "^opt-in  $xcode$"
  check "  and changes nothing" has "$A" "<string>--no-xcode-caches</string>"
  "$S/setup" --xcode-caches >"$T/out" 2>&1
  check "setup --xcode-caches exits 0" is "$?" 0
  check "  it says the words" has "$T/out" "^opt-in  $xcode$"
  check "  the change is printed" has "$T/out" \
    "^change  auto-cleanup: deletes the build output in the build folders that Satellites made, and leftover job simulators -> deletes the build output in the build folders that Satellites made, leftover job simulators, and Xcode's own caches$"
  check "  the LaunchAgent has the argument" is "$(/usr/bin/plutil -extract ProgramArguments.2 raw -o - "$A")" "--xcode-caches"
  "$S/setup" --status >"$T/status" 2>&1
  check "status says so" has "$T/status" "^agent auto-cleanup: installed, loaded, deletes the build output in the build folders that Satellites made, leftover job simulators, and Xcode's own caches$"
  # The preview shows what the LaunchAgent that is installed would delete: with its option, and
  # with the settings that it sees. It sees the config file, never the variables of a shell.
  mkroot "$HOME/shell-root" && mkbuilt "$HOME/shell-root/App-x"
  DERIVED_DATA_ROOT=$HOME/shell-root "$S/auto-cleanup" >"$T/out" 2>&1
  check "satellites auto-cleanup, with the automatic cleanup installed, shows what its LaunchAgent would delete: also in Xcode's DerivedData" has "$T/out" \
    "^would-delete .* $X/App-old (build output in a folder of Xcode's DerivedData, idle [0-9.]* h: Build/Intermediates.noindex)$"
  check "  its first line says so" is "$(head -1 "$T/out")" \
    "satellites auto-cleanup: what the installed LaunchAgent would delete in its next round (it runs with --xcode-caches); left out: DERIVED_DATA_ROOT of this shell, which the LaunchAgent does not see"
  check "  nothing is shown for a setting that only this shell has" hasnt "$T/out" "shell-root/App-x"
  check "  and nothing was deleted" test -d "$X/App-old/Build/Intermediates.noindex" -a -d "$HOME/shell-root/App-x/Build/Products"
  check "  its last line prints the command that deletes what it showed" is \
    "$(sed -n 's/^done: would delete .* Nothing was deleted\. This deletes it: //p' "$T/out")" "$SAT_BIN auto-cleanup --apply"
  DERIVED_DATA_ROOT=$HOME/shell-root "$S/auto-cleanup" --no-xcode-caches >"$T/out" 2>&1
  check "  with an option for Xcode's caches, the preview is the round that you ask for, with the settings of this shell" has "$T/out" \
    "^would-delete .* $HOME/shell-root/App-x (build output in a build folder that Satellites made, idle "
  o=$(sed -n 's/^done: would delete .* Nothing was deleted\. This deletes it: //p' "$T/out")
  check "    its last line prints the command for that round: with the setting that it read from this shell, and with its option" is \
    "$o" "DERIVED_DATA_ROOT=$HOME/shell-root $SAT_BIN auto-cleanup --apply --no-xcode-caches"
  (eval "$o") >"$T/out" 2>&1
  check "    that command deletes what the preview showed" cleaned "$HOME/shell-root/App-x"
  # The preview shows the job that launchd has loaded: after a reload that failed, that is not the job of the file.
  sed -i '' 's/^--xcode-caches$/--no-xcode-caches/' "$STUB_STATE/jobs/local.satellites.auto-cleanup"
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "a loaded job that runs without Xcode's caches, while its file has them (a reload that failed): the preview is that of the loaded job" hasnt "$T/out" "^would-delete .* $X/App-old "
  check "  its first line says that the two differ, and what to do" is "$(head -1 "$T/out")" \
    "satellites auto-cleanup: what the installed LaunchAgent would delete in its next round (it runs with --no-xcode-caches; its file says --xcode-caches: they differ until satellites setup loads the file)"
  sed -i '' 's/^--no-xcode-caches$/--xcode-caches/' "$STUB_STATE/jobs/local.satellites.auto-cleanup"
  STUB_NO_GUI=1 "$S/auto-cleanup" >"$T/out" 2>&1
  check "a LaunchAgent that launchctl does not show as loaded (nobody is logged in at the screen): the preview says so, and shows the round of its file" is "$(head -1 "$T/out")" \
    "satellites auto-cleanup: what the installed LaunchAgent would delete in its next round (it runs with --xcode-caches; launchctl does not show it as loaded: it runs once macOS has loaded its file)"
  STUB_PRINT_FAIL=1 "$S/auto-cleanup" >"$T/out" 2>&1
  check "a launchctl that cannot say whether the job is loaded: the preview shows the round of its file, and says that the option of the loaded job is unknown" is "$(head -1 "$T/out")" \
    "satellites auto-cleanup: what the installed LaunchAgent would delete in its next round (it runs with --xcode-caches; that is the option of its file: launchctl does not show the one of the loaded job, which is unknown)"
  mv "$STUB_STATE/jobs/local.satellites.auto-cleanup" "$T/job-aside" # loaded, and launchctl shows no arguments for it
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "  and so for a loaded job whose arguments launchctl does not show" is "$(head -1 "$T/out")" \
    "satellites auto-cleanup: what the installed LaunchAgent would delete in its next round (it runs with --xcode-caches; that is the option of its file: launchctl does not show the one of the loaded job, which is unknown)"
  mv "$T/job-aside" "$STUB_STATE/jobs/local.satellites.auto-cleanup"
  config "PROTECTED_SIMS=$PROT\nDERIVED_DATA_ROOT=$X\n"
  "$S/auto-cleanup" >"$T/out" 2>&1
  check "a shared build folder that is Xcode's own DerivedData, with the second opt-in: the preview names the idle folder of Xcode there, with its build output" has "$T/out" "^would-delete .* $X/App-old (build output in a folder of Xcode's DerivedData, idle "
  check "  and says in one line that Xcode's DerivedData is no shared build folder of Satellites" is \
    "$(grep -c "^kept  *$X (it is in Xcode's own DerivedData, which is never a shared build folder of Satellites " "$T/out")" 1
  "$S/setup" --status >"$T/status" 2>&1
  check "  status says so too" has "$T/status" "^auto-cleanup root: DERIVED_DATA_ROOT $X: it is in Xcode's own DerivedData, which is never a shared build folder of Satellites "
  "$S/setup" >"$T/out" 2>&1
  check "  and so does setup" has "$T/out" "^note    DERIVED_DATA_ROOT $X: it is in Xcode's own DerivedData, which is never a shared build folder of Satellites "
  check "  neither of the two says that nothing is cleaned there: with the second opt-in, what is in it goes as Xcode's caches" test \
    "$(grep -c "nothing in $X is cleaned\|delete nothing in $X" "$T/out" "$T/status" | awk -F: '{ n += $NF } END { print n }')" = 0
  config "PROTECTED_SIMS=$PROT\n"
  DERIVED_DATA_ROOT=$HOME/shell-root "$S/setup" --auto-cleanup >"$T/out" 2>&1
  check "setup with a DERIVED_DATA_ROOT that is only in the environment, which the LaunchAgent would not see: refused (exit 1)" is "$?" 1
  check "  it says why" has "$T/out" "FAILED .*DERIVED_DATA_ROOT is $HOME/shell-root in your environment, and $D for the LaunchAgent"
  # Preview and round are one: --apply without an option for Xcode's caches is the round of the installed LaunchAgent
  # too, with its config file and its option, as the preview showed it.
  mkdd "$X/App-prev" && old "$X/App-prev" && mkbuilt "$HOME/shell-root/App-y"
  DERIVED_DATA_ROOT=$HOME/shell-root "$S/auto-cleanup" --apply >"$T/out" 2>&1
  check "satellites auto-cleanup --apply, with the automatic cleanup installed, is the round of its LaunchAgent, as the preview showed it: it deletes in Xcode's DerivedData" \
    [ ! -e "$X/App-prev/Build/Intermediates.noindex" ]
  check "  and nothing in the shared build folder that only this shell names" [ -d "$HOME/shell-root/App-y/Build/Products" ]
  check "  its first line says so" is "$(head -1 "$T/out")" \
    "satellites auto-cleanup: the next round of the installed LaunchAgent, now (it runs with --xcode-caches); left out: DERIVED_DATA_ROOT of this shell, which the LaunchAgent does not see"
  mkdd "$X/App-old" && old "$X/App-old"
  round >"$T/out" 2>&1
  check "a round with the LaunchAgent's arguments now clears the build output of the idle folder in Xcode's DerivedData" test ! -e "$X/App-old/Build/Intermediates.noindex" -a -f "$X/App-old/info.plist"
  "$S/setup" >"$T/out" 2>&1
  check "a plain re-run (after brew upgrade) keeps both opt-ins" has "$A" "<string>--xcode-caches</string>"
  check "  and prints no change" hasnt "$T/out" "^change"
  "$S/setup" --no-xcode-caches >"$T/out" 2>&1
  check "--no-xcode-caches takes the second opt-in back, and says so" has "$T/out" "^change  auto-cleanup: .*Xcode's own caches -> deletes the build output in the build folders that Satellites made, and leftover job simulators$"
  check "  the LaunchAgent no longer has the argument" has "$A" "<string>--no-xcode-caches</string>"
  PROTECTED_SIMS=$OTHER "$S/setup" --auto-cleanup >"$T/out" 2>&1
  check "with a protection that is only in the environment, which the LaunchAgent would not see: refused (exit 1)" is "$?" 1
  check "  it says why" has "$T/out" "FAILED .*$OTHER is protected in your environment"
  for o in "--no-agents --auto-cleanup" "--no-agents --xcode-caches" "--xcode-caches --no-xcode-caches" "--apply-auto-cleanup" "--watch-auto-cleanup" \
    "--no-auto-cleanup --auto-cleanup" "--no-auto-cleanup --xcode-caches" "--no-auto-cleanup --agents auto-cleanup" "--no-agents --no-auto-cleanup"; do
    # shellcheck disable=SC2086 # the options
    "$S/setup" $o >"$T/out" 2>&1
    check "setup $o: exit 64" is "$?" 64
  done

  # The off switch: --no-auto-cleanup removes this one LaunchAgent, and nothing else.
  "$S/setup" --dry-run --no-auto-cleanup >"$T/out" 2>&1
  check "the dry run of --no-auto-cleanup names the one LaunchAgent" has "$T/out" "^would   stop LaunchAgent local.satellites.auto-cleanup "
  check "  and nothing else: it has two steps, the stop and the file" is "$(grep -c "^would " "$T/out")$(grep -c "^would   remove its file $A$" "$T/out")" 21
  check "  and removes nothing" [ -f "$A" ]
  "$S/setup" --no-auto-cleanup >"$T/out" 2>&1
  check "setup --no-auto-cleanup exits 0" is "$?" 0
  check "  it removed the LaunchAgent of the automatic cleanup" [ ! -e "$A" ]
  check "  and unloaded it" has "$STUB_STATE/calls" "launchctl bootout gui/$(id -u)/local.satellites.auto-cleanup"
  check "  its last line says that the automatic cleanup is off" is "$(tail -1 "$T/out")" \
    "The automatic cleanup is off: no job of it is loaded, and no LaunchAgent file of it is left."
  check "  no line for it is left in the manifest" hasnt "$M" "auto-cleanup"
  check "  the other LaunchAgents stay, and are loaded" test -f "$(agent memguard)" -a -f "$(agent load-logger)" -a "$(grep -c "memguard\|load-logger" "$STUB_STATE/loaded")" = 2
  check "  and so does the rest of what setup made: the file in the shared build folder, and the log" test -f "$D/.satellites-root" -a -f "$(aclog)"
  "$S/setup" >"$T/out" 2>&1
  check "  a plain setup after it does not bring the automatic cleanup back" [ ! -e "$A" ]
  "$S/setup" --no-auto-cleanup >"$T/out" 2>&1
  check "  --no-auto-cleanup once more: there is nothing to remove (exit 0)" is "$?" 0
  # A LaunchAgent file that the person removed by hand is a choice too.
  "$S/setup" --auto-cleanup >"$T/out" 2>&1
  rm "$A"
  "$S/setup" >"$T/out" 2>&1
  check "a LaunchAgent file of the automatic cleanup that you removed by hand: a plain setup does not install it again" [ ! -e "$A" ]
  check "  it says so, and what stops the job for good" has "$T/out" "^note    the automatic cleanup is not installed again: .*satellites setup --no-auto-cleanup"
  "$S/setup" --no-auto-cleanup >"$T/out" 2>&1
  check "  --no-auto-cleanup then stops the job, which still ran, and drops the line in the manifest" \
    test "$(grep -c auto-cleanup "$STUB_STATE/loaded")" = 0 -a "$(grep -c auto-cleanup "$M")" = 0
  # A watch-mode LaunchAgent of an earlier, unreleased version ran with --dry-run. It never
  # becomes one that deletes without the opt-in.
  "$S/setup" --auto-cleanup >"$T/out" 2>&1
  sed -i '' -e '/<string>--apply<\/string>/d' -e 's/--no-xcode-caches/--dry-run/' "$A"
  grep -v "$A" "$M" >"$M.new"
  printf 'agent\t%s\t%s\n' "$(shasum -a 256 "$A" | cut -d' ' -f1)" "$A" >>"$M.new" && mv "$M.new" "$M"
  "$S/setup" >"$T/out" 2>&1
  check "a watch-mode LaunchAgent of an earlier version: a plain setup does not make it one that deletes" hasnt "$A" "<string>--apply</string>"
  "$S/setup" --no-xcode-caches >"$T/out" 2>&1
  check "  --no-xcode-caches alone is refused (exit 64): nobody opted in to the deleting" is "$?" 64
  "$S/setup" --auto-cleanup >"$T/out" 2>&1
  check "  setup --auto-cleanup says the words" has "$T/out" "^opt-in  $own$"
  check "  and installs the LaunchAgent that deletes" is \
    "$(for o in 1 2; do /usr/bin/plutil -extract "ProgramArguments.$o" raw -o - "$A"; done | tr '\n' ' ')" "--apply --no-xcode-caches "

  "$S/setup" --undo >"$T/out" 2>&1
  check "the dry run of undo names the LaunchAgent" has "$T/out" "^would   stop LaunchAgent local.satellites.auto-cleanup$"
  check "  and removes nothing" [ -f "$A" ]
  "$S/setup" --undo --apply >"$T/out" 2>&1
  check "undo --apply exits 0" is "$?" 0
  check "  it removed the LaunchAgent of the automatic cleanup" [ ! -e "$A" ]
  check "  the job is no longer loaded" hasnt "$STUB_STATE/loaded" "local.satellites.auto-cleanup"
  check "  no line for it is left in the manifest" hasnt "$M" "auto-cleanup"
  check "  its log is kept" [ -f "$(aclog)" ]
  "$S/setup" >"$T/out" 2>&1
  check "after undo, a plain setup does not bring it back" [ ! -e "$A" ]
  "$S/setup" --agents auto-cleanup >"$T/out" 2>&1
  check "setup --agents auto-cleanup installs it too" has "$A" "<string>--no-xcode-caches</string>"
  check "  and says the words: there is no way in without them" has "$T/out" "^opt-in  $own$"
  # The checkouts are no opt-in: the cleanup lists them in the repositories that the config file names, and removes
  # none. Setup says so in a note each time, and status shows the list of repositories, both as the LaunchAgent
  # reads it: from the config file and not from the variables of a shell, and with "~/" as the home folder in
  # every entry of the list.
  check "  with no repository in AUTO_CLEANUP_WORKTREE_REPOS, setup has no line about checkouts" is "$(grep -c "^opt-in "  "$T/out"):$(grep -c "old checkouts" "$T/out")" "1:0"
  AUTO_CLEANUP_WORKTREE_REPOS=$T/Shell "$S/setup" --status >"$T/status" 2>&1
  check "  and status has no line about them, also in a shell that lists one" hasnt "$T/status" "^auto-cleanup checkouts:"
  "$S/setup" --no-auto-cleanup >"$T/out" 2>&1
  # shellcheck disable=SC2088 # the text "~/" itself, as a person writes it in the config file
  printf 'AUTO_CLEANUP_WORKTREE_REPOS=%s\n' "~/MyApp, ~/Other" >>"$HOME/.config/satellites/config"
  "$S/setup" --dry-run --auto-cleanup >"$T/out" 2>&1
  check "with repositories listed in the config file, the dry run of the opt-in has a note: the cleanup lists their checkouts, and removes none; each ~/ in the list is the home folder" has "$T/out" \
    "^note    the automatic cleanup $lists $HOME/MyApp,$HOME/Other\$"
  check "  that is no opt-in: the one opt-in line is the one of the cleanup itself, and it names no checkouts" is "$(grep -c "^opt-in " "$T/out"):$(grep "^opt-in " "$T/out")" "1:opt-in  $own"
  AUTO_CLEANUP_WORKTREE_REPOS=$T/Shell "$S/setup" --auto-cleanup >"$T/out" 2>&1
  check "  setup --auto-cleanup has the note too (exit 0), for the list of the config file and not for the one of this shell" \
    test "$?" = 0 -a "$(grep -c "^note    the automatic cleanup $lists $HOME/MyApp,$HOME/Other\$" "$T/out")" = 1
  "$S/setup" --status >"$T/status" 2>&1
  check "  status shows the list, and says that the cleanup removes none of the checkouts" has "$T/status" "^auto-cleanup checkouts: it $lists $HOME/MyApp,$HOME/Other\$"
  round >"$T/out" 2>&1
  "$S/setup" --status >"$T/status" 2>&1
  check "  after a round of the LaunchAgent, status names the file that this round wrote its list of checkouts to" has "$T/status" \
    "^auto-cleanup checkouts: it $lists $HOME/MyApp,$HOME/Other\. The list of its last round: $HOME/Library/Logs/satellites/auto-cleanup-checkouts.txt\$"
  check "    that list has a line for each repository of the config file: neither is there" is \
    "$(grep -c "^skipped  *$HOME/[MO][a-zA-Z]* (its checkouts are not listed: it is not there)\$" "$HOME/Library/Logs/satellites/auto-cleanup-checkouts.txt")" 2
  "$S/setup" >"$T/out" 2>&1
  check "  a plain re-run keeps the cleanup, has no opt-in line, and has the note again" test -f "$A" -a "$(grep -c "^opt-in " "$T/out")" = 0 -a \
    "$(grep -c "^note    the automatic cleanup $lists $HOME/MyApp,$HOME/Other\$" "$T/out")" = 1
  printf 'CLEANUP_BUDGET_SECS=0\n' >>"$HOME/.config/satellites/config"
  "$S/setup" --auto-cleanup >"$T/out" 2>&1
  check "a setting of the checkouts that cannot be right (a time of 0 seconds): setup refuses the LaunchAgent (exit 1), and names the setting" \
    test "$?" = 1 -a "$(grep -c "^FAILED  *LaunchAgent local.satellites.auto-cleanup: its settings are wrong (satellites auto-cleanup: CLEANUP_BUDGET_SECS must be " "$T/out")" = 1

  # A shared build folder that was there before setup, or that undo left without its file: the
  # opt-in adopts it. Until then nothing in it is cleaned, and setup says so.
  new_env setup_auto_cleanup_adopt
  M=$HOME/.config/satellites/setup-manifest A=$(agent auto-cleanup) D=$HOME/.derived
  mkdir -p "$D" && mkbuilt "$D/App-1"
  "$S/setup" >"$T/out" 2>&1
  check "a shared build folder that was there before setup: a plain setup writes no file into it" [ ! -e "$D/.satellites-root" ]
  "$S/setup" --dry-run --auto-cleanup >"$T/out" 2>&1
  check "the dry run of the opt-in says that setup would adopt the folder" has "$T/out" "^would   adopt the shared build folder $D, which was there before"
  check "  and writes nothing" [ ! -e "$D/.satellites-root" ]
  "$S/setup" --auto-cleanup >"$T/out" 2>&1
  check "setup --auto-cleanup adopts it (exit 0)" is "$?" 0
  check "  it writes its file there" has "$D/.satellites-root" "^made by satellites setup"
  check "  recorded for undo" has "$M" "^root.*$D/.satellites-root$"
  check "  and has no line about a folder in which nothing is cleaned" hasnt "$T/out" "will delete nothing in"
  round >"$T/out" 2>&1
  check "  the next round deletes the build output in the idle build folder that Satellites made there" cleaned "$D/App-1"
  mkbuilt "$D/App-2"
  "$S/setup" --undo --apply >"$T/out" 2>&1
  check "undo --apply removes that file, and keeps the folder with its build folder" test ! -e "$D/.satellites-root" -a -d "$D/App-2/Build/Products"
  "$S/setup" --auto-cleanup >"$T/out" 2>&1
  check "  setup --auto-cleanup after it adopts the folder again" has "$D/.satellites-root" "^made by satellites setup"
  round >"$T/out" 2>&1
  check "  and a round deletes in it again" cleaned "$D/App-2"

  # A folder that cannot be adopted: setup and status say in one line that nothing will be
  # cleaned there, and why.
  new_env setup_auto_cleanup_refused
  A=$(agent auto-cleanup) D=$HOME/.derived X=$HOME/Library/Developer/Xcode/DerivedData
  mkdir -p "$T/elsewhere/derived" && ln -s "$T/elsewhere/derived" "$D"
  "$S/setup" --auto-cleanup >"$T/out" 2>&1
  check "a shared build folder that is a symlink: setup --auto-cleanup still installs the LaunchAgent (exit 0)" test "$?" = 0 -a -f "$A"
  check "  it does not adopt the folder" [ ! -e "$T/elsewhere/derived/.satellites-root" ]
  check "  it says in one line that nothing will be cleaned there, and why" has "$T/out" \
    "^note    the automatic cleanup will delete nothing in $D: it is not a real folder, or a symlink leads to it ($T/elsewhere/derived)$"
  "$S/setup" --status >"$T/status" 2>&1
  check "  status says so too" has "$T/status" \
    "^auto-cleanup root: nothing in $D is cleaned: it is not a real folder, or a symlink leads to it ($T/elsewhere/derived)$"
  rm "$D" && mkdir "$D"
  "$S/setup" >"$T/out" 2>&1
  check "a shared build folder without its file, and a plain setup: it says that nothing will be cleaned there, and what adopts the folder" has "$T/out" \
    "^note    the automatic cleanup will delete nothing in $D: it has no .satellites-root file of Satellites (satellites setup --auto-cleanup adopts it)$"
  "$S/setup" --auto-cleanup >"$T/out" 2>&1
  "$S/setup" --status >"$T/status" 2>&1
  check "  once the folder is adopted, status has no such line" hasnt "$T/status" "^auto-cleanup root:"
  # The same for Xcode's own folders, once the second opt-in names them.
  mkdir -p "$T/big-disk/DerivedData" "$HOME/Library/Developer/Xcode" && ln -s "$T/big-disk/DerivedData" "$X"
  "$S/setup" --xcode-caches >"$T/out" 2>&1
  check "Xcode's DerivedData is a symlink, and the second opt-in: setup says that nothing will be deleted there" has "$T/out" \
    "^note    the automatic cleanup will delete nothing in $X: it is not a real folder, or a symlink leads to it ($T/big-disk/DerivedData)$"
  "$S/setup" --status >"$T/status" 2>&1
  check "  and so does status" has "$T/status" "^auto-cleanup root: nothing in $X is cleaned: it is not a real folder, or a symlink leads to it ($T/big-disk/DerivedData)$"
  # Also when that symlink is the shared build folder too: Xcode's DerivedData is none, and nothing in it is cleaned.
  cp "$HOME/.config/satellites/config" "$T/config-kept" && printf 'DERIVED_DATA_ROOT=%s\n' "$X" >>"$HOME/.config/satellites/config"
  "$S/setup" --status >"$T/status" 2>&1
  check "  with that symlink as the shared build folder too, status says that Xcode's DerivedData is no shared build folder" has "$T/status" \
    "^auto-cleanup root: DERIVED_DATA_ROOT $X: it is in Xcode's own DerivedData, which is never a shared build folder of Satellites "
  check "    and, in a line of its own, that nothing in it is cleaned: a symlink leads to it" has "$T/status" \
    "^auto-cleanup root: nothing in $X is cleaned: it is not a real folder, or a symlink leads to it ($T/big-disk/DerivedData)$"
  "$S/setup" >"$T/out" 2>&1
  check "    setup has that line too" has "$T/out" \
    "^note    the automatic cleanup will delete nothing in $X: it is not a real folder, or a symlink leads to it ($T/big-disk/DerivedData)$"
  cp "$T/config-kept" "$HOME/.config/satellites/config"
  # status answers for the job that launchd has loaded, and for the config file that this job reads.
  "$S/setup" --no-xcode-caches >"$T/out" 2>&1
  sed -i '' 's/^--no-xcode-caches$/--xcode-caches/' "$STUB_STATE/jobs/local.satellites.auto-cleanup" # as after a reload that failed: the loaded job still clears Xcode's caches
  "$S/setup" --status >"$T/status" 2>&1
  check "  a loaded job that still clears Xcode's caches, while its file no longer says so: status names Xcode's DerivedData all the same" has "$T/status" \
    "^auto-cleanup root: nothing in $X is cleaned: it is not a real folder, or a symlink leads to it"
  "$S/setup" --xcode-caches >"$T/out" 2>&1
  mkdir -p "$T/shell-derived" && ln -s "$T/shell-derived" "$T/shell-link" && printf 'DERIVED_DATA_ROOT=%s\n' "$T/shell-link" >"$T/other-config"
  SATELLITES_CONFIG=$T/other-config "$S/setup" --status >"$T/status" 2>&1
  check "status in a shell with another config file: it names the folders of the config file that the LaunchAgent reads" has "$T/status" "^auto-cleanup root: nothing in $X is cleaned"
  check "  not the shared build folder of that other config file, in which the LaunchAgent does not look" hasnt "$T/status" "nothing in $T/shell-link is cleaned"
  mkdir -p "$T/sims-moved" "$HOME/Library/Developer/CoreSimulator" && ln -s "$T/sims-moved" "$HOME/Library/Developer/CoreSimulator/Devices"
  "$S/setup" --status >"$T/status" 2>&1
  check "the folder of the simulators behind a symlink: status says that no simulator that a job left behind will be deleted there" has "$T/status" \
    "^auto-cleanup root: nothing in $HOME/Library/Developer/CoreSimulator/Devices is cleaned: it is not a real folder, or a symlink leads to it ($T/sims-moved)$"

  # Setup adopts a shared build folder only once nothing refuses the LaunchAgent: a setup that fails leaves no file of its own there.
  new_env setup_auto_cleanup_adopt_late
  D=$HOME/.derived
  mkdir -p "$T/pre" "$D"
  DERIVED_DATA_ROOT=$T/pre "$S/setup" --auto-cleanup >"$T/out" 2>&1
  check "a shared build folder that only the environment names: setup refuses the LaunchAgent (exit 1)" is "$?" 1
  check "  and does not adopt that folder" [ ! -e "$T/pre/.satellites-root" ]
  PROTECTED_SIMS=$OTHER "$S/setup" --auto-cleanup >"$T/out" 2>&1
  check "a protection that only the environment holds: refused (exit 1), and the shared build folder that was there before is not adopted" \
    test "$?" = 1 -a ! -e "$D/.satellites-root"
  "$S/setup" --auto-cleanup >"$T/out" 2>&1
  check "once nothing refuses the LaunchAgent, setup adopts the folder" has "$D/.satellites-root" "^made by satellites setup"

  # The off switch does one thing, on any home folder: it stops the job, then removes its file.
  new_env setup_auto_cleanup_off
  A=$(agent auto-cleanup) M=$HOME/.config/satellites/setup-manifest
  before=$(find "$HOME" | grep -Ev '/home/Library(/Caches(/com\.apple\.python(/.*)?)?)?$' | LC_ALL=C sort)
  "$S/setup" --no-auto-cleanup >"$T/out" 2>&1
  check "--no-auto-cleanup on a home folder where setup never ran: exit 0" is "$?" 0
  check "  it says that there is nothing to stop" has "$T/out" "^kept    the automatic cleanup is not installed$"
  check "  and makes nothing: no config, no folder, no LaunchAgent" is "$(find "$HOME" | grep -Ev '/home/Library(/Caches(/com\.apple\.python(/.*)?)?)?$' | LC_ALL=C sort)" "$before"
  check "  it loads and stops no job" hasnt "$STUB_STATE/calls" "launchctl bootstrap\|launchctl bootout"
  "$S/setup" --dry-run --no-auto-cleanup >"$T/out" 2>&1
  check "  its dry run offers no step" hasnt "$T/out" "^would "
  for o in "--build-lock" "--protect $PROT" "--time-machine" "--apply-memguard" "--agents memguard"; do
    # shellcheck disable=SC2086 # the options
    "$S/setup" --no-auto-cleanup $o >"$T/out" 2>&1
    check "setup --no-auto-cleanup $o: exit 64, as the off switch stands alone" is "$?" 64
  done
  echo local.satellites.auto-cleanup >"$STUB_STATE/loaded" # a job with this label that setup did not load
  "$S/setup" --no-auto-cleanup >"$T/out" 2>&1
  check "a job with the label of the automatic cleanup that setup did not install: it is left alone, and the step fails (exit 1)" \
    test "$?" = 1 -a "$(grep -c "launchctl bootout" "$STUB_STATE/calls")" = 0
  check "  setup prints the command that stops it" has "$T/out" "launchctl bootout gui/$(id -u)/local.satellites.auto-cleanup"
  check "  and its last line says that the automatic cleanup is not off" is "$(tail -1 "$T/out")" "The automatic cleanup is NOT off: see the line above that starts with FAILED."
  : >"$STUB_STATE/loaded"
  # Off means: no job with its label is loaded, and no file is left that macOS would load at the next login.
  mkagent # a LaunchAgent file that this setup has no record of (another config file's setup installed it)
  STUB_NO_GUI=1 "$S/setup" --no-auto-cleanup >"$T/out" 2>&1
  check "a LaunchAgent file of the automatic cleanup that this setup did not install, and nobody logged in at the screen: the off switch fails (exit 1)" is "$?" 1
  check "  it leaves the file alone" [ -f "$A" ]
  check "  it says that macOS loads that file at the next login, and what to do" has "$T/out" "^FAILED  $A is there, and setup did not install it.*macOS loads it at the next login"
  check "  and does not say that the automatic cleanup is off" is "$(tail -1 "$T/out")" "The automatic cleanup is NOT off: see the line above that starts with FAILED."
  rm "$A"
  "$S/setup" --no-auto-cleanup >"$T/out" 2>&1
  check "  without that file, and without a loaded job: the off switch says that the automatic cleanup is off (exit 0)" test "$?" = 0 -a \
    "$(tail -1 "$T/out")" = "The automatic cleanup is off: no job of it is loaded, and no LaunchAgent file of it is left."
  "$S/setup" --auto-cleanup >"$T/out" 2>&1
  echo "this line is not a setting" >>"$HOME/.config/satellites/config"
  "$S/setup" --no-auto-cleanup >"$T/out" 2>&1
  check "--no-auto-cleanup with a config file that does not load: it still stops the job and removes its file (exit 0)" \
    test "$?" = 0 -a ! -e "$A" -a "$(grep -c auto-cleanup "$STUB_STATE/loaded")" = 0
  sed -i '' '/this line is not a setting/d' "$HOME/.config/satellites/config"
  "$S/setup" --auto-cleanup >"$T/out" 2>&1
  sed -i '' 's|<integer>3600</integer>|<integer>7200</integer>|' "$A" # the interval, changed by hand
  "$S/setup" --no-auto-cleanup >"$T/out" 2>&1
  o=$?
  check "--no-auto-cleanup with a LaunchAgent file that was changed by hand: the job is stopped all the same" hasnt "$STUB_STATE/loaded" "local.satellites.auto-cleanup"
  check "  setup says so" has "$T/out" "^done    stop LaunchAgent local.satellites.auto-cleanup "
  check "  the file is no longer the one that setup wrote: it is kept, and that second step fails (exit 1)" test "$o" = 1 -a -f "$A"
  check "  the last line does not say that the automatic cleanup is off: macOS would load that file again" is "$(tail -1 "$T/out")" \
    "The automatic cleanup is NOT off: see the line above that starts with FAILED."
  check "  setup names that step" has "$T/out" "^FAILED  remove its file $A$"
  check "  and says why, and that macOS loads the file again at the next login" has "$T/out" \
    "kept $A: it changed since setup made it. Its job is stopped, but macOS loads this file again at the next login: look at it, remove it, then run this again"
  echo local.satellites.auto-cleanup >>"$STUB_STATE/loaded" # as after that next login
  "$S/setup" --undo --apply >"$T/out" 2>&1
  o=$?
  check "undo --apply with that file: the job is stopped first" hasnt "$STUB_STATE/loaded" "local.satellites.auto-cleanup"
  check "  setup says so" has "$T/out" "^done    stop LaunchAgent local.satellites.auto-cleanup$"
  check "  and fails the step that removes the file (exit 1)" test "$o" = 1 -a -f "$A" -a "$(grep -c "^FAILED  remove its file $A$" "$T/out")" = 1
  check "  the other LaunchAgents are gone as always" test ! -e "$(agent memguard)" -a ! -e "$(agent load-logger)"
  rm "$A"
  "$S/setup" --no-auto-cleanup >"$T/out" 2>&1
  check "  once the file is removed by hand, --no-auto-cleanup drops setup's record of it (exit 0)" is "$?" 0
  check "    no line for it is left in the manifest" hasnt "$M" "auto-cleanup"
  # A symlink at the place of the LaunchAgent's file whose target is not there now (a volume that is not mounted) is a
  # file that macOS loads once the target is back: the off switch does not say "off" while it is there.
  "$S/setup" --auto-cleanup >"$T/out" 2>&1
  rm "$A" && ln -s "$T/not-mounted/local.satellites.auto-cleanup.plist" "$A"
  "$S/setup" --no-auto-cleanup >"$T/out" 2>&1
  o=$?
  check "--no-auto-cleanup with a symlink to nothing at the place of the LaunchAgent's file: the job is stopped all the same" hasnt "$STUB_STATE/loaded" "local.satellites.auto-cleanup"
  check "  the symlink is not setup's: it is kept, and that step fails (exit 1)" test "$o" = 1 -a -L "$A"
  check "  setup says why" has "$T/out" "kept $A: it is a symlink, which setup never makes\. Its job is stopped, but macOS loads this file again at the next login"
  check "  the last line does not say that the automatic cleanup is off" is "$(tail -1 "$T/out")" "The automatic cleanup is NOT off: see the line above that starts with FAILED."
  check "  setup's record of it stays, for the next try" has "$M" "$A"
  "$S/setup" --undo --apply >"$T/out" 2>&1
  check "  undo --apply fails that step too (exit 1), and leaves the symlink" test "$?" = 1 -a -L "$A" -a "$(grep -c "^FAILED  remove its file $A$" "$T/out")" = 1
  rm "$A"
  "$S/setup" --no-auto-cleanup >"$T/out" 2>&1
  check "  once the symlink is removed, --no-auto-cleanup says that the automatic cleanup is off (exit 0)" test "$?" = 0 -a \
    "$(tail -1 "$T/out")" = "The automatic cleanup is off: no job of it is loaded, and no LaunchAgent file of it is left."

  # An automatic cleanup whose config file is gone: a plain setup makes a new config file, but
  # never arms the cleanup with it. Nothing says which simulators are protected anymore.
  new_env setup_auto_cleanup_config_gone
  A=$(agent auto-cleanup) o=$HOME/.config/satellites/config
  mksim "$PROT" "My iPhone"
  "$S/setup" --protect "$PROT" --auto-cleanup --xcode-caches >"$T/out" 2>&1
  mv "$o" "$T/config-aside"
  "$S/setup" --dry-run >"$T/out" 2>&1
  check "the config file is gone, and the automatic cleanup is installed: the dry run of a plain setup would stop it, and says why" has "$T/out" \
    "^would   stop LaunchAgent local.satellites.auto-cleanup (the automatic cleanup: its config file $o is gone, so nothing says which simulators are protected)$"
  check "  it changes nothing" test -f "$A" -a ! -e "$o"
  "$S/setup" --protect-existing --apply >"$T/out" 2>&1
  check "  setup --protect-existing --apply makes no new config file either (exit 64): it says to run setup first" \
    test "$?" = 64 -a ! -e "$o" -a "$(grep -c "run satellites setup first" "$T/out")" = 1
  mv "$A" "$T/agent-aside" # its file removed by hand too: launchd still has the job, and setup's manifest still names it
  "$S/setup" --protect-existing --apply >"$T/out" 2>&1
  check "  nor when the LaunchAgent's file is gone as well, while its job is still loaded (exit 64)" \
    test "$?" = 64 -a ! -e "$o" -a "$(grep -c "run satellites setup first" "$T/out")" = 1
  mv "$T/agent-aside" "$A"
  "$S/setup" >"$T/out" 2>&1
  check "a plain setup then: exit 0" is "$?" 0
  check "  it stops the automatic cleanup, and removes its LaunchAgent" test ! -e "$A" -a "$(grep -c auto-cleanup "$STUB_STATE/loaded")" = 0
  check "  before it makes the new config file: no round runs with a config that protects nothing" \
    awk '/^done    stop LaunchAgent local.satellites.auto-cleanup / { a = NR } /^done    config / { b = NR } END { exit !(a && b && a < b) }' "$T/out"
  check "  the new config file holds no protected simulator" test -f "$o" -a "$(grep -c "^PROTECTED_SIMS=$PROT" "$o")" = 0
  check "  setup says none of the opt-in words" hasnt "$T/out" "deletes by itself"
  check "  it says that the cleanup is stopped, and that only a new opt-in installs it again" has "$T/out" \
    "^note    the config file $o was gone, and with it the list of your protected simulators: protect them again (satellites setup --protect <UDID>). Setup stops the automatic cleanup for that reason: only satellites setup --auto-cleanup, with its opt-in line, installs it again$"
  check "  the other LaunchAgents are installed as before" is "$(grep -c "memguard\|load-logger" "$STUB_STATE/loaded")" 2
  "$S/setup" >"$T/out" 2>&1
  check "  a plain setup after it does not bring the cleanup back" [ ! -e "$A" ]
  "$S/setup" --protect "$PROT" --auto-cleanup --xcode-caches >"$T/out" 2>&1
  rm "$o"
  "$S/setup" --auto-cleanup >"$T/out" 2>&1
  check "setup --auto-cleanup, after the config file was gone: it says the words of the opt-in again" has "$T/out" "^opt-in  $own$"
  check "  it installs the cleanup without Xcode's own caches: that second opt-in must be given again too" has "$A" "<string>--no-xcode-caches</string>"
  check "  and says that the list of the protected simulators is gone" has "$T/out" "^note    the config file $o was gone, and with it the list of your protected simulators"
  # The manifest of setup is next to the config file. Where both are gone, the LaunchAgent is not setup's to stop
  # anymore, and a new config file would arm it again: setup makes none, and says what to do.
  rm -r "$HOME/.config/satellites"
  "$S/setup" >"$T/out" 2>&1
  check "the config folder is gone, with the manifest, and the LaunchAgent of the automatic cleanup is there: a plain setup refuses (exit 64)" is "$?" 64
  check "  it makes no new config file, and leaves the LaunchAgent as it is" test ! -e "$o" -a -f "$A" -a "$(grep -c auto-cleanup "$STUB_STATE/loaded")" = 1
  check "  it says why, and how to stop that cleanup" has "$T/out" \
    "^satellites setup: there is no config file ($o), but an automatic cleanup that reads it, and that this setup has no record of ($A)\. .*launchctl bootout gui/$(id -u)/local.satellites.auto-cleanup"
  "$S/setup" --auto-cleanup >"$T/out" 2>&1
  check "  with --auto-cleanup too (exit 64): that file is not setup's" test "$?" = 64 -a ! -e "$o"
  # Its file gone too, launchd still has the job: with a new config file it would delete again, and protect nothing.
  rm "$A"
  "$S/setup" --dry-run --no-agents >"$T/out" 2>&1
  check "the LaunchAgent's file is gone as well, and launchd still has its job: the dry run of a setup offers no new config file (exit 64)" \
    test "$?" = 64 -a "$(grep -c "^would   config" "$T/out")" = 0
  "$S/setup" >"$T/out" 2>&1
  check "  a setup makes none (exit 64), and leaves the job alone" test "$?" = 64 -a ! -e "$o" -a "$(grep -c auto-cleanup "$STUB_STATE/loaded")" = 1
  check "  it says that the job is loaded, and how to stop it" has "$T/out" \
    "^satellites setup: there is no config file ($o), but a job local.satellites.auto-cleanup that launchd has loaded.*launchctl bootout gui/$(id -u)/local.satellites.auto-cleanup"
  "$S/setup" --protect-existing --apply >"$T/out" 2>&1
  check "  setup --protect-existing --apply makes none either (exit 64)" test "$?" = 64 -a ! -e "$o"
  : >"$STUB_STATE/loaded" # what the message asks for: the job stopped
  STUB_PRINT_FAIL=1 "$S/setup" --no-agents >"$T/out" 2>&1
  check "  nor does a setup while launchctl cannot say whether such a job is loaded (exit 64)" test "$?" = 64 -a ! -e "$o"
  "$S/setup" --no-agents >"$T/out" 2>&1
  check "  once that cleanup is stopped and its file is away, setup makes the new config file (exit 0)" test "$?" = 0 -a -f "$o" -a ! -e "$A"

  # The opt-in holds for one config file: the one that the LaunchAgent names, with the simulators that it protects. A
  # setup with another config file (in the same folder, so with the same manifest) leaves the cleanup as it is, and
  # installs it for that file only with a new opt-in.
  new_env setup_auto_cleanup_other_config
  A=$(agent auto-cleanup) o=$HOME/.config/satellites/config
  mksim "$PROT" "My iPhone"
  "$S/setup" --protect "$PROT" --auto-cleanup --xcode-caches >"$T/out" 2>&1
  echo "# another config file, which protects no simulator" >"$o-b"
  before=$(cat "$A")
  mv "$o" "$T/config-aside"
  SATELLITES_CONFIG=$o-b "$S/setup" >"$T/out" 2>&1
  check "a plain setup with another config file than the one of the opt-in (that one moved away): exit 0" is "$?" 0
  check "  it does not install the automatic cleanup with that file: its LaunchAgent is as it was, and names the first file" \
    test "$(cat "$A")" = "$before" -a "$(grep -c "<string>$o</string>" "$A")" = 1
  check "  it says none of the opt-in words" hasnt "$T/out" "deletes by itself"
  check "  it says that the cleanup stays as it is, and what installs it for this file" has "$T/out" \
    "^note    the automatic cleanup stays as it is: you opted in with the config file $o, which names its protected simulators, and its LaunchAgent reads that one\. Setup does not install it for $o-b\. Opt in for this file with satellites setup --auto-cleanup; or switch the cleanup off with satellites setup --no-auto-cleanup$"
  check "  the other LaunchAgents, which delete nothing, read the new file" has "$(agent memguard)" "<string>$o-b</string>"
  SATELLITES_CONFIG=$o-b "$S/setup" --xcode-caches >"$T/out" 2>&1
  check "  --xcode-caches alone, with that file, is refused (exit 64): the first opt-in was not given for it" is "$?" 64
  SATELLITES_CONFIG=$o-b "$S/setup" --dry-run --auto-cleanup >"$T/out" 2>&1
  check "setup --auto-cleanup with that file: its dry run says the words of the opt-in again" has "$T/out" "^opt-in  $own$"
  SATELLITES_CONFIG=$o-b "$S/setup" --auto-cleanup >"$T/out" 2>&1
  check "  setup --auto-cleanup says them, and installs the cleanup for that file" test "$(grep -c "^opt-in  $own$" "$T/out")" = 1 -a "$(grep -c "<string>$o-b</string>" "$A")" = 1
  check "  without Xcode's own caches: that second opt-in must be given again too" has "$A" "<string>--no-xcode-caches</string>"
  mv "$T/config-aside" "$o"
  "$S/setup" >"$T/out" 2>&1
  check "  a plain setup with the first file does not move it back" has "$A" "<string>$o-b</string>"
  ln -s "$o-b" "$o-link"
  SATELLITES_CONFIG=$o-link "$S/setup" >"$T/out" 2>&1
  check "  the same file under another name (a symlink to it) is no other config file: setup keeps the cleanup installed, without a new opt-in" \
    test "$(grep -c "stays as it is\|^opt-in " "$T/out")" = 0 -a "$(grep -c "<string>--apply</string>" "$A")" = 1
}

# The two settings of the config file that change where and when the automatic cleanup deletes. A folder with build
# folders that Satellites did not make (AUTO_CLEANUP_BUILD_ROOTS) and the free space below which build output goes
# sooner (KEEP_FREE_GB) stand in the config file, with no option of setup: setup and status give each value first,
# then what it makes the cleanup do, for the values that the LaunchAgent reads, and name each listed folder in which
# it will delete nothing.
test_setup_cleanup_options() {
  new_env setup_cleanup_options
  local A o rc L=$HOME/agent-builds C=$HOME/.config/satellites/config
  local roots="In every folder directly in one of these that holds Xcode's info\.plist, it deletes the same eight folders of build output, by the rules of Xcode's own caches\. A file that you saved in one of those eight folders goes with it\."
  local keeps="While less is free, build output in the build folders that Satellites made, and in those of the listed folders, goes after 1 to 24 idle hours; Xcode's DerivedData keeps its 72 hours\."
  local listed="$L,$HOME/Developer,$HOME/not-made-yet"
  A=$(agent auto-cleanup)
  round() { # one round, with the arguments that the LaunchAgent gives it
    local n=0 a
    local -a cmd=()
    while a=$(/usr/bin/plutil -extract "ProgramArguments.$n" raw -o - "$A" 2>/dev/null); do cmd+=("$a"); n=$((n + 1)); done
    HEALTH_LOW_FREE_GB=0 "${cmd[@]}"
  }
  mksim "$PROT" "My iPhone"
  "$S/setup" --protect "$PROT" >"$T/out" 2>&1
  # The two settings of the config file. Setup says what each one makes the cleanup do, each time it installs or
  # keeps the cleanup, for the value that the LaunchAgent will read: the one of the config file, entry by entry.
  "$S/setup" --auto-cleanup >"$T/out" 2>&1
  check "without the two settings in the config file, setup has no note about them" is "$(grep -c "AUTO_CLEANUP_BUILD_ROOTS\|KEEP_FREE_GB" "$T/out" | tr -d ' ')" 1
  check "  (the one line that names them is the opt-in line, which says that the config file can name more)" is "$(grep -c "^opt-in .*AUTO_CLEANUP_BUILD_ROOTS.*KEEP_FREE_GB" "$T/out")" 1
  "$S/setup" --status >"$T/status" 2>&1
  check "  and status has no line about them" is "$(grep -c "^auto-cleanup build roots:\|^auto-cleanup keep-free:" "$T/status")" 0
  xdd "$L/fix-login" && old "$L" && mkdir -p "$HOME/Developer"
  # shellcheck disable=SC2088 # the text "~/" itself, as a person writes it in the config file
  printf 'HEALTH_LOW_FREE_GB=10\nKEEP_FREE_GB=20\nAUTO_CLEANUP_BUILD_ROOTS=%s\n' "~/agent-builds, ~/Developer, ~/not-made-yet" >>"$C"
  AUTO_CLEANUP_BUILD_ROOTS=$T/Shell KEEP_FREE_GB=30 "$S/setup" --dry-run >"$T/out" 2>&1
  check "with folders listed in the config file, the dry run of setup has a note: the folders, as the LaunchAgent reads them (not the ones of this shell), then what the cleanup deletes in them" has "$T/out" \
    "^note    the automatic cleanup: AUTO_CLEANUP_BUILD_ROOTS in the config file lists $listed\. $roots$"
  check "  and a note for KEEP_FREE_GB of the config file: its value, then what the cleanup does below it" has "$T/out" "^note    the automatic cleanup: KEEP_FREE_GB in the config file is 20 GB\. $keeps$"
  check "  it names the listed folder in which the cleanup will delete nothing, and why" has "$T/out" \
    "^note    the automatic cleanup will delete nothing in $HOME/Developer: it is your home folder, a folder above it, or a broad folder$"
  check "  and the one that is not there" has "$T/out" "^note    the automatic cleanup will delete nothing in $HOME/not-made-yet: it is not there$"
  check "  it has no such line for the folder in which the cleanup deletes" hasnt "$T/out" "will delete nothing in $L:"
  check "  those are no opt-in lines: no option of setup stands for the two settings" hasnt "$T/out" "^opt-in "
  "$S/setup" >"$T/out" 2>&1
  check "setup with those settings exits 0, and has the notes again" test "$?" = 0 -a "$(grep -c "^note    the automatic cleanup: AUTO_CLEANUP_BUILD_ROOTS in the config file lists $listed\. $roots\|^note    the automatic cleanup: KEEP_FREE_GB in the config file is 20 GB\. $keeps$" "$T/out")" = 2
  AUTO_CLEANUP_BUILD_ROOTS=$T/Shell KEEP_FREE_GB=30 "$S/setup" --status >"$T/status" 2>&1
  check "status shows the listed folders first, then what the cleanup deletes in them, as the loaded job reads them" has "$T/status" \
    "^auto-cleanup build roots: $listed (AUTO_CLEANUP_BUILD_ROOTS)\. $roots$"
  check "  each one in which nothing is cleaned, with the reason" test \
    "$(grep -c "^auto-cleanup root: nothing in $HOME/Developer is cleaned: it is your home folder, a folder above it, or a broad folder$" "$T/status")" = 1 -a \
    "$(grep -c "^auto-cleanup root: nothing in $HOME/not-made-yet is cleaned: it is not there$" "$T/status")" = 1
  check "  and the value of KEEP_FREE_GB first, then what the cleanup does below it" has "$T/status" "^auto-cleanup keep-free: 20 GB (KEEP_FREE_GB)\. $keeps$"
  round >"$T/out" 2>&1
  check "a round with the LaunchAgent's arguments reads both settings from the config file: it deletes the build output of the idle build folder in the listed folder" test \
    ! -e "$L/fix-login/Build/Products" -a -f "$L/fix-login/info.plist"
  check "  and has a keep-free line" has "$T/out" "^keep-free: [0-9.]* GB are free, .*KEEP_FREE_GB \(is \|(\)20 GB"
  "$S/setup" --status >"$T/status" 2>&1
  check "  status shows the last line of that round" has "$T/status" "^auto-cleanup log: 20[0-9-]* [0-9:]* done: deleted 1 item, "
  # A log that a round cannot write is no bad setting: status and the dry run of setup say what it is, and still name the two settings.
  mv "$(aclog)" "$T/log-aside" && ln -s "$T/nowhere" "$(aclog)"
  "$S/setup" --status >"$T/status" 2>&1
  check "a log that is a symlink: status says that a round with --apply deletes nothing, and why" has "$T/status" \
    "^auto-cleanup log: a round with --apply deletes nothing (satellites auto-cleanup: the log $(aclog) cannot be written (it is not a file of yours, or it is a symlink))\$"
  check "  it does not say that a round stops at the settings, and it still names the listed folders and KEEP_FREE_GB" test \
    "$(grep -c "^auto-cleanup settings:" "$T/status")" = 0 -a "$(grep -c "^auto-cleanup build roots: $listed (AUTO_CLEANUP_BUILD_ROOTS)\. $roots\|^auto-cleanup keep-free: 20 GB (KEEP_FREE_GB)\. $keeps\$" "$T/status")" = 2
  "$S/setup" --dry-run >"$T/out" 2>&1
  check "  the dry run of setup says so in a note, and has the notes of the two settings" test \
    "$(grep -c "^note    a round of the automatic cleanup with --apply deletes nothing (satellites auto-cleanup: the log $(aclog) cannot be written " "$T/out")" = 1 -a \
    "$(grep -c "^note    the automatic cleanup: AUTO_CLEANUP_BUILD_ROOTS in the config file lists $listed\. $roots\|^note    the automatic cleanup: KEEP_FREE_GB in the config file is 20 GB\. $keeps\$" "$T/out")" = 2
  "$S/setup" >"$T/out" 2>&1
  check "  setup itself refuses the LaunchAgent (exit 1), and says that it cannot write its log" test "$?" = 1 -a \
    "$(grep -c "^FAILED  *LaunchAgent local.satellites.auto-cleanup: it cannot write its log, or cannot take the lock of its rounds (satellites auto-cleanup: the log $(aclog) cannot be written " "$T/out")" = 1
  rm "$(aclog)" && mv "$T/log-aside" "$(aclog)"
  # A lock of the rounds that cannot be taken (a folder of the log that you may write in, but not read): --check finds it, so setup says it.
  chmod 300 "$HOME/Library/Logs/satellites"
  "$S/setup" >"$T/out" 2>&1
  rc=$?
  chmod 700 "$HOME/Library/Logs/satellites"
  check "a folder of the log in which a round cannot take its lock: setup refuses the LaunchAgent (exit 1), and says why" test "$rc" = 1 -a \
    "$(grep -c "^FAILED  *LaunchAgent local.satellites.auto-cleanup: it cannot write its log, or cannot take the lock of its rounds (satellites auto-cleanup: the lock of a round with --apply cannot be taken on $HOME/Library/Logs/satellites (Permission denied))\$" "$T/out")" = 1
  # A bad value in the config file: setup refuses the LaunchAgent, and names the setting.
  sed -i '' 's/^KEEP_FREE_GB=.*/KEEP_FREE_GB=5/' "$C"
  "$S/setup" >"$T/out" 2>&1
  check "a KEEP_FREE_GB that is below the LOW-DISK line: setup refuses the LaunchAgent (exit 1), and says why" test "$?" = 1 -a \
    "$(grep -c "^FAILED  *LaunchAgent local.satellites.auto-cleanup: its settings are wrong (satellites auto-cleanup: KEEP_FREE_GB must be above the LOW-DISK line of satellites health, which is 10 GB here" "$T/out")" = 1
  "$S/setup" --status >"$T/status" 2>&1
  check "  status says that a round stops at the settings and deletes nothing, and why; it has no line that says what the cleanup does below KEEP_FREE_GB, or in a listed folder" test \
    "$(grep -c "^auto-cleanup settings: a round stops at them, and deletes nothing (satellites auto-cleanup: KEEP_FREE_GB must be above the LOW-DISK line" "$T/status")" = 1 -a \
    "$(grep -c "^auto-cleanup keep-free:\|^auto-cleanup build roots:" "$T/status")" = 0
  "$S/setup" --dry-run >"$T/out" 2>&1
  check "  the dry run of setup says so too, in the place of the two notes" test \
    "$(grep -c "^note    the settings of the automatic cleanup are wrong (satellites auto-cleanup: KEEP_FREE_GB must be above the LOW-DISK line" "$T/out")" = 1 -a \
    "$(grep -c "^note    the automatic cleanup: KEEP_FREE_GB\|^note    the automatic cleanup: AUTO_CLEANUP_BUILD_ROOTS" "$T/out")" = 0
  sed -i '' -e 's/^KEEP_FREE_GB=.*/KEEP_FREE_GB=20/' -e 's/^AUTO_CLEANUP_BUILD_ROOTS=.*/AUTO_CLEANUP_BUILD_ROOTS=agent-builds/' "$C"
  "$S/setup" >"$T/out" 2>&1
  check "a listed folder that is no absolute path: setup refuses the LaunchAgent (exit 1), and names the setting" test "$?" = 1 -a \
    "$(grep -c "^FAILED  *LaunchAgent local.satellites.auto-cleanup: its settings are wrong (satellites auto-cleanup: AUTO_CLEANUP_BUILD_ROOTS entry 'agent-builds' must be an absolute path" "$T/out")" = 1
  check "  it has no note that nothing is deleted in that entry: the line above names it" hasnt "$T/out" "will delete nothing in agent-builds"

  # The pages quote the two opt-in lines as setup prints them: an agent reads them to the person word for word.
  flat() { tr '\n' ' ' <"$REPO/$1" | sed -e 's/  *> / /g' -e 's/  */ /g'; } # page -> its text on one line, without the marks of a quote
  for o in SETUP.md docs/07-storage-cleanup.md; do
    flat "$o" >"$T/page"
    check "$o holds the opt-in line of the automatic cleanup, word for word" grep -qF -- "$AC_OWN" "$T/page"
    check "  and the one of Xcode's own caches" grep -qF -- "$AC_XCODE" "$T/page"
  done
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
  for c in setup status undo health cleanup auto-cleanup hidden-space build-folder heavy-slot job-sim capped-run xcodebuild-lock test-change \
    fast-test-plan memguard simslim-guard load-logger active-work-gate; do
    check "help lists the command $c" has "$T/out" "^  $c "
  done
  check "help names every health verdict" has "$T/out" "OK, WAIT, STOP, UNKNOWN or LOW-DISK"
  check "hidden-space stands under 'Look at the Mac', and the help says that it only reads" is \
    "$(sed -n '/^Look at the Mac:$/,/^$/p' "$T/out" | grep -c '^  hidden-space .* it only reads$')" 1
  check "help says nothing about how the wrapper is built" hasnt "$T/out" "no logic of its own"
  "$REPO/bin/satellites" capped-run --time 5 -- sh -c 'command -v satellites' >"$T/out" 2>&1
  check "a command inside finds satellites in a clone that is not in PATH" is "$(cat "$T/out")" "$REPO/bin/satellites"
  BUILD_LOCK=0 XCODEBUILD_REAL=$STUBS/xcodebuild-real "$REPO/bin/satellites" xcodebuild-lock -version >"$T/out" 2>&1
  check "the dispatcher runs xcodebuild-lock" has "$STUB_STATE/calls" "xcodebuild-real -version"
  "$REPO/bin/satellites" hidden-space >"$T/out" 2>&1
  check "the dispatcher runs hidden-space (exit 0)" is "$?" 0
  check "  which prints its report" has "$T/out" "^satellites hidden-space: done; nothing was changed"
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
  for c in setup status undo health cleanup auto-cleanup build-folder active-work-gate capped-run dev-cleanup fast-test-plan health-check \
    heavy-slot hidden-space job-sim load-logger memguard simslim-guard test-change xcodebuild-lock; do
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
  check "  none of them ran simctl, xcodebuild, launchctl or tmutil, or a tool that hidden-space reads" [ ! -s "$STUB_STATE/calls" ]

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
    "auto-cleanup --bogus" "auto-cleanup --apply --dry-run" "build-folder extra" "hidden-space --bogus" "hidden-space extra" \
    "hidden-space --json --health" "hidden-space --health" "hidden-space --apply"; do
    # shellcheck disable=SC2086 # the command and its arguments
    "$REPO/bin/satellites" $c >"$T/out" 2>&1
    check "usage error: 'satellites $c' exits 64" is "$?" 64
  done
  check "none of them ran a tool" hasnt "$STUB_STATE/calls" "simctl create\|simctl delete\|launchctl\|tmutil\|symbolscache\|lsof\|^df \|^ps "
  "$REPO/bin/satellites" undo --bogus >"$T/out" 2>&1
  check "an error of undo names undo" has "$T/out" "^satellites undo: unknown option --bogus"
  "$REPO/bin/satellites" status --bogus >"$T/out" 2>&1
  check "an error of status names status" has "$T/out" "^satellites status: "
  "$REPO/bin/satellites" cleanup --apply >"$T/out" 2>&1
  check "an error of cleanup names cleanup" has "$T/out" "^satellites cleanup: the report has no --apply"
  "$REPO/bin/satellites" health --bogus >"$T/out" 2>&1
  check "an error of health names health" has "$T/out" "^satellites health: unknown option --bogus"
  "$REPO/bin/satellites" hidden-space --bogus >"$T/out" 2>&1
  check "an error of hidden-space names hidden-space" has "$T/out" "^satellites hidden-space: unknown option --bogus"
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

# ---------------------------------------------------------------- hidden-space

# The frame of the report: first the disk that holds the home folder, as df counts it; then the three readings, the
# largest first, each with its size and its share of that disk; then the places that the report did not look at; and
# a last line that names the largest reading. There is no warning level: the numbers are what the report gives.
test_hidden_space_frame() {
  new_env hidden_space_frame
  local me gb=1073741824 pair text
  me=$(id -u)
  hs_usual
  hs_status 10.00 GB | hs_tool status
  readings "vm.swapusage=total = 40960.00M  used = 1024.00M  free = 39936.00M  (encrypted)"
  { hs_proc 4242 xctest "$me" && hs_file 12 $((20 * gb)) 9001 0 /private/var/tmp/MyApp-tests/big.data; } | hs_tool lsof
  hs_ps " 4242 $me S    04-00:00:00 /usr/bin/xctest" | hs_tool ps
  hs
  check "the report exits 0" is "$?" 0
  check "  nothing is on stderr" [ ! -s "$T/err" ]
  check "its first line says that it only reads" is "$(sed -n 1p "$T/out")" "satellites hidden-space: report only; it reads, and changes nothing"
  check "then comes the disk that holds the home folder: its size, the space used and the space free, as df counts them" is "$(sed -n 2p "$T/out")" \
    "== disk: 1000.0 GB in size, 700.0 GB used, 200.0 GB free, as df counts them for the volume of your home folder (/System/Volumes/Data)"
  check "  df was asked for the home folder, in units of 1024 bytes" has "$STUB_STATE/calls" "^df -kP $HOME$"
  check "  the line under it says what df counts as used" has "$T/out" "^   df counts as used what the volume of your home folder holds, in a folder or not\. "
  check "then the three readings, the largest first, and then what was not looked at" is "$(grep '^== ' "$T/out" | cut -d: -f1 | tr '\n' ';')" \
    "== disk;== swap files;== deleted files still open;== symbol cache;== not looked at;"
  check "  the swap files of 40 GB, 1 GB of them in use, with their share of the disk of 1000 GB" has "$T/out" \
    "^== swap files: 40.0 GB (4.0% of the disk), 1.0 GB of it in use$"
  check "  the deleted file of 20 GB, by its length, with the share of that length" has "$T/out" \
    "^== deleted files still open: 20.0 GB by length (2.0% of the disk), in 1 file$"
  check "  the symbol cache of 10 GB, with its share" has "$T/out" \
    "^== symbol cache: 10.0 GB (1.0% of the disk) in 640 entries, as symbolscache status reports them$"
  check "the last line names the largest reading, with its size" is "$(tail -1 "$T/out")" \
    "satellites hidden-space: done; nothing was changed. The largest reading: swap files, 40.0 GB."
  check "the report has no warning level, and the word WARNING is not in it" hasnt "$T/out" "WARNING\|warning"
  hs --json
  check "--json has the disk in bytes, and where it is mounted" is \
    "$(hs_value disk status) $(hs_value disk size_bytes) $(hs_value disk used_bytes) $(hs_value disk free_bytes) $(hs_value disk mount_point)" \
    "\"ok\" $((1000 * gb)) $((700 * gb)) $((200 * gb)) \"/System/Volumes/Data\""
  check "  the share of each reading, in percent" is \
    "$(hs_value swap_files percent_of_disk) $(hs_value deleted_open_files length_percent_of_disk) $(hs_value symbol_cache percent_of_disk)" "4.0 2.0 1.0"
  check "  and the readings in the order of the text" is "$(hs_value largest_first | tr -d ' \n')" '["swap_files","deleted_open_files","symbol_cache"]'
  check "  there is no status but ok" is "$(grep -c '"status": "ok"' "$T/out") $(grep -c '"status"' "$T/out")" "4 4"
  hs_status 100.00 GB | hs_tool status
  hs
  check "a symbol cache of 100 GB is the largest reading now: it comes first" is "$(grep '^== ' "$T/out" | cut -d: -f1 | tr '\n' ';')" \
    "== disk;== symbol cache;== swap files;== deleted files still open;== not looked at;"
  check "  and the last line names it" is "$(tail -1 "$T/out")" \
    "satellites hidden-space: done; nothing was changed. The largest reading: symbol cache, 100.0 GB."
  { hs_proc 4242 xctest "$me" && hs_file 12 $((200 * gb)) 9001 0 /private/var/tmp/MyApp-tests/big.data; } | hs_tool lsof
  hs
  check "deleted files of 200 GB are the largest reading: the last line says by length, as their line does" is "$(tail -1 "$T/out")" \
    "satellites hidden-space: done; nothing was changed. The largest reading: deleted files still open, 200.0 GB by length."
  check "  no line of the report calls a length a bound: the words at most are not in it" hasnt "$T/out" "at most"
  hs_status 512.00 MB | hs_tool status
  hs
  check "a share below a tenth of a percent is said so, and is not 0.0%" has "$T/out" \
    "^== symbol cache: 512.0 MB (less than 0.1% of the disk) in 640 entries, as symbolscache status reports them$"
  # What the report did not look at.
  check "the report ends with the places that it did not look at: six of them" is \
    "$(sed -n '/^== not looked at: space can hide in these places too, and this report reads none of them$/,/^satellites/p' "$T/out" | grep -c '^   ')" 6
  for pair in "local snapshots=tmutil listlocalsnapshots /" "the sleep image=pmset -g | grep hibernatefile" "other volumes=df -h" \
    "processes of other users=sudo lsof +L1" "folders that only root can read=sudo du -sh FOLDER"; do
    check "  ${pair%%=*}: with the command to look by hand" has "$T/out" "^   .*${pair%%=*}.*: ${pair#*=}$"
  done
  check "  space that macOS counts as purgeable: with no command, and the line says so" has "$T/out" \
    "^   space that macOS counts as purgeable: this report knows no command for it$"
  check "  the sleep image: the line says what its command prints, and does not promise that it names a file on every Mac" has "$T/out" \
    "^   the sleep image of a Mac that sleeps to its disk (the setting of pmset that names its file; nothing is printed on a Mac without it): pmset -g | grep hibernatefile$"
  hs --json
  check "  --json has the six places, each with its command, or null where there is none" is \
    "$(hs_len not_looked_at) $(hs_value not_looked_at 0 by_hand) $(hs_value not_looked_at 5 place) $(hs_value not_looked_at 5 by_hand)" \
    '6 "tmutil listlocalsnapshots /" "space that macOS counts as purgeable" null'
  # No reading holds space.
  hs_status 0.00 B 0 | hs_tool status
  : | hs_tool lsof
  readings "vm.swapusage=total = 0.00M  used = 0.00M  free = 0.00M  (encrypted)"
  hs
  check "no reading holds space: the last line says so, and names no largest one" is "$(tail -1 "$T/out")" \
    "satellites hidden-space: done; nothing was changed. No reading shows any space."
  # A disk that df cannot give: the readings keep their sizes, and have no share.
  hs_usual
  hs_df | hs_tool df fail
  hs
  check "df fails after it printed its line: the report still exits 0" is "$?" 0
  check "  the disk is unknown, with the reason" has "$T/out" "^== disk: unknown: df failed (exit 1)$"
  check "  the swap files still have their size, and no share" has "$T/out" "^== swap files: 2.0 GB, 512.5 MB of it in use$"
  check "  and so has the symbol cache" has "$T/out" "^== symbol cache: 1.3 GB in 640 entries, as symbolscache status reports them$"
  check "  no line has a share of a disk that is unknown" hasnt "$T/out" "% of the disk"
  hs --json
  check "  --json: the numbers of the disk are null" is \
    "$(hs_value disk status) $(hs_value disk size_bytes) $(hs_value disk used_bytes) $(hs_value disk free_bytes) $(hs_value disk mount_point) $(hs_value disk why_unknown)" \
    '"unknown" null null null null "df failed (exit 1)"'
  check "  the share of a reading is null, the reading is still known, and it says why the share is not" is \
    "$(hs_value swap_files status) $(hs_value swap_files size_bytes) $(hs_value swap_files percent_of_disk) $(hs_value swap_files why_unknown)" \
    '"ok" 2147483648 null "its share of the disk is unknown, as the disk is: df failed (exit 1)"'
  for text in "a head that this script does not know" "a disk without a size" "two disks" "a size that is no number" "a size of 400 digits"; do
    case $text in
      "a head that this script does not know") hs_df | sed '1s/1024-blocks/512-blocks/' ;;
      "a disk without a size") hs_df 0 0 0 ;;
      "two disks") hs_df && hs_df | tail -1 ;;
      "a size that is no number") hs_df | sed '2s/ [0-9][0-9]* / - /' ;;
      "a size of 400 digits") hs_df | sed "2s/ [0-9][0-9]* / $(printf '%0400d' 0 | tr 0 9) /" ;;
    esac | hs_tool df
    hs
    check "df prints $text: the disk is unknown, and no number of it is used" has "$T/out" \
      "^== disk: unknown: df printed something that this script does not know$"
  done
  : | hs_tool df
  hs
  check "df prints nothing: unknown" has "$T/out" "^== disk: unknown: df printed nothing$"
  # A home folder that is not on the disk of macOS: the symbol cache and the swap files are not on its disk.
  hs_df 4000 100 3900 /Volumes/Work | hs_tool df
  { hs_proc 4242 xctest "$me" && hs_file 12 $((20 * gb)) 9001 0 /private/var/tmp/MyApp-tests/big.data; } | hs_tool lsof
  SATELLITES_MACOS_FOLDER=/dev hs
  check "macOS keeps its caches on another volume than the one of the home folder: the report says so under the disk, and does not call that volume another disk" has "$T/out" \
    "^   macOS keeps its caches on another volume than your home folder, which may be another disk: the symbol cache and the swap files get no share of this one\.$"
  check "  the symbol cache and the swap files have their sizes, and no share of that disk" is \
    "$(grep '^== \(symbol cache\|swap files\): ' "$T/out" | LC_ALL=C sort | tr '\n' ';')" \
    "== swap files: 2.0 GB, 512.5 MB of it in use;== symbol cache: 1.3 GB in 640 entries, as symbolscache status reports them;"
  check "  the deleted file, which is on the volume of the home folder, has its share" has "$T/out" \
    "^== deleted files still open: 20.0 GB by length (0.5% of the disk), in 1 file$"
  SATELLITES_MACOS_FOLDER=/dev hs --json
  check "  --json says it, and why those shares are null" is "$(hs_value disk holds_macos) $(hs_value symbol_cache percent_of_disk) $(hs_value symbol_cache why_unknown)" \
    'false null "it gets no share of the disk that holds your home folder: macOS keeps it on another volume, which may be another disk"'
  hs --json
  check "  with both on one volume, --json says that too" is "$(hs_value disk holds_macos) $(hs_value symbol_cache why_unknown)" "true null"
  SATELLITES_MACOS_FOLDER=$T/no-such-folder hs
  check "the folder of macOS cannot be read: the report says that it does not know, and gives those two readings no share" has "$T/out" \
    "^   Whether macOS keeps its caches on the volume of your home folder is unknown (the folder where macOS keeps its caches ($T/no-such-folder) cannot be read (No such file or directory)): the symbol cache and the swap files get no share of this disk\.$"
  check "  no share for the symbol cache" has "$T/out" "^== symbol cache: 1.3 GB in 640 entries, as symbolscache status reports them$"
}

# The symbol cache of macOS: its size and its number of entries from `symbolscache status`, in every unit that the
# tool prints. The report asks for the status, and for nothing else.
test_hidden_space_reads_symbol_cache() {
  new_env hidden_space_reads_symbol_cache
  local pair text before
  hs_usual
  hs_df 4000 2000 1000 | hs_tool df
  before=$(find "$T/home" | LC_ALL=C sort)
  for pair in "512.00 B=512=512 bytes" "24.00 KB=24576=24.0 KB" "48.30 MB=50646221=48.3 MB" "1.30 GB=1395864371=1.3 GB" \
    "1.50 TB=1649267441664=1536.0 GB"; do
    text=${pair%%=*}
    # shellcheck disable=SC2086 # the number and its unit
    hs_status $text | hs_tool status
    hs --json
    check "a symbol cache of $text: the report exits 0" is "$?" 0
    check "  --json has its size in bytes" is "$(hs_value symbol_cache size_bytes)" "$(printf '%s' "$pair" | cut -d= -f2)"
    check "  and its number of entries" is "$(hs_value symbol_cache entries)" 640
    hs
    check "  the text says both in words" has "$T/out" "^== symbol cache: ${pair##*=} (.*% of the disk) in 640 entries, as symbolscache status reports them$"
  done
  check "  1536 GB are 38.4% of a disk of 4000 GB" has "$T/out" "^== symbol cache: 1536.0 GB (38.4% of the disk) in "
  hs_status 1.30 GB 1 | hs_tool status
  hs
  check "a cache with one entry: the line says entry" has "$T/out" "^== symbol cache: 1.3 GB (less than 0.1% of the disk) in 1 entry, as symbolscache status reports them$"
  check "the line under it says what the cache is, and that only its size is known" has "$T/out" \
    "^   macOS keeps symbol data of programs in this cache, in a folder that only root can read\. .* Its size is known here, and not what is in it\. By hand: "
  check "  by hand: it names symbolscache list and symbolscache delete, and says that the report runs neither" has "$T/out" \
    'By hand: Apple.s `symbolscache list` lists entries, and `symbolscache delete` deletes entries\..* This report runs neither\.$'
  check "  it says whose entries a normal user saw in that list, as a fact of one reading on one Mac, and gives no number of that Mac" has "$T/out" \
    'entries\. In one reading on one Mac, `symbolscache list` showed a normal user only entries of that user\. This report'
  hs --json
  check "  --json has the same words, as by_hand" has "$T/out" \
    '^ *"by_hand": "Apple.s `symbolscache list` lists entries, and `symbolscache delete` deletes entries\. In one reading on one Mac, `symbolscache list` showed a normal user only entries of that user\. This report runs neither\."$'
  hs
  # The report only reads: status is its only call of symbolscache, and it makes no file.
  check "the report asked symbolscache for its status, and for nothing else: not for its list" is \
    "$(grep '^symbolscache ' "$STUB_STATE/calls" | LC_ALL=C sort -u | tr '\n' ';')" "symbolscache status;"
  check "  it made no call that the stand-in does not know as one that only reads" hasnt "$STUB_STATE/calls" "no call that reads"
  check "  and it made no file in the home folder" is \
    "$(find "$T/home" | grep -Ev '/home/Library(/Caches(/com\.apple\.python(/.*)?)?)?$' | LC_ALL=C sort)" "$before"
  "$S/hidden-space" --help >"$T/help" 2>&1
  check "neither the report nor its --help names the compact subcommand of symbolscache" hasnt "$T/out" "compact"
  check "  (the help)" hasnt "$T/help" "compact"
}

# A reading whose tool is missing, does not start, fails, or prints something that the parser does not know is
# "unknown", with the reason, and never a number. So is a reading in which anything else goes wrong. The other
# readings are still shown, after it, and the last line counts the unknown ones.
test_hidden_space_unknown_is_no_number() {
  new_env hidden_space_unknown_is_no_number
  local key text nines me
  me=$(id -u)
  nines=$(printf '%0400d' 0 | tr 0 9)
  hs_usual
  SATELLITES_SYMBOLSCACHE=$T/no-such-tool hs
  check "symbolscache is missing: the report still exits 0" is "$?" 0
  check "  the symbol cache is unknown, with the reason" has "$T/out" "^== symbol cache: unknown: symbolscache is not on this Mac$"
  check "  the report goes on: the swap files have their numbers" has "$T/out" "^== swap files: 2.0 GB (0.2% of the disk), 512.5 MB of it in use$"
  check "  the unknown reading comes after the ones that are known" is "$(grep '^== ' "$T/out" | cut -d: -f1 | tr '\n' ';')" \
    "== disk;== swap files;== deleted files still open;== symbol cache;== not looked at;"
  check "  the line under it still says what the reading is, and what a person can do" is \
    "$(grep -A1 '^== symbol cache: ' "$T/out" | tail -1 | cut -c1-44)" "   macOS keeps symbol data of programs in th"
  check "  the last line names the largest of the readings that are known, and says that one is unknown" is "$(tail -1 "$T/out")" \
    "satellites hidden-space: done; nothing was changed. The largest of the 2 readings that are known: swap files, 2.0 GB. 1 reading is unknown."
  SATELLITES_SYMBOLSCACHE=$T/no-such-tool hs --json
  check "  --json: the status is unknown" is "$(hs_value symbol_cache status)" '"unknown"'
  check "  and every number of the reading is null" is \
    "$(hs_value symbol_cache size_bytes) $(hs_value symbol_cache percent_of_disk) $(hs_value symbol_cache entries)" "null null null"
  check "  it is the last one in the order" is "$(hs_value largest_first 2)" '"symbol_cache"'
  : >"$T/not-a-tool"
  SATELLITES_SYMBOLSCACHE=$T/not-a-tool hs
  check "symbolscache cannot be started: unknown, with the reason" has "$T/out" "^== symbol cache: unknown: symbolscache did not start (Permission denied)$"
  # shellcheck disable=SC2016 # the text of the stand-in, which expands this itself
  printf '%s\n' '#!/bin/sh' 'echo "    used entries:      12"' 'echo "    bytes total:       1.30 GB"' 'kill -KILL $$' >"$T/dies"
  chmod +x "$T/dies"
  SATELLITES_SYMBOLSCACHE=$T/dies hs
  check "symbolscache is ended by a signal after it printed a size: unknown, and the size is not used" has "$T/out" \
    "^== symbol cache: unknown: symbolscache was ended by a signal$"
  hs_status 1.30 GB | hs_tool status fail
  hs
  check "symbolscache fails after it printed a size: unknown, and the size is not used" has "$T/out" \
    "^== symbol cache: unknown: symbolscache failed (exit 1)$"
  for text in "no line with the size" "a unit that is not known" "a comma in the number" "no line with the entries" "a size of 400 digits" \
    "a number of entries of 5000 digits"; do
    case $text in
      "no line with the size") printf 'Target Status\n    used entries:      12\n' ;;
      "a unit that is not known") hs_status 1.30 XB ;;
      "a comma in the number") hs_status 1,30 GB ;;
      "no line with the entries") hs_status 1.30 GB | grep -v 'used entries' ;;
      "a size of 400 digits") hs_status "$nines.00" GB ;;
      "a number of entries of 5000 digits") hs_status 1.30 GB "$(printf '%05000d' 0 | tr 0 9)" ;;
    esac | hs_tool status
    hs
    check "the status that symbolscache prints has $text: the report exits 0" is "$?" 0
    check "  unknown, and not a traceback" is "$(grep '^== symbol cache: ' "$T/out") $(wc -c <"$T/err" | tr -d ' ')" \
      "== symbol cache: unknown: symbolscache status printed something that this script does not know 0"
  done
  : | hs_tool status
  hs
  check "symbolscache prints nothing for its status: unknown" has "$T/out" "^== symbol cache: unknown: symbolscache status printed nothing$"
  # A number that no tool prints, in the answer of each other tool: unknown, and the other readings are there.
  hs_usual
  readings "vm.swapusage=total = $nines.00M  used = 0.00M  free = 0.00M  (encrypted)"
  { hs_proc 4242 xctest "$me" && hs_file 12 "$nines" 9001 0 /private/var/tmp/MyApp-tests/big.data; } | hs_tool lsof
  hs
  check "a size of 400 digits from sysctl and from lsof: the report exits 0, without a traceback" is "$? $(wc -c <"$T/err" | tr -d ' ')" "0 0"
  check "  the swap files are unknown" has "$T/out" "^== swap files: unknown: sysctl vm.swapusage printed something that this script does not know$"
  check "  the deleted files are unknown" has "$T/out" "^== deleted files still open: unknown: lsof printed something that this script does not know$"
  check "  the symbol cache has its number" has "$T/out" "^== symbol cache: 1.3 GB (0.1% of the disk) in 640 entries"
  check "  the last line counts the two" is "$(tail -1 "$T/out")" \
    "satellites hidden-space: done; nothing was changed. The one reading that is known: symbol cache, 1.3 GB. 2 readings are unknown."
  hs_usual
  hs_ps " $nines $me S    00:10:00 /usr/bin/xctest" | hs_tool ps
  hs
  check "a process id of 400 digits from ps: the table is unknown, and with it the deleted files" has "$T/out" \
    "^== deleted files still open: unknown: ps printed something that this script does not know, so this run cannot show that it sees the other processes of this Mac$"
  # Anything else that goes wrong inside one reading: that reading is unknown, and the other ones are shown.
  hs_usual
  hs_broken() { # statement -> runs the report with this change to its code; its output in $T/out and $T/err
    python3 -B - "$S/hidden-space" "$1" >"$T/out" 2>"$T/err" <<'EOT'
import importlib.machinery, importlib.util, sys
path, change = sys.argv[1:3]
sys.argv = [path]
loader = importlib.machinery.SourceFileLoader("hidden_space", path)
mod = importlib.util.module_from_spec(importlib.util.spec_from_loader("hidden_space", loader))
loader.exec_module(mod)
exec(change, {"mod": mod})
sys.exit(mod.main([]))
EOT
  }
  hs_broken 'mod.cache_status = lambda text: int("x")'
  check "an error in the code that reads the symbol cache: the report still exits 0" is "$?" 0
  check "  that reading is unknown, and names the error" has "$T/out" \
    "^== symbol cache: unknown: an error in this report (ValueError: invalid literal for int() with base 10: 'x')$"
  check "  the other readings are shown" is "$(grep -c '^== swap files: 2.0 GB\|^== deleted files still open: none seen$' "$T/out")" 2
  check "  there is no traceback" [ ! -s "$T/err" ]
  hs_broken 'mod.deleted_open_files = lambda *a: {}["none"]'
  check "an error where the reading of the deleted files is put together: that reading is unknown" has "$T/out" \
    "^== deleted files still open: unknown: an error in this report (KeyError: 'none')$"
  check "  and the report is whole" is "$? $(grep -c '^== ' "$T/out") $(wc -c <"$T/err" | tr -d ' ')" "0 5 0"
  hs_broken 'mod.LINES["swap_files"] = lambda r: [][1]'
  check "an error where the swap files are put into words: that reading is unknown" has "$T/out" \
    "^== swap files: unknown: an error in this report (IndexError: list index out of range)$"
  check "  and the report is whole" is "$? $(grep -c '^== ' "$T/out") $(wc -c <"$T/err" | tr -d ' ')" "0 5 0"
  # Every tool at once is missing. The report is whole, and --json is valid JSON without a number.
  hs_all() { SATELLITES_SYMBOLSCACHE=$1 SATELLITES_LSOF=$1 SATELLITES_PS=$1 SATELLITES_SYSCTL=$1 SATELLITES_DF=$1 hs "${@:2}"; }
  hs_all "$T/no-such-tool"
  check "every tool is missing: the report exits 0" is "$?" 0
  check "  the disk and every reading are unknown" is "$(count "$T/out" "^== [a-z ]*: unknown: ")" 4
  check "  the last line says that all are unknown, and names no largest reading" is "$(tail -1 "$T/out")" \
    "satellites hidden-space: done; nothing was changed. All 3 readings are unknown."
  check "  no reading shows a number" hasnt "$T/out" "^== \(disk\|symbol cache\|deleted files still open\|swap files\): .*[0-9]"
  check "  what was not looked at is still listed" is "$(grep -A6 '^== not looked at: ' "$T/out" | grep -c '^   ')" 6
  hs_all "$T/no-such-tool" --json
  check "every tool is missing: --json exits 0" is "$?" 0
  check "  it is valid JSON, with the three readings" is "$(python3 -c 'import json, sys
print(" ".join(json.load(open(sys.argv[1], encoding="utf-8"))["readings"]))' "$T/out" 2>&1)" "symbol_cache deleted_open_files swap_files"
  check "  every status is unknown" is "$(grep -c '"status": "unknown"' "$T/out") $(grep -c '"status"' "$T/out")" "4 4"
  for key in "disk size_bytes" "disk used_bytes" "disk free_bytes" "disk holds_macos" "symbol_cache size_bytes" "symbol_cache percent_of_disk" \
    "symbol_cache entries" "deleted_open_files length_bytes" "deleted_open_files length_percent_of_disk" "deleted_open_files files" \
    "deleted_open_files other_volumes" "deleted_open_files in_exit" "deleted_open_files largest" "swap_files size_bytes" "swap_files percent_of_disk" \
    "swap_files used_bytes"; do
    # shellcheck disable=SC2086 # the reading and its key
    check "  $key is null" is "$(hs_value $key)" null
  done
  check "  each says why" is \
    "$(hs_value disk why_unknown) $(hs_value symbol_cache why_unknown) $(hs_value deleted_open_files why_unknown) $(hs_value swap_files why_unknown)" \
    '"df is not on this Mac" "symbolscache is not on this Mac" "lsof is not on this Mac" "sysctl is not on this Mac"'
}

# Every wait of the report has an end. A tool has its time limit to print its answer and to end, and the limit holds
# while the report reads; a tool that prints too much is ended before its time limit. The tools are asked at the
# same time. A tool that the report ended, and a signal that ends the report, leave no tool running.
test_hidden_space_bounds_its_tools() {
  new_env hidden_space_bounds_its_tools
  local pid tool rc name
  hs_usual
  export SATELLITES_SYSCTL=$STUBS/hidden-tool
  echo "total = 2048.00M  used = 512.50M  free = 1535.50M  (encrypted)" | hs_tool swap
  # The time limit is the one of the setting: a tool that answers after 9 seconds is too late for a limit of 3,
  # and one that answers after 2 seconds is in time for a limit of 30. No check here reads a clock.
  hs_status 1.30 GB | hs_tool status "slow 9"
  HIDDEN_SPACE_TOOL_SECS=3 hs_within 150
  check "symbolscache answers after 9 seconds, and its time limit is 3: the report exits 0" is "$?" 0
  check "  the symbol cache is unknown, with the reason: the answer came too late" has "$T/out" \
    "^== symbol cache: unknown: symbolscache gave no answer within 3 seconds$"
  check "  the swap files still have their numbers" has "$T/out" "^== swap files: 2.0 GB (0.2% of the disk), 512.5 MB of it in use$"
  hs_status 1.30 GB | hs_tool status "slow 2"
  HIDDEN_SPACE_TOOL_SECS=30 hs_within 150
  check "symbolscache answers after 2 seconds, and its time limit is 30: its answer is used" has "$T/out" "^== symbol cache: 1.3 GB (0.1% of the disk) in 640 entries"
  # A tool that never answers is ended at its time limit.
  : | hs_tool status hang
  HIDDEN_SPACE_TOOL_SECS=1 hs_within 150
  check "symbolscache hangs: the report still exits 0" is "$?" 0
  check "  the symbol cache is unknown, with the reason" has "$T/out" "^== symbol cache: unknown: symbolscache gave no answer within 1 second$"
  tool=$(cat "$STUB_STATE/hidden/status.pid" 2>/dev/null)
  check "  the tool that hung was started" [ -n "$tool" ]
  # A tool that the report ended is gone, or is on its way out: the stand-in would stay for 60 seconds by itself.
  check "  and the report did not leave it running" hs_ended "${tool:-$$}" 20
  # The time limit holds while the report reads: a tool that goes on printing, a little at a time, does not keep it.
  hs_status 1.30 GB | hs_tool status drip
  HIDDEN_SPACE_TOOL_SECS=2 hs_within 150
  check "symbolscache prints its answer again and again, a fifth of a second apart, for 60 seconds: the report ends before that (exit 0)" is "$?" 0
  check "  the symbol cache is unknown at the time limit, and what the tool printed until then is not used" has "$T/out" \
    "^== symbol cache: unknown: symbolscache gave no answer within 2 seconds$"
  check "  the tool is ended" hs_ended "$(cat "$STUB_STATE/hidden/status.pid" 2>/dev/null || echo $$)" 20
  # What is read of one answer has a cap: a tool that prints without a pause is ended long before its time limit.
  hs_status 1.30 GB | hs_tool status flood
  HIDDEN_SPACE_TOOL_SECS=45 hs_within 150
  check "symbolscache prints 64 MB without a pause, and then hangs: the report exits 0" is "$?" 0
  check "  the symbol cache is unknown: more than 32 MB is no answer, and the report did not wait for the time limit of 45 seconds" has "$T/out" \
    "^== symbol cache: unknown: symbolscache printed more than 32 MB$"
  check "  the tool is ended" hs_ended "$(cat "$STUB_STATE/hidden/status.pid" 2>/dev/null || echo $$)" 20
  # A tool that has printed its answer must also end.
  hs_status 1.30 GB | hs_tool status closed
  HIDDEN_SPACE_TOOL_SECS=2 hs_within 150
  check "symbolscache prints its answer, closes its output and does not end: unknown at the time limit" has "$T/out" \
    "^== symbol cache: unknown: symbolscache gave no answer within 2 seconds$"
  check "  the tool is ended" hs_ended "$(cat "$STUB_STATE/hidden/status.pid" 2>/dev/null || echo $$)" 20
  hs_status 1.30 GB | hs_tool status child
  HIDDEN_SPACE_TOOL_SECS=2 hs_within 150
  check "symbolscache ends, and leaves a child that holds its output open for 60 seconds: the report does not wait for the child (exit 0)" is "$?" 0
  check "  the answer has no end within the time limit: unknown" has "$T/out" "^== symbol cache: unknown: symbolscache gave no answer within 2 seconds$"
  tool=$(cat "$STUB_STATE/hidden/status.child" 2>/dev/null)
  [ -z "$tool" ] || kill "$tool" 2>/dev/null # the child that the stand-in left: the report ends a tool, not what a tool started
  # A tool gets no input: not the one of the report either. A tool that reads its input to the end is not kept by it.
  hs_status 1.30 GB | hs_tool status input
  mkfifo "$T/input"
  exec 9<>"$T/input" # an input that never ends: it is open for writing too, and nothing is written to it
  HIDDEN_SPACE_TOOL_SECS=3 hs <&9
  check "the report has an input that never ends, and symbolscache reads its input to the end: the report exits 0" is "$?" 0
  check "  the tool got an empty input of its own, not the one of the report: it answered, and the symbol cache has its numbers" has "$T/out" \
    "^== symbol cache: 1.3 GB (0.1% of the disk) in 640 entries"
  exec 9>&-
  # What has no answer when the report stops waiting is unknown, and stays so: an answer that comes later is not used.
  # The stand-in for the code that asks symbolscache answers only once the report has stopped waiting for its tools.
  HIDDEN_SPACE_TOOL_SECS=0.5 python3 -B - "$S/hidden-space" >"$T/out" 2>"$T/err" <<'EOT'
import importlib.machinery, importlib.util, sys, threading
path = sys.argv[1]
sys.argv = [path]
loader = importlib.machinery.SourceFileLoader("hidden_space", path)
mod = importlib.util.module_from_spec(importlib.util.spec_from_loader("hidden_space", loader))
loader.exec_module(mod)
waited, ask, the_disk = threading.Event(), mod.ask, mod.the_disk
def late(name, *options, seconds):
    if name != "symbolscache":
        return ask(name, *options, seconds=seconds)
    waited.wait(60)
    return "    used entries:      640\n    bytes total:       1.30 GB\n"
def after_the_wait(*args):  # the first thing that the report does once it has stopped waiting
    waited.set()
    for thread in threading.enumerate():
        if thread is not threading.current_thread():
            thread.join(60)  # the late answer is there now
    return the_disk(*args)
mod.ask, mod.the_disk = late, after_the_wait
sys.exit(mod.main([]))
EOT
  check "an answer that comes after the report stopped waiting for its tools: the report exits 0" is "$?" 0
  check "  the answer is not used: the symbol cache is unknown, with the reason" has "$T/out" \
    "^== symbol cache: unknown: this report did not get the answer in time$"
  # The tools are asked at the same time: five tools that each wait for the four others all get to answer.
  hs_status 1.30 GB | hs_tool status "meet 5"
  : | hs_tool lsof "meet 5"
  hs_ps | hs_tool ps "meet 5"
  hs_df | hs_tool df "meet 5"
  echo "total = 2048.00M  used = 512.50M  free = 1535.50M  (encrypted)" | hs_tool swap "meet 5"
  HIDDEN_SPACE_TOOL_SECS=20 hs_within 150
  check "five tools that each answer only once all five run: the report exits 0" is "$?" 0
  check "  every one answered, so the report asked them at the same time: nothing is unknown" hasnt "$T/out" "unknown"
  check "  and the report has their numbers" is "$(grep -c '^== disk: 1000.0 GB in size\|^== symbol cache: 1.3 GB\|^== swap files: 2.0 GB\|^== deleted files still open: none seen$' "$T/out")" 4
  check "  the five tools are the five that only read: df, lsof, ps, symbolscache status and sysctl vm.swapusage" is \
    "$(LC_ALL=C sort -u "$STUB_STATE/calls" | cut -d' ' -f1-2 | tr '\n' ';')" "df -kP;lsof -nP;ps -Aww;symbolscache status;sysctl -n;"
  # Once every tool of a report has answered, the code that asks a tool can be used again: by another command, for one.
  # And once a report is ending (a signal came, or it gave up on a tool that is late), that code starts no tool.
  hs_usual
  : >"$STUB_STATE/calls"
  python3 -B - "$S/hidden-space" >"$T/out" 2>"$T/err" <<'EOT'
import importlib.machinery, importlib.util, sys
path = sys.argv[1]
sys.argv = [path]
loader = importlib.machinery.SourceFileLoader("hidden_space", path)
mod = importlib.util.module_from_spec(importlib.util.spec_from_loader("hidden_space", loader))
loader.exec_module(mod)
code = mod.main([])
print("after the report:", code, mod.cache_status(mod.ask("symbolscache", "status", seconds=60)), file=sys.stderr)
mod.no_more_tools(15)
try:
    print("while it ends:", mod.ask("symbolscache", "status", seconds=60), file=sys.stderr)
except mod.Unknown as e:
    print("while it ends:", e, file=sys.stderr)
EOT
  check "after a report, symbolscache can be asked for its status once more, by the same code: its size and its entries" is \
    "$(sed -n 1p "$T/err")" "after the report: 0 (1395864371, 640)"
  check "while a report ends, the same code starts no tool, and says so" is "$(sed -n 2p "$T/err")" \
    "while it ends: symbolscache was not asked: the report was ending"
  check "  symbolscache was asked twice in all: by the report, and after it" is "$(count "$STUB_STATE/calls" "^symbolscache status$")" 2
  # A signal that ends the report ends its tools first.
  for name in TERM INT; do
    hs_usual
    : | hs_tool status hang
    rm -f "$STUB_STATE/hidden/status.pid"
    HIDDEN_SPACE_TOOL_SECS=300 "$S/hidden-space" >"$T/out" 2>"$T/err" &
    pid=$!
    waitfor "$STUB_STATE/hidden/status.pid"
    tool=$(cat "$STUB_STATE/hidden/status.pid" 2>/dev/null)
    check "SIG$name while symbolscache hangs: the tool was started" [ -n "$tool" ]
    kill "-$name" "$pid"
    hs_ended "$pid" || kill -KILL "$pid" 2>/dev/null
    wait "$pid"
    rc=$?
    check "  the report ends with 128 + the number of the signal" is "$rc" "$([ "$name" = TERM ] && echo 143 || echo 130)"
    # The tool would end by itself 60 seconds after its start: it must be gone long before that.
    check "  it ended the tool that still ran" hs_ended "${tool:-$$}" 20
    [ -z "$tool" ] || kill "$tool" 2>/dev/null # only where the report left it
    check "  and it printed nothing more" test ! -s "$T/out" -a ! -s "$T/err"
  done
}

# Deleted files that processes of the user still have open: the real lsof and ps, on three harmless processes that the
# test starts. They hold one deleted file of 4 MB, which is listed once; one deleted file with a hole of 64 MB in it,
# which takes no space on the disk; and one deleted file of 1 MB with 8 MB of blocks reserved past its end, which takes
# more space than its length. Each is listed by its length. A file that is not deleted is not listed.
test_hidden_space_counts_deleted_file_once() {
  new_env hidden_space_counts_deleted_file_once
  local a b c n me gb=1073741824 name=hidden-space-deleted-$$.bin kept=hidden-space-kept-$$.txt holes=hidden-space-holes-$$.bin other
  local reserved=hidden-space-reserved-$$.bin length disk
  me=$(id -u)
  hs_usual
  unset SATELLITES_LSOF SATELLITES_PS # the real lsof and ps
  dd if=/dev/zero of="$T/$name" bs=1048576 count=4 2>/dev/null
  python3 -c 'import sys; open(sys.argv[1], "wb").truncate(64 * 1048576)' "$T/$holes" # 64 MB long, and no byte of it is written
  echo "not deleted" >"$T/$kept"
  (exec 3<"$T/$name" 4<"$T/$kept" 5<"$T/$holes"; exec sleep 300) &
  a=$!
  (exec 3<"$T/$name" 4<"$T/$kept"; exec sleep 300) &
  b=$!
  check "the two processes that hold the files run, each as sleep" hs_named sleep "$a" "$b"
  rm "$T/$name" "$T/$holes"
  # The third process makes a file of 1 MB, has the filesystem reserve 8 MB of blocks past its end (F_PREALLOCATE),
  # deletes it, and writes down what fstat gives for it then: its length, and its bytes on the disk. The blocks stay
  # reserved while the process has the file open.
  python3 - "$T/$reserved" "$T/reserved-facts" <<'EOT' &
import fcntl, os, struct, sys, time
path, facts = sys.argv[1:3]
fd = os.open(path, os.O_RDWR | os.O_CREAT | os.O_EXCL, 0o600)
os.write(fd, bytes(1048576))
try:  # struct fstore: flags F_ALLOCATEALL (4), from the end of the file (F_PEOFPOSMODE, 3), offset 0, 8 MB
    fcntl.fcntl(fd, 42, struct.pack("Iiqqq", 4, 3, 0, 8 * 1048576, 0))
except OSError:
    pass  # a filesystem that reserves nothing: the test says so
os.unlink(path)
st = os.fstat(fd)
with open(facts + ".new", "w", encoding="utf-8") as f:
    f.write(f"{st.st_size} {st.st_blocks * 512}\n")
os.rename(facts + ".new", facts)
time.sleep(300)
EOT
  c=$!
  check "the third process holds its deleted file, and wrote down what fstat gives for it" waitfor "$T/reserved-facts"
  read -r length disk <"$T/reserved-facts"
  hs --json
  check "three processes hold deleted files: the report exits 0" is "$?" 0
  python3 - "$T/out" "$name" "$kept" "$holes" "$reserved" "$a" "$b" "$c" >"$T/found" 2>&1 <<'EOT'
import json, sys
r = json.load(open(sys.argv[1], encoding="utf-8"))["readings"]["deleted_open_files"]
name, kept, holes, reserved = sys.argv[2:6]
pids, third = sorted(int(p) for p in sys.argv[6:8]), int(sys.argv[8])
mine = [f for f in r["largest"] if f["path"].endswith("/" + name)]
print("status", r["status"], r["why_unknown"])
print("listed", len(mine))
print("kept", sum(1 for f in r["largest"] if f["path"].endswith("/" + kept)))
for f in mine:
    print("length", f["length_bytes"])
    print("holders", sorted(h["pid"] for h in f["holders"]) == pids)
    print("commands", sorted({h["command"] for h in f["holders"]}))
    print("ages", all(isinstance(h["age_seconds"], int) and 0 <= h["age_seconds"] < 3600 for h in f["holders"]))
    print("keys", sorted({key for h in f["holders"] for key in h}), [h["why_unknown"] for h in f["holders"]])
for f in r["largest"]:
    if f["path"].endswith("/" + holes):
        print("holes", f["length_bytes"], [h["pid"] for h in f["holders"]] == pids[:1] or [h["pid"] for h in f["holders"]] == pids[1:])
    if f["path"].endswith("/" + reserved):
        print("reserved", f["length_bytes"], [h["pid"] for h in f["holders"]] == [third])
print("total", r["length_bytes"] >= 4194304 + 67108864 + 1048576 and r["files"] >= 3
      and r["length_bytes"] >= sum(f["length_bytes"] for f in r["largest"]))
print("in exit", isinstance(r["in_exit"]["processes"], list), not {p["pid"] for p in r["in_exit"]["processes"]} & set(pids + [third]))
EOT
  check "  the reading is known: ps listed launchd, so this run sees the processes of the Mac" has "$T/found" "^status ok None$"
  check "  the deleted file is listed once, though two processes hold it" has "$T/found" "^listed 1$"
  check "  with its length" has "$T/found" "^length 4194304$"
  check "  with both processes that hold it" has "$T/found" "^holders True$"
  check "  by their name" has "$T/found" "^commands \['sleep'\]$"
  check "  with how long ago each started, from ps" has "$T/found" "^ages True$"
  check "  a holder has its pid, its name and its age, and no mark that it is in exit" has "$T/found" \
    "^keys \['age_seconds', 'command', 'pid', 'why_unknown'\] \[None, None\]$"
  check "  the deleted file with a hole of 64 MB is listed by its length, 64 MB, with the one process that holds it" has "$T/found" \
    "^holes 67108864 True$"
  if [ "${disk:-0}" -gt "${length:-0}" ]; then
    check "  the deleted file with blocks reserved past its end is 1 MB long, as fstat gives it" is "$length" 1048576
    check "    and takes 9 MB or more on the disk" [ "$disk" -ge $((9 * 1048576)) ]
    check "    it is listed by its length, 1 MB, with the process that holds it: a length is no upper bound of the space" has "$T/found" \
      "^reserved 1048576 True$"
  else
    skip "this filesystem reserved no blocks past the end of a file (F_PREALLOCATE): a deleted file that takes more space than its length was not tested"
  fi
  check "  the total holds all three, on the volume of the fake home folder, as lsof names that volume" has "$T/found" "^total True$"
  check "  the processes that ps shows in exit are a list, and no process of this test is in it" has "$T/found" "^in exit True True$"
  check "  the file that is not deleted is not listed, though the same processes hold it" has "$T/found" "^kept 0$"
  hs
  check "  the text gives the total by length" has "$T/out" "^== deleted files still open: [0-9.]* [MG]B by length (.* of the disk), in [0-9]* files$"
  check "  and the file with the hole by its length" has "$T/out" "^ *64.0 MB  .*/$holes$"
  check "  the line under the total says what a size is, and that the space on the disk can be smaller or larger" has "$T/out" \
    '^   A deleted file keeps its space until no process has it open anymore\. Each size is the length of the file, as lsof gives it: the space on the disk can be smaller (a file with holes, a clone of another file) or larger (blocks that are reserved past the end of the file)\. '
  check "  no line calls a length a bound" hasnt "$T/out" "at most"
  kill "$c" 2>/dev/null
  wait "$c" 2>/dev/null
  kill "$a" 2>/dev/null
  wait "$a" 2>/dev/null
  hs --json
  check "one of the two processes has ended: the file is still listed, with the other one" is \
    "$(python3 -c 'import json, sys
for f in json.load(open(sys.argv[1], encoding="utf-8"))["readings"]["deleted_open_files"]["largest"]:
    if f["path"].endswith("/" + sys.argv[2]):
        print([h["pid"] for h in f["holders"]])' "$T/out" "$name" 2>&1)" "[$b]"
  kill "$b" 2>/dev/null
  wait "$b" 2>/dev/null
  hs --json
  check "the last process that held it has ended: the file is not listed anymore" is \
    "$(python3 -c 'import json, sys
print(sum(1 for f in json.load(open(sys.argv[1], encoding="utf-8"))["readings"]["deleted_open_files"]["largest"]
          if f["path"].endswith("/" + sys.argv[2])))' "$T/out" "$name" 2>&1)" 0

  # The text, from a listing that the test gives: the total, the largest files, and who holds them.
  export SATELLITES_LSOF=$STUBS/hidden-tool SATELLITES_PS=$STUBS/hidden-tool
  other=$(printf '0x%x' $((HS_DEV + 1)))
  {
    hs_proc 4250 MyApp "$me"
    hs_file 5 103616086016 9001 0 /private/var/tmp/MyApp-tests/symbols.data
    hs_file 6 3145728 9004 0 /private/var/tmp/MyApp-tests/small.tmp
    hs_file 7 2048 9005 0 /private/var/tmp/MyApp-tests/tiny.tmp
    hs_file 8 2147483648 9007 0 /Volumes/Work/MyApp-tests/elsewhere.tmp REG "$other"
    hs_proc 4242 xctest "$me"
    hs_file 12 103616086016 9001 0 /private/var/tmp/MyApp-tests/symbols.data
    hs_file txt 103616086016 9001 0 /private/var/tmp/MyApp-tests/symbols.data
    hs_file 13 2097152 9002 1 /private/var/tmp/MyApp-tests/kept.log
    hs_file 14 64 9003 0 /private/var/tmp/MyApp-tests/gone-folder DIR
    hs_proc 4260 MyAppHelper "$me"
    hs_file 3 103616086016 9001 0 /private/var/tmp/MyApp-tests/symbols.data
    hs_proc 77 Other "$((me + 1))"
    hs_file 3 999999999999 9006 0 /private/var/tmp/other-user.bin
  } | hs_tool lsof
  hs_ps " 4250 $me S       02:00:00 /private/var/tmp/MyApp-tests/MyApp" \
    " 4242 $me S    04-00:00:00 /usr/bin/xctest" | hs_tool ps
  hs
  check "a deleted file of 96.5 GB that three processes hold, one of them through two descriptors: counted once, by its length" has "$T/out" \
    "^== deleted files still open: 96.5 GB by length (9.7% of the disk), in 3 files$"
  check "  the line under it says when the space returns, and what a person can do: nothing more" has "$T/out" \
    "^   A deleted file keeps its space until no process has it open anymore\. .* Only processes of your user are seen\. By hand: end the app or the run that such a process belongs to\.$"
  check "  the largest file is listed with its length and its path" has "$T/out" "^ *96.5 GB  /private/var/tmp/MyApp-tests/symbols.data$"
  check "  and with the processes that hold it, the oldest first: pid, name, when it started; the one that ps does not list says so" has "$T/out" \
    "^ *held by pid 4242 xctest (started 4.0 days ago), pid 4250 MyApp (started 2.0 hours ago), pid 4260 MyAppHelper (ps does not list this process: it started or ended while the report looked)$"
  check "  a file below 1 MB is counted, and not listed" hasnt "$T/out" "tiny.tmp"
  check "  a file with a name on the disk (link count 1), a folder, and a file of another user are not listed" hasnt "$T/out" \
    "kept.log\|gone-folder\|other-user"
  check "  a file on another volume than the home folder is not in the total: it is counted apart, in a line of its own" has "$T/out" \
    "^   not in the total: 1 file on other volumes, 2.0 GB together$"
  check "    and it is not listed" hasnt "$T/out" "elsewhere.tmp"
  check "  the rest of the files is in one line" has "$T/out" "^   and 1 smaller file: 2.0 KB together$"
  check "  ps shows no process in exit: the reading has no line for that, and ends with the files on other volumes, after 8 lines" is \
    "$(grep -c 'in exit' "$T/out") $(sed -n '/^== deleted files still open: /,/^== /p' "$T/out" | sed '$d' | wc -l | tr -d ' ') $(sed -n '/^== deleted files still open: /,/^== /p' "$T/out" | sed '$d' | tail -1 | sed 's/^ *//')" \
    "0 8 not in the total: 1 file on other volumes, 2.0 GB together"
  hs --json
  check "  --json has the total in bytes, named for what it is, a length: each file once, without the one on the other volume" is \
    "$(hs_value deleted_open_files length_bytes)" "$((103616086016 + 3145728 + 2048))"
  check "  the number of files" is "$(hs_value deleted_open_files files)" 3
  check "  the share of the disk that this length is" is "$(hs_value deleted_open_files length_percent_of_disk)" 9.65
  check "  the file on the other volume, apart" is "$(hs_value deleted_open_files other_volumes | tr -d ' \n')" '{"files":1,"length_bytes":2147483648}'
  check "  and the files of 1 MB and more, the largest first" is \
    "$(hs_value deleted_open_files largest 0 length_bytes) $(hs_value deleted_open_files largest 1 path) $(hs_len deleted_open_files largest)" \
    '103616086016 "/private/var/tmp/MyApp-tests/small.tmp" 2'
  check "  each holder once, the oldest first, each with its age, or with the reason why that is not known" is \
    "$(hs_value deleted_open_files largest 0 holders | tr -d '\n' | sed 's/  */ /g')" \
    '[{"pid": 4242, "command": "xctest", "age_seconds": 345600, "why_unknown": null}, {"pid": 4250, "command": "MyApp", "age_seconds": 7200, "why_unknown": null}, {"pid": 4260, "command": "MyAppHelper", "age_seconds": null, "why_unknown": "ps does not list this process: it started or ended while the report looked"}]'
  check "  no key of the reading claims a bound: none is named at most" hasnt "$T/out" "at_most"
  # More files than the text lists, and more holders: the rest is one line.
  {
    hs_proc 500 MyApp "$me"
    for n in 1 2 3 4 5 6 7; do hs_file "$n" "$((n * 2097152))" "$((9100 + n))" 0 "/private/var/tmp/MyApp-tests/file-$n.tmp"; done
    for n in 501 502 503 504; do
      hs_proc "$n" MyAppHelper "$me"
      hs_file 3 14680064 9107 0 /private/var/tmp/MyApp-tests/file-7.tmp
    done
  } | hs_tool lsof
  hs_ps " 500 $me S          00:01 /private/var/tmp/MyApp-tests/MyApp" " 501 $me S          01:00 /private/var/tmp/MyApp-tests/MyAppHelper" \
    " 502 $me S          00:40 /private/var/tmp/MyApp-tests/MyAppHelper" " 503 $me S          00:50 /private/var/tmp/MyApp-tests/MyAppHelper" \
    " 504 $me S          00:59 /private/var/tmp/MyApp-tests/MyAppHelper" | hs_tool ps
  hs
  check "seven deleted files: the text lists the five largest" is "$(count "$T/out" "^ *[0-9.]* MB  /private/var/tmp/MyApp-tests/file-")" 5
  check "  and the rest in one line" has "$T/out" "^   and 2 smaller files: 6.0 MB together$"
  check "  five processes hold the largest: the three that started first are named, the others counted" has "$T/out" \
    "^ *held by pid 501 MyAppHelper (started 60 seconds ago), pid 504 MyAppHelper (started 59 seconds ago), pid 503 MyAppHelper (started 50 seconds ago), 2 more processes$"
  check "  a time of one second is 1 second" has "$T/out" "^ *held by pid 500 MyApp (started 1 second ago)$"
  check "  the total, with its share of the disk of 1000 GB: less than a tenth of a percent" has "$T/out" \
    "^== deleted files still open: 56.0 MB by length (less than 0.1% of the disk), in 7 files$"
  check "  no file is on another volume: there is no line for such files" hasnt "$T/out" "not in the total"
  { hs_proc 500 xctest "$me" && hs_file txt 2147483648 9001 0 /System/Library/Caches/com.apple.coresymbolicationd/data; } | hs_tool lsof
  hs
  check "the deleted file that a process holds is the one of the symbol cache of macOS: its line says so" has "$T/out" \
    "^ *2.0 GB  /System/Library/Caches/com.apple.coresymbolicationd/data (a file of the symbol cache of macOS: the reading of the symbol cache may count the same space)$"
  hs --json
  check "  and --json marks it, so that nobody who adds up the readings counts it twice" is "$(hs_value deleted_open_files largest 0 symbol_cache_file)" true
  { hs_proc 500 MyApp "$me" && hs_file 3 1073741823 9001 0 /private/var/tmp/MyApp-tests/nearly.tmp && hs_file 4 1 9002 0 /private/var/tmp/MyApp-tests/one.tmp; } | hs_tool lsof
  hs
  check "a file one byte short of 1 GB is 1.0 GB, not 1024.0 MB" has "$T/out" "^ *1.0 GB  /private/var/tmp/MyApp-tests/nearly.tmp$"
  check "  and a rest of one byte is 1 byte" has "$T/out" "^   and 1 smaller file: 1 byte together$"
  hs --json
  check "  --json marks a file that is not of the symbol cache as such" is "$(hs_value deleted_open_files largest 0 symbol_cache_file)" false
  { hs_proc 500 MyApp "$me" && printf 'f3\ntREG\nD%s\ni9001\nk0\nn/private/var/tmp/MyApp-tests/no-size.tmp\n' "$HS_DEV"; } | hs_tool lsof
  hs
  check "a deleted file without a size in the listing: unknown, not a smaller total" has "$T/out" \
    "^== deleted files still open: unknown: lsof printed something that this script does not know$"
  { hs_proc 500 MyApp "$me" && hs_file 3 4096 9001 0 /private/var/tmp/MyApp-tests/no-volume.tmp REG disk3; } | hs_tool lsof
  hs
  check "a deleted file whose volume is no number: unknown" has "$T/out" "^== deleted files still open: unknown: lsof printed something"
  hs_file 3 4096 9001 0 /private/var/tmp/MyApp-tests/no-process.tmp | hs_tool lsof
  hs
  check "a file that belongs to no process in the listing: unknown" has "$T/out" "^== deleted files still open: unknown: lsof printed something"
  { hs_proc 500 MyApp "$me" && hs_file 3 4194304 9001 0 /private/var/tmp/MyApp-tests/a.tmp; } | hs_tool lsof fail
  hs
  check "lsof fails after it listed a file: unknown, and the file is not used" has "$T/out" "^== deleted files still open: unknown: lsof failed (exit 1)$"
}

# lsof lists no files of a process in exit, so a deleted file that only such a process holds is not in the total. The
# report cannot see such a file. It says what it can see: how many processes of the user ps shows in exit (an E in the
# state), and which, and what that means for the total. While ps shows none, the reading has no line more than before.
test_hidden_space_counts_processes_in_exit() {
  new_env hidden_space_counts_processes_in_exit
  local me n means line
  me=$(id -u)
  means="lsof lists no files of a process in exit, so a deleted file that only such a process holds is not in the total."
  hs_block() { sed -n '/^== deleted files still open: /,/^== /p' "$T/out" | sed '$d'; } # -> the lines of the reading of the deleted files
  hs_usual
  { hs_proc 4250 MyApp "$me" && hs_file 5 4194304 9001 0 /private/var/tmp/MyApp-tests/a.tmp; } | hs_tool lsof
  # ps shows no process of the user in exit: one that runs, one that has ended and waits for its parent (Z), and one of
  # another user that is in exit.
  hs_ps " 4250 $me S       02:00:00 /private/var/tmp/MyApp-tests/MyApp" " 4251 $me Z          00:10 (MyAppHelper)" \
    " 77 $((me + 1)) ?E   09-00:00:00 (xctest)" | hs_tool ps
  hs
  check "ps shows no process of the user in exit: the report exits 0" is "$?" 0
  check "  the reading of the deleted files is as short as it was: four lines, from its total to the holder of its one file" is \
    "$(hs_block | wc -l | tr -d ' ') $(hs_block | sed -n '1p;$p' | sed 's/^ *//' | tr '\n' ';')" \
    "4 == deleted files still open: 4.0 MB by length (less than 0.1% of the disk), in 1 file;held by pid 4250 MyApp (started 2.0 hours ago);"
  check "  no line of the report names a process in exit: not one that has ended (Z), and not one of another user" hasnt "$T/out" "in exit"
  hs --json
  check "  --json has an empty list of the processes in exit, and what such a process would mean for the total" is \
    "$(hs_value deleted_open_files in_exit | tr -d '\n' | sed 's/  */ /g')" "{\"processes\": [], \"means\": \"$means\"}"
  # Two processes of the user in exit, which lsof does not list.
  hs_ps " 4250 $me S       02:00:00 /private/var/tmp/MyApp-tests/MyApp" " 4302 $me ?E   08-00:00:00 (xctest)" \
    " 4301 $me ?E   09-12:00:00 (xctest)" " 77 $((me + 1)) ?E   09-00:00:00 (xctest)" | hs_tool ps
  hs
  line="   2 processes of yours are in exit (E in the state that ps gives): pid 4301 xctest (started 9.5 days ago), pid 4302 xctest (started 8.0 days ago). $means"
  check "ps shows two processes of the user in exit: the reading says how many, names them, the oldest first, and says that their deleted files are not in the total" is \
    "$(grep 'in exit' "$T/out")" "$line"
  check "  that line is the last one of the reading" is "$(hs_block | tail -1)" "$line"
  check "  the total is what lsof lists: nothing is added for what the report cannot see" has "$T/out" \
    "^== deleted files still open: 4.0 MB by length (less than 0.1% of the disk), in 1 file$"
  check "  the reading is still known, and the last line of the report counts none as unknown" is "$(tail -1 "$T/out")" \
    "satellites hidden-space: done; nothing was changed. The largest reading: swap files, 2.0 GB."
  hs --json
  check "  --json has the same fact: the two processes, the oldest first, each with its pid, its name and its age, and what they mean for the total" is \
    "$(hs_value deleted_open_files in_exit | tr -d '\n' | sed 's/  */ /g')" \
    "{\"processes\": [{\"pid\": 4301, \"command\": \"xctest\", \"age_seconds\": 820800}, {\"pid\": 4302, \"command\": \"xctest\", \"age_seconds\": 691200}], \"means\": \"$means\"}"
  check "  the status is ok, and the total is the one of the text" is "$(hs_value deleted_open_files status) $(hs_value deleted_open_files length_bytes)" '"ok" 4194304'
  # One process, and lsof lists no deleted file at all.
  : | hs_tool lsof
  hs_ps " 4301 $me ?NE  09-12:00:00 (xctest)" | hs_tool ps
  hs
  check "one process of the user in exit, and lsof lists no deleted file: none seen, and under it the line for that process" is \
    "$(hs_block | sed -n '1p;$p' | tr '\n' ';')" \
    "== deleted files still open: none seen;   1 process of yours is in exit (E in the state that ps gives): pid 4301 xctest (started 9.5 days ago). $means;"
  # Five processes: the text names the three oldest, and counts the rest; --json has them all.
  hs_ps " 501 $me ?E         01:00 (MyAppHelper)" " 502 $me ?E      03:00:00 (MyAppHelper)" " 503 $me ?E   02-00:00:00 (MyApp)" \
    " 504 $me ?E         00:01 (MyAppHelper)" " 505 $me ?E      05:00:00 /private/var/tmp/MyApp-tests/MyApp Helper" | hs_tool ps
  hs
  check "five processes of the user in exit: the three that started first are named, the others counted" has "$T/out" \
    "^   5 processes of yours are in exit (E in the state that ps gives): pid 503 MyApp (started 2.0 days ago), pid 505 MyApp Helper (started 5.0 hours ago), pid 502 MyAppHelper (started 3.0 hours ago), 2 more processes\. lsof lists no files "
  hs --json
  check "  --json has all five" is "$(hs_len deleted_open_files in_exit processes)" 5
  check "  a name is the one that ps gives: without its brackets, and without the folders of a path" is \
    "$(hs_value deleted_open_files in_exit processes 0 command) $(hs_value deleted_open_files in_exit processes 1 command)" '"MyApp" "MyApp Helper"'
  # A process that began to exit while the report looked: lsof still listed its file, and ps shows it in exit.
  { hs_proc 4242 xctest "$me" && hs_file 12 4194304 9001 0 /private/var/tmp/MyApp-tests/a.tmp; } | hs_tool lsof
  hs_ps " 4242 $me ?E   04-00:00:00 (xctest)" | hs_tool ps
  hs
  check "a process whose file lsof listed, and that ps shows in exit: it is named as the holder of that file, like any other" has "$T/out" \
    "^ *held by pid 4242 xctest (started 4.0 days ago)$"
  check "  and it is counted as a process in exit" has "$T/out" \
    "^   1 process of yours is in exit (E in the state that ps gives): pid 4242 xctest (started 4.0 days ago)\. lsof lists no files "
  # Without the table of ps, the report does not know which processes are in exit: the reading is unknown as a whole.
  hs_ps " 4301 $me ?E   09-12:00:00 (xctest)" | hs_tool ps fail
  hs --json
  check "ps fails: the reading is unknown, and so are the processes in exit (null, not an empty list)" is \
    "$(hs_value deleted_open_files status) $(hs_value deleted_open_files in_exit)" '"unknown" null'
}

# An empty answer of lsof is "none seen", and only when ps, in the same run, shows that the report sees the other
# processes of the Mac. Where it does not (inside a sandbox, ps does not start, or lists no launchd), the reading is
# unknown: lsof then lists nothing too, and "none" would be false.
test_hidden_space_none_seen() {
  new_env hidden_space_none_seen
  local me
  me=$(id -u)
  hs_usual
  hs
  check "lsof lists no deleted file, and ps lists launchd: the reading says none seen, and not none" has "$T/out" "^== deleted files still open: none seen$"
  check "  the last line counts nothing as unknown" is "$(tail -1 "$T/out")" \
    "satellites hidden-space: done; nothing was changed. The largest reading: swap files, 2.0 GB."
  hs --json
  check "  --json: known, with no file" is \
    "$(hs_value deleted_open_files status) $(hs_value deleted_open_files files) $(hs_value deleted_open_files length_bytes) $(hs_value deleted_open_files largest)" \
    '"ok" 0 0 []'
  SATELLITES_PS=$T/no-such-tool hs
  check "lsof lists no deleted file, and ps is missing: unknown, with the reason, and not none" has "$T/out" \
    "^== deleted files still open: unknown: ps is not on this Mac, so this run cannot show that it sees the other processes of this Mac$"
  check "  the last line says that a reading is unknown" has "$T/out" "^satellites hidden-space: done; .* 1 reading is unknown\.$"
  : >"$T/not-a-tool"
  SATELLITES_PS=$T/not-a-tool hs
  check "ps does not start, as inside a sandbox: unknown, with the reason" has "$T/out" \
    "^== deleted files still open: unknown: ps did not start (Permission denied), so this run cannot show that it sees the other processes of this Mac$"
  printf '%s\n' " 4242 $me S          00:01 /usr/bin/python3" " 4243 $me R          00:00 /bin/ps" | hs_tool ps
  hs
  check "ps lists the processes of the report, and no launchd: unknown, with the reason" has "$T/out" \
    "^== deleted files still open: unknown: ps lists no launchd (process 1), so this run does not see the other processes of this Mac$"
  hs --json
  check "  --json: unknown, and no number" is \
    "$(hs_value deleted_open_files status) $(hs_value deleted_open_files files) $(hs_value deleted_open_files length_bytes) $(hs_value deleted_open_files largest)" \
    '"unknown" null null null'
  hs_ps | hs_tool ps fail
  hs
  check "ps fails after it printed its table: unknown, and the table is not used" has "$T/out" \
    "^== deleted files still open: unknown: ps failed (exit 1), so this run cannot show that it sees the other processes of this Mac$"
  : | hs_tool ps
  hs
  check "ps prints nothing: unknown" has "$T/out" "^== deleted files still open: unknown: ps printed nothing, so this run cannot show"
  hs_ps " 4248 $me ?E   soon (xctest)" | hs_tool ps
  hs
  check "a line of ps that the parser does not know: the whole table is unknown, and with it the reading" has "$T/out" \
    "^== deleted files still open: unknown: ps printed something that this script does not know, so this run cannot show"
  # What lsof lists is no total either, while the run cannot show that it sees every process.
  { hs_proc 4242 xctest "$me" && hs_file 12 4194304 9001 0 /private/var/tmp/MyApp-tests/a.tmp; } | hs_tool lsof
  printf '%s\n' " 4242 $me S          00:01 /usr/bin/xctest" | hs_tool ps
  hs
  check "lsof lists a deleted file, and ps lists no launchd: unknown, and the file is no total" has "$T/out" \
    "^== deleted files still open: unknown: ps lists no launchd (process 1), so this run does not see the other processes of this Mac$"
  check "  the file is not listed" hasnt "$T/out" "a.tmp"
  hs_ps " 4242 $me S          00:01 /usr/bin/xctest" | hs_tool ps
  hs
  check "  with launchd in the table of ps, the same listing is a reading" has "$T/out" \
    "^== deleted files still open: 4.0 MB by length (less than 0.1% of the disk), in 1 file$"
}

# The swap files on the disk, from `sysctl vm.swapusage`: how large they are, and how much of them is in use.
test_hidden_space_swap_files() {
  new_env hidden_space_swap_files
  hs_usual
  readings "vm.swapusage=total = 40960.00M  used = 30720.00M  free = 10240.00M  (encrypted)"
  hs
  check "40 GB of swap files, 30 GB of them in use: the size, its share of the disk of 1000 GB, and what is in use" has "$T/out" \
    "^== swap files: 40.0 GB (4.0% of the disk), 30.0 GB of it in use$"
  check "  the line under it says what they are, where they are, and what a person can do" has "$T/out" \
    "^   macOS writes memory that does not fit in RAM to these files, .* They are on a volume of their own, which shares the space of the disk of macOS\. By hand: quit what uses much memory\. A restart of the Mac removes the swap files\.$"
  hs --json
  check "  --json has both in bytes" is "$(hs_value swap_files size_bytes) $(hs_value swap_files used_bytes)" "42949672960 32212254720"
  check "  the share is the one of the size on the disk, not of what is in use" is "$(hs_value swap_files percent_of_disk)" 4.0
  check "  and the status" is "$(hs_value swap_files status)" '"ok"'
  readings "vm.swapusage=total = 0.00M  used = 0.00M  free = 0.00M  (encrypted)"
  hs
  check "no swap file: the reading says none" has "$T/out" "^== swap files: none on the disk$"
  readings vm.swapusage=
  hs
  check "sysctl cannot read the swap: unknown" has "$T/out" "^== swap files: unknown: sysctl failed (exit 1)$"
  readings "vm.swapusage=total = 2.00G  used = 0.50G  free = 1.50G"
  hs
  check "a unit that sysctl is not known to print: unknown, not a guess" has "$T/out" \
    "^== swap files: unknown: sysctl vm.swapusage printed something that this script does not know$"
  readings "vm.swapusage=total = 5120,00M  used = 0,00M  free = 5120,00M  (encrypted)"
  hs
  check "a comma in the numbers, as sysctl prints them in some locales: unknown" has "$T/out" \
    "^== swap files: unknown: sysctl vm.swapusage printed something that this script does not know$"
}

# --json: the same report in one object, in the shape that --help gives.
test_hidden_space_json() {
  new_env hidden_space_json
  local me key
  me=$(id -u)
  hs_usual
  { hs_proc 4242 xctest "$me" && hs_file 12 4194304 9001 0 /private/var/tmp/MyApp-tests/symbols.data; } | hs_tool lsof
  hs_ps " 4242 $me ?E   07-03:00:00 (xctest)" | hs_tool ps
  hs --json
  check "--json exits 0" is "$?" 0
  check "  nothing is on stderr" [ ! -s "$T/err" ]
  python3 - "$T/out" >"$T/shape" 2>&1 <<'EOT'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
print("top:", " ".join(d), d["version"])
print("disk:", " ".join(d["disk"]))
for name, r in d["readings"].items():
    print(f"{name}:", " ".join(r))
r = d["readings"]
print("other:", " ".join(r["deleted_open_files"]["other_volumes"]))
print("largest:", " ".join(r["deleted_open_files"]["largest"][0]), "/", " ".join(r["deleted_open_files"]["largest"][0]["holders"][0]))
print("in exit:", " ".join(r["deleted_open_files"]["in_exit"]), "/", " ".join(r["deleted_open_files"]["in_exit"]["processes"][0]))
print("place:", " ".join(d["not_looked_at"][0]))
print("texts:", all(isinstance(x[k], str) and x[k] for x in r.values() for k in ("means", "by_hand")) and bool(d["disk"]["means"]))
print("statuses:", d["disk"]["status"], " ".join(x["status"] for x in r.values()))
print("numbers:", r["symbol_cache"]["size_bytes"], r["symbol_cache"]["percent_of_disk"], r["symbol_cache"]["entries"],
      r["deleted_open_files"]["length_bytes"], r["deleted_open_files"]["length_percent_of_disk"], r["deleted_open_files"]["files"],
      r["swap_files"]["size_bytes"], r["swap_files"]["percent_of_disk"], r["swap_files"]["used_bytes"])
print("order:", " ".join(d["largest_first"]))
print("whys:", d["disk"]["why_unknown"], [x["why_unknown"] for x in r.values()])
EOT
  check "one object with a version, the disk, the readings, their order and what was not looked at" has "$T/shape" \
    "^top: version disk readings largest_first not_looked_at 1$"
  check "  the disk has its keys" has "$T/shape" "^disk: status mount_point size_bytes used_bytes free_bytes holds_macos why_unknown means$"
  check "  symbol_cache has its keys" has "$T/shape" "^symbol_cache: status size_bytes percent_of_disk entries why_unknown means by_hand$"
  check "  deleted_open_files: its numbers are named for what they are, lengths, and no key claims a bound" has "$T/shape" \
    "^deleted_open_files: status length_bytes length_percent_of_disk files other_volumes in_exit largest why_unknown means by_hand$"
  check "    the files on other volumes" has "$T/shape" "^other: files length_bytes$"
  check "    a file in largest, and a process that holds it" has "$T/shape" \
    "^largest: path length_bytes symbol_cache_file holders / pid command age_seconds why_unknown$"
  check "    the processes in exit, with what they mean for the total, and one of them" has "$T/shape" \
    "^in exit: processes means / pid command age_seconds$"
  check "  swap_files" has "$T/shape" "^swap_files: status size_bytes percent_of_disk used_bytes why_unknown means by_hand$"
  check "  a place that was not looked at" has "$T/shape" "^place: place by_hand$"
  check "  every reading has the two halves of its line, in words, and the disk has its line" has "$T/shape" "^texts: True$"
  check "  the statuses: all ok, and none is a warning" has "$T/shape" "^statuses: ok ok ok ok$"
  check "  the numbers are those of the text: bytes, and percent of the disk" has "$T/shape" \
    "^numbers: 1395864371 0.13 640 4194304 0.0 1 2147483648 0.2 537395200$"
  check "  the order: the largest first" has "$T/shape" "^order: swap_files symbol_cache deleted_open_files$"
  check "  nothing is unknown" has "$T/shape" "^whys: None \[None, None, None\]$"
  "$S/hidden-space" --help >"$T/help" 2>&1
  for key in version disk readings largest_first not_looked_at symbol_cache deleted_open_files swap_files status mount_point size_bytes used_bytes \
    free_bytes holds_macos why_unknown means by_hand percent_of_disk entries length_bytes length_percent_of_disk files other_volumes in_exit \
    processes largest path symbol_cache_file holders pid command age_seconds place; do
    check "  --help names the key $key" grep -qw -- "$key" "$T/help"
  done
  check "  --help names no key that claims a bound, and calls no size at most" hasnt "$T/help" 'at_most\|"at most"'
  check "  --help names no warning level, and no reading that the report does not have anymore" hasnt "$T/help" "WARNING\|warn_\|fseventsd\|stuck_in_exit\|own_entries\|--health"
}

# How the report ends, and what it leaves: it does not run as root; with a closed output, or a reader that went away,
# it ends without a word and without a traceback; it asks its tools in a locale that it knows; it writes no file.
test_hidden_space_output() {
  new_env hidden_space_output
  local me
  me=$(id -u)
  hs_usual
  export SATELLITES_SYSCTL=$STUBS/hidden-tool
  echo "total = 2048.00M  used = 512.50M  free = 1535.50M  (encrypted)" | hs_tool swap
  # As root, the report would read for root: it refuses, as the other reports do.
  : >"$STUB_STATE/calls"
  python3 -B - "$S/hidden-space" >"$T/out" 2>"$T/err" <<'EOT'
import importlib.machinery, importlib.util, os, sys
path = sys.argv[1]
sys.argv = [path]
loader = importlib.machinery.SourceFileLoader("hidden_space", path)
mod = importlib.util.module_from_spec(importlib.util.spec_from_loader("hidden_space", loader))
loader.exec_module(mod)
os.geteuid = lambda: 0
sys.exit(mod.main([]))
EOT
  check "run as root, the report refuses: exit 64, as the cleanup report does" is "$?" 64
  check "  with the words of the other reports" is "$(cat "$T/err")" "satellites hidden-space: never run this as root"
  check "  it printed no report" [ ! -s "$T/out" ]
  check "  and asked no tool" [ ! -s "$STUB_STATE/calls" ]
  "$S/hidden-space" --help >"$T/help" 2>&1
  check "--help says who should run it, and what is then not seen" is \
    "$(tr '\n' ' ' <"$T/help" | grep -c 'Run the report as the user whose space is missing: it reads as that user, and a file that only processes of other users hold is not seen\. It does not run as root (exit 64)\.')" 1
  # A closed output.
  "$S/hidden-space" >&- 2>"$T/err"
  check "the output is closed (>&-): the report ends with exit 141" is "$?" 141
  check "  without a word, and without a traceback" [ ! -s "$T/err" ]
  check "  and it asked no tool for a report that nobody reads" [ ! -s "$STUB_STATE/calls" ]
  "$S/hidden-space" --json >&- 2>"$T/err"
  check "  --json too" is "$? $(wc -c <"$T/err" | tr -d ' ')" "141 0"
  # A reader that went away before the report was written: the read end of the pipe is closed before the report starts.
  hs_pipe() { # options... -> runs the report with a pipe as its output that nobody reads; its messages in $T/err
    python3 -c 'import os, subprocess, sys
r, w = os.pipe()
os.close(r)
sys.exit(subprocess.run(sys.argv[2:], stdout=w, stderr=open(sys.argv[1], "w")).returncode)' "$T/err" "$S/hidden-space" "$@"
  }
  hs_pipe
  check "the reader of the report went away: exit 141, as a tool that the signal ended" is "$?" 141
  check "  without a word, and without a traceback" [ ! -s "$T/err" ]
  hs_pipe --json
  check "  --json too" is "$? $(wc -c <"$T/err" | tr -d ' ')" "141 0"
  hs_pipe --help
  check "  and the help" is "$? $(wc -c <"$T/err" | tr -d ' ')" "141 0"
  : >"$T/read-only"
  "$S/hidden-space" 1<"$T/read-only" 2>"$T/err"
  check "the output cannot be written: exit 1" is "$?" 1
  check "  with one line that says so, and no traceback" is "$(cat "$T/err")" "satellites hidden-space: the report could not be written (Bad file descriptor)"
  # The tools answer in the locale that the script knows, whatever the one of the caller is.
  rm -f "$STUB_STATE/hidden-locale"
  LC_ALL=de_DE.UTF-8 LANG=de_DE.UTF-8 hs
  check "called in a German locale, the report asks each of its five tools in en_US.UTF-8" is \
    "$(LC_ALL=C sort "$STUB_STATE/hidden-locale" | tr '\n' ';')" \
    "df LC_ALL=en_US.UTF-8 LANG=en_US.UTF-8;lsof LC_ALL=en_US.UTF-8 LANG=en_US.UTF-8;ps LC_ALL=en_US.UTF-8 LANG=en_US.UTF-8;symbolscache LC_ALL=en_US.UTF-8 LANG=en_US.UTF-8;sysctl LC_ALL=en_US.UTF-8 LANG=en_US.UTF-8;"
  check "  and reads their answers" has "$T/out" "^== swap files: 2.0 GB (0.2% of the disk), 512.5 MB of it in use$"
  # A path that the locale of the caller cannot print does not stop the report.
  { hs_proc 4242 xctest "$me" && hs_file 12 4194304 9001 0 "/private/var/tmp/MyApp-tests/caf$(printf '\303\251').data"; } | hs_tool lsof
  PYTHONIOENCODING=ascii hs
  check "a path with a letter that the output of the caller does not hold: the report exits 0, without a traceback" is \
    "$? $(wc -c <"$T/err" | tr -d ' ')" "0 0"
  check "  and lists the file, with that letter as its number" has "$T/out" '^ *4.0 MB  /private/var/tmp/MyApp-tests/caf\\xe9.data$'
  # The report writes nothing but its report: no bytecode of Python either.
  PYTHONDONTWRITEBYTECODE='' PYTHONPYCACHEPREFIX=$T/pycache hs
  check "the report writes no bytecode for its own code: none of it is in the folder that Python is given for bytecode" is \
    "$(find "$T/pycache" -name 'satlib*' 2>/dev/null | wc -l | tr -d ' ')" 0
  check "  and Python did write bytecode in that run, for its own modules: the look is at the right folder" [ -n "$(find "$T/pycache" -name '*.pyc' 2>/dev/null | head -1)" ]
  # Its one setting.
  : >"$STUB_STATE/calls"
  config "HIDDEN_SPACE_TOOL_SECS=lots\n"
  hs
  check "a bad value of HIDDEN_SPACE_TOOL_SECS in the config file stops the report (exit 64)" is "$?" 64
  check "  the message names the setting" has "$T/err" "^satellites hidden-space: HIDDEN_SPACE_TOOL_SECS must be a number, not 'lots'\. Nothing was done\.$"
  check "  and there is no report" [ ! -s "$T/out" ]
  rm "$HOME/.config/satellites/config"
  HIDDEN_SPACE_TOOL_SECS=0 hs --json
  check "HIDDEN_SPACE_TOOL_SECS=0: exit 64 too (a time limit of nothing would read nothing)" is "$?" 64
  HIDDEN_SPACE_TOOL_SECS=-1 hs
  check "HIDDEN_SPACE_TOOL_SECS=-1: exit 64" is "$?" 64
  HIDDEN_SPACE_TOOL_SECS=1e30 hs
  check "HIDDEN_SPACE_TOOL_SECS=1e30: exit 64 (it is no time limit anymore)" is "$?" 64
  check "  the message says how much it may be" has "$T/err" \
    "^satellites hidden-space: HIDDEN_SPACE_TOOL_SECS must be at most 1000000, not '1e30'\. Nothing was done\.$"
  check "with a bad setting no tool was asked" [ ! -s "$STUB_STATE/calls" ]
  config "HIDDEN_SPACE_TOOL_SECS=20 # more time\n"
  : | hs_tool status hang
  HIDDEN_SPACE_TOOL_SECS=1 hs_within 150
  check "the environment wins over the config file: the time limit is the 1 second of the environment" has "$T/out" \
    "^== symbol cache: unknown: symbolscache gave no answer within 1 second$"
  config "HIDDEN_SPACE_TOOL_SECS=1.5 # less time\n"
  hs_within 150
  check "HIDDEN_SPACE_TOOL_SECS=1.5 in the config file: the time limit is 1.5 seconds" has "$T/out" \
    "^== symbol cache: unknown: symbolscache gave no answer within 1.5 seconds$"
}

# The pages say what the report does, and no more. The run that docs/16 shows has the lines of the report word for word;
# every headline for the report promises the three places that it reads; and the pages name the numbers of the deleted
# files as the report does: lengths, with no word and no key that claims a bound.
test_hidden_space_pages_say_what_the_report_does() {
  new_env hidden_space_pages_say_what_the_report_does
  local page=$REPO/docs/16-hidden-disk-space.md line missing=0 me means key f
  me=$(id -u)
  hs_usual
  hs_ps " 4301 $me ?E   09-12:00:00 (xctest)" | hs_tool ps
  hs
  # The lines of the report that no reading changes: its first line, the line under the disk and under each reading,
  # and the places that it did not look at.
  { sed -n 1p "$T/out"; grep -e '^   df counts as used ' -e ' By hand: ' "$T/out"; sed -n '/^== not looked at: /,$p' "$T/out" | sed '$d'; } >"$T/fixed"
  check "the report has 12 lines that no reading changes" is "$(wc -l <"$T/fixed" | tr -d ' ')" 12
  while IFS= read -r line; do
    grep -qxF -- "$line" "$page" || { missing=$((missing + 1)); echo "   not in docs/16: $line" >&2; }
  done <"$T/fixed"
  check "the run of the report that docs/16 shows has each of these lines, word for word" is "$missing" 0
  means=$(sed -n 's/^   1 process of yours is in exit .* ago)\. //p' "$T/out")
  check "  and what the report says of a process in exit" test -n "$means" -a "$(grep -cF -- "$means" "$page")" = 1
  # The headlines: three places, and no promise to show where the disk space went.
  check "the title of docs/16 promises the three places that the report reads" is "$(head -1 "$page" | grep -c '^# .*three places')" 1
  check "  so does the row of the README" is "$(grep -c '^| .* | \*\*[^*]*three places[^*]*\*\* | .*`satellites hidden-space`' "$REPO/README.md")" 1
  check "  the entry of the CHANGELOG" is "$(grep -c '^- \*\*A report of [^*]*three places[^*]*\*\*' "$REPO/CHANGELOG.md")" 1
  check "  the line of satellites help" is "$("$REPO/bin/satellites" help | grep -c '^  hidden-space  *a report of .*three places')" 1
  check "  the row of the command list in docs/14" is "$(grep -c '^| \[hidden-space\](\.\./scripts/hidden-space) | [^|]*three places' "$REPO/docs/14-install-and-commands.md")" 1
  check "  and the first line of the help of the report" is "$("$S/hidden-space" --help | head -1 | grep -c 'three places')" 1
  check "no page, and no help text, promises to show where the disk space went" is \
    "$(cd "$REPO" && grep -l 'See where the disk space went' README.md CHANGELOG.md SETUP.md AGENTS.md CONTRIBUTING.md docs/*.md bin/satellites scripts/* 2>/dev/null | tr '\n' ' ')" ""
  check "  the question of the person is still the title of the section in AGENTS.md" has "$REPO/AGENTS.md" "^## The person asked you where the disk space went$"
  # The numbers of the deleted files are lengths in the pages too.
  hs --json
  for key in length_bytes length_percent_of_disk in_exit; do
    check "the key $key of the deleted files is in --json, and docs/16 names it" test "$(hs_value deleted_open_files "$key" 2>/dev/null | grep -c .)" -ge 1 -a \
      "$(grep -c "\`$key\`" "$page")" -ge 1
  done
  check "  AGENTS.md names in_exit too" has "$REPO/AGENTS.md" '`in_exit`'
  for f in README.md AGENTS.md SETUP.md docs/09-health-check-and-logging.md docs/14-install-and-commands.md docs/15-known-limits.md \
    docs/16-hidden-disk-space.md scripts/hidden-space; do
    check "$f names no key that claims a bound, and calls no size of a deleted file \"at most\"" is \
      "$(tr '\n' ' ' <"$REPO/$f" | grep -c 'at_most\|"at  *most"')" 0
    check "  and it does not say that a holder in exit is marked" is "$(tr '\n' ' ' <"$REPO/$f" | grep -c 'in exit is marked\|marked "in exit"\|marks as "in exit"')" 0
  done
  check "the release notes of this version do not call the size of a deleted file \"at most\" either" is \
    "$(awk -v v="$(cat "$REPO/VERSION")" '$0 ~ "^## \\[" v "\\]" { on = 1; next } on && /^## \[/ { exit } on' "$REPO/CHANGELOG.md" | tr '\n' ' ' | grep -c 'at_most\|"at  *most"')" 0
}

# The health check runs nothing of hidden-space. `health -q` prints the same bytes and ends with the same exit code as
# before there was such a report. Where the full report says that the disk is low, it has one line that points to
# `satellites hidden-space`; it has no such line otherwise, and its verdict line and exit code are as they were.
test_health_points_to_hidden_space() {
  new_env health_points_to_hidden_space
  local gb=1073741824 v line pointer
  pointer="   The disk is low. If the sizes of your folders do not add up to the space that is gone: satellites hidden-space (a report; it only reads)"
  hs_health() { # load compressed-GB pressure-level low-free-GB stop-free-GB [-q] -> health-check on a Mac with 8 cores and 16 GB of RAM
    readings hw.ncpu=8 "hw.memsize=$((16 * gb))" "vm.loadavg={ $1 1.00 1.00 }" "vm.compressor_bytes_used=$(($2 * gb))" \
      "kern.memorystatus_vm_pressure_level=$3" "vm.swapusage=total = 1024.00M  used = 0.00M  free = 1024.00M  (encrypted)"
    HEALTH_LOW_FREE_GB=$4 HEALTH_STOP_FREE_GB=$5 "$S/health-check" ${6:+"$6"} </dev/null >"$T/out" 2>"$T/err"
  }
  # The verdicts, each with its exit code, the readings that give it, and its line as it was before hidden-space.
  hs_verdicts() {
    printf '%s\n' "0 1.00 1 1 0 0 verdict: OK" "1 9.00 1 1 0 0 verdict: WAIT (load 9.00)" "2 25.00 1 1 0 0 verdict: STOP (load 25.00)" \
      "2 1.00 9 1 0 0 verdict: STOP (memory: compressed 9.0 GB, pressure normal)" "3 1.00 1 7 0 0 verdict: UNKNOWN (could not read: pressure-level)"
  }
  : >"$STUB_STATE/calls"
  while read -r v; do
    # shellcheck disable=SC2086 # the exit code, the five readings, then the words of the line
    set -- $v
    line=${v#"$1 $2 $3 $4 $5 $6 "}
    printf '%s\n' "$line" >"$T/want"
    hs_health "$2" "$3" "$4" "$5" "$6" -q
    check "health -q exits $1, as before" is "$?" "$1"
    check "  and prints '$line' and nothing else, byte for byte" cmp -s "$T/out" "$T/want"
    check "  nothing is on stderr" [ ! -s "$T/err" ]
    hs_health "$2" "$3" "$4" "$5" "$6"
    check "the full report exits $1, as before" is "$?" "$1"
    check "  and ends with the verdict line '$line'" is "$(tail -1 "$T/out")" "$line"
    check "  the disk is not low: no line points to hidden-space" hasnt "$T/out" "hidden-space"
  done < <(hs_verdicts)
  hs_health 1.00 1 1 99999999 0 -q
  check "health -q on a disk that is low exits 4, as before" is "$?" 4
  check "  with the line of before" has "$T/out" "^verdict: LOW-DISK (disk: [0-9]* GB free; waiting does not free it: satellites cleanup)$"
  check "  and nothing else: no line that points to hidden-space" is "$(wc -l <"$T/out" | tr -d ' ')" 1
  hs_health 1.00 1 1 99999999 99999999 -q
  check "health -q on a disk that is below the STOP line exits 2, as before" is "$?" 2
  check "  with the line of before, and nothing else" is "$(wc -l <"$T/out" | tr -d ' ') $(grep -c '^verdict: STOP (disk: [0-9]* GB free)$' "$T/out")" "1 1"
  HEALTH_STOP_LOAD=high "$S/health-check" -q >"$T/out" 2>"$T/err"
  check "a bad HEALTH_* setting stops health -q with exit 64, as before" is "$?" 64
  check "  with no verdict" [ ! -s "$T/out" ]
  check "  and the message of before" is "$(cat "$T/err")" "satellites health: HEALTH_WAIT_LOAD and HEALTH_STOP_LOAD must be numbers. Nothing was done."
  # The full report on a disk that is low: one line under the disk line.
  hs_health 1.00 1 1 99999999 0
  check "the full report on a disk that is low exits 4, as before" is "$?" 4
  check "  it ends with the verdict line of before" has "$T/out" "^verdict: LOW-DISK (disk: [0-9]* GB free; waiting does not free it: satellites cleanup)$"
  check "  and that line is its last one" is "$(tail -1 "$T/out" | cut -c1-18)" "verdict: LOW-DISK "
  check "  one line points to satellites hidden-space" is "$(grep -c 'hidden-space' "$T/out") $(grep -cxF -- "$pointer" "$T/out")" "1 1"
  check "  right under the line for the disk" is "$(grep -A1 '^== disk: ' "$T/out" | tail -1)" "$pointer"
  hs_health 1.00 1 1 99999999 99999999
  check "the full report on a disk below the STOP line exits 2, with that line too" is "$? $(grep -cxF -- "$pointer" "$T/out")" "2 1"
  check "  and the verdict line of before" is "$(tail -1 "$T/out" | sed 's/[0-9][0-9]* GB/N GB/')" "verdict: STOP (disk: N GB free)"
  hs_health 9.00 1 1 99999999 0
  check "a busy Mac whose disk is low too: WAIT (exit 1), and the report, which names the disk in its verdict, has the line" is \
    "$? $(grep -cxF -- "$pointer" "$T/out")" "1 1"
  hs_health 1.00 1 1 0 99999999
  check "a STOP line above the LOW-DISK line: the disk is low by it, and the line is there" is "$? $(grep -cxF -- "$pointer" "$T/out")" "2 1"
  HEALTH_STOP_LOAD=high "$S/health-check" >"$T/out" 2>"$T/err"
  check "a bad HEALTH_* setting stops the full report with exit 64 too, before any line" test "$?" = 64 -a ! -s "$T/out"
  check "health asked no tool of hidden-space in all these runs: it runs nothing of that report" [ ! -s "$STUB_STATE/calls" ]
  check "  and the script of health does not name the script of hidden-space as a command to run" is \
    "$(grep -v '^#' "$S/health-check" | grep -c 'hidden-space"\|/hidden-space')" 0
  # A setting of hidden-space in the config file is a setting for the shell scripts too: it stops none of them.
  config "HIDDEN_SPACE_TOOL_SECS=5\n"
  hs_health 1.00 1 1 0 0 -q
  check "HIDDEN_SPACE_TOOL_SECS in the config file: health -q still exits 0" is "$?" 0
  check "  with its verdict" is "$(cat "$T/out")" "verdict: OK"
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
  # On the real Mac the install check also installs the automatic cleanup, starts one round of it,
  # reads its log, and removes it again. Xcode's own caches are never part of it.
  check "install.yml installs the automatic cleanup from the clone" has "$W/install.yml" "^ *satellites setup --auto-cleanup$"
  check "  it checks that the LaunchAgent is loaded" has "$W/install.yml" "agent auto-cleanup: installed, loaded, deletes the build output in the build folders that Satellites made, and leftover job simulators"
  check "  it starts one round with launchctl kickstart" has "$W/install.yml" "launchctl kickstart .*local.satellites.auto-cleanup"
  check "  and waits until launchd shows that the round ended" grep -qF "grep -Eq 'last (exit code = [0-9]|terminating signal = )' \"\$RUNNER_TEMP/job.txt\"" "$W/install.yml"
  check "    with no count of its own, as long as a busy runner takes: the time limit of the job ends a round that hangs" is \
    "$(awk '/^      - name: Automatic cleanup / { on = 1; next } on && /^      - name: / { exit } on && /seq / { s = 1 } END { print s + 0 }' "$W/install.yml") $(
      awk '/^  clone:$/ { on = 1; next } on && /^  [a-z]/ { exit } on && /^    timeout-minutes: [0-9]+$/ { print "limit" }' "$W/install.yml")" "0 limit"
  check "  it makes a build folder of Satellites, dated years back with touch" grep -qF 'old=$(cd "$RUNNER_TEMP/MyApp" && satellites build-folder)' "$W/install.yml"
  check "  and next to it a folder that Satellites did not make" grep -qF 'kept=$HOME/.derived/not-made-by-satellites' "$W/install.yml"
  check "  it never opts in to Xcode's own caches" hasnt "$W/install.yml" "xcode-caches"
  check "  undo checks that it is gone, like the other LaunchAgents" has "$W/install.yml" \
    "^ *for agent in memguard load-logger auto-cleanup; do$"
  # The time limit of the test step is the documented bound of the suite (timeout 900 tests/run.sh), with headroom:
  # CI must not cut a suite that needs the time that the pages give it.
  local bound step job
  bound=$(sed -n 's/.*timeout \([0-9][0-9]*\) tests\/run\.sh.*/\1/p' "$REPO/AGENTS.md" | head -1)
  check "AGENTS.md names the time limit of the suite" [ -n "$bound" ]
  check "  CONTRIBUTING.md names the same one" has "$REPO/CONTRIBUTING.md" "timeout $bound tests/run.sh"
  check "  and so does the header of tests/run.sh" has "$REPO/tests/run.sh" "^# limit: timeout $bound tests/run.sh"
  for f in ci.yml release.yml; do
    step=$(awk '/^      - name: Script tests/ { on = 1; next } on && /^      - name: / { exit } on && /^        timeout-minutes:/ { print $2 }' "$W/$f")
    job=$(awk '/^  check:$/ { on = 1; next } on && /^  [a-z]/ { exit } on && /^    timeout-minutes:/ { print $2 }' "$W/$f")
    check "$f: the test step may run for the documented $bound seconds, and at least 2 minutes more" [ "$((${step:-0} * 60))" -ge "$((${bound:-0} + 120))" ]
    check "  its job may run longer than that step: the checkout and the lint come first" [ "${job:-0}" -ge "$((${step:-0} + 5))" ]
  done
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

  # The step of the automatic cleanup runs here as the workflow gives it, in the fake home folder. Its launchctl is
  # a stand-in: kickstart runs one round with the arguments of the LaunchAgent's file, and print shows the exit code
  # of that round. The step runs, as on the runner, without the stand-in for the ctime (PYTHONPATH), and so does the
  # round, to which launchd gives none of the variables of the step: both read the real ctime of each file. touch
  # cannot make that date old, so the step must pass when the round keeps the build output that touch dated years
  # back, and the folder next to it, and the dry run of the step, which names the stand-in itself, names that build
  # folder. It must fail when a part of the round failed.
  cleanup_step() { # -> runs the step; its output is in $T/out
    mkdir -p "$T/bin" "$T/runner"
    printf '%s\n' '#!/bin/bash' 'plist=$HOME/Library/LaunchAgents/local.satellites.auto-cleanup.plist' 'case $1 in' '  kickstart)' '    args=() n=0' \
      '    while a=$(/usr/bin/plutil -extract "ProgramArguments.$n" raw -o - "$plist" 2>/dev/null); do args+=("$a") && n=$((n + 1)); done' \
      '    HEALTH_LOW_FREE_GB=0 env -u PYTHONPATH "${args[@]}" >/dev/null 2>&1' '    echo "$?" >"$STUB_STATE/round-exit" ;;' \
      '  print) printf "\tlast exit code = %s\n" "$(cat "$STUB_STATE/round-exit" 2>/dev/null || echo "(never exited)")" ;;' 'esac' >"$T/bin/launchctl"
    chmod +x "$T/bin/launchctl"
    awk '/^      - name: Automatic cleanup / { on = 1; next } on && /^      - name: / { exit } on && /^        run: \|$/ { body = 1; next } body' "$W/install.yml" |
      sed -e 's/^          //' -e "s#^\( *\)launchctl #\1\"$T/bin/launchctl\" #" >"$T/step.sh"
    # Never the real launchctl: every call of the step must name the stand-in, which is first in PATH too.
    [ -s "$T/step.sh" ] && ! sed "s#\"$T/bin/launchctl\"##g" "$T/step.sh" | grep -q launchctl || return 70
    RUNNER_TEMP=$T/runner GITHUB_WORKSPACE=${STEP_WORKSPACE:-$REPO} PATH="$T/bin:$REPO/bin:$PATH" env -u PYTHONPATH bash -eo pipefail "$T/step.sh" >"$T/out" 2>&1
  }
  new_env workflows_cleanup
  cleanup_step
  check "the step of the automatic cleanup in install.yml, with a round that reads the real ctime: it passes" is "$?" 0
  check "  the round ran with --apply, as the LaunchAgent's file starts it, and deleted nothing" has "$(aclog)" " done: deleted 0 items, "
  check "  the build output that touch dated years back is still there: its ctime is of now" [ -f "$(echo "$HOME"/.derived/MyApp-*)/Build/Products/app" ]
  check "  so is the origin file of the build folder" [ -f "$(echo "$HOME"/.derived/MyApp-*)/.satellites-build" ]
  check "  and the folder that Satellites did not make, with its build output" [ -f "$HOME/.derived/not-made-by-satellites/Build/Products/app" ]
  check "  the dry run of the step, which reads the ctime as the mtime, names the build folder: the ctime alone kept it" has "$T/out" \
    "^would-delete .* $HOME/.derived/MyApp-[0-9a-f]* (build output in a build folder that Satellites made, idle "
  # A runner too busy to list the processes (lsof) within the time limit of that list: the dry run says so for the build
  # folders that Satellites made, and names no folder. It lists them only for an idle folder, so the step passes. Here
  # the workspace of the step holds a stand-in for the ctime that also makes lsof time out, in the dry run alone.
  new_env workflows_cleanup_busy
  mkdir -p "$T/workspace/tests/fixtures/ctime"
  printf '%s\n' 'import os, runpy, subprocess' 'runpy.run_path(os.environ["STUB_CTIME"])' '_run = subprocess.run' '' '' \
    'def _busy(args, *more, **options):' '    if args[:1] == ["/usr/sbin/lsof"]:' '        raise subprocess.TimeoutExpired(args, options.get("timeout"))' \
    '    return _run(args, *more, **options)' '' '' 'subprocess.run = _busy' >"$T/workspace/tests/fixtures/ctime/sitecustomize.py"
  STUB_CTIME=$REPO/tests/fixtures/ctime/sitecustomize.py STEP_WORKSPACE=$T/workspace cleanup_step
  check "  on a runner too busy to list the processes for the dry run in time, the step passes too" is "$?" 0
  check "    the dry run said so, for the build folders that Satellites made" has "$T/out" \
    "^failed .* build folders that Satellites made (ScanFailed: process scan failed: .* timed out after 120 seconds; "
  check "    and named no folder" hasnt "$T/out" "^would-delete "
  new_env workflows_cleanup_failed
  mkdir -p "$HOME/.cache/satellites/sims" && printf '\377\376 not text\n' >"$HOME/.cache/satellites/sims/$JOB"
  cleanup_step
  check "  with a round in which one part failed (exit 1), the step fails" [ "$?" -ne 0 ]
  check "    though the round kept the build folder: the step looks at the exit code and at the lines that start with failed" \
    test "$(grep -c " done: deleted 0 items, .* 1 failed \| failed  *simulators that jobs left behind " "$(aclog)")" = 2

  # The step of the hidden-space report runs here as the workflow gives it. On the runner it asks the real tools of
  # macOS; here it asks what the test names. It must pass on a Mac where no tool gives an answer that the script
  # knows, so that the disk and every reading are unknown, and it must fail when the report fails, or prints
  # something that is not JSON with the disk and the three readings.
  hidden_step() { # [folder] -> runs the step, with that folder first in PATH; its output is in $T/out
    mkdir -p "$T/runner"
    awk '/^      - name: Hidden space report / { on = 1; next } on && /^      - name: / { exit } on && /^        run: \|$/ { body = 1; next } body' "$W/install.yml" |
      sed -e 's/^          //' >"$T/step.sh"
    [ -s "$T/step.sh" ] || return 70
    RUNNER_TEMP=$T/runner PATH="${1:+$1:}$REPO/bin:$PATH" bash -eo pipefail "$T/step.sh" >"$T/out" 2>&1
  }
  new_env workflows_hidden_space
  local good
  check "install.yml runs the report of hidden space in one step" is "$(grep -c '^      - name: Hidden space report ' "$W/install.yml")" 1
  check "  from the clone, and not after the Homebrew install: a released version may not have the command" is \
    "$(awk '/^  homebrew:$/ { on = 1; next } on && /^  [a-z]/ { exit } on' "$W/install.yml" | grep -c 'hidden-space')" 0
  SATELLITES_SYMBOLSCACHE=$T/no-such-tool SATELLITES_LSOF=$T/no-such-tool SATELLITES_PS=$T/no-such-tool SATELLITES_DF=$T/no-such-tool \
    SATELLITES_SYSCTL=$T/no-such-tool hidden_step
  check "the step of the hidden-space report in install.yml, on a Mac where every tool is missing: it passes" is "$?" 0
  check "  the report ran as text, and says that every reading is unknown" has "$T/out" \
    "^satellites hidden-space: done; nothing was changed\. All 3 readings are unknown\.$"
  check "  and as JSON: the step read the status of the disk and of each of the three readings, unknown" is "$(count "$T/out" "^[a-z_]*: unknown$")" 4
  hs_usual
  hidden_step
  check "  with tools that answer, the step passes too" is "$?" 0
  check "    and names each status" is "$(grep '^[a-z_]*: ok$' "$T/out" | tr '\n' ';')" "disk: ok;symbol_cache: ok;deleted_open_files: ok;swap_files: ok;"
  mkdir -p "$T/bin"
  # shellcheck disable=SC2016 # the text of the stand-in, which expands these itself
  printf '%s\n' '#!/bin/sh' 'case "$*" in *--json*) printf "%s\n" "$STUB_HIDDEN_JSON" ;; *) echo "a report" ;; esac' \
    'exit "${STUB_HIDDEN_CODE:-0}"' >"$T/bin/satellites"
  chmod +x "$T/bin/satellites"
  good='{"version": 1, "disk": {"status": "unknown"}, "readings": {"symbol_cache": {"status": "unknown"}, "deleted_open_files": {"status": "ok"},'
  good="$good \"swap_files\": {\"status\": \"ok\"}}}"
  STUB_HIDDEN_JSON=$good hidden_step "$T/bin"
  check "the step with a stand-in for satellites that prints the disk and the three readings (ok, unknown): it passes" is "$?" 0
  STUB_HIDDEN_JSON=$good STUB_HIDDEN_CODE=64 hidden_step "$T/bin"
  check "  a report that fails (exit 64, a bad setting) fails the step" [ "$?" -ne 0 ]
  STUB_HIDDEN_JSON="== symbol cache: unknown" hidden_step "$T/bin"
  check "  so does a --json that prints something that is no JSON" [ "$?" -ne 0 ]
  STUB_HIDDEN_JSON='{"version": 1, "disk": {"status": "ok"}, "readings": {"symbol_cache": {"status": "unknown"}}}' hidden_step "$T/bin"
  check "  JSON without one of the three readings" [ "$?" -ne 0 ]
  STUB_HIDDEN_JSON=${good/\"disk\": \{\"status\": \"unknown\"\}, /} hidden_step "$T/bin"
  check "  JSON without the disk" [ "$?" -ne 0 ]
  STUB_HIDDEN_JSON=${good/\"ok\"/\"warning\"} hidden_step "$T/bin"
  check "  and a reading whose status is neither ok nor unknown" [ "$?" -ne 0 ]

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
# (the synthetic fixture UDIDs that this file held in its history, 8 letters
# A-F then -0000-4000-8000-0000000000NN, and the made-up id in the fixture test
# plan are fine), host names, IPv4 addresses, and the owner's account name anywhere but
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
  check "  the usage is whole: its last line is there" has "$T/out" "^  tests/run.sh --help     this text and the names of the tests$"
  check "  and the note for the maintainer, which follows the usage, is not" hasnt "$T/out" "For the maintainer"
  check "  nothing is on stderr" [ ! -s "$T/err" ]
}

# ---------------------------------------------------------------- run

all="protected_config_variants config_parsing config_paths config_keys config_example_lines simslim_guard job_sim job_sim_delete_checks
  job_sim_delete_recheck job_sim_says_what_happened job_sim_reap space_in_path job_sim_protection gate heavy_slot_and_build_lock heavy_slot_status
  heavy_slot_room heavy_slot_disk build_lock_unavailable limits_by_ram capped_run capped_run_unreadable_registry nohup_keeps_jobs end_groups group_registry registration_required test_change_group memguard memguard_apply
  memguard_recheck memguard_groups test_change_args test_change_runs test_change_protection protection_after_build_slot test_change_slot_wait fast_test_plan dev_cleanup
  dev_cleanup_results dev_cleanup_simulators dev_cleanup_json dev_cleanup_delete dev_cleanup_ownership dev_cleanup_opt_in
  dev_cleanup_package_checkouts dev_cleanup_runs_no_repo_command dev_cleanup_worktrees dev_cleanup_late_git cleanup_packages_and_logs cleanup_traces homebrew_paths
  build_folder_marker auto_cleanup_folders auto_cleanup_in_use auto_cleanup_sims auto_cleanup_xcode auto_cleanup_parts auto_cleanup_chain auto_cleanup_command
  auto_cleanup_invariant auto_cleanup_keep_free auto_cleanup_row auto_cleanup_ctime auto_cleanup_build_roots auto_cleanup_checkouts
  setup_and_undo setup_folders setup_safety setup_undo_checks setup_options setup_protect_existing setup_protect_unavailable
  setup_modes setup_auto_cleanup setup_cleanup_options setup_shells log_rotation version_agrees dispatcher health_verdicts free_space_number health_and_logger
  health_points_to_hidden_space hidden_space_frame hidden_space_reads_symbol_cache hidden_space_unknown_is_no_number
  hidden_space_bounds_its_tools hidden_space_counts_deleted_file_once hidden_space_counts_processes_in_exit hidden_space_none_seen
  hidden_space_swap_files hidden_space_json
  hidden_space_output hidden_space_pages_say_what_the_report_does help doc_links
  formula workflows
  setup_md privacy_scan privacy_words privacy_history runner"
case ${1:-} in
  -h | --help)
    sed -n '3,/^# For the maintainer/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//' # the header, to its usage lines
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
