# shellcheck shell=bash
# lib-afd-msg-reroute.sh — part of lib-afd-msg.sh: a consumed line's routes past its @tag — the question reroute to a
# waiting relay (CFG-1039, lib-afd-forward.sh) and the late-answer verdict (CFG-1784, lib-afd-late-bind.sh), both loaded
# lazily — and the delivery label. Moved unchanged out of lib-afd-msg.sh at its 600-line split (CFG-171, CFG-1788,
# 2026-12-31). Sourced only by lib-afd-msg.sh, which fails closed without it; callers keep sourcing lib-afd-msg.sh alone.

# _python3: lib-afd-msg.sh has it from lib-portable.sh (or its Linux fallback) before it sources this part; the same fallback.
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

# _afd_fwd_lib — load lib-afd-forward.sh (CFG-1039) on first need; 1 when it cannot load.
_afd_fwd_lib() {
    declare -F afd_question_route >/dev/null || source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-forward.sh" 2>/dev/null
    declare -F afd_question_route >/dev/null
}

# afd_delivery_label <json line> <me> — "<time>\x1f<persona>\x1f<label>", then the text, for a line
# the prompt hook or the idle waiter delivers (lib-afd-forward.sh); without that lib, no label.
afd_delivery_label() {
    _afd_fwd_lib && { _afd_fwd_delivery "$@"; return; }
    printf '%s' "$1" | _python3 -I -c 'import json,sys; d=json.load(sys.stdin); print("%s\x1f%s\x1f" % (str(d.get("timestamp",""))[:16], d.get("persona") or "")); print(d.get("message",""))' 2>/dev/null
}

# _afd_question_reroute <json line> <text> <live waiters> — CFG-1039: 0 with _AFD_RR_TARGET (the
# project) and _AFD_RR_LINE (the line, bound to its question or marked ambiguous) when the text starts
# with a question number of a waiting relay (lib-afd-forward.sh); 1 otherwise. An ambiguous line's
# notice for the user is added to afd_route_messages' _AFD_RR_NOTICES, which _afd_run_later sends.
# Fast path: no relay waiting or no digit in the text, no python.
_afd_question_reroute() {
    local out first
    [[ -n "$3" && "$2" =~ [0-9] ]] || return 1
    _afd_fwd_lib || return 1
    out=$(afd_question_route "$1" "$3"); first="${out%%$'\n'*}"
    [[ "$first" == *' {'* ]] || return 1
    _AFD_RR_TARGET="${first%% *}"; _AFD_RR_LINE="${first#* }"
    [[ "$out" == *$'\n'"NOTICE "* ]] && _AFD_RR_NOTICES+="${out#*$'\n'NOTICE }"$'\n'
    return 0
}

# _afd_late_lib — lib-afd-late-bind.sh (CFG-1784) on first need; 1 when it cannot load.
_afd_late_lib() {
    declare -F afd_late_bind >/dev/null || source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-late-bind.sh" 2>/dev/null
    declare -F afd_late_bind >/dev/null
}

# _afd_late_candidate <line> <text> — 0 when the line may be a late answer (lib-afd-late-bind.sh judges it): a Telegram
# Reply (reply_to a number), a leading or bare number after an optional @tag, a "#N", or a question ID (Q-…). Pure bash;
# anything else never reaches the server.
_afd_late_candidate() {
    local t="${2#"${2%%[![:space:]]*}"}" reply='"reply_to":[[:space:]]*[1-9]' num='^(@[A-Za-z0-9_.-]+[[:space:]:,]*)?[#@]?[0-9]+[:,.)]?([[:space:]]|$)' qid='[Qq]-[A-Za-z0-9]'
    [[ "$1" =~ $reply ]] && return 0
    [[ "$t" =~ $num ]] && return 0
    [[ "$t" == *'#'[0-9]* ]] && return 0
    [[ "$t" =~ $qid ]] && return 0
    return 1
}

# _afd_late_route <line> <me> <live waiters> — CFG-1784: the verdict of lib-afd-late-bind.sh on a consumed line, judged
# from the server's rows and recorded there (never here): 0 with _AFD_LB_VERB (BIND | SKIP | OPEN | DROP), _AFD_LB_TARGET
# (the project the line is filed for), _AFD_LB_LINE (the line, labelled) and _AFD_LB_NOTICE (one Telegram line for the
# user, or empty); 1 for NONE — today's routing. Fast path: _afd_late_candidate first, no python otherwise.
_afd_late_route() {
    local out first
    _AFD_LB_VERB="" _AFD_LB_TARGET="" _AFD_LB_LINE="" _AFD_LB_NOTICE=""
    _afd_late_lib || return 1
    out=$(afd_late_bind "$1" "$2" "$3"); first="${out%%$'\n'*}"
    case "$first" in BIND\ *|SKIP\ *|OPEN\ *|DROP\ *) ;; *) return 1 ;; esac
    _AFD_LB_VERB="${first%% *}"; first="${first#* }"
    _AFD_LB_TARGET="${first%% *}"; _AFD_LB_LINE="${first#* }"
    [[ "$_AFD_LB_TARGET" == - ]] && _AFD_LB_TARGET=""
    [[ "$out" == *$'\n'"NOTICE "* ]] && { _AFD_LB_NOTICE="${out#*$'\n'NOTICE }"; _AFD_LB_NOTICE="${_AFD_LB_NOTICE%%$'\n'*}"; }
    return 0
}
