#!/usr/bin/env bash
# Tests for global/hooks/lib-afd-msg-modes.sh — the Telegram mode commands (afk / dnd / care off / loop off / re-ask), the
# fleet events and the deferred commands, moved unchanged out of lib-afd-msg.sh at its 600-line split (CFG-171, CFG-1788,
# 2026-12-31). Their behaviour is proven through lib-afd-msg.sh by test-afd-msg-lib.sh, test-afd-dnd-hooks.sh,
# test-afd-asked.sh, test-care.sh and test-dnd-loop.sh; this suite pins the module itself: sourcing lib-afd-msg.sh brings
# its functions, they are defined there once, and without the module lib-afd-msg.sh loads nothing (fails closed).
source "$(dirname "$0")/test-helpers.sh"
HOOKS="$REPO_ROOT/global/hooks"
LIB="$HOOKS/lib-afd-msg.sh"
MOD="$HOOKS/lib-afd-msg-modes.sh"
FUNCS="_afd_afk_switch _afd_dnd_switch _afd_care_off _afd_fleet_care_lib _afd_fleet_log _afd_csv _afd_fleet_dnd_end _afd_fleet_care_on _afd_fleet_care_threshold _afd_fleet_events _afd_loop_off _afd_parked_lib _afd_dnd_end _afd_asked_lib _afd_reask _afd_run_later"
suite_header "lib-afd-msg-modes.sh (Telegram mode commands as a module of lib-afd-msg.sh, CFG-1788)"

test_sourcing_the_lib_defines_the_functions() {
    local out f miss=""
    out=$(bash -c 'source "$1" >/dev/null 2>&1; compgen -A function' _ "$LIB" 2>&1)
    for f in $FUNCS; do grep -qxF "$f" <<< "$out" || miss="$miss $f"; done
    echo "    measured: missing [${miss# }] of $(wc -w <<< "$FUNCS")"
    assert_eq "" "$miss" "every module function is defined after sourcing lib-afd-msg.sh"
}
run_test "sourcing lib-afd-msg.sh defines the mode-command functions" test_sourcing_the_lib_defines_the_functions

test_functions_live_only_in_the_module() {
    local re n_mod n_lib
    re="^($(tr ' ' '|' <<< "$FUNCS"))\(\) \{"
    n_mod=$(grep -cE "$re" "$MOD"); n_lib=$(grep -cE "$re" "$LIB")
    echo "    measured: module $n_mod, lib-afd-msg.sh $n_lib"
    assert_eq "$(wc -w <<< "$FUNCS")" "$n_mod" "each is defined in the module" || return 1
    assert_eq "0" "$n_lib" "and none in lib-afd-msg.sh any more"
}
run_test "the functions are defined once, in the module" test_functions_live_only_in_the_module

# Fail closed: a hooks dir without the module (or with a module that breaks mid-way) must look like a dir without
# lib-afd-msg.sh at all — rc 1, no guard, no routing function, and no function of any part left half-loaded.
_probe() {    # <hooks dir> → "rc=<n> loaded=<x> defined=<names>"
    bash -c 'source "$1/lib-afd-msg.sh" 2>/dev/null; rc=$?; d=""
        for f in afd_route_messages afd_take_messages afd_project_of afd_delivery_label afd_wake_hint $2; do declare -F "$f" >/dev/null && d="$d $f"; done
        echo "rc=$rc loaded=${_LIB_AFD_MSG_LOADED:-no} defined=[${d# }]"' _ "$1" "$FUNCS _afd_late_route afd_wake_hint"
}
test_missing_module_fails_closed() {
    local d="$TEST_TMPDIR/hooks" out
    mkdir -p "$d"; cp "$HOOKS"/lib-afd-msg*.sh "$HOOKS/lib-afd-pool.sh" "$HOOKS/lib-portable.sh" "$d/"; rm -f "$d/lib-afd-msg-modes.sh"
    out=$(_probe "$d"); echo "    measured: $out"
    assert_eq "rc=1 loaded=no defined=[]" "$out" "without the module nothing of lib-afd-msg.sh is loaded" || return 1
    cp "$MOD" "$d/"; out=$(_probe "$d"); echo "    measured with it back: ${out%% defined*}"
    assert_contains "$out" "rc=0 loaded=true" "and with the module back it loads"
}
run_test "fail closed: without the module lib-afd-msg.sh loads nothing" test_missing_module_fails_closed

test_broken_module_leaves_nothing_half_loaded() {
    local d="$TEST_TMPDIR/hooks-broken" out
    mkdir -p "$d"; cp "$HOOKS"/lib-afd-msg*.sh "$HOOKS/lib-afd-pool.sh" "$HOOKS/lib-portable.sh" "$d/"
    { cat "$MOD"; printf '\nbroken() {\n'; } > "$d/lib-afd-msg-modes.sh"   # every function parsed, then a syntax error
    out=$(_probe "$d"); echo "    measured: $out"
    assert_eq "rc=1 loaded=no defined=[]" "$out" "a module failing after its functions are defined leaves none of them"
}
run_test "fail closed: a module that fails mid-way leaves no function behind" test_broken_module_leaves_nothing_half_loaded

test_module_is_small_and_parses() {
    local n; n=$(wc -l < "$MOD" | tr -d ' ')
    bash -n "$MOD"; assert_eq 0 $? "bash -n passes" || return 1
    echo "    measured: $n lines"
    [[ "$n" -lt 400 ]]; assert_eq 0 $? "under the 400-line warn line ($n)"
}
run_test "the module parses and stays under 400 lines" test_module_is_small_and_parses

suite_summary
