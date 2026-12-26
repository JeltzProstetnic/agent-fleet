#!/usr/bin/env bash
# Tests for lib-afd-late-consent.sh (CFG-1688; the owner 2026-12-22 18:22: "answers that are uniquely addressed by
# questions message Id must be accepted no matter the timeout."). A Telegram answer after the AFK timeout — a Reply to
# the question, or a line leading with its number ("3318 1", "@cfg 3318 1") — reached the session only as a labelled
# message: the consent record never got it, so agent-launch-gate kept refusing what he had answered (3x on 2026-12-22).
# Now afd-ask.sh keeps each Telegram question's input (.asked-input/<q>.json) and the late-answer paths of
# lib-afd-asked.sh record the late answer like an answer in time: one question + an option number → that option's
# label under the question's own header; anything else verbatim and unmapped (it unlocks nothing, as for an answer in
# time that afd-ask.sh could not split).
source "$(dirname "$0")/test-helpers.sh"

LIB="$REPO_ROOT/global/hooks/lib-afd-asked.sh"
suite_header "lib-afd-late-consent.sh (a late Telegram answer is recorded — CFG-1688)"

N_ENV=0
setup_env() {   # a fresh sandbox HOME per test under the suite's own temp dir — nothing is deleted
    N_ENV=$((N_ENV + 1))
    export HOME="$TEST_TMPDIR/home-$N_ENV"; export AFD_MSG_DIR="$HOME/.afd-msgs"
    unset FLEET_CONSENT_LOG
    mkdir -p "$AFD_MSG_DIR"
    CONSENT="$HOME/.local/state/fleet-consent/answers.jsonl"
}
asked() {   # asked <q> <outcome> <project> <sid> <tool_input json>
    printf '{"ev":"asked","q":%s,"project":"%s","sid":"%s","pid":"1","pstart":"1","question":"Q text","wait":"900","at":%s}\n' \
        "$1" "$3" "$4" "$(date +%s)" >> "$AFD_MSG_DIR/.asked.jsonl"
    printf '{"ev":"outcome","q":%s,"outcome":"%s","told":"","at":%s}\n' "$1" "$2" "$(date +%s)" >> "$AFD_MSG_DIR/.asked.jsonl"
    bash -c "source '$LIB'; afd_asked_save_input '$1' \"\$1\"" _ "{\"session_id\":\"$4\",\"tool_input\":$5}"
}
ONEQ='{"questions":[{"question":"Release batch6 now?","header":"Q-CFG-REL6","multiSelect":false,"options":[{"label":"Release now (Recommended)","description":"x"},{"label":"Later","description":"y"}]}]}'
TWOQ='{"questions":[{"question":"A?","header":"Q-A","options":[{"label":"a1"},{"label":"a2"}]},{"question":"B?","header":"Q-B","options":[{"label":"b1"},{"label":"b2"}]}]}'
rec_field() { python3 -I -c "import json,sys; L=[json.loads(l) for l in open(sys.argv[1]) if l.strip()]; print(L[-1].get(sys.argv[2],'') if L else '')" "$CONSENT" "$1" 2>/dev/null; }
lead() { bash -c "source '$LIB'; afd_asked_late_route \"\$1\" \"\$2\"" _ "$1" "${2:-}"; }
reply() { bash -c "source '$LIB'; afd_asked_annotate \"\$1\"" _ "$1"; }

t_lead_number_records_option() {
    setup_env; asked 3318 timeout cfg-agent-fleet sid-1 "$ONEQ"
    lead '{"id":901,"message":"@cfg 3318 1"}' cfg-agent-fleet >/dev/null
    echo "    measured header=$(rec_field header) answer=$(rec_field answer) session=$(rec_field session)"
    assert_eq "Q-CFG-REL6|Release now (Recommended)|sid-1" "$(rec_field header)|$(rec_field answer)|$(rec_field session)" \
        "'@cfg 3318 1' after the timeout is recorded as option 1 under the question's header and session"
}
run_test "a late '<id> <n>' answer is recorded as that option (CFG-1688)" t_lead_number_records_option

t_reply_records_option() {
    setup_env; asked 3325 timeout cfg-agent-fleet sid-2 "$ONEQ"
    reply '{"id":902,"message":"2","reply_to":3325}' >/dev/null
    echo "    measured header=$(rec_field header) answer=$(rec_field answer)"
    assert_eq "Q-CFG-REL6|Later" "$(rec_field header)|$(rec_field answer)" "a Telegram Reply '2' to the timed-out question is option 2"
}
run_test "a late Telegram Reply is recorded as that option (CFG-1688)" t_reply_records_option

t_free_text_unmapped() {
    setup_env; asked 3330 timeout cfg-agent-fleet sid-3 "$ONEQ"
    lead '{"id":903,"message":"3330 yes but only after the gates"}' >/dev/null
    echo "    measured answer=$(rec_field answer) mapped=$(rec_field unmapped)"
    assert_contains "$(tail -n 1 "$CONSENT" 2>/dev/null)" "yes but only after the gates" "free text is kept verbatim" || return 1
    assert_eq "unmapped" "$(python3 -I -c "import json,sys; d=json.loads(open(sys.argv[1]).read().splitlines()[-1]); print('unmapped' if d.get('unmapped') or d.get('mapped') is False else 'mapped')" "$CONSENT")" \
        "free text is recorded unmapped — it unlocks no MG-OK"
}
run_test "a late free-text answer is recorded unmapped (CFG-1688)" t_free_text_unmapped

t_two_questions_number_unmapped() {
    setup_env; asked 3340 timeout cfg-agent-fleet sid-4 "$TWOQ"
    lead '{"id":904,"message":"3340 1"}' >/dev/null
    assert_eq "unmapped" "$(python3 -I -c "import json,sys; d=json.loads(open(sys.argv[1]).read().splitlines()[-1]); print('unmapped' if d.get('unmapped') or d.get('mapped') is False else 'mapped')" "$CONSENT" 2>/dev/null)" \
        "a bare number for a two-question round is ambiguous: recorded unmapped"
}
run_test "a bare number for a multi-question round stays unmapped (CFG-1688)" t_two_questions_number_unmapped

t_out_of_range_unmapped() {
    setup_env; asked 3350 timeout cfg-agent-fleet sid-5 "$ONEQ"
    lead '{"id":905,"message":"3350 7"}' >/dev/null
    assert_eq "unmapped" "$(python3 -I -c "import json,sys; d=json.loads(open(sys.argv[1]).read().splitlines()[-1]); print('unmapped' if d.get('unmapped') or d.get('mapped') is False else 'mapped')" "$CONSENT" 2>/dev/null)" \
        "an option number the question does not have is not a choice"
}
run_test "an out-of-range number stays unmapped (CFG-1688)" t_out_of_range_unmapped

t_answered_in_time_not_relabelled() {
    setup_env; asked 3360 answered cfg-agent-fleet sid-6 "$ONEQ"
    lead '{"id":906,"message":"3360 2"}' >/dev/null
    [[ ! -s "$CONSENT" ]]; r=$?
    echo "    measured consent lines: $(wc -l < "$CONSENT" 2>/dev/null || echo 0)"
    assert_eq "0" "$r" "a question answered in time gets no second, late record"
}
run_test "a question answered in time is not recorded again (CFG-1688)" t_answered_in_time_not_relabelled

t_no_saved_input_no_record() {
    setup_env
    printf '{"ev":"asked","q":3370,"project":"cfg-agent-fleet","sid":"s","pid":"1","pstart":"1","question":"q","wait":"900","at":%s}\n{"ev":"outcome","q":3370,"outcome":"timeout","told":"","at":%s}\n' "$(date +%s)" "$(date +%s)" >> "$AFD_MSG_DIR/.asked.jsonl"
    local out; out=$(lead '{"id":907,"message":"3370 1"}')
    [[ ! -s "$CONSENT" && "$out" == *late_answer_to* ]]; r=$?
    assert_eq "0" "$r" "without the saved input nothing is recorded, and the late answer is still routed as before"
}
run_test "no saved input: routed as before, nothing recorded (CFG-1688)" t_no_saved_input_no_record

t_input_file_private() {
    setup_env; asked 3380 timeout cfg-agent-fleet sid-8 "$ONEQ"
    local f="$HOME/.local/state/fleet-consent/asked-input/3380.json"
    assert_eq "600" "$(stat -c %a "$f" 2>/dev/null)" "the saved question input is 0600" || return 1
    [[ ! -e "$AFD_MSG_DIR/.asked-input/3380.json" ]] || { echo "    input also left in ~/.afd-msgs"; return 1; }
}
run_test "the saved input lives in the consent dir (CFG-1770 locks it), 0600 — review F1" t_input_file_private

t_planted_afd_msgs_input_ignored() {
    setup_env
    printf '{"ev":"asked","q":3390,"project":"cfg-agent-fleet","sid":"s","pid":"1","pstart":"1","question":"q","wait":"900","at":%s}\n{"ev":"outcome","q":3390,"outcome":"timeout","told":"","at":%s}\n' "$(date +%s)" "$(date +%s)" >> "$AFD_MSG_DIR/.asked.jsonl"
    mkdir -p "$AFD_MSG_DIR/.asked-input"
    printf '{"session_id":"s","tool_input":{"questions":[{"question":"x?","header":"Q-PLANTED","options":[{"label":"Yes"}]}]}}' > "$AFD_MSG_DIR/.asked-input/3390.json"
    lead '{"id":910,"message":"3390 1"}' >/dev/null
    [[ ! -s "$CONSENT" ]]; r=$?
    assert_eq "0" "$r" "an input planted in ~/.afd-msgs is never read (review F1)"
}
run_test "a planted input in ~/.afd-msgs records nothing (review F1)" t_planted_afd_msgs_input_ignored

t_newer_answer_wins() {
    setup_env; asked 3400 timeout cfg-agent-fleet sid-9 "$ONEQ"
    mkdir -p "$(dirname "$CONSENT")"
    printf '{"time":"%s","session":"sid-9","header":"Q-CFG-REL6","question":"Release batch6 now?","answer":"Later"}\n' "$(date -d '+1 min' +%Y-%m-%dT%H:%M:%S)" >> "$CONSENT"
    lead '{"id":911,"message":"3400 1"}' >/dev/null
    echo "    measured last answer: $(rec_field answer) (lines $(wc -l < "$CONSENT"))"
    assert_eq "Later" "$(rec_field answer)" "a late answer never overrides a newer answer under the same header (review F2)"
}
run_test "a newer answer under the same header is not overridden (review F2)" t_newer_answer_wins

t_dash_stripped() {
    setup_env; asked 3410 timeout cfg-agent-fleet sid-10 "$ONEQ"
    lead '{"id":912,"message":"3410 - 2"}' >/dev/null
    assert_eq "Later" "$(rec_field answer)" "'<q> - 2' is option 2 (review F4)"
}
run_test "a dash between number and answer is stripped (review F4)" t_dash_stripped

t_bound_forward_records() {
    setup_env; asked 3430 timeout fleet-care sid-12 "$ONEQ"
    # what `afd forward` files for "3430 2" (lib-afd-forward.sh binds it: for_question) and line 104 annotates
    reply '{"id":913,"message":"3430 2","for_question":3430,"redirected":true,"forwarded_from":"other-project"}' >/dev/null
    echo "    measured header=$(rec_field header) answer=$(rec_field answer) source=$(rec_field source)"
    assert_eq "Q-CFG-REL6|Later" "$(rec_field header)|$(rec_field answer)" "a forwarded late answer bound to its question is recorded (CFG-1784)"
}
run_test "a forwarded late answer bound to its question (for_question) is recorded (CFG-1784)" t_bound_forward_records

t_old_inputs_pruned() {
    setup_env; asked 3420 timeout cfg-agent-fleet sid-11 "$ONEQ"
    local d="$HOME/.local/state/fleet-consent/asked-input"
    touch -d '-8 days' "$d/3420.json"; printf '{}' > "$d/notes.txt"; touch -d '-8 days' "$d/notes.txt"
    asked 3421 timeout cfg-agent-fleet sid-11 "$ONEQ"
    [[ ! -e "$d/3420.json" && -e "$d/3421.json" && -e "$d/notes.txt" ]]; r=$?
    echo "    measured: $(ls "$d" | tr '\n' ' ')"
    assert_eq "0" "$r" "a save drops saved inputs older than 7 days (the record's window) and nothing else"
}
run_test "saved inputs older than 7 days are pruned at the next save (review F5)" t_old_inputs_pruned

t_wired_into_afd_ask() {
    assert_file_contains "$REPO_ROOT/global/hooks/afd-ask.sh" "afd_asked_save_input"
}
run_test "afd-ask.sh saves each Telegram question's input" t_wired_into_afd_ask

suite_summary
