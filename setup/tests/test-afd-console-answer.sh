#!/usr/bin/env bash
# Tests for global/hooks/lib-afd-console.sh and its callers (CFG-1363; the owner 2026-12-08: "answers coming in on afos or
# console should unblock afk waiting question if possible and propose afk off to user"). Measured in the cfg
# transcript of 2026-12-08 12:08Z: while afd-relay.sh blocks an AskUserQuestion in PreToolUse no picker is up; a line
# typed at the console is queued as a mid-turn message, its UserPromptSubmit hooks fire AT ONCE (context-budget.sh
# 70 ms, afk-deactivate.sh 260 ms after the keystroke) and the text is absorbed into the running turn later. So the
# prompt hook hands the typed line to the waiting relay through $AFD_MSG_DIR/.console/<sid>(.answer); the relay maps
# it like a Telegram reply, records "answered via console" and tells the model to propose `afk off` once per AFK
# stint; a LATE Telegram reply to such a question gets one line back and is dropped (Q-1363-LATE); remote-session's
# dialog gate lets AFOS type while the relay — not a picker — holds the question. Nothing here reaches a network.
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/lib-remote-session-fixture.sh"

CONSOLE_LIB="$REPO_ROOT/global/hooks/lib-afd-console.sh"
MSG_LIB="$REPO_ROOT/global/hooks/lib-afd-msg.sh"
RELAY="$REPO_ROOT/global/hooks/afd-relay.sh"
PROMPT_HOOK="$REPO_ROOT/global/hooks/afk-deactivate.sh"
LIB="$REPO_ROOT/setup/scripts/remote-session-lib.sh"   # a_setup sources it (and the submit lib with it)

suite_header "lib-afd-console.sh (console/AFOS answer to a waiting AFK question — CFG-1363)"

setup_env() {
    export HOME="$TEST_TMPDIR/home"
    export AFD_MSG_DIR="$HOME/.afd-msgs" AFD_AFK_POLL_INTERVAL=1
    unset AFD_PROJECT_ROOTS AFD_AFK_TIMEOUT CARE_FILE
    mkdir -p "$HOME/.local/bin" "$HOME/.claude/logs" "$HOME/proj-a"
    # 2026-12-21 01:03-01:04: the "show care" case below ran the REAL fleet-care.sh show (the hook finds the config repo,
    # tmux is the real server) and opened three Windows Terminal tabs on the user's desktop. A stub, always.
    printf '#!/usr/bin/env bash\necho "stub fleet-care $*" >> "%s/fleet-care.calls"\n' "$HOME" > "$HOME/fleet-care-stub.sh"
    export FLEET_CARE_SCRIPT="$HOME/fleet-care-stub.sh"
    git -C "$HOME/proj-a" init -q
    # Mock afd: notify numbers from #42 and logs its argv; poll never answers (free text comes as a message) and
    # snapshots the console slot, so a test can see what the relay wrote while it waited; messages hands out
    # $HOME/pending.jsonl once.
    cat > "$HOME/.local/bin/afd" << 'EOF'
#!/usr/bin/env bash
case "$1" in
  notify)
    n=$(( $(cat "$HOME/next-id" 2>/dev/null || echo 41) + 1 )); echo "$n" > "$HOME/next-id"
    python3 -c 'import json,sys; print(json.dumps({"id":int(sys.argv[1]),"args":sys.argv[2:]}))' "$n" "${@:2}" >> "$HOME/notify.jsonl"
    echo "Notification #$n sent to all" ;;
  poll) cat "$AFD_MSG_DIR/.console/"* >> "$HOME/slot.hist" 2>/dev/null; exit 1 ;;
  messages) [[ -f "$HOME/pending.jsonl" ]] && { cat "$HOME/pending.jsonl"; rm -f "$HOME/pending.jsonl"; } ;;
  message|questions) exec python3 "$AFD_MOCK_PY" "$@" ;;
esac
exit 0
EOF
    chmod +x "$HOME/.local/bin/afd"
    touch "$HOME/.afd-afk"
}
# shellcheck source=lib-afd-late-fixtures.sh
source "$(dirname "$0")/lib-afd-late-fixtures.sh"   # CFG-1784: the server rows a late answer is judged from (AFD_MOCK_PY exported)

REC() { echo "$AFD_MSG_DIR/.asked.jsonl"; }
SLOT() { echo "$AFD_MSG_DIR/.console/$1"; }
events() { # events <ev> [field]
    python3 -c '
import json, sys
for l in open(sys.argv[1]):
    e = json.loads(l)
    if e.get("ev") == sys.argv[2]:
        print(e.get(sys.argv[3], "") if len(sys.argv) > 3 else json.dumps(e))' "$(REC)" "$@" 2>/dev/null
}
sent() { python3 -c 'import json,sys; print(json.loads(open(sys.argv[1]).read().splitlines()[int(sys.argv[2])-1])["args"][1])' "$HOME/notify.jsonl" "$1" 2>/dev/null; }
sent_count() { grep -c . "$HOME/notify.jsonl" 2>/dev/null || echo 0; }

# ask <sid> — the relay on one AskUserQuestion (options Alpha / Beta); RC, OUT, ERR. The wait is AFD_AFK_TIMEOUT (20 s).
ask() {
    local j
    j=$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"AskUserQuestion","session_id":sys.argv[1],"cwd":sys.argv[2],"tool_input":{"questions":[{"question":"Which way?","header":"H","multiSelect":False,"options":[{"label":"Alpha","description":"x"},{"label":"Beta","description":"y"}]}]}}))' "$1" "$HOME/proj-a")
    RC=0
    OUT=$(printf '%s' "$j" | AFD_AFK_TIMEOUT="${AFK_WAIT:-20}" AFD_RELAY_PARENT_PID="$$" bash "$RELAY" 2>"$TEST_TMPDIR/err") || RC=$?
    ERR=$(cat "$TEST_TMPDIR/err")
}
# type_line <sid> <text> — CC's UserPromptSubmit for a line typed at that session's console; stdout → prompt.out
type_line() {
    local j
    j=$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"UserPromptSubmit","session_id":sys.argv[1],"prompt":sys.argv[2],"cwd":sys.argv[3]}))' "$1" "$2" "$HOME/proj-a")
    printf '%s' "$j" | bash "$PROMPT_HOOK" > "$TEST_TMPDIR/prompt.out" 2>&1 || true
}
hso() { printf '%s' "$OUT" | python3 -c 'import json,sys; d=json.load(sys.stdin)["hookSpecificOutput"]; v=d.get(sys.argv[1],""); print(v["answers"].get("Which way?","") if sys.argv[1]=="updatedInput" and v else v)' "$1" 2>/dev/null; }
# console_round <sid> <text> — a relayed question answered by <text> typed at the console 1.5 s in
console_round() {
    ( sleep 1.5; type_line "$1" "$2" ) &
    ask "$1"
    wait
}

# ── the relay takes the typed line ───────────────────────────────────────────

test_console_line_answers_the_waiting_question() {
    setup_env
    console_round s1 "2"
    assert_eq "0" "$RC" "the typed line ends the wait as an allowed tool call (rc=$RC, err: $ERR)"
    assert_eq "Beta" "$(hso updatedInput)" "'2' maps to the second option, as a Telegram '2' would (out: $OUT)"
    assert_contains "$(hso permissionDecisionReason)" "Answered at the console (AFK)" "the decision names where the answer came from"
    assert_contains "$(hso additionalContext)" "afk off" "the model is told to propose afk off (ctx: $(hso additionalContext))"
    assert_contains "$(hso additionalContext)" "do not switch it off" "but never to switch it off itself"
    assert_contains "$(hso additionalContext)" "mid-turn" "and that the same text may also arrive as a mid-turn message"
    assert_contains "$(cat "$HOME/slot.hist" 2>/dev/null)" " 42 proj-a" "while it waited the relay held the console slot '<pid> <question> <project>' (hist: $(cat "$HOME/slot.hist" 2>/dev/null))"
    assert_file_not_exists "$(SLOT s1)" "the slot is gone once answered"
    assert_file_not_exists "$(SLOT s1).answer" "and so is the hand-off"
    assert_file_not_exists "$AFD_MSG_DIR/.waiting/proj-a" "the Telegram waiting marker is gone"
    assert_eq "answered" "$(events outcome outcome)" "the record says answered"
    assert_eq "console" "$(events outcome via)" "via the console"
    assert_eq "2" "$(events outcome answer)" "with his answer as typed"
    assert_eq "1" "$(sent_count)" "nothing but the question went to Telegram (no 'working on', no echo)"
    assert_contains "$(cat "$TEST_TMPDIR/prompt.out")" "#42" "the prompt hook told the model its line went to question #42 (out: $(cat "$TEST_TMPDIR/prompt.out"))"
}
run_test "1: a line typed at the console while the relay waits is the answer, mapped like a Telegram reply" test_console_line_answers_the_waiting_question

test_free_text_is_an_other_answer() {
    setup_env
    console_round s2 "do both, Alpha first"
    assert_eq "0" "$RC" "allowed (rc=$RC, err: $ERR)"
    assert_eq "do both, Alpha first" "$(hso updatedInput)" "free text becomes the answer as typed (out: $OUT)"
    assert_eq "do both, Alpha first" "$(events outcome answer)" "and is recorded"
}
run_test "2: free text typed at the console is an Other answer" test_free_text_is_an_other_answer

test_afk_off_is_proposed_once_per_afk_stint() {
    setup_env
    console_round s1 "1"
    assert_contains "$(hso additionalContext)" "afk off" "first console answer of the stint: propose afk off"
    console_round s1 "2"
    assert_eq "0" "$RC" "second question answered too (rc=$RC, err: $ERR)"
    assert_not_contains "$(hso additionalContext)" "afk off" "second console answer in the same AFK stint: no second proposal (ctx: $(hso additionalContext))"
    touch -d "@$(( $(date +%s) + 5 ))" "$HOME/.afd-afk"   # AFK switched on again, later
    console_round s1 "1"
    assert_contains "$(hso additionalContext)" "afk off" "a new AFK stint: proposed again"
}
run_test "3: afk off is proposed once per AFK stint" test_afk_off_is_proposed_once_per_afk_stint

# ── the prompt hook's side ───────────────────────────────────────────────────

test_prompt_hook_hands_over_only_a_real_typed_line() {
    setup_env
    mkdir -p "$AFD_MSG_DIR/.console"; echo "$$ 42 proj-a" > "$(SLOT s9)"   # a live relay ($$ is alive) holds #42
    type_line s9 "1"
    assert_eq "1" "$(cat "$(SLOT s9).answer" 2>/dev/null)" "a typed line is handed to the relay"
    assert_contains "$(cat "$TEST_TMPDIR/prompt.out")" "#42" "and the model is told (out: $(cat "$TEST_TMPDIR/prompt.out"))"
    type_line s9 "2"
    assert_eq "1" "$(cat "$(SLOT s9).answer" 2>/dev/null)" "a second line while the first still waits does not replace it"
    rm -f "$(SLOT s9).answer"
    type_line s9 "afk off"
    assert_file_not_exists "$HOME/.afd-afk" "'afk off' ends AFK as before"
    assert_file_not_exists "$(SLOT s9).answer" "and is not the answer (the relay sees AFK off and asks again)"
    touch "$HOME/.afd-afk"
    local c; for c in cls end lrn lsd "re-ask" "loop off" "care off" "show care"; do
        type_line s9 "$c"
        assert_file_not_exists "$(SLOT s9).answer" "a whole-message quick command ('$c') is never the answer"
    done
    type_line s9 $'<task-notification>\n<summary>agent said 1</summary>\n</task-notification>'
    assert_file_not_exists "$(SLOT s9).answer" "a harness-delivered turn is never the answer"
    type_line s9 ""
    assert_file_not_exists "$(SLOT s9).answer" "an empty line is not an answer"
    type_line other "1"
    assert_file_not_exists "$(SLOT s9).answer" "another session's line is not this relay's answer"
    assert_file_not_exists "$(SLOT other).answer" "and nobody waits for it"
    echo "999999 43 proj-a" > "$(SLOT s8)"
    type_line s8 "1"
    assert_file_not_exists "$(SLOT s8).answer" "a dead relay's slot takes no answer"
    assert_file_not_exists "$(SLOT s8)" "and is removed"
    type_line s7 "1"
    assert_not_contains "$(cat "$TEST_TMPDIR/prompt.out")" "CONSOLE_ANSWER" "no slot, no note: an ordinary prompt is untouched"
}
run_test "4: the prompt hook hands over a typed line only to a live relay of its own session, never a command or a synthetic turn" test_prompt_hook_hands_over_only_a_real_typed_line

# ── a late Telegram reply (Q-1363-LATE) ──────────────────────────────────────

record() { printf '%s\n' "$@" >> "$(REC)"; }
msg() { printf '{"id":%s,"message":%s,"timestamp":"t","persona":"Bot"%s}' "$1" "$(python3 -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$2")" "${3:+,$3}"; }
route() { ( source "$MSG_LIB"; afd_route_messages proj-a ) 2>/dev/null; }

test_late_telegram_reply_gets_one_line_and_is_dropped() {
    setup_env
    mkdir -p "$AFD_MSG_DIR" "$HOME/notifs"
    # CFG-1784: the facts are the server's rows (the questions, his messages) and the consent record (the console answer to
    # #42 with ref "#42", source console; the in-time Telegram answer to #40, ref "#40 m100") — never the record below
    record '{"ev":"asked","q":42,"project":"proj-a","sid":"s1","pid":"1","question":"Which way?","wait":20,"at":1}' \
           '{"ev":"outcome","q":42,"outcome":"answered","told":"","via":"console","answer":"2","at":2}'
    local now; now=$(date +%s)
    afd_fx_question 40 proj-a $((now - 900)) '{"questions":[{"question":"Old one?","header":"Old","options":[{"label":"yes"},{"label":"no"}]}]}' s1
    afd_fx_question 42 proj-a $((now - 600)) '{"questions":[{"question":"Which way?","header":"Way","options":[{"label":"left"},{"label":"right"}]}]}' s1
    afd_fx_inbound 100 '@proj-a yes' $((now - 800))
    mkdir -p "$HOME/.local/state/fleet-consent"
    printf '{"time":"%s","session":"s1","header":"Old","question":"Old one?","answer":"yes","source":"telegram","ref":"#40 m100"}\n{"time":"%s","session":"s1","header":"Way","question":"Which way?","answer":"2","source":"console","ref":"#42"}\n' \
        "$(date -d "@$((now - 800))" +%Y-%m-%dT%H:%M:%S)" "$(date -d "@$((now - 300))" +%Y-%m-%dT%H:%M:%S)" >> "$HOME/.local/state/fleet-consent/answers.jsonl"
    afd_fx_inbound 120 '1' "$now" '{"reply_to":42}'; afd_fx_inbound 121 '42 1' "$now"; afd_fx_inbound 122 'later' "$now" '{"reply_to":40}'
    { afd_fx_line 120; afd_fx_line 121; afd_fx_line 122; } > "$HOME/pending.jsonl"
    route
    local q; q=$(cat "$AFD_MSG_DIR/proj-a.jsonl" 2>/dev/null)
    assert_not_contains "$q" '"id": 120,' "a Reply to the console-answered question is not delivered (queue: $q)"
    assert_not_contains "$q" '"id": 121,' "nor a line leading with its number"
    assert_contains "$q" '"id": 122,' "a Reply with free text to a question answered on Telegram is delivered as his words (queue: $q)"
    assert_contains "$q" "already answered on Telegram" "labelled with the answer it already has (queue: $q)"
    assert_file_not_exists "$AFD_MSG_DIR/.untagged.jsonl" "nothing is pooled"
    assert_eq "3" "$(sent_count)" "one Telegram line per refused reply (sent: $(cat "$HOME/notify.jsonl" 2>/dev/null))"
    assert_eq "[proj-a] already answered at the console: 2" "$(sent 1)" "the line names the project and his console answer"
    assert_eq "[proj-a] already answered at the console: 2" "$(sent 2)" "for the numbered form too"
    assert_contains "$(sent 3)" "#40 was already answered on Telegram (#100): yes" "the Reply to the Telegram-answered question is told so (sent: $(sent 3))"
    assert_eq "" "$(events late)" "no late event is recorded for a question that was answered"
    assert_eq "2" "$(grep -c . "$HOME/.local/state/fleet-consent/answers.jsonl")" "nothing is recorded (lines: $(grep -c . "$HOME/.local/state/fleet-consent/answers.jsonl"))"
}
run_test "5: a late Telegram reply to a console-answered question gets 'already answered at the console: <answer>' and is dropped" test_late_telegram_reply_gets_one_line_and_is_dropped

# ── remote-session's dialog gate (AFOS types through it) ─────────────────────

test_dialog_gate_lets_afos_type_while_the_relay_holds_the_question() {
    a_setup; export AFD_MSG_DIR="$TEST_TMPDIR/msgs"
    local trx="$TEST_TMPDIR/sid-7.jsonl" rc
    du() { ( rs_cc_dir_of() { echo "$TEST_TMPDIR"; }; rs_session_field() { echo "$REC_STATUS"; }
             rs_transcript_of() { [[ -f "$trx" ]] && echo "$trx"; }
             rs_dialog_up 4242; rc=$?; echo "rc=$rc ev=$RS_DIALOG_EVIDENCE" ); }
    printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_Q1","name":"AskUserQuestion","input":{}}]}}' > "$trx"
    REC_STATUS=busy
    assert_contains "$(du)" "rc=0 ev=an unanswered AskUserQuestion" "no console slot: the dangling question is a dialog (CFG-1162)" || return 1
    mkdir -p "$AFD_MSG_DIR/.console"; echo "$$ 42 proj-a" > "$AFD_MSG_DIR/.console/sid-7"
    assert_contains "$(du)" "rc=1" "the AFK relay holds the question (live slot for the transcript's session): no dialog, a typed line reaches it" || return 1
    echo "999999 42 proj-a" > "$AFD_MSG_DIR/.console/sid-7"
    assert_contains "$(du)" "rc=0 ev=an unanswered AskUserQuestion" "a dead relay's slot does not open the gate" || return 1
    echo "$$ 42 proj-a" > "$AFD_MSG_DIR/.console/sid-7"; REC_STATUS=waiting
    assert_contains "$(du)" "rc=0 ev=record status waiting" "the record's own waiting still counts (a real picker may be up)" || return 1
    a_teardown
}
run_test "6: remote-session's dialog gate lets a line through while the AFK relay, not a picker, holds the question" test_dialog_gate_lets_afos_type_while_the_relay_holds_the_question

# CFG-1595 (2026-12-21 00:49, cfg): the caretaker fleet-care-c2 typed its brief (remote-session.sh send --caretaker, caller
# 138457) into a session whose 4-question AskUserQuestion was held for AFOS; the gate let it through as if it were the
# user's line, the prompt hook closed all four questions as "Chat about this", and the user had to answer them twice.
# Only the user's own line (AFOS / his shell: no calling Claude session, CALLER 0) may pass a held question.
test_dialog_gate_refuses_another_session_while_a_question_is_held() {
    a_setup; export AFD_MSG_DIR="$TEST_TMPDIR/msgs"
    local trx="$TEST_TMPDIR/sid-8.jsonl" rc
    du() { ( rs_cc_dir_of() { echo "$TEST_TMPDIR"; }; rs_session_field() { echo busy; }
             rs_transcript_of() { [[ -f "$trx" ]] && echo "$trx"; }
             CALLER="$1"; rs_dialog_up 4242; rc=$?; echo "rc=$rc ev=$RS_DIALOG_EVIDENCE" ); }
    printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_Q2","name":"AskUserQuestion","input":{}}]}}' > "$trx"
    mkdir -p "$AFD_MSG_DIR/.console"
    for mode in afos afk; do
        echo "$$ afos proj-a $mode" > "$AFD_MSG_DIR/.console/sid-8"
        assert_contains "$(du 138457)" "rc=0 ev=an AskUserQuestion held for the user" "a caretaker's line (caller 138457) is refused while the question is held ($mode)" || return 1
        assert_contains "$(du 0)" "rc=1" "the user's own line (no calling session) still passes ($mode, CFG-1406 / CFG-1363)" || return 1
    done
    a_teardown
}
run_test "6b: while a question is held, a line typed by another session (caretaker) is refused, the user's own passes (CFG-1595)" test_dialog_gate_refuses_another_session_while_a_question_is_held

# CFG-1746 (2026-12-24 19:41): a line AFOS delivered reached the prompt hook as a console line while the question was HELD
# for AFOS and closed it as "Chat about this" (the console rule of CFG-1406) — the user: "question boxes disappear mid answering".
# The gate opened because the console slot .console/<sid> is live for an AFOS hold too (afd-ask.sh opens it in mode afos as well)
# and CFG-1595 let the user's own line (CALLER 0: AFOS, his shell) pass it. While a hook HOLDS the question in the AFOS slot
# (.ask/<sid>.json; a permission: .ask/<sid>.perm.json) NOBODY types into the session — a typed line can only close the question;
# the line waits (AFOS's outbox, CFG-1705) until he has answered it in AFOS. The Telegram relay alone (a console slot and no ask
# slot) keeps CFG-1363: his own line is the answer.
test_dialog_gate_refuses_every_caller_while_afos_holds_the_question() {
    a_setup; export AFD_MSG_DIR="$TEST_TMPDIR/msgs"
    local trx="$TEST_TMPDIR/sid-9.jsonl" rc
    du() { ( rs_cc_dir_of() { echo "$TEST_TMPDIR"; }; rs_session_field() { case "$2" in status) echo busy ;; sessionId) echo "${REC_SID-sid-9}" ;; esac; }
             rs_transcript_of() { [[ -f "$trx" ]] && echo "$trx"; }
             CALLER="$1"; rs_dialog_up 4242; rc=$?; echo "rc=$rc ev=$RS_DIALOG_EVIDENCE" ); }
    slot() { printf '{"pid": %s, "sid": "sid-9", "project": "proj-a", "mode": "%s", "at": 1, "tool_input": {"questions": []}}\n' "$1" "$2" > "$AFD_MSG_DIR/.ask/sid-9${3:+.perm}.json"; }
    printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_Q3","name":"AskUserQuestion","input":{}}]}}' > "$trx"
    mkdir -p "$AFD_MSG_DIR/.console" "$AFD_MSG_DIR/.ask"
    for mode in afos afk; do
        echo "$$ afos proj-a $mode" > "$AFD_MSG_DIR/.console/sid-9"; slot "$$" "$mode"
        assert_contains "$(du 0)" "rc=0 ev=a question is held" "the user's own AFOS line (caller 0) is refused while the hook holds the question for AFOS (mode $mode: $(du 0))" || return 1
        assert_contains "$(du 138457)" "rc=0 ev=a question is held" "another session's line too ($mode)" || return 1
    done
    assert_contains "$(du 0)" "AFOS" "the reason says the question is held for AFOS and that the line waits (ev: $(du 0))"
    printf '%s\n' '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"toolu_Q3","content":"x"}]}}' >> "$trx"
    assert_contains "$(du 0)" "rc=0 ev=a question is held" "the slot alone refuses — with a transcript that shows no open question (the slot is the hook's own word)" || return 1
    rm -f "$AFD_MSG_DIR/.ask/sid-9.json"; slot "$$" afos perm
    assert_contains "$(du 0)" "rc=0 ev=a tool permission is held" "a permission held for AFOS (perm slot) refuses too ($(du 0))" || return 1
    rm -f "$AFD_MSG_DIR/.ask/sid-9.perm.json"
    assert_contains "$(du 0)" "rc=1" "no slot and the question answered: no dialog" || return 1
    printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_Q4","name":"AskUserQuestion","input":{}}]}}' >> "$trx"
    slot 999999 afos
    assert_contains "$(du 0)" "rc=1" "a dead hook's slot holds nothing: the console slot (the relay) still lets his own line pass (CFG-1363; $(du 0))" || return 1
    slot "$$" afos; REC_SID=""
    assert_contains "$(du 0)" "rc=0 ev=a question is held" "a record without a session id: the slot is found by the transcript's name ($(du 0))" || return 1
    a_teardown
}
run_test "6c: while a hook HOLDS the question for AFOS (ask or perm slot) nobody types into the session — not even the user's own AFOS line (CFG-1746)" test_dialog_gate_refuses_every_caller_while_afos_holds_the_question

# ── the hook stays under the 300-line hard limit ─────────────────────────────

test_relay_hook_under_300_lines() {
    local n; n=$(wc -l < "$RELAY")
    (( n < 300 )) && ok=0 || ok=1
    assert_eq "0" "$ok" "afd-relay.sh has $n lines (hard limit 300)"
}
run_test "7: afd-relay.sh stays under the 300-line hook limit" test_relay_hook_under_300_lines

# ── CFG-1406: while the question is HELD for AFOS, the prompt hook writes the AFOS slot, never the free-text hand-off ──

ASKDIR() { echo "$AFD_MSG_DIR/.ask"; }
slot_json() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(json.dumps(d.get(sys.argv[2])) if len(sys.argv)>2 else json.dumps(d))' "$1" "${@:2}" 2>/dev/null; }
held_round() {   # a live hold (holder = this shell) of a 2-question round for session s20
    mkdir -p "$(ASKDIR)" "$AFD_MSG_DIR/.console"
    python3 - "$(ASKDIR)/s20.json" "$$" <<'PY'
import json, sys
qs = [{"question": "Q-R1: which layout?", "multiSelect": False, "options": [{"label": "One card (Recommended)"}, {"label": "One card per question"}]},
      {"question": "Q-R2: which details?", "multiSelect": True, "options": [{"label": "Descriptions"}, {"label": "Previews"}, {"label": "Nothing extra"}]}]
json.dump({"pid": int(sys.argv[2]), "sid": "s20", "project": "proj-a", "tool_use_id": "toolu_s20", "mode": "afos", "q": "", "tool_input": {"questions": qs}}, open(sys.argv[1], "w"))
PY
    echo "$$ afos proj-a afos" > "$(SLOT s20)"
}

test_prompt_hook_on_a_held_question_writes_the_slot() {
    setup_env; rm -f "$HOME/.afd-afk"; held_round
    type_line s20 "track: the queued messages should appear in the same colour"
    assert_eq '"chat"' "$(slot_json "$(ASKDIR)/s20.answer" kind)" "a message closes the held question as chat, in the slot (answer: $(cat "$(ASKDIR)/s20.answer" 2>/dev/null))"
    assert_eq '"track: the queued messages should appear in the same colour"' "$(slot_json "$(ASKDIR)/s20.answer" line)" "carrying the line"
    assert_eq '"console"' "$(slot_json "$(ASKDIR)/s20.answer" via)" "via console"
    assert_file_not_exists "$(SLOT s20).answer" "the free-text hand-off of CFG-1363 is NOT written while the question is held"
    assert_contains "$(cat "$TEST_TMPDIR/prompt.out")" "CONSOLE_CHAT" "the model is told the line is his message (out: $(cat "$TEST_TMPDIR/prompt.out"))"
    assert_not_contains "$(cat "$TEST_TMPDIR/prompt.out")" "CONSOLE_ANSWER" "not an answer"
    type_line s20 "1"
    assert_eq '"chat"' "$(slot_json "$(ASKDIR)/s20.answer" kind)" "while an answer waits to be taken, a further line changes nothing"
    assert_not_contains "$(cat "$TEST_TMPDIR/prompt.out")" "CONSOLE_ANSWER" "and gets no note"
    rm -f "$(ASKDIR)/s20.answer"
    type_line s20 "2"
    assert_file_not_exists "$(ASKDIR)/s20.answer" "question 1 of 2 answered: the round is not sent yet"
    assert_eq '[{"picks": [2], "text": ""}]' "$(slot_json "$(ASKDIR)/s20.partial")" "the pick waits in the partial file (partial: $(cat "$(ASKDIR)/s20.partial" 2>/dev/null))"
    assert_contains "$(cat "$TEST_TMPDIR/prompt.out")" "question 1 of 2" "the model is told which question the line answered (out: $(cat "$TEST_TMPDIR/prompt.out"))"
    type_line s20 "1, 3"
    assert_eq '"answers"' "$(slot_json "$(ASKDIR)/s20.answer" kind)" "the last question's numbers send the round (answer: $(cat "$(ASKDIR)/s20.answer" 2>/dev/null))"
    assert_eq '[{"picks": [2], "text": ""}, {"picks": [1, 3], "text": ""}]' "$(slot_json "$(ASKDIR)/s20.answer" answers)" "both questions' picks, in the hook's shape"
    assert_file_not_exists "$(ASKDIR)/s20.partial" "the partial file is gone"
    assert_contains "$(cat "$TEST_TMPDIR/prompt.out")" "CONSOLE_ANSWER" "and the model is told the line answered"
    rm -f "$(ASKDIR)/s20.answer" "$(ASKDIR)/s20.json"
    type_line s20 "do both"
    assert_eq "do both" "$(cat "$(SLOT s20).answer" 2>/dev/null)" "no hold slot (the Telegram relay alone waits): a line is the free-text hand-off, as before"
}
run_test "8: on a HELD question the prompt hook writes the AFOS slot — a message as chat, a number as a pick, one question per line — and never the free-text hand-off" test_prompt_hook_on_a_held_question_writes_the_slot

# CFG-1746: the one word AFOS types to wake an idle session (remote-session-nudge.sh, `afos`) is AFOS's, never his answer or his
# message: typed into a session that holds a question after all (a stale record, a race), it must not close the question.
test_prompt_hook_ignores_the_wake_word_on_a_held_question() {
    setup_env; rm -f "$HOME/.afd-afk"; held_round
    type_line s20 "afos"
    assert_file_not_exists "$(ASKDIR)/s20.answer" "the wake word closes nothing (answer: $(cat "$(ASKDIR)/s20.answer" 2>/dev/null))"
    assert_file_not_exists "$(ASKDIR)/s20.partial" "and picks nothing"
    assert_file_not_exists "$(SLOT s20).answer" "nor is it the free-text hand-off"
    assert_not_contains "$(cat "$TEST_TMPDIR/prompt.out")" "CONSOLE_" "the model gets no console note for it (out: $(cat "$TEST_TMPDIR/prompt.out"))"
    type_line s20 "AFOS"
    assert_file_not_exists "$(ASKDIR)/s20.answer" "whatever its case"
    AFOS_WAKE_WORD=wake type_line s20 "wake"
    assert_file_not_exists "$(ASKDIR)/s20.answer" "a configured wake word (AFOS_WAKE_WORD) the same"
    type_line s20 "afos please"
    assert_eq '"chat"' "$(slot_json "$(ASKDIR)/s20.answer" kind)" "any other line is still his message: chat (answer: $(cat "$(ASKDIR)/s20.answer" 2>/dev/null))"
}
run_test "8b: the wake word AFOS types is never a console answer or chat for a held question (CFG-1746)" test_prompt_hook_ignores_the_wake_word_on_a_held_question

suite_summary
