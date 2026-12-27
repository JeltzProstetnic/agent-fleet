"""CFG-1705 — the AFOS chat line as MAIL, not keystrokes (the owner, Q-1705-REDESIGN; docs/research/messaging-review-2026-12-23.md).

The owner's behaviours, tested here against the server with the fake driver and fake sessions of test_dialog_round's shell
(nothing here reaches a real session):
  1. exactly-once — the PAGE mints each line's send id; the server dedupes by it against state/sends.json on disk; "send again"
     re-sends the SAME id, never a new copy (his 2026-12-23 12:11: the same line arrived four times);
  2. nothing is lost on an AFOS restart — a new App on the same state dir still knows every line;
  8. the tab says what a line waits on, from the server ("queued — busy, 2 ahead"), never "waits for the line before it" about a
     predecessor the page no longer shows (his 15:27 complaint).
S1 (this file's first part): the ledger. S3/S4 add the outbox, the hook's ack and the idle nudge below."""
import json
import os
import stat
import time

from test_dialog_round import _get, _post, shell, write_round  # noqa: F401 — the fixture: fake driver, fake sessions
from test_send_timeout import LEN_STUB, _calls_of, _done, _rows, _until


def _stub(sh, timeout=None):
    script = sh["tmp"] / "fs.sh"
    script.write_text(LEN_STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    if timeout is not None:
        sh["app"].fleet_client.timeout = timeout
    write_round(sh["trs"][14], answered=True)   # waity's question answered: these are about the ledger, not the hold
    sh["app"]._cache.pop("sessions", None)


def _sends(base, key):
    return _get(f"{base}/api/session/{key}").get("sends")


def _driver_sends(sh):
    return [c for c in _calls_of(sh) if c and c[0] == "send"]


# ---- 1. exactly-once: the page's id, deduped on disk ----
def test_the_same_send_id_twice_runs_the_driver_once_and_answers_the_same_state(shell):
    """His "send again" of a line the server already has: no second copy, whatever the first one's state. The answer carries
    `dup: true` and the line's state, so the page can settle the entry instead of adding one. (The fixture's session is busy:
    the line is mail — one outbox file, the driver never runs; S3.)"""
    base = shell["base"]
    _stub(shell)
    r1 = _post(base + "/api/session/waity/send", {"text": "only once please", "send": "pg-aaa111"})
    assert r1["ok"] is False and r1["why"] == "queued" and r1["sent"] == "only once please" and r1.get("send") == "pg-aaa111", r1
    r2 = _post(base + "/api/session/waity/send", {"text": "only once please", "send": "pg-aaa111"})
    print("second POST of the same id (still queued):", r2)
    assert r2.get("dup") is True and r2["why"] == "queued" and r2["send"] == "pg-aaa111", r2
    _hook(shell)
    r3 = _post(base + "/api/session/waity/send", {"text": "only once please", "send": "pg-aaa111"})
    print("third POST of the same id (delivered):", r3)
    assert r3.get("dup") is True and r3["ok"] is True and r3["send"] == "pg-aaa111", r3
    assert _driver_sends(shell) == [] and _done(shell) == [], "nothing typed, ever"
    assert len(_outbox(shell)) == 1 and _outbox(shell)[0].endswith(".pg-aaa111.delivered"), _outbox(shell)
    rows = [(x["result"], x["why"], x.get("send")) for x in _rows(shell)]
    assert ("dup", "queued", "pg-aaa111") in rows and ("dup", "delivered", "pg-aaa111") in rows, rows


def test_a_bad_or_missing_page_id_gets_a_server_minted_one(shell):
    """An older page (no id) or a forged one (spaces, too long): the server mints `srv-<n>` and says so in `send` — the line
    still goes once; the id rules are one place (aos/mailbox.py valid_id)."""
    base = shell["base"]
    _stub(shell)
    from aos import mailbox
    assert [mailbox.valid_id(x) for x in ("pg-1", "a" * 64, "a" * 65, "with space", "", None, 7, "ok_-Z9")] == [True, True, False, False, False, False, False, True]
    r = _post(base + "/api/session/waity/send", {"text": "no id from the page"})
    assert r["why"] == "queued" and str(r.get("send", "")).startswith("srv-"), r
    r = _post(base + "/api/session/waity/send", {"text": "forged id", "send": "x y z"})
    assert r["why"] == "queued" and str(r.get("send", "")).startswith("srv-"), r
    assert len(_outbox(shell)) == 2 and all(".srv-" in x for x in _outbox(shell)), _outbox(shell)


# ---- 2. nothing lost on a restart: the ledger is on disk ----
def test_the_ledger_is_on_disk_owner_only_and_a_new_app_on_the_same_state_dir_knows_the_line(shell):
    base, app = shell["base"], shell["app"]
    _stub(shell)
    r = _post(base + "/api/session/waity/send", {"text": "x" * 1500, "send": "pg-long"})
    assert r["why"] == "queued" and r["send"] == "pg-long", r
    p = os.path.join(app.cfg.state_dir, "sends.json")
    assert os.path.exists(p) and stat.S_IMODE(os.stat(p).st_mode) == 0o600, "the ledger is a 0600 file in the state dir"
    st = json.load(open(p, encoding="utf-8"))
    assert "pg-long" in st["sends"] and st["sends"]["pg-long"]["project"] == "waity" and st["sends"]["pg-long"]["sid"] == "waity", st
    # a NEW App on the same state dir (an AFOS restart) knows the line: still queued (its outbox file is the truth), a resend of
    # its id is no new copy, and the hook's ack reaches the new App like the old one
    import server
    app2 = server.make_server(server.Config(**{**app.cfg.__dict__, "port": 0})).RequestHandlerClass.app
    app2.transcript_for, app2.session_record = app.transcript_for, app.session_record
    listed = [s for s in app2.sends_view("waity") if s["id"] == "pg-long"]
    print("after the restart:", listed)
    assert listed and listed[0]["state"] == "queued" and listed[0]["label"] == "queued — busy", listed
    assert app2.mailbox.known("pg-long") is not None and len(_outbox(shell)) == 1
    _hook(shell)
    assert [s["state"] for s in app2.sends_view("waity")] == ["delivered"] and [s["state"] for s in _sends(base, "waity")] == ["delivered"]


# ---- 8. the tab's text comes from the server: what it waits on, counted — never a gone predecessor ----
def test_a_queued_line_says_how_many_are_ahead_and_never_names_the_line_before_it(shell):
    base = shell["base"]
    _stub(shell)
    r1 = _post(base + "/api/session/waity/send", {"text": "y" * 1500, "send": "pg-1"})
    r2 = _post(base + "/api/session/waity/send", {"text": "second", "send": "pg-2"})
    r3 = _post(base + "/api/session/waity/send", {"text": "third", "send": "pg-3"})
    assert (r1["why"], r2["why"], r3["why"]) == ("queued", "queued", "queued"), (r1, r2, r3)
    assert (r1["label"], r2["label"], r3["label"]) == ("queued — busy", "queued — busy, 1 ahead", "queued — busy, 2 ahead"), (r1, r2, r3)
    s = _sends(base, "waity")
    by = {x["id"]: x for x in s}
    print("labels:", {k: v.get("label") for k, v in by.items()})
    assert by["pg-2"]["label"] == "queued — busy, 1 ahead" and by["pg-3"]["label"] == "queued — busy, 2 ahead", s
    assert all("before it" not in (x.get("label") or "") for x in s), "no label names a predecessor"
    h = _hook(shell)
    assert h.ctx.index("send pg-1") < h.ctx.index("send pg-2") < h.ctx.index("send pg-3"), "delivered in order"
    got = _sends(base, "waity")
    assert [e["state"] for e in got] == ["delivered"] * 3 and all(e.get("label") == "delivered" for e in got), got
    assert _user_texts(_view(base, "waity"))[-3:] == ["y" * 1500, "second", "third"]


def test_every_send_row_in_the_log_names_its_id(shell):
    base = shell["base"]
    _stub(shell)
    _post(base + "/api/session/waity/send", {"text": "logged with its id", "send": "pg-log"})
    rows = [x for x in _rows(shell) if x["text"] == "logged with its id"]
    assert rows and all(x.get("send") == "pg-log" for x in rows), rows


# ---- S3: a busy session's line goes into its OUTBOX and its own hook delivers it at its next tool step (behaviours 4, 6, 7) ----
import subprocess   # noqa: E402
from pathlib import Path   # noqa: E402

HOOK = Path(__file__).resolve().parents[3] / "global" / "hooks" / "afos-lines.sh"


def _idle(sh, pid=14, status="idle"):
    """The fixture's session records: waity (pid 14) idle ("shell": idle with a background shell / Monitor / agent running)."""
    sh["app"].session_record = lambda p, _r=sh["app"].session_record: {"pid": 14, "status": status, "sessionId": "waity"} if p == pid else _r(p)
    sh["app"]._cache.pop("sessions", None)


def _busy(sh):
    """waity busy with no open question (the shell lists it busy; its round answered)."""
    write_round(sh["trs"][14], answered=True)
    sh["app"]._cache.pop("sessions", None)


def _outbox(sh, sid="waity"):
    d = sh["tmp"] / ".afd-msgs" / ".lines" / sid
    return sorted(os.listdir(d)) if d.exists() else []


def _hook(sh, sid="waity", event="PostToolUse", tool="Bash", transcript=None):
    """The REAL hook, as Claude Code runs it in the session: the payload shapes of setup/tests/test-afos-lines.sh."""
    tr = transcript if transcript is not None else str(sh["trs"][14])
    if event == "PostToolUse":
        payload = {"session_id": sid, "transcript_path": tr, "cwd": "/w", "permission_mode": "auto", "hook_event_name": "PostToolUse",
                   "tool_name": tool, "tool_input": {"command": "ls"}, "tool_response": {"stdout": "", "stderr": "", "interrupted": False},
                   "tool_use_id": "toolu_01", "duration_ms": 42}
    else:
        payload = {"session_id": sid, "transcript_path": tr, "cwd": "/w", "scratchpad_dir": "/tmp/x", "prompt_id": "p1", "permission_mode": "auto",
                   "effort": {"level": "high"}, "hook_event_name": "UserPromptSubmit", "prompt": "afos", "session_title": sid}
    env = {**os.environ, "HOME": str(sh["tmp"]), "AFD_MSG_DIR": str(sh["tmp"] / ".afd-msgs")}
    env.pop("AFD_USER_LABEL", None)   # the tag's name is the HOOK side's owner label (settings env), not the file's `from`: the template default here
    t0 = time.monotonic()
    r = subprocess.run(["bash", str(HOOK)], input=json.dumps(payload), capture_output=True, text=True, env=env, timeout=30)
    r.ms = int((time.monotonic() - t0) * 1000)
    assert r.returncode == 0, (r.returncode, r.stderr)
    out = json.loads(r.stdout) if r.stdout.strip() else {}
    r.blocked = out.get("decision") == "block"   # CFG-1765: a bare wake word at an empty outbox — the prompt erased, no turn
    r.ctx = out.get("hookSpecificOutput", {}).get("additionalContext", "")
    return r


def _view(base, key, console=False):
    return _get(f"{base}/api/session/{key}" + ("?view=console" if console else ""))


def _user_texts(view):
    return [m["text"] for m in view["messages"] if (m.get("role") or m.get("kind")) == "user"]


# ---- shared with the other suites since CFG-1705: what reached a session is what its outbox holds, and a fake session is a
# drain of that outbox with the REAL hook (nothing is typed any more, so a stub driver's `send` log says nothing) ----
def outbox_dir(home):
    return Path(home) / ".afd-msgs" / ".lines"


def outbox_texts(home, sid=None):
    """Every line AFOS put into the outboxes under `home` (queued or delivered), in the order it was sent — one session's with `sid`."""
    root, out = outbox_dir(home), []
    dirs = [root / sid] if sid else (sorted(root.iterdir()) if root.exists() else [])
    for d in dirs:
        if not d.is_dir():
            continue
        for name in sorted(os.listdir(d)):
            if name.endswith((".json", ".delivered")):
                try:
                    out.append((int(name.split(".")[0]), json.loads((d / name).read_text(encoding="utf-8"))["line"]))
                except (ValueError, KeyError, OSError):
                    pass
    return [t for _, t in sorted(out)]


def delivered_texts(home, sid):
    """The lines a session's hook acknowledged (its `.delivered` files), in seq order."""
    d = outbox_dir(home) / sid
    names = sorted(n for n in os.listdir(d) if n.endswith(".delivered")) if d.is_dir() else []
    return [json.loads((d / n).read_text(encoding="utf-8"))["line"] for n in names]


def drain(home, sid=None, transcript=""):
    """The session's own hook run once (a UserPromptSubmit payload) on every outbox under `home`, or one session's: the
    additionalContext blocks it produced."""
    root, got = outbox_dir(home), []
    for d in ([root / sid] if sid else (sorted(root.iterdir()) if root.exists() else [])):
        if not d.is_dir():
            continue
        payload = {"session_id": d.name, "transcript_path": transcript, "cwd": "/w", "permission_mode": "auto",
                   "hook_event_name": "UserPromptSubmit", "prompt": "afos", "session_title": d.name}
        env = {**os.environ, "HOME": str(home), "AFD_MSG_DIR": str(Path(home) / ".afd-msgs")}
        r = subprocess.run(["bash", str(HOOK)], input=json.dumps(payload), capture_output=True, text=True, env=env, timeout=30)
        out = json.loads(r.stdout) if r.stdout.strip() else {}
        if "hookSpecificOutput" in out:   # a block decision (CFG-1765: the word at an empty outbox) carries nothing for the model
            got.append(out["hookSpecificOutput"]["additionalContext"])
    return got


class Drainer:
    """A fake session for the Chrome suites: every `every` s the real hook drains every outbox under `home`, until stop()."""
    def __init__(self, home, every=0.15):
        import threading
        self.home, self.every, self._stop = home, every, threading.Event()
        self._t = threading.Thread(target=self._run, daemon=True)
        self._t.start()

    def _run(self):
        while not self._stop.is_set():
            try:
                drain(self.home)
            except Exception:  # noqa: BLE001 — a race on a renamed file must not end the fake session
                pass
            self._stop.wait(self.every)

    def stop(self):
        self._stop.set()
        self._t.join(5)


# a stub fleet-session.sh's `nudge` verb that plays the woken session: the real hook drains the project's outbox at once (the
# session id is the project's name in these fixtures); HOOK_PATH and the fixture's home/AFD_MSG_DIR come from the stub's env
NUDGE_CASE = """  nudge) printf '%s\\n' "$(printf '%s\\x1f' "$@")" >> "$STUB/nudges"
         if [ "$5" = --line ]; then   # CFG-1768: his whole line typed as the prompt — the console records it as his user row ($STUB/lines keeps the order)
            echo "$6" >> "$STUB/lines"
            python3 -c 'import json,sys,datetime,random; print(json.dumps({"type":"user","uuid":"typed-%06d"%random.randrange(10**6),"timestamp":datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z"),"message":{"role":"user","content":sys.argv[1]},"origin":{"kind":"human"}}))' "$6" >> "$STUB/$2.jsonl"
            echo "typed the line into pid 21 ($(printf %s "$6" | wc -c) chars, 2 writes, no clear)"; exit 0
         fi
         python3 -c 'import json,sys; print(json.dumps({"session_id":sys.argv[1],"transcript_path":sys.argv[2],"cwd":"/w","permission_mode":"auto","hook_event_name":"UserPromptSubmit","prompt":"afos"}))' "$2" "$STUB/$2.jsonl" \\
           | HOME="$STUB" AFD_MSG_DIR="$STUB/.afd-msgs" bash "$HOOK_PATH" > "$STUB/hook.out" 2>&1
         echo "woke pid 21 with 'afos' (2 writes, no clear)" ;;
"""


def typed_lines(home):
    """CFG-1768: the lines the stub driver (NUDGE_CASE) typed as prompts, in order ($STUB/lines)."""
    p = Path(home) / "lines"
    return p.read_text(encoding="utf-8").splitlines() if p.exists() else []


def arrived_texts(home, sid):
    """CFG-1768: every line that reached the fake session, by either channel — typed as its prompt (the stub's $STUB/lines) or
    delivered by its hook (`.delivered`) — each channel in its own order: (typed, delivered). A line parked at a held question is
    typed by the poll or drained by the hook once the question is answered, whichever is first; both are the line going in."""
    return typed_lines(home), delivered_texts(home, sid)


def test_a_line_to_a_busy_session_goes_into_its_outbox_and_its_own_hook_delivers_it_at_the_next_tool_step(shell):
    """Behaviour 4/7: no keystroke, no transcript guessing. The POST writes the outbox (0700/0600) and answers at once — `queued —
    busy` — the driver is never run; the REAL hook (a PostToolUse payload for that session) drains it, and the next view shows the
    line delivered AND as his user message, from the same record. The log has queued → delivered with ack_ms, never `unknown`."""
    base, app = shell["base"], shell["app"]
    _stub(shell)
    t0 = time.monotonic()
    r = _post(base + "/api/session/waity/send", {"text": "please run the suite", "send": "pg-busy"})
    t_post = time.monotonic() - t0
    print(f"POST answered in {t_post * 1000:.0f} ms: {r}")
    assert r["ok"] is False and r["why"] == "queued" and r["send"] == "pg-busy" and r["label"] == "queued — busy" and r["sent"] == "please run the suite", r
    assert "hold" not in r and "error" not in r, r
    assert _driver_sends(shell) == [], "the driver was never run for the line"
    d = shell["tmp"] / ".afd-msgs" / ".lines" / "waity"
    assert stat.S_IMODE(os.stat(d).st_mode) == 0o700 and len(_outbox(shell)) == 1 and _outbox(shell)[0].endswith(".pg-busy.json"), _outbox(shell)
    assert stat.S_IMODE(os.stat(d / _outbox(shell)[0]).st_mode) == 0o600
    body = json.loads((d / _outbox(shell)[0]).read_text())
    assert body["line"] == "please run the suite" and body["id"] == "pg-busy" and body["project"] == "waity" and body["from"] == "the user", body
    v = _view(base, "waity")
    assert [(s["id"], s["state"], s["label"]) for s in v["sends"]] == [("pg-busy", "queued", "queued — busy")], v["sends"]
    assert "please run the suite" not in _user_texts(v), "not his message yet: not delivered"
    # the session's next tool step: its own hook drains the outbox
    h = _hook(shell)
    t_ack = time.monotonic() - t0
    assert "=== AFOS from the user (send pg-busy) ===\nplease run the suite\n" in h.ctx, h.ctx
    assert _outbox(shell) == [_outbox(shell)[0]] and _outbox(shell)[0].endswith(".pg-busy.delivered"), _outbox(shell)
    v = _view(base, "waity")
    assert [(s["id"], s["state"], s["label"]) for s in v["sends"]] == [("pg-busy", "delivered", "delivered")], v["sends"]
    me = [m for m in v["messages"] if m.get("id") == "afos:pg-busy"]
    assert me and me[0]["role"] == "user" and me[0]["text"] == "please run the suite" and me[0]["afos"] is True and me[0]["ts"].endswith("Z"), me
    assert _user_texts(v)[-1] == "please run the suite", _user_texts(v)
    rows = [(x["result"], x["why"], x.get("send"), x.get("late")) for x in _rows(shell) if x.get("send") == "pg-busy"]
    assert rows[0] == ("queued", "busy", "pg-busy", None) and rows[-1] == ("delivered", None, "pg-busy", True), rows
    assert not any(x["result"] == "unknown" for x in _rows(shell)), "no `unknown` row: nothing was typed, nothing timed out"
    ack = [x for x in _rows(shell) if x["result"] == "delivered" and x.get("send") == "pg-busy"][0]
    assert isinstance(ack.get("ack_ms"), int) and 0 <= ack["ack_ms"] < 60000, ack
    print(f"send→ack (server write → hook rename): {ack['ack_ms']} ms; POST→ack as measured by the test: {t_ack * 1000:.0f} ms (hook run {h.ms} ms)")
    # once delivered, a repeat of the id is a dup — one file, one message
    r2 = _post(base + "/api/session/waity/send", {"text": "please run the suite", "send": "pg-busy"})
    assert r2.get("dup") is True and r2["ok"] is True, r2
    assert len(_outbox(shell)) == 1


def test_two_lines_queue_in_order_the_second_counts_what_is_ahead_and_the_hook_drains_both_in_order(shell):
    base = shell["base"]
    _stub(shell)
    r1 = _post(base + "/api/session/waity/send", {"text": "first", "send": "pg-1"})
    r2 = _post(base + "/api/session/waity/send", {"text": "second", "send": "pg-2"})
    assert (r1["label"], r2["label"]) == ("queued — busy", "queued — busy, 1 ahead"), (r1, r2)
    assert [x.split(".")[1] for x in _outbox(shell)] == ["pg-1", "pg-2"] and _outbox(shell)[0] < _outbox(shell)[1]
    h = _hook(shell, event="UserPromptSubmit")
    assert h.ctx.index("(send pg-1)") < h.ctx.index("(send pg-2)"), h.ctx
    v = _view(base, "waity")
    assert [(s["id"], s["state"]) for s in v["sends"]] == [("pg-1", "delivered"), ("pg-2", "delivered")], v["sends"]
    assert _user_texts(v)[-2:] == ["first", "second"], _user_texts(v)
    assert len(_outbox(shell)) == 2 and all(x.endswith(".delivered") for x in _outbox(shell))


def test_the_same_id_twice_writes_one_outbox_file(shell):
    base = shell["base"]
    _stub(shell)
    _post(base + "/api/session/waity/send", {"text": "once", "send": "pg-once"})
    r = _post(base + "/api/session/waity/send", {"text": "once", "send": "pg-once"})
    assert r["dup"] is True and r["why"] == "queued" and r["label"] == "queued — busy", r
    assert len(_outbox(shell)) == 1


def test_a_restart_loses_nothing_the_queued_line_stays_in_the_outbox_and_the_new_app_sees_its_ack(shell):
    """Behaviour 2: the line lives in the outbox file, not in a server's memory — a new App on the same state dir lists it queued,
    the hook (unaware of any restart) drains it, and the new App shows it delivered and as his message."""
    import server
    base, app = shell["base"], shell["app"]
    _stub(shell)
    _post(base + "/api/session/waity/send", {"text": "survive the restart", "send": "pg-rs"})
    app2 = server.make_server(server.Config(**{**app.cfg.__dict__, "port": 0})).RequestHandlerClass.app
    app2.transcript_for, app2.session_record = app.transcript_for, app.session_record
    assert [(s["id"], s["state"]) for s in app2.sends_view("waity")] == [("pg-rs", "queued")], "still queued, not refused as lost: the file is there"
    assert _outbox(shell)[0].endswith(".pg-rs.json")
    _hook(shell)
    v = app2.session_view("waity")
    assert [(s["id"], s["state"]) for s in v["sends"]] == [("pg-rs", "delivered")], v["sends"]
    assert "survive the restart" in _user_texts(v)
    r = _post(base + "/api/session/waity/send", {"text": "survive the restart", "send": "pg-rs"})   # the old App too: the same files
    assert r.get("dup") is True and r["ok"] is True, r


def test_a_line_to_a_session_at_a_question_waits_in_the_outbox_says_why_and_goes_in_right_after_the_answer(shell):
    """Behaviour 3 (the owner, Q-1705-QUESTION: "Hold it"): the line is written to the outbox but the hook does not drain it
    while the question is up — Claude Code's own picker (the transcript), or the hook's held slot (`.ask/<sid>.json`) — and the
    tab says 'waiting — at a question since HH:MM (where)'. The AskUserQuestion's own PostToolUse right after the answer drains it.
    It can never close or answer the question: nothing is typed, the answer path (the slot) is untouched."""
    base = shell["base"]
    _stub(shell)
    write_round(shell["trs"][14])   # waity waits at its round (Claude Code's own picker: no slot)
    shell["app"]._cache.pop("sessions", None)
    r = _post(base + "/api/session/waity/send", {"text": "do this next", "send": "pg-q"})
    print("to a waiting session:", r)
    assert r["ok"] is False and r["why"] == "queued" and r["hold"] == "question" and r["send"] == "pg-q", r
    assert r["label"].startswith("waiting — at a question") and r["label"].endswith("(its console)"), r["label"]
    assert "error" not in r and "waiting" not in r, "waits, never refused — no 'send again'"
    assert _driver_sends(shell) == [] and _outbox(shell)[0].endswith(".pg-q.json")
    h = _hook(shell, tool="Bash")   # a parallel tool's step while the picker is up
    assert h.ctx == "" and _outbox(shell)[0].endswith(".pg-q.json"), "the hook leaves the line in the outbox while the question is open"
    # the hook holds it for AFOS: the label says so, with the time it was asked
    from test_dialog_round import hold_slot
    d = hold_slot(shell["tmp"], "waity", {"id": "toolu_round4", "questions": []}, pid=os.getpid())
    (d / "waity.json").write_text(json.dumps({"pid": os.getpid(), "sid": "waity", "project": "waity", "cwd": "/w", "tool_use_id": "toolu_round4",
                                               "mode": "afk", "q": "7", "at": 1766491445, "tool_input": {"questions": []}}) + "\n")
    shell["app"]._cache.pop("sessions", None)
    v = _view(base, "waity")
    hhmm = time.strftime("%H:%M", time.localtime(1766491445))
    assert v["sends"][0]["label"] == f"waiting — at a question since {hhmm} (AFK relay)", v["sends"]   # the channel's name stays out of AFOS (test_confidential_switch)
    h = _hook(shell, tool="Bash")
    assert h.ctx == "", "held for the user: nothing drained"
    # he answers (the slot goes, the round has its result): the question's own PostToolUse drains the line
    os.remove(d / "waity.json")
    write_round(shell["trs"][14], answered=True)
    shell["app"]._cache.pop("sessions", None)
    t0 = time.monotonic()
    h = _hook(shell, tool="AskUserQuestion")
    assert "(send pg-q) ===\ndo this next\n" in h.ctx, h.ctx
    v = _view(base, "waity")
    assert [(s["id"], s["state"]) for s in v["sends"]] == [("pg-q", "delivered")] and "do this next" in _user_texts(v), v["sends"]
    print(f"answer → line in: {(time.monotonic() - t0) * 1000:.0f} ms (the hook run itself)")
    assert not (shell["tmp"] / ".afd-msgs" / ".ask" / "waity.answer").exists(), "the answer path was never touched"
    assert not any(c[0] in ("send", "14") for c in _calls_of(shell)), "nothing typed, nothing answered by the line"


def test_the_console_view_carries_the_delivered_line_as_his_row_from_the_same_record(shell):
    base = shell["base"]
    _stub(shell)
    _post(base + "/api/session/waity/send", {"text": "console too", "send": "pg-con"})
    _hook(shell)
    v = _view(base, "waity", console=True)
    me = [m for m in v["messages"] if m.get("id") == "afos:pg-con"]
    assert me and me[0]["kind"] == "user" and me[0]["text"] == "console too" and me[0]["afos"] is True, me
    assert [(s["id"], s["state"]) for s in v["sends"]] == [("pg-con", "delivered")], "the queue and the console agree: one record"


def test_a_session_without_a_transcript_yet_still_shows_its_delivered_lines(shell):
    """A brand-new session writes its transcript only with its first processed prompt (~100 s on this fleet, CFG-1043): its
    record names the session id before the file exists, so its lines are mail all the same — and once delivered they are his
    rows in the view, with no transcript to merge them into."""
    base, app = shell["base"], shell["app"]
    _stub(shell)
    app.session_record = lambda p, _r=app.session_record: {"pid": 14, "status": "busy", "sessionId": "fresh"} if p == 14 else _r(p)
    app.transcript_for = lambda p, _t=app.transcript_for: None if p == 14 else _t(p)
    app._cache.pop("sessions", None)
    r = _post(base + "/api/session/waity/send", {"text": "first words", "send": "pg-fresh"})
    assert r["why"] == "queued" and _outbox(shell, "fresh")[0].endswith(".pg-fresh.json"), r
    assert _view(base, "waity")["messages"] == [], "nothing yet: no transcript, nothing delivered"
    _hook(shell, sid="fresh", transcript="")
    v = _view(base, "waity")
    assert [(m["role"], m["text"], m.get("afos")) for m in v["messages"]] == [("user", "first words", True)], v["messages"]
    assert [(s["id"], s["state"]) for s in v["sends"]] == [("pg-fresh", "delivered")]
    v = _view(base, "waity", console=True)
    assert [(m["kind"], m["text"]) for m in v["messages"]] == [("user", "first words")], v["messages"]


def test_the_coordinator_tab_goes_the_same_way(shell):
    base = shell["base"]
    _stub(shell)
    shell["trs"][11] = shell["tmp"] / "coord.jsonl"
    write_round(shell["trs"][11], answered=True)
    shell["app"]._cache.pop("sessions", None)
    r = _post(base + "/api/chat", {"text": "to the coordinator, as mail", "send": "pg-co"})
    assert r["ok"] is False and r["why"] == "queued" and r["send"] == "pg-co" and r["label"] == "queued — busy" and "pending" not in r, r
    assert _outbox(shell, "coord")[0].endswith(".pg-co.json") and _driver_sends(shell) == []
    h = _hook(shell, sid="coord", transcript=str(shell["trs"][11]))
    assert "(send pg-co) ===\nto the coordinator, as mail\n" in h.ctx
    v = _view(base, "cfg-agent-fleet")
    assert [(s["id"], s["state"]) for s in v["sends"]] == [("pg-co", "delivered")] and "to the coordinator, as mail" in _user_texts(v)


# ---- S4 → CFG-1768: a FREE session gets his WHOLE line typed as its prompt (the user 2026-12-25 16:3x: "afos commands must be on
# same level as direct console commands"); the outbox and the hook stay for a session mid-turn. The stub's `nudge --line` plays
# Claude Code: the typed prompt lands in the session's transcript as his user row (the driver typed it, the console shows it).
NUDGE_STUB = """#!/usr/bin/env bash
printf '%s\\n' "$(printf '%s\\x1f' "$@")" >> "$STUB/calls.log"
case "$1" in
  list) cat "$STUB/list.txt" ;;
  read) echo "a reply" ;;
  nudge) echo "$(date +%s.%N) $2 $4" >> "$STUB/nudges"
         if [ -f "$STUB/nudge.rc" ]; then echo "remote-session: $(cat "$STUB/nudge.why")" >&2; exit "$(cat "$STUB/nudge.rc")"; fi
         if [ "$5" = --line ]; then   # CFG-1768: the whole line as the prompt — Claude Code records it as his user row
            echo "$6" >> "$STUB/typed"
            python3 -c 'import json,sys,datetime,random; print(json.dumps({"type":"user","uuid":"typed-%06d"%random.randrange(10**6),"timestamp":datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z"),"message":{"role":"user","content":sys.argv[1]},"origin":{"kind":"human"}}))' "$6" >> "$STUB/waity.jsonl"
            echo "typed the line into pid 14 ($(printf %s "$6" | wc -c) chars, 2 writes, no clear)"; exit 0
         fi
         if [ -f "$STUB/nudge.hook" ]; then   # the woken session's UserPromptSubmit: the REAL hook drains the outbox (the wake-word path)
            python3 -c 'import json,sys; print(json.dumps({"session_id":"waity","transcript_path":sys.argv[1],"cwd":"/w","permission_mode":"auto","hook_event_name":"UserPromptSubmit","prompt":"afos","session_title":"waity"}))' "$STUB/waity.jsonl" \\
              | HOME="$STUB" AFD_MSG_DIR="$STUB/.afd-msgs" bash "$(cat "$STUB/nudge.hook")" > "$STUB/hook.out" 2>&1
         fi
         echo "woke pid 14 with 'afos' (2 writes, no clear)" ;;
  send) echo "$3" >> "$STUB/done"; echo "typed" ;;
  *) exit 2 ;;
esac
"""
NOT_TYPED_BOX = "not typed: pid 14's input box is not empty — the line waits in AFOS until the box is clear"


def _nudge_stub(sh, hook=True, rc=None, why=None):
    script = sh["tmp"] / "fs.sh"
    script.write_text(NUDGE_STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    for f in ("nudge.hook", "nudge.rc", "nudge.why", "nudges", "typed"):
        (sh["tmp"] / f).unlink(missing_ok=True)
    if hook:
        (sh["tmp"] / "nudge.hook").write_text(str(HOOK))
    if rc is not None:
        (sh["tmp"] / "nudge.rc").write_text(str(rc))
        (sh["tmp"] / "nudge.why").write_text(why or "not woken")
    _busy(sh)


def _nudges(sh):
    p = sh["tmp"] / "nudges"
    return [l.split(" ", 2) for l in p.read_text().splitlines()] if p.exists() else []


def _typed(sh):
    """The lines the stub driver typed as prompts (`nudge … --line <text>`), in order."""
    p = sh["tmp"] / "typed"
    return p.read_text().splitlines() if p.exists() else []


def _line_calls(sh):
    """Every `nudge` call of the stub driver as its argv: [project, ordered words, the line or None]."""
    out = []
    for c in _calls_of(sh):
        if c and c[0] == "nudge":
            out.append((c[1], c[3] if len(c) > 3 else None, c[5] if len(c) > 5 and c[4] == "--line" else None))
    return out


def test_a_line_to_a_free_session_is_typed_whole_as_its_prompt_and_nothing_goes_into_its_outbox(shell):
    """CFG-1768 (the user 2026-12-25: "more refusals in a project despite my explicit orders. afos commands must be on same
    level as direct console commands"): an idle session gets his WHOLE line typed as the prompt — the driver's argv carries the
    text (`--line`), his line is the gate's order, no wake word, no outbox file, no hook text. The POST answers delivered when
    the driver has typed it; the view shows the line as his user row from the transcript, the log one `delivered` row marked typed."""
    base = shell["base"]
    _nudge_stub(shell)
    _idle(shell)
    t0 = time.monotonic()
    r = _post(base + "/api/session/waity/send", {"text": "wake up and run the suite", "send": "pg-idle"})
    ms = (time.monotonic() - t0) * 1000
    print(f"idle session: POST → {r} in {ms:.0f} ms")
    assert r["ok"] is True and r["send"] == "pg-idle" and r["sent"] == "wake up and run the suite" and r["label"] == "delivered", r
    assert _line_calls(shell) == [("waity", "wake up and run the suite", "wake up and run the suite")], _calls_of(shell)
    assert _typed(shell) == ["wake up and run the suite"], "the driver typed his whole line"
    assert _done(shell) == [] and not any(c[0] == "send" for c in _calls_of(shell)), "the send verb (the clear-and-confirm ritual) is not used"
    assert _outbox(shell) == [], f"no outbox file for a typed line — nothing for the hook to inject as hook text: {_outbox(shell)}"
    v = _view(base, "waity")
    assert [(s["id"], s["state"]) for s in v["sends"]] == [("pg-idle", "delivered")] and "wake up and run the suite" in _user_texts(v)
    rows = [(x["result"], x["why"], x.get("typed")) for x in _rows(shell) if x.get("send") == "pg-idle"]
    assert rows == [("delivered", None, True)], rows


def test_a_line_that_cannot_be_typed_now_waits_in_the_outbox_says_why_and_is_typed_at_the_next_poll(shell):
    """The driver refuses at once (his draft in the box, a dialog that just came up): the line goes into the outbox (the hook
    would deliver it at the next step if a turn begins) and the label says why it is not typed yet; after NUDGE_GAP the poll
    takes the file back out and types the line — delivered with no `.delivered` file (the transcript carries his row)."""
    base = shell["base"]
    _nudge_stub(shell, rc=3, why=NOT_TYPED_BOX)
    _idle(shell)
    t0 = time.monotonic()
    r = _post(base + "/api/session/waity/send", {"text": "later then", "send": "pg-box"})
    ms = (time.monotonic() - t0) * 1000
    print(f"refused typing: POST → {r['label']} in {ms:.0f} ms")
    assert r["ok"] is False and r["why"] == "queued" and ms < 5000, (r, ms)
    assert r["label"] == "queued — idle, could not type it: pid 14's input box is not empty — the line waits in AFOS until the box is clear", r["label"]
    assert _outbox(shell) == [_outbox(shell)[0]] and _outbox(shell)[0].endswith(".pg-box.json") and len(_nudges(shell)) == 1
    rows = [(x["result"], x["why"]) for x in _rows(shell) if x.get("send") == "pg-box"]
    assert rows == [("type-refused", "pid 14's input box is not empty — the line waits in AFOS until the box is clear"), ("queued", "idle")], rows
    v = _view(base, "waity")   # within NUDGE_GAP: no second attempt yet
    assert len(_nudges(shell)) == 1 and v["sends"][0]["label"].startswith("queued — idle, could not type it"), (v["sends"], _nudges(shell))
    (shell["tmp"] / "nudge.rc").unlink()   # the box is clear now and NUDGE_GAP is over: the next poll types it
    shell["app"].NUDGE_GAP = 0
    v = _view(base, "waity")
    assert _typed(shell) == ["later then"] and len(_nudges(shell)) == 2, (_typed(shell), _nudges(shell))
    assert _outbox(shell) == [], f"the file was taken back out before the typing — never left for the hook: {_outbox(shell)}"
    assert [(s["id"], s["state"]) for s in v["sends"]] == [("pg-box", "delivered")] and "later then" in _user_texts(v), v["sends"]
    rows = [(x["result"], x["why"]) for x in _rows(shell) if x.get("send") == "pg-box"]
    assert rows[-1] == ("delivered", None) and len(rows) == 3, rows


def test_a_busy_session_is_never_typed_into_and_one_that_turns_idle_gets_its_queued_line_typed(shell):
    base = shell["base"]
    _nudge_stub(shell)
    r = _post(base + "/api/session/waity/send", {"text": "while busy", "send": "pg-b2"})
    assert r["why"] == "queued" and r["label"] == "queued — busy" and _nudges(shell) == [], r
    _view(base, "waity")
    assert _nudges(shell) == [], "busy: its next tool step delivers — nothing typed into a running turn"
    _idle(shell)   # the turn ended without another tool step: the record says idle now
    v = _view(base, "waity")
    assert _typed(shell) == ["while busy"], "the poll types the queued line into the now-idle session"
    assert _outbox(shell) == [] and [(s["id"], s["state"]) for s in v["sends"]] == [("pg-b2", "delivered")], (v["sends"], _outbox(shell))
    rows = [(x["result"], x["why"]) for x in _rows(shell) if x.get("send") == "pg-b2"]
    assert rows == [("queued", "busy"), ("delivered", None)], rows


def test_a_session_with_only_a_background_shell_is_free_and_typed_into_like_an_idle_one(shell):
    """CFG-1736 (the owner 03:02: "shouldnt a background job leave the sesison idle so that it can do other things in parallel
    and accept mesages?"): status "shell" = the turn is over, a background shell / Monitor / agent runs, and Claude Code takes a
    typed line — his line is typed at once, as into an idle session."""
    base = shell["base"]
    _nudge_stub(shell)
    _idle(shell, status="shell")
    r = _post(base + "/api/session/waity/send", {"text": "while the gate runs", "send": "pg-shell"})
    assert r["ok"] is True and r["label"] == "delivered" and _typed(shell) == ["while the gate runs"], (r, _typed(shell))
    rows = [(x["result"], x["why"]) for x in _rows(shell) if x.get("send") == "pg-shell"]
    assert rows == [("delivered", None)], rows


def test_a_busy_sessions_line_whose_turn_ends_with_a_background_shell_is_typed_on_the_next_poll(shell):
    base = shell["base"]
    _nudge_stub(shell, hook=False)
    r = _post(base + "/api/session/waity/send", {"text": "after the turn", "send": "pg-b3"})
    assert r["label"] == "queued — busy" and _nudges(shell) == [], r
    _idle(shell, status="shell")   # the turn ended, a background shell still runs
    v = _view(base, "waity")
    assert _typed(shell) == ["after the turn"], "the poll types it: a background shell leaves the session free"
    assert v["sends"][0]["state"] == "delivered" and v["sends"][0]["label"] == "delivered", v["sends"]


def test_a_refused_typing_is_tried_again_every_nudge_gap_without_a_cap_and_the_line_never_becomes_hook_text(shell):
    """A draft in his box may sit there for minutes: the line is tried again every NUDGE_GAP for as long as the session is free,
    never given up, and it stays a file only between attempts — the hook takes it only if a turn begins meanwhile."""
    base, app = shell["base"], shell["app"]
    _nudge_stub(shell, rc=3, why=NOT_TYPED_BOX)
    _idle(shell)
    app.NUDGE_GAP = 0
    r = _post(base + "/api/session/waity/send", {"text": "hello?", "send": "pg-draft"})
    assert r["why"] == "queued" and r["label"].startswith("queued — idle, could not type it"), r
    for _ in range(5):
        v = _view(base, "waity")
    assert len(_nudges(shell)) == 6 and _typed(shell) == [], _nudges(shell)
    assert v["sends"][0]["label"].startswith("queued — idle, could not type it: pid 14's input box is not empty"), v["sends"]
    assert _outbox(shell)[0].endswith(".pg-draft.json"), "the line waits as a file between attempts"


def test_one_driver_per_project_at_a_time_and_a_held_permission_prompt_is_named(shell):
    """Two polls on two threads must not type into the same session twice at once (`_waking`): the second line waits in the outbox
    and is typed by the next poll; a session at a tool permission its hook holds (the perm slot, CFG-1542 S4) waits like one at a
    question, and the tab says so."""
    base, app = shell["base"], shell["app"]
    _nudge_stub(shell, hook=False)
    _idle(shell)
    app._waking.add("waity")   # a typing in flight on another thread
    r = _post(base + "/api/session/waity/send", {"text": "patience", "send": "pg-race"})
    assert r["why"] == "queued" and _nudges(shell) == [] and r["label"] == "queued — idle, waits for the line being typed", r
    app._waking.discard("waity")
    app.NUDGE_GAP = 0
    v = _view(base, "waity")
    assert _typed(shell) == ["patience"] and v["sends"][0]["state"] == "delivered", (_typed(shell), v["sends"])
    # a permission prompt held for him: the line waits, and the label names the prompt
    _busy(shell)
    d = shell["tmp"] / ".afd-msgs" / ".ask"
    (d / "waity.perm.json").write_text(json.dumps({"pid": os.getpid(), "sid": "waity", "project": "waity", "tool_name": "Bash", "mode": "afos",
                                                   "at": 1798027445, "tool_input": {"command": "rm x"}}) + "\n")
    app._cache.pop("sessions", None)
    r = _post(base + "/api/session/waity/send", {"text": "after the prompt", "send": "pg-perm"})
    hhmm = time.strftime("%H:%M", time.localtime(1798027445))
    assert r["hold"] == "question" and r["label"] == f"waiting — at a permission prompt since {hhmm} (AFOS)", r
    h = _hook(shell, tool="Bash")
    assert h.ctx == "" and _outbox(shell)[-1].endswith(".pg-perm.json"), "the hook holds it while the permission is held"
    (d / "waity.perm.json").unlink()
    h = _hook(shell, tool="Bash")
    assert "(send pg-perm) ===" in h.ctx


def test_no_live_session_is_refused_not_running_and_release_has_nothing_to_release(shell):
    base = shell["base"]
    _nudge_stub(shell)
    (shell["tmp"] / "list.txt").write_text("cfg-agent-fleet: busy, pid 11, context 40 %\n")
    shell["app"]._cache.pop("sessions", None)
    r = _post(base + "/api/session/waity/send", {"text": "anyone?", "send": "pg-none"})
    assert r["ok"] is False and r["why"] == "not-running" and r["send"] == "pg-none" and "running" in r["error"], r
    assert _outbox(shell) == [] and _nudges(shell) == [] and _done(shell) == []
    rows = [(x["result"], x["why"]) for x in _rows(shell) if x.get("send") == "pg-none"]
    assert rows == [("refused", "not-running")], rows
    assert _post(base + "/api/session/waity/release", {"send": "pg-none"})["ok"] is False
    (shell["tmp"] / "list.txt").write_text("waity: busy, pid 14, context 30 %\n")   # the Coordinator tab: the chat's own wording
    shell["app"]._cache.pop("sessions", None)
    r = _post(base + "/api/chat", {"text": "coordinator?", "send": "pg-co3"})
    assert "pending" not in r and "not running" in r["reply"] and r["send"] == "pg-co3", r


# ---- console parity for COMMANDS: a slash command, or a quick command the session's hooks read off the prompt, is TYPED as before
# (the gate, the dialog guard, the /logout refusal of remote-session.sh); mail would make it text the model reads and a hook would
# never see (cls/end arm shutdown-follow, afk/care/loop/dnd switch modes in afk-deactivate.sh). Every other line is mail. ----
SLOW_STUB = """#!/usr/bin/env bash
printf '%s\\n' "$(printf '%s\\x1f' "$@")" >> "$STUB/calls.log"
case "$1" in
  list) cat "$STUB/list.txt" ;;
  read) echo "a reply" ;;
  send) sleep "$(cat "$STUB/sleep" 2>/dev/null || echo 0)"
        echo "$3" >> "$STUB/done"
        if [ -f "$STUB/send.rc" ]; then echo "remote-session: $(cat "$STUB/send.why")" >&2; exit "$(cat "$STUB/send.rc")"; fi
        echo "sent to $2" ;;
  *) exit 2 ;;
esac
"""


def _slow_stub(sh, seconds=0, timeout=None):
    script = sh["tmp"] / "fs.sh"
    script.write_text(SLOW_STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    (sh["tmp"] / "sleep").write_text(str(seconds))
    if timeout is not None:
        sh["app"].fleet_client.timeout = timeout
    _busy(sh)


def test_a_slash_command_is_typed_through_the_driver_never_mailed(shell):
    base = shell["base"]
    _slow_stub(shell)
    r = _post(base + "/api/session/waity/send", {"text": "/model opus", "send": "pg-cmd"})
    assert r["ok"] is True and r["send"] == "pg-cmd" and r["sent"] == "/model opus" and r["label"] == "delivered", r
    assert _driver_sends(shell) == [["send", "waity", "/model opus", "--ordered", "/model opus"]], _driver_sends(shell)
    assert _outbox(shell) == [], "a command never enters the outbox"
    assert [(s["id"], s["state"], s["label"]) for s in _sends(base, "waity")] == [("pg-cmd", "delivered", "delivered")]
    rows = [(x["result"], x["why"], x.get("typed")) for x in _rows(shell) if x.get("send") == "pg-cmd"]
    assert rows == [("delivered", None, True)], rows
    r2 = _post(base + "/api/session/waity/send", {"text": "/model opus", "send": "pg-cmd"})
    assert r2.get("dup") is True and r2["ok"] is True and len(_driver_sends(shell)) == 1, "the same id typed once"
    r = _post(base + "/api/chat", {"text": "/compact", "send": "pg-cmd2"})   # the Coordinator tab the same way
    shell["trs"][11] = shell["tmp"] / "coord.jsonl"
    assert r.get("pending") is True and r["send"] == "pg-cmd2" and _driver_sends(shell)[-1][:3] == ["send", "cfg-agent-fleet", "/compact"], r


def test_the_quick_commands_the_hooks_read_are_typed_too_and_every_other_word_is_mail(shell):
    base = shell["base"]
    _slow_stub(shell)
    typed = ["cls", "end", "afk off", "AFK", "care fleet-care 80", "loop 3", "dnd", "dnd off"]
    for i, t in enumerate(typed):
        r = _post(base + "/api/session/waity/send", {"text": t, "send": f"pg-t{i}"})
        assert r["ok"] is True, (t, r)
    assert [c[2] for c in _driver_sends(shell)] == typed, _driver_sends(shell)
    assert _outbox(shell) == []
    mail = ["lsd", "sub check the logs", "lrn", "close the loop on this", "endorse it", "clsx", "careful now", "do not dnd me", "ends well"]
    for i, t in enumerate(mail):
        r = _post(base + "/api/session/waity/send", {"text": t, "send": f"pg-m{i}"})
        assert r["why"] == "queued", (t, r)
    assert outbox_texts(shell["tmp"], "waity") == mail and len(_driver_sends(shell)) == len(typed)


def test_a_slow_command_is_unknown_then_settled_by_the_drivers_late_verdict(shell):
    base = shell["base"]
    _slow_stub(shell, seconds=1.5, timeout=0.6)
    r = _post(base + "/api/session/waity/send", {"text": "/clear", "send": "pg-slow"})
    assert r["ok"] is False and r["why"] == "timeout" and r["send"] == "pg-slow" and r["label"] == "typing the command into its console", r
    assert [(s["id"], s["state"], s["label"]) for s in _sends(base, "waity")] == [("pg-slow", "typing", "typing the command into its console")]
    r2 = _post(base + "/api/session/waity/send", {"text": "/clear", "send": "pg-slow"})
    assert r2.get("dup") is True and r2["why"] == "timeout", r2
    got = _until(lambda: (x := _sends(base, "waity")) and x[0]["state"] == "delivered" and x, 10)
    assert got and got[0]["label"] == "delivered", got
    rows = [(x["result"], x["why"], x.get("late")) for x in _rows(shell) if x.get("send") == "pg-slow"]
    assert rows[0] == ("unknown", "timeout", None) and rows[-1] == ("delivered", None, True), rows


def test_a_command_at_a_question_is_refused_by_the_dialog_guard_and_never_typed_into_it(shell):
    base = shell["base"]
    _slow_stub(shell)
    (shell["tmp"] / "send.rc").write_text("3")
    (shell["tmp"] / "send.why").write_text("refused: pid 14 shows a dialog (an unanswered AskUserQuestion in its transcript), whose selector acts on single keys — nothing typed")
    r = _post(base + "/api/session/waity/send", {"text": "/clear", "send": "pg-dlg"})
    assert r["ok"] is False and r["why"] == "dialog" and r["send"] == "pg-dlg" and "shows a dialog" in r["error"], r
    assert _outbox(shell) == [] and [(s["id"], s["state"], s["why"]) for s in _sends(base, "waity")] == [("pg-dlg", "refused", "dialog")]
    r = _post(base + "/api/session/waity/send", {"text": "/clear", "send": "pg-dlg"})   # send again: the SAME id, typed again
    assert r["why"] == "dialog" and len(_driver_sends(shell)) == 2


def test_a_command_to_a_session_whose_hook_holds_the_question_is_refused_here_and_never_typed(shell):
    """CFG-1746 (2026-12-24 19:41): a line typed into a session while its hook holds the question for AFOS reaches the
    session's prompt hook as a console line and CLOSES the question (CFG-1406's console rule). The user's invariant: a line
    while a question is held waits and never closes it. A command (typed, never mail — CFG-1705) is refused HERE, where the
    send happens, before the driver runs: why `dialog` (the page's "answer it, then send again"); once the question is answered
    the same id is typed. The driver's own gate refuses too (remote-session-submit-lib.sh), but nothing should even try."""
    base = shell["base"]
    _slow_stub(shell)
    from test_dialog_round import ROUND, hold_slot
    d = hold_slot(shell["tmp"], "waity", {"id": "toolu_held", "questions": ROUND["questions"]}, pid=os.getpid())
    shell["app"]._cache.pop("sessions", None)
    r = _post(base + "/api/session/waity/send", {"text": "cls", "send": "pg-held-cmd"})
    print("a command at a held question:", r)
    assert r["ok"] is False and r["why"] == "dialog" and r["send"] == "pg-held-cmd", r
    assert "question" in r["error"] and "AFOS" in r["error"], r["error"]
    assert _driver_sends(shell) == [] and _done(shell) == [], "the driver never ran: nothing typed, nothing cleared in its box"
    assert _outbox(shell) == [], "a command never enters the outbox either"
    assert [(s["id"], s["state"], s["why"]) for s in _sends(base, "waity")] == [("pg-held-cmd", "refused", "dialog")]
    rows = [(x["result"], x["why"]) for x in _rows(shell) if x.get("send") == "pg-held-cmd"]
    assert rows == [("refused", "dialog")], rows
    assert not (shell["tmp"] / ".afd-msgs" / ".ask" / "waity.answer").exists(), "the question's answer path was never touched"
    r = _post(base + "/api/session/waity/send", {"text": "a message", "send": "pg-held-msg"})   # a mailed line still waits (CFG-1705)
    assert r["why"] == "queued" and r["hold"] == "question", r
    os.remove(d / "waity.json")   # he answers in AFOS: the slot goes — the same command id is typed now
    shell["app"]._cache.pop("sessions", None)
    r = _post(base + "/api/session/waity/send", {"text": "cls", "send": "pg-held-cmd"})
    assert r["ok"] is True and r["label"] == "delivered", r
    assert [c[2] for c in _driver_sends(shell)] == ["cls"], _driver_sends(shell)


def test_a_leading_bang_is_stripped_from_a_mailed_line_and_a_bang_alone_is_nothing(shell):
    """Q-1503-B6 (the owner: "just strip the leading exclamation mark so the session can see what the user really intended"), kept
    for mail — the model reads the words, never a bash-mode marker; the typed /logout refusal is untouched."""
    base = shell["base"]
    _slow_stub(shell)
    r = _post(base + "/api/session/waity/send", {"text": "!!!! hello there", "send": "pg-bang"})
    assert r["why"] == "queued" and r["sent"] == "hello there" and outbox_texts(shell["tmp"], "waity") == ["hello there"], r
    r = _post(base + "/api/session/waity/send", {"text": "!!!", "send": "pg-bang2"})
    assert r["ok"] is False and r["why"] == "empty" and outbox_texts(shell["tmp"], "waity") == ["hello there"], r


def test_a_line_queued_for_a_session_that_ended_is_refused_with_send_again(shell):
    base = shell["base"]
    _stub(shell)
    _post(base + "/api/session/waity/send", {"text": "too late", "send": "pg-late"})
    (shell["tmp"] / "list.txt").write_text("cfg-agent-fleet: busy, pid 11, context 40 %\ntrusty: waiting, pid 15, context 1 %\nsecret: busy, pid 16, context 9 %\n")
    shell["app"]._cache.pop("sessions", None)
    s = _sends(base, "waity")
    assert [(x["id"], x["state"], x["why"]) for x in s] == [("pg-late", "refused", "not-running")], s
    assert "ended" in s[0]["detail"], s[0]
    assert _outbox(shell) == [], "its outbox file is taken back: a later session with that id never gets a stale line"
    rows = [(x["result"], x["why"]) for x in _rows(shell) if x.get("send") == "pg-late"]
    assert rows[-1] == ("refused", "not-running"), rows


# ---- CFG-1752: a record that says busy while Claude Code only waits for a Workflow it has handed the prompt back from ----
import pytest  # noqa: E402

from aos import turn  # noqa: E402
from test_turn import LIB as TURN_LIB, MID_PROMPT, MID_RESULT, MID_TOOL, WF_AND_TOOL, WF_DONE_ANSWERING, WF_OPEN, WF_OPEN_NOTICE  # noqa: E402
from test_turn import WF_OPEN_QUEUED, WF_RETURNED, WF_RETURNED_NO_END, prompt as turn_prompt, write_rows  # noqa: E402

PROBE_STUB = """#!/usr/bin/env bash
echo "$*" >> "$STUB/probes"
cat "$STUB/probe.word"
"""


def _workflow(sh, rows=WF_OPEN, word="workflow"):
    """waity (pid 14): its record says busy, its transcript holds `rows`, and the driver's read-only probe (`remote-session-nudge.sh
    <pid> --probe`) answers `word` — the screen's verdict: `workflow` = "Waiting for N dynamic workflow(s) to finish" above an idle
    input box and no spinner hint."""
    probe = sh["tmp"] / "probe.sh"
    probe.write_text(PROBE_STUB)
    probe.chmod(probe.stat().st_mode | stat.S_IEXEC)
    (sh["tmp"] / "probe.word").write_text(word + "\n")
    (sh["tmp"] / "probes").unlink(missing_ok=True)
    sh["app"].turn_lib = turn.load_lib(str(TURN_LIB))
    sh["app"].turn_probe = turn.TurnProbe(str(probe))
    write_rows(sh["trs"][14], rows)
    _idle(sh, status="busy")   # the record says busy — the whole point
    sh["app"]._cache.pop("turn-14", None)


def _probes(sh):
    """The driver's read-only probes the TYPING path ran (`<pid> --probe`). CFG-1768's refusal read (`<pid> --probe --deny`, a light
    record-and-pane read for the page's line, off the request thread) is not one of them: _deny_probes."""
    p = sh["tmp"] / "probes"
    return [l for l in p.read_text().splitlines() if not l.endswith(" --deny")] if p.exists() else []


def _deny_probes(sh):
    p = sh["tmp"] / "probes"
    return [l for l in p.read_text().splitlines() if l.endswith(" --deny")] if p.exists() else []


def test_a_busy_record_with_only_a_workflow_running_is_idle_woken_at_once_and_chat_console_and_dots_say_idle(shell):
    """CFG-1752 (the user 2026-12-24: "session appears idle but messages queue up"; 19:18: "chat mode neither indicates it as
    expected"): Claude Code 2.1.348 writes status busy while a Workflow runs, though its turn is over and its prompt takes a line.
    AFOS reads the record as "shell" (CFG-1736) once the transcript's turn is over but for the Workflow call AND the driver's probe
    sees the workflow wait on the screen: the line wakes the session at once and its hook delivers it; the chat view, the console
    view and the fleet state (the tab's dot, the tile) say idle, and the chat's last reply carries no working dots."""
    base = shell["base"]
    _nudge_stub(shell)
    _workflow(shell)
    v = _view(base, "waity")
    assert v["live"]["status"] == "shell", v["live"]
    assert all(not m.get("working") for m in v["messages"] if m.get("role") == "assistant"), v["messages"]
    assert _view(base, "waity", console=True)["live"]["status"] == "shell"
    fs = _get(base + "/api/fleet-state")
    assert fs["sessions"]["waity"]["state"] == "idle", fs["sessions"]["waity"]
    assert _probes(shell) and set(_probes(shell)) == {"14 --probe"}, "the screen is read by pid, read-only, once per DIALOG_TTL"
    r = _post(base + "/api/session/waity/send", {"text": "while the workflow runs", "send": "pg-wf"})
    assert r["ok"] is True and r["label"] == "delivered" and _typed(shell) == ["while the workflow runs"], (r, _typed(shell))
    rows = [(x["result"], x["why"]) for x in _rows(shell) if x.get("send") == "pg-wf"]
    assert rows == [("delivered", None)], rows
    assert _done(shell) == [] and _outbox(shell) == [], "typed as the prompt (CFG-1768): no send ritual, no outbox file"


def test_the_workflow_call_returned_at_once_with_the_turn_ended_reads_the_same_way(shell):
    base = shell["base"]
    _nudge_stub(shell)
    _workflow(shell, rows=WF_RETURNED)
    r = _post(base + "/api/session/waity/send", {"text": "both shapes", "send": "pg-wf2"})
    assert r["ok"] is True and r["label"] == "delivered" and len(_nudges(shell)) == 1, (r, _nudges(shell))


@pytest.mark.parametrize("rows", [MID_PROMPT, MID_TOOL, MID_RESULT, WF_AND_TOOL, WF_OPEN_QUEUED, WF_OPEN_NOTICE, WF_DONE_ANSWERING, WF_RETURNED_NO_END],
                         ids=["prompt", "tool", "result", "wf+tool", "queued", "notice", "wf-done", "no-end"])
def test_a_busy_record_mid_turn_is_never_woken_whatever_the_screen_would_say_and_the_screen_is_not_read(shell, rows):
    """The hard rule: the model answering, a tool other than the Workflow running, a result being answered, a queued line about to go
    in, a reply whose turn end is not recorded — the line waits for the hook's next step (`queued — busy`), no wake word is typed,
    the chat and the dot say working, and the driver is not even asked (a probe that would say yes is never consulted)."""
    base = shell["base"]
    _nudge_stub(shell)
    _workflow(shell, rows=rows, word="workflow")
    r = _post(base + "/api/session/waity/send", {"text": "not now", "send": "pg-mid"})
    assert r["why"] == "queued" and r["label"] == "queued — busy" and _nudges(shell) == [], r
    v = _view(base, "waity")
    assert v["live"]["status"] == "busy" and _nudges(shell) == [] and _probes(shell) == [], (v["live"], _probes(shell))
    assert _get(base + "/api/fleet-state")["sessions"]["waity"]["state"] == "working"


def test_a_transcript_at_rest_needs_the_screens_word_too_and_the_next_poll_wakes_once_it_comes(shell):
    """The screen is the second signal: without "Waiting for N dynamic workflow(s) to finish" at an idle input box (the probe says
    busy — a stale transcript, a Workflow row landed before the prompt is back) the record's busy stands. Once the probe says
    workflow, the next poll wakes the session."""
    base, app = shell["base"], shell["app"]
    _nudge_stub(shell, hook=False)
    _workflow(shell, word="busy")
    r = _post(base + "/api/session/waity/send", {"text": "patience", "send": "pg-scr"})
    assert r["label"] == "queued — busy" and _nudges(shell) == [] and len(_probes(shell)) == 1, (r, _probes(shell))
    (shell["tmp"] / "probe.word").write_text("workflow\n")
    v = _view(base, "waity")   # within DIALOG_TTL: the cached verdict stands
    assert v["live"]["status"] == "busy" and _nudges(shell) == [], v["live"]
    app._cache.pop("turn-14", None)   # DIALOG_TTL over
    app.NUDGE_GAP = 0
    v = _view(base, "waity")
    assert v["live"]["status"] == "shell" and _typed(shell) == ["patience"], (v["live"], _typed(shell))
    assert v["sends"][0]["state"] == "delivered" and _outbox(shell) == [], (v["sends"], _outbox(shell))


def test_chat_mode_turns_working_again_the_moment_a_line_reaches_the_session_and_the_next_line_waits(shell):
    """The user's 19:18 addendum ("chat mode neither indicates it as expected"): the chat tab draws the session idle while it only
    waits for the workflow — and the moment a line reaches it (his row in the transcript: the model answers it), the chat is
    working again and a further line waits as mail for the hook's next step. Nothing is typed into the answering session."""
    base, app = shell["base"], shell["app"]
    _nudge_stub(shell)
    _workflow(shell)
    assert _view(base, "waity")["live"]["status"] == "shell"
    write_rows(shell["trs"][14], WF_OPEN + [turn_prompt("while the workflow runs")])   # his line went in: the model answers it now
    app._cache.pop("turn-14", None)
    v = _view(base, "waity")
    assert v["live"]["status"] == "busy", v["live"]
    assert v["messages"][-1]["role"] == "user" and v["messages"][-1]["text"] == "while the workflow runs", v["messages"][-1]
    r = _post(base + "/api/session/waity/send", {"text": "and another", "send": "pg-next"})
    assert r["label"] == "queued — busy" and _nudges(shell) == [], r


# ---- CFG-1796 (fleet-care 2026-12-27 00:00; the user: "messages not going through"): his line sat "queued — busy, 1 ahead" while
# the project's turn had ENDED — "Waiting for 2 background agents to finish" over an empty prompt, which takes a typed line. A turn that
# ended with only background agents pending (the transcript's turn_duration row, pendingBackgroundAgentCount) is free for delivery:
# typed at once like CFG-1736's shell; a turn in flight beside them stays busy, and a held question still holds the line. ----
from test_turn import AG_WAIT  # noqa: E402


@pytest.mark.parametrize("record", ["busy", "shell"])
def test_a_turn_ended_with_only_background_agents_pending_takes_his_line_at_once(shell, record):
    base = shell["base"]
    _nudge_stub(shell)
    _workflow(shell, rows=AG_WAIT, word="busy")   # a probe that would say busy is never asked: the transcript decides
    _idle(shell, status=record)
    shell["app"]._cache.pop("turn-14", None)
    v = _view(base, "waity")
    assert v["live"]["status"] == "shell" and v["live"]["wait"]["kind"] == "agents", v["live"]
    assert v["live"]["wait"]["label"].startswith("waiting for 1 background agent"), v["live"]["wait"]
    st = _get(base + "/api/fleet-state")["sessions"]["waity"]
    assert st["state"] == "idle" and (st.get("wait") or {}).get("kind") == "agents", st
    r = _post(base + "/api/session/waity/send", {"text": "to proj-a while its builders run", "send": "pg-ag"})
    assert r["ok"] is True and r["label"] == "delivered" and _typed(shell) == ["to proj-a while its builders run"], (r, _typed(shell))
    assert _outbox(shell) == [] and _probes(shell) == [], (_outbox(shell), _probes(shell))


def test_a_line_queued_mid_turn_is_typed_on_the_next_poll_once_the_turn_ends_into_the_agents_wait(shell):
    base, app = shell["base"], shell["app"]
    _nudge_stub(shell, hook=False)
    _workflow(shell, rows=AG_WAIT[:3], word="busy")   # the launch's result is in, the model answers it: in flight
    r = _post(base + "/api/session/waity/send", {"text": "after its turn", "send": "pg-ag2"})
    assert r["why"] == "queued" and r["label"] == "queued — busy" and _typed(shell) == [], r
    write_rows(shell["trs"][14], AG_WAIT)   # the turn ended; one background agent still runs
    app._cache.pop("turn-14", None)
    app.NUDGE_GAP = 0
    v = _view(base, "waity")
    assert v["live"]["status"] == "shell" and _typed(shell) == ["after its turn"], (v["live"], _typed(shell))
    assert v["sends"][0]["state"] == "delivered", v["sends"]


def test_a_question_held_beside_the_agents_wait_still_holds_the_line(shell):
    from test_dialog_round import hold_slot
    base = shell["base"]
    _nudge_stub(shell)
    _workflow(shell, rows=AG_WAIT, word="busy")
    _idle(shell, status="shell")
    hold_slot(shell["tmp"], "waity", {"id": "toolu_q1796", "questions": []})
    shell["app"]._cache.pop("sessions", None)
    r = _post(base + "/api/session/waity/send", {"text": "not into a question", "send": "pg-ag3"})
    assert r["ok"] is False and r["why"] == "queued" and r["hold"] == "question" and _typed(shell) == [], (r, _typed(shell))
