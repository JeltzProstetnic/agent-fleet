#!/usr/bin/env bash
# test-testbox-start.sh — testbox.sh stop / start, and exec on a stopped box (CFG-1791), runnable INSIDE a box: a
# stand-in podman on PATH keeps one container state in a file, so no container is started.
#
# 2026-12-26 on the Z8: finished agents' boxes kept running (62 containers, their pasta helpers held most of the user's
# 128 inotify instances). SubagentStop now STOPS a finished agent's box; an agent resumed with SendMessage, or a new
# one naming the same BOX:, must find it working again — exec starts a stopped container first.
source "$(dirname "$0")/test-helpers.sh"

TB="$REPO_ROOT/setup/scripts/testbox.sh"

suite_header "testbox.sh stop / start / exec on a stopped box (CFG-1791)"

_env() {   # a stand-in podman: inspect prints $PODSTATE's content (no file = no container), start/stop change it
    local bin="$TEST_TMPDIR/bin"; mkdir -p "$bin"
    export PODLOG="$TEST_TMPDIR/podman.calls" PODSTATE="$TEST_TMPDIR/podman.state" TESTBOX_STATE_DIR="$TEST_TMPDIR/state" \
        PODEXECS="$TEST_TMPDIR/podman.execs"
    cat > "$bin/podman" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$PODLOG"
case "$1" in
    inspect) [[ -f "$PODSTATE" ]] || exit 125
        if [[ "$*" == *ExecIDs* ]]; then cat "$PODEXECS" 2>/dev/null || echo 0; else cat "$PODSTATE"; fi ;;
    start) [[ -f "$PODSTATE" ]] || exit 125; echo running > "$PODSTATE" ;;
    stop) [[ -f "$PODSTATE" ]] || exit 125; echo exited > "$PODSTATE" ;;
    exec) [[ "$(cat "$PODSTATE" 2>/dev/null)" == running ]] || { echo "container state improper" >&2; exit 125; }; echo ran ;;
esac
exit 0
EOF
    chmod +x "$bin/podman"; : > "$PODLOG"
    mkdir -p "$TESTBOX_STATE_DIR" "$TEST_TMPDIR/wt"
    printf '{"name":"b1","container":"fleet-box-b1","worktree":"%s","write":[],"ro":[],"stages":[]}\n' "$TEST_TMPDIR/wt" \
        > "$TESTBOX_STATE_DIR/b1.json"
}
_tb() { TB_RC=0; TB_OUT=$(PATH="$TEST_TMPDIR/bin:$PATH" bash "$TB" "$@" 2>&1) || TB_RC=$?; }
_verbs() { awk '{print $1}' "$PODLOG" | tr '\n' ' '; }

t_exec_starts_stopped_box() {
    _env; echo exited > "$PODSTATE"
    _tb exec b1 -- true
    assert_eq 0 "$TB_RC" "exec on a stopped box succeeds (rc $TB_RC: $TB_OUT)"
    assert_contains "$TB_OUT" "ran" "the command ran"
    assert_eq "inspect start exec " "$(_verbs)" "the container is started before the exec ($(_verbs))"
}
run_test "exec starts a stopped box first" t_exec_starts_stopped_box

t_exec_running_box_untouched() {
    _env; echo running > "$PODSTATE"
    _tb exec b1 -- true
    assert_eq 0 "$TB_RC" "exec on a running box succeeds (rc $TB_RC)"
    assert_eq "inspect exec " "$(_verbs)" "a running box is not started again ($(_verbs))"
}
run_test "exec on a running box starts nothing" t_exec_running_box_untouched

t_stop_keeps_everything() {
    _env; echo running > "$PODSTATE"; touch "$TESTBOX_STATE_DIR/b1.used"
    _tb stop b1
    assert_eq 0 "$TB_RC" "stop succeeds (rc $TB_RC: $TB_OUT)"
    assert_contains "$(cat "$PODLOG")" "stop" "podman stop is called"
    assert_not_contains "$(cat "$PODLOG")" "rm" "never podman rm"
    assert_file_exists "$TESTBOX_STATE_DIR/b1.json" "the registry entry stays"
    assert_dir_exists "$TEST_TMPDIR/wt" "the worktree stays"
    assert_eq exited "$(cat "$PODSTATE")" "the container is stopped"
}
run_test "stop stops the container and keeps the registry, worktree and stages" t_stop_keeps_everything

# CFG-1791 risk review F1: a box with a command still running in it (the session's own `afx testbox exec` suite, or
# another agent's) is never stopped — podman stop would kill PID 1 and that run with it. Measured on the Z8 host
# 2026-12-27: `podman inspect -f '{{len .ExecIDs}}'` reads 0 idle, 1 while an exec runs, 0 after it.
t_stop_refuses_busy_box() {
    _env; echo running > "$PODSTATE"; echo 1 > "$PODEXECS"
    _tb stop b1
    assert_eq 3 "$TB_RC" "stop of a box with a live exec is refused with exit 3 (rc $TB_RC: $TB_OUT)"
    assert_contains "$TB_OUT" "busy" "the refusal says the box is busy"
    assert_eq running "$(cat "$PODSTATE")" "the container keeps running"
    assert_not_contains "$(_verbs)" "stop" "podman stop is never called ($(_verbs))"
}
run_test "stop leaves a box alone while a command runs in it" t_stop_refuses_busy_box

t_start_and_ls() {
    _env; echo exited > "$PODSTATE"
    _tb ls
    assert_contains "$TB_OUT" "b1	exited" "ls shows the stopped state ($TB_OUT)"
    _tb start b1
    assert_eq 0 "$TB_RC" "start succeeds (rc $TB_RC: $TB_OUT)"
    assert_eq running "$(cat "$PODSTATE")" "the container runs again"
    _tb start nosuch
    assert_eq 2 "$TB_RC" "start of an unknown box is exit 2"
    rm -f "$PODSTATE"; _tb exec b1 -- true
    assert_neq 0 "$TB_RC" "exec on a box whose container is gone still fails (rc $TB_RC)"
}
run_test "start brings a stopped box back; ls shows the state" t_start_and_ls

t_rm_drops_use_marks() {
    _env; echo running > "$PODSTATE"; mkdir -p "$TESTBOX_STATE_DIR/agents/b1"; : > "$TESTBOX_STATE_DIR/agents/b1/a1"
    _tb rm b1
    assert_eq 0 "$TB_RC" "rm succeeds (rc $TB_RC: $TB_OUT)"
    assert_eq 0 "$(find "$TESTBOX_STATE_DIR/agents" -name b1 2>/dev/null | wc -l)" "the box's agent use marks go with it"
}
run_test "rm also drops the box's agent use marks" t_rm_drops_use_marks

suite_summary
