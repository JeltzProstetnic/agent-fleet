"""CFG-1347 messages tabs in a real headless Chrome, offline (the DEV Q-1347-ROW, Q-1347-3..7). A test server whose message store
holds fixture mail (Ann and Cara unread, Bob read and two of his older than 7 days, a newsletter, a fleet bot and a stranger
under "other") and a fake Gmail app-password file, so /api/messages says configured — no IMAP server is ever reached (a test
server has no platform, so the 2-min Gmail refresh never runs). Measured by tests/msgs.check.mjs: the unread count on the
messages tab and the dot on the person's tile; rows with face, channel icon, sender, one line, time; unread bold with a gold
dot; "other" folded as one row that unfolds in place; a single click opens the side pane; a double click opens the mail as a
tab in the chat with the chat input below and marks it read here only; scrolling to the end loads older mail with before=.
The screenshot lands in shots/ (gitignored)."""
import json
import os
import shutil
import subprocess
import threading
import time

import pytest

import server
from aos.messages import MessageStore
from test_night_server import FS_STUB, PROFILE, _exe

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
GOLD = "rgb(242, 184, 75)"   # --acc


def _m(mid, ago, name, addr, subject, text, person, unread, bulk=False):
    return {"channel": "mail", "id": mid, "ts": time.time() - ago, "sender_name": name, "sender_addr": addr, "subject": subject,
            "preview": text[:140], "text": text, "unread": unread, "list_id": "list.example" if bulk else "", "bulk": bulk,
            "person": person}


def mail():   # built when the fixture runs: in the full suite the test starts minutes after collection
    return [
        _m("<a1@t>", 5 * 60 + 10, "Ann Ex", "ann@example.com", "Lunch on Friday?", "Are you free on Friday at noon? The usual place.", "person:ann-ex", True),
        _m("<a2@t>", 3 * 3600, "Ann Ex", "ann@example.com", "Re: the slides", "Thanks, the slides look good.", "person:ann-ex", False),
        _m("<c1@t>", 20 * 60 + 10, "Cara Doe", "cara@example.com", "Contract draft", "Here is the draft for your review.", "person:cara-doe", True),
        _m("<b1@t>", 26 * 3600, "Bob Builder", "bob@example.com", "Photos", "The photos from the weekend.", "person:bob-builder", False),
        _m("<b2@t>", 10 * 86400, "Bob Builder", "bob@example.com", "Old invoice", "The invoice from last month.", "person:bob-builder", False),
        _m("<b3@t>", 12 * 86400, "Bob Builder", "bob@example.com", "Older note", "A note from long ago.", "person:bob-builder", False),
        _m("<n1@t>", 10 * 60, "Weekly Digest", "news@list.example", "Your weekly digest", "Ten links.", None, True, bulk=True),
        _m("<n2@t>", 30 * 60, "AFD", "noreply@agent-fleet.local", "Job done", "voice batch finished", "person:ann-ex", False),
        _m("<n3@t>", 2 * 3600, "A Stranger", "who@example.org", "Hello", "Hello from someone you do not know.", None, True),
    ]


@pytest.fixture
def desk(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE",
              "AFD_URL", "AFD_TOKEN", "CARE_DEFAULT_THRESHOLD", "AUTOCLS_STATE_DIR"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    fs = _exe(tmp_path / "fs.sh", FS_STUB)
    (tmp_path / "list.txt").write_text("cfg-agent-fleet: idle, pid 11, context 40 %\n")
    fleet = tmp_path / "fleet"
    for d in ("cross-project", "setup/config", "global/foundation"):
        (fleet / d).mkdir(parents=True)
    (fleet / "global" / "foundation" / "user-profile.md").write_text(PROFILE)
    (fleet / "cross-project" / "contacts.md").write_text(
        "## Personal\n\n| # | Name | Relation | Relationship | Notes |\n|---|---|---|---|---|\n"
        "| P1 | Ann Ex | Friend | Active | |\n| P2 | Bob Builder | Neighbour | Active | |\n| P3 | Cara Doe | Lawyer | Active | |\n")
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| cfg-agent-fleet | P0 | — | `~/c` | x | w | code | active | n |\n")
    (tmp_path / "c").mkdir()
    creds = tmp_path / ".config" / "afos-mail" / "gmail.json"   # only its presence (0600) says "configured"; never used here
    creds.parent.mkdir(parents=True)
    creds.write_text('{"user": "test@example.com", "app_password": "fake"}')
    creds.chmod(0o600)
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.session_record = lambda pid: {"status": "idle", "sessionId": "s-coord"}   # never the host's /proc
    app.transcript_for = lambda pid: None
    MessageStore(cfg.state_dir).upsert(mail())
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path}
    httpd.shutdown()


def test_the_messages_tabs_in_chrome(desk):
    shots = os.environ.get("CFG1347_SHOTS") or os.path.join(os.path.dirname(HERE), "shots")
    os.makedirs(shots, exist_ok=True)
    shot = os.path.join(shots, "cfg1347-messages.png")
    r = subprocess.run(["node", os.path.join(HERE, "msgs.check.mjs"), desk["base"], shot], capture_output=True, text=True, timeout=300)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:9000])
    assert out["errors"] == [], out["errors"]
    # Q-1347-7: the count on the messages tab (people only, "other" left out) and a dot on the tile of each person with unread mail
    assert out["seg"] == ["people", "messages", "by time", "social media"], out["seg"]
    assert out["count"] == "2", out["count"]
    assert out["tileDots"] == {"person:ann-ex": GOLD, "person:cara-doe": GOLD}, out["tileDots"]
    # messages: grouped by person, unread first, each with its count; "other" one folded row, last, with its unread count
    g = out["grouped"]
    assert [x["key"] for x in g] == ["person:ann-ex", "person:cara-doe", "person:bob-builder", "other"], g
    ann, cara, bob, other = g
    assert ann["sender"] == "Ann Ex" and ann["line"] == "Lunch on Friday?" and ann["time"] == "5 min", ann
    assert ann["unread"] and ann["bold"] >= 600 and ann["dot"] == "1" and ann["dotBg"] == GOLD, ann
    assert ann["face"].startswith("/api/art/person%3Aann-ex.svg") and ann["ch"] == "mail", ann
    assert cara["unread"] and cara["dot"] == "1" and cara["time"] == "20 min", cara
    assert not bob["unread"] and bob["bold"] < 600 and bob["dot"] is None, bob
    assert other["sender"] == "other" and other["dot"] == "2" and other["subs"] == 0, other
    assert out["unfolded"] == ["mail:<n1@t>", "mail:<n2@t>", "mail:<n3@t>"], out["unfolded"]
    assert out["refolded"] == 0, out["refolded"]
    # single click: the side pane with the person's latest preview and the actions; nothing opened as a tab
    p = out["groupPane"]
    assert p["shown"] and p["title"] == "Ann Ex" and "Are you free on Friday" in p["text"] and p["tabs"] == 0, p
    assert {"Open the conversation as a tab", "Add to chat", "Reply", "Prompt…"} <= set(p["buttons"]), p["buttons"]
    # by time: newest first, "other" last
    t = out["bytime"]
    assert [x["key"] for x in t[:4]] == ["mail:<a1@t>", "mail:<c1@t>", "mail:<a2@t>", "mail:<b1@t>"] and t[-1]["key"] == "other", t
    assert [x["time"] for x in t[:2]] == ["5 min", "20 min"] and t[0]["sender"] == "Ann Ex", t
    mp = out["mailPane"]
    assert mp["shown"] and mp["title"] == "Contract draft" and "Here is the draft for your review." in mp["text"], mp
    assert "Open as a tab in the chat" in mp["buttons"] and mp["tabs"] == 0, mp
    # double click: the mail as a tab in the chat widget, its text, the chat input below it; read here only
    d = out["dbl"]
    assert d["tab"] and d["tabOn"] and d["paneHidden"], d
    assert "Are you free on Friday at noon?" in d["text"] and "Lunch on Friday?" in d["text"], d
    assert d["input"] and d["inputTop"] >= d["viewBottom"] - 1, d
    assert not d["rowUnread"] and d["count"] == "1", d
    assert d["read"] == ["mail:<a1@t>"] and d["serverUnread"] is True, "AFOS never marks anything read on the server"
    # scrolling to the end loads older mail with before=
    s = out["scroll"]
    assert any("before=" in u for u in s["requests"]), s["requests"]
    assert s["older"] == ["mail:<b2@t>", "mail:<b3@t>"], s
    assert os.path.getsize(shot) > 1000
