#!/usr/bin/env bash
# remote-session-dialog-lib.sh — read and answer ONE Claude Code approval dialog in another session (CFG-1023 slice 2).
# Sourced by remote-session.sh (the driver) after remote-session-lib.sh; not sourced by the shipped libs.
#
# A dialog is answered by the option NUMBER the user picked, counted in screen order (decision Q-1023-OPTREF); "all future
# MCP servers" is allowed when the user picks it (Q-1023-ALLFUTURE); a checklist (several new MCP servers) by the
# subset of boxes to keep ticked (Q-1023-MULTI). The cursor is never assumed: the screen is read before the first
# key (lib-rs-screen.py options), and after EVERY key the screen must show exactly that key's effect — the cursor one
# step on, the box flipped, the options unchanged — or the answer stops there, before any Enter. Enter is pressed
# once, only with the cursor on the chosen option (or on `Enable selected`), and the dialog must then be gone.
# Claude Code ignores keys for ~250 ms after a dialog mounts and after a refused key; such a key shows no effect, so
# the answer stops (exit 4) — never retried blind. Enter on a checklist ITEM toggles its box in Claude Code (review
# nit 7): the verb presses Enter only on `Enable selected`.
# Real screens and findings: setup/tests/fixtures/cfg1023/, docs/research/cfg1023-dialog-captures-2026-11-27.md.
#
# Overridable: RS_SCREEN_PY, RS_ANSWER_STEP_WAIT (s for a key's effect to show, default 3), RS_ANSWER_GONE_WAIT (s
# for the dialog to close after Enter, default 15), RS_ANSWER_POLL (s between screen reads, default 0.2).

RS_SCREEN_PY="${RS_SCREEN_PY:-$RS_LIB_DIR/lib-rs-screen.py}"
RS_ANSWER_LABELS="folder-trust mcp-server external-imports"
RS_ANSWER_TYPED=0     # set by rs_answer_dialog: 1 once a key went in
RS_ANSWER_PICKED=""   # set by rs_answer_dialog: what was chosen, quoted from the screen

# dialog_label <name> — how a report names a Claude Code dialog (rs_screen_dialog's names)
dialog_label() {
    case "$1" in
        folder-trust)     echo "the folder-trust dialog (\"Is this a project you created or one you trust?\")" ;;
        external-imports) echo "the external-imports dialog (\"Allow external CLAUDE.md file imports?\")" ;;
        mcp-server)       echo "the MCP-server approval dialog (\"New MCP server found in this project\")" ;;
        permission)       echo "a tool permission prompt (\"Do you want to proceed?\" — held for AFOS by its hook while AFOS is open, CFG-1542 S4; else answered at its console)" ;;
        auto-nudge)       echo "the auto-mode default nudge (\"Make auto mode your default permission mode?\", Claude Code 2.1.348)" ;;
        login)            echo "the /login selector (\"Select login method\" — the user logs in at the console)" ;;
        theme)            echo "the first-run theme picker" ;;
        usage-limit)      echo "the usage-limit menu (typing allowed with a Telegram warning, Q-1542-6)" ;;
        ask)              echo "an AskUserQuestion or another picker (not an approval dialog)" ;;
        *)                echo "a Claude Code selector (an option list waiting for a key)" ;;
    esac
}

# rs_read_dialog <pid> — the dialog on <pid>'s screen: RS_DLG_KIND, RS_DLG_N, RS_DLG_CURSOR (1-based, or n+1 for
# the checklist's `Enable selected`), RS_DLG_TEXT[i], RS_DLG_BOX[i] (1 ticked, 0 not, - none), RS_DLG_SIG (kind,
# count and texts: what a key must not change). 1 when no dialog with a cursor can be read.
rs_read_dialog() {
    local out head n on box text
    RS_DLG_KIND="" RS_DLG_N=0 RS_DLG_CURSOR="" RS_DLG_SIG="" RS_DLG_TEXT=() RS_DLG_BOX=()
    out=$(rs_screen_text "$1" 2>/dev/null | python3 "$RS_SCREEN_PY" options 2>/dev/null) || return 1
    head="${out%%$'\n'*}"
    [[ "$head" =~ ^kind=([a-z-]+)\ n=([0-9]+)\ cursor=([0-9]+|action)$ ]] || return 1
    RS_DLG_KIND="${BASH_REMATCH[1]}" RS_DLG_N="${BASH_REMATCH[2]}" RS_DLG_CURSOR="${BASH_REMATCH[3]}"
    [[ "$RS_DLG_CURSOR" == action ]] && RS_DLG_CURSOR=$(( RS_DLG_N + 1 ))
    while IFS=$'\t' read -r n on box text; do
        [[ "$n" =~ ^[0-9]+$ ]] || continue
        RS_DLG_TEXT[n]="$text" RS_DLG_BOX[n]="$box"
    done <<<"${out#*$'\n'}"
    RS_DLG_SIG="$RS_DLG_KIND|$RS_DLG_N|${RS_DLG_TEXT[*]}"
    RS_ASK_CHAT=0; [[ "${RS_DLG_TEXT[RS_DLG_N]:-}" != "Chat about this" ]] || RS_ASK_CHAT=1   # 2.1.280's last line; gone since 2.1.339
    return 0
}

# rs_send_key <pid> <up|down|space|enter|tab|esc> [target] — ONE named key, sent alone (tmux key name / Konsole bytes /
# WSL tty-inject.py --key, byte by byte — see its docstring on split arrows); [target] as for rs_type_text. 2 / 3 only
# when nothing went in (its own refusals, tty-inject.py 2 / 3); a tmux or Konsole failure is 1 — qdbus exits 2 on any
# D-Bus error, NoReply after its timeout included, with the key still queued (re-review MINOR 2). 3 no input target or the gate was not passed for <pid>.
# tab: an AskUserQuestion's next tab ("Tab/Arrow keys to navigate"); esc: "Esc to cancel" — the round declined (CFG-1322).
rs_send_key() {
    rs_gate_armed "$1" || return 3   # CFG-1083 F1: no key into a pid the gate was not passed for
    local t name bytes; t="${3:-$(rs_input_target "$1")}"; set -- "$1" "$2" $t
    case "$2" in
        up) name=Up bytes=$'\e[A' ;; down) name=Down bytes=$'\e[B' ;;
        space) name=Space bytes=' ' ;; enter) name=Enter bytes=$'\r' ;;
        tab) name=Tab bytes=$'\t' ;; esc) name=Escape bytes=$'\e' ;; *) return 2 ;;
    esac
    [[ "$3" == wsl ]] || rs_alive "$1" || return 3
    case "$3" in
        tmux)    "$RS_TMUX" send-keys -t "$4" "$name" || return 1 ;;
        konsole) "$RS_QDBUS" "$4" "$5" org.kde.konsole.Session.sendText "$bytes" >/dev/null || return 1 ;;
        wsl)     $RS_INJECT "$RS_INJECTOR" --expect-pid "$1" --key "$2" "$4" >/dev/null ;;
        *)       return 3 ;;
    esac
}

# _rs_dlg_expect <pid> <cursor> [<box-no> <box-state>] — wait until the screen shows the same dialog with the cursor on
# <cursor> (and box <box-no> in <box-state>); 1 when it does not within RS_ANSWER_STEP_WAIT (RS_DLG_* hold the last read).
_rs_dlg_expect() {
    local sig="$RS_DLG_SIG" end; end=$(( SECONDS + ${RS_ANSWER_STEP_WAIT:-3} ))
    while :; do
        if rs_read_dialog "$1" && [[ "$RS_DLG_SIG" == "$sig" && "$RS_DLG_CURSOR" == "$2" ]] \
            && { [[ -z "${3:-}" ]] || [[ "${RS_DLG_BOX[$3]}" == "$4" ]]; }; then return 0; fi
        (( SECONDS >= end )) && { [[ -n "$RS_DLG_SIG" ]] || RS_DLG_SIG="$sig"; return 1; }
        sleep "${RS_ANSWER_POLL:-0.2}"
    done
}

# _rs_dlg_sent <rc> — after a key send that failed with <rc>: 3 when nothing has gone in yet (rs_send_key returns 2/3
# only then — review finding 6), else 4 with RS_ANSWER_TYPED set (tty-inject 4/5, a tmux or Konsole failure)
_rs_dlg_sent() {
    (( RS_ANSWER_TYPED == 0 )) && [[ "$1" == 2 || "$1" == 3 ]] && return 3
    RS_ANSWER_TYPED=1; return 4
}

# _rs_dlg_key <pid> <target> <key> <cursor-after> [<box-no> <box-state>] — send <key>, then require its effect
_rs_dlg_key() {
    local sig="$RS_DLG_SIG" n="$RS_DLG_N" want now
    rs_send_key "$1" "$3" "$2" || { _rs_dlg_sent $?; local rc=$?; RS_REASON="the key $3 could not be delivered to pid $1"; return $rc; }
    RS_ANSWER_TYPED=1
    _rs_dlg_expect "$1" "${@:4}" && return 0
    want="the cursor on $(_rs_dlg_pos "$4" "$n")${5:+ with box $5 $([[ "$6" == 1 ]] && echo ticked || echo unticked)}"
    if [[ -z "$RS_DLG_KIND" ]]; then now="no dialog it can read"
    elif [[ "$RS_DLG_SIG" != "$sig" ]]; then now="a different dialog ($RS_DLG_KIND, $RS_DLG_N options)"
    else now="the cursor on $(_rs_dlg_pos "$RS_DLG_CURSOR" "$n")${5:+, box $5 $([[ "${RS_DLG_BOX[$5]}" == 1 ]] && echo ticked || echo unticked)}"; fi
    RS_REASON="after the $3 key the screen shows $now, expected $want — stopped there, Enter NOT pressed"
    return 4
}

# _rs_dlg_pos <cursor> <n> — "option <cursor>", or for n+1 the action line: "'Submit'" in a multiSelect,
# "'Enable selected'" in a checklist
_rs_dlg_pos() {
    if (( $1 <= $2 )); then echo "option $1"; elif [[ "$RS_DLG_KIND" == ask-multi ]]; then echo "'Submit'"; else echo "'Enable selected'"; fi
}

# _rs_dlg_rank <cursor> — the cursor's place in screen order. A checklist's `Enable selected` (n+1) is its last line;
# Claude Code 2.1.280's multiSelect draws `Submit` (n+1) BETWEEN its Other line (n-1) and `Chat about this` (n) — live proof
# 2026-11-29 finding L1, fixture 23 — so there n and n+1 swap places (RS_ASK_CHAT); without a Chat row (2.1.339+) `Submit` /
# `Next` is the last line and the order is the screen's. Its own inverse.
_rs_dlg_rank() {
    if [[ "$RS_DLG_KIND" == ask-multi ]] && (( ${RS_ASK_CHAT:-0} && $1 >= RS_DLG_N )); then echo $(( $1 == RS_DLG_N ? RS_DLG_N + 1 : RS_DLG_N ))
    else echo "$1"; fi
}

# _rs_dlg_move <pid> <target> <position> — the cursor to <position>, one verified key at a time, in screen order
_rs_dlg_move() {
    local at to; to=$(_rs_dlg_rank "$3")
    while (( RS_DLG_CURSOR != $3 )); do
        at=$(_rs_dlg_rank "$RS_DLG_CURSOR")
        if (( at < to )); then _rs_dlg_key "$1" "$2" down "$(_rs_dlg_rank $(( at + 1 )))" || return
        else _rs_dlg_key "$1" "$2" up "$(_rs_dlg_rank $(( at - 1 )))" || return; fi
    done
}

# rs_answer_dialog <pid> <label> <option>... — answer the <label> dialog on <pid>'s screen: a single-choice dialog with
# ONE option number, a checklist with the numbers of the boxes to keep ticked. 0 answered (the dialog is gone,
# RS_ANSWER_PICKED says what was chosen); 3 nothing typed — refused, or the first key not delivered (RS_REASON); 4 keys
# went in and the answer did not complete (RS_REASON). The caller passed the typing gate (rs_safety_check) for <pid>.
rs_answer_dialog() {
    local pid="$1" label="$2" shown tgt i want=() keep=() wanted
    shift 2; RS_REASON="" RS_ANSWER_TYPED=0 RS_ANSWER_PICKED=""
    shown=$(rs_screen_dialog "$pid") || { RS_REASON="pid $pid shows no dialog — nothing typed"; return 3; }
    [[ "$shown" == ask ]] && { RS_REASON="pid $pid shows $(dialog_label ask), not $label — answer-dialog never answers it; nothing typed"; return 3; }
    [[ "$shown" == "$label" ]] || { RS_REASON="pid $pid shows the $shown dialog, not $label — nothing typed"; return 3; }   # incl. permission (never a label, CFG-1542 S4)
    rs_read_dialog "$pid" || { RS_REASON="the options of pid $pid's $label dialog cannot be read from its screen — nothing typed"; return 3; }
    case "$RS_DLG_KIND" in
        single|checklist) ;;
        *) RS_REASON="pid $pid's screen reads as $RS_DLG_KIND, not an approval dialog — nothing typed"; return 3 ;;
    esac
    for i in "$@"; do
        [[ "$i" =~ ^[1-9][0-9]*$ ]] && (( i <= RS_DLG_N )) \
            || { RS_REASON="option $i is not one of the $label dialog's $RS_DLG_N options — nothing typed"; return 3; }
        [[ " ${want[*]} " == *" $i "* ]] && { RS_REASON="option $i is named twice — nothing typed"; return 3; }
        want+=("$i")
    done
    (( ${#want[@]} )) || { RS_REASON="no option given — nothing typed"; return 3; }
    [[ "$RS_DLG_KIND" == single && ${#want[@]} -ne 1 ]] \
        && { RS_REASON="the $label dialog takes ONE option, got ${#want[@]} (${want[*]}) — nothing typed"; return 3; }
    tgt=$(rs_input_target "$pid") || { RS_REASON="no input target for pid $pid — nothing typed"; return 3; }
    if [[ "$RS_DLG_KIND" == single ]]; then
        RS_ANSWER_PICKED="option ${want[0]} '${RS_DLG_TEXT[${want[0]}]}'"
        _rs_dlg_move "$pid" "$tgt" "${want[0]}" || return
    else
        for (( i = 1; i <= RS_DLG_N; i++ )); do
            [[ " ${want[*]} " == *" $i "* ]] && wanted=1 || wanted=0
            (( wanted )) && keep+=("$i '${RS_DLG_TEXT[i]}'")
            [[ "${RS_DLG_BOX[i]}" == "$wanted" ]] && continue
            _rs_dlg_move "$pid" "$tgt" "$i" || return
            _rs_dlg_key "$pid" "$tgt" space "$i" "$i" "$wanted" || return
        done
        RS_ANSWER_PICKED="enabled ${keep[*]}"
        _rs_dlg_move "$pid" "$tgt" $(( RS_DLG_N + 1 )) || return
    fi
    rs_send_key "$pid" enter "$tgt" || { _rs_dlg_sent $?; local rc=$?
        RS_REASON="Enter could not be delivered to pid $pid — the cursor sits on the choice"; return $rc; }
    RS_ANSWER_TYPED=1
    _rs_dlg_wait_gone "$pid" "$label" && return 0
    RS_REASON="Enter pressed on $RS_ANSWER_PICKED, but pid $pid still shows the $label dialog after ${RS_ANSWER_GONE_WAIT:-15} s — Enter NOT repeated"
    return 4
}

# _rs_dlg_wait_gone <pid> <label> — 0 once the screen no longer shows the <label> dialog. The same dialog still
# readable (same signature) is never gone, whatever the word heuristic says (re-review MINOR 1). Not readable, or a
# different one: gone when rs_screen_dialog no longer names <label> either, or after RS_ANSWER_GONE_READS (default 3)
# such reads in a row (review finding 2: a log tail keeps an answered dialog's words); one alone is a partial frame.
_rs_dlg_wait_gone() {
    local end sig="$RS_DLG_SIG" odd=0; end=$(( SECONDS + ${RS_ANSWER_GONE_WAIT:-15} ))
    while :; do
        if rs_read_dialog "$1" && [[ "$RS_DLG_SIG" == "$sig" ]]; then odd=0
        elif [[ "$(rs_screen_dialog "$1")" != "$2" ]]; then return 0
        elif (( ++odd >= ${RS_ANSWER_GONE_READS:-3} )); then return 0; fi
        (( SECONDS >= end )) && return 1
        sleep "${RS_ANSWER_POLL:-0.2}"
    done
}

# rs_dialog_report <pid> — for the user's choice (read-only): the dialog's name, its options numbered in screen order,
# and the answer-dialog line to run once the user picked; 1 when no dialog with options is on screen
rs_dialog_report() {
    local shown i mark how
    shown=$(rs_screen_dialog "$1") || return 1
    if [[ "$shown" == ask ]] && ! rs_read_dialog "$1"; then   # a layout the parser refuses
        echo "pid $1 shows $(dialog_label ask); its options cannot be read here — answer it in that terminal, or decline it from here (remote-session.sh $1 decline: Esc, confirmed from its transcript, CFG-1476)"
        return 0
    fi
    [[ "$shown" == ask ]] || rs_read_dialog "$1" || return 1
    echo "pid $1 shows $(dialog_label "$shown") — $RS_DLG_N options, the cursor on $RS_DLG_CURSOR:"
    for (( i = 1; i <= RS_DLG_N; i++ )); do
        mark=""; [[ "${RS_DLG_BOX[i]}" == 1 ]] && mark="[✔] "; [[ "${RS_DLG_BOX[i]}" == 0 ]] && mark="[ ] "
        local t="${RS_DLG_TEXT[i]}"; [[ "$RS_DLG_KIND" == numbered && "$t" == "$i. "* ]] && t="${t#"$i. "}"; echo "  $i. $mark$t"   # S4: the number once, not "1. 1. Yes"
    done
    case "$RS_DLG_KIND" in
        single)    how="<one number>" ;;
        checklist) how="\"<the numbers of the boxes to keep ticked>\"" ;;
        ask-single|ask-multi)
            local q; q=$(rs_screen_text "$1" 2>/dev/null | python3 "$RS_SCREEN_PY" questions 2>/dev/null)
            if [[ "$q" != 1 ]]; then   # CFG-1283: the whole round needs every question's text, which the screen does not show — the transcript does
                echo "a ${q:-?}-question AskUserQuestion: answer handles one question only — answer-all takes the whole round (q \"<question text>\" <N | \"N M …\"> [text \"<line>\"] per question, in the console's order, the texts from the session's transcript), else answer it in that terminal"
                return 0
            fi
            q=$(rs_screen_text "$1" 2>/dev/null | python3 "$RS_SCREEN_PY" question 2>/dev/null)
            echo "  the question: ${q:-(its text cannot be read here: no pin possible)}"
            if [[ "$RS_DLG_KIND" == ask-single ]]; then
                echo "answer with: remote-session.sh $1 answer <one number> | answer text \"<line>\" (the user's pick only — in a care shift or by the user's explicit order)"
            else
                echo "answer with: remote-session.sh $1 answer \"<the numbers of the boxes to tick>\" [text \"<line>\"] | answer text \"<line>\" (the user's pick only — in a care shift or by the user's explicit order)"
            fi
            # the pin to paste: the whole question, or — long — its opening ending in … (CFG-1390; the whole text would be over the cap)
            [[ -n "$q" ]] && echo "  and add: question $(printf %q "$(_rs_pin_short "$q")")   (the answer is then refused when another question stands there)"
            return 0 ;;
        *)         if [[ "$shown" == permission ]]; then echo "a tool permission prompt: answer-dialog does not answer it — the AFOS card does while its hook holds it for AFOS (CFG-1542 S4), else answer it at the session's own console"
                   else echo "this is not an approval dialog: answer-dialog does not answer it"; fi; return 0 ;;
    esac
    [[ " $RS_ANSWER_LABELS " == *" $shown "* ]] || { echo "answer-dialog does not answer this dialog (unnamed selector)"; return 0; }
    echo "answer with: remote-session.sh $1 answer-dialog $shown $how (the user's pick only — in a care shift or by the user's explicit order)"
}

# ── answer: ONE one-question AskUserQuestion (CFG-1023) ──────────────────────────────────────────────────────────────
# Real screens (captured at the console 2026-11-28, fixtures 16–22): a single-select answers on Enter with the cursor on the
# option; a multiSelect has `[ ]` boxes (Space toggles the one under the cursor, Enter on a box ALSO toggles it — never
# pressed there), `Type something` (the automatic Other: typed text replaces the line and ticks it), `Submit` between
# the boxes and `Chat about this`, and Enter on Submit opens the review page, answered by Enter on `1. Submit answers`.
# Every key's effect is read back from the screen before the next; a call with more than one question, the review
# page, `Chat about this` or `Type something` by number are refused before any key. A pinned question (Q-1023-PIN (a),
# decided 2026-11-29: `question "<text>"`, the text `dialog` printed) must be the screen's before the first key and again
# before the question page's Enter; without a pin the verb answers by position. The pin is the question's whole text, or
# — ending in … — its OPENING (CFG-1390): the first RS_PIN_OPENING characters, which the screen's question must START with.
# Live 2026-12-09 ~08:3x: AFOS's answer to a research session's ~1,500-character question was refused for the pin's length, and a
# question that long reads garbled deep inside anyway; the pin picks the right question, it does not hold all of it. The
# cap below stays as a sane bound on what a caller may hand over; `lib-rs-screen.py pin` prints the pin for any text.

RS_ANSWER_USAGE='remote-session.sh <pid|project> answer <N | "N M …"> [text "<line>"] [question "<text>"] | answer text "<line>" [question "<text>"]'
RS_PIN_OPENING=200   # characters of a long question's opening that make its pin (lib-rs-screen.py OPENING, aos/dialog.py PIN_LEN)

# _rs_pin_short <text> — <text> as a pin: whole when short, else its opening ending in … (lib-rs-screen.py pin) — for messages
# that name a screen's question, which may run to 1,500 characters
_rs_pin_short() { printf '%s' "$1" | python3 "$RS_SCREEN_PY" pin 2>/dev/null; }

# rs_answer_args <N | "N M …"> [text "<line>"] [question "<text>"] | text "<line>" [question "<text>"] — sets ANS_OPTS,
# ANS_TEXT, ANS_QUESTION (Q-1023-PIN (a): optional; normalised by lib-rs-screen.py norm); 1 with RS_REASON on a bad shape
rs_answer_args() {
    ANS_OPTS=() ANS_TEXT="" ANS_QUESTION="" RS_REASON="usage: $RS_ANSWER_USAGE"
    # at most three digits per number: bash arithmetic wraps a longer one below any range (Fable 2026-11-29 finding 2)
    if [[ "${1:-}" =~ ^[1-9][0-9]{0,2}( +[1-9][0-9]{0,2})*$ ]]; then read -r -a ANS_OPTS <<<"$1"; shift; fi
    while (( $# )); do
        [[ "$1" == text || "$1" == question ]] && (( $# >= 2 )) || return 1
        [[ "$1" == text && -n "$ANS_TEXT" || "$1" == question && -n "$ANS_QUESTION" ]] && { RS_REASON="answer $1 is named twice"; return 1; }
        [[ -n "${2//[[:space:]]/}" ]] || { RS_REASON="answer $1 needs a non-empty line"; return 1; }
        [[ "$2" != *[[:cntrl:]]* ]] || { RS_REASON="answer $1 takes ONE line, without control characters"; return 1; }
        case "$1" in
            text)
                [[ -z "$ANS_TEXT" ]] || return 1
                # 2000: a sane bound for one typed answer — the owner's run to several sentences, ~250–400 characters (CFG-1390, live 2026-12-09)
                (( ${#2} <= 2000 )) || { RS_REASON="answer text is longer than 2000 characters"; return 1; }
                ANS_TEXT="${2#"${2%%[![:space:]]*}"}"; ANS_TEXT="${ANS_TEXT%"${ANS_TEXT##*[![:space:]]}"}"   # the screen shows it stripped
                # '-' reads as an option to tmux and tty-inject; a leading digit may act as a number key (uncaptured): refused
                [[ "$ANS_TEXT" != [-0-9]* ]] || { RS_REASON="answer text may not start with '-' or a digit — rephrase it"; return 1; } ;;
            question)   # never typed: compared with the screen's question only — its whole text, or its opening ending in … (CFG-1390)
                [[ -z "$ANS_QUESTION" ]] || return 1
                (( ${#2} <= 1000 )) || { RS_REASON="answer question is longer than 1000 characters — pin the question's opening instead: its first $RS_PIN_OPENING characters followed by … (lib-rs-screen.py pin prints it; the screen's question must then start with it)"; return 1; }
                ANS_QUESTION=$(printf '%s' "$2" | python3 "$RS_SCREEN_PY" norm 2>/dev/null)   # as the screen's is read
                local vis="${ANS_QUESTION%…}"; [[ "$vis" == "$ANS_QUESTION" ]] && vis="${ANS_QUESTION%...}"
                [[ -n "$(printf '%s' "$vis" | python3 "$RS_SCREEN_PY" norm 2>/dev/null)" ]] \
                    || { RS_REASON="answer question needs visible text${ANS_QUESTION:+ before its …}"; return 1; } ;;
        esac
        shift 2
    done
    (( ${#ANS_OPTS[@]} )) || [[ -n "$ANS_TEXT" ]]
}

# rs_option_hint <option> — the answer verb's real shape, for a --option/--text/--question the driver refused (Fable
# 2026-11-29 finding 9: a headless caller asked for `answer --option N | --text …`)
rs_option_hint() {
    case "$1" in --option|--option=*|--text|--text=*|--question|--question=*) echo " — answer takes its answer as words: $RS_ANSWER_USAGE" ;; esac
}

# _rs_ask_pin <pid> — 0 when no question is pinned, or the screen shows the pinned question within RS_ANSWER_STEP_WAIT:
# read until it does, as every other check here — a half-drawn frame reads as no question (Fable pin review finding 1).
# The comparison is lib-rs-screen.py `pinned` (CFG-1377): the same question read with an artifact — Claude Code's spinner
# glyph after the text (live 2026-12-08: "… (Recommended: all four of the first options.) ✢"), the wrap's spaces, up to 2
# stale cells at a wrapped row's end (live 2026-12-09: "… must use s" / "the run's own layout …") — is the pinned one; a
# character changed inside the text is another question. A read that is NEAR the pin (the same opening, the rest garbled or
# half drawn) is the right question mid-redraw: the deadline moves once to RS_ANSWER_PIN_SETTLE (default 10 s) for the
# screen to settle (the 2026-12-09 garble was gone on the next look). A pin ending in … is the question's OPENING (CFG-1390):
# `pinned` then asks only that the screen's question start with it. 1 with RS_REASON saying what the last read showed:
# another question (named by its opening when long), or none it could read.
_rs_ask_pin() {
    [[ -z "$ANS_QUESTION" ]] && return 0
    local on rc end settled=0; end=$(( SECONDS + ${RS_ANSWER_STEP_WAIT:-3} ))
    while :; do
        on=$(rs_screen_text "$1" 2>/dev/null | python3 "$RS_SCREEN_PY" pinned "$ANS_QUESTION" 2>/dev/null); rc=$?
        (( rc == 0 )) && return 0
        if (( rc == 3 && ! settled )); then settled=1; end=$(( SECONDS + ${RS_ANSWER_PIN_SETTLE:-10} )); fi
        (( SECONDS >= end )) && break
        sleep "${RS_ANSWER_POLL:-0.2}"
    done
    if [[ -n "$on" ]]; then RS_REASON="pid $1's screen asks '$(_rs_pin_short "$on")', not the pinned '$ANS_QUESTION'"
    else RS_REASON="the question on pid $1's screen could not be read within ${RS_ANSWER_STEP_WAIT:-3} s to match the pinned '$ANS_QUESTION'"; fi
    return 1
}

# _rs_ask_repin <pid> — the pin checked again right before the question page's Enter: 0 it still matches; else 3 with
# no key in yet ("nothing typed"), 4 once keys went in (Enter NOT pressed)
_rs_ask_repin() {
    _rs_ask_pin "$1" && return 0
    if (( RS_ANSWER_TYPED )); then RS_REASON="$RS_REASON (read again before the Enter) — stopped there, Enter NOT pressed"; return 4; fi
    RS_REASON="$RS_REASON — nothing typed"; return 3
}

# rs_answer_dry <pid> — the dry run's view of an answer: the dialog report, and a pin that would refuse at once
rs_answer_dry() {
    rs_dialog_report "$1" || { echo "  (no question on its screen now — a real run refuses, exit 3)"; return 0; }
    _rs_ask_pin "$1" || echo "  ($RS_REASON — a real run refuses, exit 3)"
}

# rs_send_dialog_text <pid> <text> [target] — <text> typed alone into a dialog's field: no clearing key, no Enter, and in
# SHORT writes: Claude Code 2.1.280 takes a read of 64+ bytes as one text token (tty-inject.py's measured rule), which a
# question's `Type something` input does not take as typed characters — an 80-character answer sent as one write never
# showed there (CFG-1322, 2026-12-06 11:38). tmux / Konsole: RS_TEXT_CHUNK_CHARS characters (default 15, under 64 bytes
# for any UTF-8) per write, RS_TEXT_CHUNK_GAP s apart (default 0.1); WSL: tty-inject.py --chunk RS_TEXT_CHUNK_BYTES
# (default 32). Codes as rs_send_key.
rs_send_dialog_text() {
    rs_gate_armed "$1" "$2" || return 3   # CFG-1547: a /logout line goes into no field either (the dialog may be gone by then)
    local t i n="${RS_TEXT_CHUNK_CHARS:-15}" part; t="${3:-$(rs_input_target "$1")}"; set -- "$1" "$2" $t
    [[ "$3" == wsl ]] || rs_alive "$1" || return 3
    case "$3" in
        tmux|konsole)
            for (( i = 0; i < ${#2}; i += n )); do
                part="${2:i:n}"
                (( i )) && sleep "${RS_TEXT_CHUNK_GAP:-0.1}"
                if [[ "$3" == tmux ]]; then "$RS_TMUX" send-keys -t "$4" -l "$part" || return 1
                else "$RS_QDBUS" "$4" "$5" org.kde.konsole.Session.sendText "$part" >/dev/null || return 1; fi
            done ;;
        wsl)     $RS_INJECT "$RS_INJECTOR" --expect-pid "$1" --no-cr --chunk "${RS_TEXT_CHUNK_BYTES:-32}" "$4" "$2" >/dev/null ;;
        *)       return 3 ;;
    esac
}

# _rs_ask_type <pid> <target> <position> <text> <multi> — type <text> on the Other line (the cursor is on it), then
# require the screen to show it there (ticked in a multiSelect). Compared without spaces: a text longer than the input's
# width wraps onto further rows (the live 2026-12-09 screen showed a ~250-character text over three rows of ~125 cells),
# which lib-rs-screen.py joins back with a space whether Claude Code broke the text at a space or inside a word (CFG-1322).
# The console draws a long text row by row as the chunks arrive, so the wait grows with the text: RS_ANSWER_STEP_WAIT plus
# a second per 100 characters (CFG-1390).
_rs_ask_type() {
    local end; rs_send_dialog_text "$1" "$4" "$2" || { _rs_dlg_sent $?; local rc=$?
        RS_REASON="the text could not be delivered to pid $1"; return $rc; }
    RS_ANSWER_TYPED=1; end=$(( SECONDS + ${RS_ANSWER_STEP_WAIT:-3} + ${#4} / 100 ))
    while :; do
        rs_read_dialog "$1" && [[ "$RS_DLG_CURSOR" == "$3" && "${RS_DLG_TEXT[$3]// /}" == "${4// /}" ]] \
            && { (( ! $5 )) || [[ "${RS_DLG_BOX[$3]}" == 1 ]]; } && return 0
        (( SECONDS >= end )) && break
        sleep "${RS_ANSWER_POLL:-0.2}"
    done
    RS_REASON="after typing the text the screen does not show it on the Other line — stopped there, Enter NOT pressed"
    return 4
}

# _rs_ask_wait <pid> <review-ok> — after an Enter: 0 the question is gone, 5 the review page is up (only when
# <review-ok> is 1), 1 the same screen still stands after RS_ANSWER_GONE_WAIT. "Gone" needs RS_ANSWER_GONE_READS reads
# in a row that show neither a picker nor the review page: rs_screen_dialog never names that page, so a read it does not
# call `ask` is no evidence of anything (Fable 2026-11-29 finding 1) — and the frame between the last question's Enter and
# the review page is exactly such a read (live 2026-12-09 13:44: one read of it was taken for "gone", AFOS said SENT, and
# the review page then waited for its Enter at the console). A picker rs_screen_dialog still names (an unparsed redraw) is up.
_rs_ask_wait() {
    local end sig="$RS_DLG_SIG" odd=0; end=$(( SECONDS + ${RS_ANSWER_GONE_WAIT:-15} ))
    while :; do
        if rs_read_dialog "$1"; then
            if [[ "$RS_DLG_KIND" == ask-review ]]; then (( $2 )) && return 5; odd=0
            elif [[ "$RS_DLG_SIG" == "$sig" ]]; then odd=0
            elif (( ++odd >= ${RS_ANSWER_GONE_READS:-3} )); then return 0; fi
        elif [[ "$(rs_screen_dialog "$1")" == ask ]]; then odd=0                 # a picker still drawn, mid-redraw: not gone
        elif (( ++odd >= ${RS_ANSWER_GONE_READS:-3} )); then return 0; fi
        (( SECONDS >= end )) && { RS_DLG_SIG="$sig"; return 1; }
        sleep "${RS_ANSWER_POLL:-0.2}"
    done
}

# _rs_ask_closed <pid> <target> — the round is CLOSED, and `answer` / `answer-all` may say so, only once the session's
# transcript holds the tool_result of its AskUserQuestion (rs_ask_pending false) — or, with no transcript readable for the
# pid, once its screen shows neither a picker nor the review page (what _rs_ask_wait judged). Live 2026-12-09 13:44 (MG:
# "just had to submit an answer that was shown as sent in afos by original console, where it was still waiting for the
# submit enter"): the screen's "gone" is not the round's end. A review page still (or again) up gets Enter on
# '1. Submit answers' ONCE more, its cursor verified there (_rs_ask_submit); still not closed after RS_ANSWER_GONE_WAIT:
# 4, "typed, NOT submitted", so the caller (AFOS's card) shows it truthfully.
_rs_ask_closed() {
    local pid="$1" tgt="$2" tr="" end again=0 review=0
    tr=$(rs_transcript_of "$pid" 2>/dev/null) || tr=""
    [[ -n "$tr" && -r "$tr" ]] || tr=""
    end=$(( SECONDS + ${RS_ANSWER_GONE_WAIT:-15} ))
    while :; do
        review=0
        rs_read_dialog "$pid" && [[ "$RS_DLG_KIND" == ask-review ]] && review=1
        if [[ -n "$tr" ]]; then rs_ask_pending "$tr" || return 0            # the tool_result is in: really closed
        elif (( ! review )); then return 0; fi                                # no transcript to read: the screen's verdict stands
        if (( review )); then
            (( again )) && break
            again=1
            _rs_ask_submit "$pid" "$tgt" || return                            # held still, cursor on '1. Submit answers', Enter once, gone
            continue
        fi
        (( SECONDS >= end )) && break
        sleep "${RS_ANSWER_POLL:-0.2}"
    done
    if (( review )); then RS_REASON="typed, NOT submitted — the review page still waits on pid $pid for Enter on '1. Submit answers' (its transcript holds no answer to the question); press it there — nothing repeated"
    else RS_REASON="typed, NOT submitted — pid $pid's transcript holds no answer to the question after ${RS_ANSWER_GONE_WAIT:-15} s (the console may still show the question or its review page); finish it there — nothing repeated"; fi
    return 4
}

# _rs_ask_settle <pid> — the review page read twice, RS_ANSWER_SETTLE (default 0.3 s) apart, the same both times
# (Claude Code ignores keys for ~250 ms after a page mounts); 1 when it does not hold still within RS_ANSWER_STEP_WAIT
_rs_ask_settle() {
    local end a; end=$(( SECONDS + ${RS_ANSWER_STEP_WAIT:-3} ))
    while (( SECONDS <= end )); do
        if rs_read_dialog "$1" && [[ "$RS_DLG_KIND" == ask-review ]]; then
            a="$RS_DLG_SIG|$RS_DLG_CURSOR"; sleep "${RS_ANSWER_SETTLE:-0.3}"
            rs_read_dialog "$1" && [[ "$RS_DLG_SIG|$RS_DLG_CURSOR" == "$a" ]] && return 0
        else sleep "${RS_ANSWER_POLL:-0.2}"; fi
    done
    return 1
}

# _rs_ask_enter <pid> <target> <what> — Enter once; RS_REASON names <what> when it cannot be delivered
_rs_ask_enter() {
    rs_send_key "$1" enter "$2" || { _rs_dlg_sent $?; local rc=$?; RS_REASON="Enter could not be delivered to pid $1 — the cursor sits on $3"; return $rc; }
    RS_ANSWER_TYPED=1
}

# _rs_ask_validate <pid> — the question just read (RS_DLG_*) fits ANS_OPTS / ANS_TEXT: an open question (RS_ASK_MULTI 0/1),
# an empty `Type something` / `Type something else` (RS_ASK_OTHER, its line) as the last line — or, on Claude Code 2.1.280,
# before its `Chat about this` (RS_ASK_CHAT; the row is gone since 2.1.339, CFG-1542 S6) — every option among the real ones,
# a single-select given ONE option or a text. 1 with RS_REASON, without a "nothing typed" suffix: the caller knows
# whether keys went in (answer: none yet; answer-all: the earlier questions' keys, CFG-1283).
_rs_ask_validate() {
    local pid="$1" i seen=() ok
    RS_ASK_MULTI=0 RS_ASK_OTHER=$(( RS_DLG_N - ${RS_ASK_CHAT:-0} ))
    case "$RS_DLG_KIND" in
        ask-single) ;; ask-multi) RS_ASK_MULTI=1 ;;
        *) RS_REASON="pid $pid shows the $RS_DLG_KIND page, not an open question"; return 1 ;;
    esac
    local chat=""; (( ${RS_ASK_CHAT:-0} )) && chat=", 'Chat about this' is never answered"
    [[ "${RS_DLG_TEXT[RS_ASK_OTHER]:-}" == "Type something"* && "${RS_DLG_BOX[RS_ASK_OTHER]:-}" != 1 ]] \
        || { RS_REASON="pid $pid's question does not end with an empty 'Type something' line${chat:+ before its 'Chat about this'}"; return 1; }
    for i in "${ANS_OPTS[@]}"; do
        (( i < RS_ASK_OTHER )) || { RS_REASON="option $i is not one of the question's $(( RS_ASK_OTHER - 1 )) options ('Type something' takes a text$chat)"; return 1; }
        [[ " ${seen[*]} " == *" $i "* ]] && { RS_REASON="option $i is named twice"; return 1; }
        seen+=("$i")
    done
    ok=$RS_ASK_MULTI
    (( ${#ANS_OPTS[@]} == 1 )) && [[ -z "$ANS_TEXT" ]] && ok=1
    (( ${#ANS_OPTS[@]} == 0 )) && [[ -n "$ANS_TEXT" ]] && ok=1
    (( ok )) || { RS_REASON="a single-select takes ONE option or a text, got ${#ANS_OPTS[@]} option(s)${ANS_TEXT:+ and a text}"; return 1; }
}

# _rs_ask_keys <pid> <target> — the keys of ONE question (after _rs_ask_validate), up to and including its Enter: a
# single-select's option — or its Other text typed — and Enter on it; a multiSelect's boxes flipped, its text, Down onto
# Submit and Enter there. The pin is read again right before that Enter (_rs_ask_repin). Sets RS_ANSWER_PICKED; the
# caller judges the Enter's effect (the question gone, the review page, or the next question). Codes as rs_answer_ask.
_rs_ask_keys() {
    local pid="$1" tgt="$2" i w keep=()
    if (( ! RS_ASK_MULTI )); then
        if [[ -n "$ANS_TEXT" ]]; then
            RS_ANSWER_PICKED="text '$ANS_TEXT'"
            _rs_dlg_move "$pid" "$tgt" "$RS_ASK_OTHER" || return; _rs_ask_type "$pid" "$tgt" "$RS_ASK_OTHER" "$ANS_TEXT" 0 || return
        else
            RS_ANSWER_PICKED="option ${ANS_OPTS[0]} '${RS_DLG_TEXT[${ANS_OPTS[0]}]}'"
            _rs_dlg_move "$pid" "$tgt" "${ANS_OPTS[0]}" || return
        fi
        _rs_ask_repin "$pid" || return
        _rs_ask_enter "$pid" "$tgt" "$RS_ANSWER_PICKED"; return
    fi
    for (( i = 1; i < RS_ASK_OTHER; i++ )); do
        [[ " ${ANS_OPTS[*]} " == *" $i "* ]] && w=1 || w=0
        (( w )) && keep+=("$i '${RS_DLG_TEXT[i]}'")
        [[ "${RS_DLG_BOX[i]}" == "$w" ]] && continue
        _rs_dlg_move "$pid" "$tgt" "$i" || return
        _rs_dlg_key "$pid" "$tgt" space "$i" "$i" "$w" || return
    done
    RS_ANSWER_PICKED="ticked ${keep[*]:-nothing}${ANS_TEXT:+ and text '$ANS_TEXT'}"
    _rs_dlg_move "$pid" "$tgt" "$RS_ASK_OTHER" || return
    [[ -n "$ANS_TEXT" ]] && { _rs_ask_type "$pid" "$tgt" "$RS_ASK_OTHER" "$ANS_TEXT" 1 || return; }
    _rs_dlg_key "$pid" "$tgt" down $(( RS_DLG_N + 1 )) || return    # from the Other line onto Submit
    _rs_ask_repin "$pid" || return
    _rs_ask_enter "$pid" "$tgt" "Submit"
}

# _rs_ask_submit <pid> <target> — the review page: held still, its cursor on `1. Submit answers`, Enter once, then gone
_rs_ask_submit() {
    _rs_ask_settle "$1" || { RS_REASON="the review page did not hold still on pid $1's screen — stopped there, Enter NOT pressed"; return 4; }
    [[ "$RS_DLG_CURSOR" == 1 && "${RS_DLG_TEXT[1]}" == "Submit answers" ]] \
        || { RS_REASON="the review page's cursor is not on '1. Submit answers' — stopped there, Enter NOT pressed"; return 4; }
    _rs_ask_enter "$1" "$2" "'Submit answers'" || return
    _rs_ask_wait "$1" 0 && return 0
    RS_REASON="Enter pressed on 'Submit answers', but the review page on pid $1 is not confirmed gone after ${RS_ANSWER_GONE_WAIT:-15} s — Enter NOT repeated"
    return 4
}

# ── decline / chat-about: the ways out of a round Claude Code's own dialog offers (CFG-1322, Q-1322-DECLINE) ──────────────
# Esc ("Esc to cancel" on 2.1.280, "esc to cancel" since 2.1.341 — fixtures cfg1023/08–23, cc348/ask-*) ends the whole round:
# the transcript then reads `User declined to answer questions` (fixture 03, bin/claude.exe). `N. Chat about this`, the last
# numbered line of every question on 2.1.280 (below the rule), closed the round and handed the prompt to the user; Claude Code
# 2.1.339 removed that row (CFG-1542 S6, 2026-12-16: the 2.1.348 screens carry no such line), so `chat-about` presses no key
# any more — while the session's hook holds the question for AFOS it still writes the slot's chat record (remote-session-held-lib.sh),
# otherwise it refuses and names the way: decline, then send the line. Decline is refused before any key unless the screen
# shows an open AskUserQuestion — and the pinned question, when one is given. A picker whose hint row is up but whose options
# cannot be read (CFG-1476) is no dead end: decline takes the open question from the transcript and presses Esc, the other verbs
# refuse naming Decline (remote-session-unread-lib.sh _rs_ask_unread) — never a bare "cannot be read".

# rs_pin_args [question "<text>"] — ANS_QUESTION for decline / chat-about (the pin only; nothing else is taken)
rs_pin_args() {
    ANS_OPTS=() ANS_TEXT="" ANS_QUESTION="" RS_REASON="usage: remote-session.sh <pid|project> $RS_GATE_WHAT [question \"<text>\"]"
    (( $# == 0 )) && return 0
    [[ "$1" == question && $# == 2 ]] || return 1
    rs_answer_args 1 question "$2" || return 1   # the pin's own checks (length, visible text), the 1 is never typed
    ANS_OPTS=()
}

# _rs_ask_open <pid> [blind] — 0 when <pid>'s screen shows an open AskUserQuestion (not the review page) that matches the pin;
# 3 with RS_REASON ("nothing typed") otherwise — or 5 for a picker whose options cannot be read when [blind] is 1 (_rs_ask_unread).
# Sets RS_DLG_* from the read.
_rs_ask_open() {
    local shown; shown=$(rs_screen_dialog "$1") || { RS_REASON="pid $1 shows no question — nothing typed"; return 3; }
    [[ "$shown" == ask ]] || { RS_REASON="pid $1 shows $(dialog_label "$shown"), not an AskUserQuestion — nothing typed"; return 3; }
    rs_read_dialog "$1" || { _rs_ask_unread "$1" "${2:-0}"; return; }
    [[ "$RS_DLG_KIND" == ask-single || "$RS_DLG_KIND" == ask-multi ]] || { RS_REASON="pid $1 shows the $RS_DLG_KIND page, not an open question — nothing typed"; return 3; }
    _rs_ask_pin "$1" || { RS_REASON="$RS_REASON — nothing typed"; return 3; }
}

# rs_decline_ask <pid> — Esc on the open round: 0 the question is gone (RS_ANSWER_PICKED "declined"); 3 nothing typed; 4 Esc
# went in and the question still stands (never repeated — a second Esc at the prompt would interrupt the session's turn).
rs_decline_ask() {
    local pid="$1" tgt rc; RS_REASON="" RS_ANSWER_TYPED=0 RS_ANSWER_PICKED=""
    _rs_ask_open "$pid" 1; rc=$?; (( rc == 5 )) && { rs_decline_unread "$pid"; return; }; (( rc == 0 )) || return "$rc"   # 5: unreadable options, Esc from the transcript (CFG-1476)
    tgt=$(rs_input_target "$pid") || { RS_REASON="no input target for pid $pid — nothing typed"; return 3; }
    RS_ANSWER_PICKED="declined (Esc)"
    rs_send_key "$pid" esc "$tgt" || { _rs_dlg_sent $?; local rc=$?; RS_REASON="Esc could not be delivered to pid $pid"; return $rc; }
    RS_ANSWER_TYPED=1
    _rs_ask_wait "$pid" 0 && return 0
    RS_REASON="Esc pressed, but pid $pid still shows the question after ${RS_ANSWER_GONE_WAIT:-15} s — Esc NOT repeated"
    return 4
}

# rs_chat_ask <pid> — RETIRED as a keystroke (CFG-1542 S6): Claude Code 2.1.339+ draws no `Chat about this` line, so there is
# no key that closes a round "for a chat"; a 2.1.280 console still has the line, but the verb presses nothing on either (one
# behaviour across the fleet's versions). Always 3, nothing typed, RS_REASON naming the routes: the held slot (the driver's
# held path took the call before this when a hook holds the question), else decline + send.
rs_chat_ask() {
    RS_REASON="" RS_ANSWER_TYPED=0 RS_ANSWER_PICKED=""
    RS_REASON="chat-about presses no key: Claude Code 2.1.339+ draws no 'Chat about this' line (CFG-1542 S6, Q-1542-9). While pid $1's hook holds its question for AFOS this verb writes the slot's chat record (no key) — it does not hold it now; to close the round for your line: remote-session.sh $1 decline [question \"<text>\"], then send the line — nothing typed"
    return 3
}

# rs_answer_ask <pid> — answer the one-question AskUserQuestion on <pid>'s screen with ANS_OPTS / ANS_TEXT / ANS_QUESTION
# (rs_answer_args). 0 answered (RS_ANSWER_PICKED); 3 nothing typed (RS_REASON); 4 keys went in, the answer did not
# complete (RS_REASON). The caller passed the typing gate (rs_safety_check) for <pid>.
rs_answer_ask() {
    local pid="$1" shown q tgt
    RS_REASON="" RS_ANSWER_TYPED=0 RS_ANSWER_PICKED=""
    shown=$(rs_screen_dialog "$pid") || { RS_REASON="pid $pid shows no question — nothing typed"; return 3; }
    [[ "$shown" == ask ]] || { RS_REASON="pid $pid shows $(dialog_label "$shown"), not an AskUserQuestion (answer-dialog answers it) — nothing typed"; return 3; }
    rs_read_dialog "$pid" || { _rs_ask_unread "$pid" 0; return; }   # the refusal names Decline, the way out (CFG-1476)
    _rs_ask_validate "$pid" || { RS_REASON="$RS_REASON — nothing typed"; return 3; }
    q=$(rs_screen_text "$pid" 2>/dev/null | python3 "$RS_SCREEN_PY" questions 2>/dev/null)
    [[ "$q" == 1 ]] || { RS_REASON="pid $pid shows a ${q:-?}-question AskUserQuestion; answer handles one question only — answer-all takes the whole round, else answer it in that terminal; nothing typed"; return 3; }
    _rs_ask_pin "$pid" || { RS_REASON="$RS_REASON — nothing typed"; return 3; }
    tgt=$(rs_input_target "$pid") || { RS_REASON="no input target for pid $pid — nothing typed"; return 3; }
    _rs_ask_keys "$pid" "$tgt" || return
    _rs_ask_wait "$pid" 1; case $? in
        0) _rs_ask_closed "$pid" "$tgt"; return ;;                                  # closed for real: its transcript says so
        5) _rs_ask_submit "$pid" "$tgt" || return; _rs_ask_closed "$pid" "$tgt"; return ;;   # the review page: a multiSelect always, a single-select after all
    esac
    if (( RS_ASK_MULTI )); then RS_REASON="Enter pressed on Submit, but pid $pid shows no review page — Enter NOT repeated"
    else RS_REASON="Enter pressed on $RS_ANSWER_PICKED, but pid $pid still shows the question after ${RS_ANSWER_GONE_WAIT:-15} s — Enter NOT repeated"; fi
    return 4
}
