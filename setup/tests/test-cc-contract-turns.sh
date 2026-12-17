#!/usr/bin/env bash
# test-cc-contract-turns.sh — cc-contract.sh turns + setup/testbox/cc-contract/fake_anthropic.py + turns_probe.py (CFG-1542
# S3): the fake Messages API's SSE framing (no socket), the fake over a loopback socket (records, main/side routing, the
# minimal other routes), the verb's verdicts against a stub probe, and one live run per Claude Code candidate binary under
# $CC_CANDIDATES_DIR (default ~/.cache/cfg-agent-fleet/cc-candidates/<version>/package/claude; SKIP with the reason when
# none is there): a real AskUserQuestion held by afd-ask.sh, answered from the slot, the tool_result read off the next
# request. No credential, no network beyond loopback: the live run points the binary at the fake and a dead proxy.
source "$(dirname "$0")/test-helpers.sh"

CC="$REPO_ROOT/setup/scripts/cc-contract.sh"
FAKE="$REPO_ROOT/setup/testbox/cc-contract/fake_anthropic.py"
PROBE="$REPO_ROOT/setup/testbox/cc-contract/turns_probe.py"
SCENARIOS="$REPO_ROOT/setup/testbox/cc-contract/scenarios"
CANDIDATES="${CC_CANDIDATES_DIR:-${XDG_CACHE_HOME:-${REAL_HOME:-$HOME}/.cache}/cfg-agent-fleet/cc-candidates}"

run_cc() { RC=0; OUT=$(bash "$CC" "$@" 2>&1) || RC=$?; }
# events <sse text> → the event names in order, space-joined
events() { printf '%s' "$1" | awk '/^event: /{printf "%s ", $2}'; }
# datas <sse text> <event> → the data JSON lines of that event, one per line
datas() { printf '%s' "$1" | awk -v ev="$2" '/^event: /{cur=$2} /^data: / && cur==ev {sub(/^data: /, ""); print}'; }
# field <json> <python expr on d> → the value
field() { printf '%s' "$1" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1]))' "$2" 2>/dev/null; }

TOOL_TURN='{"content": [{"type": "text", "text": "I will ask."}, {"type": "tool_use", "name": "AskUserQuestion", "input": {"questions": [{"question": "Q?", "header": "H", "multiSelect": false, "options": [{"label": "a", "description": "A"}, {"label": "b", "description": "B"}]}]}}], "stop_reason": "tool_use"}'
TEXT_TURN='{"content": [{"type": "text", "text": "0123456789abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnopqrstuvwxyz"}], "stop_reason": "end_turn"}'

# ── the SSE framing, no socket ──────────────────────────────────────────────────────────────────────────────────────
test_frame_event_order_text_turn() {
    local sse ev
    sse=$(python3 "$FAKE" frame --turn "$TEXT_TURN" --model claude-x)
    ev=$(events "$sse")
    echo "    measured: events='$ev'"
    assert_eq "message_start ping content_block_start content_block_delta content_block_delta content_block_delta content_block_stop message_delta message_stop " "$ev" \
        "the Messages API stream order; a 72-char text comes in three 24-char text_deltas"
    assert_eq "claude-x" "$(field "$(datas "$sse" message_start)" 'd["message"]["model"]')" "message_start carries the request's model"
    assert_eq "end_turn" "$(field "$(datas "$sse" message_delta)" 'd["delta"]["stop_reason"]')"
    assert_eq "0123456789abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnopqrstuvwxyz" \
        "$(datas "$sse" content_block_delta | python3 -c 'import json,sys; print("".join(json.loads(l)["delta"]["text"] for l in sys.stdin))')" \
        "the text_deltas concatenate to the turn's text"
}

test_frame_tool_use_block_with_input_json_delta() {
    local sse starts joined
    sse=$(python3 "$FAKE" frame --turn "$TOOL_TURN" --index 3)
    starts=$(datas "$sse" content_block_start)
    echo "    measured: starts=$(printf '%s' "$starts" | tr '\n' ' ' | cut -c1-200)"
    assert_eq "text" "$(field "$(sed -n 1p <<<"$starts")" 'd["content_block"]["type"]')" "block 0 is the text"
    assert_eq "tool_use" "$(field "$(sed -n 2p <<<"$starts")" 'd["content_block"]["type"]')" "block 1 is the tool_use"
    assert_eq "AskUserQuestion" "$(field "$(sed -n 2p <<<"$starts")" 'd["content_block"]["name"]')"
    assert_eq "toolu_fake_3_1" "$(field "$(sed -n 2p <<<"$starts")" 'd["content_block"]["id"]')" "deterministic id: toolu_fake_<turn>_<block>"
    assert_eq "{}" "$(field "$(sed -n 2p <<<"$starts")" 'json.dumps(d["content_block"]["input"])')" "the start block's input is empty; the deltas carry it"
    joined=$(datas "$sse" content_block_delta | python3 -c '
import json, sys
parts = [json.loads(l)["delta"] for l in sys.stdin]
print(json.dumps(json.loads("".join(p["partial_json"] for p in parts if p["type"] == "input_json_delta")), sort_keys=True))')
    assert_eq "$(python3 -c 'import json,sys; print(json.dumps(json.loads(sys.argv[1])["content"][1]["input"], sort_keys=True))' "$TOOL_TURN")" "$joined" \
        "the input_json_deltas concatenate to the tool input"
    assert_eq "tool_use" "$(field "$(datas "$sse" message_delta)" 'd["delta"]["stop_reason"]')"
    assert_eq "2" "$(datas "$sse" content_block_stop | wc -l | tr -d ' ')" "one content_block_stop per block"
}

test_frame_explicit_tool_use_id_is_kept() {
    local sse
    sse=$(python3 "$FAKE" frame --turn '{"content": [{"type": "tool_use", "id": "toolu_given", "name": "X", "input": {}}], "stop_reason": "tool_use"}')
    assert_eq "toolu_given" "$(field "$(datas "$sse" content_block_start)" 'd["content_block"]["id"]')"
}

# ── the fake over a socket ──────────────────────────────────────────────────────────────────────────────────────────
# start_fake <scenario json> — SRV_PID, URL, REC set; stopped by stop_fake
start_fake() {
    REC="$TEST_TMPDIR/rec"
    printf '%s' "$1" > "$TEST_TMPDIR/scenario.json"
    python3 "$FAKE" serve --scenario "$TEST_TMPDIR/scenario.json" --record "$REC" > "$TEST_TMPDIR/server.out" 2>&1 &
    SRV_PID=$!
    local i; for i in $(seq 1 50); do grep -q LISTENING "$TEST_TMPDIR/server.out" 2>/dev/null && break; sleep 0.1; done
    URL=$(awk '/LISTENING/{print $2}' "$TEST_TMPDIR/server.out")
    [[ -n "$URL" ]]
}
stop_fake() { kill "$SRV_PID" 2>/dev/null; wait "$SRV_PID" 2>/dev/null || true; }
post() { curl -s -m 10 -X POST "$URL$1" -H 'Content-Type: application/json' -H 'Authorization: Bearer fake' -d "$2"; }

test_socket_main_and_side_routing_and_records() {
    start_fake "{\"turns\": [$TOOL_TURN, $TEXT_TURN]}" || { echo "    fake did not start: $(cat "$TEST_TMPDIR/server.out")"; return 1; }
    local main side ev
    main=$(post '/v1/messages?beta=true' '{"model": "m", "stream": true, "max_tokens": 10, "tools": [{"name": "Bash"}, {"name": "AskUserQuestion"}], "messages": [{"role": "user", "content": "hi"}]}')
    side=$(post '/v1/messages' '{"model": "m", "stream": true, "max_tokens": 10, "messages": [{"role": "user", "content": "title?"}]}')
    stop_fake
    ev=$(events "$main")
    echo "    measured: main events='$ev'; side text='$(datas "$side" content_block_delta | head -1)'"
    assert_contains "$ev" "content_block_start content_block_delta" "the main request streams the scripted turn"
    assert_eq "AskUserQuestion" "$(datas "$main" content_block_start | sed -n 2p | python3 -c 'import json,sys; print(json.load(sys.stdin)["content_block"]["name"])')" "turn 1 = the tool_use turn"
    assert_eq "ok" "$(field "$(datas "$side" content_block_delta | head -1)" 'd["delta"]["text"]')" "a request without the main tool gets the one-word side answer, not a turn"
    assert_eq "main-001.json side-001.json" "$(ls "$REC" | tr '\n' ' ' | sed 's/ $//')" "one record per request, named by kind"
    assert_eq "0" "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["turn"])' "$REC/main-001.json")" "the main record names the turn served"
    assert_eq "Bearer fake" "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["headers"]["Authorization"])' "$REC/main-001.json")" "headers are recorded"
    assert_eq "hi" "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["body"]["messages"][0]["content"])' "$REC/main-001.json")" "the body is recorded as JSON"
}

test_socket_turns_advance_then_exhaust() {
    start_fake "{\"turns\": [$TEXT_TURN]}" || return 1
    local req='{"model": "m", "stream": true, "tools": [{"name": "AskUserQuestion"}], "messages": [{"role": "user", "content": "x"}]}' r1 r2
    r1=$(post /v1/messages "$req"); r2=$(post /v1/messages "$req")
    stop_fake
    echo "    measured: r1 first delta='$(datas "$r1" content_block_delta | head -1 | cut -c1-80)', r2 first delta='$(datas "$r2" content_block_delta | head -1 | cut -c1-80)'"
    assert_eq "0123456789abcdefghijklmn" "$(field "$(datas "$r1" content_block_delta | head -1)" 'd["delta"]["text"]')" "request 1 = turn 1 (its first 24-char text_delta)"
    assert_eq "SCENARIO_EXHAUSTED" "$(field "$(datas "$r2" content_block_delta | head -1)" 'd["delta"]["text"]')" "past the last turn: SCENARIO_EXHAUSTED, end_turn"
    assert_eq "end_turn" "$(field "$(datas "$r2" message_delta)" 'd["delta"]["stop_reason"]')"
}

test_socket_non_streaming_and_other_routes() {
    start_fake "{\"turns\": [$TOOL_TURN]}" || return 1
    local full ct models other
    full=$(post /v1/messages '{"model": "m", "tools": [{"name": "AskUserQuestion"}], "messages": [{"role": "user", "content": "x"}]}')
    ct=$(post /v1/messages/count_tokens '{"model": "m", "messages": []}')
    models=$(curl -s -m 10 "$URL/v1/models?limit=1000")
    other=$(curl -s -m 10 -o /dev/null -w '%{http_code}' "$URL/api/oauth/usage")
    stop_fake
    echo "    measured: full stop_reason=$(field "$full" 'd["stop_reason"]'), count_tokens=$ct, models n=$(field "$models" 'len(d["data"])'), unknown GET → $other"
    assert_eq "tool_use" "$(field "$full" 'd["stop_reason"]')" "without stream:true the whole message comes back"
    assert_eq "toolu_fake_0_1" "$(field "$full" 'd["content"][1]["id"]')"
    assert_eq "1" "$(field "$ct" 'd["input_tokens"]')" "count_tokens answers minimally"
    assert_eq "1" "$(field "$models" 'len(d["data"])')" "GET /v1/models lists one model (2.1.348 gateway discovery)"
    assert_eq "404" "$other" "an unknown route is a harmless 404"
    assert_eq "3" "$(ls "$REC"/other-*.json | wc -l | tr -d ' ')" "every other route is recorded (count_tokens, models, the unknown GET)"
}

# ── the verb against a stub probe ───────────────────────────────────────────────────────────────────────────────────
# A stub probe that prints $STUB_DIR/<scenario name>.json (or garbage with STUB_GARBAGE=1), a fake binary, and the three
# scenario files copied so the verb iterates them. Sets STUB, STUB_DIR, SCEN in the calling shell.
make_stub() {
    STUB="$TEST_TMPDIR/stub_probe.py"
    cat > "$STUB" <<'PY'
import json, os, sys
name = json.load(open(sys.argv[2]))["name"]
if os.environ.get("STUB_GARBAGE") == "1":
    print("not json"); sys.exit(0)
sys.stdout.write(open(os.path.join(os.environ["STUB_DIR"], name + ".json")).read())
PY
    export STUB_DIR="$TEST_TMPDIR/stub"; mkdir -p "$STUB_DIR"
    SCEN="$TEST_TMPDIR/scenarios"; mkdir -p "$SCEN"; cp "$SCENARIOS"/*.json "$SCEN/"
    printf 'bin\n' > "$TEST_TMPDIR/claude"
    stub_json ask-single '{"kind": "answers", "answers": {"Q-TURNS: which route carries this answer?": "The AFOS slot (Recommended)"}}' \
        '{"text": "Your questions have been answered: \"Q-TURNS: which route carries this answer?\"=\"The AFOS slot (Recommended)\". You can now continue with these answers in mind.", "is_error": false}' 2 true false
    stub_json ask-decline '{"kind": "deny", "reason": "The user declined to answer (Decline in AFOS). STOP."}' \
        '{"text": "The user declined to answer (Decline in AFOS). STOP.", "is_error": true}' 2 true false
    stub_json ask-without-afos '{"kind": "none"}' null 1 false true
    # CFG-1542 S4: the permission scenarios — the console dialog is drawn alongside the hold (picker_drawn true), the tool ran (allow) or not (deny)
    stub_json permission-allow '{"kind": "allow", "updatedPermissions": null}' '{"text": "(Bash completed with no output)", "is_error": false}' 2 true true true
    stub_json permission-deny '{"kind": "deny", "reason": "The user denied this tool call in AFOS (the agentic OS shell), not in this terminal: the call was NOT run. They wrote: \"not into that folder, use tmp/ instead\""}' \
        '{"text": "The user denied this tool call in AFOS (the agentic OS shell), not in this terminal: the call was NOT run. They wrote: \"not into that folder, use tmp/ instead\" Do not retry the same call; follow the user'"'"'s words or ask how to proceed.", "is_error": true}' 2 true true false
    stub_json permission-without-afos '{"kind": "none"}' null 1 false true false
    stub_json permission-not-for-questions '{"kind": "none"}' null 1 false true false   # AFOS running, yet no slot: the question picker alone
}
# stub_json <name> <expected json> <tool_result json> <main requests> <slot_seen> <picker_drawn> [marker_written]
stub_json() {
    printf '{"scenario": "%s", "prompt_reached": true, "outcome": "x", "slot_seen": %s, "slot_answer": null, "main_requests": %s, "side_requests": 1, "other_paths": [], "tool_use_id": "toolu_fake_0_1", "tool_result": %s, "expected": %s, "picker_drawn": %s, "marker_written": %s, "picker_anchors": [], "alive": true, "exit_status": null, "frames": ["x"], "screen": "x"}\n' \
        "$1" "$5" "$4" "$3" "$2" "$6" "${7:-false}" > "$STUB_DIR/$1.json"
}

test_turns_all_good() {
    make_stub
    run_cc turns "$TEST_TMPDIR/claude" --probe "$STUB" --scenarios "$SCEN"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';' | cut -c1-600)"
    assert_eq 0 "$RC"
    assert_contains "$OUT" "TURNS_OK ask-single"
    assert_contains "$OUT" 'The AFOS slot (Recommended)' "the OK line prints the measured tool_result text"
    assert_contains "$OUT" "TURNS_OK ask-decline"
    assert_contains "$OUT" "TURNS_OK ask-without-afos"
    assert_contains "$OUT" "TURNS_OK permission-allow (tool ran: marker=true" "S4: the allow line prints that the tool ran"
    assert_contains "$OUT" "TURNS_OK permission-deny"
    assert_contains "$OUT" "TURNS_OK permission-without-afos"
    assert_contains "$OUT" "TURNS_OK permission-not-for-questions"
    assert_contains "$OUT" "TURNS_OK 7 scenarios"
    assert_not_contains "$OUT" "TURNS_FAIL"
}

test_turns_permission_failures_are_named() {
    make_stub
    stub_json permission-allow '{"kind": "allow", "updatedPermissions": null}' '{"text": "(Bash completed with no output)", "is_error": false}' 2 true true false
    run_cc turns "$TEST_TMPDIR/claude" --probe "$STUB" --scenarios "$SCEN"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | grep permission-allow | tr '\n' ';' | cut -c1-300)"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "TURNS_FAIL permission-allow tool-not-run" "an allow whose tool left no marker did not run"
    make_stub
    stub_json permission-allow '{"kind": "allow", "updatedPermissions": null}' '{"text": "PreToolUse:Bash hook error: blocked", "is_error": true}' 2 true true false
    run_cc turns "$TEST_TMPDIR/claude" --probe "$STUB" --scenarios "$SCEN"
    assert_contains "$OUT" "TURNS_FAIL permission-allow tool-result-is-error" "an allow that came back as an error"
    make_stub
    stub_json permission-deny '{"kind": "deny", "reason": "The user denied this tool call in AFOS"}' '{"text": "(Bash completed with no output)", "is_error": false}' 2 true true true
    run_cc turns "$TEST_TMPDIR/claude" --probe "$STUB" --scenarios "$SCEN"
    assert_contains "$OUT" "TURNS_FAIL permission-deny reason-missing" "a deny whose message is not what came back"
    make_stub
    stub_json permission-without-afos '{"kind": "none"}' null 1 false false false
    run_cc turns "$TEST_TMPDIR/claude" --probe "$STUB" --scenarios "$SCEN"
    assert_contains "$OUT" "ORACLE_LOST permission-without-afos" "no console dialog without AFOS = the oracle is blind"
    make_stub
    stub_json permission-without-afos '{"kind": "none"}' null 1 true true false
    run_cc turns "$TEST_TMPDIR/claude" --probe "$STUB" --scenarios "$SCEN"
    assert_contains "$OUT" "TURNS_FAIL permission-without-afos held-without-afos" "a hold with no heartbeat"
    make_stub
    stub_json permission-not-for-questions '{"kind": "none"}' null 1 true true false
    run_cc turns "$TEST_TMPDIR/claude" --probe "$STUB" --scenarios "$SCEN"
    assert_contains "$OUT" "TURNS_FAIL permission-not-for-questions held-without-afos" "a question held as a permission is the S4 blocker shape"
    make_stub
    stub_json permission-not-for-questions '{"kind": "none"}' null 1 false false false
    run_cc turns "$TEST_TMPDIR/claude" --probe "$STUB" --scenarios "$SCEN"
    assert_contains "$OUT" "ORACLE_LOST permission-not-for-questions" "no picker for the stepped-aside question = blind"
}

test_turns_fail_when_answer_missing_from_tool_result() {
    make_stub
    stub_json ask-single '{"kind": "answers", "answers": {"Q-TURNS: which route carries this answer?": "The AFOS slot (Recommended)"}}' \
        '{"text": "Your questions have been answered: \"Q-TURNS: which route carries this answer?\"=\"The built-in picker\". You can now continue.", "is_error": false}' 2 true false
    run_cc turns "$TEST_TMPDIR/claude" --probe "$STUB" --scenarios "$SCEN"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | grep -E 'ask-single|scenarios' | tr '\n' ';' | cut -c1-500)"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "TURNS_FAIL ask-single answer-missing" "the slot's answer is not in what Claude Code sent back"
    assert_contains "$OUT" "The AFOS slot (Recommended)" "the expected wording is named"
    assert_contains "$OUT" "TURNS_OK ask-decline" "the other scenarios still run and report"
    assert_contains "$OUT" "TURNS_FAIL 1 of 7 scenarios"
}

test_turns_fail_when_picker_drawn_despite_hold() {
    make_stub
    stub_json ask-single '{"kind": "answers", "answers": {"Q-TURNS: which route carries this answer?": "The AFOS slot (Recommended)"}}' \
        '{"text": "Your questions have been answered: \"Q-TURNS: which route carries this answer?\"=\"The AFOS slot (Recommended)\".", "is_error": false}' 2 true true
    run_cc turns "$TEST_TMPDIR/claude" --probe "$STUB" --scenarios "$SCEN"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | grep ask-single | tr '\n' ';' | cut -c1-300)"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "TURNS_FAIL ask-single picker-drawn"
}

test_turns_fail_when_no_slot_or_no_tool_result() {
    make_stub
    stub_json ask-single '{"kind": "none"}' null 1 false false
    stub_json ask-decline '{"kind": "deny", "reason": "The user declined to answer (Decline in AFOS). STOP."}' null 2 true false
    run_cc turns "$TEST_TMPDIR/claude" --probe "$STUB" --scenarios "$SCEN"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | grep -E 'ask-(single|decline)' | tr '\n' ';' | cut -c1-400)"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "TURNS_FAIL ask-single no-slot" "AFOS running but the hook never published the question"
    assert_contains "$OUT" "TURNS_FAIL ask-decline no-tool-result" "the deny never came back as a tool_result"
    assert_contains "$OUT" "TURNS_FAIL 2 of 7 scenarios"
}

test_turns_oracle_lost_when_positive_control_draws_no_picker() {
    make_stub
    stub_json ask-without-afos '{"kind": "none"}' null 1 false false
    run_cc turns "$TEST_TMPDIR/claude" --probe "$STUB" --scenarios "$SCEN"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | grep -E 'without-afos' | tr '\n' ';' | cut -c1-300)"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "ORACLE_LOST ask-without-afos" "no picker without AFOS = the oracle is blind, never a pass"
    assert_not_contains "$OUT" "TURNS_OK 7 scenarios"
}

test_turns_fail_when_held_without_afos() {
    make_stub
    stub_json ask-without-afos '{"kind": "none"}' null 1 true false
    run_cc turns "$TEST_TMPDIR/claude" --probe "$STUB" --scenarios "$SCEN"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | grep -E 'without-afos' | tr '\n' ';' | cut -c1-300)"
    assert_eq 1 "$RC"
    assert_contains "$OUT" "TURNS_FAIL ask-without-afos held-without-afos" "a hold with no heartbeat is the CFG-1503 lockout shape"
}

test_turns_garbage_probe_exit_2() {
    make_stub
    RC=0; OUT=$(STUB_GARBAGE=1 bash "$CC" turns "$TEST_TMPDIR/claude" --probe "$STUB" --scenarios "$SCEN" 2>&1) || RC=$?
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';' | cut -c1-200)"
    assert_eq 2 "$RC" "a probe that prints no JSON is a broken check, never a verdict"
    assert_not_contains "$OUT" "TURNS_OK"
}

test_turns_missing_binary_or_scenarios_exit_2() {
    run_cc turns "$TEST_TMPDIR/nope/claude"
    echo "    measured: rc=$RC, $OUT"
    assert_eq 2 "$RC"
    assert_contains "$OUT" "nope/claude"
    printf 'bin\n' > "$TEST_TMPDIR/claude"
    run_cc turns "$TEST_TMPDIR/claude" --scenarios "$TEST_TMPDIR/empty"
    echo "    measured: rc=$RC, $OUT"
    assert_eq 2 "$RC" "no scenario files = nothing to judge"
}

test_scenario_files_are_well_formed() {
    local f n
    n=0
    for f in "$SCENARIOS"/*.json; do
        n=$((n + 1))
        python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["name"] == sys.argv[2], "name matches the file"
perm = d.get("event") == "PermissionRequest"
guard = perm and d["expect"].get("slot") is False   # S4: a question raising PermissionRequest must NOT be held (AFOS on, no slot)
tool = d["turns"][0]["content"][-1]["name"]
assert tool == d.get("main_tool", "AskUserQuestion") and tool == ("AskUserQuestion" if guard or not perm else "Bash") and d["turns"][0]["stop_reason"] == "tool_use"
assert d["expect"]["tool_result"] in (("allow", "deny", "none") if perm else ("answers", "deny", "none")) and isinstance(d["expect"]["picker"], bool)
assert (d["slot"] is None) == (d["expect"]["tool_result"] == "none") and (guard or d["afos"] == (d["slot"] is not None))
if perm:   # S4: `default` mode (the prompt is drawn), the nudge pre-answered, the slot a permission body, the console dialog expected alongside
    assert d["settings"]["permissions"]["defaultMode"] == "default" and d["claude_json"]["hasSeenAutoDefaultNudge"] is True
    assert d["expect"]["picker"] is True and (d["slot"] is None or set(d["slot"]) == {"permission"})
if guard:
    assert d["afos"] is True and d["slot"] is None
' "$f" "$(basename "$f" .json)" || assert_eq ok "malformed" "$f"
    done
    echo "    measured: $n scenario files"
    assert_eq 7 "$n" "ask-single, ask-decline, ask-without-afos, permission-allow, permission-deny, permission-without-afos, permission-not-for-questions"
}

# ── live: one run per candidate binary ──────────────────────────────────────────────────────────────────────────────
live_binaries() { ls -d "$CANDIDATES"/*/package/claude 2>/dev/null || true; }

test_live_turns() {
    local ver
    ver=$(basename "$(dirname "$(dirname "$LIVE_BIN")")")
    run_cc turns "$LIVE_BIN"
    echo "    measured ($ver): rc=$RC"; printf '%s\n' "$OUT" | sed 's/^/      /'
    assert_eq 0 "$RC" "cc-contract.sh turns on $ver"
    assert_contains "$OUT" "TURNS_OK ask-single"
    assert_contains "$OUT" "TURNS_OK ask-decline"
    assert_contains "$OUT" "TURNS_OK ask-without-afos"
    assert_contains "$OUT" "TURNS_OK permission-allow (tool ran: marker=true, is_error=false" "S4: the slot's Allow once let the Bash call run (the console dialog, drawn alongside, comes and goes between the probe's frames when the slot answers at once)"
    assert_contains "$OUT" "TURNS_OK permission-deny" "S4: the slot's Deny came back as the tool_result"
    assert_contains "$OUT" "not into that folder, use tmp/ instead" "with the user's words in it"
    assert_contains "$OUT" "TURNS_OK permission-without-afos (picker drawn: proceed" "S4 control: without AFOS the console dialog alone, no slot"
    assert_contains "$OUT" "TURNS_OK permission-not-for-questions (picker drawn:" "S4 guard: a question's PermissionRequest is stepped aside — its own picker, no permission slot"
    assert_contains "$OUT" "TURNS_OK 7 scenarios"
    assert_contains "$OUT" "The AFOS slot (Recommended)" "the slot's pick (option 2) is what Claude Code sent back to the model"
    assert_contains "$OUT" "The user declined to answer (Decline in AFOS)" "the slot's decline reason reached the model"
}

suite_header "cc-contract.sh turns + fake_anthropic.py + turns_probe.py (CFG-1542 S3)"
run_test "frame: a text turn streams in the Messages API order" test_frame_event_order_text_turn
run_test "frame: a tool_use block with input_json_delta" test_frame_tool_use_block_with_input_json_delta
run_test "frame: an explicit tool_use id is kept" test_frame_explicit_tool_use_id_is_kept
run_test "socket: main vs side routing, records" test_socket_main_and_side_routing_and_records
run_test "socket: turns advance, then SCENARIO_EXHAUSTED" test_socket_turns_advance_then_exhaust
run_test "socket: non-streaming message, count_tokens, models, unknown → 404" test_socket_non_streaming_and_other_routes
run_test "turns: all seven scenarios pass → TURNS_OK, exit 0" test_turns_all_good
run_test "turns: the permission verdicts — tool-not-run, tool-result-is-error, reason-missing, ORACLE_LOST, held-without-afos (S4)" test_turns_permission_failures_are_named
run_test "turns: the slot's answer missing from the tool_result → TURNS_FAIL answer-missing" test_turns_fail_when_answer_missing_from_tool_result
run_test "turns: picker drawn although held → TURNS_FAIL picker-drawn" test_turns_fail_when_picker_drawn_despite_hold
run_test "turns: no slot / no tool_result → TURNS_FAIL named" test_turns_fail_when_no_slot_or_no_tool_result
run_test "turns: positive control draws no picker → ORACLE_LOST" test_turns_oracle_lost_when_positive_control_draws_no_picker
run_test "turns: held without AFOS → TURNS_FAIL held-without-afos" test_turns_fail_when_held_without_afos
run_test "turns: probe prints no JSON → exit 2" test_turns_garbage_probe_exit_2
run_test "turns: missing binary or scenarios → exit 2" test_turns_missing_binary_or_scenarios_exit_2
run_test "scenarios: the seven files are well-formed" test_scenario_files_are_well_formed
LIVE_FOUND=0
for LIVE_BIN in $(live_binaries); do
    LIVE_FOUND=1
    run_test "live: cc-contract.sh turns on $(basename "$(dirname "$(dirname "$LIVE_BIN")")")" test_live_turns
done
[[ $LIVE_FOUND -eq 1 ]] || skip_test "live: cc-contract.sh turns on a candidate binary" "no binary under $CANDIDATES/*/package/claude (set CC_CANDIDATES_DIR)"
suite_summary
