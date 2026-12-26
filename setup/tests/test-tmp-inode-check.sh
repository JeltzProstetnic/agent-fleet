#!/usr/bin/env bash
# test-tmp-inode-check.sh — setup/scripts/tmp-inode-check.sh (CFG-1767): /tmp inode use and its top consumers.
#
# 2026-12-25 on the Z8: /tmp, a tmpfs of 1,048,576 inodes, hit 100 % twice (~788k inodes pytest basetemps, ~117k
# finished boxes' clones) and every session's temp writes failed. Every case runs against a fixture root (TMP_ROOT),
# never the real /tmp; the threshold (TMP_INODES_PCT) is set to force the high or the quiet branch, since a fixture
# dir shares its filesystem's real use.
source "$(dirname "$0")/test-helpers.sh"

CHK="$REPO_ROOT/setup/scripts/tmp-inode-check.sh"

suite_header "tmp-inode-check.sh (/tmp inode use, CFG-1767)"

# _root — a fixture /tmp: big/ 40 files, mid/ 12 files in a subdir, small/ 4, tiny/ 1, 2 top-level files
_root() {
    R="$TEST_TMPDIR/root"; local i
    mkdir -p "$R/big" "$R/mid/a/b" "$R/small" "$R/tiny"
    for i in $(seq 1 40); do : > "$R/big/f$i"; done
    for i in $(seq 1 12); do : > "$R/mid/a/b/f$i"; done
    for i in 1 2 3 4; do : > "$R/small/f$i"; done
    : > "$R/tiny/f1"; : > "$R/loose1"; : > "$R/loose2"
}
_chk() { CK_RC=0; CK_OUT=$(TMP_ROOT="$R" bash "$CHK" "$@" 2>"$TEST_TMPDIR/err") || CK_RC=$?; }

t_pct_matches_df() {
    _root
    _chk --pct
    local want; want=$(df -iP "$R" | awk 'NR==2 { sub(/%/, "", $5); print $5 }')
    assert_eq "$want" "$CK_OUT" "--pct prints df's inode use of the root's filesystem (df: $want, got: $CK_OUT)"
    assert_eq 0 "$CK_RC" "exit 0"
}
run_test "--pct is the filesystem's inode use, as df -i measures it" t_pct_matches_df

t_quiet_below_threshold() {
    _root
    TMP_INODES_PCT=101 _chk
    assert_eq 0 "$CK_RC" "exit 0 (rc $CK_RC)"
    assert_eq "" "$CK_OUT" "below the threshold: nothing printed"
}
run_test "below the threshold it prints nothing" t_quiet_below_threshold

t_high_names_top_three() {
    _root
    TMP_INODES_PCT=0 _chk
    local pct; pct=$(TMP_ROOT="$R" bash "$CHK" --pct)
    assert_eq 0 "$CK_RC" "exit 0 (rc $CK_RC; err $(cat "$TEST_TMPDIR/err"))"
    assert_eq 1 "$(printf '%s\n' "$CK_OUT" | grep -c .)" "exactly one line ($CK_OUT)"
    assert_contains "$CK_OUT" "TMP_INODES: $pct% — top: $R/big (40 files), $R/mid (14 files), $R/small (4 files)" \
        "the line names the measured % and the top 3 by inode count, biggest first ($CK_OUT)"
    assert_not_contains "$CK_OUT" "$R/tiny" "and only three"
    assert_contains "$CK_OUT" "--basetemp" "and says where big pytest runs belong"
}
run_test "at or above the threshold: one TMP_INODES line naming the top 3 consumers" t_high_names_top_three

t_top_level_files_grouped() {
    _root
    local i; for i in $(seq 1 60); do : > "$R/loose-x$i"; done
    TMP_INODES_PCT=0 _chk
    assert_contains "$CK_OUT" "top: $R (62 top-level files), $R/big (40 files)" "loose files directly in the root count as one consumer ($CK_OUT)"
}
run_test "files directly in the root are counted together as one consumer" t_top_level_files_grouped

t_scan_is_bounded() {
    _root
    local bin="$TEST_TMPDIR/bin"; mkdir -p "$bin"
    printf '#!/usr/bin/env bash\nsleep 30\n' > "$bin/find"; chmod +x "$bin/find"
    local t0=$SECONDS
    CK_RC=0; CK_OUT=$(PATH="$bin:$PATH" TMP_ROOT="$R" TMP_INODES_PCT=0 TMP_INODES_TIMEOUT=1 bash "$CHK" 2>/dev/null) || CK_RC=$?
    assert_eq 1 "$(( SECONDS - t0 < 10 ))" "a hung scan is cut at the timeout (took $(( SECONDS - t0 )) s)"
    assert_eq 0 "$CK_RC" "exit 0"
    assert_contains "$CK_OUT" "TMP_INODES:" "the line still comes"
    assert_contains "$CK_OUT" "scan cut at 1 s" "and says the scan was cut ($CK_OUT)"
}
run_test "the consumer scan is bounded by TMP_INODES_TIMEOUT and says so when cut" t_scan_is_bounded

t_fails_open() {
    R="$TEST_TMPDIR/does-not-exist"
    TMP_INODES_PCT=0 _chk
    assert_eq 0 "$CK_RC" "a missing root: exit 0 (rc $CK_RC)"
    assert_eq "" "$CK_OUT" "and nothing printed"
}
run_test "a missing root fails open: exit 0, nothing printed" t_fails_open

t_once_per_level() {
    _root
    local st="$TEST_TMPDIR/state/told"
    TMP_INODES_PCT=0 _chk --once "$st"
    assert_contains "$CK_OUT" "TMP_INODES:" "--once: the first high reading is told"
    TMP_INODES_PCT=0 _chk --once "$st"
    assert_eq "" "$CK_OUT" "the same level again is not"
    printf '%s\n' "$(( $(TMP_ROOT="$R" bash "$CHK" --pct) - 5 ))" > "$st"
    TMP_INODES_PCT=0 _chk --once "$st"
    assert_contains "$CK_OUT" "TMP_INODES:" "a rise of 5 points or more since the last told is told again"
    TMP_INODES_PCT=101 _chk --once "$st"
    assert_eq "" "$CK_OUT" "below the threshold: nothing"
    assert_file_not_exists "$st" "and the mark is cleared, so the next crossing is told"
}
run_test "--once <file>: told once per crossing and again per 5-point rise" t_once_per_level

suite_summary
