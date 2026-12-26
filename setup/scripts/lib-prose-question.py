#!/usr/bin/env python3
"""lib-prose-question.py — the judge behind global/hooks/prose-question-stop.sh (CFG-1776).

A session that ends its turn with a question written as prose ("…should I apply it?", "tell me which…") asks a console the
owner is not reading: he works from AFOS or is AFK on Telegram, where only AskUserQuestion cards reach him (2026-12-25: six
such turns in three sessions). The Stop hook blocks that stop once per turn while he is at AFOS or AFK; this file decides.

  judge [--afk]      stdin: the Stop payload. Prints one JSON object: {"block": bool, "key": <turn key>, "hit": <kind: sentence>
                     or null, "asked": bool, "channel": afos|console|unknown, "afk": bool}. The transcript's tail (WINDOW bytes,
                     env PROSE_QUESTION_WINDOW, default 1 MiB) is read from the payload's transcript_path.
  text               stdin: an assistant text. Prints "<kind>: <sentence>" and exits 0 on a hit, exits 1 on none (tests).
  corpus <jsonl>     a labelled corpus ({"label": "ask"|"report", "text": …} per line): recall on ask, false positives on report.
  measure [--since YYYY-MM-DD] [--samples N] <transcript.jsonl>…   read-only over real transcripts: every turn's FINAL assistant
                     text (of that day, by the row's timestamp), how many the detector hits, how many of those turns asked a card
                     anyway (they would pass), the would-block rate, and N sampled hits verbatim (trimmed).

The detector (detect): the final text with fenced code, inline code, URLs, quoted spans, headings, table rows and blockquote
lines removed; its LAST paragraph (and the one before it when the last is a short list — options under a question); a hit is
  - a marker phrase: "should I", "shall I", "want me to", "do you want" anywhere; "tell me" / "let me know" only as an
    imperative (at a sentence start, after please/just/so/then/and/or/now, or after a comma-led clause) — never after a
    subject or a modal: "A watcher will tell me when it ends" is none;
  - or a sentence ending in "?" that is the paragraph's LAST sentence or addresses the reader ("you", "your"), and is not a
    tag question ("…, right?", "isn't it?"). A "?" mid-paragraph in a report ("Why did it loop? Because …") is none, and
    "?" items of a list paragraph are none (a report's open points); only the marker phrases count inside a list.
Prefer missing a few over blocking wrongly (the owner, CFG-1776).

The transcript (judge): the turn starts at the LAST user row that is a prompt — text, not a tool result, not Claude Code's
local-command meta rows, not this hook's own block fed back ("put that question in AskUserQuestion" in the row) — so a
second Stop of the same turn carries the same key (the row's uuid, else a hash of the row) and the hook lets it pass. The
channel is the LAST human word in the window, walking backwards: the afos-lines tag `=== AFOS from ` or the AFOS answer note
("answered this question in AFOS") in a user row's text or a hook_additional_context attachment → afos; the console answer
note → console; a typed prompt that is the AFOS wake word → afos; any other typed prompt → console; harness notices
(task-notification, agent-message, …) and tool results are skipped; nothing found → unknown. Tool-result CONTENT is never
read: a grep of the hooks would otherwise count as the tag. Standard library only.
"""
import hashlib
import json
import os
import re
import sys

WINDOW = int(os.environ.get("PROSE_QUESTION_WINDOW") or 1048576)
AFOS_TAG = "=== AFOS from "
AFOS_ANSWER = "answered this question in AFOS"
CONSOLE_ANSWER = "answered this question by typing at this console"
WAKE_WORD = (os.environ.get("AFOS_WAKE_WORD") or "afos").lower()
BLOCK_TEXT = "put that question in AskUserQuestion"
SYNTHETIC = re.compile(r"^\s*(<(task-notification|cross-session-message|agent-message)[\s>]|\[(Subagent hand-back|Cross-session idle notice)\]"
                       r"|(Another Claude session|A peer session) sent a message( while you were working)?:|Stop hook feedback)")
LOCAL_COMMAND = ("<local-command-", "<command-name>", "<command-message>", "<command-args>", "Caveat:")
PHRASES = re.compile(r"\b(should i|shall i|want me to|do you want)\b", re.I)
# "tell me" / "let me know" only as an IMPERATIVE: at a sentence start, after please / just / so / then / and / or / now, or
# after a comma-led clause (", tell me which"). Never after a subject or a modal: "A watcher will tell me when it ends" is a
# report (the host measurement of 2026-12-26, the one false positive in 338 turns).
TELL = re.compile(r"(?:^|[.!?:;,—–-]\s*|\b(?:please|just|so|then|and|or|now)\s+)(tell me|let me know)\b", re.I)
ADDRESS = re.compile(r"\b(you|your|yours)\b", re.I)
TAG_Q = re.compile(r"(,\s*(right|no|yes|correct|ok|okay)|\b(isn't|doesn't|wasn't|don't|aren't|didn't|won't|can't|couldn't|shouldn't|hasn't|haven't)"
                   r"\s+(it|they|you|we|that|this|he|she))\s*\?$", re.I)
FENCE = re.compile(r"```.*?(```|\Z)", re.S)
INLINE = re.compile(r"`[^`\n]*`")
QUOTED = re.compile(r'"[^"\n]{1,400}"|“[^”\n]{1,400}”|‘[^’\n]{1,400}’|«[^»\n]{1,400}»')
URL = re.compile(r"\S+://\S+")
LIST_LINE = re.compile(r"^\s*([-*•]|\d+[.)])\s")
SENT_END = re.compile(r"(?<=[.!?])\s+")


# ── the detector ─────────────────────────────────────────────────────────────
def strip_noise(text):
    """The author's own words as a console reader sees them: no code, URLs, quotes, headings, tables, blockquotes."""
    t = FENCE.sub(" ", text)
    t = INLINE.sub(" ", t)
    t = URL.sub(" ", t)
    t = QUOTED.sub(" ", t)
    t = t.replace("(?)", " ")
    keep = []
    for line in t.splitlines():
        keep.append("" if line.lstrip().startswith((">", "#", "|")) else line)
    return "\n".join(keep)


def paragraphs(text):
    return [p.strip() for p in re.split(r"\n\s*\n", text) if p.strip()]


def candidates(paras):
    """The last paragraph; with the one before it when the last is a short list (options under a question)."""
    if not paras:
        return []
    last = paras[-1]
    lines = last.splitlines()
    if len(paras) > 1 and len(lines) <= 8 and all(LIST_LINE.match(l) for l in lines):
        return [paras[-2], last]
    return [last]


def sentences(paragraph):
    return [s.strip() for s in SENT_END.split(paragraph.replace("\n", " ")) if s.strip()]


def question_hit(paragraph):
    """(kind, sentence) when the paragraph asks the reader something; None otherwise. In a LIST paragraph only the marker
    phrases count: "?" items are as often a report's open points for the session itself as questions for the owner."""
    m = PHRASES.search(paragraph) or TELL.search(paragraph)
    if m:
        word = next(g for g in m.groups() if g)
        return ("phrase " + word.lower(), sentence_at(paragraph, m.start()))
    if all(LIST_LINE.match(l) for l in paragraph.splitlines()):
        return None
    sents = sentences(paragraph)
    for i, s in enumerate(sents):
        core = s.rstrip(")*_ ")
        if not core.endswith("?") or len(core.split()) < 1 or TAG_Q.search(core):
            continue
        if i == len(sents) - 1 or ADDRESS.search(core):
            return ("question", s)
    return None


def sentence_at(paragraph, pos):
    flat = paragraph.replace("\n", " ")
    start, end = 0, len(flat)
    for m in SENT_END.finditer(flat):
        if m.end() <= pos:
            start = m.end()
        elif m.start() >= pos:
            end = m.start()
            break
    return flat[start:end].strip()


def detect(text):
    """'<kind>: <sentence>' for a final assistant text that asks the reader something, else None."""
    if not isinstance(text, str) or not text.strip():
        return None
    for p in candidates(paragraphs(strip_noise(text))):
        hit = question_hit(p)
        if hit:
            return "%s: %s" % hit
    return None


# ── the transcript ───────────────────────────────────────────────────────────
def rows(path, window=WINDOW):
    """(row dict, raw line) pairs of the transcript's tail, the first (possibly cut) line dropped."""
    size = os.path.getsize(path)
    with open(path, "rb") as fh:
        fh.seek(max(0, size - window))
        lines = fh.read().decode("utf-8", "replace").splitlines()
    if size > window and lines:
        lines = lines[1:]
    out = []
    for line in lines:
        try:
            e = json.loads(line)
        except ValueError:
            continue
        if isinstance(e, dict):
            out.append((e, line))
    return out


def blocks(e):
    c = (e.get("message") or {}).get("content")
    if isinstance(c, str):
        return [{"type": "text", "text": c}]
    return [b for b in c if isinstance(b, dict)] if isinstance(c, list) else []


def user_texts(e):
    """(texts outside tool_result blocks, has a tool_result) of a user row."""
    bl = blocks(e)
    texts = [str(b.get("text") or "") for b in bl if b.get("type") == "text"]
    return texts, any(b.get("type") == "tool_result" for b in bl)


def is_prompt(e):
    """A user row the model answers: text, no tool result, not a local-command meta row, not this hook's own feedback."""
    if e.get("type") != "user":
        return False
    texts, has_result = user_texts(e)
    s = "\n".join(texts)
    if has_result or not s.strip():
        return False
    if e.get("isMeta") and s.lstrip().startswith(LOCAL_COMMAND):
        return False
    return BLOCK_TEXT not in s


def turn_start(pairs):
    for i in range(len(pairs) - 1, -1, -1):
        if is_prompt(pairs[i][0]):
            return i
    return None


def row_key(pair):
    e, line = pair
    u = e.get("uuid")
    return u if isinstance(u, str) and u else "h-" + hashlib.sha1(line.encode("utf-8", "replace")).hexdigest()[:16]


def asked_card(pairs):
    return any(e.get("type") == "assistant" and any(b.get("type") == "tool_use" and b.get("name") == "AskUserQuestion" for b in blocks(e))
               for e, _ in pairs)


def last_channel(pairs):
    """afos | console | unknown — where the last human word in the window came from."""
    for e, _ in reversed(pairs):
        t = e.get("type")
        if t == "attachment":
            s = json.dumps(e.get("attachment") or {}, ensure_ascii=False)
            if AFOS_TAG in s or AFOS_ANSWER in s:
                return "afos"
            if CONSOLE_ANSWER in s:
                return "console"
            continue
        if t != "user":
            continue
        texts, has_result = user_texts(e)
        s = "\n".join(texts)
        if AFOS_TAG in s or AFOS_ANSWER in s:
            return "afos"
        if CONSOLE_ANSWER in s:
            return "console"
        if has_result or not s.strip():
            continue
        if (e.get("isMeta") and s.lstrip().startswith(LOCAL_COMMAND)) or BLOCK_TEXT in s or SYNTHETIC.match(s):
            continue
        return "afos" if s.strip().lower() == WAKE_WORD else "console"
    return "unknown"


def final_text(payload, pairs):
    t = payload.get("last_assistant_message")
    if isinstance(t, str) and t.strip():
        return t
    for e, _ in reversed(pairs):
        if e.get("type") != "assistant":
            continue
        bl = blocks(e)
        if any(b.get("type") == "tool_use" for b in bl):
            return None
        texts = [str(b.get("text") or "") for b in bl if b.get("type") == "text"]
        return "\n".join(texts) if texts else None
    return None


def judge(payload, pairs, afk):
    start = turn_start(pairs)
    turn = pairs[start + 1:] if start is not None else pairs
    hit = detect(final_text(payload, pairs))
    asked = asked_card(turn)
    channel = last_channel(pairs)
    return {"block": bool(hit) and not asked and (afk or channel == "afos"),
            "key": row_key(pairs[start]) if start is not None else "none",
            "hit": hit, "asked": asked, "channel": channel, "afk": afk}


# ── CLIs ─────────────────────────────────────────────────────────────────────
def cmd_judge(argv):
    payload = json.load(sys.stdin)
    path = payload.get("transcript_path") if isinstance(payload, dict) else None
    if not isinstance(path, str) or not os.path.isfile(path):
        print(json.dumps({"block": False, "key": "none", "hit": None, "asked": False, "channel": "unknown", "afk": "--afk" in argv}))
        return 0
    print(json.dumps(judge(payload, rows(path), "--afk" in argv), ensure_ascii=False))
    return 0


def cmd_text():
    hit = detect(sys.stdin.read())
    if hit:
        print(hit)
    return 0 if hit else 1


def cmd_corpus(argv):
    n = {"ask": 0, "report": 0}
    hits = {"ask": 0, "report": 0}
    wrong = []
    with open(argv[0], encoding="utf-8") as fh:
        for line in fh:
            d = json.loads(line)
            lab, hit = d["label"], detect(d["text"])
            n[lab] += 1
            hits[lab] += bool(hit)
            if (lab == "ask") != bool(hit):
                wrong.append("%s: %r -> %s" % (lab, d["text"][:100], hit))
    recall = 100.0 * hits["ask"] / max(1, n["ask"])
    fp = 100.0 * hits["report"] / max(1, n["report"])
    print("ask=%d ask_hit=%d recall_pct=%.1f report=%d report_hit=%d fp_pct=%.1f" % (n["ask"], hits["ask"], recall, n["report"], hits["report"], fp))
    if "--verbose" in argv:
        print("\n".join(wrong))
    return 0


def turns(path, since):
    """(final text, asked, file) per turn of one transcript: a turn = a prompt row up to its turn_duration (or the next prompt)."""
    cur = None
    with open(path, encoding="utf-8", errors="replace") as fh:
        for line in fh:
            try:
                e = json.loads(line)
            except ValueError:
                continue
            if not isinstance(e, dict) or e.get("isSidechain"):
                continue
            t = e.get("type")
            if t == "user" and is_prompt(e):
                if cur and cur["final"]:
                    yield cur
                cur = {"final": None, "asked": False, "ts": "", "file": path}
            elif t == "assistant" and cur is not None:
                bl = blocks(e)
                cur["asked"] |= any(b.get("type") == "tool_use" and b.get("name") == "AskUserQuestion" for b in bl)
                texts = [str(b.get("text") or "") for b in bl if b.get("type") == "text"]
                cur["final"] = "\n".join(texts) if texts and not any(b.get("type") == "tool_use" for b in bl) else None
                cur["ts"] = str(e.get("timestamp") or "")
            elif t == "system" and e.get("subtype") == "turn_duration" and cur is not None:
                if cur["final"] and (not since or cur["ts"].startswith(since)):
                    yield cur
                cur = None
    if cur and cur["final"] and (not since or cur["ts"].startswith(since)):
        yield cur


def cmd_measure(argv):
    since, samples, files = "", 5, []
    i = 0
    while i < len(argv):
        if argv[i] == "--since":
            since, i = argv[i + 1], i + 2
        elif argv[i] == "--samples":
            samples, i = int(argv[i + 1]), i + 2
        else:
            files.append(argv[i])
            i += 1
    total = hits = with_ask = 0
    sampled = []
    for f in files:
        for turn in turns(f, since):
            total += 1
            hit = detect(turn["final"])
            if not hit:
                continue
            hits += 1
            with_ask += turn["asked"]
            if not turn["asked"] and len(sampled) < samples:
                sampled.append("sample: %s | %s | %s" % (os.path.basename(f)[:24], hit[:200].replace("\n", " "), turn["final"].strip()[-160:].replace("\n", " ")))
    block = hits - with_ask
    print("files=%d turns=%d hits=%d hits_with_ask=%d would_block=%d rate_pct=%.1f" % (len(files), total, hits, with_ask, block, 100.0 * block / max(1, total)))
    print("\n".join(sampled))
    return 0


def main(argv):
    cmd = argv[0] if argv else ""
    if cmd == "judge":
        return cmd_judge(argv[1:])
    if cmd == "text":
        return cmd_text()
    if cmd == "corpus" and len(argv) > 1:
        return cmd_corpus(argv[1:])
    if cmd == "measure" and len(argv) > 1:
        return cmd_measure(argv[1:])
    sys.stderr.write("usage: lib-prose-question.py judge [--afk] | text | corpus <jsonl> [--verbose] | measure [--since D] [--samples N] <jsonl>...\n")
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
