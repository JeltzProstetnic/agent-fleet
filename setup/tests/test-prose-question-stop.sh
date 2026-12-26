#!/usr/bin/env bash
# Tests for CFG-1776 — a turn that ends with a PROSE question to the owner while he is at AFOS or AFK is blocked:
# global/hooks/prose-question-stop.sh (Stop hook, through safe-run.sh, fails open) and its judge
# setup/scripts/lib-prose-question.py (the detector, the transcript reader, the `measure` / `corpus` CLIs).
# Why: 2026-12-25 six turns in three sessions ended with "…should I apply it?" / "tell me which…" typed into a console the
# owner was not reading — he works from AFOS or is AFK on Telegram, where only AskUserQuestion cards reach him.
# Transcripts are built as Claude Code has written them when a Stop hook runs (lib-remote-session-fixture.sh: the prompt
# row, tool rows, the final text, NO turn_duration yet); the payload carries `last_assistant_message` (CC 2.1.280) or not.
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/lib-remote-session-fixture.sh"

HOOK="$REPO_ROOT/global/hooks/prose-question-stop.sh"
LIB="$REPO_ROOT/setup/scripts/lib-prose-question.py"
SAFE_RUN="$REPO_ROOT/global/hooks/safe-run.sh"
CORPUS="$REPO_ROOT/setup/tests/fixtures/cfg1776/corpus.jsonl"
MSG="put that question in AskUserQuestion"
AFOS_TAG=$'=== AFOS from Anna (send pg-1) ===\nlook at the rename list\n=== end of AFOS send pg-1 ==='

suite_header "prose-question-stop (CFG-1776: a prose question at the turn's end never reaches AFOS or Telegram — block the stop)"

# ── fixtures ────────────────────────────────────────────────────────────────
p_setup() {   # a fresh scenario: empty transcript, no recorded block (fixture rows carry no uuid, so equal rows hash alike)
    TR="$TEST_TMPDIR/t.jsonl"; : > "$TR"
    export PROSE_QUESTION_STATE_DIR="$TEST_TMPDIR/state" PROSE_QUESTION_LOG="$TEST_TMPDIR/pq.log" PROSE_QUESTION_LIB="$LIB"
    rm -rf "$PROSE_QUESTION_STATE_DIR"
}
p_teardown() { unset PROSE_QUESTION_STATE_DIR PROSE_QUESTION_LOG PROSE_QUESTION_LIB PROSE_QUESTION_CARE_WARN GPI_STATE; }
afk_on() { date > "$HOME/.afd-afk"; }
# p_stop <final text | -> [extra payload fields as JSON object] — the Stop payload (CC 2.1.280 shape); "-" sends no
# last_assistant_message (older Claude Code: the transcript's last text is judged). OUT / ERR / RC.
p_stop() {
    local json; json=$(python3 -c 'import json,sys
d = {"hook_event_name": "Stop", "session_id": "sess-p", "transcript_path": sys.argv[1], "cwd": "/home/user/x",
     "stop_hook_active": False, "background_tasks": [], "session_crons": []}
if sys.argv[2] != "-": d["last_assistant_message"] = sys.argv[2].strip()
d.update(json.loads(sys.argv[3]) if len(sys.argv) > 3 and sys.argv[3] else {})
print(json.dumps(d))' "$TR" "$1" "${2:-}")
    OUT=$(printf '%s' "$json" | bash "$HOOK" 2>"$TEST_TMPDIR/err"); RC=$?; ERR=$(cat "$TEST_TMPDIR/err")
}
# p_turn <prompt> <final text> — one turn as it stands at Stop time (prompt, a tool call + result, the final text)
p_turn() { t_user "$TR" "$1"; t_tool "$TR"; t_result "$TR" "ok"; t_text "$TR" "$2"; }
t_ask()    { printf '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"q1","name":"AskUserQuestion","input":{"questions":[]}}]}}\n' >> "$1"; }
t_attach() { printf '{"type":"attachment","attachment":{"type":"hook_additional_context","hookEvent":"%s","content":%s}}\n' "$2" "$(t_json "$3")" >> "$1"; }
t_uuser()  { printf '{"type":"user","uuid":"%s","message":{"role":"user","content":%s}}\n' "$2" "$(t_json "$3")" >> "$1"; }
state_file() { ls "$PROSE_QUESTION_STATE_DIR" 2>/dev/null | head -n 1; }
detect() { printf '%s' "$1" | python3 "$LIB" text; }   # the detector alone: prints "<kind>: <sentence>" and exits 0 on a hit

# ── the detector ────────────────────────────────────────────────────────────
test_detector_hits() {
    local t
    for t in 'Rename plan ready: 14 images get dated names, 3 go to trash. Should I apply it?' \
             'Two candidates fit: PRN-2260 and PRN-2263. Tell me which one to take first.' \
             'Both fixes pass locally. Shall I merge, or do you want the risk review first?' \
             $'Options:\n\nWhich one?\n\n1. Opus one-for-one\n2. Wait for Fable credits' \
             'Let me know whether the Telegram wording is fine before I wire it.' \
             'Q-1776-WIRE: wire the Stop hook now or after the real-transcript measurement?' \
             $'Report:\n\n- 21/21 pass\n- committed\n\nDo you want the handover now or after the E2E run?' \
             'Proceed?' \
             $'Shipped, 3 commits.\n\nStill open from earlier: does an "afos-hands … reload it" notice appear and disappear above the taskbar while the widgets jump?' \
             'Open point: do you want the Z8 baseline refreshed before the merge?' \
             'Left for you: which account should the new session use, ultra or max?' \
             'If you prefer the Opus run, tell me which items it should take.' \
             'Decision needed — please let me know whether the 5 % gate stays.'; do
        assert_success detect "$t" || true
        assert_eq 0 "$(detect "$t" >/dev/null; echo $?)" "a question to the owner is found: $(printf '%.60s' "$t")"
    done
    assert_contains "$(detect 'Ready. Should I push it?')" "should i" "the hit names its marker"
}
run_test "detector: questions and asks to the owner in the last paragraph are found" test_detector_hits

test_detector_misses_by_design() {
    local t
    for t in 'Shipped: 21/21 tests pass, commit 8f3e2a1 on cfg1776-build. Nothing left for you to do.' \
             'The failure was a race, right? No — measured, the row lands after the hooks return. Fixed by judging the payload field.' \
             'Why did it loop? Because the second Stop saw a new prompt row. The state file now keys on the prompt uuid.' \
             'Shutdown complete. Next: /clear' \
             'The owner had asked "why are you asking at the console???" — that is the bug this fixes. Done.' \
             $'The hook runs:\n```\nafd afk?\nshould I?\n```\nThe command above is what the hook runs.' \
             $'> should I apply it?\n\nThat was the line that never reached AFOS. The hook now blocks it.' \
             'The URL https://example.org/search?q=afos returns 404 — the page moved.' \
             'Is it done? Yes. Is it deployed? Not yet — the deploy runs at session end.' \
             'He will tell me tomorrow; until then the item stays open.' \
             'A watcher will tell me when it ends, and then template-push, E2E, and Q-CFG-REL5 follow.' \
             'The log can tell me which step failed; I read it after the run.' \
             'It would let me know about a stale lease, so no poll is needed.' \
             'Natural stop here — `cls` if you want it.' \
             $'| Suite | Result |\n|---|---|\n| test-x | 20/20 |\n\nAll green.' \
             'The date is 2026-12-25 (?) according to the log; the row itself carries no timestamp.' \
             $'## Open questions?\n\nNone left.' \
             $'Open items for the next session:\n\n1. Is the window large enough?\n2. Does CC write a uuid on every row?' \
             'Who owns the fix? cfg-agent-fleet, per the registry. Filed as CFG-1777 at P2.'; do
        assert_eq 1 "$(detect "$t" >/dev/null; echo $?)" "no question to the owner: $(printf '%.60s' "$t")"
    done
    assert_eq 1 "$(printf '' | python3 "$LIB" text >/dev/null; echo $?)" "empty text: no hit"
}
run_test "detector: reports, rhetorical and quoted questions, code, blockquotes, URLs, headings, tables pass" test_detector_misses_by_design

test_corpus_rates() {
    assert_file_exists "$CORPUS" "the labelled corpus ships with the test"
    local out; out=$(python3 "$LIB" corpus "$CORPUS"); local rc=$?
    assert_eq 0 "$rc" "corpus run: $out"
    local fp recall; fp=$(sed -n 's/.*fp_pct=\([0-9.]*\).*/\1/p' <<< "$out"); recall=$(sed -n 's/.*recall_pct=\([0-9.]*\).*/\1/p' <<< "$out")
    assert_eq 1 "$(python3 -c "print(int(float('${fp:-100}') <= 5.0))")" "false-positive rate on report-shaped texts is at most 5 % (measured: $out)"
    assert_eq 1 "$(python3 -c "print(int(float('${recall:-0}') >= 85.0))")" "at least 85 % of ask-shaped texts are found (measured: $out)"
}
run_test "detector: the labelled corpus — FP rate at most 5 %, recall at least 85 %" test_corpus_rates

# ── the hook ────────────────────────────────────────────────────────────────
test_afk_question_blocks_once() {
    p_setup; afk_on
    local q='Rename plan ready: 14 images get dated names, 3 go to trash. Should I apply it?'
    t_uuser "$TR" u-1 "rename the images"; t_tool "$TR"; t_result "$TR" ok; t_text "$TR" "$q"
    p_stop "$q"
    assert_eq 2 "$RC" "AFK + a prose question + no AskUserQuestion → the stop is blocked (stderr: $ERR)"
    assert_contains "$ERR" "$MSG" "the block message"
    assert_contains "$ERR" "AFOS/Telegram" "names where the owner reads questions"
    assert_eq "" "$OUT" "nothing on stdout"
    assert_neq "" "$(state_file)" "the turn is recorded in the state dir"
    assert_file_contains "$PROSE_QUESTION_LOG" "blocked" "logged"
    # CC feeds the block back and the model continues in the SAME turn; its next stop passes whatever it says
    t_user "$TR" $'Stop hook feedback:\nprose-question-stop (CFG-1776): put that question in AskUserQuestion — the owner reads questions in AFOS/Telegram, not this console.'
    t_text "$TR" "$q"
    p_stop "$q"
    assert_eq 0 "$RC" "the second stop of the same turn passes — no loop (stderr: $ERR)"
    assert_eq "" "$ERR" "and says nothing"
    # the feedback in the task-notification shape (what lib-hook-stdin.sh measured for Stop hook stderr) is no prompt either
    t_user "$TR" $'<task-notification>\n<summary>Stop hook feedback</summary>\n<event>prose-question-stop (CFG-1776): put that question in AskUserQuestion — the owner reads questions in AFOS/Telegram, not this console.</event>\n</task-notification>'
    t_text "$TR" "$q"; p_stop "$q"
    assert_eq 0 "$RC" "still the same turn: passes"
    # a NEW turn (a new prompt row) with a prose question is blocked again
    t_end "$TR"; t_uuser "$TR" u-2 "ok and the trash?"; t_text "$TR" "3 files. Delete them?"
    p_stop "3 files. Delete them?"
    assert_eq 2 "$RC" "the next turn's prose question is blocked again"
    p_teardown
}
run_test "hook: AFK + question → exit 2 once per turn; the feedback row is not a new turn; the next turn blocks again" test_afk_question_blocks_once

test_console_owner_passes() {
    p_setup   # no AFK flag, no AFOS evidence: the owner is at this console and reads the question
    p_turn "rename the images" "Should I apply it?"
    local s e; s=$(date +%s%N); p_stop "Should I apply it?"; e=$(date +%s%N)
    assert_eq 0 "$RC" "exit 0"; assert_eq "" "$ERR" "silent"; assert_eq "" "$(state_file)" "no state"
    assert_file_not_exists "$PROSE_QUESTION_LOG" "no log line: an ordinary turn end is not an event"
    assert_eq 1 "$(( (e - s) / 1000000 < 1000 ))" "the common path returns in under a second (measured $(( (e - s) / 1000000 )) ms)"
    afk_on; p_turn "x" "Shipped: 21/21 pass. Nothing left for you to do."
    p_stop "Shipped: 21/21 pass. Nothing left for you to do."
    assert_eq 0 "$RC" "AFK but no question: exit 0"; assert_eq "" "$ERR"
    p_teardown
}
run_test "hook: the owner at this console (no AFK, no AFOS) → never blocked, silent and fast; AFK without a question → exit 0" test_console_owner_passes

test_afos_evidence_blocks() {
    p_setup; local q='Which one, the catalog post or the deploy restart?'
    # (a) the afos-lines tag recorded as the prompt hook's attachment after his line
    t_user "$TR" "afos"; t_attach "$TR" UserPromptSubmit "$AFOS_TAG"; t_tool "$TR"; t_result "$TR" ok; t_text "$TR" "$q"
    p_stop "$q"; assert_eq 2 "$RC" "the tag in the hook's attachment → the owner is at AFOS → blocked (stderr: $ERR)"
    # (b) the tag inside the prompt row's own text
    p_setup; t_blocks "$TR" "$AFOS_TAG"; t_text "$TR" "$q"; p_stop "$q"; assert_eq 2 "$RC" "the tag in the prompt row → blocked"
    # (c) the wake word alone (AFOS woke an idle session; its lines came as context)
    p_setup; t_user "$TR" "afos"; t_text "$TR" "$q"; p_stop "$q"; assert_eq 2 "$RC" "the wake word prompt → blocked"
    # (d) the answer-source note of an AFOS-answered card in an EARLIER turn; this turn began with a harness notice
    p_setup; t_user "$TR" "go"; t_ask "$TR"; t_attach "$TR" PreToolUse "The user answered this question in AFOS (the agentic OS shell), not in this terminal; the tool result carries the answers."
    t_result "$TR" 'The user answered: "which"="A"'; t_text "$TR" "Taking A. Launching the builder."; t_end "$TR"
    t_user "$TR" $'<task-notification>\n<summary>Agent done</summary>\n<event>built</event>\n</task-notification>'; t_text "$TR" "Builder done. Merge it now?"
    p_stop "Builder done. Merge it now?"; assert_eq 2 "$RC" "the last human word came through AFOS (an answered card), the turn's prompt is a harness notice → blocked"
    # (e) the tag only inside a tool result (a grep of the hooks) is data, never evidence
    p_setup; t_user "$TR" "grep the hooks for the tag"; t_tool "$TR"; t_result "$TR" "lib-afos-lines.sh:14: === AFOS from <from> (send <id>) ==="; t_text "$TR" "$q"
    p_stop "$q"; assert_eq 0 "$RC" "the tag inside a tool result: the owner typed at this console → exit 0"
    # (f) a typed console line AFTER an AFOS line: he is back at the console
    p_setup; t_user "$TR" "afos"; t_attach "$TR" UserPromptSubmit "$AFOS_TAG"; t_text "$TR" "ok"; t_end "$TR"
    t_user "$TR" "now from the keyboard"; t_text "$TR" "$q"; p_stop "$q"; assert_eq 0 "$RC" "a later typed prompt → console → exit 0"
    p_teardown
}
run_test "hook: AFOS evidence (tag as attachment or in the prompt, the wake word, an AFOS-answered card) blocks; a tool result or a later typed line does not" test_afos_evidence_blocks

test_exemptions() {
    p_setup; afk_on; local q='Should I apply it?'
    p_turn "x" "$q"; p_stop "$q" '{"agent_id":"agent-7"}'
    assert_eq 0 "$RC" "a subagent's stop (agent_id) → exit 0"; assert_eq "" "$ERR"
    p_setup; afk_on; t_user "$TR" "x"; t_ask "$TR"; t_result "$TR" 'The user answered: "q"="yes"'; t_text "$TR" "$q"
    p_stop "$q"; assert_eq 0 "$RC" "an AskUserQuestion in this turn → exit 0 (the question went where it belongs)"
    p_setup; afk_on; p_turn "x" "$q"
    p_stop "$q" '{"agent_id":""}'; assert_eq 0 "$RC" "an agent_id key, even empty, marks a subagent payload"
    p_setup; afk_on; p_turn "x" "$q"
    OUT=$(printf '%s' '{"hook_event_name":"Stop","session_id":"sess-p","cwd":"/x","last_assistant_message":"Should I?"}' | bash "$HOOK" 2>/dev/null); RC=$?
    assert_eq 0 "$RC" "no transcript_path → exit 0"
    p_stop "$q" "{\"transcript_path\":\"$TEST_TMPDIR/missing.jsonl\"}"; assert_eq 0 "$RC" "a missing transcript → exit 0"
    p_teardown
}
run_test "hook: subagents, a turn with an AskUserQuestion, no or missing transcript → exit 0" test_exemptions

test_payload_without_text_uses_transcript() {
    p_setup; afk_on
    p_turn "x" "Two options remain. Which do you want?"
    p_stop -; assert_eq 2 "$RC" "no last_assistant_message (older CC): the transcript's final text is judged → blocked"
    p_setup; afk_on; t_user "$TR" "x"; t_text "$TR" "Which do you want?"; t_tool "$TR"
    p_stop -; assert_eq 0 "$RC" "the transcript ends on a tool call: no final text → exit 0"
    p_setup; afk_on; t_user "$TR" "x"; t_tool "$TR"; t_result "$TR" ok
    p_stop "Should I apply it?"; assert_eq 2 "$RC" "the payload's text decides even when the text row is not on disk yet (the CFG-1201 race)"
    p_teardown
}
run_test "hook: without the payload field the transcript's last text is judged; the payload text wins when present" test_payload_without_text_uses_transcript

test_stop_hook_active_guard() {
    p_setup; afk_on
    mkdir -p "$PROSE_QUESTION_STATE_DIR"; printf 'other-key %s\n' "$(date +%s)" > "$PROSE_QUESTION_STATE_DIR/sess-p"
    p_turn "x" "Should I apply it?"
    p_stop "Should I apply it?" '{"stop_hook_active":true}'
    assert_eq 0 "$RC" "stop_hook_active with a block of this session under 5 min old → pass (belt and braces against an unknown feedback shape)"
    printf 'other-key %s\n' "$(( $(date +%s) - 900 ))" > "$PROSE_QUESTION_STATE_DIR/sess-p"
    p_stop "Should I apply it?" '{"stop_hook_active":true}'
    assert_eq 2 "$RC" "an old record does not shield: a new turn's question is blocked"
    p_teardown
}
run_test "hook: stop_hook_active right after this hook's own block passes; an old record does not shield" test_stop_hook_active_guard

test_through_safe_run_and_fail_open() {
    p_setup; afk_on; local q='Should I apply it?'
    mkdir -p "$HOME/.claude/hooks"; cp "$HOOK" "$SAFE_RUN" "$HOME/.claude/hooks/"
    p_turn "x" "$q"
    local json; json=$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"Stop","session_id":"sess-p","transcript_path":sys.argv[1],"cwd":"/x","stop_hook_active":False,"last_assistant_message":sys.argv[2]}))' "$TR" "$q")
    OUT=$(printf '%s' "$json" | bash "$HOME/.claude/hooks/safe-run.sh" prose-question-stop.sh 2>"$TEST_TMPDIR/err"); RC=$?; ERR=$(cat "$TEST_TMPDIR/err")
    assert_eq 2 "$RC" "through safe-run.sh the block passes as exit 2"; assert_contains "$ERR" "$MSG" "with the message on stderr"
    rm -rf "$PROSE_QUESTION_STATE_DIR"
    export PROSE_QUESTION_LIB="$TEST_TMPDIR/missing.py"
    OUT=$(printf '%s' "$json" | bash "$HOME/.claude/hooks/safe-run.sh" prose-question-stop.sh 2>"$TEST_TMPDIR/err"); RC=$?
    assert_eq 0 "$RC" "the judge lib missing → exit 0 (fails open)"; assert_eq "" "$OUT" "nothing on stdout"
    printf 'import sys\nraise SystemExit("boom")\n' > "$TEST_TMPDIR/broken.py"; export PROSE_QUESTION_LIB="$TEST_TMPDIR/broken.py"
    OUT=$(printf '%s' "$json" | bash "$HOME/.claude/hooks/safe-run.sh" prose-question-stop.sh 2>"$TEST_TMPDIR/err"); RC=$?
    assert_eq 0 "$RC" "a crashing judge → exit 0, nothing blocked"; assert_eq "" "$OUT"
    assert_file_contains "$PROSE_QUESTION_LOG" "judge failed" "the failure is logged"
    p_teardown
}
run_test "hook: through safe-run.sh exit 2 passes through; a missing or crashing judge fails open" test_through_safe_run_and_fail_open

test_care_burn_idle_warning() {
    p_setup; local txt='Shipped: 21/21 pass. Nothing left for you to do.'
    printf 'burn warm %s hook\n' "$(date +%s)" > "$HOME/.afd-care.mode"
    p_turn "x" "$txt"; p_stop "$txt"
    assert_eq 0 "$RC"; assert_eq "" "$ERR" "OFF by default: no warning"
    export PROSE_QUESTION_CARE_WARN=1
    p_stop "$txt"
    assert_eq 0 "$RC" "the warning never blocks"; assert_contains "$ERR" "CARE_BURN_IDLE" "one warning: burn mode, 0 agents, 0 jobs (stderr: $ERR)"
    assert_eq 1 "$(grep -c . <<< "$ERR")" "exactly one line"
    p_stop "$txt" '{"background_tasks":[{"type":"shell","id":"b1"}]}'
    assert_eq "" "$ERR" "an agent or task still running → no warning"
    export GPI_STATE="$TEST_TMPDIR/gpi.json"; printf '{"ops":{"j1":{"label":"e2e","pct":40}}}\n' > "$GPI_STATE"
    p_stop "$txt"; assert_eq "" "$ERR" "a running job (gpi) → no warning"
    printf '{"ops":{"s1":{"label":"server","kind":"service"}}}\n' > "$GPI_STATE"
    p_stop "$txt"; assert_contains "$ERR" "CARE_BURN_IDLE" "a long-lived service is not a job: the warning stands"
    printf 'save warm %s hook\n' "$(date +%s)" > "$HOME/.afd-care.mode"
    p_stop "$txt"; assert_eq "" "$ERR" "mode save → no warning"
    rm -f "$HOME/.afd-care.mode"; p_stop "$txt"; assert_eq "" "$ERR" "no mode file (the default, save) → no warning"
    p_teardown
}
run_test "optional check: care mode burn + 0 agents + 0 jobs → one stderr warning, never a block; OFF without PROSE_QUESTION_CARE_WARN=1" test_care_burn_idle_warning

test_measure_cli() {
    p_setup; local a="$TEST_TMPDIR/a.jsonl" b="$TEST_TMPDIR/b.jsonl"
    : > "$a"; : > "$b"
    local ts='"timestamp":"2026-12-25T10:00:00.000Z"'
    for f in "$a" "$b"; do
        printf '{"type":"user",%s,"message":{"role":"user","content":"fix it"}}\n' "$ts" >> "$f"
        printf '{"type":"assistant",%s,"message":{"content":[{"type":"text","text":"Fixed. Should I push it?"}]}}\n' "$ts" >> "$f"
        printf '{"type":"system","subtype":"turn_duration","durationMs":1}\n' >> "$f"
        printf '{"type":"user",%s,"message":{"role":"user","content":"thanks"}}\n' "$ts" >> "$f"
        printf '{"type":"assistant",%s,"message":{"content":[{"type":"text","text":"Pushed, 3 commits."}]}}\n' "$ts" >> "$f"
        printf '{"type":"system","subtype":"turn_duration","durationMs":1}\n' >> "$f"
        printf '{"type":"user","timestamp":"2026-12-24T10:00:00.000Z","message":{"role":"user","content":"old"}}\n' >> "$f"
        printf '{"type":"assistant","timestamp":"2026-12-24T10:00:00.000Z","message":{"content":[{"type":"text","text":"Old day. Delete it?"}]}}\n' >> "$f"
        printf '{"type":"system","subtype":"turn_duration","durationMs":1}\n' >> "$f"
    done
    local out; out=$(python3 "$LIB" measure --since 2026-12-25 --samples 1 "$a" "$b"); local rc=$?
    assert_eq 0 "$rc" "measure runs: $out"
    assert_contains "$out" "turns=4" "4 final texts of that day (the 2026-12-24 turns are not counted)"
    assert_contains "$out" "hits=2" "2 hits"
    assert_contains "$out" "would_block=2" "none of them asked a card"
    assert_contains "$out" "rate_pct=50.0" "the rate on that day's final texts"
    assert_eq 1 "$(grep -c '^sample:' <<< "$out")" "one sample line, as asked"
    assert_contains "$out" "Should I push it?" "the sample shows the hit verbatim"
    out=$(python3 "$LIB" measure "$a"); assert_contains "$out" "turns=3" "without --since every turn counts"
    p_teardown
}
run_test "measure CLI: counts a day's final assistant texts, hits, would-block and samples over real transcripts" test_measure_cli

test_registered_in_settings() {
    local n; n=$(python3 -c 'import json,sys
d = json.load(open(sys.argv[1])); n = 0
for g in d.get("hooks", {}).get("Stop", []):
    for h in g.get("hooks", []):
        if h.get("command") == "bash ~/.claude/hooks/safe-run.sh prose-question-stop.sh": n += 1
print(n)' "$REPO_ROOT/setup/config/settings.json")
    assert_eq 1 "$n" "registered once in the Stop group through safe-run.sh"
}
run_test "settings.json: the hook is a Stop hook through safe-run.sh" test_registered_in_settings

suite_summary
