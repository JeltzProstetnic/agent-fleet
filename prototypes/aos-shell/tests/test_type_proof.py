"""CFG-1768 review round — the server side of typing his line into a FREE session (the user 2026-12-25: "afos commands must be on
same level as direct console commands"), against the server with the fake driver and fake sessions of test_dialog_round's shell:
  F2  a free session's line is typed only when no `.json` line of the same session is still queued — else it parks behind it, so
      the lines go in the order he sent them;
  F3  "delivered" needs the driver's proof (exit 0); its exit 4 — typed, Enter failed or the box did not clear — is refused "press
      Enter there" and NEVER parked as a file (the hook would hand the line to the model a second time once he presses Enter) nor
      typed again by itself; a pane in copy mode (exit 3) leaves the line queued and retried;
  retries  a refused typing is tried again 10 → 20 → 40 → 60 s after its attempts, its reason logged once until it changes, and a
      reason that can never clear (no tmux pane) ends the attempts — the hook takes the line at the session's next step.
Nothing here reaches a real session."""
import time

from test_dialog_round import _get, _post, shell  # noqa: F401 — the fixture
from test_mailbox_server import NOT_TYPED_BOX, _hook, _idle, _nudge_stub, _nudges, _outbox, _typed, _user_texts, _view
from test_send_timeout import _rows

ENTER_FAIL = "his line was typed into pid 14 but Enter could not be delivered — press Enter there"
COPY_MODE = "not typed: pid 14's tmux pane is in copy mode (scrolled back) — the line waits in AFOS until it is left (q in that pane)"
NO_PANE = "not typed: pid 14 has no tmux pane, so its input box cannot be seen — the line waits in AFOS for the session's next step"


def _send_rows(sh, send):
    return [(x["result"], x["why"]) for x in _rows(sh) if x.get("send") == send]


def _send(base, key, send):
    return next(s for s in _view(base, key)["sends"] if s["id"] == send)


# ---- F2: never the newest line past a queued one ----
def test_a_free_sessions_line_parks_behind_a_queued_one_and_both_go_in_his_order(shell):
    base, app = shell["base"], shell["app"]
    _nudge_stub(shell, rc=3, why=NOT_TYPED_BOX)
    _idle(shell)
    r1 = _post(base + "/api/session/waity/send", {"text": "first", "send": "pg-f1"})
    assert r1["why"] == "queued" and _outbox(shell) == [_outbox(shell)[0]] and _outbox(shell)[0].endswith(".pg-f1.json"), (r1, _outbox(shell))
    (shell["tmp"] / "nudge.rc").unlink()   # the box is clear now — but a line of this session is still queued ahead
    r2 = _post(base + "/api/session/waity/send", {"text": "second", "send": "pg-f2"})
    print("the second line:", r2)
    assert r2["ok"] is False and r2["why"] == "queued" and r2["label"] == "queued — idle, typing it, 1 ahead", r2
    assert _typed(shell) == [] and len(_nudges(shell)) == 1, "the second line was not typed past the first (no driver run for it)"
    assert [f.split(".")[1] for f in _outbox(shell)] == ["pg-f1", "pg-f2"], _outbox(shell)
    app.NUDGE_GAP = 0
    _view(base, "waity")
    assert _typed(shell)[:1] == ["first"], _typed(shell)
    v = _view(base, "waity")
    assert _typed(shell) == ["first", "second"], _typed(shell)
    assert _outbox(shell) == [] and [(s["id"], s["state"]) for s in v["sends"]] == [("pg-f1", "delivered"), ("pg-f2", "delivered")], v["sends"]
    assert _user_texts(v)[-2:] == ["first", "second"]


# ---- F3: delivered needs proof; exit 4 is never parked, never retried ----
def test_an_enter_failure_from_the_post_is_refused_typed_press_enter_there_with_no_file_and_no_retry(shell):
    base, app = shell["base"], shell["app"]
    _nudge_stub(shell, rc=4, why=ENTER_FAIL)
    _idle(shell)
    r = _post(base + "/api/session/waity/send", {"text": "run it", "send": "pg-e4"})
    print("exit 4 from the driver:", r)
    assert r["ok"] is False and r["why"] == "typed" and "press Enter there" in r["error"], r
    assert _outbox(shell) == [], f"no outbox file: once he presses Enter the hook would hand the line to the model again: {_outbox(shell)}"
    app.NUDGE_GAP = 0
    for _ in range(3):
        _view(base, "waity")
    assert len(_nudges(shell)) == 1, f"never typed again by itself — the text sits in the box: {_nudges(shell)}"
    s = _send(base, "waity", "pg-e4")
    assert s["state"] == "refused" and s["why"] == "typed" and "press Enter there" in (s["detail"] or ""), s
    assert _send_rows(shell, "pg-e4") == [("type-unproven", ENTER_FAIL)], _send_rows(shell, "pg-e4")


def test_an_enter_failure_at_the_polls_typing_drops_the_claimed_file_and_refuses_the_line(shell):
    base, app = shell["base"], shell["app"]
    _nudge_stub(shell, rc=3, why=NOT_TYPED_BOX)
    _idle(shell)
    r = _post(base + "/api/session/waity/send", {"text": "later", "send": "pg-p4"})
    assert r["why"] == "queued" and _outbox(shell)[0].endswith(".pg-p4.json"), (r, _outbox(shell))
    (shell["tmp"] / "nudge.rc").write_text("4")
    (shell["tmp"] / "nudge.why").write_text(ENTER_FAIL)
    app.NUDGE_GAP = 0
    _view(base, "waity")
    assert _outbox(shell) == [], f"neither the .json nor the claimed .typing file stays: {_outbox(shell)}"
    s = _send(base, "waity", "pg-p4")
    assert s["state"] == "refused" and s["why"] == "typed" and "press Enter there" in (s["detail"] or ""), s
    for _ in range(2):
        _view(base, "waity")
    assert len(_nudges(shell)) == 2, _nudges(shell)
    assert _send_rows(shell, "pg-p4")[-1] == ("type-unproven", ENTER_FAIL), _send_rows(shell, "pg-p4")


def test_a_pane_in_copy_mode_leaves_the_line_queued_and_it_is_typed_once_the_pane_is_back(shell):
    base, app = shell["base"], shell["app"]
    _nudge_stub(shell, rc=3, why=COPY_MODE)
    _idle(shell)
    r = _post(base + "/api/session/waity/send", {"text": "scrolled", "send": "pg-cm"})
    assert r["why"] == "queued" and "copy mode" in r["label"] and _outbox(shell)[0].endswith(".pg-cm.json"), (r, _outbox(shell))
    app.NUDGE_GAP = 0
    _view(base, "waity")
    assert len(_nudges(shell)) == 2 and _typed(shell) == [], "tried again — nothing reached the box, so a retry is safe"
    (shell["tmp"] / "nudge.rc").unlink()
    v = _view(base, "waity")
    assert _typed(shell) == ["scrolled"] and v["sends"][0]["state"] == "delivered", (_typed(shell), v["sends"])


# ---- retries: 10 → 20 → 40 → 60, logged once per reason, stopped for a reason that never clears ----
def test_retries_back_off_from_nudge_gap_doubling_to_60_s_and_a_stopped_line_is_never_due(shell):
    app, now = shell["app"], time.time()

    def due(n, ago, **extra):
        return app._type_due({"nudges": n, "nudged_at": now - ago, **extra})

    assert app._type_due({}) is True, "a line never tried is due at once"
    assert app.NUDGE_GAP == 10.0
    assert [due(1, 9), due(1, 11)] == [False, True], "after the first refusal: 10 s"
    assert [due(2, 19), due(2, 21)] == [False, True], "after the second: 20 s"
    assert [due(3, 39), due(3, 41)] == [False, True], "after the third: 40 s"
    assert [due(4, 59), due(4, 61)] == [False, True], "after the fourth: 60 s"
    assert [due(9, 59), due(9, 61)] == [False, True], "and 60 s stays the cap"
    assert due(1, 3600, nudge_stop=True) is False, "a reason that cannot clear: never due"


def test_a_repeated_refusal_is_logged_once_until_its_reason_changes(shell):
    base, app = shell["base"], shell["app"]
    _nudge_stub(shell, rc=3, why=NOT_TYPED_BOX)
    _idle(shell)
    app.NUDGE_GAP = 0
    _post(base + "/api/session/waity/send", {"text": "patience", "send": "pg-log"})
    for _ in range(3):
        _view(base, "waity")
    assert len(_nudges(shell)) == 4, _nudges(shell)
    rows = _send_rows(shell, "pg-log")
    assert rows.count(("type-refused", "pid 14's input box is not empty — the line waits in AFOS until the box is clear")) == 1, rows
    (shell["tmp"] / "nudge.why").write_text(COPY_MODE)
    v = _view(base, "waity")
    rows = _send_rows(shell, "pg-log")
    assert [r for r in rows if r[0] == "type-refused"] == [("type-refused", "pid 14's input box is not empty — the line waits in AFOS until the box is clear"),
                                                            ("type-refused", "pid 14's tmux pane is in copy mode (scrolled back) — the line waits in AFOS until it is left (q in that pane)")], rows
    assert "copy mode" in v["sends"][0]["label"], v["sends"]


def test_a_reason_that_never_clears_ends_the_retries_and_the_hook_takes_the_line_at_the_next_step(shell):
    base, app = shell["base"], shell["app"]
    _nudge_stub(shell, rc=3, why=NO_PANE)
    _idle(shell)
    app.NUDGE_GAP = 0
    r = _post(base + "/api/session/waity/send", {"text": "no pane here", "send": "pg-np"})
    print("no tmux pane:", r)
    assert r["why"] == "queued" and "no tmux pane" in r["label"] and "next step" in r["label"], r
    for _ in range(3):
        v = _view(base, "waity")
    assert len(_nudges(shell)) == 1, f"no second attempt for a reason that cannot clear: {_nudges(shell)}"
    assert _outbox(shell)[0].endswith(".pg-np.json") and v["sends"][0]["state"] == "queued", (_outbox(shell), v["sends"])
    h = _hook(shell)
    assert "(send pg-np) ===" in h.ctx, "the session's own hook delivers it at its next tool step"
    v = _view(base, "waity")
    assert v["sends"][0]["state"] == "delivered", v["sends"]
