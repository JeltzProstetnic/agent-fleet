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
}
with open(f, "w", encoding="utf-8") as fh:
    for i, k in enumerate(kinds):
        fh.write(json.dumps(dict(R[k], uuid=f"r{i}", timestamp="2026-12-24T18:50:00.000Z")) + "\n")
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

suite_summary
