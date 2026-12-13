"""CFG-1283 (UN-052) in a real headless Chrome, offline: a test server whose "waity" session carries the 4-question
AskUserQuestion of test_dialog_round.ROUND in its transcript (a file under tmp_path; no real session, no screen read). Measured
by tests/qcard.check.mjs: the ? badges, the one card with every question, descriptions and the preview box, the growing text
field, "Send answers" greyed until complete, the POST body, the refusal shown, the draft surviving a refresh."""
import json
import os
import shutil
import subprocess
import threading

import pytest

import server
from test_dialog_round import FS_STUB, PREVIEW, ROUND, _tool_use, hold_slot, write_round

# CFG-1322: an earlier round of the same session, answered at the console (Claude Code 2.1.280's result rows) — shown as a summary
OLD = {"id": "toolu_old", "questions": [{"question": "Q-OLD — ship the first slice today?", "header": "Old", "multiSelect": False,
                                           "options": [{"label": "Yes"}, {"label": "No"}]},
                                          {"question": "Q-OLD-2 — and the second?", "header": "", "multiSelect": True, "options": [{"label": "a"}, {"label": "b"}]}]}
OLD_ROWS = [_tool_use(OLD), {"type": "user", "timestamp": "2026-12-06T09:00:00Z", "message": {"content": [
    {"type": "tool_result", "tool_use_id": "toolu_old", "content": 'Your questions have been answered: "Q-OLD — ship the first slice today?"="Yes"'}]},
    "toolUseResult": {"questions": OLD["questions"], "answers": {"Q-OLD — ship the first slice today?": "Yes"}, "annotations": {}}}]
from test_night_server import _exe

HERE = os.path.dirname(os.path.abspath(__file__))
CHROME = os.path.expanduser("~/.cache/ms-playwright/chromium-1200/chrome-linux64/chrome")
pytestmark = pytest.mark.skipif(not (shutil.which("node") and os.path.exists(CHROME)), reason="node + full Chrome needed")


@pytest.fixture
def desk(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE",
              "AFD_URL", "AFD_TOKEN", "CARE_DEFAULT_THRESHOLD"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    fs = _exe(tmp_path / "fs.sh", FS_STUB)
    (tmp_path / "list.txt").write_text("cfg-agent-fleet: idle, pid 11, context 40 %\nwaity: busy, pid 14, context 30 %\n")
    fleet = tmp_path / "fleet"
    for d in ("cross-project", "setup/config", "global/foundation"):
        (fleet / d).mkdir(parents=True)
    (fleet / "global" / "foundation" / "user-profile.md").write_text("# User Profile — Test User\n\n**Test User** — tester\n")
    (fleet / "cross-project" / "contacts.md").write_text("## Personal\n")
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| cfg-agent-fleet | P0 | — | `~/c` | x | w | code | active | n |\n"
        "| waity | P1 | — | `~/w` | x | w | code | active | n |\n")
    for d in ("c", "w"):
        (tmp_path / d).mkdir()
    tr = tmp_path / "waity.jsonl"
    write_round(tr, before=OLD_ROWS)
    hold_slot(tmp_path, "waity", ROUND)   # CFG-1503: the answerable card is the one the session's hook holds for AFOS
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.session_record = lambda pid: {"status": "idle", "sessionId": f"s-{pid}"}   # never the host's /proc
    app.transcript_for = lambda pid: str(tr) if pid == 14 else None
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path}
    httpd.shutdown()


def test_the_question_card_in_chrome(desk):
    r = subprocess.run(["node", os.path.join(HERE, "qcard.check.mjs"), desk["base"]], capture_output=True, text=True, timeout=240)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:6000])
    assert out["errors"] == [], out["errors"]
    # Q-1283-SIGNAL: the ? on the waiting session's tile and tab, not on the idle Coordinator's
    assert out["tileBadge"] == {"text": "?", "title": "waity asks you a question — answer it in the card above the input box, or open its tab"}, out["tileBadge"]
    assert out["coordBadge"] is False and out["tabBadge"] == "?"
    # CFG-1329: the same round was pinned in the Coordinator's tab, titled with its project; in its own tab it is in the log only
    assert out["pinnedInCoord"] == {"qid": "toolu_round4", "title": "waity asks"}, out["pinnedInCoord"]
    # Q-1283-LAYOUT: one card, every question a block, one Send answers; nothing says "console"
    c = out["card"]
    assert c["pinnedHere"] is False and c["allCards"] == 1, "its own tab shows the round once, in the log"
    assert c["qid"] == "toolu_round4" and c["consoleOnly"] is False and "waity asks 4 questions" in c["head"], c["head"]
    assert [b["header"] for b in c["blocks"]] == ["Layout", "Detail", "Preview", "Signal"]
    assert [b["kind"] for b in c["blocks"]] == [["radio"], ["checkbox"], ["radio"], ["radio"]], "a multiSelect has boxes, the others one pick"
    assert c["blocks"][0]["opts"] == ["One card (Recommended)", "One card per question", "Console only"]
    assert c["blocks"][0]["text"] == ROUND["questions"][0]["question"]
    # Q-1283-DETAIL: every description under its label, smaller; the preview closed until hovered
    assert all(len(b["descs"]) == len(b["opts"]) and b["descSmaller"] for b in c["blocks"]), c["blocks"]
    assert all(b["preview"] is False for b in c["blocks"]) and all(b["other"] == "or write your own answer…" for b in c["blocks"])
    assert c["send"] == {"text": "Send answers", "disabled": True}
    # CFG-1322 (Q-1322-DECLINE, the DEV "Both, as in Claude Code"): Decline and Chat about this at the bottom, the chat field folded
    assert c["foot"] == {"decline": "Decline", "chat": "Chat about this", "chatHidden": True, "hint": "answer what you can — a blank one goes as no answer"}, c["foot"]
    assert c["inView"], f"the card is not in the log's view after opening the tab: {c}"
    assert out["previewHover"]["shown"] and out["previewHover"]["text"] == PREVIEW and out["previewHover"]["beside"] and out["previewHover"]["mono"], out["previewHover"]
    assert out["previewLeft"]["shown"] is False, out["previewLeft"]
    assert out["previewSelected"]["shown"] and out["previewSelected"]["text"] == PREVIEW, "a selected option keeps its preview open"
    # Q-1322-SKIP (the DEV "Send what's answered"): Send works once one question has an answer and says how many; plain with all
    assert out["sendAfterQ3"] == {"disabled": False, "text": "Send what's answered (1 of 4)"}, out["sendAfterQ3"]
    assert out["sendAfterQ123"] == {"disabled": False, "text": "Send what's answered (3 of 4)"}, out["sendAfterQ123"]
    assert out["sendAfterAll"] == {"disabled": False, "text": "Send answers"}, out["sendAfterAll"]
    # CFG-1322: the earlier round's summary stands in the chat above the card — header → answer, the blank one 'no answer'
    assert out["summary"] == {"outcome": "answered", "title": "Answered", "lines": [["Old", "Yes"], ["Q-OLD-2 — and the second?", "no answer"]], "beforeCard": True}, out["summary"]
    # "Chat about this": the field opens focused, its send waits for a line, posts {chat}, a refusal keeps the card and the picks
    assert out["chatBox"] == {"shown": True, "focused": True, "sendDisabled": True, "sendText": "Send to waity"}, out["chatBox"]
    assert out["chatTyped"] is False and out["chatRefused"]["card"] and out["chatRefused"]["picksKept"] == 4 and out["chatRefused"]["err"].startswith("Not sent:"), out["chatRefused"]
    assert out["chatCancelled"] is True
    # Q-1283-OTHER: the field grew with the text and shows all of it; a text on a single-select dims its options
    g = out["otherGrows"]
    assert g["h1"] > g["h0"] + 10 and g["noScrollbar"], g
    assert out["texted"] == [False, False, False, True], out["texted"]
    # the refresh keeps the draft and the cursor
    a = out["afterRefresh"]
    assert a == {"focused": True, "cursorAtEnd": True, "textKept": True, "cards": 1, "picks": ["Layout:1", "Detail:1", "Detail:2", "Preview:1"]}, a
    # the driver's refusal on the card, the button back; then sent
    assert out["refused"]["err"] == "Not sent: pid 14's screen asks 'X', not the pinned 'Y' — nothing typed" and out["refused"]["send"] is False, out["refused"]
    assert out["sent"]["send"] == "Sent" and out["sent"]["disabled"] and out["sent"]["toast"] == "Answers sent" and out["sent"]["err"] is False, out["sent"]
    # the POSTs: the round's id, one answer per question, picks sorted, the text as typed (collapsed server-side); the chat line in between
    assert len(out["posted"]) == 3 and out["posted"][0] == out["posted"][2]
    assert out["posted"][1] == {"id": "toolu_round4", "chat": "what do you mean by layout?"}, out["posted"][1]
    p = out["posted"][0]
    assert p["id"] == "toolu_round4" and [x["picks"] for x in p["answers"]] == [[1], [1, 2], [1], []], p
    assert p["answers"][3]["text"].startswith("beside the tab, please") and all(x["text"] == "" for x in p["answers"][:3]), p
