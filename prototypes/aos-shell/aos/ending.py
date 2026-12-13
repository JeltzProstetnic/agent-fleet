"""Is a session shutting down, and how AFOS's own end / interrupt jobs went (CFG-1451).

The user 2026-12-11: "click on close on a session tab should end the session, not kill the window. and the user should be
asked: do you want to end this session yes no"; "on yes the x should go red and blink and on repeated click a messagebox
telling user \"session is already shutting down, interrupt shutdown yes no\"."

The × is red from the session's REAL state, so a reloaded page shows it too. A shutdown is under way when one of these holds:
  - AFOS's own job for the project runs (`fleet-session.sh stop` = remote-session.sh end-exit, or an interrupt under way);
  - a LIVE remote-session driver holds the session (`driver.<pid>` in the shutdown-follow dir, CFG-1277: driver pid, its
    start ticks, the action, the epoch — live while the pid is alive with that start time, as rs_driver_live judges it);
  - a shutdown-follow watcher record (`<pid>` in the same dir: the user's own `end` / `cls` armed by the prompt hook, or
    the Stop hook's arm) is fresh — within the longest a watcher lives (sf_record_fresh: WAIT + CLEAR_WAIT + EXIT_WAIT + 60 s).
Pure functions; the clock is passed in. The follow dir is the hooks' own (SHUTDOWN_FOLLOW_DIR, else ~/.local/state/shutdown-follow).

CFG-1477 — the user 2026-12-12 ~18:26: "the x blinking red and \"this session is shutting down\" is wrong for a session that is
clearing and restarting, should be yellow loop circle blinking, \"this session is restarting for fresh context\" and the x stays
gray"; 18:30: "not A yellow loop circle. THE loop circle thats already in the tab button should blink". So `of` says `restart`:
True when what runs is a clear-and-restart (cls → /clear → startup), not an end — a driver's cls-restart (care's restart) or
relaunch (end-exit, then a new session with startup: care's fallback), or a watcher armed on `cls` whose /clear shutdown-follow
WILL follow with `startup` — the watcher's own four reasons (startup_follows, sf_do_clear in setup/scripts/shutdown-follow.sh:
a care shift active, care armed with this pid its caretaker, this pid's loop, AFOS's automatic cls) — or that already cleared
and is submitting it (the record outlived its /clear: the session id is no longer the one that armed it). AFOS's own job is
always an end; `end`, `cls end` and a cls with nothing after it are ends.
"""
import os

END_Q = "Do you want to end this session?"
INTERRUPT_Q = "Session is already shutting down. Interrupt the shutdown?"
FOLLOW_WAIT = 1200 + 300 + 90 + 60   # s: lib-shutdown-follow.sh sf_record_fresh, the watcher's defaults
KEEP = 120                           # s a finished job stays in the fleet state (a reloaded page learns the outcome)
ENDING_ACTIONS = ("end-exit", "cls-restart", "relaunch")
RESTART_ACTIONS = ("cls-restart", "relaunch")   # CFG-1477: a driver that brings the session back with startup
AUTOCLS_STARTUP = ("due", "woken", "running")   # sf_autocls_active: AFOS's automatic cls whose /clear gets startup


def follow_dir(home, env=None):
    return (env or {}).get("SHUTDOWN_FOLLOW_DIR") or os.path.join(home, ".local", "state", "shutdown-follow")


def words(op, project):
    """The --ordered words for the typing gate (CFG-1028): the click and the dialog's answer, never a sentence of the user's."""
    if op == "end":
        return f'end — the {project} session tab\'s × clicked in aos-shell, "{END_Q}" answered Yes'
    if op == "interrupt":
        return f'interrupt the shutdown — the {project} session tab\'s × clicked again in aos-shell, "{INTERRUPT_Q}" answered Yes'
    raise ValueError(f"no such op: {op}")


def proc_start(pid, proc="/proc"):
    """The process's start time in clock ticks (/proc/<pid>/stat field 22), as rs_proc_start reads it; "" when unreadable."""
    try:
        with open(os.path.join(proc, str(pid), "stat"), encoding="utf-8", errors="replace") as fh:
            s = fh.read()
    except OSError:
        return ""
    rest = s.rsplit(") ", 1)[-1].split()
    return rest[19] if len(rest) > 19 else ""


def alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def _lines(path, n):
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            rows = fh.read().split("\n")
    except OSError:
        return None
    return rows if len(rows) >= n else None


def driver(d, pid, now, proc="/proc", is_alive=alive):
    """The live remote-session driver holding <pid>'s shutdown, else None: {"pid", "action", "since"}."""
    rows = _lines(os.path.join(d, f"driver.{pid}"), 4)
    if not rows or not rows[0].strip().isdigit():
        return None
    dpid, ticks, action, at = int(rows[0]), rows[1].strip(), rows[2].strip(), rows[3].strip()
    if not is_alive(dpid) or (ticks and proc_start(dpid, proc) != ticks):
        return None
    return {"pid": dpid, "action": action, "since": int(at) if at.isdigit() else int(now)}


def watcher(d, pid, now):
    """A fresh shutdown-follow watcher record for <pid>, else None: {"words", "since", "sid"} — sid the session id that armed it."""
    rows = _lines(os.path.join(d, str(pid)), 6)
    if not rows or not rows[5].strip().isdigit():
        return None
    at = int(rows[5])
    if now - at > FOLLOW_WAIT:
        return None
    return {"words": rows[1].strip(), "since": at, "sid": rows[4].strip()}


def startup_follows(pid, care=None, loop=None, flag=None, sid_armed=""):
    """CFG-1477: whether shutdown-follow types `startup` after its /clear — sf_do_clear's four reasons, over the same files:
    a care shift active (sf_care_active), care armed with THIS pid its caretaker (sf_care_caretaker, CFG-1330), this pid's own
    loop active (sf_loop_active, CFG-1257), AFOS's automatic cls due | woken | running for the session that armed the watcher or
    for none in particular (sf_autocls_active, CFG-1242). care: nightcare.read_care; loop: nightcare.read_loop; flag:
    autocls.read_flag — each None when absent."""
    c, f = care or {}, flag or {}
    if c.get("state") == "active" or (c.get("state") == "armed" and str(c.get("owner")) == str(pid)):
        return True
    if (loop or {}).get("state") == "active":
        return True
    return f.get("state") in AUTOCLS_STARTUP and (not f.get("sid") or f.get("sid") == sid_armed)


def _restarts(w, pid, sid, care, loop, flag):
    """A watcher record's verdict: armed on `cls` alone (/clear; `end` and `cls end` type /exit or nothing), and either past its
    /clear already — the record outlives it only while the watcher submits startup, and AFOS drops its automatic-cls flag as
    soon as the session id changes — or startup will follow it."""
    if w["words"] != "cls":
        return False
    if sid and w["sid"] and sid != w["sid"]:
        return True
    return startup_follows(pid, care, loop, flag, w["sid"])


# ---- AFOS's own job: {"since", "end": None | running | ok | failed, "end_detail", "interrupt": None | running | ok | failed,
#      "interrupt_detail", "at"} — end=False: an interrupt of a shutdown AFOS did not start (the console's end, another driver)
def new_job(now, end=True):
    return {"since": int(now), "end": "running" if end else None, "end_detail": "", "interrupt": None, "interrupt_detail": "", "at": None}


def end_result(job, ok, detail, now):
    job["end"], job["end_detail"], job["at"] = ("ok" if ok else "failed"), (detail or ""), int(now)


def interrupt_started(job, now):
    job["interrupt"], job["interrupt_detail"] = "running", ""
    if job["end"] is None:
        job["since"] = int(now)


def interrupt_result(job, ok, detail, now):
    job["interrupt"], job["interrupt_detail"] = ("ok" if ok else "failed"), (detail or "")
    if job["end"] != "running":
        job["at"] = int(now)


def active(job):
    """True while the job is still going: its end runs, or its interrupt runs."""
    return bool(job) and (job["end"] == "running" or job["interrupt"] == "running")


def job_view(job, now, keep=None):
    """What the page gets: state running | interrupting | done | failed | interrupted, since, at (finished), detail, interrupt
    ({state, detail} once one was asked for); None once a finished job is older than KEEP s."""
    if not job:
        return None
    keep = KEEP if keep is None else keep
    e, i = job["end"], job["interrupt"]
    if e == "running":
        state = "interrupting" if i in ("running", "ok") else "running"
    elif e == "ok":
        state = "done"
    elif e == "failed":
        state = "interrupted" if i == "ok" else "failed"
    else:   # no end of AFOS's own: the interrupt alone
        state = {"running": "interrupting", "ok": "interrupted"}.get(i, "failed")
    at = job["at"] if state in ("done", "failed", "interrupted") else None
    if at is not None and now - at > keep:
        return None
    detail = job["interrupt_detail"] if state == "interrupted" or (state == "failed" and e != "failed") else job["end_detail"]
    return {"state": state, "since": job["since"], "at": at, "detail": detail,
            "interrupt": {"state": i, "detail": job["interrupt_detail"]} if i else None}


def of(d, pid, now, job=None, proc="/proc", is_alive=alive, care=None, loop=None, flag=None, sid=None):
    """Who is ending the live session <pid> now, else None: {"by": "aos-shell" | "driver" | "console", "since", "restart", …} —
    AFOS's own active job first (with the driver's action once its marker is down), then a live driver, then the user's own
    watcher. restart (CFG-1477): a clear-and-restart, not an end; care / loop / flag as startup_follows takes them, sid the
    session's id now (its record's sessionId)."""
    drv = driver(d, pid, now, proc, is_alive)
    if active(job):
        out = {"by": "aos-shell", "since": job["since"], "restart": False}
        if drv:
            out["action"] = drv["action"]
        return out
    if drv:
        return {"by": "driver", "since": drv["since"], "action": drv["action"], "restart": drv["action"] in RESTART_ACTIONS}
    w = watcher(d, pid, now)
    if w:
        return {"by": "console", "since": w["since"], "words": w["words"], "restart": _restarts(w, pid, sid, care, loop, flag)}
    return None
