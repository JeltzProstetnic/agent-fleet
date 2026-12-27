#!/usr/bin/env bash
# test-box-stop.sh — CFG-1791: when a subagent stops, ro-box-reap.sh (SubagentStop, through safe-run) STOPS the named
# build box that agent worked in (`testbox.sh stop`, never rm), unless another live agent still uses it.
#
# 2026-12-26 19:04 on the Z8: the user's inotify instances were exhausted (125 of 128), mostly by the pasta helpers of
# 62 running fleet-testbox containers, 38 of them builder/review boxes 1–4 days old whose agents had long finished.
# The gate (lib-agent-gate.sh bash_mode) records which agent ran a command in which box:
# $TESTBOX_STATE_DIR/agents/<box>/<agent_id>, touched on every call; this hook reads it.
source "$(dirname "$0")/test-helpers.sh"

HOOK="$REPO_ROOT/global/hooks/ro-box-reap.sh"

suite_header "ro-box-reap.sh: a finished agent's named box is stopped (CFG-1791)"

_env() {
    STATE="$TEST_TMPDIR/boxes"; LOG="$TEST_TMPDIR/calls"; FAKE="$TEST_TMPDIR/testbox.sh"
    mkdir -p "$STATE"; : > "$LOG"
    printf '#!/usr/bin/env bash\necho "$*" >> "$RB_LOG"\nexit 0\n' > "$FAKE"; chmod +x "$FAKE"
}
_box() { printf '{"name":"%s","container":"fleet-box-%s","worktree":"/w/%s"}\n' "$1" "$1" "$1" > "$STATE/$1.json"; }
_use() { mkdir -p "$STATE/agents/$1"; printf 'sess' > "$STATE/agents/$1/$2"; [[ -n "${3:-}" ]] && touch -d "$3" "$STATE/agents/$1/$2"; return 0; }
_stop() {   # <agent_id> — the SubagentStop payload, synchronous
    RC=0; printf '{"hook_event_name":"SubagentStop","agent_id":"%s","session_id":"s"}' "$1" \
        | RB_LOG="$LOG" TESTBOX_STATE_DIR="$STATE" RO_REAP_TESTBOX="$FAKE" RO_REAP_SYNC=1 \
          RO_REAP_CC_VERSION="${CCV:-2.1.348}" bash "$HOOK" || RC=$?
    CALLS="$(tr '\n' ';' < "$LOG")"
}

t_stops_on_handback() {
    _env; _box cfg9; _use cfg9 agentA
    _stop agentA
    assert_eq 0 "$RC" "exit 0"
    assert_eq "stop cfg9;" "$CALLS" "the box the agent worked in is stopped, nothing else called ($CALLS)"
    assert_file_exists "$STATE/cfg9.json" "its registry entry stays"
    assert_file_not_exists "$STATE/agents/cfg9/agentA" "the agent's own use mark is gone"
}
run_test "a finished agent's named box is stopped (testbox stop, never rm)" t_stops_on_handback

t_other_live_agent_keeps_it() {
    _env; _box cfg9; _use cfg9 agentA; _use cfg9 agentB
    _stop agentA
    assert_eq "" "$CALLS" "another agent used the box recently: nothing stopped ($CALLS)"
    assert_file_exists "$STATE/agents/cfg9/agentB" "the other agent's mark stays"
    _stop agentB
    assert_eq "stop cfg9;" "$CALLS" "when the last agent stops, the box is stopped ($CALLS)"
}
run_test "not stopped while another live agent uses the box" t_other_live_agent_keeps_it

t_stale_mark_is_no_live_agent() {
    _env; _box cfg9; _use cfg9 agentA; _use cfg9 deadC "7 hours ago"
    _stop agentA
    assert_eq "stop cfg9;" "$CALLS" "a mark untouched for 7 h (default window 6 h) is no live agent ($CALLS)"
    _env; _box cfg9; _use cfg9 agentA; _use cfg9 deadC "2 hours ago"
    RO_REAP_LIVE_MIN=60 _stop agentA
    assert_eq "stop cfg9;" "$CALLS" "RO_REAP_LIVE_MIN sets the window ($CALLS)"
}
run_test "a use mark older than the live window does not keep the box running" t_stale_mark_is_no_live_agent

t_never_another_agents_box() {
    _env; _box cfg9; _box other; _use cfg9 agentA; _use other agentC
    _stop agentA
    assert_not_contains "$CALLS" "other" "another agent's box is never touched ($CALLS)"
    assert_file_exists "$STATE/agents/other/agentC" "nor its mark"
    _env; _box other; _use other agentC
    _stop agentZ
    assert_eq "" "$CALLS" "an agent that used no box: nothing called ($CALLS)"
}
run_test "never touches another agent's box" t_never_another_agents_box

t_old_claude_code_stops_nothing() {
    local v
    for v in 2.1.280 2.1.310 garbage; do
        _env; _box cfg9; _use cfg9 agentA
        CCV=$v _stop agentA
        assert_eq "" "$CALLS" "Claude Code $v: nothing stopped (SubagentStop may fire for a running agent)"
        assert_file_exists "$STATE/agents/cfg9/agentA" "… and the use mark is kept ($v)"
    done
}
run_test "Claude Code before 2.1.311: nothing stopped, nothing changed" t_old_claude_code_stops_nothing

t_unregistered_or_ro_box_not_stopped() {
    _env; _use gone agentA
    _stop agentA
    assert_eq "" "$CALLS" "a box no longer in the registry is not stopped ($CALLS)"
    _env; _box ro-agentA; _use ro-agentA agentA
    _stop agentA
    assert_eq "rm ro-agentA;" "$CALLS" "a read-only box is removed as before, never through the stop path ($CALLS)"
}
run_test "an unregistered box is not stopped; a read-only box keeps its removal" t_unregistered_or_ro_box_not_stopped

t_bad_ids_ignored() {
    _env; _box cfg9; _use cfg9 agentA
    RC=0; printf '{"agent_id":"../cfg9/agentA"}' | RB_LOG="$LOG" TESTBOX_STATE_DIR="$STATE" RO_REAP_TESTBOX="$FAKE" \
        RO_REAP_SYNC=1 RO_REAP_CC_VERSION=2.1.348 bash "$HOOK" || RC=$?
    assert_eq 0 "$RC" "exit 0"
    assert_eq "" "$(cat "$LOG")" "an agent id with path characters is ignored"
}
run_test "an agent id that is not [A-Za-z0-9_-]+ is ignored" t_bad_ids_ignored

t_background_by_default() {
    _env; _box cfg9; _use cfg9 agentA
    RC=0; printf '{"agent_id":"agentA"}' | RB_LOG="$LOG" TESTBOX_STATE_DIR="$STATE" RO_REAP_TESTBOX="$FAKE" \
        RO_REAP_CC_VERSION=2.1.348 bash "$HOOK" || RC=$?
    local i; for i in $(seq 1 50); do [[ -s "$LOG" ]] && break; sleep 0.1; done
    assert_eq 0 "$RC" "exit 0 at once"
    assert_eq "stop cfg9" "$(cat "$LOG")" "the stop runs in the background"
}
run_test "default mode stops in the background" t_background_by_default

suite_summary
