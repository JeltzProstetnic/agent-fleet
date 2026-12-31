"""CFG-1283 (UN-052): the question card reads the AskUserQuestion from the session's TRANSCRIPT, not its screen.

The DEV 2026-12-04: "i keep getting messwages in the afos chat saying the question cannot be asked in the chat and i need to
answer in the console" — the screen parse refused every multi-question call and every long text. The open tool_use carries
every question, header, option (label, description, preview) and multiSelect; the card shows all of them, one "Send
answers" sends the round through the driver (`answer` for one question, `answer-all` for several), every answer pinned to
its question's text. The screen path stays for permission dialogs. Nothing here reaches a real session: the driver is a
stub that logs its argv."""
import json
import os
import stat
import subprocess
import sys
import threading
import time
import urllib.request
from pathlib import Path

import pytest

import server
from aos import askslot, dialog
from aos.dialog import LAST_RESORT_ASK, DialogClient, ask_open, chat_args, decline_args, round_args

PREVIEW = "┌ layout ┐\n│ [x] a  │\n└────────┘"
# CFG-1390: a research project's question shape — ~1,500 characters over several paragraphs (the driver's own fixture)
REPO = Path(__file__).resolve().parents[3]
RS_LIB = REPO / "setup" / "scripts" / "lib-rs-screen.py"
LONGQ = (REPO / "setup" / "tests" / "fixtures" / "cfg1023" / "28-long-question-synthetic.txt").read_text(encoding="utf-8")
LONG_ASK = {"id": "toolu_long", "questions": [{"question": LONGQ, "header": "Food", "multiSelect": False,
            "options": [{"label": "Centre-near and centre-far (Recommended)", "description": "The mask change only."},
                        {"label": "All four channels"}, {"label": "Old mapping first"}]}]}
ROUND = {"id": "toolu_round4", "questions": [
    {"question": "Q-LAYOUT — how should the questions of a round be shown?", "header": "Layout", "multiSelect": False,
     "options": [{"label": "One card (Recommended)", "description": "All questions stacked, one Send answers button."},
                 {"label": "One card per question", "description": "Each question its own card, answered one by one."},
                 {"label": "Console only", "description": "No card; the console keeps the question."}]},
    {"question": "Q-DETAIL — which option details are shown?", "header": "Detail", "multiSelect": True,
     "options": [{"label": "Descriptions", "description": "Under each label, smaller."},
                 {"label": "Previews", "description": "A box beside the options on hover or select."},
                 {"label": "Nothing extra", "description": "Labels only."}]},
    {"question": "Q-PREVIEW — the preview box, as the console shows it side by side?", "header": "Preview", "multiSelect": False,
     "options": [{"label": "Beside the options", "description": "Monospace box to the right.", "preview": PREVIEW},
                 {"label": "Below the options", "description": "Full width under the list."}]},
    {"question": "Q-SIGNAL — how does the session say it waits?", "header": "Signal", "multiSelect": False,
     "options": [{"label": "A ? badge", "description": "On the tab and the project tile until answered."},
                 {"label": "A toast", "description": "Once, when the question comes up."}]}]}


def _tool_use(ask):
    return {"type": "assistant", "message": {"content": [
        {"type": "tool_use", "id": ask["id"], "name": "AskUserQuestion", "input": {"questions": ask["questions"]}}]}}


def write_round(path, ask=ROUND, answered=False, before=()):
    lines = [{"type": "user", "message": {"content": "build it"}}, *before, _tool_use(ask)]
    if answered:
        lines.append({"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": ask["id"], "content": "ok"}]}})
    path.write_text("\n".join(json.dumps(l) for l in lines) + "\n")


# ---- ask_open: the open AskUserQuestion, every question of it ----
def test_ask_open_reads_every_question_option_description_preview_and_multiselect(tmp_path):
    t = tmp_path / "t.jsonl"
    write_round(t)
    a = ask_open(str(t))
    assert a["id"] == "toolu_round4" and len(a["questions"]) == 4
    q0, q1, q2 = a["questions"][0], a["questions"][1], a["questions"][2]
    assert q0["header"] == "Layout" and q0["multiSelect"] is False and q1["multiSelect"] is True
    assert [o["label"] for o in q0["options"]] == ["One card (Recommended)", "One card per question", "Console only"]
    assert q0["options"][0]["description"] == "All questions stacked, one Send answers button." and q0["options"][0]["preview"] is None
    assert q2["options"][0]["preview"] == PREVIEW


def test_ask_open_is_none_when_answered_absent_or_malformed(tmp_path):
    t = tmp_path / "t.jsonl"
    write_round(t, answered=True)
    assert ask_open(str(t)) is None
    assert ask_open(str(tmp_path / "missing.jsonl")) is None and ask_open(None) is None
    # a question without options (not what the tool allows) is left to the screen path, never shown as a card with nothing to pick
    write_round(t, ask={"id": "toolu_bare", "questions": [{"question": "Ship it?"}]})
    assert ask_open(str(t)) is None
    # an older answered round before the open one: the OPEN one is returned
    old = {"id": "toolu_old", "questions": [{"question": "Old?", "header": "Old", "options": [{"label": "a"}, {"label": "b"}]}]}
    write_round(t, before=[_tool_use(old), {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "toolu_old", "content": "a"}]}}])
    assert ask_open(str(t))["id"] == "toolu_round4"


def test_ask_open_normalises_missing_fields(tmp_path):
    t = tmp_path / "t.jsonl"
    write_round(t, ask={"id": "toolu_min", "questions": [{"question": "  Two   lines\nhere? ", "options": [{"label": " a "}, {"label": "b", "description": 7}, {"nolabel": 1}]}]})
    q = ask_open(str(t))["questions"][0]
    assert q["question"] == "Two lines here?" and q["header"] == "" and q["multiSelect"] is False
    assert q["options"] == [{"label": "a", "description": "", "preview": None}, {"label": "b", "description": "", "preview": None}]


# ---- round_args: the driver's argv for a whole round, pinned to each question ----
def test_round_args_one_question_uses_the_proven_answer_verb_with_its_pin():
    one = {"id": "x", "questions": ROUND["questions"][:1]}
    args, words = round_args(14, one, [{"picks": [2], "text": ""}])
    assert args == ["14", "answer", "2", "question", "Q-LAYOUT — how should the questions of a round be shown?",
                    "--last-resort", LAST_RESORT_ASK, "--ordered", words]   # CFG-1542 S6: keys only as a labelled last resort
    assert "One card per question" in words and "Q-LAYOUT" in words


def test_round_args_several_questions_use_answer_all_one_group_per_question():
    answers = [{"picks": [1], "text": ""}, {"picks": [1, 2], "text": "and tooltips"}, {"picks": [], "text": "side by side please"}, {"picks": [1], "text": ""}]
    args, words = round_args(14, ROUND, answers)
    assert args[:2] == ["14", "answer-all"]
    groups = " ".join(args[2:-4]).split("q ")[1:]
    assert len(groups) == 4
    assert args[2:6] == ["q", ROUND["questions"][0]["question"], "1", "q"]
    assert args[6:11] == [ROUND["questions"][1]["question"], "1 2", "text", "and tooltips", "q"]
    assert args[11:15] == [ROUND["questions"][2]["question"], "text", "side by side please", "q"]
    assert args[15:17] == [ROUND["questions"][3]["question"], "1"]
    assert args[-4:] == ["--last-resort", LAST_RESORT_ASK, "--ordered", words], "the last-resort label before the user's words (S6)"
    assert "Descriptions, Previews" in words and "side by side please" in words


def test_round_args_text_wins_over_a_pick_in_a_single_select_and_joins_it_in_a_multiselect():
    two = {"id": "x", "questions": ROUND["questions"][:2]}
    args, _ = round_args(14, two, [{"picks": [2], "text": "my own words"}, {"picks": [3], "text": "plus this"}])
    assert args[2:6] == ["q", two["questions"][0]["question"], "text", "my own words"], "single: the text, no pick"
    assert args[6:11] == ["q", two["questions"][1]["question"], "3", "text", "plus this"], "multi: the box and the text"


@pytest.mark.parametrize("answers,why", [
    ([{"picks": [1]}], "every question"),                                        # 4 questions, 1 answer
    ([{"picks": []}, {"picks": []}, {"picks": []}, {"picks": []}], "at least one"),   # nothing picked anywhere (one blank is a skip, Q-1322-SKIP)
    ([{"picks": [4]}, {"picks": [1]}, {"picks": [1]}, {"picks": [1]}], "question 1"),  # out of range
    ([{"picks": [1, 2]}, {"picks": [1]}, {"picks": [1]}, {"picks": [1]}], "one pick"),  # two picks on a single-select
    ([{"picks": [1]}, {"picks": [1]}, {"picks": [1]}, {"picks": [], "text": "2 words"}], "digit"),   # the driver's key rule
    ([{"picks": [1]}, {"picks": [1]}, {"picks": [1]}, {"picks": [], "text": "x" * 2001}], "2000"),
])
def test_round_args_refuses_incomplete_or_impossible_answers(answers, why):
    with pytest.raises(ValueError) as e:
        round_args(14, ROUND, answers)
    assert why in str(e.value), str(e.value)


def test_a_four_sentence_text_answer_goes_through_whole():
    """CFG-1390: the user's typed answers run to several sentences (~250–400 characters, live 2026-12-09 08:54); the 500-character cap
    gave way to the driver's 2000 (a sane bound for one typed answer)."""
    long = ("every chat tab stays a chat tab, so it gains an input box that is a duplicate of the primary chat input box, and AFOS knows "
            "in which input box I typed for context. So when I type into the chat tab of a separate Chrome widget, AFOS knows I am "
            "referring to that Chrome page that is open there. The same holds for a session tab pulled into the fourth column: its box "
            "talks to that session only, nothing else.")
    assert 380 <= len(long) <= 450 and dialog.TEXT_MAX == 2000
    args, words = round_args(14, {"id": "x", "questions": ROUND["questions"][:1]}, [{"picks": [], "text": long}])
    assert args[:4] == ["14", "answer", "text", long] and "text: " + long[:40] in words
    args, _ = round_args(14, {"id": "x", "questions": ROUND["questions"][:1]}, [{"picks": [], "text": "y" * 2000}])
    assert args[3] == "y" * 2000


# ---- CFG-1322: blank questions go as no answer (Q-1322-SKIP), the round can be declined or chatted about (Q-1322-DECLINE) ----
def test_round_args_sends_a_blank_question_as_skip_once_one_is_answered():
    answers = [{"picks": [], "text": ""}, {"picks": [1, 2]}, {"picks": [], "text": "  "}, {"picks": [2]}]
    args, words = round_args(14, ROUND, answers)
    assert args[2:5] == ["q", ROUND["questions"][0]["question"], "skip"], "a blank question is the driver's `skip` group (Tab onto the next)"
    assert args[5:9] == ["q", ROUND["questions"][1]["question"], "1 2", "q"] and args[10] == "skip"
    assert "no answer" in words and "Descriptions, Previews" in words
    with pytest.raises(ValueError) as e:
        round_args(14, ROUND, [{"picks": []}, {"picks": []}, {"picks": []}, {"picks": []}])
    assert "at least one" in str(e.value), "nothing answered is not a round to send (decline is)"
    one = {"id": "x", "questions": ROUND["questions"][:1]}
    with pytest.raises(ValueError):
        round_args(14, one, [{"picks": []}])


def test_decline_and_chat_args_pin_the_first_question():
    from aos.dialog import chat_args, decline_args
    args, words = decline_args(14, ROUND)
    assert args == ["14", "decline", "question", ROUND["questions"][0]["question"], "--last-resort", LAST_RESORT_ASK, "--ordered", words]
    assert "declined in aos-shell" in words
    args, words = chat_args(14, ROUND, "  what does  layout mean here? ")
    assert args == ["14", "chat-about", "question", ROUND["questions"][0]["question"], "--ordered", words], \
        "chat-about carries NO last-resort label: the driver presses no key for it (S6), it is the slot route or a refusal"
    assert "what does layout mean here?" in words
    with pytest.raises(ValueError):
        chat_args(14, ROUND, "   ")


def test_dialog_client_declines_and_chats_through_the_driver(tmp_path, monkeypatch):
    c = _client(tmp_path, monkeypatch)
    assert c.decline_round(14, ROUND) == (True, "") and calls(tmp_path)[-1][:2] == ["14", "decline"]
    assert c.chat_round(14, ROUND, "tell me more") == (True, "") and calls(tmp_path)[-1][:2] == ["14", "chat-about"]
    (tmp_path / "rc").write_text("3")
    ok, why = c.decline_round(14, ROUND)
    assert ok is False and "nothing typed" in why


def test_round_args_collapses_whitespace_in_pins_and_texts():
    ask = {"id": "x", "questions": [dict(ROUND["questions"][0], question="Q-A — spaced\n  out?")]}
    args, _ = round_args(14, ask, [{"picks": [], "text": "  two\nlines  "}])
    assert args[0:4] == ["14", "answer", "text", "two lines"] and args[4:6] == ["question", "Q-A — spaced out?"]


# ---- CFG-1390: a question of any length is pinned by its OPENING — the first PIN_LEN characters followed by … ----
# Live 2026-12-09 ~08:3x: the user's answer to a research project's ~1,500-character question was refused, "answer question is
# longer than 1000 characters" (the DEV: "long explanations on questions are usually a good thing. and in <that project> this
# is often needed"). The pin
# picks the RIGHT question, it does not hold all of it: the driver reads a pin ending in … as the opening the screen's question
# must start with, so a question that differs inside the opening is still refused.
def test_pin_is_the_whole_short_question_or_its_opening_with_an_ellipsis():
    assert dialog.pin("  Pick\n one? ") == "Pick one?", "a short question is its own pin, flattened"
    flat = dialog.norm(LONGQ)
    assert 1400 <= len(flat) <= 1600 and "\n" not in flat, "the fixture is a long research question's shape: ~1,500 characters, flattened"
    p = dialog.pin(LONGQ)
    assert p.endswith("…") and "\n" not in p and len(p) <= dialog.PIN_LEN + 1 <= 1000, p
    assert flat.startswith(p[:-1]) and len(p) >= dialog.PIN_LEN - 20, "the opening IS the question's first characters"
    assert dialog.pin("x" * dialog.PIN_LEN) == "x" * dialog.PIN_LEN, "exactly PIN_LEN: whole, no marker"
    assert dialog.pin("x" * (dialog.PIN_LEN + 1)) == "x" * dialog.PIN_LEN + "…"
    assert dialog.pin("y " * 200) == ("y " * 100).rstrip() + "…", "a cut on a space is stripped before the marker"
    assert dialog.pin("a\x1bb\x00c") == "abc", "control characters never reach the driver's one-line rule"


def test_round_decline_and_chat_args_pin_a_long_question_by_its_opening():
    p = dialog.pin(LONGQ)
    args, words = round_args(14, LONG_ASK, [{"picks": [1]}])
    assert args[:5] == ["14", "answer", "1", "question", p] and "Centre-near and centre-far" in words
    assert decline_args(14, LONG_ASK)[0][2:4] == ["question", p]
    assert chat_args(14, LONG_ASK, "why the side channels?")[0][2:4] == ["question", p]
    ask = {"id": "x", "questions": [LONG_ASK["questions"][0], ROUND["questions"][1]]}
    args, _ = round_args(14, ask, [{"picks": [1]}, {"picks": [1]}])
    assert args[2:5] == ["q", p, "1"] and args[5:8] == ["q", ROUND["questions"][1]["question"], "1"], "a long one cut, a short one whole"


def test_the_pin_is_what_the_driver_reads_as_the_question_on_screen():
    """Contract with setup/scripts/lib-rs-screen.py (no live session — a synthetic screen built from the driver's fixture 16): its
    `pin` gives the same opening, and its `pinned` reads the AFOS pin as the long question wrapped over the screen's rows,
    and refuses the same question changed inside the opening."""
    assert RS_LIB.is_file(), RS_LIB
    r = subprocess.run([sys.executable, str(RS_LIB), "pin"], input=LONGQ, capture_output=True, text=True)
    assert r.returncode == 0 and r.stdout.rstrip("\n") == dialog.pin(LONGQ), (r.stdout, r.stderr)
    fx = (REPO / "setup" / "tests" / "fixtures" / "cfg1023" / "16-ask-one-single.txt").read_text(encoding="utf-8").split("\n")
    i = fx.index("Capture one-question single?")
    flat = dialog.norm(LONGQ)
    screen = "\n".join(fx[:i] + [flat[k:k + 110] for k in range(0, len(flat), 110)] + fx[i + 1:])
    r = subprocess.run([sys.executable, str(RS_LIB), "pinned", dialog.pin(LONGQ)], input=screen, capture_output=True, text=True)
    assert r.returncode == 0, (r.returncode, r.stdout[:200], r.stderr)
    changed = dialog.pin(LONGQ.replace("sight-to-food", "sight-to-feed"))
    r = subprocess.run([sys.executable, str(RS_LIB), "pinned", changed], input=screen, capture_output=True, text=True)
    assert r.returncode != 0, "a question changed inside the opening is still refused"


# ---- DialogClient.answer_round: the driver call and its reason when it refuses ----
STUB = """#!/usr/bin/env bash
printf '%s\\n' "$(printf '%s\\x1f' "$@")" >> "$STUB_LOG"
if [ -f "$STUB_RC" ]; then echo "remote-session: pid $1 asks 'Other?', not the pinned 'Q-LAYOUT' — nothing typed" >&2; exit "$(cat "$STUB_RC")"; fi
exit 0
"""


def _client(tmp_path, monkeypatch):
    s = tmp_path / "rs.sh"
    s.write_text(STUB)
    s.chmod(s.stat().st_mode | stat.S_IEXEC)
    monkeypatch.setenv("STUB_LOG", str(tmp_path / "log"))
    monkeypatch.setenv("STUB_RC", str(tmp_path / "rc"))
    return DialogClient(str(s))


def calls(tmp_path):
    return [l.rstrip("\x1f").split("\x1f") for l in (tmp_path / "log").read_text().splitlines()]


def test_answer_round_runs_the_driver_once_and_returns_its_reason_on_refusal(tmp_path, monkeypatch):
    c = _client(tmp_path, monkeypatch)
    ok, why = c.answer_round(14, ROUND, [{"picks": [1]}, {"picks": [2]}, {"picks": [1]}, {"picks": [2]}])
    assert ok is True and why == "" and calls(tmp_path)[-1][:2] == ["14", "answer-all"] and len(calls(tmp_path)) == 1
    (tmp_path / "rc").write_text("3")
    ok, why = c.answer_round(14, ROUND, [{"picks": [1]}, {"picks": [2]}, {"picks": [1]}, {"picks": [2]}])
    assert ok is False and why == "pid 14 asks 'Other?', not the pinned 'Q-LAYOUT' — nothing typed"
    ok, why = c.answer_round(14, ROUND, [{"picks": []}])
    assert ok is False and "every question" in why and len(calls(tmp_path)) == 2, "an invalid round never reaches the driver"


# ---- the server: the card from the transcript, the answer through the driver, the ? flag ----
FS_STUB = """#!/usr/bin/env bash
printf '%s\\n' "$(printf '%s\\x1f' "$@")" >> "$STUB/calls.log"
case "$1" in
  list) cat "$STUB/list.txt" ;;
  read) echo "a reply" ;;
  send|start) echo ok ;;
  [0-9]*) case "$2" in
       dialog) [ -f "$STUB/dialog-$1.txt" ] || { echo "remote-session: pid $1 shows no dialog with options on its screen" >&2; exit 1; }
               cat "$STUB/dialog-$1.txt" ;;
       *) [ -f "$STUB/answer.rc" ] && { echo "remote-session: pid $1's screen asks 'X', not the pinned 'Y' — nothing typed" >&2; exit "$(cat "$STUB/answer.rc")"; }
          echo ok ;;
     esac ;;
  *) exit 2 ;;
esac
"""
TRUST = ("pid 15 shows the folder-trust dialog — 2 options, the cursor on 1:\n  1. No, exit\n  2. Yes, I trust this folder\n"
         "answer with: remote-session.sh 15 answer-dialog folder-trust <one number> (x)\n")


@pytest.fixture
def shell(tmp_path, monkeypatch):
    script = tmp_path / "fs.sh"
    script.write_text(FS_STUB)
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    monkeypatch.setenv("STUB", str(tmp_path))
    (tmp_path / "list.txt").write_text("cfg-agent-fleet: busy, pid 11, context 40 %\nwaity: busy, pid 14, context 30 %\n"
                                       "trusty: waiting, pid 15, context 1 %\nsecret: busy, pid 16, context 9 %\n")
    fleet = tmp_path / "fleet"
    (fleet / "cross-project").mkdir(parents=True)
    (fleet / "setup" / "config").mkdir(parents=True)
    (fleet / "setup" / "config" / "fleet-session-confidential.conf").write_text("confidential_parent=secret\n")
    (fleet / "registry.md").write_text(
        "## Projects\n\n| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |\n"
        "|---|---|---|---|---|---|---|---|---|\n| cfg-agent-fleet | P0 | — | `~/c` | x | w | code | active | n |\n"
        "| waity | P2 | — | `~/w` | x | w | code | active | n |\n| trusty | P2 | — | `~/t` | x | w | code | active | n |\n"
        "| secret | P2 | — | `~/s` | x | w | code | active | n |\n")
    trs = {14: tmp_path / "waity.jsonl", 16: tmp_path / "secret.jsonl"}
    write_round(trs[14])
    write_round(trs[16])
    records = {15: {"pid": 15, "status": "waiting", "sessionId": "s15"}}
    cfg = server.Config(fleet_root=str(fleet), home=str(tmp_path), state_dir=str(tmp_path / "state"), port=0,
                        brain="fleet", fleet_session=str(script), remote_session=str(script))
    httpd = server.make_server(cfg)
    app = httpd.RequestHandlerClass.app
    monkeypatch.setattr(app, "transcript_for", lambda pid: str(trs[pid]) if pid in trs else None)
    monkeypatch.setattr(app, "session_record", lambda pid: records.get(pid), raising=False)   # never the host's /proc
    app.asks.pid_alive = lambda pid: pid != 999999   # a hook's hold is a file here (CFG-1503 tests); 999999 plays a dead one
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    yield {"base": f"http://127.0.0.1:{httpd.server_address[1]}", "tmp": tmp_path, "trs": trs, "app": app,
           "ask": tmp_path / ".afd-msgs" / ".ask"}
    httpd.shutdown()


def hold_slot(home, sid, ask, pid=None):
    """The hook's slot for the session whose transcript is <sid>.jsonl under a test server's home (`.afd-msgs/.ask/`) — the exact
    tool input, as afd-ask.sh writes it (CFG-1395). The holder pid is this test process (alive) unless given. CFG-1503: only a
    held question is answerable from AFOS, so every fixture that wants the answerable card holds its question this way."""
    d = Path(home) / ".afd-msgs" / ".ask"
    d.mkdir(parents=True, exist_ok=True)
    (d / f"{sid}.json").write_text(json.dumps({"pid": pid or os.getpid(), "sid": sid, "project": sid, "cwd": "/w", "tool_use_id": ask["id"], "mode": "afos",
                                               "q": "", "at": 1, "tool_input": {"questions": ask["questions"]}}) + "\n")
    return d


def take_slot(home, sid, after=0.3):
    """The hook taking the answer: after `after` s the .answer file goes (its content kept in `.taken`) and, as the hook's EXIT
    trap does, the slot. Returns the started thread."""
    d = Path(home) / ".afd-msgs" / ".ask"

    def run():
        time.sleep(after)
        try:
            t.taken = json.loads((d / f"{sid}.answer").read_text())
        except (OSError, ValueError):
            t.taken = None
        for f in (f"{sid}.answer", f"{sid}.json"):
            try:
                os.remove(d / f)
            except OSError:
                pass
    t = threading.Thread(target=run, daemon=True)
    t.taken = None
    t.start()
    return t


def hold(shell, sid, ask):
    hold_slot(shell["tmp"], sid, ask, pid=1)   # the fixture's pid_alive takes 1 as alive


def written(shell, sid):
    return json.loads((shell["ask"] / f"{sid}.answer").read_text())


def _get(url):
    with urllib.request.urlopen(url, timeout=10) as r:
        return json.loads(r.read())


def _post(url, body):
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=20) as r:
        return json.loads(r.read())


def _calls(tmp):
    p = tmp / "calls.log"
    return [l.rstrip("\x1f").split("\x1f") for l in p.read_text().splitlines()] if p.exists() else []


# CFG-1503 (the 2026-12-13 lockout): the card is bound to the hook's slot. A question no live hook holds is Claude Code's own
# picker in the session's console — the card shows it read-only (`ask-console`) and the server refuses to answer it (`why:
# console`): nothing is ever typed into a question. The driver stays for the OTHER dialogs (a permission prompt).
def test_the_card_of_an_unheld_question_comes_from_the_transcript_read_only_with_no_screen_read(shell):
    s = _get(shell["base"] + "/api/session/waity")
    d = s["dialog"]
    assert s["live"]["status"] == "waiting" and d["kind"] == "ask-console" and d["id"] == "toolu_round4", d
    assert [q["header"] for q in d["questions"]] == ["Layout", "Detail", "Preview", "Signal"]
    assert d["questions"][2]["options"][0]["preview"] == PREVIEW and d["questions"][1]["multiSelect"] is True
    assert d["label"] == "waity asks in its console"
    assert not any(c[:2] == ["14", "dialog"] for c in _calls(shell["tmp"])), "the screen was read although the transcript holds the question"


def test_a_permission_dialog_keeps_the_screen_path_and_console_only_needs_both_to_fail(shell):
    assert _get(shell["base"] + "/api/session/trusty")["dialog"]["kind"] == "console-only"
    (shell["tmp"] / "dialog-15.txt").write_text(TRUST)
    shell["app"]._cache.pop("dialog-15", None)
    d = _get(shell["base"] + "/api/session/trusty")["dialog"]
    assert d["kind"] == "approval" and d["shown"] == "folder-trust" and [o["text"] for o in d["options"]] == ["No, exit", "Yes, I trust this folder"]


def test_a_screen_read_askuserquestion_is_read_only_too_while_a_permission_dialog_keeps_the_driver(shell):
    """CFG-1503: an AskUserQuestion read from the screen (no transcript) is the same picker — shown read-only, never typed into;
    the screen path stays for a permission dialog (before CFG-1503 this test typed a 600-character text into the picker)."""
    ask_report = ("pid 15 shows an AskUserQuestion — 3 options, the cursor on 1:\n  1. Keep (recommended)\n  2. Drop it\n  3. Type something.\n"
                  "  the question: Keep the heredoc refusal?\nanswer with: remote-session.sh 15 answer <one number> | answer text \"<line>\" (x)\n")
    (shell["tmp"] / "dialog-15.txt").write_text(ask_report)
    shell["app"]._cache.pop("dialog-15", None)
    d = _get(shell["base"] + "/api/session/trusty")["dialog"]
    assert d["kind"] == "ask-console" and d["questions"][0]["question"] == "Keep the heredoc refusal?", d
    assert [o["label"] for o in d["questions"][0]["options"]] == ["Keep (recommended)", "Drop it", "Type something."]
    r = _post(shell["base"] + "/api/session/trusty/answer", {"picks": [], "text": "a typed answer"})
    assert r["ok"] is False and r["why"] == "console", r
    r = _post(shell["base"] + "/api/session/trusty/answer", {"picks": [2]})
    assert r["ok"] is False and r["why"] == "console", r
    assert not any(c[:2] == ["15", "answer"] for c in _calls(shell["tmp"])), f"typed into the picker: {_calls(shell['tmp'])}"
    (shell["tmp"] / "dialog-15.txt").write_text(TRUST)
    shell["app"]._cache.pop("dialog-15", None)
    assert _get(shell["base"] + "/api/session/trusty")["dialog"]["kind"] == "approval"
    r = _post(shell["base"] + "/api/session/trusty/answer", {"picks": [2]})
    assert r["ok"] is True and _calls(shell["tmp"])[-1][:4] == ["15", "answer-dialog", "folder-trust", "2"], "a permission dialog is still answered through the driver"


def test_a_confidential_sessions_question_is_shown_on_his_screen_too(shell):
    """CFG-1339 (the DEV 2026-12-08: "i should be able to see <a confidential project> just like other <work> sessions"): the
    fleet's confidential family is hidden from paths off the user's machines, not from the user's own screen — the card is read from the transcript as for any
    session (before: {"kind": "confidential"} and nothing of the round)."""
    s = _get(shell["base"] + "/api/session/secret")
    assert s["confidential"] is False and s["live"]["status"] == "waiting"
    assert s["dialog"]["kind"] == "ask-console" and s["dialog"]["id"] == "toolu_round4" and "Q-LAYOUT" in json.dumps(s)


def test_answers_decline_and_chat_for_an_unheld_question_are_refused_and_nothing_is_typed(shell):
    """CFG-1503 (c): the card's three ways out go through the slot only. Before: `answer-all` / `decline` / `chat-about` through the
    keystroke driver — which, in the lockout, refused every one of them against a console that drew no picker."""
    for body in ({"id": "toolu_round4", "answers": [{"picks": [1], "text": ""}, {"picks": [1, 2], "text": ""}, {"picks": [], "text": "beside, please"}, {"picks": [1], "text": ""}]},
                 {"id": "toolu_round4", "answers": [{"picks": [], "text": ""}, {"picks": [1]}, {"picks": [], "text": ""}, {"picks": [2]}]},
                 {"id": "toolu_round4", "decline": True},
                 {"id": "toolu_round4", "chat": "what do you mean by layout?"},
                 {"id": "toolu_older", "answers": [{"picks": [1]}, {"picks": [1]}, {"picks": [1]}, {"picks": [1]}]},
                 {"id": "toolu_round4", "answers": [{"picks": [1]}]}):
        r = _post(shell["base"] + "/api/session/waity/answer", body)
        assert r["ok"] is False and r["why"] == "console" and "console" in r["error"], (body, r)
    write_round(shell["trs"][14], answered=True)
    r = _post(shell["base"] + "/api/session/waity/answer", {"id": "toolu_round4", "decline": True})
    assert r["ok"] is False and r["why"] == "console", r
    assert not any(c[0] in ("14", "send") for c in _calls(shell["tmp"])), f"the driver was called or a line sent: {_calls(shell['tmp'])}"


def test_through_the_slot_a_skip_an_invalid_round_and_a_changed_id_read_as_before(shell, monkeypatch):
    """With a hold the card's rules are the hook's (aos/askslot.py check): a blank question is a skip, an incomplete round is
    `invalid`, another round's id is `changed` — and nothing is typed either way."""
    monkeypatch.setattr(askslot, "TAKE_WAIT", 0.2)
    hold(shell, "waity", ROUND)
    r = _post(shell["base"] + "/api/session/waity/answer", {"id": "toolu_round4", "answers": [{"picks": [1]}]})
    assert r["ok"] is False and r["why"] == "invalid" and "every question" in r["error"], r
    r = _post(shell["base"] + "/api/session/waity/answer", {"id": "toolu_older", "answers": [{"picks": [1]}, {"picks": [1]}, {"picks": [1]}, {"picks": [1]}]})
    assert r["ok"] is False and r["why"] == "changed", r
    r = _post(shell["base"] + "/api/session/waity/answer", {"id": "toolu_round4", "answers": [{"picks": [], "text": ""}, {"picks": [1]}, {"picks": [], "text": ""}, {"picks": [2]}]})
    assert r["ok"] is False and r["why"] == "waiting", "no hook takes it here: written, waiting for the live hook (CFG-1814)"
    w = written(shell, "waity")
    assert w["kind"] == "answers" and w["via"] == "afos" and w["answers"][0] == {"picks": [], "text": ""} and w["answers"][3] == {"picks": [2], "text": ""}, w
    assert not any(c[0] == "14" for c in _calls(shell["tmp"]))


# CFG-1365 (the DEV 2026-12-08 13:23: the user's typed answer to a one-question round reached the session as Claude Code's "Chat about
# this"): a typed answer goes to the session as the typed answer — since CFG-1503 through the hook's slot as `kind: answers` with
# his words — and never as a chat/decline; "Chat about this" is its own button's body only, so a body that carries answers is
# answered even when a stray `chat` key rides along.
ONE = {"id": "toolu_care", "questions": [{"question": "Noted both. The care shift itself: keep it running, or end it now?", "header": "Care",
                                          "multiSelect": False, "options": [{"label": "End it, report here"}, {"label": "Keep it running"}]}]}
LONG = ("care and report ALWAYS at console if user is at console. care end report on telegram only when afk is still on AND "
        "user ends care via telegram. if user ends care on console with afk still on, you can assume he forgot to turn off afk and ask.")


@pytest.mark.parametrize("extra", [{}, {"chat": ""}, {"chat": None}, {"chat": "stray"}])
def test_a_typed_answer_is_delivered_as_the_typed_answer_never_as_chat_about(shell, extra, monkeypatch):
    monkeypatch.setattr(askslot, "TAKE_WAIT", 0.2)
    write_round(shell["trs"][14], ask=ONE)
    hold(shell, "waity", ONE)
    r = _post(shell["base"] + "/api/session/waity/answer", {"id": "toolu_care", "answers": [{"picks": [], "text": LONG}], **extra})
    assert r["ok"] is False and r["why"] == "waiting", r   # written for the hook; no hook takes it in this test (CFG-1814: a wait)
    w = written(shell, "waity")
    assert w["kind"] == "answers" and w["answers"] == [{"picks": [], "text": LONG}], w
    assert not any(x[0] in ("14", "send") for x in _calls(shell["tmp"])), _calls(shell["tmp"])


def test_a_long_question_shows_whole_on_the_card_and_is_never_typed_into(shell, monkeypatch):
    """CFG-1390: the card keeps every character of a research project's ~1,500-character question. CFG-1503: unheld it is read-only;
    held, the answer goes into the slot whole — no pin, no length cap, no driver."""
    monkeypatch.setattr(askslot, "TAKE_WAIT", 0.2)
    write_round(shell["trs"][14], ask=LONG_ASK)
    shell["app"]._cache.pop("askpend-14", None)
    d = _get(shell["base"] + "/api/session/waity")["dialog"]
    assert d["kind"] == "ask-console" and d["questions"][0]["question"] == dialog.norm(LONGQ), "the card shows the whole question"
    r = _post(shell["base"] + "/api/session/waity/answer", {"id": "toolu_long", "answers": [{"picks": [1]}]})
    assert r["ok"] is False and r["why"] == "console", r
    hold(shell, "waity", LONG_ASK)
    d = _get(shell["base"] + "/api/session/waity")["dialog"]
    assert d["kind"] == "ask" and d["held"] is True and d["questions"][0]["question"] == dialog.norm(LONGQ)
    for body, kind in (({"id": "toolu_long", "answers": [{"picks": [1]}]}, "answers"), ({"id": "toolu_long", "decline": True}, "decline"),
                       ({"id": "toolu_long", "chat": "and the side channels?"}, "chat")):
        r = _post(shell["base"] + "/api/session/waity/answer", body)
        assert r["ok"] is False and r["why"] == "waiting", (body, r)
        assert written(shell, "waity")["kind"] == kind
        (shell["ask"] / "waity.answer").unlink()
    assert not any(x[0] in ("14", "send") for x in _calls(shell["tmp"])), _calls(shell["tmp"])


def test_a_confidential_session_takes_answers_through_the_slot_too(shell, monkeypatch):
    """CFG-1339: answering from AFOS reaches a session of the confidential family on his own machine like any other — since
    CFG-1503 through its hook's slot (before: {"ok": False, "why": "closed"} and nothing typed)."""
    monkeypatch.setattr(askslot, "TAKE_WAIT", 0.2)
    hold(shell, "secret", ROUND)
    assert _get(shell["base"] + "/api/session/secret")["dialog"]["held"] is True
    r = _post(shell["base"] + "/api/session/secret/answer", {"id": "toolu_round4", "answers": [{"picks": [1]}, {"picks": [1]}, {"picks": [1]}, {"picks": [1]}]})
    assert r["ok"] is False and r["why"] == "waiting" and written(shell, "secret")["kind"] == "answers", r
    (shell["ask"] / "secret.answer").unlink()
    r = _post(shell["base"] + "/api/session/secret/answer", {"id": "toolu_round4", "decline": True})
    assert r["ok"] is False and r["why"] == "waiting" and written(shell, "secret")["kind"] == "decline", r
    assert not any(c[0] == "16" for c in _calls(shell["tmp"]))


def test_fleet_state_flags_the_session_that_asks(shell):
    fs = _get(shell["base"] + "/api/fleet-state")
    assert fs["sessions"]["waity"]["question"] is True, fs["sessions"]["waity"]
    assert fs["sessions"]["cfg-agent-fleet"]["question"] is False
    assert fs["sessions"]["trusty"]["question"] is True, "a record that says waiting is a question too (a permission dialog)"
    assert fs["sessions"]["secret"]["question"] is True and "Q-LAYOUT" not in json.dumps(fs["sessions"]["secret"])
    write_round(shell["trs"][14], answered=True)
    shell["app"]._cache.pop("askpend-14", None)
    assert _get(shell["base"] + "/api/fleet-state")["sessions"]["waity"]["question"] is False


def test_ask_pending_still_agrees_with_ask_open(tmp_path):
    t = tmp_path / "t.jsonl"
    write_round(t)
    assert dialog.ask_pending(str(t)) is True and ask_open(str(t)) is not None
    write_round(t, answered=True)
    assert dialog.ask_pending(str(t)) is False and ask_open(str(t)) is None
