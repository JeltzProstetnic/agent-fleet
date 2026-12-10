#!/usr/bin/env bash
# The first-run menu (global/foundation/first-run-refinement.md) after the name. Owner feedback 2026-12-10 from a
# colleague's install:
#   "the onboarding must make it clearer that the project kinds box is not required to choose from especially if
#    the user has pre-existing projects (the more common case), at the moment it appears as if one has to choose
#    at least one entry from 1-10."
#   "also this part of the onboarding spans several console screens in length and people dont scroll up. so you
#    should break it up in separate steps."
# Checks the shipped text itself.
source "$(dirname "$0")/test-helpers.sh"

suite_header "first-run menu: short separate steps, project kinds optional"

DOC="$REPO_ROOT/global/foundation/first-run-refinement.md"
FLOW=$(sed -n '/^\*\*Flow:\*\*/,/^### 2c/p' "$DOC")

test_three_separate_steps() {
    local n; n=$(grep -cE '\*\*Step [ABC] ' <<< "$FLOW")
    echo "    measured: $n step headings in the flow"
    assert_eq "3" "$n" "persona, projects and setup are three separate steps" &&
    assert_contains "$FLOW" "one message each" "each step is its own message" &&
    assert_not_contains "$FLOW" "present ALL options in one structured message" "the one long menu is gone"
}
run_test "the menu after the name is three separate steps, one message each" test_three_separate_steps

test_projects_step_is_optional_for_existing_projects() {
    local b; b=$(grep -E '\*\*Step B ' <<< "$FLOW" | tr '[:upper:]' '[:lower:]')
    echo "    measured Step B: [${b:0:160}…]"
    assert_contains "$b" "optional" "the projects step is marked optional" &&
    assert_contains "$b" "already have projects" "it speaks to users with existing projects first" &&
    assert_contains "$b" "nothing to pick" "and says they need not pick a kind"
}
run_test "the projects step is optional and addresses existing projects" test_projects_step_is_optional_for_existing_projects

test_no_menu_block_longer_than_a_screen() {
    local longest; longest=$(awk '/^ *```/{if(inb){if(n>m)m=n;inb=0}else{inb=1;n=0};next} inb{n++} END{print m+0}' <<< "$FLOW")
    echo "    measured: longest fenced menu block in the flow = $longest lines"
    assert_eq "1" "$([ "$longest" -le 12 ] && echo 1 || echo 0)" "no single menu block runs past ~12 lines"
}
run_test "no single menu block in the flow is longer than a screenful" test_no_menu_block_longer_than_a_screen

suite_summary
