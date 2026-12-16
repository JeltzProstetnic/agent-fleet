#!/usr/bin/env bash
# Tests for the project-template commit-size guard.
#
# A manual `git add -A` at shutdown once staged tens of thousands of untracked tmp
# files into one commit; it was caught before push by luck alone. The guard is a
# repo-tracked `.githooks/pre-commit` shipped in the project template and armed through
# `core.hooksPath` (ensure-githooks.sh): a commit staging more than 150 files is refused
# unless ALLOW_BIG_COMMIT=1.
source "$(dirname "$0")/test-helpers.sh"

TEMPLATE_HOOK="$REPO_ROOT/setup/projects/_templates/.githooks/pre-commit"
ENSURE="$REPO_ROOT/setup/scripts/ensure-githooks.sh"
SETUP_DOC="$REPO_ROOT/global/foundation/project-setup.md"

suite_header "commit-size guard"

# A project set up from the template: hook copied, hooksPath armed.
_project() {
    P="$TEST_TMPDIR/proj"
    mkdir -p "$P/.githooks"
    git -C "$P" init -q -b main
    cp "$TEMPLATE_HOOK" "$P/.githooks/pre-commit" 2>/dev/null || return 1
    chmod +x "$P/.githooks/pre-commit"
    bash "$ENSURE" "$P" >/dev/null 2>&1 || return 1
    printf 'x\n' > "$P/README.md"; git -C "$P" add README.md .githooks
    ALLOW_BIG_COMMIT=1 git -C "$P" commit -qm init
}

_stage_n() {  # <n>
    mkdir -p "$P/data"
    local i
    for i in $(seq 1 "$1"); do printf '%s\n' "$i" > "$P/data/f$i.txt"; done
    git -C "$P" add -A
}

_commit() { RC=0; OUT=$(git -C "$P" commit -qm "bulk" 2>&1) || RC=$?; }

t_template_hook_exists() {
    assert_file_exists "$TEMPLATE_HOOK" "the project template must ship .githooks/pre-commit" || return 1
    [ -x "$TEMPLATE_HOOK" ] || { echo "    template hook is not executable (git ignores it then)" >&2; return 1; }
}
run_test "the project template ships an executable .githooks/pre-commit" t_template_hook_exists

t_arms_pre_commit_only_repo() {
    _project || { echo "    project setup failed" >&2; return 1; }
    assert_eq ".githooks" "$(git -C "$P" config --get core.hooksPath)" \
        "ensure-githooks.sh must arm a repo that ships only a pre-commit guard"
}
run_test "ensure-githooks.sh arms a repo shipping only .githooks/pre-commit" t_arms_pre_commit_only_repo

t_blocks_over_limit() {
    _project || return 1
    _stage_n 151; _commit
    assert_neq "0" "$RC" "151 staged files must be refused" || return 1
    assert_contains "$OUT" "151" "the refusal must print the measured count" || return 1
    assert_contains "$OUT" "ALLOW_BIG_COMMIT=1" "and name the override"
}
run_test "refuses a commit staging 151 files" t_blocks_over_limit

t_allows_at_limit() {
    _project || return 1
    _stage_n 150; _commit
    assert_eq "0" "$RC" "150 staged files are within the limit"
}
run_test "allows a commit staging 150 files" t_allows_at_limit

t_override() {
    _project || return 1
    _stage_n 200
    local rc=0
    ALLOW_BIG_COMMIT=1 git -C "$P" commit -qm "deliberate bulk import" >/dev/null 2>&1 || rc=$?
    assert_eq "0" "$rc" "ALLOW_BIG_COMMIT=1 is the deliberate override"
}
run_test "ALLOW_BIG_COMMIT=1 lets a big commit through" t_override

t_names_where_the_files_are() {
    _project || return 1
    _stage_n 160; _commit
    assert_contains "$OUT" "data/" "the refusal must say which directory the bulk sits in"
}
run_test "the refusal names the directory holding the bulk" t_names_where_the_files_are

# ── Merges and index cleanups ────────────────────────────────────────────────
# Concluding a conflicted merge runs pre-commit and stages every path the OTHER side
# brought in; those were committed (and gated) on that side already. The advice to
# `git reset -q` there deletes MERGE_HEAD and leaves the upstream files untracked.

_diverged_merge() {  # <n files on the other side> → a conflicted, then resolved, merge
    local i
    git -C "$P" config user.email t@t; git -C "$P" config user.name t
    git -C "$P" checkout -qb up
    mkdir -p "$P/d"
    for i in $(seq 1 "$1"); do printf '%s\n' "$i" > "$P/d/f$i.txt"; done
    printf 'up\n' > "$P/README.md"
    git -C "$P" add -A; ALLOW_BIG_COMMIT=1 git -C "$P" commit -qm up
    git -C "$P" checkout -q main
    printf 'main\n' > "$P/README.md"; git -C "$P" commit -qam main
    git -C "$P" merge -q up >/dev/null 2>&1 && return 1   # must conflict
    printf 'resolved\n' > "$P/README.md"; git -C "$P" add README.md
}

t_allows_concluding_big_merge() {
    _project || return 1
    _diverged_merge 201 || { echo "    merge did not conflict" >&2; return 1; }
    RC=0; OUT=$(git -C "$P" commit -q --no-edit 2>&1) || RC=$?
    assert_eq "0" "$RC" "the other side's 201 files are not a stray git add -A: $OUT"
}
run_test "allows concluding a merge whose other side brought 201 files" t_allows_concluding_big_merge

t_blocks_stray_add_during_merge() {
    _project || return 1
    _diverged_merge 5 || return 1
    mkdir -p "$P/tmp"
    local i; for i in $(seq 1 151); do printf 'x\n' > "$P/tmp/junk$i"; done
    git -C "$P" add -A
    RC=0; OUT=$(git -C "$P" commit -q --no-edit 2>&1) || RC=$?
    assert_neq "0" "$RC" "151 files the merge did not bring are still a stray add" || return 1
    assert_contains "$OUT" "git reset -q -- " "the advice must be path-limited: a bare git reset drops MERGE_HEAD"
}
run_test "still refuses a stray git add -A while concluding a merge" t_blocks_stray_add_during_merge

t_allows_untracking_tmp() {
    _project || return 1
    mkdir -p "$P/tmp"
    local i; for i in $(seq 1 151); do printf 'x\n' > "$P/tmp/junk$i"; done
    git -C "$P" add -A; ALLOW_BIG_COMMIT=1 git -C "$P" commit -qm "tracked tmp (the problem)"
    git -C "$P" rm -r -q --cached tmp/
    _commit
    assert_eq "0" "$RC" "the git rm -r --cached tmp/ cleanup removes files, it adds none: $OUT"
}
run_test "allows the git rm -r --cached tmp/ cleanup of 151 files" t_allows_untracking_tmp

t_setup_doc_installs_it() {
    assert_file_contains "$SETUP_DOC" "_templates/.githooks" "project setup must copy the template hooks" || return 1
    assert_file_contains "$SETUP_DOC" "ensure-githooks.sh" "and arm them"
}
run_test "project-setup.md installs and arms the template hooks" t_setup_doc_installs_it

suite_summary
