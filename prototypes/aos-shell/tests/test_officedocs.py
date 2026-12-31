"""aos/officedocs.py (CFG-1507 C4/C5, server half): which documents the embedded office may open and how a new one is made.
Only files under the allowed roots (the registry's project checkouts under his home, the AFOS inbox, the office state dir) —
never a path outside, a climb, or a symlink that leaves them; a PC document through aos/officepc.py; a NEW document needs a name
and a folder (the owner's Q-1507-NAME; default the project's docs/), never overwrites, and is a real empty package
(aos/blankdocs.py). The editor is a fake discovery (no CODE here); the PC is a fake hop."""
import json
import os
import stat

import pytest

from aos import blankdocs, machines, officedocs, officepc, officeproxy, winremote, wopi
from test_winremote import CONFIG, Fake

HERE = os.path.dirname(os.path.abspath(__file__))
DISCOVERY = open(os.path.join(HERE, "fixtures", "wopi-discovery.xml"), encoding="utf-8").read()
ORIGIN = "http://127.0.0.1:8434"   # the WOPI listener's (review HIGH-1)


class FakeCode:
    """officeproxy.Code as officedocs uses it: configured, alive, the editor's address from the fixture discovery."""

    def __init__(self, up=True, configured=True):
        self.up, self._configured = up, configured
        self.disc = wopi.parse_discovery(DISCOVERY)

    def configured(self):
        return self._configured

    def alive(self):
        return self._configured and self.up

    def editor(self, name, wopisrc):
        if not self.alive():
            return None
        src = wopi.action_url(self.disc, name)
        return ("/office/browser/abc1234/cool.html?WOPISrc=" + wopisrc) if src else None


@pytest.fixture
def world(tmp_path):
    home = tmp_path / "home"
    proj = home / "cfg-agent-fleet"
    (proj / "docs").mkdir(parents=True)
    (proj / "docs" / "Angebot.docx").write_bytes(b"PK\x03\x04 angebot")
    (home / "other").mkdir()
    (home / "other" / "secret.docx").write_bytes(b"PK\x03\x04 secret")
    (proj / "link.docx").symlink_to(home / "other" / "secret.docx")
    state = tmp_path / "state"
    host = wopi.Host(str(state / "office" / "versions"), origin=ORIGIN, post_origin="http://127.0.0.1:8431", user=("mg", "Owner"))
    code = FakeCode()
    projects = {"cfg-agent-fleet": str(proj), "otherproj": str(home / "otherproj")}
    docs = officedocs.Docs(host, code, roots=lambda: [str(proj), str(state / "office")], projects=lambda: dict(projects), state_dir=str(state))
    return {"home": home, "proj": proj, "state": state, "host": host, "code": code, "docs": docs}


# ---- the roots -------------------------------------------------------------------------------------------------------------------
def test_only_files_under_the_allowed_roots_open_and_no_symlink_leaves_them(world):
    d, proj, home = world["docs"], world["proj"], world["home"]
    st, body = d.open_path(str(proj / "docs" / "Angebot.docx"), "chat", "cfg-agent-fleet")
    assert st == 200 and body["ok"] is True and body["doc"]["name"] == "Angebot.docx" and body["doc"]["token"]
    assert body["doc"]["editor"] == "/office/browser/abc1234/cool.html?WOPISrc=" + body["doc"]["wopisrc"] and body["doc"]["project"] == "cfg-agent-fleet"
    assert body["doc"]["wopisrc"].startswith(ORIGIN + "/wopi/files/")
    assert "path" not in body["doc"] and str(proj) not in json.dumps(body)
    for bad in (str(home / "other" / "secret.docx"), str(proj / "link.docx"), str(proj / "docs" / ".." / ".." / "other" / "secret.docx"),
                "docs/Angebot.docx", str(proj / "docs"), str(proj / "docs" / "missing.docx"), "", None, str(proj) + "\x00/x.docx"):
        st, body = d.open_path(bad, "chat", None)
        assert st in (400, 403, 404) and body["ok"] is False and body["error"], bad
    assert [v["name"] for v in world["host"].view()] == ["Angebot.docx"], "nothing else got a record"


def test_a_file_that_is_not_an_office_document_or_has_no_editor_is_refused(world):
    d, proj = world["docs"], world["proj"]
    (proj / "docs" / "notes.md").write_text("x")
    (proj / "docs" / "paper.pdf").write_bytes(b"%PDF")
    assert d.open_path(str(proj / "docs" / "notes.md"), "chat", None)[0] == 400
    assert d.open_path(str(proj / "docs" / "paper.pdf"), "chat", None)[0] == 400, "the discovery has only a view action for PDF"


def test_without_a_configured_or_reachable_office_nothing_opens(world):
    d, proj = world["docs"], world["proj"]
    world["code"].up = False
    st, body = d.open_path(str(proj / "docs" / "Angebot.docx"), "chat", None)
    assert st == 503 and officeproxy.UNREACHABLE in body["error"] and world["host"].view() == []
    world["code"]._configured = False
    st, body = d.open_path(str(proj / "docs" / "Angebot.docx"), "chat", None)
    assert st == 503 and officeproxy.UNCONFIGURED in body["error"]
    assert d.view()["configured"] is False and d.view()["alive"] is False


def test_the_view_lists_the_open_documents_and_what_waits_for_the_pc(world):
    d, proj = world["docs"], world["proj"]
    assert d.view() == {"configured": True, "alive": True, "docs": [], "pending": []}
    st, body = d.open_path(str(proj / "docs" / "Angebot.docx"), "cw-1", "cfg-agent-fleet")
    v = d.view()
    assert [x["name"] for x in v["docs"]] == ["Angebot.docx"] and v["docs"][0]["place"] == "cw-1" and "token" not in v["docs"][0]
    assert d.close(body["doc"]["id"]) == (200, {"ok": True}) and d.view()["docs"] == [] and d.close("nope")[0] == 404


# ---- a new document ----------------------------------------------------------------------------------------------------------------
def test_a_new_document_needs_a_name_and_lands_in_the_project_s_docs_by_default(world):
    d, proj = world["docs"], world["proj"]
    st, body = d.new({"kind": "writer", "project": "cfg-agent-fleet"}, "chat")
    assert st == 400 and body["ok"] is False and body["need"] == ["name"] and body["folder"] == str(proj / "docs"), "the page asks him first (Q-1507-NAME)"
    st, body = d.new({"kind": "writer", "name": "Brief an Müller", "project": "cfg-agent-fleet"}, "chat")
    assert st == 200 and body["ok"] is True
    path = proj / "docs" / "Brief an Müller.docx"
    assert path.is_file() and path.read_bytes() == blankdocs.blank("docx") and stat.S_IMODE(path.stat().st_mode) == 0o600
    assert body["doc"]["name"] == "Brief an Müller.docx" and body["doc"]["project"] == "cfg-agent-fleet" and body["doc"]["editor"] and body["doc"]["token"]
    assert body["folder"] == str(proj / "docs") and body["doc"]["place"] == "chat"
    # the same name again: never overwritten
    st, body = d.new({"kind": "writer", "name": "Brief an Müller", "project": "cfg-agent-fleet"}, "chat")
    assert st == 409 and body["ok"] is False and body["exists"] is True and path.read_bytes() == blankdocs.blank("docx")
    # an explicit folder inside a root, created one level deep when missing; the name's own extension wins
    st, body = d.new({"kind": "calc", "name": "Zahlen.ods", "folder": str(proj / "docs" / "2026")}, "cw-2")
    assert st == 200 and (proj / "docs" / "2026" / "Zahlen.ods").read_bytes() == blankdocs.blank("ods") and body["doc"]["place"] == "cw-2"
    assert body["doc"]["project"] is None


def test_a_new_document_outside_the_roots_or_without_a_folder_or_of_an_unknown_kind_is_refused(world):
    d, proj, home = world["docs"], world["proj"], world["home"]
    for body, why in (({"kind": "writer", "name": "x", "folder": str(home / "other")}, "outside"),
                      ({"kind": "writer", "name": "x", "folder": str(proj / "a" / "b" / "c")}, "two missing levels"),
                      ({"kind": "writer", "name": "x", "folder": "docs"}, "relative"),
                      ({"kind": "writer", "name": "x"}, "no project, no folder"),
                      ({"kind": "writer", "name": "x", "project": "nope"}, "unknown project"),
                      ({"kind": "writer", "name": "x", "project": "otherproj"}, "a project whose checkout is not here"),
                      ({"kind": "math", "name": "x", "project": "cfg-agent-fleet"}, "unknown kind"),
                      ({"kind": "writer", "name": "../x", "project": "cfg-agent-fleet"}, "a name with a folder"),
                      ({"kind": "writer", "name": "x.doc", "project": "cfg-agent-fleet"}, "a kind no blank is made for"),
                      ("not a dict", "no body")):
        st, out = d.new(body, "chat")
        assert st in (400, 403, 404) and out["ok"] is False and out["error"], why
    assert not (home / "other" / "x.docx").exists() and sorted(os.listdir(proj / "docs")) == ["Angebot.docx"]
    assert world["host"].view() == []


# ---- a PC document ----------------------------------------------------------------------------------------------------------------
@pytest.mark.owner
def test_a_pc_document_is_fetched_over_the_hop_and_saved_straight_back(world):
    from test_officepc import WIN, PcDisk
    disk = PcDisk()
    fake = Fake({"win.file": disk})
    link = winremote.PcLink(machines.Machines(CONFIG, runner=fake), "wsl")
    d = world["docs"]
    d.pc = officepc.PcFiles(link, os.path.join(str(world["state"]), "office"))
    st, body = d.open_pc(WIN, "chat", None)
    assert st == 200 and body["doc"]["name"] == "Angebot.docx" and body["doc"]["remote"] is True and body["doc"]["pending"] is False
    rec = body["doc"]
    h = world["host"]
    info = h.route("GET", f"/wopi/files/{rec['id']}", {"access_token": rec["token"]}, {})[1]
    assert info["Size"] == 13 and h.route("GET", f"/wopi/files/{rec['id']}/contents", {"access_token": rec["token"]}, {})[1] == b"PK\x03\x04 pc bytes"
    assert info["PostMessageOrigin"] == "http://127.0.0.1:8431", "the configured page origin, not the WOPI listener's"
    st, _, _ = h.route("POST", f"/wopi/files/{rec['id']}/contents", {"access_token": rec["token"]}, {"X-COOL-WOPI-Timestamp": info["LastModifiedTime"]}, b"PK\x03\x04 edited")
    assert st == 200 and disk.data == b"PK\x03\x04 edited"
    fake.down = True
    assert d.open_pc(WIN, "chat", None)[0] == 503, "PC off: nothing to open"
    d.pc = None
    st, body = d.open_pc(WIN, "chat", None)
    assert st == 400 and "PC" in body["error"], "no PC on this installation"
    assert d.flush() == (200, {"ok": True, "written": [], "conflicts": [], "waiting": []})
