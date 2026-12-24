#!/usr/bin/env bash
# lib-afd-console.sh — an answer typed at the console, or sent by AFOS, while this session's AskUserQuestion
# relay waits for a Telegram reply (CFG-1363). The user, 2026-12-08: "answers coming in on afos or console should
# unblock afk waiting question if possible and propose afk off to user".
#
# What actually happens (cfg transcript 2565c65d, 2026-12-08 12:08-12:09Z): afd-relay.sh blocks the question in
# PreToolUse, so no picker is on screen — the tool has not started. A line typed at the input box meanwhile is
# QUEUED as a mid-turn message (queue-operation enqueue at the keystroke); its UserPromptSubmit hooks fire AT ONCE
# (context-budget.sh 70 ms after the keystroke, afk-deactivate.sh 260 ms after `afk off` — which is how that
# `afk off` released the relay), and the text is absorbed into the running turn later as "<system-reminder>The
# user sent a new message while you were working: …" (queue-operation remove, reason absorbed_mid_turn), never
# as a turn of its own. So the prompt hook is the one hook that sees the line while the relay waits, and hands
# it over through files:
#   $AFD_MSG_DIR/.console/<sid>          slot, the relay's while it waits: "<relay pid> <question id> <project> [mode]" — mode
#                                        afk (the Telegram relay) or afos (afd-ask.sh holding the question for AFOS, CFG-1395:
#                                        the question id is then "afos", and the note names AFOS, not Telegram)
#   $AFD_MSG_DIR/.console/<sid>.answer   the typed line, written by afk-deactivate.sh §1e, taken by the relay loop
#   $AFD_MSG_DIR/.console/.proposed      the afk-off proposal was made in this AFK stint (newer than ~/.afd-afk)
# AFOS types through remote-session.sh, whose dialog gate refuses while the transcript holds an unanswered
# AskUserQuestion — unless the slot says the AFK relay holds it (rs_afk_relay_holds, remote-session-submit-lib.sh).
# A whole-message quick command (afk off, dnd, care …, loop …, re-ask, cls, end, lsd, lrn, show care) is never the answer;
# a harness-delivered turn is excluded by the caller (hook_prompt_is_synthetic). The first line typed while the
# relay waits wins; the relay maps it exactly like a Telegram reply (afd_ask_map), records it as "answered via
# console" with the text as typed (lib-afd-asked.sh) — which a late Telegram reply to the question consults
# (Q-1363-LATE: one line back, dropped; lib-afd-msg.sh) — and tells the model, once per AFK stint, to propose
# afk off (never to switch it off: only the user's own `afk off` does, CFG-770).
#
# CFG-1406 (2026-12-09): while the question is HELD for AFOS (a live $AFD_MSG_DIR/.ask/<sid>.json, afd-ask.sh) the typed
# line is NOT this free-text hand-off — three of the user's console MESSAGES became answers that way in the joint live
# test, with no picker on screen to tell him a question waited. The line goes to lib-afd-askslot.sh's console rule
# instead (afd_askslot_console: an option number or exact label answers, numbers with spaces or commas tick a
# multiSelect, one line per question of a round, ANY other line closes the question as "Chat about this" and stays his
# message) and the model is told CONSOLE_ANSWER or CONSOLE_CHAT accordingly. Without a hold (the Telegram relay alone
# waits, or the hold switch is off) everything above is unchanged.
#
# Sourced by afd-relay.sh (open / take / context / close via afd_ask_cleanup) and afk-deactivate.sh (offer).
# Pure bash, except a held question's console line (lib-afd-askslot.sh, python3); every function is a no-op without a
# session id.

[[ "${_LIB_AFD_CONSOLE_LOADED:-}" == "true" ]] && return 0
_LIB_AFD_CONSOLE_LOADED="true"
_AFD_CONSOLE_LIBDIR="$(dirname "${BASH_SOURCE[0]}")"

_afd_console_dir() { echo "${AFD_MSG_DIR:-$HOME/.afd-msgs}/.console"; }

# _afd_console_write <file> <content> — atomic (dot-prefixed temp file, then rename): never seen half-written.
_afd_console_write() {
    local tmp; tmp="$(dirname "$1")/.$(basename "$1").tmp.$$"
    printf '%s\n' "$2" > "$tmp" 2>/dev/null && mv -f "$tmp" "$1" 2>/dev/null
}

# afd_console_open <sid> <question id> <project> [afk|afos] — the relay, once its question is on Telegram (afk, the
# default), or afd-ask.sh holding it for AFOS (afos, CFG-1395).
afd_console_open() {
    [[ -n "${1:-}" && -n "${2:-}" ]] || return 0
    mkdir -p "$(_afd_console_dir)" 2>/dev/null || return 0
    rm -f "$(_afd_console_dir)/$1.answer"          # a dead relay's leftover is never this question's answer
    _afd_console_write "$(_afd_console_dir)/$1" "$$ $2 ${3:-} ${4:-afk}"
    return 0
}

# afd_console_close <sid> — EXIT: drop the slot while it is still this relay's, and any untaken hand-off.
afd_console_close() {
    local s; s="$(_afd_console_dir)/${1:-}"
    [[ -n "${1:-}" && -f "$s" ]] || return 0
    [[ "$(cut -d' ' -f1 "$s" 2>/dev/null)" == "$$" ]] && rm -f "$s" "$s.answer"
    return 0
}

# afd_console_live <sid> — 0, printing "<pid> <question id> <project>", while the relay holding the slot is
# alive; a dead relay's slot (SIGKILL skips its EXIT trap) and its hand-off are removed here. Pure bash.
afd_console_live() {
    local s pid rest
    s="$(_afd_console_dir)/${1:-}"
    [[ -n "${1:-}" && -f "$s" ]] || return 1
    read -r pid rest < "$s" || return 1
    if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then echo "$pid $rest"; return 0; fi
    rm -f "$s" "$s.answer"
    return 1
}

# afd_console_is_command <text> — a whole-message quick command: the prompt hook's own verbs and the session's — and AFOS's
# wake word (CFG-1746: the one word remote-session-nudge.sh types into an idle session, AFOS_WAKE_WORD, default `afos`, as
# afos-lines.sh reads it), which is AFOS's and never his answer or his message: typed into a session that holds a question
# after all (a stale record, a race), it must not close it.
afd_console_is_command() {
    local t w; t=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/^[[:space:]]+//; s/[[:space:]!.]+$//')
    w="${AFOS_WAKE_WORD:-afos}"; [[ "$w" =~ ^[A-Za-z0-9_-]{1,32}$ ]] || w=afos
    [[ "$t" == "$(printf '%s' "$w" | tr '[:upper:]' '[:lower:]')" ]] && return 0
    [[ "$t" =~ ^(afk([[:space:]]+(on|off))?|dnd([[:space:]]+(on|off))?|care([[:space:]].*)?|loop([[:space:]].*)?|re-ask|cls|end|lsd|lrn|show[[:space:]]+care)$ ]]   # show care: CFG-1589
}

# afd_console_offer <sid> <prompt> — afk-deactivate.sh §1e: hand a typed line to this session's waiting relay.
# Prints the note for the model and returns 0 when it did; 1 when no live relay of this session waits, the
# line is empty or a command, or an earlier line already waits to be taken (the first one wins). A question HELD
# for AFOS (CFG-1406) takes the line through afd_askslot_console instead — see the header.
afd_console_offer() {
    local live q a mode r k n
    live=$(afd_console_live "${1:-}") || return 1
    [[ -n "${2//[[:space:]]/}" ]] || return 1
    afd_console_is_command "$2" && return 1
    read -r _ q _ mode <<< "$live"
    if [[ -f "${AFD_MSG_DIR:-$HOME/.afd-msgs}/.ask/$1.json" ]] \
       && { declare -F afd_askslot_console >/dev/null || source "$_AFD_CONSOLE_LIBDIR/lib-afd-askslot.sh" 2>/dev/null; } \
       && declare -F afd_askslot_console >/dev/null && afd_askslot_live "$1" >/dev/null; then
        r=$(afd_askslot_console "$1" "$2") || return 1
        case "$r" in
            answered) echo "CONSOLE_ANSWER: this line is an option of your waiting AskUserQuestion, which AFOS holds for its question card, and was handed to it as the answer; the tool result carries it — do not act on this line a second time." ;;
            partial*) read -r _ k n <<< "$r"
                      echo "CONSOLE_ANSWER: this line answered question $k of $n of your waiting AskUserQuestion, which AFOS holds for its question card; the round is sent once every question has its number — do not act on this line a second time." ;;
            chat)     echo "CONSOLE_CHAT: this line is not an option number or label of your waiting AskUserQuestion (held for AFOS, no picker on screen), so the question was closed like 'Chat about this' and this line is the user's message: answer it, then ask the question again." ;;
            *) return 1 ;;
        esac
        return 0
    fi
    a="$(_afd_console_dir)/$1.answer"
    [[ -e "$a" ]] && return 1
    _afd_console_write "$a" "$2" || return 1
    if [[ "${mode:-afk}" == afos ]]; then   # CFG-1395: the question is held for AFOS, not on Telegram
        echo "CONSOLE_ANSWER: this line was handed to your waiting AskUserQuestion, which AFOS holds for its question card, as its answer; the tool result carries it — do not act on this line a second time."
    else
        echo "CONSOLE_ANSWER #$q: this line was handed to the AFK question #$q that was waiting for a Telegram answer, as its answer; the tool result carries it — do not act on this line a second time."
    fi
}

# afd_console_take <sid> — the relay's wait loop: 0 with ANSWER (the line as typed), ANSWER_HOW=console.
afd_console_take() {
    local a; a="$(_afd_console_dir)/${1:-}.answer"
    [[ -n "${1:-}" && -f "$a" ]] || return 1
    ANSWER=$(cat "$a" 2>/dev/null); rm -f "$a"
    [[ -n "$ANSWER" ]] || return 1
    ANSWER_HOW=console; ANSWER_ID=""; ANSWER_NOTE=""; ANSWER_FROM=""
    return 0
}

# afd_console_context — what the model is told with a console answer (afd_ask_map's additionalContext): the
# same text may also reach it as a mid-turn message, and — once per AFK stint (order part 2) — propose afk off.
# "Once": .proposed is touched here and counts until ~/.afd-afk is newer (AFK switched on again). With AFK off
# (afd-ask.sh holding the question for AFOS, CFG-1395) there is nothing to propose.
afd_console_context() {
    local p ctx
    p="$(_afd_console_dir)/.proposed"
    if [[ ! -f "$HOME/.afd-afk" ]]; then
        echo "The user answered this question by typing at this console while AFOS held it for its question card; the same text may also reach you as a mid-turn message — it is this answer, do not act on it twice."
        return 0
    fi
    ctx="The user answered this question at the console (keyboard or AFOS) while AFK is on; the same text may also reach you as a mid-turn message — it is this answer, do not act on it twice."
    if [[ ! -f "$p" || "$HOME/.afd-afk" -nt "$p" ]]; then
        mkdir -p "$(_afd_console_dir)" 2>/dev/null; touch "$p" 2>/dev/null
        ctx="$ctx He is evidently back: propose afk off to him in one short line of your reply — do not switch it off yourself; only his own typed afk off does."
    fi
    echo "$ctx"
}
