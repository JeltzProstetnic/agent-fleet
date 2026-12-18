#!/usr/bin/env bash
# cswap-poll.sh — the cswap-auto.timer job (claude-swap; `afx cswap-timer install` sets the timer up, CFG-1174).
# NEVER switches accounts. Each run:
#   1. writes `cswap list --json` to $STATE/status.json for the statusline segment;
#   1c. (CFG-1522) calls stuck-session-poll.sh: detects sessions stuck at a dialog or usage-limit stop;
#   1b. (Q-1335-NOTICE) if the active account's 5-hour usage window is at or above CSWAP_5H_NOTICE_PCT
#       (default 90) and below 100, sends ONE Telegram line per window naming when work stops and
#       when it resumes.  The window is identified by its resetsAt; state is in $STATE/5h-notice.json.
#   2. asks `cswap auto --once --dry-run` whether it WOULD switch; a proposal goes to
#      $STATE/pending.json and is sent once through `afd notify` where that CLI exists (not again
#      while it stands) — without it the line reaches only stdout, i.e. the timer's journal;
#   3. drops pending.json when cswap stops proposing.
# --status-only (CFG-1301: a second machine on the same accounts, e.g. the Z8): step 1 only — no `auto` call, no
# proposal, no notification, and a pending.json left from an earlier proposing run is dropped.
# The user decides: `swap confirm` (or the `cswap` shell function, setup/config/aliases.sh) switches, or they keep
# going on the active account, which past its limit may draw on paid extra usage. Tests: setup/tests/test-cswap-poll.sh
set -uo pipefail

STATUS_ONLY=0
case "${1:-}" in
    "") ;;
    --status-only) STATUS_ONLY=1 ;;
    *) echo "cswap-poll: unknown argument '$1' (only --status-only)" >&2; exit 2 ;;
esac

CSWAP=(bash "$(dirname "$0")/cswap-fleet.sh")  # mirror-aware cswap (shim HOME); honours CSWAP_BIN
AFD="${AFD_BIN:-$HOME/.local/bin/afd}"
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/cswap-fleet"
mkdir -p "$STATE"

if "${CSWAP[@]}" list --json > "$STATE/status.json.tmp" 2>/dev/null; then
    mv "$STATE/status.json.tmp" "$STATE/status.json"
else
    rm -f "$STATE/status.json.tmp"
fi

# Step 1c (CFG-1522): detect sessions stuck at a dialog or limit stop — always, even --status-only.
bash "$(dirname "$0")/stuck-session-poll.sh" 2>/dev/null || true

# Step 1b (Q-1335-NOTICE): 5-hour window notice — one Telegram line per window when pct >= threshold and < 100.
if [ "$STATUS_ONLY" = 0 ] && [ -f "$STATE/status.json" ]; then
    _5h_notice=$(python3 "$(dirname "$0")/cswap-5h-notice.py" "$STATE" 2>/dev/null) || true
    if [ -n "$_5h_notice" ]; then
        echo "$_5h_notice"
        [ -x "$AFD" ] && "$AFD" notify all "$_5h_notice" --channel telegram >/dev/null 2>&1
    fi
fi

if [ "$STATUS_ONLY" = 1 ]; then
    rm -f "$STATE/pending.json"
    exit 0
fi

proposal=$("${CSWAP[@]}" auto --once --dry-run --json 2>/dev/null | python3 -I -c '
import json, sys
for line in sys.stdin:
    try:
        e = json.loads(line)
    except ValueError:
        continue
    if e.get("event") == "switch" and e.get("dryRun") and e.get("to"):
        t = e["to"]
        print(json.dumps({"number": t.get("number"), "email": t.get("email"),
                          "trigger": e.get("trigger"), "ts": e.get("ts")}))
        break
')

if [ -z "$proposal" ]; then
    rm -f "$STATE/pending.json"
    exit 0
fi

new_to=$(printf '%s' "$proposal" | python3 -I -c 'import json,sys;print(json.load(sys.stdin)["number"])')
old_to=""
[ -f "$STATE/pending.json" ] && old_to=$(python3 -I -c 'import json,sys;print(json.load(open(sys.argv[1])).get("number",""))' "$STATE/pending.json" 2>/dev/null)
printf '%s\n' "$proposal" > "$STATE/pending.json"
[ "$new_to" = "$old_to" ] && exit 0

email=$(printf '%s' "$proposal" | python3 -I -c 'import json,sys;print(json.load(sys.stdin).get("email") or "?")')
msg="cswap: the active Claude account is past its switch line — proposed: account $new_to ($email). Confirm with 'cswap confirm' (or tell any session); ignore it to keep using the active account — past its limit that may draw on paid extra usage."
echo "$msg"
[ -x "$AFD" ] && "$AFD" notify all "$msg" --channel telegram >/dev/null 2>&1
exit 0
