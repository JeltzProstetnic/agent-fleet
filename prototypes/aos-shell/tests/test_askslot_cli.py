"""tools/askslot_cli.py (CFG-1511): the ask slot of THIS machine's sessions, driven by AFOS on ANOTHER machine through the
forced-command dispatcher (afos-remote.sh `ask.beat` / `ask.gone` / `ask.answer`). Three verbs, each the local mechanism of
aos/askslot.py run on the session's own machine: --beat touches the heartbeat the hooks here read as "AFOS is running" (so a
question asked here is HELD for the card over there), --gone is the page's pagehide beacon, --answer writes the card's answer
into the hook's slot as data — checked against the slot's questions as the local card's answer is (AskSlots.check), the id
compared, the hook's take awaited — and never a key pressed anywhere. Hermetic: a temp slot dir, this test's pid as the holder,
a thread for the hook that takes the file. Nothing here reaches a real session or an ssh connection."""
import json
import os
import subprocess
import sys
import threading
import time

from test_ask_hold import ROUND

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
CLI = os.path.join(ROOT, "tools", "askslot_cli.py")
DEAD_PID = 4000000   # past pid_max on every fleet box: nobody's


def run(ask_dir, *args, stdin="", env_extra=None):
    """(exit code, the JSON answer | None, stderr) of the CLI with $AFD_MSG_DIR pointing at the slot dir's parent (as the hooks'
    own override does) — a python -I run, as the dispatcher runs it."""
    env = dict(os.environ, AFD_MSG_DIR=str(ask_dir.parent), HOME=str(ask_dir.parent.parent), **(env_extra or {}))
    r = subprocess.run([sys.executable, "-I", CLI, *args], input=stdin, capture_output=True, text=True, timeout=60, env=env)
    print(r.stderr[-1000:])
    return r.returncode, (json.loads(r.stdout) if r.stdout.strip() else None), r.stderr


def slot(ask_dir, sid="s-502", ask=ROUND, pid=None):
    """The hook's slot for a session, as afd-ask.sh writes it — the holder is this test unless `pid` says otherwise."""
    ask_dir.mkdir(parents=True, exist_ok=True)
    rec = {"pid": pid or os.getpid(), "sid": sid, "project": "notes", "cwd": "/n", "tool_use_id": ask["id"], "mode": "afos", "q": "", "at": 1,
           "tool_input": {"questions": ask["questions"]}}
    (ask_dir / f"{sid}.json").write_text(json.dumps(rec) + "\n")
    return rec


def taker(ask_dir, sid="s-502", after=0.3, keep_slot=False):
    """The hook taking the answer after `after` s: the record it took lands in `got` (the slot goes too, as the hook's trap drops it)."""
    got = {}

    def go():
        end = time.monotonic() + 10
        while time.monotonic() < end and not (ask_dir / f"{sid}.answer").exists():
            time.sleep(0.02)
        time.sleep(after)
        try:
            got["rec"] = json.loads((ask_dir / f"{sid}.answer").read_text())
            os.remove(ask_dir / f"{sid}.answer")
        except OSError:
            got["rec"] = None
        if not keep_slot:
            try:
                os.remove(ask_dir / f"{sid}.json")
            except OSError:
                pass
    t = threading.Thread(target=go, daemon=True)
    t.start()
    got["thread"] = t
    return got


def test_beat_touches_the_heartbeat_the_hooks_read_and_gone_removes_it(tmp_path):
    ask = tmp_path / "home" / ".afd-msgs" / ".ask"
    rc, j, _ = run(ask, "--beat")
    assert rc == 0 and j == {"ok": True, "beat": True}, j
    assert (ask / ".afos").is_file(), "the heartbeat file, the dir made on the way"
    os.utime(ask / ".afos", (1_000_000_000, 1_000_000_000))
    rc, j, _ = run(ask, "--beat")
    assert rc == 0 and j["ok"] is True and (ask / ".afos").stat().st_mtime > time.time() - 60, "a second beat refreshes the mtime (what afd_afos_alive reads)"
    rc, j, _ = run(ask, "--gone")
    assert rc == 0 and j == {"ok": True, "gone": True} and not (ask / ".afos").exists(), "the pagehide beacon: no viewer"
    rc, j, _ = run(ask, "--gone")
    assert rc == 0 and j == {"ok": True, "gone": False}, "nothing to remove is no error"
    assert sorted(os.listdir(ask)) == [], "beat and gone touch nothing but .afos"


def test_the_answer_is_written_into_the_slot_as_the_local_card_writes_it_and_the_hooks_take_awaited(tmp_path):
    ask = tmp_path / "home" / ".afd-msgs" / ".ask"
    slot(ask)
    got = taker(ask)
    body = {"sid": "s-502", "id": ROUND["id"], "answers": [{"picks": [2], "text": ""}, {"picks": [3, 1], "text": "plus this"}, {"picks": [], "text": "  my own words, 2500 of them " + "x" * 2500}]}
    rc, j, _ = run(ask, "--answer", stdin=json.dumps(body))
    got["thread"].join(5)
    assert rc == 0 and j == {"ok": True}, j
    rec = got["rec"]
    assert rec["kind"] == "answers" and rec["via"] == "afos" and isinstance(rec["at"], int), rec
    assert rec["answers"] == [{"picks": [2], "text": ""}, {"picks": [1, 3], "text": "plus this"}, {"picks": [], "text": body["answers"][2]["text"].strip()}], \
        "AskSlots.check's record: picks sorted, text stripped and uncut — the hook maps it as Claude Code's own picker would"
    assert not (ask / "s-502.answer").exists()
    # decline and chat: the same two records the local card writes
    slot(ask)
    got = taker(ask)
    rc, j, _ = run(ask, "--answer", stdin=json.dumps({"sid": "s-502", "id": ROUND["id"], "decline": True}))
    got["thread"].join(5)
    assert (rc, j) == (0, {"ok": True}) and got["rec"]["kind"] == "decline" and got["rec"]["via"] == "afos"
    slot(ask)
    got = taker(ask)
    rc, j, _ = run(ask, "--answer", stdin=json.dumps({"sid": "s-502", "id": ROUND["id"], "chat": "  tell me  more "}))
    got["thread"].join(5)
    assert (rc, j) == (0, {"ok": True}) and got["rec"] == {"kind": "chat", "line": "tell me more", "via": "afos", "at": got["rec"]["at"]}, \
        "the chat line travels IN the record (the hook carries it in its deny reason): no separate send over the hop"
    # the fallback id a hold without a tool_use id gets (held-<sid>) answers too
    rec = slot(ask)
    rec["tool_use_id"] = ""
    (ask / "s-502.json").write_text(json.dumps(rec) + "\n")
    got = taker(ask)
    rc, j, _ = run(ask, "--answer", stdin=json.dumps({"sid": "s-502", "id": "held-s-502", "decline": True}))
    got["thread"].join(5)
    assert (rc, j) == (0, {"ok": True}) and got["rec"]["kind"] == "decline"


def test_refusals_write_nothing_and_say_why_in_the_cards_words(tmp_path):
    ask = tmp_path / "home" / ".afd-msgs" / ".ask"
    ask.mkdir(parents=True)
    body = {"sid": "s-502", "id": ROUND["id"], "answers": [{"picks": [1], "text": ""}, {"picks": [], "text": ""}, {"picks": [], "text": ""}]}
    rc, j, _ = run(ask, "--answer", stdin=json.dumps(body))
    assert rc == 0 and j["ok"] is False and j["why"] == "console", "no hook holds it: Claude Code's own picker is up in that console — as the local card's refusal"
    assert "not held" in j["error"] and not (ask / "s-502.answer").exists()
    slot(ask, pid=DEAD_PID)
    rc, j, _ = run(ask, "--answer", stdin=json.dumps(body))
    assert j["ok"] is False and j["why"] == "console" and not (ask / "s-502.json").exists(), "a dead hook's leftover slot is no hold: removed, refused"
    slot(ask)
    rc, j, _ = run(ask, "--answer", stdin=json.dumps(dict(body, id="toolu_old")))
    assert j["ok"] is False and j["why"] == "changed" and "changed" in j["error"] and not (ask / "s-502.answer").exists(), "another round's id: nothing written"
    rc, j, _ = run(ask, "--answer", stdin=json.dumps(dict(body, answers=[{"picks": [9], "text": ""}, {"picks": [], "text": ""}, {"picks": [], "text": ""}])))
    assert j["ok"] is False and j["why"] == "invalid" and "question 1" in j["error"] and not (ask / "s-502.answer").exists(), "a pick past the options: the card's own reason"
    rc, j, _ = run(ask, "--answer", stdin=json.dumps(dict(body, answers=[{"picks": [1], "text": ""}])))
    assert j["ok"] is False and j["why"] == "invalid" and "3 asked, 1 given" in j["error"]
    rc, j, _ = run(ask, "--answer", stdin=json.dumps({"sid": "s-502", "id": ROUND["id"], "chat": "   "}))
    assert j["ok"] is False and j["why"] == "invalid"
    # the hook does not take it in time: written, reported, left for the hook (as the local card does)
    rc, j, _ = run(ask, "--answer", "--wait", "0.3", stdin=json.dumps(body))
    assert j["ok"] is False and j["why"] == "waiting" and "next check" in j["error"] and (ask / "s-502.answer").exists()   # CFG-1814: a wait
    rc, j, _ = run(ask, "--answer", stdin=json.dumps({"sid": "s-502", "id": ROUND["id"], "decline": True}))
    assert j["ok"] is False and j["why"] == "pending", "an answer already on its way: the first wins"
    assert json.loads((ask / "s-502.answer").read_text())["kind"] == "answers", "… and the first is still the one in the file"


def test_hostile_or_malformed_input_is_refused_before_anything_is_touched(tmp_path):
    ask = tmp_path / "home" / ".afd-msgs" / ".ask"
    slot(ask)
    before = sorted(os.listdir(ask))
    for body in ({"sid": "../../.bashrc", "id": "toolu_1", "decline": True}, {"sid": "a/b", "id": "toolu_1", "decline": True},
                 {"sid": "a..b", "id": "toolu_1", "decline": True}, {"sid": ".afos", "id": "toolu_1", "decline": True},
                 {"sid": "s-502", "id": "x\ny", "decline": True}, {"sid": "s-502", "id": "", "decline": True}, {"sid": 5, "id": "toolu_1", "decline": True},
                 {"id": "toolu_1", "decline": True}, {"sid": "s-502", "decline": True}, {"sid": "s-502", "id": ROUND["id"]},
                 {"sid": "s-502", "id": ROUND["id"], "decline": True, "chat": "x"}, {"sid": "s-502", "id": ROUND["id"], "answers": "x"},
                 ["s-502"], "s-502"):
        rc, j, _ = run(ask, "--answer", stdin=json.dumps(body))
        assert rc == 2 and j["ok"] is False and "why" not in j and j.get("error"), (body, rc, j)
    rc, j, _ = run(ask, "--answer", stdin="not json")
    assert rc == 2 and j["ok"] is False
    rc, j, _ = run(ask, "--answer", stdin="")
    assert rc == 2 and j["ok"] is False, "an empty body is no answer"
    assert sorted(os.listdir(ask)) == before, "nothing written, nothing removed"
    r = subprocess.run([sys.executable, "-I", CLI], capture_output=True, text=True, timeout=30)
    assert r.returncode == 2 and not r.stdout.strip(), "a verb is required"
    r = subprocess.run([sys.executable, "-I", CLI, "--beat", "--gone"], capture_output=True, text=True, timeout=30)
    assert r.returncode == 2, "one verb at a time"


# ---- CFG-1542 S4: --permission, the perm.answer verb's CLI — a tool permission request afd-permission.sh holds here ----
def perm_slot(ask_dir, sid="s-502", pid=None, suggestions=True):
    ask_dir.mkdir(parents=True, exist_ok=True)
    rec = {"pid": pid or os.getpid(), "kind": "permission", "sid": sid, "project": "notes", "cwd": "/n", "prompt_id": "p9", "tool_use_id": "",
           "mode": "afos", "q": "", "at": 1, "tool_name": "Bash", "tool_input": {"command": "echo x > y", "description": "d"},
           "permission_suggestions": [{"type": "addDirectories", "directories": ["/n"], "destination": "session"}] if suggestions else [],
           "permission_mode": "default"}
    (ask_dir / f"{sid}.perm.json").write_text(json.dumps(rec) + "\n")
    return rec


def perm_taker(ask_dir, sid="s-502", after=0.3):
    got = {}

    def go():
        end = time.monotonic() + 10
        while time.monotonic() < end and not (ask_dir / f"{sid}.perm.answer").exists():
            time.sleep(0.02)
        time.sleep(after)
        try:
            got["rec"] = json.loads((ask_dir / f"{sid}.perm.answer").read_text())
            os.remove(ask_dir / f"{sid}.perm.answer")
        except OSError:
            got["rec"] = None
        try:
            os.remove(ask_dir / f"{sid}.perm.json")
        except OSError:
            pass
    t = threading.Thread(target=go, daemon=True)
    t.start()
    got["thread"] = t
    return got


def test_permission_answers_go_into_the_perm_slot_and_the_hooks_take_is_awaited(tmp_path):
    ask = tmp_path / "home" / ".afd-msgs" / ".ask"
    for body, want in (({"allow": True}, {"kind": "allow", "always": False}), ({"allow": True, "always": True}, {"kind": "allow", "always": True}),
                       ({"deny": True, "text": " no,  use tmp "}, {"kind": "deny", "text": "no, use tmp"}), ({"deny": True}, {"kind": "deny", "text": ""})):
        perm_slot(ask)
        got = perm_taker(ask)
        rc, j, _ = run(ask, "--permission", stdin=json.dumps({"sid": "s-502", "id": "perm-s-502-p9", "permission": body}))
        got["thread"].join(5)
        assert (rc, j) == (0, {"ok": True}), (body, rc, j)
        rec = got["rec"]
        assert {k: rec[k] for k in want} == want and rec["via"] == "afos" and isinstance(rec["at"], int), rec
    assert not (ask / "s-502.perm.answer").exists() and not (ask / "s-502.json").exists(), "nothing of the question slot is touched"


def test_permission_refusals_changed_invalid_pending_slot_and_malformed(tmp_path):
    ask = tmp_path / "home" / ".afd-msgs" / ".ask"
    ask.mkdir(parents=True)
    body = {"sid": "s-502", "id": "perm-s-502-p9", "permission": {"allow": True}}
    rc, j, _ = run(ask, "--permission", stdin=json.dumps(body))
    assert rc == 0 and j["ok"] is False and j["why"] == "changed" and "no longer held" in j["error"], "no hook holds it: answered in its console or ended"
    perm_slot(ask, pid=DEAD_PID)
    rc, j, _ = run(ask, "--permission", stdin=json.dumps(body))
    assert j["ok"] is False and j["why"] == "changed" and not (ask / "s-502.perm.json").exists(), "a dead hook's slot is dropped"
    perm_slot(ask)
    rc, j, _ = run(ask, "--permission", stdin=json.dumps(dict(body, id="perm-s-502-OLD")))
    assert j["ok"] is False and j["why"] == "changed"
    perm_slot(ask, suggestions=False)
    rc, j, _ = run(ask, "--permission", stdin=json.dumps({"sid": "s-502", "id": "perm-s-502-p9", "permission": {"allow": True, "always": True}}))
    assert j["ok"] is False and j["why"] == "invalid" and "offered no" in j["error"], "always only from the binary's own suggestions"
    perm_slot(ask)
    rc, j, _ = run(ask, "--permission", "--wait", "0.3", stdin=json.dumps(body))
    assert j["ok"] is False and j["why"] == "waiting" and (ask / "s-502.perm.answer").exists()
    rc, j, _ = run(ask, "--permission", stdin=json.dumps(dict(body, permission={"deny": True})))
    assert j["ok"] is False and j["why"] == "pending", "the first answer wins"
    before = sorted(os.listdir(ask))
    for bad in ({"sid": "s-502", "id": "perm-s-502-p9"}, {"sid": "s-502", "id": "perm-s-502-p9", "permission": {}},
                {"sid": "s-502", "id": "perm-s-502-p9", "permission": {"allow": True, "deny": True}},
                {"sid": "s-502", "id": "perm-s-502-p9", "permission": {"allow": "yes"}},
                {"sid": "s-502", "id": "perm-s-502-p9", "permission": {"deny": True, "text": 5}},
                {"sid": "s-502", "id": "perm-s-502-p9", "permission": {"allow": True}, "chat": "x"},
                {"sid": "../x", "id": "perm-s-502-p9", "permission": {"allow": True}}, {"sid": "s-502", "id": "a b", "permission": {"allow": True}},
                ["s-502"], "s"):
        rc, j, _ = run(ask, "--permission", stdin=json.dumps(bad))
        assert rc == 2 and j["ok"] is False and "why" not in j, (bad, rc, j)
    assert sorted(os.listdir(ask)) == before, "nothing written, nothing removed"
