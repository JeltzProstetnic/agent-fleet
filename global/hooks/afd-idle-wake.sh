#!/usr/bin/env bash
# afd-idle-wake.sh — Stop hook, registered with "asyncRewake": true (CFG-777).
#
# A session reads its Telegram queue only on its own next prompt, so a message for an
# IDLE session used to wait until some other session woke it (2026-10-19: the user's @<project>
# messages sat 10+ min). This hook runs in the background after every turn: it polls
# afd, files every consumed message into its project's queue (lib-afd-msg.sh), and
# exits 2 the moment one is queued for THIS project — Claude Code then wakes the model
# with this hook's stderr. No other session has to be reading.
#
# It also records the session's crons for context-budget.sh's detectors (CFG-911), first.
# A wake also carries any AFK/DND switch made since the session's last turn (CFG-1036,
# lib-afd-mode.sh); a switch alone never wakes a session. A due automatic cls from AFOS
# (CFG-1242 S2, lib-autocls.sh) wakes an idle session with AUTO_CLS_DUE too.
# One waiter per session: a newer one (next turn) supersedes the older via a pid file.
# Exits 0 (no wake) when Claude Code is gone, when superseded, or after AFD_IDLE_MAX
# seconds; settings.json gives the hook a timeout 60 s longer than that.
# Env: AFD_IDLE_POLL (s, default 10), AFD_IDLE_MAX (s, default 43200),
#      AFD_IDLE_PARENT_PID (tests: the process standing in for Claude Code).

# _python3 (lib-portable.sh, CFG-1087): on native Windows a bare python3 can be the Microsoft Store
# stub; everywhere else it is python3, unchanged. Fallback for a hooks dir without the lib.
source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

INPUT=""
[[ -t 0 ]] || INPUT=$(timeout 2 cat 2>/dev/null)

# CFG-911: record this session's cron prompts (the payload's session_crons) so the prompt
# hook can tell a scheduled fire from typed text. Before the afd check: it needs no afd.
source "$(dirname "${BASH_SOURCE[0]}")/lib-hook-stdin.sh" 2>/dev/null && record_session_crons "$INPUT"

# CFG-1034: after an AFK question timed out, the session states its default in one line
# (AFK_DEFAULT #<id>: …); record it for `re-ask`. Only a session with such a marker spawns python.
if compgen -G "${AFD_MSG_DIR:-$HOME/.afd-msgs}/.asked-default/*" >/dev/null 2>&1 \
   && source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-asked.sh" 2>/dev/null; then
    afd_asked_capture "$INPUT"
fi

AFD_CLI="${HOME}/.local/bin/afd"
[[ -x "$AFD_CLI" ]] || exit 0
source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-msg.sh" 2>/dev/null || exit 0
# CFG-1036: a wake also carries any AFK/DND switch made since the session's last turn.
source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-mode.sh" 2>/dev/null || true
# CFG-1257: a DND that ended while this session idled wakes it when its project holds parked decisions (lib-dnd.sh);
# CFG-1430: so does the user's return (afk off, or `afx parked ask-now` after his Telegram reply while AFK is on — lib-parked.sh's
# stamp), with USER_BACK; a Reply to this project's DND-end line is delivered with a PARKED_REPLY hint (parked_reply_hint).
source "$(dirname "${BASH_SOURCE[0]}")/lib-dnd.sh" 2>/dev/null || true
# CFG-1242 S2: AFOS's automatic cls — its flag (~/.afd-autocls.d/<claude pid>, lib-autocls.sh) says the cls is due, and this
# waiter wakes the IDLE session with AUTO_CLS_DUE so it runs its own full cls; AFOS types nothing (the typing gate, CFG-1028,
# takes no advance consent). A postponed flag turns due at the end of the turn that followed the click — judged by this
# waiter's own start against the turn's stamp, so an older waiter alive through the turn never wakes mid-turn.
source "$(dirname "${BASH_SOURCE[0]}")/lib-autocls.sh" 2>/dev/null || true
# CFG-1589: the last fleet session ended — fleet-care.sh down records it as a flag (lib-fleet-care.sh), and only the
# fleet-care session's own waiter wakes it, once, with FLEET_CARE_END; it runs its own end. Nobody types into it.
source "$(dirname "${BASH_SOURCE[0]}")/lib-fleet-care.sh" 2>/dev/null || true
# CFG-1800: an IDLE session gets a Telegram message TYPED as the user's prompt (lib-afd-typed.sh → remote-session-nudge.sh
# --line, AFOS's typer) instead of this hook's exit-2 wake; without the lib every message goes by the wake, as before.
source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-typed.sh" 2>/dev/null || true
# CFG-1809 (b): a relay line (`afd relay-answer <project> --q <Q-ID>`, lib-afd-relay.sh) is judged from trusted sources and typed as
# the user's answer; without the lib relay lines stay queued (the prompt hook names them; nothing of them is ever delivered as text).
source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-relay.sh" 2>/dev/null || true
# CFG-1816: requests to fleet-care, the gateway (lib-fc-request.sh) — an idle asker is woken once with fleet-care's FC_ANSWER
# (or FC_UNREACHABLE after 15 min), fleet-care's own waiter with a new FC_REQUEST; without the lib the prompt hook delivers.
source "$(dirname "${BASH_SOURCE[0]}")/lib-fc-request.sh" 2>/dev/null || true
WAITER_START=$(date +%s)
mode_note() {
    declare -F afd_mode_check >/dev/null || return 0
    afd_mode_check "$SID"
    [[ -n "$AFD_MODE_LINES" ]] && echo "$AFD_MODE_LINES" >&2
    return 0
}

SID="nosession"; CWD="$PWD"
[[ "$INPUT" =~ \"session_id\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]] && SID="${BASH_REMATCH[1]}"
[[ "$INPUT" =~ \"cwd\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]] && CWD="${BASH_REMATCH[1]}"
ME=$(afd_project_of "$CWD" 2>/dev/null || basename "$CWD")

# The Claude Code process this waiter belongs to (lib-afd-msg.sh).
PARENT="${AFD_IDLE_PARENT_PID:-$(afd_claude_pid)}"
[[ -n "$PARENT" ]] || exit 0

DIR=$(_afd_msg_dir)
mkdir -p "$DIR/.idle" 2>/dev/null || exit 0
PIDFILE="$DIR/.idle/${SID//[^A-Za-z0-9_-]/_}.pid"
echo $$ > "$PIDFILE"

POLL="${AFD_IDLE_POLL:-10}"
DEADLINE=$(( $(date +%s) + ${AFD_IDLE_MAX:-43200} ))
# CFG-1589: fleet-care's waiter (known by its claude pid, lib-fleet-care.sh fc_is_care_pid) must stay while it is idle,
# however long: it runs to AFD_IDLE_CARE_MAX (43200 s, under settings.json's 43260 s hook timeout) and then wakes the
# session once with FLEET_CARE_RENEW, whose turn starts the next waiter, instead of leaving it without one.
CARE_WAITER=0
if declare -F fc_is_care_pid >/dev/null && fc_is_care_pid "$PARENT"; then
    CARE_WAITER=1; DEADLINE=$(( $(date +%s) + ${AFD_IDLE_CARE_MAX:-43200} ))
fi

# CFG-797: a cross-project inbox item filed after this turn ended also wakes the session,
# but only while its context use is under AFD_IDLE_INBOX_PCT % of its window (owner
# decision 2026-10-21: 45 %). Project = basename of cwd, as inbox-watch.sh derives it. Items
# already open at turn end are the baseline — the session saw them via INBOX_PENDING.
INBOX_PROJECT=$(basename "$CWD")
INBOX_LIB="${INBOX_REPO:-${CONFIG_REPO:-$HOME/cfg-agent-fleet}}/setup/scripts/inbox-lib.sh"
INBOX_ON=false
# shellcheck disable=SC1090
[[ -f "$INBOX_LIB" ]] && . "$INBOX_LIB" 2>/dev/null && command -v inbox_items_for >/dev/null && INBOX_ON=true
INBOX_BASE=""
$INBOX_ON && INBOX_BASE=$(inbox_items_for "$INBOX_PROJECT" 2>/dev/null)

# Context use in % of the window from this session's statusline sidecar; empty if unknown.
context_pct() {
    local f="${CONTEXT_BUDGET_DIR:-$HOME/.claude}/.context-budget-${SID}.json"
    [[ -f "$f" ]] || return 0
    _python3 -I -c "import json,sys; print(int(json.load(open(sys.argv[1]))['pct']))" "$f" 2>/dev/null
}

# Prints the open items for this project that were not open at turn end.
new_inbox_items() {
    $INBOX_ON || return 0
    local line
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        grep -qxF -- "$line" <<< "$INBOX_BASE" || printf '%s\n' "$line"
    done <<< "$(inbox_items_for "$INBOX_PROJECT" 2>/dev/null)"
}

# A newer turn's waiter may have written its pid since our last check; never delete
# its pidfile, or that session is left with no waiter (Fable F2).
release_pidfile() { [[ "$(cat "$PIDFILE" 2>/dev/null)" == "$$" ]] && rm -f "$PIDFILE"; }

# CFG-806: Claude Code is still alive while its SessionEnd hooks run (/exit, /clear — up to
# CLAUDE_CODE_SESSIONEND_HOOKS_TIMEOUT_MS), so an exit 2 in that window opens a new turn in a
# session the user has already left. config-auto-sync.sh marks the session as ending with
# this file and sends us SIGTERM before it does anything else; from then on nothing wakes
# the model, and a Telegram message already taken goes back to the project queue for the
# next session's prompt hook. A marker older than this waiter is an earlier life of the
# same session id (a resumed session) and is cleared, not obeyed.
ENDING="$DIR/.idle/${SID//[^A-Za-z0-9_-]/_}.ending"
rm -f "$ENDING" 2>/dev/null
MESSAGES=""
session_ending() { [[ -f "$ENDING" ]]; }
stop_quietly() {
    trap '' TERM   # CFG-1812: a second TERM never re-enters this and writes the lines twice
    [[ -n "$MESSAGES" ]] && printf '%s\n' "$MESSAGES" >> "$DIR/$ME.jsonl" 2>/dev/null
    [[ -n "${FWD_BAD:-}" ]] && printf '%s\n' "$FWD_BAD" >> "$DIR/$ME.jsonl" 2>/dev/null   # round 4 MED-A: the lines split off a forwarded batch are not lost either
    release_pidfile
    exit 0
}
trap stop_quietly TERM
# CFG-1812: moving lines between MESSAGES / FWD_BAD and the queue file is one step a TERM cannot split — stop_quietly writes what
# those variables still hold, so a TERM between "written" and "cleared" doubled a genuine forwarded order (the next Stop typed it
# twice). term_defer … term_resume: a TERM in between is noted and acted on at term_resume, once the move is complete.
TERM_SEEN=""
term_defer() { TERM_SEEN=""; trap 'TERM_SEEN=1' TERM; }
term_resume() { trap stop_quietly TERM; [[ -n "$TERM_SEEN" ]] && stop_quietly; return 0; }
# queue_put <var> — the lines in variable <var> (MESSAGES or FWD_BAD) back into this project's queue exactly once: the variable
# is cleared BEFORE the write, and a TERM during the write waits for it (never two copies, never none)
queue_put() {
    local _qp_lines="${!1}"
    [[ -n "$_qp_lines" ]] || return 0
    term_defer
    printf -v "$1" '%s' ""
    _afd_locked _afd_append_line "$DIR/$ME.jsonl" "$_qp_lines"
    term_resume
}
# sleep in the background so SIGTERM is acted on at once, not after the poll interval.
nap() { sleep "$POLL" & wait $! 2>/dev/null; }

# CFG-1800 (the owner 2026-12-29 00:37, Q-CFG-1800 "Type it as a prompt"): an IDLE session gets the taken message(s) TYPED as
# the user's prompt (lib-afd-typed.sh → remote-session-nudge.sh --line, AFOS's typer, CFG-1768) instead of the exit-2 wake:
# Claude Code's auto-mode classifier reads Stop-hook feedback as system text, not the user, and refused the action his late
# Telegram answer had authorized (a project session, 2026-12-28 23:51 / 23:56), while a typed prompt passes. Everything typed
# is read as the user speaking (risk review 2026-12-29), so the whole line comes from the SERVER's row of each message by id
# (afd message --id, the inbound shape checked — afd_typed_row: his text, its time, its persona, its reply_to) plus a fixed
# label vocabulary; the queue line (writable by any agent, CFG-1042) only selects a label and supplies a digit-validated id
# (afd_typed_selectors), and the PARKED_REPLY hint (agent-writable state) stays in the stderr wake (F2). A message is typed
# only when the server handed it out within AFD_TYPED_MAX_AGE (120 s) AND it points at this project — its @tag, or the
# [project] tag of the row it replies to, or neither (F3) — and when his text fits AFD_TYPED_MAX_CHARS (4096, Telegram's
# own limit); one message failing any check sends the WHOLE batch down the stderr route (a batch is never split, never
# doubled, never truncated). Every batch leaves one audit line in ~/.claude/logs/afk.log (afd_typed_audit, F4).
# Returns 0 = typed and taken: the messages are delivered, the caller exits 0 and the turn they start ends with a new waiter.
# 1 = not typed: the exit-2 wake carries them — busy (today's route for a running turn), a dialog, a held question, no tmux
# pane, a draft in the box, no typer, no server copy, stale, another project's, over the cap; typed but not proven taken (the
# typer's rc 4) adds TYPED_NOTE, naming the message ids, to it (F5).
# TERM is held while the typer runs (a requeue mid-typing would double a taken message); the ending marker, which SessionEnd
# writes BEFORE its TERM (config-auto-sync.sh Phase -4), is read right after: taken → nothing to requeue (the prompt is in
# the session), anything else → stop_quietly requeues as before. Uses IDS, QLINES, reply_to and PARKED of the caller.
# CFG-1809 (a) (the owner 2026-12-29, Q-1809-BUILD "Build (a) now"): a line `afd forward <project> --id N` filed (forwarded_from)
# is judged by afd_typed_fwd_ok — the server's tg_date within AFD_TYPED_FWD_MAX_AGE (6 h) instead of the 120-s acknowledgement
# (stamped when the FIRST session polled it), not already used in the consent record — and labelled "(forwarded by <from> from
# Telegram #N, sent <time> UTC)"; one whose own @tag/Reply already names this project takes the ordinary checks. It is
# type-only: the prompt hook leaves it queued (lib-afd-msg.sh afd_take_messages). Fix round (Fable review 2026-12-29, the owner
# Q-1809-FIX): MED-3 — this waiter takes ORDINARY lines first and forwarded lines (--only-forwarded) only when there were none,
# so a batch is never mixed (FWD_BATCH) and an ordinary line failing the typed checks never drags a forwarded one to the wake;
# MED-1 (Q-1809-REPLAY "Once per target") — every message this project gets is recorded in the consent record (afd_typed_record:
# forwarded-typed / typed on the typer's rc 0 or 4, wake on the stderr wake), and afd_typed_fwd_ok refuses a forward of a message
# this project already got — a repeat is DROPPED (fwd_wake_entries), another project may still get it once; MED-2 (Q-1809-WAIT
# "Wait for idle") — a typer refusal is judged by its kind (afd_typed_refusal_kind): a BUSY turn requeues and holds the lines for
# AFD_TYPED_FWD_GAP s (600; the next Stop's waiter tries at once) and never counts a try, however long — the 6-h cap is the outer
# bound; IDLE but refused (a dialog, a draft, a held question) counts ONE try per waiter (per Stop), the wake after
# AFD_TYPED_FWD_TRIES (3) or AFD_TYPED_FWD_WINDOW (1800 s); STRUCTURAL (no typer, no tmux pane, no record) falls back to the wake at
# once — each with a "forwarded-wait …" line in the AFK log. LOW-3 — a forwarded line the wake carries shows the SERVER row's
# time, persona, text and age, its sender only as a registered project (lib-afd-forward.sh deliver); LOW-4 — the audit line of a
# forwarded batch carries fwd=<ids>. Re-review round 2 (batch19): MED-1 — a telegram-late binding "#Q m<N>" exempts a forwarded late
# answer from the used-check, and the late label is typed, only when the SERVER's row of Q carries this project's tag
# (lib-afd-typed.sh _afd_typed_late_mine); the owner's answer to another project's question, planted here, is dropped unlabelled;
# LOW-1 — a delivery the consent record could not take is marked locally (typed_record → afd_typed_done_mark), so a replay is dropped.
# Round 3: a server that does not answer (for the forwarded line's row, or for the question its late binding names) never drops his
# order and never types it unverified — the batch is HELD like a busy turn (typed_fwd_hold unavailable: requeued, no try, judged again
# at the next Stop); once the server answers the ownership rule decides (typed with the label / dropped); the 6-h cap stays the outer
# bound — expired while the server is still down (by tg_date, or by the first hold's stamp when the row itself is out of reach) → the
# wake carries it without a late label, logged. Round 4 MED-A: only a forwarded line with a message id can be held — a line without one
# (or with a non-numeric one) is planted (`afd forward` always stamps the id), can neither be typed nor judged, and leaves the batch at
# the take (fwd_split_bad → FWD_BAD): it goes by the wake, the old refusal, and never holds or drags a genuine line taken with it.
TYPED_NOTE=""; FWD_HOLD_UNTIL=0; FWD_BATCH=""; FWD_BAD=""; FWD_TRIED=""; RECORDED=""
# typed_check <i> — message i of the batch: TYPED_ENTRY, TYPED_TEXT (his text), TYPED_FWD=1 when the forward route took it; 1 with TYPED_WHY
typed_check() {
    local i="$1" row t p age r g text sent id late fwd block labels="" rc=0
    TYPED_ENTRY="" TYPED_TEXT="" TYPED_WHY="" TYPED_FWD="" TYPED_HOLD=""
    IFS=$'\x1f' read -r late fwd block <<< "$(afd_typed_selectors "${QLINES[i]}")"
    if ! row=$(afd_typed_row "${IDS[i]}" 2>/dev/null); then
        TYPED_WHY="no accepted server copy of #${IDS[i]}"
        # round 3: a FORWARDED line while the server does not answer at all is HELD (TYPED_HOLD) — never judged from the queue line, never
        # dropped; round 4 MED-A: only a line with a message id can be held — one without (planted: `afd forward` always stamps it) is refused
        [[ -n "$fwd" && "${IDS[i]}" =~ ^[1-9][0-9]{0,14}$ ]] && declare -F afd_typed_server_answers >/dev/null && ! afd_typed_server_answers "${IDS[i]}" && { TYPED_HOLD=1; TYPED_WHY="the server did not answer for #${IDS[i]}: held for the next Stop"; }
        return 1
    fi
    IFS=$'\x1f' read -r t p age r g text sent id <<< "$row"
    [[ -n "$block" ]] && { TYPED_WHY="#${IDS[i]} is marked $block: that label goes by the wake"; return 1; }
    if [[ -n "$fwd" ]]; then
        afd_typed_fwd_ok "$ME" "$row" || rc=$?
        (( rc == 1 )) && { TYPED_WHY="#${IDS[i]}: $AFD_TYPED_REASON"; return 1; }
        (( rc == 3 )) && { TYPED_HOLD=1; TYPED_WHY="#${IDS[i]}: $AFD_TYPED_REASON"; return 1; }   # round 3: the server silent on its late binding's question — held
        (( rc == 0 )) && { TYPED_FWD=1; labels=$(afd_typed_fwd_label "$id" "$(afd_typed_fwd_from "${QLINES[i]}")" "$t"); }
    fi
    if [[ -z "$TYPED_FWD" ]]; then
        afd_typed_fresh "$age" || { TYPED_WHY="#${IDS[i]} was acknowledged ${age:+$age s ago}${age:-at no known time}, over AFD_TYPED_MAX_AGE ${AFD_TYPED_MAX_AGE:-120} s"; return 1; }
        afd_typed_target_ok "$ME" "$g" "$r" || { TYPED_WHY="#${IDS[i]}: $AFD_TYPED_REASON"; return 1; }
        [[ -n "$fwd" ]] && labels="(forwarded from Telegram #${IDS[i]})"
    fi
    # CFG-1784 / CFG-1804 (2): the late label only for a binding the consent record holds — never from the queue line alone — and
    # only for THIS project's question (the server's row of #late; batch19 re-review round 2 MED-1)
    [[ -n "$late" ]] && declare -F afd_typed_late_ok >/dev/null && afd_typed_late_ok "$late" "${IDS[i]}" "$ME" && labels="${labels:+$labels }(late answer to your AFK question #$late)"
    [[ -z "$labels" && -n "$r" ]] && labels="(reply to #$r)"
    TYPED_ENTRY=$(afd_typed_entry "$t" "$p" "$labels" "$text"); TYPED_TEXT="$text"
}
# typed_fwd_hold <kind> — the typer refused a forwarded batch (IDS; MED-2): structural → 1, the wake at once; busy → the batch goes
# back into the queue and is held here, no try counted, 0; idle → one try per waiter (FWD_TRIED), due (3 tries / 30 min) → 1, else
# requeued and held, 0. Each outcome leaves a "forwarded-wait" line in the AFK log ("relay-wait" for a relayed-answer batch, whose
# IDS are Q-IDs — CFG-1809 (b), relay_batch sets WAIT_WORD).
typed_fwd_hold() {
    local kind="${1:-idle}" id due="" list why="${AFD_TYPED_REASON:-no reason given}" w="${WAIT_WORD:-forwarded-wait}"
    list=$(IFS=,; echo "${IDS[*]}"); why="${why//[[:cntrl:]]/ }"
    if [[ "$kind" == structural ]]; then
        for id in "${IDS[@]}"; do afd_typed_fwd_clear "$id"; done
        _afd_fleet_log "$w project=$ME ids=$list fallback=wake why=nothing to type into: $why"
        return 1
    fi
    if [[ "$kind" == unavailable ]]; then   # round 3: the server silent — held, no try; the cap measured from the first hold bounds it
        for id in "${IDS[@]}"; do declare -F afd_typed_fwd_held >/dev/null && afd_typed_fwd_held "$id" && due=1; done
        if [[ -n "$due" ]]; then
            for id in "${IDS[@]}"; do afd_typed_fwd_clear "$id"; done
            _afd_fleet_log "$w project=$ME ids=$list fallback=wake why=held $(afd_typed_fwd_max_age) s (AFD_TYPED_FWD_MAX_AGE) while the server did not answer: $why — carried without a late label"
            return 1
        fi
    fi
    if [[ "$kind" == idle ]]; then
        for id in "${IDS[@]}"; do
            [[ " $FWD_TRIED " == *" $id "* ]] || { afd_typed_fwd_try "$id"; FWD_TRIED+=" $id"; }
            afd_typed_fwd_due "$id" && due=1
        done
        if [[ -n "$due" ]]; then
            for id in "${IDS[@]}"; do afd_typed_fwd_clear "$id"; done
            _afd_fleet_log "$w project=$ME ids=$list fallback=wake why=idle but refused ${AFD_TYPED_FWD_TRIES:-3} times or for ${AFD_TYPED_FWD_WINDOW:-1800} s: $why"
            return 1
        fi
    fi
    queue_put MESSAGES   # CFG-1812: cleared before the write, a TERM during it deferred — never typed twice at the next Stop
    FWD_HOLD_UNTIL=$(( $(date +%s) + ${AFD_TYPED_FWD_GAP:-600} ))
    _afd_fleet_log "$w project=$ME ids=$list held=requeued, typed at the next Stop ($kind: $why)"
    return 0
}
# typed_record <source> [consumed] — MED-1: this project got the batch (IDS): one consent-record line each (RECORDED=1). When the
# record cannot be written (re-review LOW-new) and the batch is gone — typed and taken, or shown by the wake ("consumed") — the local
# marker refuses a replay into this project instead (afd_typed_done_mark, re-review round 2 LOW-1), logged beside the failed record;
# the typer's rc 4 leaves it to the wake that follows, which records or marks itself.
typed_record() {
    declare -F afd_typed_record >/dev/null || return 0
    if afd_typed_record "$1" "$ME" "${IDS[@]}"; then RECORDED=1
    elif [[ -n "${2:-}" ]] && declare -F afd_typed_done_mark >/dev/null; then afd_typed_done_mark "$ME" "${IDS[@]}"; fi
    return 0
}
typed_deliver() {
    declare -F afd_typed_type >/dev/null || return 1
    (( ${#IDS[@]} )) || return 1
    local i entries=() texts=() line ordered rc chars=0 ids fwd
    ids=$(IFS=,; echo "${IDS[*]}"); fwd="${FWD_BATCH:+$ids}"; RECORDED=""
    if [[ -n "$PARKED" ]]; then afd_typed_audit "$ME" "$PARENT" "$ids" wake "a Reply to the DND-end line: its PARKED_REPLY hint goes by the wake only" "$fwd"; return 1; fi
    for i in "${!IDS[@]}"; do
        if ! typed_check "$i"; then
            # round 3: the server did not answer for a forwarded line (its row, or its late binding's question) — held like a busy
            # turn, no try counted, judged again at the next Stop; past the cap typed_fwd_hold hands it to the wake (no late label)
            if [[ -n "$TYPED_HOLD" && -n "$FWD_BATCH" ]]; then
                afd_typed_audit "$ME" "$PARENT" "$ids" hold "$TYPED_WHY" "$fwd"; AFD_TYPED_REASON="$TYPED_WHY"
                typed_fwd_hold unavailable && return 2
            else afd_typed_audit "$ME" "$PARENT" "$ids" wake "$TYPED_WHY" "$fwd"; fi
            return 1
        fi
        chars=$(( chars + ${#TYPED_TEXT} ))
        (( chars > ${AFD_TYPED_MAX_CHARS:-4096} )) && { afd_typed_audit "$ME" "$PARENT" "$ids" wake "his text exceeds ${AFD_TYPED_MAX_CHARS:-4096} characters: never truncated" "$fwd"; return 1; }
        entries+=("$TYPED_ENTRY"); texts+=("$TYPED_TEXT")
    done
    line=$(afd_typed_line "$ME" "$reply_to" "${entries[@]}")
    ordered=$(printf '%s | ' "${texts[@]}"); ordered="${ordered% | }"
    trap '' TERM
    afd_typed_type "$PARENT" "$line" "$ordered" "$ME" "$ids" "$fwd"; rc=$?
    trap stop_quietly TERM
    # MED-1: typed (or in the box, rc 4) = this project got it — recorded before anything else can happen to the batch; a record that
    # could not be written leaves RECORDED empty (re-review LOW-new, fail closed): on rc 0 the batch is consumed, so the local marker
    # stands in (round 2 LOW-1); on rc 4 the wake route that follows records (or marks) on its own
    case "$rc" in
        0) typed_record "${FWD_BATCH:+forwarded-}typed" consumed ;;
        4) typed_record "${FWD_BATCH:+forwarded-}typed" ;;
    esac
    if session_ending; then (( rc == 0 )) && MESSAGES=""; stop_quietly; fi
    case "$rc" in
        0) MESSAGES=""; [[ -n "$FWD_BATCH" ]] && for i in "${IDS[@]}"; do afd_typed_fwd_clear "$i"; done; return 0 ;;
        3) [[ -n "$FWD_BATCH" ]] && typed_fwd_hold "$AFD_TYPED_KIND" && return 2 ;;
        4) TYPED_NOTE="(CFG-1800: Telegram message(s) #${ids//,/, #} — the text above — were also typed into this session's input box as a prompt and Enter was not proven taken — ${AFD_TYPED_REASON:-no reason given}. If the same words sit in the box, they are THIS message, not a new one.)" ;;
    esac
    return 1
}
# fwd_wake_entries — LOW-3: a forwarded batch goes by the wake with each line's SERVER row (afd_typed_row: time, persona, text,
# age; the queue line's own never) and its sender only as a registered project (lib-afd-forward.sh deliver); a line this project
# already got, or one used as an IN-TIME answer (the consent record, _afd_typed_used), is DROPPED, logged (MED-1). A forwarded LATE
# answer is kept: its telegram-late binding (recorded by `afd forward` before delivery) is why it arrives labelled, never a use
# (batch19 re-review HIGH-1). Rebuilds ENTRIES, IDS and reply_to; 1 when nothing is left to wake for.
fwd_wake_entries() {
    local i row t p age r g text sent id ts persona label msg rc kept=() ids=()
    reply_to=""
    for i in "${!IDS[@]}"; do
        # a batch this waiter just recorded (typed, Enter unproven: rc 4) is not "already got" — the wake with its note IS the delivery
        if [[ -z "$RECORDED" ]] && declare -F _afd_typed_used >/dev/null; then
            _afd_typed_used "${IDS[i]}" "$ME"; rc=$?
            if (( rc == 0 )); then
                _afd_fleet_log "forwarded-wait project=$ME ids=${IDS[i]} dropped=already delivered to $ME or used as an answer (the consent record: ${AFD_TYPED_USED_WHY:-no detail})"
                afd_typed_fwd_clear "${IDS[i]}"; continue
            fi
            # round 3: past the cap with the server still silent on its late binding's question: carried, the late label withheld
            (( rc == 2 )) && _afd_fleet_log "forwarded-wait project=$ME ids=${IDS[i]} unjudged=${AFD_TYPED_USED_WHY:-the server did not answer}: carried by the wake without a late label"
        fi
        t="" p="" text="" sent="" row=""
        if declare -F afd_typed_row >/dev/null && row=$(afd_typed_row "${IDS[i]}" 2>/dev/null); then IFS=$'\x1f' read -r t p age r g text sent id <<< "$row"; fi
        { IFS=$'\x1f' read -r ts persona label; msg=$(cat); } < <(AFD_FWD_ROW="${row:+1}" AFD_FWD_SENT="$t" AFD_FWD_AGE="$sent" AFD_FWD_PERSONA="$p" AFD_FWD_TEXT="$text" afd_delivery_label "${QLINES[i]}" "$ME")
        kept+=("${ts:+[$ts] }${persona:+(persona: $persona) }${label:+$label }$msg"); ids+=("${IDS[i]}")
        [[ "${IDS[i]}" =~ ^[0-9]+$ ]] && (( IDS[i] > ${reply_to:-0} )) && reply_to="${IDS[i]}"
    done
    ENTRIES=("${kept[@]}"); IDS=("${ids[@]}")
    (( ${#ENTRIES[@]} ))
}

# fwd_split_bad — round 4 MED-A: a forwarded line whose id is not a message id (^[1-9][0-9]{0,14}$) can neither be typed (no server row)
# nor held (nothing the server could answer for): it leaves the batch into FWD_BAD and goes by the wake, so it never holds — or drags —
# a genuine line taken with it. Only bad lines → they are the batch (the old refusal: the wake at once).
fwd_split_bad() {   # CFG-1812: the split is built in locals and moved under term_defer — a TERM never sees a line in both variables
    local line good="" bad="" id
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        id=$(afd_message_id "$line")
        if [[ "$id" =~ ^[1-9][0-9]{0,14}$ ]]; then good+="$line"$'\n'; else bad+="$line"$'\n'; fi
    done <<< "$MESSAGES"
    good="${good%$'\n'}"; bad="${bad%$'\n'}"
    [[ -z "$good" ]] && { good="$bad"; bad=""; }
    term_defer; MESSAGES="$good"; FWD_BAD="$bad"; term_resume
}
# fwd_take_bad — the FWD_BAD lines join this waiter's wake: QLINES/IDS (id 0: no row, no used-check), MESSAGES (requeued on TERM)
fwd_take_bad() {
    local line
    while IFS= read -r line; do [[ -n "$line" ]] && { QLINES+=("$line"); IDS+=(0); }; done <<< "$FWD_BAD"
    term_defer; MESSAGES="${MESSAGES:+$MESSAGES$'\n'}$FWD_BAD"; FWD_BAD=""; term_resume   # CFG-1812: one move, never in both
}

# ── CFG-1809 (b): relay lines (`afd relay-answer <project> --q <Q-ID>`, lib-afd-relay.sh) ─────────────────────────────────────────
# relay_record <source> — one delivery line per verified Q-ID (IDS) this project got (once per target); the local marker when the
# consent record cannot take it (as typed_record / afd_typed_done_mark for a forwarded batch)
relay_record() {   # the key is (Q-ID, this project, the answer record's time — RELAY_OK_TIMES beside IDS): once per answer, Q-1809B-ONCE
    local i
    for i in "${!IDS[@]}"; do afd_relay_record "$1" "$ME" "${IDS[i]}" "${RELAY_OK_TIMES[i]:-}" || afd_relay_done_mark "$ME" "${IDS[i]}" "${RELAY_OK_TIMES[i]:-}"; done
    return 0
}
relay_lines() { local l; for l in "$@"; do [[ -n "$l" ]] && printf '%s\n' "$l"; done; return 0; }
# relay_batch — the relay lines taken (MESSAGES): judged from trusted sources (afd_relay_judge — the consent record, the server's
# rows or the answering session's transcript; a planted or unverifiable line is refused, a silent source held), the verified ones
# typed together as ONE prompt through the typer gate. 0 typed and taken (the caller exits 0); 2 held / requeued (a busy turn,
# a silent source — the caller naps and tries again after AFD_TYPED_FWD_GAP); 1 the wake carries RELAY_WAKE: the verified labels
# as system text when nothing could be typed into (structural) or the idle tries ran out, the RELAY_REFUSED notices (no words
# of his), TYPED_NOTE on rc 4. MESSAGES holds the not-yet-consumed lines throughout (requeued on TERM): the held ones, and the
# verified ones until they are typed or woken for.
relay_batch() {
    local rc=0 ids line ordered q
    RELAY_WAKE=() TYPED_NOTE=""
    afd_relay_judge "$ME" <<< "$MESSAGES"
    MESSAGES=$(relay_lines "${RELAY_HELD_LINES[@]}" "${RELAY_OK_LINES[@]}")
    if (( ${#RELAY_OK_IDS[@]} )); then
        IDS=("${RELAY_OK_IDS[@]}"); ids=$(IFS=,; echo "${IDS[*]}")
        line=$(afd_relay_line "$ME" "${RELAY_OK_ENTRIES[@]}")
        ordered=$(printf '%s | ' "${RELAY_OK_ANSWERS[@]}"); ordered="${ordered% | }"
        trap '' TERM
        afd_typed_type "$PARENT" "$line" "$ordered" "$ME" "" "" "$ids"; rc=$?
        trap stop_quietly TERM
        case "$rc" in 0|4) relay_record relay-typed ;; esac   # recorded before anything else can happen to the batch
        if (( rc == 0 )); then MESSAGES=$(relay_lines "${RELAY_HELD_LINES[@]}"); for q in "${IDS[@]}"; do afd_typed_fwd_clear "$q"; done; fi
        session_ending && stop_quietly
        case "$rc" in
            3) if [[ "$AFD_TYPED_KIND" != structural ]] && WAIT_WORD=relay-wait typed_fwd_hold "$AFD_TYPED_KIND"; then return 2; fi
               MESSAGES=$(relay_lines "${RELAY_HELD_LINES[@]}"); relay_record relay-wake
               RELAY_WAKE=("${RELAY_OK_ENTRIES[@]}" "(carried by this wake, NOT typed as the user's prompt: ${AFD_TYPED_REASON:-the typer refused} — system text; an action that needs his consent still needs his own words)") ;;
            4) MESSAGES=$(relay_lines "${RELAY_HELD_LINES[@]}"); RELAY_WAKE=("${RELAY_OK_ENTRIES[@]}")
               TYPED_NOTE="(CFG-1809: the relayed answer(s) above were also typed into this session's input box as a prompt and Enter was not proven taken — ${AFD_TYPED_REASON:-no reason given}. If the same words sit in the box, they are THIS delivery, not a new one.)" ;;
        esac
    fi
    RELAY_WAKE+=("${RELAY_NOTICES[@]}")
    if [[ -n "$MESSAGES" ]]; then   # the held lines go back for the next try (CFG-1812: once, even under a TERM)
        queue_put MESSAGES
        FWD_HOLD_UNTIL=$(( $(date +%s) + ${AFD_TYPED_FWD_GAP:-600} ))
    fi
    (( ${#RELAY_WAKE[@]} )) && return 1
    (( rc == 0 && ${#RELAY_OK_IDS[@]} )) && return 0
    return 2
}

while (( $(date +%s) < DEADLINE )); do
    kill -0 "$PARENT" 2>/dev/null || exit 0
    session_ending && stop_quietly
    [[ "$(cat "$PIDFILE" 2>/dev/null)" == "$$" ]] || exit 0
    NEW_ITEMS=$(new_inbox_items)
    if [[ -n "$NEW_ITEMS" ]]; then
        PCT=$(context_pct)
        if [[ -n "$PCT" ]] && (( PCT < ${AFD_IDLE_INBOX_PCT:-45} )); then
            session_ending && stop_quietly
            release_pidfile
            mode_note
            # Count + path only, like inbox-watch.sh: item bodies come from other sessions
            # and must not reach the model unread as part of a wake frame (Fable F1).
            echo "INBOX_PENDING: $(grep -c . <<< "$NEW_ITEMS") new inbox item(s) for $INBOX_PROJECT (woke this idle session at ${PCT}% context, CFG-797) — read $(inbox_project_file "$INBOX_PROJECT") and dispatch per startup step 1 now" >&2
            exit 2
        fi
        # Over threshold or unknown: no wake; the item waits for the next prompt (inbox-watch.sh).
        INBOX_BASE=$(printf '%s\n%s' "$INBOX_BASE" "$NEW_ITEMS")
    fi
    afd_route_messages "$ME" >/dev/null 2>&1
    # CFG-1257: DND ended (by the user's message anywhere) and this project holds parked decisions → wake to ask them;
    # CFG-1430: the user's return (afk off; afx parked ask-now while AFK is on) does the same (USER_BACK).
    if declare -F dnd_end_check >/dev/null && { dnd_end_check "$SID" "$CWD"; [[ -n "$DND_END_LINE" ]]; }; then
        session_ending && stop_quietly
        release_pidfile; mode_note
        echo "$DND_END_LINE" >&2
        exit 2
    fi
    # CFG-1242 S2: AFOS says this session's cls is due (and its record is idle) → wake it to run the full cls itself.
    if declare -F autocls_wake_check >/dev/null && autocls_wake_check "$SID" "$WAITER_START" "$PARENT"; then
        session_ending && stop_quietly
        release_pidfile; mode_note
        echo "$AUTOCLS_LINE" >&2
        exit 2
    fi
    # CFG-1589: this is fleet-care and its end is due → wake it once to run its own end.
    if ! session_ending && declare -F fc_end_wake_check >/dev/null && fc_end_wake_check "$PARENT"; then
        release_pidfile; mode_note
        echo "$FC_END_LINE" >&2
        exit 2
    fi
    # CFG-1816: fleet-care's answer to this session's `afx fc` request (FC_ANSWER), none within 15 min (FC_UNREACHABLE), or — for
    # fleet-care's own waiter — a new request (FC_REQUEST): each once (lib-fc-request.sh, flock + state). TERM is held from the
    # state change to the exit, so an ending session cannot swallow a delivery that was just marked.
    if ! session_ending && declare -F fc_req_check >/dev/null; then
        trap '' TERM
        if fc_req_check "$PARENT" "$CARE_WAITER"; then release_pidfile; mode_note; echo "$FC_REQ_LINES" >&2; exit 2; fi
        trap stop_quietly TERM
    fi
    # A waiting AskUserQuestion relay owns this project's queue (2026-10-20, #406/#408).
    if afd_question_waiting "$ME"; then nap; continue; fi
    session_ending && stop_quietly
    # CFG-1809 (MED-3): ordinary lines first; forwarded lines (type-only) alone, and only when there were none — never while this
    # waiter holds them after a refused try
    FWD_BATCH="" FWD_BAD="" RELAY_BATCH=""; MESSAGES=$(afd_take_messages "$ME")
    if [[ -z "$MESSAGES" ]] && (( $(date +%s) >= FWD_HOLD_UNTIL )); then
        MESSAGES=$(afd_take_messages "$ME" --only-forwarded); [[ -n "$MESSAGES" ]] && { FWD_BATCH=1; fwd_split_bad; }   # MED-A: id-less lines aside
        # CFG-1809 (b): relay lines (afd relay-answer) alone, only when there was nothing else; without lib-afd-relay.sh they stay queued
        if [[ -z "$MESSAGES" ]] && declare -F afd_relay_judge >/dev/null; then MESSAGES=$(afd_take_messages "$ME" --only-relay); [[ -n "$MESSAGES" ]] && RELAY_BATCH=1; fi
    fi
    if [[ -n "$RELAY_BATCH" ]]; then
        session_ending && stop_quietly   # marked between the check and the take: requeue, no wake
        RRC=0; relay_batch || RRC=$?
        (( RRC == 0 )) && { release_pidfile; exit 0; }
        (( RRC == 2 )) && { nap; continue; }
        release_pidfile
        mode_note
        {
            echo "=== The user's answer(s) given in another session, relayed to this project (woke this idle session, CFG-1809) ==="
            printf '%s\n' "${RELAY_WAKE[@]}"
            [[ -n "$TYPED_NOTE" ]] && echo "$TYPED_NOTE"
            echo "==="
        } >&2
        exit 2
    fi
    if [[ -n "$MESSAGES" ]]; then
        session_ending && stop_quietly   # marked between the check and the take: requeue, no wake
        # One "[time] (persona: X) (label) text" each for the stderr wake; the label (redirected, forwarded, routed, late
        # answer, reply) and indented continuation lines come from afd_delivery_label (CFG-1039). A line bound to a question
        # that timed out while it was queued is labelled late ONCE here (lib-afd-asked.sh), so both routes see it — the typed
        # route reads only the label's id from the line (afd_typed_selectors), never its text.
        ENTRIES=() QLINES=() IDS=() reply_to=""
        while IFS= read -r line; do
            [[ -n "$line" ]] || continue
            [[ "$line" == *'"for_question"'* || "$line" == *'"late_answer_to"'* ]] && _afd_asked_lib && line=$(afd_asked_annotate "$line" "$ME")   # CFG-1784: an in-time-routed line the relay never took is judged (server facts by id); the label comes from the consent record
            { IFS=$'\x1f' read -r ts persona label; msg=$(cat); } < <(afd_delivery_label "$line" "$ME")
            id=$(afd_message_id "$line")
            QLINES+=("$line"); ENTRIES+=("[$ts] ${persona:+(persona: $persona) }${label:+$label }$msg"); IDS+=("${id:-0}")
            # CFG-1080: name the user's newest message, so the reply passes DND (afd checks #N with the server)
            [[ "$id" =~ ^[0-9]+$ ]] && (( id > ${reply_to:-0} )) && reply_to="$id"
        done <<< "$MESSAGES"
        # CFG-1430 (C1): his Reply to this project's DND-end line — the replied-to text and the one command
        PARKED=""; if declare -F parked_reply_hint >/dev/null && parked_reply_hint "$MESSAGES"; then PARKED="$PARKED_REPLY_LINE"; fi
        # CFG-1800: typed as the user's prompt when the session is idle (typed_deliver above); else the wake, as before
        TRC=0; typed_deliver || TRC=$?
        # typed: the id-less lines split off the batch (MED-A) wait in the queue for the next Stop's wake
        (( TRC == 0 )) && { queue_put FWD_BAD; release_pidfile; exit 0; }   # CFG-1812: once, even under a TERM
        # CFG-1809: a forwarded batch went back into the queue for the next Stop — with id-less lines beside it, those go by the wake now
        if (( TRC == 2 )); then [[ -n "$FWD_BAD" ]] || { nap; continue; }; MESSAGES=""; QLINES=() IDS=(); fi
        [[ -n "$FWD_BAD" ]] && fwd_take_bad
        # CFG-1809 LOW-3/MED-1: a forwarded batch by the wake — server-row entries, lines this project already got dropped
        if [[ -n "$FWD_BATCH" ]] && ! fwd_wake_entries; then MESSAGES=""; nap; continue; fi
        [[ -n "$RECORDED" ]] || typed_record wake consumed   # MED-1: the wake delivered them to this project (LOW-1: the marker when the record fails)
        release_pidfile
        mode_note
        {
            echo "=== Telegram message(s) for this project (woke this idle session, CFG-777) ==="
            printf '%s\n' "${ENTRIES[@]}"
            echo "Reply via: afd notify all \"[$ME] your reply\" --channel telegram${reply_to:+ --reply-to $reply_to}"
            [[ -n "$PARKED" ]] && echo "$PARKED"
            [[ -n "$TYPED_NOTE" ]] && echo "$TYPED_NOTE"
            echo "==="
        } >&2
        exit 2
    fi
    nap
done
release_pidfile
# CFG-1589: fleet-care is never left idle without a waiter — renew through one wake (see CARE_WAITER above)
if (( CARE_WAITER )) && ! session_ending && kill -0 "$PARENT" 2>/dev/null; then echo "$FC_RENEW_LINE" >&2; exit 2; fi
exit 0
