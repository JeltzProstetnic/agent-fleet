#!/usr/bin/env bash
# lib-afd-relay-cli.sh — the CLI half of CFG-1809 (b): `afd relay-answer <project> --q <Q-ID>` (afd_relay_answer_cli), which the
# afd client runs by sourcing this file (AFD_RELAY_LIB names it in tests), as `afd forward` runs lib-afd-forward.sh. It parses
# the two arguments (no text is ever taken from the command line), pre-verifies the relay with lib-afd-relay.sh's afd_relay_build
# — refusing at once what the target's waiter would refuse (no answer on record, unmapped, a transcript holding another answer,
# older than the cap, already delivered) and filing on a silent server only, with a note — and files ONE selector line
# {"relay_q", "relay_from", "relayed_at"} into <project>'s queue under the queue lock; a relay of that Q-ID already queued is
# not filed twice. Exit 0 filed (or already queued), 2 usage error or refused, 1 could not be filed. The hooks never need
# this file: the waiter and the prompt hook source lib-afd-relay.sh alone.

source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-relay.sh" || return 1
[[ "${_LIB_AFD_RELAY_CLI_LOADED:-}" == "true" ]] && return 0
_LIB_AFD_RELAY_CLI_LOADED="true"

_afd_relay_usage() {
    echo "afd relay-answer: $1" >&2
    echo "Usage: afd relay-answer <project> --q <Q-ID>   (the user's recorded answer to the AskUserQuestion headed <Q-ID> is typed into <project>'s idle session as his words; no text is taken from the command line)" >&2
}
_afd_relay_parse() {
    _RLY_PROJECT="" _RLY_Q=""
    while (( $# )); do
        case "$1" in
            --q) _RLY_Q="${2:-}"; (( $# > 1 )) && shift ;;
            -*) _afd_relay_usage "unknown option $1"; return 2 ;;
            *) if [[ -z "$_RLY_PROJECT" ]]; then _RLY_PROJECT="$1"; else
                   _afd_relay_usage "\"$1\" is not accepted: no text is taken from the command line — only the Q-ID of an answer the user gave, which the target rebuilds from the consent record and the server's rows or the answering session's transcript"
                   return 2
               fi ;;
        esac
        shift
    done
    [[ -n "$_RLY_PROJECT" ]] || { _afd_relay_usage "no project given"; return 2; }
    [[ "$_RLY_Q" =~ $AFD_RELAY_QID_RE ]] || { _afd_relay_usage "--q needs the question ID: Q- followed by 1-40 letters, digits or hyphens"; return 2; }
}
_afd_relay_append() {   # <queue> <line> <qid> — under the lock; 3 when a relay of that Q-ID is queued there already
    [[ -f "$1" ]] && grep -qF -- "\"relay_q\": \"$3\"" "$1" && return 3
    printf '%s\n' "$2" >> "$1"
}
afd_relay_answer_cli() {
    local target from rc=0 drc=0 dir line note=""
    _afd_relay_parse "$@" || return 2
    target=$(_afd_resolve_target "$(printf '%s' "$_RLY_PROJECT" | tr '[:upper:]' '[:lower:]')")
    [[ -n "$target" ]] && _afd_relay_registered "$target" || { _afd_relay_usage "no registered project '$_RLY_PROJECT' under ${AFD_PROJECT_ROOTS:-$HOME} (exact name or a unique prefix, listed in the registry); nothing filed"; return 2; }
    from=$(afd_project_of "$PWD")
    _afd_relay_registered "$from" || { _afd_relay_usage "'$from' (this directory's project) is not a registered project: run it from the relaying session's own project directory — the target is told who relayed; nothing filed"; return 2; }
    dir=$(_afd_msg_dir)
    afd_relay_build "$_RLY_Q" "$target" || rc=$?
    case "$rc" in
        1) _afd_relay_usage "$RELAY_WHY; nothing filed"; return 2 ;;
        2) [[ "$RELAY_HOLD" == server ]] || { _afd_relay_usage "$RELAY_WHY; nothing filed"; return 2; }
           note=" The server did not answer now ($RELAY_WHY): $target's waiter rebuilds the question and the user's answer from the server's rows once it answers — within 6 h of the answer, and types nothing before." ;;
    esac
    if [[ -n "$RELAY_REC_TIME" ]]; then   # once per answer and target (Q-1809B-ONCE): the record's time keys the delivery
        afd_relay_delivered "$_RLY_Q" "$target" "$RELAY_REC_TIME" || drc=$?
        (( drc == 0 )) && { _afd_relay_usage "the user's answer to $_RLY_Q given at $RELAY_REC_TIME was already delivered to $target (once per answer and target); nothing filed"; return 2; }
        (( drc == 3 )) && { _afd_relay_usage "a local delivery marker says $target already got the user's answer to $_RLY_Q, but the consent record holds no delivery line — refused on the marker alone (a planted marker, or a delivery whose record could not be written); nothing filed"; return 2; }
    fi
    line=$(_afd_relay_py queue_line "$_RLY_Q" "$from") && [[ -n "$line" ]] || { echo "afd relay-answer: could not build the queue line (python3?); nothing filed" >&2; return 1; }
    mkdir -p "$dir" 2>/dev/null
    rc=0; _afd_locked _afd_relay_append "$dir/$target.jsonl" "$line" "$_RLY_Q" || rc=$?
    case "$rc" in
        0) ;;
        3) echo "The relay of the user's answer to $_RLY_Q into $target is already queued; nothing filed again."; return 0 ;;
        *) echo "afd relay-answer: could not write $target's queue; nothing filed" >&2; return 1 ;;
    esac
    [[ "$RELAY_SOURCE" != telegram* && -z "$RELAY_CONFIRMED" ]] && note+=" The answering session's transcript holds no copy of this question (not confirmed by a transcript): relayed from the guarded consent record alone."
    echo "Filed into $target's queue: the user's answer to $_RLY_Q${RELAY_PROJECT:+ (given in session $RELAY_PROJECT, $RELAY_TIME)} will be typed into $target's idle session as his prompt, question and answer verbatim, rebuilt there from the trusted sources — never from this queue line.$note"
    [[ -n "$RELAY_ENTRY" ]] && echo "  $RELAY_ENTRY"
    return 0
}
