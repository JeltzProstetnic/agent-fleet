"""Website widgets (UN-094, CFG-1230; the DEV ~22:2x "i need embedded websites asap, i need an additional widget for home
assistant", Q-WEB-WIDGET "Many, each with its own address"): what the user types becomes an address or a Google search,
each widget remembers its own address and its own way back, a site that refuses to be framed is found by its headers and
opened in Chrome at most once per address, and every address a widget opens is logged (UN-110) — never its content.
The public AFOS searches google.com and has no Home Assistant address until an installation sets one (Q-1327-17); the
tests that need the preset set a fixture address. Everything runs offline: the sites are local fixture servers."""
import base64
import json
import os
import socket
import threading
import types
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pytest

import server
from aos import desktops, layout, overlay, websites

S = websites.DEFAULTS
AFOS = {"http://127.0.0.1:8431", "http://localhost:8431"}
PNG = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")
HA = "http://10.0.0.5:8123"   # a fixture installation's Home Assistant (its overlay's "web" ha_url; the public AFOS has none)
HA_OVERLAY = {"web": {"ha_url": HA}}


@pytest.fixture
def ha():
    """An installation that has set its Home Assistant's address: the preset is known from then on (Q-1327-17)."""
    overlay.use(HA_OVERLAY)   # tests/conftest.py puts the public AFOS back after the test
    return HA


# ---- what the user types (Q-1230: words that are not an address search Google; Q-1327-17: google.com by default) ----
@pytest.mark.parametrize("text, url", [
    ("https://example.org/x?a=1", "https://example.org/x?a=1"),
    ("HTTP://example.org", "http://example.org"),
    ("http://10.0.0.5:8123", "http://10.0.0.5:8123"),
    ("example.org", "https://example.org"),
    ("  orf.at/news  ", "https://orf.at/news"),
    ("homeassistant.local", "https://homeassistant.local"),
    ("müller.de", "https://müller.de"),
    ("10.0.0.5", "http://10.0.0.5"),          # an IP: http
    ("10.0.0.5:8123", "http://10.0.0.5:8123"),
    ("localhost", "http://localhost"),                     # localhost: http
    ("localhost:8123/lovelace/0", "http://localhost:8123/lovelace/0"),
    ("nuc:8123", "http://nuc:8123"),                       # a host with a port: http
    ("[::1]:8123", "http://[::1]:8123"),
])
def test_an_address_gets_a_sensible_scheme(text, url):
    assert websites.normalize(text, S) == (url, "typed")


@pytest.mark.parametrize("text, q", [
    ("wetter morgen", "wetter+morgen"),
    ("weather", "weather"),                 # one word without a dot is a search, as in Chrome
    ("1.5", "1.5"),
    ("c++ templates", "c%2B%2B+templates"),
    ("javascript:alert(1)", "javascript%3Aalert%281%29"),   # never anything but http(s) into a frame
    ("file:///etc/passwd", "file%3A%2F%2F%2Fetc%2Fpasswd"),
    ("ftp://example.org", "ftp%3A%2F%2Fexample.org"),
    ("foo@bar.com", "foo%40bar.com"),
    ("https://exa mple.org", "https%3A%2F%2Fexa+mple.org"),
    ("http://", "http%3A%2F%2F"),
])
def test_words_that_are_not_an_address_search_google(text, q):
    url, how = websites.normalize(text, S)
    assert (url, how) == ("https://www.google.com/search?q=" + q, "searched")


def test_nothing_typed_is_the_start_page_and_the_settings_are_stored_with_google_as_default():
    assert S == websites.defaults() == {"start": "https://www.google.com/", "search": "https://www.google.com/search?q={q}"}
    assert websites.normalize("   ", S) == ("https://www.google.com/", "typed")
    own = websites.settings({"start": "https://duckduckgo.com/", "search": "https://duckduckgo.com/?q={q}"})
    assert websites.normalize("a b", own) == ("https://duckduckgo.com/?q=a+b", "searched")
    # anything broken keeps the default, part by part
    assert websites.settings({"start": "javascript:x", "search": "https://x.org/?s=no-placeholder"}) == S
    assert websites.settings(None) == S and websites.settings({"start": "https://a.org/"})["search"] == S["search"]


def test_only_plain_http_and_https_addresses_are_valid():
    assert websites.valid_url("https://example.org") and websites.valid_url("http://10.0.0.5:8123")
    for bad in ("javascript:alert(1)", "file:///etc/passwd", "https://", "https://a b.org", "http://x.org/\n", "data:text/html,x",
                "https://x.org/" + "a" * 3000, None, 7):
        assert not websites.valid_url(bad), bad


# ---- Home Assistant is a preset only once its address is set (Q-1230 6, Q-1327-17) ----
def test_without_a_home_assistant_address_there_is_no_preset_and_none_is_made():
    assert websites.presets() == {}
    assert websites.add({}, "ha", s=S) == ({}, None)


def test_with_an_address_set_home_assistant_is_the_preset(ha):
    assert websites.presets() == {"ha": {"name": "Home Assistant", "url": HA}}
    learned, w = websites.add({}, "ha", s=S)
    assert websites.view(learned)[w] == {"url": HA, "preset": "ha", "back": 0, "opened": None}


# ---- each widget: its own address, its own way back (Q-1230: "back must go back in THIS widget only") ----
def test_every_pick_is_a_new_widget_with_its_own_address_and_way_back(ha):
    l1, a = websites.add({}, None, s=S)
    l2, b = websites.add(l1, "ha", s=S)
    assert (a, b) == ("web-1", "web-2")
    v = websites.view(l2)
    assert v["web-1"]["url"] == "https://www.google.com/" and v["web-1"]["preset"] is None
    assert v["web-2"]["url"] == HA and v["web-2"]["preset"] == "ha"
    ok, l3 = websites.go(l2, "web-1", "https://orf.at")
    ok2, l4 = websites.go(l3, "web-1", "https://example.org")
    assert ok and ok2 and websites.view(l4)["web-1"]["back"] == 2 and websites.view(l4)["web-2"]["back"] == 0
    ok, l5 = websites.back(l4, "web-1")
    assert ok and websites.view(l5)["web-1"]["url"] == "https://orf.at" and websites.view(l5)["web-2"]["url"] == HA
    assert websites.back(l5, "web-2") == (False, l5)    # nothing to go back to in that one
    assert websites.go(l5, "web-9", "https://x.org")[0] is False and websites.go(l5, "web-1", "javascript:x")[0] is False


def test_the_way_back_is_capped_and_a_new_address_may_open_chrome_once_more():
    learned, w = websites.add({}, None, s=S)
    learned = websites.mark_opened(learned, w, "https://www.google.com/")
    assert websites.view(learned)[w]["opened"] == "https://www.google.com/"
    for i in range(30):
        learned = websites.go(learned, w, f"https://example.org/{i}")[1]
    assert websites.view(learned)[w]["back"] == websites.BACK_MAX and websites.view(learned)[w]["opened"] is None


def test_at_most_twelve_website_widgets_on_a_desktop():
    learned = {}
    for _ in range(websites.MAX_WEB):
        learned, w = websites.add(learned, None, s=S)
        assert w
    assert websites.add(learned, None, s=S) == (learned, None)


# ---- the picker, × and Reset layout, in Columns and in the mosaic (Q-1230 9) ----
def test_the_picker_puts_a_new_website_widget_in_the_empty_widgets_place_in_columns():
    learned, eid = layout.add_empty({"__mode__": "columns", "__heights__": {}})
    learned = dict(learned, __heights__={eid: 0.7})
    learned, w = websites.add(learned, None, s=S)
    ok, out = layout.fill_widget(learned, {"id": eid, "key": w, "order": ["projects", eid, "people"], "side": "right"},
                                 server.AREA_BASE, "d-1")
    assert ok and out["__order__"] == ["projects", w, "people"] and out["__side__"][w] == "right"
    assert out["__heights__"] == {w: 0.7} and out["__empty__"] == []


def test_the_picker_puts_a_new_website_widget_in_the_empty_widgets_cell_in_the_mosaic(ha):
    learned, eid = layout.add_empty({})
    learned = dict(learned, __mosaic__={"order": ["chat", eid], "ratios": {eid: 1.5}, "hover": {}})
    learned, w = websites.add(learned, "ha", s=S)
    ok, out = layout.fill_widget(learned, {"id": eid, "key": w, "order": ["chat", eid]}, server.AREA_BASE)
    assert ok and out["__mosaic__"]["order"] == ["chat", w] and out["__mosaic__"]["ratios"] == {w: 1.5}


def test_x_on_a_website_widget_forgets_it_and_leaves_an_empty_widget_in_its_place():
    learned, w = websites.add({"__mode__": "columns"}, None, s=S)
    learned = dict(learned, __order__=["projects", w], __side__={w: "left"}, __heights__={w: 1.2}, **{"area:" + w: 1.3})
    ok, out, eid = layout.close_widget(learned, {"key": w, "order": ["projects", w], "side": "left"}, server.AREA_BASE, "d-1")
    assert ok and eid == "empty-1" and w not in websites.view(out) and "area:" + w not in out
    assert out["__order__"] == ["projects", eid] and out["__side__"] == {eid: "left"} and out["__heights__"] == {eid: 1.2}
    assert "area:" + w not in out.get("__hidden__", [])   # gone, not hidden: the picker makes new ones
    # in the mosaic: its cell with its shape
    learned, w = websites.add({}, None, s=S)
    learned = dict(learned, __mosaic__={"order": ["chat", w], "ratios": {w: 1.33}, "hover": {}})
    ok, out, eid = layout.close_widget(learned, {"key": w, "order": ["chat", w]}, server.AREA_BASE)
    assert ok and out["__mosaic__"]["order"] == ["chat", eid] and out["__mosaic__"]["ratios"] == {eid: 1.33}


def test_website_widgets_are_widgets_the_layout_knows():
    learned, w = websites.add({}, None, s=S)
    assert w in layout.widgets(server.AREA_BASE, learned)
    ok, out = layout.apply(learned, {"order": ["people", w], "sides": {w: "left"}, "heights": {w: 2.0}}, server.AREA_BASE)
    assert ok and out["__side__"] == {w: "left"}
    ok, out = layout.apply_mosaic(learned, {"order": ["chat", w], "ratios": {w: 1.4}}, server.AREA_BASE)
    assert ok and out["__mosaic__"]["ratios"] == {w: 1.4}
    assert layout.apply(learned, {"order": ["people", "web-7"]}, server.AREA_BASE) == (False, learned)


def test_a_website_widget_copied_onto_another_desktop_is_a_new_one_there_with_the_same_address(ha):
    src, w = websites.add({}, "ha", s=S)
    src = websites.go(src, w, HA + "/lovelace/1")[1]
    src = dict(src, __side__={w: "left"})
    dst, have = websites.add({}, None, s=S)
    out = desktops.copy_widget(src, dst, w)
    v = websites.view(out)
    assert set(v) == {have, "web-2"} and v["web-2"]["url"] == HA + "/lovelace/1" and v["web-2"]["preset"] == "ha"
    assert out["__side__"] == {"web-2": "left"} and v["web-2"]["back"] == 0


# ---- can it show inside AFOS? (Q-1230 7: the headers, when the AFOS frames extension is off) ----
@pytest.mark.parametrize("headers, verdict", [
    ([], "ok"),
    ([("X-Frame-Options", "DENY")], "refused"),
    ([("X-Frame-Options", "sameorigin")], "refused"),
    ([("X-Frame-Options", "ALLOWALL")], "ok"),                                   # Chrome ignores what it does not know
    ([("Content-Security-Policy", "frame-ancestors 'none'")], "refused"),
    ([("Content-Security-Policy", "default-src 'self'; frame-ancestors 'self'")], "refused"),
    ([("Content-Security-Policy", "frame-ancestors https://example.org")], "refused"),
    ([("Content-Security-Policy", "frame-ancestors 127.0.0.1:8431")], "refused"),   # no scheme: the site's own (https)
    ([("Content-Security-Policy", "frame-ancestors *")], "ok"),
    ([("Content-Security-Policy", "frame-ancestors http:")], "ok"),
    ([("Content-Security-Policy", "frame-ancestors http://127.0.0.1:*")], "ok"),
    ([("Content-Security-Policy", "frame-ancestors http://localhost:8431")], "ok"),
    ([("Content-Security-Policy", "frame-ancestors *"), ("X-Frame-Options", "DENY")], "ok"),   # CSP wins over XFO
    ([("Content-Security-Policy", "frame-ancestors *"), ("Content-Security-Policy", "frame-ancestors 'none'")], "refused"),
    ([("Content-Security-Policy-Report-Only", "frame-ancestors 'none'")], "ok"),
    ([("Content-Security-Policy", "script-src 'self'"), ("X-Frame-Options", "SAMEORIGIN")], "refused"),
])
def test_the_frame_verdict_reads_x_frame_options_and_frame_ancestors(headers, verdict):
    v, why = websites.frame_verdict(headers, AFOS, "https")
    assert v == verdict, why
    assert (why == "") == (verdict == "ok")


def test_a_scheme_less_source_matches_an_http_site():
    assert websites.frame_verdict([("Content-Security-Policy", "frame-ancestors 127.0.0.1:8431")], AFOS, "http")[0] == "ok"


def test_the_title_and_the_icon_come_from_the_page_head():
    page = ("<html><head><meta charset=utf-8><TITLE>\n  Home &amp; Garden \n</TITLE>"
            "<link rel=apple-touch-icon href=/big.png><link rel='shortcut icon' href='/static/icons/favicon.ico'></head>")
    assert websites.page_info(page, "http://10.0.0.5:8123/lovelace") == {
        "title": "Home & Garden", "icon": "http://10.0.0.5:8123/static/icons/favicon.ico"}
    assert websites.page_info("<title></title><link rel=apple-touch-icon href=t.png>", "https://a.org/x/") == {
        "title": None, "icon": "https://a.org/x/t.png"}
    assert websites.page_info("no head at all", "https://a.org/deep/page") == {"title": None, "icon": "https://a.org/favicon.ico"}


class _Site(BaseHTTPRequestHandler):
    hits = []

    def log_message(self, *a):
        pass

    def do_GET(self):
        _Site.hits.append(self.path)
        if self.path == "/redir":
            self.send_response(302)
            self.send_header("Location", "/deny")
            self.end_headers()
            return
        if self.path.endswith(".png"):
            body = PNG if self.path != "/huge.png" else PNG + b"\0" * 300_000
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.end_headers()
            self.wfile.write(body)
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        if self.path == "/deny":
            self.send_header("X-Frame-Options", "DENY")
        self.end_headers()
        icon = "/huge.png" if self.path == "/huge" else "/i.png"
        self.wfile.write(f"<title>Fixture {self.path}</title><link rel=icon href={icon}><p>secret page content</p>".encode())


@pytest.fixture
def site():
    httpd = ThreadingHTTPServer(("127.0.0.1", 0), _Site)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    _Site.hits.clear()
    yield f"http://127.0.0.1:{httpd.server_address[1]}"
    httpd.shutdown()


def _dead_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


def test_a_site_is_checked_once_and_answers_title_icon_and_whether_it_can_show(site):
    sites = websites.Sites()
    a = sites.info(site + "/deny", AFOS)
    assert a["frame"] == "refused" and "X-Frame-Options" in a["why"] and a["title"] == "Fixture /deny"
    assert a["icon"] == "data:image/png;base64," + base64.b64encode(PNG).decode()
    b = sites.info(site + "/ok", AFOS)
    assert b["frame"] == "ok" and b["title"] == "Fixture /ok"
    n = len(_Site.hits)
    assert sites.info(site + "/deny", AFOS) == a and len(_Site.hits) == n      # cached
    assert sites.info(site + "/deny", AFOS, fresh=True)["frame"] == "refused" and len(_Site.hits) > n   # ⟳ asks again
    r = sites.info(site + "/redir", AFOS)
    assert r["final"] == site + "/deny" and r["frame"] == "refused"           # the verdict of where it lands
    assert sites.info(site + "/huge", AFOS)["icon"] is None                   # an icon too large is left out
    assert set(a) == {"url", "final", "title", "icon", "frame", "why"} and "secret" not in json.dumps(a)


def test_a_site_that_does_not_answer_is_unreachable_and_nothing_else_is_fetched():
    sites = websites.Sites()
    r = sites.info(f"http://127.0.0.1:{_dead_port()}/", AFOS)
    assert r["frame"] == "unreachable" and r["title"] is None and r["icon"] is None and r["why"]
    assert sites.info("javascript:alert(1)", AFOS)["frame"] == "unreachable"


# ---- open in Chrome: the platform's own way, only http(s) (Q-1230: "Windows: Chrome, not Edge; KDE: xdg-open") ----
def test_open_in_chrome_per_platform():
    url = "https://example.org/a?b=c&d='e'f\"g`h$(x)"
    win = websites.open_command(url, "windows")
    assert win[:3] == ["powershell.exe", "-NoProfile", "-Command"]
    # Chrome first (Q-1230); CFG-1444: a corporate device whose policy removed Chrome opens it in Edge instead of failing
    u = "'https://example.org/a?b=c&d=%27e%27f%22g%60h$(x)'"
    assert win[3] == (f"try {{ Start-Process -FilePath 'chrome.exe' -ArgumentList {u} -ErrorAction Stop }} "
                      f"catch {{ Start-Process -FilePath 'msedge.exe' -ArgumentList {u} }}")
    assert win[3].count("'") == 8                                           # nothing breaks out of the quotes
    assert websites.open_command(url, "kde") == ["xdg-open", "https://example.org/a?b=c&d=%27e%27f%22g%60h$(x)"]
    assert websites.open_command("https://a.org/x y", "windows") is None    # a raw space is no address
    assert websites.open_command(url, "linux")[0] == "xdg-open"
    assert websites.open_command(url, "") is None and websites.open_command("file:///etc/passwd", "windows") is None
    ran = []
    assert websites.Opener("kde", runner=lambda argv: ran.append(argv) or True).open("https://a.org") is True
    assert ran == [["xdg-open", "https://a.org"]]
    assert websites.Opener("", runner=lambda argv: ran.append(argv) or True).open("https://a.org") is False and len(ran) == 1


# ---- through the server ----
def _serve(tmp_path, monkeypatch, ov=None, **extra):
    """A test server; ov = the installation overlay it runs with (e.g. HA_OVERLAY), else the public AFOS."""
    if ov is not None:
        monkeypatch.setattr(overlay, "load", lambda: dict(ov))
        extra["owner"] = True
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True, exist_ok=True)
    (fleet / "setup" / "config").mkdir(parents=True, exist_ok=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path |\n|---|---|---|---|\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        model_url="http://127.0.0.1:9", brain="openai", **extra)
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    opened = []
    monkeypatch.setattr(app, "opener", types.SimpleNamespace(open=lambda url: opened.append(url) or True))
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    return httpd, f"http://127.0.0.1:{httpd.server_address[1]}", app, opened


def _post(url, obj):
    req = urllib.request.Request(url, data=json.dumps(obj).encode(), headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return json.loads(r.read())
    except urllib.error.HTTPError as e:   # a refusal answers 400 with its reason
        return json.loads(e.read())


def _state(base):
    with urllib.request.urlopen(base + "/api/state", timeout=10) as r:
        return json.loads(r.read())


def _pick(base, key):
    """The picker in a new empty widget, as the page posts it: the sequence (mosaic) or the order and a column (Columns)."""
    eid = _post(base + "/api/empty", {"op": "add"})["id"]
    order = [k for k in _state(base)["web"]["widgets"]] + [eid]
    return _post(base + "/api/widget", {"op": "fill", "id": eid, "key": key, "order": order, "side": "right"})


def test_the_public_afos_offers_no_home_assistant_until_its_address_is_set(tmp_path, monkeypatch):
    httpd, base, app, _ = _serve(tmp_path, monkeypatch)
    try:
        st = _state(base)
        assert st["web"]["start"] == "https://www.google.com/" and st["web"]["presets"] == {}
        r = _pick(base, "web:ha")
        assert r["ok"] is False and _state(base)["web"]["widgets"] == {}
        assert r["error"] == "no Home Assistant address is set yet", "the refusal says why, not 'enough widgets'"
    finally:
        httpd.shutdown()


def test_the_picker_makes_website_and_home_assistant_widgets_and_they_survive_a_restart(tmp_path, monkeypatch):
    httpd, base, app, _ = _serve(tmp_path, monkeypatch, HA_OVERLAY)
    try:
        a, b = _pick(base, "web"), _pick(base, "web:ha")
        assert a == {"ok": True, "key": "web-1"} and b == {"ok": True, "key": "web-2"}
        st = _state(base)
        assert st["web"]["start"] == "https://www.google.com/" and st["web"]["presets"]["ha"] == {
            "name": "Home Assistant", "url": HA}
        assert st["web"]["widgets"]["web-1"]["url"] == "https://www.google.com/" and st["web"]["widgets"]["web-2"]["preset"] == "ha"
        assert {"web-1", "web-2"} <= set(st["areas"]) and st["layout"]["mosaic"]["order"] == ["web-1", "web-2"]
        assert st["layout"]["empty"] == []
        assert _post(base + "/api/web", {"op": "go", "id": "web-1", "text": "orf.at"}) == {"ok": True, "url": "https://orf.at", "how": "typed"}
    finally:
        httpd.shutdown()
    httpd, base, app, _ = _serve(tmp_path, monkeypatch, HA_OVERLAY)   # the same state dir: a restart
    try:
        w = _state(base)["web"]["widgets"]
        assert w["web-1"]["url"] == "https://orf.at" and w["web-1"]["back"] == 1 and w["web-2"]["url"] == HA
        # Reset layout forgets their places, not the widgets and their addresses
        _post(base + "/api/reset-layout", {})
        st = _state(base)
        assert set(st["web"]["widgets"]) == {"web-1", "web-2"} and st["layout"]["mosaic"]["order"] == []
        # × closes one for good; an empty widget keeps its place
        r = _post(base + "/api/widget", {"op": "close", "key": "web-1", "order": ["web-1", "web-2"]})
        st = _state(base)
        assert r == {"ok": True, "id": "empty-1"} and set(st["web"]["widgets"]) == {"web-2"} and st["layout"]["mosaic"]["order"] == ["empty-1", "web-2"]
    finally:
        httpd.shutdown()


def test_each_desktop_has_its_own_website_widgets(tmp_path, monkeypatch):
    httpd, base, app, _ = _serve(tmp_path, monkeypatch, HA_OVERLAY)
    try:
        _pick(base, "web:ha")
        new = _post(base + "/api/desktops/fork", {"name": "Second", "icon": "home"})["id"]   # a copy brings its widgets along
        assert set(_state(base)["web"]["widgets"]) == {"web-1"}
        _pick(base, "web")
        assert set(_state(base)["web"]["widgets"]) == {"web-1", "web-2"}
        _post(base + "/api/desktops/switch", {"id": "default"})
        assert set(_state(base)["web"]["widgets"]) == {"web-1"} and new
    finally:
        httpd.shutdown()


def test_the_search_settings_can_be_changed_and_are_checked(tmp_path, monkeypatch):
    httpd, base, app, _ = _serve(tmp_path, monkeypatch)
    try:
        assert _post(base + "/api/web/settings", {"search": "no placeholder"})["ok"] is False
        assert _post(base + "/api/web/settings", {"search": "https://duckduckgo.com/?q={q}"}) == {"ok": True}
        _pick(base, "web")
        assert _post(base + "/api/web", {"op": "go", "id": "web-1", "text": "a b"})["url"] == "https://duckduckgo.com/?q=a+b"
        assert _state(base)["web"]["search"] == "https://duckduckgo.com/?q={q}"
    finally:
        httpd.shutdown()


def test_open_url_is_a_host_action_refused_on_a_test_copy(tmp_path, monkeypatch, capsys):
    httpd, base, app, opened = _serve(tmp_path, monkeypatch, host_actions=False)
    try:
        r = _post(base + "/api/open-url", {"url": "https://example.org"})
    finally:
        httpd.shutdown()
    assert "/api/open-url" in server.HOST_ACTIONS
    assert r["ok"] is False and "test copy" in r["error"] and opened == []
    assert "refused on a test copy: /api/open-url" in capsys.readouterr().out


def test_the_automatic_chrome_tab_opens_at_most_once_per_address_entered(tmp_path, monkeypatch):
    httpd, base, app, opened = _serve(tmp_path, monkeypatch, HA_OVERLAY)
    try:
        _pick(base, "web:ha")
        ha = HA
        assert _post(base + "/api/open-url", {"url": ha, "id": "web-1", "auto": True}) == {"ok": True}
        again = _post(base + "/api/open-url", {"url": ha, "id": "web-1", "auto": True})   # a reload, a redraw: never again
        assert again["ok"] is False and opened == [ha]
        assert _state(base)["web"]["widgets"]["web-1"]["opened"] == ha
        assert _post(base + "/api/open-url", {"url": ha, "id": "web-1"}) == {"ok": True}    # ↗ always opens it
        _post(base + "/api/web", {"op": "go", "id": "web-1", "text": ha})                 # entered again: once more
        assert _post(base + "/api/open-url", {"url": ha, "id": "web-1", "auto": True}) == {"ok": True}
        assert opened == [ha, ha, ha]
        for bad in ({"url": "file:///etc/passwd"}, {"url": "javascript:alert(1)"}, {"url": ha, "id": "web-9", "auto": True}):
            assert _post(base + "/api/open-url", bad)["ok"] is False
        assert opened == [ha, ha, ha]
    finally:
        httpd.shutdown()


def test_the_page_tells_the_server_what_chrome_opened_so_a_reload_never_opens_it_again(tmp_path, monkeypatch):
    # where the open itself never reached this server (the tour answers /api/open-url in its own browser), the page's
    # "opened" still keeps the address from opening again after a reload; only the widget's own current address counts
    httpd, base, app, opened = _serve(tmp_path, monkeypatch, HA_OVERLAY, host_actions=False)
    try:
        _pick(base, "web:ha")
        ha = HA
        assert _post(base + "/api/web", {"op": "opened", "id": "web-1", "url": "https://other.org"})["ok"] is False
        assert _state(base)["web"]["widgets"]["web-1"]["opened"] is None
        assert _post(base + "/api/web", {"op": "opened", "id": "web-1", "url": ha}) == {"ok": True}
        assert _state(base)["web"]["widgets"]["web-1"]["opened"] == ha
    finally:
        httpd.shutdown()
    with open(os.path.join(tmp_path, "state", "desktops", "default", "events.jsonl"), encoding="utf-8") as fh:
        assert [json.loads(line)["how"] for line in fh] == ["preset"]   # nothing opened here, so nothing more is logged


def test_every_address_a_website_widget_opens_is_logged_and_nothing_is_read_for_it(tmp_path, monkeypatch):
    """UN-110 (the DEV): website widgets on the desk are LOGGED but never actively read — every address, typed, searched,
    picked, the Home Assistant preset, back, reload, ↗ and the automatic Chrome tab, in the desktop's event log."""
    httpd, base, app, opened = _serve(tmp_path, monkeypatch, HA_OVERLAY)
    fetched = []
    monkeypatch.setattr(app.sites, "info", lambda *a, **k: fetched.append(a) or {})
    monkeypatch.setattr(websites, "fetch", lambda *a, **k: fetched.append(a) or (_ for _ in ()).throw(AssertionError("fetched")))
    try:
        _pick(base, "web")
        _pick(base, "web:ha")
        _post(base + "/api/web", {"op": "go", "id": "web-1", "text": "orf.at"})
        _post(base + "/api/web", {"op": "go", "id": "web-1", "text": "wetter morgen"})
        _post(base + "/api/web", {"op": "back", "id": "web-1"})
        _post(base + "/api/web", {"op": "reload", "id": "web-1"})
        _post(base + "/api/open-url", {"url": "https://orf.at", "id": "web-1"})
        _post(base + "/api/open-url", {"url": HA, "id": "web-2", "auto": True})
        assert _post(base + "/api/web", {"op": "go", "id": "web-9", "text": "x.org"})["ok"] is False   # unknown: nothing logged
    finally:
        httpd.shutdown()
    with open(os.path.join(tmp_path, "state", "desktops", "default", "events.jsonl"), encoding="utf-8") as fh:
        rows = [json.loads(line) for line in fh]
    web = [r for r in rows if r["item"].startswith("web:")]
    assert [(r["widget"], r["how"], r["url"]) for r in web] == [
        ("web-1", "picked", "https://www.google.com/"),
        ("web-2", "preset", HA),
        ("web-1", "typed", "https://orf.at"),
        ("web-1", "searched", "https://www.google.com/search?q=wetter+morgen"),
        ("web-1", "back", "https://orf.at"),
        ("web-1", "reload", "https://orf.at"),
        ("web-1", "browser", "https://orf.at"),
        ("web-2", "auto-browser", HA),
    ]
    assert all(set(r) == {"ts", "item", "widget", "url", "how"} and r["item"] == "web:" + r["widget"] and r["ts"] > 0 for r in web)
    assert fetched == []   # no page was fetched, read or stored for the log
    assert app.events()[-1][1] == "web:web-2"   # the log's own reader still reads it


def test_the_site_check_answers_through_the_server_and_the_probe_page_refuses_framing(tmp_path, monkeypatch, site):
    httpd, base, app, _ = _serve(tmp_path, monkeypatch)
    try:
        r = _post(base + "/api/site", {"url": site + "/deny"})
        assert r["frame"] == "refused" and r["title"] == "Fixture /deny"
        assert _post(base + "/api/site", {"url": "javascript:alert(1)"})["frame"] == "unreachable"
        with urllib.request.urlopen(base + "/api/frame-probe", timeout=10) as p:
            body, xfo, csp = p.read().decode(), p.headers.get("X-Frame-Options"), p.headers.get("Content-Security-Policy")
    finally:
        httpd.shutdown()
    assert 'id="afos-probe"' in body and xfo == "DENY" and "frame-ancestors 'none'" in csp
