"""A fake Collabora Online for the page tests (CFG-1507 C3): test_officeproxy's FakeCode plus the editor page itself. POST
/office/browser/abc1234/cool.html — the SDK's form post with access_token and access_token_ttl — answers a small page that speaks the
WOPI postMessage API the way CODE does: App_LoadingStatus Frame_Ready at once, Document_Loaded after Host_PostmessageReady,
Action_Save_Resp to Action_Save; it keeps every message it got (window.__got) and what it posted (window.__posted) for the test to
read through Playwright, and the token's LENGTH (never the token) in the page and the box. Nothing of Collabora runs. embed() wires
a test server's AFOS to it: the office URL, the office listener (server.make_office) on a free port."""
import threading
from http.server import ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

import server
from aos import officeproxy
from test_officeproxy import FakeCode

PAGE = """<!doctype html><html><head><meta charset="utf-8"><title>stub editor</title></head>
<body data-token-len="%(tlen)d" data-ttl="%(ttl)s" style="margin:0;background:#fff;color:#000;font:14px sans-serif">
<div id="doc">stub editor (%(tlen)d-character token)</div>
<script>
window.__got = []; window.__posted = [];
window.__post = (MessageId, Values) => { const m = { MessageId, SendTime: Date.now(), Values: Values || {} }; window.__posted.push(m); window.parent.postMessage(JSON.stringify(m), "*"); };
window.addEventListener("message", (e) => {
  let m; try { m = typeof e.data === "string" ? JSON.parse(e.data) : e.data; } catch { return; }
  window.__got.push({ origin: e.origin, msg: m });
  if (m && m.MessageId === "Host_PostmessageReady") window.__post("App_LoadingStatus", { Status: "Document_Loaded", DocumentLoadedTime: Date.now() });
  if (m && m.MessageId === "Action_Save") window.__post("Action_Save_Resp", { success: true });
});
window.__post("App_LoadingStatus", { Status: "Frame_Ready", Features: {} });
</script></body></html>"""


class FakeEditor(FakeCode):
    """FakeCode, and the editor page for the SDK's form post."""

    def do_POST(self):
        u = urlparse(self.path)
        if u.path == "/office/browser/abc1234/cool.html":
            self._record()
            n = int(self.headers.get("Content-Length") or 0)
            form = parse_qs(self.rfile.read(n).decode("utf-8", "replace"))
            tok = (form.get("access_token") or [""])[0]
            self.server.box.setdefault("tokens", []).append(len(tok))
            body = (PAGE % {"tlen": len(tok), "ttl": (form.get("access_token_ttl") or [""])[0]}).encode()
            return self._send(200, body, "text/html; charset=utf-8", extra=(("X-Upstream", "cool"),))
        return super().do_POST()


def start():
    httpd = ThreadingHTTPServer(("127.0.0.1", 0), FakeEditor)
    httpd.box = {"seen": [], "admin": 0, "tokens": []}
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    return httpd


def embed(app, httpd, fake):
    """The test server's AFOS speaks to the fake (its office URL), and gets its office listener on a free port → that listener."""
    app.code = app.officedocs.code = officeproxy.Code(f"http://127.0.0.1:{fake.server_address[1]}")
    app.cfg.office_port, app.cfg.office_origin = 0, ""
    osrv = server.make_office(app.cfg, httpd)
    threading.Thread(target=osrv.serve_forever, daemon=True, name="office-listener").start()
    return osrv
