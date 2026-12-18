#!/usr/bin/env bash
# CFG-1430 (owner 2026-12-10). PostToolUse hook (matcher AskUserQuestion): records the user's answer to a PARKED
# decision against its stable ID, so an answered one leaves AFOS's count and the DND_END / USER_BACK re-ask at once.
#
# Incident 2026-12-10: AFOS showed a project with six parked decisions the user had all answered hours earlier in
# AFOS — a session asks them at DND_END but rarely removes them from its handover's `## Parked decisions`, and
# nothing else closed them. This hook sits on the one path every answer takes: the built-in box, the AFOS card, a
# console line and the Telegram relay all end as the tool's own result (afd-ask.sh returns the pick as PreToolUse
# allow + updatedInput.answers; Claude Code then runs the tool and calls PostToolUse with tool_response =
# {questions, answers}; measured 2026-12-10, test-mail-send-guard.sh case 19).
#   - the answer is read from tool_response, never from tool_input; a question auto-resolved while the user was
#     away (afkTimeoutMs) or a request for another round (followUp) is no answer;
#   - a parked decision is a stable ID (session-care.md §Loop 8) that is the question's HEADER — the whole field, `Q-`
#     plus the WHOLE token (letters, digits, hyphens; case as written: Q-1430-RULE, Q-PC-COMPUTE, Q-alpha-3; Q-1430-RULE is
#     not Q-1430 and not Q-1430-RULE2), decoration around it (spaces, backticks, bold, one trailing colon or question
#     mark) tolerated, nothing else — and that is LISTED as an open item under `## Parked decisions` in the project's
#     handover files (the files lib-dnd.sh reads: docs/pending-*.md, next-session-task.md, session-context.md; a settled
#     file — Action: reference, Work status=done — lists nothing). The text is never read (the owner 2026-12-11, Q-1430-B3:
#     the header is the clean solution). The header's "max 12 chars" is only the model-facing description in claude.exe
#     2.1.280 (`header:o().describe(…)`, no .max()), and the owner wants no length rule (Q-1430-C2) — so parked-header-check.sh
#     (PreToolUse) refuses a question whose text names an open parked ID while its header is not that ID: a shortened
#     label can never lose an answer. The header is read from tool_response's question, else from the same question in
#     tool_input;
#   - the record: $LOOP_STATE_DIR/parked-answered/<ID> (default ~/.afd-loop.d), "<epoch> <project>" (the cwd's
#     basename) then the answer on one line (300 chars). Readers: lib-parked.sh (the open IDs a DND_END / USER_BACK
#     line asks for; an answered one still listed is named for removal) and AFOS aos/nightcare.py answered_ids (the
#     badge counts open ones only). Records older than 90 days are pruned here.
#   - CFG-1430 (d), the owner 2026-12-11 ("the parked decisions number … and list … must be kept updated … this should
#     be automated or enforced"): the hook SETTLES the answered entry itself, in every handover file of the project
#     that lists the ID as an item (a bullet at column 0 or a sub-heading under the section whose first token is the
#     ID): that one line becomes `~~<item>~~ answered <YYYY-MM-DD HH:MM>: <answer>` — struck through, which
#     lib-parked.sh (_parked_item) and nightcare.py (_STRUCK) read as settled, and the answer travels with the handover
#     to the next machine, which the per-machine record cannot. An atomic rewrite (temp file in the same dir, then
#     rename; mode kept; bytes and line endings elsewhere untouched; files over 2 MB are left alone); a struck item is
#     no longer open, so its ID is not parked and a second answer to it records nothing. The agent never edits the
#     section for an answer any more (parked-format-check.sh rejects an annotated or ID-less item).
#   - the session is told, as the tool's additionalContext, which IDs were recorded and where they were settled.
# Never blocks or fails the turn: always exit 0. Without python3 it records nothing.

source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

STORE="${LOOP_STATE_DIR:-$HOME/.afd-loop.d}/parked-answered"

STORE="$STORE" _python3 -I -c '
import glob, json, os, re, stat, sys, time
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit()
if not isinstance(d, dict) or d.get("tool_name") != "AskUserQuestion" or d.get("hook_event_name") != "PostToolUse":
    sys.exit()
r = d.get("tool_response")
if not isinstance(r, dict) or r.get("afkTimeoutMs") or r.get("followUp"):
    sys.exit()
answers, questions = r.get("answers"), r.get("questions")
if not isinstance(answers, dict) or not isinstance(questions, list):
    sys.exit()
cwd = d.get("cwd")
if not isinstance(cwd, str) or not cwd or not os.path.isdir(cwd):
    sys.exit()
HEADER_ID = re.compile(r"^[\s*`_]*(Q-[A-Za-z0-9-]*[A-Za-z0-9])[\s*`_]*[:?.!,;]?[\s*`_]*$")  # the header IS the ID (decoration tolerated)
ITEM_ID = re.compile(r"^[^A-Za-z0-9]*(Q-[A-Za-z0-9-]*[A-Za-z0-9])")  # the item ID: its first token (lib-parked.sh _parked_item)
STRUCK = re.compile(r"^[\s*_`]*~~")                                 # a struck-through item is settled (nightcare.py _STRUCK)
HEAD = re.compile(r"^(#{2,6})\s+Parked decisions\b", re.I)
ANY_HEAD = re.compile(r"^(#{1,6})\s")
BULLET = re.compile(r"^[-*+]\s")
SETTLED = re.compile(r"^(?:<!--\s*)?Action:\s*reference\b|<!--\s*Work:[^>]*\bstatus\s*=\s*done\b", re.I | re.M)
MAX_BYTES = 2_000_000

def load(path):
    """(text, stat) of a regular file up to MAX_BYTES, bytes kept (surrogateescape); None otherwise"""
    try:
        st = os.stat(path)
        if not stat.S_ISREG(st.st_mode) or st.st_size > MAX_BYTES:
            return None
        with open(path, "rb") as fh:
            return fh.read().decode("utf-8", "surrogateescape"), st
    except OSError:
        return None

def open_items(lines):
    """{ID: [line index, …]} of the OPEN items under every ## Parked decisions section — a bullet at column 0 or a
    sub-heading deeper than the section, not struck, whose first token is an ID (a settled file has none)"""
    if SETTLED.search("\n".join(lines[:12])):
        return {}
    out, level = {}, None
    for i, raw in enumerate(lines):
        line = raw[:-1] if raw.endswith("\r") else raw
        h = ANY_HEAD.match(line)
        if level is not None and h and len(h.group(1)) <= level:
            level = None
        if level is None:
            m = HEAD.match(line)
            if m:
                level = len(m.group(1))
            continue
        if h:
            item = line[h.end():]
        elif BULLET.match(line):
            item = line[2:]
        else:
            continue
        if STRUCK.match(item):
            continue
        m = ITEM_ID.match(item)
        if m:
            out.setdefault(m.group(1), []).append(i)
    return out

files = sorted(glob.glob(os.path.join(cwd, "docs", "pending-*.md"))) + \
    [os.path.join(cwd, "next-session-task.md"), os.path.join(cwd, "session-context.md")]
parsed, parked = {}, set()
for f in files:
    got = load(f)
    if got is None:
        continue
    text, st = got
    lines = text.split("\n")
    ids = open_items(lines)
    if ids:
        parsed[f] = (ids, lines, text, st)
        parked |= set(ids)
if not parked:
    sys.exit()
project = os.path.basename(cwd.rstrip("/"))
asked = {}   # question text -> header, from tool_input (the shape the model sent), for a response question without one
ti = d.get("tool_input")
if isinstance(ti, dict) and isinstance(ti.get("questions"), list):
    for q in ti["questions"]:
        if isinstance(q, dict) and isinstance(q.get("question"), str) and isinstance(q.get("header"), str):
            asked[q["question"]] = q["header"]
now, rows = int(time.time()), []
for q in questions:
    if not isinstance(q, dict) or not isinstance(q.get("question"), str):
        continue
    ans = answers.get(q["question"])
    if isinstance(ans, list):
        ans = ", ".join(str(a) for a in ans)
    if not isinstance(ans, str) or not ans.strip():
        continue
    header = q.get("header") if isinstance(q.get("header"), str) else asked.get(q["question"], "")
    m = HEADER_ID.match(header)
    if m and m.group(1) in parked:
        rows.append((m.group(1), " ".join(ans.split())[:300]))
if not rows:
    sys.exit()
store = os.environ["STORE"]
os.makedirs(store, mode=0o700, exist_ok=True)
for name in os.listdir(store):
    p = os.path.join(store, name)
    try:
        if now - os.path.getmtime(p) > 90 * 86400:
            os.remove(p)
    except OSError:
        pass
done, answer_of = [], {}
for i, ans in rows:
    tmp = os.path.join(store, ".%s.%d.tmp" % (i, os.getpid()))
    try:
        with open(tmp, "w", encoding="utf-8") as fh:
            fh.write("%d %s\n%s\n" % (now, project, ans))
        os.replace(tmp, os.path.join(store, i))
        if i not in answer_of:
            done.append(i)
        answer_of[i] = ans
    except OSError:
        try:
            os.remove(tmp)
        except OSError:
            pass
if not done:
    sys.exit()
# (d) settle each recorded ID where it is listed: that line struck through, the answer appended, nothing else touched
stamp, settled, failed = time.strftime("%Y-%m-%d %H:%M", time.localtime(now)), [], []
for f, (ids, lines, text, st) in parsed.items():
    hit = [i for i in done if i in ids]
    if not hit:
        continue
    for i in hit:
        for li in ids[i]:
            raw = lines[li]
            cr = raw.endswith("\r")
            line = raw[:-1] if cr else raw
            h = ANY_HEAD.match(line)
            cut = h.end() if h else 2
            lines[li] = "%s~~%s~~ answered %s: %s%s" % (line[:cut], line[cut:].rstrip(), stamp, answer_of[i], "\r" if cr else "")
    new = "\n".join(lines)
    rel = os.path.relpath(f, cwd)
    if new == text:
        continue
    tmp = os.path.join(os.path.dirname(f), ".%s.%d.tmp" % (os.path.basename(f), os.getpid()))
    try:
        with open(tmp, "wb") as fh:
            fh.write(new.encode("utf-8", "surrogateescape"))
        os.chmod(tmp, stat.S_IMODE(st.st_mode))
        os.replace(tmp, f)
        settled.append(rel)
    except OSError as e:
        try:
            os.remove(tmp)
        except OSError:
            pass
        failed.append("%s (%s)" % (rel, e.__class__.__name__))
msg = "Parked decision(s) %s answered and recorded (CFG-1430)" % ", ".join(done)
if settled:
    msg += "; settled in %s (struck through, the answer appended)" % ", ".join(settled)
if failed:
    msg += "; could NOT settle in %s — strike that entry through yourself" % ", ".join(failed)
msg += ". Do not edit ## Parked decisions for this: AFOS and the DND_END / USER_BACK check count them as answered from here on."
print(json.dumps({"hookSpecificOutput": {"hookEventName": "PostToolUse", "additionalContext": msg}}))
' 2>/dev/null
exit 0
