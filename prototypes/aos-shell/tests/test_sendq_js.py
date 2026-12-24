"""static/sendq.js (CFG-1366: the queue of sent lines above the input box) is tested with node's own runner; this wrapper runs
it inside the pytest suite so one command covers both sides. CFG-1375: the queue's font is one step larger (13px, chat body is
14px) — since CFG-1405 the input box's size in chat mode, 13px in the console — and the input empties the moment the entry
appears."""
import os
import re
import shutil
import subprocess

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)


def test_the_send_queue_module_tests_pass_under_node():
    node = shutil.which("node")
    if not node:
        pytest.skip("node is not installed here")
    r = subprocess.run([node, "--test", os.path.join(HERE, "sendq.test.mjs")], capture_output=True, text=True, timeout=120)
    passed = re.search(r"^# pass (\d+)", r.stdout, re.M)
    failed = re.search(r"^# fail (\d+)", r.stdout, re.M)
    print(f"node --test sendq.test.mjs: exit {r.returncode}, pass {passed and passed.group(1)}, fail {failed and failed.group(1)}")
    assert r.returncode == 0, r.stdout[-4000:] + r.stderr[-2000:]
    assert passed and int(passed.group(1)) >= 7 and failed and failed.group(1) == "0"


def test_sendq_font_is_the_input_boxs_in_chat_and_13px_in_the_console():
    """CFG-1375 made the queue 13px; CFG-1405 (the DEV 2026-12-09: "should be same color and size in chat mode as the input
    box itself") gives it the input box's size in chat mode — inherited from the chat both share; tests/test_homequeue_chrome.py
    measures the two equal — and the console view keeps CFG-1375's 13px (the DEV named only its colour and background there)."""
    css = open(os.path.join(ROOT, "static", "style.css")).read()
    chat = re.search(r"\.chat\s+\.sendq\s*\{[^}]*font-size:\s*([a-z0-9.]+)", css)
    con = re.search(r"\.chat\s+\.sendq\.con\s*\{[^}]*font-size:\s*(\d+(?:\.\d+)?)px", css)
    assert chat and con, "no font-size found on .chat .sendq / .chat .sendq.con"
    print(f"sendq font-size: chat {chat.group(1)}, console {con.group(1)}px")
    assert chat.group(1) == "inherit", f"expected the input box's (inherit), got {chat.group(1)}"
    assert float(con.group(1)) == 13, f"expected 13px in the console, got {con.group(1)}px"


def test_the_page_marks_a_timed_out_send_unknown_and_settles_it_from_the_view():
    """CFG-1379: deliver() takes the server's `why: "timeout"` as SendQ.unknown — before the refuse branch, so a timeout is
    never shown as refused — and every place that confirms the queue against the transcript (the chat's fillLog, a pane's log)
    also settles it from the view's `sends` (the driver's late verdict)."""
    app = open(os.path.join(ROOT, "static", "app.js")).read()
    body = re.search(r"async function deliver\(p, id, text, files\)\s*\{(.*?)^}", app, re.M | re.S)
    assert body, "deliver() not found"
    body = body.group(1)
    unknown, refuse = body.find("SendQ.unknown("), body.find("SendQ.refuse(")
    assert 'r.why === "timeout"' in body, "deliver() does not know the timeout answer"
    assert 0 < unknown < refuse, f"SendQ.unknown ({unknown}) must be decided before the refuse branch ({refuse})"
    fill = re.search(r"^function fillLog\(log\)\s*\{(.*?)^}", app, re.M | re.S)
    assert fill and "SendQ.settle(" in fill.group(1), "fillLog confirms the queue but never settles it"
    panes = open(os.path.join(ROOT, "static", "panes-ui.js")).read()
    assert "SendQ.settle(" in panes, "a pane's log confirms the queue but never settles it"
    print("app.js deliver(): unknown before refuse; fillLog and panes-ui.js settle from the view")


def test_deliver_posts_the_pages_send_id_and_hands_the_servers_label_to_the_queue():
    """CFG-1705 S1: every POST carries the entry's page-minted id (`send: mine.sid`) — the server dedupes by it — and a queued /
    unknown answer's `label` (the server's words for what the line waits on) reaches the queue entry."""
    app = open(os.path.join(ROOT, "static", "app.js")).read()
    body = re.search(r"async function deliver\(p, id, text, files\)\s*\{(.*?)^}", app, re.M | re.S)
    assert body, "deliver() not found"
    body = body.group(1)
    assert re.search(r"send:\s*mine\.sid", body), "deliver() does not POST the entry's page-minted id as `send`"
    assert "SendQ.unknown(q, id, r.send, r.sent || text, r.label)" in body, "a timeout answer's label is dropped"
    assert "SendQ.queued(q, id, r.send, r.sent || text, r.why, r.hold, r.label)" in body, "a queued/held answer's label is dropped"
    print("app.js deliver(): posts send: mine.sid; passes r.label to SendQ.unknown / SendQ.queued")


def test_goSend_clears_input_immediately():
    """CFG-1375: the input empties the moment the queue entry appears — send() calls clearSent before deliver()."""
    app = open(os.path.join(ROOT, "static", "app.js")).read()
    # In send(): clearSent is called after renderSendQ, before deliver
    # Find the send function and verify clearSent appears before deliver
    send_fn = re.search(r"async function send\(text\)\s*\{(.*?)^}", app, re.M | re.S)
    assert send_fn, "send() function not found"
    body = send_fn.group(1)
    clear_pos = body.find("clearSent(")
    deliver_pos = body.find("return deliver(")
    assert clear_pos > 0 and deliver_pos > 0, "clearSent or deliver not found in send()"
    assert clear_pos < deliver_pos, f"clearSent ({clear_pos}) must come before deliver ({deliver_pos})"
    # goSend no longer calls clearSent in a then() callback
    gosend_fn = re.search(r"function goSend\(.*?\)\s*\{(.*?)^}", app, re.M | re.S)
    assert gosend_fn, "goSend() not found"
    assert "clearSent" not in gosend_fn.group(1), "goSend must not call clearSent — send() does it synchronously now"
