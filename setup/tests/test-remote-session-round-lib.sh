#!/usr/bin/env bash
# Tests for the driver's `answer-all` action (remote-session.sh + remote-session-round-lib.sh rs_answer_round) — CFG-1283:
# answer a WHOLE AskUserQuestion round (1–4 questions, the console's tab row) in another session, every answer pinned to
# its question's text, and only on the user's explicit order.
#
# The target is a fixture /proc pid whose tmux pane is a fake: `send-keys` drives a multi-question AskUserQuestion simulator
# and `capture-pane` prints its screen in Claude Code 2.1.280's layout, as captured at the console 2026-11-27/28
# (setup/tests/fixtures/cfg1023/08-15 and 16-23, docs/research/cfg1023-dialog-captures-2026-11-27.md 7-18):
#   tab row `←  ☐ Single  ☐ Multi  ✔ Submit  →` (`☒` once a question is answered; a ONE-question single-select has a lone
#   ` ☐ Header` line instead), the question, `1. …` options each with a description line, `Type something.`, a rule, `Chat
#   about this`, the guide; a multiSelect has `[ ]` boxes and a `Submit` line between `Type something` and `Chat about this`.
#   Enter on a single-select option (or on a multiSelect's Submit) records the answer and moves to the NEXT question; after
#   the last one the review page (`Ready to submit your answers?` / `1. Submit answers` / `2. Cancel`) — a one-question
#   single-select submits at once instead (fixture 17). Enter on `1. Submit answers` answers the round.
# Flags in $ASK: stuck (keys do nothing), noadvance (Enter on an option records nothing and stays), qchange2 (question 2's
# text differs from what the caller pinned), skipto2 (the console already sits on question 2, question 1 answered there),
# approval (the folder-trust dialog is on screen instead), reviewstick (Enter on the review page does nothing).
# $ASK/keys: every key or TEXT:<text>, one per line.
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/lib-remote-session-fixture.sh"
suite_header "remote-session.sh answer-all (CFG-1283: a whole AskUserQuestion round)"

# q_setup <spec>... — a claude pid at a multi-question AskUserQuestion in fake tmux pane %9. Each <spec> is
# "<single|multi>:<Header>:<question text>:<opt1>,<opt2>,…" — one per question, in the round's order.
q_setup() {
    a_setup
    ASK="$TEST_TMPDIR/ask"; rm -rf "$ASK"; mkdir -p "$ASK" "$TEST_TMPDIR/fb"; : > "$ASK/keys"; export ASK
    python3 - "$@" > "$ASK/state.json" <<'PY'
import json, sys
qs = []
for spec in sys.argv[1:]:
    kind, header, q, opts = spec.split(":", 3)
    opts = opts.split(",")
    qs.append({"kind": kind, "h": header, "q": q, "opts": opts, "ticked": [0] * (len(opts) + 1), "other": "", "cursor": 1, "ans": None})
print(json.dumps({"qs": qs, "tab": 1, "page": "question", "done": None}))
PY
    cat > "$ASK/sim.py" <<'PY'
import json, os, sys
D = os.environ["ASK"]; F = D + "/state.json"; s = json.load(open(F))
def flag(n): return os.path.exists(D + "/" + n)
N, qs = len(s["qs"]), s["qs"]
if flag("skipto2") and not flag("skipto2.done"):   # the console moved on: question 1 answered there, tab 2 shown
    s["tab"], qs[0]["ans"] = 2, 1; open(D + "/skipto2.done", "w").close(); json.dump(s, open(F, "w"))
if flag("qchange2"): qs[1]["q"] = "Something else?"
cur = qs[s["tab"] - 1] if s["tab"] <= N else qs[-1]; k = len(cur["opts"]); multi = cur["kind"] == "multi"
other, chat = k + 1, k + 2
order = list(range(1, other + 1)) + (["submit"] if multi else []) + [chat]
def record():
    cur["ans"] = ([i + 1 for i in range(other) if cur["ticked"][i]] + ([cur["other"]] if cur["other"] else [])) if multi \
        else (["text", cur["other"]] if cur["cursor"] == other else cur["cursor"])
def advance():
    if flag("noadvance"): return
    if s["tab"] < N: s["tab"] += 1
    elif N == 1 and not multi: s["done"] = [q["ans"] for q in qs]   # a one-question single-select submits at once (fixture 17)
    else: s["page"], s["rcur"] = "review", 1
if sys.argv[1] == "key" and s["done"] is None and not flag("stuck"):
    key, c = sys.argv[2], cur["cursor"]
    if s["page"] == "review":
        if key == "Down": s["rcur"] = 2
        elif key == "Up": s["rcur"] = 1
        elif key == "Enter" and not flag("reviewstick"): s["done"] = [q["ans"] for q in qs] if s["rcur"] == 1 else "CANCEL"
    elif key == "Escape": s["done"] = "DECLINED"          # Esc to cancel: the whole round, 'User declined to answer questions'
    elif key == "Tab": advance()                          # the tab row: the next question without an answer, the review page after the last
    elif key in ("Down", "Up"):
        i = order.index(c) + (1 if key == "Down" else -1)
        cur["cursor"] = order[max(0, min(len(order) - 1, i))]
    elif key == "Space" and multi and c != "submit" and c <= other: cur["ticked"][c - 1] ^= 1
    elif key.startswith("TEXT:") and c == other:
        # Claude Code 2.1.280 takes a read of 64+ bytes as ONE text token (tty-inject.py's measured rule), which the
        # question's text input does not take as typed characters: such a chunk changes nothing (the 2026-12-06 11:38 case)
        if len(key[5:].encode()) < 64:
            cur["other"] += key[5:]
            if multi: cur["ticked"][other - 1] = 1
    elif key == "Enter":
        if c == chat: s["done"] = "CHAT"
        elif multi and c == "submit": record(); advance()
        elif multi: cur["ticked"][c - 1] ^= 1          # Enter on a box toggles it in Claude Code
        else: record(); advance()
    json.dump(s, open(F, "w")); sys.exit(0)
def wrap(text, width=60):   # Claude Code's text input is at most 60 columns wide: a longer text wraps onto further rows
    words, rows, line = text.split(" "), [], ""
    for w in words:
        if line and len(line) + 1 + len(w) > width: rows.append(line); line = w
        else: line = (line + " " + w) if line else w
    return rows + [line]
BANNER = " ▐▛███▜▌   Claude Code v2.1.280\n  /tmp/proj\n" + "─" * 40 + "\n❯ \n" + "─" * 40 + "\n  ⏵⏵ auto mode on"
if s["done"] is not None:
    print(BANNER); sys.exit(0)
if flag("approval"):
    print("─" * 40 + "\n  Quick safety check: Is this a project you created or one you trust?\n  ❯ No, exit\n"
          "    Yes, I trust this folder\n  Enter to confirm · Esc to cancel"); sys.exit(0)
def tabrow():
    return "←  " + "  ".join(("☒ " if q["ans"] is not None else "☐ ") + q["h"] for q in qs) + "  ✔ Submit  →"
def shown(q):
    a = q["ans"]
    if isinstance(a, list) and a and a[0] == "text": return a[1]
    if isinstance(a, list): return ", ".join(q["opts"][i - 1] if isinstance(i, int) else i for i in a if not (isinstance(i, int) and i > len(q["opts"])))
    return q["opts"][a - 1] if isinstance(a, int) else ""
if s["page"] == "review":   # only the answered questions are listed; a warning when some are not (bin/claude.exe, CC 2.1.280)
    out = [tabrow(), "Review your answers"] + ([" You have not answered all questions"] if any(q["ans"] is None for q in qs) else [])
    out += sum([[" ● " + q["q"], "   → " + shown(q)] for q in qs if q["ans"] is not None], [])
    out += ["Ready to submit your answers?", "❯ 1. Submit answers\n  2. Cancel" if s["rcur"] == 1 else "  1. Submit answers\n❯ 2. Cancel"]
    print("\n".join(out)); sys.exit(0)
c = cur["cursor"]
def mark(p): return "❯ " if c == p else "  "
out = [tabrow() if (N > 1 or multi) else " ☐ " + cur["h"], cur["q"]]
if multi:
    for i, o in enumerate(cur["opts"], 1):
        out += [mark(i) + "%d. [%s] %s" % (i, "✔" if cur["ticked"][i - 1] else " ", o), "         about " + o]
    rows = wrap(cur["other"]) if cur["other"] else ["Type something"]
    out.append(mark(other) + "%d. [%s] %s" % (other, "✔" if cur["ticked"][other - 1] else " ", rows[0]))
    out += ["         " + r for r in rows[1:]]
    out.append(("   ❯ " if c == "submit" else "     ") + "Submit")
else:
    for i, o in enumerate(cur["opts"], 1):
        out += [mark(i) + "%d. %s" % (i, o), "     about " + o]
    rows = wrap(cur["other"]) if cur["other"] else ["Type something."]
    out.append(mark(other) + "%d. %s" % (other, rows[0]))
    out += ["     " + r for r in rows[1:]]
out += ["─" * 40, mark(chat) + "%d. Chat about this" % chat,
        "Enter to select · " + ("Tab/Arrow keys" if N > 1 else "↑/↓") + " to navigate · " + ("ctrl+g to edit in VS Code · " if c == other else "") + "Esc to cancel"]
print("\n".join(out))
PY
    cat > "$TEST_TMPDIR/fb/tmux" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  display)      cat "$ASK/pane-tty" ;;
  capture-pane) python3 "$ASK/sim.py" show ;;
  send-keys)    [[ "$4" == -l && "$5" == -- ]] && set -- "${@:1:4}" "${@:6}"; if [[ "$4" == -l ]]; then echo "TEXT:$5" >> "$ASK/keys"; python3 "$ASK/sim.py" key "TEXT:$5"; exit 0; fi
                echo "$4" >> "$ASK/keys"; python3 "$ASK/sim.py" key "$4" ;;
esac
EOF
    chmod +x "$TEST_TMPDIR/fb/tmux"
    Q_PID=$(a_spawn claude /dev/pts/42 /tmp/proj claude)
    printf '{"pid":%s,"sessionId":"sid-%s","cwd":"/tmp/proj","status":"waiting"}\n' "$Q_PID" "$Q_PID" > "$CC/sessions/$Q_PID.json"
    printf 'TMUX_PANE=%%9\0' > "$PROC/$Q_PID/environ"; echo /dev/pts/42 > "$ASK/pane-tty"
}
q_teardown() { unset ASK; a_teardown; }
# q_run <driver args after the pid> — the driver's main on Q_PID, its keys going to the fake pane (waits as in
# test-remote-session-answer.sh: 2 s, bash's whole-second SECONDS)
q_run() {
    ( source "$RS"; RS_TMUX="$TEST_TMPDIR/fb/tmux" RS_ANSWER_STEP_WAIT=2 RS_ANSWER_GONE_WAIT=2 RS_ANSWER_POLL=0.05
      RS_START_PID=1 main "$Q_PID" "$@" 2>&1 )
}
q_keys() { paste -sd' ' "$ASK/keys"; }
q_done() { python3 -c 'import json,os; print(json.load(open(os.environ["ASK"]+"/state.json"))["done"])'; }
q_ans()  { python3 -c 'import json,os,sys; print(json.load(open(os.environ["ASK"]+"/state.json"))["qs"][int(sys.argv[1])-1]["ans"])' "$1"; }
ORD=(--ordered "fixture: the user sent these answers" --last-resort "fixture: no hook holds this round")   # CFG-1542 S6: keys only as a labelled last resort
TWO=("single:Single:Capture single?:Alpha,Beta,Gamma" "multi:Multi:Capture multi?:Red,Green,Blue")

# ── the measured flow of fixtures 08–15: a single-select, then a multiSelect with a text, then the review page ────────
t_two_questions() {
    q_setup "${TWO[@]}"
    local out rc; out=$(q_run answer-all q "Capture single?" 2 q "Capture multi?" "1 3" text "hello world" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "answered: $out" || { q_teardown; return 1; }
    assert_eq "Down Enter Space Down Down Space Down TEXT:hello world Down Enter Enter" "$(q_keys)" \
        "Q1: Down, Enter (advances); Q2: tick 1 and 3, the text on Type something, Submit; the review page's Enter" || { q_teardown; return 1; }
    assert_eq "[2, [1, 3, 4, 'hello world']]" "$(q_done)" "the round was submitted with Beta, then Red, Blue and the text (box 4 = the ticked Other)" || { q_teardown; return 1; }
    assert_contains "$out" "option 2 'Beta'" "the report names question 1's pick" || { q_teardown; return 1; }
    assert_contains "$out" "3 'Blue'" "and question 2's boxes"
    q_teardown
}
run_test "two questions (single + multi with text) → each pinned, advanced on Enter, submitted on the review page" t_two_questions

# ── CFG-1390: a ~1,500-character question in a round is pinned by its OPENING (a pin ending in …), whole text or not ──────
LONGQ_FILE="$REPO_ROOT/setup/tests/fixtures/cfg1023/28-long-question-synthetic.txt"
RS_LIB="$REPO_ROOT/setup/scripts/lib-rs-screen.py"
q_set_q() { python3 -c 'import json,os,sys; p=os.environ["ASK"]+"/state.json"; s=json.load(open(p)); s["qs"][int(sys.argv[1])-1]["q"]=sys.argv[2]; json.dump(s, open(p,"w"))' "$1" "$2"; }

t_long_question_in_a_round() {
    local full open out rc
    full=$(python3 "$RS_LIB" norm < "$LONGQ_FILE"); open=$(python3 "$RS_LIB" pin < "$LONGQ_FILE")
    # the long question FIRST: its pin is read before the first key
    q_setup "${TWO[@]}"; q_set_q 1 "$full"
    out=$(q_run answer-all q "$open" 2 q "Capture multi?" "1 3" text "hello world" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "question 1 (~1,500 characters) pinned by its opening, question 2 whole: ${out:0:300}" || { q_teardown; return 1; }
    assert_eq "[2, [1, 3, 4, 'hello world']]" "$(q_done)" "both answers submitted" || { q_teardown; return 1; }
    q_teardown
    # the long question SECOND: its pin is what says the console moved on after question 1's Enter
    q_setup "${TWO[@]}"; q_set_q 2 "$full"
    out=$(q_run answer-all q "Capture single?" 2 q "$open" "1 3" text "hello world" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "question 2 (~1,500 characters) pinned by its opening after the advance: ${out:0:300}" || { q_teardown; return 1; }
    assert_eq "[2, [1, 3, 4, 'hello world']]" "$(q_done)" "both answers submitted" || { q_teardown; return 1; }
    q_teardown
    # the whole text is over the cap: a usage error naming the opening; another question's opening: refused before any key
    q_setup "${TWO[@]}"; q_set_q 1 "$full"
    out=$(q_run answer-all q "$full" 2 q "Capture multi?" 1 "${ORD[@]}"); rc=$?
    assert_eq 2 "$rc" "the whole text is over the 1000-character cap: ${out:0:300}" || { q_teardown; return 1; }
    assert_contains "$out" "opening" "the message says to pin the opening" || { q_teardown; return 1; }
    out=$(q_run answer-all q "${open/sight-to-food/sight-to-feed}" 2 q "Capture multi?" 1 "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "one word changed inside the opening: refused: ${out:0:300}" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed"
    q_teardown
}
run_test "CFG-1390: a ~1,500-character question in a round, first or second, is pinned by its opening; the whole text or a changed opening is refused" t_long_question_in_a_round

# ── CFG-1390 (live 2026-12-09 08:54–08:56): the cfg session's 3-question round (Pulled tab / Put back / Chrome tab) — answer-all
# with a ~400-character text on question 1, decline, chat-about; the live refusals came from the screen read (test-rs-screen.sh)
THREE=("single:Pulled tab:placeholder:Own widget where dropped (Recommended),Pane in the layout"
       "single:Put back:CFG-1393 can a pulled-out tab be put back into the chat's tab row?:Yes drag it back (Recommended),Yes plus a button,No"
       "single:Chrome tab:CFG-1393 a Chrome (docked website) tab pulled out needs its own docked Chrome window following that widget's slot — today one docked window holds every website. OK?:Yes one window per pulled site (Recommended),Snapshot only")
Q3_1="CFG-1393: when you Ctrl-drag a chat tab (session, persona, mail …) out of the chat's tab row, what does it become?"
LONG400="every chat tab stays a chat tab, so it gains an input box that is a duplicate of the primary chat input box, and AFOS knows in which input box I typed for context. So when I type into the chat tab of a separate Chrome widget, AFOS knows I am referring to that Chrome page that is open there. The same holds for a session tab pulled into the fourth column: its box talks to that session only, nothing else."
t_three_question_round_live_shape() {
    local out rc q2="${THREE[1]#*:*:}"; q2="${q2%%:*}"; local q3="${THREE[2]#*:*:}"; q3="${q3%%:*}"
    q_setup "${THREE[@]}"; q_set_q 1 "$Q3_1"
    out=$(q_run answer-all q "$Q3_1" text "$LONG400" q "$q2" 1 q "$q3" 1 "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "the ~400-character text on question 1, picks on 2 and 3: ${out:0:300}" || { q_teardown; return 1; }
    assert_eq "[['text', '$LONG400'], 1, 1]" "$(q_done)" "submitted: the text, then option 1 twice" || { q_teardown; return 1; }
    q_teardown
    q_setup "${THREE[@]}"; q_set_q 1 "$Q3_1"
    out=$(q_run decline question "$Q3_1" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "declined on the 3-question round: ${out:0:300}" || { q_teardown; return 1; }
    assert_eq "DECLINED" "$(q_done)" "Esc declined the round" || { q_teardown; return 1; }
    q_teardown
    q_setup "${THREE[@]}"; q_set_q 1 "$Q3_1"
    out=$(q_run chat-about question "$Q3_1" --ordered "fixture: the user sent these answers"); rc=$?   # CFG-1542 S6: retired as a keystroke
    assert_eq 3 "$rc" "chat-about presses no key any more (Claude Code 2.1.339+ has no 'Chat about this' line): ${out:0:300}" || { q_teardown; return 1; }
    assert_eq "None" "$(q_done)" "the round untouched" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed" || { q_teardown; return 1; }
    assert_contains "$out" "decline" "the refusal names decline + send as the way"
    q_teardown
}
run_test "CFG-1390: the live 3-question round — answer-all with a ~400-character text and decline go through; chat-about is retired (S6)" t_three_question_round_live_shape

t_three_singles_and_text() {
    q_setup "single:A:First?:a1,a2" "single:B:Second?:b1,b2,b3" "single:C:Third?:c1,c2"
    local out rc; out=$(q_run answer-all q "First?" 1 q "Second?" text "my own words" q "Third?" 2 "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "answered: $out" || { q_teardown; return 1; }
    assert_eq "Enter Down Down Down TEXT:my own words Enter Down Enter Enter" "$(q_keys)" \
        "Q1 Enter on 1; Q2 onto Type something (4th line), text, Enter; Q3 Down Enter; review Enter" || { q_teardown; return 1; }
    assert_eq "[1, ['text', 'my own words'], 2]" "$(q_done)" "three answers, the second a text"
    q_teardown
}
run_test "three single-selects, one answered with a text → review page → submitted" t_three_singles_and_text

t_one_question_each_kind() {
    q_setup "single:Pick:Pick one?:Alpha,Beta"
    local out rc; out=$(q_run answer-all q "Pick one?" 2 "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "one single-select: answered: $out" || { q_teardown; return 1; }
    assert_eq "Down Enter" "$(q_keys)" "no review page for a one-question single-select (fixture 17)" || { q_teardown; return 1; }
    assert_eq "[2]" "$(q_done)" "Beta"
    q_teardown
    q_setup "multi:Colors:Pick some?:Red,Green,Blue"
    out=$(q_run answer-all q "Pick some?" "2" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "one multiSelect: answered: $out" || { q_teardown; return 1; }
    assert_eq "Down Space Down Down Down Enter Enter" "$(q_keys)" "tick 2, onto Type something, onto Submit, Enter; a one-question multiSelect goes through the review page (fixture 21)" || { q_teardown; return 1; }
    assert_eq "[[2]]" "$(q_done)" "Green"
    q_teardown
}
run_test "answer-all with ONE question behaves like answer: single submits at once, multi via the review page" t_one_question_each_kind

# ── CFG-1322: the first hard case, measured 2026-12-06 11:38 (pid 1929096, script log + transcript) ────────────────────
# A 2-question round, Q2 a multiSelect with two boxes and an 80-character free text. The driver ticked the boxes, moved onto
# `Type something` and injected the text as ONE write; Claude Code 2.1.280 takes a read of 64+ bytes as one text token (the
# rule tty-inject.py documents for control bytes), which the question's text input did not take as typed characters: the
# Other line stayed empty, the driver's check timed out (exit 4 at question 2, "question failed in afos at second question"),
# the user finished the round at the console by hand and the text never reached the AskUserQuestion result. A dialog text
# now goes in as writes under 64 bytes, and a text longer than the input's 60 columns is read back whole from its wrapped rows.
LONG="the other two once a and b are done and we know how many tokens we have left."
t_long_text_on_a_multiselect() {
    q_setup "${TWO[@]}"
    local out rc; out=$(q_run answer-all q "Capture single?" 2 q "Capture multi?" "1 2" text "$LONG" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "answered with the long text: $out" || { q_teardown; return 1; }
    assert_eq "[2, [1, 2, 4, '$LONG']]" "$(q_done)" "the round was submitted WITH the text (box 4 = the ticked Other)" || { q_teardown; return 1; }
    local chunks; chunks=$(grep -c '^TEXT:' "$ASK/keys")
    (( chunks >= 2 )) || { echo "the text went in as $chunks write(s) — one burst of 64+ bytes is what Claude Code drops" >&2; q_teardown; return 1; }
    assert_eq "$LONG" "$(grep '^TEXT:' "$ASK/keys" | sed 's/^TEXT://' | tr -d '\n')" "the chunks join back to the text, nothing lost" || { q_teardown; return 1; }
    assert_contains "$out" "text '$LONG'" "the report names the text"
    q_teardown
}
run_test "CFG-1322 hard case: an 80-character text on a multiSelect goes in as short writes, is read back wrapped, and reaches the result" t_long_text_on_a_multiselect

# ── Q-1322-SKIP: a question left blank goes as Claude Code's own no answer — the tab row's next tab, nothing picked ────
t_skip_first_question() {
    q_setup "${TWO[@]}"
    local out rc; out=$(q_run answer-all q "Capture single?" skip q "Capture multi?" 2 "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "question 1 skipped, question 2 answered: $out" || { q_teardown; return 1; }
    assert_eq "Tab Down Space Down Down Down Enter Enter" "$(q_keys)" "Tab past question 1; question 2's box, Submit; the review page's Enter" || { q_teardown; return 1; }
    assert_eq "[None, [2]]" "$(q_done)" "submitted: no answer for 1, Green for 2" || { q_teardown; return 1; }
    assert_contains "$out" "no answer" "the report says question 1 got no answer"
    q_teardown
}
run_test "skip: the first question left blank → Tab onto the next, the round submitted with no answer for it" t_skip_first_question

t_skip_last_question() {
    q_setup "${TWO[@]}"
    local out rc; out=$(q_run answer-all q "Capture single?" 2 q "Capture multi?" skip "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "the last question skipped: $out" || { q_teardown; return 1; }
    assert_eq "Down Enter Tab Enter" "$(q_keys)" "question 1 answered; Tab from the last question opens the review page; its Enter" || { q_teardown; return 1; }
    assert_eq "[2, None]" "$(q_done)" "submitted with Beta and no answer"
    q_teardown
    q_setup "${TWO[@]}"
    out=$(q_run answer-all q "Capture single?" skip q "Capture multi?" skip "${ORD[@]}"); rc=$?
    assert_eq 2 "$rc" "every question skipped is no round to send (decline is the verb for that): $out" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed"
    q_teardown
}
run_test "skip: the last question left blank → Tab opens the review page (warning and all), submitted; all skipped is a usage error" t_skip_last_question

# ── refused before any key (exit 3) ───────────────────────────────────────────
t_count_mismatch() {
    q_setup "${TWO[@]}"
    local out rc; out=$(q_run answer-all q "Capture single?" 2 "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "one answer for a two-question round is refused: $out" || { q_teardown; return 1; }
    assert_contains "$out" "2-question" "says how many the screen has" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed"
    q_teardown
}
run_test "fewer answers than the screen's questions → refused, nothing typed" t_count_mismatch

t_console_moved_on() {
    q_setup "${TWO[@]}"
    touch "$ASK/skipto2"
    local out rc; out=$(q_run answer-all q "Capture single?" 2 q "Capture multi?" 1 "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "the console already sits on question 2: the pinned question 1 is not on screen: $out" || { q_teardown; return 1; }
    assert_contains "$out" "Capture multi?" "names what the screen asks" || { q_teardown; return 1; }
    assert_contains "$out" "nothing typed" "and that nothing went in" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed"
    q_teardown
}
run_test "the console moved on to question 2 → pin of question 1 fails, exit 3, nothing typed" t_console_moved_on

t_approval_and_gate() {
    q_setup "${TWO[@]}"
    touch "$ASK/approval"
    local out rc; out=$(q_run answer-all q "Capture single?" 2 q "Capture multi?" 1 "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "an approval dialog is answer-dialog's: $out" || { q_teardown; return 1; }
    assert_contains "$out" "folder-trust" "names the dialog it saw" || { q_teardown; return 1; }
    rm "$ASK/approval"
    out=$(q_run answer-all q "Capture single?" 2 q "Capture multi?" 1); rc=$?
    assert_eq 3 "$rc" "no care shift and no --ordered: the typing gate refuses: $out" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed"
    q_teardown
}
run_test "an approval dialog on screen, or no --ordered (the typing gate) → refused, nothing typed" t_approval_and_gate

t_usage() {
    q_setup "${TWO[@]}"
    local out rc a args
    for a in "" "q" "q|" "q|A?" "q|A?|text" "q|A?|1|text|x|text|y" "q|A?|0" "q|A?|1|q|B?|bogus" "2|q|A?" "q|A?|1|2"; do
        IFS='|' read -r -a args <<<"$a"
        [[ "$a" == "q|" ]] && args=(q "")
        out=$(q_run answer-all "${args[@]}" "${ORD[@]}"); rc=$?
        assert_eq 2 "$rc" "answer-all '$a' is a usage error: $out" || { q_teardown; return 1; }
    done
    assert_eq "" "$(q_keys)" "nothing typed"
    q_teardown
}
run_test "usage: no group, q without text, a group without pick or text, text twice, 0, a stray word → exit 2" t_usage

t_dry_run() {
    q_setup "${TWO[@]}"
    local out rc; out=$(q_run answer-all q "Capture single?" 2 q "Capture multi?" "1 3" --dry-run "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "dry run: $out" || { q_teardown; return 1; }
    assert_contains "$out" "DRY-RUN" "a plan" || { q_teardown; return 1; }
    assert_contains "$out" "Capture multi?" "naming every question" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed"
    q_teardown
}
run_test "--dry-run plans the whole round and types nothing" t_dry_run

# ── stopped after keys went in (exit 4): what was typed is reported, Enter is never repeated ─────────────────────────
t_question_changed_midway() {
    q_setup "${TWO[@]}"
    touch "$ASK/qchange2"
    local out rc; out=$(q_run answer-all q "Capture single?" 2 q "Capture multi?" 1 "${ORD[@]}"); rc=$?
    assert_eq 4 "$rc" "question 2 is not the pinned one: exit 4 after question 1 went in: $out" || { q_teardown; return 1; }
    assert_eq "Down Enter" "$(q_keys)" "question 1's keys only; nothing for question 2" || { q_teardown; return 1; }
    assert_eq 2 "$(q_ans 1)" "question 1 is answered in the console" || { q_teardown; return 1; }
    assert_eq "None" "$(q_done)" "the round is NOT submitted" || { q_teardown; return 1; }
    assert_contains "$out" "Something else?" "names what the screen asks" || { q_teardown; return 1; }
    assert_contains "$out" "question 1" "and that question 1 was answered in its console" || { q_teardown; return 1; }
    assert_contains "$out" "not submitted" "and that the round is still open there"
    q_teardown
}
run_test "question 2 differs from its pin → exit 4 after question 1, round left open in the console, said so" t_question_changed_midway

t_enter_without_effect() {
    q_setup "${TWO[@]}"
    touch "$ASK/noadvance"
    local out rc; out=$(q_run answer-all q "Capture single?" 2 q "Capture multi?" 1 "${ORD[@]}"); rc=$?
    assert_eq 4 "$rc" "Enter that does not move on: exit 4: $out" || { q_teardown; return 1; }
    assert_eq "Down Enter" "$(q_keys)" "one Enter, never a second" || { q_teardown; return 1; }
    assert_contains "$out" "Enter NOT repeated" "says so"
    q_teardown
}
run_test "Enter on question 1 shows no effect → exit 4, Enter not repeated" t_enter_without_effect

t_stuck_key() {
    q_setup "${TWO[@]}"
    touch "$ASK/stuck"
    local out rc; out=$(q_run answer-all q "Capture single?" 2 q "Capture multi?" 1 "${ORD[@]}"); rc=$?
    assert_eq 4 "$rc" "a key without effect stops the round: $out" || { q_teardown; return 1; }
    assert_eq "Down" "$(q_keys)" "one Down, no Enter"
    q_teardown
}
run_test "a key that shows no effect stops the round before any Enter (exit 4)" t_stuck_key

t_review_stuck() {
    q_setup "${TWO[@]}"
    touch "$ASK/reviewstick"
    local out rc; out=$(q_run answer-all q "Capture single?" 1 q "Capture multi?" 2 "${ORD[@]}"); rc=$?
    assert_eq 4 "$rc" "a review-page Enter that did not take is a failure, never 'answered': $out" || { q_teardown; return 1; }
    assert_eq "Enter Down Space Down Down Down Enter Enter" "$(q_keys)" "one Enter on the review page, never a second" || { q_teardown; return 1; }
    assert_eq "None" "$(q_done)" "not submitted"
    q_teardown
}
run_test "Enter on 'Submit answers' not taken → exit 4, not 'answered'" t_review_stuck

t_option_out_of_range_on_question_2() {
    q_setup "${TWO[@]}"
    local out rc; out=$(q_run answer-all q "Capture single?" 1 q "Capture multi?" "1 4" "${ORD[@]}"); rc=$?
    assert_eq 4 "$rc" "box 4 is 'Type something' on question 2: refused there, after question 1 went in: $out" || { q_teardown; return 1; }
    assert_eq "Enter" "$(q_keys)" "question 1 only" || { q_teardown; return 1; }
    assert_contains "$out" "question 2" "names the question it stopped at"
    q_teardown
}
run_test "an option that is not on question 2's screen → stopped there (exit 4), question 1 answered in the console" t_option_out_of_range_on_question_2

# ── the read-only report of a multi-question screen names answer-all ───────────────────────────────────────────────
t_dialog_report_multi() {
    q_setup "${TWO[@]}"
    local out rc; out=$(q_run dialog); rc=$?
    assert_eq 0 "$rc" "read: $out" || { q_teardown; return 1; }
    assert_contains "$out" "2-question" "says how many questions" || { q_teardown; return 1; }
    assert_contains "$out" "answer-all" "and names the verb for the whole round" || { q_teardown; return 1; }
    assert_contains "$out" "answer it in that terminal" "while a caller without the texts still reads 'console'" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "read-only"
    q_teardown
}
run_test "dialog on a two-question screen names answer-all and still says 'answer it in that terminal'" t_dialog_report_multi

suite_summary
