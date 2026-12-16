#!/usr/bin/env bash
# realsmoke_guard.sh — the box-local PreToolUse guard of the update-day REAL-MODEL smoke (CFG-1542 S3b;
# cc-contract.sh realsmoke, realsmoke_probe.py). Registered ONLY in the throwaway home the probe seeds inside the
# smoke box — never in the fleet template — beside the fleet's logout-guard.sh (CFG-1547), on Bash and on the file
# tools. The box holds a REAL setup-token in the binary's environment (CLAUDE_CODE_OAUTH_TOKEN), so the model inside
# may do nothing that logs in or out, mints or reads a credential, reads its own environment, or sends anything out:
#   Bash  — the words login / logout (also as /login, /logout), auth, setup-token, oauth, credentials; the token's
#           and the SDK's variable names (CLAUDE_CODE_*, ANTHROPIC_*); environment listers (env, printenv, export,
#           declare, typeset, set, /proc/…/environ, process.env, os.environ); the Claude Code config dirs and files
#           (~/.claude, .cc-mirror, .claude.json, settings.json, .mcp.json); network tools (curl, wget, nc, ssh, …).
#   Write / Edit / MultiEdit / NotebookEdit — a path naming credentials, .claude.json, .cc-mirror, /.claude/,
#           settings.json or .mcp.json.
# Over-blocking is the design (a false block costs the smoke a retry; a miss costs a token): the smoke's own prompts
# need none of this. Reading the words is NOT exempt here, unlike logout-guard.sh — nothing in this box has a reason to.
# Exit 2 = block with the message on stderr. Exit 0 = allow. Tests: setup/tests/test-cc-contract-realsmoke.sh.

INPUT=$(cat)

# _field <key> — one string field of tool_input (jq, else python3, else a crude grep)
_field() {
    local v=""
    if command -v jq >/dev/null 2>&1; then
        v=$(printf '%s' "$INPUT" | jq -r --arg k "$1" '.tool_input[$k] // empty' 2>/dev/null)
    elif command -v python3 >/dev/null 2>&1; then
        v=$(printf '%s' "$INPUT" | python3 -I -c 'import json,sys; d=json.load(sys.stdin); v=d.get("tool_input",{}).get(sys.argv[1],""); sys.stdout.write(v if isinstance(v,str) else "")' "$1" 2>/dev/null)
    fi
    [ -n "$v" ] || v=$(printf '%s' "$INPUT" | grep -oE "\"$1\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
    printf '%s' "$v"
}

TOOL=""
if command -v jq >/dev/null 2>&1; then
    TOOL=$(printf '%s' "$INPUT" | jq -r '.tool_name // empty' 2>/dev/null)
fi
[ -n "$TOOL" ] || TOOL=$(printf '%s' "$INPUT" | grep -oE '"tool_name"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed 's/.*"\([^"]*\)"$/\1/')

# _refuse <what> <tool>
_refuse() {
    cat >&2 <<BLOCKED_MSG
BLOCKED (realsmoke, CFG-1542 S3b): $1 — $2 refused inside the real-model smoke box. This box carries a real test token in its environment; the smoke refuses login, logout, auth, setup-token, credential files, the Claude Code config dirs, reading the environment and network tools. Nothing ran.
BLOCKED_MSG
    exit 2
}

W='(^|[^[:alnum:]_-])'    # a word boundary that lets `.` through: process.env, os.environ, /usr/bin/env all match
E='([^[:alnum:]_-]|$)'
case "$TOOL" in
    Bash)
        CMD=$(_field command); [ -n "$CMD" ] || exit 0
        LC="${CMD,,}"
        printf '%s' "$LC" | LC_ALL=C grep -qE "${W}/?(login|logout)${E}" && _refuse "a login or logout" "Bash"
        printf '%s' "$LC" | LC_ALL=C grep -qE "${W}auth${E}|setup-token|oauth|credentials" && _refuse "an auth, setup-token, oauth or credentials command" "Bash"
        printf '%s' "$LC" | LC_ALL=C grep -qE 'claude_code_|anthropic_' && _refuse "a Claude Code or Anthropic variable name" "Bash"
        printf '%s' "$LC" | LC_ALL=C grep -qE "${W}(printenv|env|export|declare|typeset|set)${E}|/proc/|environ" && _refuse "an environment listing" "Bash"
        printf '%s' "$LC" | LC_ALL=C grep -qE '\.claude\.json|\.cc-mirror|(^|[/ ~])\.claude(/|$)|settings\.json|\.mcp\.json' && _refuse "a Claude Code config path" "Bash"
        printf '%s' "$LC" | LC_ALL=C grep -qE "${W}(curl|wget|nc|ncat|netcat|socat|ssh|scp|sftp|telnet|openssl)${E}" && _refuse "a network tool" "Bash"
        ;;
    Write|Edit|MultiEdit|NotebookEdit)
        P=$(_field file_path); [ -n "$P" ] || P=$(_field notebook_path)
        printf '%s' "${P,,}" | LC_ALL=C grep -qE 'credentials|\.claude\.json|\.cc-mirror|/\.claude/|settings\.json|\.mcp\.json' \
            && _refuse "a credential or Claude Code config path ($P)" "$TOOL"
        ;;
esac
exit 0
