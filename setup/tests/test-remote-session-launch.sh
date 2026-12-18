#!/usr/bin/env bash
# Tests for setup/scripts/remote-session-launch.sh — how remote-session.sh opens a new session (CFG-1151).
#
# A Windows Terminal tab always takes the foreground (a game dropped out of exclusive fullscreen when a voice assistant started
# a session in game). --headless (HEADLESS=1) starts `af` in a detached tmux session fleet-<project> instead: no
# window, attachable with `tmux attach -t=fleet-<project>`. Real tmux on a PRIVATE server (TMUX_TMPDIR in the test
# dir) — the user's own tmux server and its sessions are never touched.
source "$(dirname "$0")/test-helpers.sh"

LIB="$REPO_ROOT/setup/scripts/remote-session-launch.sh"

suite_header "remote-session-launch.sh (window or headless tmux start, CFG-1151)"

# in_lib <wsl 0|1> <code> — run <code> with the library loaded, rs_is_wsl answering <wsl>, a private tmux server
in_lib() {
    mkdir -p "$TEST_TMPDIR/tmux"
    env -u TMUX TMUX_TMPDIR="$TEST_TMPDIR/tmux" RS_TMUX=tmux bash -c '
        rs_is_wsl() { [[ "$1" == 1 ]]; }; W="$1"; rs_is_wsl() { [[ "$W" == 1 ]]; }
        source "$2"; eval "$3"' _ "$1" "$LIB" "$2"
}
# tmux_priv — tmux on the private server. The dir must exist first: with a missing TMUX_TMPDIR tmux falls back to
# the DEFAULT server (measured 2026-11-29: a test session landed beside the user's keepalive sessions)
tmux_priv() { mkdir -p "$TEST_TMPDIR/tmux"; env -u TMUX TMUX_TMPDIR="$TEST_TMPDIR/tmux" tmux "$@"; }
stop_priv() { tmux_priv kill-server 2>/dev/null; return 0; }

t_window_default_on_wsl() {
    local out; out=$(in_lib 1 'launch_cmd /home/u/demo demo; printf "%s|" "${LAUNCH[@]}"')
    assert_contains "$out" "wt.exe|-w|0|nt|--title|demo|" "without --headless: a Windows Terminal tab, as before" || return 1
    assert_not_contains "$out" "new-session" "no tmux"
}
run_test "default on WSL: a Windows Terminal tab (unchanged)" t_window_default_on_wsl

t_headless_is_tmux() {
    local out; out=$(in_lib 1 'HEADLESS=1; launch_cmd /home/u/demo demo; printf "%s|" "${LAUNCH[@]}"; echo; echo "AF=$AFCMD"')
    assert_contains "$out" "setsid|tmux|new-session|-d|-s|fleet-demo|-c|/home/u/demo|" "headless: a detached tmux session fleet-demo in the project dir" || return 1
    assert_contains "$out" "bash -l -c af\\ --hotswap\\ demo" "running the same af line in a login shell" || return 1
    assert_not_contains "$out" "wt.exe" "no window"
}
run_test "--headless on WSL: a detached tmux session fleet-<project>, no Windows Terminal" t_headless_is_tmux

t_headless_off_wsl() {
    local out rc; out=$(in_lib 0 'HEADLESS=1; launch_cmd /home/u/demo demo; echo "rc=$?"; printf "%s|" "${LAUNCH[@]}"')
    assert_contains "$out" "rc=0" "headless works on any Linux with tmux" || return 1
    out=$(in_lib 0 'launch_cmd /home/u/demo demo; echo "rc=$?"')
    assert_contains "$out" "rc=1" "without --headless off WSL: still no terminal guessed (rc 1)"
}
run_test "--headless off WSL works too; a window off WSL is still refused" t_headless_off_wsl

t_name_is_tmux_safe() {
    local out; out=$(in_lib 1 'headless_name proj.sub; headless_name "a:b c"')
    assert_eq $'fleet-proj-sub\nfleet-a-b-c' "$out" "'.' ':' and spaces become '-' (tmux refuses them in names)"
}
run_test "the session name is tmux-safe (fleet-proj-sub)" t_name_is_tmux_safe

t_opener_and_reach() {
    local out; out=$(in_lib 1 'HEADLESS=1; launch_cmd /tmp demo; launch_opener; launch_reachable && echo reach')
    assert_eq $'tmux\nreach' "$out" "the opener past setsid is tmux, and it is reachable" || return 1
    out=$(in_lib 1 'HEADLESS=1; RS_TMUX=no-such-tmux; launch_cmd /tmp demo; launch_reachable; echo "rc=$? $RS_REASON"')
    assert_contains "$out" "rc=1" "a missing tmux is refused before anything starts" || return 1
    assert_contains "$out" "install tmux" "and the reason says what to do"
}
run_test "launch_opener sees tmux past setsid; launch_reachable names a missing tmux" t_opener_and_reach

t_headless_session_really_starts() {
    mkdir -p "$TEST_TMPDIR/bin" "$TEST_TMPDIR/proj"
    printf '#!/usr/bin/env bash\necho "AF_RAN $* in $PWD" > %q; exec sleep 30\n' "$TEST_TMPDIR/af.ran" > "$TEST_TMPDIR/bin/af"
    chmod +x "$TEST_TMPDIR/bin/af"
    PATH="$TEST_TMPDIR/bin:$PATH" in_lib 1 'HEADLESS=1; launch_cmd "'"$TEST_TMPDIR/proj"'" demo && "${LAUNCH[@]}"' >/dev/null 2>&1
    local i; for i in $(seq 1 50); do [[ -s "$TEST_TMPDIR/af.ran" ]] && break; sleep 0.1; done
    local has; tmux_priv has-session -t=fleet-demo 2>/dev/null && has=yes || has=no
    local ran; ran=$(cat "$TEST_TMPDIR/af.ran" 2>/dev/null)
    local taken; taken=$(in_lib 1 'headless_taken demo && echo taken || echo free')
    stop_priv
    assert_eq "yes" "$has" "the session fleet-demo exists after the starting call returned" || return 1
    assert_eq "AF_RAN --hotswap demo in $TEST_TMPDIR/proj" "$ran" "af ran in the project dir with the start's arguments" || return 1
    assert_eq "taken" "$taken" "headless_taken sees it (a second start is refused)"
}
run_test "a real headless start: the tmux session outlives the call, af runs in the project dir" t_headless_session_really_starts

t_headless_pane_env_clean() {
    # Fable pass 3, B1: a new tmux session inherits the SERVER's environment, and the user's default server was started
    # from a Claude Code Bash call (CLAUDECODE, CLAUDE_CODE_CHILD_SESSION, a dead session's id, AFLEET_*, a dead
    # WSL_INTEROP). Claude Code started under that runs as a "child session". Here the private server is started by a
    # caller carrying exactly that environment; the pane must get none of it.
    mkdir -p "$TEST_TMPDIR/bin" "$TEST_TMPDIR/proj"
    printf '#!/usr/bin/env bash\nenv > %q; exec sleep 30\n' "$TEST_TMPDIR/pane.env" > "$TEST_TMPDIR/bin/af"; chmod +x "$TEST_TMPDIR/bin/af"
    CLAUDECODE=1 CLAUDE_CODE_CHILD_SESSION=1 CLAUDE_CODE_SESSION_ID=dead CLAUDE_PID=1 AFLEET_LAUNCHED=1 AFLEET_PROJECT=x \
    MCLAUDE_SESSION_LOG=/x WSL_INTEROP=/run/WSL/0_interop PATH="$TEST_TMPDIR/bin:$PATH" \
        in_lib 1 'HEADLESS=1; launch_cmd "'"$TEST_TMPDIR/proj"'" demo && "${LAUNCH[@]}"' >/dev/null 2>&1
    local i; for i in $(seq 1 50); do [[ -s "$TEST_TMPDIR/pane.env" ]] && break; sleep 0.1; done
    stop_priv
    [[ -s "$TEST_TMPDIR/pane.env" ]] || { echo "    the pane never ran af"; return 1; }
    local leaked; leaked=$(grep -E '^(CLAUDE|AFLEET|MCLAUDE|WSL_INTEROP)' "$TEST_TMPDIR/pane.env" | cut -d= -f1 | tr '\n' ' ')
    assert_eq "" "$leaked" "no Claude Code / af / interop variable of the caller or the server reaches the pane" || return 1
    assert_eq "HOME=$HOME" "$(grep '^HOME=' "$TEST_TMPDIR/pane.env")" "HOME is the caller's" || return 1
    assert_contains "$(grep '^PATH=' "$TEST_TMPDIR/pane.env")" "$TEST_TMPDIR/bin" "PATH is the caller's (af was found by it)"
}
run_test "the headless pane gets a clean login environment: no CLAUDE*/AFLEET*/MCLAUDE*/WSL_INTEROP (B1)" t_headless_pane_env_clean

t_headless_pane_keeps_own_tmux() {
    # CFG-1152 live proof 2026-11-30: the B1 env -i ran INSIDE the pane and also erased TMUX / TMUX_PANE, which tmux sets
    # for the pane itself. Without them session_tmux_holder cannot find the pane, so `af <project>` never offered [a]
    # attach, and remote-session-lib's pane path (TMUX_PANE) cannot type into the session. The pane must keep the values
    # tmux gave IT — never the caller's (a caller inside another tmux pane carries its own TMUX_PANE).
    mkdir -p "$TEST_TMPDIR/bin" "$TEST_TMPDIR/proj"
    printf '#!/usr/bin/env bash\nenv > %q; exec sleep 30\n' "$TEST_TMPDIR/pane.env" > "$TEST_TMPDIR/bin/af"; chmod +x "$TEST_TMPDIR/bin/af"
    TMUX_PANE=%99 PATH="$TEST_TMPDIR/bin:$PATH" \
        in_lib 1 'HEADLESS=1; launch_cmd "'"$TEST_TMPDIR/proj"'" demo && "${LAUNCH[@]}"' >/dev/null 2>&1
    local i; for i in $(seq 1 50); do [[ -s "$TEST_TMPDIR/pane.env" ]] && break; sleep 0.1; done
    local pane_id sock term; pane_id=$(tmux_priv display -p -t=fleet-demo: '#{pane_id}' 2>/dev/null)
    sock=$(tmux_priv display -p -t=fleet-demo: '#{socket_path}' 2>/dev/null)
    term=$(tmux_priv show -gv default-terminal 2>/dev/null)
    stop_priv
    [[ -s "$TEST_TMPDIR/pane.env" ]] || { echo "    the pane never ran af"; return 1; }
    assert_eq "TMUX_PANE=$pane_id" "$(grep '^TMUX_PANE=' "$TEST_TMPDIR/pane.env")" "TMUX_PANE is the pane's own id, not the caller's %99" || return 1
    assert_contains "$(grep '^TMUX=' "$TEST_TMPDIR/pane.env")" "TMUX=$sock," "TMUX names the server socket the pane runs on" || return 1
    # Fable review 2026-11-30: the same env -i erased the TERM tmux sets for the pane (af's tput, Claude Code's terminal guess)
    assert_eq "TERM=$term" "$(grep '^TERM=' "$TEST_TMPDIR/pane.env")" "TERM is the pane's own terminal type"
}
run_test "the headless pane keeps the TMUX / TMUX_PANE tmux set for it, so af and typing find it (CFG-1152)" t_headless_pane_keeps_own_tmux

t_headless_start_found_by_holder_and_typing() {
    # End to end, as the live start runs (Fable review 2026-11-30): headless_pane_cmd → bash -l → af → script(1) → the CC.
    # The [a]-attach tests in test-afleet-lock-prompt.sh build their tmux session by hand, so they passed while the real
    # headless start was invisible to session_tmux_holder (af's [a]) and to rs_tmux_pane (remote-session typing).
    local name="fakecc-1152-$$" cc="" i d
    mkdir -p "$TEST_TMPDIR/bin" "$TEST_TMPDIR/proj"
    printf '#!/usr/bin/env bash\nexec script -q -f -e -c "exec -a %s sleep 60" /dev/null\n' "$name" > "$TEST_TMPDIR/bin/af"
    chmod +x "$TEST_TMPDIR/bin/af"
    PATH="$TEST_TMPDIR/bin:$PATH" in_lib 0 'HEADLESS=1; launch_cmd "'"$TEST_TMPDIR/proj"'" demo && "${LAUNCH[@]}"' >/dev/null 2>&1
    for i in $(seq 1 60); do
        for d in /proc/[0-9]*; do
            { tr '\0' ' ' < "$d/cmdline"; } 2>/dev/null | grep -q "^$name 60" || continue
            [[ "$(readlink "$d/cwd" 2>/dev/null)" == "$TEST_TMPDIR/proj" ]] && { cc="${d#/proc/}"; break 2; }
        done; sleep 0.1
    done
    [[ -n "$cc" ]] || { stop_priv; echo "    the fake Claude Code never started in the pane"; return 1; }
    local holder target
    holder=$(_CC_PROC_RE="^$name" bash -c 'source "$1"; source "$2"; session_tmux_holder "$3" 999999999' _ \
        "$REPO_ROOT/setup/scripts/session-lock.sh" "$REPO_ROOT/setup/scripts/session-orphan.sh" "$TEST_TMPDIR/proj")
    target=$(env -u TMUX TMUX_TMPDIR="$TEST_TMPDIR/tmux" RS_WSL=0 bash -c 'source "$1"; rs_input_target "$2"' _ \
        "$REPO_ROOT/setup/scripts/remote-session-lib.sh" "$cc")
    kill "$cc" 2>/dev/null; stop_priv
    assert_contains "$holder" "fleet-demo|" "session_tmux_holder finds the headless session, so af offers [a] attach" || return 1
    assert_contains "$target" "tmux %" "remote-session types into it through its tmux pane"
}
run_test "a real headless start is found by af's holder check and by remote-session's pane path (CFG-1152)" t_headless_start_found_by_holder_and_typing

t_taken_is_exact() {
    tmux_priv new-session -d -s fleet-demo2 sleep 30 2>/dev/null
    local out; out=$(in_lib 1 'headless_taken demo && echo taken || echo free')
    stop_priv
    assert_eq "free" "$out" "fleet-demo2 does not make fleet-demo taken (no tmux prefix match)"
}
run_test "headless_taken matches the exact name, never a prefix (fleet-demo vs fleet-demo2)" t_taken_is_exact

# ── A caller on the Z8 model starts its children there too (CFG-1530 follow-up 3) ──
# The owner: "sessions on the Z8 model must start their children on the Z8 model too". z8-session.sh exports
# AFLEET_Z8_SESSION=1; launch_cmd then opens the child through that launcher (always its own tmux session <project>-z8),
# never `af` on a Claude account. A normal caller is unchanged.
z8_lib() { AFLEET_Z8_SESSION=1 in_lib "$@"; }

t_z8_caller_child_through_z8_session() {
    local out; out=$(z8_lib 1 'launch_cmd /home/u/demo demo; echo "rc=$?"; printf "%s|" "${LAUNCH[@]}"; echo; echo "AF=$AFCMD"')
    assert_contains "$out" "rc=0" "a Z8 caller's start is possible" || return 1
    assert_contains "$out" "bash|$REPO_ROOT/setup/scripts/z8-session.sh|demo|--dir|/home/u/demo|" "the child goes through z8-session.sh, project name + the registry dir" || return 1
    assert_contains "$out" "AF=afx z8-session demo --dir /home/u/demo" "the 'by hand' line names the Z8 launcher" || return 1
    assert_not_contains "$out" "wt.exe" "no window" || return 1
    assert_not_contains "$out" "af --hotswap" "never af on a Claude account" || return 1
    out=$(z8_lib 1 'HEADLESS=1; launch_cmd /home/u/demo demo; printf "%s|" "${LAUNCH[@]}"')
    assert_contains "$out" "z8-session.sh|demo|" "--headless changes nothing: a Z8 child is always its own tmux session" || return 1
    assert_not_contains "$out" "fleet-demo" "not the af headless session"
}
run_test "Z8 caller: launch_cmd starts the child through z8-session.sh, whatever --headless says" t_z8_caller_child_through_z8_session

t_z8_caller_mode_name_note_opener() {
    local out; out=$(z8_lib 1 'WINDOW=1; launch_mode demo 2>/dev/null; echo "H=$HEADLESS W=$WINDOW"; headless_name demo; PROJ_NAME=demo; launch_cmd /home/u/demo demo; headless_note; echo; launch_opener; launch_reachable && echo reach')
    assert_contains "$out" "H=1 W=0" "launch_mode: a Z8 child runs headless in tmux, a --window is set aside" || return 1
    assert_contains "$out" $'\ndemo-z8\n' "headless_name is the Z8 launcher's session name <project>-z8 (taken check, look, note)" || return 1
    assert_contains "$out" "on the Z8 model (z8-session): tmux attach -t=demo-z8" "the start line says where the Z8 child runs" || return 1
    assert_contains "$out" $'\nbash\nreach' "the opener is bash (the launcher is not executable), reachable"
}
run_test "Z8 caller: headless mode, session name <project>-z8, the note and a reachable opener" t_z8_caller_mode_name_note_opener

t_z8_caller_refusals_and_normal_caller_unchanged() {
    local out; out=$(z8_lib 1 'RS_Z8_LAUNCHER=/no/such/z8-session.sh; launch_cmd /home/u/demo demo; echo "rc=$? ${#LAUNCH[@]} $RS_REASON"')
    assert_contains "$out" "rc=1 0 " "a missing launcher is refused, nothing to run" || return 1
    assert_contains "$out" "z8-session.sh" "the reason names it" || return 1
    assert_not_contains "$out" "af --hotswap" "and no fallback to a Claude-account child" || return 1
    out=$(z8_lib 1 'ACCOUNT=ultra; launch_cmd /home/u/demo demo; echo "rc=$? $RS_REASON"')
    assert_contains "$out" "rc=1" "--account has no meaning for a Z8 child: refused" || return 1
    assert_contains "$out" "account" "the reason says so" || return 1
    out=$(env -u AFLEET_Z8_SESSION bash -c 'true' && in_lib 1 'unset AFLEET_Z8_SESSION; launch_cmd /home/u/demo demo; printf "%s|" "${LAUNCH[@]}"; echo; headless_name demo; HEADLESS=1; launch_cmd /home/u/demo demo; printf "%s|" "${LAUNCH[@]}"')
    assert_contains "$out" "wt.exe|-w|0|nt|--title|demo|" "a normal caller: the Windows Terminal tab as before" || return 1
    assert_contains "$out" $'\nfleet-demo\n' "its headless name is still fleet-<project>" || return 1
    assert_contains "$out" "fleet-demo|-c|/home/u/demo|" "and its headless start is still af in fleet-<project>" || return 1
    assert_not_contains "$out" "z8-session" "no Z8 launcher anywhere in a normal caller's start"
}
run_test "Z8 caller: missing launcher and --account refused with a reason; a normal caller is unchanged" t_z8_caller_refusals_and_normal_caller_unchanged

suite_summary
