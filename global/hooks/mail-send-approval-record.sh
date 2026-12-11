#!/usr/bin/env bash
# CFG-1434 (owner 2026-12-10). PostToolUse hook (matcher AskUserQuestion): records the USER's yes to
# one outgoing mail, which mail-send-guard.sh (PreToolUse) requires before any send in his name.
#
# Incident 2026-12-10: a session took "positive answer to <contact> NOW" as an order to send and
# mailed the contact in the owner's name without showing him the text. The rule since then: no mail
# leaves on his behalf before he approved its exact text in an AskUserQuestion. The guard's deny
# message tells the session to ask; only this hook records the answer:
#   - the answer is read from tool_response (what the question returned), never from tool_input;
#   - it must be an option the question offered, and that label must start with the word "Send";
#   - a question that auto-resolved while the user was away (afkTimeoutMs) or a request for another
#     round (followUp) is no answer;
#   - the approval names the e-mail addresses in that QUESTION's text (lower-cased) — a question that
#     names none approves nothing.
# The AFOS card, the AFK Telegram relay and a console line answering a held question (afd-ask.sh)
# all return the pick as PreToolUse allow + updatedInput.answers; Claude Code then runs the tool and
# calls this hook with tool_response = {questions, answers}, so those paths need nothing extra
# (measured 2026-12-10, test-mail-send-guard.sh case 19).
# Store: ${XDG_STATE_HOME:-~/.local/state}/mail-send-guard/<session id>.jsonl, one line per yes
# {"sid", "to": [addresses], "at": epoch}, mode 600 — outside every project, so no recipient address
# can reach a commit. Files of other sessions untouched for a day are removed here; the guard drops
# entries older than 30 minutes and consumes one per send.
# Never blocks or fails the turn: always exit 0. Without python3 it records nothing (fail closed).

source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

STORE="${XDG_STATE_HOME:-$HOME/.local/state}/mail-send-guard"

STORE="$STORE" _python3 -I -c '
import json, os, re, sys, time
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit()
if not isinstance(d, dict) or d.get("tool_name") != "AskUserQuestion" \
        or d.get("hook_event_name") != "PostToolUse":
    sys.exit()
r = d.get("tool_response")
if not isinstance(r, dict) or r.get("afkTimeoutMs") or r.get("followUp"):
    sys.exit()
answers, questions = r.get("answers"), r.get("questions")
if not isinstance(answers, dict) or not isinstance(questions, list):
    sys.exit()
sid = str(d.get("session_id") or "")
if not re.fullmatch(r"[A-Za-z0-9_-][A-Za-z0-9._-]{0,127}", sid):
    sys.exit()
ADDR = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
now = int(time.time())
rows = []
for q in questions:
    if not isinstance(q, dict):
        continue
    text = q.get("question")
    if not isinstance(text, str):
        continue
    labels = [o.get("label") for o in q.get("options") or [] if isinstance(o, dict)]
    ans = answers.get(text)
    if not isinstance(ans, str) or ans not in labels or not re.match(r"Send\b", ans):
        continue
    to = sorted({a.lower() for a in ADDR.findall(text)})
    if to:
        rows.append({"sid": sid, "to": to, "at": now})
if not rows:
    sys.exit()
store = os.environ["STORE"]
os.makedirs(store, mode=0o700, exist_ok=True)
lock = os.open(os.path.join(store, ".lock"), os.O_RDWR | os.O_CREAT, 0o600)
try:
    import fcntl
    fcntl.flock(lock, fcntl.LOCK_EX)
except Exception:
    pass
for name in os.listdir(store):
    p = os.path.join(store, name)
    if name.endswith(".jsonl") and name != sid + ".jsonl":
        try:
            if now - os.path.getmtime(p) > 86400:
                os.remove(p)
        except OSError:
            pass
fd = os.open(os.path.join(store, sid + ".jsonl"), os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
with os.fdopen(fd, "a") as f:
    for row in rows:
        f.write(json.dumps(row) + "\n")
' 2>/dev/null
exit 0
