import json

from aos import transcript
from aos.fleet import parse_list


def test_parse_list():
    out = "cfg-agent-fleet: busy, pid 3256007, context 46 %\nhushed: idle, pid 3747719, context 77 %\njunk line\n"
    s = parse_list(out)
    assert s == {"cfg-agent-fleet": {"status": "busy", "pid": 3256007, "context": 46},
                 "hushed": {"status": "idle", "pid": 3747719, "context": 77}}
    assert parse_list("") == {}


def _w(path, entries):
    path.write_text("\n".join(json.dumps(e) for e in entries) + "\n")


def U(text, **kw):
    return dict({"type": "user", "timestamp": "2026-12-03T07:00:00Z", "message": {"role": "user", "content": text}}, **kw)


def A(*blocks):
    return {"type": "assistant", "timestamp": "2026-12-03T07:00:05Z", "message": {"role": "assistant", "content": list(blocks)}}


T = lambda s: {"type": "text", "text": s}  # noqa: E731
TOOL = {"type": "tool_use", "name": "Bash", "input": {"command": "ls"}}
RESULT = {"type": "tool_result", "content": "file1"}


def test_conversation_keeps_prompts_and_final_replies(tmp_path):
    f = tmp_path / "t.jsonl"
    _w(f, [
        U("<command-name>/clear</command-name>"),
        U("plan my day"),
        A(T("Checking the calendar:"), TOOL),
        U([RESULT]),
        A(T("Here is the plan.")),
        U("<task-notification>monitor expired</task-notification>"),
        U("[SYSTEM NOTIFICATION - NOT USER INPUT] something"),
        U("text with <system-reminder>hidden</system-reminder> kept"),
        U("meta", isMeta=True),
        A(T("Done.")),
    ])
    conv = transcript.conversation(str(f))
    assert [(m["role"], m["text"]) for m in conv] == [
        ("user", "plan my day"), ("assistant", "Here is the plan."),
        ("user", "text with  kept"), ("assistant", "Done.")]


# CFG-1456 (the user 2026-12-11: "the chat mesages should show not the project icon but the persona icon"; 2026-12-12: "the
# coordinator / <its project's> chat shows <the coordinator persona's> icon in chat view, but the other projects show the project icon. thats wrong. it should be the
# persona in all session chats"): each reply carries who wrote it — the persona whose bold name opened the turn, or the last one
# that did before it (the fleet's rule: a persona names herself once, then answers on), else the one the session started with
def test_each_reply_carries_the_persona_that_wrote_it(tmp_path):
    f = tmp_path / "t.jsonl"
    _w(f, [
        U("go"), A(T("Done, as planned.")),                                         # before any name: the one it started with
        U("next"), A(T("**Companion** — I am here."), TOOL), U([RESULT]), A(T("All set.")),   # her turn, its last text shown
        U("and?"), A(T("Still on it.")),                                              # she answers on, unnamed
        U("back to work"), A(T("**Kai** — the build is green.")),
        U("thanks"), A(T("**Somebody** — not a persona here.")),                      # an unknown bold name changes nobody
    ])
    names = {"companion": "persona:companion", "kai": "persona:coder"}
    conv = transcript.conversation(str(f), names=names, start="persona:coordinator")
    got = [(m["text"][:14], m.get("persona")) for m in conv if m["role"] == "assistant"]
    print(got)
    assert got == [("Done, as plann", "persona:coordinator"), ("All set.", "persona:companion"), ("Still on it.", "persona:companion"),
                   ("**Kai** — the ", "persona:coder"), ("**Somebody** —", "persona:coder")], got
    assert all("persona" not in m for m in conv if m["role"] == "user")
    assert all("persona" not in m for m in transcript.conversation(str(f))), "without names: as before, nobody named"
    assert [m.get("persona") for m in transcript.conversation(str(f), names=names) if m["role"] == "assistant"][0] is None, \
        "no start and no name yet: nobody (the page then shows the session's)"


def test_console_view_shows_the_full_stream(tmp_path):
    """CFG-1380: as Claude Code's normal view — an `ls` is a collapsed "Listed 1 directory" line, its output not shown; a command
    that changed a file (its result carries a bashEditDiff) is its ● header, its ⎿ result folded to three lines and the file it
    changed; a command that changed nothing is a collapsed "Ran 1 shell command" (measured on Claude Code's screen 2026-12-09)."""
    f = tmp_path / "t.jsonl"
    long_out = "x" * 5000
    make_out = "\n".join(f"line {i}" for i in range(50)) + "\n" + long_out
    _w(f, [
        U("plan my day"),
        A(T("Checking the calendar:"), {"type": "tool_use", "id": "l1", "name": "Bash", "input": {"command": "ls -la", "description": "list"}}),
        U([{"type": "tool_result", "tool_use_id": "l1", "content": [{"type": "text", "text": long_out}]}]),
        U("<task-notification>monitor expired</task-notification>"),
        A(T("Here is the plan."), {"type": "tool_use", "id": "m1", "name": "Bash", "input": {"command": "make"}}),
        U([{"type": "tool_result", "tool_use_id": "m1", "content": make_out}],
          toolUseResult={"stdout": make_out, "stderr": "", "interrupted": False, "isImage": False, "noOutputExpected": False,
                         "bashEditDiff": {"files": [{"filePath": "/x/build.log", "hunks": [{"oldStart": 1, "oldLines": 0, "newStart": 1, "newLines": 1, "lines": ["+built"]}]}],
                                          "moreFiles": 0, "changedFiles": ["/x/build.log"]}}),
        A({"type": "tool_use", "id": "m2", "name": "Bash", "input": {"command": "make test"}}),
        U([{"type": "tool_result", "tool_use_id": "m2", "content": "all green"}],
          toolUseResult={"stdout": "all green", "stderr": "", "interrupted": False, "isImage": False, "noOutputExpected": False}),
    ])
    c = transcript.console_view(str(f))
    kinds = [e["kind"] for e in c]
    assert kinds == ["user", "assistant", "group", "notice", "assistant", "tool", "result", "result", "group"], kinds   # CFG-1369: the harness's turn is no prompt of his
    assert c[2]["text"] == "Listed 1 directory" and c[2]["members"] == ["Bash(ls -la)"], c[2]
    assert "x" * 50 not in json.dumps(c[2]), "the collapsed command's output is not on screen"
    assert c[3]["label"] == "background task" and c[3]["text"] == "monitor expired"
    assert c[5]["text"] == "Bash(make)" and c[5]["status"] == "ok"
    r = c[6]
    assert [x["r"] for x in r["rows"]] == [[["line 0", None]], [["line 1", None]], [["line 2", None]]] and r["more"] == 50 - 3 + 25, r["more"]
    assert r["text"].split("\n")[:4] == ["line 0", "line 1", "line 2", "line 3"] and len(r["text"]) <= transcript.RESULT_MAX + 40, \
        "the plain copy: what shows and what a click opens, capped"
    assert c[7]["text"] == "Updated /x/build.log (+1 -0)\n 1 +built", c[7]
    assert c[8]["text"] == "Ran 1 shell command" and c[8]["members"] == ["Bash(make test)"] and "all green" not in json.dumps(c[8]), c[8]


# CFG-1369 (the DEV 2026-12-08: "this text is colored blue on the afos console view: ❯ <task-notification> … but it was not written
# by me"): Claude Code stores the harness's own turns as user rows. Measured on real transcripts 2026-12-08: a background task's
# notification has origin {kind: "task-notification"}; another session's message and an agent's hand-back have origin {kind:
# "peer", from: "uds:…" | "<agent id>"} (isMeta); his own lines have origin {kind: "human"} or none (older rows). Each harness
# turn is a dim, labelled notice in the console view — never his prompt — and never his message in the chat view. Since
# CFG-1380 (2026-12-09, measured on Claude Code's screen) a task notification with a <summary> is what Claude Code draws for it:
# a ● line with the summary (kind "event"); the other harness turns stay labelled notices.
NOTIF = ('<task-notification>\n<task-id>b8is8p2oq</task-id>\n<summary>Monitor event: "care watch"</summary>\n'
         '<event>[Monitor expired after 30m with no events delivered.]</event>\n</task-notification>')


def test_harness_turns_are_labelled_notices_in_the_console_and_absent_from_the_chat(tmp_path):
    f = tmp_path / "t.jsonl"
    _w(f, [
        U("plan my day", origin={"kind": "human"}, uuid="u1"),
        U(NOTIF, origin={"kind": "task-notification"}, uuid="u2"),
        U("<task-notification><summary>old row, no origin</summary></task-notification>", uuid="u3"),
        U("Stop hook feedback:\n[bash ~/.claude/hooks/x.sh]: commit first", uuid="u4"),
        U("<system-reminder>Context is low</system-reminder>", uuid="u5"),
        U('<cross-session-message from="lab">the GPU is free</cross-session-message>', uuid="u6"),
        U("an agent finished its work", origin={"kind": "peer", "from": "a9deb3d5a8d71e69c"}, uuid="u7"),
        U("another session says hi", origin={"kind": "peer", "from": "uds:/run/user/1000/cc-socks/1.sock"}, uuid="u8"),
        U("Another Claude session sent this", origin={"kind": "peer", "from": "uds:/x"}, isMeta=True, uuid="u9"),
        A(T("Done.")),
    ])
    c = transcript.console_view(str(f))
    got = [(e["kind"], e.get("label"), e["text"]) for e in c]
    assert got == [
        ("user", None, "plan my day"),
        ("event", None, 'Monitor event: "care watch"'),
        ("event", None, "old row, no origin"),
        ("notice", "hook", "Stop hook feedback: [bash ~/.claude/hooks/x.sh]: commit first"),
        ("notice", "system", "Context is low"),
        ("notice", "message from lab", "the GPU is free"),
        ("notice", "agent report", "an agent finished its work"),
        ("notice", "message from another session", "another session says hi"),
        ("assistant", None, "Done."),
    ], got
    conv = transcript.conversation(str(f))
    assert [(m["role"], m["text"]) for m in conv] == [("user", "plan my day"), ("assistant", "Done.")], conv


def test_a_reply_to_a_harness_turn_never_replaces_the_reply_before_it(tmp_path):
    # the DEV 2026-12-08 ~23:4x: "a detailed response you gave me just disappeared from the chat...while i was trying to read it"
    # ("the one that started with Everything you asked for..."): a hidden harness turn did not end the turn, so the reply that
    # followed it merged in and turn[-1] showed only the newer text. A harness turn still ends the turn; it is just not shown.
    f = tmp_path / "t.jsonl"
    _w(f, [
        U("start the sessions", origin={"kind": "human"}, uuid="u1"),
        A(T("Everything you asked for is started or done.")),
        U(NOTIF, origin={"kind": "task-notification"}, uuid="u2"),
        A(T("The watch reports alpha back; it is briefed.")),
        U("alpha has the night planned", origin={"kind": "peer", "from": "uds:/x"}, isMeta=True, uuid="u3"),
        A(T("alpha uses the 4090 tonight.")),
    ])
    conv = transcript.conversation(str(f))
    assert [(m["role"], m["text"]) for m in conv] == [
        ("user", "start the sessions"),
        ("assistant", "Everything you asked for is started or done."),
        ("assistant", "The watch reports alpha back; it is briefed."),
        ("assistant", "alpha uses the 4090 tonight."),
    ], conv


# CFG-1368 (the DEV: "copy pasting from the console is quite difficult because focus and selection is taken away after a few
# seconds", "and duplicates occasionally"): every console entry carries a stable id — its transcript row's uuid and the block's
# place — so the page updates the console in place, and a row the tail holds twice is shown once.
def test_console_entries_carry_stable_ids_and_a_repeated_row_shows_once(tmp_path):
    f = tmp_path / "t.jsonl"
    rows = [U("plan my day", uuid="u1"), dict(A(T("Checking:"), _edit("a", "b")), uuid="u2"),
            U([{"type": "tool_result", "tool_use_id": "e1", "content": "ok"}], uuid="u3")]
    _w(f, rows + [rows[1]])   # the same row written twice
    c = transcript.console_view(str(f))
    # CFG-1380: the Edit's diff is inside its ⎿ result (the result row's id), as Claude Code draws it
    assert [(e["id"], e["kind"]) for e in c] == [("u1:0", "user"), ("u2:0", "assistant"), ("u2:1", "tool"), ("u3:0", "result")], c
    _w(f, rows + [U("next", uuid="u4")])
    again = transcript.console_view(str(f))
    assert [e["id"] for e in again[:4]] == [e["id"] for e in c] and again[4]["id"] == "u4:0", "the ids do not move when lines are added"
    _w(f, [U("no uuid here"), U("no uuid here")])
    ids = [e["id"] for e in transcript.console_view(str(f))]
    assert len(ids) == 2 and ids[0] != ids[1] and all(ids), "rows without a uuid get distinct ids from their place in the file"


# CFG-1371 (the CFG-1365 builder: the chat VIEW still redrew fully, so a selection there still broke): the chat view's entries
# carry stable ids as the console's do — his line its row's id, a reply the id of the turn's first row with text, so the turn
# keeps its id while it grows — and a row the tail holds twice shows once.
def test_chat_entries_carry_stable_ids_and_a_repeated_row_shows_once(tmp_path):
    f = tmp_path / "t.jsonl"
    rows = [U("plan my day", uuid="u1"), dict(A(T("Checking:"), TOOL), uuid="u2"), U([RESULT], uuid="u3"),
            dict(A(T("Here is the plan.")), uuid="u4")]
    _w(f, rows)
    c = transcript.conversation(str(f))
    assert [(m["role"], m["id"], m["text"]) for m in c] == [("user", "u1", "plan my day"), ("assistant", "u2", "Here is the plan.")], c
    _w(f, rows + [dict(A(T("And one more thing.")), uuid="u5")])   # the turn grows: the same entry, its text the newest
    grown = transcript.conversation(str(f), busy=True)
    assert [(m["role"], m["id"]) for m in grown] == [("user", "u1"), ("assistant", "u2")] and grown[1]["text"] == "And one more thing.", grown
    assert grown[1]["working"] is True
    _w(f, rows + [rows[0], rows[3]])   # rows written twice
    assert transcript.conversation(str(f)) == c, "a repeated row shows once"
    _w(f, rows + [U("next", uuid="u6"), dict(A(T("Sure.")), uuid="u7")])
    again = transcript.conversation(str(f))
    assert [m["id"] for m in again] == ["u1", "u2", "u6", "u7"], "the ids do not move when lines are added"
    _w(f, [U("no uuid here"), A(T("ok")), U("no uuid here"), A(T("ok"))])
    ids = [m["id"] for m in transcript.conversation(str(f))]
    assert len(ids) == 4 and len(set(ids)) == 4 and all(ids), "rows without a uuid get distinct ids from their place in the file"


def test_console_view_keeps_terminal_colours_as_runs_and_its_plain_copy_has_none(tmp_path):
    """CFG-1378 (the DEV: "some code excerpts that the original console shows diff colored are shown black and white in the afos
    console"): the colours reach the page as styled runs; the plain copy for text-only readers has no escape."""
    f = tmp_path / "t.jsonl"
    _w(f, [U([{"type": "tool_result", "content": "\x1b[33me82d4893\x1b[m EXP done\x1b[0;32m ok\x1b[0m"}])])
    r = transcript.console_view(str(f))[0]
    assert r["text"] == "e82d4893 EXP done ok"
    assert r["rows"][0]["r"] == [["e82d4893", {"fg": 3}], [" EXP done", None], [" ok", {"fg": 2}]], r["rows"]


# ---- diffs (CFG-1271, UN-129 — the DEV: "the current afos console has no colors for diffs"; CFG-1380: as Claude Code draws them) ----
def _edit(old, new, **kw):
    return {"type": "tool_use", "id": "e1", "name": "Edit", "input": dict({"file_path": "/x/a.py", "old_string": old, "new_string": new}, **kw)}


def test_console_view_shows_an_edit_as_an_update_with_its_diff_in_the_result(tmp_path):
    f = tmp_path / "t.jsonl"
    _w(f, [A(_edit("a = 1\nb = 2\nc = 3", "a = 1\nb = 20\nc = 3")), U([{"type": "tool_result", "tool_use_id": "e1", "content": "The file /x/a.py has been updated."}])])
    c = transcript.console_view(str(f))
    assert [e["kind"] for e in c] == ["tool", "result"], c
    assert c[0]["text"] == "Update(/x/a.py)" and c[0]["status"] == "ok"
    r = c[1]
    assert r["rows"][0]["r"] == [["Added ", None], ["1", {"b": 1}], [" line, removed ", None], ["1", {"b": 1}], [" line", None]]
    assert [(x["op"], x["x"], x["n"]) for x in r["rows"][1:]] == [(" ", "a = 1", None), ("-", "b = 2", None), ("+", "b = 20", None), (" ", "c = 3", None)], \
        "an older row without a structured patch: the change from the call's own strings, no numbers"
    assert r["text"] == "Added 1 line, removed 1 line\n  a = 1\n -b = 2\n +b = 20\n  c = 3", "a plain-text copy for anything that shows text only"
    # with Claude Code's structured patch: its numbers
    _w(f, [A(_edit("b = 2", "b = 20")), dict(U([{"type": "tool_result", "tool_use_id": "e1", "content": "ok"}]), toolUseResult={
        "structuredPatch": [{"oldStart": 7, "oldLines": 3, "newStart": 7, "newLines": 3, "lines": [" a = 1", "-b = 2", "+b = 20", " c = 3"]}]})])
    r = transcript.console_view(str(f))[1]
    assert [(x["op"], x["n"], x["w"]) for x in r["rows"][1:]] == [(" ", 7, 2), ("-", 8, 2), ("+", 8, 2), (" ", 9, 2)], r["rows"]


def test_console_view_shows_a_write_as_its_first_lines_and_a_multiedit_as_its_changes(tmp_path):
    f = tmp_path / "t.jsonl"
    _w(f, [A({"type": "tool_use", "id": "w1", "name": "Write", "input": {"file_path": "/x/new.txt", "content": "one\ntwo\n"}}),
           U([{"type": "tool_result", "tool_use_id": "w1", "content": "File created successfully at: /x/new.txt"}]),
           A({"type": "tool_use", "id": "m1", "name": "MultiEdit", "input": {"file_path": "/x/b.py", "edits": [
               {"old_string": "x", "new_string": "y"}, {"old_string": "p\nq", "new_string": "p"}]}}),
           U([{"type": "tool_result", "tool_use_id": "m1", "content": "ok"}])])
    c = transcript.console_view(str(f))
    assert [e["kind"] for e in c] == ["tool", "result", "tool", "result"], c
    w = c[1]["rows"]
    assert "".join(t for t, _ in w[0]["r"]) == "Wrote 2 lines to /x/new.txt" and [(x["n"], x["x"]) for x in w[1:]] == [(1, "one"), (2, "two")], \
        "a new file: its lines numbered, no trailing empty line"
    m = c[3]["rows"]
    assert "".join(t for t, _ in m[0]["r"]) == "Added 1 line, removed 2 lines"
    assert [(x["op"], x["x"]) for x in m[1:]] == [("-", "x"), ("+", "y"), (" ", "p"), ("-", "q")]


def test_console_view_folds_a_long_write_and_heads_a_running_call_alone(tmp_path):
    """A running shell command is Claude Code's "● Running 1 shell command…" with "⎿ $ <command>" under it (its result decides
    later whether it stays a line of its own); a running Edit is its own pending header."""
    f = tmp_path / "t.jsonl"
    body = "\n".join(f"line {i} " + "y" * 600 for i in range(200))
    _w(f, [A({"type": "tool_use", "id": "w1", "name": "Write", "input": {"file_path": "/x/big.txt", "content": body}}),
           U([{"type": "tool_result", "tool_use_id": "w1", "content": "ok"}]),
           A({"type": "tool_use", "id": "b1", "name": "Bash", "input": {"command": "git diff"}}),
           A({"type": "tool_use", "id": "e3", "name": "Edit", "input": {"file_path": "/x/d.py", "old_string": "same", "new_string": "same"}})])
    c = transcript.console_view(str(f))
    assert [(e["kind"], e.get("status")) for e in c] == [("tool", "ok"), ("result", None), ("group", None), ("tool", "pending")], c
    assert c[2]["active"] is True and c[2]["text"] == "Running 1 shell command…" and c[2]["cmds"] == ["$ git diff"], c[2]
    r = c[1]
    assert len(r["rows"]) == 1 + 10 and r["more"] == 190, "Claude Code: the first ten lines, '… +190 lines'"
    assert sum(len(x["x"]) for x in r["rest"]) <= 6000 and r["cut"] == 190 - len(r["rest"]), "a click opens what fits; the rest stays in the session's console"
    assert len(r["text"]) <= transcript.RESULT_MAX + 40


def test_conversation_marks_working_turn_when_busy(tmp_path):
    f = tmp_path / "t.jsonl"
    _w(f, [U("build it"), A(T("Writing tests first:"), TOOL), U([RESULT])])
    conv = transcript.conversation(str(f), busy=True)
    rid = conv[-1].get("id")   # CFG-1371: the turn's first row with text (no uuid here: its hash)
    assert rid and rid.startswith("h"), conv[-1]
    assert conv[-1] == {"role": "assistant", "text": "Writing tests first:", "working": True, "ts": "2026-12-03T07:00:05Z", "id": rid}
    assert transcript.conversation(str(f), busy=False)[-1]["role"] == "assistant"


# CFG-1331: a message typed while the session is mid-turn is NOT a `user` row. Claude Code writes a queue-operation
# enqueue + remove (reason absorbed_mid_turn) and an `attachment` row {type: queued_command, prompt, origin: human}
# (measured in a real transcript 2026-12-06, rows 409-412) — so AFOS never saw it and kept its grey copy for good.
def Q(op, text, **kw):
    return dict({"type": "queue-operation", "operation": op, "timestamp": "2026-12-03T07:00:06Z", "content": text}, **kw)


def QC(text, kind="human", mode="prompt"):
    return {"type": "attachment", "timestamp": "2026-12-03T07:00:06Z",
            "attachment": {"type": "queued_command", "prompt": text, "commandMode": mode, "origin": {"kind": kind}}}


def test_mid_turn_message_counts_as_his_message(tmp_path):
    f = tmp_path / "t.jsonl"
    msg = "also afos cfg chat is still displaying an old message of mine in gray"
    _w(f, [U("fix the restart"), A(T("Reading the log:"), TOOL), U([RESULT]),
           Q("enqueue", msg), Q("remove", msg, reason="absorbed_mid_turn"), QC(msg),
           A(T("Noted, filing it."), TOOL), U([RESULT]), A(T("Both done."))])
    conv = transcript.conversation(str(f))
    assert [(m["role"], m["text"]) for m in conv] == [
        ("user", "fix the restart"), ("assistant", "Reading the log:"),
        ("user", msg), ("assistant", "Both done.")], "his mid-turn line appears once, where it was absorbed"
    console = transcript.console_view(str(f))
    assert [m["text"] for m in console if m["kind"] == "user"] == ["fix the restart", msg]


def test_queued_command_not_from_him_is_not_his_message(tmp_path):
    f = tmp_path / "t.jsonl"
    _w(f, [U("go"), A(T("ok")), QC("<task-notification>x</task-notification>", kind="task-notification"),
           QC("/compact", mode="bash")])
    assert [m["text"] for m in transcript.conversation(str(f)) if m["role"] == "user"] == ["go"]
    assert [m["text"] for m in transcript.console_view(str(f)) if m["kind"] == "user"] == ["go"]


# CFG-1322 (the DEV 2026-12-06: "answers should be shown in summary in the chat after answering"): an answered AskUserQuestion
# round shows in the chat where it happened, built from the transcript — the tool_use and its tool_result as Claude Code
# 2.1.280 writes them (rows measured 2026-12-06 in cfg's and alpha's transcripts). Before, conversation() skipped every user
# row holding a tool_result, so the round and its answers never appeared.
Q1 = {"question": "Q-PRIO-1327-1328: two new items, both proposed at P1. OK?", "header": "Q-PRIO-1327", "multiSelect": False,
      "options": [{"label": "Both P1 (Recommended)", "description": "x"}, {"label": "1327 P1, 1328 P2", "description": "y"}]}
Q2 = {"question": "Q-NEXT-AFOS: what should I build first today?", "header": "Q-NEXT-AFOS", "multiSelect": True,
      "options": [{"label": "A console set (Recommended)", "description": "a"}, {"label": "B all question kinds", "description": "b"}]}


def ASK(qid, *qs):
    return {"type": "assistant", "timestamp": "2026-12-06T10:37:43Z", "message": {"role": "assistant", "content": [
        T("Two short ones."), {"type": "tool_use", "id": qid, "name": "AskUserQuestion", "input": {"questions": list(qs)}}]}}


def ANSWERED(qid, qs, answers, content=None):
    """The real shape: content "Your questions have been answered: …" (or "The user answered: …"), toolUseResult {questions, answers}."""
    return {"type": "user", "timestamp": "2026-12-06T10:39:04Z", "message": {"role": "user", "content": [
        {"type": "tool_result", "tool_use_id": qid, "content": content or "Your questions have been answered: " + ", ".join(f'"{q}"="{a}"' for q, a in answers.items())}]},
        "toolUseResult": {"questions": list(qs), "answers": answers, "annotations": {}}}


def test_conversation_shows_an_answered_round_where_it_happened(tmp_path):
    f = tmp_path / "t.jsonl"
    answers = {Q1["question"]: "Both P1 (Recommended)", Q2["question"]: "A console set (Recommended), B all question kinds, the other two later"}
    _w(f, [U("go on"), ASK("toolu_1", Q1, Q2), ANSWERED("toolu_1", [Q1, Q2], answers), A(T("Priorities recorded."))])
    conv = transcript.conversation(str(f))
    assert [m["role"] for m in conv] == ["user", "assistant", "answers", "assistant"], conv
    assert conv[1]["text"] == "Two short ones.", "the text that led to the question is shown before it"
    s = conv[2]
    assert s["outcome"] == "answered" and s["ts"] == "2026-12-06T10:39:04Z" and s["id"] == "toolu_1"
    assert s["items"] == [{"q": "Q-PRIO-1327", "a": "Both P1 (Recommended)", "skipped": False},
                          {"q": "Q-NEXT-AFOS", "a": "A console set (Recommended), B all question kinds, the other two later", "skipped": False}]
    assert conv[3]["text"] == "Priorities recorded."


def test_conversation_marks_a_skipped_question_and_falls_back_to_the_content(tmp_path):
    f = tmp_path / "t.jsonl"
    # a question without a header is named by its text, cut; a question missing from `answers` got no answer (Q-1322-SKIP)
    q = dict(Q2, header="")
    _w(f, [U("go"), ASK("toolu_2", Q1, q), ANSWERED("toolu_2", [Q1, q], {Q1["question"]: "Both P1 (Recommended)"})])
    s = transcript.conversation(str(f))[-1]
    assert s["role"] == "answers" and s["outcome"] == "answered"
    assert s["items"][1] == {"q": "Q-NEXT-AFOS: what should I build first today?", "a": None, "skipped": True}
    # no toolUseResult (an older row): the "Q"="A" pairs of the content are read instead
    row = ANSWERED("toolu_3", [Q1], {Q1["question"]: "1327 P1, 1328 P2"})
    del row["toolUseResult"]
    _w(f, [U("go"), ASK("toolu_3", Q1), row])
    s = transcript.conversation(str(f))[-1]
    assert s["items"] == [{"q": "Q-PRIO-1327", "a": "1327 P1, 1328 P2", "skipped": False}]


def test_conversation_shows_declined_and_chatted_rounds(tmp_path):
    f = tmp_path / "t.jsonl"
    chat = ("The user doesn't want to proceed with this tool use. The tool use was rejected (eg. if it was a file edit, the new_string was NOT "
            "written to the file). To tell you how to proceed, the user said:\nThe user wants to clarify these questions.\n    This means they may "
            "have additional information, context or questions for you.\n\n    Questions asked:\n- \"Q-PRIO-1327-1328: two new items, both proposed at P1. OK?\"\n  (No answer provided)")
    _w(f, [U("go"), ASK("toolu_4", Q1),
           {"type": "user", "timestamp": "2026-12-06T11:00:00Z", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "toolu_4", "is_error": True, "content": chat}]},
            "toolUseResult": "Error: " + chat},
           U("what I meant was the other order"),
           ASK("toolu_5", Q2),
           {"type": "user", "timestamp": "2026-12-06T11:01:00Z", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "toolu_5", "content": "User declined to answer questions"}]}}])
    conv = transcript.conversation(str(f))
    roles = [(m["role"], m.get("outcome")) for m in conv]
    assert roles == [("user", None), ("assistant", None), ("answers", "chat"), ("user", None), ("assistant", None), ("answers", "declined")], roles
    assert conv[2]["items"] == [{"q": "Q-PRIO-1327", "a": None, "skipped": True}]
    assert conv[5]["items"] == [{"q": "Q-NEXT-AFOS", "a": None, "skipped": True}]


def test_conversation_shows_a_denied_tool_as_one_line(tmp_path):
    f = tmp_path / "t.jsonl"
    deny = "The user doesn't want to proceed with this tool use. The tool use was rejected (eg. if it was a file edit, the new_string was NOT written to the file). STOP what you are doing and wait for the user to tell you how to proceed."
    _w(f, [U("rm it"), A(T("Removing:"), {"type": "tool_use", "id": "toolu_b", "name": "Bash", "input": {"command": "rm -rf build"}}),
           U([{"type": "tool_result", "tool_use_id": "toolu_b", "is_error": True, "content": deny}]), A(T("Stopped."))])
    conv = transcript.conversation(str(f))
    assert [m["role"] for m in conv] == ["user", "assistant", "answers", "assistant"]
    assert conv[2]["outcome"] == "denied" and conv[2]["items"] == [] and conv[2]["text"] == "Bash(rm -rf build)"
    # an ordinary tool result stays invisible
    _w(f, [U("ls"), A(T("Listing:"), TOOL), U([RESULT]), A(T("Done."))])
    assert [m["role"] for m in transcript.conversation(str(f))] == ["user", "assistant"]


def test_conversation_limit_and_missing_file(tmp_path):
    f = tmp_path / "t.jsonl"
    _w(f, [e for i in range(30) for e in (U(f"q{i}"), A(T(f"a{i}")))])
    conv = transcript.conversation(str(f), limit=4)
    assert [m["text"] for m in conv] == ["q28", "a28", "q29", "a29"]
    assert transcript.conversation(str(tmp_path / "none.jsonl")) == []


def test_session_file_finds_transcript_via_proc_and_config(tmp_path):
    proc, cc = tmp_path / "proc", tmp_path / "cc"
    (proc / "42").mkdir(parents=True)
    (proc / "42" / "environ").write_bytes(b"HOME=/x\0CLAUDE_CONFIG_DIR=" + str(cc).encode() + b"\0")
    (cc / "sessions").mkdir(parents=True)
    (cc / "sessions" / "42.json").write_text('{"sessionId": "abc-123", "cwd": "/w"}')
    (cc / "projects" / "-w").mkdir(parents=True)
    (cc / "projects" / "-w" / "abc-123.jsonl").write_text("")
    assert transcript.session_file(42, proc_dir=str(proc), default_cc=str(tmp_path / "other")) == \
        str(cc / "projects" / "-w" / "abc-123.jsonl")
    assert transcript.session_file(43, proc_dir=str(proc), default_cc=str(cc)) is None
