import json
import stat
import threading
import urllib.error
import urllib.request

import pytest

import server

STUB = """#!/usr/bin/env bash
printf '%s\\n' "$(printf '%s\\x1f' "$@")" >> "$STUB_LOG"
case "$1" in
  list) printf 'cfg-agent-fleet: busy, pid 11, context 40 %%\\nsecretproj: waiting, pid 12, context 70 %%\\ndemo: idle, pid 13, context 20 %%\\nwaity: waiting, pid 14, context 30 %%\\n' ;;
  14)  [ "$2" = dialog ] && printf 'pid 14 shows an AskUserQuestion — 2 options, the cursor on 1:\\n  1. Yes\\n  2. No\\n  the question: Ship it?\\nanswer with: remote-session.sh 14 answer <one number> | answer text "<line>" (x)\\n'; exit 0 ;;
  read) echo "a reply" ;;
  send|start) echo "ok" ;;
  *) exit 2 ;;
esac
"""


@pytest.fixture
def live(tmp_path, monkeypatch):
    script = tmp_path / "fs.sh"
    script.write_text(STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    monkeypatch.setenv("STUB_LOG", str(tmp_path / "calls.log"))
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "setup" / "config" / "fleet-session-confidential.conf").write_text("confidential_parent=secretproj\n")
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| demo | P1 | — | `~/demo` | x | w | code | active | n |\n"
        "| secretproj | P2 | — | `~/s` | x | w | code | active | n |\n| idle | P3 | — | `~/i` | x | w | code | active | n |\n"
        "| demo-sub | P2 | demo | `~/ds` | x | w | code | active | n |\n| waity | P2 | — | `~/w` | x | w | code | active | n |\n")
    (fleet / "cross-project" / "contacts.md").write_text(
        "## Personal\n\n| # | Name | Relation | Relationship | Notes |\n|---|---|---|---|---|\n| P1 | Ann Ex | Friend | Active | |\n")
    tr = tmp_path / "demo.jsonl"
    tr.write_text(json.dumps({"type": "user", "message": {"content": "hello demo"}}) + "\n" +
                  json.dumps({"type": "assistant", "message": {"content": [{"type": "text", "text": "hi there"}]}}) + "\n")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        brain="fleet", fleet_session=str(script), remote_session=str(script),
                        z8_session=str(script))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    monkeypatch.setattr(app, "transcript_for", lambda pid: str(tr) if pid == 13 else None)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield f"http://127.0.0.1:{httpd.server_address[1]}", tmp_path
    httpd.shutdown()


def _get(url):
    with urllib.request.urlopen(url, timeout=10) as r:
        return r.status, r.headers.get("Content-Type"), r.read()


def _post(url, body, ctype="application/json"):
    data = json.dumps(body).encode() if ctype == "application/json" else body
    req = urllib.request.Request(url, data=data, headers={"Content-Type": ctype})
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.loads(r.read())


def calls(tmp):
    return [l.rstrip("\x1f").split("\x1f") for l in (tmp / "calls.log").read_text().splitlines()]


def test_projects_carry_live_sessions(live):
    base, _ = live
    st = json.loads(_get(base + "/api/state")[2])
    p = {x["name"]: x for x in st["items"]["projects"]}
    # its persona dot's state and why beside the status (CFG-1344): the tile and the tab draw the same dot
    assert p["demo"]["live"] == {"status": "idle", "pid": 13, "context": 20, "state": "idle", "why": None}
    assert p["idle"]["live"] is None
    assert p["demo-sub"]["parent"] == "demo" and p["demo"]["parent"] is None


def test_session_tab_shows_conversation(live):
    base, _ = live
    s = json.loads(_get(base + "/api/session/demo")[2])
    assert s["live"]["status"] == "idle"
    assert [(m["role"], m["text"]) for m in s["messages"]] == [("user", "hello demo"), ("assistant", "hi there")]


def test_session_console_view(live):
    base, _ = live
    s = json.loads(_get(base + "/api/session/demo?view=console")[2])
    assert [(m["kind"], m["text"]) for m in s["messages"]] == [("user", "hello demo"), ("assistant", "hi there")]
    s = json.loads(_get(base + "/api/session/secretproj?view=console")[2])
    assert s["messages"] == []


def test_waiting_session_shows_its_question_read_only_and_a_pick_is_never_typed(live):
    """CFG-1503: a question read from the screen is Claude Code's own picker in the console — shown as `ask-console`, and a
    pick from here is refused (before: typed through the driver's `answer` verb)."""
    base, tmp = live
    s = json.loads(_get(base + "/api/session/waity")[2])
    assert s["dialog"]["question"] == "Ship it?" and [o["text"] for o in s["dialog"]["options"]] == ["Yes", "No"]
    assert s["dialog"]["kind"] == "ask-console" and [o["label"] for o in s["dialog"]["questions"][0]["options"]] == ["Yes", "No"]
    r = _post(base + "/api/session/waity/answer", {"picks": [1]})
    assert r["ok"] is False and r["why"] == "console", r
    assert not any(c[:2] == ["14", "answer"] for c in calls(tmp)), f"typed into the picker: {calls(tmp)}"


def test_a_confidential_waiting_sessions_question_is_read_like_any_others(live):
    """CFG-1339 (the DEV: "i should be able to see <it> just like other <work> sessions"): the family's question is read as for
    any session — here the stub shows no dialog for pid 12, so the card is console-only; before it was {"kind": "confidential"}
    and the screen was never read."""
    base, tmp = live
    s = json.loads(_get(base + "/api/session/secretproj")[2])
    assert s["dialog"]["kind"] == "console-only" and s["dialog"]["label"] == "secretproj waits at a question", s["dialog"]
    assert any(c[:2] == ["12", "dialog"] for c in calls(tmp)), "the screen was read, as for any other session"


def test_a_confidential_session_tab_is_a_full_tab(live):
    base, _ = live
    s = json.loads(_get(base + "/api/session/secretproj")[2])
    assert s["confidential"] is False and s["live"]["status"] == "waiting"
    assert s["messages"] == [], "no transcript for pid 12 in this fixture — not a redaction"


def test_unknown_project_is_404(live):
    base, _ = live
    with pytest.raises(urllib.error.HTTPError) as e:
        _get(base + "/api/session/nope")
    assert e.value.code == 404


def test_send_and_start_go_through_fleet_session_with_the_users_words(live):
    base, tmp = live
    from test_mailbox_server import outbox_texts
    r = _post(base + "/api/session/demo/send", {"text": "run the tests"})
    assert r["why"] == "queued" and outbox_texts(tmp, "demo") == ["run the tests"], (r, "the line is mail in demo's outbox (CFG-1705)")
    assert not any(c[0] == "send" for c in calls(tmp)), "nothing typed"
    _post(base + "/api/session/idle/start", {})
    assert ["start", "idle", "--ordered", "start idle (clicked in aos-shell)"] in calls(tmp)


def test_start_on_the_z8_model_runs_z8_session_not_fleet_start(live):
    # CFG-1530 (the owner 2026-12-14, P0): start a project on the Z8's local LLM from AFOS, so it works with no Claude tokens left
    base, tmp = live
    _post(base + "/api/session/idle/start", {"model": "z8"})
    log = calls(tmp)
    assert ["idle"] in log, log
    assert not any(c[:2] == ["start", "idle"] for c in log), "a Z8 start must not also start a Claude session"


def test_recent_documents_in_state_and_open_by_id_only(live, monkeypatch):
    from aos import recent
    base, _ = live
    raw = json.dumps([{"target": "C:\\Books\\Draft.odt", "folder": False, "when": "2026-11-30T22:26:00Z"}])
    opened = []
    app = server.Handler  # noqa: F841  (the bound handler class carries the app)
    st0 = json.loads(_get(base + "/api/state")[2])
    assert st0["recent"] == []
    import gc
    apps = [o for o in gc.get_objects() if isinstance(o, server.App)]
    for a in apps:
        a.recent = recent.Recent(lister=lambda: recent.parse(raw), runner=lambda argv: opened.append(argv) or True)
        a._cache.pop("recent", None)
    st = json.loads(_get(base + "/api/state")[2])
    assert [(r["name"], r["app"]) for r in st["recent"]] == [("Draft.odt", "Writer")]
    assert _post(base + "/api/open", {"id": st["recent"][0]["id"]}) == {"ok": True}
    assert _post(base + "/api/open", {"id": "doc:000000000000"}) == {"ok": False}
    assert len(opened) == 1


def test_infra_endpoint_serves_the_collected_view(live, monkeypatch):
    import server as srv
    base, _ = live
    monkeypatch.setattr(srv.infra, "collect", lambda resource=None: {"gpu": {"used": 1}, "leases": None, "jobs": [], "accounts": [],
                                                       "disks": [], "home": {"connected": False}})
    assert json.loads(_get(base + "/api/infra")[2])["gpu"] == {"used": 1}


PNG = b"\x89PNG\r\n\x1a\n" + b"\x00" * 32


def test_real_photo_replaces_generated_face_and_can_be_removed(live):
    base, _ = live
    r = _post(base + "/api/photo/person:ann-ex", PNG, ctype="image/png")
    assert r["ok"] is True
    status, ctype, body = _get(base + "/api/art/person:ann-ex.svg")
    assert ctype == "image/png" and body == PNG
    st = json.loads(_get(base + "/api/state")[2])
    assert st["items"]["people"][0]["photo"] is True
    _post(base + "/api/photo-remove", {"item": "person:ann-ex"})
    assert _get(base + "/api/art/person:ann-ex.svg")[1].startswith("image/svg+xml")


def test_photo_upload_rejects_non_images_and_bad_ids(live):
    base, _ = live
    with pytest.raises(urllib.error.HTTPError) as e:
        _post(base + "/api/photo/person:ann-ex", b"hello", ctype="text/plain")
    assert e.value.code == 415
    with pytest.raises(urllib.error.HTTPError) as e:
        _post(base + "/api/photo/..%2F..%2Fx", PNG, ctype="image/png")
    assert e.value.code == 400
    with pytest.raises(urllib.error.HTTPError) as e:
        _post(base + "/api/photo/person:ann-ex", b"not a png at all", ctype="image/png")
    assert e.value.code == 400


def _use_recent(raw_box, opened):
    import gc
    from aos import recent
    for a in [o for o in gc.get_objects() if isinstance(o, server.App)]:
        a.recent = recent.Recent(lister=lambda: recent.parse(raw_box[0]), runner=lambda argv: opened.append(argv) or True)
        a._cache.pop("recent", None)


def _recent(base):
    import gc
    for a in [o for o in gc.get_objects() if isinstance(o, server.App)]:
        a._cache.pop("recent", None)
    return json.loads(_get(base + "/api/state")[2])["recent"]


def test_recent_documents_resize_pin_hide_and_a_pin_outlives_the_windows_list(live):
    base, _ = live
    docs = [{"target": f"C:\\Docs\\d{i}.odt", "folder": False, "when": f"2026-11-30T22:{59 - i:02d}:00Z"} for i in range(10)]
    box, opened = [json.dumps(docs)], []
    _use_recent(box, opened)
    r = _recent(base)
    assert [x["name"] for x in r][:3] == ["d0.odt", "d1.odt", "d2.odt"]   # Windows' order, newest first
    assert all(x["size"] in ("s", "m", "l", "xl") and x["pinned"] is False for x in r)
    last = r[-1]
    _post(base + "/api/signal", {"item": last["id"], "op": "grow"})
    grown = next(x for x in _recent(base) if x["id"] == last["id"])
    assert grown["weight"] > last["weight"] and grown["learned"] > 1.0
    _post(base + "/api/signal", {"item": last["id"], "op": "pin"})
    r = _recent(base)
    assert r[0]["id"] == last["id"] and r[0]["pinned"] is True and r[0]["size"] == grown["size"]
    box[0] = json.dumps(docs[:3])                                         # d9 drops out of Windows' list
    r = _recent(base)
    assert [x["name"] for x in r] == ["d9.odt", "d0.odt", "d1.odt", "d2.odt"]
    assert _post(base + "/api/open", {"id": last["id"]}) == {"ok": True}
    assert "C:\\Docs\\d9.odt" in opened[-1][-1]
    _post(base + "/api/signal", {"item": last["id"], "op": "unpin"})
    assert [x["name"] for x in _recent(base)] == ["d0.odt", "d1.odt", "d2.odt"]
    _post(base + "/api/signal", {"item": r[1]["id"], "op": "hide"})
    assert [x["name"] for x in _recent(base)] == ["d1.odt", "d2.odt"]


def test_a_pinned_person_goes_first_and_keeps_its_size(live):
    base, tmp = live
    (tmp / "fleet" / "cross-project" / "contacts.md").write_text(
        "## Personal\n\n| # | Name | Relation | Relationship | Notes |\n|---|---|---|---|---|\n"
        "| P1 | Ann Ex | Friend | Active | |\n| P2 | Bo Why | Friend | Not yet | |\n| P3 | Cy Zed | Friend | Hold | |\n")
    import gc
    for a in [o for o in gc.get_objects() if isinstance(o, server.App)]:
        a._cache.clear()
    ppl = json.loads(_get(base + "/api/state")[2])["items"]["people"]
    assert [p["name"] for p in ppl] == ["Ann Ex", "Bo Why", "Cy Zed"]
    size = ppl[2]["size"]
    _post(base + "/api/signal", {"item": "person:cy-zed", "op": "pin"})
    ppl = json.loads(_get(base + "/api/state")[2])["items"]["people"]
    assert [p["name"] for p in ppl] == ["Cy Zed", "Ann Ex", "Bo Why"]
    assert ppl[0]["pinned"] is True and ppl[0]["size"] == size and ppl[1]["pinned"] is False
    _post(base + "/api/signal", {"item": "person:cy-zed", "op": "unpin"})
    ppl = json.loads(_get(base + "/api/state")[2])["items"]["people"]
    assert [p["name"] for p in ppl] == ["Ann Ex", "Bo Why", "Cy Zed"] and not ppl[2]["pinned"]


def test_taskbar_endpoints_list_launch_and_serve_icons_by_id_only(live, tmp_path):
    import gc
    from aos import apps
    base, _ = live
    (tmp_path / "icons").mkdir()
    (tmp_path / "icons" / "aaaa.png").write_bytes(b"\x89PNGicon")
    raw = json.dumps([{"group": "pinned", "name": "Chrome", "lnk": "C:\\P\\Chrome.lnk", "target": "C:\\c.exe", "icon": "aaaa"},
                      {"group": "running", "name": "chrome", "pid": 7, "title": "Tab", "target": "C:\\c.exe", "icon": "aaaa"}])
    launched = []
    for a in [o for o in gc.get_objects() if isinstance(o, server.App)]:
        a.apps = apps.Apps(lister=lambda: apps.parse(raw), runner=lambda argv: launched.append(argv) or True,
                           icon_dir=str(tmp_path / "icons"))
        a._cache.pop("apps", None)
    v = json.loads(_get(base + "/api/apps")[2])
    assert [x["name"] for x in v["pinned"]] == ["Chrome"] and v["pinned"][0]["running"] is True
    assert [x["title"] for x in v["running"]] == ["Tab"] and v["favourites"] == [] and v["start"] == []
    status, ctype, body = _get(base + "/api/icon/" + v["pinned"][0]["id"] + ".png")
    assert status == 200 and ctype == "image/png" and body == b"\x89PNGicon"
    with pytest.raises(urllib.error.HTTPError) as e:
        _get(base + "/api/icon/app:000000000000.png")
    assert e.value.code == 404
    assert _post(base + "/api/launch", {"id": v["pinned"][0]["id"]}) == {"ok": True}
    assert _post(base + "/api/launch", {"id": "C:\\Windows\\System32\\cmd.exe"}) == {"ok": False}
    assert len(launched) == 1 and launched[0][-4:] == ["-Path", "C:\\P\\Chrome.lnk", "-Exe", "C:\\c.exe"], launched   # tools/app-front.ps1 (CFG-1729)


def test_folder_tree_endpoints_expand_and_open_by_id_only(live, tmp_path):
    import gc
    from aos import tree
    base, _ = live
    (tmp_path / "dl" / "Sub").mkdir(parents=True)
    (tmp_path / "dl" / "a.pdf").write_text("x")
    opened = []
    for a in [o for o in gc.get_objects() if isinstance(o, server.App)]:
        a.tree = tree.Tree([("Quick access", "Downloads", str(tmp_path / "dl"))], runner=lambda argv: opened.append(argv) or True)
    roots = json.loads(_get(base + "/api/tree")[2])
    assert [(r["group"], r["name"]) for r in roots] == [("Quick access", "Downloads")]
    kids = json.loads(_get(base + "/api/tree/" + roots[0]["id"])[2])
    assert [d["name"] for d in kids["dirs"]] == ["Sub"] and [f["name"] for f in kids["files"]] == ["a.pdf"]
    with pytest.raises(urllib.error.HTTPError) as e:
        _get(base + "/api/tree/fs:0000000000000000")
    assert e.value.code == 404
    assert _post(base + "/api/fs-open", {"id": kids["files"][0]["id"]}) == {"ok": True}
    assert _post(base + "/api/fs-open", {"id": "../../outside.txt"}) == {"ok": False}
    assert len(opened) == 1


def test_layout_order_and_columns_are_saved_validated_and_returned(live):
    base, _ = live
    assert _post(base + "/api/layout", {"order": ["people", "projects", "next"], "cols": ["center", "left", "right"]}) == {"ok": True}
    st = json.loads(_get(base + "/api/state")[2])
    assert st["layout"] == {"order": ["people", "projects", "next"], "cols": ["center", "left", "right"],
                            "widths": {}, "heights": {}, "empty": [], "sections": {},   # UN-073 grid parts, empty until dragged; CFG-1223
                            "mode": "mosaic", "default_mode": "mosaic", "mosaic": {"order": [], "ratios": {}, "hover": {}}}   # UN-084, the Mixed desktop
    assert _post(base + "/api/layout", {"order": ["people", "evil"], "cols": ["left", "left", "right"]}) == {"ok": False}
    assert json.loads(_get(base + "/api/state")[2])["layout"]["cols"] == ["center", "left", "right"]
    _post(base + "/api/reset-layout", {})
    assert json.loads(_get(base + "/api/state")[2])["layout"] == {"order": [], "cols": ["left", "center", "right"],
                                                                 "widths": {}, "heights": {}, "empty": [], "sections": {},
                                                                 "mode": "mosaic", "default_mode": "mosaic", "mosaic": {"order": [], "ratios": {}, "hover": {}}}


def test_pages_may_frame_any_web_page_but_nothing_else_and_are_framed_by_nobody(live):
    # CFG-1230 (UN-094, the DEV Q-WEB-WIDGET "Many, each with its own address"): a Website widget shows any http(s) site, so
    # the page's frame-src is every http and https page (it was YouTube's privacy player and 127.0.0.1 before); never
    # javascript:, data:, blob: or file:, and AFOS itself still may not be framed by anyone.
    base, _ = live
    with urllib.request.urlopen(base + "/", timeout=10) as r:
        csp = r.headers.get("Content-Security-Policy")
    assert "frame-src 'self' http: https:;" in csp and "frame-ancestors 'none'" in csp
    for scheme in ("data:", "blob:", "javascript:", "file:", "*"):
        assert scheme not in csp.split("frame-src", 1)[1].split(";", 1)[0], scheme


def test_onboarding_offers_social_networks_and_remembers_the_choice(live):
    # the public networks (UN-061), none built yet; an installation's overlay may add importers of its own (Q-1327-11)
    base, _ = live
    soc = {s["id"]: s for s in json.loads(_get(base + "/api/state")[2])["social"]}
    assert set(soc) == {"google", "phone", "facebook", "x"}
    assert all(s["built"] is False and s["state"] == "ask" and s["label"] and s["how"] for s in soc.values())
    assert _post(base + "/api/social", {"id": "google", "state": "linked"}) == {"ok": True}
    assert _post(base + "/api/social", {"id": "facebook", "state": "wanted"}) == {"ok": True}
    assert _post(base + "/api/social", {"id": "evil", "state": "linked"}) == {"ok": False}
    assert _post(base + "/api/social", {"id": "linkedin", "state": "linked"}) == {"ok": False}   # not offered here
    assert _post(base + "/api/social", {"id": "google", "state": "hacked"}) == {"ok": False}
    soc = {s["id"]: s for s in json.loads(_get(base + "/api/state")[2])["social"]}
    assert soc["google"]["state"] == "linked" and soc["facebook"]["state"] == "wanted" and soc["x"]["state"] == "ask"


def test_services_endpoint_lists_the_fleet_apps(live):
    import gc
    base, _ = live
    for a in [o for o in gc.get_objects() if isinstance(o, server.App)]:
        a.services_view = lambda: [{"id": "svc:8090", "name": "server", "project": "alpha", "port": 8090, "url": "http://127.0.0.1:8090/", "up": True}]
        a._cache.clear()
    assert json.loads(_get(base + "/api/services")[2])[0]["project"] == "alpha"


def test_board_endpoint_filters_by_project_and_shows_the_confidential_familys_items(live):
    """CFG-1339: the family's backlog is on his board like any other's (before: named under "not shown (confidential)")."""
    import gc
    base, tmp = live
    (tmp / "demo").mkdir(exist_ok=True)
    (tmp / "demo" / "backlog.md").write_text("- [ ] [P1] `DEM-1` **Ship it**\n- [>] [P2] `DEM-2` **Doing it**\n")
    (tmp / "s").mkdir(exist_ok=True)
    (tmp / "s" / "backlog.md").write_text("- [ ] [P1] `SEC-1` **Secret work**\n")
    for a in [o for o in gc.get_objects() if isinstance(o, server.App)]:
        a._cache.clear()
    b = json.loads(_get(base + "/api/board")[2])
    assert {(c["project"], c["id"], c["state"]) for c in b["cards"]} == {("demo", "DEM-1", "selected"), ("demo", "DEM-2", "progress"),
                                                                        ("secretproj", "SEC-1", "selected")}
    assert b["confidential"] == [] and "Secret work" in json.dumps(b)
    assert [c["id"] for c in json.loads(_get(base + "/api/board?project=secretproj")[2])["cards"]] == ["SEC-1"]


def test_calendar_days_parameter_is_capped(live):
    import gc
    from aos import calendar
    base, _ = live
    asked = []
    for a in [o for o in gc.get_objects() if isinstance(o, server.App)]:
        a.agenda = calendar.Agenda(runner=lambda argv: asked.append(argv[-1]) or (0, "", ""), script="/x")
        a._cache.clear()
    _get(base + "/api/calendar?days=42")
    _get(base + "/api/calendar?days=9999")
    _get(base + "/api/calendar?days=x")
    assert asked == ["42", "62", "7"]


def use_remote_z8(loaded=True):
    """Every App's view of a remote GPU machine (a Z8 named by an installation's overlay, CFG-1314)."""
    import gc
    for a in [o for o in gc.get_objects() if isinstance(o, server.App)]:
        a.remote_load = (lambda host: {"cpu": {"total": 40.0, "cores": [30.0, 50.0]}, "memory": {"pct": 25.0},
                                       "gpus": [{"index": 0, "name": "RTX PRO 4500", "used": 21800, "total": 32623, "util": 12, "temp": 41},
                                                {"index": 1, "name": "RTX PRO 4500", "used": 30100, "total": 32623, "util": 88, "temp": 63}]}) \
            if loaded else (lambda host: None)
        a.remote_lease_raw = lambda res: {"capacity": 32000, "used": 21500, "free": 10500, "active": [], "queue": []} if res == "gpu:z8-0" else None
        a._cache.clear()


def use_this_pc(monkeypatch):
    import gc
    from aos import infra
    monkeypatch.setattr(infra, "collect", lambda resource=None: {"leases": {"used": 1}, "jobs": [], "accounts": [], "disks": [], "gpu": None, "home": {}})
    for a in [o for o in gc.get_objects() if isinstance(o, server.App)]:
        a.live_load = lambda: {"cpu": {"total": 12.5, "cores": [10.0, 15.0]}, "memory": {"pct": 40.0}, "gpu": None, "scope": "this PC"}
        a.infrastructure = lambda: {"hosts": [{"name": "vps", "up": True, "ms": 30}], "afd": True}
        a.home = lambda: {"automation": {"connected": False}, "devices": []}
        a._cache.clear()


def test_home_performance_infrastructure_endpoints(live, monkeypatch):
    base, _ = live
    use_this_pc(monkeypatch)
    use_remote_z8()   # a remote machine answers, but the public AFOS names none to ask (CFG-1314: the overlay's)
    p = json.loads(_get(base + "/api/performance")[2])
    assert p["cpu"]["cores"] == [10.0, 15.0] and p["leases"] == {"used": 1} and "home" not in p
    assert p["machines"] == []
    assert json.loads(_get(base + "/api/infrastructure")[2])["hosts"][0]["name"] == "vps"
    assert json.loads(_get(base + "/api/home")[2])["automation"]["connected"] is False


def test_calendar_endpoint_serves_the_agenda_or_its_error(live):
    import gc
    from aos import calendar
    base, _ = live
    out = ["Thu 03.12.2026\n  10:00–11:00  Review (Room 1)\n", ""]
    for a in [o for o in gc.get_objects() if isinstance(o, server.App)]:
        a.agenda = calendar.Agenda(runner=lambda argv: (1 if out[1] else 0, out[0], out[1]), script="/x")
        a._cache.clear()
    c = json.loads(_get(base + "/api/calendar")[2])
    assert c["days"][0]["events"][0]["title"] == "Review" and c["days"][0]["events"][0]["place"] == "Room 1"
    out[1] = "The calendar link was probably reset"
    for a in [o for o in gc.get_objects() if isinstance(o, server.App)]:
        a._cache.clear()
    assert json.loads(_get(base + "/api/calendar")[2]) == {"days": [], "error": "The calendar link was probably reset"}


class FakeVoice:
    def __init__(self, text):
        self.text = text

    def transcribe(self, data, ctype):
        return {"text": self.text, "language": "en"}


def test_listen_mode_voice_carries_the_trigger_word_and_the_message(live):
    import gc
    base, _ = live
    for a in [o for o in gc.get_objects() if isinstance(o, server.App)]:
        a.voice = FakeVoice("Coordinator, show me the week.")
    r = _post(base + "/api/voice?trigger=1", b"OggS", ctype="audio/webm")
    assert r["trigger"] == "Coordinator" and r["message"] == "show me the week." and r["persona"] == "persona:coordinator"
    for a in [o for o in gc.get_objects() if isinstance(o, server.App)]:
        a.voice = FakeVoice("just talking in the room")
    r = _post(base + "/api/voice?trigger=1", b"OggS", ctype="audio/webm")
    assert r["trigger"] is None and r["message"] == ""
    assert "trigger" not in _post(base + "/api/voice", b"OggS", ctype="audio/webm")


def test_voice_message_is_transcribed_audio_only_size_capped(live, monkeypatch):
    import gc
    from aos import voice
    base, _ = live
    seen = []

    class Fake:
        def transcribe(self, data, ctype):
            seen.append((data, ctype))
            return {"text": "people bigger", "language": "en"}
    for a in [o for o in gc.get_objects() if isinstance(o, server.App)]:
        a.voice = Fake()
    assert _post(base + "/api/voice", b"OggSdata", ctype="audio/webm;codecs=opus") == {"text": "people bigger", "language": "en"}
    assert seen == [(b"OggSdata", "audio/webm;codecs=opus")]
    with pytest.raises(urllib.error.HTTPError) as e:
        _post(base + "/api/voice", b"hello", ctype="text/plain")
    assert e.value.code == 415
    monkeypatch.setattr(server, "VOICE_MAX", 4)
    with pytest.raises(urllib.error.HTTPError) as e:
        _post(base + "/api/voice", b"OggSdata", ctype="audio/webm")
    assert e.value.code == 413 and len(seen) == 1
    assert voice.suffix("audio/webm") == ".webm"
