#!/usr/bin/env bash
# PreToolUse hook: refuse `pkill -f` / `pgrep -f` whose pattern can match the command
# carrying it.  CFG-597 / CFG-693.
#
# `-f` matches against the FULL command line of every process. The shell running the pkill
# has that pattern in its own argv, so the pattern matches its own shell — and pkill kills
# it. Measured 2026-09-23: `ssh … 'pkill -f cru181_body_over_wifi.py'` killed its own remote
# shell; robot telemetry was down ~1 min. The same defect was recorded 11 days earlier,
# filed as a RULE change, and parked behind a consent step nobody ever requested. The
# knowledge that prevents it lives in on-demand files that are never loaded at the moment
# someone types pkill, which is why this is a hook: a rule cannot fire where it is not
# loaded.
#
# The same mechanism has a quieter half — `until ! pgrep -f <pat>` never sees a job finish,
# because the loop's own shell keeps matching.
#
# BLOCKED: pkill/pgrep with -f (or --full) and a bare pattern.
# ALLOWED: a self-excluding character class ([c]ru181), -x, no -f at all, --help, and
#          searching for the literal string with grep and friends.
# Exit 2 = block. Exit 0 = allow.

# _python3 / _have_python3 (lib-portable.sh, CFG-1087): on native Windows a bare python3 can be the
# Microsoft Store stub; everywhere else they are python3 and `command -v python3`, unchanged.
source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }
type _have_python3 >/dev/null 2>&1 || _have_python3() { command -v python3 >/dev/null 2>&1; }

INPUT=$(cat)

case "$INPUT" in
    *'"tool_name":"Bash"'*|*'"tool_name": "Bash"'*) ;;
    *) exit 0 ;;
esac

CMD=""
if command -v jq >/dev/null 2>&1; then
    CMD=$(printf '%s' "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null)
fi
if [ -z "$CMD" ]; then
    CMD=$(printf '%s' "$INPUT" | grep -oE '"command"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 \
          | sed 's/.*"command"[^"]*"\([^"]*\)"/\1/')
fi
[ -z "$CMD" ] && exit 0

# Fast path.
case "$CMD" in
    *pkill*|*pgrep*) ;;
    *) exit 0 ;;
esac

# Reading or searching for the string is not running it. Deliberately keyed on the FIRST
# word, so `grep -rn 'pkill -f' docs/` passes while `grep x y; pkill -f z` does not.
case "$CMD" in
    grep\ *|rg\ *|ag\ *|ack\ *|cat\ *|less\ *|head\ *|tail\ *|awk\ *|sed\ *) exit 0 ;;
esac

# CFG-731: prose is data, not execution. Drop (1) heredoc bodies fed to anything that is
# not a shell (python3 - <<'PY' writing a backlog line was refused, 2026-09-29) and
# (2) the quoted values of message-like flags (-m, --body, …). A heredoc on a line that
# names a shell (bash/sh/zsh/dash/ssh/eval — also `cat <<EOF | bash`) is kept: it runs.
# No python3 → scan the raw command (fail safe: over-block rather than under-block).
if _have_python3; then
    _stripped=$(printf '%s' "$CMD" | _python3 -I -c '
import re, sys
s = sys.stdin.read()
lines, out, i = s.split("\n"), [], 0
while i < len(lines):
    l = lines[i]; out.append(l)
    m = re.search(r"<<-?\s*([\x27\"]?)(\w+)\1", l)
    if not m:
        i += 1; continue
    term = m.group(2)
    shell = re.search(r"(^|[\s;&|(])(bash|sh|zsh|dash|ssh|eval)(\s|$)", l) is not None
    j = i + 1
    while j < len(lines) and lines[j].strip() != term:
        if shell: out.append(lines[j])
        j += 1
    if j < len(lines): out.append(lines[j])
    i = j + 1
s = "\n".join(out)
s = re.sub(r"(\s(?:-m|--message|--body|--title|--description|--comment)(?:\s+|=))(\"(?:[^\"\\\\]|\\\\.)*\"|\x27[^\x27]*\x27)", r"\1\"\"", s)
sys.stdout.write(s)
' 2>/dev/null) && CMD="$_stripped"
    case "$CMD" in
        *pkill*|*pgrep*) ;;
        *) exit 0 ;;
    esac
fi

# Each pkill/pgrep invocation and its arguments, up to a shell separator. Quotes,
# backticks and backslashes are removed first (CFG-731): payloads inside ssh '…',
# bash -c "…" or `…` are still scanned, and the pattern shown back is copy-pasteable
# instead of ending in a stray \ or `.
_scan=$(printf '%s' "$CMD" | tr -d "\"'\`\\\\")
_offenders=$(printf '%s' "$_scan" \
    | grep -oE '(pkill|pgrep)([[:space:]]+-[^[:space:]]+)*[[:space:]]+[^;&|)]+' || true)
[ -z "$_offenders" ] && exit 0

_bad_pattern=""
while IFS= read -r _inv; do
    [ -z "$_inv" ] && continue
    case "$_inv" in *--help*|*' -h '*) continue ;; esac

    # -f / --full present? Includes clusters such as -9f and -af.
    _has_f=0
    printf '%s' "$_inv" | grep -qE '(^|[[:space:]])--full([[:space:]]|$)' && _has_f=1
    printf '%s' "$_inv" | grep -qE '(^|[[:space:]])-[A-Za-z0-9]*f[A-Za-z0-9]*([[:space:]]|$)' && _has_f=1
    [ "$_has_f" -eq 0 ] && continue

    # -x matches exactly rather than as a substring, so it cannot catch a longer argv.
    printf '%s' "$_inv" | grep -qE '(^|[[:space:]])(-[A-Za-z0-9]*x[A-Za-z0-9]*|--exact)([[:space:]]|$)' && continue

    # The pattern is the first non-option token after the command word.
    _pat=$(printf '%s' "$_inv" \
        | sed -E 's/^(pkill|pgrep)//' \
        | tr ' ' '\n' | grep -v '^$' | grep -v '^-' | head -1 \
        | sed "s/^['\"]//; s/['\"]$//")
    [ -z "$_pat" ] && continue

    # A bracket expression makes the pattern not match its own literal text.
    case "$_pat" in *\[?\]*) continue ;; esac

    _bad_pattern="$_pat"
    break
done <<EOF
$_offenders
EOF

[ -z "$_bad_pattern" ] && exit 0

# Rewrite THEIR pattern, not a generic example — the fix should be copy-pasteable.
_first=$(printf '%s' "$_bad_pattern" | cut -c1)
_rest=$(printf '%s' "$_bad_pattern" | cut -c2-)
_safe="[${_first}]${_rest}"

cat >&2 <<BLOCKED_MSG
BLOCKED: \`pkill -f $_bad_pattern\` matches the command line of the shell running it.

\`-f\` matches every process's FULL argv, and this shell's argv contains the pattern — so
the pattern matches its own shell and pkill kills it. On 2026-09-23 exactly this killed an
ssh session mid-task and took robot telemetry down for a minute. With pgrep the same
mechanism is quieter: \`until ! pgrep -f $_bad_pattern\` never exits, because the loop keeps
matching itself.

Use the self-excluding character class — same match, cannot match its own literal text:

  pkill -f '$_safe'
  pgrep -f '$_safe'

Other safe forms: \`-x\` (exact match, not substring), or drop \`-f\` to match the process
NAME instead of the full command line.

Better still, if you started the process: kill the PID you recorded at launch. A session
should only kill what it can prove it started (CFG-694).
BLOCKED_MSG
exit 2
