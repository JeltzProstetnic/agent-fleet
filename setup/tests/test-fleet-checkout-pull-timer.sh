#!/usr/bin/env bash
# Tests for setup/scripts/fleet-checkout-pull-timer.sh — `afx fleet-pull-timer install|remove|status` (CFG-1359).
# A stub systemctl on PATH only; nothing of the real user manager is touched.
source "$(dirname "$0")/test-helpers.sh"

suite_header "fleet-checkout-pull-timer.sh"

SCRIPT="$REPO_ROOT/setup/scripts/fleet-checkout-pull-timer.sh"
UNITS="$REPO_ROOT/setup/config/systemd"
UNIT="fleet-checkout-pull"

_tools() { local h="$1" t; mkdir -p "$h/tools"; for t in bash sed cp mv rm mkdir readlink dirname cat grep; do ln -sfn "$(command -v "$t")" "$h/tools/$t"; done; }
_setup() {
    local h="$1"; _tools "$h"; mkdir -p "$h/bin"
    printf '#!/usr/bin/env bash\necho "$*" >> "%s/systemctl.calls"\nexit "${SYSTEMCTL_STUB_RC:-0}"\n' "$h" > "$h/bin/systemctl"
    chmod +x "$h/bin/systemctl"
}
_run() { local h="$1"; shift; env -u FLEET_PULL_SYSTEMCTL -u PLATFORM HOME="$h" XDG_CONFIG_HOME="$h/.config" PATH="$h/bin:$h/tools" bash "$SCRIPT" "$@" 2>&1; }
UD=".config/systemd/user"

test_install_writes_units_and_enables() {
    local h="$TEST_TMPDIR/t1"; _setup "$h"
    local out rc; out=$(_run "$h" install); rc=$?
    assert_eq "0" "$rc" "$out"
    assert_file_exists "$h/$UD/$UNIT.service"
    assert_file_exists "$h/$UD/$UNIT.timer"
    assert_file_contains "$h/$UD/$UNIT.service" "ExecStart=/bin/bash $REPO_ROOT/setup/scripts/fleet-checkout-pull.sh --notify"
    assert_file_not_contains "$h/$UD/$UNIT.service" "ExecStart=/bin/bash %h/" "the generic %h/ placeholder is rewritten"
    assert_eq "$(sha256sum < "$UNITS/$UNIT.timer")" "$(sha256sum < "$h/$UD/$UNIT.timer")" "timer is verbatim"
    assert_eq "--user show-environment
--user daemon-reload
--user enable --now $UNIT.timer" "$(cat "$h/systemctl.calls")"
}
run_test "install: writes service + timer, daemon-reload, enable --now" test_install_writes_units_and_enables

test_install_refuses_without_systemctl() {
    local h="$TEST_TMPDIR/t2"; _tools "$h"
    local out rc; out=$(_run "$h" install); rc=$?
    assert_eq "2" "$rc" "$out"
    assert_contains "$out" "systemctl"
    assert_file_not_exists "$h/$UD/$UNIT.service"
}
run_test "install without systemctl → exit 2, nothing written" test_install_refuses_without_systemctl

test_install_refuses_without_user_manager() {
    local h="$TEST_TMPDIR/t3"; _setup "$h"
    local out rc; out=$(SYSTEMCTL_STUB_RC=1 _run "$h" install); rc=$?
    assert_eq "2" "$rc" "$out"
    assert_contains "$out" "systemctl --user"
    assert_file_not_exists "$h/$UD/$UNIT.service"
}
run_test "install when systemctl --user fails → exit 2, nothing written" test_install_refuses_without_user_manager

test_remove_is_idempotent() {
    local h="$TEST_TMPDIR/t4"; _setup "$h"
    _run "$h" install >/dev/null; : > "$h/systemctl.calls"
    local rc; _run "$h" remove >/dev/null; rc=$?
    assert_eq "0" "$rc"
    assert_file_not_exists "$h/$UD/$UNIT.service"
    assert_file_not_exists "$h/$UD/$UNIT.timer"
    assert_eq "--user disable --now $UNIT.timer
--user daemon-reload" "$(cat "$h/systemctl.calls")"
    _run "$h" remove >/dev/null; rc=$?
    assert_eq "0" "$rc" "second remove succeeds"
}
run_test "remove: disable --now, files gone, daemon-reload; idempotent" test_remove_is_idempotent

test_usage_and_bad_args() {
    local h="$TEST_TMPDIR/t5"; _setup "$h"; local out rc
    out=$(_run "$h" frobnicate); rc=$?; assert_eq "2" "$rc" "unknown verb → exit 2"
    out=$(_run "$h"); rc=$?; assert_eq "2" "$rc" "no verb → exit 2"
    out=$(_run "$h" --help); rc=$?; assert_eq "0" "$rc"; assert_contains "$out" "install"
}
run_test "unknown/missing verb → exit 2; --help exits 0" test_usage_and_bad_args

suite_summary
