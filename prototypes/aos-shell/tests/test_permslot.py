"""CFG-1542 S4 (the permission part of CFG-1523): a session's tool PERMISSION request ("Do you want to proceed?") HELD for AFOS by
afd-permission.sh — the card from its slot (<sid>.perm.json: tool, command or file, description, Claude Code's reason when sent,
"always allow" only from the binary's own permission_suggestions — the owner, Q-1542-1), the answer back as data (<sid>.perm.answer:
allow once / always / deny with words), and nothing ever typed. The server treats it like a held question: the session waits, the
card is in the session's view and the pinned questions list, POST /api/session/<p>/answer {"id", "permission": {…}} writes the
slot and waits for the hook's take; a slot that went reads `changed`. The question readers never see it: no <sid>.json is
involved. Nothing here reaches a real session: the "hook" is a thread that takes the file."""
import json
import os
import threading
import time

import pytest

from aos import permslot
from aos.permslot import PermSlots
from test_ask_hold import _get, _post, shell, write_round  # noqa: F401 — the server fixture, shared with the question-slot tests

SUGG = [{"type": "addDirectories", "directories": ["/w"], "destination": "session"}]
RULES = [{"type": "addRules", "rules": [{"toolName": "Bash", "ruleContent": "rm -rf node_modules"}], "behavior": "allow", "destination": "localSettings"}]


def perm_slot(sid="sid-waity", pid=1, tool="Bash", tool_input=None, suggestions=SUGG, prompt_id="p1"):
    return {"pid": pid, "kind": "permission", "sid": sid, "project": "waity", "cwd": "/w", "prompt_id": prompt_id, "tool_use_id": "",
            "mode": "afos", "q": "", "at": 1, "tool_name": tool,
            "tool_input": tool_input if tool_input is not None else {"command": "echo PROBE > probe.txt", "description": "Write the probe marker"},
            "permission_suggestions": suggestions, "permission_mode": "default"}


def hold_perm(shell, **kw):
    """afd-permission.sh's slot for the waity session (its transcript is sid-waity.jsonl, answered — no open question)."""
    shell["ask"].mkdir(parents=True, exist_ok=True)
    slot = perm_slot(**kw)
    (shell["ask"] / f"{slot['sid']}.perm.json").write_text(json.dumps(slot) + "\n")
    return slot


def take_perm(shell, sid="sid-waity", after=0.3):
    def run():
        time.sleep(after)
        for f in (f"{sid}.perm.answer", f"{sid}.perm.json"):
            try:
                os.remove(shell["ask"] / f)
            except OSError:
                pass
    t = threading.Thread(target=run, daemon=True)
    t.start()
    return t


def written(shell, sid="sid-waity"):
    return json.loads((shell["ask"] / f"{sid}.perm.answer").read_text())


# ---- the module: card, check, file names ----
def test_card_shows_tool_what_description_and_always_only_from_the_binarys_suggestions():
    c = PermSlots.card(perm_slot(), "waity")
    assert c["kind"] == "permission" and c["held"] is True and c["id"] == "perm-sid-waity-p1"
    assert c["tool"] == "Bash" and c["what"] == "echo PROBE > probe.txt" and c["description"] == "Write the probe marker"
    assert c["reason"] is None, "neither binary sends a reason (measured 2026-12-17): the card has the field, empty"
    assert c["always"] == "access to /w for this session", "the always label is the binary's own suggestion in words"
    assert c["label"] == "waity asks permission" and c["mode"] == "default"
    c = PermSlots.card(perm_slot(tool="Edit", tool_input={"file_path": "/w/notes.md", "old_string": "a", "new_string": "b"}, suggestions=[]), "waity")
    assert c["what"] == "/w/notes.md" and c["description"] == "" and c["always"] is None, "no suggestions: no always button"
    c = PermSlots.card(perm_slot(suggestions=RULES), "waity")
    assert c["always"] == "allow Bash(rm -rf node_modules) in this project (local settings)"
    c = PermSlots.card(dict(perm_slot(), reason="A variable in this command can't be checked before it runs"), "waity")
    assert c["reason"].startswith("A variable in this command"), "a reason, once a binary sends one, is shown"
    assert permslot.what({"url": "https://x.y/z"}) == "https://x.y/z" and permslot.what({"a": 1}) == '{"a": 1}'


def test_check_takes_allow_always_and_deny_with_words_and_refuses_the_rest():
    s = perm_slot()
    assert PermSlots.check(s, {"permission": {"allow": True}}) == {"kind": "allow", "always": False}
    assert PermSlots.check(s, {"permission": {"allow": True, "always": True}}) == {"kind": "allow", "always": True}
    assert PermSlots.check(s, {"permission": {"deny": True, "text": "  use   tmp "}}) == {"kind": "deny", "text": "use tmp"}
    assert PermSlots.check(s, {"permission": {"deny": True}}) == {"kind": "deny", "text": ""}
    with pytest.raises(ValueError, match="offered no 'always allow'"):
        PermSlots.check(perm_slot(suggestions=[]), {"permission": {"allow": True, "always": True}})
    for body in ({"permission": {}}, {"permission": {"allow": True, "deny": True}}, {"permission": "yes"}, {"answers": []}, {}):
        with pytest.raises(ValueError):
            PermSlots.check(s, body)


def test_the_permission_slot_has_its_own_files_so_question_readers_never_see_it(tmp_path):
    perms, asks = PermSlots(str(tmp_path)), permslot.askslot.AskSlots(str(tmp_path))
    (tmp_path / "s.perm.json").write_text(json.dumps(perm_slot(sid="s", pid=os.getpid())) + "\n")
    assert perms.held("s")["kind"] == "permission" and asks.held("s") is None, "AskSlots reads <sid>.json only"
    assert perms.slot_path("s").endswith("/s.perm.json") and perms.answer_path("s").endswith("/s.perm.answer")
    t = threading.Thread(target=lambda: (time.sleep(0.2), os.remove(tmp_path / "s.perm.answer")), daemon=True)
    t.start()
    ok, why, err = perms.answer("s", perms.held("s"), {"permission": {"allow": True, "always": True}})
    t.join(3)
    assert (ok, why, err) == (True, "", "")
    (tmp_path / "d.perm.json").write_text(json.dumps(perm_slot(sid="d", pid=4000000)) + "\n")
    assert perms.held("d") is None and not (tmp_path / "d.perm.json").exists(), "a dead hook's slot is dropped"


# ---- the server: the card, the answer, the refusals ----
def test_a_held_permission_makes_the_session_wait_and_the_card_comes_from_the_slot(shell):
    write_round(shell["trs"][14], answered=True)   # no open question in the transcript: only the permission slot makes it wait
    hold_perm(shell)
    v = _get(f"{shell['base']}/api/session/waity")
    assert v["live"]["status"] == "waiting" and v["dialog"]["kind"] == "permission", v["dialog"]
    d = v["dialog"]
    assert d["held"] is True and d["id"] == "perm-sid-waity-p1" and d["tool"] == "Bash" and d["what"] == "echo PROBE > probe.txt"
    assert d["description"] == "Write the probe marker" and d["always"] == "access to /w for this session" and d["reason"] is None
    st = _get(f"{shell['base']}/api/fleet-state")
    assert st["sessions"]["waity"]["question"] is True, "the ? flag: a held permission is a waiting question"
    qs = st.get("questions") or []
    assert any(q["project"] == "waity" and q["dialog"]["kind"] == "permission" for q in qs), "and it is in the pinned questions list"


def test_allow_once_always_and_deny_go_into_the_slot_as_data_and_nothing_is_typed(shell):
    write_round(shell["trs"][14], answered=True)
    for body, rec in (({"allow": True}, {"kind": "allow", "always": False}),
                      ({"allow": True, "always": True}, {"kind": "allow", "always": True}),
                      ({"deny": True, "text": "not there — use tmp/"}, {"kind": "deny", "text": "not there — use tmp/"})):
        hold_perm(shell)
        got = {}
        orig = take_perm.__wrapped__ if hasattr(take_perm, "__wrapped__") else None  # noqa: F841 — readability
        def run():
            time.sleep(0.3)
            got["rec"] = written(shell)
            for f in ("sid-waity.perm.answer", "sid-waity.perm.json"):
                os.remove(shell["ask"] / f)
        t = threading.Thread(target=run, daemon=True)
        t.start()
        r = _post(f"{shell['base']}/api/session/waity/answer", {"id": "perm-sid-waity-p1", "permission": body})
        t.join(5)
        assert r["ok"] is True, r
        assert {k: got["rec"][k] for k in rec} == rec and got["rec"]["via"] == "afos", got["rec"]
    calls = (shell["tmp"] / "calls.log").read_text() if (shell["tmp"] / "calls.log").exists() else ""
    assert "answer-dialog" not in calls and "answer" not in calls.replace("answered", ""), f"the driver never typed: {calls}"


def test_refusals_changed_pending_invalid_and_no_hold(shell):
    write_round(shell["trs"][14], answered=True)
    r = _post(f"{shell['base']}/api/session/waity/answer", {"id": "perm-sid-waity-p1", "permission": {"allow": True}})
    assert r["ok"] is False and r["why"] == "changed" and "no longer held" in r["error"], "no slot: answered in the console or ended"
    hold_perm(shell)
    r = _post(f"{shell['base']}/api/session/waity/answer", {"id": "perm-sid-waity-OLD", "permission": {"allow": True}})
    assert r["ok"] is False and r["why"] == "changed"
    r = _post(f"{shell['base']}/api/session/waity/answer", {"id": "perm-sid-waity-p1", "permission": {"allow": True, "deny": True}})
    assert r["ok"] is False and r["why"] == "invalid"
    hold_perm(shell, suggestions=[])
    r = _post(f"{shell['base']}/api/session/waity/answer", {"id": "perm-sid-waity-p1", "permission": {"allow": True, "always": True}})
    assert r["ok"] is False and r["why"] == "invalid" and "offered no" in r["error"], "always only when the binary offers it"
    hold_perm(shell)
    (shell["ask"] / "sid-waity.perm.answer").write_text('{"kind": "allow"}\n')
    r = _post(f"{shell['base']}/api/session/waity/answer", {"id": "perm-sid-waity-p1", "permission": {"deny": True}})
    assert r["ok"] is False and r["why"] == "pending", "an answer already on its way: the first wins"
    assert json.loads((shell["ask"] / "sid-waity.perm.answer").read_text())["kind"] == "allow"


def test_a_dead_hooks_slot_is_dropped_and_the_card_goes(shell):
    write_round(shell["trs"][14], answered=True)
    hold_perm(shell, pid=999999)
    v = _get(f"{shell['base']}/api/session/waity")
    assert v["dialog"] is None and v["live"]["status"] == "busy", v
    assert not (shell["ask"] / "sid-waity.perm.json").exists()


def test_the_snapshot_carries_a_held_permission_as_the_card_with_its_sid(tmp_path):
    import importlib.util
    spec = importlib.util.spec_from_file_location("session_snapshot", os.path.join(os.path.dirname(os.path.dirname(__file__)), "tools", "session_snapshot.py"))
    snap = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(snap)
    d = snap.dialog_of("waity", None, "sid-waity", None, perm=perm_slot())
    assert d["kind"] == "permission" and d["held"] is True and d["sid"] == "sid-waity" and d["id"] == "perm-sid-waity-p1"
    assert snap.dialog_of("waity", None, "sid-waity", None) is None
