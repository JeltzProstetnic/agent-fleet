#!/usr/bin/env bash
# test-cc-startup-offers.sh — setup/scripts/cc-startup-offers.py (CFG-1596): the fleet's answer to Claude Code's one-time
# startup offers in a config dir's .claude.json. Today one offer: 2.1.348's "Teach auto mode about your environment?",
# answered as its own "Don't show again" answers it (autoModeEnvSetup.dismissed = true; "Not now" writes only a
# dismissedAt, which expires after 7 days — measured on the 2.1.348 candidate 2026-12-18). Unit tests on sandboxed files;
# the live proof that the written key keeps the real binary from drawing the offer is test-cc-contract-pty.sh's
# env-onboarding scenario (--seed-cmd runs this script).
source "$(dirname "$0")/test-helpers.sh"

SEEDER="$REPO_ROOT/setup/scripts/cc-startup-offers.py"

run_seed() { RC=0; OUT=$(python3 "$SEEDER" "$@" 2>&1) || RC=$?; }
# mk_cfg <file> [json] — a .claude.json as Claude Code leaves it (default: onboarding done, one project, two other keys)
DEFAULT_CFG='{"numStartups": 7, "hasCompletedOnboarding": true, "userID": "u-1", "projects": {"/p": {"hasTrustDialogAccepted": true}}}'
mk_cfg() {
    mkdir -p "$(dirname "$1")"
    if [[ $# -ge 2 ]]; then printf '%s\n' "$2" > "$1"; else printf '%s\n' "$DEFAULT_CFG" > "$1"; fi
}
# field <file> <python expression on d> → its value as JSON
field() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(json.dumps(eval(sys.argv[2])))' "$1" "$2" 2>&1; }

test_ensure_writes_the_dismissal() {
    local f="$HOME/cfg/.claude.json"
    mk_cfg "$f"
    run_seed ensure "$f"
    echo "    measured: rc=$RC; $OUT; autoModeEnvSetup=$(field "$f" 'd.get("autoModeEnvSetup")')"
    assert_eq 0 "$RC"
    assert_contains "$OUT" "DISMISSED $f"
    assert_eq '{"dismissed": true}' "$(field "$f" 'd.get("autoModeEnvSetup")')" "the key 'Don't show again' writes"
    assert_eq '[7, true, "u-1", {"/p": {"hasTrustDialogAccepted": true}}]' \
        "$(field "$f" '[d["numStartups"], d["hasCompletedOnboarding"], d["userID"], d["projects"]]')" "every other key kept"
}

test_ensure_keeps_counters_and_a_snooze() {
    local f="$HOME/cfg/.claude.json"
    mk_cfg "$f" '{"projects": {}, "autoModeEnvSetup": {"denials": 5, "dismissedAt": 1797635375321}}'
    run_seed ensure "$f"
    echo "    measured: rc=$RC; $OUT; autoModeEnvSetup=$(field "$f" 'd.get("autoModeEnvSetup")')"
    assert_eq 0 "$RC"
    assert_eq '{"denials": 5, "dismissedAt": 1797635375321, "dismissed": true}' "$(field "$f" 'd.get("autoModeEnvSetup")')" \
        "the binary's own counters and a 'Not now' stay, the permanent answer is added"
}

test_ensure_is_idempotent_and_leaves_a_dismissed_file_untouched() {
    local f="$HOME/cfg/.claude.json" before after
    mk_cfg "$f" '{"projects": {}, "autoModeEnvSetup": {"denials": 5, "dismissed": true}}'
    before=$(stat -c '%i %Y %s' "$f"; md5sum < "$f")
    run_seed ensure "$f"
    after=$(stat -c '%i %Y %s' "$f"; md5sum < "$f")
    echo "    measured: rc=$RC; $OUT"
    assert_eq 0 "$RC"
    assert_contains "$OUT" "UNCHANGED $f"
    assert_eq "$before" "$after" "an answered offer is not rewritten"
}

test_ensure_creates_no_file() {
    local f="$HOME/none/.claude.json"
    run_seed ensure "$f"
    echo "    measured: rc=$RC; $OUT"
    assert_eq 0 "$RC"
    assert_contains "$OUT" "ABSENT $f"
    assert_file_not_exists "$f" "Claude Code creates its own config; the seeder never does"
}

test_ensure_skips_an_odd_value() {
    local f="$HOME/cfg/.claude.json" before
    mk_cfg "$f" '{"projects": {}, "autoModeEnvSetup": "weird"}'
    before=$(md5sum < "$f")
    run_seed ensure "$f"
    echo "    measured: rc=$RC; $OUT"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "SKIPPED $f"
    assert_contains "$OUT" "autoModeEnvSetup is not an object" "skipped for the value, not for the file"
    assert_eq "$before" "$(md5sum < "$f")" "a value the seeder does not understand is left alone"
}

test_ensure_skips_a_file_that_is_not_json() {
    local f="$HOME/cfg/.claude.json"
    mkdir -p "$HOME/cfg"; printf 'not json\n' > "$f"
    run_seed ensure "$f"
    echo "    measured: rc=$RC; $OUT"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "SKIPPED $f"
    assert_eq "not json" "$(cat "$f")"
}

test_ensure_writes_through_a_symlink_to_its_target() {
    local real="$HOME/mirror/.claude.json" link="$HOME/shim/.claude.json"
    mk_cfg "$real"; mkdir -p "$HOME/shim"; ln -s "$real" "$link"
    run_seed ensure "$link"
    echo "    measured: rc=$RC; $OUT; link=$(readlink "$link")"
    assert_eq 0 "$RC"
    assert_eq "$real" "$(readlink "$link")" "the symlink stays a symlink"
    assert_eq 'true' "$(field "$real" 'd["autoModeEnvSetup"]["dismissed"]')" "the target carries the answer"
}

test_ensure_waits_out_no_held_lock() {
    local f="$HOME/cfg/.claude.json" before
    mk_cfg "$f"; mkdir "$f.lock"
    before=$(md5sum < "$f")
    RC=0; OUT=$(CSWAP_APPROVALS_LOCK_WAIT=0.2 python3 "$SEEDER" ensure "$f" 2>&1) || RC=$?
    echo "    measured: rc=$RC; $OUT"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "SKIPPED $f"
    assert_eq "$before" "$(md5sum < "$f")" "a Claude Code holding its config lock wins"
    assert_dir_exists "$f.lock" "a lock that is not ours is never removed"
}

test_ensure_several_files_one_line_each() {
    local a="$HOME/a/.claude.json" b="$HOME/b/.claude.json"
    mk_cfg "$a"; mk_cfg "$b" '{"projects": {}, "autoModeEnvSetup": {"dismissed": true}}'
    run_seed ensure "$a" "$b"
    echo "    measured: rc=$RC; $(printf '%s' "$OUT" | tr '\n' ';')"
    assert_eq 0 "$RC"
    assert_contains "$OUT" "DISMISSED $a"
    assert_contains "$OUT" "UNCHANGED $b"
}

test_check_reads_only() {
    local f="$HOME/cfg/.claude.json" before
    mk_cfg "$f"; before=$(md5sum < "$f")
    run_seed check "$f"
    echo "    measured (missing): rc=$RC; $OUT"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "MISSING $f"
    assert_contains "$OUT" "cc-startup-offers.py ensure" "the line names the fix"
    assert_eq "$before" "$(md5sum < "$f")" "check writes nothing"
    python3 "$SEEDER" ensure "$f" >/dev/null 2>&1
    run_seed check "$f"
    echo "    measured (after ensure): rc=$RC; $OUT"
    assert_eq 0 "$RC"
    assert_contains "$OUT" "OK $f"
}

test_usage_exit_2() {
    run_seed
    assert_eq 2 "$RC" "no verb"
    run_seed ensure
    assert_eq 2 "$RC" "no file"
    run_seed frobnicate "$HOME/x"
    assert_eq 2 "$RC" "unknown verb"
}

suite_header "cc-startup-offers.py (CFG-1596: Claude Code's one-time startup offers)"
run_test "ensure: writes autoModeEnvSetup.dismissed, keeps every other key" test_ensure_writes_the_dismissal
run_test "ensure: keeps the binary's denials counter and a 'Not now' dismissedAt" test_ensure_keeps_counters_and_a_snooze
run_test "ensure: an already dismissed offer → UNCHANGED, file untouched" test_ensure_is_idempotent_and_leaves_a_dismissed_file_untouched
run_test "ensure: no .claude.json → ABSENT, nothing created" test_ensure_creates_no_file
run_test "ensure: a non-object autoModeEnvSetup → SKIPPED, untouched, exit 1" test_ensure_skips_an_odd_value
run_test "ensure: not JSON → SKIPPED, exit 1" test_ensure_skips_a_file_that_is_not_json
run_test "ensure: a symlinked .claude.json is written at its target" test_ensure_writes_through_a_symlink_to_its_target
run_test "ensure: Claude Code's config lock held → SKIPPED, lock kept" test_ensure_waits_out_no_held_lock
run_test "ensure: several files, one verdict line each" test_ensure_several_files_one_line_each
run_test "check: MISSING (exit 1, names the fix) / OK, writes nothing" test_check_reads_only
run_test "usage errors exit 2" test_usage_exit_2
suite_summary
