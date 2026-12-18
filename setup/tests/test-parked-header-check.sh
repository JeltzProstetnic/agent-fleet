#!/usr/bin/env bash
# Tests for global/hooks/parked-header-check.sh (CFG-1430, the owner 2026-12-11, Q-1430-B3 + Q-1430-C2).
#
# parked-answer-record.sh records an answer against the ID in the question's HEADER only (B3: "the clean solution").
# A live transcript (2026-12-11) showed the failure mode: Q-PORTFOLIO-HOME in the question TEXT, header "Home" — that
# answer would never be recorded. The owner on a length limit: "why would longer IDs lead to answers not being recorded???
# Sounds like 90ies technology...." — so instead of a short-ID rule this PreToolUse hook (matcher AskUserQuestion)
# refuses (exit 2 + stderr) a question whose text names an OPEN parked ID of the session's project (exact token, from
# the handover's `## Parked decisions` as lib-parked.sh parked_scan reads it) while its header is not exactly that
# ID: "put <ID> as this question's header". Any ID length. Payloads have the shape Claude Code 2.1.280 sends to a
# PreToolUse hook (test-afd-relay.sh / test-afd-ask-hold.sh fixtures). Temp HOME only; no afd, no network.
source "$(dirname "$0")/test-helpers.sh"
suite_header "parked-header-check.sh (CFG-1430): a question naming an open parked ID carries that ID as its header"

HOOK="$REPO_ROOT/global/hooks/parked-header-check.sh"
SETTINGS="$REPO_ROOT/setup/config/settings.json"

setup_env() {
    export LOOP_STATE_DIR="$HOME/.afd-loop.d"
    P="$HOME/proj"; mkdir -p "$P/docs"
    printf '# Handover\n\n## Parked decisions\n- Q-PORTFOLIO-HOME: where does the dashboard go?\n- **Q-PROJ-2** — which colour?\n- ~~Q-PROJ-3: struck~~ answered 2026-12-11 12:00: yes\n- Q-PROJ-4: four\n\n## Next\n- Q-PROJ-9: not parked\n' > "$P/docs/pending-x.md"
}
q() { printf '{"question":"%s","header":"%s","options":[{"label":"A","description":"a"},{"label":"B","description":"b"}],"multiSelect":false}' "$1" "$2"; }
# payload <questions-json> [event] [tool] [cwd]
payload() {
    local ev="${2:-PreToolUse}" tool="${3:-AskUserQuestion}" cwd="${4-$P}"
    printf '{"session_id":"s-1","transcript_path":"%s/t.jsonl","cwd":"%s","permission_mode":"default","hook_event_name":"%s","tool_name":"%s","tool_input":{"questions":%s},"tool_use_id":"toolu_01"}' "$HOME" "$cwd" "$ev" "$tool" "$1"
}
check() { RC=0; OUT=$(printf '%s' "$1" | bash "$HOOK" 2>"$TEST_TMPDIR/err") || RC=$?; ERR=$(cat "$TEST_TMPDIR/err"); }

test_text_names_an_open_id_but_the_header_is_a_label() {
    setup_env
    check "$(payload "[$(q 'Q-PORTFOLIO-HOME: where does the dashboard go?' Home)]")"
    assert_eq "2" "$RC" "refused (err: $ERR)"
    assert_eq "" "$OUT" "nothing on stdout"
    assert_contains "$ERR" "PARKED_HEADER" "labelled"
    assert_contains "$ERR" "Q-PORTFOLIO-HOME" "names the ID (16 characters: no length rule)"
    assert_contains "$ERR" 'header is "Home"' "and the header it found"
    assert_contains "$ERR" "put Q-PORTFOLIO-HOME as this question's header" "and what to do"
    assert_contains "$ERR" "header only" "and why: the recorder reads the header only"
    check "$(payload "[$(q 'Which colour? (Q-PROJ-2)' Colour)]")"
    assert_eq "2" "$RC" "an ID anywhere in the text, not only at its start (err: $ERR)"
    check "$(payload "[$(q 'Q-PROJ-4: four?' '')]")"
    assert_eq "2" "$RC" "an empty header too (err: $ERR)"
}
run_test "1: the text names an open parked ID, the header is a label → refused, naming the ID and the header to set" test_text_names_an_open_id_but_the_header_is_a_label

test_header_is_the_id_passes() {
    setup_env
    check "$(payload "[$(q 'Q-PORTFOLIO-HOME: where does the dashboard go?' Q-PORTFOLIO-HOME)]")"
    assert_eq "0" "$RC" "header == ID passes (err: $ERR)"
    assert_eq "" "$ERR$OUT" "silently"
    check "$(payload "[$(q 'Where does the dashboard go?' Q-PORTFOLIO-HOME)]")"
    assert_eq "0" "$RC" "the ID only in the header, not in the text: fine (err: $ERR)"
    check "$(payload "[$(q 'Q-PROJ-2: which colour?' ' `Q-PROJ-2` ')]")"
    assert_eq "0" "$RC" "decoration around the ID in the header is tolerated, as the recorder tolerates it (err: $ERR)"
    check "$(payload "[$(q 'Q-PROJ-2: which colour? (Q-PROJ-4 depends on it)' Q-PROJ-2)]")"
    assert_eq "0" "$RC" "a header that IS an open ID passes even when the text names another open one (err: $ERR)"
    check "$(payload "[$(q 'Q-PORTFOLIO-HOME: dashboard?' Q-PORTFOLIO-HOME),$(q 'Q-PROJ-2: colour?' Q-PROJ-2)]")"
    assert_eq "0" "$RC" "two questions, each with its own ID as header (err: $ERR)"
}
run_test "2: the header carrying the ID passes — bare, decorated, with other IDs mentioned in the text" test_header_is_the_id_passes

test_only_open_ids_of_this_project_count() {
    setup_env
    check "$(payload "[$(q 'Q-PROJ-3: struck — still?' Struck)]")"
    assert_eq "0" "$RC" "a struck (settled) ID is not open: no refusal (err: $ERR)"
    check "$(payload "[$(q 'Q-PROJ-9: not parked?' Merge)]")"
    assert_eq "0" "$RC" "an ID outside ## Parked decisions is not parked (err: $ERR)"
    mkdir -p "$LOOP_STATE_DIR/parked-answered"; printf '%s proj\nyes\n' "$(date +%s)" > "$LOOP_STATE_DIR/parked-answered/Q-PROJ-4"
    check "$(payload "[$(q 'Q-PROJ-4: four?' Four)]")"
    assert_eq "0" "$RC" "an answered (recorded) ID is not open (err: $ERR)"
    check "$(payload "[$(q 'Q-PROJ-20: a prefix sibling?' Sib)]")"
    assert_eq "0" "$RC" "Q-PROJ-20 is not Q-PROJ-2: whole tokens only (err: $ERR)"
    check "$(payload "[$(q 'FAQ-PROJ-2: inside another word?' Faq)]")"
    assert_eq "0" "$RC" "an ID inside another word is not a token (err: $ERR)"
    mkdir -p "$HOME/other/docs"; printf '# O\n\n## Parked decisions\n- Q-OTHER-1: theirs\n' > "$HOME/other/docs/pending-o.md"
    check "$(payload "[$(q 'Q-OTHER-1: theirs?' Theirs)]")"
    assert_eq "0" "$RC" "another project's parked ID is not this session's (err: $ERR)"
    check "$(payload "[$(q 'Ship it today?' Ship)]")"
    assert_eq "0" "$RC" "a question naming no ID passes (err: $ERR)"
}
run_test "3: only OPEN parked IDs of this project count — struck, answered, unlisted, prefix, in-word and foreign IDs do not" test_only_open_ids_of_this_project_count

test_one_bad_question_in_a_round_and_the_silent_cases() {
    setup_env
    check "$(payload "[$(q 'Q-PORTFOLIO-HOME: dashboard?' Q-PORTFOLIO-HOME),$(q 'Q-PROJ-2: colour?' Colour)]")"
    assert_eq "2" "$RC" "one bad question refuses the round (err: $ERR)"
    assert_contains "$ERR" "Q-PROJ-2" "naming the bad one"
    assert_not_contains "$ERR" "put Q-PORTFOLIO-HOME" "not the good one"
    check "$(payload "[$(q 'Q-PROJ-2: colour, and Q-PROJ-4 too?' Both)]")"
    assert_eq "2" "$RC" "a question naming two open IDs (err: $ERR)"
    assert_contains "$ERR" "one parked decision" "is told to ask them separately"
    check "$(payload "[$(q 'Q-PROJ-2: colour?' Colour)]" PostToolUse)"
    assert_eq "0" "$RC" "PostToolUse: not this hook's event (err: $ERR)"
    check "$(payload "[$(q 'Q-PROJ-2: colour?' Colour)]" PreToolUse Bash)"
    assert_eq "0" "$RC" "another tool (err: $ERR)"
    check "$(payload "[$(q 'Q-PROJ-2: colour?' Colour)]" PreToolUse AskUserQuestion "$HOME/nowhere")"
    assert_eq "0" "$RC" "a cwd without handovers (err: $ERR)"
    check "not json"
    assert_eq "0" "$RC" "garbage never blocks (err: $ERR)"
    check ""
    assert_eq "0" "$RC" "empty input (err: $ERR)"
    rm -f "$P/docs/pending-x.md"
    check "$(payload "[$(q 'Q-PROJ-2: colour?' Colour)]")"
    assert_eq "0" "$RC" "no parked decisions at all: pure bash, nothing refused (err: $ERR)"
}
run_test "4: one bad question refuses the round; two IDs in one question; silent for other events, tools, no handover, garbage" test_one_bad_question_in_a_round_and_the_silent_cases

test_registered_and_isolated() {
    local reg
    reg=$(python3 -I - "$SETTINGS" <<'PY' 2>/dev/null
import json, re, sys
d = json.load(open(sys.argv[1]))
ok = False
for g in (d.get("hooks") or {}).get("PreToolUse") or []:
    m = g.get("matcher") or ""
    try:
        hit = m in ("", "*") or "AskUserQuestion" in m.split("|") or re.fullmatch(m, "AskUserQuestion") is not None
    except re.error:
        hit = False
    for h in g.get("hooks") or []:
        if hit and re.search(r"safe-run\.sh\s+parked-header-check\.sh", h.get("command") or ""):
            ok = True
print("yes" if ok else "no")
PY
)
    assert_eq "yes" "$reg" "settings.json registers it on PreToolUse/AskUserQuestion via safe-run.sh"
    assert_eq "0" "$(grep -cE 'python3 -c|_python3 -c' "$HOOK" 2>/dev/null)" "every inline python call is isolated (-I)"
    assert_eq "1" "$(grep -cE '_python3 -I' "$HOOK" 2>/dev/null)" "with _python3 -I"
}
run_test "5: registered on PreToolUse AskUserQuestion through safe-run.sh; inline python isolated" test_registered_and_isolated

suite_summary
