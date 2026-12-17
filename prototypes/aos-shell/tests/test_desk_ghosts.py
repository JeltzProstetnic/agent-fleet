"""The user 2026-12-10 ~17:1x, verbatim: "layout is broken. creating a new coordinator just moves it, removing last widget from a
column doesnt replace it with an empty widget, so the column stays as a ghost and can neither be used nor filled. fix in place
now, i want 4 colums with two coordinator tabs" — the server's half.

- A column the user spawned (c<n>) whose last shown widget went — removed, dragged away, hidden, folded onto an edge — holds an
  empty widget, whose picker fills it: the state read gives it one (layout.unghost), so a ghost left by any path or an older
  file is filled too. Removing that empty widget removes the column.
- "Chat" picked in an empty widget while the chat is on the desk is a chat widget of its own in that place (CFG-1455, the user
  2026-12-11: "i need a mirror of the chat widget, so i can have two consoles ore chats of different projects side by side") —
  its own tabs, kept with the desktop; the chat stays where it is. (Before: CFG-1433's second Coordinator pane.)"""
import json
import threading
import urllib.error
import urllib.request

import pytest

import server
from aos import chatwidgets, dock, layout, panes

AREAS = set(layout.MOVABLE + layout.FIXED)
COLS, MOS = "d-x", "default"   # a fork starts on Columns, the Mixed desktop on Mosaic
BASE_ORDER = ["projects", "people", "next", "topics", "entertainment"]


# ---- a column whose last widget went holds an empty widget ----
def test_a_spawned_column_no_widget_is_shown_in_gets_an_empty_widget_once():
    ghost = {"__cols__": ["left", "c1", "center", "c2", "right"], "__side__": {"people": "c2"}, "__order__": ["projects", "people"]}
    out = layout.unghost(ghost, AREAS, COLS)
    assert out["__empty__"] == ["empty-1"] and out["__side__"] == {"people": "c2", "empty-1": "c1"}
    assert out["__cols__"] == ghost["__cols__"] and out["__order__"] == ["projects", "people", "empty-1"]
    assert layout.view(out, COLS)["cols"] == ["left", "c1", "center", "c2", "right"], "the column is on the desk, fillable"
    assert layout.unghost(out, AREAS, COLS) == out, "once is enough"


@pytest.mark.parametrize("off", ["hidden", "edge", "forgotten"])
def test_a_column_whose_widgets_are_all_off_the_desk_is_a_ghost_too(off):
    l = {"__cols__": ["left", "c1", "center", "right"], "__side__": {"people": "c1"}}
    if off == "hidden":
        l["__hidden__"] = ["area:people"]
    elif off == "edge":
        l["__edges__"] = {"left": "people"}
    else:
        l["__side__"] = {"pane-9": "c1"}   # a pane no longer there
    out = layout.unghost(l, AREAS, COLS)
    assert out["__side__"]["empty-1"] == "c1" and out["__empty__"] == ["empty-1"]


def test_the_base_columns_and_the_mosaic_are_left_as_they_are():
    emptied_left = {"__cols__": ["left", "center", "right"], "__side__": {"projects": "right", "people": "right"}}
    assert layout.unghost(emptied_left, AREAS, COLS) == emptied_left   # a base column hides while empty, as before
    shown = {"__cols__": ["left", "c1", "center", "right"], "__side__": {"people": "c1"}}
    assert layout.unghost(shown, AREAS, COLS) == shown
    ghost = {"__cols__": ["left", "c1", "center", "right"]}
    assert layout.unghost(ghost, AREAS, MOS) == ghost, "the mosaic draws no Columns column: no empty tile there"
    assert layout.unghost(dict(ghost, __mode__="mosaic"), AREAS, COLS) == dict(ghost, __mode__="mosaic")


def test_at_the_empty_widget_cap_a_ghost_column_goes_with_its_width():
    full = {}
    for _ in range(layout.MAX_EMPTY):
        full, _eid = layout.add_empty(full)
    l = dict(full, __cols__=["left", "c1", "center", "right"], __widths__={"c1": 0.2, "left": 0.3})
    out = layout.unghost(l, AREAS, COLS)
    assert out["__cols__"] == ["left", "center", "right"] and out["__widths__"] == {"left": 0.5}   # its share stays on the desk
    assert out["__empty__"] == full["__empty__"]


def test_a_panes_x_on_the_last_widget_of_a_column_leaves_an_empty_widget_there():
    # CFG-1494: the browser's tab is the one that is still a pane (a session's tab dragged out is a chat widget, tests/test_chatw_out.py)
    _, l, pid, _ = layout.pane_add({}, {"tab": "web:dock", "layout": {"cols": ["left", "c1", "center", "right"], "sides": {"pane:new": "c1"},
                                                                      "order": ["pane:new"]}}, AREAS)
    ok, l, _tab = layout.pane_remove(l, pid)
    out = layout.unghost(l, AREAS, COLS)
    assert ok and out["__side__"] == {"empty-1": "c1"} and layout.view(out, COLS)["cols"] == ["left", "c1", "center", "right"]


def test_removing_the_empty_widget_that_was_the_last_of_a_column_removes_the_column():
    l = {"__cols__": ["left", "c1", "center", "c2", "right"], "__empty__": ["empty-1", "empty-2"],
         "__side__": {"empty-1": "c1", "empty-2": "c2", "people": "c2", "projects": "c1"}, "__hidden__": ["area:projects"],
         "__widths__": {"c1": 0.2, "c2": 0.25}}
    ok, out = layout.remove_empty(l, "empty-1")   # only a hidden widget is left in c1: nothing to show there
    assert ok and out["__cols__"] == ["left", "center", "c2", "right"] and out["__widths__"] == {"c2": 0.45}
    ok, out = layout.remove_empty(out, "empty-2")   # People still sits in c2
    assert ok and out["__cols__"] == ["left", "center", "c2", "right"] and out["__empty__"] == []
    left = {"__empty__": ["empty-1"], "__side__": {"empty-1": "left", "projects": "right", "people": "right"}}
    ok, out = layout.remove_empty(left, "empty-1")   # a base column stays
    assert ok and "__cols__" not in out


# ---- a column that goes takes no share of the desk along (the user ~17:5x: "i still have tons of unclaimable space right of my
# rightmost usable column": the widths summed to 0.667 after a column went) ----
LIVE_W = {"left": 0.1337, "c1": 0.3332, "center": 0.1746, "c2": 0.1911, "right": 0.1674}


def _fills(w, cols):
    return set(w) == set(cols) and abs(sum(w.values()) - 1.0) < 0.001


def test_columns_posted_without_one_rescale_the_others_to_fill_the_desk():
    ok, out = layout.apply({"__cols__": ["left", "c1", "center", "c2", "right"], "__widths__": LIVE_W}, {"cols": ["left", "center", "c2", "right"]}, AREAS)
    w = out["__widths__"]
    assert ok and _fills(w, ["left", "center", "c2", "right"]), w
    assert abs(w["left"] / w["center"] - LIVE_W["left"] / LIVE_W["center"]) < 0.001, "each keeps its share of the others"


def test_a_column_removed_with_its_last_empty_widget_or_at_the_cap_rescales_the_others():
    l = {"__cols__": ["left", "c1", "center", "right"], "__empty__": ["empty-1"], "__side__": {"empty-1": "c1"},
         "__widths__": {"left": 0.2, "c1": 0.2, "center": 0.4, "right": 0.2}}
    ok, out = layout.remove_empty(l, "empty-1")
    assert ok and out["__widths__"] == {"left": 0.25, "center": 0.5, "right": 0.25}
    full = {}
    for _ in range(layout.MAX_EMPTY):
        full, _eid = layout.add_empty(full)
    out = layout.unghost(dict(full, __cols__=l["__cols__"], __widths__=l["__widths__"]), AREAS, COLS)
    assert out["__cols__"] == ["left", "center", "right"] and out["__widths__"] == {"left": 0.25, "center": 0.5, "right": 0.25}


# ---- "Chat" in an empty widget: a chat widget of its own (CFG-1455, replacing CFG-1433's second Coordinator). The user
# 2026-12-11, verbatim: "strictly i dont need a mirror of the coordinator, i need a mirror of the chat widget, so i can have two
# consoles ore chats of different projects side by side" ----
def _empty_in(col, start=None):
    l, eid = layout.add_empty(start or {"__cols__": ["left", "center", "c1", "right"]})
    return dict(l, __side__=dict(l.get("__side__", {}), **{eid: col})), eid


def test_the_chat_picked_while_it_is_on_the_desk_is_a_chat_widget_of_its_own_in_that_place():
    l, eid = _empty_in("c1")
    order = BASE_ORDER + [eid]
    ok, out = layout.fill_widget(l, {"id": eid, "key": "chat", "order": order, "side": "c1"}, AREAS, COLS, coordinator="cfg-agent-fleet")
    assert ok and out["__cols__"] == ["left", "center", "c1", "right"], "the chat stays in its column"
    assert panes.panes_of(out) == {}, "no second Coordinator pane any more"
    assert chatwidgets.of(out) == {"chatw-1": {"tabs": [], "active": None}}
    assert out["__side__"] == {"chatw-1": "c1"} and out["__order__"] == BASE_ORDER + ["chatw-1"] and out["__empty__"] == []
    assert layout.view(layout.unghost(out, AREAS, COLS), COLS)["cols"] == ["left", "center", "c1", "right"]
    # picked again in another empty widget: another chat widget there — the first one stays where it is
    l2, e2 = _empty_in("left", out)
    ok, out2 = layout.fill_widget(l2, {"id": e2, "key": "chat", "order": ["projects", e2] + BASE_ORDER[1:] + ["chatw-1"], "side": "left"},
                                  AREAS, COLS, coordinator="cfg-agent-fleet")
    assert ok and set(chatwidgets.of(out2)) == {"chatw-1", "chatw-2"}
    assert out2["__side__"]["chatw-1"] == "c1" and out2["__side__"]["chatw-2"] == "left"


def test_a_chat_widget_in_the_mosaic_takes_the_place_too():
    l, eid = layout.add_empty({})
    seq = ["projects", "people", "chat", eid, "next", "topics", "entertainment"]
    ok, out = layout.fill_widget(l, {"id": eid, "key": "chat", "order": seq}, AREAS, MOS, coordinator="coord")
    assert ok and panes.panes_of(out) == {} and list(chatwidgets.of(out)) == ["chatw-1"]
    assert out["__mosaic__"]["order"] == ["projects", "people", "chat", "chatw-1", "next", "topics", "entertainment"]


def test_a_chat_widget_closed_is_gone_and_an_empty_widget_keeps_its_place():
    l, eid = _empty_in("c1")
    ok, out = layout.fill_widget(l, {"id": eid, "key": "chat", "order": BASE_ORDER + [eid], "side": "c1"}, AREAS, COLS, coordinator="c")
    out = chatwidgets.set_tabs(out, "chatw-1", ["waity", "alpha"], "alpha")
    ok, out2, e2 = layout.close_widget(out, {"key": "chatw-1", "order": BASE_ORDER + ["chatw-1"], "side": "c1"}, AREAS, COLS)
    assert ok and e2 and chatwidgets.of(out2) == {} and out2["__side__"] == {e2: "c1"} and "chatw-1" not in out2["__order__"]
    assert "area:chatw-1" not in (out2.get("__hidden__") or []), "gone for good, not hidden: the picker makes new ones"


def test_a_chat_widgets_tabs_are_kept_clean():
    l, cid = chatwidgets.add({})
    assert cid == "chatw-1"
    out = chatwidgets.set_tabs(l, cid, ["waity", "waity", "persona:companion", "web:dock", "", "x" * 200, 7], "waity")
    assert chatwidgets.of(out) == {cid: {"tabs": ["waity", "persona:companion"], "active": "waity"}}, "one of each, no browser, no junk"
    assert chatwidgets.of(chatwidgets.set_tabs(out, cid, ["alpha"], "web:dock"))[cid] == {"tabs": ["alpha"], "active": "web:dock"}, \
        "its websites show when the browser is its active tab"
    assert chatwidgets.of(chatwidgets.set_tabs(out, cid, ["alpha"], "beta"))[cid]["active"] == "alpha", "an active tab it does not hold: its first"
    assert chatwidgets.of(chatwidgets.set_tabs(out, cid, [], None))[cid] == {"tabs": [], "active": None}
    assert chatwidgets.set_tabs(out, "chatw-9", ["a"], "a") == out, "no such widget: nothing changes"
    full = {}
    for _ in range(chatwidgets.MAX):
        full, _c = chatwidgets.add(full)
    assert chatwidgets.add(full) == (full, None)
    assert chatwidgets.of({"__chatw__": {"chatw-x": {}, "pane-1": {}, "chatw-2": {"tabs": "nope"}}}) == {"chatw-2": {"tabs": [], "active": None}}


# CFG-1455 follow-up (the user, Q-1455-B1: "Switch per widget"): each chat widget has a chat | console switch of its own, kept with
# its tabs; a record without one has never been switched (the page gives it the main chat's view once it draws it)
def test_a_chat_widget_keeps_its_own_chat_or_console_view():
    l, cid = chatwidgets.add({})
    out = chatwidgets.set_tabs(l, cid, ["waity"], "waity")
    assert chatwidgets.of(out)[cid] == {"tabs": ["waity"], "active": "waity"}, "never switched: no view of its own yet"
    out = chatwidgets.set_view(out, cid, "console")
    assert chatwidgets.of(out)[cid] == {"tabs": ["waity"], "active": "waity", "view": "console"}
    out = chatwidgets.set_tabs(out, cid, ["waity", "alpha"], "alpha")
    assert chatwidgets.of(out)[cid] == {"tabs": ["waity", "alpha"], "active": "alpha", "view": "console"}, "its tabs change, its view stays"
    assert chatwidgets.of(chatwidgets.set_view(out, cid, "chat"))[cid]["view"] == "chat"
    assert chatwidgets.set_view(out, cid, "loud") == out and chatwidgets.set_view(out, "chatw-9", "chat") == out, "a junk view, no such widget: nothing"
    assert chatwidgets.of({"__chatw__": {"chatw-1": {"tabs": [], "view": "x"}}}) == {"chatw-1": {"tabs": [], "active": None}}, "a junk stored view: none"


def test_a_chat_widgets_view_is_kept_over_http(live):
    assert _post(live + "/api/layout", {"cols": ["left", "center", "c1", "right"]}) == {"ok": True}
    eid = _get(live + "/api/state")["layout"]["empty"][0]
    assert _post(live + "/api/widget", {"op": "fill", "id": eid, "key": "chat", "order": BASE_ORDER + [eid], "side": "c1"})["ok"]
    assert _post(live + "/api/chatw", {"op": "view", "id": "chatw-1", "view": "console"}) == {"ok": True}
    assert _get(live + "/api/state")["chatw"] == {"chatw-1": {"tabs": [], "active": None, "view": "console"}}
    assert _post(live + "/api/chatw", {"op": "tabs", "id": "chatw-1", "tabs": ["demo"], "active": "demo"}) == {"ok": True}
    assert _get(live + "/api/state")["chatw"]["chatw-1"]["view"] == "console", "a tab change keeps the view"
    assert _post(live + "/api/chatw", {"op": "view", "id": "chatw-1", "view": "nope"})["ok"] is False
    assert _post(live + "/api/chatw", {"op": "view", "id": "chatw-5", "view": "chat"})["ok"] is False


def test_the_chat_closed_and_picked_comes_back_as_before():
    l, eid = layout.add_empty({"__cols__": ["left", "center", "right"], "__hidden__": ["area:chat"]})
    l = dict(l, __side__={eid: "right"})
    ok, out = layout.fill_widget(l, {"id": eid, "key": "chat", "order": BASE_ORDER + [eid], "side": "right"}, AREAS, COLS, coordinator="coord")
    assert ok and out["__hidden__"] == [] and panes.panes_of(out) == {} and out["__cols__"] == ["left", "right", "center"]


# ---- the user ~18:1x/~18:2x: "dragging the session tab back INTO the original coordinator chat widget didnt work and left behind
# a ghost area again", "it went into an additional new row in the layout" — a drop onto an empty widget fills its place ----
def test_the_browsers_tab_dropped_onto_an_empty_widget_is_a_pane_in_its_place():
    # CFG-1494: a session's tab dropped there is a chat widget in its place (tests/test_chatw_out.py); the browser's tab a pane
    l, eid = _empty_in("c1")
    ok, out, pid, why = layout.pane_add(l, {"op": "add", "tab": "web:dock", "fill": {"id": eid, "order": BASE_ORDER + [eid], "side": "c1"}}, AREAS, did=COLS)
    assert ok and pid == "pane-1" and why is None
    assert out["__side__"] == {"pane-1": "c1"} and out["__order__"] == BASE_ORDER + ["pane-1"] and out["__empty__"] == [], "no new row"
    l, eid = layout.add_empty({})
    seq = ["projects", "people", "chat", eid, "next", "topics", "entertainment"]
    ok, out, pid, _ = layout.pane_add(l, {"op": "add", "tab": "web:dock", "fill": {"id": eid, "order": seq}}, AREAS, did=MOS)
    assert ok and out["__mosaic__"]["order"] == ["projects", "people", "chat", "pane-1", "next", "topics", "entertainment"] and out["__empty__"] == []
    ok, same, pid, why = layout.pane_add(l, {"op": "add", "tab": "web:dock", "fill": {"id": "empty-9", "order": seq}}, AREAS, did=MOS)
    assert not ok and same == l and pid is None and why, "a place that is not there refuses all of it"


def test_a_pane_dropped_onto_an_empty_widget_takes_its_place_and_its_own_column_holds_an_empty_one():
    _, l, pid, _ = layout.pane_add({"__cols__": ["left", "c1", "center", "c2", "right"]},
                                   {"tab": "waity", "layout": {"sides": {"pane:new": "c1"}, "order": ["pane:new"]}}, AREAS)
    l, eid = layout.add_empty(l)
    l = dict(l, __side__=dict(l["__side__"], **{eid: "c2"}))
    ok, out = layout.fill_widget(l, {"id": eid, "key": pid, "order": [pid, eid], "side": "c2"}, AREAS, COLS)
    assert ok and out["__side__"] == {pid: "c2"} and out["__order__"] == [pid] and out["__empty__"] == []
    assert layout.unghost(out, AREAS, COLS)["__side__"] == {pid: "c2", "empty-1": "c1"}


# ---- over HTTP, on a Columns desk ----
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
    _APP["app"] = httpd.RequestHandlerClass.app
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{httpd.server_address[1]}"
    assert _post(base + "/api/mosaic", {"mode": "columns"}) == {"ok": True}
    yield base
    httpd.shutdown()


_APP = {}   # the live fixture's App, for what has no HTTP door of its own (the docked browser's places)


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


def test_a_ghost_already_stored_is_read_as_a_column_with_an_empty_widget(live):
    assert _post(live + "/api/layout", {"cols": ["left", "c1", "center", "c2", "right"], "sides": {"people": "c2"}}) == {"ok": True}
    st = _get(live + "/api/state")
    assert st["layout"]["cols"] == ["left", "c1", "center", "c2", "right"] and st["layout"]["empty"] == ["empty-1"]
    assert st["areas"]["empty-1"]["side"] == "c1"
    assert _get(live + "/api/state")["layout"]["empty"] == ["empty-1"], "kept, not one more per read"


def test_a_panes_x_over_http_leaves_an_empty_widget_and_its_x_removes_the_column(live):
    # CFG-1494: the browser's tab is the one that is still a pane (a session's tab dragged out is a chat widget, tests/test_chatw_out.py)
    r = _post(live + "/api/panes", {"op": "add", "tab": "web:dock", "layout": {"cols": ["left", "center", "c1", "right"], "sides": {"pane:new": "c1"},
                                                                              "order": ["pane:new"]}})
    assert r == {"ok": True, "id": "pane-1"}
    r = _post(live + "/api/panes", {"op": "remove", "id": "pane-1"})
    assert r["ok"] and r["tab"] == "web:dock"
    st = _get(live + "/api/state")
    assert st["layout"]["cols"] == ["left", "center", "c1", "right"] and st["layout"]["empty"] == ["empty-1"]
    assert st["areas"]["empty-1"]["side"] == "c1"
    assert _post(live + "/api/empty", {"op": "remove", "id": "empty-1"}) == {"ok": True}
    st = _get(live + "/api/state")
    assert st["layout"]["cols"] == ["left", "center", "right"] and st["layout"]["empty"] == []


def test_chat_picked_over_http_is_a_chat_widget_whose_tabs_are_kept(live):
    assert _post(live + "/api/layout", {"cols": ["left", "center", "c1", "right"]}) == {"ok": True}
    st = _get(live + "/api/state")   # the read gave the new column its empty widget
    coord, eid = st["coordinator"], st["layout"]["empty"][0]
    assert _post(live + "/api/widget", {"op": "fill", "id": eid, "key": "chat", "order": BASE_ORDER + [eid], "side": "c1"}) == {"ok": True, "key": "chatw-1"}
    st = _get(live + "/api/state")
    assert st["panes"] == {} and st["chatw"] == {"chatw-1": {"tabs": [], "active": None}} and st["areas"]["chatw-1"]["side"] == "c1"
    assert st["layout"]["cols"] == ["left", "center", "c1", "right"] and st["layout"]["empty"] == [], "four columns, the chat in its own"
    assert _post(live + "/api/chatw", {"op": "tabs", "id": "chatw-1", "tabs": ["demo", coord], "active": "demo"}) == {"ok": True}
    assert _get(live + "/api/state")["chatw"] == {"chatw-1": {"tabs": ["demo", coord], "active": "demo"}}
    assert _post(live + "/api/chatw", {"op": "tabs", "id": "chatw-7", "tabs": ["demo"], "active": "demo"})["ok"] is False
    assert _post(live + "/api/chatw", {"op": "nope", "id": "chatw-1"})["ok"] is False
    # its websites live in it: the docked browser takes it as a place on this desktop
    assert "chatw-1" in _APP["app"].dock_places()["panes"] and dock.PLACE_RX.match("chatw-1")
    # ✕ under Ctrl: gone, an empty widget keeps the place
    r = _post(live + "/api/widget", {"op": "close", "key": "chatw-1", "order": BASE_ORDER + ["chatw-1"], "side": "c1"})
    st = _get(live + "/api/state")
    assert r["ok"] and st["chatw"] == {} and st["areas"][r["id"]]["side"] == "c1"


def test_reset_layout_lets_the_chat_widgets_go(live):
    assert _post(live + "/api/layout", {"cols": ["left", "center", "c1", "right"]}) == {"ok": True}
    eid = _get(live + "/api/state")["layout"]["empty"][0]
    assert _post(live + "/api/widget", {"op": "fill", "id": eid, "key": "chat", "order": BASE_ORDER + [eid], "side": "c1"})["ok"]
    _post(live + "/api/reset-layout", {})
    assert _get(live + "/api/state")["chatw"] == {}


def test_drops_onto_an_empty_widget_and_back_onto_the_chat_over_http(live):
    assert _post(live + "/api/layout", {"cols": ["left", "center", "c1", "right"]}) == {"ok": True}
    eid = _get(live + "/api/state")["layout"]["empty"][0]
    # CFG-1494: the browser's tab is the one that is still a pane (a session's tab dropped there is a chat widget, tests/test_chatw_out.py)
    r = _post(live + "/api/panes", {"op": "add", "tab": "web:dock", "fill": {"id": eid, "order": BASE_ORDER + [eid], "side": "c1"}})
    assert r == {"ok": True, "id": "pane-1"}   # the browser's tab onto the empty widget: a pane in its place
    st = _get(live + "/api/state")
    assert st["areas"]["pane-1"]["side"] == "c1" and st["layout"]["empty"] == [] and st["layout"]["cols"] == ["left", "center", "c1", "right"]
    r = _post(live + "/api/panes", {"op": "remove", "id": "pane-1"})   # back onto the chat
    assert r["ok"] and r["tab"] == "web:dock"
    st = _get(live + "/api/state")
    eid = st["layout"]["empty"][0]
    assert st["panes"] == {} and st["areas"][eid]["side"] == "c1", "the place it left holds an empty widget"
    assert _post(live + "/api/widget", {"op": "fill", "id": eid, "key": "people", "order": BASE_ORDER + [eid], "side": "c1"}) == {"ok": True}
    st = _get(live + "/api/state")
    assert st["areas"]["people"]["side"] == "c1" and st["layout"]["empty"] == []
