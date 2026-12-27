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
  display) case "$*" in *pane_in_mode*) cat "$N_MODE" 2>/dev/null || echo 0 ;; *) echo "/dev/pts/40" ;; esac ;;   # CFG-1768 F3: copy mode when a test says so
  capture-pane) cat "$N_SCREEN"; [ -f "$N_SCREEN.next" ] && mv "$N_SCREEN.next" "$N_SCREEN" ;;   # the screen after this read, when a test staged one
  load-buffer) cat > "$N_LOG.buffer" ;;   # CFG-1768: a long --line goes in as ONE bracketed paste (rs_tmux_paste) — the buffer's text, kept for the test
  send-keys) case "$*" in *Enter) [ -f "$N_ENTER_FAIL" ] && exit 1 ;; esac ;;   # CFG-1768 F3: the Enter write fails when a test says so
esac
exit 0
T
    chmod +x "$N/tmux"
    export N_LOG="$N/log" N_SCREEN="$N/screen" N_MODE="$N/mode" N_ENTER_FAIL="$N/enter-fail" RS_TMUX="$N/tmux" RS_NUDGE_GAP=0 RS_NUDGE_PROOF_GAP=0 AFD_MSG_DIR="$TEST_TMPDIR/msgs"
    export SHUTDOWN_FOLLOW_DIR="$TEST_TMPDIR/follow" RS_GATE_LOG="$TEST_TMPDIR/gate.log"
    : > "$N_LOG"
    N_PID=$(a_spawn claude /dev/pts/40 /home/user/x claude)
    printf 'TMUX_PANE=%%7\0' > "$PROC/$N_PID/environ"   # rs_tmux_pane: the pane's tty is the session's
    n_screen "● done" "" "$RULE" "❯ " "$RULE" "  x [Opus] ▓░░ 21%"
}
n_teardown() { unset N_LOG N_SCREEN N_MODE N_ENTER_FAIL RS_TMUX RS_NUDGE_GAP RS_NUDGE_PROOF_GAP AFD_MSG_DIR SHUTDOWN_FOLLOW_DIR RS_GATE_LOG; a_teardown; }
n_screen() { printf '%s\n' "$@" > "$N_SCREEN"; }
n_screen_next() { printf '%s\n' "$@" > "$N_SCREEN.next"; }   # what the NEXT capture-pane after the current one shows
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

# ---- CFG-1736 / CFG-1752: a record that is not "idle" yet takes a typed line ----
# n_transcript <kind>… — the fixture session's transcript ($CC/projects/-x/sid-<pid>.jsonl) of the named rows (test-rs-turn.sh's kinds)
n_transcript() {
    mkdir -p "$CC/projects/-x"
    python3 - "$CC/projects/-x/sid-$N_PID.jsonl" "$@" <<'PY'
import json, sys
f, kinds = sys.argv[1], sys.argv[2:]
R = {
  "prompt": {"type": "user", "message": {"role": "user", "content": "run the sweep"}, "origin": {"kind": "human"}},
  "reply": {"type": "assistant", "message": {"role": "assistant", "id": "m1", "content": [{"type": "text", "text": "On it."}]}},
  "workflow": {"type": "assistant", "message": {"role": "assistant", "id": "m2", "content": [{"type": "tool_use", "id": "wf1", "name": "Workflow", "input": {"script": "export const meta = {}"}}]}},
  "bash": {"type": "assistant", "message": {"role": "assistant", "id": "m2", "content": [{"type": "tool_use", "id": "b1", "name": "Bash", "input": {"command": "ls"}}]}},
  "wf-result": {"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "wf1", "content": "started"}]}},
  "ended": {"type": "system", "subtype": "turn_duration", "durationMs": 1200, "content": "Turn duration: 1200 ms"},
  "queued": {"type": "attachment", "attachment": {"type": "queued_command", "prompt": "and this", "commandMode": "prompt", "origin": {"kind": "human"}}},
  # CFG-1775: a background agent launched asynchronously, the turn ended with it pending, its notification (real 2.1.348 shapes, test-rs-turn.sh)
  "agent": {"type": "assistant", "message": {"role": "assistant", "id": "m3", "content": [{"type": "tool_use", "id": "ag-call", "name": "Agent", "input": {"description": "gate", "run_in_background": "true", "prompt": "x"}}]}},
  "agent-launched": {"type": "user", "message": {"role": "user", "content": [{"tool_use_id": "ag-call", "type": "tool_result", "content": "Async agent launched successfully.\nagentId: ag1"}]}, "toolUseResult": {"isAsync": True, "status": "async_launched", "agentId": "ag1"}},
  "ended-pending": {"type": "system", "subtype": "turn_duration", "durationMs": 1200, "messageCount": 9, "pendingBackgroundAgentCount": 1},
  "agent-notice": {"type": "user", "message": {"role": "user", "content": "<task-notification>\n<task-id>ag1</task-id>\n<tool-use-id>ag-call</tool-use-id>\n<status>completed</status>\n</task-notification>"}, "origin": {"kind": "task-notification"}},
}
with open(f, "w", encoding="utf-8") as fh:
    for i, k in enumerate(kinds):
        fh.write(json.dumps(dict(R[k], uuid=f"r{i}", timestamp="2026-12-24T18:50:00.000Z")) + "\n")
PY
}
WF_LINE="✻ Waiting for 1 dynamic workflow to finish"
WF_ROW="  ◯ backlog-sweep-1  ▰▰▰▱▱ 1/2 · 55m50s"
# the screen measured 2026-12-24 ~18:5x (setup/tests/fixtures/cfg1752/README.md): the wait line and the progress row above an empty box
n_wf_screen() { n_screen "● Starting the sweep as a workflow." "$WF_LINE" "" "$WF_ROW" "" "$RULE" "❯ " "$RULE" "  ⏵⏵ auto mode on"; }
# CFG-1775: the COMPOSED agent-wait screen (setup/tests/fixtures/cfg1775/README.md): the wait line above the box, an agent row under the status row
AW_LINE="✻ Waiting for 2 background agents to finish"
n_aw_screen() { n_screen "● Two builders are on it." "$AW_LINE" "$RULE" "❯ " "$RULE" "  ⏵⏵ auto mode on · 2 background tasks · ↓ to manage" "" "  ● main" "  ◯ fable            Watching the gate log… 1h 31m 5s · ↓ 270.5k tokens"; }

test_shell_record_woken() {   # CFG-1736's gap: AFOS treats "shell" as idle and wakes it, but this driver refused everything but idle
    n_setup
    n_status shell
    local r; r=$(n_nudge)
    assert_eq 0 "${r%% *}" "a session with only a background shell takes the wake word (rc+ms: $r; err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq "send-keys -t %7 -l -- afos|send-keys -t %7 Enter|" "$(n_keys)" "two writes"
    n_teardown
}
run_test "9: record status shell (CFG-1736: the turn over, a background job runs) → woken like idle" test_shell_record_woken

test_busy_workflow_wait_woken() {
    n_setup
    n_status busy; n_wf_screen; n_transcript prompt reply workflow
    local r; r=$(n_nudge)
    assert_eq 0 "${r%% *}" "busy by its record, the prompt handed back while a Workflow runs: woken (rc+ms: $r; err: $(cat "$TEST_TMPDIR/err"))"
    n_fast "$r"; assert_eq 0 $? "still no wait (${r#* } ms)"
    assert_eq "send-keys -t %7 -l -- afos|send-keys -t %7 Enter|" "$(n_keys)" "two writes"
    : > "$N_LOG"; n_transcript prompt workflow wf-result reply ended
    r=$(n_nudge)
    assert_eq 0 "${r%% *}" "the Workflow returned at once and the turn ended: woken too ($r; err: $(cat "$TEST_TMPDIR/err"))"
    n_teardown
}
run_test "10: CFG-1752: record busy + the screen waits for a workflow at an idle box + the transcript's turn over → woken" test_busy_workflow_wait_woken

test_busy_workflow_screen_but_mid_turn_refused() {
    n_setup
    n_status busy; n_wf_screen
    local k r
    for k in "prompt bash" "prompt" "prompt reply workflow queued" "prompt reply workflow wf-result" "prompt workflow wf-result reply"; do
        # shellcheck disable=SC2086 — the kinds are meant to split
        n_transcript $k
        r=$(n_nudge)
        assert_eq 3 "${r%% *}" "[$k] mid-turn: refused (rc $r)"
        assert_eq "" "$(n_keys)" "[$k] nothing typed"
        assert_file_contains "$TEST_TMPDIR/err" "is busy" "[$k] the reason says busy"
    done
    n_teardown
}
run_test "11: CFG-1752: the screen waits for a workflow but the transcript is mid-turn → refused, nothing typed (the hard rule)" test_busy_workflow_screen_but_mid_turn_refused

test_busy_transcript_over_but_screen_not_waiting_refused() {
    n_setup
    n_status busy; n_transcript prompt reply workflow
    local r; r=$(n_nudge)   # n_setup's plain idle prompt: no workflow line on it
    assert_eq 3 "${r%% *}" "no 'Waiting for N dynamic workflow' on the screen: refused ($r)"
    assert_eq "" "$(n_keys)" "nothing typed"
    n_screen "$WF_LINE" "" "$WF_ROW" "✻ Cogitating… (esc to interrupt · 12s)" "$RULE" "❯ " "$RULE"
    r=$(n_nudge)
    assert_eq 3 "${r%% *}" "a spinner hint (esc to interrupt) on the screen — a turn runs: refused ($r)"
    assert_eq "" "$(n_keys)" "nothing typed"
    n_screen "$WF_LINE" "" "$WF_ROW"
    r=$(n_nudge)
    assert_eq 3 "${r%% *}" "no input box drawn under a rule: refused ($r)"
    assert_eq "" "$(n_keys)" "nothing typed"
    n_teardown
}
run_test "12: CFG-1752: the transcript at rest but the screen shows no workflow wait at an idle box → refused" test_busy_transcript_over_but_screen_not_waiting_refused

test_probe_reports_the_status_and_types_nothing() {
    n_setup
    local out rc=0
    out=$(bash "$NUDGE" "$N_PID" --probe 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq "0 idle" "$rc $out" "--probe: idle, exit 0, no --ordered needed (err: $(cat "$TEST_TMPDIR/err"))"
    n_status busy; out=$(bash "$NUDGE" "$N_PID" --probe 2>/dev/null); assert_eq busy "$out" "busy by its record, no workflow wait: busy"
    n_wf_screen; n_transcript prompt reply workflow
    out=$(bash "$NUDGE" "$N_PID" --probe 2>/dev/null)
    # CFG-1756: the workflow wait prints what its screen says about it on the line BEFORE the status — the status stays the last line
    assert_eq workflow "$(tail -n 1 <<<"$out")" "the workflow wait: workflow, the last line"
    assert_eq 2 "$(wc -l <<<"$out")" "two lines: the wait, then the status (got: $out)"
    assert_eq 'wait {"kind": "workflow", "count": 1, "name": "backlog-sweep-1", "phase": 1, "phases": 2, "runtime": "55m50s", "tokens": null}' \
        "$(head -n 1 <<<"$out")" "line 1: the wait as lib-rs-screen.py workflow reads it"
    n_transcript prompt bash
    out=$(bash "$NUDGE" "$N_PID" --probe 2>/dev/null); assert_eq busy "$out" "mid-turn: busy"
    n_status waiting; out=$(bash "$NUDGE" "$N_PID" --probe 2>/dev/null); assert_eq waiting "$out" "a dialog: waiting"
    n_status shell; out=$(bash "$NUDGE" "$N_PID" --probe 2>/dev/null); assert_eq shell "$out" "shell"
    assert_eq "" "$(n_keys)" "a probe never types"
    rc=0; out=$(bash "$NUDGE" 999999999 --probe 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq "0 none" "$rc $out" "a pid without a record: none"
    n_teardown
}
run_test "13: --probe prints the status the wake would act on (idle | shell | workflow | busy | waiting | none), read-only" test_probe_reports_the_status_and_types_nothing

RUNNING_SPINNER="✽ Orchestrating… (23m 23s · ↓ 13.5k tokens · thought for 5s)"
RUNNING_STATUS="  ⏵⏵ auto mode on · 4 background tasks · esc to interrupt · ↓ to manage"
test_workflow_final_capture_sees_a_turn_begin_refused() {   # L1 (the CFG-1752 review): the screen is read once more right before the keys
    n_setup
    n_status busy; n_wf_screen; n_transcript prompt reply workflow
    n_screen_next "$RUNNING_SPINNER" "$RULE" "❯ " "$RULE" "$RUNNING_STATUS"   # a turn begins between the status read and the keys
    local r; r=$(n_nudge)
    assert_eq 3 "${r%% *}" "the status read saw the wait, the final capture a running turn: refused ($r; err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq "" "$(n_keys)" "nothing typed"
    assert_file_contains "$TEST_TMPDIR/err" "no longer" "the reason says the screen changed"
    assert_eq 2 "$(grep -c '^capture-pane' "$N_LOG" || true)" "two reads: the status read's (shared with the box check, CFG-1765), the final one right before the keys"
    n_teardown
}
run_test "14: CFG-1752 L1: the workflow wait is re-read in the final capture right before the keys — a turn that began meanwhile refuses" test_workflow_final_capture_sees_a_turn_begin_refused

test_workflow_final_capture_sees_text_in_the_box_refused() {   # CFG-1765: the final read judges the box too — a draft typed since the shared read is never typed over
    n_setup
    n_status busy; n_wf_screen; n_transcript prompt reply workflow
    n_screen_next "$WF_LINE" "" "$WF_ROW" "" "$RULE" "❯ half a draft" "$RULE"
    local r; r=$(n_nudge)
    assert_eq 3 "${r%% *}" "the wait still shown, but text in the box at the final read: refused ($r; err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq "" "$(n_keys)" "nothing typed over his draft"
    n_teardown
}
run_test "14b: CFG-1765: the final read before the keys refuses a box that got text since the shared read" test_workflow_final_capture_sees_text_in_the_box_refused

# ---- CFG-1765 (the user 2026-12-25 14:0x: "message doesnt go through to p0 for several seconds despite session being 100% idle …
# no confirmation within 8 s — the driver is still at work"): the driver's verdict must come fast. Measured here before the fix,
# with 1,200 unrelated processes in the fixture /proc (a live machine's size): 9.7 s for an idle wake — rs_safety_check's
# rs_descendants forked a `cat` per process per round and rs_tty_sharers a `readlink` per process; AFOS's 8-s NUDGE_TIMEOUT
# passed while the word was still on its way, and the line was woken again. The whole idle wake, by pid or by name, must stay
# well under 2 s there, with ONE screen capture and no more than two python3 spawns (the transcript's open-picker read and the
# box check); the busy record's probe reads the screen once and the transcript once.
test_idle_wake_is_fast_on_a_crowded_proc() {
    n_setup
    a_crowd 1200
    for i in 1 2 3; do p=$(a_spawn claude "/dev/pts/5$i" "/home/user/other$i" claude); printf 'PWD=/home/user/other%s\0' "$i" > "$PROC/$p/environ"; done
    mkdir -p "$CC/projects/-x"; n_transcript prompt reply ended
    local oldpath="$PATH"; a_count_python "$TEST_TMPDIR/count"
    local t0 ms rc=0 out
    t0=$(date +%s%N); out=$(bash "$NUDGE" "$N_PID" --ordered "please run the suite" 2>"$TEST_TMPDIR/err") || rc=$?
    ms=$(( ($(date +%s%N) - t0) / 1000000 ))
    echo "  measured: idle wake by pid with $(ls "$PROC" | grep -c '^[0-9]') /proc entries: $ms ms, python3 spawns $(a_python_spawns), captures $(grep -c '^capture-pane' "$N_LOG" || true)"
    assert_eq 0 "$rc" "woken (err: $(cat "$TEST_TMPDIR/err"))"
    [[ "$ms" -lt 2000 ]]; assert_eq 0 $? "under 2 s by pid ($ms ms)"
    # four here: the open-picker read of the transcript, the box check, the proof read's box check after Enter (CFG-1768 F3), and
    # the tty-sharer read — the fixture's /dev/pts/40 does not exist in a test box, so rs_tty_sharers reads the links in one
    # python; live, the pty exists and bash compares inodes (test-remote-session-proc-lib.sh 4: 0 spawns, ~40 ms), so an idle wake
    # there costs three
    [[ "$(a_python_spawns)" -le 4 ]]; assert_eq 0 $? "at most four python3 spawns by pid ($(a_python_spawns): $(cut -c1-60 "$A_SPAWNS" | tr '\n' ';'))"
    assert_eq 2 "$(grep -c '^capture-pane' "$N_LOG" || true)" "two screen captures for an idle wake: the box check, the proof after Enter (CFG-1768 F3)"
    assert_eq "send-keys -t %7 -l -- afos|send-keys -t %7 Enter|" "$(n_keys)" "two writes"
    : > "$N_LOG"; : > "$A_SPAWNS"; rc=0
    t0=$(date +%s%N); out=$(bash "$NUDGE" x --ordered "please run the suite" 2>"$TEST_TMPDIR/err") || rc=$?
    ms=$(( ($(date +%s%N) - t0) / 1000000 ))
    echo "  measured: idle wake by project name (4 live sessions): $ms ms, python3 spawns $(a_python_spawns)"
    assert_eq 0 "$rc" "woken by name (err: $(cat "$TEST_TMPDIR/err"))"
    [[ "$ms" -lt 2000 ]]; assert_eq 0 $? "under 2 s by name ($ms ms)"
    [[ "$(a_python_spawns)" -le 4 ]]; assert_eq 0 $? "no python per live session in the resolve ($(a_python_spawns) spawns; the fourth is the proof read's box check, F3)"
    : > "$N_LOG"; : > "$A_SPAWNS"; n_status busy; n_wf_screen; n_transcript prompt reply workflow
    t0=$(date +%s%N); out=$(bash "$NUDGE" "$N_PID" --probe 2>"$TEST_TMPDIR/err"); rc=$?
    ms=$(( ($(date +%s%N) - t0) / 1000000 ))
    echo "  measured: --probe on a busy record (workflow wait): $ms ms, python3 spawns $(a_python_spawns)"
    assert_eq "workflow" "$(tail -n 1 <<<"$out")" "the probe still reads the workflow wait"
    [[ "$ms" -lt 2000 ]]; assert_eq 0 $? "the probe under 2 s ($ms ms)"
    assert_eq 1 "$(grep -c '^capture-pane' "$N_LOG" || true)" "the probe reads the screen once"
    PATH="$oldpath"; unset A_SPAWNS
    n_teardown
}
run_test "15: CFG-1765: an idle wake stays under 2 s with 1,200 processes in /proc — one capture, at most two python3 spawns" test_idle_wake_is_fast_on_a_crowded_proc

# CFG-1775 (a watched session, 2026-12-25 ~21:2x–22:1x): a turn ended while a background agent still ran — Claude Code held the turn ("✻ Waiting
# for 1 background agent to finish") and took no line for 50 min; the record said shell or busy, so the CFG-1736 rule (shell = idle)
# would have typed the word in, to queue there. Now the transcript's turn_duration row with pendingBackgroundAgentCount (lib-rs-turn.py)
# makes the session `agent-wait`: nothing typed, the probe says so with the wait's JSON; with no readable transcript the screen
# (lib-rs-wait.py) decides. The fixture rows' time is 2026-12-24T18:50Z = 1798138200.
# CFG-1796 (fleet-care 2026-12-27 00:00): that premise was wrong for delivery — a project's screen showed the wait over an EMPTY prompt and
# Claude Code takes a typed line then. A turn that ENDED with agents pending (the transcript says so) is typed into like shell; the
# probe still says agent-wait with the JSON (AFOS's label); mid-turn, a held question, or the screen alone (no transcript) refuse.
AW_JSON='{"kind": "agents", "count": 1, "since": 1798138200, "launched": 1798138200, "oldest": null}'
test_agent_wait_typed_and_probed() {
    n_setup
    local out r st
    for st in shell busy; do
        n_status "$st"; n_transcript prompt agent agent-launched reply ended-pending
        : > "$N_LOG"
        r=$(n_nudge)
        assert_eq 0 "${r%% *}" "$st record, the turn ended with an agent pending: woken (rc+ms: $r; err: $(cat "$TEST_TMPDIR/err"))"
        assert_eq "send-keys -t %7 -l -- afos|send-keys -t %7 Enter|" "$(n_keys)" "$st: two writes, as into an idle session"
        out=$(bash "$NUDGE" "$N_PID" --probe 2>/dev/null)
        assert_eq "wait $AW_JSON|agent-wait" "$(tr '\n' '|' <<<"$out" | sed 's/|$//')" "$st: --probe: the wait's JSON (count, since, launched from the transcript; oldest null), then agent-wait (got: $out)"
    done
    n_status busy; n_transcript prompt agent agent-launched   # the launch's result is in: the model answers it — a turn in flight (record busy, as Claude Code writes it then)
    : > "$N_LOG"; r=$(n_nudge)
    assert_eq 3 "${r%% *}" "mid-turn beside a background agent: not woken (rc+ms: $r)"
    assert_eq "" "$(n_keys)" "mid-turn: nothing typed"
    n_transcript prompt agent agent-launched reply ended-pending
    printf '{"pid": %s, "sid": "sid-%s", "project": "x", "mode": "afos", "at": 1, "tool_input": {"questions": []}}\n' "$$" "$N_PID" > "$AFD_MSG_DIR/.ask/sid-$N_PID.json"
    : > "$N_LOG"; r=$(n_nudge)
    assert_eq 3 "${r%% *}" "the agents wait with a question held for the user: not woken (rc+ms: $r)"
    assert_eq "" "$(n_keys)" "held question: nothing typed"
    assert_file_contains "$TEST_TMPDIR/err" "question is held" "the reason names the question"
    rm -f "$AFD_MSG_DIR/.ask/sid-$N_PID.json"
    n_transcript prompt agent agent-launched reply ended-pending agent-notice   # the agent ended: its notification is a notice the model answers
    n_status busy; out=$(bash "$NUDGE" "$N_PID" --probe 2>/dev/null); assert_eq busy "$out" "the notification arrived, a busy record: busy, mid-turn as before"
    n_status shell; r=$(n_nudge); assert_eq 0 "${r%% *}" "a shell record after it: woken as before (CFG-1736) (rc+ms: $r; err: $(cat "$TEST_TMPDIR/err"))"
    # no readable transcript (an older Claude Code, a session before its first prompt): the screen decides, read once
    rm -f "$CC/projects/-x/sid-$N_PID.jsonl"; : > "$N_LOG"
    n_status busy; n_aw_screen
    out=$(bash "$NUDGE" "$N_PID" --probe 2>/dev/null)
    assert_eq 'wait {"kind": "agents", "count": 2, "oldest": "1h31m5s"}|agent-wait' "$(tr '\n' '|' <<<"$out" | sed 's/|$//')" "no transcript, busy, the screen shows the wait: agent-wait with the screen's JSON (got: $out)"
    assert_eq 1 "$(grep -c '^capture-pane' "$N_LOG" || true)" "one capture"
    : > "$N_LOG"; n_status shell; r=$(n_nudge)
    assert_eq 3 "${r%% *}" "no transcript, shell, the screen shows the wait: not woken — the screen alone never types (rc+ms: $r)"
    assert_eq "" "$(n_keys)" "nothing typed"
    assert_file_contains "$TEST_TMPDIR/err" "waiting for its background agents" "the reason names the wait"
    assert_eq 1 "$(grep -c '^capture-pane' "$N_LOG" || true)" "the one read serves the status check"
    : > "$N_LOG"; n_status shell; n_screen "● done" "" "$RULE" "❯ " "$RULE" "  x [Opus] ▓░░ 21%"
    r=$(n_nudge); assert_eq 0 "${r%% *}" "no transcript, shell, an idle screen: woken as before (rc+ms: $r; err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq 2 "$(grep -c '^capture-pane' "$N_LOG" || true)" "that read served the box check too, then the one proof read after Enter (CFG-1768 F3): two captures"
    n_teardown
}
run_test "23: CFG-1775/1796: a turn ended with background agents pending → agent-wait: typed like idle, --probe with the wait's JSON; mid-turn, a held question or the screen alone → rc 3" test_agent_wait_typed_and_probed

# ---- CFG-1768 (the user 2026-12-25 16:3x: "afos commands must be on same level as direct console commands"): his WHOLE line typed
# as the prompt of a free session — `--line "<text>"` instead of the wake word, through the same checks and the same two writes;
# a long line as ONE bracketed paste (rs_type_text's dispatch, CFG-1670); the busy, dialog, held and box refusals unchanged.
FX1768="$REPO_ROOT/setup/tests/fixtures/cfg1768"
LONG_LINE="please run the whole suite again and report the counts, then look at the backlog for anything still open on this topic"   # 113 bytes: over RS_TEXT_LONG (64)

test_line_typed_as_the_prompt() {
    n_setup
    local out rc=0
    out=$(bash "$NUDGE" "$N_PID" --ordered "run the suite" --line "run the suite" 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 0 "$rc" "the line went in (err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq "send-keys -t %7 -l -- run the suite|send-keys -t %7 Enter|" "$(n_keys)" "his whole line, then Enter — two writes, no clear, no wake word"
    assert_contains "$out" "typed the line into pid $N_PID" "stdout says the line was typed (out: $out)"
    assert_eq 0 "$(grep -c 'C-[ku]' "$N_LOG" || true)" "nothing cleared"
    assert_file_contains "$RS_GATE_LOG" "passed line" "the gate logs the action as a line (CFG-1028)"
    : > "$N_LOG"; rc=0
    out=$(bash "$NUDGE" "$N_PID" --ordered "two lines" --line $'first part\nsecond part' 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 0 "$rc" "a line with a newline goes in (err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq "send-keys -t %7 -l -- first part second part|send-keys -t %7 Enter|" "$(n_keys)" "a newline is a space: ONE prompt, never an Enter mid-order"
    n_teardown
}
run_test "16: CFG-1768: --line types his whole line as the prompt — the text, then Enter, no wake word, no clear; a newline is a space" test_line_typed_as_the_prompt

test_long_line_is_one_paste() {
    n_setup
    local out rc=0
    out=$(bash "$NUDGE" "$N_PID" --ordered "x" --line "$LONG_LINE" 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 0 "$rc" "the long line went in (err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq 1 "$(grep -c '^load-buffer -b rs-paste-[0-9]*-[0-9]* -$' "$N_LOG" || true)" "the text into a private tmux buffer from stdin (CFG-1670)"
    assert_eq 1 "$(grep -c '^paste-buffer -d -p -b rs-paste-[0-9]*-[0-9]* -t %7$' "$N_LOG" || true)" "ONE bracketed paste into the pane, the buffer deleted with it"
    assert_eq "$LONG_LINE" "$(cat "$N_LOG.buffer")" "the whole text, byte for byte"
    assert_eq 0 "$(grep -c '^send-keys -t %7 -l' "$N_LOG" || true)" "no literal send-keys of the long text (CFG-1387: one unbracketed write garbled it)"
    assert_eq "send-keys -t %7 Enter|" "$(n_keys)" "then Enter alone"
    n_teardown
}
run_test "17: CFG-1768: a line of 64+ bytes goes in as ONE bracketed paste (load-buffer + paste-buffer -p), then Enter" test_long_line_is_one_paste

test_line_refused_like_the_word() {
    n_setup
    local out rc=0
    n_status busy
    out=$(bash "$NUDGE" "$N_PID" --ordered "x" --line "a line" 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 3 "$rc" "busy → rc 3 (the hook delivers it at the next step)"
    assert_eq "" "$(n_keys)" "nothing typed into a running turn"
    assert_file_contains "$TEST_TMPDIR/err" "is busy" "the reason says busy"
    n_status idle; n_screen "$RULE" "❯ half a draft" "$RULE"; rc=0
    out=$(bash "$NUDGE" "$N_PID" --ordered "x" --line "a line" 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 3 "$rc" "a draft in the box → rc 3"
    assert_eq "" "$(n_keys)" "never typed over his draft"
    assert_file_contains "$TEST_TMPDIR/err" "input box is not empty" "the reason names the box"
    n_screen "● done" "" "$RULE" "❯ " "$RULE"
    printf '{"pid": %s, "sid": "sid-%s", "project": "x", "mode": "afos", "at": 1, "tool_input": {"questions": []}}\n' "$$" "$N_PID" > "$AFD_MSG_DIR/.ask/sid-$N_PID.json"
    rc=0; out=$(bash "$NUDGE" "$N_PID" --ordered "x" --line "a line" 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 3 "$rc" "a question held for the user → rc 3"
    assert_eq "" "$(n_keys)" "nothing typed: the line would have closed the question (CFG-1746)"
    rm -f "$AFD_MSG_DIR/.ask/sid-$N_PID.json"
    rc=0; out=$(bash "$NUDGE" "$N_PID" --line "a line" 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 3 "$rc" "without --ordered the gate refuses a line too (rc $rc)"
    assert_eq "" "$(n_keys)" "nothing typed"
    rc=0; out=$(bash "$NUDGE" "$N_PID" --ordered "x" --line "   " 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 2 "$rc" "an empty --line is a usage error (rc $rc)"
    assert_eq "" "$(n_keys)" "nothing typed"
    n_teardown
}
run_test "18: CFG-1768: --line keeps every refusal of the word — busy, a draft in the box, a held question, the gate; an empty line is usage" test_line_refused_like_the_word

test_probe_reports_the_auto_mode_refusal() {
    n_setup
    n_status busy; n_transcript prompt bash
    cp "$FX1768/autodeny-turn.txt" "$N_SCREEN"   # the REAL mid-turn capture: the indicator right above the input box
    local out rc=0
    out=$(bash "$NUDGE" "$N_PID" --probe 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 0 "$rc" "--probe exit 0 (err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq busy "$(tail -n 1 <<<"$out")" "mid-turn: busy, the last line"
    assert_eq 2 "$(wc -l <<<"$out")" "two lines: the refusal, then the status (got: $out)"
    assert_eq 'deny {"kind": "autodeny", "where": "turn", "tool": "bash", "reason": "Destructive or Unwanted Act…", "detail": null, "what": null, "line": "bash blocked by auto mode · /permissions · Auto mode: [Destructive or Unwanted Act…"}' \
        "$(head -n 1 <<<"$out")" "line 1: the refusal as lib-rs-screen.py autodeny reads it"
    assert_eq "" "$(n_keys)" "a probe never types"
    cp "$REPO_ROOT/setup/tests/fixtures/cfg1752/running-turn-cc348-real.txt" "$N_SCREEN"
    out=$(bash "$NUDGE" "$N_PID" --probe 2>/dev/null)
    assert_eq busy "$out" "a running turn without the indicator: the status alone"
    n_teardown
}
run_test "19: CFG-1768: --probe on a busy record prints 'deny <json>' before the status when the screen shows the auto-mode refusal" test_probe_reports_the_auto_mode_refusal

# ---- CFG-1768 review F3: "delivered" needs PROOF — one pane read after Enter shows the input box empty (Claude Code took the line),
# or the transcript shows the line as a prompt; the Enter write failing, or the box still holding the text, is exit 4 "typed … press
# Enter there" (never a retriable refusal: a retry would type the line twice); a tmux pane in copy mode is never typed into (exit 3,
# nothing reached Claude Code, the line stays retriable).
test_copy_mode_refused_retriable() {
    n_setup
    echo 1 > "$N_MODE"
    local out rc=0
    out=$(bash "$NUDGE" "$N_PID" --ordered "x" --line "a line" 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 3 "$rc" "copy mode → rc 3, the line waits (err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq "" "$(n_keys)" "nothing typed: keys into copy mode go to tmux (q leaves it, Enter copies), never to Claude Code"
    assert_eq 0 "$(grep -c '^load-buffer\|^paste-buffer' "$N_LOG" || true)" "no paste either"
    assert_file_contains "$TEST_TMPDIR/err" "copy mode" "the reason names copy mode"
    assert_file_contains "$TEST_TMPDIR/err" "waits" "and that the line waits (retriable)"
    echo 0 > "$N_MODE"; : > "$N_LOG"; rc=0
    out=$(bash "$NUDGE" "$N_PID" --ordered "x" --line "a line" 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 0 "$rc" "copy mode left: the same line goes in (err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq "send-keys -t %7 -l -- a line|send-keys -t %7 Enter|" "$(n_keys)" "two writes"
    n_teardown
}
run_test "20: CFG-1768 F3: a tmux pane in copy mode → rc 3, nothing typed, the line stays retriable" test_copy_mode_refused_retriable

test_enter_write_failure_is_exit_4_typed_press_enter() {
    n_setup
    : > "$N_ENTER_FAIL"
    local out rc=0
    out=$(bash "$NUDGE" "$N_PID" --ordered "x" --line "run the suite" 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 4 "$rc" "the text went in, Enter did not: rc 4 (err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq "send-keys -t %7 -l -- run the suite|send-keys -t %7 Enter|" "$(n_keys)" "the text written, the Enter attempted once — no second try"
    assert_file_contains "$TEST_TMPDIR/err" "typed" "the reason says the line was typed"
    assert_file_contains "$TEST_TMPDIR/err" "press Enter there" "and what to do"
    assert_file_not_contains "$TEST_TMPDIR/err" "waits" "never 'the line waits': a retry would type it a second time"
    rm -f "$N_ENTER_FAIL"
    n_teardown
}
run_test "21: CFG-1768 F3: the Enter write fails → rc 4 'typed … press Enter there', never a retriable refusal" test_enter_write_failure_is_exit_4_typed_press_enter

test_delivered_needs_proof_box_clear_or_transcript() {
    n_setup
    local out rc=0
    out=$(bash "$NUDGE" "$N_PID" --ordered "x" --line "run the suite" 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 0 "$rc" "the box clear after Enter: delivered (err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq 2 "$(grep -c '^capture-pane' "$N_LOG" || true)" "two reads: the box check before the keys, the proof after Enter"
    assert_contains "$out" "taken" "stdout says the session took it (out: $out)"
    # after Enter the box still shows the text and the transcript has no prompt: not delivered — rc 4, no retry
    : > "$N_LOG"; rc=0
    n_screen_next "$RULE" "❯ run the suite" "$RULE"
    out=$(bash "$NUDGE" "$N_PID" --ordered "x" --line "run the suite" 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 4 "$rc" "the text still in the box after Enter: rc 4 (err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq "send-keys -t %7 -l -- run the suite|send-keys -t %7 Enter|" "$(n_keys)" "the two writes, once"
    assert_file_contains "$TEST_TMPDIR/err" "press Enter there" "the reason"
    # the same screen, but the transcript shows the line as his prompt (the box slow to redraw): delivered
    n_screen "● done" "" "$RULE" "❯ " "$RULE"; n_screen_next "$RULE" "❯ run the suite" "$RULE"; : > "$N_LOG"; rc=0
    mkdir -p "$CC/projects/-x"
    printf '{"type":"user","uuid":"r1","timestamp":"%s","message":{"role":"user","content":"run the suite"}}\n' "$(date -u +%Y-%m-%dT%H:%M:%S.000Z)" > "$CC/projects/-x/sid-$N_PID.jsonl"
    out=$(bash "$NUDGE" "$N_PID" --ordered "x" --line "run the suite" 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 0 "$rc" "the transcript shows the prompt: delivered (err: $(cat "$TEST_TMPDIR/err"))"
    # an OLD prompt with the same words is no proof: the row must be timestamped after the typing
    n_screen "● done" "" "$RULE" "❯ " "$RULE"; n_screen_next "$RULE" "❯ run the suite" "$RULE"; : > "$N_LOG"; rc=0
    printf '{"type":"user","uuid":"r0","timestamp":"2026-12-24T18:50:00.000Z","message":{"role":"user","content":"run the suite"}}\n' > "$CC/projects/-x/sid-$N_PID.jsonl"
    out=$(bash "$NUDGE" "$N_PID" --ordered "x" --line "run the suite" 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq 4 "$rc" "an older identical prompt proves nothing: rc 4 (err: $(cat "$TEST_TMPDIR/err"))"
    n_teardown
}
run_test "22: CFG-1768 F3: delivered only with proof — the box empty after Enter, or the transcript's prompt since the typing; else rc 4" test_delivered_needs_proof_box_clear_or_transcript

test_structure() {
    bash -n "$NUDGE"; assert_eq 0 "$?" "bash -n passes"
    local n; n=$(wc -l < "$NUDGE" | tr -d ' ')
    [[ "$n" -le 400 ]]; assert_eq 0 $? "under the 400-line soft limit ($n lines)"
    assert_eq 0 "$(grep -c 'rs_clear_input\|rs_giveup_clear\|rs_wait_submitted\|RS_DIALOG_WAIT\|rs_submit_line' "$NUDGE" || true)" "no clear, no give-up wait, no transcript confirm — none of the typing ritual"
}
run_test "8: structure: parses, small, and carries none of the typing ritual" test_structure

suite_summary
