#!/usr/bin/env bash
# remote-session-nudge.sh — ONE free Claude Code session gets its prompt: one short fixed word (CFG-1705 S4; the owner, Q-1705-REDESIGN),
# or — CFG-1768 — the user's whole line (`--line`).
#
# CFG-1705: a chat line from AFOS is a file in the session's outbox ($AFD_MSG_DIR/.lines/<session id>/, prototypes/aos-shell/
# aos/mailbox.py) and the session's own hooks deliver it (global/hooks/afos-lines.sh) — a busy session at its next tool step.
# CFG-1768 (the user 2026-12-25: "more refusals in a project despite my explicit orders. afos commands must be on same level
# as direct console commands"): a FREE session gets his line TYPED as its prompt by this script (`--line`), because a line
# handed over as hook text under a one-word prompt reached the model without his authority — Claude Code's auto-mode classifier
# refused what he had ordered. The word alone (no --line) stays for an older AFOS or a caretaker. Either way TWO writes into
# its tmux pane and nothing else — typed only when the session's record says idle (or shell / the workflow wait), no dialog and
# no question or permission held for the user is up, and its input box is empty (a draft of his is never typed over); anything
# else is exit 3 with the reason AT ONCE, and the line waits (the AFOS tab says why). No clear, no key gap beyond RS_NUDGE_GAP /
# RS_NUDGE_LINE_GAP, no transcript confirm. (The 2026-12-23 16:33 line waited 63 s in the old path's 60-s dialog wait; this path
# has no wait at all.)
# CFG-1736 / CFG-1752: the record's "idle" is not the only idle. "shell" (a background shell, Monitor or agent still runs after
# the turn) takes the word too. And Claude Code 2.1.348 says "busy" for the whole time a Workflow runs although the turn is over,
# the screen shows the empty `❯` under "✻ Waiting for 1 dynamic workflow to finish" and a typed line is taken as when idle
# (measured 2026-12-24 ~18:5x): that session is woken only when BOTH its transcript says the turn is over but for the Workflow
# call (lib-rs-turn.py) AND its screen shows that wait at an idle input box with no spinner hint (lib-rs-screen.py workflow); a
# session mid-turn — the model answering, another tool running — is never typed into, whatever its screen says.
# CFG-1775: a turn that ends while background agents it started still run is held by Claude Code too ("✻ Waiting for N background
# agent(s) to finish") — and that wait takes NO line until they end (a watched session 2026-12-25: 50 min unreachable). Its record says
# busy or shell; its transcript's turn_duration row carries pendingBackgroundAgentCount (lib-rs-turn.py over answers mid-turn
# "waiting for N background agents to finish since …"), and with no readable transcript its screen says so (lib-rs-wait.py). Such a
# session is `agent-wait`. CFG-1796 (fleet-care 2026-12-27: a project showed that wait over an EMPTY prompt and the user's lines never went in):
# Claude Code takes a typed line during that wait, so an agent-wait the TRANSCRIPT confirms (the turn ended, turn_duration written)
# is typed into like shell; one seen on the screen alone is refused, the line waits in its outbox for the hook's next step.
#   remote-session-nudge.sh <project|pid> --ordered "<the user's words>" [--word afos] [--self] [--caretaker <pid>]
#   remote-session-nudge.sh <project|pid> --ordered "<the user's words>" --line "<his line>" [--self] [--caretaker <pid>]
#                                                     CFG-1768 (the user 2026-12-25: "afos commands must be on same level as direct
#                                                     console commands"): his WHOLE line typed as the free session's prompt instead
#                                                     of the word — the same checks, the same two writes (the text through
#                                                     rs_type_text: a line of RS_TEXT_LONG bytes or more as ONE bracketed paste,
#                                                     CFG-1670; then Enter after RS_NUDGE_LINE_GAP). Control characters in the
#                                                     line become spaces: ONE prompt, never an Enter mid-order. A line typed so is
#                                                     the user's own prompt to Claude Code, with his authority — not hook text.
#   remote-session-nudge.sh <project|pid> --probe     read-only, no gate, nothing typed: print the status the wake acts on —
#                                                     idle | shell | workflow | agent-wait | busy | waiting | none — and exit 0 (2:
#                                                     no such session). AFOS asks this before it treats a busy record as idle
#                                                     (aos/turn.py). The status is the LAST line; for workflow (CFG-1756) and
#                                                     agent-wait (CFG-1775) the line before it is `wait <json>` — lib-rs-screen.py
#                                                     workflow's line 2 (name, phase, runtime), or {"kind": "agents", "count",
#                                                     "since", "launched", "oldest"} (epochs from the transcript; "oldest" the
#                                                     screen's longest agent runtime when the screen was read, else null);
#                                                     for a busy record whose screen shows the auto-mode classifier's refusal
#                                                     (CFG-1768, lib-rs-screen.py autodeny: `bash blocked by auto mode · /permissions
#                                                     · Auto mode: [<reason>`) a `deny <json>` line comes before the status too
#   remote-session-nudge.sh <project|pid> --probe --deny   CFG-1768: the LIGHT read for AFOS's refusal line — the record's raw
#                                                     status (the last line) and, for a busy one, its pane read once for the
#                                                     refusal (`deny <json>` before it); no dialog guard, no transcript, no
#                                                     typing decision — a turn in flight is never judged by it
# The typing gate (CFG-1028, rs_safety_check): --ordered carries his line as the order, as send did; a caretaker's shift passes
# too. Exit 0 woken / typed AND taken (CFG-1768 F3: the proof — one pane read after Enter shows the input box empty, or the
# transcript shows the line as his prompt since the typing); 2 usage or no such session; 3 not woken / not typed (nothing reached
# the box: the line may be tried again); 4 typed but NOT proven taken (the Enter write failed, or the box did not clear) — the text
# may sit in the box, so the line is never typed again by itself: "press Enter there". stderr `remote-session: <reason>`, worded
# as remote-session.sh words its refusals, so fleet-session.sh passes it through unchanged. A tmux pane in COPY MODE is never typed
# into (exit 3): keys sent there go to tmux's copy mode (q leaves it, Enter copies a selection), never to Claude Code.
# Env (tests): RS_NUDGE_WORD (default afos), RS_NUDGE_GAP (seconds between the word and Enter, default 0.3 — both writes are far
# under Claude Code's 64-byte one-token read, CFG-1006, so the prompt path's 1-s RS_KEY_GAP is not needed), RS_NUDGE_LINE_GAP
# (seconds between a --line text and its Enter, default 1 — the prompt path's RS_KEY_GAP: a paste is one read, then the key),
# RS_NUDGE_PROOF_GAP / RS_NUDGE_PROOF_TRIES (the proof reads after Enter: default 0.5 s apart, 3 at most — the first that proves
# ends them), AFD_MSG_DIR, and everything remote-session-lib.sh reads (RS_PROC, RS_CC_DIR, RS_TMUX, RS_GATE_LOG …).
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../../global/hooks/lib-portable.sh" 2>/dev/null && _is_native_windows && { echo "remote-session: Linux/WSL only for now (native Windows is CFG-1178)" >&2; exit 2; }
source "$SCRIPT_DIR/remote-session-lib.sh"
RS_NUDGE_WORD="${RS_NUDGE_WORD:-afos}"
RS_NUDGE_GAP="${RS_NUDGE_GAP:-0.3}"
RS_NUDGE_LINE_GAP="${RS_NUDGE_LINE_GAP:-1}"
RS_NUDGE_PROOF_GAP="${RS_NUDGE_PROOF_GAP:-0.5}"
RS_NUDGE_PROOF_TRIES="${RS_NUDGE_PROOF_TRIES:-3}"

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
# rs_nudge_wait_shown — the wait RS_NUDGE_SCREEN shows at the end of a turn, as lib-rs-wait.py wait prints it (the line, then its JSON
# with "kind": "workflow" | "agents"); 1 when none. rs_nudge_workflow_shown: the same, the workflow kind only (the L1 re-read).
rs_nudge_wait_shown() { printf '%s\n' "$RS_NUDGE_SCREEN" | python3 -I "${RS_WAIT_PY:-$RS_LIB_DIR/lib-rs-wait.py}" wait 2>/dev/null; }
rs_nudge_workflow_shown() { local s; s=$(rs_nudge_wait_shown) && [[ "$s" == *'"kind": "workflow"'* ]] && printf '%s\n' "$s"; }
rs_nudge_box_empty() { printf '%s\n' "$RS_NUDGE_SCREEN" | rs_box_empty_text; }
# rs_nudge_deny — CFG-1768: the auto-mode refusal on the screen already read (RS_NUDGE_SCREEN), as lib-rs-screen.py autodeny's JSON;
# 1 when the screen shows none (or was not read). Read-only, for --probe.
rs_nudge_deny() { [[ -n "$RS_NUDGE_SCREEN" ]] && printf '%s\n' "$RS_NUDGE_SCREEN" | python3 -I "${RS_SCREEN_PY:-$RS_LIB_DIR/lib-rs-screen.py}" autodeny 2>/dev/null; }
# rs_nudge_copy_mode <pane> — 0 while the tmux pane is in copy mode (scrolled back, a search): keys sent there are tmux's copy-mode
# keys (q leaves it, Enter copies a selection), never Claude Code's input — nothing is typed into such a pane (CFG-1768 F3).
rs_nudge_copy_mode() { [[ "$("$RS_TMUX" display -p -t "$1" '#{pane_in_mode}' 2>/dev/null)" == 1 ]]; }

# rs_nudge_prompted <pid> <text> <since> — 0 when the session's transcript shows <text> as a USER prompt (a string, or text blocks;
# never a tool result) timestamped since <since> (epoch s, 2 s of clock slack): the line was taken while the box was slow to redraw.
# An older prompt with the same words proves nothing. 1 otherwise, or without a transcript.
rs_nudge_prompted() {
    local tr; tr=$(rs_transcript_of "$1" 2>/dev/null) || return 1
    RS_NUDGE_TAIL="${RS_NUDGE_TAIL:-262144}" python3 -I - "$tr" "$2" "$3" <<'PY'
import json, os, sys
from datetime import datetime
path, want, since = sys.argv[1], " ".join(sys.argv[2].split()), float(sys.argv[3]) - 2
try:
    with open(path, "rb") as fh:
        fh.seek(max(0, os.path.getsize(path) - int(os.environ["RS_NUDGE_TAIL"])))
        rows = fh.read().decode("utf-8", "replace").splitlines()
except (OSError, ValueError):
    sys.exit(1)
for row in rows:
    try:
        e = json.loads(row)
        at = datetime.fromisoformat(str(e.get("timestamp")).replace("Z", "+00:00")).timestamp()
    except (ValueError, TypeError, AttributeError):
        continue
    if e.get("type") != "user" or at < since:
        continue
    c = (e.get("message") or {}).get("content") if isinstance(e.get("message"), dict) else None
    text = c if isinstance(c, str) else " ".join(str(b.get("text") or "") for b in c if isinstance(b, dict) and b.get("type") == "text") if isinstance(c, list) else ""
    if " ".join(text.split()) == want:
        sys.exit(0)
sys.exit(1)
PY
}

# rs_nudge_taken <pid> <pane> <text> <since> — the PROOF "delivered" needs (CFG-1768 F3), read up to RS_NUDGE_PROOF_TRIES times
# RS_NUDGE_PROOF_GAP apart: the pane not in copy mode and ONE read of it after Enter showing the input box EMPTY (Claude Code clears
# it as the turn starts), or the transcript showing <text> as his prompt since the typing (rs_nudge_prompted). 1 when neither held
# at any read — the text may still sit in the box.
rs_nudge_taken() {
    local i
    for (( i = 0; i < RS_NUDGE_PROOF_TRIES; i++ )); do
        sleep "$RS_NUDGE_PROOF_GAP"
        if ! rs_nudge_copy_mode "$2"; then
            rs_nudge_screen "$1" tmux "$2" && rs_nudge_box_empty && return 0
            rs_nudge_prompted "$1" "$3" "$4" && return 0
        fi
    done
    return 1
}

# rs_agent_reason <why> — 0 + RS_AGENT_WAIT (the wait's JSON for --probe) when lib-rs-turn.py's mid-turn reason is CFG-1775's FORMAT
# "waiting for N background agents to finish since <epoch|-> (oldest launched <epoch|->)"; 1 for any other reason.
rs_agent_reason() {
    [[ "$1" =~ ^waiting\ for\ ([0-9]+)\ background\ agents?\ to\ finish\ since\ ([0-9]+|-)\ \(oldest\ launched\ ([0-9]+|-)\) ]] || return 1
    RS_AGENT_WAIT=$(printf '{"kind": "agents", "count": %s, "since": %s, "launched": %s, "oldest": null}' \
                    "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]/#-/null}" "${BASH_REMATCH[3]/#-/null}")
}

# rs_nudge_turn <pid> — the turn behind a busy or shell record, the transcript first (lib-rs-turn.py over: ONE spawn), the screen
# (lib-rs-wait.py wait: one capture) only where the transcript leaves room. RS_NUDGE_STATUS becomes
#   agent-wait  CFG-1775: the last turn ended into Claude Code's foreground wait for its background agents — the transcript says so
#               (rs_agent_reason), or, with NO readable transcript (rc 2), the screen shows "Waiting for N background agent(s) to
#               finish" at the end of a turn. RS_AGENT_WAIT = the wait's JSON; RS_AGENT_SRC = transcript | screen (CFG-1796:
#               only the transcript's verdict is typed into)
#   workflow    CFG-1752: busy by its record, the transcript's turn over but for the Workflow call AND the screen shows "Waiting for N
#               dynamic workflow(s) to finish" at an idle input box with no spinner hint (lib-rs-screen.py's rule). Either alone is
#               never enough: the screen is what Claude Code draws, the transcript what the model has done — a turn in flight fails
#               the second, a stale or foreign screen the first. RS_WORKFLOW_WAIT = its JSON (CFG-1756)
#   (unchanged) busy mid-turn (RS_REASON says why; the screen is not even read), or shell with a transcript at rest.
# RS_WAIT_PY / RS_TURN_PY (tests) name the libs.
rs_nudge_turn() {
    local pid="$1" tr why rc=0 seen
    RS_AGENT_WAIT="" RS_WORKFLOW_WAIT="" RS_AGENT_SRC=""
    tr=$(rs_transcript_of "$pid" 2>/dev/null) || rc=2
    (( rc )) || why=$(python3 -I "${RS_TURN_PY:-$RS_LIB_DIR/lib-rs-turn.py}" over "$tr" 2>/dev/null) || rc=$?
    if (( rc == 1 )); then
        rs_agent_reason "${why#*: }" && { RS_NUDGE_STATUS=agent-wait RS_AGENT_SRC=transcript; return 0; }
        RS_REASON="its transcript says the turn is not over (${why#*: })"; return 0
    fi
    [[ "$RS_NUDGE_STATUS" == busy ]] || (( rc == 2 )) || return 0
    if ! rs_nudge_screen "$pid" || ! seen=$(rs_nudge_wait_shown); then
        RS_REASON="its screen does not show Claude Code waiting for a workflow at an idle input box"; return 0
    fi
    if [[ "$seen" == *'"kind": "agents"'* ]]; then RS_AGENT_WAIT=$(sed -n '2{/^{.*}$/p}' <<<"$seen"); RS_NUDGE_STATUS=agent-wait RS_AGENT_SRC=screen
    elif (( rc == 2 )); then RS_REASON="its transcript cannot be found"
    elif [[ "$RS_NUDGE_STATUS" == busy ]]; then RS_WORKFLOW_WAIT=$(sed -n '2{/^{.*}$/p}' <<<"$seen"); RS_NUDGE_STATUS=workflow
    fi
    return 0
}

# rs_nudge_status <pid> — RS_NUDGE_STATUS: the status the wake acts on — waiting (a dialog is up: rs_dialog_up, RS_DIALOG_EVIDENCE
# set), idle, shell (CFG-1736: a background job only), workflow (CFG-1752: busy by its record, the prompt handed back while a
# Workflow runs), agent-wait (CFG-1775: the turn held for background agents), busy, or "" without a record. Reads the record, the
# dialog guard and — for a busy or shell record — the transcript and, where that leaves room, the screen, once each (rs_nudge_turn).
rs_nudge_status() {
    RS_NUDGE_STATUS="" RS_NUDGE_SCREEN="" RS_AGENT_WAIT="" RS_WORKFLOW_WAIT="" RS_AGENT_SRC=""
    if rs_dialog_up "$1"; then RS_NUDGE_STATUS=waiting; return 0; fi
    RS_NUDGE_STATUS=$(rs_session_field "$1" status "$(rs_cc_dir_of "$1")")
    [[ "$RS_NUDGE_STATUS" == busy || "$RS_NUDGE_STATUS" == shell ]] && rs_nudge_turn "$1"
    return 0
}

# rs_nudge <pid> [word] [line] — 0 once the word — or, CFG-1768, his whole <line> — and Enter went in (two writes) AND the session
# took it (rs_nudge_taken, F3); 3 + RS_REASON when nothing was typed: not idle (idle, shell and the workflow wait are idle here),
# a dialog, a held question or permission, no tmux pane (the box cannot be seen), a pane in copy mode, a box with text, a text
# write that failed; 4 + RS_REASON when the text went in but Enter failed or the box did not clear — "press Enter there", never
# typed again by itself. Reads the record, the dialog guard, the slots and the pane ONCE each before the keys — the workflow case
# reads the pane once more right before them (L1) — then the proof read(s) after Enter; never a poll beyond that. CFG-1765: the
# pane read is shared — the status read's text (busy) serves the box check too; an idle record reads the pane once, for the
# box. The reasons say "not woken:" for the word and "not typed:" for a line (AFOS strips either); a line waits in AFOS, which
# types it again once the session is free, and in the session's outbox (its hook) should a turn begin meanwhile.
rs_nudge() {
    local pid="$1" word="${2:-$RS_NUDGE_WORD}" line="${3:-}" t since what="the wake word" not="not woken" waits="the line waits in its outbox"
    [[ -z "$line" ]] || { what="his line"; not="not typed"; waits="the line waits in AFOS"; }
    rs_nudge_status "$pid"
    case "$RS_NUDGE_STATUS" in
        waiting) RS_REASON="$not: pid $pid shows a dialog (${RS_DIALOG_EVIDENCE:-record status waiting}) — $waits"; return 3 ;;
        agent-wait) [[ "${RS_AGENT_SRC:-}" == transcript ]] || {   # CFG-1796: the turn over by its transcript = free; the screen alone never types
            RS_REASON="$not: pid $pid's screen shows Claude Code waiting for its background agents to finish but its transcript cannot confirm the turn is over (CFG-1775); $waits for the session's next step"; return 3; } ;;
        idle|shell|workflow) ;;
        *) RS_REASON="$not: pid $pid is ${RS_NUDGE_STATUS:-without a session record} — only an idle session takes $what; a busy one reads its outbox at its next step"
           return 3 ;;
    esac
    if rs_nudge_held "$pid"; then
        RS_REASON="$not: a question is held for the user in pid $pid — $waits for the answer"; return 3
    fi
    t=$(rs_input_target "$pid"); set -- "$pid" $t
    if [[ "$2" != tmux ]]; then
        RS_REASON="$not: pid $pid has no tmux pane, so its input box cannot be seen — $waits for the session's next step"; return 3
    fi
    [[ -n "$RS_NUDGE_SCREEN" ]] || rs_nudge_screen "$@" || RS_NUDGE_SCREEN=""   # idle: the one read; busy: the status read's text
    if ! rs_nudge_box_empty; then
        RS_REASON="$not: pid $pid's input box is not empty — $waits until the box is clear"; return 3
    fi
    # CFG-1752 L1: for the workflow case the screen is read ONCE MORE right before the keys — the wait line at an EMPTY box, no
    # spinner hint, no spinner timer — so a turn that began since the status read (a notification, his own line) is never typed into
    if [[ "$RS_NUDGE_STATUS" == workflow ]] && ! { rs_nudge_screen "$@" && rs_nudge_workflow_shown >/dev/null && rs_nudge_box_empty; }; then
        RS_REASON="$not: pid $pid's screen no longer shows Claude Code waiting for a workflow at an idle box — a turn began; $waits for its next step"; return 3
    fi
    if rs_nudge_copy_mode "$3"; then   # F3: keys into a pane in copy mode are tmux's, never Claude Code's — nothing typed, the line waits
        RS_REASON="$not: pid $pid's tmux pane is in copy mode (scrolled back) — $waits until it is left (q in that pane)"; return 3
    fi
    since=$(date +%s)
    if ! rs_type_text "$pid" "${line:-$word}" "$t"; then   # a long line: ONE bracketed paste (rs_type_long, CFG-1670); short: one write
        RS_REASON="$not: $what could not be typed into pid $pid (rc $?) — $waits"; return 3
    fi
    if [[ -n "$line" ]]; then sleep "$RS_NUDGE_LINE_GAP"; else sleep "$RS_NUDGE_GAP"; fi
    if ! rs_press_enter "$pid" "$t"; then   # F3: the text sits in the box — never a retriable refusal (a retry would type it twice)
        RS_REASON="$what was typed into pid $pid but Enter could not be delivered — press Enter there"; return 4
    fi
    if ! rs_nudge_taken "$pid" "$3" "${line:-$word}" "$since"; then   # F3: delivered needs proof
        RS_REASON="$what was typed into pid $pid and Enter sent, but it was not taken (the box did not clear, no prompt in its transcript) — press Enter there, or look at its console"; return 4
    fi
    return 0
}

[[ "${BASH_SOURCE[0]}" == "$0" ]] || return 0   # sourced for its functions (tests)

die() { echo "remote-session: $1" >&2; exit "${2:-2}"; }
USAGE="usage: remote-session-nudge.sh <project|pid> --ordered \"<the user's words>\" [--word afos | --line \"<his line>\"] [--self] [--caretaker <pid>] | <project|pid> --probe"
TARGET="" ORDERED="" WORD="" LINE="" HAS_LINE=0 SELF=0 CARETAKER="" PROBE=0 DENY=0
while (( $# )); do
    case "$1" in
        --ordered) ORDERED="${2:-}"; shift ;;
        --word) WORD="${2:-}"; shift ;;
        --line) LINE="${2:-}"; HAS_LINE=1; shift ;;   # CFG-1768: his whole line as the prompt (one line: control characters → spaces)
        --self) SELF=1 ;;
        --probe) PROBE=1 ;;
        --deny) DENY=1 ;;   # CFG-1768: with --probe, the light refusal read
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
if (( HAS_LINE )); then
    LINE="${LINE//[[:cntrl:]]/ }"   # a newline would act as Enter mid-order in a short write; inside a paste it is text — one line either way
    [[ -n "${LINE//[[:space:]]/}" ]] || die "--line needs his text — nothing typed" 2
fi
caller=$(rs_caller_pid || echo ""); CALLER="${caller:-0}"; RS_GATE_WHAT=nudge; (( HAS_LINE )) && RS_GATE_WHAT=line
rs_resolve "$TARGET" >/dev/null || die "$RS_REASON" 2
PID="$RS_RESOLVED"
(( DENY && ! PROBE )) && die "--deny goes with --probe — $USAGE" 2
if (( PROBE && DENY )); then   # CFG-1768: the record and, busy, the pane once — nothing else is read, nothing is decided
    st=$(rs_session_field "$PID" status "$(rs_cc_dir_of "$PID")")
    if [[ "$st" == busy ]]; then
        t=$(rs_input_target "$PID"); set -- "$PID" $t
        rs_nudge_screen "$@" || RS_NUDGE_SCREEN=""
        deny=$(rs_nudge_deny) && echo "deny $deny"
    fi
    echo "${st:-none}"; exit 0
fi
if (( PROBE )); then   # CFG-1752: read-only — no gate, no key; CFG-1756 / CFG-1775: a wait's JSON on the line before the status
    rs_nudge_status "$PID"
    if [[ "$RS_NUDGE_STATUS" == busy && -z "$RS_NUDGE_SCREEN" ]]; then   # a mid-turn busy record: the status needed no screen (CFG-1775) — one read for the refusal
        t=$(rs_input_target "$PID"); set -- "$PID" $t; rs_nudge_screen "$@" || RS_NUDGE_SCREEN=""
    fi
    deny=$(rs_nudge_deny) && echo "deny $deny"   # CFG-1768: the auto-mode refusal on a busy record's screen, before the status
    [[ "$RS_NUDGE_STATUS" == workflow && -n "${RS_WORKFLOW_WAIT:-}" ]] && echo "wait $RS_WORKFLOW_WAIT"
    [[ "$RS_NUDGE_STATUS" == agent-wait && -n "${RS_AGENT_WAIT:-}" ]] && echo "wait $RS_AGENT_WAIT"
    echo "${RS_NUDGE_STATUS:-none}"; exit 0
fi
rs_safety_check "$PID" "$CALLER" "$SELF" "$ORDERED" "$CARETAKER" || die "$RS_REASON" 3   # incl. the typing gate (CFG-1028)
rs_nudge "$PID" "$WORD" "$LINE"; rc=$?
(( rc )) && die "$RS_REASON" "$rc"   # 3 nothing typed (retriable), 4 typed but not proven taken (F3)
if (( HAS_LINE )); then echo "typed the line into pid $PID (${#LINE} chars, 2 writes, no clear, taken)"
else echo "woke pid $PID with '$WORD' (2 writes, no clear, taken)"; fi
