#!/usr/bin/env bash
# The first-run menu (global/foundation/first-run-refinement.md) must not read as if one of the numbered
# project kinds had to be picked. Owner feedback 2026-12-10 from a colleague's install: "the onboarding must
# make it clearer that the project kinds box is not required to choose from especially if the user has
# pre-existing projects (the more common case), at the moment it appears as if one has to choose at least one
# entry from 1-10." Checks the shipped text itself.
source "$(dirname "$0")/test-helpers.sh"

suite_header "first-run menu: project kinds are optional"

DOC="$REPO_ROOT/global/foundation/first-run-refinement.md"
MENU=$(sed -n '/^```$/,/^```$/p' "$DOC" | head -40)

test_projects_block_says_optional_and_names_existing_projects() {
    local line; line=$(grep -i "project" <<< "$MENU" | head -3 | tr '\n' ' ' | tr '[:upper:]' '[:lower:]')
    echo "    measured project lines: [$line]"
    assert_contains "$line" "optional" "the projects block says it is optional" &&
    assert_contains "$line" "already" "and speaks to users who already have projects"
}
run_test "the projects block is marked optional and addresses existing projects" test_projects_block_says_optional_and_names_existing_projects

test_closing_line_does_not_demand_a_number() {
    local close; close=$(grep -i "^Pick " <<< "$MENU")
    echo "    measured closing line: [$close]"
    assert_not_contains "$close" "numbers for projects" "the old wording that reads as a required pick is gone" &&
    assert_contains "$close" "only" "numbers are only for NEW projects"
}
run_test "the closing line does not demand a project number" test_closing_line_does_not_demand_a_number

suite_summary
