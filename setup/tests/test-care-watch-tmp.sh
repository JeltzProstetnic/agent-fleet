#!/usr/bin/env bash
# Tests for the /tmp inode line of setup/scripts/care-watch.sh (CFG-1767): during an active shift the watch runs
# tmp-inode-check.sh --once with its mark in the care state dir, so the caretaker hears `TMP_INODES: …` once per
# crossing of the threshold (and per 5-point rise), never every poll; a missing or failing check adds nothing.
# Split from test-care-watch.sh (past the 1500-line split mark). Temp HOME, fixture /proc, a fixture TMP_ROOT.
source "$(dirname "$0")/test-helpers.sh"

WATCH="$REPO_ROOT/setup/scripts/care-watch.sh"

suite_header "care-watch.sh: the /tmp inode line (CFG-1767)"

setup_env() {
    export HOME="$TEST_TMPDIR/home"
    unset CARE_FILE CARE_STATE_DIR CARE_AFK_FILE CARE_LOG CARE_LIB CARE_ONCE CARE_TEST_HOLD CARE_ACCOUNT CARE_MODE_FILE \
          CARE_SCOPE CARE_NOW CARE_LEDGER_FILE CARE_TMP_CHECK TMP_INODES_PCT
    mkdir -p "$HOME/.claude/logs" "$HOME/.local/bin"
    export CARE_PROC="$TEST_TMPDIR/proc" CARE_CLAUDE_PID=1001 CARE_POLL=1
    export CARE_CC_DIR="$TEST_TMPDIR/cc" CARE_SIDECAR_DIR="$TEST_TMPDIR/sidecars"
    export CARE_STATUS_FILE="$TEST_TMPDIR/accounts/status.json"
    export CARE_LEDGER_DIR="$TEST_TMPDIR/cfg-agent-fleet" CARE_JOBS_DIR="$TEST_TMPDIR/jobs"
    mkdir -p "$CARE_PROC/1001" "$CARE_CC_DIR/sessions" "$CARE_SIDECAR_DIR"
    printf 'claude.exe\n' > "$CARE_PROC/1001/comm"
    printf 'claude\0--x\0' > "$CARE_PROC/1001/cmdline"
    printf '1001 (claude.exe) S 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 10010 0 0\n' > "$CARE_PROC/1001/stat"
    printf 'PWD=%s\0' "$TEST_TMPDIR/cfg-agent-fleet" > "$CARE_PROC/1001/environ"
    printf '{"pid":1001,"sessionId":"sess-own","cwd":"%s","procStart":"10010","status":"idle"}' "$TEST_TMPDIR/cfg-agent-fleet" \
        > "$CARE_CC_DIR/sessions/1001.json"
    export TMP_ROOT="$TEST_TMPDIR/root" INOTIFY_PROC="$TEST_TMPDIR/no-proc"; mkdir -p "$TMP_ROOT/pytest-of-x/a"; : > "$TMP_ROOT/pytest-of-x/a/f"
    printf 'active %s 1001 cfg-agent-fleet sess-own 75\n' "$(date +%s)" > "$HOME/.afd-care"
}
watch_once() { RC=0; OUT=$(CARE_ONCE=1 bash "$WATCH" 2>"$TEST_TMPDIR/err") || RC=$?; }
lines() { grep -c '^TMP_INODES: ' <<< "$1" || true; }

t_told_once_per_crossing() {
    setup_env
    export TMP_INODES_PCT=0
    watch_once
    assert_eq 0 "$RC" "the watch runs (err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq 1 "$(lines "$OUT")" "a high /tmp is one TMP_INODES line ($OUT)"
    assert_contains "$OUT" "$TMP_ROOT/pytest-of-x (2 files)" "naming the consumer"
    watch_once
    assert_eq 0 "$(lines "$OUT")" "the next poll at the same level says nothing ($OUT)"
    TMP_INODES_PCT=101 watch_once
    assert_eq 0 "$(lines "$OUT")" "below the threshold: nothing"
    watch_once
    assert_eq 1 "$(lines "$OUT")" "and a new crossing is told again ($OUT)"
    unset TMP_INODES_PCT
}
run_test "an active shift tells a high /tmp once per crossing, not every poll" t_told_once_per_crossing

t_quiet_and_fail_open() {
    setup_env
    TMP_INODES_PCT=101 watch_once
    assert_eq 0 "$(lines "$OUT")" "below the threshold the watch says nothing about /tmp ($OUT)"
    RC=0; OUT=$(TMP_INODES_PCT=0 CARE_TMP_CHECK="$TEST_TMPDIR/nope.sh" CARE_ONCE=1 bash "$WATCH" 2>&1) || RC=$?
    assert_eq 0 "$RC" "a missing check: the watch still runs (rc $RC)"
    assert_eq 0 "$(lines "$OUT")" "and says nothing about /tmp"
    assert_not_contains "$OUT" "nope.sh" "nor an error ($OUT)"
}
run_test "below the threshold, or with no check script, nothing (fails open)" t_quiet_and_fail_open

t_standby_silent() {
    setup_env
    printf 'armed %s 1001 cfg-agent-fleet sess-own 75\n' "$(date +%s)" > "$HOME/.afd-care"
    mkdir -p "$HOME/.afd-care.d"; : > "$HOME/.afd-care.d/start-at-afk"
    TMP_INODES_PCT=0 watch_once
    assert_eq 0 "$(lines "$OUT")" "standby (no shift yet): no /tmp line ($OUT)"
}
run_test "standby: no /tmp line before the shift starts" t_standby_silent

# CFG-1791: the same scan tells the INOTIFY line (inotify-check.sh --once, its mark in the care state dir)
t_inotify_once_per_crossing() {
    setup_env
    export INOTIFY_PROC="$TEST_TMPDIR/iproc"; mkdir -p "$INOTIFY_PROC/sys/fs/inotify" "$INOTIFY_PROC/77/fd"
    echo 10 > "$INOTIFY_PROC/sys/fs/inotify/max_user_instances"; echo pasta > "$INOTIFY_PROC/77/comm"
    local i; for i in $(seq 1 9); do ln -s 'anon_inode:inotify' "$INOTIFY_PROC/77/fd/$i"; done
    TMP_INODES_PCT=101 watch_once
    assert_eq 1 "$(grep -c '^INOTIFY: 9/10' <<< "$OUT" || true)" "a high inotify use is one INOTIFY line ($OUT)"
    TMP_INODES_PCT=101 watch_once
    assert_eq 0 "$(grep -c '^INOTIFY: ' <<< "$OUT" || true)" "the next poll at the same level says nothing ($OUT)"
    RC=0; OUT=$(TMP_INODES_PCT=101 CARE_INOTIFY_CHECK="$TEST_TMPDIR/nope.sh" CARE_ONCE=1 bash "$WATCH" 2>&1) || RC=$?
    assert_eq 0 "$RC" "a missing inotify check: the watch still runs (rc $RC)"
    assert_not_contains "$OUT" "nope.sh" "and says nothing about it ($OUT)"
    unset INOTIFY_PROC
}
run_test "CFG-1791: an active shift tells a high inotify use once per crossing" t_inotify_once_per_crossing

suite_summary
