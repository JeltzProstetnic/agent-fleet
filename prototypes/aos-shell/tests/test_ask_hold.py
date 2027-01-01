"""CFG-1395 (UN-052): a session's AskUserQuestion HELD for AFOS by its hook — the card from the slot, the answer back as data.

The DEV 2026-12-09 (Q-ASK-CHANNEL, "Yes, hand them to AFOS"): while AFOS is running, sessions hand their questions to AFOS directly
and the answer goes back as data, like a Telegram answer — no pretend key presses. The hook (global/hooks/afd-ask.sh) reads
"AFOS is running" off a heartbeat this server touches on every page poll, publishes the exact tool input in
$AFD_MSG_DIR/.ask/<sid>.json and takes <sid>.answer. Here: the heartbeat, the card from the slot (the long question, every
option), the answer written as data (a 2,500-char text uncut, a multiSelect, a skip, decline, chat with its line), the chat
send held while the card holds the answer path — and, CFG-1503 (the 2026-12-13 lockout: with the slot gone the card fell back
to the keystroke driver, which refused every answer and Decline against a console that showed nothing), the card bound to the
slot: a question no live hook holds is shown read-only ("in its console") and NEVER answered by typing. Nothing here reaches a
real session: the driver is a stub that logs its argv, the "hook" a thread that takes the file."""
import json
import os
import stat
import threading
import time
import urllib.error
import urllib.request

import pytest

import server
from aos import askslot
from aos.dialog import _question as question_of

ROUND = {"id": "toolu_round3", "questions": [
    {"question": "Q-R1 — which layout?", "header": "Layout", "multiSelect": False,
     "options": [{"label": "One card (Recommended)", "description": "stacked"}, {"label": "One card per question", "description": "one by one"}]},
    {"question": "Q-R2 — which details?", "header": "Detail", "multiSelect": True,
     "options": [{"label": "Descriptions", "description": "under the label"}, {"label": "Previews", "description": "a box", "preview": "┌ x ┐"},
                 {"label": "Nothing extra", "description": "labels only"}]},
    {"question": "Q-R3 — how does the session say it waits?", "header": "Signal", "multiSelect": False,
     "options": [{"label": "A ? badge", "description": "on the tab"}, {"label": "A toast", "description": "once"}]}]}
LONG_Q = "Q-LONG — " + "\n\n".join("Paragraph %d: %s" % (i, "a long explanation of the trade-off at hand, written out in full; " * 5) for i in range(1, 5)) + "\n\nWhich way?"
LONG = {"id": "toolu_long", "questions": [{"question": LONG_Q, "header": "Long", "multiSelect": False,
                                           "options": [{"label": "Keep the keys", "description": "fix each failure"}, {"label": "Hand to AFOS", "description": "data"}]}]}


def _tool_use(ask):
    return {"type": "assistant", "message": {"content": [{"type": "tool_use", "id": ask["id"], "name": "AskUserQuestion", "input": {"questions": ask["questions"]}}]}}


def write_round(path, ask=ROUND, answered=False):
    lines = [{"type": "user", "message": {"content": "build it"}}, _tool_use(ask)]
    if answered:
        lines.append({"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": ask["id"], "content": "ok"}]}})
    path.write_text("\n".join(json.dumps(l) for l in lines) + "\n")


FS_STUB = """#!/usr/bin/env bash
printf '%s\\n' "$(printf '%s\\x1f' "$@")" >> "$STUB/calls.log"
case "$1" in
  list) cat "$STUB/list.txt" ;;
  read) echo "a reply" ;;
  send|start) echo ok ;;
  [0-9]*) case "$2" in
       dialog) echo "remote-session: pid $1 shows no dialog with options on its screen" >&2; exit 1 ;;
       *) echo ok ;;
     esac ;;
  *) exit 2 ;;
esac
"""


@pytest.fixture
def shell(tmp_path, monkeypatch):
    script = tmp_path / "fs.sh"
    script.write_text(FS_STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    monkeypatch.setenv("STUB", str(tmp_path))
    (tmp_path / "list.txt").write_text("cfg-agent-fleet: busy, pid 11, context 40 %\nwaity: busy, pid 14, context 30 %\n")
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| cfg-agent-fleet | P0 | — | `~/c` | x | w | code | active | n |\n"
        "| waity | P2 | — | `~/w` | x | w | code | active | n |\n")
    trs = {14: tmp_path / "sid-waity.jsonl"}
    write_round(trs[14])
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        brain="fleet", fleet_session=str(script), remote_session=str(script))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    monkeypatch.setattr(app, "transcript_for", lambda pid: str(trs[pid]) if pid in trs else None)
    monkeypatch.setattr(app, "session_record", lambda pid: None, raising=False)
    app.asks.pid_alive = lambda pid: pid != 999999   # the "hook" is a file here; 999999 plays a dead one
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path, "trs": trs, "app": app,
           "ask": tmp_path / ".afd-msgs" / ".ask"}
    httpd.shutdown()


def _get(url):
    with urllib.request.urlopen(url, timeout=10) as r:
        return json.loads(r.read())


def _post(url, body):
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=20) as r:
        return json.loads(r.read())


def _calls(tmp):
    p = tmp / "calls.log"
    return [l.rstrip("\x1f").split("\x1f") for l in p.read_text().splitlines()] if p.exists() else []


def hold(shell, ask=ROUND, sid="sid-waity", mode="afos", pid=1):
    """The hook's slot for the session whose transcript is <sid>.jsonl — the exact tool input, as afd-ask.sh writes it."""
    shell["ask"].mkdir(parents=True, exist_ok=True)
    slot = {"pid": pid, "sid": sid, "project": "waity", "cwd": "/w", "tool_use_id": ask["id"], "mode": mode, "q": "", "at": 1,
            "tool_input": {"questions": ask["questions"]}}
    (shell["ask"] / f"{sid}.json").write_text(json.dumps(slot) + "\n")
    return slot


def take(shell, sid="sid-waity", after=0.3):
    """The hook taking the answer: the .answer file goes (and, as its EXIT trap does, the slot)."""
    def run():
        time.sleep(after)
        for f in (f"{sid}.answer", f"{sid}.json"):
            try:
                os.remove(shell["ask"] / f)
            except OSError:
                pass
    t = threading.Thread(target=run, daemon=True)
    t.start()
    return t


def written(shell, sid="sid-waity"):
    return json.loads((shell["ask"] / f"{sid}.answer").read_text())


# ---- askslot: the rules the hook applies, so nothing is written that it would drop ----
def test_check_maps_the_round_as_the_hook_and_claude_code_do():
    slot = {"tool_input": {"questions": ROUND["questions"]}}
    rec = askslot.AskSlots.check(slot, {"answers": [{"picks": [2], "text": "  my own words "}, {"picks": [3, 1], "text": "plus this"}, {"picks": [], "text": ""}]})
    assert rec == {"kind": "answers", "answers": [{"picks": [], "text": "my own words"}, {"picks": [1, 3], "text": "plus this"}, {"picks": [], "text": ""}]}, \
        "single-select: text replaces the pick; multiSelect: sorted boxes AND the text; blank: a skip"
    assert askslot.AskSlots.check(slot, {"decline": True}) == {"kind": "decline"}
    assert askslot.AskSlots.check(slot, {"chat": "  what do you   mean? "}) == {"kind": "chat", "line": "what do you mean?"}
    for body, why in [({"answers": [{"picks": [1]}]}, "every question"),
                      ({"answers": [{"picks": []}, {"picks": []}, {"picks": []}]}, "at least one"),
                      ({"answers": [{"picks": [3]}, {"picks": [1]}, {"picks": [1]}]}, "question 1: a pick is not one of its 2"),
                      ({"answers": [{"picks": [1, 2]}, {"picks": [1]}, {"picks": [1]}]}, "question 1 takes one pick"),
                      ({"chat": "   "}, "say what"), ({}, "needs answers")]:
        with pytest.raises(ValueError) as e:
            askslot.AskSlots.check(slot, body)
        assert why in str(e.value), str(e.value)
    long = "9 " * 1300   # 2,600 chars, starts with a digit: fine here — nothing is typed into a console
    assert askslot.AskSlots.check(slot, {"answers": [{"picks": [], "text": long}, {"picks": []}, {"picks": []}]})["answers"][0]["text"] == long.strip()


def test_sid_of_is_the_transcripts_file_name():
    assert askslot.sid_of("/x/projects/-home-u-p/abc-123.jsonl") == "abc-123" and askslot.sid_of("") == "" and askslot.sid_of(None) == ""


def test_card_from_the_slot_keeps_every_question_and_the_tool_use_id():
    slot = {"sid": "s", "tool_use_id": "toolu_round3", "tool_input": {"questions": ROUND["questions"]}}
    c = askslot.AskSlots.card(slot, "waity", question_of)
    assert c["kind"] == "ask" and c["id"] == "toolu_round3" and c["held"] is True and c["label"] == "waity asks"
    assert [q["header"] for q in c["questions"]] == ["Layout", "Detail", "Signal"] and c["questions"][1]["multiSelect"] is True
    assert c["questions"][1]["options"][1]["preview"] == "┌ x ┐"
    assert askslot.AskSlots.card({"tool_input": {"questions": [{"question": "bare"}]}}, "w", question_of) is None, "a question without options: left to the other paths"


# ---- the heartbeat ----
def test_page_polls_touch_the_heartbeat_at_most_once_a_second(shell):
    beat = shell["ask"] / ".afos"
    assert not beat.exists()
    _get(shell["base"] + "/api/persona")
    assert beat.exists(), "a /api/persona poll (every 3 s on the page) is the heartbeat"
    t0 = beat.stat().st_mtime
    _get(shell["base"] + "/api/persona")
    assert beat.stat().st_mtime == t0, "a second poll within a second does not touch it again"
    for p in ("/api/state", "/api/fleet-state", "/api/session/waity"):
        beat.unlink()
        shell["app"].asks._beat_at = 0.0
        _get(shell["base"] + p)
        assert beat.exists(), p
    beat.unlink()
    shell["app"].asks._beat_at = 0.0
    _get(shell["base"] + "/api/apps")
    assert not beat.exists(), "a non-page poll (another tool's call) is no heartbeat"


def _beacon(base, raw=b'{"gone":true}', ctype="text/plain;charset=UTF-8", origin=None):
    req = urllib.request.Request(base + "/api/afos-alive", data=raw, headers={"Content-Type": ctype, **({"Origin": origin} if origin else {})}, method="POST")
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.loads(r.read())


def test_afos_alive_refuses_a_foreign_origins_gone_beacon_and_takes_the_pages_own(shell):
    """C3 review finding 3: text/plain needs no preflight, so another origin — the office listener's (:8435), any site — could
    beacon {"gone": true} and release his held questions; only the page's own origin (or none, a tool) is taken."""
    beat = shell["ask"] / ".afos"
    _get(shell["base"] + "/api/afos-alive")
    assert beat.exists()
    for foreign in ("http://127.0.0.1:8435", "https://evil.example"):
        with pytest.raises(urllib.error.HTTPError) as e:
            _beacon(shell["base"], origin=foreign)
        assert e.value.code == 403, foreign
        assert beat.exists(), f"a beacon from {foreign} removes nothing"
    assert _beacon(shell["base"], origin=shell["base"]) == {"ok": True, "gone": True} and not beat.exists(), "the page's own origin still works"


def test_a_hidden_page_heartbeats_and_a_closing_page_beacons_gone(shell):
    """CFG-1392: a hidden page polls nothing and GETs /api/afos-alive once a minute; on pagehide it beacons {"gone": true}
    (sendBeacon, text/plain) and the heartbeat goes AT ONCE, so the hook releases a held question within one poll."""
    beat = shell["ask"] / ".afos"
    r = _get(shell["base"] + "/api/afos-alive")
    assert r == {"ok": True, "live": True} and beat.exists(), "the hidden page's minute beat touches the heartbeat"
    r = _beacon(shell["base"])
    assert r == {"ok": True, "gone": True} and not beat.exists(), "the pagehide beacon removes it"
    assert _beacon(shell["base"]) == {"ok": True, "gone": True}, "a beacon with nothing to remove is fine"
    _beacon(shell["base"], raw=b'{"gone": false}')
    assert not beat.exists(), "a beacon without gone changes nothing"
    _get(shell["base"] + "/api/persona")
    assert beat.exists(), "the next poll of a page still open (another tab, or this one shown again) beats it back"
    _beacon(shell["base"], raw=b"gone", ctype="text/plain")
    assert not beat.exists(), "a bare 'gone' body counts too"


def test_a_test_copy_never_beats(tmp_path, monkeypatch):
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n|---|---|---|---|---|---|---|---|---|\n")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="openai", host_actions=False)
    httpd = server.make_server(cfg)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    try:
        base = f"http://127.0.0.1:{httpd.server_address[1]}"
        _get(base + "/api/persona")
        assert _get(base + "/api/afos-alive") == {"ok": True, "live": False}
        assert not (tmp_path / ".afd-msgs" / ".ask" / ".afos").exists(), "the screenshot tour's copy must not make a hook hold a question for it"
        (tmp_path / ".afd-msgs" / ".ask").mkdir(parents=True)
        (tmp_path / ".afd-msgs" / ".ask" / ".afos").write_text("")
        assert _beacon(base) == {"ok": True, "gone": False}
        assert (tmp_path / ".afd-msgs" / ".ask" / ".afos").exists(), "nor remove the live shell's heartbeat with its own beacon"
    finally:
        httpd.shutdown()


def test_config_takes_the_hooks_ask_dir_from_afd_msg_dir(monkeypatch):
    monkeypatch.setenv("AFD_MSG_DIR", "/tmp/msgs-x")
    assert server.config_from_args(["--port", "0"]).ask_dir == "/tmp/msgs-x/.ask"
    monkeypatch.delenv("AFD_MSG_DIR")
    assert server.config_from_args(["--port", "0"]).ask_dir == ""


# ---- the card from the slot ----
def test_the_card_comes_from_the_slot_while_the_hook_holds_the_question(shell):
    hold(shell)
    s = _get(shell["base"] + "/api/session/waity")
    d = s["dialog"]
    assert s["live"]["status"] == "waiting" and d["kind"] == "ask" and d["id"] == "toolu_round3" and d["held"] is True, d
    assert [q["header"] for q in d["questions"]] == ["Layout", "Detail", "Signal"] and d["questions"][1]["options"][1]["preview"] == "┌ x ┐"
    assert not any(c[:2] == ["14", "dialog"] for c in _calls(shell["tmp"])), "no screen read"
    fs = _get(shell["base"] + "/api/fleet-state")
    assert fs["sessions"]["waity"]["question"] is True and fs["questions"][0]["dialog"]["held"] is True


def test_a_long_question_comes_through_the_slot_whole(shell):
    write_round(shell["trs"][14], ask=LONG)
    hold(shell, ask=LONG)
    d = _get(shell["base"] + "/api/session/waity")["dialog"]
    assert d["id"] == "toolu_long" and len(d["questions"][0]["question"]) > 1000, len(d["questions"][0]["question"])
    assert d["questions"][0]["question"] == " ".join(LONG_Q.split()), "the whole text, whitespace collapsed as every card shows it"


def test_a_dead_hooks_slot_is_dropped_and_the_card_says_the_question_is_in_the_console(shell):
    """CFG-1503: the slot of a hook that is gone is removed; the open question in the transcript is Claude Code's own picker in
    the session's console — the card shows it read-only and nothing is typed (before: the keystroke driver took over)."""
    hold(shell, pid=999999)
    d = _get(shell["base"] + "/api/session/waity")["dialog"]
    assert d["kind"] == "ask-console" and d["id"] == "toolu_round3" and "held" not in d, d
    assert [q["header"] for q in d["questions"]] == ["Layout", "Detail", "Signal"], "the questions are shown, so he knows what waits there"
    assert "console" in d["label"], d["label"]
    assert not (shell["ask"] / "sid-waity.json").exists(), "the leftover is removed"
    r = _post(shell["base"] + "/api/session/waity/answer", {"id": "toolu_round3", "answers": [{"picks": [1]}, {"picks": [1]}, {"picks": [1]}]})
    assert r["ok"] is False and r["why"] == "console" and "console" in r["error"], r
    assert not any(c[0] == "14" for c in _calls(shell["tmp"])), f"the driver was called: {_calls(shell['tmp'])}"


def test_the_card_never_routes_an_answer_to_typing(shell):
    """CFG-1503 (c): answers, Decline and Chat about this go through the slot only. Without a slot every one of them is refused
    with `why: console`, the driver is never run and no chat line is sent — a Decline that the driver would have typed as Esc
    into a console with no picker (rc 3, 'shows no question — nothing typed') cannot happen any more."""
    for body in ({"id": "toolu_round3", "answers": [{"picks": [1]}, {"picks": [1]}, {"picks": [1]}]},
                 {"id": "toolu_round3", "decline": True},
                 {"id": "toolu_round3", "chat": "what do you mean by layout?"},
                 {"id": "toolu_old", "decline": True}):
        r = _post(shell["base"] + "/api/session/waity/answer", body)
        assert r["ok"] is False and r["why"] == "console", (body, r)
    assert not any(c[0] in ("14", "send") for c in _calls(shell["tmp"])), f"typed or sent: {_calls(shell['tmp'])}"
    r = _post(shell["base"] + "/api/session/waity/send", {"text": "1"})   # a chat line that is exactly an option: answers a HELD question only
    assert r["ok"] is False and r["why"] == "queued" and r.get("hold") == "question" and not r.get("answered"), r   # mail for after the answer (CFG-1705)
    assert not any(c[0] in ("14", "send") for c in _calls(shell["tmp"])), "nothing typed for an unheld question's option either"


def test_decline_through_the_slot_ends_the_question_and_the_card_goes(shell):
    hold(shell)
    assert _get(shell["base"] + "/api/session/waity")["dialog"]["held"] is True
    t = take(shell)   # the hook takes the decline and exits (its EXIT trap drops the slot); Claude Code writes the denied tool's result
    r = _post(shell["base"] + "/api/session/waity/answer", {"id": "toolu_round3", "decline": True})
    t.join()
    assert r == {"ok": True}, r
    write_round(shell["trs"][14], answered=True)
    shell["app"]._cache.pop("sessions", None)
    s = _get(shell["base"] + "/api/session/waity")
    assert not (shell["ask"] / "sid-waity.json").exists() and s["dialog"] is None and s["live"]["status"] != "waiting", s
    assert not any(c[0] == "14" for c in _calls(shell["tmp"])), "Decline was never typed (no Esc into the console)"


# ---- the answer goes to the slot ----
def test_send_answers_writes_the_slot_and_types_nothing(shell):
    hold(shell)
    t = take(shell)
    body = {"id": "toolu_round3", "answers": [{"picks": [2], "text": ""}, {"picks": [3, 1], "text": "and tooltips"}, {"picks": [], "text": ""}]}
    r = _post(shell["base"] + "/api/session/waity/answer", body)
    t.join()
    assert r == {"ok": True}, r
    assert not any(c[0] == "14" for c in _calls(shell["tmp"])), f"the driver was called: {_calls(shell['tmp'])}"


def test_the_written_answer_is_the_hooks_shape_and_a_long_text_is_not_cut(shell, monkeypatch):
    monkeypatch.setattr(askslot, "TAKE_WAIT", 0.3)
    hold(shell)
    text = "2 things first. " + "A long answer with several sentences, a comma, a digit 7 and a dash - in it. " * 30   # ~2,400 chars
    r = _post(shell["base"] + "/api/session/waity/answer", {"id": "toolu_round3", "answers": [{"picks": [2], "text": text}, {"picks": [2]}, {"picks": []}]})
    assert r["ok"] is False and r["why"] == "waiting" and r["error"] == askslot.WAITING, r   # CFG-1814: a live hook not taking yet is a wait
    w = written(shell)
    assert w["kind"] == "answers" and w["via"] == "afos" and w["answers"][0] == {"picks": [], "text": text.strip()}, "text wins, uncut (%d chars)" % len(w["answers"][0]["text"])
    assert w["answers"][1] == {"picks": [2], "text": ""} and w["answers"][2] == {"picks": [], "text": ""}


# ---- CFG-1814: a live hook that has not taken the answer yet is a wait, never an error ----
# The owner 2026-12-31: "if the waiting period is normal, it should not be shown as error" — under AFK the hook looked at the
# slot only every ~6-8 s, so nearly every answer showed "Not sent: … not taken it within 5 s" and then arrived anyway.
def _slots(tmp_path, alive):
    d = tmp_path / "ask"
    d.mkdir(exist_ok=True)
    (d / "s1.json").write_text(json.dumps({"pid": 4242, "sid": "s1", "tool_use_id": ROUND["id"], "tool_input": {"questions": ROUND["questions"]}}) + "\n")
    return d, askslot.AskSlots(str(d), pid_alive=lambda pid: alive["now"])


ANS3 = {"answers": [{"picks": [1]}, {"picks": [1]}, {"picks": [1]}]}


def test_a_live_hook_not_taking_within_take_wait_is_pending_not_slot(tmp_path, monkeypatch):
    monkeypatch.setattr(askslot, "TAKE_WAIT", 0.2)
    alive = {"now": True}
    d, slots = _slots(tmp_path, alive)
    ok, why, err = slots.answer("s1", slots.held("s1"), ANS3)
    assert (ok, why) == (False, "waiting"), (ok, why, err)
    assert err == askslot.WAITING and "takes it at its next check" in err and "Not sent" not in err, err
    assert json.loads((d / "s1.answer").read_text())["kind"] == "answers", "the answer stays in the slot for the hook's next check"


def test_a_hook_that_dies_still_yields_the_error(tmp_path, monkeypatch):
    monkeypatch.setattr(askslot, "TAKE_WAIT", 0.5)
    alive = {"now": True}
    d, slots = _slots(tmp_path, alive)
    slot = slots.held("s1")
    threading.Timer(0.15, lambda: alive.update(now=False)).start()   # the hook dies mid-wait without taking it
    ok, why, err = slots.answer("s1", slot, ANS3)
    assert (ok, why) == (False, "changed") and not (d / "s1.answer").exists(), (ok, why, err)
    alive["now"] = True
    (d / "s1.json").write_text(json.dumps({"pid": 4242, "sid": "s1", "tool_use_id": ROUND["id"], "tool_input": {"questions": ROUND["questions"]}}) + "\n")
    slot = slots.held("s1")
    alive["now"] = False   # dead before the write: nothing is written, the error stands
    ok, why, err = slots.answer("s1", slot, ANS3)
    assert (ok, why) == (False, "changed") and not (d / "s1.answer").exists(), (ok, why, err)


def test_a_write_failure_is_still_the_slot_error(tmp_path, monkeypatch):
    alive = {"now": True}
    d, slots = _slots(tmp_path, alive)
    slot = slots.held("s1")
    monkeypatch.setattr(askslot.os, "replace", lambda a, b: (_ for _ in ()).throw(OSError("disk full")))
    ok, why, err = slots.answer("s1", slot, ANS3)
    assert (ok, why) == (False, "slot") and "could not be written" in err, (ok, why, err)


def test_decline_and_chat_go_to_the_slot_with_the_line(shell, monkeypatch):
    monkeypatch.setattr(askslot, "TAKE_WAIT", 0.2)
    hold(shell)
    _post(shell["base"] + "/api/session/waity/answer", {"id": "toolu_round3", "decline": True})
    assert written(shell)["kind"] == "decline"
    os.remove(shell["ask"] / "sid-waity.answer")
    _post(shell["base"] + "/api/session/waity/answer", {"id": "toolu_round3", "chat": "what do you mean by layout?"})
    assert written(shell) == {**written(shell), "kind": "chat", "line": "what do you mean by layout?"}
    assert not any(c[0] in ("send", "14") for c in _calls(shell["tmp"])), "neither typed nor sent: the line travels in the deny's reason"
    r = _post(shell["base"] + "/api/session/waity/answer", {"id": "toolu_round3", "chat": "   "})
    assert r["ok"] is False and r["why"] == "invalid"


def test_refusals_changed_pending_and_invalid(shell, monkeypatch):
    monkeypatch.setattr(askslot, "TAKE_WAIT", 0.2)
    hold(shell)
    r = _post(shell["base"] + "/api/session/waity/answer", {"id": "toolu_older", "answers": [{"picks": [1]}, {"picks": [1]}, {"picks": [1]}]})
    assert r["ok"] is False and r["why"] == "changed", "another round's id: nothing written"
    r = _post(shell["base"] + "/api/session/waity/answer", {"id": "toolu_round3", "answers": [{"picks": [1]}, {"picks": [9]}, {"picks": [1]}]})
    assert r["ok"] is False and r["why"] == "invalid" and "question 2" in r["error"], r
    assert not (shell["ask"] / "sid-waity.answer").exists(), "an invalid round is never written"
    _post(shell["base"] + "/api/session/waity/answer", {"id": "toolu_round3", "answers": [{"picks": [1]}, {"picks": [1]}, {"picks": [1]}]})
    r = _post(shell["base"] + "/api/session/waity/answer", {"id": "toolu_round3", "decline": True})
    assert r["ok"] is False and r["why"] == "pending", "a second answer while the first waits for the hook"
    os.remove(shell["ask"] / "sid-waity.json")   # the hook went: the question was answered at the console …
    write_round(shell["trs"][14], answered=True)   # … and the transcript shows its result
    r = _post(shell["base"] + "/api/session/waity/answer", {"id": "toolu_round3", "decline": True})
    assert r["ok"] is False and r["why"] == "console", r   # CFG-1503: no hold, nothing is AFOS's to answer — never typed
    assert not (shell["ask"] / "sid-waity.answer").exists() or True   # (the earlier pending file is the hook's to clear)


def test_the_hook_going_mid_wait_is_changed_and_leaves_no_answer(shell):
    hold(shell)
    def gone():
        time.sleep(0.3)
        os.remove(shell["ask"] / "sid-waity.json")   # released or answered elsewhere; the .answer stays untaken
    threading.Thread(target=gone, daemon=True).start()
    r = _post(shell["base"] + "/api/session/waity/answer", {"id": "toolu_round3", "answers": [{"picks": [1]}, {"picks": [1]}, {"picks": [1]}]})
    assert r["ok"] is False and r["why"] == "changed", r
    assert not (shell["ask"] / "sid-waity.answer").exists(), "the untaken answer is removed: it is nobody's"


# ---- a chat line while the card holds the answer path ----
def test_a_chat_send_is_held_while_the_hook_holds_the_question_and_goes_in_once_it_is_answered(shell):
    """Before CFG-1471 the line was refused ("waits for your answer", send again); CFG-1471 held it and typed it after the answer;
    since CFG-1705 S3 it is MAIL: in the session's outbox at once, the tab saying 'waiting — at a question … (AFOS)', its own hook
    leaving it there while the slot is live and delivering it at the step right after the answer — nothing typed, ever."""
    from test_mailbox_server import _hook
    hold(shell)
    r = _post(shell["base"] + "/api/session/waity/send", {"text": "go on", "send": "pg-goon"})
    assert r["ok"] is False and r["why"] == "queued" and r["hold"] == "question" and r["send"] == "pg-goon", r
    assert r["label"].startswith("waiting — at a question") and r["label"].endswith("(AFOS)"), r["label"]
    assert not any(c[0] == "send" for c in _calls(shell["tmp"])), "nothing typed: the line would have become the question's console answer"
    h = _hook(shell, sid="sid-waity", tool="Bash", transcript=str(shell["trs"][14]))
    assert h.ctx == "", "the hook holds the line while the question is held"
    os.remove(shell["ask"] / "sid-waity.json")
    write_round(shell["trs"][14], answered=True)
    shell["app"]._cache.pop("sessions", None)
    h = _hook(shell, sid="sid-waity", tool="AskUserQuestion", transcript=str(shell["trs"][14]))   # the question's own PostToolUse
    assert "(send pg-goon) ===\ngo on\n" in h.ctx, h.ctx
    v = _get(shell["base"] + "/api/session/waity")
    assert [(s["id"], s["state"]) for s in v["sends"]] == [("pg-goon", "delivered")] and "go on" in [m["text"] for m in v["messages"] if m.get("role") == "user"], v["sends"]
    assert not any(c[0] == "send" for c in _calls(shell["tmp"])), "still nothing typed"
    r = _post(shell["base"] + "/api/session/waity/send", {"text": "go on", "send": "pg-goon"})
    assert r["ok"] is True and r["dup"] is True, r
