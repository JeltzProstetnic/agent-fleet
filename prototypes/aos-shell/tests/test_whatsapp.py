"""WhatsApp contacts join the people widget (UN-077, the DEV ~15:1x: "<a contact's> portrait from whatsapp, add whatsapp
contacts to my people"): what the core does with state/whatsapp-contacts.json — the people it adds, the channel it gives
the known ones, the one picture a name may get. The importer that writes the file (its gather tool, its picture upload and
its onboarding entry) is an installation's own (Q-1327-11); the public AFOS ships none."""
import json
import threading
import time
import urllib.request

import server
from aos import portraits, sources

PPS = "https://pps.whatsapp.net/v/t61.24694-24/111_n.jpg?ccb=11-4&oh=01_a&oe=6800AAAA&_nc_cat=1"
PPS2 = "https://pps.whatsapp.net/v/t61.24694-24/222_n.jpg?ccb=11-4&oh=01_b&oe=6800BBBB"
PPS3 = "https://media-vie1-1.cdn.whatsapp.net/v/t61.24694-24/333_n.jpg?oe=6800CCCC"
DAY = 86400


def _write(tmp_path, rows):
    p = tmp_path / "whatsapp-contacts.json"
    p.write_text(json.dumps(rows) if not isinstance(rows, str) else rows)
    return str(p)


# ---- aos/sources.py: load_whatsapp ----

def test_load_whatsapp_merges_one_name_into_one_person_keeping_phone_and_picture(tmp_path):
    rows = [
        {"name": "Marta Muster", "short": "Marta", "phone": "", "last_chat": 1700000000, "unread": 0, "avatar": PPS},
        {"name": "Marta Muster", "short": "Marta", "phone": "+436601234567", "last_chat": 1700000500, "unread": 2,
         "avatar": ""},
        {"name": "Ann Ex", "short": "Ann", "phone": "4369912345678@c.us", "last_chat": None, "unread": 0, "avatar": ""},
    ]
    people = sources.load_whatsapp(_write(tmp_path, rows))
    by = {p["id"]: p for p in people}
    assert set(by) == {"person:marta-muster", "person:ann-ex"}
    m = by["person:marta-muster"]
    assert m["name"] == "Marta Muster" and m["group"] == "WhatsApp"
    assert m["channels"] == {"whatsapp": "+436601234567"} and m["avatar"] == PPS
    assert m["last_chat"] == 1700000500 and m["unread"] == 2
    assert by["person:ann-ex"]["channels"] == {"whatsapp": "+4369912345678"} and by["person:ann-ex"]["last_chat"] is None
    shape = set(sources.load_people("## Personal\n\n| # | Name |\n|---|---|\n| 1 | Ann Ex |\n")[0])
    assert shape <= set(m)


def test_load_whatsapp_missing_or_broken_file_is_no_people(tmp_path):
    assert sources.load_whatsapp(str(tmp_path / "absent.json")) == []
    assert sources.load_whatsapp(_write(tmp_path, "{not json")) == []
    assert sources.load_whatsapp(_write(tmp_path, '{"name": "x"}')) == []
    assert sources.load_whatsapp(_write(tmp_path, '[1, "x", null, {"phone": "+4369912345678"}]')) == []


def test_a_lid_is_no_phone_number_and_a_picture_from_anywhere_else_is_dropped(tmp_path):
    rows = [{"name": "Lid Only", "phone": "101069304664087@lid", "avatar": "https://evil.example/pps.whatsapp.net/x.jpg"},
            {"name": "Http Pic", "phone": "12", "avatar": "http://pps.whatsapp.net/v/x.jpg"},
            {"name": "Look Alike", "avatar": "https://pps.whatsapp.net.evil.example/v/x.jpg"},
            {"name": "Data Pic", "avatar": "data:image/png;base64,AAAA"}]
    people = sources.load_whatsapp(_write(tmp_path, rows))
    assert len(people) == 4
    assert all(p["channels"] == {} and p["avatar"] == "" for p in people)


def test_two_different_pictures_under_one_name_give_no_picture(tmp_path):
    # a wrong face on a name is worse than none; the same picture with a fresh signature is still one picture
    rows = [{"name": "Bo Two", "avatar": PPS}, {"name": "bo  two", "avatar": PPS2},
            {"name": "Cy One", "avatar": PPS}, {"name": "Cy One", "avatar": PPS.replace("oe=6800AAAA", "oe=6900AAAA")},
            {"name": "Di Three", "avatar": PPS}, {"name": "Di Three", "avatar": PPS2}, {"name": "Di Three", "avatar": PPS}]
    by = {p["id"]: p for p in sources.load_whatsapp(_write(tmp_path, rows))}
    assert by["person:bo-two"]["avatar"] == "" and by["person:di-three"]["avatar"] == ""
    assert by["person:cy-one"]["avatar"] == PPS


def test_a_name_without_latin_letters_keys_on_the_phone_and_without_one_is_left_out(tmp_path):
    rows = [{"name": "Мария", "phone": "+79001234567", "avatar": PPS3}, {"name": "😀", "phone": ""}]
    people = sources.load_whatsapp(_write(tmp_path, rows))
    assert [(p["id"], p["name"], p["avatar"]) for p in people] == [("person:wa-79001234567", "Мария", PPS3)]


# ---- aos/portraits.py: whatsapp_uploads ----

def test_whatsapp_uploads_only_a_picture_of_the_one_contact_with_that_name():
    people = [
        {"id": "person:marta-muster", "name": "Marta Muster", "photo": False},
        {"id": "person:has-photo", "name": "Has Photo", "photo": True},
        {"id": "person:bo-two", "name": "Bo Two", "photo": False},
        {"id": "person:no-pic", "name": "No Pic", "photo": False},
        {"id": "person:nobody", "name": "Nobody Here", "photo": False},
        {"id": "person:wa-79001234567", "name": "Мария", "photo": False},
        {"id": "person:dr-theo-chef", "name": "Dr. Theo Chef", "photo": False},
        {"id": "person:ed-evil", "name": "Ed Evil", "photo": False},
        {"id": "person:dr-bo-two", "name": "Dr. Bo Two", "photo": False},
    ]
    contacts = [
        {"id": "person:marta-muster", "name": "Marta Muster", "avatar": PPS},
        {"id": "person:has-photo", "name": "Has Photo", "avatar": PPS2},
        {"id": "person:bo-two", "name": "Bo Two", "avatar": PPS},                    # the same id: that contact
        {"id": "person:bo-two-gym", "name": "Bo Two (Gym)", "avatar": PPS2},
        {"id": "person:no-pic", "name": "No Pic", "avatar": ""},
        {"id": "person:wa-79001234567", "name": "Мария", "avatar": PPS3},            # no latin name: the id matches
        {"id": "person:theo-chef", "name": "Theo Chef", "avatar": PPS2},             # one of that name on both sides
        {"id": "person:ed-evil", "name": "Ed Evil", "avatar": "https://evil.example/x.jpg"},
    ]
    up = portraits.whatsapp_uploads(people, contacts)
    assert up["upload"] == [("person:marta-muster", PPS), ("person:bo-two", PPS),
                            ("person:wa-79001234567", PPS3), ("person:dr-theo-chef", PPS2)]
    assert up["unsure"] == ["person:dr-bo-two"]   # Dr. Bo Two: two WhatsApp Bo Twos, the user decides
    assert up["no_avatar"] == ["person:no-pic", "person:ed-evil"]


def test_a_name_shared_by_two_people_pairs_with_neither():
    people = [{"id": "person:bo-two-gym", "name": "Bo Two (Gym)"}, {"id": "person:bo-two-work", "name": "Bo Two (Work)"},
              {"id": "person:ann-ex", "name": "Ann Ex"}]
    contacts = [{"id": "person:bo-two", "name": "Bo Two"}, {"id": "person:ann-ex", "name": "ann ex"}]
    pairs, unsure = portraits.whatsapp_pairs(people, contacts)
    assert {k: v["id"] for k, v in pairs.items()} == {"person:ann-ex": "person:ann-ex"}
    assert unsure == ["person:bo-two-gym", "person:bo-two-work"]
    # Gym already has a face: the name is still shared, so Work does not get Bo Two's picture either
    people[0]["photo"], contacts[0]["avatar"] = True, PPS
    assert portraits.whatsapp_uploads(people, contacts) == {"upload": [], "unsure": ["person:bo-two-work"],
                                                            "no_avatar": ["person:ann-ex"]}


def test_whatsapp_avatar_check():
    assert portraits.is_whatsapp_avatar(PPS) and portraits.is_whatsapp_avatar(PPS3)
    for bad in ("http://pps.whatsapp.net/v/x.jpg", "https://evil.example/pps.whatsapp.net/x", "https://whatsapp.net.evil/x",
                "https://pps.whatsapp.net.evil.example/x", "data:image/png;base64,AA", "", None, 3):
        assert not portraits.is_whatsapp_avatar(bad)


# ---- server.py: WhatsApp people in the people widget ----

def test_whatsapp_importance_rises_with_a_recent_chat():
    now = 1_800_000_000
    base = server.whatsapp_importance(None, now)
    assert base == server.whatsapp_importance(now - 31 * DAY, now) == server.WA_IMPORTANCE
    assert server.whatsapp_importance(now, now) > server.whatsapp_importance(now - 15 * DAY, now) > base
    assert server.whatsapp_importance(now + DAY, now) == server.whatsapp_importance(now, now)   # a clock ahead


def _serve(tmp_path, wa_rows, contacts_rows="| P1 | Ann Ex | Friend | Active | |\n"):
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| demo | P1 | — | `~/demo` | x | w | code | active | n |\n")
    (fleet / "cross-project" / "contacts.md").write_text(
        "## Personal\n\n| # | Name | Relation | Relationship | Notes |\n|---|---|---|---|---|\n" + contacts_rows)
    state = tmp_path / "state"
    state.mkdir()
    (state / "whatsapp-contacts.json").write_text(json.dumps(wa_rows))
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(state), port=0,
                        model_url="http://127.0.0.1:9", brain="openai")
    httpd = server.make_server(cfg)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    return httpd, f"http://127.0.0.1:{httpd.server_address[1]}"


def _state(base):
    with urllib.request.urlopen(base + "/api/state", timeout=20) as r:
        return json.loads(r.read())


def test_whatsapp_contacts_join_the_people_and_known_people_only_gain_the_channel(tmp_path):
    now = time.time()
    rows = [{"name": "Ann Ex", "phone": "+4369912345678", "last_chat": now - DAY, "unread": 1, "avatar": PPS},
            {"name": "Recent Rita", "phone": "+4369900000001", "last_chat": now - 2 * DAY, "unread": 0, "avatar": ""},
            {"name": "Old Otto", "phone": "+4369900000002", "last_chat": now - 100 * DAY, "unread": 0, "avatar": ""},
            {"name": "Never Nina", "phone": "", "last_chat": None, "unread": 0, "avatar": ""}]
    httpd, base = _serve(tmp_path, rows)
    try:
        st = _state(base)
    finally:
        httpd.shutdown()
    people = st["items"]["people"]
    assert [p["name"] for p in people].count("Ann Ex") == 1
    by = {p["name"]: p for p in people}
    assert by["Ann Ex"]["group"] == "Personal" and by["Ann Ex"]["channels"] == {"whatsapp": "+4369912345678"}
    assert {by[n]["group"] for n in ("Recent Rita", "Old Otto", "Never Nina")} == {"WhatsApp"}
    assert by["Recent Rita"]["channels"] == {"whatsapp": "+4369900000001"} and by["Never Nina"]["channels"] == {}
    assert by["Recent Rita"]["weight"] > by["Old Otto"]["weight"] == by["Never Nina"]["weight"]
    assert by["Ann Ex"]["weight"] > by["Old Otto"]["weight"]
    assert all(isinstance(p["channels"], dict) for p in people)
    assert people[-1]["name"] in ("Old Otto", "Never Nina")
    assert "whatsapp" not in {s["id"] for s in st["social"]}   # the core ships no WhatsApp importer (Q-1327-11)


def test_a_known_person_under_another_spelling_of_the_name_is_not_added_twice(tmp_path):
    rows = [{"name": "Theo Chef", "phone": "+41790000000"}, {"name": "Bo Two", "phone": "+43699000000"}]
    contacts = "| P1 | Dr. Theo Chef | Boss | Active | |\n| P2 | Bo Two (Gym) | Friend | Active | |\n" \
               "| P3 | Bo Two (Work) | Colleague | Active | |\n"
    httpd, base = _serve(tmp_path, rows, contacts)
    try:
        people = _state(base)["items"]["people"]
    finally:
        httpd.shutdown()
    by = {p["name"]: p for p in people}
    assert "Theo Chef" not in by and by["Dr. Theo Chef"]["channels"] == {"whatsapp": "+41790000000"}
    # two known people of that name: which one WhatsApp's Bo Two is stays open, so he is his own entry
    assert by["Bo Two"]["group"] == "WhatsApp" and by["Bo Two"]["channels"] == {"whatsapp": "+43699000000"}
    assert by["Bo Two (Gym)"]["channels"] == {} == by["Bo Two (Work)"]["channels"]


def test_hundreds_of_whatsapp_names_do_not_make_every_face_large(tmp_path):
    rows = [{"name": f"Wa Person {i:03d}", "phone": f"+43699{i:07d}"} for i in range(300)]
    httpd, base = _serve(tmp_path, rows)
    try:
        people = _state(base)["items"]["people"]
    finally:
        httpd.shutdown()
    assert len(people) == 301
    sizes = [p["size"] for p in people]
    assert sizes.count("xl") == server.SIZE_POOL // 10 and sizes[server.SIZE_POOL:].count("s") == 301 - server.SIZE_POOL
