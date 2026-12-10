from aos import portraits


def test_names_compare_without_accents_titles_case_or_order_of_spaces():
    assert portraits.norm("Dr. Ece  Kağan") == portraits.norm("ece kagan")
    assert portraits.norm("Prof. Dr. Theo Chef, PhD") == "theo chef"
    assert portraits.norm("René Beispiel Nilsen") == "rene beispiel nilsen"
    assert portraits.norm("Kai Muster (he/him)") == "kai muster"
    assert portraits.norm("Berta Glück") == portraits.norm("Berta Glueck") == "berta glueck"   # German spelling
    assert portraits.norm("Jörg Weiß") == "joerg weiss" and portraits.norm("Mädchen") == "maedchen"


# the public work group is "Colleagues" and the work word "work" (an installation's overlay may name its own)
PEOPLE = [
    {"id": "person:theo-chef", "name": "Theo Chef", "group": "Colleagues", "role": "CTO", "photo": False},
    {"id": "person:anna-muster", "name": "Anna Muster", "group": "Colleagues", "role": "", "photo": False},
    {"id": "person:bob-twice", "name": "Bob Twice", "group": "Colleagues", "role": "", "photo": False},
    {"id": "person:has-photo", "name": "Has Photo", "group": "Colleagues", "role": "", "photo": True},
    {"id": "person:ada-forscher", "name": "Ada Forscher", "group": "Researchers", "role": "Uni X", "photo": False},
    {"id": "person:ext-at-work", "name": "Ext Person", "group": "Personal", "role": "now at work, in R&D", "photo": False},
]
USERS = [
    {"userId": "1", "defaultFullName": "Theo Chef", "status": "t", "photo": True},
    {"userId": "2", "defaultFullName": "Anna Muster", "status": "f", "photo": True},     # left the company: still her face
    {"userId": "3", "defaultFullName": "Bob Twice", "status": "t", "photo": True},
    {"userId": "4", "defaultFullName": "Bob Twice", "status": "t", "photo": True},       # two active Bobs: not sure
    {"userId": "5", "defaultFullName": "Has Photo", "status": "t", "photo": True},
    {"userId": "6", "defaultFullName": "Ada Forscher", "status": "t", "photo": True},    # a namesake at work
    {"userId": "7", "defaultFullName": "Ext Person", "status": "t", "photo": True},
    {"userId": "8", "defaultFullName": "Max Mustermann", "status": "t", "photo": True},
]


def test_directory_matches_work_people_uniquely_and_never_a_namesake_elsewhere():
    m = portraits.directory_matches(PEOPLE, USERS)
    assert m["matched"] == {"person:theo-chef": "1", "person:anna-muster": "2", "person:ext-at-work": "7"}
    assert m["unsure"] == {"person:bob-twice": ["3", "4"]}
    assert "person:ada-forscher" not in m["matched"] and "person:has-photo" not in m["matched"]


def test_an_active_user_wins_over_a_left_namesake():
    users = [{"userId": "1", "defaultFullName": "Anna Muster", "status": "f", "photo": True},
             {"userId": "2", "defaultFullName": "Anna Muster", "status": "t", "photo": True}]
    assert portraits.directory_matches(PEOPLE[1:2], users)["matched"] == {"person:anna-muster": "2"}


def test_no_photo_no_match():
    users = [{"userId": "1", "defaultFullName": "Theo Chef", "status": "t", "photo": False}]
    assert portraits.directory_matches(PEOPLE[:1], users) == {"matched": {}, "unsure": {}}


def test_linkedin_pick_takes_only_a_single_exact_name():
    res = [{"name": "Theo Chef", "url": "u1"}, {"name": "Theo Chefs", "url": "u2"}]
    assert portraits.linkedin_pick("Theo Chef", res) == {"name": "Theo Chef", "url": "u1"}
    assert portraits.linkedin_pick("Theo Chef", res + [{"name": "Dr. Theo Chef", "url": "u3"}]) is None
    assert portraits.linkedin_pick("Theo Chef", [{"name": "Teo Chef", "url": "u"}]) is None
    assert portraits.linkedin_pick("Theo Chef", []) is None


def test_linkedin_uploads_only_unique_names_with_a_real_linkedin_photo():
    scan = [
        {"id": "person:a", "name": "Ada Forscher", "candidates": [
            {"name": "Ada Forscher", "url": "https://www.linkedin.com/in/a", "photo": "https://media.licdn.com/dms/image/x/a.jpg"}]},
        {"id": "person:b", "name": "Bo Two", "candidates": [
            {"name": "Bo Two", "url": "u1", "photo": "https://media.licdn.com/dms/image/b1"},
            {"name": "Bo Two", "url": "u2", "photo": "https://media.licdn.com/dms/image/b2"}]},
        {"id": "person:c", "name": "Cy Ghost", "candidates": [{"name": "Cy Ghost", "url": "u", "photo": "data:image/gif;base64,R0lG"}]},
        {"id": "person:d", "name": "Di None", "candidates": []},
        {"id": "person:e", "name": "Ed Evil", "candidates": [{"name": "Ed Evil", "url": "u", "photo": "https://evil.example/media.licdn.com/x"}]},
    ]
    up = portraits.linkedin_uploads(scan, done={"person:x"})
    assert up["upload"] == [("person:a", "https://media.licdn.com/dms/image/x/a.jpg")]
    assert up["unsure"] == ["person:b"] and up["no_photo"] == ["person:c", "person:e"] and up["not_found"] == ["person:d"]
    assert portraits.linkedin_uploads(scan[:1], done={"person:a"})["upload"] == []
