#!/usr/bin/env bash
# Tests for setup/scripts/remote-session-dialog-lib.sh + the driver's `dialog` / `answer-dialog` actions —
# CFG-1023 slice 2: answer ONE Claude Code approval dialog (folder trust, MCP server, MCP checklist, external
# imports) in another session, by the option NUMBER the user picked (decision Q-1023-OPTREF), a checklist by the subset
# to keep ticked (Q-1023-MULTI), "all future MCP servers" when the user picks it (Q-1023-ALLFUTURE).
#
# The target here is a fixture /proc pid whose tmux pane is a fake: `send-keys` drives a small dialog simulator and
# `capture-pane` prints its screen in Claude Code's layout (as in setup/tests/fixtures/cfg1023/), so every key the
# verb sends and every screen it reads is the real code path. The screen parser itself runs on the real captures
# in test-rs-screen.sh; the WSL key path (tty-inject.py --key) in test-remote-session-submit-lib.sh.
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/lib-remote-session-fixture.sh"
suite_header "remote-session-dialog-lib.sh + answer-dialog (CFG-1023 slice 2)"

# ── the fake pane: a dialog simulator ────────────────────────────────────────
# g_setup <label> <single|checklist> <cursor> <option>... — a claude pid at a dialog in fake tmux pane %9.
# Checklist options start ticked (as Claude Code's do). Enter on a checklist item records ENTER-OFF-ACTION (real CC
# toggles that box instead; the verb never does it) and the selected `Enable selected` line is drawn simpler than in
# fixture 06 — the parser itself is tested on 06 in test-rs-screen.sh. Flags in $DLG: stuck (keys do nothing), noclose (Enter
# does nothing), ask (the screen shows an AskUserQuestion instead), log (once answered the screen keeps the dialog
# above the banner, as the WSL path's script(1) log does — tmux redraws it away), residue (once answered only the
# dialog's head and guide words remain, no option can be read), flicker (Enter makes the NEXT screen read alone
# unreadable — a WSL partial frame — and the dialog is then back unchanged), keyfail (holds an exit code: every key
# fails with it, typing nothing), noise (Enter does nothing, and foreign words then follow the guide). $DLG/keys: every key sent, one per line.
g_setup() {
    a_setup
    DLG="$TEST_TMPDIR/dlg"; rm -rf "$DLG"; mkdir -p "$DLG" "$TEST_TMPDIR/fb"; : > "$DLG/keys"; export DLG
    local label="$1" kind="$2" cursor="$3"; shift 3
    python3 - "$label" "$kind" "$cursor" "$@" > "$DLG/state.json" <<'PY'
import json, sys
label, kind, cursor, opts = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4:]
print(json.dumps({"label": label, "kind": kind, "cursor": cursor, "opts": opts, "ticked": [1] * len(opts), "answered": None}))
PY
    cat > "$DLG/sim.py" <<'PY'
import json, os, sys
D = os.environ["DLG"]; F = D + "/state.json"; s = json.load(open(F))
HEAD = {"folder-trust": ["Accessing workspace:", "/tmp/proj",
                         "Quick safety check: Is this a project you created or one you trust? (Like your own code)"],
        "external-imports": ["Allow external CLAUDE.md file imports?", "External imports:", "/tmp/other/x.md"],
        "mcp-server": ["New MCP server found in this project: dummy"],
        "permission": ["Bash command", "Write the probe marker", "echo PROBE > probe.txt", "Do you want to proceed?"],   # CFG-1542 S4: numbered options
        # CFG-1768: the auto-mode refusal's approval prompt, COMPOSED (setup/tests/fixtures/cfg1768/README.md) — numbered options too
        "auto-deny": ["Bash command blocked by auto mode", "Remove the stale build output", "╌" * 40, "rm -rf build/", "╌" * 40,
                      "Auto mode: [Destructive or Unwanted Action] The command deletes a directory recursively.", "Do you want to allow it?"]}
n, ck = len(s["opts"]), s["kind"] == "checklist"
if sys.argv[1] == "key":
    k = sys.argv[2]
    if s["answered"] is None and not os.path.exists(D + "/stuck"):
        if k == "Down": s["cursor"] = min(n + 1 if ck else n, s["cursor"] + 1)
        elif k == "Up": s["cursor"] = max(1, s["cursor"] - 1)
        elif k == "Space" and ck and s["cursor"] <= n: s["ticked"][s["cursor"] - 1] ^= 1
        elif k == "Enter" and os.path.exists(D + "/flicker"): open(D + "/flicker-left", "w").write("1")
        elif k == "Enter" and os.path.exists(D + "/noise"): open(D + "/entered", "w").write("1")
        elif k == "Enter" and not os.path.exists(D + "/noclose"):
            if ck and s["cursor"] != n + 1: s["answered"] = "ENTER-OFF-ACTION"
            elif ck: s["answered"] = [i + 1 for i, t in enumerate(s["ticked"]) if t]
            else: s["answered"] = s["cursor"]
    json.dump(s, open(F, "w")); sys.exit(0)
BANNER = " ▐▛███▜▌   Claude Code v2.1.280\n  ▝▜█████▛▘  Opus 5.5 (1M context) with xhigh effort · Claude Max\n  /tmp/proj\n" \
         + "─" * 40 + "\n❯ \n" + "─" * 40 + "\n  ⏵⏵ auto mode on (shift+tab to cycle)"
if os.path.exists(D + "/flicker-left"):
    os.remove(D + "/flicker-left")   # a partial frame: the dialog's own head, its options not drawn yet
    print("\n".join(["  %d new MCP servers found in this project" % n] if ck else ["  " + h for h in HEAD[s["label"]]]))
    sys.exit(0)
if s["answered"] is not None and os.path.exists(D + "/residue"):
    print("  %d new MCP servers found in this project\n Space to select · Esc to reject all" % n); sys.exit(0)
if s["answered"] is not None and not os.path.exists(D + "/log"):
    print(BANNER); sys.exit(0)
if os.path.exists(D + "/ask"):
    if os.path.exists(D + "/stale"):   # the startup trust dialog, answered long ago, still above it (a log tail)
        print("\n".join("  " + h for h in HEAD["folder-trust"]) + "\n  ❯ No, exit\n    Yes, I trust this folder\n"
              + "  Enter to confirm · Esc to cancel\n" + BANNER)
    one = os.path.exists(D + "/ask1")   # ask1: ONE question — no tab row, ↑/↓ in its footer (CC 2.1.280 binary)
    tabs = "☐ Single" if one else "←  ☐ Single  ✔ Submit  →"
    nav = "↑/↓ to navigate" if one else "Tab/Arrow keys to navigate"
    print(tabs + "\nPick one?\n❯ 1. Alpha\n     First\n  2. Beta\n     Second\n  3. Type something.\n"
          + "─" * 40 + "\n  4. Chat about this\nEnter to select · " + nav + " · Esc to cancel"); sys.exit(0)
out = ["─" * 40]
if ck:
    out += ["  %d new MCP servers found in this project" % n, "  Select any you wish to enable."]
    for i, o in enumerate(s["opts"], 1):
        out.append(("  ❯ " if s["cursor"] == i else "    ") + ("[✔] " if s["ticked"][i - 1] else "[ ] ") + o)
    cc348 = os.path.exists(D + "/cc348")   # Claude Code 2.1.341+ lower-cases every hint (fixtures cc348/mcp-checklist.txt, trust.txt)
    out += [("     ❯ " if s["cursor"] == n + 1 else "       ") + "Enable selected",
            "  space to select · esc to reject all" if cc348 else " Space to select · Esc to reject all"]
else:
    out += ["  " + h for h in HEAD[s["label"]]]
    for i, o in enumerate(s["opts"], 1):
        out.append(("  ❯ " if s["cursor"] == i else "    ") + o)
    out.append("  enter to confirm · esc to cancel" if os.path.exists(D + "/cc348") else "  Enter to confirm · Esc to cancel")
if os.path.exists(D + "/noise") and s["answered"] is None and os.path.exists(D + "/entered"):
    out.append("  spinner frames thinking about something unrelated here")   # noise: foreign words after the guide
if s["answered"] is not None:   # log: the answered dialog stays in the log, erased line by line, then the banner
    sys.stdout.write("\n".join(out) + "\x1b[2K\x1b[1A" * (len(out) - 1) + "\x1b[2K\r" + BANNER + "\n"); sys.exit(0)
print("\n".join(out))
PY
    cat > "$TEST_TMPDIR/fb/tmux" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  display)      cat "$DLG/pane-tty" ;;
  capture-pane) python3 "$DLG/sim.py" show ;;
  send-keys)    [[ "$4" == -l && "$5" == -- ]] && set -- "${@:1:4}" "${@:6}"; [[ "$4" == -l ]] && { echo "TEXT:$5" >> "$DLG/keys"; exit 0; }
                [[ -f "$DLG/keyfail" ]] && exit "$(cat "$DLG/keyfail")"   # keyfail: every key fails with that code
                echo "$4" >> "$DLG/keys"; python3 "$DLG/sim.py" key "$4" ;;
esac
EOF
    chmod +x "$TEST_TMPDIR/fb/tmux"
    G_PID=$(a_spawn claude /dev/pts/41 /tmp/proj claude)
    rm -f "$CC/sessions/$G_PID.json"   # a claude at a startup dialog has written no session record yet
    printf 'TMUX_PANE=%%9\0' > "$PROC/$G_PID/environ"; echo /dev/pts/41 > "$DLG/pane-tty"
}
g_teardown() { unset DLG; a_teardown; }
# g_run <driver args after the pid> — the driver's main on G_PID, its keys going to the fake pane
g_run() {
    ( source "$RS"; RS_TMUX="$TEST_TMPDIR/fb/tmux" RS_ANSWER_STEP_WAIT=1 RS_ANSWER_GONE_WAIT="${G_GONE_WAIT:-1}" RS_ANSWER_POLL=0.05
      RS_START_PID=1 main "$G_PID" "$@" 2>&1 )
}
g_keys()     { paste -sd' ' "$DLG/keys"; }
g_answered() { python3 -c 'import json,os; print(json.load(open(os.environ["DLG"]+"/state.json"))["answered"])'; }
# --last-resort (CFG-1542 S6): keys go into a console only as a labelled last resort; without it the verb refuses (t_s6_*)
ORD=(--ordered "fixture: the user picked this option" --last-resort "fixture: a startup dialog has no slot route")

# ── answer-dialog: the single-choice dialogs ─────────────────────────────────
t_mcp_pick_first() {
    g_setup mcp-server single 3 "Use this MCP server" "Use this and all future MCP servers in this project" \
        "Continue without using this MCP server"
    local out rc; out=$(g_run answer-dialog mcp-server 1 "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "answered: $out" || { g_teardown; return 1; }
    assert_eq "Up Up Enter" "$(g_keys)" "two Up from the default (the LAST option), then Enter" || { g_teardown; return 1; }
    assert_eq 1 "$(g_answered)" "the dialog took option 1" || { g_teardown; return 1; }
    assert_contains "$out" "Use this MCP server" "the report quotes the option chosen"
    g_teardown
}
run_test "MCP server: option 1 from the default on 3 → Up Up Enter, dialog answered with 1" t_mcp_pick_first

t_mcp_all_future() {
    g_setup mcp-server single 3 "Use this MCP server" "Use this and all future MCP servers in this project" \
        "Continue without using this MCP server"
    local out rc; out=$(g_run answer-dialog mcp-server 2 "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "answered: $out" || { g_teardown; return 1; }
    assert_eq "2" "$(g_answered)" "'all future MCP servers' is allowed when the user picks it (Q-1023-ALLFUTURE)"
    g_teardown
}
run_test "MCP server: option 2 ('all future') is answered when picked" t_mcp_all_future

t_trust_yes() {
    g_setup folder-trust single 1 "No, exit" "Yes, I trust this folder"
    local out rc; out=$(g_run answer-dialog folder-trust 2 "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "answered: $out" || { g_teardown; return 1; }
    assert_eq "Down Enter" "$(g_keys)" "one Down from 'No, exit', then Enter" || { g_teardown; return 1; }
    assert_eq 2 "$(g_answered)" "trusted"
    g_teardown
}
run_test "folder trust: option 2 → Down Enter, trusted" t_trust_yes

t_cursor_already_there() {
    g_setup external-imports single 1 "No, disable external imports" "Yes, allow external imports"
    local out rc; out=$(g_run answer-dialog external-imports 1 "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "answered: $out" || { g_teardown; return 1; }
    assert_eq "Enter" "$(g_keys)" "the cursor is already on 1: Enter alone"
    g_teardown
}
run_test "external imports: the cursor already on the option → Enter alone" t_cursor_already_there

# ── answer-dialog: the MCP checklist ─────────────────────────────────────────
t_checklist_subset() {
    g_setup mcp-server checklist 1 dummy-a dummy-b dummy-c
    local out rc; out=$(g_run answer-dialog mcp-server "1 3" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "answered: $out" || { g_teardown; return 1; }
    assert_eq "Down Space Down Down Enter" "$(g_keys)" \
        "untick 2 only (all start ticked), walk to 'Enable selected', Enter" || { g_teardown; return 1; }
    assert_eq "[1, 3]" "$(g_answered)" "exactly 1 and 3 enabled (Q-1023-MULTI)"
    g_teardown
}
run_test "MCP checklist: keep '1 3' → untick 2, Enable selected, 1 and 3 enabled" t_checklist_subset

t_checklist_all() {
    g_setup mcp-server checklist 1 dummy-a dummy-b
    local out rc; out=$(g_run answer-dialog mcp-server "2 1" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "answered: $out" || { g_teardown; return 1; }
    assert_eq "Down Down Enter" "$(g_keys)" "every box already as wanted: straight to 'Enable selected'" || { g_teardown; return 1; }
    assert_eq "[1, 2]" "$(g_answered)" "both enabled"
    g_teardown
}
run_test "MCP checklist: keep all → no Space, straight to Enable selected" t_checklist_all

# Review finding 2 (2026-11-27): on the WSL path the script(1) log keeps an answered dialog above the banner, and the
# checklist's guide was not one rs_screen_dialog knew, so the answered checklist still read as up → a false exit 4.
t_checklist_log_tail() {
    g_setup mcp-server checklist 1 dummy-a dummy-b dummy-c; touch "$DLG/log"
    local out rc; out=$(g_run answer-dialog mcp-server "1 3" "${ORD[@]}"); rc=$?
    assert_eq "[1, 3]" "$(g_answered)" "the servers were enabled" || { g_teardown; return 1; }
    assert_eq 0 "$rc" "the answered checklist under the banner reads as gone → exit 0: $out"
    g_teardown
}
run_test "MCP checklist, WSL log screen (dialog stays above the banner): answered → exit 0, not a false 4" t_checklist_log_tail

t_single_log_tail() {
    g_setup folder-trust single 1 "No, exit" "Yes, I trust this folder"; touch "$DLG/log"
    local out rc; out=$(g_run answer-dialog folder-trust 2 "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "the answered trust dialog under the banner reads as gone → exit 0: $out"
    g_teardown
}
run_test "folder trust, WSL log screen: answered → exit 0" t_single_log_tail

t_gone_when_unreadable() {
    g_setup mcp-server checklist 1 dummy-a dummy-b; touch "$DLG/residue"
    # it returns at its third read; 20 s only bounds a loaded machine (three reads did not fit in 4 s at load 33)
    local out rc; out=$(G_GONE_WAIT=20 g_run answer-dialog mcp-server "1 2" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "the dialog's words remain but no option can be read any more, poll after poll → gone: $out"
    g_teardown
}
run_test "after Enter, a screen that keeps reading as no readable dialog counts as gone (exit 0)" t_gone_when_unreadable

t_flicker_not_gone() {
    g_setup folder-trust single 1 "No, exit" "Yes, I trust this folder"; touch "$DLG/flicker"
    local out rc; out=$(g_run answer-dialog folder-trust 2 "${ORD[@]}"); rc=$?
    assert_eq 4 "$rc" "ONE unreadable read (a partial frame) with the dialog back unchanged is not gone → exit 4: $out"
    assert_eq "Down Enter" "$(g_keys)" "Enter once, never repeated"
    g_teardown
}
run_test "after Enter, one unreadable frame and the same dialog again is NOT gone (exit 4)" t_flicker_not_gone

# Re-review MINOR 1: the word heuristic alone said "gone" while the same dialog was still readable. Gone needs positive
# evidence: the same signature still readable on screen is never gone.
t_readable_not_gone() {
    g_setup folder-trust single 1 "No, exit" "Yes, I trust this folder"; touch "$DLG/noise"
    local out rc; out=$(g_run answer-dialog folder-trust 2 "${ORD[@]}"); rc=$?
    assert_eq 4 "$rc" "foreign words after the guide, the dialog still readable unchanged → not gone, exit 4: $out"
    assert_eq "Down Enter" "$(g_keys)" "Enter once, never repeated"
    g_teardown
}
run_test "after Enter, the same dialog still readable under foreign words is NOT gone (exit 4)" t_readable_not_gone

# ── answer-dialog: refusals before any key (exit 3) ──────────────────────────
t_wrong_label() {
    g_setup mcp-server single 3 "Use this MCP server" "Use this and all future MCP servers in this project" \
        "Continue without using this MCP server"
    local out rc; out=$(g_run answer-dialog folder-trust 2 "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "another dialog than the one named → exit 3: $out" || { g_teardown; return 1; }
    assert_eq "" "$(g_keys)" "nothing typed" || { g_teardown; return 1; }
    assert_contains "$out" "mcp-server" "the report names the dialog that IS up"
    g_teardown
}
run_test "a dialog other than the one named is refused, nothing typed (exit 3)" t_wrong_label

t_permission_prompt_reported_once_numbered_and_never_answered_by_key() {
    # CFG-1542 S4: a tool permission prompt on screen (no hook holding it — e.g. a session without the S4 hook) is READ with each
    # option's number once (was "1. 1. Yes"), named with its routes, and answer-dialog never types into it
    g_setup permission single 1 "1. Yes" "2. Yes, and always allow access to /tmp/proj from this project" "3. No"
    local out rc; out=$(g_run dialog); rc=$?
    assert_eq 0 "$rc" "dialog reads it: $out" || { g_teardown; return 1; }
    assert_contains "$out" "shows a tool permission prompt (\"Do you want to proceed?\" — held for AFOS by its hook while AFOS is open, CFG-1542 S4" "named with its routes" || { g_teardown; return 1; }
    assert_contains "$out" "  1. Yes" "the first option, its number once" || { g_teardown; return 1; }
    assert_not_contains "$out" "1. 1. Yes" "never doubled" || { g_teardown; return 1; }
    assert_contains "$out" "  3. No" "the last option" || { g_teardown; return 1; }
    assert_contains "$out" "a tool permission prompt: answer-dialog does not answer it — the AFOS card does while its hook holds it" "and how it is answered" || { g_teardown; return 1; }
    assert_not_contains "$out" "answer with:" "no key line" || { g_teardown; return 1; }
    out=$(g_run answer-dialog folder-trust 1 "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "answer-dialog on a permission prompt → exit 3: $out" || { g_teardown; return 1; }
    assert_eq "" "$(g_keys)" "nothing typed" || { g_teardown; return 1; }
    assert_contains "$out" "shows the permission dialog, not folder-trust" "the report names the dialog that IS up"
    out=$(g_run answer-dialog permission 1 "${ORD[@]}"); rc=$?
    assert_eq 2 "$rc" "answer-dialog permission is a usage error: $out" || { g_teardown; return 1; }
    assert_contains "$out" "never answers a tool permission prompt" "naming the AFOS route" || { g_teardown; return 1; }
    assert_eq "" "$(g_keys)" "still nothing typed"
    g_teardown
}
run_test "S4: a permission prompt is reported with each number once and named with its routes; answer-dialog refuses it (exit 3 / usage 2), nothing typed" t_permission_prompt_reported_once_numbered_and_never_answered_by_key

t_out_of_range() {
    g_setup folder-trust single 1 "No, exit" "Yes, I trust this folder"
    local out rc; out=$(g_run answer-dialog folder-trust 3 "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "option 3 of 2 → exit 3: $out" || { g_teardown; return 1; }
    assert_eq "" "$(g_keys)" "nothing typed" || { g_teardown; return 1; }
    out=$(g_run answer-dialog folder-trust "1 2" "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "two options for a single-choice dialog → exit 3: $out" || { g_teardown; return 1; }
    out=$(g_run answer-dialog mcp-server "1 1" "${ORD[@]}" 2>&1); rc=$?
    assert_eq 3 "$rc" "a wrong label AND a repeated number: refused either way" || { g_teardown; return 1; }
    assert_eq "" "$(g_keys)" "still nothing typed"
    g_teardown
}
run_test "an option out of range, or several for a single-choice dialog, is refused (exit 3)" t_out_of_range

t_ask_refused() {
    g_setup mcp-server single 1 "Use this MCP server"; touch "$DLG/ask"
    local out rc; out=$(g_run answer-dialog mcp-server 1 "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "an AskUserQuestion on screen → exit 3: $out" || { g_teardown; return 1; }
    assert_eq "" "$(g_keys)" "nothing typed"
    g_teardown
}
run_test "an AskUserQuestion on screen is not an approval dialog: refused (exit 3)" t_ask_refused

# Review finding 1 (BLOCKER) end to end: a ONE-question AskUserQuestion under the answered trust dialog. The screen
# named folder-trust, so `answer-dialog folder-trust 1` would have pressed Enter into the question.
t_ask1_under_trust_refused() {
    g_setup folder-trust single 1 "No, exit" "Yes, I trust this folder"; touch "$DLG/ask" "$DLG/ask1" "$DLG/stale"
    local out rc; out=$(g_run answer-dialog folder-trust 1 "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "refused before any key: $out" || { g_teardown; return 1; }
    assert_eq "" "$(g_keys)" "nothing typed" || { g_teardown; return 1; }
    assert_contains "$out" "AskUserQuestion" "the report names what IS up"
    g_teardown
}
run_test "a one-question AskUserQuestion under a stale trust dialog: answer-dialog refuses, nothing typed (exit 3)" t_ask1_under_trust_refused

t_dialog_ask_named() {
    g_setup folder-trust single 1 "No, exit" "Yes, I trust this folder"; touch "$DLG/ask" "$DLG/ask1" "$DLG/stale"
    local out rc; out=$(g_run dialog); rc=$?
    assert_contains "$out" "AskUserQuestion" "dialog headlines the question (review finding 5): $out" || { g_teardown; return 1; }
    assert_not_contains "$out" "folder-trust" "never the stale dialog above it" || { g_teardown; return 1; }
    assert_not_contains "$out" "answer-dialog" "and offers no answer-dialog line for it" || { g_teardown; return 1; }
    assert_contains "$out" "answer <one number> | answer text" "it offers the answer verb instead (CFG-1023 answer, 2026-11-28)" || { g_teardown; return 1; }
    assert_eq "" "$(g_keys)" "read-only"
    g_teardown
}
run_test "dialog: an AskUserQuestion under a stale trust dialog is named as such, no answer-dialog line (finding 5)" t_dialog_ask_named

t_huge_option_number() {   # Fable review 2026-11-29 finding 2 (answer verb review): bash arithmetic wraps
    g_setup mcp-server checklist 1 dummy-a dummy-b
    local out rc; out=$(g_run answer-dialog mcp-server 18446744073709551615 "${ORD[@]}"); rc=$?
    assert_eq 2 "$rc" "a 20-digit option number is a usage error, never 'below N': $out" || { g_teardown; return 1; }
    assert_eq "" "$(g_keys)" "nothing typed"
    g_teardown
}
run_test "answer-dialog: an option number longer than three digits is a usage error (no arithmetic wrap)" t_huge_option_number

t_no_dialog() {
    g_setup mcp-server single 1 "Use this MCP server"
    python3 -c 'import json,os; f=os.environ["DLG"]+"/state.json"; s=json.load(open(f)); s["answered"]=1; json.dump(s,open(f,"w"))'
    local out rc; out=$(g_run answer-dialog mcp-server 1 "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "the prompt, no dialog → exit 3: $out" || { g_teardown; return 1; }
    assert_eq "" "$(g_keys)" "nothing typed"
    g_teardown
}
run_test "no dialog on screen: refused, nothing typed (exit 3)" t_no_dialog

t_gate() {
    g_setup folder-trust single 1 "No, exit" "Yes, I trust this folder"
    local out rc; out=$(g_run answer-dialog folder-trust 2); rc=$?
    assert_eq 3 "$rc" "no care shift, no --ordered → the typing gate refuses (exit 3): $out" || { g_teardown; return 1; }
    assert_eq "" "$(g_keys)" "nothing typed"
    g_teardown
}
run_test "outside a care shift and without the user's order: the typing gate refuses (exit 3)" t_gate

t_usage() {
    local out rc
    out=$(bash "$RS" 4242 answer-dialog folder-trust 2>&1); rc=$?
    assert_eq 2 "$rc" "no option → usage, exit 2: $out" || return 1
    out=$(bash "$RS" 4242 answer-dialog some-dialog 1 2>&1); rc=$?
    assert_eq 2 "$rc" "an unknown dialog label → exit 2: $out" || return 1
    out=$(bash "$RS" 4242 answer-dialog folder-trust "1 x" 2>&1); rc=$?
    assert_eq 2 "$rc" "a non-number option → exit 2: $out"
}
run_test "answer-dialog usage: a known label and option number(s) are required (exit 2)" t_usage

# ── answer-dialog: typed, then not as expected (exit 4) ──────────────────────
t_key_without_effect() {
    g_setup mcp-server single 3 "Use this MCP server" "Use this and all future MCP servers in this project" \
        "Continue without using this MCP server"; touch "$DLG/stuck"
    local out rc; out=$(g_run answer-dialog mcp-server 1 "${ORD[@]}"); rc=$?
    assert_eq 4 "$rc" "a key that did not move the cursor → exit 4: $out" || { g_teardown; return 1; }
    assert_eq "Up" "$(g_keys)" "it stopped after that key — no further key, NO Enter" || { g_teardown; return 1; }
    assert_contains "$out" "cursor" "the report says what the screen showed"
    g_teardown
}
run_test "a key without its effect on screen stops the answer before Enter (exit 4)" t_key_without_effect

t_not_closed() {
    g_setup folder-trust single 1 "No, exit" "Yes, I trust this folder"; touch "$DLG/noclose"
    local out rc; out=$(g_run answer-dialog folder-trust 2 "${ORD[@]}"); rc=$?
    assert_eq 4 "$rc" "Enter pressed, dialog still up → exit 4: $out" || { g_teardown; return 1; }
    assert_eq "Down Enter" "$(g_keys)" "one Enter, never repeated"
    g_teardown
}
run_test "a dialog still up after Enter is reported, Enter not repeated (exit 4)" t_not_closed

# Review finding 6: a key refused before anything went in (tty-inject 2/3: nothing injected) is exit 3, not 4 + the
# "read its transcript" note; a part-way one (5) or an unknown failure stays exit 4.
t_key_refusal_codes() {
    # Only codes that prove nothing went in are "nothing typed": rs_send_key's own refusals and tty-inject.py's 2/3
    # (refused before the first ioctl). A tmux or Konsole failure cannot prove it — qdbus exits 2 on ANY D-Bus error,
    # NoReply after its 25 s timeout included, with the key still queued in Konsole (re-review MINOR 2).
    a_setup; local inj="$TEST_TMPDIR/inj" tm="$TEST_TMPDIR/tm" qd="$TEST_TMPDIR/qd" got
    printf '#!/bin/sh\nexit 3\n' > "$inj"; printf '#!/bin/sh\nexit 3\n' > "$tm"; printf '#!/bin/sh\nexit 2\n' > "$qd"
    chmod +x "$inj" "$tm" "$qd"
    got=$( source "$RS" >/dev/null 2>&1; rs_gate_armed() { return 0; }; rs_alive() { return 0; }
           RS_INJECT="$inj" RS_INJECTOR=x RS_TMUX="$tm" RS_QDBUS="$qd"
           for t in "wsl /dev/pts/9" "tmux %9" "konsole org.kde.konsole-1 /Sessions/1"; do
               RS_ANSWER_TYPED=0; rs_send_key 4242 down "$t"; _rs_dlg_sent $?; printf '%s=%s ' "${t%% *}" "$?"
           done )
    assert_eq "wsl=3 tmux=4 konsole=4 " "$got" "tty-inject 3 → nothing typed (3); tmux / qdbus failures → may have typed (4)"
    a_teardown
}
run_test "key refusal codes: tty-inject 2/3 is 'nothing typed'; a tmux or Konsole failure is not" t_key_refusal_codes

t_key_not_delivered() {
    g_setup mcp-server single 3 "Use this MCP server" "Use this and all future MCP servers in this project" \
        "Continue without using this MCP server"; echo 3 > "$DLG/keyfail"
    local out rc; out=$(g_run answer-dialog mcp-server 1 "${ORD[@]}"); rc=$?
    assert_eq 4 "$rc" "a tmux send-keys failure cannot prove nothing went in → exit 4: $out" || { g_teardown; return 1; }
    assert_contains "$out" "never repeat blind" "with the blind-typing note" || { g_teardown; return 1; }
    assert_eq "" "$(g_keys)" "(the fake pane received nothing)"
    g_teardown
}
run_test "a key the tmux path failed to deliver → exit 4 with the blind note (it cannot prove nothing went in)" t_key_not_delivered

# ── dialog: read-only, the numbered options for the user's choice ────────────
t_dialog_lists() {
    g_setup mcp-server single 3 "Use this MCP server" "Use this and all future MCP servers in this project" \
        "Continue without using this MCP server"
    local out rc; out=$(g_run dialog); rc=$?
    assert_eq 0 "$rc" "read: $out" || { g_teardown; return 1; }
    assert_contains "$out" "1. Use this MCP server" "options numbered in screen order (Q-1023-OPTREF)" || { g_teardown; return 1; }
    assert_contains "$out" "3. Continue without using this MCP server" "the last one" || { g_teardown; return 1; }
    assert_contains "$out" "answer-dialog mcp-server" "how to answer it" || { g_teardown; return 1; }
    assert_contains "$out" "the user's pick only" "and only with the option the user picked (decision Q-CARE-HINT, 2026-11-29)" || { g_teardown; return 1; }
    assert_contains "$out" "by the user's explicit order" "the hint's scope is worded for any user (CFG-1174 D9)" || { g_teardown; return 1; }
    assert_not_contains "$out" "by his " "never the owner's pronoun" || { g_teardown; return 1; }
    assert_eq "" "$(g_keys)" "read-only: nothing typed, no gate needed"
    g_teardown
}
run_test "dialog: lists the numbered options and how to answer — read-only, outside the gate" t_dialog_lists

t_dialog_checklist() {
    g_setup mcp-server checklist 1 dummy-a dummy-b
    local out; out=$(g_run dialog)
    assert_contains "$out" "1. [✔] dummy-a" "a checklist shows its boxes" || { g_teardown; return 1; }
    assert_contains "$out" "to keep ticked" "and says the numbers are the boxes to keep"
    g_teardown
}
run_test "dialog: a checklist shows each box and how to name the subset" t_dialog_checklist

t_dialog_none() {
    g_setup mcp-server single 1 "Use this MCP server"
    python3 -c 'import json,os; f=os.environ["DLG"]+"/state.json"; s=json.load(open(f)); s["answered"]=1; json.dump(s,open(f,"w"))'
    local out rc; out=$(g_run dialog); rc=$?
    assert_eq 1 "$rc" "no dialog → exit 1: $out"
    g_teardown
}
run_test "dialog: no dialog on screen → exit 1" t_dialog_none

# ── CFG-1322: tty-inject.py --chunk and the esc key (the WSL path's half of a dialog text and a declined round) ───────
t_inject_chunks() {
    local out
    out=$(TTY_INJECT_PROC=/nonexistent python3 - "$REPO_ROOT/setup/scripts/tty-inject.py" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("ti", sys.argv[1]); ti = importlib.util.module_from_spec(spec); spec.loader.exec_module(ti)
text = "the other two once a and b are done and we know how many tokens we have left."
w = ti.writes(text, False, 0, (), 32)
print(len(w), max(len(d) for _, d in w), b"".join(d for _, d in w).decode() == text, [p for p, _ in w][:3])
w1 = ti.writes(text, False, 0)
print(len(w1), len(w1[0][1]))
print(ti.chunks("ä" * 20, 5))   # 2-byte characters never straddle a write: 4 characters (8 bytes) would be 5+ bytes
print(ti.writes("", False, 0, ("esc",)), ti.writes("", False, 0, ("tab",)))
print(ti.parse(["--chunk", "32", "--no-cr", "/dev/pts/9", "hi"])[6], ti.parse(["--no-cr", "/dev/pts/9", "hi"])[6])
PY
)
    assert_eq "3 32 True [0, 0.1, 0.1]" "$(sed -n 1p <<<"$out")" "77 bytes → 3 writes of at most 32 bytes, KEY_GAP apart, nothing lost" || return 1
    assert_eq "1 77" "$(sed -n 2p <<<"$out")" "without --chunk the text is still ONE write (send's prompt line)" || return 1
    assert_contains "$(sed -n 3p <<<"$out")" "b'\\xc3\\xa4\\xc3\\xa4'" "chunks hold whole characters" || return 1
    assert_eq "[(0, b'\\x1b')] [(0, b'\\t')]" "$(sed -n 4p <<<"$out")" "esc is a lone ESC byte, tab a TAB" || return 1
    assert_eq "32 0" "$(sed -n 5p <<<"$out")" "--chunk parsed; absent = 0"
    local rc=0; python3 "$REPO_ROOT/setup/scripts/tty-inject.py" --chunk 64 --no-cr /dev/pts/9 hi 2>/dev/null || rc=$?
    assert_eq 2 "$rc" "--chunk 64 is refused: that is the one-token read"
}
run_test "tty-inject.py --chunk: a dialog text in writes under 64 bytes, whole characters; esc / tab keys" t_inject_chunks

# ── CFG-1542 S6: keys only as a labelled, LOGGED last resort (MG Q-1542-9 "label now, delete later"; Q-1542-6 the usage-limit
# menu may be typed, warned each time; Q-1542-11 /exit, /clear, send, startup are outside "answering") ─────────────────────
S6_LOG="" S6_NOTIFY=""
s6_env() {   # the log, the AFK flag's path and a Telegram stub for one g_run: s6_env <afk 0|1>
    S6_LOG="$TEST_TMPDIR/rs.log"; S6_NOTIFY="$TEST_TMPDIR/fb/notify"; : > "$S6_NOTIFY.calls"
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s"\n' "$S6_NOTIFY.calls" > "$S6_NOTIFY"; chmod +x "$S6_NOTIFY"
    rm -f "$TEST_TMPDIR/afk"; (( $1 )) && : > "$TEST_TMPDIR/afk"
    export RS_GATE_LOG="$S6_LOG" RS_AFK_FILE="$TEST_TMPDIR/afk" RS_NOTIFY_CMD="$S6_NOTIFY"
}
s6_unenv() { unset RS_GATE_LOG RS_AFK_FILE RS_NOTIFY_CMD; }

t_s6_last_resort_required() {
    g_setup folder-trust single 1 "No, exit" "Yes, I trust this folder"; s6_env 0
    local out rc; out=$(g_run answer-dialog folder-trust 2 --ordered "fixture: the user picked this option"); rc=$?
    assert_eq 3 "$rc" "the user's order alone no longer presses keys: refused (exit 3): ${out:0:300}" || { s6_unenv; g_teardown; return 1; }
    assert_eq "" "$(g_keys)" "nothing typed" || { s6_unenv; g_teardown; return 1; }
    assert_contains "$out" "--last-resort" "the refusal names the flag" || { s6_unenv; g_teardown; return 1; }
    assert_contains "$out" "slot" "and the slot route" || { s6_unenv; g_teardown; return 1; }
    assert_eq 0 "$(grep -c KEYSTROKE_ANSWER "$S6_LOG"; true)" "a refusal is no use: nothing logged (the gate log holds its 'passed' line, so the file exists)" || { s6_unenv; g_teardown; return 1; }
    assert_eq 1 "$(g_answered | grep -c None)" "the dialog is untouched"
    s6_unenv; g_teardown
}
run_test "S6: answer-dialog without --last-resort is refused (exit 3), nothing typed, the flag and the slot route named, nothing logged" t_s6_last_resort_required

t_s6_last_resort_logged_and_warned() {
    g_setup folder-trust single 1 "No, exit" "Yes, I trust this folder"; s6_env 1
    local out rc line; out=$(g_run answer-dialog folder-trust 2 "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "with --last-resort the dialog is answered: $out" || { s6_unenv; g_teardown; return 1; }
    assert_eq "Down Enter" "$(g_keys)" "the keys as before" || { s6_unenv; g_teardown; return 1; }
    assert_contains "$out" "last resort" "the report says it was a last resort" || { s6_unenv; g_teardown; return 1; }
    line=$(grep KEYSTROKE_ANSWER "$S6_LOG"); assert_eq 1 "$(grep -c KEYSTROKE_ANSWER "$S6_LOG")" "exactly one KEYSTROKE_ANSWER line: $(cat "$S6_LOG")" || { s6_unenv; g_teardown; return 1; }
    [[ "$line" =~ ^[0-9T:-]+\ KEYSTROKE_ANSWER\ $G_PID@proj\ answer-dialog\ folder-trust\ fixture:\ a\ startup\ dialog\ has\ no\ slot\ route\ \|\ answered:\ option\ 2 ]] \
        || { echo "log line shape: '$line'" >&2; s6_unenv; g_teardown; return 1; }
    assert_eq 1 "$(wc -l < "$S6_NOTIFY.calls")" "AFK on: one Telegram line" || { s6_unenv; g_teardown; return 1; }
    assert_contains "$(cat "$S6_NOTIFY.calls")" "--channel telegram" "through the notify path's telegram channel" || { s6_unenv; g_teardown; return 1; }
    assert_contains "$(cat "$S6_NOTIFY.calls")" "folder-trust" "naming the dialog" || { s6_unenv; g_teardown; return 1; }
    assert_contains "$(cat "$S6_NOTIFY.calls")" "no slot route" "and the reason given"
    s6_unenv; g_teardown
}
run_test "S6: with --last-resort the keys go in, one KEYSTROKE_ANSWER <pid>@<project> <verb> <dialog> <why> line is logged and AFK gets one Telegram line" t_s6_last_resort_logged_and_warned

t_s6_no_telegram_without_afk_and_an_incomplete_answer_is_logged_too() {
    g_setup mcp-server single 3 "Use this MCP server" "Use this and all future MCP servers in this project" \
        "Continue without using this MCP server"; touch "$DLG/stuck"; s6_env 0
    local out rc; out=$(g_run answer-dialog mcp-server 1 "${ORD[@]}"); rc=$?
    assert_eq 4 "$rc" "a key without its effect: exit 4 as before: ${out:0:200}" || { s6_unenv; g_teardown; return 1; }
    assert_eq 1 "$(grep -c 'KEYSTROKE_ANSWER .* answer-dialog mcp-server .* | incomplete (exit 4)' "$S6_LOG")" "keys went in: logged with the outcome: $(cat "$S6_LOG")" || { s6_unenv; g_teardown; return 1; }
    assert_eq 0 "$(wc -l < "$S6_NOTIFY.calls")" "AFK off: no Telegram line"
    s6_unenv; g_teardown
}
run_test "S6: an answer that stopped after a key is logged as incomplete; without AFK nothing goes to Telegram" t_s6_no_telegram_without_afk_and_an_incomplete_answer_is_logged_too

t_s6_cc348_hints_answered() {
    g_setup folder-trust single 1 "No, exit" "Yes, I trust this folder and its repository"; touch "$DLG/cc348"; s6_env 0
    local out rc; out=$(g_run answer-dialog folder-trust 2 "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "2.1.348's lower-cased hint ('enter to confirm · esc to cancel') and repository variant: answered: $out" || { s6_unenv; g_teardown; return 1; }
    assert_eq "Down Enter" "$(g_keys)" "Down, Enter" || { s6_unenv; g_teardown; return 1; }
    assert_eq 2 "$(g_answered)" "option 2 taken"
    s6_unenv; g_teardown
    g_setup mcp-server checklist 1 dummy-a dummy-b dummy-c; touch "$DLG/cc348"; s6_env 0
    out=$(g_run answer-dialog mcp-server "1 3" "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "2.1.348 checklist ('space to select · esc to reject all'): answered: $out" || { s6_unenv; g_teardown; return 1; }
    assert_eq "[1, 3]" "$(g_answered)" "1 and 3 enabled"
    s6_unenv; g_teardown
}
run_test "S6: the 2.1.348 lower-cased hints — trust (repository variant) and the MCP checklist — are answered as on 2.1.280" t_s6_cc348_hints_answered

t_s6_keystroke_report() {
    a_setup; s6_env 0
    local now old out; printf -v now '%(%FT%T)T' -1; printf -v old '%(%FT%T)T' $(( $(printf '%(%s)T' -1) - 10 * 86400 ))
    printf '%s gate passed answer → pid 1\n%s KEYSTROKE_ANSWER 1@proj answer-dialog folder-trust why one | answered: option 2\n%s KEYSTROKE_ANSWER 2@other answer ask why two | answered: option 1\n%s KEYSTROKE_ANSWER 3@proj answer-dialog folder-trust why three | incomplete (exit 4): x\n' \
        "$now" "$now" "$now" "$old" > "$S6_LOG"
    out=$(RS_START_PID=1 bash "$RS" keystroke-report 2>&1)
    assert_eq "KEYSTROKE_REPORT days=7 total=2" "$(sed -n 1p <<<"$out")" "the last 7 days: two uses (got: $out)" || { s6_unenv; a_teardown; return 1; }
    assert_eq "1 answer-dialog folder-trust" "$(sed -n 2p <<<"$out")" "counted per verb and dialog" || { s6_unenv; a_teardown; return 1; }
    assert_eq "1 answer ask" "$(sed -n 3p <<<"$out")" "the second pair" || { s6_unenv; a_teardown; return 1; }
    assert_eq 2 "$(grep -c '^[0-9T:-]* KEYSTROKE_ANSWER' <<<"$out")" "the lines themselves follow" || { s6_unenv; a_teardown; return 1; }
    out=$(RS_START_PID=1 bash "$RS" keystroke-report --days 30 2>&1)
    assert_eq "KEYSTROKE_REPORT days=30 total=3" "$(sed -n 1p <<<"$out")" "--days 30 counts the 10-day-old use too" || { s6_unenv; a_teardown; return 1; }
    rm -f "$S6_LOG"; out=$(RS_START_PID=1 bash "$RS" keystroke-report 2>&1)
    assert_eq "KEYSTROKE_REPORT days=7 total=0" "$(sed -n 1p <<<"$out")" "no log: zero (the delete-after-a-week count)" || { s6_unenv; a_teardown; return 1; }
    out=$(RS_START_PID=1 bash "$RS" keystroke-report 4242 2>&1); local rc=$?
    assert_eq 2 "$rc" "a target is a usage error: $out" || { s6_unenv; a_teardown; return 1; }
    out=$(RS_START_PID=1 bash "$RS" 4242 send hi --last-resort x 2>&1); rc=$?
    assert_eq 2 "$rc" "--last-resort on send is a usage error (send is outside 'answering', Q-1542-11): $out"
    s6_unenv; a_teardown
}
run_test "S6: keystroke-report counts the KEYSTROKE_ANSWER lines of the last N days per verb and dialog; zero without a log" t_s6_keystroke_report

# ── CFG-1768: the auto-mode refusal's approval prompt (composed, fixtures/cfg1768/README.md) is read and answered by key ──────
t_autodeny_dialog_reported_and_answered() {
    g_setup auto-deny single 1 "1. Yes" "2. Yes, and don't ask again for commands like this in /tmp/proj" "3. No"
    local out rc; out=$(g_run dialog); rc=$?
    assert_eq 0 "$rc" "dialog reads it: $out" || { g_teardown; return 1; }
    assert_contains "$out" "shows the auto-mode refusal prompt" "named" || { g_teardown; return 1; }
    assert_contains "$out" "  1. Yes" "option 1, its number once" || { g_teardown; return 1; }
    assert_not_contains "$out" "1. 1. Yes" "never doubled" || { g_teardown; return 1; }
    assert_contains "$out" "  3. No" "option 3" || { g_teardown; return 1; }
    assert_contains "$out" "  the refusal: Bash — Destructive or Unwanted Action" "what the classifier refused and why, for the card" || { g_teardown; return 1; }
    assert_contains "$out" "  the call: rm -rf build/" "the call itself" || { g_teardown; return 1; }
    assert_contains "$out" "answer with: remote-session.sh $G_PID answer-dialog auto-deny <one number>" "the key line: the console's own options" || { g_teardown; return 1; }
    out=$(g_run answer-dialog auto-deny 3 "${ORD[@]}"); rc=$?
    assert_eq 0 "$rc" "answered: $out" || { g_teardown; return 1; }
    assert_eq "Down Down Enter" "$(g_keys)" "from option 1 to 3, one verified key at a time, Enter once" || { g_teardown; return 1; }
    assert_eq 3 "$(g_answered)" "the dialog took option 3 (No)" || { g_teardown; return 1; }
    assert_contains "$out" "3. No" "the report quotes the option chosen"
    g_teardown
}
run_test "CFG-1768: the auto-deny prompt is reported with the refusal, the call and its numbered options; answer-dialog auto-deny 3 → Down Down Enter" t_autodeny_dialog_reported_and_answered

t_autodeny_dialog_wrong_label_and_unknown_selector_refused() {
    g_setup auto-deny single 1 "1. Yes" "2. Yes, and don't ask again for commands like this in /tmp/proj" "3. No"
    local out rc; out=$(g_run answer-dialog folder-trust 1 "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "another label on the auto-deny prompt → exit 3: $out" || { g_teardown; return 1; }
    assert_eq "" "$(g_keys)" "nothing typed" || { g_teardown; return 1; }
    assert_contains "$out" "shows the auto-deny dialog, not folder-trust" "the report names the dialog that IS up" || { g_teardown; return 1; }
    g_teardown
    # an unknown numbered selector (no content anchor) is never answered as auto-deny: no key into a dialog AFOS cannot name
    g_setup permission single 1 "1. Yes" "2. No"
    out=$(g_run answer-dialog auto-deny 2 "${ORD[@]}"); rc=$?
    assert_eq 3 "$rc" "auto-deny on a permission prompt → exit 3: $out" || { g_teardown; return 1; }
    assert_eq "" "$(g_keys)" "nothing typed"
    g_teardown
}
run_test "CFG-1768: answer-dialog refuses the auto-deny prompt under another label and any other dialog under auto-deny — nothing typed" t_autodeny_dialog_wrong_label_and_unknown_selector_refused

suite_summary
