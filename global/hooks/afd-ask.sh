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
#                                minute, CFG-1392; a closing page beacons "gone" and the file goes at once).
#                                CFG-1503 (2026-12-13, the lockout — docs/research/rca-cfg1503-afos-question-lockout-
#                                2026-12-13.md): a HELD question is NEVER released to Claude Code's own box. Claude Code
#                                pauses its whole UI while a PreToolUse hook runs, so a box "released" mid-hold is never
#                                drawn, and AFOS, its slot gone, could only type into a console that showed nothing. AFOS
#                                gone mid-wait (a page reload's beacon, no page for the window) is "no viewer": the hold
#                                goes on, and only after AFD_AFOS_GRACE s (default 600) without any AFOS page — or at
#                                AFD_AFOS_HOLD s (default 3600, under the 3720 s hook timeout in settings.json) — does the
#                                hook end, with exit 2 and "ask it again": the fresh call is held again (AFOS back) or, AFOS
#                                still gone, goes to the built-in box at once, where it IS drawn. Never exit 0 without an answer.
#   AFK on                     → Telegram as before (afd notify, the answer handshake of lib-afd-ask.sh, the record of
#                                lib-afd-asked.sh), AND the AFOS slot when AFOS is running: the first answer wins.
#   neither                    → exit 0: Claude Code's own question box.
# An answer goes back as `allow` + updatedInput.answers (CFG-773), mapped as Claude Code's own picker maps it; Decline and
# "Chat about this" from the AFOS card are a `deny` worded as Claude Code words its own Esc / "Chat about this".
#   CFG-1406 (2026-12-09, the live test ate three console MESSAGES as answers): while held, a console line answers only as
#   an option number or exact label (numbers with spaces or commas on a multiSelect; one line per question of a round, sent
#   with the last) — any other line closes the question as "Chat about this" and reaches the session as his message
#   (lib-afd-askslot.sh afd_askslot_console via lib-afd-console.sh). With the switch off, nothing of this. (CFG-1406's
#   "print it first" send-back is gone since CFG-1503: the console can show nothing while held; the card is the display.)
#   CFG-1500 / CFG-1572: every answer this hook delivers — Telegram, the AFOS card, a console line; mapped onto the round or
#   handed over whole as the block reason — is appended to the consent record (lib-agent-gate.sh `record`, the line consent-
#   record.sh writes from PostToolUse, which never fires for a hook-answered call) with its source and the AFD question id, so
#   `MG-OK: <Q-ID>` can cite an AFK answer; an unsplit reply is unmapped and unlocks nothing until asked again alone. Not
#   recorded: chat, a timeout; a decline IS ("declined", unmapped — CFG-1784: it closes the question for a later bare number).
#   Only what the wait loop took from AFD or a slot this hook opened is recorded, never the tool input's text (_consent_record). CFG-1784: a "Question ID: <header>" line per question in the text; the input is saved ONCE beside the record.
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
source "$HD/lib-ask-game.sh" 2>/dev/null && declare -F ask_game_refuse >/dev/null && ask_game_refuse "$INPUT" && { echo "$ASK_GAME_TEXT" >&2; exit 2; }  # CFG-1663 game gate

# CFG-1573: run parked-header-check.sh BEFORE any relay/slot/notification. The two hooks ran in
# parallel (one settings.json entry), so the relay showed the question while the check refused it
# — the owner's answers were lost. Any exit-2 refusal blocks here; any other result continues.
if [[ -f "$HD/parked-header-check.sh" ]]; then
    _phc_rc=0; _phc_err=$(printf '%s' "$INPUT" | bash "$HD/parked-header-check.sh" 2>&1 >/dev/null) || _phc_rc=$?
    if (( _phc_rc == 2 )); then echo "$_phc_err" >&2; exit 2; fi
fi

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
# The settings.json hook timeout (3720) must never fire first: a killed hook fails OPEN.
WAIT=2700; SPAN="45 min"
declare -F afd_asked_wait >/dev/null && { afd_asked_wait; WAIT=$ASK_WAIT; SPAN=$(afd_asked_span "$WAIT"); }
HOLD="${AFD_AFOS_HOLD:-3600}"; [[ "$HOLD" =~ ^[0-9]+$ ]] || HOLD=3600
GRACE="${AFD_AFOS_GRACE:-600}"; [[ "$GRACE" =~ ^[0-9]+$ ]] || GRACE=600   # CFG-1503: how long a hold outlives its last AFOS page
T0=$(date +%s)   # CFG-1503 risk review: every AFOS hold ends by T0 + HOLD, so AFK wait + hold never reaches the 3720 s kill
NOTIF_ID=""; MARKER=""
# _consent_record <source> <decision json> [delivered text] — CFG-1500 / CFG-1572: the answers of an allow decision — or,
# when afd_ask_map could not split the delivered text onto the round (the block-reason delivery at the end), that text
# against every question of the round — into the consent record, in consent-record.sh's line (lib-agent-gate.sh `record`,
# fed a PostToolUse-shaped payload: PostToolUse never fires for a call this hook answered itself) with the source (telegram,
# console, afos) and the AFD id of the question (#NOTIF_ID, m<id> of a queued line). The delivery proof is what reaches
# $2 / $3: the poll of #NOTIF_ID, a queued Telegram line, a slot file this hook opened — the tool input supplies the
# questions and headers alone, so no text the model writes becomes a line.
_consent_record() {
    declare -F agent_gate_py >/dev/null || source "$HD/lib-agent-gate.sh" 2>/dev/null || return 0
    declare -F agent_gate_py >/dev/null || return 0
    local ref=""; [[ -n "$NOTIF_ID" ]] && ref="#$NOTIF_ID"; [[ -n "${ANSWER_ID:-}" ]] && ref="${ref:+$ref }m$ANSWER_ID"
    printf '%s' "$INPUT" | SRC="$1" DECISION="$2" TEXT="${3:-}" REF="$ref" _python3 -I -c '
import json, os, sys
d = json.load(sys.stdin)
t = d.get("tool_input") or {}
qs = [q for q in t.get("questions") or [] if isinstance(q, dict) and q.get("question")]
try:
    a = ((json.loads(os.environ["DECISION"]).get("hookSpecificOutput") or {}).get("updatedInput") or {}).get("answers")
except (ValueError, AttributeError):
    a = None
mapped = True
if not isinstance(a, dict) or not a:   # unsplit: verbatim under every header, marked — it unlocks no MG-OK (lib-agent-gate.sh consent_ids)
    text = os.environ["TEXT"].strip()
    a, mapped = ({q["question"]: text for q in qs} if text else None), False
if not a:
    sys.exit(1)
print(json.dumps({"tool_name": "AskUserQuestion", "session_id": d.get("session_id", ""), "cwd": d.get("cwd", ""), "tool_input": t,
                  "tool_response": {"questions": qs, "answers": a}, "answer_mapped": mapped,
                  "answer_source": os.environ["SRC"], "answer_ref": os.environ["REF"]}))' 2>/dev/null | agent_gate_py record 2>/dev/null   # cwd: CFG-1809 (b) MED-1
    return 0
}
# _asked_end <outcome> [told] [via] [answer] — the record (only a Telegram question has one); via + answer for an answered question
_asked_end() { [[ -n "$NOTIF_ID" ]] && declare -F afd_asked_end >/dev/null && afd_asked_end "$NOTIF_ID" "$1" "$ASK_SID" "${2:-}" "${3:-}" "${4:-}"; return 0; }
QUESTION=$(afd_ask_question_text "$INPUT")   # questions[] with numbered options, as the Telegram message shows them
MSG_DIR="${AFD_MSG_DIR:-$HOME/.afd-msgs}"

# ── Telegram (AFK) ──────────────────────────────────────────────────────────
if (( TG )); then
    echo "AFK mode: routing question to Telegram..." >&2
    TAG="$ME"; declare -F afd_short_name >/dev/null && TAG=$(afd_short_name "$ME")
    if [[ -n "$TAG" ]]; then HOW="reply to this message, or start with @$TAG or #<its number>, while more than one question is open"; else HOW="reply to this message or start with #<its number> while more than one question is open; no @tag routes to this project"; fi   # CFG-1782: free text binds only while this is the one open question fleet-wide
    { declare -F afd_ask_telegram_text >/dev/null || source "$HD/lib-afd-late-bind.sh" 2>/dev/null; } && declare -F afd_ask_telegram_text >/dev/null || { echo "AFK mode active but lib-afd-late-bind.sh (the question text a late answer is bound against, CFG-1784) cannot load next to afd-ask.sh; the question was NOT sent. Ask in the console." >&2; exit 2; }
    MSG=$(afd_ask_telegram_text "$ME" "$QUESTION" "$HOW" "$SPAN")   # CFG-1784: the server's copy of this text is what a late answer is bound against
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
(( TG )) && declare -F afd_asked_begin >/dev/null && { afd_asked_begin "$NOTIF_ID" "$ME" "$ASK_SID" "$CC_PID" "$WAIT" "$QUESTION"; afd_asked_save_input "$NOTIF_ID" "$INPUT"; }   # +input: CFG-1688
if (( TG )); then DEADLINE=$(( $(date +%s) + WAIT )); else DEADLINE=$(( T0 + HOLD )); fi
ANSWER=""; ANSWER_ID=""; ANSWER_HOW=""; SLOT=""; GONE_AT=""
(( TG )) && declare -F afd_ask_begin >/dev/null && afd_ask_begin

# _ask_again <what happened> — CFG-1503: AFOS alone held the question and no page came back within the grace, or the hold ran
# out. NEVER exit 0 (a release to Claude Code's own box: its UI is paused while this hook runs, the box would not be drawn —
# the 2026-12-13 lockout). Exit 2 with the reason: the session asks again, and that fresh call is held again or drawn at once.
_ask_again() {
    echo "$1 — ask it again now, unchanged. This is not an answer and not a decline." >&2
    exit 2
}
# _ask_take — a console line (CFG-1363, afk-deactivate.sh §1e) or the AFOS card's answer (CFG-1395; one that does not fit is dropped with a note, the hold goes on): 0 with ANSWER or SLOT set
_ask_take() {
    declare -F afd_console_take >/dev/null && afd_console_take "$ASK_SID" && return 0
    (( AFOS )) && afd_askslot_take "$ASK_SID" || return 1
    [[ "$(afd_askslot_kind "$ASK_SLOT_ANSWER")" != answers ]] || afd_askslot_output "$INPUT" "$ASK_SLOT_ANSWER" >/dev/null || return 1
    SLOT="$ASK_SLOT_ANSWER"
}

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
            TG=0; MODE=afos; DEADLINE=$(( T0 + HOLD )); NOTIF_ID=""   # from the hook's start, never a fresh hour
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
            _asked_end declined; _consent_record telegram "" "declined"   # CFG-1784: a decline closes the question in the record (unmapped: it unlocks nothing)
            echo "The user declined to answer this question via Telegram (AFK). Do not ask again; continue without it." >&2
            exit 2
        elif [[ -n "$R" ]]; then
            ANSWER="$R"; break
        fi
    fi
    _ask_take && break
    if (( TG )) && declare -F afd_ask_step >/dev/null; then
        # The queue is peeked in place and the answer deleted by id (CFG-781): a kill between two steps leaves every line
        # inside some file, and older lines stay queued for the next prompt hook instead of being requeued every cycle.
        afd_route_messages "$ME" >/dev/null
        afd_ask_step && break
    fi
    # CFG-1503: AFOS gone (the page's pagehide beacon on a reload, no page for the window) is "no viewer", never a release —
    # the slot stays, the next page shows the card again. Only GRACE s without any AFOS page end the hold, with ask-again.
    if (( ! TG )); then
        if afd_afos_alive; then GONE_AT=""
        else
            [[ -n "$GONE_AT" ]] || GONE_AT=$(date +%s)
            (( $(date +%s) - GONE_AT >= GRACE )) && _ask_again "AFOS went away before the user saw this question (no AFOS page for $GRACE s after its heartbeat stopped): the user has not seen or answered it"
        fi
    fi
    if (( TG )); then afd_ask_nap _ask_take && break; else sleep "${AFD_ASK_POLL:-1}"; fi   # CFG-1814: the slot every AFD_ASK_POLL s under AFK too
done

# ── the outcome ─────────────────────────────────────────────────────────────
export ASK_AFK=$TG
if [[ -n "$SLOT" ]]; then   # the AFOS card, the driver, or a console line (CFG-1406): allow + answers, or a deny in Claude Code's words
    KIND=$(afd_askslot_kind "$SLOT"); VIA_SLOT=$(afd_askslot_via "$SLOT"); CTX=""
    [[ "$VIA_SLOT" == console ]] && declare -F afd_console_context >/dev/null && CTX=$(afd_console_context)
    case "$KIND" in   # CFG-1608: a chat line closed the question, it did not answer it — a later Telegram answer still counts
        decline) _asked_end declined "" "$VIA_SLOT" "declined"; _consent_record "$VIA_SLOT" "" "declined" ;;   # CFG-1784: the decline closes it in the record
        chat)    _asked_end chat "" "$VIA_SLOT" "$(afd_askslot_summary "$INPUT" "$SLOT")" ;;
        *)       _asked_end answered "" "$VIA_SLOT" "$(afd_askslot_summary "$INPUT" "$SLOT")" ;;
    esac
    if DECISION=$(CTX="$CTX" afd_askslot_output "$INPUT" "$SLOT"); then
        [[ "$KIND" == answers ]] && _consent_record "$VIA_SLOT" "$DECISION"   # CFG-1500 / CFG-1572
        printf '%s\n' "$DECISION"; exit 0
    fi
    echo "The user answered in AFOS, but the answer could not be mapped onto the question; ask again." >&2
    exit 2
fi
if [[ -z "$ANSWER" ]]; then
    (( TG )) || _ask_again "The question was held for AFOS for $HOLD s and not answered (the AFOS card may have shown it all along)"   # CFG-1503: never a release to the box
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
VIA="via Telegram"; CTX=""; SRC=telegram
[[ "$ANSWER_HOW" == console ]] && { VIA="at the console"; SRC=console; declare -F afd_console_context >/dev/null && CTX=$(afd_console_context); }
if declare -F afd_ask_map >/dev/null; then
    MAPPED=$(afd_ask_map "$INPUT" "$ANSWER" "${ANSWER_NOTE:-}" "$VIA" "$CTX") && [[ -n "$MAPPED" ]] && { _consent_record "$SRC" "$MAPPED"; printf '%s\n' "$MAPPED"; exit 0; }   # CFG-1500
fi
# Fallback: hand the answer to the model as the block reason (CFG-1039: with where it came from). CFG-1572: the tool never
# runs, so PostToolUse never records this answer — the delivered text goes into the consent record here, per question.
_consent_record "$SRC" "" "$ANSWER"
AFK_LABEL=""; (( TG )) && AFK_LABEL=" (AFK)"
echo "The user answered $VIA$AFK_LABEL${ANSWER_NOTE:+, $ANSWER_NOTE}: \"$ANSWER\" — treat this as the user's answer to your question and continue; do not ask it again.${CTX:+ $CTX}" >&2
exit 2
