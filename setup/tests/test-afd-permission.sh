#!/usr/bin/env bash
# Tests for global/hooks/afd-permission.sh + lib-afd-permslot.sh (CFG-1542 S4; the permission part of CFG-1523): a session's
# tool PERMISSION request (Claude Code's "Do you want to proceed?") is HELD by the PermissionRequest hook as a slot of kind
# `permission` ($AFD_MSG_DIR/.ask/<sid>.perm.json) while AFOS is running, answered from the AFOS card as data (<sid>.perm.answer:
# allow once / always / deny with words) and returned as Claude Code's documented decision; under AFK it goes to Telegram like a
# question (y / n / text, MG Q-1542-3); nobody answering ends in a DENY (MG Q-1542-4), never an allow and never silence after a
# hold; without AFOS and AFK the hook steps aside (exit 0, no output) so the console dialog alone stands. Payload shapes are
# those measured 2026-12-17 on 2.1.280 and 2.1.348 (plan S4 result). Nothing here reaches a network or a live session.
source "$(dirname "$0")/test-helpers.sh"

HOOK="$REPO_ROOT/global/hooks/afd-permission.sh"
LIB="$REPO_ROOT/global/hooks/lib-afd-permslot.sh"

suite_header "afd-permission.sh (a tool permission request held for AFOS — CFG-1542 S4)"

setup_env() {
    export HOME="$TEST_TMPDIR/home"
    export AFD_MSG_DIR="$HOME/.afd-msgs" AFD_AFK_POLL_INTERVAL=1 AFD_ASK_POLL=0.3 AFD_AFOS_WINDOW=3
    export AFD_PERM_HOLD=1   # the switch (default OFF; the file ~/.config/afos/perm-hold on a real host) — test 0 turns it off
    unset AFD_PROJECT_ROOTS AFD_AFK_TIMEOUT CARE_FILE AFD_AFOS_HOLD AFD_ASK_HOLD
    mkdir -p "$HOME/.local/bin" "$HOME/.claude/logs" "$HOME/proj-a" "$AFD_MSG_DIR/.ask"
    git -C "$HOME/proj-a" init -q
    cat > "$HOME/.local/bin/afd" << 'EOF'
#!/usr/bin/env bash
case "$1" in
  notify)
    n=$(( $(cat "$HOME/next-id" 2>/dev/null || echo 41) + 1 )); echo "$n" > "$HOME/next-id"
    python3 -c 'import json,sys; print(json.dumps({"id":int(sys.argv[1]),"args":sys.argv[2:]}))' "$n" "${@:2}" >> "$HOME/notify.jsonl"
    echo "Notification #$n sent to all" ;;
  poll) [[ -f "$HOME/poll.reply" ]] && { cat "$HOME/poll.reply"; exit 0; }; exit 1 ;;
  messages) [[ -f "$HOME/pending.jsonl" ]] && { cat "$HOME/pending.jsonl"; rm -f "$HOME/pending.jsonl"; } ;;
esac
exit 0
EOF
    chmod +x "$HOME/.local/bin/afd"
}

SLOT() { echo "$AFD_MSG_DIR/.ask/$1.perm.json"; }
ANS() { echo "$AFD_MSG_DIR/.ask/$1.perm.answer"; }
afos_on() {
    touch "$HOME/beat" "$AFD_MSG_DIR/.ask/.afos"
    ( while [[ -f "$HOME/beat" ]]; do touch "$AFD_MSG_DIR/.ask/.afos"; sleep 0.5; done ) &
    BEATER=$!
}
afos_off() { rm -f "$HOME/beat"; wait "$BEATER" 2>/dev/null || true; }

# payload <shape> <sid> — a PermissionRequest payload as the binaries send it (2.1.348 adds model + context_window)
payload() {
    python3 - "$1" "$2" "$HOME/proj-a" << 'PY'
import json, sys
shape, sid, cwd = sys.argv[1:4]
base = {"session_id": sid, "transcript_path": "/tmp/x/" + sid + ".jsonl", "cwd": cwd, "permission_mode": "default",
        "hook_event_name": "PermissionRequest", "prompt_id": "p-" + sid, "effort": {"level": "medium"}}
if shape == "bash":
    base.update({"tool_name": "Bash", "tool_input": {"command": "echo PROBE_PERMISSION_LINE > probe-permission.txt", "description": "Write the probe marker"},
                 "permission_suggestions": [{"type": "addDirectories", "directories": [cwd], "destination": "session"}],
                 "model": "claude-opus-5-5", "context_window": {"context_window_size": 1000000}})
elif shape == "edit-nosuggest":
    base.update({"tool_name": "Edit", "tool_input": {"file_path": cwd + "/notes.md", "old_string": "a", "new_string": "b"}, "permission_suggestions": []})
elif shape == "rules":
    base.update({"tool_name": "Bash", "tool_input": {"command": "rm -rf node_modules", "description": "Remove node_modules"},
                 "permission_suggestions": [{"type": "addRules", "rules": [{"toolName": "Bash", "ruleContent": "rm -rf node_modules"}], "behavior": "allow", "destination": "localSettings"}]})
elif shape == "other-event":
    base.update({"hook_event_name": "PreToolUse", "tool_name": "Bash", "tool_input": {"command": "ls"}})
elif shape == "ask":   # measured 2026-12-17: both binaries raise PermissionRequest for AskUserQuestion too (no suggestions)
    base.update({"tool_name": "AskUserQuestion", "tool_input": {"questions": [{"question": "Q-M: which?", "header": "Which", "multiSelect": False,
                 "options": [{"label": "Alpha", "description": "a"}, {"label": "Beta", "description": "b"}]}]}})
elif shape == "plan":
    base.update({"tool_name": "ExitPlanMode", "tool_input": {"plan": "do it"}})
elif shape.startswith("wf-"):   # CFG-1744: a Workflow call's tool_input is a whole JS script (inline or a scriptPath)
    script = """// fix the flaky tests
import { helper } from './x.js'
export const meta = {
  name: 'fix-flaky',   // the id
  description: "Find the flaky tests and\\n fix them, one agent per package",
  phases: [{ title: 'Scan' }, { title: `Fix` , detail: 'x' }, { title: 'Verify', }],
  version: 2, enabled: true,
}
const note = 'agent( in a string is no call'
/* agent(commented) */
export default async function run() {
  const found = await agent({ prompt: `scan ${pkg} for flaky tests` })
  for (const p of found) { await agent({ prompt: 'fix ' + p }) }
  return wf.agent({ prompt: 'verify' })
}
"""
    ti = {}
    if shape == "wf-inline":
        ti = {"script": script}
    elif shape == "wf-path":
        open(cwd + "/flaky.wf.js", "w").write(script.replace("fix-flaky", "fix-flaky-file"))
        ti = {"scriptPath": "flaky.wf.js"}
    elif shape == "wf-missing":
        ti = {"scriptPath": cwd + "/nope.wf.js"}
    elif shape == "wf-big":
        open(cwd + "/big.wf.js", "w").write(script + "//" + "x" * (600 * 1024) + "\n")
        ti = {"scriptPath": cwd + "/big.wf.js"}
    elif shape == "wf-named":
        ti = {"name": "nightly-audit"}
    elif shape == "wf-bad":   # meta is not a pure literal (a spread, a call) — never the raw code
        ti = {"script": "const base = {}\nexport const meta = { ...base, name: mk('x'), description: 'SECRET_CODE_LINE' }\nawait agent({prompt: 'a'})\nawait agent({prompt: 'b'})\n"}
    base.update({"tool_name": "Workflow", "tool_input": ti, "permission_suggestions": []})
print(json.dumps(base))
PY
}
# perm <shape> <sid> — the hook on one payload; RC, OUT, ERR
perm() {
    local j; j=$(payload "$1" "$2")
    RC=0
    OUT=$(printf '%s' "$j" | AFD_AFK_TIMEOUT="${AFK_WAIT:-20}" AFD_RELAY_PARENT_PID="${CC_PID_OVERRIDE:-$$}" bash "$HOOK" 2>"$TEST_TMPDIR/err") || RC=$?
    ERR=$(cat "$TEST_TMPDIR/err")
}
# afos_answer <sid> <json> [delay] — the AFOS card writing its answer while the slot is live (atomically)
afos_answer() { ( sleep "${3:-1.5}"; [[ -f "$(SLOT "$1")" ]] || exit 0; printf '%s\n' "$2" > "$(ANS "$1").tmp"; mv -f "$(ANS "$1").tmp" "$(ANS "$1")" ) & }
snap() { ( sleep "${2:-0.8}"; cp "$(SLOT "$1")" "$TEST_TMPDIR/slot.snap" 2>/dev/null ) & }
decision() { printf '%s' "$OUT" | python3 -c 'import json,sys; d=json.load(sys.stdin)["hookSpecificOutput"]; print(d["hookEventName"] if sys.argv[1]=="event" else json.dumps(d["decision"].get(sys.argv[1])) if sys.argv[1]!="behavior" else d["decision"]["behavior"])' "$1" 2>/dev/null; }
slot_field() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); v=d
for k in sys.argv[2].split("."): v=v[int(k)] if k.isdigit() else v.get(k,"")
print(v if isinstance(v,str) else json.dumps(v))' "$TEST_TMPDIR/slot.snap" "$1" 2>/dev/null; }
sent_count() { grep -c . "$HOME/notify.jsonl" 2>/dev/null || echo 0; }
sent() { python3 -c 'import json,sys; print(json.loads(open(sys.argv[1]).read().splitlines()[int(sys.argv[2])-1])["args"][1])' "$HOME/notify.jsonl" "$1" 2>/dev/null; }
sent_args() { python3 -c 'import json,sys; print(" ".join(json.loads(open(sys.argv[1]).read().splitlines()[int(sys.argv[2])-1])["args"]))' "$HOME/notify.jsonl" "$1" 2>/dev/null; }

# ── step aside: no AFOS, no AFK → the console dialog alone ──────────────────
test_nothing_running_steps_aside() {
    setup_env
    perm bash s0
    assert_eq "0" "$RC" "exit 0 (rc=$RC, err: $ERR)"
    assert_eq "" "$OUT" "no decision: Claude Code's own console dialog"
    assert_file_not_exists "$(SLOT s0)" "no slot published"
    touch -d "@$(( $(date +%s) - 200 ))" "$AFD_MSG_DIR/.ask/.afos"
    perm bash s0
    assert_eq "0 " "$RC $OUT" "a heartbeat older than the window is not a running AFOS"
    mkdir -p "$HOME/.config/afos"; touch "$HOME/.config/afos/ask-hold"   # the ask-hold switch is not what gates a permission hold
    perm bash s0
    assert_eq "0 " "$RC $OUT" "the ask-hold switch alone changes nothing without a heartbeat"
    perm other-event s0
    assert_eq "0 " "$RC $OUT" "another hook event is not this hook's"
    # the perm-hold switch, default OFF: with AFOS running and AFK on, nothing happens without it
    unset AFD_PERM_HOLD; afos_on; touch "$HOME/.afd-afk"
    perm bash s0b
    assert_eq "0 " "$RC $OUT" "switch off: exit 0 at once even with AFOS running and AFK on (err: $ERR)"
    assert_file_not_exists "$(SLOT s0b)" "no slot"
    assert_eq "0" "$(sent_count)" "nothing on Telegram"
    touch "$HOME/.config/afos/perm-hold"   # the real switch: the file, no env
    afos_answer s0c '{"kind":"deny","via":"afos"}'
    perm bash s0c
    afos_off; rm -f "$HOME/.afd-afk"
    assert_eq "deny" "$(decision behavior)" "with ~/.config/afos/perm-hold present the request is held and answered from the card (out: $OUT, err: $ERR)"
}
run_test "0: no heartbeat and no AFK → exit 0 with no output (the console dialog alone); another event is ignored; the perm-hold switch is OFF by default" test_nothing_running_steps_aside

test_question_pickers_are_never_held_as_permissions() {
    setup_env; afos_on; touch "$HOME/.afd-afk"
    perm ask s0d
    assert_eq "0 " "$RC $OUT" "an AskUserQuestion's PermissionRequest: exit 0 at once, AFOS and AFK notwithstanding (err: $ERR)"
    assert_file_not_exists "$(SLOT s0d)" "no permission slot for a question"
    assert_eq "0" "$(sent_count)" "nothing on Telegram (afd-ask.sh owns questions)"
    perm plan s0e
    afos_off
    assert_eq "0 " "$RC $OUT" "ExitPlanMode too"
    assert_file_not_exists "$(SLOT s0e)" "no slot"
}
run_test "0b: AskUserQuestion and ExitPlanMode raise PermissionRequest too (both binaries) — the hook steps aside, never a card" test_question_pickers_are_never_held_as_permissions

test_a_second_request_while_a_slot_is_live_steps_aside() {
    setup_env; afos_on
    afos_answer s0f '{"kind":"allow","via":"afos"}' 3
    ( perm bash s0f; echo "$RC|$OUT" > "$TEST_TMPDIR/first.out" ) &
    local first=$!
    sleep 1.2   # the first hook holds its slot now
    perm bash s0f   # the same session asks again while the slot is live
    assert_eq "0 " "$RC $OUT" "the second request steps aside (exit 0, no output): its console dialog serves it (err: $ERR)"
    assert_file_exists "$(SLOT s0f)" "the first hook's slot is untouched"
    wait "$first"; afos_off
    assert_contains "$(cat "$TEST_TMPDIR/first.out")" '"behavior": "allow"' "the first request still got its card's answer (first: $(cat "$TEST_TMPDIR/first.out"))"
}
run_test "0c: a second request of the same session while its slot is live steps aside; the first keeps its slot and its answer" test_a_second_request_while_a_slot_is_live_steps_aside

test_an_unwritable_slot_dir_steps_aside_without_litter() {
    setup_env; afos_on
    chmod 500 "$AFD_MSG_DIR/.ask"
    perm bash s0g
    chmod 700 "$AFD_MSG_DIR/.ask"; afos_off
    assert_eq "0 " "$RC $OUT" "the slot cannot be written and AFK is off: exit 0, no decision (err: $ERR)"
    assert_eq "" "$(ls -A "$AFD_MSG_DIR/.ask" | grep -v '^\.afos$')" "no litter in the slot dir (ls: $(ls -A "$AFD_MSG_DIR/.ask"))"
}
run_test "0d: a slot that cannot be written (no card possible) → exit 0 at once, no tmp litter" test_an_unwritable_slot_dir_steps_aside_without_litter

# ── AFOS answers ─────────────────────────────────────────────────────────────
test_afos_allow_once() {
    setup_env; afos_on
    snap s1
    afos_answer s1 '{"kind":"allow","always":false,"via":"afos"}'
    perm bash s1
    afos_off
    assert_eq "0" "$RC" "a decision (rc=$RC, err: $ERR)"
    assert_eq "PermissionRequest" "$(decision event)" "the PermissionRequest envelope (out: $OUT)"
    assert_eq "allow" "$(decision behavior)" "Allow once → behavior allow"
    assert_eq "null" "$(decision updatedPermissions)" "no updatedPermissions for a one-time allow"
    assert_eq "permission" "$(slot_field kind)" "the slot is kind permission"
    assert_eq "Bash" "$(slot_field tool_name)" "and carries the tool"
    assert_eq "echo PROBE_PERMISSION_LINE > probe-permission.txt" "$(slot_field tool_input.command)" "the exact tool input"
    assert_eq "addDirectories" "$(slot_field permission_suggestions.0.type)" "and the binary's own permission_suggestions"
    assert_eq "default" "$(slot_field permission_mode)" "and the permission mode"
    assert_eq "proj-a" "$(slot_field project)" "and the project"
    assert_eq "afos" "$(slot_field mode)" "in afos mode"
    assert_file_not_exists "$(SLOT s1)" "the slot is gone once answered"
    assert_file_not_exists "$(ANS s1)" "and so is the answer file"
    assert_file_not_exists "$AFD_MSG_DIR/.ask/s1.json" "no AskUserQuestion slot was written (the question readers never see a permission)"
    assert_eq "0" "$(sent_count)" "nothing went to Telegram (AFK off)"
}
run_test "1: with AFOS running the request is held as kind permission with the exact payload, and Allow once comes back as behavior allow" test_afos_allow_once

test_afos_always_allow_only_from_the_binarys_suggestions() {
    setup_env; afos_on
    afos_answer s2 '{"kind":"allow","always":true,"via":"afos"}'
    perm bash s2
    assert_eq "allow" "$(decision behavior)" "always → allow (out: $OUT, err: $ERR)"
    assert_eq "addDirectories" "$(printf '%s' "$(decision updatedPermissions)" | python3 -c 'import json,sys; print(json.load(sys.stdin)[0]["type"])')" "updatedPermissions = the binary's permission_suggestions, verbatim"
    assert_contains "$(decision updatedPermissions)" "proj-a" "naming the directory it offered"
    afos_answer s3 '{"kind":"allow","always":true,"via":"afos"}'
    perm edit-nosuggest s3
    afos_off
    assert_eq "allow" "$(decision behavior)" "an always on a request the binary offered nothing for is a plain allow (out: $OUT)"
    assert_eq "null" "$(decision updatedPermissions)" "no updatedPermissions invented"
}
run_test "2: Always allow returns updatedPermissions = the binary's own permission_suggestions, and never more (MG Q-1542-1)" test_afos_always_allow_only_from_the_binarys_suggestions

test_afos_deny_with_and_without_words() {
    setup_env; afos_on
    afos_answer s4 '{"kind":"deny","text":"use the venv python, not system python","via":"afos"}'
    perm bash s4
    assert_eq "deny" "$(decision behavior)" "Deny → behavior deny (out: $OUT, err: $ERR)"
    assert_contains "$(decision message)" "denied this tool call in AFOS" "the message says who denied it where"
    assert_contains "$(decision message)" "use the venv python, not system python" "and carries his words"
    assert_contains "$(decision message)" "Do not retry the same call" "and tells the model not to retry blindly"
    assert_eq "null" "$(decision interrupt)" "no interrupt: the model reads the words and goes on"
    afos_answer s5 '{"kind":"deny","via":"afos"}'
    perm bash s5
    afos_off
    assert_eq "deny" "$(decision behavior)" "a bare Deny (out: $OUT)"
    assert_not_contains "$(decision message)" "They wrote" "no words, no quote"
}
run_test "3: Deny comes back as behavior deny with the user's words (optional) in the message" test_afos_deny_with_and_without_words

test_unknown_answer_is_dropped_and_the_hold_goes_on() {
    setup_env; afos_on
    afos_answer s6 '{"kind":"maybe","via":"afos"}' 1
    afos_answer s6 '{"kind":"allow","via":"afos"}' 3
    perm bash s6
    afos_off
    assert_eq "allow" "$(decision behavior)" "the second, readable answer was taken (out: $OUT, err: $ERR)"
    assert_contains "$ERR" "dropped" "the bad one was named on stderr"
}
run_test "4: an unreadable answer is dropped with a note; the next one is taken" test_unknown_answer_is_dropped_and_the_hold_goes_on

# ── the hold cap: a deny, never an allow, never silence ──────────────────────
test_hold_cap_denies_with_retry_when_back() {
    setup_env; afos_on
    export AFD_AFOS_HOLD=2
    local t0; t0=$(date +%s)
    perm bash s7
    afos_off
    assert_eq "0" "$RC" "exit 0 with a decision (rc=$RC, err: $ERR)"
    assert_eq "deny" "$(decision behavior)" "the hold cap is a DENY (out: $OUT)"
    assert_contains "$(decision message)" "Retry it when the user is back" "worded as MG decided (Q-1542-4)"
    assert_contains "$(decision message)" "2 s" "naming the hold"
    (( $(date +%s) - t0 <= 6 )) && ok=0 || ok=1
    assert_eq "0" "$ok" "after the cap ($(( $(date +%s) - t0 )) s)"
    assert_file_not_exists "$(SLOT s7)" "the slot is gone"
}
run_test "5: a held request nobody answers is DENIED at AFD_AFOS_HOLD with 'retry when the user is back' — never allowed, never silent (MG Q-1542-4)" test_hold_cap_denies_with_retry_when_back

test_afos_gone_mid_hold_keeps_holding_to_the_cap() {
    setup_env; afos_on
    export AFD_AFOS_HOLD=4
    ( sleep 1; rm -f "$HOME/beat" "$AFD_MSG_DIR/.ask/.afos" ) &   # the page's beacon, no page comes back
    local t0; t0=$(date +%s)
    perm bash s8
    afos_off
    assert_eq "deny" "$(decision behavior)" "still a deny at the cap (out: $OUT, err: $ERR)"
    (( $(date +%s) - t0 >= 3 )) && ok=0 || ok=1
    assert_eq "0" "$ok" "the hold outlived the beacon to the cap ($(( $(date +%s) - t0 )) s): the console dialog stands the whole time, nothing is cut short"
}
run_test "6: AFOS going away mid-hold ends nothing early — the hold runs to the cap (the console dialog is drawn alongside)" test_afos_gone_mid_hold_keeps_holding_to_the_cap

test_claude_code_gone_ends_silently() {
    setup_env; afos_on
    ( sleep 30 ) & local p=$!; kill "$p" 2>/dev/null; wait "$p" 2>/dev/null || true
    CC_PID_OVERRIDE="$p" perm bash s9
    afos_off
    assert_eq "0 " "$RC $OUT" "Claude Code gone: no decision, nobody receives one (err: $ERR)"
    assert_file_not_exists "$(SLOT s9)" "the slot is gone"
}
run_test "7: Claude Code gone (the console answered or exited) ends the hold with no decision" test_claude_code_gone_ends_silently

# ── AFK: Telegram like a question ────────────────────────────────────────────
test_afk_telegram_y_allows_n_denies_text_denies_with_words() {
    setup_env; touch "$HOME/.afd-afk"
    ( sleep 1; echo approved > "$HOME/poll.reply" ) &
    perm bash s10
    rm -f "$HOME/poll.reply"
    assert_eq "allow" "$(decision behavior)" "the Telegram approval (code or /approve) allows once (out: $OUT, err: $ERR)"
    assert_eq "1" "$(sent_count)" "one Telegram message"
    assert_contains "$(sent 1)" "Permission request from Claude (AFK)" "worded as a permission request"
    assert_contains "$(sent 1)" "Bash: echo PROBE_PERMISSION_LINE > probe-permission.txt (Write the probe marker)" "naming the tool, the command and the description"
    assert_contains "$(sent 1)" "Reply y to allow it once, n (or d) to deny, or any other text to deny" "with the y / n / text rule (Q-1542-3)"
    assert_contains "$(sent_args 1)" "--type permission" "sent as a permission notification"
    assert_file_not_exists "$(SLOT s10)" "no AFOS slot (AFOS not running)"
    ( sleep 1; echo denied > "$HOME/poll.reply" ) &
    perm bash s11
    rm -f "$HOME/poll.reply"
    assert_eq "deny" "$(decision behavior)" "a Telegram d denies (out: $OUT)"
    assert_contains "$(decision message)" "denied this tool call via Telegram" "named as Telegram's"
    printf '{"id":120,"message":"y","timestamp":"t","persona":"Bot","reply_to":44,"reply_to_project":"proj-a"}\n' > "$HOME/pending.jsonl"
    perm bash s12
    assert_eq "allow" "$(decision behavior)" "a Reply 'y' allows once (out: $OUT, err: $ERR)"
    printf '{"id":121,"message":"n","timestamp":"t","persona":"Bot","reply_to":45,"reply_to_project":"proj-a"}\n' > "$HOME/pending.jsonl"
    perm bash s13
    assert_eq "deny" "$(decision behavior)" "a Reply 'n' denies (out: $OUT)"
    printf '{"id":122,"message":"not into that folder, use tmp","timestamp":"t","persona":"Bot","reply_to":46,"reply_to_project":"proj-a"}\n' > "$HOME/pending.jsonl"
    perm bash s14
    assert_eq "deny" "$(decision behavior)" "any other text denies (out: $OUT)"
    assert_contains "$(decision message)" "not into that folder, use tmp" "with the words as the reason"
    assert_contains "$(decision message)" "via Telegram" "named as Telegram's"
}
run_test "8: under AFK the request goes to Telegram as a permission — y allows once, n/d denies, other text denies with the words (MG Q-1542-3)" test_afk_telegram_y_allows_n_denies_text_denies_with_words

test_afk_timeout_denies_ask_later() {
    setup_env; touch "$HOME/.afd-afk"
    AFK_WAIT=3 perm bash s15
    assert_eq "0" "$RC" "exit 0 with a decision (rc=$RC, err: $ERR)"
    assert_eq "deny" "$(decision behavior)" "no answer in time → DENY, never allow (out: $OUT)"
    assert_contains "$(decision message)" "ask the user later" "worded as MG decided (Q-1542-3)"
    assert_eq "1" "$(sent_count)" "the request went to Telegram once"
}
run_test "9: no Telegram answer in time → deny 'ask the user later', never an allow by default (MG Q-1542-3)" test_afk_timeout_denies_ask_later

test_afk_and_afos_first_answer_wins() {
    setup_env; afos_on; touch "$HOME/.afd-afk"
    snap s16
    afos_answer s16 '{"kind":"allow","via":"afos"}' 2
    perm bash s16
    afos_off
    assert_eq "allow" "$(decision behavior)" "AFOS answered first (out: $OUT, err: $ERR)"
    assert_eq "afk" "$(slot_field mode)" "the slot was published in afk mode"
    assert_eq "1" "$(sent_count)" "and the request went to Telegram too"
    assert_file_not_exists "$AFD_MSG_DIR/.waiting/proj-a" "the Telegram waiting marker is gone"
}
run_test "10: AFK on and AFOS running: Telegram AND the card get it; the first answer wins" test_afk_and_afos_first_answer_wins

test_dnd_sends_nothing_to_telegram() {
    setup_env; touch "$HOME/.afd-afk" "$HOME/.afd-dnd"
    perm bash s17
    assert_eq "0 " "$RC $OUT" "DND + AFK, no AFOS: no Telegram, the console dialog alone (err: $ERR)"
    assert_eq "0" "$(sent_count)" "nothing sent"
    afos_on
    afos_answer s18 '{"kind":"deny","via":"afos"}'
    perm bash s18
    afos_off
    assert_eq "deny" "$(decision behavior)" "DND with AFOS running: held for the card, answered there (out: $OUT)"
    assert_eq "0" "$(sent_count)" "still nothing on Telegram"
}
run_test "11: under DND nothing goes to Telegram; AFOS may still hold the request" test_dnd_sends_nothing_to_telegram

test_telegram_failure_without_afos_steps_aside() {
    setup_env; touch "$HOME/.afd-afk"
    printf '#!/usr/bin/env bash\necho "502 telegram rejected"; exit 1\n' > "$HOME/.local/bin/afd"; chmod +x "$HOME/.local/bin/afd"
    perm bash s19
    assert_eq "0 " "$RC $OUT" "AFK on, Telegram failed, no AFOS: exit 0 with no decision — the console dialog stands, nothing denied at t=0 (err: $ERR)"
    afos_on
    afos_answer s19b '{"kind":"allow","via":"afos"}'
    perm bash s19b
    afos_off
    assert_eq "allow" "$(decision behavior)" "with AFOS running the request goes to the card alone (out: $OUT, err: $ERR)"
    assert_contains "$ERR" "goes to AFOS and this console only" "saying Telegram failed"
}
run_test "12: AFK on, Telegram unreachable → no AFOS: step aside (never a deny at t=0); AFOS: the card alone" test_telegram_failure_without_afos_steps_aside

test_lib_helpers_and_hook_size() {
    setup_env
    local j label summary n
    j=$(payload rules s20)
    label=$(bash -c 'source "$1" && afd_permslot_always_label "$2"' x "$LIB" "$j")
    assert_eq "allow Bash(rm -rf node_modules) in this project (local settings)" "$label" "the always-allow label for an addRules suggestion"
    j=$(payload bash s21)
    label=$(bash -c 'source "$1" && afd_permslot_always_label "$2"' x "$LIB" "$j")
    assert_contains "$label" "access to $HOME/proj-a for this session" "the label for an addDirectories suggestion (got: $label)"
    j=$(payload edit-nosuggest s22)
    label=$(bash -c 'source "$1" && afd_permslot_always_label "$2"' x "$LIB" "$j")
    assert_eq "" "$label" "no suggestions, no label"
    summary=$(bash -c 'source "$1" && afd_permslot_summary "$2"' x "$LIB" "$j")
    assert_eq "Edit: $HOME/proj-a/notes.md" "$summary" "an Edit is summarised by its file"
    n=$(wc -l < "$HOOK")
    (( n < 300 )) && ok=0 || ok=1
    assert_eq "0" "$ok" "afd-permission.sh has $n lines (hard limit 300)"
}
run_test "13: the lib's always-allow label and summary; the hook stays under 300 lines" test_lib_helpers_and_hook_size

# summary_of <shape> <sid> — the lib's Telegram summary for one payload shape
summary_of() { bash -c 'source "$1" && afd_permslot_summary "$2"' x "$LIB" "$(payload "$1" "$2")"; }

test_workflow_summary_never_shows_code() {   # CFG-1744 (#3438: "garbled partial code" on the phone)
    setup_env
    local s nl=$'\n'
    s=$(summary_of wf-inline s30)
    assert_eq "Workflow: fix-flaky${nl}Find the flaky tests and fix them, one agent per package${nl}Phases: Scan → Fix → Verify${nl}agent() calls: 3${nl}script: inline" "$s" "an inline script: meta name, description, phases, the agent() count, 'script: inline'"
    s=$(summary_of wf-path s31)
    assert_contains "$s" "Workflow: fix-flaky-file" "a scriptPath: the meta read from the file (got: $s)"
    assert_contains "$s" "agent() calls: 3" "the agent() count from the file"
    assert_contains "$s" "script: flaky.wf.js" "the path as given"
    s=$(summary_of wf-missing s32)
    assert_eq "Workflow (could not read its meta)${nl}script: $HOME/proj-a/nope.wf.js" "$s" "a missing scriptPath file: no meta, no count"
    s=$(summary_of wf-big s33)
    assert_eq "Workflow (could not read its meta)${nl}script: $HOME/proj-a/big.wf.js" "$s" "a scriptPath file of 512 KB or more is not read"
    s=$(summary_of wf-named s34)
    assert_eq "Workflow: nightly-audit (a named workflow)" "$s" "a named workflow call: its name"
    s=$(summary_of wf-bad s35)
    assert_eq "Workflow (could not read its meta)${nl}agent() calls: 2${nl}script: inline" "$s" "an unparseable meta: the could-not-read line plus the count"
    assert_not_contains "$s" "SECRET_CODE_LINE" "never the raw code"
    s=$(summary_of bash s36)
    assert_eq "Bash: echo PROBE_PERMISSION_LINE > probe-permission.txt (Write the probe marker)" "$s" "a non-Workflow tool: today's text, unchanged"
}
run_test "14: a Workflow permission's summary is its meta, phases and agent() count, never the script (CFG-1744)" test_workflow_summary_never_shows_code

test_workflow_on_telegram() {   # CFG-1744: the AFK path carries the summary; the answer path is unchanged
    setup_env; touch "$HOME/.afd-afk"
    ( sleep 1; echo approved > "$HOME/poll.reply" ) &
    perm wf-inline s37
    rm -f "$HOME/poll.reply" "$HOME/.afd-afk"
    assert_eq "allow" "$(decision behavior)" "y on Telegram still allows a Workflow call once (out: $OUT, err: $ERR)"
    local m; m=$(sent 1)
    assert_contains "$m" "Workflow: fix-flaky" "the Telegram text names the workflow (got: $m)"
    assert_contains "$m" "Phases: Scan → Fix → Verify" "and its phases"
    assert_not_contains "$m" "export const" "and carries no code"
    assert_not_contains "$m" "await agent" "no code at all"
}
run_test "15: a Workflow permission on Telegram (AFK): the summary, no code; y allows (CFG-1744)" test_workflow_on_telegram

suite_summary
