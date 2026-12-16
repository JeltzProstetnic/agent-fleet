#!/usr/bin/env bash
# test-cc-contract.sh — cc-contract.sh (CFG-1542 S0): the strings contract against the anchor manifest, and the
# CFG-1196 switch diff between an installed and a candidate Claude Code binary. Fixture strings files only
# (setup/tests/fixtures/cc-contract/); no real binary is read.
source "$(dirname "$0")/test-helpers.sh"

CC="$REPO_ROOT/setup/scripts/cc-contract.sh"
FX="$REPO_ROOT/setup/tests/fixtures/cc-contract"
CONF="$REPO_ROOT/setup/config/cc-contract-anchors.conf"

# The anchor strings of a conf, one per line — parsed here independently of the script under test.
conf_strings() {
    grep -vE '^[[:space:]]*(#|$)' "$1" | while IFS= read -r line; do
        rest="${line#*[[:space:]]}"; rest="${rest#"${rest%%[![:space:]]*}"}"
        if [[ "$rest" == \"* ]]; then rest="${rest#\"}"; printf '%s\n' "${rest%%\"*}"
        else printf '%s\n' "${rest%%[[:space:]]*}"; fi
    done
}

# Runs the script; sets OUT (stdout+stderr) and RC.
run_cc() { RC=0; OUT=$(bash "$CC" "$@" 2>&1) || RC=$?; }

test_mini_all_present() {
    run_cc strings "$FX/mini-all.strings" --anchors "$FX/mini-anchors.conf"
    echo "    measured: rc=$RC, $(printf '%s\n' "$OUT" | grep '^CONTRACT_' | head -1)"
    assert_eq 0 "$RC" "all anchors present → exit 0"
    assert_contains "$OUT" "CONTRACT_OK 5 anchors"
    assert_not_contains "$OUT" "CONTRACT_MISSING"
}

test_real_conf_all_present() {
    local want s="$TEST_TMPDIR/all.strings"
    conf_strings "$CONF" > "$s"
    want=$(wc -l < "$s" | tr -d ' ')
    run_cc strings "$s" --anchors "$CONF"
    echo "    measured: rc=$RC, conf anchors=$want, $(printf '%s\n' "$OUT" | grep '^CONTRACT_' | head -1)"
    assert_eq 0 "$RC"
    assert_contains "$OUT" "CONTRACT_OK $want anchors"
}

test_default_anchors_is_the_real_conf() {
    local want s="$TEST_TMPDIR/all.strings"
    conf_strings "$CONF" > "$s"
    want=$(wc -l < "$s" | tr -d ' ')
    run_cc strings "$s"
    echo "    measured: rc=$RC, $(printf '%s\n' "$OUT" | grep '^CONTRACT_' | head -1)"
    assert_eq 0 "$RC"
    assert_contains "$OUT" "CONTRACT_OK $want anchors"
}

test_missing_account_dialog_switch() {
    local s="$TEST_TMPDIR/no-acct.strings"
    conf_strings "$CONF" | grep -vx 'CLAUDE_CODE_DISABLE_ACCOUNT_DIALOG' > "$s"
    run_cc strings "$s" --anchors "$CONF"
    echo "    measured: rc=$RC, missing lines=$(printf '%s\n' "$OUT" | grep -c '^CONTRACT_MISSING')"
    assert_eq 1 "$RC" "a missing anchor → exit 1"
    assert_contains "$OUT" "CONTRACT_MISSING switch CLAUDE_CODE_DISABLE_ACCOUNT_DIALOG — prevents the account dialog"
    assert_eq 1 "$(printf '%s\n' "$OUT" | grep -c '^CONTRACT_MISSING')" "exactly one anchor missing"
    assert_not_contains "$OUT" "CONTRACT_OK"
}

test_missing_phrase_and_unverified_mark() {
    local s="$TEST_TMPDIR/s.strings"
    grep -v 'clarify\|hasTrust' "$FX/mini-all.strings" > "$s"
    run_cc strings "$s" --anchors "$FX/mini-anchors.conf"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | grep '^CONTRACT_' | tr '\n' ';')"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "CONTRACT_MISSING phrase The user wants to clarify these questions. — slot chat wording"
    assert_contains "$OUT" "CONTRACT_MISSING config-key hasTrustDialogAccepted — folder trust pre-accepted (unverified)"
    assert_contains "$OUT" "2 of 5 anchors missing"
}

test_comments_and_blanks_parsed() {
    local s="$TEST_TMPDIR/s.strings" conf="$TEST_TMPDIR/a.conf"
    printf '\n# c\n   \n\t# tab comment\nswitch ABCDEF_GHIJ  why one\n\n' > "$conf"
    printf 'xx ABCDEF_GHIJ yy\n' > "$s"
    run_cc strings "$s" --anchors "$conf"
    echo "    measured: rc=$RC, $OUT"
    assert_eq 0 "$RC"
    assert_contains "$OUT" "CONTRACT_OK 1 anchors"
}

test_overlapping_anchors_on_one_line() {
    local s="$TEST_TMPDIR/s.strings" conf="$TEST_TMPDIR/a.conf"
    printf 'switch CLAUDE_CODE_DISABLE_FOO_BAR  long one\nswitch DISABLE_FOO  short one inside it\n' > "$conf"
    printf 'x=process.env.CLAUDE_CODE_DISABLE_FOO_BAR\n' > "$s"
    run_cc strings "$s" --anchors "$conf"
    echo "    measured: rc=$RC, $OUT"
    assert_eq 0 "$RC" "an anchor that is a substring of another on the same line still counts as present"
    assert_contains "$OUT" "CONTRACT_OK 2 anchors"
}

test_reads_a_real_binary() {
    local b="$TEST_TMPDIR/fake.bin"
    printf '\x7fELF\x00\x01\x02ab\x00CLAUDE_CODE_DISABLE_ACCOUNT_DIALOG\x00\x03PreToolUse\x00updatedInput\x01hasTrustDialogAccepted\x00\x00The user wants to clarify these questions.\x00xy\x00' > "$b"
    run_cc strings "$b" --anchors "$FX/mini-anchors.conf"
    echo "    measured: rc=$RC, $(printf '%s\n' "$OUT" | grep '^CONTRACT_' | head -1)"
    assert_eq 0 "$RC"
    assert_contains "$OUT" "CONTRACT_OK 5 anchors"
}

test_prefers_strings_tool_when_present() {
    local bin="$TEST_TMPDIR/bin" log="$TEST_TMPDIR/strings.log"
    mkdir -p "$bin"
    printf '#!/usr/bin/env bash\necho "$*" >> %q\nexec cat "${@: -1}"\n' "$log" > "$bin/strings"
    chmod +x "$bin/strings"
    RC=0; OUT=$(PATH="$bin:$PATH" bash "$CC" strings "$FX/mini-all.strings" --anchors "$FX/mini-anchors.conf" 2>&1) || RC=$?
    echo "    measured: rc=$RC, strings called with: $(cat "$log" 2>/dev/null)"
    assert_eq 0 "$RC"
    assert_file_contains "$log" "-n 6"
}

test_missing_binary_exit_2() {
    run_cc strings "$TEST_TMPDIR/nope/claude.exe" --anchors "$FX/mini-anchors.conf"
    echo "    measured: rc=$RC, $OUT"
    assert_eq 2 "$RC"
    assert_contains "$OUT" "$TEST_TMPDIR/nope/claude.exe"
    assert_contains "$OUT" "not found"
    assert_not_contains "$OUT" "CONTRACT_"
}

test_missing_anchors_file_exit_2() {
    run_cc strings "$FX/mini-all.strings" --anchors "$TEST_TMPDIR/none.conf"
    echo "    measured: rc=$RC, $OUT"
    assert_eq 2 "$RC"
    assert_contains "$OUT" "$TEST_TMPDIR/none.conf"
}

test_malformed_conf_exit_2() {
    local conf="$TEST_TMPDIR/bad.conf"
    printf 'switch GOOD_SWITCH  fine\nwidget SOME_THING  bad kind\n' > "$conf"
    run_cc strings "$FX/mini-all.strings" --anchors "$conf"
    echo "    measured: rc=$RC, $OUT"
    assert_eq 2 "$RC" "unknown kind → exit 2"
    assert_contains "$OUT" "line 2"
    printf 'switch SHORT  under six characters\n' > "$conf"
    run_cc strings "$FX/mini-all.strings" --anchors "$conf"
    echo "    measured: rc=$RC, $OUT"
    assert_eq 2 "$RC" "anchor under 6 chars → exit 2"
    assert_contains "$OUT" "SHORT"
    printf 'phrase "never closed  why\n' > "$conf"
    run_cc strings "$FX/mini-all.strings" --anchors "$conf"
    assert_eq 2 "$RC" "unclosed quote → exit 2"
}

test_diff_new_and_gone() {
    run_cc diff "$FX/installed.strings" "$FX/candidate.strings"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';')"
    assert_eq 0 "$RC" "diff informs, never fails"
    assert_contains "$OUT" "NEW_SWITCH CLAUDE_CODE_DISABLE_MCP_TASKS"
    assert_contains "$OUT" "NEW_SWITCH CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS"
    assert_contains "$OUT" "NEW_SWITCH disableRemoteControl"
    assert_contains "$OUT" "GONE_SWITCH ENABLE_OLD_THING"
    assert_eq 3 "$(printf '%s\n' "$OUT" | grep -c '^NEW_SWITCH')" "three new"
    assert_eq 1 "$(printf '%s\n' "$OUT" | grep -c '^GONE_SWITCH')" "one gone"
    assert_not_contains "$OUT" "SWITCH DISABLE_MCP_TASKS" "a DISABLE_ inside CLAUDE_CODE_DISABLE_ is not a second name"
    assert_not_contains "$OUT" "SWITCH CLAUDE_CODE_DISABLE_ACCOUNT_DIALOG" "names in both are not listed"
    assert_not_contains "$OUT" "CLAUDE_CODE_TEAM_MODE" "not switch-shaped"
    assert_contains "$OUT" "DIFF installed=7 candidate=9 new=3 gone=1"
}

# 2.1.348 packs strings back to back (`nsions_are_1disableAllHooksInChec`): names glued to their neighbours must
# still be found, and a name present in the other binary is never GONE (host run 2026-12-16: 155 false GONE).
test_diff_glued_names() {
    run_cc diff "$FX/glued-installed.strings" "$FX/glued-candidate.strings"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';')"
    assert_eq 0 "$RC"
    assert_eq 0 "$(printf '%s\n' "$OUT" | grep -c '^GONE_SWITCH')" "no false GONE for glued names"
    assert_contains "$OUT" "NEW_SWITCH disableNewThing"
    assert_not_contains "$OUT" "NEW_SWITCH CLAUDE_CODE_DISABLE_QUX"
    assert_not_contains "$OUT" "disableFooBarxyz" "a known name glued on the right to lower-case text is that name, not a NEW"
    run_cc diff "$FX/glued-candidate.strings" "$FX/glued-installed.strings"
    echo "    measured (reversed): rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';')"
    assert_contains "$OUT" "GONE_SWITCH disableNewThing"
    assert_not_contains "$OUT" "GONE_SWITCH CLAUDE_CODE_DISABLE_QUX"
    assert_not_contains "$OUT" "disableFooBarxyz" "a known name glued on the right to lower-case text is that name, not a GONE"
    assert_not_contains "$OUT" "NEW_SWITCH"
}

test_phrase_info_never_fails() {
    local s="$TEST_TMPDIR/s.strings" conf="$TEST_TMPDIR/a.conf"
    printf 'switch ABCDEF_GHIJ  gate one\nphrase-info "Chat about this wording"  documents a retired dialog\n' > "$conf"
    printf 'xx ABCDEF_GHIJ yy\n' > "$s"
    run_cc strings "$s" --anchors "$conf"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';')"
    assert_eq 0 "$RC" "a missing phrase-info never fails the contract"
    assert_contains "$OUT" "CONTRACT_INFO_MISSING phrase-info Chat about this wording — documents a retired dialog"
    assert_contains "$OUT" "CONTRACT_OK 2 anchors"
    assert_not_contains "$OUT" "CONTRACT_MISSING"
    printf 'xx ABCDEF_GHIJ yy Chat about this wording\n' > "$s"
    run_cc strings "$s" --anchors "$conf"
    echo "    measured (present): rc=$RC; $OUT"
    assert_eq 0 "$RC"
    assert_not_contains "$OUT" "CONTRACT_INFO_MISSING"
    printf 'xx Chat about this wording\n' > "$s"
    run_cc strings "$s" --anchors "$conf"
    echo "    measured (gate missing): rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';')"
    assert_eq 1 "$RC" "a gating anchor still fails beside a phrase-info"
    assert_contains "$OUT" "CONTRACT_FAIL 1 of 2 anchors missing"
}

test_real_conf_chat_phrases_are_info_only() {
    local s="$TEST_TMPDIR/s.strings"
    conf_strings "$CONF" | grep -vE 'clarify these questions|reformulate the questions|what they would like to clarify|No answer provided' > "$s"
    run_cc strings "$s" --anchors "$CONF"
    echo "    measured: rc=$RC, info-missing=$(printf '%s\n' "$OUT" | grep -c '^CONTRACT_INFO_MISSING')"
    assert_eq 0 "$RC" "the four Chat-about phrases never gate an update"
    assert_eq 4 "$(printf '%s\n' "$OUT" | grep -c '^CONTRACT_INFO_MISSING phrase-info')"
    assert_file_not_contains "$CONF" "^switch DISABLE_AUTO_MIGRATE_TO_NATIVE"
}

test_diff_identical() {
    run_cc diff "$FX/installed.strings" "$FX/installed.strings"
    echo "    measured: rc=$RC; $OUT"
    assert_eq 0 "$RC"
    assert_contains "$OUT" "DIFF installed=7 candidate=7 new=0 gone=0"
    assert_not_contains "$OUT" "NEW_SWITCH"
}

test_diff_missing_file_exit_2() {
    run_cc diff "$FX/installed.strings" "$TEST_TMPDIR/gone.bin"
    echo "    measured: rc=$RC; $OUT"
    assert_eq 2 "$RC"
    assert_contains "$OUT" "$TEST_TMPDIR/gone.bin"
}

test_usage_exit_2() {
    run_cc
    assert_eq 2 "$RC" "no verb → exit 2"
    run_cc bogus x
    assert_eq 2 "$RC" "unknown verb → exit 2"
    run_cc diff "$FX/installed.strings"
    assert_eq 2 "$RC" "diff needs two files"
    echo "    measured: last rc=$RC"
}

suite_header "cc-contract.sh (CFG-1542 S0)"
run_test "strings: mini conf, every anchor present → CONTRACT_OK, exit 0" test_mini_all_present
run_test "strings: the real anchor conf parses and passes when every anchor is present" test_real_conf_all_present
run_test "strings: default --anchors is setup/config/cc-contract-anchors.conf" test_default_anchors_is_the_real_conf
run_test "strings: lacking CLAUDE_CODE_DISABLE_ACCOUNT_DIALOG → exit 1 naming it" test_missing_account_dialog_switch
run_test "strings: a missing phrase and an unverified anchor are named, count printed" test_missing_phrase_and_unverified_mark
run_test "strings: comments, indented comments and blank lines are skipped" test_comments_and_blanks_parsed
run_test "strings: overlapping anchors on one line both count" test_overlapping_anchors_on_one_line
run_test "strings: reads a binary (NUL-separated runs)" test_reads_a_real_binary
run_test "strings: uses strings -n 6 when the tool exists" test_prefers_strings_tool_when_present
run_test "strings: missing binary path → clear error, exit 2" test_missing_binary_exit_2
run_test "strings: missing anchors file → exit 2" test_missing_anchors_file_exit_2
run_test "strings: malformed conf lines → exit 2 naming the line" test_malformed_conf_exit_2
run_test "diff: NEW_SWITCH / GONE_SWITCH and measured counts (CFG-1196)" test_diff_new_and_gone
run_test "diff: identical inputs → nothing new, nothing gone" test_diff_identical
run_test "diff: names glued to neighbours (2.1.348 packing) → no false GONE" test_diff_glued_names
run_test "strings: phrase-info is reported, never fails the contract" test_phrase_info_never_fails
run_test "strings: real conf — Chat-about phrases are info only, dead migrate key dropped" test_real_conf_chat_phrases_are_info_only
run_test "diff: missing file → exit 2" test_diff_missing_file_exit_2
run_test "usage errors → exit 2" test_usage_exit_2
suite_summary
