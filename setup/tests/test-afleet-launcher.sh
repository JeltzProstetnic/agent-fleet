#!/usr/bin/env bash
# Tests for setup/scripts/afleet-launcher.sh — which Claude Code launcher af runs (CFG-1118: two
# launchers found → ask once, remember).
# Git Bash can hold ~/.local/bin/mclaude AND ~/.cc-mirror/bin/mclaude.cmd. af asks once on the
# terminal (numbered list, AFLEET_PROMPT_INPUT is the test seam as at the lock prompt), saves the
# answer in ~/.claude/.cc-launcher and never asks again; `af --launcher` asks again; CC_LAUNCHER
# overrides; nobody able to answer → the first found, nothing saved, no failure. Hooks never come
# here — lib-portable's _cc_launcher_find reads the same file (test-lib-portable.sh).
source "$(dirname "$0")/test-helpers.sh"

SCRIPT="$REPO_ROOT/setup/scripts/afleet-launcher.sh"

suite_header "afleet-launcher.sh (which launcher af runs — CFG-1118)"

test_script_exists() {
    assert_file_exists "$SCRIPT" || return 1
    assert_file_contains "$SCRIPT" "Sourced by" "a library, sourced by afleet.sh, not executed" || return 1
    bash -n "$SCRIPT"
}
run_test "script exists, is a sourced library and parses" test_script_exists

test_afleet_sources_it() {
    assert_file_contains "$REPO_ROOT/setup/scripts/afleet.sh" 'afleet-launcher.sh' "afleet.sh sources the module" || return 1
    assert_file_contains "$REPO_ROOT/setup/scripts/afleet.sh" 'afleet_choose_launcher' "and launches through its chooser"
}
run_test "afleet.sh sources afleet-launcher.sh and uses afleet_choose_launcher" test_afleet_sources_it

# _lchome <1|2> — a fixture HOME with one or two executable launchers; prints it
_lchome() {
    local home="$TEST_TMPDIR/lhome"; rm -rf "$home"
    mkdir -p "$home/.local/bin" "$home/.cc-mirror/bin" "$home/.claude"
    printf '#!/usr/bin/env bash\necho local\n' > "$home/.local/bin/mclaude"; chmod +x "$home/.local/bin/mclaude"
    if [[ "$1" == 2 ]]; then printf '@echo off\n' > "$home/.cc-mirror/bin/mclaude.cmd"; chmod +x "$home/.cc-mirror/bin/mclaude.cmd"; fi
    echo "$home"
}
# _choose <home> <answer-file> [args…] — afleet_choose_launcher in a subshell on Linux with both libs;
# sets CHOSEN (stdout), SAID (stderr), CHOOSE_RC. The answer file /dev/null means nobody can answer.
_choose() {
    local home="$1" answers="$2"; shift 2
    local err="$TEST_TMPDIR/choose.err"
    CHOSEN=$( ( export NO_COLOR=1 HOME="$home" OSTYPE=linux-gnu AFLEET_PROMPT_INPUT="$answers"
                unset PLATFORM; [[ "${CC_LAUNCHER_FOR_TEST:-}" ]] && export CC_LAUNCHER="$CC_LAUNCHER_FOR_TEST" || unset CC_LAUNCHER
                source "$REPO_ROOT/global/hooks/lib-portable.sh"; source "$SCRIPT"
                afleet_choose_launcher "$@" ) 2>"$err" </dev/null ); CHOOSE_RC=$?
    SAID=$(cat "$err")
}

test_choose_one_launcher_no_prompt() {
    local home; home=$(_lchome 1)
    _choose "$home" /dev/null
    assert_eq "$home/.local/bin/mclaude" "$CHOSEN" "the one launcher is used" || return 1
    assert_eq "" "$SAID" "nothing is asked or said" || return 1
    assert_file_not_exists "$home/.claude/.cc-launcher" "nothing is saved for a single launcher"
}
run_test "one launcher found → used, no prompt, nothing saved" test_choose_one_launcher_no_prompt

test_choose_two_asks_and_saves() {
    local home; home=$(_lchome 2)
    printf '2\n' > "$TEST_TMPDIR/answer"
    _choose "$home" "$TEST_TMPDIR/answer"
    assert_contains "$SAID" "2 Claude Code launchers found" "the prompt says how many were found" || return 1
    assert_contains "$SAID" "1) $home/.local/bin/mclaude" "numbered list: first found is 1" || return 1
    assert_contains "$SAID" "2) $home/.cc-mirror/bin/mclaude.cmd" "numbered list: 2" || return 1
    assert_contains "$SAID" "Your choice [1]:" "asks with the first as the default" || return 1
    assert_eq "$home/.cc-mirror/bin/mclaude.cmd" "$CHOSEN" "the answer is what af runs" || return 1
    assert_file_exists "$home/.claude/.cc-launcher" || return 1
    assert_eq "$home/.cc-mirror/bin/mclaude.cmd" "$(cat "$home/.claude/.cc-launcher")" "the answer is saved" || return 1
    assert_contains "$SAID" "Saved to $home/.claude/.cc-launcher" "and says where" || return 1
    assert_contains "$SAID" "af --launcher" "and how to change it" || return 1
    assert_contains "$SAID" "CC_LAUNCHER" "and how to override it"
}
run_test "two launchers found, nothing saved → asks once (numbered list) and saves the answer" test_choose_two_asks_and_saves

test_choose_two_saved_is_silent() {
    local home; home=$(_lchome 2)
    echo "$home/.cc-mirror/bin/mclaude.cmd" > "$home/.claude/.cc-launcher"
    _choose "$home" /dev/null
    assert_eq "$home/.cc-mirror/bin/mclaude.cmd" "$CHOSEN" "the saved choice is used" || return 1
    assert_eq "" "$SAID" "and nothing is asked"
}
run_test "two launchers, a saved choice → used without a prompt" test_choose_two_saved_is_silent

test_choose_enter_takes_default_and_saves() {
    local home; home=$(_lchome 2)
    printf '\n' > "$TEST_TMPDIR/answer"
    _choose "$home" "$TEST_TMPDIR/answer"
    assert_eq "$home/.local/bin/mclaude" "$CHOSEN" "Enter = 1 = the first found (today's winner)" || return 1
    assert_eq "$home/.local/bin/mclaude" "$(cat "$home/.claude/.cc-launcher")" "and that is saved"
}
run_test "Enter takes the default (the first found) and saves it" test_choose_enter_takes_default_and_saves

test_choose_stale_saved_asks_again() {
    local home; home=$(_lchome 2)
    echo "$home/gone/mclaude" > "$home/.claude/.cc-launcher"
    printf '2\n' > "$TEST_TMPDIR/answer"
    _choose "$home" "$TEST_TMPDIR/answer"
    assert_contains "$SAID" "Your choice [1]:" "a saved launcher that is gone is ignored: asked again" || return 1
    assert_eq "$home/.cc-mirror/bin/mclaude.cmd" "$CHOSEN" || return 1
    assert_eq "$home/.cc-mirror/bin/mclaude.cmd" "$(cat "$home/.claude/.cc-launcher")" "the new answer replaces the stale one"
}
run_test "a saved choice that no longer exists on disk → asks again" test_choose_stale_saved_asks_again

test_choose_ask_flag_reasks() {
    local home; home=$(_lchome 2)
    echo "$home/.cc-mirror/bin/mclaude.cmd" > "$home/.claude/.cc-launcher"
    printf '1\n' > "$TEST_TMPDIR/answer"
    _choose "$home" "$TEST_TMPDIR/answer" --ask
    assert_contains "$SAID" "Your choice [1]:" "--ask asks although a choice is saved" || return 1
    assert_eq "$home/.local/bin/mclaude" "$CHOSEN" || return 1
    assert_eq "$home/.local/bin/mclaude" "$(cat "$home/.claude/.cc-launcher")" "and the new answer is saved"
}
run_test "--ask asks again on request and re-saves" test_choose_ask_flag_reasks

test_choose_ask_flag_one_launcher() {
    local home; home=$(_lchome 1)
    _choose "$home" /dev/null --ask
    assert_eq "$home/.local/bin/mclaude" "$CHOSEN" || return 1
    assert_contains "$SAID" "Only one Claude Code launcher is installed" "--ask with one launcher: says so, asks nothing" || return 1
    assert_not_contains "$SAID" "Your choice" || return 1
    assert_file_not_exists "$home/.claude/.cc-launcher"
}
run_test "--ask with one launcher → nothing to choose, says so" test_choose_ask_flag_one_launcher

test_choose_nobody_can_answer() {
    local home; home=$(_lchome 2)
    _choose "$home" /dev/null
    assert_eq "0" "$CHOOSE_RC" "no failure" || return 1
    assert_eq "$home/.local/bin/mclaude" "$CHOSEN" "the first found is used, as before" || return 1
    assert_contains "$SAID" "Nobody can answer" "and it says why it did not ask" || return 1
    assert_file_not_exists "$home/.claude/.cc-launcher" "nothing is saved unasked"
}
run_test "two launchers, nobody can answer (no terminal) → first found, nothing saved, no failure" test_choose_nobody_can_answer

test_choose_garbage_then_valid() {
    local home; home=$(_lchome 2)
    printf 'x\n7\n2\n' > "$TEST_TMPDIR/answer"
    _choose "$home" "$TEST_TMPDIR/answer"
    assert_eq "$home/.cc-mirror/bin/mclaude.cmd" "$CHOSEN" "two bad answers, then 2 → 2" || return 1
    assert_eq "3" "$(grep -c 'Your choice' <<< "$SAID")" "asked three times" || return 1
    assert_eq "$home/.cc-mirror/bin/mclaude.cmd" "$(cat "$home/.claude/.cc-launcher")" "the valid answer is saved"
}
run_test "a bad answer is asked again (three tries)" test_choose_garbage_then_valid

test_choose_three_garbage_falls_back() {
    local home; home=$(_lchome 2)
    printf 'x\ny\nz\n' > "$TEST_TMPDIR/answer"
    _choose "$home" "$TEST_TMPDIR/answer"
    assert_eq "0" "$CHOOSE_RC" || return 1
    assert_eq "$home/.local/bin/mclaude" "$CHOSEN" "three bad answers → the first found" || return 1
    assert_file_not_exists "$home/.claude/.cc-launcher" "nothing saved"
}
run_test "three bad answers → first found, nothing saved" test_choose_three_garbage_falls_back

test_choose_env_override_wins() {
    local home; home=$(_lchome 2)
    echo "$home/.local/bin/mclaude" > "$home/.claude/.cc-launcher"
    CC_LAUNCHER_FOR_TEST="$home/.cc-mirror/bin/mclaude.cmd" _choose "$home" /dev/null
    assert_eq "$home/.cc-mirror/bin/mclaude.cmd" "$CHOSEN" "CC_LAUNCHER beats the saved choice" || return 1
    assert_eq "" "$SAID" "silently" || return 1
    assert_eq "$home/.local/bin/mclaude" "$(cat "$home/.claude/.cc-launcher")" "the saved choice is left alone"
}
run_test "CC_LAUNCHER overrides the saved choice" test_choose_env_override_wins

test_choose_env_override_with_ask() {
    local home; home=$(_lchome 2)
    CC_LAUNCHER_FOR_TEST="$home/.cc-mirror/bin/mclaude.cmd" _choose "$home" /dev/null --ask
    assert_eq "$home/.cc-mirror/bin/mclaude.cmd" "$CHOSEN" || return 1
    assert_contains "$SAID" "CC_LAUNCHER" "--ask under an override says the override wins" || return 1
    assert_not_contains "$SAID" "Your choice"
}
run_test "--ask under CC_LAUNCHER: the override wins and says so" test_choose_env_override_with_ask

test_choose_env_override_missing() {
    local home; home=$(_lchome 1)
    CC_LAUNCHER_FOR_TEST="$home/nowhere/mclaude" _choose "$home" /dev/null
    assert_eq "$home/.local/bin/mclaude" "$CHOSEN" "a CC_LAUNCHER that does not exist is ignored" || return 1
    assert_contains "$SAID" "CC_LAUNCHER=$home/nowhere/mclaude" "and named" || return 1
    assert_contains "$SAID" "ignored"
}
run_test "a CC_LAUNCHER that does not exist is named and ignored" test_choose_env_override_missing

test_choose_without_lib_portable() {
    local home; home=$(_lchome 2)
    local out rc=0
    out=$( ( export NO_COLOR=1 HOME="$home"; source "$SCRIPT"; afleet_choose_launcher ) 2>/dev/null </dev/null ) || rc=$?
    assert_eq "1" "$rc" "without lib-portable (no _cc_launcher_scan) it declines (rc 1) so afleet.sh walks its own list" || return 1
    assert_eq "" "$out"
}
run_test "without lib-portable.sh afleet_choose_launcher declines instead of guessing" test_choose_without_lib_portable

# ── Summary ──────────────────────────────────────────────────────────────────

suite_summary
