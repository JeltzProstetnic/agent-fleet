#!/usr/bin/env bash
# lib-dnd.sh — `dnd` / `dnd off` in the hooks (CFG-1035 the hold, CFG-1257 the decisions). Sourced by
# afk-deactivate.sh (§1c), afd-relay.sh (the park text), lib-afd-msg.sh (a Telegram message ends DND) and
# afd-idle-wake.sh (DND_END wakes an idle session). Pure bash on the fast path (no DND command, no flag).
#
# The flag is the CLI's, ~/.afd-dnd (`afd dnd on|off` holds every afd notify for one digest). On top (the owner,
# CFG-1257): `dnd` also switches AFK on and remembers what AFK was (~/.afd-dnd.afk-before); DND ends on the
# user's FIRST message that is not only a quick command (console prompt, Telegram or the AFOS chat) and on
# `dnd off`, and that end restores AFK and leaves ~/.afd-dnd.end ("<epoch> <by>"); every session whose project
# holds a `## Parked decisions` block then gets DND_END once (marker $LOOP_STATE_DIR/dnd-end.<sid>) and asks
# them one by one. A line remote-session typed into the session on its own authority (a caretaker's brief,
# `startup`, a line typed on the user's click) is not the user's message: remote-session-follow-lib.sh leaves
# "<line>\n<epoch>" at $SHUTDOWN_FOLLOW_DIR/typed.<pid>. A line it typed on the user's OWN words (the typing
# gate passed on --ordered words equal to the line — the AFOS chat, CFG-1274) carries a third line `user` and
# IS the user's message. Under DND EVERY session parks a decision only the user can make — never a default
# (DND_PARK_TEXT).
# CFG-1430: the user's RETURN asks the parked decisions too, not only DND's end — a typed or Telegram `afk off`
# (lib-parked.sh stamps ~/.afd-back) — as USER_BACK, once per project per return, never while AFK is on; an own message is
# NOT a return (the owner 2026-12-11, Q-1430-B2: with AFK off a session asks as it usually would). DND ending while AFK STAYS on
# (Q-1430-B7): nothing is asked — dnd_end_extras marks the end stamp `afk` and lib-parked.sh sends ONE Telegram line with
# the open counts per project (reply `ask` = now, on Telegram; no reply = at afk off). An answered one is closed by
# parked-answer-record.sh's record and strike-through, so only OPEN ones are asked (dnd_end_check → parked_ask_check).
# Knobs: LOOP_STATE_DIR, SHUTDOWN_FOLLOW_DIR, DND_TYPED_TTL (s, default 3600), plus lib-care.sh's and lib-parked.sh's.

declare -F care_my_pid >/dev/null || source "$(dirname "${BASH_SOURCE[0]}")/lib-care.sh" 2>/dev/null || true   # care_my_pid
declare -F parked_ask_check >/dev/null || source "$(dirname "${BASH_SOURCE[0]}")/lib-parked.sh" 2>/dev/null || true   # CFG-1430
_DND_QUICK_RE='^(cls|end|lsd|lrn|afk|care|loop|dnd|sub|startup|re-ask)$'
dnd_paths() {
    DND_F="$HOME/.afd-dnd" DND_BEFORE="$HOME/.afd-dnd.afk-before" DND_ENDF="$HOME/.afd-dnd.end" DND_AFK="$HOME/.afd-afk"
    DND_LOG="${CARE_LOG:-$HOME/.claude/logs/afk.log}" DND_SEEN_D="${LOOP_STATE_DIR:-$HOME/.afd-loop.d}"
    DND_TYPED_D="${SHUTDOWN_FOLLOW_DIR:-$HOME/.local/state/shutdown-follow}"
}
_dnd_log() { mkdir -p "${DND_LOG%/*}" 2>/dev/null; echo "$(date +%Y-%m-%dT%H:%M:%S%z) $*" >> "$DND_LOG" 2>/dev/null || true; }

# dnd_match <prompt> — DND_MATCH = on | off | "" (the WHOLE message: dnd, dnd on, dnd off; any case, . or !)
dnd_match() {
    DND_MATCH=""
    [[ "${1-}" =~ ^[[:space:]]*[Dd][Nn][Dd]([[:space:]]+([Oo][Nn]|[Oo][Ff][Ff]))?[[:space:]!.]*$ ]] || return 0
    case "${BASH_REMATCH[2]}" in [Oo][Ff][Ff]) DND_MATCH=off ;; *) DND_MATCH=on ;; esac
}

# dnd_quick_command <prompt> — 0 when the message is only a quick command (its first word is one)
dnd_quick_command() {
    local t="${1-}" w
    t="${t,,}"; t="${t//[[:space:]]/ }"; t="${t#"${t%%[! ]*}"}"
    [[ "$t" =~ ^show\ +care[.!\ ]*$ ]] && return 0   # CFG-1589: the whole message only — "show me …" is a message
    w="${t%% *}"; while [[ "$w" == *[.!] ]]; do w="${w%?}"; done
    [[ "$w" =~ $_DND_QUICK_RE ]]
}

# dnd_typed_by_driver <prompt> <claude pid> — 0 when remote-session typed exactly this line recently on its own
# authority; 1 when nobody typed it, the record is stale, or its third line is `user` (typed on the user's own
# words, CFG-1274): that line is the user's message
dnd_typed_by_driver() {
    local f="$DND_TYPED_D/typed.${2-}" l="" e="" u="" now p="${1-}"
    [[ -n "${2-}" && -f "$f" ]] || return 1
    { IFS= read -r l; IFS= read -r e; IFS= read -r u; } < "$f" 2>/dev/null
    [[ "$e" =~ ^[0-9]+$ && "$u" != user ]] || return 1
    printf -v now '%(%s)T' -1; (( now - e <= ${DND_TYPED_TTL:-3600} )) || return 1
    p="${p#"${p%%[![:space:]]*}"}"; p="${p%"${p##*[![:space:]]}"}"; l="${l#"${l%%[![:space:]]*}"}"; l="${l%"${l##*[![:space:]]}"}"
    [[ -n "$l" && "$l" == "$p" ]]
}

# dnd_arm_extras <DND was already on 0|1> — AFK on for DND, what it was remembered (a `dnd` while DND is already
# on keeps the first record); DND_AFK_NOTE, DND_AFK_CHANGED=1 when switched
dnd_arm_extras() {
    DND_AFK_CHANGED=0
    if (( ${1:-0} )) && [[ -f "$DND_BEFORE" ]]; then DND_AFK_NOTE="DND was already on; AFK unchanged."
    elif [[ -f "$DND_AFK" ]]; then echo on > "$DND_BEFORE" 2>/dev/null; DND_AFK_NOTE="AFK was already on and stays on after DND."
    else echo off > "$DND_BEFORE" 2>/dev/null; date -Iseconds > "$DND_AFK" 2>/dev/null; DND_AFK_CHANGED=1; _dnd_log "afk-on by=dnd"
         DND_AFK_NOTE="AFK switched on with DND (restored to off when DND ends)."; fi
}

# dnd_end_extras <by> — restore AFK as it was before dnd, stamp the end ("<epoch> <by>", plus ` afk` when AFK stays on:
# CFG-1430 B7, that end asks nothing — lib-parked.sh sends the one Telegram line instead); DND_AFK_NOTE, DND_AFK_CHANGED
dnd_end_extras() {   # <by> [project — the session ending DND; the notice's tag, so the user's Reply routes back to it]
    local before="" now flag=""
    DND_AFK_CHANGED=0
    { read -r before < "$DND_BEFORE"; } 2>/dev/null; rm -f "$DND_BEFORE" 2>/dev/null
    if [[ "$before" == off && -f "$DND_AFK" ]]; then
        rm -f "$DND_AFK"; date '+%Y-%m-%dT%H:%M:%S%z' > "$DND_AFK.off" 2>/dev/null; DND_AFK_CHANGED=1; _dnd_log "afk-off by=dnd-end"
        DND_AFK_NOTE="AFK restored to off (it was off before dnd)."
    elif [[ -f "$DND_AFK" ]]; then flag=afk; DND_AFK_NOTE="AFK stays on (it was on before dnd)."
    else DND_AFK_NOTE="AFK is off."; fi
    printf -v now '%(%s)T' -1; echo "$now $1${flag:+ $flag}" > "$DND_ENDF" 2>/dev/null
    _dnd_log "dnd-end by=$1 afk_before=${before:-?}${flag:+ afk-stays}"
    if [[ -n "$flag" ]] && declare -F parked_dnd_end_notice >/dev/null; then
        parked_dnd_end_notice "$1" "${2-}"
        [[ -z "$PARKED_NOTICE_LINE" ]] || DND_AFK_NOTE="AFK stays on (it was on before dnd); $PARKED_NOTICE_LINE"
    fi
}

# dnd_end_check <sid> <cwd> — DND_END_LINE once per session per DND end — or, CFG-1430, per return of the user (USER_BACK) —
# when <cwd> holds open parked decisions (lib-parked.sh parked_ask_check); without the lib the DND-only check of CFG-1257
dnd_end_check() {
    local m e="" by="" seen="" files="" f
    DND_END_LINE=""
    if declare -F parked_ask_check >/dev/null; then parked_ask_check "${1-}" "${2-}"; DND_END_LINE="$PARKED_ASK_LINE"; return 0; fi
    dnd_paths
    [[ -f "$DND_ENDF" && -n "${1-}" ]] || return 0
    { read -r e by < "$DND_ENDF"; } 2>/dev/null; [[ "$e" =~ ^[0-9]+$ ]] || return 0
    m="$DND_SEEN_D/dnd-end.${1//[^A-Za-z0-9_-]/_}"
    { read -r seen < "$m"; } 2>/dev/null; [[ "$seen" == "$e" ]] && return 0
    mkdir -p "$DND_SEEN_D" 2>/dev/null; echo "$e" > "$m" 2>/dev/null || return 0
    for f in "${2-}"/docs/pending-*.md "${2-}"/next-session-task.md "${2-}"/session-context.md; do
        [[ -f "$f" ]] && grep -qE '^##+ Parked decisions' "$f" 2>/dev/null && files="${files:+$files, }${f#"${2-}"/}"
    done
    [[ -n "$files" ]] || return 0
    printf -v e '%(%H:%M)T' "$e"
    DND_END_LINE="DND_END: DND ended at $e (by ${by:-the user}). You hold parked decisions ($files): ask them one by one with AskUserQuestion — stable ID, the question, its options, your recommendation first — before your next piece of work, and remove each answered one from ## Parked decisions."
}

# dnd_park_text <me> — the AskUserQuestion block under DND (afd-relay.sh): park it, never a default
dnd_park_text() {
    DND_PARK_TEXT="DND is on: do not ask, and never take a default. Park it: write the decision into your handover under '## Parked decisions' as one bullet starting with its stable ID (Q-<PROJECT>-<n>; when asked, the whole ID is the AskUserQuestion header), then the question, 2-4 options, your recommendation first; send one Telegram line — afd notify all \"[${1:-<project>}] parked <ID>: <one line>\" --channel telegram (held for the digest while DND is on) — park the work that depends on it, and keep working: go on with your next item. The user's first message that is not a quick command ends DND; with AFK off you then get DND_END and ask the parked decisions one by one (the ID as each question's header); with AFK still on nothing is asked until afk off, or until the user's Telegram reply to the DND-end line makes a session run afx parked ask-now."
}

# dnd_timeout_park_text <question id> <me> — a looping session's AFK question timed out: park, never default
dnd_timeout_park_text() {
    DND_TIMEOUT_TEXT="No answer via Telegram for question #$1. You are looping: do not take a default. Park it — '## Parked decisions' in your handover, one bullet starting with its stable ID (Q-<PROJECT>-<n>; the whole ID is the AskUserQuestion header when asked), the question, options, your recommendation first — one Telegram line (afd notify all \"[${2:-<project>}] parked <ID>: <one line>\" --channel telegram) — park the work that depends on it and go on with your next item. State it in one line of your reply, exactly: AFK_PARKED #$1: <ID>. A late answer reaches you as a Telegram message; the user's return (DND_END or USER_BACK) is when you ask it."
}

# _dnd_switch <on|off> <cli> <how: hook|message> <seen-fn> [me] — the CLI switch (45 s: within the prompt-hook
# limit; a cut-off digest loses nothing, the CLI recovers the claim at the next `afd dnd off`) plus the extras
_dnd_switch() {
    local out up was=0; up="${1^^}"
    if [[ ! -x "$2" ]]; then echo "DND_$up: FAILED — the afd CLI is missing, so DND is unchanged."; return 0; fi
    [[ -f "$DND_F" ]] && was=1
    out=$(timeout -k 2 45 "$2" dnd "$1" 2>&1) || out="${out:-no output} (the afd CLI did not finish; held messages stay held: run afd dnd $1 again)"
    declare -F "${4-}" >/dev/null && "$4" dnd
    if [[ "$1" == on ]]; then dnd_arm_extras "$was"
        echo "DND_ON: $out $DND_AFK_NOTE Decisions only the user can make are parked ('## Parked decisions' in the handover, stable IDs, one Telegram line each), never defaulted; the user's first message that is not a quick command ends DND."
    else dnd_end_extras "$3" "${5-}"
        echo "DND_OFF: ${3/message/ended by your message (the first that was not a quick command) — }$out $DND_AFK_NOTE"
    fi
    (( DND_AFK_CHANGED )) && declare -F "${4-}" >/dev/null && "$4" afk
    return 0
}

# dnd_on_prompt <prompt> <me> <sid> <cwd> <cli> <synthetic-test-fn> <seen-fn> [afk-off-now 0|1] — afk-deactivate.sh §1c.
# afk-off-now: §1 ended AFK on this very prompt (CFG-1430: the user's explicit return).
dnd_on_prompt() {
    local prompt="${1-}" me="${2-}" sid="${3-}" cwd="${4-}" cli="${5-}" synth="${6-}" seen="${7-}" afkoff="${8:-0}" synthetic=1
    dnd_paths
    dnd_match "$prompt"
    { declare -F "$synth" >/dev/null && "$synth"; } || synthetic=0
    if [[ -n "$DND_MATCH" ]]; then
        (( synthetic )) || _dnd_switch "$DND_MATCH" "$cli" hook "$seen" "$me"
    elif ! (( synthetic )) && ! dnd_quick_command "$prompt"; then
        care_my_pid 2>/dev/null || true
        if ! dnd_typed_by_driver "$prompt" "${CARE_MY_PID-}"; then   # the user's OWN message ends DND
            [[ -f "$DND_F" ]] && _dnd_switch off "$cli" message "$seen" "$me"
        fi
    fi
    # CFG-1430: a typed `afk off` is the user's return — the parked decisions are asked everywhere. An own message is not
    # (Q-1430-B2): with AFK off a session asks as it always would.
    if (( afkoff )) && ! (( synthetic )) && declare -F parked_user_back >/dev/null; then parked_user_back afk-off; fi
    dnd_end_check "$sid" "$cwd"
    [[ -z "$DND_END_LINE" ]] || echo "$DND_END_LINE"
    return 0
}
