#!/usr/bin/env bash
# Tests for setup/scripts/remote-session-proc-lib.sh (CFG-878 / CFG-1765): the /proc primitives of the remote-session driver —
# who a pid is (rs_inspect and its readers), its ancestry and subtree, the processes on its tty, its script(1) log — moved out of
# remote-session-lib.sh at the 600-line split. Fixture /proc only (lib-remote-session-fixture.sh a_*): no real session, no root.
# CFG-1765: the walks fork nothing per process — an idle wake took 12.3 s with 1,200 processes before.
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/lib-remote-session-fixture.sh"

PROC_LIB="$REPO_ROOT/setup/scripts/remote-session-proc-lib.sh"
MAIN_LIB="$REPO_ROOT/setup/scripts/remote-session-lib.sh"

suite_header "remote-session-proc-lib.sh — the driver's /proc primitives (CFG-878 / CFG-1765)"

test_structure_and_sourcing() {
    bash -n "$PROC_LIB"; assert_eq 0 $? "bash -n passes"
    local n; n=$(wc -l < "$PROC_LIB" | tr -d ' ')
    [[ "$n" -le 400 ]]; assert_eq 0 $? "under the 400-line soft limit ($n lines)"
    n=$(wc -l < "$MAIN_LIB" | tr -d ' ')
    [[ "$n" -le 600 ]]; assert_eq 0 $? "remote-session-lib.sh is back under the 600-line split ($n lines)"
    assert_eq 1 "$(grep -c '^source "\$RS_LIB_DIR/remote-session-proc-lib.sh"$' "$MAIN_LIB")" "the main lib sources it by RS_LIB_DIR, once"
    assert_eq 0 "$(grep -c '^rs_inspect()\|^rs_descendants()\|^rs_tty_sharers()\|^rs_ancestors()\|^rs_ppid()' "$MAIN_LIB" || true)" "the functions live here alone"
    a_setup   # sources the main lib: every primitive is defined through it
    local f missing=""
    for f in rs_ppid rs_comm rs_alive rs_is_wsl rs_inspect rs_tty rs_exe_base rs_cwd rs_is_claude rs_tty_sharers rs_ancestors rs_descendants rs_script_log; do
        declare -F "$f" >/dev/null || missing+="$f "
    done
    assert_eq "" "$missing" "all 13 primitives defined after sourcing remote-session-lib.sh (missing: $missing)"
    a_teardown
}
run_test "1: structure — parses, small, sourced once by the main lib, which is under 600 lines again; 13 primitives defined" test_structure_and_sourcing

test_who_a_pid_is() {
    a_setup
    local p c out
    p=$(a_spawn claude /dev/pts/40 /home/user/x claude)
    c=$(a_spawn bash /dev/pts/40 /home/user/x bash "$p")
    assert_eq "/dev/pts/40|claude|/home/user/x|claude|1" "$(rs_inspect "$p")" "rs_inspect: tty|exe|cwd|comm|alive from the fixture /proc"
    assert_eq "/dev/pts/40 claude /home/user/x" "$(rs_tty "$p") $(rs_exe_base "$p") $(rs_cwd "$p")" "the readers split it"
    rs_is_claude "$p"; assert_eq 0 $? "a claude exe is a claude"
    rs_is_claude "$c"; assert_eq 1 $? "a bash is not"
    assert_eq "$p" "$(rs_ppid "$c")" "rs_ppid from stat (builtin read)"
    assert_eq "bash" "$(rs_comm "$c")" "rs_comm from comm (builtin read)"
    assert_eq "" "$(rs_comm 999999999)" "no such pid: nothing, exit 0 ($(rs_comm 999999999; echo rc=$?))"
    rs_ppid 999999999 >/dev/null; assert_eq 1 $? "rs_ppid of no such pid: 1"
    printf '%s (my app) S %s 0 0\n' "$c" "$p" > "$PROC/$c/stat"
    assert_eq "$p" "$(rs_ppid "$c")" "a comm with a space and a parenthesis in stat still yields the ppid"
    out=$(rs_ancestors "$c"); assert_eq " $c $p " "$out" "rs_ancestors: the pid, its parent, up to a ppid of 1 (fixture parents are 1)"
    rs_alive "$p"; assert_eq 0 $? "rs_alive: the sleeper lives"
    out=$(rs_inspect 999999999); assert_eq "||||0" "$out" "a dead pid: empty fields, alive 0"
    a_teardown
}
run_test "2: rs_inspect and its readers, rs_ppid / rs_comm / rs_alive / rs_ancestors on the fixture /proc" test_who_a_pid_is

test_script_log() {
    a_setup
    local s p
    s=$(a_spawn script /dev/pts/40 /home/user/x script)
    printf 'script\0-q\0-f\0-c\0af\0/home/user/.claude/logs/af.log\0' > "$PROC/$s/cmdline"
    p=$(a_spawn claude /dev/pts/40 /home/user/x claude "$s")
    assert_eq "/home/user/.claude/logs/af.log" "$(rs_script_log "$p")" "the nearest script ancestor's last argument is the log"
    rs_script_log "$s" >/dev/null; assert_eq 0 $? "the script process itself qualifies"
    local q; q=$(a_spawn claude /dev/pts/41 /home/user/y claude)
    rs_script_log "$q" >/dev/null; assert_eq 1 $? "no script ancestor: 1"
    a_teardown
}
run_test "3: rs_script_log — the script(1) ancestor's log path, else 1" test_script_log

# CFG-1765 (2026-12-25: an idle wake took 9.7–12.3 s with 1,200 processes in /proc and AFOS's 8-s wait ran out — the word was then
# typed twice): the /proc walks of the safety check fork nothing per process. Same answers as before, on a crowded /proc.
test_proc_walks_fork_nothing_per_process() {
    a_setup
    local tty="$TEST_TMPDIR/pts40"; : > "$tty"   # a real file plays the pty, so fd/0 → it resolves (as /dev/pts/N does live)
    local p c g s t0 ms out
    p=$(a_spawn claude "$tty" /home/user/x claude)
    c=$(a_spawn bash "$tty" /home/user/x bash "$p"); g=$(a_spawn sleep "$tty" /home/user/x sleep "$c")   # child, grandchild
    s=$(a_spawn tail "$tty" /home/user/y tail)                                                           # a stranger on the tty
    a_crowd 1200
    t0=$(date +%s%N); out=$(rs_descendants "$p"); ms=$(( ($(date +%s%N) - t0) / 1000000 ))
    echo "  measured: rs_descendants over $(ls "$PROC" | grep -c '^[0-9]') /proc entries: $ms ms → '$out'"
    assert_eq " $p $c $g " "$out" "the subtree: the pid, its child, its grandchild — nothing else"
    [[ "$ms" -lt 1000 ]]; assert_eq 0 $? "under a second ($ms ms; it took seconds with a cat per process per round)"
    t0=$(date +%s%N); out=$(rs_tty_sharers "$tty" | sort); ms=$(( ($(date +%s%N) - t0) / 1000000 ))
    echo "  measured: rs_tty_sharers: $ms ms → $(tr '\n' '|' <<<"$out")"
    assert_eq "$(printf '%s\n' "$p claude" "$c bash" "$g sleep" "$s tail" | sort)" "$out" "every process on that tty, with its comm"
    [[ "$ms" -lt 1000 ]]; assert_eq 0 $? "under a second ($ms ms; it forked a readlink per process)"
    out=$(rs_tty_sharers /dev/pts/40 | sort)   # a tty path that does not exist here: the link text decides, as before
    assert_eq "" "$out" "no process reads a pts nobody has"
    local q z; q=$(a_spawn claude /dev/pts/40 /home/user/z claude); z=$(a_spawn vi /dev/pts/40 /home/user/z vi)
    assert_eq "$(printf '%s\n' "$q claude" "$z vi")" "$(rs_tty_sharers /dev/pts/40)" "by link text when the pty is not there to compare inodes"
    t0=$(date +%s%N); rs_safety_check "$q" 999 0 "test: the user's order"; local rc=$?; ms=$(( ($(date +%s%N) - t0) / 1000000 ))
    echo "  measured: rs_safety_check (gate, descendants, tty sharers) on the crowded /proc: $ms ms, rc $rc"
    assert_eq 3 "$rc" "the stranger on the pts still refuses the check"
    assert_contains "$RS_REASON" "shares its tty" "naming the sharer"
    [[ "$ms" -lt 1500 ]]; assert_eq 0 $? "the whole check under 1.5 s ($ms ms)"
    a_teardown
}
run_test "4: CFG-1765: rs_descendants / rs_tty_sharers answer as before on a 1,200-process /proc, under a second" test_proc_walks_fork_nothing_per_process

test_staged_layer_has_the_primitives() {   # the shipped layer without the care machinery (n_stage_layer) carries this lib too
    a_setup; n_stage_layer
    local out
    out=$(HOME="$TEST_TMPDIR" bash -c 'source "$1" 2>&1 >/dev/null; declare -F rs_inspect rs_descendants rs_tty_sharers >/dev/null && echo ok' _ "$N_LIB")
    assert_contains "$out" "ok" "the staged remote-session-lib.sh finds remote-session-proc-lib.sh beside it (out: $out)"
    assert_eq 0 "$(grep -c 'remote-session-proc-lib.sh: No such file' <<<"$out" || true)" "no missing-file noise from the staged layer"
    a_teardown
}
run_test "5: the staged shipped layer (n_stage_layer) includes the lib — its primitives load there" test_staged_layer_has_the_primitives

suite_summary
