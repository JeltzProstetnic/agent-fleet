#!/usr/bin/env bash
# fleet-session-list-lib.sh — fleet-session.sh's view of the live sessions and the registry, read ONCE per call (CFG-1738).
# A call took 6-8 s with ~10 sessions: a python start per session record and per field, an awk over the registry per label.
# Here every record of the call is parsed by ONE python, the result is kept for the rest of the call (FS_ROWS), and the
# registry is read once into a table (FS_REG_ROWS). Sourced by fleet-session.sh (needs remote-session-lib.sh); not run.
# Tests: setup/tests/test-fleet-session-list-lib.sh (benchmark + behaviour), setup/tests/test-fleet-session.sh

# The record judge: per "<pid>\0<record text>\0" on stdin, "<pid>\0<verdict>\0<cwd>|<status>|<sessionId>\0" — verdict ok
# (a parsing interactive record), sdk (a headless `claude -p`: entrypoint sdk-*, CFG-1131) or bad (does not parse)
FS_RECORDS_PY='import json, sys
a = sys.stdin.buffer.read().decode("utf-8", "surrogateescape").split("\0")
for i in range(0, len(a) - 1, 2):
    try:
        d = json.loads(a[i + 1]); v = "sdk" if str(d.get("entrypoint", "")).startswith("sdk") else "ok"
        f = "|".join(str(d.get(k, "")) for k in ("cwd", "status", "sessionId"))
    except Exception: v, f = "bad", ""
    sys.stdout.buffer.write((a[i] + "\0" + v + "\0" + f + "\0").encode("utf-8", "surrogateescape"))'

# _fs_judge <pid> <text> … — FS_RECORDS_PY over the pairs: J_VERDICT[pid], J_FIELDS[pid]
_fs_judge() {
    local p v f
    (( $# )) || return 0
    while IFS= read -r -d '' p && IFS= read -r -d '' v && IFS= read -r -d '' f; do
        J_VERDICT[$p]="$v" J_FIELDS[$p]="$f"
    done < <(printf '%s\0' "$@" | python3 -I -c "$FS_RECORDS_PY" 2>/dev/null)
}

# fs_load_sessions — FS_ROWS: "<pid>|<cwd>|<status>|<sessionId>" per live interactive session (rs_live_claudes: every config
# dir), minus headless SDK processes. Claude Code deletes and rewrites the record while it runs (CFG-1593): a record that
# parses is kept (rs_record_keep), and while the file is missing or half-written the kept one stands in — the session leaves
# the list with its process, not with its file. Two python starts at most (the records, then the kept ones of those that
# did not parse), one in the common case; read once per call.
fs_load_sessions() {
    [[ -n "${FS_LOADED:-}" ]] && return 0
    local p js pids=() pairs=() again=() row
    local -A J_VERDICT=() J_FIELDS=() TEXT=()
    for p in $(rs_live_claudes); do
        js=""; { IFS= read -r -d '' js < "$(rs_cc_dir_of "$p")/sessions/$p.json"; } 2>/dev/null
        pids+=("$p"); TEXT[$p]="$js"; pairs+=("$p" "$js")
    done
    _fs_judge ${pairs[@]+"${pairs[@]}"}
    for p in ${pids[@]+"${pids[@]}"}; do
        if [[ "${J_VERDICT[$p]:-bad}" != bad ]]; then rs_record_keep "$p" "${TEXT[$p]}"
        elif js=$(rs_record_cached "$p"); then again+=("$p" "$js"); fi
    done
    _fs_judge ${again[@]+"${again[@]}"}
    FS_ROWS=""
    for p in ${pids[@]+"${pids[@]}"}; do
        [[ "${J_VERDICT[$p]:-}" == ok ]] || continue
        row="$p|${J_FIELDS[$p]}"; FS_ROWS+="${FS_ROWS:+$'\n'}$row"
    done
    FS_LOADED=1
}
# fs_sessions — FS_ROWS on stdout (loaded first when this call has not yet); call fs_load_sessions in the calling shell
# first when the rows are read through a pipe or <(…), so the load is kept
fs_sessions() { fs_load_sessions; [[ -z "$FS_ROWS" ]] || printf '%s\n' "$FS_ROWS"; }

# fs_load_registry — FS_REG_ROWS[<project dir>] = "<name>|<parent>" from the registry, ONE awk per call (first row per path wins)
fs_load_registry() {
    [[ -n "${FS_REG_LOADED:-}" ]] && return 0
    declare -gA FS_REG_ROWS=(); FS_REG_LOADED=1
    local p r
    [[ -f "$FS_REG" ]] || return 0
    while IFS=$'\t' read -r p r; do [[ -n "${FS_REG_ROWS[$p]+x}" ]] || FS_REG_ROWS[$p]="$r"; done < <(
        awk -F'|' -v h="$HOME" '/^\|/ && match($5, /`[^`]+`/) {
            p = substr($5, RSTART + 1, RLENGTH - 2); sub(/^~/, h, p); sub(/\/$/, "", p)
            n = $2; q = $4; gsub(/^ +| +$/, "", n); gsub(/^ +| +$/, "", q); print p "\t" n "|" q }' "$FS_REG")
}

# fs_registry_row <dir> — "<name>|<parent>" of the registry project whose path is <dir> (a worktree counts as its
# project: Claude Code's .claude/worktrees/<name> or a linked git worktree anywhere, CFG-1531); nothing when none
fs_registry_row() {
    sw_info "$1"; fs_load_registry
    [[ -n "${FS_REG_ROWS[$SW_ROOT]+x}" ]] && printf '%s\n' "${FS_REG_ROWS[$SW_ROOT]}"
    return 0
}
# fs_label <cwd> — how a session is named: its registry project, else its (worktree-stripped) dir basename. FS_LABEL too.
fs_label_into() {
    sw_info "$1"; fs_load_registry
    local r="${FS_REG_ROWS[$SW_ROOT]-}"
    if [[ -n "$r" ]]; then FS_LABEL="${r%%|*}"; else FS_LABEL="${SW_ROOT##*/}"; fi
}
fs_label() { fs_label_into "$1"; printf '%s\n' "$FS_LABEL"; }

# fs_transcript_of <pid> <sessionId> — rs_transcript_of with the session id already read (no python); an empty id reads it
fs_transcript_of() {
    [[ -n "$2" ]] || { rs_transcript_of "$1"; return; }
    local f
    for f in "$(rs_cc_dir_of "$1")"/projects/*/"$2".jsonl "$RS_CC_DIR"/projects/*/"$2".jsonl; do
        [[ -f "$f" ]] && { echo "$f"; return 0; }
    done
    return 1
}
