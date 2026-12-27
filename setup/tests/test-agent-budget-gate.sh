#!/usr/bin/env bash
# Tests for global/hooks/agent-budget-gate.sh — CFG-1435 (owner decision Q-LRN-1210, 2026-12-10; lrn F1).
#
# A session started several builders shortly before the account ran out of its weekly tokens. This
# PreToolUse hook on Agent|Task reads the cswap status file and, when the ACTIVE account is at or above
# 90 % of its 7-day limit, refuses the launch ONCE (exit 2) with a line naming the account, the
# percentage and the reset clock, and "start only what the user explicitly ordered; ask the user first".
# The identical call (same session, same tool_input) within 10 minutes goes through, once. The wording
# names no person (the owner, 2026-12-11: "Neutral wording, ship it to the template").
#
# CFG-1452 (Q-PRIO-1211B, 2026-12-11): it also refuses once at >= 60 % of the active account's 5-hour window
# (naming its reset), and when 2 or more of THIS session's subagents already run — counted from Claude Code's own
# files beside the session's transcript (agent meta + transcript, task-notifications, foreground results) plus the
# launches it let through whose agents have no files yet (calls of one message); a subagent's own launch is not capped.
#
# CFG-1759 (2026-12-25, second round): the gate counted agents that were not running — a launch a LATER hook of the
# same PreToolUse chain refused (agent-launch-gate exit 2) stayed a "launch on its way" for 2 minutes, and an agent
# inherited across /clear or a care restart (its files land beside the NEW transcript, with fresh mtimes) counted as
# the new session's. Now an agent counts only when THIS transcript proves the session started it (its meta toolUseId
# appears in the transcript, or an Agent result names its agentId) and nothing in the transcript ended it (notice,
# foreground result, TaskStop, [Subagent hand-back]); a launch record without agent files counts for a few seconds
# only (START_GRACE), long enough for the calls of one message to see each other.
#
# Fail open: missing / unreadable / malformed status file (no budget reason), no active account, no 7-day pct, a state
# dir it cannot write, malformed stdin or a broken python → exit 0, silent; a missing or malformed transcript proves
# no start, so nothing beside it is counted.
#
# The status fixture is the real file's shape (`cswap list --json`, schemaVersion 1, read-only
# 2026-12-10): account 1 `ultra` inactive at 100 %, account 2 `max` active, sevenDay carries
# pct / resetsAt / countdown / clock. The payload is the Agent tool_input shape fork-guard's suite
# records (description / prompt / run_in_background / subagent_type) inside the PreToolUse envelope.
source "$(dirname "$0")/test-helpers.sh"

# The hook's defaults sit under XDG_STATE_HOME when it is set: keep every default inside the sandbox HOME.
unset XDG_STATE_HOME CSWAP_STATUS_FILE AGENT_BUDGET_GATE_STATE_DIR
# CFG-1787: the hook reads the session's own account store link; a host run must not see the real session's.
unset AFLEET_ACCOUNT_STORE

HOOK="$REPO_ROOT/global/hooks/agent-budget-gate.sh"
SAFE_RUN="$REPO_ROOT/global/hooks/safe-run.sh"
SETTINGS="$REPO_ROOT/setup/config/settings.json"

suite_header "agent-budget-gate.sh (CFG-1435/1452: no builder launch at >= 90 % weekly, >= 60 % 5-hour or 2 running without asking)"

SID="sess-budget-1435"

# payload <prompt> [tool_name] [session_id] — the PreToolUse JSON for an Agent launch. PL_TUID adds the
# call's tool_use_id, PL_AGENT an agent_id (the call comes from inside a subagent), PL_TRANSCRIPT the session's
# transcript_path (default: a file that does not exist, so the session has no subagents).
payload() {
    python3 - "${1:-Build slice 1}" "${2:-Agent}" "${3:-$SID}" "$TEST_TMPDIR" "${PL_TUID:-}" "${PL_AGENT:-}" \
        "${PL_TRANSCRIPT:-}" <<'PY'
import json, sys
prompt, tool, sid, cwd, tuid, agent, tr = sys.argv[1:8]
ti = {"description": "Build slice", "prompt": prompt, "subagent_type": "general-purpose",
      "run_in_background": False}
d = {"session_id": sid, "transcript_path": tr or cwd + "/t.jsonl", "cwd": cwd,
     "hook_event_name": "PreToolUse", "tool_name": tool, "tool_input": ti}
if tuid:
    d["tool_use_id"] = tuid
if agent:
    d["agent_id"], d["agent_type"] = agent, "general-purpose"
print(json.dumps(d))
PY
}

# write_status <active pct|null> [path] [clock|-] [5-hour pct] [5-hour clock|-] — status.json in the real
# file's shape; `null` writes "pct": null, a clock of `-` drops the clock field (resetsAt stays). A 5-hour
# pct adds the active account's fiveHour block as cswap writes it (pct, resetsAt, countdown, clock).
write_status() {
    local p="${2:-$TEST_TMPDIR/status.json}"
    mkdir -p "$(dirname "$p")"
    python3 - "$1" "$p" "${3:-Dec 17 20:00}" "${4:-}" "${5:-14:00}" "${ULTRA_PCT:-100}" <<'PY'
import json, sys
pct, path, clock, five, fclock, ultra = sys.argv[1:7]
seven = {"pct": None if pct == "null" else float(pct), "resetsAt": "2026-12-17T19:00:00.934518+00:00",
         "countdown": "6d 23h", "clock": clock}
if clock == "-":
    del seven["clock"]
usage = {"sevenDay": seven}
if five:
    usage["fiveHour"] = {"pct": None if five == "null" else float(five), "resetsAt": "2026-12-12T13:00:00.112233+00:00",
                         "countdown": "2h 10m", "clock": fclock}
    if fclock == "-":
        del usage["fiveHour"]["clock"]
d = {"schemaVersion": 1, "activeAccountNumber": 2, "accounts": [
    {"number": 1, "email": "a@example.test", "active": False, "usageStatus": "ok", "alias": "ultra",
     "threshold": 95.0, "usage": {"sevenDay": {"pct": float(ultra), "resetsAt": "2026-12-15T21:00:00+00:00",
                                               "countdown": "5d 1h", "clock": "Dec 15 22:00"},
                                  "fiveHour": {"pct": float(ultra), "clock": "12:00"}}},
    {"number": 2, "email": "b@example.test", "active": True, "usageStatus": "ok", "alias": "max",
     "threshold": None, "usage": usage}]}
with open(path, "w") as fh:
    json.dump(d, fh)
PY
}

state_dir() { printf '%s' "$TEST_TMPDIR/gate-state"; }

# run_hook <payload-json> — with the status file and state dir inside the sandbox; sets RC, OUT, ERR.
# AGENT_BUDGET_GATE_SINCE (the session process's start) passes through when a test sets it.
run_hook() {
    local errf="$TEST_TMPDIR/err.txt"
    RC=0
    OUT=$(printf '%s' "$1" | CSWAP_STATUS_FILE="${CSWAP_STATUS_FILE:-$TEST_TMPDIR/status.json}" \
          AGENT_BUDGET_GATE_STATE_DIR="${AGENT_BUDGET_GATE_STATE_DIR:-$(state_dir)}" \
          bash "$HOOK" 2>"$errf") || RC=$?
    ERR=$(cat "$errf")
}

measured() { echo "    measured: rc=$RC stdout=[${OUT:0:60}] stderr=[${ERR:0:300}]"; }

# markers — the refusal markers (the state dir's top level); launches — the launch records (CFG-1452).
markers() { find "$(state_dir)" -maxdepth 1 -type f 2>/dev/null | wc -l | tr -d ' '; }
launches() { find "$(state_dir)/launches" -type f 2>/dev/null | wc -l | tr -d ' '; }

# The session's transcript and its subagents, in the formats Claude Code writes them (measured 2026-12-12):
#   <dir>/<sid>.jsonl                               the session's transcript
#   <dir>/<sid>/subagents/agent-<id>.meta.json      {agentType, description, toolUseId, spawnDepth, requestShape[, parentAgentId]}
#   <dir>/<sid>/subagents/agent-<id>.jsonl          the agent's own transcript (its last write = its latest activity)
TR_DIR() { printf '%s' "$TEST_TMPDIR/proj"; }
TR() { printf '%s' "$TEST_TMPDIR/proj/$SID.jsonl"; }

# mkagent <id> <description> [toolUseId] [parentAgentId] — a subagent of this session, written now. A top-level
# agent also leaves what its launch writes into the session's transcript (CFG-1759): the assistant's Agent tool_use
# row (id = its toolUseId) and the tool's own result, `Async agent launched successfully` with
# toolUseResult {status: async_launched, agentId}. MK_INHERITED=1 writes the files alone — an agent started by the
# session before /clear or a care restart, whose launch rows sit in the OLD transcript.
mkagent() {
    local d
    d="$(TR_DIR)/$SID/subagents"
    mkdir -p "$d"; [[ -f "$(TR)" ]] || : > "$(TR)"
    python3 - "$d" "$1" "$2" "${3:-toolu_$1}" "${4:-}" <<'PY'
import json, sys
d, aid, desc, tuid, parent = sys.argv[1:6]
m = {"agentType": "general-purpose", "description": desc, "toolUseId": tuid, "spawnDepth": 2 if parent else 1,
     "requestShape": "background", "requestNonInteractive": True, "model": "opus"}
if parent:
    m["parentAgentId"] = parent
with open(f"{d}/agent-{aid}.meta.json", "w") as fh:
    json.dump(m, fh)
with open(f"{d}/agent-{aid}.jsonl", "w") as fh:
    fh.write(json.dumps({"parentUuid": None, "isSidechain": True, "agentId": aid, "type": "user",
                         "message": {"role": "user", "content": "Build it"}, "timestamp": "2026-12-12T07:00:00.000Z"}) + "\n")
PY
    [[ -n "${4:-}" || "${MK_INHERITED:-}" == 1 ]] || { launch_call "$1" "$2" "${3:-toolu_$1}"; launch_result "$1" "${3:-toolu_$1}"; }
}

# launch_call <id> <description> [toolUseId] — the assistant row that calls the Agent tool (written before PreToolUse).
launch_call() {
    python3 - "$(TR)" "$1" "$2" "${3:-toolu_$1}" <<'PY'
import datetime, json, sys
tr, aid, desc, tuid = sys.argv[1:5]
ts = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"
with open(tr, "a") as fh:
    fh.write(json.dumps({"type": "assistant", "timestamp": ts, "message": {"role": "assistant", "content": [
        {"type": "tool_use", "id": tuid, "name": "Agent", "input": {"description": desc, "prompt": "Build it",
                                                                     "subagent_type": "general-purpose", "run_in_background": True}}]}}) + "\n")
PY
}

# launch_result <id> [toolUseId] — the Agent tool's result for a background launch: the agent STARTED.
launch_result() {
    python3 - "$(TR)" "$1" "${2:-toolu_$1}" <<'PY'
import datetime, json, sys
tr, aid, tuid = sys.argv[1:4]
ts = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"
text = f"Async agent launched successfully.\nagentId: {aid}\nAgent output will be delivered when it finishes."
with open(tr, "a") as fh:
    fh.write(json.dumps({"type": "user", "timestamp": ts, "message": {"role": "user", "content": [
        {"type": "tool_result", "tool_use_id": tuid, "content": text}]},
        "toolUseResult": {"status": "async_launched", "agentId": aid, "description": "x", "prompt": "Build it"}}) + "\n")
PY
}

# handback <id> [epoch] — the agent's SubagentHandback report as the session's transcript stores it (measured
# 2026-11-13, lib-hook-stdin.sh): a user row framed "Another Claude session sent a message:" with
# `<agent-message from="<id>">\n[Subagent hand-back] …`.
handback() {
    python3 - "$(TR)" "$1" "${2:-$(date +%s)}" <<'PY'
import datetime, json, sys
tr, aid, ep = sys.argv[1], sys.argv[2], float(sys.argv[3])
ts = datetime.datetime.fromtimestamp(ep, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"
text = (f'Another Claude session sent a message:\n<agent-message from="{aid}">\n[Subagent hand-back] The text below '
        "is the final report of a subagent.\n\nDone: 3 tests pass.\n</agent-message>")
with open(tr, "a") as fh:
    fh.write(json.dumps({"type": "user", "timestamp": ts, "isMeta": True, "origin": {"kind": "peer"},
                         "message": {"role": "user", "content": text}}) + "\n")
PY
}

# age_records <seconds> — every launch record was written that many seconds ago.
age_records() { find "$(state_dir)/launches" -type f -exec touch -d "$1 seconds ago" {} + 2>/dev/null; }

# notice <id> [epoch] — the <task-notification> that ends agent <id>: the queue-operation enqueue entry Claude
# Code writes into the session's transcript (measured 2026-12-12), stamped <epoch> (default now).
notice() {
    python3 - "$(TR)" "$1" "${2:-$(date +%s)}" "$SID" <<'PY'
import datetime, json, sys
tr, aid, ep, sid = sys.argv[1], sys.argv[2], float(sys.argv[3]), sys.argv[4]
ts = datetime.datetime.fromtimestamp(ep, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"
text = (f"<task-notification>\n<task-id>{aid}</task-id>\n<tool-use-id>toolu_{aid}</tool-use-id>\n"
        f"<status>completed</status>\n<summary>Agent \"x\" finished</summary>\n</task-notification>")
with open(tr, "a") as fh:
    fh.write(json.dumps({"type": "queue-operation", "operation": "enqueue", "timestamp": ts, "sessionId": sid,
                         "content": text}) + "\n")
PY
}

# fg_result <id> — a FOREGROUND agent's end: its tool result in the session's transcript, status completed.
fg_result() {
    python3 - "$(TR)" "$1" <<'PY'
import json, sys
tr, aid = sys.argv[1], sys.argv[2]
with open(tr, "a") as fh:
    fh.write(json.dumps({"type": "user", "timestamp": "2026-12-12T07:30:00.000Z",
                         "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "toolu_" + aid,
                                                                  "content": [{"type": "text", "text": "done"}]}]},
                         "toolUseResult": {"status": "completed", "agentId": aid, "totalDurationMs": 1000}}) + "\n")
PY
}

# age_agent <id> <touch -d spec> — the agent's own transcript was last written then.
age_agent() { touch -d "$2" "$(TR_DIR)/$SID/subagents/agent-$1.jsonl"; }

# ── BLOCK ONCE, PASS THE IDENTICAL RETRY ─────────────────────────────────────

test_at_90_blocks_with_pct_and_reset() {
    write_status 90
    run_hook "$(payload)"
    measured
    assert_eq "2" "$RC" "the active account at exactly 90 % refuses the launch" || return 1
    assert_eq "" "$OUT" "nothing on stdout (the refusal is stderr, the PreToolUse convention)" || return 1
    assert_contains "$ERR" "agent-budget-gate (CFG-1435)" "names itself and the backlog item" || return 1
    assert_contains "$ERR" "max" "names the active account's alias" || return 1
    assert_contains "$ERR" "90%" "names the percentage" || return 1
    assert_contains "$ERR" "Dec 17 20:00" "names the reset clock" || return 1
    assert_contains "$ERR" "start only what the user explicitly ordered; ask the user first" "the instruction, verbatim" || return 1
    assert_contains "$ERR" "If the user ordered this launch" "the retry condition names the user, not a person" || return 1
    assert_contains "$ERR" "10 minutes" "says the identical call within 10 minutes goes through" || return 1
    assert_not_contains "$ERR" "ultra" "the inactive account is not reported" || return 1
    assert_not_contains "$ERR" "example.test" "no email address in the hook output"
}
run_test "active account at 90 %: blocked, exit 2, message names account, %, reset and the instruction" \
    test_at_90_blocks_with_pct_and_reset

test_identical_retry_passes() {
    write_status 97.5
    run_hook "$(payload "Build CFG-1 slice 2")"
    measured
    assert_eq "2" "$RC" "first launch at 97.5 % is refused" || return 1
    assert_contains "$ERR" "97.5%" "a fractional percentage is shown as measured" || return 1
    run_hook "$(payload "Build CFG-1 slice 2")"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "the identical retry goes through, silently"
}
run_test "identical retry (same session, same tool_input) within the window passes silently" \
    test_identical_retry_passes

test_retry_is_one_launch_only() {
    write_status 95
    run_hook "$(payload)"
    run_hook "$(payload)"
    assert_eq "0" "$RC" "the retry passes" || return 1
    run_hook "$(payload)"
    measured
    assert_eq "2" "$RC" "a third identical launch is refused again: one warning buys one launch"
}
run_test "the passing retry consumes the warning: a third identical launch is refused again" \
    test_retry_is_one_launch_only

test_different_prompt_blocks_again() {
    write_status 92
    run_hook "$(payload "Build slice A")"
    assert_eq "2" "$RC" "launch A refused" || return 1
    run_hook "$(payload "Build slice B")"
    measured
    assert_eq "2" "$RC" "a DIFFERENT prompt is a different launch: refused on its own" || return 1
    run_hook "$(payload "Build slice B")"
    assert_eq "0" "$RC" "and B's own retry passes" || return 1
    run_hook "$(payload "Build slice A")"
    assert_eq "0" "$RC" "A's warning is still on record: A's retry passes too"
}
run_test "a different prompt at >= 90 % is refused again; each launch gets its own warning" \
    test_different_prompt_blocks_again

test_other_session_blocks() {
    write_status 92
    run_hook "$(payload "Build slice A" Agent sess-one)"
    assert_eq "2" "$RC" || return 1
    run_hook "$(payload "Build slice A" Agent sess-two)"
    measured
    assert_eq "2" "$RC" "another session has not seen the warning: its identical prompt is refused"
}
run_test "the warning is per session: the identical prompt from another session is refused" \
    test_other_session_blocks

test_retry_after_window_blocks() {
    write_status 92
    run_hook "$(payload)"
    assert_eq "2" "$RC" || return 1
    local m
    m=$(find "$(state_dir)" -type f | head -1)
    echo "    measured: marker=[${m##*/}]"
    [[ -n "$m" ]] || { echo "    no warning marker recorded" >&2; return 1; }
    touch -d '11 minutes ago' "$m"
    run_hook "$(payload)"
    measured
    assert_eq "2" "$RC" "a retry 11 minutes later is outside the window: refused again"
}
run_test "a retry after the 10-minute window is refused again" test_retry_after_window_blocks

test_prunes_old_markers() {
    write_status 92
    mkdir -p "$(state_dir)"
    local old="$(state_dir)/$(printf 'a%.0s' {1..64})" fresh="$(state_dir)/$(printf 'b%.0s' {1..64})"
    local other="$(state_dir)/README"
    : > "$old"; : > "$fresh"; : > "$other"
    touch -d '2 hours ago' "$old" "$other"
    run_hook "$(payload)"
    assert_eq "2" "$RC" || return 1
    echo "    measured: old=$([[ -e "$old" ]] && echo kept || echo pruned) fresh=$([[ -e "$fresh" ]] && echo kept || echo pruned) files=$(markers)"
    assert_file_not_exists "$old" "a marker older than the window is pruned" || return 1
    assert_file_exists "$fresh" "a marker inside the window is kept" || return 1
    assert_file_exists "$other" "a file that is not a marker is never touched" || return 1
    assert_eq "3" "$(markers)" "fresh + README + the new warning"
}
run_test "old warning markers are pruned; fresh ones and foreign files stay" test_prunes_old_markers

test_task_tool_gated() {
    write_status 92
    run_hook "$(payload "Build slice" Task)"
    measured
    assert_eq "2" "$RC" "the pre-rename tool name Task is gated like Agent"
}
run_test "tool_name Task (the older name) is gated like Agent" test_task_tool_gated

test_fallback_active_account_number() {
    write_status 93
    python3 - "$TEST_TMPDIR/status.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
for a in d["accounts"]:
    a.pop("active")
json.dump(d, open(p, "w"))
PY
    run_hook "$(payload)"
    measured
    assert_eq "2" "$RC" "no active flag on any account: activeAccountNumber picks the account" || return 1
    assert_contains "$ERR" "max" "account #2 is max" || return 1
    assert_contains "$ERR" "93%"
}
run_test "no active flag anywhere: activeAccountNumber names the active account" test_fallback_active_account_number

test_reset_falls_back_to_resets_at() {
    write_status 91 "" -
    run_hook "$(payload)"
    measured
    assert_eq "2" "$RC" || return 1
    assert_contains "$ERR" "2026-12-17T19:00" "no clock field: the reset is named from resetsAt"
}
run_test "no clock field: the reset time comes from resetsAt" test_reset_falls_back_to_resets_at

test_default_paths() {
    write_status 92 "$HOME/.local/state/cswap-fleet/status.json"
    local errf="$TEST_TMPDIR/err.txt"
    RC=0
    OUT=$(printf '%s' "$(payload)" | bash "$HOOK" 2>"$errf") || RC=$?
    ERR=$(cat "$errf")
    measured
    assert_eq "2" "$RC" "with no overrides the hook reads ~/.local/state/cswap-fleet/status.json" || return 1
    local n
    n=$(find "$HOME/.local/state/agent-budget-gate" -type f 2>/dev/null | wc -l | tr -d ' ')
    assert_eq "1" "$n" "and records the warning under ~/.local/state/agent-budget-gate"
}
run_test "default paths: status from ~/.local/state/cswap-fleet, state in ~/.local/state/agent-budget-gate" \
    test_default_paths

# ── THE 5-HOUR WINDOW (CFG-1452) ─────────────────────────────────────────────
# 2026-12-11 11:4x four builders went out after a look at the 7-day figure alone (36 %); with two other sessions
# they filled the 5-hour window from 9 % to 100 % in ~40 min and every session stopped for hours.

test_5h_at_60_blocks_with_reset() {
    write_status 20 "" "" 60
    run_hook "$(payload)"
    measured
    assert_eq "2" "$RC" "the active account's 5-hour window at exactly 60 % refuses the launch" || return 1
    assert_contains "$ERR" "max" "names the active account" || return 1
    assert_contains "$ERR" "60% of its 5-hour window" "names the window and its percentage" || return 1
    assert_contains "$ERR" "resets 14:00" "names the 5-hour reset clock" || return 1
    assert_not_contains "$ERR" "7-day" "the 7-day figure (20 %) is not a reason" || return 1
    assert_contains "$ERR" "start only what the user explicitly ordered; ask the user first" "the instruction, verbatim" || return 1
    run_hook "$(payload)"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "the identical retry goes through, silently"
}
run_test "CFG-1452: the 5-hour window at 60 %: refused once with its reset time; the identical retry passes" \
    test_5h_at_60_blocks_with_reset

test_5h_below_60_passes() {
    write_status 20 "" "" 59.9
    run_hook "$(payload)"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "59.9 % of the 5-hour window passes silently" || return 1
    rm -rf "$(state_dir)/launches"      # each case starts with no launch on its way (two would cap the third)
    write_status 20 "" "" null
    run_hook "$(payload "other")"
    assert_eq "0||" "$RC|$OUT|$ERR" "a 5-hour pct of null passes" || return 1
    rm -rf "$(state_dir)/launches"
    write_status 3
    run_hook "$(payload "third")"
    assert_eq "0||" "$RC|$OUT|$ERR" "no fiveHour block on the active account (the inactive one is at 100 %): pass"
}
run_test "CFG-1452: the 5-hour window below 60 %, null or absent (inactive account full): silent" test_5h_below_60_passes

test_5h_reset_falls_back_to_resets_at() {
    write_status 20 "" "" 75 -
    run_hook "$(payload)"
    measured
    assert_eq "2" "$RC" || return 1
    assert_contains "$ERR" "75% of its 5-hour window (resets 2026-12-12T13:00" "no clock: the reset comes from resetsAt"
}
run_test "CFG-1452: no 5-hour clock: the reset time comes from resetsAt" test_5h_reset_falls_back_to_resets_at

test_7d_and_5h_one_refusal() {
    write_status 92 "" "" 70
    run_hook "$(payload)"
    measured
    assert_eq "2" "$RC" "both limits reached: refused" || return 1
    assert_contains "$ERR" "92% of its 7-day limit (resets Dec 17 20:00)" "names the 7-day figure" || return 1
    assert_contains "$ERR" "70% of its 5-hour window (resets 14:00)" "and the 5-hour figure, in the same line" || return 1
    run_hook "$(payload)"
    assert_eq "0||" "$RC|$OUT|$ERR" "one identical retry passes both" || return 1
    run_hook "$(payload)"
    assert_eq "2" "$RC" "and the next identical launch is refused again"
}
run_test "CFG-1452: 7-day and 5-hour both reached: one refusal names both, one retry passes" test_7d_and_5h_one_refusal

# ── RUNNING SUBAGENTS (CFG-1452: at most 2 of this session's at once) ────────

test_two_running_blocks_once() {
    write_status 20
    mkagent a1 "Build slice A"; mkagent a2 "Build slice B"
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_new payload "Build slice C")"
    measured
    assert_eq "2" "$RC" "two of this session's subagents run: the third launch is refused" || return 1
    assert_contains "$ERR" "this session already runs 2 subagents" "says how many run" || return 1
    assert_contains "$ERR" "Build slice A" "names the first by its description" || return 1
    assert_contains "$ERR" "Build slice B" "and the second" || return 1
    assert_contains "$ERR" "start only what the user explicitly ordered; ask the user first" "the instruction, verbatim" || return 1
    assert_not_contains "$ERR" "5-hour" "no budget figure is a reason here" || return 1
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_new payload "Build slice C")"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "the identical retry goes through, silently"
}
run_test "CFG-1452: two running subagents: the third launch is refused once, naming them; the retry passes" \
    test_two_running_blocks_once

test_one_running_passes() {
    write_status 20
    mkagent a1 "Build slice A"
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_new payload "Build slice C")"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "one running subagent: the second launch passes" || return 1
    echo "    measured: launch records=$(launches)"
    assert_eq "1" "$(launches)" "the passing launch is recorded (for launches still on their way)"
}
run_test "CFG-1452: one running subagent: a launch passes and is recorded" test_one_running_passes

test_finished_agents_do_not_count() {
    write_status 20
    mkagent a1 "Build slice A"; mkagent a2 "Build slice B"; mkagent a3 "Build slice D"
    notice a1; fg_result a3
    age_agent a3 "2026-12-12 07:29:59 UTC"
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_new payload "Build slice C")"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "a1 ended with a notice, a3 with its foreground result: one runs, the launch passes"
}
run_test "CFG-1452: an agent with its task-notification, or a foreground agent with its result, has ended" \
    test_finished_agents_do_not_count

test_resumed_agent_counts_again() {
    write_status 20
    mkagent a1 "Build slice A"; mkagent a2 "Build slice B"
    notice a1 "$(( $(date +%s) - 300 ))"
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_new payload "Build slice C")"
    measured
    assert_eq "2" "$RC" "a1 wrote 5 minutes after its notice (an interim report, then more work): it runs" || return 1
    assert_contains "$ERR" "Build slice A" "and is named"
}
run_test "CFG-1452: an agent that writes again after its notice is running again" test_resumed_agent_counts_again

test_earlier_process_agents_do_not_count() {
    write_status 20
    mkagent a1 "Build slice A"; mkagent a2 "Build slice B"
    age_agent a1 "2 hours ago"; age_agent a2 "2 hours ago"
    AGENT_BUDGET_GATE_SINCE=$(( $(date +%s) - 600 )) run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_new payload "Build slice C")"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "agents last written before this session's process started ran in an earlier one: none counts" || return 1
    AGENT_BUDGET_GATE_SINCE=$(( $(date +%s) - 3 * 3600 )) run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_new2 payload "Build slice E")"
    measured
    assert_eq "2" "$RC" "the same agents with the process started before them (and no notice): both run"
}
run_test "CFG-1452: agents from an earlier process of the session (no notice) do not count" \
    test_earlier_process_agents_do_not_count

test_nested_agents_do_not_count() {
    write_status 20
    mkagent a1 "Build slice A"; mkagent n1 "Find the hook" "" a1; mkagent n2 "Find the test" "" a1
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_new payload "Build slice C")"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "one builder with two helpers of its own: the session runs one, the launch passes"
}
run_test "CFG-1452: a subagent's own helpers (parentAgentId) are not the session's builders" \
    test_nested_agents_do_not_count

test_launch_from_a_subagent_not_capped() {
    write_status 20
    mkagent a1 "Build slice A"; mkagent a2 "Build slice B"
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_new PL_AGENT=a1 payload "Find the hook")"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "a builder's own helper launch is not capped" || return 1
    assert_eq "0" "$(launches)" "and is not recorded as a launch of the session" || return 1
    write_status 20 "" "" 80
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_new2 PL_AGENT=a1 payload "Find the test")"
    measured
    assert_eq "2" "$RC" "the 5-hour window still gates it" || return 1
    assert_not_contains "$ERR" "already runs" "with the budget reason only"
}
run_test "CFG-1452: a launch from inside a subagent (agent_id) is not capped; the budget still gates it" \
    test_launch_from_a_subagent_not_capped

test_launches_on_their_way_count() {
    write_status 20
    mkagent a1 "Build slice A"
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_b payload "Build slice B")"
    assert_eq "0" "$RC" "one runs: the launch of B passes (err: $ERR)" || return 1
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_c payload "Build slice C")"
    measured
    assert_eq "2" "$RC" "B has no files yet but was let through: it counts, C is refused" || return 1
    assert_contains "$ERR" "Build slice A" "naming the running agent" || return 1
    assert_contains "$ERR" "Build slice" "and the launch on its way"
}
run_test "CFG-1452: a launch let through whose agent has no files yet counts (parallel calls in one message)" \
    test_launches_on_their_way_count

test_launch_record_not_counted_twice() {
    write_status 20
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_b payload "Build slice B")"
    assert_eq "0" "$RC" "nothing runs: B passes (err: $ERR)" || return 1
    mkagent b1 "Build slice" toolu_b
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_c payload "Build slice C")"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "B's agent now has its files (toolUseId toolu_b): one runs, not two; C passes"
}
run_test "CFG-1452: a launch record is matched to its agent by tool_use_id, never counted twice" \
    test_launch_record_not_counted_twice

test_old_launch_records_expire() {
    write_status 20
    mkagent a1 "Build slice A"
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_b payload "Build slice B")"
    assert_eq "0" "$RC" || return 1
    local f
    f=$(find "$(state_dir)/launches" -type f | head -1)
    [[ -n "$f" ]] || { echo "    no launch record" >&2; return 1; }
    touch -d '6 seconds ago' "$f"
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_c payload "Build slice C")"
    measured
    assert_eq "0" "$RC" "a launch record 6 seconds old (its agent never appeared) no longer counts" || return 1
    assert_file_not_exists "$f" "and is pruned"
}
run_test "CFG-1452/1759: a launch record whose agent has no files after the start grace is pruned" test_old_launch_records_expire

test_parallel_launches_serialised() {
    write_status 20
    : > "$(TR)"
    local i pids=() rcs=""
    for i in 1 2 3; do
        ( printf '%s' "$(PL_TRANSCRIPT="$(TR)" PL_TUID="toolu_p$i" payload "Build slice P$i")" \
            | CSWAP_STATUS_FILE="$TEST_TMPDIR/status.json" AGENT_BUDGET_GATE_STATE_DIR="$(state_dir)" \
              bash "$HOOK" >/dev/null 2>"$TEST_TMPDIR/perr$i"; echo $? > "$TEST_TMPDIR/prc$i" ) &
        pids+=($!)
    done
    wait "${pids[@]}"
    for i in 1 2 3; do rcs="$rcs$(cat "$TEST_TMPDIR/prc$i")"; done
    echo "    measured: exit codes of three simultaneous launches=[$rcs] launch records=$(launches)"
    assert_eq "002" "$(printf '%s' "$rcs" | fold -w1 | sort | tr -d '\n')" "three at once with nothing running: two pass, one is refused" || return 1
    assert_eq "2" "$(launches)" "the two that passed are recorded"
}
run_test "CFG-1452: three simultaneous launches (one message): two pass, the third is refused" \
    test_parallel_launches_serialised

# ── CFG-1759: TASK-STOPPED AND EARLIER-SESSION AGENTS ───────────────────────
# 2026-12-24: a builder started before /clear survived as an inherited background task; TaskStop ended
# it but the gate still counted it because (a) TaskStop writes toolUseResult.task_id, not agentId, so
# the existing detector missed it, and (b) agents from the old session sit beside the old transcript
# but were still found (same process, same subagents directory after /clear).

# task_stop <id> [epoch] — the TaskStop tool result that Claude Code writes into the session's transcript
# when an agent is stopped (measured from cc_real_pairs fixture: toolUseResult.task_id, not agentId).
task_stop() {
    python3 - "$(TR)" "$1" "${2:-$(date +%s)}" <<'PY'
import datetime, json, sys
tr, tid, ep = sys.argv[1], sys.argv[2], float(sys.argv[3])
ts = datetime.datetime.fromtimestamp(ep, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"
# Assistant calls TaskStop
with open(tr, "a") as fh:
    fh.write(json.dumps({"type": "assistant", "timestamp": ts, "message": {"role": "assistant",
        "content": [{"type": "tool_use", "id": "toolu_stop_" + tid, "name": "TaskStop",
                      "input": {"task_id": tid}}]}}) + "\n")
# The tool result with toolUseResult.task_id (NOT agentId — the bug)
with open(tr, "a") as fh:
    fh.write(json.dumps({"type": "user", "timestamp": ts, "message": {"role": "user",
        "content": [{"type": "tool_result", "tool_use_id": "toolu_stop_" + tid,
                      "content": json.dumps({"message": "Successfully stopped task: " + tid, "task_id": tid,
                                             "task_type": "agent", "command": ""})}]},
        "toolUseResult": {"message": "Successfully stopped task: " + tid, "task_id": tid,
                          "task_type": "agent", "command": ""}}) + "\n")
PY
}

test_taskstop_agent_does_not_count() {
    write_status 20
    mkagent a1 "Build slice A"; mkagent a2 "Build taskbar autohide (CFG-1714)"
    task_stop a2
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_new payload "Build slice C")"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "a2 was stopped with TaskStop (toolUseResult.task_id): only a1 runs, the launch passes"
}
run_test "CFG-1759(a): an agent stopped with TaskStop (task_id in toolUseResult) no longer counts" \
    test_taskstop_agent_does_not_count

test_taskstop_plus_one_running_still_counts() {
    write_status 20
    mkagent a1 "Build slice A"; mkagent a2 "Build slice B"; mkagent a3 "Build slice D"
    task_stop a3
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_new payload "Build slice C")"
    measured
    assert_eq "2" "$RC" "a3 stopped but a1 and a2 still run: the third launch is refused" || return 1
    assert_not_contains "$ERR" "Build slice D" "the stopped agent is not named"
}
run_test "CFG-1759(a): TaskStop stops one of three; the other two still block a launch" \
    test_taskstop_plus_one_running_still_counts

test_earlier_session_agents_do_not_count() {
    write_status 20
    # Simulate /clear: the subagents directory is shared across sessions; old agents' files persist.
    # Write a fresh transcript with a known start timestamp, then create agents:
    # old ones (timestamped before the transcript's first entry) and a new one (timestamped after).
    local sub="$(TR_DIR)/$SID/subagents"
    mkdir -p "$(TR_DIR)"
    python3 - "$(TR)" <<'PY'
import datetime, json, sys
ts = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"
with open(sys.argv[1], "w") as fh:
    fh.write(json.dumps({"type": "user", "timestamp": ts, "message": {"role": "user", "content": "hi"}}) + "\n")
PY
    # Old agents: created in an earlier session, files predate the transcript start; their launch rows are in
    # the OLD transcript (MK_INHERITED), never in this one
    MK_INHERITED=1 mkagent old1 "Build taskbar autohide (CFG-1714)"
    MK_INHERITED=1 mkagent old2 "Earlier builder"
    touch -d "1 hour ago" "$sub/agent-old1.meta.json" "$sub/agent-old1.jsonl"
    touch -d "1 hour ago" "$sub/agent-old2.meta.json" "$sub/agent-old2.jsonl"
    # New agent: created after the session started, its files are recent
    mkagent new1 "Build slice A"
    # Launch: only new1 should count (1 running), old agents belong to the old session
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_new payload "Build slice C")"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "old-session agents do not count toward the new session: one runs, the launch passes"
}
run_test "CFG-1759(b): agents from an earlier session (before /clear) do not count toward the new session" \
    test_earlier_session_agents_do_not_count

test_genuinely_running_agent_still_counts() {
    write_status 20
    mkagent a1 "Build slice A"; mkagent a2 "Build slice B"
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_new payload "Build slice C")"
    measured
    assert_eq "2" "$RC" "two genuinely running agents still block a third launch" || return 1
    assert_contains "$ERR" "Build slice A" "names the first running agent" || return 1
    assert_contains "$ERR" "Build slice B" "names the second running agent"
}
run_test "CFG-1759 control: two genuinely running agents still block a third launch" \
    test_genuinely_running_agent_still_counts

# ── CFG-1759 (second round, 2026-12-25): ONLY AGENTS THIS SESSION STARTED, AND HAS NOT FINISHED ──────
# Measured: (1) two launches refused by agent-launch-gate later in the same PreToolUse chain were still "2 running"
# while 0 ran (cfg 18:4x); (2) another project 20:1x counted an agent of the session before its restart: 3 "running"
# vs 1 real, builders refused, sessions idle.

test_refused_launch_then_two_real_pass() {
    write_status 20
    : > "$(TR)"
    # The budget gate lets R through and records it; agent-launch-gate refuses it a moment later (exit 2): no
    # agent files, no Agent result ever appear for toolu_r.
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_r payload "Independent security review")"
    assert_eq "0" "$RC" "the budget gate itself lets the (later refused) launch through (err: $ERR)" || return 1
    age_records 6                        # the next message comes seconds later
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_a payload "Build slice A")"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "the first real launch passes: the refused one is not on its way" || return 1
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_b payload "Build slice B")"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "the second real launch passes too: A is the only launch on its way (the refused one never started)" || return 1
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_c payload "Build slice C")"
    measured
    assert_eq "2" "$RC" "a third real launch in the same message is refused: A and B are on their way" || return 1
    assert_contains "$ERR" "already runs 2 subagents" "two, not three" || return 1
    assert_not_contains "$ERR" "Independent security review" "the refused launch is not named"
}
run_test "CFG-1759(1): a launch another hook refused does not count: the two real launches after it pass" \
    test_refused_launch_then_two_real_pass

test_two_launches_one_message_count_two() {
    write_status 20
    : > "$(TR)"
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_a payload "Build slice A")"
    assert_eq "0" "$RC" || return 1
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_b payload "Build slice B")"
    assert_eq "0" "$RC" "two launches of one message both pass" || return 1
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_c payload "Build slice C")"
    measured
    assert_eq "2" "$RC" "and still count each other: the third is refused" || return 1
    assert_contains "$ERR" "already runs 2 subagents" || return 1
    mkagent a1 "Build slice A" toolu_a; mkagent b1 "Build slice B" toolu_b
    age_records 6
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_d payload "Build slice D")"
    measured
    assert_eq "2" "$RC" "once both have files and their launch results, the cap of 2 still holds" || return 1
    assert_contains "$ERR" "Build slice A" || return 1
    assert_contains "$ERR" "Build slice B"
}
run_test "CFG-1759(d): two launches in one message count as 2 before and after their agents appear" \
    test_two_launches_one_message_count_two

test_inherited_agents_do_not_count() {
    write_status 20
    mkdir -p "$(TR_DIR)"
    # The new transcript after /clear: Claude Code 2.1.348 opens it with rows that carry no top-level timestamp
    # (a file-history-snapshot), then the first prompt.
    python3 - "$(TR)" <<'PY'
import datetime, json, sys
ts = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"
with open(sys.argv[1], "w") as fh:
    fh.write(json.dumps({"type": "file-history-snapshot", "messageId": "m1", "isSnapshotUpdate": False,
                         "snapshot": {"messageId": "m1", "trackedFileBackups": {}, "timestamp": ts}}) + "\n")
    fh.write(json.dumps({"type": "user", "timestamp": ts, "message": {"role": "user", "content": "startup"}}) + "\n")
PY
    # Two agents the session before the restart started: inherited by the process, they write beside the NEW
    # transcript now (fresh mtimes), but their launch rows are in the old transcript.
    MK_INHERITED=1 mkagent old1 "Build taskbar autohide (CFG-1714)"
    MK_INHERITED=1 mkagent old2 "Earlier builder"
    mkagent new1 "Build slice A"
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_new payload "Build slice C")"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "the inherited agents are not this session's: one runs, the launch passes" || return 1
    rm -rf "$(state_dir)/launches"       # the passing launch above is not on its way in the next case
    mkagent new2 "Build slice B"
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_new2 payload "Build slice E")"
    measured
    assert_eq "2" "$RC" "two of this session's own agents still block" || return 1
    assert_contains "$ERR" "already runs 2 subagents" "two, not four" || return 1
    assert_not_contains "$ERR" "CFG-1714" "the inherited agents are not named"
}
run_test "CFG-1759(2): agents inherited from the session before a restart (/clear) are not counted" \
    test_inherited_agents_do_not_count

test_handed_back_agent_does_not_count() {
    write_status 20
    mkagent a1 "Build slice A"; mkagent a2 "Build slice B"; mkagent a3 "Build slice D"
    handback a1; notice a3
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_new payload "Build slice C")"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "a1 handed back its report, a3's completion notice arrived: only a2 runs, the launch passes" || return 1
    rm -rf "$(state_dir)/launches"
    mkagent a4 "Build slice E"
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_new2 payload "Build slice F")"
    measured
    assert_eq "2" "$RC" "a2 and a4 run: refused" || return 1
    assert_contains "$ERR" "already runs 2 subagents" "two, not four" || return 1
    assert_not_contains "$ERR" "Build slice A" "the handed-back agent is not named" || return 1
    assert_not_contains "$ERR" "Build slice D" "nor the completed one"
}
run_test "CFG-1759(c): an agent that handed back (SubagentHandback) or completed (notice) is not counted" \
    test_handed_back_agent_does_not_count

test_missing_or_malformed_transcript_fails_open() {
    write_status 20
    mkagent a1 "Build slice A"; mkagent a2 "Build slice B"
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_new payload "Build slice C")"
    assert_eq "2" "$RC" "control: with the transcript both run and the launch is refused" || return 1
    # Each case is a fresh launch (own prompt, no marker, no launch record) against a different transcript state.
    rm -rf "$(state_dir)"
    cp "$(TR)" "$TEST_TMPDIR/tr.bak"
    rm "$(TR)"
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_1 payload "Build slice C1")"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "transcript missing: no proof that anything runs, pass" || return 1
    rm -rf "$(state_dir)"
    head -c 3000 /dev/urandom > "$(TR)"
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_2 payload "Build slice C2")"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "transcript is binary garbage: pass, silent" || return 1
    rm -rf "$(state_dir)"
    { head -c 200 "$TEST_TMPDIR/tr.bak"; printf '\n{"type": "user", "toolUseResult": {"agentId": 5}, "timestamp": 7\n[1,\n'; } > "$(TR)"
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_3 payload "Build slice C3")"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "transcript of truncated and wrongly shaped rows: pass, silent" || return 1
    rm -rf "$(state_dir)"
    rm "$(TR)"; mkdir "$(TR)"
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_4 payload "Build slice C4")"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "transcript_path is a directory: pass, silent"
}
run_test "CFG-1759(e): a missing or malformed transcript never locks the session out (nothing counted, exit 0)" \
    test_missing_or_malformed_transcript_fails_open

test_unreadable_transcript_fails_open() {
    write_status 20
    mkagent a1 "Build slice A"; mkagent a2 "Build slice B"
    chmod 000 "$(TR)"
    if cat "$(TR)" >/dev/null 2>&1; then
        chmod 600 "$(TR)"
        echo "    running as a user that reads mode-000 files (root): case not reproducible here"
        return 0
    fi
    run_hook "$(PL_TRANSCRIPT="$(TR)" PL_TUID=toolu_new payload "Build slice C")"
    measured
    chmod 600 "$(TR)"
    assert_eq "0||" "$RC|$OUT|$ERR" "unreadable transcript: nothing proven, pass, silent"
}
run_test "CFG-1759(e): an unreadable transcript fails open" test_unreadable_transcript_fails_open

# ── CFG-1787: A HOT-SWAPPED SESSION IS JUDGED BY ITS OWN ACCOUNT ─────────────
# `afx swap session` (cc-account-store.sh pin) points the session's store link AFLEET_ACCOUNT_STORE at claude-swap's
# profile dir <data>/claude-swap/sessions/<N>-<email>; a link to the mirror (the default lineage) or no link at all
# means the machine's active account. 2026-12-26: a session pinned to max at 0 % was refused for "the active account
# ultra is at 91%".

# store_link <account number|mirror> — the session's store link in the shape cc-account-store.sh makes; prints it.
store_link() {
    local target link="$TEST_TMPDIR/stores/sess-$SID"
    if [ "$1" = mirror ]; then target="$TEST_TMPDIR/mirror"
    else target="$TEST_TMPDIR/share/claude-swap/sessions/$1-x_example.test"; fi
    mkdir -p "$target" "$(dirname "$link")"
    ln -sfn "$target" "$link"
    printf '%s' "$link"
}

test_pinned_low_passes_while_active_high() {
    ULTRA_PCT=0 write_status 95
    AFLEET_ACCOUNT_STORE="$(store_link 1)" run_hook "$(payload "Build CFG-1787 a")"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "pinned to ultra at 0 % while the active max is at 95 %: passes, silent"
}
run_test "CFG-1787: a session pinned to a low account passes although the active one is over the limit" \
    test_pinned_low_passes_while_active_high

test_pinned_high_refused_naming_it() {
    ULTRA_PCT=92 write_status 10
    AFLEET_ACCOUNT_STORE="$(store_link 1)" run_hook "$(payload "Build CFG-1787 b")"
    measured
    assert_eq "2" "$RC" "pinned to ultra at 92 % while the active max is at 10 %: refused" || return 1
    assert_contains "$ERR" "this session's account ultra is at 92%" "names the pinned account it judged" || return 1
    assert_not_contains "$ERR" "the active account" "does not call the pinned account the active one"
}
run_test "CFG-1787: a session pinned to an account over the limit is refused, naming that account" \
    test_pinned_high_refused_naming_it

test_default_lineage_link_uses_active() {
    ULTRA_PCT=0 write_status 95
    AFLEET_ACCOUNT_STORE="$(store_link mirror)" run_hook "$(payload "Build CFG-1787 c")"
    measured
    assert_eq "2" "$RC" "a link to the mirror (default lineage) is judged by the active account" || return 1
    assert_contains "$ERR" "the active account max is at 95%" "names the active account"
}
run_test "CFG-1787: a store link on the default lineage is judged by the active account" \
    test_default_lineage_link_uses_active

test_pin_to_unknown_account_uses_active() {
    ULTRA_PCT=0 write_status 95
    AFLEET_ACCOUNT_STORE="$(store_link 7)" run_hook "$(payload "Build CFG-1787 d")"
    measured
    assert_eq "2" "$RC" "a pin to an account missing from the status file falls back to the active account" || return 1
    assert_contains "$ERR" "the active account max is at 95%" "names the active account"
}
run_test "CFG-1787: a pin to an account the status file lacks falls back to the active account" \
    test_pin_to_unknown_account_uses_active

test_missing_store_link_uses_active() {
    ULTRA_PCT=0 write_status 95
    AFLEET_ACCOUNT_STORE="$TEST_TMPDIR/stores/sess-none" run_hook "$(payload "Build CFG-1787 e")"
    measured
    assert_eq "2" "$RC" "a store path that is not a link is judged by the active account" || return 1
    assert_contains "$ERR" "the active account max is at 95%" "names the active account"
}
run_test "CFG-1787: a store path that is no link is judged by the active account" test_missing_store_link_uses_active

# ── PASS SILENTLY ────────────────────────────────────────────────────────────

test_below_90_passes() {
    write_status 89.9
    run_hook "$(payload)"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "89.9 % passes silently" || return 1
    assert_eq "0" "$(markers)" "and below the line no refusal marker is written"
}
run_test "active account below 90 % (89.9): silent, exit 0, no state written" test_below_90_passes

test_inactive_account_high_passes() {
    write_status 3
    run_hook "$(payload)"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "the INACTIVE account at 100 % does not gate the active one at 3 %"
}
run_test "an inactive account at 100 % does not gate (the active one is at 3 %)" test_inactive_account_high_passes

test_missing_status_passes() {
    run_hook "$(payload)"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "no status file: pass, silent"
}
run_test "missing status file: silent, exit 0" test_missing_status_passes

test_malformed_status_passes() {
    local body
    for body in '{"accounts": [not json' '' '[1, 2]' '{"accounts": "max"}' '{"accounts": [{"active": true, "usage": "x"}]}'; do
        printf '%s' "$body" > "$TEST_TMPDIR/status.json"
        run_hook "$(payload)"
        assert_eq "0||" "$RC|$OUT|$ERR" "status body [$body]: pass, silent" || return 1
    done
    measured
}
run_test "malformed, empty or wrongly shaped status file: silent, exit 0" test_malformed_status_passes

test_unreadable_status_passes() {
    write_status 95
    chmod 000 "$TEST_TMPDIR/status.json"
    if cat "$TEST_TMPDIR/status.json" >/dev/null 2>&1; then
        chmod 600 "$TEST_TMPDIR/status.json"
        echo "    running as a user that reads mode-000 files (root): case not reproducible here"
        return 0
    fi
    run_hook "$(payload)"
    measured
    chmod 600 "$TEST_TMPDIR/status.json"
    assert_eq "0||" "$RC|$OUT|$ERR" "unreadable status file: pass, silent"
}
run_test "unreadable status file: silent, exit 0" test_unreadable_status_passes

test_no_active_account_passes() {
    write_status 99
    python3 - "$TEST_TMPDIR/status.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
for a in d["accounts"]:
    a["active"] = False
d["activeAccountNumber"] = 7
json.dump(d, open(p, "w"))
PY
    run_hook "$(payload)"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "no account is active and activeAccountNumber names none: pass" || return 1
    python3 - "$TEST_TMPDIR/status.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d.pop("activeAccountNumber")
json.dump(d, open(p, "w"))
PY
    run_hook "$(payload)"
    assert_eq "0||" "$RC|$OUT|$ERR" "no active flag and no activeAccountNumber: pass"
}
run_test "no active account: silent, exit 0" test_no_active_account_passes

test_no_pct_passes() {
    write_status null
    run_hook "$(payload)"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "pct null: pass" || return 1
    python3 - "$TEST_TMPDIR/status.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["accounts"][1]["usage"] = {"fiveHour": {"pct": 10.0}}
json.dump(d, open(p, "w"))
PY
    run_hook "$(payload)"
    assert_eq "0||" "$RC|$OUT|$ERR" "no sevenDay block (and the 5-hour window below 60 %): pass" || return 1
    python3 - "$TEST_TMPDIR/status.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["accounts"][1]["usage"] = {"sevenDay": {"pct": "lots"}}
json.dump(d, open(p, "w"))
PY
    run_hook "$(payload)"
    assert_eq "0||" "$RC|$OUT|$ERR" "a non-numeric pct: pass"
}
run_test "no usable 7-day pct (null, absent, non-numeric): silent, exit 0" test_no_pct_passes

test_other_tool_passes() {
    write_status 99
    local p
    p=$(python3 -c 'import json,sys; print(json.dumps({"session_id": sys.argv[1], "hook_event_name": "PreToolUse",
        "tool_name": "Bash", "tool_input": {"command": "echo Agent", "prompt": "x"}}))' "$SID")
    run_hook "$p"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "a tool that is not Agent/Task is not gated"
}
run_test "a tool other than Agent/Task passes at 99 %" test_other_tool_passes

test_unwritable_state_passes() {
    write_status 95
    : > "$TEST_TMPDIR/not-a-dir"
    AGENT_BUDGET_GATE_STATE_DIR="$TEST_TMPDIR/not-a-dir/state" run_hook "$(payload)"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "the warning cannot be recorded, so a refusal could never be retried: pass"
}
run_test "state dir cannot be written: fail open (a block it cannot lift would lock the Agent tool)" \
    test_unwritable_state_passes

test_malformed_stdin_passes() {
    write_status 99
    run_hook '{"tool_name": "Agent", "tool_input": {"prompt": "x"'
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "truncated JSON: pass, silent" || return 1
    run_hook ''
    assert_eq "0||" "$RC|$OUT|$ERR" "empty stdin: pass, silent" || return 1
    run_hook '["Agent"]'
    assert_eq "0||" "$RC|$OUT|$ERR" "JSON that is not an object: pass, silent" || return 1
    run_hook '{"tool_name": "Agent", "tool_input": "Build it"}'
    assert_eq "0||" "$RC|$OUT|$ERR" "tool_input that is not an object: pass, silent"
}
run_test "malformed, empty or non-object stdin: silent, exit 0" test_malformed_stdin_passes

test_python_failure_passes() {
    write_status 99
    local shim="$TEST_TMPDIR/shimbin"
    mkdir -p "$shim"
    printf '#!/usr/bin/env bash\necho "python3: broken on purpose" >&2\nexit 1\n' > "$shim/python3"
    chmod +x "$shim/python3"
    local pl errf="$TEST_TMPDIR/err2.txt"
    pl=$(payload)
    RC=0
    OUT=$(printf '%s' "$pl" | PATH="$shim:$PATH" CSWAP_STATUS_FILE="$TEST_TMPDIR/status.json" \
          AGENT_BUDGET_GATE_STATE_DIR="$(state_dir)" bash "$HOOK" 2>"$errf") || RC=$?
    ERR=$(cat "$errf")
    measured
    assert_eq "0" "$RC" "the hook's own failure never blocks an Agent call" || return 1
    assert_eq "" "$OUT" "and prints nothing"
}
run_test "python3 failing: the hook degrades to allow (exit 0)" test_python_failure_passes

# ── Through safe-run.sh, as registered ───────────────────────────────────────

test_through_safe_run() {
    [[ -f "$HOOK" ]] || { echo "    hook not built yet" >&2; return 1; }
    mkdir -p "$HOME/.claude/hooks"
    cp "$SAFE_RUN" "$HOOK" "$REPO_ROOT/global/hooks/lib-portable.sh" "$HOME/.claude/hooks/"
    write_status 95 "$HOME/.local/state/cswap-fleet/status.json"
    local pl errf="$TEST_TMPDIR/err3.txt"
    pl=$(payload)
    RC=0
    OUT=$(printf '%s' "$pl" | bash "$HOME/.claude/hooks/safe-run.sh" agent-budget-gate.sh 2>"$errf") || RC=$?
    ERR=$(cat "$errf")
    measured
    assert_eq "2" "$RC" "safe-run passes the deliberate block through" || return 1
    assert_contains "$ERR" "agent-budget-gate (CFG-1435)" "with its message on stderr" || return 1
    RC=0
    OUT=$(printf '%s' "$pl" | bash "$HOME/.claude/hooks/safe-run.sh" agent-budget-gate.sh 2>"$errf") || RC=$?
    ERR=$(cat "$errf")
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "and the identical retry passes silently through safe-run"
}
run_test "through safe-run.sh: block passes through as exit 2, the retry stays silent" test_through_safe_run

# ── Registration ─────────────────────────────────────────────────────────────

test_settings_registration() {
    local m
    m=$(python3 -c "
import json
s = json.load(open('$SETTINGS'))
for g in s['hooks']['PreToolUse']:
    for h in g['hooks']:
        if h.get('type') == 'command' and h['command'] == 'bash ~/.claude/hooks/safe-run.sh agent-budget-gate.sh':
            print(g['matcher'])")
    echo "    measured: matcher='$m'"
    [[ -n "$m" && "$m" != *$'\n'* && "Agent" =~ ^($m)$ && "Task" =~ ^($m)$ && ! "Bash" =~ ^($m)$ ]] && ok=0 || ok=1
    assert_eq "0" "$ok" "registered once, via safe-run.sh, with a matcher covering Agent and Task but not Bash (matcher: '$m')"
}
run_test "settings template: registered once via safe-run.sh under a matcher covering Agent and Task" \
    test_settings_registration

test_hook_size() {
    [[ -f "$HOOK" ]] || return 1
    local lines
    lines=$(wc -l < "$HOOK" | tr -d ' ')
    echo "    measured: $lines lines (check 13 warns at 200, splits at 300)"
    [[ "$lines" -le 200 ]] || { echo "    hook over check 13's 200-line warning" >&2; return 1; }
}
run_test "hook stays under check 13's 200-line warning" test_hook_size

# The hook ships to the public template (the owner, 2026-12-11): neither its message nor its comments
# name a person. The owner's initials as a word and a he/him pronoun for the user were the owner-specific wording.
test_hook_names_no_person() {
    [[ -f "$HOOK" ]] || return 1
    local hits
    hits=$(grep -nwE 'MG|him|his|he' "$HOOK" || true)
    echo "    measured: ${hits:-no hit}"
    assert_eq "" "$hits" "no 'MG' and no he/him/his for the user anywhere in the hook"
}
run_test "the hook names no person (owner-neutral wording, ships to the template)" test_hook_names_no_person

suite_summary
