#!/usr/bin/env bash
# Tests for global/hooks/parked-answer-record.sh (CFG-1430) and the record it leaves for lib-parked.sh and AFOS.
#
# The owner 2026-12-10: AFOS showed a project with 6 parked decisions the owner had all answered earlier in AFOS — an
# answered parked decision never left the handover's `## Parked decisions`, so AFOS's count and the next DND_END
# re-ask ran on stale entries. This PostToolUse hook (matcher AskUserQuestion) is the one place every answer passes
# — the built-in box, the AFOS card, a console line and the Telegram relay all end as the tool's own result — and it
# records the answer against each parked decision's stable ID (`Q-<PROJECT>-<n>`) named in the question's header or
# text, when that ID is listed under `## Parked decisions` in the project's handover files. Record:
# $LOOP_STATE_DIR/parked-answered/<ID> = "<epoch> <project>" + the answer. Readers: lib-parked.sh (the open IDs a
# DND_END / USER_BACK line asks for) and AFOS nightcare.answered_ids (the badge counts only open ones).
#
# Payloads have the shape Claude Code 2.1.280 sends to a PostToolUse hook (test-artifact-consent-record.sh):
# tool_response = {questions, answers, annotations, optional afkTimeoutMs / followUp}. Temp HOME only.
source "$(dirname "$0")/test-helpers.sh"
suite_header "parked-answer-record.sh (CFG-1430): an answered parked decision is recorded against its ID"

REC="$REPO_ROOT/global/hooks/parked-answer-record.sh"
SETTINGS="$REPO_ROOT/setup/config/settings.json"

setup_env() {
    export LOOP_STATE_DIR="$HOME/.afd-loop.d"
    P="$HOME/proj"; mkdir -p "$P/docs"
    printf '# Handover\n\n## Parked decisions\n- Q-PROJ-1: ship it? yes (recommended), no\n- **Q-PROJ-2** — which colour? red, blue\n\n## Next\n- Q-PROJ-9: not parked\n' > "$P/docs/pending-x.md"
    REC_D="$LOOP_STATE_DIR/parked-answered"
}
# payload <questions-json> <answers-json> [extra-response-json] [event] [tool] [cwd]
payload() {
    local extra="${3:-}" ev="${4:-PostToolUse}" tool="${5:-AskUserQuestion}" cwd="${6-$P}" cwdf=""
    [[ -n "$cwd" ]] && cwdf="\"cwd\":\"$cwd\","
    printf '{"session_id":"s-1","transcript_path":"%s/t.jsonl",%s"permission_mode":"default","hook_event_name":"%s","tool_name":"%s","tool_input":{"questions":%s,"answers":%s},"tool_response":{"questions":%s,"answers":%s,"annotations":{}%s},"tool_use_id":"toolu_01","duration_ms":4211}' \
        "$HOME" "$cwdf" "$ev" "$tool" "$1" "$2" "$1" "$2" "$extra"
}
record() { OUT=$(printf '%s' "$1" | bash "$REC" 2>/dev/null); RC=$?; }
Q1='{"question":"Ship it?","header":"Q-PROJ-1","options":[{"label":"Yes","description":"x"},{"label":"No","description":"y"}],"multiSelect":false}'
Q2='{"question":"Q-PROJ-2: which colour?","header":"Colour","options":[{"label":"Red","description":"r"},{"label":"Blue","description":"b"}],"multiSelect":true}'
Q2H='{"question":"Which colour?","header":"Q-PROJ-2","options":[{"label":"Red","description":"r"},{"label":"Blue","description":"b"}],"multiSelect":true}'
Q9='{"question":"Merge now?","header":"Q-PROJ-9","options":[{"label":"Yes","description":"x"},{"label":"No","description":"y"}],"multiSelect":false}'

# the owner 2026-12-11 (Q-1430-B3): the parked ID goes in AskUserQuestion's required `header` field and the recorder reads ONLY
# that field — "why do you recommend another wasteful way to solve a flaky idea when there is a clean solution?" An ID in
# the question text records nothing.
test_records_the_answer_against_the_id_in_the_header_only() {
    setup_env
    record "$(payload "[$Q1]" '{"Ship it?":"Yes"}')"
    assert_eq "0" "$RC" "the hook never fails the turn"
    assert_file_exists "$REC_D/Q-PROJ-1" "the ID in the header is recorded (out: $OUT)"
    assert_eq "proj" "$(head -1 "$REC_D/Q-PROJ-1" | cut -d' ' -f2)" "with the project (the cwd's basename)"
    assert_eq "1" "$(( $(head -1 "$REC_D/Q-PROJ-1" | cut -d' ' -f1) >= $(date +%s) - 5 ))" "and the moment"
    assert_eq "Yes" "$(sed -n 2p "$REC_D/Q-PROJ-1")" "and the answer"
    assert_contains "$OUT" "Q-PROJ-1" "the session is told the parked decision is recorded as answered (out: $OUT)"
    assert_contains "$OUT" "Parked decisions" "and that the section is settled for it"
    assert_contains "$OUT" '"hookEventName": "PostToolUse"' "in the PostToolUse hookSpecificOutput form"
    record "$(payload "[$Q2,$Q9]" '{"Q-PROJ-2: which colour?":"Red, Blue","Merge now?":"Yes"}')"
    assert_file_not_exists "$REC_D/Q-PROJ-2" "an ID only in the question TEXT records nothing: the header is the ID (out: $OUT)"
    assert_file_not_exists "$REC_D/Q-PROJ-9" "an ID in the header that is not under ## Parked decisions is not a parked decision"
    record "$(payload "[$Q2H]" '{"Which colour?":"Red, Blue"}')"
    assert_eq "Red, Blue" "$(sed -n 2p "$REC_D/Q-PROJ-2" 2>/dev/null)" "the same ID in the header: recorded, a multiSelect answer as returned (out: $OUT)"
}
run_test "1: the answer is recorded against the parked ID in the HEADER only; an ID in the text or one not parked records nothing" test_records_the_answer_against_the_id_in_the_header_only

test_no_record_without_a_real_answer() {
    setup_env
    record "$(payload "[$Q1]" '{"Ship it?":"Yes"}' ',"afkTimeoutMs":2700000')"
    assert_file_not_exists "$REC_D/Q-PROJ-1" "a question auto-resolved while the user was away is no answer"
    record "$(payload "[$Q1]" '{"Ship it?":"Yes"}' ',"followUp":"more"')"
    assert_file_not_exists "$REC_D/Q-PROJ-1" "a request for another round is no answer"
    record "$(payload "[$Q1]" '{}')"
    assert_file_not_exists "$REC_D/Q-PROJ-1" "a question without an answer records nothing"
    record "$(payload "[$Q1]" '{"Ship it?":"Yes"}' '' PreToolUse)"
    assert_file_not_exists "$REC_D/Q-PROJ-1" "a PreToolUse payload records nothing"
    record "$(payload "[$Q1]" '{"Ship it?":"Yes"}' '' PostToolUse Bash)"
    assert_file_not_exists "$REC_D/Q-PROJ-1" "another tool records nothing"
    record "$(payload "[$Q1]" '{"Ship it?":"Yes"}' '' PostToolUse AskUserQuestion '')"
    assert_file_not_exists "$REC_D/Q-PROJ-1" "no cwd: no handover to check, nothing recorded"
    record '{"hook_event_name":"PostToolUse","tool_name":"AskUserQuestion","tool_response":"User declined to answer questions","cwd":"'"$P"'"}'
    assert_eq "0" "$RC" "a string tool_response (declined) is tolerated"
    assert_file_not_exists "$REC_D/Q-PROJ-1" "and records nothing"
    record "not json at all"
    assert_eq "0" "$RC" "garbage input never fails the turn"
}
run_test "2: no record without the user's real answer to a parked decision; the hook never fails" test_no_record_without_a_real_answer

test_settled_files_and_pruning() {
    setup_env
    printf '<!-- Action: reference -->\n# old\n\n## Parked decisions\n- Q-PROJ-5: settled long ago\n' > "$P/docs/pending-old.md"
    Q5='{"question":"Q-PROJ-5: still?","header":"H","options":[{"label":"A","description":"a"},{"label":"B","description":"b"}],"multiSelect":false}'
    record "$(payload "[$Q5]" '{"Q-PROJ-5: still?":"A"}')"
    assert_file_not_exists "$REC_D/Q-PROJ-5" "an ID listed only in a settled (reference) file is not parked"
    mkdir -p "$REC_D"
    printf '1 proj\nold\n' > "$REC_D/Q-OLD-1"; touch -d '100 days ago' "$REC_D/Q-OLD-1"
    printf '%s proj\nyoung\n' "$(date +%s)" > "$REC_D/Q-YOUNG-1"
    record "$(payload "[$Q1]" '{"Ship it?":"Yes"}')"
    assert_file_exists "$REC_D/Q-PROJ-1" "recorded"
    assert_file_not_exists "$REC_D/Q-OLD-1" "a record older than 90 days is pruned when a new one is written"
    assert_file_exists "$REC_D/Q-YOUNG-1" "a young one stays"
}
run_test "3: a settled file's IDs are not parked; records older than 90 days are pruned at write time" test_settled_files_and_pruning

test_registered_and_isolated() {
    local reg
    reg=$(python3 -I - "$SETTINGS" <<'PY' 2>/dev/null
import json, re, sys
d = json.load(open(sys.argv[1]))
ok = False
for g in (d.get("hooks") or {}).get("PostToolUse") or []:
    m = g.get("matcher") or ""
    try:
        hit = m in ("", "*") or "AskUserQuestion" in m.split("|") or re.fullmatch(m, "AskUserQuestion") is not None
    except re.error:
        hit = False
    for h in g.get("hooks") or []:
        if hit and re.search(r"safe-run\.sh\s+parked-answer-record\.sh", h.get("command") or ""):
            ok = True
print("yes" if ok else "no")
PY
)
    assert_eq "yes" "$reg" "settings.json registers it on PostToolUse/AskUserQuestion via safe-run.sh"
    assert_eq "0" "$(grep -cE 'python3 -c|_python3 -c' "$REC" 2>/dev/null)" "every inline python call is isolated (-I)"
    assert_eq "1" "$(grep -cE '_python3 -I' "$REC" 2>/dev/null)" "with _python3 -I"
}
run_test "4: registered where Claude Code calls it; inline python isolated" test_registered_and_isolated

hq() { printf '{"question":"%s","header":"%s","options":[{"label":"A","description":"x"},{"label":"B","description":"y"}],"multiSelect":false}' "$1" "$2"; }
test_id_shapes_and_header_decoration() {
    setup_env
    printf '# H\n\n## Parked decisions\n- Q-1430-RULE: the rule text?\n- Q-1430-RULE2: a sibling\n- Q-1430: the bare one\n- Q-PC-COMPUTE: compute here?\n- Q-alpha-3: lower case\n- Q-CFG-PXLIVE: live\n- Q-LIFE-12: twelve\n' > "$P/docs/pending-x.md"
    record "$(payload "[$(hq 'Should the rule text change? (also touches Q-PC-COMPUTE and Q-alpha-3)' Q-1430-RULE)]" '{"Should the rule text change? (also touches Q-PC-COMPUTE and Q-alpha-3)":"Yes"}')"
    assert_file_exists "$REC_D/Q-1430-RULE" "the whole header token Q-1430-RULE is recorded (out: $OUT)"
    assert_file_not_exists "$REC_D/Q-1430" "not its prefix Q-1430"
    assert_file_not_exists "$REC_D/Q-1430-RULE2" "nor its longer sibling Q-1430-RULE2"
    assert_file_not_exists "$REC_D/Q-PC-COMPUTE" "IDs mentioned in the TEXT record nothing"
    assert_file_not_exists "$REC_D/Q-alpha-3" "(either of them)"
    record "$(payload "[$(hq 'Compute here?' Q-PC-COMPUTE),$(hq 'Lower case?' Q-alpha-3)]" '{"Compute here?":"A","Lower case?":"B"}')"
    assert_file_exists "$REC_D/Q-PC-COMPUTE" "an ID without a number is an ID (out: $OUT)"
    assert_file_exists "$REC_D/Q-alpha-3" "a lower-case project is kept as written"
    assert_file_not_exists "$REC_D/Q-ALPHA-3" "never upper-cased"
    record "$(payload "[$(hq 'The bare one?' Q-1430)]" '{"The bare one?":"A"}')"
    assert_file_exists "$REC_D/Q-1430" "Q-1430 asked as Q-1430 is recorded as Q-1430 (out: $OUT)"
    assert_eq "A" "$(sed -n 2p "$REC_D/Q-1430")" "with its own answer"
    assert_eq "Yes" "$(sed -n 2p "$REC_D/Q-1430-RULE")" "Q-1430-RULE's record untouched"
    # the header may carry decoration around the ID — spaces, backticks, bold, a trailing colon or question mark — nothing else
    record "$(payload "[$(hq 'Live?' ' `Q-CFG-PXLIVE` '),$(hq 'Twelve?' '**Q-LIFE-12**:')]" '{"Live?":"A","Twelve?":"B"}')"
    assert_file_exists "$REC_D/Q-CFG-PXLIVE" "spaces and backticks around the ID are tolerated (out: $OUT)"
    assert_file_exists "$REC_D/Q-LIFE-12" "bold and a trailing colon too"
    rm -f "$REC_D/Q-LIFE-12"
    record "$(payload "[$(hq 'Twelve again?' 'Q-LIFE-12 twelve'),$(hq 'Rule?' 'Rule Q-1430-RULE')]" '{"Twelve again?":"A","Rule?":"B"}')"
    assert_file_not_exists "$REC_D/Q-LIFE-12" "a header with words beside the ID is not the ID (out: $OUT)"
    assert_eq "Yes" "$(sed -n 2p "$REC_D/Q-1430-RULE")" "nor a label that merely contains one"
    record "$(payload "[$(hq 'FAQ?' FAQ-CFG-PXLIVE)]" '{"FAQ?":"A"}')"
    assert_eq "A" "$(sed -n 2p "$REC_D/Q-CFG-PXLIVE")" "an ID inside another word is not a token (record untouched)"
}
run_test "5: header tokens — Q-1430-RULE vs Q-1430-RULE2 vs Q-1430; case kept; decoration around the ID tolerated, words beside it not" test_id_shapes_and_header_decoration

test_header_taken_from_tool_input_when_the_response_lacks_it() {
    setup_env
    # tool_response.questions without the header (a future shape) — tool_input.questions still has it
    local j='{"session_id":"s-1","cwd":"'"$P"'","hook_event_name":"PostToolUse","tool_name":"AskUserQuestion","tool_input":{"questions":['"$Q1"']},"tool_response":{"questions":[{"question":"Ship it?","options":[{"label":"Yes","description":"x"},{"label":"No","description":"y"}],"multiSelect":false}],"answers":{"Ship it?":"No"},"annotations":{}},"tool_use_id":"toolu_02"}'
    record "$j"
    assert_eq "No" "$(sed -n 2p "$REC_D/Q-PROJ-1" 2>/dev/null)" "the header is read from tool_input when tool_response has none (out: $OUT)"
}
run_test "5b: the header comes from tool_input.questions when tool_response.questions carries none" test_header_taken_from_tool_input_when_the_response_lacks_it

# CFG-1430 (d), the owner 2026-12-11: "the parked decisions number … and list … must be kept updated … this should be automated or
# enforced". Removing an answered entry was the agent's manual edit and it kept failing (an answered one stayed counted;
# today a free-text "(none open — Q-… answered …)" bullet counted as one open decision without an ID). Now the recorder
# itself settles the entry the moment the answer is recorded: in every handover file of the project that lists the ID as
# an item under ## Parked decisions, that item's line becomes `~~<item>~~ answered <date> <time>: <answer>` — struck through,
# which lib-parked.sh and AFOS nightcare.py already read as settled — and nothing else in the file changes.
HANDOVER=$'# Handover\r\n\r\n## Parked decisions\r\n- Q-PROJ-1: ship it? yes (recommended), no\r\n  options: yes, no\r\n- **Q-PROJ-2** — which colour? red, blue\r\n### Q-PROJ-3: a sub-heading item?\r\nBody of the sub-heading.\r\n- Q-PROJ-4: stays open\r\n\r\n## Next\r\n- Q-PROJ-9: not parked\r\n'
test_recorder_settles_the_answered_entry() {
    setup_env
    printf '%s' "$HANDOVER" > "$P/docs/pending-x.md"
    printf '# Context\n\n## Parked decisions\n- Q-PROJ-1: ship it? (also here)\n- Q-PROJ-4: stays open\n' > "$P/session-context.md"
    mkdir -p "$HOME/other/docs"; printf '# Other\n\n## Parked decisions\n- Q-PROJ-1: another project, same ID\n' > "$HOME/other/docs/pending-o.md"
    local before_other; before_other=$(cat "$HOME/other/docs/pending-o.md")
    record "$(payload "[$Q1]" '{"Ship it?":"Yes"}')"
    assert_eq "0" "$RC" "the hook never fails the turn"
    assert_file_exists "$REC_D/Q-PROJ-1" "the answer is recorded (out: $OUT)"
    local l4; l4=$(sed -n 4p "$P/docs/pending-x.md" | tr -d '\r')
    assert_eq "- ~~Q-PROJ-1" "${l4:0:12}" "the answered item is struck through in place (line 4: $l4)"
    assert_contains "$l4" "~~Q-PROJ-1: ship it? yes (recommended), no~~ answered $(date +%Y-%m-%d) " "the whole item text inside the strike, then the date"
    assert_contains "$l4" ": Yes" "and the answer (line 4: $l4)"
    assert_eq "12" "$(grep -c $'\r$' "$P/docs/pending-x.md")" "CRLF files keep their line endings on every line — got $(grep -c $'\r$' "$P/docs/pending-x.md") of 12 CRLF lines"
    assert_eq "12" "$(wc -l < "$P/docs/pending-x.md")" "no line added or removed"
    assert_eq "  options: yes, no" "$(sed -n 5p "$P/docs/pending-x.md" | tr -d '\r')" "the item's indented continuation line is untouched"
    assert_eq "- **Q-PROJ-2** — which colour? red, blue" "$(sed -n 6p "$P/docs/pending-x.md" | tr -d '\r')" "the next item is untouched"
    assert_eq "- Q-PROJ-9: not parked" "$(sed -n 12p "$P/docs/pending-x.md" | tr -d '\r')" "a line outside the section is untouched"
    assert_contains "$(sed -n 4p "$P/session-context.md")" "~~Q-PROJ-1: ship it? (also here)~~ answered" "every file of the project listing the ID is settled (session-context.md: $(sed -n 4p "$P/session-context.md"))"
    assert_eq "- Q-PROJ-4: stays open" "$(sed -n 5p "$P/session-context.md")" "its other item untouched"
    assert_eq "$before_other" "$(cat "$HOME/other/docs/pending-o.md")" "another project's file is never touched"
    assert_contains "$OUT" "settled in docs/pending-x.md, session-context.md" "the session is told where the entry was settled (out: $OUT)"
    assert_not_contains "$OUT" "remove or strike" "and no longer told to edit the section itself"
    # the readers: lib-parked.sh now sees Q-PROJ-1 as settled (struck), the rest open
    local open; open=$(source "$REPO_ROOT/global/hooks/lib-parked.sh"; parked_scan "$P"; echo "$PARKED_OPEN|$PARKED_DONE")
    assert_eq "Q-PROJ-2 Q-PROJ-3 Q-PROJ-4|" "$open" "lib-parked.sh: the struck item is settled, not open and not 'answered but still listed'"
    # a round answering a bold-ID bullet and a sub-heading item together (both IDs as headers)
    local Q3='{"question":"A sub-heading item?","header":"Q-PROJ-3","options":[{"label":"A","description":"a"},{"label":"B","description":"b"}],"multiSelect":false}'
    record "$(payload "[$Q2H,$Q3]" '{"Which colour?":"Red, Blue","A sub-heading item?":"B"}')"
    assert_contains "$(sed -n 6p "$P/docs/pending-x.md")" "- ~~**Q-PROJ-2** — which colour? red, blue~~ answered" "a bold-ID bullet is struck as a whole (line 6: $(sed -n 6p "$P/docs/pending-x.md"))"
    assert_contains "$(sed -n 7p "$P/docs/pending-x.md")" "### ~~Q-PROJ-3: a sub-heading item?~~ answered" "a sub-heading item keeps its hashes and is struck (line 7: $(sed -n 7p "$P/docs/pending-x.md"))"
    assert_contains "$(sed -n 7p "$P/docs/pending-x.md")" ": B" "with its answer"
    assert_eq "Body of the sub-heading." "$(sed -n 8p "$P/docs/pending-x.md" | tr -d '\r')" "the sub-heading's body is untouched"
    open=$(source "$REPO_ROOT/global/hooks/lib-parked.sh"; parked_scan "$P"; echo "$PARKED_OPEN")
    assert_eq "Q-PROJ-4" "$open" "only Q-PROJ-4 is open now"
    # a struck (settled) item is not open: answering its ID again records and changes nothing
    local before; before=$(cat "$P/docs/pending-x.md"); rm -f "$REC_D/Q-PROJ-1"
    record "$(payload "[$Q1]" '{"Ship it?":"No"}')"
    assert_file_not_exists "$REC_D/Q-PROJ-1" "an ID whose only items are struck is not parked any more (out: $OUT)"
    assert_eq "$before" "$(cat "$P/docs/pending-x.md")" "and the file is unchanged"
    # the file's mode survives the atomic rewrite
    chmod 600 "$P/session-context.md"; printf '# Context\n\n## Parked decisions\n- Q-PROJ-4: stays open\n' > "$P/session-context.md"
    local Q4='{"question":"Stays open?","header":"Q-PROJ-4","options":[{"label":"A","description":"a"},{"label":"B","description":"b"}],"multiSelect":false}'
    record "$(payload "[$Q4]" '{"Stays open?":"A"}')"
    assert_eq "600" "$(stat -c %a "$P/session-context.md")" "mode kept (got $(stat -c %a "$P/session-context.md"))"
    assert_contains "$(sed -n 4p "$P/session-context.md")" "~~Q-PROJ-4: stays open~~ answered" "settled (line 4: $(sed -n 4p "$P/session-context.md"))"
}
run_test "6: the recorder settles the answered entry itself — struck through with the answer, in every file of the project, nothing else touched" test_recorder_settles_the_answered_entry

suite_summary
