"""CFG-1333 on the server: GET /api/fleet-state names each live session's identity (`sid`: pid and Claude Code session id), so
the page knows a session's tab was closed for THIS session and lets it come back for the next one; a job's key stays the same
while it runs (it is the memory's key too) — for the fleet's confidential family as for any other since CFG-1339 — and the
desktop's tabs op stores the 'closed until' memory beside the tabs. Everything comes from tmp_path (test_background_server's
fixture)."""
import json
import urllib.error
import urllib.request

from test_background_server import bg  # noqa: F401 — the offline fixture: stub sessions, GPI jobs, a confidential project


def _get(url):
    with urllib.request.urlopen(url, timeout=10) as r:
        return json.loads(r.read())


def _post(url, obj):
    req = urllib.request.Request(url, data=json.dumps(obj).encode(), headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return json.loads(r.read())
    except urllib.error.HTTPError as e:   # a refused write answers 400 with {"ok": false, …}
        return json.loads(e.read())


def test_fleet_state_names_each_live_sessions_identity(bg):  # noqa: F811
    s = _get(bg["base"] + "/api/fleet-state")["sessions"]
    print({n: x.get("sid") for n, x in s.items()})
    assert s["cfg-agent-fleet"]["sid"] == "11:s-c" and s["alpha"]["sid"] == "21:s-p" and s["secret"]["sid"] == "31:s-s"
    assert all(x["live"] for x in s.values()) and "lab" not in s, "a project with jobs only has no session entry; its tab comes from `background`"


def test_fleet_state_says_the_session_list_was_read(bg):  # noqa: F811
    """CFG-1391: the page closes a session's tab once its project has had nothing going for a while — so it must tell "no
    session" from "the list could not be read" (fleet-session.sh failing reads as an empty list)."""
    fs = _get(bg["base"] + "/api/fleet-state")
    assert fs["sessions_read"] is True and fs["sessions"]["alpha"]["live"] is True


def test_a_session_list_that_fails_is_not_an_empty_one(bg, tmp_path):  # noqa: F811
    (tmp_path / "list.txt").unlink()   # the stub's `cat` fails: fleet-session.sh list exits non-zero
    fs = _get(bg["base"] + "/api/fleet-state")
    print({n: x["live"] for n, x in fs["sessions"].items()}, fs["sessions_read"])
    assert fs["sessions_read"] is False, "the page must not take this for every session having ended"
    assert not any(x["live"] for x in fs["sessions"].values()), "nothing listed, as before"


def test_a_confidential_projects_job_keeps_its_own_key_and_name(bg):  # noqa: F811
    """CFG-1339: the family's job is shown as any other's — its tmux key (stable while it runs) and its label (before: the
    redacted `job-<start>` key and no label; agents.redact still does that when the screen switch is off)."""
    j = _get(bg["base"] + "/api/fleet-state")["background"]["secret"]["jobs"]
    print(j)
    assert [x["key"] for x in j] == [f"hush@{bg['now'] - 30}"], "named after its tmux session and start — a list that shortens must not look like a new job"
    assert j[0]["label"] == "secret merger export" and j[0]["detail"] is None


def test_the_desktop_keeps_the_closed_until_memory_beside_its_tabs(bg):  # noqa: F811
    base = bg["base"]
    closed = {"lab": {"sid": None, "jobs": [f"lane@{bg['now'] - 70}"]}, "alpha": {"sid": "21:s-p", "jobs": []}}
    assert _post(base + "/api/desktops/tabs", {"tabs": ["life"], "active": "life", "closed": closed}) == {"ok": True}
    d = _get(base + "/api/state")["desktops"]
    assert d["tabs"] == ["life"] and d["closed"] == closed
    assert _post(base + "/api/desktops/tabs", {"tabs": [], "active": None}) == {"ok": True}, "a writer that sends no memory"
    assert _get(base + "/api/state")["desktops"]["closed"] == closed, "… leaves it as it is"
    assert _post(base + "/api/desktops/tabs", {"tabs": [], "active": None, "closed": {}}) == {"ok": True}
    assert _get(base + "/api/state")["desktops"]["closed"] == {}
    r = _post(base + "/api/desktops/tabs", {"tabs": [], "active": None, "closed": {"x": "bad"}})
    assert r["ok"] is False, r
