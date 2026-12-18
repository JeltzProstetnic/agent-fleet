#!/usr/bin/env bash
# stuck-session-poll.sh — CFG-1522: detect Claude Code sessions stuck at a dialog or limit stop.
#
# Called by cswap-poll.sh (the per-minute timer). Scans every live interactive Claude Code session:
#   - status "waiting" for ≥ STUCK_MIN minutes (default 10): a dialog, approval, AskUserQuestion or
#     the usage-limit menu that nobody answered.
#   - transcript ending on a usage-limit stop (isApiErrorMessage + rate_limit / 429): the session
#     froze at the /rate-limit-options menu or simply stopped.
# Sends ONE critical Telegram line per stuck stretch per session via `afd notify all … --channel
# telegram --critical` (critical: bypasses DND — a full stop of all work is not deferrable). A
# question the AFK relay already sent to Telegram (.waiting/<project> with a live relay pid) is
# skipped — the relay IS the notification path.
#
# Env (all overridable for tests):
#   STUCK_MIN       minutes before a waiting session is stuck (default 10)
#   STUCK_PROC      /proc root (default /proc)
#   STUCK_CC_DIR    Claude Code config dir (default CLAUDE_CONFIG_DIR or ~/.claude)
#   STUCK_STATE     state dir for dedupe marks (default $XDG_STATE_HOME/cswap-fleet/stuck)
#   STUCK_RS        path to remote-session.sh (default: beside this script)
#   STUCK_NOW       epoch seconds for tests (default: current time)
#   AFD_BIN         afd CLI path
#   AFD_MSG_DIR     afd message dir (for .waiting/ relay markers)
# Tests: setup/tests/test-stuck-session-poll.sh
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MIN="${STUCK_MIN:-10}"; [[ "$MIN" =~ ^[0-9]+$ ]] || MIN=10
PROC="${STUCK_PROC:-/proc}"
CC_DIR="${STUCK_CC_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}}"
STATE="${STUCK_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/cswap-fleet/stuck}"
RS="${STUCK_RS:-$SCRIPT_DIR/remote-session.sh}"
AFD="${AFD_BIN:-$HOME/.local/bin/afd}"
MSG_DIR="${AFD_MSG_DIR:-$HOME/.afd-msgs}"
mkdir -p "$STATE"

now_s() { echo "${STUCK_NOW:-$(date +%s)}"; }

# is_claude <pid> — argv0 is claude or claude.exe
is_claude() {
    local a=""
    { IFS= read -r -d '' a < "$PROC/$1/cmdline"; } 2>/dev/null || return 1
    a="${a##*/}"
    [[ "$a" == claude || "$a" == claude.exe ]]
}

# start_of <pid> — field 22 (start time) of its /proc stat
start_of() {
    local s="" f=()
    { read -r s < "$PROC/$1/stat"; } 2>/dev/null || return 1
    s="${s##*) }"; read -r -a f <<< "$s"
    echo "${f[19]-}"
}

# record_json <pid> — raw JSON of sessions/<pid>.json (or empty)
record_json() {
    local js=""
    { IFS= read -r -d '' js < "$CC_DIR/sessions/$1.json"; } 2>/dev/null
    echo "$js"
}

# record_field <json> <field> — extract a string or number field value
record_field() {
    python3 -I -c 'import json,sys
try: print(json.load(sys.stdin).get(sys.argv[1], ""))
except Exception: pass' "$2" <<< "$1" 2>/dev/null
}

# live_sessions — "<pid> <sessionId> <label> <status> <statusUpdatedAt_ms>" per live
# interactive session. Reuses care-watch.sh's discovery pattern.
live_sessions() {
    local p js kind ep ps st_arr=() s sid cwd label status updated
    for p in "$PROC"/[0-9]*; do
        p="${p##*/}"; [[ "$p" =~ ^[0-9]+$ ]] || continue
        is_claude "$p" || continue
        js=$(record_json "$p"); [[ -n "$js" ]] || continue
        # interactive only
        [[ "$js" =~ \"kind\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" ]] || continue
        [[ "${BASH_REMATCH[1]}" == interactive ]] || continue
        # skip sdk-* (headless claude -p, CFG-1131)
        [[ "$js" =~ \"entrypoint\"[[:space:]]*:[[:space:]]*\"sdk ]] && continue
        # verify procStart matches this pid's start time
        [[ "$js" =~ \"procStart\"[[:space:]]*:[[:space:]]*\"?([0-9]+) ]] || continue
        ps="${BASH_REMATCH[1]}"
        [[ "$ps" == "$(start_of "$p")" ]] || continue
        # extract fields
        [[ "$js" =~ \"sessionId\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]] || continue
        sid="${BASH_REMATCH[1]}"
        [[ "$js" =~ \"cwd\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" ]] || continue
        cwd="${BASH_REMATCH[1]}"; label="${cwd##*/}"
        status=""; [[ "$js" =~ \"status\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" ]] && status="${BASH_REMATCH[1]}"
        updated="0"; [[ "$js" =~ \"statusUpdatedAt\"[[:space:]]*:[[:space:]]*([0-9]+) ]] && updated="${BASH_REMATCH[1]}"
        echo "$p $sid $label $status $updated $(confidential "$cwd")"
    done
}

# transcript_of <sessionId> — the transcript file path, or 1
transcript_of() {
    local f
    for f in "$CC_DIR"/projects/*/"$1".jsonl; do
        [[ -f "$f" ]] && { echo "$f"; return 0; }
    done
    return 1
}

# is_limit_stopped <transcript path> — 0 when the last user/assistant line is a limit stop
is_limit_stopped() {
    python3 -I - "$1" << 'PY' 2>/dev/null
import json, sys
path = sys.argv[1]
with open(path, "rb") as f:
    f.seek(0, 2); f.seek(max(0, f.tell() - 65536)); data = f.read()
last = None
for line in data.decode("utf-8", "replace").splitlines():
    try:
        d = json.loads(line)
    except ValueError:
        continue
    if isinstance(d, dict) and d.get("type") in ("user", "assistant"):
        last = d
if last and last.get("type") == "assistant" and last.get("isApiErrorMessage") is True \
        and (last.get("error") == "rate_limit" or last.get("apiErrorStatus") == 429):
    sys.exit(0)
sys.exit(1)
PY
}

# afk_relay_live <label> — 0 when .waiting/<label> exists and the relay pid is alive
afk_relay_live() {
    local f="$MSG_DIR/.waiting/$1"
    [[ -f "$f" ]] || return 1
    local pid
    read -r pid _ < "$f" 2>/dev/null
    [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null
}

# confidential <cwd> — 1 when <cwd> lies under the confidential family's root (setup/config/fleet-session-confidential.conf,
# `confidential_root=`, as fleet-session.sh's fs_confidential reads it): such a session's dialog text never goes to Telegram
# (the corporate content boundary; session-care.md Run 7). 0 otherwise, and with no conf.
confidential() {
    local conf="${STUCK_CONFIDENTIAL_CONF:-$SCRIPT_DIR/../config/fleet-session-confidential.conf}" root
    root=$(sed -n 's/^confidential_root=//p' "$conf" 2>/dev/null | head -1)
    root="${root/#\~/$HOME}"; root="${root%/}"
    [[ -n "$root" && ( "$1" == "$root" || "$1" == "$root"/* ) ]] && echo 1 || echo 0
}

# dialog_desc <pid> — the dialog description from remote-session.sh dialog, or empty
dialog_desc() {
    local out
    out=$(bash "$RS" "$1" dialog 2>/dev/null) && echo "$out"
    return 0
}

# mark_key — a dedupe key identifying this waiting stretch of a session
# Format in state file: "stuck <pid> <statusUpdatedAt_ms>"
# For limit stops: "limit <pid> <transcript_mtime_or_now>"

# already_alerted <key> — 0 when the state file contains this key
already_alerted() {
    [[ -f "$STATE/seen" ]] && grep -qF "$1" "$STATE/seen" 2>/dev/null
}

# mark_alerted <key>
mark_alerted() {
    echo "$1" >> "$STATE/seen"
}

# prune_seen — remove marks for pids that no longer have a /proc entry
prune_seen() {
    [[ -f "$STATE/seen" ]] || return 0
    local line pid kind tmp="$STATE/seen.tmp.$$"
    while IFS= read -r line; do
        read -r kind pid _ <<< "$line"
        if [[ "$pid" =~ ^[0-9]+$ ]] && [[ -d "$PROC/$pid" ]]; then
            echo "$line"
        fi
    done < "$STATE/seen" > "$tmp"
    mv -f "$tmp" "$STATE/seen"
}

# ── main ────────────────────────────────────────────────────────────────────
main() {
    local now alerts=()
    now=$(now_s)
    prune_seen

    local pid sid label status updated
    while read -r pid sid label status updated conf; do
        [[ -n "$pid" ]] || continue
        local tr=""
        tr=$(transcript_of "$sid") 2>/dev/null || true

        # 1. Check for limit stop (regardless of status)
        if [[ -n "$tr" ]] && is_limit_stopped "$tr"; then
            local lkey="limit $pid $sid"
            if ! already_alerted "$lkey"; then
                mark_alerted "$lkey"
                alerts+=("$label: stopped at usage limit menu")
            fi
            continue
        fi

        # 2. Check for stuck waiting
        if [[ "$status" == "waiting" ]]; then
            # Skip if the AFK relay already has this question on Telegram
            if afk_relay_live "$label"; then continue; fi

            local wait_s=$(( (now * 1000 - updated) / 1000 ))
            local wait_min=$(( wait_s / 60 ))
            if (( wait_min >= MIN )); then
                local wkey="stuck $pid $updated"
                if ! already_alerted "$wkey"; then
                    mark_alerted "$wkey"
                    local desc=""
                    [[ "$conf" == 1 ]] || desc=$(dialog_desc "$pid")   # confidential family: its name only, never its text
                    if [[ -n "$desc" ]]; then
                        alerts+=("$label: waiting ${wait_min}m at: $desc")
                    else
                        alerts+=("$label: waiting ${wait_min}m at a dialog/question")
                    fi
                fi
            fi
        fi
    done < <(live_sessions)

    (( ${#alerts[@]} )) || return 0

    local msg="STUCK SESSION$(( ${#alerts[@]} > 1 )) — "
    if (( ${#alerts[@]} > 1 )); then
        msg="STUCK SESSIONS — "
    fi
    msg="${msg}$(printf '%s; ' "${alerts[@]}")"
    msg="${msg%; }"

    echo "$msg"
    [[ -x "$AFD" ]] && "$AFD" notify all "$msg" --channel telegram --critical >/dev/null 2>&1
    return 0
}

main
