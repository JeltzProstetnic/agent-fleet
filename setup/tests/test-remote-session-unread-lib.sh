#!/usr/bin/env bash
# Tests for setup/scripts/remote-session-unread-lib.sh (CFG-1476): the way out of an AskUserQuestion whose picker is up but whose
# options cannot be read from the screen. Live 2026-12-12 16:52–18:12 (pid 1929096): the AFOS hold ran out, Claude Code drew its
# own picker with a 15-character header, lib-rs-screen.py found no anchor, and answer / decline / chat-about ALL refused "cannot be
# read — nothing typed" — the AFOS card had no way out. Here the lib's own pieces: the transcript pin check, the refusal's wording,
# _rs_ask_unread's two codes, the dry run's line. The verbs end to end (Esc, exit codes, the simulator) run in
# test-remote-session-answer.sh. The target is a fixture /proc pid (lib-remote-session-fixture.sh); nothing here touches a real session.
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/lib-remote-session-fixture.sh"
suite_header "remote-session-unread-lib.sh (CFG-1476: decline from the transcript when the picker cannot be read)"

# u_setup [question] — a claude pid whose record names sid-<pid> and whose transcript holds ONE open AskUserQuestion
u_setup() {
    a_setup
    U_PID=$(a_spawn claude /dev/pts/42 /tmp/proj claude)
    printf '{"pid":%s,"sessionId":"sid-%s","cwd":"/tmp/proj","status":"waiting"}\n' "$U_PID" "$U_PID" > "$CC/sessions/$U_PID.json"
    mkdir -p "$CC/projects/p"; U_TR="$CC/projects/p/sid-$U_PID.jsonl"
    python3 - "$U_TR" "${1-Q-AOS-REL-1212c — Release CFG-1451 (the × on a session tab asks) and restart AFOS?}" <<'PY'
import json, sys
tu = {"type": "tool_use", "id": "toolu_u", "name": "AskUserQuestion", "input": {"questions": [
      {"question": sys.argv[2], "header": "Q-AOS-REL-1212c", "options": [{"label": "Restart now"}, {"label": "Wait"}]}]}}
open(sys.argv[1], "w").write(json.dumps({"type": "assistant", "message": {"content": [tu]}}) + "\n")
PY
}
u_result() {   # the round's tool_result lands in the transcript
    printf '%s\n' '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"toolu_u","content":"User declined to answer questions"}]}}' >> "$U_TR"
}
# u_run <bash> — in a shell with the driver's libs loaded (as remote-session.sh sources them), the fixture's env
u_run() { ( source "$RS"; RS_ANSWER_GONE_WAIT=1 RS_ANSWER_POLL=0.05; eval "$1" ) 2>&1; }
u_teardown() { a_teardown; }

t_pinned_whole_and_opening() {
    u_setup
    local out
    out=$(u_run 'ANS_QUESTION=""; rs_ask_transcript_pinned '"$U_PID"' && echo "OK:$RS_UNREAD_Q"')
    assert_contains "$out" "OK:Q-AOS-REL-1212c — Release CFG-1451" "no pin: the open question, its text read" || { u_teardown; return 1; }
    out=$(u_run 'ANS_QUESTION="Q-AOS-REL-1212c — Release CFG-1451 (the × on a session tab asks) and restart AFOS?"; rs_ask_transcript_pinned '"$U_PID"' && echo OK')
    assert_contains "$out" "OK" "the whole text pins it" || { u_teardown; return 1; }
    out=$(u_run 'ANS_QUESTION="Q-AOS-REL-1212c — Release …"; rs_ask_transcript_pinned '"$U_PID"' && echo OK')
    assert_contains "$out" "OK" "an opening ending in … pins it (CFG-1390)" || { u_teardown; return 1; }
    out=$(u_run 'ANS_QUESTION="Q-AOS-REL-1212c — Release..."; rs_ask_transcript_pinned '"$U_PID"' && echo OK')
    assert_contains "$out" "OK" "… or in ..." || { u_teardown; return 1; }
    # the pin as the verb takes it (rs_pin_args → rs_answer_args → lib-rs-screen.py norm): stray whitespace and a trailing glyph are no mismatch
    out=$(u_run 'RS_GATE_WHAT=decline; rs_pin_args question "Q-AOS-REL-1212c   — Release CFG-1451 (the × on a session tab asks) and restart AFOS? ✢" && rs_ask_transcript_pinned '"$U_PID"' && echo OK')
    assert_contains "$out" "OK" "whitespace and a trailing spinner glyph in the pin are no mismatch (norm)" || { u_teardown; return 1; }
    u_teardown
}
run_test "rs_ask_transcript_pinned: no pin, the whole text, an opening (… / ...), a glyph-tailed pin all confirm the open question" t_pinned_whole_and_opening

t_pinned_refusals() {
    u_setup
    local out rc
    out=$(u_run 'ANS_QUESTION="Q-AOS-REL-1212d — something else?"; rs_ask_transcript_pinned '"$U_PID"'; echo "rc=$? $RS_REASON"')
    assert_contains "$out" "rc=1" "another question: 1" || { u_teardown; return 1; }
    assert_contains "$out" "not the pinned" "names the mismatch" || { u_teardown; return 1; }
    assert_contains "$out" "Q-AOS-REL-1212c — Release CFG-1451" "and the transcript's question" || { u_teardown; return 1; }
    out=$(u_run 'ANS_QUESTION="Q-AOS-REL-1212d …"; rs_ask_transcript_pinned '"$U_PID"'; echo "rc=$?"')
    assert_contains "$out" "rc=1" "an opening that differs inside: 1" || { u_teardown; return 1; }
    out=$(u_run 'ANS_QUESTION="…"; rs_ask_transcript_pinned '"$U_PID"'; echo "rc=$?"')
    assert_contains "$out" "rc=1" "an opening with no visible text pins nothing" || { u_teardown; return 1; }
    u_result
    out=$(u_run 'ANS_QUESTION=""; rs_ask_transcript_pinned '"$U_PID"'; echo "rc=$? $RS_REASON"')
    assert_contains "$out" "rc=1" "the tool_result in: no open question" || { u_teardown; return 1; }
    assert_contains "$out" "no open AskUserQuestion" "says so" || { u_teardown; return 1; }
    rm -f "$U_TR"
    out=$(u_run 'ANS_QUESTION=""; rs_ask_transcript_pinned '"$U_PID"'; echo "rc=$? $RS_REASON"')
    assert_contains "$out" "rc=1" "no transcript: 1" || { u_teardown; return 1; }
    assert_contains "$out" "no transcript" "says so"
    u_teardown
}
run_test "rs_ask_transcript_pinned: another question, a differing opening, an empty opening, a result in, no transcript → 1 with the reason" t_pinned_refusals

t_pinned_empty_question() {
    u_setup ""
    local out; out=$(u_run 'ANS_QUESTION=""; rs_ask_transcript_pinned '"$U_PID"'; echo "rc=$? $RS_REASON"')
    assert_contains "$out" "rc=1" "an open question without text: 1" || { u_teardown; return 1; }
    assert_contains "$out" "without a question text" "says so"
    u_teardown
}
run_test "rs_ask_transcript_pinned: an open AskUserQuestion with no question text confirms nothing" t_pinned_empty_question

t_reason_and_codes() {
    u_setup
    local out
    out=$(u_run 'rs_unread_reason 4242 "nothing typed"; echo "$RS_REASON"')
    assert_contains "$out" "pid 4242's screen cannot be read" "what is wrong" || { u_teardown; return 1; }
    assert_contains "$out" "picker is up" "the picker IS up — the console shows it" || { u_teardown; return 1; }
    assert_contains "$out" "Decline" "the way out, by name" || { u_teardown; return 1; }
    assert_contains "$out" "remote-session.sh 4242 decline" "and the verb for a console caller" || { u_teardown; return 1; }
    [[ "$out" == *"— nothing typed" ]] || { echo "the suffix is not last: '${out: -40}'" >&2; u_teardown; return 1; }
    out=$(u_run 'rs_unread_reason 4242; echo "[$RS_REASON]"')
    [[ "$out" == *"decline)]" ]] || { echo "without a suffix the reason ends with the verb: '${out: -30}'" >&2; u_teardown; return 1; }
    out=$(u_run '_rs_ask_unread 4242 1; echo "rc=$?"')
    assert_contains "$out" "rc=5" "blind allowed: 5 (rs_decline_ask takes the transcript path)" || { u_teardown; return 1; }
    out=$(u_run '_rs_ask_unread 4242 0; echo "rc=$? $RS_REASON"')
    assert_contains "$out" "rc=3" "blind not allowed: 3" || { u_teardown; return 1; }
    assert_contains "$out" "Decline" "with the refusal that names Decline"
    u_teardown
}
run_test "rs_unread_reason says what is wrong and names Decline; _rs_ask_unread: 5 when blind is allowed, else 3 with that reason" t_reason_and_codes

t_declined_wait() {
    u_setup
    local out
    out=$(u_run '_rs_unread_declined '"$U_PID"'; echo "rc=$?"')
    assert_contains "$out" "rc=1" "the question still open after the wait: 1" || { u_teardown; return 1; }
    u_result
    out=$(u_run '_rs_unread_declined '"$U_PID"'; echo "rc=$?"')
    assert_contains "$out" "rc=0" "the tool_result in: 0" || { u_teardown; return 1; }
    rm -f "$U_TR"
    out=$(u_run '_rs_unread_declined '"$U_PID"'; echo "rc=$?"')
    assert_contains "$out" "rc=0" "no transcript to read any more: the screen's verdict stands (0)"
    u_teardown
}
run_test "_rs_unread_declined: 1 while the transcript holds the open question, 0 once its tool_result is in or no transcript is readable" t_declined_wait

suite_summary
