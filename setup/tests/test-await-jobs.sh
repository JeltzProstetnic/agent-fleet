#!/usr/bin/env bash
# Tests for `afx await-jobs <name>… [--timeout <sec>]` (setup/scripts/await-jobs.sh, CFG-1437).
#
# lrn 2026-12-10 F4: gate monitors reported "finished" on test output that merely CONTAINED the text EXIT_CODE.
# The user's decision 2026-12-11, Q-1437-EXIT "Separate exit file, drop the 30 s rule": tmux-launch.sh writes <log>.exit once the
# job really ended, and await-jobs reads ONLY that file to decide a job is over. Q-1437-NAME "Own command afx
# await-jobs": waiting left tmux-launch, so no job name is reserved.
#
# Liveness is the pane shell (pid + start time from the record), never tmux's session list: `tmux kill-session`
# removes the session at once, while the pane shell forwards the hang-up to its job and waits for the job to end
# before it writes the exit file (CFG-1463).
# Most cases run against fake records and exit files with a throwaway `sleep` process as the pane; the "real
# launch" cases start tmux on a PRIVATE server, with jobs of a few seconds.
source "$(dirname "$0")/test-helpers.sh"

AWAIT="$REPO_ROOT/setup/scripts/await-jobs.sh"
TMUX_LAUNCH="$REPO_ROOT/setup/scripts/tmux-launch.sh"

suite_header "afx await-jobs — one result line per job, from the job's exit file (CFG-1437)"

# ── Fakes ────────────────────────────────────────────────────────────────────

PANES_FILE="$(mktemp /tmp/taj-panes.XXXXXX)"   # every fake pane this suite starts; reaped per test and at the end
_reap() { local p; while read -r p; do kill "$p" 2>/dev/null || true; wait "$p" 2>/dev/null || true; done < "$PANES_FILE"; : > "$PANES_FILE"; }
_proc_start() { local s; s=$(cat "/proc/$1/stat" 2>/dev/null) || return 0; s=${s##*) }; set -- $s; echo "${20:-}"; }
_fakes() { _reap; mkdir -p "$TEST_TMPDIR/jobs" "$TEST_TMPDIR/logs"; }

# _job <name> [line…] — a job tmux-launch started: its log (header + lines), a live pane (a sleep), its record
# (log, exit file, pane pid + start time). No exit file yet: the job runs.
_job() {
    local name="$1" log="$TEST_TMPDIR/logs/$1.log" pid; shift
    printf '=== tmux-launch ===\nSession: %s\n===================\n\n' "$name" > "$log"
    [[ $# -gt 0 ]] && printf '%s\n' "$@" >> "$log"
    sleep 300 & pid=$!
    echo "$pid" >> "$PANES_FILE"; echo "$pid" > "$TEST_TMPDIR/pane-$name"
    printf '%s\n%s\npane %s %s\n' "$log" "$log.exit" "$pid" "$(_proc_start "$pid")" > "$TEST_TMPDIR/jobs/$name.log-path"
}
_log() { echo "$TEST_TMPDIR/logs/$1.log"; }
_gone() { local pid; pid=$(cat "$TEST_TMPDIR/pane-$1"); kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; }
_exitfile() { printf '%s\n' "$2" > "$(_log "$1").exit"; }   # <name> <content> — what the pane writes last
# _end <name> <rc> [line…] — the job printed its last lines, the pane appended EXIT_CODE, wrote the exit file, ended
_end() {
    local name="$1" rc="$2"; shift 2
    [[ $# -gt 0 ]] && printf '%s\n' "$@" >> "$(_log "$name")"
    echo "EXIT_CODE: $rc" >> "$(_log "$name")"
    _exitfile "$name" "exit $rc"
    _gone "$name"
}

# _run [args…] — the command against the fakes; sets OUT and RC
_run() {
    RC=0
    OUT=$(TMUX_LAUNCH_JOBS_DIR="$TEST_TMPDIR/jobs" AWAIT_JOBS_POLL="${POLL:-0.1}" timeout 30 bash "$AWAIT" "$@" 2>&1) || RC=$?
}
# _run_bg [args…] — the same in the background, polling into a counter; _join collects OUT and RC
_run_bg() {
    ( _run "$@"; printf '%s\n' "$OUT" > "$TEST_TMPDIR/bg.out"; echo "$RC" > "$TEST_TMPDIR/bg.rc" ) &
    BG=$!
}
_join() { wait "$BG"; OUT=$(cat "$TEST_TMPDIR/bg.out"); RC=$(cat "$TEST_TMPDIR/bg.rc"); }
_count() { grep -c -- "$1" <<< "$OUT" || true; }

# ── Usage ────────────────────────────────────────────────────────────────────

test_no_names_is_usage() {
    _fakes; _run
    assert_eq 2 "$RC" "no job names → exit 2 (output: $OUT)" || return 1
    assert_contains "$OUT" "Usage: afx await-jobs" "prints its own usage"
}
run_test "no job names → usage, exit 2" test_no_names_is_usage

test_bad_timeout_is_usage() {
    _fakes; _job a; _run a --timeout soon
    assert_eq 2 "$RC" "a non-numeric --timeout → exit 2 (output: $OUT)" || return 1
    _run a --frobnicate
    assert_eq 2 "$RC" "an unknown option → exit 2 (output: $OUT)"
}
run_test "a bad --timeout or an unknown option → exit 2" test_bad_timeout_is_usage

test_help() {
    _fakes; _run --help
    assert_eq 0 "$RC" "--help → exit 0" || return 1
    assert_contains "$OUT" "--timeout" "the usage names --timeout"
}
run_test "--help prints the usage, exit 0" test_help

test_unknown_job() {
    _fakes; _job a; _end a 0
    _run a nosuchjob
    assert_eq 2 "$RC" "an unknown job → exit 2 (output: $OUT)" || return 1
    assert_contains "$OUT" "nosuchjob: unknown job" "names the job it cannot resolve" || return 1
    assert_not_contains "$OUT" "a: OK" "nothing is waited for when a name is wrong (a typo surfaces at once)"
}
run_test "an unknown job → error line naming it, exit 2, nothing waited for" test_unknown_job

test_name_with_slash_refused() {
    _fakes; mkdir -p "$TEST_TMPDIR/jobs/x"; _run ../jobs/a
    assert_eq 2 "$RC" "a name with '/' is not a job name (output: $OUT)" || return 1
    assert_contains "$OUT" "is not a tmux-launch job name" "says why"
}
run_test "a name with '/' is refused (exit 2) before anything is read" test_name_with_slash_refused

test_record_without_exit_file_line_refused() {
    # A record written by a tmux-launch older than exit files names only the log: that job never writes one.
    _fakes; _job old "running"; printf '%s\n' "$(_log old)" > "$TEST_TMPDIR/jobs/old.log-path"
    _run old --timeout 1
    assert_eq 2 "$RC" "an old-format record → exit 2, not an endless wait (output: $OUT)" || return 1
    assert_contains "$OUT" "old: launched by a tmux-launch older than exit files" "says why it cannot wait"
}
run_test "a record from a launcher older than exit files → refused, exit 2" test_record_without_exit_file_line_refused

test_tmp_log_without_record_is_unknown() {
    # The /tmp/<name>.log fallback of the old wait verb is gone: such a job has no exit file to read.
    _fakes; mkdir -p "$TEST_TMPDIR/tmp"
    printf 'x\nEXIT_CODE: 0\n' > "$TEST_TMPDIR/tmp/legacy.log"; printf 'session: legacy\n' > "$TEST_TMPDIR/tmp/legacy.log.meta"
    _run legacy
    assert_eq 2 "$RC" "no record → unknown job (output: $OUT)" || return 1
    assert_contains "$OUT" "legacy: unknown job" "names it"
}
run_test "no record → unknown job, exit 2 (no /tmp log fallback)" test_tmp_log_without_record_is_unknown

# ── Results: decided by the exit file alone ──────────────────────────────────

test_ok_line() {
    _fakes; _job a "ok"; _end a 0
    _run a
    assert_eq 0 "$RC" "a job whose exit file says 'exit 0' → exit 0" || return 1
    assert_eq "a: OK (exit 0)" "$OUT" "exactly one result line, no summary when the log has none"
}
run_test "exit file 'exit 0' → 'a: OK (exit 0)', exit 0" test_ok_line

test_failed_line() {
    _fakes; _job a "boom"; _end a 3
    _run a
    assert_eq 1 "$RC" "a failed job → exit 1" || return 1
    assert_eq "a: FAILED (exit 3)" "$OUT" "the failure line carries the exit code, one line"
}
run_test "exit file 'exit 3' → 'a: FAILED (exit 3)', exit 1" test_failed_line

test_failed_by_signal_names_it() {
    _fakes; _job a "eating memory"; _end a 137
    _run a
    assert_eq 1 "$RC" "killed by a signal is a failure" || return 1
    assert_eq "a: FAILED (exit 137 = SIGKILL)" "$OUT" "rc 128+N names signal N (137: the memory cap's OOM kill)"
}
run_test "exit file 'exit 137' → 'FAILED (exit 137 = SIGKILL)'" test_failed_by_signal_names_it

test_after_signal_is_named() {
    _fakes; _job a "ran on"; _exitfile a "exit 0 after HUP"; _gone a
    _run a
    assert_eq 0 "$RC" "the job ran to its end with 0 (output: $OUT)" || return 1
    assert_eq "a: OK (exit 0; its pane got SIGHUP while it ran)" "$OUT" "the hang-up is named" || return 1
    _job b "ran on"; _exitfile b "exit 129 after HUP"; _gone b
    _run b
    assert_eq "b: FAILED (exit 129 = SIGHUP; its pane got SIGHUP while it ran)" "$OUT" "and when the job died of it"
}
run_test "'exit <rc> after <SIG>' → the result plus 'its pane got SIG… while it ran'" test_after_signal_is_named

# The F4 incident and the retired 30-s rule: the LOG says EXIT_CODE everywhere, even as its final line, but
# there is no exit file and the pane lives → the job runs.
test_log_text_never_finishes() {
    _fakes; _job a "EXIT_CODE: 0" "measured: EXIT_CODE: 137" "EXIT_CODE: 0"
    _run a --timeout 1
    echo "    measured: '$OUT' rc=$RC with EXIT_CODE lines (incl. the final one) and no exit file"
    assert_eq 124 "$RC" "still running at --timeout" || return 1
    assert_contains "$OUT" "a: TIMEOUT" "named as still running" || return 1
    _end a 0 "all done"
    _run a
    assert_eq "a: OK (exit 0)" "$OUT" "finished once the exit file is there"
}
run_test "EXIT_CODE text in the log (even its final line) never finishes the wait — only the exit file" test_log_text_never_finishes

test_exit_file_with_live_pane_finishes_at_once() {
    _fakes; _job a "done"; _exitfile a "exit 0"   # the pane is still running its postlude (gpi done)
    _run a --timeout 5
    assert_eq 0 "$RC" "the exit file decides; no grace wait (output: $OUT)" || return 1
    assert_eq "a: OK (exit 0)" "$OUT" "one line"
}
run_test "an exit file while the pane still lives → finished at once" test_exit_file_with_live_pane_finishes_at_once

test_each_job_reported_once() {
    _fakes; _job a "a runs"; _job b "b runs"
    POLL=0.2 _run_bg a b a
    sleep 0.6; _end a 0
    sleep 0.6; _end b 4
    _join
    echo "    measured output: $(tr '\n' '|' <<< "$OUT")"
    assert_eq 1 "$RC" "one job failed → exit 1" || return 1
    assert_eq 1 "$(_count '^a: OK (exit 0)$')" "a reported exactly once (named twice)" || return 1
    assert_eq 1 "$(_count '^b: FAILED (exit 4)$')" "b reported exactly once" || return 1
    assert_eq 2 "$(wc -l <<< "$OUT" | tr -d ' ')" "two lines in all" || return 1
    assert_eq "a: OK (exit 0)" "$(head -1 <<< "$OUT")" "in the order they finished"
}
run_test "several jobs: each reported once, as it finishes; a repeated name counts once" test_each_job_reported_once

# ── Deaths ───────────────────────────────────────────────────────────────────

test_died_at_launch_exit_file() {
    _fakes; _job a; _exitfile a "died at launch"; _gone a
    _run a
    assert_eq 1 "$RC" "died at launch is a failure" || return 1
    assert_eq "a: DIED (died at launch)" "$OUT" "says so"
}
run_test "exit file 'died at launch' → 'DIED (died at launch)'" test_died_at_launch_exit_file

test_garbled_exit_file() {
    _fakes; _job a; _exitfile a "exit soon"; _gone a
    _run a
    assert_eq 1 "$RC" "an exit file it cannot read is no success" || return 1
    assert_eq "a: DIED (unreadable exit file: exit soon)" "$OUT" "quotes what it found"
}
run_test "an unreadable exit file → DIED quoting it, never OK" test_garbled_exit_file

test_no_exit_file_pane_gone() {
    _fakes; _job a "half way" "EXIT_CODE: 0"; _gone a   # SIGKILLed pane: nothing could write the file
    _run a
    assert_eq 1 "$RC" "a vanished job is a failure (output: $OUT)" || return 1
    assert_eq "a: DIED (no exit file, pane gone)" "$OUT" "the log's EXIT_CODE text does not rescue it"
}
run_test "no exit file and the pane gone → 'DIED (no exit file, pane gone)'" test_no_exit_file_pane_gone

test_reused_pid_is_gone() {
    # The recorded pid now belongs to another process (a different start time): the pane is gone.
    _fakes; _job a "half way"
    local pid; pid=$(cat "$TEST_TMPDIR/pane-a")
    printf '%s\n%s\npane %s %s\n' "$(_log a)" "$(_log a).exit" "$pid" "1" > "$TEST_TMPDIR/jobs/a.log-path"
    _run a --timeout 2
    assert_eq 1 "$RC" "a pid whose start time differs is not the pane (output: $OUT)" || return 1
    assert_eq "a: DIED (no exit file, pane gone)" "$OUT" "a reused pid never keeps the wait alive"
}
run_test "a recorded pid reused by another process → the pane is gone" test_reused_pid_is_gone

test_no_pane_line_is_gone() {
    # No pane line: the launcher could not read the pane (it was already gone) — without an exit file, DIED.
    _fakes; _job a "x"; printf '%s\n%s\n' "$(_log a)" "$(_log a).exit" > "$TEST_TMPDIR/jobs/a.log-path"
    _run a --timeout 2
    assert_eq "a: DIED (no exit file, pane gone)" "$OUT" "nothing left that could write the file"
}
run_test "a record without a pane line and no exit file → DIED" test_no_pane_line_is_gone

# ── Timeout ──────────────────────────────────────────────────────────────────

test_timeout() {
    _fakes; _job a "running"; _job b "running"; _end b 0
    _run a b --timeout 1
    assert_eq 124 "$RC" "a job still running at --timeout → 124 (output: $OUT)" || return 1
    assert_contains "$OUT" "b: OK (exit 0)" "the finished job is reported" || return 1
    assert_contains "$OUT" "a: TIMEOUT (still running after" "the running one is named" || return 1
    _run a --timeout 0
    assert_eq 124 "$RC" "--timeout 0 checks once and returns" || return 1
    assert_eq 1 "$(_count 'a: ')" "one line for a"
}
run_test "--timeout: finished jobs reported, running ones named TIMEOUT, exit 124" test_timeout

test_timeout_after_a_failure_is_1() {
    _fakes; _job a "running"; _job b "boom"; _end b 2
    _run a b --timeout 1
    assert_eq 1 "$RC" "a known failure outranks the timeout (output: $OUT)" || return 1
    assert_contains "$OUT" "a: TIMEOUT" "the running job is still named"
}
run_test "--timeout with a job already failed → exit 1 (the failure is decisive)" test_timeout_after_a_failure_is_1

# ── Suite summaries (read from the log once the exit file says the job ended) ─

test_summary_run_sh() {
    _fakes
    _job r "Running suites" "  Passed:  12" "  Failed:  2" "════" "Test Suites: 9 total" "  Passed: 8" \
        "  Failed: 1" "    - test-x"
    _end r 1
    _run r
    assert_eq "r: FAILED (exit 1) — Passed: 8 / Failed: 1" "$OUT" "run.sh's final counts"
}
run_test "summary: run.sh 'Passed: N' / 'Failed: N' (the last block)" test_summary_run_sh

test_summary_run_sh_all_passed() {
    _fakes
    _job r "  Failed:  2" "Test Suites: 9 total" "  Passed: 9" "" "All suites passed."
    _end r 0
    _run r
    assert_eq "r: OK (exit 0) — Passed: 9 / Failed: 0" "$OUT" "no Failed line after the last Passed → 0"
}
run_test "summary: run.sh all passed (no Failed line) → Failed: 0, an earlier suite's Failed ignored" test_summary_run_sh_all_passed

test_summary_ansi() {
    _fakes; _job r "$(printf '  \033[0;32mPassed: 5\033[0m')"; _end r 0
    _run r
    assert_eq "r: OK (exit 0) — Passed: 5 / Failed: 0" "$OUT" "colour codes stripped"
}
run_test "summary: colour codes are stripped" test_summary_ansi

test_summary_pytest() {
    _fakes; _job p "tests/test_a.py ..F." "FAILED tests/test_a.py::test_x - assert 1 == 2" \
        "========= 12 passed, 1 failed, 2 skipped in 3.21s ========="
    _end p 1
    _run p
    assert_eq "p: FAILED (exit 1) — 12 passed, 1 failed, 2 skipped" "$OUT" "pytest's count line" || return 1
    _job q "...." "4 passed in 0.12s"; _end q 0
    _run q
    assert_eq "q: OK (exit 0) — 4 passed" "$OUT" "pytest -q's count line"
}
run_test "summary: pytest '=== N passed, M failed in Xs ===' and -q 'N passed in Xs'" test_summary_pytest

test_summary_e2e() {
    _fakes; _job e "  Passed:  3" "E2E Summary: 3 passed, 1 failed (4 tests)" "cleanup done"
    _end e 1
    _run e
    assert_eq "e: FAILED (exit 1) — 3 passed, 1 failed (4 tests)" "$OUT" "e2e-podman's summary wins"
}
run_test "summary: e2e-podman 'E2E Summary: …' (wins over inner suite counts)" test_summary_e2e

# ── Real launches (private tmux server, jobs of a few seconds) ───────────────

# _real_env — a private tmux server and the launcher's mocks (no GPI state, no cgroup probe, no launch
# registry). Nothing is exported: every call below passes the environment inline, so no later test inherits it.
unset TMUX   # in a pane it names the live server and wins over TMUX_TMPDIR
_real_env() {
    REAL_TMUX="$(mktemp -d /tmp/taj-tmux.XXXXXX)"   # short path: a socket path is limited to ~108 bytes
    mkdir -p "$TEST_TMPDIR/mock" "$TEST_TMPDIR/jobs"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$TEST_TMPDIR/mock/gpi"; chmod +x "$TEST_TMPDIR/mock/gpi"
    REAL_PATH="$TEST_TMPDIR/mock:$PATH"
}
_real() {   # <cmd…> — run with the private server, the sandboxed record dir and the mocks
    TMUX_TMPDIR="$REAL_TMUX" TMUX_LAUNCH_JOBS_DIR="$TEST_TMPDIR/jobs" CONFIG_REPO="$TEST_TMPDIR/no-repo" \
        PATH="$REAL_PATH" "$@"
}
_real_done() { TMUX_TMPDIR="$REAL_TMUX" tmux kill-server 2>/dev/null || true; rm -rf "$REAL_TMUX"; }
_launch() { _real bash "$TMUX_LAUNCH" "$@" >/dev/null 2>&1; }
_real_await() { RC=0; OUT=$(AWAIT_JOBS_POLL=0.2 _real timeout 30 bash "$AWAIT" "$@" 2>&1) || RC=$?; }
_have_tmux() { command -v tmux >/dev/null 2>&1; }

test_real_launch_then_await() {
    _have_tmux || { skip_test "real launch" "no tmux here"; return 0; }
    _real_env; local s="taj-real-$$"
    _launch "$s" "await test" --mem none --log "$TEST_TMPDIR/real.log" \
        "echo 'measured: EXIT_CODE: 137'; echo 'EXIT_CODE: 0'; sleep 2; exit 3"
    _real_await "$s" --timeout 20
    _real_done
    echo "    measured: '$OUT' rc=$RC"
    assert_eq 1 "$RC" "the job's real exit code 3 → exit 1" || return 1
    assert_eq "$s: FAILED (exit 3)" "$OUT" "one line, from the launcher's exit file, not the job's own output"
}
run_test "real launch: await-jobs reports the job's exit code, not its printed EXIT_CODE lines" test_real_launch_then_await

test_real_kill_session_waits_for_the_job() {
    # CFG-1463: kill-session ends the job again (the pane forwards the hang-up); the pane writes its end first
    _have_tmux || { skip_test "real kill-session" "no tmux here"; return 0; }
    _real_env; local s="taj-kill-$$" t0
    _launch "$s" "kill test" --mem none --log "$TEST_TMPDIR/kill.log" "sleep 20; echo job-end"
    sleep 0.5
    _real tmux kill-session -t="$s"
    t0=$SECONDS
    _real_await "$s" --timeout 20
    _real_done
    echo "    measured: '$OUT' rc=$RC after $((SECONDS - t0)) s"
    assert_eq 1 "$RC" "the job ended of the hang-up: a failure" || return 1
    assert_eq "$s: FAILED (exit 129 = SIGHUP; its pane got SIGHUP while it ran)" "$OUT" "never DIED: the pane wrote the job's end" || return 1
    assert_file_not_contains "$TEST_TMPDIR/kill.log" "job-end" "the job did not run on to its end"
}
run_test "real launch: tmux kill-session ends the job → 'FAILED (exit 129 = SIGHUP; …SIGHUP…)'" test_real_kill_session_waits_for_the_job

test_real_sigkilled_pane_is_died() {
    _have_tmux || { skip_test "real SIGKILL" "no tmux here"; return 0; }
    _real_env; local s="taj-sigkill-$$" pid
    _launch "$s" "sigkill test" --mem none --log "$TEST_TMPDIR/sk.log" "sleep 20"
    pid=$(_real tmux list-panes -t="$s" -F '#{pane_pid}' 2>/dev/null | head -1)
    [[ -n "$pid" ]] && kill -KILL "$pid"
    _real_await "$s" --timeout 20
    _real_done
    echo "    measured: '$OUT' rc=$RC"
    assert_eq 1 "$RC" "a SIGKILLed pane is a failure" || return 1
    assert_eq "$s: DIED (no exit file, pane gone)" "$OUT" "nothing could write its exit file"
}
run_test "real launch: the pane shell SIGKILLed → 'DIED (no exit file, pane gone)'" test_real_sigkilled_pane_is_died

test_afx_dispatches_await_jobs() {
    local out rc=0
    out=$(CONFIG_REPO="$REPO_ROOT" bash "$REPO_ROOT/setup/scripts/afx.sh" --which await-jobs 2>&1) || rc=$?
    assert_eq 0 "$rc" "afx knows the verb (output: $out)" || return 1
    assert_eq "$REPO_ROOT/setup/scripts/await-jobs.sh" "$out" "afx await-jobs runs setup/scripts/await-jobs.sh"
}
run_test "afx await-jobs resolves to setup/scripts/await-jobs.sh" test_afx_dispatches_await_jobs

_reap; rm -f "$PANES_FILE"

suite_summary
