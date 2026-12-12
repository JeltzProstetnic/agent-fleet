#!/usr/bin/env bash
# Tests for tmux-launch.sh's exit file (CFG-1437, the user's decision 2026-12-11, Q-1437-EXIT "Separate exit file, drop the 30 s
# rule"): a launch with --log writes <log>.exit once the job really ended, and `afx await-jobs` reads only that.
# What the file holds, one line:
#   exit <rc>              the command ended with <rc> (128+N: it died of signal N — 137 is the memory cap)
#   exit <rc> after <SIG>  the same, but the pane shell got SIG while the job ran (HUP: tmux kill-session). The pane
#                          forwards SIG to the job's process group, so the job ends as it did before exit files
#                          (CFG-1463: a trap that only noted the hang-up kept the session leader alive, the kernel
#                          never hung up the job, and kill-session stopped nothing — the job "ran on" because of the
#                          trap, not because of tmux)
#   died at launch         the session and its pane were gone a second after the start, nothing written
# Also: the record await-jobs resolves a name by (log, exit file, pane pid + start time), `wait` is no longer a verb
# of tmux-launch (Q-1437-NAME "Own command afx await-jobs": no reserved job names), and a relaunch under the same
# name ends the old job.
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
# Jobs started as `exec -a <marker> sleep …` are found by their argv[0], never by a pattern that could match this shell.
_job_pids() { pgrep -f "^$1( |\$)" 2>/dev/null | tr '\n' ' ' | sed 's/ $//'; }
_await_job() {   # <marker> — wait up to 10 s for the job to run
    local i; for i in $(seq 1 50); do [[ -n "$(_job_pids "$1")" ]] && return 0; sleep 0.2; done; return 1
}
_await_gone() {   # <marker> — wait up to 10 s for no process of that name to be left
    local i; for i in $(seq 1 50); do [[ -z "$(_job_pids "$1")" ]] && return 0; sleep 0.2; done; return 1
}
_reap_job() { local p; for p in $(_job_pids "$1"); do kill -KILL "$p" 2>/dev/null || true; done; }
# tmux-launch's own probe: a working `systemd-run --user --scope` with the memory controller delegated
_scope_works() {
    local ctl="/sys/fs/cgroup/user.slice/user-$(id -u).slice/user@$(id -u).service/cgroup.controllers"
    [[ -r "$ctl" ]] && ! grep -qw memory "$ctl" && return 1
    command -v systemd-run >/dev/null 2>&1 && timeout 10 systemd-run --user --scope -q -p MemoryMax=1G -- true >/dev/null 2>&1
}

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

# _kill_session_ends_job <name> <mem args…> — tmux kill-session ends the job (CFG-1463, as before exit files), and the
# pane still writes 'exit 129 after HUP' and the log's EXIT_CODE line once it has
_kill_session_ends_job() {
    local s="$1" log="$TEST_TMPDIR/$1.log" m="tlxjob-$1" gone=yes cg; shift
    _launch "$s" "kill" "$@" --log "$log" "exec -a $m sleep 30; echo job-reached-its-end"
    _await_job "$m" || { echo "    the job never started"; kill_session "$s"; return 1; }
    cg=$(sed -n 's#.*/##p' "/proc/$(_job_pids "$m" | cut -d' ' -f1)/cgroup" 2>/dev/null | head -1)
    tmux kill-session -t="$s"
    _await_gone "$m" || gone=no
    _await_file "$log.exit" || true
    echo "    measured: job cgroup '$cg'; job gone after kill-session: $gone (left: '$(_job_pids "$m")');" \
        "exit file '$(_content "$log.exit")'; log's last line '$(tail -n 1 "$log")'"
    _reap_job "$m"
    assert_eq yes "$gone" "tmux kill-session ends the job" || return 1
    assert_file_not_contains "$log" "job-reached-its-end" "it never ran to its end" || return 1
    assert_eq "exit 129 after HUP" "$(_content "$log.exit")" "the pane writes the job's end, naming the hang-up" || return 1
    assert_eq "EXIT_CODE: 129" "$(tail -n 1 "$log")" "the log ends with the EXIT_CODE line"
    CG="$cg"
}

test_kill_session_ends_the_job() {
    _kill_session_ends_job "tlx-kill-$$" --mem none
}
run_test "tmux kill-session ends the job (no scope); 'exit 129 after HUP'" test_kill_session_ends_the_job

test_kill_session_ends_a_scoped_job() {
    _scope_works || { echo "    no working systemd-run --user scope here"; return 0; }
    _kill_session_ends_job "tlx-kills-$$" || return 1
    assert_contains "$CG" "run-" "the job really ran in its memory-capped scope"
}
if _scope_works; then
    run_test "tmux kill-session ends the job in its memory-capped scope; 'exit 129 after HUP'" test_kill_session_ends_a_scoped_job
else
    skip_test "tmux kill-session ends a scoped job" "no working systemd-run --user scope"
fi

test_relaunch_ends_the_old_job() {
    local s="tlx-again-$$" m1="tlxjob-old-$$" m2="tlxjob-new-$$" old_gone=yes new_runs=yes
    _launch "$s" "first" --mem none --log "$TEST_TMPDIR/again.log" "exec -a $m1 sleep 30"
    _await_job "$m1" || { echo "    the first job never started"; kill_session "$s"; return 1; }
    _launch "$s" "second" --mem none --log "$TEST_TMPDIR/again.log" "exec -a $m2 sleep 30"
    _await_gone "$m1" || old_gone=no
    _await_job "$m2" || new_runs=no
    echo "    measured: old job gone: $old_gone (left: '$(_job_pids "$m1")'); new job runs: $new_runs"
    kill_session "$s"; _reap_job "$m1"; _reap_job "$m2"
    assert_eq yes "$old_gone" "a relaunch under the same name ends the old job" || return 1
    assert_eq yes "$new_runs" "and runs the new one"
}
run_test "a relaunch under the same name ends the old job, not just its session" test_relaunch_ends_the_old_job

test_relaunch_ends_a_job_whose_pane_only_notes_the_hangup() {
    # a pane launched by the tmux-launch between CFG-1437 and CFG-1463: its trap only noted the hang-up, so its job
    # outlived kill-session. A relaunch hangs up its process group, as the kernel did when a pane shell died.
    local s="tlx-oldpane-$$" m1="tlxjob-noted-$$" m2="tlxjob-after-$$" old_gone=yes
    tmux new-session -d -s "$s" "_tls=''; trap '_tls=HUP' HUP; (exec -a $m1 sleep 30) 2>&1 | cat; echo \"EXIT_CODE: \$?\""
    _await_job "$m1" || { echo "    the old-style job never started"; kill_session "$s"; return 1; }
    _launch "$s" "relaunch" --mem none --log "$TEST_TMPDIR/oldpane.log" "exec -a $m2 sleep 30"
    _await_gone "$m1" || old_gone=no
    echo "    measured: the old-style pane's job gone after the relaunch: $old_gone (left: '$(_job_pids "$m1")')"
    kill_session "$s"; _reap_job "$m1"; _reap_job "$m2"
    assert_eq yes "$old_gone" "the relaunch ended the job its pane kept alive"
}
run_test "a relaunch ends the job of a pane that only noted the hang-up (CFG-1437 era)" \
    test_relaunch_ends_a_job_whose_pane_only_notes_the_hangup

# _pane_signal_ends_job <SIG> <rc> — the signal to the pane shell alone reaches the job, which ends of it
_pane_signal_ends_job() {
    local sig="$1" rc="$2" s="tlx-$1-$$" log="$TEST_TMPDIR/$1.log" m="tlxjob-$1-$$" pid gone=yes
    _launch "$s" "$sig" --mem none --log "$log" "exec -a $m sleep 30"
    _await_job "$m" || { echo "    the job never started"; kill_session "$s"; return 1; }
    pid=$(tmux list-panes -t="$s" -F '#{pane_pid}' 2>/dev/null | head -1)
    [[ -n "$pid" ]] || { echo "    no pane pid"; kill_session "$s"; return 1; }
    kill -s "$sig" "$pid"
    _await_gone "$m" || gone=no
    _await_file "$log.exit" || true
    echo "    measured: job gone after SIG$sig to the pane: $gone; exit file '$(_content "$log.exit")';" \
        "log's last line '$(tail -n 1 "$log")'"
    kill_session "$s"; _reap_job "$m"
    assert_eq yes "$gone" "SIG$sig to the pane shell is forwarded to the job" || return 1
    assert_eq "exit $rc after $sig" "$(_content "$log.exit")" "'exit $rc after $sig'" || return 1
    assert_eq "EXIT_CODE: $rc" "$(tail -n 1 "$log")" "the log still gets its EXIT_CODE line"
}

test_pane_sigterm_exit_after_term() { _pane_signal_ends_job TERM 143; }
run_test "SIGTERM to the pane shell: forwarded, the job ends, 'exit 143 after TERM'" test_pane_sigterm_exit_after_term

test_pane_sigint_exit_after_int() { _pane_signal_ends_job INT 130; }
run_test "SIGINT to the pane shell: forwarded, the job (not ignoring INT) ends, 'exit 130 after INT'" \
    test_pane_sigint_exit_after_int

test_job_reads_the_pane_terminal() {
    local s="tlx-stdin-$$" log="$TEST_TMPDIR/stdin.log"
    _launch "$s" "stdin" --mem none --log "$log" 'echo "stdin=$(readlink /proc/self/fd/0)"'
    _await_file "$log.exit" || { echo "    no exit file after 10 s"; kill_session "$s"; return 1; }
    kill_session "$s"
    echo "    measured: $(grep '^stdin=' "$log")"
    assert_file_contains "$log" "stdin=/dev/pts/" "the job's stdin is the pane's terminal, not /dev/null"
}
run_test "the job's stdin is the pane's terminal" test_job_reads_the_pane_terminal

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
    # A relaunch ends the old session and its job; a job that ignores the hang-up runs on, and its pane writes at
    # the job's end — after the new launch cleared the file. It must not answer for the new run, in the exit file or
    # with an EXIT_CODE line in the new run's log. (The relaunch waits 1 s here for the old pane, 5 s by default.)
    local s="tlx-relaunch-$$" log="$TEST_TMPDIR/relaunch.log"
    _launch "$s" "first" --mem none --log "$log" "trap '' HUP; sleep 3"
    sleep 0.5
    TMUX_LAUNCH_RELAUNCH_WAIT=1 _launch "$s" "second" --mem none --log "$log" "sleep 5; exit 6"
    sleep 2.5
    local during during_log; during=$(_content "$log.exit"); during_log=$(grep -c '^EXIT_CODE:' "$log")
    _await_file "$log.exit" || true
    kill_session "$s"
    echo "    measured: after the old job's end '$during' (EXIT_CODE lines: $during_log); at the new job's end" \
        "'$(_content "$log.exit")'"
    assert_eq "(no file)" "$during" "the superseded pane wrote nothing for the new run" || return 1
    assert_eq 0 "$during_log" "nor an EXIT_CODE line into the new run's log" || return 1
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
