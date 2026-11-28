#!/usr/bin/env bash
# Tests for setup/scripts/verify-tier2.sh — `afx verify-tier2` (CFG-1093 P-E2E).
#
# Decided 2026-11-27: the verb launches the full suite and the Podman E2E as two background
# jobs and returns at once (Q-VT2-RUN (a)); `--status` prints ran / passed / unavailable for each
# (Q-VT2-SCOPE (a): full suite + E2E). The E2E job pushes the template first (sync.sh template-push
# --commit), as the Tier 2 rule orders, and tests that local template with e2e-podman.sh --source.
#
# Nothing here starts tmux, podman or the real suite: the launcher, the liveness check and every
# job step are stubs; the fixture repo is a scratch git repo.
source "$(dirname "$0")/test-helpers.sh"

SCRIPT="$REPO_ROOT/setup/scripts/verify-tier2.sh"

suite_header "verify-tier2.sh (CFG-1093: afx verify-tier2)"

# _fixture [clone] — a scratch repo under test ($TEST_TMPDIR/repo) and its template ($TEST_TMPDIR/tpl);
# "clone" leaves out setup/scripts/template-push.sh, i.e. the repo IS a template clone.
_fixture() {
    REPO="$TEST_TMPDIR/repo" TPL="$TEST_TMPDIR/tpl"
    create_git_repo "$REPO"
    mkdir -p "$REPO/setup/scripts" "$REPO/setup/tests"
    [[ "${1:-}" == clone ]] || echo '# stub' > "$REPO/setup/scripts/template-push.sh"
    echo '# stub' > "$REPO/setup/tests/run.sh"
    git -C "$REPO" add -A && git -C "$REPO" commit -qm fixture
    create_tracked_repo "$TPL" "$TEST_TMPDIR/tpl-remote.git"
    mkdir -p "$TEST_TMPDIR/stubs" "$TEST_TMPDIR/bin"
    : > "$TEST_TMPDIR/calls.log"; : > "$TEST_TMPDIR/launches.log"
    # launcher stub: logs "launch <session> <label> --log <log> <command>" one line per call
    cat > "$TEST_TMPDIR/stubs/launch.sh" <<EOF
#!/usr/bin/env bash
printf 'launch %s\n' "\$*" >> "$TEST_TMPDIR/launches.log"
printf '%s\n' "\$5" > "$TEST_TMPDIR/cmd-\$1"
exit \${STUB_LAUNCH_RC:-0}
EOF
    # liveness stub: a session is alive when $TEST_TMPDIR/alive-<session> exists
    cat > "$TEST_TMPDIR/stubs/alive.sh" <<EOF
#!/usr/bin/env bash
[[ -e "$TEST_TMPDIR/alive-\$1" ]]
EOF
    local s
    for s in sync e2e; do
        cat > "$TEST_TMPDIR/stubs/$s.sh" <<EOF
#!/usr/bin/env bash
echo "$s \$*" >> "$TEST_TMPDIR/calls.log"
echo "$s output"
[[ "$s" == e2e && -n "\${STUB_E2E_UPGRADED:-}" ]] && echo "Upgraded: 1.1 -> 1.2"
exit \${STUB_$(tr '[:lower:]' '[:upper:]' <<<"$s")_RC:-0}
EOF
    done
    # a podman that exists (the E2E availability check only looks it up)
    printf '#!/usr/bin/env bash\nexit 0\n' > "$TEST_TMPDIR/bin/podman"; chmod +x "$TEST_TMPDIR/bin/podman"
}

# _vt2 [args…] — run the verb against the fixture; sets RC and OUT
_vt2() {
    RC=0
    OUT=$(env CONFIG_REPO="$REPO" VT2_TEMPLATE="${VT2_TEMPLATE-$TPL}" VT2_STATE="$TEST_TMPDIR/state" \
        VT2_LAUNCH="$TEST_TMPDIR/stubs/launch.sh" VT2_ALIVE="$TEST_TMPDIR/stubs/alive.sh" \
        VT2_SYNC="$TEST_TMPDIR/stubs/sync.sh" VT2_E2E="$TEST_TMPDIR/stubs/e2e.sh" \
        VT2_PODMAN="${VT2_PODMAN-$TEST_TMPDIR/bin/podman}" \
        bash "$SCRIPT" "$@" 2>&1) || RC=$?
}

_launches() { grep -c '^launch ' "$TEST_TMPDIR/launches.log" || true; }
# _session <job> — the tmux session name the verb gave a job (from the launcher log)
_session() { awk -v j="vt2-$1-" '$1 == "launch" && index($2, j) == 1 { print $2 }' "$TEST_TMPDIR/launches.log" | tail -1; }
# _log <job> — the log path the verb gave a job
_log() { awk -v j="vt2-$1-" '$1 == "launch" && index($2, j) == 1 { for (i = 1; i <= NF; i++) if ($i == "--log") print $(i+1) }' "$TEST_TMPDIR/launches.log" | tail -1; }
# _finish <job> <rc> [lines…] — the job wrote its output and tmux-launch's EXIT_CODE line
_finish() {
    local log job="$1" rc="$2"; shift 2
    log="$(_log "$job")"
    printf '%s\n' "$@" >> "$log"
    echo "EXIT_CODE: $rc" >> "$log"
}

# ── Launch ───────────────────────────────────────────────────────────────────

t_launch_two_jobs() {
    _fixture
    _vt2
    assert_eq "0" "$RC" "exit 0 once both jobs are launched (output: $OUT)" || return 1
    assert_eq "2" "$(_launches)" "two jobs launched" || return 1
    assert_contains "$(_session suite)" "vt2-suite-" "a suite job" || return 1
    assert_contains "$(_session e2e)" "vt2-e2e-" "an E2E job" || return 1
    assert_contains "$(cat "$TEST_TMPDIR/cmd-$(_session suite)")" "$REPO/setup/tests/run.sh" "the suite job runs the repo's run.sh" || return 1
    assert_contains "$OUT" "afx verify-tier2 --status" "tells the caller how to read the result"
}
run_test "launch: suite and E2E start as two background jobs and the verb returns" t_launch_two_jobs

t_session_names_tmux_safe() {
    _fixture
    _vt2
    local s
    for s in "$(_session suite)" "$(_session e2e)"; do
        [[ "$s" =~ ^[A-Za-z0-9_-]+$ ]] || { assert_eq "tmux-safe" "$s" "session names carry no . or :"; return 1; }
    done
    assert_neq "$(_session suite)" "$(_session e2e)" "distinct session names"
}
run_test "launch: session names are tmux-safe and distinct" t_session_names_tmux_safe

t_usage_error() {
    _fixture
    _vt2 --bogus
    assert_eq "2" "$RC" "unknown option → 2" || return 1
    assert_eq "0" "$(_launches)" "nothing launched"
}
run_test "launch: an unknown option is a usage error and launches nothing" t_usage_error

t_refuse_while_running() {
    _fixture
    _vt2
    touch "$TEST_TMPDIR/alive-$(_session e2e)"
    _vt2
    assert_eq "3" "$RC" "a second launch while a job runs → 3 (output: $OUT)" || return 1
    assert_eq "2" "$(_launches)" "no new job launched" || return 1
    assert_contains "$OUT" "running" "says a job is still running"
}
run_test "launch: refused (exit 3) while a job of the previous run is still running" t_refuse_while_running

t_relaunch_after_finish() {
    _fixture
    _vt2
    _finish suite 0; _finish e2e 0
    _vt2
    assert_eq "0" "$RC" "a finished run does not block the next (output: $OUT)" || return 1
    assert_eq "4" "$(_launches)" "two more jobs launched"
}
run_test "launch: a finished run does not block a new one" t_relaunch_after_finish

t_launch_failure() {
    _fixture
    STUB_LAUNCH_RC=1 _vt2
    assert_eq "1" "$RC" "a job that fails to launch → 1 (output: $OUT)"
}
run_test "launch: a launcher failure is exit 1" t_launch_failure

t_podman_missing() {
    _fixture
    VT2_PODMAN="$TEST_TMPDIR/bin/no-such-podman" _vt2
    assert_eq "0" "$RC" "the suite still launches (output: $OUT)" || return 1
    assert_eq "1" "$(_launches)" "only the suite job" || return 1
    assert_contains "$(_session suite)" "vt2-suite-" "it is the suite" || return 1
    assert_contains "$OUT" "unavailable" "says the E2E is unavailable" || return 1
    VT2_PODMAN="$TEST_TMPDIR/bin/no-such-podman" _vt2 --status
    assert_contains "$OUT" "e2e: unavailable" "status names the E2E unavailable" || return 1
    assert_contains "$OUT" "podman" "and why"
}
run_test "launch: without podman the E2E is unavailable, the suite still runs" t_podman_missing

t_no_template_checkout() {
    _fixture
    VT2_TEMPLATE="$TEST_TMPDIR/no-template" _vt2
    assert_eq "1" "$(_launches)" "only the suite job (output: $OUT)" || return 1
    VT2_TEMPLATE="$TEST_TMPDIR/no-template" _vt2 --status
    assert_contains "$OUT" "e2e: unavailable" "E2E unavailable without a template checkout" || return 1
    assert_contains "$OUT" "$TEST_TMPDIR/no-template" "names the missing template"
}
run_test "launch: without a template checkout the E2E is unavailable" t_no_template_checkout

t_upgrade_path_passed_on() {
    _fixture
    _vt2 --upgrade-path
    assert_contains "$(cat "$TEST_TMPDIR/cmd-$(_session e2e)")" "--upgrade-path" "the E2E job gets --upgrade-path"
}
run_test "launch: --upgrade-path reaches the E2E job" t_upgrade_path_passed_on

# ── The E2E job ──────────────────────────────────────────────────────────────

# _job <e2e command line from the launcher> — run what tmux would have run, with the stubs
_job() {
    local cmd; cmd="$(cat "$TEST_TMPDIR/cmd-$(_session e2e)")"
    RC=0
    OUT=$(env CONFIG_REPO="$REPO" VT2_TEMPLATE="$TPL" VT2_STATE="$TEST_TMPDIR/state" \
        VT2_SYNC="$TEST_TMPDIR/stubs/sync.sh" VT2_E2E="$TEST_TMPDIR/stubs/e2e.sh" bash -c "$cmd" 2>&1) || RC=$?
}

t_job_pushes_then_tests_template() {
    _fixture
    _vt2; : > "$TEST_TMPDIR/calls.log"
    _job
    assert_eq "0" "$RC" "job exit 0 (output: $OUT)" || return 1
    assert_eq "sync e2e" "$(awk '{print $1}' "$TEST_TMPDIR/calls.log" | paste -sd' ' -)" "template-push, then the E2E" || return 1
    assert_file_contains "$TEST_TMPDIR/calls.log" "sync template-push --commit" "template-push --commit" || return 1
    assert_file_contains "$TEST_TMPDIR/calls.log" "e2e --source $TPL" "E2E tests the local template"
}
run_test "E2E job: template-push --commit, then e2e-podman --source <template>" t_job_pushes_then_tests_template

t_job_pulls_template_first() {
    _fixture
    local other="$TEST_TMPDIR/tpl-other"
    git clone -q "$TEST_TMPDIR/tpl-remote.git" "$other"
    echo "upstream" > "$other/upstream.txt"; git -C "$other" add upstream.txt
    git -C "$other" -c user.email=t@t -c user.name=t commit -qm upstream; git -C "$other" push -q origin HEAD
    _vt2; : > "$TEST_TMPDIR/calls.log"
    _job
    assert_eq "0" "$RC" "job exit 0 (output: $OUT)" || return 1
    assert_file_exists "$TPL/upstream.txt" "the template was pulled before the push"
}
run_test "E2E job: the template is pulled (--ff-only) before template-push" t_job_pulls_template_first

t_job_pull_failure_stops() {
    _fixture
    local other="$TEST_TMPDIR/tpl-other"
    git clone -q "$TEST_TMPDIR/tpl-remote.git" "$other"
    echo "upstream" > "$other/upstream.txt"; git -C "$other" add upstream.txt
    git -C "$other" -c user.email=t@t -c user.name=t commit -qm upstream; git -C "$other" push -q origin HEAD
    echo "local" > "$TPL/local.txt"; git -C "$TPL" add local.txt; git -C "$TPL" commit -qm local
    _vt2; : > "$TEST_TMPDIR/calls.log"
    _job
    assert_neq "0" "$RC" "a template that cannot fast-forward fails the job (output: $OUT)" || return 1
    assert_contains "$OUT" "pull" "says the pull failed" || return 1
    assert_eq "" "$(cat "$TEST_TMPDIR/calls.log")" "nothing pushed into a stale template, no E2E"
}
run_test "E2E job: a template that cannot fast-forward fails the job before any push" t_job_pull_failure_stops

t_job_push_abort_skips_e2e() {
    _fixture
    _vt2; : > "$TEST_TMPDIR/calls.log"
    STUB_SYNC_RC=1 _job
    assert_eq "1" "$RC" "a template-push abort fails the job (output: $OUT)" || return 1
    assert_file_not_contains "$TEST_TMPDIR/calls.log" "e2e " "no E2E against a template that was not pushed"
}
run_test "E2E job: a template-push abort (exit 1) fails the job without running the E2E" t_job_push_abort_skips_e2e

t_job_push_partial_still_tests() {
    _fixture
    _vt2; : > "$TEST_TMPDIR/calls.log"
    STUB_SYNC_RC=3 _job
    assert_eq "0" "$RC" "partial push: the E2E still runs and decides (output: $OUT)" || return 1
    assert_file_contains "$TEST_TMPDIR/calls.log" "e2e --source" "E2E ran" || return 1
    _finish suite 0; _finish e2e 0 "E2E Summary: 1 passed, 0 failed (1 tests)"
    _vt2 --status
    assert_eq "4" "$RC" "held files: not a full pass (output: $OUT)" || return 1
    assert_contains "$OUT" "held" "status says files were held from the template"
}
run_test "E2E job: a partial template-push (exit 3) runs the E2E, status flags the held files" t_job_push_partial_still_tests

t_job_upgrade_path() {
    _fixture
    _vt2 --upgrade-path; : > "$TEST_TMPDIR/calls.log"
    _job
    assert_file_contains "$TEST_TMPDIR/calls.log" "e2e --source $TPL --test upgrade-path" "upgrade-path test"
}
run_test "E2E job: --upgrade-path runs e2e-podman --test upgrade-path" t_job_upgrade_path

t_job_template_clone() {
    _fixture clone
    _vt2; : > "$TEST_TMPDIR/calls.log"
    _job
    assert_eq "0" "$RC" "job exit 0 (output: $OUT)" || return 1
    assert_file_not_contains "$TEST_TMPDIR/calls.log" "sync " "no template-push in a template clone" || return 1
    assert_file_contains "$TEST_TMPDIR/calls.log" "e2e --source $REPO" "a template clone tests itself"
}
run_test "E2E job: in a template clone (no template-push.sh) the repo tests itself" t_job_template_clone

# ── Status ───────────────────────────────────────────────────────────────────

t_status_not_run() {
    _fixture
    _vt2 --status
    assert_eq "4" "$RC" "nothing launched yet → 4" || return 1
    assert_contains "$OUT" "not run" "says so"
}
run_test "status: before any run, both jobs are 'not run' (exit 4)" t_status_not_run

t_status_both_passed() {
    _fixture
    _vt2
    _finish suite 0 $'\e[1mTest Suites: 12 total\e[0m' $'  \e[32mPassed: 12\e[0m' "All suites passed."
    _finish e2e 0 "E2E Summary: 1 passed, 0 failed (1 tests)"
    _vt2 --status
    assert_eq "0" "$RC" "both passed on an unchanged tree → 0 (output: $OUT)" || return 1
    assert_contains "$OUT" "suite: passed" "suite passed" || return 1
    assert_contains "$OUT" "suite: passed — 12 suites, 12 passed" "with the suite's measured counts" || return 1
    assert_contains "$OUT" "e2e: passed" "E2E passed" || return 1
    assert_contains "$OUT" "1 passed, 0 failed" "with the E2E summary" || return 1
    assert_not_contains "$OUT" $'\e[' "no ANSI escapes in the status"
}
run_test "status: both passed on the unchanged tree → exit 0 with the measured counts" t_status_both_passed

t_status_failed() {
    _fixture
    _vt2
    _finish suite 1 "  - test-foo" "Failed: 1"
    _finish e2e 0 "E2E Summary: 1 passed, 0 failed (1 tests)"
    _vt2 --status
    assert_eq "1" "$RC" "a failed job → 1 (output: $OUT)" || return 1
    assert_contains "$OUT" "suite: FAILED (exit 1)" "names the failure and its code" || return 1
    assert_contains "$OUT" "test-foo" "shows the end of its log"
}
run_test "status: a failed job → exit 1, FAILED with its exit code and log tail" t_status_failed

t_status_running() {
    _fixture
    _vt2
    _finish suite 0 "Test Suites: 3 total"
    touch "$TEST_TMPDIR/alive-$(_session e2e)"
    _vt2 --status
    assert_eq "3" "$RC" "a job still running → 3 (output: $OUT)" || return 1
    assert_contains "$OUT" "e2e: running" "says running"
}
run_test "status: a job still running → exit 3" t_status_running

t_status_died() {
    _fixture
    _vt2
    _finish suite 0 "Test Suites: 3 total"
    echo "half a log" >> "$(_log e2e)"
    _vt2 --status
    assert_eq "1" "$RC" "a job gone without an exit code → 1 (output: $OUT)" || return 1
    assert_contains "$OUT" "e2e: died" "says it died"
}
run_test "status: a job whose session is gone without EXIT_CODE died → exit 1" t_status_died

t_status_stale_after_edit() {
    _fixture
    _vt2
    _finish suite 0 "Test Suites: 3 total"; _finish e2e 0 "E2E Summary: 1 passed, 0 failed (1 tests)"
    echo "edited" >> "$REPO/README.md"
    _vt2 --status
    assert_eq "4" "$RC" "a tree changed since launch → 4, not 0 (output: $OUT)" || return 1
    assert_contains "$OUT" "CHANGED since launch" "says the results are for another tree" || return 1
    assert_contains "$OUT" "README.md" "names the file that changed"
}
run_test "status: an edit after launch makes the passes stale (exit 4) and names the file" t_status_stale_after_edit

t_status_session_state_not_stale() {
    _fixture
    printf 'ctx\n' > "$REPO/session-context.md"; printf 'b\n' > "$REPO/backlog.md"
    mkdir -p "$REPO/docs"; printf 'log\n' > "$REPO/docs/session-log.md"
    git -C "$REPO" add -A && git -C "$REPO" commit -qm state
    _vt2
    _finish suite 0 "Test Suites: 3 total"; _finish e2e 0 "E2E Summary: 1 passed, 0 failed (1 tests)"
    local f
    for f in session-context.md session-history.md next-session-task.md backlog.md docs/session-log.md; do
        echo "updated" >> "$REPO/$f"
    done
    mkdir -p "$REPO/cross-project/inbox"
    echo "row" >> "$REPO/cross-project/dashboard-cache.md"; echo "- [ ] item" >> "$REPO/cross-project/inbox/beta.md"
    _vt2 --status
    assert_eq "0" "$RC" "session-state files the protocol rewrites all session long do not make a run stale (output: $OUT)" || return 1
    assert_contains "$OUT" "tree: unchanged since launch" "reported unchanged"
}
run_test "status: session-context, history, handover, backlog and session-log edits do not make it stale" t_status_session_state_not_stale

t_status_stale_untracked() {
    _fixture
    _vt2
    _finish suite 0 "Test Suites: 3 total"; _finish e2e 0 "E2E Summary: 1 passed, 0 failed (1 tests)"
    echo "new" > "$REPO/setup/scripts/new-thing.sh"
    _vt2 --status
    assert_eq "4" "$RC" "a new untracked file counts as a change (output: $OUT)"
}
run_test "status: a new untracked file after launch also makes the passes stale" t_status_stale_untracked

t_status_dirty_launch_unchanged() {
    _fixture
    echo "uncommitted" >> "$REPO/README.md"
    _vt2
    _finish suite 0 "Test Suites: 3 total"; _finish e2e 0 "E2E Summary: 1 passed, 0 failed (1 tests)"
    _vt2 --status
    assert_eq "0" "$RC" "uncommitted edits present at launch and unchanged since → 0 (output: $OUT)"
}
run_test "status: uncommitted edits made BEFORE launch and left alone are not stale" t_status_dirty_launch_unchanged

# Fable review 2026-11-28 S4: a commit of exactly the tested content is not a change.
t_status_commit_same_content_not_stale() {
    _fixture
    echo "uncommitted" >> "$REPO/README.md"
    _vt2
    _finish suite 0 "Test Suites: 3 total"; _finish e2e 0 "E2E Summary: 1 passed, 0 failed (1 tests)"
    git -C "$REPO" commit -qam "commit what was tested"
    _vt2 --status
    assert_eq "0" "$RC" "committing the tested tree unchanged keeps the run fresh (output: $OUT)"
}
run_test "status: committing the tested content (HEAD moves, tree identical) is not stale" t_status_commit_same_content_not_stale

# Fable review S3: an orphaned job of an earlier run finishing late must not answer for the new run.
t_orphan_exit_code_goes_to_its_own_log() {
    _fixture
    _vt2
    local old; old="$(_log e2e)"
    _vt2
    assert_eq "0" "$RC" "run A's jobs are gone without exit codes, so run B starts (output: $OUT)" || return 1
    assert_neq "$old" "$(_log e2e)" "each run writes its own log" || return 1
    echo "EXIT_CODE: 0" >> "$old"
    _finish suite 0 "Test Suites: 3 total"
    touch "$TEST_TMPDIR/alive-$(_session e2e)"
    _vt2 --status
    assert_eq "3" "$RC" "run B's E2E still runs, whatever run A's orphan wrote (output: $OUT)" || return 1
    assert_contains "$OUT" "e2e: running" "reported running"
}
run_test "status: an orphan of an earlier run finishing late does not mark the new run passed" t_orphan_exit_code_goes_to_its_own_log

# Fable review N4: only tmux-launch's own final line is the exit code.
t_exit_code_only_as_last_line() {
    _fixture
    _vt2
    _finish suite 0 "Test Suites: 3 total"
    printf 'EXIT_CODE: 0\nthe job printed that itself and goes on\n' >> "$(_log e2e)"
    touch "$TEST_TMPDIR/alive-$(_session e2e)"
    _vt2 --status
    assert_eq "3" "$RC" "an EXIT_CODE line in the middle of a log is the job's own output (output: $OUT)" || return 1
    _vt2
    assert_eq "3" "$RC" "and a relaunch is still refused while that job runs"
}
run_test "status: an EXIT_CODE line that is not the log's last line is not the job's exit code" t_exit_code_only_as_last_line

t_fingerprint_leaves_index_alone() {
    _fixture
    echo "uncommitted" >> "$REPO/README.md"; echo "new" > "$REPO/untracked.txt"
    local before after
    before="$(git -C "$REPO" status --porcelain; git -C "$REPO" ls-files --stage)"
    _vt2; _vt2 --status
    after="$(git -C "$REPO" status --porcelain; git -C "$REPO" ls-files --stage)"
    assert_eq "$before" "$after" "nothing was staged in the repo's own index"
}
run_test "fingerprint: launch and status never touch the repo's own index" t_fingerprint_leaves_index_alone

t_status_upgrade_path_without_upgrade() {
    _fixture
    _vt2 --upgrade-path
    _finish suite 0 "Test Suites: 3 total"; _finish e2e 0 "E2E Summary: 1 passed, 0 failed (1 tests)"
    _vt2 --status
    assert_eq "4" "$RC" "an upgrade-path pass with no 'Upgraded:' line is not a full pass (output: $OUT)" || return 1
    assert_contains "$OUT" "Upgraded:" "says which line is missing"
}
run_test "status: an upgrade-path E2E pass without an 'Upgraded:' line → exit 4" t_status_upgrade_path_without_upgrade

t_status_upgrade_path_with_upgrade() {
    _fixture
    _vt2 --upgrade-path
    _finish suite 0 "Test Suites: 3 total"; _finish e2e 0 "Upgraded: 1.1 -> 1.2" "E2E Summary: 1 passed, 0 failed (1 tests)"
    _vt2 --status
    assert_eq "0" "$RC" "upgrade-path pass with the upgrade line → 0 (output: $OUT)"
}
run_test "status: an upgrade-path E2E pass with its 'Upgraded:' line → exit 0" t_status_upgrade_path_with_upgrade

t_status_per_repo() {
    _fixture
    _vt2
    _finish suite 0 "Test Suites: 3 total"; _finish e2e 0 "E2E Summary: 1 passed, 0 failed (1 tests)"
    local other="$TEST_TMPDIR/other"; create_git_repo "$other"
    RC=0
    OUT=$(env CONFIG_REPO="$other" VT2_TEMPLATE="$TPL" VT2_STATE="$TEST_TMPDIR/state" \
        VT2_ALIVE="$TEST_TMPDIR/stubs/alive.sh" bash "$SCRIPT" --status 2>&1) || RC=$?
    assert_contains "$OUT" "not run" "another repo's run is not this repo's (output: $OUT)"
}
run_test "status: results belong to the repo they were launched for" t_status_per_repo

# ── Dispatch ─────────────────────────────────────────────────────────────────

t_afx_resolves() {
    local out
    out="$(env CONFIG_REPO="$REPO_ROOT" bash "$REPO_ROOT/setup/scripts/afx.sh" --which verify-tier2 2>&1)"
    assert_eq "$REPO_ROOT/setup/scripts/verify-tier2.sh" "$out" "afx verify-tier2 runs this script"
}
run_test "afx: 'verify-tier2' resolves to setup/scripts/verify-tier2.sh" t_afx_resolves

suite_summary
