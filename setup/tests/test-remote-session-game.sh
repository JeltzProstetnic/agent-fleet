#!/usr/bin/env bash
# Tests for setup/scripts/remote-session-game-lib.sh and the start paths that use it (CFG-1398): a start or relaunch that
# would open a window goes headless BY ITSELF while a game or VR runs on the Windows host — a Windows Terminal tab takes
# the foreground, and a fullscreen game lost its mode and its focus to one. --window forces the tab, --headless stays.
# Every check here runs a FAKE: RS_GAME_PROBE, or a fake powershell.exe named by RS_GAME_PS. No real PowerShell, no
# tmux server of the user's (TMUX_TMPDIR in the test dir), no af and no real session is touched.
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/lib-remote-session-fixture.sh"

GLIB="$REPO_ROOT/setup/scripts/remote-session-game-lib.sh"
LLIB="$REPO_ROOT/setup/scripts/remote-session-launch.sh"

suite_header "remote-session-game-lib.sh — headless by itself while a game runs (CFG-1398)"

# g_probe <path> <stdout> [rc] [sleep s] — a fake probe: logs its argv to <path>.calls and its cwd to <path>.cwd, prints
# <stdout> (\n and \r escapes), exits <rc>
g_probe() {
    cat > "$1" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "\$0.calls"; pwd > "\$0.cwd"; printf '%s\n' "\$@" > "\$0.argv"
sleep ${4:-0}
printf '%b' $(printf %q "$2")
exit ${3:-0}
EOF
    chmod +x "$1"
}
# g_lib <wsl 0|1> <code> — <code> with the game lib loaded and rs_is_wsl answering <wsl>
g_lib() { bash -c 'W="$1"; rs_is_wsl() { [[ "$W" == 1 ]]; }; source "$2" || exit 9; eval "$3"' _ "$1" "$GLIB" "$2"; }
G_SAY='game_check; echo "H=${HEADLESS:-0}|R=$GAME_REASON|F=$GAME_FAILED"'

# ── the check (lib) ──────────────────────────────────────────────────────────
t_game_running() {
    local p="$TEST_TMPDIR/probe" out; g_probe "$p" 'X4\n'
    out=$(RS_GAME_PROBE="$p" g_lib 1 "$G_SAY")
    assert_eq "H=1|R=X4.exe is running|F=" "$out" "X4.exe found → headless, and the reason names it" || return 1
    assert_eq "X4.exe vrserver.exe StarCitizen.exe" "$(cat "$p.calls")" "asked for X4, SteamVR's vrserver and Star Citizen"
}
run_test "a game runs → HEADLESS=1 and the reason 'X4.exe is running'" t_game_running

t_no_game() {
    local p="$TEST_TMPDIR/probe" out; g_probe "$p" ''
    out=$(RS_GAME_PROBE="$p" g_lib 1 "$G_SAY")
    assert_eq "H=0|R=|F=" "$out" "no game → nothing changes and nothing is said" || return 1
    assert_eq "" "$(cut -d' ' -f2- "$HOME/.local/state/remote-session/game-check")" "the check that worked is kept, with no game in it"
}
run_test "no game → no change, no word; the working check is remembered" t_no_game

t_two_running_any_case() {
    local p="$TEST_TMPDIR/probe" out; g_probe "$p" 'VRSERVER.EXE\r\nStarCitizen\r\n'
    out=$(RS_GAME_PROBE="$p" g_lib 1 "$G_SAY")
    assert_eq "H=1|R=vrserver.exe and StarCitizen.exe are running|F=" "$out" "both named, in the list's spelling, whatever case and .exe the probe used"
}
run_test "two running → 'vrserver.exe and StarCitizen.exe are running' (case, .exe and CR ignored)" t_two_running_any_case

t_failed_no_fallback() {
    local p="$TEST_TMPDIR/probe" out; g_probe "$p" '' 1
    out=$(RS_GAME_PROBE="$p" g_lib 1 "$G_SAY")
    assert_eq "H=0|R=|F=the game check failed (it ended with exit 1) and no check in the last 30 min saw a game" "$out" \
        "a failed check with nothing recent → today's behaviour (a window), and the output says so"
}
run_test "the check fails, no recent check saw a game → a window as before, said" t_failed_no_fallback

t_timeout() {
    local p="$TEST_TMPDIR/probe" out t0=$SECONDS; g_probe "$p" 'X4\n' 0 20
    out=$(RS_GAME_TIMEOUT=1 RS_GAME_PROBE="$p" g_lib 1 "$G_SAY")
    (( SECONDS - t0 < 6 )) || { echo "    the check took $((SECONDS - t0)) s — the timeout did not hold"; return 1; }
    assert_contains "$out" "F=the game check failed (it timed out after 1 s)" "a hung check is cut off and named"
}
run_test "a hung check is cut off at RS_GAME_TIMEOUT and reported as timed out" t_timeout

t_failed_recent_fallback() {
    local p="$TEST_TMPDIR/probe" q="$TEST_TMPDIR/broken" out; g_probe "$p" 'X4\n'; g_probe "$q" '' 1
    RS_GAME_PROBE="$p" g_lib 1 'game_check' >/dev/null
    out=$(RS_GAME_PROBE="$q" g_lib 1 "$G_SAY")
    assert_eq "H=1|R=the game check failed (it ended with exit 1), and the last check, 0 min ago, saw X4.exe running|F=" "$out" \
        "a failed check goes headless when the last working check, minutes ago, saw a game"
}
run_test "the check fails, but a check minutes ago saw X4.exe → headless, saying both" t_failed_recent_fallback

t_failed_stale_fallback() {
    local q="$TEST_TMPDIR/broken" out; g_probe "$q" '' 1
    mkdir -p "$HOME/.local/state/remote-session"
    echo "$(( $(date +%s) - 4000 )) X4.exe" > "$HOME/.local/state/remote-session/game-check"
    out=$(RS_GAME_PROBE="$q" g_lib 1 "$G_SAY")
    assert_contains "$out" "H=0|R=|F=the game check failed" "a game seen 66 min ago is no evidence now (RS_GAME_RECENT 1800 s)" || return 1
    out=$(RS_GAME_RECENT=5000 RS_GAME_PROBE="$q" g_lib 1 "$G_SAY")
    assert_contains "$out" "H=1|R=the game check failed (it ended with exit 1), and the last check, 66 min ago, saw X4.exe running" \
        "RS_GAME_RECENT widens the window"
}
run_test "a remembered game older than RS_GAME_RECENT does not count; the knob widens it" t_failed_stale_fallback

t_off_wsl_nothing() {
    local ps="$TEST_TMPDIR/powershell.exe" out; g_probe "$ps" 'X4\r\nprobe-ok\r\n'
    out=$(RS_GAME_PROBE= RS_GAME_PS="$ps" g_lib 0 "$G_SAY")
    assert_eq "H=0|R=|F=" "$out" "off WSL: no check, no change, no word" || return 1
    assert_file_not_exists "$ps.calls" "PowerShell is not even tried"
}
run_test "off WSL (no injected probe): nothing is checked and nothing changes" t_off_wsl_nothing

# ── the real check's form, with a FAKE powershell.exe (RS_GAME_PS) ──────────
t_powershell_form() {
    local ps="$TEST_TMPDIR/powershell.exe" out want=/mnt/c; g_probe "$ps" 'X4\r\nprobe-ok\r\n'; [[ -d /mnt/c ]] || want=/
    out=$(RS_GAME_PROBE= RS_GAME_PS="$ps" g_lib 1 "$G_SAY")
    assert_eq "H=1|R=X4.exe is running|F=" "$out" "PowerShell's answer is read like the probe's" || return 1
    assert_eq "-NoProfile|-NonInteractive|-Command" "$(head -3 "$ps.argv" | paste -sd'|')" "a plain, non-interactive PowerShell" || return 1
    assert_contains "$(sed -n 4p "$ps.argv")" "Get-Process -Name X4,vrserver,StarCitizen -ErrorAction SilentlyContinue" "Get-Process by name, without .exe" || return 1
    assert_not_contains "$(cat "$ps.calls")" "tasklist" "never tasklist (blind to some processes through WSL interop)" || return 1
    assert_eq "$want" "$(cat "$ps.cwd")" "run from a Windows cwd (/mnt/c), never a UNC one"
}
run_test "WSL without an injected probe: PowerShell Get-Process -Name X4,vrserver,StarCitizen from /mnt/c (fake powershell.exe)" t_powershell_form

t_powershell_cut_short() {
    local ps="$TEST_TMPDIR/powershell.exe" out; g_probe "$ps" 'X4\r\n'
    out=$(RS_GAME_PROBE= RS_GAME_PS="$ps" g_lib 1 "$G_SAY")
    assert_eq "H=0|R=|F=the game check failed (PowerShell did not run to its end) and no check in the last 30 min saw a game" "$out" \
        "an answer without its closing probe-ok line is no answer"
}
run_test "a PowerShell answer without its closing 'probe-ok' counts as a failed check" t_powershell_cut_short

t_powershell_unreachable() {
    local out; out=$(RS_GAME_PROBE= RS_GAME_PS="$TEST_TMPDIR/none/powershell.exe" g_lib 1 "$G_SAY")
    assert_eq "H=0|R=|F=the game check failed (powershell.exe is not reachable) and no check in the last 30 min saw a game" "$out"
}
run_test "no reachable powershell.exe → a failed check, named" t_powershell_unreachable

t_list_is_config() {
    local p="$TEST_TMPDIR/probe" out; g_probe "$p" 'foo\n'; mkdir -p "$TEST_TMPDIR/cwd"; : > "$TEST_TMPDIR/cwd/zz"
    out=$(cd "$TEST_TMPDIR/cwd" && RS_GAMES='Foo.exe a;b * Bar' RS_GAME_PROBE="$p" g_lib 1 "$G_SAY")
    assert_eq "Foo.exe Bar" "$(cat "$p.calls")" "RS_GAMES replaces the list; a name PowerShell could misread (; *) is dropped, never globbed" || return 1
    assert_eq "H=1|R=Foo.exe is running|F=" "$out"
    out=$(g_lib 1 'printf "%s " "${RS_GAME_NAMES[@]}"')
    assert_eq "X4.exe vrserver.exe StarCitizen.exe " "$out" "the default list is one array in the lib"
}
run_test "the list: RS_GAME_NAMES in the lib, RS_GAMES replaces it, unsafe names dropped" t_list_is_config

t_note_in() {
    local out
    out=$(g_lib 1 'game_note_in "start done: new pid 7 in /x on the default lineage (af --hotswap; X4.exe is running: started headless — attach with: tmux attach -t=fleet-x); submitted (confirmed in its transcript): startup"')
    assert_eq "X4.exe is running: started headless — attach with: tmux attach -t=fleet-x" "$out" "the headless note" || return 1
    out=$(g_lib 1 'game_note_in "start done: new pid 7 in /x on max (af --hotswap; the game check failed (it timed out after 6 s) and no check in the last 30 min saw a game: opened a window as before); started, nothing submitted (not caretaking)"')
    assert_eq "the game check failed (it timed out after 6 s) and no check in the last 30 min saw a game: opened a window as before" "$out" "the failure note" || return 1
    out=$(g_lib 1 'game_note_in "start done: new pid 7 in /x on max (af --hotswap, headless: tmux attach -t=fleet-x); started"; game_note_in "relaunch done: (af --hotswap); x"')
    assert_eq "" "$out" "an explicit --headless or a plain window line has no game note"
}
run_test "game_note_in finds the game note in a start/relaunch line (for fleet-session)" t_note_in

t_launch_mode_order() {
    local p="$TEST_TMPDIR/probe" out; g_probe "$p" 'X4\n'
    out=$(RS_GAME_PROBE="$p" bash -c 'rs_is_wsl() { return 0; }; source "$1"; rs_in_headless() { return 0; }
        launch_mode demo 4242; echo "H=$HEADLESS K=$LAUNCH_KEPT R=$GAME_REASON"' _ "$LLIB")
    assert_eq "H=1 K=1 R=" "$out" "a relaunched session that runs headless stays so, unchecked (M3)" || return 1
    out=$(RS_GAME_PROBE="$p" bash -c 'rs_is_wsl() { return 0; }; source "$1"; WINDOW=1; launch_mode demo; echo "H=${HEADLESS:-0} R=$GAME_REASON"' _ "$LLIB")
    assert_eq "H=0 R=" "$out" "--window: a tab, unchecked" || return 1
    out=$(RS_GAME_PROBE="$p" bash -c 'rs_is_wsl() { return 0; }; source "$1"; HEADLESS=1; launch_mode demo; echo "H=$HEADLESS R=$GAME_REASON"' _ "$LLIB")
    assert_eq "H=1 R=" "$out" "--headless: as before, unchecked" || return 1
    assert_file_not_exists "$p.calls" "none of the three ran the check"
    out=$(RS_GAME_PROBE="$p" bash -c 'rs_is_wsl() { return 0; }; source "$1"; rs_in_headless() { return 1; }
        launch_mode demo 4242 2>&1; echo "H=$HEADLESS K=$LAUNCH_KEPT R=$GAME_REASON"' _ "$LLIB")
    assert_contains "$out" "game check: X4.exe is running — starting headless, no window (--window forces one)" "the decision is said before anything opens" || return 1
    assert_contains "$out" "H=1 K=0 R=X4.exe is running" "else the check decides"
}
run_test "launch_mode: --headless, --window and a headless relaunch are not checked; else the game check decides" t_launch_mode_order

# ── the driver: start / relaunch (fixture /proc, fake launcher, fake probe) ──
g_dir() { local dir="$TEST_TMPDIR/delta"; mkdir -p "$dir/.git"; printf '| delta | P1 | — | `%s` |\n' "$dir" >> "$RS_REGISTRY"; echo "$dir"; }   # a git checkout (CFG-1699)
g_tmux() { mkdir -p "$TEST_TMPDIR/tmux"; env -u TMUX TMUX_TMPDIR="$TEST_TMPDIR/tmux" tmux "$@"; }

t_start_goes_headless() {
    r_setup; local dir out rc new p="$TEST_TMPDIR/probe"; dir=$(g_dir); g_probe "$p" 'X4\n'; mkdir -p "$TEST_TMPDIR/tmux"
    out=$(TMUX_TMPDIR="$TEST_TMPDIR/tmux" RS_GAME_PROBE="$p" R_SPAWN=1 r_run start delta --start-wait 10 2>&1); rc=$?
    new=$(cat "$R_NEW" 2>/dev/null)
    assert_eq 0 "$rc" "the start completes: $out" || { r_teardown "$new"; return 1; }
    assert_contains "$out" "(af --hotswap; X4.exe is running: started headless — attach with: tmux attach -t=fleet-delta)" \
        "the success line names why it went headless and how to see it" || { r_teardown "$new"; return 1; }
    assert_contains "$out" "game check: X4.exe is running — starting headless" "said before it launched"
    r_teardown "$new"
}
run_test "start while X4.exe runs → headless by itself; the line says why and names tmux attach" t_start_goes_headless

t_start_dry_run_plans_tmux() {
    r_setup; local dir out rc p="$TEST_TMPDIR/probe"; dir=$(g_dir); g_probe "$p" 'vrserver\n'; unset RS_LAUNCH
    out=$(TMUX_TMPDIR="$TEST_TMPDIR/tmux" RS_WSL=1 RS_GAME_PROBE="$p" r_run start delta --dry-run 2>&1); rc=$?
    assert_eq 0 "$rc" "dry run: $out" || { r_teardown; return 1; }
    assert_contains "$out" "start a detached tmux session fleet-delta (no window)" "the plan is headless" || { r_teardown; return 1; }
    assert_not_contains "$out" "wt.exe" "no Windows Terminal while SteamVR runs" || { r_teardown; return 1; }
    assert_contains "$out" "vrserver.exe is running" "and says why"
    r_teardown
}
run_test "start --dry-run while vrserver.exe runs: the plan is a detached tmux session, no wt.exe" t_start_dry_run_plans_tmux

# 2026-12-21 (CFG-1302 S1, measured): the Z8's AFOS clicked "Start it" for life; the Z8 is not WSL and has no terminal to open, so
# the plan was "launch command: none on this platform" and the start was refused (exit 4) with nothing shown in AFOS
t_start_without_any_window_goes_headless() {
    r_setup; local dir out rc; dir=$(g_dir); unset RS_LAUNCH
    out=$(TMUX_TMPDIR="$TEST_TMPDIR/tmux" RS_WSL=0 r_run start delta --dry-run 2>&1); rc=$?
    assert_eq 0 "$rc" "dry run: $out" || { r_teardown; return 1; }
    assert_contains "$out" "start a detached tmux session fleet-delta (no window)" "a box with no terminal to open starts headless" || { r_teardown; return 1; }
    assert_not_contains "$out" "none on this platform" "never refused for want of a window"
    r_teardown
}
run_test "start on a Linux box that is not WSL (the Z8): headless by itself, never 'none on this platform'" t_start_without_any_window_goes_headless

t_start_window_forces_tab() {
    r_setup; local dir out rc p="$TEST_TMPDIR/probe"; dir=$(g_dir); g_probe "$p" 'X4\n'; unset RS_LAUNCH
    out=$(RS_WSL=1 RS_GAME_PROBE="$p" r_run start delta --window --dry-run 2>&1); rc=$?
    assert_eq 0 "$rc" "dry run: $out" || { r_teardown; return 1; }
    assert_contains "$out" "wt.exe" "--window: a Windows Terminal tab though a game runs (the user's own choice)" || { r_teardown; return 1; }
    assert_not_contains "$out" "game check" "nothing checked, nothing said" || { r_teardown; return 1; }
    assert_file_not_exists "$p.calls" "the probe was not run"
    r_teardown
}
run_test "start --window: a tab even while a game runs, nothing checked" t_start_window_forces_tab

t_window_refusals() {
    r_setup; local dir out rc old; dir=$(g_dir); old=$(r_old)
    out=$(r_run start delta --window --headless --dry-run 2>&1); rc=$?
    assert_eq 2 "$rc" "--window with --headless → usage (exit 2): $out" || { r_teardown "$old"; return 1; }
    assert_contains "$out" "exclude each other" || { r_teardown "$old"; return 1; }
    out=$(r_run "$old" exit --window 2>&1); rc=$?
    assert_eq 2 "$rc" "--window belongs to start and relaunch: $out" || { r_teardown "$old"; return 1; }
    assert_eq "" "$(cat "$R_TYPED")" "nothing typed"
    r_teardown "$old"
}
run_test "--window with --headless, or on another action → exit 2, nothing typed" t_window_refusals

t_start_failed_check_says_window() {
    r_setup; local dir out rc new p="$TEST_TMPDIR/probe"; dir=$(g_dir); g_probe "$p" '' 1
    out=$(RS_GAME_PROBE="$p" R_SPAWN=1 r_run start delta --start-wait 10 2>&1); rc=$?
    new=$(cat "$R_NEW" 2>/dev/null)
    assert_eq 0 "$rc" "the start completes: $out" || { r_teardown "$new"; return 1; }
    assert_contains "$out" "(af --hotswap; the game check failed (it ended with exit 1) and no check in the last 30 min saw a game: opened a window as before)" \
        "the line says the check failed and a window opened as before" || { r_teardown "$new"; return 1; }
    assert_not_contains "$out" "tmux attach" "not headless"
    r_teardown "$new"
}
run_test "start whose game check fails with nothing recent → a window as before, and the line says so" t_start_failed_check_says_window

t_relaunch_goes_headless() {
    r_setup; local old out rc new p="$TEST_TMPDIR/probe"; old=$(r_old); g_probe "$p" 'StarCitizen\n'; mkdir -p "$TEST_TMPDIR/tmux"
    out=$(TMUX_TMPDIR="$TEST_TMPDIR/tmux" RS_GAME_PROBE="$p" R_SPAWN=1 r_run "$old" relaunch --start-wait 10 --max-wait 10 2>&1); rc=$?
    new=$(cat "$R_NEW" 2>/dev/null)
    assert_eq 0 "$rc" "the relaunch completes: $out" || { r_teardown "$old"; return 1; }
    assert_contains "$out" "StarCitizen.exe is running: started headless — attach with: tmux attach -t=fleet-demo-app" "the line says why and where" || { r_teardown "$old"; return 1; }
    assert_eq "$old end|$old /exit|$new startup" "$(paste -sd'|' "$R_TYPED")" "the relaunch itself is unchanged"
    r_teardown "$old"
}
run_test "relaunch while StarCitizen.exe runs → the new session headless, the line says why" t_relaunch_goes_headless

t_relaunch_headless_name_taken() {
    r_setup; local old out rc p="$TEST_TMPDIR/probe"; old=$(r_old); g_probe "$p" 'X4\n'
    g_tmux new-session -d -s fleet-demo-app sleep 60
    out=$(TMUX_TMPDIR="$TEST_TMPDIR/tmux" RS_GAME_PROBE="$p" R_SPAWN=1 r_run "$old" relaunch --start-wait 5 --max-wait 5 2>&1); rc=$?
    g_tmux kill-server 2>/dev/null
    assert_eq 3 "$rc" "headless, but fleet-demo-app is taken → refused before the session is touched: $out" || { r_teardown "$old"; return 1; }
    assert_contains "$out" "tmux attach -t=fleet-demo-app" "names the one that is there" || { r_teardown "$old"; return 1; }
    assert_eq "" "$(cat "$R_TYPED")" "nothing typed: the old session is NOT ended when no new one could be opened" || { r_teardown "$old"; return 1; }
    assert_file_not_exists "$R_LOG" "nothing launched"
    assert_success kill -0 "$old"
    r_teardown "$old"
}
run_test "relaunch that goes headless while fleet-<project> is taken → exit 3 before anything is typed" t_relaunch_headless_name_taken

t_relaunch_window() {
    r_setup; local old out rc new p="$TEST_TMPDIR/probe"; old=$(r_old); g_probe "$p" 'X4\n'
    out=$(RS_GAME_PROBE="$p" R_SPAWN=1 r_run "$old" relaunch --window --start-wait 10 --max-wait 10 2>&1); rc=$?
    new=$(cat "$R_NEW" 2>/dev/null)
    assert_eq 0 "$rc" "relaunch --window completes: $out" || { r_teardown "$old"; return 1; }
    assert_not_contains "$out" "headless" "a window, as the user chose" || { r_teardown "$old"; return 1; }
    assert_file_not_exists "$p.calls" "the probe was not run"
    r_teardown "$old"
}
run_test "relaunch --window: a window though a game runs, nothing checked" t_relaunch_window

suite_summary
