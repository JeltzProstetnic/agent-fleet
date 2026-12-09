#!/usr/bin/env bash
# Tests for global/hooks/afd-ask.sh + lib-afd-askslot.sh (CFG-1395): while AFOS is running, a session's AskUserQuestion is
# HELD in PreToolUse and handed to AFOS as data — the exact tool input in $AFD_MSG_DIR/.ask/<sid>.json, the answer back in
# <sid>.answer — instead of AFOS pressing keys in the session's window (the owner 2026-12-09, Q-ASK-CHANNEL: "Yes, hand them to
# AFOS"). The first answer wins: the AFOS card, a line typed at the session's console (lib-afd-console.sh, now with AFK off
# too), or Telegram when AFK is on (today's relay). Decline and "Chat about this" come back as a deny whose reason is Claude
# Code's own wording. AFOS stopping mid-wait (no page polled the server for AFD_AFOS_WINDOW s) releases the question to
# Claude Code's built-in box (allow, no answer). Nothing here reaches a network or a live session: mock afd, fixture payloads
# in the shape Claude Code 2.1.280 sends (tool_use_id, session_id, cwd, tool_input.questions[]).
source "$(dirname "$0")/test-helpers.sh"

HOOK="$REPO_ROOT/global/hooks/afd-ask.sh"
RELAY="$REPO_ROOT/global/hooks/afd-relay.sh"
PROMPT_HOOK="$REPO_ROOT/global/hooks/afk-deactivate.sh"
SLOT_LIB="$REPO_ROOT/global/hooks/lib-afd-askslot.sh"
MSG_LIB="$REPO_ROOT/global/hooks/lib-afd-msg.sh"

suite_header "afd-ask.sh (an AskUserQuestion held for AFOS — CFG-1395)"

setup_env() {
    export HOME="$TEST_TMPDIR/home"
    export AFD_MSG_DIR="$HOME/.afd-msgs" AFD_AFK_POLL_INTERVAL=1 AFD_ASK_POLL=0.3 AFD_AFOS_WINDOW=3
    export AFD_ASK_HOLD=1   # the hold switch (default OFF; the file ~/.config/afos/ask-hold on a real host) — test 0 turns it off
    unset AFD_PROJECT_ROOTS AFD_AFK_TIMEOUT CARE_FILE AFD_AFOS_HOLD
    mkdir -p "$HOME/.local/bin" "$HOME/.claude/logs" "$HOME/proj-a" "$AFD_MSG_DIR/.ask"
    git -C "$HOME/proj-a" init -q
    # Mock afd: notify numbers from #42 and logs its argv; poll answers "denied" once $HOME/poll.reply says so, else nothing;
    # messages hands out $HOME/pending.jsonl once.
    cat > "$HOME/.local/bin/afd" << 'EOF'
#!/usr/bin/env bash
case "$1" in
  notify)
    n=$(( $(cat "$HOME/next-id" 2>/dev/null || echo 41) + 1 )); echo "$n" > "$HOME/next-id"
    python3 -c 'import json,sys; print(json.dumps({"id":int(sys.argv[1]),"args":sys.argv[2:]}))' "$n" "${@:2}" >> "$HOME/notify.jsonl"
    echo "Notification #$n sent to all" ;;
  poll) [[ -f "$HOME/poll.reply" ]] && { cat "$HOME/poll.reply"; exit 0; }; exit 1 ;;
  messages) [[ -f "$HOME/pending.jsonl" ]] && { cat "$HOME/pending.jsonl"; rm -f "$HOME/pending.jsonl"; } ;;
esac
exit 0
EOF
    chmod +x "$HOME/.local/bin/afd"
}

ASK() { echo "$AFD_MSG_DIR/.ask/$1.json"; }      # the held question
ANS() { echo "$AFD_MSG_DIR/.ask/$1.answer"; }    # the answer back
CONSOLE() { echo "$AFD_MSG_DIR/.console/$1"; }

# afos_on / afos_off — a page polling the AFOS server: the heartbeat file is touched every 0.5 s while $HOME/beat exists
afos_on() {
    touch "$HOME/beat" "$AFD_MSG_DIR/.ask/.afos"
    ( while [[ -f "$HOME/beat" ]]; do touch "$AFD_MSG_DIR/.ask/.afos"; sleep 0.5; done ) &
    BEATER=$!
}
afos_off() { rm -f "$HOME/beat"; wait "$BEATER" 2>/dev/null || true; }

# payload <shape> <sid> — a PreToolUse payload as Claude Code 2.1.280 sends it
LONG_Q=$(python3 -c '
p = ["Q-LONG-1 — this is a long, multi-paragraph question of the kind that broke the keystroke path (a pin over 1,000 characters, several lines).",
     "Paragraph two explains the trade-off at length: " + "the first option keeps the current mechanism and fixes each failure as it appears; " * 4,
     "Paragraph three lists what changes for you: " + "no pretend key presses, long questions, several questions, free text and decline all work; " * 4,
     "Which way?"]
print("\n\n".join(p))')
payload() {
    python3 - "$1" "$2" "$HOME/proj-a" "$LONG_Q" << 'PY'
import json, sys
shape, sid, cwd, longq = sys.argv[1:5]
single = [{"question": "Q-ASK-CHANNEL: hand questions to AFOS?", "header": "Ask channel", "multiSelect": False,
           "options": [{"label": "Yes, hand them to AFOS (Recommended)", "description": "No pretend key presses."},
                       {"label": "No, keep the key presses", "description": "Keep today's way."},
                       {"label": "Later", "description": "Ask again next week."}]}]
round3 = [{"question": "Q-R1: which layout?", "header": "Layout", "multiSelect": False,
           "options": [{"label": "One card (Recommended)", "description": "stacked"}, {"label": "One card per question", "description": "one by one"}]},
          {"question": "Q-R2: which details?", "header": "Detail", "multiSelect": True,
           "options": [{"label": "Descriptions", "description": "under the label"}, {"label": "Previews", "description": "a box"}, {"label": "Nothing extra", "description": "labels only"}]},
          {"question": "Q-R3: how does the session say it waits?", "header": "Signal", "multiSelect": False,
           "options": [{"label": "A ? badge", "description": "on the tab"}, {"label": "A toast", "description": "once"}]}]
longq = [{"question": longq, "header": "Long", "multiSelect": False,
          "options": [{"label": "Keep the keys", "description": "fix each failure"}, {"label": "Hand to AFOS", "description": "data, not keys"}]}]
qs = {"single": single, "round3": round3, "long": longq}[shape]
print(json.dumps({"session_id": sid, "transcript_path": "/tmp/x/" + sid + ".jsonl", "cwd": cwd, "permission_mode": "auto",
                  "hook_event_name": "PreToolUse", "tool_name": "AskUserQuestion", "tool_input": {"questions": qs},
                  "tool_use_id": "toolu_" + sid}))
PY
}

# ask <shape> <sid> [hook] — the hook on one payload; RC, OUT, ERR
ask() {
    local j; j=$(payload "$1" "$2")
    RC=0
    OUT=$(printf '%s' "$j" | AFD_AFK_TIMEOUT="${AFK_WAIT:-20}" AFD_RELAY_PARENT_PID="$$" bash "${3:-$HOOK}" 2>"$TEST_TMPDIR/err") || RC=$?
    ERR=$(cat "$TEST_TMPDIR/err")
}
# afos_answer <sid> <json> [delay] — the AFOS server writing the card's answer into the slot (only while the slot is live, as
# the server does; atomically)
afos_answer() { ( sleep "${3:-1.5}"; [[ -f "$(ASK "$1")" ]] || exit 0; printf '%s\n' "$2" > "$(ANS "$1").tmp"; mv -f "$(ANS "$1").tmp" "$(ANS "$1")" ) & }
# type_line <sid> <text> [delay] — CC's UserPromptSubmit for a line typed at that session's console; stdout → prompt.out
type_line() {
    local j
    j=$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"UserPromptSubmit","session_id":sys.argv[1],"prompt":sys.argv[2],"cwd":sys.argv[3]}))' "$1" "$2" "$HOME/proj-a")
    ( sleep "${3:-0}"; printf '%s' "$j" | bash "$PROMPT_HOOK" > "$TEST_TMPDIR/prompt.out" 2>&1 || true ) &
}
# snap <sid> [delay] — copy the slot while the hook holds it (for assertions after the hook exits)
snap() { ( sleep "${2:-0.8}"; cp "$(ASK "$1")" "$TEST_TMPDIR/slot.snap" 2>/dev/null; cp "$(CONSOLE "$1")" "$TEST_TMPDIR/console.snap" 2>/dev/null ) & }
hso() { printf '%s' "$OUT" | python3 -c 'import json,sys; d=json.load(sys.stdin)["hookSpecificOutput"]; print(d.get(sys.argv[1],""))' "$1" 2>/dev/null; }
answer_of() { printf '%s' "$OUT" | python3 -c 'import json,sys; d=json.load(sys.stdin)["hookSpecificOutput"]["updatedInput"]["answers"]; print(d.get(sys.argv[1],"<absent>"))' "$1" 2>/dev/null; }
answers_n() { printf '%s' "$OUT" | python3 -c 'import json,sys; print(len(json.load(sys.stdin)["hookSpecificOutput"]["updatedInput"]["answers"]))' 2>/dev/null; }
slot_field() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); v=d
for k in sys.argv[2].split("."): v=v[int(k)] if k.isdigit() else v.get(k,"")
print(v if isinstance(v,str) else json.dumps(v))' "$TEST_TMPDIR/slot.snap" "$1" 2>/dev/null; }
REC() { echo "$AFD_MSG_DIR/.asked.jsonl"; }
events() { python3 -c '
import json, sys
for l in open(sys.argv[1]):
    e = json.loads(l)
    if e.get("ev") == sys.argv[2]:
        print(e.get(sys.argv[3], "") if len(sys.argv) > 3 else json.dumps(e))' "$(REC)" "$@" 2>/dev/null; }
sent_count() { grep -c . "$HOME/notify.jsonl" 2>/dev/null || echo 0; }
sent() { python3 -c 'import json,sys; print(json.loads(open(sys.argv[1]).read().splitlines()[int(sys.argv[2])-1])["args"][1])' "$HOME/notify.jsonl" "$1" 2>/dev/null; }

# ── the hold switch, default OFF ─────────────────────────────────────────────

test_switch_off_is_the_behaviour_before_cfg_1395() {
    setup_env; unset AFD_ASK_HOLD; afos_on
    ask single s00
    assert_eq "0" "$RC" "switch off, AFK off, AFOS polling: allowed at once (rc=$RC, err: $ERR)"
    assert_eq "" "$OUT" "no decision — Claude Code's own question box, as before CFG-1395"
    assert_file_not_exists "$(ASK s00)" "no slot published"
    assert_file_not_exists "$(CONSOLE s00)" "no console slot either (nothing waits)"
    touch "$HOME/.afd-afk"
    snap s01
    type_line s01 "2" 1.5
    ask single s01
    afos_off
    assert_eq "0" "$RC" "switch off, AFK on: today's Telegram relay, answered by the typed line (rc=$RC, err: $ERR)"
    assert_eq "1" "$(sent_count)" "the question went to Telegram"
    assert_file_not_exists "$TEST_TMPDIR/slot.snap" "no AFOS slot was published while it waited"
    assert_contains "$(cat "$TEST_TMPDIR/console.snap" 2>/dev/null)" " 42 proj-a afk" "the console slot is the AFK relay's (#42, mode afk)"
    assert_eq "No, keep the key presses" "$(answer_of "Q-ASK-CHANNEL: hand questions to AFOS?")" "the console line is the answer (CFG-1363)"
    assert_contains "$(hso permissionDecisionReason)" "Answered at the console (AFK)" "worded as before (reason: $(hso permissionDecisionReason))"
    assert_contains "$(hso additionalContext)" "afk off" "with the afk-off proposal, as before"
    assert_contains "$(cat "$TEST_TMPDIR/prompt.out")" "AFK question #42 that was waiting for a Telegram answer" "the prompt hook's note is the CFG-1363 one (out: $(cat "$TEST_TMPDIR/prompt.out"))"
    rm -f "$HOME/.afd-afk"; : > "$HOME/notify.jsonl"
    mkdir -p "$HOME/.config/afos"; touch "$HOME/.config/afos/ask-hold"   # the real switch: the file, no env
    afos_on
    afos_answer s02 '{"kind":"answers","answers":[{"picks":[3],"text":""}],"via":"afos"}'
    ask single s02
    afos_off
    assert_eq "Later" "$(answer_of "Q-ASK-CHANNEL: hand questions to AFOS?")" "with ~/.config/afos/ask-hold present the question is held and AFOS answers it (out: $OUT, err: $ERR)"
}
run_test "0: the hold switch is OFF by default — then exactly the pre-CFG-1395 behaviour; ~/.config/afos/ask-hold turns it on" test_switch_off_is_the_behaviour_before_cfg_1395

# ── no AFOS, no AFK: the built-in box ────────────────────────────────────────

test_nothing_running_means_the_builtin_box() {
    setup_env; unset AFD_AFOS_WINDOW   # the default window (150 s, CFG-1392: a hidden page beats once a minute)
    ask single s0
    assert_eq "0" "$RC" "allowed at once (rc=$RC, err: $ERR)"
    assert_eq "" "$OUT" "no decision: Claude Code's own question box"
    assert_file_not_exists "$(ASK s0)" "no slot was published"
    touch -d "@$(( $(date +%s) - 200 ))" "$AFD_MSG_DIR/.ask/.afos"   # no page polled or beat for 200 s: AFOS is not running
    ask single s0
    assert_eq "0 " "$RC $OUT" "a heartbeat older than the 150-s window is not a running AFOS"
    touch -d "@$(( $(date +%s) - 60 ))" "$AFD_MSG_DIR/.ask/.afos"    # a HIDDEN page's minute beat (CFG-1392): AFOS is running
    afos_answer s0 '{"kind":"answers","answers":[{"picks":[2],"text":""}],"via":"afos"}' 1
    ask single s0
    assert_eq "0" "$RC" "held and answered (rc=$RC, err: $ERR)"
    assert_eq "No, keep the key presses" "$(answer_of "Q-ASK-CHANNEL: hand questions to AFOS?")" "a heartbeat 60 s old (a minimized AFOS) keeps the hold — the card, not the keys, answers (out: $OUT)"
}
run_test "1: no heartbeat, or none for 150 s → the built-in box; a hidden page's 60-s beat still holds" test_nothing_running_means_the_builtin_box

# ── AFOS answers ─────────────────────────────────────────────────────────────

test_afos_answers_a_single_question() {
    setup_env; afos_on
    snap s1
    afos_answer s1 '{"kind":"answers","answers":[{"picks":[1],"text":""}],"via":"afos"}'
    ask single s1
    afos_off
    assert_eq "0" "$RC" "the AFOS answer ends the hold as an allowed tool call (rc=$RC, err: $ERR)"
    assert_eq "allow" "$(hso permissionDecision)" "an allow decision (out: $OUT)"
    assert_eq "Yes, hand them to AFOS (Recommended)" "$(answer_of "Q-ASK-CHANNEL: hand questions to AFOS?")" "pick 1 becomes the option's label, as Claude Code's own answers map does"
    assert_contains "$(hso additionalContext)" "AFOS" "the model is told the answer came from AFOS (ctx: $(hso additionalContext))"
    assert_eq "toolu_s1" "$(slot_field tool_use_id)" "while it held, the slot carried the tool_use_id"
    assert_eq "afos" "$(slot_field mode)" "and the mode"
    assert_eq "proj-a" "$(slot_field project)" "and the project"
    assert_eq "Yes, hand them to AFOS (Recommended)" "$(slot_field tool_input.questions.0.options.0.label)" "and the EXACT tool input (every option)"
    assert_contains "$(cat "$TEST_TMPDIR/console.snap" 2>/dev/null)" " afos" "the console slot was open too, in afos mode (a typed line answers it)"
    assert_file_not_exists "$(ASK s1)" "the slot is gone once answered"
    assert_file_not_exists "$(ANS s1)" "and so is the answer file"
    assert_file_not_exists "$(CONSOLE s1)" "and the console slot"
    assert_eq "0" "$(sent_count)" "nothing went to Telegram (AFK is off)"
}
run_test "2: with AFOS running, the question is held, published exactly, and the card's answer comes back as updatedInput.answers" test_afos_answers_a_single_question

test_a_three_question_round_with_multiselect_free_text_and_a_skip() {
    setup_env; afos_on
    afos_answer s2 '{"kind":"answers","answers":[{"picks":[2],"text":""},{"picks":[1,3],"text":"and tooltips"},{"picks":[],"text":""}],"via":"afos"}'
    ask round3 s2
    afos_off
    assert_eq "0" "$RC" "allowed (rc=$RC, err: $ERR)"
    assert_eq "One card per question" "$(answer_of "Q-R1: which layout?")" "question 1: its pick's label"
    assert_eq "Descriptions, Nothing extra, and tooltips" "$(answer_of "Q-R2: which details?")" "question 2 (multiSelect): the labels and the text, comma-joined as Claude Code joins them"
    assert_eq "<absent>" "$(answer_of "Q-R3: how does the session say it waits?")" "question 3 left blank: absent from the answers, Claude Code's own 'no answer' (Q-1322-SKIP)"
    assert_eq "2" "$(answers_n)" "two answers in the map"
}
run_test "3: a 3-question round — a pick, a multiSelect with free text, a skipped question — maps like Claude Code's own review page" test_a_three_question_round_with_multiselect_free_text_and_a_skip

test_long_free_text_and_a_long_question() {
    setup_env; afos_on
    local text; text=$(python3 -c 'print((("2 things first. " + "The answer is long and has several sentences, with a comma, a digit 7 and a dash - in it. ") * 5).strip())')
    afos_answer s3 "$(python3 -c 'import json,sys; print(json.dumps({"kind":"answers","answers":[{"picks":[2],"text":sys.argv[1]}],"via":"afos"}))' "$text")"
    ask single s3
    afos_off
    assert_eq "0" "$RC" "allowed (rc=$RC, err: $ERR)"
    assert_eq "$text" "$(answer_of "Q-ASK-CHANNEL: hand questions to AFOS?")" "free text ($(printf '%s' "$text" | wc -c) chars, starts with a digit) replaces the pick of a single-select, verbatim"
    afos_on
    snap s4
    afos_answer s4 '{"kind":"answers","answers":[{"picks":[2],"text":""}],"via":"afos"}'
    ask long s4
    afos_off
    assert_eq "0" "$RC" "the 1,500-char question is answered (rc=$RC, err: $ERR)"
    assert_eq "Hand to AFOS" "$(answer_of "$LONG_Q")" "keyed by the full question text"
    assert_eq "$LONG_Q" "$(slot_field tool_input.questions.0.question)" "the slot carried the $(printf '%s' "$LONG_Q" | wc -c)-char question unchanged (no pin, no length limit)"
}
run_test "4: a ~450-char free text and a ~1,500-char multi-paragraph question both go through unchanged" test_long_free_text_and_a_long_question

test_decline_and_chat_about_are_denies_in_claude_codes_words() {
    setup_env; afos_on
    afos_answer s5 '{"kind":"decline","via":"afos"}'
    ask round3 s5
    assert_eq "0" "$RC" "a decision, not a hook error (rc=$RC, err: $ERR)"
    assert_eq "deny" "$(hso permissionDecision)" "Decline is a deny (out: $OUT)"
    assert_contains "$(hso permissionDecisionReason)" "The user doesn't want to proceed with this tool use. The tool use was rejected" "worded as Claude Code words an Esc on its own picker"
    assert_contains "$(hso permissionDecisionReason)" "STOP what you are doing and wait for the user to tell you how to proceed" "including its STOP sentence"
    assert_contains "$(hso permissionDecisionReason)" "AFOS" "and naming where he declined"
    afos_answer s6 '{"kind":"chat","line":"what does layout mean here, exactly?","via":"afos"}'
    ask round3 s6
    afos_off
    assert_eq "deny" "$(hso permissionDecision)" "Chat about this is a deny too (out: $OUT)"
    assert_contains "$(hso permissionDecisionReason)" "The user wants to clarify these questions." "worded as Claude Code's own 'Chat about this'"
    assert_contains "$(hso permissionDecisionReason)" "Take their response into account and then reformulate the questions if appropriate." "with its guidance"
    assert_contains "$(hso permissionDecisionReason)" '- "Q-R2: which details?"' "listing the questions asked"
    assert_contains "$(hso permissionDecisionReason)" "(No answer provided)" "each without an answer"
    assert_contains "$(hso permissionDecisionReason)" "what does layout mean here, exactly?" "and carrying his line, so nothing has to be typed into the session"
    assert_not_contains "$(hso permissionDecisionReason)" "Start by asking them what they would like to clarify" "he already said what: that sentence is dropped"
}
run_test "5: Decline and Chat about this from the card are denies worded as Claude Code words them, the chat line carried along" test_decline_and_chat_about_are_denies_in_claude_codes_words

test_an_unmappable_afos_answer_is_dropped_and_the_hold_goes_on() {
    setup_env; afos_on
    afos_answer s7 '{"kind":"answers","answers":[{"picks":[9],"text":""}],"via":"afos"}' 1
    afos_answer s7 '{"kind":"answers","answers":[{"picks":[3],"text":""}],"via":"afos"}' 3
    ask single s7
    afos_off
    assert_eq "0" "$RC" "allowed in the end (rc=$RC, err: $ERR)"
    assert_eq "Later" "$(answer_of "Q-ASK-CHANNEL: hand questions to AFOS?")" "the second, valid answer was taken"
    assert_contains "$ERR" "not one of its 3 options" "the bad one was named on stderr (err: $ERR)"
}
run_test "6: an answer that does not fit the question (pick 9 of 3) is dropped with a note; the next valid one is taken" test_an_unmappable_afos_answer_is_dropped_and_the_hold_goes_on

# ── the console wins when it is first; AFOS going away releases ──────────────

test_console_line_first_wins_over_a_later_afos_answer() {
    setup_env; afos_on
    type_line s8 "2" 1
    afos_answer s8 '{"kind":"answers","answers":[{"picks":[1],"text":""}],"via":"afos"}' 2.5
    ask single s8
    sleep 1.5; afos_off
    assert_eq "0" "$RC" "allowed (rc=$RC, err: $ERR)"
    assert_eq "No, keep the key presses" "$(answer_of "Q-ASK-CHANNEL: hand questions to AFOS?")" "the typed '2' is the answer (first wins)"
    assert_contains "$(hso permissionDecisionReason)" "Answered at the console" "named as the console's (reason: $(hso permissionDecisionReason))"
    assert_not_contains "$(hso permissionDecisionReason)" "(AFK)" "AFK is off: no AFK label"
    assert_not_contains "$(hso additionalContext)" "afk off" "and no afk-off proposal (ctx: $(hso additionalContext))"
    assert_contains "$(hso additionalContext)" "mid-turn" "but the mid-turn duplicate warning"
    assert_contains "$(cat "$TEST_TMPDIR/prompt.out")" "CONSOLE_ANSWER" "the prompt hook told the model its line answered the question (out: $(cat "$TEST_TMPDIR/prompt.out"))"
    assert_contains "$(cat "$TEST_TMPDIR/prompt.out")" "AFOS" "naming AFOS as the holder"
    assert_not_contains "$(cat "$TEST_TMPDIR/prompt.out")" "Telegram" "not Telegram"
    assert_file_not_exists "$(ANS s8)" "the later AFOS answer was discarded with the slot"
}
run_test "7: a line typed at the console (AFK off) answers first; the later AFOS answer is discarded" test_console_line_first_wins_over_a_later_afos_answer

test_afos_stopping_releases_the_question_to_the_builtin_box() {
    setup_env; afos_on
    ( sleep 1.5; rm -f "$HOME/beat" ) &
    snap s9
    local t0; t0=$(date +%s)
    ask single s9
    afos_off
    assert_eq "0" "$RC" "allowed (rc=$RC, err: $ERR)"
    assert_eq "" "$OUT" "released with no decision: Claude Code's own box asks it"
    assert_eq "afos" "$(slot_field mode)" "it was held first"
    assert_file_not_exists "$(ASK s9)" "the slot is gone"
    (( $(date +%s) - t0 <= 10 )) && ok=0 || ok=1
    assert_eq "0" "$ok" "released within the heartbeat window + a poll ($(( $(date +%s) - t0 )) s)"
}
run_test "8: a server that stops touching the heartbeat (no poll for AFD_AFOS_WINDOW s) releases the question to the built-in box" test_afos_stopping_releases_the_question_to_the_builtin_box

test_a_gone_beacon_releases_within_one_poll() {
    setup_env; unset AFD_AFOS_WINDOW; afos_on
    ( sleep 1.5; rm -f "$HOME/beat" "$AFD_MSG_DIR/.ask/.afos" ) &   # the page's pagehide beacon: the server removed the heartbeat
    snap s16
    local t0; t0=$(date +%s)
    ask single s16
    afos_off
    assert_eq "0" "$RC" "allowed (rc=$RC, err: $ERR)"
    assert_eq "" "$OUT" "released with no decision: the built-in box"
    assert_eq "afos" "$(slot_field mode)" "it was held first"
    (( $(date +%s) - t0 <= 4 )) && ok=0 || ok=1
    assert_eq "0" "$ok" "released within one hook poll of the beacon, not after the 150-s window ($(( $(date +%s) - t0 )) s)"
    assert_contains "$ERR" "gone" "stderr names the cause (err: $ERR)"
}
run_test "8b: the page's 'gone' beacon (heartbeat removed) releases the question within one poll" test_a_gone_beacon_releases_within_one_poll

test_the_hold_cap_releases_too() {
    setup_env; afos_on
    export AFD_AFOS_HOLD=2
    local t0; t0=$(date +%s)
    ask single s10
    afos_off
    assert_eq "0" "$RC" "allowed (rc=$RC, err: $ERR)"
    assert_eq "" "$OUT" "released: the built-in box"
    (( $(date +%s) - t0 <= 6 )) && ok=0 || ok=1
    assert_eq "0" "$ok" "after the cap ($(( $(date +%s) - t0 )) s)"
    assert_contains "$ERR" "released" "stderr says so (err: $ERR)"
}
run_test "9: an unanswered hold ends at AFD_AFOS_HOLD and releases to the built-in box (never past the hook timeout)" test_the_hold_cap_releases_too

# ── with AFK on: Telegram and AFOS, first wins ───────────────────────────────

test_afk_and_afos_both_get_the_question_afos_answers_first() {
    setup_env; afos_on; touch "$HOME/.afd-afk"
    snap s11
    afos_answer s11 '{"kind":"answers","answers":[{"picks":[2],"text":""},{"picks":[2],"text":"x"},{"picks":[1],"text":""}],"via":"afos"}' 2
    ask round3 s11
    afos_off
    assert_eq "0" "$RC" "allowed (rc=$RC, err: $ERR)"
    assert_eq "1" "$(sent_count)" "the question went to Telegram as before"
    assert_contains "$(sent 1)" "Q-R1: which layout?" "with its text"
    assert_eq "afk" "$(slot_field mode)" "and was published for AFOS in afk mode"
    assert_eq "One card per question" "$(answer_of "Q-R1: which layout?")" "AFOS answered first"
    assert_eq "answered" "$(events outcome outcome)" "recorded as answered"
    assert_eq "afos" "$(events outcome via)" "via AFOS"
    assert_contains "$(events outcome answer)" "One card per question" "with a summary of the answers (answer: $(events outcome answer))"
    assert_contains "$(events outcome answer)" "Previews, x" "including the multiSelect's"
    assert_file_not_exists "$AFD_MSG_DIR/.waiting/proj-a" "the Telegram waiting marker is gone"
    assert_eq "1" "$(sent_count)" "no 'working on' echo for an AFOS answer"
}
run_test "10: with AFK on and AFOS running, the question goes to Telegram AND AFOS; AFOS's answer wins and is recorded via afos" test_afk_and_afos_both_get_the_question_afos_answers_first

test_telegram_decline_first_closes_the_afos_slot() {
    setup_env; afos_on; touch "$HOME/.afd-afk"
    ( sleep 1; echo denied > "$HOME/poll.reply" ) &
    ask single s12
    afos_off
    assert_eq "2" "$RC" "declined on Telegram: today's block (rc=$RC)"
    assert_contains "$ERR" "declined to answer this question via Telegram" "with today's text (err: $ERR)"
    assert_file_not_exists "$(ASK s12)" "the AFOS slot is closed (a later AFOS answer finds no question)"
}
run_test "11: a Telegram 'd' first ends the wait as today and closes the AFOS slot" test_telegram_decline_first_closes_the_afos_slot

test_afk_without_afos_is_todays_relay() {
    setup_env; touch "$HOME/.afd-afk"
    AFK_WAIT=3 ask single s13
    assert_eq "2" "$RC" "no answer: today's timeout block (rc=$RC)"
    assert_contains "$ERR" "No answer via Telegram" "with today's text (err: $ERR)"
    assert_eq "1" "$(sent_count)" "the question went to Telegram"
    assert_eq "timeout" "$(events outcome outcome)" "and was recorded"
    assert_file_not_exists "$(ASK s13)" "no AFOS slot was published"
}
run_test "12: AFK on, AFOS not running: exactly today's Telegram relay" test_afk_without_afos_is_todays_relay

test_late_telegram_reply_to_an_afos_answered_question() {
    setup_env; mkdir -p "$AFD_MSG_DIR"
    printf '%s\n' '{"ev":"asked","q":42,"project":"proj-a","sid":"s1","pid":"1","question":"Which way?","wait":20,"at":1}' \
                  '{"ev":"outcome","q":42,"outcome":"answered","told":"","via":"afos","answer":"Beta","at":2}' >> "$(REC)"
    printf '{"id":120,"message":"1","timestamp":"t","persona":"Bot","reply_to":42,"reply_to_project":"proj-a"}\n' > "$HOME/pending.jsonl"
    ( source "$MSG_LIB"; afd_route_messages proj-a ) >/dev/null 2>&1
    assert_not_contains "$(cat "$AFD_MSG_DIR/proj-a.jsonl" 2>/dev/null)" '"id":120,' "the late Reply is not delivered"
    assert_eq "[proj-a] already answered in AFOS: Beta" "$(sent 1)" "one line back, naming AFOS (sent: $(cat "$HOME/notify.jsonl" 2>/dev/null))"
}
run_test "13: a late Telegram reply to a question AFOS answered gets 'already answered in AFOS: <answer>' and is dropped" test_late_telegram_reply_to_an_afos_answered_question

# ── the other ways in: afd-relay.sh hands over, DND still parks ─────────────

test_afd_relay_hands_an_askuserquestion_to_afd_ask() {
    setup_env; afos_on
    afos_answer s14 '{"kind":"answers","answers":[{"picks":[3],"text":""}],"via":"afos"}'
    ask single s14 "$RELAY"
    afos_off
    assert_eq "0" "$RC" "allowed (rc=$RC, err: $ERR)"
    assert_eq "Later" "$(answer_of "Q-ASK-CHANNEL: hand questions to AFOS?")" "an older settings.json routing AskUserQuestion to afd-relay.sh gets the same hold"
}
run_test "14: afd-relay.sh hands an AskUserQuestion to afd-ask.sh (an old settings.json keeps working)" test_afd_relay_hands_an_askuserquestion_to_afd_ask

test_dnd_parks_even_with_afos_running() {
    setup_env; afos_on; touch "$HOME/.afd-dnd"
    ask single s15
    afos_off
    assert_eq "2" "$RC" "parked (rc=$RC)"
    assert_contains "$ERR" "Parked decisions" "with the DND park text (err: $ERR)"
    assert_file_not_exists "$(ASK s15)" "no slot"
}
run_test "15: under DND the question is parked, AFOS or not (unchanged)" test_dnd_parks_even_with_afos_running

test_hooks_stay_under_300_lines() {
    local n m; n=$(wc -l < "$HOOK"); m=$(wc -l < "$RELAY")
    (( n < 300 && m < 300 )) && ok=0 || ok=1
    assert_eq "0" "$ok" "afd-ask.sh has $n lines, afd-relay.sh $m (hard limit 300 each)"
}
run_test "16: afd-ask.sh and afd-relay.sh stay under the 300-line hook limit" test_hooks_stay_under_300_lines

suite_summary
