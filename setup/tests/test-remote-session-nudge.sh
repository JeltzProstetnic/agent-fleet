#!/usr/bin/env bash
# Tests for setup/scripts/remote-session-nudge.sh (CFG-1705 S4, the owner's Q-1705-REDESIGN behaviour 5): an IDLE session whose
# outbox holds a chat line is woken with ONE short fixed word plus Enter — two writes, nothing cleared, nothing waited for —
# typed through the existing gate only when the record says idle, the input box is empty and no dialog or held question is
# up; otherwise exit 3 with the reason AT ONCE (the line waits in the outbox and the tab says why; the 2026-12-23 16:33 line
# sat 63 s in the old path's RS_DIALOG_WAIT). His text itself is never typed: the session's hook reads it from the outbox.
#   fixture /proc + session records (lib-remote-session-fixture.sh a_*), a fake tmux that answers display / capture-pane and
#   logs every send-keys. No real session, no real tmux server.
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/lib-remote-session-fixture.sh"

NUDGE="$REPO_ROOT/setup/scripts/remote-session-nudge.sh"

suite_header "remote-session-nudge.sh: one word wakes an idle session (CFG-1705 S4)"

RULE="────────────────────────────────────────────────────────────────────────────────"
n_setup() {
    a_setup
    N="$TEST_TMPDIR/n"; mkdir -p "$N" "$TEST_TMPDIR/msgs/.ask" "$TEST_TMPDIR/follow"
    cat > "$N/tmux" <<'T'
#!/usr/bin/env bash
echo "$*" >> "$N_LOG"
case "$1" in
  display) echo "/dev/pts/40" ;;
  capture-pane) cat "$N_SCREEN" ;;
esac
exit 0
T
    chmod +x "$N/tmux"
    export N_LOG="$N/log" N_SCREEN="$N/screen" RS_TMUX="$N/tmux" RS_NUDGE_GAP=0 AFD_MSG_DIR="$TEST_TMPDIR/msgs"
    export SHUTDOWN_FOLLOW_DIR="$TEST_TMPDIR/follow" RS_GATE_LOG="$TEST_TMPDIR/gate.log"
    : > "$N_LOG"
    N_PID=$(a_spawn claude /dev/pts/40 /home/user/x claude)
    printf 'TMUX_PANE=%%7\0' > "$PROC/$N_PID/environ"   # rs_tmux_pane: the pane's tty is the session's
    n_screen "● done" "" "$RULE" "❯ " "$RULE" "  x [Opus] ▓░░ 21%"
}
n_teardown() { unset N_LOG N_SCREEN RS_TMUX RS_NUDGE_GAP AFD_MSG_DIR SHUTDOWN_FOLLOW_DIR RS_GATE_LOG; a_teardown; }
n_screen() { printf '%s\n' "$@" > "$N_SCREEN"; }
n_status() { printf '{"pid":%s,"sessionId":"sid-%s","status":"%s"}\n' "$N_PID" "$N_PID" "$1" > "$CC/sessions/$N_PID.json"; }
n_keys() { grep '^send-keys' "$N_LOG" | tr '\n' '|'; }
# n_nudge [word] — rs_nudge on the fixture session with the gate armed for it: "<rc> <ms>"; stderr → $TEST_TMPDIR/err
n_nudge() {
    local t0 rc=0; t0=$(date +%s%N)
    ( source "$NUDGE"; RS_GATE_OK="$N_PID"; rs_nudge "$N_PID" "${1:-}"; rc=$?; (( rc )) && echo "remote-session: $RS_REASON" >&2; exit $rc ) 2>"$TEST_TMPDIR/err" || rc=$?
    echo "$rc $(( ($(date +%s%N) - t0) / 1000000 ))"
}
n_fast() { [[ "${1#* }" -lt 1500 ]]; }   # <rc ms>: done within 1.5 s — no wait anywhere (the fixture's reads are instant)

test_idle_empty_box_two_writes() {
    n_setup
    local r; r=$(n_nudge)
    assert_eq 0 "${r%% *}" "woken: rc 0 (rc+ms: $r; err: $(cat "$TEST_TMPDIR/err"))"
    n_fast "$r"; assert_eq 0 $? "no wait: done in ${r#* } ms"
    assert_eq "send-keys -t %7 -l -- afos|send-keys -t %7 Enter|" "$(n_keys)" "exactly two writes: the word, then Enter — no clearing key"
    assert_eq 0 "$(grep -c 'C-[ku]' "$N_LOG" || true)" "nothing cleared"
    assert_contains "$(cat "$N_LOG")" "capture-pane" "the input box was read first"
    n_teardown
}
run_test "1: idle, empty box → exactly two writes ('afos', Enter), no clear, no wait" test_idle_empty_box_two_writes

test_box_not_empty_refused_at_once() {
    n_setup
    n_screen "$RULE" "❯ half a draft" "$RULE"
    local r; r=$(n_nudge)
    assert_eq 3 "${r%% *}" "not woken: rc 3 (rc+ms: $r)"
    n_fast "$r"; assert_eq 0 $? "at once — no 60-s dialog wait (${r#* } ms)"
    assert_eq "" "$(n_keys)" "no key typed over his draft"
    assert_file_contains "$TEST_TMPDIR/err" "input box is not empty" "the reason names the box"
    assert_file_contains "$TEST_TMPDIR/err" "waits in its outbox" "and that the line waits"
    n_teardown
}
run_test "2: the input box holds text → rc 3 at once, nothing typed, reason 'input box is not empty'" test_box_not_empty_refused_at_once

test_busy_record_refused() {
    n_setup
    n_status busy
    local r; r=$(n_nudge)
    assert_eq 3 "${r%% *}" "a busy session is never woken (rc $r)"
    assert_eq "" "$(n_keys)" "no key"
    assert_file_contains "$TEST_TMPDIR/err" "is busy" "the reason says busy"
    assert_file_contains "$TEST_TMPDIR/err" "next step" "and that its outbox is read at its next step"
    n_teardown
}
run_test "3: record status busy → rc 3, nothing typed (the hook delivers at its next tool step)" test_busy_record_refused

test_dialog_refused() {
    n_setup
    n_status waiting
    local r; r=$(n_nudge)
    assert_eq 3 "${r%% *}" "a dialog up → rc 3"
    assert_eq "" "$(n_keys)" "no key into a selector"
    assert_file_contains "$TEST_TMPDIR/err" "dialog" "the reason names the dialog"
    n_teardown
}
run_test "4: record status waiting (a dialog) → rc 3, nothing typed" test_dialog_refused

test_held_question_refused() {
    n_setup
    printf '{"pid": %s, "sid": "sid-%s", "project": "x", "mode": "afos", "at": 1, "tool_input": {"questions": []}}\n' "$$" "$N_PID" > "$AFD_MSG_DIR/.ask/sid-$N_PID.json"
    local r; r=$(n_nudge)
    assert_eq 3 "${r%% *}" "a question held for the user → rc 3"
    assert_eq "" "$(n_keys)" "no key: the word would have become the console answer"
    assert_file_contains "$TEST_TMPDIR/err" "question is held" "the reason"
    rm -f "$AFD_MSG_DIR/.ask/sid-$N_PID.json"
    printf '{"pid": %s, "sid": "sid-%s", "tool_name": "Bash"}\n' "$$" "$N_PID" > "$AFD_MSG_DIR/.ask/sid-$N_PID.perm.json"
    r=$(n_nudge)
    assert_eq 3 "${r%% *}" "a permission held for the user → rc 3 too"
    assert_eq "" "$(n_keys)" "no key"
    rm -f "$AFD_MSG_DIR/.ask/sid-$N_PID.perm.json"
    printf '{"pid": 4000000, "sid": "sid-%s"}\n' "$N_PID" > "$AFD_MSG_DIR/.ask/sid-$N_PID.json"   # a dead hook's leftover
    r=$(n_nudge)
    assert_eq 0 "${r%% *}" "a slot whose hook is gone is no hold (rc $r, err: $(cat "$TEST_TMPDIR/err"))"
    n_teardown
}
run_test "5: a question or permission held for the user (live slot) → rc 3; a dead hook's slot holds nothing" test_held_question_refused

test_no_pane_refused() {
    n_setup
    : > "$PROC/$N_PID/environ"   # no TMUX_PANE: no pane proves it drives the session
    local r; r=$(n_nudge)
    assert_eq 3 "${r%% *}" "no tmux pane → rc 3"
    assert_eq "" "$(n_keys)" "no key"
    assert_file_contains "$TEST_TMPDIR/err" "no tmux pane" "the reason: the box cannot be seen"
    n_teardown
}
run_test "6: no tmux pane (the box cannot be seen) → rc 3, nothing typed" test_no_pane_refused

test_script_end_to_end_with_the_gate() {
    n_setup
    local out rc=0
    out=$(bash "$NUDGE" "$N_PID" --ordered "please run the suite" 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 0 "$rc" "the script wakes the fixture session (err: $(cat "$TEST_TMPDIR/err"))"
    assert_contains "$out" "woke pid $N_PID" "stdout says so (out: $out)"
    assert_eq "send-keys -t %7 -l -- afos|send-keys -t %7 Enter|" "$(n_keys)" "two writes through the real resolve + safety check"
    assert_file_contains "$RS_GATE_LOG" "passed nudge" "the typing gate logged the pass (CFG-1028)"
    assert_file_contains "$RS_GATE_LOG" 'words="please run the suite"' "with the user's words"
    : > "$N_LOG"; rc=0
    out=$(bash "$NUDGE" "$N_PID" 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 3 "$rc" "without --ordered the gate refuses (rc $rc)"
    assert_eq "" "$(n_keys)" "nothing typed"
    assert_file_contains "$TEST_TMPDIR/err" "ordered" "the refusal names --ordered"
    : > "$N_LOG"; rc=0
    out=$(bash "$NUDGE" "$N_PID" --ordered "x" --word go 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq "send-keys -t %7 -l -- go|send-keys -t %7 Enter|" "$(n_keys)" "--word changes the word; still two writes"
    rc=0; out=$(bash "$NUDGE" 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 2 "$rc" "no target → usage, exit 2"
    : > "$N_LOG"; rc=0; out=$(bash "$NUDGE" 999999999 --ordered x 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 3 "$rc" "a pid that is not alive → refused (exit 3), nothing typed"
    assert_eq "" "$(n_keys)" "no key"
    n_teardown
}
run_test "7: the script end to end: resolve, the gate (--ordered logged; refused without), the word, exit codes" test_script_end_to_end_with_the_gate

test_structure() {
    bash -n "$NUDGE"; assert_eq 0 "$?" "bash -n passes"
    local n; n=$(wc -l < "$NUDGE" | tr -d ' ')
    [[ "$n" -le 400 ]]; assert_eq 0 $? "under the 400-line soft limit ($n lines)"
    assert_eq 0 "$(grep -c 'rs_clear_input\|rs_giveup_clear\|rs_wait_submitted\|RS_DIALOG_WAIT\|rs_submit_line' "$NUDGE" || true)" "no clear, no give-up wait, no transcript confirm — none of the typing ritual"
}
run_test "8: structure: parses, small, and carries none of the typing ritual" test_structure

suite_summary
