#!/usr/bin/env bash
# Tests for global/hooks/parked-format-check.sh (CFG-1430 (e), the owner 2026-12-11: "the parked decisions number (number on
# chat tab button) and list (in Moon menu) must be kept updated … this should be automated or enforced").
#
# The incident: an agent replaced an answered entry under `## Parked decisions` with the free-text bullet
# "- (none open — Q-1430-B8 answered …)"; AFOS's parser counted it as ONE open decision with no ID, which the
# answered-ID filter cannot remove. This PostToolUse hook (matcher Write|Edit|MultiEdit) reads the edited .md file
# and, when it has a `## Parked decisions` section, names every item there that is neither `(none)` nor struck
# through and does not START with a `Q-` stable ID — exit 2 + stderr, the one PostToolUse feedback the fleet has
# measured reaching the model (knowledge/hook-behavior.md). Payloads have the shape Claude Code 2.1.280 sends to a
# PostToolUse hook for Edit / Write / MultiEdit. Temp HOME only; nothing live is read or written.
source "$(dirname "$0")/test-helpers.sh"
suite_header "parked-format-check.sh (CFG-1430 e): every item under ## Parked decisions starts with its Q- ID"

HOOK="$REPO_ROOT/global/hooks/parked-format-check.sh"
SETTINGS="$REPO_ROOT/setup/config/settings.json"

setup_env() {
    P="$HOME/proj"; mkdir -p "$P/docs"
    F="$P/docs/pending-x.md"
}
# payload <tool> <file> [event] — a PostToolUse payload for Edit / Write / MultiEdit on <file>
payload() {
    local tool="$1" f="$2" ev="${3:-PostToolUse}" ti tr
    case "$tool" in
        Write) ti="{\"file_path\":\"$f\",\"content\":\"x\"}"; tr="{\"type\":\"update\",\"filePath\":\"$f\",\"content\":\"x\",\"structuredPatch\":[]}" ;;
        MultiEdit) ti="{\"file_path\":\"$f\",\"edits\":[{\"old_string\":\"a\",\"new_string\":\"b\"}]}"; tr="{\"filePath\":\"$f\",\"edits\":[{\"old_string\":\"a\",\"new_string\":\"b\"}],\"originalFileContents\":\"a\",\"structuredPatch\":[],\"userModified\":false}" ;;
        *) ti="{\"file_path\":\"$f\",\"old_string\":\"a\",\"new_string\":\"b\",\"replace_all\":false}"; tr="{\"filePath\":\"$f\",\"oldString\":\"a\",\"newString\":\"b\",\"originalFile\":\"a\",\"structuredPatch\":[],\"userModified\":false,\"replaceAll\":false}" ;;
    esac
    printf '{"session_id":"s-1","transcript_path":"%s/t.jsonl","cwd":"%s","permission_mode":"default","hook_event_name":"%s","tool_name":"%s","tool_input":%s,"tool_response":%s,"tool_use_id":"toolu_01","duration_ms":12}' \
        "$HOME" "$P" "$ev" "$tool" "$ti" "$tr"
}
check() { # check <payload> — RC, OUT (stdout), ERR (stderr)
    RC=0; OUT=$(printf '%s' "$1" | bash "$HOOK" 2>"$TEST_TMPDIR/err") || RC=$?; ERR=$(cat "$TEST_TMPDIR/err")
}

INCIDENT=$'# Handover\n\n## Parked decisions (open only — answered ones are removed at once, CFG-1430)\nEvery question must be self-contained.\n- (none open — Q-1430-B8 answered 2026-12-11 11:3x "Keep: first session only")\n\n## 0l. ROUND 6 STATE\n- LIVE + pushed\n'
test_the_incident_line_is_named() {
    setup_env
    printf '%s' "$INCIDENT" > "$F"
    check "$(payload Edit "$F")"
    assert_eq "2" "$RC" "an item that is neither (none) nor struck and does not start with Q- → exit 2 (err: $ERR)"
    assert_eq "" "$OUT" "nothing on stdout (out: $OUT)"
    assert_contains "$ERR" "PARKED_FORMAT" "the line is labelled"
    assert_contains "$ERR" "docs/pending-x.md" "names the file"
    assert_contains "$ERR" "line 5: - (none open — Q-1430-B8 answered" "names the line by number and text (err: $ERR)"
    assert_contains "$ERR" "starts with its stable ID" "states the rule"
    assert_contains "$ERR" "settled by parked-answer-record.sh" "and that an answered one is settled by the recorder"
    assert_contains "$ERR" "do not annotate" "— not annotated"
    assert_contains "$ERR" "(none)" "and what an empty section holds"
    assert_not_contains "$ERR" "line 4:" "a plain text line under the heading is not an item (err: $ERR)"
    assert_not_contains "$ERR" "LIVE + pushed" "a bullet outside the section is not checked"
}
run_test "1: the incident line — a free-text 'none' bullet — is named with its line number; exit 2" test_the_incident_line_is_named

GOOD=$'# Handover\n\n## Parked decisions (ask one by one)\nEvery question is self-contained.\n- Q-PROJ-1: ship it? yes (recommended), no\n  options: yes, no\n  - a nested sub-bullet of the item\n- **Q-PROJ-2** — which colour? red, blue\n- `Q-PROJ-3`: in backticks\n- ~~Q-PROJ-4: answered~~ answered 2026-12-11 12:00: yes\n- ~~**Q-PROJ-5** — struck bold~~\n### Q-PROJ-6: a sub-heading item?\nIts body text.\n### ~~Q-PROJ-7: a struck sub-heading~~ answered 2026-12-11 12:01: no\n- Q-1430-RULE: an item whose ID carries no project\n\n## Next\n- not an item of the section\n'
test_a_well_formed_section_passes() {
    setup_env
    printf '%s' "$GOOD" > "$F"
    check "$(payload Edit "$F")"
    assert_eq "0" "$RC" "IDs (plain, bold, backticked, sub-heading), struck items and indented continuation lines pass (err: $ERR)"
    assert_eq "" "$ERR$OUT" "silently (err: $ERR, out: $OUT)"
    printf '# H\n\n## Parked decisions\n- (none)\n' > "$F"; check "$(payload Edit "$F")"
    assert_eq "0" "$RC" "'- (none)' is the empty section (err: $ERR)"
    printf '# H\n\n## Parked decisions\n- none\n\n## X\n' > "$F"; check "$(payload Edit "$F")"
    assert_eq "0" "$RC" "'- none' too (err: $ERR)"
    printf '# H\n\n## Parked decisions\n\n## X\n- free\n' > "$F"; check "$(payload Edit "$F")"
    assert_eq "0" "$RC" "an empty section passes (err: $ERR)"
}
run_test "2: a well-formed section passes silently — IDs in any decoration, struck items, (none), continuation lines" test_a_well_formed_section_passes

test_every_bad_item_is_named() {
    setup_env
    printf '# H\n\n## Parked decisions\n- **ANSWERED 2026-12-10 13:00 (the owner "restart now"): restarted** — brain deployed\n  **Q-VOICE-1** (Q-VOICE-RESTART-13): restart the voice assistant?\n- Q-PROJ-2: fine\n### Options\n- yes (recommended)\n- no\n- answered: keep\n- ~~Q-PROJ-8~~ ok\n' > "$F"
    check "$(payload Write "$F")"
    assert_eq "2" "$RC" "(err: $ERR)"
    assert_contains "$ERR" "line 4: - **ANSWERED 2026-12-10" "an item whose ID is only in its continuation line (the incident's shape)"
    assert_contains "$ERR" "line 7: ### Options" "a sub-heading item without an ID"
    assert_contains "$ERR" "line 8: - yes (recommended)" "an option written as its own top-level bullet"
    assert_contains "$ERR" "line 9: - no" "another"
    assert_contains "$ERR" "line 10: - answered: keep" "an annotation bullet"
    assert_not_contains "$ERR" "line 5:" "an indented continuation line is not an item"
    assert_not_contains "$ERR" "line 6:" "a good item is not named"
    assert_not_contains "$ERR" "line 11:" "a struck one neither"
    assert_eq "5" "$(grep -c 'line [0-9]*:' <<< "$ERR")" "exactly the 5 bad items are named (got $(grep -c 'line [0-9]*:' <<< "$ERR"))"
    check "$(payload MultiEdit "$F")"
    assert_eq "2" "$RC" "a MultiEdit payload is checked the same way (err: $ERR)"
}
run_test "3: every bad item is named — the incident's ANSWERED shape, option bullets, a sub-heading without ID; Write and MultiEdit too" test_every_bad_item_is_named

# Q-1430-C2, the owner 2026-12-11: "why would longer IDs lead to answers not being recorded??? Sounds like 90ies technology...." — no
# length rule here (the header's "max 12 chars" is only a description in claude.exe 2.1.280, no .max()); an ID of any length is
# fine, and parked-header-check.sh (PreToolUse) makes the header carry the whole ID when the question names it.
test_an_id_of_any_length_passes() {
    setup_env
    printf '# H\n\n## Parked decisions\n- Q-1242-CARENUM: fourteen characters\n- Q-CFG-PXLIVE: twelve\n- **Q-COMPETITOR-RADAR-3** — bold, twenty\n- Q-PORTFOLIO-HOME-AND-PRIORITY-2: thirty-one\n' > "$F"
    check "$(payload Edit "$F")"
    assert_eq "0" "$RC" "IDs of 14, 12, 20 and 31 characters all pass (err: $ERR)"
    assert_eq "" "$ERR$OUT" "silently (err: $ERR, out: $OUT)"
    assert_eq "0" "$(grep -cE 'MAX_ID|12 characters|at most 12' "$HOOK")" "the hook carries no 12-character rule (got $(grep -cE 'MAX_ID|12 characters|at most 12' "$HOOK") lines of it)"
}
run_test "3b: an ID of any length passes — no 12-character rule (the owner, Q-1430-C2)" test_an_id_of_any_length_passes

test_nothing_to_check_is_silent() {
    setup_env
    printf '# H\n\n## Open points\n- free text\n' > "$F"; check "$(payload Edit "$F")"
    assert_eq "0" "$RC" "a file without the section (err: $ERR)"
    printf '%s' "$INCIDENT" > "$P/notes.sh"; check "$(payload Edit "$P/notes.sh")"
    assert_eq "0" "$RC" "a file that is not .md (err: $ERR)"
    check "$(payload Edit "$P/docs/missing.md")"
    assert_eq "0" "$RC" "a missing file (err: $ERR)"
    printf '%s' "$INCIDENT" > "$F"
    check "$(payload Edit "$F" PreToolUse)"
    assert_eq "0" "$RC" "PreToolUse: the edit has not happened yet (err: $ERR)"
    check "$(printf '{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"cat %s"},"tool_response":{"stdout":"x"}}' "$F")"
    assert_eq "0" "$RC" "another tool (err: $ERR)"
    check "$(printf '{"hook_event_name":"PostToolUse","tool_name":"Read","tool_input":{"file_path":"%s"}}' "$F")"
    assert_eq "0" "$RC" "Read (err: $ERR)"
    check "not json"
    assert_eq "0" "$RC" "garbage input never fails the turn (err: $ERR)"
    check ""
    assert_eq "0" "$RC" "empty input (err: $ERR)"
    head -c 2100000 /dev/zero | tr '\0' 'x' > "$F"; printf '\n## Parked decisions\n- bad\n' >> "$F"; check "$(payload Edit "$F")"
    assert_eq "0" "$RC" "a file over 2 MB is not parsed (size $(stat -c %s "$F"); err: $ERR)"
}
run_test "4: silent when there is nothing to check — no section, not .md, missing file, PreToolUse, other tools, garbage, oversize" test_nothing_to_check_is_silent

test_through_safe_run_and_registered() {
    setup_env
    mkdir -p "$HOME/.claude/hooks"
    cp "$REPO_ROOT/global/hooks/safe-run.sh" "$HOOK" "$REPO_ROOT/global/hooks/lib-portable.sh" "$HOME/.claude/hooks/"
    printf '%s' "$INCIDENT" > "$F"
    RC=0; OUT=$(printf '%s' "$(payload Edit "$F")" | bash "$HOME/.claude/hooks/safe-run.sh" parked-format-check.sh 2>"$TEST_TMPDIR/err") || RC=$?; ERR=$(cat "$TEST_TMPDIR/err")
    assert_eq "2" "$RC" "safe-run.sh passes the exit 2 through (err: $ERR)"
    assert_contains "$ERR" "line 5:" "with the stderr"
    assert_not_contains "$OUT$ERR" "HOOK FAILED" "not as a crash"
    local reg
    reg=$(python3 -I - "$SETTINGS" <<'PY' 2>/dev/null
import json, re, sys
d = json.load(open(sys.argv[1]))
hit = set()
for g in (d.get("hooks") or {}).get("PostToolUse") or []:
    m = g.get("matcher") or ""
    for h in g.get("hooks") or []:
        if not re.search(r"safe-run\.sh\s+parked-format-check\.sh", h.get("command") or ""):
            continue
        for t in ("Write", "Edit", "MultiEdit"):
            try:
                if m in ("", "*") or t in m.split("|") or re.fullmatch(m, t):
                    hit.add(t)
            except re.error:
                pass
print(" ".join(sorted(hit)))
PY
)
    assert_eq "Edit MultiEdit Write" "$reg" "settings.json registers it on PostToolUse for Write, Edit and MultiEdit via safe-run.sh (got: $reg)"
    assert_eq "0" "$(grep -cE 'python3 -c|_python3 -c' "$HOOK" 2>/dev/null)" "every inline python call is isolated (-I)"
    assert_eq "1" "$(grep -cE '_python3 -I' "$HOOK" 2>/dev/null)" "with _python3 -I"
}
run_test "5: the exit 2 survives safe-run.sh; registered on PostToolUse Write|Edit|MultiEdit; inline python isolated" test_through_safe_run_and_registered

suite_summary
