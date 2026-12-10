#!/usr/bin/env bash
# Tests for filtered-push.sh — dual-remote push with path exclusion
source "$(dirname "$0")/test-helpers.sh"

SCRIPT="$REPO_ROOT/setup/scripts/filtered-push.sh"

suite_header "filtered-push.sh"

# ── Helper: create a repo with dual remotes and .push-filter.conf ───────────

# Create a git repo ensuring the default branch is named "main"
# (git init defaults to "master" on some systems)
create_main_repo() {
    local path="$1"
    create_git_repo "$path"
    (
        cd "$path"
        git branch -M main 2>/dev/null || true
    )
}

# Creates a working repo with private + public bare remotes, tracked on main.
# Usage: setup_dual_remote_repo "$TEST_TMPDIR"
# Sets up: $TEST_TMPDIR/repo, $TEST_TMPDIR/private.git, $TEST_TMPDIR/public.git
setup_dual_remote_repo() {
    local base="$1"
    create_bare_repo "$base/private.git"
    create_bare_repo "$base/public.git"
    create_main_repo "$base/repo"
    (
        cd "$base/repo"
        git remote add private "$base/private.git"
        git remote add public "$base/public.git"
        git push -u private main --quiet 2>/dev/null
        git push public main --quiet 2>/dev/null
    )
}

# ── 1. Missing .push-filter.conf → exits with error ────────────────────────

test_missing_config() {
    create_main_repo "$TEST_TMPDIR/repo"
    local out rc=0
    out=$(cd "$TEST_TMPDIR/repo" && bash "$SCRIPT" 2>&1) || rc=$?
    assert_eq "1" "$rc" "should exit 1 when config missing"
    assert_contains "$out" "No .push-filter.conf found"
}
run_test "exits with error when .push-filter.conf is missing" test_missing_config

# ── 2. Not inside a git repo → exits with error ────────────────────────────

test_not_git_repo() {
    mkdir -p "$TEST_TMPDIR/notrepo"
    local out rc=0
    out=$(cd "$TEST_TMPDIR/notrepo" && bash "$SCRIPT" 2>&1) || rc=$?
    assert_eq "1" "$rc" "should exit 1 outside git repo"
    assert_contains "$out" "Not inside a git repository"
}
run_test "exits with error when not inside a git repo" test_not_git_repo

# ── 3. Missing private_remote config → exits with error ────────────────────

test_missing_private_remote() {
    create_main_repo "$TEST_TMPDIR/repo"
    cat > "$TEST_TMPDIR/repo/.push-filter.conf" <<'EOF'
public_remote=public
branch=main
EOF
    local out rc=0
    out=$(cd "$TEST_TMPDIR/repo" && bash "$SCRIPT" 2>&1) || rc=$?
    assert_eq "1" "$rc" "should exit 1 when private_remote missing"
    assert_contains "$out" "private_remote not set"
}
run_test "exits with error when private_remote not set" test_missing_private_remote

# ── 4. Missing public_remote config → exits with error ─────────────────────

test_missing_public_remote() {
    create_main_repo "$TEST_TMPDIR/repo"
    cat > "$TEST_TMPDIR/repo/.push-filter.conf" <<'EOF'
private_remote=private
branch=main
EOF
    # Add the private remote so it doesn't fail on that check first
    (cd "$TEST_TMPDIR/repo" && git remote add private "https://example.com/fake.git")
    local out rc=0
    out=$(cd "$TEST_TMPDIR/repo" && bash "$SCRIPT" 2>&1) || rc=$?
    assert_eq "1" "$rc" "should exit 1 when public_remote missing"
    assert_contains "$out" "public_remote not set"
}
run_test "exits with error when public_remote not set" test_missing_public_remote

# ── 5. Wrong branch → exits with error ─────────────────────────────────────

test_wrong_branch() {
    setup_dual_remote_repo "$TEST_TMPDIR"
    cat > "$TEST_TMPDIR/repo/.push-filter.conf" <<'EOF'
private_remote=private
public_remote=public
branch=release
EOF
    local out rc=0
    out=$(cd "$TEST_TMPDIR/repo" && bash "$SCRIPT" 2>&1) || rc=$?
    assert_eq "1" "$rc" "should exit 1 on wrong branch"
    assert_contains "$out" "Expected to be on branch 'release'"
}
run_test "exits with error when on wrong branch" test_wrong_branch

# ── 6. Uncommitted changes → exits with error ──────────────────────────────

test_uncommitted_changes() {
    setup_dual_remote_repo "$TEST_TMPDIR"
    cat > "$TEST_TMPDIR/repo/.push-filter.conf" <<'EOF'
private_remote=private
public_remote=public
branch=main
EOF
    # Create an uncommitted change
    echo "dirty" > "$TEST_TMPDIR/repo/dirty.txt"
    (cd "$TEST_TMPDIR/repo" && git add dirty.txt)

    local out rc=0
    out=$(cd "$TEST_TMPDIR/repo" && bash "$SCRIPT" 2>&1) || rc=$?
    assert_eq "1" "$rc" "should exit 1 with uncommitted changes"
    assert_contains "$out" "Uncommitted changes"
}
run_test "exits with error when uncommitted changes exist" test_uncommitted_changes

# ── 7. Remote doesn't exist → exits with error ─────────────────────────────

test_remote_not_configured_private() {
    create_main_repo "$TEST_TMPDIR/repo"
    cat > "$TEST_TMPDIR/repo/.push-filter.conf" <<'EOF'
private_remote=nonexistent
public_remote=public
branch=main
EOF
    local out rc=0
    out=$(cd "$TEST_TMPDIR/repo" && bash "$SCRIPT" 2>&1) || rc=$?
    assert_eq "1" "$rc" "should exit 1 when private remote not configured"
    assert_contains "$out" "Remote 'nonexistent' not configured"
}
run_test "exits with error when private remote doesn't exist" test_remote_not_configured_private

test_remote_not_configured_public() {
    create_main_repo "$TEST_TMPDIR/repo"
    create_bare_repo "$TEST_TMPDIR/private.git"
    (cd "$TEST_TMPDIR/repo" && git remote add private "$TEST_TMPDIR/private.git")
    cat > "$TEST_TMPDIR/repo/.push-filter.conf" <<'EOF'
private_remote=private
public_remote=nonexistent
branch=main
EOF
    local out rc=0
    out=$(cd "$TEST_TMPDIR/repo" && bash "$SCRIPT" 2>&1) || rc=$?
    assert_eq "1" "$rc" "should exit 1 when public remote not configured"
    assert_contains "$out" "Remote 'nonexistent' not configured"
}
run_test "exits with error when public remote doesn't exist" test_remote_not_configured_public

# ── 8. Config parsing: reads all config keys correctly ──────────────────────

test_config_parsing() {
    setup_dual_remote_repo "$TEST_TMPDIR"
    cat > "$TEST_TMPDIR/repo/.push-filter.conf" <<'EOF'
private_remote=private
public_remote=public
branch=main
exclude=secrets/
exclude=internal/
exclude_glob=*.private
exclude_glob=docs/*.draft
EOF

    # Use --dry-run to inspect what the script reports
    local out rc=0
    out=$(cd "$TEST_TMPDIR/repo" && bash "$SCRIPT" --dry-run 2>&1) || rc=$?
    assert_eq "0" "$rc" "dry-run should succeed"
    assert_contains "$out" "Private: private"
    assert_contains "$out" "Public:  public"
    assert_contains "$out" "secrets/"
    assert_contains "$out" "internal/"
    assert_contains "$out" "*.private"
    assert_contains "$out" "docs/*.draft"
}
run_test "config parsing reads all keys correctly" test_config_parsing

# ── 9. --dry-run flag: reports without pushing ──────────────────────────────

test_dry_run() {
    setup_dual_remote_repo "$TEST_TMPDIR"
    cat > "$TEST_TMPDIR/repo/.push-filter.conf" <<'EOF'
private_remote=private
public_remote=public
branch=main
exclude=secrets/
EOF
    # Add a new commit so there's something to push
    add_commit "$TEST_TMPDIR/repo" "new content"
    # Create excluded dir
    (
        cd "$TEST_TMPDIR/repo"
        mkdir -p secrets
        echo "token=abc" > secrets/vault.json
        git add secrets/
        git commit -m "add secrets" --quiet 2>/dev/null
    )

    local out rc=0
    out=$(cd "$TEST_TMPDIR/repo" && bash "$SCRIPT" --dry-run 2>&1) || rc=$?
    assert_eq "0" "$rc" "dry-run should exit 0"
    assert_contains "$out" "[dry-run]"
    assert_contains "$out" "Would push"

    # Verify private remote did NOT receive the push
    local private_head
    private_head=$(git -C "$TEST_TMPDIR/private.git" rev-parse HEAD 2>/dev/null)
    local local_head
    local_head=$(git -C "$TEST_TMPDIR/repo" rev-parse HEAD 2>/dev/null)
    assert_neq "$local_head" "$private_head" "private remote should NOT be updated in dry-run"
}
run_test "--dry-run reports actions without pushing" test_dry_run

# ── 10. Successful full push to private remote ─────────────────────────────

test_push_to_private() {
    setup_dual_remote_repo "$TEST_TMPDIR"
    cat > "$TEST_TMPDIR/repo/.push-filter.conf" <<'EOF'
private_remote=private
public_remote=public
branch=main
exclude=secrets/
EOF
    add_commit "$TEST_TMPDIR/repo" "content for private push"

    local out rc=0
    out=$(cd "$TEST_TMPDIR/repo" && bash "$SCRIPT" 2>&1) || rc=$?
    assert_eq "0" "$rc" "push should succeed"
    assert_contains "$out" "Pushing to private"

    # Verify private remote received the push
    local private_head
    private_head=$(git -C "$TEST_TMPDIR/private.git" rev-parse main 2>/dev/null)
    local local_head
    local_head=$(git -C "$TEST_TMPDIR/repo" rev-parse HEAD 2>/dev/null)
    assert_eq "$local_head" "$private_head" "private remote should match local HEAD"
}
run_test "successful full push to private remote" test_push_to_private

# CFG-1417: the template ships .push-filter.conf with private_remote=origin, and in a fresh clone
# origin IS the public template — the full, unfiltered tree must never be pushed there.
test_private_remote_never_the_template() {
    local slug tpl out rc=0 before_t before_p
    slug=$(source "$REPO_ROOT/global/hooks/lib-template-remote.sh" && printf '%s' "${TEMPLATE_PUBLIC_URL#https://}")
    tpl="$TEST_TMPDIR/$slug.git"; mkdir -p "$(dirname "$tpl")"
    setup_dual_remote_repo "$TEST_TMPDIR"
    create_bare_repo "$tpl"
    git -C "$TEST_TMPDIR/repo" remote set-url private "$tpl"
    git -C "$TEST_TMPDIR/repo" push -q private main 2>/dev/null
    printf 'private_remote=private\npublic_remote=public\nbranch=main\n' > "$TEST_TMPDIR/repo/.push-filter.conf"
    add_commit "$TEST_TMPDIR/repo" "my private config"
    before_t=$(git -C "$tpl" rev-parse main); before_p=$(git -C "$TEST_TMPDIR/public.git" rev-parse main)
    out=$(cd "$TEST_TMPDIR/repo" && bash "$SCRIPT" 2>&1) || rc=$?
    echo "    rc=$rc | template moved: $([ "$before_t" = "$(git -C "$tpl" rev-parse main)" ] && echo no || echo YES) | public moved: $([ "$before_p" = "$(git -C "$TEST_TMPDIR/public.git" rev-parse main)" ] && echo no || echo YES) | $(grep -m1 'ERROR' <<< "$out" | cut -c1-120)"
    assert_eq "1" "$rc" "refused"
    assert_contains "$out" "public agent-fleet template" "one clear line says why"
    assert_eq "$before_t" "$(git -C "$tpl" rev-parse main)" "nothing reached the template"
    assert_eq "$before_p" "$(git -C "$TEST_TMPDIR/public.git" rev-parse main)" "nor the public remote"
}
run_test "CFG-1417: a private remote that is the public template is refused before any push" test_private_remote_never_the_template

# ── 10b. This repo's OWN .push-filter.conf is effective (CFG-869) ───────────
# Every exclude= / exclude_glob= line of the shipped conf gets a fixture file at a
# matching path; after filtering none may survive and an ordinary doc must. On top
# of that the conf must cover the vault ciphertext (`vault.json.enc`, in whichever
# layout this repo keeps it) and `docs/inbox-intake-*.md` session artefacts. A
# renamed path that silently stops matching is exactly what this catches.
_fixture_for_exclusion() {  # <exclude value> -> a relative path that matches it
    local p="$1"
    p="${p//\*/fixture}"                 # a glob star becomes a plain name
    [[ "$p" == */ ]] && p="${p}fixture.md"   # a directory becomes a file in it
    printf '%s' "$p"
}
test_shipped_conf_is_effective() {
    setup_dual_remote_repo "$TEST_TMPDIR"
    local repo="$TEST_TMPDIR/repo" conf="$REPO_ROOT/.push-filter.conf"
    # The shipped conf names origin/template; give the fixture those remote names.
    git -C "$repo" remote add origin "$TEST_TMPDIR/private.git"
    git -C "$repo" remote add template "$TEST_TMPDIR/public.git"
    git -C "$repo" fetch -q template 2>/dev/null || true
    cp "$conf" "$repo/.push-filter.conf"
    local excl; excl=$(grep -E '^exclude(_glob)?=' "$conf" | cut -d= -f2-)
    assert_contains "$excl" "vault.json.enc" "the shipped conf must exclude the vault ciphertext (CFG-869)" || return 1
    assert_contains "$excl" "docs/inbox-intake-*.md" "the shipped conf must exclude inbox-intake notes (CFG-869)" || return 1
    local fixtures=() x f
    while IFS= read -r x; do
        [ -n "$x" ] || continue
        f=$(_fixture_for_exclusion "$x")
        mkdir -p "$repo/$(dirname "$f")"
        printf 'fixture for %s\n' "$x" > "$repo/$f"
        fixtures+=("$f")
    done <<< "$excl"
    mkdir -p "$repo/docs"; printf 'keep\n' > "$repo/docs/keep.md"
    git -C "$repo" add -A -f
    git -C "$repo" commit -qm "fixtures" 2>/dev/null
    local out rc=0
    out=$(cd "$repo" && bash "$SCRIPT" --dry-run 2>&1) || rc=$?
    assert_eq "0" "$rc" "dry-run with the shipped conf must succeed: $out" || return 1
    local commit; commit=$(printf '%s\n' "$out" | sed -n 's/.*Would push filtered commit \([0-9a-f]*\).*/\1/p' | head -1)
    [ -n "$commit" ] || { assert_eq "a commit sha" "" "dry-run must report the filtered commit"; return 1; }
    local tree; tree=$(git -C "$repo" ls-tree -r --name-only "$commit")
    local survivors=""
    for f in "${fixtures[@]}"; do
        printf '%s\n' "$tree" | grep -qxF "$f" && survivors+="$f "
    done
    echo "    measured: ${#fixtures[@]} exclusion fixture(s), $(printf '%s\n' "$tree" | grep -c .) file(s) left in the filtered tree, survivors=[${survivors:-none}]"
    assert_eq "" "$survivors" "every shipped exclusion must remove its fixture: $survivors" || return 1
    assert_contains "$tree" "docs/keep.md" "ordinary docs must survive"
}
run_test "shipped .push-filter.conf: every exclusion is effective; vault ciphertext and inbox-intake notes covered (CFG-869)" \
    test_shipped_conf_is_effective

# ── 11. Filtered push excludes paths correctly ─────────────────────────────

test_filtered_push_excludes_paths() {
    setup_dual_remote_repo "$TEST_TMPDIR"
    (
        cd "$TEST_TMPDIR/repo"
        # Add files: some should be excluded, some kept
        mkdir -p secrets internal
        echo "secret data" > secrets/vault.json
        echo "internal doc" > internal/notes.txt
        echo "public content" > public-file.txt
        git add -A
        git commit -m "add mixed content" --quiet 2>/dev/null
    )
    cat > "$TEST_TMPDIR/repo/.push-filter.conf" <<'EOF'
private_remote=private
public_remote=public
branch=main
exclude=secrets/
exclude=internal/
EOF
    (cd "$TEST_TMPDIR/repo" && git add .push-filter.conf && git commit -m "add config" --quiet 2>/dev/null)

    local out rc=0
    out=$(cd "$TEST_TMPDIR/repo" && bash "$SCRIPT" 2>&1) || rc=$?
    assert_eq "0" "$rc" "filtered push should succeed"

    # Clone the public remote and verify excluded files are absent
    # Use -b main because bare repos default HEAD to master on some systems
    git clone -b main "$TEST_TMPDIR/public.git" "$TEST_TMPDIR/public-clone" --quiet 2>/dev/null
    assert_file_not_exists "$TEST_TMPDIR/public-clone/secrets/vault.json" \
        "secrets/vault.json should be excluded from public"
    assert_file_not_exists "$TEST_TMPDIR/public-clone/internal/notes.txt" \
        "internal/notes.txt should be excluded from public"
    assert_file_exists "$TEST_TMPDIR/public-clone/public-file.txt" \
        "public-file.txt should be present in public"
}
run_test "filtered push excludes configured paths from public remote" test_filtered_push_excludes_paths

# ── 11b. exclude_glob removes TRACKED files even when UNTRACKED worktree files
#         match the same glob. Regression (2026-07-31): the glob loop used an
#         UNQUOTED $glob, so the shell expanded `pop-sci/book-manuscript*` against the
#         WORKTREE — pulling in untracked LaTeX build artifacts (.aux/.log) that are
#         not in the index. `git rm` is all-or-nothing across pathspecs: it aborted on
#         the untracked path and removed NOTHING, while the ls-files guard still saw the
#         tracked match and stayed silent. Result: the full book manuscripts leaked to
#         the project's PUBLIC mirror. Fix = quote the pathspec so git does index-based
#         pathspec matching, plus a fail-closed assertion on any surviving excluded path.
test_exclude_glob_ignores_untracked_worktree_matches() {
    setup_dual_remote_repo "$TEST_TMPDIR"
    (
        cd "$TEST_TMPDIR/repo"
        mkdir -p pop-sci
        echo "# The secret manuscript" > pop-sci/book-manuscript.md   # tracked → must be excluded
        echo "cover art" > pop-sci/cover.png                          # tracked → must be KEPT
        git add -A
        git commit -m "add book sources" --quiet 2>/dev/null
    )
    cat > "$TEST_TMPDIR/repo/.push-filter.conf" <<'EOF'
private_remote=private
public_remote=public
branch=main
exclude_glob=pop-sci/book-manuscript*
EOF
    (cd "$TEST_TMPDIR/repo" && git add .push-filter.conf && git commit -m "add config" --quiet 2>/dev/null)

    # The bug trigger: an UNTRACKED build artifact on disk that ALSO matches the glob.
    echo "latex junk" > "$TEST_TMPDIR/repo/pop-sci/book-manuscript.aux"

    local out rc=0
    out=$(cd "$TEST_TMPDIR/repo" && bash "$SCRIPT" 2>&1) || rc=$?
    assert_eq "0" "$rc" "filtered push should succeed" || return 1

    git clone -b main "$TEST_TMPDIR/public.git" "$TEST_TMPDIR/public-clone-11b" --quiet 2>/dev/null
    assert_file_not_exists "$TEST_TMPDIR/public-clone-11b/pop-sci/book-manuscript.md" \
        "manuscript must be excluded even with an untracked worktree file matching the glob" || return 1
    assert_file_exists "$TEST_TMPDIR/public-clone-11b/pop-sci/cover.png" \
        "non-excluded book asset should still reach public" || return 1
}
run_test "exclude_glob ignores untracked worktree matches (leak regression)" test_exclude_glob_ignores_untracked_worktree_matches

# ── 12. No-op when public repo is already up to date ───────────────────────

test_noop_public_up_to_date() {
    setup_dual_remote_repo "$TEST_TMPDIR"
    # Must have an exclude so the script uses the filtered tree path
    # (no excludes = direct push, which doesn't check tree equality)
    (
        cd "$TEST_TMPDIR/repo"
        mkdir -p secrets
        echo "token" > secrets/vault.json
        git add -A
        git commit -m "add secret" --quiet 2>/dev/null
    )
    cat > "$TEST_TMPDIR/repo/.push-filter.conf" <<'EOF'
private_remote=private
public_remote=public
branch=main
exclude=secrets/
EOF
    (cd "$TEST_TMPDIR/repo" && git add .push-filter.conf && git commit -m "add config" --quiet 2>/dev/null)

    # First push: syncs everything
    local out1 rc1=0
    out1=$(cd "$TEST_TMPDIR/repo" && bash "$SCRIPT" 2>&1) || rc1=$?
    assert_eq "0" "$rc1" "first push should succeed"

    # Second push: nothing changed, should be a no-op for public
    local out2 rc2=0
    out2=$(cd "$TEST_TMPDIR/repo" && bash "$SCRIPT" 2>&1) || rc2=$?
    assert_eq "0" "$rc2" "second push should succeed"
    assert_contains "$out2" "already up to date"
}
run_test "no-op when public repo tree is already up to date" test_noop_public_up_to_date

# ── 13. exclude_glob with no matches warns but doesn't fail ────────────────

test_exclude_glob_no_matches_warns() {
    setup_dual_remote_repo "$TEST_TMPDIR"
    add_commit "$TEST_TMPDIR/repo" "some content"
    cat > "$TEST_TMPDIR/repo/.push-filter.conf" <<'EOF'
private_remote=private
public_remote=public
branch=main
exclude_glob=*.nonexistent_extension
EOF
    (cd "$TEST_TMPDIR/repo" && git add .push-filter.conf && git commit -m "add config" --quiet 2>/dev/null)

    local out rc=0
    out=$(cd "$TEST_TMPDIR/repo" && bash "$SCRIPT" 2>&1) || rc=$?
    assert_eq "0" "$rc" "should succeed even with no-match globs"
    assert_contains "$out" "WARNING" "should warn about non-matching glob"
    assert_contains "$out" "matched no files"
}
run_test "exclude_glob with no matches warns but doesn't fail" test_exclude_glob_no_matches_warns

# ── 13b. exclude (exact path) with no match warns (Fable R4/C7) ─────────────
# A silent 2>/dev/null||true on an exact-path exclude was how a RENAMED sensitive
# dir (config still names the old path → removal matches nothing) could slip into
# the public tree undetected. It must WARN loudly like the glob path already does.
test_exclude_path_no_match_warns() {
    setup_dual_remote_repo "$TEST_TMPDIR"
    add_commit "$TEST_TMPDIR/repo" "some content"
    cat > "$TEST_TMPDIR/repo/.push-filter.conf" <<'EOF'
private_remote=private
public_remote=public
branch=main
exclude=docs/paper-authors/
EOF
    (cd "$TEST_TMPDIR/repo" && git add .push-filter.conf && git commit -m "add config" --quiet 2>/dev/null)

    local out rc=0
    out=$(cd "$TEST_TMPDIR/repo" && bash "$SCRIPT" 2>&1) || rc=$?
    assert_eq "0" "$rc" "matched-nothing exact exclude must not fail" || return 1
    assert_contains "$out" "WARNING" "must warn when an exact exclude matches nothing" || return 1
    assert_contains "$out" "matched no files" "must say the exclude matched no files"
}
run_test "exclude (exact path) with no match warns (rename/stale-config signal)" test_exclude_path_no_match_warns

# ── 14. Comments and blank lines in config are skipped ──────────────────────

test_config_comments_and_blanks() {
    setup_dual_remote_repo "$TEST_TMPDIR"
    cat > "$TEST_TMPDIR/repo/.push-filter.conf" <<'EOF'
# This is a comment
private_remote=private

# Another comment
public_remote=public

branch=main

# Exclude some paths
exclude=secrets/
EOF
    add_commit "$TEST_TMPDIR/repo" "content"
    # secrets/ must actually exist so the exclude matches — otherwise the (correct)
    # matched-nothing warning fires and this comment-handling test picks it up.
    (
        cd "$TEST_TMPDIR/repo"
        mkdir -p secrets
        echo "token" > secrets/vault.json
        git add secrets/ .push-filter.conf
        git commit -m "add config + secrets" --quiet 2>/dev/null
    )

    local out rc=0
    out=$(cd "$TEST_TMPDIR/repo" && bash "$SCRIPT" --dry-run 2>&1) || rc=$?
    assert_eq "0" "$rc" "should parse config with comments and blanks"
    assert_contains "$out" "Private: private"
    assert_contains "$out" "Public:  public"
    assert_not_contains "$out" "WARNING" "comments should not trigger warnings"
}
run_test "comments and blank lines in config are skipped" test_config_comments_and_blanks

# ── 15. Unknown config keys produce warnings ───────────────────────────────

test_unknown_config_keys_warn() {
    setup_dual_remote_repo "$TEST_TMPDIR"
    cat > "$TEST_TMPDIR/repo/.push-filter.conf" <<'EOF'
private_remote=private
public_remote=public
branch=main
mystery_key=some_value
another_unknown=42
EOF

    local out rc=0
    out=$(cd "$TEST_TMPDIR/repo" && bash "$SCRIPT" --dry-run 2>&1) || rc=$?
    assert_eq "0" "$rc" "should still succeed with unknown keys"
    assert_contains "$out" "Unknown config key 'mystery_key'"
    assert_contains "$out" "Unknown config key 'another_unknown'"
}
run_test "unknown config keys produce warnings" test_unknown_config_keys_warn

# ── CFG-901: large excluded directories (SIGPIPE under pipefail) ────────────
# A real run (2026-11-04): 'exclude docs' printed "matched no files in index" and published
# 637 private files. `git ls-files … | grep -q .` under set -o pipefail: grep exits on the first
# line, a producer with more than a pipe buffer (64 KB) of output dies of SIGPIPE, the
# pipeline returns 141 and the if-test reads "no match". The fail-closed survivor check
# used the same pipeline, so it missed too. > 64 KB of paths makes it deterministic.
_cfg901_repo() {   # <conf-exclude-line>
    setup_dual_remote_repo "$TEST_TMPDIR"
    local repo="$TEST_TMPDIR/repo"
    mkdir -p "$repo/docs/a-rather-long-private-subdirectory-name-for-cfg901"
    python3 - "$repo/docs/a-rather-long-private-subdirectory-name-for-cfg901" <<'PY'
import sys, os
d = sys.argv[1]
for i in range(3000):
    open(os.path.join(d, f"private-session-decision-record-{i:05d}.md"), "w").write("secret\n")
PY
    printf 'public\n' > "$repo/README-public.md"
    printf 'private_remote=private\npublic_remote=public\nbranch=main\n%s\n' "$1" > "$repo/.push-filter.conf"
    git -C "$repo" add -A && git -C "$repo" commit -qm "big private dir" 2>/dev/null
    local bytes; bytes=$(git -C "$repo" ls-files -- docs | wc -c)
    echo "    measured: docs/ path listing = $bytes bytes (pipe buffer 65536)"
}
_cfg901_survivors() {   # <dry-run output> → count of docs/ files in the reported filtered commit
    local commit; commit=$(printf '%s\n' "$1" | sed -n 's/.*Would push filtered commit \([0-9a-f]*\).*/\1/p' | head -1)
    [ -n "$commit" ] || { echo "no-commit"; return; }
    git -C "$TEST_TMPDIR/repo" ls-tree -r --name-only "$commit" -- docs | wc -l | tr -d ' '
}

test_large_excluded_dir_is_removed() {
    _cfg901_repo "exclude=docs"
    local out rc=0
    out=$(env -C "$TEST_TMPDIR/repo" bash "$SCRIPT" --dry-run 2>&1) || rc=$?
    local n; n=$(_cfg901_survivors "$out")
    echo "    measured: rc=$rc docs files in filtered commit=[$n]"
    assert_not_contains "$out" "matched no files" "a 3000-file excluded dir must be found, not reported as no-match" || return 1
    assert_eq "0" "$n" "no file of the excluded dir may reach the public tree"
}
run_test "CFG-901: a large excluded directory (>64 KB of paths) is removed" test_large_excluded_dir_is_removed

test_large_excluded_glob_is_removed() {
    _cfg901_repo "exclude_glob=docs/**/*.md"
    local out rc=0
    out=$(env -C "$TEST_TMPDIR/repo" bash "$SCRIPT" --dry-run 2>&1) || rc=$?
    local n; n=$(_cfg901_survivors "$out")
    echo "    measured: rc=$rc docs files in filtered commit=[$n]"
    assert_not_contains "$out" "matched no files" "a glob over 3000 files must be found" || return 1
    assert_eq "0" "$n" "no globbed file may reach the public tree"
}
run_test "CFG-901: a large excluded glob (>64 KB of paths) is removed" test_large_excluded_glob_is_removed

test_survivor_check_fails_closed_on_large_dir() {
    _cfg901_repo "exclude=docs"
    # Simulate a removal that silently does nothing: a git shim that no-ops 'git rm'.
    local shim="$TEST_TMPDIR/shim"; mkdir -p "$shim"
    local realgit; realgit=$(command -v git)
    printf '#!/usr/bin/env bash\n[ "$1" = rm ] && exit 0\nexec %s "$@"\n' "$realgit" > "$shim/git"; chmod +x "$shim/git"
    local out rc=0
    out=$(env -C "$TEST_TMPDIR/repo" PATH="$shim:$PATH" bash "$SCRIPT" --dry-run 2>&1) || rc=$?
    echo "    measured: rc=$rc FATAL line=[$(printf '%s\n' "$out" | grep -m1 FATAL || echo none)]"
    assert_neq "0" "$rc" "a surviving 3000-file excluded dir must abort the push" || return 1
    assert_contains "$out" "survived into the filtered public tree" "must name the fail-closed reason"
}
run_test "CFG-901: survivor check fails CLOSED when a large excluded dir survives" test_survivor_check_fails_closed_on_large_dir

test_ls_files_failure_fails_closed() {
    _cfg901_repo "exclude=docs"
    local shim="$TEST_TMPDIR/shim2"; mkdir -p "$shim"
    local realgit; realgit=$(command -v git)
    printf '#!/usr/bin/env bash\n[ "$1" = ls-files ] && exit 128\nexec %s "$@"\n' "$realgit" > "$shim/git"; chmod +x "$shim/git"
    local out rc=0
    out=$(env -C "$TEST_TMPDIR/repo" PATH="$shim:$PATH" bash "$SCRIPT" --dry-run 2>&1) || rc=$?
    echo "    measured: rc=$rc FATAL line=[$(printf '%s\n' "$out" | grep -m1 FATAL || echo none)]"
    assert_neq "0" "$rc" "a failing git ls-files must abort, not read as 'no match'" || return 1
    assert_contains "$out" "git ls-files failed" "must name the fail-closed reason" || return 1
    assert_not_contains "$out" "survived into the filtered public tree" "must abort AT the failed ls-files, not rely on the later survivor check"
}
run_test "CFG-901: a failing git ls-files aborts the push (fail-closed)" test_ls_files_failure_fails_closed

# ── CFG-1065: the commit MESSAGE bound for the public mirror ────────────────
# The leak gate covered the tree only; the private commit message went out verbatim.

_cfg1065_repo() {   # <message> [extra conf line]
    setup_dual_remote_repo "$TEST_TMPDIR"
    {
        # exclude the conf itself, as the real repos do — this also takes the filtered (commit-tree) path
        printf 'private_remote=private\npublic_remote=public\nbranch=main\nexclude=.push-filter.conf\n'
        [[ -n "${2:-}" ]] && printf '%s\n' "$2"
    } > "$TEST_TMPDIR/repo/.push-filter.conf"
    (cd "$TEST_TMPDIR/repo" && echo "clean content" > notes.txt \
        && git add -A && git commit -m "$1" --quiet 2>/dev/null)
}

test_public_message_is_sanitized() {
    _cfg1065_repo "fix reported by alice@example.org on 10.1.2.3 in /home/someuser/notes"
    local out rc=0
    out=$(cd "$TEST_TMPDIR/repo" && bash "$SCRIPT" 2>&1) || rc=$?
    assert_eq "0" "$rc" "a push with a clean tree must succeed" || return 1
    local msg; msg=$(git -C "$TEST_TMPDIR/public.git" log -1 --format=%B main 2>/dev/null)
    echo "    measured: public message=[$msg]"
    assert_not_contains "$msg" "alice@example.org" "the email must not reach the public mirror" || return 1
    assert_not_contains "$msg" "10.1.2.3" "the IP must not reach the public mirror" || return 1
    assert_not_contains "$msg" "/home/someuser/" "the home path must not reach the public mirror" || return 1
    assert_contains "$msg" "[REDACTED-EMAIL]" "the redaction marker must be visible"
}
run_test "CFG-1065: the public commit message is sanitized (email, IP, home path)" test_public_message_is_sanitized

test_public_message_leak_pattern_refused() {
    _cfg1065_repo "work on PrivateCodename for the client" "leak_pattern=PrivateCodename"
    local before; before=$(git -C "$TEST_TMPDIR/public.git" rev-parse main 2>/dev/null)
    local out rc=0
    out=$(cd "$TEST_TMPDIR/repo" && bash "$SCRIPT" 2>&1) || rc=$?
    local after; after=$(git -C "$TEST_TMPDIR/public.git" rev-parse main 2>/dev/null)
    echo "    measured: rc=$rc FATAL line=[$(printf '%s\n' "$out" | grep -m1 FATAL || echo none)] public moved=$([[ "$before" == "$after" ]] && echo no || echo yes)"
    assert_neq "0" "$rc" "a leak_pattern hit in the commit message must refuse the push" || return 1
    assert_contains "$out" "commit message" "the refusal must name the commit message" || return 1
    assert_not_contains "$out" "PrivateCodename" "the refusal must not echo the matched text" || return 1
    assert_eq "$before" "$after" "the public mirror must not move"
}
run_test "CFG-1065: a leak_pattern hit in the commit message refuses the public push" test_public_message_leak_pattern_refused

# ── Summary ──────────────────────────────────────────────────────────────────

suite_summary
