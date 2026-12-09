#!/usr/bin/env bash
# Tests for setup/scripts/lib-rs-screen.py — CFG-1023 slice 1: render a Claude Code screen from its script(1) log,
# and read a dialog's options (which one the cursor is on, which boxes are ticked) from it.
#
# Every fixture is a REAL Claude Code 2.1.280 capture (MG Q-1023-CAPTURE / -CAPTURE2, 2026-11-27): `*.raw` is the
# script(1) log at that moment (what remote-session reads on WSL), `*.txt` is `tmux capture-pane -p` of the same
# screen (what tmux and Konsole hand over already rendered). The renderer is right when the raw log renders to the
# tmux screen. Findings: docs/research/cfg1023-dialog-captures-2026-11-27.md.
source "$(dirname "$0")/test-helpers.sh"

LIB="$REPO_ROOT/setup/scripts/lib-rs-screen.py"
FX="$REPO_ROOT/setup/tests/fixtures/cfg1023"

suite_header "lib-rs-screen.py (CFG-1023: screen render + dialog options)"

# The non-empty, right-trimmed lines of a screen, in order.
_lines() { sed 's/[[:space:]]*$//' | grep -v '^$'; }

# _renders_to <raw> <txt> — the last N non-empty rendered lines equal the N non-empty lines of the tmux screen.
_renders_to() {
    local want got n
    want=$(_lines < "$FX/$2")
    n=$(printf '%s\n' "$want" | wc -l)
    got=$(python3 "$LIB" render < "$FX/$1" | _lines | tail -n "$n")
    if [[ "$got" != "$want" ]]; then
        diff <(printf '%s\n' "$want") <(printf '%s\n' "$got") | head -20 >&2
        return 1
    fi
}

t_render_trust()    { _renders_to 01-trust.raw 01-trust.txt; }
t_render_mcp()      { _renders_to 02-mcp.raw 02-mcp.txt; }
t_render_many()     { _renders_to 04-mcp-many.raw 04-mcp-many.txt; }
t_render_imports()  { _renders_to 07-external-imports.raw 07-external-imports.txt; }
run_test "the trust dialog's raw log renders to the tmux screen" t_render_trust
run_test "the MCP-server dialog's raw log renders to the tmux screen" t_render_mcp
run_test "the MCP checklist's raw log renders to the tmux screen" t_render_many
run_test "the external-imports dialog's raw log renders to the tmux screen" t_render_imports

t_render_passes_plain_text() {
    local got
    got=$(python3 "$LIB" render < "$FX/02-mcp.txt" | _lines)
    assert_eq "$(_lines < "$FX/02-mcp.txt")" "$got" "already-rendered text (tmux, Konsole) passes through unchanged"
}
run_test "plain rendered text passes through the renderer unchanged" t_render_passes_plain_text

t_render_tail_of_log() {
    # rs_screen_text hands over only the log's tail on WSL; a tail that starts mid-stream still renders the dialog.
    local got
    got=$(tail -c 1500 "$FX/04-mcp-many.raw" | python3 "$LIB" options)
    assert_contains "$got" "kind=checklist" "a 1500-byte tail still yields the checklist"
}
run_test "a log tail that starts mid-stream still yields the dialog" t_render_tail_of_log

# options: line 1 `kind=<single|checklist> n=<count> cursor=<1-based option, or 'action' for the confirm line>`,
# then one line per option: `<n>\t<1 if the cursor is on it else 0>\t<1 ticked|0 unticked|- no box>\t<text>`.
t_options_trust() {
    local got; got=$(python3 "$LIB" options < "$FX/01-trust.raw")
    assert_eq "kind=single n=2 cursor=1" "$(sed -n 1p <<<"$got")" "header" || return 1
    assert_eq $'1\t1\t-\tNo, exit' "$(sed -n 2p <<<"$got")" "option 1, cursor on it" || return 1
    assert_eq $'2\t0\t-\tYes, I trust this folder' "$(sed -n 3p <<<"$got")" "option 2"
}
run_test "trust dialog: two options, cursor on 'No, exit'" t_options_trust

t_options_mcp() {
    local got; got=$(python3 "$LIB" options < "$FX/02-mcp.raw")
    assert_eq "kind=single n=3 cursor=3" "$(sed -n 1p <<<"$got")" "header: the default is the LAST option" || return 1
    assert_eq $'2\t0\t-\tUse this and all future MCP servers in this project' "$(sed -n 3p <<<"$got")" "option 2" || return 1
    assert_eq $'3\t1\t-\tContinue without using this MCP server' "$(sed -n 4p <<<"$got")" "option 3, cursor on it"
}
run_test "MCP-server dialog: three options, cursor on the last ('Continue without')" t_options_mcp

t_options_checklist() {
    local got; got=$(python3 "$LIB" options < "$FX/04-mcp-many.raw")
    assert_eq "kind=checklist n=3 cursor=1" "$(sed -n 1p <<<"$got")" "header" || return 1
    assert_eq $'1\t1\t1\tdummy-a' "$(sed -n 2p <<<"$got")" "item 1 ticked, cursor on it" || return 1
    assert_eq $'3\t0\t1\tdummy-c' "$(sed -n 4p <<<"$got")" "item 3 ticked"
}
run_test "MCP checklist: three items, all ticked, cursor on the first" t_options_checklist

t_options_checklist_glyph_in_name() {
    # Review finding 4: a server named with `❯` (a third party's .mcp.json) was a second cursor. Only the marker in
    # front of the box is the cursor; only a line STARTING with it is the action line. Synthetic from 04.
    local got
    got=$(sed 's/dummy-b$/dummy❯b/; s/dummy-c$/❯dummy-c/' "$FX/04-mcp-many.txt" | python3 "$LIB" options)
    assert_eq "kind=checklist n=3 cursor=1" "$(sed -n 1p <<<"$got")" "the cursor stays on item 1" || return 1
    assert_eq $'2\t0\t1\tdummy❯b' "$(sed -n 3p <<<"$got")" "a ❯ inside a name is text, not the cursor" || return 1
    assert_eq $'3\t0\t1\t❯dummy-c' "$(sed -n 4p <<<"$got")" "nor at its start, behind the box"
}
run_test "MCP checklist: a ❯ in a server's name is not the cursor" t_options_checklist_glyph_in_name

t_options_checklist_after_space() {
    local got; got=$(python3 "$LIB" options < "$FX/05-mcp-many-moved-unticked.txt")
    assert_eq "kind=checklist n=3 cursor=2" "$(sed -n 1p <<<"$got")" "cursor moved to item 2" || return 1
    assert_eq $'2\t1\t0\tdummy-b' "$(sed -n 3p <<<"$got")" "item 2 unticked by Space"
}
run_test "MCP checklist after Down + Space: cursor on item 2, item 2 unticked" t_options_checklist_after_space

t_options_checklist_on_action() {
    local got; got=$(python3 "$LIB" options < "$FX/06-mcp-many-on-enable.txt")
    assert_eq "kind=checklist n=3 cursor=action" "$(sed -n 1p <<<"$got")" "cursor on 'Enable selected'"
}
run_test "MCP checklist with the cursor on 'Enable selected'" t_options_checklist_on_action

t_options_imports() {
    local got; got=$(python3 "$LIB" options < "$FX/07-external-imports.raw")
    assert_eq "kind=single n=2 cursor=1" "$(sed -n 1p <<<"$got")" "header" || return 1
    assert_eq $'1\t1\t-\tNo, disable external imports' "$(sed -n 2p <<<"$got")" "the default is 'No'"
}
run_test "external-imports dialog: cursor on 'No, disable external imports'" t_options_imports

t_options_none_at_prompt() {
    local rc=0
    printf 'Claude Code v2.1.280\n❯ \n  ? for shortcuts\n' | python3 "$LIB" options >/dev/null 2>&1 || rc=$?
    assert_eq "1" "$rc" "no dialog on screen → exit 1"
}
run_test "a prompt screen has no dialog options (exit 1)" t_options_none_at_prompt

# ── AskUserQuestion (slice 2, fixtures 08–15, captured with AFK off 2026-11-27) ──────────────────────────────────
# The layout differs from the approval dialogs: a tab row `←  ☐ Single  ☐ Multi  ✔ Submit  →`, the question,
# NUMBERED options each followed by an indented description line, `Type something` (the automatic Other), a rule,
# `Chat about this`; multiSelect items carry `[ ]`/`[✔]` and end with a `Submit` line; the review page has no guide.
# Slice 1 read 08 as `kind=single n=1` — a wrong answer. The option number printed is the one on screen.

t_render_ask() { _renders_to 08-ask-single.raw 08-ask-single.txt && _renders_to 09-ask-multi.raw 09-ask-multi.txt; }
run_test "the AskUserQuestion raw logs render to the tmux screen" t_render_ask

t_options_ask_single() {
    local got; got=$(python3 "$LIB" options < "$FX/08-ask-single.raw")
    assert_eq "kind=ask-single n=5 cursor=1" "$(sed -n 1p <<<"$got")" "header: description lines are not options" || return 1
    assert_eq $'1\t1\t-\tAlpha' "$(sed -n 2p <<<"$got")" "option 1, cursor on it" || return 1
    assert_eq $'2\t0\t-\tBeta' "$(sed -n 3p <<<"$got")" "option 2" || return 1
    assert_eq $'4\t0\t-\tType something.' "$(sed -n 5p <<<"$got")" "option 4 is the automatic Other" || return 1
    assert_eq $'5\t0\t-\tChat about this' "$(sed -n 6p <<<"$got")" "option 5 below the rule"
}
run_test "AskUserQuestion single-select: five numbered options, cursor on 1" t_options_ask_single

t_options_ask_multi() {
    local got; got=$(python3 "$LIB" options < "$FX/09-ask-multi.raw")
    assert_eq "kind=ask-multi n=5 cursor=1" "$(sed -n 1p <<<"$got")" "header" || return 1
    assert_eq $'1\t1\t0\tRed' "$(sed -n 2p <<<"$got")" "boxes start unticked" || return 1
    assert_eq $'4\t0\t0\tType something' "$(sed -n 5p <<<"$got")" "Other has a box" || return 1
    assert_eq $'5\t0\t-\tChat about this' "$(sed -n 6p <<<"$got")" "Chat about this has none"
}
run_test "AskUserQuestion multiSelect: four boxes unticked plus 'Chat about this'" t_options_ask_multi

t_options_ask_multi_ticked() {
    local got; got=$(python3 "$LIB" options < "$FX/10-ask-multi-1-3.txt")
    assert_eq $'1\t1\t1\tRed' "$(sed -n 2p <<<"$got")" "1 ticked" || return 1
    assert_eq $'2\t0\t0\tGreen' "$(sed -n 3p <<<"$got")" "2 not" || return 1
    assert_eq $'3\t0\t1\tBlue' "$(sed -n 4p <<<"$got")" "3 ticked"
}
run_test "AskUserQuestion multiSelect after keys 1 and 3: Red and Blue ticked" t_options_ask_multi_ticked

t_options_ask_other_typed() {
    local got; got=$(python3 "$LIB" options < "$FX/12-ask-multi-on-other.txt")
    assert_eq "kind=ask-multi n=5 cursor=4" "$(sed -n 1p <<<"$got")" "cursor on Other (guide gains 'ctrl+g')" || return 1
    got=$(python3 "$LIB" options < "$FX/13-ask-multi-other-typed.txt")
    assert_eq $'4\t1\t1\thello world' "$(sed -n 5p <<<"$got")" "typed text replaces 'Type something' in place"
}
run_test "AskUserQuestion Other: cursor on 4, then the typed text shows as option 4" t_options_ask_other_typed

t_options_ask_on_submit() {
    # No capture has the cursor on `Submit`; this screen is 10's with the ❯ moved there (the review page, 14, is real).
    local got; got=$(sed -e 's/^❯ 1\. \[✔\] Red/  1. [✔] Red/' -e 's/^     Submit$/   ❯ Submit/' "$FX/10-ask-multi-1-3.txt" \
        | python3 "$LIB" options)
    assert_eq "kind=ask-multi n=5 cursor=action" "$(sed -n 1p <<<"$got")" "cursor on the Submit line"
}
run_test "AskUserQuestion multiSelect with the cursor on 'Submit' reads cursor=action" t_options_ask_on_submit

t_options_ask_review() {
    local got; got=$(python3 "$LIB" options < "$FX/14-ask-review.raw")
    assert_eq "kind=ask-review n=2 cursor=1" "$(sed -n 1p <<<"$got")" "the review page has no guide line" || return 1
    assert_eq $'1\t1\t-\tSubmit answers' "$(sed -n 2p <<<"$got")" "option 1" || return 1
    assert_eq $'2\t0\t-\tCancel' "$(sed -n 3p <<<"$got")" "option 2"
}
run_test "AskUserQuestion review page: 'Submit answers' / 'Cancel'" t_options_ask_review

t_options_ask_answered() {
    local rc=0
    python3 "$LIB" options < "$FX/15-ask-submitted.txt" >/dev/null 2>&1 || rc=$?
    assert_eq "1" "$rc" "an answered question in the history is not a dialog"
}
run_test "after submitting, the answered question is history, not a dialog (exit 1)" t_options_ask_answered

t_options_ask_one_question_never_approval() {
    # Fable review 2026-11-27, finding 1: a ONE-question single-select draws no ←/→ tab row, only `☐ Header`. Read as an
    # approval dialog it was `single n=1` and answer-dialog pressed Enter on it. Slice 2 refused it; since the REAL
    # capture (16, 2026-11-28) it is read as what it is — ask-single — which answer-dialog still never answers.
    local got
    got=$(sed 's/^←  ☐ Single  ☐ Multi  ✔ Submit  →$/☐ Single/; s|Tab/Arrow keys to navigate|↑/↓ to navigate|' \
          "$FX/08-ask-single.txt" | python3 "$LIB" options 2>&1)
    assert_eq "kind=ask-single n=5 cursor=1" "$(sed -n 1p <<<"$got")" "the synthetic one-question screen reads as ask-single, never single (got: $got)"
}
run_test "a one-question AskUserQuestion (no tab row) reads as ask-single, never as an approval dialog" t_options_ask_one_question_never_approval

t_question_box_borders_dropped() {
    # Seen live 2026-12-05 (a shell question card, Q-N-DAY): a long question wrapped inside a box reads '│ … │' per line, so the
    # screen's question never equalled the pinned one ("pid … screen asks '│ Q-N-DAY …', not the pinned 'Q-N-DAY …'") and
    # answer-all refused. The border on a line's edges is frame, not text.
    local plain boxed
    plain=$(python3 "$LIB" question < "$FX/08-ask-single.txt")
    boxed=$(python3 - "$FX/08-ask-single.txt" <<'PY' | python3 "$LIB" question
import re, sys
rows = open(sys.argv[1], encoding="utf-8").read().split("\n")
start = next(i for i, r in enumerate(rows) if "Submit" in r) + 1
end = next(i for i, r in enumerate(rows) if i > start and re.match(r"^\s*(❯\s*)?1\.", r))
for i in range(start, end):
    if rows[i].strip():
        rows[i] = "│ " + rows[i].strip() + " │"
print("\n".join(rows))
PY
)
    assert_eq "$plain" "$boxed" "a boxed question reads as the same text as the plain one (plain: '$plain')" || return 1
    assert_not_contains "$boxed" "│" "no border character in the question"
}
run_test "a question wrapped inside a box: the │ borders are dropped (MG live, Q-N-DAY)" t_question_box_borders_dropped

t_options_ask_one_real() {
    local got
    got=$(python3 "$LIB" options < "$FX/16-ask-one-single.raw")
    assert_eq "kind=ask-single n=4 cursor=1" "$(sed -n 1p <<<"$got")" "real one-question single: four numbered lines (got: $got)" || return 1
    assert_eq $'2\t0\t-\tBeta' "$(sed -n 3p <<<"$got")" "option 2 is Beta, its description line no option" || return 1
    assert_eq $'3\t0\t-\tType something.' "$(sed -n 4p <<<"$got")" "3 is the automatic Other" || return 1
    assert_eq $'4\t0\t-\tChat about this' "$(sed -n 5p <<<"$got")" "4 is Chat about this, below the rule"
}
run_test "real one-question single (16): ask-single n=4, Other on 3, Chat on 4" t_options_ask_one_real

t_options_ask_one_multi_real() {
    local got
    got=$(python3 "$LIB" options < "$FX/18-ask-one-multi.raw")
    assert_eq "kind=ask-multi n=5 cursor=1" "$(sed -n 1p <<<"$got")" "real one-question multiSelect (18)" || return 1
    got=$(python3 "$LIB" options < "$FX/19-ask-one-multi-1-3.raw")
    assert_eq "kind=ask-multi n=5 cursor=3" "$(sed -n 1p <<<"$got")" "after Space Down Down Space (19): cursor on 3" || return 1
    assert_eq $'1\t0\t1\tRed' "$(sed -n 2p <<<"$got")" "Red ticked" || return 1
    assert_eq $'3\t1\t1\tBlue' "$(sed -n 4p <<<"$got")" "Blue ticked, under the cursor" || return 1
    got=$(python3 "$LIB" options < "$FX/20-ask-one-multi-other-typed.raw")
    assert_eq $'4\t1\t1\thello world' "$(sed -n 5p <<<"$got")" "typed Other text replaces 'Type something' and ticks it (20)" || return 1
    got=$(python3 "$LIB" options < "$FX/21-ask-one-multi-after-submit.raw")
    assert_eq "kind=ask-review n=2 cursor=1" "$(sed -n 1p <<<"$got")" "Submit leads to the review page (21)"
}
run_test "real one-question multiSelect (18-21): boxes, Space toggles, Other text, review page" t_options_ask_one_multi_real

t_options_ask_one_answered() {
    local f rc
    for f in 17-ask-one-answered.txt 22-ask-one-multi-submitted.txt; do
        rc=0; python3 "$LIB" options < "$FX/$f" >/dev/null 2>&1 || rc=$?
        assert_eq "1" "$rc" "after the answer ($f) no question is up" || return 1
    done
}
run_test "after a one-question answer (17, 22) no dialog is read (exit 1)" t_options_ask_one_answered

t_questions_count() {
    assert_eq "1" "$(python3 "$LIB" questions < "$FX/16-ask-one-single.raw")" "16: one question (header only)" || return 1
    assert_eq "1" "$(python3 "$LIB" questions < "$FX/18-ask-one-multi.raw")" "18: one question (tab row with one header)" || return 1
    assert_eq "2" "$(python3 "$LIB" questions < "$FX/08-ask-single.raw")" "08: the two-question call" || return 1
    local rc=0; python3 "$LIB" questions < "$FX/01-trust.raw" >/dev/null 2>&1 || rc=$?
    assert_eq "1" "$rc" "no AskUserQuestion on the trust dialog: exit 1"
}
run_test "questions: how many questions the AskUserQuestion on screen has (1 for 16/18, 2 for 08)" t_questions_count

t_questions_checkbox_question_text() {
    # Fable review 2026-11-29 finding 3: a two-question call whose question TEXT starts with ☐ must not read as a
    # one-question header (CC caps headers at 12 characters; the tab row right above it wins).
    local got
    got=$(sed 's/^Capture single?$/☐ Capture single? and a longer question text/' "$FX/08-ask-single.txt" | python3 "$LIB" questions)
    assert_eq "2" "$got" "08 with a ☐-led question text: still the two-question call (got: $got)" || return 1
    got=$(sed 's/^Capture single?$/☐ Short/' "$FX/08-ask-single.txt" | python3 "$LIB" questions)
    assert_eq "2" "$got" "a short ☐-led question text right under the tab row: still two (got: $got)"
}
run_test "finding 3: a ☐-led question text under a tab row never reads as a one-question header" t_questions_checkbox_question_text

t_question_text() {
    # Q-1023-PIN (a): the question text — the line(s) under the header / tab row, above option 1 — so `answer` can
    # refuse a question that changed across a Telegram round-trip. Whitespace collapsed; a wrapped question joined.
    assert_eq "Capture one-question single?" "$(python3 "$LIB" question < "$FX/16-ask-one-single.raw")" "16: the one-question single-select" || return 1
    assert_eq "Capture one-question multi?" "$(python3 "$LIB" question < "$FX/18-ask-one-multi.raw")" "18: the one-question multiSelect" || return 1
    assert_eq "Capture one-question multi?" "$(python3 "$LIB" question < "$FX/19-ask-one-multi-1-3.raw")" "19: boxes ticked, same question" || return 1
    assert_eq "Capture single?" "$(python3 "$LIB" question < "$FX/08-ask-single.raw")" "08: the tab on screen of a two-question call" || return 1
    assert_eq "Capture multi?" "$(python3 "$LIB" question < "$FX/09-ask-multi.raw")" "09: its second tab" || return 1
    local got
    got=$(sed 's/^Capture one-question single?$/Capture   one-question\nsingle, wrapped?  /' "$FX/16-ask-one-single.txt" | python3 "$LIB" question)
    assert_eq "Capture one-question single, wrapped?" "$got" "a wrapped question is joined, its whitespace collapsed"
}
run_test "question: the text of the question that is up (16, 18, 19, 08, 09, a wrapped one)" t_question_text

t_question_none() {
    local f rc
    for f in 17-ask-one-answered.txt 01-trust.raw 14-ask-review.raw 15-ask-submitted.txt; do
        rc=0; python3 "$LIB" question < "$FX/$f" >/dev/null 2>&1 || rc=$?
        assert_eq "1" "$rc" "$f: no open question, exit 1" || return 1
    done
    rc=0; sed '/^Capture one-question single?$/d' "$FX/16-ask-one-single.txt" | python3 "$LIB" question >/dev/null 2>&1 || rc=$?
    assert_eq "1" "$rc" "a question with no text line under its header reads as unreadable, exit 1"
}
run_test "question: exit 1 when no question is open (answered, approval dialog, review page) or it has no text" t_question_none

t_options_multi_on_submit() {
    # Fable 2026-11-29 finding 5, captured live with MG at the console (2026-11-29, AFK off): a one-question
    # multiSelect with the cursor on Submit draws `❯    Submit` — the marker at column 0, Submit BETWEEN the Other line
    # and `Chat about this` (live finding L1: the verb moves through it in that screen order).
    _renders_to 23-ask-one-multi-on-submit.raw 23-ask-one-multi-on-submit.txt || return 1
    local got; got=$(python3 "$LIB" options < "$FX/23-ask-one-multi-on-submit.raw")
    assert_eq "kind=ask-multi n=5 cursor=action" "$(sed -n 1p <<<"$got")" "the cursor reads as on the action line (Submit)" || return 1
    assert_eq $'4\t0\t0\tType something' "$(sed -n 5p <<<"$got")" "no box carries the cursor" || return 1
    assert_eq "Live pin multi?" "$(python3 "$LIB" question < "$FX/23-ask-one-multi-on-submit.raw")" "and its question is read"
}
run_test "23 (live): a multiSelect with the cursor on Submit reads cursor=action, renders to its screen" t_options_multi_on_submit

t_options_numbered_not_single() {
    # Review finding 1(b): no approval dialog numbers its options (01, 02, 07); AskUserQuestion and Claude Code's own
    # pickers do. A numbered run is listed as `numbered` — readable for `dialog`, never an answerable `single`.
    local got
    got=$(printf '  Choose the text style\n  ❯ 1. Dark mode\n    2. Light mode\n  Enter to confirm · Esc to cancel\n' | python3 "$LIB" options)
    assert_eq "kind=numbered n=2 cursor=1" "$(sed -n 1p <<<"$got")" "a numbered option run is not kind=single" || return 1
    assert_eq $'2\t0\t-\t2. Light mode' "$(sed -n 3p <<<"$got")" "the entries are still read, as drawn"
}
run_test "a numbered option run reads as kind=numbered, never as an approval dialog's single" t_options_numbered_not_single

t_options_empty_cursor_line() {
    # Re-review NIT 5: a `❯` with nothing after it (an empty prompt) above a guide raised AttributeError — a traceback
    # must never stand for "unreadable". Clean exit 1, no traceback.
    local rc=0 err
    err=$(printf '❯\nEnter to confirm · Esc to cancel\n' | python3 "$LIB" options 2>&1 >/dev/null) || rc=$?
    assert_eq "1" "$rc" "no dialog read" || return 1
    assert_not_contains "$err" "Traceback" "and no traceback"
}
run_test "an empty ❯ line above a guide reads as no dialog, without a traceback" t_options_empty_cursor_line

# ── CFG-1322 / CFG-1292: what Claude Code draws UNDER or INTO an open question, measured 2026-12-06 ────────────────
# 24-ask-notices.txt (real, genericized): two queued-message notices (`› Message from @…`, wrapped, "(ctrl+o to expand)")
# drawn under the guide of an open one-question AskUserQuestion — the screen at 11:0x while Q-PRIO-129 stood open; the
# driver read it as "no question" (CFG-1292). 27-ask-tabs-guide-glitch.txt (real, genericized): a 3-question round whose
# guide line lost a letter in a partial redraw ("Esc  o cancel"); the word heuristic counted the rest of the guide line as
# foreign text and the `dialog` verb said "shows no dialog". 25-…-synthetic: a long Other text wraps onto a second row
# (Claude Code's text input is at most 60 columns wide — bin/claude.exe: `columns:Math.min(…,60)`). 26-…-synthetic: the
# review page with "You have not answered all questions" lists only the answered questions (bin/claude.exe: the warning
# row, then `M.filter((Je)=>Q[Je.key])`).
t_ask_under_notices() {
    local got; got=$(python3 "$LIB" options < "$FX/24-ask-notices.txt")
    assert_eq "kind=ask-single n=4 cursor=1" "$(sed -n 1p <<<"$got")" "the question is still read with notices under its guide" || return 1
    assert_eq "Priorities for the new items (the Z8 as the 24/7 fleet host). Proposed: CFG-1320 (every project as a real git checkout on the Z8) P1; CFG-1321 (AFOS shows and drives sessions on WSL and the Z8 at the same time) P1; CFG-1322 (AFOS answers every question kind) P1. OK?" \
        "$(python3 "$LIB" question < "$FX/24-ask-notices.txt")" "and its text (the box edges stripped)" || return 1
    assert_eq "1" "$(python3 "$LIB" questions < "$FX/24-ask-notices.txt")" "one question" || return 1
    { cat "$FX/24-ask-notices.txt"; printf '────────────────────────\n❯ \n  ⏵⏵ auto mode on\n'; } | python3 "$LIB" options >/dev/null && return 1
    return 0
}
run_test "CFG-1292: queued-message notices under the guide leave the question readable; a prompt banner under them does not" t_ask_under_notices

t_dialog_verb() {
    local got rc
    assert_eq ask "$(python3 "$LIB" dialog < "$FX/24-ask-notices.txt")" "notices under the guide: the question is up" || return 1
    assert_eq ask "$(python3 "$LIB" dialog < "$FX/27-ask-tabs-guide-glitch.txt")" "a guide line with a letter lost: still up (the hotswap session's 'shows no dialog')" || return 1
    assert_eq ask "$(python3 "$LIB" dialog < "$FX/08-ask-single.raw")" "the real one-question raw log (trust dialog drawn earlier) is an ask" || return 1
    assert_eq ask "$(python3 "$LIB" dialog < "$FX/09-ask-multi.raw")" "the real multi-select raw log" || return 1
    assert_eq folder-trust "$(python3 "$LIB" dialog < "$FX/01-trust.raw")" "the trust dialog by name" || return 1
    assert_eq mcp-server "$(python3 "$LIB" dialog < "$FX/04-mcp-many.raw")" "the MCP checklist by name" || return 1
    assert_eq external-imports "$(python3 "$LIB" dialog < "$FX/07-external-imports.raw")" "the external-imports dialog by name" || return 1
    got=$(python3 "$LIB" dialog < "$FX/15-ask-submitted.txt"); rc=$?
    assert_eq 1 "$rc" "an answered round (the banner below) is no dialog: $got" || return 1
    got=$(printf 'kind=ask-single\n' | python3 "$LIB" dialog); rc=$?
    assert_eq 1 "$rc" "plain text without a guide: exit 1" || return 1
    got=$(python3 "$LIB" dialog size < "$FX/24-ask-notices.txt")
    [[ "$got" =~ ^ask\ [0-9]+$ ]] || { echo "dialog size: got '$got'" >&2; return 1; }
}
run_test "dialog: names the dialog that is up from the rendered rows — ask / folder-trust / mcp-server / external-imports, exit 1 when none" t_dialog_verb

t_other_text_wrapped() {
    local got; got=$(python3 "$LIB" options < "$FX/25-ask-multi-other-wrapped-synthetic.txt")
    assert_eq "kind=ask-multi n=5 cursor=4" "$(sed -n 1p <<<"$got")" "header" || return 1
    assert_eq $'4\t1\t1\tthe other two once a and b are done and we know how many tokens we have left.' "$(sed -n 5p <<<"$got")" \
        "the Other item's wrapped rows are joined into its text" || return 1
    assert_eq $'1\t0\t1\tRed' "$(sed -n 2p <<<"$got")" "a real option keeps its label; its description is not joined"
}
run_test "a long Other text wrapped onto a second row reads whole (the rows under the Other item are its text, not a description)" t_other_text_wrapped

t_review_unanswered() {
    local got; got=$(python3 "$LIB" options < "$FX/26-ask-review-unanswered-synthetic.txt")
    assert_eq "kind=ask-review n=2 cursor=1" "$(sed -n 1p <<<"$got")" "the review page with the not-all-answered warning still reads as ask-review"
}
run_test "the review page that warns 'You have not answered all questions' reads as ask-review" t_review_unanswered

# ── CFG-1377: the pin against a screen read that carries artifacts ─────────────────────────────────────────────────────
# Live 2026-12-08 (pid 1929096): the screen's question ended in Claude Code's spinner glyph — "… (Recommended: all four of
# the first options.) ✢" — and the answer was refused against the pinned text without it. Live 2026-12-09 ~07:1x (pid
# 3135544): a stale cell at a wrapped row's end — "… must use s" / "the run's own layout) …" — read as 'use s the run's';
# a minute later the same screen read clean. Both are the right question, read with an artifact: never a refusal.
SPIN=(✢ ✳ ✶ ✻ ✽ · '*')   # Claude Code 2.1.280's spinner frames, and the ASCII fallback
PIN_CRU="Priority for the two rules-review items: CRU-291 (two notes for the monthly or rules review) and CRU-292 (the end-to-end test must use the run's own layout). Both wait for the next review anyway."
ROW1_CRU="Priority for the two rules-review items: CRU-291 (two notes for the monthly or rules review) and CRU-292 (the end-to-end test must use s"
ROW2_CRU="the run's own layout). Both wait for the next review anyway."

# _screen_with <row>... — fixture 16 with its question line replaced by the given rows (a synthetic screen)
_screen_with() {
    python3 - "$FX/16-ask-one-single.txt" "$@" <<'PY'
import sys
rows = open(sys.argv[1], encoding="utf-8").read().split("\n")
i = rows.index("Capture one-question single?")
print("\n".join(rows[:i] + list(sys.argv[2:]) + rows[i + 1:]))
PY
}

t_norm_strips_trailing_spinner() {
    local g got
    for g in "${SPIN[@]}"; do
        got=$(printf 'Which builds should I start now? (Recommended: all four of the first options.) %s' "$g" | python3 "$LIB" norm)
        assert_eq "Which builds should I start now? (Recommended: all four of the first options.)" "$got" "a trailing '$g' is no part of the question" || return 1
        got=$(printf 'Pick one? %s %s  ' "$g" "$g" | python3 "$LIB" norm)
        assert_eq "Pick one?" "$got" "a run of '$g' and whitespace at the end goes too" || return 1
    done
    got=$(printf 'a · b * c ✻ d?' | python3 "$LIB" norm)
    assert_eq "a · b * c ✻ d?" "$got" "a glyph inside the text stays: it is the text" || return 1
    got=$(printf '✢ ✳' | python3 "$LIB" norm)
    assert_eq "" "$got" "glyphs alone are no question"
}
run_test "CFG-1377: norm strips Claude Code's trailing spinner glyphs (✢ ✳ ✶ ✻ ✽ · *) and whitespace, on both sides" t_norm_strips_trailing_spinner

t_question_trailing_spinner() {
    local got
    got=$(_screen_with "Capture one-question single? ✢" | python3 "$LIB" question)
    assert_eq "Capture one-question single?" "$got" "the glyph after the question text is dropped" || return 1
    got=$(_screen_with "Capture one-question single?" "✻" | python3 "$LIB" question)
    assert_eq "Capture one-question single?" "$got" "a glyph on a row of its own under the question is dropped"
}
run_test "CFG-1377: question drops a trailing spinner glyph, on the question's row or on its own" t_question_trailing_spinner

# pinned <pin> < screen — the screen's question against the pin: exit 0 it is the pinned question (exactly, or with a read
# artifact: a trailing glyph, whitespace at the wrap, up to 2 stale cells at a row's end), 3 near (the same first characters,
# but more than that differs — mid-redraw, worth another read), 1 another question, 2 no readable question. Prints the
# screen's question (as `question`) with 0, 1 and 3.
t_pinned_exact_and_glyph() {
    local out rc
    out=$(python3 "$LIB" pinned "Capture one-question single?" < "$FX/16-ask-one-single.raw"); rc=$?
    assert_eq 0 "$rc" "the real one-question screen matches its own text" || return 1
    assert_eq "Capture one-question single?" "$out" "and prints the screen's question" || return 1
    out=$(_screen_with "Capture one-question single? ✢" | python3 "$LIB" pinned "Capture one-question single?"); rc=$?
    assert_eq 0 "$rc" "the spinner glyph after the text does not count (pid 1929096, 2026-12-08)" || return 1
    out=$(_screen_with "Capture one-question single?" | python3 "$LIB" pinned "  Capture   one-question single? ✳ "); rc=$?
    assert_eq 0 "$rc" "a pin with a glyph and spaces of its own matches the clean screen" || return 1
    out=$(_screen_with "Capture one-question" "single?" | python3 "$LIB" pinned "Capture one-question single?"); rc=$?
    assert_eq 0 "$rc" "a question wrapped over two rows" || return 1
    out=$(_screen_with "Capture one-ques" "tion single?" | python3 "$LIB" pinned "Capture one-question single?"); rc=$?
    assert_eq 0 "$rc" "a wrap inside a word (no space at the join) is whitespace, not text" || return 1
    # a glyph of the spinner set INSIDE the question — markdown's ** or a · bullet — at a wrapped row's end is text: only the
    # glyph after the whole question is dropped
    out=$(_screen_with "Is this **" "important** · or not?" | python3 "$LIB" pinned "Is this **important** · or not?"); rc=$?
    assert_eq 0 "$rc" "'**' at a row's end is the question's own text (got rc $rc: $out)" || return 1
    assert_eq "Is this ** important** · or not?" "$out" "and is printed as read" || return 1
    out=$(_screen_with "Is this **" "important** · or not? ✽" | python3 "$LIB" pinned "Is this **important** · or not?"); rc=$?
    assert_eq 0 "$rc" "with the spinner glyph after it: only that one goes"
}
run_test "CFG-1377: pinned — exact, a trailing glyph on either side, a wrap with or without a space" t_pinned_exact_and_glyph

t_pinned_stale_cell_at_wrap() {
    local out rc
    out=$(_screen_with "$ROW1_CRU" "$ROW2_CRU" | python3 "$LIB" pinned "$PIN_CRU"); rc=$?
    assert_eq 0 "$rc" "the live garbled pair (pid 3135544, 2026-12-09): 'use s' + 'the run's' is the pinned question (got: $out)" || return 1
    assert_contains "$out" "must use s the run's" "the screen's text is printed as read" || return 1
    out=$(_screen_with "${ROW1_CRU}t" "$ROW2_CRU" | python3 "$LIB" pinned "$PIN_CRU"); rc=$?
    assert_eq 0 "$rc" "two stale cells at the row's end still match" || return 1
    out=$(_screen_with "Capture one-question single?s" | python3 "$LIB" pinned "Capture one-question single?"); rc=$?
    assert_eq 0 "$rc" "a stale cell after the last row's text" || return 1
    out=$(_screen_with "${ROW1_CRU}xyz" "$ROW2_CRU" | python3 "$LIB" pinned "$PIN_CRU"); rc=$?
    assert_eq 3 "$rc" "three stray characters are more than a stale cell: near (the same opening), not matched — read again" || return 1
    out=$(_screen_with "$ROW1_CRU" | python3 "$LIB" pinned "$PIN_CRU"); rc=$?
    assert_eq 3 "$rc" "only the first row drawn yet: near, not matched"
}
run_test "CFG-1377: pinned — up to two stale cells at a row's end are a read artifact; more, or a half-drawn question, is near (3)" t_pinned_stale_cell_at_wrap

t_pinned_refuses_another_question() {
    local out rc other
    out=$(_screen_with "Which models?" | python3 "$LIB" pinned "Which model?"); rc=$?
    assert_eq 1 "$rc" "one character inside the text makes another question (got rc $rc: $out)" || return 1
    assert_eq "Which models?" "$out" "the screen's question is printed for the refusal" || return 1
    out=$(_screen_with "Which model?" | python3 "$LIB" pinned "Which models?"); rc=$?
    assert_eq 1 "$rc" "a pin longer than the screen's question: another question" || return 1
    other="Priority for the two rules-review items: CRU-292 (the end-to-end test must use the run's own layout) and CRU-291 (two notes for the monthly or rules review). Both wait for the next review anyway."
    out=$(_screen_with "$ROW1_CRU" "$ROW2_CRU" | python3 "$LIB" pinned "$other"); rc=$?
    assert_eq 3 "$rc" "the same opening, the items swapped: near at most, never matched" || return 1
    out=$(_screen_with "Start build 2?" | python3 "$LIB" pinned "Start build 1?"); rc=$?
    assert_eq 1 "$rc" "the next question of a round, one character apart: refused" || return 1
    out=$(_screen_with "Something else entirely?" | python3 "$LIB" pinned "Capture one-question single?"); rc=$?
    assert_eq 1 "$rc" "a different question: 1" || return 1
    rc=0; python3 "$LIB" pinned "Anything?" < "$FX/14-ask-review.txt" >/dev/null || rc=$?
    assert_eq 2 "$rc" "the review page: no open question, 2" || return 1
    rc=0; python3 "$LIB" pinned "Anything?" < "$FX/01-trust.raw" >/dev/null || rc=$?
    assert_eq 2 "$rc" "an approval dialog: no question, 2"
}
run_test "CFG-1377: pinned still refuses a genuinely different question (a character inside, swapped items, the next question)" t_pinned_refuses_another_question

t_render_erase_display() {
    # The renderer knew CSI K (erase in line) and CSI 2J, not CSI J / 0J / 1J (erase in display): a frame that rewrote a
    # row shorter and erased to the end of the screen kept the old row's tail and the rows below — stale cells.
    local got
    got=$(printf 'hello world\r\nsecond row\r\nthird\r\n\x1b[3A\rhello\x1b[J' | python3 "$LIB" render | _lines)
    assert_eq "hello" "$got" "CSI J erases from the cursor to the end of the screen (got: $got)" || return 1
    got=$(printf 'hello world\r\nsecond row\r\n\x1b[2A\rhello\x1b[0J' | python3 "$LIB" render | _lines)
    assert_eq "hello" "$got" "CSI 0J is the same" || return 1
    got=$(printf 'abcdef\x1b[3D\x1b[1J' | python3 "$LIB" render)
    assert_eq "    ef" "$got" "CSI 1J erases from the start of the screen through the cursor (got: '$got')" || return 1
    got=$(printf 'one\r\ntwo\r\nthree\x1b[1A\x1b[1J' | python3 "$LIB" render | _lines)
    assert_eq "three" "$got" "CSI 1J also drops the rows above the cursor"
}
run_test "CFG-1377: render knows CSI J / 0J / 1J (erase in display), so a shorter redraw leaves no stale cells" t_render_erase_display

suite_summary
