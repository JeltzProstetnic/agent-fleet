"""Scratchpads, slice 1 (CFG-1214, UN-087). The user, 2026-12-03, verbatim: "curently when you present markdowns or similar stuff
to me in notepad, that behavior must be implemented differently in the agenticos: it becomes a scratchpad feature, a chat tab on
the same level as session chat, person chat, mixed chat should be scratchpad tabs named like the markdown or txt or whatever text
file is their persistence layer, but live, so that claude code can react live to edits the user makes within the documents".
Q-087-NOTEPAD: "Sync yes, LLM only on scratchpad edits" — a save made outside always updates an open scratchpad; when both sides
changed, nothing is overwritten silently: merge / fork / overwrite.

This slice: a text file a session opens (open-file.sh → POST /api/opens) is a scratchpad record here — the file is the
persistence layer, served and written by id only — kept across a restart in state/scratchpads.json, marked with the session that
opened it (project, words) for slice 2's LLM. No LLM, no chunking, nothing sent to a session here."""
import json
import os
import threading
import urllib.error
import urllib.parse
import urllib.request

import pytest

import server
from aos import chatwidgets, opens, scratchpad
from aos.seeds import save_json


# ---- the pure half -----------------------------------------------------------------------------------------------------------
def test_a_scratchpad_tab_is_pad_colon_id_never_a_hand_tab_of_a_chat_widget():
    assert scratchpad.is_tab("pad:ab12cd") and scratchpad.key_of("pad:ab12cd") == "ab12cd" and scratchpad.tab_of("ab12cd") == "pad:ab12cd"
    for t in ("pad:", "pads:x", "office:lo-1", "", None, 7):
        assert not scratchpad.is_tab(t), repr(t)
    # a chat widget shows one (its active tab) but never lists it among its hand tabs — like a docked document (office:lo-1)
    rec = chatwidgets.of({"__chatw__": {"chatw-1": {"tabs": ["alpha", "pad:ab12cd"], "active": "pad:ab12cd"}}})["chatw-1"]
    assert rec == {"tabs": ["alpha"], "active": "pad:ab12cd"}
    assert not chatwidgets.tab_ok("pad:ab12cd") and chatwidgets.tab_ok("alpha")


def test_a_fork_lands_next_to_the_file_numbered_from_one_and_windows_line_endings_are_kept(tmp_path):
    f = tmp_path / "plan notes.md"
    f.write_text("x")
    assert scratchpad.fork_path(str(f)) == str(tmp_path / "plan notes.fork-1.md")
    (tmp_path / "plan notes.fork-1.md").write_text("y")
    assert scratchpad.fork_path(str(f)) == str(tmp_path / "plan notes.fork-2.md")
    assert scratchpad.fork_path(str(tmp_path / "Makefile")) == str(tmp_path / "Makefile.fork-1")
    assert scratchpad.eol_of("a\r\nb\r\n") == "\r\n" and scratchpad.eol_of("a\nb\r\n\n") == "\n" and scratchpad.eol_of("") == "\n"
    assert scratchpad.with_eol("a\nb\n", "\r\n") == "a\r\nb\r\n" and scratchpad.with_eol("a\r\nb\n", "\n") == "a\nb\n"


def test_the_store_opens_a_file_once_keeps_it_on_disk_and_forgets_it_on_close(tmp_path):
    f = tmp_path / "notes.md"
    f.write_text("hello\n")
    p = scratchpad.Pads(str(tmp_path / "state" / "scratchpads.json"), clock=lambda: 1000.0, token=iter(f"id{i}" for i in range(9)).__next__)
    a = p.open(str(f), "alpha", "show me the plan", "chatw-1")
    assert (a["ok"], a["id"], a["place"]) == (True, "id0", "chatw-1"), a
    v = p.view()
    assert [(r["id"], r["name"], r["path"], r["project"], r["words"], r["place"], r["ts"], r["missing"]) for r in v] == \
        [("id0", "notes.md", str(f), "alpha", "show me the plan", "chatw-1", 1000, False)]
    assert v[0]["etag"] == scratchpad.etag_of(b"hello\n")
    # the same file again: the same pad, the latest opener on record (slice 2 hands edits to that session), its place kept
    b = p.open(str(f), "beta", "", "chat")
    assert (b["ok"], b["id"], b["place"]) == (True, "id0", "chatw-1") and [r["project"] for r in p.view()] == ["beta"]
    # kept across a restart: a second store on the same file lists it; one that no longer exists on disk is still listed, marked
    q = scratchpad.Pads(str(tmp_path / "state" / "scratchpads.json"))
    assert [r["id"] for r in q.view()] == ["id0"]
    assert q.close("id0") and q.view() == [] and not q.close("id0")
    assert scratchpad.Pads(str(tmp_path / "state" / "scratchpads.json")).view() == []


def test_what_is_no_scratchpad_is_refused_with_a_reason_open_file_sh_can_say(tmp_path):
    p = scratchpad.Pads(str(tmp_path / "scratchpads.json"))
    big = tmp_path / "big.log"
    big.write_bytes(b"x" * (scratchpad.MAX_BYTES + 1))
    r = p.open(str(big), "alpha", "", "chat")
    assert r["ok"] is False and "MiB" in r["error"], r
    bad = tmp_path / "bad.md"
    bad.write_bytes(b"\xff\xfe\x00 not text")
    r = p.open(str(bad), "alpha", "", "chat")
    assert r["ok"] is False and "UTF-8" in r["error"], r
    assert p.open(str(tmp_path / "missing.md"), "alpha", "", "chat")["ok"] is False
    assert p.view() == []


# ---- the server's door -------------------------------------------------------------------------------------------------------
def _server(tmp_path):
    fleet = tmp_path / "fleet"
    if not fleet.exists():
        (fleet / "cross-project").mkdir(parents=True)
        (fleet / "setup" / "config").mkdir(parents=True)
        (fleet / "registry.md").write_text("## Projects\n\n| Project | Priority | Parent | Path |\n|---|---|---|---|\n")
        (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        model_url="http://127.0.0.1:9", brain="openai", fleet_session=str(tmp_path / "nope.sh"))
    httpd = server.make_server(cfg)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    return httpd, httpd.server_address[1], httpd.RequestHandlerClass.app


@pytest.fixture
def afos(tmp_path):
    httpd, port, app = _server(tmp_path)
    yield port, app
    httpd.shutdown()


def _req(port, path, data=None, headers=None, method=None):
    req = urllib.request.Request(f"http://127.0.0.1:{port}{path}", data=data, headers=headers or {}, method=method)
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        raw = e.read()
        return e.code, (json.loads(raw) if raw else {})


def _post(port, path, body):
    return _req(port, path, json.dumps(body).encode(), {"Content-Type": "application/json"})


def _text(port, pid, op, text="", **q):   # the page's save / overwrite / fork / merge / place / close: the text as the body
    qs = "&".join([f"op={op}"] + [f"{k}={urllib.parse.quote(str(v), safe='')}" for k, v in q.items()])
    return _req(port, f"/api/scratchpad/{pid}?{qs}", text.encode("utf-8"), {"Content-Type": "text/plain; charset=utf-8"}, "POST")


def _fs(port):   # a page is open: its fleet-state poll
    st, fs = _req(port, "/api/fleet-state")
    assert st == 200
    return fs


def _open(port, path, project="alpha", words="have a look"):
    st, r = _post(port, "/api/opens", {"op": "request", "path": path, "project": project, "words": words})
    assert (st, r["ok"], r["kind"]) == (200, True, "text"), r
    return r


def test_a_text_file_a_session_opens_is_a_scratchpad_the_page_takes_as_a_tab(afos, tmp_path):
    port, app = afos
    f = tmp_path / "notes.md"
    f.write_text("# Plan\n\nfirst\n", encoding="utf-8")
    assert _post(port, "/api/opens", {"op": "request", "path": str(f)}) == (200, {"ok": False, "error": opens.NO_PAGE})
    _fs(port)
    r = _open(port, str(f), "alpha", "show me the plan")
    pid = r["key"]
    assert (r["place"], r["name"], r["href"]) == ("chat", "notes.md", None), "nothing of it is served under /open/: the tab fetches it by id"
    assert r["id"] != pid, "the open's id and the pad's id are two things: the open is taken once, the pad stays"
    # pending for the page, kind text with the pad's key; taken once
    fs = _fs(port)
    assert [(o["kind"], o["key"], o["name"], o["place"], o["project"], o["words"]) for o in fs["opens"]] == \
        [("text", pid, "notes.md", "chat", "alpha", "show me the plan")]
    # the pad itself, in the fleet state (live: its etag) and in the state (the buttons after a reload)
    assert [(p["id"], p["name"], p["place"], p["project"], p["words"], p["missing"]) for p in fs["pads"]] == [(pid, "notes.md", "chat", "alpha", "show me the plan", False)]
    assert fs["pads"][0]["etag"] == scratchpad.etag_of(b"# Plan\n\nfirst\n") and fs["pads"][0]["path"] == str(f)
    st, s = _req(port, "/api/state")
    assert st == 200 and [(p["id"], p["name"], p["place"]) for p in s["pads"]] == [(pid, "notes.md", "chat")] and "etag" not in s["pads"][0]
    st, t = _post(port, "/api/opens", {"op": "take", "id": r["id"]})
    assert (st, t["ok"], t["open"]["kind"], t["open"]["key"]) == (200, True, "text", pid)
    assert _fs(port)["opens"] == [] and _req(port, f"/open/{r['id']}/notes.md")[0] == 404
    # the tab's text, by id
    st, g = _req(port, f"/api/scratchpad/{pid}")
    assert (st, g["ok"], g["text"], g["etag"], g["pad"]["name"], g["pad"]["project"]) == (200, True, "# Plan\n\nfirst\n", fs["pads"][0]["etag"], "notes.md", "alpha")
    # the same file from another session: the same pad, shown again — its opener is the latest
    r2 = _open(port, str(f), "beta", "")
    assert r2["key"] == pid and len(_fs(port)["pads"]) == 1 and _fs(port)["pads"][0]["project"] == "beta"


def test_the_tabs_edits_are_written_to_the_file_and_an_outside_save_comes_back_to_the_tab(afos, tmp_path):
    port, app = afos
    f = tmp_path / "notes.md"
    f.write_text("one\n", encoding="utf-8")
    _fs(port)
    pid = _open(port, str(f))["key"]
    base = _fs(port)["pads"][0]["etag"]
    st, r = _text(port, pid, "save", "one\ntwo\n", base=base)
    assert (st, r["ok"], r["etag"]) == (200, True, scratchpad.etag_of(b"one\ntwo\n")), r
    assert f.read_text(encoding="utf-8") == "one\ntwo\n", "the file is the persistence layer"
    assert _fs(port)["pads"][0]["etag"] == r["etag"]
    # the same text again is no change
    assert _text(port, pid, "save", "one\ntwo\n", base=r["etag"])[1]["etag"] == r["etag"]
    # Notepad saves meanwhile: the tab (no unsaved edits) sees the new etag on its poll and fetches the new text
    f.write_text("one\ntwo\nthree (from outside)\n", encoding="utf-8")
    fs = _fs(port)
    assert fs["pads"][0]["etag"] == scratchpad.etag_of(b"one\ntwo\nthree (from outside)\n") != r["etag"]
    assert _req(port, f"/api/scratchpad/{pid}")[1]["text"] == "one\ntwo\nthree (from outside)\n"


def test_both_sides_changed_is_a_conflict_nothing_is_written_until_he_says_overwrite_or_fork(afos, tmp_path):
    port, app = afos
    f = tmp_path / "notes.md"
    f.write_text("one\n", encoding="utf-8")
    _fs(port)
    pid = _open(port, str(f), "alpha", "the plan")["key"]
    base = _fs(port)["pads"][0]["etag"]
    f.write_text("one\nNOTEPAD\n", encoding="utf-8")   # outside
    st, r = _text(port, pid, "save", "one\nTAB\n", base=base)   # the tab's edit over a stale base
    assert (st, r["ok"], r["conflict"], r["theirs"]) == (200, False, True, "one\nNOTEPAD\n"), r
    assert r["etag"] == scratchpad.etag_of(b"one\nNOTEPAD\n") and f.read_text(encoding="utf-8") == "one\nNOTEPAD\n", "nothing written"
    # merge: slice 2's (the opening session's LLM) — said so, nothing written
    st, m = _text(port, pid, "merge")
    assert (st, m["ok"]) == (200, False) and "session" in m["error"] and f.read_text(encoding="utf-8") == "one\nNOTEPAD\n"
    # fork: the tab's text next to the file as notes.fork-1.md, itself a scratchpad in the same place for the same session; the
    # file keeps the outside version
    st, k = _text(port, pid, "fork", "one\nTAB\n")
    fork = tmp_path / "notes.fork-1.md"
    assert (st, k["ok"], k["name"], k["path"]) == (200, True, "notes.fork-1.md", str(fork)), k
    assert fork.read_text(encoding="utf-8") == "one\nTAB\n" and f.read_text(encoding="utf-8") == "one\nNOTEPAD\n"
    pads = {p["id"]: p for p in _fs(port)["pads"]}
    assert set(pads) == {pid, k["pad"]["id"]} and k["pad"]["id"] != pid
    assert (pads[k["pad"]["id"]]["name"], pads[k["pad"]["id"]]["place"], pads[k["pad"]["id"]]["project"], pads[k["pad"]["id"]]["words"]) == ("notes.fork-1.md", "chat", "alpha", "the plan")
    assert _text(port, pid, "fork", "again\n")[1]["name"] == "notes.fork-2.md"
    # overwrite: the tab's text wins, whatever is on disk
    st, o = _text(port, pid, "overwrite", "one\nTAB wins\n")
    assert (st, o["ok"], o["etag"]) == (200, True, scratchpad.etag_of(b"one\nTAB wins\n")) and f.read_text(encoding="utf-8") == "one\nTAB wins\n"


def test_a_windows_file_stays_a_windows_file_and_a_file_gone_from_disk_is_written_again_on_save(afos, tmp_path):
    port, app = afos
    f = tmp_path / "win.txt"
    f.write_bytes(b"a\r\nb\r\n")
    _fs(port)
    pid = _open(port, str(f))["key"]
    base = _fs(port)["pads"][0]["etag"]
    assert _req(port, f"/api/scratchpad/{pid}")[1]["text"] == "a\r\nb\r\n", "the text as it is; the page's textarea normalises"
    st, r = _text(port, pid, "save", "a\nb\nc\n", base=base)
    assert (st, r["ok"]) == (200, True) and f.read_bytes() == b"a\r\nb\r\nc\r\n"
    f.unlink()   # an editor's save-by-replace, a deleted file: the record stays, marked; the tab keeps its text
    fs = _fs(port)
    assert (fs["pads"][0]["missing"], fs["pads"][0]["etag"]) == (True, r["etag"]), "the last known version, so no reload empties the tab"
    st, g = _req(port, f"/api/scratchpad/{pid}")
    assert (st, g["ok"], g["text"], g["missing"]) == (200, True, "", True)
    st, s = _text(port, pid, "save", "a\nb\nc\nd\n", base=r["etag"])
    assert (st, s["ok"]) == (200, True) and f.read_bytes() == b"a\r\nb\r\nc\r\nd\r\n" and _fs(port)["pads"][0]["missing"] is False


def test_scratchpads_survive_a_restart_of_afos_and_a_closed_tab_forgets_its_record(afos, tmp_path):
    port, app = afos
    f = tmp_path / "notes.md"
    f.write_text("x\n", encoding="utf-8")
    _fs(port)
    pid = _open(port, str(f))["key"]
    httpd2, port2, app2 = _server(tmp_path)   # the same state dir: AFOS restarted
    try:
        assert [p["id"] for p in app2.pads.view()] == [pid] and app2.pads.view()[0]["path"] == str(f)
        _fs(port2)
        st, g = _req(port2, f"/api/scratchpad/{pid}")
        assert (st, g["text"]) == (200, "x\n")
        st, c = _text(port2, pid, "close")
        assert (st, c["ok"]) == (200, True)
        assert _fs(port2)["pads"] == [] and _req(port2, f"/api/scratchpad/{pid}")[0] == 404
        assert _text(port2, pid, "save", "y\n", base="whatever")[0] == 404 and f.read_text(encoding="utf-8") == "x\n"
    finally:
        httpd2.shutdown()
    assert scratchpad.Pads(os.path.join(app.cfg.state_dir, "scratchpads.json")).view() == [], "the file on disk says so too"


def test_only_what_a_session_opened_is_served_or_written_never_a_path_from_the_page(afos, tmp_path):
    port, app = afos
    f = tmp_path / "notes.md"
    f.write_text("x\n", encoding="utf-8")
    other_file = tmp_path / "secret.txt"
    other_file.write_text("s\n", encoding="utf-8")
    _fs(port)
    pid = _open(port, str(f))["key"]
    for bad in ("nope", "../secret.txt", "..%2Fsecret.txt", str(other_file).replace("/", "%2F"), "x" * 41, ""):
        assert _req(port, f"/api/scratchpad/{bad}")[0] == 404, bad
        assert _text(port, bad, "save", "pwned\n", base="x")[0] in (400, 404), bad
    assert other_file.read_text(encoding="utf-8") == "s\n"
    # the body: text/plain only, an honest length, at most MAX_BYTES, utf-8; a foreign origin never writes
    st, _ = _req(port, f"/api/scratchpad/{pid}?op=save&base=x", b"{}", {"Content-Type": "application/json"}, "POST")
    assert st == 415
    st, _ = _req(port, f"/api/scratchpad/{pid}?op=save&base=x", b"\xff\xfe", {"Content-Type": "text/plain"}, "POST")
    assert st == 400
    try:   # refused before a byte of it is read: a 413, or the connection closed under the client still sending
        st, _ = _req(port, f"/api/scratchpad/{pid}?op=save&base=x", b"x" * (scratchpad.MAX_BYTES + 1), {"Content-Type": "text/plain"}, "POST")
    except urllib.error.URLError:
        st = 413
    assert st == 413
    st, _ = _req(port, f"/api/scratchpad/{pid}?op=save&base=x", b"y\n", {"Content-Type": "text/plain", "Origin": "https://evil.example"}, "POST")
    assert st == 403
    assert _text(port, pid, "dance")[0] == 400
    assert f.read_text(encoding="utf-8") == "x\n"


def test_a_scratchpad_lands_in_the_chat_widget_showing_its_session_and_the_page_may_move_it(afos, tmp_path):
    port, app = afos
    f = tmp_path / "notes.md"
    f.write_text("x\n", encoding="utf-8")
    _fs(port)
    app.desks.set_tabs(app.desks.active(), ["beta"], "beta")
    with app.lock:
        save_json(app._dp("learned.json"), dict(app.learned(), __chatw__={"chatw-1": {"tabs": ["alpha"], "active": "alpha"}}))
    r = _open(port, str(f), "alpha")
    assert r["place"] == "chatw-1" and _fs(port)["pads"][0]["place"] == "chatw-1"
    # the widget closed before the page took it: the page shows it in the chat and says so; an unknown widget is the chat too
    st, m = _text(port, r["key"], "place", place="chat")
    assert (st, m["ok"], m["place"]) == (200, True, "chat") and _fs(port)["pads"][0]["place"] == "chat"
    assert _text(port, r["key"], "place", place="chatw-1")[1]["place"] == "chatw-1"
    assert _text(port, r["key"], "place", place="chatw-7")[1]["place"] == "chat"
    # a session open nowhere: the chat
    g = tmp_path / "other.txt"
    g.write_text("y\n", encoding="utf-8")
    assert _open(port, str(g), "gamma")["place"] == "chat"


def _versions(p, pid):
    return [(v["n"], v["kind"]) for v in p.versions(pid)[1]["versions"]]


def test_autosaves_are_minor_versions_his_saves_major_ones_kept_in_the_state_dir_never_beside_his_file(tmp_path):
    """Q-1214-SAVE, the user verbatim: "afos/agent-fleet creates and tracks autosaves as minor versions, user saves create major versions
    … minor since previous major, as well as major versions"."""
    f = tmp_path / "docs" / "notes.md"
    f.parent.mkdir()
    f.write_text("one\n", encoding="utf-8")
    p = scratchpad.Pads(str(tmp_path / "state" / "scratchpads.json"), clock=lambda: 1000.0, token=iter(f"id{i}" for i in range(9)).__next__)
    pid = p.open(str(f), "alpha", "", "chat")["id"]
    assert _versions(p, pid) == [(1, "opened")], "the text as opened is the baseline"
    base = p.view()[0]["etag"]
    st, r = p.save(pid, "one\ntwo\n", base)          # an autosave: a minor version
    assert (st, r["ok"], r["version"]) == (200, True, {"n": 2, "kind": "minor"}), r
    assert p.save(pid, "one\ntwo\n", r["etag"])[1]["version"] is None, "the same text again is no version"
    st, r = p.save(pid, "one\ntwo\nthree\n", r["etag"])
    assert r["version"] == {"n": 3, "kind": "minor"}
    assert _versions(p, pid) == [(1, "opened"), (2, "minor"), (3, "minor")]
    st, r = p.save(pid, "one\ntwo\nthree\n", r["etag"], major=True)   # his save (Ctrl+S): a major version; the minors before it go
    assert (st, r["ok"], r["version"]) == (200, True, {"n": 4, "kind": "major"}), r
    assert _versions(p, pid) == [(1, "opened"), (4, "major")]
    st, r = p.save(pid, "one\ntwo\nthree\nfour\n", r["etag"])
    assert _versions(p, pid) == [(1, "opened"), (4, "major"), (5, "minor")]
    v = p.versions(pid)[1]
    assert (v["ok"], v["keep"], v["open"]) == (True, False, True) and all(set(x) >= {"n", "kind", "ts", "etag", "size"} for x in v["versions"])
    assert p.version_text(pid, 4) == "one\ntwo\nthree\n" and p.version_text(pid, 2) is None and p.version_text(pid, 99) is None
    # the store lives under the state dir, never beside his file
    assert sorted(x.name for x in f.parent.iterdir()) == ["notes.md"]
    assert os.path.isdir(os.path.join(str(tmp_path / "state"), "scratchpads", pid))
    assert p.versions("nope")[0] == 404
    # an overwrite after a conflict is his decision: a major
    assert p.overwrite(pid, "mine\n")[1]["version"] == {"n": 6, "kind": "major"} and _versions(p, pid) == [(1, "opened"), (4, "major"), (6, "major")]


def test_a_temporary_scratchpad_loses_its_versions_when_closed_a_lasting_one_keeps_them_and_comes_back_as_itself(tmp_path):
    """Q-1214-SAVE: "either it was a temporary conversation on text with a session and gets thrashed even after use, or in rare
    cases when it actually becomes a lasting document … it even keeps its history persisted"."""
    tmp, last = tmp_path / "tmp.md", tmp_path / "system-prompt.md"
    tmp.write_text("t\n", encoding="utf-8")
    last.write_text("s\n", encoding="utf-8")
    state = str(tmp_path / "state" / "scratchpads.json")
    p = scratchpad.Pads(state, token=iter(f"id{i}" for i in range(9)).__next__)
    a = p.open(str(tmp), "alpha", "", "chat")["id"]
    b = p.open(str(last), "alpha", "the prompt we edit together", "chat", keep=True)["id"]
    assert [(r["id"], r["keep"]) for r in p.view()] == [(a, False), (b, True)]
    p.save(b, "s\nmore\n", p.view()[1]["etag"], major=True)
    assert p.close(a) and p.close(b)
    assert p.view() == [], "neither is open"
    assert not os.path.exists(os.path.join(str(tmp_path / "state"), "scratchpads", a)), "temporary: thrashed"
    assert p.versions(a)[0] == 404
    st, v = p.versions(b)
    assert (st, v["ok"], v["open"], v["keep"], [(x["n"], x["kind"]) for x in v["versions"]]) == (200, True, False, True, [(1, "opened"), (2, "major")])
    assert p.get(b)[0] == 404, "closed: not served until it is opened again"
    # opened again (another session, even without keep): the same pad, lasting still, its history with it; across a restart too
    q = scratchpad.Pads(state, token=iter(f"idx{i}" for i in range(9)).__next__)
    r = q.open(str(last), "beta", "", "chatw-1")
    assert (r["id"], r["place"]) == (b, "chat"), "the same id, in its own place"
    assert [(x["id"], x["keep"], x["project"]) for x in q.view()] == [(b, True, "beta")]
    assert [(x["n"], x["kind"]) for x in q.versions(b)[1]["versions"]] == [(1, "opened"), (2, "major"), (3, "opened")]
    # a temporary pad opened again is a new pad with a fresh history
    r = q.open(str(tmp), "alpha", "", "chat")
    assert r["id"] != a and [(x["n"], x["kind"]) for x in q.versions(r["id"])[1]["versions"]] == [(1, "opened")]
    # once lasting, lasting: a later open without keep never makes it temporary
    assert q.open(str(last), "gamma", "", "chat")["ok"] and q.view()[0]["keep"] is True if q.view()[0]["id"] == b else True


def test_the_page_saves_a_major_version_with_ctrl_s_and_reads_the_history_the_opener_may_mark_a_pad_lasting(afos, tmp_path):
    port, app = afos
    f = tmp_path / "notes.md"
    f.write_text("one\n", encoding="utf-8")
    _fs(port)
    st, r = _post(port, "/api/opens", {"op": "request", "path": str(f), "project": "alpha", "keep": True})
    assert (st, r["ok"], r["kind"]) == (200, True, "text"), r
    pid = r["key"]
    base = _fs(port)["pads"][0]["etag"]
    assert _fs(port)["pads"][0]["keep"] is True
    st, m = _text(port, pid, "save", "one\ntwo\n", base=base)
    assert (st, m["ok"], m["version"]) == (200, True, {"n": 2, "kind": "minor"}), m
    st, m = _text(port, pid, "major", "one\ntwo\nthree\n", base=m["etag"])
    assert (st, m["ok"], m["version"]) == (200, True, {"n": 3, "kind": "major"}) and f.read_text(encoding="utf-8") == "one\ntwo\nthree\n", m
    # a major over an outside change is a conflict like any save: nothing written, no version
    f.write_text("outside\n", encoding="utf-8")
    st, c = _text(port, pid, "major", "mine\n", base=m["etag"])
    assert (st, c["ok"], c["conflict"]) == (200, False, True) and f.read_text(encoding="utf-8") == "outside\n"
    st, v = _req(port, f"/api/scratchpad/{pid}/versions")
    assert (st, v["ok"], v["keep"], [(x["n"], x["kind"]) for x in v["versions"]]) == (200, True, True, [(1, "opened"), (3, "major")]), v
    assert _req(port, "/api/scratchpad/nope/versions")[0] == 404 and _req(port, f"/api/scratchpad/{pid}/other")[0] == 404
    # closed: the lasting pad's history is still readable, the pad itself is not open
    assert _text(port, pid, "close")[1]["ok"] is True and _fs(port)["pads"] == []
    assert _req(port, f"/api/scratchpad/{pid}/versions")[1]["open"] is False and _req(port, f"/api/scratchpad/{pid}")[0] == 404


def test_what_is_too_large_or_not_text_is_refused_so_open_file_sh_opens_notepad(afos, tmp_path):
    port, app = afos
    _fs(port)
    big = tmp_path / "big.log"
    big.write_bytes(b"x" * (scratchpad.MAX_BYTES + 1))
    st, r = _post(port, "/api/opens", {"op": "request", "path": str(big)})
    assert (st, r["ok"]) == (200, False) and "MiB" in r["error"], r
    bad = tmp_path / "bad.csv"
    bad.write_bytes(b"\xff\xfe\x00")
    st, r = _post(port, "/api/opens", {"op": "request", "path": str(bad)})
    assert (st, r["ok"]) == (200, False) and "UTF-8" in r["error"], r
    assert _fs(port)["pads"] == [] and _fs(port)["opens"] == []
