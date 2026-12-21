#!/usr/bin/env bash
# Tests for the CFG-1257 side of `dnd` (lib-dnd.sh) and the loop's hook integrations: `dnd` also switches AFK on
# and remembers it; DND ends on the user's FIRST message that is not only a quick command (console or Telegram)
# and `dnd off` — restoring AFK; a line a driver typed (caretaker brief, `startup`) does not end it; every
# session holding `## Parked decisions` then gets DND_END once (prompt hook; an idle one is woken by
# afd-idle-wake.sh); under DND an AskUserQuestion is parked, AFK or not (afd-relay.sh); a looping session's
# timed-out AFK question is parked, never defaulted; context-budget.sh gives a looping session LOOP_CLS_DUE at
# its threshold instead of CLS_DUE (none under care) and LOOP_END for count/tokens; cloud-routine-guard.sh
# blocks the built-in /loop skill in a `loop` keyword turn. Everything runs in a temp HOME with a mock afd,
# a fixture /proc and a fixed claude pid: no live flag, log, server or session is touched. Test 3b (CFG-1274)
# types through the REAL remote-session path (lib-remote-session-fixture.sh, Layer A: the root injector a stub).
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/lib-remote-session-fixture.sh"

PROMPT_HOOK="$REPO_ROOT/global/hooks/afk-deactivate.sh"
CARE_LIB="$REPO_ROOT/global/hooks/lib-care.sh"
RELAY="$REPO_ROOT/global/hooks/afd-relay.sh"
IDLE="$REPO_ROOT/global/hooks/afd-idle-wake.sh"
CTX="$REPO_ROOT/global/hooks/context-budget.sh"
GUARD="$REPO_ROOT/global/hooks/cloud-routine-guard.sh"

suite_header "dnd (CFG-1257: AFK, first-message end, DND_END, parking) + the loop's hook integrations"

setup_env() {
    export HOME="$TEST_TMPDIR/home"
    export AFD_MSG_DIR="$HOME/.afd-msgs" AFD_AFK_POLL_INTERVAL=0
    # The "show care" cases must never reach the real fleet-care.sh show (it opens a Windows Terminal tab on the user's
    # desktop: test-afd-console-answer.sh did that three times 2026-12-21 01:03). A stub, always.
    mkdir -p "$HOME"; printf '#!/usr/bin/env bash\nexit 0\n' > "$HOME/fleet-care-stub.sh"; export FLEET_CARE_SCRIPT="$HOME/fleet-care-stub.sh"
    unset AFD_PROJECT_ROOTS AFD_AFK_TIMEOUT CARE_FILE CARE_STATE_DIR CARE_AFK_FILE CARE_LOG CARE_DEFAULT_THRESHOLD
    export CARE_PROC="$TEST_TMPDIR/proc"; mkdir -p "$CARE_PROC/1001" "$CARE_PROC/2002"
    export CARE_CLAUDE_PID=1001
    export LOOP_STATE_DIR="$HOME/.afd-loop.d" LOOP_STATUS_FILE="$TEST_TMPDIR/none/status.json"
    export SHUTDOWN_FOLLOW_DIR="$TEST_TMPDIR/sf"; mkdir -p "$SHUTDOWN_FOLLOW_DIR"
    mkdir -p "$HOME/.local/bin" "$HOME/.claude/logs" "$HOME/proj-a/docs" "$HOME/proj-b"
    git -C "$HOME/proj-a" init -q; git -C "$HOME/proj-b" init -q
    printf '# Backlog\n- [ ] [P1] `PA-1` first\n' > "$HOME/proj-a/backlog.md"
    cat > "$HOME/.local/bin/afd" << 'EOF'
#!/usr/bin/env bash
echo "$*" >> "$HOME/afd-calls.log"
case "$1" in
  dnd) if [[ "$2" == on ]]; then date -Iseconds > "$HOME/.afd-dnd"; echo "DND ON (mock)"
       else rm -f "$HOME/.afd-dnd"; echo "DND OFF (mock) - digest of 1 held message(s) sent"; fi ;;
  notify) echo "Notification #42 sent to all" ;;
  poll) exit 1 ;;
  messages) [[ -f "$HOME/pending.jsonl" ]] && { cat "$HOME/pending.jsonl"; rm -f "$HOME/pending.jsonl"; } ;;
esac
exit 0
EOF
    chmod +x "$HOME/.local/bin/afd"
    AFKLOG="$HOME/.claude/logs/afk.log"
}
calls() { cat "$HOME/afd-calls.log" 2>/dev/null; }
prompt() { # prompt <text> [sid] [cwd] — OUT = the prompt hook's stdout (the payload shape Claude Code sends)
    local j
    j=$(python3 -c 'import json,sys; print(json.dumps({"session_id":sys.argv[2],"transcript_path":sys.argv[3]+"/t.jsonl","cwd":sys.argv[3],"permission_mode":"default","hook_event_name":"UserPromptSubmit","prompt":sys.argv[1]}))' "$1" "${2:-sA}" "${3:-$HOME/proj-a}")
    OUT=$(printf '%s' "$j" | bash "$PROMPT_HOOK" 2>&1)
}
# mkloop <pid> [key=value…] — an active loop state file for <pid> (lib-loop.sh's format)
mkloop() {
    local pid="$1" kv; shift
    mkdir -p "$LOOP_STATE_DIR"
    printf 'state=active\narmed=%s\npid=%s\nproject=proj-a\ncwd=%s\nwork=plan\nthreshold=75\nmax=-\nuntil=-\nitems=-\nrestarts=0\nround=1\nround_sid=sA\nround_start=%s\nround_head=-\ntranscript=-\nround_offset=0\ncls_sid=-\nreason=-\nverdict=-\n' \
        "$(date +%s)" "$pid" "$HOME/proj-a" "$(date +%s)" > "$LOOP_STATE_DIR/$pid"
    for kv in "$@"; do sed -i "s|^${kv%%=*}=.*|$kv|" "$LOOP_STATE_DIR/$pid"; done
}
sval() { sed -n "s/^$1=//p" "$LOOP_STATE_DIR/${2:-1001}" 2>/dev/null; }

# ── dnd: AFK and the first-message end ────────────────────────────────────────
test_dnd_switches_afk_on_and_restores() {
    setup_env
    prompt "dnd"
    assert_file_exists "$HOME/.afd-dnd" "DND is on (calls: $(calls))"
    assert_file_exists "$HOME/.afd-afk" "dnd switches AFK on"
    assert_eq "off" "$(cat "$HOME/.afd-dnd.afk-before")" "and remembers that AFK was off"
    assert_contains "$OUT" "DND_ON:" "(out: $OUT)"
    assert_contains "$OUT" "AFK switched on" "the line says so"
    assert_contains "$OUT" "Parked decisions" "and names the parking rule"
    assert_file_contains "$AFKLOG" "afk-on by=dnd" "logged"
    prompt "dnd off"
    assert_file_not_exists "$HOME/.afd-dnd" "dnd off ends DND"
    assert_file_not_exists "$HOME/.afd-afk" "and restores AFK to off"
    assert_file_exists "$HOME/.afd-afk.off" "with the switch-off stamp for the other sessions"
    assert_file_exists "$HOME/.afd-dnd.end" "and leaves the DND end stamp"
    assert_contains "$OUT" "AFK restored to off" "(out: $OUT)"
    # AFK already on before dnd: stays on afterwards
    date -Iseconds > "$HOME/.afd-afk"; prompt "dnd"; prompt "dnd off"
    assert_file_exists "$HOME/.afd-afk" "AFK that was on before dnd stays on after it (out: $OUT)"
    assert_contains "$OUT" "stays on" "and the line says so"
}
run_test "1: dnd switches AFK on and remembers it; dnd off restores it" test_dnd_switches_afk_on_and_restores

test_first_other_message_ends_dnd() {
    setup_env
    prompt "dnd"
    local q
    for q in "loop 06:00" "care" "afk" "startup" "cls" "LRN" "dnd on" "re-ask" "sub check the build" "show care" "Show care."; do
        prompt "$q"
        assert_file_exists "$HOME/.afd-dnd" "a quick command ('$q') does not end DND (out: $OUT)"
    done
    rm -f "$HOME/afd-calls.log"
    prompt "please check the build logs"
    assert_file_not_exists "$HOME/.afd-dnd" "the first message that is not a quick command ends DND"
    assert_contains "$(calls)" "dnd off" "through afd dnd off (the digest) (calls: $(calls))"
    assert_contains "$OUT" "DND_OFF:" "(out: $OUT)"
    assert_contains "$OUT" "ended by your message" "and says why"
    assert_file_not_exists "$HOME/.afd-afk" "AFK restored to off"
    assert_file_contains "$AFKLOG" "dnd-end by=message" "logged"
}
run_test "2: quick commands keep DND; the first other console message ends it" test_first_other_message_ends_dnd

test_show_sentence_ends_dnd() {   # CFG-1589: only the whole message `show care` is a quick command, not every "show …"
    setup_env
    prompt "dnd"
    prompt "show me the build logs"
    assert_file_not_exists "$HOME/.afd-dnd" "a sentence starting with 'show' is a message and ends DND (out: $OUT)"
}
run_test "2b: 'show care' is a quick command, a 'show …' sentence is not" test_show_sentence_ends_dnd

test_driver_typed_line_and_synthetic_do_not_end_dnd() {
    setup_env
    prompt "dnd"
    printf '%s\n%s\n' "cfg-agent-fleet: the user is away and I am caretaking. Keep working on your plan." "$(date +%s)" > "$SHUTDOWN_FOLLOW_DIR/typed.1001"
    prompt "cfg-agent-fleet: the user is away and I am caretaking. Keep working on your plan."
    assert_file_exists "$HOME/.afd-dnd" "a line remote-session typed (the caretaker's brief) is not the user's message (out: $OUT)"
    prompt $'<task-notification>\n<summary>done</summary>\nplease look\n</task-notification>'
    assert_file_exists "$HOME/.afd-dnd" "a harness-delivered turn never ends DND"
    printf '%s\n%s\n' "old brief" "$(( $(date +%s) - 7200 ))" > "$SHUTDOWN_FOLLOW_DIR/typed.1001"
    prompt "old brief"
    assert_file_not_exists "$HOME/.afd-dnd" "a stale typed record (2 h) no longer shields a line: it counts as the user's"
}
run_test "3: a driver-typed line or a synthetic turn does not end DND; a stale record does not shield" test_driver_typed_line_and_synthetic_do_not_end_dnd

# CFG-1274: the AFOS chat delivers the user's OWN line by remote-session typing (fleet-session.sh send <project>
# "<line>" --ordered "<line>"), so the typed record used to shield it like a caretaker's brief and DND stayed on. The
# typing runs the REAL path here — rs_safety_check (the gate, passed on the words) → rs_type_text → rs_stamp_typed —
# with only the root injector stubbed, and the line then goes through afk-deactivate.sh as the real payload.
typed() { # typed <pid> <line> — the real typing primitive into the fixture session; line 3 of its typed record in TYPED3
    rs_type_text "$1" "$2" "wsl /dev/pts/40" >/dev/null 2>&1 || echo "  rs_type_text rc $? ($RS_REASON)"
    TYPED3=$(sed -n 3p "$SHUTDOWN_FOLLOW_DIR/typed.$1" 2>/dev/null)
}
test_line_typed_on_the_users_own_words_ends_dnd() {
    setup_env
    a_setup; export RS_WSL=1 RS_INJECT="$TEST_TMPDIR/rootstub"; a_root_stub "$RS_INJECT"
    local p q line="please check the build logs" hand="Coordinator's chat so far: User: hi" brief
    p=$(a_spawn claude /dev/pts/40 "$HOME/proj-a" claude); q=$(a_spawn claude /dev/pts/41 "$HOME/proj-b" claude)
    export CARE_CLAUDE_PID="$p"   # the hook runs in the session the line was typed into
    prompt "dnd"; rm -f "$HOME/afd-calls.log"
    # 1. the AFOS chat: the gate passed on the user's words, and the words ARE the line
    rs_safety_check "$p" 0 0 "$line" "" || echo "  gate: $RS_REASON"
    typed "$p" "$line"
    assert_eq "user" "$TYPED3" "the typed record marks a line typed on the user's own words (record: $(tr '\n' '|' < "$SHUTDOWN_FOLLOW_DIR/typed.$p"))"
    prompt "$line"
    assert_file_not_exists "$HOME/.afd-dnd" "the user's AFOS line ends DND like a console line (out: $OUT)"
    assert_contains "$(calls)" "dnd off" "through afd dnd off (the digest) (calls: $(calls))"
    assert_contains "$OUT" "DND_OFF:" "(out: $OUT)"
    assert_contains "$OUT" "ended by your message" "by the same path: the user's message"
    assert_file_not_exists "$HOME/.afd-afk" "AFK restored to off"
    assert_file_exists "$HOME/.afd-dnd.end" "the end stamp is left for the sessions holding parked decisions"
    assert_file_contains "$AFKLOG" "dnd-end by=message" "logged as the user's message"
    # 2. a line AFOS types on the user's CLICK (a brain switch's handover): the order names the click, not the line
    prompt "dnd"
    rs_safety_check "$p" 0 0 "switch Coordinator to the agent fleet (picked in aos-shell)" "" || echo "  gate: $RS_REASON"
    typed "$p" "$hand"
    assert_eq "" "$TYPED3" "a line typed on a click carries no user mark"
    prompt "$hand"
    assert_file_exists "$HOME/.afd-dnd" "and keeps DND (out: $OUT)"
    # 3. a caretaker's brief: an active shift, the caller is the caretaker, no order
    ( source "$CARE_LIB" && care_paths && care_write active "$(date +%s)" "$q" proj-b sB 80 )
    brief="proj-b: the user is away and I am caretaking. Keep working on your plan."
    rs_safety_check "$p" "$q" 0 "" "" || echo "  gate: $RS_REASON"
    typed "$p" "$brief"
    assert_eq "" "$TYPED3" "a caretaker's line carries no user mark"
    prompt "$brief"
    assert_file_exists "$HOME/.afd-dnd" "a caretaker's brief keeps DND (out: $OUT)"
    rm -f "$HOME/.afd-care"
    # 4. a quick command the user types in the AFOS chat (the words are the line) keeps DND as at the console
    rs_safety_check "$p" 0 0 "care" "" || echo "  gate: $RS_REASON"
    typed "$p" "care"
    assert_eq "user" "$TYPED3" "typed on the user's words"
    prompt "care"
    assert_file_exists "$HOME/.afd-dnd" "but a quick command keeps DND (out: $OUT)"
    unset RS_WSL RS_INJECT CARE_CLAUDE_PID; a_teardown
}
run_test "3b: CFG-1274 — a line typed on the user's own words (the AFOS chat) ends DND; a click's, a caretaker's or a quick-command line does not" test_line_typed_on_the_users_own_words_ends_dnd

test_telegram_message_ends_dnd() {
    setup_env
    prompt "dnd"
    rm -f "$HOME/afd-calls.log"
    echo '{"id":800,"message":"@proj-a how far are you?","timestamp":"t"}' > "$HOME/pending.jsonl"
    prompt "startup" sB "$HOME/proj-b"
    assert_contains "$(calls)" "dnd off" "a Telegram message that is not a command ends DND (calls: $(calls))"
    assert_file_not_exists "$HOME/.afd-dnd" "the flag is gone"
    assert_contains "$OUT" "DND_OFF: DND ended" "the consumer is told (out: $OUT)"
    assert_contains "$OUT" "Telegram message" "and why"
    assert_file_exists "$HOME/.afd-dnd.end" "the end stamp is left"
    assert_file_not_exists "$HOME/.afd-afk" "AFK restored"
    assert_file_contains "$AFD_MSG_DIR/proj-a.jsonl" "how far" "and the message itself is still queued for proj-a"
    # Telegram quick commands keep it
    prompt "dnd"; rm -f "$HOME/afd-calls.log"
    printf '%s\n' '{"id":801,"message":"afk","timestamp":"t"}' '{"id":802,"message":"care off","timestamp":"t"}' '{"id":803,"message":"loop off","timestamp":"t"}' > "$HOME/pending.jsonl"
    prompt "startup" sB "$HOME/proj-b"
    assert_file_exists "$HOME/.afd-dnd" "Telegram afk / care off / loop off keep DND (calls: $(calls))"
}
run_test "4: a Telegram message ends DND; Telegram quick commands do not" test_telegram_message_ends_dnd

test_dnd_end_reaches_sessions_with_parked_decisions() {
    setup_env
    printf '<!-- Action: await-user-decision -->\n# Handover\n\n## Parked decisions\n- Q-PA-1: ship it? options: yes (recommended), no\n' > "$HOME/proj-a/docs/pending-x.md"
    prompt "dnd"; prompt "hello again"
    assert_contains "$OUT" "DND_END:" "the session ending DND with parked decisions gets DND_END itself (out: $OUT)"
    assert_contains "$OUT" "docs/pending-x.md" "naming the file"
    assert_contains "$OUT" "one by one" "and to ask them one by one"
    prompt "next"
    assert_not_contains "$OUT" "DND_END" "once per session (out: $OUT)"
    prompt "hi" sC "$HOME/proj-a"
    assert_contains "$OUT" "DND_END:" "another session of a project with parked decisions gets it on its next turn"
    prompt "hi" sD "$HOME/proj-b"
    assert_not_contains "$OUT" "DND_END" "a project without parked decisions gets none (out: $OUT)"
}
run_test "5: at DND end every session holding parked decisions gets DND_END once" test_dnd_end_reaches_sessions_with_parked_decisions

# ── idle-wake: DND_END wakes an idle session with parked decisions ─────────────
test_idle_wake_on_dnd_end() {
    setup_env
    export AFD_IDLE_POLL=1 AFD_IDLE_MAX=5 AFD_IDLE_PARENT_PID=$$
    printf '# x\n\n## Parked decisions\n- Q-PA-2: which colour?\n' > "$HOME/proj-a/docs/pending-y.md"
    ( sleep 1; echo "$(date +%s) telegram" > "$HOME/.afd-dnd.end" ) &
    local rc=0 err t0=$SECONDS
    err=$(printf '{"hook_event_name":"Stop","session_id":"sI","cwd":"%s"}' "$HOME/proj-a" | bash "$IDLE" 2>&1 >/dev/null) || rc=$?
    wait
    assert_eq "2" "$rc" "the idle session is woken (exit 2) when DND ends and it holds parked decisions (err: $err)"
    assert_contains "$err" "DND_END:" "with the DND_END line"
    assert_eq "1" "$(( SECONDS - t0 <= 4 ))" "within seconds (took $(( SECONDS - t0 ))s)"
    rc=0; err=$(printf '{"hook_event_name":"Stop","session_id":"sI","cwd":"%s"}' "$HOME/proj-a" | bash "$IDLE" 2>&1 >/dev/null) || rc=$?
    assert_eq "0" "$rc" "the same session is not woken twice for the same end"
    rc=0; err=$(printf '{"hook_event_name":"Stop","session_id":"sJ","cwd":"%s"}' "$HOME/proj-b" | bash "$IDLE" 2>&1 >/dev/null) || rc=$?
    assert_eq "0" "$rc" "a project without parked decisions is not woken"
}
run_test "6: afd-idle-wake.sh wakes an idle session with parked decisions at DND end" test_idle_wake_on_dnd_end

# ── afd-relay.sh: parking ─────────────────────────────────────────────────────
ask() { # ask [env…] — RC, ERR from the relay on an AskUserQuestion
    local j
    j=$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"AskUserQuestion","session_id":"sA","cwd":sys.argv[1],"tool_input":{"questions":[{"question":"Ship it?","header":"H","multiSelect":False,"options":[{"label":"Yes","description":"x"},{"label":"No","description":"y"}]}]}}))' "$HOME/proj-a")
    RC=0
    printf '%s' "$j" | env "$@" AFD_RELAY_PARENT_PID=$$ bash "$RELAY" > /dev/null 2>"$TEST_TMPDIR/err" || RC=$?
    ERR=$(cat "$TEST_TMPDIR/err")
}

test_question_parked_under_dnd_with_or_without_afk() {
    setup_env
    date -Iseconds > "$HOME/.afd-dnd"
    ask AFD_AFK_TIMEOUT=3
    assert_eq "2" "$RC" "under DND without AFK the question is refused (err: $ERR)"
    assert_contains "$ERR" "Parked decisions" "and parked"
    assert_contains "$ERR" "never take a default" "never a default"
    assert_contains "$ERR" "keep working" "and the session goes on"
    assert_eq "" "$(calls | grep '^notify')" "nothing reaches Telegram (calls: $(calls))"
    touch "$HOME/.afd-afk"
    ask AFD_AFK_TIMEOUT=3
    assert_eq "2" "$RC" "under DND with AFK the same (err: $ERR)"
    assert_contains "$ERR" "Parked decisions" "parked"
}
run_test "7: under DND an AskUserQuestion is parked, AFK or not" test_question_parked_under_dnd_with_or_without_afk

test_looping_session_timeout_parks() {
    setup_env
    touch "$HOME/.afd-afk"
    mkloop 1001
    ask AFD_AFK_TIMEOUT=2
    assert_eq "2" "$RC" "no answer: the relay gives the question back (err: $ERR)"
    assert_contains "$ERR" "AFK_PARKED #42" "a looping session parks it"
    assert_contains "$ERR" "Parked decisions" "in its handover"
    assert_not_contains "$ERR" "AFK_DEFAULT" "and never takes a default"
    rm -rf "$LOOP_STATE_DIR"
    ask AFD_AFK_TIMEOUT=2
    assert_contains "$ERR" "AFK_DEFAULT #42" "a session that does not loop keeps the AFK default (err: $ERR)"
}
run_test "8: a looping session's timed-out AFK question is parked, not defaulted" test_looping_session_timeout_parks

# ── context-budget.sh: LOOP_CLS_DUE instead of CLS_DUE ────────────────────────
ctx() { # ctx <pct> [sid] — OUT from context-budget.sh with a sidecar at <pct>
    local sc="$TEST_TMPDIR/sidecar.json"
    printf '{"pct":%s,"used_k":%s,"size":200000,"remaining":1}' "$1" "$(( $1 * 2 ))" > "$sc"
    OUT=$(printf '{"hook_event_name":"UserPromptSubmit","session_id":"%s","prompt":"x","cwd":"%s"}' "${2:-sA}" "$HOME/proj-a" | CONTEXT_BUDGET_PATH="$sc" CLAUDE_PROJECT_DIR="$HOME/proj-a" bash "$CTX" 2>&1)
}

test_context_budget_loop_lines() {
    setup_env
    mkloop 1001
    ctx 55
    assert_not_contains "$OUT" "CLS_DUE" "a looping session gets no CLS_DUE at 50-74 % (out: $OUT)"
    ctx 76
    assert_contains "$OUT" "LOOP_CLS_DUE: context at 76 %" "at its threshold it gets LOOP_CLS_DUE (out: $OUT)"
    assert_contains "$OUT" "loop-check" "naming the stuck judgement"
    assert_contains "$OUT" "cls checklist" "and the full cls"
    assert_contains "$OUT" "end on the completion line alone, with no summary" "and no closing summary /clear would wipe (the owner 2026-12-09)"
    assert_not_contains "$OUT" " CLS_DUE" "and no plain CLS_DUE"
    assert_eq "sA" "$(sval cls_sid)" "marked for this round"
    ctx 80
    assert_not_contains "$OUT" "LOOP_CLS_DUE" "once per round (out: $OUT)"
    rm -rf "$LOOP_STATE_DIR"; rm -f "$HOME/.claude/.ctx-oneshot-"*
    ctx 55
    assert_contains "$OUT" "CLS_DUE" "a session that does not loop still gets CLS_DUE at 50 % (out: $OUT)"
    rm -f "$HOME/.claude/.ctx-oneshot-"*; mkloop 1001 threshold=50   # CFG-1458: a loop at 50 restarts at 50
    ctx 50
    assert_contains "$OUT" "LOOP_CLS_DUE: context at 50 % (loop threshold 50 %" "a loop with threshold 50 gets LOOP_CLS_DUE at 50 % (out: $OUT)"
}
run_test "9: context-budget.sh — LOOP_CLS_DUE at the loop's threshold, no CLS_DUE while looping" test_context_budget_loop_lines

test_context_budget_loop_end_and_care() {
    setup_env
    mkloop 1001 max=2 restarts=2
    ctx 77
    assert_contains "$OUT" "LOOP_END: the 2 restarts are used up" "count used up at the threshold → LOOP_END (out: $OUT)"
    assert_eq "ended" "$(sval state)" "state ended"
    mkloop 1001
    mkdir -p "$TEST_TMPDIR/cs"; export LOOP_STATUS_FILE="$TEST_TMPDIR/cs/status.json"
    printf '{"activeAccountNumber":1,"accounts":[{"number":1,"active":true,"alias":"primary","threshold":95.0,"usage":{"sevenDay":{"pct":96.0}}}]}' > "$LOOP_STATUS_FILE"
    ctx 77
    assert_contains "$OUT" "LOOP_END: the active account is at its switch line" "tokens at the switch line → LOOP_END, never a switch (out: $OUT)"
    export LOOP_STATUS_FILE="$TEST_TMPDIR/none/status.json"
    mkloop 1001
    printf 'active %s 2002 cfg-agent-fleet sC 80\n' "$(date +%s)" > "$HOME/.afd-care"
    ctx 90
    assert_not_contains "$OUT" "LOOP_CLS_DUE" "under an active care shift the caretaker gives the limit: no LOOP_CLS_DUE (out: $OUT)"
    assert_not_contains "$OUT" "CLS_DUE" "and no CLS_DUE either"
    assert_eq "active" "$(sval state)" "the loop stays active"
}
run_test "10: context-budget.sh — LOOP_END for count and tokens at the threshold; silent under care" test_context_budget_loop_end_and_care

# ── cloud-routine-guard.sh: the built-in /loop skill in a `loop` keyword turn ──
skill() { # skill <name> [sid] — RC, ERR from the guard
    RC=0
    ERR=$(printf '{"tool_name":"Skill","session_id":"%s","cwd":"%s","tool_input":{"skill":"%s","args":"5m /foo"}}' "${2:-sA}" "$HOME/proj-a" "$1" | CLAUDE_PROJECT_DIR="$HOME/proj-a" bash "$GUARD" 2>&1 >/dev/null) || RC=$?
}
test_guard_blocks_builtin_loop_skill_after_keyword() {
    setup_env
    mkdir -p "$LOOP_STATE_DIR"; : > "$LOOP_STATE_DIR/kw.sA"
    skill loop
    assert_eq "2" "$RC" "Skill(loop) in a turn whose prompt was the fleet keyword is blocked (err: $ERR)"
    assert_contains "$ERR" "fleet quick command" "and told why"
    assert_contains "$ERR" "LOOP_ARMED" "pointing at the LOOP_ARMED line"
    skill loop sB
    assert_eq "0" "$RC" "another session (no marker) may use the skill (err: $ERR)"
    rm -f "$LOOP_STATE_DIR/kw.sA"; skill loop
    assert_eq "0" "$RC" "without the marker (the next prompt removed it) the skill is allowed"
    skill schedule
    assert_eq "2" "$RC" "the schedule skill stays blocked"
}
run_test "11: cloud-routine-guard.sh blocks Skill(loop) only in a loop-keyword turn" test_guard_blocks_builtin_loop_skill_after_keyword

# ── CFG-1430: the user's return asks every open parked decision, not only DND's end ─────────────
park() { printf '# x\n\n## Parked decisions\n%s' "$1" > "$HOME/proj-a/docs/pending-x.md"; }
back_by() { cut -d' ' -f2 "$HOME/.afd-back" 2>/dev/null; }

test_afk_off_asks_parked_decisions_everywhere() {
    setup_env
    park $'- Q-PA-1: ship it? yes (recommended), no\n'
    date -Iseconds > "$HOME/.afd-afk"
    prompt "afk off"
    assert_contains "$OUT" "AFK mode deactivated." "(out: $OUT)"
    assert_file_exists "$HOME/.afd-back" "afk off stamps the user's return"
    assert_eq "afk-off" "$(back_by)" "by afk-off"
    assert_contains "$OUT" "USER_BACK:" "the session ending AFK with parked decisions is told to ask them (out: $OUT)"
    assert_contains "$OUT" "afk off at" "and why"
    assert_contains "$OUT" "docs/pending-x.md" "naming the file"
    assert_contains "$OUT" "open: Q-PA-1" "and the open IDs"
    assert_contains "$OUT" "one by one" "one by one"
    assert_not_contains "$OUT" "DND_END" "not as a DND end"
    prompt "next"
    assert_not_contains "$OUT" "USER_BACK" "once (out: $OUT)"
    prompt "startup" sC "$HOME/proj-a"
    assert_not_contains "$OUT" "USER_BACK" "once per PROJECT per return: the next loop round's fresh session is not asked again (out: $OUT)"
    prompt "hi" sD "$HOME/proj-b"
    assert_not_contains "$OUT" "USER_BACK" "a project without parked decisions gets none (out: $OUT)"
    rm -f "$LOOP_STATE_DIR"/user-back.* "$LOOP_STATE_DIR"/dnd-end.*
    echo "$(( $(date +%s) - 7201 )) afk-off" > "$HOME/.afd-back"
    prompt "startup" sE "$HOME/proj-a"
    assert_not_contains "$OUT" "USER_BACK" "a return older than PARKED_BACK_MAX_AGE (2 h) is not delivered (out: $OUT)"
    echo "$(( $(date +%s) - 60 )) afk-off" > "$HOME/.afd-back"
    prompt "startup" sE "$HOME/proj-a"
    assert_contains "$OUT" "USER_BACK:" "a recent one is (out: $OUT)"
    rm -f "$HOME/.afd-back"; date -Iseconds > "$HOME/.afd-afk"
    echo '{"id":810,"message":"afk off","timestamp":"t"}' > "$HOME/pending.jsonl"
    prompt "startup" sF "$HOME/proj-b"
    assert_eq "afk-off" "$(back_by)" "a Telegram afk off stamps the return too (out: $OUT)"
}
run_test "12: afk off is the user's return — the project holding parked decisions gets USER_BACK once per return; an old return is not delivered" test_afk_off_asks_parked_decisions_everywhere

# the owner 2026-12-11 (Q-1430-B2): "if afk is off, why would 30min of silence be required for what???? with afk off questions
# should be asked as they would usually be" — an own message is never the return; with AFK off a session simply asks.
test_an_own_message_is_not_the_return() {
    setup_env
    park $'- Q-PA-1: ship it?\n'
    prompt "the very first message here"
    assert_file_not_exists "$HOME/.afd-back" "an own message stamps no return (out: $OUT)"
    assert_file_not_exists "$HOME/.afd-back.seen" "and no moment is remembered: the silence rule is gone"
    touch -d '3 hours ago' "$HOME/proj-a/docs/pending-x.md"
    prompt "hello, what is new, three hours later?"
    assert_file_not_exists "$HOME/.afd-back" "a message after hours of silence stamps nothing either (out: $OUT)"
    assert_not_contains "$OUT" "USER_BACK" "with AFK off the session asks as it usually would — no USER_BACK line (out: $OUT)"
    echo '{"id":820,"message":"@proj-a how far are you?","timestamp":"t"}' > "$HOME/pending.jsonl"
    prompt "startup" sB "$HOME/proj-b"
    assert_file_not_exists "$HOME/.afd-back" "a Telegram message stamps no return (out: $OUT)"
    prompt "startup" sF "$HOME/proj-a"
    assert_not_contains "$OUT" "USER_BACK" "and no USER_BACK follows (out: $OUT)"
    assert_eq "0" "$(cat "$AFKLOG" 2>/dev/null | grep -c 'user-back by=message\|user-back by=telegram')" "nothing logged as a return by message"
}
run_test "13: an own message — console or Telegram, after any silence — is NOT the return; afk off is (Q-1430-B2)" test_an_own_message_is_not_the_return

test_no_ask_while_dnd_is_on() {
    setup_env
    park $'- Q-PA-1: ship it?\n'
    prompt "dnd"
    echo "$(date +%s) afk-off" > "$HOME/.afd-back"
    prompt "lsd"
    assert_not_contains "$OUT" "USER_BACK" "while DND is on nothing is asked (out: $OUT)"
    assert_file_not_exists "$LOOP_STATE_DIR/dnd-end.sA" "and the stamp is not consumed"
    sleep 1; prompt "dnd off"
    assert_contains "$OUT" "DND_END:" "DND's end (AFK restored to off) asks them (out: $OUT)"
    assert_not_contains "$OUT" "USER_BACK" "once, as a DND end"
    assert_eq "0" "$(grep -c 'DND ended' "$HOME/afd-calls.log")" "no Telegram line when AFK is off after DND: the sessions ask (calls: $(calls | grep notify))"
}
run_test "14: nothing is asked while DND is on (the stamp waits); DND's end with AFK off asks, with no Telegram line" test_no_ask_while_dnd_is_on

test_answered_parked_decisions_are_not_open() {
    setup_env
    park $'- Q-PA-1: ship it?\n- **Q-PA-2** — which colour?\n- ~~Q-PA-3: moot~~\n- a question without an ID\n'
    printf '<!-- Action: reference -->\n# old\n\n## Parked decisions\n- Q-PA-7: settled\n' > "$HOME/proj-a/docs/pending-old.md"
    mkdir -p "$LOOP_STATE_DIR/parked-answered"
    printf '%s proj-a\nred\n' "$(( $(date +%s) - 60 ))" > "$LOOP_STATE_DIR/parked-answered/Q-PA-2"
    date -Iseconds > "$HOME/.afd-afk"; prompt "afk off"
    assert_contains "$OUT" "USER_BACK:" "(out: $OUT)"
    assert_contains "$OUT" "open: Q-PA-1 and 1 without an ID" "the open ones: not the answered, struck or settled"
    assert_not_contains "$OUT" "Q-PA-7" "a settled file's are not open"
    assert_not_contains "$OUT" "Q-PA-3" "nor a struck one"
    assert_contains "$OUT" "still listed: Q-PA-2 (red" "the answered one still listed is named for removal"
    printf '%s proj-a\nyes\n' "$(date +%s)" > "$LOOP_STATE_DIR/parked-answered/Q-PA-1"
    park $'- Q-PA-1: ship it?\n- Q-PA-2: which colour?\n'
    sleep 1; date -Iseconds > "$HOME/.afd-afk"; prompt "afk off"
    assert_not_contains "$OUT" "USER_BACK" "nothing open: no ask (out: $OUT)"
    assert_contains "$OUT" "PARKED_STALE:" "but the stale entries are named"
    assert_contains "$OUT" "Q-PA-1 (yes" "with their answers"
    printf '%s proj-b\nno\n' "$(date +%s)" > "$LOOP_STATE_DIR/parked-answered/Q-PA-1"
    sleep 1; date -Iseconds > "$HOME/.afd-afk"; prompt "afk off"
    assert_contains "$OUT" "open: Q-PA-1" "another project's record does not settle this project's (out: $OUT)"
}
run_test "15: a recorded answer closes a parked decision; struck items and settled files are not open; stale entries are named" test_answered_parked_decisions_are_not_open

test_idle_wake_on_user_back() {
    setup_env
    export AFD_IDLE_POLL=1 AFD_IDLE_MAX=5 AFD_IDLE_PARENT_PID=$$
    park $'- Q-PA-2: which colour?\n'
    ( sleep 1; echo "$(date +%s) afk-off" > "$HOME/.afd-back" ) &
    local rc=0 err t0=$SECONDS
    err=$(printf '{"hook_event_name":"Stop","session_id":"sI","cwd":"%s"}' "$HOME/proj-a" | bash "$IDLE" 2>&1 >/dev/null) || rc=$?
    wait
    assert_eq "2" "$rc" "the idle session is woken (exit 2) when the user is back and it holds parked decisions (err: $err)"
    assert_contains "$err" "USER_BACK:" "with the USER_BACK line"
    assert_eq "1" "$(( SECONDS - t0 <= 4 ))" "within seconds (took $(( SECONDS - t0 ))s)"
    rc=0; err=$(printf '{"hook_event_name":"Stop","session_id":"sI","cwd":"%s"}' "$HOME/proj-a" | bash "$IDLE" 2>&1 >/dev/null) || rc=$?
    assert_eq "0" "$rc" "the same session is not woken twice for the same return"
}
run_test "16: afd-idle-wake.sh wakes an idle session with parked decisions when the user is back" test_idle_wake_on_user_back

test_no_user_back_while_afk_is_on() {
    setup_env
    park $'- Q-PA-1: ship it?\n'
    date -Iseconds > "$HOME/.afd-afk"
    prompt "hello, I am typing with AFK on"
    assert_file_not_exists "$HOME/.afd-back" "an own message while AFK is on stamps no return: no AskUserQuestion under AFK (session-care.md §Run 17) (out: $OUT)"
    assert_not_contains "$OUT" "USER_BACK" "(out: $OUT)"
    echo '{"id":830,"message":"@proj-a how far?","timestamp":"t"}' > "$HOME/pending.jsonl"
    prompt "startup" sB "$HOME/proj-b"
    assert_file_not_exists "$HOME/.afd-back" "a Telegram message while AFK is on stamps nothing either (out: $OUT)"
    echo "$(date +%s) message" > "$HOME/.afd-back"   # a stamp that exists while AFK is on (written before `afk`) waits
    prompt "lsd"
    assert_not_contains "$OUT" "USER_BACK" "a return stamp is not delivered while AFK is on (out: $OUT)"
    assert_eq "" "$(ls "$LOOP_STATE_DIR"/user-back.* 2>/dev/null)" "and is not consumed"
    sleep 1; prompt "afk off"
    assert_contains "$OUT" "USER_BACK:" "afk off delivers it (out: $OUT)"
    assert_contains "$OUT" "afk off at" "as the return it is"
}
run_test "17: no USER_BACK while AFK is on — an own message or Telegram message stamps nothing, a stamp waits, afk off delivers" test_no_user_back_while_afk_is_on

test_id_shapes_and_prefix_collision() {
    setup_env
    park $'- Q-1430-RULE: the rule text? yes, no\n- **Q-1430-RULE2** — a sibling\n- Q-1430: the bare one\n- Q-1430-BUILDER-1: builder\n- Q-CFG-PXLIVE: live?\n- Q-1424-ROUTE: route\n- Q-PRIO-1210: priority\n- Q-PC-COMPUTE: compute here?\n- Q-alpha-3: lower case project\n- Q-BETA-5: five\n- Q-1441-BUILDER-2: two\n'
    local open
    open=$(source "$REPO_ROOT/global/hooks/lib-parked.sh"; parked_scan "$HOME/proj-a"; echo "$PARKED_OPEN")
    assert_eq "Q-1430-RULE Q-1430-RULE2 Q-1430 Q-1430-BUILDER-1 Q-CFG-PXLIVE Q-1424-ROUTE Q-PRIO-1210 Q-PC-COMPUTE Q-alpha-3 Q-BETA-5 Q-1441-BUILDER-2" "$open" "every ID is the WHOLE token, case as written"
    mkdir -p "$LOOP_STATE_DIR/parked-answered"
    printf '%s proj-a\nyes\n' "$(date +%s)" > "$LOOP_STATE_DIR/parked-answered/Q-1430"
    open=$(source "$REPO_ROOT/global/hooks/lib-parked.sh"; parked_scan "$HOME/proj-a"; echo "$PARKED_OPEN|$PARKED_DONE")
    assert_contains "$open" "Q-1430-RULE Q-1430-RULE2 Q-1430-BUILDER-1" "an answer to Q-1430 closes Q-1430 alone, not its prefix siblings"
    assert_not_contains "${open%%|*}" " Q-1430 " "Q-1430 is closed"
    assert_contains "${open##*|}" "Q-1430 (yes" "and named as answered"
    printf '%s proj-a\nno\n' "$(date +%s)" > "$LOOP_STATE_DIR/parked-answered/Q-1430-RULE"
    printf '%s proj-a\nok\n' "$(date +%s)" > "$LOOP_STATE_DIR/parked-answered/Q-alpha-3"
    open=$(source "$REPO_ROOT/global/hooks/lib-parked.sh"; parked_scan "$HOME/proj-a"; echo "$PARKED_OPEN")
    assert_eq "Q-1430-RULE2 Q-1430-BUILDER-1 Q-CFG-PXLIVE Q-1424-ROUTE Q-PRIO-1210 Q-PC-COMPUTE Q-BETA-5 Q-1441-BUILDER-2" "$open" "Q-1430-RULE and Q-alpha-3 closed exactly; Q-1430-RULE2 stays open"
}
run_test "18: IDs are whole tokens — Q-1430-RULE, Q-1430-RULE2 and Q-1430 are three decisions; Q-PC-COMPUTE and Q-alpha-3 are IDs" test_id_shapes_and_prefix_collision

# ── CFG-1430 (c), the owner 2026-12-11 (Q-1430-B7): DND ends while AFK stays on → the sessions ask nothing; ONE Telegram message
# (fleet-wide) lists the projects with their open parked decisions and asks whether to answer them on Telegram now or
# wait for afk off. The owner (Q-1430-C1): "i am talking to an llm, right? so why can i not just answer in plain text???" — no
# keyword: the user's Telegram Reply to that message (tagged with the sending project, so CFG-838 routes it there) reaches
# that session with the replied-to text and a PARKED_REPLY hint; the session reads the user's words and, when they mean
# "ask now", runs `afx parked ask-now` (parked.sh → parked_user_back ask-now), the one return USER_BACK delivers under
# AFK (the AskUserQuestion then goes to Telegram through the AFK relay by itself); no reply = they wait for afk off. ─────
PARKED_CMD="$REPO_ROOT/setup/scripts/parked.sh"
fleet_notices() { cat "$HOME/afd-calls.log" 2>/dev/null | grep -c 'notify all \[[a-z0-9-]*\] DND ended'; }
test_dnd_end_under_afk_sends_one_telegram_line_and_asks_nothing() {
    setup_env
    export AFD_PROJECT_ROOTS="$HOME"
    mkdir -p "$HOME/proj-c" "$HOME/proj-d/docs" "$HOME/not-a-repo/docs"; git -C "$HOME/proj-c" init -q; git -C "$HOME/proj-d" init -q
    park $'- Q-PA-1: ship it?\n- Q-PA-2: colour?\n- Q-PA-3: answered already\n'
    mkdir -p "$LOOP_STATE_DIR/parked-answered"; printf '%s proj-a\nred\n' "$(date +%s)" > "$LOOP_STATE_DIR/parked-answered/Q-PA-3"
    printf '# b\n\n## Parked decisions\n- Q-PB-1: one here\n' > "$HOME/proj-b/next-session-task.md"
    printf '<!-- Action: reference -->\n# d\n\n## Parked decisions\n- Q-PD-1: settled file\n' > "$HOME/proj-d/docs/pending-d.md"
    printf '# n\n\n## Parked decisions\n- Q-N-1: not a git repo\n' > "$HOME/not-a-repo/docs/pending-n.md"
    date -Iseconds > "$HOME/.afd-afk"            # AFK was on before dnd: it stays on after
    prompt "dnd"; rm -f "$HOME/afd-calls.log"
    prompt "dnd off"
    assert_file_not_exists "$HOME/.afd-dnd" "DND is off (out: $OUT)"
    assert_file_exists "$HOME/.afd-afk" "AFK stays on"
    assert_not_contains "$OUT" "DND_END" "the session ending DND asks nothing while AFK is on (out: $OUT)"
    assert_not_contains "$OUT" "USER_BACK" "nor as USER_BACK"
    assert_eq "1" "$(fleet_notices)" "exactly ONE Telegram line went out (calls: $(calls | grep notify))"
    local line; line=$(grep 'DND ended' "$HOME/afd-calls.log")
    assert_contains "$line" "notify all [proj-a] DND ended" "tagged with the project that ended DND, so the user's Reply routes back to it (CFG-838) (line: $line)"
    assert_contains "$line" "AFK stays on" "it says AFK stays on"
    assert_contains "$line" "Open parked decisions: proj-a 2, proj-b 1" "and lists each project with its OPEN parked decisions, by name (line: $line)"
    assert_not_contains "$line" "proj-c" "a project without any is not listed"
    assert_not_contains "$line" "proj-d" "nor one whose section sits in a settled file"
    assert_not_contains "$line" "not-a-repo" "nor a directory that is not a git repo"
    assert_not_contains "$line" "Q-PA-3" "an answered one is not counted"
    assert_contains "$line" "--channel telegram" "on Telegram"
    assert_contains "$line" "Reply to this message" "and asks for a plain-text Reply — no keyword (the owner, Q-1430-C1)"
    assert_not_contains "$line" '"ask"' "no reply word"
    assert_contains "$line" "afk off" "or waiting for afk off"
    assert_contains "$OUT" "DND_OFF:" "the console line (out: $OUT)"
    assert_contains "$OUT" "nothing is asked" "says that nothing is asked now"
    assert_eq "afk" "$(cut -d' ' -f3 "$HOME/.afd-dnd.end")" "the end stamp carries the afk mark (stamp: $(cat "$HOME/.afd-dnd.end"))"
    assert_eq "42" "$(head -1 "$LOOP_STATE_DIR/dnd-end-notice" | cut -d' ' -f1)" "the notice's notification id is recorded, to recognise the user's Reply (record: $(head -1 "$LOOP_STATE_DIR/dnd-end-notice" 2>/dev/null))"
    assert_contains "$(sed -n 2p "$LOOP_STATE_DIR/dnd-end-notice")" "Open parked decisions: proj-a 2, proj-b 1" "with its text"
    prompt "hi" sC "$HOME/proj-a"
    assert_not_contains "$OUT" "DND_END" "another session of a project holding parked decisions gets no DND_END for an end under AFK (out: $OUT)"
    prompt "hi" sD "$HOME/proj-b"
    assert_not_contains "$OUT" "DND_END" "(out: $OUT)"
    sleep 1; prompt "afk off" sC "$HOME/proj-a"
    assert_contains "$OUT" "USER_BACK:" "afk off later is the return and asks them (out: $OUT)"
    assert_contains "$OUT" "afk off at" "as afk off"
    assert_not_contains "$OUT" "DND_END" "the superseded DND end is not replayed on top"
    assert_eq "1" "$(fleet_notices)" "and no second Telegram line"
}
run_test "19: DND ends while AFK stays on — nothing asked, ONE Telegram line with the open counts per project; afk off later asks" test_dnd_end_under_afk_sends_one_telegram_line_and_asks_nothing

test_dnd_end_under_afk_by_message_or_telegram_and_without_open_ones() {
    setup_env
    export AFD_PROJECT_ROOTS="$HOME"
    park $'- Q-PA-1: ship it?\n'
    # ended by the user's own console message while AFK was on before dnd
    date -Iseconds > "$HOME/.afd-afk"; prompt "dnd"; rm -f "$HOME/afd-calls.log"
    prompt "please check the build logs"
    assert_file_not_exists "$HOME/.afd-dnd" "the message ends DND (out: $OUT)"
    assert_eq "1" "$(fleet_notices)" "one Telegram line (calls: $(calls | grep notify))"
    assert_not_contains "$OUT" "DND_END" "nothing asked (out: $OUT)"
    # ended by a Telegram message (lib-afd-msg.sh's end) — the same single line
    prompt "dnd"; rm -f "$HOME/afd-calls.log"
    echo '{"id":840,"message":"@proj-a how far are you?","timestamp":"t"}' > "$HOME/pending.jsonl"
    prompt "startup" sB "$HOME/proj-b"
    assert_file_not_exists "$HOME/.afd-dnd" "the Telegram message ends DND (calls: $(calls))"
    assert_eq "1" "$(fleet_notices)" "one Telegram line (calls: $(calls | grep notify))"
    assert_contains "$(grep 'DND ended' "$HOME/afd-calls.log")" "proj-a 1" "with the count"
    assert_contains "$(grep 'DND ended' "$HOME/afd-calls.log")" "notify all [proj-b] DND ended" "tagged with the consumer that ended DND (line: $(grep 'DND ended' "$HOME/afd-calls.log"))"
    prompt "startup" sF "$HOME/proj-a"
    assert_not_contains "$OUT" "DND_END" "the project holding them asks nothing (out: $OUT)"
    # nothing open anywhere: no line at all
    rm -f "$HOME/proj-a/docs/pending-x.md"
    prompt "dnd"; rm -f "$HOME/afd-calls.log"; prompt "dnd off"
    assert_eq "0" "$(fleet_notices)" "no open parked decision in any project: no Telegram line (calls: $(calls | grep notify))"
    assert_file_exists "$HOME/.afd-afk" "AFK still on"
}
run_test "20: the same single line when DND ends by a console or Telegram message with AFK staying on; none when nothing is open" test_dnd_end_under_afk_by_message_or_telegram_and_without_open_ones

test_plain_text_reply_reaches_the_session_with_the_notice_and_the_command() {
    setup_env
    export AFD_PROJECT_ROOTS="$HOME"
    park $'- Q-PA-1: ship it?\n'
    date -Iseconds > "$HOME/.afd-afk"; prompt "dnd"; prompt "dnd off"; rm -f "$HOME/afd-calls.log"   # proj-a (sA) sent notice #42
    # the user's plain-text Reply to #42, consumed by another project's session: routed to proj-a (CFG-838), not acted on by a keyword
    echo '{"id":850,"message":"yes, ask me now please","timestamp":"t","reply_to":42,"reply_to_project":"proj-a"}' > "$HOME/pending.jsonl"
    prompt "startup" sB "$HOME/proj-b"
    assert_file_not_exists "$HOME/.afd-back" "no keyword: the consumer stamps nothing by itself (out: $OUT)"
    assert_not_contains "$OUT" "PARKED_REPLY" "and gets no hint — the Reply is proj-a's (out: $OUT)"
    assert_file_contains "$AFD_MSG_DIR/proj-a.jsonl" "ask me now" "the Reply is queued for the project that sent the notice"
    prompt "startup" sF "$HOME/proj-a"
    assert_contains "$OUT" "=== Telegram from" "proj-a receives it as a Telegram message (out: $OUT)"
    assert_contains "$OUT" "yes, ask me now please" "the user's words"
    assert_contains "$OUT" "(reply to #42)" "labelled as the Reply to #42"
    assert_contains "$OUT" "PARKED_REPLY:" "and the hint for an LLM to decide (out: $OUT)"
    assert_contains "$OUT" "Open parked decisions: proj-a 1" "carrying the replied-to notice's text (the server does not send it)"
    assert_contains "$OUT" "afx parked ask-now" "and the one command that asks them now"
    assert_contains "$OUT" "afk off" "or leaving them for afk off"
    assert_not_contains "$OUT" "USER_BACK:" "nothing is asked until the session decides (out: $OUT)"
    assert_file_not_exists "$HOME/.afd-back" "no stamp yet"
    # a later message that is no Reply to the notice carries no hint
    echo '{"id":853,"message":"@proj-a how far are you?","timestamp":"t"}' > "$HOME/pending.jsonl"
    prompt "startup" sF "$HOME/proj-a"
    assert_not_contains "$OUT" "PARKED_REPLY" "an ordinary message gets no hint (out: $OUT)"
    # the session decided "now": the documented command stamps the return, delivered under AFK
    local cmd; cmd=$(PARKED_LIB="$REPO_ROOT/global/hooks/lib-parked.sh" bash "$PARKED_CMD" ask-now 2>&1); local crc=$?
    assert_eq "0" "$crc" "afx parked ask-now (out: $cmd)"
    assert_contains "$cmd" "PARKED_ASK_NOW" "says what it did"
    assert_eq "ask-now" "$(back_by)" "stamped as ask-now"
    prompt "next" sF "$HOME/proj-a"
    assert_contains "$OUT" "USER_BACK:" "the project holding them is told to ask — AFK is on, the relay takes the question to Telegram (out: $OUT)"
    assert_contains "$OUT" "Telegram" "the line says the user asked for them on Telegram"
    assert_contains "$OUT" "open: Q-PA-1" "naming the open ones"
    prompt "startup" sG "$HOME/proj-a"
    assert_not_contains "$OUT" "USER_BACK" "once per project (out: $OUT)"
    assert_file_exists "$HOME/.afd-afk" "AFK is still on"
    # the idle waiter: a Reply to the notice queued for an idle proj-a wakes it with the same hint; an ask-now stamp wakes it too
    export AFD_IDLE_POLL=1 AFD_IDLE_MAX=5 AFD_IDLE_PARENT_PID=$$
    rm -f "$LOOP_STATE_DIR"/user-back.* "$AFD_MSG_DIR"/*.jsonl "$HOME/.afd-back"
    echo '{"id":854,"message":"go ahead","timestamp":"t","reply_to":42,"reply_to_project":"proj-a"}' > "$AFD_MSG_DIR/proj-a.jsonl"
    local rc=0 err
    err=$(printf '{"hook_event_name":"Stop","session_id":"sI","cwd":"%s"}' "$HOME/proj-a" | bash "$IDLE" 2>&1 >/dev/null) || rc=$?
    assert_eq "2" "$rc" "woken (exit 2) for the Reply (err: $err)"
    assert_contains "$err" "PARKED_REPLY:" "with the hint (err: $err)"
    assert_contains "$err" "afx parked ask-now" "and the command"
    ( sleep 1; echo "$(date +%s) ask-now" > "$HOME/.afd-back" ) &
    rc=0; err=$(printf '{"hook_event_name":"Stop","session_id":"sJ","cwd":"%s"}' "$HOME/proj-a" | bash "$IDLE" 2>&1 >/dev/null) || rc=$?
    wait
    assert_eq "2" "$rc" "woken (exit 2) by the ask-now stamp with AFK on (err: $err)"
    assert_contains "$err" "USER_BACK:" "with the USER_BACK line"
}
run_test "21: the user's plain-text Reply reaches the session that sent the notice, with the notice text and the command; afx parked ask-now asks them under AFK" test_plain_text_reply_reaches_the_session_with_the_notice_and_the_command

# ── lrn 2026-12-18 (the user: "i still see 4 parked decisions after i have asked you two times already to go over them"): with AFK
# and DND off, EVERY turn of a session whose project holds open parked decisions says so, by ID — not only at DND's end or
# the user's return — so a session never reports "nothing to do" with decisions open, and never asks them under another header
test_parked_open_on_every_turn_while_present() {
    setup_env
    park $'- **Q-PO-1** — ship it? yes (recommended), no\n- Q-PO-2: and this?\n'
    prompt "hello"
    assert_contains "$OUT" "PARKED_OPEN: 2" "an ordinary turn names the open count (out: $OUT)"
    assert_contains "$OUT" "Q-PO-1, Q-PO-2" "and the IDs"
    assert_contains "$OUT" "header" "and how to ask them (the ID as the header)"
    prompt "next"
    assert_contains "$OUT" "PARKED_OPEN: 2" "again on the next turn — every turn, not once"
    mkdir -p "$LOOP_STATE_DIR/parked-answered"
    printf '%s proj-a\nyes\n' "$(date +%s)" > "$LOOP_STATE_DIR/parked-answered/Q-PO-1"
    prompt "after one answer"
    assert_contains "$OUT" "PARKED_OPEN: 1 open parked decision (Q-PO-2)" "an answered one leaves the line (out: $OUT)"
    date -Iseconds > "$HOME/.afd-afk"
    prompt "while away"
    assert_not_contains "$OUT" "PARKED_OPEN" "nothing while AFK is on (out: $OUT)"
    rm -f "$HOME/.afd-afk"
    # (under DND the user's own message ENDS DND — test 3 — so no typed turn sees DND on; the lib's DND check is for that)
    local hint; hint=$(date -Iseconds > "$HOME/.afd-dnd"; source "$REPO_ROOT/global/hooks/lib-parked.sh"; parked_open_hint "$HOME/proj-a"; echo "$PARKED_HINT_LINE")
    assert_eq "" "$hint" "the lib gives nothing while DND is on"
    rm -f "$HOME/.afd-dnd"
    printf '%s proj-a\nno\n' "$(date +%s)" > "$LOOP_STATE_DIR/parked-answered/Q-PO-2"
    prompt "all answered"
    assert_not_contains "$OUT" "PARKED_OPEN" "nothing once all are answered (out: $OUT)"
}
run_test "22: PARKED_OPEN on every turn while parked decisions are open (AFK and DND off), by ID; none under AFK/DND or when all are answered" test_parked_open_on_every_turn_while_present

suite_summary
