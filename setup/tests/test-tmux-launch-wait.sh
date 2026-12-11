#!/usr/bin/env bash
# Tests for `tmux-launch.sh wait <name>… [--timeout <sec>]` (tmux-launch-wait.sh, CFG-1437).
#
# lrn 2026-12-10 F4: two gate monitors reported "finished" on test output that merely CONTAINED the text
# EXIT_CODE ("measured: EXIT_CODE: 137"), and one reported a result twice — every session hand-wrote its own
# wait loop and matched the marker as a substring. The verb waits for the log's LAST line to be exactly
# `EXIT_CODE: <rc>` and prints one line per job.
#
# The wait cases run against fake logs and a FAKE tmux (its list-sessions answers from a file); only the
# "real launch" cases start tmux, on a PRIVATE server, with jobs of a few seconds.
source "$(dirname "$0")/test-helpers.sh"

WAIT="$REPO_ROOT/setup/scripts/tmux-launch-wait.sh"
TMUX_LAUNCH="$REPO_ROOT/setup/scripts/tmux-launch.sh"

suite_header "tmux-launch wait — one anchored result line per job (CFG-1437)"

# ── Fakes ────────────────────────────────────────────────────────────────────

# _fakes — a fake tmux whose list-sessions prints $TEST_TMPDIR/live (absent: "no server running"; a `broken`
# file: any other error), and counts its calls in $TEST_TMPDIR/calls
_fakes() {
    mkdir -p "$TEST_TMPDIR/bin" "$TEST_TMPDIR/jobs" "$TEST_TMPDIR/logs" "$TEST_TMPDIR/tmp"
    cat > "$TEST_TMPDIR/bin/tmux" << 'EOF'
#!/usr/bin/env bash
d="${FAKE_TMUX_DIR:?}"
echo "$*" >> "$d/calls"
case "$1" in
    list-sessions)
        [[ -f "$d/broken" ]] && { echo "lost server" >&2; exit 1; }
        [[ -f "$d/live" ]] || { echo "no server running on $d/sock" >&2; exit 1; }
        cat "$d/live" ;;
    *) echo "unexpected: $*" >> "$d/unexpected"; exit 1 ;;
esac
EOF
    chmod +x "$TEST_TMPDIR/bin/tmux"
    : > "$TEST_TMPDIR/live"
}

# _job <name> [line…] — a job tmux-launch started: its log (header + lines), its record, its live session
_job() {
    local name="$1" log="$TEST_TMPDIR/logs/$1.log"; shift
    printf '=== tmux-launch ===\nSession: %s\n===================\n\n' "$name" > "$log"
    [[ $# -gt 0 ]] && printf '%s\n' "$@" >> "$log"
    printf '%s\n' "$log" > "$TEST_TMPDIR/jobs/$name.log-path"
    echo "$name" >> "$TEST_TMPDIR/live"
}
_log() { echo "$TEST_TMPDIR/logs/$1.log"; }
_gone() { grep -vxF "$1" "$TEST_TMPDIR/live" > "$TEST_TMPDIR/live.new" || true; mv "$TEST_TMPDIR/live.new" "$TEST_TMPDIR/live"; }
# _end <name> <rc> [line…] — the job printed its last lines, tmux-launch appended EXIT_CODE, the session ended
_end() {
    local name="$1" rc="$2"; shift 2
    [[ $# -gt 0 ]] && printf '%s\n' "$@" >> "$(_log "$name")"
    echo "EXIT_CODE: $rc" >> "$(_log "$name")"
    _gone "$name"
}
_calls() { { cat "$TEST_TMPDIR/calls" 2>/dev/null || true; } | grep -c '^list-sessions' || true; }

# _run [args…] — the verb against the fakes; sets OUT and RC. POLL/GRACE override the defaults per test.
_run() {
    RC=0
    OUT=$(PATH="$TEST_TMPDIR/bin:$PATH" FAKE_TMUX_DIR="$TEST_TMPDIR" TMUX_LAUNCH_JOBS_DIR="$TEST_TMPDIR/jobs" \
        TMUX_LAUNCH_WAIT_TMP="$TEST_TMPDIR/tmp" TMUX_LAUNCH_WAIT_POLL="${POLL:-0.1}" \
        TMUX_LAUNCH_WAIT_GRACE="${GRACE:-30}" timeout 30 bash "$WAIT" "$@" 2>&1) || RC=$?
}
# _run_bg [args…] — the same in the background; _join collects OUT and RC
_run_bg() {
    ( _run "$@"; printf '%s\n' "$OUT" > "$TEST_TMPDIR/bg.out"; echo "$RC" > "$TEST_TMPDIR/bg.rc" ) &
    BG=$!
}
_join() { wait "$BG"; OUT=$(cat "$TEST_TMPDIR/bg.out"); RC=$(cat "$TEST_TMPDIR/bg.rc"); }
# _polled <n> — wait (max 10 s) until the waiter has asked tmux n times, so "not finished yet" is not vacuous
_polled() { local i; for i in $(seq 1 100); do (( $(_calls) >= $1 )) && return 0; sleep 0.1; done; return 1; }
_count() { grep -c -- "$1" <<< "$OUT" || true; }

# ── Usage ────────────────────────────────────────────────────────────────────

test_no_names_is_usage() {
    _fakes; _run
    assert_eq 2 "$RC" "no job names → exit 2 (output: $OUT)" || return 1
    assert_contains "$OUT" "Usage" "prints the usage"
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
    assert_not_contains "$OUT" "a: pass" "nothing is waited for when a name is wrong (a typo surfaces at once)"
}
run_test "an unknown job → error line naming it, exit 2, nothing waited for" test_unknown_job

test_name_with_slash_refused() {
    _fakes; _run ../jobs/a
    assert_eq 2 "$RC" "a name with '/' is not a job name (output: $OUT)" || return 1
    assert_eq 0 "$(_calls)" "refused before tmux is asked"
}
run_test "a name with '/' is refused (exit 2) before anything is read" test_name_with_slash_refused

# ── Results ──────────────────────────────────────────────────────────────────

test_pass_line() {
    _fakes; _job a "ok"; _end a 0
    _run a
    assert_eq 0 "$RC" "a passed job → exit 0" || return 1
    assert_eq "a: pass (EXIT_CODE 0)" "$OUT" "exactly one result line, no summary when the log has none"
}
run_test "a finished job with EXIT_CODE 0 → 'a: pass (EXIT_CODE 0)', exit 0" test_pass_line

test_fail_line() {
    _fakes; _job a "boom"; _end a 3
    _run a
    assert_eq 1 "$RC" "a failed job → exit 1" || return 1
    assert_contains "$OUT" "a: FAIL (EXIT_CODE 3)" "the failure line carries the exit code" || return 1
    assert_eq 1 "$(_count 'a: ')" "one line for the job"
}
run_test "a finished job with EXIT_CODE 3 → 'a: FAIL (EXIT_CODE 3)', exit 1" test_fail_line

# The F4 incident: the log CONTAINS the text, mid-file and inside a line, while the job still runs.
test_marker_mid_file_or_inside_a_line_does_not_finish() {
    _fakes; _job a "EXIT_CODE: 0" "suite 7 ok" "measured: EXIT_CODE: 137"
    _run_bg a
    _polled 3 || { echo "    the waiter never polled"; return 1; }
    [[ -f "$TEST_TMPDIR/bg.rc" ]] && { echo "    finished early: $(cat "$TEST_TMPDIR/bg.out")"; return 1; }
    local polls; polls=$(_calls)
    _end a 0 "all done"
    _join
    echo "    measured: $polls polls saw the misleading lines without finishing; output '$OUT'"
    assert_eq 0 "$RC" "it finishes on the real EXIT_CODE line" || return 1
    assert_eq "a: pass (EXIT_CODE 0)" "$OUT" "exactly one line, the real exit code (not 137)"
}
run_test "an EXIT_CODE line mid-file or inside a line never counts — only the final line" test_marker_mid_file_or_inside_a_line_does_not_finish

test_partial_last_line_does_not_finish() {
    _fakes; _job a "running"; printf 'EXIT_CODE: 1' >> "$(_log a)"   # no newline: a line still being written
    _run a --timeout 1
    assert_eq 124 "$RC" "a final line without its newline is not the marker (output: $OUT)" || return 1
    assert_not_contains "$OUT" "FAIL" "not reported as failed"
}
run_test "a final 'EXIT_CODE: 1' without its newline (still being written) does not finish" test_partial_last_line_does_not_finish

test_matching_last_line_while_session_lives_waits_for_grace() {
    _fakes; _job a "EXIT_CODE: 0"   # the job printed the marker itself and goes on, session alive
    GRACE=60 _run a --timeout 1
    assert_eq 124 "$RC" "alive + matching line inside the grace → still waiting (output: $OUT)" || return 1
    GRACE=0 _run a
    assert_eq 0 "$RC" "alive + matching line, unchanged past the grace (remain-on-exit) → finished" || return 1
    assert_eq "a: pass (EXIT_CODE 0)" "$OUT" "one line"
}
run_test "matching last line while the session lives: finished only once unchanged past the grace" test_matching_last_line_while_session_lives_waits_for_grace

test_each_job_reported_once() {
    _fakes; _job a "a runs"; _job b "b runs"
    _run_bg a b a
    _polled 2 || { echo "    the waiter never polled"; return 1; }
    _end a 0
    _polled 6 || { echo "    the waiter stopped polling"; return 1; }
    _end b 4
    _join
    echo "    measured output: $(tr '\n' '|' <<< "$OUT")"
    assert_eq 1 "$RC" "one job failed → exit 1" || return 1
    assert_eq 1 "$(_count '^a: pass (EXIT_CODE 0)$')" "a reported exactly once (named twice)" || return 1
    assert_eq 1 "$(_count '^b: FAIL (EXIT_CODE 4)$')" "b reported exactly once" || return 1
    assert_eq 2 "$(wc -l <<< "$OUT" | tr -d ' ')" "two lines in all"
}
run_test "several jobs: each reported once, as it finishes; a repeated name counts once" test_each_job_reported_once

test_died_job() {
    _fakes; _job a "half way"; _gone a
    _run a
    assert_eq 1 "$RC" "a died job is a failure (output: $OUT)" || return 1
    assert_contains "$OUT" "a: DIED (no EXIT_CODE line, session gone)" "says it died"
}
run_test "session gone without an EXIT_CODE line → 'DIED', exit 1, no endless wait" test_died_job

test_no_tmux_answer_proves_nothing() {
    _fakes; _job a "half way"; _gone a; touch "$TEST_TMPDIR/broken"
    _run a --timeout 1
    assert_eq 124 "$RC" "tmux cannot be asked → nothing is proven dead (output: $OUT)" || return 1
    assert_not_contains "$OUT" "DIED" "never DIED on a tmux error"
}
run_test "tmux cannot be asked (an error other than 'no server') → keeps waiting, never DIED" test_no_tmux_answer_proves_nothing

test_no_server_means_gone() {
    _fakes; _job a "half way"; rm -f "$TEST_TMPDIR/live"
    _run a
    assert_eq 1 "$RC" "no tmux server → the session is gone (output: $OUT)" || return 1
    assert_contains "$OUT" "a: DIED" "and the job died"
}
run_test "no tmux server running → the session is gone → DIED" test_no_server_means_gone

test_timeout() {
    _fakes; _job a "running"; _job b "running"; _end b 0
    _run a b --timeout 1
    assert_eq 124 "$RC" "a job still running at --timeout → 124 (output: $OUT)" || return 1
    assert_contains "$OUT" "b: pass (EXIT_CODE 0)" "the finished job is reported" || return 1
    assert_contains "$OUT" "a: TIMEOUT" "the running one is named" || return 1
    _run a --timeout 0
    assert_eq 124 "$RC" "--timeout 0 checks once and returns" || return 1
    assert_eq 1 "$(_count 'a: ')" "one line for a"
}
run_test "--timeout: finished jobs reported, running ones named, exit 124" test_timeout

test_timeout_after_a_failure_is_1() {
    _fakes; _job a "running"; _job b "boom"; _end b 2
    _run a b --timeout 1
    assert_eq 1 "$RC" "a known failure outranks the timeout (output: $OUT)" || return 1
    assert_contains "$OUT" "a: TIMEOUT" "the running job is still named"
}
run_test "--timeout with a job already failed → exit 1 (the failure is decisive)" test_timeout_after_a_failure_is_1

# ── Suite summaries ──────────────────────────────────────────────────────────

test_summary_run_sh() {
    _fakes
    _job r "Running suites" "  Passed:  12" "  Failed:  2" "════" "Test Suites: 9 total" "  Passed: 8" \
        "  Failed: 1" "    - test-x"
    _end r 1
    _run r
    assert_eq "r: FAIL (EXIT_CODE 1) — Passed: 8 / Failed: 1" "$(head -1 <<< "$OUT")" "run.sh's final counts"
}
run_test "summary: run.sh 'Passed: N' / 'Failed: N' (the last block)" test_summary_run_sh

test_summary_run_sh_all_passed() {
    _fakes
    _job r "  Failed:  2" "Test Suites: 9 total" "  Passed: 9" "" "All suites passed."
    _end r 0
    _run r
    assert_eq "r: pass (EXIT_CODE 0) — Passed: 9 / Failed: 0" "$OUT" "no Failed line after the last Passed → 0"
}
run_test "summary: run.sh all passed (no Failed line) → Failed: 0, an earlier suite's Failed ignored" test_summary_run_sh_all_passed

test_summary_ansi() {
    _fakes; _job r "$(printf '  \033[0;32mPassed: 5\033[0m')"; _end r 0
    _run r
    assert_eq "r: pass (EXIT_CODE 0) — Passed: 5 / Failed: 0" "$OUT" "colour codes stripped"
}
run_test "summary: colour codes are stripped" test_summary_ansi

test_summary_pytest() {
    _fakes; _job p "tests/test_a.py ..F." "FAILED tests/test_a.py::test_x - assert 1 == 2" \
        "========= 12 passed, 1 failed, 2 skipped in 3.21s ========="
    _end p 1
    _run p
    assert_eq "p: FAIL (EXIT_CODE 1) — 12 passed, 1 failed, 2 skipped" "$OUT" "pytest's count line" || return 1
    _job q "...." "4 passed in 0.12s"; _end q 0
    _run q
    assert_eq "q: pass (EXIT_CODE 0) — 4 passed" "$OUT" "pytest -q's count line"
}
run_test "summary: pytest '=== N passed, M failed in Xs ===' and -q 'N passed in Xs'" test_summary_pytest

test_summary_e2e() {
    _fakes; _job e "  Passed:  3" "E2E Summary: 3 passed, 1 failed (4 tests)" "cleanup done"
    _end e 1
    _run e
    assert_eq "e: FAIL (EXIT_CODE 1) — 3 passed, 1 failed (4 tests)" "$OUT" "e2e-podman's summary wins"
}
run_test "summary: e2e-podman 'E2E Summary: …' (wins over inner suite counts)" test_summary_e2e

# ── Resolving a job to its log ───────────────────────────────────────────────

test_fallback_tmp_log_with_meta() {
    _fakes
    printf 'x\nEXIT_CODE: 0\n' > "$TEST_TMPDIR/tmp/old.log"
    printf 'session: old\nstarted: now\n' > "$TEST_TMPDIR/tmp/old.log.meta"
    printf 'x\nEXIT_CODE: 0\n' > "$TEST_TMPDIR/tmp/stranger.log"
    printf 'session: someone-else\n' > "$TEST_TMPDIR/tmp/stranger.log.meta"
    _run old
    assert_eq "old: pass (EXIT_CODE 0)" "$OUT" "a job launched before the record existed: /tmp/<name>.log + its .meta" || return 1
    _run stranger
    assert_eq 2 "$RC" "a /tmp log whose .meta names another session is not this job (output: $OUT)"
}
run_test "no record: /tmp/<name>.log is used only when its .meta names that session" test_fallback_tmp_log_with_meta

test_record_pointing_at_missing_log() {
    _fakes; printf '%s\n' "$TEST_TMPDIR/logs/gone.log" > "$TEST_TMPDIR/jobs/gone.log-path"
    _run gone
    assert_eq 2 "$RC" "a recorded log that no longer exists → exit 2 (output: $OUT)" || return 1
    assert_contains "$OUT" "gone:" "names the job"
}
run_test "a record whose log is missing → error line, exit 2" test_record_pointing_at_missing_log

# ── Real launches (private tmux server, jobs of a few seconds) ───────────────

# _real_env — a private tmux server and the launcher's mocks (no GPI state, no cgroup probe, no launch
# registry). Nothing is exported: every call below passes the environment inline, so no later test inherits it.
unset TMUX   # in a pane it names the live server and wins over TMUX_TMPDIR
_real_env() {
    REAL_TMUX="$(mktemp -d /tmp/tlw-tmux.XXXXXX)"   # short path: a socket path is limited to ~108 bytes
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
_real_wait() { RC=0; OUT=$(TMUX_LAUNCH_WAIT_POLL=0.2 _real timeout 30 bash "$TMUX_LAUNCH" wait "$@" 2>&1) || RC=$?; }

test_real_launch_then_wait() {
    command -v tmux >/dev/null 2>&1 || { echo "    (no tmux here)"; return 0; }
    _real_env; local s="tlw-real-$$"
    _launch "$s" "wait test" --mem none --log "$TEST_TMPDIR/real.log" \
        "echo 'measured: EXIT_CODE: 137'; echo 'EXIT_CODE: 0'; sleep 2; exit 3"
    _real_wait "$s" --timeout 20
    _real_done
    echo "    measured: '$OUT' rc=$RC"
    assert_eq 1 "$RC" "the job's real exit code 3 → exit 1" || return 1
    assert_eq "$s: FAIL (EXIT_CODE 3)" "$OUT" "one line, the launcher's EXIT_CODE, not the job's own output"
}
run_test "real launch: 'tmux-launch.sh wait' reports the job's exit code, not its printed EXIT_CODE lines" test_real_launch_then_wait

test_real_record_absolute_and_dropped() {
    command -v tmux >/dev/null 2>&1 || { echo "    (no tmux here)"; return 0; }
    _real_env; local s="tlw-rec-$$" rec
    ( cd "$TEST_TMPDIR" && _launch "$s" "rec" --mem none --log rel.log "sleep 3" )
    rec=$(cat "$TEST_TMPDIR/jobs/$s.log-path" 2>/dev/null)
    _launch "$s" "rec again" --mem none "sleep 3"   # the same name, now without --log
    _real_wait "$s" --timeout 0
    _real_done
    assert_eq "$TEST_TMPDIR/rel.log" "$rec" "a relative --log is recorded as an absolute path" || return 1
    assert_file_not_exists "$TEST_TMPDIR/jobs/$s.log-path" "a relaunch without --log drops the record" || return 1
    assert_eq 2 "$RC" "so wait cannot read the earlier run's log (output: $OUT)"
}
run_test "real launch: the record is absolute; a relaunch without --log drops it" test_real_record_absolute_and_dropped

test_dispatch_usage() {
    local out rc=0
    out=$(bash "$TMUX_LAUNCH" wait 2>&1) || rc=$?
    assert_eq 2 "$rc" "'tmux-launch.sh wait' with no names is the wait usage, exit 2 (output: $out)" || return 1
    assert_contains "$out" "wait <name>" "the wait verb's usage, not the launcher's"
}
run_test "'tmux-launch.sh wait' dispatches to the wait verb" test_dispatch_usage

suite_summary
