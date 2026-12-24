#!/usr/bin/env bash
# remote-session-nudge.sh — wake ONE idle Claude Code session with one short fixed word (CFG-1705 S4; the owner, Q-1705-REDESIGN).
#
# AFOS no longer types a chat line into a session: the line is a file in the session's outbox ($AFD_MSG_DIR/.lines/<session
# id>/, prototypes/aos-shell/aos/mailbox.py) and the session's own hooks deliver it (global/hooks/afos-lines.sh) — a busy
# session at its next tool step, an idle one at its next prompt. This script gives an idle session that prompt: the word
# (default `afos`) and Enter, TWO writes into its tmux pane and nothing else — typed only when the session's record says idle,
# no dialog and no question or permission held for the user is up, and its input box is empty (a draft of his is never typed
# over); anything else is exit 3 with the reason AT ONCE, and the line waits in the outbox (the AFOS tab says why). No clear,
# no key gap beyond RS_NUDGE_GAP, no transcript confirm: the acknowledgement is the hook's rename, which AFOS reads itself.
# (The 2026-12-23 16:33 line waited 63 s in the old path's 60-s dialog wait; this path has no wait at all.) His text is never
# typed here.
#   remote-session-nudge.sh <project|pid> --ordered "<the user's words>" [--word afos] [--self] [--caretaker <pid>]
# The typing gate (CFG-1028, rs_safety_check): --ordered carries his line as the order, as send did; a caretaker's shift passes
# too. Exit 0 woken; 2 usage or no such session; 3 not woken — stderr `remote-session: <reason>`, worded as remote-session.sh
# words its refusals, so fleet-session.sh passes it through unchanged.
# Env (tests): RS_NUDGE_WORD (default afos), RS_NUDGE_GAP (seconds between the word and Enter, default 0.3 — both writes are far
# under Claude Code's 64-byte one-token read, CFG-1006, so the prompt path's 1-s RS_KEY_GAP is not needed), AFD_MSG_DIR, and
# everything remote-session-lib.sh reads (RS_PROC, RS_CC_DIR, RS_TMUX, RS_GATE_LOG …).
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../../global/hooks/lib-portable.sh" 2>/dev/null && _is_native_windows && { echo "remote-session: Linux/WSL only for now (native Windows is CFG-1178)" >&2; exit 2; }
source "$SCRIPT_DIR/remote-session-lib.sh"
RS_NUDGE_WORD="${RS_NUDGE_WORD:-afos}"
RS_NUDGE_GAP="${RS_NUDGE_GAP:-0.3}"

# rs_nudge_held <pid> — 0 while a question or a tool permission is held for the user by a LIVE hook (the ask slot
# .ask/<sid>.json, the permission slot .ask/<sid>.perm.json — lib-afd-askslot.sh / lib-afd-permslot.sh write `pid` first on
# one line): the word would become the console answer. A dead hook's leftover holds nothing. Pure bash.
rs_nudge_held() {
    local sid f line
    sid=$(rs_session_field "$1" sessionId "$(rs_cc_dir_of "$1")" 2>/dev/null); [[ -n "$sid" ]] || return 1
    for f in "${AFD_MSG_DIR:-$HOME/.afd-msgs}/.ask/$sid.json" "${AFD_MSG_DIR:-$HOME/.afd-msgs}/.ask/$sid.perm.json"; do
        [[ -f "$f" ]] || continue
        { read -r line < "$f" || [[ -n "$line" ]]; } 2>/dev/null || continue
        [[ "$line" =~ \"pid\":[[:space:]]*([0-9]+) ]] && kill -0 "${BASH_REMATCH[1]}" 2>/dev/null && return 0
    done
    return 1
}

# rs_nudge <pid> [word] — 0 once the word and Enter went in (two writes); 3 + RS_REASON when nothing was typed: not idle, a
# dialog, a held question or permission, no tmux pane (the box cannot be seen), a box with text, a write that failed. Reads the
# record, the dialog guard, the slots and the pane ONCE each — never a poll, never a wait.
rs_nudge() {
    local pid="$1" word="${2:-$RS_NUDGE_WORD}" st t
    if rs_dialog_up "$pid"; then
        RS_REASON="not woken: pid $pid shows a dialog (${RS_DIALOG_EVIDENCE:-record status waiting}) — the line waits in its outbox"; return 3
    fi
    st=$(rs_session_field "$pid" status "$(rs_cc_dir_of "$pid")")
    if [[ "$st" != idle ]]; then
        RS_REASON="not woken: pid $pid is ${st:-without a session record} — only an idle session takes the wake word; a busy one reads its outbox at its next step"
        return 3
    fi
    if rs_nudge_held "$pid"; then
        RS_REASON="not woken: a question is held for the user in pid $pid — the line waits in its outbox for the answer"; return 3
    fi
    t=$(rs_input_target "$pid"); set -- "$pid" $t
    if [[ "$2" != tmux ]]; then
        RS_REASON="not woken: pid $pid has no tmux pane, so its input box cannot be seen — the line waits in its outbox for the session's next step"; return 3
    fi
    if ! rs_tmux_box_empty "$3"; then
        RS_REASON="not woken: pid $pid's input box is not empty — the line waits in its outbox until the box is clear"; return 3
    fi
    if ! rs_type_text "$pid" "$word" "$t"; then
        RS_REASON="not woken: the wake word could not be typed into pid $pid (rc $?) — the line waits in its outbox"; return 3
    fi
    sleep "$RS_NUDGE_GAP"
    if ! rs_press_enter "$pid" "$t"; then
        RS_REASON="the wake word was typed into pid $pid but Enter could not be delivered — press Enter there"; return 3
    fi
    return 0
}

[[ "${BASH_SOURCE[0]}" == "$0" ]] || return 0   # sourced for its functions (tests)

die() { echo "remote-session: $1" >&2; exit "${2:-2}"; }
USAGE="usage: remote-session-nudge.sh <project|pid> --ordered \"<the user's words>\" [--word afos] [--self] [--caretaker <pid>]"
TARGET="" ORDERED="" WORD="" SELF=0 CARETAKER=""
while (( $# )); do
    case "$1" in
        --ordered) ORDERED="${2:-}"; shift ;;
        --word) WORD="${2:-}"; shift ;;
        --self) SELF=1 ;;
        --caretaker) CARETAKER="${2:-}"; [[ "$CARETAKER" =~ ^[0-9]+$ ]] || die "--caretaker needs the caretaker's claude pid" 2; shift ;;
        -h|--help) sed -n '2,/^set -uo/{/^set -uo/d;s/^# \{0,1\}//;p}' "$0"; exit 0 ;;
        --*) die "unknown option '$1' — $USAGE" 2 ;;
        *) [[ -z "$TARGET" ]] || die "one target only (got '$TARGET' and '$1') — $USAGE" 2; TARGET="$1" ;;
    esac
    shift
done
[[ -n "$TARGET" ]] || die "$USAGE" 2
[[ -z "$WORD" || "$WORD" != *[[:space:][:cntrl:]]* ]] || die "--word takes ONE word without spaces or control characters" 2
WORD="${WORD:-$RS_NUDGE_WORD}"
caller=$(rs_caller_pid || echo ""); CALLER="${caller:-0}"; RS_GATE_WHAT=nudge
rs_resolve "$TARGET" >/dev/null || die "$RS_REASON" 2
PID="$RS_RESOLVED"
rs_safety_check "$PID" "$CALLER" "$SELF" "$ORDERED" "$CARETAKER" || die "$RS_REASON" 3   # incl. the typing gate (CFG-1028)
rs_nudge "$PID" "$WORD" || die "$RS_REASON" 3
echo "woke pid $PID with '$WORD' (2 writes, no clear)"
