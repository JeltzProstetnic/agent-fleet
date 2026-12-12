#!/usr/bin/env bash
# Tests for remote-session.sh's `interrupt` action (CFG-1451, remote-session-interrupt-lib.sh): the session tab's × clicked
# again in AFOS while the × blinks red — "Session is already shutting down. Interrupt the shutdown?" → Yes. Layer A only:
# a fixture /proc with fake claudes (lib-remote-session-fixture.sh), a sandboxed SHUTDOWN_FOLLOW_DIR for the driver marker
# and the watcher record, and main() run in a sourced subshell with every key primitive stubbed — no real session is ever
# typed into, no real driver or watcher is signalled or cancelled (the "driver" is a sleeper this test spawns and kills).
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/lib-remote-session-fixture.sh"

suite_header "remote-session.sh interrupt — stop a running shutdown (CFG-1451)"

# ── fixtures ─────────────────────────────────────────────────────────────────
# i_setup: a fake claude (I_PID, idle, with a transcript) and the follow dir; keys and submitted lines are logged
i_setup() {
    a_setup
    export RS_POLL=0.1 RS_INTERRUPT_WAIT=1 RS_INTERRUPT_DRIVER_WAIT=2 RS_INTERRUPT_SETTLE=0.2 SHUTDOWN_FOLLOW_DIR="$TEST_TMPDIR/follow"
    export I_KEYS="$TEST_TMPDIR/keys" I_SUBMITTED="$TEST_TMPDIR/submitted"; : > "$I_KEYS"; : > "$I_SUBMITTED"
    unset I_GATE I_ESC_IDLE I_SUBMIT_RC I_QUEUED
    mkdir -p "$SHUTDOWN_FOLLOW_DIR"
    I_PID=$(a_spawn claude /dev/pts/40 /home/user/alpha claude)
    mkdir -p "$CC/projects/-alpha"; I_TR="$CC/projects/-alpha/sid-$I_PID.jsonl"; t_user "$I_TR" "hi"; t_text "$I_TR" "hello"; t_end "$I_TR"
}
i_teardown() { unset RS_POLL RS_INTERRUPT_WAIT RS_INTERRUPT_DRIVER_WAIT RS_INTERRUPT_SETTLE SHUTDOWN_FOLLOW_DIR I_KEYS I_SUBMITTED I_GATE I_ESC_IDLE I_SUBMIT_RC I_QUEUED; a_teardown; }
# i_run <args…> — main in a sourced subshell, the keys stubbed: rs_send_key logs "<pid> key:<name>" (I_ESC_IDLE=1: the Esc
# makes the session idle, as Claude Code's interrupt does), rs_submit_line logs "<pid> <line>" (I_SUBMIT_RC: its rc; I_QUEUED=1:
# the line was queued behind a busy turn); the input target is a pane. --ordered is appended (the user's click) unless I_GATE=1.
# RC, OUT, ERR.
i_run() {
    RC=0; OUT=$( ( unset TMUX; source "$RS"
        local gate=(); [[ -n "${I_GATE:-}" ]] || gate=(--ordered "fixture: the user's click")
        rs_input_target() { echo "tmux %0"; }
        rs_clear_input() { echo "$1 clear" >> "$I_KEYS"; return 0; }
        rs_send_key() { echo "$1 key:$2" >> "$I_KEYS"; [[ -n "${I_ESC_IDLE:-}" ]] && r_status "$1" idle; return 0; }
        rs_submit_line() { echo "$1 $2" >> "$I_SUBMITTED"; RS_SUBMIT_TRIES=1; RS_SUBMIT_STATE="${I_QUEUED:+queued}"; RS_SUBMIT_STATE="${RS_SUBMIT_STATE:-submitted}"
            RS_REASON="typed but NOT submitted into pid $1 (stub)"; return "${I_SUBMIT_RC:-0}"; }
        RS_START_PID=1 main "$@" "${gate[@]}" ) 2> "$TEST_TMPDIR/err" ) || RC=$?
    ERR=$(cat "$TEST_TMPDIR/err")
}
i_keys() { paste -sd'|' "$I_KEYS"; }
# i_watcher — a pending shutdown-follow record for I_PID (6 lines: token, words, transcript, offset, sid, epoch), as sf_arm writes it
i_watcher() { printf '%s\n%s\n%s\n%s\n%s\n%s\n' "tok-1" "${1:-end}" "$I_TR" 0 "sid-$I_PID" "$(date +%s)" > "$SHUTDOWN_FOLLOW_DIR/$I_PID"; }

# ── the action ───────────────────────────────────────────────────────────────
test_gate() {
    i_setup; r_status "$I_PID" busy; local drv; drv=$(x_sleeper); x_driver_marker "$I_PID" "$drv" end-exit
    I_GATE=1 i_run "$I_PID" interrupt
    assert_eq 3 "$RC" "without --ordered (and no care shift) the gate refuses: $ERR"
    assert_contains "$ERR" "--ordered" "the refusal names the way"
    assert_eq "" "$(i_keys)" "no key"
    assert_eq "" "$(cat "$I_SUBMITTED")" "no line"
    kill -0 "$drv" 2>/dev/null; assert_eq 0 "$?" "the driver was not touched"
    assert_file_exists "$SHUTDOWN_FOLLOW_DIR/driver.$I_PID" "its marker stays"
    i_teardown
}
run_test "interrupt: the typing gate first — refused without --ordered, nothing touched" test_gate

test_takes_no_text() {
    i_setup
    i_run "$I_PID" interrupt "some text"
    assert_eq 2 "$RC" "interrupt takes no text → exit 2: $ERR"
    assert_contains "$ERR" "takes no text" "says so"
    assert_eq "" "$(i_keys)" "no key"
    i_teardown
}
run_test "interrupt: takes no text (exit 2 before anything)" test_takes_no_text

test_driver_and_busy() {
    i_setup; r_status "$I_PID" busy; local drv; drv=$(x_sleeper); x_driver_marker "$I_PID" "$drv" end-exit
    I_ESC_IDLE=1 i_run "$I_PID" interrupt
    assert_eq 0 "$RC" "exit 0: $ERR"
    kill -0 "$drv" 2>/dev/null; assert_eq 1 "$?" "the end-exit driver (pid $drv) was ended"
    assert_file_not_exists "$SHUTDOWN_FOLLOW_DIR/driver.$I_PID" "its marker is gone (the trap, or read as stale)"
    assert_eq "$I_PID key:esc" "$(i_keys)" "exactly ONE Esc, no clearing key (a second Esc would open Claude Code's message picker)"
    assert_eq "idle" "$(rs_session_field "$I_PID" status)" "the session left busy"
    local line; line=$(cat "$I_SUBMITTED")
    assert_contains "$line" "$I_PID " "one line submitted into the pid"
    assert_contains "$line" "interrupted" "the line says the shutdown was interrupted"
    assert_contains "$line" "not resume" "and that the session must not resume it"
    assert_contains "$ERR" "driver" "the report names the driver it stopped"
    assert_contains "$ERR" "end-exit" "and its action"
    assert_contains "$ERR" "Esc" "and the Esc"
    assert_contains "$ERR" "interrupt done" "and ends with the done line"
    i_teardown
}
run_test "interrupt: a live end-exit driver is ended, ONE Esc stops the busy turn, the session is told" test_driver_and_busy

test_watcher_and_busy() {
    i_setup; r_status "$I_PID" busy; i_watcher end
    I_ESC_IDLE=1 i_run "$I_PID" interrupt
    assert_eq 0 "$RC" "exit 0: $ERR"
    assert_file_not_exists "$SHUTDOWN_FOLLOW_DIR/$I_PID" "the pending watcher record is removed (the watcher stands down at its next poll)"
    assert_eq "$I_PID key:esc" "$(i_keys)" "one Esc"
    assert_contains "$(cat "$I_SUBMITTED")" "interrupted" "the line went in"
    assert_contains "$ERR" "watcher" "the report names the cancelled watcher"
    i_teardown
}
run_test "interrupt: the user's own \`end\` (a pending watcher, no driver): record cancelled, Esc, the line" test_watcher_and_busy

test_nothing_running() {
    i_setup
    i_run "$I_PID" interrupt
    assert_eq 3 "$RC" "idle, no driver, no watcher → exit 3: $ERR"
    assert_contains "$ERR" "no shutdown is running" "says so"
    assert_eq "" "$(i_keys)" "no key"
    assert_eq "" "$(cat "$I_SUBMITTED")" "no line"
    i_teardown
}
run_test "interrupt: nothing to interrupt → exit 3, nothing typed" test_nothing_running

test_esc_did_not_land() {
    i_setup; r_status "$I_PID" busy; local drv; drv=$(x_sleeper); x_driver_marker "$I_PID" "$drv" end-exit
    i_run "$I_PID" interrupt   # no I_ESC_IDLE: the session stays busy
    assert_eq 4 "$RC" "still busy after the Esc → exit 4: $ERR"
    assert_contains "$ERR" "still busy" "names it"
    assert_eq "$I_PID key:esc" "$(i_keys)" "the one Esc went in, no second one"
    assert_eq "" "$(cat "$I_SUBMITTED")" "the line was NOT sent (it would run as a prompt after the shutdown)"
    kill -0 "$drv" 2>/dev/null; assert_eq 1 "$?" "the driver was ended before the Esc (so no /exit follows)"
    i_teardown
}
run_test "interrupt: the Esc did not stop the turn → exit 4, the line NOT sent, no second Esc" test_esc_did_not_land

test_completed_already() {
    i_setup; local drv; drv=$(x_sleeper); x_driver_marker "$I_PID" "$drv" end-exit   # idle: its turn ended on Shutdown complete
    i_run "$I_PID" interrupt
    assert_eq 0 "$RC" "exit 0: $ERR"
    kill -0 "$drv" 2>/dev/null; assert_eq 1 "$?" "the driver was ended — no /exit follows"
    assert_eq "" "$(i_keys)" "no Esc into an idle session"
    assert_contains "$(cat "$I_SUBMITTED")" "interrupted" "the session is told (a prompt after a completion voids the shutdown)"
    assert_contains "$ERR" "completed" "the report says the shutdown had already completed"
    i_teardown
}
run_test "interrupt: the shutdown had completed, its /exit not yet typed: driver ended, no Esc, the line" test_completed_already

test_dialog_up() {
    i_setup; r_status "$I_PID" waiting; local drv; drv=$(x_sleeper); x_driver_marker "$I_PID" "$drv" end-exit
    i_run "$I_PID" interrupt
    assert_eq 3 "$RC" "a dialog is up → exit 3 before anything: $ERR"
    assert_contains "$ERR" "dialog" "names it"
    kill -0 "$drv" 2>/dev/null; assert_eq 0 "$?" "the driver was NOT touched (Esc on a permission prompt would answer it, not stop the turn)"
    assert_eq "" "$(i_keys)" "no key"
    i_teardown
}
run_test "interrupt: the session shows a dialog → refused first, nothing touched" test_dialog_up

test_driver_wont_die() {
    i_setup; r_status "$I_PID" busy
    # a marker whose "driver" ignores SIGTERM: a sleeper under a bash that traps TERM
    bash -c 'trap "" TERM; sleep 300' >/dev/null 2>&1 & local drv=$!; APIDS+=("$drv")
    x_driver_marker "$I_PID" "$drv" end-exit
    i_run "$I_PID" interrupt
    assert_eq 4 "$RC" "the driver did not end → exit 4: $ERR"
    assert_contains "$ERR" "driver" "names it"
    assert_eq "" "$(i_keys)" "no Esc while the driver lives (two parties would type)"
    assert_eq "" "$(cat "$I_SUBMITTED")" "no line"
    kill -KILL "$drv" 2>/dev/null
    i_teardown
}
run_test "interrupt: a driver that does not end on SIGTERM → exit 4, no Esc, no line" test_driver_wont_die

test_line_not_submitted() {
    i_setup; r_status "$I_PID" busy; i_watcher end
    I_ESC_IDLE=1 I_SUBMIT_RC=4 i_run "$I_PID" interrupt
    assert_eq 4 "$RC" "the line typed but not submitted → exit 4: $ERR"
    assert_contains "$ERR" "NOT submitted" "passes the reason"
    assert_contains "$ERR" "transcript" "and names the transcript to read first"
    i_teardown
}
run_test "interrupt: the Esc stopped the turn but the line was not submitted → exit 4 with the reason" test_line_not_submitted

test_line_queued() {
    i_setup; local drv; drv=$(x_sleeper); x_driver_marker "$I_PID" "$drv" end-exit   # idle when read: the driver's Enter had just gone in
    I_QUEUED=1 i_run "$I_PID" interrupt
    assert_eq 4 "$RC" "a line only QUEUED (the session busy again) → exit 4: $ERR"
    assert_contains "$ERR" "QUEUED" "says so"
    assert_contains "$ERR" "may still be going on" "and that the shutdown may go on"
    kill -0 "$drv" 2>/dev/null; assert_eq 1 "$?" "the driver was ended all the same"
    i_teardown
}
run_test "interrupt: the line got queued behind a busy turn → exit 4 (the shutdown may go on)" test_line_queued

test_dry_run() {
    i_setup; r_status "$I_PID" busy; local drv; drv=$(x_sleeper); x_driver_marker "$I_PID" "$drv" end-exit
    i_run "$I_PID" interrupt --dry-run
    assert_eq 0 "$RC" "dry-run exits 0: $ERR"
    assert_contains "$OUT" "DRY-RUN" "prints the plan"
    assert_contains "$OUT" "action=interrupt" "for this action"
    assert_contains "$OUT" "Esc" "the plan names the Esc"
    kill -0 "$drv" 2>/dev/null; assert_eq 0 "$?" "the driver lives on"
    assert_eq "" "$(i_keys)" "nothing typed"
    assert_eq "" "$(cat "$I_SUBMITTED")" "no line"
    i_teardown
}
run_test "interrupt --dry-run: the plan, nothing touched" test_dry_run

test_structure() {
    local lib="$REPO_ROOT/setup/scripts/remote-session-interrupt-lib.sh" plan="$REPO_ROOT/setup/scripts/remote-session-plan-lib.sh"
    assert_file_exists "$lib" "the interrupt lib exists"
    assert_file_exists "$plan" "the dry-run plan lib exists (print_plan moved out at the 600-line limit)"
    local n; n=$(wc -l < "$RS" | tr -d ' ')
    [[ "$n" -le 600 ]]; assert_eq 0 "$?" "remote-session.sh stays within the 600-line hard limit (measured $n)"
    bash -n "$RS"; assert_eq 0 "$?" "bash -n remote-session.sh"
    bash -n "$lib"; assert_eq 0 "$?" "bash -n interrupt lib"
    bash -n "$plan"; assert_eq 0 "$?" "bash -n plan lib"
    grep -q "^#   interrupt" "$RS"; assert_eq 0 "$?" "the action is documented in the script's header"
}
run_test "structure: the libs exist, the driver stays under 600 lines, syntax ok, the action documented" test_structure

suite_summary
