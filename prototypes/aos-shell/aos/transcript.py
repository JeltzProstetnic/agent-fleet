"""A session's conversation as the user sees it (UN-002): prompts and final replies, no tool calls, no harness noise."""
import glob
import hashlib
import json
import os
import re

DEFAULT_CC = os.path.expanduser("~/.cc-mirror/mclaude/config")
_NOISE = ("<command-name>", "<local-command", "<command-message>", "<task-notification>", "[SYSTEM NOTIFICATION",
          "Caveat:", "Stop hook", "[Request interrupted")
_REMINDER = re.compile(r"<system-reminder>.*?</system-reminder>", re.S)
# CFG-1711: Claude Code 2.1.348 records a long bracketed paste as <pasted_content id="X">\n<his line>\n</pasted_content id="X">;
# his line alone in one such wrapper IS his line (the chat, the console and the page's queue compare against it)
_PASTED = re.compile(r"\s*<pasted_content id=\"([^\"]*)\">\n(.*)\n</pasted_content id=\"\1\">\s*", re.S)


def unpaste(text):
    m = _PASTED.fullmatch(text) if isinstance(text, str) else None
    return m.group(2) if m else text
TAIL_BYTES = 3_000_000


def _config_dir(pid, proc_dir, default_cc):
    cc = default_cc
    try:
        with open(os.path.join(proc_dir, str(pid), "environ"), "rb") as fh:
            for kv in fh.read().split(b"\0"):
                if kv.startswith(b"CLAUDE_CONFIG_DIR="):
                    cc = kv.split(b"=", 1)[1].decode() or default_cc
    except OSError:
        return None
    return cc


def _record(cc, pid):
    if not cc:
        return None
    try:
        with open(os.path.join(cc, "sessions", f"{pid}.json"), encoding="utf-8") as fh:
            rec = json.load(fh)
    except (OSError, ValueError):
        return None
    return rec if isinstance(rec, dict) else None


def session_record(pid, proc_dir="/proc", default_cc=DEFAULT_CC):
    """The session's own record (<config dir>/sessions/<pid>.json: status, sessionId, cwd …) as it is now, or None."""
    return _record(_config_dir(pid, proc_dir, default_cc), pid)


def session_file(pid, proc_dir="/proc", default_cc=DEFAULT_CC):
    cc = _config_dir(pid, proc_dir, default_cc)
    sid = (_record(cc, pid) or {}).get("sessionId")
    if not sid:
        return None
    for root in (cc, default_cc):
        hits = glob.glob(os.path.join(root, "projects", "*", f"{sid}.jsonl"))
        if hits:
            return hits[0]
    return None


def _user_text(content):
    if isinstance(content, list):
        if any(isinstance(b, dict) and b.get("type") == "tool_result" for b in content):
            return None
        content = " ".join(b.get("text", "") for b in content if isinstance(b, dict) and b.get("type") == "text")
    if not isinstance(content, str):
        return None
    content = unpaste(content)
    if content.lstrip().startswith(_NOISE):
        return None
    text = _REMINDER.sub("", content).strip()
    return text or None


def _queued_prompt(e):
    """CFG-1331: a line the user typed while the session was mid-turn — Claude Code stores it as an `attachment` row
    {type: queued_command, prompt, commandMode: prompt, origin: {kind: human}}, never as a `user` row. Its text, else None."""
    a = e.get("attachment") if e.get("type") == "attachment" else None
    if not isinstance(a, dict) or a.get("type") != "queued_command" or a.get("commandMode", "prompt") != "prompt":
        return None
    if (a.get("origin") or {}).get("kind", "human") != "human" or not isinstance(a.get("prompt"), str):
        return None
    return _user_text(a["prompt"])


def _assistant_texts(content):
    if not isinstance(content, list):
        return []
    return [b["text"].strip() for b in content if isinstance(b, dict) and b.get("type") == "text" and b.get("text", "").strip()]


RESULT_MAX = 1500


def _tail_lines(path):
    try:
        size = os.path.getsize(path)
        with open(path, "rb") as fh:
            fh.seek(max(0, size - TAIL_BYTES))
            raw = fh.read().decode("utf-8", errors="replace").splitlines()
    except OSError:
        return []
    return raw[1:] if size > TAIL_BYTES and raw else raw  # the first line may be cut


def _tool_label(block):
    inp = block.get("input") or {}
    arg = next((str(inp[k]) for k in ("command", "file_path", "pattern", "url", "query", "description", "prompt")
                if k in inp), "")
    arg = arg.splitlines()[0] if arg else ""
    return f"{block.get('name', 'tool')}({arg[:200]})"


# CFG-1369 (the DEV 2026-12-08: "this text is colored blue on the afos console view: ❯ <task-notification> … but it was not written
# by me"): Claude Code stores the harness's own turns as user rows. Measured 2026-12-08 on real transcripts: a background
# task's notification carries origin {kind: "task-notification"}, another session's message or an agent's hand-back origin
# {kind: "peer", from: "uds:…" | "<agent id>"}, his own lines {kind: "human"} or no origin (older rows); older rows and hooks
# are known by their first tag. Such a turn is a labelled notice, never his prompt.
_NOTICE_HEADS = (("<task-notification", "background task"), ("[SYSTEM NOTIFICATION", "system"), ("<system-reminder", "system"),
                 ("Stop hook", "hook"), ("<user-prompt-submit-hook", "hook"), ("<local-command-stdout", "command output"))
_XFROM = re.compile(r'<cross-session-message[^>]*?\bfrom="([^"]*)"')
_TAG = re.compile(r"<[^>]+>")


def _notice_text(s):
    summ = re.search(r"<summary>(.*?)</summary>", s, re.S)
    if summ:
        ev = re.search(r"<event>(.*?)</event>", s, re.S) or re.search(r"<status>(.*?)</status>", s, re.S)
        s = summ.group(1) + (f" — {ev.group(1)}" if ev else "")
    else:
        s = _TAG.sub(" ", s)
    s = " ".join(s.split())
    return s if len(s) <= RESULT_MAX else s[:RESULT_MAX] + "…"


def notice(e, text):
    """(label, text) when a user row is the harness's turn — a background task, a hook, an agent's report, another session's
    message, a system note — else None: his own line."""
    o = e.get("origin") if isinstance(e.get("origin"), dict) else {}
    kind, s = o.get("kind"), str(text or "").lstrip()
    if kind == "task-notification":
        label = "background task"
    elif kind == "peer":
        frm = str(o.get("from") or "")
        label = "message from another session" if not frm or frm.startswith("uds:") else "agent report"
    else:
        m = _XFROM.match(s)
        label = (f"message from {m.group(1)}" if m.group(1) else "message from another session") if m else \
            next((lab for head, lab in _NOTICE_HEADS if s.startswith(head)), None)
        if label is None and kind and kind != "human":
            label = str(kind).replace("-", " ")
    return (label, _notice_text(s)) if label else None


def console_view(path, limit=200):
    """The expert view: the whole stream as Claude Code's normal console view shows it (CFG-1380, aos/ccconsole.py) — every
    entry with a stable `id` (its row's uuid, else the row's hash and how often that row came before, and the block's place),
    so the page updates the console in place and a row the tail holds twice shows once (CFG-1368)."""
    from aos import ccconsole   # it builds on this module's readers
    return ccconsole.console_view(path, limit)


# CFG-1322 (the DEV 2026-12-06: "answers should be shown in summary in the chat after answering"): what Claude Code 2.1.280 writes
# as an AskUserQuestion's result (rows measured 2026-12-06; the texts from bin/claude.exe). Answered: content "Your questions
# have been answered: "Q"="A", …" or "The user answered: …", toolUseResult {questions, answers: {question text: answer}} —
# a skipped question is simply absent from `answers`. Declined (Esc): "User declined to answer questions". Chat about this:
# an is_error result, Claude Code's denial text followed by "The user wants to clarify these questions". A permission
# denied on any other tool: the same denial text — shown as one line naming the tool.
DENIED = "The user doesn't want to proceed with this tool use"
CLARIFY = "The user wants to clarify these questions"
DECLINED = "User declined to answer questions"
_PAIR = re.compile(r'"((?:[^"\\]|\\.)*)"="((?:[^"\\]|\\.)*)"')
QNAME_MAX = 60


def _qname(q):
    """How a question is named in the summary: its header, else its text cut to QNAME_MAX characters."""
    h = " ".join(str(q.get("header") or "").split())
    if h:
        return h
    t = " ".join(str(q.get("question") or "").split())
    return t if len(t) <= QNAME_MAX else t[:QNAME_MAX - 1].rstrip() + "…"


def _answers_of(block, result):
    """{question text: answer} of an answered round: toolUseResult.answers, else the "Q"="A" pairs of the content."""
    if isinstance(result, dict) and isinstance(result.get("answers"), dict):
        return {str(k): str(v) for k, v in result["answers"].items()}
    c = block.get("content")
    if isinstance(c, list):
        c = " ".join(b.get("text", "") for b in c if isinstance(b, dict))
    return {a.replace('\\"', '"'): b.replace('\\"', '"') for a, b in _PAIR.findall(str(c or ""))}


def ask_summary(ask, block, result, ts):
    """The chat's entry for an answered AskUserQuestion round: outcome answered | declined | chat, and per question its
    name and answer (None + skipped for one that got no answer; every question of a declined or chatted round)."""
    content = block.get("content")
    if isinstance(content, list):
        content = " ".join(b.get("text", "") for b in content if isinstance(b, dict))
    content = str(content or "")
    outcome = "declined" if DECLINED in content else "chat" if CLARIFY in content else "answered"
    answers = _answers_of(block, result) if outcome == "answered" else {}
    items = []
    for q in (ask.get("input") or {}).get("questions") or []:
        if not isinstance(q, dict):
            continue
        a = answers.get(" ".join(str(q.get("question") or "").split())) or answers.get(str(q.get("question") or ""))
        items.append({"q": _qname(q), "a": a if a else None, "skipped": not a})
    return {"role": "answers", "outcome": outcome, "id": ask.get("id"), "items": items, "ts": ts}


def _denied(block):
    c = block.get("content")
    if isinstance(c, list):
        c = " ".join(b.get("text", "") for b in c if isinstance(b, dict))
    return str(c or "").startswith(DENIED)


def _row_id(line, e, seen):
    """A row's stable id: its uuid, else its hash and how often that same row came before (CFG-1368's scheme, aos/ccconsole.py)."""
    if e.get("uuid"):
        return str(e["uuid"])
    h = hashlib.sha1(line.encode("utf-8", "replace")).hexdigest()[:12]
    seen[h] = seen.get(h, 0) + 1
    return f"h{h}" + (f"#{seen[h]}" if seen[h] > 1 else "")


_BOLD = re.compile(r"^\s*\*\*([^*\n]{1,40}?)\*\*")   # a reply opening with a persona's bold name (aos/pstate.py's)


def conversation(path, limit=40, busy=False, names=None, start=None):
    """The chat view (UN-002). CFG-1371: every entry carries a stable `id` as the console's do (CFG-1368) — his line its row's,
    a reply the id of its turn's first row with text, so a growing turn keeps its id — and a row the tail holds twice shows
    once; the page updates the chat in place by it, so a selection there survives the next refresh. An answered round keeps
    its question's id. CFG-1456 (the user: "it should be the persona in all session chats"): with `names` ({lower-case name:
    who}) each reply carries `persona` — who wrote it: the persona whose bold name opened a text of its turn, else the last one
    that did before it (a persona names herself once, then answers on), else `start` (whom the session started with)."""
    raw = _tail_lines(path)
    out, turn, last_ts, tools = [], [], None, {}   # tools: id → the tool_use block (an AskUserQuestion's questions, a tool's label)
    seen, rows, turn_id = {}, set(), None   # seen: a row hash's count; rows: the ids read so far; turn_id: the open turn's id
    speaker = start   # who answers now (CFG-1456)

    def close_turn(working=False):
        if turn:
            m = {"role": "assistant", "text": turn[-1], "ts": last_ts, "id": turn_id}
            if names is not None:
                m["persona"] = speaker
            if working:
                m["working"] = True
            out.append(m)

    for line in raw:
        try:
            e = json.loads(line)
        except ValueError:
            continue
        if not isinstance(e, dict):
            continue
        rid = _row_id(line, e, seen)
        if rid in rows:   # the same row twice (an overlapping tail): once
            continue
        rows.add(rid)
        queued = _queued_prompt(e)
        if queued:
            close_turn()
            turn = []
            out.append({"role": "user", "text": queued, "ts": e.get("timestamp"), "id": rid})
            continue
        if e.get("type") == "user":   # a harness turn (CFG-1369) ends the turn, unseen: the reply after it never replaces
            c = (e.get("message") or {}).get("content")   # the reply before it (the DEV 2026-12-08 ~23:4x); the raw text, as
            t = c if isinstance(c, str) else None   # _user_text drops harness tags as noise before notice() could see them
            if isinstance(c, list) and not any(isinstance(b, dict) and b.get("type") == "tool_result" for b in c):
                t = " ".join(b.get("text", "") for b in c if isinstance(b, dict) and b.get("type") == "text")
            if t and notice(e, t):
                close_turn()
                turn = []
                continue
        if e.get("isMeta") or e.get("type") not in ("user", "assistant"):
            continue
        content = (e.get("message") or {}).get("content")
        if e["type"] == "user":
            for b in content if isinstance(content, list) else []:   # a question's answer, a denied tool: shown where it happened
                if not (isinstance(b, dict) and b.get("type") == "tool_result"):
                    continue
                use = tools.pop(b.get("tool_use_id"), None)
                if use and use.get("name") == "AskUserQuestion":
                    close_turn()
                    turn = []
                    out.append(ask_summary(use, b, e.get("toolUseResult"), e.get("timestamp")))
                elif use and _denied(b):
                    close_turn()
                    turn = []
                    out.append({"role": "answers", "outcome": "denied", "id": use.get("id"), "items": [], "text": _tool_label(use), "ts": e.get("timestamp")})
            text = _user_text(content)
            if text is None or notice(e, text):   # the harness's turn is never his message (CFG-1369)
                continue
            close_turn()
            turn = []
            out.append({"role": "user", "text": text, "ts": e.get("timestamp"), "id": rid})
        else:
            for b in content if isinstance(content, list) else []:
                if isinstance(b, dict) and b.get("type") == "tool_use" and b.get("id"):
                    tools[b["id"]] = b
            texts = _assistant_texts(content)
            if texts:
                if not turn:
                    turn_id = rid
                if names:
                    m = _BOLD.match(texts[0])
                    speaker = names.get(m.group(1).strip().lower(), speaker) if m else speaker
                turn.extend(texts)
                last_ts = e.get("timestamp")
    close_turn(working=busy)
    return out[-limit:]
