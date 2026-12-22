"""The user's corrections to his people (state/people.json): who is one person, who belongs to which group.

The DEV 2026-12-03: "<a nickname> and <a full name> are one person, merge", "<a first name> is <a full name>", "<someone>
is <a group>". Fixture names here are made up; the cases mirror his. The public groups are Researchers, Colleagues,
Personal and WhatsApp (an installation's overlay may name its own).
"""
import json
import threading
import time
import urllib.error
import urllib.request

import server
from aos import corrections, portraits

DAY = 86400
PNG_A = b"\x89PNG\r\n\x1a\n" + b"A" * 64
PNG_B = b"\x89PNG\r\n\x1a\n" + b"B" * 64


def _p(pid, name, group="WhatsApp", **kw):
    return dict({"id": pid, "name": name, "group": group, "role": "", "relationship": "", "non_trusted": False,
                 "channels": {}}, **kw)


IMP = {"Personal": 0.9, "Colleagues": 0.7, "Researchers": 0.2, "WhatsApp": 0.1}


def _imp(p):
    return IMP.get(p["group"], 0.5) + (0.5 if p.get("last_chat") else 0)


# ---- aos/corrections.py: the fold rules ----

def test_an_alias_folds_into_its_target_and_disappears():
    people = [_p("person:bea-gl-ck", "Bea Glück", "Personal", channels={"email": "bea@example.org"}),
              _p("person:gluebi", "Gluebi", channels={"whatsapp": "+4369900000001", "email": "other@example.org"},
                 last_chat=1_700_000_500, unread=2),
              _p("person:ann-ex", "Ann Ex")]
    out = corrections.apply(people, {"aliases": {"person:gluebi": "person:bea-gl-ck"}, "groups": {}}, _imp)
    assert [p["id"] for p in out] == ["person:bea-gl-ck", "person:ann-ex"]
    bea = out[0]
    assert bea["name"] == "Bea Glück" and bea["group"] == "Personal"
    assert bea["channels"] == {"email": "bea@example.org", "whatsapp": "+4369900000001"}   # her own address stays
    assert bea["last_chat"] == 1_700_000_500 and bea["unread"] == 2
    assert people[0]["channels"] == {"email": "bea@example.org"}   # the input is not changed


def test_the_later_chat_the_summed_unread_and_the_higher_importance_win():
    people = [_p("person:sam-example", "Sam Example", "Researchers", last_chat=1_700_000_900, unread=1),
              _p("person:sam", "Sam", last_chat=1_700_000_100, unread=4)]
    out = corrections.apply(people, {"aliases": {"person:sam": "person:sam-example"}}, _imp)
    assert [(p["id"], p["last_chat"], p["unread"]) for p in out] == [("person:sam-example", 1_700_000_900, 5)]
    # Researchers 0.2 vs WhatsApp 0.1: the target's own is higher here ...
    assert out[0]["importance"] == _imp(people[0])
    # ... and an alias that matters more lifts the target
    low = [_p("person:rita-roe", "Rita Roe", "Researchers"), _p("person:rita", "Rita", "Personal")]
    out = corrections.apply(low, {"aliases": {"person:rita": "person:rita-roe"}}, _imp)
    assert out[0]["importance"] == IMP["Personal"] and out[0]["group"] == "Researchers"


def test_chained_self_and_unknown_merges_are_not_applied():
    people = [_p("person:a", "A"), _p("person:b", "B"), _p("person:c", "C"), _p("person:d", "D")]
    corr = {"aliases": {"person:a": "person:b", "person:b": "person:c",   # a chain: a stays, b folds into c
                        "person:d": "person:d", "person:x": "person:c", "person:c": "person:nobody"}}
    ids = [p["id"] for p in corrections.apply(people, corr, _imp)]
    assert ids == ["person:a", "person:c", "person:d"]


def test_a_group_override_moves_the_person_and_the_importance_follows():
    people = [_p("person:sim-gred", "Sim Gred"), _p("person:ann-ex", "Ann Ex")]
    out = corrections.apply(people, {"groups": {"person:sim-gred": "colleagues"}}, _imp)
    by = {p["id"]: p for p in out}
    assert by["person:sim-gred"]["group"] == "Colleagues"
    assert by["person:sim-gred"]["importance"] == IMP["Colleagues"]
    assert by["person:ann-ex"]["group"] == "WhatsApp" and by["person:ann-ex"]["importance"] == IMP["WhatsApp"]


def test_group_names_resolve_to_the_known_groups():
    assert corrections.groups() == ("Researchers", "Colleagues", "Personal", "WhatsApp") == corrections.GROUPS
    assert corrections.group_name("Colleagues") == "Colleagues"
    assert corrections.group_name("  colleagues ") == "Colleagues"
    assert corrections.group_name("personal") == "Personal" and corrections.group_name("WHATSAPP") == "WhatsApp"
    assert corrections.group_name("Researchers") == "Researchers"
    for bad in ("", None, "Martians", "colleague", "work colleagues", 3):
        assert corrections.group_name(bad) is None


def test_a_missing_or_broken_file_is_no_corrections(tmp_path):
    empty = {"aliases": {}, "groups": {}, "emails": {}}
    assert corrections.load(str(tmp_path / "absent.json")) == empty
    for text in ("{not json", "[1, 2]", '{"aliases": [1, 2], "groups": "x"}', "null"):
        (tmp_path / "people.json").write_text(text)
        assert corrections.load(str(tmp_path / "people.json")) == empty
    (tmp_path / "people.json").write_text(json.dumps({"aliases": {"person:a": "person:b", "person:c": 5},
                                                      "groups": {"person:d": "Personal", "person:e": None}}))
    assert corrections.load(str(tmp_path / "people.json")) == {"aliases": {"person:a": "person:b"},
                                                                "groups": {"person:d": "Personal"},
                                                                "emails": {}}


def test_merge_checks():
    known = {"person:a", "person:b", "person:c"}
    assert corrections.merge_error({}, known, "person:a", "person:b") is None
    assert corrections.merge_error({}, known, "person:a", "person:a")                   # self
    assert corrections.merge_error({}, known, "person:a", "person:nobody")              # unknown
    assert corrections.merge_error({}, known, "person:nobody", "person:a")
    assert corrections.merge_error({}, known, None, "person:a")
    assert corrections.merge_error({"person:a": "person:b"}, known, "person:c", "person:a")   # into a folded one
    assert corrections.merge_error({"person:a": "person:b"}, known, "person:b", "person:c")   # someone folds into from
    assert corrections.merge_error({"person:a": "person:b"}, known, "person:a", "person:c") is None   # re-pointing


# ---- server.py: the corrections in the people widget, the endpoints ----

def _serve(tmp_path, wa_rows, contacts, people_json=None, photos=None):
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| demo | P1 | — | `~/demo` | x | w | code | active | n |\n")
    (fleet / "cross-project" / "contacts.md").write_text(contacts)
    state = tmp_path / "state"
    (state / "photos").mkdir(parents=True)
    (state / "whatsapp-contacts.json").write_text(json.dumps(wa_rows))
    if people_json is not None:
        (state / "people.json").write_text(people_json if isinstance(people_json, str) else json.dumps(people_json))
    for name, data in (photos or {}).items():
        (state / "photos" / name).write_bytes(data)
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(state), port=0,
                        model_url="http://127.0.0.1:9", brain="openai")
    httpd = server.make_server(cfg)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    return httpd, f"http://127.0.0.1:{httpd.server_address[1]}", state


CONTACTS = ("## Personal\n\n| # | Name | Relation | Relationship | Notes |\n|---|---|---|---|---|\n"
            "| P1 | Bea Glück | Friend | Active | |\n| P2 | Sam Example | Sister | Active | |\n\n"
            "## Researchers\n\n| # | Name | Affiliation | Relationship | Notes |\n|---|---|---|---|---|\n"
            "| R1 | Rita Roe | Uni X | Hold | |\n")


def _wa(now):
    return [{"name": "Gluebi", "phone": "+4369900000001", "last_chat": now - 3 * DAY, "unread": 1},
            {"name": "Sam", "phone": "+4369900000002"},
            {"name": "Rita", "phone": "+4369900000003", "last_chat": now - DAY},
            {"name": "Sim Gred", "phone": "+4369900000004"}]


def _get(url):
    with urllib.request.urlopen(url, timeout=20) as r:
        return r.read()


def _people(base):
    return {p["id"]: p for p in json.loads(_get(base + "/api/state"))["items"]["people"]}


def _post(url, obj):
    req = urllib.request.Request(url, data=json.dumps(obj).encode(), headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def test_state_applies_the_merges_and_groups_from_the_file(tmp_path):
    now = time.time()
    corr = {"aliases": {"person:gluebi": "person:bea-gl-ck", "person:sam": "person:sam-example",
                        "person:rita": "person:rita-roe"}, "groups": {"person:sim-gred": "Colleagues"}}
    httpd, base, _ = _serve(tmp_path, _wa(now), CONTACTS, corr, {"person_gluebi.png": PNG_A})
    try:
        ppl = _people(base)
        art = _get(base + "/api/art/person:bea-gl-ck.svg")
    finally:
        httpd.shutdown()
    assert not {"person:gluebi", "person:sam", "person:rita"} & set(ppl)
    bea, sam, rita, sim = (ppl[i] for i in ("person:bea-gl-ck", "person:sam-example", "person:rita-roe", "person:sim-gred"))
    assert bea["channels"] == {"whatsapp": "+4369900000001"} and bea["group"] == "Personal"
    assert bea["photo"] is True and art == PNG_A   # the alias's face, as she has none of her own
    assert sam["channels"] == {"whatsapp": "+4369900000002"} and sam["photo"] is False
    # Rita Roe (a researcher on hold) is the one the user chats with on WhatsApp: the higher importance wins
    assert abs(rita["importance"] - server.whatsapp_importance(now - DAY, now)) < 1e-3
    assert rita["importance"] >server.REL_IMPORTANCE["hold"] * server.GROUP_IMPORTANCE["Researchers"]
    assert sim["group"] == "Colleagues"
    assert sim["importance"] == round(server.person_importance({"group": "Colleagues", "relationship": ""}, now), 3)   # rounded for the page
    # the employee-directory match (portraits.directory_matches) now counts him as a work colleague
    users = [{"userId": "u1", "defaultFullName": "Sim Gred", "status": "t", "photo": True}]
    assert portraits.directory_matches(list(ppl.values()), users)["matched"] == {"person:sim-gred": "u1"}


def test_the_targets_own_photo_wins_and_stays_its_own(tmp_path):
    corr = {"aliases": {"person:gluebi": "person:bea-gl-ck"}}
    httpd, base, state = _serve(tmp_path, _wa(time.time()), CONTACTS, corr, {"person_gluebi.png": PNG_A})
    try:
        req = urllib.request.Request(base + "/api/photo/person:bea-gl-ck", data=PNG_B, headers={"Content-Type": "image/png"})
        with urllib.request.urlopen(req, timeout=20) as r:
            assert json.loads(r.read()) == {"ok": True}
        own = _get(base + "/api/art/person:bea-gl-ck.svg")
        assert _post(base + "/api/photo-remove", {"item": "person:bea-gl-ck"}) == (200, {"ok": True})
        back = _get(base + "/api/art/person:bea-gl-ck.svg")
    finally:
        httpd.shutdown()
    assert own == PNG_B and back == PNG_A   # uploading or removing hers never deletes the alias's picture
    assert (state / "photos" / "person_gluebi.png").read_bytes() == PNG_A


def test_without_corrections_everyone_is_there(tmp_path):
    for broken in (None, "{not json", '{"aliases": "x"}'):
        sub = tmp_path / str(abs(hash(str(broken))))
        sub.mkdir()
        httpd, base, _ = _serve(sub, _wa(time.time()), CONTACTS, broken)
        try:
            ppl = _people(base)
        finally:
            httpd.shutdown()
        assert {"person:gluebi", "person:bea-gl-ck", "person:sam", "person:sim-gred"} <= set(ppl)
        assert ppl["person:sim-gred"]["group"] == "WhatsApp"


def test_merge_endpoint_writes_the_file_and_the_widget_follows(tmp_path):
    httpd, base, state = _serve(tmp_path, _wa(time.time()), CONTACTS, {"groups": {"person:sam": "Personal"}})
    try:
        r = _post(base + "/api/people/merge", {"from": "person:gluebi", "into": "person:bea-gl-ck"})
        ppl = _people(base)
    finally:
        httpd.shutdown()
    assert r == (200, {"ok": True})
    saved = json.loads((state / "people.json").read_text())
    assert saved["aliases"] == {"person:gluebi": "person:bea-gl-ck"}
    assert saved["groups"] == {"person:sam": "Personal"}
    assert not list(state.glob("people.json.tmp"))
    assert "person:gluebi" not in ppl and ppl["person:bea-gl-ck"]["channels"] == {"whatsapp": "+4369900000001"}


def test_merge_endpoint_refuses_self_unknown_and_chained_merges(tmp_path):
    httpd, base, state = _serve(tmp_path, _wa(time.time()), CONTACTS, {"aliases": {"person:sam": "person:sam-example"}})
    before = (state / "people.json").read_text()
    try:
        bad = [{"from": "person:gluebi", "into": "person:gluebi"},
               {"from": "person:gluebi", "into": "person:nobody"},
               {"from": "person:nobody", "into": "person:bea-gl-ck"},
               {"from": "person:gluebi", "into": "person:sam"},           # Sam is already folded into Sam Example
               {"from": "person:sam-example", "into": "person:bea-gl-ck"},   # someone is folded into Sam Example
               {"from": "person:gluebi"}, {}]
        answers = [_post(base + "/api/people/merge", b) for b in bad]
    finally:
        httpd.shutdown()
    assert all(code == 400 and a["ok"] is False and a["error"] for code, a in answers), answers
    assert (state / "people.json").read_text() == before


def test_group_endpoint_sets_a_known_group(tmp_path):
    httpd, base, state = _serve(tmp_path, _wa(time.time()), CONTACTS, "{not json")
    try:
        r = _post(base + "/api/people/group", {"id": "person:sim-gred", "group": "colleagues"})
        refused = [_post(base + "/api/people/group", b) for b in (
            {"id": "person:nobody", "group": "colleagues"}, {"id": "person:sim-gred", "group": "Martians"},
            {"id": "person:sim-gred"}, {"group": "Personal"})]
        ppl = _people(base)
    finally:
        httpd.shutdown()
    assert r == (200, {"ok": True})
    saved = json.loads((state / "people.json").read_text())
    assert saved["aliases"] == {}
    assert saved["groups"] == {"person:sim-gred": "Colleagues"}
    assert all(code == 400 and a["ok"] is False and a["error"] for code, a in refused), refused
    assert ppl["person:sim-gred"]["group"] == "Colleagues"
