#!/usr/bin/env bash
# afd-permission.sh — PermissionRequest hook: where a session's tool approval ("Do you want to proceed?") goes (CFG-1542 S4;
# closes the permission part of CFG-1523 — the 2026-12-17 sighting: a Z8 session's Bash prompt could not be answered from AFOS).
#
#   switch OFF (default)       → exit 0 at once, nothing else: the hold runs only while ~/.config/afos/perm-hold exists (or
#                                AFD_PERM_HOLD=1 for tests) — the ask-hold pattern; switch it on per machine once AFOS is current.
#   AskUserQuestion, ExitPlanMode → exit 0 at once: Claude Code raises a PermissionRequest for these too (measured 2026-12-17 on
#                                both binaries), but they are question pickers afd-ask.sh / the plan dialog own, never an
#                                Allow/Deny card. A second request while this session's slot is live → exit 0 too (the console
#                                dialog serves it; measured: Claude Code asks one at a time, so this is a guard, not a path).
#   AFOS running (lib-afd-askslot.sh's heartbeat; Claude Code's own console dialog is drawn while this hook runs, so nothing is
#                  ever hidden)
#                              → the request is HELD here as a slot of kind `permission` (lib-afd-permslot.sh:
#                                $AFD_MSG_DIR/.ask/<sid>.perm.json) for the AFOS card: Allow once / Deny (with words) / Always
#                                allow — the last only when the binary itself offered permission_suggestions (MG Q-1542-1).
#   AFK on (~/.afd-afk)        → Telegram like a question (MG Q-1542-3): y allows once, n or d denies, any other text denies
#                                with that text as the reason; no answer in time → DENY "ask the user later", never allow.
#   neither                    → exit 0 with no output: Claude Code's own console dialog (the hooks reference: silence is no
#                                decision). Under DND nothing goes to Telegram; an AFOS hold still happens. Telegram unreachable
#                                and no AFOS, or a slot that cannot be written and no Telegram: exit 0 too — the console dialog
#                                stands, nothing is denied at t=0.
#   held and nobody answers    → after AFD_AFOS_HOLD s (3600, under the 3720 s timeout in settings.json) DENY "retry when the
#                                user is back" (MG Q-1542-4); the hook never ends its hold early, never exits 0 mid-hold.
# Measured 2026-12-17 on 2.1.280 and 2.1.348 (plan S4 result): the console dialog is drawn WHILE the hook runs and a console
# answer KILLS the hook (the EXIT trap drops the slot); the hook's decision closes the dialog; exit 2 is NOT a decision (the
# dialog stays, so a deny is always the decision object); a timed-out hook is cancelled and the dialog stays. Protocol: exit 0
# + the decision JSON (allow [+ updatedPermissions] | deny + message); exit 0 + nothing = the console dialog alone.

source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

INPUT="${AFD_PERM_INPUT:-}"; [[ -n "$INPUT" ]] || INPUT=$(cat)
HD="${BASH_SOURCE[0]%/*}"; [[ "$HD" == "${BASH_SOURCE[0]}" ]] && HD=.
[[ "$INPUT" == *'"hook_event_name":"PermissionRequest"'* || "$INPUT" == *'"hook_event_name": "PermissionRequest"'* ]] || exit 0
[[ -f "$HOME/.config/afos/perm-hold" || "${AFD_PERM_HOLD:-}" == 1 ]] || exit 0   # the switch, default OFF
TOOL=""; [[ "$INPUT" =~ \"tool_name\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]] && TOOL="${BASH_REMATCH[1]}"
case "$TOOL" in AskUserQuestion|ExitPlanMode) exit 0 ;; esac   # question pickers, never a permission card (both binaries raise this event for them)

AFK_MARKER="$HOME/.afd-afk"; DND_MARKER="$HOME/.afd-dnd"
TG=0; [[ -f "$AFK_MARKER" && ! -f "$DND_MARKER" ]] && TG=1   # DND: no Telegram ping; AFOS may still hold it
AFOS=0
source "$HD/lib-afd-permslot.sh" 2>/dev/null && declare -F afd_afos_alive >/dev/null && afd_afos_alive && AFOS=1
(( TG || AFOS )) || exit 0
declare -F afd_permslot_open >/dev/null || exit 0   # no lib: the console dialog, as before
ASK_SID=""
[[ "$INPUT" =~ \"session_id\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]] && ASK_SID="${BASH_REMATCH[1]}"
[[ -n "$ASK_SID" ]] || ASK_SID="perm-$$"
afd_permslot_live "$ASK_SID" >/dev/null 2>&1 && exit 0   # another request of this session is held: its card first, this one's console dialog

AFD_CLI="${HOME}/.local/bin/afd"
source "$HD/lib-afd-ask.sh" 2>/dev/null || true   # the Telegram answer reader (afd_ask_step), lib-afd-msg.sh, lib-afd-scan.sh
if (( TG )) && { ! declare -F afd_ask_step >/dev/null || [[ ! -x "$AFD_CLI" ]]; }; then
    (( AFOS )) || exit 0   # nothing can carry the request: the console dialog
    echo "AFK is on but the Telegram relay is not available here: the permission request goes to AFOS only." >&2; TG=0
fi
source "$HD/lib-afd-asked.sh" 2>/dev/null || true
declare -F afd_project_of >/dev/null || afd_project_of() { basename "$1"; }
CWD=$(echo "$INPUT" | _python3 -I -c "import sys,json; print(json.load(sys.stdin).get('cwd',''))" 2>/dev/null)
ME=$(afd_project_of "${CWD:-$PWD}" 2>/dev/null || basename "${CWD:-$PWD}")
MODE=afos; (( TG )) && MODE=afk
WAIT=2700; SPAN="45 min"
declare -F afd_asked_wait >/dev/null && { afd_asked_wait; WAIT=$ASK_WAIT; SPAN=$(afd_asked_span "$WAIT"); }
HOLD="${AFD_AFOS_HOLD:-3600}"; [[ "$HOLD" =~ ^[0-9]+$ ]] || HOLD=3600
T0=$(date +%s)
NOTIF_ID=""; MARKER=""
SUMMARY=$(afd_permslot_summary "$INPUT"); [[ -n "$SUMMARY" ]] || SUMMARY="a tool call"
_asked_end() { [[ -n "$NOTIF_ID" ]] && declare -F afd_asked_end >/dev/null && afd_asked_end "$NOTIF_ID" "$1" "$ASK_SID" "${2:-}" "${3:-}" "${4:-}"; return 0; }
MSG_DIR="${AFD_MSG_DIR:-$HOME/.afd-msgs}"

# ── Telegram (AFK) ──────────────────────────────────────────────────────────
if (( TG )); then
    NL=$'\n'
    TAG="$ME"; declare -F afd_short_name >/dev/null && TAG=$(afd_short_name "$ME")
    # CFG-1782: free text binds only while this is the one open question fleet-wide; otherwise he must Reply or prefix
    if [[ -n "$TAG" ]]; then HOW="reply to this message, or start with @$TAG or #<its number>, while more than one question is open"; else HOW="reply to this message or start with #<its number> while more than one question is open; no @tag routes to this project"; fi
    MSG="[$ME] Permission request from Claude (AFK):${NL}${NL}${SUMMARY}${NL}${NL}Reply y to allow it once, n (or d) to deny, or any other text to deny with your words as the reason ($HOW).${NL}I wait $SPAN, then deny it and ask again when you are back."
    RESULT=$("$AFD_CLI" notify all "$MSG" --channel telegram --type permission --priority high 2>&1)
    NOTIF_ID=$(echo "$RESULT" | grep -oE '#[0-9]+' | sed 's/^#//')
    if [[ -z "$NOTIF_ID" ]]; then
        (( AFOS )) || exit 0   # nothing can carry it: the console dialog stands, nothing is denied at t=0
        echo "Failed to route the permission request to Telegram (${RESULT:-no output}); it goes to AFOS and this console only." >&2; TG=0; MODE=afos
    fi
fi
# ── the slots ───────────────────────────────────────────────────────────────
_cleanup() { declare -F afd_ask_cleanup >/dev/null && afd_ask_cleanup; afd_permslot_close "$ASK_SID"; return 0; }
if (( TG )); then
    MARKER="$MSG_DIR/.waiting/$ME"
    mkdir -p "$MSG_DIR/.waiting" 2>/dev/null
    declare -F afd_marker_write >/dev/null && afd_marker_write "$MARKER" "$$ $NOTIF_ID"
fi
trap '_cleanup' EXIT
if (( AFOS )) && ! afd_permslot_open "$ASK_SID" "$INPUT" "$ME" "$MODE" "$NOTIF_ID"; then
    (( TG )) || exit 0   # no slot could be written: no card to wait for — the console dialog stands
    echo "The permission slot for AFOS could not be written; the request goes to Telegram and this console only." >&2; AFOS=0
fi
CC_PID="${AFD_RELAY_PARENT_PID:-}"
[[ -z "$CC_PID" ]] && declare -F afd_claude_pid >/dev/null && CC_PID=$(afd_claude_pid)
(( TG )) && declare -F afd_asked_begin >/dev/null && afd_asked_begin "$NOTIF_ID" "$ME" "$ASK_SID" "$CC_PID" "$WAIT" "Permission: $SUMMARY"
if (( TG )); then DEADLINE=$(( T0 + WAIT )); else DEADLINE=$(( T0 + HOLD )); fi
ANSWER=""; ANSWER_HOW=""; SLOT=""
(( TG )) && declare -F afd_ask_begin >/dev/null && afd_ask_begin

# ── the wait: the first answer wins (a console answer kills this hook, measured) ──────────────────────────────────
while (( $(date +%s) < DEADLINE )); do
    if [[ -n "$CC_PID" ]] && ! kill -0 "$CC_PID" 2>/dev/null; then
        _asked_end gone; exit 0   # nobody receives a decision
    fi
    if (( TG )); then
        R=$(timeout -k 2 15 "$AFD_CLI" poll "$NOTIF_ID" --timeout 1 2>/dev/null) || R=""
        if [[ "$R" == "denied" ]]; then ANSWER="n"; ANSWER_HOW="telegram"; break
        elif [[ "$R" == "approved" ]]; then ANSWER="y"; ANSWER_HOW="telegram"; break
        elif [[ -n "$R" ]]; then ANSWER="$R"; ANSWER_HOW="telegram"; break; fi
    fi
    if (( AFOS )) && afd_permslot_take "$ASK_SID"; then
        if [[ -n "$(afd_permslot_kind "$PERM_SLOT_ANSWER")" ]]; then SLOT="$PERM_SLOT_ANSWER"; break; fi
        echo "AFOS permission answer dropped (unreadable); the hold goes on." >&2
    fi
    if (( TG )) && declare -F afd_ask_step >/dev/null; then
        afd_route_messages "$ME" >/dev/null
        afd_ask_step && { ANSWER_HOW="${ANSWER_HOW:-telegram}"; break; }
    fi
    if (( TG )); then sleep "${AFD_AFK_POLL_INTERVAL:-5}"; else sleep "${AFD_ASK_POLL:-1}"; fi
done

# ── the outcome: always a decision, never silence after a hold ─────────────────────────────────────────────────────
if [[ -n "$SLOT" ]]; then
    KIND=$(afd_permslot_kind "$SLOT")
    _asked_end "$([[ "$KIND" == allow ]] && echo answered || echo declined)" "" afos "$KIND"
    afd_permslot_output "$INPUT" "$SLOT" && exit 0
    afd_permslot_deny "The user's AFOS answer to this permission request could not be read: it is DENIED. Ask how to proceed."; exit 0
fi
if [[ -z "$ANSWER" ]]; then
    if (( TG )); then
        _asked_end timeout "denied: ask later"
        afd_permslot_deny "No answer via Telegram within $SPAN (AFK): this tool call is DENIED. Do not retry it now; note it and ask the user later, when they are back."
    else
        afd_permslot_deny "Nobody answered this permission request in AFOS within $(afd_asked_span "$HOLD"): this tool call is DENIED for now. Retry it when the user is back."
    fi
    exit 0
fi
# a Telegram answer: y = allow once, n/d = deny, anything else = deny with the words as the reason (MG Q-1542-3)
LOW=$(printf '%s' "$ANSWER" | tr '[:upper:]' '[:lower:]' | sed -E 's/^[[:space:]]+//; s/[[:space:]!.]+$//')
case "$LOW" in
    y|yes|ok|allow|approve|approved|1) _asked_end answered "" "$ANSWER_HOW" "allow"; afd_permslot_allow "$INPUT" ;;
    n|no|d|deny|denied|2) _asked_end declined "" "$ANSWER_HOW" "deny"
                          afd_permslot_deny "The user denied this tool call via Telegram (AFK): the call was NOT run. Do not retry the same call; ask how to proceed or go on without it." ;;
    *) _asked_end declined "" "$ANSWER_HOW" "deny: $ANSWER"
       afd_permslot_output "$INPUT" "$(printf '%s' "$ANSWER" | _python3 -I -c 'import json,sys; print(json.dumps({"kind": "deny", "text": sys.stdin.read(), "via": "telegram"}))')" ;;
esac
exit 0
