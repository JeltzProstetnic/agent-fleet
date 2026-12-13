"""CFG-1478 in a real headless Chrome (tests/desklinger.check.mjs) on the autotabs desk (test_autotabs_chrome's fixture: the
Coordinator; life, pilot and secret live; lab a running job; quiet nothing going; the fleet client a stub). The user 2026-12-12,
verbatim: "a <project> tab was opened for no apparent reason (test leak? agent abusing live system?)"; "all i did was switching
between desktops. maybe other desktops somehow leaked state into this deskop". Two desktops: Mixed without a hand tab, Second
holding the hand tab quiet (that project on his work desktop, nothing going).
- One page, nothing but switching Mixed → Second → Mixed: no tab of Second's shows on Mixed (it lingered there as a tab that came
  by itself — measured on a test copy before the fix: both of the work desktop's quiet hand tabs, marked automatic, on Mixed).
- Two pages (his PC and the Deck through its tunnel): page A switches the server to Mixed while page B still draws Second and
  clicks its quiet tab — the open and the tab list are Second's, Mixed is untouched, and the source log names each page, the
  desktop it believed it was on, the server's desktop then, and what kind of client it was."""
import json
import os
import subprocess
import urllib.request

from aos.seeds import load_json
from test_autotabs_chrome import desk, pytestmark  # noqa: F401 — the fixture and the Chrome skip, shared

HERE = os.path.dirname(os.path.abspath(__file__))


def _post(base, path, obj):
    req = urllib.request.Request(base + path, data=json.dumps(obj).encode(), headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.loads(r.read())


def _two_desktops(base):
    """Mixed (default, no hand tab) and Second (the hand tab quiet); the server on Mixed. → Second's id."""
    sid = _post(base, "/api/desktops/fork", {"id": "default", "name": "Second", "icon": "star"})["id"]
    assert _post(base, "/api/desktops/tabs", {"tabs": ["quiet"], "active": None})["ok"]
    assert _post(base, "/api/desktops/switch", {"id": "default"})["ok"]
    return sid


def _run(base, mode, sid):
    r = subprocess.run(["node", os.path.join(HERE, "desklinger.check.mjs"), base, mode, sid], capture_output=True, text=True, timeout=240)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1))
    assert out["errors"] == [], out["errors"]
    return out


def _events(state, did):
    try:
        with open(os.path.join(state, "desktops", did, "events.jsonl"), encoding="utf-8") as fh:
            return [json.loads(x)["item"] for x in fh if x.strip()]
    except OSError:
        return []


def test_cfg1478_switching_desktops_never_brings_another_desktops_tab_onto_this_one(desk):
    sid = _two_desktops(desk["base"])
    out = _run(desk["base"], "linger", sid)
    assert out["second"]["desk"] == sid and "quiet" in out["second"]["drawn"] and out["second"]["hand"] == ["quiet"], out["second"]
    m = out["mixed1"]
    assert m["desk"] == "default" and m["hand"] == [], m
    assert "quiet" not in m["drawn"] and "quiet" not in m["linger"], f"Second's quiet tab leaked onto Mixed: {m}"
    assert m["drawn"] == out["mixed0"]["drawn"], (out["mixed0"], m)   # Mixed's row exactly as before the round trip
    state = os.path.join(desk["tmp"], "state")
    assert _events(state, "default") == [] and _events(state, sid) == [], "switching alone opens nothing"


def test_cfg1478_a_page_on_another_desktop_writes_its_own_desktop_and_the_source_log_names_it(desk):
    sid = _two_desktops(desk["base"])
    assert _post(desk["base"], "/api/desktops/switch", {"id": sid})["ok"]   # both pages start on Second
    out = _run(desk["base"], "two", sid)
    a, b = out["pages"]
    assert a and b and a != b, out["pages"]
    assert out["bBelieves"] == sid, out
    state = os.path.join(desk["tmp"], "state")
    assert _events(state, sid) == ["project:quiet"], _events(state, sid)   # B's click on Second's tab: Second's use
    assert "project:quiet" not in _events(state, "default"), "B's click landed on Mixed, the server's desktop then"
    idx = load_json(os.path.join(state, "desktops.json"), {})["desktops"]
    assert idx["default"]["tabs"] == [], f"B's tab list overwrote Mixed's: {idx['default']}"
    assert idx[sid]["tabs"] == ["quiet"] and idx[sid]["active_tab"] == "quiet", idx[sid]
    with open(os.path.join(state, "sources.jsonl"), encoding="utf-8") as fh:
        log = [json.loads(x) for x in fh if x.strip()]
    print(json.dumps(log, indent=1))
    sw = [e for e in log if e["path"] == "/api/desktops/switch" and e.get("page") == a]
    assert sw and sw[-1]["id"] == "default" and sw[-1]["desk_page"] == sid and sw[-1]["desk_server"] == sid, sw   # A switched
    op = [e for e in log if e["path"] == "/api/signal" and e.get("item") == "project:quiet"]
    assert len(op) == 1, op
    assert op[0]["page"] == b and op[0]["op"] == "open" and op[0]["desk_page"] == sid and op[0]["desk_server"] == "default", op[0]
    assert op[0]["peer"] == "loopback" and op[0]["ua"] == "headless", op[0]
    tb = [e for e in log if e["path"] == "/api/desktops/tabs" and e.get("page") == b]
    assert tb and tb[-1]["tabs"] == ["quiet"] and tb[-1]["desk_page"] == sid, tb
