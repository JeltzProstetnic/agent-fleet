#!/usr/bin/env bash
# remote-session-unread-lib.sh — the way out of an AskUserQuestion whose picker is UP but cannot be READ (CFG-1476).
# Sourced by remote-session.sh after remote-session-dialog-lib.sh, whose primitives it walks with; not run.
#
# Live 2026-12-12 16:52–18:12 (pid 1929096): afd-ask.sh held the question for AFOS, the hold ran out after AFD_AFOS_HOLD s
# (3600) while the owner was away, and Claude Code drew its own picker at the console. Its 15-character header fell outside
# lib-rs-screen.py's anchor (fixed there, fixture 29), so rs_read_dialog failed — and `answer`, `decline` and `chat-about` ALL
# refused with "cannot be read — nothing typed": the AFOS card had no way out, and the console was the only rescue (the owner:
# "full deadlock … if this happens when afos is on the z8 i am locked out"). This lib is the way out that does not depend on
# parsing the picker:
#   rs_unread_reason     the refusal of answer / answer-all / chat-about on such a screen — it says plainly what is wrong AND
#                        names Decline. Answering or `Chat about this` blind is never done: both need the cursor's place, which
#                        only a readable screen shows.
#   rs_decline_unread    `decline` when the options cannot be read: the screen shows the picker's guide as its last line
#                        (rs_screen_dialog `ask`: Esc there is Claude Code's own "Esc to cancel", never a key at the prompt), the
#                        session's TRANSCRIPT holds the open AskUserQuestion — the exact question, as the hook's slot would — and
#                        the pin, when given, matches it (rs_ask_transcript_pinned); then Esc once, and the round counts as
#                        declined when the picker is gone AND the transcript holds the tool_result ("User declined to answer
#                        questions"). No cursor to read, no option to map: the one answer that is safe without the screen.
# The caller passed the typing gate (rs_safety_check, CFG-1028) for the pid; this lib types nothing without it.

RS_UNREAD_Q=""   # rs_ask_transcript_pinned: the open question's text (whitespace collapsed, lib-rs-screen.py norm)

# rs_unread_reason <pid> [suffix] — RS_REASON for a picker whose options cannot be read: what is wrong, and the way out
rs_unread_reason() {
    RS_REASON="the question on pid $1's screen cannot be read (its picker is up, but its options cannot be parsed); Decline needs no reading of the screen and always works — Esc dismisses the round, the session is told you declined, and your answer can then go in as a message (the card's Decline button, or remote-session.sh $1 decline)${2:+ — $2}"
}

# _rs_ask_unread <pid> <blind> — the dialog lib's branch when rs_screen_dialog says `ask` (the picker's guide is the screen's last
# line) but rs_read_dialog fails: 5 when <blind> is 1 (rs_decline_ask: the way out, rs_decline_unread — Esc needs no option to
# map), else 3 with the refusal that says so plainly and names Decline (rs_unread_reason) — never a bare "cannot be read"
_rs_ask_unread() { (( $2 )) && return 5; rs_unread_reason "$1" "nothing typed"; return 3; }

# The judge of the transcript's open question (python3 -c: its stdin is the transcript's tail — a heredoc program would take
# the stdin for itself). Prints the first question of the LAST AskUserQuestion tool_use without a tool_result, whitespace
# collapsed; exit 1 when none is open.
RS_UNREAD_OPEN_PY='import json, sys
asked, answered = [], set()
for line in sys.stdin:
    try:
        m = json.loads(line).get("message")
    except Exception:
        continue
    c = m.get("content") if isinstance(m, dict) else None
    for x in c if isinstance(c, list) else []:
        if not isinstance(x, dict):
            continue
        if x.get("type") == "tool_use" and x.get("name") == "AskUserQuestion":
            asked.append(x)
        elif x.get("type") == "tool_result":
            answered.add(x.get("tool_use_id"))
open_ = [x for x in asked if x.get("id") and x.get("id") not in answered]
if not open_:
    sys.exit(1)
qs = (open_[-1].get("input") or {}).get("questions") or []
print(" ".join(str((qs[0] if qs and isinstance(qs[0], dict) else {}).get("question") or "").split()))'

# _rs_unread_open_q <transcript> — the first question of the transcript's open AskUserQuestion (its tail, RS_ASK_TAIL bytes, as
# rs_ask_pending reads it); 1 when none is open
_rs_unread_open_q() { tail -c "${RS_ASK_TAIL:-262144}" "$1" 2>/dev/null | python3 -I -c "$RS_UNREAD_OPEN_PY" 2>/dev/null; }

# rs_ask_transcript_pinned <pid> — 0 when <pid>'s transcript holds an open AskUserQuestion whose first question is the pinned
# one (ANS_QUESTION as rs_answer_args left it: the whole text, or its opening ending in … / ... — CFG-1390; empty = no pin,
# any open question is it); RS_UNREAD_Q = that question's text. 1 with RS_REASON: no transcript, none open, another question.
rs_ask_transcript_pinned() {
    local tr q vis
    RS_UNREAD_Q=""
    tr=$(rs_transcript_of "$1" 2>/dev/null) && [[ -r "$tr" ]] || { RS_REASON="no transcript of pid $1 can be read to confirm its open question"; return 1; }
    q=$(_rs_unread_open_q "$tr") || { RS_REASON="pid $1's transcript holds no open AskUserQuestion"; return 1; }
    q=$(printf '%s' "$q" | python3 "$RS_SCREEN_PY" norm 2>/dev/null)   # as the pin was normalised (rs_answer_args)
    [[ -n "$q" ]] || { RS_REASON="pid $1's transcript holds an open AskUserQuestion without a question text"; return 1; }
    RS_UNREAD_Q="$q"
    [[ -z "${ANS_QUESTION:-}" ]] && return 0
    vis="${ANS_QUESTION%…}"; [[ "$vis" == "$ANS_QUESTION" ]] && vis="${ANS_QUESTION%...}"
    if [[ "$vis" != "$ANS_QUESTION" ]]; then vis="${vis%"${vis##*[![:space:]]}"}"; [[ -n "$vis" && "$q" == "$vis"* ]] && return 0
    else [[ "$q" == "$ANS_QUESTION" ]] && return 0; fi
    RS_REASON="pid $1's transcript asks '$(_rs_pin_short "$q")', not the pinned '$ANS_QUESTION'"
    return 1
}

# _rs_unread_declined <pid> — 0 once <pid>'s transcript no longer holds the open question (its tool_result is in), within
# RS_ANSWER_GONE_WAIT; a transcript that cannot be read any more leaves the screen's verdict standing (0)
_rs_unread_declined() {
    local tr end; tr=$(rs_transcript_of "$1" 2>/dev/null) && [[ -r "$tr" ]] || return 0
    end=$(( SECONDS + ${RS_ANSWER_GONE_WAIT:-15} ))
    while rs_ask_pending "$tr"; do
        (( SECONDS >= end )) && return 1
        sleep "${RS_ANSWER_POLL:-0.2}"
    done
}

# rs_decline_dry <pid> — the dry run's view of `decline` (remote-session-plan-lib.sh): rs_answer_dry's, except on a picker whose
# options cannot be read, where it says what a real run does — declines from the transcript, or refuses and why
rs_decline_dry() {
    local shown; shown=$(rs_screen_dialog "$1") || { echo "  (no question on its screen now — a real run refuses, exit 3)"; return 0; }
    if [[ "$shown" != ask ]] || rs_read_dialog "$1"; then rs_answer_dry "$1"; return 0; fi
    rs_dialog_report "$1"
    if rs_ask_transcript_pinned "$1"; then echo "  (its options cannot be read: a real run declines from the transcript's open question '$(_rs_pin_short "$RS_UNREAD_Q")' — Esc once, confirmed by its tool_result)"
    else echo "  (its options cannot be read, and $RS_REASON — a real run refuses, exit 3; Esc at its console declines it)"; fi
}

# rs_decline_unread <pid> — Esc on a picker whose options cannot be read (the caller saw rs_screen_dialog `ask` and rs_read_dialog
# fail): 0 declined (RS_ANSWER_PICKED); 3 nothing typed (RS_REASON: the transcript does not confirm the open question, or no input
# target); 4 Esc went in and the round is not confirmed declined (never repeated — a second Esc at the prompt would interrupt
# the session's turn).
rs_decline_unread() {
    local pid="$1" tgt
    RS_REASON="" RS_ANSWER_TYPED=0 RS_ANSWER_PICKED="" RS_DLG_SIG="" RS_DLG_KIND=""
    rs_ask_transcript_pinned "$pid" || { RS_REASON="the question on pid $pid's screen cannot be read (its picker is up, but its options cannot be parsed), and $RS_REASON — nothing typed; Esc at its console declines the round"; return 3; }
    tgt=$(rs_input_target "$pid") || { RS_REASON="no input target for pid $pid — nothing typed"; return 3; }
    RS_ANSWER_PICKED="declined (Esc) — its options could not be read from the screen; the open question was taken from its transcript: '$(_rs_pin_short "$RS_UNREAD_Q")'"
    rs_send_key "$pid" esc "$tgt" || { _rs_dlg_sent $?; local rc=$?; RS_REASON="Esc could not be delivered to pid $pid"; return $rc; }
    RS_ANSWER_TYPED=1
    _rs_ask_wait "$pid" 0 || { RS_REASON="Esc pressed, but pid $pid still shows the question after ${RS_ANSWER_GONE_WAIT:-15} s — Esc NOT repeated"; return 4; }
    _rs_unread_declined "$pid" && return 0
    RS_REASON="Esc pressed and the picker is gone, but pid $pid's transcript holds no answer to the question after ${RS_ANSWER_GONE_WAIT:-15} s — Esc NOT repeated; read the transcript before anything else"
    return 4
}
