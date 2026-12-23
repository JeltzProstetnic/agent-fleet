#!/usr/bin/env bash
# Tests for setup/scripts/remote-session-submit-lib.sh (CFG-1006, review round 2): what a submission
# leaves in the target session's INPUT BOX. Whatever sits there when Enter lands goes out WITH the
# order as one merged prompt — and runs. So the input line is cleared (Ctrl+K, then Ctrl+U) before
# typing and again whenever we give up, and a merged prompt is reported as such, never as "retry".
#   A. fixture /proc + fake transcripts, keystrokes stubbed (s_* in lib-remote-session-fixture.sh)
#   B. the tmux and Konsole key paths, with fake tmux / qdbus binaries on PATH
#   C. tty-inject.py --clear parse refusals (no device)
#   D. REAL ptys: a fake claude whose input box Ctrl+U empties, typed into by the root injector.
#      SKIPPED with the reason where no root path exists.
#   E. a long line (CFG-1387): typed in short writes, the dialog guard read between, byte for byte
# No real Claude Code session is ever touched.
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/lib-remote-session-fixture.sh"

suite_header "remote-session submit lib: the input box (CFG-1006)"

# ── A. rs_prompt_state: submitted / queued / merged / none ────────────────────
test_prompt_state_words() {
    a_setup; local d="$TEST_TMPDIR"
    t_user "$d/s.jsonl" "hello there"
    assert_eq submitted "$(rs_prompt_state "$d/s.jsonl" 0 "hello there")" "a prompt that IS the text → submitted"
    t_queued "$d/q.jsonl" "hello there"
    assert_eq queued "$(rs_prompt_state "$d/q.jsonl" 0 "hello there")" "an enqueue of it, not pulled back → queued"
    t_user "$d/m.jsonl" "a stale drafthello there"
    assert_eq merged "$(rs_prompt_state "$d/m.jsonl" 0 "hello there")" "the box's old text + ours in one prompt → merged"
    t_user "$d/n.jsonl" "hello therea stale draft"
    assert_eq merged "$(rs_prompt_state "$d/n.jsonl" 0 "hello there")" "ours + text after the cursor → merged"
    t_queued "$d/mq.jsonl" "a stale drafthello there"
    assert_eq merged "$(rs_prompt_state "$d/mq.jsonl" 0 "hello there")" "merged in a busy session's queue → merged"
    t_user "$d/o.jsonl" "something else"
    assert_eq none "$(rs_prompt_state "$d/o.jsonl" 0 "hello there")" "an unrelated prompt → none"
    assert_eq none "$(rs_prompt_state "$d/missing.jsonl" 0 "hello there")" "no transcript → none"
    t_user "$d/x.jsonl" "a stale drafthello there"; t_user "$d/x.jsonl" "hello there"
    assert_eq submitted "$(rs_prompt_state "$d/x.jsonl" 0 "hello there")" "an exact prompt wins over a merged one"
    a_teardown
}
run_test "prompt state: submitted, queued, merged (the text inside a longer line) or none" test_prompt_state_words

# CFG-1564 incident (2026-12-17 16:2x): a 520-character send arrived with ONE ';' missing ('already built; he looks'
# → 'already built he looks') and sat in CC's queue, and the check reported "NOT submitted … our text was cleared".
# A prompt or enqueue that nearly equals a long text (≥ 95 % alike, ≥ 20 characters) is "altered": it went out.
test_prompt_state_altered() {
    a_setup; local d="$TEST_TMPDIR" want got
    want="The noelle mod is already built; he looks at it in X4 tonight, then we tune the hips and the normals together."
    got="The noelle mod is already built he looks at it in X4 tonight, then we tune the hips and the normals together."
    t_queued "$d/aq.jsonl" "$got"
    assert_eq altered "$(rs_prompt_state "$d/aq.jsonl" 0 "$want")" "the incident: a queued line one ';' short → altered, not none"
    t_user "$d/au.jsonl" "$got"
    assert_eq altered "$(rs_prompt_state "$d/au.jsonl" 0 "$want")" "the same as a user prompt → altered"
    t_user "$d/far.jsonl" "The noelle mod is not built yet; ask him tomorrow what the hips should look like, nothing tonight."
    assert_eq none "$(rs_prompt_state "$d/far.jsonl" 0 "$want")" "a different line of similar length → none"
    t_user "$d/short.jsonl" "yes, go"
    assert_eq none "$(rs_prompt_state "$d/short.jsonl" 0 "yes go")" "short texts never fuzzy-match (< 20 characters) → none"
    t_user "$d/ex.jsonl" "$want"
    assert_eq submitted "$(rs_prompt_state "$d/ex.jsonl" 0 "$want")" "the exact line still wins → submitted"
    ( RS_POLL=0.1; T_ALT="$d/aq.jsonl"; rs_transcript_of() { echo "$T_ALT"; }; rs_wait_submitted 1 "$want" "$T_ALT" 0 1 ); local rc=$?
    assert_eq 2 "$rc" "rs_wait_submitted stops on altered like on merged: rc 2, no retry (measured $rc)"
    assert_contains "$(RS_SUBMIT_STATE=altered rs_merged_why 1)" "ALTERED" "the report says the line went out altered"
    a_teardown
}
run_test "CFG-1564: a near-equal prompt or queue entry is 'altered' (it went out), never 'none'" test_prompt_state_altered

# A multi-line draft (Shift+Enter) the clear did not fully remove puts other LINES around ours. Only
# queued prompts are legitimately sent together, and each of those is confirmed by its own enqueue.
test_prompt_state_draft_lines_are_merged() {
    a_setup; local d="$TEST_TMPDIR"
    t_user "$d/a.jsonl" $'hello there\ne'
    assert_eq merged "$(rs_prompt_state "$d/a.jsonl" 0 "hello there")" "a draft line left after ours, no enqueue → merged, never submitted"
    t_user "$d/b.jsonl" $'x\nhello there'
    assert_eq merged "$(rs_prompt_state "$d/b.jsonl" 0 "hello there")" "a draft line left before ours → merged, not none"
    t_queued "$d/c.jsonl" $'hello there\ne'
    assert_eq merged "$(rs_prompt_state "$d/c.jsonl" 0 "hello there")" "a busy session's enqueue of ours plus a draft line → merged"
    t_queued "$d/q.jsonl" "other order"; t_queued "$d/q.jsonl" "hello there"; t_user "$d/q.jsonl" $'other order\nhello there'
    assert_eq submitted "$(rs_prompt_state "$d/q.jsonl" 0 "hello there")" "ours enqueued, then sent merged with another queued prompt → submitted"
    a_teardown
}
run_test "prompt state: our text on one line among others is merged, unless its own enqueue confirms it" test_prompt_state_draft_lines_are_merged

# 2026-12-23 15:08 (a session's owner: "a message i sent and got through sits in the message queue labeled as not delivered"):
# Claude Code 2.1.348 recorded a long bracketed paste as '\n\n<pasted_content id="45ed">\n<line>\n</pasted_content id="45ed">\n'.
# Our line, alone inside one such wrapper, IS the prompt: submitted (queued for an enqueue), never merged.
test_prompt_state_pasted_wrapper() {
    a_setup; local d="$TEST_TMPDIR"
    t_user "$d/w.jsonl" $'\n\n<pasted_content id="45ed">\nhello there\n</pasted_content id="45ed">\n'
    assert_eq submitted "$(rs_prompt_state "$d/w.jsonl" 0 "hello there")" "the incident: our line alone in a pasted_content wrapper → submitted"
    t_queued "$d/wq.jsonl" $'<pasted_content id="a1">\nhello there\n</pasted_content id="a1">'
    assert_eq queued "$(rs_prompt_state "$d/wq.jsonl" 0 "hello there")" "the same wrapper in a busy session's enqueue → queued"
    t_user "$d/wm.jsonl" $'a stale draft\n<pasted_content id="45ed">\nhello there\n</pasted_content id="45ed">'
    assert_eq merged "$(rs_prompt_state "$d/wm.jsonl" 0 "hello there")" "draft text outside the wrapper → still merged"
    t_user "$d/wi.jsonl" $'<pasted_content id="45ed">\nx\nhello there\n</pasted_content id="45ed">'
    assert_eq merged "$(rs_prompt_state "$d/wi.jsonl" 0 "hello there")" "another line inside the wrapper → still merged"
    a_teardown
}
run_test "prompt state: our line alone in Claude Code's pasted_content wrapper is submitted, not merged" test_prompt_state_pasted_wrapper

# ── A. rs_submit_line: the input box before typing and after giving up ────────
test_submit_preclear_failure_types_nothing() {
    s_setup
    local r; r=$(S_ON=1 S_CLEAR_FAIL_ON=1 s_submit "startup")
    assert_eq "3 0" "$r" "the input line cannot be cleared → rc 3"
    assert_eq "clear" "$(s_keys)" "no text typed onto whatever may sit in the box"
    assert_file_contains "$TEST_TMPDIR/err" "nothing typed" "the reason says nothing was typed"
    s_teardown
}
run_test "submit: an input line that cannot be cleared first → rc 3, the text never typed" test_submit_preclear_failure_types_nothing

test_submit_merged_is_reported_not_retried() {
    s_setup
    local r; r=$(S_ON=1 S_MERGE="a stale draft " s_submit "hello there")
    assert_eq "4 1" "$r" "a merged prompt → rc 4 after the ONE Enter that sent it"
    assert_eq "clear|text:hello there|enter|clear" "$(s_keys)" "no further Enter; the line is cleared once more"
    assert_eq merged "$(cat "$TEST_TMPDIR/state")" "RS_SUBMIT_STATE says merged"
    assert_file_contains "$TEST_TMPDIR/err" "MERGED" "the reason says merged"
    assert_file_contains "$TEST_TMPDIR/err" "has run" "and that the merged prompt has run (or is queued)"
    assert_file_contains "$TEST_TMPDIR/err" "transcript" "and to read the target's transcript first"
    assert_file_not_contains "$TEST_TMPDIR/err" "may still sit" "never an invitation to retry"
    s_teardown
}
run_test "submit: an order merged with old box text → rc 4 'MERGED … has run', no more Enters" test_submit_merged_is_reported_not_retried

test_submit_queued_state() {
    s_setup
    local r; r=$(S_ON=1 S_QUEUE=1 s_submit "hello there")
    assert_eq "0 1" "$r" "an enqueue of the text → rc 0 after one Enter"
    assert_eq queued "$(cat "$TEST_TMPDIR/state")" "RS_SUBMIT_STATE says queued, not submitted"
    s_teardown; s_setup
    r=$(S_ON=1 s_submit "hello there")
    assert_eq submitted "$(cat "$TEST_TMPDIR/state")" "a user prompt → RS_SUBMIT_STATE submitted"
    s_teardown
}
run_test "submit: a busy session's enqueue is state 'queued', a user prompt 'submitted'" test_submit_queued_state

test_submit_late_enter_counts() {
    s_setup; : > "$S_TR"   # a session WITH a transcript (one without gets no retry and no clear: CFG-1043, below)
    local r; r=$(S_ON=0 S_LATE_ON_CLEAR=2 s_submit "hello there")
    assert_eq "0 3" "$r" "the prompt landed while we gave up → the final transcript read confirms it, rc 0"
    assert_eq "clear|text:hello there|enter|enter|enter|clear" "$(s_keys)" "the give-up clear ran first"
    assert_eq submitted "$(cat "$TEST_TMPDIR/state")" "state submitted"
    s_teardown
}
run_test "submit: a late Enter is read from the transcript after the give-up clear → rc 0" test_submit_late_enter_counts

test_submit_dialog_then_cleared() {
    s_setup; export RS_DIALOG_WAIT=5
    # the dialog closes 0.3 s after it came up (the typing stub raises it)
    ( for _ in $(seq 1 50); do grep -q waiting "$CC/sessions/$S_PID.json" && break; sleep 0.1; done
      sleep 0.3; s_status idle ) & local bg=$!
    local r; r=$(S_ON=1 S_DIALOG_ON_TYPE=1 s_submit "startup")
    wait "$bg"
    assert_eq "4 0" "$r" "a dialog after the text → no Enter, rc 4"
    assert_eq "clear|text:startup|clear" "$(s_keys)" "once the dialog is gone our text is cleared — never Enter"
    assert_file_contains "$TEST_TMPDIR/err" "cleared from its input line" "the reason says the text was cleared"
    s_teardown
}
run_test "submit: a dialog after the text → wait it out, then clear our text (never Enter)" test_submit_dialog_then_cleared

# The guard is read once before the clear; a dialog that comes up after that read — during the clear or
# the key gap — must still never receive the text (a '2' in it would pick a selector option).
test_submit_dialog_during_preclear() {
    s_setup
    local r; r=$(S_ON=1 S_DIALOG_ON_CLEAR=1 s_submit "update 2 files")
    assert_eq "3 0" "$r" "a dialog up by the time the line is cleared → rc 3, no Enter"
    assert_eq "clear" "$(s_keys)" "not one character of the text reaches the selector"
    assert_file_contains "$TEST_TMPDIR/err" "dialog" "the reason names the dialog"
    assert_file_contains "$TEST_TMPDIR/err" "NOT typed" "and says the text was not typed"
    s_teardown
}
run_test "submit: a dialog that comes up during the pre-clear → the text is never typed, rc 3" test_submit_dialog_during_preclear

test_submit_giveup_clear_fails_loudly() {
    s_setup; : > "$S_TR"   # a session WITH a transcript
    local r; r=$(S_ON=0 S_CLEAR_FAIL_ON=2 s_submit "startup")
    assert_eq "4 3" "$r" "never submitted → rc 4"
    assert_file_contains "$TEST_TMPDIR/err" "could NOT be cleared" "a failed give-up clear is said out loud"
    assert_file_contains "$TEST_TMPDIR/err" "Ctrl+U" "with the key that clears it by hand"
    s_teardown
}
run_test "submit: a give-up clear that fails says so, with the key to clear it by hand" test_submit_giveup_clear_fails_loudly

test_submit_reason_names_the_real_rule() {
    s_setup; : > "$S_TR"   # a session WITH a transcript
    S_ON=0 s_submit "startup" >/dev/null
    assert_file_contains "$TEST_TMPDIR/err" "equal to the text" "the reason states the rule the matcher applies"
    assert_file_not_contains "$TEST_TMPDIR/err" "starting with" "not the retired 'starting with the text'"
    assert_file_contains "$TEST_TMPDIR/err" "before sending again" "and says what to do before any resend"
    s_teardown
}
run_test "submit: the not-submitted reason names the equality rule and says read before resending" test_submit_reason_names_the_real_rule

# ── CFG-1043 data point 1: a session with NO transcript yet ──────────────────────────────────
# A /clear-ed (or brand-new) session writes its transcript with its first PROCESSED prompt — after its
# SessionStart hooks, ~100 s here (measured 2026-11-19). Live: `startup` typed right after /clear was taken,
# no file showed for 24 s, two more Enters and a clear went into the live session, exit 4 "NOT submitted".
test_submit_no_transcript_waits_for_the_file() {
    s_setup; assert_file_not_exists "$S_TR" "no transcript before the first prompt"
    ( sleep 1.5; t_user "$S_TR" "startup" ) & local bg=$!   # the session processes the prompt after its hooks
    local r; r=$(S_ON=0 s_submit "startup"); wait "$bg"
    assert_eq "0 1" "$r" "confirmed once the file appears — after ONE Enter, no retry"
    assert_eq "clear|text:startup|enter" "$(s_keys)" "no second Enter and no clearing keys while the file is awaited"
    assert_eq submitted "$(cat "$TEST_TMPDIR/state")" "state submitted"
    s_teardown
}
run_test "submit (CFG-1043): no transcript yet → the first prompt's file is waited for, Enter pressed once" test_submit_no_transcript_waits_for_the_file

test_submit_no_transcript_never_appears() {
    s_setup; export SHUTDOWN_FOLLOW_DIR="$TEST_TMPDIR/sf-state"; mkdir -p "$SHUTDOWN_FOLLOW_DIR"
    printf 'startup\n%s\n\n' "$(date +%s)" > "$SHUTDOWN_FOLLOW_DIR/stamp.$S_PID"   # as the typing primitive leaves it
    local s=$SECONDS r; r=$(S_ON=0 s_submit "startup")
    assert_eq "4 1" "$r" "no file within RS_SUBMIT_FIRST_WAIT → rc 4 after exactly one Enter"
    assert_eq 1 "$(( SECONDS - s >= 2 ))" "it waited RS_SUBMIT_FIRST_WAIT (2 s) for the file ($(( SECONDS - s )) s)"
    assert_eq "clear|text:startup|enter" "$(s_keys)" "no retry Enter and NO give-up clear: the line may already be in"
    assert_file_contains "$TEST_TMPDIR/err" "no transcript appeared" "the reason says why it cannot be confirmed"
    assert_file_contains "$TEST_TMPDIR/err" "NOT cleared" "and that nothing was cleared"
    assert_file_exists "$SHUTDOWN_FOLLOW_DIR/stamp.$S_PID" "the typing stamp stays: the line may still fire the prompt hook"
    unset SHUTDOWN_FOLLOW_DIR; s_teardown
}
run_test "submit (CFG-1043): no transcript ever → rc 4 after one Enter, nothing retried, nothing cleared" test_submit_no_transcript_never_appears

test_submit_giveup_clear_removes_the_stamp() {
    s_setup; : > "$S_TR"; export SHUTDOWN_FOLLOW_DIR="$TEST_TMPDIR/sf-state"; mkdir -p "$SHUTDOWN_FOLLOW_DIR"
    printf 'startup\n%s\n\n' "$(date +%s)" > "$SHUTDOWN_FOLLOW_DIR/stamp.$S_PID"
    local r; r=$(S_ON=0 s_submit "startup")
    assert_eq "4 3" "$r" "a session with a transcript: retried, then given up"
    assert_file_not_exists "$SHUTDOWN_FOLLOW_DIR/stamp.$S_PID" "the give-up clear took the stamp with the line"
    unset SHUTDOWN_FOLLOW_DIR; s_teardown
}
run_test "submit: a give-up that clears the line removes its typing stamp" test_submit_giveup_clear_removes_the_stamp

# On WSL each tty lookup is a root exec (~0.12 s). The dialog guard is only as good as the time between
# its read and the key: the input target is resolved ONCE, before the guard, so no lookup sits between a
# guard read and its injection — on send (rs_submit_line, incl. its give-up clear) and, where the driver
# remote-session.sh is shipped, on its exit command line too (the lib alone where it is not).
test_guard_read_is_next_to_its_key() {
    a_setup; local p gaps want=6 what="send (clear, text, 3 Enters, give-up clear)"
    p=$(a_spawn claude /dev/pts/40 /home/user/x claude); mkdir -p "$CC/projects/-x"
    export S_TR="$CC/projects/-x/sid-$p.jsonl" S_SEQ="$TEST_TMPDIR/seq" S_BOX="$TEST_TMPDIR/box"; : > "$S_SEQ"
    : > "$S_TR"   # a session WITH a transcript: the retries and the give-up clear measured here need one (CFG-1043)
    s_wsl_stub "$TEST_TMPDIR/root"
    export RS_WSL=1 RS_INJECT="$TEST_TMPDIR/root" RS_TMUX=/bin/false RS_POLL=0.1 RS_KEY_GAP=0 RS_SUBMIT_WAIT=1 RS_CLEAR_PRESSES=8
    if [[ -f "$RS" ]]; then
        want=9; what="$what + exit (clear, text, Enter, clear)"
        ( source "$RS"; rs_dialog_up() { echo guard >> "$S_SEQ"; [[ "$(rs_session_field "$1" status)" == waiting ]]; }
          rs_gate_arm "$p"; S_NOREC=1 rs_submit_line "$p" "hello there" 2>/dev/null   # armed as the caller's rs_safety_check would (CFG-1083 F1)
          RS_START_PID=1 main "$p" exit --max-wait 1 --ordered "test: the user's order" >/dev/null 2>&1 )   # past the typing gate (CFG-1028)
    else
        ( source "$LIB"; rs_dialog_up() { echo guard >> "$S_SEQ"; [[ "$(rs_session_field "$1" status)" == waiting ]]; }
          rs_gate_arm "$p"; S_NOREC=1 rs_submit_line "$p" "hello there" 2>/dev/null )
    fi
    gaps=$(s_guard_gaps "$S_SEQ")
    assert_eq 1 "$(( $(wc -l <<<"$gaps") >= want ))" "$what: every key had its guard read (measured guard→key pairs: $(wc -l <<<"$gaps"), expected at least $want)"
    assert_eq "" "$(grep -v '^0$' <<<"$gaps" | paste -sd,)" "no root lookup between a guard read and its key (measured lookups per pair: $(paste -sd, <<<"$gaps"))"
    unset S_TR S_SEQ S_BOX RS_WSL RS_INJECT RS_TMUX RS_POLL RS_KEY_GAP RS_SUBMIT_WAIT RS_CLEAR_PRESSES
    a_teardown
}
run_test "dialog guard: the input target is resolved before the guard read, so the key follows it directly (WSL)" test_guard_read_is_next_to_its_key

# ── B. tmux and Konsole branches, fake binaries on PATH ────────────────────────
# k_bin — fake `tmux` (display answers the pane's tty from $FAKE_LOG/pane-tty; anything else is logged,
# %q-quoted, its start time to tmux.times) and fake `qdbus` (one Konsole service with /Sessions/1,
# processId from $FAKE_LOG/konsole-pid, sendText logged %q-quoted, its payload length to konsole.len and
# its start time to konsole.times) in $FB, to be put first on PATH.
k_bin() {
    FB="$TEST_TMPDIR/fakebin"; FAKE_LOG="$TEST_TMPDIR/fake"; mkdir -p "$FB" "$FAKE_LOG"; export FAKE_LOG
    cat > "$FB/tmux" << 'EOF'
#!/usr/bin/env bash
[[ "$1" == display ]] && { cat "$FAKE_LOG/pane-tty"; exit 0; }
# Q-1670-FLOOR: capture-pane is a read (no key): the screen from pane-screen, none by default — so the clear runs as before
[[ "$1" == capture-pane ]] && { cat "$FAKE_LOG/pane-screen" 2>/dev/null; exit 0; }
# CFG-1564: a -H write is the hex tail (';' / '\') of the chunk just typed — decoded onto that line, no time of its own
if [[ "$1" == send-keys && "$4" == -H ]]; then
    t=""; for h in "${@:5}"; do t+=$(printf "\\x$h"); done
    printf '%q ' "$@" >> "$FAKE_LOG/tmux.log"; echo >> "$FAKE_LOG/tmux.log"
    if [[ -s "$FAKE_LOG/tmux.text" ]]; then truncate -s -1 "$FAKE_LOG/tmux.text"; printf '%s\n' "$t" >> "$FAKE_LOG/tmux.text"; else printf '%s\n' "$t" >> "$FAKE_LOG/tmux.text"; fi
    exit 0
fi
# CFG-1670: a long text comes as ONE paste — load-buffer -b <name> - stores stdin; paste-buffer -d -p -b <name> -t <pane> is
# logged like a write and its text goes to tmux.text raw as one line; the buffer is gone with -d
if [[ "$1" == load-buffer ]]; then n=""; while (( $# )); do [[ "$1" == -b ]] && n="$2"; shift; done; cat > "$FAKE_LOG/buf.$n"; exit 0; fi
if [[ "$1" == paste-buffer ]]; then
    date +%s.%N >> "$FAKE_LOG/tmux.times"; printf '%q ' "$@" >> "$FAKE_LOG/tmux.log"; echo >> "$FAKE_LOG/tmux.log"
    n=""; d=0; while (( $# )); do [[ "$1" == -b ]] && n="$2"; [[ "$1" == -d ]] && d=1; shift; done
    cat "$FAKE_LOG/buf.$n" >> "$FAKE_LOG/tmux.text"; echo >> "$FAKE_LOG/tmux.text"; (( d )) && rm -f "$FAKE_LOG/buf.$n"; exit 0
fi
date +%s.%N >> "$FAKE_LOG/tmux.times"
printf '%q ' "$@" >> "$FAKE_LOG/tmux.log"; echo >> "$FAKE_LOG/tmux.log"
[[ "$4" == -l && "$5" == -- ]] && set -- "${@:1:4}" "${@:6}"; if [[ "$4" == -l ]]; then printf '%s\n' "$5" >> "$FAKE_LOG/tmux.text"; fi   # a literal text write, raw (CFG-1387)
EOF
    cat > "$FB/qdbus" << 'EOF'
#!/usr/bin/env bash
case $# in
  0) printf 'org.freedesktop.DBus\norg.kde.konsole-4711\n' ;;
  1) printf '/Windows/1\n/Sessions/1\n' ;;
  *) case "$3" in
       org.kde.konsole.Session.processId) cat "$FAKE_LOG/konsole-pid" ;;
       org.kde.konsole.Session.sendText) date +%s.%N >> "$FAKE_LOG/konsole.times"; echo "${#4}" >> "$FAKE_LOG/konsole.len"
                                         printf '%s %q\n' "$1$2" "$4" >> "$FAKE_LOG/konsole.log"
                                         printf '%s\n' "$4" >> "$FAKE_LOG/konsole.text" ;;
     esac ;;
esac
EOF
    chmod +x "$FB/tmux" "$FB/qdbus"
}
# k_min_gap <times-file> — the shortest pause between two consecutive writes, in seconds (9 if < 2 writes)
k_min_gap() { awk 'NR > 1 { d = $1 - p; if (m == "" || d < m) m = d } { p = $1 } END { printf "%.3f\n", (m == "" ? 9 : m) }' "$1"; }

test_tmux_branch_keys() {
    a_setup; k_bin
    local p; p=$(a_spawn claude /dev/pts/40 /home/user/x claude)
    printf 'TMUX_PANE=%%7\0' > "$PROC/$p/environ"; echo /dev/pts/40 > "$FAKE_LOG/pane-tty"
    ( PATH="$FB:$PATH"; RS_TMUX=tmux RS_CLEAR_PRESSES=3
      rs_gate_arm "$p"; rs_type_text "$p" "hello there"; rs_press_enter "$p"; rs_clear_input "$p" )   # armed (CFG-1083 F1)
    assert_eq "send-keys -t %7 -l -- hello\\ there |send-keys -t %7 Enter |send-keys -t %7 C-k C-k C-k C-u C-u C-u " \
        "$(paste -sd'|' "$FAKE_LOG/tmux.log")" \
        "tmux: the text literally (-l) with no Enter, Enter alone, then 3× Ctrl+K + 3× Ctrl+U as key names"
    assert_file_not_exists "$FAKE_LOG/konsole.log" "nothing went to Konsole"
    unset FAKE_LOG; a_teardown
}
run_test "keys (tmux): rs_type_text types without Enter; Enter and the line clear are separate send-keys" test_tmux_branch_keys

# Claude Code 2.1.280 reads a control byte as a key ONLY when it arrives in a read of fewer than 64 bytes;
# a read of 64+ bytes is one text token whose control bytes do nothing (bin/claude.exe offset 191421218).
# So the default clear never goes in as one burst — 128 bytes of Ctrl+K/Ctrl+U were read as [21,107],
# [50,78], [37,91]: 0 Ctrl+U keys — but in writes of a few keys, paused between, on every path.
test_default_clear_small_writes() {
    a_setup; k_bin
    local p n gap max ks; p=$(a_spawn claude /dev/pts/40 /home/user/x claude)
    printf 'TMUX_PANE=%%7\0' > "$PROC/$p/environ"; echo /dev/pts/40 > "$FAKE_LOG/pane-tty"
    read -r n gap < <( unset RS_CLEAR_PRESSES RS_CLEAR_BATCH RS_CLEAR_GAP; source "$LIB"; PATH="$FB:$PATH"; RS_TMUX=tmux
                       rs_gate_arm "$p"; rs_clear_input "$p" >/dev/null 2>&1; echo "$RS_CLEAR_PRESSES ${RS_CLEAR_GAP:-0}" )
    ks=$(tr ' ' '\n' < "$FAKE_LOG/tmux.log")
    assert_eq "$n $n" "$(grep -cx 'C-k' <<<"$ks") $(grep -cx 'C-u' <<<"$ks")" "tmux: the default clear is ${n}× Ctrl+K then ${n}× Ctrl+U"
    max=$(awk '{ if (NF - 3 > m) m = NF - 3 } END { print m + 0 }' "$FAKE_LOG/tmux.log")
    assert_eq 1 "$(( max <= 16 ))" "tmux: no write carries more than 16 keys (measured: largest $max keys in $(wc -l < "$FAKE_LOG/tmux.log") write(s))"
    assert_eq 1 "$(awk -v g="$gap" 'BEGIN { print (g > 0) }')" "a pause between the writes is configured (RS_CLEAR_GAP: $gap)"
    assert_eq 1 "$(awk -v m="$(k_min_gap "$FAKE_LOG/tmux.times")" -v g="$gap" 'BEGIN { print (m >= g) }')" \
        "tmux: consecutive writes are at least RS_CLEAR_GAP ($gap s) apart (measured shortest: $(k_min_gap "$FAKE_LOG/tmux.times") s)"
    : > "$FAKE_LOG/tmux.log"; echo "$p" > "$FAKE_LOG/konsole-pid"; rm -f "$PROC/$p/environ"   # now a Konsole tab
    ( unset RS_CLEAR_PRESSES RS_CLEAR_BATCH RS_CLEAR_GAP; source "$LIB"; PATH="$FB:$PATH"; RS_TMUX=tmux RS_QDBUS=qdbus
      rs_gate_arm "$p"; rs_clear_input "$p" >/dev/null 2>&1 )
    assert_eq "$(( 2 * n ))" "$(awk '{ s += $1 } END { print s + 0 }' "$FAKE_LOG/konsole.len")" "Konsole: ${n}+${n} clearing bytes in all"
    max=$(sort -n "$FAKE_LOG/konsole.len" | tail -1)
    assert_eq 1 "$(( max <= 16 ))" "Konsole: no sendText carries more than 16 bytes (measured: largest $max)"
    assert_eq 1 "$(awk -v m="$(k_min_gap "$FAKE_LOG/konsole.times")" -v g="$gap" 'BEGIN { print (m >= g) }')" \
        "Konsole: consecutive writes at least $gap s apart (measured shortest: $(k_min_gap "$FAKE_LOG/konsole.times") s)"
    unset FAKE_LOG; a_teardown
}
run_test "keys: the default clear goes in as writes of ≤ 16 keys, paused between (tmux, Konsole)" test_default_clear_small_writes

test_konsole_branch_keys() {
    a_setup; k_bin
    local p; p=$(a_spawn claude /dev/pts/40 /home/user/x claude)
    echo "$p" > "$FAKE_LOG/konsole-pid"   # the Konsole session's process is the target (no tmux pane)
    ( PATH="$FB:$PATH"; RS_TMUX=tmux RS_QDBUS=qdbus RS_CLEAR_PRESSES=3
      rs_gate_arm "$p"; rs_type_text "$p" "hello there"; rs_press_enter "$p"; rs_clear_input "$p" )   # armed (CFG-1083 F1)
    local svc="org.kde.konsole-4711/Sessions/1"
    assert_eq "$svc hello\\ there|$svc $(printf '%q' $'\r')|$svc $(printf '%q' $'\x0b\x0b\x0b\x15\x15\x15')" \
        "$(paste -sd'|' "$FAKE_LOG/konsole.log")" \
        "Konsole: sendText of the text alone, then a CR alone, then 3× Ctrl+K + 3× Ctrl+U"
    assert_file_not_exists "$FAKE_LOG/tmux.log" "nothing went to tmux"
    unset FAKE_LOG; a_teardown
}
run_test "keys (Konsole): rs_type_text sends no CR; Enter and the line clear are separate sendTexts" test_konsole_branch_keys

test_no_target_no_keys() {
    a_setup; k_bin
    local p; p=$(a_spawn claude /dev/pts/40 /home/user/x claude)
    echo 999999 > "$FAKE_LOG/konsole-pid"   # a Konsole tab that is NOT the target's
    local rc1 rc2; rs_gate_arm "$p"   # armed, so the rc 3 below is the missing target, not the gate (CFG-1083 F1)
    ( PATH="$FB:$PATH"; RS_TMUX=tmux RS_QDBUS=qdbus; rs_type_text "$p" "hello" ); rc1=$?
    ( PATH="$FB:$PATH"; RS_TMUX=tmux RS_QDBUS=qdbus; rs_clear_input "$p" ); rc2=$?
    assert_eq "3 3" "$rc1 $rc2" "no pane, a foreign Konsole tab, not WSL → rc 3 for typing and clearing"
    assert_file_not_exists "$FAKE_LOG/konsole.log" "nothing sent to the foreign tab"
    unset FAKE_LOG; a_teardown
}
run_test "keys: a foreign Konsole tab and no pane → rc 3, no key sent anywhere" test_no_target_no_keys

# The target is resolved once per submission (round 3), so a claude that exits mid-submission leaves a
# pre-resolved tmux pane / Konsole tab holding a bare shell: text + Enter would run there as a command.
# Every tmux/Konsole key write re-checks that the pid is alive (no root call: the WSL injector checks
# --expect-pid itself).
test_dead_pid_with_resolved_target_no_keys() {
    a_setup; k_bin
    local p t rc1 rc2 rc3 rc4 rc5 rc6
    p=$(a_spawn claude /dev/pts/40 /home/user/x claude)
    printf 'TMUX_PANE=%%7\0' > "$PROC/$p/environ"; echo /dev/pts/40 > "$FAKE_LOG/pane-tty"
    t=$( PATH="$FB:$PATH"; RS_TMUX=tmux; rs_input_target "$p" ); rs_gate_arm "$p"   # armed: the rc 3 below is the dead pid (CFG-1083 F1)
    kill "$p" 2>/dev/null; wait "$p" 2>/dev/null
    ( PATH="$FB:$PATH"; RS_TMUX=tmux; rs_type_text "$p" "hello" "$t" ); rc1=$?
    ( PATH="$FB:$PATH"; RS_TMUX=tmux; rs_press_enter "$p" "$t" ); rc2=$?
    ( PATH="$FB:$PATH"; RS_TMUX=tmux RS_CLEAR_PRESSES=3; rs_clear_input "$p" "$t" ); rc3=$?
    assert_eq "tmux 3 3 3" "${t%% *} $rc1 $rc2 $rc3" "tmux target resolved while alive; after the pid died: rc 3 for text, Enter and clear"
    assert_file_not_exists "$FAKE_LOG/tmux.log" "no key reached the pane of the dead pid"
    local q; q=$(a_spawn claude /dev/pts/41 /home/user/x claude); echo "$q" > "$FAKE_LOG/konsole-pid"
    t=$( PATH="$FB:$PATH"; RS_TMUX=tmux RS_QDBUS=qdbus; rs_input_target "$q" ); rs_gate_arm "$q"
    kill "$q" 2>/dev/null; wait "$q" 2>/dev/null
    ( PATH="$FB:$PATH"; RS_QDBUS=qdbus; rs_type_text "$q" "hello" "$t" ); rc4=$?
    ( PATH="$FB:$PATH"; RS_QDBUS=qdbus; rs_press_enter "$q" "$t" ); rc5=$?
    ( PATH="$FB:$PATH"; RS_QDBUS=qdbus RS_CLEAR_PRESSES=3; rs_clear_input "$q" "$t" ); rc6=$?
    assert_eq "konsole 3 3 3" "${t%% *} $rc4 $rc5 $rc6" "Konsole target resolved while alive; after the pid died: rc 3 for text, Enter and clear"
    assert_file_not_exists "$FAKE_LOG/konsole.log" "no key reached the Konsole tab of the dead pid"
    unset FAKE_LOG; a_teardown
}
run_test "keys: a pid that died after its target was resolved gets no key (tmux, Konsole)" test_dead_pid_with_resolved_target_no_keys

# ── C. tty-inject.py --clear: parse refusals (no device opened) ───────────────
test_injector_clear_parse() {
    local rc
    python3 "$INJ" --clear /dev/pts/999999 >/dev/null 2>&1; rc=$?
    assert_eq 2 "$rc" "--clear without a count → exit 2"
    python3 "$INJ" --clear 0 --no-cr /dev/pts/999999 >/dev/null 2>&1; rc=$?
    assert_eq 2 "$rc" "--clear 0 → exit 2"
    python3 "$INJ" --clear 65 --no-cr /dev/pts/999999 >/dev/null 2>&1; rc=$?
    assert_eq 2 "$rc" "--clear above 64 → exit 2"
    python3 "$INJ" --no-cr /dev/pts/999999 >/dev/null 2>&1; rc=$?
    assert_eq 2 "$rc" "no text, no CR, no clear → nothing to type, exit 2"
    python3 "$INJ" --clear 2 --no-cr /dev/pts/999999 >/dev/null 2>&1; rc=$?
    assert_eq 4 "$rc" "--clear 2 --no-cr parses; only the missing device refuses it (exit 4)"
}
run_test "injector: --clear needs a count 1-64; a clear alone is a valid injection" test_injector_clear_parse

# i_writes <tty-inject.py args, PTY for the device> — run the injector on a private pty with TIOCSTI and
# time.sleep RECORDED, not performed (no root needed): one line per write — the bytes between two
# pauses — as "<pause-before> <length> <hex>". I_PROC: a fixture /proc for --expect-pid (TTY_INJECT_PROC);
# I_DIE_AFTER=<n>: that fixture's pid dies during the n-th pause. Last line: "rc <exit code>".
i_writes() {
    TTY_INJECT_PROC="${I_PROC:-/proc}" python3 - "$INJ" "$@" <<'PY'
import contextlib, fcntl, importlib.util, io, os, shutil, sys, time
spec = importlib.util.spec_from_file_location("tty_inject", sys.argv[1]); m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
master, slave = os.openpty(); name = os.ttyname(slave)
writes, pauses = [[0.0, b""]], [0]
def ioctl(fd, req, arg): writes[-1][1] += arg
def sleep(s):
    pauses[0] += 1; writes.append([s, b""])
    if str(pauses[0]) == os.environ.get("I_DIE_AFTER"): shutil.rmtree(os.environ["I_PROC"] + "/" + os.environ["I_PID"])
fcntl.ioctl, time.sleep = ioctl, sleep
sys.argv = ["tty-inject.py"] + [a.replace("PTY", name) for a in sys.argv[2:]]
if os.environ.get("I_PROC"):
    d = os.environ["I_PROC"] + "/" + os.environ["I_PID"]; os.makedirs(d + "/fd")
    os.symlink(name, d + "/fd/0"); os.symlink("/opt/x/claude", d + "/exe")
rc = 0
with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
    try: m.main()
    except SystemExit as e: rc = e.code
for gap, data in writes:
    if data: print("%.2f %d %s" % (gap, len(data), data.hex()))
print("rc", rc)
PY
}
# i_check <i_writes output> — "<writes> <largest write holding a control byte> <writes after the first not paused before>"
i_check() { awk '$1 == "rc" { next } { n++; if ($3 ~ /^(..)*(0[0-9a-f]|1[0-9a-f])/ && $2 > c) c = $2; if (n > 1 && $1 + 0 <= 0) u++ }
                 END { print n + 0, c + 0, u + 0 }' <<<"$1"; }
# i_bytes <i_writes output> <hex byte> — how many of that byte were written in all
i_bytes() { awk '$1 != "rc" { printf "%s", $3 }' <<<"$1" | fold -w2 | grep -cx "$2"; }

# Claude Code 2.1.280 acts on a control byte only in a read of fewer than 64 bytes. Every injection the
# injector makes — the clear, a text followed by its Enter (rs_type_line, remote-poweroff) — goes in as
# separate writes with a pause before each, so no control byte ever shares a read of 64+ bytes.
test_injector_writes_keys_small_and_apart() {
    local out long n c u; long=$(printf 'order-%03d ' $(seq 1 33))
    out=$(i_writes --clear 64 --no-cr PTY)
    read -r n c u <<<"$(i_check "$out")"
    assert_eq "64 64" "$(i_bytes "$out" 0b) $(i_bytes "$out" 15)" "--clear 64: 64 Ctrl+K and 64 Ctrl+U in all"
    assert_eq "0b" "$(awk '$1 != "rc" { print substr($3, 1, 2); exit }' <<<"$out")" "--clear: Ctrl+K first, then Ctrl+U"
    assert_eq 1 "$(( c <= 16 ))" "--clear 64: no write of more than 16 bytes (measured: $n writes, largest $c bytes)"
    assert_eq 0 "$u" "--clear 64: a pause before every write after the first (measured unpaused: $u)"
    out=$(i_writes PTY "$long"); read -r n c u <<<"$(i_check "$out")"
    assert_eq "2 1" "$n $c" "a ${#long}-byte TEXT and its Enter: the text, then the CR in a write of its own (measured: $n writes, largest with a control byte $c)"
    assert_eq 0 "$u" "a pause before the Enter (measured unpaused: $u)"
    out=$(i_writes --clear 2 PTY "hello"); read -r n c u <<<"$(i_check "$out")"
    assert_eq "3 0" "$n $u" "--clear 2 + TEXT + Enter: three writes, each paused before (measured: $n writes, $u unpaused)"
    assert_eq "rc 0" "$(tail -1 <<<"$out")" "and the injection succeeds"
}
run_test "injector: the clear in writes of ≤ 16 keys and a text's Enter in a write of its own, paused between" test_injector_writes_keys_small_and_apart

# CFG-1023 slice 2: a dialog is answered with named keys. An arrow key is an escape sequence; a lone ESC is "Esc to
# cancel" (on the folder-trust dialog: exit), so each key is ONE entry of the write list, its whole sequence, never
# mixed with text, a clear or a trailing Enter. TIOCSTI still injects it byte by byte and Claude Code can read it
# split — safe only through CC's 50 ms escape hold (tty-inject.py docstring, upstream-dependencies.md §1).
test_injector_key_parse() {
    local rc
    python3 "$INJ" --key down /dev/pts/999999 >/dev/null 2>&1; rc=$?
    assert_eq 4 "$rc" "--key down parses; only the missing device refuses it (exit 4)" || return 1
    python3 "$INJ" --key /dev/pts/999999 >/dev/null 2>&1; rc=$?
    assert_eq 2 "$rc" "--key without a name → exit 2" || return 1
    python3 "$INJ" --key escape /dev/pts/999999 >/dev/null 2>&1; rc=$?
    assert_eq 2 "$rc" "an unknown key name (escape is not offered) → exit 2" || return 1
    python3 "$INJ" --key down /dev/pts/999999 hello >/dev/null 2>&1; rc=$?
    assert_eq 2 "$rc" "--key with TEXT → exit 2" || return 1
    python3 "$INJ" --key down --clear 2 /dev/pts/999999 >/dev/null 2>&1; rc=$?
    assert_eq 2 "$rc" "--key with --clear → exit 2"
}
run_test "injector: --key takes up|down|space|enter|tab, alone (no text, no clear)" test_injector_key_parse

test_injector_key_writes() {
    local out
    out=$(i_writes --key down PTY)
    assert_eq $'0.00 3 1b5b42\nrc 0' "$out" "Down: ESC [ B as ONE entry of the write list, nothing after it (no Enter)" || return 1
    out=$(i_writes --key up PTY)
    assert_eq "0.00 3 1b5b41" "$(head -1 <<<"$out")" "Up: ESC [ A" || return 1
    out=$(i_writes --key down --key space --key enter PTY)
    assert_eq $'0.00 3 1b5b42\n0.10 1 20\n0.50 1 0d\nrc 0' "$out" \
        "three keys: three writes, KEY_GAP before the Space, TEXT_GAP before the Enter (measured: $(tr '\n' '|' <<<"$out"))"
}
run_test "injector: each --key is one entry of the write list, its whole sequence, paused apart, no Enter added" test_injector_key_writes

# The pid check (--expect-pid) holds for every write, not just the first: the injection now spans pauses.
test_injector_reverifies_each_write() {
    local out; export I_PROC="$TEST_TMPDIR/iproc" I_PID=4242
    out=$(I_DIE_AFTER=2 i_writes --expect-pid 4242 --clear 64 --no-cr PTY)
    assert_eq "rc 5" "$(tail -1 <<<"$out")" "the pid gone during the 2nd pause → exit 5 (stopped part-way): $(tail -1 <<<"$out")"
    assert_eq 2 "$(grep -vc '^rc' <<<"$out")" "nothing written after the pid check failed (measured writes: $(grep -vc '^rc' <<<"$out"))"
    rm -rf "$I_PROC"; out=$(i_writes --expect-pid 4242 --clear 64 --no-cr PTY)
    assert_eq "rc 0" "$(tail -1 <<<"$out")" "control: the same pid alive throughout → exit 0"
    unset I_PROC I_PID
}
run_test "injector: --expect-pid is re-checked before every write; a pid gone part-way stops it (exit 5)" test_injector_reverifies_each_write

# ── E. a long line (CFG-1387) ─────────────────────────────────────────────────
# The owner's 1,923-character AFOS line (2026-12-08 23:30), typed into the session as ONE write, arrived as 845 characters — his
# first 141, then foreign text — and the same again on 'send again'. Claude Code 2.1.280 takes a read of 64+ bytes as one
# text token, not as typed characters (tty-inject.py); a dialog's text already goes in short writes (rs_send_dialog_text,
# CFG-1322). A prompt line of 64+ bytes goes in the same way, the dialog guard read again between its segments.
# l_text — a ~2,000-character multi-line paste (umlauts, €, an emoji, quotes, a backslash, $, digits a selector takes)
l_text() {
    python3 -c 'import sys
rows = ["Line %02d: pytest -k \"long and paste\" -- check that ä/ö/ü/ß, 3 € and 😀 arrive; $HOME stays literal, \\n too; pick 1 or 2? [x] *done*" % i
        for i in range(1, 16)]
sys.stdout.write("\n".join(rows) + "\n\t(end of paste)\n")'
}
# l_flat <text> — the line AFOS and fleet-session.sh send for it: every run of whitespace one space, trimmed (deliver(), take_text)
l_flat() { python3 -c 'import sys; sys.stdout.write(" ".join(sys.argv[1].split()))' "$1"; }
# l_inj_stub <path> — RS_INJECT for RS_WSL=1 that runs the REAL tty-inject.py with its TIOCSTI recorded, not performed (its
# pauses are real): every write to $L_LOG as "<epoch> <length> <hex>", every call to $L_SEQ as "inject <args>" (a root
# probe as "probe <verb>"). The
# session's input box ($L_BOX) takes each write as Claude Code 2.1.280 takes a read: 64+ bytes are text, else Ctrl+U empties
# the box and a CR submits it — a user prompt in $S_TR. The probe answers from the fixture /proc, and --expect-pid is checked
# there (TTY_INJECT_PROC).
l_inj_stub() {
    cat > "$1.py" << 'PY'
import fcntl, importlib.util, json, os, sys, time
spec = importlib.util.spec_from_file_location("tty_inject", sys.argv[1]); m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
real_open, real_sleep, writes, fresh = os.open, time.sleep, [], [True]
os.open = lambda p, f, *a: real_open(os.devnull, os.O_WRONLY) if str(p).startswith("/dev/pts/") else real_open(p, f, *a)
def ioctl(fd, req, arg):
    if fresh[0]: writes.append([time.time(), bytearray()]); fresh[0] = False
    writes[-1][1] += arg
def sleep(s): fresh[0] = True; real_sleep(s)
fcntl.ioctl, time.sleep = ioctl, sleep
sys.argv = ["tty-inject.py"] + sys.argv[2:]
rc = 0
try: m.main()
except SystemExit as e: rc = e.code or 0
box = open(os.environ["L_BOX"], "rb").read() if os.path.exists(os.environ["L_BOX"]) else b""
with open(os.environ["L_LOG"], "a") as log:
    for t, data in writes:
        log.write("%.4f %d %s\n" % (t, len(data), data.hex()))
        if len(data) >= 64: box += bytes(b for b in data if b >= 32); continue
        for b in data:
            if b == 0x15: box = b""
            elif b == 0x0D and box:
                with open(os.environ["S_TR"], "a") as tr:
                    tr.write(json.dumps({"type": "user", "message": {"role": "user", "content": box.decode("utf-8")}}) + "\n")
                box = b""
            elif b >= 32: box += bytes([b])
open(os.environ["L_BOX"], "wb").write(box)
sys.exit(rc)
PY
    cat > "$1" << 'EOF'
#!/usr/bin/env bash
if [[ "${1##*/}" == tty-probe.py ]]; then
  echo "probe $2" >> "$L_SEQ"; d="$RS_PROC/$3"
  case "$2" in
    inspect) [[ -d "$d" ]] && kill -0 "$3" 2>/dev/null && printf 'alive=1\ntty=%s\nexe=%s\ncwd=%s\ncomm=%s\n' \
               "$(readlink "$d/fd/0")" "$(basename "$(readlink "$d/exe")")" "$(readlink "$d/cwd")" "$(cat "$d/comm")" ;;
    sharers) for d in "$RS_PROC"/[0-9]*; do [[ "$(readlink "$d/fd/0")" == "$3" ]] && echo "${d##*/} $(cat "$d/comm")"; done ;;
  esac
  exit 0
fi
echo "inject ${*:2}" >> "$L_SEQ"
TTY_INJECT_PROC="$RS_PROC" exec python3 "$0.py" "$@"
EOF
    chmod +x "$1"
}
# l_setup — a fixture session L_PID on /dev/pts/40 with a transcript, typed into through l_inj_stub; its dialog guard
# (rs_dialog_up) logs "guard" to $L_SEQ and, while $L_DLG exists and the box holds typed text, says a dialog came up once
l_setup() {
    a_setup; L_PID=$(a_spawn claude /dev/pts/40 /home/user/x claude); mkdir -p "$CC/projects/-x"
    export S_TR="$CC/projects/-x/sid-$L_PID.jsonl" L_LOG="$TEST_TMPDIR/writes" L_SEQ="$TEST_TMPDIR/seq" L_BOX="$TEST_TMPDIR/box"
    L_DLG="$TEST_TMPDIR/dialog"; : > "$S_TR"; : > "$L_LOG"; : > "$L_SEQ"; l_inj_stub "$TEST_TMPDIR/root"
    export RS_WSL=1 RS_INJECT="$TEST_TMPDIR/root" RS_TMUX=/bin/false RS_POLL=0.1 RS_KEY_GAP=0 RS_SUBMIT_WAIT=2 RS_CLEAR_PRESSES=8 RS_DIALOG_WAIT=2
    rs_dialog_up() {
        echo guard >> "$L_SEQ"
        if [[ -s "$L_BOX" && -f "$L_DLG" ]]; then rm -f "$L_DLG"; RS_DIALOG_EVIDENCE="record status waiting"; return 0; fi
        RS_DIALOG_EVIDENCE=""; return 1
    }
}
l_teardown() {
    unset S_TR L_LOG L_SEQ L_BOX RS_WSL RS_INJECT RS_TMUX RS_POLL RS_KEY_GAP RS_SUBMIT_WAIT RS_CLEAR_PRESSES RS_DIALOG_WAIT
    unset -f rs_dialog_up; source "$LIB"; a_teardown
}
# l_text_writes — the writes that hold no control byte (the text), one "<epoch> <length> <hex>" line each
l_text_writes() { awk '{ if ($3 !~ /^(..)*(0[0-9a-f]|1[0-9a-f]|7f)/) print }' "$L_LOG"; }
# l_hex <text> — its UTF-8 bytes as hex
l_hex() { printf '%s' "$1" | od -An -v -tx1 | tr -d ' \n'; }
# l_min_gap <lines> — the shortest pause between two consecutive writes of those "<epoch> …" lines, s (9 when < 2)
l_min_gap() { awk 'NR > 1 { d = $1 - p; if (m == "" || d < m) m = d } { p = $1 } END { printf "%.3f\n", (m == "" ? 9 : m) }' <<<"$1"; }
# l_prompt_is <text> — "equal" when the transcript's last user prompt is exactly <text>, else where it first differs
l_prompt_is() {
    python3 -c 'import json, sys
ps = [d["message"]["content"] for d in map(json.loads, open(sys.argv[1])) if d.get("type") == "user"]
if not ps: print("no prompt"); sys.exit()
p, w = ps[-1], sys.argv[2]
if p == w: print("equal"); sys.exit()
i = next((k for k in range(min(len(p), len(w))) if p[k] != w[k]), min(len(p), len(w)))
print("differs at char %d of %d/%d: %r vs %r" % (i, len(p), len(w), p[i:i+20], w[i:i+20]))' "$S_TR" "$1"
}

# The incident shape, WSL: a ~2,000-character multi-line paste, folded to the one line AFOS sends.
test_long_line_wsl_short_writes() {
    l_setup; local text tw n max joined gap rc calls guarded
    text=$(l_flat "$(l_text)")
    rs_gate_arm "$L_PID"; rs_submit_line "$L_PID" "$text" 2>"$TEST_TMPDIR/err"; rc=$?
    assert_eq "0 submitted" "$rc $RS_SUBMIT_STATE" "a ${#text}-character line is submitted (reason: $(cat "$TEST_TMPDIR/err"))"
    assert_eq equal "$(l_prompt_is "$text")" "the session's prompt is the text, byte for byte"
    tw=$(l_text_writes); n=$(grep -c . <<<"$tw"); max=$(awk '{ if ($2 > m) m = $2 } END { print m + 0 }' <<<"$tw")
    assert_eq 1 "$(( n >= 2 && max <= 32 ))" "the text went in as writes of at most 32 bytes (measured: $n writes, largest $max bytes)"
    joined=$(awk '{ printf "%s", $3 }' <<<"$tw")
    assert_eq "$(l_hex "$text")" "$joined" "the text writes join back to the text, nothing lost or added (measured ${#joined} hex digits)"
    gap=$(l_min_gap "$tw")
    assert_eq 1 "$(awk -v g="$gap" 'BEGIN { print (g >= 0.09) }')" "the text writes are paused apart (measured shortest pause: $gap s)"
    assert_eq "0d" "$(tail -1 "$L_LOG" | awk '{ print $3 }')" "the Enter is the last write, a write of its own (measured: $(tail -1 "$L_LOG" | awk '{ print $2, $3 }'))"
    assert_eq 1 "$(awk '$3 == "0d"' "$L_LOG" | grep -c .)" "one Enter in all"
    calls=$(grep -c -- '--chunk' "$L_SEQ"); guarded=$(awk '/^inject .*--chunk/ { if (prev == "guard") g++ } { prev = $1 } END { print g + 0 }' "$L_SEQ")
    assert_eq 1 "$(( calls >= 2 && guarded == calls ))" "the dialog guard is read right before every segment of the text, no root lookup between (measured: $calls segment calls, $guarded right after a guard read)"
    l_teardown
}
run_test "long line (WSL): ~2,000 characters typed in writes of ≤ 32 bytes, paused apart, guard per segment — byte for byte" test_long_line_wsl_short_writes

# Short lines behave as before: under 64 bytes, ONE write, the same injector call as ever. The bound is bytes, not characters.
test_long_line_threshold() {
    l_setup; local s63 s64 uml w
    s63=$(printf 'x%.0s' $(seq 1 63)); s64="${s63}y"; uml=$(printf 'ä%.0s' $(seq 1 32))
    rs_gate_arm "$L_PID"
    rs_type_text "$L_PID" "$s63" >/dev/null
    assert_eq "inject --expect-pid $L_PID /dev/pts/40 $s63 --no-cr" "$(grep '^inject' "$L_SEQ")" "63 bytes: the injector call as before (no --chunk)"
    assert_eq "1 63" "$(grep -c . "$L_LOG") $(awk '{ print $2 }' "$L_LOG")" "63 bytes: one write of 63 bytes"
    : > "$L_SEQ"; : > "$L_LOG"; rs_type_text "$L_PID" "$s64" >/dev/null
    w=$(awk '{ print $2 }' "$L_LOG" | paste -sd,)
    assert_eq "32,32" "$w" "64 bytes: two writes of 32 (measured: $w)"
    assert_contains "$(cat "$L_SEQ")" "--chunk 32" "64 bytes: the injector types it with --chunk 32"
    : > "$L_SEQ"; : > "$L_LOG"; rs_type_text "$L_PID" "$uml" >/dev/null
    w=$(awk '{ print $2 }' "$L_LOG" | paste -sd,)
    assert_eq "32,32" "$w" "32 'ä' = 32 characters, 64 bytes: chunked by bytes, whole characters (measured: $w)"
    assert_eq "$(l_hex "$uml")" "$(awk '{ printf "%s", $3 }' "$L_LOG")" "and they join back to the text"
    local eur bad; eur=$(printf '€%.0s' $(seq 1 300)); : > "$L_LOG"
    ( LC_ALL=C; rs_type_text "$L_PID" "$eur" >/dev/null )   # a C locale slices bytes: a segment must never cut a € in two
    bad=$(awk '{ print $3 }' "$L_LOG" | python3 -c 'import sys
n = 0
for h in sys.stdin.read().split():
    try: bytes.fromhex(h).decode("utf-8")
    except UnicodeDecodeError: n += 1
print(n)')
    assert_eq "0 $(l_hex "$eur")" "$bad $(awk '{ printf "%s", $3 }' "$L_LOG")" "C locale: 300 € (900 bytes) in whole-character writes that join back (measured: $(grep -c . "$L_LOG") writes, $bad cut)"
    l_teardown
}
run_test "long line: under 64 bytes one write as before; from 64 bytes (not characters) short writes" test_long_line_threshold

# Typing a long line takes seconds now; a dialog that comes up meanwhile gets no further character (a digit picks an option).
test_long_line_dialog_midway() {
    l_setup; local text rc typed full d
    text=$(l_flat "$(l_text)"); full=$(l_hex "$text"); touch "$L_DLG"
    rs_gate_arm "$L_PID"; rs_submit_line "$L_PID" "$text" 2>"$TEST_TMPDIR/err"; rc=$?
    assert_eq 3 "$rc" "a dialog during the typing → rc 3, not submitted"
    typed=$(l_text_writes | awk '{ printf "%s", $3 }')
    assert_eq 1 "$(( ${#typed} > 0 && ${#typed} < ${#full} ))" "typing stopped part-way (measured: $(( ${#typed} / 2 )) of $(( ${#full} / 2 )) bytes typed)"
    assert_eq "${full:0:${#typed}}" "$typed" "what was typed is the start of the text"
    assert_eq 0 "$(awk '$3 == "0d"' "$L_LOG" | grep -c .)" "no Enter was pressed"
    d=$(awk '{ if ($3 !~ /^(..)*(0[0-9a-f]|1[0-9a-f])/) t = NR; if ($3 ~ /^(..)*15/) c = NR } END { print (c > t) }' "$L_LOG")
    assert_eq 1 "$d" "the input line was cleared after the typing stopped (Ctrl+U after the last text write)"
    assert_eq "" "$(cat "$L_BOX")" "the input box is empty: nothing of the text is left for the next Enter"
    assert_eq 0 "$(grep -c '"type": "user"' "$S_TR")" "the transcript holds no prompt"
    assert_file_contains "$TEST_TMPDIR/err" "showed a dialog" "the reason says a dialog came up (AFOS's 'dialog' class)"
    assert_file_contains "$TEST_TMPDIR/err" "while the text was typed" "and that it came up while the text was typed"
    assert_file_contains "$TEST_TMPDIR/err" "Enter NOT pressed" "and that Enter was not pressed"
    assert_file_not_exists "$(rs_follow_dir)/stamp.$L_PID" "the typing stamp went with the cleared text"
    l_teardown
}
run_test "long line: a dialog during the typing stops it, no Enter, the line cleared once it closed, rc 3" test_long_line_dialog_midway

# tmux: ONE bracketed paste from a private buffer, deleted as it is pasted (CFG-1670 / CFG-1692); Konsole: the dialog path's
# chunks (RS_TEXT_CHUNK_CHARS characters per write, RS_TEXT_CHUNK_GAP apart)
test_long_line_tmux_konsole() {
    a_setup; k_bin
    local p text tw n max log; p=$(a_spawn claude /dev/pts/40 /home/user/x claude)
    text=$(l_flat "$(l_text)"); text="${text:0:300}"
    printf 'TMUX_PANE=%%7\0' > "$PROC/$p/environ"; echo /dev/pts/40 > "$FAKE_LOG/pane-tty"
    ( PATH="$FB:$PATH"; RS_TMUX=tmux; rs_gate_arm "$p"; rs_type_text "$p" "$text" )
    log=$(cat "$FAKE_LOG/tmux.log"); n=$(grep -c . "$FAKE_LOG/tmux.text")
    assert_eq 1 "$n" "tmux: a ${#text}-character text in ONE write (measured: $n write(s))"
    assert_eq "$text" "$(cat "$FAKE_LOG/tmux.text")" "tmux: that write is the whole text"
    assert_eq 1 "$(grep -c '^paste-buffer .* -p ' <<<"$log")" "tmux: the write is paste-buffer -p, a bracketed paste (log: $log)"
    assert_contains "$log" " -d " "tmux: the buffer is deleted as it is pasted (-d)"
    assert_eq "" "$(ls "$FAKE_LOG"/buf.* 2>/dev/null)" "tmux: no buffer keeps the text"
    assert_not_contains "$log" "send-keys" "tmux: no send-keys write — no chunk of the text, no Enter"
    rm -f "$PROC/$p/environ"; echo "$p" > "$FAKE_LOG/konsole-pid"   # now a Konsole tab
    ( PATH="$FB:$PATH"; RS_TMUX=tmux RS_QDBUS=qdbus; rs_gate_arm "$p"; rs_type_text "$p" "$text" )
    tw=$(cat "$FAKE_LOG/konsole.text"); n=$(grep -c . <<<"$tw"); max=$(sort -n "$FAKE_LOG/konsole.len" | tail -1)
    assert_eq 1 "$(( n >= 2 && max <= 15 ))" "Konsole: sendText writes of ≤ 15 characters (measured: $n writes, largest $max)"
    assert_eq "$text" "$(tr -d '\n' <<<"$tw")" "Konsole: the writes join back to the text, no CR"
    unset FAKE_LOG; a_teardown
}
run_test "long line: tmux ONE bracketed paste from a buffer deleted with it; Konsole writes of ≤ 15 characters, paused apart; no Enter" test_long_line_tmux_konsole

# ── D. real ptys + root injector ──────────────────────────────────────────────
if (( HAVE_ROOT )); then

test_real_draft_does_not_merge() {
    local cc="$TEST_TMPDIR/cc"; mkdir -p "$cc/sessions"
    b_spawn one "$cc"; local one=$B_CLA tty1=$B_TTY
    $ROOT_INJECT "$INJ" --expect-pid "$one" --no-cr "$tty1" "a stale draft " >/dev/null 2>&1   # text left in its box
    local out rc; out=$(env "${B_RS_ENV[@]}" RS_CC_DIR="$cc" bash "$RS" "$one" send "hello there" --ordered "test: the user's order" 2>&1); rc=$?
    local tr="$cc/projects/-fake/sid-init.jsonl"
    assert_eq 0 "$rc" "send confirmed: $out"
    assert_eq 1 "$(b_prompts "$tr" "hello there")" "the prompt is exactly the order"
    assert_eq 0 "$(b_prompts_holding "$tr" "a stale draft")" "the draft in the box did not go out with it"
    b_teardown
}
n_run_if "real pty: a draft left in the input box is cleared, not merged into the order" test_real_draft_does_not_merge "$RS"

test_real_giveup_leaves_box_empty() {
    local cc="$TEST_TMPDIR/cc"; mkdir -p "$cc/sessions"
    b_spawn one "$cc"; local one=$B_CLA tty1=$B_TTY recv1=$B_RECV
    local tr="$cc/projects/-fake/sid-init.jsonl"
    # control: the probe can see a leftover — text left by eaten Enters goes out on the next bare Enter
    touch "$recv1.stuck"; $ROOT_INJECT "$INJ" --expect-pid "$one" "$tty1" "leftover" >/dev/null 2>&1; sleep 0.3
    rm -f "$recv1.stuck"; $ROOT_INJECT "$INJ" --expect-pid "$one" "$tty1" >/dev/null 2>&1
    local i; for i in $(seq 1 20); do [[ "$(b_prompts "$tr" leftover)" == 1 ]] && break; sleep 0.2; done
    assert_eq 1 "$(b_prompts "$tr" leftover)" "control: a leftover in the box is sent by the next bare Enter"
    # every Enter is eaten → we give up; then someone presses Enter: nothing of ours may go out
    touch "$recv1.stuck"
    local out rc; out=$(env "${B_RS_ENV[@]}" RS_CC_DIR="$cc" bash "$RS" "$one" send "hello there" --ordered "test: the user's order" 2>&1); rc=$?
    assert_eq 4 "$rc" "never submitted → exit 4: $out"
    assert_contains "$out" "cleared from its input line" "the report says our text was cleared"
    rm -f "$recv1.stuck"; $ROOT_INJECT "$INJ" --expect-pid "$one" "$tty1" >/dev/null 2>&1; sleep 1
    assert_eq 0 "$(b_prompts_holding "$tr" "hello there")" "a later Enter sends nothing of the given-up order"
    b_teardown
}
n_run_if "real pty: a given-up order is cleared — a later Enter sends nothing of it" test_real_giveup_leaves_box_empty "$RS"

# The injector's full clear, read by a session that tokenizes as Claude Code does (a read of 64+ bytes is
# text): the keys must arrive in reads small enough to act, or the draft survives and goes out next Enter.
test_real_full_clear_empties_box() {
    local cc="$TEST_TMPDIR/cc"; mkdir -p "$cc/sessions"
    b_spawn one "$cc"; local one=$B_CLA tty1=$B_TTY tr="$cc/projects/-fake/sid-init.jsonl" i
    $ROOT_INJECT "$INJ" --expect-pid "$one" --no-cr "$tty1" "a control draft" >/dev/null 2>&1
    $ROOT_INJECT "$INJ" --expect-pid "$one" "$tty1" >/dev/null 2>&1
    for i in $(seq 1 10); do [[ "$(b_prompts "$tr" "a control draft")" == 1 ]] && break; sleep 0.2; done
    assert_eq 1 "$(b_prompts "$tr" "a control draft")" "control: a draft in the box goes out on a bare Enter"
    $ROOT_INJECT "$INJ" --expect-pid "$one" --no-cr "$tty1" "a stale draft" >/dev/null 2>&1
    $ROOT_INJECT "$INJ" --expect-pid "$one" --clear 64 --no-cr "$tty1" >/dev/null 2>&1
    $ROOT_INJECT "$INJ" --expect-pid "$one" "$tty1" >/dev/null 2>&1   # a bare Enter sends whatever the box holds
    for i in $(seq 1 10); do [[ "$(b_prompts_holding "$tr" "a stale draft")" == 0 ]] || break; sleep 0.2; done
    assert_eq 0 "$(b_prompts_holding "$tr" "a stale draft")" "after --clear 64 a bare Enter sends nothing of the draft (prompts holding it: $(b_prompts_holding "$tr" "a stale draft"))"
    b_teardown
}
run_test "real pty: --clear 64 empties the box of a session that reads 64+ bytes as text" test_real_full_clear_empties_box

# The 2026-11-13 incident, as a regression guard: a 330-byte text and its CR in ONE burst is one read of
# 64+ bytes — the CR is text and nothing is submitted (the order sits in the box until the next Enter).
# The text and a SEPARATE lone CR submit; so does the injector given text + Enter in one call.
test_real_long_text_enter_separate() {
    local cc="$TEST_TMPDIR/cc"; mkdir -p "$cc/sessions"
    b_spawn one "$cc"; local one=$B_CLA tty1=$B_TTY recv1=$B_RECV tr="$cc/projects/-fake/sid-init.jsonl"
    local a b c i; a=$(printf 'burst-%03d ' $(seq 1 33)); b=$(printf 'split-%03d ' $(seq 1 33)); c=$(printf 'onecall-%02d ' $(seq 1 30))
    printf 'import fcntl,os,sys,termios\nfd = os.open(sys.argv[1], os.O_WRONLY | os.O_NOCTTY)\nfor x in sys.argv[2].encode() + b"\\r": fcntl.ioctl(fd, termios.TIOCSTI, bytes([x]))\n' > "$TEST_TMPDIR/burst.py"
    $ROOT_INJECT "$TEST_TMPDIR/burst.py" "$tty1" "$a" >/dev/null 2>&1; sleep 1
    assert_eq 0 "$(b_prompts "$tr" "$a")" "control: text + CR in one ${#a}-byte burst submits nothing (prompts: $(b_prompts "$tr" "$a"))"
    assert_file_not_exists "$recv1" "the CR in that burst never acted as Enter"
    $ROOT_INJECT "$INJ" --expect-pid "$one" "$tty1" >/dev/null 2>&1   # the next Enter sends what sat in the box
    for i in $(seq 1 10); do [[ "$(b_prompts "$tr" "$a")" == 1 ]] && break; sleep 0.2; done
    assert_eq 1 "$(b_prompts "$tr" "$a")" "control: the order sat unsent in the box until the next Enter"
    $ROOT_INJECT "$INJ" --expect-pid "$one" --no-cr "$tty1" "$b" >/dev/null 2>&1
    $ROOT_INJECT "$INJ" --expect-pid "$one" "$tty1" >/dev/null 2>&1
    for i in $(seq 1 10); do [[ "$(b_prompts "$tr" "$b")" == 1 ]] && break; sleep 0.2; done
    assert_eq 1 "$(b_prompts "$tr" "$b")" "a ${#b}-byte text, then a separate lone CR → submitted"
    $ROOT_INJECT "$INJ" --expect-pid "$one" "$tty1" "$c" >/dev/null 2>&1
    for i in $(seq 1 10); do [[ "$(b_prompts "$tr" "$c")" == 1 ]] && break; sleep 0.2; done
    assert_eq 1 "$(b_prompts "$tr" "$c")" "the injector given a ${#c}-byte text AND its Enter in one call → submitted (prompts: $(b_prompts "$tr" "$c"))"
    b_teardown
}
run_test "real pty: text + CR in one 64+-byte burst is not submitted; text then a lone CR is (incident guard)" test_real_long_text_enter_separate

# CFG-1387 end to end: a ~2,000-character multi-line paste through fleet-session.sh send (the AFOS chat's path: newlines
# folded to spaces) → remote-session.sh → the root injector → a fake claude that reads as Claude Code 2.1.280 does. The
# session must never get a read of 64+ bytes (one paste token) and must record exactly the line sent.
test_real_long_multiline_send() {
    local cc="$TEST_TMPDIR/cc" raw text out rc max n; mkdir -p "$cc/sessions"
    b_spawn one "$cc"; local one=$B_CLA recv1=$B_RECV tr="$cc/projects/-fake/sid-init.jsonl"
    raw=$(l_text); text=$(l_flat "$raw")
    printf '#!/usr/bin/env bash\nshift; exec bash %q %q "$@"\n' "$RS" "$one" > "$TEST_TMPDIR/rs-pid"   # the project name → the fake's pid
    out=$(env "${B_RS_ENV[@]}" RS_CC_DIR="$cc" FLEET_SESSION_RS="$TEST_TMPDIR/rs-pid" \
          bash "$REPO_ROOT/setup/scripts/fleet-session.sh" send fake "$raw" --ordered "test: the user's paste" 2>&1); rc=$?
    assert_eq 0 "$rc" "fleet-session send of a $(wc -l <<<"$raw")-line, ${#raw}-character paste is confirmed: $out"
    assert_eq equal "$(S_TR="$tr" l_prompt_is "$text")" "its transcript records the ${#text}-character line, byte for byte"
    assert_eq "$text" "$(cat "$recv1")" "the session read that line once — one Enter, no retry"
    n=$(grep -c . "$recv1.reads"); max=$(sort -n "$recv1.reads" | tail -1)
    assert_eq 1 "$(( max < 64 ))" "no read of 64+ bytes reached the session (measured: $n reads, largest $max bytes)"
    b_teardown
}
run_test "real pty: a ~2,000-character multi-line paste via fleet-session send arrives byte for byte, no read of 64+ bytes" test_real_long_multiline_send

else
    skip_test "real pty: a draft is cleared, not merged"    "$ROOT_WHY"
    skip_test "real pty: a given-up order is cleared"       "$ROOT_WHY"
    skip_test "real pty: --clear 64 empties the box"        "$ROOT_WHY"
    skip_test "real pty: text + CR burst vs separate CR"    "$ROOT_WHY"
    skip_test "real pty: a ~2,000-character paste via fleet-session send" "$ROOT_WHY"
fi

# ── CFG-1547: a /logout line is refused at the SENDER, before any key — and by the injector itself ────────────────
test_submit_refuses_a_logout_line() {
    a_setup; local p rc
    p=$(a_spawn claude /dev/pts/40 /home/user/x claude)
    RS_REASON=""; rs_submit_refusal "$p" "/logout"; rc=$?
    assert_eq 2 "$rc" "/logout → 2 (nothing typed), the code of a text that may never be typed"
    assert_contains "$RS_REASON" "console" "the reason names the console as the one place for /logout"
    assert_contains "$RS_REASON" "nothing typed" "and says nothing was typed"
    RS_REASON=""; rs_submit_refusal "$p" "  /logo"; rc=$?
    assert_eq 2 "$rc" "a slash prefix the command menu would complete to /logout → 2"
    RS_REASON=""; rs_submit_refusal "$p" "/login"; rc=$?
    assert_eq 0 "$rc" "/login is not this rule's business (${RS_REASON:-ok})"
    RS_REASON=""; rs_submit_refusal "$p" "do not run /logout anywhere"; rc=$?
    assert_eq 0 "$rc" "prose that names /logout later in the line passes (${RS_REASON:-ok})"
    a_teardown
}
run_test "CFG-1547: rs_submit_refusal refuses a /logout line (rc 2, nothing typed) before any key; /login and prose pass" test_submit_refuses_a_logout_line

test_injector_refuses_logout_text() {
    local rc out
    out=$(python3 "$INJ" /dev/pts/999999 "/logout" 2>&1); rc=$?
    assert_eq 2 "$rc" "TEXT /logout → exit 2 at parse time, no device opened (measured $rc)"
    assert_contains "$out" "console" "the refusal names the console as the one place for /logout"
    python3 "$INJ" --no-cr --chunk 8 /dev/pts/999999 "  /logo" >/dev/null 2>&1; rc=$?
    assert_eq 2 "$rc" "a slash prefix of /logout, chunked → exit 2"
    python3 "$INJ" /dev/pts/999999 "/login" >/dev/null 2>&1; rc=$?
    assert_eq 4 "$rc" "/login parses; only the missing device refuses it (exit 4)"
}
run_test "CFG-1547: tty-inject.py refuses a /logout TEXT (exit 2, nothing injected); /login parses" test_injector_refuses_logout_text

# ── F. CFG-1564: literal text into a REAL tmux pane ───────────────────────────
# Measured 2026-12-17 on tmux 3.4: `send-keys -l "-llm …"` fails with "unknown flag -m" (a write that starts
# with '-' is read as flags — the z8vision watcher's start died on the 15-character chunk "-llm" of "z8-llm"),
# and a write that ENDS in ';' loses that ';' (tmux's command separator; a trailing '\;' turns into ';').
# rs_tmux_literal types any text byte for byte; every send-keys -l of the remote-session libs goes through it.
test_tmux_literal_real_pane() {
    command -v tmux >/dev/null || { skip_test "tmux not installed"; return; }
    local d="$TEST_TMPDIR/tl" sock out t i rc; mkdir -p "$d"; sock="cfg1564-$$-$RANDOM"
    printf '#!/usr/bin/env bash\nexec tmux -L %s "$@"\n' "$sock" > "$d/tmux"; chmod +x "$d/tmux"
    "$d/tmux" -f /dev/null new-session -d -s p -x 400 -y 50 "cat > '$d/out'" || { skip_test "no tmux server could start"; return; }
    local texts=('-llm context' 'abc;' 'a;;' ';' 'x\;' 'y\\;' 'tail\' '-' 'a; b -c' 'umlaut ä ; ok')
    for t in "${texts[@]}"; do
        ( source "$LIB"; RS_TMUX="$d/tmux"; rs_tmux_literal p "$t" ); rc=$?
        assert_eq 0 "$rc" "rs_tmux_literal [$t] → rc 0 (measured $rc)"
        "$d/tmux" send-keys -t p Enter
    done
    for i in 1 2 3 4 5 6 7 8 9 10; do [[ $(grep -c '' "$d/out" 2>/dev/null) -ge ${#texts[@]} ]] && break; sleep 0.2; done
    "$d/tmux" kill-server 2>/dev/null
    i=1; for t in "${texts[@]}"; do
        out=$(sed -n "${i}p" "$d/out")
        assert_eq "$t" "$out" "real pane received [$t] byte for byte (measured [$out])"; i=$((i + 1))
    done
}
run_test "CFG-1564: rs_tmux_literal types text starting with '-' or ending in ';' / '\\' into a real tmux pane byte for byte" test_tmux_literal_real_pane

test_no_raw_send_keys_literal() {
    local hits
    hits=$(grep -nE 'send-keys[^|;&]*[[:space:]]-l[[:space:]]' "$REPO_ROOT"/setup/scripts/*.sh | grep -v 'rs_tmux_literal()' | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#')
    hits=$(grep -v 'RS_TMUX_LITERAL_IMPL' <<<"$hits")
    assert_eq "" "$hits" "every send-keys -l in the remote-session libs goes through rs_tmux_literal (raw calls: ${hits:-none})"
}
run_test "CFG-1564: no setup script calls send-keys -l directly" test_no_raw_send_keys_literal

suite_summary
