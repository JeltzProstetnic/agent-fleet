"""aos/machines.py (CFG-1321 S1–S3): the ONE seam through which AFOS reaches the sessions of another machine — a runner that
does `ssh -i <key> <host> <verb>` with JSON on stdin against afos-remote.sh — replaced here by a fake. The DEV's decisions (design
§0): a machine chip on every session, the same project on both machines = two tabs (two keys), an unreachable machine's
sessions stay grey until it answers, typing works as local (the gate on the target decides), files go to the target's inbox
(`put`), "Start it" offers both machines, a session outside tmux is read-only, the 3–5 warning counts both machines. No config
= single-machine mode, exactly as today. Nothing here opens an ssh connection."""
import base64
import json
import threading
import time

import pytest

from aos import machines
from aos.machines import Machines, RemoteDialogClient, RemoteFleetClient, load_config, split_key

CONFIG = {"this": "wsl", "start_default": "wsl", "machines": [
    {"id": "wsl", "label": "WSL"},
    {"id": "z8", "label": "Z8", "host": "z8", "user": "user", "key": "~/.ssh/afos_z8_ed25519", "from": "10.0.0.7"}]}
SNAP = {"v": 1, "machine": "z8", "label": "Z8", "host": "z8", "rev": "abc", "at": 1000.0, "errors": [], "sessions": [
    {"project": "lab", "pid": 501, "sid": "501:s-501", "status": "busy", "context": 40, "question": False, "asked_at": None,
     "persona": "companion", "idle_s": None, "confidential": False, "drivable": True, "dialog": None,
     "statusline": {"project": "lab", "status": "busy", "model": "Opus", "context": {"pct": 40}, "week": None, "five": None},
     "ctx": {"pct": 40, "band": "green", "used_k": None, "size": None}, "size": 10},
    {"project": "notes", "pid": 502, "sid": "502:s-502", "status": "waiting", "context": 10, "question": True, "asked_at": 999.0,
     "persona": None, "idle_s": None, "confidential": False, "drivable": False,
     "dialog": {"kind": "ask", "id": "toolu_1", "label": "notes asks", "questions": [{"question": "Go?", "header": "Go", "multiSelect": False,
                                                                                  "options": [{"label": "Yes", "description": "", "preview": None}, {"label": "No", "description": "", "preview": None}]}]},
     "statusline": None, "ctx": None, "size": 20},
    {"project": "secret", "pid": 503, "sid": "503:s-503", "status": "busy", "context": 5, "question": False, "asked_at": None,
     "persona": None, "idle_s": None, "confidential": True, "drivable": True, "dialog": None, "statusline": None, "ctx": None, "size": 1}]}


class Fake:
    """The runner: records every call, answers from a script per (machine, verb)."""
    def __init__(self, answers=None, rc=0):
        self.calls, self.answers, self.rc, self.down = [], answers or {}, rc, set()

    def __call__(self, m, verb, payload):
        self.calls.append((m["id"], verb, json.loads(json.dumps(payload))))
        if m["id"] in self.down:
            return 255, "", "ssh: connect to host z8 port 22: No route to host"
        a = self.answers.get((m["id"], verb))
        if callable(a):
            a = a(payload)
        if a is None:
            a = {"ok": True, "rc": 0, "out": "", "err": ""}
        return self.rc, json.dumps(a), ""


def ran(rc=0, out="", err=""):
    return {"ok": True, "rc": rc, "out": out, "err": err}


def snap_answer(snap=SNAP):
    return ran(out=json.dumps(snap))


def sync_bg(key, ttl, fn):   # App._background stand-in: run it now
    return fn()


# ---- config ----
def test_no_config_means_single_machine_mode_as_today(tmp_path):
    assert load_config(None) is None and load_config(str(tmp_path / "missing.json")) is None
    (tmp_path / "bad.json").write_text("{not json")
    assert load_config(str(tmp_path / "bad.json")) is None
    m = Machines(None)
    assert m.enabled is False and m.remote == [] and m.view() == {"multi": False}
    assert m.is_remote("lab@z8") is False, "no machines: an @ in a tab name means nothing"
    assert m.remote_sessions({}, sync_bg) == {} and m.key("x", None) == "x"
    assert m.live_counts({"a": {"live": True}, "b": {"live": False}}) == (1, {})


def test_config_is_validated_and_the_view_names_this_machine_and_the_default(tmp_path):
    p = tmp_path / "machines.json"
    p.write_text(json.dumps(CONFIG))
    c = load_config(str(p))
    assert c["this"] == "wsl" and [m["id"] for m in c["machines"]] == ["wsl", "z8"]
    m = Machines(c, runner=Fake())
    assert m.enabled and [x["id"] for x in m.remote] == ["z8"] and m.label("z8") == "Z8" and m.label("wsl") == "WSL"
    v = m.view()
    assert v["multi"] is True and v["this"] == "wsl" and v["start_default"] == "wsl"
    assert v["list"] == [{"id": "wsl", "label": "WSL", "up": True, "since": None}, {"id": "z8", "label": "Z8", "up": None, "since": None}], "the Z8 before its first answer: unknown"
    for bad in ({"this": "nope", "machines": CONFIG["machines"]}, {"machines": CONFIG["machines"]}, {"this": "wsl", "machines": [{"id": "wsl"}, {"id": "z8"}]},
                {"this": "wsl", "machines": [{"id": "wsl", "label": "WSL"}, {"id": "Z 8", "label": "Z8", "host": "z8"}]}, []):
        p.write_text(json.dumps(bad))
        assert load_config(str(p)) is None, bad
    p.write_text(json.dumps(dict(CONFIG, start_default="z8")))
    assert Machines(load_config(str(p))).view()["start_default"] == "z8", "after the move the default flips by config (Q-1321-6)"
    p.write_text(json.dumps(dict(CONFIG, start_default="nope")))
    assert Machines(load_config(str(p))).view()["start_default"] == "wsl", "an unknown default falls back to this machine"


def test_keys_split_at_the_last_at_sign():
    m = Machines(CONFIG)
    assert split_key("lab@z8") == ("lab", "z8") and split_key("lab") == ("lab", None)
    assert m.key("lab", "z8") == "lab@z8" and m.key("lab", "wsl") == "lab" and m.key("lab", None) == "lab"
    assert m.is_remote("lab@z8") is True and m.is_remote("lab") is False and m.is_remote("lab@wsl") is False
    assert m.is_remote("lab@mars") is False, "an unknown machine is not remote: the route is 404, not an ssh attempt"


def test_ssh_argv_uses_the_dedicated_key_batch_mode_and_the_verb_alone():
    argv = machines.ssh_argv(CONFIG["machines"][1], "snapshot")
    assert argv[0] == "ssh" and "BatchMode=yes" in argv and "ConnectTimeout=3" in argv and "IdentitiesOnly=yes" in argv
    assert argv[argv.index("-i") + 1].endswith("/.ssh/afos_z8_ed25519") and argv[-2:] == ["user@z8", "snapshot"]
    assert argv.count("snapshot") == 1 and all(" " not in a for a in argv[-2:]), "the verb is the whole remote command; arguments go on stdin"
    assert machines.ssh_argv({"id": "z8", "label": "Z8", "host": "z8"}, "view")[-2:] == ["z8", "view"], "no user, no key: the ssh config's"


# ---- the snapshot: merged sessions, chips, grey ----
def test_remote_sessions_are_merged_under_project_at_machine_keys_shaped_like_local_ones():
    fake = Fake({("z8", "snapshot"): snap_answer()})
    m = Machines(CONFIG, runner=fake)
    out = m.remote_sessions({"coordinator": "coordinator", "companion": "companion"}, sync_bg)
    assert fake.calls == [("z8", "snapshot", {"names": {"coordinator": "coordinator", "companion": "companion"}})], "one snapshot call per remote machine, the names along"
    assert sorted(out) == ["lab@z8", "notes@z8", "secret@z8"]
    c = out["lab@z8"]
    assert c["live"] is True and c["machine"] == "z8" and c["reachable"] is True and c["drivable"] is True
    assert c["sid"] == "501:s-501" and c["persona"] == "persona:companion" and c["_status"] == "busy" and c["question"] is False
    assert c["ctx"]["pct"] == 40 and c["loop"] is None and c["care"] is False and c["autocls"] is None and c["parked"] == []
    assert c["project"] == "lab" and c["pid"] == 501 and c["context"] == 40 and c["statusline"]["model"] == "Opus"
    p = out["notes@z8"]
    assert p["question"] is True and p["_status"] == "waiting" and p["drivable"] is False and p["dialog"]["id"] == "toolu_1"
    assert p["persona"] == "persona:coordinator", "no persona read: the default (the Coordinator), as locally"
    assert out["secret@z8"]["confidential"] is True and out["secret@z8"]["dialog"] is None
    assert m.live_counts({**out, "cfg-agent-fleet": {"live": True, "machine": "wsl"}, "life": {"live": False, "machine": "wsl"}}) == (4, {"wsl": 1, "z8": 3}), "the 3–5 warning counts both machines (Q-1321-10)"
    live = m.remote_live(out)
    assert live["lab@z8"] == {"status": "busy", "pid": 501, "context": 40} and set(live) == set(out)
    other = m.remote_sessions({}, sync_bg, default_persona="persona:designer")
    assert other["notes@z8"]["persona"] == "persona:designer" and other["lab@z8"]["persona"] == "persona:companion", "the caller's default"


def test_an_unreachable_machine_keeps_its_last_sessions_grey_until_it_answers():
    fake = Fake({("z8", "snapshot"): snap_answer()})
    clock = [1000.0]
    m = Machines(CONFIG, runner=fake, now=lambda: clock[0])
    m.remote_sessions({}, sync_bg)
    assert m.view()["list"][1] == {"id": "z8", "label": "Z8", "up": True, "since": None}
    fake.down.add("z8")
    clock[0] = 1300.0
    out = m.remote_sessions({}, sync_bg)
    assert sorted(out) == ["lab@z8", "notes@z8", "secret@z8"], "the last answer's sessions stay"
    assert all(s["reachable"] is False for s in out.values()), "… grey (Q-1321-3: until it answers)"
    row = m.view()["list"][1]
    assert {k: row[k] for k in ("id", "label", "up", "since")} == {"id": "z8", "label": "Z8", "up": False, "since": 1300.0}
    assert "No route to host" in row["why"], "the ssh error, for the tooltip"
    clock[0] = 2000.0
    m.remote_sessions({}, sync_bg)
    assert m.view()["list"][1]["since"] == 1300.0, "since = when it stopped answering, not the last failed poll"
    fake.down.discard("z8")
    out = m.remote_sessions({}, sync_bg)
    assert all(s["reachable"] for s in out.values()) and m.view()["list"][1]["up"] is True
    # a machine that never answered yet: no sessions, up unknown — and a bad answer is a failure, not a crash
    fake2 = Fake({("z8", "snapshot"): lambda p: "garbage"})
    fake2.answers[("z8", "snapshot")] = None
    m2 = Machines(CONFIG, runner=lambda mm, v, p: (0, "not json", ""))
    assert m2.remote_sessions({}, sync_bg) == {} and m2.view()["list"][1]["up"] is False
    m3 = Machines(CONFIG, runner=lambda mm, v, p: (0, json.dumps({"ok": True, "rc": 0, "out": json.dumps(dict(SNAP, v=2)), "err": ""}), ""))
    m3.remote_sessions({}, sync_bg)
    assert m3.view()["list"][1]["up"] is False and "update" in (m3.view()["list"][1].get("why") or ""), "a snapshot of another version: 'Z8: update cfg-agent-fleet'"


# ---- typing: the right machine, the gate's words, the inner result as locally ----
def test_a_remote_fleet_client_sends_through_the_hop_with_the_users_words_as_the_order():
    fake = Fake({("z8", "send"): ran(0, "sent to lab (pid 501)", "")})
    m = Machines(CONFIG, runner=fake)
    c = RemoteFleetClient(m, "z8", "lab")
    r = c.deliver("plan my\nweek")
    assert r == {"ok": True, "why": None, "rc": 0, "detail": ""}
    assert fake.calls[-1] == ("z8", "send", {"project": "lab", "text": "plan my week", "ordered": "plan my week"}), "the line is the order; the gate on the Z8 logs it"
    fake.answers[("z8", "send")] = ran(3, "", "fleet-session: refused: pid 501 shows a dialog (ask)")
    r = c.deliver("x")
    assert r["ok"] is False and r["why"] == "dialog" and r["rc"] == 3 and "shows a dialog" in r["detail"], "fleet.refusal() reads the inner rc and stderr as locally"
    fake.answers[("z8", "send")] = ran(2, "", "fleet-session: no live session for 'lab'")
    assert c.deliver("x")["why"] == "not-running"
    fake.down.add("z8")
    r = c.deliver("x")
    assert r["ok"] is False and r["why"] == "unreachable" and r["rc"] == 255 and "Z8" in r["detail"], "ssh 255 → unreachable, never 'not running' (design §4.6)"
    fake.down.discard("z8")
    fake.answers[("z8", "start")] = ran(0, "started lab headless", "")
    assert c.start("start lab on Z8 (clicked in aos-shell)") is True
    assert fake.calls[-1] == ("z8", "start", {"project": "lab", "ordered": "start lab on Z8 (clicked in aos-shell)"})
    # the dispatcher's own refusal (ok false) is a failure with its reason, not a crash
    fake.answers[("z8", "send")] = {"ok": False, "error": "unknown argument(s): x"}
    r = c.deliver("x")
    assert r["ok"] is False and r["why"] == "other" and "unknown argument" in r["detail"]


def test_a_remote_dialog_client_answers_a_round_through_the_answer_verb_pinned_as_locally():
    fake = Fake()
    m = Machines(CONFIG, runner=fake)
    d = RemoteDialogClient(m, "z8")
    ask = SNAP["sessions"][1]["dialog"]
    ok, why = d.answer_round(502, ask, [{"picks": [1], "text": ""}])
    assert (ok, why) == (True, "")
    assert fake.calls[-1][:2] == ("z8", "answer")
    pl = fake.calls[-1][2]
    assert pl["pid"] == 502 and pl["action"] == "answer" and pl["args"][:3] == ["1", "question", "Go?"]
    # CFG-1542 S6: the keystroke answer is a last resort with a stated reason, and still carries the user's words (--ordered);
    # afos-remote.sh accepts exactly these two options (setup/tests/test-afos-remote.sh)
    opts = pl["args"][3:]
    assert "--ordered" in opts and "answered in aos-shell" in opts[opts.index("--ordered") + 1]
    assert "--last-resort" in opts and opts[opts.index("--last-resort") + 1].strip()
    fake.answers[("z8", "answer")] = ran(3, "", "remote-session: pid 502's screen asks 'Other?', not the pinned 'Go?' — nothing typed")
    ok, why = d.answer_round(502, ask, [{"picks": [2], "text": ""}])
    assert ok is False and "not the pinned" in why
    fake.answers[("z8", "answer")] = ran(0, "pid 502 shows the folder-trust dialog — 2 options, the cursor on 1:\n  1. No, exit\n  2. Yes, I trust this folder\n"
                                               "answer with: remote-session.sh 502 answer-dialog folder-trust <one number> (x)\n", "")
    scr = d.read(502)
    assert fake.calls[-1][2] == {"pid": 502, "action": "dialog", "args": []} and scr["kind"] == "approval" and scr["shown"] == "folder-trust"
    fake.down.add("z8")
    assert d.answer_round(502, ask, [{"picks": [1], "text": ""}]) == (False, "the session driver could not be run") and d.read(502) is None


def test_the_ask_slot_over_the_hop_the_beat_the_gone_and_the_answer_as_data():
    """CFG-1511: the three ask.* verbs through the one seam — the heartbeat and the pagehide beacon forwarded, the card's answer
    as the body (sid, id, answers | decline | chat) and the askslot CLI's own JSON back; a machine that does not answer gives
    "unreachable", a dispatcher that refuses "hop" — never a raise, never a key."""
    fake = Fake({("z8", "ask.answer"): ran(out=json.dumps({"ok": True}))})
    clock = [1000.0]
    m = Machines(CONFIG, runner=fake, now=lambda: clock[0])
    assert m.beat_due("z8") is True and m.beat("z8") is True and fake.calls[-1] == ("z8", "ask.beat", {})
    clock[0] += machines.BEAT_EVERY - 1
    assert m.beat_due("z8") is False and m.beat("z8") is False and len([c for c in fake.calls if c[1] == "ask.beat"]) == 1, \
        "within BEAT_EVERY s nothing goes: the Z8's hook reads its .afos as young for 150 s (AFD_AFOS_WINDOW), as a hidden page's minute beat here"
    clock[0] += 2
    assert m.beat_due("z8") is True and m.beat("z8") is True and len([c for c in fake.calls if c[1] == "ask.beat"]) == 2
    assert m.gone("z8") is True and fake.calls[-1] == ("z8", "ask.gone", {})
    assert m.beat_due("z8") is True and m.beat("z8") is True, "after a gone the next poll beats at once (a reloaded page gets its hold back within one poll)"
    assert m.beat_due("wsl") is False, "never this machine itself"
    r = m.answer_slot("z8", "s-502", "toolu_1", {"answers": [{"picks": [1], "text": ""}]})
    assert r == {"ok": True}
    assert fake.calls[-1] == ("z8", "ask.answer", {"sid": "s-502", "id": "toolu_1", "answers": [{"picks": [1], "text": ""}]}), \
        "the card's body as data: the sid, the id, the answers — no pin, no --ordered words, nothing typed"
    fake.answers[("z8", "ask.answer")] = ran(out=json.dumps({"ok": False, "why": "changed", "error": "the question changed or was answered in its console — nothing sent"}))
    r = m.answer_slot("z8", "s-502", "toolu_1", {"decline": True})
    assert r["ok"] is False and r["why"] == "changed" and fake.calls[-1][2] == {"sid": "s-502", "id": "toolu_1", "decline": True}
    fake.answers[("z8", "ask.answer")] = {"ok": False, "error": "unknown argument(s): x"}   # the dispatcher's own refusal
    r = m.answer_slot("z8", "s-502", "toolu_1", {"chat": "more"})
    assert r["ok"] is False and r["why"] == "hop" and "unknown argument" in r["error"] and fake.calls[-1][2] == {"sid": "s-502", "id": "toolu_1", "chat": "more"}
    fake.answers[("z8", "ask.answer")] = ran(2, out=json.dumps({"ok": False, "error": "sid must be a plain session id"}))   # the CLI's own refusal (exit 2)
    r = m.answer_slot("z8", "s-502", "toolu_1", {"chat": "more"})
    assert r["ok"] is False and r["why"] == "hop" and "plain session id" in r["error"]
    fake.answers[("z8", "ask.answer")] = ran(out="not json")
    r = m.answer_slot("z8", "s-502", "toolu_1", {"chat": "more"})
    assert r["ok"] is False and r["why"] == "hop"
    fake.down.add("z8")
    r = m.answer_slot("z8", "s-502", "toolu_1", {"decline": True})
    assert r["ok"] is False and r["why"] == "unreachable" and "Z8" in r["error"]
    clock[0] += machines.BEAT_EVERY + 1
    assert m.beat("z8") is False and m.gone("z8") is False, "a machine that does not answer: no beat, no gone, no error raised"
    assert machines.hop_timeout("ask.answer", {}) >= 10, "the hop outlasts the CLI's wait for the hook's take (askslot.TAKE_WAIT)"


class SlowFake(Fake):
    """A runner whose `slow` verb blocks inside the hop until `release` is set, announcing `entered` — two hops in flight at once."""
    def __init__(self, slow, **kw):
        super().__init__(**kw)
        self.slow, self.entered, self.release = slow, threading.Event(), threading.Event()

    def __call__(self, m, verb, payload):
        r = super().__call__(m, verb, payload)   # recorded on arrival, answered once released
        if verb == self.slow:
            self.entered.set()
            self.release.wait(5)
        return r


def test_a_beat_and_a_gone_to_one_machine_never_reorder_over_the_hop():
    """CFG-1511 review R2: the beacon's `ask.gone` and the next poll's `ask.beat` ran as two threads and could land in either
    order — a beat landing BEFORE the gone left the Z8 without a heartbeat for BEAT_EVERY s while a page was open. Now the hops to
    one machine are serialised, and a gone that a beat was issued after (the page is back) is dropped instead of undoing it."""
    fake = SlowFake("ask.gone")
    m = Machines(CONFIG, runner=fake)
    t = threading.Thread(target=m.gone, args=("z8",), daemon=True)
    t.start()
    assert fake.entered.wait(5), "the gone is in flight"
    b = threading.Thread(target=lambda: results.append(m.beat("z8")), daemon=True)
    results = []
    b.start()
    b.join(0.5)
    assert b.is_alive() and [c[1] for c in fake.calls] == ["ask.gone"], "the beat waits for the in-flight gone instead of overtaking it"
    fake.release.set()
    t.join(5); b.join(5)
    assert [c[1] for c in fake.calls] == ["ask.gone", "ask.beat"] and results == [True], "gone first, then the beat: the Z8 ends with its heartbeat"
    # the other order: a beat in flight, then the beacon — the gone is later, so it goes after the beat (the page did close)
    fake2 = SlowFake("ask.beat")
    m2 = Machines(CONFIG, runner=fake2)
    t = threading.Thread(target=m2.beat, args=("z8",), daemon=True)
    t.start()
    assert fake2.entered.wait(5)
    g = threading.Thread(target=lambda: results2.append(m2.gone("z8")), daemon=True)
    results2 = []
    g.start()
    g.join(0.5)
    assert g.is_alive() and [c[1] for c in fake2.calls] == ["ask.beat"]
    fake2.release.set()
    t.join(5); g.join(5)
    assert [c[1] for c in fake2.calls] == ["ask.beat", "ask.gone"] and results2 == [True]
    # a gone issued and, before either hop ran, a beat issued after it (a reloaded page polled): whichever thread gets the hop
    # first, the gone is stale and is dropped — exactly one hop, the beat, and the Z8 keeps its heartbeat
    fake3 = Fake()
    m3 = Machines(CONFIG, runner=fake3)
    with m3._hop_lock("z8"):   # nothing hops while this is held: both issues happen first
        tg = threading.Thread(target=m3.gone, args=("z8",), daemon=True)
        tg.start()
        deadline = time.time() + 5
        while m3._hop_seq.get("z8", 0) < 1 and time.time() < deadline:
            time.sleep(0.01)
        tb = threading.Thread(target=lambda: results3.append(m3.beat("z8")), daemon=True)
        results3 = []
        tb.start()
        deadline = time.time() + 5
        while m3._beat_issued.get("z8", 0) < 2 and time.time() < deadline:
            time.sleep(0.01)
        assert m3._beat_issued.get("z8") == 2 and fake3.calls == [], "both issued, nothing hopped yet"
    tg.join(5); tb.join(5)
    assert [c[1] for c in fake3.calls] == ["ask.beat"] and results3 == [True], "the stale gone never reaches the Z8"
    assert m3.beat_due("z8") is False, "the beat stands: no re-beat storm"


def test_the_fresh_question_is_read_again_before_an_answer_is_typed():
    fake = Fake({("z8", "snapshot"): snap_answer()})
    m = Machines(CONFIG, runner=fake)
    assert m.question_now("z8", "notes") == SNAP["sessions"][1]["dialog"]
    assert m.question_now("z8", "lab") is None and m.question_now("z8", "nobody") is None
    fake.down.add("z8")
    assert m.question_now("z8", "notes") is None


# ---- files: copied to the target's inbox (Q-1321-5) ----
def test_put_copies_a_file_to_the_machines_inbox_and_returns_its_path_there(tmp_path):
    f = tmp_path / "notes.txt"
    f.write_bytes(b"hello attachment\n")
    good = lambda p: {"ok": True, "path": "/home/user/.local/state/afos/inbox/2026-12-08/0a1b2c3d-" + p["name"], "size": len(base64.b64decode(p["data"]))}   # noqa: E731
    fake = Fake({("z8", "put"): good})
    m = Machines(CONFIG, runner=fake)
    path = m.put("z8", "notes.txt", str(f))
    assert path.endswith("/0a1b2c3d-notes.txt") and fake.calls[-1][1] == "put"
    assert base64.b64decode(fake.calls[-1][2]["data"]) == b"hello attachment\n" and fake.calls[-1][2]["name"] == "notes.txt"
    with pytest.raises(machines.PutError) as e:
        m.put("z8", "big.bin", str(tmp_path / "missing"))
    assert "read" in str(e.value)
    fake.answers[("z8", "put")] = {"ok": False, "error": "the file is larger than the put cap of 10 bytes"}
    with pytest.raises(machines.PutError) as e:
        m.put("z8", "notes.txt", str(f))
    assert "put cap" in str(e.value)
    fake.down.add("z8")
    with pytest.raises(machines.PutError) as e:
        m.put("z8", "notes.txt", str(f))
    assert "unreachable" in str(e.value)
    assert m.remote_files("z8", [{"name": "n.txt", "path": str(f), "size": 17, "kind": "text"}, {"name": "l", "url": "https://x", "size": None, "kind": "link"}]) is None, "unreachable: nothing copied, None"
    fake.down.discard("z8")
    fake.answers[("z8", "put")] = good
    out = m.remote_files("z8", [{"name": "n.txt", "path": str(f), "size": 17, "kind": "text"}, {"name": "l", "url": "https://x", "size": None, "kind": "link"}])
    assert out[0]["path"].endswith("-n.txt") and out[1] == {"name": "l", "url": "https://x", "size": None, "kind": "link"}, "a link needs no copy"
    with pytest.raises(machines.PutError) as e:
        m.remote_files("z8", [{"name": "d", "path": str(tmp_path), "size": None, "kind": "folder"}])
    assert "folder" in str(e.value)


def test_a_remote_sessions_workflow_wait_comes_over_the_hop():
    """CFG-1756: the other machine's snapshot says what its screen showed about a workflow wait; the entry carries it as it is."""
    w = {"kind": "workflow", "name": "sweep", "phase": 1, "phases": 2, "runtime": "5m", "label": "waiting on workflow sweep · 1/2 · 5m"}
    assert Machines._entry("z8", {"project": "p", "status": "shell", "wait": w}, True, "persona:coordinator")["wait"] == w
    assert Machines._entry("z8", {"project": "p", "status": "busy"}, True, "persona:coordinator")["wait"] is None
    assert Machines._entry("z8", {"project": "p", "status": "shell", "wait": "junk"}, True, "persona:coordinator")["wait"] is None
