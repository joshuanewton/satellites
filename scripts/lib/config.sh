# shellcheck shell=bash
# shellcheck disable=SC2034 # SAT_* variables are used by the scripts that source this file
# Shared by the Satellites shell scripts (bash 3.2). Source it; it runs nothing.
#
# The config file (~/.config/satellites/config, or $SATELLITES_CONFIG) is read
# as data, never run. One KEY=value per line. Spaces around "=", quotes, a
# trailing " # comment", "export " and Windows line ends are all accepted. A
# setting without a value (KEY=, or KEY= # comment) keeps its default. A leading
# "~/" in a value is your home folder. These stop the script (exit 64): a line
# that is not KEY=value (for example the rest of a list pasted over several
# lines), a key that is not a setting (SAT_KEYS below; a typo or small letters
# would switch a rule off without a word), a key that stands on two lines (the
# message names both; the first one must not win without a word), a quote that
# is not closed, text after a closing quote (PROTECTED_SIMS="A","B" would lose
# B), and a file that cannot be read (even one in a folder that cannot be
# searched). satlib.py reads it the same way.
# The environment wins over the file, except for PROTECTED_SIMS: the lists from
# both places are joined, so an empty variable never switches protection off.
# Two PROTECTED_SIMS lines in the file are joined in the same way.

SAT_LIB=$(cd "${BASH_SOURCE[0]%/*}" && pwd -P)

# Every setting that may stand in the config file. satlib.py holds the same list (KEYS).
SAT_KEYS="PROTECTED_SIMS JOB_SIM_PREFIX JOB_SIM_RUNTIME JOB_SIM_DEVICE_TYPE JOB_SIM_TIMEOUT JOB_SIM_TIME_LIMIT \
JOB_SIM_GRACE JOB_SIM_SLIM JOB_SIM_SLIM_EXCEPT JOB_SIM_SLIM_KEEP JOB_SIM_SLIM_TIMEOUT SIMSLIM_BIN BUILD_LOCK \
BUILD_LOCK_SLOTS BUILD_LOCK_WAIT_MAX BUILD_LOCK_DIR TEST_WORKERS_MAX XCODEBUILD_REAL HEAVY_MIN HEAVY_MAX HEAVY_GAP \
HEAVY_MEM_DIVISOR HEAVY_MIN_FREE_GB HEAVY_WAIT_MAX HEAVY_DIR DERIVED_DATA_ROOT CLEANUP_DERIVED_ROOTS CLEANUP_RESULT_ROOTS \
CLEANUP_REPOS CLEANUP_TRACE_ROOTS CLEANUP_TRACE_IDLE_DAYS \
CLEANUP_DERIVED_IDLE_HOURS CLEANUP_SHARED_DERIVED_IDLE_HOURS CLEANUP_RESULTS_IDLE_DAYS CLEANUP_CLONE_IDLE_HOURS \
CLEANUP_SIM_IDLE_DAYS CLEANUP_WORKTREE_IDLE_DAYS CLEANUP_BUDGET_SECS AUTO_CLEANUP_WORKTREE_REPOS AUTO_CLEANUP_BUILD_ROOTS KEEP_FREE_GB \
MEMGUARD_LIMIT_MB MEMGUARD_GROUP_MIN_MB \
MEMGUARD_COMP_MB MEMGUARD_INTERVAL MEMGUARD_COOLDOWN MEMGUARD_PROTECT_NAMES MEMGUARD_ALERT_CMD MEMGUARD_OFF_FILE \
MEMGUARD_LOG HEALTH_WAIT_LOAD HEALTH_STOP_LOAD HEALTH_LOW_FREE_GB HEALTH_STOP_FREE_GB LOAD_LOG_THRESHOLD LOAD_LOG_FILE \
HIDDEN_SPACE_TOOL_SECS \
ACTIVE_WORK_PROCESSES ACTIVE_WORK_BLOCK_ON_BOOTED TEST_CHANGE_WORKSPACE TEST_CHANGE_PROJECT TEST_CHANGE_SCHEME \
TEST_CHANGE_FAST_PLAN TEST_CHANGE_FULL_PLAN TEST_CHANGE_TARGET TEST_CHANGE_BUILD_TIMEOUT TEST_CHANGE_TEST_TIMEOUT"

sat_tilde() { # value -> the value with a leading "~/" (or a lone "~") replaced by $HOME
  case $1 in
    \~) printf '%s' "$HOME" ;;
    \~/*) printf '%s/%s' "$HOME" "${1#\~/}" ;;
    *) printf '%s' "$1" ;;
  esac
}

# A comma-separated list of paths, as the Python scripts read one (satlib.path_list): each entry without the spaces
# around it, and with its own leading "~/" replaced by $HOME. The config parser expands only the "~/" at the start
# of a value, which is the one of the first entry. Prints the entries with "," between them.
sat_tilde_list() { # value
  local items item out=""
  IFS=, read -r -a items <<<"$1"
  for item in ${items[@]+"${items[@]}"}; do
    item=${item#"${item%%[![:space:]]*}"} && item=${item%"${item##*[![:space:]]}"}
    [ -z "$item" ] || out="${out:+$out,}$(sat_tilde "$item")"
  done
  printf '%s' "$out"
}

SAT_CONFIG=$(sat_tilde "${SATELLITES_CONFIG:-$HOME/.config/satellites/config}")
SAT_STATE=$(sat_tilde "${SATELLITES_STATE_DIR:-$HOME/.cache/satellites}")
# The readings (RAM, cores, load, compressed memory) come from sysctl. The tests name a stub here.
SAT_SYSCTL=${SATELLITES_SYSCTL:-/usr/sbin/sysctl}
SAT_UUID_RE='^[0-9A-F]{8}-([0-9A-F]{4}-){3}[0-9A-F]{12}$'
SAT_PROTECTED=""
# The name that a script's messages start with. A script that runs under another
# command name (satellites health, satellites undo) sets it after it sources this file.
SAT_ME=${0##*/}

# 0 when the options ask for help: -h or --help. What follows "--" belongs to a
# command, not to the script. Every script asks this first, before it reads the
# config or does any work:
#   if sat_wants_help "$@"; then sat_help "$sat_here"; exit 0; fi
sat_wants_help() {
  local a
  for a in "$@"; do
    case $a in
      -h | --help) return 0 ;;
      --) return 1 ;;
    esac
  done
  return 1
}

sat_bad() { # message -> stops the script: exit 64
  echo "$SAT_ME: $*. Nothing was done." >&2
  exit 64
}

sat_load_config() {
  local line key value rest file_protected="" n=0 d known seen="" first
  case $SAT_CONFIG in /*) ;; *) sat_bad "SATELLITES_CONFIG must be an absolute path, not '$SAT_CONFIG'" ;; esac
  case $SAT_STATE in /*) ;; *) sat_bad "SATELLITES_STATE_DIR must be an absolute path, not '$SAT_STATE'" ;; esac
  if [ ! -e "$SAT_CONFIG" ] && [ ! -L "$SAT_CONFIG" ]; then
    # A symlink that points to nothing (the config, or a folder above it) may hide protections: stop.
    d=$SAT_CONFIG
    while [ -n "$d" ]; do
      [ -L "$d" ] && [ ! -e "$d" ] && sat_bad "$d is a symlink to something that is not there, so the config cannot be read"
      d=${d%/*}
    done
    # So may a folder above it that cannot be searched (-e is false then, even when the config is there).
    d=${SAT_CONFIG%/*}
    while [ -n "$d" ] && [ ! -e "$d" ]; do d=${d%/*}; done
    [ -z "$d" ] || { [ -d "$d" ] && [ -x "$d" ]; } ||
      sat_bad "$SAT_CONFIG cannot be read ($d is not a folder that you can search, so the config may be hidden)"
    return 0
  fi
  [ -f "$SAT_CONFIG" ] && [ -r "$SAT_CONFIG" ] || sat_bad "$SAT_CONFIG cannot be read"
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    line=${line%$'\r'}
    line=${line#"${line%%[![:space:]]*}"}
    case $line in '' | '#'*) continue ;; esac
    case $line in 'export '*) line=${line#export } && line=${line#"${line%%[![:space:]]*}"} ;; esac
    case $line in *=*) ;; *) sat_bad "line $n of $SAT_CONFIG is not KEY=value (keep each value on one line)" ;; esac
    key=${line%%=*} value=${line#*=}
    key=${key%"${key##*[![:space:]]}"}
    value=${value#"${value%%[![:space:]]*}"}
    case $key in
      '' | *[!A-Z0-9_]*) known=0 ;;
      *) case " $SAT_KEYS " in *" $key "*) known=1 ;; *) known=0 ;; esac ;;
    esac
    [ "$known" -eq 1 ] ||
      sat_bad "line $n of $SAT_CONFIG: '$key' is not a Satellites setting (the settings are in scripts/config.example and in each script's --help; they are in capital letters)"
    # A key on two lines: neither one may win without a word. (PROTECTED_SIMS has no winner:
    # its lines are joined, like the environment and the file.)
    case " $seen " in
      *" $key:"*)
        first=${seen##* "$key":} && first=${first%% *}
        [ "$key" = PROTECTED_SIMS ] ||
          sat_bad "line $n of $SAT_CONFIG sets $key again (line $first sets it too); keep one of the two lines" ;;
    esac
    seen="$seen $key:$n"
    case $value in
      \"*\"* | \'*\'*) ;;
      \"* | \'*) sat_bad "line $n of $SAT_CONFIG: a quote is not closed (keep each value on one line)" ;;
    esac
    # Nothing of a value may be dropped: PROTECTED_SIMS="A","B" stops, it never means only A.
    case $value in \"*) rest=${value#\"*\"} ;; \'*) rest=${value#\'*\'} ;; *) rest="" ;; esac
    # After the closing quote, only spaces and a " # comment" may follow.
    case $rest in [![:space:]]*) rest=x ;; esac
    case ${rest#"${rest%%[![:space:]]*}"} in
      '' | '#'*) ;;
      *) sat_bad "line $n of $SAT_CONFIG: $key has text after its closing quote, which would be lost; put the whole value inside one pair of quotes, or use no quotes" ;;
    esac
    case $value in
      \"*) value=${value#\"} && value=${value%%\"*} ;;
      \'*) value=${value#\'} && value=${value%%\'*} ;;
      '#'*) value="" ;;
      *) value=${value%%[[:space:]]#*} ;;
    esac
    value=${value%"${value##*[![:space:]]}"}
    value=$(sat_tilde "$value")
    # A setting without a value keeps its default (and adds nothing to PROTECTED_SIMS).
    if [ -z "$value" ]; then
      continue
    elif [ "$key" = PROTECTED_SIMS ]; then
      file_protected="$file_protected,$value"
    elif [ -z "${!key+set}" ]; then
      export "$key=$value"
    fi
  done <"$SAT_CONFIG"
  [ -z "$file_protected" ] || export PROTECTED_SIMS="${PROTECTED_SIMS:-}$file_protected"
}

# A yes/no setting: prints 1 for 1, true or yes, and 0 for 0, false or no (in any letter
# case); unset or empty is the default. Returns 1, and prints nothing, for any other value:
# the caller stops then (a value that it cannot read is never a "no"). Use it as
#   on=$(sat_yesno BUILD_LOCK 1) || sat_bad "BUILD_LOCK $SAT_YESNO, not '$BUILD_LOCK'"
SAT_YESNO="must be 1 or 0 (true or false, yes or no)"
sat_yesno() { # KEY default
  case $(printf '%s' "${!1:-$2}" | tr '[:upper:]' '[:lower:]') in
    1 | true | yes) echo 1 ;;
    0 | false | no) echo 0 ;;
    *) return 1 ;;
  esac
}

# A path setting: prints it with "~/" expanded and without a slash at its end ("/x/" names
# the folder /x), or the default when unset. A relative path is refused (message, return 64):
#   DIR=$(sat_path HEAVY_DIR "$SAT_STATE/heavy") || exit 64
sat_path() { # KEY default
  local v=${!1:-$2}
  v=$(sat_tilde "$v")
  while [ "${v%/}" != "$v" ] && [ -n "${v%/}" ]; do v=${v%/}; done
  case $v in
    /*) printf '%s' "$v" ;;
    *) echo "$SAT_ME: $1 must be an absolute path (or start with ~/), not '$v'. Nothing was done." >&2; return 64 ;;
  esac
}

# Sets SAT_PROTECTED to the protected UDIDs: upper case, space-separated.
# PROTECTED_SIMS separates them with commas and/or spaces, on one line.
# Returns 1 (after a message) for a line break, or an entry that is not one whole UDID.
sat_protected_sims() {
  local list item
  SAT_PROTECTED=""
  case ${PROTECTED_SIMS:-} in *$'\n'* | *$'\r'*)
    echo "$SAT_ME: PROTECTED_SIMS holds a line break; give the UDIDs on one line, separated by commas. Fix $SAT_CONFIG or the environment. Nothing was done." >&2
    return 1 ;;
  esac
  list=$(printf '%s' "${PROTECTED_SIMS:-}" | tr '[:lower:]' '[:upper:]' | tr ',\t' '  ')
  set -f
  for item in $list; do
    if ! [[ $item =~ $SAT_UUID_RE ]]; then
      set +f
      echo "$SAT_ME: PROTECTED_SIMS holds '$item', which is not one whole simulator UDID. Fix $SAT_CONFIG or the environment. Nothing was done." >&2
      return 1
    fi
    case " $SAT_PROTECTED " in *" $item "*) ;; *) SAT_PROTECTED="$SAT_PROTECTED $item" ;; esac
  done
  set +f
  SAT_PROTECTED=${SAT_PROTECTED# }
}

sat_is_protected() { # UDID (any case) -> 0 when protected
  local u
  u=$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')
  case " $SAT_PROTECTED " in *" $u "*) return 0 ;; esac
  return 1
}

sat_job_prefix() { # prints JOB_SIM_PREFIX after a check; returns 1 when it is unsafe
  local p=${JOB_SIM_PREFIX-job-sim-}
  if ! [[ $p =~ ^[A-Za-z0-9._-]{3,30}$ ]]; then
    echo "$SAT_ME: JOB_SIM_PREFIX '$p' must be 3-30 letters, digits, '.', '_' or '-'. Nothing was done." >&2
    return 1
  fi
  printf '%s' "$p"
}

sat_isnum() { case $1 in '' | *[!0-9]*) return 1 ;; esac; }

sat_ram_gb() { # whole GB of RAM, 0 when unknown
  local b
  b=$("$SAT_SYSCTL" -n hw.memsize 2>/dev/null)
  sat_isnum "$b" || b=0
  echo $((b / 1073741824))
}

# Swap in use, in bytes, from what `sysctl -n vm.swapusage` prints ("total = 2048.00M  used =
# 512.25M  free = 1535.75M  (encrypted)"). Prints nothing for any other text: the caller
# then shows it as unknown. health-check and heavy-slot show it, but it does not count:
# macOS keeps swap long after the pressure has passed.
sat_swap_used() { # text
  printf '%s\n' "$1" | LC_ALL=C awk '$4 == "used" && $6 ~ /^[0-9]+(\.[0-9]+)?M$/ { sub(/M$/, "", $6); printf "%.0f", $6 * 1048576 }'
}

# The most parallel test runners for one test run: TEST_WORKERS_MAX (1 to 4),
# or by RAM: 1 below 32 GB (each runner is a booted simulator clone), else 2.
# (2 halved a 69-minute suite on a 64 GB Mac; more is untested, so set it
# yourself.) The build lock and test-change use the same number. Prints it; a
# bad value stops the script (exit 64): use it as
#   WORKERS=$(sat_test_workers) || exit 64
sat_test_workers() {
  local w=${TEST_WORKERS_MAX:-}
  if [ -z "$w" ]; then
    w=2
    [ "$(sat_ram_gb)" -ge 32 ] || w=1
  fi
  case $w in
    1 | 2 | 3 | 4) printf '%s' "$w" ;;
    *) sat_bad "TEST_WORKERS_MAX must be 1, 2, 3 or 4, not '$w'" ;;
  esac
}

# 0 when a call of xcodebuild only asks for information, or does a job that is
# not a build (-list, -version, -showBuildSettings, ...). Such a call needs no
# build slot, and health-check does not count it as a build.
sat_xcodebuild_asks() { # the arguments of xcodebuild
  local a
  for a in "$@"; do
    case $a in
      -list | -showsdks | -version | -showBuildSettings | -showdestinations | -showTestPlans | \
        -help | -h | --help | -usage | -license | -checkFirstLaunchStatus | -runFirstLaunch | -find | -find-* | \
        -importLocalizations | -exportArchive | -exportNotarizedApp | \
        -downloadPlatform | -downloadAllPlatforms | -resolvePackageDependencies)
        return 0 ;;
    esac
  done
  return 1
}

# Locks an open file descriptor with flock(2), through Python's fcntl module
# (it works on every supported macOS; /usr/bin/lockf has no fd form on older
# ones). The lock belongs to the open file, so the caller and every child that
# inherits the descriptor hold it; it frees when the last of them closes it.
# Returns 0 locked, 75 held by someone else, 69 when it cannot lock at all.
sat_flock() { # fd
  python3 -c 'import errno, fcntl, sys
try:
    fcntl.flock(int(sys.argv[1]), fcntl.LOCK_EX | fcntl.LOCK_NB)
except OSError as e:
    sys.exit(75 if e.errno in (errno.EWOULDBLOCK, errno.EAGAIN) else 69)
except Exception:
    sys.exit(69)' "$1" 2>/dev/null
  case $? in 0) return 0 ;; 75) return 75 ;; *) return 69 ;; esac
}

# Why the automatic cleanup cleans no build folder in a shared build folder, on stdout; nothing
# for a folder in which it does (satlib.root_trouble). With "unmarked": without the look for the
# file .satellites-root (asked before Satellites writes that file: when setup adopts a folder for
# the automatic cleanup, and when setup, build-folder or test-change makes the folder; so no
# folder inside a git checkout gets it), and for a folder that is not there yet by its place
# alone (setup, before it makes one). With "plain": for a folder at a fixed
# place (the folders of the simulators), only that it is a real folder of yours at which no other
# disk is mounted (satlib.side_way). With "xcode": for Xcode's own DerivedData, also that it is
# no git checkout, and not inside one (satlib.cache_trouble). Returns 1 when it cannot look.
sat_root_trouble() { # folder [unmarked | plain | xcode]
  python3 -c 'import sys
sys.path.insert(0, sys.argv[1])
import satlib
a = sys.argv[2:]
print((satlib.side_way(a[0], True) if a[1:] == ["plain"] else satlib.cache_trouble(a[0]) if a[1:] == ["xcode"]
       else satlib.root_trouble(a[0], not a[1:])) or "", end="")' "$SAT_LIB" "$@"
}

# The shared build folder as the LaunchAgent of the automatic cleanup reads it: from its config
# file alone (the one that its file names), never from the variables of a shell. Prints nothing
# when that config does not load.
sat_agent_root() { # config-file
  env -i HOME="$HOME" PATH=/usr/bin:/bin:/usr/sbin:/sbin SATELLITES_CONFIG="$1" \
    /bin/bash -c '. "$1" && sat_load_config && sat_path DERIVED_DATA_ROOT "$HOME/.derived"' _ "$SAT_LIB/config.sh" 2>/dev/null
}

# A list of paths as the LaunchAgent of the automatic cleanup reads it: from its config file alone (the one that its
# file names), never from the variables of a shell, and entry by entry (sat_tilde_list). Prints nothing for a
# setting without a value, and when that config does not load.
sat_agent_list() { # config-file KEY
  env -i HOME="$HOME" PATH=/usr/bin:/bin:/usr/sbin:/sbin SATELLITES_CONFIG="$1" \
    /bin/bash -c '. "$1" && sat_load_config && sat_tilde_list "${!2:-}"' _ "$SAT_LIB/config.sh" "$2" 2>/dev/null
}

# The automatic cleanup that deletes, as its LaunchAgent is installed (satlib.cleanup_agent): two lines, the option
# for Xcode's caches of the job that launchd has loaded ("unknown" where launchctl does not show it), and the config
# file that this job reads. Nothing when no such LaunchAgent is installed. build-folder and status ask here.
sat_cleanup_agent() {
  python3 -c 'import sys
sys.path.insert(0, sys.argv[1])
import satlib
job = satlib.cleanup_agent()
if job:
    print(job[0] if job[3] else "unknown", job[1].get("SATELLITES_CONFIG", ""), sep="\n")' "$SAT_LIB" 2>/dev/null
}

# The build folder of the current folder (a checkout), in the shared build folder:
# <folder name>-<hash of the full path>, both without symlinks; a name that starts with a dot
# gets "_" in front (no cleanup looks at a hidden folder). Prints it. A shared build folder that
# is not there is made first, with its file .satellites-root, unless it is a folder that the
# cleanups take for no shared build folder (Xcode's own DerivedData, a broad folder, a folder
# inside a git checkout: sat_root_trouble).
sat_checkout_build_folder() { # who
  local shared here name why
  shared=$(sat_path DERIVED_DATA_ROOT "$HOME/.derived") || return 64
  if [ ! -d "$shared" ] && mkdir -p "$shared" && why=$(sat_root_trouble "$shared" unmarked) && [ -z "$why" ]; then
    echo "made by satellites $1; satellites cleanup may suggest deleting idle build folders in here" >"$shared/.satellites-root"
  fi
  here=$(pwd -P) && name=${here##*/}
  case $name in .*) name=_$name ;; esac
  printf '%s' "$shared/$name-$(printf '%s\n' "$here" | shasum -a 256 | cut -c1-8)"
}

# A build folder that Satellites hands to xcodebuild, and its lock. With `who` (build-folder,
# test-change) the folder is made when it is missing, and while it holds nothing it gets the
# origin file .satellites-build, which names it (satlib.write_build_mark): everything that it
# holds later was written after that, so the automatic cleanup may delete the build output in
# it, by its place (scripts/auto-cleanup). A folder that holds something already never gets the file, and a
# file of that name that is there is never written again: whatever it holds, it is not ours.
# Without `who` (the xcodebuild of the build lock, a folder that test-change was given) nothing
# is made or written: a folder that you name yourself stays yours.
# A folder with its origin file is then locked: a shared lock (flock) on the folder itself, on
# fd 20 of this shell, which every command that this shell starts or becomes inherits. The
# cleanup deletes in a folder only when it gets that lock alone; while it holds the lock (it looks
# at the folder, and moves its build output away), this waits, at most a minute. Before each wait the file
# gets the date of now: the folder counts as just used, also for the round that holds the lock
# (it reads the date again before and after it moves the build output away) and after a caller that drops the
# lock (build-folder).
# Returns 0: its origin file is there, and it is locked. 1: it has none. 75: no lock in that
# minute. With 1 and 75 nothing is held, and the caller goes on all the same.
sat_build_folder() { # folder [who]
  local n=0 rc
  while [ "$n" -lt 120 ]; do
    [ -z "${2:-}" ] || mkdir -p "$1" 2>/dev/null
    [ -d "$1" ] && [ ! -L "$1" ] || return 1
    { exec 20<"$1"; } 2>/dev/null || return 1
    python3 -c 'import errno, fcntl, os, sys
sys.path.insert(0, sys.argv[1])
import satlib
path, who = sys.argv[2:4]
def used():  # the date of now for the origin file of the folder -> False when the folder has none of its own
    if not satlib.build_marked(20):
        return False
    try:
        os.utime(satlib.BUILD_MARK, dir_fd=20)
    except OSError:
        pass
    return True
try:
    used()  # before the lock: a round that holds it reads this date again before it moves the folder away
    fcntl.flock(20, fcntl.LOCK_SH | fcntl.LOCK_NB)
    there, held = os.lstat(path), os.fstat(20)
except OSError as e:
    sys.exit(75 if e.errno in (errno.EWOULDBLOCK, errno.EAGAIN, errno.ENOENT) else 69)
if (there.st_dev, there.st_ino) != (held.st_dev, held.st_ino):
    sys.exit(75)  # the folder was moved away meanwhile: once more, with a new one
if who and not os.listdir(20):  # empty: marked now
    try:
        satlib.write_build_mark(20, who)
    except (FileNotFoundError, FileExistsError):
        sys.exit(75)  # two builds made the file at the same moment: once more
sys.exit(0 if used() else 1)' "$SAT_LIB" "$1" "${2:-}" 2>/dev/null
    rc=$?
    [ "$rc" -ne 0 ] || return 0
    exec 20<&-
    [ "$rc" -eq 75 ] || return 1
    n=$((n + 1))
    sleep 0.5
  done
  return 75
}

sat_flock_ok() { # 0 when locks work here (python3 with fcntl.flock)
  local f rc
  f=$(mktemp "${TMPDIR:-/tmp}/satellites-lock.XXXXXX") || return 1
  exec 15>>"$f" || { rm -f "$f"; return 1; }
  sat_flock 15
  rc=$?
  exec 15>&-
  rm -f "$f"
  [ "$rc" -eq 0 ]
}

# Runs a command with a time limit, in its own process group. At the limit the
# group gets TERM, then KILL after the grace (exit 124). TERM, INT and HUP to
# this helper do the same (exit 128 + the signal); a HUP that was ignored when
# the script started (under nohup) stays ignored. Input and output pass
# through. With --job LABEL the group is registered under SATELLITES_JOB_ID (a
# new job id when there is none), like capped-run does: an outer capped-run or
# job-sim then counts its memory and stops it, and memguard may act on it. A
# registered group is waited for as a whole: when the command ends, the helper
# waits (within the same time limit) until every other process of its group,
# and of the groups registered inside it, has ended, and only then removes the
# registration. So work that the command left running stays counted. A group
# that cannot be registered does not run: exit 125 (before the start when the
# folder of the records cannot be written; else the command is stopped at once).
# While the file that SATELLITES_SLOT_WAIT names exists, the time limit does not
# run: the build lock makes that file while its xcodebuild waits for a build
# slot, and removes it when the slot is there (test-change names one for each
# of its steps). That wait has a limit of its own, BUILD_LOCK_WAIT_MAX.
sat_timeout() { # [--job LABEL] secs command...
  local label=""
  if [ "${1:-}" = --job ]; then label=$2 && shift 2; fi
  python3 -c 'import os, subprocess, sys, time
sys.path.insert(0, sys.argv[1])
import satlib
label, secs, cmd = sys.argv[2], float(sys.argv[3]), sys.argv[4:]
stopping = []
satlib.catch_stop_signals(lambda signum, _frame: stopping.append(signum))
grace = satlib.inner_grace(10.0)
job = satlib.job_id() if label else ""
satlib.PRUNE_STALE = True  # a wrapper may remove records that are proven stale; a report never does
no_record = "cannot record the process group of {} ({}), so no outer wrapper and no memory guard could count or stop it"
if job:
    try:
        satlib.groups_ready()
    except OSError as e:
        print(no_record.format(cmd[0], e) + "; nothing ran", file=sys.stderr)
        sys.exit(125)
try:
    p = subprocess.Popen(cmd, start_new_session=True, pass_fds=satlib.lock_fds())
except OSError as e:
    print(f"cannot run {cmd[0]}: {e}", file=sys.stderr)
    sys.exit(127)
if job:
    try:
        satlib.register_group(p.pid, label, job)
    except OSError as e:
        print(no_record.format(cmd[0], e) + "; stopping it", file=sys.stderr)
        satlib.end_groups({p.pid: None}, grace, p)
        p.wait()
        sys.exit(125)

def group_left():
    """True while the command, or (with --job) a process of its group or of a group registered inside it, runs."""
    if not satlib.child_ended(p):
        return True
    if not job:
        return False
    try:
        return satlib.group_alive(p.pid) or bool(satlib.live_job_groups(job))
    except OSError:
        return True

deadline, rc, delay, noted = time.monotonic() + secs, None, 0.01, None
waits = os.environ.get("SATELLITES_SLOT_WAIT", "")
try:
    # The command is not reaped until its registration is gone: until then its group id stays ours.
    while group_left():
        if waits and os.path.exists(waits):
            deadline = time.monotonic() + secs  # it waits for a build slot: the limit starts when it has one
        if noted is None and satlib.child_ended(p):
            noted = time.monotonic()
        elif noted and time.monotonic() - noted > 30:
            print(f"{cmd[0]} ended; waiting for what it left running in its group (the time limit of "
                  f"{secs:g}s still applies)", file=sys.stderr)
            noted = 0.0
        if stopping or time.monotonic() > deadline:
            ended = satlib.child_ended(p)
            groups = {} if p.returncode is not None else {p.pid: None}
            if job:
                try:
                    groups.update(satlib.subtree_proofs(job))  # each with the record that proves it now
                except OSError:
                    pass
            satlib.end_groups(groups, grace, p)
            if stopping:
                rc = 128 + stopping[0]
            else:
                what = f"what {cmd[0]} left running" if ended else cmd[0]
                print(f"time limit of {secs:g}s: stopped {what}", file=sys.stderr)
                rc = 124
            break
        time.sleep(max(0.0, min(delay, deadline - time.monotonic())))  # one look exactly at the time limit
        delay = min(delay * 2, 0.2)
finally:
    if job:
        satlib.unregister_group(p.pid)
    code = p.wait()
sys.exit(rc if rc is not None else 128 - code if code < 0 else code)' "$SAT_LIB" "$label" "$@"
}

# The simulator name from its device.plist (default device set), or "".
sat_sim_name() { # UDID
  local f="$HOME/Library/Developer/CoreSimulator/Devices/$1/device.plist"
  [ -f "$f" ] || return 0
  /usr/bin/plutil -extract name raw -o - "$f" 2>/dev/null
}

# The name that job-sim recorded when it created this simulator, or "" when
# Satellites did not create it (no ownership record).
sat_sim_record_name() { # UDID (upper case)
  local f="$SAT_STATE/sims/$1"
  [ -f "$f" ] && [ ! -L "$f" ] || return 0
  sed -n 's/^name=//p' "$f" | head -1
}

# Logs (satlib.py has the same rule): a log that Satellites makes starts with
# SAT_LOG_HEAD. Over the limit it moves to <file>.1, but only when Satellites
# made it and <file>.1 is missing or made by Satellites too: a rotation never
# replaces a file that Satellites did not make (such a log just grows).
SAT_LOG_HEAD="# Satellites log file. Satellites may move it to <name>.1 when it is large."
sat_log_ours() { [ -f "$1" ] && [ ! -L "$1" ] && [ "$(head -1 "$1" 2>/dev/null)" = "$SAT_LOG_HEAD" ]; }
sat_log_prepare() { # file limit-bytes -> the file is there and may be appended to
  local f=$1
  mkdir -p "${f%/*}" || return 1
  if [ -f "$f" ] && [ "$(stat -f %z "$f")" -gt "$2" ] && sat_log_ours "$f" &&
    { { [ ! -e "$f.1" ] && [ ! -L "$f.1" ]; } || sat_log_ours "$f.1"; }; then
    mv -f "$f" "$f.1"
  fi
  [ -e "$f" ] || [ -L "$f" ] || (set -C && echo "$SAT_LOG_HEAD" >"$f") 2>/dev/null
  return 0
}

# For a script that a LaunchAgent runs (satlib.py has the same rule, rotate_stderr): launchd
# sends its error output to ~/Library/Logs/satellites/<name>.err (the plist names that file),
# and nothing else ever shortens it. When stderr is that file: an empty one gets SAT_LOG_HEAD,
# and one over the limit moves to <file>.1 under the rule above; a new file then takes its
# place as stderr. Any other stderr is left alone. Call it before the settings are read: a
# setting that stops the script writes one line on every start.
sat_err_rotate() { # name limit-bytes
  local f=$HOME/Library/Logs/satellites/$1.err
  [ -f "$f" ] && [ ! -L "$f" ] || return 0
  # Is stderr that file? (/dev/fd/2 shows the file's own number, size and date, but not its disk,
  # so `-ef` does not answer this.)
  [ "$(stat -f '%i %z %m' "$f" 2>/dev/null)" = "$(stat -L -f '%i %z %m' /dev/fd/9 9>&2 2>/dev/null)" ] || return 0
  if [ ! -s "$f" ]; then
    echo "$SAT_LOG_HEAD" >&2
  elif [ "$(stat -f %z "$f")" -gt "$2" ] && sat_log_ours "$f" &&
    { { [ ! -e "$f.1" ] && [ ! -L "$f.1" ]; } || sat_log_ours "$f.1"; }; then
    mv -f "$f" "$f.1" && exec 2>>"$f" && echo "$SAT_LOG_HEAD" >&2
  fi
  return 0
}

# Prints the comment block at the top of a script (its help), without "# ".
sat_help() { # file
  awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$1"
}
