#!/usr/bin/env bash
# lib-care-peer.sh — the fleet-care-to-fleet-care channel's state (CFG-1634 slice 2 A), beside lib-care.sh.
#
# One shift per machine; the caretakers talk to each other over the forced-command keys (afos-remote.sh `care.peer`,
# design docs/design/care-cross-machine-cfg1634s2.md §2). A message is one file of key=value lines, written by care-peer.sh:
#   $CARE_PEER_DIR/in/<id>     received (care-peer.sh in): id at kind from text sessions ordered — plus told=<epoch> once
#                              the care watch has surfaced it
#   $CARE_PEER_DIR/out/<id>    queued for another machine (care-peer.sh out): the same plus to=<machine>; removed when
#                              delivered, renamed <id>.refused (plus error=) when the other side refused it for good
# The dir is ~/.afd-care.peer.d, NOT ~/.afd-care.d: lib-care.sh's care_clear_dir wipes the care state dir on every arming
# and on `care off`, and a going-down received between two shifts, or an outbox file not yet delivered, must outlive both —
# the channel is this machine's, not one shift's (as the design's ~/.afd-care.peer sidecar, §5, sits outside too). For the
# same reason the once-only mark of a surfaced message lives IN the message (told=), never in the watch's `seen` file,
# which every arming clears: a re-armed watch, or the next shift's, repeats nothing.
# kinds: note going-down down-ready bring-back restart-request lead-offer lead-accept, and order order-taken order-stale
# (CFG-1793, lib-care-order.sh: an order is typed by the receiving watch and confirmed back). An id is a plain token
# ([A-Za-z0-9][A-Za-z0-9._-]{0,63}: a file name, never a path); a machine id is AFOS's (aos/machines.py _ID,
# [a-z0-9][a-z0-9-]{0,15}). Knobs: CARE_PEER_DIR, CARE_PEER_LOG (~/.claude/logs/care-peer.log), CARE_PEER_KEEP (s a told
# message is kept, 604800 = 7 days), CARE_NOW (tests: the clock). Sourced by care-watch.sh (care_peer_events, under the care
# lock in the active shift) and care-peer.sh. Pure bash. Tests: setup/tests/test-care-peer.sh, test-care-watch.sh.

CARE_PEER_KINDS=" note going-down down-ready bring-back restart-request lead-offer lead-accept order order-taken order-stale "   # order*: CFG-1793 (lib-care-order.sh)
CARE_PEER_ID_RE='^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$'
CARE_PEER_MACHINE_RE='^[a-z0-9][a-z0-9-]{0,15}$'
CARE_PEER_KEEP="${CARE_PEER_KEEP:-604800}"; [[ "$CARE_PEER_KEEP" =~ ^[0-9]+$ ]] || CARE_PEER_KEEP=604800

care_peer_paths() {
    CARE_PEER_D="${CARE_PEER_DIR:-$HOME/.afd-care.peer.d}"
    CARE_PEER_IN="$CARE_PEER_D/in" CARE_PEER_OUT="$CARE_PEER_D/out"
    CARE_PEER_L="${CARE_PEER_LOG:-$HOME/.claude/logs/care-peer.log}"
}
care_peer_kind_ok() { [[ -n "${1-}" && "$CARE_PEER_KINDS" == *" $1 "* ]]; }
care_peer_id_ok() { [[ "${1-}" =~ $CARE_PEER_ID_RE ]]; }
care_peer_machine_ok() { [[ "${1-}" =~ $CARE_PEER_MACHINE_RE ]]; }

# care_peer_kv <file> — P_id P_at P_kind P_from P_to P_text P_sessions P_ordered P_told P_error from its key=value lines;
# 1 when there is no such file (the P_* are empty then)
care_peer_kv() {
    local line k
    P_id="" P_at="" P_kind="" P_from="" P_to="" P_text="" P_sessions="" P_ordered="" P_told="" P_error=""
    [[ -f "${1-}" ]] || return 1
    while IFS= read -r line || [[ -n "$line" ]]; do
        k="${line%%=*}"
        case "$k" in id|at|kind|from|to|text|sessions|ordered|told|error) printf -v "P_$k" '%s' "${line#*=}" ;; esac
    done < "$1" 2>/dev/null
    return 0
}

# care_peer_write <file> — the P_* fields as key=value lines (empty ones left out; a newline in a value becomes a space, so
# no value ever starts a second line), atomically (temp + rename); 1 when it could not be written
care_peer_write() {
    local tmp="$1.tmp.$$" k v
    {
        for k in id at kind from to text sessions ordered told error; do
            v="P_$k"; v="${!v}"; v="${v//$'\n'/ }"; v="${v//$'\r'/ }"
            [[ -z "$v" ]] || printf '%s=%s\n' "$k" "$v"
        done
    } > "$tmp" 2>/dev/null && mv -f "$tmp" "$1" 2>/dev/null && return 0
    rm -f "$tmp" 2>/dev/null
    return 1
}

# care_peer_log <text> — one line to the channel log: the user words of a going-down included, as the typing gate logs
# them (remote-session-gate-lib.sh); never a key, never a credential
care_peer_log() {
    mkdir -p "${CARE_PEER_L%/*}" 2>/dev/null || true
    printf '%(%FT%T)T %s\n' -1 "$*" >> "$CARE_PEER_L" 2>/dev/null || true
}

# care_peer_line — the watch's line for the loaded message: CARE_PEER_<kind>_<from> <id> <text> [sessions: …] (ordered: …)
care_peer_line() {
    local l="CARE_PEER_${P_kind}_${P_from} $P_id"
    [[ -z "$P_text" ]] || l="$l $P_text"
    [[ -z "$P_sessions" ]] || l="$l [sessions: $P_sessions]"
    [[ -z "$P_ordered" ]] || l="$l (ordered: $P_ordered)"
    echo "$l"
}

# care_peer_events — (the watch's emit: under the care lock, in the active shift) each received message not yet told, once:
# its line (a restart-request first goes through care_peer_restart), then told=<now> written into the file; a told message
# older than CARE_PEER_KEEP is removed. Nothing types,
# nothing starts, nothing is sent (the outbox is care-peer.sh retry's, which the watch runs once per poll, outside the lock).
care_peer_events() {
    local f now
    care_peer_paths
    printf -v now '%(%s)T' -1; now="${CARE_NOW:-$now}"
    for f in "$CARE_PEER_IN"/*; do
        [[ -f "$f" && "$f" != *.tmp.* ]] || continue
        care_peer_kv "$f" && [[ -n "$P_id" && -n "$P_kind" && -n "$P_from" ]] || continue
        if [[ -n "$P_told" ]]; then
            [[ "$P_told" =~ ^[0-9]+$ ]] && (( now - P_told > CARE_PEER_KEEP )) && rm -f "$f" 2>/dev/null
            continue
        fi
        case "$P_kind" in
            restart-request) echo "$(care_peer_line) — $(care_peer_restart)" ;;
            order) care_peer_line; declare -F care_order_take >/dev/null && care_order_take ;;   # CFG-1793: typed after the lock
            order-taken|order-stale) if declare -F care_order_in >/dev/null; then care_order_in; else care_peer_line; fi ;;
            *) care_peer_line ;;
        esac
        P_told="$now"; care_peer_write "$f" || true
    done
    declare -F care_order_sent_events >/dev/null && care_order_sent_events   # CFG-1793: no confirmation within 5 min
    return 0
}

# care_peer_restart — (P_* loaded; LIVE = the watch's "pid sid label idle pct status turn" per watched live session) slice 2 B, design
# §3: a restart-request's text "<pid> <project>" names one of THIS machine's sessions; when a live watched session matches
# both, it is queued as its own `afx care ask restart` would be (lib-care-restart.sh care_ask_add, kind restart) and the
# watch's restart path decides when, under this machine's gate. Prints what happened, for the CARE_PEER line.
care_peer_restart() {
    local want_pid want_proj l pid sid label idle pct
    if ! [[ "$P_text" =~ ^([0-9]+)[[:space:]]+([A-Za-z0-9._-]+)$ ]]; then echo "not '<pid> <project>'; nothing queued"; return 0; fi
    want_pid="${BASH_REMATCH[1]}" want_proj="${BASH_REMATCH[2]}"
    for l in ${LIVE[@]+"${LIVE[@]}"}; do
        read -r pid sid label idle pct _ <<< "$l"
        [[ "$pid" == "$want_pid" && "$label" == "$want_proj" ]] || continue
        if declare -F care_ask_add >/dev/null && care_ask_add "$pid" "$label" "$sid" "$pct" restart \
           && [[ "$ASK_KIND" == restart ]]; then
            echo "queued as restart ask $ASK_ID"
        else
            echo "could not queue the restart here (lib-care-restart.sh missing or the ask dir unwritable)"
        fi
        return 0
    done
    echo "no live watched session $want_proj with pid $want_pid here; nothing queued"
}
