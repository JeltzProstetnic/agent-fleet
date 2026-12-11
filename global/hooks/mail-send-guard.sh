#!/usr/bin/env bash
# CFG-1434 (owner 2026-12-10, P1). PreToolUse hook: no mail leaves in the user's name before he
# approved its exact text in this session.
#
# Incident 2026-12-10: a session read "positive answer to <contact> NOW" as an order to send and mailed
# the contact in the owner's name; he never had a chance to see the draft. The rule
# (communication-policy.md § Email Drafting): an order to answer, even "NOW", is an order to draft. A
# prose rule loses to an urgent order at the point of action, so this hook holds the line.
#
# Guarded (the matcher in settings.json): mcp__google-workspace__send_gmail_message,
#   mcp__claude_ai_Gmail__send_message, mcp__claude_ai_Gmail__reply, mcp__claude_ai_Gmail__forward.
#   Drafts (draft_gmail_message, create_draft, update_draft) and every other tool pass untouched.
# Allowed: a send whose every recipient (to, cc, bcc; case-insensitive, "Name <addr>" read) is named by
#   ONE approval of this session at most 30 minutes old. mail-send-approval-record.sh (PostToolUse on
#   AskUserQuestion) writes an approval when the user picks an offered option whose label starts with
#   "Send" in a question whose text names the addresses. One approval allows one send: it is consumed
#   here, under a lock, so parallel sends cannot share it.
# Denied: everything else, and every send whose recipients the call does not show — a reply or forward
#   without `to`, a draft sent by its id, reply_all without an explicit cc (it derives Cc from the
#   thread). If python3 cannot evaluate a send, it is denied (fails closed).
# Exit 2 + one paragraph on stderr = deny. Exit 0 = allow. The message tells the session how to ask;
# it never says where approvals are kept.

source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

INPUT=$(</dev/stdin)   # a bash read, no cat: the guard must still see a send when PATH is broken
case "$INPUT" in
  *mcp__google-workspace__send_gmail_message*|*mcp__claude_ai_Gmail__send_message*|*mcp__claude_ai_Gmail__reply*|*mcp__claude_ai_Gmail__forward*) ;;
  *) exit 0 ;;
esac
STORE="${XDG_STATE_HOME:-$HOME/.local/state}/mail-send-guard"

# Prints "allow", "free", "hidden <addrs>" or "deny <addrs>".
VERDICT=$(printf '%s' "$INPUT" | STORE="$STORE" _python3 -I -c '
import json, os, re, sys, time
SENDS = ("mcp__google-workspace__send_gmail_message", "mcp__claude_ai_Gmail__send_message",
         "mcp__claude_ai_Gmail__reply", "mcp__claude_ai_Gmail__forward")
TTL = 1800
d = json.load(sys.stdin)
if not isinstance(d, dict) or d.get("tool_name") not in SENDS:
    print("free"); sys.exit()
inp = d.get("tool_input")
inp = inp if isinstance(inp, dict) else {}
ADDR = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
def addrs(v):
    if isinstance(v, list):
        v = ",".join(map(str, v))
    return [a.lower() for a in ADDR.findall(str(v or ""))]
to = addrs(inp.get("to"))
rcpt = sorted(set(to + addrs(inp.get("cc")) + addrs(inp.get("bcc"))))
hidden = not to or inp.get("draftId") or inp.get("draft_id") \
    or (inp.get("reply_all") and not addrs(inp.get("cc")))
if hidden:
    print("hidden " + ", ".join(rcpt)); sys.exit()
sid = str(d.get("session_id") or "")
if not re.fullmatch(r"[A-Za-z0-9_-][A-Za-z0-9._-]{0,127}", sid):
    print("deny " + ", ".join(rcpt)); sys.exit()
store = os.environ["STORE"]
path = os.path.join(store, sid + ".jsonl")
if not os.path.isfile(path):
    print("deny " + ", ".join(rcpt)); sys.exit()
lock = os.open(os.path.join(store, ".lock"), os.O_RDWR | os.O_CREAT, 0o600)
try:
    import fcntl
    fcntl.flock(lock, fcntl.LOCK_EX)
except ImportError:
    pass
now = time.time()
keep, used = [], False
for line in open(path).read().splitlines():
    try:
        row = json.loads(line)
        at, names = float(row["at"]), set(row["to"])
    except Exception:
        continue
    if row.get("sid") != sid or not 0 <= now - at <= TTL:
        continue
    if not used and set(rcpt) <= names:
        used = True
        continue
    keep.append(line)
tmp = path + ".tmp"
fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w") as f:
    f.write("".join(l + "\n" for l in keep))
os.replace(tmp, path)
print(("allow " if used else "deny ") + ", ".join(rcpt))
' 2>/dev/null)

case "$VERDICT" in
  free|allow\ *) exit 0 ;;
esac

ASK="Show the user the exact mail in an AskUserQuestion: put every recipient address (to, cc, bcc), the subject and the full body into the question text, exactly as they will go out, and offer one option whose label starts with \"Send\" (e.g. \"Send it as shown\") beside options to change or drop it; after he picks the Send option, call this tool again unchanged. One yes allows one send to the addresses it names, within 30 minutes. An order to answer, even \"NOW\", is an order to draft: a draft (draft_gmail_message, create_draft) needs no yes. A hook records his answer; do not record it any other way."
case "$VERDICT" in
  hidden\ *)
    echo "BLOCKED: mail-send-guard (CFG-1434) — this call sends mail in the user's name, but the guard cannot see every recipient (a reply or forward without \`to\`, a draft sent by its id, or reply_all without an explicit \`cc\`), so no yes can be matched to it. Name every recipient in to/cc/bcc, or leave a draft for the user to send himself. $ASK" >&2 ;;
  deny\ *)
    echo "BLOCKED: mail-send-guard (CFG-1434) — no yes from the user in this session covers this mail to ${VERDICT#deny }. $ASK" >&2 ;;
  *)
    echo "BLOCKED: mail-send-guard could not evaluate this send (python3 missing or failed). Fix python3; the guard fails closed." >&2 ;;
esac
exit 2
