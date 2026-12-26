#!/usr/bin/env bash
# Tests for setup/scripts/lib-rs-wait.py (CFG-1775): the wait Claude Code draws when a turn ends with work still running — the
# background-agent wait ("✻ Waiting for N background agent(s) to finish": a session sat on it unreachable for 50 min on 2026-12-25)
# beside CFG-1752's workflow wait, read from a pane capture. The agent-wait fixture is COMPOSED (fixtures/cfg1775/README.md says
# from what); the running-turn and prompt screens it is held against are real 2.1.348 captures.
source "$(dirname "$0")/test-helpers.sh"

LIB="$REPO_ROOT/setup/scripts/lib-rs-wait.py"
SCREEN="$REPO_ROOT/setup/scripts/lib-rs-screen.py"
FX="$REPO_ROOT/setup/tests/fixtures/cfg1775"
FX1752="$REPO_ROOT/setup/tests/fixtures/cfg1752"
FX348="$REPO_ROOT/setup/tests/fixtures/cc348"
R80="────────────────────────────────────────────────────────────────────────────────"
WAIT2="✻ Waiting for 2 background agents to finish"
ROWS=("  ⏵⏵ auto mode on · 2 background tasks · ↓ to manage" "" "  ● main" "  ◯ fable            Watching the gate log… 1h 31m 5s · ↓ 270.5k tokens" "  ◯ general-purpose  Build another feature…     12s · ↓ 272.5k tokens")

suite_header "lib-rs-wait.py (CFG-1775: the background-agent wait on the screen, beside the workflow wait)"

# w_run <verb> [line…] — "<rc>|<line 1>|<line 2>" of the verb on the given rows (or on stdin when none)
w_run() { local v="$1" rc=0 out; shift; if (( $# )); then out=$(printf '%s\n' "$@" | python3 -I "$LIB" "$v" 2>&1) || rc=$?; else out=$(python3 -I "$LIB" "$v" 2>&1) || rc=$?; fi; echo "$rc|$(sed -n 1p <<<"$out")|$(sed -n 2p <<<"$out")"; }

t_agents_on_the_composed_screen() {
    local r
    r=$(w_run agents < "$FX/agent-wait.txt")
    assert_eq "0|$WAIT2|"'{"kind": "agents", "count": 2, "oldest": "1h31m5s"}' "$r" "agents: 0, the wait line, the count from it and the longest agent runtime without spaces"
    r=$(w_run wait < "$FX/agent-wait.txt")
    assert_eq "0|$WAIT2|"'{"kind": "agents", "count": 2, "oldest": "1h31m5s"}' "$r" "wait: the same for the agent wait"
    r=$(sed 's/2 background agents/1 background agent/' "$FX/agent-wait.txt" | w_run agents)
    assert_eq "0|✻ Waiting for 1 background agent to finish|"'{"kind": "agents", "count": 1, "oldest": "1h31m5s"}' "$r" "the singular form (the real 2026-12-09 console entry's wording)"
    local rc=0; python3 -I "$SCREEN" workflow < "$FX/agent-wait.txt" >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "lib-rs-screen.py workflow refuses it: not a workflow wait"
    rc=0; python3 -I "$SCREEN" dialog < "$FX/agent-wait.txt" >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "and shows no dialog"
}
run_test "CFG-1775: agents / wait on the composed screen — the wait line, count 2, oldest 1h31m5s; singular form; no workflow, no dialog" t_agents_on_the_composed_screen

t_wait_answers_the_workflow_wait_too() {
    local r want
    want=$(python3 -I "$SCREEN" workflow < "$FX1752/workflow-wait.txt")
    r=$(w_run wait < "$FX1752/workflow-wait.txt")
    assert_eq "0|$(sed -n 1p <<<"$want")|$(sed -n 2p <<<"$want")" "$r" "wait on the workflow screen: lib-rs-screen.py workflow's two lines, unchanged"
    assert_contains "$r" '"kind": "workflow"' "kind workflow"
    r=$(w_run agents < "$FX1752/workflow-wait.txt")
    assert_eq "1||" "$r" "agents on the workflow screen: 1"
}
run_test "CFG-1775: wait is ONE call for both kinds — the workflow screen answers as lib-rs-screen.py workflow does; agents refuses it" t_wait_answers_the_workflow_wait_too

t_refusals() {
    local r
    r=$(w_run agents < "$FX348/prompt.txt"); assert_eq "1||" "$r" "the plain 2.1.348 prompt: 1"
    r=$(w_run wait < "$FX348/prompt.txt"); assert_eq "1||" "$r" "wait on it: 1"
    r=$(w_run agents < "$FX1752/running-turn-cc348.txt"); assert_eq "1||" "$r" "a running turn (spinner, esc hint): 1"
    r=$(w_run agents < "$FX1752/running-turn-cc348-real.txt"); assert_eq "1||" "$r" "the REAL running-turn capture with its agent rows: 1 (no wait line)"
    r=$(w_run agents < "$FX348/permission-bash.txt"); assert_eq "1||" "$r" "a permission dialog: 1"
    r=$(w_run agents "$WAIT2" "✽ Orchestrating… (23m 23s · ↓ 13.5k tokens · thought for 5s)" "$R80" "❯" "$R80" "${ROWS[@]}")
    assert_eq "1||" "$r" "a spinner line with a running timer under the wait line: a turn runs, the line is history"
    r=$(w_run agents "$WAIT2" "● step 1" "● step 2" "● step 3" "● step 4" "● step 5" "● step 6" "● step 7" "$R80" "❯" "$R80" "${ROWS[@]}")
    assert_eq "1||" "$r" "the wait line 9 rows above the box: scrolled up, an old line"
    r=$(w_run agents "$WAIT2" "● step 1" "● step 2" "● step 3" "● step 4" "$R80" "❯" "$R80" "${ROWS[@]}")
    assert_eq "0|$WAIT2|"'{"kind": "agents", "count": 2, "oldest": "1h31m5s"}' "$r" "6 rows above the box: still this prompt's wait"
    r=$(w_run agents "✻ Waiting for 1 dynamic workflow to finish" "$R80" "❯" "$R80" "  ⏵⏵ auto mode on"); assert_eq "1||" "$r" "the workflow's wait line is not the agents'"
    local rc=0 err; err=$(printf '' | python3 -I "$LIB" agents 2>&1 >/dev/null) || rc=$?
    assert_eq 1 "$rc" "empty input: 1" && assert_not_contains "$err" "Traceback" "without a traceback"
    rc=0; python3 -I "$LIB" >/dev/null 2>&1 || rc=$?; assert_eq 2 "$rc" "no verb: usage, 2"
}
run_test "CFG-1775: refusals — the prompt, a running turn (real and composed), a dialog, a spinner under the wait line, a line scrolled 9 rows up, the workflow's line; empty input, usage" t_refusals

t_no_box_and_esc_hint() {
    local r
    r=$(w_run agents "● Two builders are on it." "$WAIT2" "${ROWS[@]}")
    assert_eq "0|$WAIT2|"'{"kind": "agents", "count": 2, "oldest": "1h31m5s"}' "$r" "no input box drawn under it: the wait line within 16 rows of the screen's end still counts (ASSUMED: README)"
    local filler=(); local i; for i in $(seq 1 17); do filler+=("● later row $i"); done
    r=$(w_run agents "$WAIT2" "${filler[@]}")
    assert_eq "1||" "$r" "no box and 17 rows under it: an old line"
    r=$(w_run agents "$WAIT2" "$R80" "❯" "$R80" "  ⏵⏵ auto mode on · 2 background tasks · esc to interrupt · ↓ to manage" "${ROWS[@]:1}")
    assert_eq "0|$WAIT2|"'{"kind": "agents", "count": 2, "oldest": "1h31m5s"}' "$r" "'esc to interrupt' in the status row is no refusal here — unmeasured whether Claude Code shows it in this wait (CFG-1775 (c))"
    r=$(w_run agents "$WAIT2" "$R80" "❯" "$R80" "  ⏵⏵ auto mode on · 2 background tasks · ↓ to manage")
    assert_eq "0|$WAIT2|"'{"kind": "agents", "count": 2, "oldest": null}' "$r" "no agent rows: oldest null, nothing invented"
    r=$(w_run agents "$WAIT2" "$R80" "❯" "$R80" "  ⏵⏵ auto mode on" "  ◯ general-purpose  waiting on 1 shell · Build a feature …")
    assert_eq "0|$WAIT2|"'{"kind": "agents", "count": 2, "oldest": null}' "$r" "an agent row without a runtime (the real capture's third row): null"
    r=$(w_run agents "$WAIT2" "$R80" "❯" "$R80" "  ⏵⏵ auto mode on" "  ◯ Explore  Searching… 59s · ↓ 1.2k tokens" "  ◯ fable  Thinking… 3m 2s" "  ◯ sweep-1  ▰▰▱▱ 1/2 · 55m50s · ↓ 1k tokens")
    assert_eq "0|$WAIT2|"'{"kind": "agents", "count": 2, "oldest": "3m2s"}' "$r" "the longest runtime wins (59s < 3m 2s), a row without tokens counts, a workflow's ▰▱ progress row does not"
}
run_test "CFG-1775: no box drawn (within 16 rows of the end), the esc hint tolerated, oldest from the agent rows or null" t_no_box_and_esc_hint

suite_summary
