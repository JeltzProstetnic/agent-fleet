#!/usr/bin/env bash
# lib-loop-match.sh — what counts as a `loop` command and what its words mean (CFG-1257). Sourced by
# lib-loop.sh only. Pure bash except `date -d` for a clock time (GNU date; BSD date fails → FAILED).
#
# loop_match <prompt>        LOOP_MATCH = arm | off | "" and LOOP_WORDS = the words after `loop`. The
#                            WHOLE message must be the command (any case, surrounding whitespace, a
#                            trailing . or !); `/loop …` is Claude Code's own skill and never matches.
# loop_resolve_words <w…>    LOOP_NEW_MAX (restarts, 1-99 or -), LOOP_NEW_UNTIL (epoch of the next HH:MM,
#                            or -), LOOP_NEW_ITEMS (backlog ids, upper-cased, space-separated, or -),
#                            LOOP_NEW_WORK (plan | backlog | items | ""), LOOP_ERR (why not). 1 on any
#                            word that is none of these, a second count or time, or an item that is not
#                            in <cwd>/backlog.md (LOOP_BACKLOG names the file; unset = not checked).
# loop_items_state <items>   LOOP_ITEMS_TEXT = "ID [x], ID [ ]…", LOOP_ITEMS_OPEN = how many are not done
#                            ([x] and [?] = done — shipped, awaiting proof — as the backlog convention says).

_LOOP_RE_WORDS='^ *loop( .*)?$'
_LOOP_RE_BARE='^ *loop[.!]+ *$'
loop_match() {
    local t="${1-}" rest=""
    LOOP_MATCH="" LOOP_WORDS=()
    (( ${#t} <= 300 )) || return 0
    t="${t,,}"; t="${t//[[:space:]]/ }"
    if [[ "$t" =~ $_LOOP_RE_WORDS ]]; then rest="${BASH_REMATCH[1]-}"
    elif ! [[ "$t" =~ $_LOOP_RE_BARE ]]; then return 0; fi
    while [[ "$rest" == *[.!\ ] ]]; do rest="${rest%?}"; done
    read -r -a LOOP_WORDS <<< "$rest" || true
    if [[ "${#LOOP_WORDS[@]}" -eq 1 && "${LOOP_WORDS[0]}" == off ]]; then LOOP_MATCH=off; return 0; fi
    LOOP_MATCH=arm
    return 0
}

# _loop_next_clock <HH:MM> — epoch of the next occurrence of that wall-clock time (today if still ahead,
# else tomorrow); 1 when date cannot compute it.
_loop_next_clock() {
    local now t
    printf -v now '%(%s)T' -1
    t=$(date -d "today $1" +%s 2>/dev/null) || return 1
    [[ "$t" =~ ^[0-9]+$ ]] || return 1
    (( t > now )) || t=$(( t + 86400 ))
    LOOP_CLOCK_EPOCH=$t
}

loop_resolve_words() {
    local w u
    LOOP_NEW_MAX="-" LOOP_NEW_UNTIL="-" LOOP_NEW_ITEMS="" LOOP_NEW_WORK="" LOOP_ERR=""
    for w in "$@"; do
        if [[ "$w" =~ ^[0-9]{1,2}$ ]]; then
            (( w >= 1 )) || { LOOP_ERR="'$w' is not a restart count (1-99)"; return 1; }
            [[ "$LOOP_NEW_MAX" == - ]] || { LOOP_ERR="two restart counts ($LOOP_NEW_MAX and $w)"; return 1; }
            LOOP_NEW_MAX=$(( 10#$w ))
        elif [[ "$w" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]]; then
            [[ "$LOOP_NEW_UNTIL" == - ]] || { LOOP_ERR="two times"; return 1; }
            _loop_next_clock "$w" || { LOOP_ERR="cannot compute the time $w"; return 1; }
            LOOP_NEW_UNTIL=$LOOP_CLOCK_EPOCH
        elif [[ "$w" =~ ^[0-9]{1,2}:[0-9]{2}$ ]]; then
            LOOP_ERR="'$w' is not a time (HH:MM, 00:00-23:59)"; return 1
        elif [[ "$w" =~ ^[A-Za-z]{2,8}-[0-9]{1,5}$ ]]; then
            u="${w^^}"
            if [[ -n "${LOOP_BACKLOG-}" ]] && ! grep -qE "^[[:space:]]*- \[[ x?>]\] .*\b$u\b" "$LOOP_BACKLOG" 2>/dev/null; then
                LOOP_ERR="$u is not in ${LOOP_BACKLOG##*/}"; return 1
            fi
            [[ " $LOOP_NEW_ITEMS " == *" $u "* ]] || LOOP_NEW_ITEMS="${LOOP_NEW_ITEMS:+$LOOP_NEW_ITEMS }$u"
        elif [[ "$w" == plan || "$w" == backlog ]]; then
            LOOP_NEW_WORK="$w"
        else
            LOOP_ERR="'$w' is neither a restart count, a time (HH:MM), a backlog item (PRJ-NN) nor plan|backlog"
            return 1
        fi
    done
    [[ -z "$LOOP_NEW_ITEMS" ]] || LOOP_NEW_WORK="${LOOP_NEW_WORK:-items}"
    [[ -n "$LOOP_NEW_ITEMS" ]] || LOOP_NEW_ITEMS="-"
    return 0
}

# loop_words_look_like_limits <w…> — 0 when at least one word is limit-shaped (a number, HH:MM-like, PRJ-NN,
# plan, backlog): then a failed parse is a malformed limit to report, not a sentence to ignore.
loop_words_look_like_limits() {
    local w
    for w in "$@"; do
        [[ "$w" =~ ^[0-9]{1,3}$ || "$w" =~ ^[0-9]{1,2}:[0-9]{2}$ || "$w" =~ ^[A-Za-z]{2,8}-[0-9]{1,5}$ || "$w" == plan || "$w" == backlog ]] && return 0
    done
    return 1
}

loop_items_state() {
    local i st
    LOOP_ITEMS_TEXT="" LOOP_ITEMS_OPEN=0
    [[ -n "${1-}" && "$1" != - ]] || return 0
    for i in $1; do
        st=$(grep -oE "^[[:space:]]*- \[[ x?>]\] .*\b$i\b" "${LOOP_BACKLOG-}" 2>/dev/null | head -1 | grep -oE '\[[ x?>]\]' | head -1)
        case "$st" in '[x]'|'[?]') ;; *) LOOP_ITEMS_OPEN=$(( LOOP_ITEMS_OPEN + 1 )); st="${st:-[missing]}" ;; esac
        LOOP_ITEMS_TEXT="${LOOP_ITEMS_TEXT:+$LOOP_ITEMS_TEXT, }$i $st"
    done
    return 0
}
