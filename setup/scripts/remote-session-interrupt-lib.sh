#!/usr/bin/env bash
# remote-session-interrupt-lib.sh — the `interrupt` action (CFG-1451): stop a shutdown that is running in ANOTHER session.
# In AFOS a session tab's × blinks red while its session shuts down; clicked again, "Session is already shutting down.
# Interrupt the shutdown?" → Yes runs `remote-session.sh <pid> interrupt --ordered "<the click>"`. Sourced by
# remote-session.sh; not run. Gated like every key: rs_safety_check has passed, and armed the key primitives, for the pid.
#
# A shutdown is running when one of three is true; each is stopped in its own way, in this order:
#   1. a LIVE driver (remote-session.sh end-exit / cls-restart / relaunch) holds driver.<pid> (CFG-1277) and waits to type
#      the follow-up (/exit, /clear): SIGTERM ends it — bash runs the EXIT trap rs_driver_hold set, so the marker goes with
#      it (measured 2026-12-12) — waited for up to RS_INTERRUPT_DRIVER_WAIT s (5); a driver that stays alive → 4 and nothing
#      more (two parties would type into the session)
#   2. a PENDING shutdown-follow watcher record $DIR/<pid> — the user's own `end` / `cls` armed by the prompt hook, or the
#      Stop hook's arm on a completion turn — would type the follow-up at "Shutdown complete": the record is removed, as the
#      prompt hook cancels one (sf_cancel); the watcher re-reads it before every key and stands down — no kill
#   3. the session BUSY on its shutdown turn: ONE Esc — Claude Code's own interrupt of a turn; two Escs in a row open its
#      message picker, so never a second — then up to RS_INTERRUPT_WAIT s (15) for its record to leave busy; still busy → 4,
#      the line below NOT sent (it would run as a prompt after the shutdown instead of stopping it)
# Then ONE line (RS_INTERRUPT_LINE) is submitted and confirmed as `send` is (rs_submit_line): the session learns that the
# user interrupted its shutdown and must not resume it — also when its turn had already completed ("Shutdown complete") and
# only the follow-up was stopped: a prompt after a completion voids it (the fleet's CLAUDE.md), and the session stays.
# Refused BEFORE anything is touched: a dialog on the session's screen (an Esc there answers the dialog, it does not stop
# the turn) → 3; nothing of the three and the session idle → 3 "no shutdown is running".
# The race with the Stop hook: a turn that completes between the driver's end and the Esc arms a fresh watcher; the record
# is checked again right before the line, and the line's own prompt hook cancels a pending watcher too (its typing stamp).
# A driver ended right after its Enter leaves a session that turns busy a moment later: the status is read RS_INTERRUPT_SETTLE s
# (2) after the driver's end. A line that only got QUEUED (the session busy again) is a failure (4): it would run after the turn
# it should have stopped.
# Exit codes (returned; remote-session.sh dies with RS_REASON): 0 done, 3 nothing typed, 4 the session was touched.
# Env (tests): RS_INTERRUPT_WAIT, RS_INTERRUPT_DRIVER_WAIT, RS_INTERRUPT_SETTLE, RS_INTERRUPT_LINE.

RS_INTERRUPT_LINE_DEFAULT="The user interrupted the shutdown you were running (the session tab's × in AFOS): do not resume it — this session stays open; carry on where you were before the shutdown."

rs_interrupt_note() { echo "remote-session: interrupt: $*" >&2; }

# rs_interrupt <pid> — the action; 0 done, else 3 / 4 with RS_REASON (the caller's die)
rs_interrupt() {
    local pid="$1" cc found="" rc
    RS_REASON=""; cc=$(rs_cc_dir_of "$pid")
    if rs_dialog_up "$pid"; then
        RS_REASON="pid $pid shows a dialog (${RS_DIALOG_EVIDENCE:-record status waiting}) — an Esc there would answer the dialog, not stop the turn; answer it in its console first — nothing touched"
        return 3
    fi
    if rs_driver_live "$pid"; then
        found+=" driver"; rs_interrupt_end_driver "$pid" || return 4
        sleep "${RS_INTERRUPT_SETTLE:-2}"   # a driver ended right after its Enter: the session turns busy a moment later — read it then
    fi
    if [[ -e "$(rs_follow_dir)/$pid" ]]; then found+=" watcher"; rs_interrupt_cancel_watcher "$pid"; fi
    if [[ "$(rs_session_field "$pid" status "$cc")" == busy ]]; then
        rs_interrupt_esc "$pid" "$cc" || return 4
    elif [[ -z "$found" ]]; then
        RS_REASON="no shutdown is running in pid $pid (not busy, no driver, no watcher) — nothing typed"; return 3
    else
        rs_interrupt_note "pid $pid is idle: its shutdown turn had already completed — what was stopped is the follow-up (/exit or /clear); the session stays"
    fi
    [[ -e "$(rs_follow_dir)/$pid" ]] && rs_interrupt_cancel_watcher "$pid"   # armed meanwhile by the Stop hook
    rs_submit_line "$pid" "${RS_INTERRUPT_LINE:-$RS_INTERRUPT_LINE_DEFAULT}"; rc=$?
    if (( rc )); then
        RS_REASON="${RS_REASON:-the line could not be typed into pid $pid} — not retyped; the shutdown was stopped (ended:${found:- nothing}) but the session was NOT told. $(blind_note)"
        return 4
    fi
    if [[ "${RS_SUBMIT_STATE:-}" == queued ]]; then   # the session is busy again: the line waits behind the turn it should have stopped
        RS_REASON="the line is QUEUED in pid $pid, not run — the session is busy, so its shutdown may still be going on; the stopped parts:${found:- none}. $(blind_note)"
        return 4
    fi
    echo "remote-session: interrupt done: pid $pid stays; told it the shutdown was interrupted ($(submit_word))" >&2
}

# rs_interrupt_end_driver <pid> — SIGTERM the live driver rs_driver_live named (RS_DRIVER_PID / RS_DRIVER_ACTION) and wait
# for its marker to go; 1 with RS_REASON when it is still live after RS_INTERRUPT_DRIVER_WAIT s
rs_interrupt_end_driver() {
    local pid="$1" drv="$RS_DRIVER_PID" act="$RS_DRIVER_ACTION" wait="${RS_INTERRUPT_DRIVER_WAIT:-5}" end
    kill -TERM "$drv" 2>/dev/null
    end=$(( SECONDS + wait ))
    while rs_driver_live "$pid"; do
        if (( SECONDS >= end )); then
            RS_REASON="the $act driver (pid $drv) of pid $pid did not end on SIGTERM within ${wait}s — it would still type the follow-up, so nothing typed"
            return 1
        fi
        sleep "$RS_POLL"
    done
    rs_interrupt_note "ended the $act driver (pid $drv) of pid $pid"
}

# rs_interrupt_cancel_watcher <pid> — remove the pending shutdown-follow record (the watcher stands down at its next read)
rs_interrupt_cancel_watcher() {
    local f; f="$(rs_follow_dir)/$1"
    rm -f "$f" 2>/dev/null
    rs_interrupt_note "cancelled the pending shutdown-follow watcher record of pid $1 ($f)"
}

# rs_interrupt_esc <pid> <config dir> — ONE Esc into the busy session, then wait for its record to leave busy; 1 with
# RS_REASON when the Esc could not be delivered or the session is still busy after RS_INTERRUPT_WAIT s
rs_interrupt_esc() {
    local pid="$1" cc="$2" wait="${RS_INTERRUPT_WAIT:-15}" tgt end t0=$SECONDS
    tgt=$(rs_input_target "$pid")
    if ! rs_send_key "$pid" esc "$tgt"; then
        RS_REASON="the Esc could not be delivered to pid $pid (input target: $tgt) — nothing else typed. $(blind_note)"; return 1
    fi
    end=$(( SECONDS + wait ))
    while [[ "$(rs_session_field "$pid" status "$cc")" == busy ]]; do
        if (( SECONDS >= end )); then
            RS_REASON="Esc went into pid $pid, but it is still busy ${wait}s later — the line NOT sent, no second Esc (two in a row open Claude Code's message picker). $(blind_note)"
            return 1
        fi
        rs_alive "$pid" || { RS_REASON="pid $pid is gone after the Esc. $(blind_note)"; return 1; }
        sleep "$RS_POLL"
    done
    rs_interrupt_note "Esc into pid $pid; idle after $(( SECONDS - t0 ))s"
}

# rs_interrupt_dry <pid> — the dry-run's second line: what is running now (nothing is touched)
rs_interrupt_dry() {
    local pid="$1" now=""
    rs_driver_live "$pid" && now+=" a live $RS_DRIVER_ACTION driver (pid $RS_DRIVER_PID);"
    [[ -e "$(rs_follow_dir)/$pid" ]] && now+=" a pending shutdown-follow watcher;"
    echo "  now:${now:- no driver, no watcher;} record status $(rs_session_field "$pid" status "$(rs_cc_dir_of "$pid")")"
}
