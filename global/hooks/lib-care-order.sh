#!/usr/bin/env bash
# lib-care-order.sh — a caretaker's peer ORDER, confirmed (CFG-1793; owner-approved 2026-12-26, lrn F1), beside
# lib-care-peer.sh. Cause: 2026-12-26 an order the user waited on (a deploy and a restart in a project on another machine)
# went to that machine's caretaker as a peer note; nothing confirmed the project got it, and both caretakers sat idle.
#   sender (A)   `afx care peer <machine> order <project> "<text>"` → care-peer.sh out: the message (kind order, sessions =
#                the project) plus a sent record $CARE_PEER_D/sent/<id> (care_order_sent_add). A's watch, under the care lock
#                (care_peer_events → care_order_in / care_order_sent_events):
#                  CARE_PEER_ORDER_TAKEN_<to> <id> <project> (typed into pid <pid>)   B confirmed (order-taken)
#                  CARE_PEER_ORDER_STALE_<to> <id> <project> <why>                    B reported it stale (order-stale), or
#                                                                                     no confirmation from B within 5 min
#   receiver (B) the order is surfaced as every peer message and queued ($CARE_PEER_D/orders/<id>, care_order_take, under the
#                lock); outside the lock (care_order_deliver, after the restarts) it is typed into the project's live watched
#                session — `remote-session.sh <pid> send "<text>" --caretaker <owner>`, the care shift's typing gate decides —
#                and B says CARE_PEER_ORDER_TAKEN_<from> … and sends order-taken back. No live session or a refused send: kept
#                queued, retried every poll, stale at 5 min. Typed: working once the session is busy, or idle again since
#                after the typing (a turn between two polls); still idle since before the typing at 5 min, or gone: stale.
#                Stale: CARE_PEER_ORDER_STALE_<from> … here and order-stale back. Each line once; records kept CARE_PEER_KEEP.
# A record is key=value lines (care_order_rd / care_order_wr): id at from to project text state pid typed why. Knobs:
# CARE_ORDER_STALE (s, 300), CARE_RS_CMD / CARE_SCRIPTS (as lib-care-restart.sh), CARE_NOW (tests). Pure bash.
# Tests: setup/tests/test-care-order.sh.

CARE_ORDER_STALE="${CARE_ORDER_STALE:-300}"; [[ "$CARE_ORDER_STALE" =~ ^[0-9]+$ ]] || CARE_ORDER_STALE=300

_co_now() { local n; printf -v n '%(%s)T' -1; echo "${CARE_NOW:-$n}"; }
_co_scripts() { echo "${CARE_SCRIPTS:-${CONFIG_REPO:-$HOME/cfg-agent-fleet}/setup/scripts}"; }

# care_order_rd <file> — O_id O_at O_from O_to O_project O_text O_state O_pid O_typed O_why; 1 when there is no such file
care_order_rd() {
    local line k
    O_id="" O_at="" O_from="" O_to="" O_project="" O_text="" O_state="" O_pid="" O_typed="" O_why=""
    [[ -f "${1-}" ]] || return 1
    while IFS= read -r line || [[ -n "$line" ]]; do
        k="${line%%=*}"
        case "$k" in id|at|from|to|project|text|state|pid|typed|why) printf -v "O_$k" '%s' "${line#*=}" ;; esac
    done < "$1" 2>/dev/null
    return 0
}

# care_order_wr <file> — the O_* fields atomically (temp + rename; a newline in a value becomes a space)
care_order_wr() {
    local tmp="$1.tmp.$$" k v
    mkdir -p "${1%/*}" 2>/dev/null || return 1
    {
        for k in id at from to project text state pid typed why; do
            v="O_$k"; v="${!v}"; v="${v//$'\n'/ }"; v="${v//$'\r'/ }"
            [[ -z "$v" ]] || printf '%s=%s\n' "$k" "$v"
        done
    } > "$tmp" 2>/dev/null && mv -f "$tmp" "$1" 2>/dev/null && return 0
    rm -f "$tmp" 2>/dev/null
    return 1
}

# care_order_sent_add <id> <to> <project> <text> — the sender's record (care-peer.sh out, kind order)
care_order_sent_add() {
    care_peer_paths
    O_id="$1" O_at="$(_co_now)" O_from="" O_to="$2" O_project="$3" O_text="$4" O_state=sent O_pid="" O_typed="" O_why=""
    care_order_wr "$CARE_PEER_D/sent/$1"
}

# care_order_take — (P_* loaded: an incoming kind order) queue it once for care_order_deliver
care_order_take() {
    local f="$CARE_PEER_D/orders/$P_id"
    [[ -f "$f" ]] && return 0
    O_id="$P_id" O_at="$(_co_now)" O_from="$P_from" O_to="" O_project="${P_sessions%% *}" O_text="$P_text" O_state=queued
    O_pid="" O_typed="" O_why=""
    care_order_wr "$f" || true
}

# care_order_in — (P_* loaded: an incoming order-taken / order-stale, text "<order id> <project> <rest>") its line, and the
# sent record marked taken / stale
care_order_in() {
    local oid proj rest f
    read -r oid proj rest <<< "$P_text"
    f="$CARE_PEER_D/sent/$oid"
    if [[ "$P_kind" == order-taken ]]; then
        echo "CARE_PEER_ORDER_TAKEN_${P_from} $oid $proj (typed into pid ${rest:-?})"
        care_order_rd "$f" && { O_state=taken O_pid="$rest"; care_order_wr "$f" || true; }
    else
        echo "CARE_PEER_ORDER_STALE_${P_from} $oid $proj ${rest:-stale}"
        care_order_rd "$f" && { O_state=stale O_why="$rest"; care_order_wr "$f" || true; }
    fi
}

# care_order_sent_events — (under the lock) a sent order with no confirmation CARE_ORDER_STALE s after sending: stale, once;
# done records older than CARE_PEER_KEEP removed
care_order_sent_events() {
    local f now
    now=$(_co_now)
    for f in "$CARE_PEER_D/sent"/*; do
        [[ -f "$f" && "$f" != *.tmp.* ]] && care_order_rd "$f" && [[ "$O_at" =~ ^[0-9]+$ ]] || continue
        if [[ "$O_state" == sent ]] && (( now - O_at >= CARE_ORDER_STALE )); then
            echo "CARE_PEER_ORDER_STALE_${O_to} $O_id $O_project no confirmation from $O_to within $(( CARE_ORDER_STALE / 60 )) min"
            O_state=stale O_why="no confirmation"; care_order_wr "$f" || true
        elif [[ "$O_state" != sent ]] && (( now - O_at > CARE_PEER_KEEP )); then
            rm -f "$f" 2>/dev/null
        fi
    done
    return 0
}

# _co_live <project|pid> <value> — LIVE_PID LIVE_IDLE of the first watched live session with that label / pid; 1 when none
_co_live() {
    local l pid label idle
    for l in ${LIVE[@]+"${LIVE[@]}"}; do
        read -r pid _ label idle _ <<< "$l"
        if [[ "$1" == project && "$label" == "$2" ]] || [[ "$1" == pid && "$pid" == "$2" ]]; then
            LIVE_PID="$pid" LIVE_IDLE="$idle"; return 0
        fi
    done
    return 1
}

# _co_send <to> <kind> <text> — one message back over the channel (care-peer.sh out; unreachable: kept in its outbox)
_co_send() {
    bash "$(_co_scripts)/care-peer.sh" out "$1" "$2" --text "$3" >/dev/null 2>&1 </dev/null || true
}

# _co_stale <file> <why> — (O_* loaded) stale here and told to the sender, once
_co_stale() {
    O_state=stale O_why="$2"
    care_order_wr "$1" || true
    echo "CARE_PEER_ORDER_STALE_${O_from} $O_id $O_project $2 (told $O_from)"
    _co_send "$O_from" order-stale "$O_id $O_project $2"
}

# _co_type <file> <now> — (O_* loaded, queued) type it into the project's live session; taken, or kept queued / stale
_co_type() {
    local rs out rc=0
    if ! _co_live project "$O_project"; then
        (( $2 - O_at >= CARE_ORDER_STALE )) && _co_stale "$1" "no live $O_project session here"
        return 0
    fi
    rs="${CARE_RS_CMD:-$(_co_scripts)/remote-session.sh}"
    out=$(timeout 90 "$rs" "$LIVE_PID" send "$O_text" --caretaker "${CARE_OWNER:-0}" 2>&1 </dev/null) || rc=$?
    if (( rc == 0 )); then
        O_state=typed O_pid="$LIVE_PID" O_typed="$2"; care_order_wr "$1" || true
        echo "CARE_PEER_ORDER_TAKEN_${O_from} $O_id $O_project (typed into pid $LIVE_PID)"
        _co_send "$O_from" order-taken "$O_id $O_project $LIVE_PID"
    elif (( $2 - O_at >= CARE_ORDER_STALE )); then
        out="${out//$'\n'/ }"; _co_stale "$1" "the typing was refused: ${out:0:160}"
    fi
}

# care_order_deliver — (outside the lock, after the restarts) every queued order typed, every typed one judged
care_order_deliver() {
    local f now
    care_peer_paths
    now=$(_co_now)
    for f in "$CARE_PEER_D/orders"/*; do
        [[ -f "$f" && "$f" != *.tmp.* ]] && care_order_rd "$f" && [[ "$O_at" =~ ^[0-9]+$ ]] || continue
        case "$O_state" in
            queued) _co_type "$f" "$now" ;;
            typed)
                if _co_live pid "$O_pid" && { ! [[ "$LIVE_IDLE" =~ ^[0-9]+$ ]] || (( LIVE_IDLE / 1000 > O_typed )); }; then
                    O_state=working; care_order_wr "$f" || true
                elif (( now - O_typed >= CARE_ORDER_STALE )); then
                    if _co_live pid "$O_pid"; then _co_stale "$f" "not busy on it within $(( CARE_ORDER_STALE / 60 )) min"
                    else _co_stale "$f" "its session (pid $O_pid) is gone"; fi
                fi ;;
            *) (( now - O_at > CARE_PEER_KEEP )) && rm -f "$f" 2>/dev/null ;;
        esac
    done
    return 0
}
