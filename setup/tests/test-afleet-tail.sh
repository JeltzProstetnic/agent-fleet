#!/usr/bin/env bash
# Tests for the END of setup/scripts/afleet.sh: what runs after Claude Code exits must survive afleet.sh being
# rewritten while the session runs (2026-11-30: a cfg session started 11-29 ~09:16 ended after the night commit had
# rewritten afleet.sh in place; bash read its next command at the old byte offset of the NEW file and printed
# "afleet.sh: line 1188: 2: command not found" — post_session_cleanup never ran).
# The test runs afleet.sh's REAL tail (from its top-level launch_mclaude line to EOF) under stub functions: the stub
# launch_mclaude rewrites the script file in place, as an editor or a commit does; the stub post_session_cleanup
# leaves a marker.
# Run: bash setup/tests/test-afleet-tail.sh
source "$(dirname "$0")/test-helpers.sh"

AFLEET="${AFLEET_UNDER_TEST:-$REPO_ROOT/setup/scripts/afleet.sh}"   # AFLEET_UNDER_TEST: mutation check on an old copy

suite_header "afleet.sh tail (post-session code survives an in-place rewrite of afleet.sh)"

# tail_of_afleet — afleet.sh from its top-level launch CALL (a bare `launch_mclaude` line, or a `{ launch_mclaude; …`
# block) to EOF; never the `launch_mclaude() {` definition, which would replace the stub with the real launcher
tail_of_afleet() { sed -n '/^\(launch_mclaude *$\|{ *launch_mclaude *;\)/,$p' "$AFLEET"; }

test_tail_runs_cleanup_once_after_rewrite() {
    local s="$TEST_TMPDIR/afleet-copy.sh" log="$TEST_TMPDIR/calls" out
    assert_neq "" "$(tail_of_afleet)" "afleet.sh has a top-level launch_mclaude line" || return 1
    {
        printf '#!/usr/bin/env bash\n'
        printf 'LOG=%q; SELF=%q\n' "$log" "$s"
        # the stub launch rewrites this very file in place (same inode, like a truncate-and-write): 300 lines of
        # 'echo REREAD …' go to the top, so a bash that reads its next command at the old byte offset lands in them
        cat << 'EOF'
launch_mclaude() {
    echo launch >> "$LOG"
    if [[ ! -e "$LOG.rewritten" ]]; then
        : > "$LOG.rewritten"
        local body; body=$(cat "$SELF")
        { for _ in $(seq 300); do echo 'echo REREAD_FROM_REWRITTEN_FILE  # padding padding padding'; done
          printf '%s\n' "$body"; } > "$SELF.new"
        cat "$SELF.new" > "$SELF"
    fi
}
post_session_cleanup() { echo cleanup >> "$LOG"; }
EOF
        tail_of_afleet
    } > "$s"
    out=$(bash "$s" 2>&1)
    assert_not_contains "$out" "REREAD_FROM_REWRITTEN_FILE" "nothing is read from the rewritten file after the session" || return 1
    assert_not_contains "$out" "command not found" "no garbage command (the 2026-11-30 symptom)" || return 1
    assert_eq "1" "$(command grep -c launch "$log" 2>/dev/null)" "the session launched exactly once" || return 1
    assert_eq "1" "$(command grep -c cleanup "$log" 2>/dev/null)" "post_session_cleanup ran exactly once"
}
run_test "post-session cleanup runs once although afleet.sh is rewritten in place during the session" test_tail_runs_cleanup_once_after_rewrite

suite_summary
