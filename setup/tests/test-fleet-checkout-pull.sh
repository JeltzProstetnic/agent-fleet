#!/usr/bin/env bash
# Tests for setup/scripts/fleet-checkout-pull.sh — safe fast-forward-only pull for unattended fleet machines (CFG-1359).
# Real temp git repos: a bare "origin", a clone, and commits pushed from a second clone.
source "$(dirname "$0")/test-helpers.sh"

suite_header "fleet-checkout-pull.sh"

SCRIPT="$REPO_ROOT/setup/scripts/fleet-checkout-pull.sh"

# Build a local bare origin + a tracking clone (the "fleet checkout").
_make_repos() {
    local base="$1"
    create_bare_repo "$base/origin.git"
    git clone "$base/origin.git" "$base/checkout" >/dev/null 2>&1
    (cd "$base/checkout" && git config user.email "test@test" && git config user.name "Test"
     echo "init" > README.md && git add README.md && git commit -m "init" >/dev/null 2>&1
     git push origin main >/dev/null 2>&1)
}

# Push N new commits from a second clone (simulates work elsewhere).
_push_commits() {
    local base="$1" n="${2:-1}"
    if [ ! -d "$base/pusher" ]; then
        git clone "$base/origin.git" "$base/pusher" >/dev/null 2>&1
        (cd "$base/pusher" && git config user.email "test@test" && git config user.name "Test")
    else
        (cd "$base/pusher" && git pull --ff-only >/dev/null 2>&1)
    fi
    for i in $(seq 1 "$n"); do
        (cd "$base/pusher" && echo "change $i" > "file-$i.txt" && git add "file-$i.txt" \
         && git commit -m "commit $i" >/dev/null 2>&1)
    done
    (cd "$base/pusher" && git push origin main >/dev/null 2>&1)
}

_run() {
    local repo="$1"; shift
    bash "$SCRIPT" --repo "$repo" "$@" 2>&1
}

# ── behind + clean → fast-forward ────────────────────────────────────────────

test_behind_clean_ff() {
    local base="$TEST_TMPDIR/t1"; _make_repos "$base"; _push_commits "$base" 3
    local old; old=$(git -C "$base/checkout" rev-parse --short HEAD)
    local out rc; out=$(_run "$base/checkout"); rc=$?
    assert_eq "0" "$rc" "$out"
    local new; new=$(git -C "$base/checkout" rev-parse --short HEAD)
    assert_neq "$old" "$new" "HEAD moved"
    assert_contains "$out" "$old" "log shows old hash"
    assert_contains "$out" "$new" "log shows new hash"
    assert_contains "$out" "3" "log shows commit count"
    # The checkout is now at the same commit as origin/main
    local origin_head; origin_head=$(git -C "$base/checkout" rev-parse origin/main)
    local local_head; local_head=$(git -C "$base/checkout" rev-parse HEAD)
    assert_eq "$origin_head" "$local_head" "checkout matches origin/main"
}
run_test "behind + clean → fast-forwarded to origin/main, log shows old→new and count" test_behind_clean_ff

# ── up to date → no change ───────────────────────────────────────────────────

test_up_to_date() {
    local base="$TEST_TMPDIR/t2"; _make_repos "$base"
    local old; old=$(git -C "$base/checkout" rev-parse HEAD)
    local out rc; out=$(_run "$base/checkout"); rc=$?
    assert_eq "0" "$rc" "$out"
    local new; new=$(git -C "$base/checkout" rev-parse HEAD)
    assert_eq "$old" "$new" "HEAD unchanged"
    assert_contains "$out" "up to date"
}
run_test "up to date → no change" test_up_to_date

# ── dirty tracked file → skipped ─────────────────────────────────────────────

test_dirty_tracked() {
    local base="$TEST_TMPDIR/t3"; _make_repos "$base"; _push_commits "$base"
    echo "dirty" >> "$base/checkout/README.md"
    local old; old=$(git -C "$base/checkout" rev-parse HEAD)
    local out rc; out=$(_run "$base/checkout"); rc=$?
    assert_eq "0" "$rc" "$out"
    assert_contains "$out" "dirty" "skip message mentions dirty"
    local new; new=$(git -C "$base/checkout" rev-parse HEAD)
    assert_eq "$old" "$new" "HEAD unchanged"
    # Verify the dirty file is untouched
    assert_file_contains "$base/checkout/README.md" "dirty"
}
run_test "dirty tracked file → skipped, file untouched" test_dirty_tracked

# ── staged change → skipped ──────────────────────────────────────────────────

test_staged_change() {
    local base="$TEST_TMPDIR/t4"; _make_repos "$base"; _push_commits "$base"
    (cd "$base/checkout" && echo "staged" > newfile.txt && git add newfile.txt)
    local old; old=$(git -C "$base/checkout" rev-parse HEAD)
    local out rc; out=$(_run "$base/checkout"); rc=$?
    assert_eq "0" "$rc" "$out"
    assert_contains "$out" "skip" "skip message present"
    local new; new=$(git -C "$base/checkout" rev-parse HEAD)
    assert_eq "$old" "$new" "HEAD unchanged"
}
run_test "staged change → skipped" test_staged_change

# ── on another branch → skipped ──────────────────────────────────────────────

test_other_branch() {
    local base="$TEST_TMPDIR/t5"; _make_repos "$base"; _push_commits "$base"
    (cd "$base/checkout" && git checkout -b feature >/dev/null 2>&1)
    local old; old=$(git -C "$base/checkout" rev-parse HEAD)
    local out rc; out=$(_run "$base/checkout"); rc=$?
    assert_eq "0" "$rc" "$out"
    assert_contains "$out" "skip" "skip message present"
    assert_contains "$out" "main" "mentions main"
    local new; new=$(git -C "$base/checkout" rev-parse HEAD)
    assert_eq "$old" "$new" "HEAD unchanged"
}
run_test "on another branch → skipped" test_other_branch

# ── detached HEAD → skipped ──────────────────────────────────────────────────

test_detached_head() {
    local base="$TEST_TMPDIR/t6"; _make_repos "$base"; _push_commits "$base"
    (cd "$base/checkout" && git checkout --detach HEAD >/dev/null 2>&1)
    local old; old=$(git -C "$base/checkout" rev-parse HEAD)
    local out rc; out=$(_run "$base/checkout"); rc=$?
    assert_eq "0" "$rc" "$out"
    assert_contains "$out" "skip" "skip message present"
    assert_contains "$out" "detach" "mentions detached"
    local new; new=$(git -C "$base/checkout" rev-parse HEAD)
    assert_eq "$old" "$new" "HEAD unchanged"
}
run_test "detached HEAD → skipped" test_detached_head

# ── ahead of origin → skipped ────────────────────────────────────────────────

test_ahead() {
    local base="$TEST_TMPDIR/t7"; _make_repos "$base"
    (cd "$base/checkout" && echo "local" > local.txt && git add local.txt \
     && git commit -m "local only" >/dev/null 2>&1)
    local old; old=$(git -C "$base/checkout" rev-parse HEAD)
    local out rc; out=$(_run "$base/checkout"); rc=$?
    assert_eq "0" "$rc" "$out"
    assert_contains "$out" "skip" "skip message present"
    assert_contains "$out" "ahead" "mentions ahead"
    local new; new=$(git -C "$base/checkout" rev-parse HEAD)
    assert_eq "$old" "$new" "HEAD unchanged — nothing lost"
}
run_test "ahead of origin → skipped, nothing lost" test_ahead

# ── diverged → skipped ───────────────────────────────────────────────────────

test_diverged() {
    local base="$TEST_TMPDIR/t8"; _make_repos "$base"
    # Local commit
    (cd "$base/checkout" && echo "local" > local.txt && git add local.txt \
     && git commit -m "local" >/dev/null 2>&1)
    # Remote commit
    _push_commits "$base"
    local old; old=$(git -C "$base/checkout" rev-parse HEAD)
    local out rc; out=$(_run "$base/checkout"); rc=$?
    assert_eq "0" "$rc" "$out"
    assert_contains "$out" "skip" "skip message present"
    local new; new=$(git -C "$base/checkout" rev-parse HEAD)
    assert_eq "$old" "$new" "HEAD unchanged"
}
run_test "diverged → skipped" test_diverged

# ── fetch failure → exit 0 ───────────────────────────────────────────────────

test_fetch_failure() {
    local base="$TEST_TMPDIR/t9"; _make_repos "$base"
    # Remove origin so fetch fails
    rm -rf "$base/origin.git"
    local out rc; out=$(_run "$base/checkout"); rc=$?
    assert_eq "0" "$rc" "exit 0 on fetch failure"
    assert_contains "$out" "fetch failed"
}
run_test "fetch failure (origin path removed) → exit 0 with a log line" test_fetch_failure

# ── merge/rebase in progress → skipped ───────────────────────────────────────

test_merge_in_progress() {
    local base="$TEST_TMPDIR/t10"; _make_repos "$base"
    # Simulate a merge in progress by creating the MERGE_HEAD file
    echo "0000000000000000000000000000000000000000" > "$base/checkout/.git/MERGE_HEAD"
    local old; old=$(git -C "$base/checkout" rev-parse HEAD)
    local out rc; out=$(_run "$base/checkout"); rc=$?
    assert_eq "0" "$rc" "$out"
    assert_contains "$out" "skip" "skip message present"
    local new; new=$(git -C "$base/checkout" rev-parse HEAD)
    assert_eq "$old" "$new" "HEAD unchanged"
}
run_test "merge in progress → skipped" test_merge_in_progress

# ── --notify: skip persisting 24h sends exactly one line to fake afd ─────────

test_notify_after_24h() {
    local base="$TEST_TMPDIR/t11"; _make_repos "$base"
    # Make checkout dirty so it always skips
    echo "dirty" >> "$base/checkout/README.md"

    # Fake afd
    local afd_bin="$TEST_TMPDIR/bin/afd"
    mkdir -p "$TEST_TMPDIR/bin"
    printf '#!/usr/bin/env bash\necho "$*" >> "%s/afd.calls"\n' "$TEST_TMPDIR" > "$afd_bin"
    chmod +x "$afd_bin"

    local state_dir="$TEST_TMPDIR/state"
    local now_epoch=1000000

    # First run: skip recorded but < 24h → no notification
    AFD_BIN="$afd_bin" XDG_STATE_HOME="$state_dir" FLEET_PULL_NOW="$now_epoch" \
        _run "$base/checkout" --notify >/dev/null
    assert_file_not_exists "$TEST_TMPDIR/afd.calls" "no notification on first skip (0h elapsed)"

    # Second run at +23h: still < 24h → no notification
    AFD_BIN="$afd_bin" XDG_STATE_HOME="$state_dir" FLEET_PULL_NOW="$((now_epoch + 82800))" \
        _run "$base/checkout" --notify >/dev/null
    assert_file_not_exists "$TEST_TMPDIR/afd.calls" "no notification at 23h"

    # Third run at +25h: past 24h → one notification
    AFD_BIN="$afd_bin" XDG_STATE_HOME="$state_dir" FLEET_PULL_NOW="$((now_epoch + 90000))" \
        _run "$base/checkout" --notify >/dev/null
    assert_file_exists "$TEST_TMPDIR/afd.calls" "notification sent after 24h"
    assert_grep_count "$TEST_TMPDIR/afd.calls" "notify" 1 "exactly one notification"
    assert_file_contains "$TEST_TMPDIR/afd.calls" "--channel telegram"

    # Fourth run at +26h: still dirty, but notification already sent → no second notification
    AFD_BIN="$afd_bin" XDG_STATE_HOME="$state_dir" FLEET_PULL_NOW="$((now_epoch + 93600))" \
        _run "$base/checkout" --notify >/dev/null
    assert_grep_count "$TEST_TMPDIR/afd.calls" "notify" 1 "still exactly one notification"
}
run_test "--notify: skip persisting 24h sends exactly one line to fake afd; second run within 24h sends nothing" test_notify_after_24h

# ── --notify: successful pull resets the skip state ──────────────────────────

test_notify_reset_on_success() {
    local base="$TEST_TMPDIR/t12"; _make_repos "$base"
    local afd_bin="$TEST_TMPDIR/bin/afd"
    mkdir -p "$TEST_TMPDIR/bin"
    printf '#!/usr/bin/env bash\necho "$*" >> "%s/afd.calls"\n' "$TEST_TMPDIR" > "$afd_bin"
    chmod +x "$afd_bin"

    local state_dir="$TEST_TMPDIR/state"
    local now_epoch=1000000

    # Make dirty → skip → record first_skip
    echo "dirty" >> "$base/checkout/README.md"
    AFD_BIN="$afd_bin" XDG_STATE_HOME="$state_dir" FLEET_PULL_NOW="$now_epoch" \
        _run "$base/checkout" --notify >/dev/null

    # Clean up and push a commit → successful pull resets state
    (cd "$base/checkout" && git checkout -- README.md)
    _push_commits "$base"
    AFD_BIN="$afd_bin" XDG_STATE_HOME="$state_dir" FLEET_PULL_NOW="$((now_epoch + 100))" \
        _run "$base/checkout" --notify >/dev/null

    # State file should be cleared
    local sf="$state_dir/fleet-checkout-pull/state"
    if [ -f "$sf" ]; then
        assert_file_not_contains "$sf" "first_skip" "state cleared after successful pull"
    fi
}
run_test "--notify: successful pull resets the skip state" test_notify_reset_on_success

# ── --notify without afd binary → no crash ───────────────────────────────────

test_notify_no_afd() {
    local base="$TEST_TMPDIR/t13"; _make_repos "$base"
    echo "dirty" >> "$base/checkout/README.md"
    local state_dir="$TEST_TMPDIR/state"
    local now_epoch=1000000

    # 25h later, afd does not exist
    AFD_BIN="/nonexistent/afd" XDG_STATE_HOME="$state_dir" FLEET_PULL_NOW="$now_epoch" \
        _run "$base/checkout" --notify >/dev/null
    local rc; AFD_BIN="/nonexistent/afd" XDG_STATE_HOME="$state_dir" FLEET_PULL_NOW="$((now_epoch + 90000))" \
        _run "$base/checkout" --notify >/dev/null; rc=$?
    assert_eq "0" "$rc" "exit 0 even without afd"
}
run_test "--notify without afd binary → no crash, exit 0" test_notify_no_afd

suite_summary
