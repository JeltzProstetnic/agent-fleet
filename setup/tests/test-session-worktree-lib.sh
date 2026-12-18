#!/usr/bin/env bash
# Tests for setup/scripts/session-worktree-lib.sh (CFG-1531): which project a session's working directory belongs to when it
# runs in a worktree. Live 2026-12-14: a session ran Claude Code's EnterWorktree, its cwd became
# <project>/.claude/worktrees/<name>, and AFOS refused two lines to that project as "not running" while it ran.
# Real git builds the linked worktrees here (git worktree add), so the layout under test is git's own, not a guess at it.
source "$(dirname "$0")/test-helpers.sh"
LIB="$REPO_ROOT/setup/scripts/session-worktree-lib.sh"
suite_header "session-worktree-lib.sh (CFG-1531: a session in a worktree belongs to its project)"

# w_repo <dir> — a git repo with one commit on main
w_repo() {
    mkdir -p "$1"
    git -C "$1" init -q -b main && git -C "$1" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
}
# w_info <cwd> — "root|name|branch" as the lib computes them
w_info() { ( source "$LIB"; sw_info "$1"; printf '%s|%s|%s' "$SW_ROOT" "$SW_NAME" "$SW_BRANCH" ); }

t_claude_worktree() {
    local p="$TEST_TMPDIR/alpha"
    w_repo "$p"
    git -C "$p" worktree add -q -b wt/slice-1 "$p/.claude/worktrees/slice-1" 2>/dev/null
    local got; got=$(w_info "$p/.claude/worktrees/slice-1")
    echo "  measured: $got"
    assert_eq "$p|slice-1|wt/slice-1" "$got" "Claude Code's own worktree → its project, its name, its branch"
    got=$(w_info "$p/.claude/worktrees/slice-1/src/deep")
    assert_eq "$p|slice-1|wt/slice-1" "$got" "a subdir of it → the same project"
    got=$(w_info "/nowhere/beta/.claude/worktrees/gone")
    assert_eq "/nowhere/beta|gone|" "$got" "a worktree dir that is not readable here: project and name from the path, no branch"
}
run_test "a <project>/.claude/worktrees/<name> cwd → the project, the worktree's name and branch" t_claude_worktree

t_git_worktree_elsewhere() {
    local p="$TEST_TMPDIR/alpha" w="$TEST_TMPDIR/wts/alpha-20261214"
    w_repo "$p"
    git -C "$p" worktree add -q -b feature "$w" 2>/dev/null
    local got; got=$(w_info "$w")
    echo "  measured: $got"
    assert_eq "$p|alpha-20261214|feature" "$got" "a linked worktree anywhere (af's ~/.afleet-worktrees) → its main checkout"
    mkdir -p "$w/app"
    got=$(w_info "$w/app")
    assert_eq "$p/app|alpha-20261214|feature" "$got" "a project nested in the repo, opened inside a worktree → the nested project in the main checkout"
    git -C "$w" checkout -q --detach
    got=$(w_info "$w")
    assert_eq "$p|alpha-20261214|" "$got" "a detached HEAD: no branch"
}
run_test "a linked git worktree outside the project (.git FILE → <main>/.git/worktrees/<id>) → its main checkout" t_git_worktree_elsewhere

t_relative_gitdir() {
    local p="$TEST_TMPDIR/beta" w="$TEST_TMPDIR/beta-wt"
    w_repo "$p"; git -C "$p" worktree add -q -b rel "$w" 2>/dev/null
    printf 'gitdir: ../beta/.git/worktrees/beta-wt\n' > "$w/.git"   # git's worktree.useRelativePaths form
    local got; got=$(w_info "$w")
    echo "  measured: $got"
    assert_eq "$p|beta-wt|rel" "$got" "a relative gitdir is read relative to the worktree"
}
run_test "a relative gitdir (worktree.useRelativePaths) resolves the same" t_relative_gitdir

t_not_a_worktree() {
    local p="$TEST_TMPDIR/gamma"
    w_repo "$p"; mkdir -p "$p/sub" "$TEST_TMPDIR/plain"
    assert_eq "$p||" "$(w_info "$p")" "a main checkout: unchanged, no worktree"
    assert_eq "$p/sub||" "$(w_info "$p/sub")" "a subdir of a main checkout: unchanged (as before)"
    assert_eq "$TEST_TMPDIR/plain||" "$(w_info "$TEST_TMPDIR/plain/")" "no repo at all: unchanged (trailing / dropped)"
    mkdir -p "$p/mod"; printf 'gitdir: ../.git/modules/mod\n' > "$p/mod/.git"
    assert_eq "$p/mod||" "$(w_info "$p/mod")" "a submodule's .git file is not a worktree"
    assert_eq "||" "$(w_info "")" "an empty cwd stays empty"
}
run_test "a main checkout, a plain dir, a submodule, nothing → unchanged, no worktree" t_not_a_worktree

t_list_note() {
    local p="$TEST_TMPDIR/alpha"
    w_repo "$p"; git -C "$p" worktree add -q -b wt/slice-1 "$p/.claude/worktrees/slice-1" 2>/dev/null
    local a b c
    a=$( source "$LIB"; sw_list_note "$p/.claude/worktrees/slice-1" )
    b=$( source "$LIB"; sw_list_note "$p" )
    c=$( source "$LIB"; sw_list_note "/nowhere/beta/.claude/worktrees/gone" )
    echo "  measured: [$a] [$b] [$c]"
    assert_eq ", worktree slice-1 on wt/slice-1" "$a" "fleet-session list's note: name and branch"
    assert_eq "" "$b" "no worktree: no note"
    assert_eq ", worktree gone" "$c" "no branch known: the name alone"
}
run_test "sw_list_note: ', worktree <name> on <branch>' for fleet-session list, nothing outside a worktree" t_list_note

t_no_git_call() {
    local d="$TEST_TMPDIR/bin" p="$TEST_TMPDIR/alpha" got
    w_repo "$p"; git -C "$p" worktree add -q -b feature "$TEST_TMPDIR/wt" 2>/dev/null
    mkdir -p "$d"; printf '#!/bin/sh\necho called >> "%s/git-calls"\nexit 1\n' "$TEST_TMPDIR" > "$d/git"; chmod +x "$d/git"
    got=$(PATH="$d:$PATH" w_info "$TEST_TMPDIR/wt")
    assert_eq "$p|wt|feature" "$got" "resolved with git shadowed"
    assert_file_not_exists "$TEST_TMPDIR/git-calls" "no git process per lookup (it runs on every AFOS poll)"
}
run_test "file reads only: no git process per lookup" t_no_git_call

t_structure() {
    local lines longest
    lines=$(wc -l < "$LIB")
    assert_eq 1 "$(( lines < 400 ))" "lib under 400 lines (measured $lines)"
    longest=$(awk '/^[a-z_]+\(\) *\{/ { n = 0; name = $1 } n >= 0 { n++ } /^\}/ { if (n > max) { max = n; who = name }; n = -1 } END { print max " " who }' "$LIB")
    assert_eq 1 "$(( ${longest%% *} <= 52 ))" "every function at most 50 body lines (longest: $longest)"
    bash -n "$LIB"; assert_eq 0 "$?" "bash -n passes"
}
run_test "structure: small, functions at most 50 lines, syntax ok" t_structure

suite_summary
