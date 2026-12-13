"""aos/ending.py (CFG-1451): is a session shutting down, and how AFOS's own end / interrupt jobs read. The user 2026-12-11,
verbatim: "click on close on a session tab should end the session, not kill the window. and the user should be asked: do you
want to end this session yes no"; "on yes the x should go red and blink and on repeated click a messagebox telling user
\"session is already shutting down, interrupt shutdown yes no\"." The × is red from the session's REAL state — a live
remote-session driver (driver.<pid>, CFG-1277), a pending shutdown-follow watcher record (the user's own `end` / `cls`), or
AFOS's own running job — so it survives a page reload. Pure functions over a temp follow dir; no session, no /proc of a
session is touched (the "driver" is this very test process, or a reaped child)."""
import os
import subprocess
import time

import pytest

from aos import ending

NOW = 1_800_000_000.0


def _marker(d, pid, driver_pid, action="end-exit", ticks=None, at=None):
    t = ending.proc_start(driver_pid) if ticks is None else ticks
    (d / f"driver.{pid}").write_text(f"{driver_pid}\n{t}\n{action}\n{int(at or NOW)}\n")


def _record(d, pid, words="end", at=None, sid="sid-1"):
    (d / str(pid)).write_text(f"tok-1\n{words}\n/x/t.jsonl\n0\n{sid}\n{int(NOW if at is None else at)}\n")


@pytest.fixture
def follow(tmp_path):
    d = tmp_path / "follow"
    d.mkdir()
    return d


# ---- the words the page carries as --ordered: the click and the answer, never a sentence of the user's ----
def test_the_words_name_the_click_and_the_dialogs_answer():
    w = ending.words("end", "alpha")
    print(w)
    assert w.startswith("end — ") and "alpha" in w and "×" in w and ending.END_Q in w and "Yes" in w
    i = ending.words("interrupt", "alpha")
    print(i)
    assert i.startswith("interrupt the shutdown — ") and "alpha" in i and ending.INTERRUPT_Q in i and "Yes" in i
    assert ending.END_Q == "Do you want to end this session?"
    assert ending.INTERRUPT_Q == "Session is already shutting down. Interrupt the shutdown?"
    with pytest.raises(ValueError):
        ending.words("kill", "alpha")


def test_the_page_module_carries_the_same_two_questions():
    js = open(os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "static", "endtab.js"), encoding="utf-8").read()
    assert f'END_Q = "{ending.END_Q}"' in js and f'INTERRUPT_Q = "{ending.INTERRUPT_Q}"' in js


# ---- the driver marker: live, gone, reused pid, missing ----
def test_a_live_driver_marker_reads_as_a_driver(follow):
    _marker(follow, 21, os.getpid(), "end-exit")
    d = ending.driver(str(follow), 21, NOW)
    print(d)
    assert d == {"pid": os.getpid(), "action": "end-exit", "since": int(NOW)}


def test_a_gone_or_reused_driver_is_not_a_driver(follow):
    p = subprocess.Popen(["sleep", "0"])
    p.wait()
    _marker(follow, 21, p.pid, "end-exit")
    assert ending.driver(str(follow), 21, NOW) is None, "a reaped pid is no driver"
    _marker(follow, 22, os.getpid(), "relaunch", ticks="1")
    assert ending.driver(str(follow), 22, NOW) is None, "alive, but another start time: a reused pid"
    _marker(follow, 23, os.getpid(), "cls-restart", ticks="")
    assert ending.driver(str(follow), 23, NOW) == {"pid": os.getpid(), "action": "cls-restart", "since": int(NOW)}, "no ticks recorded: alive is enough"
    assert ending.driver(str(follow), 99, NOW) is None, "no marker"
    (follow / "driver.24").write_text("garbage\n")
    assert ending.driver(str(follow), 24, NOW) is None, "a malformed marker is none"


def test_proc_start_reads_this_process():
    t = ending.proc_start(os.getpid())
    print("start ticks:", t)
    assert t.isdigit()
    assert ending.proc_start(2**22 - 1) == ""


# ---- the watcher record: fresh or stale ----
def test_a_fresh_watcher_record_reads_as_the_users_own_shutdown(follow):
    _record(follow, 21, "end")
    assert ending.watcher(str(follow), 21, NOW + 10) == {"words": "end", "since": int(NOW), "sid": "sid-1"}
    _record(follow, 22, "cls end", at=NOW - ending.FOLLOW_WAIT - 1)
    assert ending.watcher(str(follow), 22, NOW) is None, "older than any watcher lives"
    _record(follow, 23, "cls")
    assert ending.watcher(str(follow), 23, NOW)["words"] == "cls"
    assert ending.watcher(str(follow), 99, NOW) is None
    (follow / "24").write_text("one\ntwo\n")
    assert ending.watcher(str(follow), 24, NOW) is None, "too short"


# ---- AFOS's own job: running → done | failed | interrupted ----
def test_a_job_reads_running_done_failed_interrupted():
    j = ending.new_job(NOW)
    assert ending.job_view(j, NOW + 1) == {"state": "running", "since": int(NOW), "at": None, "detail": "", "interrupt": None}
    ending.end_result(j, True, "", NOW + 30)
    v = ending.job_view(j, NOW + 31)
    assert v["state"] == "done" and v["at"] == int(NOW + 30)
    assert ending.job_view(j, NOW + 30 + ending.KEEP + 1) is None, "a finished job is kept KEEP s, then dropped"
    f = ending.new_job(NOW)
    ending.end_result(f, False, "pid 21 has no transcript — cannot tell when its shutdown ends; nothing typed", NOW + 2)
    v = ending.job_view(f, NOW + 3)
    assert v["state"] == "failed" and "no transcript" in v["detail"]
    i = ending.new_job(NOW)
    ending.interrupt_started(i, NOW + 5)
    assert ending.job_view(i, NOW + 6)["state"] == "interrupting"
    ending.interrupt_result(i, True, "interrupt done: pid 21 stays; told it the shutdown was interrupted", NOW + 9)
    assert ending.job_view(i, NOW + 9)["state"] == "interrupting", "the end's driver has not returned yet"
    ending.end_result(i, False, "fleet-session.sh exited 143", NOW + 10)
    v = ending.job_view(i, NOW + 11)
    assert v["state"] == "interrupted" and "stays" in v["detail"] and v["interrupt"] == {"state": "ok", "detail": "interrupt done: pid 21 stays; told it the shutdown was interrupted"}
    x = ending.new_job(NOW)
    ending.interrupt_started(x, NOW + 5)
    ending.interrupt_result(x, False, "pid 21 shows a dialog", NOW + 6)
    v = ending.job_view(x, NOW + 7)
    assert v["state"] == "running" and v["interrupt"] == {"state": "failed", "detail": "pid 21 shows a dialog"}, "a failed interrupt: the shutdown goes on"
    c = ending.new_job(NOW, end=False)   # the interrupt of a shutdown AFOS did not start (the console's `end`, another driver)
    ending.interrupt_started(c, NOW)
    assert ending.job_view(c, NOW)["state"] == "interrupting"
    ending.interrupt_result(c, True, "done", NOW + 3)
    assert ending.job_view(c, NOW + 4)["state"] == "interrupted"
    assert ending.job_view(c, NOW + 4 + ending.KEEP + 1) is None


# ---- the one answer per live session: by whom ----
def test_of_names_who_is_ending_the_session(follow):
    assert ending.of(str(follow), 21, NOW) is None
    _record(follow, 21, "end")
    assert ending.of(str(follow), 21, NOW) == {"by": "console", "since": int(NOW), "words": "end", "restart": False}
    _marker(follow, 21, os.getpid(), "end-exit")
    assert ending.of(str(follow), 21, NOW) == {"by": "driver", "since": int(NOW), "action": "end-exit", "restart": False}, "a live driver outranks the record it stood down"
    j = ending.new_job(NOW + 1)
    assert ending.of(str(follow), 21, NOW + 2, j) == {"by": "aos-shell", "since": int(NOW + 1), "action": "end-exit", "restart": False}
    ending.end_result(j, True, "", NOW + 3)
    assert ending.of(str(follow), 21, NOW + 4, j)["by"] == "driver", "a finished job no longer counts; the marker still does"
    d = ending.new_job(NOW, end=False)
    ending.interrupt_started(d, NOW)
    assert ending.of(str(follow), 22, NOW, d) == {"by": "aos-shell", "since": int(NOW), "restart": False}, "an interrupt under way is a shutdown under way too"


# ---- CFG-1477: a session that clears and restarts is no session that ends. The user 2026-12-12 ~18:26, verbatim: "the x blinking
# red and \"this session is shutting down\" is wrong for a session that is clearing and restarting, should be yellow loop circle
# blinking, \"this session is restarting for fresh context\" and the x stays gray"; 18:30: "not A yellow loop circle. THE loop
# circle thats already in the tab button should blink". `restart` says which of the two runs ----
ACTIVE_CARE = {"state": "active", "owner": 11, "project": "cfg-agent-fleet"}


def test_a_drivers_cls_restart_and_relaunch_are_restarts_its_end_exit_an_end(follow):
    for pid, action, restart in ((21, "cls-restart", True), (22, "relaunch", True), (23, "end-exit", False)):
        _marker(follow, pid, os.getpid(), action)
        got = ending.of(str(follow), pid, NOW)
        print(action, got)
        assert got == {"by": "driver", "since": int(NOW), "action": action, "restart": restart}


def test_afos_own_end_is_never_a_restart_whatever_else_holds(follow):
    _record(follow, 21, "cls")
    j = ending.new_job(NOW)
    got = ending.of(str(follow), 21, NOW, j, care=ACTIVE_CARE)
    assert got["by"] == "aos-shell" and got["restart"] is False, got


def test_a_watcher_on_cls_is_a_restart_only_when_shutdown_follow_types_startup_after_its_clear(follow):
    _record(follow, 21, "cls")
    of = lambda **kw: ending.of(str(follow), 21, NOW, **kw)["restart"]   # noqa: E731
    assert of() is False, "cls with nothing after it: the session is cleared and sits there — it ends"
    assert of(care=ACTIVE_CARE) is True, "a care shift is active: every cleared session gets startup"
    assert of(care={"state": "armed", "owner": 21}) is True, "care armed, this pid its caretaker (CFG-1330)"
    assert of(care={"state": "armed", "owner": 11}) is False, "care armed, another caretaker"
    assert of(loop={"state": "active"}) is True, "this session's own loop (CFG-1257)"
    assert of(loop={"state": "ended"}) is False
    for st in ("due", "woken", "running"):
        assert of(flag={"state": st, "sid": "sid-1"}) is True, f"AFOS's automatic cls, {st}, for the session that armed the watcher"
        assert of(flag={"state": st, "sid": ""}) is True, f"{st} for no session in particular"
        assert of(flag={"state": st, "sid": "sid-0"}) is False, f"{st} for another session id"
    assert of(flag={"state": "countdown", "sid": "sid-1"}) is False, "a countdown still running is no cls yet"
    for words in ("end", "cls end"):
        _record(follow, 21, words)
        assert of(care=ACTIVE_CARE, loop={"state": "active"}) is False, f"{words!r}: /exit or nothing — an end"


def test_a_restart_keeps_reading_as_one_after_its_clear_until_startup_is_in(follow):
    """The watcher's record outlives its /clear only while it goes on to submit `startup` (sf_do_clear: no reason for startup →
    done, the record goes at once). AFOS drops its automatic-cls flag as soon as the session id changes, so after the /clear
    the record itself is the proof — the session's id is no longer the one that armed it."""
    _record(follow, 21, "cls", sid="sid-1")
    assert ending.of(str(follow), 21, NOW, flag={"state": "running", "sid": "sid-1"}, sid="sid-1")["restart"] is True, "before /clear"
    assert ending.of(str(follow), 21, NOW, sid="sid-2")["restart"] is True, "after /clear: the flag is gone, the record still there"
    assert ending.of(str(follow), 21, NOW, sid="sid-1")["restart"] is False, "same session, nothing says startup follows"
    os.remove(follow / "21")   # startup is in: the watcher removed its record
    assert ending.of(str(follow), 21, NOW, sid="sid-2") is None, "the new session works: nothing ends or restarts it any more"


@pytest.mark.parametrize("care, loop, flag, sid_armed", [
    (None, None, None, "s-1"),
    ("active 1 - x s 75", None, None, "s-1"),
    ("armed 1 21 x s 75", None, None, "s-1"),
    ("armed 1 11 x s 75", None, None, "s-1"),
    ("armed 1 - x s 75", None, None, "s-1"),
    (None, "state=active", None, "s-1"),
    (None, "state=ended", None, "s-1"),
    (None, None, "state=running\nsid=s-1", "s-1"),
    (None, None, "state=woken\nsid=", "s-1"),
    (None, None, "state=due\nsid=s-0", "s-1"),
    (None, None, "state=countdown\nsid=s-1", "s-1"),
    (None, None, "state=postponed\nsid=s-1", "s-1"),
])
def test_startup_follows_decides_as_the_watcher_itself_does(tmp_path, care, loop, flag, sid_armed):
    """Parity with the product: setup/scripts/shutdown-follow.sh sourced, its own four reasons (sf_care_active, sf_care_caretaker,
    sf_loop_active, sf_autocls_active) run over the same fixture files AFOS reads — the verdicts must agree."""
    from aos import autocls, nightcare
    (tmp_path / "loop").mkdir()
    (tmp_path / "ac").mkdir()
    if care:
        (tmp_path / "care").write_text(care + "\n")
    if loop:
        (tmp_path / "loop" / "21").write_text(loop + "\n")
    if flag:
        (tmp_path / "ac" / "21").write_text(flag + "\n")
    script = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))), "setup", "scripts", "shutdown-follow.sh")
    env = {"PATH": os.environ.get("PATH", ""), "HOME": str(tmp_path), "CARE_FILE": str(tmp_path / "care"),
           "LOOP_STATE_DIR": str(tmp_path / "loop"), "AUTOCLS_STATE_DIR": str(tmp_path / "ac")}
    r = subprocess.run(["bash", "-c", f'source "{script}"; PID=21; SID_ARMED={sid_armed}; '
                        "sf_care_active || sf_care_caretaker || sf_loop_active || sf_autocls_active && echo yes || echo no"],
                       env=env, capture_output=True, text=True, timeout=30)
    watcher_says = r.stdout.strip().splitlines()[-1] == "yes"
    afos_says = ending.startup_follows(21, nightcare.read_care(str(tmp_path / "care")), nightcare.read_loop(str(tmp_path / "loop"), 21),
                                       autocls.read_flag(str(tmp_path / "ac"), 21), sid_armed)
    print(f"care={care!r} loop={loop!r} flag={flag!r}: watcher {watcher_says}, AFOS {afos_says}")
    assert afos_says == watcher_says, r.stderr[-1500:]


def test_follow_dir_is_the_hooks_own(tmp_path):
    assert ending.follow_dir(str(tmp_path), {}) == os.path.join(str(tmp_path), ".local", "state", "shutdown-follow")
    assert ending.follow_dir(str(tmp_path), {"SHUTDOWN_FOLLOW_DIR": "/x/f"}) == "/x/f"
    assert time.time() > 0   # the clock is passed in everywhere above; this module never reads it itself
