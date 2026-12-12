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


def _record(d, pid, words="end", at=None):
    (d / str(pid)).write_text(f"tok-1\n{words}\n/x/t.jsonl\n0\nsid-1\n{int(NOW if at is None else at)}\n")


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
    assert ending.watcher(str(follow), 21, NOW + 10) == {"words": "end", "since": int(NOW)}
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
    assert ending.of(str(follow), 21, NOW) == {"by": "console", "since": int(NOW), "words": "end"}
    _marker(follow, 21, os.getpid(), "end-exit")
    assert ending.of(str(follow), 21, NOW) == {"by": "driver", "since": int(NOW), "action": "end-exit"}, "a live driver outranks the record it stood down"
    j = ending.new_job(NOW + 1)
    assert ending.of(str(follow), 21, NOW + 2, j) == {"by": "aos-shell", "since": int(NOW + 1), "action": "end-exit"}
    ending.end_result(j, True, "", NOW + 3)
    assert ending.of(str(follow), 21, NOW + 4, j)["by"] == "driver", "a finished job no longer counts; the marker still does"
    d = ending.new_job(NOW, end=False)
    ending.interrupt_started(d, NOW)
    assert ending.of(str(follow), 22, NOW, d) == {"by": "aos-shell", "since": int(NOW)}, "an interrupt under way is a shutdown under way too"


def test_follow_dir_is_the_hooks_own(tmp_path):
    assert ending.follow_dir(str(tmp_path), {}) == os.path.join(str(tmp_path), ".local", "state", "shutdown-follow")
    assert ending.follow_dir(str(tmp_path), {"SHUTDOWN_FOLLOW_DIR": "/x/f"}) == "/x/f"
    assert time.time() > 0   # the clock is passed in everywhere above; this module never reads it itself
