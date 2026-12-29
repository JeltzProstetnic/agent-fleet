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
    [[ -n "$MESSAGES" ]] && printf '%s\n' "$MESSAGES" >> "$DIR/$ME.jsonl" 2>/dev/null
    release_pidfile
    exit 0
}
trap stop_quietly TERM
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
TYPED_NOTE=""
typed_deliver() {
    declare -F afd_typed_type >/dev/null || return 1
    (( ${#IDS[@]} )) || return 1
    local i row t p age r g text late fwd block labels entries=() texts=() line ordered rc chars=0 ids
    ids=$(IFS=,; echo "${IDS[*]}")
    if [[ -n "$PARKED" ]]; then afd_typed_audit "$ME" "$PARENT" "$ids" wake "a Reply to the DND-end line: its PARKED_REPLY hint goes by the wake only"; return 1; fi
    for i in "${!IDS[@]}"; do
        row=$(afd_typed_row "${IDS[i]}" 2>/dev/null) || { afd_typed_audit "$ME" "$PARENT" "$ids" wake "no accepted server copy of #${IDS[i]}"; return 1; }
        IFS=$'\x1f' read -r t p age r g text <<< "$row"
        afd_typed_fresh "$age" || { afd_typed_audit "$ME" "$PARENT" "$ids" wake "#${IDS[i]} was acknowledged ${age:+$age s ago}${age:-at no known time}, over AFD_TYPED_MAX_AGE ${AFD_TYPED_MAX_AGE:-120} s"; return 1; }
        afd_typed_target_ok "$ME" "$g" "$r" || { afd_typed_audit "$ME" "$PARENT" "$ids" wake "#${IDS[i]}: $AFD_TYPED_REASON"; return 1; }
        IFS=$'\x1f' read -r late fwd block <<< "$(afd_typed_selectors "${QLINES[i]}")"
        [[ -n "$block" ]] && { afd_typed_audit "$ME" "$PARENT" "$ids" wake "#${IDS[i]} is marked $block: that label goes by the wake"; return 1; }
        chars=$(( chars + ${#text} ))
        (( chars > ${AFD_TYPED_MAX_CHARS:-4096} )) && { afd_typed_audit "$ME" "$PARENT" "$ids" wake "his text exceeds ${AFD_TYPED_MAX_CHARS:-4096} characters: never truncated"; return 1; }
        labels=""
        [[ -n "$fwd" ]] && labels="(forwarded from Telegram #${IDS[i]})"
        [[ -n "$late" ]] && labels="${labels:+$labels }(late answer to your AFK question #$late)"
        [[ -z "$labels" && -n "$r" ]] && labels="(reply to #$r)"
        entries+=("$(afd_typed_entry "$t" "$p" "$labels" "$text")"); texts+=("$text")
    done
    line=$(afd_typed_line "$ME" "$reply_to" "${entries[@]}")
    ordered=$(printf '%s | ' "${texts[@]}"); ordered="${ordered% | }"
    trap '' TERM
    afd_typed_type "$PARENT" "$line" "$ordered" "$ME" "$ids"; rc=$?
    trap stop_quietly TERM
    if session_ending; then (( rc == 0 )) && MESSAGES=""; stop_quietly; fi
    case "$rc" in
        0) MESSAGES=""; return 0 ;;
        4) TYPED_NOTE="(CFG-1800: Telegram message(s) #${ids//,/, #} — the text above — were also typed into this session's input box as a prompt and Enter was not proven taken — ${AFD_TYPED_REASON:-no reason given}. If the same words sit in the box, they are THIS message, not a new one.)" ;;
    esac
    return 1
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
    # A waiting AskUserQuestion relay owns this project's queue (2026-10-20, #406/#408).
    if afd_question_waiting "$ME"; then nap; continue; fi
    session_ending && stop_quietly
    MESSAGES=$(afd_take_messages "$ME")
    if [[ -n "$MESSAGES" ]]; then
        session_ending && stop_quietly   # marked between the check and the take: requeue, no wake
        # One "[time] (persona: X) (label) text" each for the stderr wake; the label (redirected, forwarded, routed, late
        # answer, reply) and indented continuation lines come from afd_delivery_label (CFG-1039). A line bound to a question
        # that timed out while it was queued is labelled late ONCE here (lib-afd-asked.sh), so both routes see it — the typed
        # route reads only the label's id from the line (afd_typed_selectors), never its text.
        ENTRIES=() QLINES=() IDS=() reply_to=""
        while IFS= read -r line; do
            [[ -n "$line" ]] || continue
            [[ "$line" == *'"for_question"'* && "$line" != *'"late_answer_to"'* ]] && _afd_asked_lib && line=$(afd_asked_annotate "$line")
            { IFS=$'\x1f' read -r ts persona label; msg=$(cat); } < <(afd_delivery_label "$line" "$ME")
            id=$(afd_message_id "$line")
            QLINES+=("$line"); ENTRIES+=("[$ts] ${persona:+(persona: $persona) }${label:+$label }$msg"); IDS+=("${id:-0}")
            # CFG-1080: name the user's newest message, so the reply passes DND (afd checks #N with the server)
            [[ "$id" =~ ^[0-9]+$ ]] && (( id > ${reply_to:-0} )) && reply_to="$id"
        done <<< "$MESSAGES"
        # CFG-1430 (C1): his Reply to this project's DND-end line — the replied-to text and the one command
        PARKED=""; if declare -F parked_reply_hint >/dev/null && parked_reply_hint "$MESSAGES"; then PARKED="$PARKED_REPLY_LINE"; fi
        # CFG-1800: typed as the user's prompt when the session is idle (typed_deliver above); else the wake, as before
        if typed_deliver; then release_pidfile; exit 0; fi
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
