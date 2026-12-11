#!/usr/bin/env bash
# Tests for tmux-launch.sh's exit file (CFG-1437, the user's decision 2026-12-11, Q-1437-EXIT "Separate exit file, drop the 30 s
# rule"): a launch with --log writes <log>.exit once the job really ended, and `afx await-jobs` reads only that.
# What the file holds, one line:
#   exit <rc>              the command ended with <rc> (128+N: it died of signal N — 137 is the memory cap)
#   exit <rc> after <SIG>  the same, but the pane shell got SIG while the job ran (HUP: tmux kill-session —
#                          measured on tmux 3.4, only the pane shell is signalled and the job runs on to its end)
#   died at launch         the session and its pane were gone a second after the start, nothing written
# Also: the record await-jobs resolves a name by (log, exit file, pane pid + start time), and `wait` is no
# longer a verb of tmux-launch (Q-1437-NAME "Own command afx await-jobs": no reserved job names).
# Split from test-tmux-launch.sh, which is at its 800-line warning.
source "$(dirname "$0")/test-helpers.sh"

TMUX_LAUNCH="$REPO_ROOT/setup/scripts/tmux-launch.sh"

# Every test runs on a PRIVATE tmux server, never the user's default one. TMUX goes too: in a pane it
# names the live server and wins over TMUX_TMPDIR. Short path: a socket path is limited to ~108 bytes.
unset TMUX
TL_TMUX_BASE="$(mktemp -d /tmp/tlx-tmux.XXXXXX)"
export TMUX_TMPDIR="$TL_TMUX_BASE" TMUX_LAUNCH_JOBS_DIR="$TL_TMUX_BASE/jobs"

# gpi mock (no pollution of the real GPI state); no launch registry
MOCK_BIN="$(mktemp -d)"
printf '#!/usr/bin/env bash\nexit 0\n' > "$MOCK_BIN/gpi"; chmod +x "$MOCK_BIN/gpi"
export PATH="$MOCK_BIN:$PATH" CONFIG_REPO="$TL_TMUX_BASE/no-repo"

kill_session() { tmux kill-session -t="$1" 2>/dev/null || true; }
_launch() { bash "$TMUX_LAUNCH" "$@" >/dev/null 2>&1; }
_await_file() {   # <file> — wait up to 10 s for it to exist
    local i; for i in $(seq 1 50); do [[ -f "$1" ]] && return 0; sleep 0.2; done; return 1
}
_content() { cat "$1" 2>/dev/null || echo "(no file)"; }

suite_header "tmux-launch.sh: <log>.exit, written once the job really ended (CFG-1437)"

test_exit_file_after_normal_end() {
    local s="tlx-end-$$" log="$TEST_TMPDIR/end.log"
    _launch "$s" "end" --mem none --log "$log" "echo hi; sleep 1.5; exit 42"
    _await_file "$log.exit" || { echo "    no exit file after 10 s"; kill_session "$s"; return 1; }
    echo "    measured: exit file '$(_content "$log.exit")', log's last line '$(tail -n 1 "$log")'"
    assert_eq "exit 42" "$(_content "$log.exit")" "the exit file holds the command's exit code" || return 1
    assert_eq "EXIT_CODE: 42" "$(tail -n 1 "$log")" "written after the log's EXIT_CODE line (the log is complete)" || return 1
    assert_file_not_exists "$log.exit.tmp" "no temp file left behind"
}
run_test "a job that ends: <log>.exit = 'exit <rc>', after the log's EXIT_CODE line" test_exit_file_after_normal_end

test_no_exit_file_while_running_even_with_printed_marker() {
    local s="tlx-run-$$" log="$TEST_TMPDIR/run.log"
    _launch "$s" "run" --mem none --log "$log" "echo 'EXIT_CODE: 0'; sleep 30"
    sleep 1.5
    local during; during=$(_content "$log.exit")
    kill_session "$s"
    echo "    measured: while running the exit file was '$during'"
    assert_eq "(no file)" "$during" "the job printing EXIT_CODE itself writes no exit file"
}
run_test "no exit file while the job runs, even when it prints 'EXIT_CODE: 0' itself" test_no_exit_file_while_running_even_with_printed_marker

test_job_killed_by_signal_pane_lives() {
    local s="tlx-sig-$$" log="$TEST_TMPDIR/sig.log"
    _launch "$s" "sig" --mem none --log "$log" 'sleep 1.5; kill -KILL $BASHPID'
    _await_file "$log.exit" || { echo "    no exit file after 10 s"; kill_session "$s"; return 1; }
    echo "    measured: exit file '$(_content "$log.exit")'"
    assert_eq "exit 137" "$(_content "$log.exit")" "a job killed by SIGKILL (e.g. the memory cap) ends with 137"
}
run_test "a job SIGKILLed while the pane lives (memory cap): 'exit 137'" test_job_killed_by_signal_pane_lives

test_kill_session_job_runs_on_then_exit_after_hup() {
    local s="tlx-kill-$$" log="$TEST_TMPDIR/kill.log" right_after
    _launch "$s" "kill" --mem none --log "$log" "sleep 2.5; echo job-reached-its-end; exit 4"
    tmux kill-session -t="$s"
    right_after=$(_content "$log.exit")
    _await_file "$log.exit" || { echo "    no exit file after 10 s"; return 1; }
    echo "    measured: right after kill-session '$right_after'; then '$(_content "$log.exit")'"
    assert_eq "(no file)" "$right_after" "the session is gone but the job still runs: no exit file yet" || return 1
    assert_file_contains "$log" "job-reached-its-end" "the job really ran to its end" || return 1
    assert_eq "exit 4 after HUP" "$(_content "$log.exit")" "written at the job's true end, naming the hang-up"
}
run_test "tmux kill-session: the job runs on; at its end 'exit <rc> after HUP'" test_kill_session_job_runs_on_then_exit_after_hup

test_pane_sigterm_exit_after_term() {
    local s="tlx-term-$$" log="$TEST_TMPDIR/term.log" pid
    _launch "$s" "term" --mem none --log "$log" "sleep 2; exit 0"
    pid=$(tmux list-panes -t="$s" -F '#{pane_pid}' 2>/dev/null | head -1)
    [[ -n "$pid" ]] || { echo "    no pane pid"; kill_session "$s"; return 1; }
    kill -TERM "$pid"
    _await_file "$log.exit" || { echo "    no exit file after 10 s"; kill_session "$s"; return 1; }
    kill_session "$s"
    echo "    measured: exit file '$(_content "$log.exit")', log's last line '$(tail -n 1 "$log")'"
    assert_eq "exit 0 after TERM" "$(_content "$log.exit")" "SIGTERM to the pane shell: 'exit 0 after TERM'" || return 1
    assert_eq "EXIT_CODE: 0" "$(tail -n 1 "$log")" "the log still gets its EXIT_CODE line"
}
run_test "SIGTERM to the pane shell: the job ends, 'exit <rc> after TERM'" test_pane_sigterm_exit_after_term

test_pane_sigkill_writes_nothing() {
    local s="tlx-sigkill-$$" log="$TEST_TMPDIR/sigkill.log" pid
    _launch "$s" "sigkill" --mem none --log "$log" "sleep 2; exit 0"
    pid=$(tmux list-panes -t="$s" -F '#{pane_pid}' 2>/dev/null | head -1)
    [[ -n "$pid" ]] || { echo "    no pane pid"; kill_session "$s"; return 1; }
    kill -KILL "$pid"
    sleep 3.5
    local after; after=$(_content "$log.exit")
    kill_session "$s"
    echo "    measured: exit file '$after'"
    assert_eq "(no file)" "$after" "a SIGKILLed pane cannot write; await-jobs reads 'pane gone, no exit file'"
}
run_test "the pane shell SIGKILLed: no exit file" test_pane_sigkill_writes_nothing

test_died_at_launch() {
    local s="tlx-dead-$$" log="$TEST_TMPDIR/dead.log" out rc=0
    out=$(bash "$TMUX_LAUNCH" "$s" "dead" --mem none --log "$log" 'echo "unterminated' 2>&1) || rc=$?
    echo "    measured: rc=$rc exit file '$(_content "$log.exit")'"
    assert_neq 0 "$rc" "the launcher still fails a session that died at once" || return 1
    assert_contains "$out" "died immediately" "and still says so" || return 1
    assert_eq "died at launch" "$(_content "$log.exit")" "the pane never ran its command: 'died at launch'"
}
run_test "a pane that never ran (its command does not parse): 'died at launch'" test_died_at_launch

test_fast_job_keeps_its_own_exit_file() {
    local s="tlx-fast-$$" log="$TEST_TMPDIR/fast.log"
    bash "$TMUX_LAUNCH" "$s" "fast" --mem none --log "$log" "exit 1" >/dev/null 2>&1 || true
    echo "    measured: exit file '$(_content "$log.exit")'"
    assert_eq "exit 1" "$(_content "$log.exit")" "a job that ended within the launch check keeps 'exit 1', never 'died at launch'"
}
run_test "a job that ends before the launch check keeps its 'exit <rc>'" test_fast_job_keeps_its_own_exit_file

test_relaunch_clears_stale_exit_file() {
    local s="tlx-stale-$$" log="$TEST_TMPDIR/stale.log"
    printf 'exit 0\n' > "$log.exit"; printf 'x\n' > "$log.exit.tmp"
    _launch "$s" "stale" --mem none --log "$log" "sleep 30"
    local after; after=$(_content "$log.exit")
    kill_session "$s"
    echo "    measured: after the relaunch the exit file was '$after'"
    assert_eq "(no file)" "$after" "an earlier run's exit file never answers for this one" || return 1
    assert_file_not_exists "$log.exit.tmp" "nor its temp file"
}
run_test "a launch removes an earlier run's <log>.exit before the job starts" test_relaunch_clears_stale_exit_file

test_relaunch_old_pane_cannot_write_new_exit_file() {
    # A relaunch kills the old session, but its job runs on (tmux HUPs only the pane shell) and its pane
    # writes at the job's end — after the new launch cleared the file. It must not answer for the new run.
    local s="tlx-relaunch-$$" log="$TEST_TMPDIR/relaunch.log"
    _launch "$s" "first" --mem none --log "$log" "sleep 1.5"
    _launch "$s" "second" --mem none --log "$log" "sleep 4; exit 6"
    sleep 2
    local during; during=$(_content "$log.exit")
    _await_file "$log.exit" || true
    kill_session "$s"
    echo "    measured: after the old job's end '$during'; at the new job's end '$(_content "$log.exit")'"
    assert_eq "(no file)" "$during" "the superseded pane wrote nothing for the new run" || return 1
    assert_eq "exit 6" "$(_content "$log.exit")" "the current pane still writes its own"
}
run_test "a relaunch on the same log: the superseded pane cannot write the new run's exit file" test_relaunch_old_pane_cannot_write_new_exit_file

test_no_log_no_exit_file_no_record() {
    local s="tlx-nolog-$$"
    _launch "$s" "nolog" --mem none "true"
    sleep 1
    assert_file_not_exists "$TMUX_LAUNCH_JOBS_DIR/$s.log-path" "without --log there is no record to wait on"
}
run_test "a launch without --log leaves no record" test_no_log_no_exit_file_no_record

_proc_start() { local s; s=$(cat "/proc/$1/stat" 2>/dev/null) || return 0; s=${s##*) }; set -- $s; echo "${20:-}"; }

test_record_names_log_exit_file_and_pane() {
    local s="tlx-rec-$$" rec pid
    ( cd "$TEST_TMPDIR" && _launch "$s" "rec" --mem none --log rel.log "sleep 30" )
    rec=$(cat "$TMUX_LAUNCH_JOBS_DIR/$s.log-path" 2>/dev/null || true)
    pid=$(tmux list-panes -t="$s" -F '#{pane_pid}' 2>/dev/null | head -1)
    local want_pane="pane $pid $(_proc_start "$pid")"
    _launch "$s" "rec again" --mem none "sleep 30"   # the same name, now without --log
    local after=0; [[ -f "$TMUX_LAUNCH_JOBS_DIR/$s.log-path" ]] && after=1
    kill_session "$s"
    echo "    measured record: $(tr '\n' '|' <<< "$rec") (pane shell: $want_pane)"
    assert_eq "$TEST_TMPDIR/rel.log"$'\n'"$TEST_TMPDIR/rel.log.exit"$'\n'"$want_pane" "$rec" \
        "three lines: the absolute log, its exit file, the pane shell's pid and start time" || return 1
    assert_eq 0 "$after" "a relaunch without --log drops the record"
}
run_test "the record: absolute log, exit file, pane pid + start; a relaunch without --log drops it" test_record_names_log_exit_file_and_pane

test_wait_is_a_plain_job_name() {
    local log="$TEST_TMPDIR/wait.log" out rc=0
    out=$(bash "$TMUX_LAUNCH" wait 2>&1) || rc=$?
    assert_eq 1 "$rc" "'tmux-launch.sh wait' alone is the launcher's usage now (exit 1), output: $out" || return 1
    assert_contains "$out" "Usage: tmux-launch.sh <session-name>" "the launcher's usage, not a wait verb" || return 1
    _launch wait "a job named wait" --mem none --log "$log" "exit 0"
    _await_file "$log.exit" || { echo "    no exit file after 10 s"; kill_session wait; return 1; }
    kill_session wait
    assert_eq "exit 0" "$(_content "$log.exit")" "a job may be named 'wait'"
}
run_test "'wait' is no verb of tmux-launch: a job may be named wait (Q-1437-NAME)" test_wait_is_a_plain_job_name

TMUX_TMPDIR="$TL_TMUX_BASE" tmux kill-server 2>/dev/null || true
rm -rf "$TL_TMUX_BASE" "$MOCK_BIN"

suite_summary
