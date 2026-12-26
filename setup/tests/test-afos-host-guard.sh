#!/usr/bin/env bash
# Tests for the AFOS suite's host guard (prototypes/aos-shell/tests/conftest.py, CFG-1677): cfg ran the full aos-shell
# suite on the Z8 HOST 2026-12-22 12:59-13:08 next to the live afos.service (decision 2026-12-21: tests only in the
# testbox). The suite now refuses to start outside a fleet-testbox when a live AFOS runs on that host, unless
# AFOS_TESTS_ON_HOST=1 says so on purpose. Every case here only COLLECTS (--collect-only): nothing of AFOS runs.
#   AFOS_HOST_GUARD_PROBE (tests): a command whose exit 0 means "a live AFOS runs here" (default: systemctl --user
#   is-active --quiet afos.service); AFOS_HOST_GUARD_BOXMARK (tests): the box marker file (default /etc/fleet-testbox).
source "$(dirname "$0")/test-helpers.sh"

SHELL_DIR="$REPO_ROOT/prototypes/aos-shell"
suite_header "AFOS suite host guard (CFG-1677)"

collect() {   # collect <probe cmd> [env…] — rc of a --collect-only run of one small test file
    ( cd "$SHELL_DIR" && env -u FLEET_TESTBOX -u AFOS_TESTS_ON_HOST AFOS_HOST_GUARD_PROBE="$1" \
        AFOS_HOST_GUARD_BOXMARK="$TEST_TMPDIR/no-box-marker" "${@:2}" \
        python3 -I -m pytest -q -p no:cacheprovider --collect-only tests/test_build_id.py ) > "$TEST_TMPDIR/out" 2>&1
    echo $?
}

t_refuses_on_live_host() {
    local rc; rc=$(collect true)
    echo "    measured rc=$rc; $(grep -m1 -o 'CFG-1677.*' "$TEST_TMPDIR/out" | cut -c1-120)"
    [[ "$rc" != 0 ]] || return 1
    assert_file_contains "$TEST_TMPDIR/out" "testbox"
}
run_test "refuses on a host with a live AFOS, outside a box, and names the testbox" t_refuses_on_live_host

t_runs_without_live_afos() {
    local rc; rc=$(collect false)
    echo "    measured rc=$rc"
    assert_eq "0" "$rc" "no live AFOS on this host: the suite collects as before"
}
run_test "runs where no live AFOS runs" t_runs_without_live_afos

t_override() {
    local rc; rc=$(collect true AFOS_TESTS_ON_HOST=1)
    echo "    measured rc=$rc"
    assert_eq "0" "$rc" "AFOS_TESTS_ON_HOST=1 runs it on purpose"
}
run_test "AFOS_TESTS_ON_HOST=1 overrides" t_override

t_inside_box() {
    touch "$TEST_TMPDIR/box-marker"
    local rc; rc=$( cd "$SHELL_DIR" && env -u AFOS_TESTS_ON_HOST AFOS_HOST_GUARD_PROBE=true FLEET_TESTBOX=1 \
        AFOS_HOST_GUARD_BOXMARK="$TEST_TMPDIR/box-marker" python3 -I -m pytest -q -p no:cacheprovider --collect-only tests/test_build_id.py >/dev/null 2>&1; echo $? )
    echo "    measured rc=$rc"
    assert_eq "0" "$rc" "inside a fleet-testbox (marker + FLEET_TESTBOX=1) it runs"
}
run_test "runs inside a testbox" t_inside_box

suite_summary
