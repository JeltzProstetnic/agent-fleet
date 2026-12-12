"""A lab's display server on the desk (UN-128, CFG-1313; aos/labwall.py) in the public AFOS: no installation names one, so there
is no lab anywhere — no widget in the picker, no proxy path, no swap on a desktop named after the lab. The owner's lab (his
display server, the swap on his desktop, the proxy, the sandbox, the Chrome check) is tested in tests/test_owner_lab*.py."""
import json
import threading
import urllib.error
import urllib.request

import server
from aos import labwall


def test_without_a_display_server_there_is_no_lab_anywhere(tmp_path):
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| demo | P1 | — | `~/demo` | x | w | code | active | n |\n")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        model_url="http://127.0.0.1:9", brain="openai")
    httpd = server.make_server(cfg)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{httpd.server_address[1]}"

    def state():
        with urllib.request.urlopen(base + "/api/state", timeout=10) as r:
            return json.loads(r.read())

    def post(path, obj):
        req = urllib.request.Request(base + path, data=json.dumps(obj).encode(), headers={"Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=10) as r:
            return json.loads(r.read())

    try:
        assert labwall.url_of() is None and httpd.RequestHandlerClass.app.lab is None
        lab = state()["lab"]
        print(lab)
        assert lab == {"on": False, "base": None, "widgets": {}, "titles": {"brain": "Lab brain", "wiring": "Lab wiring"}}
        eid = post("/api/empty", {"op": "add"})["id"]
        r = post("/api/widget", {"op": "fill", "id": eid, "key": "lab:brain", "order": [eid]})
        assert r == {"ok": False, "error": "no lab display server is set up here"}
        try:
            urllib.request.urlopen(base + "/lab/anything/", timeout=10)
            code = 200
        except urllib.error.HTTPError as e:
            code = e.code
        assert code == 404
        assert post("/api/desktops/fork", {"name": "Lab", "icon": "star"})["ok"]
        st = state()
        assert st["lab"]["widgets"] == {} and not st["areas"]["next"]["hidden"] and not st["areas"]["people"]["hidden"]
    finally:
        httpd.shutdown()
