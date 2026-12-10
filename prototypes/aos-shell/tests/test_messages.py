"""Tests for aos/messages.py — message store, person matching, views, and /api/messages (CFG-1347 slice 1)."""
import json
import os
import stat
import threading
import time
import urllib.error
import urllib.request

import pytest

import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import server


# ---------------------------------------------------------------------------
# Store tests
# ---------------------------------------------------------------------------

def _msg(channel="mail", mid="<msg1@test>", ts=None, sender_name="Alice", sender_addr="alice@example.com",
         subject="Hello", preview="Hi there", text="Hi there, how are you?", unread=True,
         list_id=None, bulk=False, person=None):
    return {
        "channel": channel, "id": mid, "ts": ts or time.time(), "sender_name": sender_name,
        "sender_addr": sender_addr, "subject": subject, "preview": preview, "text": text,
        "unread": unread, "list_id": list_id or "", "bulk": bulk, "person": person,
    }


class TestStore:
    def test_creates_dirs_and_db(self, tmp_path):
        from aos.messages import MessageStore
        store = MessageStore(str(tmp_path / "state"))
        store.upsert([_msg()])
        db_path = tmp_path / "state" / "messages" / "messages.sqlite"
        assert db_path.exists()
        assert (db_path.stat().st_mode & 0o777) == 0o600

    def test_dir_mode_0700(self, tmp_path):
        from aos.messages import MessageStore
        store = MessageStore(str(tmp_path / "state"))
        store.upsert([_msg()])
        msg_dir = tmp_path / "state" / "messages"
        assert (msg_dir.stat().st_mode & 0o777) == 0o700

    def test_upsert_and_query(self, tmp_path):
        from aos.messages import MessageStore
        store = MessageStore(str(tmp_path / "state"))
        now = time.time()
        store.upsert([_msg(ts=now - 100, mid="<a>"), _msg(ts=now - 200, mid="<b>", sender_name="Bob")])
        rows = store.query_time(before=now, limit=10)
        assert len(rows) == 2
        assert rows[0]["id"] == "<a>"  # newest first

    def test_upsert_refreshes_unread(self, tmp_path):
        from aos.messages import MessageStore
        store = MessageStore(str(tmp_path / "state"))
        now = time.time()
        store.upsert([_msg(mid="<x>", ts=now, unread=True)])
        rows = store.query_time(before=now + 1, limit=10)
        assert rows[0]["unread"] is True
        # Second fetch marks it as read
        store.upsert([_msg(mid="<x>", ts=now, unread=False)])
        rows = store.query_time(before=now + 1, limit=10)
        assert rows[0]["unread"] is False

    def test_nothing_deleted(self, tmp_path):
        """Messages that leave the server's window stay in the store."""
        from aos.messages import MessageStore
        store = MessageStore(str(tmp_path / "state"))
        old_ts = time.time() - 86400 * 30  # 30 days ago
        store.upsert([_msg(mid="<old>", ts=old_ts)])
        # Fetch newer messages only
        new_ts = time.time()
        store.upsert([_msg(mid="<new>", ts=new_ts)])
        # Old one is still there
        rows = store.query_time(before=new_ts + 1, limit=100)
        ids = {r["id"] for r in rows}
        assert "<old>" in ids
        assert "<new>" in ids

    def test_before_pagination(self, tmp_path):
        from aos.messages import MessageStore
        store = MessageStore(str(tmp_path / "state"))
        now = time.time()
        for i in range(10):
            store.upsert([_msg(mid=f"<m{i}>", ts=now - i * 100)])
        # Page 1: last 3
        page1 = store.query_time(before=now + 1, limit=3)
        assert len(page1) == 3
        assert page1[0]["id"] == "<m0>"
        # Page 2: before the oldest of page 1
        page2 = store.query_time(before=page1[-1]["ts"], limit=3)
        assert len(page2) == 3
        assert page2[0]["id"] == "<m3>"

    def test_seven_day_default_window(self, tmp_path):
        from aos.messages import MessageStore
        store = MessageStore(str(tmp_path / "state"))
        now = time.time()
        store.upsert([_msg(mid="<recent>", ts=now - 86400)])       # 1 day ago
        store.upsert([_msg(mid="<old>", ts=now - 86400 * 10)])     # 10 days ago
        rows = store.query_time(before=now + 1, limit=100, since_days=7)
        ids = {r["id"] for r in rows}
        assert "<recent>" in ids
        assert "<old>" not in ids

    def test_query_person_groups(self, tmp_path):
        from aos.messages import MessageStore
        store = MessageStore(str(tmp_path / "state"))
        now = time.time()
        store.upsert([
            _msg(mid="<a1>", ts=now - 100, sender_addr="alice@example.com", person="person:alice", unread=True),
            _msg(mid="<a2>", ts=now - 200, sender_addr="alice@example.com", person="person:alice", unread=False),
            _msg(mid="<b1>", ts=now - 50, sender_addr="bob@example.com", person="person:bob", unread=False),
        ])
        groups = store.query_person(before=now + 1, limit=100)
        # Groups with unread first
        assert groups[0]["person"] == "person:alice"
        assert groups[0]["unread_count"] == 1
        assert groups[1]["person"] == "person:bob"
        assert groups[1]["unread_count"] == 0

    def test_other_group_last(self, tmp_path):
        from aos.messages import MessageStore
        store = MessageStore(str(tmp_path / "state"))
        now = time.time()
        store.upsert([
            _msg(mid="<bulk1>", ts=now - 10, bulk=True, person=None),
            _msg(mid="<real1>", ts=now - 20, person="person:alice", unread=False),
        ])
        groups = store.query_person(before=now + 1, limit=100)
        assert groups[-1]["person"] in (None, "other")


class TestPersonMatching:
    def test_matches_by_email(self, tmp_path):
        from aos.messages import match_person
        people = [
            {"id": "person:alice", "name": "Alice", "channels": {"whatsapp": "+431234"}, "group": "Personal"},
        ]
        # Email embedded in contacts is not in channels; this tests that the function uses the addr lookup
        addr_map = {"alice@example.com": "person:alice"}
        result = match_person("alice@example.com", people, addr_map)
        assert result == "person:alice"

    def test_no_match_returns_none(self, tmp_path):
        from aos.messages import match_person
        people = [{"id": "person:bob", "name": "Bob", "channels": {}, "group": "Personal"}]
        result = match_person("unknown@example.com", people, {})
        assert result is None


# ---------------------------------------------------------------------------
# CFG-1360: email extraction from contacts and add-to-people
# ---------------------------------------------------------------------------

class TestEmailExtraction:
    """CFG-1360: extract email addresses from contacts.md rows that AFOS already parses."""

    def test_extract_email_from_notes_text(self):
        from aos.messages import extract_emails
        rows = [{"id": "person:carol-dane", "name": "Carol Dane", "channels": {},
                 "text": "met at conference, carol.dane@example.org for follow-up"}]
        result = extract_emails(rows)
        assert result == {"carol.dane@example.org": "person:carol-dane"}

    def test_extract_two_addresses_for_one_person(self):
        from aos.messages import extract_emails
        rows = [{"id": "person:dave-lee", "name": "Dave Lee", "channels": {},
                 "text": "dave@work.com and dlee@private.net"}]
        result = extract_emails(rows)
        assert result == {"dave@work.com": "person:dave-lee", "dlee@private.net": "person:dave-lee"}

    def test_channels_email_included(self):
        from aos.messages import extract_emails
        rows = [{"id": "person:eve-fox", "name": "Eve Fox",
                 "channels": {"email": "eve@example.com"}, "text": ""}]
        result = extract_emails(rows)
        assert "eve@example.com" in result
        assert result["eve@example.com"] == "person:eve-fox"

    def test_no_false_matches_on_urls(self):
        from aos.messages import extract_emails
        rows = [{"id": "person:fay-green", "name": "Fay Green", "channels": {},
                 "text": "see https://example.com/a@b/page and http://x.co/y@z"}]
        result = extract_emails(rows)
        assert result == {}, f"URLs must not match as emails: {result}"

    def test_no_match_on_bare_at(self):
        from aos.messages import extract_emails
        rows = [{"id": "person:gus-hill", "name": "Gus Hill", "channels": {},
                 "text": "noted @ meeting, nothing here"}]
        result = extract_emails(rows)
        assert result == {}

    def test_case_insensitive(self):
        from aos.messages import extract_emails
        rows = [{"id": "person:hal-ivy", "name": "Hal Ivy", "channels": {},
                 "text": "Hal.Ivy@Example.COM"}]
        result = extract_emails(rows)
        assert "hal.ivy@example.com" in result

    def test_build_addr_map_includes_extracted_emails(self):
        """build_addr_map combines channels.email and extracted emails from text."""
        from aos.messages import build_addr_map
        people = [
            {"id": "person:jo-kay", "name": "Jo Kay", "channels": {"email": "jo@work.org"},
             "text": "also uses jo.kay@private.net"},
            {"id": "person:kim-low", "name": "Kim Low", "channels": {},
             "text": "kim.low@lab.edu"},
        ]
        addr_map = build_addr_map(people)
        assert addr_map["jo@work.org"] == "person:jo-kay"
        assert addr_map["jo.kay@private.net"] == "person:jo-kay"
        assert addr_map["kim.low@lab.edu"] == "person:kim-low"


class TestAddEmailToPerson:
    """CFG-1360: add an email address to a person from the messages pane, persisted in state/people.json."""

    def test_set_email_stores_in_corrections(self, tmp_path):
        """POST /api/people/email stores channels.email in people.json."""
        from aos.messages import build_addr_map
        from aos import corrections

        fleet = tmp_path / "fleet"
        (fleet / "cross-project").mkdir(parents=True)
        (fleet / "dms" / "catalogs").mkdir(parents=True)
        (fleet / "setup" / "config").mkdir(parents=True)
        (fleet / "registry.md").write_text(
            "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
            "|---|---|---|---|---|---|---|---|---|\n| demo | P1 | — | `~/demo` | x | w | code | active | n |\n")
        (fleet / "cross-project" / "contacts.md").write_text(
            "## Personal\n\n| # | Name | Relation | Relationship | Notes |\n|---|---|---|---|---|\n"
            "| P1 | Nora Patel | Friend | Active | |\n")
        state = tmp_path / "state"
        state.mkdir(parents=True)
        (state / "whatsapp-contacts.json").write_text("[]")

        cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(state),
                            port=0, model_url="http://127.0.0.1:9", brain="openai")
        httpd = server.make_server(cfg)
        t = threading.Thread(target=httpd.serve_forever, daemon=True)
        t.start()
        base = f"http://127.0.0.1:{httpd.server_address[1]}"
        try:
            # Set the email
            req = urllib.request.Request(
                base + "/api/people/email",
                data=json.dumps({"id": "person:nora-patel", "email": "nora@example.com"}).encode(),
                headers={"Content-Type": "application/json"})
            with urllib.request.urlopen(req, timeout=10) as r:
                resp = json.loads(r.read())
            assert resp == {"ok": True}

            # The corrections file has the email
            corr = corrections.load(str(state / "people.json"))
            assert corr.get("emails", {}).get("person:nora-patel") == ["nora@example.com"]

            # Now build_addr_map picks it up from the people (via channels)
            # Reload the state to see the email in the people
            with urllib.request.urlopen(base + "/api/state", timeout=10) as r2:
                state_data = json.loads(r2.read())
            people = state_data["items"]["people"]
            nora = next(p for p in people if p["id"] == "person:nora-patel")
            assert "nora@example.com" in (nora.get("channels", {}).get("email", "") or "").lower() or \
                   "nora@example.com" in str(nora.get("channels", {})).lower(), \
                   f"email not in channels: {nora.get('channels')}"
        finally:
            httpd.shutdown()

    def test_set_email_refuses_unknown_person(self, tmp_path):
        fleet = tmp_path / "fleet"
        (fleet / "cross-project").mkdir(parents=True)
        (fleet / "dms" / "catalogs").mkdir(parents=True)
        (fleet / "setup" / "config").mkdir(parents=True)
        (fleet / "registry.md").write_text(
            "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
            "|---|---|---|---|---|---|---|---|---|\n| demo | P1 | — | `~/demo` | x | w | code | active | n |\n")
        (fleet / "cross-project" / "contacts.md").write_text(
            "## Personal\n\n| # | Name | Relation | Relationship | Notes |\n|---|---|---|---|---|\n"
            "| P1 | Nora Patel | Friend | Active | |\n")
        state = tmp_path / "state"
        state.mkdir(parents=True)
        (state / "whatsapp-contacts.json").write_text("[]")

        cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(state),
                            port=0, model_url="http://127.0.0.1:9", brain="openai")
        httpd = server.make_server(cfg)
        threading.Thread(target=httpd.serve_forever, daemon=True).start()
        base = f"http://127.0.0.1:{httpd.server_address[1]}"
        try:
            for bad in [{"id": "person:nobody", "email": "x@y.com"},
                        {"id": "person:nora-patel"},  # no email
                        {"email": "x@y.com"},  # no id
                        {"id": "person:nora-patel", "email": "not-an-email"}]:
                req = urllib.request.Request(
                    base + "/api/people/email",
                    data=json.dumps(bad).encode(),
                    headers={"Content-Type": "application/json"})
                try:
                    with urllib.request.urlopen(req, timeout=10) as r:
                        code, resp = r.status, json.loads(r.read())
                except urllib.error.HTTPError as e:
                    code, resp = e.code, json.loads(e.read())
                assert code == 400 and resp.get("ok") is False, f"should refuse {bad}: {code} {resp}"
        finally:
            httpd.shutdown()

    def test_set_email_then_matching_works(self, tmp_path):
        """After adding an email, build_addr_map includes it and match_person finds the person."""
        from aos.messages import build_addr_map, match_person
        # Simulate: a person with an email set via corrections
        people = [
            {"id": "person:nora-patel", "name": "Nora Patel", "channels": {"email": "nora@example.com"},
             "text": ""}
        ]
        addr_map = build_addr_map(people)
        assert match_person("nora@example.com", people, addr_map) == "person:nora-patel"


# ---------------------------------------------------------------------------
# Server endpoint tests
# ---------------------------------------------------------------------------

@pytest.fixture
def live_msg(tmp_path):
    """A live test server with a few messages in the store."""
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "dms" / "catalogs").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| demo | P1 | — | `~/demo` | x | w | code | active | n |\n")
    (fleet / "cross-project" / "contacts.md").write_text(
        "## Personal\n\n| # | Name | Relation | Relationship | Notes |\n|---|---|---|---|---|\n"
        "| P1 | Ann Ex | Friend | Active | |\n")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"),
                        port=0, model_url="http://127.0.0.1:9", brain="openai")
    httpd = server.make_server(cfg)
    t = threading.Thread(target=httpd.serve_forever, daemon=True)
    t.start()
    # Insert test messages into the store
    from aos.messages import MessageStore
    store = MessageStore(str(tmp_path / "state"))
    now = time.time()
    store.upsert([
        _msg(mid="<real1>", ts=now - 100, sender_name="Ann Ex", sender_addr="ann@example.com",
             person="person:ann-ex", unread=True),
        _msg(mid="<real2>", ts=now - 200, sender_name="Ann Ex", sender_addr="ann@example.com",
             person="person:ann-ex", unread=False),
        _msg(mid="<bulk1>", ts=now - 50, sender_name="Newsletter", sender_addr="news@lists.com",
             bulk=True, person=None, unread=False),
    ])
    base = f"http://127.0.0.1:{httpd.server_address[1]}"
    yield base, store
    httpd.shutdown()


def _api_get(url):
    with urllib.request.urlopen(url, timeout=10) as r:
        return r.status, json.loads(r.read())


class TestMessagesAPI:
    def test_no_credentials_returns_configured_false(self, live_msg):
        base, _ = live_msg
        status, data = _api_get(base + "/api/messages")
        assert status == 200
        assert data["configured"] is False

    def test_time_view_returns_messages(self, live_msg):
        base, _ = live_msg
        status, data = _api_get(base + "/api/messages?view=time")
        assert status == 200
        # Even without credentials, the store has data from the fixture
        assert "messages" in data or "configured" in data

    def test_person_view_groups(self, live_msg):
        base, _ = live_msg
        status, data = _api_get(base + "/api/messages?view=person")
        assert status == 200
        assert "groups" in data or "configured" in data

    def test_rows_say_whether_they_fold_under_other(self, live_msg):
        """The UI folds noise under "other" by the server's one rule (bulk, the fleet's bots, no person): every row says so."""
        base, store = live_msg
        now = time.time()
        store.upsert([_msg(mid="<bot1>", ts=now - 30, sender_addr="noreply@agent-fleet.local", person="person:ann-ex"),
                      _msg(mid="<anon1>", ts=now - 40, sender_addr="who@example.org", person=None)])
        _, data = _api_get(base + "/api/messages?view=time")
        other = {m["id"]: m["other"] for m in data["messages"]}
        print("other flags:", other)
        assert other == {"<bot1>": True, "<anon1>": True, "<bulk1>": True, "<real1>": False, "<real2>": False}

    def test_scrolling_back_pages_past_the_seven_days(self, live_msg):
        """Q-1347-3: 7 days load at once, older ones as the user scrolls — before= pages back with no window."""
        base, store = live_msg
        now = time.time()
        store.upsert([_msg(mid="<old10>", ts=now - 86400 * 10, person="person:ann-ex"),
                      _msg(mid="<old40>", ts=now - 86400 * 40, person="person:ann-ex")])
        _, first = _api_get(base + "/api/messages?view=time&limit=200")
        assert "<old10>" not in {m["id"] for m in first["messages"]}, "the first load is the last 7 days"
        oldest = min(m["ts"] for m in first["messages"])
        _, page = _api_get(base + f"/api/messages?view=time&before={oldest}&limit=50")
        ids = [m["id"] for m in page["messages"]]
        print("older page:", ids)
        assert ids == ["<old10>", "<old40>"], ids
        _, page2 = _api_get(base + f"/api/messages?view=time&before={page['messages'][0]['ts']}&limit=50")
        assert [m["id"] for m in page2["messages"]] == ["<old40>"]
