#!/usr/bin/env bash
# remote-session-record-lib.sh — a live session's last whole record, kept while its process lives (CFG-1593).
#
# Claude Code deletes and rewrites its own <config dir>/sessions/<pid>.json while it runs: measured 2026-12-18 on
# Claude Code 2.1.348, the record of a session that never restarted was absent at 21:19 and rewritten at 21:25:31.
# rs_live_claudes and fleet-session.sh's list read that file on every AFOS poll, and a missing or half-written file
# dropped the session from the list — AFOS then showed "<project> has no live session" in the middle of its work.
# So the last record that parsed is kept per process (RS_RECORD_CACHE/<pid>.json: the process start time on line 1,
# the record after it) and stands in while the file is gone or unreadable. It is that process's only: the start time
# (/proc/<pid>/stat field 22) must still match, so a reused pid never inherits it, and it is dropped once the pid is
# dead. Sourced by remote-session-lib.sh (needs RS_PROC and rs_alive).

RS_RECORD_CACHE="${RS_RECORD_CACHE:-${XDG_RUNTIME_DIR:-/tmp}/fleet-session-records-$UID}"

# rs_start_time <pid> — the process start time (/proc/<pid>/stat field 22); empty when not readable
rs_start_time() {
    local s st=(); s=$(cat "$RS_PROC/$1/stat" 2>/dev/null) || return 0
    s="${s##*) }"; read -r -a st <<< "$s"; echo "${st[19]-}"
}

# rs_record_keep <pid> <record text> — keep it as the process's last whole record (written only when it changed)
rs_record_keep() {
    local f="$RS_RECORD_CACHE/$1.json" want old=""
    want="$(rs_start_time "$1")"$'\n'"$2"
    { IFS= read -r -d '' old < "$f"; } 2>/dev/null
    [[ "$old" == "$want" ]] && return 0
    mkdir -p "$RS_RECORD_CACHE" 2>/dev/null && printf '%s' "$want" > "$f.$$" 2>/dev/null && mv -f "$f.$$" "$f" 2>/dev/null
    return 0
}

# rs_record_cached <pid> — the kept record of THIS process on stdout; 1 (and the stale copy removed) when there is
# none, the pid is dead, or its start time is not the one the record was kept for (another process with that pid)
rs_record_cached() {
    local f="$RS_RECORD_CACHE/$1.json" js="" st
    { IFS= read -r -d '' js < "$f"; } 2>/dev/null
    [[ -n "$js" ]] || return 1
    st="${js%%$'\n'*}"
    if ! rs_alive "$1" || [[ "$st" != "$(rs_start_time "$1")" ]]; then rm -f "$f"; return 1; fi
    printf '%s' "${js#*$'\n'}"
}

# rs_record_text <pid> <record file> — the record as it is now when the file is whole, else the kept one; 1 when neither
rs_record_text() {
    local js=""
    { IFS= read -r -d '' js < "$2"; } 2>/dev/null
    if [[ "$js" =~ ^[[:space:]]*\{.*\}[[:space:]]*$ ]]; then printf '%s' "$js"; return 0; fi
    rs_record_cached "$1"
}

# rs_record_pids — the pids whose kept record is still their process's (candidates for rs_live_claudes while the file
# is gone); the kept records of dead or reused pids are removed on the way
rs_record_pids() {
    local f p
    for f in "$RS_RECORD_CACHE"/*.json; do
        p="${f##*/}"; p="${p%.json}"
        [[ "$p" =~ ^[0-9]+$ ]] && rs_record_cached "$p" > /dev/null && echo "$p"
    done
    return 0
}
