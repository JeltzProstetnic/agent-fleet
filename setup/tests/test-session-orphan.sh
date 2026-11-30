#!/usr/bin/env bash
# Tests for setup/scripts/session-orphan.sh — a fleet session its terminal left behind (CFG-1150).
#
# af runs Claude Code under script(1); closing the terminal (VS Code's trash icon, 2026-11-29) hangs script up but
# util-linux script survives with no terminal and its Claude lives on, invisible, holding the project. The library
# tells such an ORPHAN from a session that still has a terminal, lists the project's sessions when every one of
# them is an orphan, and ends them: a clean /exit through remote-session.sh when that works, else the hangup the
# closed terminal never delivered. A session that still has a terminal is never touched.
# Real processes (lib-orphan-fixture.sh: script + a fake CC in a real pty), killed by pid at the end of each test.
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/lib-orphan-fixture.sh"

LOCK="$REPO_ROOT/setup/scripts/session-lock.sh"
LIB="$REPO_ROOT/setup/scripts/session-orphan.sh"

suite_header "session-orphan.sh (a session left without its terminal, CFG-1150)"

# lib <code> — run <code> with both libraries loaded and the fake CC as the only CC process
lib() { _CC_PROC_RE="^$ORPHAN_CC_NAME" SO_REMOTE_SESSION="${SO_REMOTE_SESSION:-/nonexistent}" \
    bash -c 'source "$1"; source "$2"; eval "$3"' _ "$LOCK" "$LIB" "$1"; }
alive() { kill -0 "$1" 2>/dev/null && echo alive || echo gone; }
wait_gone() { local i; for i in $(seq 1 40); do kill -0 "$1" 2>/dev/null || return 0; sleep 0.25; done; return 1; }
# got <pid> — the fixture really started a fake CC; an empty pid must FAIL the test, never pass it vacuously
got() { [[ "${1:-}" =~ ^[0-9]+$ ]] && return 0; echo "    fixture started no fake CC (pid '${1:-}')"; orphan_cleanup; return 1; }
NOEX=999999999   # exclude pid for session_orphans: no ancestor of anything (the fixture's holder is briefly a child of $$)

t_orphan_detected() {
    local p="$TEST_TMPDIR/proj"; mkdir -p "$p"
    local s c h; read -r s c h < <(orphan_spawn orphan "$p")
    got "$c" || return 1
    lib "session_is_orphan $c"; local rc=$?
    orphan_cleanup
    assert_eq 0 "$rc" "a CC whose script lost its terminal is an orphan"
}
run_test "a session whose terminal was closed (script without a terminal) is an orphan" t_orphan_detected

t_attached_not_orphan() {
    local p="$TEST_TMPDIR/proj"; mkdir -p "$p"
    local s c h; read -r s c h < <(orphan_spawn attached "$p")
    got "$c" || return 1
    lib "session_is_orphan $c"; local rc=$?
    orphan_cleanup
    assert_eq 1 "$rc" "a CC whose script still has its terminal is not an orphan"
}
run_test "a session that still has its terminal is not an orphan" t_attached_not_orphan

t_no_script_not_orphan() {
    local p="$TEST_TMPDIR/proj"; mkdir -p "$p"
    ( cd "$p" && exec -a "$ORPHAN_CC_NAME" sleep 300 ) </dev/null >/dev/null 2>&1 &
    local c=$!; echo "$c" >> "$TEST_TMPDIR/orphan-pids"
    sleep 0.3
    lib "session_is_orphan $c"; local rc=$?
    orphan_cleanup
    assert_eq 1 "$rc" "a CC not started under script(1) is never called an orphan (no terminal ≠ left behind)"
}
run_test "a CC with no script(1) above it (headless, tests) is never an orphan" t_no_script_not_orphan

t_project_orphans_listed() {
    local p="$TEST_TMPDIR/proj"; mkdir -p "$p"
    local s c h; read -r s c h < <(orphan_spawn orphan "$p")
    got "$c" || return 1
    local out rc; out="$(lib "session_orphans '$p' $NOEX")"; rc=$?
    orphan_cleanup
    assert_eq 0 "$rc" "rc 0: the project's only session is an orphan" || return 1
    assert_eq "$c" "$out" "its pid is printed"
}
run_test "session_orphans: the project's only session is an orphan → its pid" t_project_orphans_listed

t_project_with_attached_session() {
    local p="$TEST_TMPDIR/proj"; mkdir -p "$p"
    local s1 c1 h1 s2 c2 h2
    read -r s1 c1 h1 < <(orphan_spawn orphan "$p"); got "$c1" || return 1
    read -r s2 c2 h2 < <(orphan_spawn attached "$p"); got "$c2" || return 1
    local out rc; out="$(lib "session_orphans '$p' $NOEX")"; rc=$?
    orphan_cleanup
    assert_eq 1 "$rc" "rc 1 while another session in the project still has a terminal" || return 1
    assert_eq "" "$out" "nothing printed — ending the orphan would not free the project"
}
run_test "session_orphans: an attached session in the project too → nothing (the project is really held)" t_project_with_attached_session

t_other_project_ignored() {
    local p="$TEST_TMPDIR/proj" q="$TEST_TMPDIR/other"; mkdir -p "$p" "$q"
    local s c h; read -r s c h < <(orphan_spawn orphan "$q"); got "$c" || return 1
    local rc; lib "session_orphans '$p' $NOEX" >/dev/null; rc=$?
    orphan_cleanup
    assert_eq 1 "$rc" "an orphan in another project is not this project's"
}
run_test "session_orphans: an orphan in another project does not count" t_other_project_ignored

t_end_by_hangup_fallback() {
    local p="$TEST_TMPDIR/proj"; mkdir -p "$p"
    local s c h; read -r s c h < <(orphan_spawn orphan "$p")
    got "$c" || return 1
    local out rc; out="$(lib "session_end_orphans demo 'e at the lock prompt' $c" 2>&1)"; rc=$?
    wait_gone "$c"; local st_c st_s; st_c=$(alive "$c"); wait_gone "$s"; st_s=$(alive "$s")
    orphan_cleanup
    assert_eq 0 "$rc" "ended: $out" || return 1
    assert_eq "gone|gone" "$st_c|$st_s" "the orphaned CC and its script are gone" || return 1
    assert_contains "$out" "ended (hangup)" "it was the hangup its terminal never delivered that ended it"
}
run_test "session_end_orphans without remote-session: the hangup ends the orphan and its script" t_end_by_hangup_fallback

t_end_via_remote_session_first() {
    local p="$TEST_TMPDIR/proj"; mkdir -p "$p"
    local s c h; read -r s c h < <(orphan_spawn orphan "$p")
    got "$c" || return 1
    local rs="$TEST_TMPDIR/rs.sh" rec="$TEST_TMPDIR/rs.args"
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" > %q\nkill -TERM "$1"; exit 0\n' "$rec" > "$rs"; chmod +x "$rs"
    local out rc; out="$(SO_REMOTE_SESSION="$rs" lib "session_end_orphans demo 'e at the lock prompt' $c" 2>&1)"; rc=$?
    wait_gone "$c"; local st; st=$(alive "$c")
    orphan_cleanup
    assert_eq 0 "$rc" "ended: $out" || return 1
    assert_contains "$(cat "$rec" 2>/dev/null)" "$c exit" "remote-session.sh <pid> exit is tried first (a clean /exit)" || return 1
    assert_contains "$(cat "$rec" 2>/dev/null)" "--ordered" "with the user's order passed to its typing gate" || return 1
    assert_eq "gone" "$st" "the session is gone"
}
run_test "session_end_orphans: remote-session.sh <pid> exit --ordered … first" t_end_via_remote_session_first

t_end_waits_for_running_exit() {
    local p="$TEST_TMPDIR/proj"; mkdir -p "$p"
    local s c h; read -r s c h < <(orphan_spawn orphan "$p"); got "$c" || return 1
    local rs="$TEST_TMPDIR/rs4.sh"   # /exit typed and entered, SessionEnd still running: the session ends 4 s later
    printf '#!/usr/bin/env bash\n( sleep 4; kill -TERM "$1" ) </dev/null >/dev/null 2>&1 &\nexit 4\n' > "$rs"; chmod +x "$rs"
    local out rc; out="$(SO_REMOTE_SESSION="$rs" SO_END_WAIT=1 lib "session_end_orphans demo 'e' $c" 2>&1)"; rc=$?
    orphan_cleanup
    assert_eq 0 "$rc" "ended: $out" || return 1
    assert_contains "$out" "ended with /exit" "a session already shutting down is waited for" || return 1
    assert_not_contains "$out" "SIGHUP" "and never hung up mid-shutdown"
}
run_test "session_end_orphans: /exit entered but the shutdown still runs (rc 4) → waited for, no signal" t_end_waits_for_running_exit

t_end_nothing_typed_signals() {
    local p="$TEST_TMPDIR/proj"; mkdir -p "$p"
    local s c h; read -r s c h < <(orphan_spawn orphan "$p"); got "$c" || return 1
    local rs="$TEST_TMPDIR/rs3.sh"; printf '#!/usr/bin/env bash\nexit 3\n' > "$rs"; chmod +x "$rs"
    local out rc; out="$(SO_REMOTE_SESSION="$rs" lib "session_end_orphans demo 'e' $c" 2>&1)"; rc=$?
    wait_gone "$c"; local st; st=$(alive "$c")
    orphan_cleanup
    assert_eq 0 "$rc" "ended: $out" || return 1
    assert_contains "$out" "ended (hangup)" "nothing typed (rc 3) → the hangup at once" || return 1
    assert_eq "gone" "$st" "the session is gone"
}
run_test "session_end_orphans: remote-session typed nothing (rc 3) → the hangup at once" t_end_nothing_typed_signals

t_end_refuses_attached() {
    local p="$TEST_TMPDIR/proj"; mkdir -p "$p"
    local s c h; read -r s c h < <(orphan_spawn attached "$p")
    got "$c" || return 1
    local out rc; out="$(lib "session_end_orphans demo 'e' $c" 2>&1)"; rc=$?
    local st; st=$(alive "$c")
    orphan_cleanup
    assert_eq 1 "$rc" "refused: $out" || return 1
    assert_eq "alive" "$st" "a session with a terminal is never signalled" || return 1
    assert_contains "$out" "terminal" "and the refusal says why"
}
run_test "session_end_orphans refuses a session that has its terminal again (re-checked) and leaves it alone" t_end_refuses_attached

t_end_reports_survivor() {
    local p="$TEST_TMPDIR/proj"; mkdir -p "$p"
    local s c h; read -r s c h < <(orphan_spawn orphan "$p" 'trap "" HUP TERM;')
    got "$c" || return 1
    local out rc; out="$(SO_END_WAIT=1 lib "session_end_orphans demo 'e' $c" 2>&1)"; rc=$?
    local st; st=$(alive "$c")
    orphan_cleanup
    assert_eq 1 "$rc" "rc 1 when the orphan outlives hangup and TERM: $out" || return 1
    assert_eq "alive" "$st" "never SIGKILLed automatically" || return 1
    assert_contains "$out" "$c" "the survivor is named"
}
run_test "session_end_orphans: an orphan that ignores hangup and TERM is reported, never SIGKILLed" t_end_reports_survivor

# ── session_tmux_holder (CFG-1152): the project's session runs in a tmux pane → af offers to attach, not a copy ──
# A headless start (`start --headless`) leaves the session in tmux session fleet-<project>; `af <project>` then found
# the lock held and could only offer a private copy, i.e. a SECOND session. The holder is proven, not guessed: the
# CC's TMUX_PANE must drive it (pane_tty = the tty of its script ancestor), on the server named in its TMUX.
# tmux runs on a PRIVATE server (TMUX_TMPDIR) — the user's sessions are never touched.
so_tmux() { mkdir -p "$TEST_TMPDIR/tmux"; env -u TMUX TMUX_TMPDIR="$TEST_TMPDIR/tmux" tmux "$@"; }
so_tmux_cc() {   # <session> <dir> → the fake CC pid running under script(1) in that tmux session
    so_tmux new-session -d -s "$1" -c "$2" "script -q -f -e -c 'exec -a $ORPHAN_CC_NAME sleep 300' /dev/null"
    local i c; for i in $(seq 1 50); do
        for d in /proc/[0-9]*; do
            { tr '\0' ' ' < "$d/cmdline"; } 2>/dev/null | grep -q "^$ORPHAN_CC_NAME 300" || continue
            [[ "$(readlink "$d/cwd" 2>/dev/null)" == "$2" ]] && { c=${d#/proc/}; break 2; }
        done; sleep 0.1
    done
    [[ -n "${c:-}" ]] && echo "$c" >> "$TEST_TMPDIR/orphan-pids"   # reaped by orphan_cleanup: a killed tmux server
    echo "$c"                                                      # hangs script up and script survives (CFG-1150)
}

t_tmux_holder_found() {
    local p="$TEST_TMPDIR/proj"; mkdir -p "$p"
    local c; c=$(so_tmux_cc fleet-proj "$p"); got "$c" || { orphan_cleanup; so_tmux kill-server; return 1; }
    local out rc; out=$(lib "session_tmux_holder '$p' $NOEX"); rc=$?
    orphan_cleanup; so_tmux kill-server 2>/dev/null
    assert_eq 0 "$rc" "a project held by a session in a tmux pane is found" || return 1
    assert_eq "fleet-proj" "${out%%|*}" "the tmux session's name comes first" || return 1
    assert_contains "${out#*|}" "$TEST_TMPDIR/tmux" "then the server socket from the session's own TMUX"
}
run_test "session_tmux_holder: the project's session runs in tmux → '<session>|<socket>'" t_tmux_holder_found

t_tmux_holder_not_for_window() {
    local p="$TEST_TMPDIR/proj"; mkdir -p "$p"
    local s c h; read -r s c h < <(orphan_spawn attached "$p"); got "$c" || return 1
    local rc; lib "session_tmux_holder '$p' $NOEX" >/dev/null; rc=$?
    orphan_cleanup
    assert_eq 1 "$rc" "a session in a normal terminal window is no tmux holder"
}
run_test "session_tmux_holder: a session in a terminal window (no tmux) → nothing" t_tmux_holder_not_for_window

t_tmux_holder_not_inherited_pane() {
    # a CC that merely INHERITED TMUX_PANE (started by a job inside tmux, on its own terminal) is not driven by it
    local p="$TEST_TMPDIR/proj"; mkdir -p "$p"; so_tmux new-session -d -s other sleep 60
    local pane; pane=$(so_tmux display -p -t other '#{pane_id}'); local sock; sock=$(ls "$TEST_TMPDIR"/tmux/tmux-*/default)
    local s c h; read -r s c h < <(TMUX="$sock,1,0" TMUX_PANE="$pane" orphan_spawn attached "$p"); got "$c" || { so_tmux kill-server; return 1; }
    local rc; lib "session_tmux_holder '$p' $NOEX" >/dev/null; rc=$?
    orphan_cleanup; so_tmux kill-server 2>/dev/null
    assert_eq 1 "$rc" "a pane whose tty is not the session's is not its holder (the wrong-session hazard)"
}
run_test "session_tmux_holder: an inherited TMUX_PANE that does not drive the session → nothing" t_tmux_holder_not_inherited_pane

t_tmux_holder_not_batch_job() {
    # Fable pass 3, m7: a `claude -p` batch job (a tmux-launch job pane) is no session to attach a user to
    local p="$TEST_TMPDIR/proj"; mkdir -p "$p"
    so_tmux new-session -d -s job -c "$p" "script -q -f -e -c 'exec -a $ORPHAN_CC_NAME bash -c \"sleep 300; :\" -p' /dev/null"   # '; :' keeps bash (no exec into sleep)
    local i d c=""; for i in $(seq 1 50); do
        for d in /proc/[0-9]*; do
            { tr '\0' ' ' < "$d/cmdline"; } 2>/dev/null | grep -q "^$ORPHAN_CC_NAME -c" || continue
            [[ "$(readlink "$d/cwd" 2>/dev/null)" == "$p" ]] && { c=${d#/proc/}; break 2; }
        done; sleep 0.1
    done
    [[ -n "$c" ]] && echo "$c" >> "$TEST_TMPDIR/orphan-pids"
    got "$c" || { so_tmux kill-server; return 1; }
    local rc; lib "session_tmux_holder '$p' $NOEX" >/dev/null; rc=$?
    orphan_cleanup; so_tmux kill-server 2>/dev/null
    assert_eq 1 "$rc" "a print-mode (-p) Claude Code in a tmux pane is never offered for attaching"
}
run_test "session_tmux_holder: a 'claude -p' batch job in a tmux pane → nothing (m7)" t_tmux_holder_not_batch_job

suite_summary
