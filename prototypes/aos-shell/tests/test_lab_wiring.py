"""CFG-1496 — the wiring widget in the lab desktop's bottom-left empty widget. The owner 2026-12-13: the newest wiring diagram opened
fine inside AFOS, but was there no widget for it yet? The bottom-left empty widget of the lab's desktop is where it belongs in any
case. The widget exists since CFG-1313 (`lab-
wiring-<n>`, "<lab> wiring" in the picker, every wiring-* export as a tab, newest first); on his desktop it was closed, so an empty
widget sat where it should be. Once, at the state read (server.settle_layout → labwall.seed_wiring): a lab desktop that holds no
wiring widget gets a new one in the place of its bottom-left empty widget — on the Columns desk the lowest empty widget of the
leftmost column, in the mosaic the last row of its first column; the mark stays, so a wiring widget he closes later stays closed."""
import json
import threading
import urllib.request

import pytest

import server
from aos import labwall, layout

AREAS = server.AREA_BASE
COLS, MOS = "d-lab", "default"   # a fork starts on Columns, the Mixed desktop on Mosaic
BRAIN_ONLY = {"__lab__": {"lab-brain-1": {"kind": "brain"}}, "__lab_seed__": 1, "__cols__": ["left", "center", "right"],
              "__empty__": ["empty-1", "empty-2"], "__side__": {"lab-brain-1": "right", "empty-1": "left", "empty-2": "right"},
              "__order__": ["projects", "empty-1", "lab-brain-1", "topics", "empty-2"], "__heights__": {"empty-1": 0.6},
              "__hidden__": ["area:next", "area:people"]}   # as the seed left his desk: What's next and People closed (CFG-1313)


def test_the_wiring_goes_into_the_bottom_left_empty_widget_of_a_columns_desk_once():
    out = labwall.seed_wiring(BRAIN_ONLY, COLS, AREAS)
    assert labwall.labs(out) == {"lab-brain-1": "brain", "lab-wiring-1": "wiring"}
    assert out["__empty__"] == ["empty-2"] and out["__side__"]["lab-wiring-1"] == "left" and "empty-1" not in out["__side__"]
    assert out["__order__"] == ["projects", "lab-wiring-1", "lab-brain-1", "topics", "empty-2"], "in the empty widget's place"
    assert out["__heights__"] == {"lab-wiring-1": 0.6}, "with its dragged height"
    assert out[labwall.SEED_WIRING] == 1
    assert labwall.seed_wiring(out, COLS, AREAS) == out, "once"
    # the lowest of several empty widgets in the leftmost column; the leftmost column is the first of the desk's columns
    two = dict(BRAIN_ONLY, __cols__=["c1", "left", "center", "right"], __empty__=["empty-1", "empty-2", "empty-3"],
               __side__={"lab-brain-1": "right", "empty-1": "left", "empty-2": "c1", "empty-3": "c1"},
               __order__=["empty-2", "projects", "empty-1", "empty-3", "lab-brain-1"], __heights__={})
    out = labwall.seed_wiring(two, COLS, AREAS)
    assert out["__side__"]["lab-wiring-1"] == "c1" and out["__order__"] == ["empty-2", "projects", "empty-1", "lab-wiring-1", "lab-brain-1"]


def test_a_desk_that_holds_a_wiring_widget_only_gets_the_mark_and_a_closed_one_stays_closed():
    has = dict(BRAIN_ONLY, __lab__={"lab-brain-1": {"kind": "brain"}, "lab-wiring-1": {"kind": "wiring"}})
    out = labwall.seed_wiring(has, COLS, AREAS)
    assert out == dict(has, **{labwall.SEED_WIRING: 1})
    closed = labwall.without(layout.forget_places(out, "lab-wiring-1"), "lab-wiring-1")
    closed, eid = layout.add_empty(closed)
    assert labwall.seed_wiring(closed, COLS, AREAS) == closed, "closed by him after the mark: it stays closed"


def test_without_an_empty_widget_nothing_changes_and_no_mark_is_set():
    none = dict(BRAIN_ONLY, __empty__=[], __side__={"lab-brain-1": "right"}, __order__=["projects", "lab-brain-1"], __heights__={})
    assert labwall.seed_wiring(none, COLS, AREAS) == none
    right_only = dict(BRAIN_ONLY, __empty__=["empty-2"], __side__={"lab-brain-1": "right", "empty-2": "right"},
                      __order__=["projects", "lab-brain-1", "empty-2"], __heights__={})
    out = labwall.seed_wiring(right_only, COLS, AREAS)   # no empty widget on the left: the one there is
    assert labwall.labs(out)["lab-wiring-1"] == "wiring" and out["__side__"]["lab-wiring-1"] == "right" and out["__empty__"] == []
    assert labwall.seed_wiring({}, COLS, AREAS) == {} and labwall.seed_wiring({"__lab_seed__": 1}, COLS, AREAS) == {"__lab_seed__": 1}


def test_on_a_mosaic_desk_the_wiring_takes_the_last_row_of_the_first_column():
    mos = {"__lab__": {"lab-brain-1": {"kind": "brain"}}, "__lab_seed__": 1, "__mode__": "mosaic", "__empty__": ["empty-1", "empty-2"],
           "__mosaic__": {"order": ["projects", "empty-1", "chat", "lab-brain-1", "empty-2"], "ratios": {"empty-1": 1.2}, "hover": {},
                          "cols": [{"id": "m1", "rows": [["projects"], ["empty-1"]]}, {"id": "m2", "rows": [["chat"]]}, {"id": "m3", "rows": [["lab-brain-1"], ["empty-2"]]}]}}
    out = labwall.seed_wiring(mos, MOS, AREAS)
    m = out["__mosaic__"]
    assert labwall.labs(out)["lab-wiring-1"] == "wiring" and out["__empty__"] == ["empty-2"]
    assert m["cols"][0] == {"id": "m1", "rows": [["projects"], ["lab-wiring-1"]]} and m["order"] == ["projects", "lab-wiring-1", "chat", "lab-brain-1", "empty-2"]
    assert m["ratios"] == {"lab-wiring-1": 1.2}, "the place's shape"
    assert labwall.seed_wiring(out, MOS, AREAS) == out


# ---- through the server: the lab's desktop, read ----
def _get(url):
    with urllib.request.urlopen(url, timeout=10) as r:
        return json.loads(r.read())


def _post(url, obj):
    req = urllib.request.Request(url, data=json.dumps(obj).encode(), headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.loads(r.read())


@pytest.fixture
def lab_desk(tmp_path):
    from test_owner_lab import FakeWall, make_afos
    wall = FakeWall()
    httpd, base = make_afos(tmp_path, wall.url)
    app = httpd.RequestHandlerClass.app
    assert _post(base + "/api/desktops/fork", {"name": labwall.desk_name(), "icon": "star"})["ok"]
    yield base, app, wall
    httpd.shutdown()
    try:
        wall.stop()
    except OSError:
        pass


def test_the_lab_desktop_read_puts_the_wiring_into_its_bottom_left_empty_widget(lab_desk):
    base, app, wall = lab_desk
    with open(app._dp("learned.json"), "w", encoding="utf-8") as fh:   # his desktop as it was: the brain, the wiring closed, an empty widget bottom left
        json.dump(BRAIN_ONLY, fh)
    st = _get(base + "/api/state")
    assert st["lab"]["widgets"] == {"lab-brain-1": "brain", "lab-wiring-1": "wiring"}, st["lab"]["widgets"]
    assert st["areas"]["lab-wiring-1"]["side"] == "left" and st["layout"]["empty"] == ["empty-2"] and st["layout"]["heights"] == {"lab-wiring-1": 0.6}
    assert st["layout"]["order"] == ["projects", "lab-wiring-1", "lab-brain-1", "topics", "empty-2"]
    assert [v["name"] for v in st["lab"]["viewers"]][:1] == ["wiring-creature.html"], "the newest wiring diagram is the first tab"
    assert _get(base + "/api/state")["lab"]["widgets"] == st["lab"]["widgets"], "once"
