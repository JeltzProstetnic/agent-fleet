#!/usr/bin/env bash
# Tests for setup/scripts/afleet-pre.sh — afleet's picker, pre-flights, repo pre-pull, worktree helper and session-lock
# acquisition, moved unchanged out of afleet.sh at its 600-line split (CFG-171, CFG-1799, 2026-12-28). Their behaviour is
# proven through afleet.sh by test-afleet*.sh; this suite pins the module itself: it parses, sourcing it alone defines its
# functions without running anything, they are defined there once and no longer in afleet.sh, and afleet.sh loads it
# behind a syntax guard that falls back to the degraded launch.
source "$(dirname "$0")/test-helpers.sh"
AFLEET="$REPO_ROOT/setup/scripts/afleet.sh"
MOD="$REPO_ROOT/setup/scripts/afleet-pre.sh"
FUNCS=(run_picker run_model_picker steamos_preflight afleet_check_binaries pre_pull_all_repos
       _create_worktree_and_retarget _afleet_explain_private_copy _afleet_tmux_attach afleet_acquire_session_lock)
suite_header "afleet-pre.sh (picker, pre-flights and session lock as a module of afleet.sh, CFG-1799)"

test_module_parses() {
    bash -n "$MOD" 2>&1
    assert_eq "0" "$?" "bash -n afleet-pre.sh"
}
run_test "afleet-pre.sh parses" test_module_parses

test_sourcing_defines_without_running() {
    local out
    out=$(bash -c 'source "$1" 2>&1; shift; declare -F "$@" | wc -l' _ "$MOD" "${FUNCS[@]}" 2>&1)
    echo "    measured: [$(tr '\n' ' ' <<< "$out")]"
    assert_eq "${#FUNCS[@]}" "$out" "sourcing the module alone defines all ${#FUNCS[@]} functions and prints nothing"
}
run_test "sourcing afleet-pre.sh defines its functions and runs nothing" test_sourcing_defines_without_running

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
    grep -qE 'bash -n "\$_AFLEET_DIR/afleet-pre\.sh"' "$AFLEET" \
        || { echo "    afleet.sh has no bash -n guard for afleet-pre.sh"; return 1; }
    grep -qE 'source "\$_AFLEET_DIR/afleet-pre\.sh" \|\| _fallback_launch' "$AFLEET" \
        || { echo "    afleet.sh does not fall back when sourcing afleet-pre.sh fails"; return 1; }
}
run_test "afleet.sh loads afleet-pre.sh behind a syntax guard with a fallback" test_afleet_loads_it_guarded

suite_summary
