"""UN-101: a filtered desktop filters its recent documents too, by where they live (CFG-1239, Q-RECENT-DESK); a desktop
showing one project family shows that family's projects as their own tiles (CFG-1240); and a desktop's display aliases —
a desktop may draw a project under a shorter name ("alpha" as "a"; an installation's overlay may give a preset its own).
The public AFOS ships no example of the places: these tests write state/category-places.json."""
import json

import pytest

import server
from aos import desktops, facets, places
from aos.recent import Recent, parse
from aos.seeds import load_json
from test_desktops import _get, _post, live  # noqa: F401  (the fixture: a real server on a fake fleet)

WORK = "Work"   # the fixture's work catalog (test_desktops.WORK_CAT)
WSL_WORK = "\\\\wsl.localhost\\Ubuntu\\home\\user\\work\\"
FMS_WORK = "\\\\NAS\\Public\\__FMS__\\Work\\"
ONEDRIVE = "C:\\Users\\user\\OneDrive - Example Corp\\"
PICTURES = "C:\\Users\\user\\Pictures\\"
PLACES = {WORK: [WSL_WORK, FMS_WORK, ONEDRIVE]}

T_PLAN = WSL_WORK + "beta\\plan.docx"
T_BOARD = ONEDRIVE + "Board.pptx"
T_GIF = "\\\\NAS\\Public\\__FMS__\\Media\\Images\\AGIF\\frac1.gif"
T_PIC = PICTURES + "Mountain.jpg"


def _recents(*targets):
    return parse(json.dumps([{"target": t, "when": "2026-12-03T22:00:00Z"} for t in targets]))


def _use_recents(app, tmp_path, *targets):
    rows = _recents(*targets)
    app.recent = Recent(lister=lambda: rows, ordered_log=str(tmp_path / "no-ordered.jsonl"))
    app._cache.pop("recent", None)


def _use_places(tmp_path, where=None):
    (tmp_path / "state" / "category-places.json").write_text(json.dumps(PLACES if where is None else where))


def _recent_names(st):
    return [r["name"] for r in st["recent"]]


# ---- the places: the user's file, else the example ----
def test_places_come_from_the_state_file_else_the_example(tmp_path):
    ex = tmp_path / "example.json"
    ex.write_text(json.dumps({"_about": "how this file works", WORK: [WSL_WORK, "", 7], "Personal": "C:\\x\\", "Empty": []}))
    st = tmp_path / "category-places.json"
    assert places.load(str(st), str(ex)) == {WORK: [WSL_WORK]}   # missing: the example; junk entries and notes left out
    st.write_text(json.dumps({"Personal": [PICTURES]}))
    assert places.load(str(st), str(ex)) == {"Personal": [PICTURES]}   # the user's file wins
    st.write_text("{not json")
    assert places.load(str(st), str(ex)) == {WORK: [WSL_WORK]}   # unreadable counts as missing: the desk never breaks
    assert places.load(str(st), str(tmp_path / "gone.json")) == {}


def test_a_recent_file_belongs_to_a_category_by_where_it_lives():
    p = dict(PLACES, Personal=[PICTURES, ONEDRIVE])
    assert places.categories_of(T_PLAN.upper(), p) == [WORK]                                   # any case
    assert places.categories_of("\\\\wsl$\\Ubuntu\\home\\user\\work\\a.md", p) == [WORK]       # the other WSL form
    assert places.categories_of("//NAS/Public/__FMS__/Work/a.pdf", p) == [WORK]                # either slash
    assert places.categories_of(WSL_WORK.rstrip("\\"), p) == [WORK]                            # the folder itself
    assert places.categories_of("\\\\wsl.localhost\\Ubuntu\\home\\user\\work2\\x.md", p) == []   # a sibling is not inside
    assert places.categories_of(T_BOARD, p) == ["Personal", WORK]                              # a place under two categories
    assert places.categories_of(T_GIF, p) == [] and places.categories_of("", p) == []


# ---- the rule: by place; Mixed shows all; an include always shows ----
def test_recent_ok_goes_by_the_categories_of_the_files_place():
    placed = {WORK}
    work = dict(facets.empty(), categories=[WORK])
    priv = dict(facets.empty(), categories=["Academic", "Personal"])
    plan, gif = {"id": "doc:1", "categories": [WORK]}, {"id": "doc:2", "categories": []}
    assert facets.recent_ok(facets.empty(), plan, placed) and facets.recent_ok(facets.empty(), gif, placed)   # Mixed: all
    assert facets.recent_ok(work, plan, placed) and not facets.recent_ok(work, gif, placed)
    assert not facets.recent_ok(priv, plan, placed)
    # a file in no known place counts for the categories that have no places yet (until onboarding fills them)
    assert facets.recent_ok(priv, gif, placed) and not facets.recent_ok(priv, gif, {WORK, "Academic", "Personal"})
    assert not facets.recent_ok(dict(facets.empty(), categories=[]), gif, placed)
    assert facets.recent_ok(dict(work, include=["doc:2"]), gif, placed)   # shift-click still sends any file there


def test_a_filtered_desktop_shows_only_the_recent_files_of_its_categories(live, tmp_path):
    base, app = live
    _use_places(tmp_path)
    _use_recents(app, tmp_path, T_PLAN, T_BOARD, T_GIF, T_PIC)
    st = _get(base + "/api/state")
    assert _recent_names(st) == ["abc.odt", "plan.docx", "Board.pptx", "frac1.gif", "Mountain.jpg"]   # Mixed: the pin + all
    assert next(r for r in st["recent"] if r["name"] == "plan.docx")["categories"] == [WORK]
    assert next(r for r in st["recent"] if r["name"] == "frac1.gif")["categories"] == []
    work = _post(base + "/api/desktops/fork", {"preset": "work"})["id"]
    st = _get(base + "/api/state")
    assert _recent_names(st) == ["plan.docx", "Board.pptx"]   # the pinned abc.odt lives in no work place either
    gif = next(r for r in _recents(T_GIF))["id"]
    assert _post(base + "/api/desktops/include", {"id": work, "item": gif, "label": "frac1.gif"}) == {"ok": True}
    assert _recent_names(_get(base + "/api/state")) == ["plan.docx", "Board.pptx", "frac1.gif"]
    _post(base + "/api/desktops/switch", {"id": "default"})
    _post(base + "/api/desktops/fork", {"preset": "private"})
    assert _recent_names(_get(base + "/api/state")) == ["abc.odt", "frac1.gif", "Mountain.jpg"]


def test_fourteen_recent_files_are_counted_after_the_filter(live, tmp_path):
    base, app = live
    _use_places(tmp_path)
    _use_recents(app, tmp_path, *[f"{PICTURES}p{i}.jpg" for i in range(20)], T_PLAN, T_BOARD)
    st = _get(base + "/api/state")
    assert len([r for r in st["recent"] if not r["pinned"]]) == 14
    _post(base + "/api/desktops/fork", {"preset": "work"})
    assert _recent_names(_get(base + "/api/state")) == ["plan.docx", "Board.pptx"]


def test_the_state_file_decides_the_places(live, tmp_path):
    base, app = live
    _use_recents(app, tmp_path, T_PLAN, T_PIC)
    _use_places(tmp_path, {WORK: [PICTURES]})
    _post(base + "/api/desktops/fork", {"preset": "work"})
    assert _recent_names(_get(base + "/api/state")) == ["Mountain.jpg"]


# ---- CFG-1240: one family on the desktop ----
def test_one_family_names_the_single_family_of_the_filter():
    assert facets.one_family(dict(facets.empty(), families=["work"])) == "work"
    assert facets.one_family(facets.empty()) is None
    assert facets.one_family(dict(facets.empty(), families=["alpha", "life"])) is None
    assert facets.one_family(dict(facets.empty(), families=[])) is None


def test_the_state_says_when_a_desktop_shows_one_family(live):
    base, _ = live
    assert _get(base + "/api/state")["desktops"]["one_family"] is None   # Mixed
    _post(base + "/api/desktops/fork", {"preset": "work"})
    assert _get(base + "/api/state")["desktops"]["one_family"] == "work"
    _post(base + "/api/desktops/switch", {"id": "default"})
    _post(base + "/api/desktops/fork", {"preset": "private"})
    assert _get(base + "/api/state")["desktops"]["one_family"] is None   # alpha and life
    _post(base + "/api/desktops/from-project", {"project": "lab"})
    assert _get(base + "/api/state")["desktops"]["one_family"] == "alpha"


# ---- display aliases: stored with the desktop, drawn by the page ----
def test_a_desktop_keeps_its_display_aliases(tmp_path):
    d = desktops.Desktops(str(tmp_path / "state"))
    assert d.view()["aliases"] == {}
    assert d.set_alias("default", "alpha", "a") and d.view()["aliases"] == {"alpha": "a"}
    assert not d.set_alias("default", "alpha", "x" * 41) and not d.set_alias("default", "", "a") and not d.set_alias("nope", "a", "b")
    copy = d.fork("default", "Copy", "star")
    assert d.view()["aliases"] == {"alpha": "a"}   # a copy is a copy
    other = d.fork("default", "Other", "star", aliases={})
    assert d.view()["aliases"] == {} and d.switch(copy)
    assert d.set_alias(copy, "alpha", "") and d.view()["aliases"] == {}   # an empty alias removes it
    assert load_json(d.index_path(), None)["desktops"]["default"]["aliases"] == {"alpha": "a"} and other


def test_a_hand_edited_alias_list_keeps_only_valid_pairs(tmp_path):
    state = tmp_path / "state"
    state.mkdir()
    (state / "desktops.json").write_text(json.dumps({"active": "default", "order": ["default"], "version": 2, "desktops": {
        "default": {"name": "Mixed", "icon": "home", "aliases": {"alpha": "a", "x": 5, "long": "y" * 41, "": "z"}}}}))
    assert desktops.Desktops(str(state)).view()["aliases"] == {"alpha": "a"}


def _index(state, records):
    state.mkdir(exist_ok=True)
    (state / "desktops.json").write_text(json.dumps({"active": "default", "order": list(records), "version": 2,
                                                     "desktops": records}))


def test_an_existing_private_desktop_gets_its_aliases_once(tmp_path):
    state = tmp_path / "state"
    _index(state, {"default": {"name": "Mixed", "icon": "home"}, "d-1": {"name": "Private", "icon": "user"},
                   "d-2": {"name": "Work", "icon": "briefcase"}})
    d = desktops.Desktops(str(state))
    assert d.migrate_aliases({"Private": {"alpha": "a"}}) is True
    raw = load_json(d.index_path(), None)["desktops"]
    assert raw["d-1"]["aliases"] == {"alpha": "a"} and raw["default"]["aliases"] == {} and raw["d-2"]["aliases"] == {}
    assert d.set_alias("d-1", "alpha", "")   # the user removes it: the next start leaves it removed
    assert desktops.Desktops(str(state)).migrate_aliases({"Private": {"alpha": "a"}}) is False
    assert load_json(d.index_path(), None)["desktops"]["d-1"]["aliases"] == {}


def test_the_public_server_gives_no_desktop_an_alias(tmp_path):
    state = tmp_path / "state"
    _index(state, {"default": {"name": "Mixed", "icon": "home"}, "d-1": {"name": "Private", "icon": "user"}})
    server.App(server.Config(fleet_root=str(tmp_path), home=str(tmp_path), state_dir=str(state)))
    assert server.desk_aliases() == {}
    assert load_json(str(state / "desktops.json"), None)["desktops"]["d-1"].get("aliases", {}) == {}


def test_the_presets_carry_no_alias_and_the_api_sets_one(live):
    base, _ = live
    assert _get(base + "/api/state")["desktops"]["aliases"] == {}
    priv = _post(base + "/api/desktops/fork", {"preset": "private"})["id"]
    assert _get(base + "/api/state")["desktops"]["aliases"] == {}   # an installation's preset may bring its own
    _post(base + "/api/desktops/switch", {"id": "default"})
    _post(base + "/api/desktops/fork", {"preset": "work"})
    assert _get(base + "/api/state")["desktops"]["aliases"] == {}
    assert _post(base + "/api/desktops/alias", {"id": priv, "name": "life", "alias": "L"}) == {"ok": True}
    assert _post(base + "/api/desktops/alias", {"id": priv, "name": "alpha", "alias": "a"}) == {"ok": True}
    _post(base + "/api/desktops/switch", {"id": priv})
    assert _get(base + "/api/state")["desktops"]["aliases"] == {"life": "L", "alpha": "a"}
    assert _post(base + "/api/desktops/alias", {"id": priv, "name": "life", "alias": None}) == {"ok": True}
    assert _get(base + "/api/state")["desktops"]["aliases"] == {"alpha": "a"}
    assert _post(base + "/api/desktops/alias", {"id": priv, "name": 5, "alias": "x"})["ok"] is False
    st = _get(base + "/api/state")
    assert next(p for p in st["items"]["projects"] if p["name"] == "life")["id"] == "project:life"   # ids keep the real name


@pytest.mark.parametrize("bad", [{"p": 5}, ["alpha"], "alpha"])
def test_a_fork_refuses_nothing_for_a_bad_alias_shape_but_keeps_none(tmp_path, bad):
    d = desktops.Desktops(str(tmp_path / "state"))
    new = d.fork("default", "X", "star", aliases=bad)
    assert new and d.view()["aliases"] == {}
