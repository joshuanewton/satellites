"""Test helper for tests/run.sh (test_memguard_groups). It needs the fake HOME of the tests.

  groups.py REPO CASE

Starts harmless registered process groups, loads memguard --apply --once in this process (which
stands for the outer wrapper: it registers the first group), and prints every signal that
memguard sent and which of the processes still run.
  leader   rule 1. The leader of the group holds 350 MB, a child in the same group 300 MB. Both
           are over the limit; the leader is the larger one.
  nested   rule 2. A wrapper (in a registered group of its own) started and registered a second
           group, whose leader has ended: a 300 MB worker is left in it. Only the wrapper proves
           that second group.
  exited   rule 1. One process of the group ends between the reading of the processes and the
           look at its arguments.
"""
import importlib.machinery
import importlib.util
import os
import signal
import subprocess
import sys
import time

repo, case = sys.argv[1:3]
sys.path.insert(0, os.path.join(repo, "scripts", "lib"))
import satlib  # noqa: E402

BIG = 'import os, time; b = b"x" * (300 << 20); print(os.getpid(), flush=True); time.sleep(120)'
job = satlib.job_id()
started, watch = [], {}  # every group that this helper must end; the processes to report on

if case == "leader":
    prog = ('import subprocess, sys, time; b = b"x" * (350 << 20); '
            'subprocess.Popen([sys.executable, "-c", sys.argv[1]]); time.sleep(120)')
    top = subprocess.Popen([sys.executable, "-c", prog, BIG], stdout=subprocess.PIPE, start_new_session=True)
    watch = {"leader": top.pid, "child": int(top.stdout.readline())}
    time.sleep(0.5)  # the memory of both is in place
    assert satlib.register_group(top.pid, "test", job)
    started.append(top.pid)
elif case == "nested":
    # The wrapper: starts a group whose leader leaves a worker behind and ends, registers that
    # group (so the wrapper is the owner of its record), never reaps the leader, and waits.
    wrapper = '''import os, subprocess, sys, time
sys.path.insert(0, sys.argv[1])
import satlib
p = subprocess.Popen(["sh", "-c", '"$0" -c "$1" & sleep 1; exit 0', sys.executable, sys.argv[2]], start_new_session=True)
assert satlib.register_group(p.pid, "inner", satlib.job_id())
print(p.pid, flush=True)
time.sleep(120)'''
    top = subprocess.Popen([sys.executable, "-c", wrapper, os.path.join(repo, "scripts", "lib"), BIG],
                           stdout=subprocess.PIPE, start_new_session=True)
    inner = int(top.stdout.readline())
    watch = {"wrapper": top.pid, "worker": int(top.stdout.readline())}
    assert satlib.register_group(top.pid, "outer", job)
    started += [top.pid, inner]
    time.sleep(1.5)  # the leader of the inner group has ended; the worker's memory is in place
else:
    top = subprocess.Popen(["sh", "-c", '"$0" -c "$1" & wait', sys.executable, BIG], stdout=subprocess.PIPE,
                           start_new_session=True)
    watch = {"member": int(top.stdout.readline())}
    time.sleep(0.5)
    assert satlib.register_group(top.pid, "test", job)
    started.append(top.pid)

send_to_process, send_to_group, sent = os.kill, os.killpg, []


def spy_process(pid, sig):
    if sig:
        sent.append(("process", pid, int(sig)))
    return send_to_process(pid, sig)


def spy_group(pgid, sig):
    if sig:
        sent.append(("group", {top.pid: "first"}.get(pgid, "second"), int(sig)))
    return send_to_group(pgid, sig)


os.kill, os.killpg = spy_process, spy_group
real_processes, real_sysctl = satlib.processes, satlib.sysctl_int
gone = subprocess.Popen(["true"])  # a process of this user that has ended: its pid is free now
gone.wait()


def processes(uid=None):
    out = real_processes(uid)
    if case == "exited":  # as if it was still there when the processes were read, in the registered group
        out.append(satlib.Proc(gone.pid, top.pid, top.pid, os.getuid(), "true", (1, 1), 0.1))
    return out


def sysctl_int(name, default=0):
    if case == "nested" and name == "kern.memorystatus_vm_pressure_level":
        return 4  # critical: the pressure rule acts
    return real_sysctl(name, default)


satlib.processes, satlib.sysctl_int = processes, sysctl_int
path = os.path.join(repo, "scripts", "memguard")
sys.argv = [path, "--apply", "--once"]
loader = importlib.machinery.SourceFileLoader("memguard_under_test", path)
loader.exec_module(importlib.util.module_from_spec(importlib.util.spec_from_loader("memguard_under_test", loader)))

print("signals:", sent)
deadline = time.monotonic() + (10 if sent else 0.6)  # after a signal: up to 10 s until the processes are gone
runs = dict.fromkeys(watch, True)
while any(runs.values()) and time.monotonic() < deadline:
    time.sleep(0.2)
    for name, pid in watch.items():
        try:
            send_to_process(pid, 0)
            info = satlib.proc_info(pid)
            runs[name] = info is not None and not info.zombie
        except ProcessLookupError:
            runs[name] = False
for name in watch:
    print(f"{name}:", "runs" if runs[name] else "gone")
for pgid in started:
    try:
        send_to_group(pgid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass
top.wait()
