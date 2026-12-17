#!/usr/bin/env bash
# remote-session-held-lib.sh — the driver's answer verbs while the target's hook HOLDS its AskUserQuestion for AFOS (CFG-1395).
# Sourced by remote-session.sh after remote-session-round-lib.sh; not run.
#
# While afd-ask.sh (global/hooks) holds a session's question, no picker is on that session's screen — the tool has not
# started — so `answer`, `answer-all`, `decline` and `chat-about` would find nothing to press. The hook publishes the exact
# tool input in $AFD_MSG_DIR/.ask/<sid>.json and takes <sid>.answer (the format of global/hooks/lib-afd-askslot.sh): these
# verbs write that file instead of typing, checked against the slot's questions the way the hook checks them — the pin
# (`question "<text>"`) must match the question's text (whitespace collapsed, or its opening when the pin ends in …), a
# number must be one of its options, one pick on a single-select, `skip` leaves a question unanswered, at least one answered;
# `chat-about` closes the round with no line (the caller's `send` brings the line, as today). Then the lib waits up to
# RS_HELD_WAIT s (default 10) for the hook to take the file; a caretaker's `--caretaker` and the typing gate apply as for the
# keys (rs_safety_check ran before). A session on another machine, or one whose hook does not hold the question, is not
# affected: rs_held_slot says no and the dialog lib types as before.

RS_HELD_WAIT="${RS_HELD_WAIT:-10}"
RS_HELD_SLOT=""   # rs_held_slot: the slot file

# rs_held_slot <pid> — 0 while <pid>'s session has a live hold (its record's sessionId names a slot whose holder pid runs);
# RS_HELD_SLOT = the slot path. A dead hook's slot is removed. Pure bash.
rs_held_slot() {
    local sid s line pid
    RS_HELD_SLOT=""
    sid=$(rs_session_field "$1" sessionId "$(rs_cc_dir_of "$1")" 2>/dev/null); [[ -n "$sid" ]] || return 1
    s="${AFD_MSG_DIR:-$HOME/.afd-msgs}/.ask/$sid.json"
    [[ -f "$s" ]] || return 1
    { read -r line < "$s" || [[ -n "$line" ]]; } 2>/dev/null || return 1   # a last line without a newline still counts
    [[ "$line" =~ \"pid\":[[:space:]]*([0-9]+) ]] && pid="${BASH_REMATCH[1]}" || return 1
    if kill -0 "$pid" 2>/dev/null; then RS_HELD_SLOT="$s"; return 0; fi
    rm -f "$s" "${s%.json}.answer"
    return 1
}

# rs_held_answer <pid> <answer|answer-all|decline|chat-about> — the verb's answer (ANS_* / ROUND_*, as rs_answer_args /
# rs_round_args / rs_pin_args left them) written into the hold's slot. 0 taken (RS_ANSWER_PICKED says what); 3 nothing
# written (RS_REASON: the pin does not match, a number is out of range, the hold went); 4 written but not taken within
# RS_HELD_WAIT s (RS_REASON; the file stays — the hook takes it when it wakes, or removes it with the hold).
rs_held_answer() {
    local pid="$1" verb="$2" out k groups=() end
    RS_REASON="" RS_ANSWER_TYPED=0 RS_ANSWER_PICKED=""
    rs_held_slot "$pid" || { RS_REASON="pid $pid's question is no longer held for AFOS — nothing written"; return 3; }
    case "$verb" in
        answer)     groups=("${ANS_QUESTION:-}" "${ANS_OPTS[*]:-}" "${ANS_TEXT:-}" 0) ;;
        answer-all) for (( k = 1; k <= RS_ROUND_N; k++ )); do
                        groups+=("${ROUND_Q[k]}" "${ROUND_OPTS[k]:-}" "${ROUND_TEXT[k]:-}" "${ROUND_SKIP[k]:-0}")
                    done ;;
        decline|chat-about) groups=("${ANS_QUESTION:-}" "" "" 0) ;;
        *) RS_REASON="rs_held_answer: $verb is not an answer verb"; return 3 ;;
    esac
    out=$(RS_HELD_VERB="$verb" python3 -I - "$RS_HELD_SLOT" "${groups[@]}" <<'PY'
import json, os, sys
slot = json.load(open(sys.argv[1]))
qs = (slot.get("tool_input") or {}).get("questions") or []
g = sys.argv[2:]
groups = [g[i:i + 4] for i in range(0, len(g), 4)]
verb = os.environ["RS_HELD_VERB"]
norm = lambda t: " ".join(str(t or "").split())
def pinned(pin, q):
    """as lib-rs-screen.py reads a pin: the whole text, or its opening when the pin ends in …"""
    pin, q = norm(pin), norm(q)
    return not pin or pin == q or (pin.endswith("…") and q.startswith(pin[:-1].rstrip()))
def fail(msg):
    print("ERR " + msg); sys.exit(0)
if verb in ("decline", "chat-about"):
    if not pinned(groups[0][0], qs[0].get("question") if qs else ""):
        fail("the held question is '%s', not the pinned '%s'" % (norm(qs[0].get("question") if qs else "")[:80], norm(groups[0][0])[:80]))
    rec = {"kind": "decline"} if verb == "decline" else {"kind": "chat", "line": ""}
    said = "declined" if verb == "decline" else "closed with 'Chat about this' (your line follows with send)"
else:
    if verb == "answer" and len(qs) != 1:
        fail("the held round has %d questions; answer-all takes the whole round" % len(qs))
    if len(groups) != len(qs):
        fail("the held round has %d questions, %d given" % (len(qs), len(groups)))
    answers, said = [], []
    for i, (q, (pin, opts, text, skip)) in enumerate(zip(qs, groups), 1):
        if not pinned(pin, q.get("question")):
            fail("question %d is '%s', not the pinned '%s'" % (i, norm(q.get("question"))[:80], norm(pin)[:80]))
        labels = [o.get("label", "") for o in (q.get("options") or [])]
        if skip == "1":
            answers.append({"picks": [], "text": ""}); said.append("%d: no answer" % i); continue
        picks = sorted({int(n) for n in opts.split() if n.isdigit()})
        if any(n < 1 or n > len(labels) for n in picks):
            fail("question %d has %d options, not %s" % (i, len(labels), opts))
        if not q.get("multiSelect") and text:
            picks = []
        if not q.get("multiSelect") and len(picks) > 1:
            fail("question %d takes one option" % i)
        answers.append({"picks": picks, "text": text})
        said.append("%d: %s" % (i, ", ".join([labels[n - 1] for n in picks] + (["text '%s'" % text[:40]] if text else []))))
    if not any(a["picks"] or a["text"] for a in answers):
        fail("every question skipped is no round to send — decline is the verb for that")
    rec = {"kind": "answers", "answers": answers}
rec.update(via="driver", at=int(__import__("time").time()))
path = sys.argv[1][:-5] + ".answer"
tmp = path + ".tmp.%d" % os.getpid()
with open(tmp, "w") as fh:
    fh.write(json.dumps(rec) + "\n")
os.replace(tmp, path)
print("OK " + "; ".join(said) if isinstance(said, list) else "OK " + said)
PY
    ) || { RS_REASON="the held question of pid $pid could not be read — nothing written"; return 3; }
    [[ "$out" == OK* ]] || { RS_REASON="${out#ERR } — nothing written"; return 3; }
    RS_ANSWER_PICKED="${out#OK }"; RS_ANSWER_TYPED=1
    local ans="${RS_HELD_SLOT%.json}.answer"
    end=$(( SECONDS + RS_HELD_WAIT ))
    while [[ -f "$ans" ]]; do
        (( SECONDS >= end )) && { RS_REASON="the answer was written into pid $pid's AFOS slot but its hook has not taken it within $RS_HELD_WAIT s — it will when it wakes; not retyped"; return 4; }
        rs_held_slot "$pid" || { RS_REASON="pid $pid's hold ended before it took the answer (answered elsewhere or released) — the answer was dropped"; rm -f "$ans"; return 3; }
        sleep "${RS_ANSWER_POLL:-0.2}"
    done
    return 0
}

# rs_held_report <pid> — `dialog` on a held question: the report a picker gets (CFG-1023's format, read by a voice assistant
# — `  the question: <text>` — the caretaker and AFOS's fallback card), built from the slot instead of the screen: a head
# line `pid N shows an AskUserQuestion … — K options, the cursor on 1:`, the options numbered (`[ ] ` boxes on a
# multiSelect), `  the question: <the whole text, whitespace collapsed>`, the `answer with:` line and the pin hint (the
# whole text or, long, its opening ending in …, as `lib-rs-screen.py pin` makes it). A round of several questions gets the
# `answer-all` line and every question's text (`  q <k>: …`), which the screen could never show. 0 printed; 1 no live hold.
rs_held_report() {
    rs_held_slot "$1" || return 1
    RS_HELD_PID="$1" RS_HELD_SCREEN_PY="${RS_SCREEN_PY:-${RS_LIB_DIR:-$(dirname "${BASH_SOURCE[0]}")}/lib-rs-screen.py}" python3 -I - "$RS_HELD_SLOT" <<'PY'
import json, os, shlex, subprocess, sys
slot = json.load(open(sys.argv[1])); pid = os.environ["RS_HELD_PID"]
qs = (slot.get("tool_input") or {}).get("questions") or []
norm = lambda t: " ".join(str(t or "").split())
def pin(text):
    try:
        return subprocess.run(["python3", os.environ["RS_HELD_SCREEN_PY"], "pin"], input=text, capture_output=True, text=True, timeout=10).stdout.strip() or norm(text)
    except (OSError, subprocess.SubprocessError):
        return norm(text)
if not qs:
    print("pid %s shows an AskUserQuestion held for AFOS by its hook; its questions cannot be read here — answer it in that terminal" % pid); sys.exit(0)
q = qs[0]; opts = [norm(o.get("label")) for o in (q.get("options") or []) if isinstance(o, dict)]; multi = bool(q.get("multiSelect"))
print("pid %s shows an AskUserQuestion held for AFOS by its hook (no picker on its screen; an answer goes into its slot) — %d options, the cursor on 1:" % (pid, len(opts)))
for i, o in enumerate(opts, 1):
    print("  %d. %s%s" % (i, "[ ] " if multi else "", o))
gate = "(the user's pick only — in a care shift or by the user's explicit order)"
if len(qs) > 1:
    print("a %d-question AskUserQuestion: answer handles one question only — answer-all takes the whole round (q \"<question text>\" <N | \"N M …\"> [text \"<line>\"] per question, in the console's order; the texts are below) %s" % (len(qs), gate))
    for k, qq in enumerate(qs, 1):
        print("  q %d%s: %s" % (k, " (boxes to tick)" if qq.get("multiSelect") else "", norm(qq.get("question"))))
    sys.exit(0)
print("  the question: %s" % norm(q.get("question")))
if multi:
    print("answer with: remote-session.sh %s answer \"<the numbers of the boxes to tick>\" [text \"<line>\"] | answer text \"<line>\" %s" % (pid, gate))
else:
    print("answer with: remote-session.sh %s answer <one number> | answer text \"<line>\" %s" % (pid, gate))
print("  and add: question %s   (the answer is then refused when another question stands there)" % shlex.quote(pin(norm(q.get("question")))))
PY
}

# rs_held_dry <pid> — the dry-run line for an answer verb while the question is held (a held permission's line: rs_perm_dry)
rs_held_dry() {
    rs_held_slot "$1" && echo "  (pid $1's question is held for AFOS by its hook: a real run writes the answer into $RS_HELD_SLOT's slot, no key)"
    declare -F rs_perm_dry >/dev/null && rs_perm_dry "$1"
    return 0
}

# CFG-1542 S4: a tool PERMISSION request held for AFOS — its own lib, sourced here so the driver needs no further source line
# shellcheck source=remote-session-perm-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/remote-session-perm-lib.sh" 2>/dev/null || true
