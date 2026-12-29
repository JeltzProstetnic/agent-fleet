#!/usr/bin/env bash
# Tests for setup/scripts/lib-rs-turn.py (CFG-1752): is a Claude Code session's TURN over, read from its transcript's tail — the
# ONE rule the typing driver (remote-session-nudge.sh) and AFOS (prototypes/aos-shell/aos/turn.py) share for a record that says
# "busy" while Claude Code only waits for a Workflow it has handed the prompt back from. Over: the last conversation row is the
# assistant's and either its only open tool calls are Workflow calls, or none is open and the turn's end (system/turn_duration)
# is recorded. Mid-turn, never typed into: his prompt or a notice unanswered, a tool result the model is answering, any other
# tool call open, a queued line about to go in, a reply whose turn end is not recorded yet.
source "$(dirname "$0")/test-helpers.sh"

LIB="$REPO_ROOT/setup/scripts/lib-rs-turn.py"

suite_header "lib-rs-turn.py (CFG-1752: the turn is over but for a Workflow call)"

# tr_write <file> <kind>… — a transcript of the named rows, one per argument, in that order
tr_write() {
    local f="$1"; shift
    python3 - "$f" "$@" <<'PY'
import json, sys
f, kinds = sys.argv[1], sys.argv[2:]
R = {
  "prompt": {"type": "user", "message": {"role": "user", "content": "run the sweep"}, "origin": {"kind": "human"}},
  "notice": {"type": "user", "message": {"role": "user", "content": "<task-notification>\n<task-id>t</task-id>\n<summary>done</summary>\n</task-notification>"}, "origin": {"kind": "task-notification"}},
  "caveat": {"type": "user", "isMeta": True, "message": {"role": "user", "content": "<local-command-caveat>Caveat</local-command-caveat>"}},
  "meta-notice": {"type": "user", "isMeta": True, "message": {"role": "user", "content": "<task-notification>\n<task-id>t</task-id>\n<summary>done</summary>\n</task-notification>"}, "origin": {"kind": "task-notification"}},
  "meta-cmd": {"type": "user", "isMeta": True, "message": {"role": "user", "content": [{"type": "text", "text": "<command-name>/model</command-name>\n<command-message>model</command-message>"}]}},
  "meta-stdout": {"type": "user", "isMeta": True, "message": {"role": "user", "content": "<local-command-stdout>Set model to opus</local-command-stdout>"}},
  "reply": {"type": "assistant", "message": {"role": "assistant", "id": "m1", "content": [{"type": "text", "text": "On it."}]}},
  "workflow": {"type": "assistant", "message": {"role": "assistant", "id": "m2", "content": [{"type": "tool_use", "id": "wf1", "name": "Workflow", "input": {"script": "export const meta = {}"}}]}},
  "bash": {"type": "assistant", "message": {"role": "assistant", "id": "m2", "content": [{"type": "tool_use", "id": "b1", "name": "Bash", "input": {"command": "ls"}}]}},
  "wf-result": {"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "wf1", "content": "started"}]}},
  "bash-result": {"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "b1", "content": "x"}]}},
  "ended": {"type": "system", "subtype": "turn_duration", "durationMs": 1200, "content": "Turn duration: 1200 ms"},
  "queued": {"type": "attachment", "attachment": {"type": "queued_command", "prompt": "and this", "commandMode": "prompt", "origin": {"kind": "human"}}},
  # CFG-1810: Claude Code's queue rows — a background task's notification enqueued, then removed unsubmitted (cfg 2026-12-29 16:28)
  "q-enqueue": {"type": "queue-operation", "operation": "enqueue", "content": "<task-notification>\n<task-id>bv1</task-id>\n</task-notification>"},
  "q-remove": {"type": "queue-operation", "operation": "remove", "content": "<task-notification>\n<task-id>bv1</task-id>\n</task-notification>"},
  "q-dequeue": {"type": "queue-operation", "operation": "dequeue", "content": "<task-notification>\n<task-id>bv1</task-id>\n</task-notification>"},
  "q-enqueue2": {"type": "queue-operation", "operation": "enqueue", "content": "another line"},
  # CFG-1775: a background agent's launch and its end, in the shapes of a real 2.1.348 transcript (aos-shell tests/fixtures/cc_real_pairs.json)
  "agent": {"type": "assistant", "message": {"role": "assistant", "id": "m3", "content": [{"type": "tool_use", "id": "ag-call", "name": "Agent", "input": {"description": "gate", "run_in_background": "true", "prompt": "x"}}]}},
  "agent-early": {"type": "assistant", "timestamp": "2026-12-24T18:30:00.000Z", "message": {"role": "assistant", "id": "m4", "content": [{"type": "tool_use", "id": "ag-call-2", "name": "Agent", "input": {"description": "older", "prompt": "y"}}]}},
  "agent-launched": {"type": "user", "message": {"role": "user", "content": [{"tool_use_id": "ag-call", "type": "tool_result", "content": [{"type": "text", "text": "Async agent launched successfully. (internal)\nagentId: ag1"}]}]},
                     "toolUseResult": {"isAsync": True, "status": "async_launched", "agentId": "ag1", "description": "gate"}},
  "agent-launched-early": {"type": "user", "timestamp": "2026-12-24T18:30:00.000Z", "message": {"role": "user", "content": [{"tool_use_id": "ag-call-2", "type": "tool_result", "content": "Async agent launched successfully.\nagentId: ag2"}]},
                           "toolUseResult": {"isAsync": True, "status": "async_launched", "agentId": "ag2"}},
  "agent-sync": {"type": "user", "message": {"role": "user", "content": [{"tool_use_id": "ag-call", "type": "tool_result", "content": "the agent's report"}]}, "toolUseResult": {"status": "completed"}},
  "ended-pending": {"type": "system", "subtype": "turn_duration", "durationMs": 1200, "messageCount": 9, "pendingBackgroundAgentCount": 1},
  "ended-pending2": {"type": "system", "subtype": "turn_duration", "durationMs": 1200, "messageCount": 9, "pendingBackgroundAgentCount": 2},
  "ended-pending0": {"type": "system", "subtype": "turn_duration", "durationMs": 1200, "messageCount": 9, "pendingBackgroundAgentCount": 0},
  "agent-notice": {"type": "user", "message": {"role": "user", "content": "<task-notification>\n<task-id>ag1</task-id>\n<tool-use-id>ag-call</tool-use-id>\n<status>completed</status>\n<summary>Agent \"gate\" finished</summary>\n</task-notification>"}, "origin": {"kind": "task-notification"}},
  "agent-notice-resume": {"type": "user", "message": {"role": "user", "content": "<task-notification>\n<task-id>ag1</task-id>\n<tool-use-id>ag-call</tool-use-id>\n<status>completed</status>\n<note>This agent stopped with background work of its own still running. It may resume on its own when that work completes or reports, and the same task-id notifies again if it does; the result below may be interim.</note>\n</task-notification>"}, "origin": {"kind": "task-notification"}},
}
with open(f, "w", encoding="utf-8") as fh:
    for i, k in enumerate(kinds):
        row = dict(R[k], uuid=f"r{i}"); row.setdefault("timestamp", "2026-12-24T18:50:00.000Z")   # a row's own time wins (agent-early)
        fh.write(json.dumps(row) + "\n")
PY
}
# tr_over <kind>… — "<rc> <output line>" of `lib-rs-turn.py over` on a transcript of those rows
tr_over() { local f="$TEST_TMPDIR/t.jsonl" out rc=0; tr_write "$f" "$@"; out=$(python3 -I "$LIB" over "$f" 2>&1) || rc=$?; echo "$rc $out"; }

t_over_cases() {
    local r
    r=$(tr_over prompt reply workflow)
    assert_eq 0 "${r%% *}" "an open Workflow call alone: over (rc+out: $r)"
    assert_contains "$r" "over: " "says over"
    assert_contains "$r" "Workflow" "names the Workflow"
    r=$(tr_over prompt workflow wf-result reply ended)
    assert_eq 0 "${r%% *}" "the Workflow returned at once, the reply written, the turn ended: over ($r)"
    r=$(tr_over prompt reply workflow caveat)
    assert_eq 0 "${r%% *}" "a meta row (a local-command caveat) after it changes nothing ($r)"
    r=$(tr_over prompt reply workflow meta-cmd meta-stdout)
    assert_eq 0 "${r%% *}" "M1: the local-command family (a /model typed at its console) changes nothing ($r)"
    r=$(tr_over prompt reply ended)
    assert_eq 0 "${r%% *}" "a plain ended turn is over too ($r)"
}
run_test "over: an open Workflow call alone, or no open call and the turn's end recorded" t_over_cases

t_mid_turn_cases() {
    local k r
    for k in "prompt" "prompt bash" "prompt bash bash-result" "prompt workflow bash" "prompt reply workflow queued" \
             "prompt reply workflow notice" "prompt reply workflow wf-result" "prompt workflow wf-result reply" "prompt reply" \
             "prompt reply workflow meta-notice"; do   # M1: a notice marked meta is still a turn the model will take
        # shellcheck disable=SC2086 — the kinds are meant to split
        r=$(tr_over $k)
        assert_eq 1 "${r%% *}" "mid-turn [$k]: rc 1 ($r)"
        assert_contains "$r" "mid-turn: " "[$k] says mid-turn"
    done
    r=$(tr_over prompt bash); assert_contains "$r" "Bash" "the running tool is named"
    r=$(tr_over prompt reply workflow queued); assert_contains "$r" "queued" "a queued line is named"
}
run_test "mid-turn (never typed into): a prompt or notice unanswered, a result being answered, another tool open, a queued line, no turn end yet" t_mid_turn_cases

t_unreadable_and_usage() {
    local rc=0 out
    out=$(python3 -I "$LIB" over "$TEST_TMPDIR/none.jsonl" 2>/dev/null) || rc=$?
    assert_eq 2 "$rc" "a missing transcript: 2 ($out)"
    assert_contains "$out" "unreadable: " "and says so"
    rc=0; : > "$TEST_TMPDIR/empty.jsonl"; out=$(python3 -I "$LIB" over "$TEST_TMPDIR/empty.jsonl" 2>/dev/null) || rc=$?
    assert_eq 1 "$rc" "an empty transcript: not over (1) ($out)"
    rc=0; python3 -I "$LIB" >/dev/null 2>&1 || rc=$?
    assert_eq 2 "$rc" "no verb: usage (2)"
}
run_test "a missing transcript is 2 (unreadable), an empty one is not over, no verb is usage" t_unreadable_and_usage

t_tail_only() {   # the judgement reads the tail (RS_TURN_TAIL bytes): an old open call before it is out of sight, as rs_ask_pending reads
    local f="$TEST_TMPDIR/big.jsonl" rc=0
    tr_write "$f" prompt bash
    python3 - "$f" <<'PY'
import json, sys
with open(sys.argv[1], "a", encoding="utf-8") as fh:
    pad = {"type": "user", "isMeta": True, "message": {"role": "user", "content": "x" * 4000}}
    for i in range(80):
        fh.write(json.dumps(dict(pad, uuid=f"p{i}")) + "\n")
    for r in ({"type": "user", "uuid": "q", "message": {"role": "user", "content": "go on"}},
              {"type": "assistant", "uuid": "a", "message": {"role": "assistant", "id": "m9", "content": [{"type": "tool_use", "id": "wf9", "name": "Workflow", "input": {}}]}}):
        fh.write(json.dumps(r) + "\n")
PY
    python3 -I "$LIB" over "$f" >/dev/null 2>&1 || rc=$?
    assert_eq 0 "$rc" "the Bash call 320 KB back is outside the tail: the open Workflow call at the end decides"
    rc=0; RS_TURN_TAIL=2000000 python3 -I "$LIB" over "$f" >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "with a tail that reaches it (RS_TURN_TAIL), the old open Bash call counts: mid-turn"
}
run_test "only the transcript's tail is read (RS_TURN_TAIL)" t_tail_only

# ── CFG-1775: a turn that ended into Claude Code's foreground wait for its background agents ─────────────────────────────────
# A watched session, 2026-12-25 ~21:2x–22:1x: the model ended its turn while a background agent still ran; Claude Code drew "✻ Waiting for 1
# background agent to finish", held the turn and took no line for 50 min. The transcript says so: the turn_duration row carries
# pendingBackgroundAgentCount (a real 2.1.348 row, aos-shell tests/ccfixture.py). `over` answers mid-turn with a FORMAT other scripts
# parse; `agents` prints the numbers. T0 = the fixture rows' time (18:50Z), T_EARLY = the older agent's launch (18:30Z).
T0=1798138200; T_EARLY=1798137000
AW_RE='^mid-turn: waiting for ([0-9]+) background agents? to finish since ([0-9]+|-) \(oldest launched ([0-9]+|-)\)'
tr_agents() { local f="$TEST_TMPDIR/t.jsonl" out rc=0; tr_write "$f" "$@"; out=$(python3 -I "$LIB" agents "$f" 2>&1) || rc=$?; echo "$rc $out"; }

t_agent_wait_is_not_over() {
    local r
    r=$(tr_over prompt agent agent-launched reply ended-pending)
    assert_eq 1 "${r%% *}" "the turn ended with one background agent pending: not over (rc+out: $r)"
    [[ "${r#* }" =~ $AW_RE ]]; assert_eq 0 $? "the reason opens with the parsed format (out: ${r#* })"
    assert_eq "1|$T0|$T0" "${BASH_REMATCH[1]}|${BASH_REMATCH[2]}|${BASH_REMATCH[3]}" "one agent, since the turn_duration row's time, launched at the Agent call's time"
    assert_contains "$r" "CFG-1775" "and names the item"
    r=$(tr_over prompt agent-early agent-launched-early agent agent-launched reply ended-pending2)
    [[ "${r#* }" =~ $AW_RE ]] && assert_eq "2|$T0|$T_EARLY" "${BASH_REMATCH[1]}|${BASH_REMATCH[2]}|${BASH_REMATCH[3]}" "two agents: the count from the row, the OLDEST pending launch (out: $r)"
    r=$(tr_over prompt agent agent-launched reply workflow ended-pending)
    assert_eq 1 "${r%% *}" "a Workflow call open as well: the agent wait still holds the turn (rc+out: $r)"
    assert_contains "$r" "background agent" "and is the reason given"
    r=$(tr_over prompt agent agent-launched reply ended-pending0)
    assert_eq 0 "${r%% *}" "pendingBackgroundAgentCount 0: the turn is over as before ($r)"
    r=$(tr_over prompt agent agent-launched reply ended)
    assert_eq 0 "${r%% *}" "a turn_duration row without the field (an older Claude Code): over as before ($r)"
}
run_test "CFG-1775: over → mid-turn 'waiting for N background agents to finish since <epoch> (oldest launched <epoch>)' while agents are pending" t_agent_wait_is_not_over

t_agent_wait_ends_with_the_notification() {
    local r
    r=$(tr_over prompt agent agent-launched reply ended-pending agent-notice)
    assert_eq 1 "${r%% *}" "the agent's notification arrived: a notice the model will answer — mid-turn for another reason ($r)"
    assert_contains "$r" "prompt or notice" "(the notice)"
    assert_not_contains "$r" "background agent" "no longer the agent wait"
    r=$(tr_over prompt agent agent-launched reply ended-pending agent-notice reply ended)
    assert_eq 0 "${r%% *}" "the model answered the notification and its turn ended: over ($r)"
    r=$(tr_agents prompt agent agent-launched reply ended-pending agent-notice)
    assert_eq "1 0 - -" "$r" "agents after the notification: none, exit 1"
}
run_test "CFG-1775: the notification that ends the wait is a notice the model answers; then the turn is over as before" t_agent_wait_ends_with_the_notification

t_removed_queue_line_is_not_queued() {
    local r
    r=$(tr_over prompt reply ended q-enqueue q-remove)
    assert_eq 0 "${r%% *}" "CFG-1810: a line enqueued then removed unsubmitted queues nothing — the ended turn is over ($r)"
    r=$(tr_over prompt agent agent-launched reply ended-pending2 q-enqueue q-remove)
    assert_eq 1 "${r%% *}" "CFG-1810: the agent wait after an enqueue+remove pair (rc+out: $r)"
    assert_contains "$r" "waiting for 2 background agents" "is the agent wait (typed into, CFG-1796), not a queued line"
    assert_not_contains "$r" "queued line" "no queued line is claimed"
    r=$(tr_over prompt reply ended q-enqueue)
    assert_contains "$r" "queued line" "a line enqueued and not removed still waits to be submitted ($r)"
    r=$(tr_over prompt reply ended q-enqueue q-dequeue)
    assert_contains "$r" "queued line" "a dequeued line is being submitted now ($r)"
    r=$(tr_over prompt reply ended q-enqueue q-enqueue2 q-remove)
    assert_contains "$r" "queued line" "a remove cancels only its own line; the other still waits ($r)"
}
run_test "CFG-1810: a queue-operation remove cancels its enqueue — only a line still queued holds the turn" t_removed_queue_line_is_not_queued

t_agents_verb() {
    local r
    r=$(tr_agents prompt agent agent-launched reply ended-pending)
    assert_eq "0 1 $T0 $T0" "$r" "agents: exit 0, '<n> <since> <launched>'"
    r=$(tr_agents prompt agent-early agent-launched-early agent agent-launched reply ended-pending2)
    assert_eq "0 2 $T0 $T_EARLY" "$r" "two agents, the oldest launch"
    r=$(tr_agents prompt agent-early agent-launched-early agent agent-launched reply ended-pending2 agent-notice reply ended-pending)
    assert_eq "0 1 $T0 $T_EARLY" "$r" "the notice for ag1 closed it; the older ag2 is the one still pending"
    r=$(tr_agents prompt agent agent-launched reply ended-pending agent-notice-resume reply ended-pending)
    assert_eq "0 1 $T0 $T0" "$r" "a notification saying the agent may resume on its own does not close it (its launch stays the oldest)"
    r=$(tr_agents prompt agent agent-sync reply ended-pending)
    assert_eq "0 1 $T0 -" "$r" "an Agent call answered synchronously is no background launch: the count stands, no launch known (-)"
    r=$(tr_agents prompt reply ended)
    assert_eq "1 0 - -" "$r" "no wait: exit 1, zeros"
    r=$(tr_agents prompt reply)
    assert_eq "1 0 - -" "$r" "no turn end recorded: not the wait"
    local rc=0 out; out=$(python3 -I "$LIB" agents "$TEST_TMPDIR/none.jsonl" 2>/dev/null) || rc=$?
    assert_eq "2" "$rc" "a missing transcript: 2 ($out)"
}
run_test "CFG-1775: agents — the count, the wait's start and the oldest pending launch; a notice closes its agent unless it may resume" t_agents_verb

suite_summary
