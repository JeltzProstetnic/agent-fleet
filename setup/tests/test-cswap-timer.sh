#!/usr/bin/env bash
# Tests for setup/scripts/cswap-timer.sh — `afx cswap-timer install|remove` (CFG-1174 D3): writes the two generic
# systemd user units from setup/config/systemd/ with ExecStart pointing at THIS repo's cswap-poll.sh, enables the
# timer, removes both again. A stub systemctl on PATH only; nothing of the real user manager is touched.
source "$(dirname "$0")/test-helpers.sh"

suite_header "cswap-timer.sh"

SCRIPT="$REPO_ROOT/setup/scripts/cswap-timer.sh"
UNITS="$REPO_ROOT/setup/config/systemd"

# Fake home $1: a systemctl stub in bin/ that logs its calls (SYSTEMCTL_STUB_RC fails every call) and a tools/ dir of
# the commands the script needs. PATH = those two ONLY — this box has a real /usr/bin/systemctl and a live user
# manager, and the "no systemctl" case must never reach it (`_tools` alone builds a home with no stub at all).
_tools() { local h="$1" t; mkdir -p "$h/tools"; for t in bash sed cp mv rm mkdir readlink dirname; do ln -sfn "$(command -v "$t")" "$h/tools/$t"; done; }
_setup() {
    local h="$1"; _tools "$h"; mkdir -p "$h/bin"
    printf '#!/usr/bin/env bash\necho "$*" >> "%s/systemctl.calls"\nexit "${SYSTEMCTL_STUB_RC:-0}"\n' "$h" > "$h/bin/systemctl"
    chmod +x "$h/bin/systemctl"
}
_run() { local h="$1"; shift; env -u CSWAP_SYSTEMCTL -u PLATFORM HOME="$h" XDG_CONFIG_HOME="$h/.config" PATH="$h/bin:$h/tools" bash "$SCRIPT" "$@" 2>&1; }
UD=".config/systemd/user"

test_install_writes_units_and_enables() {
    local h="$TEST_TMPDIR/t1"; _setup "$h"
    local out rc; out=$(_run "$h" install); rc=$?
    assert_eq "0" "$rc" "$out"
    assert_file_exists "$h/$UD/cswap-auto.service"; assert_file_exists "$h/$UD/cswap-auto.timer"
    assert_file_contains "$h/$UD/cswap-auto.service" "ExecStart=/bin/bash $REPO_ROOT/setup/scripts/cswap-poll.sh" "ExecStart = this repo's poller"
    assert_file_not_contains "$h/$UD/cswap-auto.service" "ExecStart=/bin/bash %h/" "the generic %h/<repo> placeholder is rewritten (whatever the repo is called)"
    assert_file_contains "$h/$UD/cswap-auto.service" "CLAUDE_CONFIG_DIR" "the rest of the unit is the generic file"
    assert_eq "$(sha256sum < "$UNITS/cswap-auto.timer")" "$(sha256sum < "$h/$UD/cswap-auto.timer")" "the timer is the generic file verbatim"
    assert_eq "--user show-environment
--user daemon-reload
--user enable --now cswap-auto.timer" "$(cat "$h/systemctl.calls")" "a read-only probe of the user manager, then reload, then enable --now the timer"
}
run_test "install: probes the user manager, writes service (ExecStart from the repo path) + timer, daemon-reload, enable --now" test_install_writes_units_and_enables

test_install_replaces_hand_made_symlinks() {
    local h="$TEST_TMPDIR/t2"; _setup "$h"; mkdir -p "$h/$UD"
    ln -s "$UNITS/cswap-auto.service" "$h/$UD/cswap-auto.service"; ln -s "$UNITS/cswap-auto.timer" "$h/$UD/cswap-auto.timer"
    local rc; _run "$h" install >/dev/null; rc=$?
    assert_eq "0" "$rc"
    [ -L "$h/$UD/cswap-auto.service" ] && { echo "the symlink was written through or kept"; return 1; }
    assert_file_contains "$h/$UD/cswap-auto.service" "ExecStart=/bin/bash $REPO_ROOT/setup/scripts/cswap-poll.sh"
    assert_file_contains "$UNITS/cswap-auto.service" "ExecStart=/bin/bash %h/" "the repo's generic file (placeholder ExecStart) was NOT written through the link"
}
run_test "install over hand-made symlinks replaces them with files; the repo's units are untouched" test_install_replaces_hand_made_symlinks

test_install_refuses_without_systemctl() {
    local h="$TEST_TMPDIR/t3"; _tools "$h"   # tools only: no systemctl anywhere on PATH
    local out rc; out=$(_run "$h" install); rc=$?
    assert_eq "2" "$rc" "$out"; assert_contains "$out" "systemctl --user"
    assert_file_not_exists "$h/$UD/cswap-auto.service" "nothing written"
}
run_test "install without systemctl → exit 2, nothing written" test_install_refuses_without_systemctl

test_install_refuses_without_user_manager() {
    local h="$TEST_TMPDIR/t4"; _setup "$h"
    local out rc; out=$(SYSTEMCTL_STUB_RC=1 _run "$h" install); rc=$?
    assert_eq "2" "$rc" "$out"; assert_contains "$out" "systemctl --user"
    assert_file_not_exists "$h/$UD/cswap-auto.service" "nothing written when the user manager does not answer"
}
run_test "install when systemctl --user fails (no user manager) → exit 2, nothing written" test_install_refuses_without_user_manager

test_remove_is_idempotent() {
    local h="$TEST_TMPDIR/t5"; _setup "$h"; _run "$h" install >/dev/null; : > "$h/systemctl.calls"
    local rc; _run "$h" remove >/dev/null; rc=$?
    assert_eq "0" "$rc"
    assert_file_not_exists "$h/$UD/cswap-auto.service"; assert_file_not_exists "$h/$UD/cswap-auto.timer"
    assert_eq "--user disable --now cswap-auto.timer
--user daemon-reload" "$(cat "$h/systemctl.calls")" "disable --now, then reload"
    _run "$h" remove >/dev/null; rc=$?
    assert_eq "0" "$rc" "a second remove is a no-op that succeeds"
}
run_test "remove: disable --now, files gone, daemon-reload; idempotent" test_remove_is_idempotent

test_usage_and_windows() {
    local h="$TEST_TMPDIR/t6"; _setup "$h"; local out rc
    out=$(_run "$h" frobnicate); rc=$?; assert_eq "2" "$rc" "unknown verb → usage, exit 2"
    out=$(_run "$h"); rc=$?; assert_eq "2" "$rc" "no verb → usage, exit 2"
    out=$(PLATFORM=windows HOME="$h" PATH="$h/bin:$h/tools" bash "$SCRIPT" install 2>&1); rc=$?
    assert_eq "2" "$rc"; assert_contains "$out" "Linux/WSL only"; assert_file_not_exists "$h/systemctl.calls"
    out=$(_run "$h" --help); rc=$?; assert_eq "0" "$rc"; assert_contains "$out" "install"
}
run_test "unknown/missing verb → exit 2; native Windows → exit 2 'Linux/WSL only' (D17); --help exits 0" test_usage_and_windows

# CFG-1301: `install --status-only` (the Z8) writes the same units, with the poller told never to propose.
test_install_status_only() {
    local h="$TEST_TMPDIR/t7"; _setup "$h"
    local out rc; out=$(_run "$h" install --status-only); rc=$?
    assert_eq "0" "$rc" "$out"
    assert_file_contains "$h/$UD/cswap-auto.service" "ExecStart=/bin/bash $REPO_ROOT/setup/scripts/cswap-poll.sh --status-only"
    assert_contains "$out" "status only"
    _run "$h" install >/dev/null
    assert_file_not_contains "$h/$UD/cswap-auto.service" "--status-only" "a plain install afterwards proposes again"
    out=$(_run "$h" install --frob); rc=$?
    assert_eq "2" "$rc" "unknown install option → exit 2"
}
run_test "install --status-only: ExecStart carries --status-only; plain install drops it; unknown option exit 2" test_install_status_only

suite_summary
