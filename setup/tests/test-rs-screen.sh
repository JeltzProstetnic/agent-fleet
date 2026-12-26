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

t_options_ask_one_long_header() {
    # CFG-1476 (live 2026-12-12 18:11, pid 1929096): a one-question single-select whose header is 15 characters — Claude Code's
    # tool schema HINTS 12, but the screen draws the header as given — read as "cannot be read" (no anchor: HEADER1 stopped at
    # 12), so answer, decline and chat-about all refused, the AFOS card had no way out, and the console was the only rescue.
    # Fixture 29 is that real frame (rendered from the session's script(1) log): the picker up, two queued-message notices under
    # its guide, the question wrapped inside a │ box.
    local got rc
    got=$(python3 "$LIB" options < "$FX/29-ask-one-long-header.txt"); rc=$?
    assert_eq 0 "$rc" "a 15-character header anchors the question (exit $rc)" || return 1
    assert_eq "kind=ask-single n=5 cursor=1" "$(sed -n 1p <<<"$got")" "ask-single, five numbered lines (got: $got)" || return 1
    assert_eq $'1\t1\t-\tRestart now with CFG-1451' "$(sed -n 2p <<<"$got")" "option 1 under the cursor" || return 1
    assert_eq $'5\t0\t-\tChat about this' "$(sed -n 6p <<<"$got")" "5 is Chat about this" || return 1
    assert_eq "ask" "$(python3 "$LIB" dialog < "$FX/29-ask-one-long-header.txt")" "dialog: ask (it was, even before: the guide is the last line)" || return 1
    assert_eq "1" "$(python3 "$LIB" questions < "$FX/29-ask-one-long-header.txt")" "one question" || return 1
    got=$(python3 "$LIB" question < "$FX/29-ask-one-long-header.txt")
    [[ "$got" == "Q-AOS-REL-1212c — Release CFG-1451 (the × on a session tab asks"* ]] || { echo "question text not read: '${got:0:80}'" >&2; return 1; }
    assert_not_contains "$got" "│" "the box border is not text" || return 1
    # the header may be as long as a row allows — a 40-character one anchors too; a whole paragraph behind ☐ does not
    got=$(sed 's/^ ☐ Q-AOS-REL-1212c$/ ☐ Q-AOS-REL-1212c-with-a-very-long-label-40/' "$FX/29-ask-one-long-header.txt" | python3 "$LIB" questions)
    assert_eq "1" "$got" "a 40-character header anchors (got: $got)"
}
run_test "CFG-1476: a one-question header longer than 12 characters (real frame 29) still anchors the question" t_options_ask_one_long_header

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
    # one-question header (a header may be any length on screen, CFG-1476; the tab row right above it wins).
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

# ── CFG-1390: a long question (a research session's, ~1,500 characters over several paragraphs) is pinned by its OPENING ──
# Live 2026-12-09 ~08:3x: AFOS's answer to a research session was refused — "answer question is longer than 1000 characters" — and the same
# screen read the question garbled deep inside ("… (M1s3of4). Eve What's known (raw): …", an option cut to "Bo"), so the WHOLE
# text can never be compared with the screen anyway. The pin's job is to pick the RIGHT question, not to hold all of it: a pin
# ending in … (or ...) is the question's OPENING — the screen's question must START with it, read with CFG-1377's tolerances —
# and a pin without that marker is still the whole question, exactly as before. `pin` prints the pin AFOS sends for a text.
LONGQ_FILE="$FX/28-long-question-synthetic.txt"
_len() { python3 -c 'import sys; print(len(sys.argv[1]))' "$1"; }
_wrap_rows() {   # _wrap_rows <width> <text> — the text as a terminal wraps it: rows of <width> cells, one per line
    python3 -c 'import sys; w, t = int(sys.argv[1]), sys.argv[2]; print("\n".join(t[i:i + w] for i in range(0, len(t), w)))' "$1" "$2"
}

t_pin_cli_opening() {
    local full open n
    full=$(python3 "$LIB" norm < "$LONGQ_FILE"); n=$(_len "$full")
    (( n >= 1400 && n <= 1600 )) || { echo "the fixture flattens to $n characters, not ~1,500 (the live question's shape)" >&2; return 1; }
    assert_not_contains "$full" $'\n' "norm flattens the paragraphs onto one line" || return 1
    open=$(python3 "$LIB" pin < "$LONGQ_FILE")
    [[ "$open" == *… ]] || { echo "pin does not end a long question's opening with …: '${open: -20}'" >&2; return 1; }
    (( $(_len "$open") <= 201 )) || { echo "the opening is $(_len "$open") characters, more than 200 + …" >&2; return 1; }
    (( $(_len "$open") >= 180 )) || { echo "the opening is only $(_len "$open") characters" >&2; return 1; }
    [[ "$full" == "${open%…}"* ]] || { echo "the opening is not the question's first characters: '${open:0:60}'" >&2; return 1; }
    assert_not_contains "$open" $'\n' "one line" || return 1
    assert_eq "Capture one-question single?" "$(printf 'Capture one-question single?' | python3 "$LIB" pin)" "a short question is its own pin, no marker" || return 1
    assert_eq "Pick one?" "$(printf '  Pick\n one? ✢ ' | python3 "$LIB" pin)" "flattened and glyph-stripped as norm"
}
run_test "CFG-1390: pin prints a short question whole and a long one's first 200 characters followed by …" t_pin_cli_opening

t_pinned_opening_matches_long_question() {
    local full open rows out rc
    full=$(python3 "$LIB" norm < "$LONGQ_FILE"); open=$(python3 "$LIB" pin < "$LONGQ_FILE")
    mapfile -t rows < <(_wrap_rows 110 "$full")
    out=$(_screen_with "${rows[@]}" | python3 "$LIB" pinned "$open"); rc=$?
    assert_eq 0 "$rc" "the opening pins the long question wrapped over ${#rows[@]} rows (got rc $rc: ${out:0:120})" || return 1
    out=$(_screen_with "${rows[@]}" | python3 "$LIB" pinned "$full"); rc=$?
    assert_eq 0 "$rc" "the whole text still pins it when the screen reads clean" || return 1
    # the tail garbled as the live screen read it (a chunk missing, stale cells, a glyph): the opening stands, so it is the question
    local garbled=("${rows[@]:0:3}" "${rows[3]:0:40}Eve ${rows[5]:20}" "${rows[6]}s" "${rows[7]:0:50} ✢" "${rows[@]:8}")
    out=$(_screen_with "${garbled[@]}" | python3 "$LIB" pinned "$open"); rc=$?
    assert_eq 0 "$rc" "a garble deep in the question, beyond the opening, is no mismatch (got rc $rc)" || return 1
    out=$(_screen_with "${garbled[@]}" | python3 "$LIB" pinned "$full"); rc=$?
    assert_eq 3 "$rc" "the whole text as a pin is defeated by that garble (near, read again) — why the opening is the pin" || return 1
    # CFG-1377's artifacts INSIDE the opening are still tolerated: a stale cell at the first wrap, a glyph after the text
    local stale=("${rows[0]}s" "${rows[@]:1}")
    out=$(_screen_with "${stale[@]}" | python3 "$LIB" pinned "$open"); rc=$?
    assert_eq 0 "$rc" "one stale cell at the first wrap inside the opening: still the pinned question (got rc $rc)" || return 1
    out=$(_screen_with "${rows[0]}" "${rows[1]} ✻" | python3 "$LIB" pinned "$open"); rc=$?
    assert_eq 0 "$rc" "only the opening's rows drawn yet, a glyph after them: the pinned question" || return 1
    # ... marks an opening too, and a hand-typed shorter opening works
    out=$(_screen_with "${rows[@]}" | python3 "$LIB" pinned "${full:0:60}..."); rc=$?
    assert_eq 0 "$rc" "a 60-character opening ending in ... pins it (got rc $rc)" || return 1
    out=$(_screen_with "${rows[@]}" | python3 "$LIB" pinned "  ${full:0:60} …  "); rc=$?
    assert_eq 0 "$rc" "with spaces around the marker too" || return 1
    assert_eq "${full:0:40}" "${out:0:40}" "and the screen's question is printed, as every pinned read"
}
run_test "CFG-1390: pinned — an opening (…) pins a long question, garbled tail or not, with CFG-1377's tolerances inside the opening" t_pinned_opening_matches_long_question

t_pinned_opening_refuses_another_question() {
    local full open rows out rc p
    full=$(python3 "$LIB" norm < "$LONGQ_FILE"); open=$(python3 "$LIB" pin < "$LONGQ_FILE")
    mapfile -t rows < <(_wrap_rows 110 "$full")
    out=$(_screen_with "${rows[@]}" | python3 "$LIB" pinned "${open/sight-to-food/sight-to-feed}"); rc=$?
    assert_eq 3 "$rc" "one character changed inside the opening: never a match — near (the same first words), read again (got rc $rc)" || return 1
    out=$(_screen_with "${rows[@]}" | python3 "$LIB" pinned "${open/Q-CRU-FOOD/Q-CRU-FEED}"); rc=$?
    assert_eq 1 "$rc" "changed in the first characters: another question (got rc $rc)" || return 1
    out=$(_screen_with "${rows[@]}" | python3 "$LIB" pinned "Q-CRU-FOOD — the forager's sight-to-food mapping is settled; which run goes next, and on which body?…"); rc=$?
    assert_eq 3 "$rc" "a round's sibling with the same first words: near at most, never matched (got rc $rc)" || return 1
    out=$(_screen_with "Capture one-question single?" | python3 "$LIB" pinned "$open"); rc=$?
    assert_eq 1 "$rc" "the long question's opening against a short question: another question (got rc $rc)" || return 1
    out=$(_screen_with "${rows[0]:0:100}" | python3 "$LIB" pinned "$open"); rc=$?
    assert_eq 3 "$rc" "a screen question shorter than the opening: near (half drawn), never matched" || return 1
    # without the marker the pin is still the WHOLE question (CFG-1377): a screen question that extends it is another one
    out=$(_screen_with "Pick one? Or two?" | python3 "$LIB" pinned "Pick one?"); rc=$?
    assert_eq 1 "$rc" "no marker: 'Pick one?' is not 'Pick one? Or two?' (got rc $rc: $out)" || return 1
    out=$(_screen_with "Pick one? Or two?" | python3 "$LIB" pinned "Pick one?…"); rc=$?
    assert_eq 0 "$rc" "with the marker the same words are its opening (got rc $rc)" || return 1
    out=$(_screen_with "${rows[@]}" | python3 "$LIB" pinned "$full…"); rc=$?
    assert_eq 0 "$rc" "the whole text with a marker is an opening that happens to be complete" || return 1
    for p in "…" "..." " … " "✢…" "$(printf '\xc2\xa0…')"; do   # an opening with no visible text matches NOTHING
        out=$(_screen_with "${rows[@]}" | python3 "$LIB" pinned "$p"); rc=$?
        assert_eq 1 "$rc" "'$p' is no opening: refused, never a match-all (got rc $rc)" || return 1
    done
}
run_test "CFG-1390: pinned still refuses a different question — changed inside the opening, a sibling, a short one; no marker = whole text; an empty opening matches nothing" t_pinned_opening_refuses_another_question

# ── CFG-1390 (additions, live 2026-12-09 08:54–08:56 local, pid 1929096): a 3-question round with a ~250-character Other text ──
# Both refusals — "shows a Claude Code selector, not an AskUserQuestion" on decline / chat-about, and "after typing the text the
# screen does not show it on the Other line" on answer-all — came from the same read: Claude Code 2.1.280 draws this screen as
# DEC-2026 synchronized frames anchored at ESC[H (absolute rows on a 70-row terminal) that rewrite only the rows that changed;
# the dialog's rows (tab row, question, options, guide) are written ONCE, in the frame that mounts it. A replay that starts
# INSIDE a frame places that frame's rows from row 0 (the terminal had them lower), and every later anchored diff frame then
# lands beside them: two half dialogs, the last guide-like row without `Enter to select` → "selector". The same bytes with a
# window that begins before the mount frame's anchor read cleanly: ask-single, cursor on 3, the text joined from its rows.
# _anchored_stream <full|midframe|text|q1> — a synthetic log of that shape: a full anchored redraw (44 rows of scrolled text,
# then the 3-question dialog with a ~230-character question in its box), then the diff frames of two Down keys and a ~400-
# character text typed on the Other line (3 wrapped rows; the rule, Chat line and guide move down). `midframe` starts
# inside the mount frame, as a too-short tail does.
_anchored_stream() {
    python3 - "$1" <<'PY'
import sys
mode = sys.argv[1]
E = "\x1b"; H = E + "[H"; K = E + "[K"; NL = "\r" + E + "[1B"
Q1 = ("CFG-1393: when you Ctrl-drag a chat tab (session, persona, mail …) out of the chat's tab row, what does it become, "
      "and does the widget it becomes keep the tab's own input box, history and attachments as they were in the row?")
TEXT = ("every chat tab stays a chat tab, so it gains an input box that is a duplicate of the primary chat input box, and AFOS knows "
        "in which input box I typed for context. So when I type into the chat tab of a separate Chrome widget, AFOS knows I am "
        "referring to that Chrome page that is open there. The same holds for a session tab pulled into the fourth column: its box "
        "talks to that session only, nothing else.")
if mode == "text": print(TEXT); sys.exit(0)
if mode == "q1": print(Q1); sys.exit(0)
W = 123   # text cells per Other row after "❯ 3. " / a 5-space indent
wrap = [TEXT[i:i + W] for i in range(0, len(TEXT), W)]
scroll = ["  %2d  - [ ] [P2] `CFG-%d` a backlog line of the handover that scrolled past, nothing to do with the dialog" % (i, 1300 + i) for i in range(44)]
scroll[30] = "  ⎿  the earlier approval dialog said: Enter to confirm · Esc to cancel"   # a guide quoted in text, as the live screen had
scroll[40] = "❯ that should include chrome tabs"                                          # the prompt's echo of an earlier message
dialog = ["─" * 138, "←  ☐ Pulled tab  ☐ Put back  ☐ Chrome tab  ✔ Submit  →", ""] + ["│ " + Q1[i:i + 126] for i in range(0, len(Q1), 126)] + [
    "", "❯ 1. Own widget where dropped (Recommended)",
    "     It becomes a normal widget at the drop spot (same drop targets as widget dragging, CFG-1373), with the full chat of that tab inside.",
    "  2. Pane in the layout", "     It becomes one of the existing session panes (like CFG-1373's panes), not a free widget.",
    "  3. Type something.", "─" * 138, "  4. Chat about this", "", "Enter to select · Tab/Arrow keys to navigate · Esc to cancel"]
rows = scroll + dialog + [""] * (70 - len(scroll) - len(dialog))
mount = E + "[?2026h" + E + "[?25l" + H + "\r" + NL.join(r + K for r in rows) + E + "[70;1H" + E + "[?2026l"
def at(row, text): return "\r" + E + "[%dB" % row + text + K
o1 = rows.index("❯ 1. Own widget where dropped (Recommended)")   # the row of option 1; the Other line is o1 + 4
keys = E + "[?2026h" + H + at(o1, "  1. Own widget where dropped (Recommended)") + H + at(o1 + 4, "❯ 3. Type something.") + E + "[70;1H" + E + "[?2026l"
after = ["❯ 3. " + wrap[0]] + ["     " + w for w in wrap[1:]] + ["─" * 138, "  4. Chat about this", "",
         "Enter to select · Tab/Arrow keys to navigate · ctrl+g to edit in VS Code · Esc to cancel"]   # the rows from the Other line down
typed = E + "[?2026h" + "".join(H + at(o1 + 4 + i, r) for i, r in enumerate(after)) + E + "[70;1H" + E + "[?2026l"
stream = mount + keys + typed
if mode == "midframe": stream = stream[stream.index(scroll[20]):]   # a window that begins inside the mount frame
sys.stdout.write(stream)
PY
}

t_anchored_three_question_round_reads() {
    local out got text q1 pin
    text=$(_anchored_stream text); q1=$(_anchored_stream q1)
    (( $(_len "$text") >= 380 && $(_len "$text") <= 450 )) || { echo "the Other text is $(_len "$text") characters, not ~400" >&2; return 1; }
    out=$(_anchored_stream full | python3 "$LIB" dialog); assert_eq "ask" "$out" "the round reads as an AskUserQuestion, not a selector" || return 1
    out=$(_anchored_stream full | python3 "$LIB" questions); assert_eq 3 "$out" "three questions in the tab row" || return 1
    out=$(_anchored_stream full | python3 "$LIB" options)
    assert_eq "kind=ask-single n=4 cursor=3" "$(sed -n 1p <<<"$out")" "single-select, 4 lines, the cursor on the Other line (got: $(sed -n 1p <<<"$out"))" || return 1
    got=$(sed -n 4p <<<"$out" | cut -f4)
    assert_eq "${text// /}" "${got// /}" "the ~400-character text is read back from its three wrapped rows (got: ${got:0:80}…)" || return 1
    assert_eq $'4\t0\t-\tChat about this' "$(sed -n 5p <<<"$out")" "Chat about this stays the last line" || return 1
    pin=$(printf '%s' "$q1" | python3 "$LIB" pin)
    out=$(_anchored_stream full | python3 "$LIB" pinned "$pin"); assert_eq 0 "$?" "the ~230-character question in its box is pinned by its opening (got: ${out:0:60})" || return 1
    out=$(_anchored_stream full | python3 "$LIB" pinned "$q1"); assert_eq 0 "$?" "and by its whole text"
}
run_test "CFG-1390: a 3-question round with a ~400-character Other text over three rows, drawn as anchored diff frames, reads as ask-single with the text" t_anchored_three_question_round_reads

t_anchored_stream_needs_the_mount_frame() {
    # the mechanism behind the live refusals: a window that starts inside the mount frame cannot be read (the rows of that frame
    # land at the wrong place) — the screen tail handed to the renderer must reach back to the dialog's mount (remote-session-lib.sh
    # rs_screen_text, RS_SCREEN_TAIL); it is a refusal either way, never a key into the wrong line
    local rc=0 out
    out=$(_anchored_stream midframe | python3 "$LIB" options 2>/dev/null) || rc=$?
    assert_eq 1 "$rc" "a window from inside the mount frame yields no readable question (got rc $rc: $(sed -n 1p <<<"$out"))" || return 1
    rc=0; _anchored_stream midframe | python3 "$LIB" pinned "$(_anchored_stream q1)" >/dev/null 2>&1 || rc=$?
    assert_eq 2 "$rc" "and no question to pin (2)"
}
run_test "CFG-1390: a window that begins inside the dialog's mount frame is unreadable — why the screen tail must reach the mount" t_anchored_stream_needs_the_mount_frame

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

# ── CFG-1542 S6: content anchors, both binaries (fixtures cc348/ + cc280/, captured 2026-12-16 by tui_probe.py / turns_probe.py) ──
# Claude Code 2.1.341 lower-cased every key hint and 2.1.348 composes them at runtime ("enter to confirm · esc to reject",
# "↑/↓ to navigate · enter to select · esc to cancel", "tab to amend · esc to cancel"); 2.1.339 dropped the "Chat about this"
# row and 2.1.348 draws the picker indented ("  ❯ 1. …", "Ask · <header>", "Type something else", a `Next` line between the
# questions of a round, a review page without "Ready to submit your answers?"). The classifier anchors on CONTENT (the dialog's
# own words, the picker's structure) and on the SHAPE of a hint row — never on an exact hint string.
FX348="$REPO_ROOT/setup/tests/fixtures/cc348"
FX280="$REPO_ROOT/setup/tests/fixtures/cc280"
_dialog_of() { python3 "$LIB" dialog < "$1" 2>/dev/null || echo "none"; }

t_s6_dialog_names_348() {
    local f want
    for f in trust nested-trust worktree-trust; do assert_eq folder-trust "$(_dialog_of "$FX348/$f.txt")" "cc348/$f: the trust dialog (incl. the 2.1.341 repository variant)" || return 1; done
    for f in mcp-server worktree-mcp-server mcp-checklist; do assert_eq mcp-server "$(_dialog_of "$FX348/$f.txt")" "cc348/$f: MCP approval, single and checklist" || return 1; done
    assert_eq external-imports "$(_dialog_of "$FX348/external-imports.txt")" "cc348: imports" || return 1
    assert_eq auto-nudge "$(_dialog_of "$FX348/auto-nudge.txt")" "cc348: the 2.1.348 auto-default nudge is named, not a bare selector" || return 1
    assert_eq login "$(_dialog_of "$FX348/login.txt")" "cc348: /login selector by its content" || return 1
    assert_eq theme "$(_dialog_of "$FX348/theme.txt")" "cc348: the first-run theme picker by its content" || return 1
    assert_eq permission "$(_dialog_of "$FX348/permission-bash.txt")" "cc348: a Bash permission prompt ('Do you want to proceed?')" || return 1
    for f in ask-single ask-two-single ask-multi ask-multi-on-other ask-multi-on-submit ask-two-multi ask-two-multi-on-next ask-review; do
        assert_eq ask "$(_dialog_of "$FX348/$f.txt")" "cc348/$f: an AskUserQuestion page is up" || return 1
    done
    for f in prompt context mode-default; do assert_eq none "$(_dialog_of "$FX348/$f.txt")" "cc348/$f: no dialog (exit 1)" || return 1; done
}
run_test "S6: dialog names every 2.1.348 fixture by content — trust/MCP/imports/auto-nudge/login/theme/permission/ask, none at the prompt" t_s6_dialog_names_348

t_s6_dialog_names_280() {
    local f
    for f in trust nested-trust worktree-trust; do assert_eq folder-trust "$(_dialog_of "$FX280/$f.txt")" "cc280/$f" || return 1; done
    for f in mcp-server worktree-mcp-server mcp-checklist; do assert_eq mcp-server "$(_dialog_of "$FX280/$f.txt")" "cc280/$f" || return 1; done
    assert_eq external-imports "$(_dialog_of "$FX280/external-imports.txt")" "cc280: imports" || return 1
    assert_eq login "$(_dialog_of "$FX280/login.txt")" "cc280: /login by content (was 'selector')" || return 1
    assert_eq theme "$(_dialog_of "$FX280/theme.txt")" "cc280: theme picker by content" || return 1
    assert_eq permission "$(_dialog_of "$FX280/permission-bash.txt")" "cc280: the same permission prompt" || return 1
    assert_eq ask "$(_dialog_of "$FX280/ask-single.txt")" "cc280: the picker" || return 1
    assert_eq ask "$(_dialog_of "$FX280/ask-review.txt")" "cc280: the review page is an AskUserQuestion page that is up (as on 2.1.348, which draws a hint under it)" || return 1
    assert_eq ask "$(_dialog_of "$FX/14-ask-review.raw")" "cfg1023/14: the same from the raw log" || return 1
    for f in prompt context mode-default; do assert_eq none "$(_dialog_of "$FX280/$f.txt")" "cc280/$f: none" || return 1; done
    assert_eq selector "$(printf '  ❯ Yes\n    No\n  enter to confirm · esc to cancel\n' | python3 "$LIB" dialog 2>/dev/null || echo none)" "an option list under a lower-cased hint with no content anchor: a bare selector, as before" || return 1
    local src; src=$(grep -c -E '^GUIDES = |^GUIDE_RE = |^ASK_READY = ' "$LIB")
    assert_eq 0 "$src" "the exact-hint anchors (GUIDES / GUIDE_RE / ASK_READY) are gone from the lib: content and shape only"
}
run_test "S6: 2.1.280 keeps working on the same names, login/permission/theme now named; no exact-hint anchor left in the lib" t_s6_dialog_names_280

t_s6_options_348_approval() {
    local got
    got=$(python3 "$LIB" options < "$FX348/trust.txt")
    assert_eq "kind=single n=2 cursor=1" "$(sed -n 1p <<<"$got")" "cc348 trust: two options (got: $got)" || return 1
    assert_eq $'2\t0\t-\tYes, I trust this folder' "$(sed -n 3p <<<"$got")" "option 2" || return 1
    got=$(python3 "$LIB" options < "$FX348/nested-trust.txt")
    assert_eq $'2\t0\t-\tYes, I trust this folder and its repository' "$(sed -n 3p <<<"$got")" "the repository variant's option 2" || return 1
    got=$(python3 "$LIB" options < "$FX348/mcp-server.txt")
    assert_eq "kind=single n=3 cursor=3" "$(sed -n 1p <<<"$got")" "cc348 MCP server: three options, cursor on the last (got: $got)" || return 1
    got=$(python3 "$LIB" options < "$FX348/mcp-checklist.txt")
    assert_eq "kind=checklist n=3 cursor=1" "$(sed -n 1p <<<"$got")" "cc348 MCP checklist ('space to select · esc to reject all') (got: $got)" || return 1
    assert_eq $'3\t0\t1\tprobe-fake-c' "$(sed -n 4p <<<"$got")" "box 3 ticked" || return 1
    got=$(python3 "$LIB" options < "$FX348/external-imports.txt")
    assert_eq "kind=single n=2 cursor=1" "$(sed -n 1p <<<"$got")" "cc348 imports (got: $got)" || return 1
    got=$(python3 "$LIB" options < "$FX348/auto-nudge.txt")
    assert_eq "kind=single n=2 cursor=1" "$(sed -n 1p <<<"$got")" "cc348 auto-nudge: readable as a single (got: $got)" || return 1
    assert_eq $'2\t0\t-\tNo, keep manual mode' "$(sed -n 3p <<<"$got")" "its option 2" || return 1
    for f in "$FX348/permission-bash.txt" "$FX280/permission-bash.txt"; do
        got=$(python3 "$LIB" options < "$f")
        assert_eq "kind=numbered n=4 cursor=1" "$(sed -n 1p <<<"$got")" "$(basename "$(dirname "$f")") permission prompt: numbered, never an approval 'single' (got: $got)" || return 1
    done
    got=$(python3 "$LIB" options < "$FX348/login.txt")
    assert_eq "kind=numbered n=3 cursor=1" "$(sed -n 1p <<<"$got")" "cc348 login: numbered (got: $got)" || return 1
    local rc=0; python3 "$LIB" options < "$FX348/theme.txt" >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "the theme picker's options are never read (a navigate picker the parser does not know: refused, not guessed)"
}
run_test "S6: options on the 2.1.348 approval dialogs — single, checklist, numbered pickers; theme refused" t_s6_options_348_approval

t_s6_options_ask_348() {
    local got
    got=$(python3 "$LIB" options < "$FX348/ask-single.txt")
    assert_eq "kind=ask-single n=4 cursor=1" "$(sed -n 1p <<<"$got")" "cc348 one-question single: four numbered lines, no Chat row (got: $got)" || return 1
    assert_eq $'2\t0\t-\tThe AFOS slot (Recommended)' "$(sed -n 3p <<<"$got")" "option 2, its description no option" || return 1
    assert_eq $'4\t0\t-\tType something else' "$(sed -n 5p <<<"$got")" "4 is the automatic Other" || return 1
    assert_eq "1" "$(python3 "$LIB" questions < "$FX348/ask-single.txt")" "one question (header 'Ask · Route')" || return 1
    assert_eq "Q-TURNS: which route carries this answer?" "$(python3 "$LIB" question < "$FX348/ask-single.txt")" "its text" || return 1
    got=$(python3 "$LIB" options < "$FX348/ask-two-single.txt")
    assert_eq "kind=ask-single n=4 cursor=1" "$(sed -n 1p <<<"$got")" "a round's first question (tab row 'Ask  Route   Colours   Submit') (got: $got)" || return 1
    assert_eq "2" "$(python3 "$LIB" questions < "$FX348/ask-two-single.txt")" "two questions in the tab row" || return 1
    assert_eq "Q-CAP-1: which route carries this answer?" "$(python3 "$LIB" question < "$FX348/ask-two-single.txt")" "the first question's text" || return 1
    got=$(python3 "$LIB" options < "$FX348/ask-multi.txt")
    assert_eq "kind=ask-multi n=4 cursor=1" "$(sed -n 1p <<<"$got")" "cc348 one-question multiSelect (got: $got)" || return 1
    assert_eq $'1\t1\t0\tRed' "$(sed -n 2p <<<"$got")" "boxes start unticked" || return 1
    assert_eq $'4\t0\t0\tType something else' "$(sed -n 5p <<<"$got")" "the Other has a box" || return 1
    got=$(python3 "$LIB" options < "$FX348/ask-multi-on-other.txt")
    assert_eq "kind=ask-multi n=4 cursor=4" "$(sed -n 1p <<<"$got")" "cursor on the Other line (hint gains ctrl+g) (got: $got)" || return 1
    assert_eq $'1\t0\t1\tRed' "$(sed -n 2p <<<"$got")" "Red ticked after Space" || return 1
    got=$(python3 "$LIB" options < "$FX348/ask-multi-on-submit.txt")
    assert_eq "kind=ask-multi n=4 cursor=action" "$(sed -n 1p <<<"$got")" "cursor on Submit reads cursor=action (got: $got)" || return 1
    got=$(python3 "$LIB" options < "$FX348/ask-two-multi.txt")
    assert_eq "kind=ask-multi n=4 cursor=1" "$(sed -n 1p <<<"$got")" "a round's multiSelect page ('Next' instead of Submit) (got: $got)" || return 1
    assert_eq "2" "$(python3 "$LIB" questions < "$FX348/ask-two-multi.txt")" "still two questions (answered tabs carry ✔)" || return 1
    assert_eq "Q-CAP-2: which colours?" "$(python3 "$LIB" question < "$FX348/ask-two-multi.txt")" "the second question's text" || return 1
    got=$(python3 "$LIB" options < "$FX348/ask-two-multi-on-next.txt")
    assert_eq "kind=ask-multi n=4 cursor=action" "$(sed -n 1p <<<"$got")" "cursor on Next reads cursor=action (got: $got)" || return 1
    got=$(python3 "$LIB" options < "$FX348/ask-review.txt")
    assert_eq "kind=ask-review n=2 cursor=1" "$(sed -n 1p <<<"$got")" "the 2.1.348 review page (no 'Ready to submit' line): Submit answers / Cancel (got: $got)" || return 1
    assert_eq $'1\t1\t-\tSubmit answers' "$(sed -n 2p <<<"$got")" "option 1" || return 1
    got=$(sed -e 's/^  ❯ 4\. \[ \] Type something else$/  ❯ 4. [✔] a long typed answer that/' -e '/a long typed answer that/a\           wraps onto a second row' \
          "$FX348/ask-multi-on-other.txt" | python3 "$LIB" options)
    assert_eq $'4\t1\t1\ta long typed answer that wraps onto a second row' "$(sed -n 5p <<<"$got")" "a typed Other text wrapped over two rows reads whole (no Chat row below it)"
}
run_test "S6: options/questions/question on the 2.1.348 AskUserQuestion pages — single, round, multiSelect, Other, Next/Submit, review" t_s6_options_ask_348

t_s6_options_280_parity() {
    local got
    got=$(python3 "$LIB" options < "$FX280/ask-single.txt")
    assert_eq "kind=ask-single n=5 cursor=1" "$(sed -n 1p <<<"$got")" "cc280 picker: five lines with the Chat row (got: $got)" || return 1
    assert_eq $'5\t0\t-\tChat about this' "$(sed -n 6p <<<"$got")" "Chat about this still read on 2.1.280" || return 1
    got=$(python3 "$LIB" options < "$FX280/ask-review.txt")
    assert_eq "kind=ask-review n=2 cursor=1" "$(sed -n 1p <<<"$got")" "cc280 review page (got: $got)" || return 1
    got=$(python3 "$LIB" options < "$FX280/mcp-checklist.txt")
    assert_eq "kind=checklist n=3 cursor=1" "$(sed -n 1p <<<"$got")" "cc280 checklist (got: $got)" || return 1
    got=$(python3 "$LIB" options < "$FX280/login.txt")
    assert_eq "kind=numbered n=3 cursor=1" "$(sed -n 1p <<<"$got")" "cc280 login numbered (got: $got)" || return 1
    assert_eq "2" "$(python3 "$LIB" questions < "$FX280/ask-review.txt")" "the review page's tab row still counts two questions"
}
run_test "S6: the 2.1.280 captures of the same scenarios read as before (Chat row, review page, checklist, login)" t_s6_options_280_parity

# CFG-1752: `workflow` — the screen shows Claude Code waiting for a dynamic workflow it has handed the prompt back from: the wait
# line ("Waiting for N dynamic workflow(s) to finish"), an input box (`❯` under a rule) drawn, and no spinner hint ("esc to
# interrupt": a turn runs). The fixture is COMPOSED from the 2026-12-24 measurement (fixtures/cfg1752/README.md); the other screens
# here are real captures.
FX1752="$REPO_ROOT/setup/tests/fixtures/cfg1752"
t_workflow_wait() {
    local out rc=0
    out=$(python3 "$LIB" workflow < "$FX1752/workflow-wait.txt") || rc=$?
    assert_eq 0 "$rc" "the composed workflow-wait screen: 0 (out: $out)"
    assert_contains "$out" "Waiting for 1 dynamic workflow to finish" "prints the wait line"
    rc=0; python3 "$LIB" workflow < "$FX348/prompt.txt" >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "the plain 2.1.348 prompt: 1"
    rc=0; python3 "$LIB" workflow < "$FX348/permission-bash.txt" >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "a permission dialog: 1"
    rc=0; sed 's/^● Starting.*/✻ Cogitating… (esc to interrupt · 4s · ↓ 120 tokens)/' "$FX1752/workflow-wait.txt" | python3 "$LIB" workflow >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "the wait line beside a spinner hint (a turn runs): 1"
    rc=0; grep -v '^❯' "$FX1752/workflow-wait.txt" | python3 "$LIB" workflow >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "no input box drawn: 1"
    rc=0; sed 's/1 dynamic workflow/3 dynamic workflows/' "$FX1752/workflow-wait.txt" | python3 "$LIB" workflow >/dev/null 2>&1 || rc=$?
    assert_eq 0 "$rc" "several workflows: 0"
}
run_test "CFG-1752: workflow — the wait line at an idle input box, no spinner hint; the prompt, a dialog, a spinner, no box → 1" t_workflow_wait

# M2 (the CFG-1752 review): a RUNNING turn's screen — the status row carries "esc to interrupt" and the spinner line a running timer
# ("✽ Orchestrating… (23m 23s · ↓ 13.5k tokens · thought for 5s)"); either alone refuses. The wait line must stand within 6 rows
# above the box it vouches for: one scrolled far up is an old line, not this prompt's state.
R80="────────────────────────────────────────────────────────────────────────────────"
t_workflow_running_turn_and_scroll() {
    local rc=0 i
    python3 "$LIB" workflow < "$FX1752/running-turn-cc348.txt" >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "the running-turn screen (4 background tasks · esc to interrupt, a spinner with a timer): 1"
    rc=0; python3 "$LIB" workflow < "$FX1752/running-turn-cc348-real.txt" >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "a REAL 2.1.348 running-turn capture (bottom rows, labels genericized): 1"
    rc=0; python3 "$LIB" dialog < "$FX1752/running-turn-cc348-real.txt" >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "the real running-turn capture shows no dialog (the status row's 'esc to interrupt' is no selector hint): 1"
    rc=0; printf '%s\n' "✻ Waiting for 1 dynamic workflow to finish" "✽ Orchestrating… (23m 23s · ↓ 13.5k tokens · thought for 5s)" "$R80" "❯" "$R80" "  ⏵⏵ auto mode on (shift+tab to cycle)" \
        | python3 "$LIB" workflow >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "a spinner line with a running timer, no esc hint anywhere: 1"
    rc=0; printf '%s\n' "✻ Waiting for 1 dynamic workflow to finish" "✶ Cogitating… (4s)" "$R80" "❯" "$R80" | python3 "$LIB" workflow >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "the shortest spinner form (verb… (Ns)): 1"
    rc=0; { echo "✻ Waiting for 1 dynamic workflow to finish"; for i in 1 2 3 4 5 6 7; do echo "● step $i"; done; printf '%s\n' "$R80" "❯" "$R80" "  ⏵⏵ auto mode on (shift+tab to cycle)"; } \
        | python3 "$LIB" workflow >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "the wait line 9 rows above the box (scrolled up): 1"
    rc=0; { echo "✻ Waiting for 1 dynamic workflow to finish"; for i in 1 2 3 4; do echo "● step $i"; done; printf '%s\n' "$R80" "❯" "$R80" "  ⏵⏵ auto mode on (shift+tab to cycle)"; } \
        | python3 "$LIB" workflow >/dev/null 2>&1 || rc=$?
    assert_eq 0 "$rc" "the wait line 6 rows above the box: 0"
    rc=0; printf '%s\n' "✻ Waiting for 1 dynamic workflow to finish" "$R80" "❯" "$R80" "  ⏵⏵ auto mode on (shift+tab to cycle)" "  ◯ backlog-sweep-1  ▰▰▰▱▱ 1/2 · 55m50s · ↓ 340.3k tokens" \
        | python3 "$LIB" workflow >/dev/null 2>&1 || rc=$?
    assert_eq 0 "$rc" "the real wait screen's row order (the wait line right above the rule, the progress row under the status row): 0"
}
run_test "CFG-1752 M2: a running turn (esc hint or a spinner timer) → 1; the wait line must stand within 6 rows above the box" t_workflow_running_turn_and_scroll

# CFG-1756 (the user 2026-12-24 19:1x: "in afos console mode it looks too similar to idling"): `workflow` prints, after the wait
# line, ONE JSON line — what the screen says about the wait: the count from the wait line and, from the progress row
# ("◯ <name>  ▰▰▱▱ 1/2 · 55m50s · ↓ 340.3k tokens"), the workflow's name, its phase of phases, its runtime and tokens. A field the
# screen does not show is null; nothing is invented.
t_workflow_detail() {
    local out js
    out=$(python3 "$LIB" workflow < "$FX1752/workflow-wait.txt")
    assert_eq "✻ Waiting for 1 dynamic workflow to finish" "$(sed -n 1p <<<"$out")" "line 1: the wait line as before"
    js=$(sed -n 2p <<<"$out")
    assert_eq '{"kind": "workflow", "count": 1, "name": "backlog-sweep-1", "phase": 1, "phases": 2, "runtime": "55m50s", "tokens": "340.3k"}' "$js" "line 2: the progress row parsed (got: $js)"
    js=$(printf '%s\n' "✻ Waiting for 1 dynamic workflow to finish" "$R80" "❯" "$R80" "  ⏵⏵ auto mode on (shift+tab to cycle)" | python3 "$LIB" workflow | sed -n 2p)
    assert_eq '{"kind": "workflow", "count": 1, "name": null, "phase": null, "phases": null, "runtime": null, "tokens": null}' "$js" "no progress row: nulls, nothing invented (got: $js)"
    js=$(printf '%s\n' "✻ Waiting for 2 dynamic workflows to finish" "$R80" "❯" "$R80" "  ⏵⏵ auto mode on (shift+tab to cycle)" "  ◯ nightly-sweep-1  ▰▱▱▱▱ 1/3 · 1h2m5s" "  ◯ other-wf  ▰▰▰▰▱ 4/5 · 3m1s · ↓ 12k tokens" \
        | python3 "$LIB" workflow | sed -n 2p)
    assert_eq '{"kind": "workflow", "count": 2, "name": "nightly-sweep-1", "phase": 1, "phases": 3, "runtime": "1h2m5s", "tokens": null}' "$js" "two workflows: the count, the first row (got: $js)"
    js=$(sed 's/◯ backlog-sweep-1  ▰▰▰▱▱ 1\/2 · 55m50s · ↓ 340.3k tokens/◯ my sweep  ▰▰▱▱ 2\/2 · 4s/' "$FX1752/workflow-wait.txt" | python3 "$LIB" workflow | sed -n 2p)
    assert_eq '{"kind": "workflow", "count": 1, "name": "my sweep", "phase": 2, "phases": 2, "runtime": "4s", "tokens": null}' "$js" "a name with a space, no tokens (got: $js)"
}
run_test "CFG-1756: workflow — line 2 is the wait's JSON: count, name, phase/phases, runtime, tokens from the progress row" t_workflow_detail

# CFG-1768 (the user 2026-12-25: "afos commands must be on same level as direct console commands"): `autodeny` — Claude Code's
# auto-mode classifier refused a call. Mid-turn the REAL 2.1.348 screen (fixtures/cfg1768/autodeny-turn.txt, genericized) shows the
# indicator right above the input box: `bash blocked by auto mode · /permissions · Auto mode: [Destructive or Unwanted Act…`; the
# end-of-turn approval prompt (autodeny-dialog.txt) is COMPOSED (fixtures/cfg1768/README.md) and named `auto-deny` by `dialog`.
FX1768="$REPO_ROOT/setup/tests/fixtures/cfg1768"
t_autodeny_turn() {
    local out rc=0
    out=$(python3 "$LIB" autodeny < "$FX1768/autodeny-turn.txt") || rc=$?
    assert_eq 0 "$rc" "the real mid-turn capture: 0 (out: $out)"
    assert_eq '{"kind": "autodeny", "where": "turn", "tool": "bash", "reason": "Destructive or Unwanted Act…", "detail": null, "what": null, "line": "bash blocked by auto mode · /permissions · Auto mode: [Destructive or Unwanted Act…"}' \
        "$out" "the indicator as JSON: where turn, the tool, the reason as cut by the terminal, the row itself"
    rc=0; python3 "$LIB" dialog < "$FX1768/autodeny-turn.txt" >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "a running turn with the indicator is NO dialog (dialog exit 1) — the indicator row never names one"
    rc=0; python3 "$LIB" workflow < "$FX1768/autodeny-turn.txt" >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "and no workflow wait"
    rc=0; python3 "$LIB" options < "$FX1768/autodeny-turn.txt" >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "and no options"
    rc=0; python3 "$LIB" autodeny < "$FX1752/running-turn-cc348-real.txt" >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "a real running turn without the indicator: 1"
    rc=0; python3 "$LIB" autodeny < "$FX348/prompt.txt" >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "the prompt screen: 1"
    rc=0; python3 "$LIB" autodeny < "$FX348/permission-bash.txt" >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "a permission dialog is not an auto-mode refusal: 1"
    # the indicator scrolled far above the box is an old line
    rc=0; { sed -n '1,/^   *bash blocked/p' "$FX1768/autodeny-turn.txt"; printf '%s\n' "" "" "" "" "" "" "" "● later"; sed -n '/^──/,$p' "$FX1768/autodeny-turn.txt"; } | python3 "$LIB" autodeny >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "the indicator more than 6 rows above the box: an old line, 1"
}
run_test "CFG-1768: autodeny — the REAL mid-turn indicator above the input box as JSON; no dialog, workflow or options read off it" t_autodeny_turn

t_autodeny_dialog_composed() {
    local out rc=0
    assert_eq auto-deny "$(_dialog_of "$FX1768/autodeny-dialog.txt")" "the composed approval prompt is named auto-deny by its header" || return 1
    out=$(python3 "$LIB" options < "$FX1768/autodeny-dialog.txt") || rc=$?
    assert_eq 0 "$rc" "options read" || return 1
    assert_eq "kind=numbered n=3 cursor=1" "$(sed -n 1p <<<"$out")" "a numbered single-choice picker, the cursor on 1" || return 1
    assert_eq $'3\t0\t-\t3. No' "$(sed -n 4p <<<"$out")" "option 3" || return 1
    rc=0; out=$(python3 "$LIB" autodeny < "$FX1768/autodeny-dialog.txt") || rc=$?
    assert_eq 0 "$rc" "autodeny on the dialog: 0 (out: $out)" || return 1
    assert_eq '{"kind": "autodeny", "where": "dialog", "tool": "Bash", "reason": "Destructive or Unwanted Action", "detail": "The command deletes a directory recursively.", "what": "rm -rf build/", "line": "Bash command blocked by auto mode"}' \
        "$out" "where dialog: the tool, the whole reason, its detail, the call" || return 1
    # fail safe: the same shape with another header is no auto-deny — a bare selector, which AFOS never answers by key
    assert_eq selector "$(sed 's/^ Bash command blocked by auto mode$/ Something else came up/' "$FX1768/autodeny-dialog.txt" | python3 "$LIB" dialog 2>/dev/null || echo none)" \
        "an unknown header over a numbered list: selector, never auto-deny" || return 1
    rc=0; sed 's/^ Bash command blocked by auto mode$/ Something else came up/' "$FX1768/autodeny-dialog.txt" | python3 "$LIB" autodeny >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "and autodeny answers 1 on it"
    # the permission dialog's own question wins when both words are on screen: it is Claude Code's permission dialog, not this one
    assert_eq permission "$(sed 's/^ Do you want to allow it?$/ Do you want to proceed?/' "$FX1768/autodeny-dialog.txt" | python3 "$LIB" dialog 2>/dev/null || echo none)" \
        "'Do you want to proceed?' under the header: the permission dialog (its hook holds it for AFOS)"
}
run_test "CFG-1768: the COMPOSED auto-deny approval prompt: dialog → auto-deny, options numbered, autodeny → tool/reason/call; an unknown header is a selector" t_autodeny_dialog_composed

# CFG-1768 review F1: `auto-deny` is named by the refusal HEADER's shape alone (`<Tool> command blocked by auto mode`, DENY_HEAD) — never
# by the words "blocked by auto mode" inside prose: the model's own answer about a refusal, a question that mentions auto mode.
t_autodeny_prose_never_names_the_dialog() {
    local rc=0 got
    # (a) an idle prompt (the REAL cc348 prompt screen) whose last answer SAYS a call was blocked: no dialog, no refusal
    got=$({ sed -n '1,9p' "$FX348/prompt.txt"; printf '%s\n' "● The rm call was blocked by auto mode, so I stopped."; sed -n '/^──/,$p' "$FX348/prompt.txt"; } \
        | python3 "$LIB" dialog 2>/dev/null || echo none)
    assert_eq none "$got" "prose about a refusal above an idle box names no dialog (got: $got)" || return 1
    rc=0; { sed -n '1,9p' "$FX348/prompt.txt"; printf '%s\n' "● The rm call was blocked by auto mode, so I stopped."; sed -n '/^──/,$p' "$FX348/prompt.txt"; } \
        | python3 "$LIB" autodeny >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "and autodeny answers 1 on it" || return 1
    # (b) the REAL cc348 picker with its `Ask · Route` header scrolled off and auto mode named in the question text: a picker, as
    # before this commit — never the refusal's dialog (a key into it would answer his question with the wrong option)
    got=$(sed -e '1,/^  Ask · Route$/d' -e 's/^  Q-TURNS: which route carries this answer?$/  Q-TURNS: the call was blocked by auto mode — which route carries this answer?/' "$FX348/ask-single.txt" \
        | python3 "$LIB" dialog 2>/dev/null || echo none)
    assert_eq ask "$got" "a picker whose question names auto mode, header scrolled off: ask (got: $got)" || return 1
    rc=0; sed -e '1,/^  Ask · Route$/d' -e 's/^  Q-TURNS: which route carries this answer?$/  Q-TURNS: the call was blocked by auto mode — which route carries this answer?/' "$FX348/ask-single.txt" \
        | python3 "$LIB" autodeny >/dev/null 2>&1 || rc=$?
    assert_eq 1 "$rc" "and autodeny answers 1 on it" || return 1
    # the header shape itself still names it, with or without the word `command`
    got=$(sed 's/^ Bash command blocked by auto mode$/ Bash blocked by auto mode/' "$FX1768/autodeny-dialog.txt" | python3 "$LIB" dialog 2>/dev/null || echo none)
    assert_eq auto-deny "$got" "the bare header `Bash blocked by auto mode` names it (got: $got)"
}
run_test "CFG-1768 F1: 'blocked by auto mode' in prose (an answer at an idle prompt, a question text) never names the auto-deny dialog — the header's shape does" t_autodeny_prose_never_names_the_dialog

# CFG-1768 review round: the lib under the fleet's 600-line line — the terminal renderer lives in lib-rs-render.py beside it, loaded by
# file (python3 -I puts neither the script's directory nor the cwd on sys.path), and every verb still renders from any cwd.
RENDER="$REPO_ROOT/setup/scripts/lib-rs-render.py"
t_structure_split() {
    local n got want
    assert_file_exists "$RENDER" "the renderer module beside the lib" || return 1
    n=$(wc -l < "$LIB" | tr -d ' '); [[ "$n" -le 600 ]]; assert_eq 0 $? "lib-rs-screen.py under 600 lines ($n)" || return 1
    n=$(wc -l < "$RENDER" | tr -d ' '); [[ "$n" -le 600 ]]; assert_eq 0 $? "lib-rs-render.py under 600 lines ($n)" || return 1
    want=$(python3 "$LIB" render < "$FX/01-trust.raw")
    got=$(env -C /tmp python3 -I "$LIB" render < "$FX/01-trust.raw")
    assert_eq "$want" "$got" "render from another cwd under -I: the sibling is found by the lib's own path" || return 1
    got=$(env -C /tmp python3 -I "$LIB" dialog < "$FX348/permission-bash.txt")
    assert_eq permission "$got" "and a verb that needs the renderer's read_input too"
    got=$(python3 -I -c 'import importlib.util, sys
spec = importlib.util.spec_from_file_location("rs_screen", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
print(len(m.render("a\r\nb")), callable(m.read_input), m.dialog(["x"]))' "$LIB")
    assert_eq "2 True None" "$got" "loaded as a module by file (tui_probe.py, held-lib): render and read_input are still the lib's names"
}
run_test "structure: lib-rs-screen.py and lib-rs-render.py each under 600 lines; render works from any cwd under -I and as an imported module" t_structure_split

suite_summary
