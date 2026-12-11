#!/usr/bin/env bash
# CFG-1416 (owner 2026-12-10, "Once per session").
# PostToolUse hook (matcher AskUserQuestion): records the USER's yes to claude.ai artifacts.
#
# cloud-publish-guard.sh blocks every Artifact call that creates, changes or publishes content on
# claude.ai until the user said yes in this session. Until CFG-1416 its block message told the
# session to write the consent marker itself, so a session could unlock artifacts without the user
# ever seeing a question. Now the block message tells the session to ask with AskUserQuestion,
# showing the vendor lock-in warning, and only this hook writes the marker — when the user's
# answer is exactly YES_LABEL (the same string the guard prints):
#   - the answer is read from tool_response (what the question returned), never from tool_input;
#   - YES_LABEL must be an option of the question it answers, so the user was shown it;
#   - a question that auto-resolved while the user was away (afkTimeoutMs) or a request for
#     another round (followUp) is no answer.
# Marker: <project>/.claude/.artifact-consent holding the session id — the file the guard reads
# and SessionEnd (config-auto-sync.sh Phase -3) removes. A later session asks again.
# Never blocks or fails the turn: always exit 0. Without python3 it records nothing (fail closed).

source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

YES_LABEL="Yes, use a claude.ai artifact (vendor lock-in)"   # cloud-publish-guard.sh prints exactly this

SID=$(_python3 -I -c '
import json, sys
label = sys.argv[1]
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
if not sid or "\n" in sid:
    sys.exit()
for q in questions:
    if not isinstance(q, dict):
        continue
    labels = [o.get("label") for o in q.get("options") or [] if isinstance(o, dict)]
    if label in labels and answers.get(q.get("question")) == label:
        print(sid)
        break
' "$YES_LABEL" 2>/dev/null) || SID=""

[ -n "$SID" ] || exit 0
CONSENT="${CLAUDE_PROJECT_DIR:-$PWD}/.claude/.artifact-consent"
mkdir -p "${CONSENT%/*}" 2>/dev/null && printf '%s\n' "$SID" > "$CONSENT" 2>/dev/null
exit 0
