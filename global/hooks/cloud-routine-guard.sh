#!/usr/bin/env bash
# Approved by the owner 2026-10-26 as P0 (CFG-841 / CFG-842).
# PreToolUse hook (matcher RemoteTrigger|Skill): block creating or changing cloud routines.
#
# Owner's decision 2026-10-26: cloud routines cost tokens, send data to the LLM provider and
# create provider lock-in. Dated work goes on the fleet calendar; a routine is used only where
# no fleet mechanism can do the job, and then the owner chooses routine or workaround.
#
# A prose rule cannot win this. The vendor `schedule` skill description invites "remind me to
# check X tomorrow" at the point of action, every session, and cannot be edited.
#
# CC 2.1.280 RemoteTrigger actions: list, get, create, update, run, create_webhook_trigger,
# list_runs, get_run_log. There is no delete — retirement is update {"enabled": false}.
# Allowed: list / get / list_runs / get_run_log, and an update whose body is exactly
#          {"enabled": false} — inspection and retirement of existing routines.
# Allowed: anything, when the owner chose a routine in THIS session (consent below).
# Blocked: everything else, and the schedule skill (name trimmed, leading "/", plugin prefix,
#          alias "routines" — CC resolves all of these to it).
# If python3 cannot evaluate the call, it is blocked with a message saying so.
# Exit 2 = block with message. Exit 0 = allow.

# _python3 (lib-portable.sh, CFG-1087): on native Windows a bare python3 can be the Microsoft Store
# stub; everywhere else it is python3, unchanged. Fallback for a hooks dir without the lib.
source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

INPUT=$(cat)
CONSENT="${CLAUDE_PROJECT_DIR:-$PWD}/.claude/.cloud-routine-consent"

VERDICT=$(printf '%s' "$INPUT" | CONSENT="$CONSENT" LOOP_KW_DIR="${LOOP_STATE_DIR:-$HOME/.afd-loop.d}" _python3 -I -c '
import json, os, re, sys
d = json.load(sys.stdin)
tool, inp = d.get("tool_name"), d.get("tool_input") or {}
if tool == "Skill":
    s = str(inp.get("skill", "")).strip().lstrip("/").split(":")[-1]
    risky = s in ("schedule", "routines")
    # CFG-1257: in a turn whose prompt was the fleet keyword `loop` (marker left by the prompt hook, lib-loop.sh),
    # the built-in /loop skill is not what was asked: the session already loops. A typed /loop never passes here.
    sid = re.sub(r"[^A-Za-z0-9_-]", "_", str(d.get("session_id") or ""))
    if s == "loop" and sid and os.path.exists(os.path.join(os.environ["LOOP_KW_DIR"], "kw." + sid)):
        print("block-loop"); sys.exit()
elif tool == "RemoteTrigger":
    a = inp.get("action")
    risky = not (a in ("list", "get", "list_runs", "get_run_log")
                 or (a == "update" and inp.get("body") == {"enabled": False}))
else:
    risky = False
if not risky:
    print("allow"); sys.exit()
# Consent counts only for the session that wrote it: a marker left behind by a crash,
# a changed cwd, or a git sync from another machine carries a different id.
sid = str(d.get("session_id") or "")
try:
    mark = open(os.environ["CONSENT"]).read().strip()
except OSError:
    mark = ""
print("allow" if sid and mark == sid else "block")
' 2>/dev/null)

[ "$VERDICT" = "allow" ] && exit 0

if [ "$VERDICT" = "block-loop" ]; then
  echo "BLOCKED: cloud-routine-guard — \`loop\` was the fleet quick command (CFG-1257): this session now loops by itself (restarts at care's threshold, from its handover) — the prompt hook already armed it and printed LOOP_ARMED. Follow that line and knowledge/session-care.md §Loop; Claude Code's built-in /loop skill (a recurring prompt) is not what was asked and only a typed /loop starts it." >&2
  exit 2
fi

if [ "$VERDICT" != "block" ]; then
  echo "BLOCKED: cloud-routine-guard could not evaluate this call (python3 missing or failed). Fix python3; the guard fails closed." >&2
  exit 2
fi

{
  echo "BLOCKED: cloud-routine-guard — no cloud routines where a fleet mechanism can do the job (CFG-841)."
  echo
  echo "Cloud routines cost tokens, send data to the provider and tie the fleet to one provider."
  echo "Instead: put the date on the fleet calendar (knowledge/fleet-calendar.md, title '@<project> …',"
  echo "give a deadline a time) and write a dated docs/pending-*.md in the owning project."
  echo
  echo "If no fleet mechanism can do this, ask the user: cloud routine or workaround."
  echo "Only if they choose the routine, enable it for this session with:"
  echo "  echo \"\$CLAUDE_CODE_SESSION_ID\" > \"$CONSENT\""
  echo
  echo "Retiring routines stays allowed: list, get, list_runs, get_run_log, and update with body {\"enabled\": false}."
} >&2
exit 2
