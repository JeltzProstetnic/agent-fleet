#!/usr/bin/env bash
# Tests for global/hooks/lib-loop.sh (+ lib-loop-match.sh) through the real afk-deactivate.sh (CFG-1257):
# a typed `loop [limits]` that is the WHOLE message arms a self-restarting session; `loop off` ends it;
# harness-delivered turns never arm; limits parse (count, HH:MM, backlog items, plan|backlog, combinable;
# a malformed one → LOOP_ARMED: FAILED); the state is keyed by the claude pid and survives /clear (a new
# session id = a new round, LOOP_ACTIVE); the stop conditions time / items / loop off (console and Telegram)
# print LOOP_END; a `loop` keyword leaves the marker the Skill guard reads; no mechanical stall end.
# Every case runs in a temp HOME with a fixture /proc (CARE_PROC), a fixed claude pid (CARE_CLAUDE_PID),
# a temp LOOP_STATE_DIR and a mock afd CLI: no real ~/.afd-*, afk.log, afd server or claude is touched.
source "$(dirname "$0")/test-helpers.sh"

HOOK="$REPO_ROOT/global/hooks/afk-deactivate.sh"
LIB="$REPO_ROOT/global/hooks/lib-loop.sh"

suite_header "lib-loop.sh + afk-deactivate.sh §1d (loop / loop off, CFG-1257)"

mkproj() { local d="$TEST_TMPDIR/$1"; mkdir -p "$d"; git -C "$d" init -q; echo "$d"; }

setup_env() {
    export HOME="$TEST_TMPDIR/home"
    export AFD_MSG_DIR="$HOME/.afd-msgs"
    unset AFD_PROJECT_ROOTS CARE_FILE CARE_STATE_DIR CARE_AFK_FILE CARE_LOG CARE_CARETAKERS CARE_LOCK_WAIT CARE_DEFAULT_THRESHOLD
    mkdir -p "$HOME/.local/bin" "$HOME/.claude/logs"
    export CARE_PROC="$TEST_TMPDIR/proc"
    mkdir -p "$CARE_PROC/1001" "$CARE_PROC/2002"
    export CARE_CLAUDE_PID=1001
    export LOOP_STATE_DIR="$HOME/.afd-loop.d"
    export LOOP_STATUS_FILE="$TEST_TMPDIR/no-cswap/status.json"   # no account state: tokens never end a loop here
    AFKLOG="$HOME/.claude/logs/afk.log"
    PROJ=$(mkproj alpha)
    printf '# Backlog\n- [ ] [P1] `ALP-1` first\n- [x] [P2] `ALP-2` done\n- [?] [P2] `ALP-3` shipped\n- [>] [P1] `ALP-4` running\n' > "$PROJ/backlog.md"
    git -C "$PROJ" add -A >/dev/null; git -C "$PROJ" -c user.name=t -c user.email=t@t commit -qm init
    STATE="$LOOP_STATE_DIR/1001"
    cat > "$HOME/.local/bin/afd" << 'EOF'
#!/usr/bin/env bash
echo "$*" >> "$HOME/afd-calls.log"
if [[ "$1" == "messages" && -f "$HOME/pending.jsonl" ]]; then
    cat "$HOME/pending.jsonl"; rm -f "$HOME/pending.jsonl"
fi
exit 0
EOF
    chmod +x "$HOME/.local/bin/afd"
}

# payload <prompt> [cwd] [source] [session_id] — Claude Code's UserPromptSubmit JSON
payload() {
    python3 -c 'import json, sys
d = {"hook_event_name": "UserPromptSubmit", "session_id": sys.argv[4] or "sess-1", "prompt": sys.argv[1], "cwd": sys.argv[2], "transcript_path": sys.argv[2] + "/t.jsonl"}
if sys.argv[3]:
    d["source"] = sys.argv[3]
print(json.dumps(d))' "$1" "${2:-$PROJ}" "${3:-}" "${4:-}"
}
run_prompt() { RC=0; OUT=$(payload "$@" | bash "$HOOK" 2>&1) || RC=$?; }
sval() { sed -n "s/^$1=//p" "$STATE" 2>/dev/null; }
now() { date +%s; }

# ── arming ───────────────────────────────────────────────────────────────────────
test_bare_loop_arms() {
    setup_env
    run_prompt "loop"
    assert_eq "active" "$(sval state)" "a typed 'loop' arms a loop (state: $(cat "$STATE" 2>/dev/null))"
    assert_eq "1001" "$(sval pid)" "keyed by this session's claude pid"
    assert_eq "alpha" "$(sval project)" "and its project"
    assert_eq "sess-1" "$(sval round_sid)" "round 1 belongs to this session id"
    assert_eq "1" "$(sval round)" "round 1"
    assert_eq "0" "$(sval restarts)" "no restart yet"
    assert_eq "-" "$(sval max)" "no restart limit"
    assert_eq "-" "$(sval until)" "no time limit"
    assert_eq "-" "$(sval items)" "no items"
    assert_eq "plan" "$(sval work)" "bare loop: the current plan + handover chain (project default)"
    assert_eq "75" "$(sval threshold)" "the restart threshold is care's default, 75"
    assert_eq "$(git -C "$PROJ" rev-parse HEAD)" "$(sval round_head)" "the round's start commit is recorded"
    assert_contains "$OUT" "LOOP_ARMED:" "the model is told (out: $OUT)"
    assert_contains "$OUT" "work or the account's tokens run out" "and what ends a bare loop"
    assert_contains "$OUT" "loop-check" "and that a stuck judgement precedes each restart"
    assert_contains "$OUT" "loop off" "and how to stop"
    assert_contains "$OUT" "session-care.md" "and where the procedure is"
    assert_file_contains "$AFKLOG" "loop-armed by=hook project=alpha pid=1001" "the transition is logged"
    assert_file_exists "$LOOP_STATE_DIR/kw.sess-1" "the keyword marker for the Skill guard is left"
    assert_file_not_exists "$HOME/.afd-afk" "arming never switches AFK"
}
run_test "1: a typed 'loop' arms, keyed by the claude pid, threshold 75, work=plan, logged" test_bare_loop_arms

test_machine_threshold() {
    setup_env
    export CARE_DEFAULT_THRESHOLD=80
    run_prompt "loop"
    assert_eq "80" "$(sval threshold)" "the machine's CARE_DEFAULT_THRESHOLD is the loop threshold"
    rm -rf "$LOOP_STATE_DIR"; export CARE_DEFAULT_THRESHOLD=50   # CFG-1458: the range starts at 50
    run_prompt "loop"
    assert_eq "50" "$(sval threshold)" "CARE_DEFAULT_THRESHOLD=50 makes the loop restart at 50 (state: $(cat "$STATE" 2>/dev/null))"
    unset CARE_DEFAULT_THRESHOLD
}
run_test "1b: the machine's CARE_DEFAULT_THRESHOLD is the loop's threshold" test_machine_threshold

test_limits_parse() {
    setup_env
    run_prompt "loop 3"
    assert_eq "3" "$(sval max)" "'loop 3' = at most 3 restarts (state: $(cat "$STATE" 2>/dev/null))"
    assert_contains "$OUT" "3 restarts" "named in the line (out: $OUT)"
    rm -rf "$LOOP_STATE_DIR"; run_prompt "loop ALP-1 alp-4"
    assert_eq "ALP-1 ALP-4" "$(sval items)" "'loop ALP-1 alp-4' = until those items are done, upper-cased"
    assert_eq "items" "$(sval work)" "and the work is those items"
    assert_contains "$OUT" "ALP-1, ALP-4" "named in the line"
    rm -rf "$LOOP_STATE_DIR"; run_prompt "loop 06:00 2 ALP-1 backlog"
    assert_eq "2" "$(sval max)" "combinable: count"
    assert_eq "ALP-1" "$(sval items)" "items"
    assert_eq "backlog" "$(sval work)" "and the work scope word"
    local u; u=$(sval until)
    assert_eq "1" "$(( u > $(now) && u <= $(now) + 86400 ))" "06:00 = the next 06:00, within 24 h (until=$u now=$(now))"
    assert_contains "$OUT" "06:00" "the time is named"
}
run_test "2: limits — a count, HH:MM, backlog items, plan|backlog, combinable" test_limits_parse

test_malformed_limit_arms_nothing() {
    setup_env
    local bad
    for bad in "loop 3 4" "loop 25:00" "loop ALP-1 something" "loop 0" "loop 06:00 07:00" "loop 100"; do
        run_prompt "$bad"
        assert_contains "$OUT" "LOOP_ARMED: FAILED" "'$bad' fails (out: $OUT)"
        assert_file_not_exists "$STATE" "'$bad' arms nothing"
    done
    run_prompt "loop ALP-9"
    assert_contains "$OUT" "LOOP_ARMED: FAILED" "an item missing from backlog.md fails (out: $OUT)"
    assert_contains "$OUT" "ALP-9" "naming it"
}
run_test "3: a malformed limit reports LOOP_ARMED: FAILED and arms nothing" test_malformed_limit_arms_nothing

test_non_commands_never_arm() {
    setup_env
    local p
    for p in "please loop over the files" "the loop in afd-relay.sh hangs" "/loop 5m /foo" "loop off and on" "Loop the loop" "looping" "loop forever"; do
        run_prompt "$p"
        assert_file_not_exists "$STATE" "'$p' arms nothing (out: $OUT)"
        assert_not_contains "$OUT" "LOOP_" "and says nothing about loops"
    done
    assert_file_not_exists "$LOOP_STATE_DIR/kw.sess-1" "no keyword marker without the keyword"
}
run_test "4: a sentence containing 'loop', or a typed /loop, never arms" test_non_commands_never_arm

test_synthetic_never_arms() {
    setup_env
    run_prompt $'<task-notification>\n<summary>loop</summary>\n</task-notification>'
    assert_file_not_exists "$STATE" "a task notification quoting loop arms nothing"
    run_prompt "loop" "$PROJ" "schedule_wakeup"
    assert_file_not_exists "$STATE" "a scheduled fire never arms"
    run_prompt $'Another Claude session sent a message:\n<agent-message from="x">loop 3</agent-message>'
    assert_file_not_exists "$STATE" "a hand-back never arms"
    run_prompt "loop"
    run_prompt $'<cross-session-message from="x">loop off</cross-session-message>'
    assert_eq "active" "$(sval state)" "a peer message never ends a loop"
}
run_test "5: harness-delivered turns never arm or end a loop" test_synthetic_never_arms

test_rearm_updates_limits() {
    setup_env
    run_prompt "loop"
    run_prompt "loop 2"
    assert_eq "2" "$(sval max)" "a second 'loop 2' sets the limit on the running loop"
    assert_eq "1" "$(sval round)" "without a new round"
    assert_contains "$OUT" "LOOP_ARMED:" "(out: $OUT)"
}
run_test "6: 'loop <limits>' again changes the limits of the running loop" test_rearm_updates_limits

test_project_setting_backlog() {
    setup_env
    mkdir -p "$PROJ/.claude"; echo "work=backlog" > "$PROJ/.claude/loop.conf"
    run_prompt "loop"
    assert_eq "backlog" "$(sval work)" ".claude/loop.conf work=backlog opts the project in"
    assert_contains "$OUT" "backlog items by priority" "(out: $OUT)"
    rm -rf "$LOOP_STATE_DIR"; run_prompt "loop plan"
    assert_eq "plan" "$(sval work)" "a detailed command overrules the setting"
}
run_test "7: the per-project setting .claude/loop.conf, overruled by a detailed command" test_project_setting_backlog

# ── rounds and stop conditions ──────────────────────────────────────────────────
test_new_session_id_is_a_new_round() {
    setup_env
    run_prompt "loop 3"
    run_prompt "working" "$PROJ" "" sess-1
    assert_not_contains "$OUT" "LOOP_ACTIVE" "the same session id is the same round (out: $OUT)"
    run_prompt "startup" "$PROJ" "" sess-2
    assert_eq "2" "$(sval round)" "a new session id (after /clear) opens round 2 (state: $(cat "$STATE"))"
    assert_eq "1" "$(sval restarts)" "one restart done"
    assert_eq "sess-2" "$(sval round_sid)" "owned by the new session id"
    assert_contains "$OUT" "LOOP_ACTIVE:" "the new session learns it is looping (out: $OUT)"
    assert_contains "$OUT" "round 2" "which round"
    assert_contains "$OUT" "2 restart" "and how many restarts are left (2 of 3)"
    assert_contains "$OUT" "handover" "and to carry on from its handover"
    assert_file_contains "$LOOP_STATE_DIR/1001.rounds" "sess-2" "the round is recorded for loop-check"
    run_prompt "more" "$PROJ" "" sess-2
    assert_not_contains "$OUT" "LOOP_ACTIVE" "once per round"
}
run_test "8: a new session id = a new round, LOOP_ACTIVE once with what is left" test_new_session_id_is_a_new_round

test_time_reached_ends() {
    setup_env
    run_prompt "loop 23:59"
    sed -i "s/^until=.*/until=$(( $(now) - 1 ))/" "$STATE"
    run_prompt "next"
    assert_contains "$OUT" "LOOP_END: the time" "the time reached ends the loop (out: $OUT)"
    assert_eq "ended" "$(sval state)" "state ended"
    assert_contains "$OUT" "afd notify all" "with one Telegram line to send"
    assert_contains "$OUT" "no cls" "and no cls"
    assert_file_contains "$AFKLOG" "loop-end by=hook project=alpha reason=time" "logged"
    run_prompt "again"
    assert_not_contains "$OUT" "LOOP_" "an ended loop is silent afterwards (out: $OUT)"
    assert_file_not_exists "$STATE" "and its state file is swept on the owner's next turn (the fast path returns)"
    assert_file_not_exists "$STATE.rounds" "with its rounds history"
}
run_test "9: the time reached → LOOP_END once, then silence" test_time_reached_ends

test_items_done_ends() {
    setup_env
    run_prompt "loop ALP-1 ALP-3"
    run_prompt "working"
    assert_eq "active" "$(sval state)" "ALP-1 still open: the loop runs (out: $OUT)"
    sed -i 's/^- \[ \] \[P1\] `ALP-1`/- [x] [P1] `ALP-1`/' "$PROJ/backlog.md"
    run_prompt "working"
    assert_contains "$OUT" "LOOP_END: the named items" "all items [x] or [?] end the loop (out: $OUT)"
    assert_contains "$OUT" "ALP-1" "naming them"
}
run_test "10: all named items [x] or [?] → LOOP_END" test_items_done_ends

test_loop_off_console_and_telegram() {
    setup_env
    run_prompt "loop"
    run_prompt "loop off"
    assert_contains "$OUT" "LOOP_END: loop off" "a typed 'loop off' ends it (out: $OUT)"
    assert_file_not_exists "$STATE" "the state is gone"
    run_prompt "loop off"
    assert_contains "$OUT" "LOOP_OFF: no loop" "a second 'loop off' says nothing was on (out: $OUT)"
    # Telegram: an untagged `loop off` ends every loop on this machine; the owner learns it on its next turn
    run_prompt "loop 5"
    echo '{"id":900,"message":"loop off","timestamp":"t"}' > "$HOME/pending.jsonl"
    OTHER=$(mkproj other)
    CARE_CLAUDE_PID=2002 run_prompt "status?" "$OTHER" "" sess-o
    assert_contains "$OUT" "LOOP_OFF" "the consumer is told (out: $OUT)"
    assert_contains "$OUT" "afd notify all" "and asked to confirm it on Telegram"
    assert_eq "ended" "$(sval state)" "the loop of pid 1001 is ended"
    run_prompt "next" "$PROJ" "" sess-1
    assert_contains "$OUT" "LOOP_END: loop off" "the owner learns it on its next turn (out: $OUT)"
    assert_contains "$OUT" "Telegram" "and from where"
    run_prompt "next" "$PROJ" "" sess-1
    assert_not_contains "$OUT" "LOOP_END" "once"
    # a Telegram `loop` (no off) is an ordinary message, never an arming
    echo '{"id":901,"message":"@alpha loop 3","timestamp":"t"}' > "$HOME/pending.jsonl"
    run_prompt "hm" "$PROJ" "" sess-1
    assert_contains "$OUT" "loop 3" "the Telegram 'loop 3' is delivered as text (out: $OUT)"
    assert_file_not_exists "$STATE" "and arms nothing (the ended loop's file went with the owner's LOOP_END turn)"
}
run_test "11: loop off at the console and from Telegram; a Telegram loop never arms" test_loop_off_console_and_telegram

test_no_mechanical_stall_end() {
    # The owner (Q-LOOP-STALL2): two restarts without a commit and the same next task is EVIDENCE for the
    # model's judgement (loop-check.sh), never an automatic end.
    setup_env
    run_prompt "loop"
    printf 'task: true\nfile: docs/pending-x.md\nbacklog: ALP-1\ndescription: the same task\n' > "$PROJ/next-session-task.md"
    run_prompt "startup" "$PROJ" "" sess-2
    run_prompt "startup" "$PROJ" "" sess-3
    run_prompt "startup" "$PROJ" "" sess-4
    assert_eq "active" "$(sval state)" "three restarts with no commit and the same next task do not end the loop"
    assert_not_contains "$OUT" "LOOP_END" "(out: $OUT)"
    assert_eq "4" "$(sval round)" "round 4"
}
run_test "12: no mechanical stall end — repeated no-commit rounds stay the model's judgement" test_no_mechanical_stall_end

test_keyword_marker_lifecycle() {
    setup_env
    run_prompt "loop"
    assert_file_exists "$LOOP_STATE_DIR/kw.sess-1" "the loop keyword leaves its marker"
    run_prompt "go on"
    assert_file_not_exists "$LOOP_STATE_DIR/kw.sess-1" "the next real prompt removes it"
}
run_test "13: the keyword marker (for the Skill guard) lives one turn" test_keyword_marker_lifecycle

test_care_interplay_note() {
    setup_env
    printf 'active %s 2002 cfg-agent-fleet sess-c 80\n' "$(now)" > "$HOME/.afd-care"
    run_prompt "loop"
    assert_eq "active" "$(sval state)" "a loop arms inside a care shift"
    assert_contains "$OUT" "watch restarts you" "the line says restarts are care's: its watch restarts the session (CFG-1638) (out: $OUT)"
    assert_contains "$OUT" "afx care ask restart" "and how to ask for an earlier one (out: $OUT)"
    assert_not_contains "$OUT" "RESTART" "the retired protocol (send RESTART) is gone (out: $OUT)"
    assert_contains "$OUT" "own limits still end it" "and that the loop's limits still apply"
}
run_test "14: inside an active care shift the line leaves restarts to care" test_care_interplay_note

test_dead_pid_state_is_swept() {
    setup_env
    run_prompt "loop 2"
    mv "$STATE" "$LOOP_STATE_DIR/3003"; sed -i 's/^pid=.*/pid=3003/' "$LOOP_STATE_DIR/3003"   # a session that exited without loop off (no /proc/3003)
    run_prompt "hello"
    assert_file_not_exists "$LOOP_STATE_DIR/3003" "another session's turn sweeps the state of a claude pid that is gone (dir: $(ls -A "$LOOP_STATE_DIR"))"
    run_prompt "loop 2"
    CARE_CLAUDE_PID=2002 run_prompt "hello" "$PROJ" "" sess-o
    assert_file_exists "$STATE" "a live pid's loop is never swept by another session (dir: $(ls -A "$LOOP_STATE_DIR"))"
}
run_test "16: the state of a claude pid that is gone is swept; a live one is kept" test_dead_pid_state_is_swept

test_fast_path_leaves_no_trace() {
    setup_env
    run_prompt "hello there"
    assert_not_contains "$OUT" "LOOP_" "no loop, no keyword: nothing said about loops (out: $OUT)"
    assert_dir_not_exists "$LOOP_STATE_DIR" "and no state dir is created on the fast path"
}
assert_dir_not_exists() { if [[ -d "$1" ]]; then _record_assert_failure "$2"; echo "    ASSERT FAIL: dir exists: $1 — $2"; return 1; fi; return 0; }
run_test "15: fast path — no loop state, no keyword: no output, no state dir" test_fast_path_leaves_no_trace

suite_summary
