"""CFG-1346 (UN-133): auto-collapse panels, the easier variant the DEV asked for first — a thin strip along the whole length of a
window edge holds ONE widget as a panel that opens on hover. The state model: __edges__ in the desktop's learned.json,
{edge: widget}; one panel per edge (a taken edge refuses and says by whom); a widget on an edge keeps its desk place for
when it goes back; the chat never leaves; a hidden or forgotten occupant blocks nothing; the picker in an empty widget
brings an edge widget out into its place. Through the server: the edges survive a reload, live per desktop, and "Reset
layout" forgets them with the rest."""
import json
import threading
import urllib.error
import urllib.request

import pytest

import server
from aos import edges, layout

AREAS = {"projects", "people", "next", "topics", "entertainment", "chat", "team", "suggestions"}
KNOWN = layout.widgets(AREAS, {})
HOVER = {"edge": "left", "pos": 0.4, "len": 0.2, "w": 0.3, "h": 0.5}


# ---- the model ----
def test_edges_of_keeps_only_valid_entries():
    assert edges.edges_of({}) == {}
    assert edges.edges_of({"__edges__": "garbage"}) == {}
    raw = {"left": "people", "right": "people", "top": "chat", "bottom": 7, "middle": "topics"}
    assert edges.edges_of({"__edges__": raw}) == {"left": "people"}   # one widget on one edge; never the chat; known edges only
    assert edges.EDGES == ("left", "right", "top", "bottom")


def test_a_widget_folds_onto_a_free_edge_and_keeps_its_desk_place():
    start = {"__side__": {"people": "left"}, "__order__": ["projects", "people", "next"], "area:people": 1.2}
    ok, out, why = edges.put(start, "people", "left", KNOWN)
    assert ok and why is None
    assert out["__edges__"] == {"left": "people"}
    assert edges.edge_of(out, "people") == "left" and edges.edge_of(out, "projects") is None
    # its place on the desk stays for its return: column, order, weight
    assert out["__side__"] == {"people": "left"} and out["__order__"] == ["projects", "people", "next"] and out["area:people"] == 1.2
    assert start == {"__side__": {"people": "left"}, "__order__": ["projects", "people", "next"], "area:people": 1.2}   # not mutated


def test_one_panel_per_edge_a_taken_edge_refuses_and_says_by_whom():
    _, l, _ = edges.put({}, "people", "left", KNOWN)
    ok, out, why = edges.put(l, "topics", "left", KNOWN)
    assert not ok and out == l
    assert "left" in why and "people" in why, why
    ok, out, _ = edges.put(l, "topics", "right", KNOWN)   # another edge is free
    assert ok and out["__edges__"] == {"left": "people", "right": "topics"}


def test_a_widget_already_on_an_edge_moves_to_another_and_frees_the_first():
    _, l, _ = edges.put({}, "people", "left", KNOWN)
    ok, out, _ = edges.put(l, "people", "bottom", KNOWN)
    assert ok and out["__edges__"] == {"bottom": "people"}
    ok, again, _ = edges.put(out, "people", "bottom", KNOWN)   # onto its own edge again: nothing changes
    assert ok and again["__edges__"] == {"bottom": "people"}


def test_a_hidden_or_forgotten_occupant_blocks_nothing():
    _, l, _ = edges.put({}, "people", "left", KNOWN)
    hidden = dict(l, __hidden__=["area:people"])
    ok, out, _ = edges.put(hidden, "topics", "left", KNOWN)
    assert ok and out["__edges__"] == {"left": "topics"}
    gone = {"__edges__": {"left": "web-1"}}   # a website widget closed for good
    ok, out, _ = edges.put(gone, "topics", "left", KNOWN)
    assert ok and out["__edges__"] == {"left": "topics"}


def test_a_mosaic_hover_panel_folded_onto_an_edge_leaves_its_handle():
    start = {"__mosaic__": {"order": ["people", "chat"], "ratios": {"people": 0.7}, "hover": {"people": HOVER, "topics": HOVER}}}
    ok, out, _ = edges.put(start, "people", "top", KNOWN)
    assert ok and out["__mosaic__"] == {"order": ["people", "chat"], "ratios": {"people": 0.7}, "hover": {"topics": HOVER}}


@pytest.mark.parametrize("widget,edge", [
    ("chat", "left"),          # the chat never leaves the desk
    ("team", "left"),          # the team is a strip inside the chat
    ("empty-1", "left"),       # an empty widget holds nothing to fold away
    ("evil", "left"),          # not a widget of this desktop
    (None, "left"),
    ("people", "middle"),      # not an edge
    ("people", None),
])
def test_put_refuses_what_cannot_fold_and_changes_nothing(widget, edge):
    start = {"__empty__": ["empty-1"], "__edges__": {"right": "topics"}}
    ok, out, why = edges.put(start, widget, edge, layout.widgets(AREAS, start))
    assert not ok and out == start and isinstance(why, str) and why


def test_back_returns_the_widget_to_the_desk():
    _, l, _ = edges.put({"__side__": {"people": "left"}}, "people", "left", KNOWN)
    _, l, _ = edges.put(l, "topics", "right", KNOWN)
    ok, out = edges.back(l, "people")
    assert ok and out["__edges__"] == {"right": "topics"} and out["__side__"] == {"people": "left"}
    assert edges.back(out, "people") == (False, out)   # not on an edge (any more)


def test_view_shows_only_shown_widgets_of_this_desktop():
    l = {"__edges__": {"left": "people", "right": "web-9", "top": "topics"}, "__hidden__": ["area:topics"]}
    assert edges.view(l, KNOWN) == {"left": "people"}


def test_the_picker_brings_an_edge_widget_out_into_the_empty_widgets_place():
    l, eid = layout.add_empty({"__mode__": "columns", "__order__": ["projects", "next"], "__side__": {"people": "left"}})
    _, l, _ = edges.put(l, "people", "left", layout.widgets(AREAS, l))
    ok, out = layout.fill_widget(l, {"id": eid, "key": "people", "order": ["projects", eid, "next"], "side": "right"}, AREAS, "d-x")
    assert ok and out["__edges__"] == {} and out["__side__"]["people"] == "right" and out["__order__"] == ["projects", "people", "next"]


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
    yield f"http://127.0.0.1:{httpd.server_address[1]}", cfg
    httpd.shutdown()


def _state(base):
    with urllib.request.urlopen(base + "/api/state", timeout=10) as r:
        return json.loads(r.read())


def _post(url, obj):
    req = urllib.request.Request(url, data=json.dumps(obj).encode(), headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return json.loads(r.read())
    except urllib.error.HTTPError as e:
        return json.loads(e.read())


def test_edges_through_the_server_survive_a_reload_and_a_restart(live):
    base, cfg = live
    assert _state(base)["edges"] == {}
    assert _post(base + "/api/edges", {"op": "put", "key": "people", "edge": "left"}) == {"ok": True}
    st = _state(base)
    assert st["edges"] == {"left": "people"}
    assert not st["areas"]["people"]["hidden"]   # on an edge, not closed
    r = _post(base + "/api/edges", {"op": "put", "key": "topics", "edge": "left"})
    assert r["ok"] is False and "people" in r["error"], r
    assert _post(base + "/api/edges", {"op": "put", "key": "chat", "edge": "right"})["ok"] is False
    assert _post(base + "/api/edges", {"op": "put", "key": "topics", "edge": "bottom"}) == {"ok": True}
    assert _state(base)["edges"] == {"left": "people", "bottom": "topics"}   # a reload reads the same
    # a restarted server on the same state reads the same
    httpd2 = server.make_server(server.Config(fleet_root=cfg.fleet_root, home=cfg.home, state_dir=cfg.state_dir, port=0,
                                              model_url="http://127.0.0.1:9", brain="openai"))
    threading.Thread(target=httpd2.serve_forever, daemon=True).start()
    try:
        assert _state(f"http://127.0.0.1:{httpd2.server_address[1]}")["edges"] == {"left": "people", "bottom": "topics"}
    finally:
        httpd2.shutdown()
    assert _post(base + "/api/edges", {"op": "back", "key": "people"}) == {"ok": True}
    assert _state(base)["edges"] == {"bottom": "topics"}
    assert _post(base + "/api/edges", {"op": "back", "key": "people"})["ok"] is False
    assert _post(base + "/api/edges", {"op": "explode"})["ok"] is False


def test_edges_live_per_desktop_and_reset_layout_forgets_them(live):
    base, _ = live
    assert _post(base + "/api/edges", {"op": "put", "key": "next", "edge": "right"}) == {"ok": True}
    r = _post(base + "/api/desktops/fork", {"id": "default", "name": "Other", "icon": "star"})
    assert r["ok"]
    assert _state(base)["edges"] == {"right": "next"}   # a copy brings its edges along
    assert _post(base + "/api/edges", {"op": "back", "key": "next"}) == {"ok": True}
    assert _state(base)["edges"] == {}
    assert _post(base + "/api/desktops/switch", {"id": "default"})["ok"]
    assert _state(base)["edges"] == {"right": "next"}   # the Mixed desktop kept its own
    _post(base + "/api/reset-layout", {})
    assert _state(base)["edges"] == {}
