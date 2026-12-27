#!/usr/bin/env bash
# test-inotify-check.sh — setup/scripts/inotify-check.sh (CFG-1791): the user's inotify instances, and who holds them.
#
# 2026-12-26 19:04 on the Z8: fs.inotify.max_user_instances 128, 125 in use — mostly the pasta helpers of 62 running
# fleet-testbox containers — and new user .path units failed with "Too many open files". Every case runs against a
# fixture /proc (INOTIFY_PROC): <pid>/comm, <pid>/fd/<n> symlinks, sys/fs/inotify/max_user_instances.
source "$(dirname "$0")/test-helpers.sh"

CHK="$REPO_ROOT/setup/scripts/inotify-check.sh"

suite_header "inotify-check.sh (user inotify instances, CFG-1791)"

# _proc <max> <comm:count>… — a fixture /proc: one process per spec, <count> inotify fds plus one plain fd each
_proc() {
    P="$TEST_TMPDIR/proc"; rm -rf "$P"; mkdir -p "$P/sys/fs/inotify"; echo "$1" > "$P/sys/fs/inotify/max_user_instances"; shift
    local pid=100 spec c n i
    for spec in "$@"; do
        c="${spec%%:*}" n="${spec##*:}"; pid=$((pid + 1))
        mkdir -p "$P/$pid/fd"; echo "$c" > "$P/$pid/comm"
        for i in $(seq 1 "$n"); do ln -s 'anon_inode:inotify' "$P/$pid/fd/$((i + 10))"; done
        ln -s '/dev/null' "$P/$pid/fd/0"; ln -s 'anon_inode:[eventpoll]' "$P/$pid/fd/1"
    done
}
_chk() { CK_RC=0; CK_OUT=$(INOTIFY_PROC="$P" bash "$CHK" "$@" 2>"$TEST_TMPDIR/err") || CK_RC=$?; }

t_high_line() {
    _proc 10 pasta:3 pasta:2 systemd:2 node:1
    _chk
    assert_eq 0 "$CK_RC" "exit 0 (err $(cat "$TEST_TMPDIR/err"))"
    assert_eq 1 "$(printf '%s\n' "$CK_OUT" | grep -c .)" "exactly one line ($CK_OUT)"
    assert_contains "$CK_OUT" "INOTIFY: 8/10 user inotify instances (80%) — top: pasta (5), systemd (2), node (1)" \
        "at 80 % the line names used/max, the % and the holders by process, biggest first ($CK_OUT)"
}
run_test "at 80 %: one INOTIFY line with the top holders" t_high_line

t_quiet_below() {
    _proc 10 pasta:3 systemd:2 node:2
    _chk
    assert_eq 0 "$CK_RC" "exit 0"
    assert_eq "" "$CK_OUT" "7/10 (70 %): nothing printed"
    INOTIFY_PCT=70 _chk
    assert_contains "$CK_OUT" "INOTIFY: 7/10" "INOTIFY_PCT sets the threshold ($CK_OUT)"
}
run_test "below the threshold it prints nothing" t_quiet_below

t_top_three_only() {
    _proc 10 a:3 b:2 c:2 d:1
    _chk
    assert_contains "$CK_OUT" "top: a (3), b (2), c (2)" "the top 3 ($CK_OUT)"
    assert_not_contains "$CK_OUT" "d (1)" "only three"
}
run_test "the line names three holders at most" t_top_three_only

t_fail_silent() {
    _proc 10 pasta:9; rm -f "$P/sys/fs/inotify/max_user_instances"
    _chk
    assert_eq 0 "$CK_RC" "no max file: exit 0"
    assert_eq "" "$CK_OUT" "and nothing printed"
    P="$TEST_TMPDIR/nope"; _chk
    assert_eq 0 "$CK_RC" "no /proc at all: exit 0"
    assert_eq "" "$CK_OUT$(cat "$TEST_TMPDIR/err")" "nothing printed, no error"
}
run_test "fails silent: no max, no /proc" t_fail_silent

t_once_per_crossing() {
    _proc 100 pasta:80; local f="$TEST_TMPDIR/mark/inotify"
    _chk --once "$f"
    assert_contains "$CK_OUT" "INOTIFY: 80/100" "the first crossing is told ($CK_OUT)"
    _chk --once "$f"
    assert_eq "" "$CK_OUT" "the same level again: nothing"
    _proc 100 pasta:84; _chk --once "$f"
    assert_eq "" "$CK_OUT" "a rise under 5 points (80 → 84 %): nothing"
    _proc 100 pasta:85; _chk --once "$f"
    assert_contains "$CK_OUT" "INOTIFY: 85/100" "a rise of 5 points is told again ($CK_OUT)"
    _proc 100 pasta:20; _chk --once "$f"
    assert_eq "" "$CK_OUT" "below the threshold: nothing"
    assert_file_not_exists "$f" "and the mark is cleared"
    _proc 100 pasta:80; _chk --once "$f"
    assert_contains "$CK_OUT" "INOTIFY: 80/100" "a new crossing is told again"
}
run_test "--once: told once per crossing and per 5-point rise" t_once_per_crossing

t_real_proc_bounded() {
    local t0=$SECONDS; CK_RC=0; CK_OUT=$(INOTIFY_PCT=0 bash "$CHK" 2>&1) || CK_RC=$?
    echo "    measured on this machine: ${CK_OUT:-<nothing>} ($(( SECONDS - t0 )) s)"
    assert_eq 0 "$CK_RC" "the real /proc: exit 0"
    assert_eq 1 "$(( SECONDS - t0 < 15 ))" "and bounded in time"
}
run_test "the real /proc: exit 0, bounded" t_real_proc_bounded

suite_summary
