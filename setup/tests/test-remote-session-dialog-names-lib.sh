#!/usr/bin/env bash
# Tests for setup/scripts/remote-session-dialog-names-lib.sh (CFG-1768: split out of remote-session-dialog-lib.sh at the 600-line
# line): the names answer-dialog takes, the numbered ones among them, how a report words every name lib-rs-screen.py `dialog` can
# print, and the auto-mode refusal's report lines read off a screen. Pure: the screen is a fixture file, nothing is typed.
source "$(dirname "$0")/test-helpers.sh"

LIB="$REPO_ROOT/setup/scripts/remote-session-dialog-names-lib.sh"
FX1768="$REPO_ROOT/setup/tests/fixtures/cfg1768"

suite_header "remote-session-dialog-names-lib.sh (the driver's dialog names — CFG-1768 split)"

t_labels_cover_every_name() {
    source "$LIB"
    local n out
    for n in folder-trust external-imports mcp-server permission auto-deny auto-nudge login theme usage-limit ask; do
        out=$(dialog_label "$n")
        [[ -n "$out" && "$out" != "a Claude Code selector (an option list waiting for a key)" ]]
        assert_eq 0 $? "$n has its own words (got: $out)" || return 1
    done
    assert_eq "a Claude Code selector (an option list waiting for a key)" "$(dialog_label something-new)" "an unknown name is a bare selector"
    assert_contains "$(dialog_label auto-deny)" "auto-mode refusal prompt" "CFG-1768's name"
    assert_contains "$(dialog_label permission)" "CFG-1542 S4" "the permission prompt names its routes"
}
run_test "dialog_label: every name lib-rs-screen.py can print has its words; an unknown one is a selector" t_labels_cover_every_name

t_answerable_and_numbered_lists() {
    source "$LIB"
    assert_eq "folder-trust mcp-server external-imports auto-deny" "$RS_ANSWER_LABELS" "the dialogs answer-dialog answers"
    assert_eq "auto-deny" "$RS_NUMBERED_LABELS" "the answerable ones Claude Code numbers"
    [[ " $RS_ANSWER_LABELS " != *" permission "* && " $RS_NUMBERED_LABELS " != *" permission "* ]]
    assert_eq 0 $? "a permission prompt is never answered by key (CFG-1542 S4)"
    local n; for n in $RS_NUMBERED_LABELS; do [[ " $RS_ANSWER_LABELS " == *" $n "* ]]; assert_eq 0 $? "$n: numbered implies answerable" || return 1; done
}
run_test "RS_ANSWER_LABELS / RS_NUMBERED_LABELS: auto-deny is answerable and numbered; permission is neither" t_answerable_and_numbered_lists

t_autodeny_lines_from_a_screen() {
    source "$LIB"
    rs_screen_text() { cat "$SCREEN"; }   # the driver's screen read, stubbed: a fixture file
    local out
    SCREEN="$FX1768/autodeny-dialog.txt" out=$(_rs_autodeny_lines 4242)
    assert_eq $'  the refusal: Bash — Destructive or Unwanted Action\n  the call: rm -rf build/' "$out" "the composed prompt: the refusal and the call"
    SCREEN="$FX1768/autodeny-turn.txt" out=$(_rs_autodeny_lines 4242)
    assert_eq "  the refusal: bash — Destructive or Unwanted Act…" "$out" "the real mid-turn indicator: the refusal as the terminal cut it, no call row"
    SCREEN="$REPO_ROOT/setup/tests/fixtures/cc348/permission-bash.txt" out=$(_rs_autodeny_lines 4242)
    assert_eq "" "$out" "a permission dialog: nothing"
    SCREEN=/dev/null; out=$(_rs_autodeny_lines 4242); local rc=$?
    assert_eq "0 " "$rc $out" "an empty screen: nothing, rc 0"
}
run_test "_rs_autodeny_lines: the refusal and the call from the screen; nothing for other screens; always rc 0" t_autodeny_lines_from_a_screen

t_structure() {
    bash -n "$LIB"; assert_eq 0 $? "bash -n passes"
    local n; n=$(wc -l < "$LIB" | tr -d ' ')
    [[ "$n" -le 400 ]]; assert_eq 0 $? "under the 400-line soft limit ($n lines)"
    assert_eq 1 "$(grep -c '^source .*remote-session-dialog-names-lib.sh' "$REPO_ROOT/setup/scripts/remote-session-dialog-lib.sh")" "the dialog lib sources it"
    n=$(wc -l < "$REPO_ROOT/setup/scripts/remote-session-dialog-lib.sh" | tr -d ' ')
    [[ "$n" -le 600 ]]; assert_eq 0 $? "the dialog lib is back under the 600-line split line ($n lines)"
}
run_test "structure: parses, small, sourced by the dialog lib, which is under 600 lines again" t_structure

suite_summary
