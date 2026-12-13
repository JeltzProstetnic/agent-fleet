"""CFG-1478: where every open and signal AFOS records came from. The user 2026-12-12, verbatim: "a <project> tab was opened for no
apparent reason (test leak? agent abusing live system?)"; "all i did was switching between desktops. maybe other desktops somehow
leaked state into this deskop". The Coordinator found {"item": "project:<project>"} in the Mixed desktop's events.jsonl and could
not prove which page sent it: no request log existed. Now every page sends a per-page id and the desktop it believes it is on;
the server writes one line per open, signal and desktop verb to state/sources.jsonl — which page, that desktop, the server's
desktop then, and the kind of client (loopback page, LAN, a test client) — bounded by a rotation. And a page's own tab list and
its open clicks land on the desktop that page shows, never on whatever desktop another page switched the server to."""
import json
import os

import pytest

from aos import sourcelog
from test_desktops import _get, serve


def test_a_page_id_and_a_desktop_id_are_short_plain_tokens_or_nothing():
    assert sourcelog.token("k3x9a0bq") == "k3x9a0bq" and sourcelog.token("d-7d7a5f6f") == "d-7d7a5f6f"
    assert sourcelog.token("default") == "default"
    for bad in (None, "", " ", "x" * 41, "bad id", "a/b", "é", 5, ["x"]):
        assert sourcelog.token(bad) is None, bad


@pytest.mark.parametrize("ua, kind", [
    ("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36", "windows"),
    ("Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36", "linux"),   # the Deck's desktop browser
    ("Mozilla/5.0 (X11; Linux x86_64; rv:133.0) Gecko/20100101 Firefox/133.0", "linux"),
    ("Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) HeadlessChrome/143.0.0.0 Safari/537.36", "headless"),
    ("Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36 Valve Steam GameOverlay/1", "steam"),
    ("Mozilla/5.0 (Linux; Android 14; Pixel 8a) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0 Mobile Safari/537.36", "phone"),
    ("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15", "mac"),
    ("Python-urllib/3.12", "python"), ("python-requests/2.31", "python"), ("curl/8.5.0", "curl"), ("node", "node"),
    (None, "none"), ("", "none"), ("Wget/1.21", "other")])
def test_the_client_is_named_by_its_kind_never_by_its_user_agent_string(ua, kind):
    assert sourcelog.ua_class(ua) == kind


@pytest.mark.parametrize("addr, kind", [("127.0.0.1", "loopback"), ("127.0.1.1", "loopback"), ("::1", "loopback"),
                                        ("::ffff:127.0.0.1", "loopback"), ("192.168.1.7", "lan"), ("10.1.2.3", "lan"),
                                        ("172.20.0.5", "lan"), ("8.8.8.8", "other"), ("not an ip", "other"), (None, "none")])
def test_the_peer_is_named_by_its_kind_never_by_its_address(addr, kind):
    assert sourcelog.peer_class(addr) == kind


def test_a_line_holds_the_source_and_only_the_named_fields_of_the_request():
    e = sourcelog.entry("/api/signal", {"item": "project:safety", "op": "open", "before": None, "text": "his words", "ordered": "x"},
                        {"X-AFOS-Page": "k3x9a0bq", "X-AFOS-Desk": "d-7d7a5f6f", "User-Agent": "HeadlessChrome/1"}, "127.0.0.1", "default")
    ts = e.pop("ts")
    assert isinstance(ts, float)
    assert e == {"path": "/api/signal", "page": "k3x9a0bq", "desk_page": "d-7d7a5f6f", "desk_server": "default", "peer": "loopback",
                 "ua": "headless", "item": "project:safety", "op": "open"}, e   # no "text", no "ordered": nothing beyond events.jsonl
    e = sourcelog.entry("/api/desktops/tabs", {"tabs": ["media", "x" * 500] + ["t"] * 50, "active": "media"}, {}, "192.168.1.7", "default")
    assert e["page"] is None and e["desk_page"] is None and e["ua"] == "none" and e["peer"] == "lan"
    assert len(e["tabs"]) == sourcelog.LIST_MAX and len(e["tabs"][1]) == sourcelog.TEXT_MAX and e["active"] == "media"
    assert sourcelog.entry("/api/signal", ["not", "a", "dict"], {}, "127.0.0.1", "default")["path"] == "/api/signal"


def test_which_requests_are_recorded_the_opens_signals_and_desktop_verbs():
    rec = sourcelog.recorded
    for p, b in (("/api/signal", {"op": "grow"}), ("/api/open", {}), ("/api/answer", {}), ("/api/launch", {}), ("/api/fs-open", {}),
                 ("/api/open-url", {}), ("/api/web", {"op": "go"}), ("/api/desktops/switch", {}), ("/api/desktops/tabs", {}),
                 ("/api/dock", {"op": "open"}), ("/api/office", {"op": "open"}), ("/api/office", {"op": "new"}),
                 ("/api/opens", {"op": "request"}), ("/api/opens", {"op": "take"}), ("/api/chatw", {"op": "tabs"})):
        assert rec(p, b), (p, b)
    for p, b in (("/api/dock", {"op": "geo"}), ("/api/office", {"op": "hide"}), ("/api/chatw", {"op": "view"}), ("/api/chat", {}),
                 ("/api/session/x/send", {}), ("/api/layout", {}), ("/api/dock", "x")):
        assert not rec(p, b), (p, b)


def test_the_log_is_bounded_one_rotated_file_beside_it(tmp_path):
    log = sourcelog.Log(str(tmp_path), cap=2000)
    for i in range(200):
        log.write({"ts": float(i), "path": "/api/signal", "item": f"project:p{i}"})
    cur, old = tmp_path / sourcelog.FILE, tmp_path / (sourcelog.FILE + ".1")
    assert cur.exists() and old.exists()
    assert cur.stat().st_size <= 2000 + 200 and old.stat().st_size <= 2000 + 200, (cur.stat().st_size, old.stat().st_size)
    last = [json.loads(x) for x in cur.read_text().splitlines()]
    assert last[-1]["item"] == "project:p199"   # the newest is always in the current file
    assert len(list(tmp_path.iterdir())) == 2, "never a third file"
    sourcelog.Log(str(tmp_path / "missing" / "dir")).write({"x": 1})   # a log that cannot be written never breaks a click


@pytest.fixture
def two(tmp_path, monkeypatch):
    """The test desk with a second desktop; the server back on the default (Mixed) one."""
    base, app, httpd = serve(tmp_path, monkeypatch)
    sid = _post(base, "/api/desktops/fork", {"name": "Second", "icon": "star"})["id"]
    _post(base, "/api/desktops/switch", {"id": "default"})
    yield base, app, sid, str(tmp_path / "state")
    httpd.shutdown()


def _post(base, path, obj, page=None, desk=None):
    import urllib.error
    import urllib.request
    h = {"Content-Type": "application/json", **({"X-AFOS-Page": page} if page else {}), **({"X-AFOS-Desk": desk} if desk else {})}
    req = urllib.request.Request(base + path, data=json.dumps(obj).encode(), headers=h)
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return json.loads(r.read())
    except urllib.error.HTTPError as e:
        return json.loads(e.read())


def _events(state, did):
    try:
        with open(os.path.join(state, "desktops", did, "events.jsonl"), encoding="utf-8") as fh:
            return [json.loads(x)["item"] for x in fh if x.strip()]
    except OSError:
        return []


def _sources(state):
    with open(os.path.join(state, sourcelog.FILE), encoding="utf-8") as fh:
        return [json.loads(x) for x in fh if x.strip()]


def test_an_open_from_a_page_on_another_desktop_lands_on_that_desktop_and_names_its_source(two):
    base, _, sid, state = two
    assert _get(base + "/api/state")["desktops"]["active"] == "default"
    before, mine = _events(state, "default"), _events(state, sid)   # the fork carried Mixed's use along
    _post(base, "/api/signal", {"item": "project:life", "op": "open"}, page="pageB01", desk=sid)
    assert _events(state, sid) == mine + ["project:life"], "the click was made on Second's view"
    assert _events(state, "default") == before, "never on the desktop another page switched the server to"
    line = _sources(state)[-1]
    line.pop("ts")
    assert line == {"path": "/api/signal", "page": "pageB01", "desk_page": sid, "desk_server": "default", "peer": "loopback",
                    "ua": "python", "item": "project:life", "op": "open"}, line
    _post(base, "/api/open", {"id": "doc:nope"}, page="pageB01", desk=sid)   # a document's open is recorded too (refused here)
    assert _sources(state)[-1]["path"] == "/api/open" and _sources(state)[-1]["id"] == "doc:nope"


def test_without_the_page_headers_an_open_lands_on_the_active_desktop_as_before(two):
    base, _, sid, state = two
    mine = _events(state, sid)
    _post(base, "/api/signal", {"item": "project:life", "op": "open"})
    _post(base, "/api/signal", {"item": "project:alpha", "op": "open"}, page="p1", desk="d-gone0000")   # a desktop deleted meanwhile
    assert _events(state, "default")[-2:] == ["project:life", "project:alpha"] and _events(state, sid) == mine
    assert _sources(state)[-2]["page"] is None and _sources(state)[-2]["desk_page"] is None


def test_a_pages_tab_list_is_saved_on_the_desktop_it_shows(two):
    base, _, sid, state = two
    assert _post(base, "/api/desktops/tabs", {"tabs": ["alpha"], "active": "alpha"}) == {"ok": True}   # no header: the active one
    assert _post(base, "/api/desktops/tabs", {"tabs": ["life", "lab"], "active": "life"}, page="pageB01", desk=sid) == {"ok": True}
    idx = json.load(open(os.path.join(state, "desktops.json")))["desktops"]
    assert idx["default"]["tabs"] == ["alpha"] and idx[sid]["tabs"] == ["life", "lab"] and idx[sid]["active_tab"] == "life", idx
    r = _post(base, "/api/desktops/tabs", {"tabs": ["work"], "active": None}, page="pageB01", desk="d-gone0000")
    assert r["ok"] is False, "a desktop deleted meanwhile: refused, never written onto the active one"
    assert json.load(open(os.path.join(state, "desktops.json")))["desktops"]["default"]["tabs"] == ["alpha"]
    sw = _post(base, "/api/desktops/switch", {"id": sid}, page="pageA01", desk="default")
    assert sw == {"ok": True}
    line = _sources(state)[-1]
    assert (line["path"], line["page"], line["id"], line["desk_page"], line["desk_server"]) == ("/api/desktops/switch", "pageA01", sid, "default", "default"), line
