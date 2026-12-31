"""Shared code for the Satellites Python scripts. Standard library only, Python 3.9+.

- load_config(): reads ~/.config/satellites/config as data (never runs it).
- protected_sims(), job_prefix(), number(): validated settings. A bad value
  stops the script (exit 64) instead of switching a safety rule off.
- processes(), groups_footprint_mb(): process facts from libproc, without
  spawning `top` or `ps` (one full sample costs a few milliseconds).
- job_id(), register_group() and friends: the process groups that Satellites
  wrappers started, each with the job it belongs to. memguard and the wrappers
  stop only those groups, and only while the record proves that the group is
  still the same one (subtree_proofs, end_groups). A wrapper that cannot read
  the records stops what its command started instead (end_started).
- write_sim_record() and friends: the simulators that job-sim created. Only
  recorded simulators are ever slimmed, or deleted by job-sim.
- quiet_since(), InUse: the idle and in-use checks of dev-cleanup's report, also
  used by `job-sim delete`.
- move_to_trash(): every folder that a person deletes with a Satellites command goes to the
  user's Trash. (Only auto-cleanup removes folders for good: fixed parts of a build folder
  that Satellites made, of one in a folder that the person listed, or on its second opt-in of
  a folder of Xcode. Never the folder itself.)
- build_marked(), root_trouble(): the two files that prove which build folders Satellites made.
- build_root_trouble(), build_roots(): the same care for a folder that the person listed, with build folders
  that Satellites did not make (AUTO_CLEANUP_BUILD_ROOTS).
- git_name(), checkout_above(): the look at names that tells git data in what a cleanup would
  delete or offer, and above it. No answer of git decides either.
- xcode_folder(), cache_trouble(): the same for Xcode's own DerivedData.
- git(), checkout_look(): one look at a linked git worktree, for both lists of them (the
  inventory of auto-cleanup, the worktrees of dev-cleanup's report): what it holds, as yes, no
  or unknown. Nothing here removes a checkout.
- broad_reason(), log_open(), rotate_stderr(): folders that are never a root;
  logs that are rotated only when Satellites made them.
"""

from __future__ import annotations

import ctypes
import errno
import fcntl
import math
import os
import plistlib
import re
import secrets
import shutil
import signal
import stat
import subprocess
import sys
import time
import unicodedata

UUID_RE = re.compile(r"^[0-9A-F]{8}-([0-9A-F]{4}-){3}[0-9A-F]{12}$")
# Every setting that may stand in the config file. config.sh holds the same list (SAT_KEYS).
KEYS = frozenset("""
    PROTECTED_SIMS JOB_SIM_PREFIX JOB_SIM_RUNTIME JOB_SIM_DEVICE_TYPE JOB_SIM_TIMEOUT JOB_SIM_TIME_LIMIT
    JOB_SIM_GRACE JOB_SIM_SLIM JOB_SIM_SLIM_EXCEPT JOB_SIM_SLIM_KEEP JOB_SIM_SLIM_TIMEOUT SIMSLIM_BIN BUILD_LOCK
    BUILD_LOCK_SLOTS BUILD_LOCK_WAIT_MAX BUILD_LOCK_DIR TEST_WORKERS_MAX XCODEBUILD_REAL HEAVY_MIN HEAVY_MAX HEAVY_GAP
    HEAVY_MEM_DIVISOR HEAVY_MIN_FREE_GB HEAVY_WAIT_MAX HEAVY_DIR DERIVED_DATA_ROOT CLEANUP_DERIVED_ROOTS CLEANUP_RESULT_ROOTS
    CLEANUP_REPOS CLEANUP_TRACE_ROOTS CLEANUP_TRACE_IDLE_DAYS
    CLEANUP_DERIVED_IDLE_HOURS CLEANUP_SHARED_DERIVED_IDLE_HOURS CLEANUP_RESULTS_IDLE_DAYS CLEANUP_CLONE_IDLE_HOURS
    CLEANUP_SIM_IDLE_DAYS CLEANUP_WORKTREE_IDLE_DAYS CLEANUP_BUDGET_SECS AUTO_CLEANUP_WORKTREE_REPOS AUTO_CLEANUP_BUILD_ROOTS KEEP_FREE_GB
    MEMGUARD_LIMIT_MB MEMGUARD_GROUP_MIN_MB
    MEMGUARD_COMP_MB MEMGUARD_INTERVAL MEMGUARD_COOLDOWN MEMGUARD_PROTECT_NAMES MEMGUARD_ALERT_CMD MEMGUARD_OFF_FILE
    MEMGUARD_LOG HEALTH_WAIT_LOAD HEALTH_STOP_LOAD HEALTH_LOW_FREE_GB HEALTH_STOP_FREE_GB LOAD_LOG_THRESHOLD LOAD_LOG_FILE
    HIDDEN_SPACE_TOOL_SECS
    ACTIVE_WORK_PROCESSES ACTIVE_WORK_BLOCK_ON_BOOTED TEST_CHANGE_WORKSPACE TEST_CHANGE_PROJECT TEST_CHANGE_SCHEME
    TEST_CHANGE_FAST_PLAN TEST_CHANGE_FULL_PLAN TEST_CHANGE_TARGET TEST_CHANGE_BUILD_TIMEOUT TEST_CHANGE_TEST_TIMEOUT
""".split())
HOME = os.path.expanduser("~")


def tilde(value):
    """A leading "~/" (or a lone "~") becomes the home folder."""
    return HOME + value[1:] if value == "~" or value.startswith("~/") else value


CONFIG = tilde(os.environ.get("SATELLITES_CONFIG") or os.path.join(HOME, ".config", "satellites", "config"))
STATE = tilde(os.environ.get("SATELLITES_STATE_DIR") or os.path.join(HOME, ".cache", "satellites"))
GROUPS_DIR = os.path.join(STATE, "groups")
SIMS_DIR = os.path.join(STATE, "sims")
JOB_RE = re.compile(r"^[A-Za-z0-9_-]{1,40}(\.[A-Za-z0-9_-]{1,40}){0,15}$")
DEVICES = os.path.join(HOME, "Library", "Developer", "CoreSimulator", "Devices")
HEAVY_SLOT_FD = 19
# The name that this script's messages start with. A script that runs under another command name
# (dev-cleanup is `satellites cleanup`) sets it after the import.
ME = os.path.basename(sys.argv[0]) if sys.argv and sys.argv[0] not in ("", "-", "-c") else "satellites"


def bad_setting(msg):
    print(f"{ME}: {msg}. Nothing was done.", file=sys.stderr)
    raise SystemExit(64)


def check_paths():
    """The config file and the state folder must be absolute paths: a relative one would follow the
    current folder, and with it the protected simulators and the records. Exit 64 otherwise."""
    for key, value in (("SATELLITES_CONFIG", CONFIG), ("SATELLITES_STATE_DIR", STATE)):
        if not os.path.isabs(value):
            bad_setting(f"{key} must be an absolute path (or start with ~/), not '{value}'")


def wants_help(argv):
    """True when the options hold -h or --help. What follows "--" belongs to a command, not to the script."""
    for a in argv:
        if a == "--":
            return False
        if a in ("-h", "--help"):
            return True
    return False


def parse_value(value, key):
    """One config value: surrounding spaces, quotes and a trailing ' # comment' removed; "~/" expanded.
    An unquoted value that is only a comment is empty. Raises ValueError for a quote that is not closed,
    and for text after the closing quote that is not a ' # comment': that text would be lost without a
    word (key: the setting's name, for the message)."""
    value = value.strip()
    if value[:1] in ("'", '"'):
        end = value.find(value[0], 1)
        if end < 0:
            raise ValueError("a quote is not closed (keep each value on one line)")
        rest = value[end + 1:]
        if rest and not re.match(r"\s+#", rest):
            raise ValueError(f"{key} has text after its closing quote ({rest[:40]}), which would be lost; "
                             "put the whole value inside one pair of quotes, or use no quotes")
        return tilde(value[1:end])
    if value.startswith("#"):
        return ""
    return tilde(re.split(r"\s#", value, maxsplit=1)[0].strip())


# The PROTECTED_SIMS of the environment when this process started, before the config file joined it.
_START_PROTECTED = os.environ.get("PROTECTED_SIMS", "")
# A command that deletes for a round of the automatic cleanup (SATELLITES_NEED_CONFIG) runs only with the config
# file that the round saw: without it, nothing says which simulators are protected.
_config_seen = bool(os.environ.get("SATELLITES_NEED_CONFIG"))


def broken_link(path):
    """The first symlink on the way to path (path itself, or a folder above it) that points to
    nothing, or None."""
    while True:
        if os.path.islink(path) and not os.path.exists(path):
            return path
        up = os.path.dirname(path)
        if up == path:
            return None
        path = up


def read_config():
    """[(key, value)] of the config file; [] when there is none. Raises ValueError when the file
    exists but cannot be read, when it (or a folder above it) is a symlink that points to nothing
    (that config may hold protections: keep everything), when it holds a line that is not
    KEY=value (a list pasted over several lines must not lose its other lines without a word),
    when a key is not a setting (KEYS): a typo, or small letters, must not switch a rule off, or
    when a key stands on two lines: the first one must not win without a word. (Two
    PROTECTED_SIMS lines are joined instead, like the environment and the file.)"""
    try:
        with open(CONFIG, encoding="utf-8") as f:
            text = f.read()
    except FileNotFoundError:
        broken = broken_link(CONFIG)
        if broken:
            raise ValueError(f"{broken} is a symlink to something that is not there, so the config cannot be read")
        if _config_seen:
            raise ValueError(f"{CONFIG} was there and is gone now")
        return []
    except (OSError, ValueError) as e:
        raise ValueError(f"{CONFIG} cannot be read ({e})")
    pairs, seen = [], {}
    for n, line in enumerate(text.split("\n"), 1):
        line = line.rstrip("\r").strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[7:].lstrip()
        key, sep, value = line.partition("=")
        if not sep:
            raise ValueError(f"line {n} of {CONFIG} is not KEY=value (keep each value on one line)")
        key = key.strip()
        if key not in KEYS:
            raise ValueError(f"line {n} of {CONFIG}: '{key}' is not a Satellites setting (the settings are in "
                             "scripts/config.example and in each script's --help; they are in capital letters)")
        if key in seen and key != "PROTECTED_SIMS":  # PROTECTED_SIMS has no winner: its lines are joined
            raise ValueError(f"line {n} of {CONFIG} sets {key} again (line {seen[key]} sets it too); keep one of "
                             "the two lines")
        seen[key] = n
        try:
            # Nothing of a value may be dropped: PROTECTED_SIMS="A","B" stops, it never means only A.
            pairs.append((key, parse_value(value, key)))
        except ValueError as e:
            raise ValueError(f"line {n} of {CONFIG}: {e}")
    return pairs


def load_config():
    """Put KEY=value lines of the config file into os.environ. The environment wins,
    except for PROTECTED_SIMS: the lists from both places are joined, so an empty
    variable can never switch the protection off. A setting without a value (KEY=)
    keeps its default. A file that exists but cannot be read, a bad line, or a config
    or state path that is not absolute stops the script (exit 64)."""
    global _config_seen
    check_paths()
    try:
        pairs = read_config()
    except ValueError as e:
        bad_setting(str(e))
    _config_seen = _config_seen or os.path.exists(CONFIG)
    for key, value in pairs:
        if not value:
            continue
        if key == "PROTECTED_SIMS":
            os.environ[key] = ",".join(p for p in (os.environ.get(key, ""), value) if p)
        else:
            os.environ.setdefault(key, value)


def yes(key, default=False):
    """A yes/no setting: 1, true or yes is True and 0, false or no is False, in any letter
    case; unset or empty is the default. Any other value stops the script (exit 64): a value
    that cannot be read is never a "no". config.sh has the same rule (sat_yesno)."""
    raw = os.environ.get(key, "").strip()
    if raw.lower() in ("1", "true", "yes"):
        return True
    if raw.lower() in ("0", "false", "no"):
        return False
    if raw:
        bad_setting(f"{key} must be 1 or 0 (true or false, yes or no), not '{raw}'")
    return default


def path_setting(key, default=""):
    """A path setting with "~/" expanded and without a slash at its end; "" when unset and no
    default. Relative: exit 64."""
    value = tilde((os.environ.get(key) or default).strip())
    if value and not os.path.isabs(value):
        bad_setting(f"{key} must be an absolute path (or start with ~/), not '{value}'")
    return value.rstrip("/") or value[:1]


def path_list(key, default=""):
    """A comma-separated list of path settings, each checked like path_setting."""
    out = []
    for item in (os.environ.get(key) or default).split(","):
        item = tilde(item.strip())
        if item and not os.path.isabs(item):
            bad_setting(f"{key} entry '{item}' must be an absolute path (or start with ~/)")
        if item:
            out.append(item)
    return out


def parse_protected(value):
    """The UDIDs of a PROTECTED_SIMS value, upper case: separated by commas and/or spaces, on one
    line. Raises ValueError for a line break or for an entry that is not one whole UDID."""
    if "\n" in value or "\r" in value:
        raise ValueError("PROTECTED_SIMS holds a line break; give the UDIDs on one line, separated by commas")
    found = set()
    for item in re.split(r"[,\s]+", value.upper()):
        if item and not UUID_RE.match(item):
            raise ValueError(f"PROTECTED_SIMS holds '{item}', which is not one whole simulator UDID")
        if item:
            found.add(item)
    return found


def protected_sims():
    """The protected UDIDs, upper case. A bad entry stops the script (exit 64)."""
    try:
        return parse_protected(os.environ.get("PROTECTED_SIMS", ""))
    except ValueError as e:
        bad_setting(f"{e} (fix {CONFIG} or the environment)")


def current_protected():
    """PROTECTED_SIMS read again now: the environment as this process got it, plus the config
    file as it is now. Raises ValueError when the file cannot be read or holds a bad line or entry."""
    values = [_START_PROTECTED] + [v for k, v in read_config() if k == "PROTECTED_SIMS"]
    return parse_protected(",".join(v for v in values if v))


def job_prefix():
    prefix = os.environ.get("JOB_SIM_PREFIX", "job-sim-")
    if not re.match(r"^[A-Za-z0-9._-]{3,30}$", prefix):
        bad_setting(f"JOB_SIM_PREFIX '{prefix}' must be 3-30 letters, digits, '.', '_' or '-'")
    return prefix


def number(key, default, minimum=0.0, integer=False, allow_zero=False):
    """A setting that must be a finite number above `minimum` (and not 0, unless allowed)."""
    raw = os.environ.get(key, "")
    text = raw.strip() or str(default)
    try:
        value = float(text)
    except ValueError:
        bad_setting(f"{key} must be a number, not '{raw}'")
    if not math.isfinite(value) or value < minimum or (value == 0 and not allow_zero):
        bad_setting(f"{key} must be a finite number above {minimum:g}, not '{raw}'")
    if integer:
        if value != int(value):
            bad_setting(f"{key} must be a whole number, not '{raw}'")
        return int(value)
    return value


def refuse_root():
    if os.geteuid() == 0:
        print(f"{ME}: never run this as root", file=sys.stderr)
        raise SystemExit(64)


def install_root():
    """The folder that holds bin/ and scripts/ of this install: SATELLITES_ROOT, or the folder
    above this file's scripts folder. A Homebrew install is named by its stable opt path, never by
    the versioned Cellar path (setup does the same for the LaunchAgents)."""
    root = os.environ.get("SATELLITES_ROOT") or \
        os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__))))
    m = re.match(r"^(.*)/Cellar/satellites/[^/]+/libexec$", root)
    return f"{m.group(1)}/opt/satellites/libexec" if m else root


def satellites_command():
    """The absolute path of the `satellites` command of this install (bin/satellites next to the
    scripts folder), for the commands that Satellites prints: they work from a clone that is not
    in PATH, and after `brew upgrade`. "satellites" when there is no such file."""
    cmd = os.path.join(install_root(), "bin", "satellites")
    return cmd if os.path.isfile(cmd) and os.access(cmd, os.X_OK) else "satellites"


# ---------------------------------------------------------------- processes

class _BSDInfo(ctypes.Structure):
    _fields_ = [("flags", ctypes.c_uint32), ("status", ctypes.c_uint32), ("xstatus", ctypes.c_uint32),
                ("pid", ctypes.c_uint32), ("ppid", ctypes.c_uint32), ("uid", ctypes.c_uint32),
                ("gid", ctypes.c_uint32), ("ruid", ctypes.c_uint32), ("rgid", ctypes.c_uint32),
                ("svuid", ctypes.c_uint32), ("svgid", ctypes.c_uint32), ("rfu1", ctypes.c_uint32),
                ("comm", ctypes.c_char * 16), ("name", ctypes.c_char * 32), ("nfiles", ctypes.c_uint32),
                ("pgid", ctypes.c_uint32), ("pjobc", ctypes.c_uint32), ("tdev", ctypes.c_uint32),
                ("tpgid", ctypes.c_uint32), ("nice", ctypes.c_int32), ("start_sec", ctypes.c_uint64),
                ("start_usec", ctypes.c_uint64)]


class _RusageV0(ctypes.Structure):
    _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [(n, ctypes.c_uint64) for n in (
        "user_time", "system_time", "pkg_idle_wkups", "interrupt_wkups", "pageins", "wired_size",
        "resident_size", "phys_footprint", "proc_start_abstime", "proc_exit_abstime")]


_PROC_PIDTBSDINFO = 3
_SZOMB = 5
_lib = None


def _libproc():
    global _lib
    if _lib is None:
        _lib = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)
    return _lib


class Proc:
    __slots__ = ("pid", "ppid", "pgid", "uid", "name", "start", "mb", "zombie")

    def __init__(self, pid, ppid, pgid, uid, name, start, mb, zombie=False):
        self.pid, self.ppid, self.pgid, self.uid, self.name, self.start, self.mb = pid, ppid, pgid, uid, name, start, mb
        self.zombie = zombie

    def __repr__(self):
        return f"Proc({self.pid}, pgid {self.pgid}, {self.name}, {self.mb:.0f} MB)"


def proc_info(pid):
    """Proc for one pid (mb -1 when its memory cannot be read), or None when it is gone."""
    lib = _libproc()
    info = _BSDInfo()
    if lib.proc_pidinfo(pid, _PROC_PIDTBSDINFO, ctypes.c_uint64(0), ctypes.byref(info),
                        ctypes.sizeof(info)) != ctypes.sizeof(info):
        return None
    zombie = info.status == _SZOMB
    ru = _RusageV0()
    if zombie:
        mb = 0.0  # a zombie holds no memory
    elif lib.proc_pid_rusage(pid, 0, ctypes.byref(ru)) == 0:
        mb = ru.phys_footprint / 1048576
    elif ctypes.get_errno() == errno.ESRCH:
        return None  # it ended between the two reads
    else:
        mb = -1.0
    name = (info.name or info.comm).decode("utf-8", "replace")
    return Proc(pid, info.ppid, info.pgid, info.uid, name, (info.start_sec, info.start_usec), mb, zombie)


def processes(uid=None):
    """Every process (of one uid, if given). Raises OSError when the list cannot be read."""
    lib = _libproc()
    n = lib.proc_listallpids(None, 0)
    if n <= 0:
        raise OSError("proc_listallpids failed")
    buf = (ctypes.c_int * (n + 256))()
    n = lib.proc_listallpids(buf, ctypes.sizeof(buf))
    if n <= 0:
        raise OSError("proc_listallpids failed")
    out = []
    for pid in buf[:n]:
        p = proc_info(pid) if pid > 0 else None
        if p is not None and (uid is None or p.uid == uid):
            out.append(p)
    return out


def groups_footprint_mb(pgids, procs=None):
    """Memory (physical footprint) of every process in these groups, in MB, from one
    snapshot (taken now unless given). Raises OSError when the memory of a live
    member cannot be read: a limit that cannot be checked must not read as 0."""
    total = 0.0
    for p in processes(os.getuid()) if procs is None else procs:
        if p.pgid in pgids:
            if p.mb < 0:
                raise OSError(f"the memory of pid {p.pid} ({p.name}) cannot be read")
            total += p.mb
    return total


def sysctl_int(name, default=0):
    """An integer sysctl value (sysctlbyname, no subprocess), or `default` when it cannot be read."""
    libc = ctypes.CDLL(None, use_errno=True)
    buf = ctypes.c_uint64(0)
    size = ctypes.c_size_t(ctypes.sizeof(buf))
    if libc.sysctlbyname(name.encode(), ctypes.byref(buf), ctypes.byref(size), None, ctypes.c_size_t(0)) != 0:
        return default
    return buf.value & (0xFFFFFFFF if size.value == 4 else 0xFFFFFFFFFFFFFFFF)


class _Timeval(ctypes.Structure):
    _fields_ = [("sec", ctypes.c_int64), ("usec", ctypes.c_int32)]


def boot_time():
    """When the Mac started (kern.boottime, whole seconds), or None when it cannot be read."""
    libc = ctypes.CDLL(None, use_errno=True)
    tv = _Timeval()
    size = ctypes.c_size_t(ctypes.sizeof(tv))
    if libc.sysctlbyname(b"kern.boottime", ctypes.byref(tv), ctypes.byref(size), None, ctypes.c_size_t(0)) != 0:
        return None
    return int(tv.sec) or None


def proc_args(pid):
    """The argument list of a process (KERN_PROCARGS2), or None when it cannot be read.

    The buffer holds argc, the executable path, NUL padding up to the next
    8-byte boundary, the argc arguments, then the environment. Exactly argc
    arguments are read from that boundary, so the environment is never read
    and empty arguments (an empty argv[0] too) are kept. A layout that does not
    match, or no arguments at all, gives None: callers must treat that as
    unknown, never as "names nothing"."""
    libc = ctypes.CDLL(None, use_errno=True)
    mib = (ctypes.c_int * 3)(1, 49, pid)  # CTL_KERN, KERN_PROCARGS2
    size = ctypes.c_size_t(0)
    if libc.sysctl(mib, 3, None, ctypes.byref(size), None, ctypes.c_size_t(0)) != 0 or size.value < 4:
        return None
    buf = ctypes.create_string_buffer(size.value)
    if libc.sysctl(mib, 3, buf, ctypes.byref(size), None, ctypes.c_size_t(0)) != 0:
        return None
    raw = buf.raw[:size.value]
    argc = int.from_bytes(raw[:4], sys.byteorder)
    end = raw.find(b"\0", 4)  # the end of the executable path
    if end < 0 or argc <= 0:
        return None
    start = 4 + ((end - 4 + 1 + 7) & ~7)
    if raw[end:start].strip(b"\0"):
        return None
    parts = raw[start:].split(b"\0", argc)
    if len(parts) <= argc:
        return None  # fewer than argc complete arguments
    return [p.decode("utf-8", "replace") for p in parts[:argc]]


def lock_fds():
    """Lock descriptors that a child must keep (the heavy-slot slot), if this process holds one."""
    if os.environ.get("HEAVY_SLOT_HELD"):
        try:
            os.fstat(HEAVY_SLOT_FD)
            return [HEAVY_SLOT_FD]
        except OSError:
            pass
    return []


def catch_stop_signals(handler):
    """Install `handler` for the signals that end a wrapper's job: TERM, INT and HUP. A hangup
    that was ignored when the wrapper started stays ignored (nohup, or a launcher that starts
    the job in the background): the job must outlive the terminal that started it. The command
    inherits the ignored hangup too."""
    for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        if sig == signal.SIGHUP and signal.getsignal(sig) == signal.SIG_IGN:
            continue
        signal.signal(sig, handler)


# ---------------------------------------------------------------- jobs and registered process groups
#
# A job id is a path: the outermost wrapper (capped-run or job-sim) makes a
# random id, and each wrapper inside it adds a part ("a1b2c3.d4e5f6"). The
# first part is the job. A wrapper's subtree is its own id and every id below
# it. SATELLITES_JOB_ID passes the id to the command; SATELLITES_GRACE passes a
# shorter grace, so an inner wrapper always ends before the outer one kills it.

def job_id():
    """This wrapper's own job id (inside the job it inherited, if any). Sets SATELLITES_JOB_ID.
    Each part has 64 random bits, so two jobs never share an id by chance."""
    parent = os.environ.get("SATELLITES_JOB_ID", "")
    own = (parent + "." if JOB_RE.match(parent) and parent.count(".") < 15 else "") + secrets.token_hex(8)
    os.environ["SATELLITES_JOB_ID"] = own
    return own


def job_root(job):
    return job.split(".", 1)[0]


def in_subtree(job, top):
    return job == top or job.startswith(top + ".")


def inner_grace(grace):
    """The grace for this wrapper (never longer than the one it inherited); sets a shorter one for the command."""
    try:
        inherited = float(os.environ.get("SATELLITES_GRACE", ""))
    except ValueError:
        inherited = None
    if inherited is not None and math.isfinite(inherited) and inherited >= 0:
        grace = min(grace, inherited)
    os.environ["SATELLITES_GRACE"] = f"{grace / 2:g}"
    return grace


def new_file(folder, stem):
    """Make a new file "<stem>.<random part>" in a folder, and open it for writing. It is made
    exclusively (O_EXCL): a file that is there under that name is never opened, emptied or
    replaced, and a symlink there is never followed. -> (file object, path). The caller owns
    the file: it may write it, rename it, and remove it."""
    for _ in range(20):
        path = os.path.join(folder, f"{stem}.{secrets.token_hex(4)}")
        try:
            fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        except FileExistsError:
            continue  # someone's file: another name
        return os.fdopen(fd, "w", encoding="utf-8"), path
    raise OSError(errno.EEXIST, "no free name for a new file", os.path.join(folder, stem))


def groups_ready():
    """Make the folder of the group records, and write and remove one file there: the proof that
    a record can be written now. Raises OSError otherwise. A wrapper calls this before it starts
    its command: a command whose process group cannot be recorded must not run at all. The
    probe is a new file of its own (new_file): it never touches a file that is there."""
    os.makedirs(STATE, mode=0o700, exist_ok=True)
    os.makedirs(GROUPS_DIR, mode=0o700, exist_ok=True)
    f, probe = new_file(GROUPS_DIR, f".probe.{os.getpid()}")
    f.close()
    os.remove(probe)


def register_group(pgid, label, job):
    """Record that a Satellites wrapper started this process group for this job: the start
    time of its leader (the process whose pid is the group id), the boot time, and the
    wrapper itself (its pid and start time). The wrapper must not reap the leader before it
    removes this record (unregister_group): while the record and the wrapper are there, the
    leader's pid, and so the group id, cannot belong to anyone else. -> True when recorded;
    False when the leader has ended already (nothing is left to record). Raises OSError when
    the record cannot be written: the caller must stop the group then, because no outer
    wrapper and no memory guard could count or stop it."""
    p = proc_info(pgid)
    me = proc_info(os.getpid())
    if p is None:
        return False
    owner = f"{me.pid}:{me.start[0]}.{me.start[1]}" if me else "-"
    os.makedirs(STATE, mode=0o700, exist_ok=True)
    os.makedirs(GROUPS_DIR, mode=0o700, exist_ok=True)
    f, tmp = new_file(GROUPS_DIR, f".{pgid}.{os.getpid()}")
    with f:
        f.write(f"{p.start[0]} {p.start[1]} {boot_time() or '?'} {job} {owner} "
                f"{re.sub(r'[^A-Za-z0-9._ -]', '_', label)[:80]}\n")
    os.replace(tmp, os.path.join(GROUPS_DIR, str(pgid)))
    return True


def unregister_group(pgid):
    try:
        os.remove(os.path.join(GROUPS_DIR, str(pgid)))
    except OSError:
        pass


RECORD_MIN_AGE = 10.0  # seconds: a younger record may be newer than the process snapshot
BOOT_SLACK = 120  # seconds: kern.boottime moves a little when the clock is set
OWNER_RE = re.compile(r"^(\d+):(\d+\.\d+)$")
# A record, exactly as register_group writes it: one line, "<start sec> <start usec> <boot or ?> <job>
# <owner pid:start or -> <label>".
RECORD_RE = re.compile(r"(\d{1,20}) (\d{1,10}) (\d{1,20}|\?) (\S{1,700}) (\d{1,10}:\d{1,20}\.\d{1,10}|-) ([A-Za-z0-9._ -]{0,80})\n")
PGID_NAME_RE = re.compile(r"[1-9][0-9]{0,9}")
# A record that is proven stale is removed only by a command that may stop or delete (a wrapper, or
# memguard --apply), which sets this to True. A report (memguard without --apply, cleanup, job-sim reap,
# list or delete) never removes a file.
PRUNE_STALE = False


def _owner_alive(owner):
    """True while the wrapper that wrote a record still runs (same pid, same start time)."""
    m = OWNER_RE.match(owner or "")
    if not m:
        return False
    p = proc_info(int(m.group(1)))
    return p is not None and not p.zombie and f"{p.start[0]}.{p.start[1]}" == m.group(2)


def _records():
    """[(pgid, (sec, usec, boot, job, owner, label), record, ident, age)] for the files in GROUPS_DIR that
    are records in Satellites' own format: a regular file of this user, named by a process group id,
    that holds exactly one record line. Any other file there is skipped, and never removed. ident: the
    file's device, inode and modification time. Raises OSError when the folder, or a file in it, cannot be
    read: then the registered groups are unknown, never "none"."""
    try:
        names = os.listdir(GROUPS_DIR)
    except FileNotFoundError:
        if broken_link(GROUPS_DIR):
            raise OSError(errno.ENOENT, "it is a symlink to something that is not there", GROUPS_DIR)
        return []
    out, now = [], time.time()
    for name in names:
        if not PGID_NAME_RE.fullmatch(name):
            continue
        path = os.path.join(GROUPS_DIR, name)
        try:
            fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        except FileNotFoundError:
            continue  # removed since the listing
        except OSError as e:
            if e.errno == errno.ELOOP:
                continue  # a symlink: register_group never makes one
            raise
        try:
            st = os.fstat(fd)
            ours = stat.S_ISREG(st.st_mode) and st.st_uid == os.getuid() and st.st_size <= 4096
            data = os.read(fd, 4096) if ours else b""
        finally:
            os.close(fd)
        try:
            text = data.decode("ascii")
        except UnicodeDecodeError:
            continue
        m = RECORD_RE.fullmatch(text)
        if m and JOB_RE.match(m.group(4)):
            out.append((int(name), m.groups(), text.strip(), (st.st_dev, st.st_ino, st.st_mtime_ns), now - st.st_mtime))
    return out


def _prune(pgid, ident):
    """Remove one record that is proven stale: only when PRUNE_STALE is set (a report never removes a
    file), and only while the file is still the one that was read."""
    if not PRUNE_STALE:
        return
    path = os.path.join(GROUPS_DIR, str(pgid))
    try:
        st = os.lstat(path)
        if (st.st_dev, st.st_ino, st.st_mtime_ns) == ident:
            os.remove(path)
    except OSError:
        pass


def group_proofs(procs):
    """({pgid: (job, label, record)} proven, {pgid: (job, label, why)} unproven) for the registered
    groups that have live members (see group_records for what proves a group). `record` is the
    record's text: a group stays the same group only while its record is the same. A caller that
    signals a group reads this again right before the signal, and compares the record. Raises
    OSError when the records cannot be read."""
    by_pid = {p.pid: p for p in procs}
    members = {p.pgid for p in procs if not p.zombie}
    boot = boot_time()
    proven, unproven = {}, {}
    for pgid, (sec, usec, rec_boot, job, owner, label), record, ident, age in _records():
        leader = by_pid.get(pgid)  # live processes only: libproc does not list a zombie
        same_boot = boot is not None and rec_boot.isdigit() and abs(int(rec_boot) - boot) <= BOOT_SLACK
        if leader is not None and f"{leader.start[0]} {leader.start[1]}" != f"{sec} {usec}":
            if age > RECORD_MIN_AGE:
                _prune(pgid, ident)  # the pid was reused: the recorded group is gone
        elif pgid not in members:
            if age > RECORD_MIN_AGE:
                _prune(pgid, ident)  # no member left
        elif same_boot and leader is not None and leader.pgid == pgid:
            proven[pgid] = (job, label, record)
        elif same_boot and leader is None and _owner_alive(owner):
            # The leader ended, but the wrapper that started it has not reaped it yet.
            proven[pgid] = (job, label, record)
        else:
            why = ("the boot time cannot be read" if boot is None else "recorded in another boot" if not same_boot
                   else "its leader left the group" if leader is not None
                   else "its leader is gone, so the group id may belong to someone else")
            unproven[pgid] = (job, label, why)
    return proven, unproven


def group_records(procs):
    """({pgid: (job, label)}, {pgid: (job, label, why)}) for the registered groups that have live members.

    The first dict holds the groups that are proven to be the ones that a
    wrapper started: same boot, and either the leader (the process whose pid
    is the group id) is alive with the recorded start time, or the leader
    ended and the wrapper that registered it still runs (a wrapper reaps its
    leader only after it removed the record, so the id is still reserved).
    Only these may be stopped. The second holds the others: the leader is
    gone and so is its wrapper, or the boot is not the same, so the group id
    may belong to someone else now. They are report-only: never signalled. A
    record is removed only by a command that may stop or delete (PRUNE_STALE),
    only when it is older than RECORD_MIN_AGE and its group is surely gone (no
    live member, or its id is a live process with another start time). A file
    that is not a record in Satellites' own format is skipped and never
    removed. Raises OSError when the records cannot be read (unknown, not "none").
    """
    proven, unproven = group_proofs(procs)
    return {g: rec[:2] for g, rec in proven.items()}, unproven


def registered_groups(procs):
    """{pgid: (job, label)} for the registered groups that are proven to be the same group."""
    return group_records(procs)[0]


def live_job_groups(top, procs=None):
    """Every registered group of this job id and below it that still has live members, proven or
    not (sorted). Raises OSError when the process list or the group records cannot be read."""
    procs = processes(os.getuid()) if procs is None else procs
    proven, unproven = group_records(procs)
    return sorted(g for g, rec in list(proven.items()) + list(unproven.items()) if in_subtree(rec[0], top))


def subtree_groups(top, procs=None):
    """The proven live registered groups of this job id and every wrapper inside it: the ones that may be
    stopped. Raises OSError when the process list or the group records cannot be read."""
    procs = processes(os.getuid()) if procs is None else procs
    return sorted(g for g, (job, _) in registered_groups(procs).items() if in_subtree(job, top))


def subtree_proofs(top, procs=None):
    """{pgid: record} for the same groups as subtree_groups: each with the record that proves it now.
    A wrapper chooses the groups to stop with this, and gives the result to end_groups: the
    record goes with the group id to the signal, so the id is signalled only while it is still
    that group. Raises OSError like subtree_groups."""
    procs = processes(os.getuid()) if procs is None else procs
    return {g: rec[2] for g, rec in group_proofs(procs)[0].items() if in_subtree(rec[0], top)}


def child_ended(child):
    """True once our child process (a subprocess.Popen) has ended. It is not reaped here: until
    the caller reaps it (child.wait()), its pid, and so its process group id, stays ours."""
    if child.returncode is not None:
        return True
    p = proc_info(child.pid)
    return p is None or p.zombie  # libproc does not list a zombie


def wait_ended(child, timeout):
    """Wait up to `timeout` seconds until child_ended(child). True when it ended. Never reaps."""
    deadline, delay = time.monotonic() + timeout, 0.01
    while not child_ended(child):
        left = deadline - time.monotonic()
        if left <= 0:
            return False
        time.sleep(min(delay, left))
        delay = min(delay * 2, 0.2)
    return True


def group_alive(pgid):
    """True while the group has a live member (a zombie does not count)."""
    try:
        os.killpg(pgid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        # Only a zombie, or members we may not signal: alive only if we see a live member.
        try:
            return any(p.pgid == pgid and not p.zombie for p in processes(os.getuid()))
        except OSError:
            return True


def end_groups(pgids, grace, child=None):
    """TERM every group, then KILL what is left after `grace` seconds. True when all are gone.

    pgids: {pgid: record}, as the caller chose the groups (subtree_proofs: the
    record that proved each one then; None for the group of `child`), or a list
    of group ids, whose records are read now.

    Right before each signal, each group must still be the one that the caller
    meant: the group of `child` while the caller has not reaped it (its pid, and
    so the group id, stays reserved), or a registered group whose record proves
    it now and is the same record as when the caller chose it. Any other group
    id (the child was reaped, the record changed or cannot be proven, the id
    belongs to another job by now) is never signalled: it is reported on
    stderr, and the result is False. The id of a group that ends could be
    reused in the microseconds between this check and the signal; that race is
    out of scope."""
    def own(g):
        return child is not None and g == child.pid and child.returncode is None

    def proofs():
        try:
            return {g: rec[2] for g, rec in group_proofs(processes(os.getuid()))[0].items()}
        except OSError:
            return {}  # without a process list, only the caller's own child is proven

    if isinstance(pgids, dict):
        expected = dict(pgids)
    else:
        first = proofs()
        expected = {g: first.get(g) for g in pgids}
    left, lost = list(expected), []
    for sig, wait in ((signal.SIGTERM, grace), (signal.SIGKILL, 5.0)):
        left = [g for g in left if group_alive(g)]
        if not left:
            break
        now = proofs()
        same = [g for g in left if own(g) or (expected[g] is not None and now.get(g) == expected[g])]
        for g in left:
            if g not in same:
                lost.append(g)
                print(f"{ME}: process group {g} is no longer proven to be the one that was started (its leader "
                      "was reaped, or its record changed); it was not signalled", file=sys.stderr)
        left = same
        for g in left:
            try:
                os.killpg(g, sig)
            except OSError:
                pass
        deadline = time.monotonic() + wait
        while left and time.monotonic() < deadline:
            time.sleep(0.2)
            left = [g for g in left if group_alive(g)]
    return not left and not lost


def started_groups(procs, root):
    """The ids of the process groups that hold a process which `root` (a pid) started, directly
    or through others: found by parent pid, in one snapshot. This stands in for the group
    records when a wrapper cannot read them. With `root` the command of a wrapper, each such
    group is the job's own: the command runs in a new session, and only a process of that
    session (so one that the command started) can make or join a group there. A process
    whose parents have all ended is not found by parent pid (launchd adopted it), but it is
    still a member of its group. Never the caller's own group."""
    children = {}
    for p in procs:
        children.setdefault(p.ppid, []).append(p)
    found, todo, seen = set(), [root], {root}
    while todo:
        for p in children.get(todo.pop(), ()):
            if p.pid not in seen:
                seen.add(p.pid)
                todo.append(p.pid)
                found.add(p.pgid)
    return {g for g in found if g > 1 and g != os.getpgrp()}


def end_started(child, grace):
    """TERM, then KILL after `grace` seconds, every process group that holds a process which
    `child` started (started_groups), and the group of `child` while the caller has not reaped
    it: what a wrapper does when it cannot read the group records. Right before each signal a
    group must be proven again, with a new look at the processes: it holds a process that the
    child started, now; or a process that was in it at the first signal is still in it (then
    its id was never free, so it is the same group). Any other group is not signalled: it is
    reported on stderr, and the result is False. True when all are gone."""
    seen, left, lost = {}, [], []  # seen: {pgid: its members, (pid, start), when it was first found}
    for sig, wait in ((signal.SIGTERM, grace), (signal.SIGKILL, 5.0)):
        ours, members = set(), {}
        try:
            procs = processes(os.getuid())
            ours = started_groups(procs, child.pid)
            for p in procs:
                if not p.zombie:
                    members.setdefault(p.pgid, set()).add((p.pid, p.start))
        except OSError:
            pass  # without a process list, only the caller's own child is proven
        if child.returncode is None:
            ours.add(child.pid)
        for g in ours:
            seen.setdefault(g, members.get(g, set()))
        left = []
        for g in sorted(seen):
            if not group_alive(g):
                continue
            if g in ours or seen[g] & members.get(g, set()):
                left.append(g)
            elif g not in lost:
                lost.append(g)
                print(f"{ME}: process group {g} is no longer proven to hold what was started; it was not "
                      "signalled", file=sys.stderr)
        if not left:
            break
        for g in left:
            try:
                os.killpg(g, sig)
            except OSError:
                pass
        deadline = time.monotonic() + wait
        while left and time.monotonic() < deadline:
            time.sleep(0.2)
            left = [g for g in left if group_alive(g)]
    return not left and not lost


# ---------------------------------------------------------------- simulators that job-sim created
#
# One file per simulator in SIMS_DIR, named by its UDID: key=value lines
# (udid, name, created, job, owner_pid, owner_start). owner_* is the job-sim
# process that runs the job on it. Only recorded simulators may be slimmed by
# simslim-guard or deleted by job-sim.

def _sims():
    """The folder of the records, open. The way to it is opened folder by folder, from the home folder (from "/" for a
    state folder outside it), and no symlink on it is followed: where one stands in the place of that folder, or of a
    folder above it (the state folder, moved to a backup), no record is listed, read or removed, and none is written
    (write_sim_record asks here first). A record is listed, read and removed in this open folder, never by its path.
    Raises OSError, with the path of the folder that could not be opened."""
    at = HOME if (SIMS_DIR + os.sep).startswith(HOME + os.sep) else os.sep
    fd = os.open(at, os.O_RDONLY | os.O_DIRECTORY)
    for part in filter(None, SIMS_DIR[len(at):].split(os.sep)):
        at = os.path.join(at, part)
        try:
            fd, above = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd), fd
        except OSError as e:
            os.close(fd)
            raise OSError(e.errno, "a symlink stands in the place of this folder, and no record is kept through one" if os.path.islink(at) else e.strerror, at)
        os.close(above)
    return fd


def write_sim_record(udid, name, job="", owner=None):
    os.makedirs(STATE, mode=0o700, exist_ok=True)
    os.makedirs(SIMS_DIR, mode=0o700, exist_ok=True)
    os.close(_sims())  # a symlink there: no record is written where none is read
    p = proc_info(owner) if owner else None
    lines = [f"udid={udid.upper()}", f"name={name}", f"created={int(time.time())}", f"job={job}",
             f"owner_pid={p.pid if p else ''}", f"owner_start={f'{p.start[0]}.{p.start[1]}' if p else ''}"]
    f, tmp = new_file(SIMS_DIR, f".{udid.upper()}.{os.getpid()}")
    with f:
        f.write("\n".join(lines) + "\n")
    os.replace(tmp, os.path.join(SIMS_DIR, udid.upper()))


def read_sim_record(udid):
    try:
        folder = _sims()
        try:
            fd = os.open(udid.upper(), os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=folder)  # a real file, never a symlink
        finally:
            os.close(folder)
        try:
            text = os.read(fd, 65536).decode("utf-8") if stat.S_ISREG(os.fstat(fd).st_mode) else ""
        finally:
            os.close(fd)
    except OSError:
        return None
    rec = dict(line.split("=", 1) for line in text.splitlines() if "=" in line)
    return rec if rec.get("udid", "").upper() == udid.upper() and rec.get("name") else None


def sim_records():
    try:
        folder = _sims()
        try:
            names = os.listdir(folder)
        finally:
            os.close(folder)
    except OSError:
        return {}
    return {n: r for n in names if UUID_RE.match(n) for r in [read_sim_record(n)] if r}


def remove_sim_record(udid):
    """Remove the record of one simulator. -> None when there is no record now (even when
    there was none), else why it could not be removed."""
    try:
        folder = _sims()
        try:
            os.unlink(udid.upper(), dir_fd=folder)
        finally:
            os.close(folder)
    except FileNotFoundError:
        pass
    except OSError as e:
        return e.strerror or str(e)
    return None


def owner_alive(rec):
    """True while the job-sim process that recorded this simulator still runs."""
    pid = rec.get("owner_pid", "")
    if not pid.isdigit():
        return False
    p = proc_info(int(pid))
    return p is not None and not p.zombie and f"{p.start[0]}.{p.start[1]}" == rec.get("owner_start")


# ---------------------------------------------------------------- the Trash
#
# A delete command never deletes a folder outright: it moves it into the user's
# Trash (~/.Trash), under a new name. That is one rename on the same disk, so a
# wrong choice can always be put back. The space comes free when the Trash is
# emptied. A home folder without a Trash gets one when a delete runs, never
# before. (The automatic cleanup, scripts/auto-cleanup, does not use the Trash.)

class TrashError(Exception):
    """The item cannot be moved to the Trash; the message says why. Nothing was moved."""


_RENAME_EXCL = 0x00000004  # renamex_np(2): fail when the new name exists


def _rename_excl(src, dst):
    """Rename src to dst, never over an existing dst (FileExistsError then)."""
    libc = ctypes.CDLL(None, use_errno=True)
    fn = getattr(libc, "renamex_np", None)
    if fn is None:
        if os.path.lexists(dst):
            raise FileExistsError(errno.EEXIST, os.strerror(errno.EEXIST), dst)
        os.rename(src, dst)
        return
    fn.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    if fn(os.fsencode(src), os.fsencode(dst), _RENAME_EXCL) != 0:
        err = ctypes.get_errno()
        if err == errno.EEXIST:
            raise FileExistsError(err, os.strerror(err), dst)
        raise OSError(err, os.strerror(err), src)


def trash_folder(make=False):
    """The user's Trash folder, ~/.Trash, when it can take items: a real folder (not a symlink)
    that belongs to this user. A home folder can be without one: macOS makes it when the Finder
    first needs it, so an account that is used over SSH only has none. Then, with make, it is
    made, for this user only (mode 700). Without make nothing is made, and the path is given
    when the Trash can be made: the home folder is this user's and can be written. Raises
    TrashError otherwise."""
    trash = os.path.join(HOME, ".Trash")
    try:
        try:
            st = os.lstat(trash)
        except FileNotFoundError:
            home = os.stat(HOME)
            if not stat.S_ISDIR(home.st_mode) or home.st_uid != os.getuid() or not os.access(HOME, os.W_OK | os.X_OK):
                raise TrashError(f"there is no Trash folder ({trash}), and none can be made in {HOME}")
            if not make:
                return trash
            mask = os.umask(0o077)  # mode 700, whatever the caller's umask
            try:
                os.mkdir(trash, 0o700)
            except FileExistsError:
                pass  # made meanwhile: checked below, like any Trash that was there
            finally:
                os.umask(mask)
            st = os.lstat(trash)
    except OSError as e:
        raise TrashError(f"there is no Trash folder ({trash}), and none can be made ({e.strerror})")
    if not stat.S_ISDIR(st.st_mode) or st.st_uid != os.getuid():
        raise TrashError(f"{trash} is not a folder of yours (or it is a symlink)")
    return trash


def trash_for(path, make=False):
    """The Trash folder that move_to_trash(path) would use. Raises TrashError when it cannot take this
    item: no usable Trash (and none that can be made), or a Trash on another disk than the item.
    Moves nothing. A missing Trash is made only with make, and only once the item is known to go
    there: after the check of the disk."""
    trash = trash_folder()
    try:
        item = os.lstat(path)
    except OSError as e:
        raise TrashError(f"cannot read it ({e.strerror})")
    try:
        try:
            disk = os.lstat(trash).st_dev
        except FileNotFoundError:
            disk = os.stat(HOME).st_dev  # a Trash that is still to be made will be on the home folder's disk
    except OSError as e:
        raise TrashError(f"cannot read the Trash folder {trash} ({e.strerror})")
    if item.st_dev != disk:
        raise TrashError(f"it is on another disk than your Trash ({trash}); Satellites moves an item to the Trash "
                         "only on the same disk")
    return trash_folder(make=True) if make else trash


def move_to_trash(path):
    """Move one file or folder into the user's Trash, under a new name that no item there has:
    "<name> <date> <time>". One rename on the same disk; nothing is copied or deleted. -> the
    new path. A home folder without a Trash gets one first (trash_folder). Raises TrashError
    (nothing moved) when the Trash cannot be used or is on another disk than the item, and
    OSError when the rename fails."""
    trash = trash_for(path, make=True)
    base = os.path.basename(path.rstrip(os.sep)) or "item"
    stamp = time.strftime("%Y-%m-%d %H.%M.%S")
    for n in range(1, 1000):
        dest = os.path.join(trash, f"{base} {stamp}" + (f" {n}" if n > 1 else ""))
        try:
            _rename_excl(path, dest)
            return dest
        except FileExistsError:
            continue
    raise TrashError("no free name in the Trash")


# ---------------------------------------------------------------- folders that are never a root

BROAD_NAMES = ("Applications", "Desktop", "Developer", "Documents", "Downloads", "Library", "Library/Developer",
               "Library/Developer/Xcode", "Movies", "Music", "Pictures", "Projects", "Public", "code", "src")


def identity(path):
    st = os.stat(path)
    return st.st_dev, st.st_ino


def never_ids():
    """File identities of the folders that Satellites never takes as a root (to clean, or to
    exclude from backups): the home folder, every folder above it (up to /), and the broad
    folders in it. Compared by identity, so another letter case or a symlink does not get past."""
    ids = set()
    for home in {HOME, os.path.realpath(HOME)}:
        for d in [os.path.join(home, n) for n in BROAD_NAMES] + [home]:
            try:
                ids.add(identity(d))
            except OSError:
                pass
        d = os.path.dirname(home)
        while True:
            try:
                ids.add(identity(d))
            except OSError:
                pass
            if d == os.path.dirname(d):
                break
            d = os.path.dirname(d)
    return ids


def repository_inside(path, deadline=None):
    """The first .git (a folder, a file or a symlink of that name, in any letter case) at any
    depth inside a folder, as a path relative to it, or None. One .git does not count: the one at
    the top of a Swift package checkout (a folder directly in a SourcePackages/checkouts
    folder), which Xcode fetched and can fetch again, while it is a real folder: a file or a
    symlink there names a repository somewhere else. Reads every folder, follows no symlink.
    Raises OSError when a folder cannot be read, and TimeoutError past `deadline` (a
    time.monotonic() value): then nothing is proven."""
    todo = [path]
    while todo:
        folder = todo.pop()
        if deadline is not None and time.monotonic() > deadline:
            raise TimeoutError()
        with os.scandir(folder) as entries:
            for e in entries:
                if e.name.lower() == ".git":
                    rel = os.path.relpath(e.path, path)
                    above = rel.lower().split(os.sep)[:-1]
                    if above[-3:-1] != ["sourcepackages", "checkouts"] or not e.is_dir(follow_symlinks=False):
                        return rel
                elif e.is_dir(follow_symlinks=False):
                    todo.append(e.path)
    return None


def checkout_above(path):
    """The nearest folder above `path` that holds a .git, or None: `path` then lies inside that
    git checkout, as a source folder does. It looks from the folder's parent upward: as far as
    the home folder for a folder inside it, else to the top of the disk tree. Both the path as
    given and the path without symlinks are looked at, and the home folder is told by what it
    is, not by how the path is written (through /System/Volumes/Data). A look at names: no
    git is asked. Raises OSError when a folder on the way cannot be asked: nothing is proven
    then."""
    homes = set()
    for home in (HOME, os.path.realpath(HOME)):
        try:
            homes.add(identity(home))
        except OSError:
            pass
    for start in (os.path.abspath(path), os.path.realpath(path)):
        up = os.path.dirname(start)
        while True:
            try:
                os.lstat(os.path.join(up, ".git"))
                return up
            except (FileNotFoundError, NotADirectoryError):
                pass
            try:
                home = identity(up) in homes
            except FileNotFoundError:
                home = False  # a folder that is not there (yet): the ones above it are looked at
            if home or up == os.path.dirname(up):
                break
            up = os.path.dirname(up)
    return None


def git_name(name, folder, pairs):
    """The look at names that tells git data, for one entry of a folder: "git" for an entry named
    .git, of any kind and in any letter case (a repository, a linked worktree, a submodule);
    "bare" for the second of the two entries HEAD and objects in one folder (a repository without
    a checkout); else None. No git is asked. The automatic cleanup asks this for every entry of a
    part before it deletes the part, and the report of `satellites cleanup` for every entry of an
    item before it offers the item for the Trash: one rule for both. folder: what tells the folder
    of the entry apart (its path); pairs: a dict that the caller keeps for one walk."""
    low = name.lower()
    if low == ".git":
        return "git"
    if low in ("head", "objects"):
        pair = pairs.setdefault(folder, set())
        pair.add(low)
        return "bare" if len(pair) == 2 else None
    return None


class Unproven(str):
    """A reason of broad_reason that is no answer about the folder: the check itself could not
    be made (a folder that cannot be read, or not in time). It proves nothing, for any folder."""


def broad_reason(path, never=None, seconds=None):
    """Why a folder must stay in the backup (setup --time-machine), or None when it is proven
    to be none of these: the home folder, a folder above it, a broad folder, a git checkout, a
    folder inside a git checkout (checkout_above), or a folder that holds a git repository at
    any depth (repository_inside). A folder that cannot be read, or not within `seconds`, is
    not proven: the reason is then an Unproven, and the caller excludes nothing at all."""
    try:
        if identity(path) in (never_ids() if never is None else never):
            return "your home folder, a folder above it, or a broad folder"
    except OSError as e:
        return Unproven(f"cannot read it ({e.strerror})")
    if os.path.lexists(os.path.join(path, ".git")):
        return "a git checkout"
    try:
        above = checkout_above(path)
    except OSError as e:
        return Unproven(f"cannot look for a git checkout above it ({e.filename}: {e.strerror})")
    if above:
        return f"it is inside a git checkout ({above})"
    try:
        inside = repository_inside(path, None if seconds is None else time.monotonic() + seconds)
    except TimeoutError:
        return Unproven(f"it holds more than could be read in {seconds:g} seconds, so it is not proven to hold no "
                        "git repository")
    except OSError as e:
        return Unproven(f"cannot read all of it ({e.filename or path}: {e.strerror})")
    if inside:
        return f"it holds a git repository ({inside})"
    return None


# ---------------------------------------------------------------- build folders that Satellites made
#
# The automatic cleanup (scripts/auto-cleanup) deletes fixed parts of a build folder that
# Satellites made, and never the folder itself. Two files prove such a folder:
# .satellites-root in the shared build folder (setup, build-folder or test-change made that folder,
# or setup adopted it), and .satellites-build in the build folder, written while it was empty
# (sat_build_folder in config.sh). That file names its folder, by device and inode.

BUILD_MARK, ROOT_MARK = ".satellites-build", ".satellites-root"
# What test-change leaves in the build folder that it tests in: the folder of its results, and the file that marks one run in it.
RUNS, RUN_MARK = "test-change-runs", ".satellites-run"
IN_XCODE = ("it is in Xcode's own DerivedData, which is never a shared build folder of Satellites (name a folder outside it in "
            "DERIVED_DATA_ROOT): in there, only the second opt-in clears build output, in the folders of Xcode that are directly in it "
            "(satellites setup --xcode-caches)")


def first_line(where, name):
    """The first line of the real file `name` of this user in a folder (a path, or an open
    folder); "" for a symlink, another kind of file, or a file that cannot be read."""
    flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
    try:
        fd = os.open(name, flags, dir_fd=where) if isinstance(where, int) else os.open(os.path.join(where, name), flags)
    except OSError:
        return ""
    try:
        st = os.fstat(fd)
        ours = stat.S_ISREG(st.st_mode) and st.st_uid == os.getuid()
        return os.read(fd, 200).split(b"\n")[0].decode("utf-8", "replace") if ours else ""
    except OSError:
        return ""
    finally:
        os.close(fd)


def build_mark(fd, who="[a-z-]+"):
    """The first line of the origin file of an open build folder, as `who` writes it."""
    st = os.fstat(fd)
    return f"made by satellites {who}: build folder {st.st_dev}:{st.st_ino}"


def build_marked(fd):
    """True when an open folder holds its own origin file: the one that names this folder."""
    return re.fullmatch(build_mark(fd), first_line(fd, BUILD_MARK)) is not None


def write_build_mark(fd, who, note="It was empty when Satellites handed it to xcodebuild. The automatic cleanup, if you opt in (satellites\n"
                     "setup --auto-cleanup), deletes the build output in it when nothing in this folder changed for 72 hours, or\n"
                     "sooner while too little of the disk is free: the folders Build/Intermediates.noindex, Build/Products,\n"
                     "Index.noindex, the cache folders and SDKExplicitPrecompiledModules (satellites auto-cleanup --help). Keep\n"
                     "nothing of your own in it.\n"):
    """Write the origin file into an open folder that has none. It is made exclusively (O_EXCL): a
    file of that name that is there, whatever it holds, is never opened, emptied or written.
    Raises OSError (FileExistsError for such a file)."""
    text = f"{build_mark(fd, who)}\nThe line above names this folder, by device and inode: a copy of this file proves nothing.\n{note}"
    mark = os.open(BUILD_MARK, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o644, dir_fd=fd)
    try:
        os.write(mark, text.encode())
    except OSError:
        os.unlink(BUILD_MARK, dir_fd=fd)  # a full disk: no half file of that name stays, which nothing would write again
        raise
    finally:
        os.close(mark)


def side_way(path, fixed=False):
    """Why a folder is not one that Satellites deletes in, or None: it must be a real folder of
    this user, and no symlink may lead to it (the way to the home folder itself is yours).
    fixed: a folder at a fixed place (Xcode's DerivedData, the folders of the simulators) must
    also be on the disk of the folder above it: what a disk that is mounted there holds is not
    what Xcode keeps there. Raises OSError when it cannot be read."""
    path = os.path.normpath(path)
    st, real = os.lstat(path), os.path.realpath(path)
    plain = os.path.realpath(HOME) + path[len(HOME):] if (path + os.sep).startswith(HOME + os.sep) else path
    if real != plain or not stat.S_ISDIR(st.st_mode):
        return f"it is not a real folder, or a symlink leads to it ({real})"
    if fixed and st.st_dev != os.lstat(os.path.dirname(path)).st_dev:
        return "another disk is mounted at it"
    return None if st.st_uid == os.getuid() else "it is not a folder of yours"


def inside(path, folder):
    """True when a path names a folder, or something in it, by what the two are and not by how the
    path is written: the folder, or a folder above it, has the device and inode of `folder`. So
    another letter case or Unicode form, a symlink or /System/Volumes/Data does not get past.
    False while `folder` is not there: nothing is in it then."""
    def ident(p):
        try:
            return identity(p)
        except OSError:
            return None  # not there (yet): the folders above it are looked at
    want, up = ident(folder), os.path.realpath(path)
    while want and ident(up) != want and up != os.path.dirname(up):
        up = os.path.dirname(up)
    return bool(want) and ident(up) == want


def root_trouble(path, marked=True):
    """Why the automatic cleanup deletes no build folder in a shared build folder
    (DERIVED_DATA_ROOT), or None for one in which it does: a real folder of this user that no
    symlink leads to (side_way), not Xcode's own DerivedData or a folder in it (told by what the
    folder is, not by its path: inside; with or without the second opt-in), not a root
    that Satellites never takes (never_ids), not a git checkout and not inside one (a .git in
    it, or in a folder above it: checkout_above), and with the file .satellites-root
    of Satellites in it; and its path holds no "..": behind a symlink the disk resolves such a path
    to another folder than its text names. marked=False: without that file (asked before
    Satellites writes one: when setup adopts a folder, and when setup, build-folder or
    test-change makes one; so no folder inside a git checkout gets that file). Then a folder that
    is not there yet is asked by its place alone: setup says in a dry run what its place lets
    the folder be, before anything makes it. Every command asks
    this one question of the same path: the one that hands a build folder out (build-folder), the
    round that deletes (auto-cleanup, which asks it again right before each rename and each
    removal), setup and status."""
    if ".." in path.split(os.sep):
        return 'its path holds "..", which can name two folders: name the folder itself in DERIVED_DATA_ROOT'
    try:
        if inside(path, os.path.join(HOME, "Library", "Developer", "Xcode", "DerivedData")):
            return IN_XCODE
        if marked or os.path.lexists(path):
            why = side_way(path)
            if why:
                return why
            if identity(path) in never_ids():
                return "it is your home folder, a folder above it, or a broad folder"
            if os.path.lexists(os.path.join(path, ".git")):
                return "it is a git checkout"
        inside_of = checkout_above(path)
        if inside_of:
            return f"it is inside a git checkout ({inside_of} holds a .git)"
    except OSError as e:
        return f"it cannot be read ({e.strerror})"
    if marked and not first_line(path, ROOT_MARK).startswith("made by satellites "):
        return (f"its {ROOT_MARK} file is not one that Satellites wrote" if os.path.lexists(os.path.join(path, ROOT_MARK))
                else f"it has no {ROOT_MARK} file of Satellites (satellites setup --auto-cleanup adopts it)")
    return None


def cache_trouble(path):
    """Why the automatic cleanup deletes nothing in Xcode's own DerivedData (its second opt-in),
    or None: that folder must be a real folder of this user on the disk of the folder above it,
    which no symlink leads to (side_way), and neither a git checkout nor inside one. Raises
    nothing: what cannot be read is a reason."""
    try:
        why = side_way(path, True)
        if why:
            return why
        if any(name.lower() == ".git" for name in os.listdir(path)):
            return "it is a git checkout"
        above = checkout_above(path)
        return f"it is inside a git checkout ({above} holds a .git)" if above else None
    except OSError as e:
        return f"it cannot be read ({e.strerror})"


NOT_THERE = "it is not there"


def build_root_trouble(path, shared):
    """Why the automatic cleanup deletes nothing in a folder that the person listed in
    AUTO_CLEANUP_BUILD_ROOTS, or None for one in which it does: a folder that holds build folders
    which Satellites did not make (an agent named them: xcodebuild -derivedDataPath
    <this folder>/<name>). In each folder directly in it that holds Xcode's info.plist
    (xcode_folder), a round deletes the parts of a build folder, by the rules of a folder of Xcode's
    own DerivedData. The folder must pass the checks of a shared build folder (root_trouble). It
    must be there, as a real folder of this user that no symlink leads to (side_way), named without
    "..". It is not a root that Satellites never takes (never_ids), not a git checkout and not
    inside one, and not the Trash or a folder in it: no round looks in the Trash. It is not Xcode's
    own DerivedData or a folder in it: there only the second opt-in deletes. It is not the shared
    build folder of Satellites (`shared`: DERIVED_DATA_ROOT, as the round reads it), a folder in
    it, or a folder that holds it: a build folder there is cleaned by the rule for the ones that
    Satellites made, which knows when one was handed out, and by no second rule; and a part of a
    build folder in a listed folder must not hold the shared one. And it is no build folder itself: one
    that holds Xcode's info.plist was named for a build, and the folder to list is the one that it
    is in. All of these are told by what a folder is, not by how its path is written (inside,
    identity). Raises nothing: what cannot be read is a reason. The round asks this again right
    before each rename and each removal, and setup and status ask it for their lines."""
    if ".." in path.split(os.sep):
        return 'its path holds "..", which can name two folders: name the folder itself in AUTO_CLEANUP_BUILD_ROOTS'
    try:
        if not os.path.lexists(path):
            return NOT_THERE
        if inside(path, os.path.join(HOME, "Library", "Developer", "Xcode", "DerivedData")):
            return ("it is Xcode's own DerivedData, or a folder in it: in there, only the second opt-in clears build output "
                    "(satellites setup --xcode-caches)")
        if inside(path, os.path.join(HOME, ".Trash")):
            return "it is your Trash, or a folder in it: no round looks in the Trash"
        why = side_way(path)
        if why:
            return why
        if identity(path) in never_ids():
            return "it is your home folder, a folder above it, or a broad folder"
        if any(name.lower() == ".git" for name in os.listdir(path)):
            return "it is a git checkout"
        above = checkout_above(path)
        if above:
            return f"it is inside a git checkout ({above} holds a .git)"
        if shared and inside(path, shared):
            return ("it is the shared build folder of Satellites (DERIVED_DATA_ROOT), or a folder in it: a build folder there is cleaned "
                    "only when Satellites made it. To have the other ones there cleaned too, set DERIVED_DATA_ROOT to a different folder, "
                    "and list this one in AUTO_CLEANUP_BUILD_ROOTS")
        if shared and inside(shared, path):
            return ("it holds the shared build folder of Satellites (DERIVED_DATA_ROOT), which a part of a build folder in it could hold too: "
                    "list a folder that does not hold it")
        fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            if workspace_plist(fd) is not False:
                return ("it holds Xcode's info.plist, so it is a build folder itself: list the folder that it is in, and a round "
                        "cleans the build folders in that one")
        finally:
            os.close(fd)
    except OSError as e:
        return f"it cannot be read ({e.strerror})"
    return None


def build_roots(value, shared):
    """[(a folder of AUTO_CLEANUP_BUILD_ROOTS, why nothing in it is cleaned or None)], from the value of that setting:
    the round, setup and status ask here. An entry that is not absolute is left out (it stops a round: path_list).
    One that ends with a space is refused: is the space a part of the name? Each folder is in it once, by what it is
    (identity): the first spelling that build_root_trouble takes stands for it, and a refused one stands for no other.
    Two taken folders that lie in one another are both refused: a part of a build folder in the one could hold build
    folders of the other."""
    found, taken = [], {}
    for raw in (value or "").split(","):
        path = tilde(raw.strip()).rstrip(os.sep) or os.sep
        if not raw.strip() or not os.path.isabs(path):
            continue
        why = (f"its entry '{raw.lstrip()}' ends with a space, which can be a part of a name: write it without" if raw != raw.rstrip()
               else build_root_trouble(path, shared))
        try:
            key = None if why else identity(path)
        except OSError as e:
            key, why = None, f"it cannot be read ({e.strerror})"
        if key not in taken and [path, why] not in found:  # (a refused entry has no key)
            found.append([path, why])
            taken.update({key: path} if key else {})
    for item in found:
        other = next((p for p in taken.values() if p != item[0] and (inside(p, item[0]) or inside(item[0], p))), None)
        if other and not item[1]:
            item[1] = f"it lies in another folder that you listed ({other}), or holds it: list only one of the two"
    return [tuple(item) for item in found]


def workspace_plist(fd, name="info.plist", owner=None):
    """True when the entry `name` of an open folder is a property list with a WorkspacePath (a string): the
    info.plist that Xcode writes into each build folder that it makes for a workspace. It must be a real file
    (never a symlink), and with `owner` one of that user. A file that is no property list (one that is cut off in
    the middle) is none: it proves nothing. None, not False, for a file that is there and was not examined: one of
    over 1 MB, which is not read to its end, and a property list that is folded too deep to follow. Nothing shows
    what such a file holds, so it proves no folder of Xcode (xcode_folder), and it keeps the part that holds it
    (auto-cleanup: nested). Raises OSError when the file cannot be opened or read: nothing shows then what it
    holds either."""
    try:
        file = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
    except FileNotFoundError:
        return False
    except OSError as e:
        if e.errno == errno.ELOOP:  # a symlink of that name
            return False
        raise
    try:
        st = os.fstat(file)
        if not stat.S_ISREG(st.st_mode) or (owner is not None and st.st_uid != owner):
            return False
        with open(file, "rb", closefd=False) as f:
            data = f.read(1_000_001)
    finally:
        os.close(file)
    if len(data) > 1_000_000:
        return None
    try:
        return isinstance(plistlib.loads(data).get("WorkspacePath"), str)
    except (RecursionError, MemoryError):  # folded deeper than plistlib follows, or more than it can hold: not examined
        return None
    except Exception:  # no property list (plistlib names a file that is cut off in more than one way): it proves nothing
        return False


def xcode_folder(fd):
    """True when an open folder holds Xcode's own info.plist: a real file of this user, a
    property list with a WorkspacePath. Xcode writes it into each build folder that it makes
    for a workspace (dev-cleanup tells its build folders by the same file). A file that cannot
    be read, or that was not examined (workspace_plist), proves nothing either."""
    try:
        return bool(workspace_plist(fd, "info.plist", os.getuid()))
    except OSError:
        return False


MODES = ("--xcode-caches", "--no-xcode-caches")
LAUNCHCTL = os.environ.get("SATELLITES_LAUNCHCTL") or "/bin/launchctl"  # the tests name a stub here, as they do for setup


def cleanup_agent():
    """(option, variables, note, sure) of the LaunchAgent of the automatic cleanup that setup installed; None when
    there is no file of a cleanup that deletes. The preview of auto-cleanup, build-folder and status all ask here.
    option: the one for Xcode's caches of the job that launchd has loaded (launchctl print), which after a reload
    that failed is not the one of the file: the note says so. Where launchctl says that no job is loaded, it is the
    one of the file, which macOS loads next. sure: False when launchctl does not show the option of a loaded job,
    or cannot say whether one is loaded: the option is then the one of the file, and unknown for the job."""
    try:
        with open(os.path.join(HOME, "Library", "LaunchAgents", "local.satellites.auto-cleanup.plist"), "rb") as f:
            job = plistlib.load(f)
        mode = [a for a in job["ProgramArguments"] if a in MODES][0]
        env = {k: v for k, v in job.get("EnvironmentVariables", {}).items() if k.startswith("SATELLITES_")}
        if "--apply" not in job["ProgramArguments"]:
            return None
    except Exception:  # no file, or not a LaunchAgent as setup writes it
        return None
    try:
        r = subprocess.run([LAUNCHCTL, "print", f"gui/{os.getuid()}/local.satellites.auto-cleanup"], capture_output=True, text=True,
                           errors="replace", stdin=subprocess.DEVNULL, timeout=30)
        gone = r.returncode in (112, 113) or "Could not find" in r.stderr  # no such job, or no gui domain (setup: agent_state)
        shown = re.search(r"\barguments = \{([^}]*)\}", r.stdout) if r.returncode == 0 else None
        runs = [a for a in (shown.group(1).split() if shown else ()) if a in MODES]
    except (subprocess.SubprocessError, OSError):
        gone, runs = False, []
    if gone:
        return mode, env, "; launchctl does not show it as loaded: it runs once macOS has loaded its file", True
    if not runs:
        return mode, env, "; that is the option of its file: launchctl does not show the one of the loaded job, which is unknown", False
    return runs[0], env, "" if runs[0] == mode else f"; its file says {mode}: they differ until satellites setup loads the file", True


# ---------------------------------------------------------------- logs

LOG_HEAD = "# Satellites log file. Satellites may move it to <name>.1 when it is large."


def _made_by_us(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.readline().rstrip("\n") == LOG_HEAD
    except OSError:
        return False


def log_open(path, limit):
    """Open a log file to append to. A log that Satellites makes starts with LOG_HEAD. Over
    `limit` bytes it moves to <path>.1, but only when Satellites made it and <path>.1 is
    missing or made by Satellites too: a rotation never replaces a file that Satellites did not
    make (such a log just grows)."""
    os.makedirs(os.path.dirname(path) or ".", mode=0o700, exist_ok=True)
    try:
        big = os.path.getsize(path) > limit
    except OSError:
        big = False
    old = path + ".1"
    if big and _made_by_us(path) and (not os.path.lexists(old) or (_made_by_us(old) and not os.path.islink(old))):
        os.replace(path, old)
    try:
        f = open(path, "x", encoding="utf-8")
        f.write(LOG_HEAD + "\n")
        return f
    except FileExistsError:
        return open(path, "a", encoding="utf-8")


def rotate_stderr(name, limit=1_000_000):
    """For a script that a LaunchAgent runs. launchd sends its error output to
    ~/Library/Logs/satellites/<name>.err (the plist names that file), and nothing else ever
    shortens it. When stderr is that file: an empty one gets the first line of a Satellites
    log, and one over `limit` bytes moves to <file>.1 under the rule of log_open (only a file
    that starts with that line, never over a .1 that Satellites did not make); a new file then
    takes its place as stderr. Any other stderr is left alone. Never fails: the file just grows
    then. Call it before the settings are read: a setting that stops the script on every start
    writes one line each time."""
    path = os.path.join(HOME, "Library", "Logs", "satellites", f"{name}.err")
    try:
        st, err = os.lstat(path), os.fstat(2)
        if not stat.S_ISREG(st.st_mode) or (st.st_dev, st.st_ino) != (err.st_dev, err.st_ino):
            return
        if st.st_size == 0:
            os.write(2, (LOG_HEAD + "\n").encode())
            return
        old = path + ".1"
        if st.st_size > limit and _made_by_us(path) and \
                (not os.path.lexists(old) or (_made_by_us(old) and not os.path.islink(old))):
            os.replace(path, old)
            fd = os.open(path, os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
            os.write(fd, (LOG_HEAD + "\n").encode())
            os.dup2(fd, 2)
            os.close(fd)
    except OSError:
        pass


# ---------------------------------------------------------------- git
#
# The cleanups ask git about checkouts that Satellites did not make, and only to say what they
# hold: the worktrees of the repos in CLEANUP_REPOS (dev-cleanup, which only reports them), and
# the worktrees of the repos in AUTO_CLEANUP_WORKTREE_REPOS (auto-cleanup, for its inventory,
# which comes last in a round: it starts no git before its last delete). No answer of git
# decides a delete, or an offer for the Trash: git data in what would go is told by its name
# (git_name), and keeps it. A repository's own settings can name commands
# for git to run: a filter for its files, a file-system monitor, a folder of hooks, a text
# converter, a program for a fetch. A cleanup must never run one:
#   - every git call runs without the caller's GIT_* variables and without the git config of
#     the system and of the user (GIT_ENV). So the only settings are the repository's own, and
#     no transport and no fetch of missing objects is allowed. It also runs without the
#     user's own ignore and attributes files (~/.config/git/ignore and attributes, or the
#     ones in the folder that XDG_CONFIG_HOME names): git reads those two by default, with or
#     without a config, and a file that only they hide must count as a new file;
#   - a cleanup first reads those settings as data (`git config --list` runs nothing:
#     git_settings), and runs nothing else where they name a command that cannot be switched
#     off (command_setting);
#   - every other call switches off the file-system monitor and the hooks (GIT_SEAL), takes no
#     optional lock (so it writes nothing), and has git run nothing inside a submodule (it
#     would run there with the settings of that submodule).
GIT_ENV = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
GIT_ENV.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_SYSTEM=os.devnull, GIT_CONFIG_GLOBAL=os.devnull,
               GIT_ATTR_NOSYSTEM="1", GIT_OPTIONAL_LOCKS="0", GIT_TERMINAL_PROMPT="0", GIT_NO_LAZY_FETCH="1",
               GIT_ALLOW_PROTOCOL="", XDG_CONFIG_HOME=os.devnull)
GIT_SEAL = ("-c", "core.fsmonitor=", "-c", f"core.hooksPath={os.devnull}")
# The settings that make `git status` or `git rev-list` run a command, and that GIT_SEAL and GIT_ENV
# cannot switch off: the drivers that a repository names itself.
COMMAND_SETTING = re.compile(r"filter\..*\.(clean|smudge|process)|diff\..*\.(textconv|command)|diff\.external")


def command_setting(settings):
    """The first of the git settings of a repository (git_settings) that names a command which a
    cleanup cannot switch off, or None."""
    return next((key for key in sorted(settings) if COMMAND_SETTING.fullmatch(key)), None)


def git_settings(listing):
    """{key: [values]} of what `git config --list -z` printed: the git settings that count in a
    repository, read as data. A value is None for a key that stands without one (git reads
    that as true)."""
    settings = {}
    for entry in filter(None, listing.split("\0")):
        key, has_value, value = entry.partition("\n")
        settings.setdefault(key, []).append(value if has_value else None)
    return settings


# ---------------------------------------------------------------- checkouts: what a linked git worktree holds
#
# One look at a checkout, for both lists of them: the inventory of the automatic cleanup
# (auto-cleanup, AUTO_CLEANUP_WORKTREE_REPOS) and the worktrees of the report (dev-cleanup,
# CLEANUP_REPOS). A checkout is not something that Satellites made, and nothing but what it
# holds says whether it may go. So neither list removes one, and both say the same of one: where
# it is, its branch, its size, its last activity, and whether it holds uncommitted files and
# unpushed commits. Each of those two answers is yes, no or unknown, and any doubt is "unknown":
# no caller turns one into a count, or into a "no". git is asked always in the same sealed way
# (git, WT_GIT), and nothing here removes a checkout, moves one or writes into one.

# What the private git folder of a checkout at rest holds. An entry of any other name is a doubt: both answers
# are then "unknown". Three of these names are what git leaves behind when an operation has ended: AUTO_MERGE (a
# tree, after a cherry-pick, a rebase, a revert or a stash pop), REBASE_HEAD (after a rebase with a conflict) and,
# where rerere is switched on, a MERGE_RR that is empty. While such an operation is in progress, the folder holds
# its own files too (WT_KNOWN). locked is the file of `git worktree lock`.
WT_REST = frozenset(("HEAD", "ORIG_HEAD", "FETCH_HEAD", "COMMIT_EDITMSG", "AUTO_MERGE", "REBASE_HEAD", "commondir", "gitdir", "index", "logs", "refs",
                     "config.worktree", "locked"))
# The files in that folder that git writes when it works in the checkout: their dates count as activity in it. Not
# its logs, and not the folder itself: a `git gc` in the repository writes those for every checkout.
WT_STAMPS = ("HEAD", "ORIG_HEAD", "FETCH_HEAD", "COMMIT_EDITMSG", "index", "config.worktree")
# The files in that folder that name commits, besides HEAD and the reflogs (named).
WT_NAMES = ("ORIG_HEAD", "REBASE_HEAD", "FETCH_HEAD")
# A commit that these files or the reflog name, and that is on no remote-tracking branch, can be there as another
# commit (_only_here). That one is made after the commit that it stands for, on another computer, and two clocks
# differ: it is looked for among the commits there that are at most CLOCK_SLACK seconds older than the oldest such
# commit, and among the first NEAR of those, so that the look stays short where thousands of commits came since.
CLOCK_SLACK, NEAR = 86400, 5000
# The entries of that folder which Satellites knows, and what each one says: the first of them that is there is named.
WT_KNOWN = {name: f"{what} is in progress in it ({name} in its git folder)" for what, names in (
    ("a rebase", "rebase-merge rebase-apply"), ("a cherry-pick", "CHERRY_PICK_HEAD"), ("a revert", "REVERT_HEAD"),
    ("a cherry-pick or a revert", "sequencer"), ("a bisect", "BISECT_LOG BISECT_START"),
    ("a merge", "MERGE_HEAD MERGE_MODE MERGE_MSG"), ("the resolution of a conflict", "MERGE_RR")) for name in names.split()}
WT_KNOWN["modules"] = "a submodule is checked out in it, with a repository of its own that a round does not look into"
WT_KNOWN["reftable"] = "its repository keeps its refs in the reftable format, in which a round cannot see whether the checkout has a ref of its own"
WT_KNOWN["info"] = "it has a sparse checkout of its own (git sparse-checkout; info in its git folder): git keeps files of its commit out of it"
WT_KNOWN["sharedindex"] = "its index is split in two files (core.splitIndex; sharedindex in its git folder), and a round reads the checkout only with a whole index"
# git, as it is asked about a checkout: with the file-system monitor and the hooks switched off (GIT_SEAL), and with
# nothing between its look and the files. A cache of the new files or a setting that hides them, and dates that git
# was told to trust, are how a status shows nothing while a file is new or changed.
WT_GIT = GIT_SEAL + ("-c", "core.untrackedCache=false", "-c", "status.showUntrackedFiles=all", "-c", "core.ignoreStat=false",
                     "-c", "core.trustctime=true", "-c", "core.checkStat=default")
# The PATH of the LaunchAgent of the automatic cleanup (its plist), and the git that it finds there. Every look at a
# checkout asks that git, also one that a person starts in a shell with another git first in its PATH: the list on
# the screen is then the list of the LaunchAgent, and the report and the automatic cleanup say the same of one
# checkout. It must know `git worktree list -z` (GIT_LEAST).
AGENT_PATH = "/usr/bin:/bin:/usr/sbin:/sbin"
GIT, GIT_LEAST = shutil.which("git", path=AGENT_PATH) or "git", (2, 36)


class Unsure(Exception):
    """A doubt about a checkout: git failed, or did not end in time, or something says that its answer would not be
    the whole one. The answer is then "unknown", with these words."""


def plain(text):
    """A line as a cleanup prints and writes it: on one line, and as text. A control character becomes "?", and so
    does a byte of a name that is no UTF-8 text. git is asked with -z, so a name in its answer is the name on the
    disk, whatever it holds."""
    return re.sub(r"[\x00-\x1f\x7f]", "?", text).encode("utf-8", "replace").decode("utf-8")


def git(args, seconds=60.0, given=""):
    """(exit code, stdout, the last line of stderr or "") of one git call; (None, "", why) when git could not run, or
    did not end in `seconds`. given: what git reads from its standard input. It runs without a pager, without
    optional locks (it writes nothing) and without replaced objects (git replace: a commit is what was made, and
    pushed), and with GIT_ENV: without the GIT_* variables of the caller and the git config of the system and of
    the user. And it runs in "/", never in the folder that the caller was started in: inside a checkout, git
    answers some questions (ls-files) for that folder alone. Its output is read as it is, not as lines of text: a
    name in it is the name on the disk, also one with a carriage return, or with bytes that are no UTF-8 text."""
    try:
        r = subprocess.run([GIT, "--no-pager", "--no-optional-locks", "--no-replace-objects", *args], capture_output=True, input=given.encode(),
                           timeout=seconds, env=dict(GIT_ENV, PATH=AGENT_PATH), cwd=os.sep)
    except subprocess.TimeoutExpired:
        return None, "", f"it did not end in {seconds:.0f} s"
    except (subprocess.SubprocessError, OSError) as e:
        return None, "", str(e)
    err = r.stderr.decode("utf-8", "replace").strip().splitlines()
    return r.returncode, r.stdout.decode("utf-8", "surrogateescape"), err[-1] if err else ""


def git_asked(run):
    """(the git that answers, as words for a line; True when it is new enough for a look at checkouts: GIT_LEAST).
    run(args, given=""): one git call, as git() answers it; each caller gives its own, with the time that it has
    left."""
    code, out, err = run(["--version"])
    version = re.match(r"git version (\d+)\.(\d+)", out) if code == 0 else None
    asked = f"{out.strip()} ({GIT})" if version else f"{GIT}, which gave no version ({err or f'exit {code}'})"
    return asked, bool(version) and (int(version.group(1)), int(version.group(2))) >= GIT_LEAST


def worktrees_listed(out):
    """The worktrees of a repository as `git worktree list --porcelain -z` prints them, the main one first:
    [{"worktree": its folder, "HEAD": its commit, "branch": its ref, and "locked", "prunable", "bare", "detached"}]."""
    return [dict(field.split(" ", 1) if " " in field else (field, "") for field in block.split("\0") if field)
            for block in out.split("\0\0") if block.strip("\0")]


def status_changes(out):
    """[(the two letters of its state, its path)] of what `git status --porcelain=v1 -z` printed: "??" a new file,
    "!!" one that git ignores; a folder ends with "/". The entry of a renamed file is followed by the name that it
    had before, which is no entry of its own."""
    fields, found, n = out.split("\0"), [], 0
    while n < len(fields):
        entry, n = fields[n], n + 1
        if len(entry) > 3:
            found.append((entry[:2], entry[3:]))
            n += 1 if "R" in entry[:2] or "C" in entry[:2] else 0
    return found


def at_rest(admin):
    """(why the private git folder of a checkout is a doubt, or None; the newest date at which git worked in the
    checkout, by the files of WT_STAMPS). It is a doubt when an operation is in progress, when it holds a ref of its
    own, and when it holds an entry that a checkout at rest does not have: the lock of a git command that runs, or
    that died; a file that Satellites does not know. No status shows what such a folder holds. Raises OSError."""
    def fail(err):
        raise err

    names = sorted(os.listdir(admin))
    stamp = max((os.lstat(os.path.join(admin, n)).st_mtime for n in WT_STAMPS if n in names), default=0.0)
    odd = [n for n in names if n not in WT_REST and not (n == "MERGE_RR" and os.lstat(os.path.join(admin, n)).st_size == 0)]
    if odd:
        known = [n for n in WT_KNOWN if any(o == n or o.startswith(n + ".") for o in odd)]  # sharedindex.<hash> is the second file of a split index
        return WT_KNOWN[known[0]] if known else (f"its git folder holds {odd[0]}, which a checkout at rest does not have: a git command may "
                                                 "be at work in it, or one died there"), stamp
    refs = os.walk(os.path.join(admin, "refs"), onerror=fail) if "refs" in names else ()  # git before 2.44 makes no such folder
    for folder, _, files in refs:
        if files:
            return f"it has a ref of its own ({os.path.relpath(os.path.join(folder, files[0]), admin)}), which a round does not read", stamp
    return None, stamp


def named(admin):
    """What the private git folder of a checkout names besides the commit of its HEAD: [(where, the commits)], for
    its reflogs ("logs": each line holds the commit that the checkout came from, and the one that it went to) and
    for ORIG_HEAD, REBASE_HEAD and FETCH_HEAD. Each file is opened as a plain file, never through a symlink, and read
    line by line as git writes it: a line ends at a line feed, whatever else its text holds. git is not asked for
    the reflog: it leaves out what it cannot read, without a word. Raises Unsure for a line that does not start with
    a commit, and OSError for a file that cannot be read."""
    def fail(err):
        raise err

    logs = os.path.join(admin, "logs")
    files = [("logs", os.path.join(folder, name)) for folder, _, names in (os.walk(logs, onerror=fail) if os.path.lexists(logs) else ()) for name in names]
    found = {}
    for where, file in files + [(name, os.path.join(admin, name)) for name in WT_NAMES if os.path.lexists(os.path.join(admin, name))]:
        fd = os.open(file, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with open(fd, "rb") as f:
            if not stat.S_ISREG(os.fstat(fd).st_mode):
                raise OSError(errno.EINVAL, "it is no plain file", file)
            lines = f.read().split(b"\n")
        for line in filter(None, lines):
            commits = re.match(rb"([0-9a-f]{40,64})(?: ([0-9a-f]{40,64}))?(?=\s|$)", line)
            if not commits:
                raise Unsure(f"{os.path.relpath(file, admin)} in its git folder has a line that names no commit")
            found.setdefault(where, set()).update(c.decode() for c in commits.groups() if c and c.strip(b"0"))
    return sorted(found.items())


def walk(fd):
    """(its path from the top, its name, what lstat says of it, the open folder that it is in) for every entry of an
    open folder, at any depth: the files of a folder before the folders in it, so that a file which says what its
    folder is (the origin file of Satellites) comes before the folders next to it. That open folder is good only
    until the next entry is asked for. No symlink is followed, or opened, and no folder on another disk is entered.
    Raises OSError when a folder cannot be read."""
    def fail(err):
        raise err

    dev = os.fstat(fd).st_dev
    for folder, dirs, files, at in os.fwalk(".", onerror=fail, dir_fd=fd):
        real = []
        for name in files + dirs:
            st = os.lstat(name, dir_fd=at)
            if stat.S_ISDIR(st.st_mode) and st.st_dev == dev:
                real.append(name)
            yield os.path.normpath(os.path.join(folder, name)), name, st, at
        dirs[:] = real  # the walk goes on in real folders of this disk only: it opens no symlink to a folder


def seen(fd, covered, tick=None):
    """(the size of an open checkout in bytes, its newest change, the first file in it that git did not name, or
    None). Every entry is read. covered (or None: nothing is asked): says whether git named a path as a file of the
    commit, as a new one, or as one that it ignores. The .git file of the checkout is its own. A folder is no file:
    git names no empty one. tick() runs every 500 entries (a time budget may raise there). Raises OSError when a
    folder cannot be read."""
    newest, size, skipped = os.fstat(fd).st_mtime, 0, None
    for n, (rel, _, st, _) in enumerate(walk(fd)):
        if tick is not None and n % 500 == 0:
            tick()
        newest, size = max(newest, st.st_mtime), size + st.st_blocks * 512
        if covered is not None and skipped is None and not stat.S_ISDIR(st.st_mode) and rel != ".git" and not covered(rel):
            skipped = rel
    return size, newest, skipped


def checkout_at(entry):
    """(the branch and the commit of a checkout, as its repository records them and as words for a line; the
    commit, or "" before its first one). entry: its record in the list of the worktrees (worktrees_listed)."""
    ref, head = entry.get("branch", ""), entry.get("HEAD", "")
    head = head if re.fullmatch(r"[0-9a-f]{40,64}", head) and head.strip("0") else ""
    at = (f"branch {ref[len('refs/heads/'):]}" if ref.startswith("refs/heads/") else f"no branch (its HEAD names {ref})" if ref else "no branch") \
        + (f", at {head[:7]}" if head else ", no commit yet")
    return at, head


def checkout_state(run, gitdir, path, head):
    """What git, and the private git folder of a checkout, say about it: (whether it holds uncommitted files,
    whether it holds unpushed commits, the newest date at which git worked in it, what tells whether git named a
    file of it, or None where that needs no look). Each of the two answers is "yes", "no" or "unknown", with
    its reason: any doubt is "unknown". gitdir: the git folder of its repository (the .git folder of the main
    checkout; the repository itself where it has no checkout). run(args, given=""): one git call (git). git gets
    the place of the checkout (its .git file and its folder), so it never looks for a repository above it, and it
    is asked only where the settings of the checkout name no command. Raises Unsure, and OSError, for what leaves
    both answers unknown."""
    place = ("--git-dir", os.path.join(path, ".git"), "--work-tree", path)

    def asked(*args, seal=WT_GIT, given=""):
        code, out, err = run([*seal, *place, *args], given)
        if code != 0:
            raise Unsure(f"git {args[0]} failed ({err or f'exit {code}'})")
        return out

    command = command_setting(git_settings(asked("config", "--list", "-z", seal=())))  # its settings, as data: git runs nothing for that
    if command:
        raise Unsure(f"its git config names a command ({command}), and git is not run where it would run one")
    # The checkout and the repository must name each other: its .git file the private git folder, in the listed
    # repository, and that folder the .git file. A copy of a checkout, or a folder that took its place, does not.
    admin, common = (asked("rev-parse", "--path-format=absolute", "--absolute-git-dir", "--git-common-dir").split("\n") + ["", ""])[:2]
    try:
        with open(os.path.join(admin, "gitdir"), encoding="utf-8", errors="replace") as f:
            back = os.path.join(admin, f.read().strip())
        linked = os.path.samefile(common, gitdir) and os.path.samefile(os.path.dirname(admin), os.path.join(gitdir, "worktrees")) \
            and os.path.samefile(back, place[1])
    except OSError:
        linked = False
    if not linked:
        raise Unsure("it is not the checkout that the repository has on record: its .git file and that record do not name each other")
    why, stamp = at_rest(admin)
    if why:
        doubt = Unsure(why)
        doubt.stamp = stamp
        raise doubt
    covered = None
    try:
        uncommitted, covered = _uncommitted(asked, path)
    except (Unsure, OSError) as e:
        uncommitted = f"unknown ({e if isinstance(e, Unsure) else f'cannot read {e.filename}: {e.strerror}'})"
    try:
        unpushed = _unpushed(asked, admin, head)
    except (Unsure, OSError) as e:
        unpushed = f"unknown ({e if isinstance(e, Unsure) else f'cannot read {e.filename}: {e.strerror}'})"
    return uncommitted, unpushed, stamp, covered


def _uncommitted(asked, path):
    """Whether a checkout holds uncommitted files, as git status says: (the answer, what tells whether git named
    a file of the checkout). Every file that is changed, staged or new counts, and every file that git ignores:
    a folder that is ignored as a whole is one entry, and git does not read it. Of a submodule only its commit
    counts ("dirty"): git runs nothing inside it. Raises Unsure for what no status shows: a file that git was
    told not to look at, something in the folder of a submodule."""
    found = status_changes(asked("status", "--porcelain=v1", "-z", "--ignored=matching", "--untracked-files=all", "--ignore-submodules=dirty"))
    ignored = [name for state, name in found if state == "!!"]
    changed = [name for state, name in found if state != "!!"]
    some = f"{', '.join(ignored[:3])}{', ...' if len(ignored) > 3 else ''}"  # the first three that git ignores: a folder that it ignores as a whole by its name
    if changed:
        return (f"yes ({len(changed)} changed or new: {changed[0]}{', ...' if len(changed) > 1 else ''}"
                + (f"; and {len(ignored)} that git ignores: {some}" if ignored else "") + ")"), None
    # What that status cannot show. Every file of the index must be a plain one ("H"): "S" is skip-worktree, a
    # small letter assume-unchanged. And git looks at nothing in the folder of a submodule.
    tracked, folders = set(), {name for name in ignored if name.endswith("/")}
    for entry in filter(None, asked("ls-files", "-z", "-v", "-s").split("\0")):
        meta, _, name = entry.partition("\t")
        tracked.add(name)
        if not meta.startswith("H "):
            raise Unsure(f"git was told not to look at a file in it (skip-worktree or assume-unchanged: {name})")
        sub = os.path.join(path, name)
        if meta.split()[1:2] == ["160000"]:
            folders.add(name + "/")
            if not os.path.islink(sub) and os.path.isdir(sub) and os.listdir(sub):
                raise Unsure(f"the folder of its submodule {name} holds something, and no git status looks into it")
    names = {unicodedata.normalize("NFC", name) for name in tracked.union(ignored)}
    folders = {unicodedata.normalize("NFC", name) for name in folders}

    def covered(rel):
        """True when git named this file: as a file of the commit, as one that it ignores, or in a folder that
        it ignores as a whole (or that is the folder of a submodule)."""
        rel = unicodedata.normalize("NFC", rel)
        steps = rel.split(os.sep)
        return rel in names or any(os.sep.join(steps[:n]) + "/" in folders for n in range(1, len(steps)))

    if ignored:
        return f"yes (only what git ignores: {some})", covered
    return "no", covered


def changes(out):
    """{commit: its changes} of what `git diff-tree --stdin -r --raw -z` printed for a list of commits (_only_here has
    the other options): for each commit with one parent, or with none, that changed a file, the set of (the modes
    and the content of a file before and after, as git names them, with the kind of change; its path). A merge has
    no entry, and neither has a commit that changed no file. Raises Unsure for output of another form: git prints
    a line that it cannot read as it got it."""
    fields, found, commit, n = out.split("\0"), {}, None, 0
    if fields[-1] == "":
        fields.pop()
    while n < len(fields):
        field, n = fields[n], n + 1
        if re.fullmatch(r"[0-9a-f]{40,64}", field):
            commit = found.setdefault(field, set())
        elif field.startswith(":") and commit is not None and n < len(fields):
            commit.add((field, fields[n]))
            n += 1
        else:
            raise Unsure("git diff-tree gave no list of changes")
    return found


def _only_here(asked, commits, n):
    """How many of the commits that a checkout was at are on no remote-tracking branch, and are not there as another
    commit either (commits: the ones that its private git folder names, of which n, with the commits before them,
    are on no remote-tracking branch). A squash merge, a rebase or a cherry-pick on the remote makes a new commit
    of a branch, and the remote then deletes the branch: after `git fetch --prune` only the checkout still names
    the commits that were pushed. Such a commit is there as another commit when a commit on a remote-tracking
    branch holds exactly the same files (the same tree), or makes the same change to every file that it changed,
    from the same content to the same content (that commit may change other files too). Both are told by the names
    that git gives to content: nothing is compared by its look, so a commit whose files and whose change differ
    from every commit there, in one byte, counts. Each commit is asked for itself: one that was never pushed counts
    next to one that was merged, and so does a commit of a branch before its last one, whose files are in no
    commit there. The other commit is looked for among the first NEAR commits there that are not older than
    CLOCK_SLACK before the oldest of these; more than NEAR commits are not looked for at all, and all count. Raises
    Unsure where git gives no such answer."""
    name = re.compile(r"[0-9a-f]{40,64}")

    def listed(form, *args, given=""):
        """[[commit, tree, ...]] of one git rev-list call that prints a line of this form for each commit."""
        rows = [line.split(" ") for line in asked("rev-list", "--no-commit-header", f"--format={form}", *args, given=given).split("\n") if line]
        if not all(len(row) == len(form.split()) and name.fullmatch(row[0]) and name.fullmatch(row[1]) and all(more.isdigit() for more in row[2:])
                   for row in rows):
            raise Unsure("git rev-list gave no list of commits")
        return rows

    if n > NEAR:
        return n
    was = listed("%H %T %ct", "--stdin", "--not", "--remotes", given="".join(c + "\n" for c in commits))
    if len(was) != n:
        raise Unsure("git rev-list gave another list of commits than it counted")
    since = f"--since={max(min(int(date) for _, _, date in was) - CLOCK_SLACK, 0)}"
    more = asked("rev-list", "--count", since, "--remotes").strip()
    if not more.isdigit():
        raise Unsure("git rev-list gave no number")
    there = listed("%H %T", since, f"--skip={max(int(more) - NEAR, 0)}", "--remotes")  # the oldest of them: git lists the newest first
    trees = {tree for _, tree in there}
    left = [commit for commit, tree, _ in was if tree not in trees]
    if left and there:
        # Every change of a commit, by full names: also the commit of a submodule that the repository tells git to ignore
        # (submodule.<name>.ignore, or a rule in .gitmodules), which git would leave out of the list without a word.
        diffs = changes(asked("diff-tree", "--stdin", "-r", "--raw", "-z", "--no-abbrev", "--no-renames", "--root", "--ignore-submodules=none",
                              given="".join(c + "\n" for c in left + [commit for commit, _ in there])))
        theirs = [diffs[commit] for commit, _ in there if diffs.get(commit)]
        left = [commit for commit in left if not diffs.get(commit) or not any(diffs[commit] <= other for other in theirs)]
    return len(left)


def _unpushed(asked, admin, head):
    """Whether a checkout holds unpushed commits: its commit (head, or "" before its first one), and every commit
    that its private git folder names (named: its reflog, ORIG_HEAD, REBASE_HEAD, FETCH_HEAD), must be on a
    remote-tracking branch of the repository, as of its last fetch or push. A commit that it was at may be there
    as another commit instead, with the same files or the same change to the same files (_only_here): the answer
    is then "no", and says so. Its own commit must be there itself. Raises Unsure for a commit that git cannot
    read, and where git gives no number; named raises for a reflog that cannot be read."""
    groups = named(admin)
    every = sorted({c for _, commits in groups for c in commits}.union([head] if head else []))
    if not every:
        return "no (it has no commit yet)"
    answers = [line.split(" ") for line in asked("cat-file", "--batch-check", given="".join(c + "\n" for c in every)).split("\n") if line]
    if [answer[0] for answer in answers] != every:
        raise Unsure("git cat-file gave no answer for each commit that it names")
    missing = [answer[0] for answer in answers if answer[1:] == ["missing"]]
    if missing:
        where = next((where for where, commits in groups if missing[0] in commits), "HEAD")
        raise Unsure(f"git cannot read a commit that {'its reflog' if where == 'logs' else where} names ({missing[0][:7]})")

    def count(commits):
        out = asked("rev-list", "--count", "--stdin", "--not", "--remotes", given="".join(c + "\n" for c in commits)).strip()
        if not out.isdigit():
            raise Unsure("git rev-list gave no number")
        return int(out)

    n = count([head]) if head else 0
    if n:
        return f"yes ({n} commit{'' if n == 1 else 's'} of it on no remote-tracking branch)"
    n = count(every)
    if not n:
        return "no"
    try:
        left = _only_here(asked, every, n)
    except Unsure:
        left = n  # git did not say whether one of them is there as another commit: each of them counts
    if left:
        return f"yes ({n} commit{'' if n == 1 else 's'} that it was at, on no remote-tracking branch: its reflog, ORIG_HEAD, REBASE_HEAD or FETCH_HEAD names them)"
    return (f"no ({n} commit{' that it was at is' if n == 1 else 's that it was at are'} on a remote-tracking branch as "
            f"{'another commit' if n == 1 else 'other commits'}, with the same files or the same change to the same files)")


def checkout_look(run, gitdir, path, entry, tick=None):
    """One linked worktree of a repository, and no change to it: (whether it holds uncommitted files, whether it
    holds unpushed commits, its size in bytes, its newest change, why both answers are unknown or None). The two
    answers are the ones of checkout_state, each "yes", "no" or "unknown" with its reason; and "unknown" too for a
    file in it that git did not name, and for a folder that is gone or cannot be read. The size and the newest
    change are None when its folder is gone, or cannot be read whole. gitdir: the git folder of its repository;
    entry: its record in the list of the worktrees (worktrees_listed); run and tick: as for checkout_state and
    seen. It holds no verdict: a person decides."""
    head = checkout_at(entry)[1]
    both = uncommitted = unpushed = size = newest = fd = None
    if "prunable" in entry:  # no advice to prune: git worktree prune drops the record of every such checkout of the repository at once
        both = "git has a record of it, but its folder is not there, or is not this checkout anymore"
    else:
        try:
            fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        except OSError:
            both = "it is not a real folder that you can open (a symlink, or a folder that is gone)"
    if fd is not None:
        try:
            stamp, covered = 0.0, None
            try:
                uncommitted, unpushed, stamp, covered = checkout_state(run, gitdir, path, head)
            except Unsure as e:
                both, stamp = str(e), getattr(e, "stamp", 0.0)
            except OSError as e:
                both = f"cannot read {e.filename or 'its git folder'}: {e.strerror or e}"
            try:
                size, newest, skipped = seen(fd, covered, tick)
                newest = max(newest, stamp)
                if skipped is not None:
                    uncommitted = f"unknown (it holds a file that git did not name: {skipped})"
            except OSError as e:
                size = newest = None
                uncommitted = f"unknown (cannot read all of it: {e.filename or path}: {e.strerror or e})"
        finally:
            os.close(fd)
    if both:
        uncommitted = unpushed = f"unknown ({both})"
    return uncommitted, unpushed, size, newest, both


# ---------------------------------------------------------------- idle and in use
#
# The checks behind dev-cleanup's would-delete lines. `job-sim delete` runs the
# same ones for one simulator.

# lsof and ps print a non-ASCII path with escapes in the C locale; such a path would never match.
UTF8_ENV = dict(os.environ, LC_ALL="en_US.UTF-8", LANG="en_US.UTF-8")


class ScanFailed(Exception):
    """lsof or ps failed: nothing may be called unused."""


USED = "a process has a file open in it, or names it"
UNSEEN = ("lsof prints its name in another form (a backslash, a tab, a character that it takes for unprintable), so nothing "
          "shows whether a process has a file open in it")


def kernel_path(where):
    """The path that the kernel gives for an open folder or file (F_GETPATH; where: its descriptor, or a path to
    open): the one that lsof prints for what is open in it, however a path to it is written (through
    /System/Volumes/Data, in the other Unicode form, in other letter case). None when the kernel cannot be asked."""
    try:
        fd = where if isinstance(where, int) else os.open(where, os.O_RDONLY | os.O_NONBLOCK)
        try:
            return os.fsdecode(fcntl.fcntl(fd, fcntl.F_GETPATH, bytes(1024)).split(b"\0")[0])
        finally:
            if fd != where:
                os.close(fd)
    except OSError:
        return None


# The operators of a shell: ; & | && || > < and parentheses. One ends a word of a command line like a space, and
# starts the next one.
SHELL_OPS = ";&|<>()"
# The home folder, as a command line names it with "~/": in small letters, like the command lines that InUse compares.
HOMES = tuple({HOME.lower(), os.path.realpath(HOME).lower()})


def _names(line, cwd, path):
    """True when a word of a command line names the path or something in it: an absolute word as it is, any other one
    as a path from the folder that its process works in (cwd; None when lsof does not show that folder: such a word is
    not read so). A word that starts with "~/" is read as a path from the home folder too: a shell reads it so when
    it runs that word (`sh -c 'cd ~/folder && ...'`). All are read without "//", "/./" and "..". A word starts after
    each space, "=" or quote (in the words that a shell was given, sh -c, a path can stand in quotes), after each
    operator of a shell (SHELL_OPS: "ls path;" names the path like "ls path ;", and so does "cat<path"), and after a
    line break, which ps prints as \\012, whatever comes next: a name can start with "-", a space or a quote. It is
    read up to each space, quote or operator that follows, within the longest path (1024 characters), and to the end,
    each way on its own: a name can hold any number of such characters, and a ".." in a later argument takes nothing
    away from it. Where the line does not show which of these words is the name, each one counts."""
    line, leaf = line.replace("\\012", " "), os.path.basename(path)
    for m in re.finditer(rf"""[\s='"{SHELL_OPS}]""", line):
        rest = line[m.end():m.end() + 1024]
        ways = [(os.sep if rest.startswith(os.sep) else cwd, rest)] + [(home, rest[2:]) for home in HOMES if rest.startswith("~/")]
        for base, rest in ways:
            # (normpath only takes away: a way that does not end with the name of the folder, and holds it nowhere before a "/", names no such path)
            near, at = base and leaf + os.sep in base + os.sep, rest.find(leaf + os.sep)
            if not base or not (near or leaf in rest):
                continue
            for end in [e.start() for e in re.finditer(rf"""[\s'"{SHELL_OPS}]""", rest)] + [len(rest)]:
                named = os.path.normpath(os.path.join(base, rest[:end].lstrip(os.sep))) if near or 0 <= at < end or rest.endswith(leaf, 0, end) else ""
                if named.startswith(path) and named[len(path):len(path) + 1] in ("", "/", " ", '"', "'", *SHELL_OPS):
                    return True
    return False


def own_line():
    """The pids of this process and of every process that started it."""
    pids, pid = {os.getpid()}, os.getppid()
    while pid > 1 and pid not in pids:
        pids.add(pid)
        p = proc_info(pid)
        pid = p.ppid if p else 0
    return pids


class InUse:
    """One listing of every open file (lsof) and every command line (ps). `asked` is the path or
    the UDID that a delete command was asked for: the process that asks names it, and so may
    the shells that run that command. Only those words, "delete <asked>", are left out of the
    command lines of this process and of the processes that started it. Any other mention
    there counts, as it does in the report: a script that was given the folder as its own
    argument uses it. Compared without regard to letter case (a disk that ignores case opens
    one file under several spellings), so it errs on the side of "in use"."""

    def __init__(self, asked=None):
        try:
            lsof = subprocess.run(["/usr/sbin/lsof", "-nP", "-w", "-Fpfn"], capture_output=True, text=True,
                                  errors="replace", timeout=120, env=UTF8_ENV)
            ps = subprocess.run(["/bin/ps", "-Aww", "-o", "pid=,args="], capture_output=True, text=True,
                                errors="replace", timeout=30, env=UTF8_ENV)
        except (subprocess.SubprocessError, OSError) as e:
            raise ScanFailed(f"process scan failed: {e}")
        # A listing that does not show this process, or that does not end with a whole line (it was cut off), is incomplete.
        # So is one of lsof that does not end with a whole entry: each open file is a line "f<descriptor>", then its name, "n<path>".
        if lsof.returncode != 0 or ps.returncode != 0 or f"\np{os.getpid()}\n" not in "\n" + lsof.stdout or \
                not re.search(rf"(?m)^\s*{os.getpid()}\s", ps.stdout) or not lsof.stdout.endswith("\n") or not ps.stdout.endswith("\n") or \
                not lsof.stdout[lsof.stdout.rfind("\n", 0, -1) + 1:].startswith("n"):
            raise ScanFailed(f"process scan incomplete (lsof exit {lsof.returncode}, ps exit {ps.returncode})")
        mine = own_line() if asked else set()
        # The request, as a shell shows it: after "delete", with quotes or a comma around it at most.
        request = re.compile(r"""delete[\s"',\\]+""" + re.escape(asked or "") + r"""(?=$|[\s"',\\\]])""", re.I)
        files = lsof.stdout.lower() + "\n"
        cwds = dict(re.findall(r"(?m)^p(\d+)\n(?:[^p\n].*\n)*?fcwd\nn(.*)$", files))  # {pid: the folder that the process works in}
        lines, self.lines = [], []  # self.lines: (the folder that the process works in, or None when lsof does not show it; its command line)
        for line in ps.stdout.splitlines():
            pid = (line.split(None, 1) or [""])[0]
            lines.append(request.sub("delete", line) if pid.isdigit() and int(pid) in mine else line)
            self.lines.append((cwds.get(pid), lines[-1].lower()))
        self.commands = "\n".join(lines).lower()
        # This process uses nothing that it looks at (the automatic cleanup holds its folders open): its part is kept apart.
        own = re.search(rf"(?m)^p{os.getpid()}\n(?:[^p\n].*\n)*", files)
        self.own, self.open_files = own.group(0), files[:own.start()] + files[own.end():]

    def uses(self, paths, udid=None, held=None):
        """Why the folder that these paths name counts as in use (USED or UNSEEN), or None. Used: a process has a
        file open in it, or names it (or the UDID) on its command line; an argument is read without "//" and "/./",
        also inside quotes, and a relative one as a path from the folder that its process works in (_names). The
        folder is looked for under the path that the kernel gives for it too (kernel_path): open files are told by
        that one, not by the way a path is written. Unseen: lsof prints that path in another form, so its listing
        can never show a file in the folder; nothing is unused then.
        held: the folder, open in this process since before the listing: the listing must show it under that path."""
        mine = kernel_path(held) if held is not None else None
        real = {r for r in [mine] + [kernel_path(p) for p in paths] if r}
        if (held is not None and f"\nn{(mine or '').lower()}\n" not in self.own) or any(re.search(r"[\x00-\x1f\x7f\\]", r) for r in real):
            return UNSEEN
        for path in {p.lower() for p in real.union(paths)}:
            if f"\nn{path}/" in self.open_files or f"\nn{path}\n" in self.open_files or path in self.commands:
                return USED
            if any(os.path.basename(path) in line and _names(line, cwd, path) for cwd, line in self.lines):
                return USED
        return USED if udid and udid.lower() in self.commands else None


def quiet_since(path, seconds, max_depth=None, tick=None, inspect=None):
    """(why, last_change) for one item. why is None when nothing inside changed for `seconds`
    and nothing inside is on another disk; else the first reason found. Never follows a
    symlink. tick() runs every 200 folders (a time budget may raise there). inspect(folder,
    name, lstat) may return a reason for one entry. last_change: the newest change seen.
    Without max_depth every folder inside is read: only that proves an item idle. With
    max_depth, folders below that depth are not read: a quick look for a report line, never
    a reason to delete (what was not read may have changed)."""
    cutoff = time.time() - seconds
    top = os.lstat(path)
    last = top.st_mtime
    if top.st_mtime > cutoff:
        return "changed recently", last
    if not stat.S_ISDIR(top.st_mode):
        return None, last
    base = path.rstrip(os.sep).count(os.sep)

    def fail(err):
        raise err

    for n, (root, dirs, files) in enumerate(os.walk(path, onerror=fail)):
        if tick is not None and n % 200 == 0:
            tick()
        keep = []
        for name in dirs + files:
            try:
                st = os.lstat(os.path.join(root, name))
            except FileNotFoundError:
                continue
            last = max(last, st.st_mtime)
            why = inspect(root, name, st) if inspect is not None else None
            if why:
                return why, last
            if st.st_mtime > cutoff:
                return "changed recently", last
            if st.st_dev != top.st_dev:
                return "holds another disk", last
            if name in dirs and stat.S_ISDIR(st.st_mode):
                keep.append(name)
        dirs[:] = keep if max_depth is None or root.count(os.sep) - base < max_depth else []
    return None, last
