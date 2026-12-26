import json
import os
import stat

from aos.fleet import FleetClient, is_busy, refusal

STUB = """#!/usr/bin/env bash
printf '%s\\n' "$(printf '%s\\x1f' "$@")" >> "$STUB_LOG"
case "$1" in
  list) printf 'cfg-agent-fleet: busy, pid 1, context 40 %%\\nchemsafe: idle, pid 2, context 70 %%\\n' ;;
  read) cat "$STUB_REPLY" ;;
  send) echo "sent to $2" ;;
  *) exit 2 ;;
esac
"""


def make_stub(tmp_path, reply="the old reply"):
    script = tmp_path / "fleet-session.sh"
    script.write_text(STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    (tmp_path / "reply.txt").write_text(reply)
    os.environ["STUB_LOG"] = str(tmp_path / "calls.log")
    os.environ["STUB_REPLY"] = str(tmp_path / "reply.txt")
    return script


def calls(tmp_path):
    return [l.rstrip("\x1f").split("\x1f") for l in (tmp_path / "calls.log").read_text().splitlines()]


def test_send_passes_the_users_words_as_the_order(tmp_path):
    c = FleetClient(str(make_stub(tmp_path)), "cfg-agent-fleet")
    assert c.send("plan my\nweek") is True
    assert calls(tmp_path)[-1] == ["send", "cfg-agent-fleet", "plan my week", "--ordered", "plan my week"]


def test_nudge_with_a_line_hands_the_whole_line_to_the_driver_after_the_order(tmp_path):
    """CFG-1768: `nudge(ordered, line=…)` runs `fleet-session.sh nudge <project> --ordered <words> --line <text>` — his whole line
    typed as the free session's prompt; without `line` the wake word stays the driver's (an older caller, a caretaker)."""
    script = tmp_path / "fleet-session.sh"
    script.write_text("#!/usr/bin/env bash\nprintf '%s\\n' \"$(printf '%s\\x1f' \"$@\")\" >> \"$STUB_LOG\"\n[ \"$1\" = nudge ] && echo typed\n")
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    os.environ["STUB_LOG"] = str(tmp_path / "calls.log")
    c = FleetClient(str(script), "waity")
    assert c.nudge("run the  suite\nnow", line="run the  suite\nnow")["ok"] is True
    assert calls(tmp_path)[-1] == ["nudge", "waity", "--ordered", "run the suite now", "--line", "run the suite now"], "one line, whitespace collapsed"
    assert c.nudge("just wake")["ok"] is True
    assert calls(tmp_path)[-1] == ["nudge", "waity", "--ordered", "just wake"], "no --line without a line"


def test_a_handover_carries_the_users_click_as_the_order(tmp_path):
    """A brain switch to the fleet hands the chat so far to the Coordinator (Q-1244-SHOW); the order is the user's pick, as
    start() passes "start <project> (clicked in aos-shell)"."""
    c = FleetClient(str(make_stub(tmp_path)), "cfg-agent-fleet")
    r = c.deliver("Kai's chat so far:\nUser: hi", ordered="switch Kai to the agent fleet (picked in aos-shell)")
    assert r["ok"] is True
    assert calls(tmp_path)[-1] == ["send", "cfg-agent-fleet", "Kai's chat so far: User: hi", "--ordered",
                                   "switch Kai to the agent fleet (picked in aos-shell)"]


def test_a_leading_bang_is_stripped_so_the_line_arrives_as_text(tmp_path):
    """CFG-1504 (2026-12-13: "!!!!" typed from the AFOS chat ran as a shell command — a leading "!" is Claude Code's bash mode).
    The owner (Q-1503-B6, 2026-12-13): "just strip the leading exclamation mark so the session can see what the user really
    intended and deal with it" — every leading "!" (and the blanks between them) goes, the rest is typed as text; a line that was
    nothing but "!" is not sent; a "!" later in the line stays."""
    c = FleetClient(str(make_stub(tmp_path)), "cfg-agent-fleet")
    for text, sent in (("!echo x", "echo x"), ("  !rm -rf /", "rm -rf /"), ("\n! ls", "ls"), ("! !! ls -la", "ls -la"),
                       ("!!!! [AFOS view: desktop Mixed]", "[AFOS view: desktop Mixed]")):
        r = c.deliver(text)
        assert r["ok"] is True, (text, r)
        assert calls(tmp_path)[-1][:3] == ["send", "cfg-agent-fleet", sent], (text, calls(tmp_path)[-1])
    n = len(calls(tmp_path))
    r = c.deliver("!!!!")
    assert r["ok"] is False and r["why"] == "empty", r
    assert len(calls(tmp_path)) == n, "a line of nothing but '!' reaches nothing"
    assert c.deliver("hello! and ! again")["ok"] is True
    assert calls(tmp_path)[-1][:3] == ["send", "cfg-agent-fleet", "hello! and ! again"]


def test_a_logout_line_is_refused_at_the_sender_and_never_typed(tmp_path):
    """CFG-1547 (the owner 2026-12-16: "Logout prevention is top priority to me obviously"): `/logout` can revoke the stored
    refresh token, on Claude Code 2.1.347+ MCP logins too, and inside a container that mounts .credentials.json it signs out
    the host — only the user, at the session's own console, logs it out. A chat line that is `/logout` (or a slash prefix the
    command menu would complete to it: /l … /logou) is refused HERE with `why: "logout"` and never reaches fleet-session.sh;
    /login and prose that merely names /logout are not this rule's business."""
    c = FleetClient(str(make_stub(tmp_path)), "cfg-agent-fleet")
    assert c.send("warm up") is True
    n = len(calls(tmp_path))
    for text in ("/logout", "  /LOGOUT now", "!/logout", "/logo", "/l"):
        r = c.deliver(text)
        assert r["ok"] is False and r["why"] == "logout", (text, r)
        assert "console" in r["detail"] and "/logout" in r["detail"], (text, r)
    assert len(calls(tmp_path)) == n, "no logout line reached the script"
    assert c.deliver("/login")["ok"] is True
    assert c.deliver("never type /logout for me")["ok"] is True
    assert refusal(2, "remote-session: refused: '/logout' is never typed into a session — only the user, at its own console, "
                      "logs it out (CFG-1547) — nothing typed") == "logout", "the script's own refusal is told apart too"


def test_read_returns_reply_text(tmp_path):
    c = FleetClient(str(make_stub(tmp_path, "Here is the plan.\nLine two.")), "cfg-agent-fleet")
    assert c.read() == "Here is the plan.\nLine two."
    assert calls(tmp_path)[-1] == ["read", "cfg-agent-fleet"]


def test_every_call_switches_the_scripts_own_machine_hop_off(tmp_path, monkeypatch):
    # CFG-1731: fleet-session.sh reaches the other machine's sessions by itself; AFOS reaches them through its own hop
    # (aos/machines.py), so its calls run with FLEET_SESSION_PEERS=off — no ssh per list poll, no session listed twice
    script = tmp_path / "fleet-session.sh"
    script.write_text('#!/usr/bin/env bash\necho "peers=${FLEET_SESSION_PEERS:-unset}"\n')
    monkeypatch.delenv("FLEET_SESSION_PEERS", raising=False)
    rc, out, _ = FleetClient(str(script), "alpha")._call("list")
    assert (rc, out.strip()) == (0, "peers=off")


def test_live_reads_the_list(tmp_path):
    s = str(make_stub(tmp_path))
    assert FleetClient(s, "cfg-agent-fleet").live() is True
    assert FleetClient(s, "lab").live() is False


def test_missing_script_is_not_live(tmp_path):
    c = FleetClient(str(tmp_path / "nope.sh"), "cfg-agent-fleet")
    assert c.live() is False and c.read() is None and c.send("x") is False


# CFG-1379 (live 2026-12-08 23:30:52 → 23:31:21: a 1.9 KB paste's driver ran past the client's 30 s — the line was in the
# session as a queued prompt, AFOS said "refused, why: other" and the user typed it a second time): a driver that outlives the
# wait is never killed (subprocess.run's kill left the injector typing on anyway) and never a refusal — the verdict comes
# late, through `late`, once the driver has read the transcript itself.
SLOW_STUB = """#!/usr/bin/env bash
printf '%s\\n' "$(printf '%s\\x1f' "$@")" >> "$STUB_LOG"
sleep "$STUB_SLEEP"
echo finished >> "$STUB_DONE"
if [ -f "$STUB_RC" ]; then echo "remote-session: typed but NOT submitted into pid 11: no user prompt equal to the text, and no queued one, in its transcript after 3 Enter press(es)" >&2; exit "$(cat "$STUB_RC")"; fi
echo "sent to $2"
"""


def _wait_for(pred, seconds=6):
    import time
    end = time.monotonic() + seconds
    while not pred() and time.monotonic() < end:
        time.sleep(0.05)
    return pred()


def test_a_driver_that_outlives_the_timeout_is_unknown_not_refused_and_its_verdict_comes_late(tmp_path):
    import time

    from aos.fleet import refusal
    script = tmp_path / "slow.sh"
    script.write_text(SLOW_STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    os.environ.update(STUB_LOG=str(tmp_path / "calls.log"), STUB_SLEEP="1.5", STUB_DONE=str(tmp_path / "done"), STUB_RC=str(tmp_path / "rc"))
    c = FleetClient(str(script), "cfg-agent-fleet", timeout=0.5)
    got = []
    t0 = time.monotonic()
    r = c.deliver("a long paste of pytest output", late=got.append)
    dt = time.monotonic() - t0
    print(f"deliver answered after {dt:.2f} s with why={r['why']!r}")
    assert dt < 1.3, "the request is answered at the timeout, not when the driver ends"
    assert r["ok"] is False and r["why"] == "timeout" and r["rc"] is None, r
    assert "no confirmation within 0.5 s" in r["detail"] and "console" in r["detail"], r
    assert got == [], "no verdict yet: the driver is still at work"
    assert _wait_for(lambda: bool(got)), "the driver's verdict never arrived through `late`"
    assert got == [{"ok": True, "why": None, "rc": 0, "detail": ""}], got
    assert (tmp_path / "done").read_text().strip() == "finished", "the driver was killed instead of left to finish"
    assert calls(tmp_path)[-1][:3] == ["send", "cfg-agent-fleet", "a long paste of pytest output"]
    # the driver's own refusal, late: its reason and exit code, as an immediate refusal carries them
    (tmp_path / "rc").write_text("4")
    got.clear()
    r = c.deliver("another long one", late=got.append)
    assert r["why"] == "timeout" and _wait_for(lambda: bool(got))
    assert got[0]["ok"] is False and got[0]["rc"] == 4 and got[0]["why"] == "other", got
    assert got[0]["detail"].startswith("typed but NOT submitted into pid 11"), got
    # without `late` nothing breaks: the driver is still reaped, the answer is the same
    got.clear()
    assert c.deliver("a third")["why"] == "timeout"
    assert _wait_for(lambda: (tmp_path / "done").read_text().count("finished") == 3)
    # the refusal reader knows the timeout apart from the driver's other reasons
    assert refusal(None, "no confirmation within 30 s — the driver is still at work; its console decides") == "timeout"
    assert refusal(None, "fleet-session.sh not found at /x") == "other"
    assert refusal(4, "remote-session: typed but NOT submitted") == "other"


# CFG-1623 (measured 2026-12-20 12:31): POST /api/session/alpha/start answered {"ok": false} after exactly 30 s while the start
# went on and succeeded (12:32:30 'gate passed start → pid 4042713') — a start waits for the new session's prompt and submits
# startup, which can take longer than the client's wait. A start still at work at the timeout is "starting", not failed (and
# never killed, CFG-1379); a real refusal carries the script's last stderr line.
START_STUB = """#!/usr/bin/env bash
printf '%s\\n' "$(printf '%s\\x1f' "$@")" >> "$STUB_LOG"
sleep "${STUB_SLEEP:-0}"
echo finished >> "$STUB_DONE"
if [ -n "$STUB_FAIL" ]; then echo "some progress line" >&2; echo "fleet-session: $STUB_FAIL" >&2; exit "${STUB_EXIT:-3}"; fi
echo "started $2"
"""


def _start_stub(tmp_path, **env):
    script = tmp_path / "start.sh"
    script.write_text(START_STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    os.environ.update(STUB_LOG=str(tmp_path / "calls.log"), STUB_DONE=str(tmp_path / "done"), STUB_SLEEP="0", STUB_FAIL="")
    os.environ.update(env)
    return script


def test_a_start_that_outlives_the_timeout_is_still_starting_not_failed(tmp_path):
    import time
    c = FleetClient(str(_start_stub(tmp_path, STUB_SLEEP="1.5")), "alpha", timeout=0.5)
    t0 = time.monotonic()
    r = c.start_verdict("start alpha (clicked in aos-shell)")
    assert time.monotonic() - t0 < 1.3, "answered at the timeout"
    assert r["ok"] is True and r["why"] == "starting" and r["rc"] is None, r
    assert calls(tmp_path)[-1] == ["start", "alpha", "--ordered", "start alpha (clicked in aos-shell)"]
    assert _wait_for(lambda: (tmp_path / "done").exists()), "the start was killed instead of left to finish"
    assert c.start("start alpha (clicked in aos-shell)") is True, "start() says True for a start still coming up"


def test_a_start_that_fails_says_why_in_the_scripts_last_line(tmp_path):
    c = FleetClient(str(_start_stub(tmp_path, STUB_FAIL="alpha: already running (pid 7)")), "alpha", timeout=5)
    r = c.start_verdict("start alpha (clicked in aos-shell)")
    assert r["ok"] is False and r["rc"] == 3 and r["detail"] == "alpha: already running (pid 7)", r
    assert c.start("x") is False
    ok = FleetClient(str(_start_stub(tmp_path)), "alpha", timeout=5).start_verdict("x")
    assert ok == {"ok": True, "why": None, "rc": 0, "detail": ""}, ok
    # CFG-1699: the refusal of a start into a dir that is no git checkout (exit 2) reaches the page word for word
    line = "project 'demo': /home/u/demo on host-b is not a git checkout (no .git) — nothing started; registry.md lists it on: host-a"
    r = FleetClient(str(_start_stub(tmp_path, STUB_FAIL=line, STUB_EXIT="2")), "demo", timeout=5).start_verdict("x")
    assert r["ok"] is False and r["rc"] == 2 and r["detail"] == line, r
    os.environ.update(STUB_EXIT="")


def test_the_start_endpoint_answers_starting_with_a_note_or_the_failure_text(tmp_path, monkeypatch):
    import threading
    import urllib.request

    import server
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE", "AFD_URL", "AFD_TOKEN"):
        monkeypatch.delenv(k, raising=False)
    fleet = tmp_path / "fleet"
    for d in ("cross-project", "setup/config"):
        (fleet / d).mkdir(parents=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
                                       "|---|---|---|---|---|---|---|---|---|\n| alpha | P1 | — | `~/alpha` | x | w | code | active | n |\n")
    (tmp_path / "alpha").mkdir()
    script = _start_stub(tmp_path, STUB_SLEEP="1.5")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(script), remote_session=str(script))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.fleet_client = FleetClient(str(script), "cfg-agent-fleet", timeout=0.5)
    monkeypatch.setattr(app, "session_view", lambda p: {"project": p, "live": None, "confidential": False, "messages": []})
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{httpd.server_address[1]}"

    def post(path):
        req = urllib.request.Request(base + path, data=b"{}", headers={"Content-Type": "application/json"})
        return json.loads(urllib.request.urlopen(req, timeout=10).read())

    try:
        r = post("/api/session/alpha/start")
        assert r["ok"] is True and r["note"] == "Starting alpha — still coming up, it opens in a console tab", r
        os.environ.update(STUB_SLEEP="0", STUB_FAIL="alpha: already running (pid 7)")
        r = post("/api/session/alpha/start")
        assert r["ok"] is False and r["error"] == "alpha was not started: alpha: already running (pid 7)", r
        # CFG-1699: a dir that is no git checkout (exit 2) — the script's line is the error the page shows
        line = "project 'alpha': /home/x/alpha on host-b is not a git checkout (no .git) — nothing started; registry.md lists it on: host-a"
        os.environ.update(STUB_FAIL=line, STUB_EXIT="2")
        r = post("/api/session/alpha/start")
        assert r["ok"] is False and r["error"] == "alpha was not started: " + line, r
        os.environ.update(STUB_FAIL="", STUB_EXIT="")
        r = post("/api/session/alpha/start")
        assert r["ok"] is True and "note" not in r, r
    finally:
        httpd.shutdown()


def test_is_busy():
    assert is_busy("cfg-agent-fleet: busy, no finished reply yet", "cfg-agent-fleet")
    assert is_busy("cfg-agent-fleet: still busy after 5 s, no finished reply yet", "cfg-agent-fleet")
    assert not is_busy("I am busy thinking about it, here is the answer.", "cfg-agent-fleet")
    assert is_busy(None, "cfg-agent-fleet")


def test_server_chat_goes_to_the_fleet_and_reply_comes_back(tmp_path):
    import threading
    import urllib.request

    import server
    stub = make_stub(tmp_path, "the old reply")
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        brain="fleet", fleet_session=str(stub))
    httpd = server.make_server(cfg)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{httpd.server_address[1]}"

    def post(path, obj):
        req = urllib.request.Request(base + path, data=json.dumps(obj).encode(), headers={"Content-Type": "application/json"})
        return json.loads(urllib.request.urlopen(req, timeout=10).read())

    def get(path):
        return json.loads(urllib.request.urlopen(base + path, timeout=10).read())

    app = httpd.RequestHandlerClass.app
    app.session_record = lambda pid: {"pid": pid, "status": "busy", "sessionId": "coord"} if pid == 1 else None   # CFG-1705: the line is mail for session "coord"
    app.transcript_for = lambda pid: None
    try:
        r = post("/api/chat", {"text": "what should I do first today?"})
        assert r["ok"] is False and r["why"] == "queued" and r["label"] == "queued — busy" and "applied" not in r and "pending" not in r, r
        assert not any(c[0] == "send" for c in calls(tmp_path)), "nothing typed: the line is in the Coordinator's outbox (CFG-1705)"
        assert sorted(os.listdir(tmp_path / ".afd-msgs" / ".lines" / "coord"))[0].endswith(f".{r['send']}.json")
        assert get("/api/chat/reply") == {"done": False}
        (tmp_path / "reply.txt").write_text("cfg-agent-fleet: busy, no finished reply yet")
        assert get("/api/chat/reply") == {"done": False}
        (tmp_path / "reply.txt").write_text("Start with the web-shop security analysis.")
        assert get("/api/chat/reply") == {"done": True, "reply": "Start with the web-shop security analysis."}
        assert get("/api/chat/reply") == {"done": True}
        st = get("/api/state")
        assert st["brain"]["kind"] == "fleet" and st["brain"]["live"] is True
        # CFG-1367 (the DEV 2026-12-08, option (a)): every chat line goes to the session — AFOS never takes one as a layout or
        # desktop-filter command itself ("make the team smaller" was applied as "Done — team shrink." and never sent)
        areas, flt = st["areas"], st["desktops"]["filter"]
        for line in ("make the team smaller", "people bigger", "only work"):
            r = post("/api/chat", {"text": line})
            assert r["why"] == "queued" and r["sent"] == line and "applied" not in r, r
            assert line in [json.loads(open(tmp_path / ".afd-msgs" / ".lines" / "coord" / f).read())["line"]
                            for f in os.listdir(tmp_path / ".afd-msgs" / ".lines" / "coord")], line
        st = get("/api/state")
        assert st["areas"] == areas and st["desktops"]["filter"] == flt, "a chat line changed the layout or the desktop's filter"
    finally:
        httpd.shutdown()
