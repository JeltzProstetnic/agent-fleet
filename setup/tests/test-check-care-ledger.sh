#!/usr/bin/env bash
# Tests for check 6e: the caretaker's open ledger items at SessionStart (CFG-1467).
# A caretaker that restarts (cls under care, CFG-1330) or simply lost the thread must see its conditional
# orders before its first turn: one CARE_LEDGER_OPEN line, only in the project that is the caretaker
# (~/.afd-care's project field), read from the newest docs/pending-care-*.md with Action: present. In the
# identity part of the payload (never spilled), capped. TDD: written before the implementation.
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/test-check-helpers.sh"

suite_header "config-check.sh: the caretaker's ledger (check 6e, CFG-1467)"

_cl_setup() {
    local config_repo="$TEST_TMPDIR/config-repo"
    local mock_home="$TEST_TMPDIR/home"
    local project_dir="$TEST_TMPDIR/project"
    mkdir -p "$mock_home/.claude" "$project_dir/docs"
    create_mock_config_repo "$config_repo"
    touch "$config_repo/CLAUDE.md"
    ln -sf "$config_repo/CLAUDE.md" "$mock_home/.claude/CLAUDE.md"
    create_mock_plugin_files "$mock_home"
    create_patched_script "$config_repo" "$mock_home" "$project_dir"
}
# care <project> — the care state line, caretaker = that project (active, pid 4242)
care() { printf 'active 1700000000 4242 %s sess-c 75\n' "$1" > "$TEST_TMPDIR/home/.afd-care"; }
# pending <basename> <action> [item lines…]
pending() {
    local f="$TEST_TMPDIR/project/docs/$1" action="$2"; shift 2
    { printf '<!-- Action: %s -->\n<!-- Work: stage=care; status=open; next=watch; approved=2026-12-12 owner -->\n<!-- Tracked-by: CFG-1467 -->\n\n# Care fixture\n\n' "$action"
      (( $# )) && { printf '## Ledger — conditional orders\n'; printf '%s\n' "$@"; printf '\n'; }
      printf '## Log\n- [x] armed\n'; } > "$f"
}
_cl_field() { printf '%s' "$1" | grep -oE 'CARE_LEDGER_OPEN:[^|]*' | head -1; }

test_caretaker_sees_open_items() {
    local patched; patched=$(_cl_setup)
    care project
    pending pending-care-2026-12-12.md present \
        '- ~~L-1~~ done 14:05 (briefed) · trigger: sessions up · action: brief each · order: owner: start them' \
        '- L-4 · trigger: 19:00 or the owner'"'"'s word · action: check with the owner before long PC jobs · order: owner: until 19:00' \
        '- L-5 · trigger: primary 7d >= 97 % · action: PAUSE all work — tell the owner on Telegram · order: owner 18:26: "pause at 97"'
    pending pending-care-2026-12-11.md reference '- L-1 · trigger: old · action: old · order: old'
    local output field
    output=$(run_hook "$patched")
    field=$(_cl_field "$output")
    assert_contains "$field" "CARE_LEDGER_OPEN: 2 open" "the count of open items (payload: ${output:0:600})" || return 1
    assert_contains "$field" "pending-care-2026-12-12.md" "names the ledger file — the present one, not the newer-by-date reference" || return 1
    assert_contains "$field" "L-4" "lists the open ids" || return 1
    assert_contains "$field" "L-5" || return 1
    assert_contains "$field" "primary 7d >= 97 %" "with each item's trigger" || return 1
    assert_contains "$field" "PAUSE all work" "and its action" || return 1
    assert_not_contains "$field" "L-1" "a struck item is not open"
    assert_contains "$field" "afx care ledger" "and names the command that keeps it"
    # identity part: before the WARNING / inbox fields of the payload, so a spill never drops it
    local ctx; ctx=$(extract_additional_context "$output")
    assert_eq "1" "$(awk -v a="$(printf '%s' "$ctx" | grep -bo 'CARE_LEDGER_OPEN:' | head -1 | cut -d: -f1)" -v b="$(printf '%s' "$ctx" | grep -bo 'TMUX_ACTIVE:\|TIP:\|WARNING:' | head -1 | cut -d: -f1)" 'BEGIN { print (a != "" && (b == "" || a + 0 < b + 0)) ? 1 : 0 }')" "the line sits in the identity part, before the INBOX/WARNING fields (ctx: ${ctx:0:400})"
}
run_test "check 6e: the caretaker project sees CARE_LEDGER_OPEN with count, file, ids, triggers and actions" test_caretaker_sees_open_items

test_silent_when_not_caretaker_or_nothing_open() {
    local patched; patched=$(_cl_setup)
    pending pending-care-2026-12-12.md present '- L-4 · trigger: at 19:00 2026-12-12 · action: x · order: owner: y'
    local output
    output=$(run_hook "$patched")
    assert_not_contains "$output" "CARE_LEDGER_OPEN" "care off (no state file): silent" || return 1
    care alpha
    output=$(run_hook "$patched")
    assert_not_contains "$output" "CARE_LEDGER_OPEN" "another project is the caretaker: silent" || return 1
    care project
    pending pending-care-2026-12-12.md present '- ~~L-4~~ done 19:03 · trigger: at 19:00 2026-12-12 · action: x · order: owner: y'
    output=$(run_hook "$patched")
    assert_not_contains "$output" "CARE_LEDGER_OPEN" "the caretaker with every item struck: silent" || return 1
    pending pending-care-2026-12-12.md present
    output=$(run_hook "$patched")
    assert_not_contains "$output" "CARE_LEDGER_OPEN" "a care file without a ledger: silent" || return 1
    rm -f "$TEST_TMPDIR/project/docs/pending-care-2026-12-12.md"
    output=$(run_hook "$patched")
    assert_not_contains "$output" "CARE_LEDGER_OPEN" "no care pending file: silent"
    printf 'garbage line\n' > "$TEST_TMPDIR/home/.afd-care"
    pending pending-care-2026-12-12.md present '- L-4 · trigger: at 19:00 2026-12-12 · action: x · order: owner: y'
    output=$(run_hook "$patched")
    assert_not_contains "$output" "CARE_LEDGER_OPEN" "a malformed care file (care off) is silent"
}
run_test "check 6e: silent when care is off, another project is the caretaker, or nothing is open" test_silent_when_not_caretaker_or_nothing_open

test_line_is_capped() {
    local patched; patched=$(_cl_setup)
    care project
    local long; long=$(printf 'word%.0s ' $(seq 1 120))
    pending pending-care-2026-12-12.md present \
        "- L-1 · trigger: $long · action: $long · order: $long" \
        "- L-2 · trigger: $long · action: $long · order: $long" \
        "- L-3 · trigger: $long · action: $long · order: $long"
    local output field
    output=$(run_hook "$patched")
    field=$(_cl_field "$output")
    assert_contains "$field" "CARE_LEDGER_OPEN: 3 open" "three open items (field: ${field:0:200})" || return 1
    assert_eq "1" "$(( ${#field} <= 600 ))" "the line stays under 600 chars with 1.8 KB of item text (measured ${#field})"
    assert_contains "$field" "L-3" "every id is still named"
}
run_test "check 6e: the line is capped — ids always, triggers and actions shortened" test_line_is_capped

suite_summary
