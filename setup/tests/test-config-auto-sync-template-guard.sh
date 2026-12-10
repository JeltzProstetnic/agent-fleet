#!/usr/bin/env bash
# Tests for config-auto-sync.sh — Phase 3 never pushes the config repo to the public agent-fleet
# template (CFG-1417). A one-line install left origin = the template for fetch and push; this
# phase committed the user's profile, personas and session log and pushed them. The stand-in for
# the template is a local bare repo whose path ends in the template's owner/name.
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
source "$REPO_ROOT/setup/tests/test-helpers.sh"
source "$REPO_ROOT/setup/tests/test-config-auto-sync-helpers.sh"
# shellcheck source=../../global/hooks/lib-template-remote.sh
source "$REPO_ROOT/global/hooks/lib-template-remote.sh"

suite_header "config-auto-sync.sh (CFG-1417: no push to the public template)"

# _cfg_on <remote-path> → $CFG, a mock config repo whose origin is <remote-path>, stubs committed
# and pushed (the starting state: nothing unpushed)
_cfg_on() {
    CFG="$TEST_TMPDIR/config-repo"; PROJ="$TEST_TMPDIR/project"; MH="$TEST_TMPDIR/home"
    mkdir -p "$PROJ" "$MH"
    create_mock_config_repo "$CFG"
    create_tracked_repo_main "$CFG" "$1"
    (cd "$CFG" && git add -A && git commit -m "add stubs" >/dev/null 2>&1 && git push origin main >/dev/null 2>&1)
}
_template_path() { printf '%s/%s.git\n' "$TEST_TMPDIR" "${TEMPLATE_PUBLIC_URL#https://}"; }
_detail() { grep '^detail=' "$CFG/.sync-failed" 2>/dev/null | cut -d= -f2- || true; }
_run_hook() { run_hook "$(create_patched_hook "$CFG" "$PROJ" "$MH")" || true; }

test_commit_is_kept_local_when_origin_is_the_template() {
    local tpl before_remote before after_remote after
    tpl=$(_template_path); _cfg_on "$tpl"
    before_remote=$(git -C "$tpl" rev-parse main); before=$(git -C "$CFG" rev-list --count HEAD)
    create_session_files "$CFG" "private: my user profile"
    _run_hook
    after_remote=$(git -C "$tpl" rev-parse main); after=$(git -C "$CFG" rev-list --count HEAD)
    echo "    local commits +$((after - before)) | template moved: $([ "$before_remote" = "$after_remote" ] && echo no || echo YES) | detail: $(_detail)"
    assert_eq "1" "$((after - before))" "the session is still committed locally"
    assert_eq "$before_remote" "$after_remote" "nothing reached the template"
    assert_contains "$(_detail)" "public agent-fleet template" "one clear line says why"
}
run_test "a commit is kept local when origin is the public template" test_commit_is_kept_local_when_origin_is_the_template

test_unpushed_commits_are_not_pushed_to_the_template() {
    local tpl before_remote after_remote
    tpl=$(_template_path); _cfg_on "$tpl"
    git -C "$CFG" commit -q --allow-empty -m "Auto-sync: earlier shutdown, push failed"
    before_remote=$(git -C "$tpl" rev-parse main)
    _run_hook
    after_remote=$(git -C "$tpl" rev-parse main)
    echo "    template moved: $([ "$before_remote" = "$after_remote" ] && echo no || echo YES) | detail: $(_detail)"
    assert_eq "$before_remote" "$after_remote" "the unpushed commit did not reach the template"
    assert_contains "$(_detail)" "public agent-fleet template" "one clear line says why"
}
run_test "unpushed commits (nothing new to commit) are not pushed to the template either" test_unpushed_commits_are_not_pushed_to_the_template

test_disabled_push_url_gets_a_clear_line() {
    local tpl
    tpl=$(_template_path); _cfg_on "$tpl"
    git -C "$CFG" remote set-url --push origin "$TEMPLATE_NO_PUSH_URL"
    create_session_files "$CFG" "private"
    _run_hook
    echo "    detail: $(_detail)"
    assert_contains "$(_detail)" "pushing 'origin' is disabled" "the line explains the disabled push URL"
    assert_not_contains "$(_detail)" "remote-no-push" "instead of git's helper error"
}
run_test "a disabled push URL gets the clear line, not git's error" test_disabled_push_url_gets_a_clear_line

test_no_origin_after_the_rename() {
    local tpl n
    tpl=$(_template_path); _cfg_on "$tpl"
    git -C "$CFG" remote rename origin upstream
    git -C "$CFG" remote set-url --push upstream "$TEMPLATE_NO_PUSH_URL"
    create_session_files "$CFG" "private"
    _run_hook
    n=$(grep -c '^detail=' "$CFG/.sync-failed" 2>/dev/null || echo 0)
    echo "    detail lines: $n | detail: $(_detail)"
    assert_contains "$(_detail)" "no remote 'origin'" "the line says there is no private remote yet"
    assert_eq "1" "$n" "one line"
}
run_test "a fresh install (template renamed to upstream, no origin) gets one clear line" test_no_origin_after_the_rename

test_missing_library_fails_closed() {
    local priv="$TEST_TMPDIR/someuser/my-fleet.git" patched before_remote after_remote
    _cfg_on "$priv"
    before_remote=$(git -C "$priv" rev-parse main)
    create_session_files "$CFG" "private"
    patched=$(create_patched_hook "$CFG" "$PROJ" "$MH")
    rm -f "$(dirname "$patched")/lib-template-remote.sh"
    run_hook "$patched" || true
    after_remote=$(git -C "$priv" rev-parse main)
    echo "    remote moved: $([ "$before_remote" = "$after_remote" ] && echo no || echo YES) | detail: $(_detail)"
    assert_eq "$before_remote" "$after_remote" "without the library nothing is pushed"
    assert_contains "$(_detail)" "lib-template-remote.sh" "and the line names the missing library"
}
run_test "without lib-template-remote.sh the hook pushes nothing (fail closed)" test_missing_library_fails_closed

test_private_origin_still_pushes() {
    local priv="$TEST_TMPDIR/someuser/my-fleet.git" before_remote after_remote
    _cfg_on "$priv"
    before_remote=$(git -C "$priv" rev-parse main)
    create_session_files "$CFG" "private"
    _run_hook
    after_remote=$(git -C "$priv" rev-parse main)
    echo "    remote moved: $([ "$before_remote" = "$after_remote" ] && echo no || echo yes) | marker: $([ -e "$CFG/.sync-failed" ] && echo present || echo none)"
    assert_neq "$before_remote" "$after_remote" "a private origin receives the push"
    assert_file_not_exists "$CFG/.sync-failed" "with no failure recorded"
}
run_test "a private origin still receives the push" test_private_origin_still_pushes

suite_summary
