#!/usr/bin/env bash
# Tests for setup/scripts/cswap-setup.sh — `afx cswap-setup` (CFG-1174 D1): installs claude-swap==1.5.0 with pipx
# when no cswap is present, verifies `cswap --version`, warns about another version. Stubbed pipx and cswap only.
source "$(dirname "$0")/test-helpers.sh"

suite_header "cswap-setup.sh"

SCRIPT="$REPO_ROOT/setup/scripts/cswap-setup.sh"
PIN="1.5.0"

# Fake home $1: a pipx stub that logs its calls and, on `install`, drops a cswap stub into ~/.local/bin printing
# `cswap <PIPX_STUB_VERSION>` (default the pin); PIPX_STUB_RC makes install fail. _cswap <home> <version> = a present cswap.
_setup() {
    local h="$1" t; mkdir -p "$h/bin" "$h/.local/bin" "$h/tools"
    # PATH = the stubs + these tools only: this box has a real /usr/bin/pipx, which the "no pipx" case must not find.
    for t in bash awk sed readlink dirname basename chmod; do ln -sfn "$(command -v "$t")" "$h/tools/$t"; done
    cat > "$h/bin/pipx" <<STUB
#!/usr/bin/env bash
echo "\$*" >> "$h/pipx.calls"
[ "\${PIPX_STUB_RC:-0}" = 0 ] || exit "\$PIPX_STUB_RC"
if [ "\$1" = install ]; then printf '#!/usr/bin/env bash\necho "cswap \${PIPX_STUB_VERSION:-$PIN}"\n' > "$h/.local/bin/cswap"; chmod +x "$h/.local/bin/cswap"; fi
STUB
    chmod +x "$h/bin/pipx"
}
_cswap() { printf '#!/usr/bin/env bash\necho "cswap %s"\n' "$2" > "$1/.local/bin/cswap"; chmod +x "$1/.local/bin/cswap"; }
_run() { local h="$1"; shift; env -u CSWAP_BIN -u PLATFORM HOME="$h" PATH="$h/bin:$h/tools" bash "$SCRIPT" "$@" 2>&1; }

test_present_pinned_version_ok() {
    local h="$TEST_TMPDIR/s1"; _setup "$h"; _cswap "$h" "$PIN"
    local out rc; out=$(_run "$h"); rc=$?
    assert_eq "0" "$rc" "$out"; assert_contains "$out" "$PIN"; assert_not_contains "$out" "WARNING"
    assert_file_not_exists "$h/pipx.calls" "nothing installed when the pinned version is already there"
}
run_test "cswap $PIN present → exit 0, version reported, pipx not called" test_present_pinned_version_ok

test_present_other_version_warns() {
    local h="$TEST_TMPDIR/s2"; _setup "$h"; _cswap "$h" "1.2.0"
    local out rc; out=$(_run "$h"); rc=$?
    assert_eq "0" "$rc" "kept, not replaced: $out"
    assert_contains "$out" "WARNING"; assert_contains "$out" "1.2.0"; assert_contains "$out" "$PIN" "names the pin"
    assert_file_not_exists "$h/pipx.calls" "an installed cswap is never reinstalled behind the user's back"
}
run_test "another cswap version present → kept, exit 0 with a WARNING naming the pin $PIN" test_present_other_version_warns

test_absent_installs_pinned() {
    local h="$TEST_TMPDIR/s3"; _setup "$h"
    local out rc; out=$(_run "$h"); rc=$?
    assert_eq "0" "$rc" "$out"
    assert_eq "install claude-swap==$PIN" "$(cat "$h/pipx.calls")" "exactly one pipx call, the pinned install"
    assert_contains "$out" "$PIN" "verified after the install"
    [ -x "$h/.local/bin/cswap" ] || { echo "cswap not installed"; return 1; }
}
run_test "no cswap → pipx install claude-swap==$PIN, then verified" test_absent_installs_pinned

test_absent_no_pipx_exit_2() {
    local h="$TEST_TMPDIR/s4"; _setup "$h"; rm "$h/bin/pipx"
    local out rc; out=$(_run "$h"); rc=$?
    assert_eq "2" "$rc" "$out"; assert_contains "$out" "pipx install claude-swap==$PIN" "prints the install line to run by hand"
    assert_file_not_exists "$h/.local/bin/cswap"
}
run_test "no cswap and no pipx → exit 2 naming the install command" test_absent_no_pipx_exit_2

test_install_failure_exit_1() {
    local h="$TEST_TMPDIR/s5"; _setup "$h"
    local out rc; out=$(PIPX_STUB_RC=1 _run "$h"); rc=$?
    assert_eq "1" "$rc" "$out"; assert_contains "$out" "failed"
    assert_file_not_exists "$h/.local/bin/cswap"
}
run_test "pipx install fails → exit 1, says so" test_install_failure_exit_1

test_installed_other_version_warns() {
    local h="$TEST_TMPDIR/s6"; _setup "$h"
    local out rc; out=$(PIPX_STUB_VERSION=1.3.0 _run "$h"); rc=$?
    assert_eq "0" "$rc"; assert_contains "$out" "WARNING" "pipx resolved another version than the pin: say so"
}
run_test "the installed binary reports another version → WARNING" test_installed_other_version_warns

test_native_windows_refused() {
    local h="$TEST_TMPDIR/s7"; _setup "$h"
    local out rc; out=$(PLATFORM=windows HOME="$h" PATH="$h/bin:$h/tools" bash "$SCRIPT" 2>&1); rc=$?
    assert_eq "2" "$rc"; assert_contains "$out" "Linux/WSL only"; assert_file_not_exists "$h/pipx.calls"
}
run_test "native Windows → exit 2 'Linux/WSL only', nothing installed (D17)" test_native_windows_refused

test_help() { local h="$TEST_TMPDIR/s8" out rc; _setup "$h"; out=$(_run "$h" --help); rc=$?; assert_eq "0" "$rc"; assert_contains "$out" "cswap-setup"; }
run_test "--help exits 0" test_help

suite_summary
