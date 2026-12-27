#!/usr/bin/env bash
# Tests for setup/tests/live-state-guard.py and its two callers — CFG-1798 (cfg 2026-12-27, found by the batch13 gate).
#
# 2026-12-27 10:36 + 10:46 two host test runs wrote 17 test answers (sessions sid-1..12 / s1, one 'Q-ONE: Approve') into
# the LIVE consent record ~/.local/state/fleet-consent/answers.jsonl: a code change locked the consent writer to the real
# path and the suites' sandbox HOME did nothing. No check noticed. Now:
#   - live-state-guard.py snapshot|verify <snapshot file> fingerprints the live consent record and the live box registry
#     (~/.local/state/fleet-boxes/*.json) of the REAL user (passwd home, never $HOME, which a suite replaces);
#   - verify fails (exit 1, "LIVE STATE BREACH", the file and what changed, measured) when the record was rewritten or a
#     line was appended for a session that has no Claude Code transcript (a test's session), or when a registry entry
#     appeared / changed that is not a real box (container != fleet-box-<name>). The real fleet writes all the time
#     during a 45-min run (the user answers, sessions make boxes): those writes pass. A trailing line without its newline is a
#     write in flight and is not judged. Removed entries pass (rm / gc).
#   - test-helpers.sh snapshots when sourced and verifies in suite_summary (a suite run directly, as on 2026-12-27);
#     run.sh snapshots before and verifies after every suite (also the 42 suites without test-helpers) and counts a
#     breach as that suite's failure.
# LIVE_STATE_GUARD_HOME is the test seam for "the real user's home"; it is never set outside this suite.
source "$(dirname "$0")/test-helpers.sh"
GUARD="$REPO_ROOT/setup/tests/live-state-guard.py"
suite_header "live-state-guard.py (CFG-1798: no test run may write the live consent record or box registry)"

REAL_SID="0f3c2a9e-1111-4222-8333-944455556666"

# lh_setup — a fake live home: a consent record with one real answer, a transcript for REAL_SID, a registry with box b1
lh_setup() {
    LH="$TEST_TMPDIR/live"
    mkdir -p "$LH/.local/state/fleet-consent" "$LH/.local/state/fleet-boxes" \
             "$LH/.cc-mirror/mclaude/config/projects/-home-x-proj"
    : > "$LH/.cc-mirror/mclaude/config/projects/-home-x-proj/$REAL_SID.jsonl"
    printf '{"time": "2026-12-27T09:00:00", "session": "%s", "header": "Q-REAL", "answer": "Yes"}\n' "$REAL_SID" \
        > "$LH/.local/state/fleet-consent/answers.jsonl"
    printf '{"name": "b1", "container": "fleet-box-b1", "worktree": "/w/b1"}\n' > "$LH/.local/state/fleet-boxes/b1.json"
    SNAP="$TEST_TMPDIR/snap.json"
}
REC_F() { printf '%s' "$LH/.local/state/fleet-consent/answers.jsonl"; }
REG_D() { printf '%s' "$LH/.local/state/fleet-boxes"; }

# guard <verb> — runs the guard against the fake live home; sets RC, OUT (stdout+stderr)
guard() {
    RC=0
    OUT=$(LIVE_STATE_GUARD_HOME="$LH" python3 -I "$GUARD" "$1" "$SNAP" 2>&1) || RC=$?
    echo "    measured: rc=$RC out=[${OUT:0:300}]"
}

test_untouched_passes() {
    lh_setup; guard snapshot; assert_eq 0 "$RC" "snapshot succeeds" || return 1
    guard verify; assert_eq "0" "$RC" "nothing changed: verify passes"
}
run_test "untouched live state passes" test_untouched_passes

test_absent_passes() {
    lh_setup; rm -rf "$LH/.local/state"; guard snapshot; guard verify
    assert_eq "0" "$RC" "no record and no registry (a box's synthetic home): passes"
}
run_test "absent record and registry pass" test_absent_passes

test_test_line_fails() {
    lh_setup; guard snapshot
    printf '{"time": "2026-12-27T10:37:08", "session": "s1", "header": "Q-ONE", "answer": "Approve"}\n' >> "$(REC_F)"
    guard verify
    assert_eq "1" "$RC" "a line for a session without a transcript is a test write: fails" || return 1
    assert_contains "$OUT" "LIVE STATE BREACH" "says so" || return 1
    assert_contains "$OUT" "answers.jsonl" "names the file" || return 1
    assert_contains "$OUT" "Q-ONE" "names the header of the line" || return 1
    assert_contains "$OUT" "s1" "names its session"
}
run_test "a consent line from a session with no transcript fails (the 2026-12-27 case)" test_test_line_fails

test_real_answer_passes() {
    lh_setup; guard snapshot
    printf '{"time": "2026-12-27T11:00:00", "session": "%s", "header": "Q-LIVE", "answer": "No"}\n' "$REAL_SID" >> "$(REC_F)"
    guard verify
    assert_eq "0" "$RC" "an answer recorded by a real session during the run passes"
}
run_test "a real session's answer appended during the run passes" test_real_answer_passes

test_rewrite_fails() {
    lh_setup; guard snapshot
    printf '{"time": "2026-12-27T09:00:00", "session": "%s", "header": "Q-REAL", "answer": "No"}\n' "$REAL_SID" > "$(REC_F)"
    guard verify
    assert_eq "1" "$RC" "the existing content was rewritten: fails" || return 1
    assert_contains "$OUT" "rewritten" "says the record was rewritten"
}
run_test "a rewritten consent record fails" test_rewrite_fails

test_shrunk_fails() {
    lh_setup; guard snapshot; : > "$(REC_F)"; guard verify
    assert_eq "1" "$RC" "an emptied record fails" || return 1
    assert_contains "$OUT" "rewritten" "says so"
}
run_test "an emptied consent record fails" test_shrunk_fails

test_partial_line_ignored() {
    lh_setup; guard snapshot
    printf '{"time": "2026-12-27T11:00:00", "session": "s9", "hea' >> "$(REC_F)"
    guard verify
    assert_eq "0" "$RC" "a trailing line without its newline is a write in flight: not judged"
}
run_test "a trailing partial line is not judged" test_partial_line_ignored

test_bad_json_line_fails() {
    lh_setup; guard snapshot; printf 'not json\n' >> "$(REC_F)"; guard verify
    assert_eq "1" "$RC" "a complete line that is not JSON fails" || return 1
    assert_contains "$OUT" "LIVE STATE BREACH" "says so"
}
run_test "a complete non-JSON consent line fails" test_bad_json_line_fails

test_record_created_by_test_fails() {
    lh_setup; rm "$(REC_F)"; guard snapshot
    printf '{"time": "2026-12-27T10:36:41", "session": "sid-4", "header": "Q-A", "answer": "1"}\n' > "$(REC_F)"
    guard verify
    assert_eq "1" "$RC" "a record a test created with a test line fails" || return 1
    assert_contains "$OUT" "sid-4" "names the session"
}
run_test "a record that appeared with a test line fails" test_record_created_by_test_fails

test_real_box_added_passes() {
    lh_setup; guard snapshot
    printf '{"name": "cfg9", "container": "fleet-box-cfg9", "worktree": "/w/cfg9"}\n' > "$(REG_D)/cfg9.json"
    : > "$(REG_D)/b1.used"; rm "$(REG_D)/b1.json"
    guard verify
    assert_eq "0" "$RC" "a real box made, a box used and a box removed during the run pass"
}
run_test "real box registry activity passes" test_real_box_added_passes

test_fixture_box_fails() {
    lh_setup; guard snapshot
    printf '{"name":"b2","worktree":"/tmp/b2","write":["/home/x/infrastructure"],"ro":[],"secrets":[]}\n' > "$(REG_D)/b2.json"
    guard verify
    assert_eq "1" "$RC" "a registry entry without its container is a test fixture: fails" || return 1
    assert_contains "$OUT" "b2.json" "names the entry"
}
run_test "a fixture-shaped registry entry fails" test_fixture_box_fails

test_box_rewritten_by_test_fails() {
    lh_setup; guard snapshot
    printf '{"name":"b1","worktree":"/tmp/b1","write":[],"ro":[],"secrets":["github_token"]}\n' > "$(REG_D)/b1.json"
    guard verify
    assert_eq "1" "$RC" "a real entry overwritten with a fixture fails" || return 1
    assert_contains "$OUT" "b1.json" "names the entry"
}
run_test "a real registry entry overwritten by a fixture fails" test_box_rewritten_by_test_fails

test_missing_snapshot_fails() {
    lh_setup; rm -f "$SNAP"; guard verify
    assert_eq "2" "$RC" "verify without a snapshot is a usage error (exit 2), never a silent pass"
}
run_test "verify without a snapshot exits 2" test_missing_snapshot_fails

# ── the callers ──────────────────────────────────────────────────────────────

# test_line — a file holding one test answer line, as the 2026-12-27 suites wrote them
test_line() {
    printf '{"time": "2026-12-27T10:36:37", "session": "sid-1", "header": "Q-CFG-REL6", "answer": "Later"}\n' \
        > "$TEST_TMPDIR/line"
    printf '%s' "$TEST_TMPDIR/line"
}

# fake_suite <name> <body> — a suite file in the sandbox that sources the real test-helpers.sh
fake_suite() {
    mkdir -p "$TEST_TMPDIR/suites"
    cp "$REPO_ROOT/setup/tests/test-helpers.sh" "$TEST_TMPDIR/suites/"
    cat > "$TEST_TMPDIR/suites/$1" <<EOF
#!/usr/bin/env bash
source "\$(dirname "\$0")/test-helpers.sh"
t1() { $2; }
run_test "t1" t1
suite_summary
EOF
}

test_helpers_catch_direct_run() {
    lh_setup
    fake_suite test-writes.sh "cat '$(test_line)' >> '$(REC_F)'"
    RC=0
    OUT=$(LIVE_STATE_GUARD_HOME="$LH" LIVE_STATE_GUARD_PY="$GUARD" bash "$TEST_TMPDIR/suites/test-writes.sh" 2>&1) || RC=$?
    echo "    measured: rc=$RC out=[$(tail -c 400 <<<"$OUT")]"
    assert_eq "1" "$RC" "a suite run directly that writes a test line fails at suite_summary" || return 1
    assert_contains "$OUT" "LIVE STATE BREACH" "says so" || return 1
    assert_contains "$OUT" "sid-1" "names the session"
}
run_test "test-helpers: a directly run suite that writes the live record fails" test_helpers_catch_direct_run

test_helpers_clean_suite_passes() {
    lh_setup
    fake_suite test-clean.sh "true"
    RC=0
    OUT=$(LIVE_STATE_GUARD_HOME="$LH" LIVE_STATE_GUARD_PY="$GUARD" bash "$TEST_TMPDIR/suites/test-clean.sh" 2>&1) || RC=$?
    echo "    measured: rc=$RC"
    assert_eq "0" "$RC" "a clean suite still passes" || return 1
    assert_not_contains "$OUT" "BREACH" "and says nothing about a breach"
}
run_test "test-helpers: a clean suite passes" test_helpers_clean_suite_passes

test_run_sh_wraps_every_suite() {
    lh_setup
    # run.sh's own wrapper, taken from the file between its markers: live_guard_wrap <name> <cmd…>
    RC=0
    OUT=$(LIVE_STATE_GUARD_HOME="$LH" LIVE_STATE_GUARD_PY="$GUARD" bash -c '
        source <(sed -n "/^# >>> live-state-guard/,/^# <<< live-state-guard/p" "$1")
        W=0; live_guard_wrap demo bash -c "cat \"\$0\" >> \"\$1\"" "$2" "$3" || W=$?
        echo "wrap-rc=$W"' _ "$REPO_ROOT/setup/tests/run.sh" "$(test_line)" "$(REC_F)" 2>&1) || RC=$?
    echo "    measured: rc=$RC out=[$(tail -c 400 <<<"$OUT")]"
    assert_contains "$OUT" "LIVE STATE BREACH" "run.sh's wrapper reports the breach" || return 1
    assert_contains "$OUT" "wrap-rc=1" "and fails the suite even though the suite itself exited 0"
}
run_test "run.sh: the per-suite wrapper fails a suite that wrote a test line" test_run_sh_wraps_every_suite

suite_summary
