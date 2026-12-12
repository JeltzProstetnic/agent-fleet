#!/usr/bin/env bash
# remote-session-round-lib.sh — answer a WHOLE AskUserQuestion round in another session: the driver's `answer-all` (CFG-1283).
# Sourced by remote-session.sh after remote-session-dialog-lib.sh, whose primitives it walks with; not sourced by the
# shipped libs.
#
# Claude Code 2.1.280 shows a call with several questions as tabs (`←  ☐ A  ☐ B  ✔ Submit  →`, fixtures 08–15): Enter on a
# single-select's option — or on a multiSelect's Submit — records that question and moves to the NEXT one; after the last
# the review page (`Ready to submit your answers?`) takes `1. Submit answers`. A one-question single-select has no tab row
# and submits at once (fixture 17); a one-question multiSelect goes through the review page (fixture 21). `answer` handles
# one question; this verb takes one group per question, in the console's order:
#   answer-all q "<question text>" [N | "N M …"] [text "<line>"] | skip  q "<question text>" …
# `skip` leaves that question without an answer (Q-1322-SKIP): the tab row's Tab moves on to the next question — after the
# last, to the review page, which warns "You have not answered all questions" and lists the answered ones — and the round is
# submitted so; Claude Code's result then simply lacks that question (the "(No answer provided)" of its own feedback). At
# least one group must answer. Every group is PINNED to its question's text (the transcript's `questions[].question`; the screen's is read with
# lib-rs-screen.py `question`, both normalised with its `norm`; a long question by its OPENING ending in …, CFG-1390 — the
# screen's must start with it): the screen must show question k's text before question
# k's first key and again before its Enter, and must show question k+1's text after it — a round whose questions differ
# from the pins, already stand on a later question, or do not move on gets no further key, and Enter is never repeated.
# Before any key: an approval dialog, a screen with another number of questions, or a first question that is not the
# pinned one is exit 3 ("nothing typed"); from the first key on, a stop is exit 4 and names which questions the console
# already holds answered (the round is then open there, not submitted — the user finishes or cancels it at the console).
# The caller passed the typing gate (rs_safety_check, CFG-1028) for the pid; this lib types nothing without it.
# Overridable as remote-session-dialog-lib.sh: RS_ANSWER_STEP_WAIT, RS_ANSWER_GONE_WAIT, RS_ANSWER_POLL.

RS_ROUND_USAGE='remote-session.sh <pid|project> answer-all q "<question>" <N | "N M …" | skip> [text "<line>"] [q "<question>" …]'
RS_ROUND_N=0          # rs_round_args: how many question groups
ROUND_Q=() ROUND_OPTS=() ROUND_TEXT=() ROUND_SKIP=()   # 1-based: the pin, the option numbers (space-joined), the Other text, 1 = no answer

# rs_round_args q "<question>" [N | "N M …"] [text "<line>"] | skip … — one group per question (ROUND_*[1..RS_ROUND_N]);
# each answering group goes through rs_answer_args, so a number, a text and a pin are checked exactly as `answer` checks
# them (three digits at most, one line, no leading '-' or digit on a text); `skip` alone leaves the question unanswered,
# and at least one group must answer. 1 with RS_REASON on a bad shape.
rs_round_args() {
    local g=() q="" k
    ROUND_Q=() ROUND_OPTS=() ROUND_TEXT=() ROUND_SKIP=() RS_ROUND_N=0 RS_REASON="usage: $RS_ROUND_USAGE"
    [[ "${1:-}" == q ]] || return 1
    while (( $# )); do
        case "$1" in
            q)    (( $# >= 2 )) || return 1
                  (( RS_ROUND_N )) && { _rs_round_group "$q" "${g[@]}" || return 1; }
                  q="$2"; g=(); RS_ROUND_N=$(( RS_ROUND_N + 1 )); shift 2 ;;
            text) (( $# >= 2 )) || return 1; g+=("$1" "$2"); shift 2 ;;
            *)    g+=("$1"); shift ;;
        esac
    done
    _rs_round_group "$q" "${g[@]}" || return 1
    for (( k = 1; k <= RS_ROUND_N; k++ )); do (( ${ROUND_SKIP[k]:-0} )) || return 0; done
    RS_REASON="answer-all: every question skipped is no round to send — decline is the verb for that"; return 1
}

# _rs_round_group <question> [group words] — rs_answer_args on one group (or `skip`), stored at index RS_ROUND_N
_rs_round_group() {
    local q="$1"; shift
    [[ -n "${q//[[:space:]]/}" ]] || { RS_REASON="answer-all: every q needs the question's text (group $RS_ROUND_N)"; return 1; }
    if [[ $# == 1 && "$1" == skip ]]; then
        rs_answer_args 1 question "$q" || return 1   # the pin's own checks; the 1 is never typed
        ROUND_Q[RS_ROUND_N]="$ANS_QUESTION" ROUND_OPTS[RS_ROUND_N]="" ROUND_TEXT[RS_ROUND_N]="" ROUND_SKIP[RS_ROUND_N]=1
        return 0
    fi
    rs_answer_args "$@" question "$q" || { [[ "$RS_REASON" == usage:* ]] && RS_REASON="usage: $RS_ROUND_USAGE (group $RS_ROUND_N)"; return 1; }
    ROUND_Q[RS_ROUND_N]="$ANS_QUESTION" ROUND_OPTS[RS_ROUND_N]="${ANS_OPTS[*]}" ROUND_TEXT[RS_ROUND_N]="$ANS_TEXT" ROUND_SKIP[RS_ROUND_N]=0
}

# _rs_round_load <k> — ANS_OPTS / ANS_TEXT / ANS_QUESTION for question k, as the dialog lib's primitives read them
_rs_round_load() {
    ANS_QUESTION="${ROUND_Q[$1]}" ANS_TEXT="${ROUND_TEXT[$1]}" ANS_OPTS=()
    [[ -n "${ROUND_OPTS[$1]}" ]] && read -r -a ANS_OPTS <<<"${ROUND_OPTS[$1]}"
    return 0
}

# _rs_round_sofar <k> — what the console holds when the round stops before question k's answer went in: the earlier
# questions answered there, the round not submitted (empty for k = 1)
_rs_round_sofar() {
    (( $1 > 1 )) || return 0
    local which="question 1 is"; (( $1 > 2 )) && which="questions 1-$(( $1 - 1 )) are"
    echo "; $which answered in its console and the round is not submitted — finish it or cancel it (Esc) there"
}

# _rs_round_stop <k> — RS_REASON for a refusal at question k: 3 "nothing typed" before any key, 4 once keys went in
_rs_round_stop() {
    RS_REASON="question $1: $RS_REASON"
    if (( RS_ANSWER_TYPED )); then RS_REASON+=" — stopped there$(_rs_round_sofar "$1")"; return 4; fi
    RS_REASON+=" — nothing typed"; return 3
}

# _rs_round_question <pid> <target> <k> — question k: the screen must ask it (its pin), its options must fit the group,
# then its keys and Enter (_rs_ask_keys), then the screen must have moved on (_rs_round_next)
_rs_round_question() {
    local pid="$1" tgt="$2" k="$3"
    _rs_round_load "$k"
    _rs_ask_pin "$pid" || { _rs_round_stop "$k"; return; }
    rs_read_dialog "$pid" || { rs_unread_reason "$pid"; _rs_round_stop "$k"; return; }   # names Decline, the way out (CFG-1476)
    if (( ${ROUND_SKIP[k]:-0} )); then   # Q-1322-SKIP: no answer — Tab onto the next tab (the review page after the last)
        [[ "$RS_DLG_KIND" == ask-single || "$RS_DLG_KIND" == ask-multi ]] \
            || { RS_REASON="pid $pid shows the $RS_DLG_KIND page, not an open question"; _rs_round_stop "$k"; return; }
        RS_ANSWER_PICKED="no answer (Tab)"
        rs_send_key "$pid" tab "$tgt" || { _rs_dlg_sent $?; local rc=$?; RS_REASON="the Tab key could not be delivered to pid $pid"; return $rc; }
        RS_ANSWER_TYPED=1
    else
        _rs_ask_validate "$pid" || { _rs_round_stop "$k"; return; }
        _rs_ask_keys "$pid" "$tgt" || return
    fi
    _rs_round_next "$pid" "$tgt" "$k"
}

# _rs_round_next <pid> <target> <k> — after question k's Enter: for k < N the screen must show question k+1 (its pin)
# within RS_ANSWER_GONE_WAIT; after the last question the review page is submitted (_rs_ask_submit), or the question is
# gone (a one-question single-select). 4 with RS_REASON otherwise — Enter is never repeated.
_rs_round_next() {
    local pid="$1" tgt="$2" k="$3" on end still
    still="Enter pressed on $RS_ANSWER_PICKED, but pid $pid still shows question $k after ${RS_ANSWER_GONE_WAIT:-15} s — Enter NOT repeated$(_rs_round_sofar "$k")"
    if (( k == RS_ROUND_N )); then
        _rs_ask_wait "$pid" 1; case $? in
            0) return 0 ;;
            5) _rs_ask_submit "$pid" "$tgt"; return ;;
            *) RS_REASON="$still"; return 4 ;;
        esac
    fi
    end=$(( SECONDS + ${RS_ANSWER_GONE_WAIT:-15} ))
    while :; do   # the next question's pin, read as _rs_ask_pin reads one (lib-rs-screen.py pinned: a read artifact is no mismatch, CFG-1377)
        on=$(rs_screen_text "$pid" 2>/dev/null | python3 "$RS_SCREEN_PY" pinned "${ROUND_Q[k + 1]}" 2>/dev/null) && return 0
        (( SECONDS >= end )) && break
        sleep "${RS_ANSWER_POLL:-0.2}"
    done
    if rs_screen_text "$pid" 2>/dev/null | python3 "$RS_SCREEN_PY" pinned "${ROUND_Q[k]}" >/dev/null 2>&1; then RS_REASON="$still"
    elif rs_read_dialog "$pid" && [[ "$RS_DLG_KIND" == ask-review ]]; then
        RS_REASON="after question $k pid $pid shows the review page, not question $(( k + 1 )) ('${ROUND_Q[k + 1]}') — its later questions were answered in the console; stopped there$(_rs_round_sofar $(( k + 1 )))"
    else RS_REASON="after question $k pid $pid shows ${on:+'$(_rs_pin_short "$on")'}${on:-no question it can read}, not question $(( k + 1 )) ('${ROUND_Q[k + 1]}') — stopped there$(_rs_round_sofar $(( k + 1 )))"; fi
    return 4
}

# rs_answer_round <pid> — answer the whole AskUserQuestion round on <pid>'s screen with ROUND_* (rs_round_args). 0 answered
# (RS_ANSWER_PICKED: every question's pick); 3 nothing typed (RS_REASON); 4 keys went in, the round did not complete
# (RS_REASON says at which question, and what the console holds). The caller passed the typing gate for <pid>.
rs_answer_round() {
    local pid="$1" shown q tgt k all=""
    RS_REASON="" RS_ANSWER_TYPED=0 RS_ANSWER_PICKED=""
    shown=$(rs_screen_dialog "$pid") || { RS_REASON="pid $pid shows no question — nothing typed"; return 3; }
    [[ "$shown" == ask ]] || { RS_REASON="pid $pid shows $(dialog_label "$shown"), not an AskUserQuestion (answer-dialog answers it) — nothing typed"; return 3; }
    q=$(rs_screen_text "$pid" 2>/dev/null | python3 "$RS_SCREEN_PY" questions 2>/dev/null)
    [[ "$q" == "$RS_ROUND_N" ]] || { RS_REASON="pid $pid shows a ${q:-?}-question AskUserQuestion, answer-all got $RS_ROUND_N answer group(s) — one per question, in the console's order; nothing typed"; return 3; }
    tgt=$(rs_input_target "$pid") || { RS_REASON="no input target for pid $pid — nothing typed"; return 3; }
    for (( k = 1; k <= RS_ROUND_N; k++ )); do
        _rs_round_question "$pid" "$tgt" "$k" || return
        all+="${all:+; }Q$k $RS_ANSWER_PICKED"
    done
    RS_ANSWER_PICKED="$all"
    _rs_ask_closed "$pid" "$tgt"   # SENT only once the transcript holds the result; a review page still up gets its Enter once (live 2026-12-09 13:44)
}

# rs_round_dry <pid> — the dry run's view: the dialog report, every question's planned answer, a first pin that would refuse
rs_round_dry() {
    local k
    rs_dialog_report "$1" || echo "  (no question on its screen now — a real run refuses, exit 3)"
    for (( k = 1; k <= RS_ROUND_N; k++ )); do
        if (( ${ROUND_SKIP[k]:-0} )); then echo "  question $k '${ROUND_Q[k]}': no answer (Tab onto the next)"
        else echo "  question $k '${ROUND_Q[k]}': ${ROUND_OPTS[k]:+option(s) ${ROUND_OPTS[k]}}${ROUND_TEXT[k]:+${ROUND_OPTS[k]:+ and }text '${ROUND_TEXT[k]}'}"; fi
    done
    _rs_round_load 1
    _rs_ask_pin "$1" || echo "  ($RS_REASON — a real run refuses, exit 3)"
}
