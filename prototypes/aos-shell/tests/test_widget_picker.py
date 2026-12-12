"""CFG-1223, from use (the DEV ~21:1x): "the whats nest widget needs internal height sliders for the three sections day, week
and tasks, and small x top right on ctrl to close, and all empty widgets need a way to add content".

- Q-NEXT-SLIDERS: What's next's Day | Week | Tasks heights, dragged under Ctrl, are learned layout per desktop.
- Q-073T-CLOSE: × under Ctrl removes a widget and leaves an empty widget (with the picker) in its place — the same slot of
  the same column in Columns, the same place and shape in the mosaic; "show <widget>" still brings it back.
- Q-073T-PICKER: the picker in an empty widget fills that place — a hidden widget is shown there, one on the desk moves
  there (duplicates come with unified tabs, CFG-1204)."""
import json
import threading
import urllib.request

import pytest

import server
from aos import layout

AREAS = {"projects", "people", "next", "topics", "entertainment", "suggestions", "chat", "team"}
COLS_ORDER = ["projects", "people", "next", "topics", "entertainment"]
MOSAIC_ORDER = ["projects", "people", "chat", "next", "topics", "entertainment"]
HOVER = {"edge": "left", "pos": 0.4, "len": 0.2, "w": 0.3, "h": 0.5}
COLUMNS_DESK, MOSAIC_DESK = "d-x", "default"   # a fork starts on Columns, the Mixed desktop on Mosaic


# ---- × under Ctrl: the widget goes, an empty widget keeps its place ----
def test_close_in_columns_leaves_an_empty_widget_in_the_same_slot_of_the_same_column():
    ok, out, eid = layout.close_widget({}, {"key": "next", "order": COLS_ORDER, "side": "right"}, AREAS, COLUMNS_DESK)
    assert ok and eid == "empty-1"
    assert out["__hidden__"] == ["area:next"] and out["__empty__"] == ["empty-1"]
    assert out["__order__"] == ["projects", "people", "empty-1", "topics", "entertainment"]
    assert out["__side__"] == {"empty-1": "right"}
    assert "__mosaic__" not in out   # the other layout keeps its own arrangement


def test_close_in_columns_gives_the_empty_widget_the_dragged_height():
    start = {"__heights__": {"next": 0.5, "topics": 0.3, "entertainment": 0.2}}
    ok, out, eid = layout.close_widget(start, {"key": "entertainment", "order": COLS_ORDER, "side": "right"}, AREAS, COLUMNS_DESK)
    assert ok and out["__heights__"] == {"next": 0.5, "topics": 0.3, "entertainment": 0.2, eid: 0.2}


def test_close_in_the_mosaic_leaves_an_empty_widget_in_the_same_place_with_the_same_shape():
    ok, out, eid = layout.close_widget({}, {"key": "entertainment", "order": MOSAIC_ORDER, "ratio": 1.37}, AREAS, MOSAIC_DESK)
    assert ok and eid == "empty-1" and out["__hidden__"] == ["area:entertainment"]
    assert out["__mosaic__"] == {"order": ["projects", "people", "chat", "next", "topics", "empty-1"], "ratios": {"empty-1": 1.37}, "hover": {}}
    assert "__order__" not in out and "__side__" not in out
    # without a ratio posted, the widget's own dragged shape is the one the empty widget takes
    ok, out, eid = layout.close_widget({"__mosaic__": {"order": [], "ratios": {"topics": 1.6}, "hover": {}}},
                                       {"key": "topics", "order": MOSAIC_ORDER}, AREAS, MOSAIC_DESK)
    assert ok and out["__mosaic__"]["ratios"] == {"topics": 1.6, eid: 1.6}


def test_close_at_the_empty_widget_cap_still_closes_the_widget():
    full = {}
    for _ in range(layout.MAX_EMPTY):
        full, _id = layout.add_empty(full)
    ok, out, eid = layout.close_widget(full, {"key": "people", "order": COLS_ORDER, "side": "left"}, AREAS, COLUMNS_DESK)
    assert ok and eid is None and out["__hidden__"] == ["area:people"] and out["__empty__"] == full["__empty__"]


@pytest.mark.parametrize("body", [
    {"key": "chat", "order": COLS_ORDER, "side": "center"},           # the chat never closes
    {"key": "team", "order": COLS_ORDER, "side": "left"},
    {"key": "suggestions", "order": COLS_ORDER + ["suggestions"], "side": "left"},   # not on the desk (UN-072)
    {"key": "evil", "order": COLS_ORDER, "side": "left"},
    {"key": ["next"], "order": COLS_ORDER, "side": "left"},
    {"key": "next", "order": ["projects", "people"], "side": "left"},   # the order must hold the widget
    {"key": "next", "order": COLS_ORDER + ["next"], "side": "right"},   # duplicates
    {"key": "next", "order": COLS_ORDER + ["evil"], "side": "right"},
    {"key": "next", "order": COLS_ORDER + ["chat"], "side": "right"},   # the chat is no column widget
    {"key": "next", "order": "next", "side": "right"},
    {"key": "next", "order": COLS_ORDER, "side": "middle"},
    {"key": "next", "order": COLS_ORDER},
    {"order": COLS_ORDER, "side": "right"},
    [],
])
def test_close_in_columns_refuses_anything_invalid_and_changes_nothing(body):
    start = {"__order__": ["people"], "__hidden__": ["project:x"]}
    assert layout.close_widget(start, body, AREAS, COLUMNS_DESK) == (False, start, None)


@pytest.mark.parametrize("body", [
    {"key": "next", "order": MOSAIC_ORDER, "ratio": 0.2},                 # outside 0.45–2.5
    {"key": "next", "order": MOSAIC_ORDER, "ratio": "1"},
    {"key": "next", "order": MOSAIC_ORDER + ["team"]},
    {"key": "next", "order": ["projects", "chat"]},
])
def test_close_in_the_mosaic_refuses_anything_invalid(body):
    assert layout.close_widget({}, body, AREAS, MOSAIC_DESK) == (False, {}, None)


def test_a_widget_already_closed_cannot_be_closed_again():
    ok, l, eid = layout.close_widget({}, {"key": "next", "order": COLS_ORDER, "side": "right"}, AREAS, COLUMNS_DESK)
    assert layout.close_widget(l, {"key": "next", "order": COLS_ORDER, "side": "right"}, AREAS, COLUMNS_DESK) == (False, l, None)


# ---- the picker in an empty widget: the picked widget takes the empty widget's place ----
def _closed(key, desk, **extra):
    order = MOSAIC_ORDER if desk == MOSAIC_DESK else COLS_ORDER
    ok, l, eid = layout.close_widget(extra.pop("start", {}), dict({"key": key, "order": order}, **extra), AREAS, desk)
    assert ok
    return l, eid, [eid if k == key else k for k in order]


def test_the_picker_brings_a_closed_widget_back_into_its_place_in_columns():
    l, eid, order = _closed("entertainment", COLUMNS_DESK, side="right", start={"__heights__": {"entertainment": 0.2, "next": 0.8}})
    ok, out = layout.fill_widget(l, {"id": eid, "key": "entertainment", "order": order, "side": "right"}, AREAS, COLUMNS_DESK)
    assert ok and out["__hidden__"] == [] and out["__empty__"] == []
    assert out["__order__"] == COLS_ORDER and out["__side__"] == {"entertainment": "right"}
    assert out["__heights__"] == {"entertainment": 0.2, "next": 0.8}   # the place's height


def test_a_widget_on_the_desk_moves_into_the_empty_widget_and_leaves_its_old_place():
    l, eid = layout.add_empty({"__heights__": {"topics": 0.3, "next": 0.7}})
    order = ["projects", eid, "people", "next", "topics", "entertainment"]
    ok, out = layout.fill_widget(dict(l, __heights__=dict(l["__heights__"], **{eid: 0.45})),
                                 {"id": eid, "key": "topics", "order": order, "side": "left"}, AREAS, COLUMNS_DESK)
    assert ok and out["__order__"] == ["projects", "topics", "people", "next", "entertainment"]   # once, in the empty's slot
    assert out["__side__"] == {"topics": "left"} and out["__empty__"] == []
    assert out["__heights__"] == {"next": 0.7, "topics": 0.45}   # its old height stayed behind, the place's came along
    ok, out = layout.fill_widget(l, {"id": eid, "key": "topics", "order": order, "side": "left"}, AREAS, COLUMNS_DESK)
    assert ok and out["__heights__"] == {"next": 0.7}            # a place without a dragged height: none


def test_the_picker_works_in_the_mosaic_with_the_place_and_its_shape():
    l, eid, order = _closed("entertainment", MOSAIC_DESK, ratio=1.37)
    ok, out = layout.fill_widget(l, {"id": eid, "key": "entertainment", "order": order}, AREAS, MOSAIC_DESK)
    assert ok and out["__hidden__"] == [] and out["__empty__"] == []
    assert out["__mosaic__"] == {"order": MOSAIC_ORDER, "ratios": {"entertainment": 1.37}, "hover": {}}
    # a widget on the desk moves; a hover panel comes back out of its edge into the place
    l, eid = layout.add_empty({"__mosaic__": {"order": [], "ratios": {"people": 0.9}, "hover": {"next": HOVER}}})
    seq = ["projects", "people", "chat", eid, "next", "topics", "entertainment"]
    ok, out = layout.fill_widget(l, {"id": eid, "key": "people", "order": seq}, AREAS, MOSAIC_DESK)
    assert ok and out["__mosaic__"]["order"] == ["projects", "chat", "people", "next", "topics", "entertainment"]
    assert out["__mosaic__"]["ratios"] == {"people": 0.9}   # the empty widget had no shape of its own: the widget keeps its own
    ok, out = layout.fill_widget(l, {"id": eid, "key": "next", "order": seq}, AREAS, MOSAIC_DESK)
    assert ok and out["__mosaic__"]["hover"] == {} and out["__mosaic__"]["order"] == ["projects", "people", "chat", "next", "topics", "entertainment"]


def test_the_chat_picked_in_columns_while_it_is_on_the_desk_is_a_chat_widget_there():
    """CFG-1455 (the user 2026-12-11: "i need a mirror of the chat widget, so i can have two consoles ore chats of different
    projects side by side"): "Chat" in an empty widget no longer moves the chat's column — the chat stays, a chat widget of its
    own takes the place (aos/chatwidgets.py). Picked while the chat is closed, the chat comes back there (test_desk_ghosts)."""
    l, eid = layout.add_empty({"__cols__": ["left", "center", "right"]})
    order = ["projects", "people", "next", "topics", eid]
    ok, out = layout.fill_widget(l, {"id": eid, "key": "chat", "order": order, "side": "right"}, AREAS, COLUMNS_DESK)
    assert ok and out["__cols__"] == ["left", "center", "right"] and out["__empty__"] == []
    assert out["__side__"] == {"chatw-1": "right"} and out["__order__"] == ["projects", "people", "next", "topics", "chatw-1"]
    ok, out = layout.fill_widget(l, {"id": eid, "key": "chat", "order": order, "side": "center"}, AREAS, COLUMNS_DESK)
    assert ok and out["__cols__"] == ["left", "center", "right"] and out["__side__"] == {"chatw-1": "center"}   # beside the chat


@pytest.mark.parametrize("body", [
    {"id": "empty-9", "key": "people", "order": COLS_ORDER + ["empty-9"], "side": "left"},   # no such empty widget
    {"id": "empty-1", "key": "team", "order": COLS_ORDER + ["empty-1"], "side": "left"},
    {"id": "empty-1", "key": "suggestions", "order": COLS_ORDER + ["empty-1"], "side": "left"},
    {"id": "empty-1", "key": "empty-1", "order": COLS_ORDER + ["empty-1"], "side": "left"},
    {"id": "empty-1", "key": "evil", "order": COLS_ORDER + ["empty-1"], "side": "left"},
    {"id": "empty-1", "key": "people", "order": COLS_ORDER, "side": "left"},                  # the order must hold the empty widget
    {"id": "empty-1", "key": "people", "order": COLS_ORDER + ["empty-1"], "side": "up"},
    {"id": "empty-1", "key": "people", "order": COLS_ORDER + ["empty-1"]},
    {"id": ["empty-1"], "key": "people", "order": COLS_ORDER + ["empty-1"], "side": "left"},
    "people",
])
def test_the_picker_refuses_anything_invalid_and_changes_nothing(body):
    start, _ = layout.add_empty({"__hidden__": ["area:people"]})
    assert layout.fill_widget(start, body, AREAS, COLUMNS_DESK) == (False, start)


# ---- What's next: Day | Week | Tasks heights (Q-NEXT-SLIDERS) ----
def test_the_sections_of_whats_next_are_learned_layout():
    ok, out = layout.apply({"__heights__": {"next": 0.6}}, {"sections": {"next": {"today": 0.3, "week": 0.45, "tasks": 0.25}}}, AREAS)
    assert ok and out["__sections__"] == {"next": {"today": 0.3, "week": 0.45, "tasks": 0.25}} and out["__heights__"] == {"next": 0.6}
    ok, out = layout.apply(out, {"sections": {"next": {"today": 0.2, "week": 0.55, "tasks": 0.25}}}, AREAS)
    assert ok and out["__sections__"] == {"next": {"today": 0.2, "week": 0.55, "tasks": 0.25}}
    assert layout.view(out, COLUMNS_DESK)["sections"] == {"next": {"today": 0.2, "week": 0.55, "tasks": 0.25}}
    assert layout.view({}, COLUMNS_DESK)["sections"] == {}


@pytest.mark.parametrize("sections", [
    {"people": {"today": 0.3, "week": 0.45, "tasks": 0.25}},   # only What's next has sections
    {"next": {"today": 0.5, "week": 0.5}},                       # all three, always
    {"next": {"today": 0.3, "week": 0.45, "tasks": 0.2, "month": 0.05}},
    {"next": {"today": 0, "week": 0.75, "tasks": 0.25}},
    {"next": {"today": 1.5, "week": 0.45, "tasks": 0.25}},
    {"next": {"today": "0.3", "week": 0.45, "tasks": 0.25}},
    {"next": {"today": True, "week": 0.45, "tasks": 0.25}},
    {"next": [0.3, 0.45, 0.25]},
    ["next"],
])
def test_bad_sections_are_refused(sections):
    start = {"__sections__": {"next": {"today": 0.3, "week": 0.4, "tasks": 0.3}}}
    assert layout.apply(start, {"sections": sections}, AREAS) == (False, start)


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
        return json.loads(r.read())


def _post(url, obj):
    req = urllib.request.Request(url, data=json.dumps(obj).encode(), headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.loads(r.read())


def test_close_and_pick_through_the_server_and_show_still_works(live):
    # the Mixed desktop is on the mosaic
    r = _post(live + "/api/widget", {"op": "close", "key": "entertainment", "order": MOSAIC_ORDER, "ratio": 1.2})
    assert r == {"ok": True, "id": "empty-1"}
    st = _state(live)
    assert st["areas"]["entertainment"]["hidden"] and st["layout"]["empty"] == ["empty-1"]
    assert st["layout"]["mosaic"]["order"][-1] == "empty-1" and st["layout"]["mosaic"]["ratios"] == {"empty-1": 1.2}
    seq = st["layout"]["mosaic"]["order"]
    assert _post(live + "/api/widget", {"op": "fill", "id": "empty-1", "key": "entertainment", "order": seq}) == {"ok": True}
    st = _state(live)   # a reload reads the same
    assert not st["areas"]["entertainment"]["hidden"] and st["layout"]["empty"] == []
    assert st["layout"]["mosaic"]["order"] == MOSAIC_ORDER and st["layout"]["mosaic"]["ratios"] == {"entertainment": 1.2}
    # the "show" signal keeps working after a × (CFG-1367: no longer a chat sentence — a chat line always goes to the session)
    assert _post(live + "/api/widget", {"op": "close", "key": "next", "order": MOSAIC_ORDER}) == {"ok": True, "id": "empty-1"}
    assert _state(live)["areas"]["next"]["hidden"]
    assert _post(live + "/api/signal", {"item": "area:next", "op": "show"})["ok"] is True
    assert not _state(live)["areas"]["next"]["hidden"]
    assert _post(live + "/api/widget", {"op": "close", "key": "chat", "order": MOSAIC_ORDER}) == {"ok": False}
    assert _post(live + "/api/widget", {"op": "explode"}) == {"ok": False}


def test_columns_close_and_the_sections_survive_a_reload_and_reset_forgets_them(live):
    assert _post(live + "/api/mosaic", {"mode": "columns"}) == {"ok": True}
    assert _post(live + "/api/widget", {"op": "close", "key": "people", "order": COLS_ORDER, "side": "left"}) == {"ok": True, "id": "empty-1"}
    assert _post(live + "/api/layout", {"sections": {"next": {"today": 0.3, "week": 0.45, "tasks": 0.25}}}) == {"ok": True}
    L = _state(live)["layout"]
    assert L["order"] == ["projects", "empty-1", "next", "topics", "entertainment"] and L["sections"]["next"]["week"] == 0.45
    assert _state(live)["areas"]["empty-1"]["side"] == "left"
    assert _post(live + "/api/layout", {"sections": {"next": {"today": 2}}}) == {"ok": False}
    _post(live + "/api/reset-layout", {})
    st = _state(live)
    assert st["layout"]["sections"] == {} and st["layout"]["empty"] == [] and not st["areas"]["people"]["hidden"]
