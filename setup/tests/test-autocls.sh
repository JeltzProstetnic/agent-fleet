#!/usr/bin/env bash
# Tests for global/hooks/lib-autocls.sh — AFOS's automatic cls, the session's own side (CFG-1242 S2). AFOS types nothing
# (the typing gate, CFG-1028, takes no advance consent such as a Settings switch): it writes a flag per session,
# $AUTOCLS_STATE_DIR/<claude pid>, and the session's own hooks act on it — context-budget.sh (UserPromptSubmit) says
# AUTO_CLS_DUE / AUTO_CLS_POSTPONED once, afd-idle-wake.sh (the Stop hook's idle waiter) wakes an idle session with
# AUTO_CLS_DUE (exit 2), and the shutdown-follow watcher's `startup` after /clear is covered in test-shutdown-follow.sh.
# Every case runs in a temp HOME with real hook payloads (UserPromptSubmit / Stop JSON as Claude Code sends them), a
# fixed claude pid (CARE_CLAUDE_PID / AFD_IDLE_PARENT_PID) and a fixture session record: no real ~/.afd-autocls.d,
# sidecar, record or session is read or written.
source "$(dirname "$0")/test-helpers.sh"

LIB="$REPO_ROOT/global/hooks/lib-autocls.sh"
PROMPT_HOOK="$REPO_ROOT/global/hooks/context-budget.sh"
WAKE_HOOK="$REPO_ROOT/global/hooks/afd-idle-wake.sh"

suite_header "lib-autocls.sh: AFOS's automatic cls reaches the session through its own hooks (CFG-1242 S2)"

setup_env() {
    export HOME="$TEST_TMPDIR/home"
    export AUTOCLS_STATE_DIR="$HOME/.afd-autocls.d"
    export CLAUDE_CONFIG_DIR="$HOME/cc"
    export CARE_CLAUDE_PID=$$ AFD_IDLE_PARENT_PID=$$     # the test shell stands in for the Claude Code process
    export AFD_MSG_DIR="$HOME/.afd-msgs" AFD_IDLE_POLL=1 AFD_IDLE_MAX=5
    unset AFD_PROJECT_ROOTS CARE_FILE CHECKPOINT_MARKER
    mkdir -p "$HOME/.local/bin" "$HOME/.claude" "$HOME/cc/sessions" "$HOME/proj-a" "$AUTOCLS_STATE_DIR"
    git -C "$HOME/proj-a" init -q
    printf '#!/usr/bin/env bash\nexit 0\n' > "$HOME/.local/bin/afd"; chmod +x "$HOME/.local/bin/afd"   # a mock afd: no messages
    SIDECAR="$HOME/.claude/.context-budget-s1.json"
    printf '{"pct":83,"remaining":17,"size":1000000,"used_k":830}' > "$SIDECAR"
    FLAG="$AUTOCLS_STATE_DIR/$$"
}
# flag <state> [key=value…] — the flag as AFOS writes it (aos/autocls.py): key=value lines
flag() { local s="$1"; shift; printf 'state=%s\nsid=s1\npct=83\nreason=countdown\nat=1796000000\nends=\nturn_at=\npostponed=0\nwoken_at=\n' "$s" > "$FLAG"; local kv; for kv in "$@"; do sed -i "s/^${kv%%=*}=.*/$kv/" "$FLAG"; done; }
fval() { sed -n "s/^$1=//p" "$FLAG" 2>/dev/null; }
record() { printf '{"pid":%s,"sessionId":"s1","status":"%s","statusUpdatedAt":1796000000000}' "$$" "$1" > "$HOME/cc/sessions/$$.json"; }
prompt_json() { printf '{"hook_event_name":"UserPromptSubmit","session_id":"%s","cwd":"%s","prompt":"%s"}' "${1:-s1}" "$HOME/proj-a" "${2:-hello}"; }
stop_json() { printf '{"hook_event_name":"Stop","session_id":"%s","cwd":"%s"}' "${1:-s1}" "$HOME/proj-a"; }
run_prompt() { OUT=$(prompt_json "$@" | bash "$PROMPT_HOOK" 2>/dev/null); }
# run_waiter [sid] — the Stop hook's waiter in the foreground; RC, ERR, TOOK
run_waiter() { local t0=$SECONDS; RC=0; ERR=$(stop_json "$@" | bash "$WAKE_HOOK" 2>&1 >/dev/null) || RC=$?; TOOK=$(( SECONDS - t0 )); }

# ---- the lib itself ----
test_lib_round_trip() {
    setup_env
    ( source "$LIB"; autocls_paths
      AC_STATE=due AC_SID=s1 AC_PCT=83 AC_REASON=idle AC_AT=1 AC_ENDS="" AC_TURN_AT="" AC_POSTPONED=0 AC_WOKEN_AT=""
      autocls_write "$$" || exit 1
      AC_STATE=""; autocls_read "$$" || exit 2
      [[ "$AC_STATE" == due && "$AC_REASON" == idle && "$AC_PCT" == 83 ]] || exit 3
      autocls_read 99999 && exit 4
      exit 0 ); local rc=$?
    echo "    write → read → unknown pid: rc $rc; file: $(tr '\n' ' ' < "$FLAG")"
    assert_eq "0" "$rc" "the flag round-trips through the lib (rc $rc)"
    assert_eq "due" "$(fval state)" "state=due on disk"
}
run_test "lib: a flag is written atomically and read back by key" test_lib_round_trip

test_lib_fast_path_without_state() {
    setup_env; rmdir "$AUTOCLS_STATE_DIR"
    local o
    o=$( source "$LIB"; autocls_prompt_check s1; echo "line=[$AUTOCLS_LINE]"; autocls_wake_check s1 "$(date +%s)" "$$" && echo wake || echo nowake )
    echo "    $o"
    assert_contains "$o" "line=[]" "no state dir: nothing said"
    assert_contains "$o" "nowake" "no state dir: no wake"
}
run_test "lib: without a state dir the checks say nothing (pure bash fast path)" test_lib_fast_path_without_state

# ---- the prompt hook (context-budget.sh) ----
test_prompt_no_flag_unchanged() {
    setup_env
    run_prompt
    echo "    $OUT"
    assert_contains "$OUT" "CONTEXT_BUDGET: 83%" "the budget line is still there"
    assert_not_contains "$OUT" "AUTO_CLS" "no flag: no AUTO_CLS line"
}
run_test "prompt hook: no flag → no AUTO_CLS line, the rest unchanged" test_prompt_no_flag_unchanged

test_prompt_due_said_once_then_running() {
    setup_env; flag due reason=idle
    run_prompt; local o1="$OUT"; local s1; s1=$(fval state)
    run_prompt; local o2="$OUT"
    echo "    1st: $(grep -o 'AUTO_CLS_DUE[^|]*' <<< "$o1" | head -c 160)… → state $s1; 2nd: $(grep -c AUTO_CLS <<< "$o2") AUTO_CLS line(s)"
    assert_contains "$o1" "AUTO_CLS_DUE: context at 83 %" "the due cls is said with the context share"
    assert_contains "$o1" "idle more than 15 min" "and its reason"
    assert_contains "$o1" "FULL cls checklist" "and what to do: the full cls"
    assert_contains "$o1" "handover" "a message that arrived with it goes into the handover"
    assert_eq "running" "$s1" "the flag turns running: said once"
    assert_not_contains "$o2" "AUTO_CLS" "not said again on the next prompt"
}
run_test "prompt hook: a due flag → AUTO_CLS_DUE once, then the flag is running" test_prompt_due_said_once_then_running

test_prompt_other_sid_removes_flag() {
    setup_env; flag due sid=s-old
    run_prompt s1
    echo "    flag for s-old, prompt of s1: $( [[ -e $FLAG ]] && echo kept || echo removed ); AUTO_CLS: $(grep -c AUTO_CLS <<< "$OUT")"
    assert_file_not_exists "$FLAG" "a flag of another session id (the cls happened, the session was cleared) is removed"
    assert_not_contains "$OUT" "AUTO_CLS" "and nothing is said"
}
run_test "prompt hook: a flag of a former session id is removed, nothing said" test_prompt_other_sid_removes_flag

test_prompt_postponed_stamps_the_turn() {
    setup_env; flag postponed postponed=1
    local before; before=$(date +%s)
    run_prompt; local o1="$OUT" t; t=$(fval turn_at)
    run_prompt; local o2="$OUT"
    echo "    1st: $(grep -o 'AUTO_CLS_POSTPONED[^|]*' <<< "$o1" | head -c 120)… turn_at=$t (now $before); 2nd: $(grep -c AUTO_CLS <<< "$o2") line(s), turn_at $(fval turn_at)"
    assert_contains "$o1" "AUTO_CLS_POSTPONED" "the postponed cls is announced for this turn"
    assert_contains "$o1" "end of this turn" "as due at the end of this turn"
    [[ "$t" =~ ^[0-9]+$ ]] && (( t >= before )) && ok=0 || ok=1
    assert_eq "0" "$ok" "the turn's start is stamped (turn_at=$t)"
    assert_eq "postponed" "$(fval state)" "the state stays postponed: the waiter at the turn's end turns it due"
    assert_not_contains "$o2" "AUTO_CLS" "a second prompt in the same turn window says nothing more"
    assert_eq "$t" "$(fval turn_at)" "and keeps the first stamp"
}
run_test "prompt hook: a postponed flag → AUTO_CLS_POSTPONED once, the turn's start stamped" test_prompt_postponed_stamps_the_turn

test_prompt_woken_turns_running_silently() {
    setup_env; flag woken woken_at=1796000001
    run_prompt
    echo "    woken → $(fval state); AUTO_CLS lines: $(grep -c AUTO_CLS <<< "$OUT")"
    assert_eq "running" "$(fval state)" "the wake turn marks the flag running"
    assert_not_contains "$OUT" "AUTO_CLS" "the wake's own line said it; the prompt hook adds nothing"
}
run_test "prompt hook: a woken flag turns running, nothing said twice" test_prompt_woken_turns_running_silently

# ---- the idle waiter (afd-idle-wake.sh) ----
test_waiter_due_idle_wakes() {
    setup_env; record idle; flag due reason=countdown
    run_waiter
    echo "    rc $RC in ${TOOK}s; state $(fval state); stderr: $(head -c 200 <<< "$ERR")"
    assert_eq "2" "$RC" "exit 2 wakes the idle session"
    assert_contains "$ERR" "AUTO_CLS_DUE: context at 83 %" "with the due line"
    assert_contains "$ERR" "10-second countdown" "and its reason"
    assert_eq "woken" "$(fval state)" "the flag turns woken"
    [[ $TOOK -le 3 ]] && ok=0 || ok=1
    assert_eq "0" "$ok" "woken within a few seconds (took ${TOOK}s)"
}
run_test "waiter: a due flag wakes the idle session with AUTO_CLS_DUE and marks it woken" test_waiter_due_idle_wakes

test_waiter_due_busy_waits() {
    setup_env; record busy; flag due
    run_waiter
    echo "    record busy: rc $RC after ${TOOK}s; state $(fval state)"
    assert_eq "0" "$RC" "a busy session is not woken mid-turn (the next turn's waiter does it)"
    assert_eq "due" "$(fval state)" "the flag stays due"
}
run_test "waiter: a due flag never wakes a busy session" test_waiter_due_busy_waits

test_waiter_due_waiting_at_a_dialog_waits() {
    setup_env; record waiting; flag due
    run_waiter
    echo "    record waiting: rc $RC; state $(fval state)"
    assert_eq "0" "$RC" "a session at a dialog is not woken (Enter would answer the dialog)"
}
run_test "waiter: a due flag never wakes a session waiting at a dialog" test_waiter_due_waiting_at_a_dialog_waits

test_waiter_postponed_turn_over_wakes() {
    setup_env; record idle; flag postponed postponed=1 "turn_at=$(( $(date +%s) - 5 ))"
    run_waiter
    echo "    postponed, the turn started 5 s before this waiter: rc $RC; state $(fval state) reason $(fval reason)"
    assert_eq "2" "$RC" "the waiter started at the postponed turn's end wakes"
    assert_contains "$ERR" "AUTO_CLS_DUE" "with the due line"
    assert_contains "$ERR" "postponed once" "naming the postponement"
    assert_eq "woken" "$(fval state)" "due, then woken"
}
run_test "waiter: a postponed flag whose turn started before this waiter → due → wake" test_waiter_postponed_turn_over_wakes

test_waiter_postponed_turn_started_later_waits() {
    setup_env; record idle; flag postponed postponed=1
    ( sleep 1; sed -i "s/^turn_at=.*/turn_at=$(( $(date +%s) + 2 ))/" "$FLAG" ) &   # the NEXT turn starts after this waiter did
    run_waiter; wait
    echo "    the turn stamped after this waiter started: rc $RC; state $(fval state)"
    assert_eq "0" "$RC" "the older waiter (alive through the turn) does not wake mid-turn"
    assert_eq "postponed" "$(fval state)" "the flag stays postponed for the next waiter"
}
run_test "waiter: a postponed turn that began after this waiter started is not its business" test_waiter_postponed_turn_started_later_waits

test_waiter_woken_or_running_no_second_wake() {
    setup_env; record idle
    flag woken; run_waiter; local r1=$RC
    flag running; run_waiter; local r2=$RC
    flag countdown "ends=$(( $(date +%s) + 60 ))"; run_waiter; local r3=$RC
    echo "    woken rc $r1, running rc $r2, countdown rc $r3"
    assert_eq "0" "$r1" "woken: no second wake"
    assert_eq "0" "$r2" "running: no second wake"
    assert_eq "0" "$r3" "countdown: AFOS's clock, not the hooks' — no wake"
}
run_test "waiter: woken, running and countdown flags wake nothing" test_waiter_woken_or_running_no_second_wake

test_waiter_other_sid_removes_flag() {
    setup_env; record idle; flag due sid=s-old
    run_waiter s1
    echo "    flag for s-old, waiter of s1: rc $RC, flag $( [[ -e $FLAG ]] && echo kept || echo removed )"
    assert_eq "0" "$RC" "no wake for a former session's flag"
    assert_file_not_exists "$FLAG" "it is removed"
}
run_test "waiter: a flag of a former session id is removed, no wake" test_waiter_other_sid_removes_flag

suite_summary
