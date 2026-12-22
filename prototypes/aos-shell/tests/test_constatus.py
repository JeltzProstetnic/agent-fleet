"""The console's status line (CFG-1271, UN-129 — the DEV: "its status line is not showing most of the info we show here (project
name is shown, then model is missing, exact session token use (gpi) is missing, exact account weekly token use is missing,
… exact 5h window numbers and bar and reset time is missing"). aos/constatus.py reads the statusline's whole per-session
sidecar (model, exact tokens, both windows — statusline-command.sh writes them since CFG-1271) and cswap's status.json, and
composes the numbers a session's console shows at its bottom; GET /api/session/<p> carries them as `statusline`. Nothing
here reads the host: every path is a temp dir."""
import json
import time

from aos import constatus
from test_night_server import _get, _state, night  # noqa: F401  (the fixture)

LIVE = {"status": "busy", "pid": 21, "context": 30}
STATUS = {"accounts": [
    {"number": 1, "alias": "ultra", "active": True, "plan": {"label": "Ultra"},
     "usage": {"sevenDay": {"pct": 52.0, "clock": "Dec 8 21:59", "countdown": "4d 18h", "expectedPct": 32.0, "aheadOfPace": True}}},
    {"number": 2, "alias": "max", "active": False, "email": "y@example.org",
     "usage": {"sevenDay": {"pct": 6.0, "clock": "Dec 10 20:00", "countdown": "6d 16h"},
               "fiveHour": {"pct": 18.0, "clock": "21:59", "countdown": "3h 58m", "resetsAt": "2026-12-04T20:59:59Z"}}}]}
SIDECAR = {"pct": 29, "remaining": 71, "size": 1000000, "used_k": 299, "used_tokens": 299123, "model": "Opus 4.7 (1M context)",
           "five_hour_pct": 42, "five_hour_reset": "07:33", "five_hour_resets_at": 1793000000, "seven_day_pct": 57,
           "seven_day_resets_at": 1793300399, "account": "ultra", "cols": 209, "cols_src": "COLUMNS"}


def _local(epoch, fmt):
    return time.strftime(fmt, time.localtime(epoch))


def test_read_sidecar_takes_the_whole_file_and_refuses_junk(tmp_path):
    (tmp_path / ".context-budget-s1.json").write_text(json.dumps(SIDECAR))
    sc = constatus.read_sidecar(str(tmp_path), "s1")
    print(sc)
    assert sc == {k: SIDECAR[k] for k in ("pct", "used_k", "size", "used_tokens", "model", "five_hour_pct", "five_hour_reset",
                                          "five_hour_resets_at", "seven_day_pct", "seven_day_resets_at", "account")}
    assert constatus.read_sidecar(str(tmp_path), "nope") is None and constatus.read_sidecar(str(tmp_path), "../etc") is None
    assert constatus.read_sidecar(str(tmp_path), None) is None
    (tmp_path / ".context-budget-s2.json").write_text(json.dumps({"pct": "x", "model": "Opus"}))
    assert constatus.read_sidecar(str(tmp_path), "s2") is None, "no usable context percentage: no sidecar (as nightcare reads it)"
    (tmp_path / ".context-budget-s3.json").write_text(json.dumps({"pct": 10, "model": 5, "five_hour_pct": "n", "account": ["x"], "used_tokens": 1.5}))
    sc3 = constatus.read_sidecar(str(tmp_path), "s3")
    assert sc3["pct"] == 10 and sc3["model"] is None and sc3["five_hour_pct"] is None and sc3["account"] is None and sc3["used_tokens"] is None
    (tmp_path / ".context-budget-s4.json").write_text("{not json")
    assert constatus.read_sidecar(str(tmp_path), "s4") is None


def test_the_line_from_the_sidecar_and_the_accounts():
    st = constatus.line("cfg-agent-fleet", LIVE, SIDECAR, STATUS)
    print(json.dumps(st, indent=1))
    assert st["project"] == "cfg-agent-fleet" and st["status"] == "busy" and st["model"] == "Opus 4.7 (1M context)"
    assert st["context"] == {"pct": 29, "used_k": 299, "size": 1000000, "used_tokens": 299123}
    # the weekly figure: the session's own (CC's rate limit, in the sidecar) over cswap's poll; cswap adds countdown and pace
    assert st["week"] == {"account": "ultra", "pct": 57, "reset": _local(1793300399, "%b %-d %H:%M"), "countdown": "4d 18h",
                          "expected": 32, "ahead": True}
    assert st["five"] == {"pct": 42, "reset": "07:33", "resets_at": 1793000000, "countdown": None}


def test_the_line_names_the_sessions_own_account_and_takes_its_windows_when_the_sidecar_has_none():
    sc = {k: v for k, v in SIDECAR.items() if not k.startswith(("five_hour", "seven_day"))}
    st = constatus.line("p", LIVE, {**sc, "account": "max"}, STATUS)
    print(json.dumps(st, indent=1))
    assert st["week"] == {"account": "max", "pct": 6, "reset": "Dec 10 20:00", "countdown": "6d 16h", "expected": None, "ahead": None}
    assert st["five"] == {"pct": 18, "reset": "21:59", "resets_at": None, "countdown": "3h 58m"}
    assert "@" not in json.dumps(st), "never an e-mail address"
    st2 = constatus.line("p", LIVE, {**sc, "account": "gone"}, STATUS)
    assert st2["week"]["account"] == "ultra", "an alias cswap does not know: the active account"


def test_the_line_without_a_sidecar_and_without_accounts():
    st = constatus.line("p", LIVE, None, STATUS)
    print(json.dumps(st, indent=1))
    assert st["model"] is None and st["context"] == {"pct": 30, "used_k": None, "size": None, "used_tokens": None}
    assert st["week"] == {"account": "ultra", "pct": 52, "reset": "Dec 8 21:59", "countdown": "4d 18h", "expected": 32, "ahead": True}
    assert st["five"] is None, "Ultra has no 5-hour window and no sidecar says otherwise: the segment is absent, not 0"
    st2 = constatus.line("p", LIVE, None, None)
    assert st2 == {"project": "p", "status": "busy", "model": None, "context": {"pct": 30, "used_k": None, "size": None, "used_tokens": None},
                   "week": None, "five": None}
    st3 = constatus.line("p", {"status": "idle", "pid": 1}, None, {"accounts": "junk"})
    assert st3["context"]["pct"] == 0 and st3["week"] is None


def test_the_session_view_carries_the_status_line(night):
    _state(night["tmp"])   # the old-style sidecars (pct, used_k, size) and cswap's ultra at 90 %
    (night["tmp"] / ".claude" / ".context-budget-s-alpha.json").write_text(json.dumps({**SIDECAR, "seven_day_pct": None, "seven_day_resets_at": None}))
    v = _get(night["base"] + "/api/session/alpha?view=console")
    st = v["statusline"]
    print(json.dumps(st, indent=1))
    assert st["project"] == "alpha" and st["status"] == "busy" and st["model"] == "Opus 4.7 (1M context)"
    assert st["context"] == {"pct": 29, "used_k": 299, "size": 1000000, "used_tokens": 299123}
    assert st["week"] == {"account": "ultra", "pct": 90, "reset": "Dec 8 21:59", "countdown": "4d 18h", "expected": 32, "ahead": True}
    assert st["five"] == {"pct": 42, "reset": "07:33", "resets_at": 1793000000, "countdown": None}
    chat = _get(night["base"] + "/api/session/alpha")
    assert chat["view"] == "chat" and chat["statusline"] == st, "the chat view carries the same numbers (the page decides where to show them)"
    old = _get(night["base"] + "/api/session/cfg-agent-fleet?view=console")["statusline"]
    assert old["model"] is None and old["context"] == {"pct": 41, "used_k": 410, "size": 1000000, "used_tokens": None}, \
        "a sidecar from before CFG-1271: the numbers it has, the rest unknown"
    assert old["five"] is None and old["week"]["pct"] == 90
    night["records"].pop(21)
    night["app"]._cache.pop("sessions", None)
    v = _get(night["base"] + "/api/session/alpha?view=console")
    assert v["statusline"]["context"]["pct"] == 55 and v["statusline"]["model"] is None, "no record (no session id): the list's figure"


def test_a_running_job_ranks_before_a_finished_one():
    """CFG-1659 (2026-12-22: the job was not visible): a finished job at 100 % was shown ahead of the one still running —
    '[AFOS jobs test (5 min) DONE step 10/10 +2]' while test 2 ran. The running one leads; a finished one only when nothing runs."""
    now = time.time()
    state = {"ops": {"a": {"label": "old job", "pct": 100, "detail": "DONE", "started": now - 400, "completed_at": now - 20},
                     "b": {"label": "new job", "pct": 10, "detail": "step 1/10", "started": now - 30}}}
    g = constatus._gpi(state, now, None)
    assert g["text"].startswith("[new job 10% step 1/10 +1]") and g["done"] is False, g
    only_done = {"ops": {"a": state["ops"]["a"]}}
    assert constatus._gpi(only_done, now, None)["text"].startswith("[old job DONE"), "nothing runs: the finished one shows"
