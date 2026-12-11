#!/usr/bin/env bash
# afd-relay.sh — PreToolUse hook for message relay + AFK permission approval
# Fires on every tool call. Must be FAST for the common case (no queue, not AFK).
#
# Matcher: "" (match-all). CC 2.1.76+ fires "Bash"-matched hooks on ALL tools,
# producing "PreToolUse:Bash hook error" UI noise. Using match-all + self-filtering
# eliminates the error while keeping identical behavior.
#
# Functions:
# 1. Inject queued messages into Claude's context (stdout)
# 2. AFK mode: route dangerous Bash commands for approval
# 3. Report an AFK/DND switch made elsewhere since this session's last turn (CFG-1036) — on
#    Bash calls only: an AskUserQuestion call returns before that step, and setup/config/
#    settings.json registers this hook for the Bash matcher (AskUserQuestion has afd-ask.sh), so any
#    other tool call learns of a switch at the next Bash call or at the prompt. A Bash call this hook
#    then BLOCKS gets the line on stderr too (deny), because Claude Code ignores stdout on exit 2.
# 4. An AskUserQuestion payload (an older settings.json still routing it here) is handed to afd-ask.sh,
#    which holds the question for AFOS, Telegram (AFK) and the console (CFG-1395; before that the
#    Telegram relay of CFG-323/773 lived here).
#
# Protocol: exit 0 with empty stdout = allow; exit 2 with stderr = deny

# Read stdin first (must drain pipe before any exit)
# _python3 (lib-portable.sh, CFG-1087): on native Windows a bare python3 can be the Microsoft Store
# stub; everywhere else it is python3, unchanged. Fallback for a hooks dir without the lib.
source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

INPUT=$(cat)

# AskUserQuestion: afd-ask.sh decides where the question goes (CFG-1395). It is syntax-checked first: a missing or broken
# afd-ask.sh leaves the question to the built-in box (an exit 2 would block it) — except under AFK, where nobody is at
# that box: then the question fails fast to the console, as a relay without its answer library always did (CFG-779).
if [[ "$INPUT" == *'"tool_name":"AskUserQuestion"'* || "$INPUT" == *'"tool_name": "AskUserQuestion"'* ]]; then
    ASK_HOOK="$(dirname "${BASH_SOURCE[0]}")/afd-ask.sh"
    if [[ -f "$ASK_HOOK" ]] && bash -n "$ASK_HOOK" 2>/dev/null; then
        printf '%s' "$INPUT" | bash "$ASK_HOOK"; exit "${PIPESTATUS[1]}"
    fi
    [[ -f "$HOME/.afd-afk" ]] || exit 0
    echo "AFK mode active but afd-ask.sh (the AskUserQuestion hook) is missing or broken next to afd-relay.sh; the question was NOT sent. Ask in the console." >&2
    exit 2
fi

# PreToolUse stdout only reaches the model as hookSpecificOutput.additionalContext, so both
# notes below go out as ONE JSON object. CFG-1036: an AFK/DND switch made elsewhere since this
# session's last turn (lib-afd-mode.sh; pure bash when nothing changed). A subagent's call
# (agent_id in the payload) neither reports nor consumes it: the main thread must learn it.
# CFG-776: a BUSY session (tool calls, no prompts) also reports another project's undelivered
# Telegram queue, so an idle target gets woken. Fast path: no change and no queue files →
# no python.
_SID=""; _CWD=""; _CTX=""; _HD="${BASH_SOURCE[0]%/*}"
[[ "$_HD" == "${BASH_SOURCE[0]}" ]] && _HD=.
[[ "$INPUT" =~ \"session_id\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]] && _SID="${BASH_REMATCH[1]}"
if ! [[ "$INPUT" =~ \"agent_id\"[[:space:]]*: ]] && source "$_HD/lib-afd-mode.sh" 2>/dev/null \
   && declare -F afd_mode_check >/dev/null; then
    afd_mode_check "$_SID"; _CTX="$AFD_MODE_LINES"
fi
if compgen -G "${AFD_MSG_DIR:-$HOME/.afd-msgs}/*.jsonl" >/dev/null 2>&1; then
    source "$_HD/lib-afd-msg.sh" 2>/dev/null || true
    if declare -F afd_wake_hint >/dev/null; then
        [[ "$INPUT" =~ \"cwd\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]] && _CWD="${BASH_REMATCH[1]}"
        _HINT=$(afd_wake_hint "$(afd_project_of "${_CWD:-$PWD}" 2>/dev/null || basename "${_CWD:-$PWD}")" "$_SID")
        [[ -n "$_HINT" ]] && _CTX="${_CTX:+$_CTX$'\n'}$_HINT"
    fi
fi
[[ -n "$_CTX" ]] && _python3 -I -c 'import json,sys; print(json.dumps({"hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":sys.argv[1]}}))' "$_CTX"

# Non-Bash tools: exit 0 (CC treats exit 0 without a decision as hook_success)
if [[ "$INPUT" != *'"tool_name":"Bash"'* && "$INPUT" != *'"tool_name": "Bash"'* ]]; then
    exit 0
fi

# --- From here on, we know it's a Bash tool call ---

AFK_MARKER="$HOME/.afd-afk"
AFD_CLI="${HOME}/.local/bin/afd"

# Allow: exit 0 with no stdout (CC treats empty stdout + exit 0 as hook_success)
allow() {
  exit 0
}

# Deny: exit 2 with reason on stderr (CC reads stderr for blocking error message). On exit 2
# Claude Code ignores the stdout JSON, so a mode line already marked seen goes to stderr as well.
deny() {
  local reason="${1:-Blocked by hook}"
  [[ -n "${_CTX:-}" ]] && echo "$_CTX" >&2
  echo "$reason" >&2
  exit 2
}

# --- 1. No secondary deactivation: AFK stays on until the user says "afk off"
# (CFG-770, 2026-10-18), which afk-deactivate.sh handles. ---

# --- 2. AFK permission approval (only when AFK marker exists) ---
if [[ ! -f "$AFK_MARKER" ]]; then
  allow "not AFK"
fi

# --- 3. Auto mode: CC's classifier gates Bash — no Telegram relay (CFG-768) ---
# The relay outlived CC's 60 s hook timeout, failed open, and the command ran
# anyway: prompts reached Telegram that gated nothing. AskUserQuestion is
# still routed above.
if [[ "$INPUT" =~ \"permission_mode\"[[:space:]]*:[[:space:]]*\"auto\" ]]; then
  allow "auto mode"
fi

COMMAND=$(echo "$INPUT" | _python3 -I -c "import sys,json; print(json.load(sys.stdin).get('tool_input',{}).get('command',''))" 2>/dev/null)
DESCRIPTION=$(echo "$INPUT" | _python3 -I -c "import sys,json; print(json.load(sys.stdin).get('tool_input',{}).get('description',''))" 2>/dev/null)

# Safe commands that never need approval (even in AFK)
SAFE_PATTERNS=(
  "^ls " "^cat " "^echo " "^which " "^head " "^tail " "^grep " "^find "
  "^git " "^date " "^pwd" "^wc " "^stat " "^du " "^readlink " "^basename "
  "^dirname " "^realpath " "^test " "^printf " "^afd " "^node "
  "^diff " "^sort " "^ssh " "^jq "
)

for pattern in "${SAFE_PATTERNS[@]}"; do
  if echo "$COMMAND" | grep -qE "$pattern"; then
    allow "safe command"
  fi
done

# CFG-1035: under DND no approval can be asked on Telegram (the request would only be held).
if [[ -f "$HOME/.afd-dnd" ]]; then
  deny "DND is on: this command needs the user's approval on Telegram (AFK), which cannot be asked until dnd off. Write it into your handover with a stable ID and keep working on what needs no approval. Only if you were meant to work unattended and can no longer work at all, tell the user with: afd notify all \"[<project>] ...\" --channel telegram --critical"
fi

# Dangerous command in AFK mode — requires approval
# If afd CLI is available, send notification for approval
if [[ ! -x "$AFD_CLI" ]]; then
  deny "AFK mode active but afd CLI not found — blocking dangerous command"
fi

echo "AFK mode: requesting approval for command..." >&2

# Generate random 4-letter approval code
CODE=$(_python3 -I -c "import random,string; print(''.join(random.choices(string.ascii_lowercase, k=4)))")

# Send permission request
NL=$'\n'
MSG="Permission needed (AFK):${NL}${NL}${DESCRIPTION:+$DESCRIPTION$NL}"
MSG="${MSG}${NL}\`${COMMAND}\`${NL}${NL}Approve: reply \`${CODE}\` | Deny: reply \`d\`"
RESULT=$("$AFD_CLI" notify all "$MSG" \
  --type permission --priority high --channel telegram --ref "$CODE" 2>&1)

# Extract notification ID
NOTIF_ID=$(echo "$RESULT" | grep -oE '#[0-9]+' | sed 's/^#//')

if [[ -z "$NOTIF_ID" ]]; then
  echo "Failed to send permission request. Blocking command." >&2
  deny "Failed to send notification"
fi

echo "Waiting for approval (#$NOTIF_ID)..." >&2

# Poll for response (default 1 hour)
# Hard-bounded below the settings.json hook timeout (3720): a killed hook fails OPEN.
RESPONSE=$(timeout -k 5 "${AFD_AFK_TIMEOUT:-3600}" "$AFD_CLI" poll "$NOTIF_ID" --timeout $(( ${AFD_AFK_TIMEOUT:-3600} > 60 ? ${AFD_AFK_TIMEOUT:-3600} - 30 : ${AFD_AFK_TIMEOUT:-3600} )) 2>&1)
EXIT_CODE=$?

if [[ $EXIT_CODE -eq 0 && "$RESPONSE" == "approved" ]]; then
  echo "Approved" >&2
  allow "approved"
elif [[ "$RESPONSE" == "denied" ]]; then
  echo "Denied" >&2
  deny "denied"
else
  echo "No response (timeout). Blocking command." >&2
  deny "timeout"
fi
