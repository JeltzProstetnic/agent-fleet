#!/usr/bin/env bash
# Tests for the driver's `answer` action (remote-session.sh + remote-session-dialog-lib.sh rs_answer_ask) — CFG-1023:
# answer ONE one-question AskUserQuestion in another session, by the option number the user picked,
# the boxes to tick, or the text for "Type something" (the automatic Other), and only on the user's explicit answer.
#
# The target is a fixture /proc pid whose tmux pane is a fake: `send-keys` drives a small AskUserQuestion simulator
# and `capture-pane` prints its screen in Claude Code 2.1.280's layout, as captured at the console
# 2026-11-28 (setup/tests/fixtures/cfg1023/16-22, docs/research/cfg1023-dialog-captures-2026-11-27.md 13-18):
#   single — a lone ` ☐ Header` line (no tab row), `1. …` options, `Type something.`, a rule, `Chat about this`,
#            guide `Enter to select · ↑/↓ to navigate · Esc to cancel`; Enter on an option answers at once.
#   multi  — a tab row `←  ☐ Header  ✔ Submit  →`, `[ ]` boxes (Space toggles the box under the cursor), typed text on
#            `Type something` replaces it and ticks it, `Submit` between the boxes and `Chat about this`; Enter on
#            Submit opens the review page (`Ready to submit your answers?` / `1. Submit answers` / `2. Cancel`), Enter
#            on `1. Submit answers` answers. Enter on a box toggles it (the verb never presses it there).
# Flags in $ASK: stuck (keys do nothing), noreview (Enter on Submit does nothing), reviewstick (Enter on the review page
# does nothing and the next read is a partial frame — Fable review 2026-11-29 finding 1), multiq (a two-question tab row),
# approval (the screen shows the folder-trust dialog instead), qchange (any key replaces the question text — Q-1023-PIN),
# noq (no question line under the header), partialat (holds a cursor value, e.g. `submit`: the 2nd screen read with the
# cursor there is a half-drawn frame — Fable pin review 2026-11-29 finding 1). $ASK/keys: every key or TEXT:<text>, one per line.
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/lib-remote-session-fixture.sh"
suite_header "remote-session.sh answer (CFG-1023: one-question AskUserQuestion)"

# q_setup <single|multi> <cursor> <option>... — a claude pid at a one-question AskUserQuestion in fake tmux pane %9
q_setup() {
    a_setup
    ASK="$TEST_TMPDIR/ask"; rm -rf "$ASK"; mkdir -p "$ASK" "$TEST_TMPDIR/fb"; : > "$ASK/keys"; export ASK
    python3 - "$@" > "$ASK/state.json" <<'PY'
import json, sys
kind, cursor, opts = sys.argv[1], sys.argv[2], sys.argv[3:]
cursor = int(cursor) if cursor.isdigit() else cursor   # `submit`: a multiSelect with the cursor on its Submit line
print(json.dumps({"kind": kind, "cursor": cursor, "opts": opts, "ticked": [0] * (len(opts) + 1), "other": "",
                  "page": "question", "answered": None, "q": "Pick some?" if kind == "multi" else "Pick one?"}))
PY
    cat > "$ASK/sim.py" <<'PY'
import json, os, sys
D = os.environ["ASK"]; F = D + "/state.json"; s = json.load(open(F))
k, multi = len(s["opts"]), s["kind"] == "multi"
other, chat = k + 1, k + 2            # positions: 1..k options, k+1 Type something, k+2 Chat; multi: "submit" after k+1
def flag(n): return os.path.exists(D + "/" + n)
order = list(range(1, other + 1)) + (["submit"] if multi else []) + ([] if flag("cc348") else [chat])   # cc348: no Chat row (2.1.339+)
if sys.argv[1] == "key" and s["answered"] is None and not flag("stuck"):
    key, c = sys.argv[2], s["cursor"]
    if flag("qchange"): s["q"] = "Something else?"
    if s["page"] == "review":
        if key == "Down": s["cursor"] = 2
        elif key == "Up": s["cursor"] = 1
        elif key == "Enter" and flag("reviewstick"): open(D + "/partial", "w").write("1")
        elif key == "Enter": s["answered"] = ([i + 1 for i in range(other) if s["ticked"][i]] + ([s["other"]] if s["other"] else [])) if c == 1 else "CANCEL"
    elif key == "Escape": s["answered"] = "DECLINED"       # Esc to cancel: 'User declined to answer questions'
    elif key in ("Down", "Up"):
        i = order.index(c) + (1 if key == "Down" else -1)
        s["cursor"] = order[max(0, min(len(order) - 1, i))]
    elif key == "Space" and multi and c != "submit" and c <= other: s["ticked"][c - 1] ^= 1
    elif key.startswith("TEXT:") and c == other:
        if len(key[5:].encode()) < 64:   # a read of 64+ bytes is ONE text token to Claude Code, not typed characters (CFG-1322)
            s["other"] += key[5:]
            if multi: s["ticked"][other - 1] = 1
    elif key == "Enter":
        if c == chat: s["answered"] = "CHAT"
        elif multi and c == "submit" and flag("cc348") and not flag("multiq"):   # 2.1.348: a one-question multiSelect submits at once (captured 2026-12-16)
            s["answered"] = [i + 1 for i in range(other) if s["ticked"][i]] + ([s["other"]] if s["other"] else [])
        elif multi and c == "submit":
            if not flag("noreview"): s["page"], s["cursor"] = "review", 1
            if flag("latereview"): open(D + "/partial", "w").write("1")   # the frame between Submit's Enter and the review page: neither (live 2026-12-09 13:44)
        elif multi: s["ticked"][c - 1] ^= 1          # Enter on a box toggles it in Claude Code
        else: s["answered"] = ["text", s["other"]] if c == other else c
    if s["answered"] is not None and s["answered"] not in ("CANCEL",) and not flag("noresult") and os.path.exists(D + "/transcript.jsonl"):
        # the session's transcript gets the tool_result the moment the round is submitted (or declined / chatted): what _rs_ask_closed reads
        with open(D + "/transcript.jsonl", "a") as fh:
            fh.write(json.dumps({"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "toolu_fixture", "content": str(s["answered"])}]}}) + "\n")
    json.dump(s, open(F, "w")); sys.exit(0)
BANNER = " ▐▛███▜▌   Claude Code v2.1.280\n  /tmp/proj\n" + "─" * 40 + "\n❯ \n" + "─" * 40 + "\n  ⏵⏵ auto mode on"
if s["answered"] is not None:
    print(BANNER); sys.exit(0)
if flag("approval"):
    print("─" * 40 + "\n  Quick safety check: Is this a project you created or one you trust?\n  ❯ No, exit\n"
          "    Yes, I trust this folder\n  Enter to confirm · Esc to cancel"); sys.exit(0)
if s["page"] == "review" and os.path.exists(D + "/partial"):
    os.remove(D + "/partial"); print("Review your answers"); sys.exit(0)   # a partial frame: no option drawn yet
if s["page"] == "review":
    sel = [s["opts"][i] for i in range(k) if s["ticked"][i]] + ([s["other"]] if s["other"] else [])
    print("←  ☒ Colors  ✔ Submit  →\nReview your answers\n ● Pick some?\n   → " + ", ".join(sel)
          + "\nReady to submit your answers?\n" + ("❯ 1. Submit answers\n  2. Cancel" if s["cursor"] == 1
          else "  1. Submit answers\n❯ 2. Cancel")); sys.exit(0)
c = s["cursor"]
if flag("partialat") and s["page"] == "question" and open(D + "/partialat").read().strip() == str(c):
    n = int(open(D + "/partial-n").read()) + 1 if os.path.exists(D + "/partial-n") else 1
    open(D + "/partial-n", "w").write(str(n))
    if n == 2:   # a half-drawn frame: the head and part of the question, no option, no guide
        print(("←  ☐ Colors  ✔ Submit  →" if multi else " ☐ Pick") + "\nPick s"); sys.exit(0)
def mark(p): return "❯ " if c == p else "  "
def qrows():   # CFG-1377: the question as a screen read may show it — flags spinner (a trailing glyph), stale (a stale cell at a
    q = s["q"]  # wrapped row's end: 'use s' / 'the run's', live 2026-12-09), garbled (three stray cells there for N seconds, then clean)
    cut = q.find(" the run's own layout")
    two = lambda tail="": [q[:cut] + tail, q[cut + 1:]] if cut > 0 else [q + tail]
    if flag("spinner"): return [q + " ✢"]
    if flag("stale"): return two(" s")
    if flag("garbled"):
        import time
        t0 = float(open(D + "/garbled-t0").read()) if os.path.exists(D + "/garbled-t0") else time.time()
        if not os.path.exists(D + "/garbled-t0"): open(D + "/garbled-t0", "w").write(str(t0))
        return two(" sxyz") if time.time() - t0 < float(open(D + "/garbled").read()) else two()
    return [q]
def wrap(text, width=60):   # Claude Code's text input is at most 60 columns wide: a longer text wraps onto further rows
    words, rows, line = text.split(" "), [], ""
    for w in words:
        if line and len(line) + 1 + len(w) > width: rows.append(line); line = w
        else: line = (line + " " + w) if line else w
    return rows + [line]
if flag("cc348"):   # Claude Code 2.1.348's layout (fixtures cc348/ask-*.txt, captured 2026-12-16): indented, `Ask · <header>` / `Ask  A   B   Submit`,
    o348 = [("  Ask  Colors   Size   Submit" if flag("multiq") else "  Ask · Colors") if multi else "  Ask · Pick"]   # `Type something else`, no rule, no Chat row,
    o348 += [] if flag("noq") else ["  " + r for r in qrows()]                                                       # `Submit` / `Next`, lower-cased hints
    box = (lambda i: "[%s] " % ("✔" if s["ticked"][i - 1] else " ")) if multi else (lambda i: "")
    for i, o in enumerate(s["opts"], 1):
        o348 += ["  " + mark(i) + "%d. %s%s" % (i, box(i), o), "       " + ("    " if multi else "") + "about " + o]
    rows = wrap(s["other"]) if s["other"] else ["Type something else"]
    o348.append("  " + mark(other) + "%d. %s%s" % (other, box(other), rows[0]))
    o348 += ["           " + r for r in rows[1:]]
    if multi: o348.append(("  ❯    " if c == "submit" else "       ") + ("Next" if flag("multiq") else "Submit"))
    hint = "enter to confirm · ctrl+g to edit in Vim" if c == other else "enter to confirm" if c == "submit" else "space to toggle" if multi else "enter to select"
    o348.append("  ↑/↓ to navigate · " + hint + " · esc to cancel")
    print("\n".join(o348)); sys.exit(0)
out = []
if multi:
    out.append("←  ☐ Colors  ☐ Size  ✔ Submit  →" if flag("multiq") else "←  ☐ Colors  ✔ Submit  →")
    out += [] if flag("noq") else qrows()
    for i, o in enumerate(s["opts"], 1):
        out += [mark(i) + "%d. [%s] %s" % (i, "✔" if s["ticked"][i - 1] else " ", o), "         about " + o]
    rows = wrap(s["other"]) if s["other"] else ["Type something"]
    out.append(mark(other) + "%d. [%s] %s" % (other, "✔" if s["ticked"][other - 1] else " ", rows[0]))
    out += ["         " + r for r in rows[1:]]
    out.append(("   ❯ " if c == "submit" else "     ") + "Submit")
else:
    # longhead: a 15-character header, as the live 2026-12-12 picker drew it (CFG-1476); nohead: no header row at all — a layout the
    # parser can never anchor, so the options stay unreadable while the guide (the picker) is up
    head = [" ☐ Q-AOS-REL-1212c"] if flag("longhead") else [] if flag("nohead") else [" ☐ Pick"]
    out += head + ([] if flag("noq") else qrows())
    for i, o in enumerate(s["opts"], 1):
        out += [mark(i) + "%d. %s" % (i, o), "     about " + o]
    rows = wrap(s["other"]) if s["other"] else ["Type something."]
    out.append(mark(other) + "%d. %s" % (other, rows[0]))
    out += ["     " + r for r in rows[1:]]
out += ["─" * 40, mark(chat) + "%d. Chat about this" % chat,
        "Enter to select · ↑/↓ to navigate · " + ("ctrl+g to edit in VS Code · " if c == other else "") + "Esc to cancel"]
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
    # the session's transcript, as every real session has one: the open AskUserQuestion; the simulator appends its tool_result
    # when the round is submitted (flag noresult: never) — `answer` is SENT only once that result is in (_rs_ask_closed)
    mkdir -p "$CC/projects/p"
    printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_fixture","name":"AskUserQuestion","input":{"questions":[{"question":"Pick?","options":[{"label":"a"}]}]}}]}}' > "$ASK/transcript.jsonl"
    ln -sf "$ASK/transcript.jsonl" "$CC/projects/p/sid-$Q_PID.jsonl"
}
q_result_in() { grep -c '"tool_result"' "$ASK/transcript.jsonl" 2>/dev/null || echo 0; }
q_teardown() { unset ASK; a_teardown; }
# q_run <driver args after the pid> — the driver's main on Q_PID, its keys going to the fake pane. The waits are 2, not
# 1: they count bash's whole SECONDS, so 1 left 0–1 s for the 3 reads "gone" needs after the review page (~80 ms
# each), and back-to-back tests phase-lock near a second's end — t_multi_subset failed 13/20 in a loop (2026-11-29);
# a second poll read inside STEP_WAIT=1 died the same way (Fable pin review finding 5).
q_run() {
    ( source "$RS"; RS_TMUX="$TEST_TMPDIR/fb/tmux" RS_ANSWER_STEP_WAIT=2 RS_ANSWER_GONE_WAIT=2 RS_ANSWER_POLL=0.05 RS_ANSWER_PIN_SETTLE=6
      RS_START_PID=1 main "$Q_PID" "$@" 2>&1 )
}
q_keys()     { paste -sd' ' "$ASK/keys"; }
q_answered() { python3 -c 'import json,os; print(json.load(open(os.environ["ASK"]+"/state.json"))["answered"])'; }
# --last-resort (CFG-1542 S6): keys go into a console only as a labelled last resort; without it the verb refuses (t_s6_*)
ORD=(--ordered "fixture: the user picked this answer" --last-resort "fixture: no hook holds this question")

# ── single-select ────────────────────────────────────────────────────────────
t_single_option() {
    q_setup single 1 Alpha Beta
    local out rc; out=$(q_run answer 2 "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "answered: $out" || { q_teardown; return 1; }
    assert_eq "Down Enter" "$(q_keys)" "one verified Down, then Enter" || { q_teardown; return 1; }
    assert_eq 2 "$(q_answered)" "the question took option 2" || { q_teardown; return 1; }
    assert_contains "$out" "option 2 'Beta'" "the report quotes the option chosen"
    q_teardown
}
run_test "single: answer 2 → Down Enter, answered with Beta" t_single_option

t_single_cursor_there() {
    q_setup single 1 Alpha Beta
    local out rc; out=$(q_run answer 1 "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "answered: $out" || { q_teardown; return 1; }
    assert_eq "Enter" "$(q_keys)" "the cursor already on 1: Enter alone" || { q_teardown; return 1; }
    assert_eq 1 "$(q_answered)" "option 1"
    q_teardown
}
run_test "single: answer 1 with the cursor on 1 → Enter alone" t_single_cursor_there

t_single_text() {
    q_setup single 1 Alpha Beta
    local out rc; out=$(q_run answer text "hello world" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "answered: $out" || { q_teardown; return 1; }
    assert_eq "Down Down TEXT:hello world Enter" "$(q_keys)" "cursor onto 'Type something', the text, then Enter" || { q_teardown; return 1; }
    assert_eq "['text', 'hello world']" "$(q_answered)" "answered with the typed text" || { q_teardown; return 1; }
    assert_contains "$out" "text 'hello world'" "the report quotes the text"
    q_teardown
}
run_test "single: answer text \"hello world\" → onto Type something, text, Enter" t_single_text

t_single_refusals() {
    q_setup single 1 Alpha Beta
    local out rc o
    for o in 3 4 9 "1 2"; do
        out=$(q_run answer "$o" "${ORD[@]}"); rc=$?
        assert_eq 3 "$rc" "answer '$o' is refused before any key: $out" || { q_teardown; return 1; }
    done
    out=$(q_run answer 1 text "x" "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "a single-select takes an option OR a text, not both: $out" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed" || { q_teardown; return 1; }
    assert_eq "None" "$(q_answered)" "the question is still open"
    q_teardown
}
run_test "single: 'Type something' (3) and 'Chat about this' (4) by number, 9, two options, option+text → refused, nothing typed" t_single_refusals

# ── multiSelect ──────────────────────────────────────────────────────────────
t_multi_subset() {
    q_setup multi 1 Red Green Blue
    local out rc; out=$(q_run answer "1 3" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "answered: $out" || { q_teardown; return 1; }
    assert_eq "Space Down Down Space Down Down Enter Enter" "$(q_keys)" \
        "tick 1 and 3 (boxes start unticked), onto Submit, Enter, then Enter on 'Submit answers'" || { q_teardown; return 1; }
    assert_eq "[1, 3]" "$(q_answered)" "exactly Red and Blue" || { q_teardown; return 1; }
    assert_contains "$out" "1 'Red'" "the report names the boxes" || { q_teardown; return 1; }
    assert_contains "$out" "3 'Blue'" "both of them"
    q_teardown
}
run_test "multi: answer \"1 3\" → Space Down Down Space, Submit, review, answered [1, 3]" t_multi_subset

t_multi_with_text() {
    q_setup multi 1 Red Green Blue
    local out rc; out=$(q_run answer 2 text "hi there" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "answered: $out" || { q_teardown; return 1; }
    assert_eq "Down Space Down Down TEXT:hi there Down Enter Enter" "$(q_keys)" \
        "tick 2, onto Type something, the text (it ticks itself), Submit, review" || { q_teardown; return 1; }
    assert_eq "[2, 4, 'hi there']" "$(q_answered)" "Green and the typed text"
    q_teardown
}
run_test "multi: answer 2 text \"hi there\" → tick 2, type the Other text, submit" t_multi_with_text

t_multi_text_only() {
    q_setup multi 1 Red Green
    local out rc; out=$(q_run answer text "only this" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "answered: $out" || { q_teardown; return 1; }
    assert_eq "Down Down TEXT:only this Down Enter Enter" "$(q_keys)" "no box, the text, submit" || { q_teardown; return 1; }
    assert_eq "[3, 'only this']" "$(q_answered)" "only the typed text"
    q_teardown
}
run_test "multi: answer text \"only this\" → the Other text alone" t_multi_text_only

t_multi_other_by_number_refused() {
    q_setup multi 1 Red Green
    local out rc; out=$(q_run answer "1 3" "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "box 3 is 'Type something': it takes a text, never a number: $out" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed"
    q_teardown
}
run_test "multi: the Other box by number is refused (use text), nothing typed" t_multi_other_by_number_refused

# ── what is refused, and failures after keys went in ─────────────────────────
t_multi_question_refused() {
    q_setup multi 1 Red Green
    touch "$ASK/multiq"
    local out rc; out=$(q_run answer 1 "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "a two-question AskUserQuestion is not answered here: $out" || { q_teardown; return 1; }
    assert_contains "$out" "2-question" "says why" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed"
    q_teardown
}
run_test "a two-question AskUserQuestion is refused (one question only), nothing typed" t_multi_question_refused

t_approval_dialog_refused() {
    q_setup single 1 Alpha Beta
    touch "$ASK/approval"
    local out rc; out=$(q_run answer 2 "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "an approval dialog is answer-dialog's, not answer's: $out" || { q_teardown; return 1; }
    assert_contains "$out" "folder-trust" "names the dialog it saw" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed"
    q_teardown
}
run_test "an approval dialog on screen is refused by answer, nothing typed" t_approval_dialog_refused

t_stuck_stops_before_enter() {
    q_setup single 1 Alpha Beta
    touch "$ASK/stuck"
    local out rc; out=$(q_run answer 2 "${ORD[@]}"); rc=$?
    assert_eq 4 "$rc" "a key without effect stops the answer: $out" || { q_teardown; return 1; }
    assert_eq "Down" "$(q_keys)" "one Down, no Enter" || { q_teardown; return 1; }
    assert_contains "$out" "Enter NOT pressed" "says so"
    q_teardown
}
run_test "a key that shows no effect stops the answer before Enter (exit 4)" t_stuck_stops_before_enter

t_no_review_page() {
    q_setup multi 1 Red Green
    touch "$ASK/noreview"
    local out rc; out=$(q_run answer 1 "${ORD[@]}"); rc=$?
    assert_eq 4 "$rc" "Enter on Submit without the review page is a failure after keys: $out" || { q_teardown; return 1; }
    assert_eq "Space Down Down Down Enter" "$(q_keys)" "one Enter on Submit, never a second" || { q_teardown; return 1; }
    assert_eq "None" "$(q_answered)" "not answered"
    q_teardown
}
run_test "multi: no review page after Submit → exit 4, Enter not repeated" t_no_review_page

t_gate_refuses() {
    q_setup single 1 Alpha Beta
    local out rc; out=$(q_run answer 2); rc=$?
    assert_eq 3 "$rc" "no care shift and no --ordered: the typing gate refuses: $out" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed"
    q_teardown
}
run_test "the typing gate: no care shift, no --ordered → refused, nothing typed" t_gate_refuses

t_usage() {
    q_setup single 1 Alpha Beta
    local out rc a
    for a in "" "0" "1 x" "text" "text|" "1|text" "text|two|lines"; do
        local args=(); IFS='|' read -r -a args <<<"$a"
        [[ "$a" == "text|two|lines" ]] && args=(text $'two\nlines')
        [[ "$a" == "text|" ]] && args=(text "")
        out=$(q_run answer "${args[@]}" "${ORD[@]}"); rc=$?
        assert_eq 2 "$rc" "answer '${a//$'\n'/\\n}' is a usage error: $out" || { q_teardown; return 1; }
    done
    assert_eq "" "$(q_keys)" "nothing typed"
    q_teardown
}
run_test "usage: no answer, 0, a non-number, text without a line, an empty or two-line text → exit 2" t_usage

t_dialog_report_names_answer() {
    q_setup single 1 Alpha Beta
    local out rc; out=$(q_run dialog); rc=$?
    assert_eq 0 "$rc" "read: $out" || { q_teardown; return 1; }
    assert_contains "$out" "2. Beta" "the options, numbered" || { q_teardown; return 1; }
    assert_contains "$out" "answer <one number> | answer text" "and the answer line to run" || { q_teardown; return 1; }
    assert_contains "$out" "the user's pick only" "with the user's pick only (decision Q-CARE-HINT, 2026-11-29)" || { q_teardown; return 1; }
    assert_contains "$out" "by the user's explicit order" "the hint's scope is worded for any user (CFG-1174 D9)" || { q_teardown; return 1; }
    assert_not_contains "$out" "by his " "never the owner's pronoun" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "read-only"
    q_teardown
}
run_test "dialog on a one-question AskUserQuestion lists its options and the answer line" t_dialog_report_names_answer

t_dry_run() {
    q_setup single 1 Alpha Beta
    local out rc; out=$(q_run answer 2 --dry-run "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "dry run: $out" || { q_teardown; return 1; }
    assert_contains "$out" "DRY-RUN" "a plan" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed"
    q_teardown
}
run_test "--dry-run plans the answer and types nothing" t_dry_run

# ── Fable review 2026-11-29 (docs/research/cfg1023-answer-fable-review-2026-11-29.md) ──────────────────────────
t_review_enter_not_taken_is_no_answer() {   # finding 1 (BLOCKER)
    q_setup multi 1 Red Green
    touch "$ASK/reviewstick"
    local out rc; out=$(q_run answer 1 "${ORD[@]}"); rc=$?
    assert_eq 4 "$rc" "a review-page Enter that did not take is a failure, never 'answered': $out" || { q_teardown; return 1; }
    assert_eq "None" "$(q_answered)" "the question is not answered" || { q_teardown; return 1; }
    assert_eq "Space Down Down Down Enter Enter" "$(q_keys)" "one Enter on the review page, never a second" || { q_teardown; return 1; }
    assert_contains "$out" "review page" "says where it stopped"
    q_teardown
}
run_test "finding 1: Enter on 'Submit answers' not taken + a partial frame → exit 4, not 'answered'" t_review_enter_not_taken_is_no_answer

# ── live 2026-12-09 13:44 (MG: "just had to submit an answer that was shown as sent in afos by original console, where it
# was still waiting for the submit enter"): SENT only once the round is really closed ──────────────────────────────────
t_late_review_page_gets_its_enter() {
    q_setup multi 1 Red Green
    touch "$ASK/latereview"   # the read right after Submit's Enter is the transition frame: neither a picker nor the review page
    local out rc; out=$(q_run answer 1 "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "answered, because the review page got its Enter: $out" || { q_teardown; return 1; }
    assert_eq "Space Down Down Down Enter Enter" "$(q_keys)" "Submit's Enter, then ONE Enter on the review page once it showed" || { q_teardown; return 1; }
    assert_eq "[1]" "$(q_answered)" "the round is submitted" || { q_teardown; return 1; }
    assert_eq 1 "$(q_result_in)" "and its tool_result is in the transcript"
    q_teardown
}
run_test "live 13:44: a transition frame after Submit is not 'gone' — the review page that follows gets its Enter, then SENT" t_late_review_page_gets_its_enter

t_sent_only_with_the_transcripts_result() {
    q_setup multi 1 Red Green
    touch "$ASK/noresult"   # the console closed the page but the session never recorded a result (a Claude Code that did not take it)
    local out rc; out=$(q_run answer 1 "${ORD[@]}"); rc=$?
    assert_eq 4 "$rc" "no tool_result in the transcript: NOT sent, whatever the screen shows: $out" || { q_teardown; return 1; }
    assert_contains "$out" "NOT submitted" "worded as not submitted" || { q_teardown; return 1; }
    assert_contains "$out" "transcript holds no answer" "naming the missing result" || { q_teardown; return 1; }
    assert_eq "Space Down Down Down Enter Enter" "$(q_keys)" "nothing repeated beyond the review page's one Enter"
    q_teardown
    q_setup single 1 Alpha Beta
    touch "$ASK/noresult"
    out=$(q_run answer 2 "${ORD[@]}"); rc=$?
    assert_eq 4 "$rc" "a single-select too: the picker gone is not the round closed: $out" || { q_teardown; return 1; }
    assert_eq "Down Enter" "$(q_keys)" "Enter never repeated on a single-select"
    q_teardown
}
run_test "live 13:44: answer reports SENT only once the transcript holds the tool_result; else exit 4 'typed, NOT submitted'" t_sent_only_with_the_transcripts_result

t_review_page_still_waiting_after_its_enter_is_not_sent() {
    q_setup multi 1 Red Green
    touch "$ASK/latereview" "$ASK/reviewstick"   # the late review page shows, its Enter does not take
    local out rc; out=$(q_run answer 1 "${ORD[@]}"); rc=$?
    assert_eq 4 "$rc" "the review page still waits after its one Enter: exit 4, never 'answered': $out" || { q_teardown; return 1; }
    assert_eq "None" "$(q_answered)" "not submitted" || { q_teardown; return 1; }
    assert_eq "Space Down Down Down Enter Enter" "$(q_keys)" "exactly one Enter on the review page, never a second" || { q_teardown; return 1; }
    assert_contains "$out" "review page" "says the review page is where it stopped"
    q_teardown
}
run_test "live 13:44: a review page that keeps waiting after its one Enter is 'typed, NOT submitted' (exit 4), never SENT" t_review_page_still_waiting_after_its_enter_is_not_sent

t_huge_number_is_usage() {   # finding 2
    q_setup multi 1 Red Green
    local out rc n
    for n in 18446744073709551615 9223372036854775808 1000; do
        out=$(q_run answer "$n" "${ORD[@]}"); rc=$?
        assert_eq 2 "$rc" "an option number of $n is a usage error (bash arithmetic wraps): $out" || { q_teardown; return 1; }
    done
    assert_eq "" "$(q_keys)" "nothing typed"
    q_teardown
}
run_test "finding 2: an option number longer than three digits is a usage error, nothing typed" t_huge_number_is_usage

t_text_outer_space_stripped() {   # finding 6
    q_setup single 1 Alpha Beta
    local out rc; out=$(q_run answer text "  hi there " "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "answered: $out" || { q_teardown; return 1; }
    assert_eq "Down Down TEXT:hi there Enter" "$(q_keys)" "the text is typed without its outer spaces" || { q_teardown; return 1; }
    assert_eq "['text', 'hi there']" "$(q_answered)" "and read back as typed"
    q_teardown
}
run_test "finding 6: outer whitespace of the text is stripped before typing" t_text_outer_space_stripped

t_text_dash_or_digit_refused() {   # findings 7, 8
    q_setup single 1 Alpha Beta
    local out rc t
    for t in "-x hello" "--force" "4 more days" "2"; do
        out=$(q_run answer text "$t" "${ORD[@]}"); rc=$?
        assert_eq 2 "$rc" "a text starting with '${t:0:1}' is refused (uncaptured / unsafe key path): $out" || { q_teardown; return 1; }
    done
    assert_eq "" "$(q_keys)" "nothing typed"
    q_teardown
}
run_test "findings 7-8: a text starting with '-' or a digit is refused, nothing typed" t_text_dash_or_digit_refused

# ── Q-1023-PIN (a), decided 2026-11-29: an optional question "<text>"; refused before any key when the screen differs ──
t_pin_single_match() {
    q_setup single 1 Alpha Beta
    local out rc; out=$(q_run answer 2 question "Pick one?" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "the pinned question is the one on screen: answered: $out" || { q_teardown; return 1; }
    assert_eq "Down Enter" "$(q_keys)" "the same keys as without the pin" || { q_teardown; return 1; }
    assert_eq 2 "$(q_answered)" "option 2"
    q_teardown
}
run_test "pin: answer 2 question \"Pick one?\" with that question on screen → answered" t_pin_single_match

t_pin_whitespace() {
    q_setup single 1 Alpha Beta
    local out rc; out=$(q_run answer 1 question "  Pick   one? " "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "outer and repeated whitespace do not count: $out" || { q_teardown; return 1; }
    assert_eq 1 "$(q_answered)" "option 1"
    q_teardown
}
run_test "pin: whitespace is collapsed before the comparison" t_pin_whitespace

t_pin_mismatch() {
    q_setup single 1 Alpha Beta
    local out rc; out=$(q_run answer 2 question "Pick two?" "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "another question on screen: refused before any key: $out" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed" || { q_teardown; return 1; }
    assert_eq "None" "$(q_answered)" "still open" || { q_teardown; return 1; }
    assert_contains "$out" "Pick one?" "names the question on screen" || { q_teardown; return 1; }
    assert_contains "$out" "Pick two?" "and the one pinned"
    q_teardown
}
run_test "pin: the screen shows another question → exit 3, nothing typed, both texts named" t_pin_mismatch

t_pin_multi_text_either_order() {
    local out rc order
    for order in tq qt; do
        q_setup multi 1 Red Green Blue
        if [[ $order == tq ]]; then out=$(q_run answer "1 3" text "x y" question "Pick some?" "${ORD[@]}"); rc=$?
        else out=$(q_run answer "1 3" question "Pick some?" text "x y" "${ORD[@]}"); rc=$?; fi
        assert_eq 0 "$rc" "$order: answered: $out" || { q_teardown; return 1; }
        assert_eq "Space Down Down Space Down TEXT:x y Down Enter Enter" "$(q_keys)" "$order: ticks, the text, Submit, review" || { q_teardown; return 1; }
        assert_eq "[1, 3, 4, 'x y']" "$(q_answered)" "$order: Red, Blue and the text" || { q_teardown; return 1; }
        q_teardown
    done
}
run_test "pin: a multiSelect with boxes, text and question, text/question in either order → answered" t_pin_multi_text_either_order

t_pin_changed_while_answering() {
    local out rc kind
    for kind in single multi; do
        q_setup "$kind" 1 Red Green
        touch "$ASK/qchange"
        if [[ $kind == single ]]; then out=$(q_run answer 2 question "Pick one?" "${ORD[@]}"); rc=$?
        else out=$(q_run answer 1 question "Pick some?" "${ORD[@]}"); rc=$?; fi
        assert_eq 4 "$rc" "$kind: the question changed after keys went in: exit 4: $out" || { q_teardown; return 1; }
        assert_not_contains " $(q_keys) " " Enter " "$kind: Enter never pressed" || { q_teardown; return 1; }
        assert_contains "$out" "Enter NOT pressed" "$kind: says so" || { q_teardown; return 1; }
        assert_eq "None" "$(q_answered)" "$kind: not answered" || { q_teardown; return 1; }
        q_teardown
    done
}
run_test "pin: the question changes while the keys go in → exit 4 before the question page's Enter" t_pin_changed_while_answering

t_pin_unreadable_question() {
    q_setup single 1 Alpha Beta
    touch "$ASK/noq"
    local out rc; out=$(q_run answer 2 question "Pick one?" "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "a pin needs a readable question: $out" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed" || { q_teardown; return 1; }
    q_teardown
    q_setup single 1 Alpha Beta
    touch "$ASK/noq"
    out=$(q_run answer 2 "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "without a pin the verb still answers by position: $out" || { q_teardown; return 1; }
    assert_eq 2 "$(q_answered)" "option 2"
    q_teardown
}
run_test "pin: no question text readable → refused with a pin, answered by position without one" t_pin_unreadable_question

t_pin_usage() {
    q_setup single 1 Alpha Beta
    local out rc a args
    for a in "2|question" "2|question|" "2|question|a|question|b" "2|text|x|text|y" "question|Pick one?" "2|question|two-lines"; do
        IFS='|' read -r -a args <<<"$a"
        [[ "$a" == "2|question|" ]] && args=(2 question "")
        [[ "$a" == "2|question|two-lines" ]] && args=(2 question $'Pick\none?')
        out=$(q_run answer "${args[@]}" "${ORD[@]}"); rc=$?
        assert_eq 2 "$rc" "answer '${a}' is a usage error: $out" || { q_teardown; return 1; }
    done
    assert_eq "" "$(q_keys)" "nothing typed"
    q_teardown
}
run_test "pin usage: question without text, empty, twice, two lines; text twice; a question alone → exit 2" t_pin_usage

t_dialog_report_shows_question() {
    q_setup multi 1 Red Green
    local out rc; out=$(q_run dialog); rc=$?
    assert_eq 0 "$rc" "read: $out" || { q_teardown; return 1; }
    assert_contains "$out" "Pick some?" "the report prints the question" || { q_teardown; return 1; }
    assert_contains "$out" "and add: question $(printf %q 'Pick some?')" "and how to pin it, ready to paste" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "read-only"
    q_teardown
}
run_test "dialog prints the question text and the question \"<text>\" pin" t_dialog_report_shows_question

t_dry_run_names_pin() {
    q_setup single 1 Alpha Beta
    local out rc; out=$(q_run answer 2 question "Pick one?" --dry-run "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "dry run: $out" || { q_teardown; return 1; }
    assert_contains "$out" "'Pick one?'" "the plan names the pinned question" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed"
    q_teardown
}
run_test "--dry-run names the pinned question" t_dry_run_names_pin

t_option_shape_hint() {   # Fable finding 9: a headless caller asked for --option N / --text …
    q_setup single 1 Alpha Beta
    local out rc a
    for a in --option --text --question --option=2; do
        out=$(q_run answer "$a" 2 "${ORD[@]}"); rc=$?
        assert_eq 2 "$rc" "$a is refused: $out" || { q_teardown; return 1; }
        assert_contains "$out" 'answer <N | "N M …"> [text "<line>"] [question "<text>"]' "$a: the hint shows the real shape" || { q_teardown; return 1; }
    done
    assert_eq "" "$(q_keys)" "nothing typed"
    q_teardown
}
run_test "finding 9: --option / --text / --question get a hint with the real answer shape, nothing typed" t_option_shape_hint

# ── Fable pin review 2026-11-29 (docs/research/cfg1023-pin-fable-review-2026-11-29.md) ─────────────────────────
t_pin_partial_frame_absorbed() {   # finding 1 (MAJOR)
    local out rc kind
    for kind in multi single; do
        q_setup "$kind" 1 Red Green Blue
        if [[ $kind == multi ]]; then echo submit > "$ASK/partialat"; out=$(q_run answer "1 3" question "Pick some?" "${ORD[@]}"); rc=$?
        else echo 2 > "$ASK/partialat"; out=$(q_run answer 2 question "Pick one?" "${ORD[@]}"); rc=$?; fi
        assert_eq 0 "$rc" "$kind: one half-drawn frame at the re-pin read is polled past, not an abort: $out" || { q_teardown; return 1; }
        assert_eq 1 "$(( $(cat "$ASK/partial-n" 2>/dev/null || echo 0) >= 3 ))" "$kind: the partial frame was served at the re-pin read and read past (≥3 reads at that cursor, got $(cat "$ASK/partial-n" 2>/dev/null))" || { q_teardown; return 1; }
        if [[ $kind == multi ]]; then assert_eq "[1, 3]" "$(q_answered)" "multi: Red and Blue" || { q_teardown; return 1; }
        else assert_eq 2 "$(q_answered)" "single: option 2" || { q_teardown; return 1; }; fi
        q_teardown
    done
}
run_test "pin finding 1: a partial frame at the re-pin read is polled past (multi on Submit, single on the option)" t_pin_partial_frame_absorbed

t_repin_wording() {   # finding 2: exit 3 says "nothing typed", exit 4 "Enter NOT pressed", neither claims "changed"
    q_setup single 1 Alpha Beta
    local r
    r=$( source "$RS"; RS_TMUX="$TEST_TMPDIR/fb/tmux" RS_ANSWER_STEP_WAIT=1 RS_ANSWER_POLL=0.05
         ANS_QUESTION="Pick two?" RS_ANSWER_TYPED=0; _rs_ask_repin "$Q_PID"; echo "rc=$? $RS_REASON"
         ANS_QUESTION="Pick two?" RS_ANSWER_TYPED=1; _rs_ask_repin "$Q_PID"; echo "rc=$? $RS_REASON" )
    local no_key typed; no_key=$(sed -n 1p <<<"$r"); typed=$(sed -n 2p <<<"$r")
    assert_contains "$no_key" "rc=3 " "no key yet: exit 3" || { q_teardown; return 1; }
    assert_contains "$no_key" "nothing typed" "no key yet: says nothing was typed" || { q_teardown; return 1; }
    assert_not_contains "$no_key" "Enter NOT pressed" "no key yet: no claim about an Enter" || { q_teardown; return 1; }
    assert_contains "$typed" "rc=4 " "keys went in: exit 4" || { q_teardown; return 1; }
    assert_contains "$typed" "Enter NOT pressed" "keys went in: Enter not pressed" || { q_teardown; return 1; }
    assert_contains "$typed" "'Pick one?'" "names what the screen asks" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "the re-pin types nothing"
    q_teardown
}
run_test "pin finding 2: re-pin before any key exits 3 'nothing typed'; after keys 4 'Enter NOT pressed'" t_repin_wording

t_dry_run_checks_pin() {   # finding 3
    q_setup single 1 Alpha Beta
    local out rc; out=$(q_run answer 2 question "Pick two?" --dry-run "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "a dry run plans: $out" || { q_teardown; return 1; }
    assert_contains "$out" "a real run refuses" "and says the pin does not match the screen" || { q_teardown; return 1; }
    assert_contains "$out" "'Pick one?'" "naming the screen's question" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed"
    q_teardown
}
run_test "pin finding 3: --dry-run evaluates the pin and names a refusal" t_dry_run_checks_pin

t_pin_unicode_space() {   # finding 4
    local out rc p
    for p in "$(printf 'Pick\xc2\xa0one?')" "$(printf 'Pick one?\xe2\x80\x8b')" "$(printf 'Pick\xe3\x80\x80one?')"; do
        q_setup single 1 Alpha Beta
        out=$(q_run answer 2 question "$p" "${ORD[@]}"); rc=$?
        assert_eq 0 "$rc" "a pin with an NBSP / zero-width / ideographic space matches the screen's text: $out" || { q_teardown; return 1; }
        q_teardown
    done
    q_setup single 1 Alpha Beta
    out=$(q_run answer 2 question "$(printf '\xc2\xa0\xe2\x80\x8b')" "${ORD[@]}"); rc=$?
    assert_eq 2 "$rc" "a pin of only invisible characters is a usage error, never an empty pin: $out" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed"
    q_teardown
}
run_test "pin finding 4: Unicode spaces and zero-width characters normalise on both sides; an invisible-only pin is refused" t_pin_unicode_space

# ── CFG-1377: the pin against a screen read with artifacts — never a refusal of the right question ─────────────────
# Live 2026-12-08 (pid 1929096): "screen asks '… (Recommended: all four of the first options.) ✢', not the pinned '…'" — the
# spinner glyph. Live 2026-12-09 (pid 3135544): "'… must use s the run's own layout) …', not the pinned '… must use the
# run's …'" — a stale cell at a wrapped row's end, gone a minute later. The pin stays exact otherwise (t_pin_mismatch).
PIN_CRU="Priority for the two rules-review items: CRU-291 (two notes for the monthly or rules review) and CRU-292 (the end-to-end test must use the run's own layout). Both wait for the next review anyway."
q_set_question() { python3 -c 'import json,os,sys; p=os.environ["ASK"]+"/state.json"; s=json.load(open(p)); s["q"]=sys.argv[1]; json.dump(s, open(p,"w"))' "$1"; }

t_pin_spinner_glyph() {
    q_setup single 1 Alpha Beta
    touch "$ASK/spinner"
    local out rc; out=$(q_run answer 2 question "Pick one?" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "the screen's 'Pick one? ✢' is the pinned 'Pick one?': answered: $out" || { q_teardown; return 1; }
    assert_eq "Down Enter" "$(q_keys)" "the same keys as without the glyph" || { q_teardown; return 1; }
    assert_eq 2 "$(q_answered)" "option 2"
    q_teardown
}
run_test "CFG-1377: a spinner glyph after the screen's question does not refuse the pinned question" t_pin_spinner_glyph

t_pin_stale_cell_at_wrap() {
    q_setup single 1 Alpha Beta
    q_set_question "$PIN_CRU"; touch "$ASK/stale"
    local out rc; out=$(q_run answer 1 question "$PIN_CRU" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "'… must use s' / 'the run's …' on screen is the pinned clean text: answered: $out" || { q_teardown; return 1; }
    assert_eq 1 "$(q_answered)" "option 1" || { q_teardown; return 1; }
    q_teardown
    # the items swapped is another question, stale cell or not: refused before any key
    q_setup single 1 Alpha Beta
    q_set_question "$PIN_CRU"; touch "$ASK/stale"
    out=$(q_run answer 1 question "Priority for the two rules-review items: CRU-292 (the end-to-end test must use the run's own layout) and CRU-291 (two notes for the monthly or rules review). Both wait for the next review anyway." "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "the swapped question: refused: $out" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed" || { q_teardown; return 1; }
    assert_contains "$out" "not the pinned" "names the mismatch"
    q_teardown
}
run_test "CFG-1377: a stale cell at a wrapped row's end ('use s the run's') is the pinned question; a swapped one is still refused" t_pin_stale_cell_at_wrap

t_pin_garbled_frame_settles() {
    # the garbled frame (three stray cells) lasts 3 s — longer than RS_ANSWER_STEP_WAIT=2 — then the screen reads clean: the
    # pin is near, so the screen gets RS_ANSWER_PIN_SETTLE to settle instead of a refusal
    q_setup single 1 Alpha Beta
    q_set_question "$PIN_CRU"; echo 3 > "$ASK/garbled"
    local out rc; out=$(q_run answer 2 question "$PIN_CRU" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "a garble that clears within the settle window: answered: $out" || { q_teardown; return 1; }
    assert_eq 2 "$(q_answered)" "option 2" || { q_teardown; return 1; }
    q_teardown
    # one that never clears is refused after the settle window, nothing typed
    q_setup single 1 Alpha Beta
    q_set_question "$PIN_CRU"; echo 60 > "$ASK/garbled"
    out=$(q_run answer 2 question "$PIN_CRU" "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "a garble that stays: refused: $out" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed" || { q_teardown; return 1; }
    assert_contains "$out" "sxyz" "names what the screen showed"
    q_teardown
}
run_test "CFG-1377: a garbled frame of the pinned question gets the settle window; one that stays garbled is refused" t_pin_garbled_frame_settles

# ── CFG-1390: a long question (a research session's ~1,500 characters, several paragraphs) is pinned by its OPENING — a pin ending in … ──
# Live 2026-12-09 ~08:3x: AFOS's answer was refused, "answer question is longer than 1000 characters"; the cap stays, the pin is
# the question's first ~200 characters followed by … (lib-rs-screen.py pin), and the screen's question must START with it.
LONGQ_FILE="$REPO_ROOT/setup/tests/fixtures/cfg1023/28-long-question-synthetic.txt"
RS_LIB="$REPO_ROOT/setup/scripts/lib-rs-screen.py"
_len() { python3 -c 'import sys; print(len(sys.argv[1]))' "$1"; }

t_pin_opening_long_question() {
    local full open out rc
    full=$(python3 "$RS_LIB" norm < "$LONGQ_FILE"); open=$(python3 "$RS_LIB" pin < "$LONGQ_FILE")
    q_setup single 1 Alpha Beta; q_set_question "$full"
    out=$(q_run answer 2 question "$open" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "the $(_len "$full")-character question, pinned by its opening: answered: ${out:0:300}" || { q_teardown; return 1; }
    assert_eq "Down Enter" "$(q_keys)" "the same keys as for a short question" || { q_teardown; return 1; }
    assert_eq 2 "$(q_answered)" "option 2" || { q_teardown; return 1; }
    q_teardown
    # the whole text is over the cap: a usage error that says what to send instead; nothing typed
    q_setup single 1 Alpha Beta; q_set_question "$full"
    out=$(q_run answer 2 question "$full" "${ORD[@]}"); rc=$?
    assert_eq 2 "$rc" "the whole text ($(_len "$full") characters) is over the 1000-character cap: ${out:0:300}" || { q_teardown; return 1; }
    assert_contains "$out" "1000 characters" "the cap is named" || { q_teardown; return 1; }
    assert_contains "$out" "opening" "and the message says to pin the opening instead" || { q_teardown; return 1; }
    assert_contains "$out" "…" "ending in …" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed" || { q_teardown; return 1; }
    # another question's opening (one word differs inside it): refused before any key, and the refusal names the screen's
    # question by its opening, not all 1,500 characters
    out=$(q_run answer 2 question "${open/Q-CRU-FOOD/Q-CRU-FEED}" "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "another question's opening: refused: ${out:0:300}" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed" || { q_teardown; return 1; }
    assert_contains "$out" "not the pinned" "names the mismatch" || { q_teardown; return 1; }
    assert_contains "$out" "Q-CRU-FOOD" "names the screen's question" || { q_teardown; return 1; }
    (( $(_len "$out") < 1000 )) || { echo "the refusal carries the whole screen question: $(_len "$out") characters" >&2; q_teardown; return 1; }
    # a pin of only the marker is no pin
    out=$(q_run answer 2 question "…" "${ORD[@]}"); rc=$?
    assert_eq 2 "$rc" "'…' alone needs visible text: usage error: ${out:0:200}" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed" || { q_teardown; return 1; }
    q_teardown
    # decline and chat-about take the opening too
    q_setup single 1 Alpha Beta; q_set_question "$full"
    out=$(q_run decline question "$open" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "declined with the opening pin: ${out:0:300}" || { q_teardown; return 1; }
    assert_eq "DECLINED" "$(q_answered)" "declined" || { q_teardown; return 1; }
    q_teardown
    q_setup single 1 Alpha Beta; q_set_question "$full"
    out=$(q_run chat-about question "$open" --ordered "fixture: the user picked this answer"); rc=$?   # CFG-1542 S6: no key for chat-about
    assert_eq 3 "$rc" "chat-about with the opening pin: retired as a keystroke, refused: ${out:0:300}" || { q_teardown; return 1; }
    assert_eq "None" "$(q_answered)" "nothing closed, nothing typed"
    q_teardown
}
run_test "CFG-1390: a ~1,500-character question is answered, declined or chatted about with its opening as the pin; the whole text is refused with a hint" t_pin_opening_long_question

t_dialog_hint_cuts_a_long_question() {
    local full open out hint
    full=$(python3 "$RS_LIB" norm < "$LONGQ_FILE"); open=$(python3 "$RS_LIB" pin < "$LONGQ_FILE")
    q_setup single 1 Alpha Beta; q_set_question "$full"
    out=$(q_run dialog)
    assert_contains "$out" "the question: ${full:0:120}" "the report prints the question as read" || { q_teardown; return 1; }
    assert_contains "$out" "and add: question $(printf %q "$open")" "the pin hint is the opening, shell-quoted, ready to paste" || { q_teardown; return 1; }
    assert_not_contains "$out" "and add: question $(printf %q "$full")" "never the whole text, which the driver would refuse" || { q_teardown; return 1; }
    hint=$(sed -n 's/.*and add: question \(.*\)   (the answer.*/\1/p' <<<"$out"); eval "hint=$hint"
    out=$(q_run answer 2 question "$hint" "${ORD[@]}")
    assert_eq 2 "$(q_answered)" "and the printed hint round-trips into an accepted pin: ${out:0:200}"
    q_teardown
}
run_test "CFG-1390: dialog's pin hint for a long question is its opening (…), and it round-trips" t_dialog_hint_cuts_a_long_question

t_pin_parse_messages() {   # finding 6
    q_setup single 1 Alpha Beta
    local out
    out=$(q_run answer 2 bogus "" "${ORD[@]}")
    assert_contains "$out" "usage:" "an unknown keyword is a usage error, not 'needs a non-empty line'" || { q_teardown; return 1; }
    out=$(q_run answer 2 question a question b "${ORD[@]}")
    assert_contains "$out" "named twice" "a second question pair says so" || { q_teardown; return 1; }
    out=$(q_run answer text x text y "${ORD[@]}")
    assert_contains "$out" "named twice" "a second text pair says so"
    q_teardown
}
run_test "pin finding 6: an unknown keyword gets the usage, a duplicate pair 'named twice'" t_pin_parse_messages

t_dialog_hint_pasteable() {   # finding 9
    q_setup single 1 Alpha Beta
    python3 - <<'PY'
import json, os; F = os.environ["ASK"] + "/state.json"; s = json.load(open(F)); s["q"] = 'Use "quotes" and $HOME?'; json.dump(s, open(F, "w"))
PY
    local out want; out=$(q_run dialog); want="question $(printf %q 'Use "quotes" and $HOME?')"
    assert_contains "$out" "$want" "the pin is printed ready to paste, shell-quoted" || { q_teardown; return 1; }
    out=$(q_run answer 2 question 'Use "quotes" and $HOME?' "${ORD[@]}")
    assert_eq 2 "$(q_answered)" "and that text round-trips into the pin: $out"
    q_teardown
}
run_test "pin finding 9: dialog prints the pin shell-quoted, and it round-trips" t_dialog_hint_pasteable

# ── live proof 2026-11-29 finding L1: a multiSelect draws Submit BETWEEN the Other line and `Chat about this` ─────
# (fixture 23, captured at the console). The verb numbers Submit n+1, after Chat (n); moving by those numbers
# expected Up from Submit to land on Chat — the real Up lands on the Other line, so it stopped (exit 4) after one key.
t_multi_from_submit() {
    q_setup multi submit Red Green Blue
    local out rc; out=$(q_run answer "1 3" question "Pick some?" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "the cursor starting on Submit: answered: $out" || { q_teardown; return 1; }
    assert_eq "Up Up Up Up Space Down Down Space Down Down Enter Enter" "$(q_keys)" "Up from Submit lands on the Other line" || { q_teardown; return 1; }
    assert_eq "[1, 3]" "$(q_answered)" "Red and Blue"
    q_teardown
}
run_test "L1: a multiSelect with the cursor on Submit → Up to the boxes, answered" t_multi_from_submit

t_multi_from_chat() {
    q_setup multi 5 Red Green Blue
    local out rc; out=$(q_run answer 1 "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "the cursor starting on 'Chat about this': answered: $out" || { q_teardown; return 1; }
    assert_eq "Up Up Up Up Up Space Down Down Down Down Enter Enter" "$(q_keys)" "Up from Chat passes Submit" || { q_teardown; return 1; }
    assert_eq "[1]" "$(q_answered)" "Red"
    q_teardown
}
run_test "L1: a multiSelect with the cursor on 'Chat about this' → Up past Submit, answered" t_multi_from_chat

t_multi_submit_named() {
    q_setup multi 4 Red Green
    touch "$ASK/stuck"
    local out rc; out=$(q_run answer 1 "${ORD[@]}"); rc=$?
    assert_eq 4 "$rc" "a stuck key from Chat stops the answer: $out" || { q_teardown; return 1; }
    assert_contains "$out" "'Submit'" "the expected place is named Submit" || { q_teardown; return 1; }
    assert_not_contains "$out" "Enable selected" "never the checklist's line"
    q_teardown
}
run_test "L1: a multiSelect's Submit line is named 'Submit' in a stop message, not 'Enable selected'" t_multi_submit_named

# ── CFG-1322: a long Other text, and the two ways out of a round Claude Code's dialog offers (Q-1322-DECLINE) ──────────
LONG="the other two once a and b are done and we know how many tokens we have left."
t_long_text_in_short_writes() {
    q_setup multi 1 Red Green Blue
    local out rc; out=$(q_run answer 2 text "$LONG" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "answered: $out" || { q_teardown; return 1; }
    assert_eq "[2, 4, '$LONG']" "$(q_answered)" "Green, the ticked Other box and the whole text" || { q_teardown; return 1; }
    (( $(grep -c '^TEXT:' "$ASK/keys") >= 2 )) || { echo "one write of 64+ bytes is what Claude Code drops: $(q_keys)" >&2; q_teardown; return 1; }
    assert_eq "$LONG" "$(grep '^TEXT:' "$ASK/keys" | sed 's/^TEXT://' | tr -d '\n')" "the writes join back to the text"
    q_teardown
}
run_test "CFG-1322: an 80-character Other text goes in as writes under 64 bytes and is read back from its wrapped rows" t_long_text_in_short_writes

# CFG-1390 (live 2026-12-09 08:54): the owner's answers run to several sentences (~250–400 characters); the driver typed one
# and the console showed it wrapped over three rows. The read-back must take the wrapped rows as the text (it did — the live
# refusal came from a too-short screen tail, test-remote-session.sh), and the 500-character cap gives way to 2000: a sane bound
# for one typed answer, far above what he writes.
LONG400="every chat tab stays a chat tab, so it gains an input box that is a duplicate of the primary chat input box, and AFOS knows in which input box I typed for context. So when I type into the chat tab of a separate Chrome widget, AFOS knows I am referring to that Chrome page that is open there. The same holds for a session tab pulled into the fourth column: its box talks to that session only, nothing else."
t_long_text_400() {
    local out rc n; n=$(_len "$LONG400")
    (( n >= 380 && n <= 450 )) || { echo "the text is $n characters, not ~400" >&2; return 1; }
    q_setup single 1 Alpha Beta
    out=$(q_run answer text "$LONG400" question "Pick one?" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "a $n-character, four-sentence text on a single-select: answered: ${out:0:300}" || { q_teardown; return 1; }
    assert_eq "['text', '$LONG400']" "$(q_answered)" "the whole text, read back from its wrapped rows before the Enter" || { q_teardown; return 1; }
    (( $(grep -c '^TEXT:' "$ASK/keys") >= 20 )) || { echo "typed in writes under 64 bytes: $(grep -c '^TEXT:' "$ASK/keys") writes" >&2; q_teardown; return 1; }
    q_teardown
    q_setup multi 1 Red Green Blue
    out=$(q_run answer 2 text "$LONG400" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "the same text on a multiSelect with a box: answered: ${out:0:300}" || { q_teardown; return 1; }
    assert_eq "[2, 4, '$LONG400']" "$(q_answered)" "Green, the ticked Other box and the whole text" || { q_teardown; return 1; }
    q_teardown
    # the cap: 2000 characters is the bound, 500 was MG's own answers' length
    q_setup single 1 Alpha Beta
    out=$(q_run answer text "$(printf 'w%.0s' $(seq 2001))" "${ORD[@]}"); rc=$?
    assert_eq 2 "$rc" "2001 characters: refused as a usage error: ${out:0:200}" || { q_teardown; return 1; }
    assert_contains "$out" "2000 characters" "names the cap" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed" || { q_teardown; return 1; }
    out=$(q_run answer text "$(printf 'w%.0s' $(seq 1999))" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "1999 characters go in: ${out:0:200}"
    q_teardown
}
run_test "CFG-1390: a ~400-character four-sentence Other text is typed, read back from its wrapped rows and answered; the cap is 2000, not 500" t_long_text_400

t_decline() {
    q_setup single 1 Alpha Beta
    local out rc; out=$(q_run decline question "Pick one?" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "declined: $out" || { q_teardown; return 1; }
    assert_eq "Escape" "$(q_keys)" "Esc alone — Claude Code's 'Esc to cancel'" || { q_teardown; return 1; }
    assert_eq "DECLINED" "$(q_answered)" "the round is declined" || { q_teardown; return 1; }
    assert_contains "$out" "declined" "the report says so"
    q_teardown
    q_setup single 1 Alpha Beta
    out=$(q_run decline question "Something else?" "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "another question on screen than the pinned one: refused: $out" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed" || { q_teardown; return 1; }
    out=$(q_run decline "${ORD[@]}" bogus); rc=$?
    assert_eq 2 "$rc" "a stray word is a usage error: $out" || { q_teardown; return 1; }
    out=$(q_run decline); rc=$?
    assert_eq 3 "$rc" "no --ordered and no care shift: the typing gate refuses: $out" || { q_teardown; return 1; }
    touch "$ASK/approval"
    out=$(q_run decline "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "an approval dialog is not a question to decline: $out" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed"
    q_teardown
}
run_test "decline: Esc on the open question (pinned) → declined; another question, a stray word, no gate, an approval dialog → nothing typed" t_decline

t_chat_about() {   # CFG-1542 S6: retired as a keystroke — Claude Code 2.1.339+ draws no 'Chat about this' line; the slot route stays (held lib)
    q_setup multi 1 Red Green Blue
    local out rc; out=$(q_run chat-about question "Pick some?" --ordered "fixture: the user picked this answer"); rc=$?
    assert_eq 3 "$rc" "chat-about presses no key: refused (exit 3): $out" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed — even on a 2.1.280 screen that still has the line" || { q_teardown; return 1; }
    assert_eq "None" "$(q_answered)" "the round untouched" || { q_teardown; return 1; }
    assert_contains "$out" "decline" "the refusal names decline + send as the way" || { q_teardown; return 1; }
    assert_contains "$out" "slot" "and the slot route while a hook holds the question"
    q_teardown
    q_setup single 2 Alpha Beta
    out=$(q_run chat-about --ordered "fixture: the user picked this answer" --last-resort "fixture: trying anyway"); rc=$?
    assert_eq 2 "$rc" "--last-resort does not reopen it: chat-about is not a keystroke verb (usage, exit 2): $out" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed"
    q_teardown
    q_setup single 1 Alpha Beta
    out=$(q_run chat-about --dry-run --ordered "fixture: the user picked this answer"); rc=$?
    assert_eq 0 "$rc" "dry run: $out" || { q_teardown; return 1; }
    assert_contains "$out" "NO key" "the plan says no key is pressed" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed"
    q_teardown
}
run_test "chat-about is retired as a keystroke (S6): refused with decline + send named, --last-resort is no way in, --dry-run says NO key" t_chat_about

# ── CFG-1542 S6: keys only as a labelled last resort; the 2.1.348 picker layout (fixtures cc348/ask-*.txt) ────────────────────
t_s6_answer_needs_last_resort() {
    q_setup single 1 Alpha Beta
    local out rc; out=$(q_run answer 2 --ordered "fixture: the user picked this answer"); rc=$?
    assert_eq 3 "$rc" "the user's order alone presses no key any more: $out" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed" || { q_teardown; return 1; }
    assert_contains "$out" "--last-resort" "the refusal names the flag" || { q_teardown; return 1; }
    assert_contains "$out" "AFOS card" "and the slot route" || { q_teardown; return 1; }
    out=$(q_run decline question "Pick one?" --ordered "fixture: the user picked this answer"); rc=$?
    assert_eq 3 "$rc" "decline too (Esc is a key): $out" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed" || { q_teardown; return 1; }
    out=$(q_run answer 2 --dry-run --ordered "fixture: the user picked this answer"); rc=$?
    assert_eq 0 "$rc" "the dry run still plans: $out" || { q_teardown; return 1; }
    assert_contains "$out" "NO key without --last-resort" "and says a real run would refuse"
    q_teardown
}
run_test "S6: answer and decline without --last-resort are refused (exit 3), nothing typed; the dry run says so" t_s6_answer_needs_last_resort

t_s6_cc348_single() {
    q_setup single 1 Alpha Beta; touch "$ASK/cc348"
    local out rc; out=$(q_run answer 2 question "Pick one?" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "2.1.348 layout (Ask · Pick, indented options, 'Type something else', no Chat row): answered: $out" || { q_teardown; return 1; }
    assert_eq "Down Enter" "$(q_keys)" "one verified Down, then Enter" || { q_teardown; return 1; }
    assert_eq 2 "$(q_answered)" "option 2" || { q_teardown; return 1; }
    assert_contains "$out" "KEYSTROKE_ANSWER" "the report says the keys were a logged last resort"
    q_teardown
    q_setup single 1 Alpha Beta; touch "$ASK/cc348"
    out=$(q_run answer text "hello there" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "a text on 'Type something else': $out" || { q_teardown; return 1; }
    assert_eq "Down Down TEXT:hello there Enter" "$(q_keys)" "onto the Other line (3rd), the text, Enter" || { q_teardown; return 1; }
    assert_eq "['text', 'hello there']" "$(q_answered)" "the text answer"
    q_teardown
    q_setup single 1 Alpha Beta; touch "$ASK/cc348"
    out=$(q_run answer 3 "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "'Type something else' by number is refused as before: $out" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed" || { q_teardown; return 1; }
    assert_not_contains "$out" "Chat about this" "no Chat row is mentioned on a 2.1.348 screen"
    q_teardown
}
run_test "S6: the 2.1.348 single-select — option, Other text, the Other by number refused — through the real code path" t_s6_cc348_single

t_s6_cc348_multi() {
    q_setup multi 1 Red Green Blue; touch "$ASK/cc348"
    local out rc; out=$(q_run answer "1 3" question "Pick some?" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "2.1.348 multiSelect (boxes, 'Type something else', Submit as the last line): answered: $out" || { q_teardown; return 1; }
    assert_eq "Space Down Down Space Down Down Enter" "$(q_keys)" "tick 1, onto 3, tick, past the Other onto Submit (no Chat row below), Enter — no review page on 2.1.348" || { q_teardown; return 1; }
    assert_eq "[1, 3]" "$(q_answered)" "1 and 3 submitted"
    q_teardown
    q_setup multi 1 Red Green Blue; touch "$ASK/cc348" "$ASK/multiq"
    out=$(q_run answer 1 "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "a 2.1.348 round's tab row ('Ask  Colors   Size   Submit') counts two questions: answer refuses, answer-all takes it: $out" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed" || { q_teardown; return 1; }
    assert_contains "$out" "2-question" "names the count"
    q_teardown
}
run_test "S6: the 2.1.348 multiSelect — boxes, Submit as the last line, no review page; a round's tab row counts its questions" t_s6_cc348_multi

# ── CFG-1476 (live 2026-12-12 16:52–18:12, pid 1929096): the AFOS hold ran out, Claude Code drew its own picker with a 15-character
# header, lib-rs-screen.py found no anchor, and answer / decline / chat-about ALL refused "cannot be read — nothing typed": the AFOS
# card had no way out, the console was the only rescue. Now: that header reads; and a picker whose options really cannot be read
# still has Decline — Esc, with the open question confirmed from the session's transcript — while the other verbs say so and name it.
t_long_header_reads() {
    q_setup single 1 Alpha Beta
    touch "$ASK/longhead"
    local out rc; out=$(q_run answer 2 question "Pick one?" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "a 15-character header: answered: ${out:0:200}" || { q_teardown; return 1; }
    assert_eq 2 "$(q_answered)" "option 2" || { q_teardown; return 1; }
    q_teardown
    q_setup single 1 Alpha Beta
    touch "$ASK/longhead"
    out=$(q_run decline question "Pick one?" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "declined through the screen as before: ${out:0:200}" || { q_teardown; return 1; }
    assert_eq "Escape" "$(q_keys)" "one Esc" || { q_teardown; return 1; }
    assert_not_contains "$out" "transcript" "the screen path, not the fallback"
    q_teardown
}
run_test "CFG-1476: a one-question header longer than 12 characters is read — answer and decline work through the screen" t_long_header_reads

t_unread_refusals_name_decline() {
    q_setup single 1 Alpha Beta
    touch "$ASK/nohead"
    local out rc v
    for v in "answer 2"; do
        out=$(q_run $v "${ORD[@]}"); rc=$?
        assert_eq 3 "$rc" "$v on an unreadable picker: refused: ${out:0:300}" || { q_teardown; return 1; }
        assert_eq "" "$(q_keys)" "$v: nothing typed" || { q_teardown; return 1; }
        assert_contains "$out" "cannot be read" "$v: says what is wrong" || { q_teardown; return 1; }
        assert_contains "$out" "Decline" "$v: names the way out" || { q_teardown; return 1; }
        assert_contains "$out" "picker is up" "$v: says the picker IS up (the console shows it)" || { q_teardown; return 1; }
    done
    out=$(q_run chat-about --ordered "fixture: the user picked this answer"); rc=$?   # CFG-1542 S6: chat-about presses no key on any screen
    assert_eq 3 "$rc" "chat-about on an unreadable picker: refused (retired as a keystroke): ${out:0:300}" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "chat-about: nothing typed" || { q_teardown; return 1; }
    assert_contains "$out" "decline" "chat-about: names decline as the way out" || { q_teardown; return 1; }
    out=$(q_run answer 2 question "Pick?" "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "with a pin too: refused, nothing typed: ${out:0:200}" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed" || { q_teardown; return 1; }
    assert_contains "$out" "Decline" "names the way out"
    q_teardown
}
run_test "CFG-1476: answer and chat-about on a picker whose options cannot be read refuse, say so plainly and name Decline" t_unread_refusals_name_decline

t_unread_decline_from_transcript() {
    # the pin AFOS sends is the TRANSCRIPT's question text (aos/dialog.py ask_open → pin): here "Pick?" (q_setup's transcript),
    # not the screen's "Pick one?" — the fallback checks it against the transcript, the only exact source left
    q_setup single 1 Alpha Beta
    touch "$ASK/nohead"
    local out rc; out=$(q_run decline question "Pick?" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "declined from the transcript: ${out:0:300}" || { q_teardown; return 1; }
    assert_eq "Escape" "$(q_keys)" "Esc alone" || { q_teardown; return 1; }
    assert_eq "DECLINED" "$(q_answered)" "the round is declined" || { q_teardown; return 1; }
    assert_contains "$out" "transcript" "the report says the question came from the transcript" || { q_teardown; return 1; }
    assert_eq 1 "$(q_result_in)" "its tool_result is in the transcript" || { q_teardown; return 1; }
    q_teardown
    q_setup single 1 Alpha Beta   # the opening pin (CFG-1390) and no pin work the same way
    touch "$ASK/nohead"
    out=$(q_run decline question "Pic…" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "an opening pin: ${out:0:200}" || { q_teardown; return 1; }
    q_teardown
    q_setup single 1 Alpha Beta
    touch "$ASK/nohead"
    out=$(q_run decline "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "no pin: the open question is declined: ${out:0:200}" || { q_teardown; return 1; }
    assert_eq "DECLINED" "$(q_answered)" "declined"
    q_teardown
    q_setup single 1 Alpha Beta   # the dry run says what a real run does here, and types nothing
    touch "$ASK/nohead"
    out=$(q_run decline --dry-run question "Pick?" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "dry run: $out" || { q_teardown; return 1; }
    assert_contains "$out" "declines from the transcript" "the plan names the fallback" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed" || { q_teardown; return 1; }
    out=$(q_run decline --dry-run question "Other?" "${ORD[@]}"); rc=$?
    assert_contains "$out" "a real run refuses" "with another pin the plan says a real run refuses" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed"
    q_teardown
}
run_test "CFG-1476: decline on an unreadable picker — Esc once, the open question confirmed from the transcript (pin, opening, none)" t_unread_decline_from_transcript

t_unread_decline_refusals() {
    q_setup single 1 Alpha Beta
    touch "$ASK/nohead"
    local out rc; out=$(q_run decline question "Something else?" "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "the transcript asks another question than the pinned one: refused: ${out:0:300}" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed" || { q_teardown; return 1; }
    assert_contains "$out" "Pick?" "names the transcript's question" || { q_teardown; return 1; }
    rm -f "$CC/projects/p/sid-$Q_PID.jsonl"   # no transcript readable: nothing confirms the open question — never Esc blind
    out=$(q_run decline question "Pick?" "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "no transcript: refused: ${out:0:300}" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed" || { q_teardown; return 1; }
    assert_contains "$out" "transcript" "says what is missing" || { q_teardown; return 1; }
    assert_contains "$out" "console" "and that the console declines it" || { q_teardown; return 1; }
    out=$(q_run decline question "Pick?"); rc=$?
    assert_eq 3 "$rc" "no --ordered and no care shift: the typing gate refuses first: ${out:0:200}" || { q_teardown; return 1; }
    assert_eq "" "$(q_keys)" "nothing typed"
    q_teardown
    q_setup single 1 Alpha Beta   # Esc went in, the picker stays: exit 4, Esc never repeated
    touch "$ASK/nohead" "$ASK/stuck"
    out=$(q_run decline question "Pick?" "${ORD[@]}"); rc=$?
    assert_eq 4 "$rc" "the picker still up after Esc: exit 4: ${out:0:300}" || { q_teardown; return 1; }
    assert_eq "Escape" "$(q_keys)" "one Esc, not repeated" || { q_teardown; return 1; }
    assert_contains "$out" "NOT repeated" "says so"
    q_teardown
    q_setup single 1 Alpha Beta   # the picker gone, but the transcript never gets the result: exit 4, not "declined"
    touch "$ASK/nohead" "$ASK/noresult"
    out=$(q_run decline question "Pick?" "${ORD[@]}"); rc=$?
    assert_eq 4 "$rc" "no tool_result in the transcript: not confirmed: ${out:0:300}" || { q_teardown; return 1; }
    assert_contains "$out" "transcript holds no answer" "names the missing result"
    q_teardown
}
run_test "CFG-1476: the unreadable-picker decline refuses on another question, no transcript, no gate; exit 4 when Esc shows no effect or no result" t_unread_decline_refusals

suite_summary
