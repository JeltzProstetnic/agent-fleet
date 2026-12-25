#!/usr/bin/env bash
# Benchmark tests for setup/scripts/fleet-session.sh and remote-session.sh (CFG-1738): each `fleet-session.sh` call took
# 6-8 s on a host with ~10 sessions — a python start per live session and per field, and a root probe (wsl.exe -u root) per
# ancestor of the caller. Hermetic: a fixture /proc with 10 fake claudes (lib-remote-session-fixture.sh, Layer A), 300 other
# processes, a fixture registry and transcripts; `python3` on PATH is a wrapper that counts its starts; RS_WSL=1 with a root
# stub that counts its probe calls. No real session is read or typed into. Prints the measured time of every call.
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/lib-remote-session-fixture.sh"

FS="$REPO_ROOT/setup/scripts/fleet-session.sh"
N=10   # live sessions
suite_header "fleet-session.sh / remote-session.sh — one /proc sweep, one python, few probes per call (CFG-1738)"

p_setup() {
    a_setup
    export HOME="$TEST_TMPDIR/home"; mkdir -p "$HOME/.claude/logs"
    export RS_REGISTRY="$TEST_TMPDIR/registry.md" RS_GATE_LOG="$TEST_TMPDIR/gate.log" FLEET_SESSION_SIDECARS="$TEST_TMPDIR/side"
    export FLEET_SESSION_CONF="$TEST_TMPDIR/none.conf" RS_POLL=0.1
    mkdir -p "$FLEET_SESSION_SIDECARS" "$CC/projects/-x"
    { echo "| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |"
      echo "|---|---|---|---|---|---|---|---|---|"; } > "$RS_REGISTRY"
    local i p
    P_PIDS=()
    for (( i = 0; i < N; i++ )); do
        echo "| proj$i | P2 | — | \`~/proj$i\` | | x | code | active | |" >> "$RS_REGISTRY"
        mkdir -p "$HOME/proj$i"
        p=$(a_spawn_in "$CC" claude "/dev/pts/$(( 40 + i ))" "$HOME/proj$i" claude); P_PIDS+=("$p")
        printf '{"pid":%s,"sessionId":"sid-%s","cwd":"%s","status":"idle","kind":"interactive","entrypoint":"cli"}\n' \
            "$p" "$p" "$HOME/proj$i" > "$CC/sessions/$p.json"
        printf '{"pct": %d}\n' "$(( 10 + i ))" > "$FLEET_SESSION_SIDECARS/.context-budget-sid-$p.json"
        t_user "$CC/projects/-x/sid-$p.jsonl" "how is it going"; t_text "$CC/projects/-x/sid-$p.jsonl" "Reply from proj$i."; t_end "$CC/projects/-x/sid-$p.jsonl"
    done
    for (( i = 0; i < 300; i++ )); do   # the rest of a real /proc: shells, daemons — never a claude
        p=$(( 900000 + i )); mkdir -p "$PROC/$p"; echo bash > "$PROC/$p/comm"; echo "$p (bash) S 1 0 0" > "$PROC/$p/stat"
        printf 'bash\0-l\0' > "$PROC/$p/cmdline"; printf 'PWD=/tmp\0' > "$PROC/$p/environ"
    done
    # the caller's ancestry: six non-claude processes above the calling shell (a brain's bash, its tmux, …) — dead fixture pids
    for (( i = 0; i < 6; i++ )); do p=$(( 910000 + i ))
        mkdir -p "$PROC/$p"; echo bash > "$PROC/$p/comm"; echo "$p (bash) S $(( i == 5 ? 1 : p + 1 )) 0 0" > "$PROC/$p/stat"
    done
    export RS_START_PID=910000
    # python3 on PATH counts its starts
    mkdir -p "$TEST_TMPDIR/pybin"; PYCOUNT="$TEST_TMPDIR/py.count"; : > "$PYCOUNT"
    P_PY=$(command -v python3)
    printf '#!/usr/bin/env bash\necho x >> "%s"\nexec %s "$@"\n' "$PYCOUNT" "$P_PY" > "$TEST_TMPDIR/pybin/python3"
    chmod +x "$TEST_TMPDIR/pybin/python3"; export PATH="$TEST_TMPDIR/pybin:$PATH"
    # WSL: every ptrace-gated read goes through the root probe; here the real tty-probe.py on the fixture /proc, counted
    PROBECOUNT="$TEST_TMPDIR/probe.count"; : > "$PROBECOUNT"
    printf '#!/usr/bin/env bash\necho "$2" >> "%s"\nTTY_PROBE_PROC="%s" exec %s "$@"\n' "$PROBECOUNT" "$PROC" "$P_PY" > "$TEST_TMPDIR/root-count"
    chmod +x "$TEST_TMPDIR/root-count"
    export RS_WSL=1 RS_INJECT="$TEST_TMPDIR/root-count"
}
p_teardown() { unset RS_REGISTRY RS_GATE_LOG FLEET_SESSION_SIDECARS FLEET_SESSION_CONF RS_POLL RS_START_PID; a_teardown; }

# p_time <label> <cmd…> — runs it; RC, OUT, MS (wall time), PY (python starts), PROBES (root probe calls); prints the measurement
p_time() {
    local label="$1" t0 t1; shift
    : > "$PYCOUNT"; : > "$PROBECOUNT"
    t0=$(date +%s%N); RC=0; OUT=$("$@" 2> "$TEST_TMPDIR/err") || RC=$?; t1=$(date +%s%N)
    MS=$(( (t1 - t0) / 1000000 )); PY=$(wc -l < "$PYCOUNT"); PROBES=$(wc -l < "$PROBECOUNT")
    printf '    measured %-22s %5d ms, %2d python starts, %2d root probes (rc %s)\n' "$label:" "$MS" "$PY" "$PROBES" "$RC"
}

test_list() {
    p_setup
    p_time "list" bash "$FS" list
    assert_eq 0 "$RC" "list exits 0"
    assert_eq "$N" "$(grep -c ': idle, pid ' <<< "$OUT")" "every live session listed"
    assert_contains "$OUT" "proj3: idle, pid ${P_PIDS[3]}, context 13 %" "with its context %"
    assert_eq 1 "$PY" "ONE python start for $N sessions (measured $PY)"
    assert_eq 0 "$PROBES" "no root probe (measured $PROBES)"
    p_teardown
}
run_test "list: $N sessions in one python start, no probe" test_list

test_read() {
    p_setup
    p_time "read proj7" bash "$FS" read proj7
    assert_eq 0 "$RC" "read exits 0"
    assert_eq "Reply from proj7." "$OUT" "the reply"
    assert_eq 2 "$PY" "two python starts: every record, then the reply judge (measured $PY)"
    p_teardown
}
run_test "read: two python starts (records, reply judge)" test_read

test_caller_on_wsl() {
    p_setup
    local cl sh out
    cl=$(a_spawn claude /dev/pts/60 "$HOME/proj0" claude)
    sh=$(a_spawn bash /dev/pts/60 "$HOME/proj0" bash "$cl"); echo "$sh (bash) S 910000 0 0" > "$PROC/$sh/stat"
    echo "910005 (bash) S $cl 0 0" > "$PROC/910005/stat"   # the six non-claude ancestors sit between the shell and the claude
    : > "$PROBECOUNT"; out=$(RS_START_PID="$sh" rs_caller_pid)
    assert_eq "$cl" "$out" "the launching claude is still found through the probe"
    assert_eq 1 "$(wc -l < "$PROBECOUNT")" "with ONE probe: only the ancestor named claude is probed"
    p_teardown
}
run_test "caller pid on WSL: found through one probe, its non-claude ancestors unprobed" test_caller_on_wsl

test_send_resolve() {
    p_setup
    local i
    p_time "send proj4 (dry-run)" bash "$RS" proj4 send "hello" --ordered "say hello" --dry-run
    assert_eq 0 "$RC" "the dry run passes resolve + guard (err: $(cat "$TEST_TMPDIR/err"))"
    assert_contains "$OUT" "${P_PIDS[4]}" "the plan names the resolved pid"
    assert_eq 0 "$PY" "no python start: every record is flat, so its cwd is read in bash (CFG-1765; measured $PY)"
    assert_eq 2 "$PROBES" "two root probes, both for the target (inspect + sharers); none for the caller's six non-claude ancestors, none again for tty and cwd (measured $PROBES)"
    # two records bash cannot read (a nested value: rs_record_plain refuses the shape) — every such record's cwd in ONE python
    # for the call (CFG-1738), never one per session (batch 5: the two tickets' mechanisms folded)
    for i in 8 9; do
        printf '{"pid":%s,"sessionId":"sid-%s","cwd":"%s","status":"idle","kind":"interactive","entrypoint":"cli","meta":{"nested":true}}\n' \
            "${P_PIDS[i]}" "${P_PIDS[i]}" "$HOME/proj$i" > "$CC/sessions/${P_PIDS[i]}.json"
    done
    p_time "send proj4, 2 nested recs" bash "$RS" proj4 send "hello" --ordered "say hello" --dry-run
    assert_eq 0 "$RC" "still resolved with two nested records among the live sessions (err: $(cat "$TEST_TMPDIR/err"))"
    assert_contains "$OUT" "${P_PIDS[4]}" "the same pid"
    assert_eq 1 "$PY" "ONE python start reads the cwd of both nested records (CFG-1738; measured $PY)"
    p_teardown
}
run_test "send's resolve + guard: no python for flat records, one for all the records bash cannot read, root probes only for the target" test_send_resolve

test_budget() {
    p_setup
    local worst=0 v
    for v in list "read proj2"; do
        # shellcheck disable=SC2086
        p_time "$v" bash "$FS" $v; (( MS > worst )) && worst=$MS
    done
    assert_eq 1 "$(( worst < 1000 ))" "list and read under 1 s with $N sessions (worst ${worst} ms)"
    p_teardown
}
run_test "time budget: list and read < 1 s" test_budget

suite_summary
