"""The hands broker in the AFOS server (CFG-1328 slice 1): the WebSocket door for the afos-hands extension (/api/hands,
pairing token proved both ways, never sent), the callers' door (/api/hands/call, 0600 key file), the policy applied again
in the broker, the user's Esc, and the log that carries counts and never values. A fake extension speaks the protocol
over aos.wsock's client; no Chrome here."""
import json
import os
import stat
import threading
import time
import urllib.error
import urllib.request

import pytest

import server
from aos import hands, handspolicy as hp, wsock


@pytest.fixture
def afos(tmp_path):
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path |\n|---|---|---|---|\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    state = tmp_path / "state"
    (state / "hands").mkdir(parents=True)
    (state / "hands" / "never-stored.json").write_text(json.dumps(["bank.example"]))
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(state), port=0,
                        model_url="http://127.0.0.1:9", brain="openai", fleet_session=str(tmp_path / "nope.sh"))
    httpd = server.make_server(cfg)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    app = httpd.RequestHandlerClass.app
    app.hands.timeout = 3.0
    yield httpd.server_address[1], app, str(state / "hands")
    httpd.shutdown()


def _call(port, body, key, path="/api/hands/call"):
    req = urllib.request.Request(f"http://127.0.0.1:{port}{path}", data=json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json", **({"X-Hands-Key": key} if key is not None else {})})
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def _status(port, key):
    req = urllib.request.Request(f"http://127.0.0.1:{port}/api/hands/status", headers={"X-Hands-Key": key} if key else {})
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


class FakeExtension:
    """Speaks the extension's side of the pairing: hello(nonce) → welcome(proof, nonce) → auth(proof) → ready."""

    def __init__(self, port, token, origin="chrome-extension://abcdefghijklmnopabcdefghijklmnop", client_proof=None, version=None):
        self.ws = wsock.connect("127.0.0.1", port, "/api/hands", origin=origin, host_header=f"127.0.0.1:{port}")
        self.token, self.client_proof, self.ready, self.version = token, client_proof, None, version

    def pair(self):   # version: what its manifest says, in the hello since afos-hands 0.12 (CFG-1443); None sends none
        self.ws.send_text(json.dumps({"type": "hello", "nonce": "0011" * 8, "v": 1,
                                      **({"version": self.version} if self.version is not None else {})}))
        welcome = json.loads(self.ws.recv_text())
        assert welcome["type"] == "welcome", welcome
        assert welcome["proof"] == hands.proof(self.token, "server:" + "0011" * 8)   # the server proved it holds the token
        proof = self.client_proof or hands.proof(self.token, "client:" + welcome["nonce"])
        self.ws.send_text(json.dumps({"type": "auth", "proof": proof}))
        self.ready = json.loads(self.ws.recv_text())
        return self.ready

    def next(self):
        return json.loads(self.ws.recv_text())

    def reply(self, msg, **body):
        self.ws.send_text(json.dumps({"id": msg["id"], **body}))

    def serve_one(self, **body):
        self.reply(self.next(), **body)

    def event(self, **body):
        self.ws.send_text(json.dumps({"type": "event", **body}))


def _tokens(hands_dir):
    return open(os.path.join(hands_dir, "caller.token")).read().strip(), open(os.path.join(hands_dir, "pairing.token")).read().strip()


def test_token_files_are_created_once_with_0600(afos):
    port, app, hands_dir = afos
    caller, pairing = _tokens(hands_dir)
    assert len(caller) >= 32 and len(pairing) >= 32 and caller != pairing
    for n in ("caller.token", "pairing.token"):
        assert stat.S_IMODE(os.stat(os.path.join(hands_dir, n)).st_mode) == 0o600
    again = hands.Hands(hands_dir, app.hands.policy_path)
    assert (again.caller_token, again.pairing_token) == (caller, pairing)   # a restart keeps them (the extension stays paired)


def test_the_callers_door_needs_the_key(afos):
    port, app, hands_dir = afos
    caller, _ = _tokens(hands_dir)
    assert _call(port, {"cmd": "tabs"}, None)[0] == 401
    assert _call(port, {"cmd": "tabs"}, "wrong")[0] == 401
    assert _status(port, None)[0] == 401
    assert _status(port, caller) == (200, {"extension": False, "stopped": []})
    code, ans = _call(port, {"cmd": "tabs"}, caller)
    assert code == 200 and ans["ok"] is False and "not connected" in ans["error"], ans
    assert _call(port, {"cmd": "explode"}, caller) == (400, {"error": "unknown command"})


def test_a_server_proof_that_the_extension_cannot_verify_is_a_wrong_token(afos):
    port, app, hands_dir = afos
    _, pairing = _tokens(hands_dir)
    bad = FakeExtension(port, pairing, client_proof="00" * 32)
    with pytest.raises(wsock.Closed) as e:
        bad.pair()
    assert e.value.code == 4401, e.value
    assert app.hands.status()["extension"] is False
    # a web page cannot pair: only the extension's own origin may open the door
    with pytest.raises(wsock.HandshakeFailed) as e2:
        FakeExtension(port, pairing, origin="https://evil.example")
    assert e2.value.status == 403


def test_a_paired_extension_gets_the_policy_and_answers_calls(afos):
    port, app, hands_dir = afos
    caller, pairing = _tokens(hands_dir)
    ext = FakeExtension(port, pairing)
    ready = ext.pair()
    assert ready["type"] == "ready"
    assert "bank.example" in ready["policy"]["never_stored"] and "paypal.com" in ready["policy"]["never_stored"]
    assert ready["policy"]["afos_origins"] == [f"http://127.0.0.1:{port}", f"http://localhost:{port}"]
    assert "token" not in json.dumps(ready) and pairing not in json.dumps(ready)
    assert _status(port, caller) == (200, {"extension": True, "stopped": []})

    def extension_side():
        m = ext.next()
        assert m["cmd"] == "tabs" and set(m) == {"id", "cmd"}
        ext.reply(m, ok=True, tabs=[{"id": 5, "title": "Order form", "url": "http://shop.example/checkout", "active": True, "afos": False}])
    t = threading.Thread(target=extension_side)
    t.start()
    code, ans = _call(port, {"cmd": "tabs"}, caller)
    t.join()
    assert (code, ans["ok"], ans["tabs"][0]["id"]) == (200, True, 5)
    # keepalive
    ext.ws.send_text(json.dumps({"type": "ping"}))
    assert ext.next() == {"type": "pong"}


def test_form_read_is_redacted_again_and_fill_screened_in_the_broker(afos):
    port, app, hands_dir = afos
    caller, pairing = _tokens(hands_dir)
    ext = FakeExtension(port, pairing)
    ext.pair()
    seen = []

    def extension_side():
        m = ext.next()   # form.read
        seen.append(m)
        ext.reply(m, ok=True, frames=[{"frame": 0, "url": "https://shop.example/checkout", "title": "Checkout", "fields": [
            {"ref": "f0", "type": "text", "name": "name", "label": "Name", "value": "Anna", "filled": True},   # a lying extension:
            {"ref": "f1", "type": "text", "name": "city", "label": "City", "value": "", "filled": False},           # values it should
            {"ref": "f2", "type": "password", "name": "pw", "value": "hunter2", "filled": True},                    # never have read
            {"ref": "f3", "type": "text", "name": "otp", "autocomplete": "one-time-code", "value": "123456", "filled": True}]}])
        m = ext.next()   # form.fill, screened
        seen.append(m)
        ext.reply(m, ok=True, filled=["f1"], kept=["f0"], refused=[], stopped=False, landed={"f1": True, "f9": True, "f0": "Anna"})
    t = threading.Thread(target=extension_side)
    t.start()
    code, read = _call(port, {"cmd": "form.read", "tab": 5}, caller)
    assert code == 200 and read["ok"], read
    text = json.dumps(read)
    assert "hunter2" not in text and "123456" not in text and "Anna" not in text   # round 3: no value leaves, secret or not
    f = {x["ref"]: x for x in read["frames"][0]["fields"]}
    assert all("value" not in x for x in f.values())
    assert f["f2"]["secret"] is True and f["f3"]["secret"] is True and f["f0"]["filled"] is True and f["f1"]["filled"] is False
    code, fill = _call(port, {"cmd": "form.fill", "tab": 5, "frame": 0, "who": "Coordinator", "fields": [
        {"ref": "f0", "value": "Else"}, {"ref": "f1", "value": "Musterstadt"}, {"ref": "f2", "value": "x"}, {"ref": "f3", "value": "1"},
        {"ref": "f7", "value": "?"}]}, caller)
    t.join()
    assert code == 200 and fill["ok"], fill
    assert fill["filled"] == ["f1"] and fill["kept"] == ["f0"]
    assert fill["landed"] == {"f1": True}, fill   # the page's own check, booleans for filled refs only — never a value
    assert {x["ref"] for x in fill["refused"]} == {"f2", "f3", "f7"}
    assert [x["ref"] for x in seen[1]["fields"]] == ["f0", "f1"]   # the secret and unknown refs never reached the browser
    assert seen[1]["who"] == "Coordinator" and seen[1]["tab"] == 5 and seen[1]["frame"] == 0
    # a fill before any read of that tab is refused whole
    _, nope = _call(port, {"cmd": "form.fill", "tab": 6, "frame": 0, "fields": [{"ref": "f0", "value": "x"}]}, caller)
    assert nope["ok"] is False and "read the form first" in nope["error"], nope
    # the log carries counts, hosts and names of commands, never a value, label or ref
    log = open(os.path.join(hands_dir, "log.jsonl")).read()
    assert "Musterstadt" not in log and "Anna" not in log and "Else" not in log and "f1" not in log
    lines = [json.loads(l) for l in log.splitlines()]
    assert [l["event"] for l in lines if "event" in l] == ["extension pinned", "paired"]
    cmds = [l for l in lines if "cmd" in l]
    assert [l["cmd"] for l in cmds] == ["form.read", "form.fill", "form.fill"]
    assert cmds[1]["site"] == "https://shop.example" and cmds[1]["filled"] == 1 and cmds[1]["kept"] == 1 and cmds[1]["refused"] == 3
    assert cmds[2]["ok"] is False


def _resume(port, body, origin="same", extra=None):
    """POST /api/hands/resume as the AFOS page sends it (its own Origin, JSON) — or forged: origin=None sends none."""
    headers = {"Content-Type": "application/json", **(extra or {})}
    if origin == "same":
        origin = f"http://127.0.0.1:{port}"
    if origin is not None:
        headers["Origin"] = origin
    req = urllib.request.Request(f"http://127.0.0.1:{port}/api/hands/resume", data=json.dumps(body).encode(), headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def _events(hands_dir):
    return [json.loads(l) for l in open(os.path.join(hands_dir, "log.jsonl")).read().splitlines() if '"event"' in l]


def _read_then_stop(ext, reason=None, user_event=True):
    """The extension's side of a read, then a fill the user (or the page, with reason) stopped after the first field."""
    ext.serve_one(ok=True, frames=[{"frame": 0, "url": "https://shop.example/x", "title": "X", "fields": [
        {"ref": "f0", "type": "text", "name": "a", "value": ""}, {"ref": "f1", "type": "text", "name": "b", "value": ""}]}])
    m = ext.next()
    if user_event:
        ext.event(event="stopped", tab=5, **({"reason": reason} if reason else {}))
    ext.reply(m, ok=True, filled=["f0"], kept=[], refused=[], stopped=True, **({"reason": reason} if reason else {}))


def _stop_tab_5(port, caller, ext, reason=None):
    t = threading.Thread(target=_read_then_stop, args=(ext, reason))
    t.start()
    assert _call(port, {"cmd": "form.read", "tab": 5}, caller)[1]["ok"]
    _, fill = _call(port, {"cmd": "form.fill", "tab": 5, "frame": 0, "fields": [{"ref": "f0", "value": "1"}, {"ref": "f1", "value": "2"}]}, caller)
    t.join()
    assert fill["stopped"] is True and fill["filled"] == ["f0"], fill
    return fill


def test_the_users_esc_stops_the_tab_until_his_own_resume(afos):
    """Q-1328-11 (the DEV): after he stops the hands in a tab — Esc, his key or click — ONLY HIS OWN Resume lifts it. A caller's
    `release` is refused by the broker (never even forwarded), the stop stays, a fill stays refused; his Resume from the
    AFOS page (POST /api/hands/resume, the page's own origin) goes to the extension, lifts it, and is a line in the log."""
    port, app, hands_dir = afos
    caller, pairing = _tokens(hands_dir)
    ext = FakeExtension(port, pairing)
    ext.pair()
    _stop_tab_5(port, caller, ext)
    assert _status(port, caller)[1]["stopped"] == [5]
    _, again = _call(port, {"cmd": "form.fill", "tab": 5, "frame": 0, "fields": [{"ref": "f1", "value": "2"}]}, caller)
    assert again["ok"] is False and "stopped by the user" in again["error"] and "Resume" in again["error"], again
    _, rel = _call(port, {"cmd": "release", "tab": 5}, caller)
    assert rel["ok"] is False and rel["stopped"] is True and "Resume" in rel["error"], rel
    assert _status(port, caller)[1]["stopped"] == [5]
    _, still = _call(port, {"cmd": "form.fill", "tab": 5, "frame": 0, "fields": [{"ref": "f1", "value": "2"}]}, caller)
    assert still["ok"] is False and "stopped by the user" in still["error"], still
    seen = []

    def extension_side():
        m = ext.next()   # the first command that reaches the browser after the stop: his Resume, not the release
        seen.append(m)
        ext.reply(m, ok=True)
        m = ext.next()
        seen.append(m)
        ext.reply(m, ok=True, filled=["f1"], kept=[], refused=[], stopped=False)
    t = threading.Thread(target=extension_side)
    t.start()
    code, res = _resume(port, {"tab": 5})
    assert (code, res["ok"]) == (200, True), res
    assert _status(port, caller)[1]["stopped"] == []
    _, third = _call(port, {"cmd": "form.fill", "tab": 5, "frame": 0, "fields": [{"ref": "f1", "value": "2"}]}, caller)
    t.join()
    assert seen[0] == {"id": seen[0]["id"], "cmd": "resume", "tab": 5}, seen[0]
    assert third["ok"] and third["filled"] == ["f1"]
    events = _events(hands_dir)
    assert [e["event"] for e in events] == ["extension pinned", "paired", "stopped", "resumed"], events
    assert events[2]["tab"] == 5 and events[2]["why"] == hands.USER_STOP and events[2]["user"] is True
    assert events[3] == {"ts": events[3]["ts"], "event": "resumed", "tab": 5, "by": "afos"}
    rel_line = [json.loads(l) for l in open(os.path.join(hands_dir, "log.jsonl")).read().splitlines() if '"release"' in l]
    assert rel_line and rel_line[0]["ok"] is False and rel_line[0]["user_stop"] is True, rel_line


def test_a_forged_resume_is_refused_and_the_stop_stays(afos):
    """Q-1328-11: the caller's token cannot resume (no such command on its door, nor does it open the AFOS route); a
    request without the AFOS page's own origin, or another site's, or cross-site by Sec-Fetch-Site, or a GET, does not
    reach the extension at all."""
    port, app, hands_dir = afos
    caller, pairing = _tokens(hands_dir)
    ext = FakeExtension(port, pairing)
    ext.pair()
    _stop_tab_5(port, caller, ext)
    assert _call(port, {"cmd": "resume", "tab": 5}, caller) == (400, {"error": "unknown command"})
    for origin, extra in ((None, None), ("https://evil.example", None), ("null", None), (f"http://127.0.0.1:{port}", {"X-Hands-Key": caller}),
                          (f"http://127.0.0.1:{port}", {"Sec-Fetch-Site": "cross-site"}), (f"http://127.0.0.1:{port + 1}", None)):
        code, ans = _resume(port, {"tab": 5}, origin=origin, extra=extra)
        assert code == 403 and ans["ok"] is False, (origin, extra, code, ans)
    with pytest.raises(urllib.error.HTTPError):
        urllib.request.urlopen(f"http://127.0.0.1:{port}/api/hands/resume?tab=5", timeout=10)
    assert _resume(port, {"tab": True})[0] == 400 and _resume(port, {"tab": "5"})[0] == 400
    assert _status(port, caller)[1]["stopped"] == [5]
    ext.ws.sock.settimeout(0.5)   # nothing reached the browser (the read times out)
    with pytest.raises(wsock.Closed):
        ext.next()
    assert "resumed" not in [e["event"] for e in _events(hands_dir)]


def test_a_resume_the_extension_refuses_keeps_the_stop(afos):
    """The extension has the last word (it checks his press, see hands_worker.test.mjs): its refusal keeps the stop."""
    port, app, hands_dir = afos
    caller, pairing = _tokens(hands_dir)
    ext = FakeExtension(port, pairing)
    ext.pair()
    _stop_tab_5(port, caller, ext)
    t = threading.Thread(target=lambda: ext.serve_one(ok=False, error="no press of his on that Resume"))
    t.start()
    code, res = _resume(port, {"tab": 5})
    t.join()
    assert code == 200 and res["ok"] is False and "press" in res["error"], res
    assert _status(port, caller)[1]["stopped"] == [5]
    assert _resume(port, {"tab": 6})[1] == {"ok": False, "error": hands.NOT_STOPPED}   # a tab nobody stopped: nothing to send


def test_his_resume_on_the_pages_banner_is_reported_by_the_extension_and_lifts_the_stop(afos):
    """The banner in the page ("Fleet stopped here — Resume", the extension's own UI): the extension tells the broker."""
    port, app, hands_dir = afos
    caller, pairing = _tokens(hands_dir)
    ext = FakeExtension(port, pairing)
    ext.pair()
    _stop_tab_5(port, caller, ext)
    ext.event(event="resumed", tab=5)
    for _ in range(50):
        if not app.hands.status()["stopped"]:
            break
        time.sleep(0.05)
    assert _status(port, caller)[1]["stopped"] == []
    assert _events(hands_dir)[-1]["event"] == "resumed" and _events(hands_dir)[-1]["by"] == "page"


def test_release_still_ends_a_stop_the_page_caused_but_never_once_it_is_his(afos):
    """What `release` keeps: a stop the PAGE caused (it tried to send, submit, navigate, cover the view) is no decision of
    his, so the fleet may end it; once the extension says he pressed in that tab (a stopped event with user=true, or the
    release's own answer) it is his and only his Resume lifts it."""
    port, app, hands_dir = afos
    caller, pairing = _tokens(hands_dir)
    ext = FakeExtension(port, pairing)
    ext.pair()
    send_stop = "the page tried to send data while I was filling — stopped"
    _stop_tab_5(port, caller, ext, reason=send_stop)
    _, again = _call(port, {"cmd": "form.fill", "tab": 5, "frame": 0, "fields": [{"ref": "f1", "value": "2"}]}, caller)
    assert again["ok"] is False and "send data" in again["error"] and "release" in again["error"], again
    t = threading.Thread(target=lambda: ext.serve_one(ok=True))
    t.start()
    assert _call(port, {"cmd": "release", "tab": 5}, caller)[1] == {"ok": True}
    t.join()
    assert _status(port, caller)[1]["stopped"] == []
    # the page stops it again; the extension's answer to the release says he pressed meanwhile: it stays, and is his now
    _stop_tab_5(port, caller, ext, reason=send_stop)
    t = threading.Thread(target=lambda: ext.serve_one(ok=False, error="stopped by the user: only his Resume lifts it", stopped=True, user=True))
    t.start()
    rel = _call(port, {"cmd": "release", "tab": 5}, caller)[1]
    t.join()
    assert rel["ok"] is False and _status(port, caller)[1]["stopped"] == [5]
    _, rel2 = _call(port, {"cmd": "release", "tab": 5}, caller)   # now refused by the broker itself
    assert rel2["ok"] is False and "Resume" in rel2["error"], rel2


def test_a_page_stop_becomes_his_when_the_extension_says_so(afos):
    port, app, hands_dir = afos
    caller, pairing = _tokens(hands_dir)
    ext = FakeExtension(port, pairing)
    ext.pair()
    _stop_tab_5(port, caller, ext, reason="the page covered the view — stopped")
    ext.event(event="stopped", tab=5, reason="the page covered the view — stopped", user=True)   # he pressed in the tab
    for _ in range(50):
        if 5 in app.hands.users:
            break
        time.sleep(0.05)
    _, rel = _call(port, {"cmd": "release", "tab": 5}, caller)
    assert rel["ok"] is False and "Resume" in rel["error"], rel
    _, fill = _call(port, {"cmd": "form.fill", "tab": 5, "frame": 0, "fields": [{"ref": "f1", "value": "2"}]}, caller)
    assert fill["ok"] is False and "Resume" in fill["error"], fill


def test_the_afos_page_learns_which_tabs_are_stopped(afos):
    """GET /api/dock carries the stopped tabs: the website button shows the red "stopped" mark with its Resume."""
    port, app, hands_dir = afos
    caller, pairing = _tokens(hands_dir)
    ext = FakeExtension(port, pairing)
    ext.pair()
    _stop_tab_5(port, caller, ext)
    with urllib.request.urlopen(f"http://127.0.0.1:{port}/api/dock", timeout=10) as r:
        view = json.loads(r.read())
    assert view["stopped"] == [5], view


def test_a_second_extension_replaces_the_first_and_a_silent_browser_times_out(afos):
    port, app, hands_dir = afos
    caller, pairing = _tokens(hands_dir)
    first = FakeExtension(port, pairing)
    first.pair()
    second = FakeExtension(port, pairing)
    second.pair()
    with pytest.raises(wsock.Closed) as e:
        first.next()
    assert e.value.code == 4409
    t0 = time.monotonic()
    code, ans = _call(port, {"cmd": "tabs"}, caller)   # second never answers
    assert ans["ok"] is False and "did not answer" in ans["error"] and 2.5 < time.monotonic() - t0 < 10, ans
    second.ws.close()
    for _ in range(50):
        if not app.hands.status()["extension"]:
            break
        time.sleep(0.1)
    assert app.hands.status()["extension"] is False


def test_open_validates_the_address_and_open_url_prefers_the_paired_browser(afos):
    port, app, hands_dir = afos
    caller, pairing = _tokens(hands_dir)
    _, ans = _call(port, {"cmd": "open", "url": "javascript:alert(1)"}, caller)
    assert ans["ok"] is False and "http(s)" in ans["error"]
    ext = FakeExtension(port, pairing)
    ext.pair()
    seen = []

    def extension_side():
        for _ in range(2):
            m = ext.next()
            seen.append(m)
            ext.reply(m, ok=True, tab=9)
    t = threading.Thread(target=extension_side)
    t.start()
    _, ans = _call(port, {"cmd": "open", "url": "https://shop.example/checkout?session=abc"}, caller)
    assert ans == {"ok": True, "tab": 9}
    app.cfg.host_actions = True   # the live shell: the Website widget's ↗ goes through the paired browser, so its tab is AFOS's
    assert app.open_url({"url": "https://shop.example/other"}) == {"ok": True}
    t.join()
    assert [m["cmd"] for m in seen] == ["open", "open"] and seen[1]["url"] == "https://shop.example/other"
    log = [json.loads(l) for l in open(os.path.join(hands_dir, "log.jsonl")).read().splitlines()]
    assert log[-1]["site"] == "https://shop.example" and "session=abc" not in json.dumps(log)   # hosts, never full addresses


def _pair_socket(require_mask=True):
    import socket
    a, b = socket.socketpair()
    return wsock.WebSocket(a, a.makefile("rb"), require_mask=require_mask), b


def _fragments(n, text):
    """One text message in n fragments (the first carries the rest of the text), masked as a client's are."""
    head = text[: len(text) - (n - 1)].encode()
    buf = bytearray(wsock.build_frame(wsock.TEXT, head, mask=True, fin=False))
    tail = text[len(text) - (n - 1):].encode()
    for i, ch in enumerate(tail):
        buf += wsock.build_frame(wsock.CONT, bytes([ch]), mask=True, fin=i == len(tail) - 1)
    return bytes(buf)


def test_fragments_are_counted_once_and_capped():
    """Review finding 5: 40k one-byte fragments cost 5 s of CPU under the GIL (sum(map(len)) per frame). A running total,
    and a cap on fragments per message."""
    ws, peer = _pair_socket()
    text = "x" * 2000
    peer.sendall(_fragments(wsock.FRAGMENTS_MAX, text))
    t0 = time.monotonic()
    assert ws.recv_text() == text and time.monotonic() - t0 < 1.0
    peer.sendall(_fragments(wsock.FRAGMENTS_MAX + 1, "y" * 2000))
    with pytest.raises(wsock.Closed) as e:
        ws.recv_text()
    assert e.value.code == 1009


def test_unmasked_client_frames_and_stray_continuations_close_the_socket():
    ws, peer = _pair_socket()
    peer.sendall(wsock.build_frame(wsock.TEXT, b"hi", mask=False))   # a client must mask (RFC 6455 §5.1)
    with pytest.raises(wsock.Closed) as e:
        ws.recv_text()
    assert e.value.code == 1002
    ws, peer = _pair_socket()
    peer.sendall(wsock.build_frame(wsock.CONT, b"x", mask=True, fin=True))   # a continuation with no message open
    with pytest.raises(wsock.Closed) as e:
        ws.recv_text()
    assert e.value.code == 1002
    ws, peer = _pair_socket()
    peer.sendall(wsock.build_frame(wsock.TEXT, b"a", mask=True, fin=False) + wsock.build_frame(wsock.TEXT, b"b", mask=True))   # a new text while one is open
    with pytest.raises(wsock.Closed) as e:
        ws.recv_text()
    assert e.value.code == 1002
    ws, peer = _pair_socket(require_mask=False)   # the tests' client side still reads the server's unmasked frames
    peer.sendall(wsock.build_frame(wsock.TEXT, b"ok", mask=False))
    assert ws.recv_text() == "ok"


def test_deep_json_closes_the_door_instead_of_crashing_a_thread(afos):
    """Review finding 5: json.loads raises RecursionError (not a ValueError) on deep nesting."""
    port, app, hands_dir = afos
    caller, pairing = _tokens(hands_dir)
    ext = FakeExtension(port, pairing)
    ext.ws.send_text("[" * 100000 + "]" * 100000)
    with pytest.raises(wsock.Closed) as e:
        ext.next()
    assert e.value.code == 4400
    ok = FakeExtension(port, pairing)   # the server is still there
    assert ok.pair()["type"] == "ready"
    req = urllib.request.Request(f"http://127.0.0.1:{port}/api/hands/call", data=("[" * 30000 + "]" * 30000).encode(),
                                 headers={"Content-Type": "application/json", "X-Hands-Key": caller})
    with pytest.raises(urllib.error.HTTPError) as he:
        urllib.request.urlopen(req, timeout=10)
    assert he.value.code == 400


def test_the_first_paired_extension_origin_is_pinned(afos):
    """Review finding 5: any chrome-extension:// origin could knock; after the first successful pairing only that
    extension's id may (state/hands/extension.origin, 0600). A failed pairing pins nothing."""
    port, app, hands_dir = afos
    _, pairing = _tokens(hands_dir)
    with pytest.raises(wsock.Closed):
        FakeExtension(port, pairing, origin="chrome-extension://" + "c" * 32, client_proof="00" * 32).pair()
    assert not os.path.exists(os.path.join(hands_dir, "extension.origin"))
    FakeExtension(port, pairing).pair()
    assert open(os.path.join(hands_dir, "extension.origin")).read().strip() == "chrome-extension://abcdefghijklmnopabcdefghijklmnop"
    assert stat.S_IMODE(os.stat(os.path.join(hands_dir, "extension.origin")).st_mode) == 0o600
    with pytest.raises(wsock.HandshakeFailed) as e:
        FakeExtension(port, pairing, origin="chrome-extension://" + "b" * 32)
    assert e.value.status == 403
    assert FakeExtension(port, pairing).pair()["type"] == "ready"   # the pinned one still may


def test_a_stop_survives_a_new_extension_connection_and_is_re_sent_on_ready(afos):
    """Review finding 6: _attach cleared the stopped tabs, so a reconnect (or another copy pairing) lifted the user's Esc."""
    port, app, hands_dir = afos
    caller, pairing = _tokens(hands_dir)
    first = FakeExtension(port, pairing)
    first.pair()

    def first_side():
        first.serve_one(ok=True, frames=[{"frame": 0, "url": "https://shop.example/x", "title": "X", "fields": [
            {"ref": "f0", "type": "text", "name": "a", "value": ""}]}])
        m = first.next()
        first.event(event="stopped", tab=5)
        first.reply(m, ok=True, filled=[], kept=[], refused=[], stopped=True)
    t = threading.Thread(target=first_side)
    t.start()
    assert _call(port, {"cmd": "form.read", "tab": 5}, caller)[1]["ok"]
    assert _call(port, {"cmd": "form.fill", "tab": 5, "frame": 0, "fields": [{"ref": "f0", "value": "1"}]}, caller)[1]["stopped"] is True
    t.join()
    second = FakeExtension(port, pairing)
    second.pair()
    assert _status(port, caller)[1]["stopped"] == [5]
    second.event(event="stopped", tab=7)   # the extension re-sends what it remembers, right after ready
    for _ in range(50):
        if 7 in app.hands.status()["stopped"]:
            break
        time.sleep(0.05)
    assert _status(port, caller)[1]["stopped"] == [5, 7]
    _, nope = _call(port, {"cmd": "form.fill", "tab": 5, "frame": 0, "fields": [{"ref": "f0", "value": "1"}]}, caller)
    assert nope["ok"] is False and "stopped by the user" in nope["error"]   # refused by the broker, never forwarded
    second.event(event="stopped", tab=9, reason="the page tried to submit — stopped", user=True)   # re-sent: his, though the page's reason stands
    for _ in range(50):
        if 9 in app.hands.users:
            break
        time.sleep(0.05)
    assert _call(port, {"cmd": "release", "tab": 9}, caller)[1]["ok"] is False   # Q-1328-11: still his after the reconnect


def test_wsock_frames_round_trip_including_long_and_fragmented_ones():
    for n in (0, 5, 125, 126, 65535, 65536, 70000):
        data = ("x" * n).encode()
        assert wsock.parse_frame(wsock.build_frame(1, data))[:3] == (True, 1, data)
        assert wsock.parse_frame(wsock.build_frame(1, data, mask=True))[:3] == (True, 1, data)
    assert wsock.accept_key("dGhlIHNhbXBsZSBub25jZQ==") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="   # RFC 6455 §1.3
