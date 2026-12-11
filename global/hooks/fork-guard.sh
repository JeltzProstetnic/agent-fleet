#!/usr/bin/env bash
# PreToolUse hook on Agent|Task (CFG-1159, owner decisions Q-FORK-HOOK / Q-FORK-SWAP, 2026-11-30): refuse a
# `fork` subagent once the parent context is large.
#
# A fork copies the WHOLE parent conversation into the new agent (measured in a project session); the
# Agent tool's own description invites forks, so the rule 'Bulk work → fresh agents, not forks'
# needs a mechanism (Pattern 10). This hook exits 2 when `tool_input.subagent_type == "fork"` and
# the parent's context is ABOVE FORK_GUARD_MAX_TOKENS (default 100000). The refusal names the
# tokens the fork would copy, says to relaunch as a fresh agent with a self-contained brief, and
# appends the active cswap account + its 7-day usage from status.json — the "swap half" as
# information only, never a rule (Q-FORK-SWAP: the agent cannot switch accounts, CSWAP-CONFIRM).
#
# Measurement is the CONTEXT_BUDGET one, not a new estimator: first the statusline's per-session
# sidecar (`$CONTEXT_BUDGET_PATH`, else `${CONTEXT_BUDGET_DIR:-~/.claude}/.context-budget-<session_id>.json`,
# `used_k` × 1000 — exactly what context-budget.sh reads); without a sidecar, the transcript's LAST
# assistant `usage` record summed with the statusline's own formula (input + cache_creation +
# cache_read). Nothing measurable, any parse error, python missing → exit 0: the hook never blocks
# an Agent call because of its own failure. Every other subagent_type passes silently.
#
# Knobs: FORK_GUARD_MAX_TOKENS (tokens, default 100000); FORK_GUARD_CSWAP_STATUS (default
# ${XDG_STATE_HOME:-~/.local/state}/cswap-fleet/status.json, the path the statusline reads).

# _python3 (lib-portable.sh, CFG-1087): on native Windows a bare python3 can be the Microsoft Store
# stub; everywhere else it is python3, unchanged. Fallback for a hooks dir without the lib.
source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

INPUT=$(cat 2>/dev/null) || exit 0
# A payload that never says fork cannot carry subagent_type "fork": no python for the common case.
case "$INPUT" in *fork*) ;; *) exit 0 ;; esac

MAX="${FORK_GUARD_MAX_TOKENS:-100000}"
case "$MAX" in ''|*[!0-9]*) MAX=100000 ;; esac
STATUS="${FORK_GUARD_CSWAP_STATUS:-${XDG_STATE_HOME:-$HOME/.local/state}/cswap-fleet/status.json}"

_PY=$(cat <<'PY'
import json, os, sys
max_tokens, sidecar_path, sidecar_dir, status_path = int(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]
USAGE_KEYS = ("input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens")  # statusline formula

d = json.load(sys.stdin)
if not isinstance(d, dict) or d.get("tool_name") not in ("Agent", "Task"):
    sys.exit(0)
ti = d.get("tool_input")
if not isinstance(ti, dict) or ti.get("subagent_type") != "fork":
    sys.exit(0)

def from_sidecar():
    sid = d.get("session_id")
    path = sidecar_path or (os.path.join(sidecar_dir, ".context-budget-%s.json" % sid) if isinstance(sid, str) and sid else "")
    if not path:
        return None
    try:
        with open(path) as fh:
            return int(json.load(fh)["used_k"]) * 1000, "~", "the context-budget sidecar"
    except Exception:
        return None

def usage_tokens(line):
    if b'"usage"' not in line:
        return None
    try:
        rec = json.loads(line)
    except Exception:
        return None
    if not isinstance(rec, dict) or rec.get("type") != "assistant":
        return None
    u = (rec.get("message") or {}).get("usage") if isinstance(rec.get("message"), dict) else None
    if not isinstance(u, dict) or not u:
        return None
    return sum(int(u.get(k) or 0) for k in USAGE_KEYS)

def last_usage(lines):
    found = None
    for line in lines:
        t = usage_tokens(line)
        if t is not None:
            found = t
    return found

def from_transcript():
    path = d.get("transcript_path")
    if not isinstance(path, str) or not os.path.isfile(path):
        return None
    try:
        tail = 4 << 20   # the last 4 MiB first; a whole-file read only when that holds no usage record
        with open(path, "rb") as fh:
            fh.seek(0, 2)
            start = max(0, fh.tell() - tail)
            fh.seek(start)
            lines = fh.read().split(b"\n")
        found = last_usage(lines[1:] if start > 0 else lines)
        if found is None and start > 0:
            with open(path, "rb") as fh:
                found = last_usage(fh.read().split(b"\n"))
    except Exception:
        return None
    return (found, "", "the transcript's last usage record") if found is not None else None

def account_line():
    try:
        with open(status_path) as fh:
            accounts = json.load(fh).get("accounts") or []
        active = next(a for a in accounts if isinstance(a, dict) and a.get("active"))
        alias = active.get("alias") or "account #%s" % active.get("number")
        pct = ((active.get("usage") or {}).get("sevenDay") or {}).get("pct")
        usage = ", 7-day usage %d%%" % round(float(pct)) if pct is not None else ""
        return " Account: %s (active)%s." % (alias, usage)
    except Exception:
        return ""

measured = from_sidecar() or from_transcript()
if measured is None:
    sys.exit(0)
tokens, approx, source = measured
if tokens <= max_tokens:
    sys.exit(0)
print('fork-guard (CFG-1159): BLOCKED — subagent_type "fork" copies this whole conversation into the new agent: '
      '%s%s tokens, above FORK_GUARD_MAX_TOKENS=%d (measured from %s). Relaunch the work as a fresh agent '
      '(any subagent_type except fork, e.g. general-purpose) with a self-contained brief: the task, the files to '
      'touch, the test command and every constraint written out — a fresh agent inherits nothing from this '
      'conversation.%s' % (approx, format(tokens, ","), max_tokens, source, account_line()))
PY
)

VERDICT=$(printf '%s' "$INPUT" | _python3 -I -c "$_PY" "$MAX" "${CONTEXT_BUDGET_PATH:-}" "${CONTEXT_BUDGET_DIR:-$HOME/.claude}" "$STATUS" 2>/dev/null) || exit 0
[ -n "$VERDICT" ] || exit 0
printf '%s\n' "$VERDICT" >&2
exit 2
