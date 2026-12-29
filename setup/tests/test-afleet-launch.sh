#!/usr/bin/env bash
# Tests for setup/scripts/afleet-launch.sh — afleet's launch_mclaude and its helpers, moved unchanged out of afleet.sh at
# its 600-line split (CFG-171, CFG-1799, 2026-12-28). Their behaviour is proven through afleet.sh by test-afleet*.sh; this
# suite pins the module itself: it parses, sourcing it alone defines its functions without running anything, they are
# defined there once and no longer in afleet.sh, and afleet.sh loads it behind a syntax guard that falls back to the
# degraded launch.
source "$(dirname "$0")/test-helpers.sh"
AFLEET="$REPO_ROOT/setup/scripts/afleet.sh"
MOD="$REPO_ROOT/setup/scripts/afleet-launch.sh"
FUNCS=(afleet_release_dry_run_locks _afleet_cc_extra_args _afleet_ide_preflight_note _afleet_resolve_launcher launch_mclaude)
suite_header "afleet-launch.sh (launch_mclaude as a module of afleet.sh, CFG-1799)"

test_module_parses() {
    bash -n "$MOD" 2>&1
    assert_eq "0" "$?" "bash -n afleet-launch.sh"
}
run_test "afleet-launch.sh parses" test_module_parses

test_sourcing_defines_without_running() {
    local out
    out=$(bash -c 'source "$1" 2>&1; shift; declare -F "$@" | wc -l' _ "$MOD" "${FUNCS[@]}" 2>&1)
    echo "    measured: [$(tr '\n' ' ' <<< "$out")]"
    assert_eq "${#FUNCS[@]}" "$out" "sourcing the module alone defines all ${#FUNCS[@]} functions and prints nothing"
}
run_test "sourcing afleet-launch.sh defines its functions and runs nothing" test_sourcing_defines_without_running

test_functions_live_only_in_the_module() {
    local re n_mod n_main
    re="^($(IFS='|'; echo "${FUNCS[*]}"))\(\) \{"
    n_mod=$(grep -cE "$re" "$MOD")
    n_main=$(grep -cE "$re" "$AFLEET")
    echo "    measured: module $n_mod, afleet.sh $n_main"
    assert_eq "${#FUNCS[@]}" "$n_mod" "all are defined in the module" || return 1
    assert_eq "0" "$n_main" "and none in afleet.sh"
}
run_test "the functions are defined once, in the module" test_functions_live_only_in_the_module

test_afleet_loads_it_guarded() {
    grep -qE 'bash -n "\$_AFLEET_DIR/afleet-launch\.sh"' "$AFLEET" \
        || { echo "    afleet.sh has no bash -n guard for afleet-launch.sh"; return 1; }
    grep -qE 'source "\$_AFLEET_DIR/afleet-launch\.sh" \|\| _fallback_launch' "$AFLEET" \
        || { echo "    afleet.sh does not fall back when sourcing afleet-launch.sh fails"; return 1; }
}
run_test "afleet.sh loads afleet-launch.sh behind a syntax guard with a fallback" test_afleet_loads_it_guarded

suite_summary
