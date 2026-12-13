"""Test stub for the dates of files. tests/run.sh puts this folder in PYTHONPATH, so every Python
script of a test loads this file when it starts.

Satellites counts an item as changed at the newer of two dates: the date of its content (mtime)
and the date of its entry (ctime). No tool can set a ctime back, so a test cannot make a
fixture that is old by both: the real rule would call every fixture new. With this stub,
os.lstat gives the mtime of a file as its ctime too, and `touch -t` makes a fixture old.
A test of the rule itself sets STUB_CTIME=real: then nothing is changed here.
"""

import functools
import os

if os.environ.get("STUB_CTIME") != "real":
    _lstat = os.lstat

    def lstat(path, *, dir_fd=None):
        st = _lstat(path, dir_fd=dir_fd)
        kind, (fields, more) = st.__reduce__()  # the ten numbered fields (8: mtime, 9: ctime), then the named ones
        return kind(fields[:9] + (fields[8],), dict(more, st_ctime=more["st_mtime"], st_ctime_ns=more["st_mtime_ns"]))

    # Not the plain function: a class that keeps os.lstat as an attribute (pathlib does) would bind it as a method.
    os.lstat = functools.partial(lstat)
