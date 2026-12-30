#!/usr/bin/env bash
# lib-afd-relay-py.sh — the one python program behind lib-afd-relay.sh (CFG-1809 (b)), held in _AFD_RELAY_PY and run by
# `_afd_relay_py <mode>` with `python3 -I`; sourced by lib-afd-relay.sh and nothing else. Modes: selectors (a queue line's
# relay_q / relay_from), record (the last answer line under a header in the consent record, with its age and UTC time), fields,
# question (a server question row: the ONE question headed <Q-ID>, the user's words cross-checking the recorded answer — LOW-1),
# message (a server message row's text and time), transcript (MED-1: do the session's transcripts confirm the record?),
# delivered / record_write (the once-per-answer delivery record, Q-1809B-ONCE), queue_line. Every refusal is a fixed phrase with
# validated values only (ids, the Q-ID — review LOW-4): nothing of a row, a record or a transcript is echoed.
# A quoted heredoc, not a single-quoted string: an apostrophe in the program must not end it.
IFS= read -r -d '' _AFD_RELAY_PY << 'PY' || true
import calendar, datetime, json, re, sys, time
MODE = sys.argv[1]
ORIGIN = re.compile(r"^\[([^\]\s]+)\]")
QMARK = "Question from Claude (AFK):"
HEAD = "Question ID: "

def one_line(s): return " ".join(re.sub(r"[\x00-\x1f\x7f]", " ", str(s or "")).split())
def when(s):
    m = re.match(r"(\d{4}-\d{2}-\d{2})[T ](\d{2}:\d{2})", str(s or "")); return ("%s %s UTC" % (m.group(1), m.group(2))) if m else ""
def load():
    try: d = json.loads(sys.stdin.read() or "null")
    except ValueError: d = None
    return d if isinstance(d, dict) else {}
def refused(why): print("refused " + one_line(why)); sys.exit(1)
def selectors():
    d = load(); print("\x1f".join(d.get(k) if isinstance(d.get(k), str) else "" for k in ("relay_q", "relay_from")))
def age_of(r):
    """Seconds since his answer: the record's Telegram time (UTC) when it has one, else its local time; "" unreadable."""
    m = re.match(r"(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2}):(\d{2})", str(r.get("tg_date") or ""))
    try:
        if m: return max(0, int(time.time() - calendar.timegm(tuple(int(x) for x in m.groups()) + (0, 0, 0))))
        t = datetime.datetime.fromisoformat(str(r.get("time") or ""))
        now = datetime.datetime.now(t.tzinfo) if t.tzinfo else datetime.datetime.now()
        return max(0, int((now - t).total_seconds()))
    except (ValueError, TypeError, OverflowError): return ""

def record():
    f, qid, last = sys.argv[2], sys.argv[3], None
    try: fh = open(f, errors="replace")
    except FileNotFoundError: sys.exit(1)   # no consent record on this machine yet: nothing of his is on record
    except OSError: sys.exit(2)
    with fh:
        for l in fh:
            try: r = json.loads(l)
            except ValueError: continue
            if isinstance(r, dict) and "target" not in r and str(r.get("header") or "").strip() == qid and isinstance(r.get("answer"), str): last = r
    if last is None: sys.exit(1)
    last["age"] = age_of(last); last["time_utc"] = utc_of(last); print(json.dumps(last))

def utc_of(r):
    """The answer's time for the label: the record's Telegram time (UTC) when it has one, else its local time as UTC."""
    m = re.match(r"(\d{4}-\d{2}-\d{2})[T ](\d{2}:\d{2})", str(r.get("tg_date") or ""))
    if m: return "%s %s UTC" % (m.group(1), m.group(2))
    try: return datetime.datetime.fromisoformat(str(r.get("time") or "")).astimezone(datetime.timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
    except (ValueError, TypeError, OverflowError, OSError): return ""

def fields():
    d = load(); out = []
    for k in sys.argv[2:]:
        v = d.get(k)
        out.append("false" if (k == "mapped" and v is False) else (str(v) if isinstance(v, (str, int)) and not isinstance(v, bool) else ""))
    print("\x1f".join(re.sub(r"[\x00-\x1f\x7f]", " ", x) for x in out))   # one line per field: a control character never splits the read

def norm(s): return " ".join(str(s or "").casefold().split())
def sections(block):
    """[[header, question lines, option labels]] of a rendered round (afd_ask_render: 'Question ID: <h>', the question, '  N) label')."""
    out = []
    for l in block.splitlines():
        if l.startswith(HEAD): out.append([l[len(HEAD):].strip(), [], []]); continue
        if not out: out.append(["", [], []])
        m = re.match(r"^  (\d+)\) (.*)$", l)
        if m: out[-1][2].append(m.group(2))
        elif l.strip(): out[-1][1].append(l)
    return out
def fits(answer, words, options, k, n):
    """LOW-1: do the user's raw words pick the recorded (mapped) answer? The whole reply as the label; a round's k-th token
    (positional, decisive); else a standalone option number or the label inside the reply; a multiSelect's labels, all of them."""
    a, r = norm(answer), norm(words)
    if not a or not r: return False
    if a == r: return True
    def pick(tok): return norm(options[int(tok) - 1]) if tok.isdigit() and 1 <= int(tok) <= len(options) else norm(tok)
    toks = r.split()
    if len(toks) == n + 1 and re.fullmatch(r"(?:[#@]?\d+[:,.)]?|q-[a-z0-9-]+)", toks[0]): toks = toks[1:]   # a leading question number / ID
    if n > 1 and len(toks) == n: return pick(toks[k]) == a
    labels = {norm(options[d - 1]) for d in (int(x) for x in re.findall(r"(?<![\w.#@-])(\d+)(?![\w.])", r)) if 1 <= d <= len(options)}
    if a in labels or a in r: return True
    parts = [p.strip() for p in a.split(",") if p.strip()]
    return len(parts) > 1 and all(p in labels for p in parts)
def question():
    """Row #q → "project \x1f the question headed qid (its options as 'N) label') \x1f acknowledged time"; refused (validated words
    only, LOW-4) when the row is not the AFK relay's question, lacks that header, or the user's words do not pick the answer."""
    q, qid, answer, words = sys.argv[2], sys.argv[3], sys.argv[4], (sys.argv[5] if len(sys.argv) > 5 else "")
    n = load(); msg = str(n.get("message") or "")
    if str(n.get("id")) != q: refused("the server copy is not row #%s" % q)
    if n.get("type") != "permission" or n.get("source") == "telegram" or not ORIGIN.match(msg) or QMARK not in msg: refused("row #%s is not a question the AFK relay sent" % q)
    body = msg.split(QMARK + "\n\n", 1); block = body[1].split("\n\nReply with your answer", 1)[0] if len(body) == 2 else ""
    secs = sections(block); hit = [i for i, s in enumerate(secs) if s[0].casefold() == qid.casefold()]
    if not hit: refused("row #%s carries no 'Question ID: %s' line" % (q, qid))
    k = hit[0]; text = one_line("\n".join(secs[k][1] + ["  %d) %s" % (i + 1, o) for i, o in enumerate(secs[k][2])]))
    if not text: refused("row #%s has no question text under %s" % (q, qid))
    if not words: words = n.get("response") if isinstance(n.get("response"), str) else ""
    if not one_line(words): refused("row #%s carries no words of the user (no response, no bound message)" % q)
    if not fits(answer, words, secs[k][2], k, len(secs)): refused("the recorded answer to %s is not what the user's words on the server pick" % qid)
    print("\x1f".join([ORIGIN.match(msg).group(1).lower(), text, when(n.get("acknowledged_at"))]))

def message():
    d = load(); print("\x1f".join([one_line(d.get("message")), when(d.get("tg_date") or d.get("timestamp"))]))

def answers_of(e, b):
    """The answers of an AskUserQuestion tool_result: toolUseResult.answers (the tool's own object), else the fixed phrase
    of its text ("<q>"="<a>" pairs)."""
    tur = e.get("toolUseResult")
    if isinstance(tur, dict) and isinstance(tur.get("answers"), dict): return {str(k): v for k, v in tur["answers"].items()}
    c = b.get("content")
    if isinstance(c, list): c = "\n".join(str(x.get("text", "")) for x in c if isinstance(x, dict))
    return {m.group(1): m.group(2) for m in re.finditer(r'"((?:[^"\\]|\\.)*)"="((?:[^"\\]|\\.)*)"', str(c or ""))}

def pairs_in(f, qid, want):
    """(present, matched): does transcript f hold an AskUserQuestion headed qid at all, and one whose question and answer are
    the record's (want)? A re-asked header matches on its latest round; an unreadable file holds nothing."""
    present = matched = False; uses = {}
    try: fh = open(f, errors="replace")
    except OSError: return False, False
    with fh:
        for l in fh:
            try: e = json.loads(l)
            except ValueError: continue
            if not isinstance(e, dict) or not isinstance(e.get("message"), dict) or not isinstance(e["message"].get("content"), list): continue
            for b in e["message"]["content"]:
                if not isinstance(b, dict): continue
                if b.get("type") == "tool_use" and b.get("name") == "AskUserQuestion" and isinstance(b.get("id"), str):
                    uses[b["id"]] = b.get("input") if isinstance(b.get("input"), dict) else {}
                elif b.get("type") == "tool_result" and b.get("tool_use_id") in uses:
                    inp = uses.pop(b["tool_use_id"]); ans = answers_of(e, b)
                    for qd in inp.get("questions") or []:
                        if not isinstance(qd, dict) or str(qd.get("header") or "").strip() != qid: continue
                        present = True; qt = str(qd.get("question") or ""); at = ans.get(qt)
                        if qt[:300] == want[0] and isinstance(at, str) and at[:300] == want[1]: matched = True
    return present, matched

def transcript():
    """MED-1: the transcripts CONFIRM the guarded record, never supply the label: every file holding the header must hold the
    record's question and answer ("confirmed <n>"); none holding it is "unconfirmed"; one holding it otherwise refuses (exit 1)."""
    qid, rec = sys.argv[2], load()
    want = (str(rec.get("question") or "")[:300], str(rec.get("answer") or "")[:300])
    if not want[0] or not want[1]: refused("the record has no question or no answer")
    confirmed = 0
    for f in sys.argv[3:]:
        present, matched = pairs_in(f, qid, want)
        if matched: confirmed += 1
        elif present: refused("a transcript holds %s with another question or answer" % qid)
    print(("confirmed %d" % confirmed) if confirmed else "unconfirmed")

def delivered():
    """Did <target> already get the answer given at <answer time> to <qid>? (the once-per-answer key, Q-1809B-ONCE)"""
    f, qid, target, at = sys.argv[2:6]
    try: fh = open(f, errors="replace")
    except OSError: sys.exit(2)
    with fh:
        for l in fh:
            try: r = json.loads(l)
            except ValueError: continue
            if isinstance(r, dict) and str(r.get("source") or "").startswith("relay-") and r.get("ref") == qid and r.get("target") == target and r.get("answer_time") == at: print("yes"); return
    print("no")

def record_write():
    f, src, target, qid, at = sys.argv[2:7]
    with open(f, "a") as out: out.write(json.dumps({"time": datetime.datetime.now().isoformat(timespec="seconds"), "source": src, "ref": qid, "target": target, "answer_time": at}) + "\n")

def queue_line(): print(json.dumps({"relay_q": sys.argv[2], "relay_from": sys.argv[3], "relayed_at": int(time.time())}))

{"selectors": selectors, "record": record, "fields": fields, "question": question, "message": message, "transcript": transcript,
 "delivered": delivered, "record_write": record_write, "queue_line": queue_line}[MODE]()
PY
