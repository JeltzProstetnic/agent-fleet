#!/usr/bin/env bash
# Tests for global/hooks/lib-care.sh through the real afk-deactivate.sh (CFG-1021): a typed `care` /
# `care off` that is the WHOLE message arms or ends session caretaking; harness-delivered turns
# never do; one caretaker at a time (HELD, takeover, same pid after cls); AFK and care are
# independent; the caretaker's stale-watch reminder; a Telegram-only `care off`; the fast path
# spawns no python; a partial deploy without the lib still ends AFK.
# Every case runs in a temp HOME with a fixture /proc (CARE_PROC), a fixed claude pid
# (CARE_CLAUDE_PID), a fixture registry and a mock afd CLI: no real ~/.afd-care, ~/.afd-afk,
# afk.log, afd server or claude process is read or written.
source "$(dirname "$0")/test-helpers.sh"

HOOK="$REPO_ROOT/global/hooks/afk-deactivate.sh"
LIB="$REPO_ROOT/global/hooks/lib-care.sh"

suite_header "lib-care.sh + afk-deactivate.sh §1b (care / care off, CFG-1021)"

mkproj() { local d="$TEST_TMPDIR/$1"; mkdir -p "$d"; git -C "$d" init -q; echo "$d"; }

setup_env() {
    export HOME="$TEST_TMPDIR/home"
    export AFD_MSG_DIR="$HOME/.afd-msgs"
    unset AFD_PROJECT_ROOTS CARE_FILE CARE_STATE_DIR CARE_AFK_FILE CARE_LOG CARE_CARETAKERS CARE_LOCK_WAIT CARE_DEFAULT_THRESHOLD
    mkdir -p "$HOME/.local/bin" "$HOME/.claude/logs"
    export CARE_PROC="$TEST_TMPDIR/proc"
    mkdir -p "$CARE_PROC/1001" "$CARE_PROC/2002"     # 1001 = this session's claude, 2002 = another live one
    export CARE_CLAUDE_PID=1001
    CARE_F="$HOME/.afd-care"; CARE_DIR="$HOME/.afd-care.d"; AFKLOG="$HOME/.claude/logs/afk.log"
    PROJ=$(mkproj cfg-agent-fleet); touch "$PROJ/sync.sh"
    export CONFIG_REPO="$PROJ"                        # the config repo is a default caretaker
    export CARE_LEDGER_DIR="$PROJ"                    # CFG-1467: the watch's ledger reads this fixture, never a real repo
    export CARE_REGISTRY="$TEST_TMPDIR/registry.md"
    cat > "$CARE_REGISTRY" << 'EOF'
| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |
|---------|----------|--------|------|---------------|----------|------|-------|-------|
| alpha | P1 | — | `~/alpha` | | x | code | active | |
| bravo | P2 | — | `~/bravo` | | x | code | active | |
| charlie-tools | P3 | — | `~/work/chtools` | | x | code | active | |
| cfg-agent-fleet | P1 | — | `~/cfg-agent-fleet` | | x | meta | active | |
| infrastructure | P2 | — | `~/infrastructure` | | x | infra | active | |
| notes | P4 | — | `~/notes` | | x | writing | active | |
EOF
    cat > "$HOME/.local/bin/afd" << 'EOF'
#!/usr/bin/env bash
if [[ "$1" == "messages" && -f "$HOME/pending.jsonl" ]]; then
    cat "$HOME/pending.jsonl"; rm -f "$HOME/pending.jsonl"
fi
exit 0
EOF
    chmod +x "$HOME/.local/bin/afd"
}

# payload <prompt> [cwd] [source] [session_id] — Claude Code's UserPromptSubmit JSON
payload() {
    python3 -c 'import json, sys
d = {"hook_event_name": "UserPromptSubmit", "session_id": sys.argv[4] or "sess-t", "prompt": sys.argv[1], "cwd": sys.argv[2]}
if sys.argv[3]:
    d["source"] = sys.argv[3]
print(json.dumps(d))' "$1" "${2:-$PROJ}" "${3:-}" "${4:-}"
}
run_prompt() { RC=0; OUT=$(payload "$@" | bash "${HOOK_UNDER_TEST:-$HOOK}" 2>&1) || RC=$?; }

field() { awk -v n="$1" '{ print $n }' "$CARE_F" 2>/dev/null; }
nfields() { awk '{ print NF }' "$CARE_F" 2>/dev/null; }
set_state() { printf '%s\n' "$*" > "$CARE_F"; }
now() { date +%s; }

# ── 1-3: what arms, and what never does ──────────────────────────────────────────
test_care_arms() {
    setup_env
    run_prompt "care"
    assert_eq "armed" "$(field 1)" "a typed 'care' arms caretaking (file: $(cat "$CARE_F" 2>/dev/null))"
    assert_eq "1001" "$(field 3)" "the owner is this session's claude pid"
    assert_eq "cfg-agent-fleet" "$(field 4)" "and its project"
    assert_eq "sess-t" "$(field 5)" "and its session id"
    assert_eq "75" "$(field 6)" "the default restart threshold is 75"
    assert_eq "6" "$(nfields)" "no scope: every live session is watched"
    local e; e=$(field 2)
    assert_eq "1" "$(( e >= $(now) - 5 && e <= $(now) ))" "the armed epoch is now (epoch $e)"
    assert_contains "$OUT" "CARE_ARMED:" "the model is told (out: $OUT)"
    assert_contains "$OUT" "knowledge/session-care.md" "to load the procedure"
    assert_contains "$OUT" "§Prepare" "and run §Prepare"
    assert_contains "$OUT" "the shift starts at the watch's first poll" "and that the shift starts at once, never waiting for AFK (the owner 2026-12-20) (out: $OUT)"
    assert_file_not_exists "$CARE_DIR/start-at-afk" "a plain 'care' sets no AFK gate"
    assert_contains "$OUT" "type care off to stop" "and how to stop it"
    assert_not_contains "$OUT" "WARNING" "the config repo is an intended caretaker"
    assert_file_contains "$AFKLOG" "care-armed by=hook project=cfg-agent-fleet" "the transition is logged"
    assert_file_not_exists "$HOME/.afd-afk" "arming never switches AFK"
}
run_test "1: a typed 'care' arms, owned by this claude pid, threshold 75, logged" test_care_arms

# CFG-1050 (the owner 2026-11-18: "80% treshohld is global default for this user and machine from now on"):
# the default comes from the machine's environment (a machine overlay sets it); an explicit number still wins.
test_machine_default_threshold() {
    setup_env
    export CARE_DEFAULT_THRESHOLD=80
    run_prompt "care"
    assert_eq "80" "$(field 6)" "CARE_DEFAULT_THRESHOLD=80 makes a bare 'care' arm at 80 (file: $(cat "$CARE_F" 2>/dev/null))" || return 1
    assert_contains "$OUT" "80 %" "the CARE_ARMED line names the machine default (out: $OUT)" || return 1
    rm -f "$CARE_F"; run_prompt "care alpha 65"
    assert_eq "65" "$(field 6)" "an explicit threshold still wins over the machine default" || return 1
    local bad
    for bad in 95 49 abc "" 8x0; do
        rm -f "$CARE_F"; export CARE_DEFAULT_THRESHOLD="$bad"; run_prompt "care"
        assert_eq "75" "$(field 6)" "an invalid default '$bad' falls back to 75" || return 1
    done
    unset CARE_DEFAULT_THRESHOLD
}
run_test "CFG-1050: the machine's CARE_DEFAULT_THRESHOLD sets the bare-care default; invalid → 75" test_machine_default_threshold

# CFG-1458 (the owner, Q-CTX-THRESH 2026-12-11 "At 50 %"): loop and care sessions restart at 50 % context — the accepted range is
# 50–90 wherever a threshold is taken: a typed number, the machine's env, the AFOS Settings file. 49 stays out.
test_threshold_range_from_50() {
    setup_env
    run_prompt "care 50"
    assert_eq "armed 50 6" "$(field 1) $(field 6) $(nfields)" "a typed 'care 50' arms at 50 (file: $(cat "$CARE_F" 2>/dev/null); out: $OUT)" || return 1
    rm -f "$CARE_F"; run_prompt "care alpha 55%"
    assert_eq "55 alpha" "$(field 6) $(field 7)" "'care alpha 55%' arms at 55 for alpha (file: $(cat "$CARE_F" 2>/dev/null))" || return 1
    rm -f "$CARE_F"; run_prompt "care 49"
    assert_file_not_exists "$CARE_F" "'care 49' is below the range: not a care command (file: $(cat "$CARE_F" 2>/dev/null))" || return 1
    export CARE_DEFAULT_THRESHOLD=50; run_prompt "care"
    assert_eq "50" "$(field 6)" "CARE_DEFAULT_THRESHOLD=50 is the bare-care default (file: $(cat "$CARE_F" 2>/dev/null))" || return 1
    export CARE_DEFAULT_THRESHOLD=80; echo 50 > "$HOME/.afd-care-default"
    rm -f "$CARE_F"; run_prompt "care"
    assert_eq "50" "$(field 6)" "AFOS Settings' 50 (~/.afd-care-default) beats the machine's 80 (file: $(cat "$CARE_F" 2>/dev/null))" || return 1
    echo 49 > "$HOME/.afd-care-default"
    rm -f "$CARE_F"; run_prompt "care"
    assert_eq "80" "$(field 6)" "AFOS Settings' 49 is out of range: the machine's 80 rules (file: $(cat "$CARE_F" 2>/dev/null))" || return 1
    rm -f "$HOME/.afd-care-default"; unset CARE_DEFAULT_THRESHOLD
}
run_test "CFG-1458: a threshold of 50 is taken (typed, machine env, AFOS file); 49 is not" test_threshold_range_from_50

# CFG-1458: a machine overlay (setup/config/machines/<m>/settings.json env.CARE_DEFAULT_THRESHOLD) makes its number the
# machine default — a bare `care` under that overlay's env arms at it. Every overlay of this tree that sets one is tried,
# the value read from the overlay itself; where this fleet's machine map exists, its two desktop overlays must say 50
# (the owner, Q-CTX-THRESH). A tree without such an overlay (the public template) has nothing to measure.
test_overlays_default_applies() {
    setup_env
    local f m v n=0
    for f in "$REPO_ROOT"/setup/config/machines/*/settings.json; do
        [[ -f "$f" ]] || continue
        v=$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1])).get("env", {}).get("CARE_DEFAULT_THRESHOLD", ""))' "$f")
        [[ -n "$v" ]] || continue
        m="${f%/settings.json}"; m="${m##*/}"; n=$(( n + 1 ))
        rm -f "$CARE_F"; CARE_DEFAULT_THRESHOLD="$v" run_prompt "care"
        echo "    measured: $m overlay CARE_DEFAULT_THRESHOLD=[$v] → a bare care armed at [$(field 6)]"
        assert_eq "$v" "$(field 6)" "the $m overlay's CARE_DEFAULT_THRESHOLD makes a bare care arm at it" || return 1
        [[ -f "$REPO_ROOT/setup/config/machines/machine-map.conf" ]] && { assert_eq "50" "$v" "this fleet's $m overlay sets 50 (CFG-1458)" || return 1; }
    done
    if [[ -f "$REPO_ROOT/setup/config/machines/machine-map.conf" ]]; then
        assert_eq "2" "$n" "this fleet's two desktop overlays set CARE_DEFAULT_THRESHOLD"
    else
        echo "    no machine map in this tree: $n overlay(s) set a default"
    fi
}
run_test "CFG-1458: every machine overlay's CARE_DEFAULT_THRESHOLD makes a bare care arm at it (this fleet: two overlays at 50)" test_overlays_default_applies

# CFG-1242 (the owner 2026-12-03 ~23:3x: "that number goes under settings in afos"): the number set in AFOS Settings lives in
# ~/.afd-care-default (CARE_DEFAULT_FILE) and wins over the machine's env; an invalid or missing file leaves the env's rule.
test_afos_settings_default_threshold() {
    setup_env
    export CARE_DEFAULT_THRESHOLD=80
    echo 85 > "$HOME/.afd-care-default"
    run_prompt "care"
    assert_eq "85" "$(field 6)" "~/.afd-care-default 85 beats CARE_DEFAULT_THRESHOLD=80 (file: $(cat "$CARE_F" 2>/dev/null))" || return 1
    assert_contains "$OUT" "85 %" "the CARE_ARMED line names it (out: $OUT)" || return 1
    rm -f "$CARE_F"; run_prompt "care alpha 65"
    assert_eq "65" "$(field 6)" "an explicit threshold still wins" || return 1
    local bad
    for bad in 95 49 abc ""; do
        rm -f "$CARE_F"; echo "$bad" > "$HOME/.afd-care-default"; run_prompt "care"
        assert_eq "80" "$(field 6)" "an invalid AFOS number '$bad' leaves the machine's 80" || return 1
    done
    rm -f "$CARE_F" "$HOME/.afd-care-default"; echo 70 > "$TEST_TMPDIR/elsewhere"
    CARE_DEFAULT_FILE="$TEST_TMPDIR/elsewhere" run_prompt "care"
    assert_eq "70" "$(field 6)" "CARE_DEFAULT_FILE names the file" || return 1
    unset CARE_DEFAULT_THRESHOLD
}
run_test "CFG-1242: the number set in AFOS Settings (~/.afd-care-default) is the bare-care default, over the machine's env" test_afos_settings_default_threshold

test_care_variants_arm() {
    setup_env
    local p
    for p in "Care" "  care.  " "CARE!" $'care\n'; do
        rm -f "$CARE_F"
        run_prompt "$p"
        assert_eq "armed" "$(field 1)" "'$p' arms (out: $OUT)"
    done
}
run_test "2: 'Care', ' care. ', 'CARE!' arm" test_care_variants_arm

test_non_commands_never_arm() {
    setup_env
    local p
    for p in "take care of the alpha and br sessions" "care about x" "careful" "scare" "don't care" \
             "I care" "care 49" "care 95%" "care alpha about" "care off alpha" "care 70 80" \
             "care c" "care. alpha" "please care"; do
        run_prompt "$p"
        assert_file_not_exists "$CARE_F" "'$p' does not arm"
        assert_not_contains "$OUT" "CARE_" "'$p' prints no care line (out: $OUT)"
    done
}
run_test "3: sentences, other words, out-of-range thresholds, ambiguous prefixes never arm" test_non_commands_never_arm

test_scope_and_threshold_tokens() {
    setup_env
    run_prompt "care alpha br 80%"
    assert_eq "armed 80 alpha bravo" "$(field 1) $(field 6) $(field 7) $(field 8)" "projects (a unique prefix too) and a threshold are stored (file: $(cat "$CARE_F"))"
    assert_contains "$OUT" "alpha bravo" "the scope is named (out: $OUT)"
    assert_contains "$OUT" "80 %" "and the threshold"
    rm -f "$CARE_F"
    run_prompt "care CHARLIE-TOOLS"
    assert_eq "chtools" "$(field 7)" "a scope project is stored as its directory name, the session label (file: $(cat "$CARE_F"))"
    rm -f "$CARE_F"
    run_prompt "care 60"
    assert_eq "60 6" "$(field 6) $(nfields)" "a threshold alone keeps the full scope"
}
run_test "care <projects> <50-90>: scope and threshold are stored" test_scope_and_threshold_tokens

test_caretaker_warning() {
    setup_env
    run_prompt "care" "$(mkproj notes)"
    assert_contains "$OUT" "CARE_ARMED:" "any project may arm (out: $OUT)"
    assert_contains "$OUT" "WARNING" "but a non-caretaker project carries a warning"
    assert_contains "$OUT" "not the ideal context" "saying why"
    rm -f "$CARE_F"
    run_prompt "care" "$(mkproj caretaker)"
    assert_not_contains "$OUT" "WARNING" "a dedicated caretaker project is an intended caretaker (out: $OUT)"
    rm -f "$CARE_F"
    # CFG-1571: the intended list is the install's (CARE_CARETAKERS, settings env); the shipped lib knows only the
    # config repo and a dedicated `caretaker` project, so any other project warns without the env.
    run_prompt "care" "$(mkproj infrastructure)"
    assert_contains "$OUT" "WARNING" "without CARE_CARETAKERS every other project warns — the list is the install's, not the lib's (out: $OUT)"
    assert_contains "$OUT" "intended: cfg-agent-fleet caretaker" "naming the generic default: the config repo and caretaker (out: $OUT)"
    rm -f "$CARE_F"
    OUT=$(payload "care" "$TEST_TMPDIR/notes" | CARE_CARETAKERS="notes" bash "$HOOK" 2>&1)
    assert_not_contains "$OUT" "WARNING" "CARE_CARETAKERS names the intended caretakers (out: $OUT)"
}
run_test "a non-caretaker project arms with a warning" test_caretaker_warning

# CFG-1571: this fleet's intended caretakers (the config repo, a dedicated caretaker project, fleet-auditor and
# infrastructure — session-care.md State 12 as it read before the file shipped) moved out of lib-care-match.sh into
# setup/config/settings.json env.CARE_CARETAKERS, so the shipped lib names no project of this fleet. The value is read
# from the settings file itself: the personal install behaves as before, and the test fails when the env drops a name.
test_personal_caretakers_from_settings_env() {
    setup_env
    local v p
    v=$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1])).get("env", {}).get("CARE_CARETAKERS", ""))' "$REPO_ROOT/setup/config/settings.json")
    echo "    measured: settings.json env.CARE_CARETAKERS=[$v]"
    for p in cfg-agent-fleet caretaker fleet-auditor infrastructure fleet-care; do   # fleet-care: CFG-1589 (the owner: fleet-care owns care)
        [[ " $v " == *" $p "* ]] || { assert_eq "$p among them" "$v" "settings.json names $p as an intended caretaker"; return 1; }
        rm -f "$CARE_F"; OUT=$(payload "care" "$(mkproj "$p")" | CARE_CARETAKERS="$v" bash "$HOOK" 2>&1)
        assert_not_contains "$OUT" "WARNING" "$p arms without a warning under this fleet's env (out: $OUT)" || return 1
    done
    assert_eq "0" "$(grep -c 'fleet-auditor\|infrastructure' "$REPO_ROOT/global/hooks/lib-care-match.sh")" "the shipped lib names none of this fleet's projects"
}
run_test "CFG-1571: this fleet's intended caretakers come from settings.json env.CARE_CARETAKERS; the shipped lib names none" test_personal_caretakers_from_settings_env

test_care_afk_word_gates_on_afk() {
    # the owner 2026-12-20: "care on means the shift starts from now on ... except if user explicitly says that care should
    # only start when afk is started" — the word `afk` after `care` is that explicit order
    setup_env
    run_prompt "care alpha afk"
    assert_contains "$OUT" "CARE_ARMED:" "'care alpha afk' arms (out: $OUT)"
    assert_eq "alpha" "$(field 7)" "afk is no project: the scope stays alpha (file: $(cat "$CARE_F" 2>/dev/null))"
    assert_file_exists "$CARE_DIR/start-at-afk" "it marks the shift to wait for AFK"
    assert_contains "$OUT" "next AFK switch-on" "and says so (out: $OUT)"
    touch "$HOME/.afd-afk"
    run_prompt "care alpha afk"
    assert_contains "$OUT" "AFK is already on: the shift starts at once" "with AFK already on it starts at once (CFG-1078) (out: $OUT)"
    run_prompt "care alpha"
    assert_file_not_exists "$CARE_DIR/start-at-afk" "re-armed without afk: the gate goes"
    assert_file_exists "$HOME/.afd-afk" "arming never touches AFK"
}
run_test "'care … afk' (and only that) makes the shift wait for AFK; a re-arm without it lifts the gate" test_care_afk_word_gates_on_afk

# ── 4: synthetic turns never arm or disarm ───────────────────────────────────────
_synthetic_cases() {   # <word> — sets CASES (prompt|source pairs)
    CASES=("$1|system" "$1|loop_wakeup" "$1|schedule_wakeup" "$1|poll_event"
        $'<agent-message from="a1">\n[Subagent hand-back] '"$1"$'\n</agent-message>|'
        $'<task-notification>\n<summary>'"$1"$'</summary>\n</task-notification>|'
        $'Another Claude session sent a message:\n<cross-session-message from="x">'"$1"$'</cross-session-message>|'
        $'<task-notification>\n<summary>Stop hook feedback</summary>\n=== Telegram message(s) for this project (woke this idle session, CFG-777) ===\n'"$1"$'\nReply via: afd notify all "[x] reply" --channel telegram\n</task-notification>|')
}

test_synthetic_never_arms() {
    setup_env
    local c
    _synthetic_cases "care"
    for c in "${CASES[@]}"; do
        run_prompt "${c%|*}" "$PROJ" "${c##*|}"
        assert_file_not_exists "$CARE_F" "a harness-delivered turn never arms (source '${c##*|}', prompt '${c%|*}')"
        assert_not_contains "$OUT" "CARE_ARMED" "and prints nothing"
    done
    mkdir -p "$HOME/.claude/.session-crons"
    printf '["care"]' > "$HOME/.claude/.session-crons/sess-t.json"
    run_prompt "care"
    assert_file_not_exists "$CARE_F" "a scheduled fire whose prompt is 'care' never arms (out: $OUT)"
}
run_test "4: hand-backs, notifications, peer messages, crons, Telegram idle-wake never arm" test_synthetic_never_arms

test_synthetic_never_disarms() {
    setup_env
    set_state "active 1700000000 1001 cfg-agent-fleet sess-t 75"
    cp "$CARE_F" "$TEST_TMPDIR/before"
    local c
    _synthetic_cases "care off"
    for c in "${CASES[@]}"; do
        run_prompt "${c%|*}" "$PROJ" "${c##*|}"
        assert_success cmp -s "$TEST_TMPDIR/before" "$CARE_F"
        assert_not_contains "$OUT" "CARE_OFF" "a harness-delivered 'care off' ends nothing (source '${c##*|}')"
    done
    mkdir -p "$HOME/.claude/.session-crons"
    printf '["care off"]' > "$HOME/.claude/.session-crons/sess-t.json"
    run_prompt "care off"
    assert_success cmp -s "$TEST_TMPDIR/before" "$CARE_F"
}
run_test "4: synthetic turns never disarm" test_synthetic_never_disarms

# ── 5-8: one caretaker ───────────────────────────────────────────────────────────
test_recare_keeps_epoch_and_state() {
    setup_env
    set_state "armed 1700000000 1001 cfg-agent-fleet sess-old 80 alpha"
    run_prompt "care bravo"
    assert_eq "armed 1700000000 80 bravo" "$(field 1) $(field 2) $(field 6) $(field 7)" "re-'care' keeps epoch, state and threshold; named projects replace the scope (file: $(cat "$CARE_F"))"
    assert_eq "sess-t" "$(field 5)" "the same claude pid with a new session id (after cls) is still the owner"
    assert_contains "$OUT" "CARE_ARMED:" "the armed line is re-emitted (out: $OUT)"
    assert_contains "$OUT" "already the caretaker" "as a re-run"
    set_state "active 1700000000 1001 cfg-agent-fleet sess-t 75 alpha"
    run_prompt "care 85"
    assert_eq "active 1700000000 85" "$(field 1) $(field 2) $(field 6)" "an active shift stays active; a new threshold is taken (file: $(cat "$CARE_F"))"
    assert_contains "$OUT" "CARE_ACTIVE:" "the active line (out: $OUT)"
    assert_contains "$OUT" "CARETAKER_NOTICE" "the sessions need no brief: their hook tells each once (CFG-1638) (out: $OUT)"
    assert_not_contains "$OUT" "brief" "no briefing step is left (out: $OUT)"
}
run_test "5/7: re-'care' by the owner keeps epoch and state; same pid new session id = owner" test_recare_keeps_epoch_and_state

# Review 2026-11-14 (finding 6): the scope is what the latest `care` names — a bare `care` from
# the caretaker widens a narrowed shift back to every session.
test_bare_recare_resets_scope() {
    setup_env
    set_state "active 1700000000 1001 cfg-agent-fleet sess-t 80 alpha bravo"
    run_prompt "care"
    assert_eq "active 1700000000 80 6" "$(field 1) $(field 2) $(field 6) $(nfields)" "a bare 'care' keeps state, epoch and threshold and resets the scope to all sessions (file: $(cat "$CARE_F"))"
    assert_contains "$OUT" "every live session" "the line says so (out: $OUT)"
}
run_test "a bare 'care' from the caretaker resets the scope to every session" test_bare_recare_resets_scope

# Re-review N6: `care <threshold>` alone also widens a scoped shift; the line must say so plainly.
test_threshold_only_says_scope_widened() {
    setup_env
    set_state "active 1700000000 1001 cfg-agent-fleet sess-t 75 alpha"
    run_prompt "care 85"
    assert_eq "85 6" "$(field 6) $(nfields)" "the threshold is taken and the scope is every session (file: $(cat "$CARE_F"))"
    assert_contains "$OUT" "scope widened to every live session" "CARE_ACTIVE says the scope was widened (out: $OUT)"
    run_prompt "care 80"
    assert_not_contains "$OUT" "widened" "an unscoped shift is not 'widened' again (out: $OUT)"
}
run_test "N6: a threshold-only care on a scoped shift says the scope was widened" test_threshold_only_says_scope_widened

test_non_owner_held_byte_identical() {
    setup_env
    set_state "active 1700000000 2002 alpha sess-o 75"
    cp "$CARE_F" "$TEST_TMPDIR/before"
    run_prompt "care"
    assert_success cmp -s "$TEST_TMPDIR/before" "$CARE_F"
    assert_contains "$OUT" "CARE_HELD:" "another live caretaker holds it (out: $OUT)"
    assert_contains "$OUT" "alpha (pid 2002)" "named with its pid"
    assert_contains "$OUT" "care off" "and how to move it"
    assert_file_not_contains "$AFKLOG" "care-armed" "nothing is logged"
}
run_test "6: a non-owner's 'care' while the owner lives is HELD, file byte-identical" test_non_owner_held_byte_identical

test_dead_owner_takeover() {
    setup_env
    set_state "active 1700000000 3003 alpha sess-o 70 bravo"
    mkdir -p "$CARE_DIR"; echo "ctx old" > "$CARE_DIR/seen"
    run_prompt "care"
    assert_eq "armed 1001 cfg-agent-fleet 75" "$(field 1) $(field 3) $(field 4) $(field 6)" "a dead owner is taken over as a fresh arming (file: $(cat "$CARE_F"))"
    assert_neq "1700000000" "$(field 2)" "with a new epoch"
    assert_contains "$OUT" "took over from alpha" "the takeover is named (out: $OUT)"
    assert_file_not_exists "$CARE_DIR/seen" "the old watch state is cleared"
    assert_file_contains "$AFKLOG" "care-armed by=hook project=cfg-agent-fleet" "and logged"
    mkdir -p "$CARE_PROC/4004"; echo sleep > "$CARE_PROC/4004/comm"
    set_state "armed 1700000000 4004 alpha sess-o 75"
    run_prompt "care"
    assert_eq "armed 1001" "$(field 1) $(field 3)" "an owner pid now held by a process that is not claude (pid reuse) counts as gone (out: $OUT)"
    # Claude Code's ugrep helpers run as comm claude.exe with argv0 ugrep: argv0 decides (finding 10).
    mkdir -p "$CARE_PROC/4005"; echo claude.exe > "$CARE_PROC/4005/comm"; printf 'ugrep\0-r\0' > "$CARE_PROC/4005/cmdline"
    set_state "armed 1700000000 4005 alpha sess-o 75"
    run_prompt "care"
    assert_eq "armed 1001" "$(field 1) $(field 3)" "an owner pid held by a ugrep helper (comm claude.exe, argv0 ugrep) counts as gone (out: $OUT)"
    mkdir -p "$CARE_PROC/4006"; echo claude.exe > "$CARE_PROC/4006/comm"; printf '/x/bin/claude.exe\0' > "$CARE_PROC/4006/cmdline"
    set_state "armed 1700000000 4006 alpha sess-o 75"
    run_prompt "care"
    assert_contains "$OUT" "CARE_HELD" "an owner whose argv0 is claude.exe is alive (out: $OUT)"
}
run_test "a dead (or reused) owner pid is taken over as a fresh arming" test_dead_owner_takeover

# ── 9-11: care off, and AFK independence ─────────────────────────────────────────
test_care_off_any_state_any_session() {
    setup_env
    printf 'stamp\n' > "$HOME/.afd-afk"
    cp "$HOME/.afd-afk" "$TEST_TMPDIR/afk-before"
    set_state "armed 1700000000 2002 alpha sess-o 75"
    mkdir -p "$CARE_DIR"; echo "1 120" > "$CARE_DIR/beat"
    run_prompt "Care off!"
    assert_file_not_exists "$CARE_F" "'care off' in another session ends it (out: $OUT)"
    assert_contains "$OUT" "CARE_OFF:" "the model is told"
    assert_contains "$OUT" "was armed" "with the state it had"
    assert_contains "$OUT" "alpha" "and the caretaker"
    assert_success cmp -s "$TEST_TMPDIR/afk-before" "$HOME/.afd-afk"
    assert_file_not_exists "$CARE_DIR/beat" "the watch state is cleared"
    assert_file_contains "$AFKLOG" "care-off by=hook project=alpha was=armed from=cfg-agent-fleet" "logged"
    set_state "active 1700000000 1001 cfg-agent-fleet sess-t 75"
    run_prompt "care off"
    assert_file_not_exists "$CARE_F" "an active shift ends too"
    assert_contains "$OUT" "§Stop" "the caretaker itself is told to run §Stop (out: $OUT)"
    assert_success cmp -s "$TEST_TMPDIR/afk-before" "$HOME/.afd-afk"
    rm -rf "$CARE_DIR"
    run_prompt "care off"
    assert_contains "$OUT" "was not on" "with nothing armed it says so (out: $OUT)"
    assert_eq "" "$(ls -A "$CARE_DIR" 2>/dev/null)" "and creates nothing"
}
run_test "8: 'care off' ends any state from any session and never touches AFK" test_care_off_any_state_any_session

# Finding 12: a `care off` typed elsewhere (or from Telegram) while the caretaker's watch is not
# running would never reach the caretaker; a one-shot tombstone makes its next turn say CARE_OFF.
test_care_off_tombstone_reaches_former_owner() {
    setup_env
    set_state "active 1700000000 2002 alpha sess-o 75"
    run_prompt "care off"
    assert_file_exists "$HOME/.afd-care.off.2002" "ending another session's caretaking leaves a tombstone for it"
    run_prompt "status?"
    assert_not_contains "$OUT" "CARE_OFF" "a session that was not the caretaker does not consume it (out: $OUT)"
    OUT=$(payload "status?" "$PROJ" "" sess-o | CARE_CLAUDE_PID=2002 bash "$HOOK" 2>&1)
    assert_contains "$OUT" "CARE_OFF:" "the former caretaker's next turn reports it (out: $OUT)"
    assert_contains "$OUT" "§Stop" "with §Stop"
    assert_contains "$OUT" "hook" "and who ended it"
    assert_file_not_exists "$HOME/.afd-care.off.2002" "once"
    OUT=$(payload "status?" "$PROJ" "" sess-o | CARE_CLAUDE_PID=2002 bash "$HOOK" 2>&1)
    assert_not_contains "$OUT" "CARE_OFF" "and never again (out: $OUT)"
    set_state "active 1700000000 1001 cfg-agent-fleet sess-t 75"
    run_prompt "care off"
    assert_file_not_exists "$HOME/.afd-care.off.1001" "the caretaker ending its own shift needs no tombstone: it was told in the same turn"
}
run_test "a care off elsewhere leaves a one-shot CARE_OFF for the former caretaker's next turn" test_care_off_tombstone_reaches_former_owner

# Re-review N1: the handover sequence of §Failures (`care off` here, then `care` here) must not
# erase the former caretaker's tombstone; only that caretaker's own arming may drop it. Tombstones
# are per former caretaker, so a later shift's tombstone cannot overwrite an unread one either.
test_arming_keeps_other_caretakers_tombstone() {
    setup_env
    set_state "active 1700000000 2002 alpha sess-o 75"
    run_prompt "care off"
    run_prompt "care"
    assert_eq "armed 1001" "$(field 1) $(field 3)" "this session took over caretaking (out: $OUT)"
    assert_file_exists "$HOME/.afd-care.off.2002" "the former caretaker's tombstone survives another session's arming"
    mkdir -p "$CARE_PROC/3003"
    OUT=$(payload "care off" "$PROJ" "" sess-3 | CARE_CLAUDE_PID=3003 bash "$HOOK" 2>&1)
    assert_file_exists "$HOME/.afd-care.off.1001" "ending this shift from a third session leaves one for this caretaker"
    assert_file_exists "$HOME/.afd-care.off.2002" "without overwriting the earlier unread one"
    OUT=$(payload "care" "$PROJ" "" sess-o | CARE_CLAUDE_PID=2002 bash "$HOOK" 2>&1)
    assert_file_not_exists "$HOME/.afd-care.off.2002" "the former caretaker's own arming drops its tombstone (out: $OUT)"
    assert_file_exists "$HOME/.afd-care.off.1001" "and only its own"
}
run_test "N1: an arming drops only its own tombstone, never another caretaker's" test_arming_keeps_other_caretakers_tombstone

# Re-review N2: afd-idle-wake.sh and afd-relay.sh route Telegram messages with their output discarded,
# under the caretaker's own claude pid. A `care off` taken there must still reach the caretaker.
test_telegram_off_in_owners_background_hook() {
    setup_env
    set_state "active 1700000000 1001 cfg-agent-fleet sess-t 75"
    printf '%s\n' '{"id":90,"message":"care off","timestamp":"t","persona":"Bot"}' > "$HOME/pending.jsonl"
    bash -c 'source "$1"; afd_route_messages cfg-agent-fleet >/dev/null 2>&1' _ "$REPO_ROOT/global/hooks/lib-afd-msg.sh"
    assert_file_not_exists "$CARE_F" "the background hook ended caretaking"
    assert_file_exists "$HOME/.afd-care.off.1001" "a Telegram care off always leaves the caretaker a tombstone, even when its own hook took it"
    run_prompt "status?"
    assert_contains "$OUT" "CARE_OFF:" "the caretaker's next turn reports it (out: $OUT)"
    assert_contains "$OUT" "telegram" "as ended from Telegram"
}
run_test "N2: a Telegram care off taken by the caretaker's own background hook still reaches it" test_telegram_off_in_owners_background_hook

# Re-review N5: a care file that cannot be written or removed is a FAILED line, never a success.
test_unwritable_state_reports_failed() {
    setup_env
    local ro="$TEST_TMPDIR/ro"
    mkdir -p "$ro"; export CARE_FILE="$ro/care"
    printf 'active 1700000000 1001 cfg-agent-fleet sess-t 75 alpha\n' > "$CARE_FILE"
    cp "$CARE_FILE" "$TEST_TMPDIR/before"
    chmod 555 "$ro"
    run_prompt "care 85"
    assert_contains "$OUT" "FAILED" "a re-arm that cannot write the care file says FAILED (out: $OUT)"
    assert_not_contains "$OUT" "CARE_ACTIVE:" "and does not claim the shift changed"
    run_prompt "care off"
    assert_contains "$OUT" "CARE_OFF: FAILED" "a care off that cannot remove the care file says FAILED (out: $OUT)"
    chmod 755 "$ro"
    assert_success cmp -s "$TEST_TMPDIR/before" "$CARE_FILE"
    assert_file_not_contains "$AFKLOG" "care-off" "and logs no transition"
    unset CARE_FILE
}
run_test "N5: an unwritable care file gives FAILED lines and changes nothing" test_unwritable_state_reports_failed

# Finding 4: care state never changes without the lock; a busy lock is a visible failure.
test_lock_busy_changes_nothing() {
    setup_env
    local watch_env=(CARE_CC_DIR="$TEST_TMPDIR/cc" CARE_SIDECAR_DIR="$TEST_TMPDIR/sc" CARE_STATUS_FILE="$TEST_TMPDIR/none/status.json" CARE_ONCE=1 CARE_TEST_HOLD=6)
    mkdir -p "$TEST_TMPDIR/cc/sessions" "$TEST_TMPDIR/sc"
    set_state "armed $(now) 1001 cfg-agent-fleet sess-t 75"
    touch "$HOME/.afd-afk"
    env "${watch_env[@]}" bash "$REPO_ROOT/setup/scripts/care-watch.sh" > "$TEST_TMPDIR/watch.out" 2>&1 &
    local wpid=$! i
    for i in $(seq 1 50); do flock -n "$CARE_DIR/lock" true 2>/dev/null || break; sleep 0.1; done
    cp "$CARE_F" "$TEST_TMPDIR/before"
    OUT=$(payload "care off" | CARE_LOCK_WAIT=1 bash "$HOOK" 2>&1)
    assert_contains "$OUT" "CARE_OFF: FAILED" "a care off that cannot take the lock says so (out: $OUT)"
    assert_contains "$OUT" "type care off again" "and what to do"
    assert_success cmp -s "$TEST_TMPDIR/before" "$CARE_F"
    OUT=$(payload "care 80" | CARE_LOCK_WAIT=1 bash "$HOOK" 2>&1)
    assert_contains "$OUT" "CARE_ARMED: FAILED" "a care that cannot take the lock says so (out: $OUT)"
    assert_success cmp -s "$TEST_TMPDIR/before" "$CARE_F"
    wait "$wpid" || true
    assert_eq "CARE_START" "$(head -n 1 "$TEST_TMPDIR/watch.out")" "the watch that held the lock finished its own start (out: $(cat "$TEST_TMPDIR/watch.out"))"
    assert_contains "$(sed -n 2p "$TEST_TMPDIR/watch.out")" "CARE_MODE save+warm (default: no mode was ever set)" "and said the work mode after it (CFG-1761)"
    rm -f "$CARE_F"
    OUT=$(payload "care" | CARE_FLOCK=/nonexistent/flock bash "$HOOK" 2>&1)
    assert_contains "$OUT" "CARE_ARMED: FAILED" "without flock nothing is armed (out: $OUT)"
    assert_file_not_exists "$CARE_F" "and no file is written"
}
run_test "a busy care lock (or no flock) changes nothing and says FAILED" test_lock_busy_changes_nothing

test_afk_off_leaves_care_identical() {
    setup_env
    set_state "active 1700000000 1001 cfg-agent-fleet sess-t 75"
    cp "$CARE_F" "$TEST_TMPDIR/before"
    touch "$HOME/.afd-afk"
    run_prompt "afk off"
    assert_file_not_exists "$HOME/.afd-afk" "'afk off' still ends AFK (out: $OUT)"
    assert_success cmp -s "$TEST_TMPDIR/before" "$CARE_F"
    printf '%s\n' '{"id":60,"message":"afk on","timestamp":"t","persona":"Bot"}' > "$HOME/pending.jsonl"
    run_prompt "hi"
    assert_file_exists "$HOME/.afd-afk" "a Telegram 'afk on' switches AFK on"
    assert_success cmp -s "$TEST_TMPDIR/before" "$CARE_F"
    printf '%s\n' '{"id":61,"message":"afk off","timestamp":"t","persona":"Bot"}' > "$HOME/pending.jsonl"
    run_prompt "hi"
    assert_success cmp -s "$TEST_TMPDIR/before" "$CARE_F"
}
run_test "9: 'afk off' / 'afk on' (console or Telegram) leave the care file byte-identical" test_afk_off_leaves_care_identical

# ── 21: Telegram-only care off ───────────────────────────────────────────────────
test_telegram_care_off() {
    setup_env
    set_state "active 1700000000 2002 alpha sess-o 75"
    touch "$HOME/.afd-afk"
    printf '%s\n' '{"id":70,"message":"@cfg Care off.","timestamp":"t","persona":"Bot"}' > "$HOME/pending.jsonl"
    run_prompt "hi"
    assert_file_not_exists "$CARE_F" "a Telegram-only 'care off' ends caretaking (out: $OUT)"
    assert_file_exists "$HOME/.afd-afk" "and leaves AFK on"
    assert_contains "$OUT" "CARE_OFF" "the consuming session is told (out: $OUT)"
    assert_contains "$OUT" 'afd notify all "[cfg-agent-fleet] care is off" --channel telegram' "and confirms on Telegram"
    assert_not_contains "$OUT" "=== Telegram" "the switch is not delivered as a message"
    assert_file_contains "$AFKLOG" "care-off by=telegram project=alpha was=active" "logged as from Telegram"
    printf '%s\n' '{"id":71,"message":"care","timestamp":"t","persona":"Bot"}' > "$HOME/pending.jsonl"
    run_prompt "hi"
    assert_file_not_exists "$CARE_F" "a Telegram 'care' never arms (out: $OUT)"
    assert_contains "$OUT" "=== Telegram" "it is an ordinary message"
    assert_file_exists "$HOME/.afd-care.off.2002" "the caretaker (another session) gets a tombstone"
    printf '%s\n' '{"id":72,"message":"care off","timestamp":"t","persona":"Bot"}' > "$HOME/pending.jsonl"
    run_prompt "hi"
    assert_contains "$OUT" "was not on" "a Telegram care off with nothing armed says it was not on (out: $OUT)"
    assert_contains "$OUT" 'care was not on' "and the confirmation says so too"
    set_state "active 1700000000 1001 cfg-agent-fleet sess-t 75"
    printf '%s\n' '{"id":73,"message":"care off","timestamp":"t","persona":"Bot"}' > "$HOME/pending.jsonl"
    run_prompt "hi"
    assert_contains "$OUT" "You were the caretaker" "the caretaker consuming its own Telegram care off is told to stop (out: $OUT)"
}
run_test "21: a Telegram-only 'care off' ends caretaking; a Telegram 'care' is a message" test_telegram_care_off

# ── safety net: the caretaker's stale watch ──────────────────────────────────────
test_stale_watch_reminder() {
    setup_env
    run_prompt "care"
    assert_not_contains "$OUT" "CARE_WATCH_STALE" "no reminder on the arming turn itself (out: $OUT)"
    run_prompt "status?"
    assert_contains "$OUT" "CARE_WATCH_STALE:" "the owner is reminded while no watch beats (out: $OUT)"
    assert_contains "$OUT" "type care off to stop" "with how to stop caretaking instead"
    mkdir -p "$CARE_DIR"; echo "$(now) 120" > "$CARE_DIR/beat"
    run_prompt "status?"
    assert_not_contains "$OUT" "CARE_WATCH_STALE" "a fresh heartbeat is quiet (out: $OUT)"
    echo "$(( $(now) - 400 )) 120" > "$CARE_DIR/beat"
    run_prompt "status?"
    assert_contains "$OUT" "CARE_WATCH_STALE:" "a beat older than 3 polls is stale (out: $OUT)"
    run_prompt $'<task-notification>\n<summary>Monitor timed out</summary>\n</task-notification>'
    assert_contains "$OUT" "CARE_WATCH_STALE:" "synthetic turns carry the reminder too (out: $OUT)"
    OUT=$(payload "status?" | CARE_CLAUDE_PID=2002 bash "$HOOK" 2>&1)
    assert_not_contains "$OUT" "CARE_WATCH_STALE" "only the caretaker is reminded (out: $OUT)"
}
run_test "the caretaker is told CARE_WATCH_STALE when the heartbeat is missing or old" test_stale_watch_reminder

# Finding 5: the beat carries the watch's pid, so a watch the Monitor killed is reported at once,
# not three polls later.
test_stale_when_watch_pid_gone() {
    setup_env
    set_state "active 1700000000 1001 cfg-agent-fleet sess-t 75"
    mkdir -p "$CARE_DIR" "$CARE_PROC/4242" "$CARE_PROC/4243"
    printf 'bash\0/x/setup/scripts/care-watch.sh\0' > "$CARE_PROC/4242/cmdline"
    printf 'sleep\0300\0' > "$CARE_PROC/4243/cmdline"
    echo "$(now) 120 4242" > "$CARE_DIR/beat"
    run_prompt "status?"
    assert_not_contains "$OUT" "CARE_WATCH_STALE" "a fresh beat from a running watch is quiet (out: $OUT)"
    echo "$(now) 120 4241" > "$CARE_DIR/beat"
    run_prompt "status?"
    assert_contains "$OUT" "CARE_WATCH_STALE:" "a fresh beat whose watch pid is gone is stale at once (out: $OUT)"
    assert_contains "$OUT" "4241" "naming the pid"
    echo "$(now) 120 4243" > "$CARE_DIR/beat"
    run_prompt "status?"
    assert_contains "$OUT" "CARE_WATCH_STALE:" "a pid reused by something that is not the watch counts as gone (out: $OUT)"
}
run_test "CARE_WATCH_STALE at once when the beat's watch pid is gone" test_stale_when_watch_pid_gone

# Case 20: the exact prompt Claude Code 2.1.280 delivered when a Monitor's stream ended (captured
# 2026-11-14; transcript: origin.kind=task-notification, promptSource=system, no `source` field,
# and UserPromptSubmit fired on it). That turn must carry exactly one stale reminder.
test_monitor_expiry_turn_reports_stale() {
    setup_env
    local prompt json n
    prompt=$(cat "$REPO_ROOT/setup/tests/fixtures/care-monitor-expiry-prompt.txt")
    assert_contains "$prompt" "stream ended</summary>" "the fixture is the captured Monitor stream-ended notification"
    set_state "active 1700000000 1001 cfg-agent-fleet sess-t 75"
    mkdir -p "$CARE_DIR"; echo "$(now) 120 4241" > "$CARE_DIR/beat"
    json=$(python3 -c 'import json, sys; print(json.dumps({"session_id": "sess-t", "prompt": sys.argv[1], "cwd": sys.argv[2]}))' "$prompt" "$PROJ")
    OUT=$(printf '%s' "$json" | bash "$HOOK" 2>&1)
    n=$(grep -c '^CARE_WATCH_STALE:' <<< "$OUT" || true)
    assert_eq "1" "$n" "the Monitor-expiry turn carries exactly one CARE_WATCH_STALE (out: $OUT)"
    assert_eq "1" "$(grep -c . <<< "$OUT" || true)" "and nothing else"
    assert_eq "active" "$(field 1)" "a synthetic turn changes no care state"
}
run_test "20: the captured Monitor stream-ended turn reports CARE_WATCH_STALE once" test_monitor_expiry_turn_reports_stale

# ── 22-23: fast path and partial deploy ──────────────────────────────────────────
_python_shim() {   # PATH prefix whose python3 logs each call to $PYLOG, then runs the real one
    local real; real=$(command -v python3)
    mkdir -p "$TEST_TMPDIR/shim"
    printf '#!/usr/bin/env bash\necho call >> "$PYLOG"\nexec %q "$@"\n' "$real" > "$TEST_TMPDIR/shim/python3"
    chmod +x "$TEST_TMPDIR/shim/python3"
    export PYLOG="$TEST_TMPDIR/python.log"
    SHIM="$TEST_TMPDIR/shim"
}
_hooks_copy() {    # <dir> [with-care] — the hook and its libs, with or without lib-care.sh
    local d="$1" f
    mkdir -p "$d"
    for f in afk-deactivate.sh lib-afd-msg.sh lib-afd-msg-modes.sh lib-afd-msg-reroute.sh lib-afd-msg-wake.sh lib-afd-pool.sh lib-hook-stdin.sh lib-detect-repo.sh lib-portable.sh; do
        cp "$REPO_ROOT/global/hooks/$f" "$d/"
    done
    [[ "${2:-}" == with-care ]] && cp "$LIB" "$d/"
    return 0
}

test_fast_path_spawns_no_python() {
    setup_env
    _python_shim
    PATH="$SHIM:$PATH" bash -c 'source "$1"; care_on_prompt "what is the status" cfg-agent-fleet sess-t true; care_on_prompt "careful" cfg-agent-fleet sess-t true' _ "$LIB"
    assert_file_not_exists "$PYLOG" "no care file and no care command: the care step spawns no python"
    local with without
    _hooks_copy "$TEST_TMPDIR/with" with-care; _hooks_copy "$TEST_TMPDIR/without"
    rm -f "$PYLOG"; payload "hi" > "$TEST_TMPDIR/p.json"
    PATH="$SHIM:$PATH" bash "$TEST_TMPDIR/with/afk-deactivate.sh" < "$TEST_TMPDIR/p.json" >/dev/null 2>&1
    with=$(wc -l < "$PYLOG" 2>/dev/null || echo 0)
    rm -f "$PYLOG"
    PATH="$SHIM:$PATH" bash "$TEST_TMPDIR/without/afk-deactivate.sh" < "$TEST_TMPDIR/p.json" >/dev/null 2>&1
    without=$(wc -l < "$PYLOG" 2>/dev/null || echo 0)
    assert_eq "$without" "$with" "the whole hook spawns as many pythons with lib-care.sh as without it (with $with, without $without)"
}
run_test "22: the fast path spawns no python" test_fast_path_spawns_no_python

test_partial_deploy_without_lib() {
    setup_env
    _hooks_copy "$TEST_TMPDIR/partial"
    HOOK_UNDER_TEST="$TEST_TMPDIR/partial/afk-deactivate.sh"
    touch "$HOME/.afd-afk"
    run_prompt "afk off"
    assert_eq "0" "$RC" "the hook exits 0 without lib-care.sh (out: $OUT)"
    assert_file_not_exists "$HOME/.afd-afk" "a typed 'afk off' still ends AFK"
    assert_contains "$OUT" "AFK mode deactivated" "and says so"
    run_prompt "care"
    assert_eq "0" "$RC" "a typed 'care' does not break the hook (out: $OUT)"
    assert_file_not_exists "$CARE_F" "and arms nothing"
    assert_not_contains "$OUT" "CARE_" "and prints no care line"
    printf '%s\n' '{"id":80,"message":"care off","timestamp":"t","persona":"Bot"}' > "$HOME/pending.jsonl"
    run_prompt "hi"
    assert_contains "$OUT" "care off" "a Telegram 'care off' is delivered as a message when it cannot be acted on (out: $OUT)"
    HOOK_UNDER_TEST=""
}
run_test "23: a partial deploy without lib-care.sh still ends AFK and routes Telegram" test_partial_deploy_without_lib

# CFG-1498 (the owner 2026-12-13, Telegram #2834 "do not park decisions without dnd", #2841 "I am afk not dead, ask your
# questions"; Q-1498-RULE): the care texts sessions read must never forbid questions under AFK again — commit bcc768e2
# left AFK in such a prohibition and every watched session parked its decisions while the user waited on Telegram
test_afk_never_suppresses_questions() {
    local sc="$REPO_ROOT/global/knowledge/session-care.md" hits
    hits=$(grep -niE '(no|never|not)[^.]{0,40}AskUserQuestion[^.]{0,60}AFK|AFK[^.]{0,60}(no|never|not)[^.]{0,20}AskUserQuestion' "$sc" || true)
    assert_eq "" "$hits" "session-care.md pairs no AskUserQuestion prohibition with AFK (only DND parks)"
    assert_contains "$(cat "$sc")" "only DND parks them" "item 17 says AFK asks, only DND parks"
}
run_test "24: the care texts never suppress questions under AFK (CFG-1498)" test_afk_never_suppresses_questions

# ── CFG-1638: the one-line notice each cared session gets, once per session id and shift ──────────────────────────
# The owner 2026-12-21: "If caretaking start would just inject the info that an early restart can be requested somehow
# that would restore the only thing you called lost. Also it would be better if sessions know that they have a
# caretaker that can help them communicate with other remote sessions, restarts, machine boots and whatever caretaking
# offers now or will offer in the future. Keep it tiny." The caretaker briefs nobody: the prompt hook of a session an
# active shift covers prints CARETAKER_NOTICE once (marker ~/.afd-care.d/noticed/<sid>, gone with the next arming).
test_notice_once_per_session_and_shift() {
    setup_env
    printf 'claude\0--hotswap\0' > "$CARE_PROC/2002/cmdline"
    set_state "active $(now) 2002 coord sess-c 80 cfg-agent-fleet alpha"
    run_prompt "go on"
    assert_eq "1" "$(grep -c 'CARETAKER_NOTICE' <<< "$OUT")" "the first turn under the shift gets one CARETAKER_NOTICE line (out: $OUT)"
    assert_contains "$OUT" "CARETAKER_NOTICE: caretaking is on (coord)" "naming the caretaker project (out: $OUT)"
    assert_contains "$OUT" "80 %" "and the threshold (out: $OUT)"
    assert_contains "$OUT" "idle 15 min" "and the default idle wait, 15 min (the owner's choice) (out: $OUT)"
    assert_contains "$OUT" "afx care ask restart" "and how to ask for an early restart (out: $OUT)"
    assert_contains "$OUT" 'afx care ask "<what you need>"' "and for anything else caretaking offers (out: $OUT)"
    assert_contains "$OUT" "another session or machine" "naming what that is (out: $OUT)"
    assert_not_contains "$OUT" "RESTART" "no RESTART protocol, no caretaker address (out: $OUT)"
    assert_not_contains "$OUT" "SendMessage" "nothing to send (out: $OUT)"
    assert_eq "1" "$(( ${#OUT} < 520 ))" "tiny: under 520 characters (${#OUT}: $OUT)"
    assert_file_exists "$CARE_DIR/noticed/sess-t" "the marker, per session id, in the care state dir"
    run_prompt "next"
    assert_not_contains "$OUT" "CARETAKER_NOTICE" "the next turn gets nothing (out: $OUT)"
    run_prompt "hello" "$PROJ" "" sess-u
    assert_contains "$OUT" "CARETAKER_NOTICE" "a new session id (after its cls) is told again (out: $OUT)"
    bash -c 'source "$1"; care_paths; care_clear_dir' _ "$LIB"   # a new arming clears the care state dir
    run_prompt "hello"
    assert_contains "$OUT" "CARETAKER_NOTICE" "a new shift tells it again (out: $OUT)"
    assert_eq "active $(field 2) 2002 coord sess-c 80 cfg-agent-fleet alpha" "$(cat "$CARE_F")" "the care file is untouched"
}
run_test "25 (CFG-1638): CARETAKER_NOTICE once per session id and shift — caretaker, threshold, afx care ask; tiny" test_notice_once_per_session_and_shift

test_notice_not_for_owner_armed_unscoped_or_dead() {
    setup_env
    printf 'claude\0--hotswap\0' > "$CARE_PROC/2002/cmdline"
    set_state "armed $(now) 2002 coord sess-c 80"
    run_prompt "go on"
    assert_not_contains "$OUT" "CARETAKER_NOTICE" "armed only — the shift has not started (out: $OUT)"
    set_state "active $(now) 2002 coord sess-c 80 alpha bravo"
    run_prompt "go on"
    assert_not_contains "$OUT" "CARETAKER_NOTICE" "a scope that leaves this session out (out: $OUT)"
    set_state "active $(now) 1001 cfg-agent-fleet sess-old 80"
    run_prompt "go on"
    assert_not_contains "$OUT" "CARETAKER_NOTICE" "the caretaker itself, by its claude pid, whatever its session id (out: $OUT)"
    set_state "active $(now) 3003 coord sess-c 80"
    run_prompt "go on"
    assert_not_contains "$OUT" "CARETAKER_NOTICE" "a caretaker whose pid is gone cares for nobody (out: $OUT)"
    assert_file_not_exists "$CARE_DIR/noticed" "no marker was written for any of these"
    rm -f "$CARE_F"
    run_prompt "go on"
    assert_not_contains "$OUT" "CARE_" "no care file: nothing (out: $OUT)"
}
run_test "25b (CFG-1638): no CARETAKER_NOTICE while armed, outside the scope, for the caretaker, or for a dead caretaker" test_notice_not_for_owner_armed_unscoped_or_dead

suite_summary
