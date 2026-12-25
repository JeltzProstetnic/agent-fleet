#!/usr/bin/env bash
# Tests for tmux-launch.sh, Q-CFG-IDLE (the owner 2026-12-25): the job's .meta names the Claude Code session the launch came
# from — the nearest claude above the launching shell (comm or argv0 claude / claude.exe, as open-file.sh and
# remote-session-lib.sh find it) and its own session record (<its CLAUDE_CONFIG_DIR, else the launcher's>/sessions/<pid>.json):
# claude_pid, session_id and session_project (the record's cwd; a `.claude/worktrees/…` checkout as its project). The care
# watch reads them to wake the session whose job ended while it sat idle (CARE_JOB_DONE): the night of 2026-12-25 cfg ended
# its turn waiting on gate jobs whose EXIT_CODE nobody read. A launch from a plain shell records no session. Fixture /proc,
# start pid and fallback config dir (TMUX_LAUNCH_PROC, TMUX_LAUNCH_START_PID, TMUX_LAUNCH_CC_DIR): no real session is read.
# Split from test-tmux-launch.sh (at its 800-line warning); a private tmux server, as its siblings.
source "$(dirname "$0")/test-helpers.sh"

TMUX_LAUNCH="$REPO_ROOT/setup/scripts/tmux-launch.sh"

unset TMUX
TL_TMUX_BASE="$(mktemp -d /tmp/tls-tmux.XXXXXX)"
export TMUX_TMPDIR="$TL_TMUX_BASE" TMUX_LAUNCH_JOBS_DIR="$TL_TMUX_BASE/jobs"
MOCK_BIN="$(mktemp -d)"
printf '#!/usr/bin/env bash\nexit 0\n' > "$MOCK_BIN/gpi"; chmod +x "$MOCK_BIN/gpi"
export PATH="$MOCK_BIN:$PATH" CONFIG_REPO="$TL_TMUX_BASE/no-repo"
_launch() { bash "$TMUX_LAUNCH" "$@" >/dev/null 2>&1; }
kill_session() { tmux kill-session -t="$1" 2>/dev/null || true; }

suite_header "tmux-launch.sh: the launching Claude session in the job's .meta (Q-CFG-IDLE)"

# proc_fx <claude's cwd> [CLAUDE_CONFIG_DIR in its environ] — a fixture /proc: 500 (bash, the launching shell) under 400 (bash,
# the Bash tool's shell) under 300 (comm claude.exe, argv0 claude) under 200 (script) under 1; the walk starts at 500
proc_fx() {
    export TMUX_LAUNCH_PROC="$TEST_TMPDIR/proc" TMUX_LAUNCH_START_PID=500 TMUX_LAUNCH_CC_DIR="$TEST_TMPDIR/cc-fallback"
    local spec p ppid comm a0
    for spec in "500 400 bash bash" "400 300 bash bash" "300 200 claude.exe claude" "200 1 script script"; do
        read -r p ppid comm a0 <<< "$spec"
        mkdir -p "$TMUX_LAUNCH_PROC/$p"
        printf '%s\n' "$comm" > "$TMUX_LAUNCH_PROC/$p/comm"
        printf '%s\0--x\0' "/usr/bin/$a0" > "$TMUX_LAUNCH_PROC/$p/cmdline"
        printf '%s (%s) S %s 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 %s 0 0\n' "$p" "$comm" "$ppid" "$(( p * 10 ))" > "$TMUX_LAUNCH_PROC/$p/stat"
        : > "$TMUX_LAUNCH_PROC/$p/environ"
    done
    [[ -n "${2:-}" ]] && printf 'PWD=%s\0CLAUDE_CONFIG_DIR=%s\0' "$1" "$2" > "$TMUX_LAUNCH_PROC/300/environ"
    mkdir -p "$TEST_TMPDIR/cc-fallback/sessions"
}
record() {   # <config dir> <sid> <cwd> — the claude's (pid 300) session record in that config dir
    mkdir -p "$1/sessions"
    printf '{"pid":300,"sessionId":"%s","cwd":"%s","procStart":"3000","kind":"interactive","status":"idle"}' "$2" "$3" > "$1/sessions/300.json"
}
meta_field() { sed -n "s/^$2: //p" "$1.meta"; }   # <log> <key>

test_meta_names_the_launching_session() {
    proc_fx "$TEST_TMPDIR/alpha" ""
    record "$TEST_TMPDIR/cc-fallback" sess-alpha-1 "$TEST_TMPDIR/alpha"
    local s="tls-sid-$$" log="$TEST_TMPDIR/sid.log"
    _launch "$s" "sid" --mem none --log "$log" "exit 0"; kill_session "$s"
    assert_eq "sess-alpha-1" "$(meta_field "$log" session_id)" "the .meta carries the launching session's id (meta: $(tr '\n' '|' < "$log.meta"))" || return 1
    assert_eq "alpha" "$(meta_field "$log" session_project)" "and its project, the record's cwd" || return 1
    assert_eq "300" "$(meta_field "$log" claude_pid)" "and the claude pid" || return 1
    assert_eq "1" "$(grep -c '^session_id:' "$log.meta")" "one session_id line" || return 1
    assert_file_contains "$log.meta" "^launch_id: " "the rest of the .meta is as before (launch id)" || return 1
    assert_file_contains "$log.meta" "^caller: " "(the CFG-1757 caller chain)"
}
run_test "the .meta names the launching Claude session: session_id, session_project, claude_pid (Q-CFG-IDLE)" test_meta_names_the_launching_session

test_meta_reads_the_claudes_own_config_dir_and_worktree() {
    proc_fx "$TEST_TMPDIR/hotel/.claude/worktrees/agent-z" "$TEST_TMPDIR/profiles/acct2"
    record "$TEST_TMPDIR/cc-fallback" sess-wrong "$TEST_TMPDIR/wrong"   # the launcher's own config dir: not this claude's
    record "$TEST_TMPDIR/profiles/acct2" sess-acct2 "$TEST_TMPDIR/hotel/.claude/worktrees/agent-z"
    local s="tls-cc-$$" log="$TEST_TMPDIR/cc.log"
    _launch "$s" "cc" --mem none --log "$log" "exit 0"; kill_session "$s"
    assert_eq "sess-acct2" "$(meta_field "$log" session_id)" "the record is read from the claude's own CLAUDE_CONFIG_DIR (an af --account profile), not the launcher's (meta: $(tr '\n' '|' < "$log.meta"))" || return 1
    assert_eq "hotel" "$(meta_field "$log" session_project)" "a worktree checkout counts as its project"
}
run_test "the record comes from the claude's own CLAUDE_CONFIG_DIR; a worktree is its project" test_meta_reads_the_claudes_own_config_dir_and_worktree

test_no_session_lines_without_a_claude_or_a_record() {
    proc_fx "$TEST_TMPDIR/alpha" ""
    local s="tls-none-$$" log="$TEST_TMPDIR/none.log"
    _launch "$s" "none" --mem none --log "$log" "exit 0"; kill_session "$s"   # a claude above, but no record for it
    assert_not_contains "$(cat "$log.meta")" "session_id:" "a claude without a session record: no session lines (meta: $(tr '\n' '|' < "$log.meta"))" || return 1
    assert_not_contains "$(cat "$log.meta")" "claude_pid:" "none at all" || return 1
    rm -rf "$TMUX_LAUNCH_PROC/300"
    printf '500 (bash) S 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 5000 0 0\n' > "$TMUX_LAUNCH_PROC/500/stat"   # a plain shell: no claude above
    record "$TEST_TMPDIR/cc-fallback" sess-alpha-1 "$TEST_TMPDIR/alpha"
    local s2="tls-shell-$$" log2="$TEST_TMPDIR/shell.log"
    _launch "$s2" "shell" --mem none --log "$log2" "exit 0"; kill_session "$s2"
    assert_not_contains "$(cat "$log2.meta")" "session_id:" "a launch from a plain shell records no session (meta: $(tr '\n' '|' < "$log2.meta"))" || return 1
    assert_file_contains "$log2.meta" "^launch_id: " "the rest of the .meta is as before"
}
run_test "no session lines for a claude without a record, nor for a launch from a plain shell" test_no_session_lines_without_a_claude_or_a_record

TMUX_TMPDIR="$TL_TMUX_BASE" tmux kill-server 2>/dev/null || true
rm -rf "$TL_TMUX_BASE" "$MOCK_BIN"
suite_summary
