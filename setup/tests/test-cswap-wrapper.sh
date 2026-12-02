#!/usr/bin/env bash
# Tests for the `cswap` shell function in setup/config/aliases.sh (ships with the template since CFG-1174 S1).
# It routes every cswap call through setup/scripts/cswap-fleet.sh of the config repo — CFG_FLEET_DIR (explicit
# override, tests), else CONFIG_REPO (the settings env every session carries), else ~/<config repo> — and falls
# back to the plain cswap where no repo is found. The behaviour behind it is tested in test-cswap-fleet.sh.
source "$(dirname "$0")/test-helpers.sh"

suite_header "cswap wrapper"

# _run_fn <home> <CFG_FLEET_DIR|-> <CONFIG_REPO|-> args... — '-' leaves that variable unset. The fake home carries an
# mclaude mirror, so a call that reaches cswap-fleet.sh shows the SHIM home (delegated); plain cswap shows the home.
_run_fn() {
    local h="$1" d="$2" r="$3"; shift 3; mkdir -p "$h/bin" "$h/.cc-mirror/mclaude/config"
    printf '#!/usr/bin/env bash\necho "STUB HOME=$HOME ARGS=$*"\n' > "$h/bin/cswap"; chmod +x "$h/bin/cswap"
    local e=(); [ "$d" != - ] && e+=(CFG_FLEET_DIR="$d"); [ "$r" != - ] && e+=(CONFIG_REPO="$r")
    env -u CLAUDE_CONFIG_DIR -u CFG_FLEET_DIR -u CONFIG_REPO -u CSWAP_REAL_HOME HOME="$h" "${e[@]}" CSWAP_BIN="$h/bin/cswap" \
        CSWAP_SYSTEMCTL=true PATH="$h/bin:/usr/bin:/bin" bash -c 'source "$1"; shift; cswap "$@"' _ "$REPO_ROOT/setup/config/aliases.sh" "$@" 2>&1
}
SHIM_REL=".cc-mirror/mclaude/cswap-home"

test_delegates_via_cfg_fleet_dir() {
    local h="$TEST_TMPDIR/w1"; mkdir -p "$h"
    assert_eq "STUB HOME=$h/$SHIM_REL ARGS=list" "$(_run_fn "$h" "$REPO_ROOT" - list)" "reached cswap-fleet.sh (shim HOME)"
}
run_test "cswap delegates to setup/scripts/cswap-fleet.sh through CFG_FLEET_DIR" test_delegates_via_cfg_fleet_dir

test_delegates_via_config_repo() {
    local h="$TEST_TMPDIR/w2"; mkdir -p "$h"
    assert_eq "STUB HOME=$h/$SHIM_REL ARGS=list" "$(_run_fn "$h" - "$REPO_ROOT" list)" "CONFIG_REPO (the settings env) finds the repo"
}
run_test "cswap delegates through CONFIG_REPO when CFG_FLEET_DIR is unset (CFG-1174)" test_delegates_via_config_repo

test_explicit_override_wins() {
    local h="$TEST_TMPDIR/w3"; mkdir -p "$h"
    assert_eq "STUB HOME=$h ARGS=status" "$(_run_fn "$h" "$TEST_TMPDIR/no-repo" "$REPO_ROOT" status)" "CFG_FLEET_DIR beats CONFIG_REPO: no script there → plain cswap"
}
run_test "CFG_FLEET_DIR (explicit) takes precedence over CONFIG_REPO" test_explicit_override_wins

test_passthrough_without_fleet_repo() {
    local h="$TEST_TMPDIR/w4"; mkdir -p "$h"
    assert_eq "STUB HOME=$h ARGS=status" "$(_run_fn "$h" - - status)" "no repo anywhere (fallback ~/<repo> absent) → plain cswap"
}
run_test "cswap without the fleet repo runs plain cswap" test_passthrough_without_fleet_repo

suite_summary
