"""A session's waiting question or dialog, shown in its tab and answered with the user's pick (UN-052).

An AskUserQuestion is read from the session's TRANSCRIPT (CFG-1283): the open tool_use carries every question, header,
option (label, description, preview) and multiSelect — the screen parse before it refused multi-question calls and long
texts ("the question cannot be asked in the chat", the DEV 2026-12-04). The screen (`remote-session.sh <pid> dialog`,
read-only) stays for permission and other dialogs. A round is answered through the driver as ONE action — `answer` for
one question, `answer-all` for several — every answer pinned to its question's text, so a question that changed gets
nothing typed. The picks go in as --ordered, the user's per-instance words for the typing gate (CFG-1028). The pin is the
question's whole text when short, else its OPENING ending in … (`pin`, CFG-1390), so a question of any length is answerable.
"""
import json
import os
import re
import subprocess
import unicodedata

ASK_TAIL = 262144   # bytes of a transcript's end read for an open question — remote-session's RS_ASK_TAIL
TEXT_MAX = 2000     # the driver's limit for an Other text (rs_answer_args; 500 until CFG-1390 — the user's answers run to ~400 characters)
PIN_LEN = 200       # characters of a question's opening that make its pin (CFG-1390) — setup/scripts/lib-rs-screen.py OPENING, the same number
PIN_MARK = "…"      # ends an opening pin: the driver then checks that the screen's question STARTS with it
ROUND_TIMEOUT = 240   # s for a whole round through the driver (up to 4 questions × its 3 s + 15 s waits, the review page, slack)
# CFG-1542 S6 (the owner, Q-1542-9): the driver presses keys in a console only as a labelled LAST RESORT — every keystroke verb
# carries `--last-resort "<why>"` (logged by the driver as KEYSTROKE_ANSWER, reported on Telegram under AFK); without it the
# driver refuses. A question the session's hook holds is answered through its slot by the driver with or without the flag (no
# key) — and the server never runs the driver for an unheld question (CFG-1503) — so these reasons name the two cases left.
LAST_RESORT_ASK = "AFOS: no hook holds this question for AFOS — its console draws Claude Code's own picker (CFG-1542 S6 last resort)"
LAST_RESORT_DIALOG = "AFOS: a console dialog no hook holds for AFOS (a startup dialog, or a permission prompt of a session without the S4 hook) — S6 last resort"
_NUMBERED = re.compile(r"^(\d+)\.\s+")
_HEAD = re.compile(r"^pid (\d+) shows (.+?) — (\d+) options")


def _ask_blocks(path, tail):
    """(asked, answered) of the transcript's tail: the AskUserQuestion tool_use blocks in order, and the ids answered."""
    try:
        with open(path, "rb") as fh:
            fh.seek(max(0, os.path.getsize(path) - tail))
            raw = fh.read().decode("utf-8", errors="replace").splitlines()
    except (OSError, TypeError):
        return [], set()
    asked, answered = [], set()
    for line in raw:
        try:
            content = (json.loads(line).get("message") or {}).get("content")
        except (ValueError, AttributeError):
            continue
        for b in content if isinstance(content, list) else []:
            if isinstance(b, dict) and b.get("type") == "tool_use" and b.get("name") == "AskUserQuestion":
                asked.append(b)
            elif isinstance(b, dict) and b.get("type") == "tool_result":
                answered.add(b.get("tool_use_id"))
    return asked, answered


def ask_pending(path, tail=ASK_TAIL):
    """True while the transcript's tail holds an AskUserQuestion with no answer yet — the same check remote-session's
    dialog guard makes (rs_ask_pending, CFG-1162). Claude Code's session record does not say "waiting" for the whole
    time a question is shown, so the record alone left the question card off the page (CFG-1218)."""
    asked, answered = _ask_blocks(path, tail)
    return any(b.get("id") and b.get("id") not in answered for b in asked)


def norm(text):
    """Whitespace collapsed to one space, as lib-rs-screen.py's `norm` reads the screen (a pin must match it). The driver
    normalises the pin again with that `norm` and compares with its `pinned` (CFG-1377: a spinner glyph after the screen's
    text, the wrap's spaces and a stale cell at a wrapped row's end are no mismatch), so nothing more is needed here."""
    return " ".join(str(text if text is not None else "").split())


def pin(text):
    """The pin for a question (CFG-1390): its flattened text (norm, control characters dropped) when it fits PIN_LEN characters,
    else its first PIN_LEN characters followed by … — the driver (lib-rs-screen.py `pinned`) reads a pin ending in … as the
    question's OPENING and requires the screen's question to START with it. So a question of any length is answerable (live
    2026-12-09 ~08:3x: a project's ~1,500-character, several-paragraph question was refused — "answer question is longer than
    1000 characters"; the DEV: "long explanations on questions are usually a good thing"), the pin stays far under the driver's cap,
    and a question that differs inside the opening is still refused. The screen's reading of a question that long garbles deep
    inside anyway (stale cells, a chunk missing), so the whole text could never be compared with it."""
    t = "".join(ch for ch in norm(text) if unicodedata.category(ch) != "Cc")
    return t if len(t) <= PIN_LEN else t[:PIN_LEN].rstrip() + PIN_MARK


def _question(q):
    if not isinstance(q, dict):
        return None
    opts = [{"label": norm(o.get("label")), "description": norm(o.get("description")) if isinstance(o.get("description"), str) else "",
             "preview": o["preview"] if isinstance(o.get("preview"), str) and o["preview"].strip() else None}
            for o in (q.get("options") if isinstance(q.get("options"), list) else []) if isinstance(o, dict) and norm(o.get("label"))]
    text = norm(q.get("question"))
    if not text or not opts:
        return None
    return {"question": text, "header": norm(q.get("header")), "multiSelect": bool(q.get("multiSelect")), "options": opts}


def option_pick(q, text):
    """CFG-1471's exception: the 1-based option of question `q` a chat line names EXACTLY — its number, or its label (any case, spaces
    folded) — else None. "One card" is not "One card (Recommended)"; a label two options share picks none."""
    t = norm(text)
    opts = q.get("options") if isinstance(q, dict) and isinstance(q.get("options"), list) else []
    if t.isdigit() and 1 <= int(t) <= len(opts):
        return int(t)
    low = t.casefold()
    hits = [i for i, o in enumerate(opts, 1) if isinstance(o, dict) and norm(o.get("label")).casefold() == low]
    return hits[0] if len(hits) == 1 else None


def ask_open(path, tail=ASK_TAIL):
    """The open AskUserQuestion — {"id", "questions": [{question, header, multiSelect, options: [{label, description,
    preview}]}]} — or None: none open, or one without a readable question (then the screen path decides)."""
    asked, answered = _ask_blocks(path, tail)
    for b in reversed(asked):
        if not b.get("id") or b.get("id") in answered:
            continue
        qs = [_question(q) for q in ((b.get("input") or {}).get("questions") or [])]
        return {"id": b["id"], "questions": qs} if qs and all(qs) else None
    return None


def _answer(i, q, a):
    """(picks, text) for question i of a round, checked against the question; ([], "") for one left blank — Q-1322-SKIP:
    it goes to the console as Claude Code's own no answer; ValueError says what is wrong."""
    text = norm((a or {}).get("text"))
    picks = sorted({int(p) for p in (a or {}).get("picks", []) if str(p).isdigit()})
    n = len(q["options"])
    if any(p < 1 or p > n for p in picks):
        raise ValueError(f"question {i}: a pick is not one of its {n} options")
    if text and q["multiSelect"] is False:
        picks = []   # the console does the same: text on "Type something" replaces the pick
    if len(picks) > 1 and not q["multiSelect"]:
        raise ValueError(f"question {i} takes one pick")
    if len(text) > TEXT_MAX:
        raise ValueError(f"question {i}: the text is longer than {TEXT_MAX} characters")
    if text and text[0] in "-0123456789":
        raise ValueError(f"question {i}: a text may not start with a digit or '-' (a digit would act as an option key in the console) — rephrase it")
    return picks, text


def round_args(pid, ask, answers):
    """The driver's argv (without the script) and the --ordered words for a whole round: `answer` with its pin for one
    question (the verb proven live), `answer-all q <text> … q <text> …` for several — a question left blank as its `skip`
    group (Q-1322-SKIP, the DEV: "Send what's answered"), at least one answered. ValueError when nothing is answered or an
    answer does not fit its question — nothing is typed then."""
    qs = ask["questions"]
    if not isinstance(answers, list) or len(answers) != len(qs):
        raise ValueError(f"every question needs an answer or a blank: {len(qs)} asked, {len(answers) if isinstance(answers, list) else 0} given")
    groups, said = [], []
    for i, (q, a) in enumerate(zip(qs, answers), 1):
        picks, text = _answer(i, q, a)
        g = [" ".join(map(str, picks))] if picks else []
        if text:
            g += ["text", text]
        groups.append((pin(q["question"]), g or ["skip"]))   # the pin: the whole question, or a long one's opening ending in … (CFG-1390)
        chosen = ", ".join(q["options"][p - 1]["label"] for p in picks) + (f"{'; ' if picks else ''}text: {text}" if text else "") or "no answer"
        said.append(f"{norm(q['question'])[:80]} → {chosen}")
    if all(g == ["skip"] for _, g in groups):
        raise ValueError("at least one question needs a pick or a text — Decline is the way to answer none")
    words = f"answered in aos-shell: " + " · ".join(said)
    tail = ["--last-resort", LAST_RESORT_ASK, "--ordered", words]   # keys only as a labelled last resort (CFG-1542 S6)
    if len(groups) == 1:
        q, g = groups[0]
        return [str(pid), "answer", *g, "question", q, *tail], words
    args = [str(pid), "answer-all"]
    for q, g in groups:
        args += ["q", q, *g]
    return args + tail, words


def decline_args(pid, ask):
    """The driver's `decline` (Esc on the round, Claude Code's own "Esc to cancel"), pinned to the round's first question
    (the one its console shows first) — Q-1322-DECLINE; the Esc is a keystroke, so it carries the last-resort label (S6)."""
    q = norm(ask["questions"][0]["question"])
    words = f"declined in aos-shell: {q[:80]}"
    return [str(pid), "decline", "question", pin(q), "--last-resort", LAST_RESORT_ASK, "--ordered", words], words


def chat_args(pid, ask, line):
    """The driver's `chat-about`, pinned to the round's first question; the user's line itself goes in afterwards with `send`
    (server.py). Since CFG-1542 S6 the driver presses no key for it (Claude Code 2.1.339+ draws no `Chat about this` line): it
    writes the slot's chat record while the session's hook holds the question, else refuses naming decline + send — so this
    call carries NO last-resort label. ValueError on an empty line."""
    line = norm(line)
    if not line:
        raise ValueError("say what you want to chat about — the line goes to the session once the round is closed")
    q = norm(ask["questions"][0]["question"])
    words = f"chat about this in aos-shell: {line[:80]}"
    return [str(pid), "chat-about", "question", pin(q), "--ordered", words], words
_OPT = re.compile(r"^\s+(\d+)\. (\[(?:✔| )\] )?(.*)$")
_DIALOG_CMD = re.compile(r"answer-dialog (\S+) ")


def parse_dialog(text):
    text = (text or "").strip()
    if not text:
        return None
    if "answer it in that terminal" in text:
        return {"kind": "console-only", "label": text.splitlines()[0], "options": [], "question": None}
    lines = text.splitlines()
    head = _HEAD.match(lines[0])
    if not head:
        return None
    opts, question, kind, shown, refusal, call = [], None, "approval", None, None, None
    for line in lines[1:]:
        m = _OPT.match(line)
        if m and not line.startswith("answer with"):
            box = m.group(2)
            text = m.group(3).strip()
            dup = _NUMBERED.match(text)   # CFG-1542 S4: a numbered picker (a permission prompt) read as "1. 1. Yes" — the number once
            if dup and dup.group(1) == m.group(1):
                text = text[dup.end():].strip()
            opts.append({"n": int(m.group(1)), "text": text,
                         "checked": None if box is None else box.startswith("[✔")})
        elif line.strip().startswith("the question:"):
            question = line.split("the question:", 1)[1].strip()
        elif line.strip().startswith("the refusal:"):   # CFG-1768: the auto-mode refusal prompt — "<tool> — <reason>", for the card
            refusal = line.split("the refusal:", 1)[1].strip()
        elif line.strip().startswith("the call:"):      # CFG-1768: the call the classifier refused, as the screen shows it
            call = line.split("the call:", 1)[1].strip()
        elif line.startswith("answer with:"):
            if " answer-dialog " in line:
                d = _DIALOG_CMD.search(line)
                shown = d.group(1) if d else None
            else:
                kind = "ask-multi" if "boxes to tick" in line else "ask-single"
    if question and question.startswith("(its text cannot be read"):
        question = None
    return {"kind": kind, "label": head.group(2), "options": opts, "question": question, "shown": shown, "refusal": refusal, "call": call}


def refusal_parts(d):
    """CFG-1768: (tool, reason) of a parsed auto-deny report (`the refusal: <tool> — <reason>`): the tool "?" when none was read, the
    reason None when none."""
    text = str((d or {}).get("refusal") or "")
    tool, reason = text.split(" — ", 1) if " — " in text else (text, "")
    return tool.strip() or "?", reason.strip() or None


def same_dialog(d, expect):
    """CFG-1768 F4: is the dialog `d` on the screen now the one the card `expect` was drawn from — the same name (`shown`), tool (any
    case) and call (whitespace folded)? Two refusals in a row look alike but for their call: a click meant for the first must never
    press the second's option. A click without expectations (`expect` empty: a page older than the server, a stale tab) is never the
    refusal prompt it did not name — False for auto-deny; Claude Code's own one-per-session dialogs (trust, imports, MCP) need none —
    True. No dialog — False."""
    if not isinstance(d, dict):
        return False
    if not expect:
        return d.get("shown") != "auto-deny"
    if "shown" in expect and (expect.get("shown") or None) != (d.get("shown") or None):
        return False
    tool, _ = refusal_parts(d)
    if "tool" in expect and norm(expect.get("tool")).casefold() != norm(tool).casefold():
        return False
    return "what" not in expect or norm(expect.get("what")) == norm(d.get("call"))


class DialogClient:
    def __init__(self, script, timeout=60):
        self.script, self.timeout = script, timeout

    def _run(self, *args, timeout=None):
        if not os.path.isfile(self.script):
            return None
        try:
            r = subprocess.run(["bash", self.script, *map(str, args)], capture_output=True, text=True, timeout=timeout or self.timeout)
        except (OSError, subprocess.TimeoutExpired):
            return None
        return r

    def read(self, pid):
        r = self._run(pid, "dialog")
        return parse_dialog(r.stdout) if r is not None and r.returncode == 0 else None

    def answer(self, pid, picks, text=None, expect=None):
        """The pick alone — answer_why's ok (the remote client over the hop, older callers)."""
        return self.answer_why(pid, picks, text, expect)[0]

    def answer_why(self, pid, picks, text=None, expect=None):
        """(ok, why) of a pick into the dialog on pid's screen. The dialog is read AGAIN first and must be the one the card was drawn
        from (`expect`: its name, tool and call — same_dialog, CFG-1768 F4), else "changed" and no key is pressed — "stale" when the
        click named no dialog at all for a refusal prompt (a page older than the server: reload it); "gone" when no dialog with
        options is up; "refused" when the picks do not fit it or the driver refused; None with ok."""
        d = self.read(pid)
        if not d or d["kind"] == "console-only":
            return False, "gone"
        if not same_dialog(d, expect):
            return False, "changed" if expect else "stale"
        by_n = {o["n"]: o["text"] for o in d["options"]}
        if any(p not in by_n for p in picks) or (not picks and not text):
            return False, "refused"
        if d["kind"] == "approval":
            if len(picks) != 1 or not d["shown"]:
                return False, "refused"
            words = f"picked {picks[0]}: {by_n[picks[0]]}"
            args = [pid, "answer-dialog", d["shown"], picks[0], "--last-resort", LAST_RESORT_DIALOG, "--ordered", words]
        else:
            args = [pid, "answer"]
            if picks:
                args.append(" ".join(map(str, picks)))
            if text:
                args += ["text", text]
            if d["question"]:
                args += ["question", pin(d["question"])]   # a long screen question by its opening too (CFG-1390)
            chosen = "; ".join(f"{p}: {by_n[p]}" for p in picks) or f"text: {text}"
            words = f"picked {chosen}" + (f" ({norm(d['question'])[:80]})" if d["question"] else "")
            args += ["--last-resort", LAST_RESORT_ASK, "--ordered", words]   # the screen path: keys, a labelled last resort (S6)
        r = self._run(*args)
        ok = r is not None and r.returncode == 0
        return ok, None if ok else "refused"

    def answer_round(self, pid, ask, answers):
        """The card's "Send answers" (CFG-1283): the whole round as ONE driver call, each answer pinned to its question.
        (ok, reason): the reason is the round's own problem (nothing typed), else the driver's last message line — what
        it refused or where it stopped — for the card."""
        return self._round(round_args, pid, ask, answers)

    def decline_round(self, pid, ask):
        """The card's "Decline" (Q-1322-DECLINE): Esc on the round through the driver."""
        return self._round(decline_args, pid, ask)

    def chat_round(self, pid, ask, line):
        """The card's "Chat about this": the round closed through the driver — the slot's chat record while the hook holds the
        question; a question nobody holds is refused by the driver (no `Chat about this` key since Claude Code 2.1.339, CFG-1542
        S6) and the reason reaches the card; the caller sends the line afterwards."""
        return self._round(chat_args, pid, ask, line)

    def _round(self, build, pid, *rest):
        try:
            args, _ = build(pid, *rest)
        except ValueError as e:
            return False, str(e)
        # a round's own waits bound it (per question: the pin, each key's effect, the move to the next question): never
        # cut the driver off mid-round with a short timeout — a killed driver would leave the console half-answered
        r = self._run(*args, timeout=ROUND_TIMEOUT)
        if r is None:
            return False, "the session driver could not be run"
        if r.returncode == 0:
            return True, ""
        last = next((l for l in reversed((r.stderr or "").splitlines()) if l.strip()), f"remote-session exited {r.returncode}")
        return False, re.sub(r"^remote-session: ", "", last.strip())
