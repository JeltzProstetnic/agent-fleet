"""CFG-1715 (UN-140; the user 2026-12-23, verbatim: "the plus in the browser widget must offer the same items as the plus in the
chat widgets, meaning probably a full merge/unification of the chat and web widgets") — the server's half. A browser widget
(CFG-1449: a pane of the docked browser's tab) whose "+" opens anything but a website — a session's chat or console, a document,
a scratchpad — becomes a CHAT WIDGET in its very place (column, slot, height, order, mosaic cell, shape, hover panel, edge panel),
its websites with it, each still the front one of its place where it was; the chat widget then holds the new tab beside them.
A desktop stored before keeps its browser widgets as they are: only this deliberate step changes the stored kind of one widget."""
from test_dock_homes import A, B, C, _homed, _homes, _mirror
from test_dock import GEO
from test_desk_ghosts import _APP, _get, _post, live  # noqa: F401 — the same Columns desk over HTTP

from aos import chatwidgets, layout, panes


def test_a_browser_widget_becomes_a_chat_widget_in_its_very_place_showing_its_websites():
    l = {"__cols__": ["left", "center", "c1", "right"],
         "__panes__": {"pane-1": {"tab": "web:dock"}, "pane-2": {"tab": "web:dock"}},
         "__side__": {"pane-1": "c1", "pane-2": "right"}, "__order__": ["projects", "pane-1", "pane-2", "people"],
         "__heights__": {"pane-1": 0.6, "people": 0.4}, "__edges__": {"top": "pane-2"},
         "__mosaic__": {"order": ["pane-1", "chat", "pane-2"], "ratios": {"pane-1": 1.5}, "hover": {"pane-1": {"pos": 0.2}},
                        "cols": [{"id": "m1", "rows": [["pane-1"], ["pane-2", "people"]]}]},
         "__chatw__": {"chatw-1": {"tabs": ["alpha"], "active": "alpha", "view": "console"}}}
    out, cid = layout.browser_to_chat(l, "pane-1")
    assert cid == "chatw-2"
    cw = chatwidgets.of(out)
    assert cw["chatw-2"] == {"tabs": [], "active": "web:dock"}, "its websites show, no hand tab yet"
    assert cw["chatw-1"] == {"tabs": ["alpha"], "active": "alpha", "view": "console"}, "another chat widget untouched"
    assert panes.panes_of(out) == {"pane-2": {"tab": "web:dock"}}, "the other browser widget stays one"
    assert out["__side__"] == {"chatw-2": "c1", "pane-2": "right"} and out["__order__"] == ["projects", "chatw-2", "pane-2", "people"]
    assert out["__heights__"] == {"chatw-2": 0.6, "people": 0.4} and out["__edges__"] == {"top": "pane-2"}
    m = out["__mosaic__"]
    assert m["order"] == ["chatw-2", "chat", "pane-2"] and m["ratios"] == {"chatw-2": 1.5} and m["hover"] == {"chatw-2": {"pos": 0.2}}
    assert m["cols"] == [{"id": "m1", "rows": [["chatw-2"], ["pane-2", "people"]]}]
    # one on an edge panel stays there
    out2, cid2 = layout.browser_to_chat(out, "pane-2")
    assert cid2 == "chatw-3" and out2["__edges__"] == {"top": "chatw-3"} and panes.panes_of(out2) == {}


def test_no_browser_widget_or_the_chat_widgets_cap_change_nothing():
    l = {"__panes__": {"pane-1": {"tab": "web:dock"}, "pane-2": {"tab": "alpha"}}}
    for pid in ("pane-2", "pane-9", "chatw-1", None, 3):
        assert layout.browser_to_chat(l, pid) == (l, None), pid
    full = dict(l)
    for _ in range(chatwidgets.MAX):
        full, _cid = chatwidgets.add(full)
    assert layout.browser_to_chat(full, "pane-1") == (full, None)


def test_its_websites_move_with_it_and_each_place_keeps_its_front(tmp_path):
    d, h, _, where = _homed(tmp_path, [{"ok": True, "created": True, "tab": 41, "window": 3}, {"ok": True, "created": True, "tab": 51, "window": 4},
                                       {"ok": True, "created": True, "tab": 61, "window": 5}], panes=("pane-1", "chatw-1"))
    d.open("https://a.example/", GEO, place="chat")
    d.open("https://b.example/", GEO, place="pane-1")
    d.open("https://c.example/", GEO, place="pane-1")
    _mirror(h, [{"id": 3, "tabs": [A]}, {"id": 4, "tabs": [B]}, {"id": 5, "tabs": [C]}], current=5)
    before = _homes(d)
    assert before[4][1:] == ("pane-1", False) and before[5][1:] == ("pane-1", True)
    n = len(h.sent)
    where["panes"] = ["chatw-1"]
    assert d.rehome_place("default", "pane-1", "chatw-1") == 2
    assert _homes(d) == {3: ("default", "chat", True), 4: ("default", "chatw-1", False), 5: ("default", "chatw-1", True)}
    assert len(h.sent) == n, "nothing is closed or moved on the screen: the same windows, another name for their place"
    assert d.rehome_place("work", "pane-1", "chatw-1") == 0


def test_over_http_the_browser_widget_becomes_a_chat_widget_and_its_websites_go_with_it(live):  # noqa: F811
    app = _APP["app"]
    r = _post(live + "/api/panes", {"op": "add", "tab": "web:dock", "layout": {"cols": ["left", "center", "c1", "right"], "sides": {"pane:new": "c1"}, "order": ["pane:new"]}})
    assert r == {"ok": True, "id": "pane-1"}
    moved = []
    app.dock.rehome_place = lambda desk, pid, to: moved.append((desk, pid, to)) or 1
    r = _post(live + "/api/panes", {"op": "tochat", "id": "pane-1"})
    assert r == {"ok": True, "id": "chatw-1", "moved": 1}, r
    assert moved == [("default", "pane-1", "chatw-1")]
    st = _get(live + "/api/state")
    assert st["panes"] == {} and st["chatw"] == {"chatw-1": {"tabs": [], "active": "web:dock"}}
    assert st["areas"]["chatw-1"]["side"] == "c1", "in its very place"
    assert "web:dock" not in st["desktops"]["tabs"]
    assert _post(live + "/api/panes", {"op": "tochat", "id": "pane-1"}) == {"ok": False, "error": "that is no browser widget on this desktop"}
    assert moved == [("default", "pane-1", "chatw-1")], "a refused step moves nothing"
