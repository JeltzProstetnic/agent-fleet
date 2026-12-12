"""Stopping a project's background jobs from its chat tab (CFG-1472). The user 2026-12-12: "after a session no longer exists for a
chat tab, it should be removed, unless it has running background processes. clicking x should then ask if the background processes
should be killed or if the user just wants to hide the tab or cancel".

A job is a tmux-launch.sh session (the tabs' jobs, aos/agents.py jobs_by_project: a key is `<tmux session>@<started>`). The pane
shell runs the job in its own process group and forwards HUP, TERM and INT to it (tmux-launch.sh exit_file_prelude, CFG-1463), so
the proper stop is the one a relaunch does (relaunch_end_old): TERM to the pane's process group — and CONT, for a stopped job —
after which the pane writes the log's EXIT_CODE line and its exit file, marks the GPI op done and its session closes by itself.
`tmux kill-session` alone is NOT the stop: it only hangs up the pane shell, and whether the job ends then depends on that
forwarding. A job that ignores TERM gets KILL after TERM_WAIT s, its session with it. Runners are passed in; nothing here reads a
job's log or types into a session."""
import os
import signal
import subprocess
import time

TERM_WAIT = 8.0    # s a job gets to end on TERM before KILL
POLL = 0.2


def _tmux(run, *args):
    try:
        return run(["tmux", *args], capture_output=True, text=True, timeout=5)
    except (OSError, subprocess.SubprocessError):
        return None


def pane_pids(name, run=subprocess.run):
    """The pane shells of tmux session `name` — exact (`=<name>:`: a plain -t prefix-matches a sibling, CFG-616), else []."""
    r = _tmux(run, "list-panes", "-s", "-t", f"={name}:", "-F", "#{pane_pid}")
    if r is None or r.returncode != 0:
        return []
    return [int(p) for p in r.stdout.split() if p.isdigit()]


def alive(pid):
    """The process is there and no zombie (a pane shell is reaped by tmux; a test's child by the test)."""
    try:
        with open(f"/proc/{pid}/stat", encoding="utf-8", errors="replace") as fh:
            return fh.read().rsplit(") ", 1)[-1].split()[0] != "Z"
    except OSError:
        try:
            os.kill(pid, 0)
            return True
        except OSError:
            return False


def _group(pid, sig, kill):
    try:
        kill(pid, sig)
        return True
    except (ProcessLookupError, PermissionError):
        return False


def stop(name, run=subprocess.run, kill=os.killpg, sleep=time.sleep, now=time.monotonic, wait=TERM_WAIT, is_alive=alive):
    """Stop the job of tmux session `name` properly: TERM (+ CONT) to each pane's process group, up to `wait` s for the panes to end,
    else KILL the groups and the session. → {"job": name, "ok", "how": "gone" | "term" | "kill", "detail"}."""
    pids = pane_pids(name, run)
    if not pids:
        return {"job": name, "ok": True, "how": "gone", "detail": "its tmux session is already gone"}
    for p in pids:
        _group(p, signal.SIGTERM, kill)
        _group(p, signal.SIGCONT, kill)
    end = now() + wait
    while now() < end:
        if not any(is_alive(p) for p in pids):
            return {"job": name, "ok": True, "how": "term", "detail": "ended on TERM; its log carries its EXIT_CODE line"}
        sleep(POLL)
    for p in pids:
        _group(p, signal.SIGKILL, kill)
    _tmux(run, "kill-session", "-t", f"={name}")
    sleep(POLL)
    left = [p for p in pids if is_alive(p)]
    if left:
        return {"job": name, "ok": False, "how": "kill", "detail": f"could not be stopped: pid {left[0]} is still there"}
    return {"job": name, "ok": True, "how": "kill", "detail": f"did not end on TERM within {wait:g} s — killed, its session with it"}
