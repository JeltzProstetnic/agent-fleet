#!/usr/bin/env bash
# Tests for setup/scripts/loop-check.sh (CFG-1257): the EVIDENCE for the is-this-stuck judgement before a
# looping session's next restart. The owner: "no stupid automatism there … this needs intelligence" — the script prints
# evidence (commits, backlog changes, the handover's next task across rounds, transcript errors, rounds without a
# commit, the two-restarts pattern) and never a verdict; it ends nothing. Temp HOME, fixture /proc, fixed pid.
source "$(dirname "$0")/test-helpers.sh"

CHECK="$REPO_ROOT/setup/scripts/loop-check.sh"
HOOK="$REPO_ROOT/global/hooks/afk-deactivate.sh"
REPO_LIB="$REPO_ROOT/global/hooks/lib-loop.sh"

suite_header "loop-check.sh — stuck-check evidence, no verdict (CFG-1257)"

setup_env() {
    export HOME="$TEST_TMPDIR/home"
    mkdir -p "$HOME/.claude/logs" "$HOME/.local/bin"
    export LOOP_LIB="$REPO_LIB" AFD_MSG_DIR="$HOME/.afd-msgs" LOOP_STATE_DIR="$HOME/.afd-loop.d" LOOP_STATUS_FILE="$TEST_TMPDIR/none/status.json"
    unset CARE_FILE CARE_STATE_DIR CARE_AFK_FILE CARE_LOG CARE_DEFAULT_THRESHOLD AFD_PROJECT_ROOTS
    export CARE_PROC="$TEST_TMPDIR/proc"; mkdir -p "$CARE_PROC/1001"
    export CARE_CLAUDE_PID=1001
    PROJ="$TEST_TMPDIR/alpha"; mkdir -p "$PROJ/docs"; git -C "$PROJ" init -q
    printf '# Backlog\n- [ ] [P1] `ALP-1` first\n- [ ] [P2] `ALP-2` second\n' > "$PROJ/backlog.md"
    commit init
    TR="$TEST_TMPDIR/t.jsonl"; : > "$TR"     # outside the repo: a transcript is no dirty path
    printf '#!/usr/bin/env bash\nexit 0\n' > "$HOME/.local/bin/afd"; chmod +x "$HOME/.local/bin/afd"
    STATE="$LOOP_STATE_DIR/1001"
}
commit() { git -C "$PROJ" add -A >/dev/null; git -C "$PROJ" -c user.name=t -c user.email=t@t commit -qm "$1"; }
prompt() { # prompt <text> [sid] — through the real hook (arming, rounds)
    OUT=$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"UserPromptSubmit","session_id":sys.argv[2],"prompt":sys.argv[1],"cwd":sys.argv[3],"transcript_path":sys.argv[4]}))' "$1" "${2:-s1}" "$PROJ" "$TR" | bash "$HOOK" 2>&1)
}
check() { RC=0; CHK=$(bash "$CHECK" "$@" 2>&1) || RC=$?; }
handover() { printf 'task: true\nfile: docs/pending-x.md\nbacklog: ALP-1\ndescription: %s\n' "$1" > "$PROJ/next-session-task.md"; }

test_no_loop_exit_1() {
    setup_env
    check
    assert_eq "1" "$RC" "no loop for this pid: exit 1 (out: $CHK)"
    assert_contains "$CHK" "no active loop" "and says so"
    check --pid 4242
    assert_eq "1" "$RC" "--pid of a session without a loop: exit 1"
}
run_test "1: without a loop the check exits 1" test_no_loop_exit_1

test_evidence_of_a_productive_round() {
    setup_env
    handover "finish ALP-1"
    prompt "loop 3"
    echo "work" > "$PROJ/work.txt"; commit "ALP-1 slice a"
    sed -i 's/^- \[ \] \[P1\] `ALP-1`/- [x] [P1] `ALP-1`/' "$PROJ/backlog.md"; commit "ALP-1 done"
    echo "more" >> "$PROJ/work.txt"
    printf '%s\n' '{"type":"user","message":{"content":[{"type":"tool_result","is_error":true,"content":"BLOCKED: x"}]}}' '{"type":"assistant","message":{"content":[{"type":"text","text":"ok"}]}}' >> "$TR"
    check
    assert_eq "0" "$RC" "an active loop: exit 0 (out: $CHK)"
    assert_contains "$CHK" "LOOP_CHECK (evidence only" "it is evidence only"
    assert_contains "$CHK" "round 1, restarts 0 of 3" "the loop's state"
    assert_contains "$CHK" "commits since the round started: 2" "the commits of this round"
    assert_contains "$CHK" "ALP-1 slice a" "listed"
    assert_contains "$CHK" "uncommitted changes: 1 path(s)" "the dirty tree"
    assert_contains "$CHK" "backlog lines changed this round (2)" "the backlog status change (old and new line)"
    assert_contains "$CHK" '[x] [P1] `ALP-1`' "showing the new state"
    assert_contains "$CHK" "handover next task now: finish ALP-1" "the handover's next task"
    assert_contains "$CHK" "tool errors in the transcript this round: 1" "the transcript errors since the round's start"
    assert_contains "$CHK" "blocked/failed mentions: 1" "and the blocked mentions"
    assert_contains "$CHK" "rounds in a row with no new commit (this one included): 0" "no stall evidence"
    assert_contains "$CHK" "pattern 'two restarts in a row, no new commit, same next task': no" "the pattern as evidence"
    assert_contains "$CHK" "JUDGE now" "and the judgement is the model's"
    assert_not_contains "$CHK" "LOOP_END" "never a verdict"
    assert_eq "active" "$(sed -n 's/^state=//p' "$STATE")" "and the loop is untouched"
}
run_test "2: a productive round — commits, backlog change, next task, errors, no stall evidence" test_evidence_of_a_productive_round

test_evidence_of_a_stalled_loop_is_not_a_verdict() {
    setup_env
    handover "the same task"
    prompt "loop"
    prompt "startup" s2            # round 2: no commit since round 1, same next task
    prompt "startup" s3            # round 3: same
    check
    assert_eq "0" "$RC" "(out: $CHK)"
    assert_contains "$CHK" "round 3, restarts 2 of unlimited" "three rounds"
    assert_contains "$CHK" "commits since the round started: 0" "no commit this round"
    assert_contains "$CHK" "rounds that opened with the same next task as now (newest first, in a row): 3" "the same next task three times"
    assert_contains "$CHK" "rounds in a row with no new commit (this one included): 3" "no commit for three rounds"
    assert_contains "$CHK" "pattern 'two restarts in a row, no new commit, same next task': yes" "the pattern is reported as evidence"
    assert_contains "$CHK" "not a verdict" "explicitly not a verdict"
    assert_contains "$CHK" "legitimately commits nothing" "with the counter-case named"
    assert_not_contains "$CHK" "LOOP_END" "nothing ended mechanically"
    assert_eq "active" "$(sed -n 's/^state=//p' "$STATE")" "the loop is still active: the model decides (the owner, Q-LOOP-STALL2)"
    assert_contains "$CHK" "round 1:" "the rounds history is listed"
    assert_contains "$CHK" "round 2:" "all of it"
}
run_test "3: a stalled pattern is printed as evidence — the loop is not ended" test_evidence_of_a_stalled_loop_is_not_a_verdict

test_caretaker_checks_another_pid() {
    setup_env
    prompt "loop 2"
    CARE_CLAUDE_PID=2002 check --pid 1001
    assert_eq "0" "$RC" "the caretaker (another pid) reads the looping session's loop by --pid (out: $CHK)"
    assert_contains "$CHK" "alpha, pid 1001" "naming it"
    CARE_CLAUDE_PID=2002 check
    assert_eq "1" "$RC" "without --pid the caretaker's own pid has no loop"
}
run_test "4: --pid lets the caretaker gather another session's evidence" test_caretaker_checks_another_pid

suite_summary
