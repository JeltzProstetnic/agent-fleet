#!/usr/bin/env bash
# PreToolUse hook on Agent|Task (CFG-1435, owner decision Q-LRN-1210, 2026-12-10, lrn finding F1): refuse a
# subagent launch ONCE when the active Claude account is at or above 90 % of its 7-day limit.
#
# A session started several builders shortly before the account ran out of weekly tokens, after a warning.
# This hook reads the cswap status file (`cswap list --json`, written every minute by cswap-poll.sh), picks
# the account with `active: true` (else the one `activeAccountNumber` names) and, at sevenDay.pct >= 90,
# exits 2 with a line naming the account alias, the percentage and the reset clock: start only what the
# user explicitly ordered; ask the user first. The identical call — same session_id, same tool_input —
# within 10 minutes passes, once: the warning is a marker file named by the sha256 of that pair, consumed
# by the passing retry. Markers older than the window are pruned on every gated call. The wording names
# no person: the hook ships to the public template (owner, 2026-12-11).
#
# Fail open, silently: status file missing, unreadable or malformed, no active account, no numeric 7-day
# pct, a state dir it cannot write (a refusal it cannot record could never be retried), malformed stdin,
# python missing or failing. Below 90 % nothing is read or written beyond the status file.
#
# Knobs: CSWAP_STATUS_FILE (default ${XDG_STATE_HOME:-~/.local/state}/cswap-fleet/status.json, the file
# the statusline and fork-guard.sh read); AGENT_BUDGET_GATE_STATE_DIR (default
# ${XDG_STATE_HOME:-~/.local/state}/agent-budget-gate).

# _python3 (lib-portable.sh, CFG-1087): on native Windows a bare python3 can be the Microsoft Store
# stub; everywhere else it is python3, unchanged. Fallback for a hooks dir without the lib.
source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

STATE_BASE="${XDG_STATE_HOME:-$HOME/.local/state}"
STATUS="${CSWAP_STATUS_FILE:-$STATE_BASE/cswap-fleet/status.json}"
STATE_DIR="${AGENT_BUDGET_GATE_STATE_DIR:-$STATE_BASE/agent-budget-gate}"

INPUT=$(cat 2>/dev/null) || exit 0
# No status file, nothing to judge: no python for the common case of a machine without cswap.
[ -r "$STATUS" ] || exit 0

_PY=$(cat <<'PY'
import hashlib, json, math, os, re, sys, time
status_path, state_dir = sys.argv[1], sys.argv[2]
LIMIT, WINDOW = 90.0, 600          # percent of the 7-day limit; seconds an identical retry stays valid
MARKER = re.compile(r"^[0-9a-f]{64}$")

d = json.load(sys.stdin)
if not isinstance(d, dict) or d.get("tool_name") not in ("Agent", "Task"):
    sys.exit(0)
ti = d.get("tool_input")
if not isinstance(ti, dict):
    sys.exit(0)

with open(status_path) as fh:
    st = json.load(fh)
accounts = [a for a in (st.get("accounts") or []) if isinstance(a, dict)]
active = next((a for a in accounts if a.get("active") is True), None)
if active is None:
    num = st.get("activeAccountNumber")
    active = next((a for a in accounts if num is not None and a.get("number") == num), None)
if active is None:
    sys.exit(0)
seven = (active.get("usage") or {}).get("sevenDay") or {}
pct = seven.get("pct")
if isinstance(pct, bool) or not isinstance(pct, (int, float)) or math.isnan(pct) or pct < LIMIT:
    sys.exit(0)

os.makedirs(state_dir, mode=0o700, exist_ok=True)
now = time.time()
for name in os.listdir(state_dir):
    path = os.path.join(state_dir, name)
    try:
        if MARKER.match(name) and now - os.path.getmtime(path) >= WINDOW:
            os.remove(path)
    except OSError:
        pass

key = json.dumps({"session_id": d.get("session_id"), "tool_input": ti}, sort_keys=True, ensure_ascii=True)
marker = os.path.join(state_dir, hashlib.sha256(key.encode()).hexdigest())
if os.path.exists(marker):
    os.remove(marker)              # the retry: one warning buys one launch
    sys.exit(0)
with open(marker, "w") as fh:     # record first: a refusal that is not on record could never be retried
    fh.write("%d\n" % now)

alias = active.get("alias") or "account #%s" % active.get("number")
shown = ("%.1f" % pct).rstrip("0").rstrip(".")
reset = seven.get("clock") or seven.get("resetsAt")
print("agent-budget-gate (CFG-1435): BLOCKED once — the active account %s is at %s%% of its 7-day limit%s: "
      "start only what the user explicitly ordered; ask the user first. If the user ordered this launch, "
      "repeat the identical call within 10 minutes and it goes through."
      % (alias, shown, " (resets %s)" % reset if reset else ""))
PY
)

VERDICT=$(printf '%s' "$INPUT" | _python3 -I -c "$_PY" "$STATUS" "$STATE_DIR" 2>/dev/null) || exit 0
[ -n "$VERDICT" ] || exit 0
printf '%s\n' "$VERDICT" >&2
exit 2
