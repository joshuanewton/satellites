"""Test helper for tests/run.sh (test_memguard_recheck). It needs the fake HOME of the tests.

  recheck.py REPO CASE RULE UDID

Starts one harmless registered process group (a small leader and a 300 MB member), loads
memguard --apply --once in this process, and makes one change between the look that chooses
the target and the signal:
  none     no change (the member, or its group, must be stopped)
  record   the group's record is replaced by another one (as when the group id was reused)
  protect  the simulator that the member names in its arguments becomes protected
  reused   the member's pid is another process now (another start time)
  joined   one more group joins the job, and it names a protected simulator in its arguments
  recovered  the memory pressure is over: the kernel's level is normal again (rule 2 only)
  shrunk   the job's processes hold almost no memory any more (rule 2 only)
RULE: process (rule 1: one process over the limit) or job (rule 2: pressure, the largest job).
Prints every signal that memguard sent ("signals: [...]") and whether the member still runs.
"""
import importlib.machinery
import importlib.util
import os
import signal
import subprocess
import sys
import time

repo, case, rule, udid = sys.argv[1:5]
sys.path.insert(0, os.path.join(repo, "scripts", "lib"))
import satlib  # noqa: E402

prog = 'import os, time; b = b"x" * (300 << 20); print(os.getpid(), flush=True); time.sleep(120)'
leader = subprocess.Popen(["sh", "-c", '"$0" -c "$1" -destination "id=$2" & wait', sys.executable, prog, udid],
                          stdout=subprocess.PIPE, start_new_session=True)
member = int(leader.stdout.readline())
time.sleep(0.5)  # the member's memory is in place
job = satlib.job_id()
assert satlib.register_group(leader.pid, "test", job)

send_to_process, send_to_group, sent = os.kill, os.killpg, []


def spy_process(pid, sig):
    if sig:
        sent.append(("process", "member" if pid == member else pid, int(sig)))
    return send_to_process(pid, sig)


def spy_group(pgid, sig):
    if sig:
        sent.append(("group", "registered" if pgid == leader.pid else pgid, int(sig)))
    return send_to_group(pgid, sig)


os.kill, os.killpg = spy_process, spy_group

# memguard reads PROTECTED_SIMS right after the look that chooses its target. The change is made
# at the end of that first read: the first look is over, and the signal has not been sent.
changed, joined = [], []
real_protected, real_processes, real_sysctl = satlib.current_protected, satlib.processes, satlib.sysctl_int


def change(protected):
    if case == "record":
        with open(os.path.join(satlib.GROUPS_DIR, str(leader.pid)), "w") as f:
            f.write("1 2 3 otherjob - someone else\n")
    elif case == "protect":
        with open(satlib.CONFIG, "a") as f:
            f.write(f"PROTECTED_SIMS={udid}\n")
    elif case == "joined":
        more = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(120)", "-destination",
                                 f"id={sorted(protected)[0]}"], start_new_session=True)
        joined.append(more)
        assert satlib.register_group(more.pid, "test", job)


def protected_then_change():
    out = real_protected()
    if not changed:
        changed.append(True)
        change(out)
    return out


def processes(uid=None):
    out = real_processes(uid)
    if changed and case == "reused":
        for p in out:
            if p.pid == member:
                p.start = (p.start[0] + 1, p.start[1])
    if changed and case == "shrunk":
        for p in out:
            if p.pgid == leader.pid:
                p.mb = 1.0
    return out


def sysctl_int(name, default=0):
    if rule == "job" and name == "kern.memorystatus_vm_pressure_level":
        return 1 if changed and case == "recovered" else 4  # 4 is critical: the pressure rule acts
    return real_sysctl(name, default)


satlib.current_protected, satlib.processes, satlib.sysctl_int = protected_then_change, processes, sysctl_int
path = os.path.join(repo, "scripts", "memguard")
sys.argv = [path, "--apply", "--once"]
loader = importlib.machinery.SourceFileLoader("memguard_under_test", path)
loader.exec_module(importlib.util.module_from_spec(importlib.util.spec_from_loader("memguard_under_test", loader)))

print("signals:", sent)
runs, tries = True, 50 if sent else 3  # after a signal: up to 10 s until the member is gone
while runs and tries:
    time.sleep(0.2)
    tries -= 1
    try:
        send_to_process(member, 0)
    except ProcessLookupError:
        runs = False
print("member: runs" if runs else "member: gone")
for started in [leader] + joined:
    try:
        send_to_group(started.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    started.wait()
