"""aos/origins.py (CFG-1302 S1, design §4 code finding): the ONE table of the origins an AFOS page may come from and the Host
headers this server answers — the four hard-coded `http://127.0.0.1:{port}` checks (the DNS-rebinding guard, the attach and
logo uploads, the hands' resume and the extension's afos_origins, the Website widget's frame test) read it instead. Default:
the loopback triple on the bound port, exactly as before; AOS_ORIGINS / --origins adds more (the Z8's public name later, S4);
anything that is not a bare http(s) origin is dropped."""
import json
import os
import threading
import urllib.error
import urllib.request

import server
from aos import hands, origins


def test_default_is_the_loopback_triple_on_the_port():
    o = origins.Origins(8431)
    assert o.origins == ("http://127.0.0.1:8431", "http://localhost:8431", "http://[::1]:8431")
    assert o.hosts == ("127.0.0.1:8431", "localhost:8431", "[::1]:8431")
    assert o.hands_origins == ("http://127.0.0.1:8431", "http://localhost:8431"), "what the extension marks AFOS pages by, as before"
    for h in ("127.0.0.1:8431", "localhost:8431", "LOCALHOST:8431", "[::1]:8431"):
        assert o.host_ok(h), h
    for h in (None, "", "127.0.0.1", "127.0.0.1:8432", "evil.example:8431", "127.0.0.1:8431.evil.example", "localhost:8431 "):
        assert not o.host_ok(h), h
    assert o.origin_ok(None) and o.origin_ok("") , "no Origin header (a same-origin GET, curl): allowed where the header is optional"
    assert not o.origin_ok(None, required=True) and not o.origin_ok("", required=True)
    assert o.origin_ok("http://127.0.0.1:8431") and o.origin_ok("http://localhost:8431") and o.origin_ok("http://[::1]:8431")
    for bad in ("null", "http://127.0.0.1:8432", "https://127.0.0.1:8431", "http://evil.example", "http://127.0.0.1:8431/", "chrome-extension://abc"):
        assert not o.origin_ok(bad), bad


def test_extra_origins_from_config_join_the_table_and_junk_is_dropped():
    o = origins.Origins(8431, "https://afos.example.org, http://10.0.0.7:8431 HTTPS://Afos.Example:8441")
    assert o.origins[3:] == ("https://afos.example.org", "http://10.0.0.7:8431", "https://afos.example:8441"), "lower-cased, in the given order, after the loopback triple"
    assert o.hosts[3:] == ("afos.example.org", "10.0.0.7:8431", "afos.example:8441")
    assert o.host_ok("afos.example.org") and o.host_ok("AFOS.EXAMPLE.ORG") and o.origin_ok("https://afos.example.org")
    assert not o.host_ok("afos.example.org:8441") and not o.origin_ok("http://afos.example.org"), "the scheme and the port are part of the origin"
    assert o.hands_origins[-1] == "https://afos.example:8441"
    junk = origins.Origins(8431, "ftp://x, http://, https://a/path, https://u:p@a, http://127.0.0.1:8431, not an origin, https://[::1]:8441")
    assert junk.origins == ("http://127.0.0.1:8431", "http://localhost:8431", "http://[::1]:8431", "https://[::1]:8441"), "a duplicate is one, a path / userinfo / another scheme is dropped"
    assert origins.parse_extra("") == () and origins.parse_extra(None) == ()


def test_server_host_ok_reads_the_table():
    assert server.host_ok("127.0.0.1:8431", 8431) and not server.host_ok("afos.example:8431", 8431)
    assert server.host_ok("afos.example:8431", 8431, origins.Origins(8431, "http://afos.example:8431"))
    assert server.config_from_args(["--port", "0", "--origins", "https://afos.example"]).origins == "https://afos.example"


def test_hands_page_ok_and_the_extensions_afos_origins_follow_the_table(tmp_path):
    from aos import handspolicy
    h = hands.Hands(str(tmp_path / "hands"), handspolicy.default_path(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
    extra = origins.Origins(8431, "https://afos.example")
    hdr = {"Origin": "https://afos.example", "Sec-Fetch-Site": "same-origin"}
    assert h.page_ok(hdr, 8431) is not None, "without the table: the loopback triple only, as before"
    assert h.page_ok(hdr, 8431, extra) is None
    assert h.page_ok({"Origin": "http://127.0.0.1:8431", "Sec-Fetch-Site": "same-origin"}, 8431, extra) is None
    assert h.page_ok({"Origin": "http://evil.example", "Sec-Fetch-Site": "same-origin"}, 8431, extra) is not None
    assert hands.afos_origins(8431) == ["http://127.0.0.1:8431", "http://localhost:8431"]
    assert hands.afos_origins(8431, extra) == ["http://127.0.0.1:8431", "http://localhost:8431", "https://afos.example"]


def _server(tmp_path, extra=""):
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "dms" / "catalogs").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n|---|---|---|---|---|---|---|---|---|\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n\n| # | Name | Relation | Relationship | Notes |\n|---|---|---|---|---|\n")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        model_url="http://127.0.0.1:9", brain="openai", origins=extra)
    httpd = server.make_server(cfg)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    return httpd, httpd.server_address[1]


def _req(port, path, host=None, origin=None, method="GET", data=None, ctype="application/json", extra=()):
    req = urllib.request.Request(f"http://127.0.0.1:{port}{path}", data=data, method=method)
    if host:
        req.add_header("Host", host)
    if origin:
        req.add_header("Origin", origin)
    if data is not None:
        req.add_header("Content-Type", ctype)
    for k, v in extra:
        req.add_header(k, v)
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"{}")


def test_the_live_checks_read_the_configured_table(tmp_path):
    httpd, port = _server(tmp_path, "http://afos.example:8431")
    try:
        assert _req(port, "/api/state", host="evil.example:" + str(port))[0] == 403, "the DNS-rebinding guard stays"
        assert _req(port, "/api/state", host="afos.example:8431")[0] == 200, "a configured host is answered"
        assert _req(port, "/api/state")[0] == 200
        # the uploads: a foreign Origin is refused, a configured one is taken (then the type check speaks)
        s, b = _req(port, "/api/attach", origin="http://evil.example", method="POST", data=b"x", ctype="application/octet-stream", extra=(("X-File-Name", "a.txt"),))
        assert s == 403 and b["error"] == "foreign origin"
        s, b = _req(port, "/api/attach", origin="http://afos.example:8431", method="POST", data=b"x", ctype="application/octet-stream", extra=(("X-File-Name", "a.txt"),))
        assert s == 200, b
        s, b = _req(port, "/api/logo/upload", origin="http://evil.example", method="POST", data=b"x", ctype="image/png")
        assert s == 403
        s, b = _req(port, "/api/logo/upload", origin="http://afos.example:8431", method="POST", data=b"x", ctype="image/png")
        assert s != 403, "the origin passed; the bytes decide"
        # the Website widget's frame test knows the configured origin too
        s, b = _req(port, "/api/site", method="POST", data=json.dumps({"url": "http://127.0.0.1:9/"}).encode())
        assert s == 200
    finally:
        httpd.shutdown()
