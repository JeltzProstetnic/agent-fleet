"""CFG-1380 (with CFG-1378 inside) — the DEV 2026-12-08: "try to get to a point where the afos console and the agent fleet / claude
code console show the same information in the same way"; "some code excerpts that the original console shows diff colored are
shown black and white in the afos console"; "the afos console also seems to show stuff the original console hides"; "make
better tests. these obvious differences should have been easy to catch with tests".

The reference is Claude Code 2.1.280's NORMAL view (not the ctrl+o transcript view). Its conventions were read from the
source bundled in the installed binary (~/.cc-mirror/mclaude/npm/node_modules/@anthropic-ai/claude-code/bin/claude.exe,
2026-12-08): results fold to 3 lines (4 when exactly one more) with "… +N lines (ctrl+o to expand)"; consecutive reads and
searches — Read, Grep, Glob and Bash commands made only of find/grep/rg/ag/ack/locate/which/whereis, cat/head/tail/less/more/
wc/stat/file/strings/jq/awk/cut/sort/uniq/tr, ls/tree/du (echo/printf/true/false/: are neutral) — and MCP calls collapse into
one dim line "Searched for N patterns, read N files, listed N directories, called <server>"; an Edit is "Update(path)" with
"Added N lines, removed N lines" and a numbered diff (gutter = width of the largest number + 1); a Write that creates is
"Wrote N lines to path" with the first 10 lines; thinking, meta rows, attachments, turn_duration and stop-hook rows are hidden.
Since 2026-12-09 the reference is Claude Code's REAL screen: tests/test_ccconsole_real.py pairs rows of the fleet's own cfg
session with the lines Claude Code drew for them (read from a terminal log). It corrected the rules read from the source: a
shell command collapses into "Ran N shell commands" unless it changed files (then it is drawn whole, with "Updated <file>
(+a -r)" and the diff), a fold line is "… +N lines" with no key hint, a Write's preview has one space after the number, a
Monitor is "Monitor started · task <id> · timeout <s>s", a task notification is a ● line with its summary, a SendMessage is
its result line alone, an answered question is "User answered Claude's questions:" with "· question → answer", ToolSearch and
ListAgents draw nothing, a turn ending with background agents running is "✻ Waiting for N background agents to finish".

All on the public entry point transcript.console_view, so each test also says what the old console got wrong."""
import collections
import glob
import json
import os
import re

import pytest

import ccfixture
from aos import ansi, transcript

HERE = os.path.dirname(os.path.abspath(__file__))
FIXTURES = os.path.join(HERE, "fixtures")
ESC = "\x1b"
REAL = os.path.expanduser("~/.cc-mirror/mclaude/config/projects")


def _console(tmp_path):
    return transcript.console_view(str(ccfixture.write(tmp_path / "t.jsonl")), limit=1000)


def _rt(runs):
    return "".join(t for t, _ in runs or [])


def row_text(r):
    """One result row as the console draws it (tests/fixtures/cc_console_golden.txt is the page's whole drawing)."""
    t = r.get("t")
    if t in ("o", "s"):
        return _rt(r.get("r"))
    if t == "d":
        gut = (str(r["n"]) if r.get("n") is not None else "").rjust(r.get("w", 0))
        return f"{gut} {r['op'] if r['op'] in '+-' else ' '}{r['x']}"
    if t == "c":
        return f"{str(r['n']).rjust(r.get('w', 0))} {r['x']}"
    if t == "t":
        return ("☒ " if r.get("st") == "completed" else "☐ ") + r["x"]
    if t == "sep":
        return "..."
    return ""


def visible(e):
    """What the page shows of an entry without a click. An old {kind, text} entry shows its whole text."""
    k = e.get("kind")
    if k == "result" and "rows" in e:
        out = [row_text(r) for r in e["rows"]]
        if e.get("more"):
            out.append(f"… {e['more']} more lines" if e.get("fold") == "more" else f"… +{e['more']} lines")
        return "\n".join(out)
    if k == "group" and "parts" in e:
        return _rt(e["parts"])
    if k == "notice":
        return f"{e.get('label', '')} {e.get('text', '')}"
    return str(e.get("text", ""))


def markers(text, kind):
    """The fixture's SHOWN-… / HIDDEN-… markers in a text."""
    return sorted(set(re.findall(kind + r"-[\w-]+", text)))


def every_string(o):
    if isinstance(o, str):
        yield o
    elif isinstance(o, dict):
        for v in o.values():
            yield from every_string(v)
    elif isinstance(o, list):
        for v in o:
            yield from every_string(v)


# ---------------------------------------------------------------- 1. kind coverage ----------------------------------------
def _tool_name(n):
    return "mcp" if str(n).startswith("mcp__") else n


def structural_kinds(rows):
    """Every structural kind in transcript rows — entry type, block type, tool, tool_result content type, the toolUseResult's
    shape per tool, attachment and system kinds. Structure only: no content is kept."""
    ks, names = set(), {}
    for e in rows:
        if not isinstance(e, dict):
            continue
        t = e.get("type")
        ks.add(("entry", t))
        if t == "attachment":
            ks.add(("attachment", (e.get("attachment") or {}).get("type")))
        if t == "system":
            ks.add(("system", e.get("subtype")))
        c = (e.get("message") or {}).get("content")
        if isinstance(c, str):
            ks.add(("block", t, "str"))
        for b in c if isinstance(c, list) else []:
            if not isinstance(b, dict):
                continue
            ks.add(("block", t, b.get("type")))
            if b.get("type") == "tool_use":
                names[b.get("id")] = _tool_name(b.get("name"))
                ks.add(("tool", _tool_name(b.get("name"))))
            if b.get("type") == "tool_result":
                for x in b.get("content") if isinstance(b.get("content"), list) else []:
                    if isinstance(x, dict):
                        ks.add(("result-content", x.get("type")))
                r = e.get("toolUseResult")
                if r is not None:
                    shape = f"dict:{r.get('type')}" if isinstance(r, dict) and isinstance(r.get("type"), str) else type(r).__name__
                    ks.add(("result-shape", names.get(b.get("tool_use_id"), "?"), shape))
    return ks


def _missing(kinds):
    from aos import ccconsole
    return sorted((k for k in kinds if ccconsole.path_of(k) is None), key=str)


def test_every_kind_of_the_fixture_has_a_declared_console_path():
    kinds = structural_kinds(ccfixture.rows())
    assert len(kinds) >= 90, f"the fixture should carry every kind the inventory found, has {len(kinds)}"
    missing = _missing(kinds)
    print(f"fixture kinds: {len(kinds)}, without a console path: {len(missing)}")
    assert missing == [], f"no console path declared for: {missing}"


@pytest.mark.skipif(not os.path.isdir(REAL), reason="no Claude Code transcripts on this machine")
def test_every_kind_of_the_real_transcripts_has_a_declared_console_path():
    """Read-only, structure only, the 60 newest transcripts: a kind Claude Code started writing that the console does not know
    fails here and names itself — instead of falling through to plain text on the user's screen."""
    kinds, n = set(), 0
    for f in sorted(glob.glob(os.path.join(REAL, "*", "*.jsonl")), key=os.path.getmtime, reverse=True)[:60]:
        n += 1
        rows = []
        with open(f, encoding="utf-8", errors="replace") as fh:
            for line in fh:
                try:
                    rows.append(json.loads(line))
                except ValueError:
                    pass
        kinds |= structural_kinds(rows)
    missing = _missing(kinds)
    print(f"real transcripts: {n}, kinds: {len(kinds)}, without a console path: {len(missing)}")
    assert missing == [], f"no console path declared for: {missing}"


# ---------------------------------------------------------------- 2. golden parity ----------------------------------------
def _by_kind(c, kind):
    return [e for e in c if e["kind"] == kind]


def _result_of(c, header_text, k=1):
    i = next(i for i, e in enumerate(c) if e["kind"] == "tool" and e["text"] == header_text)
    assert c[i + k]["kind"] == "result", (header_text, k, c[i + k])
    return c[i + k]


PYTEST_CMD = "Bash(pytest -q --color=yes tests || true)"
GIT_CMD = "Bash(sed -i 's/> 0/>= 0/' src/guard.py && git diff --color=always)"
LS_CMD = "Bash(touch tests/__init__.py && ls --color=always -F tests)"


def test_tool_headers_are_claude_codes(tmp_path):
    """● Name(arg): Edit is Update, Write is Write, TodoWrite is 'Update Todos', WebFetch is Fetch, an Agent is its subagent
    type (general-purpose: Agent) with its description, a Monitor its description, TaskStop is 'Stop Task', an answered
    question is 'User answered Claude's questions:'; a path is relative to the session's directory; the dot's state comes from
    the result. Not here: a shell command that changed nothing, a read, a search, an MCP call (one collapsed line each run),
    a SendMessage (its result line alone), ToolSearch and ListAgents (nothing on screen)."""
    c = _console(tmp_path)
    got = [(e.get("name"), e.get("arg"), e.get("status")) for e in _by_kind(c, "tool")]
    assert got == [
        ("Bash", "pytest -q --color=yes tests || true", "ok"),
        ("Update", "src/guard.py", "ok"),
        ("Update", "src/missing.py", "error"),
        ("Bash", "sed -i 's/> 0/>= 0/' src/guard.py && git diff --color=always", "ok"),
        ("Write", "NOTE.md", "ok"),
        ("Update Todos", "", "ok"),
        ("Bash", "touch tests/__init__.py && ls --color=always -F tests", "ok"),
        ("Bash", "make colours", "ok"),
        ("Bash", "make four", "ok"),
        ("Fetch", "https://example.org/x", "ok"),
        ("Web Search", "SHOWN-websearch", "ok"),
        ("Agent", "SHOWN-agent", "ok"),
        ("fable", "SHOWN-agent-sync", "ok"),
        ("Monitor", "watch the log", "ok"),
        ("Stop Task", "", "ok"),
        ("User answered Claude's questions:", "", "ok"),
        ("Skill", "SHOWN-skill", "ok"),
        ("CronCreate", "SHOWN-cron", "ok"),
        ("CronDelete", "", "ok"),
        ("SubagentHandback", "", "ok"),
        ("EnterWorktree", "", "ok"),
        ("Update", "src/b.py", "ok"),
        ("NotebookEdit", "", "ok"),
    ], got
    texts = [e["text"] for e in _by_kind(c, "tool")]
    assert texts[0] == PYTEST_CMD and texts[5] == "Update Todos" and texts[11] == "Agent(SHOWN-agent)", texts
    assert not any(e["kind"] == "tool" and e["name"] in ("SendMessage", "ToolSearch", "ListAgents", "AskUserQuestion", "TaskStop") for e in c)


def test_a_bash_result_folds_to_three_lines_keeps_its_colours_and_drops_the_reminder(tmp_path):
    r = _result_of(_console(tmp_path), PYTEST_CMD)
    assert r["tone"] is None
    assert [row_text(x) for x in r["rows"]] == [ansi.plain(l) for l in ccfixture.PYTEST.split("\n")[:3]], r["rows"]
    assert r["rows"][0]["r"] == [["F", {"fg": 1}], [".", {"fg": 2}], [" " * 71 + "[100%]", {"fg": 1}]], "pytest's red F and green dot"
    assert r["more"] == 10, "Claude Code: 13 lines → 3 shown, '… +10 lines'"
    rest = [row_text(x) for x in r["rest"]]
    assert rest[-2:] == ["FAILED tests/test_guard.py::test_zero - assert False", "1 failed, 1 passed in 0.03s"] and len(rest) == 10, rest
    failed = r["rest"][-2]["r"]
    assert failed[0] == ["FAILED", {"fg": 1}] and failed[2] == ["test_zero", {"b": 1}], failed
    assert not any("system-reminder" in s or "HIDDEN-REMINDER" in s for s in every_string(r)), "a reminder in a tool result is never shown"
    assert "fold" not in r, "an output folds as '… +N lines'"


def test_a_shell_command_that_changed_files_shows_them_under_its_output(tmp_path):
    """Claude Code's Bash result (its renderer, read from the binary 2026-12-09): the output, then for each file of
    bashEditDiff "Created|Updated|Deleted <path> (+a -r)" with the numbered diff — 40 lines, then "… N more lines" — then
    "… N more files changed"; a created empty file is "(+0 -0)" with nothing under it; no "(No output)" beside a diff."""
    c = _console(tmp_path)
    created = _result_of(c, PYTEST_CMD, 2)
    assert [row_text(x) for x in created["rows"]] == ["Created tests/.pytest_cache/v/cache/lastfailed (+3 -0)", " 1 +{", ' 2 +  "tests/test_guard.py::test_zero": true', " 3 +}"], created["rows"]
    assert created["rows"][0]["r"][1] == ["tests/.pytest_cache/v/cache/lastfailed", {"b": 1}], "the path is bold, as Claude Code draws it"
    assert created.get("fold") == "more" and created["more"] == 0
    git = _result_of(c, GIT_CMD, 2)
    assert [row_text(x) for x in git["rows"]] == ["Updated src/guard.py (+1 -1)", " 1  def ok(n):", " 2 -    return n > 0", " 2 +    return n >= 0"], git["rows"]
    assert [(x["op"], x["n"]) for x in git["rows"][1:]] == [(" ", 1), ("-", 2), ("+", 2)]
    empty = _result_of(c, LS_CMD, 2)
    assert [row_text(x) for x in empty["rows"]] == ["Created tests/__init__.py (+0 -0)"], empty
    more = _result_of(c, "Bash(make colours)", 3)
    assert [row_text(x) for x in _result_of(c, "Bash(make colours)", 2)["rows"]] == ["Updated build.log (+1 -0)", " 1 +SHOWN-built"]
    assert [row_text(x) for x in more["rows"]] == ["… 2 more files changed"] and more["tone"] == "dim", more
    ids = [e["id"] for e in c if e["kind"] == "result"]
    assert len(ids) == len(set(ids)), "every result block keeps its own stable id (CFG-1368)"


def test_four_lines_show_whole_a_command_that_changed_nothing_is_one_dim_line(tmp_path):
    c = _console(tmp_path)
    four = _result_of(c, "Bash(make four)")
    assert [row_text(x) for x in four["rows"]] == ["SHOWN-l1", "SHOWN-l2", "SHOWN-l3", "SHOWN-l4"] and four["more"] == 0, "one more line: no fold"
    assert not any(e["kind"] == "tool" and e["text"] == "Bash(true)" for e in c), "a Bash with no bashEditDiff is never its own line"
    alone = [e for e in _by_kind(c, "group") if visible(e) == "Ran 1 shell command"]
    assert len(alone) == 1 and alone[0]["members"] == ["Bash(true)"], _by_kind(c, "group")


def test_an_edit_is_an_update_with_claude_codes_numbered_diff(tmp_path):
    r = _result_of(_console(tmp_path), "Update(src/guard.py)")
    assert [row_text(x) for x in r["rows"]] == ["Added 1 line, removed 1 line", " 1  def ok(n):", " 2 -    return n > 0", " 2 +    return n >= 0"], r["rows"]
    assert r["rows"][0]["r"] == [["Added ", None], ["1", {"b": 1}], [" line, removed ", None], ["1", {"b": 1}], [" line", None]]
    assert [(x["op"], x["n"]) for x in r["rows"][1:]] == [(" ", 1), ("-", 2), ("+", 2)]
    assert not any("HIDDEN-EDIT-ACK" in s for s in every_string(r)), "the tool's 'has been updated' text is not what the console shows"


def test_a_write_shows_its_first_ten_lines_numbered(tmp_path):
    r = _result_of(_console(tmp_path), "Write(NOTE.md)")
    rows = [row_text(x) for x in r["rows"]]
    assert rows[0] == "Wrote 12 lines to NOTE.md" and rows[1:4] == ["  1 # Note", "  2 ", "  3 Zero counts as ok now."], rows
    assert rows[-1] == " 10 - SHOWN-note line 10" and len(rows) == 11 and r["more"] == 2, rows
    assert "fold" not in r, "a Write's rest is '… +N lines' (captured: '… +70 lines' under an 80-line file)"


def test_an_edit_that_failed_shows_its_error_red_under_the_header(tmp_path):
    c = _console(tmp_path)
    tool = next(e for e in c if e["kind"] == "tool" and e["text"] == "Update(src/missing.py)")
    r = _result_of(c, "Update(src/missing.py)")
    assert tool["status"] == "error" and r["tone"] == "error"
    assert [row_text(x) for x in r["rows"]] == ["String to replace not found in file. SHOWN-edit-error", "String: x"], r["rows"]


def test_monitor_agents_messages_questions_search_and_stop_as_claude_code_draws_them(tmp_path):
    """Captured 2026-12-09: ● Monitor(description) ⎿ "Monitor started · task <id> · timeout <s>s"; ● <type>(description) ⎿
    "Backgrounded agent" (the terminal adds "(↓ to manage · ctrl+o to expand)"); a SendMessage is its result's `display` as a
    ⎿ line with no header; ● User answered Claude's questions: ⎿ "· question → answer"; ● Stop Task ⎿ "<command> · stopped";
    ToolSearch and ListAgents nothing. From the binary's strings, not a capture: a synchronous agent's "Done (N tool uses ·
    N tokens · duration)", a web search's "Did N searches in Ns"."""
    c = _console(tmp_path)
    assert [row_text(x) for x in _result_of(c, "Monitor(watch the log)")["rows"]] == ["Monitor started · task t · timeout 1800s"]
    assert [row_text(x) for x in _result_of(c, "Agent(SHOWN-agent)")["rows"]] == ["Backgrounded agent"]
    assert [row_text(x) for x in _result_of(c, "fable(SHOWN-agent-sync)")["rows"]] == ["Done (7 tool uses · 12.3k tokens · 1m 5s)"]
    sent = c[c.index(_result_of(c, "Monitor(watch the log)")) + 1]
    assert sent["kind"] == "result" and [row_text(x) for x in sent["rows"]] == ["“SHOWN-sent” → sent to peer"], sent
    assert [row_text(x) for x in _result_of(c, "User answered Claude's questions:")["rows"]] == ["· Which one? SHOWN-question → a"]
    assert [row_text(x) for x in _result_of(c, "Stop Task")["rows"]] == ["tail -f log · stopped"]
    assert [row_text(x) for x in _result_of(c, "Web Search(SHOWN-websearch)")["rows"]] == ["Did 1 search in 2s"]
    assert not any("HIDDEN-toolsearch" in s or "HIDDEN-listing" in s for s in every_string(c))


def test_task_notifications_are_dotted_lines_and_a_turn_waits_for_its_background_agents(tmp_path):
    """Captured 2026-12-09: a user row holding <task-notification> draws as "● <summary>", an agent's end with "· <duration>"
    (its usage's duration_ms); a turn_duration row with pendingBackgroundAgentCount draws "✻ Waiting for N background agents
    to finish" (Claude Code's own comment in the binary: "REPL renders the 'Done in Ns' / 'Waiting for N agents' line. From
    internal SystemMessage 'turn_duration'"). Neither is a CFG-1369 notice any more."""
    c = _console(tmp_path)
    assert [e["text"] for e in _by_kind(c, "event")] == ['Monitor event: "SHOWN-event"', 'Agent "SHOWN-agent" finished · 2m 5s', "Stop hook feedback"]
    assert [e["text"] for e in _by_kind(c, "wait")] == ["Waiting for 2 background agents to finish"]
    i = next(i for i, e in enumerate(c) if e["kind"] == "assistant" and "SHOWN-WAITING" in e["text"])
    assert [e["kind"] for e in c[i + 1:i + 5]] == ["wait", "event", "event", "event"], [e["kind"] for e in c[i:i + 6]]
    assert not any(e["kind"] == "notice" and e["label"] == "background task" for e in c)


def test_todos_are_a_checklist(tmp_path):
    r = _result_of(_console(tmp_path), "Update Todos")
    assert [(x["st"], row_text(x)) for x in r["rows"]] == [
        ("completed", "☒ Write the failing test"), ("in_progress", "☐ Fix the guard"), ("pending", "☐ Run the suite")], r["rows"]


def test_reads_and_searches_collapse_into_one_dim_line(tmp_path):
    c = _console(tmp_path)
    g = _by_kind(c, "group")
    assert [visible(e) for e in g] == ["Searched for 3 patterns, read 1 file, listed 1 directory, ran 1 shell command", "Ran 1 shell command",
                                       "Called context7", "Read 1 file"], [visible(e) for e in g]
    assert g[0]["parts"][1] == ["3", {"b": 1}], "the counts are bold, as Claude Code draws them"
    assert g[0]["members"] == ["Bash(grep -rn 'HIDDEN-GREP-CMD' src)", "Read(src/guard.py)", 'Search(pattern: "HIDDEN-GREP-PATTERN", path: "src")',
                               'Search(pattern: "**/*.py")', "Bash(ls src)", "Bash(python3 -c 'print(1)')"], "what a click shows (the ctrl+o view's headers)"
    assert not any(e["kind"] == "tool" and e["text"].startswith(("Read(", "Search(")) for e in c), "no read or search is its own line"
    assert not any("HIDDEN-PY-OUTPUT" in s for s in every_string(c)), "a collapsed command's output is not on screen"


def test_command_rows_interrupts_and_the_bash_mode_look_like_claude_codes(tmp_path):
    c = _console(tmp_path)
    users = [(e.get("mode"), e["text"]) for e in _by_kind(c, "user")]
    assert users == [(None, "/model opus"), (None, "run the failing test SHOWN-PROMPT"), ("bash", "echo SHOWN-bang"),
                     (None, "and a document please [Image #1]")], users
    notices = [(e["label"], e["text"]) for e in _by_kind(c, "notice")]
    assert notices == [("command output", "Set model to SHOWN-OPUS"), ("command output", "SHOWN-SYSCMD")], notices   # CFG-1369 stays
    texts = [visible(e) for e in c]
    assert "Interrupted · What should Claude do instead?" in texts and "SHOWN-bang-out" in texts, texts


# ---------------------------------------------------------------- 3. colour fidelity --------------------------------------
def test_coloured_output_arrives_as_styled_runs_never_as_escapes_never_without_its_colour(tmp_path):
    c = _console(tmp_path)
    git = _result_of(c, GIT_CMD)
    assert git["rows"][0]["r"] == [["diff --git a/src/guard.py b/src/guard.py", {"b": 1}]] and git["more"] == 5, git
    assert git["rest"][1]["r"] == [["@@ -1,2 +1,2 @@", {"fg": 6}]] and git["rest"][3]["r"] == [["-    return n > 0", {"fg": 1}]]
    assert git["rest"][4]["r"] == [["+    return n >= 0", {"fg": 2}]], git["rest"]
    ls = _result_of(c, LS_CMD)
    assert [x["r"] for x in ls["rows"]] == [[["__pycache__", {"b": 1, "fg": 4}], ["/", None]], [["test_guard.py", {"b": 1, "fg": 2}], ["*", None]]], ls["rows"]
    ex = _result_of(c, "Bash(make colours)")
    assert [row_text(x) for x in ex["rows"]] == ["SHOWN-orange256 SHOWN-claude  SHOWN-link", "SHOWN-dim SHOWN-italic SHOWN-under SHOWN-bg", "100% SHOWN-done"]
    assert ex["rows"][0]["r"][0] == ["SHOWN-orange256", {"fg": "#ff8700"}] and ex["rows"][0]["r"][2] == ["SHOWN-claude", {"fg": "#d77757"}], ex["rows"][0]
    assert [r for r in ex["rows"][1]["r"] if r[1]] == [["SHOWN-dim", {"d": 1}], ["SHOWN-italic", {"i": 1}], ["SHOWN-under", {"u": 1}], ["SHOWN-bg", {"bg": "#005f00"}]]
    assert not [s for s in every_string(c) if ESC in s], "no escape character anywhere in what the console gets"
    assert not [s for s in every_string(c) if "HIDDEN-TITLE" in s], "a terminal title is not output"


# ---------------------------------------------------------------- 4. nothing the normal view hides ------------------------
def test_the_console_shows_everything_claude_code_shows_and_nothing_it_hides(tmp_path):
    c = _console(tmp_path)
    shown = "\n".join(visible(e) for e in c)
    hidden, want = markers(shown, "HIDDEN"), markers(json.dumps(ccfixture.rows()), "SHOWN")
    missing = [w for w in want if w not in shown]
    print(f"shown: {len(want) - len(missing)} of {len(want)} SHOWN- markers; HIDDEN- markers on screen: {len(hidden)}")
    assert hidden == [], f"the console shows what Claude Code's normal view hides: {hidden}"
    assert missing == [], f"the console does not show what Claude Code shows: {missing}"
    for glyph in ("▸", "└"):
        assert glyph not in json.dumps(c, ensure_ascii=False), f"{glyph}: Claude Code draws ● and ⎿"


# ---------------------------------------------------------------- 5. the contract the page renders ------------------------
def test_the_console_of_the_fixture_is_the_committed_contract(tmp_path):
    """tests/fixtures/cc_console_entries.json is what the page (tests/conview.test.mjs) renders into
    tests/fixtures/cc_console_golden.txt — this keeps the two sides on one fixture."""
    with open(os.path.join(FIXTURES, "cc_console_entries.json"), encoding="utf-8") as fh:
        want = json.load(fh)
    got = _console(tmp_path)
    assert got == want, json.dumps(got, ensure_ascii=False)[:3000]
    assert collections.Counter(e["kind"] for e in got) == collections.Counter(e["kind"] for e in want)
