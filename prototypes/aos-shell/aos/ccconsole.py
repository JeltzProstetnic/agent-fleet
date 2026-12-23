"""The AFOS console as Claude Code shows a session (CFG-1380, CFG-1378 inside — the DEV 2026-12-08: "try to get to a point where the
afos console and the agent fleet / claude code console show the same information in the same way"; "the afos console also
seems to show stuff the original console hides"; 2026-12-09: "i still see details on the afos console that the original
console collapses elegantly … i need to be able to trust the afos console").

The reference is Claude Code 2.1.280's NORMAL view — not the ctrl+o transcript view — read from its real screen (the terminal
log of the fleet's own cfg session replayed frame by frame, tests/test_ccconsole_real.py, 2026-12-09) and, where the screen
left no doubt open, from the source bundled in the installed binary:
  ❯ his line · ● a reply (markdown) · ● Name(arg) a tool, its dot green / red / grey by how it ended · ⎿ under it the result;
  a result folds to 3 lines (4 when exactly one more) and "… +N lines" — the click that opens it is AFOS's, the text is Claude Code's;
  consecutive reads, searches, MCP calls and shell commands that changed no file collapse into one dim line without a dot:
  "Searched for N patterns, read N files, listed N directories, called <server>, ran N shell commands" (while they run: "Running
  N shell commands…" with a dot and "$ <command>" under it) — no command, no output, whatever it printed and however it ended;
  a shell command whose result carries a bashEditDiff (it changed files) is drawn whole: its output folded, then for each file
  "Created|Updated|Deleted <path> (+a -r)" with the numbered diff (40 lines, "… N more lines"), then "… N more files changed";
  an Edit is Update(path): "Added N lines, removed N lines" and the numbered diff (a gutter as wide as the largest number + 1);
  a Write that creates is "Wrote N lines to path" and the first 10 lines, numbered ("<n> <line>"); TodoWrite is "Update Todos" and ☐/☒;
  Monitor(description): "Monitor started · task <id> · timeout <s>s"; <subagent type>(description): "Backgrounded agent", a
  synchronous one "Done (N tool uses · N tokens · duration)"; a SendMessage is its result line alone, no ● line; an answered
  AskUserQuestion is "User answered Claude's questions:" with "· <question> → <answer>" per question; Stop Task: "<command> · stopped";
  Web Search(query): "Did N searches in Ns"; ToolSearch and ListAgents draw nothing;
  a task notification (a Monitor's event, an agent's end, a hook's feedback) is "● <its summary>", an agent's with "· <duration>";
  a turn that ends with background agents still running draws "✻ Waiting for N background agents to finish";
  thinking, meta rows, attachments, stop-hook / recap / info rows, reminders inside results are not shown.
Each entry keeps CFG-1368's stable id (its row's uuid and the block's place) and CFG-1369's labelled notices stay for the
harness's other turns (hooks, another session's message).

Every structural kind found in the real transcripts has its declared path in PATHS (path_of): tests/test_ccconsole.py walks the
newest transcripts and fails on a kind with none, by name — the console never falls back to plain text silently."""
import difflib
import hashlib
import json
import re

from aos import ansi
from aos import transcript as T

FOLD = 3               # Claude Code's d=3: three lines shown, four when exactly one more
ROW_WIDTH = 200        # a longer line counts as several, as the terminal wraps it (Claude Code: its columns - 10)
REST_LINES = 40        # what a click on "… +N lines" opens: up to so many more lines …
REST_CHARS = 6000      # … and characters; beyond that the session's own console has it
WRITE_PREVIEW = 10     # a created file: its first 10 lines
DIFF_ROWS = 80         # an Update's diff rows before it folds (the longest seen whole on screen: 61)
BED_LINES = 40         # a shell command's file diff: Claude Code's J=40 lines, then "… N more lines"
HEADER_MAX = 160       # a header's argument: 160 characters, a command two lines (a convention, not read from the source)
NO_OUTPUT, DONE, INTERRUPTED = "(No output)", "Done", "Interrupted"
INTERRUPT = "Interrupted · What should Claude do instead?"
BACKGROUNDED = "Backgrounded agent"   # the terminal adds "(↓ to manage · ctrl+o to expand)" — its keys, not AFOS's
ANSWERED = "User answered Claude's questions:"
SHARED = "(another command ran in this repository at the same time; a change made by either may show under either result)"

# ---- the declared path of every structural kind (inventory of 400 real transcripts, 2026-12-08) ----
_GENERIC_TOOLS = ("Skill", "CronCreate", "CronDelete", "CronList", "SubagentHandback", "EnterWorktree", "ExitWorktree", "NotebookEdit",
                  "KillShell", "BashOutput", "ExitPlanMode", "TaskCreate", "TaskUpdate", "TaskGet", "TaskList", "LSP", "?")
_OWN = {"Monitor": "monitor", "Agent": "agent", "Task": "agent", "SendMessage": "message", "AskUserQuestion": "ask", "TaskStop": "stop",
        "WebSearch": "websearch", "ToolSearch": "hidden", "ListAgents": "hidden"}
PATHS = {
    "entry": {"user": "rows", "assistant": "rows", "attachment": "attachment", "system": "system",
              **{k: "hidden" for k in ("file-history-snapshot", "file-history-delta", "permission-mode", "mode", "atis-latch", "last-prompt",
                                       "ai-title", "cost-state", "queue-operation", "summary", "progress", "custom-title", "tag")}},
    "attachment": {"queued_command": "prompt",
                   **{k: "hidden" for k in ("hook_success", "silent_turn_reminder", "edited_text_file", "deferred_tools_record",
                                            "prompt_snapshot", "skill_listing", "date", "deferred_tools_delta", "environment",
                                            "mcp_instructions_delta", "session_context", "model", "agent_listing_delta", "auto_mode",
                                            "instructions", "remote_session_change", "hook_additional_context", "nested_memory",
                                            "read_truncation_notice", "command_permissions", "todo_reminder", "hook_non_blocking_error",
                                            "plan_mode", "critical_system_reminder")}},
    "system": {"local_command": "notice", "turn_duration": "wait",
               **{k: "hidden" for k in ("stop_hook_summary", "away_summary", "informational", "compact_boundary", "microcompact_boundary")}},
    "block": {("assistant", "text"): "reply", ("assistant", "thinking"): "hidden", ("assistant", "redacted_thinking"): "hidden",
              ("assistant", "tool_use"): "tool", ("user", "str"): "prompt", ("user", "text"): "prompt", ("user", "image"): "prompt-image",
              ("user", "document"): "prompt-image", ("user", "tool_result"): "result"},
    "result-content": {"text": "rows", "image": "image", "document": "image", "tool_reference": "hidden"},
    "tool": {"Bash": "bash", "Edit": "update", "MultiEdit": "update", "Write": "write", "TodoWrite": "todos", "WebFetch": "fetch",
             "Read": "collapse", "Grep": "collapse", "Glob": "collapse", "LS": "collapse", "mcp": "collapse",
             **_OWN, **{k: "generic" for k in _GENERIC_TOOLS}},
    "result-shape": {("Bash", "dict"): "bash-output", ("Bash", "str"): "collapse", ("Edit", "dict"): "patch", ("Edit", "str"): "error",
                     ("MultiEdit", "dict"): "patch", ("MultiEdit", "str"): "error", ("Write", "dict:create"): "write-create",
                     ("Write", "dict:update"): "patch", ("Write", "str"): "error", ("TodoWrite", "dict"): "todos", ("TodoWrite", "str"): "error",
                     ("WebFetch", "dict"): "fetch", ("WebFetch", "str"): "error",
                     **{("Read", s): "collapse" for s in ("dict:text", "dict:image", "dict:parts", "dict:pdf", "dict:notebook", "dict:file_unchanged", "str")},
                     **{(t, s): "collapse" for t in ("Grep", "Glob", "LS", "mcp") for s in ("dict", "list", "str")}},
}


def path_of(key):
    """The console's path for a structural kind (see tests/test_ccconsole.py structural_kinds), or None: not declared."""
    kind, rest = key[0], key[1:]
    table = PATHS.get(kind, {})
    if kind == "result-shape":
        tool, shape = rest
        own = PATHS["tool"].get(tool)
        if own in ("generic", *_OWN.values()):
            return own   # these tools read their result's fields, whatever its shape; a shape they do not know shows its text
        return table.get((tool, shape))
    return table.get(rest if len(rest) > 1 else rest[0])


# ---- headers ----
_MV = ("command", "pattern", "file_path", "path", "prompt", "description", "query", "url", "skill")   # Claude Code's own fallback order


def _rel(p, cwd):
    p = str(p or "")
    return p[len(cwd) + 1:] if cwd and p.startswith(cwd.rstrip("/") + "/") else p


def _cut(s, n=HEADER_MAX):
    return s if len(s) <= n else s[:n - 1].rstrip() + "…"


def _command(cmd):
    lines = str(cmd or "").strip().split("\n")
    shown = "\n".join(lines[:2])
    out = _cut(shown)
    return out + ("…" if len(lines) > 2 and not out.endswith("…") else "")


def _q(v):
    return json.dumps(v, ensure_ascii=False) if not isinstance(v, str) else '"' + v + '"'


def header(name, inp, cwd=""):
    """(name, arg, mcp) of a tool call as Claude Code heads it."""
    inp = inp if isinstance(inp, dict) else {}
    if str(name).startswith("mcp__"):
        _, server, tool = (str(name).split("__", 2) + ["", ""])[:3]
        return f"{server} - {tool}", _cut(", ".join(f"{k}: {_q(v)}" for k, v in inp.items())), True
    if name == "Bash":
        return "Bash", _command(inp.get("command")), False
    if name in ("Edit", "MultiEdit"):
        return ("Create" if name == "Edit" and inp.get("old_string") == "" else "Update"), _rel(inp.get("file_path"), cwd), False
    if name in ("Write", "Read"):
        return name, _rel(inp.get("file_path"), cwd), False
    if name in ("Grep", "Glob"):
        arg = f'pattern: "{inp.get("pattern", "")}"' + (f', path: "{inp["path"]}"' if inp.get("path") else "")
        return "Search", _cut(arg), False
    if name == "LS":
        return "List", _rel(inp.get("path"), cwd), False
    if name == "TodoWrite":
        return "Update Todos", "", False
    if name == "WebFetch":
        return "Fetch", _cut(str(inp.get("url", ""))), False
    if name == "WebSearch":
        return "Web Search", _cut(str(inp.get("query", ""))), False
    if name in ("Agent", "Task"):   # the subagent's type heads the line: fable(…), Explore(…); the general-purpose one is Agent(…)
        typ = str(inp.get("subagent_type") or "").strip()
        return (typ if typ and typ != "general-purpose" else "Agent"), _cut(str(inp.get("description", ""))), False
    if name == "Monitor":
        return "Monitor", _cut(str(inp.get("description") or "").split("\n")[0]) or _command(inp.get("command")), False
    if name == "TaskStop":
        return "Stop Task", "", False
    arg = next((str(inp[k]) for k in _MV if isinstance(inp.get(k), (str, int, float)) and str(inp.get(k))), "")
    return str(name), _cut(arg.split("\n")[0]), False


def _head_text(name, arg, mcp):
    return (f"{name}({arg})" if arg else name) + (" (MCP)" if mcp else "")


# ---- what collapses: Claude Code's isSearchOrReadCommand, and every other shell command that changed no file ----
_SEARCH = {"find", "grep", "rg", "ag", "ack", "locate", "which", "whereis"}
_READ = {"cat", "head", "tail", "less", "more", "wc", "stat", "file", "strings", "jq", "awk", "cut", "sort", "uniq", "tr"}
_LIST = {"ls", "tree", "du"}
_NEUTRAL = {"echo", "printf", "true", "false", ":"}
_ALL = _SEARCH | _READ | _LIST | _NEUTRAL
_FIRST = re.compile(r"^\s*(?:(?:#[^\n]*|\\)\n\s*)*([^\s|&;<>()]+)")
_REDIR = re.compile(r"\d*[<>]&\d*-?|&>>?|\|&")


def _segments(cmd):
    out, cur, q = [], "", None
    for ch in _REDIR.sub(" ", cmd):
        if q:
            q = None if ch == q else q
        elif ch in "'\"":
            q = ch
        elif ch in "|;&\n":
            out.append(cur)
            cur = ""
            continue
        cur += ch
    return out + [cur]


def bash_kind(cmd):
    """'search' | 'read' | 'list' for a command Claude Code counts as one, else None (list before search before read, as it counts)."""
    cmd = str(cmd or "")
    m = _FIRST.match(cmd)
    if not m or m.group(1) not in _ALL:
        return None
    seen = set()
    for seg in _segments(cmd):
        w = (seg.strip().split() or [""])[0]
        if not w or w in _NEUTRAL:
            continue
        if w not in _ALL:
            return None
        seen.add("search" if w in _SEARCH else "read" if w in _READ else "list")
    return next((k for k in ("list", "search", "read") if k in seen), None)


def _bed(tur):
    """The bashEditDiff of a shell command's result — the files it changed — or None."""
    bed = tur.get("bashEditDiff") if isinstance(tur, dict) else None
    return bed if isinstance(bed, dict) else None


def collapse_kind(name, inp, tur=None):
    """How a tool call joins the collapsed line — 'search' | 'read' | 'list' | 'mcp' | 'ran' — or None: its own ● line.
    A shell command joins it unless its result says it changed files (bashEditDiff): measured on Claude Code's screen."""
    inp = inp if isinstance(inp, dict) else {}
    if name == "Read":
        return "read"
    if name in ("Grep", "Glob"):
        return "search"
    if name == "LS":
        return "list"
    if str(name).startswith("mcp__"):
        return "mcp"
    if name == "Bash":
        if _bed(tur):
            return None
        return bash_kind(inp.get("command")) or "ran"
    return None


# ---- rows ----
def _content_text(block):
    c = block.get("content")
    if isinstance(c, list):
        parts = []
        for x in c:
            if isinstance(x, dict) and x.get("type") == "text":
                parts.append(str(x.get("text", "")))
            elif isinstance(x, dict) and x.get("type") in ("image", "document"):
                parts.append("[Image]" if x.get("type") == "image" else "[Document]")
        c = "\n".join(parts)
    s = T._REMINDER.sub("", str(c or ""))
    return re.sub(r"</?tool_use_error>", "", s)


def _wrap(line):
    """A line longer than ROW_WIDTH as the rows a terminal wraps it into, styles kept."""
    rows, cur, n = [], [], 0
    for text, st in line:
        while text:
            take = text[:ROW_WIDTH - n]
            cur.append([take, st])
            n += len(take)
            text = text[len(take):]
            if n >= ROW_WIDTH:
                rows.append(cur)
                cur, n = [], 0
    if cur or not rows:
        rows.append(cur)
    return rows


def _out_rows(text, err=False):
    lines = ansi.parse(str(text or "").rstrip())
    while lines and not lines[-1]:
        lines.pop()
    rows = [r for l in lines for r in _wrap(l)] if any(lines) else []
    return [dict({"t": "o", "r": r}, **({"e": 1} if err else {})) for r in rows]


def _line(text, style=None):
    return {"t": "o", "r": [[text, style]]}


def _rest(hidden):
    """What a click opens: the hidden rows up to REST_LINES and REST_CHARS."""
    rest, chars = [], 0
    for r in hidden[:REST_LINES]:
        chars += sum(len(t) for t, _ in r.get("r", [])) + len(str(r.get("x", "")))
        if chars > REST_CHARS:
            break
        rest.append(r)
    return rest


def _fold(rows, fold=FOLD):
    """(shown, rest, more, cut): Claude Code's fold — three rows, four when exactly one more."""
    if len(rows) - fold <= 1:
        return rows, [], 0, 0
    shown, hidden = rows[:fold], rows[fold:]
    rest = _rest(hidden)
    return shown, rest, len(hidden), len(hidden) - len(rest)


def _plural(n, word, many=None):
    return word if n == 1 else (many or word + "s")


def _entry(rows, rest=(), more=0, cut=0, tone=None, **extra):
    return {"kind": "result", "tone": tone, "rows": rows, "rest": list(rest), "more": more, "cut": cut, "text": plain_of(rows + list(rest)), **extra}


def _folded(rows, tone=None, **extra):
    shown, rest, more, cut = _fold(rows)
    return _entry(shown, rest, more, cut, tone, **extra)


def _summary(added, removed):
    runs = []
    if added:
        runs += [["Added ", None], [str(added), {"b": 1}], [" " + _plural(added, "line"), None]]
    if added and removed:
        runs.append([", ", None])
    if removed:
        runs += [["Removed " if not added else "removed ", None], [str(removed), {"b": 1}], [" " + _plural(removed, "line"), None]]
    return {"t": "s", "r": _merge(runs) or [["(No changes)", None]]}


def _merge(runs):
    merged = []
    for t, st in runs:
        if merged and merged[-1][1] == st:
            merged[-1][0] += t
        else:
            merged.append([t, st])
    return merged


def _patch_rows(patch):
    """Claude Code's structured diff: a number per line (removals numbered on, additions from where the removals began)."""
    rows, nums = [], []
    for k, h in enumerate(patch):
        if k:
            rows.append({"t": "sep"})
        o = int(h.get("newStart") or h.get("oldStart") or 1)
        lines = [str(l) for l in h.get("lines") or []]
        i = 0
        while i < len(lines):
            l = lines[i]
            op, x = (l[:1], l[1:]) if l[:1] in "+- " and l else (" ", l)
            if op == "-":
                run = 0
                while i < len(lines) and lines[i][:1] == "-":
                    rows.append({"t": "d", "op": "-", "n": o + run, "x": lines[i][1:]})
                    nums.append(o + run)
                    run += 1
                    i += 1
                continue
            rows.append({"t": "d", "op": op, "n": o, "x": x})
            nums.append(o)
            o += 1
            i += 1
    w = len(str(max(nums))) + 1 if nums else 0
    for r in rows:
        if r["t"] == "d":
            r["w"] = w
    return rows


def _diff_rows(old, new):
    """An edit with no structured patch (an older row): the lines that changed, no numbers."""
    a, b = str(old).splitlines(), str(new).splitlines()
    rows = []
    for tag, i1, i2, j1, j2 in difflib.SequenceMatcher(None, a, b, autojunk=False).get_opcodes():
        if tag == "equal":
            rows += [{"t": "d", "op": " ", "n": None, "w": 0, "x": x} for x in a[i1:i2]]
        else:
            rows += [{"t": "d", "op": "-", "n": None, "w": 0, "x": x} for x in a[i1:i2]]
            rows += [{"t": "d", "op": "+", "n": None, "w": 0, "x": x} for x in b[j1:j2]]
    return rows


def _update_entry(use, tur):
    inp = use.get("input") if isinstance(use.get("input"), dict) else {}
    patch = tur.get("structuredPatch") if isinstance(tur, dict) else None
    if isinstance(patch, list) and patch:
        rows = _patch_rows(patch)
    elif use.get("name") == "MultiEdit":
        rows = [r for e in inp.get("edits") or [] if isinstance(e, dict) for r in _diff_rows(e.get("old_string", ""), e.get("new_string", ""))]
    elif use.get("name") == "Edit":
        rows = _diff_rows(inp.get("old_string", ""), inp.get("new_string", ""))
    else:
        return None
    added, removed = sum(r.get("op") == "+" for r in rows), sum(r.get("op") == "-" for r in rows)
    shown, hidden = rows[:DIFF_ROWS], rows[DIFF_ROWS:]
    rest = _rest(hidden)
    return _entry([_summary(added, removed)] + shown, rest, len(hidden), len(hidden) - len(rest), fold="more")


def _write_entry(use, tur, cwd):
    inp = use.get("input") if isinstance(use.get("input"), dict) else {}
    content = tur.get("content") if isinstance(tur, dict) and isinstance(tur.get("content"), str) else str(inp.get("content") or "")
    lines = content.split("\n")
    if content.endswith("\n"):
        lines = lines[:-1]
    n = len(lines)
    w = len(str(min(n, WRITE_PREVIEW + REST_LINES))) + 1 if n else 0
    code = [{"t": "c", "n": i + 1, "w": w, "x": x} for i, x in enumerate(lines[:WRITE_PREVIEW + REST_LINES])]
    path = _rel((tur or {}).get("filePath") if isinstance(tur, dict) else None, cwd) or _rel(inp.get("file_path"), cwd)
    head = {"t": "s", "r": [["Wrote ", None], [str(n), {"b": 1}], [f" {_plural(n, 'line')} to ", None], [path, {"b": 1}]]}
    for r in code:   # the gutter of the shown ten
        r["w"] = len(str(min(n, WRITE_PREVIEW))) + 1
    hidden = code[WRITE_PREVIEW:]
    rest = _rest(hidden)
    return _entry([head] + code[:WRITE_PREVIEW], rest, max(0, n - WRITE_PREVIEW), max(0, n - WRITE_PREVIEW - len(rest)))


def _files(n):
    return f"{n} {_plural(n, 'file')}"


def _bed_entries(bed, cwd):
    """A shell command's file diffs as Claude Code's Bash result draws them (its renderer, read from the binary 2026-12-09)."""
    files = [f for f in bed.get("files") or [] if isinstance(f, dict)]
    more_files = int(bed.get("moreFiles") or 0)
    if bed.get("skipped") or ((bed.get("unavailable") or bed.get("shared")) and not files):
        text = ("(file diff skipped for this git command)" if bed.get("skipped")
                else (f"(file diff unavailable for this command; {_files(more_files)} changed)" if more_files > 0 else "(file diff unavailable for this command)")
                if bed.get("unavailable") else SHARED)
        return [_entry([_line(text)], tone="dim")]
    out = []
    for f in files:
        hunks = [h for h in f.get("hunks") or [] if isinstance(h, dict)]
        lines = [str(l) for h in hunks for l in h.get("lines") or []]
        verb = "Created" if f.get("created") else "Deleted" if f.get("deleted") else "Updated"
        plus, minus = sum(l[:1] == "+" for l in lines), sum(l[:1] == "-" for l in lines)
        head = {"t": "s", "r": [[verb + " ", None], [_rel(f.get("filePath"), cwd), {"b": 1}], [f" (+{plus} -{minus})", None]]}
        rows, shown, seen = _patch_rows(hunks), [], 0
        for r in rows:   # Claude Code's K(): the first 40 diff lines, hunks cut where they cross the line
            if r["t"] == "d":
                if seen >= BED_LINES:
                    break
                seen += 1
            shown.append(r)
        hidden = [r for r in rows[len(shown):] if r["t"] == "d"]
        rest = _rest(hidden)
        out.append(_entry([head] + shown, rest, len(hidden), len(hidden) - len(rest), fold="more"))
    if more_files > 0:
        text = (f"… {more_files} more {_plural(more_files, 'file')} changed" if files
                else f"{_files(more_files)} changed (binary, mode only or too large to show)") + (" (part of the diff is unavailable)" if bed.get("unavailable") else "")
        out.append(_entry([_line(text)], tone="dim"))
    if bed.get("shared"):
        out.append(_entry([_line(SHARED)], tone="dim"))
    return out


def _bytes(n):
    n = int(n or 0)
    if n < 1024:
        return f"{n} bytes"
    for unit, size in (("KB", 1024), ("MB", 1024 ** 2), ("GB", 1024 ** 3)):
        if n < size * 1024 or unit == "GB":
            v = f"{n / size:.1f}".rstrip("0").rstrip(".")
            return f"{v}{unit}"


def _duration(ms):
    """Claude Code's duration: 1h 47m 52s · 14m 59s · 9s."""
    s = max(0, int(ms or 0) // 1000)
    h, m, sec = s // 3600, (s % 3600) // 60, s % 60
    return (f"{h}h {m}m {sec}s" if h else f"{m}m {sec}s" if m else f"{sec}s")


def _tokens(n):
    n = int(n or 0)
    return f"{n / 1000:.1f}k tokens" if n >= 1000 else f"{n} {_plural(n, 'token')}"


def _answers(tur):
    a = tur.get("answers") if isinstance(tur, dict) else None
    return a if isinstance(a, dict) and a else None


def _answer_text(a):
    return ", ".join(str(x) for x in a) if isinstance(a, list) else str(a)


def result_entries(use, block, tur, cwd):
    """The ⎿ blocks under a tool call, each {tone, rows, rest, more, cut, text} — Claude Code's rendering of its result. A shell
    command that changed files has several: its output, then one per file."""
    name = (use or {}).get("name", "")
    err = bool(block.get("is_error"))
    text = _content_text(block)
    d = tur if isinstance(tur, dict) else {}
    if err:
        out = _out_rows(text)
        return [_folded(out, tone="error")] if out else []
    if name in ("Edit", "MultiEdit") or (name == "Write" and d.get("type") == "update"):
        got = _update_entry(use, d)
        if got:
            return [got]
    elif name == "Write":
        return [_write_entry(use, d, cwd)]
    elif name == "TodoWrite":
        todos = ((use.get("input") or {}).get("todos") or []) if isinstance(use.get("input"), dict) else []
        rows = [{"t": "t", "st": str(t.get("status") or "pending"), "x": str(t.get("content") or "")} for t in todos if isinstance(t, dict)]
        return [_entry(rows)]
    elif name == "WebFetch" and "bytes" in d:
        return [_entry([_line(f"Received {_bytes(d.get('bytes'))} ({d.get('code')} {d.get('codeText') or ''})".replace(" )", ")"))])]
    elif name == "Bash" and ("stdout" in d or "stderr" in d):
        out = _out_rows(T._REMINDER.sub("", str(d.get("stdout") or ""))) + _out_rows(d.get("stderr"), err=True)
        entries = [_folded(out)] if out else []
        bed = _bed(d)
        if bed:
            return entries + _bed_entries(bed, cwd)
        if not out:   # no output, no file changed (such a command normally collapses; drawn when its call is not in the tail)
            word = ("Running in the background" if d.get("backgroundTaskId") else INTERRUPTED if d.get("interrupted")
                    else str(d.get("returnCodeInterpretation") or "") or (DONE if d.get("noOutputExpected") else NO_OUTPUT))
            return [_entry([_line(word)], tone="dim")]
        return entries
    elif name == "Monitor" and d.get("taskId"):
        ms = d.get("timeoutMs")
        return [_entry([_line(f"Monitor started · task {d['taskId']}" + (f" · timeout {int(ms) // 1000}s" if ms else ""))])]
    elif name in ("Agent", "Task") and (d.get("isAsync") or d.get("status") == "async_launched"):
        return [_entry([_line(BACKGROUNDED)])]
    elif name in ("Agent", "Task") and any(k in d for k in ("totalToolUseCount", "totalTokens", "totalDurationMs")):
        n = int(d.get("totalToolUseCount") or 0)
        return [_entry([_line(f"Done ({n} {_plural(n, 'tool use')} · {_tokens(d.get('totalTokens'))} · {_duration(d.get('totalDurationMs'))})")])]
    elif name == "TaskStop" and d.get("command"):
        return [_entry([_line(f"{str(d['command']).strip()} · stopped")])]
    elif name == "WebSearch" and d.get("searchCount") is not None:
        n = int(d.get("searchCount") or 0)
        return [_entry([_line(f"Did {n} {_plural(n, 'search', 'searches')} in {round(float(d.get('durationSeconds') or 0))}s")])]
    elif name == "SendMessage":
        t = str(d.get("display") or d.get("message") or text).strip()
        return [_folded(_out_rows(t))] if t else []
    elif name == "AskUserQuestion" and _answers(d):
        rows = [_line(f"· {q} → {_answer_text(a)}") for q, a in _answers(d).items()]
        return [_entry(rows)]
    out = _out_rows(text)   # a generic tool, an older row: its text, folded
    if not out and name == "Bash":
        return [_entry([_line(NO_OUTPUT)], tone="dim")]
    return [_folded(out)] if out else []


def result_entry(use, block, tur, cwd):
    """The first ⎿ block under a tool call, or None (kept for callers of the older single-block form)."""
    got = result_entries(use, block, tur, cwd)
    return got[0] if got else None


def row_plain(r):
    """A row as plain text, as the page draws it (static/conview.js)."""
    t = r.get("t")
    if t in ("o", "s"):
        return "".join(x for x, _ in r.get("r") or [])
    if t == "d":
        return f"{(str(r['n']) if r.get('n') is not None else '').rjust(r.get('w', 0))} {r['op'] if r['op'] in '+-' else ' '}{r['x']}"
    if t == "c":
        return f"{str(r['n']).rjust(r.get('w', 0))} {r['x']}"
    if t == "t":
        return ("☒ " if r.get("st") == "completed" else "☐ ") + r["x"]
    return "..." if t == "sep" else ""


def plain_of(rows):
    """The plain copy of a result for a text-only reader: what it shows and what a click opens, capped."""
    s = "\n".join(row_plain(r) for r in rows).strip()
    return s if len(s) <= T.RESULT_MAX else s[:T.RESULT_MAX] + f"\n… ({len(s) - T.RESULT_MAX} more characters)"


# ---- collapsed lines ----
class _Group:
    def __init__(self, eid, ts):
        self.eid, self.ts = eid, ts
        self.search = self.lists = self.mcp = self.ran = 0
        self.reads, self.servers, self.members, self.cmds, self.pending = [], [], [], [], False

    def add(self, kind, use, cwd, done):
        name, arg, mcp = header(use.get("name"), use.get("input"), cwd)
        self.members.append(_head_text(name, arg, mcp))
        self.pending = self.pending or not done
        inp = use.get("input") if isinstance(use.get("input"), dict) else {}
        if use.get("name") == "Bash" and not done:
            self.cmds.append("$ " + _command(inp.get("command")))   # Claude Code: "⎿ $ <command>" under "Running N shell commands…"
        if kind == "search":
            self.search += 1
        elif kind == "list":
            self.lists += 1
        elif kind == "read":
            key = inp.get("file_path") if use.get("name") == "Read" else inp.get("command")
            if key not in self.reads:
                self.reads.append(key)
        elif kind == "mcp":
            self.mcp += 1
            server = (str(use.get("name")).split("__", 2) + [""])[1]
            if server not in self.servers:
                self.servers.append(server)
        elif kind == "ran":
            self.ran += 1

    def entry(self):
        active, parts = self.pending, []

        def part(verb_done, verb_doing, runs):
            v = verb_doing if active else verb_done
            if not parts:
                v = v[:1].upper() + v[1:]
            else:
                parts.append([", ", None])
            parts.append([v + " ", None])
            parts.extend(runs)

        if self.search:
            part("searched for", "searching for", [[str(self.search), {"b": 1}], [" " + _plural(self.search, "pattern"), None]])
        if self.reads:
            n = len(self.reads)
            part("read", "reading", [[str(n), {"b": 1}], [" " + _plural(n, "file"), None]])
        if self.lists:
            part("listed", "listing", [[str(self.lists), {"b": 1}], [" " + _plural(self.lists, "directory", "directories"), None]])
        if self.mcp:
            part("called", "calling", [[", ".join(self.servers) or "MCP", None]] + ([[" ", None], [str(self.mcp), {"b": 1}], [" times", None]] if self.mcp > 1 else []))
        if self.ran:
            part("ran", "running", [[str(self.ran), {"b": 1}], [" " + _plural(self.ran, "shell command"), None]])
        if active:
            parts.append(["…", None])
        merged = _merge(parts)
        return {"kind": "group", "parts": merged, "active": active, "members": list(self.members), "cmds": list(self.cmds) if active else [],
                "text": "".join(t for t, _ in merged), "ts": self.ts}


# ---- the stream ----
_CMD = re.compile(r"<command-name>\s*/?([^<]*?)\s*</command-name>")
_ARGS = re.compile(r"<command-args>(.*?)</command-args>", re.S)
_TAGTEXT = lambda tag, s: (re.search(rf"<{tag}>(.*?)</{tag}>", s, re.S) or [None, ""])[1]  # noqa: E731


def _event(s):
    """A task notification's line: its <summary>, an agent's end with its duration (the <usage>'s duration_ms) — or None."""
    summary = " ".join(_TAGTEXT("summary", s).split())
    if not summary:
        return None
    ms = re.search(r"<duration_ms>(\d+)</duration_ms>", s)
    return summary + (f" · {_duration(int(ms.group(1)))}" if ms and summary.endswith(" finished") else "")


def _user_entries(e, content, ts):
    """His line and the harness's turns in a user row: (entry, block index) pairs. Images become [Image #n]."""
    blocks = [{"type": "text", "text": content}] if isinstance(content, str) else [b for b in content or [] if isinstance(b, dict)]
    texts = [(i, b.get("text", "")) for i, b in enumerate(blocks) if b.get("type") == "text" and str(b.get("text", "")).strip()]
    images = sum(1 for b in blocks if b.get("type") in ("image", "document"))
    if not texts:
        return []
    i, raw = texts[0][0], T.unpaste("\n".join(t for _, t in texts))   # CFG-1711: his pasted line, not its wrapper
    s = raw.lstrip()
    if s.startswith(("<local-command-caveat", "Caveat:")):
        return []
    if s.startswith("[Request interrupted by user"):
        return [({"kind": "result", "tone": "error", "rows": [_line(INTERRUPT)], "rest": [], "more": 0, "cut": 0, "text": INTERRUPT, "ts": ts}, i)]
    if s.startswith("<command-name>"):
        m, a = _CMD.search(s), _ARGS.search(s)
        line = "/" + (m.group(1) if m else "") + (" " + a.group(1).strip() if a and a.group(1).strip() else "")
        return [({"kind": "user", "text": line, "ts": ts}, i)]
    if s.startswith("<bash-input>"):
        return [({"kind": "user", "mode": "bash", "text": _TAGTEXT("bash-input", s).strip(), "ts": ts}, i)]
    if s.startswith(("<bash-stdout>", "<bash-stderr>")):
        out = _out_rows(_TAGTEXT("bash-stdout", s)) + _out_rows(_TAGTEXT("bash-stderr", s), err=True)
        tone = None if out else "dim"
        out = out or [_line(NO_OUTPUT)]
        rows, rest, more, cut = _fold(out)
        return [({"kind": "result", "tone": tone, "rows": rows, "rest": rest, "more": more, "cut": cut,
                  "text": ansi.plain(_TAGTEXT("bash-stdout", s)).strip(), "ts": ts}, i)]
    if s.startswith("<task-notification>"):
        ev = _event(s)
        if ev:
            return [({"kind": "event", "text": ev, "ts": ts}, i)]
    n = T.notice(e, raw)
    if n:
        return [({"kind": "notice", "label": n[0], "text": n[1], "ts": ts}, i)]
    text = T._REMINDER.sub("", raw).strip()
    if images:
        text = (text + " " if text else "") + " ".join(f"[Image #{k + 1}]" for k in range(images))
    return [({"kind": "user", "text": text, "ts": ts}, i)] if text else []


def _rows_of(path):
    rows, seen = [], {}
    for line in T._tail_lines(path):
        try:
            e = json.loads(line)
        except ValueError:
            continue
        if not isinstance(e, dict):
            continue
        base = e.get("uuid")
        if not base:
            h = hashlib.sha1(line.encode("utf-8", "replace")).hexdigest()[:12]
            seen[h] = seen.get(h, 0) + 1
            base = f"h{h}" + (f"#{seen[h]}" if seen[h] > 1 else "")
        rows.append((base, e))
    return rows


def _wait(e):
    """The turn_duration row's line when background agents still run — Claude Code: "REPL renders the 'Done in Ns' / 'Waiting
    for N agents' line. From internal SystemMessage 'turn_duration'" — or None."""
    n = e.get("pendingBackgroundAgentCount")
    if not isinstance(n, int) or isinstance(n, bool) or n <= 0:
        return None
    return f"Waiting for {n} background {_plural(n, 'agent')} to finish"


def console_view(path, limit=200):
    """The console view of a session's transcript, entry by entry, as Claude Code's normal view shows it (module docstring)."""
    rows = _rows_of(path)
    results = {}   # tool_use_id → (result row's id, block, toolUseResult, its time)
    for base, e in rows:
        content = (e.get("message") or {}).get("content") if e.get("type") == "user" else None
        for i, b in enumerate(content if isinstance(content, list) else []):
            if isinstance(b, dict) and b.get("type") == "tool_result" and b.get("tool_use_id"):
                results.setdefault(b["tool_use_id"], (f"{base}:{i}", b, e.get("toolUseResult"), e.get("timestamp")))
    out, ids, used = [], set(), set()
    group = None

    def put(entry, eid):
        if eid not in ids:
            ids.add(eid)
            out.append({**entry, "id": eid})

    def put_results(entries, rid, ts):
        for k, r in enumerate(entries):
            put({**r, "ts": ts}, rid if k == 0 else f"{rid}:f{k}")

    def close():
        nonlocal group
        if group:
            put(group.entry(), group.eid)
            group = None

    for base, e in rows:
        typ, ts, cwd = e.get("type"), e.get("timestamp"), str(e.get("cwd") or "")
        queued = T._queued_prompt(e)
        if queued:
            close()
            put({"kind": "user", "text": queued, "ts": ts}, f"{base}:q")
            continue
        if typ == "system" and e.get("subtype") == "local_command" and str(e.get("content") or "").strip():
            close()
            put({"kind": "notice", "label": "command output", "text": T._notice_text(str(e["content"])), "ts": ts}, f"{base}:s")
            continue
        if typ == "system" and e.get("subtype") == "turn_duration" and _wait(e):
            close()
            put({"kind": "wait", "text": _wait(e), "ts": ts}, f"{base}:w")
            continue
        if e.get("isMeta") or typ not in ("user", "assistant"):
            continue
        content = (e.get("message") or {}).get("content")
        if typ == "user":
            if isinstance(content, list) and any(isinstance(b, dict) and b.get("type") == "tool_result" for b in content):
                for i, b in enumerate(content):
                    if isinstance(b, dict) and b.get("type") == "tool_result" and b.get("tool_use_id") not in used:
                        got = result_entries({}, b, e.get("toolUseResult"), cwd)   # its call is not in the tail: the result alone
                        if got:
                            close()
                            put_results(got, f"{base}:{i}", ts)
                continue
            for entry, i in _user_entries(e, content, ts):
                close()
                put(entry, f"{base}:{i}")
            continue
        for i, b in enumerate(content if isinstance(content, list) else [{"type": "text", "text": content}] if isinstance(content, str) else []):
            if not isinstance(b, dict):
                continue
            eid = f"{base}:{i}"
            if b.get("type") == "text" and str(b.get("text", "")).strip():
                close()
                put({"kind": "assistant", "text": b["text"].strip(), "ts": ts}, eid)
            elif b.get("type") == "tool_use":
                used.add(b.get("id"))
                res = results.get(b.get("id"))
                name, tur = b.get("name"), (res[2] if res else None)
                kind = collapse_kind(name, b.get("input"), tur)
                if kind:
                    group = group or _Group(f"{eid}:g", ts)
                    group.add(kind, b, cwd, res is not None)
                    continue
                close()
                own = _OWN.get(name)
                if own == "hidden":
                    continue
                if own == "message":   # a SendMessage: its result line alone, no ● line
                    if res:
                        put_results(result_entries(b, res[1], tur, cwd), res[0], res[3])
                    continue
                if own == "ask" and res and _answers(tur):
                    put({"kind": "tool", "name": ANSWERED, "arg": "", "mcp": False, "status": "ok", "text": ANSWERED, "ts": ts}, eid)
                    put_results(result_entries(b, res[1], tur, cwd), res[0], res[3])
                    continue
                hname, arg, mcp = header(name, b.get("input"), cwd)
                status = "pending" if res is None else "error" if res[1].get("is_error") else "ok"
                put({"kind": "tool", "name": hname, "arg": arg, "mcp": mcp, "status": status, "text": _head_text(hname, arg, mcp), "ts": ts}, eid)
                if res:
                    put_results(result_entries(b, res[1], tur, cwd), res[0], res[3])
    close()
    return out[-limit:]
