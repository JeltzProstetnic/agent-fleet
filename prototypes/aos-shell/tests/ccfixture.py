"""CFG-1380: one synthetic Claude Code transcript with one example of every structural kind found in the real transcripts
(entry types, content-block types, tool names, toolUseResult shapes, attachment and system kinds — inventoried 2026-12-08 over
400 transcripts by structure only, content never kept). Every line of content is invented. Markers in the content say what
Claude Code 2.1.280's NORMAL view (not the ctrl+o transcript view) does with it: SHOWN-… must be visible in the AFOS console,
HIDDEN-… never (a thinking block, a meta row, a hook's attachment, a reminder inside a tool result, the output of a grouped
search, a result line beyond the three-line fold, the output of a shell command that changed no file …). The coloured outputs
are real captures (pytest --color=yes, git diff --color=always, ls --color=always) of an invented two-file project.

What Claude Code shows of a shell command was read from its real screen (tests/test_ccconsole_real.py, 2026-12-09): a Bash
whose result carries no bashEditDiff folds into "Ran N shell commands" — no command, no output — so the Bash rows whose output
this fixture must show carry a bashEditDiff (the file the command changed), as the real rows do.

Used by tests/test_ccconsole.py (Python side), tests/conview.test.mjs (through the committed entries) and the Chrome check."""
import json

CWD = "/home/u/proj"
TS = "2026-12-08T09:00:00Z"
# real captures (2026-12-08, this box), of /tmp/cfg1380-ansi/proj: src/guard.py `return n > 0`, tests/test_guard.py
PYTEST = ("\x1b[31mF\x1b[0m\x1b[32m.\x1b[0m\x1b[31m                                                                       [100%]\x1b[0m\n"
          "=================================== FAILURES ===================================\n"
          "\x1b[31m\x1b[1m__________________________________ test_zero ___________________________________\x1b[0m\n\n"
          "    \x1b[0m\x1b[94mdef\x1b[39;49;00m \x1b[92mtest_zero\x1b[39;49;00m():\x1b[90m\x1b[39;49;00m\n"
          ">       \x1b[94massert\x1b[39;49;00m ok(\x1b[94m0\x1b[39;49;00m)\x1b[90m\x1b[39;49;00m\n"
          "\x1b[1m\x1b[31mE       assert False\x1b[0m\n\x1b[1m\x1b[31mE        +  where False = ok(0)\x1b[0m\n\n"
          "\x1b[1m\x1b[31mtests/test_guard.py\x1b[0m:4: AssertionError\n"
          "\x1b[36m\x1b[1m=========================== short test summary info ============================\x1b[0m\n"
          "\x1b[31mFAILED\x1b[0m tests/test_guard.py::\x1b[1mtest_zero\x1b[0m - assert False\n"
          "\x1b[31m\x1b[31m\x1b[1m1 failed\x1b[0m, \x1b[32m1 passed\x1b[0m\x1b[31m in 0.03s\x1b[0m\x1b[0m\n")
GITDIFF = ("\x1b[1mdiff --git a/src/guard.py b/src/guard.py\x1b[m\n\x1b[1mindex 7fc058a1..80ce6b7d 100644\x1b[m\n"
           "\x1b[1m--- a/src/guard.py\x1b[m\n\x1b[1m+++ b/src/guard.py\x1b[m\n\x1b[36m@@ -1,2 +1,2 @@\x1b[m\n def ok(n):\x1b[m\n"
           "\x1b[31m-    return n > 0\x1b[m\n\x1b[32m+\x1b[m\x1b[32m    return n >= 0\x1b[m\n")
LS = "\x1b[0m\x1b[01;34m__pycache__\x1b[0m/\n\x1b[01;32mtest_guard.py\x1b[0m*\n"
# what else real Bash output carries (counted 2026-12-08): 256 and truecolour SGR, OSC 8 links, an OSC 0 title, cursor moves
EXOTIC = ("\x1b]0;HIDDEN-TITLE\x07\x1b[?25l\x1b[38;5;208mSHOWN-orange256\x1b[0m \x1b[38;2;215;119;87mSHOWN-claude\x1b[0m"
          "\x1b[2C\x1b]8;;https://example.org\x1b\\SHOWN-link\x1b]8;;\x1b\\\x1b[K\x1b[?25h\n"
          "\x1b[2mSHOWN-dim\x1b[22m \x1b[3mSHOWN-italic\x1b[23m \x1b[4mSHOWN-under\x1b[24m \x1b[48;5;22mSHOWN-bg\x1b[49m\n"
          "50%\r100% SHOWN-done\n")
NOTE = "\n".join(["# Note", "", "Zero counts as ok now."] + [f"- SHOWN-note line {i}" for i in range(4, 11)]
                 + ["- HIDDEN-note line 11", "- HIDDEN-note line 12"]) + "\n"
REMINDER = "\n\n<system-reminder>\nHIDDEN-REMINDER: the date changed.\n</system-reminder>"
NOTIFICATION = ('<task-notification>\n<task-id>t</task-id>\n<summary>Monitor event: "SHOWN-event"</summary>\n'
                "<event>HIDDEN-event-body</event>\nIf this event is something the user would act on now, send a PushNotification.\n</task-notification>")
FINISHED = ('<task-notification>\n<task-id>a1</task-id>\n<tool-use-id>ag</tool-use-id>\n<status>completed</status>\n'
            '<summary>Agent "SHOWN-agent" finished</summary>\n<result>HIDDEN-agent-report</result>\n'
            "<usage><subagent_tokens>1</subagent_tokens><tool_uses>2</tool_uses><duration_ms>125000</duration_ms></usage>\n</task-notification>")
STOPHOOK = "<task-notification>\n<summary>Stop hook feedback</summary>\n</task-notification>\n<system-reminder>\nHIDDEN-stop-hook-reminder\n</system-reminder>"


def bash_tur(stdout, **kw):
    return dict({"stdout": stdout, "stderr": "", "interrupted": False, "isImage": False, "noOutputExpected": False}, **kw)


def edit_diff(path, lines, old_start=1, created=False, more=0):
    """A toolUseResult.bashEditDiff as Claude Code 2.1.280 writes it for a Bash that changed files (shape measured 2026-12-09)."""
    adds, dels = sum(l[:1] == "+" for l in lines), sum(l[:1] == "-" for l in lines)
    hunks = [{"oldStart": old_start, "oldLines": len(lines) - adds, "newStart": old_start, "newLines": len(lines) - dels, "lines": lines}] if lines else []
    f = {"filePath": path, "hunks": hunks}
    if created:
        f["created"] = True
    return {"files": [f], "moreFiles": more, "changedFiles": [path]}


def _row(kind, n, **kw):
    return dict({"type": kind, "uuid": f"r{n:02d}", "timestamp": TS, "cwd": CWD, "sessionId": "s-fixture"}, **kw)


def rows():
    n = iter(range(1, 999))
    U = lambda content, **kw: _row("user", next(n), message={"role": "user", "content": content}, **kw)  # noqa: E731
    A = lambda *blocks: _row("assistant", next(n), message={"role": "assistant", "content": list(blocks)})  # noqa: E731
    S = lambda sub, **kw: _row("system", next(n), subtype=sub, **kw)  # noqa: E731
    AT = lambda typ, **kw: _row("attachment", next(n), attachment=dict({"type": typ}, **kw))  # noqa: E731
    T = lambda s: {"type": "text", "text": s}  # noqa: E731
    use = lambda i_, name_, **inp: {"type": "tool_use", "id": i_, "name": name_, "input": inp}  # noqa: E731
    res = lambda i, content, **kw: dict({"type": "tool_result", "tool_use_id": i, "content": content}, **kw)  # noqa: E731
    out = []
    # rows the normal view never shows
    out += [_row(k, next(n), **kw) for k, kw in (("file-history-snapshot", {"snapshot": {}}), ("file-history-delta", {}),
            ("permission-mode", {"permissionMode": "auto"}), ("mode", {"mode": "HIDDEN-MODE"}), ("atis-latch", {}),
            ("last-prompt", {"lastPrompt": "HIDDEN-LASTPROMPT"}), ("ai-title", {"aiTitle": "HIDDEN-AITITLE"}), ("cost-state", {}),
            ("queue-operation", {"operation": "enqueue", "content": "HIDDEN-QUEUED-COPY"}))]
    out += [U("<local-command-caveat>Caveat: HIDDEN-CAVEAT</local-command-caveat>", isMeta=True)]
    # a slash command, its output (a user row and a system row), then his prompt
    out += [U("<command-name>/model</command-name>\n<command-message>model</command-message>\n<command-args>opus</command-args>"),
            U("<local-command-stdout>Set model to SHOWN-OPUS</local-command-stdout>"),
            S("local_command", content="<local-command-stdout>SHOWN-SYSCMD</local-command-stdout>", level="info")]
    out += [U("run the failing test SHOWN-PROMPT", origin={"kind": "human"})]
    out += [AT(t, content="HIDDEN-ATTACHMENT") for t in ("hook_success", "silent_turn_reminder", "edited_text_file", "deferred_tools_record",
            "prompt_snapshot", "skill_listing", "date", "deferred_tools_delta", "environment", "mcp_instructions_delta", "session_context",
            "model", "agent_listing_delta", "auto_mode", "instructions", "remote_session_change", "hook_additional_context",
            "nested_memory", "read_truncation_notice", "command_permissions")]
    out += [S(s, content="HIDDEN-SYSTEM", level=lv) for s, lv in (("turn_duration", None), ("stop_hook_summary", "suggestion"),
            ("away_summary", None), ("informational", "notice"))]
    # a shell command that changed a file (pytest wrote its cache): drawn whole — the coloured output folded, then the file
    out += [A({"type": "thinking", "thinking": "HIDDEN-THINKING", "signature": "x"}, T("I'll run **the** test, then `fix` it. SHOWN-REPLY")),
            A(use("b1", "Bash", command="pytest -q --color=yes tests || true", description="Run the tests")),
            U([res("b1", PYTEST + REMINDER)],
              toolUseResult=bash_tur(PYTEST, bashEditDiff=edit_diff(f"{CWD}/tests/.pytest_cache/v/cache/lastfailed",
                                                                     ["+{", '+  "tests/test_guard.py::test_zero": true', "+}"], created=True)))]
    # a run of reads, searches and a plain shell command: one collapsed line (a grep through Bash, Read, Grep, Glob, an ls
    # through Bash, a python one-liner through Bash)
    out += [A(use("g1", "Bash", command="grep -rn 'HIDDEN-GREP-CMD' src", description="Find it")),
            U([res("g1", "src/guard.py:2:    return n > 0 HIDDEN-GREP-OUTPUT")], toolUseResult=bash_tur("src/guard.py:2:    return n > 0 HIDDEN-GREP-OUTPUT")),
            A(use("r1", "Read", file_path=f"{CWD}/src/guard.py")),
            U([res("r1", "     1\tdef ok(n):\n     2\t    return n > 0 HIDDEN-READ-CONTENT\n")],
              toolUseResult={"type": "text", "file": {"filePath": f"{CWD}/src/guard.py", "content": "HIDDEN-READ-CONTENT", "numLines": 2, "startLine": 1, "totalLines": 2}}),
            A(use("s1", "Grep", pattern="HIDDEN-GREP-PATTERN", path="src", output_mode="files_with_matches")),
            U([res("s1", "Found 1 file\nsrc/guard.py HIDDEN-GREP-TOOL-OUTPUT")], toolUseResult={"mode": "files_with_matches", "filenames": ["src/guard.py"], "numFiles": 1}),
            A(use("s2", "Glob", pattern="**/*.py")),
            U([res("s2", "src/guard.py\nHIDDEN-GLOB-OUTPUT")], toolUseResult={"filenames": ["src/guard.py"], "numFiles": 1, "durationMs": 3, "truncated": False}),
            A(use("l1", "Bash", command="ls src", description="List src")),
            U([res("l1", "guard.py HIDDEN-LS-OUTPUT")], toolUseResult=bash_tur("guard.py HIDDEN-LS-OUTPUT")),
            A(use("p1", "Bash", command="python3 -c 'print(1)'", description="A one-liner")),
            U([res("p1", "1 HIDDEN-PY-OUTPUT")], toolUseResult=bash_tur("1 HIDDEN-PY-OUTPUT"))]
    out += [A(T("The guard is off by one. SHOWN-FIX")),
            A(use("e1", "Edit", file_path=f"{CWD}/src/guard.py", old_string="    return n > 0", new_string="    return n >= 0", replace_all=False)),
            U([res("e1", "The file /home/u/proj/src/guard.py has been updated. HIDDEN-EDIT-ACK")],
              toolUseResult={"filePath": f"{CWD}/src/guard.py", "oldString": "    return n > 0", "newString": "    return n >= 0", "originalFile": "def ok(n):\n    return n > 0\n",
                             "replaceAll": False, "userModified": False,
                             "structuredPatch": [{"oldStart": 1, "oldLines": 2, "newStart": 1, "newLines": 2, "lines": [" def ok(n):", "-    return n > 0", "+    return n >= 0"]}]}),
            # an Edit that failed: its error under the header, red
            A(use("e2", "Edit", file_path=f"{CWD}/src/missing.py", old_string="x", new_string="y", replace_all=False)),
            U([res("e2", "<tool_use_error>String to replace not found in file. SHOWN-edit-error\nString: x</tool_use_error>", is_error=True)],
              toolUseResult="Error: String to replace not found in file. SHOWN-edit-error\nString: x")]
    # a shell command that changed a file and printed a coloured diff: output and the file's diff
    out += [A(use("d1", "Bash", command="sed -i 's/> 0/>= 0/' src/guard.py && git diff --color=always", description="Show the change")),
            U([res("d1", GITDIFF)], toolUseResult=bash_tur(GITDIFF, bashEditDiff=edit_diff(f"{CWD}/src/guard.py", [" def ok(n):", "-    return n > 0", "+    return n >= 0"]))),
            A(use("w1", "Write", file_path=f"{CWD}/NOTE.md", content=NOTE)),
            U([res("w1", "File created successfully at: /home/u/proj/NOTE.md HIDDEN-WRITE-ACK")],
              toolUseResult={"type": "create", "filePath": f"{CWD}/NOTE.md", "content": NOTE, "structuredPatch": [], "originalFile": None, "userModified": False}),
            A(use("t1", "TodoWrite", todos=[{"content": "Write the failing test", "status": "completed", "activeForm": "Writing"},
                                             {"content": "Fix the guard", "status": "in_progress", "activeForm": "Fixing"},
                                             {"content": "Run the suite", "status": "pending", "activeForm": "Running"}])),
            U([res("t1", "Todos have been modified successfully. HIDDEN-TODO-ACK")], toolUseResult={"oldTodos": [], "newTodos": []}),
            # a created empty file: "(+0 -0)", no diff under it
            A(use("c1", "Bash", command="touch tests/__init__.py && ls --color=always -F tests", description="List the tests")),
            U([res("c1", LS)], toolUseResult=bash_tur(LS, bashEditDiff=edit_diff(f"{CWD}/tests/__init__.py", [], created=True))),
            # exotic escapes in the output; two more files changed than shown
            A(use("x1", "Bash", command="make colours", description="Exotic escapes")),
            U([res("x1", EXOTIC)], toolUseResult=bash_tur(EXOTIC, bashEditDiff=edit_diff(f"{CWD}/build.log", ["+SHOWN-built"], more=2))),
            A(use("f1", "Bash", command="make four", description="Four lines")),
            U([res("f1", "SHOWN-l1\nSHOWN-l2\nSHOWN-l3\nSHOWN-l4")], toolUseResult=bash_tur("SHOWN-l1\nSHOWN-l2\nSHOWN-l3\nSHOWN-l4", bashEditDiff=edit_diff(f"{CWD}/four.txt", ["+SHOWN-four"]))),
            # a shell command that changed nothing: one dim line, whatever it printed
            A(use("n1", "Bash", command="true", description="Nothing")),
            U([res("n1", "")], toolUseResult=bash_tur(""))]
    # the other tools, each as Claude Code draws it
    out += [A(use("wf", "WebFetch", url="https://example.org/x", prompt="what is it")),
            U([res("wf", "HIDDEN-FETCH-BODY")], toolUseResult={"bytes": 1234, "code": 200, "codeText": "OK", "result": "HIDDEN-FETCH-BODY", "durationMs": 5, "url": "https://example.org/x"}),
            # an MCP call collapses (Claude Code 2.1.280: "called <server>"): its arguments and its output are not on screen
            A(use("mc", "mcp__context7__query-docs", libraryId="/x/y", query="HIDDEN-mcp-arg")),
            U([res("mc", [{"type": "text", "text": "HIDDEN-mcp-1\nHIDDEN-mcp-2"}])], toolUseResult=[{"type": "text", "text": "x"}]),
            A(use("ws", "WebSearch", query="SHOWN-websearch")),
            U([res("ws", 'Web search results for query: "SHOWN-websearch"\n\nLinks: HIDDEN-ws-links')],
              toolUseResult={"query": "SHOWN-websearch", "results": [], "durationSeconds": 2.4, "searchCount": 1}),
            # a background agent (on the general-purpose type: the header says Agent), then the turn ends with two still running
            A(use("ag", "Agent", description="SHOWN-agent", prompt="HIDDEN-AGENT-PROMPT", subagent_type="general-purpose", run_in_background=True)),
            U([res("ag", [{"type": "text", "text": "Async agent launched successfully. HIDDEN-agent-launch\nagentId: a1"}])],
              toolUseResult={"isAsync": True, "status": "async_launched", "agentId": "a1", "description": "SHOWN-agent", "resolvedModel": "m", "prompt": "HIDDEN-AGENT-PROMPT"}),
            A(use("a2", "Agent", description="SHOWN-agent-sync", prompt="HIDDEN-AGENT-PROMPT", subagent_type="fable")),
            U([res("a2", [{"type": "text", "text": "HIDDEN-agent-sync-report"}])],
              toolUseResult={"status": "completed", "agentId": "a2", "content": [{"type": "text", "text": "HIDDEN-agent-sync-report"}],
                             "totalDurationMs": 65000, "totalTokens": 12345, "totalToolUseCount": 7, "prompt": "HIDDEN-AGENT-PROMPT"}),
            A(T("Both builders are off. SHOWN-WAITING")),
            S("turn_duration", durationMs=5000, messageCount=9, pendingBackgroundAgentCount=2),
            # the harness's turns: a monitor's event, an agent's end, a hook's feedback — each its summary as a ● line
            U(NOTIFICATION, origin={"kind": "task-notification"}),
            U(FINISHED, origin={"kind": "task-notification"}),
            U(STOPHOOK, origin={"kind": "task-notification"}),
            A(use("mo", "Monitor", description="watch the log", command="tail -f log", timeout_ms=1800000)),
            U([res("mo", "Monitor started (task t, expires in 30m unless the source ends first). HIDDEN-monitor-body")],
              toolUseResult={"taskId": "t", "timeoutMs": 1800000, "persistent": False}),
            # a message to another session: its result line alone, no header
            A(use("sm", "SendMessage", to="peer", message="hi HIDDEN-msg-body", summary="hi")),
            U([res("sm", [{"type": "text", "text": '{"success":true,"message":"HIDDEN-msg-ack"}'}])],
              toolUseResult={"success": True, "message": "Message queued for delivery to peer at its next tool round.", "display": "“SHOWN-sent” → sent to peer", "msg_id": "1"}),
            # nothing on screen for these two
            A(use("ts", "ToolSearch", query="HIDDEN-toolsearch", max_results=3)),
            U([res("ts", [{"type": "tool_reference", "tool_name": "HIDDEN-TOOLREF"}])], toolUseResult={"matches": ["x"], "query": "HIDDEN-toolsearch", "total_deferred_tools": 1}),
            A(use("la", "ListAgents")),
            U([res("la", "HIDDEN-listing")], toolUseResult={"listing": "HIDDEN-listing"}),
            A(use("tk", "TaskStop", task_id="t9")),
            U([res("tk", "Successfully stopped task: t9 (tail -f log) HIDDEN-stop-ack")], toolUseResult={"message": "m", "task_id": "t9", "task_type": "local_bash", "command": "tail -f log"}),
            A(use("au", "AskUserQuestion", questions=[{"question": "Which one? SHOWN-question", "header": "Q", "options": [{"label": "a"}, {"label": "b"}], "multiSelect": False}])),
            U([res("au", 'Your questions have been answered: "Which one? SHOWN-question"="a". HIDDEN-ask-ack')],
              toolUseResult={"questions": [{"question": "Which one? SHOWN-question", "header": "Q", "options": [{"label": "a"}, {"label": "b"}]}], "answers": {"Which one? SHOWN-question": "a"}, "annotations": {}})]
    # the tools the normal view shows plainly: their header, their result folded to three lines
    generic = [("sk", "Skill", {"skill": "SHOWN-skill"}, {"success": True, "commandName": "c"}),
               ("cc", "CronCreate", {"cron": "0 9 * * *", "prompt": "SHOWN-cron"}, {"id": "1", "humanSchedule": "h", "recurring": True, "durable": False}),
               ("cd", "CronDelete", {"id": "c9"}, {"id": "1"}),
               ("sh", "SubagentHandback", {"message": "all done"}, {"success": True, "message": "m"}),
               ("ew", "EnterWorktree", {"name": "w9"}, "ok"),
               ("me", "MultiEdit", {"file_path": f"{CWD}/src/b.py", "edits": [{"old_string": "x = 1", "new_string": "x = 2"}]}, None),
               ("ne", "NotebookEdit", {"notebook_path": f"{CWD}/n.ipynb", "new_source": "HIDDEN-NB-SOURCE"}, None)]
    for i, name, inp, tur in generic:
        out += [A(use(i, name, **inp))]
        kw = {"toolUseResult": tur} if tur is not None else {}
        body = "SHOWN-result-1\nSHOWN-result-2\nSHOWN-result-3\nHIDDEN-result-4\nHIDDEN-result-5" if name not in ("MultiEdit",) else "ok"
        out += [U([res(i, body)], **kw)]
    # a tool result that carries an image and a tool reference; an interrupt; the bash mode (!); a reply with markdown
    out += [A(use("im", "Read", file_path=f"{CWD}/shot.png")),
            U([res("im", [{"type": "image", "source": {"type": "base64", "media_type": "image/png", "data": "AAAA"}}, {"type": "tool_reference", "tool_name": "HIDDEN-TOOLREF"}])],
              toolUseResult={"type": "image", "file": {"base64": "AAAA", "type": "image/png", "originalSize": 4, "dimensions": {}}}),
            A(T("Stopping here.")),
            U("[Request interrupted by user]"),
            U("<bash-input>echo SHOWN-bang</bash-input>"),
            U("<bash-stdout>SHOWN-bang-out</bash-stdout><bash-stderr></bash-stderr>"),
            U([T("and a document please"), {"type": "image", "source": {"type": "base64", "media_type": "image/png", "data": "AAAA"}}]),
            A(T("## SHOWN-Heading\n\nSome *em* and **strong** and `code`.\n\n- first\n- second\n\n1. one\n2. two\n\n"
                "```python\nprint('SHOWN-code')\n```\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n> SHOWN-quote"))]
    return out


def write(path):
    path.write_text("\n".join(json.dumps(r) for r in rows()) + "\n")
    return path
