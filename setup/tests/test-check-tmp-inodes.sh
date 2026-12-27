#!/usr/bin/env bash
# Tests for global/hooks/checks/32-tmp-inodes.sh (CFG-1767): SessionStart surfaces the TMP_INODES line of
# setup/scripts/tmp-inode-check.sh in WARNINGS, and fails open (a missing or broken script adds nothing, never an
# error). A fixture root (TMP_ROOT), never the real /tmp; the threshold forces the branch.
source "$(dirname "$0")/test-helpers.sh"

CHECK="$REPO_ROOT/global/hooks/checks/32-tmp-inodes.sh"

suite_header "check 32: /tmp inodes (CFG-1767)"

_run() {   # source the module as config-check.sh does; prints WARNINGS
    WARNINGS=""
    # shellcheck disable=SC1090
    source "$CHECK"
    printf '%s' "$WARNINGS"
}
_root() { export TMP_ROOT="$TEST_TMPDIR/root" INOTIFY_PROC="$TEST_TMPDIR/no-proc"; mkdir -p "$TMP_ROOT/pytest-of-x/a"; : > "$TMP_ROOT/pytest-of-x/a/f"; }

t_high_is_surfaced() {
    _root; CONFIG_REPO="$REPO_ROOT"; PROJECT_DIR="$TEST_TMPDIR/proj"
    local w; w=$(TMP_INODES_PCT=0 _run)
    assert_contains "$w" "TMP_INODES: " "a high reading reaches WARNINGS ($w)"
    assert_contains "$w" "$TMP_ROOT/pytest-of-x (2 files)" "naming the consumer"
    unset TMP_ROOT
}
run_test "at or above the threshold: the TMP_INODES line is in WARNINGS" t_high_is_surfaced

t_quiet_adds_nothing() {
    _root; CONFIG_REPO="$REPO_ROOT"
    assert_eq "" "$(TMP_INODES_PCT=101 _run)" "below the threshold: WARNINGS unchanged"
    unset TMP_ROOT
}
run_test "below the threshold: nothing" t_quiet_adds_nothing

t_missing_script_fails_open() {
    _root; CONFIG_REPO="$TEST_TMPDIR/no-repo"
    local rc=0 w; w=$(TMP_INODES_PCT=0 _run) || rc=$?
    assert_eq 0 "$rc" "a missing script: the module returns 0"
    assert_eq "" "$w" "and adds nothing"
    unset TMP_ROOT
}
run_test "no script (no repo): fails open, adds nothing" t_missing_script_fails_open

t_hung_script_is_bounded() {
    _root; CONFIG_REPO="$TEST_TMPDIR/repo"; mkdir -p "$CONFIG_REPO/setup/scripts"
    printf '#!/usr/bin/env bash\nsleep 30\n' > "$CONFIG_REPO/setup/scripts/tmp-inode-check.sh"
    local t0=$SECONDS w; w=$(TMP_INODES_CHECK_TIMEOUT=1 _run)
    assert_eq 1 "$(( SECONDS - t0 < 10 ))" "a hung script is cut (took $(( SECONDS - t0 )) s)"
    assert_eq "" "$w" "and adds nothing"
    unset TMP_ROOT
}
run_test "a hung script is cut by TMP_INODES_CHECK_TIMEOUT and adds nothing" t_hung_script_is_bounded

# CFG-1791: the same module surfaces the INOTIFY line of setup/scripts/inotify-check.sh (a fixture /proc)
_proc() {   # <max> <n inotify fds of one pasta>
    export INOTIFY_PROC="$TEST_TMPDIR/proc"; mkdir -p "$INOTIFY_PROC/sys/fs/inotify" "$INOTIFY_PROC/4242/fd"
    echo "$1" > "$INOTIFY_PROC/sys/fs/inotify/max_user_instances"; echo pasta > "$INOTIFY_PROC/4242/comm"
    local i; for i in $(seq 1 "$2"); do ln -s 'anon_inode:inotify' "$INOTIFY_PROC/4242/fd/$i"; done
}
t_inotify_surfaced() {
    _root; _proc 10 9; CONFIG_REPO="$REPO_ROOT"
    local w; w=$(TMP_INODES_PCT=101 _run)
    assert_contains "$w" "INOTIFY: 9/10 user inotify instances (90%) — top: pasta (9)" "a high inotify use reaches WARNINGS ($w)"
    assert_not_contains "$w" "TMP_INODES" "alone when /tmp is fine"
    unset TMP_ROOT INOTIFY_PROC
}
run_test "CFG-1791: at 80 % inotify instances the INOTIFY line is in WARNINGS" t_inotify_surfaced

t_inotify_quiet() {
    _root; _proc 10 2; CONFIG_REPO="$REPO_ROOT"
    assert_eq "" "$(TMP_INODES_PCT=101 _run)" "below 80 %: WARNINGS unchanged"
    unset TMP_ROOT INOTIFY_PROC
}
run_test "CFG-1791: below 80 % inotify instances: nothing" t_inotify_quiet

suite_summary
