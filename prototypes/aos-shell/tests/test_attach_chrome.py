"""Chat attachments and baskets in a real headless Chrome, offline (CFG-1265, CFG-1273, Q-ATTACH-HOW; UN-118: the hints
row under the input goes). A file dropped onto the chat, a pasted screenshot and a file picked in the 📎 dialog become chips;
× removes one; Send takes the words and the rest to the session — whose stub fleet-session.sh logs the line it got, so the
saved paths are checked on disk. A Drop area from the picker takes a dropped file and pasted words; a drag brings Documents
› baskets forward and lets it go; the 📎's ▾ attaches the basket. No real session is ever asked."""
import json
import os
import shutil
import stat
import subprocess
import threading

import pytest

import server

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")
STUB = """#!/usr/bin/env bash
case "$1" in
  send) printf '%s\\x1f' "$@" >> "$STUB_SENT"; printf '\\n' >> "$STUB_SENT"; exit 0 ;;
  list) printf 'alpha: busy, pid 4242424, context 10 %%\\n' ;;
  read) exit 0 ;;
  *) exit 2 ;;
esac
"""


@pytest.fixture
def desk(tmp_path, monkeypatch):
    script = tmp_path / "fs.sh"
    script.write_text(STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    sent = tmp_path / "sent.log"
    sent.write_text("")
    monkeypatch.setenv("STUB_SENT", str(sent))
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (tmp_path / "alpha").mkdir()
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| alpha | P1 | — | `~/alpha` | x | w | code | active | n |\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        brain="fleet", fleet_session=str(script), remote_session=str(script))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.transcript_for = lambda pid: None   # the stub's "alpha" is live, with no transcript to read
    app.session_record = lambda pid: {"status": "busy", "sessionId": "alpha"}   # CFG-1705: its lines are mail in its outbox
    from test_mailbox_server import Drainer
    drainer = Drainer(tmp_path)   # the fake session: the real hook drains the outbox (the line then shows as his message)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "sent": sent, "state": cfg.state_dir, "tmp": tmp_path}
    drainer.stop()
    httpd.shutdown()


def _paths(line):
    line = line.rsplit(" [AFOS view: ", 1)[0]   # his view goes last, after the paths (CFG-1441, aos/uictx.py)
    inner = line.split("[attached: ", 1)[1].rstrip("]")
    return [p.strip().strip("`") for p in inner.split(", ")]


def test_attach_by_drop_paste_and_dialog_send_and_baskets_in_a_real_chrome(desk):
    r = subprocess.run(["node", os.path.join(HERE, "attach.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=180)
    assert r.returncode == 0, r.stderr[-2500:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps({k: v for k, v in out.items() if k != "sends"}, indent=1))
    from test_mailbox_server import outbox_texts
    sent = outbox_texts(desk["tmp"], "alpha")   # CFG-1705: what the session got is its outbox, nothing is typed
    assert desk["sent"].read_text() == "", "nothing typed"
    print(sent)
    assert out["errors"] == [], out["errors"]
    # the bar: 📎 split left of the mic split, Send last; the hints row is gone (UN-118)
    assert out["bar"] == ["chat-in", "attsplit", "micsplit", "Send"] and out["hints"] is False, out["bar"]
    # three chips, × removed the third; Send took the words and two files, then the chips went
    assert [c["name"] for c in out["chips3"]][:1] == ["note.txt"] and out["chips3"][1]["name"].startswith("pasted-")
    assert out["chips3"][2]["name"] == "drop-me.md" and [c["name"] for c in out["chips2"]] == [c["name"] for c in out["chips3"][:2]]
    assert out["afterSend"] == []
    first = sent[0]
    assert first.startswith("hello there [attached: `"), first
    assert first.endswith("· typed in the chat · chat tab alpha]") and "] [AFOS view: desktop " in first, first   # CFG-1441: the view last
    note, shot = _paths(first)
    root = os.path.realpath(os.path.join(desk["state"], "attachments"))
    assert note.startswith(root + os.sep) and open(note).read() == "hello from a drop"
    assert shot.startswith(root + os.sep) and open(shot, "rb").read().startswith(b"\x89PNG") and os.path.basename(shot).split("-", 1)[1].startswith("pasted-")
    assert "drop-me" not in first
    # the Drop area: empty-state words, its basket's name in the header, a dropped file and pasted words in it
    assert "Drop files" in out["dropEmpty"] and "Basket 1" in out["dropHead"], (out["dropEmpty"], out["dropHead"])
    assert out["basketItems"] == ["in-basket.txt", "remember the milk"], out["basketItems"]
    # Documents › baskets came forward during the drag — a new basket and Basket 1 as targets — and went again
    assert out["overlay"] and out["overlay"]["lit"] == "baskets" and "new" in out["overlay"]["targets"] and len(out["overlay"]["targets"]) == 2, out["overlay"]
    assert out["overlayAfter"] is False and out["tabAfter"] == out["tabBefore"]
    # the 📎's ▾: the basket attached as two chips and sent along
    assert out["menu"] == ["Basket 1 · 2 items"] and [c["name"] for c in out["basketChips"]] == ["in-basket.txt", "remember the milk"]
    second = sent[1]
    f, snippet = _paths(second)
    assert second.startswith("use the basket [attached: ") and open(f).read() == "basket file" and open(snippet).read() == "remember the milk"
    # the log shows the sent line as its words with chips (a saved file without its id prefix), not the raw paths
    assert any(m["text"] == "use the basket" and m["chips"] == ["in-basket.txt", "snippet.txt"] for m in out["log"]), out["log"]
    # what the page posted: refs, never a path
    assert all("path" not in json.dumps(s["body"].get("files", [])) for s in out["sends"]), out["sends"]
