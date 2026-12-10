#!/usr/bin/env bash
# Tests for git-sync-check.sh — the config repo never pushes to the public agent-fleet template
# (CFG-1417). Session start pushes in two places a template user hits: the recovery commit of an
# interrupted rotation, and the rebased Auto-sync commits of a diverged repo (force-with-lease).
# The template's own maintenance checkout, which is not the config repo, keeps pushing.
# Local bare repos only; the stand-in for the template is a bare repo whose path ends in its
# owner/name.
source "$(dirname "$0")/test-helpers.sh"
SYNC_SCRIPT="$REPO_ROOT/setup/scripts/git-sync-check.sh"
# shellcheck source=../../global/hooks/lib-template-remote.sh
source "$REPO_ROOT/global/hooks/lib-template-remote.sh"

suite_header "git-sync-check.sh (CFG-1417: no push to the public template)"

_tpl() { printf '%s/%s.git\n' "$TEST_TMPDIR" "${TEMPLATE_PUBLIC_URL#https://}"; }
_stub_sync() { printf '#!/usr/bin/env bash\nexit 0\n' > "$1/sync.sh"; chmod +x "$1/sync.sh"; }

# _diverged <repo> <remote> — one local Auto-sync commit, one new commit on the remote
_diverged() {
    local repo="$1" remote="$2"
    mkdir -p "$(dirname "$remote")"
    create_tracked_repo "$repo" "$remote"
    echo "my user profile" > "$repo/user-profile.md"
    git -C "$repo" add user-profile.md && git -C "$repo" commit -qm "Auto-sync: 2026-12-10 08:00:00 UTC"
    git clone -q "$remote" "$TEST_TMPDIR/other" 2>/dev/null
    echo "template update" > "$TEST_TMPDIR/other/CHANGELOG.md"
    git -C "$TEST_TMPDIR/other" add CHANGELOG.md && git -C "$TEST_TMPDIR/other" commit -qm "template update"
    git -C "$TEST_TMPDIR/other" push -q 2>/dev/null
}

test_diverged_config_repo_is_not_pushed_to_the_template() {
    local tpl before out rc=0 branch
    tpl=$(_tpl); _diverged "$TEST_TMPDIR/repo" "$tpl"; _stub_sync "$TEST_TMPDIR/repo"
    branch=$(git -C "$TEST_TMPDIR/repo" branch --show-current)
    before=$(git -C "$tpl" rev-parse "$branch")
    out=$(cd "$TEST_TMPDIR/repo" && CONFIG_REPO="$TEST_TMPDIR/repo" bash "$SYNC_SCRIPT" --pull 2>&1) || rc=$?
    echo "    rc=$rc | template moved: $([ "$before" = "$(git -C "$tpl" rev-parse "$branch")" ] && echo no || echo YES) | $(grep -E 'PUSH REFUSED|Post-rebase' <<< "$out" | cut -c1-140)"
    assert_eq "0" "$rc" "the sync itself succeeds" || return 1
    assert_contains "$out" "Rebased successfully" "the Auto-sync commit is still rebased locally"
    assert_eq "$before" "$(git -C "$tpl" rev-parse "$branch")" "nothing reached the template"
    assert_contains "$out" "PUSH REFUSED: refused to push" "one clear line says why"
    assert_not_contains "$out" "Post-rebase push failed" "instead of a misleading push failure"
}
run_test "diverged config repo on the template: rebased locally, never force-pushed to it" test_diverged_config_repo_is_not_pushed_to_the_template

test_template_maintenance_checkout_still_pushes() {
    local tpl out rc=0 branch
    tpl=$(_tpl); _diverged "$TEST_TMPDIR/tmpl" "$tpl"; mkdir -p "$TEST_TMPDIR/cfg"; _stub_sync "$TEST_TMPDIR/cfg"
    branch=$(git -C "$TEST_TMPDIR/tmpl" branch --show-current)
    out=$(cd "$TEST_TMPDIR/tmpl" && CONFIG_REPO="$TEST_TMPDIR/cfg" bash "$SYNC_SCRIPT" --pull 2>&1) || rc=$?
    echo "    rc=$rc | template at local HEAD: $([ "$(git -C "$tpl" rev-parse "$branch")" = "$(git -C "$TEST_TMPDIR/tmpl" rev-parse HEAD)" ] && echo yes || echo no)"
    assert_eq "0" "$rc" "the sync succeeds" || return 1
    assert_eq "$(git -C "$TEST_TMPDIR/tmpl" rev-parse HEAD)" "$(git -C "$tpl" rev-parse "$branch")" \
        "a checkout that is not the config repo pushes as before"
    assert_not_contains "$out" "PUSH REFUSED" "and is not refused"
}
run_test "the template's own checkout (not the config repo) still pushes" test_template_maintenance_checkout_still_pushes

test_recovery_commit_is_not_pushed_to_the_template() {
    local tpl repo="$TEST_TMPDIR/repo" before out rc=0 branch
    tpl=$(_tpl); mkdir -p "$(dirname "$tpl")"
    create_tracked_repo "$repo" "$tpl"
    mkdir -p "$repo/docs"
    printf '# Session Context\n\n- **Session Goal**: previous session work\n' > "$repo/session-context.md"
    printf '# Session Log\n\n### 2026-01-01\nold entry\n' > "$repo/docs/session-log.md"
    git -C "$repo" add session-context.md docs/session-log.md && git -C "$repo" commit -qm "add session files"
    git -C "$repo" push -q 2>/dev/null
    printf '# Session Context\n\n- **Session Goal**:\n' > "$repo/session-context.md"
    printf '\n### 2026-01-02\nmy private session entry\n' >> "$repo/docs/session-log.md"
    _stub_sync "$repo"
    branch=$(git -C "$repo" branch --show-current)
    before=$(git -C "$tpl" rev-parse "$branch")
    out=$(cd "$repo" && CONFIG_REPO="$repo" bash "$SYNC_SCRIPT" --pull 2>&1) || rc=$?
    echo "    rc=$rc | recovered: $(git -C "$repo" log -1 --format=%s) | template moved: $([ "$before" = "$(git -C "$tpl" rev-parse "$branch")" ] && echo no || echo YES)"
    assert_eq "0" "$rc" "the sync succeeds" || return 1
    assert_contains "$(git -C "$repo" log -1 --format=%s)" "recovered rotation" "the rotation is still recovered locally"
    assert_eq "$before" "$(git -C "$tpl" rev-parse "$branch")" "the session log did not reach the template"
    assert_contains "$out" "PUSH REFUSED" "one clear line says why"
    assert_not_contains "$out" "Recovery commit push failed" "instead of a misleading push failure"
}
run_test "an interrupted rotation is recovered locally, never pushed to the template" test_recovery_commit_is_not_pushed_to_the_template

suite_summary
