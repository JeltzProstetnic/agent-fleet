"""CFG-1373 (UN-138): layout by drag and drop, the server's half. Every column is a parent container with a stable id kept in
the desktop's learned state: the Columns desk's three base columns plus the ones the user spawns (c<n>, __cols__), the
mosaic's columns (m<n>, __mosaic__.cols, each its rows of one widget or a side-by-side pair); a chat tab dragged out of the
chat is a pane, its own widget (pane-<n>, __panes__), placed like any other and back in the tab row on its × . A desktop
saved before CFG-1373 reads exactly as it did."""
import json
import threading
import urllib.error
import urllib.request

import pytest

import server
from aos import edges, layout, panes

AREAS = {"projects", "people", "next", "topics", "entertainment", "chat", "team"}
MCOLS = [{"id": "m1", "rows": [["projects", "people"], ["entertainment"]]}, {"id": "m2", "rows": [["chat"]]},
         {"id": "m3", "rows": [["next"], ["topics"]]}]


# ---- the Columns desk: the base three always, extra columns the user spawned ----
def test_cols_of_keeps_the_base_three_and_valid_extra_columns_in_order():
    assert layout.cols_of({}) == ["left", "center", "right"]
    assert layout.cols_of({"__cols__": ["center", "c2", "left", "right", "c1"]}) == ["center", "c2", "left", "right", "c1"]
    # a hand edit never breaks the desk: junk out, a missing base column back, duplicates once
    assert layout.cols_of({"__cols__": ["c1", "evil", "left", "c1", 5, "right"]}) == ["c1", "left", "right", "center"]
    assert layout.cols_of({"__cols__": "left"}) == ["left", "center", "right"]


def test_apply_takes_a_spawned_column_its_widgets_and_its_width():
    ok, out = layout.apply({}, {"cols": ["left", "c1", "center", "right"], "order": ["projects", "people", "next"],
                                "sides": {"people": "c1"}, "widths": {"c1": 0.2}}, AREAS)
    assert ok, "a new column with a widget"
    assert out["__cols__"] == ["left", "c1", "center", "right"] and out["__side__"] == {"people": "c1"} and out["__widths__"] == {"c1": 0.2}
    ok, out2 = layout.apply(out, {"sides": {"topics": "c1"}}, AREAS)   # the stored columns decide when none are posted
    assert ok and out2["__side__"] == {"people": "c1", "topics": "c1"}


@pytest.mark.parametrize("body", [
    {"cols": ["left", "c1", "center", "right", "c1"]},              # a column twice
    {"cols": ["left", "center"]},                                    # a base column missing
    {"cols": ["left", "center", "right", "middle"]},                 # not a column id
    {"cols": ["left", "center", "right", "c"]},
    {"cols": ["left", "center", "right", "c1", "c2", "c3", "c4", "c5", "c6"]},   # more than eight columns
    {"sides": {"people": "c1"}},                                     # a column that is not there
    {"widths": {"c9": 0.2}},
    {"cols": ["left", "c1", "center", "right"], "sides": {"people": "c2"}},
])
def test_apply_refuses_columns_that_do_not_fit(body):
    ok, out = layout.apply({"__cols__": ["left", "center", "right"]}, body, AREAS)
    assert not ok and out == {"__cols__": ["left", "center", "right"]}


def test_the_view_drops_an_extra_column_no_widget_sits_in_and_its_width():
    learned = {"__cols__": ["left", "c1", "center", "c2", "right"], "__side__": {"people": "c2"}, "__widths__": {"c1": 0.1, "c2": 0.2, "left": 0.3}}
    v = layout.view(learned, "d-x")
    assert v["cols"] == ["left", "center", "c2", "right"]
    assert v["widths"] == {"c2": 0.2, "left": 0.3}


def test_posting_columns_without_an_extra_one_forgets_its_width():
    ok, out = layout.apply({"__cols__": ["left", "c1", "center", "right"], "__widths__": {"c1": 0.2, "left": 0.3}},
                           {"cols": ["left", "center", "right"]}, AREAS)
    # its share goes to the columns that stay (the user 2026-12-10: "tons of unclaimable space right of my rightmost usable column")
    assert ok and out["__widths__"] == {"left": 0.5}


# ---- the mosaic's columns ----
def test_apply_mosaic_keeps_the_mosaics_columns_and_reads_them_back():
    ok, out = layout.apply_mosaic({}, {"cols": MCOLS, "order": ["projects", "people", "entertainment", "chat", "next", "topics"]}, AREAS)
    assert ok and out["__mosaic__"]["cols"] == MCOLS
    assert layout.mosaic_of(out)["cols"] == MCOLS
    assert layout.view(out, "default")["mosaic"]["cols"] == MCOLS


def test_a_mosaic_saved_before_columns_reads_exactly_as_it_did():
    old = {"__mosaic__": {"order": ["projects", "chat"], "ratios": {"people": 1.2}, "hover": {}}, "__mode__": "mosaic"}
    assert layout.view(old, "default")["mosaic"] == {"order": ["projects", "chat"], "ratios": {"people": 1.2}, "hover": {}}
    ok, out = layout.apply_mosaic(old, {"ratios": {"topics": 2.0}}, AREAS)
    assert ok and "cols" not in out["__mosaic__"], "no columns written until the page adopts them"
    assert layout.view({}, "default")["cols"] == ["left", "center", "right"]


@pytest.mark.parametrize("cols", [
    [{"id": "m1", "rows": [["projects"]]}, {"id": "m1", "rows": [["people"]]}],     # an id twice
    [{"id": "x1", "rows": [["projects"]]}],                                         # not a mosaic column id
    [{"id": "m1", "rows": [["projects"]]}, {"id": "m2", "rows": [["projects"]]}],   # a widget in two columns
    [{"id": "m1", "rows": [["chat"], ["people"]]}],                                 # the chat is alone in its column
    [{"id": "m1", "rows": [["chat", "people"]]}],
    [{"id": "m1", "rows": [["evil"]]}],
    [{"id": "m1", "rows": [["team"]]}],                                             # the team is a strip inside the chat
    [{"id": "m1", "rows": []}],                                                     # an empty column
    [{"id": "m1", "rows": [[]]}],
    [{"id": "m1", "rows": [["projects", "people", "topics"]]}],                     # a row holds one widget or a pair
    [{"id": "m1", "rows": [["projects"]], "extra": 1}],
    {"id": "m1", "rows": [["projects"]]},
])
def test_apply_mosaic_refuses_columns_that_do_not_fit(cols):
    ok, out = layout.apply_mosaic({}, {"cols": cols}, AREAS)
    assert not ok and out == {}


def test_closing_filling_and_forgetting_keep_the_mosaics_columns_whole():
    start = {"__mode__": "mosaic", "__mosaic__": {"order": ["projects", "people", "entertainment", "chat", "next", "topics"], "ratios": {},
                                                    "hover": {}, "cols": MCOLS}}
    order = start["__mosaic__"]["order"]
    ok, out, eid = layout.close_widget(start, {"key": "people", "order": order}, AREAS, "default")
    assert ok and eid == "empty-1"
    assert out["__mosaic__"]["cols"][0] == {"id": "m1", "rows": [["projects", "empty-1"], ["entertainment"]]}, "the empty widget in its place"
    ok, out = layout.fill_widget(out, {"id": "empty-1", "key": "topics", "order": out["__mosaic__"]["order"]}, AREAS, "default")
    assert ok
    assert out["__mosaic__"]["cols"] == [{"id": "m1", "rows": [["projects", "topics"], ["entertainment"]]}, {"id": "m2", "rows": [["chat"]]},
                                         {"id": "m3", "rows": [["next"]]}], "topics moved into the place, out of its old column"
    gone = layout.forget_places(out, "next")
    assert [c["id"] for c in gone["__mosaic__"]["cols"]] == ["m1", "m2"], "a column emptied for good goes"


# ---- panes: a chat tab as its own widget ----
def test_a_pane_is_added_once_per_tab_and_counts_as_a_widget():
    learned, pid = panes.add({}, "cfg-agent-fleet", coordinator="cfg-agent-fleet-coord")
    assert pid == "pane-1" and panes.panes_of(learned) == {"pane-1": {"tab": "cfg-agent-fleet"}}
    again, same = panes.add(learned, "cfg-agent-fleet")
    assert same == "pane-1" and again == learned
    learned, p2 = panes.add(learned, "persona:companion")
    assert p2 == "pane-2"
    assert {"pane-1", "pane-2"} <= layout.widgets(AREAS, learned)


@pytest.mark.parametrize("tab", ["", None, 5, "x" * 81, "coord"])
def test_a_pane_refuses_bad_tabs_and_the_coordinators(tab):
    learned, pid = panes.add({}, tab, coordinator="coord")
    assert pid is None and learned == {}


def test_panes_stop_at_their_cap():
    learned = {}
    for i in range(panes.MAX_PANES):
        learned, pid = panes.add(learned, f"t{i}")
        assert pid
    assert panes.add(learned, "one-more") == (learned, None)


def test_pane_add_places_the_browsers_tab_in_a_new_column_in_columns_and_in_the_mosaic():
    # CFG-1494: a session's or a persona chat's tab dragged out is a chat widget (tests/test_chatw_out.py); the docked browser's
    # tab is the one that is still a pane — a browser widget each time (CFG-1449)
    body = {"op": "add", "tab": "web:dock", "layout": {"cols": ["left", "c1", "center", "right"], "order": ["projects", "pane:new"], "sides": {"pane:new": "c1"}}}
    ok, out, pid, why = layout.pane_add({}, body, AREAS, coordinator="coord")
    assert ok and pid == "pane-1" and why is None
    assert out["__side__"] == {"pane-1": "c1"} and out["__cols__"] == ["left", "c1", "center", "right"] and out["__order__"] == ["projects", "pane-1"]
    mos = {"op": "add", "tab": "web:dock", "mosaic": {"cols": [{"id": "m1", "rows": [["chat"]]}, {"id": "m2", "rows": [["pane:new"]]}]}}
    ok, out, pid, _ = layout.pane_add(out, mos, AREAS)
    assert ok and pid == "pane-2" and out["__mosaic__"]["cols"][1] == {"id": "m2", "rows": [["pane-2"]]}
    ok, out, pid, _ = layout.pane_add(out, {"op": "add", "tab": "web:dock", "edge": "left"}, AREAS)
    assert ok and edges.edges_of(out) == {"left": "pane-3"}


def test_pane_add_refuses_all_of_it_when_its_place_does_not_fit():
    for body in ({"op": "add", "tab": "waity", "layout": {"sides": {"pane:new": "c7"}}},
                 {"op": "add", "tab": "waity", "mosaic": {"cols": [{"id": "m1", "rows": [["chat", "pane:new"]]}]}},
                 {"op": "add", "tab": "waity", "edge": "middle"}):
        ok, out, pid, why = layout.pane_add({"__edges__": {}}, body, AREAS)
        assert not ok and pid is None and why and out == {"__edges__": {}}


def test_pane_remove_forgets_every_place_and_gives_the_tab_back():
    _, learned, _, _ = layout.pane_add({}, {"op": "add", "tab": "web:dock", "layout": {"cols": ["left", "c1", "center", "right"], "sides": {"pane:new": "c1"},
                                                                                       "order": ["pane:new"], "heights": {"pane:new": 0.5}}}, AREAS)
    learned = edges.put(learned, "pane-1", "top", layout.widgets(AREAS, learned))[1]
    ok, out, tab = layout.pane_remove(learned, "pane-1")
    assert ok and tab == "web:dock"
    assert panes.panes_of(out) == {} and out["__side__"] == {} and out["__order__"] == [] and out["__heights__"] == {}
    assert edges.edges_of(out) == {}
    assert layout.view(out, "d-x")["cols"] == ["left", "center", "right"], "its emptied column is gone"
    assert layout.pane_remove(out, "pane-1") == (False, out, None)


# ---- over HTTP: the state, a pane's round trip, a reset ----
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


def _get(url):
    with urllib.request.urlopen(url, timeout=10) as r:
        return json.loads(r.read())


def _post(url, obj):
    req = urllib.request.Request(url, data=json.dumps(obj).encode(), headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return json.loads(r.read())
    except urllib.error.HTTPError as e:
        return json.loads(e.read())


def test_a_pane_round_trip_over_http_survives_a_reload_and_reset_forgets_it(live):
    st = _get(live + "/api/state")
    assert st["panes"] == {} and st["layout"]["cols"] == ["left", "center", "right"]
    # CFG-1494: the browser's tab is the one that is still a pane (a session's tab dragged out is a chat widget, tests/test_chatw_out.py)
    r = _post(live + "/api/panes", {"op": "add", "tab": "web:dock", "layout": {"cols": ["left", "center", "c1", "right"], "sides": {"pane:new": "c1"},
                                                                              "order": ["pane:new"]}})
    assert r == {"ok": True, "id": "pane-1"}
    st = _get(live + "/api/state")
    assert st["panes"] == {"pane-1": {"tab": "web:dock"}}
    assert st["layout"]["cols"] == ["left", "center", "c1", "right"] and st["areas"]["pane-1"]["side"] == "c1"
    # (CFG-1673, the user 2026-12-22: the Coordinator's Home tab moves like any other now — tested in test_chatw_out.py and
    # test_chatw2_chrome.py; the old "the Coordinator stays the chat's own" refusal is gone)
    assert _post(live + "/api/mosaic", {"cols": [{"id": "m1", "rows": [["chat"]]}, {"id": "m2", "rows": [["pane-1"], ["people"]]}]}) == {"ok": True}
    assert _get(live + "/api/state")["layout"]["mosaic"]["cols"][1] == {"id": "m2", "rows": [["pane-1"], ["people"]]}
    r = _post(live + "/api/panes", {"op": "remove", "id": "pane-1"})
    assert r["ok"] and r["tab"] == "web:dock"
    st = _get(live + "/api/state")
    assert st["panes"] == {} and "pane-1" not in st["areas"] and st["layout"]["cols"] == ["left", "center", "right"]
    assert st["layout"]["mosaic"]["cols"] == [{"id": "m1", "rows": [["chat"]]}, {"id": "m2", "rows": [["people"]]}]
    assert _post(live + "/api/panes", {"op": "remove", "id": "pane-1"})["ok"] is False
    assert _post(live + "/api/panes", {"op": "explode"})["ok"] is False
    assert _post(live + "/api/panes", {"op": "add", "tab": "demo"}) == {"ok": True, "id": "chatw-1"}   # a session's tab: a chat widget (CFG-1494)
    assert _get(live + "/api/state")["chatw"] == {"chatw-1": {"tabs": ["demo"], "active": "demo"}}
    _post(live + "/api/reset-layout", {})
    assert _get(live + "/api/state")["chatw"] == {} and _get(live + "/api/state")["panes"] == {}
