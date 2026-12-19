"""CFG-1591 (the user 2026-12-18: "alrady sent messages get stuck in the queue showing as not confirmed even after a turn between
happened"). Real rows (tests/fixtures/cfg1591_midturn_line.jsonl, his words and page titles replaced, every field kept): a
line typed into a session mid-turn is queued by Claude Code — `queue-operation` enqueue — and its `attachment`
{type: queued_command} row is written only when the turn absorbs it, minutes later (here 4 min 45 s), though its timestamp is
the send's. Over a gap like that the session can sit outside busy (a question round), so the queue's CFG-1442 idle clock marks
the line "not confirmed"; when the row then arrives the line must leave the queue — before this fix a "not confirmed" line
stayed for good, as a real refusal does.

The test drives the server's own readers (aos/transcript.py conversation, aos/ccconsole.py console_view) on the file as it
was before and after the absorption, and the page's queue (static/sendq.js) under node with what they return."""
import json
import os
import shutil
import subprocess

import pytest

from aos import ccconsole, transcript

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
FIXTURE = os.path.join(HERE, "fixtures", "cfg1591_midturn_line.jsonl")
WORDS = "please move the menus in front of the docked window, the way the settings one already does it."

DRIVE = r"""
const Q = require(process.argv[1]);
const d = JSON.parse(require("fs").readFileSync(0, "utf8"));
const MIN = 60000, t0 = 1_000_000;
let q = [];
const it = Q.add(q, d.words, d.before);   // he sends his words; the server answers the whole line it typed (view line and all)
Q.took(q, it.id, d.sent);
const look = (seen, t, busy) => { q = Q.stale(Q.confirm(q, seen), t, busy); };
look(d.before, t0, true);   // mid-turn: Claude Code holds the line, no row yet
look(d.before, t0 + 1 * MIN, false);   // the session out of busy (a question round) while the row is still unwritten
look(d.before, t0 + 4 * MIN, false);
const mid = q.map((x) => [x.state, x.why]);
look(d.after, t0 + 5 * MIN, true);   // the turn absorbed it: the attachment row is in the transcript
console.log(JSON.stringify({ mid, after: q.map((x) => [x.state, x.why]) }));
"""


def _user_texts(path):
    chat = [m["text"] for m in transcript.conversation(path, limit=400) if m.get("role") == "user"]
    con = [m["text"] for m in ccconsole.console_view(path, limit=400) if m.get("kind") == "user"]
    return chat, con


@pytest.fixture
def transcripts(tmp_path):
    rows = open(FIXTURE, encoding="utf-8").read().splitlines()
    before, after = tmp_path / "before.jsonl", tmp_path / "after.jsonl"
    before.write_text("\n".join(rows[:2]) + "\n", encoding="utf-8")   # the two enqueues: what the file held mid-turn
    after.write_text("\n".join(rows) + "\n", encoding="utf-8")   # + the removes and the attachment rows, written at absorption
    return str(before), str(after), json.loads(rows[4])["attachment"]["prompt"]


def test_the_servers_readers_show_the_absorbed_line_only_once_its_row_is_written(transcripts):
    before, after, prompt = transcripts
    for view, b, a in zip(("chat", "console"), _user_texts(before), _user_texts(after)):
        print(f"{view}: before {len(b)} user lines, after {len(a)}")
        assert b == [], f"{view}: the queued line shows before Claude Code wrote its row: {b}"
        assert a == [prompt], f"{view}: expected the absorbed line once, got {a}"


@pytest.mark.parametrize("view", ["chat", "console"])
def test_a_line_marked_not_confirmed_leaves_the_queue_once_the_transcript_shows_it(transcripts, view):
    node = shutil.which("node")
    if not node:
        pytest.skip("node is not installed here")
    before, after, prompt = transcripts
    pick = 0 if view == "chat" else 1
    data = {"words": WORDS, "sent": " ".join(prompt.split()), "before": _user_texts(before)[pick], "after": _user_texts(after)[pick]}
    r = subprocess.run([node, "-e", DRIVE, os.path.join(ROOT, "static", "sendq.js")], input=json.dumps(data),
                       capture_output=True, text=True, timeout=60)
    assert r.returncode == 0, r.stderr
    out = json.loads(r.stdout)
    print(f"{view}: queue mid-gap {out['mid']}, after the row {out['after']}")
    assert out["mid"] == [["refused", "not confirmed"]], "the idle clock should have marked it while the row was unwritten"
    assert out["after"] == [], f"{view}: the delivered line is stuck in the queue: {out['after']}"
