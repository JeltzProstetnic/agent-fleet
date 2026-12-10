"""The Website widget in a real headless Chrome, offline (CFG-1230, UN-094; the DEV Q-1230 7: "when a site cannot show inside
the widget, AFOS opens it in a normal tab of <the user's> Chrome automatically ... at most once per address"). A local site refuses
framing (X-Frame-Options DENY + frame-ancestors 'none') and tries to bust out of its frame; it uses localStorage and a
fetch, as Home Assistant does. With the AFOS frames extension it shows inside the widget and works, the AFOS page stays
where it is and a redraw keeps the site's state; without it the widget says so in one line and Chrome is asked to open
the address once — not again after a page reload."""
import json
import os
import shutil
import subprocess
import threading
import types
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pytest

import server

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")

APP = """<title>HA fixture</title><p id=t>loading</p><a id=go href=/next>next</a><script>
window.mark = Math.random();
localStorage.setItem("k", "v");
fetch("/api").then((r) => r.text()).then((a) => { document.getElementById("t").textContent = "app " + localStorage.getItem("k") + " " + a; });
if (top !== self) { try { top.location = self.location.href; } catch (e) { /* the sandbox says no */ } }
</script>"""


class _Site(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):
        body, ctype = (b"ok", "text/plain") if self.path == "/api" else (APP.encode(), "text/html")
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("X-Frame-Options", "DENY")
        self.send_header("Content-Security-Policy", "frame-ancestors 'none'")
        self.end_headers()
        self.wfile.write(body)


def _post(url, obj):
    req = urllib.request.Request(url, data=json.dumps(obj).encode(), headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.loads(r.read())


@pytest.fixture
def desk(tmp_path, monkeypatch):
    site = ThreadingHTTPServer(("127.0.0.1", 0), _Site)
    threading.Thread(target=site.serve_forever, daemon=True).start()
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path |\n|---|---|---|---|\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    nope = tmp_path / "nope.sh"
    nope.write_text("exit 1\n")   # no fleet session is ever asked
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        model_url="http://127.0.0.1:9", brain="openai", fleet_session=str(nope), remote_session=str(nope))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    opened = []
    monkeypatch.setattr(app, "opener", types.SimpleNamespace(open=lambda url: opened.append(url) or True))
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{httpd.server_address[1]}"
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    url = f"http://localhost:{site.server_address[1]}/"
    eid = _post(base + "/api/empty", {"op": "add"})["id"]
    assert _post(base + "/api/widget", {"op": "fill", "id": eid, "key": "web", "order": [eid]})["ok"]
    assert _post(base + "/api/web", {"op": "go", "id": "web-1", "text": url})["url"] == url
    yield base, url, opened
    httpd.shutdown()
    site.shutdown()


def _run(base, url, *flags):
    r = subprocess.run(["node", os.path.join(HERE, "web_widget.check.mjs"), base, url, *flags], capture_output=True, text=True,
                       timeout=150)
    assert r.returncode == 0, r.stderr[-1500:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(out)
    return out


def test_with_the_extension_a_framing_refusing_site_shows_and_works_inside_the_widget(desk):
    base, url, opened = desk
    r = _run(base, url)
    assert r["ext"] is True and r["text"] == "app v ok", r          # its scripts, localStorage and fetch work in the sandbox
    assert r["top"] == base + "/", r                                # its frame-buster did not move the AFOS page
    assert r["note"] is None and r["kept"] is True, r               # no note; a redraw kept the site's own state
    assert r["header"] == "HA fixture" and (r["icon"] or "").startswith("data:image/"), r   # its title; no icon: a drawn globe
    assert r["bar"] == ["back", "reload", "input", "browser"] and r["address"] == url, r
    assert r["text_after_reload"] == "app v ok" and opened == [] and r["errors"] == [], r


def test_without_the_extension_it_says_so_in_one_line_and_opens_in_chrome_once(desk):
    base, url, opened = desk
    r = _run(base, url, "--no-extension")
    assert r["ext"] is False and r["text"] is None, r              # no blank or broken frame of the site
    assert r["note"] and "Chrome" in r["note"] and "\n" not in r["note"], r
    assert r["bar"] == ["back", "reload", "input", "browser"], r     # ↗ stays
    assert "opened in a Chrome tab" in r["note_after_reload"], r
    assert opened == [url], opened                                  # once, and not again after the reload
    assert r["errors"] == [], r
