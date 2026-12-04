#!/usr/bin/env bash
# lib-shutdown-follow.sh — what the two hooks that arm the shutdown-follow watcher share (CFG-1043 / CFG-1044 /
# CFG-1201): global/hooks/shutdown-follow.sh (UserPromptSubmit: a typed `cls` / `end`) and
# global/hooks/shutdown-follow-stop.sh (Stop: a turn that ended on the completion line with no watcher armed).
# Sourced, never run; pure bash, nothing executes at source time — both hooks run on every Enter / turn end.
#   DIR, PROC, LOG, WATCHER — the state dir, the /proc root, the log and the watcher script
#                             (env: SHUTDOWN_FOLLOW_DIR / _PROC / _LOG / _SCRIPT; CONFIG_REPO names the repo)
#   sf_log <text>           — one line to $LOG: "<time> <SF_TAG> pid=<PID> <text>" (SF_TAG: hook | stop-hook)
#   sf_claude_pid           — the nearest ancestor running a Claude Code binary (SHUTDOWN_FOLLOW_PID overrides)
#   sf_record_fresh <file>  — 0 while the record can still belong to a live watcher: its epoch (line 6) lies within
#                             the longest a watcher lives, WAIT + CLEAR_WAIT + EXIT_WAIT + 60 s (the watcher's own env
#                             and defaults); an unreadable epoch or a non-numeric env counts as fresh — never arm
#                             twice on a guess
#   sf_arm <words> <transcript> <offset> <sid> — write the 6-line record (token, keyword(s), transcript, byte offset,
#                             session id, epoch) to $STATE and launch the watcher detached (setsid, fds off the hook's
#                             pipe — safe-run's capture would otherwise wait for it; the fleet's hook detach path,
#                             config-auto-sync.sh Phase 0.55); 0 armed, 1 not (logged). Needs PID and STATE set.
#   sf_driver_live          — 0 while a LIVE remote-session driver holds PID's shutdown (CFG-1277): the marker
#                             $DIR/driver.<PID> a driver (end-exit / cls-restart / relaunch) writes before its first key,
#                             judged by rs_driver_live (remote-session-follow-lib.sh, beside the watcher — or
#                             SHUTDOWN_FOLLOW_LIB); RS_DRIVER_PID / RS_DRIVER_ACTION name it. Both hooks arm nothing
#                             then: the driver types the follow-up itself. No lib, no marker, a driver gone → 1.

DIR="${SHUTDOWN_FOLLOW_DIR:-$HOME/.local/state/shutdown-follow}"
PROC="${SHUTDOWN_FOLLOW_PROC:-/proc}"
LOG="${SHUTDOWN_FOLLOW_LOG:-$HOME/.claude/logs/shutdown-follow.log}"
WATCHER="${SHUTDOWN_FOLLOW_SCRIPT:-${CONFIG_REPO:-$HOME/agent-fleet}/setup/scripts/shutdown-follow.sh}"

sf_log() { mkdir -p "${LOG%/*}" 2>/dev/null; local t; printf -v t '%(%FT%T)T' -1; echo "$t ${SF_TAG:-hook} pid=${PID:-?} $*" >> "$LOG" 2>/dev/null; }

# sf_claude_pid — the nearest ancestor running a Claude Code binary (argv0 claude / claude.exe, as
# rs_caller_pid judges it; comm claude* when no cmdline is readable). Pure bash. 1 when the walk finds
# none — or cannot read $PROC at all (no /proc: macOS, a sandbox), which ends it at the first parent.
sf_claude_pid() {
    local p=$PPID i a0 c s
    [[ -n "${SHUTDOWN_FOLLOW_PID:-}" ]] && { echo "$SHUTDOWN_FOLLOW_PID"; return 0; }
    for i in $(seq 1 32); do
        [[ "$p" =~ ^[0-9]+$ && "$p" -gt 1 ]] || return 1
        a0=""; { IFS= read -r -d '' a0 < "$PROC/$p/cmdline"; } 2>/dev/null
        if [[ -n "$a0" ]]; then
            a0="${a0##*/}"; [[ "$a0" == claude || "$a0" == claude.exe ]] && { echo "$p"; return 0; }
        else
            c=""; { read -r c < "$PROC/$p/comm"; } 2>/dev/null; [[ "$c" == claude* ]] && { echo "$p"; return 0; }
        fi
        { read -r s < "$PROC/$p/stat"; } 2>/dev/null || return 1
        s="${s##*) }"; s="${s#* }"; p="${s%% *}"
    done
    return 1
}

sf_driver_live() {
    declare -F rs_driver_live >/dev/null 2>&1 || source "${SHUTDOWN_FOLLOW_LIB:-${WATCHER%/*}/remote-session-follow-lib.sh}" 2>/dev/null || return 1
    rs_driver_live "$PID"
}

sf_record_fresh() {
    local rec=() now w="${SHUTDOWN_FOLLOW_WAIT:-1200}" c="${SHUTDOWN_FOLLOW_CLEAR_WAIT:-300}" x="${SHUTDOWN_FOLLOW_EXIT_WAIT:-90}"
    mapfile -t rec < "$1" 2>/dev/null
    [[ "${rec[5]:-}" =~ ^[0-9]+$ && "$w$c$x" =~ ^[0-9]+$ ]] || return 0
    printf -v now '%(%s)T' -1
    (( now - rec[5] <= w + c + x + 60 ))
}

sf_arm() {
    local words="$1" transcript="$2" offset="$3" sid="$4" now token
    if [[ ! -f "$WATCHER" ]]; then sf_log "NOT armed ($words): watcher script missing ($WATCHER)"; return 1; fi
    mkdir -p "$DIR" "${LOG%/*}" 2>/dev/null || return 1
    printf -v now '%(%s)T' -1
    token="$now-$$-$RANDOM"
    if printf '%s\n%s\n%s\n%s\n%s\n%s\n' "$token" "$words" "$transcript" "$offset" "$sid" "$now" > "$STATE.tmp.$$" 2>/dev/null \
       && mv -f "$STATE.tmp.$$" "$STATE" 2>/dev/null; then
        setsid bash "$WATCHER" --pid "$PID" --token "$token" --state-dir "$DIR" </dev/null >>"$LOG" 2>&1 &
        sf_log "armed ($words) token=$token offset=$offset session=$sid"
    else
        rm -f "$STATE.tmp.$$" 2>/dev/null; sf_log "NOT armed ($words): cannot write $STATE"; return 1
    fi
}
