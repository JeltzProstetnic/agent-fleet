"""UN-084 / CFG-1206: the tiled mosaic in fixed mode — per-desktop layout mode (Columns | Mosaic), the mosaic's own
sequence, ratios and hover panels as learned layout, the Mixed desktop's Mosaic default, the migration of existing state
and "Reset layout" returning a desktop to its default."""
import json
import os
import threading
import urllib.request

import pytest

import server
from aos import desktops, layout
from aos.seeds import load_json

AREAS = {"projects", "people", "next", "topics", "entertainment", "chat", "team"}
HOVER = {"edge": "left", "pos": 0.4, "len": 0.2, "w": 0.3, "h": 0.5}
COLUMNS = {"__side__": {"topics": "left"}, "__order__": ["people", "projects", "topics"], "__widths__": {"left": 0.3, "center": 0.4, "right": 0.3}}


# ---- the model: mode per desktop, the mosaic's parts, validation ----
def test_the_default_desktop_starts_on_mosaic_every_other_on_columns():
    assert layout.default_mode("default") == "mosaic" and layout.default_mode("d-abc") == "columns"
    assert layout.mode_of({}, "default") == "mosaic" and layout.mode_of({}, "d-abc") == "columns"
    assert layout.mode_of({"__mode__": "columns"}, "default") == "columns"
    assert layout.mode_of({"__mode__": "mosaic"}, "d-abc") == "mosaic"
    assert layout.mode_of({"__mode__": "bogus"}, "d-abc") == "columns"   # a hand edit never breaks the desk


def test_apply_mosaic_merges_mode_order_ratios_and_hover_panels():
    ok, out = layout.apply_mosaic({"area:people": 1.3}, {"mode": "columns", "order": ["projects", "chat", "people", "empty-1"],
                                                         "ratios": {"people": 1.2, "chat": 0.45}, "hover": {"topics": HOVER}}, AREAS | {"empty-1"})
    assert ok and out["area:people"] == 1.3 and out["__mode__"] == "columns"
    assert out["__mosaic__"] == {"order": ["projects", "chat", "people", "empty-1"], "ratios": {"people": 1.2, "chat": 0.45}, "hover": {"topics": HOVER}}
    ok, out = layout.apply_mosaic(out, {"ratios": {"topics": 2.5}, "hover": {"topics": None, "next": HOVER}}, AREAS)
    assert ok and out["__mosaic__"]["ratios"] == {"people": 1.2, "chat": 0.45, "topics": 2.5}   # merged, not replaced
    assert out["__mosaic__"]["hover"] == {"next": HOVER}                                        # None takes a panel back
    assert out["__mosaic__"]["order"] == ["projects", "chat", "people", "empty-1"] and out["__mode__"] == "columns"
    ok, out = layout.apply_mosaic(out, {"mode": "mosaic"}, AREAS)
    assert ok and out["__mode__"] == "mosaic"


@pytest.mark.parametrize("body", [
    {"mode": "mural"},
    {"mode": 1},
    {"order": ["projects", "evil"]},
    {"order": ["projects", "team"]},            # the team is a strip inside the chat, never a mosaic item
    {"order": ["projects", "projects"]},
    {"order": "projects"},
    {"ratios": {"people": 0.4}},                # outside 0.45–2.5
    {"ratios": {"people": 2.6}},
    {"ratios": {"people": "1"}},
    {"ratios": {"people": True}},
    {"ratios": {"evil": 1.0}},
    {"hover": {"topics": {"edge": "middle", "pos": 0.4, "len": 0.2, "w": 0.3, "h": 0.5}}},
    {"hover": {"topics": {"edge": "left", "pos": 1.4, "len": 0.2, "w": 0.3, "h": 0.5}}},
    {"hover": {"topics": {"edge": "left", "pos": 0.4, "len": 0.2}}},
    {"hover": {"topics": "left"}},
    {"hover": {"evil": HOVER}},
    {"hover": {"chat": HOVER}},                 # the chat never leaves the mosaic
    {"ratios": {"people": 1.0}, "mode": "nope"},   # one bad part: nothing changes
    [],
])
def test_apply_mosaic_refuses_anything_invalid_and_changes_nothing(body):
    start = {"__mode__": "mosaic", "__mosaic__": {"order": ["projects"], "ratios": {}, "hover": {}}}
    ok, out = layout.apply_mosaic(start, body, AREAS)
    assert not ok and out == start


def test_an_empty_widget_removed_leaves_the_mosaic_too():
    l, eid = layout.add_empty({"__mosaic__": {"order": ["projects"], "ratios": {}, "hover": {}}})
    ok, l = layout.apply_mosaic(l, {"order": ["projects", eid], "ratios": {eid: 1.5}, "hover": {eid: HOVER}}, AREAS | {eid})
    assert ok
    ok, l = layout.remove_empty(l, eid)
    assert ok and l["__mosaic__"] == {"order": ["projects"], "ratios": {}, "hover": {}}


def test_view_carries_mode_default_mode_and_the_mosaic():
    assert layout.view({}, "default") == {"order": [], "cols": ["left", "center", "right"], "widths": {}, "heights": {}, "empty": [], "sections": {},
                                          "mode": "mosaic", "default_mode": "mosaic", "mosaic": {"order": [], "ratios": {}, "hover": {}}}
    v = layout.view({"__mode__": "mosaic", "__mosaic__": {"order": ["chat"], "ratios": {"chat": 1.0}, "hover": {}}}, "d-x")
    assert v["mode"] == "mosaic" and v["default_mode"] == "columns" and v["mosaic"]["order"] == ["chat"]
    assert layout.view({"__mosaic__": "garbage"}, "d-x")["mosaic"] == {"order": [], "ratios": {}, "hover": {}}


# ---- desktops: the migration of existing state, forks, reset ----
def _state_with_desktops(tmp_path):
    state = str(tmp_path / "state")
    os.makedirs(os.path.join(state, "desktops", "default"))
    os.makedirs(os.path.join(state, "desktops", "d-aaaa"))
    os.makedirs(os.path.join(state, "desktops", "d-bbbb"))
    with open(os.path.join(state, "desktops", "default", "learned.json"), "w") as fh:
        json.dump(dict(COLUMNS, **{"project:alpha": 1.69}), fh)
    with open(os.path.join(state, "desktops", "d-aaaa", "learned.json"), "w") as fh:
        json.dump(COLUMNS, fh)
    with open(os.path.join(state, "desktops.json"), "w") as fh:
        json.dump({"active": "d-aaaa", "order": ["default", "d-aaaa", "d-bbbb"], "desktops": {
            "default": {"name": "Mixed", "icon": "home"}, "d-aaaa": {"name": "Work", "icon": "briefcase"}, "d-bbbb": {"name": "Bare", "icon": "star"}}}, fh)
    return state


def test_existing_state_migrates_once_mixed_becomes_mosaic_the_others_stay_columns(tmp_path):
    state = _state_with_desktops(tmp_path)
    d = desktops.Desktops(state)
    mixed = load_json(d.path("default", "learned.json"), None)
    assert mixed["__mode__"] == "mosaic" and {k: v for k, v in mixed.items() if k != "__mode__"} == dict(COLUMNS, **{"project:alpha": 1.69})
    ivo = load_json(d.path("d-aaaa", "learned.json"), None)
    assert ivo["__mode__"] == "columns" and {k: v for k, v in ivo.items() if k != "__mode__"} == COLUMNS
    assert not os.path.exists(d.path("d-bbbb", "learned.json")) and d.mode("d-bbbb") == "columns"   # no file: the default applies
    assert d.mode("default") == "mosaic" and d.mode("d-aaaa") == "columns" and d.active() == "d-aaaa"
    assert load_json(d.index_path(), None)["version"] == 2
    # once: a later choice is never undone by the next start
    ok, l = layout.apply_mosaic(load_json(d.path("default", "learned.json"), {}), {"mode": "columns"}, AREAS)
    with open(d.path("default", "learned.json"), "w") as fh:
        json.dump(l, fh)
    d2 = desktops.Desktops(state)
    assert d2.migrate_modes() is False and d2.mode("default") == "columns"


def test_a_fresh_state_dir_opens_mixed_in_mosaic_without_writing_a_file(tmp_path):
    d = desktops.Desktops(str(tmp_path / "state"))
    assert d.mode("default") == "mosaic" and not os.path.exists(d.path("default", "learned.json"))
    assert d.mode("nope") == "columns"


def test_a_fork_starts_on_columns_but_keeps_the_mosaic_arrangement(tmp_path):
    state = _state_with_desktops(tmp_path)
    d = desktops.Desktops(state)
    ok, l = layout.apply_mosaic(load_json(d.path("default", "learned.json"), {}), {"order": ["chat", "projects"], "ratios": {"projects": 1.4}}, AREAS)
    with open(d.path("default", "learned.json"), "w") as fh:
        json.dump(l, fh)
    new = d.fork("default", "Copy", "star")
    got = load_json(d.path(new, "learned.json"), None)
    assert "__mode__" not in got and d.mode(new) == "columns"                                  # every other desktop starts on Columns
    assert got["__mosaic__"] == {"order": ["chat", "projects"], "ratios": {"projects": 1.4}, "hover": {}}   # switched to Mosaic it looks like its source
    assert got["__widths__"] == COLUMNS["__widths__"] and got["project:alpha"] == 1.69


# ---- through the server ----
@pytest.fixture
def live(tmp_path):
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| demo | P1 | — | `~/demo` | x | w | code | active | n |\n")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"),
                        port=0, model_url="http://127.0.0.1:9", brain="openai")
    httpd = server.make_server(cfg)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield f"http://127.0.0.1:{httpd.server_address[1]}"
    httpd.shutdown()


def _state(base):
    with urllib.request.urlopen(base + "/api/state", timeout=10) as r:
        return json.loads(r.read())["layout"]


def _post(url, obj):
    req = urllib.request.Request(url, data=json.dumps(obj).encode(), headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.loads(r.read())


def test_the_mosaic_round_trips_survives_a_reload_and_reset_returns_to_the_default(live):
    L = _state(live)
    assert L["mode"] == "mosaic" and L["default_mode"] == "mosaic" and L["mosaic"] == {"order": [], "ratios": {}, "hover": {}}
    assert _post(live + "/api/mosaic", {"order": ["projects", "people", "chat", "next", "topics", "entertainment"],
                                        "ratios": {"topics": 1.6}, "hover": {"entertainment": HOVER}}) == {"ok": True}
    L = _state(live)   # a reload reads the same state
    assert L["mosaic"] == {"order": ["projects", "people", "chat", "next", "topics", "entertainment"], "ratios": {"topics": 1.6}, "hover": {"entertainment": HOVER}}
    assert _post(live + "/api/mosaic", {"ratios": {"topics": 7}}) == {"ok": False}
    assert _state(live)["mosaic"]["ratios"] == {"topics": 1.6}
    assert _post(live + "/api/mosaic", {"mode": "columns"}) == {"ok": True}
    assert _state(live)["mode"] == "columns" and _state(live)["default_mode"] == "mosaic"
    _post(live + "/api/reset-layout", {})
    L = _state(live)
    assert L["mode"] == "mosaic" and L["mosaic"] == {"order": [], "ratios": {}, "hover": {}}


def test_another_desktop_opens_in_columns_and_each_keeps_its_own_mode(live):
    new = _post(live + "/api/desktops/fork", {"name": "Second", "icon": "star"})["id"]
    L = _state(live)
    assert L["mode"] == "columns" and L["default_mode"] == "columns"
    assert _post(live + "/api/mosaic", {"mode": "mosaic", "ratios": {"people": 2.0}}) == {"ok": True}
    assert _state(live)["mode"] == "mosaic"
    _post(live + "/api/desktops/switch", {"id": "default"})
    assert _state(live)["mode"] == "mosaic" and _state(live)["mosaic"]["ratios"] == {}      # the Mixed desktop's own
    _post(live + "/api/mosaic", {"mode": "columns"})
    _post(live + "/api/desktops/switch", {"id": new})
    assert _state(live)["mode"] == "mosaic" and _state(live)["mosaic"]["ratios"] == {"people": 2.0}
    _post(live + "/api/reset-layout", {})
    assert _state(live)["mode"] == "columns"                                                  # its default
    _post(live + "/api/desktops/switch", {"id": "default"})
    assert _state(live)["mode"] == "columns"                                                  # the switch made there stays
