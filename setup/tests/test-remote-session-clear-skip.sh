#!/usr/bin/env bash
# test-remote-session-clear-skip.sh — Q-1670-FLOOR (the user 2026-12-22 23:4x, "Fix + skip empty clear"): on the tmux path the
# input line is cleared (Ctrl+K ×64, Ctrl+U ×64 in 16 writes, ~1.6 s) only when Claude Code's input box is NOT already
# empty. Empty = the pane's last input box is one `❯` line with nothing after the prompt, between its two rules; anything
# else — text in it, a placeholder, more lines, no box found, capture-pane failing — clears exactly as before.
# A fake tmux binary answers capture-pane from a screen file and logs every send-keys; no real tmux server or session.
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/lib-remote-session-fixture.sh"

suite_header "remote-session: no clear for an already empty input box (Q-1670-FLOOR)"

RULE="────────────────────────────────────────────────────────────────────────────────"
cs_setup() {
    CS="$TEST_TMPDIR/cs"; mkdir -p "$CS"
    cat > "$CS/tmux" <<'T'
#!/usr/bin/env bash
echo "$*" >> "$CS_LOG"
case "$1" in
  capture-pane) [[ -n "${CS_CAPFAIL:-}" ]] && exit 1; cat "$CS_SCREEN" ;;
esac
exit 0
T
    chmod +x "$CS/tmux"
    export CS_LOG="$CS/log" CS_SCREEN="$CS/screen" RS_TMUX="$CS/tmux" RS_CLEAR_GAP=0 RS_GATE_OK=$$
    : > "$CS_LOG"
}
cs_screen() { printf '%s\n' "$@" > "$CS_SCREEN"; }
cs_clears() { grep -c '^send-keys .*C-[ku]' "$CS_LOG" || true; }
cs_clear() { ( source "$LIB"; RS_GATE_OK=$$; rs_clear_input $$ "tmux %7" ); }   # the lib resets the gate when sourced

test_empty_box_is_not_cleared() {
    cs_setup
    cs_screen "● done" "" "$RULE" "❯ " "$RULE" "  cfg-agent-fleet [Opus 5.5] ▓░░ 21%" "  ⏵⏵ auto mode on"
    cs_clear; local rc=$?
    assert_eq 0 "$rc" "rc of the skipped clear"
    assert_eq 0 "$(cs_clears)" "clearing writes sent to an empty box"
    assert_contains "$(cat "$CS_LOG")" "capture-pane" "the pane was read first"
}
run_test "an empty input box (❯ alone between its rules) is not cleared" test_empty_box_is_not_cleared

test_nbsp_prompt_counts_as_empty() {
    cs_setup
    cs_screen "$RULE" $'❯ ' "$RULE"
    cs_clear
    assert_eq 0 "$(cs_clears)" "clearing writes for ❯ + no-break space"
}
run_test "a no-break space after ❯ is still an empty box" test_nbsp_prompt_counts_as_empty

test_text_in_box_is_cleared() {
    cs_setup
    cs_screen "$RULE" "❯ half a draft" "$RULE"
    cs_clear
    assert_eq 16 "$(cs_clears)" "clearing writes for a box with text"
}
run_test "a box with text in it is cleared as before (16 writes)" test_text_in_box_is_cleared

test_placeholder_is_cleared() {
    cs_setup
    cs_screen "$RULE" '❯ Try "refactor <filepath>"' "$RULE"
    cs_clear
    assert_eq 16 "$(cs_clears)" "clearing writes for a placeholder (capture-pane drops its dim colour)"
}
run_test "a placeholder reads as text: cleared" test_placeholder_is_cleared

test_multiline_box_is_cleared() {
    cs_setup
    cs_screen "$RULE" "❯ " "  second line of a draft" "$RULE"
    cs_clear
    assert_eq 16 "$(cs_clears)" "clearing writes for a multi-line box"
}
run_test "a box of more than one line is cleared" test_multiline_box_is_cleared

test_only_the_last_box_counts() {
    cs_setup
    cs_screen "$RULE" "❯ " "$RULE" "old output" "$RULE" "❯ typed" "$RULE"
    cs_clear
    assert_eq 16 "$(cs_clears)" "clearing writes when the bottom box holds text"
}
run_test "an empty box higher up (scrollback) does not count: the bottom one holds text" test_only_the_last_box_counts

test_no_box_or_failed_capture_is_cleared() {
    cs_setup
    cs_screen "just some output" "❯ " "no rules around it"
    cs_clear
    assert_eq 16 "$(cs_clears)" "clearing writes with no box found"
    cs_setup
    cs_screen "$RULE" "❯ " "$RULE"
    CS_CAPFAIL=1 cs_clear
    assert_eq 16 "$(cs_clears)" "clearing writes when capture-pane fails"
}
run_test "no box found, or capture-pane failing: cleared as before" test_no_box_or_failed_capture_is_cleared

suite_summary
