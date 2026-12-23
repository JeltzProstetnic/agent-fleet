#!/usr/bin/env bash
# Tests for CFG-1006 — rs_submit_line: a prompt typed into another session counts only once that
# session's TRANSCRIPT records it as submitted (2026-11-13: a 330-byte order sat typed-but-unsent in
# another session, because a fast burst reads to CC as a paste and the Enter inside it was swallowed) — and
# for CFG-1004 — `remote-session.sh start <project>`: open a NEW session and submit its first order.
# Layers as in test-remote-session.sh (fixtures: lib-remote-session-fixture.sh):
#   A. fixture /proc + fake transcripts: the matcher, the Enter retry, every refusal; keys stubbed
#   B. REAL ptys: fake claudes under script(1) that record each submitted prompt in their transcript,
#      typed into by the root injector. SKIPPED with the reason where no root path exists.
# No real Claude Code session is ever touched.
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/lib-remote-session-fixture.sh"

suite_header "remote-session submit + start (CFG-1006 / CFG-1004)"
# Input-line clearing, merged / queued / late prompts, the tmux and Konsole key paths and the
# injector's --clear: test-remote-session-submit-lib.sh. Transcript and s_* helpers: the fixture lib.

# ── rs_prompt_submitted: what counts as a submitted prompt ───────────────────
test_prompt_submitted_after_offset_only() {
    a_setup; local t="$TEST_TMPDIR/t.jsonl" order="startup, then fix the gate"
    t_user "$t" "$order"; local off; off=$(t_size "$t")   # an identical EARLIER prompt
    assert_failure rs_prompt_submitted "$t" "$off" "$order"
    t_text "$t" "$order"; t_meta "$t" "$order"; t_result "$t" "$order"
    assert_failure rs_prompt_submitted "$t" "$off" "$order"   # assistant echo, meta notice, tool result: no prompt
    t_user "$t" "$order"
    assert_success rs_prompt_submitted "$t" "$off" "$order"
    a_teardown
}
run_test "submitted: only a user prompt written after the offset counts" test_prompt_submitted_after_offset_only

test_prompt_submitted_shapes() {
    a_setup; local d="$TEST_TMPDIR"
    t_blocks "$d/b.jsonl" "startup, then report"
    assert_success rs_prompt_submitted "$d/b.jsonl" 0 "startup, then report"   # content as a list of text blocks
    t_queued "$d/q.jsonl" "order while busy"
    assert_success rs_prompt_submitted "$d/q.jsonl" 0 "order while busy"      # a busy session queues it (enqueue)
    t_user "$d/s.jsonl" "please run startup"
    assert_failure rs_prompt_submitted "$d/s.jsonl" 0 "startup"               # it must START with the text
    t_user "$d/c.jsonl" $'<command-name>/compact</command-name>\n<command-message>compact</command-message>'
    assert_success rs_prompt_submitted "$d/c.jsonl" 0 "/compact"              # a slash command, by its command-name
    assert_failure rs_prompt_submitted "$d/missing.jsonl" 0 "startup"         # no transcript: never submitted
    a_teardown
}
run_test "submitted: text blocks, a queued prompt and a slash command count; a mid-text match does not" test_prompt_submitted_shapes

test_prompt_submitted_whole_text_not_prefix() {
    a_setup; local d="$TEST_TMPDIR"
    t_user "$d/y.jsonl" "yesterday's report, please"
    assert_failure rs_prompt_submitted "$d/y.jsonl" 0 "yes"           # a short send is not confirmed by a longer prompt
    t_queued "$d/yq.jsonl" "okay, and then the rest"
    assert_failure rs_prompt_submitted "$d/yq.jsonl" 0 "ok"           # nor by a longer queued one
    t_user "$d/w.jsonl" "  startup  "
    assert_success rs_prompt_submitted "$d/w.jsonl" 0 "startup"       # surrounding whitespace does not matter
    t_queued "$d/m.jsonl" "startup"; t_user "$d/m.jsonl" $'startup\nthen report'
    assert_success rs_prompt_submitted "$d/m.jsonl" 0 "startup"       # queued, then sent merged with the other queued prompts
    t_user "$d/r.jsonl" $'startup\nthen report'
    assert_failure rs_prompt_submitted "$d/r.jsonl" 0 "startup"       # no enqueue of it: the other line sat in the box (merged)
    a_teardown
}
run_test "submitted: the prompt must BE the text (or one line of queued prompts sent merged), not merely start with it" test_prompt_submitted_whole_text_not_prefix

test_prompt_submitted_popall_withdraws() {
    a_setup; local t="$TEST_TMPDIR/p.jsonl" r="$TEST_TMPDIR/r.jsonl" order="order while busy"
    t_queued "$t" "$order"; t_qop "$t" popAll "$order"
    assert_failure rs_prompt_submitted "$t" 0 "$order"   # pulled back into the input box: not submitted
    t_user "$t" "$order"
    assert_success rs_prompt_submitted "$t" 0 "$order"   # submitted again later: counts
    t_queued "$r" "$order"; t_qop "$r" remove "$order"
    assert_success rs_prompt_submitted "$r" 0 "$order"   # consumed mid-turn (remove): submitted
    a_teardown
}
run_test "submitted: a queued prompt pulled back (popAll) is not submitted; consumed (remove) is" test_prompt_submitted_popall_withdraws

test_wait_submitted_reads_a_new_transcript_from_zero() {
    a_setup; export RS_POLL=0.1
    local p; p=$(a_spawn claude /dev/pts/40 /home/user/x claude); mkdir -p "$CC/projects/-x"
    local old="$CC/projects/-x/sid-$p.jsonl" i boff
    for i in $(seq 1 20); do t_text "$old" "an earlier turn, number $i"; done; boff=$(t_size "$old")
    # the session moves to a new id (/clear, or a brand-new session): its transcript is far shorter than boff
    printf '{"pid":%s,"sessionId":"sid-new","status":"idle"}\n' "$p" > "$CC/sessions/$p.json"
    t_user "$CC/projects/-x/sid-new.jsonl" "startup"
    assert_success rs_wait_submitted "$p" "startup" "$old" "$boff" 1   # the new file is read from byte 0
    assert_failure rs_prompt_submitted "$old" "$boff" "startup"        # the old one at its offset holds nothing
    unset RS_POLL; a_teardown
}
run_test "wait_submitted: a transcript other than the base one is read from byte 0" test_wait_submitted_reads_a_new_transcript_from_zero

# ── rs_submit_line: the text, a separate Enter, confirmation, two retries ────
# s_setup / s_submit / s_status / s_keys / s_teardown: lib-remote-session-fixture.sh.

test_submit_first_enter() {
    s_setup
    assert_file_not_exists "$S_TR" "no transcript before the first prompt (a brand-new session)"
    local r; r=$(S_ON=1 s_submit "startup, then report")
    assert_eq "0 1" "$r" "confirmed on the first Enter"
    assert_eq "clear|text:startup, then report|enter" "$(s_keys)" \
        "the input line cleared, the text, then Enter as a separate keystroke"
    s_teardown
}
run_test "submit: text then a separate Enter, confirmed by the transcript the prompt creates" test_submit_first_enter

test_submit_retries_swallowed_enter() {
    s_setup; : > "$S_TR"   # a session WITH a transcript (one without gets no retry: rs_submit_first_wait, CFG-1043)
    local r; r=$(S_ON=2 s_submit "a 330-byte order")
    assert_eq "0 2" "$r" "a swallowed first Enter is retried; the second is confirmed"
    assert_eq "clear|text:a 330-byte order|enter|enter" "$(s_keys)" "the text once, Enter twice"
    s_teardown
}
run_test "submit: a swallowed Enter is retried" test_submit_retries_swallowed_enter

test_submit_never_fails_loudly() {
    s_setup; : > "$S_TR"   # a session WITH a transcript (the no-transcript case: test-remote-session-submit-lib.sh)
    local r; r=$(S_ON=0 s_submit "startup")
    assert_eq "4 3" "$r" "never recorded → rc 4 after 3 Enter presses (2 retries)"
    assert_eq "clear|text:startup|enter|enter|enter|clear" "$(s_keys)" \
        "the text once, Enter three times, then the input line cleared — our text is not left in the box"
    assert_file_contains "$TEST_TMPDIR/err" "typed but NOT submitted" "the failure is loud"
    s_teardown
}
run_test "submit: never recorded → 'typed but NOT submitted', rc 4, exactly 2 retries" test_submit_never_fails_loudly

test_submit_old_identical_prompt_ignored() {
    s_setup
    t_user "$S_TR" "startup"; t_text "$S_TR" "Startup done."   # the same prompt, from an earlier turn
    local r; r=$(S_ON=0 s_submit "startup")
    assert_eq "4 3" "$r" "an identical prompt already in the transcript does not confirm this one"
    s_teardown
}
run_test "submit: an identical earlier prompt in the transcript does not count" test_submit_old_identical_prompt_ignored

test_submit_never_types_into_a_dialog() {
    s_setup; s_status waiting
    local r; r=$(S_ON=1 s_submit "order 1: approve nothing, 2: report")
    assert_eq "3 0" "$r" "status waiting (a dialog is up) → refused before typing, rc 3"
    assert_eq "" "$(s_keys)" "not one keystroke reaches the dialog (a selector acts on single keys such as '1' or '2')"
    assert_file_contains "$TEST_TMPDIR/err" "dialog" "the reason names the dialog"
    assert_file_contains "$TEST_TMPDIR/err" "nothing typed" "and says nothing was typed"
    s_teardown
}
run_test "submit: nothing is typed while the session shows a dialog" test_submit_never_types_into_a_dialog

test_submit_dialog_after_typing() {
    s_setup
    local r; r=$(S_ON=1 S_DIALOG_ON_TYPE=1 s_submit "startup")
    assert_eq "4 0" "$r" "a dialog that comes up after the text → no Enter, rc 4"
    assert_eq "clear|text:startup" "$(s_keys)" "neither Enter nor the clearing keys are pressed into a dialog"
    assert_file_contains "$TEST_TMPDIR/err" "dialog" "the reason names the dialog"
    assert_file_contains "$TEST_TMPDIR/err" "STILL in its input box" "and says our text is still in the box behind it"
    assert_file_contains "$TEST_TMPDIR/err" "transcript" "and to read the transcript before sending again"
    s_teardown
}
run_test "submit: Enter is never pressed when a dialog comes up after the text" test_submit_dialog_after_typing

test_submit_enter_undeliverable() {
    s_setup
    local r; r=$(S_ON=0 S_ENTER_RC=3 s_submit "startup")
    assert_eq "4 0" "$r" "Enter could not be delivered → rc 4, no Enter counted"
    assert_eq "clear|text:startup|enter|clear" "$(s_keys)" "one attempt, no blind retries; then the line is cleared"
    assert_file_contains "$TEST_TMPDIR/err" "Enter could not be delivered" "the reason says so"
    s_teardown
}
run_test "submit: an Enter that cannot be delivered → rc 4 'Enter could not be delivered'" test_submit_enter_undeliverable

test_submit_no_target_and_blank() {
    s_setup
    local r; r=$(S_TYPE_RC=3 s_submit "startup")
    assert_eq "3 0" "$r" "no input target → rc 3"
    assert_eq "clear|text:startup|clear" "$(s_keys)" "no Enter after the typing failed; a partly typed text is cleared"
    : > "$S_KEYS"; r=$(s_submit "   ")
    assert_eq "2 0" "$r" "blank text → rc 2"
    assert_eq "" "$(s_keys)" "blank text types nothing"
    r=$(s_submit $'startup\nthen /exit')
    assert_eq "2 0" "$r" "a newline in the text → rc 2 (on a tmux/Konsole path it would submit half the line)"
    assert_eq "" "$(s_keys)" "a multi-line text types nothing"
    assert_file_contains "$TEST_TMPDIR/err" "control character" "the refusal names the control character"
    s_teardown
}
run_test "submit: no input target → rc 3, blank or multi-line text → rc 2, no Enter either way" test_submit_no_target_and_blank

test_submit_wsl_two_injections() {
    a_setup; local p; p=$(a_spawn claude /dev/pts/40 /home/user/x claude); mkdir -p "$CC/projects/-x"
    export S_TR="$CC/projects/-x/sid-$p.jsonl" RSP="$PROC" INJLOG="$TEST_TMPDIR/inject.log" BOX="$TEST_TMPDIR/box"
    : > "$INJLOG"
    # root-exec stub: answers the probe from the fixture /proc; the "session" keeps typed text in its
    # input box (a --clear injection empties it) and records it as a prompt when an Enter-only injection arrives
    printf 'a stale draft ' > "$BOX"
    cat > "$TEST_TMPDIR/dual" << 'EOF'
#!/usr/bin/env bash
case "$1" in
  probe) d="$RSP/$3"; [[ "$2" == inspect && -d "$d" ]] && printf 'alive=1\ntty=%s\nexe=%s\ncwd=%s\ncomm=%s\n' \
           "$(readlink "$d/fd/0")" "$(basename "$(readlink "$d/exe")")" "$(readlink "$d/cwd")" "$(cat "$d/comm")" ;;
  inject) shift; echo "$*" >> "$INJLOG"; pos=()
    while (( $# )); do case "$1" in --expect-pid|--chunk) shift ;; --clear|--no-cr) ;; *) pos+=("$1") ;; esac; shift; done
    if [[ " $(tail -1 "$INJLOG") " == *" --clear "* ]]; then : > "$BOX"
    elif (( ${#pos[@]} >= 2 )); then printf '%s' "${pos[1]}" >> "$BOX"
    elif [[ -s "$BOX" ]]; then
      python3 -c 'import json,sys;print(json.dumps({"type":"user","message":{"role":"user","content":open(sys.argv[1]).read()}}))' "$BOX" >> "$S_TR"
      : > "$BOX"; fi ;;
esac
EOF
    chmod +x "$TEST_TMPDIR/dual"
    export RS_WSL=1 RS_INJECT="$TEST_TMPDIR/dual" RS_PROBE=probe RS_INJECTOR=inject RS_TMUX=/bin/false
    export RS_POLL=0.1 RS_KEY_GAP=0 RS_SUBMIT_WAIT=1 RS_CLEAR_PRESSES=8
    local long; long=$(printf 'order-%03d ' $(seq 1 33))   # 330 bytes: the size that sat unsent on 2026-11-13
    rs_gate_arm "$p"   # what the caller's rs_safety_check does before any key (CFG-1083 F1)
    rs_submit_line "$p" "$long"; local rc=$?
    assert_eq 0 "$rc" "a ${#long}-byte line is confirmed submitted (reason: $RS_REASON)"
    # CFG-1387: a line of 64+ bytes is typed in writes under 64 bytes (--chunk 32), 256 characters per injection, the
    # dialog guard read between them; a 330-byte line is two of them
    assert_eq "--expect-pid $p --clear 8 --no-cr /dev/pts/40|--expect-pid $p --no-cr --chunk 32 /dev/pts/40 ${long:0:256}|--expect-pid $p --no-cr --chunk 32 /dev/pts/40 ${long:256}|--expect-pid $p /dev/pts/40" \
        "$(paste -sd'|' "$INJLOG")" \
        "root injections into the session's own pts: clear the line, the text in --chunk 32 injections with --no-cr, then Enter alone"
    assert_eq "1" "$(grep -c '"content"' "$S_TR")" "one prompt recorded"
    assert_file_not_contains "$S_TR" "a stale draft" "the stale draft in the box did not go out with the order"
    unset S_TR RSP INJLOG BOX RS_PROBE RS_INJECTOR RS_TMUX RS_POLL RS_KEY_GAP RS_SUBMIT_WAIT RS_CLEAR_PRESSES
    a_teardown
}
run_test "submit (WSL): the text (in short writes) and the Enter are separate root injections" test_submit_wsl_two_injections

# ── remote-session.sh: send and cls-restart submit through rs_submit_line ─────
# w_main <args> — main in a subshell, keystrokes stubbed into S_KEYS ("line:" = rs_type_line, a text + Enter
# burst; "clear" = rs_clear_input; "text:" / "enter" = a text and its separate Enter); W_OK=1: each Enter
# records the text typed before it in S_TR (W_QUEUE=1: as an enqueue — the session is busy).
# A dialog comes up (the record turns "waiting"): W_DIALOG_AFTER=<line> once that line is entered,
# W_DIALOG_ON_TEXT=<line> once its text is typed (before its Enter), W_DIALOG_ON_CLEAR=<n> during the n-th
# clear; W_DIALOG_WAIT: RS_DIALOG_WAIT (default 1). W_END_FAIL=1: no "Shutdown complete"; W_CLEARED_FAIL=1:
# no fresh SessionStart after /clear; W_BG=1: the screen shows CC's background-work selector.
w_main() {
    ( source "$RS"; RS_POLL=0.1 RS_KEY_GAP=0 RS_SUBMIT_WAIT=1 RS_DIALOG_WAIT="${W_DIALOG_WAIT:-1}"
      [[ -n "${W_BG:-}" ]] && rs_screen_text() { echo "$RS_BG_PATTERN"; }
      rs_clear_input() { echo clear >> "$S_KEYS"
          [[ "$(grep -c '^clear$' "$S_KEYS")" == "${W_DIALOG_ON_CLEAR:-0}" ]] && w_status waiting; return 0; }
      rs_type_line()   { echo "line:$2" >> "$S_KEYS"; return 0; }
      rs_type_text()   { echo "text:$2" >> "$S_KEYS"; printf '%s' "$2" > "$TEST_TMPDIR/box"
          [[ "$2" == "${W_DIALOG_ON_TEXT:-}" ]] && w_status waiting; return 0; }
      rs_press_enter() { echo enter >> "$S_KEYS"; local b; b=$(cat "$TEST_TMPDIR/box" 2>/dev/null)
          [[ -n "$b" && "$b" == "${W_DIALOG_AFTER:-}" ]] && w_status waiting
          [[ -n "${W_OK:-}" ]] || return 0
          if [[ -n "${W_QUEUE:-}" ]]; then t_queued "$S_TR" "$b"; else t_user "$S_TR" "$b"; fi; return 0; }
      rs_wait_shutdown() { [[ -z "${W_END_FAIL:-}" ]]; }; rs_wait_cleared() { [[ -z "${W_CLEARED_FAIL:-}" ]]; }
      RS_START_PID=1 main "$@" --ordered "fixture: the user's order" 2>&1 )   # past the typing gate (CFG-1028): the mechanics are under test
}
w_setup() {
    a_setup; W_PID=$(a_spawn claude /dev/pts/40 /home/user/x claude); mkdir -p "$CC/projects/-x"
    S_TR="$CC/projects/-x/sid-$W_PID.jsonl"; : > "$S_TR"; S_KEYS="$TEST_TMPDIR/keys"; : > "$S_KEYS"
}
w_status() { printf '{"pid":%s,"sessionId":"sid-%s","cwd":"/home/user/x","status":"%s"}\n' "$W_PID" "$W_PID" "$1" > "$CC/sessions/$W_PID.json"; }
w_keys()   { paste -sd'|' "$S_KEYS"; }

test_send_confirms_submission() {
    w_setup; local out rc
    out=$(W_OK=1 w_main "$W_PID" send "hello there"); rc=$?
    assert_eq 0 "$rc" "send confirmed in the transcript → exit 0: $out"
    assert_eq "clear|text:hello there|enter" "$(w_keys)" "send clears the input line, types the text, then Enter separately"
    assert_contains "$out" "submitted" "the report says submitted, not just typed"
    : > "$S_KEYS"; out=$(w_main "$W_PID" send "hello there"); rc=$?
    assert_eq 4 "$rc" "send whose Enter never lands → exit 4"
    assert_contains "$out" "typed but NOT submitted" "the failure is loud"
    assert_eq "clear|text:hello there|enter|enter|enter|clear" "$(w_keys)" "Enter tried three times, then our text cleared"
    assert_contains "$out" "transcript" "the failure says to read the target's transcript first"
    assert_not_contains "$out" "may still sit" "and no longer suggests the text waits in the box for a retry"
    a_teardown
}
run_test "send: confirmed in the transcript, or exit 4 'typed but NOT submitted'" test_send_confirms_submission

test_send_queued_reported_distinctly() {
    w_setup; local out rc
    out=$(W_OK=1 W_QUEUE=1 w_main "$W_PID" send "hello there"); rc=$?
    assert_eq 0 "$rc" "a prompt confirmed in the busy session's queue → exit 0: $out"
    assert_contains "$out" "queued (session busy)" "reported as queued, not as submitted"
    assert_contains "$out" "confirmed in its queue" "with where it was confirmed"
    assert_not_contains "$out" "submitted to pid" "never as 'submitted' — it has not run yet"
    a_teardown
}
run_test "send: an order queued by a busy session is reported 'queued (session busy)', not submitted" test_send_queued_reported_distinctly

# ── the dialog guard covers every typing path (CFG-1006 review) ───────────────
test_dialog_guard_first_line() {  # each action on a session that shows a dialog: refused, nothing typed
    local action out rc
    for action in exit end-exit cls-restart; do
        w_setup; w_status waiting; : > "$S_TR"
        out=$(w_main "$W_PID" "$action" --max-wait 1 --end-wait 1); rc=$?
        assert_eq 3 "$rc" "$action into a session showing a dialog → exit 3: $out"
        assert_contains "$out" "dialog" "$action: the refusal names the dialog"
        assert_contains "$out" "nothing typed" "$action: and says nothing was typed"
        assert_eq "" "$(w_keys)" "$action: not one key — not even the line clear — reaches the selector"
        a_teardown
    done
}
run_test "dialog guard: exit, end-exit and cls-restart refuse untyped while a dialog is up" test_dialog_guard_first_line

test_dialog_guard_later_lines() {  # a dialog that comes up mid-flow stops the next line, exit 4
    local out rc
    w_setup; out=$(W_DIALOG_AFTER=end w_main "$W_PID" end-exit --max-wait 1 --end-wait 1); rc=$?
    assert_eq 4 "$rc" "a dialog after end → /exit refused, exit 4 (end already ran): $out"
    assert_contains "$out" "dialog" "the refusal names the dialog"
    assert_eq "clear|text:end|enter" "$(w_keys)" "end typed (text, then its own Enter), /exit never"
    a_teardown
    w_setup; out=$(W_DIALOG_AFTER=cls w_main "$W_PID" cls-restart --end-wait 1); rc=$?
    assert_eq 4 "$rc" "a dialog after cls → /clear refused, exit 4: $out"
    assert_eq "clear|text:cls|enter" "$(w_keys)" "cls typed, /clear and startup never"
    a_teardown
}
run_test "dialog guard: a dialog that comes up mid-flow refuses the next line, exit 4" test_dialog_guard_later_lines

# end / cls / /exit / /clear: the guard is read again right before the text and right before the Enter —
# a dialog that comes up after the first read must get neither the line nor an Enter (which would accept
# the selector's default option).
test_dialog_guard_rechecked_before_text_and_enter() {
    local out rc bg
    w_setup; out=$(W_DIALOG_ON_CLEAR=1 w_main "$W_PID" exit --max-wait 1); rc=$?
    assert_eq 3 "$rc" "a dialog up by the time the line is cleared → /exit never typed, exit 3: $out"
    assert_eq "clear" "$(w_keys)" "not one character of /exit, no Enter"
    assert_contains "$out" "dialog" "the refusal names the dialog"
    a_teardown
    w_setup; out=$(W_DIALOG_ON_TEXT=/exit w_main "$W_PID" exit --max-wait 1); rc=$?
    assert_eq 4 "$rc" "a dialog after the text → no Enter, exit 4 (our text went in): $out"
    assert_eq "clear|text:/exit" "$(w_keys)" "the text, never its Enter, no clearing key into the dialog"
    assert_contains "$out" "STILL in its input box" "the report says our text sits behind the dialog"
    a_teardown
    w_setup   # the dialog closes 0.3 s after it came up: then our text is cleared, never entered
    ( for _ in $(seq 1 50); do grep -q waiting "$CC/sessions/$W_PID.json" && break; sleep 0.1; done
      sleep 0.3; w_status idle ) & bg=$!
    out=$(W_DIALOG_ON_TEXT=end W_DIALOG_WAIT=5 w_main "$W_PID" end-exit --end-wait 1 --max-wait 1); rc=$?
    wait "$bg"
    assert_eq 4 "$rc" "end typed, no Enter → exit 4: $out"
    assert_eq "clear|text:end|clear" "$(w_keys)" "once the dialog is gone our text is cleared — never Enter"
    assert_contains "$out" "cleared from its input line" "the report says it was cleared"
    a_teardown
}
run_test "dialog guard: re-read before the text and before the Enter of end / cls / /exit / /clear" test_dialog_guard_rechecked_before_text_and_enter

# A typed line whose effect never shows may still sit unsent in the input box (its Enter swallowed),
# where the next Enter — anyone's — would fire it: every such failure clears the line.
test_unconfirmed_line_is_cleared() {
    local out rc
    w_setup; out=$(W_END_FAIL=1 w_main "$W_PID" end-exit --end-wait 1 --max-wait 1); rc=$?
    assert_eq 4 "$rc" "no 'Shutdown complete' → exit 4: $out"
    assert_eq "clear|text:end|enter|clear" "$(w_keys)" "end, its Enter, then the line cleared again — no /exit"
    assert_contains "$out" "cleared from its input line" "the report says the line was cleared"
    a_teardown
    w_setup; out=$(W_CLEARED_FAIL=1 w_main "$W_PID" cls-restart --end-wait 1); rc=$?
    assert_eq 4 "$rc" "no fresh session after /clear → exit 4: $out"
    assert_eq "clear|text:cls|enter|clear|text:/clear|enter|clear" "$(w_keys)" "the line cleared after the unconfirmed /clear"
    a_teardown
    w_setup; out=$(w_main "$W_PID" exit --max-wait 1); rc=$?
    assert_eq 4 "$rc" "still alive after /exit → exit 4: $out"
    assert_eq "clear|text:/exit|enter|clear" "$(w_keys)" "the line cleared after the unconfirmed /exit"
    a_teardown
    w_setup; out=$(W_BG=1 w_main "$W_PID" exit --max-wait 1); rc=$?
    assert_eq 4 "$rc" "stuck on the background-work selector → exit 4: $out"
    assert_eq "clear|text:/exit|enter|enter|enter|enter" "$(w_keys)" "/exit went out (it opened the selector): no clearing key into that selector"
    assert_eq "never repeat blind" "${out: -18}" "the exit-4 report ends by forbidding a blind repeat: ${out##*$'\n'}"
    a_teardown
}
run_test "a typed line never confirmed (shutdown, /clear, /exit) → the input line is cleared before exit 4" test_unconfirmed_line_is_cleared

# A command line whose EFFECT did not show in time (a long shutdown, a /clear whose session never came back
# idle, an /exit still running its hooks) may still have been SUBMITTED. The transcript decides: a line it
# records left the box — nothing is cleared (a human may be typing there) and the report says it went out.
# Every exit 4 ends by sending the caller to the transcript: re-running end-exit would start a 2nd shutdown.
test_submitted_line_not_cleared() {
    local out rc tail="Read its transcript"
    w_setup; out=$(W_OK=1 W_END_FAIL=1 w_main "$W_PID" end-exit --end-wait 1 --max-wait 1); rc=$?
    assert_eq 4 "$rc" "the shutdown not reported done in time → exit 4: $out"
    assert_contains "$out" "end WAS submitted" "the report says end went out (its transcript records it)"
    assert_contains "$out" "within 1s" "and that only the report of its shutdown is missing"
    assert_eq "clear|text:end|enter" "$(w_keys)" "no clearing key after a submitted end: its box is empty"
    assert_not_contains "$out" "cleared from its input line" "never claims to have cleared a line that went out"
    assert_contains "$out" "$tail ($S_TR) before running this again — never repeat blind" "names the transcript to read first"
    assert_eq "never repeat blind" "${out: -18}" "and ends on it: ${out##*$'\n'}"
    a_teardown
    w_setup; out=$(W_OK=1 W_CLEARED_FAIL=1 w_main "$W_PID" cls-restart --end-wait 1); rc=$?
    assert_eq 4 "$rc" "no fresh session after a submitted /clear → exit 4: $out"
    assert_contains "$out" "/clear WAS submitted" "the report says /clear went out"
    assert_eq "clear|text:cls|enter|clear|text:/clear|enter" "$(w_keys)" "no clearing key after the submitted /clear"
    assert_eq "never repeat blind" "${out: -18}" "ends with the transcript instruction: ${out##*$'\n'}"
    a_teardown
    w_setup; out=$(W_OK=1 w_main "$W_PID" exit --max-wait 1); rc=$?
    assert_eq 4 "$rc" "pid alive after a submitted /exit → exit 4: $out"
    assert_contains "$out" "/exit WAS submitted" "the report says /exit went out"
    assert_eq "clear|text:/exit|enter" "$(w_keys)" "no clearing key after the submitted /exit"
    a_teardown
    w_setup; out=$(W_END_FAIL=1 w_main "$W_PID" end-exit --end-wait 1 --max-wait 1); rc=$?
    assert_contains "$out" "end is NOT in its transcript" "an end the transcript does not hold is said to be unsent: $out"
    assert_contains "$out" "cleared from its input line" "and it is cleared"
    assert_eq "never repeat blind" "${out: -18}" "that report ends with the transcript instruction too: ${out##*$'\n'}"
    a_teardown
}
run_test "end / /clear / /exit submitted but their effect late → said so, nothing cleared, read the transcript first" test_submitted_line_not_cleared

test_cls_restart_refusal_after_clear_is_exit_4() {
    w_setup; local out rc
    out=$(W_DIALOG_AFTER=/clear w_main "$W_PID" cls-restart --end-wait 1); rc=$?
    assert_eq 4 "$rc" "startup refused AFTER cls and /clear ran → exit 4 (state changed), never 3: $out"
    assert_eq "clear|text:cls|enter|clear|text:/clear|enter" "$(w_keys)" "cls and /clear typed; startup refused before a key"
    a_teardown
}
run_test "cls-restart: a startup refusal after cls + /clear exits 4, not 3 ('nothing typed')" test_cls_restart_refusal_after_clear_is_exit_4

test_relaunch_dialog_guard() {
    r_setup; local old; old=$(r_old); r_status "$old" waiting
    local out rc; out=$(R_SPAWN=1 r_run "$old" relaunch --start-wait 5 --max-wait 5 --end-wait 1 2>&1); rc=$?
    assert_eq 3 "$rc" "relaunch of a session showing a dialog → exit 3, nothing typed: $out"
    assert_contains "$out" "dialog" "the refusal names the dialog"
    assert_eq "" "$(cat "$R_TYPED")" "nothing typed"
    assert_file_not_exists "$R_CLEARED" "not even the line clear"
    assert_file_not_exists "$R_LOG" "no new terminal opened"
    assert_success kill -0 "$old"
    r_teardown "$old"
}
run_test "dialog guard: relaunch (via end-exit) refuses untyped while a dialog is up" test_relaunch_dialog_guard

test_positional_text_only_for_send() {
    w_setup; local out rc
    out=$(w_main "$W_PID" exit now --max-wait 1); rc=$?
    assert_eq 2 "$rc" "text after a non-send action is refused, not silently dropped: $out"
    assert_contains "$out" "only send" "the refusal says which action takes text"
    out=$(w_main "$W_PID" send hello there); rc=$?
    assert_eq 2 "$rc" "send with an unquoted multi-word text is refused, not cut to its first word: $out"
    assert_contains "$out" "quote" "the refusal says to quote it"
    out=$(w_main "$W_PID" send $'line one\nline two'); rc=$?
    assert_eq 2 "$rc" "send with a multi-line text → exit 2"
    assert_eq 1 "$(grep -o 'nothing typed' <<<"$out" | wc -l)" "the refusal says 'nothing typed' once: $out"
    assert_eq "" "$(paste -sd'|' "$S_KEYS")" "no refusal typed anything"
    a_teardown
}
run_test "send: only send takes text, as ONE quoted single line; every other shape is refused untyped" test_positional_text_only_for_send

test_cls_restart_startup_confirmed() {
    w_setup; local out rc
    out=$(W_OK=1 w_main "$W_PID" cls-restart --end-wait 2); rc=$?
    assert_eq 0 "$rc" "cls-restart with startup confirmed → exit 0: $out"
    assert_eq "clear|text:cls|enter|clear|text:/clear|enter|clear|text:startup|enter" "$(paste -sd'|' "$S_KEYS")" \
        "cls, /clear, then startup via rs_submit_line — each after clearing the input line, each Enter on its own"
    : > "$S_KEYS"; out=$(w_main "$W_PID" cls-restart --end-wait 2); rc=$?
    assert_eq 4 "$rc" "startup never recorded → exit 4"
    assert_contains "$out" "NOT submitted" "the report says startup was not submitted"
    a_teardown
}
run_test "cls-restart: startup is submitted and confirmed, or exit 4" test_cls_restart_startup_confirmed

test_relaunch_startup_submitted() {
    r_setup; local old; old=$(r_old)
    local out rc; out=$(R_SPAWN=1 r_run "$old" relaunch --start-wait 10 --max-wait 10 2>&1); rc=$?
    local new; new=$(cat "$R_NEW" 2>/dev/null)
    assert_eq 0 "$rc" "relaunch completes: $out"
    assert_eq "$new startup" "$(cat "$R_SUBMITTED" 2>/dev/null)" "startup is SUBMITTED (rs_submit_line) into the NEW pid"
    r_teardown "$old"
    r_setup; old=$(r_old)
    out=$(R_SPAWN=1 R_SUBMIT_RC=4 r_run "$old" relaunch --start-wait 10 --max-wait 10 2>&1); rc=$?
    assert_eq 4 "$rc" "startup typed but not confirmed → exit 4"
    assert_contains "$out" "step 'startup'" "the failing step is named"
    r_teardown "$old"
}
run_test "relaunch: startup submitted via rs_submit_line; not confirmed → exit 4 at step 'startup'" test_relaunch_startup_submitted

# ── start <project> (CFG-1004) ────────────────────────────────────────────────
st_setup() {  # r_setup + a registry project "alpha" whose directory exists and is a git checkout (.git there, CFG-1699)
    r_setup; ST_DIR="$TEST_TMPDIR/alpha"; mkdir -p "$ST_DIR/.git"
    printf '| alpha | P2 | — | `%s` |\n' "$ST_DIR" >> "$RS_REGISTRY"
}

test_start_happy_path() {
    st_setup
    local line="startup, then fix the gate" out rc
    out=$(R_SPAWN=1 r_run start alpha --account ultra --then "$line" --start-wait 10 2>&1); rc=$?
    local new; new=$(cat "$R_NEW" 2>/dev/null)
    assert_eq 0 "$rc" "start completes: $out"
    assert_neq "" "$new" "the launcher started a new session"
    assert_eq "$ST_DIR|af --hotswap --account ultra alpha" "$(cat "$R_LOG")" \
        "a new terminal runs af --hotswap --account <acct> <project> in the project's registry dir"
    assert_eq "$new $line" "$(cat "$R_SUBMITTED" 2>/dev/null)" "the --then line is SUBMITTED into the NEW pid"
    assert_eq "$new $line" "$(cat "$R_TYPED")" "and nothing else is typed anywhere"
    assert_contains "$out" "new pid $new" "the report names the new pid"
    r_teardown
}
run_test "start: af --hotswap in a new terminal, --then line submitted into the NEW pid" test_start_happy_path

test_start_from_a_z8_session_uses_the_z8_launcher() {
    # CFG-1530 follow-up 3, the owner: "sessions on the Z8 model must start their children on the Z8 model too". The caller's
    # AFLEET_Z8_SESSION (z8-session.sh exports it) routes the child through z8-session.sh, in the project's registry dir,
    # as its own tmux session <project>-z8; the report says so. --account has no meaning there. A normal caller: unchanged.
    st_setup
    local out rc
    out=$(AFLEET_Z8_SESSION=1 R_SPAWN=1 r_run start alpha --then startup --start-wait 10 2>&1); rc=$?
    assert_eq 0 "$rc" "a Z8 caller's start completes: $out"
    assert_eq "$ST_DIR|afx z8-session alpha --dir $ST_DIR" "$(cat "$R_LOG")" "the child goes through z8-session.sh, project + registry dir — never af on a Claude account"
    assert_contains "$out" "tmux attach -t=alpha-z8" "the report names the Z8 child's tmux session"
    assert_contains "$out" "new pid $(cat "$R_NEW")" "and the new pid, found through its own config dir"
    r_teardown
    st_setup   # the Z8 child of the first start is gone: the dry-run and the refusal below find no session in the dir
    out=$(AFLEET_Z8_SESSION=1 r_run start alpha --dry-run 2>&1); rc=$?
    assert_eq 0 "$rc" "dry-run exits 0: $out"
    assert_contains "$out" "tmux session alpha-z8 (no window) in $ST_DIR running: afx z8-session alpha --dir $ST_DIR" "the plan shows the Z8 launcher"
    out=$(AFLEET_Z8_SESSION=1 r_run start alpha --account ultra 2>&1); rc=$?
    assert_eq 4 "$rc" "--account from a Z8 caller: refused, nothing launched ($out)"
    assert_contains "$out" "account" "with the reason"
    assert_file_not_exists "$R_LOG" "nothing launched"
    r_teardown
    st_setup
    out=$(R_SPAWN=1 r_run start alpha --then startup --start-wait 10 2>&1); rc=$?
    assert_eq 0 "$rc" "a normal caller's start completes: $out"
    assert_eq "$ST_DIR|af --hotswap alpha" "$(cat "$R_LOG")" "a normal caller's child is af --hotswap, as before"
    assert_not_contains "$out" "z8-session" "and nothing says Z8"
    r_teardown
}
run_test "start from a Z8 session: the child through z8-session.sh (also in the dry-run plan), --account refused; a normal caller unchanged" test_start_from_a_z8_session_uses_the_z8_launcher

test_start_default_line_is_startup() {   # CFG-1028: the default `startup` is the caretaker's, during an active shift
    st_setup; local ct out rc; sleep 300 >/dev/null 2>&1 & ct=$!; APIDS+=("$ct")
    ( source "$REPO_ROOT/global/hooks/lib-care.sh" && care_paths && care_write active "$(date +%s)" "$ct" cfg-agent-fleet sid-c 80 )
    out=$(R_GATE=1 R_SPAWN=1 r_run start alpha --caretaker "$ct" --start-wait 10 2>&1); rc=$?
    assert_eq 0 "$rc" "the caretaker's start without --then completes: $out"
    assert_eq "$ST_DIR|af --hotswap alpha" "$(cat "$R_LOG")" "no --account → plain af --hotswap"
    assert_eq "$(cat "$R_NEW" 2>/dev/null) startup" "$(cat "$R_SUBMITTED" 2>/dev/null)" "during the shift the new session is told: startup"
    r_teardown; st_setup
    out=$(R_SPAWN=1 r_run start alpha --start-wait 10 2>&1); rc=$?
    assert_eq 0 "$rc" "outside care, start without --then completes: $out"
    assert_contains "$out" "started, nothing submitted (not caretaking)" "and types nothing (the owner, 2026-11-14: starting doesn't mean startup)"
    assert_file_not_exists "$R_SUBMITTED" "nothing submitted"
    r_teardown
}
run_test "start: without --then the caretaker's new session gets 'startup'; outside care nothing (CFG-1028)" test_start_default_line_is_startup

test_start_refuses_second_session() {
    st_setup; local old; old=$(r_old "$ST_DIR")
    local out rc; out=$(R_SPAWN=1 r_run start alpha --start-wait 10 2>&1); rc=$?
    assert_eq 3 "$rc" "a session already runs in the project dir → exit 3"
    assert_contains "$out" "$old" "the refusal names the running pid"
    assert_contains "$out" "--allow-second" "and how to open another anyway"
    assert_file_not_exists "$R_LOG" "nothing launched"
    assert_eq "" "$(cat "$R_TYPED")" "nothing typed"
    out=$(R_SPAWN=1 r_run start alpha --then startup --allow-second --start-wait 10 2>&1); rc=$?
    local new; new=$(cat "$R_NEW" 2>/dev/null)
    assert_eq 0 "$rc" "--allow-second opens another: $out"
    assert_neq "$old" "$new" "a NEW pid, not the running one"
    assert_eq "$new startup" "$(cat "$R_SUBMITTED" 2>/dev/null)" "startup is submitted into the new pid only"
    assert_success kill -0 "$old"
    r_teardown "$old"
}
run_test "start: refuse when a session already runs there, unless --allow-second" test_start_refuses_second_session

test_start_refusals_before_launch() {
    st_setup; local out rc
    out=$(r_run start nosuch 2>&1); rc=$?
    assert_eq 2 "$rc" "an unknown project → exit 2"
    assert_contains "$out" "nosuch" "the refusal names it"
    r_run start alpha --account nosuch >/dev/null 2>&1; rc=$?
    assert_eq 2 "$rc" "an unknown account → exit 2"
    r_run start >/dev/null 2>&1; rc=$?
    assert_eq 2 "$rc" "start without a project → exit 2"
    r_run start alpha --then "" >/dev/null 2>&1; rc=$?
    assert_eq 2 "$rc" "an empty --then → exit 2"
    out=$(r_run start alpha "startup, then fix the gate" --start-wait 1 2>&1); rc=$?
    assert_eq 2 "$rc" "an order passed as a positional word is refused, not silently dropped"
    assert_contains "$out" "--then" "the refusal says how to pass it"
    r_run 4242 send hi --then x >/dev/null 2>&1; rc=$?
    assert_eq 2 "$rc" "--then belongs to start only"
    r_run 4242 relaunch --allow-second >/dev/null 2>&1; rc=$?
    assert_eq 2 "$rc" "--allow-second belongs to start only"
    printf '| beta | P2 | — | `%s` |\n' "$TEST_TMPDIR/no-such-dir" >> "$RS_REGISTRY"
    out=$(R_SPAWN=1 r_run start beta 2>&1); rc=$?
    assert_eq 2 "$rc" "a registry project whose directory is missing on this machine → exit 2"
    assert_contains "$out" "does not exist" "the refusal says the directory is missing"
    unset RS_LAUNCH
    out=$(r_run start alpha 2>&1); rc=$?
    assert_eq 4 "$rc" "no terminal launcher on this platform → exit 4"
    assert_contains "$out" "af --hotswap alpha" "the exact command is printed for a human"
    assert_file_not_exists "$R_LOG" "nothing launched by any refusal"
    assert_eq "" "$(cat "$R_TYPED")" "nothing typed by any refusal"
    r_teardown
}
run_test "start: unknown project/account, missing dir, bad options, no launcher → refused before anything starts" test_start_refusals_before_launch

# ── CFG-1699: a project dir that is no git checkout is refused before anything starts ──────────────────────────
# 2026-12-22 23:24 on the Z8: AFOS's start of a project opened a session in its dir — a live deployment, no .git —
# whose startup half-cloned into it; the session undid that, filed a bug and ended. The owner: "a session starts and
# exits again immediately what a waste of tokens … this should not happen, especially not under the caretaker".
st_host() { hostname 2>/dev/null || uname -n 2>/dev/null || echo "${HOSTNAME:-unknown}"; }
test_start_refuses_a_dir_without_a_checkout() {
    st_setup; local copy="$TEST_TMPDIR/copy" out rc; mkdir -p "$copy"
    printf '| copy | P2 | — | `%s` | `x/copy` | wsl-jeltz, nuc (via ssh) | code | active | a deployment |\n' "$copy" >> "$RS_REGISTRY"
    out=$(R_SPAWN=1 r_run start copy --then startup --start-wait 10 2>&1); rc=$?
    assert_eq 2 "$rc" "a registry project whose dir exists without .git → exit 2, nothing done: $out"
    assert_contains "$out" "project 'copy': $copy on $(st_host) is not a git checkout (no .git) — nothing started" \
        "the one line names the project, the directory and this machine"
    assert_contains "$out" "registry.md lists it on: wsl-jeltz, nuc (via ssh)" "and the machines registry.md lists for the project, verbatim"
    assert_file_not_exists "$R_LOG" "nothing launched"
    assert_eq "" "$(cat "$R_TYPED")" "nothing typed"
    out=$(r_run start copy --dry-run 2>&1); rc=$?
    assert_eq 2 "$rc" "a dry run refuses the same way — no plan for a start that cannot happen: $out"
    assert_not_contains "$out" "DRY-RUN" "no plan printed"
    r_teardown; st_setup
    printf '| plain | P2 | — | `%s` |\n' "$TEST_TMPDIR/plain" >> "$RS_REGISTRY"; mkdir -p "$TEST_TMPDIR/plain"
    out=$(r_run start plain 2>&1); rc=$?
    assert_eq 2 "$rc" "refused without a Machines column too: $out"
    assert_contains "$out" "registry.md names no machine with a checkout of it" "and says so instead of guessing"
    r_teardown; st_setup
    rm -rf "$ST_DIR/.git"; echo "gitdir: /somewhere/.git/worktrees/alpha" > "$ST_DIR/.git"   # a linked worktree: .git is a file
    out=$(R_SPAWN=1 r_run start alpha --then startup --start-wait 10 2>&1); rc=$?
    assert_eq 0 "$rc" "a worktree (.git a file) is a checkout: the start goes on: $out"
    r_teardown; st_setup
    # a nested project inside its parent's checkout (registry: fleet-auditor = ~/cfg-agent-fleet/auditor, no .git of its own)
    mkdir -p "$ST_DIR/auditor"; printf '| nested | P2 | alpha | `%s` |\n' "$ST_DIR/auditor" >> "$RS_REGISTRY"
    out=$(R_SPAWN=1 r_run start nested --then startup --start-wait 10 2>&1); rc=$?
    assert_eq 0 "$rc" "a project dir inside a checkout (a parent has .git) is a checkout: the start goes on: $out"
    r_teardown
}
run_test "CFG-1699 start: a project dir without .git is refused before anything starts, naming dir, machine and where registry.md lists it" test_start_refuses_a_dir_without_a_checkout

st_care() {   # <state> <owner pid> [scope] — the care line as lib-care.sh writes it, in the sandboxed care file
    ( source "$REPO_ROOT/global/hooks/lib-care.sh" && care_paths && care_write "$1" "$(date +%s)" "$2" cfg-agent-fleet sid-c 80 "${3:-}" )
}
test_start_refusal_tells_the_caretaker() {   # under an active shift the caretaker learns of the refused start (the owner: "especially not under the caretaker")
    st_setup; local copy="$TEST_TMPDIR/copy" ct out rc f; mkdir -p "$copy"
    printf '| copy | P2 | — | `%s` |\n' "$copy" >> "$RS_REGISTRY"
    sleep 300 >/dev/null 2>&1 & ct=$!; APIDS+=("$ct")
    export CARE_FILE="$TEST_TMPDIR/care" CARE_STATE_DIR="$TEST_TMPDIR/care.d" CARE_LOG="$TEST_TMPDIR/afk.log"
    st_care active "$ct"
    out=$(r_run start copy --then startup 2>&1); rc=$?
    assert_eq 2 "$rc" "refused: $out"
    f=$(ls "$CARE_STATE_DIR/ask/" 2>/dev/null | head -n 1)
    assert_neq "" "$f" "one request is queued for the caretaker in its care state dir — the way afx care ask queues one"
    assert_file_contains "$CARE_STATE_DIR/ask/$f" "sid=-" "from no session"
    assert_file_contains "$CARE_STATE_DIR/ask/$f" "pid=-" "no pid either"
    assert_file_contains "$CARE_STATE_DIR/ask/$f" "project=copy" "labelled with the project"
    assert_file_contains "$CARE_STATE_DIR/ask/$f" "kind=other" "never a restart"
    assert_file_contains "$CARE_STATE_DIR/ask/$f" "text=start of copy refused: $copy on $(st_host) is not a git checkout (no .git); registry.md names no machine with a checkout of it (ordered: fixture: the user's order" \
        "with the refusal and the user's words"
    assert_contains "$out" "; the caretaker (cfg-agent-fleet, pid $ct) is told at its next poll" "and the refusal line says so"
    rm -rf "$CARE_STATE_DIR/ask"
    out=$(R_GATE=1 r_run start copy --caretaker "$ct" 2>&1); rc=$?
    assert_eq 2 "$rc" "the caretaker's own start: refused the same: $out"
    assert_file_not_exists "$CARE_STATE_DIR/ask" "but nothing queued — its own result carries the refusal"
    assert_not_contains "$out" "is told" "and the line does not claim it"
    st_care active "$ct" "alpha beta"
    out=$(r_run start copy 2>&1); rc=$?
    assert_eq 2 "$rc" "refused under a scoped shift: $out"
    assert_file_not_exists "$CARE_STATE_DIR/ask" "a shift whose scope leaves the project out: no caretaker for it, nothing queued"
    st_care armed "$ct"
    out=$(r_run start copy 2>&1); rc=$?
    assert_eq 2 "$rc" "refused while care is only armed: $out"
    assert_file_not_exists "$CARE_STATE_DIR/ask" "armed is no shift: nothing queued"
    assert_not_contains "$out" "is told" "and the line does not claim it"
    rm -f "$CARE_FILE"; unset CARE_FILE CARE_STATE_DIR CARE_LOG
    r_teardown
}
run_test "CFG-1699 start: during an active care shift the refusal is queued for the caretaker (care ask dir); not by the caretaker's own start, out of scope, or when only armed" test_start_refusal_tells_the_caretaker

test_start_resolves_like_af() {  # af: an exact name ignoring case, else a unique prefix; a shared prefix is refused
    local out rc dir2
    st_setup; dir2="$TEST_TMPDIR/alphabet"; mkdir -p "$dir2"; printf '| alphabet | P3 | — | `%s` |\n' "$dir2" >> "$RS_REGISTRY"
    out=$(R_SPAWN=1 r_run start ALPHA --start-wait 10 2>&1); rc=$?
    assert_eq 0 "$rc" "'start ALPHA' resolves alpha, ignoring case: $out"
    assert_eq "$ST_DIR|af --hotswap alpha" "$(cat "$R_LOG")" "an exact name wins over the longer alphabet; af gets the registry name"
    r_teardown
    st_setup; printf '| omega-book | P2 | — | `%s` |\n| omega-opt | P2 | — | `%s` |\n' "$ST_DIR" "$TEST_TMPDIR" >> "$RS_REGISTRY"
    out=$(R_SPAWN=1 r_run start omega-b --start-wait 10 2>&1); rc=$?
    assert_eq 0 "$rc" "'start omega-b' resolves the one project it prefixes: $out"
    assert_eq "$ST_DIR|af --hotswap omega-book" "$(cat "$R_LOG")" "a unique prefix opens what af would open"
    r_teardown
    st_setup; printf '| omega-book | P2 | — | `%s` |\n| omega-opt | P2 | — | `%s` |\n' "$ST_DIR" "$TEST_TMPDIR" >> "$RS_REGISTRY"
    out=$(R_SPAWN=1 r_run start omega --start-wait 10 2>&1); rc=$?
    assert_eq 2 "$rc" "'start omega' matches two projects → exit 2"
    assert_contains "$out" "omega-book" "the refusal lists the candidates"
    assert_contains "$out" "omega-opt" "all of them"
    assert_file_not_exists "$R_LOG" "nothing launched"
    r_teardown
}
run_test "start: the project resolves as af resolves it (case-insensitive, unique prefix; ambiguous refused)" test_start_resolves_like_af

test_start_order_shapes() {  # each case on a fresh fixture, so one case's launch cannot mask another's
    st_setup; local out rc
    out=$(R_SPAWN=1 r_run alpha start "startup, then fix the gate" --start-wait 10 2>&1); rc=$?
    assert_eq 2 "$rc" "'<project> start \"<order>\"' is refused, not run with the order dropped: $out"
    assert_contains "$out" "--then" "the refusal says how to pass the order"
    assert_file_not_exists "$R_LOG" "no terminal opened"
    assert_eq "" "$(cat "$R_TYPED")" "nothing typed"
    r_teardown; st_setup
    out=$(R_SPAWN=1 r_run start alpha --then $'startup\nthen fix the gate' --start-wait 10 2>&1); rc=$?
    assert_eq 2 "$rc" "a multi-line --then is refused: $out"
    assert_contains "$out" "one line" "the refusal says an order is one line"
    assert_file_not_exists "$R_LOG" "refused BEFORE a terminal opens (no orphan session left behind)"
    assert_eq "" "$(cat "$R_TYPED")" "nothing typed"
    r_teardown; st_setup
    out=$(R_SPAWN=1 r_run alpha start --then startup --start-wait 10 2>&1); rc=$?
    assert_eq 0 "$rc" "'<project> start' without text works like 'start <project>': $out"
    assert_eq "$(cat "$R_NEW" 2>/dev/null) startup" "$(cat "$R_SUBMITTED" 2>/dev/null)" "and submits the --then line into the new pid"
    r_teardown
}
run_test "start: an order as a positional word or over several lines is refused BEFORE a terminal opens" test_start_order_shapes

test_start_dry_run() {
    st_setup; local stub="$TEST_TMPDIR/rootstub" out rc; a_root_stub "$stub"
    out=$(RS_WSL=1 RS_INJECT="$stub" RS_START_PID=1 bash "$RS" start alpha --account ultra \
        --then "startup, then report" --ordered "start alpha: startup, then report" --dry-run 2>&1); rc=$?
    assert_eq 0 "$rc" "dry-run exits 0: $out"
    assert_contains "$out" "DRY-RUN" "dry-run announces itself"
    assert_contains "$out" "af --hotswap --account ultra alpha" "it prints the launch command"
    assert_contains "$out" "startup, then report" "and the line it would submit"
    assert_file_not_exists "$R_LOG" "dry-run launched nothing"
    assert_file_not_exists "$stub.calls" "dry-run injected nothing (WSL path, live canary)"
    r_teardown
}
run_test "start --dry-run: prints the plan, launches and injects nothing" test_start_dry_run

test_start_new_session_problems() {
    st_setup; local out rc
    out=$(r_run start alpha --start-wait 1 2>&1); rc=$?
    assert_eq 4 "$rc" "no new session appears → exit 4"
    assert_contains "$out" "step 'new-session'" "the failing step is named"
    r_teardown; st_setup
    out=$(R_SPAWN=1 R_STATUS=waiting r_run start alpha --start-wait 1 2>&1); rc=$?
    assert_eq 4 "$rc" "the new session shows a dialog (status waiting) → exit 4"
    assert_contains "$out" "waiting" "the observed status is reported"
    assert_file_not_exists "$R_SUBMITTED" "nothing submitted into a dialog"
    r_teardown; st_setup
    out=$(R_SPAWN=1 R_SUBMIT_RC=4 r_run start alpha --then startup --start-wait 10 2>&1); rc=$?
    assert_eq 4 "$rc" "the line typed but not confirmed → exit 4"
    assert_contains "$out" "step 'startup'" "the failing step is named"
    assert_contains "$out" "NOT submitted" "and says the line was not submitted"
    r_teardown; st_setup
    out=$(R_SPAWN=1 R_SUBMIT_RC=2 r_run start alpha --then startup --start-wait 10 2>&1); rc=$?
    assert_eq 4 "$rc" "a refusal AFTER the new session opened is exit 4, never 2 ('nothing done'): $out"
    assert_contains "$out" "step 'startup'" "the failing step is named"
    r_teardown
}
run_test "start: no new session / not idle / line not submitted → exit 4 naming the step" test_start_new_session_problems

# ── CFG-1022 re-review: a dialog is "up" only while it is the screen's trailing content ─────────────────────────
# N1: an ANSWERED dialog stays in the 20 KB log tail (on the real log the answered imports dialog was still found at
# 10 000 and 20 000 bytes), so the early report aborted a start whose record came a few seconds after the answer.
# Kept here, not in test-remote-session.sh (at its 800-line warn mark). d_*: lib-remote-session-fixture.sh.
test_screen_dialog_answered_is_not_up() {
    a_setup; local f="$TEST_TMPDIR/screen.log" rc
    sd() { ( rs_screen_text() { cat "$f"; }; rs_screen_dialog 4242 ); }
    { d_trust; d_repl; } > "$f"; sd >/dev/null; rc=$?
    assert_eq 1 "$rc" "trust answered, the prompt drawn after it → no dialog is up"
    { d_imports; d_repl; } > "$f"; sd >/dev/null; rc=$?
    assert_eq 1 "$rc" "imports answered → none"
    { d_trust; d_prompt; } > "$f"; sd >/dev/null; rc=$?
    assert_eq 1 "$rc" "the reviewer's shape: trust, then the prompt → none"
    { d_trust; d_trust_redraw; d_trust_redraw; } > "$f"; assert_eq folder-trust "$(sd)" "a human moving the selection: still up"
    { d_trust; d_repl; d_imports; } > "$f"; assert_eq external-imports "$(sd)" "a dialog drawn after the prompt is up"
    a_teardown
}
run_test "screen: a dialog followed by other output (the prompt) is no longer up; option redraws keep it up (N1)" test_screen_dialog_answered_is_not_up

test_start_dialog_answered_record_late() {   # the reviewer's case: answer at 8 s, record 3 s later, default grace 10 s
    st_setup; local scr="$TEST_TMPDIR/screen.log" out rc new t0; d_trust > "$scr"
    ( for _ in $(seq 1 100); do [ -s "$R_NEW" ] && break; sleep 0.05; done; sleep 8; d_prompt >> "$scr"; sleep 3
      p=$(cat "$R_NEW"); printf '{"pid":%s,"sessionId":"sid-new","status":"idle"}\n' "$p" > "$R_PROFILE/sessions/$p.json" ) & local bg=$!
    t0=$SECONDS; out=$(R_SPAWN=1 R_NOREC=1 R_SCREEN="$scr" r_run start alpha --then startup --start-wait 40 2>&1); rc=$?; wait "$bg"
    new=$(cat "$R_NEW"); echo "  measured: start finished after $(( SECONDS - t0 ))s (answer at 8 s, record at 11 s)"
    assert_eq 0 "$rc" "answered at 8 s, record at 11 s → the start completes, no early abort at 10 s: $out"
    assert_eq "$new startup" "$(cat "$R_SUBMITTED" 2>/dev/null)" "startup submitted into the new pid"
    r_teardown
}
run_test "start: dialog answered at 8 s, record written 3 s later → completes, startup sent (N1, reviewer's case)" test_start_dialog_answered_record_late

test_start_grace_restarts_while_screen_moves() {   # a human moving the selection is not reported mid-move
    st_setup; local scr="$TEST_TMPDIR/screen.log" out rc t0 took; d_trust > "$scr"
    ( for _ in $(seq 1 100); do [ -s "$R_NEW" ] && break; sleep 0.05; done
      for _ in 1 2 3 4 5 6; do sleep 0.6; d_trust_redraw >> "$scr"; done ) & local bg=$!
    t0=$SECONDS; out=$(RS_DIALOG_GRACE=2 R_SPAWN=1 R_NOREC=1 R_SCREEN="$scr" r_run start alpha --start-wait 40 2>&1); rc=$?
    took=$(( SECONDS - t0 )); wait "$bg"; echo "  measured: reported after ${took}s (redraws for ~3.6 s, then a 2 s grace)"
    assert_eq 4 "$rc" "still reported once the screen stood still: $out"
    assert_contains "$out" "folder-trust dialog" "the dialog is named"
    (( took >= 4 )) || { echo "    reported after ${took}s — while the screen was still changing"; return 1; }
    r_teardown
}
run_test "start: the grace restarts while the dialog's screen changes; reported once it stands still (N1)" test_start_grace_restarts_while_screen_moves

# N2: a record-less claude's screen was read through rs_konsole_target, whose rs_tty is a `wsl.exe -u root` probe
# (~140 ms) — every 2 s poll, on WSL, where there is no Konsole. No root probe may run on that path.
test_stuck_claude_runs_no_root_probe() {
    r_setup; local dir="$TEST_TMPDIR/alpha" scr="$TEST_TMPDIR/screen.log" p rc; mkdir -p "$dir"; d_trust > "$scr"
    R_SPAWN=1 R_NOREC=1 R_SCREEN="$scr" "$RS_LAUNCH" "$dir" x; p=$(cat "$R_NEW")
    local stub="$TEST_TMPDIR/rootstub" seq="$TEST_TMPDIR/seq"; s_wsl_stub "$stub"; : > "$seq"
    ( export RS_WSL=1 RS_INJECT="$stub" S_SEQ="$seq"; rs_stuck_claude "$dir" " " && [[ "$RS_STUCK_PID" == "$p" ]] ); rc=$?
    assert_eq 0 "$rc" "the record-less claude at the trust dialog is found"
    assert_eq 0 "$(grep -c '^probe' "$seq")" "with no root probe on the way: $(paste -sd'|' "$seq")"
    ( export RS_WSL=1 RS_INJECT="$stub" S_SEQ="$seq"; rs_tty "$p" >/dev/null )
    assert_eq 1 "$(grep -c '^probe' "$seq")" "control: the stub does record a root probe when one runs"
    r_teardown
}
run_test "stuck claude: finding a record-less claude at a dialog runs no wsl.exe root probe (N2)" test_stuck_claude_runs_no_root_probe

# ── Layer B: real ptys + root injector ────────────────────────────────────────
# B_RS_ENV / b_prompts: lib-remote-session-fixture.sh.
if (( HAVE_ROOT )); then

test_real_send_long_line() {
    local cc="$TEST_TMPDIR/cc"; mkdir -p "$cc/sessions"
    b_spawn one "$cc"; local one=$B_CLA recv1=$B_RECV
    local long; long=$(printf 'order-%03d ' $(seq 1 33))
    local out rc; out=$(env "${B_RS_ENV[@]}" RS_CC_DIR="$cc" bash "$RS" "$one" send "$long" --ordered "test: the user's order" 2>&1); rc=$?
    assert_eq 0 "$rc" "send of a ${#long}-byte line is confirmed submitted: $out"
    assert_eq "$long" "$(cat "$recv1")" "the session read exactly that line once — one Enter, no retry"
    assert_eq 1 "$(b_prompts "$cc/projects/-fake/sid-init.jsonl" "$long")" "its transcript records the prompt once"
    b_teardown
}
run_test "real pty: send of a 330-byte line is typed, entered separately and confirmed" test_real_send_long_line

test_real_send_swallowed_enter() {
    local cc="$TEST_TMPDIR/cc"; mkdir -p "$cc/sessions"
    b_spawn one "$cc"; local recv1=$B_RECV; touch "$recv1.swallow"
    local out rc; out=$(env "${B_RS_ENV[@]}" RS_CC_DIR="$cc" bash "$RS" "$B_CLA" send "hello there" --ordered "test: the user's order" 2>&1); rc=$?
    assert_eq 0 "$rc" "the first Enter swallowed, the retry submits: $out"
    assert_eq "hello there|" "$(paste -sd'|' "$recv1")" "the text once, then one retry Enter (an empty line)"
    assert_eq 1 "$(b_prompts "$cc/projects/-fake/sid-init.jsonl" "hello there")" "the prompt is recorded once"
    b_teardown
}
run_test "real pty: a swallowed Enter is retried and the prompt confirmed" test_real_send_swallowed_enter

test_real_send_never_submitted() {
    local cc="$TEST_TMPDIR/cc"; mkdir -p "$cc/sessions"
    b_spawn one "$cc"; local one=$B_CLA recv1=$B_RECV; touch "$recv1.nosubmit"
    local out rc; out=$(env "${B_RS_ENV[@]}" RS_CC_DIR="$cc" bash "$RS" "$one" send "hello there" --ordered "test: the user's order" 2>&1); rc=$?
    assert_eq 4 "$rc" "never recorded → exit 4"
    assert_contains "$out" "typed but NOT submitted" "the failure is loud"
    assert_eq "hello there||" "$(paste -sd'|' "$recv1")" "the text + Enter, then exactly two retry Enters"
    assert_eq 0 "$(b_prompts "$cc/projects/-fake/sid-init.jsonl" "hello there")" "nothing recorded"
    assert_success kill -0 "$one"
    b_teardown
}
run_test "real pty: never submitted → exit 4 after exactly two retries" test_real_send_never_submitted

test_real_start_submits_then_line() {
    local cc="$TEST_TMPDIR/cc" fk="$TEST_TMPDIR/newfake" dir="$TEST_TMPDIR/alpha" reg="$TEST_TMPDIR/registry.md"
    mkdir -p "$cc/sessions" "$dir"; b_fake_write "$fk"; mkfifo "$fk/fifo"
    printf '| Project | Pri | Parent | Path |\n|---|---|---|---|\n| alpha | P2 | — | `%s` |\n' "$dir" > "$reg"
    # the "new terminal": a fake claude in <dir> under script(1), recording itself in $B_CC; its
    # transcript appears only with the first prompt, as for a brand-new CC session
    cat > "$TEST_TMPDIR/launch" << 'EOF'
#!/usr/bin/env bash
echo "$1|$2" >> "$B_FAKE/launch.log"
cd "$1" || exit 1
CC_DIR="$B_CC" CLAUDE_CONFIG_DIR="$B_CC" FAKE_LAZY_TR=1 setsid bash -c \
    "exec script -q -f -e -c '$B_FAKE/claude $B_FAKE/fake.sh $B_FAKE/recv.txt' '$B_FAKE/session.log'" <>"$B_FAKE/fifo" >/dev/null 2>&1 &
echo "$!" > "$B_FAKE/script.pid"
EOF
    chmod +x "$TEST_TMPDIR/launch"
    local line="startup, then report the gate" out rc
    out=$(env "${B_RS_ENV[@]}" RS_CC_DIR="$cc" RS_REGISTRY="$reg" RS_LAUNCH="$TEST_TMPDIR/launch" B_FAKE="$fk" B_CC="$cc" \
        bash "$RS" start alpha --then "$line" --ordered "start alpha and tell it: $line" --start-wait 20 2>&1); rc=$?
    local new; new=$(basename "$(ls "$cc"/sessions/*.json 2>/dev/null | head -1)" .json)
    BPIDS+=("$(cat "$fk/script.pid" 2>/dev/null)" "$new")
    assert_eq 0 "$rc" "start completes: $out"
    assert_eq "$dir|af --hotswap alpha" "$(cat "$fk/launch.log")" "the terminal ran af --hotswap alpha in the project dir"
    assert_eq "$line" "$(cat "$fk/recv.txt")" "the new session read the --then line once"
    assert_eq 1 "$(b_prompts "$cc/projects/-fake/sid-init.jsonl" "$line")" \
        "ACCEPTANCE: the new session's transcript (created by that prompt) records the line as submitted"
    assert_contains "$out" "new pid $new" "the report names the new pid"
    b_teardown
}
run_test "real pty: start opens a new session and its --then line is confirmed SUBMITTED" test_real_start_submits_then_line

else
    skip_test "real pty: send of a 330-byte line"        "$ROOT_WHY"
    skip_test "real pty: swallowed Enter retried"        "$ROOT_WHY"
    skip_test "real pty: never submitted → exit 4"       "$ROOT_WHY"
    skip_test "real pty: start submits the --then line"  "$ROOT_WHY"
fi

suite_summary
