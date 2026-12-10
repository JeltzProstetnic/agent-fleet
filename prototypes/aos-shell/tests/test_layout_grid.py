"""UN-073: under Ctrl the user moves widgets between columns, drags column widths and widget heights, and adds empty
widgets. All of it is learned layout state: it survives a reload and "Reset layout" forgets it."""
import json
import threading
import urllib.request

import pytest

import server
from aos import layout

AREAS = {"projects", "people", "next", "topics", "entertainment", "chat", "team"}


def test_apply_merges_sides_widths_and_heights():
    ok, out = layout.apply({"area:people": 1.3}, {"sides": {"people": "center"},
                                                  "widths": {"left": 0.3, "center": 0.4, "right": 0.3},
                                                  "heights": {"people": 0.25, "projects": 0.75}}, AREAS)
    assert ok
    assert out["__side__"] == {"people": "center"}
    assert out["__widths__"] == {"left": 0.3, "center": 0.4, "right": 0.3}
    assert out["__heights__"] == {"people": 0.25, "projects": 0.75}
    assert out["area:people"] == 1.3


def test_apply_changes_only_the_parts_posted():
    start = {"__order__": ["people", "projects"], "__cols__": ["center", "left", "right"], "__side__": {"next": "left"}}
    ok, out = layout.apply(start, {"widths": {"left": 0.5}}, AREAS)
    assert ok and out["__order__"] == ["people", "projects"] and out["__cols__"] == ["center", "left", "right"]
    ok, out = layout.apply(out, {"sides": {"topics": "left"}}, AREAS)
    assert out["__side__"] == {"next": "left", "topics": "left"} and out["__widths__"] == {"left": 0.5}


@pytest.mark.parametrize("body", [
    {"sides": {"chat": "left"}},              # the chat's column is the centre by definition
    {"sides": {"team": "center"}},            # the team's side is its strip inside the chat
    {"sides": {"people": "up"}},
    {"sides": {"evil": "left"}},
    {"sides": ["people", "left"]},
    {"widths": {"middle": 0.3}},
    {"widths": {"left": 0}},
    {"widths": {"left": 2}},
    {"widths": {"left": True}},
    {"widths": {"left": "0.3"}},
    {"heights": {"evil": 0.3}},
    {"heights": {"people": -1}},
    {"order": ["people", ["x"]]},
    {"order": ["people", "evil"]},
    {"cols": ["left", "left", "right"]},
    {"widths": {"left": 0.3}, "sides": {"people": "nowhere"}},   # one bad part: nothing changes
])
def test_apply_refuses_anything_invalid_and_changes_nothing(body):
    start = {"__widths__": {"left": 0.2}}
    ok, out = layout.apply(start, body, AREAS)
    assert not ok and out == start


def test_a_widget_placed_in_another_column_leaves_its_dragged_height_behind():
    l = {"__heights__": {"people": 0.4, "projects": 0.6}}
    ok, out = layout.apply(l, {"sides": {"people": "right"}}, AREAS)
    assert ok and out["__heights__"] == {"projects": 0.6}
    ok, out = layout.apply(l, {"sides": {"people": "right"}, "heights": {"people": 0.3}}, AREAS)
    assert out["__heights__"] == {"people": 0.3, "projects": 0.6}   # unless a height for the new column comes with it
    assert layout.place(l, "people", "left") == {"__heights__": {"projects": 0.6}, "__side__": {"people": "left"}}


def test_empty_widgets_are_numbered_and_removed_from_everything():
    l, a = layout.add_empty({})
    l, b = layout.add_empty(l)
    assert (a, b) == ("empty-1", "empty-2") and l["__empty__"] == ["empty-1", "empty-2"]
    ok, l = layout.apply(l, {"sides": {"empty-1": "left"}, "order": ["empty-1", "people"], "heights": {"empty-1": 0.2}}, AREAS)
    assert ok
    ok, l = layout.remove_empty(l, "empty-1")
    assert ok and l["__empty__"] == ["empty-2"] and "empty-1" not in l["__side__"]
    assert l["__order__"] == ["people"] and "empty-1" not in l["__heights__"]
    assert layout.remove_empty(l, "empty-9") == (False, l)
    l, c = layout.add_empty(l)
    assert c == "empty-1"   # the free number is used again


def test_empty_widgets_are_capped():
    l = {}
    for _ in range(layout.MAX_EMPTY):
        l, _id = layout.add_empty(l)
    assert layout.add_empty(l) == (l, None)


def test_plus_and_minus_step_a_dragged_height():
    l = {"__heights__": {"people": 0.4}}
    assert layout.scale_height(l, "people", "grow")["__heights__"]["people"] == pytest.approx(0.52)
    assert layout.scale_height(l, "people", "shrink")["__heights__"]["people"] == pytest.approx(0.4 / 1.3, abs=1e-4)
    assert layout.scale_height(l, "projects", "grow") == l
    assert layout.scale_height(l, "people", "hide") == l


def test_view_has_defaults():
    assert layout.view({}) == {"order": [], "cols": ["left", "center", "right"], "widths": {}, "heights": {}, "empty": [], "sections": {},
                               "mode": "mosaic", "default_mode": "mosaic", "mosaic": {"order": [], "ratios": {}, "hover": {}}}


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


def test_grid_survives_a_reload_and_reset_forgets_it(live):
    assert _post(live + "/api/layout", {"sides": {"people": "right"}, "widths": {"left": 0.25, "center": 0.5, "right": 0.25},
                                        "heights": {"next": 0.6, "topics": 0.4}}) == {"ok": True}
    r = _post(live + "/api/empty", {"op": "add"})
    assert r == {"ok": True, "id": "empty-1"}
    assert _post(live + "/api/layout", {"order": ["projects", "empty-1"], "sides": {"empty-1": "left"}}) == {"ok": True}
    st = _state(live)
    assert st["areas"]["people"]["side"] == "right"
    assert st["layout"]["widths"] == {"left": 0.25, "center": 0.5, "right": 0.25}
    assert st["layout"]["heights"] == {"next": 0.6, "topics": 0.4}
    assert st["layout"]["empty"] == ["empty-1"] and st["layout"]["order"] == ["projects", "empty-1"]
    assert st["areas"]["empty-1"] == {"weight": 0.25, "hidden": False, "side": "left"}   # placed like any other widget
    assert _post(live + "/api/layout", {"widths": {"left": 7}}) == {"ok": False}
    assert _state(live)["layout"]["widths"]["left"] == 0.25
    _post(live + "/api/reset-layout", {})
    st = _state(live)
    assert st["layout"] == {"order": [], "cols": ["left", "center", "right"], "widths": {}, "heights": {}, "empty": [], "sections": {},
                            "mode": "mosaic", "default_mode": "mosaic", "mosaic": {"order": [], "ratios": {}, "hover": {}}}
    assert st["areas"]["people"]["side"] is None and "empty-1" not in st["areas"]


def test_empty_endpoint_removes_and_refuses_unknown_ops(live):
    _post(live + "/api/empty", {"op": "add"})
    assert _post(live + "/api/empty", {"op": "remove", "id": "empty-1"}) == {"ok": True}
    assert _post(live + "/api/empty", {"op": "remove", "id": "empty-1"}) == {"ok": False}
    assert _post(live + "/api/empty", {"op": "explode"}) == {"ok": False}
    assert _state(live)["layout"]["empty"] == []


def test_widget_plus_steps_its_dragged_height(live):
    _post(live + "/api/layout", {"heights": {"people": 0.4, "projects": 0.6}})
    _post(live + "/api/signal", {"item": "area:people", "op": "grow"})
    assert _state(live)["layout"]["heights"]["people"] == pytest.approx(0.52)


def test_moving_people_right_also_leaves_the_dragged_height_behind(live):
    _post(live + "/api/layout", {"heights": {"people": 0.4, "projects": 0.6}})
    _post(live + "/api/signal", {"item": "area:people", "op": "right"})   # CFG-1367: the signal the chat sentence used to send
    st = _state(live)
    assert st["areas"]["people"]["side"] == "right" and st["layout"]["heights"] == {"projects": 0.6}


def test_the_stage_above_the_chat_takes_a_dragged_height():
    # the DEV 2026-12-03: "drag control between youtube widget and chat widget below is missing"
    ok, out = layout.apply({}, {"heights": {"stage": 0.9, "chat": 0.6}}, AREAS)
    assert ok and out["__heights__"] == {"stage": 0.9, "chat": 0.6}
    assert not layout.apply({}, {"heights": {"team": 0.5}}, AREAS)[0]
