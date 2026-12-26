"""CFG-1442 + CFG-1441 in a real headless Chrome, offline (tests/websend.check.mjs). A test server with the Coordinator and one
session, waity, and one docked browser window in the server's mirror (as the paired extension would report it); the fleet
client is a stub, so nothing is typed anywhere.
CFG-1442 (the user 2026-12-10, verbatim: "on any web tabs, the message queue is overlapped by the browser and the mesages dont
disappear from the inputbox. so the sent messages should disappear immediately and go into the queue of the coordinator (i think
they do trhat) do NOT make the queue visible on browser tabs. the overlap is a feature, the queue can be seen on the coordinator
anyways, and the websites need the vertical space." + "also the send button should be disabled gray while a message is still
being moved from the inputbox to the message queue even if it normally is (should be) only milliseconds"): below the docked
browser a line leaves the input box at once and waits in the Coordinator's queue, which the browser tab does not draw; Send
and Enter are off until the line is in the queue; a refusal says in a toast where the line waits; an entry the transcript
never shows turns "not confirmed" with × and "send again" (static/sendq.js stale).
CFG-1441: each line's POST carries the page's view (`ui`); the session gets "[AFOS view: …]" at the end of the line (the
server's, aos/uictx.py); the queue matches that whole line, and the chat draws his words only."""
import json
import os
import subprocess
import threading

import pytest

import server
from test_dialog_round import FS_STUB
from test_night_server import _exe
from test_qcard_chrome import CHROME, HERE

pytestmark = pytest.mark.skipif(not os.path.exists(CHROME), reason="full Chrome needed")


@pytest.fixture
def desk(tmp_path, monkeypatch):
    for k in ("CARE_FILE", "CARE_AFK_FILE", "LOOP_STATE_DIR", "LOOP_STATUS_FILE", "CONTEXT_BUDGET_DIR", "GPI_STATE",
              "AFD_URL", "AFD_TOKEN", "CARE_DEFAULT_THRESHOLD"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("STUB", str(tmp_path))
    # CFG-1768: `nudge … --line <text>` types his line as the free session's prompt. The stub keeps the typed lines aside ($STUB/typed-lines);
    # websend.check.mjs writes them into the Coordinator's transcript at its "arrival" step, as Claude Code records a typed prompt —
    # held back so the drawn queue can be observed first (the console records it at once). The bare word (an older caller) is just taken.
    nudge_case = "  nudge) if [ \"$5\" = --line ]; then echo \"$6\" >> \"$STUB/typed-lines\"; echo \"typed the line into pid 11\"; else echo ok; fi ;;\n  send|start) echo ok ;;"
    fs = _exe(tmp_path / "fs.sh", FS_STUB.replace("  send|start) echo ok ;;", nudge_case))
    (tmp_path / "cfg-agent-fleet.jsonl").write_text("")   # the Coordinator's transcript the typed lines land in
    (tmp_path / "list.txt").write_text("cfg-agent-fleet: idle, pid 11, context 40 %\nwaity: idle, pid 14, context 30 %\n")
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
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0, brain="fleet",
                        fleet_session=str(fs), remote_session=str(fs))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    app.session_record = lambda pid: {"status": "idle", "sessionId": {11: cfg.coordinator, 14: "waity"}.get(pid, f"s-{pid}")}   # never the host's /proc
    app.transcript_for = lambda pid: str(tmp_path / "cfg-agent-fleet.jsonl") if pid == 11 else None   # CFG-1768: the Coordinator's rows, none for waity
    app.home = lambda: {"automation": {"connected": False, "note": "not here"}, "devices": []}   # no LAN probe
    app.dock.event({"event": "dock.tabs", "current": 10,
                    "windows": [{"id": 10, "tabs": [{"id": 101, "url": "https://example.org/form", "title": "A form", "active": True}]}]})
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    open(os.path.join(cfg.state_dir, "onboarded"), "w").close()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "coord": cfg.coordinator, "tmp": tmp_path}
    httpd.shutdown()


def test_a_web_tab_line_leaves_the_box_at_once_waits_in_the_coordinators_queue_and_every_line_carries_the_view(desk):
    r = subprocess.run(["node", os.path.join(HERE, "websend.check.mjs"), desk["base"], desk["coord"], str(desk["tmp"])], capture_output=True, text=True, timeout=240)
    assert r.returncode == 0, r.stderr[-3000:]
    out = json.loads(r.stdout.strip().splitlines()[-1])
    print(json.dumps(out, indent=1)[:8000])
    assert out["errors"] == [], out["errors"]
    coord = desk["coord"]
    assert out["coord"] == coord

    # CFG-1442: out of the input box the moment Enter is pressed — the POST still out (1.5 s) — into the Coordinator's queue;
    # the browser tab draws no queue
    w = out["webAtOnce"]
    assert w["input"] == "" and w["draft"] == "" and w["posts"] == 1, w
    assert w["queue"] == [{"text": "fill the rest of this form", "state": "sending", "why": None}], w["queue"]
    assert w["shown"]["visible"] is False, w["shown"]
    assert out["webEnabled"]["disabled"] is False, out["webEnabled"]
    t = out["webTaken"]
    # CFG-1768: the free Coordinator gets the line typed as its prompt and the server says delivered → "sent"; the entry leaves the queue
    # once the Coordinator's transcript shows the line (the stub console here never writes one, so it stays, hidden on the web tab)
    assert t["queue"][0]["state"] == "sent" and t["shown"]["visible"] is False, t
    assert t["toast"].startswith("Sent to the Coordinator — about the page you are viewing"), t["toast"]
    assert t["body"]["text"] == "fill the rest of this form" and t["body"]["page"] == {"tab": 101}, t["body"]
    # Send off (grey) and Enter ignored while the line is on its way into the queue; one entry, one POST
    m, d = out["moving"], out["moved"]
    assert m["btn"]["disabled"] is True and m["input"] == "only once please", m   # still moving: in the box until it is in the queue
    assert m["btn"]["color"] != out["webEnabled"]["color"] or m["btn"]["bg"] != out["webEnabled"]["bg"], (m, out["webEnabled"])
    assert d["entries"] == 1 and d["posts"] == 1 and d["btn"]["disabled"] is False and d["input"] == "", d
    # refused below the browser: the input stays empty, the toast says the line waits in the Coordinator's tab
    f = out["webRefused"]
    assert f["input"] == "" and f["queue"] == [{"text": "a refused one", "state": "refused", "why": "waits for your answer"}], f
    assert "Coordinator's tab" in f["toast"] and "send again" in f["toast"], f["toast"]

    # on the Coordinator's tab: the queue is drawn — his words only, never the view line — and goes once the lines arrive
    q = out["coordQueue"]
    assert q["tab"] == coord and q["visible"] is True, q
    assert {i["text"] for i in q["items"]} >= {"fill the rest of this form", "only once please", "a refused one"}, q["items"]
    assert not any("[AFOS" in (i["text"] or "") for i in q["items"]), q["items"]
    # CFG-1441 B3 (the user: "Name them"): the browser by the page it shows — its host, then its title
    assert all(s.endswith("]") and "[AFOS view: desktop Mixed · typed in the chat · chat tab browser example.org: A form" in s for s in out["sentLines"]), out["sentLines"]
    # CFG-1768: the free Coordinator got both lines TYPED as its prompts (the driver's `--line`, the stub's transcript rows) — no outbox
    # file, nothing for its hook to inject as hook text
    assert not [f for f in (out["outbox"] or []) if f.endswith(".json")], out["outbox"]
    calls = [l.rstrip("\x1f").split("\x1f") for l in (desk["tmp"] / "calls.log").read_text().splitlines()] if (desk["tmp"] / "calls.log").exists() else []
    typed = [c[5].split(" [AFOS")[0] for c in calls if c[:2] == ["nudge", coord] and len(c) > 5 and c[4] == "--line"]   # his words before the page and view tails
    assert typed[:2] == ["fill the rest of this form", "only once please"], (typed, calls)
    assert [i["text"] for i in out["coordArrived"]["items"]] == ["a refused one"], out["coordArrived"]
    assert "fill the rest of this form" in out["logLines"] and not any("[AFOS" in x for x in out["logLines"]), out["logLines"]

    # an entry its transcript never shows: "sending…" until the idle minutes passed, then "not confirmed" with × and send again
    b = [i for i in out["staleBefore"]["items"] if i["text"] == "lost on its way"]
    a = [i for i in out["staleAfter"]["items"] if i["text"] == "lost on its way"]
    assert b == [{"text": "lost on its way", "state": "sending…", "again": False, "x": False}], out["staleBefore"]
    assert a == [{"text": "lost on its way", "state": "not confirmed", "again": True, "x": True}], out["staleAfter"]

    # CFG-1441: the page's view rides with every line — from the Coordinator's tab, and from a session's
    c = out["coordBody"]
    assert c["text"] == "what is this" and c["ui"] == {"typed": "the chat", "chat": f"Home ({coord})", "panes": [], "widget": "Projects"}, c
    s = out["sessionBody"]
    assert s["text"] == "close this tab" and s["ui"]["typed"] == "the chat" and s["ui"]["chat"] == "waity" and s["ui"]["panes"] == [], s
    assert out["sessionSent"] and out["sessionSent"][-1].startswith("close this tab [AFOS view: desktop Mixed · typed in the chat · chat tab waity"), out["sessionSent"]

    # a persona chat has no queue: the line stays in its box (Send grey) until she took it, then the box is empty — CFG-1375
    # had left it there for good (its clear went with goSend's)
    pm, ps = out["personaMoving"], out["personaSent"]
    assert pm["btn"]["disabled"] is True and pm["input"] == "hello companion", pm
    assert ps["posted"] == [{"text": "hello companion"}] and ps["input"] == "" and ps["draft"] == "" and ps["btn"]["disabled"] is False, ps

    # CFG-1751 (Q-1751-ROUTE, the user 2026-12-24: "Caretaker when care is on"): care on and its caretaker (waity) live — the
    # web-tab line goes into the caretaker's queue with the page it is about, never the Coordinator's; the toast names waity
    assert out["careFs"] == {"care": "waity", "live": True, "to": {"to": "waity", "caretaker": True}}, out["careFs"]
    on = out["careOn"]
    assert on["input"] == "" and on["chats"] == [] and on["coordQ"] == [], on
    assert on["sends"] == [{"text": "caretaker please look", "page": {"tab": 101}}], on["sends"]
    assert len(on["caretakerQ"]) == 1 and on["caretakerQ"][0]["state"] in ("unknown", "sent"), on["caretakerQ"]
    assert "https://example.org/form" in (on["caretakerQ"][0]["sent"] or ""), on["caretakerQ"]   # the page reaches the caretaker too
    assert on["shown"]["visible"] is False, on["shown"]   # CFG-1442 kept: no queue drawn on the web tab
    assert on["toast"].startswith("Sent to the caretaker waity — about the page you are viewing"), on["toast"]
    assert "Coordinator" not in on["toast"], on["toast"]
    rf = out["careRefused"]
    assert rf["input"] == "" and rf["caretakerQ"] == [{"state": "refused", "sent": None}] and rf["chats"] == [], rf
    assert "waity's tab" in rf["toast"] and "send again" in rf["toast"] and "Coordinator" not in rf["toast"], rf["toast"]
    # the box's placeholder names where the line will go, and follows care switching on and off without a click
    page_ph = "what to do on this page — fill the form, find, compare …"
    assert out["phOn"] == f"Tell waity {page_ph}", out["phOn"]
    for k in ("phBefore", "phOff", "phGone"):
        assert out[k].startswith("Tell ") and out[k].endswith(page_ph) and "waity" not in out[k], (k, out[k])
    assert out["phBefore"] == out["phOff"] == out["phGone"], (out["phBefore"], out["phOff"], out["phGone"])
    # care off, or its caretaker not live: the Coordinator, as before
    for k in ("careOff", "careGone"):
        x = out[k]
        assert x["sends"] == [] and len(x["chats"]) == 1 and x["caretakerQ"] == [] and len(x["coordQ"]) == 1, (k, x)
        assert x["toast"].startswith("Sent to the Coordinator — about the page you are viewing"), (k, x["toast"])
