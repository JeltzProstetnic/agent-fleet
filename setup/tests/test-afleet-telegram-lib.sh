#!/usr/bin/env bash
# Tests for setup/scripts/afleet-telegram-lib.sh — afleet's Telegram-to-inbox functions, moved unchanged out of afleet-lib.sh
# at its 600-line split (CFG-171, CFG-1799, 2026-12-28). Their behaviour is proven by test-telegram-inbox.sh and
# test-afleet-cfg-held.sh through afleet-lib.sh; this suite pins the module itself: sourcing afleet-lib.sh brings the two
# functions from it, and they are defined there once.
source "$(dirname "$0")/test-helpers.sh"
LIB="$REPO_ROOT/setup/scripts/afleet-lib.sh"
MOD="$REPO_ROOT/setup/scripts/afleet-telegram-lib.sh"
suite_header "afleet-telegram-lib.sh (Telegram-to-inbox as a module of afleet-lib.sh, CFG-1799)"

test_sourcing_the_lib_defines_the_functions() {
    local out
    out=$(bash -c 'source "$1" >/dev/null 2>&1; declare -F telegram_inbox_check _telegram_file_item' _ "$LIB" 2>&1)
    echo "    measured: [$(tr '\n' ' ' <<< "$out")]"
    assert_contains "$out" "telegram_inbox_check" "telegram_inbox_check is defined after sourcing afleet-lib.sh" || return 1
    assert_contains "$out" "_telegram_file_item" "and _telegram_file_item"
}
run_test "sourcing afleet-lib.sh defines the Telegram-to-inbox functions" test_sourcing_the_lib_defines_the_functions

test_functions_live_only_in_the_module() {
    local n_mod n_lib
    n_mod=$(grep -cE '^(telegram_inbox_check|_telegram_file_item)\(\) \{' "$MOD")
    n_lib=$(grep -cE '^(telegram_inbox_check|_telegram_file_item)\(\) \{' "$LIB")
    echo "    measured: module $n_mod, afleet-lib.sh $n_lib"
    assert_eq "2" "$n_mod" "both are defined in the module" || return 1
    assert_eq "0" "$n_lib" "and no longer in afleet-lib.sh"
}
run_test "the two functions are defined once, in the module" test_functions_live_only_in_the_module

suite_summary
