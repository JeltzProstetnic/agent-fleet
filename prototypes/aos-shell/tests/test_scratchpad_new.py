"""A new, empty scratchpad from the chat's "+" (CFG-1713, UN-087). The owner 2026-12-23: "the chat plus menu has an item alerady,
which should bring up an empty scratchpad"; Q-1713-FILE: "if opened by or fromwithin a session then in the sesions project, else
fisrt option" — the first option: ~/scratchpads, dated (YYYY-MM-DD-HHMM.md), renamed when it gets a title, in no git repo.

+ › Scratchpad in a widget or tab showing a project's session: an empty file in <project>/scratchpads/, the pad's project that
session (slice 1's record — the session co-edits it later); anywhere else (Home's coordinator, a persona or person chat): an empty
file in ~/scratchpads/ on the machine AFOS runs on. The page never names a path: only those two roots, and a title renames the
file in its own folder, never over another file."""
import os
import re
import time

import pytest

from aos import scratchpad
from test_scratchpad import _post, _req, _server, _text

DATED = re.compile(r"^\d{4}-\d{2}-\d{2}-\d{4}(-\d+)?\.md$")


# ---- the pure half -----------------------------------------------------------------------------------------------------------
def test_a_new_scratchpad_is_named_by_the_minute_and_two_in_one_minute_do_not_collide(tmp_path):
    t = time.mktime((2026, 12, 23, 23, 51, 7, 0, 0, -1))
    assert scratchpad.dated_name(str(tmp_path), t) == "2026-12-23-2351.md"
    (tmp_path / "2026-12-23-2351.md").write_text("")
    assert scratchpad.dated_name(str(tmp_path), t) == "2026-12-23-2351-2.md"
    (tmp_path / "2026-12-23-2351-2.md").write_text("")
    assert scratchpad.dated_name(str(tmp_path), t) == "2026-12-23-2351-3.md"


def test_a_title_becomes_a_file_name_without_any_path_in_it():
    assert scratchpad.title_slug("My Plan: v2!") == "my-plan-v2"
    assert scratchpad.title_slug("  Systemprompt für Companion ") == "systemprompt-für-companion"
    assert scratchpad.title_slug("../../etc/passwd") == "etc-passwd"
    assert scratchpad.title_slug("x" * 200) == "x" * 80
    for bad in ("", "   ", "../..", "///", None, 7, "\x00\x01"):
        assert scratchpad.title_slug(bad) is None, repr(bad)


def test_the_store_makes_an_empty_file_in_its_root_and_opens_it_as_a_pad_it_may_rename(tmp_path):
    root = tmp_path / "scratchpads"
    p = scratchpad.Pads(str(tmp_path / "state" / "scratchpads.json"), clock=lambda: time.mktime((2026, 12, 23, 23, 51, 0, 0, 0, -1)),
                        token=iter(f"id{i}" for i in range(9)).__next__)
    a = p.new(str(root), None, "chat")
    assert (a["ok"], a["id"], a["name"], a["place"]) == (True, "id0", "2026-12-23-2351.md", "chat"), a
    f = root / "2026-12-23-2351.md"
    assert f.read_text() == "" and [(r["id"], r["path"], r["project"], r["made"]) for r in p.view()] == [("id0", str(f), None, True)]
    b = p.new(str(root), "alpha", "chatw-1")
    assert b["name"] == "2026-12-23-2351-2.md" and (root / b["name"]).exists()
    # a title renames it in its own folder; the text stays; never over another file
    f.write_text("hello\n")
    r = p.rename("id0", "Plan for Monday")
    assert r["ok"] and r["name"] == "plan-for-monday.md" and not f.exists() and (root / "plan-for-monday.md").read_text() == "hello\n", r
    assert [(x["name"], x["path"]) for x in p.view() if x["id"] == "id0"] == [("plan-for-monday.md", str(root / "plan-for-monday.md"))]
    r2 = p.rename("id1", "plan for monday")
    assert r2["ok"] and r2["name"] == "plan-for-monday-2.md" and (root / "plan-for-monday.md").read_text() == "hello\n", r2
    assert p.rename("id0", "Plan for Monday")["name"] == "plan-for-monday.md", "its own name again: nothing to do"
    assert p.rename("id0", "///")["ok"] is False and p.rename("nope", "x")["ok"] is False
    # kept across a restart, still renameable
    q = scratchpad.Pads(str(tmp_path / "state" / "scratchpads.json"))
    assert {x["id"]: x["made"] for x in q.view()} == {"id0": True, "id1": True}


def test_only_a_scratchpad_made_from_plus_is_renamed_a_file_a_session_opened_never(tmp_path):
    f = tmp_path / "notes.md"
    f.write_text("x\n")
    p = scratchpad.Pads(str(tmp_path / "scratchpads.json"), token=lambda: "id0")
    p.open(str(f), "alpha", "", "chat")
    r = p.rename("id0", "other")
    assert r["ok"] is False and f.read_text() == "x\n" and not (tmp_path / "other.md").exists(), r
    assert p.view()[0]["made"] is False


def test_a_root_that_is_no_folder_is_refused(tmp_path):
    (tmp_path / "scratchpads").write_text("a file, not a folder")
    p = scratchpad.Pads(str(tmp_path / "state" / "scratchpads.json"))
    r = p.new(str(tmp_path / "scratchpads"), None, "chat")
    assert r["ok"] is False and p.view() == [], r


# ---- the server's door -------------------------------------------------------------------------------------------------------
@pytest.fixture
def afos(tmp_path):
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    rows = "".join(f"| {n} | P1 | — | `~/{n}` |\n" for n in ("alpha", "cfg-agent-fleet", "ghost"))
    (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path |\n|---|---|---|---|\n" + rows)
    for n in ("alpha", "cfg-agent-fleet"):   # ghost: in the registry, its folder not on this machine
        (tmp_path / n).mkdir()
    httpd, port, app = _server(tmp_path)
    yield port, app
    httpd.shutdown()


def _new(port, **body):
    return _post(port, "/api/scratchpads", {"op": "new", **body})


def test_plus_scratchpad_in_a_sessions_widget_lands_in_that_project_and_names_it_the_pads_project(afos, tmp_path):
    port, app = afos
    st, r = _new(port, session="alpha", place="chat")
    assert st == 200 and r["ok"] and DATED.match(r["name"]), r
    f = tmp_path / "alpha" / "scratchpads" / r["name"]
    assert f.exists() and f.read_text() == ""
    rec = next(p for p in app.pads.view() if p["id"] == r["id"])
    assert (rec["path"], rec["project"], rec["made"]) == (str(f), "alpha", True), rec
    st, g = _req(port, f"/api/scratchpad/{r['id']}")
    assert (st, g["ok"], g["text"]) == (200, True, "")
    # his typing reaches that file, as any scratchpad's
    st, s = _text(port, r["id"], "save", "first line\n", base=g["etag"])
    assert s["ok"] and f.read_text() == "first line\n", s


def test_plus_scratchpad_on_home_a_persona_or_nowhere_lands_in_the_home_scratchpads(afos, tmp_path):
    port, app = afos
    for body in ({}, {"session": None}, {"session": ""}, {"session": app.coord_key}):
        st, r = _new(port, **body)
        assert st == 200 and r["ok"] and DATED.match(r["name"]), (body, r)
        f = tmp_path / "scratchpads" / r["name"]
        assert f.exists(), (body, r)
        assert next(p for p in app.pads.view() if p["id"] == r["id"])["project"] is None
    assert len(os.listdir(tmp_path / "scratchpads")) == 4, "four in one minute: four files, none overwritten"
    assert not (tmp_path / "cfg-agent-fleet" / "scratchpads").exists(), "the coordinator's Home is ~/scratchpads, not its repo"


def test_the_page_never_names_a_path_and_an_unknown_session_is_refused(afos, tmp_path):
    port, app = afos
    for body in ({"path": str(tmp_path / "x.md")}, {"dir": str(tmp_path)}, {"name": "x.md"}, {"root": "/tmp"},
                 {"session": "nope"}, {"session": "../alpha"}, {"session": "alpha/../.."}, {"session": str(tmp_path / "alpha")},
                 {"session": ["alpha"]}, {"session": "ghost"}):
        st, r = _new(port, **body)
        assert st == 400 and r["ok"] is False, (body, st, r)
    assert _post(port, "/api/scratchpads", {"op": "dance"})[0] == 400
    assert app.pads.view() == [] and not (tmp_path / "scratchpads").exists() and not (tmp_path / "alpha" / "scratchpads").exists()
    assert not (tmp_path / "ghost").exists(), "a project whose folder is not on this machine gets none made"


def test_a_title_renames_the_file_in_its_folder_never_over_another_and_never_a_sessions_file(afos, tmp_path):
    port, app = afos
    _, a = _new(port, session="alpha")
    _, b = _new(port, session="alpha")
    folder = tmp_path / "alpha" / "scratchpads"
    (folder / a["name"]).write_text("mine\n")
    st, r = _text(port, a["id"], "rename", "Plan / Monday")
    assert (st, r["ok"], r["name"]) == (200, True, "plan-monday.md") and (folder / "plan-monday.md").read_text() == "mine\n", r
    assert not (folder / a["name"]).exists()
    st, r = _text(port, b["id"], "rename", "plan monday")
    assert r["ok"] and r["name"] == "plan-monday-2.md" and (folder / "plan-monday.md").read_text() == "mine\n", r
    assert [p["name"] for p in _req(port, "/api/fleet-state")[1]["pads"] if p["id"] == a["id"]] == ["plan-monday.md"]
    assert _text(port, a["id"], "rename", "  ")[0] == 400
    # a file a session opened keeps its name
    f = tmp_path / "notes.md"
    f.write_text("x\n")
    _req(port, "/api/fleet-state")
    st, o = _post(port, "/api/opens", {"op": "request", "path": str(f), "project": "alpha", "words": ""})
    assert o["ok"], o
    st, r = _text(port, o["key"], "rename", "other")
    assert st == 400 and r["ok"] is False and f.exists() and not (tmp_path / "other.md").exists(), r


def test_the_place_is_a_chat_widget_on_the_desk_else_the_chat(afos):
    port, app = afos
    _, r = _new(port, place="chatw-99")
    assert r["place"] == "chat"
