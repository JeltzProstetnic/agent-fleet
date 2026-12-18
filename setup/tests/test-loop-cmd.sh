#!/usr/bin/env bash
# Tests for setup/scripts/loop.sh (CFG-1257): the model's entry point to the loop for THIS session — arm /
# change limits (exactly what the typed `loop …` does: same lib, lock, state file, LOOP_* line), `off`,
# `status`, `no-work` (the concrete stop condition: the handover says task: false; refused on task: true) and
# `verdict continue|end "<reasoning>"` (the recorded stuck judgement; end ends the loop). The session id and cwd
# come from $CLAUDE_CONFIG_DIR/sessions/<claude pid>.json. Temp HOME, fixture /proc, fixed claude pid: nothing live.
source "$(dirname "$0")/test-helpers.sh"

CMD="$REPO_ROOT/setup/scripts/loop.sh"
HOOK="$REPO_ROOT/global/hooks/afk-deactivate.sh"
REPO_LIB="$REPO_ROOT/global/hooks/lib-loop.sh"

suite_header "loop.sh — arm, off, status, no-work, verdict (CFG-1257)"

setup_env() {
    export HOME="$TEST_TMPDIR/home"
    mkdir -p "$HOME/.claude/logs" "$HOME/.local/bin"
    export LOOP_LIB="$REPO_LIB" AFD_MSG_DIR="$HOME/.afd-msgs"
    export LOOP_STATE_DIR="$TEST_TMPDIR/state/loop.d" LOOP_STATUS_FILE="$TEST_TMPDIR/none/status.json"
    export CARE_LOG="$TEST_TMPDIR/state/afk.log"
    unset CARE_FILE CARE_STATE_DIR CARE_AFK_FILE CARE_CARETAKERS CARE_LOCK_WAIT CARE_FLOCK AFD_PROJECT_ROOTS CARE_DEFAULT_THRESHOLD
    export CARE_PROC="$TEST_TMPDIR/proc"; mkdir -p "$CARE_PROC/1001"
    export CARE_CLAUDE_PID=1001
    export CLAUDE_CONFIG_DIR="$TEST_TMPDIR/ccfg"; mkdir -p "$CLAUDE_CONFIG_DIR/sessions"
    PROJ="$TEST_TMPDIR/alpha"; mkdir -p "$PROJ"; git -C "$PROJ" init -q
    printf '# Backlog\n- [ ] [P1] `ALP-1` first\n- [x] [P2] `ALP-2` done\n' > "$PROJ/backlog.md"
    git -C "$PROJ" add -A >/dev/null; git -C "$PROJ" -c user.name=t -c user.email=t@t commit -qm init
    printf '{"pid":1001,"sessionId":"sess-rec","cwd":"%s","startedAt":1,"procStart":"","kind":"interactive"}\n' "$PROJ" > "$CLAUDE_CONFIG_DIR/sessions/1001.json"
    STATE="$LOOP_STATE_DIR/1001"
}
run_cmd() { RC=0; OUT=$(cd "$PROJ" && bash "$CMD" "$@" 2> "$TEST_TMPDIR/err") || RC=$?; ERR=$(cat "$TEST_TMPDIR/err"); }
sval() { sed -n "s/^$1=//p" "$STATE" 2>/dev/null; }
# the typed command through the real hook, for comparison
hook_prompt() { printf '{"hook_event_name":"UserPromptSubmit","session_id":"sess-rec","prompt":"%s","cwd":"%s"}' "$1" "$PROJ" | bash "$HOOK" 2>&1; }

test_arm_like_the_typed_command() {
    setup_env
    run_cmd
    assert_eq "0" "$RC" "loop.sh with no words exits 0 (err: $ERR)"
    assert_eq "active" "$(sval state)" "and arms this session's loop (state: $(cat "$STATE" 2>/dev/null))"
    assert_eq "1001" "$(sval pid)" "keyed by the claude pid"
    assert_eq "sess-rec" "$(sval round_sid)" "the session id from the record"
    assert_eq "$PROJ" "$(sval cwd)" "the cwd from the record"
    assert_eq "alpha" "$(sval project)" "the project as the hook names it"
    assert_contains "$OUT" "LOOP_ARMED:" "the same LOOP_ARMED line (out: $OUT)"
    local cmd_state; cmd_state=$(grep -vE '^(armed|round_start)=' "$STATE")
    rm -rf "$LOOP_STATE_DIR"; hook_prompt "loop" >/dev/null
    assert_eq "$cmd_state" "$(grep -vE '^(armed|round_start)=' "$STATE")" "the state file equals the typed command's (bar the timestamps)"
}
run_test "1: loop.sh arms exactly as the typed 'loop' does" test_arm_like_the_typed_command

test_limits_and_bad_words() {
    setup_env
    run_cmd 2 ALP-1 06:00
    assert_eq "2" "$(sval max)" "'loop.sh 2 ALP-1 06:00' sets the count (out: $OUT)"
    assert_eq "ALP-1" "$(sval items)" "the item"
    assert_neq "-" "$(sval until)" "and the time"
    rm -rf "$LOOP_STATE_DIR"
    run_cmd forever
    assert_eq "2" "$RC" "a word a typed loop would not take exits 2 (out: $OUT; err: $ERR)"
    assert_contains "$ERR" "usage:" "with the usage"
    assert_file_not_exists "$STATE" "and arms nothing"
    run_cmd 3 4
    assert_eq "2" "$RC" "two counts exit 2 (err: $ERR)"
    assert_contains "$ERR" "two restart counts" "naming the fault"
}
run_test "2: limits as the typed command; bad words exit 2 and arm nothing" test_limits_and_bad_words

test_off_and_status() {
    setup_env
    run_cmd status
    assert_eq "1" "$RC" "status without a loop exits 1 (out: $OUT)"
    assert_contains "$OUT" "not looping" "and says so"
    run_cmd 3
    run_cmd status
    assert_eq "0" "$RC" "status of an active loop exits 0"
    assert_contains "$OUT" "loop active: alpha (pid 1001), round 1, restarts 0 of 3" "and describes it (out: $OUT)"
    run_cmd off
    assert_eq "0" "$RC" "off exits 0"
    assert_contains "$OUT" "LOOP_END: loop off" "with the LOOP_END line (out: $OUT)"
    assert_file_not_exists "$STATE" "the state is gone"
    run_cmd off
    assert_contains "$OUT" "LOOP_OFF: no loop" "a second off says nothing was on (out: $OUT)"
}
run_test "3: off ends the loop; status reports it" test_off_and_status

test_no_work_is_the_handover_saying_so() {
    setup_env
    run_cmd
    run_cmd no-work
    assert_eq "2" "$RC" "no handover block at all: refused (out: $OUT; err: $ERR)"
    assert_contains "$ERR" "REFUSED" "and says so"
    assert_eq "active" "$(sval state)" "the loop goes on"
    printf '# Session Context\n\n## Next Session Task\n- task: true\n- file: docs/pending-x.md\n- backlog: ALP-1\n- description: finish ALP-1\n' > "$PROJ/session-context.md"
    run_cmd no-work
    assert_eq "2" "$RC" "task: true in session-context.md: refused — there is work (err: $ERR)"
    assert_contains "$ERR" "names a next task" "and says why"
    assert_eq "active" "$(sval state)" "the loop goes on"
    printf '# Session Context\n\n## Next Session Task\n- task: false\n- backlog: none\n- description: nothing left\n' > "$PROJ/session-context.md"
    run_cmd no-work
    assert_eq "0" "$RC" "task: false: no work is declared (out: $OUT; err: $ERR)"
    assert_contains "$OUT" "LOOP_END: no work is left" "LOOP_END: no work"
    assert_contains "$OUT" "afd notify all" "with the Telegram line"
    assert_eq "ended" "$(sval state)" "the loop ended"
    assert_file_contains "$CARE_LOG" "reason=no work" "logged"
}
run_test "4: no-work is accepted only when the handover says task: false" test_no_work_is_the_handover_saying_so

test_verdict_records_and_end_ends() {
    setup_env
    run_cmd
    run_cmd verdict continue "round 1 shipped two commits; the next task differs from the last; go on"
    assert_eq "0" "$RC" "verdict continue exits 0 (out: $OUT; err: $ERR)"
    assert_contains "$OUT" "LOOP_VERDICT recorded" "and is recorded"
    assert_eq "round 1: continue — round 1 shipped two commits; the next task differs from the last; go on" "$(sval verdict)" "in the state"
    assert_file_contains "$LOOP_STATE_DIR/1001.rounds" "verdict	continue" "and in the rounds history for loop-check"
    assert_eq "active" "$(sval state)" "the loop goes on"
    run_cmd verdict maybe "x"
    assert_eq "2" "$RC" "a verdict other than continue|end exits 2 (err: $ERR)"
    run_cmd verdict end
    assert_eq "2" "$RC" "a verdict without reasoning exits 2 (err: $ERR)"
    run_cmd verdict end "three rounds, no commit, the same next task, the same error each time"
    assert_eq "0" "$RC" "verdict end exits 0 (out: $OUT; err: $ERR)"
    assert_contains "$OUT" "LOOP_END: the stuck judgement ended it: three rounds" "and ends the loop with the reasoning"
    assert_eq "ended" "$(sval state)" "state ended"
    assert_file_contains "$CARE_LOG" "reason=judged" "logged as the judgement"
}
run_test "5: verdict continue is recorded; verdict end ends the loop with its reasoning" test_verdict_records_and_end_ends

test_missing_lib_exit_4() {
    setup_env
    export LOOP_LIB="$TEST_TMPDIR/nowhere/lib-loop.sh"
    run_cmd
    assert_eq "4" "$RC" "a missing lib exits 4 (err: $ERR)"
    assert_contains "$ERR" "LOOP_CMD_BROKEN" "and says so"
    assert_file_not_exists "$STATE" "nothing armed"
}
run_test "6: a missing lib-loop.sh exits 4, nothing armed" test_missing_lib_exit_4

# The stand-in is a bash named claude-fake: its comm starts with claude, as care_my_pid asks.
test_owner_is_nearest_claude_ancestor() {
    setup_env
    unset CARE_CLAUDE_PID
    mkdir -p "$TEST_TMPDIR/bin"; cp "$(command -v bash)" "$TEST_TMPDIR/bin/claude-fake"
    RC=0
    OUT=$("$TEST_TMPDIR/bin/claude-fake" -c '
        printf "{\"pid\":%s,\"sessionId\":\"sess-fake\",\"cwd\":\"%s\",\"kind\":\"interactive\"}" $$ "$3" > "$CLAUDE_CONFIG_DIR/sessions/$$.json"
        echo $$ > "$2"; bash "$1" 2; exit $?' _ "$CMD" "$TEST_TMPDIR/fakepid" "$PROJ" 2>&1) || RC=$?
    local fake; fake=$(cat "$TEST_TMPDIR/fakepid" 2>/dev/null)
    assert_eq "0" "$RC" "loop.sh under a process named claude exits 0 (measured $RC; out: $OUT)"
    assert_file_exists "$LOOP_STATE_DIR/$fake" "the state is keyed by that ancestor's pid (dir: $(ls -A "$LOOP_STATE_DIR" 2>/dev/null))"
    assert_eq "sess-fake" "$(sed -n 's/^round_sid=//p' "$LOOP_STATE_DIR/$fake")" "the session id is its record's"
}
run_test "7: the loop belongs to the nearest claude ancestor; its record gives the session id" test_owner_is_nearest_claude_ancestor

suite_summary
