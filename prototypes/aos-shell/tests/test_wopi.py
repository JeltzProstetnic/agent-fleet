"""The WOPI host half of CFG-1507 (the user 2026-12-13: "lets use collabora instead (Collabora Online (CODE) is the flagship open-source
web version of LibreOffice, distributed as a ready-to-run Docker container.)"; 2026-12-24: "i'd anyways prefer an embedded libreoffice
then at least for that we dont have windows tricks downsides anymore"). aos/wopi.py answers Collabora Online's three WOPI calls for a
document AFOS opened — CheckFileInfo, GetFile, PutFile — by an opaque id and a per-open token, never a path from the page; a PutFile
whose X-COOL-WOPI-Timestamp is not the file's is refused as a conflict (409, COOLStatusCode 1010) and nothing is overwritten; every
overwrite keeps the previous bytes as a version. The editor's address comes from the discovery XML (fixtures/wopi-discovery.xml).
Pure: no container, no server route — the module is not wired into server.py (design: docs/design/cfg1507-collabora-in-afos.md).
No file of the user's is touched: every document here is a temp file."""
import json
import os
import re

import pytest

from aos import wopi

HERE = os.path.dirname(os.path.abspath(__file__))
DISCOVERY = open(os.path.join(HERE, "fixtures", "wopi-discovery.xml"), encoding="utf-8").read()
WOPISRC = "http://127.0.0.1:8431/wopi/files/abc"
ORIGIN = "http://127.0.0.1:8431"
STAMP = re.compile(r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{7}Z$")   # Collabora's ISO 8601 round-trip example: 2009-06-15T13:45:30.0000000Z


@pytest.fixture
def docx(tmp_path):
    (tmp_path / "docs").mkdir()   # his folder: the versions live elsewhere (the host's own directory), never beside his file
    p = tmp_path / "docs" / "Angebot Müller.docx"
    p.write_bytes(b"PK\x03\x04 first bytes")
    return str(p)


@pytest.fixture
def host(tmp_path):
    clock = {"now": 1_700_000_000.0}
    h = wopi.Host(str(tmp_path / "versions"), clock=lambda: clock["now"], origin=ORIGIN, user=("mg", "Owner"))
    h.clock_box = clock   # the tests move the clock
    return h


def q(tok):
    return {"access_token": tok}


# ---- the discovery XML → the editor's address --------------------------------------------------------------------------------
def test_discovery_names_the_editor_for_an_extension_by_ext_then_by_mime():
    d = wopi.parse_discovery(DISCOVERY)
    assert wopi.action_url(d, "Angebot.docx") == "http://127.0.0.1:9980/browser/abc1234/cool.html?"
    assert wopi.action_url(d, "ZAHLEN.XLSX") == "http://127.0.0.1:9980/browser/abc1234/cool.html?"   # case-insensitive extension
    assert wopi.action_url(d, "deck.pptx") and wopi.action_url(d, "plan.odg")
    assert wopi.action_url(d, "paper.pdf", want="view") == "http://127.0.0.1:9980/browser/abc1234/cool.html?"   # a MIME-named app
    assert wopi.action_url(d, "paper.pdf") is None    # no edit action for it
    assert wopi.action_url(d, "tool.exe") is None and wopi.action_url(d, "") is None and wopi.action_url(d, None) is None


def test_discovery_that_is_not_xml_is_empty_not_an_error():
    assert wopi.parse_discovery("<not xml") == {"ext": {}, "mime": {}}
    assert wopi.parse_discovery("") == {"ext": {}, "mime": {}}
    assert wopi.action_url(wopi.parse_discovery(""), "a.docx") is None


def test_editor_url_appends_the_wopisrc_and_drops_office_online_style_placeholders():
    assert wopi.editor_url("http://127.0.0.1:9980/browser/abc1234/cool.html?", WOPISRC) == \
        "http://127.0.0.1:9980/browser/abc1234/cool.html?WOPISrc=http%3A%2F%2F127.0.0.1%3A8431%2Fwopi%2Ffiles%2Fabc"
    assert wopi.editor_url("https://x/cool.html?<ui=UI_LLCC&><rs=DC_LLCC&>", WOPISRC).endswith("cool.html?WOPISrc=http%3A%2F%2F127.0.0.1%3A8431%2Fwopi%2Ffiles%2Fabc")
    assert wopi.editor_url("https://x/cool.html?lang=de", WOPISRC) == "https://x/cool.html?lang=de&WOPISrc=http%3A%2F%2F127.0.0.1%3A8431%2Fwopi%2Ffiles%2Fabc"


# ---- opening: an opaque id and a token bound to that file ---------------------------------------------------------------------
def test_open_issues_an_opaque_id_and_a_token_bound_to_that_file(host, docx):
    rec, why = host.open(docx, place="cw-1", project="cfg-agent-fleet")
    assert why is None and re.match(r"^[0-9A-Za-z_-]{1,40}$", rec["id"]) and rec["name"] == "Angebot Müller.docx"
    assert rec["place"] == "cw-1" and rec["project"] == "cfg-agent-fleet" and rec["write"] is True
    assert rec["token"] and rec["ttl"] == int((host.clock_box["now"] + wopi.TOKEN_TTL_S) * 1000)   # access_token_ttl: ms since the epoch
    assert "path" not in rec and docx not in json.dumps(rec)
    assert host.check(rec["id"], rec["token"])["path"] == docx
    assert host.check("other", rec["token"]) is None and host.check(rec["id"], "nope") is None and host.check(rec["id"], None) is None
    assert rec["wopisrc"] == f"{ORIGIN}/wopi/files/{rec['id']}"


def test_a_token_expires_with_its_ttl(host, docx):
    rec, _ = host.open(docx)
    host.clock_box["now"] += wopi.TOKEN_TTL_S - 1
    assert host.check(rec["id"], rec["token"])
    host.clock_box["now"] += 2
    assert host.check(rec["id"], rec["token"]) is None


def test_open_refuses_what_is_not_an_office_file_on_disk(host, tmp_path):
    assert host.open(str(tmp_path / "missing.docx")) == (None, wopi.NO_FILE)
    p = tmp_path / "notes.md"
    p.write_text("x")
    assert host.open(str(p)) == (None, wopi.NOT_OFFICE)
    assert host.open("relative.docx") == (None, wopi.NO_FILE)
    big = tmp_path / "big.docx"
    big.write_bytes(b"x")
    os.truncate(big, wopi.MAX_BYTES + 1)
    assert host.open(str(big)) == (None, wopi.TOO_LARGE)


def test_the_same_file_opened_twice_is_one_record_with_a_fresh_token(host, docx):
    a, _ = host.open(docx)
    b, _ = host.open(docx)
    assert a["id"] == b["id"] and a["token"] != b["token"]
    assert host.check(a["id"], a["token"]) and host.check(a["id"], b["token"])   # both tokens live: two tabs
    assert [v["id"] for v in host.view()] == [a["id"]]
    assert all("path" not in v and "token" not in v for v in host.view())


# ---- the three WOPI calls through route() --------------------------------------------------------------------------------------
def test_check_file_info_carries_collaboras_required_fields_and_our_policy(host, docx):
    rec, _ = host.open(docx)
    st, body, ctype = host.route("GET", f"/wopi/files/{rec['id']}", q(rec["token"]), {})
    assert st == 200 and ctype == "application/json"
    assert body["BaseFileName"] == "Angebot Müller.docx" and body["Size"] == len(b"PK\x03\x04 first bytes")
    assert body["OwnerId"] == "mg" and body["UserId"] == "mg" and body["UserFriendlyName"] == "Owner"
    assert body["UserCanWrite"] is True and body["UserCanNotWriteRelative"] is True   # no Save As into a path the page names
    assert body["PostMessageOrigin"] == ORIGIN and body["SupportsLocks"] is False
    assert body["DisableAISettings"] is True   # CODE 26.04's AI assistant: off for every document (nothing leaves his machines)
    assert STAMP.match(body["LastModifiedTime"])


def test_get_file_returns_the_bytes_and_a_bad_token_or_id_nothing(host, docx):
    rec, _ = host.open(docx)
    st, body, ctype = host.route("GET", f"/wopi/files/{rec['id']}/contents", q(rec["token"]), {})
    assert (st, body, ctype) == (200, b"PK\x03\x04 first bytes", "application/octet-stream")
    assert host.route("GET", f"/wopi/files/{rec['id']}/contents", q("wrong"), {})[0] == 401
    assert host.route("GET", "/wopi/files/nothere/contents", q(rec["token"]), {})[0] == 401   # the token is not that file's: no 404 oracle
    assert host.route("GET", f"/wopi/files/{rec['id']}/contents", {}, {})[0] == 401
    assert host.route("GET", "/wopi/other", q(rec["token"]), {})[0] == 404
    assert host.route("DELETE", f"/wopi/files/{rec['id']}", q(rec["token"]), {})[0] == 405


def test_route_takes_the_token_from_the_query_or_the_bearer_header(host, docx):
    rec, _ = host.open(docx)
    assert host.route("GET", f"/wopi/files/{rec['id']}", {}, {"Authorization": f"Bearer {rec['token']}"})[0] == 200
    assert host.route("GET", f"/wopi/files/{rec['id']}", {}, {"authorization": f"Bearer {rec['token']}"})[0] == 200   # header names are case-insensitive


def test_put_file_overwrites_and_keeps_the_previous_bytes_as_a_version(host, docx):
    rec, _ = host.open(docx)
    info = host.route("GET", f"/wopi/files/{rec['id']}", q(rec["token"]), {})[1]
    host.clock_box["now"] += 5
    st, body, _ = host.route("POST", f"/wopi/files/{rec['id']}/contents", q(rec["token"]),
                             {"X-COOL-WOPI-Timestamp": info["LastModifiedTime"], "X-COOL-WOPI-IsModifiedByUser": "true"}, b"PK\x03\x04 second")
    assert st == 200 and STAMP.match(body["LastModifiedTime"]) and body["LastModifiedTime"] != info["LastModifiedTime"]
    assert open(docx, "rb").read() == b"PK\x03\x04 second"
    assert os.path.basename(docx) == "Angebot Müller.docx" and os.path.isfile(docx)   # the same name, no temp file left beside it
    assert sorted(os.listdir(os.path.dirname(docx))) == ["Angebot Müller.docx"]
    vdir = os.path.join(host.versions, rec["id"])
    versions = sorted(os.listdir(vdir))
    assert len(versions) == 1 and open(os.path.join(vdir, versions[0]), "rb").read() == b"PK\x03\x04 first bytes"
    assert host.route("GET", f"/wopi/files/{rec['id']}", q(rec["token"]), {})[1]["LastModifiedTime"] == body["LastModifiedTime"]


def test_put_file_with_a_stale_timestamp_is_a_conflict_not_a_save(host, docx):
    rec, _ = host.open(docx)
    old = host.route("GET", f"/wopi/files/{rec['id']}", q(rec["token"]), {})[1]["LastModifiedTime"]
    with open(docx, "wb") as fh:   # changed outside — his LibreOffice, a session, a sync
        fh.write(b"PK\x03\x04 outside")
    os.utime(docx, ns=(os.stat(docx).st_mtime_ns + 3_000_000_000, os.stat(docx).st_mtime_ns + 3_000_000_000))
    st, body, _ = host.route("POST", f"/wopi/files/{rec['id']}/contents", q(rec["token"]), {"X-COOL-WOPI-Timestamp": old}, b"PK\x03\x04 mine")
    assert st == 409 and body["COOLStatusCode"] == 1010 and STAMP.match(body["LastModifiedTime"])
    assert open(docx, "rb").read() == b"PK\x03\x04 outside" and not os.path.isdir(os.path.join(host.versions, rec["id"]))
    # he chose to overwrite: COOL retries without the header
    st, body, _ = host.route("POST", f"/wopi/files/{rec['id']}/contents", q(rec["token"]), {}, b"PK\x03\x04 mine")
    assert st == 200 and open(docx, "rb").read() == b"PK\x03\x04 mine"
    assert len(os.listdir(os.path.join(host.versions, rec["id"]))) == 1   # the outside bytes were kept before the overwrite


def test_put_file_on_a_read_only_open_is_refused_and_too_large_too(host, docx):
    rec, _ = host.open(docx, write=False)
    assert host.route("GET", f"/wopi/files/{rec['id']}", q(rec["token"]), {})[1]["UserCanWrite"] is False
    st, body, _ = host.route("POST", f"/wopi/files/{rec['id']}/contents", q(rec["token"]), {}, b"PK\x03\x04 x")
    assert st == 403 and open(docx, "rb").read() == b"PK\x03\x04 first bytes"
    rw, _ = host.open(docx, write=True)
    st, body, _ = host.route("POST", f"/wopi/files/{rw['id']}/contents", q(rw["token"]), {}, b"x" * (wopi.MAX_BYTES + 1))
    assert st == 413 and open(docx, "rb").read() == b"PK\x03\x04 first bytes"
    assert host.route("POST", f"/wopi/files/{rw['id']}/contents", q(rw["token"]), {}, b"")[0] == 400   # an empty document is never a save


def test_versions_are_bounded_newest_kept(host, docx):
    rec, _ = host.open(docx)
    for i in range(wopi.KEEP_VERSIONS + 5):
        host.clock_box["now"] += 1
        assert host.route("POST", f"/wopi/files/{rec['id']}/contents", q(rec["token"]), {}, b"v%d" % i)[0] == 200
    vdir = os.path.join(host.versions, rec["id"])
    names = sorted(os.listdir(vdir))
    assert len(names) == wopi.KEEP_VERSIONS
    assert open(os.path.join(vdir, names[-1]), "rb").read() == b"v%d" % (wopi.KEEP_VERSIONS + 3)   # the bytes before the last put
    assert open(docx, "rb").read() == b"v%d" % (wopi.KEEP_VERSIONS + 4)


def test_close_forgets_the_record_and_its_tokens(host, docx):
    rec, _ = host.open(docx)
    assert host.close(rec["id"]) is True and host.close(rec["id"]) is False
    assert host.check(rec["id"], rec["token"]) is None and host.view() == []
    assert host.route("GET", f"/wopi/files/{rec['id']}", q(rec["token"]), {})[0] == 401


def test_stamp_is_collaboras_round_trip_format_at_100ns():
    assert wopi.stamp(1_245_073_530_000_000_000) == "2009-06-15T13:45:30.0000000Z"   # the SDK's own example value
    assert wopi.stamp(1_245_073_530_123_456_789) == "2009-06-15T13:45:30.1234567Z"


# ---- C1 (CFG-1507): wired into the server — the origin known late, the page's origin, a sink for PC documents ----------------------
def test_the_origins_are_asked_when_needed_and_the_post_message_origin_is_the_configured_one_never_an_opener_s(tmp_path, docx):
    """server.py builds the host before the ports are bound (0 in tests): both origins are asked when needed. The WOPISrc is the WOPI
    listener's loopback origin as CODE reaches it (review HIGH-1: its own port); PostMessageOrigin is the AFOS page's origin as
    CONFIGURED (review LOW-8) — an opener names nothing."""
    port, page = [0], ["http://127.0.0.1:8431"]
    h = wopi.Host(str(tmp_path / "v"), origin=lambda: f"http://127.0.0.1:{port[0]}", post_origin=lambda: page[0], user=("mg", "Owner"))
    port[0] = 8434
    rec, _ = h.open(docx)
    assert rec["wopisrc"] == f"http://127.0.0.1:8434/wopi/files/{rec['id']}" and h.origin == "http://127.0.0.1:8434"
    assert h.route("GET", f"/wopi/files/{rec['id']}", q(rec["token"]), {})[1]["PostMessageOrigin"] == "http://127.0.0.1:8431"
    page[0] = "http://127.0.0.1:8433/"   # the PC's forward on another port, configured: read when asked, the slash dropped
    assert h.route("GET", f"/wopi/files/{rec['id']}", q(rec["token"]), {})[1]["PostMessageOrigin"] == "http://127.0.0.1:8433"
    plain = wopi.Host(str(tmp_path / "v2"), origin="http://127.0.0.1:8434")
    rec2, _ = plain.open(docx)
    assert plain.route("GET", f"/wopi/files/{rec2['id']}", q(rec2["token"]), {})[1]["PostMessageOrigin"] == "http://127.0.0.1:8434", "unconfigured: the host's own origin"
    with pytest.raises(TypeError):   # no opener can name the origin the editor may post to
        h.open(docx, page_origin="https://evil.example")


def test_a_sink_sees_every_save_before_the_copy_is_written_and_may_refuse_it(host, docx):
    """A document that lives elsewhere (the PC, over the hop — aos/officepc.py) has a sink: it gets the bytes and whether CODE's
    stamp was checked (a retry after a conflict comes without one); None lets the save go on, an answer replaces it."""
    seen, answer = [], [None]

    def sink(body, checked):
        seen.append((body, checked))
        return answer[0]
    rec, _ = host.open(docx, sink=sink)
    info = host.route("GET", f"/wopi/files/{rec['id']}", q(rec["token"]), {})[1]
    answer[0] = (409, {"COOLStatusCode": 1010, "LastModifiedTime": info["LastModifiedTime"]}, "application/json")
    st, body, _ = host.route("POST", f"/wopi/files/{rec['id']}/contents", q(rec["token"]), {"X-COOL-WOPI-Timestamp": info["LastModifiedTime"]}, b"PK\x03\x04 new")
    assert st == 409 and body["COOLStatusCode"] == 1010
    assert open(docx, "rb").read() == b"PK\x03\x04 first bytes" and seen == [(b"PK\x03\x04 new", True)], "refused: the copy stays, no version kept"
    assert not os.path.isdir(os.path.join(host.versions, rec["id"]))
    answer[0] = None
    st, body, _ = host.route("POST", f"/wopi/files/{rec['id']}/contents", q(rec["token"]), {}, b"PK\x03\x04 new")   # his overwrite: no stamp
    assert st == 200 and open(docx, "rb").read() == b"PK\x03\x04 new" and seen[-1] == (b"PK\x03\x04 new", False)
    # the host's own checks come first: a stale stamp never reaches the sink, nor does a read-only open or an empty body
    n = len(seen)
    assert host.route("POST", f"/wopi/files/{rec['id']}/contents", q(rec["token"]), {"X-COOL-WOPI-Timestamp": "2000-01-01T00:00:00.0000000Z"}, b"x")[0] == 409
    assert host.route("POST", f"/wopi/files/{rec['id']}/contents", q(rec["token"]), {}, b"")[0] == 400
    assert len(seen) == n


def test_mark_adds_flags_to_the_view_and_the_view_still_names_no_path(host, docx):
    rec, _ = host.open(docx)
    assert host.view()[0] == {"id": rec["id"], "name": "Angebot Müller.docx", "place": "chat", "project": None, "write": True, "remote": False, "pending": False}
    assert host.mark(rec["id"], remote=True, pending=True) is True and host.mark("nope", pending=True) is False
    v = host.view()[0]
    assert v["remote"] is True and v["pending"] is True and "path" not in v and "sink" not in v and docx not in json.dumps(v)
    assert host.mark(rec["id"], pending=False) and host.view()[0]["pending"] is False


# ---- CFG-1507 C3: the page's tab after a reload, its place, a document already open -----------------------------------------------
def test_renew_gives_an_open_record_one_more_token_for_a_page_that_reloaded(host, docx):
    rec, _ = host.open(docx, place="chatw-1", project="alpha")
    again = host.renew(rec["id"])
    assert again["id"] == rec["id"] and again["token"] and again["token"] != rec["token"] and again["ttl"] > 0
    assert again["wopisrc"] == rec["wopisrc"] and again["place"] == "chatw-1" and again["project"] == "alpha" and "path" not in again
    for tok in (rec["token"], again["token"]):   # both tokens open the file
        assert host.route("GET", f"/wopi/files/{rec['id']}", q(tok), {})[0] == 200
    assert host.renew("nope") is None and host.renew(None) is None
    host.close(rec["id"])
    assert host.renew(rec["id"]) is None, "a closed record is gone"


def test_set_place_moves_the_record_s_tab_and_id_of_finds_an_open_path(host, docx):
    rec, _ = host.open(docx)
    assert host.id_of(docx) == rec["id"] and host.id_of("/nowhere/x.docx") is None and host.id_of(None) is None
    assert host.set_place(rec["id"], "chatw-2") is True and host.view()[0]["place"] == "chatw-2"
    assert host.set_place(rec["id"], "") is False and host.set_place("nope", "chat") is False and host.set_place(rec["id"], 3) is False
    assert host.view()[0]["place"] == "chatw-2"
