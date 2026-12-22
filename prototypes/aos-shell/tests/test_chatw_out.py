"""CFG-1494 — the server's half. The owner 2026-12-13: the second chat had no title line and no way to add tabs (further chats or
websites), and a chat dragged into it split the widget in two; 2026-12-16: a second fully functional chat window. The "second chat
tab" was a PANE (CFG-1373: a tab dragged out of the chat's row became
`pane-<n>`, a bare widget with the tab's name on top, no tab row, no "+"; a tab dropped onto it opened one more pane beside it).
Since CFG-1494 a session's or a persona chat's tab dragged out is a CHAT WIDGET holding that tab (CFG-1455, aos/chatwidgets.py)
— the second chat behaves like the first — and every such pane a desktop still has becomes one at the state read, in its place.
The docked browser's tab stays a pane (a browser widget, CFG-1449)."""
import json
import os
import urllib.request

from test_desk_ghosts import AREAS, BASE_ORDER, COLS, MOS, _APP, _empty_in, _get, _post, live  # noqa: F401 — the same Columns desk over HTTP

from aos import chatwidgets, edges, layout, panes


# ---- a tab dragged out is a chat widget holding it, placed where it was dropped ----
def test_a_session_tab_dragged_out_is_a_chat_widget_holding_it_in_a_column_of_its_own():
    body = {"op": "add", "tab": "waity", "layout": {"cols": ["left", "c1", "center", "right"], "order": ["projects", "pane:new"], "sides": {"pane:new": "c1"}}}
    ok, out, wid, why = layout.pane_add({}, body, AREAS, coordinator="coord")
    assert ok and wid == "chatw-1" and why is None
    assert chatwidgets.of(out) == {"chatw-1": {"tabs": ["waity"], "active": "waity"}} and panes.panes_of(out) == {}
    assert out["__side__"] == {"chatw-1": "c1"} and out["__cols__"] == ["left", "c1", "center", "right"] and out["__order__"] == ["projects", "chatw-1"]
    # a persona's chat into the mosaic, a tab onto an edge: chat widgets too
    mos = {"op": "add", "tab": "persona:companion", "mosaic": {"cols": [{"id": "m1", "rows": [["chat"]]}, {"id": "m2", "rows": [["pane:new"]]}]}}
    ok, out, wid, _ = layout.pane_add(out, mos, AREAS)
    assert ok and wid == "chatw-2" and out["__mosaic__"]["cols"][1] == {"id": "m2", "rows": [["chatw-2"]]}
    assert chatwidgets.of(out)["chatw-2"] == {"tabs": ["persona:companion"], "active": "persona:companion"}
    ok, out, wid, _ = layout.pane_add(out, {"op": "add", "tab": "alpha", "edge": "left"}, AREAS)
    assert ok and wid == "chatw-3" and edges.edges_of(out) == {"left": "chatw-3"}


def test_the_browsers_tab_dragged_out_is_still_a_browser_pane():
    body = {"op": "add", "tab": "web:dock", "layout": {"cols": ["left", "c1", "center", "right"], "order": ["pane:new"], "sides": {"pane:new": "c1"}}}
    ok, out, pid, why = layout.pane_add({}, body, AREAS)
    assert ok and pid == "pane-1" and why is None
    assert panes.panes_of(out) == {"pane-1": {"tab": "web:dock"}} and chatwidgets.of(out) == {}


def test_a_tab_dropped_onto_an_empty_widget_is_a_chat_widget_in_its_place():
    l, eid = _empty_in("c1")
    ok, out, wid, why = layout.pane_add(l, {"op": "add", "tab": "waity", "fill": {"id": eid, "order": BASE_ORDER + [eid], "side": "c1"}}, AREAS, did=COLS)
    assert ok and wid == "chatw-1" and why is None
    assert out["__side__"] == {"chatw-1": "c1"} and out["__order__"] == BASE_ORDER + ["chatw-1"] and out["__empty__"] == [], "no new row"
    l, eid = layout.add_empty({})
    seq = ["projects", "people", "chat", eid, "next", "topics", "entertainment"]
    ok, out, wid, _ = layout.pane_add(l, {"op": "add", "tab": "waity", "fill": {"id": eid, "order": seq}}, AREAS, did=MOS)
    assert ok and out["__mosaic__"]["order"] == ["projects", "people", "chat", "chatw-1", "next", "topics", "entertainment"] and out["__empty__"] == []


def test_a_bad_tab_and_the_cap_refuse_the_whole_drop_the_coordinators_home_tab_is_taken():
    for tab in ("", "  x", None, "web:dock-no", "office:lo-1"):
        ok, same, wid, why = layout.pane_add({}, {"op": "add", "tab": tab, "edge": "left"}, AREAS, coordinator="coord")
        assert not ok and same == {} and wid is None and why, tab
    # CFG-1673 (the user 2026-12-22: "make the home tab draggable so ican move ot over to chat 2 widget"): Home is a widget's tab now
    ok, out, wid, why = layout.pane_add({}, {"op": "add", "tab": "coord", "edge": "left"}, AREAS, coordinator="coord")
    assert ok and wid and chatwidgets.of(out)[wid]["tabs"] == ["coord"], (ok, wid, why)
    full = {}
    for i in range(chatwidgets.MAX):
        full, cid = chatwidgets.add(full)
    ok, same, wid, why = layout.pane_add(full, {"op": "add", "tab": "one-more", "edge": "left"}, AREAS)
    assert not ok and same == full and wid is None and "chat widgets" in why


# ---- the panes a desktop still has become chat widgets in their places, once ----
def test_session_panes_a_desktop_still_has_are_adopted_as_chat_widgets_in_their_places():
    l = {"__cols__": ["left", "c1", "center", "right"], "__panes__": {"pane-1": {"tab": "alpha"}, "pane-2": {"tab": "web:dock"}, "pane-3": {"tab": "persona:companion"}},
         "__side__": {"pane-1": "c1", "pane-2": "right", "pane-3": "left"}, "__order__": ["projects", "pane-1", "pane-2", "people", "pane-3"],
         "__heights__": {"pane-1": 0.6, "people": 0.4}, "__edges__": {"top": "pane-3"},
         "__mosaic__": {"order": ["pane-1", "chat", "pane-2"], "ratios": {"pane-1": 1.5}, "hover": {"pane-3": {"pos": 0.2}},
                        "cols": [{"id": "m1", "rows": [["pane-1"], ["pane-2", "people"]]}]},
         "__chatw__": {"chatw-2": {"tabs": ["alpha"], "active": "alpha"}}}
    out = layout.adopt_panes(l)
    cw = chatwidgets.of(out)
    assert set(cw) == {"chatw-1", "chatw-2", "chatw-3"} and cw["chatw-2"] == {"tabs": ["alpha"], "active": "alpha"}, cw
    assert cw["chatw-1"] == {"tabs": ["alpha"], "active": "alpha"} and cw["chatw-3"] == {"tabs": ["persona:companion"], "active": "persona:companion"}
    assert panes.panes_of(out) == {"pane-2": {"tab": "web:dock"}}, "the browser widget stays a pane"
    assert out["__side__"] == {"chatw-1": "c1", "pane-2": "right", "chatw-3": "left"}
    assert out["__order__"] == ["projects", "chatw-1", "pane-2", "people", "chatw-3"] and out["__heights__"] == {"chatw-1": 0.6, "people": 0.4}
    assert out["__edges__"] == {"top": "chatw-3"}
    m = out["__mosaic__"]
    assert m["order"] == ["chatw-1", "chat", "pane-2"] and m["ratios"] == {"chatw-1": 1.5} and m["hover"] == {"chatw-3": {"pos": 0.2}}
    assert m["cols"] == [{"id": "m1", "rows": [["chatw-1"], ["pane-2", "people"]]}]
    assert layout.adopt_panes(out) == out, "once is enough"
    assert layout.adopt_panes({}) == {} and layout.adopt_panes({"__panes__": {"pane-1": {"tab": "web:dock"}}}) == {"__panes__": {"pane-1": {"tab": "web:dock"}}}


def test_a_coordinator_pane_is_adopted_too_and_the_cap_leaves_a_pane_as_it_is():
    out = layout.adopt_panes({"__panes__": {"pane-1": {"tab": "coord"}}}, coordinator="coord")
    assert chatwidgets.of(out) == {"chatw-1": {"tabs": ["coord"], "active": "coord"}} and panes.panes_of(out) == {}
    full = {}
    for _ in range(chatwidgets.MAX):
        full, _cid = chatwidgets.add(full)
    full["__panes__"] = {"pane-1": {"tab": "alpha"}}
    assert layout.adopt_panes(full) == full


# ---- over HTTP ----
def test_a_tab_dragged_out_over_http_is_a_chat_widget_and_its_x_leaves_an_empty_widget(live):  # noqa: F811
    r = _post(live + "/api/panes", {"op": "add", "tab": "demo", "layout": {"cols": ["left", "center", "c1", "right"], "sides": {"pane:new": "c1"}, "order": ["pane:new"]}})
    assert r == {"ok": True, "id": "chatw-1"}
    st = _get(live + "/api/state")
    assert st["panes"] == {} and st["chatw"] == {"chatw-1": {"tabs": ["demo"], "active": "demo"}} and st["areas"]["chatw-1"]["side"] == "c1"
    assert "chatw-1" in _APP["app"].dock_places()["panes"], "its websites live in it"
    r = _post(live + "/api/widget", {"op": "close", "key": "chatw-1", "order": BASE_ORDER + ["chatw-1"], "side": "c1"})
    st = _get(live + "/api/state")
    assert r["ok"] and st["chatw"] == {} and st["layout"]["cols"] == ["left", "center", "c1", "right"] and st["areas"][r["id"]]["side"] == "c1"


# ---- the desktop's tab list never names a tab a chat widget took (the owner's desk after the release: the adopted pane's tab
# showed in the chat's row AND in the widget — desktops.json still listed it) ----
def _tabs(live):  # noqa: F811
    d = _get(live + "/api/state")["desktops"]
    return d["tabs"], d["active_tab"]


def test_an_adopted_panes_tab_leaves_the_desktops_tab_list_in_the_same_read(live):  # noqa: F811
    app = _APP["app"]
    assert _post(live + "/api/desktops/tabs", {"tabs": ["waity", "demo"], "active": "waity"}) == {"ok": True}
    with open(app._dp("learned.json"), encoding="utf-8") as fh:
        learned = json.load(fh)
    learned.update({"__cols__": ["left", "center", "c1", "right"], "__panes__": {"pane-1": {"tab": "demo"}, "pane-2": {"tab": "web:dock"}},
                    "__side__": {"pane-1": "c1", "pane-2": "right"}, "__order__": BASE_ORDER + ["pane-2", "pane-1"]})
    with open(app._dp("learned.json"), "w", encoding="utf-8") as fh:
        json.dump(learned, fh)
    st = _get(live + "/api/state")
    assert st["chatw"] == {"chatw-1": {"tabs": ["demo"], "active": "demo"}} and st["panes"] == {"pane-2": {"tab": "web:dock"}}
    assert (st["desktops"]["tabs"], st["desktops"]["active_tab"]) == (["waity"], "waity"), "demo is the widget's now, not the row's"


def test_the_owners_stored_state_is_repaired_once_and_a_deliberate_second_window_stays(live):  # noqa: F811
    app = _APP["app"]
    # exactly the stored state after the release: the widget holds the tab, the desktop's tab list still names it and points at another
    assert _post(live + "/api/desktops/tabs", {"tabs": ["waity", "demo"], "active": "waity"}) == {"ok": True}
    with open(app._dp("learned.json"), encoding="utf-8") as fh:
        learned = json.load(fh)
    learned.update({"__cols__": ["left", "center", "c1", "right"], "__panes__": {"pane-2": {"tab": "web:dock"}},
                    "__chatw__": {"chatw-1": {"tabs": ["demo"], "active": "demo", "view": "console"}},
                    "__side__": {"chatw-1": "c1", "pane-2": "right"}, "__order__": BASE_ORDER + ["pane-2", "chatw-1"]})
    with open(app._dp("learned.json"), "w", encoding="utf-8") as fh:
        json.dump(learned, fh)
    st = _get(live + "/api/state")
    assert st["chatw"] == {"chatw-1": {"tabs": ["demo"], "active": "demo", "view": "console"}}
    assert (st["desktops"]["tabs"], st["desktops"]["active_tab"]) == (["waity"], "waity")
    # the active tab pointed at the held tab: the chat shows Home (None) afterwards
    assert _post(live + "/api/desktops/tabs", {"tabs": ["waity", "demo"], "active": "demo"}) == {"ok": True}
    with open(app._dp("learned.json"), encoding="utf-8") as fh:
        learned = json.load(fh)
    learned.pop(layout.TABS_REPAIRED, None)
    with open(app._dp("learned.json"), "w", encoding="utf-8") as fh:
        json.dump(learned, fh)
    assert _tabs(live) == (["waity"], None)
    # once: the deliberate second window (CFG-1455, "are you sure you want to open it in a second window?" → Yes) stays in the row
    assert _post(live + "/api/desktops/tabs", {"tabs": ["waity", "demo"], "active": "demo", "page": 2}) == {"ok": True}
    assert _tabs(live) == (["waity", "demo"], "demo")
    assert _tabs(live) == (["waity", "demo"], "demo"), "and stays on the next read"


def test_a_tab_dragged_out_or_dropped_onto_a_widget_leaves_the_desktops_tab_list_in_the_same_request(live):  # noqa: F811
    assert _post(live + "/api/desktops/tabs", {"tabs": ["waity", "demo"], "active": "demo"}) == {"ok": True}
    r = _post(live + "/api/panes", {"op": "add", "tab": "demo", "layout": {"cols": ["left", "center", "c1", "right"], "sides": {"pane:new": "c1"}, "order": ["pane:new"]}})
    assert r == {"ok": True, "id": "chatw-1"}
    assert _tabs(live) == (["waity"], None), "dragged out: not the row's any more, the chat on Home"
    # dropped onto the widget (the page's chatwTake): the request names the tab it took
    assert _post(live + "/api/chatw", {"op": "tabs", "id": "chatw-1", "tabs": ["demo", "waity"], "active": "waity", "took": "waity"}) == {"ok": True}
    assert _tabs(live) == ([], None)
    assert _get(live + "/api/state")["chatw"]["chatw-1"]["tabs"] == ["demo", "waity"]
    # the browser's tab dragged out: a pane, the row untouched
    assert _post(live + "/api/desktops/tabs", {"tabs": ["waity2"], "active": "waity2"}) == {"ok": True}
    assert _post(live + "/api/panes", {"op": "add", "tab": "web:dock", "edge": "left"})["ok"] is True
    assert _tabs(live) == (["waity2"], "waity2")


def test_a_pane_stored_before_cfg_1494_is_read_as_a_chat_widget_in_its_place(live):  # noqa: F811
    app = _APP["app"]
    path = app._dp("learned.json")
    with open(path, encoding="utf-8") as fh:
        learned = json.load(fh)
    learned.update({"__cols__": ["left", "center", "c1", "right"], "__panes__": {"pane-1": {"tab": "demo"}}, "__side__": {"pane-1": "c1"},
                    "__order__": BASE_ORDER + ["pane-1"], "__heights__": {"pane-1": 0.7}})
    with open(path, "w", encoding="utf-8") as fh:
        json.dump(learned, fh)
    st = _get(live + "/api/state")
    assert st["panes"] == {} and st["chatw"] == {"chatw-1": {"tabs": ["demo"], "active": "demo"}}
    assert st["areas"]["chatw-1"]["side"] == "c1" and st["layout"]["heights"] == {"chatw-1": 0.7} and st["layout"]["order"] == BASE_ORDER + ["chatw-1"]
    assert st["layout"]["cols"] == ["left", "center", "c1", "right"] and st["layout"]["empty"] == [], "in its place, no ghost, no empty widget"
    assert _get(live + "/api/state")["chatw"] == st["chatw"], "kept, not one more per read"
    assert os.path.exists(path)
    assert _post(live + "/api/panes", {"op": "remove", "id": "pane-1"})["ok"] is False, "there is no pane any more"
    assert json.loads(urllib.request.urlopen(live + "/api/state", timeout=10).read())["chatw"]["chatw-1"]["tabs"] == ["demo"]


def test_a_tab_list_from_a_page_older_than_cfg_1494_cannot_put_a_held_tab_back_into_the_row(live):  # noqa: F811
    """CFG-1494, live 2026-12-17: the Steam Deck's AFOS page still ran the pre-1494 JS and wrote its old row (with the tab its pane
    had held) back after every repair. A tab list without the page marker comes from such a page: a tab a chat widget holds is
    dropped from it. The current page sends the marker, so its deliberate second window (CFG-1455) still stays."""
    app = _APP["app"]
    with open(app._dp("learned.json"), encoding="utf-8") as fh:
        learned = json.load(fh)
    learned.update({"__chatw__": {"chatw-1": {"tabs": ["demo"], "active": "demo", "view": "console"}},
                    "__side__": {"chatw-1": "c1"}, "__cols__": ["left", "center", "c1", "right"],
                    "__order__": BASE_ORDER + ["chatw-1"], layout.TABS_REPAIRED: True})
    with open(app._dp("learned.json"), "w", encoding="utf-8") as fh:
        json.dump(learned, fh)
    assert _post(live + "/api/desktops/tabs", {"tabs": ["waity", "demo"], "active": "waity"}) == {"ok": True}
    assert _tabs(live) == (["waity"], "waity"), "an old page's list loses the held tab"
    assert _post(live + "/api/desktops/tabs", {"tabs": ["waity", "demo"], "active": "demo", "page": 2}) == {"ok": True}
    assert _tabs(live) == (["waity", "demo"], "demo"), "the current page's deliberate second window stays"
