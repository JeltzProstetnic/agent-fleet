#!/usr/bin/env bash
# PreToolUse hook (CFG-1547): no session logs itself out, removes an account or touches a Claude Code
# credential file. Only the user, typing `/logout` at the session's own console, logs a session out.
#
# The owner, 2026-12-16: "Logout prevention is top priority to me obviously." Why: `/logout` can revoke the
# stored refresh token (it can kill a cswap-stored account), Claude Code 2.1.347 revokes MCP logins with it
# ("some servers also sign you out on your other computers"), and 2.1.348 signs out the HOST when a container
# that mounts .credentials.json logs out. The typed-line routes (remote-session, tty-inject.py, AFOS) refuse a
# /logout line in their own libs; this hook closes what a session can do through its tools:
#   Bash  — a Claude Code or cswap binary heading a command that carries the word `logout` (`claude auth logout`,
#           `mclaude logout`, `claude -p /logout`, also inside ssh / bash -c / wsl.exe payloads);
#           the word `/logout` typed by any other means (tmux send-keys, a redirect into /dev/pts, the injector
#           called directly, qdbus sendText, remote-session send);
#           cswap / swap account-removal verbs (remove rm delete del forget purge wipe clear reset logout);
#           a write primitive or a redirect aimed at a `.credentials.json` (rm, mv, cp, tee, install, ln, shred,
#           truncate, unlink, dd, sed -i, find -delete / -exec, an interpreter naming the file, `>`).
#   Write / Edit / MultiEdit / NotebookEdit — a file path whose basename is `.credentials.json`.
# Allowed: reading and searching for the words (grep rg cat ls stat git log …), prose (a commit message, a heredoc
# fed to a non-shell interpreter, a quoted `-p` prompt that is not itself a slash command), the binaries' other
# verbs (claude --version, cswap list, swap global <acct>), and anything that names none of this.
# The console is untouched: a built-in slash command typed by the user fires no hook (shutdown-follow.sh header,
# measured), and this hook is registered on PreToolUse only — it never judges a prompt.
# Conservative on purpose, like wipe-guard.sh: a false block costs a retry, a miss costs the login of every
# session on the account. Missing libs → the raw command is scanned (over-block, never under-block).
# Exit 2 = block with the message. Exit 0 = allow.

source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }
type _have_python3 >/dev/null 2>&1 || _have_python3() { command -v python3 >/dev/null 2>&1; }

INPUT=$(cat)

TOOL=""
if command -v jq >/dev/null 2>&1; then
    TOOL=$(printf '%s' "$INPUT" | jq -r '.tool_name // empty' 2>/dev/null)
fi
if [ -z "$TOOL" ]; then
    TOOL=$(printf '%s' "$INPUT" | grep -oE '"tool_name"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
fi
case "$TOOL" in
    Bash|Write|Edit|MultiEdit|NotebookEdit) ;;
    *) exit 0 ;;
esac

# _field <key> — one string field of tool_input (jq, else python3, else a crude grep)
_field() {
    local v=""
    if command -v jq >/dev/null 2>&1; then
        v=$(printf '%s' "$INPUT" | jq -r --arg k "$1" '.tool_input[$k] // empty' 2>/dev/null)
    elif _have_python3; then
        v=$(printf '%s' "$INPUT" | _python3 -I -c 'import json,sys; d=json.load(sys.stdin); v=d.get("tool_input",{}).get(sys.argv[1],""); sys.stdout.write(v if isinstance(v,str) else "")' "$1" 2>/dev/null)
    fi
    [ -n "$v" ] || v=$(printf '%s' "$INPUT" | grep -oE "\"$1\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
    printf '%s' "$v"
}

WHY_LINE="Only the user, typing /logout at the session's own console, logs a session out (CFG-1547): /logout can revoke the stored refresh token (a cswap-stored account's too), revokes MCP logins on Claude Code 2.1.347+, and inside a container that mounts .credentials.json it signs out the host. Nothing ran."

# ── the file tools: a .credentials.json is never written or edited ───────────────────────────────────────────
if [ "$TOOL" != Bash ]; then
    P=$(_field file_path); [ -n "$P" ] || P=$(_field notebook_path)
    case "${P##*/}" in
        .credentials.json)
            echo "BLOCKED (CFG-1547): $TOOL on a Claude Code credential file (.credentials.json) — a copy anywhere is a token, and overwriting or emptying it is a logout. $WHY_LINE" >&2
            exit 2 ;;
    esac
    exit 0
fi

# ── Bash ──────────────────────────────────────────────────────────────────────────────────────────────────────
CMD=$(_field command)
[ -z "$CMD" ] && exit 0
LC="${CMD,,}"
case "$LC" in
    *logout*|*.credentials.json*|*cswap*|*swap*) ;;
    *) exit 0 ;;
esac

# Prose is data, not execution (CFG-731 / CFG-735): heredoc bodies fed to a non-shell interpreter and the quoted
# values of message-like flags (-m, --body, …) go before the scan. Lib or python3 missing → the raw command (over-block).
source "$(dirname "${BASH_SOURCE[0]}")/lib-prose-strip.sh" 2>/dev/null || true
if type strip_prose_from_command &>/dev/null; then
    _stripped=$(strip_prose_from_command "$CMD") && CMD="$_stripped"
fi
# A quoted `-p` / `--print` prompt is prose too — unless it is itself a slash command (`claude -p "/logout"` runs it).
if _have_python3; then
    _stripped=$(printf '%s' "$CMD" | _python3 -I -c '
import re, sys
s = sys.stdin.read()
def keep(m):
    return m.group(0) if re.match(r"^[\x27\"]\s*/", m.group(2)) else m.group(1) + "\"\""
sys.stdout.write(re.sub(r"(\s(?:-p|--print)(?:\s+|=))(\"(?:[^\"\\\\]|\\\\.)*\"|\x27[^\x27]*\x27)", keep, s))
' 2>/dev/null) && CMD="$_stripped"
fi

# Quotes and backticks removed (payloads inside ssh '…' / bash -c "…" are scanned as what they run); backslashes stay,
# so `/logout\r` still ends the word at the backslash. One simple command per line: separators ; & | ( ) and newlines.
SCAN=$(printf '%s' "$CMD" | tr -d "\"'\`" | sed -E 's/[;&|()]+/\n/g')

LOGOUT_WORD='(^|[^[:alnum:]_/.-])/logout([^[:alnum:]_-]|$)'      # the slash command as a word
LOGOUT_BARE='(^|[^[:alnum:]_/-])logout([^[:alnum:]_-]|$)'        # the verb as a word (beside a Claude Code / cswap binary)
CRED_FILE='(^|[[:space:]/])\.credentials\.json([[:space:]]|$|[^[:alnum:]])'   # lib-credential-paths.sh CRED_CREDENTIALS_RE
CC_BINS='claude|claude.exe|mclaude|af|afleet|claude-code|cswap|swap|cswap-fleet.sh|cswap-launch.sh|swap.sh'
SWAP_BINS='cswap|swap|cswap-fleet.sh|swap.sh'
REMOVAL_VERBS='remove|rm|delete|del|forget|purge|wipe|clear|reset|logout'
WRITERS='rm|unlink|shred|truncate|mv|rename|install|tee|dd|cp|rsync|ln|touch|chmod|chown|chattr|python|python2|python3|node|perl|ruby'

# _head <words…> — the Claude Code / cswap binary that HEADS this command, wrappers (ssh host, bash -c, env VAR=x,
# sudo, timeout N, wsl.exe -u root -e, npx …) and options skipped; sets HEAD_NEXT to the word after it. 1 = none.
_head() {
    local w b skip=0 prev=""
    HEAD_NEXT=""
    for w in "$@"; do
        if [ "$skip" = 1 ]; then skip=0; continue; fi
        if [ -n "$prev" ]; then HEAD_NEXT="$w"; return 0; fi
        b="${w##*/}"
        if printf '%s' "$b" | grep -qE "^($CC_BINS)$"; then prev="$b"; HEAD="$b"; continue; fi
        case "$b" in
            ssh|timeout|-u|-d|-l|-p|-t|-i|-F|-o|-J) skip=1 ;;
            bash|sh|zsh|dash|exec|sudo|env|nohup|command|time|setsid|stdbuf|wsl|wsl.exe|npx|bunx|pipx|uvx|script|doas) ;;
            -*|*=*|[0-9]*) ;;
            *) return 1 ;;
        esac
    done
    [ -n "$prev" ]
}

# _reader <words…> — 0 when this command only reads or searches: grep/rg/cat/ls/stat/…, sed/perl without -i,
# git log/show/diff/grep/blame/status/branch, curl/wget (nothing here can type into a session or write a file)
_reader() {
    local b="${1##*/}" w
    case "$b" in
        grep|egrep|fgrep|rg|ag|ack|cat|less|more|head|tail|wc|stat|ls|file|sha256sum|md5sum|diff|test|\[|curl|wget|awk|strings|readlink|realpath) return 0 ;;
        sed|perl) shift; for w in "$@"; do case "$w" in -i*|--in-place*) return 1 ;; esac; done; return 0 ;;
        git) shift; while [ $# -gt 0 ]; do case "$1" in -C|-c) shift 2 ;; -*) shift ;; *) break ;; esac; done
             case "${1:-}" in log|show|diff|grep|blame|status|branch|reflog|ls-files) return 0 ;; esac; return 1 ;;
    esac
    return 1
}

# _writes_cred <segment> <words…> — 0 when the segment names a .credentials.json and carries a write: a redirect, a
# writer word, find's -delete / -exec, or sed/perl -i
_writes_cred() {
    local seg="$1" w; shift
    printf '%s' "$seg" | LC_ALL=C grep -qE "$CRED_FILE" || return 1
    case "$seg" in *'>'*) return 0 ;; esac
    for w in "$@"; do
        case "${w##*/}" in -delete|--delete|-exec|-execdir|-i|-i.*|--in-place*) return 0 ;; esac
        printf '%s' "${w##*/}" | grep -qE "^($WRITERS)$" && return 0
    done
    return 1
}

# _refuse <what> <segment>
_refuse() {
    cat >&2 <<BLOCKED_MSG
BLOCKED (CFG-1547): $1 — in: $2

$WHY_LINE
BLOCKED_MSG
    exit 2
}

while IFS= read -r SEG; do
    SEG="${SEG#"${SEG%%[![:space:]]*}"}"   # leading blanks off
    [ -n "$SEG" ] || continue
    # shellcheck disable=SC2086
    set -- $SEG
    [ $# -gt 0 ] || continue
    _reader "$@" && continue
    if printf '%s' "$SEG" | LC_ALL=C grep -qE "$LOGOUT_WORD"; then
        _refuse "this command types or runs the slash command /logout" "$SEG"
    fi
    HEAD=""
    if _head "$@"; then
        if printf '%s' "$SEG" | LC_ALL=C grep -qE "$LOGOUT_BARE"; then
            _refuse "a logout through $HEAD" "$SEG"
        fi
        if printf '%s' "$HEAD" | grep -qE "^($SWAP_BINS)$" && printf '%s' "${HEAD_NEXT,,}" | grep -qE "^($REMOVAL_VERBS)$"; then
            _refuse "$HEAD $HEAD_NEXT removes a stored account (claude-swap) — its token is a login" "$SEG"
        fi
    fi
    if _writes_cred "$SEG" "$@"; then
        _refuse "this command deletes, empties or overwrites a Claude Code credential file (.credentials.json) — that is a logout, and a copy anywhere is a token" "$SEG"
    fi
done <<EOF
$SCAN
EOF

exit 0
