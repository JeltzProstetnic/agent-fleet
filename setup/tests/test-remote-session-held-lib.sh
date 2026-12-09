#!/usr/bin/env bash
# Tests for setup/scripts/remote-session-held-lib.sh + remote-session.sh (CFG-1395): the driver's answer verbs while the
# target session's hook (afd-ask.sh) HOLDS its AskUserQuestion for AFOS. No picker is on that screen then, so `answer`,
# `answer-all`, `decline` and `chat-about` write the hook's slot ($AFD_MSG_DIR/.ask/<sid>.answer, the format of
# global/hooks/lib-afd-askslot.sh) instead of pressing keys — this is how a caretaker's answer, relayed from Telegram,
# reaches a held question. The target is a fixture /proc pid (lib-remote-session-fixture.sh); the "hook" is this test, which
# takes the file. Nothing here touches a real session.
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/lib-remote-session-fixture.sh"
suite_header "remote-session.sh answer verbs on a question held for AFOS (CFG-1395)"

HELD_LIB="$REPO_ROOT/setup/scripts/remote-session-held-lib.sh"

# h_setup — a claude pid whose session record names sid-<pid>, and a hold slot for it (holder = this test shell)
h_setup() {
    a_setup
    export AFD_MSG_DIR="$TEST_TMPDIR/msgs"; mkdir -p "$AFD_MSG_DIR/.ask"
    H_PID=$(a_spawn claude /dev/pts/42 /tmp/proj claude)
    printf '{"pid":%s,"sessionId":"sid-%s","cwd":"/tmp/proj","status":"busy"}\n' "$H_PID" "$H_PID" > "$CC/sessions/$H_PID.json"
    SLOT="$AFD_MSG_DIR/.ask/sid-$H_PID.json"; ANS="$AFD_MSG_DIR/.ask/sid-$H_PID.answer"
    python3 - "$SLOT" "$$" <<'PY'
import json, sys
qs = [{"question": "Q-R1 — which layout?", "header": "Layout", "multiSelect": False,
       "options": [{"label": "One card (Recommended)"}, {"label": "One card per question"}]},
      {"question": "Q-R2 — which details?", "header": "Detail", "multiSelect": True,
       "options": [{"label": "Descriptions"}, {"label": "Previews"}, {"label": "Nothing extra"}]},
      {"question": "Q-R3 — how does the session say it waits? " + "A long tail of explanation, repeated. " * 20, "header": "Signal", "multiSelect": False,
       "options": [{"label": "A ? badge"}, {"label": "A toast"}]}]
json.dump({"pid": int(sys.argv[2]), "sid": "sid-x", "project": "proj", "tool_use_id": "toolu_h", "mode": "afos", "q": "",
           "tool_input": {"questions": qs}}, open(sys.argv[1], "w"))
PY
}
h_one() {   # the slot holds ONE question (for `answer`)
    python3 - "$SLOT" "$$" <<'PY'
import json, sys
json.dump({"pid": int(sys.argv[2]), "sid": "sid-x", "project": "proj", "tool_use_id": "toolu_1", "mode": "afos",
           "tool_input": {"questions": [{"question": "Pick one?", "multiSelect": False, "options": [{"label": "Alpha"}, {"label": "Beta"}, {"label": "Gamma"}]}]}},
          open(sys.argv[1], "w"))
PY
}
h_teardown() { unset AFD_MSG_DIR; a_teardown; }
# h_run <args after the pid> — the driver's main on H_PID; a background "hook" takes the answer file after 0.3 s
h_run() {
    ( sleep 0.3; [[ -f "$ANS" ]] && { cp "$ANS" "$TEST_TMPDIR/taken.json"; rm -f "$ANS"; } ) &
    local w=$!
    ( source "$RS"; RS_START_PID=1 RS_HELD_WAIT=5 RS_ANSWER_POLL=0.05 main "$H_PID" "$@" 2>&1 ); local rc=$?
    wait "$w" 2>/dev/null || true
    return $rc
}
taken() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(json.dumps(d.get(sys.argv[2])) if len(sys.argv)>2 else json.dumps(d))' "$TEST_TMPDIR/taken.json" "$@" 2>/dev/null; }
ORD=(--ordered "fixture: the user picked this answer")

test_answer_all_writes_the_round_into_the_slot() {
    h_setup
    local out rc=0
    out=$(h_run answer-all q "Q-R1 — which layout?" 2 q "Q-R2 — which details?" "1 3" text "and tooltips" q "Q-R3 — how does the session say it waits? A long tail…" skip "${ORD[@]}") || rc=$?
    assert_eq "0" "$rc" "answered (rc=$rc, out: $out)"
    assert_contains "$out" "held for AFOS" "the note says the slot was written, no key (out: $out)"
    assert_eq '"answers"' "$(taken kind)" "an answers record"
    assert_eq '[{"picks": [2], "text": ""}, {"picks": [1, 3], "text": "and tooltips"}, {"picks": [], "text": ""}]' "$(taken answers)" "the pick, the boxes with the text, the skip — in the hook's shape"
    assert_eq '"driver"' "$(taken via)" "marked as the driver's"
    assert_file_not_exists "$ANS" "taken"
    h_teardown
}
run_test "1: answer-all on a held round writes the hook's slot — picks, boxes + text, skip — and types nothing" test_answer_all_writes_the_round_into_the_slot

test_answer_decline_and_chat_about() {
    h_setup; h_one
    local out rc=0
    out=$(h_run answer text "my own words, 7 of them" question "Pick one?" "${ORD[@]}") || rc=$?
    assert_eq "0" "$rc" "answer with text (rc=$rc, out: $out)"
    assert_eq '[{"picks": [], "text": "my own words, 7 of them"}]' "$(taken answers)" "the text as the answer"
    h_one; rc=0
    out=$(h_run answer 3 "${ORD[@]}") || rc=$?
    assert_eq "0" "$rc" "answer 3 without a pin (rc=$rc, out: $out)"
    assert_eq '[{"picks": [3], "text": ""}]' "$(taken answers)" "the third option"
    h_one; rc=0
    out=$(h_run decline question "Pick one?" "${ORD[@]}") || rc=$?
    assert_eq "0" "$rc" "decline (rc=$rc, out: $out)"
    assert_eq '"decline"' "$(taken kind)" "a decline record"
    h_one; rc=0
    out=$(h_run chat-about "${ORD[@]}") || rc=$?
    assert_eq "0" "$rc" "chat-about (rc=$rc, out: $out)"
    assert_eq '"chat"' "$(taken kind)" "a chat record"
    assert_eq '""' "$(taken line)" "with no line — the caller's send brings it, as today"
    h_teardown
}
run_test "2: answer (text / number), decline and chat-about on a held question write the matching records" test_answer_decline_and_chat_about

test_refusals_nothing_written() {
    h_setup; h_one
    local out rc=0
    out=$(h_run answer 2 question "Something else?" "${ORD[@]}") || rc=$?
    assert_eq "3" "$rc" "a pin that is not the held question: exit 3 (rc=$rc)"
    assert_contains "$out" "not the pinned" "naming both (out: $out)"
    assert_file_not_exists "$ANS" "nothing written"
    rc=0; out=$(h_run answer 7 "${ORD[@]}") || rc=$?
    assert_eq "3" "$rc" "option 7 of 3: exit 3 (rc=$rc)"
    assert_contains "$out" "3 options" "saying how many there are (out: $out)"
    h_setup; rc=0
    out=$(h_run answer 1 "${ORD[@]}") || rc=$?
    assert_eq "3" "$rc" "answer on a 3-question round: exit 3 (rc=$rc)"
    assert_contains "$out" "answer-all" "pointing at answer-all (out: $out)"
    rc=0; out=$(h_run answer-all q "Q-R1 — which layout?" skip q "Q-R2 — which details?" skip q "Q-R3 — how does the session say it waits? A long tail…" skip "${ORD[@]}") || rc=$?
    assert_eq "2" "$rc" "every question skipped: refused by the verb's own parser, as before (rc=$rc, out: $out)"
    assert_contains "$out" "decline is the verb" "with its reason"
    assert_file_not_exists "$ANS" "nothing written"
    h_teardown
}
run_test "3: a wrong pin, an option out of range, answer on a round, or an all-skip round write nothing (exit 3)" test_refusals_nothing_written

test_dead_hook_and_no_hold_keep_the_keystroke_path() {
    h_setup; h_one
    python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); d["pid"]=999999; json.dump(d, open(sys.argv[1],"w"))' "$SLOT"
    local out rc=0
    out=$(h_run answer 1 "${ORD[@]}") || rc=$?
    assert_file_not_exists "$SLOT" "a dead hook's slot is removed"
    assert_not_contains "$out" "held for AFOS" "and the verb goes the keystroke way (here: refused for want of a screen; out: $out)"
    rc=0; out=$(h_run answer 1 --dry-run "${ORD[@]}") || rc=$?
    assert_not_contains "$out" "held for AFOS" "no hold, no held line in the plan (out: $out)"
    h_one; rc=0
    out=$(h_run answer 1 --dry-run "${ORD[@]}") || rc=$?
    assert_contains "$out" "held for AFOS by its hook" "a held question is named in the dry-run plan (out: $out)"
    assert_file_not_exists "$ANS" "a dry run writes nothing"
    h_teardown
}
run_test "4: a dead hook's slot is dropped (keys as before); --dry-run names a live hold and writes nothing" test_dead_hook_and_no_hold_keep_the_keystroke_path

test_hook_not_taking_is_exit_4_and_the_hold_ending_is_exit_3() {
    h_setup; h_one
    local out rc=0
    out=$( ( source "$RS"; RS_START_PID=1 RS_HELD_WAIT=1 RS_ANSWER_POLL=0.05 main "$H_PID" answer 2 "${ORD[@]}" 2>&1 ) ) || rc=$?
    assert_eq "4" "$rc" "written, not taken within RS_HELD_WAIT: exit 4 (rc=$rc)"
    assert_contains "$out" "has not taken it" "saying so (out: $out)"
    assert_file_exists "$ANS" "the answer stays for the hook"
    rm -f "$ANS"; h_one; rc=0
    ( sleep 0.3; rm -f "$SLOT" ) &
    out=$( ( source "$RS"; RS_START_PID=1 RS_HELD_WAIT=5 RS_ANSWER_POLL=0.05 main "$H_PID" answer 2 "${ORD[@]}" 2>&1 ) ) || rc=$?
    wait
    assert_eq "3" "$rc" "the hold ended before the answer was taken: exit 3 (rc=$rc, out: $out)"
    assert_file_not_exists "$ANS" "the untaken answer is dropped"
    h_teardown
}
run_test "5: an answer the hook does not take is exit 4 (left for it); a hold that ends meanwhile drops it (exit 3)" test_hook_not_taking_is_exit_4_and_the_hold_ending_is_exit_3

suite_summary
