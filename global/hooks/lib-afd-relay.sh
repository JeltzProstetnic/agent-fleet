#!/usr/bin/env bash
# lib-afd-relay.sh — the user's answer to an AskUserQuestion in one session authorises an action in another (CFG-1809 (b); the
# owner Q-1809-BUILD; design docs/design/cfg1809-cross-session-orders-2026-12-29.md §(b)/(c); the (a) review's lessons and the
# (b) review's fixes — MED-1, LOW-1..5, the owner's Q-1809B-* defaults — in docs/research/). `afd relay-answer <project> --q
# <Q-ID>` (lib-afd-relay-cli.sh) files ONE selector line {"relay_q", "relay_from", "relayed_at"} into <project>'s queue; the
# target's idle waiter (afd-idle-wake.sh) rebuilds the typed prompt from TRUSTED sources only — nothing of the queue line
# (~/.afd-msgs, agent-writable, CFG-1042) is typed. The consent record (answers.jsonl, locked against tool writes, CFG-1770)
# gives the LAST answer line under the header: source, session, cwd, question, answer, time (unmapped → refused, as for MG-OK).
# Telegram/AFK (source telegram*): the server's QUESTION row its ref names (#Q: the project tag, the block of the question headed
# <Q-ID> alone) and the record's mapped answer, cross-checked against his words (the row's response, or the bound MESSAGE row
# "#Q mM" with the inbound shape `afd forward` checks) — `afd message --id`, the deployed CLI. Console/AFOS (source console, afos,
# none): the record alone — its cwd names the project, its time the time (MED-1: a transcript is agent-writable); the session's
# transcripts (<config dir>/projects/*/<sid>.jsonl) only CONFIRM: every one holding the header must show that question and
# answer, else refused; none → unconfirmed. Label exactly `(the user's answer to <Q-ID> in session <project>, <time>: question
# "<q>", answer "<a>")`, projects as REGISTERED names only. From (a): the same typer gate (the frame leads, never / or !),
# AFD_TYPED_MAX_CHARS over q + a (never truncated), one audit line per batch (relay=<Q-ID>); ONCE PER ANSWER AND TARGET (the
# delivery record {source relay-typed|relay-wake, ref <Q-ID>, target, answer_time} — no header, no answer: no consent READER
# accepts it; the local marker .relay-done/ only when that write failed, never a silent drop); a busy turn never consumes a try,
# structural refusals fall to the wake at once; a silent server or unreadable record HOLDS, bounded by the answer's age
# (AFD_RELAY_MAX_AGE 21600 s = 6 h: older refused, fail closed) and the first hold's stamp (never before the answer); a refused
# well-formed Q-ID wakes the target with RELAY_REFUSED <Q-ID> and a reason of validated words only; an invalid one is dropped with
# an AFK-log line. Q-ID ^Q-[A-Za-z0-9-]{1,40}$.
#   afd_relay_selectors <line> → "<qid>\x1f<from>"; afd_relay_build <qid> <target> → 0 RELAY_ENTRY/Q/A/PROJECT/TIME/SOURCE/
#   REC_TIME/AGE (RELAY_CONFIRMED=1 with a confirming transcript), 1 refused RELAY_WHY, 2 hold RELAY_HOLD=server|record;
#   afd_relay_delivered <qid> <target> <answer time> → 0 yes, 1 no, 2 unreadable record, 3 marker only; afd_relay_record <source>
#   <target> <qid> <time>; afd_relay_done_mark <target> <qid> <time>; afd_relay_judge <me> (stdin lines → RELAY_OK_*, RELAY_HELD_*,
#   RELAY_NOTICES); afd_relay_line <me> <entry>…; afd_relay_notice <me>. Env: AFD_RELAY_MAX_AGE, AFD_TRANSCRIPT_DIRS (tests),
#   AFD_SERVER_MSG_TIMEOUT. Needs lib-afd-msg.sh and lib-afd-typed.sh (sourced here), lib-afd-forward.sh on first server need.

source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

[[ "${_LIB_AFD_RELAY_LOADED:-}" == "true" ]] && return 0
source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-msg.sh" || return 1
source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-typed.sh" || return 1
source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-relay-py.sh" || return 1   # _AFD_RELAY_PY, the python program
[[ -n "${_AFD_RELAY_PY:-}" ]] || return 1
_LIB_AFD_RELAY_LOADED="true"
AFD_RELAY_QID_RE='^Q-[A-Za-z0-9-]{1,40}$'
AFD_RELAY_PROJECT_RE='^[a-z0-9][a-z0-9_.-]{0,63}$'
RELAY_ENTRY="" RELAY_Q="" RELAY_A="" RELAY_PROJECT="" RELAY_TIME="" RELAY_SOURCE="" RELAY_WHY="" RELAY_HOLD="" RELAY_CONFIRMED="" RELAY_REC_TIME="" RELAY_AGE=""

_afd_relay_py() { _python3 -I -c "$_AFD_RELAY_PY" "$@" 2>/dev/null; }
_afd_relay_log() { _afd_typed_log "$1"; }
_afd_relay_registered() { [[ "${1:-}" =~ $AFD_RELAY_PROJECT_RE ]] && grep -qxF -- "$1" <<< "$(_afd_registered_projects)"; }

afd_relay_selectors() {
    local out qid from
    out=$(printf '%s' "${1:-}" | _afd_relay_py selectors) || out=""
    IFS=$'\x1f' read -r qid from <<< "$out"
    [[ "$qid" =~ $AFD_RELAY_QID_RE ]] || qid=""
    _afd_relay_registered "$from" || from=""
    printf '%s\x1f%s\n' "$qid" "$from"
}

# _afd_relay_fetch <id> — the server's row through the deployed CLI: 0 the row; 1 no such row (the CLI's exit 4); 2 silent
_afd_relay_fetch() {
    local cli="$HOME/.local/bin/afd" raw rc=0
    [[ "${1:-}" =~ ^[1-9][0-9]{0,14}$ ]] || return 1
    [[ -x "$cli" ]] || return 2
    raw=$(timeout -k 2 "${AFD_SERVER_MSG_TIMEOUT:-12}" "$cli" message --id "$1" 2>/dev/null </dev/null) || rc=$?
    (( rc == 4 )) && return 1
    (( rc == 0 )) && [[ -n "$raw" ]] || return 2
    printf '%s\n' "$raw"
}

# _afd_relay_record <qid> — the last answer line under the header: JSON with "age" (s since his answer); 1 none; 2 unreadable
_afd_relay_record() { _afd_relay_py record "$(_afd_typed_consent_file)" "$1"; }

afd_relay_build() {
    local qid="${1:-}" rec age mapped max="${AFD_RELAY_MAX_AGE:-21600}" rc=0
    RELAY_ENTRY="" RELAY_Q="" RELAY_A="" RELAY_PROJECT="" RELAY_TIME="" RELAY_SOURCE="" RELAY_WHY="" RELAY_HOLD="" RELAY_CONFIRMED="" RELAY_REC_TIME="" RELAY_AGE=""
    [[ "$qid" =~ $AFD_RELAY_QID_RE ]] || { RELAY_WHY="the question ID is malformed (Q- and 1-40 letters, digits or hyphens): not echoed"; return 1; }   # LOW-4
    [[ "$max" =~ ^[0-9]{1,9}$ ]] || max=21600
    rec=$(_afd_relay_record "$qid") || rc=$?
    (( rc == 2 )) && { RELAY_WHY="the consent record cannot be read: whether the user answered $qid cannot be told yet"; RELAY_HOLD=record; return 2; }
    (( rc != 0 )) || [[ -z "$rec" ]] && { RELAY_WHY="no answer of the user to $qid is on record (no answer line with that header in the consent record)"; return 1; }
    IFS=$'\x1f' read -r RELAY_SOURCE age mapped RELAY_REC_TIME <<< "$(printf '%s' "$rec" | _afd_relay_py fields source age mapped time)"
    [[ "$mapped" == false ]] && { RELAY_WHY="his recorded answer to $qid is a reply to a round of several questions that could not be split onto them (unmapped: it is nobody's yes) — ask that one question again, alone"; return 1; }
    [[ "$age" =~ ^[0-9]{1,12}$ && -n "$RELAY_REC_TIME" ]] || { RELAY_WHY="the recorded answer to $qid carries no readable time"; return 1; }
    RELAY_AGE="$age"
    (( age > max )) && { RELAY_WHY="the user's answer to $qid is $(( age / 3600 )) h old, over the $(( max / 3600 )) h (AFD_RELAY_MAX_AGE $max s) within which it may be relayed — ask him again"; return 1; }
    case "$RELAY_SOURCE" in
        telegram*) _afd_relay_from_server "$qid" "$rec" || return $? ;;
        *)         _afd_relay_from_transcript "$qid" "$rec" || return $? ;;
    esac
    RELAY_ENTRY="(the user's answer to $qid in session $RELAY_PROJECT, $RELAY_TIME: question \"$RELAY_Q\", answer \"$RELAY_A\")"   # LOW-2, Q-1809B-WORD
    RELAY_ENTRY="${RELAY_ENTRY//[[:cntrl:]]/ }"
    return 0
}

# the Telegram route (review LOW-1, the owner's default Q-1809B-ROUND "Just that question"): ref "#Q[ mM]" → the question row Q
# gives the project tag and the block of the ONE question headed <Q-ID>; the record's mapped label is the answer typed; the user's
# words on the server (the row's response, or the bound message row M with the inbound shape) only CROSS-CHECK it — positionally
# for a round — and a mismatch refuses. Reasons carry validated values only (review LOW-4): ids, the Q-ID, fixed words.
_afd_relay_from_server() {
    local qid="$1" ref answer q m raw out rc=0 words="" t
    { declare -F _afd_fwd_lib >/dev/null && _afd_fwd_lib; } || { RELAY_WHY="lib-afd-forward.sh cannot load: no server rows"; RELAY_HOLD=record; return 2; }
    IFS=$'\x1f' read -r ref answer <<< "$(printf '%s' "$2" | _afd_relay_py fields ref answer)"
    [[ "$ref" =~ ^#([1-9][0-9]{0,14})(\ m([1-9][0-9]{0,14}))?$ ]] || { RELAY_WHY="the recorded Telegram answer to $qid names no question row"; return 1; }
    q="${BASH_REMATCH[1]}"; m="${BASH_REMATCH[3]}"
    if [[ -n "$m" ]]; then   # his words are a message row: the inbound shape `afd forward` checks (lib-afd-forward.sh server_copy)
        raw=$(_afd_relay_fetch "$m") || rc=$?
        (( rc == 2 )) && { RELAY_WHY="the server did not answer for his message #$m"; RELAY_HOLD=server; return 2; }
        (( rc == 1 )) && { RELAY_WHY="the server holds no message #$m, the recorded answer to $qid"; return 1; }
        out=$(AFD_FWD_ID="$m" AFD_FWD_NOTIF="$raw" _afd_fwd_py text)
        [[ "$out" == "ok "* ]] || { RELAY_WHY="#$m is not a Telegram message of the user (not the inbound shape)"; return 1; }
        IFS=$'\x1f' read -r words RELAY_TIME <<< "$(printf '%s' "${out#ok }" | _afd_relay_py message)"
    fi
    rc=0; raw=$(_afd_relay_fetch "$q") || rc=$?
    (( rc == 2 )) && { RELAY_WHY="the server did not answer for question row #$q"; RELAY_HOLD=server; return 2; }
    (( rc == 1 )) && { RELAY_WHY="the server holds no row #$q, the question $qid was asked as"; return 1; }
    out=$(printf '%s' "$raw" | _afd_relay_py question "$q" "$qid" "$answer" "$words") || { RELAY_WHY="${out#refused }"; RELAY_WHY="${RELAY_WHY:-row #$q is not the question $qid as the AFK relay sent it}"; return 1; }
    IFS=$'\x1f' read -r RELAY_PROJECT RELAY_Q t <<< "$out"
    [[ -n "$RELAY_TIME" ]] || RELAY_TIME="$t"
    RELAY_A="$answer"
    _afd_relay_registered "$RELAY_PROJECT" || { RELAY_WHY="the question row's project tag is not a registered project"; return 1; }
    return 0
}

# the console/AFOS route (review MED-1): project, time, question and answer come from the GUARDED record (its cwd, its time);
# the answering session's transcripts are a confirmation only — EVERY <config>/projects/*/<sid>.jsonl holding the header must
# show that question with that answer (a planted copy can only refuse, never relabel); none holding it: unconfirmed, not refused
_afd_relay_from_transcript() {
    local qid="$1" sid cwd out files=()
    IFS=$'\x1f' read -r sid cwd RELAY_Q RELAY_A RELAY_TIME <<< "$(printf '%s' "$2" | _afd_relay_py fields session cwd question answer time_utc)"
    [[ -n "$cwd" ]] || { RELAY_WHY="the recorded answer to $qid carries no cwd of the answering session (recorded before CFG-1809 (b)): its project cannot be told"; return 1; }
    [[ -n "$RELAY_Q" && -n "$RELAY_A" && -n "$RELAY_TIME" ]] || { RELAY_WHY="the recorded answer to $qid lacks its question, its answer or a readable time"; return 1; }
    RELAY_PROJECT=$(afd_project_of "$cwd" 2>/dev/null)
    _afd_relay_registered "$RELAY_PROJECT" || { RELAY_WHY="the answering session's project (from the record's cwd) is not a registered project"; return 1; }
    [[ "$sid" =~ ^[A-Za-z0-9_-]{1,80}$ ]] || { RELAY_WHY="the recorded answer to $qid names no session"; return 1; }
    mapfile -t files < <(_afd_relay_transcripts "$sid")
    (( ${#files[@]} )) || return 0   # no transcript of that session anywhere: unconfirmed
    out=$(printf '%s' "$2" | _afd_relay_py transcript "$qid" "${files[@]}") || { RELAY_WHY="a transcript of session $sid holds $qid with another question or answer: not relayed"; return 1; }
    [[ "$out" == confirmed* ]] && RELAY_CONFIRMED=1
    return 0
}
_afd_relay_dirs() {
    if [[ -n "${AFD_TRANSCRIPT_DIRS:-}" ]]; then tr ':' '\n' <<< "$AFD_TRANSCRIPT_DIRS"; return 0; fi
    [[ -n "${CLAUDE_CONFIG_DIR:-}" ]] && echo "$CLAUDE_CONFIG_DIR"
    printf '%s\n' "$HOME/.cc-mirror/mclaude/config" "$HOME/.claude" "$HOME"/.local/share/claude-swap/sessions/*
}
_afd_relay_transcripts() {   # <sid> — every <dir>/projects/*/<sid>.jsonl, one per line
    local d f
    while IFS= read -r d; do
        [[ -n "$d" && -d "$d" ]] || continue
        for f in "$d"/projects/*/"$1".jsonl; do [[ -f "$f" ]] && echo "$f"; done
    done < <(_afd_relay_dirs)
    return 0
}

# once per ANSWER and target (the owner's default Q-1809B-ONCE): the key is (Q-ID, target, the answer record's time) — a new answer
# to a re-asked header is relayed again, the same answer never twice
_afd_relay_marker() { echo "$(_afd_msg_dir)/.relay-done/$1/$2@${3//[^A-Za-z0-9-]/-}"; }   # <target> <qid> <answer time>
afd_relay_delivered() {   # <qid> <target> <answer time> — 0 the consent record says so; 1 no; 2 the record cannot be read; 3 only the
    local f out; f=$(_afd_typed_consent_file)   # local marker says so (review LOW-3: the caller refuses WITH a notice, never a silent drop)
    [[ "${1:-}" =~ $AFD_RELAY_QID_RE && "${2:-}" =~ $AFD_RELAY_PROJECT_RE && -n "${3:-}" ]] || return 1
    if [[ -f "$f" ]]; then out=$(_afd_relay_py delivered "$f" "$1" "$2" "$3") || return 2; [[ "$out" == yes ]] && return 0; fi
    [[ -f "$(_afd_relay_marker "$2" "$1" "$3")" ]] && return 3
    return 1
}
afd_relay_record() {   # <source> <target> <qid> <answer time>
    local f; f=$(_afd_typed_consent_file)
    [[ "${1:-}" =~ ^relay-(typed|wake)$ && "${2:-}" =~ $AFD_RELAY_PROJECT_RE && "${3:-}" =~ $AFD_RELAY_QID_RE && -n "${4:-}" ]] \
        || { _afd_relay_log "relay-record FAILED source=${1//[[:cntrl:]]/ } target=${2//[[:cntrl:]]/ } q=${3//[[:cntrl:]]/ } why=invalid source, target, Q-ID or answer time: nothing recorded"; return 1; }
    ( umask 077; mkdir -p "$(dirname "$f")" && _afd_relay_py record_write "$f" "$1" "$2" "$3" "$4" ) 2>/dev/null && { _afd_typed_seen_stamp "$f"; return 0; }   # CFG-1812
    _afd_relay_log "relay-record FAILED source=$1 target=$2 q=$3 why=$f could not be written: the local marker stands in"
    return 1
}
afd_relay_done_mark() {   # <target> <qid> <answer time>
    local m
    [[ "${1:-}" =~ $AFD_RELAY_PROJECT_RE && "${2:-}" =~ $AFD_RELAY_QID_RE && -n "${3:-}" ]] || return 1
    m=$(_afd_relay_marker "$1" "$2" "$3")
    if mkdir -p "$(dirname "$m")" 2>/dev/null && : > "$m" 2>/dev/null; then _afd_relay_log "relay-done project=$1 q=$2 why=the consent record could not take the delivery; the marker alone refuses a replay of this answer into $1"; return 0; fi
    _afd_relay_log "relay-done FAILED project=$1 q=$2 why=neither the consent record nor the marker could be written: a replay into this project cannot be refused"
    return 1
}

# _afd_relay_refuse <me> <qid> <from> <why> — one RELAY_REFUSED notice for the wake (no words of his) and the log line
_afd_relay_refuse() {
    local why="${4//[[:cntrl:]]/ }"
    RELAY_NOTICES+=("RELAY_REFUSED $2${3:+ (requested by $3)}: $why — nothing of it was delivered; if an action needs the user's consent, ask him directly.")
    _afd_relay_log "relay-wait project=$1 ids=$2${3:+ from=$3} refused=$why"
}

# _afd_relay_hold_floor — the earliest first-hold stamp afd_typed_fwd_held may honour (review LOW-3): the answer's own time when
# its age is known (RELAY_AGE); unknown (the record cannot be read) → now − cap − 1 h (CFG-1812; it was 0, so a planted epoch-0
# .held stamp made the hold an immediate refusal). Not now − cap itself: a genuine stamp would then be honoured only in the very
# second it fell due and re-stamped ever after; the hour lets a hold checked at least hourly (every AFD_TYPED_FWD_GAP) reach the cap.
_afd_relay_hold_floor() {
    local now; now=$(date +%s)
    if [[ "$RELAY_AGE" =~ ^[0-9]{1,12}$ ]]; then echo $(( now - 10#$RELAY_AGE )); else echo $(( now - $(afd_typed_fwd_max_age) - 3600 )); fi
}

afd_relay_judge() {
    local me="$1" line qid from rc drc min seen="" max="${AFD_TYPED_MAX_CHARS:-4096}"
    RELAY_OK_LINES=() RELAY_OK_IDS=() RELAY_OK_ENTRIES=() RELAY_OK_ANSWERS=() RELAY_OK_TIMES=() RELAY_HELD_LINES=() RELAY_HELD_IDS=() RELAY_NOTICES=()
    [[ "$max" =~ ^[0-9]{1,9}$ ]] || max=4096
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        IFS=$'\x1f' read -r qid from <<< "$(afd_relay_selectors "$line")"
        [[ -n "$qid" ]] || { _afd_relay_log "relay-wait project=$me dropped=a relay_q line without a valid Q-ID (planted: afd relay-answer always writes one)"; continue; }
        # a second line for the same Q-ID in one batch (a planted copy, a TERM-window double) is judged once: never twice in one prompt
        [[ " $seen " == *" $qid "* ]] && { _afd_relay_log "relay-wait project=$me ids=$qid dropped=a second line for the same Q-ID in this batch"; continue; }
        seen+=" $qid"
        rc=0; afd_relay_build "$qid" "$me" || rc=$?
        if (( rc != 1 )) && [[ -n "$RELAY_REC_TIME" ]]; then   # once per answer and target (Q-1809B-ONCE): the record's time keys the delivery
            drc=0; afd_relay_delivered "$qid" "$me" "$RELAY_REC_TIME" || drc=$?
            (( drc == 0 )) && { _afd_relay_log "relay-wait project=$me ids=$qid dropped=already delivered to $me (once per answer and target)"; afd_typed_fwd_clear "$qid"; continue; }
            (( drc == 3 )) && { afd_typed_fwd_clear "$qid"; _afd_relay_refuse "$me" "$qid" "$from" "a local delivery marker says $me already got this answer, but the consent record holds no delivery line — refused on the marker alone (a planted marker, or a delivery whose record could not be written)"; continue; }
            (( drc == 2 )) && { RELAY_WHY="the consent record cannot be read: whether $me got it already cannot be told yet"; RELAY_HOLD=record; rc=2; }
        fi
        case "$rc" in
            0) if (( ${#RELAY_Q} + ${#RELAY_A} > max )); then afd_typed_fwd_clear "$qid"; _afd_relay_refuse "$me" "$qid" "$from" "the question and answer exceed $max characters (AFD_TYPED_MAX_CHARS): never truncated"; continue; fi
               RELAY_OK_LINES+=("$line"); RELAY_OK_IDS+=("$qid"); RELAY_OK_ENTRIES+=("$RELAY_ENTRY"); RELAY_OK_ANSWERS+=("$RELAY_A"); RELAY_OK_TIMES+=("$RELAY_REC_TIME") ;;
            2) min=$(_afd_relay_hold_floor)   # LOW-3: a hold stamp from before the answer is planted, not a first hold
               if afd_typed_fwd_held "$qid" "$min"; then afd_typed_fwd_clear "$qid"; _afd_relay_refuse "$me" "$qid" "$from" "held $(afd_typed_fwd_max_age) s (AFD_TYPED_FWD_MAX_AGE) while $RELAY_WHY"
               else RELAY_HELD_LINES+=("$line"); RELAY_HELD_IDS+=("$qid"); _afd_relay_log "relay-wait project=$me ids=$qid held=requeued, judged again at the next Stop ($RELAY_HOLD: $RELAY_WHY)"; fi ;;
            *) afd_typed_fwd_clear "$qid"; _afd_relay_refuse "$me" "$qid" "$from" "$RELAY_WHY" ;;
        esac
    done
    return 0
}

afd_relay_line() {
    local me="${1:-}" line sep="" e; shift
    me="${me//[^A-Za-z0-9_.-]/}"
    line="=== The user's answer given in another session, relayed to this project ($me) as this typed prompt (afd relay-answer, CFG-1809) ==="
    for e in "$@"; do line+=" $sep$e"; sep="| "; done
    printf '%s ===\n' "${line//[[:cntrl:]]/ }"
}

afd_relay_notice() {
    local q l qid from; q="$(_afd_msg_dir)/${1:-}.jsonl"
    [[ -n "${1:-}" ]] && grep -q '"relay_q"' "$q" 2>/dev/null || return 0
    while IFS= read -r l; do
        IFS=$'\x1f' read -r qid from <<< "$(afd_relay_selectors "$l")"
        [[ -n "$qid" ]] && echo "The user's answer to $qid, relayed here${from:+ by $from} (afd relay-answer, CFG-1809), is waiting; it will be typed into this session as his prompt when you are idle."
    done < <(grep '"relay_q"' "$q" 2>/dev/null)
    return 0
}

# The CLI verb (afd_relay_answer_cli) lives in lib-afd-relay-cli.sh, which sources this file; the python program (_AFD_RELAY_PY,
# run by _afd_relay_py) in lib-afd-relay-py.sh, sourced here.
