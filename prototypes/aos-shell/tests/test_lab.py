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


def test_recordings_filters_to_wiring_viewers_only():
    """recordings() returns only viewers whose name starts with 'wiring-', newest first."""
    base = "/lab/TOKEN/"
    state = {"viewers": [
        {"name": "run237-creature-8k.html", "title": "run237 creature 8k", "mtime": 400,
         "url": "/viewer/run237-creature-8k.html", "provenance": "recording"},
        {"name": "wiring-creature.html", "title": "wiring creature", "mtime": 300,
         "url": "/viewer/wiring-creature.html", "provenance": "recording"},
        {"name": "wiring-topology.html", "title": "wiring topology", "mtime": 200,
         "url": "/viewer/wiring-topology.html", "provenance": "recording"},
        {"name": "run115-criticality-viewer.html", "title": "run115 criticality viewer", "mtime": 100,
         "url": "/viewer/run115-criticality-viewer.html", "provenance": "recording"},
    ]}
    recs = labwall.recordings(state, base)
    names = [r["name"] for r in recs]
    assert names == ["wiring-creature.html", "wiring-topology.html"], f"expected only wiring-* viewers, got {names}"
    # urls are rewritten under the base
    assert recs[0]["url"] == base + "viewer/wiring-creature.html"
    assert recs[1]["url"] == base + "viewer/wiring-topology.html"


def test_rewrite_state_rewrites_brain_url_under_the_token_base():
    """rewrite_state rewrites brain.url the same way it does viewers — the sandboxed wall loads it from the proxy."""
    base = "/lab/TOK/"
    state_with_brain = {"viewers": [
        {"name": "wiring-creature.html", "url": "/viewer/wiring-creature.html", "provenance": "recording", "mtime": 100},
    ], "brain": {"name": "cru237-creature-8k.html", "title": "cru237 creature 8k",
                 "url": "/viewer/cru237-creature-8k.html", "mtime": 300, "provenance": "recording"}}
    out = json.loads(labwall.rewrite_state(json.dumps(state_with_brain).encode(), base))
    assert out["brain"]["url"] == base + "viewer/cru237-creature-8k.html", f"brain.url not rewritten: {out['brain']['url']}"
    # the rest of brain is untouched
    assert out["brain"]["name"] == "cru237-creature-8k.html"
    assert out["brain"]["title"] == "cru237 creature 8k"

    # brain null → state unchanged (no crash)
    state_null_brain = {"viewers": [], "brain": None}
    out2 = json.loads(labwall.rewrite_state(json.dumps(state_null_brain).encode(), base))
    assert out2["brain"] is None

    # brain absent → no brain key added
    state_no_brain = {"viewers": []}
    out3 = json.loads(labwall.rewrite_state(json.dumps(state_no_brain).encode(), base))
    assert "brain" not in out3

    # brain with a url outside allowed paths → untouched
    state_bad_url = {"viewers": [], "brain": {"name": "x.html", "url": "/badpath/x.html", "mtime": 1}}
    out4 = json.loads(labwall.rewrite_state(json.dumps(state_bad_url).encode(), base))
    assert out4["brain"]["url"] == "/badpath/x.html", "brain.url with invalid path should not be rewritten"
