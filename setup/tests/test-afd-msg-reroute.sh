#!/usr/bin/env bash
# Tests for global/hooks/lib-afd-msg-reroute.sh — the question reroute (CFG-1039), the late-answer route (CFG-1784) and the
# delivery label, moved unchanged out of lib-afd-msg.sh at its 600-line split (CFG-171, CFG-1788, 2026-12-31). Their
# behaviour is proven through lib-afd-msg.sh by test-afd-forward.sh, test-afd-late-bind.sh, test-afd-late-consent.sh and
# test-afd-typed.sh; this suite pins the module itself: sourcing lib-afd-msg.sh brings its functions, they are defined
# there once, and without the module lib-afd-msg.sh loads nothing (fails closed).
source "$(dirname "$0")/test-helpers.sh"
HOOKS="$REPO_ROOT/global/hooks"
LIB="$HOOKS/lib-afd-msg.sh"
MOD="$HOOKS/lib-afd-msg-reroute.sh"
FUNCS="_afd_fwd_lib afd_delivery_label _afd_question_reroute _afd_late_lib _afd_late_candidate _afd_late_route"
suite_header "lib-afd-msg-reroute.sh (question reroute, late answers, delivery label as a module of lib-afd-msg.sh, CFG-1788)"

test_sourcing_the_lib_defines_the_functions() {
    local out f miss=""
    out=$(bash -c 'source "$1" >/dev/null 2>&1; compgen -A function' _ "$LIB" 2>&1)
    for f in $FUNCS; do grep -qxF "$f" <<< "$out" || miss="$miss $f"; done
    echo "    measured: missing [${miss# }] of $(wc -w <<< "$FUNCS")"
    assert_eq "" "$miss" "every module function is defined after sourcing lib-afd-msg.sh"
}
run_test "sourcing lib-afd-msg.sh defines the reroute functions" test_sourcing_the_lib_defines_the_functions

test_functions_live_only_in_the_module() {
    local re n_mod n_lib
    re="^($(tr ' ' '|' <<< "$FUNCS"))\(\) \{"
    n_mod=$(grep -cE "$re" "$MOD"); n_lib=$(grep -cE "$re" "$LIB")
    echo "    measured: module $n_mod, lib-afd-msg.sh $n_lib"
    assert_eq "$(wc -w <<< "$FUNCS")" "$n_mod" "each is defined in the module" || return 1
    assert_eq "0" "$n_lib" "and none in lib-afd-msg.sh any more"
}
run_test "the functions are defined once, in the module" test_functions_live_only_in_the_module

# A late-answer candidate the module's pure-bash gate rejects never reaches the server; one it accepts does.
test_late_candidate_gate_through_the_lib() {
    local out
    out=$(bash -c 'source "$1" >/dev/null 2>&1
        for t in "1910 2" "#1910: later" "Q-CFG-REL6 2" "hello there"; do _afd_late_candidate "{}" "$t" && echo "y:$t" || echo "n:$t"; done' _ "$LIB")
    echo "    measured: [$(tr '\n' ' ' <<< "$out")]"
    assert_eq $'y:1910 2\ny:#1910: later\ny:Q-CFG-REL6 2\nn:hello there' "$out" "numbers, #N and IDs pass the gate, plain text does not"
}
run_test "the late-answer gate answers as before through lib-afd-msg.sh" test_late_candidate_gate_through_the_lib

_probe() {    # <hooks dir> → "rc=<n> loaded=<x> defined=<names>"
    bash -c 'source "$1/lib-afd-msg.sh" 2>/dev/null; rc=$?; d=""
        for f in afd_route_messages afd_take_messages afd_project_of afd_wake_hint _afd_run_later $2; do declare -F "$f" >/dev/null && d="$d $f"; done
        echo "rc=$rc loaded=${_LIB_AFD_MSG_LOADED:-no} defined=[${d# }]"' _ "$1" "$FUNCS"
}
test_missing_module_fails_closed() {
    local d="$TEST_TMPDIR/hooks" out
    mkdir -p "$d"; cp "$HOOKS"/lib-afd-msg*.sh "$HOOKS/lib-afd-pool.sh" "$HOOKS/lib-portable.sh" "$d/"; rm -f "$d/lib-afd-msg-reroute.sh"
    out=$(_probe "$d"); echo "    measured: $out"
    assert_eq "rc=1 loaded=no defined=[]" "$out" "without the module nothing of lib-afd-msg.sh is loaded" || return 1
    cp "$MOD" "$d/"; out=$(_probe "$d"); echo "    measured with it back: ${out%% defined*}"
    assert_contains "$out" "rc=0 loaded=true" "and with the module back it loads"
}
run_test "fail closed: without the module lib-afd-msg.sh loads nothing" test_missing_module_fails_closed

test_module_is_small_and_parses() {
    local n; n=$(wc -l < "$MOD" | tr -d ' ')
    bash -n "$MOD"; assert_eq 0 $? "bash -n passes" || return 1
    echo "    measured: $n lines"
    [[ "$n" -lt 400 ]]; assert_eq 0 $? "under the 400-line warn line ($n)"
}
run_test "the module parses and stays under 400 lines" test_module_is_small_and_parses

suite_summary
