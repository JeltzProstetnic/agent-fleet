#!/usr/bin/env bash
# remote-session-submit-lib.sh — SUBMIT one line into another Claude Code session (CFG-1006).
# Sourced by remote-session-lib.sh, whose resolve / dispatch / transcript helpers it uses; not run.
#
# Typed is not sent. Claude Code 2.1.280 acts on a control byte — an Enter, a clearing key — ONLY when it
# arrives in a read of fewer than 64 bytes; a read of 64+ bytes is ONE text token whose control bytes do
# nothing (its input tokenizer, bin/claude.exe offset 191421218). Measured: a 330-byte order and its
# Enter arrived as one read, the Enter became text and the order sat unsent in the target session while
# the driver reported done. So a prompt's text and its Enter are separate writes RS_KEY_GAP apart, every
# write that holds a control byte is a few bytes, and success is read from the transcript.
#
# Whatever sits in the input box when Enter lands goes out WITH the text as one prompt — and runs. So
# the input line is cleared before the text is typed and again whenever we give up: Ctrl+K (delete to
# line end) then Ctrl+U (delete to line start), each × RS_CLEAR_PRESSES, in writes of at most
# RS_CLEAR_BATCH keys RS_CLEAR_GAP apart on every path (tty-inject.py --clear writes the same way) — sent
# as one burst, 128 such bytes were read as [21,107] and no Ctrl+U acted. Each press removes ONE line's
# text or ONE newline (Claude Code 2.1.280), so the default 64 — tty-inject.py's maximum — empties a
# multi-line (Shift+Enter) draft of about 30 lines on either side of the cursor; a taller one leaves
# lines, and a prompt holding our text as one line among others is reported merged (rs_prompt_state).
# These two keys are safe in every state of a session (2.1.280 default keybindings): Ctrl+K has no
# binding outside the input box and Ctrl+U only scrolls (scroll:halfPageUp) the Settings and Transcript
# views — while Esc interrupts a running turn and declines a permission prompt, Esc Esc on an empty box
# opens the rewind menu, Ctrl+C interrupts or, on an empty box, arms exit, and Ctrl+E (end of line) is
# the docs' own example of a key users rebind. What they delete goes to Claude Code's kill ring: Ctrl+Y
# pastes the NEWEST kill and Alt+Y right after it cycles to older ones. After a give-up the newest kill
# is OUR cleared order, so a human recovering a draft presses Ctrl+Y then Alt+Y — and never sends what
# Ctrl+Y alone brings back. No key at all goes in while the session shows a dialog (record status
# "waiting": its selector acts on single keys), and the status is read again right before the text and
# right before each Enter — a dialog can come up during the clear or a key gap. The input target is
# resolved once, BEFORE those reads (rs_input_target), so each read is followed directly by its key.
#
# A session with NO transcript yet — brand-new, or just /clear-ed — writes its file with its first PROCESSED
# prompt, and that comes only once its SessionStart hooks have run: ~100 s on this fleet (measured
# 2026-11-19, CFG-1043 data point 1: `startup` typed right after /clear was taken and queued, no file showed
# for 24 s, and the driver pressed two more Enters and a clear into the live session, then reported "NOT
# submitted"). So after the first Enter into such a session the file is WAITED for (RS_SUBMIT_FIRST_WAIT,
# default 300 s) — no further Enter, and no clearing keys at the give-up, since the line may already be in.
#
# A LONG line (RS_TEXT_LONG bytes or more) never goes in as ONE unbracketed write (CFG-1387): the user's 1,923-character
# AFOS line (2026-12-08 23:30), written in one go — one read of 64+ bytes, which Claude Code takes for a paste without
# the paste markers — arrived as 845 characters, the first 141 and then foreign text, the same again on 'send again'.
# Konsole and WSL type it the way a dialog's text field gets its text (rs_send_dialog_text, CFG-1322): Konsole
# RS_TEXT_CHUNK_CHARS characters per write, WSL tty-inject.py --chunk RS_TEXT_CHUNK_BYTES, ~0.1 s apart — every read of
# it is typed characters (rs_type_long), ~3 s per 1,000 characters, the dialog guard read again before every
# RS_TEXT_GUARD_WRITES writes (a dialog takes characters as keys: a digit picks an option) and a dialog stops the typing
# there; what was typed is cleared once it closes (rs_submit_type). tmux PASTES it instead (CFG-1670 / CFG-1692,
# rs_tmux_paste): ONE bracketed paste from a private tmux buffer. The user's ~2,000-character lines of 2026-12-22 took
# 15+ s in 15-character writes — with the clear and the Enter waits longer than AFOS's 30-s wait — and one was recorded
# without its last 19 characters; a bracketed paste reaches the session in one piece within milliseconds, between the
# markers nothing is a key, and the guard read right before it covers all of it.
# Overridable for tests: RS_CLEAR_PRESSES, RS_CLEAR_BATCH, RS_CLEAR_GAP, RS_DIALOG_WAIT (seconds a give-up
# waits for a dialog to close before it may clear the line), RS_SUBMIT_FIRST_WAIT, RS_TEXT_LONG, RS_TEXT_GUARD_WRITES,
# RS_TEXT_CHUNK_CHARS, RS_TEXT_CHUNK_BYTES, RS_TEXT_CHUNK_GAP.

RS_CLEAR_PRESSES="${RS_CLEAR_PRESSES:-64}"
RS_CLEAR_BATCH="${RS_CLEAR_BATCH:-8}"   # clearing keys per write (tty-inject.py: CLEAR_BATCH)
RS_CLEAR_GAP="${RS_CLEAR_GAP:-0.1}"     # seconds between two writes of the clear (tty-inject.py: KEY_GAP)
RS_DIALOG_WAIT="${RS_DIALOG_WAIT:-60}"
RS_SUBMIT_FIRST_WAIT="${RS_SUBMIT_FIRST_WAIT:-300}"   # seconds a session with no transcript gets to write one
RS_TEXT_LONG="${RS_TEXT_LONG:-64}"                    # bytes from which a text is long: Konsole / WSL short writes, tmux one paste (tty-inject.py TOKEN_BYTES)
RS_TEXT_GUARD_WRITES="${RS_TEXT_GUARD_WRITES:-8}"     # writes of a long text between two dialog-guard reads (Konsole, WSL)
RS_TYPE_STOPPED=""     # set by rs_type_long when a dialog stopped it: "<characters typed> <characters in all>"
RS_SUBMIT_STATE=""     # set by rs_submit_line / rs_wait_submitted: submitted | queued | merged | altered (CFG-1564)| none
RS_SUBMIT_TARGET=none  # set by rs_submit_refusal: rs_input_target of the pid being submitted to
RS_SUBMIT_NOTRANSCRIPT=0   # set by rs_submit_first_wait: the line could be in, nothing more is pressed or cleared

# rs_dialog_up <pid> — 0 while a dialog is up: the session's own record says status "waiting", OR its transcript holds
# an AskUserQuestion that has no answer yet (rs_ask_pending). The record alone missed localva's question for part of
# its 47 minutes and a send typed into it (CFG-1162): Claude Code derives "waiting" from an internal "blocked" state
# that does not hold for the whole time a question is shown. The transcript is exact for that tool, whatever the
# screen size or a garbled footer (CFG-1160); a screen read was rejected because our OWN typed text can contain the
# dialog guide's words (Fable review 2026-11-30). RS_DIALOG_EVIDENCE names what was seen, for the refusal reasons.
RS_DIALOG_EVIDENCE=""
rs_dialog_up() {
    local tr
    if [[ "$(rs_session_field "$1" status "$(rs_cc_dir_of "$1")")" == waiting ]]; then
        RS_DIALOG_EVIDENCE="record status waiting"; return 0
    fi
    tr=$(rs_transcript_of "$1" 2>/dev/null) || tr=""
    # CFG-1746 (2026-12-24 19:41: a line closed a session's held question as "Chat about this"): a question or a tool permission its
    # hook HOLDS for AFOS — the slot, the hook's own word, read before the transcript — is a dialog for EVERY caller, the user's
    # own AFOS line included. No picker is up, so a typed line can only answer or close it (lib-afd-askslot.sh's console rule);
    # the line waits in AFOS's outbox (CFG-1705) until he has answered it there. The relay-holds pass below is for the Telegram
    # relay ALONE (a console slot and no ask slot), where his own typed line is the answer (CFG-1363).
    if rs_hook_holds "$1" "$tr"; then
        RS_DIALOG_EVIDENCE="$RS_HOLD_WHAT is held for the user in pid $1 by its live hook (the AFOS slot) — nothing is typed into it; the line waits until he has answered it in AFOS"; return 0
    fi
    if [[ -n "$tr" ]] && rs_ask_pending "$tr"; then
        # CFG-1363: the AFK relay (afd-relay.sh) holds that question in PreToolUse — no picker is up, and a typed
        # line reaches the relay through the prompt hook (lib-afd-console.sh) — while its slot for this session is live.
        # CFG-1595: that line is taken as the USER's (an answer, or "Chat about this" closing the question), so only the
        # user's own line passes: CALLER 0 = no calling Claude session (AFOS, his shell). A caretaker or any other session
        # (2026-12-21 00:49: fleet-care-c2's brief closed a held 4-question round) waits until he has answered.
        if rs_afk_relay_holds "$tr"; then
            if [[ "${CALLER:-0}" == 0 ]]; then RS_DIALOG_EVIDENCE=""; return 1; fi
            RS_DIALOG_EVIDENCE="an AskUserQuestion held for the user — only his own lines may type into it, retry once he has answered"; return 0
        fi
        RS_DIALOG_EVIDENCE="an unanswered AskUserQuestion in its transcript"; return 0
    fi
    RS_DIALOG_EVIDENCE=""; return 1
}

# rs_hook_holds <pid> [transcript] — 0 while a question (.ask/<sid>.json) or a tool permission (.ask/<sid>.perm.json) is HELD for
# AFOS by a LIVE hook of that session (CFG-1746; lib-afd-askslot.sh / lib-afd-permslot.sh write `pid` first on one line — a dead
# hook's leftover holds nothing). sid: the record's sessionId, else the transcript's name (one of them is the hook's own
# session_id). RS_HOLD_WHAT names it: "a question" | "a tool permission". Pure bash; the twin of remote-session-nudge.sh's
# rs_nudge_held, which the nudge keeps for its own reason text.
RS_HOLD_WHAT=""
rs_hook_holds() {
    local sid tsid f line d="${AFD_MSG_DIR:-$HOME/.afd-msgs}/.ask"
    local -a cands=()
    sid=$(rs_session_field "$1" sessionId "$(rs_cc_dir_of "$1")" 2>/dev/null)
    tsid=""; [[ -n "${2:-}" ]] && tsid=$(basename "$2" .jsonl)
    [[ -n "$sid" ]] && cands+=("$d/$sid.json" "$d/$sid.perm.json")
    [[ -n "$tsid" && "$tsid" != "$sid" ]] && cands+=("$d/$tsid.json" "$d/$tsid.perm.json")
    for f in ${cands[@]+"${cands[@]}"}; do
        [[ -f "$f" ]] || continue
        line=""; { read -r line < "$f" || [[ -n "$line" ]]; } 2>/dev/null || continue
        [[ "$line" =~ \"pid\":[[:space:]]*([0-9]+) ]] && kill -0 "${BASH_REMATCH[1]}" 2>/dev/null || continue
        if [[ "$f" == *.perm.json ]]; then RS_HOLD_WHAT="a tool permission"; else RS_HOLD_WHAT="a question"; fi
        return 0
    done
    RS_HOLD_WHAT=""; return 1
}

# rs_afk_relay_holds <transcript> — 0 while $AFD_MSG_DIR/.console/<sid> (sid = the transcript's name) names a live
# relay pid: the transcript's dangling AskUserQuestion is the AFK relay's Telegram wait, not a picker (CFG-1363).
# The record's own status "waiting" is never overridden by this (a real picker may be up beside it). Since CFG-1746 this
# is consulted only when no hook holds the question for AFOS (rs_hook_holds): afd-ask.sh opens the console slot for an AFOS
# hold too, and there a typed line never answers — it closes the question.
rs_afk_relay_holds() {
    local sid s pid
    sid=$(basename "$1" .jsonl); s="${AFD_MSG_DIR:-$HOME/.afd-msgs}/.console/$sid"
    [[ -n "$sid" && -f "$s" ]] || return 1
    read -r pid _ < "$s" 2>/dev/null || return 1
    [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null
}

# rs_ask_pending <transcript> — 0 when the transcript's tail (RS_ASK_TAIL bytes) holds an AskUserQuestion tool_use
# with no tool_result for its id after it. That tool only ever waits for the user, so a dangling one IS an open
# question (localva 2026-11-30: tool_use 20:01:10Z, tool_result 20:48:58Z). Unreadable or unparsable: 1.
rs_ask_pending() {
    [[ -r "$1" ]] || return 1
    tail -c "${RS_ASK_TAIL:-262144}" "$1" 2>/dev/null | python3 -I -c 'import json, sys
asked, answered = [], set()
for line in sys.stdin:
    try: d = json.loads(line)
    except Exception: continue
    m = d.get("message")
    c = m.get("content") if isinstance(m, dict) else None
    if not isinstance(c, list): continue
    for x in c:
        if not isinstance(x, dict): continue
        if x.get("type") == "tool_use" and x.get("name") == "AskUserQuestion": asked.append(x.get("id"))
        elif x.get("type") == "tool_result": answered.add(x.get("tool_use_id"))
sys.exit(0 if any(i and i not in answered for i in asked) else 1)' 2>/dev/null
}

# rs_clear_input <pid> [target] — empty the target's input line: Ctrl+K × RS_CLEAR_PRESSES, then Ctrl+U ×
# the same, in writes of at most RS_CLEAR_BATCH keys RS_CLEAR_GAP apart (tmux key names / Konsole sendText;
# WSL: tty-inject.py --clear N, which writes the same way). [target]: rs_input_target's answer, resolved
# here when absent. 3 when there is no input target. Never call it while rs_dialog_up: a selector would
# get the keys.
rs_clear_input() {
    rs_gate_armed "$1" || return 3   # CFG-1083 F1: a clearing key is a key
    local t keys first=1; t="${2:-$(rs_input_target "$1")}"; set -- "$1" $t
    case "$2" in
        wsl) $RS_INJECT "$RS_INJECTOR" --expect-pid "$1" --clear "$RS_CLEAR_PRESSES" --no-cr "$3"; return ;;
        tmux|konsole) ;;
        *) return 3 ;;
    esac
    [[ "$2" == tmux ]] && rs_alive "$1" && rs_tmux_box_empty "$3" && return 0   # Q-1670-FLOOR: nothing to clear, ~1.6 s saved
    while read -r -a keys; do
        (( first )) || sleep "$RS_CLEAR_GAP"; first=0
        rs_alive "$1" || return 3   # a pre-resolved pane/tab outlives its claude
        if [[ "$2" == tmux ]]; then "$RS_TMUX" send-keys -t "$3" "${keys[@]}" || return
        else "$RS_QDBUS" "$3" "$4" org.kde.konsole.Session.sendText "$(rs_key_bytes "${keys[@]}")" >/dev/null || return; fi
    done < <(rs_clear_batches)
}

# rs_tmux_box_empty <pane> — 0 only when the pane's bottom input box is certainly empty: its last `❯` line has nothing
# after the prompt (spaces or no-break spaces) and sits alone between two rules (Q-1670-FLOOR, the user 2026-12-22 "Fix + skip
# empty clear"). Text, a placeholder (capture-pane drops its dim colour), a second line, no box, or a failed capture: 1,
# and the caller clears as before.
rs_tmux_box_empty() { "$RS_TMUX" capture-pane -p -t "$1" 2>/dev/null | rs_box_empty_text; }
# rs_box_empty_text — the same judgement on screen text from stdin (CFG-1765: remote-session-nudge.sh reads the pane ONCE and
# hands that text to every check instead of capturing per check)
rs_box_empty_text() {
    python3 -I -c 'import sys
rule = lambda l: len(l.strip()) >= 10 and set(l.strip()) <= set("─━")
lines = sys.stdin.read().splitlines()
for i in range(len(lines) - 1, 0, -1):
    if lines[i].startswith("❯"):
        ok = i + 1 < len(lines) and rule(lines[i - 1]) and rule(lines[i + 1]) and not lines[i][1:].replace(" ", " ").strip()
        sys.exit(0 if ok else 1)
sys.exit(1)'
}

# rs_clear_batches — the clear's writes, one line each: at most RS_CLEAR_BATCH tmux key names, the
# RS_CLEAR_PRESSES × C-k first, then as many C-u
rs_clear_batches() {
    local i n="$RS_CLEAR_PRESSES" line=()
    for (( i = 0; i < 2 * n; i++ )); do
        if (( i < n )); then line+=(C-k); else line+=(C-u); fi
        (( ${#line[@]} >= RS_CLEAR_BATCH )) && { echo "${line[*]}"; line=(); }
    done
    (( ${#line[@]} )) && echo "${line[*]}"
    return 0
}

# rs_key_bytes <key name>... — the bytes Konsole's sendText needs for C-k / C-u
rs_key_bytes() { local k s=""; for k; do if [[ "$k" == C-k ]]; then s+=$'\x0b'; else s+=$'\x15'; fi; done; printf '%s' "$s"; }

# rs_prompt_state <transcript> <offset> <text> — echo what the transcript records of <text> after byte
# <offset>. "submitted": a user prompt (a string or text blocks; not isMeta, not a tool result) that IS
# the text (whitespace-trimmed), or holds it as one whole line once an enqueue of exactly the text was
# seen (a busy session sends its queued prompts as one, a line each); a /command counts by its
# <command-name>. "queued": CC's queue-operation "enqueue" of exactly the text (a busy session queues the
# prompt and writes the user message when its turn ends) not withdrawn by a later "popAll" (the queue
# pulled back into the input box). "merged": a prompt or enqueue holding the text with more — a longer
# line that starts or ends with it, or other lines around it that no enqueue of ours explains: what sat
# in the input box went out with it ("yes" sent, "yesterday's report" recorded is merged too: never
# confirmed). "none" otherwise, and without a transcript. Lines before <offset> never count.
rs_prompt_state() {
    [[ -f "$1" ]] || { echo none; return 0; }
    tail -c +"$(( $2 + 1 ))" "$1" 2>/dev/null | python3 -I -c 'import json,sys,difflib,re
want = sys.argv[1].strip()
# CC 2.1.348 records a long bracketed paste wrapped: <pasted_content id="X">\n<text>\n</pasted_content id="X"> (2026-12-23)
WRAP = re.compile(r"\s*<pasted_content id=\"([^\"]*)\">\n(.*)\n</pasted_content id=\"\1\">\s*", re.S)
def unwrap(t):
    m = WRAP.fullmatch(t) if isinstance(t, str) else None
    return m.group(2) if m else t
cmd = "<command-name>%s</command-name>" % want.split()[0] if want.startswith("/") else None
def exact(t):
    return isinstance(t, str) and (t.strip() == want or bool(cmd and cmd in t))
def a_line(t):
    return isinstance(t, str) and any(l.strip() == want for l in t.splitlines())
def mixed(t):
    if not isinstance(t, str): return False
    return any(l.strip() != want and (l.strip().startswith(want) or l.strip().endswith(want)) for l in t.splitlines())
def near(t):   # CFG-1564: the line went out with a character or two lost or changed on the way
    if not isinstance(t, str) or len(want) < 20: return False
    return any(l.strip() != want and abs(len(l.strip()) - len(want)) <= max(3, len(want) // 20)
               and difflib.SequenceMatcher(None, want, l.strip()).ratio() >= 0.95 for l in [t] + t.splitlines())
def texts(d):
    if d.get("type") != "user" or d.get("isMeta"): return []
    c = (d.get("message") or {}).get("content")
    if isinstance(c, str): return [unwrap(c)]
    if not isinstance(c, list): return []
    blocks = [b for b in c if isinstance(b, dict)]
    if any(b.get("type") == "tool_result" for b in blocks): return []
    return [unwrap(b.get("text")) for b in blocks if b.get("type") == "text"]
queued = merged = altered = False
for line in sys.stdin:
    try: d = json.loads(line)
    except Exception: continue
    if not isinstance(d, dict): continue
    if d.get("type") == "queue-operation":
        op, c = d.get("operation"), unwrap(d.get("content"))
        if op == "enqueue" and exact(c): queued = True
        elif op == "enqueue" and (a_line(c) or mixed(c)): merged = True
        elif op == "enqueue" and near(c): altered = True
        elif op == "popAll": queued = False
        continue
    ts = texts(d)
    if any(exact(t) or (queued and a_line(t)) for t in ts): print("submitted"); sys.exit(0)
    if any(a_line(t) or mixed(t) for t in ts): merged = True
    elif any(near(t) for t in ts): altered = True
print("queued" if queued else "merged" if merged else "altered" if altered else "none")' "$3"
}

# rs_prompt_submitted <transcript> <offset> <text> — 0 when rs_prompt_state is submitted or queued
rs_prompt_submitted() { case "$(rs_prompt_state "$@")" in submitted|queued) return 0 ;; esac; return 1; }

# rs_wait_submitted <pid> <text> <base-transcript> <base-offset> <seconds> — poll rs_prompt_state into
# RS_SUBMIT_STATE: 0 submitted or queued, 2 merged (that prompt is out: stop), 1 neither within
# <seconds> (0 = one read). The transcript is re-resolved every poll: a NEW session (or one just
# /clear-ed) creates its file with the first prompt, so a file other than the base one is read from 0.
rs_wait_submitted() {
    local end=$(( SECONDS + $5 )) tr off
    while :; do
        if tr=$(rs_transcript_of "$1"); then
            off=0; [[ "$tr" == "$3" ]] && off="$4"
            RS_SUBMIT_STATE=$(rs_prompt_state "$tr" "$off" "$2")
            case "$RS_SUBMIT_STATE" in submitted|queued) return 0 ;; merged|altered) return 2 ;; esac
        fi
        (( SECONDS >= end )) && return 1
        sleep "$RS_POLL"
    done
}

# rs_submit_line <pid> <text> — submit ONE line: refused while a dialog is up; the input line cleared,
# the text typed, RS_KEY_GAP, Enter as a SEPARATE keystroke (twice more if the transcript does not record
# it), and a clean give-up. 0 confirmed: RS_SUBMIT_STATE "submitted" (a user prompt) or "queued" (a busy
# session holds it — not run yet), RS_SUBMIT_TRIES = Enter presses. 2 blank or multi-line text (a control
# character would act as a keystroke on the tmux/Konsole paths). 3 the text not typed (a dialog is up —
# before the clear or once it ran —, no input target, or the line could not be cleared first). 4 typed
# but NOT submitted as sent — and our text is not left in the input box (rs_submit_giveup). Every failure
# sets RS_REASON and prints it to stderr; a 4 says to read the target's transcript before any resend.
rs_submit_line() {
    local pid="$1" text="$2" base="" boff=0 rc
    RS_REASON="" RS_SUBMIT_TRIES=0 RS_SUBMIT_STATE=none RS_SUBMIT_TARGET=none RS_SUBMIT_NOTRANSCRIPT=0
    base=$(rs_transcript_of "$pid") && boff=$(stat -c %s "$base" 2>/dev/null || echo 0)   # read-only, before the guard
    rs_submit_refusal "$pid" "$text"; rc=$?
    (( rc == 0 )) && { rs_submit_type "$pid" "$text" "$RS_SUBMIT_TARGET" || rc=3; }
    if (( rc == 0 )); then
        rs_submit_enter "$pid" "$text" "$base" "$boff" "$RS_SUBMIT_TARGET" && return 0
        # no transcript to judge by: the line may be in, so nothing is cleared (rs_submit_first_wait)
        (( RS_SUBMIT_NOTRANSCRIPT )) || { rs_submit_giveup "$pid" "$text" "$base" "$boff" "$RS_SUBMIT_TARGET" && return 0; }
        rc=4
    fi
    echo "remote-session: $RS_REASON" >&2
    return "$rc"
}

# rs_submit_refusal <pid> <text> — 0 when <text> may be typed into <pid> now; else RS_REASON and 2
# (blank or multi-line text, or a /logout line — CFG-1547, rs_logout_line) or 3 (a dialog is up). Nothing is typed
# either way. A text that may be typed has its input target resolved into RS_SUBMIT_TARGET BEFORE the dialog guard
# is read (rs_input_target).
rs_submit_refusal() {
    if [[ -z "${2//[[:space:]]/}" ]]; then RS_REASON="nothing to submit (blank text) — nothing typed"; return 2; fi
    if [[ "$2" == *[[:cntrl:]]* ]]; then
        RS_REASON="refused: the text contains a control character (a prompt is one line) — nothing typed"; return 2
    fi
    if rs_logout_line "$2"; then RS_REASON="refused: $RS_LOGOUT_WHY — nothing typed"; return 2; fi
    RS_SUBMIT_TARGET=$(rs_input_target "$1")
    rs_dialog_up "$1" || return 0
    RS_REASON="refused: pid $1 shows a dialog (${RS_DIALOG_EVIDENCE:-record status waiting}), whose selector acts on single keys — nothing typed"
    return 3
}

# rs_submit_type <pid> <text> [target] — clear the input line, then type the text (no Enter), each followed
# by RS_KEY_GAP so no write joins the next one in a read. The dialog guard is read again right before the
# text: one that came up during the clear or the gap gets no character of it — nor, for a long text, one that
# comes up while it is typed (rs_type_long: the rest is not typed, what was is cleared once the dialog closed).
# [target]: rs_input_target, resolved by the caller before its first guard read. 1 + RS_REASON when the text is
# not typed (that dialog, or a key that cannot be delivered; a partly typed text is cleared again).
rs_submit_type() {
    local rc
    rs_clear_input "$1" "${3:-}"; rc=$?
    if (( rc )); then
        RS_REASON="could not clear the input line of pid $1 (rc $rc: no input target, or the injector refused) — nothing typed"
        return 1
    fi
    sleep "$RS_KEY_GAP"
    if rs_dialog_up "$1"; then
        RS_REASON="refused: pid $1 showed a dialog (${RS_DIALOG_EVIDENCE:-record status waiting}) once its input line was cleared, and its selector acts on single keys — the text was NOT typed"
        return 1
    fi
    RS_TYPE_STOPPED=""
    rs_type_text "$1" "$2" "${3:-}"; rc=$?
    if [[ -n "$RS_TYPE_STOPPED" ]]; then
        RS_REASON="refused: pid $1 showed a dialog (${RS_DIALOG_EVIDENCE:-record status waiting}) while the text was typed (${RS_TYPE_STOPPED% *} of ${RS_TYPE_STOPPED#* } characters in), and its selector acts on single keys — the rest was NOT typed, Enter NOT pressed; $(rs_giveup_clear "$1" "${3:-}")"
        return 1
    fi
    if (( rc )); then
        RS_REASON="could not type into pid $1 (rc $rc: no input target, or the injector refused) — nothing submitted; $(rs_submit_clear_note "$1" "${3:-}")"
        return 1
    fi
    sleep "$RS_KEY_GAP"
}

# rs_text_long <text> — 0 when <text> is RS_TEXT_LONG UTF-8 bytes or more (Claude Code's one-token read: tty-inject.py)
rs_text_long() { local LC_ALL=C; (( ${#1} >= RS_TEXT_LONG )); }

# rs_tmux_literal <pane> <text> — <text> into a tmux pane byte for byte (CFG-1564). Measured on tmux 3.4:
# `send-keys -l "-llm …"` fails ("unknown flag -m": a write starting with '-' is read as flags), and a write
# ENDING in ';' loses it (tmux's command separator; a trailing '\;' becomes ';'). So the options end with --,
# and a trailing run of ';' / '\' goes as hex (-H), which tmux never parses. rc of the failing send-keys.
rs_tmux_literal() {
    local body="$2" tail="" hex=() i c
    while [[ -n "$body" && ( "${body: -1}" == ";" || "${body: -1}" == "\\" ) ]]; do tail="${body: -1}$tail"; body="${body:0:${#body}-1}"; done
    if [[ -n "$body" ]]; then "$RS_TMUX" send-keys -t "$1" -l -- "$body" || return; fi   # RS_TMUX_LITERAL_IMPL
    (( ${#tail} )) || return 0
    for (( i = 0; i < ${#tail}; i++ )); do c="${tail:i:1}"; [[ "$c" == ";" ]] && hex+=(3b) || hex+=(5c); done
    "$RS_TMUX" send-keys -t "$1" -H "${hex[@]}"
}

# rs_tmux_paste <pane> <text> — <text> into a tmux pane as ONE bracketed paste (CFG-1670 / CFG-1692). The text goes into a
# private tmux buffer from stdin (load-buffer -: never an argument, never a file), and paste-buffer -p writes it to the
# pane in one go, between the bracketed-paste markers ESC[200~ … ESC[201~ when the pane's application has turned that
# mode on (Claude Code has: a pasted multi-line text reaches it as text, not as Enters), so no byte of it is a key and
# tmux's command parser never sees it (no '-', ';' or '\' case, unlike send-keys — rs_tmux_literal). -d deletes the
# buffer as it is pasted: the text stays in no buffer list another pane could paste from. rc of the failing tmux
# command; a buffer loaded but not pasted is deleted.
rs_tmux_paste() {
    local buf="rs-paste-$$-$RANDOM" rc
    printf '%s' "$2" | "$RS_TMUX" load-buffer -b "$buf" - || return
    "$RS_TMUX" paste-buffer -d -p -b "$buf" -t "$1" && return 0
    rc=$?; "$RS_TMUX" delete-buffer -b "$buf" 2>/dev/null; return "$rc"
}

# rs_type_long <pid> <text> <kind> <a> [b] — a long <text> into the input box (rs_type_text's dispatch; kind tmux / konsole
# / wsl). tmux: ONE bracketed paste (rs_tmux_paste) after a liveness check — the caller's guard read came right before it.
# Konsole / WSL: the dialog path's short writes, ~0.1 s apart — Konsole RS_TEXT_CHUNK_CHARS characters each (default 15,
# under 64 bytes for any UTF-8), each after a liveness check (a pre-resolved tab outlives its claude); WSL one
# tty-inject.py --chunk RS_TEXT_CHUNK_BYTES (default 32) call per segment, which re-verifies the pid before every write.
# The text goes in segments of RS_TEXT_GUARD_WRITES writes; before each segment after the first the dialog guard is read
# again (the caller read it right before the first). 0 typed; a dialog → RS_TYPE_STOPPED "<characters typed> <in all>"
# and 1, the rest not typed; 3 no target or the pid gone; else the failing write's rc. Sliced by characters under any
# locale: a C locale would slice bytes, cutting a character in two (tty-inject.py cannot encode half of one).
rs_type_long() {
    local i j n="${RS_TEXT_CHUNK_CHARS:-15}" b="${RS_TEXT_CHUNK_BYTES:-32}" gap="${RS_TEXT_CHUNK_GAP:-0.1}" seg s u=$'\xc3\xa4'
    (( ${#u} == 1 )) || { local LC_ALL; { LC_ALL=C.UTF-8; } 2>/dev/null; }   # ä is one character only under UTF-8
    RS_TYPE_STOPPED=""
    case "$3" in
        tmux)    rs_alive "$1" || return 3; rs_tmux_paste "$4" "$2"; return ;;
        konsole) seg=$(( RS_TEXT_GUARD_WRITES * n )) ;;
        wsl)     seg=$(( RS_TEXT_GUARD_WRITES * b )) ;;
        *)       return 3 ;;
    esac
    for (( i = 0; i < ${#2}; i += seg )); do
        s="${2:i:seg}"
        if (( i )); then
            sleep "$gap"
            if rs_dialog_up "$1"; then RS_TYPE_STOPPED="$i ${#2}"; return 1; fi
        fi
        if [[ "$3" == wsl ]]; then $RS_INJECT "$RS_INJECTOR" --expect-pid "$1" --no-cr --chunk "$b" "$4" "$s" || return; continue; fi
        for (( j = 0; j < ${#s}; j += n )); do
            (( j )) && sleep "$gap"
            rs_alive "$1" || return 3
            "$RS_QDBUS" "$4" "$5" org.kde.konsole.Session.sendText "${s:j:n}" >/dev/null || return
        done
    done
}

# rs_submit_enter <pid> <text> <base> <boff> [target] — Enter as a separate keystroke, up to three times,
# each followed by RS_SUBMIT_WAIT seconds of reading the transcript. 0 confirmed (RS_SUBMIT_STATE submitted
# or queued); 1 + RS_REASON otherwise. Never pressed into a dialog that came up after the text; not retried
# once the text went out merged, nor when Enter cannot be delivered, nor while the session has NO transcript
# at all (its file comes with its first processed prompt: rs_submit_first_wait waits for it instead).
rs_submit_enter() {
    local try rc
    for try in 1 2 3; do
        if rs_dialog_up "$1"; then
            RS_REASON="typed but NOT submitted into pid $1: a dialog came up after the text was typed (${RS_DIALOG_EVIDENCE:-status waiting}), Enter not pressed"
            return 1
        fi
        rs_press_enter "$1" "${5:-}" || { RS_REASON="typed but NOT submitted into pid $1: Enter could not be delivered"; return 1; }
        RS_SUBMIT_TRIES=$try
        rs_wait_submitted "$1" "$2" "$3" "$4" "$RS_SUBMIT_WAIT"; rc=$?
        (( rc == 0 )) && return 0
        (( rc == 2 )) && { RS_REASON=$(rs_merged_why "$1"); return 1; }
        rs_transcript_of "$1" >/dev/null 2>&1 || { rs_submit_first_wait "$1" "$2" "$3" "$4"; return; }
        RS_REASON="typed but NOT submitted into pid $1: no user prompt equal to the text, and no queued one, in its transcript after $try Enter press(es)"
    done
    return 1
}

# rs_submit_first_wait <pid> <text> <base> <boff> — the session has no transcript (new, or just /clear-ed:
# the file comes with its first processed prompt, after its SessionStart hooks — CFG-1043 data point 1).
# Wait up to RS_SUBMIT_FIRST_WAIT for it, pressing nothing. 0 confirmed; 1 + RS_REASON otherwise, with
# RS_SUBMIT_NOTRANSCRIPT=1: the Enter may have been taken, so the caller presses and clears nothing more.
rs_submit_first_wait() {
    local rc sid
    rs_wait_submitted "$1" "$2" "$3" "$4" "$RS_SUBMIT_FIRST_WAIT"; rc=$?
    (( rc == 0 )) && return 0
    RS_SUBMIT_NOTRANSCRIPT=1
    (( rc == 2 )) && { RS_REASON=$(rs_merged_why "$1"); return 1; }
    sid=$(rs_session_field "$1" sessionId "$(rs_cc_dir_of "$1")")
    if rs_transcript_of "$1" >/dev/null 2>&1; then
        RS_REASON="typed and entered into pid $1, but its transcript (session ${sid:-?}), which appeared only now, does not record the line — Enter NOT pressed again and the input line NOT cleared; read that transcript before any resend"
    else
        RS_REASON="typed and entered into pid $1, but no transcript appeared for its session ${sid:-?} within ${RS_SUBMIT_FIRST_WAIT}s (a new or just-/clear-ed session writes it with its first processed prompt, after its SessionStart hooks) — the line may have been submitted: Enter NOT pressed again and the input line NOT cleared; read its transcript before any resend"
    fi
    return 1
}

rs_merged_why() {
    [[ "${RS_SUBMIT_STATE:-}" == altered ]] && { echo "ALTERED on the way, not submitted as sent: pid $1's transcript holds a prompt (or queue entry) nearly equal to the text — a character or two lost or changed in the typing; that prompt has run (or is queued)"; return; }
    echo "MERGED, not submitted as sent: pid $1's transcript holds a prompt with the text inside a longer line — what sat in its input box went out with it, and that prompt has run (or is queued)"
}

# rs_submit_clear_note <pid> [target] — clear the input line; echo what that did, for a failure report;
# 1 not cleared. A cleared line takes its typing stamp with it (rs_unstamp: the shutdown-follow hook
# would otherwise eat the user's next real `cls`).
rs_submit_clear_note() {
    if rs_clear_input "$1" "${2:-}" >/dev/null 2>&1; then
        rs_unstamp "$1"
        echo "our text was cleared from its input line (Ctrl+K, Ctrl+U, a few keys per write)"; return 0
    fi
    echo "our text could NOT be cleared from its input line — clear it there by hand (Ctrl+U)"; return 1
}

# rs_giveup_clear <pid> [target] — our text may sit in <pid>'s input box, where the next Enter (anyone's)
# would send it, merged with whatever is typed next. Wait for a dialog to close (up to RS_DIALOG_WAIT: the
# clearing keys must not reach a selector), then clear the line. The target is resolved (when not given)
# BEFORE the guard is read, so the last read and the clear are one step apart. Echo what happened, for a
# report: 0 cleared, 1 the clear failed, 2 the dialog stayed up (nothing pressed).
rs_giveup_clear() {
    local end=$(( SECONDS + RS_DIALOG_WAIT )) t="${2:-$(rs_input_target "$1")}"
    while rs_dialog_up "$1"; do
        if (( SECONDS >= end )); then
            echo "our text is STILL in its input box behind the dialog (status waiting for ${RS_DIALOG_WAIT}s) — clear it there (Ctrl+U) before anyone presses Enter"
            return 2
        fi
        sleep "$RS_POLL"
    done
    rs_submit_clear_note "$1" "$t"
}

# ── /exit's effect (CFG-1277) ─────────────────────────────────────────────────
# A clean /exit leaves NO prompt row: Claude Code 2.1.280 records no row for the command (1 `<command-name>/exit` row
# in 271 local transcripts, from an older build) — it writes its exit-time rows instead, `cost-state`, `last-prompt`
# (the LAST real prompt), `cost-state`, `file-history-snapshot` (measured 2026-12-04: they landed at 09:53:09, the
# second the /exit was entered), removes sessions/<pid>.json, and runs its SessionEnd hooks — ~55 s on that fleet —
# before the pid goes (a relaunch's 90 s MAX_WAIT gave up 7 s before it did). A /exit that went out MERGED
# (`/exit/exit`: a draft, or a second party's text, in the box) or garbled is a user prompt row the session answers;
# one still unsent in the box leaves nothing at all.
# rs_exit_acted <transcript> <offset> — what the transcript records after byte <offset>: "prompt" (a user prompt or a
# queued one went out: the /exit did not go in cleanly), "acted" (no prompt, and Claude Code's exit-time rows: the
# /exit was taken), "quiet" (nothing that tells — a cost-state alone lands at a turn's end too; the box may still hold
# the text). No transcript: quiet.
rs_exit_acted() {
    [[ -f "$1" ]] || { echo quiet; return 0; }
    tail -c +"$(( $2 + 1 ))" "$1" 2>/dev/null | python3 -I -c 'import json,sys
acted = False
for line in sys.stdin:
    try: d = json.loads(line)
    except Exception: continue
    if not isinstance(d, dict): continue
    t = d.get("type")
    if t == "queue-operation" and d.get("operation") == "enqueue": print("prompt"); sys.exit(0)
    if t == "user" and not d.get("isMeta"):
        c = (d.get("message") or {}).get("content")
        if isinstance(c, str) or (isinstance(c, list) and not any(isinstance(b, dict) and b.get("type") == "tool_result" for b in c)):
            print("prompt"); sys.exit(0)
    if t in ("last-prompt", "file-history-snapshot"): acted = True
print("acted" if acted else "quiet")'
}

# rs_wait_exited <pid> <max> <grace> [transcript] [offset] — after /exit was entered: wait <max> s for the pid to go
# (rs_wait_gone: CC's background-work selector answered). Still alive, and the /exit was TAKEN — no dialog is up, no
# prompt went out, and Claude Code wrote its exit-time rows (rs_exit_acted) or removed the session record — then
# <grace> s more for its SessionEnd hooks, said on stderr. The driver's default grace is 120 s (RS_EXIT_GRACE): twice
# the ~55 s SessionEnd took on 2026-12-04, so a deploy or push running slow still fits, while a SessionEnd that is
# truly stuck is reported within 3.5 min of the /exit (90 + 120 s). 0 gone; 1 alive and not known to be taken (the
# caller's leftover report, as before); 2 stuck on the background-work selector; 3 taken but alive <max>+<grace> s
# later (RS_REASON: nothing of ours is in the box, nothing to clear).
rs_wait_exited() {
    local pid="$1" st why
    rs_wait_gone "$pid" "$2" && return 0
    (( RS_BG_DIALOG )) && return 2
    rs_dialog_up "$pid" && return 1
    st=$(rs_exit_acted "${4:-}" "${5:-0}")
    case "$st" in
        acted) why="its transcript holds Claude Code's exit-time rows and no prompt" ;;
        quiet) [[ -f "$(rs_cc_dir_of "$pid")/sessions/$pid.json" ]] && return 1; why="its session record is gone and no prompt went out" ;;
        *)     return 1 ;;
    esac
    echo "remote-session: /exit was taken by pid $pid ($why), still alive ${2}s later — its SessionEnd hooks run first (~55 s measured): waiting up to ${3}s more" >&2
    rs_wait_gone "$pid" "$3" && return 0
    RS_REASON="/exit was taken by pid $pid ($why), but it is still alive $(( $2 + $3 ))s after it — nothing of ours is in its input box, nothing cleared; its SessionEnd hooks may be stuck"
    return 3
}

# rs_submit_giveup <pid> <text> <base> <boff> [target] — we stop, and our text must not stay in the input
# box: rs_giveup_clear, then read the transcript once more — an Enter can land late. 0 when the prompt was
# submitted or queued after all; else 1 with RS_REASON saying what happened and to read the transcript
# before any resend.
rs_submit_giveup() {
    local why="$RS_REASON" tr cleared rc
    tr=$(rs_transcript_of "$1") || tr="none found"
    cleared=$(rs_giveup_clear "$1" "${5:-}"); rc=$?
    if (( rc == 2 )); then
        RS_REASON="$why; $cleared, and read its transcript ($tr) before sending again"
        return 1
    fi
    sleep "$RS_KEY_GAP"
    rs_wait_submitted "$1" "$2" "$3" "$4" 0; rc=$?
    (( rc == 0 )) && { RS_REASON=""; return 0; }
    (( rc == 2 )) && why=$(rs_merged_why "$1")
    RS_REASON="$why; $cleared. Read its transcript ($tr) before sending again — never resend blind"
    return 1
}
