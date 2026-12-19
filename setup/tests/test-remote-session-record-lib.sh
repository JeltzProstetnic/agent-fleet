#!/usr/bin/env bash
# Tests for setup/scripts/remote-session-record-lib.sh (CFG-1593): a live session's last whole record is kept while its
# process lives, stands in while Claude Code has the file deleted or half-written, belongs only to the process it was
# kept for (start time), and is dropped once that process is gone. A fixture /proc pid (lib-remote-session-fixture.sh)
# and a temp RS_RECORD_CACHE; nothing here reads or touches a real session.
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/lib-remote-session-fixture.sh"
suite_header "remote-session-record-lib.sh — a live session's kept record (CFG-1593)"

REC_LIB="$REPO_ROOT/setup/scripts/remote-session-record-lib.sh"

# k_start <pid> <ticks> — the fixture /proc stat with field 22 (the process start time) set
k_start() { printf '%s (claude) S 1 %s%s\n' "$1" "$(printf '0 %.0s' {1..17})" "$2" > "$PROC/$1/stat"; }
k_setup() {
    a_setup
    K_PID=$(a_spawn claude /dev/pts/50 /tmp/proj claude); k_start "$K_PID" 777
    K_FILE="$CC/sessions/$K_PID.json"
    printf '{"pid":%s,"cwd":"/tmp/proj","status":"busy","kind":"interactive"}\n' "$K_PID" > "$K_FILE"
}

test_keep_and_stand_in() {
    k_setup; local whole; whole=$(cat "$K_FILE")
    assert_eq "$whole" "$(rs_record_text "$K_PID" "$K_FILE")" "a whole file is read as it is"
    rs_record_keep "$K_PID" "$whole"
    assert_eq "777" "$(head -1 "$RS_RECORD_CACHE/$K_PID.json")" "kept with the process start time"
    rm -f "$K_FILE"
    assert_eq "$whole" "$(rs_record_text "$K_PID" "$K_FILE")" "file gone → the kept record"
    head -c 20 <<< "$whole" > "$K_FILE"
    assert_eq "$whole" "$(rs_record_text "$K_PID" "$K_FILE")" "file half-written → the kept record"
    rs_record_current "$K_PID"; assert_eq 0 "$?" "rs_record_current accepts the session meanwhile"
    assert_contains " $(rs_live_claudes) " " $K_PID " "rs_live_claudes still lists it"
    a_teardown
}
run_test "a kept record stands in while the file is gone or half-written" test_keep_and_stand_in

test_reused_pid() {
    k_setup; rs_record_keep "$K_PID" "$(cat "$K_FILE")"; rm -f "$K_FILE"; k_start "$K_PID" 778
    rs_record_text "$K_PID" "$K_FILE" > /dev/null; assert_eq 1 "$?" "another start time → not this process's record"
    assert_eq "" "$(ls "$RS_RECORD_CACHE")" "the stale copy is removed"
    a_teardown
}
run_test "a reused pid (another start time) never inherits the kept record" test_reused_pid

test_dead_dropped() {
    k_setup; rs_record_keep "$K_PID" "$(cat "$K_FILE")"; rm -f "$K_FILE"
    kill "$K_PID"; wait "$K_PID" 2>/dev/null
    assert_eq "" "$(rs_record_pids)" "a dead pid is no candidate"
    assert_eq "" "$(ls "$RS_RECORD_CACHE")" "and its kept record is gone"
    assert_eq "" "$(rs_live_claudes)" "nor is it listed"
    a_teardown
}
run_test "the kept record goes with its process" test_dead_dropped

test_keep_writes_on_change_only() {
    k_setup; local m1 m2; rs_record_keep "$K_PID" "$(cat "$K_FILE")"
    m1=$(stat -c %Y.%i "$RS_RECORD_CACHE/$K_PID.json"); sleep 1.1; rs_record_keep "$K_PID" "$(cat "$K_FILE")"
    m2=$(stat -c %Y.%i "$RS_RECORD_CACHE/$K_PID.json")
    assert_eq "$m1" "$m2" "the same record again → not rewritten (measured $m1 / $m2)"
    a_teardown
}
run_test "keep writes only when the record changed" test_keep_writes_on_change_only

test_structure() {
    local n; n=$(wc -l < "$REC_LIB")
    assert_eq 1 "$(( n < 400 ))" "under 400 lines (measured $n)"
    bash -n "$REC_LIB"; assert_eq 0 "$?" "bash -n passes"
}
run_test "structure: small, syntax ok" test_structure

suite_summary
