#!/usr/bin/env bash
# Tests for setup/scripts/care-self-arm.sh (CFG-1634 slice 2 A0, closes CFG-1643): fleet-care arms care by itself at
# its own start when no LIVE caretaker holds the machine's shift — the owner Q-1634-Z8FC (2026-12-22): "fleet-care arms
# care at its own start when no live caretaker exists". Run by fleet-care.sh at fleet-care's first SessionStart with
# CARE_CLAUDE_PID = fleet-care's claude pid, so the owner written is the pid a typed `care` in that session would record.
#   no care file, or one that is off     → a fresh arming at the machine's default (CARE_ARMED, as a bare `care`)
#   a shift whose owner is dead          → taken over unchanged: state, epoch, threshold, scope kept (CARE_TAKEOVER)
#   a shift whose owner lives (anyone)   → byte-identical, nothing printed
#   this pid already the owner           → nothing
# Every case runs in a temp HOME with every CARE_* path, a fixture /proc (CARE_PROC), a fixed claude pid
# (CARE_CLAUDE_PID) and a record dir: the real ~/.afd-care, ~/.afd-care.d and afk.log are never read or written.
source "$(dirname "$0")/test-helpers.sh"

CMD="$REPO_ROOT/setup/scripts/care-self-arm.sh"
REPO_LIB="$REPO_ROOT/global/hooks/lib-care.sh"

suite_header "care-self-arm.sh — fleet-care arms care at its own start (CFG-1634 A0)"

mkproj() { local d="$TEST_TMPDIR/$1"; mkdir -p "$d"; git -C "$d" init -q; echo "$d"; }

setup_env() {
    export HOME="$TEST_TMPDIR/home"
    mkdir -p "$HOME/.claude/logs" "$TEST_TMPDIR/state"
    export CARE_FILE="$TEST_TMPDIR/state/care" CARE_STATE_DIR="$TEST_TMPDIR/state/care.d"
    export CARE_AFK_FILE="$TEST_TMPDIR/state/afk" CARE_LOG="$TEST_TMPDIR/state/afk.log"
    export CARE_LIB="$REPO_LIB" CARE_DEFAULT_FILE="$TEST_TMPDIR/state/no-default-file"
    export CARE_CARETAKERS="cfg-agent-fleet fleet-care"
    unset CARE_LOCK_WAIT CARE_FLOCK AFD_PROJECT_ROOTS CARE_DEFAULT_THRESHOLD   # a machine overlay may set another default
    export CARE_PROC="$TEST_TMPDIR/proc"
    mkdir -p "$CARE_PROC/1001" "$CARE_PROC/2002"     # 1001 = fleet-care's claude, 2002 = another live claude
    printf '/x/bin/claude\0' > "$CARE_PROC/1001/cmdline"; printf '/x/bin/claude\0' > "$CARE_PROC/2002/cmdline"
    export CLAUDE_CONFIG_DIR="$TEST_TMPDIR/ccfg"
    mkdir -p "$CLAUDE_CONFIG_DIR/sessions"
    PROJ=$(mkproj fleet-care)
    record 1001 sess-fc "$PROJ"
}

# record <pid> <session id> <cwd> [procStart] — a Claude Code session record in CLAUDE_CONFIG_DIR
record() {
    printf '{"pid":%s,"sessionId":"%s","cwd":"%s","startedAt":1,"procStart":"%s","kind":"interactive"}\n' \
        "$1" "$2" "$3" "${4:-}" > "$CLAUDE_CONFIG_DIR/sessions/$1.json"
}

# run_cmd [args…] — care-self-arm.sh as fleet-care.sh runs it (the owner pid is its argument); RC, OUT (stdout), ERR (stderr)
run_cmd() {
    RC=0
    OUT=$(cd "$TEST_TMPDIR" && env -u CARE_CLAUDE_PID bash "$CMD" "$@" 2> "$TEST_TMPDIR/err") || RC=$?
    ERR=$(cat "$TEST_TMPDIR/err")
}

field() { awk -v n="$1" '{ print $n }' "$CARE_FILE" 2>/dev/null; }
nfields() { awk '{ print NF }' "$CARE_FILE" 2>/dev/null; }
set_state() { printf '%s\n' "$*" > "$CARE_FILE"; }
care_log_line() { grep 'care-self-arm' "$CARE_LOG" 2>/dev/null | tail -1; }

# ── a fresh arming ─────────────────────────────────────────────────────────────────
test_none_arms_default() {
    setup_env
    run_cmd 1001
    assert_eq "0" "$RC" "exits 0 (measured $RC; err: $ERR)"
    assert_eq "armed" "$(field 1)" "no care file: it arms (file: $(cat "$CARE_FILE" 2>/dev/null))"
    assert_eq "1001" "$(field 3)" "owned by fleet-care's claude pid — what a typed care there would record (file: $(cat "$CARE_FILE" 2>/dev/null))"
    assert_eq "fleet-care" "$(field 4)" "named by the record's cwd project (file: $(cat "$CARE_FILE" 2>/dev/null))"
    assert_eq "sess-fc" "$(field 5)" "with the session id from its record (file: $(cat "$CARE_FILE" 2>/dev/null))"
    assert_eq "75" "$(field 6)" "at the default threshold with no default file and no machine default (file: $(cat "$CARE_FILE" 2>/dev/null))"
    assert_eq "6" "$(nfields)" "no scope: every live session (file: $(cat "$CARE_FILE" 2>/dev/null))"
    assert_eq 1 "$(printf '%s\n' "$OUT" | grep -c .)" "exactly one line on stdout (out: $OUT)"
    assert_contains "$OUT" "CARE_ARMED: this session (fleet-care, pid 1001) is the caretaker" "the lib's own CARE_ARMED line, as a typed care prints it (out: $OUT)"
    assert_contains "$OUT" "self-armed at fleet-care's start" "and says fleet-care armed it itself (out: $OUT)"
    assert_contains "$OUT" "no caretaking was on" "and why (out: $OUT)"
    assert_not_contains "$OUT" "WARNING" "fleet-care is an intended caretaker: no warning"
    local l; l=$(care_log_line)
    assert_contains "$l" "care-self-arm by=fleet-care project=fleet-care pid=1001 why=none result=armed" "one care-log line: who, why, result (log: $(cat "$CARE_LOG" 2>/dev/null))"
    assert_file_contains "$CARE_LOG" "care-armed by=hook project=fleet-care pid=1001 threshold=75" "the lib's own care-armed line is there too"
}
run_test "no care file: a fresh arming owned by fleet-care's pid, default threshold, every session" test_none_arms_default

test_default_threshold_rules() {
    setup_env
    echo 60 > "$CARE_DEFAULT_FILE"            # AFOS Settings (~/.afd-care-default) wins
    CARE_DEFAULT_THRESHOLD=55 run_cmd 1001
    assert_eq "60" "$(field 6)" "the AFOS default file decides the threshold (file: $(cat "$CARE_FILE" 2>/dev/null))"
    rm -f "$CARE_FILE" "$CARE_DEFAULT_FILE"
    CARE_DEFAULT_THRESHOLD=55 run_cmd 1001
    assert_eq "55" "$(field 6)" "else the machine's CARE_DEFAULT_THRESHOLD (file: $(cat "$CARE_FILE" 2>/dev/null))"
}
run_test "a fresh arming uses the bare-care default rules: the AFOS default file, else the machine default" test_default_threshold_rules

test_off_file_arms() {
    setup_env
    set_state "off 1 2 3 4 5"                 # a care file that holds no armed or active shift = off
    run_cmd 1001
    assert_eq "0" "$RC" "exits 0 (err: $ERR)"
    assert_eq "armed 1001" "$(field 1) $(field 3)" "a shift that is off: a fresh arming (file: $(cat "$CARE_FILE" 2>/dev/null))"
    assert_contains "$OUT" "CARE_ARMED:" "the CARE_ARMED line (out: $OUT)"
    assert_contains "$(care_log_line)" "why=off result=armed" "logged as off (log: $(care_log_line))"
}
run_test "a care file that is off: a fresh arming" test_off_file_arms

test_no_record_uses_cwd() {
    setup_env
    rm -f "$CLAUDE_CONFIG_DIR/sessions/1001.json"   # the hook ran before Claude Code wrote the record
    run_cmd 1001 "$PROJ"
    assert_eq "armed" "$(field 1)" "arms without a record (file: $(cat "$CARE_FILE" 2>/dev/null))"
    assert_eq "fleet-care" "$(field 4)" "the project from the cwd argument (file: $(cat "$CARE_FILE" 2>/dev/null))"
    assert_eq "-" "$(field 5)" "session id unknown: - (the pid decides ownership) (file: $(cat "$CARE_FILE" 2>/dev/null))"
    assert_eq "1001" "$(field 3)" "owner still the pid"
}
run_test "no session record yet: arms with sid -, the project from the cwd argument" test_no_record_uses_cwd

test_stale_record_ignored() {
    setup_env
    local st="S" i; for (( i = 0; i < 18; i++ )); do st="$st 0"; done; st="$st 555"   # field 22 (start time) = 555
    echo "1001 (claude) $st" > "$CARE_PROC/1001/stat"
    record 1001 sess-old "$PROJ" 444                 # an earlier process's record: another start time
    run_cmd 1001 "$PROJ"
    assert_eq "-" "$(field 5)" "a record whose procStart is not this pid's start time is ignored (file: $(cat "$CARE_FILE" 2>/dev/null))"
    record 1001 sess-new "$PROJ" 555
    rm -f "$CARE_FILE"; run_cmd 1001 "$PROJ"
    assert_eq "sess-new" "$(field 5)" "the current process's record counts (file: $(cat "$CARE_FILE" 2>/dev/null))"
}
run_test "a stale session record (another start time) is ignored, as care.sh ignores it" test_stale_record_ignored

# ── a dead owner: takeover, unchanged ──────────────────────────────────────────────
test_dead_owner_takeover() {
    setup_env
    set_state "active 1700000000 999999 cfg-agent-fleet sid-old 80 alpha bravo"   # pid 999999 is not in the fixture /proc
    mkdir -p "$CARE_STATE_DIR"; echo "1 120 4242" > "$CARE_STATE_DIR/beat"; touch "$CARE_STATE_DIR/seen-ctx-alpha"
    run_cmd 1001
    assert_eq "0" "$RC" "exits 0 (err: $ERR)"
    assert_eq "active 1700000000 1001 fleet-care sess-fc 80 alpha bravo" "$(cat "$CARE_FILE")" "the dead owner's shift is taken over unchanged: state, epoch, threshold and scope kept, owner = fleet-care"
    assert_contains "$OUT" "CARE_TAKEOVER: this session (fleet-care, pid 1001) holds the running shift from cfg-agent-fleet (pid 999999)" "the lib's CARE_TAKEOVER line (out: $OUT)"
    assert_contains "$OUT" "self-armed at fleet-care's start" "with the self-arm note (out: $OUT)"
    assert_contains "$OUT" "cfg-agent-fleet (pid 999999) is gone" "naming the dead caretaker (out: $OUT)"
    assert_eq 1 "$(printf '%s\n' "$OUT" | grep -c .)" "one line (out: $OUT)"
    assert_file_not_exists "$CARE_STATE_DIR/beat" "the old watch's heartbeat goes (as takeover does)"
    assert_file_exists "$CARE_STATE_DIR/seen-ctx-alpha" "its dedupe marks stay: no alert repeats"
    assert_contains "$(care_log_line)" "why=dead-owner result=takeover from=cfg-agent-fleet/999999" "logged as a takeover from the dead owner (log: $(care_log_line))"
    assert_file_contains "$CARE_LOG" "care-takeover by=hook project=fleet-care pid=1001 from=cfg-agent-fleet/999999 state=active" "the lib's own takeover line"
}
run_test "a dead owner's active shift (the CFG-1643 reboot case): taken over, scope and threshold kept" test_dead_owner_takeover

test_dead_owner_armed_stays_armed() {
    setup_env
    set_state "armed 1700000000 999999 cfg-agent-fleet sid-old 65"
    run_cmd 1001
    assert_eq "armed 1700000000 1001 fleet-care sess-fc 65" "$(cat "$CARE_FILE")" "an armed shift stays armed (the watch starts it), owner = fleet-care"
    assert_contains "$OUT" "CARE_TAKEOVER:" "reported as a takeover (out: $OUT)"
}
run_test "a dead owner's armed shift: taken over, still armed" test_dead_owner_armed_stays_armed

test_unknown_owner_is_dead() {
    setup_env
    set_state "active 1700000000 - cfg-agent-fleet sid-x 70"   # owner pid unknown and not this session: no live caretaker
    run_cmd 1001
    assert_eq "active 1700000000 1001 fleet-care sess-fc 70" "$(cat "$CARE_FILE")" "an owner `-` with another session id counts as gone, as care status does (file: $(cat "$CARE_FILE"))"
}
run_test "owner - (pid unknown), another session id: no live caretaker, taken over" test_unknown_owner_is_dead

# ── a live caretaker: never touched ────────────────────────────────────────────────
test_live_owner_untouched() {
    setup_env
    set_state "active 1700000000 2002 alpha sid-a 60 alpha"
    local before; before=$(cat "$CARE_FILE")
    run_cmd 1001
    assert_eq "0" "$RC" "exits 0: nothing to do (err: $ERR)"
    assert_eq "$before" "$(cat "$CARE_FILE")" "byte-identical: a live caretaker's shift is never touched"
    assert_eq "" "$OUT" "nothing printed into fleet-care's context (out: $OUT)"
    assert_contains "$(care_log_line)" "why=held result=held from=alpha/2002" "logged: held by the live caretaker (log: $(care_log_line))"
    assert_file_not_contains "$CARE_LOG" "care-takeover" "no takeover"
    assert_file_not_contains "$CARE_LOG" "care-armed" "no arming"
}
run_test "a live caretaker (another session): byte-identical, nothing printed" test_live_owner_untouched

test_live_armed_owner_untouched() {
    setup_env
    set_state "armed 1700000000 2002 alpha sid-a 60"
    run_cmd 1001
    assert_eq "0" "$RC" "exits 0 (measured $RC; err: $ERR)"
    assert_eq "armed 1700000000 2002 alpha sid-a 60" "$(cat "$CARE_FILE")" "an armed shift with a live owner is a live caretaker too"
    assert_eq "" "$OUT" "nothing printed"
    assert_contains "$(care_log_line)" "why=held result=held from=alpha/2002" "logged as held (log: $(care_log_line))"
}
run_test "a live caretaker's armed shift: untouched" test_live_armed_owner_untouched

test_own_shift_untouched() {
    setup_env
    set_state "active 1700000000 1001 fleet-care sess-fc 50 alpha"
    run_cmd 1001
    assert_eq "0" "$RC" "exits 0"
    assert_eq "active 1700000000 1001 fleet-care sess-fc 50 alpha" "$(cat "$CARE_FILE")" "fleet-care already holds it: nothing changes (no re-arm, the scope stays)"
    assert_eq "" "$OUT" "nothing printed"
    assert_contains "$(care_log_line)" "why=own result=own" "logged (log: $(care_log_line))"
}
run_test "fleet-care already the caretaker (a second SessionStart): nothing changes, scope kept" test_own_shift_untouched

# ── failures ───────────────────────────────────────────────────────────────────────
test_lock_busy_fails_loud() {
    setup_env
    mkdir -p "$CARE_STATE_DIR"
    flock "$CARE_STATE_DIR/lock" sleep 4 & local holder=$!
    sleep 0.3
    CARE_LOCK_WAIT=1 run_cmd 1001
    kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
    assert_eq "1" "$RC" "exit 1: nothing armed (measured $RC)"
    assert_file_not_exists "$CARE_FILE" "the care file was not written"
    assert_contains "$OUT" "CARE_SELF_ARM: FAILED" "a CARE_ line says so, never silent (out: $OUT)"
    assert_contains "$OUT" "lock" "naming the busy lock (out: $OUT)"
    assert_contains "$(care_log_line)" "result=failed" "logged (log: $(care_log_line))"
}
run_test "the care lock busy: exit 1, a FAILED line, nothing written" test_lock_busy_fails_loud

test_usage_and_lib() {
    setup_env
    run_cmd
    assert_eq "2" "$RC" "no pid: usage, exit 2 (measured $RC)"
    assert_file_not_exists "$CARE_FILE" "nothing written"
    run_cmd abc
    assert_eq "2" "$RC" "a non-numeric pid: exit 2 (measured $RC)"
    CARE_LIB="$TEST_TMPDIR/no-such-lib.sh" run_cmd 1001
    assert_eq "4" "$RC" "lib-care.sh missing: exit 4 (measured $RC)"
    assert_contains "$ERR" "lib-care.sh" "stderr names the lib (err: $ERR)"
    assert_file_not_exists "$CARE_FILE" "nothing written"
}
run_test "usage (exit 2) and a missing lib-care.sh (exit 4) write nothing" test_usage_and_lib

test_not_a_claude_refused() {
    setup_env
    run_cmd 3003                                      # no such process in the fixture /proc
    assert_eq "3" "$RC" "a pid that runs no Claude Code session cannot own a shift: exit 3 (measured $RC; err: $ERR)"
    assert_contains "$ERR" "3003" "stderr names the pid (err: $ERR)"
    assert_file_not_exists "$CARE_FILE" "nothing written"
    mkdir -p "$CARE_PROC/3003"; printf '/usr/bin/sleep\0' > "$CARE_PROC/3003/cmdline"
    run_cmd 3003                                      # a live process that is not claude
    assert_eq "3" "$RC" "a live non-claude pid: exit 3 (measured $RC)"
    assert_file_not_exists "$CARE_FILE" "nothing written"
}
run_test "the pid is not a live Claude Code process: exit 3, nothing written" test_not_a_claude_refused

# ── CFG-1667: the fleet's care switch gates the self-arm ──
fake_afd() {   # <line the fake prints>; its argv goes to $TEST_TMPDIR/argv
    cat > "$TEST_TMPDIR/afd" << EOF
#!/usr/bin/env bash
echo "\$*" >> "$TEST_TMPDIR/argv"
echo "$1"
EOF
    chmod +x "$TEST_TMPDIR/afd"
    export CARE_AFD="$TEST_TMPDIR/afd"
}
test_fleet_care_off_blocks_self_arm() {
    setup_env
    fake_afd "fleet rev 5: AFK off, DND off, care off, lead -"
    run_cmd 1001
    assert_eq "0" "$RC" "exit 0 (measured $RC)"
    assert_contains "$OUT" "CARE_SELF_ARM: the fleet-wide care switch is off" "one line says why nothing was armed (out: $OUT)"
    assert_file_not_exists "$CARE_FILE" "nothing armed"
    assert_file_contains "$CARE_LOG" "why=fleet-off result=none" "logged"
    unset CARE_AFD
}
run_test "CFG-1667: an explicit fleet-wide care off stops the self-arm" test_fleet_care_off_blocks_self_arm

test_fleet_care_on_threshold_and_push() {
    setup_env
    fake_afd "fleet rev 6: AFK off, DND off, care on (threshold 60 %), lead z8"
    run_cmd 1001
    assert_contains "$OUT" "CARE_ARMED" "armed (out: $OUT)"
    assert_eq "60" "$(awk '{print $6}' "$CARE_FILE")" "the shift takes the fleet's threshold"
    assert_file_contains "$TEST_TMPDIR/argv" "mode set care on --by self-arm" "the arming is pushed to the fleet switch (a no-op when already on)"
    unset CARE_AFD
}
run_test "CFG-1667: a fleet care on hands its threshold to the self-arm, which pushes its arming back" test_fleet_care_on_threshold_and_push

test_never_switched_fleet_arms_as_before() {
    setup_env
    fake_afd "fleet rev 0: AFK off, DND off, care off (never switched), lead -"
    run_cmd 1001
    assert_contains "$OUT" "CARE_ARMED" "a never-switched fleet is no verdict: armed as before (out: $OUT)"
    assert_eq "75" "$(awk '{print $6}' "$CARE_FILE")" "at the machine's default"
    unset CARE_AFD
}
run_test "CFG-1667: a never-switched fleet care leaves the self-arm rule as it was" test_never_switched_fleet_arms_as_before

suite_summary
