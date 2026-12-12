#!/usr/bin/env bash
# afd-ask.sh — PreToolUse hook for AskUserQuestion: where a session's question goes (CFG-1395; the AFK relay of CFG-323/773,
# moved here from afd-relay.sh, which hands AskUserQuestion payloads over for an older settings.json).
#
#   DND on                     → parked, never asked (CFG-1035 / CFG-1257), exit 2 with lib-dnd.sh's text.
#   AFOS running, hold switch  → the question is HELD here and published for AFOS as data (lib-afd-askslot.sh: the exact
#   on (~/.config/afos/ask-hold)
#                                tool input in $AFD_MSG_DIR/.ask/<sid>.json), while a line typed at this session's console
#                                answers it too (lib-afd-console.sh, CFG-1363 — now with AFK off as well). The owner 2026-12-09,
#                                Q-ASK-CHANNEL: "Yes, hand them to AFOS … No pretend key presses: long questions, several
#                                questions, free text and decline all work. In the session's own window: no ↑/↓ box, you can
#                                type the number or text there." AFOS is running while its heartbeat file exists and a page
#                                polled or heartbeated its server within AFD_AFOS_WINDOW s (150: a hidden page beats once a
#                                minute, CFG-1392; a closing page beacons "gone" and the file goes at once); when it stops
#                                mid-wait the question is RELEASED to Claude Code's built-in box (allow, no answer), as it is
#                                after AFD_AFOS_HOLD s (default 3600, under the 3720 s hook timeout in settings.json: a
#                                killed hook fails open the same way, without this note).
#   AFK on                     → Telegram as before (afd notify, the answer handshake of lib-afd-ask.sh, the record of
#                                lib-afd-asked.sh), AND the AFOS slot when AFOS is running: the first answer wins.
#   neither                    → exit 0: Claude Code's own question box.
# An answer goes back as `allow` + updatedInput.answers (CFG-773), mapped as Claude Code's own picker maps it; Decline and
# "Chat about this" from the AFOS card are a `deny` worded as Claude Code words its own Esc / "Chat about this".
#   CFG-1406 (2026-12-09, the live test ate three console MESSAGES as answers): while held, a console line answers only as
#   an option number or exact label (numbers with spaces or commas on a multiSelect; one line per question of a round, sent
#   with the last) — any other line closes the question as "Chat about this" and reaches the session as his message
#   (lib-afd-askslot.sh afd_askslot_console via lib-afd-console.sh); and because a held question draws no picker, a question
#   not yet printed at the console is sent back ONCE (deny: print it and its numbered options as plain text, call again
#   unchanged), the retry being held (afd_askslot_printed, AFD_ASK_PRINT_WINDOW). With the switch off, nothing of this.
# Protocol: exit 0 with empty stdout = allow (the built-in box); exit 0 with a JSON decision; exit 2 with stderr = block.

# _python3 (lib-portable.sh, CFG-1087): on native Windows a bare python3 can be the Microsoft Store
# stub; everywhere else it is python3, unchanged. Fallback for a hooks dir without the lib.
source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

INPUT="${AFD_ASK_INPUT:-}"; [[ -n "$INPUT" ]] || INPUT=$(cat)
HD="${BASH_SOURCE[0]%/*}"; [[ "$HD" == "${BASH_SOURCE[0]}" ]] && HD=.
[[ "$INPUT" == *'"tool_name":"AskUserQuestion"'* || "$INPUT" == *'"tool_name": "AskUserQuestion"'* ]] || exit 0

# CFG-1035 / CFG-1257: under DND — AFK or not — the question is neither asked nor defaulted: it is PARKED
# (lib-dnd.sh's text; a short fallback without the lib). Only when you cannot work at all: afd notify --critical.
DND_MARKER="$HOME/.afd-dnd"
DND_ASK="DND is on: do not ask now and take no default. Write this question into your handover under '## Parked decisions' as one bullet starting with a stable ID (Q-<PROJECT>-<n>; the whole ID is the AskUserQuestion header when asked), park the work that depends on it and go on with your next item; the user's first message that is not a quick command ends DND."
source "$HD/lib-dnd.sh" 2>/dev/null && declare -F dnd_park_text >/dev/null && { dnd_park_text; DND_ASK="$DND_PARK_TEXT"; }
if [[ -f "$DND_MARKER" ]]; then echo "$DND_ASK" >&2; exit 2; fi

AFK_MARKER="$HOME/.afd-afk"
TG=0; [[ -f "$AFK_MARKER" ]] && TG=1
# The hold switch, DEFAULT OFF: ~/.config/afos/ask-hold (or AFD_ASK_HOLD=1 for tests). Off = exactly the behaviour before
# CFG-1395 — the built-in box, the AFK Telegram relay, a console line as the AFK answer (CFG-1363) — because a held question
# shows no picker: a reader that finds questions by the session record's status 'waiting' and `remote-session.sh <pid>
# dialog` (e.g. a voice assistant's waiting-question reader) must learn the slot first. Switch it on once every such reader reads `.ask/<sid>.json`.
AFOS=0
if [[ -f "$HOME/.config/afos/ask-hold" || "${AFD_ASK_HOLD:-}" == 1 ]]; then
    source "$HD/lib-afd-askslot.sh" 2>/dev/null && declare -F afd_afos_alive >/dev/null && afd_afos_alive && AFOS=1
fi
(( TG || AFOS )) || exit 0

AFD_CLI="${HOME}/.local/bin/afd"
# lib-afd-ask.sh (answer handshake + afd_ask_map, CFG-779/773) pulls in lib-afd-msg.sh and lib-afd-scan.sh. Without it a
# Telegram answer could never be read, so an AFK relay fails fast to the console instead of waiting an hour for nothing;
# a hold for AFOS alone cannot map a console line either, so it leaves the question to the built-in box.
source "$HD/lib-afd-ask.sh" 2>/dev/null || true
if ! declare -F afd_ask_step >/dev/null; then
    (( TG )) || exit 0
    echo "AFK mode active but lib-afd-ask.sh (the Telegram answer reader) cannot load next to afd-ask.sh; the question was NOT sent. Ask in the console." >&2
    exit 2
fi
if (( TG )) && [[ ! -x "$AFD_CLI" ]]; then
    (( AFOS )) && { echo "AFK is on but the afd CLI is not found: the question goes to AFOS and this console only." >&2; TG=0; } \
                || { echo "AFK mode active but afd CLI not found — cannot route question" >&2; exit 2; }
fi
# CFG-1034: the wait (15 min in a care shift, else 45) and the record of every relayed question and its outcome, which a
# Telegram `re-ask` reads (lib-afd-asked.sh). CFG-1363: a line typed at this session's console is the answer
# (afk-deactivate.sh §1e hands it over through lib-afd-console.sh).
source "$HD/lib-afd-asked.sh" 2>/dev/null || true
source "$HD/lib-afd-console.sh" 2>/dev/null || true
CWD=$(echo "$INPUT" | _python3 -I -c "import sys,json; print(json.load(sys.stdin).get('cwd',''))" 2>/dev/null)
ME=$(afd_project_of "${CWD:-$PWD}" 2>/dev/null || basename "${CWD:-$PWD}")
ASK_SID=""
[[ "$INPUT" =~ \"session_id\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]] && ASK_SID="${BASH_REMATCH[1]}"
MODE=afos; (( TG )) && MODE=afk
# CFG-1406 (Q-1406-PRINT): a held question draws no picker, so the console must show it before the hold — the session prints
# the question and its numbered options as plain text and calls again; the retry is held. One send-back per question
# (lib-afd-askslot.sh remembers the questions' hash per session for AFD_ASK_PRINT_WINDOW s), before any channel gets it.
if (( AFOS )) && declare -F afd_askslot_printed >/dev/null && ! afd_askslot_printed "$ASK_SID" "$INPUT"; then
    afd_askslot_print_deny; exit 0
fi
# The settings.json hook timeout (3720) must never fire first: a killed hook fails OPEN.
WAIT=2700; SPAN="45 min"
declare -F afd_asked_wait >/dev/null && { afd_asked_wait; WAIT=$ASK_WAIT; SPAN=$(afd_asked_span "$WAIT"); }
HOLD="${AFD_AFOS_HOLD:-3600}"; [[ "$HOLD" =~ ^[0-9]+$ ]] || HOLD=3600
NOTIF_ID=""; MARKER=""
# _asked_end <outcome> [told] [via] [answer] — the record (only a Telegram question has one); via + answer for an answered question
_asked_end() { [[ -n "$NOTIF_ID" ]] && declare -F afd_asked_end >/dev/null && afd_asked_end "$NOTIF_ID" "$1" "$ASK_SID" "${2:-}" "${3:-}" "${4:-}"; return 0; }
QUESTION=$(afd_ask_question_text "$INPUT")   # questions[] with numbered options, as the Telegram message shows them
MSG_DIR="${AFD_MSG_DIR:-$HOME/.afd-msgs}"

# ── Telegram (AFK) ──────────────────────────────────────────────────────────
if (( TG )); then
    echo "AFK mode: routing question to Telegram..." >&2
    NL=$'\n'
    TAG="$ME"; declare -F afd_short_name >/dev/null && TAG=$(afd_short_name "$ME")
    if [[ -n "$TAG" ]]; then HOW="start with @$TAG if more than one session is waiting"; else HOW="reply untagged; no @tag routes to this project"; fi
    MSG="[$ME] Question from Claude (AFK):${NL}${NL}${QUESTION}${NL}${NL}Reply with your answer as plain text ($HOW). Reply d to decline.${NL}I wait $SPAN, then go on with my own default; send re-ask to get the question back."
    RESULT=$("$AFD_CLI" notify all "$MSG" --channel telegram --type permission --priority high 2>&1)
    NOTIF_ID=$(echo "$RESULT" | grep -oE '#[0-9]+' | sed 's/^#//')
    if [[ -z "$NOTIF_ID" ]]; then
        # CFG-772: the server now answers 502 when Telegram rejects the message.
        if (( AFOS )); then
            echo "Failed to route question to Telegram (${RESULT:-no output}); the question goes to AFOS and this console only." >&2
            TG=0; MODE=afos
        else
            echo "Failed to route question to Telegram (${RESULT:-no output}). The user did NOT receive it; tell them in the console and ask again later." >&2
            exit 2
        fi
    else
        echo "Waiting for answer (#$NOTIF_ID)..." >&2
    fi
fi
# ── the slots: Telegram's waiting marker, the AFOS slot, the console slot ─────
# Marker = "<relay pid> <question id>" (+ "claimed <M> <C>" during an ask-back, lib-afd-ask.sh): other hooks tell a live
# relay from a dead one's leftover by the pid, and leave untagged lines to it. The EXIT trap removes it only while it is
# still ours (a second session of this project may have taken it over), drops any claim this relay holds, the console
# slot and the AFOS slot.
_cleanup() { afd_ask_cleanup; declare -F afd_askslot_close >/dev/null && afd_askslot_close "$ASK_SID"; return 0; }
if (( TG )); then
    MARKER="$MSG_DIR/.waiting/$ME"
    mkdir -p "$MSG_DIR/.waiting" 2>/dev/null
    afd_marker_write "$MARKER" "$$ $NOTIF_ID"
fi
trap '_cleanup' EXIT
(( AFOS )) && afd_askslot_open "$ASK_SID" "$INPUT" "$ME" "$MODE" "$NOTIF_ID"
declare -F afd_console_open >/dev/null && afd_console_open "$ASK_SID" "${NOTIF_ID:-afos}" "$ME" "$MODE"
# The Claude Code process this question belongs to: when it is gone (Esc, /exit, crash) nobody can receive the answer,
# so stop instead of eating the next reply.
CC_PID="${AFD_RELAY_PARENT_PID:-}"
[[ -z "$CC_PID" ]] && declare -F afd_claude_pid >/dev/null && CC_PID=$(afd_claude_pid)
(( TG )) && declare -F afd_asked_begin >/dev/null && afd_asked_begin "$NOTIF_ID" "$ME" "$ASK_SID" "$CC_PID" "$WAIT" "$QUESTION"
if (( TG )); then DEADLINE=$(( $(date +%s) + WAIT )); else DEADLINE=$(( $(date +%s) + HOLD )); fi
ANSWER=""; ANSWER_ID=""; ANSWER_HOW=""; SLOT=""
(( TG )) && declare -F afd_ask_begin >/dev/null && afd_ask_begin

# _release <why> — AFOS alone held the question and is gone, or the hold ran out: Claude Code's own box asks it now.
_release() { echo "The question was held for AFOS ($1); released to Claude Code's own question box." >&2; exit 0; }

# ── the wait: the first answer wins ─────────────────────────────────────────
while (( $(date +%s) < DEADLINE )); do
    if [[ -n "$CC_PID" ]] && ! kill -0 "$CC_PID" 2>/dev/null; then
        _asked_end gone
        echo "Claude Code is gone; the question was abandoned." >&2
        exit 2
    fi
    if (( TG )) && [[ ! -f "$AFK_MARKER" ]]; then   # CFG-772(b): the user back at the keyboard ('afk off') releases the wait at once
        if (( AFOS )) && afd_afos_alive; then         # … unless AFOS holds it: he is back, and the card is on his screen
            _asked_end afk-off
            echo "AFK was switched off while this question waited; AFOS holds it on." >&2
            TG=0; MODE=afos; DEADLINE=$(( $(date +%s) + HOLD )); NOTIF_ID=""
            [[ -n "$MARKER" ]] && rm -f "$MARKER"
            continue
        fi
        _asked_end afk-off
        echo "AFK was switched off while this question waited for a Telegram answer. The user is back at the console: ask the question again now." >&2
        exit 2
    fi
    if [[ -f "$DND_MARKER" ]]; then
        _asked_end dnd
        echo "DND was switched on while this question${NOTIF_ID:+ (#$NOTIF_ID)} waited. $DND_ASK" >&2
        exit 2
    fi
    if (( TG )); then
        R=$(timeout -k 2 15 "$AFD_CLI" poll "$NOTIF_ID" --timeout 1 2>/dev/null) || R=""
        if [[ "$R" == "denied" ]]; then
            _asked_end declined
            echo "The user declined to answer this question via Telegram (AFK). Do not ask again; continue without it." >&2
            exit 2
        elif [[ -n "$R" ]]; then
            ANSWER="$R"; break
        fi
    fi
    # CFG-1363: a line typed at this session's console (afk-deactivate.sh §1e) is the answer.
    if declare -F afd_console_take >/dev/null && afd_console_take "$ASK_SID"; then break; fi
    # CFG-1395: the AFOS card's answer. One that does not fit the question is dropped with a note; the hold goes on.
    if (( AFOS )) && afd_askslot_take "$ASK_SID"; then
        if [[ "$(afd_askslot_kind "$ASK_SLOT_ANSWER")" != answers ]] || afd_askslot_output "$INPUT" "$ASK_SLOT_ANSWER" >/dev/null; then
            SLOT="$ASK_SLOT_ANSWER"; break
        fi
    fi
    if (( TG )) && declare -F afd_ask_step >/dev/null; then
        # The queue is peeked in place and the answer deleted by id (CFG-781): a kill between two steps leaves every line
        # inside some file, and older lines stay queued for the next prompt hook instead of being requeued every cycle.
        afd_route_messages "$ME" >/dev/null
        afd_ask_step && break
    fi
    if (( ! TG )) && ! afd_afos_alive; then _release "the AFOS page is gone, or none polled for ${AFD_AFOS_WINDOW:-150} s"; fi
    if (( TG )); then sleep "${AFD_AFK_POLL_INTERVAL:-5}"; else sleep "${AFD_ASK_POLL:-1}"; fi
done

# ── the outcome ─────────────────────────────────────────────────────────────
export ASK_AFK=$TG
if [[ -n "$SLOT" ]]; then   # the AFOS card, the driver, or a console line (CFG-1406): allow + answers, or a deny in Claude Code's words
    KIND=$(afd_askslot_kind "$SLOT"); VIA_SLOT=$(afd_askslot_via "$SLOT"); CTX=""
    [[ "$VIA_SLOT" == console ]] && declare -F afd_console_context >/dev/null && CTX=$(afd_console_context)
    if [[ "$KIND" == decline ]]; then _asked_end declined "" "$VIA_SLOT" "declined"; else _asked_end answered "" "$VIA_SLOT" "$(afd_askslot_summary "$INPUT" "$SLOT")"; fi
    CTX="$CTX" afd_askslot_output "$INPUT" "$SLOT" && exit 0
    echo "The user answered in AFOS, but the answer could not be mapped onto the question; ask again." >&2
    exit 2
fi
if [[ -z "$ANSWER" ]]; then
    (( TG )) || _release "no answer within $HOLD s"
    afd_ask_timeout_text "$NOTIF_ID" "$ME" "$SPAN"   # TOLD: take a default, or park it when looping (CFG-1257)
    _asked_end timeout "$TOLD"
    echo "$TOLD" >&2
    exit 2
fi
_asked_end answered "" "$ANSWER_HOW" "$ANSWER"
# CFG-779, design point 2: after a confirmed or redirected answer the session tells Telegram "[proj] working on #M".
(( TG )) && declare -F afd_ask_confirm >/dev/null && afd_ask_confirm
# CFG-773: answer the tool itself — updatedInput.answers + allow — so CC shows the user's answer instead of
# "PreToolUse hook error" (afd_ask_map). Unmappable → the block-reason delivery below, which works on every CC version.
# CFG-1363: a console answer says so, and under AFK carries the afk-off proposal once per stint (afd_console_context).
VIA="via Telegram"; CTX=""
[[ "$ANSWER_HOW" == console ]] && { VIA="at the console"; declare -F afd_console_context >/dev/null && CTX=$(afd_console_context); }
if declare -F afd_ask_map >/dev/null; then
    MAPPED=$(afd_ask_map "$INPUT" "$ANSWER" "${ANSWER_NOTE:-}" "$VIA" "$CTX") && [[ -n "$MAPPED" ]] && { printf '%s\n' "$MAPPED"; exit 0; }
fi
# Fallback: hand the answer to the model as the block reason (CFG-1039: with where it came from).
AFK_LABEL=""; (( TG )) && AFK_LABEL=" (AFK)"
echo "The user answered $VIA$AFK_LABEL${ANSWER_NOTE:+, $ANSWER_NOTE}: \"$ANSWER\" — treat this as the user's answer to your question and continue; do not ask it again.${CTX:+ $CTX}" >&2
exit 2
