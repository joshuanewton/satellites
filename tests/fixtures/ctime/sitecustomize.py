"""A stand-in for one date of a file, in every Python process that tests/run.sh starts (it puts this folder into
PYTHONPATH). The tests age a file with touch, which sets the date of the change of its content (mtime). The date of
the change of its record (ctime) is set by the kernel, always to now: no test can make it old. The automatic cleanup
counts the newer of the two dates, so here the ctime of a file reads as its mtime, and a file that a test aged looks
old. The test of the ctime itself (test_auto_cleanup_ctime) runs a round without this folder. The install check
(.github/workflows/install.yml) names this folder for one dry run on a real disk."""
import os

_KEEP = ("st_mode", "st_ino", "st_dev", "st_nlink", "st_uid", "st_gid", "st_size")
_MORE = [name for name in dir(os.stat_result) if name.startswith("st_") and name not in _KEEP]


def _as_mtime(st):
    fields = list(st[:10])
    fields[9] = fields[8]  # the whole seconds of the ctime, as of the mtime
    more = {name: getattr(st, name) for name in _MORE}
    more.update(st_ctime=st.st_mtime, st_ctime_ns=st.st_mtime_ns)
    return os.stat_result(fields, more)


class _StandIn:
    """os.stat, os.lstat or os.fstat with that one date changed. An object, not a function: pathlib keeps os.stat as
    an attribute of a class, where a function would be bound as a method."""

    def __init__(self, real):
        self.real = real

    def __call__(self, *args, **kwargs):
        return _as_mtime(self.real(*args, **kwargs))


os.stat, os.lstat, os.fstat = _StandIn(os.stat), _StandIn(os.lstat), _StandIn(os.fstat)
