#!/usr/bin/env bash
# Tests for setup/scripts/swap.sh — the account command (2026-11-07): `swap <acct>` = this terminal only,
# `swap global <acct>` = every default session. Ships with the template since CFG-1174 (S1).
source "$(dirname "$0")/test-helpers.sh"

suite_header "swap.sh"

SCRIPT="$REPO_ROOT/setup/scripts/swap.sh"

_swap() {  # stub cswap-fleet / af / cc-account-store print their args; CLAUDECODE unset unless the caller sets it
    local h="$TEST_TMPDIR/s"; mkdir -p "$h"
    printf '#!/usr/bin/env bash\necho "CSWAP $* ACCT=${AFLEET_ACCOUNT:-}"\n' > "$h/cswap-fleet"; chmod +x "$h/cswap-fleet"
    printf '#!/usr/bin/env bash\necho "AF $*"\n' > "$h/af"; chmod +x "$h/af"
    printf '#!/usr/bin/env bash\n[ "$1" = pinned ] && { printf "%%s" "${STORE_PINNED:-}"; exit 0; }\necho "STORE $*"; [ "$1" = unpin-all ] && [ "${STORE_FAIL:-}" = 1 ] && exit 7; [ "$1" = pin-pid ] && exit "${STORE_RC:-0}"; exit 0\n' > "$h/store"; chmod +x "$h/store"
    # resolver stub (remote-session-lib's rs_resolve in production): logs to stderr, prints RESOLVE_PID, RESOLVE_FAIL=1 refuses
    printf '#!/usr/bin/env bash\necho "RESOLVE $*" >&2; [ "${RESOLVE_FAIL:-}" = 1 ] && { echo "no live claude session has project $1" >&2; exit 2; }; echo "${RESOLVE_PID:-4242}"\n' > "$h/resolve"; chmod +x "$h/resolve"
    # SWAP_REAL_RESOLVE=1: the production resolver (remote-session-lib's rs_resolve) over a fixture /proc instead
    local res=(SWAP_RESOLVE="$h/resolve"); [ -n "${SWAP_REAL_RESOLVE:-}" ] && res=()
    env -u CLAUDECODE -u AFLEET_ACCOUNT_STORE SWAP_CSWAP="$h/cswap-fleet" SWAP_AF="$h/af" SWAP_STORE="$h/store" "${res[@]}" "$@"
}

# _fake_claude <proc> <config-dir> <cwd> — a live claude for rs_resolve (a real sleep, a fixture /proc entry with a
# claude argv0 and CLAUDE_CONFIG_DIR, its session record in <config-dir>) → its pid
_fake_claude() {
    sleep 300 >/dev/null 2>&1 & local p=$!
    mkdir -p "$1/$p" "$2/sessions"; echo "$p (claude) S 1 0 0" > "$1/$p/stat"
    printf '/x/claude.exe\0' > "$1/$p/cmdline"; printf 'CLAUDE_CONFIG_DIR=%s\0' "$2" > "$1/$p/environ"
    printf '{"pid":%s,"sessionId":"sid-%s","cwd":"%s","status":"idle"}\n' "$p" "$p" "$3" > "$2/sessions/$p.json"
    echo "$p"
}

test_bare_lists() { assert_eq "CSWAP list ACCT=" "$(_swap bash "$SCRIPT")"; }
run_test "swap → cswap list" test_bare_lists

test_global_switches_all() {
    assert_eq "CSWAP switch max ACCT=" "$(_swap bash "$SCRIPT" global max)" "the unpin-before-switch chokepoint lives in cswap-fleet.sh (every switch path), swap.sh only names the target"
}
run_test "swap global max → cswap-fleet switch max (chokepoint unpins pinned sessions first)" test_global_switches_all

test_global_force_passes_through() {
    assert_eq "CSWAP switch ultra --force ACCT=" "$(_swap bash "$SCRIPT" global ultra --force)" "--force reaches the chokepoint (live session-mode holder override, 2026-11-11)"
}
run_test "swap global ultra --force → cswap-fleet switch ultra --force" test_global_force_passes_through

test_global_needs_account() {
    local rc out; _swap bash "$SCRIPT" global >/dev/null 2>&1; rc=$?; assert_eq "2" "$rc"
    # B1: `swap global --force` must not degrade into a forced ROTATION (cswap-fleet.sh's target-less path)
    out=$(_swap bash "$SCRIPT" global --force 2>&1); rc=$?; assert_eq "2" "$rc" "an option is not an account"
    assert_not_contains "$out" "CSWAP" "nothing reached the switch path"
}
run_test "swap global without an account (or with an option in its place) → exit 2, no switch" test_global_needs_account

test_confirm() { assert_eq "CSWAP confirm ACCT=" "$(_swap bash "$SCRIPT" confirm)"; }
run_test "swap confirm → cswap confirm" test_confirm

test_session_continue() { assert_eq "AF --account max --continue" "$(_swap bash "$SCRIPT" max)"; }
run_test "swap max → af --account max --continue (agent fleet, this terminal, conversation kept)" test_session_continue

test_session_new() { assert_eq "AF --account max" "$(_swap bash "$SCRIPT" max --new)"; }
run_test "swap max --new → af --account max (fresh conversation)" test_session_new

test_refuses_inside_session() {
    local out rc; out=$(_swap env CLAUDECODE=1 bash "$SCRIPT" max 2>&1); rc=$?
    assert_eq "3" "$rc" "inside a running session swap <acct> must refuse"
    case "$out" in *CSWAP*) echo "cswap was called: $out"; return 1;; esac
    assert_contains "$out" "/exit"
}
run_test "swap max inside a running session refuses and says /exit first" test_refuses_inside_session

test_global_inside_session_ok() { assert_contains "$(_swap env CLAUDECODE=1 bash "$SCRIPT" global ultra)" "CSWAP switch ultra ACCT="; }
run_test "swap global works from inside a session" test_global_inside_session_ok

test_hot_swap_inside_session_with_store() {
    local out rc; out=$(_swap env CLAUDECODE=1 AFLEET_ACCOUNT_STORE=/x/stores/sess-1 bash "$SCRIPT" max 2>&1); rc=$?
    assert_eq "0" "$rc"
    assert_eq "STORE pin max" "$out" "a session with a per-session store hot-swaps in place: no af, no cswap, no restart"
}
run_test "swap max inside an af session (AFLEET_ACCOUNT_STORE set) → store pin max" test_hot_swap_inside_session_with_store

test_new_inside_session_still_refuses() {
    local out rc; out=$(_swap env CLAUDECODE=1 AFLEET_ACCOUNT_STORE=/x/stores/sess-1 bash "$SCRIPT" max --new 2>&1); rc=$?
    assert_eq "3" "$rc" "--new asks for a fresh conversation, which needs a restart"
    assert_not_contains "$out" "STORE pin"
}
run_test "swap max --new inside a session keeps the restart refusal (fresh conversation = restart)" test_new_inside_session_still_refuses

test_dashboard_shows_session_account() {
    assert_eq "STORE status
CSWAP list ACCT=" "$(_swap env CLAUDECODE=1 AFLEET_ACCOUNT_STORE=/x/stores/sess-1 bash "$SCRIPT")"
}
run_test "swap (dashboard) inside an af session prints this session's account first" test_dashboard_shows_session_account

test_dashboard_lists_hotswapped() {
    # Reported 2026-11-08: `swap` in another terminal did not show the session the user had pinned to ultra.
    local out; out=$(_swap env STORE_PINNED=$'l1 ultra /home/x/social\n' bash "$SCRIPT")
    assert_contains "$out" "CSWAP list" "the cswap dashboard still comes first"
    assert_contains "$out" "social → ultra" "each hot-swapped session is listed with its project and account"
}
run_test "swap (any terminal) lists hot-swapped sessions with project and account" test_dashboard_lists_hotswapped

# Night supervisor (2026-11-12): `swap session <project|pid> <acct>` moves ANOTHER running session in place.
test_session_dispatches_pin_pid() {
    local out rc; out=$(_swap env CLAUDECODE=1 bash "$SCRIPT" session alpha ultra 2>&1); rc=$?
    assert_eq "0" "$rc"
    assert_eq "RESOLVE alpha
STORE pin-pid 4242 ultra" "$out" "the target is resolved first, then the store's pin-pid gets the resolved pid"
    out=$(_swap env RESOLVE_PID=777 bash "$SCRIPT" session 777 max 2>&1)
    assert_contains "$out" "STORE pin-pid 777 max" "works from a plain terminal too, and with a pid"
}
run_test "swap session <project|pid> <acct> → resolve, then cc-account-store.sh pin-pid <pid> <acct>" test_session_dispatches_pin_pid

test_session_propagates_store_exit() {
    local rc; _swap env STORE_RC=3 bash "$SCRIPT" session alpha ultra >/dev/null 2>&1; rc=$?
    assert_eq "3" "$rc" "not hot-swappable (exit 3) reaches the caller"
    _swap env STORE_RC=5 bash "$SCRIPT" session alpha ultra >/dev/null 2>&1; rc=$?
    assert_eq "5" "$rc" "stale/borrowed store (exit 5) reaches the caller"
}
run_test "swap session propagates pin-pid's exit code" test_session_propagates_store_exit

test_session_usage_and_resolution_errors() {
    local out rc
    for args in "session" "session alpha" "session alpha --force" "session --force ultra"; do
        out=$(_swap bash "$SCRIPT" $args 2>&1); rc=$?
        assert_eq "2" "$rc" "swap $args → usage error"
        assert_not_contains "$out" "STORE" "swap $args reached nothing"
    done
    out=$(_swap env RESOLVE_FAIL=1 bash "$SCRIPT" session nosuch ultra 2>&1); rc=$?
    assert_eq "2" "$rc" "an unresolvable target → exit 2"
    assert_not_contains "$out" "STORE" "nothing pinned when the target does not resolve"
}
run_test "swap session: missing/option-shaped arguments and an unresolvable target → exit 2, store untouched" test_session_usage_and_resolution_errors

# CFG-1032: the production resolver — its contract (pid on stdout, RS_REASON as "swap: …" on stderr, exit 2) and a
# target recorded in another config dir than the caller's (a project's claude-swap profile, seen from the mirror).
test_session_real_resolver_across_config_dirs() {
    local proc="$TEST_TMPDIR/proc" mirror="$TEST_TMPDIR/mirror" prof="$TEST_TMPDIR/prof" p out rc
    mkdir -p "$mirror/sessions"; p=$(_fake_claude "$proc" "$prof" /home/user/beta)
    out=$(SWAP_REAL_RESOLVE=1 _swap env RS_PROC="$proc" RS_CC_DIR="$mirror" RS_WSL=0 bash "$SCRIPT" session beta max 2>&1); rc=$?
    assert_eq "0" "$rc" "resolved: $out"
    assert_eq "STORE pin-pid $p max" "$out" "the pid read from rs_resolve's stdout reaches pin-pid"
    out=$(SWAP_REAL_RESOLVE=1 _swap env RS_PROC="$proc" RS_CC_DIR="$mirror" RS_WSL=0 bash "$SCRIPT" session nosuch max 2>&1); rc=$?
    echo "  measured: rc=$rc out=$out"
    assert_eq "2" "$rc" "an unresolvable target → exit 2"
    assert_contains "$out" "swap: no live claude session has project 'nosuch'" "RS_REASON reaches stderr"
    assert_not_contains "$out" "STORE" "nothing pinned"
    kill "$p" 2>/dev/null
}
run_test "swap session (CFG-1032): the real resolver finds a session in another config dir; its refusal text reaches stderr" test_session_real_resolver_across_config_dirs

test_help_names_session() { assert_contains "$(_swap bash "$SCRIPT" --help)" "swap session <project|pid> <acct>"; }
run_test "swap --help documents swap session" test_help_names_session

# CFG-1174 D5: on a machine without claude-swap the REAL cswap-fleet.sh (no SWAP_CSWAP stub) refuses with one line
# naming `afx cswap-setup`, and swap.sh hands that line and its exit 2 to the terminal unchanged.
test_global_without_cswap_names_setup_verb() {
    local h="$TEST_TMPDIR/nocswap" out rc; mkdir -p "$h"
    out=$(env -u CLAUDECODE -u AFLEET_ACCOUNT_STORE -u CLAUDE_CONFIG_DIR -u CSWAP_REAL_HOME HOME="$h" CSWAP_BIN="$h/no-cswap" \
        SWAP_AF="$h/af" SWAP_STORE="$h/store" bash "$SCRIPT" global max 2>&1); rc=$?
    assert_eq "2" "$rc" "exit 2 reaches the caller: $out"
    assert_eq "1" "$(printf '%s\n' "$out" | grep -c .)" "one line: $out"
    assert_contains "$out" "claude-swap is not installed"; assert_contains "$out" "afx cswap-setup"
}
run_test "swap global <acct> without claude-swap → exit 2 and the one-line 'afx cswap-setup' hint (real cswap-fleet.sh)" test_global_without_cswap_names_setup_verb

# CFG-1174 D17: native Windows is unmeasured — refuse before af, cswap or the store are touched.
test_native_windows_refused() {
    local out rc; out=$(PLATFORM=windows _swap bash "$SCRIPT" max 2>&1); rc=$?
    assert_eq "2" "$rc"; assert_contains "$out" "Linux/WSL only"
    assert_not_contains "$out" "AF "; assert_not_contains "$out" "CSWAP"; assert_not_contains "$out" "STORE"
    out=$(PLATFORM=windows _swap bash "$SCRIPT" 2>&1); rc=$?
    assert_eq "2" "$rc" "the dashboard too"; assert_not_contains "$out" "CSWAP list"
}
run_test "native Windows (PLATFORM=windows) → exit 2 'Linux/WSL only'; nothing is called" test_native_windows_refused

suite_summary
