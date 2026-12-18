#!/usr/bin/env bash
# Tests for global/hooks/lib-project-push.sh (CFG-1446): the SessionEnd hook's
# Phase 2 rotation commit in a PROJECT repo is pushed — to the private remote
# only on a dual-remote project, bounded in time, logged, detached from the
# hook so a slow or dead remote never holds session end.
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
source "$REPO_ROOT/setup/tests/test-helpers.sh"
LIB="$REPO_ROOT/global/hooks/lib-project-push.sh"

suite_header "lib-project-push.sh (CFG-1446: rotation commit push)"

# A project repo on main with one commit, plus bare remotes named in "$@"
# (default: origin). The first remote is the upstream of main.
_mk_project() {   # <dir> [remote...]
    local dir="$1"; shift
    local remotes=("${@:-origin}") r first=1
    git init -q -b main "$dir"
    git -C "$dir" config user.email t@t; git -C "$dir" config user.name T
    echo init > "$dir/README.md"
    git -C "$dir" add README.md; git -C "$dir" commit -qm init
    for r in "${remotes[@]}"; do
        git init -q --bare -b main "$TEST_TMPDIR/$r.git"
        git -C "$dir" remote add "$r" "$TEST_TMPDIR/$r.git"
        if [[ $first -eq 1 ]]; then git -C "$dir" push -q -u "$r" main 2>/dev/null; first=0
        else git -C "$dir" push -q "$r" main 2>/dev/null; fi
    done
}
_commit() { echo "$2" >> "$1/session-context.md"; git -C "$1" add -A; git -C "$1" commit -qm "Auto-sync: session rotation test"; }
_log_of() { echo "$(git -C "$1" rev-parse --absolute-git-dir)/rotation-push.log"; }
_wait_log() {   # <repo> [secs] — until the push log carries a final line
    local log; log="$(_log_of "$1")"; local i
    for ((i = 0; i < ${2:-20} * 10; i++)); do
        grep -qE ' (pushed|FAILED|skipped)' "$log" 2>/dev/null && return 0
        sleep 0.1
    done
    return 1
}

test_target_upstream() {
    local p="$TEST_TMPDIR/p"; _mk_project "$p" origin
    source "$LIB"
    assert_eq "origin main" "$(project_push_target "$p")" "upstream remote + branch"
}
run_test "target: the branch's upstream" test_target_upstream

test_target_dual_remote_private_only() {
    local p="$TEST_TMPDIR/p"; _mk_project "$p" template origin   # upstream = the PUBLIC remote
    printf 'private_remote=origin\npublic_remote=template\n' > "$p/.push-filter.conf"
    source "$LIB"
    assert_eq "origin main" "$(project_push_target "$p")" "dual-remote → private remote, never the upstream public one"
}
run_test "target: dual-remote pushes the private remote only" test_target_dual_remote_private_only

test_target_dual_remote_private_missing() {
    local p="$TEST_TMPDIR/p"; _mk_project "$p" template
    printf 'private_remote=origin\npublic_remote=template\n' > "$p/.push-filter.conf"
    source "$LIB"
    local out rc=0; out="$(project_push_target "$p")" || rc=$?
    assert_eq "1" "$rc" "no push when the private remote does not exist"
    assert_contains "$out" "origin" "reason names the missing private remote"
}
run_test "target: dual-remote with no private remote → no push" test_target_dual_remote_private_missing

test_target_no_upstream_falls_back_to_origin() {
    local p="$TEST_TMPDIR/p"; _mk_project "$p" origin
    git -C "$p" branch -q --unset-upstream
    source "$LIB"
    assert_eq "origin main" "$(project_push_target "$p")" "no upstream → origin"
}
run_test "target: no upstream falls back to origin" test_target_no_upstream_falls_back_to_origin

test_target_none() {
    local p="$TEST_TMPDIR/p"; git init -q -b main "$p"
    git -C "$p" config user.email t@t; git -C "$p" config user.name T
    git -C "$p" commit -q --allow-empty -m init
    source "$LIB"
    local rc=0; project_push_target "$p" >/dev/null || rc=$?
    assert_eq "1" "$rc" "no remote → no target"
}
run_test "target: no remote → none" test_target_none

test_target_detached_head() {
    local p="$TEST_TMPDIR/p"; _mk_project "$p" origin
    git -C "$p" checkout -q --detach
    source "$LIB"
    local rc=0; project_push_target "$p" >/dev/null || rc=$?
    assert_eq "1" "$rc" "detached HEAD → no target"
}
run_test "target: detached HEAD → none" test_target_detached_head

test_run_pushes_and_logs() {
    local p="$TEST_TMPDIR/p"; _mk_project "$p" origin
    _commit "$p" a
    source "$LIB"
    project_push_run "$p" "$TEST_TMPDIR/drift.log"
    assert_eq "$(git -C "$p" rev-parse HEAD)" "$(git -C "$TEST_TMPDIR/origin.git" rev-parse main)" "remote has the rotation commit"
    assert_file_contains "$(_log_of "$p")" "pushed" "push logged"
    assert_file_not_exists "$TEST_TMPDIR/drift.log" "no drift line on success"
}
run_test "run: pushes the commit and logs it" test_run_pushes_and_logs

test_run_bounded_on_hanging_remote() {
    local p="$TEST_TMPDIR/p"; _mk_project "$p" origin
    printf '#!/bin/sh\necho $$ > "%s/hang.pid"\nexec sleep 30\n' "$TEST_TMPDIR" > "$TEST_TMPDIR/origin.git/hooks/pre-receive"
    chmod +x "$TEST_TMPDIR/origin.git/hooks/pre-receive"
    _commit "$p" b
    source "$LIB"
    local t0=$SECONDS rc=0
    CFG_ROTATION_PUSH_TIMEOUT=2 project_push_run "$p" "$TEST_TMPDIR/drift.log" || rc=$?
    local took=$((SECONDS - t0))
    kill "$(cat "$TEST_TMPDIR/hang.pid" 2>/dev/null)" 2>/dev/null || true
    assert_neq "0" "$rc" "a hung push fails"
    [[ $took -le 6 ]] || assert_eq "<=6s" "${took}s" "push bounded by CFG_ROTATION_PUSH_TIMEOUT"
    assert_file_contains "$(_log_of "$p")" "FAILED" "failure logged in the repo's push log"
    assert_file_contains "$TEST_TMPDIR/drift.log" "ROTATION_PUSH_FAILED" "failure surfaced in the drift log"
}
run_test "run: a hanging remote is cut off at the bound and logged" test_run_bounded_on_hanging_remote

test_detached_returns_at_once_and_push_lands() {
    local p="$TEST_TMPDIR/p"; _mk_project "$p" origin
    _commit "$p" c
    source "$LIB"
    local t0=$SECONDS
    project_push_detached "$p" "$TEST_TMPDIR/drift.log"
    assert_eq "0" "$((SECONDS - t0 > 2 ? 1 : 0))" "detached call returns at once"
    _wait_log "$p" 20 || true
    assert_eq "$(git -C "$p" rev-parse HEAD)" "$(git -C "$TEST_TMPDIR/origin.git" rev-parse main)" "remote has the commit after the detached push"
}
run_test "detached: returns at once, push lands" test_detached_returns_at_once_and_push_lands

test_detached_skip_logged() {
    local p="$TEST_TMPDIR/p"; git init -q -b main "$p"
    git -C "$p" config user.email t@t; git -C "$p" config user.name T
    git -C "$p" commit -q --allow-empty -m init
    source "$LIB"
    project_push_detached "$p" "$TEST_TMPDIR/drift.log"
    _wait_log "$p" 10 || true
    assert_file_contains "$(_log_of "$p")" "skipped" "no remote → skip logged, nothing else"
    assert_file_not_exists "$TEST_TMPDIR/drift.log" "a skip is not a failure"
}
run_test "detached: no target → skip logged" test_detached_skip_logged

suite_summary
