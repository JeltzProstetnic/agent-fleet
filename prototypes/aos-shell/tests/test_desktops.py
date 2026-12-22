"""UN-079: desktops — saved layouts with their own filters, pins, chat tabs and learned weights, switched from the far
left of the taskbar. Shared by all desktops: the people, projects, documents and calendar themselves, the user's
corrections, portraits, seeds, onboarding answers and the Coordinator chat.

The public AFOS: the work family is the project literally called "work" (an installation's overlay may name its own work
word, label and calendar)."""
import json
import os
import threading
import time
import urllib.error
import urllib.request

import pytest

import server
from aos import calendar, desktops, facets
from aos.seeds import load_json

# the keys today's single learned.json carries (weights.apply_signal, layout.apply/add_empty, server.signal)
LEGACY = {"project:alpha": 1.69, "person:ann-ex": 0.77, "area:people": 1.3, "doc:abc": 2.0,
          "__hidden__": ["ent:music"], "__pinned__": {"person:ann-ex": "l", "doc:abc": "m"},
          "__side__": {"topics": "left", "empty-1": "right"}, "__order__": ["people", "projects", "topics", "empty-1"],
          "__cols__": ["center", "left", "right"], "__widths__": {"left": 0.3, "center": 0.4, "right": 0.3},
          "__heights__": {"people": 0.4, "projects": 0.6, "stage": 1.2}, "__empty__": ["empty-1"]}
EVENTS = [{"ts": 1764720000.0, "item": "project:alpha"}, {"ts": 1764720100.0, "item": "person:ann-ex"}]
PINNED_DOCS = {"doc:abc": {"id": "doc:abc", "target": "C:\\Docs\\abc.odt", "name": "abc.odt", "kind": "document",
                           "app": "Writer", "when": "2026-11-30T22:00:00Z"}}

REGISTRY = ("## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
            "|---|---|---|---|---|---|---|---|---|\n"
            "| alpha | P1 | — | `~/alpha` | x | w | research + writing + code | active | consciousness theory |\n"
            "| lab | P1 | alpha | `~/lab` | x | w | code | active | robot |\n"
            "| work | P1 | — | `~/work` | x | w | tooling | active | corporate |\n"
            "| beta | P2 | work | `~/work/beta` | x | w | business | active | product development |\n"
            "| life | P2 | — | `~/life` | x | w | personal | active | private |\n")
PROJECT_DIRS = ("alpha", "lab", "work", "work/beta", "life")
CONTACTS = ("## Researchers\n\n| # | Name | Affiliation | Research Area | Cluster | Twitter | Email Known | Relationship | Notes |\n"
            "|---|---|---|---|---|---|---|---|---|\n"
            "| R1 | Rhea Sci | Uni X | consciousness | core | — | yes | Active | reviews alpha papers |\n"
            "| R2 | Tom Far | Uni Y | robots | far | — | no | Not yet | — |\n"
            "## Colleagues\n\n| # | Name | Role | Department | Relationship | Notes |\n|---|---|---|---|---|---|\n"
            "| I1 | Ivo Nix | CTO | R&D | Direct manager | — |\n"
            "## Personal\n\n| # | Name | Relation | Relationship | Notes |\n|---|---|---|---|---|\n"
            "| P1 | Ann Ex | Friend | Active | — |\n")
WORK_CAT = ("# Work Documents\n\n| ID | Name | Date | Type | Storage | Backup | Tags | Notes |\n"
            "|---|---|---|---|---|---|---|---|\n| WRK-001 | Org chart | 2026-01-01 | pdf | nas:__FMS__/Work/a.pdf | — | work, org | — |\n")
ACAD_CAT = ("# Academic Documents\n\n| ID | Name | Date | Type | Storage | Backup | Tags | Notes |\n"
            "|---|---|---|---|---|---|---|---|\n| ACA-001 | Robot paper | 2026-02-01 | pdf | nas:__FMS__/Academic/r.pdf | — | lab, paper | — |\n"
            "| ACA-002 | Thesis | 2026-02-02 | pdf | nas:__FMS__/Academic/t.pdf | — | thesis | — |\n")
CATALOGS = {"work.md": WORK_CAT, "academic.md": ACAD_CAT}
AGENDA = ("Thu 03.12.2026\n  09:00–10:00  Board meeting (HQ)\n  10:00–10:15  @beta gate review\n"
          "  11:00–12:00  @alpha paper deadline\n  13:00–14:00  Dentist [private]\n")
DAY_TITLES = ["Board meeting", "@beta gate review", "@alpha paper deadline", "Dentist"]   # the agenda's day, in order


def _legacy_state(state):
    os.makedirs(state)
    with open(os.path.join(state, "learned.json"), "w") as fh:
        json.dump(LEGACY, fh)
    with open(os.path.join(state, "events.jsonl"), "w") as fh:
        fh.write("".join(json.dumps(e) + "\n" for e in EVENTS))
    with open(os.path.join(state, "pinned_docs.json"), "w") as fh:
        json.dump(PINNED_DOCS, fh)


# ---- migration: today's single state becomes the default desktop, once, with a backup ----
def test_first_start_moves_the_single_state_into_the_default_desktop_and_keeps_a_backup(tmp_path):
    state = str(tmp_path / "state")
    _legacy_state(state)
    d = desktops.Desktops(state)
    assert load_json(d.path("default", "learned.json"), None) == LEGACY
    assert [json.loads(l) for l in open(d.path("default", "events.jsonl"))] == EVENTS
    assert load_json(d.path("default", "pinned_docs.json"), None) == PINNED_DOCS
    for f in ("learned.json", "events.jsonl", "pinned_docs.json"):
        assert not os.path.exists(os.path.join(state, f))
        assert os.path.exists(os.path.join(state, f + ".pre-desktops"))
    assert load_json(os.path.join(state, "learned.json.pre-desktops"), None) == LEGACY
    v = d.view()
    assert v["active"] == "default" and [x["name"] for x in v["list"]] == ["Mixed"] and v["list"][0]["default"] is True
    assert v["filter"] == facets.empty()


def test_migration_is_idempotent_and_never_touches_a_later_stray_file(tmp_path):
    state = str(tmp_path / "state")
    _legacy_state(state)
    assert desktops.Desktops(state).migrate() is False     # the constructor migrated; a second call changes nothing
    d = desktops.Desktops(state)
    assert d.migrate() is False
    assert sorted(f for f in os.listdir(state) if f.endswith(".pre-desktops")) == \
        ["events.jsonl.pre-desktops", "learned.json.pre-desktops", "pinned_docs.json.pre-desktops"]
    with open(os.path.join(state, "learned.json"), "w") as fh:   # an old server wrote here after the migration
        json.dump({"stray": 1}, fh)
    assert d.migrate() is False
    assert load_json(os.path.join(state, "learned.json"), None) == {"stray": 1}
    assert load_json(d.path("default", "learned.json"), None) == LEGACY


def test_fresh_state_dir_gets_a_default_desktop_and_a_broken_index_falls_back(tmp_path):
    state = str(tmp_path / "state")
    d = desktops.Desktops(state)
    assert d.active() == "default" and not os.path.exists(d.path("default", "learned.json"))
    assert d.view()["list"] == [{"id": "default", "name": "Mixed", "icon": "home", "default": True}]
    with open(d.index_path(), "w") as fh:
        fh.write("{broken")
    assert d.active() == "default" and d.view()["list"][0]["name"] == "Mixed"


# ---- the model: forks copy everything of their own; the default is never deleted ----
def test_fork_copies_layout_weights_events_pins_tabs_and_filter(tmp_path):
    state = str(tmp_path / "state")
    _legacy_state(state)
    d = desktops.Desktops(state)
    d.set_tabs("default", ["alpha", "life"], "life")
    assert d.set_filter("default", dict(facets.empty(), groups=["Personal"]))
    new = d.fork("default", "Private", "user")
    assert new != "default" and d.active() == new                           # a fork opens
    assert load_json(d.path(new, "learned.json"), None) == LEGACY
    assert load_json(d.path(new, "pinned_docs.json"), None) == PINNED_DOCS
    assert [json.loads(l) for l in open(d.path(new, "events.jsonl"))] == EVENTS
    v = d.view()
    assert [x["name"] for x in v["list"]] == ["Mixed", "Private"] and v["list"][1]["icon"] == "user"
    assert v["tabs"] == ["alpha", "life"] and v["active_tab"] == "life" and v["filter"]["groups"] == ["Personal"]
    assert d.fork("default", "Work", "briefcase", dict(facets.empty(), families=["work"]))
    assert d.filter_of(d.active())["families"] == ["work"] and d.filter_of("default")["groups"] == ["Personal"]


def test_rename_icon_delete_and_switch_are_validated(tmp_path):
    d = desktops.Desktops(str(tmp_path / "state"))
    new = d.fork("default", "Copy", "star")
    assert d.rename(new, "  Research  ") and d.view()["list"][1]["name"] == "Research"
    assert not d.rename(new, "") and not d.rename(new, "x" * 80) and not d.rename("nope", "x")
    assert d.set_icon(new, "flask") and not d.set_icon(new, "<script>") and d.view()["list"][1]["icon"] == "flask"
    assert d.delete("default") == (False, "the default desktop stays")
    assert d.delete("nope") == (False, "unknown desktop")
    assert d.switch("default") and d.active() == "default"
    assert not d.switch("nope")
    d.switch(new)
    assert d.delete(new) == (True, None)
    assert d.active() == "default" and not os.path.exists(os.path.dirname(d.path(new, "x")))
    assert [x["id"] for x in d.view()["list"]] == ["default"]


def test_filter_includes_and_tabs_are_validated(tmp_path):
    d = desktops.Desktops(str(tmp_path / "state"))
    assert facets.normalize({"families": ["a"], "groups": None, "calendars": [], "categories": None, "include": ["project:a"]}) \
        == {"families": ["a"], "groups": None, "calendars": [], "categories": None, "include": ["project:a"]}
    assert facets.normalize({"families": "a"}) is None and facets.normalize({"include": [1]}) is None
    assert facets.normalize({"groups": ["Personal"]}) == dict(facets.empty(), groups=["Personal"])   # missing parts: unrestricted
    assert facets.normalize([]) is None and facets.normalize({"bogus": 1}) is None
    assert not d.set_filter("default", {"families": 7})
    assert d.include("default", "person:ann-ex", "Ann Ex") and d.include("default", "person:ann-ex", "Ann Ex")
    v = d.view()
    assert v["filter"]["include"] == ["person:ann-ex"] and v["labels"] == {"person:ann-ex": "Ann Ex"}
    assert not d.include("default", "", "x") and not d.include("default", "x" * 300, "x")
    assert d.exclude("default", "person:ann-ex") and d.view()["filter"]["include"] == [] and d.view()["labels"] == {}
    assert d.set_tabs("default", ["alpha"], "alpha") and d.view()["tabs"] == ["alpha"]
    assert not d.set_tabs("default", "alpha", None) and not d.set_tabs("default", [1], None)
    assert d.set_tabs("default", [], None) and d.view()["active_tab"] is None


def test_the_closed_until_memory_lives_with_the_tabs_and_is_validated(tmp_path):
    """CFG-1333: a tab that appeared by itself (a live session, running jobs) and was closed stays closed until that project's
    next session or a new job; the desktop keeps what was going when it was closed, beside its tabs."""
    d = desktops.Desktops(str(tmp_path / "state"))
    closed = {"lab": {"sid": None, "jobs": ["lane@70"]}, "life": {"sid": "31:s-31", "jobs": []}}
    assert d.set_tabs("default", ["alpha"], "alpha", closed) and d.view()["closed"] == closed
    assert d.set_tabs("default", ["alpha", "beta"], "beta") and d.view()["closed"] == closed, "no memory sent: the stored one stays"
    new = d.fork("default", "Private", "user")
    assert d.view()["closed"] == closed and d.active() == new, "a fork brings the memory along, like the tabs"
    assert d.set_tabs(new, [], None, {}) and d.view()["closed"] == {} and d.filter_of("default") is not None
    d.switch("default")
    assert d.view()["closed"] == closed
    for bad in ([], "x", {"x": "bad"}, {"x": {"sid": 5, "jobs": []}}, {"x": {"sid": None, "jobs": "k"}}, {"x": {"sid": None, "jobs": [1]}},
                {"": {"sid": None, "jobs": []}}, {"x": {"sid": None}}):
        assert not d.set_tabs("default", [], None, bad), bad
    assert d.view()["closed"] == closed, "a refused memory changes nothing"
    with open(d.index_path()) as fh:
        raw = json.load(fh)
    raw["desktops"]["default"]["closed"] = {"ok": {"sid": "1:a", "jobs": ["j"]}, "broken": 7}
    with open(d.index_path(), "w") as fh:
        json.dump(raw, fh)
    assert d.view()["closed"] == {"ok": {"sid": "1:a", "jobs": ["j"]}}, "a hand edit: the valid records stay, the broken one goes"
    assert desktops._clean({"name": "X", "closed": "nonsense"})["closed"] == {}


# ---- facets: what the fleet already knows, applied per kind ----
def _known(registry=REGISTRY, categories=("Work", "Academic")):
    from aos import sources
    ps = sources.load_projects(registry, "/h")
    return ps, facets.family_of(ps), facets.known(ps, list(categories))


def test_known_facets_come_from_registry_parents_groups_calendars_and_catalogs():
    ps, fam, k = _known()
    assert [f["id"] for f in k["families"]] == ["alpha", "work", "life"]
    assert fam == {"alpha": "alpha", "lab": "alpha", "work": "work", "beta": "work", "life": "life"}
    assert [g["id"] for g in k["groups"]] == ["Researchers", "Colleagues", "Personal", "WhatsApp"]
    assert [c["id"] for c in k["calendars"]] == ["outlook", "fleet"]
    assert [c["label"] for c in k["calendars"]] == ["Outlook", "Fleet calendar"]
    assert [c["id"] for c in k["categories"]] == ["Work", "Academic"]


def test_each_kind_passes_by_its_facet_a_named_project_or_an_explicit_include():
    _, fam, _ = _known()
    f = dict(facets.empty(), families=["work"], groups=["Colleagues"], calendars=["outlook"],
             categories=["Work"], include=["person:tom-far", "topic:thesis", "cal:2026-12-03:11:00:alpha-paper-deadline"])
    assert facets.project_ok(f, "beta", fam) and not facets.project_ok(f, "lab", fam)
    assert facets.project_ok(dict(f, include=["project:lab"]), "lab", fam)
    assert facets.person_ok(f, {"id": "person:ivo-nix", "group": "Colleagues"})
    assert not facets.person_ok(f, {"id": "person:rhea-sci", "group": "Researchers"})
    assert facets.person_ok(f, {"id": "person:tom-far", "group": "Researchers"})          # included by shift-click
    assert facets.doc_ok(f, {"category": "Work", "tags": ["org"]})
    assert not facets.doc_ok(f, {"category": "Academic", "tags": ["lab"]})
    assert facets.doc_ok(f, {"category": "Academic", "tags": ["thesis"]})                 # its label is included
    ev = lambda title, proj, src, i: {"id": i, "title": title, "project": proj, "source": src}   # noqa: E731
    assert facets.event_ok(f, ev("Board", "", "outlook", "cal:1"), fam)
    assert facets.event_ok(f, ev("@beta gate", "beta", "fleet", "cal:2"), fam)           # names a work project
    assert not facets.event_ok(f, ev("@life x", "life", "fleet", "cal:3"), fam)
    assert facets.event_ok(f, ev("@alpha p", "alpha", "fleet", "cal:2026-12-03:11:00:alpha-paper-deadline"), fam)
    assert facets.event_ok(facets.empty(), ev("x", "", "outlook", "cal:9"), fam)          # no restriction: everything


def test_words_become_facets_deterministically():
    _, _, k = _known()
    assert facets.work_word() == "work"
    work = facets.preset(k, "work")   # the preset: the work family's word ("work" in the public AFOS)
    assert (work["families"], work["categories"], work["include"]) == (["work"], ["Work"], [])
    priv = facets.preset(k, "private")   # the DEV: "private only" = everything that is not work
    assert (priv["families"], priv["categories"], priv["include"]) == (["alpha", "life"], ["Academic"], [])
    assert facets.without(k, "work") == priv and facets.without(k, "private") == work
    res = facets.preset(k, "research")   # the registry's Type names research; the Researchers group; nothing else
    assert res == {"families": ["alpha"], "groups": ["Researchers"], "calendars": [], "categories": [], "include": []}
    assert facets.preset(k, "bananas") is None and facets.without(k, "bananas") is None
    assert facets.parse_sentence("only work") == ("only", "work")
    assert facets.parse_sentence("Work only.") == ("only", "work")
    assert facets.parse_sentence("show only research") == ("only", "research")
    assert facets.parse_sentence("no work") == ("no", "work")
    assert facets.parse_sentence("without Work") == ("no", "work")
    assert facets.parse_sentence("private only") == ("only", "private")
    assert facets.parse_sentence("people bigger") is None and facets.parse_sentence("no, do it") is None
    assert facets.apply_sentence(k, "no work") == priv and facets.apply_sentence(k, "only private") == priv
    assert facets.apply_sentence(k, "only work") == work
    assert facets.apply_sentence(k, "only bananas") == "bananas" and facets.apply_sentence(k, "tell me a joke") is None


def test_the_work_word_names_the_colleagues_and_the_work_calendar():
    """UN-079: "a work only desktop" is the work's projects, colleagues, calendar and documents (the preset's own hint: "a copy
    showing only your work: its projects, colleagues and documents"); "private" is everything that is not work."""
    _, _, k = _known()
    assert facets.preset(k, "work") == {"families": ["work"], "groups": ["Colleagues"], "calendars": ["outlook"],
                                        "categories": ["Work"], "include": []}
    assert facets.preset(k, "private") == {"families": ["alpha", "life"], "groups": ["Researchers", "Personal", "WhatsApp"],
                                           "calendars": ["fleet"], "categories": ["Academic"], "include": []}


def test_a_desktop_based_on_a_project_takes_its_family_its_people_and_its_documents():
    from aos import sources
    ps, fam, k = _known()
    people = sources.load_people(CONTACTS)
    docs = sources.load_topics(CATALOGS)["documents"]
    f = facets.for_project("lab", fam, people, docs)
    assert f["families"] == ["alpha"] and f["groups"] == [] and f["calendars"] == [] and f["categories"] == []
    assert f["include"] == ["person:rhea-sci", "topic:lab"]   # her notes name alpha; the paper is tagged lab
    assert facets.for_project("life", fam, people, docs)["include"] == []


def test_people_rows_keep_the_text_that_names_projects_and_topics_can_be_rebuilt_from_fewer_documents():
    from aos import sources
    p = {x["name"]: x for x in sources.load_people(CONTACTS)}
    assert p["Rhea Sci"]["text"] == "Active reviews alpha papers" and p["Ann Ex"]["text"] == "Active"
    t = sources.load_topics(CATALOGS)
    v = sources.topics_view([d for d in t["documents"] if d["category"] == "Academic"])
    assert [c["name"] for c in v["categories"]] == ["Academic"] and {x["label"] for x in v["topics"]} == {"lab", "paper", "thesis"}
    assert v["folders"] == [{"folder": "nas:__FMS__/Academic", "count": 2}]
    assert sources.topics_view(t["documents"])["topics"] == t["topics"]


def test_calendar_events_carry_an_id_and_their_source():
    ev = calendar.parse_agenda(AGENDA)[0]["events"]
    assert ev[0]["source"] == "outlook" and ev[0]["id"] == "cal:2026-12-03:09:00:board-meeting"
    assert ev[1]["source"] == "fleet" and ev[1]["project"] == "beta"   # the fleet calendar's titles start with @project
    assert ev[3]["source"] == "outlook" and ev[3]["private"] is True


def test_copying_a_widget_onto_another_desktop_unhides_it_and_takes_its_side_and_weight():
    src = {"area:people": 1.3, "__side__": {"people": "right"}, "__heights__": {"people": 0.4}, "__empty__": ["empty-1", "empty-2"]}
    dst = {"__hidden__": ["area:people", "area:next"], "area:people": 0.5}
    out = desktops.copy_widget(src, dst, "people")
    assert out == {"__hidden__": ["area:next"], "area:people": 1.3, "__side__": {"people": "right"}}
    out = desktops.copy_widget(src, {}, "empty-2")
    assert out["__empty__"] == ["empty-1"]            # an empty widget: one more empty widget there
    assert desktops.copy_widget(src, dst, "chat") == dst and desktops.copy_widget(src, dst, "bogus") == dst


# ---- through the server: the filter is applied where items are assembled ----
def serve(tmp_path, monkeypatch, registry=REGISTRY, contacts=CONTACTS, catalogs=None, projects=PROJECT_DIRS, agenda=AGENDA):
    """A real server on a fake fleet (port 0, a temp state dir with the legacy single state): (base url, App, httpd)."""
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "dms" / "catalogs").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text(registry)
    (fleet / "cross-project" / "contacts.md").write_text(contacts)
    for name, text in (catalogs or CATALOGS).items():
        (fleet / "dms" / "catalogs" / name).write_text(text)
    for p in projects:
        (tmp_path / p).mkdir(parents=True)
        (tmp_path / p / "backlog.md").write_text(f"- [ ] [P1] `{p.split('/')[-1][:3].upper()}-1` **task of {p}**\n")
    _legacy_state(str(tmp_path / "state"))
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"),
                        port=0, model_url="http://127.0.0.1:9", brain="openai")
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    monkeypatch.setattr(app, "agenda", calendar.Agenda(runner=lambda argv: (0, agenda, "")))
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    return f"http://127.0.0.1:{httpd.server_address[1]}", app, httpd


@pytest.fixture
def live(tmp_path, monkeypatch):
    base, app, httpd = serve(tmp_path, monkeypatch)
    yield base, app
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


def _names(st, group):
    return sorted(i["name"] for i in st["items"][group] if not i["hidden"])


def _titles(base):
    return [e["title"] for e in _get(base + "/api/calendar?days=3")["days"][0]["events"]]


def test_state_carries_the_migrated_desktop_and_its_facets(live):
    base, _ = live
    st = _get(base + "/api/state")
    d = st["desktops"]
    assert d["active"] == "default" and d["list"] == [{"id": "default", "name": "Mixed", "icon": "home", "default": True}]
    assert d["filter"] == facets.empty() and d["tabs"] == [] and d["active_tab"] is None
    assert [f["id"] for f in d["facets"]["families"]] == ["alpha", "work", "life"]
    assert [c["id"] for c in d["facets"]["categories"]] == ["Academic", "Work"]
    assert st["layout"]["widths"] == LEGACY["__widths__"] and st["areas"]["topics"]["side"] == "left"   # migrated, not lost
    assert next(p for p in st["items"]["people"] if p["id"] == "person:ann-ex")["pinned"] is True
    assert next(p for p in st["items"]["projects"] if p["id"] == "project:alpha")["learned"] == 1.69
    assert "text" not in st["items"]["people"][0]


def test_the_items_stay_identical_between_polls_while_nothing_changed(live, monkeypatch):
    # the user 2026-12-22 22:38: "people widget keeps reloading every few seconds to minutes" — a WhatsApp contact's importance
    # decays with the clock (whatsapp_importance) and changed in its 6th decimal on every poll, so the page saw new data and redrew
    # the widget each time; the numbers the page gets are rounded like weight and usage. A clock-driven importance here:
    monkeypatch.setattr(server, "person_importance", lambda x, now: 0.2 + (now % 1000) * 1e-7)
    base, _ = live
    one = _get(base + "/api/state")["items"]
    time.sleep(2.5)
    two = _get(base + "/api/state")["items"]
    for g in ("people", "projects", "team", "topics", "entertainment"):
        for i in one[g]:
            assert i["importance"] == round(i["importance"], 3), (g, i["id"], i["importance"])
    assert one == two


def test_the_page_gets_the_work_presets_name_from_the_server(live):
    base, _ = live
    presets = _get(base + "/api/state")["desk_presets"]
    assert {k: (v["name"], v["icon"]) for k, v in presets.items()} == {"work": ("Work", "briefcase"), "private": ("Private", "user")}
    assert all(v["hint"] for v in presets.values()) and server.desk_aliases() == {}


def test_a_work_only_fork_filters_every_kind_and_the_mixed_desktop_keeps_everything(live):
    base, _ = live
    r = _post(base + "/api/desktops/fork", {"preset": "work"})
    assert r["ok"] and r["id"] != "default"
    st = _get(base + "/api/state")
    assert st["desktops"]["active"] == r["id"] and [x["name"] for x in st["desktops"]["list"]] == ["Mixed", "Work"]
    assert st["desktops"]["list"][1]["icon"] == "briefcase" and st["desktops"]["filter"]["families"] == ["work"]
    assert _names(st, "projects") == ["beta", "work"] and not {"Ann Ex", "Rhea Sci", "Tom Far"} & set(_names(st, "people"))
    assert [c["name"] for c in st["categories"]] == ["Work"] and _names(st, "topics") == ["org", "work"]
    assert [f["folder"] for f in st["folders"]] == ["nas:__FMS__/Work"]
    assert all(n["project"] in ("work", "beta") for n in st["next"])
    b = _get(base + "/api/board")
    assert {c["project"] for c in b["cards"]} == {"work", "beta"} and b["projects"] == ["work", "beta"]   # the registry's order
    assert "@beta gate review" in _titles(base) and "@alpha paper deadline" not in _titles(base)
    assert _post(base + "/api/desktops/switch", {"id": "default"}) == {"ok": True}
    st = _get(base + "/api/state")
    assert _names(st, "projects") == ["alpha", "beta", "lab", "life", "work"]
    assert _names(st, "people") == ["Ann Ex", "Ivo Nix", "Rhea Sci", "Tom Far"]
    assert _titles(base) == DAY_TITLES


def test_a_private_only_fork_is_the_complement(live):
    base, _ = live
    _post(base + "/api/desktops/fork", {"preset": "private"})
    st = _get(base + "/api/state")
    assert st["desktops"]["list"][1]["name"] == "Private" and st["desktops"]["list"][1]["icon"] == "user"
    assert _names(st, "projects") == ["alpha", "lab", "life"] and {"Ann Ex", "Rhea Sci", "Tom Far"} <= set(_names(st, "people"))
    assert [c["name"] for c in st["categories"]] == ["Academic"]
    assert "@alpha paper deadline" in _titles(base) and "@beta gate review" not in _titles(base)


def test_a_work_only_fork_shows_the_colleagues_and_the_work_calendar_and_private_shows_neither(live):
    base, _ = live
    _post(base + "/api/desktops/fork", {"preset": "work"})
    st = _get(base + "/api/state")
    assert _names(st, "people") == ["Ivo Nix"]
    assert _titles(base) == ["Board meeting", "@beta gate review", "Dentist"]
    _post(base + "/api/desktops/switch", {"id": "default"})
    _post(base + "/api/desktops/fork", {"preset": "private"})
    assert _names(_get(base + "/api/state"), "people") == ["Ann Ex", "Rhea Sci", "Tom Far"]
    assert _titles(base) == ["@alpha paper deadline"]


def test_each_desktop_learns_on_its_own_and_reset_forgets_the_active_one_only(live):
    base, _ = live
    new = _post(base + "/api/desktops/fork", {"name": "Second", "icon": "star"})["id"]
    w0 = next(p for p in _get(base + "/api/state")["items"]["projects"] if p["name"] == "life")["weight"]
    _post(base + "/api/signal", {"item": "project:life", "op": "grow"})
    _post(base + "/api/signal", {"item": "project:life", "op": "open"})
    _post(base + "/api/layout", {"sides": {"people": "right"}})
    st = _get(base + "/api/state")
    life = next(p for p in st["items"]["projects"] if p["name"] == "life")
    assert life["weight"] > w0 and life["learned"] > 1 and life["usage"] > 0 and st["areas"]["people"]["side"] == "right"
    _post(base + "/api/desktops/switch", {"id": "default"})
    st = _get(base + "/api/state")
    life = next(p for p in st["items"]["projects"] if p["name"] == "life")
    assert life["learned"] == 1 and life["usage"] == 0 and st["areas"]["people"]["side"] is None   # the Mixed desktop did not learn it
    assert st["layout"]["widths"] == LEGACY["__widths__"]
    _post(base + "/api/reset-layout", {})
    assert _get(base + "/api/state")["layout"]["widths"] == {}
    _post(base + "/api/desktops/switch", {"id": new})
    st = _get(base + "/api/state")
    assert st["layout"]["widths"] == LEGACY["__widths__"] and st["areas"]["people"]["side"] == "right"   # the fork kept its own


def test_shift_click_include_adds_the_item_shows_it_and_opens_that_desktop(live):
    base, _ = live
    work = _post(base + "/api/desktops/fork", {"preset": "work"})["id"]
    people0, titles0 = _names(_get(base + "/api/state"), "people"), _titles(base)   # what the work desktop shows by itself
    assert "Rhea Sci" not in people0 and "@alpha paper deadline" not in titles0
    _post(base + "/api/desktops/switch", {"id": "default"})
    r = _post(base + "/api/desktops/include", {"id": work, "item": "person:rhea-sci", "label": "Rhea Sci"})
    assert r == {"ok": True}
    st = _get(base + "/api/state")
    assert st["desktops"]["active"] == work and _names(st, "people") == sorted(people0 + ["Rhea Sci"])
    assert st["desktops"]["filter"]["include"] == ["person:rhea-sci"] and st["desktops"]["labels"] == {"person:rhea-sci": "Rhea Sci"}
    _post(base + "/api/desktops/include", {"id": work, "item": "project:life", "label": "life"})
    _post(base + "/api/desktops/include", {"id": work, "item": "cal:2026-12-03:11:00:alpha-paper-deadline", "label": "@alpha paper deadline"})
    st = _get(base + "/api/state")
    assert _names(st, "projects") == ["beta", "life", "work"]
    assert _titles(base) == [t for t in DAY_TITLES if t in titles0 or t == "@alpha paper deadline"]   # in the day's order
    assert _post(base + "/api/desktops/exclude", {"id": work, "item": "project:life"}) == {"ok": True}
    assert _names(_get(base + "/api/state"), "projects") == ["beta", "work"]
    assert _post(base + "/api/desktops/include", {"id": "nope", "item": "project:life"})["ok"] is False


def test_shift_click_on_a_widget_header_copies_it_onto_the_picked_desktop(live):
    base, _ = live
    new = _post(base + "/api/desktops/fork", {"name": "Bare", "icon": "star"})["id"]
    _post(base + "/api/signal", {"item": "area:people", "op": "hide"})
    assert _get(base + "/api/state")["areas"]["people"]["hidden"] is True
    _post(base + "/api/desktops/switch", {"id": "default"})
    _post(base + "/api/layout", {"sides": {"people": "center"}})
    assert _post(base + "/api/desktops/widget", {"id": new, "widget": "people"}) == {"ok": True}
    st = _get(base + "/api/state")
    assert st["desktops"]["active"] == new and st["areas"]["people"] == {"weight": st["areas"]["people"]["weight"], "hidden": False, "side": "center"}
    assert _post(base + "/api/desktops/widget", {"id": new, "widget": "bogus"})["ok"] is False


def test_a_new_desktop_based_on_a_project(live):
    base, _ = live
    r = _post(base + "/api/desktops/from-project", {"project": "lab"})
    assert r["ok"]
    st = _get(base + "/api/state")
    d = st["desktops"]
    assert d["active"] == r["id"] and d["list"][-1]["name"] == "lab" and d["list"][-1]["icon"] == "flask"
    assert d["filter"] == {"families": ["alpha"], "groups": [], "calendars": [], "categories": [],
                           "include": ["person:rhea-sci", "topic:lab"]}
    assert d["labels"] == {"person:rhea-sci": "Rhea Sci", "topic:lab": "lab"}
    assert _names(st, "projects") == ["alpha", "lab"] and _names(st, "people") == ["Rhea Sci"]
    assert _names(st, "topics") == ["lab", "paper"] and [c["name"] for c in st["categories"]] == ["Academic"]
    assert _titles(base) == ["@alpha paper deadline"]
    assert _post(base + "/api/desktops/from-project", {"project": "nope"})["ok"] is False


def test_rename_icon_delete_through_the_api_and_the_default_is_refused(live):
    base, _ = live
    new = _post(base + "/api/desktops/fork", {"name": "Tmp", "icon": "star"})["id"]
    assert _post(base + "/api/desktops/rename", {"id": new, "name": "Research"}) == {"ok": True}
    assert _post(base + "/api/desktops/icon", {"id": new, "icon": "flask"}) == {"ok": True}
    assert _post(base + "/api/desktops/icon", {"id": new, "icon": "nope"})["ok"] is False
    assert _post(base + "/api/desktops/delete", {"id": "default"}) == {"ok": False, "error": "the default desktop stays"}
    assert _post(base + "/api/desktops/delete", {"id": new}) == {"ok": True}
    st = _get(base + "/api/state")["desktops"]
    assert st["active"] == "default" and [x["id"] for x in st["list"]] == ["default"]
    assert _post(base + "/api/desktops/explode", {})["ok"] is False


def test_chat_tabs_live_on_the_desktop(live):
    base, _ = live
    assert _post(base + "/api/desktops/tabs", {"tabs": ["alpha", "life"], "active": "life"}) == {"ok": True}
    assert _get(base + "/api/state")["desktops"]["tabs"] == ["alpha", "life"]
    new = _post(base + "/api/desktops/fork", {"name": "F", "icon": "star"})["id"]
    _post(base + "/api/desktops/tabs", {"tabs": ["lab"], "active": "lab"})
    _post(base + "/api/desktops/switch", {"id": "default"})
    d = _get(base + "/api/state")["desktops"]
    assert d["tabs"] == ["alpha", "life"] and d["active_tab"] == "life"
    _post(base + "/api/desktops/switch", {"id": new})
    assert _get(base + "/api/state")["desktops"]["tabs"] == ["lab"]
    assert _post(base + "/api/desktops/tabs", {"tabs": "x"})["ok"] is False
    # CFG-1333: the 'closed until' memory of the tabs that appeared by themselves travels with the tabs, per desktop
    closed = {"life": {"sid": "31:s-31", "jobs": []}}
    assert _post(base + "/api/desktops/tabs", {"tabs": ["lab"], "active": "lab", "closed": closed}) == {"ok": True}
    assert _get(base + "/api/state")["desktops"]["closed"] == closed
    _post(base + "/api/desktops/switch", {"id": "default"})
    assert _get(base + "/api/state")["desktops"]["closed"] == {}
    assert _post(base + "/api/desktops/tabs", {"tabs": [], "active": None, "closed": [1]})["ok"] is False


def test_a_filter_or_layout_sentence_in_the_chat_changes_nothing_it_is_a_chat_line(live):
    # CFG-1367 (the DEV 2026-12-08, option (a)): every chat line goes to the Coordinator; AFOS never applies one as a
    # desktop-filter or layout command itself — the desktop's filter is set in its own editor (below), the layout by hand
    base, _ = live
    _post(base + "/api/desktops/fork", {"name": "Words", "icon": "star"})
    before = _get(base + "/api/state")
    for line in ("only work", "private only", "only research", "people bigger"):
        r = _post(base + "/api/chat", {"text": line})
        assert "applied" not in r and r["reply"], (line, r)
    st = _get(base + "/api/state")
    assert st["desktops"]["filter"] == before["desktops"]["filter"] and st["areas"] == before["areas"]
    _post(base + "/api/desktops/switch", {"id": "default"})
    assert _get(base + "/api/state")["desktops"]["filter"] == facets.empty()   # the Mixed desktop was never touched


def test_facet_editor_changes_what_shows(live):
    base, _ = live
    _post(base + "/api/desktops/fork", {"preset": "work"})
    did = _get(base + "/api/state")["desktops"]["active"]
    f = dict(facets.preset(facets.known([], ["Work"]), "work"), families=[])
    assert _post(base + "/api/desktops/filter", {"id": did, "filter": f}) == {"ok": True}
    assert _names(_get(base + "/api/state"), "projects") == []
    f["families"] = None
    _post(base + "/api/desktops/filter", {"id": did, "filter": f})
    assert _names(_get(base + "/api/state"), "projects") == ["alpha", "beta", "lab", "life", "work"]
    assert _post(base + "/api/desktops/filter", {"id": did, "filter": {"families": 3}})["ok"] is False
