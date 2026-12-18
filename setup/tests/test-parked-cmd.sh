#!/usr/bin/env bash
# Tests for setup/scripts/parked.sh (`afx parked`, CFG-1430 Q-1430-C1): the one command a session runs when the user's
# plain-text Telegram Reply to the DND-end line means "ask the parked decisions now" (the owner: "i am talking to an llm,
# right? so why can i not just answer in plain text???") — `ask-now` stamps the user's return as ask-now
# (lib-parked.sh parked_user_back), the one return USER_BACK delivers while AFK is on; `status` lists the open parked
# decisions per project as the notice counts them. Temp HOME only; the lib is the repo's (PARKED_LIB).
source "$(dirname "$0")/test-helpers.sh"
suite_header "parked.sh (afx parked ask-now | status) — CFG-1430"

CMD="$REPO_ROOT/setup/scripts/parked.sh"

setup_env() {
    export PARKED_LIB="$REPO_ROOT/global/hooks/lib-parked.sh" LOOP_STATE_DIR="$HOME/.afd-loop.d" AFD_PROJECT_ROOTS="$HOME"
    mkdir -p "$HOME/proj-a/docs" "$HOME/proj-b" "$HOME/.claude/logs"; git -C "$HOME/proj-a" init -q; git -C "$HOME/proj-b" init -q
    printf '# x\n\n## Parked decisions\n- Q-PA-1: ship it?\n- Q-PA-2: colour?\n' > "$HOME/proj-a/docs/pending-x.md"
}
run() { RC=0; OUT=$(bash "$CMD" "$@" 2>&1) || RC=$?; }

test_ask_now_stamps_the_return() {
    setup_env
    date -Iseconds > "$HOME/.afd-afk"
    run ask-now
    assert_eq "0" "$RC" "(out: $OUT)"
    assert_file_exists "$HOME/.afd-back" "the return is stamped"
    assert_eq "ask-now" "$(cut -d' ' -f2 "$HOME/.afd-back")" "as ask-now (stamp: $(cat "$HOME/.afd-back"))"
    assert_eq "1" "$(( $(cut -d' ' -f1 "$HOME/.afd-back") >= $(date +%s) - 5 ))" "now"
    assert_contains "$OUT" "PARKED_ASK_NOW:" "says what it did (out: $OUT)"
    assert_contains "$OUT" "proj-a 2" "and what is open where"
    assert_contains "$OUT" "USER_BACK" "and that the sessions get USER_BACK"
    assert_contains "$OUT" "Telegram" "and that AFK on takes their questions to Telegram"
    assert_file_contains "$HOME/.claude/logs/afk.log" "user-back by=ask-now" "logged"
    rm -f "$HOME/.afd-afk"; run ask-now
    assert_eq "0" "$RC" "with AFK off it still stamps (out: $OUT)"
    assert_contains "$OUT" "AFK is off" "and says the sessions ask at their consoles"
}
run_test "1: ask-now stamps ~/.afd-back as ask-now, logs it and says what follows" test_ask_now_stamps_the_return

test_status_lists_open_parked_decisions() {
    setup_env
    run status
    assert_eq "0" "$RC" "(out: $OUT)"
    assert_contains "$OUT" "proj-a 2" "the open count per project (out: $OUT)"
    assert_not_contains "$OUT" "proj-b" "a project without any is not listed"
    rm -f "$HOME/proj-a/docs/pending-x.md"; run status
    assert_eq "1" "$RC" "nothing open: exit 1 (out: $OUT)"
    assert_contains "$OUT" "none" "and says so"
}
run_test "2: status lists the open parked decisions per project; exit 1 when none" test_status_lists_open_parked_decisions

test_usage_and_missing_lib() {
    setup_env
    run bogus
    assert_eq "2" "$RC" "an unknown verb exits 2 (out: $OUT)"
    assert_contains "$OUT" "ask-now" "with the usage"
    run
    assert_eq "2" "$RC" "no verb exits 2 (out: $OUT)"
    PARKED_LIB="$TEST_TMPDIR/none/lib-parked.sh" run ask-now
    assert_eq "4" "$RC" "a missing lib exits 4 (out: $OUT)"
    assert_file_not_exists "$HOME/.afd-back" "and stamps nothing"
}
run_test "3: usage errors exit 2; a missing lib-parked.sh exits 4 and stamps nothing" test_usage_and_missing_lib

suite_summary
