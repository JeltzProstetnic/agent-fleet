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
# CFG-1736 / CFG-1752: the record's "idle" is not the only idle. "shell" (a background shell, Monitor or agent still runs after
# the turn) takes the word too. And Claude Code 2.1.348 says "busy" for the whole time a Workflow runs although the turn is over,
# the screen shows the empty `❯` under "✻ Waiting for 1 dynamic workflow to finish" and a typed line is taken as when idle
# (measured 2026-12-24 ~18:5x): that session is woken only when BOTH its transcript says the turn is over but for the Workflow
# call (lib-rs-turn.py) AND its screen shows that wait at an idle input box with no spinner hint (lib-rs-screen.py workflow); a
# session mid-turn — the model answering, another tool running — is never typed into, whatever its screen says.
#   remote-session-nudge.sh <project|pid> --ordered "<the user's words>" [--word afos] [--self] [--caretaker <pid>]
#   remote-session-nudge.sh <project|pid> --probe     read-only, no gate, nothing typed: print the status the wake acts on —
#                                                     idle | shell | workflow | busy | waiting | none — and exit 0 (2: no such
#                                                     session). AFOS asks this before it treats a busy record as idle (aos/turn.py).
#                                                     The status is the LAST line; for workflow (CFG-1756) the line before it is
#                                                     `wait <json>` — lib-rs-screen.py workflow's line 2 (name, phase, runtime)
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

# rs_nudge_screen <pid> [target…] — RS_NUDGE_SCREEN = the session's screen NOW: the resolved tmux pane when the caller has it
# (rs_input_target's answer), else rs_screen_text; 1 when nothing could be read. CFG-1765: the ONE read every check of a wake
# shares — the status read's (busy: the workflow wait), the box check's — re-read only right before the keys (L1).
RS_NUDGE_SCREEN=""
rs_nudge_screen() {
    if [[ "${2:-}" == tmux ]]; then RS_NUDGE_SCREEN=$("$RS_TMUX" capture-pane -p -t "$3" 2>/dev/null) || return 1
    else RS_NUDGE_SCREEN=$(rs_screen_text "$1" 2>/dev/null) || return 1; fi
    [[ -n "$RS_NUDGE_SCREEN" ]]
}
rs_nudge_workflow_shown() { printf '%s\n' "$RS_NUDGE_SCREEN" | python3 -I "${RS_SCREEN_PY:-$RS_LIB_DIR/lib-rs-screen.py}" workflow 2>/dev/null; }
rs_nudge_box_empty() { printf '%s\n' "$RS_NUDGE_SCREEN" | rs_box_empty_text; }

# rs_workflow_wait <pid> — 0 when pid's record says busy but Claude Code has handed its prompt back while a Workflow runs
# (CFG-1752): its screen shows "Waiting for N dynamic workflow(s) to finish" at an idle input box with no spinner hint
# (lib-rs-screen.py workflow) AND its transcript's turn is over but for the Workflow call (lib-rs-turn.py over). Either alone is
# never enough: the screen is what Claude Code draws, the transcript what the model has done — a turn in flight fails the second,
# a stale or foreign screen the first. 1 + RS_REASON otherwise. Two reads, no wait. RS_SCREEN_PY / RS_TURN_PY (tests) name the libs.
rs_workflow_wait() {
    local tr why seen
    RS_WORKFLOW_WAIT=""   # CFG-1756: the wait as lib-rs-screen.py reads it (its JSON line 2) — what --probe hands AFOS for the label
    if ! rs_nudge_screen "$1" || ! seen=$(rs_nudge_workflow_shown); then
        RS_REASON="its screen does not show Claude Code waiting for a workflow at an idle input box"; return 1
    fi
    RS_WORKFLOW_WAIT=$(sed -n '2{/^{.*}$/p}' <<<"$seen")
    tr=$(rs_transcript_of "$1" 2>/dev/null) || { RS_REASON="its transcript cannot be found"; return 1; }
    if ! why=$(python3 -I "${RS_TURN_PY:-$RS_LIB_DIR/lib-rs-turn.py}" over "$tr" 2>/dev/null); then
        RS_REASON="its transcript says the turn is not over (${why#*: })"; return 1
    fi
    return 0
}

# rs_nudge_status <pid> — RS_NUDGE_STATUS: the status the wake acts on — waiting (a dialog is up: rs_dialog_up, RS_DIALOG_EVIDENCE
# set), idle, shell (CFG-1736: a background job only), workflow (CFG-1752: busy by its record, the prompt handed back while a
# Workflow runs), busy, or "" without a record. Reads the record, the dialog guard and — for a busy record only — the screen and
# the transcript, once each.
rs_nudge_status() {
    RS_NUDGE_STATUS="" RS_NUDGE_SCREEN=""
    if rs_dialog_up "$1"; then RS_NUDGE_STATUS=waiting; return 0; fi
    RS_NUDGE_STATUS=$(rs_session_field "$1" status "$(rs_cc_dir_of "$1")")
    [[ "$RS_NUDGE_STATUS" == busy ]] && rs_workflow_wait "$1" && RS_NUDGE_STATUS=workflow
    return 0
}

# rs_nudge <pid> [word] — 0 once the word and Enter went in (two writes); 3 + RS_REASON when nothing was typed: not idle (idle,
# shell and the workflow wait are idle here), a dialog, a held question or permission, no tmux pane (the box cannot be seen), a box
# with text, a write that failed. Reads the record, the dialog guard, the slots and the pane ONCE each — the workflow case reads the
# pane once more right before the keys (L1) — never a poll, never a wait. CFG-1765: the pane read is shared — the status read's
# text (busy) serves the box check too; an idle record reads the pane once, for the box.
rs_nudge() {
    local pid="$1" word="${2:-$RS_NUDGE_WORD}" t
    rs_nudge_status "$pid"
    case "$RS_NUDGE_STATUS" in
        waiting) RS_REASON="not woken: pid $pid shows a dialog (${RS_DIALOG_EVIDENCE:-record status waiting}) — the line waits in its outbox"; return 3 ;;
        idle|shell|workflow) ;;
        *) RS_REASON="not woken: pid $pid is ${RS_NUDGE_STATUS:-without a session record} — only an idle session takes the wake word; a busy one reads its outbox at its next step"
           return 3 ;;
    esac
    if rs_nudge_held "$pid"; then
        RS_REASON="not woken: a question is held for the user in pid $pid — the line waits in its outbox for the answer"; return 3
    fi
    t=$(rs_input_target "$pid"); set -- "$pid" $t
    if [[ "$2" != tmux ]]; then
        RS_REASON="not woken: pid $pid has no tmux pane, so its input box cannot be seen — the line waits in its outbox for the session's next step"; return 3
    fi
    [[ -n "$RS_NUDGE_SCREEN" ]] || rs_nudge_screen "$@" || RS_NUDGE_SCREEN=""   # idle: the one read; busy: the status read's text
    if ! rs_nudge_box_empty; then
        RS_REASON="not woken: pid $pid's input box is not empty — the line waits in its outbox until the box is clear"; return 3
    fi
    # CFG-1752 L1: for the workflow case the screen is read ONCE MORE right before the keys — the wait line at an EMPTY box, no
    # spinner hint, no spinner timer — so a turn that began since the status read (a notification, his own line) is never typed into
    if [[ "$RS_NUDGE_STATUS" == workflow ]] && ! { rs_nudge_screen "$@" && rs_nudge_workflow_shown >/dev/null && rs_nudge_box_empty; }; then
        RS_REASON="not woken: pid $pid's screen no longer shows Claude Code waiting for a workflow at an idle box — a turn began; the line waits in its outbox for its next step"; return 3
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
USAGE="usage: remote-session-nudge.sh <project|pid> --ordered \"<the user's words>\" [--word afos] [--self] [--caretaker <pid>] | <project|pid> --probe"
TARGET="" ORDERED="" WORD="" SELF=0 CARETAKER="" PROBE=0
while (( $# )); do
    case "$1" in
        --ordered) ORDERED="${2:-}"; shift ;;
        --word) WORD="${2:-}"; shift ;;
        --self) SELF=1 ;;
        --probe) PROBE=1 ;;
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
if (( PROBE )); then   # CFG-1752: read-only — no gate, no key; CFG-1756: a workflow wait's JSON on the line before the status
    rs_nudge_status "$PID"
    [[ "$RS_NUDGE_STATUS" == workflow && -n "${RS_WORKFLOW_WAIT:-}" ]] && echo "wait $RS_WORKFLOW_WAIT"
    echo "${RS_NUDGE_STATUS:-none}"; exit 0
fi
rs_safety_check "$PID" "$CALLER" "$SELF" "$ORDERED" "$CARETAKER" || die "$RS_REASON" 3   # incl. the typing gate (CFG-1028)
rs_nudge "$PID" "$WORD" || die "$RS_REASON" 3
echo "woke pid $PID with '$WORD' (2 writes, no clear)"
