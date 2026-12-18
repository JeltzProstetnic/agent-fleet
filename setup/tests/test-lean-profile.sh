#!/usr/bin/env bash
# CFG-1534 part 1: the SessionStart payload under AFLEET_LOCAL_PROFILE=lean.
#
# Owner (2026-12-14 19:09): "local sessions need leaner startups and leaner context, to avoid
# thinking loops and startup context poisoning with noyb stuff". Fresh sessions on the Z8's
# local model spent their first turns on cfg's TEMPLATE_PUSH_FAILING — a fleet warning that is
# none of a project session's business. Under the lean profile the payload keeps only the
# session's own project fields; without it the payload is byte-identical to before.
#
# The fixture module sets every field family on every channel, in the formats the real checks
# write (" | " joins, continuation segments such as "file:" and "Nd left", one ";" join).
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/test-check-helpers.sh"

suite_header "SessionStart lean profile (CFG-1534)"

ID='HOSTNAME: TEST-BOX | TIME: 10:00 DOW: 3 | PERSONA: TestPersona | SESSION_CONTEXT: blank | HANDOFF: finish slice | file: docs/pending-x.md | resume: run tests | PENDING_FILES: pending-x.md (act) | CARE_LEDGER_OPEN: 1 open'
DELIV='INBOX TASKS for project [INBOX_TYPES: 1 work (promote to backlog)]: - [ ] [work] item one'
W_KEEP_1='ACT_PENDING: These pending files require IMMEDIATE execution before any user task: pending-x.md'
W_KEEP_2='STALE_PENDING: every Tracked-by ID is [x] in backlog.md for: pending-y.md (act)'
W_KEEP_3='SESSION_LOCKED_REMOTE: Project locked by box2'
W_ALL="$W_KEEP_1 | Config repo could not fast-forward — branches may have diverged | TEMPLATE_PUSH_FAILING: template propagation has failed 3 consecutive time(s) | PROPAGATION_DRIFT: 3 file(s) differ | Propagation drift detected at last shutdown: x.sh | FLEET_DRIFT: sub-fleet behind | PROJECT_DRIFT: conformance drift | TMP_LINT (CFG-490): tmp/a.txt | TMP_SWEEP: 4 file(s) | Documents found in project tmp/ dirs: a.pdf | Upstream dependency check: claude-code 9.9 | Unmerged branches detected: mobile/x | INBOX_OVERSIZE: corpus large | INBOX_STALE: 3 open inbox item(s) | [ESCALATE] Cross-project inbox: 2 items older than 14 days | $W_KEEP_2 | $W_KEEP_3;PLUGIN_INTEGRITY: plugin cache missing"
I_ALL='Cross-project inbox: 5 task(s) for other projects (total: 6) | INBOX TASKS for CHILD project(s) — report these to the user but do NOT delete them: kid (1 item(s)): foo | other (2 item(s)): bar | DEADLINE: 3d left (2026-12-21) other: thing | 9d left (2026-12-27) kid: y | PROJECT_KNOWLEDGE: a.md, b.md | SIBLING_SESSION: none | FMS: 2 file(s) pending classification | UN_PRESENT: docs/user-needs.md | AZURE_AI: send every job | PROJECT_DRIFT: drift in inbox channel | KB_UNCHECKED: kb | TIP: Type cls'

_patched_fixture() {
    local config_repo="$TEST_TMPDIR/config-repo" mock_home="$TEST_TMPDIR/home"
    local project_dir="$TEST_TMPDIR/project" checks_dir="$TEST_TMPDIR/checks"
    mkdir -p "$mock_home/.claude" "$project_dir" "$checks_dir"
    [ -d "$config_repo" ] || create_mock_config_repo "$config_repo"
    {
        printf 'IDENTITY_MSG=%q\n' "$ID"
        printf 'INBOX_DELIVERY=%q\n' "$DELIV"
        printf 'WARNINGS=%q\n' "$W_ALL"
        printf 'INBOX_MSG=%q\n' "$I_ALL"
    } > "$checks_dir/01-fixture.sh"
    local patched
    patched=$(create_patched_script "$config_repo" "$mock_home" "$project_dir")
    sed -i "s|^export CONFIG_CHECK_DIR=.*|export CONFIG_CHECK_DIR=\"$checks_dir\"|" "$patched"
    # Deployed layout: the lib sits beside config-check.sh in the hooks dir.
    cp "$REPO_ROOT/global/hooks/lib-lean-profile.sh" "$(dirname "$patched")/"
    echo "$patched"
}

_ctx_with_profile() {   # _ctx_with_profile <profile|-> — "-" = variable unset
    local patched; patched=$(_patched_fixture)
    if [ "$1" = "-" ]; then
        extract_additional_context "$(env -u AFLEET_LOCAL_PROFILE bash "$patched" 2>/dev/null)"
    else
        extract_additional_context "$(AFLEET_LOCAL_PROFILE="$1" bash "$patched" 2>/dev/null)"
    fi
}

test_no_profile_payload_unchanged() {
    local ctx expected
    ctx=$(_ctx_with_profile -)
    expected="$ID | $DELIV | WARNING: $W_ALL Tell the user about this issue immediately before doing any other work. | $I_ALL"
    assert_eq "$expected" "$ctx" "without the profile the payload must be byte-identical to the unfiltered assembly"
}
run_test "no profile: payload byte-identical to the unfiltered assembly" test_no_profile_payload_unchanged

test_other_profiles_unchanged() {
    local base
    base=$(_ctx_with_profile -)
    assert_eq "$base" "$(_ctx_with_profile readonly)" "readonly profile must not filter" || return 1
    assert_eq "$base" "$(_ctx_with_profile fleet)" "fleet profile must not filter" || return 1
    assert_eq "$base" "$(_ctx_with_profile '')" "an empty profile must not filter"
}
run_test "other profiles (readonly, fleet, empty): payload unchanged" test_other_profiles_unchanged

test_lean_keeps_exactly_the_allowed_fields() {
    local ctx expected
    ctx=$(_ctx_with_profile lean)
    expected="$ID | $DELIV | WARNING: $W_KEEP_1 | $W_KEEP_2 | $W_KEEP_3 Tell the user about this issue immediately before doing any other work. | PROJECT_KNOWLEDGE: a.md, b.md | SIBLING_SESSION: none | UN_PRESENT: docs/user-needs.md"
    assert_eq "$expected" "$ctx" "lean must keep exactly identity, own inbox, own pending/lock lines, knowledge, UN"
}
run_test "lean: keeps exactly the session's own project fields" test_lean_keeps_exactly_the_allowed_fields

test_lean_drops_every_fleet_family() {
    local ctx f
    ctx=$(_ctx_with_profile lean)
    for f in TEMPLATE_PUSH_FAILING PROPAGATION_DRIFT "Propagation drift" FLEET_DRIFT PROJECT_DRIFT TMP_LINT TMP_SWEEP \
             "Documents found" "Upstream dependency" "Unmerged branches" INBOX_OVERSIZE INBOX_STALE ESCALATE \
             "Cross-project inbox" "CHILD project" "kid (1 item" DEADLINE "9d left" "could not fast-forward" \
             PLUGIN_INTEGRITY "FMS:" AZURE_AI KB_UNCHECKED "TIP:"; do
        assert_not_contains "$ctx" "$f" "lean must drop '$f'" || return 1
    done
}
run_test "lean: drops fleet warnings, escalation, other projects' inbox/deadlines, drift, tmp, upstream" test_lean_drops_every_fleet_family

test_lean_keeps_handoff_continuations() {
    local ctx
    ctx=$(_ctx_with_profile lean)
    assert_contains "$ctx" "HANDOFF: finish slice | file: docs/pending-x.md | resume: run tests" "HANDOFF keeps its file:/resume: parts"
}
run_test "lean: HANDOFF keeps its file: and resume: parts" test_lean_keeps_handoff_continuations

# The own project's crash note (checks/02-session-state.sh) is the session's own recovery state, not fleet news.
test_lean_keeps_own_crash_note() {
    source "$REPO_ROOT/global/hooks/lib-lean-profile.sh"
    local out
    out=$(printf '%s' 'Previous session may have ended unexpectedly (session-context.md not rotated) | TEMPLATE_PUSH_FAILING: cfg' | lean_filter)
    assert_contains "$out" "Previous session may have ended unexpectedly" "the own project's crash note is kept"
    assert_not_contains "$out" "TEMPLATE_PUSH_FAILING" "the fleet line beside it is still dropped"
}
run_test "lean: keeps the own project's 'Previous session may have ended unexpectedly' note" test_lean_keeps_own_crash_note

test_lean_only_fleet_warnings_means_no_warning_block() {
    local patched ctx
    W_ALL='TEMPLATE_PUSH_FAILING: x | FLEET_DRIFT: y'
    patched=$(_patched_fixture)
    ctx=$(extract_additional_context "$(AFLEET_LOCAL_PROFILE=lean bash "$patched" 2>/dev/null)")
    assert_not_contains "$ctx" "WARNING:" "no WARNING block when every warning is dropped" || return 1
    assert_not_contains "$ctx" "Tell the user" "no tell-the-user tail when every warning is dropped" || return 1
    assert_contains "$ctx" "HOSTNAME: TEST-BOX" "identity still leads"
}
run_test "lean: only fleet warnings → no WARNING block at all" test_lean_only_fleet_warnings_means_no_warning_block

# The product, not a stand-in: the REAL session-state check (06a + lib-pending-files) writes
# ACT_PENDING into WARNINGS beside a fleet warning; lean must keep the one and drop the other.
test_lean_with_real_session_state_check() {
    local base="$TEST_TMPDIR/real" patched ctx
    local config_repo="$base/config-repo" mock_home="$base/home" project_dir="$base/project" checks_dir="$base/checks"
    mkdir -p "$mock_home/.claude" "$project_dir/docs" "$checks_dir"
    create_mock_config_repo "$config_repo"
    printf '<!-- Action: act -->\n# do it\n' > "$project_dir/docs/pending-now.md"
    printf 'task: true\ndescription: carry on\nfile: docs/pending-now.md\n' > "$project_dir/next-session-task.md"
    cp "$REPO_ROOT/global/hooks/checks/06a-session-state.sh" "$checks_dir/"
    cp "$REPO_ROOT"/global/hooks/lib-pending-{files,due,work}.sh "$base/"
    printf 'WARNINGS="${WARNINGS:+$WARNINGS | }TEMPLATE_PUSH_FAILING: cfg push failing"\n' > "$checks_dir/99-fleet.sh"
    patched=$(create_patched_script "$config_repo" "$mock_home" "$project_dir")
    sed -i "s|^export CONFIG_CHECK_DIR=.*|export CONFIG_CHECK_DIR=\"$checks_dir\"|" "$patched"
    cp "$REPO_ROOT/global/hooks/lib-lean-profile.sh" "$(dirname "$patched")/"
    ctx=$(extract_additional_context "$(AFLEET_LOCAL_PROFILE=lean bash "$patched" 2>/dev/null)")
    assert_contains "$ctx" "ACT_PENDING: These pending files require IMMEDIATE execution before any user task: pending-now.md" "real ACT_PENDING kept" || return 1
    assert_contains "$ctx" "HANDOFF: carry on | file: docs/pending-now.md" "real HANDOFF kept" || return 1
    assert_contains "$ctx" "PENDING_FILES: pending-now.md" "real PENDING_FILES kept" || return 1
    assert_not_contains "$ctx" "TEMPLATE_PUSH_FAILING" "fleet warning dropped"
}
run_test "lean + the real session-state check: ACT_PENDING/HANDOFF/PENDING_FILES kept, fleet warning dropped" test_lean_with_real_session_state_check

suite_summary
