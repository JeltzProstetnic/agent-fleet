#!/usr/bin/env bash
# Tests for global/hooks/kill-guard.sh — CFG-694.
#
# The user rejected the behavioural form of this outright ("did you think i would know processes
# by PID?? ridiculous, do better - this is cfg job"), so ownership is proved mechanically:
# same session id, or written down by a fleet launcher at launch.
#
# The guard UNDER-blocks by design. A guard that refuses legal work gets switched off and
# takes its working half with it (CFG-658), so anything it cannot resolve passes.
#
# NOTE: one decisive assert per test — this harness lets only the FINAL assert decide.
source "$(dirname "$0")/test-helpers.sh"

HOOK="$REPO_ROOT/global/hooks/kill-guard.sh"
LIB="$REPO_ROOT/setup/scripts/launch-registry.sh"

suite_header "kill-guard.sh (CFG-694 process ownership)"

_rc() {
    local input rc=0
    input=$(jq -n --arg c "$1" '{tool_name: "Bash", tool_input: {command: $c}}')
    HOOK_STDERR=$(CC_LAUNCH_REGISTRY="$TEST_TMPDIR/reg.tsv" CC_LAUNCH_REGISTRY_LIB="$LIB" \
        printf '%s' "$input" | CC_LAUNCH_REGISTRY="$TEST_TMPDIR/reg.tsv" CC_LAUNCH_REGISTRY_LIB="$LIB" bash "$HOOK" 2>&1) || rc=$?
    printf '%s' "$rc"
}

# A process this session did NOT start and did not register: setsid gives it its own
# session id, which is exactly what somebody else's process looks like.
_foreign_pid() {
    setsid sleep 120 >/dev/null 2>&1 &
    sleep 0.3
    pgrep -n -f 'sleep 120' 2>/dev/null | head -1
}

# ── MUST BLOCK ────────────────────────────────────────────────────────────────

t_blocks_foreign_pid() {
    local pid; pid=$(_foreign_pid)
    [ -n "$pid" ] || { echo "    could not create a foreign process" >&2; return 1; }
    local rc; rc=$(_rc "kill $pid")
    kill -9 "$pid" 2>/dev/null
    echo "    measured rc=$rc for an unregistered, foreign-session pid"
    assert_eq "2" "$rc" "killing a process this session cannot prove it started must be refused"
}
run_test "blocks kill of a foreign, unregistered pid" t_blocks_foreign_pid

t_refusal_lists_alternatives() {
    local pid; pid=$(_foreign_pid)
    [ -n "$pid" ] || return 1
    _rc "kill -9 $pid" >/dev/null
    kill -9 "$pid" 2>/dev/null
    echo "    measured refusal length: $(printf '%s' "$HOOK_STDERR" | wc -l) lines"
    assert_contains "$HOOK_STDERR" "MAY kill" "the refusal must name what IS allowed, not just say no"
}
run_test "the refusal names the registered alternatives" t_refusal_lists_alternatives

t_blocks_killall_by_name() {
    local pid; pid=$(_foreign_pid)
    [ -n "$pid" ] || return 1
    local rc; rc=$(_rc "killall sleep")
    kill -9 "$pid" 2>/dev/null
    echo "    measured rc=$rc for killall by name"
    assert_eq "2" "$rc" "killall resolves to somebody else's processes and must be refused"
}
run_test "blocks killall by name when it would hit a foreign process" t_blocks_killall_by_name

# ── MUST ALLOW ────────────────────────────────────────────────────────────────

t_allows_registered_pid() {
    local pid; pid=$(_foreign_pid)
    [ -n "$pid" ] || return 1
    CC_LAUNCH_REGISTRY="$TEST_TMPDIR/reg.tsv" bash "$LIB" add "$pid" "test-launch" "sleep 120"
    local rc; rc=$(_rc "kill $pid")
    kill -9 "$pid" 2>/dev/null
    echo "    measured rc=$rc after registering the same pid"
    assert_eq "0" "$rc" "a launcher-registered process is this session's to kill"
}
run_test "allows killing a registered launch" t_allows_registered_pid

t_allows_own_descendant() {
    sleep 60 & local pid=$!
    local rc; rc=$(_rc "kill $pid")
    kill "$pid" 2>/dev/null
    echo "    measured rc=$rc for a pid in this session's own tree"
    assert_eq "0" "$rc" "a process in this session's own tree needs no registry entry"
}
run_test "allows killing its own descendant" t_allows_own_descendant

t_allows_kill_zero_probe() {
    local pid; pid=$(_foreign_pid)
    [ -n "$pid" ] || return 1
    local rc; rc=$(_rc "kill -0 $pid")
    kill -9 "$pid" 2>/dev/null
    echo "    measured rc=$rc for kill -0 (a probe, signals nothing)"
    assert_eq "0" "$rc" "kill -0 kills nothing and must not be refused"
}
run_test "allows kill -0 (liveness probe)" t_allows_kill_zero_probe

# CFG-1771 (CFG-1764 review 3, F7): a `kill -0|-l|-L` anywhere switched the whole kill(1) check off, and only the
# FIRST kill segment was judged — so a probe or one of our own pids in front let a foreign kill through.
t_blocks_foreign_kill_after_probe() {
    local pid; pid=$(_foreign_pid)
    [ -n "$pid" ] || return 1
    local rc; rc=$(_rc "kill -0 $pid && kill -9 $pid")
    kill -9 "$pid" 2>/dev/null
    echo "    measured rc=$rc for 'kill -0 <foreign> && kill -9 <foreign>'"
    assert_eq "2" "$rc" "a probe in front must not switch the check off for the kill after it"
}
run_test "blocks a foreign kill that follows a kill -0 probe (CFG-1771)" t_blocks_foreign_kill_after_probe

t_blocks_foreign_kill_in_second_segment() {
    sleep 60 & local own=$!
    local pid; pid=$(_foreign_pid)
    [ -n "$pid" ] || { kill "$own" 2>/dev/null; return 1; }
    local rc; rc=$(_rc "kill $own; kill -9 $pid")
    kill -9 "$pid" 2>/dev/null; kill "$own" 2>/dev/null
    echo "    measured rc=$rc for 'kill <own>; kill -9 <foreign>'"
    assert_eq "2" "$rc" "every kill segment is judged, not only the first"
}
run_test "blocks a foreign kill in a later segment (CFG-1771)" t_blocks_foreign_kill_in_second_segment

t_allows_probe_then_own_kill() {
    sleep 60 & local own=$!
    local pid; pid=$(_foreign_pid)
    [ -n "$pid" ] || { kill "$own" 2>/dev/null; return 1; }
    local rc; rc=$(_rc "kill -0 $pid; kill -l; kill $own")
    kill -9 "$pid" 2>/dev/null; kill "$own" 2>/dev/null
    echo "    measured rc=$rc for 'kill -0 <foreign>; kill -l; kill <own>'"
    assert_eq "0" "$rc" "probes and lists stay free; a kill of our own pid after them passes"
}
run_test "allows probe + list + own kill in one line (CFG-1771)" t_allows_probe_then_own_kill

# CFG-1771 review: -0/-l/-L act only in OPTION position — `kill -9 <F> -l` still kills F (measured bash 5.2 builtin
# and util-linux kill), so a trailing -l must not skip the segment.
t_blocks_trailing_list_flag() {
    local pid; pid=$(_foreign_pid)
    [ -n "$pid" ] || return 1
    local r1 r2; r1=$(_rc "kill -9 $pid -l"); r2=$(_rc "kill -s KILL $pid -0")
    kill -9 "$pid" 2>/dev/null
    echo "    measured rc=$r1/$r2 for 'kill -9 <F> -l' / 'kill -s KILL <F> -0'"
    assert_eq "2/2" "$r1/$r2" "a -l/-0 after the pids does not make the kill a list or a probe"
}
run_test "blocks a foreign kill with a trailing -l/-0 (CFG-1771 review)" t_blocks_trailing_list_flag

t_allows_signal_number_after_s() {
    sleep 60 & local own=$!
    local r1 r2; r1=$(_rc "kill -s 15 $own"); r2=$(_rc "kill -n 9 $own")
    kill "$own" 2>/dev/null
    echo "    measured rc=$r1/$r2 for 'kill -s 15 <own>' / 'kill -n 9 <own>'"
    assert_eq "0/0" "$r1/$r2" "the signal number after -s/-n is no pid"
}
run_test "allows kill -s <num> / -n <num> of its own pid (CFG-1771 review)" t_allows_signal_number_after_s

t_blocks_subshell_and_escaped_kill() {
    local pid; pid=$(_foreign_pid)
    [ -n "$pid" ] || return 1
    local r1 r2; r1=$(_rc "(kill -9 $pid)"); r2=$(_rc "\\kill -9 $pid")
    kill -9 "$pid" 2>/dev/null
    echo "    measured rc=$r1/$r2 for '(kill -9 <F>)' / '\\kill -9 <F>'"
    assert_eq "2/2" "$r1/$r2" "a subshell or an escaped kill is still kill(1)"
}
run_test "blocks a foreign kill in a subshell or escaped (CFG-1771 review)" t_blocks_subshell_and_escaped_kill

t_allows_job_spec() {
    assert_eq "0" "$(_rc 'kill %1')" "a job spec belongs to the caller's own shell"
}
run_test "allows a job spec" t_allows_job_spec

t_allows_unresolvable_variable() {
    assert_eq "0" "$(_rc 'kill $SERVER_PID')" \
        "an unresolved target passes — the guard under-blocks rather than refuse legal work"
}
run_test "allows an unresolvable variable target (under-blocks)" t_allows_unresolvable_variable

t_allows_grep_for_the_word() {
    assert_eq "0" "$(_rc "grep -rn 'killall' docs/")" "searching for the word is not running it"
}
run_test "allows grepping for the word" t_allows_grep_for_the_word

t_allows_unrelated() {
    assert_eq "0" "$(_rc 'ls -la /tmp')" "an unrelated command must pass untouched"
}
run_test "allows an unrelated command" t_allows_unrelated

t_ignores_non_bash() {
    local input rc=0
    input=$(jq -n '{tool_name: "Read", tool_input: {file_path: "/tmp/killall.txt"}}')
    printf '%s' "$input" | bash "$HOOK" >/dev/null 2>&1 || rc=$?
    assert_eq "0" "$rc" "a non-Bash tool must never be inspected"
}
run_test "ignores non-Bash tools" t_ignores_non_bash

# ── CFG-735: prose is not execution (over-block) ──────────────────────────────
# Seen live 2026-09-29: a python heredoc whose string literals only CONTAINED kill-idiom
# text was refused as if it would signal six unrelated host processes — the same class
# pkill-guard fixed in CFG-731, now the same pre-pass (lib-prose-strip.sh). A heredoc body
# handed to a non-shell interpreter, a commit message or an --body string is data: it names
# a kill, it does not send one. Every case here needs a FOREIGN target on the box, so that
# the text would resolve to something refusable if it were scanned as a command.

t_allows_kill_text_in_python_heredoc() {
    local pid; pid=$(_foreign_pid)
    [ -n "$pid" ] || return 1
    local cmd
    cmd=$(printf "python3 - <<'PY'\nopen('b.md','a').write('kill -9 %s; killall sleep; pgrep -f x | xargs kill')\nPY" "$pid")
    local rc; rc=$(_rc "$cmd")
    kill -9 "$pid" 2>/dev/null
    echo "    measured rc=$rc for kill-idiom text inside a python heredoc body"
    assert_eq "0" "$rc" "a python heredoc body is data, not a shell command"
}
run_test "CFG-735: allows kill-idiom text inside a python heredoc body" t_allows_kill_text_in_python_heredoc

t_allows_kill_text_in_node_heredoc() {
    local pid; pid=$(_foreign_pid)
    [ -n "$pid" ] || return 1
    local cmd
    cmd=$(printf "node - <<'JS'\nconsole.log('kill %s and killall sleep were refused')\nJS" "$pid")
    local rc; rc=$(_rc "$cmd")
    kill -9 "$pid" 2>/dev/null
    echo "    measured rc=$rc for kill-idiom text inside a node heredoc body"
    assert_eq "0" "$rc" "any non-shell interpreter's heredoc body is data"
}
run_test "CFG-735: allows kill-idiom text inside a node heredoc body" t_allows_kill_text_in_node_heredoc

t_allows_kill_text_in_commit_message() {
    local pid; pid=$(_foreign_pid)
    [ -n "$pid" ] || return 1
    local rc; rc=$(_rc "git -C /tmp/r commit -q -m \"guard: kill $pid and killall sleep were refused\" -m \"trailer\"")
    kill -9 "$pid" 2>/dev/null
    echo "    measured rc=$rc for kill-idiom text inside a git -m message"
    assert_eq "0" "$rc" "a commit message only quotes the command"
}
run_test "CFG-735: allows kill-idiom text inside a git -m message" t_allows_kill_text_in_commit_message

t_allows_kill_text_in_body_flag() {
    local pid; pid=$(_foreign_pid)
    [ -n "$pid" ] || return 1
    local rc; rc=$(_rc 'bash inbox-file.sh --project x --type work --body "never killall sleep in a loop"')
    kill -9 "$pid" 2>/dev/null
    echo "    measured rc=$rc for kill-idiom text inside an --body string"
    assert_eq "0" "$rc" "an --body string only quotes the command"
}
run_test "CFG-735: allows kill-idiom text inside an --body string" t_allows_kill_text_in_body_flag

# What the pre-pass must NOT hide: a heredoc fed to a SHELL runs, a kill after a stripped
# message runs, and a kill after a prose heredoc runs.

t_still_blocks_kill_in_bash_heredoc() {
    local pid; pid=$(_foreign_pid)
    [ -n "$pid" ] || return 1
    local cmd
    cmd=$(printf "bash <<'EOF'\nkill %s\nEOF" "$pid")
    local rc; rc=$(_rc "$cmd")
    kill -9 "$pid" 2>/dev/null
    echo "    measured rc=$rc for a real kill inside a heredoc fed to bash"
    assert_eq "2" "$rc" "a heredoc fed to a SHELL is executed and must still be refused"
}
run_test "CFG-735: still blocks a kill inside a heredoc fed to bash" t_still_blocks_kill_in_bash_heredoc

t_still_blocks_killall_in_sh_heredoc() {
    local pid; pid=$(_foreign_pid)
    [ -n "$pid" ] || return 1
    local cmd
    cmd=$(printf "sh <<'EOF'\nkillall sleep\nEOF")
    local rc; rc=$(_rc "$cmd")
    kill -9 "$pid" 2>/dev/null
    echo "    measured rc=$rc for a real killall inside a heredoc fed to sh"
    assert_eq "2" "$rc" "sh is a shell too — its heredoc body runs"
}
run_test "CFG-735: still blocks a killall inside a heredoc fed to sh" t_still_blocks_killall_in_sh_heredoc

t_still_blocks_kill_after_a_message() {
    local pid; pid=$(_foreign_pid)
    [ -n "$pid" ] || return 1
    local rc; rc=$(_rc "git commit -m \"x\"; kill $pid")
    kill -9 "$pid" 2>/dev/null
    echo "    measured rc=$rc for a real kill after a stripped -m message"
    assert_eq "2" "$rc" "stripping the -m string must not hide a real kill after it"
}
run_test "CFG-735: still blocks a real kill that follows a commit message" t_still_blocks_kill_after_a_message

t_still_blocks_killall_after_prose_heredoc() {
    local pid; pid=$(_foreign_pid)
    [ -n "$pid" ] || return 1
    local cmd
    cmd=$(printf "python3 - <<'PY'\nprint('hi')\nPY\nkillall sleep")
    local rc; rc=$(_rc "$cmd")
    kill -9 "$pid" 2>/dev/null
    echo "    measured rc=$rc for a real killall on the line after a python heredoc"
    assert_eq "2" "$rc" "only the heredoc BODY is prose — the line after its terminator runs"
}
run_test "CFG-735: still blocks a killall that follows a python heredoc" t_still_blocks_killall_after_prose_heredoc

# Two real-kill forms the guard could never resolve without running the command. Measured
# on the pre-CFG-735 hook: both rc=0 (CFG-694 under-block, see the header). Pinned so the
# pre-pass is shown not to change their verdict either way.

t_xargs_kill_verdict_unchanged() {
    local pid; pid=$(_foreign_pid)
    [ -n "$pid" ] || return 1
    local rc; rc=$(_rc "echo $pid | xargs kill")
    kill -9 "$pid" 2>/dev/null
    echo "    measured rc=$rc for '… | xargs kill' (pre-CFG-735 verdict: 0, pipe target unresolvable)"
    assert_eq "0" "$rc" "a target that only exists once the pipe runs is unresolved — under-block, as before"
}
run_test "CFG-735: '… | xargs kill' keeps its pre-existing verdict (unresolvable, allowed)" t_xargs_kill_verdict_unchanged

t_kill_pgrep_substitution_verdict_unchanged() {
    local pid; pid=$(_foreign_pid)
    [ -n "$pid" ] || return 1
    local rc; rc=$(_rc "kill \$(pgrep -f '[s]leep 120')")
    kill -9 "$pid" 2>/dev/null
    echo "    measured rc=$rc for 'kill \$(pgrep …)' (pre-CFG-735 verdict: 0, substitution unresolvable)"
    assert_eq "0" "$rc" "a command substitution is unresolved — under-block, as before"
}
run_test "CFG-735: 'kill \$(pgrep …)' keeps its pre-existing verdict (unresolvable, allowed)" t_kill_pgrep_substitution_verdict_unchanged

# A here-string (`<<<`) is not a heredoc: it has no body and no terminator. Read as one, the
# pre-pass would drop every following line up to a terminator that never comes — and a real
# kill on the next line with it (measured on the CFG-731 pass: `wc -c <<< "y"\nkill <pid>`
# reached the scan as `wc -c <<< "y"` alone).

t_still_blocks_kill_after_a_here_string() {
    local pid; pid=$(_foreign_pid)
    [ -n "$pid" ] || return 1
    local cmd
    cmd=$(printf "wc -c <<< \"y\"\nkill %s" "$pid")
    local rc; rc=$(_rc "$cmd")
    kill -9 "$pid" 2>/dev/null
    echo "    measured rc=$rc for a real kill on the line after a <<< here-string"
    assert_eq "2" "$rc" "a here-string has no body to drop — the next line is a command and runs"
}
run_test "CFG-735: still blocks a kill on the line after a <<< here-string" t_still_blocks_kill_after_a_here_string

# Fail-safe direction: when python3 is missing or fails, the RAW command is scanned, so the
# worst case is the old over-block — never a kill that slips through.

_rc_nopy() {   # _rc with python3 shadowed by a stub that fails (exit 127)
    local input rc=0 d="$TEST_TMPDIR/no-python3-bin"
    mkdir -p "$d"
    printf '#!/usr/bin/env bash\necho "bash: python3: command not found" >&2\nexit 127\n' > "$d/python3"
    chmod +x "$d/python3"
    input=$(jq -n --arg c "$1" '{tool_name: "Bash", tool_input: {command: $c}}')
    HOOK_STDERR=$(printf '%s' "$input" | PATH="$d:$PATH" CC_LAUNCH_REGISTRY="$TEST_TMPDIR/reg.tsv" \
        CC_LAUNCH_REGISTRY_LIB="$LIB" bash "$HOOK" 2>&1) || rc=$?
    printf '%s' "$rc"
}

t_without_python3_scans_the_raw_command() {
    local pid; pid=$(_foreign_pid)
    [ -n "$pid" ] || return 1
    local cmd
    cmd=$(printf "python3 - <<'PY'\nopen('b.md','a').write('kill -9 %s; killall sleep')\nPY" "$pid")
    local rc; rc=$(_rc_nopy "$cmd")
    kill -9 "$pid" 2>/dev/null
    echo "    measured rc=$rc for the python-heredoc prose case with python3 unavailable"
    assert_eq "2" "$rc" "no python3 → no pre-pass → the raw command is scanned (over-block is the safe failure)"
}
run_test "CFG-735: without python3 the raw command is scanned (fails safe toward over-block)" t_without_python3_scans_the_raw_command

# CFG-1764 round 3 (F5): the kill-ok tripwire judges the command AFTER the same prose pre-pass, so a python heredoc
# body line `KILL_OK_X=1` is data and passes — and without python3 it is read raw and trips (the over-block direction).
t_tripwire_without_python3_reads_the_raw_body() {
    local cmd rc_py rc_nopy
    cmd=$(printf "python3 - <<'PY'\nKILL_OK_X=1\nPY")
    rc_py=$(_rc "$cmd"); rc_nopy=$(_rc_nopy "$cmd")
    echo "    measured rc=$rc_py with python3, rc=$rc_nopy without, for KILL_OK_X=1 inside a python heredoc body"
    assert_eq "0" "$rc_py" "with the pre-pass the body is prose: no trip"
    assert_eq "2" "$rc_nopy" "without python3 the raw body is scanned and trips — over-block, never a silent pass"
}
run_test "CFG-1764 r3: the kill-ok tripwire runs after the prose pre-pass; without python3 it reads the raw body (over-block)" t_tripwire_without_python3_reads_the_raw_body

# CFG-1784 review finding 1: AFD_CLI / AFD_FORWARD_LIB in command position would hand `afd forward` (and the late-answer judge
# it spawns) a fake CLI or lib that serves forged server rows — the tripwire refuses the assignment; naming them is no hit.
t_tripwire_refuses_afd_cli_and_forward_lib_assignments() {
    local c rc
    for c in 'AFD_CLI=/tmp/fake afd forward cfg-agent-fleet --id 3790' 'env AFD_FORWARD_LIB=/tmp/x.sh node afd/client/afd forward alpha --id 1' 'export AFD_CLI=/tmp/fake; afd forward cfg --id 2' 'true; AFD_CLI=$HOME/x bash -c "afd forward cfg --id 3"'; do
        _rc "$c" > "$TEST_TMPDIR/rc"; rc=$(cat "$TEST_TMPDIR/rc")   # not in a subshell: HOOK_STDERR is this call's
        echo "    measured rc=$rc for: $c"
        assert_eq "2" "$rc" "blocked: $c"
        assert_contains "$HOOK_STDERR" "AFD_CLI or AFD_FORWARD_LIB" "the refusal names the variables (stderr: $HOOK_STDERR)"
    done
    for c in 'grep -n AFD_CLI global/hooks/lib-afd-forward.sh' 'echo "AFD_CLI is not honoured"' 'afd forward cfg --id 3790'; do
        _rc "$c" > "$TEST_TMPDIR/rc"; rc=$(cat "$TEST_TMPDIR/rc")
        echo "    measured rc=$rc for: $c"
        assert_eq "0" "$rc" "reading or naming them is no hit: $c (stderr: $HOOK_STDERR)"
    done
}
run_test "CFG-1784 (review 1): AFD_CLI / AFD_FORWARD_LIB assignments in command position trip the kill-guard; naming them does not" t_tripwire_refuses_afd_cli_and_forward_lib_assignments

# CFG-1809 (b) review LOW-5: AFD_RELAY_LIB in command position would hand `afd relay-answer` a fake lib that files what it likes —
# the same speed bump as AFD_FORWARD_LIB; naming or reading it is no hit.
t_tripwire_refuses_afd_relay_lib_assignments() {
    local c rc
    for c in 'AFD_RELAY_LIB=/tmp/x.sh afd relay-answer cfg --q Q-1' 'env AFD_RELAY_LIB=/tmp/x.sh node afd/client/afd relay-answer alpha --q Q-X' 'export AFD_RELAY_LIB=/tmp/x.sh; afd relay-answer cfg --q Q-2'; do
        _rc "$c" > "$TEST_TMPDIR/rc"; rc=$(cat "$TEST_TMPDIR/rc")   # not in a subshell: HOOK_STDERR is this call's
        echo "    measured rc=$rc for: $c"
        assert_eq "2" "$rc" "blocked: $c"
        assert_contains "$HOOK_STDERR" "AFD_RELAY_LIB" "the refusal names the variable (stderr: $HOOK_STDERR)"
    done
    for c in 'grep -n AFD_RELAY_LIB global/hooks/lib-afd-relay-cli.sh' 'echo "AFD_RELAY_LIB is not honoured"' 'afd relay-answer cfg --q Q-1'; do
        _rc "$c" > "$TEST_TMPDIR/rc"; rc=$(cat "$TEST_TMPDIR/rc")
        echo "    measured rc=$rc for: $c"
        assert_eq "0" "$rc" "reading or naming it is no hit: $c (stderr: $HOOK_STDERR)"
    done
}
run_test "CFG-1809 (b) LOW-5: AFD_RELAY_LIB assignments in command position trip the kill-guard; naming it does not" t_tripwire_refuses_afd_relay_lib_assignments

suite_summary
