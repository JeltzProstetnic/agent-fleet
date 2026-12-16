import stat

from aos import dialog
from aos.dialog import DialogClient, parse_dialog

ASK = """pid 4242 shows an AskUserQuestion — 3 options, the cursor on 1:
  1. Keep (recommended)
  2. Drop it
  3. Type something.
  the question: Keep the heredoc refusal?
answer with: remote-session.sh 4242 answer <one number> | answer text "<line>" (the user's pick only — in a care shift or by the user's explicit order)
  and add: question Keep\\ the\\ heredoc\\ refusal\\?   (the answer is then refused when another question stands there)
"""
MULTI = """pid 7 shows an AskUserQuestion — 2 options, the cursor on 1:
  1. [ ] alpha
  2. [✔] beta
  the question: Which ones?
answer with: remote-session.sh 7 answer "<the numbers of the boxes to tick>" [text "<line>"] | answer text "<line>" (x)
"""
TRUST = """pid 9 shows the folder-trust dialog — 2 options, the cursor on 1:
  1. Yes, proceed
  2. No, exit
answer with: remote-session.sh 9 answer-dialog folder-trust <one number> (the user's pick only — in a care shift or by the user's explicit order)
"""


def test_parse_single_question():
    d = parse_dialog(ASK)
    assert d["kind"] == "ask-single" and d["question"] == "Keep the heredoc refusal?"
    assert [o["text"] for o in d["options"]] == ["Keep (recommended)", "Drop it", "Type something."]
    assert d["options"][0] == {"n": 1, "text": "Keep (recommended)", "checked": None}


def test_parse_checklist_and_approval_and_unreadable():
    m = parse_dialog(MULTI)
    assert m["kind"] == "ask-multi" and [o["checked"] for o in m["options"]] == [False, True]
    t = parse_dialog(TRUST)
    assert t["kind"] == "approval" and t["shown"] == "folder-trust" and t["question"] is None
    assert parse_dialog("a 3-question AskUserQuestion: answer handles one question only — answer it in that terminal")["kind"] == "console-only"
    assert parse_dialog("pid 5 shows an AskUserQuestion; its options cannot be read here — answer it in that terminal")["kind"] == "console-only"
    assert parse_dialog("") is None


STUB = """#!/usr/bin/env bash
printf '%s\\n' "$(printf '%s\\x1f' "$@")" >> "$STUB_LOG"
[ "$2" = dialog ] && cat "$STUB_DIALOG"
exit 0
"""


def _client(tmp_path, monkeypatch, dialog_text):
    s = tmp_path / "rs.sh"
    s.write_text(STUB)
    s.chmod(s.stat().st_mode | stat.S_IEXEC)
    (tmp_path / "d.txt").write_text(dialog_text)
    monkeypatch.setenv("STUB_LOG", str(tmp_path / "log"))
    monkeypatch.setenv("STUB_DIALOG", str(tmp_path / "d.txt"))
    return DialogClient(str(s))


def calls(tmp_path):
    return [l.rstrip("\x1f").split("\x1f") for l in (tmp_path / "log").read_text().splitlines()]


def test_answer_single_pins_the_question_and_passes_the_users_pick(tmp_path, monkeypatch):
    c = _client(tmp_path, monkeypatch, ASK)
    assert c.answer(4242, [2]) is True
    assert calls(tmp_path)[-1] == ["4242", "answer", "2", "question", "Keep the heredoc refusal?",
                                  "--last-resort", dialog.LAST_RESORT_ASK,   # CFG-1542 S6: keys only as a labelled last resort
                                  "--ordered", "picked 2: Drop it (Keep the heredoc refusal?)"]


def test_answer_text_and_checklist_and_approval(tmp_path, monkeypatch):
    c = _client(tmp_path, monkeypatch, ASK)
    assert c.answer(4242, [], text="only on Tuesdays") is True
    assert calls(tmp_path)[-1][:5] == ["4242", "answer", "text", "only on Tuesdays", "question"]
    c = _client(tmp_path, monkeypatch, MULTI)
    assert c.answer(7, [1, 2]) is True
    assert calls(tmp_path)[-1][:5] == ["7", "answer", "1 2", "question", "Which ones?"]
    c = _client(tmp_path, monkeypatch, TRUST)
    assert c.answer(9, [1]) is True
    assert calls(tmp_path)[-1] == ["9", "answer-dialog", "folder-trust", "1", "--last-resort", dialog.LAST_RESORT_DIALOG,
                                  "--ordered", "picked 1: Yes, proceed"]
    assert "S6" in dialog.LAST_RESORT_DIALOG and "AFOS" in dialog.LAST_RESORT_ASK, "the labels name who presses and why"


def test_answer_pins_a_long_screen_question_by_its_opening(tmp_path, monkeypatch):
    """CFG-1390: the screen path too — a `the question:` line of ~1,500 characters goes to the driver as the opening ending in …,
    never as a pin over its 1000-character cap."""
    from aos import dialog
    long_q = " ".join(f"Sentence {i} of a long question about the forager's reward mask and its channels." for i in range(18))
    assert len(long_q) > 1000
    c = _client(tmp_path, monkeypatch, ASK.replace("the question: Keep the heredoc refusal?", "the question: " + long_q))
    assert c.answer(4242, [2]) is True
    call = calls(tmp_path)[-1]
    assert call[:4] == ["4242", "answer", "2", "question"] and call[4] == dialog.pin(long_q)
    assert call[4].endswith("…") and len(call[4]) <= dialog.PIN_LEN + 1 and long_q.startswith(call[4][:-1])


def test_answer_refuses_numbers_out_of_range_and_vanished_dialogs(tmp_path, monkeypatch):
    c = _client(tmp_path, monkeypatch, ASK)
    assert c.answer(4242, [7]) is False
    c = _client(tmp_path, monkeypatch, "")
    assert c.answer(4242, [1]) is False
    assert all(call[1] == "dialog" for call in calls(tmp_path))
