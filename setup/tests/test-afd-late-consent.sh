#!/usr/bin/env bash
# Tests for the RECORDING side of lib-afd-late-bind.sh (CFG-1688 → CFG-1784 redesign; the owner 2026-12-22 18:22: "answers
# that are uniquely addressed by questions message Id must be accepted no matter the timeout."): how a late answer is
# mapped onto its question's saved input and written to the consent record, and how the saved input is kept — written
# ONCE at the ask, beside the consent record (CFG-1770 locks that dir against tool writes), pruned at the server's 30-day
# memory. The binding rules themselves (what names a question, refusals, forgery) are test-afd-late-bind.sh's.
# Drives afd_route_messages (lib-afd-msg.sh) with a mock afd serving server rows (lib-afd-mock-questions.py), in a
# sandbox HOME; the live consent record is never touched.
source "$(dirname "$0")/test-helpers.sh"

LIB="$REPO_ROOT/global/hooks/lib-afd-late-bind.sh"
MSG_LIB="$REPO_ROOT/global/hooks/lib-afd-msg.sh"
# shellcheck source=lib-afd-late-fixtures.sh
source "$(dirname "$0")/lib-afd-late-fixtures.sh"
suite_header "lib-afd-late-bind.sh: a late Telegram answer is recorded like an answer in time (CFG-1688 / CFG-1784)"

N_ENV=0
setup_env() {   # a fresh sandbox HOME per test under the suite's own temp dir — nothing is deleted
    N_ENV=$((N_ENV + 1))
    export HOME="$TEST_TMPDIR/home-$N_ENV"; export AFD_MSG_DIR="$HOME/.afd-msgs"
    unset FLEET_CONSENT_LOG AFD_PROJECT_ROOTS AFD_TOKEN AFD_CLI AFD_MOCK_ROWS
    mkdir -p "$AFD_MSG_DIR" "$HOME/notifs" "$HOME/.claude/logs"
    CONSENT="$HOME/.local/state/fleet-consent/answers.jsonl"
    afd_fx_mock_afd
    local p; for p in cfg-agent-fleet gamma; do mkdir -p "$HOME/$p"; git -C "$HOME/$p" init -q; done
}
NOW=$(date +%s)
ONEQ='{"questions":[{"question":"Release batch6 now?","header":"Q-CFG-REL6","multiSelect":false,"options":[{"label":"Release now (Recommended)","description":"x"},{"label":"Later","description":"y"}]}]}'
TWOQ='{"questions":[{"question":"A?","header":"Q-A","options":[{"label":"a1"},{"label":"a2"}]},{"question":"B?","header":"Q-B","options":[{"label":"b1"},{"label":"b2"}]}]}'
MULTI='{"questions":[{"question":"Which extras?","header":"Q-X","multiSelect":true,"options":[{"label":"Docs"},{"label":"Previews"},{"label":"Nothing"}]}]}'
asked() { afd_fx_question "$1" cfg-agent-fleet $((NOW - 600)) "${2:-$ONEQ}" "${3:-sid-$1}"; }   # asked <q> [tool_input] [sid]
route() { afd_fx_inbound "$1" "$2" "$NOW" "${3:-{\}}"; afd_fx_line "$1" > "$HOME/pending.jsonl"; bash -c "source '$MSG_LIB'; afd_route_messages gamma" >/dev/null; }   # route <id> <text> [extra]
rec_field() { python3 -I -c "import json,sys; L=[json.loads(l) for l in open(sys.argv[1]) if l.strip()]; print(L[int(sys.argv[3])].get(sys.argv[2],'') if L else '')" "$CONSENT" "$1" "${2:--1}" 2>/dev/null; }
rec_lines() { local n; n=$(grep -c . "$CONSENT" 2>/dev/null) || true; echo "${n:-0}"; }
mapped() { python3 -I -c "import json,sys; d=json.loads(open(sys.argv[1]).read().splitlines()[-1]); print('unmapped' if d.get('mapped') is False else 'mapped')" "$CONSENT" 2>/dev/null; }

t_lead_number_records_option() {
    setup_env; asked 3318
    route 3901 '@cfg 3318 1'
    echo "    measured header=$(rec_field header) answer=$(rec_field answer) session=$(rec_field session)"
    assert_eq "Q-CFG-REL6|Release now (Recommended)|sid-3318" "$(rec_field header)|$(rec_field answer)|$(rec_field session)" \
        "'@cfg 3318 1' after the timeout is recorded as option 1 under the question's header and session"
    assert_eq "mapped" "$(mapped)" "an option number is mapped — it unlocks its MG-OK"
}
run_test "a late '<id> <n>' answer is recorded as that option (CFG-1688)" t_lead_number_records_option

t_reply_records_option_by_label() {
    setup_env; asked 3325
    route 3902 'later' '{"reply_to":3325}'
    echo "    measured header=$(rec_field header) answer=$(rec_field answer)"
    assert_eq "Q-CFG-REL6|Later" "$(rec_field header)|$(rec_field answer)" "a Telegram Reply 'later' to the timed-out question is the option with that label (any case)"
    assert_eq "mapped" "$(mapped)" "a label is mapped"
}
run_test "a late Telegram Reply with an option's label is recorded as that option (CFG-1688)" t_reply_records_option_by_label

t_free_text_unmapped() {
    setup_env; asked 3330
    route 3903 '3330 yes but only after the gates'
    echo "    measured answer=$(rec_field answer) $(mapped)"
    assert_eq "yes but only after the gates" "$(rec_field answer)" "free text is kept verbatim, without the question number"
    assert_eq "unmapped" "$(mapped)" "free text is recorded unmapped — it unlocks no MG-OK"
}
run_test "a late free-text answer is recorded unmapped (CFG-1688)" t_free_text_unmapped

t_two_questions_map_as_the_relay_maps() {
    setup_env; asked 3340 "$TWOQ"
    route 3904 '3340 1'
    assert_eq "unmapped|2" "$(mapped)|$(rec_lines)" "one number for a two-question round is ambiguous: recorded verbatim under both headers, unmapped (consent: $(cat "$CONSENT" 2>/dev/null))"
    setup_env; asked 3341 "$TWOQ"
    route 3905 '#3341 2 b1'
    echo "    measured: $(rec_field header 0)=$(rec_field answer 0) $(rec_field header 1)=$(rec_field answer 1)"
    assert_eq "a2|b1|mapped" "$(rec_field answer 0)|$(rec_field answer 1)|$(mapped)" "one valid pick per question maps the round as the relay does in time (CFG-1608)"
    setup_env; asked 3342 "$MULTI"
    route 3906 '2' '{"reply_to":3342}'
    assert_eq "Previews|mapped" "$(rec_field answer)|$(mapped)" "a multiSelect question: one option number is its label"
    setup_env; asked 3343 "$MULTI"
    route 3907 '1,3' '{"reply_to":3343}'
    assert_eq "Docs, Nothing|mapped" "$(rec_field answer)|$(mapped)" "a multiSelect question: '1,3' ticks two options"
}
run_test "a multi-question round and a multiSelect question map as the relay maps an answer in time (CFG-1688, CFG-1608)" t_two_questions_map_as_the_relay_maps

t_out_of_range_unmapped() {
    setup_env; asked 3350
    route 3908 '3350 7'
    assert_eq "7|unmapped" "$(rec_field answer)|$(mapped)" "an option number the question does not have is free text: recorded verbatim, unmapped"
}
run_test "an out-of-range number after an explicit reference stays unmapped (CFG-1688)" t_out_of_range_unmapped

t_dash_stripped() {
    setup_env; asked 3410
    route 3909 '3410 - 2'
    assert_eq "Later" "$(rec_field answer)" "'<q> - 2' is option 2 (review F4)"
}
run_test "a dash between number and answer is stripped (review F4)" t_dash_stripped

t_input_file_private_and_planted_ignored() {
    setup_env; asked 3380
    local f="$HOME/.local/state/fleet-consent/asked-input/3380.json"
    assert_eq "600" "$(stat -c %a "$f" 2>/dev/null)" "the saved question input is 0600"
    assert_eq "session_id,tool_input|sid-3380" "$(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(",".join(sorted(d)) + "|" + d["session_id"])' "$f")" "and holds the session and the tool input only (got: $(cut -c1-120 "$f"))"
    [[ ! -e "$AFD_MSG_DIR/.asked-input/3380.json" ]] || { echo "    input also left in ~/.afd-msgs"; return 1; }
    # no input in the consent dir, one planted in ~/.afd-msgs: nothing is recorded (review F1)
    setup_env; AFD_FX_NOSAVE=1 asked 3390
    mkdir -p "$AFD_MSG_DIR/.asked-input"
    printf '{"session_id":"s","tool_input":{"questions":[{"question":"x?","header":"Q-PLANTED","options":[{"label":"Yes"}]}]}}' > "$AFD_MSG_DIR/.asked-input/3390.json"
    route 3910 '3390 1'
    assert_eq "0" "$(rec_lines)" "an input planted in ~/.afd-msgs is never read (review F1; consent: $(cat "$CONSENT" 2>/dev/null))"
    assert_contains "$(cat "$AFD_MSG_DIR/cfg-agent-fleet.jsonl")" "no saved input" "the delivered line says why (queue: $(cat "$AFD_MSG_DIR/cfg-agent-fleet.jsonl"))"
}
run_test "the saved input lives in the consent dir (CFG-1770 locks it), 0600, session + tool input only; a planted input records nothing (review F1)" t_input_file_private_and_planted_ignored

t_newer_answer_wins() {
    setup_env; asked 3400
    mkdir -p "$(dirname "$CONSENT")"
    printf '{"time":"%s","session":"sid-9","header":"Q-CFG-REL6","question":"Release batch6 now?","answer":"Later"}\n' "$(date -d '+1 min' +%Y-%m-%dT%H:%M:%S)" >> "$CONSENT"
    route 3911 '3400 1'
    echo "    measured last answer: $(rec_field answer) (lines $(rec_lines))"
    assert_eq "Later|1" "$(rec_field answer)|$(rec_lines)" "a late answer never overrides an answer given under the same header after the question was asked (review F2)"
    assert_contains "$(cat "$AFD_MSG_DIR/cfg-agent-fleet.jsonl")" "newer" "the delivered line says a newer answer stands (queue: $(cat "$AFD_MSG_DIR/cfg-agent-fleet.jsonl"))"
}
run_test "a newer answer under the same header is not overridden (review F2)" t_newer_answer_wins

t_saved_input_written_once_and_pruned_at_30_days() {
    setup_env
    bash -c "source '$LIB'; afd_late_save_input 3420 \"\$1\"" _ "{\"session_id\":\"first\",\"tool_input\":$ONEQ}"
    bash -c "source '$LIB'; afd_late_save_input 3420 \"\$1\"" _ "{\"session_id\":\"second\",\"tool_input\":$TWOQ}"
    local d="$HOME/.local/state/fleet-consent/asked-input"
    assert_eq "first" "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("session_id"))' "$d/3420.json")" "a second save for the same question changes nothing: written once, at the ask"
    touch -d '-31 days' "$d/3420.json"
    bash -c "source '$LIB'; afd_late_save_input 3421 \"\$1\"" _ "{\"session_id\":\"s\",\"tool_input\":$ONEQ}"
    touch -d '-29 days' "$d/3421.json"; printf '{}' > "$d/notes.txt"; touch -d '-40 days' "$d/notes.txt"
    bash -c "source '$LIB'; afd_late_save_input 3422 \"\$1\"" _ "{\"session_id\":\"s\",\"tool_input\":$ONEQ}"
    echo "    measured: $(ls "$d" | tr '\n' ' ')"
    [[ ! -e "$d/3420.json" && -e "$d/3421.json" && -e "$d/3422.json" && -e "$d/notes.txt" ]]; local r=$?
    assert_eq "0" "$r" "a save drops saved inputs older than 30 days (the server's memory of questions) and nothing else"
}
run_test "the saved input is written once; inputs older than 30 days are pruned at the next save" t_saved_input_written_once_and_pruned_at_30_days

t_wired_into_afd_ask() {
    assert_file_contains "$REPO_ROOT/global/hooks/afd-ask.sh" "afd_asked_save_input" "afd-ask.sh saves each Telegram question's input"
    assert_file_contains "$REPO_ROOT/global/hooks/afd-ask.sh" "afd_ask_telegram_text" "and sends the text lib-afd-late-bind.sh composes (the header line per question)"
    assert_file_not_exists "$REPO_ROOT/global/hooks/lib-afd-late-consent.sh" "the CFG-1688 recorder is gone: one recorder, lib-afd-late-bind.sh"
}
run_test "afd-ask.sh saves each Telegram question's input and sends the composed text" t_wired_into_afd_ask

suite_summary
