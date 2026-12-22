#!/usr/bin/env bash
# Tests for the CFG-1663 game gate in global/hooks/afd-ask.sh (lib-ask-game.sh): while X4 / VR / Star Citizen runs, an
# AskUserQuestion carrying more than one question is refused with exit 2 and "ask them one per AskUserQuestion call", so
# the voice assistant (who reads only one-question dialogs) can relay each one by voice. the owner 2026-12-21 23:49 via the voice assistant: "during X4 gaming,
# I don't want sessions to combine several questions into one. then ask only one question at a time so that I can answer it
# via you"; 2026-12-22 Q-1663-SCOPE "Only during X4/VR". The game is seen by localva's fresh flag file
# (~/.local/state/localva/game-mode, an epoch, fresh ASK_GAME_FRESH s), else by remote-session-game-lib.sh's game_probe
# (the RS_GAME_PROBE seam here — no PowerShell), else by its last working check within RS_GAME_RECENT s. Any doubt fails
# OPEN (the question goes through): a false block costs a re-ask, a false pass only what is there today.
source "$(dirname "$0")/test-helpers.sh"

HOOK="$REPO_ROOT/global/hooks/afd-ask.sh"

suite_header "afd-ask.sh game gate (one question per call while a game runs — CFG-1663)"

setup_env() {
    export HOME="$TEST_TMPDIR/home"
    mkdir -p "$HOME/.local/state/localva"
    unset AFD_ASK_HOLD RS_GAMES RS_GAME_RECENT ASK_GAME_FRESH
    export ASK_GAME_LIB="$REPO_ROOT/setup/scripts/remote-session-game-lib.sh"
    export RS_GAME_PROBE="$HOME/probe"
    # the mock probe: logs each call, prints $HOME/probe.out, exits $HOME/probe.rc (default 0)
    cat > "$HOME/probe" << 'EOF'
#!/usr/bin/env bash
echo "$*" >> "$HOME/probe.calls"
cat "$HOME/probe.out" 2>/dev/null
exit "$(cat "$HOME/probe.rc" 2>/dev/null || echo 0)"
EOF
    chmod +x "$HOME/probe"
}

# payload <n> — a PreToolUse AskUserQuestion payload with <n> questions
payload() {
    python3 - "$1" << 'PY'
import json, sys
n = int(sys.argv[1])
qs = [{"question": f"Q-T-{i}: which way?", "header": f"Q-T-{i}", "multiSelect": False,
       "options": [{"label": "A", "description": "a"}, {"label": "B", "description": "b"}]} for i in range(1, n + 1)]
print(json.dumps({"session_id": "s1", "tool_use_id": "t1", "cwd": "/tmp", "hook_event_name": "PreToolUse",
                  "tool_name": "AskUserQuestion", "tool_input": {"questions": qs}}))
PY
}

# ask <n> — run the hook on an <n>-question payload; RC, ERR
ask() {
    RC=0; ERR=$(payload "$1" | bash "$HOOK" 2>&1 >/dev/null) || RC=$?
}

test_two_questions_while_x4_runs_are_refused() {
    setup_env; echo "X4" > "$HOME/probe.out"
    ask 2
    assert_eq 2 "$RC" "exit 2 refuses the call"
    assert_contains "$ERR" "one per AskUserQuestion call" "tells the session how to ask"
    assert_contains "$ERR" "X4.exe" "names the game it saw"
    assert_contains "$ERR" "2 questions" "says how many it carried"
}
run_test "1: two questions while X4 runs are refused with exit 2" test_two_questions_while_x4_runs_are_refused

test_two_questions_without_a_game_pass() {
    setup_env; : > "$HOME/probe.out"
    ask 2
    assert_eq 0 "$RC" "no game: the question goes through"
    assert_eq "" "$ERR" "and nothing is said"
}
run_test "2: two questions with no game running go through" test_two_questions_without_a_game_pass

test_one_question_never_probes() {
    setup_env; echo "X4" > "$HOME/probe.out"
    ask 1
    assert_eq 0 "$RC" "one question always goes through"
    assert_file_not_exists "$HOME/probe.calls" "and costs no game check"
}
run_test "3: a single question goes through without a game check" test_one_question_never_probes

test_fresh_localva_flag_refuses_without_probing() {
    setup_env; echo "X4" > "$HOME/probe.out"; date +%s > "$HOME/.local/state/localva/game-mode"
    ask 3
    assert_eq 2 "$RC" "a fresh localva game flag refuses"
    assert_contains "$ERR" "3 questions" "says how many"
    assert_file_not_exists "$HOME/probe.calls" "the flag spares the PowerShell check"
}
run_test "4: a fresh localva game flag refuses without probing" test_fresh_localva_flag_refuses_without_probing

test_stale_localva_flag_falls_back_to_probe() {
    setup_env; : > "$HOME/probe.out"; echo $(( $(date +%s) - 600 )) > "$HOME/.local/state/localva/game-mode"
    ask 2
    assert_eq 0 "$RC" "a stale flag is ignored and the probe saw no game"
    assert_file_exists "$HOME/probe.calls" "the probe ran"
}
run_test "5: a stale localva flag falls back to the probe" test_stale_localva_flag_falls_back_to_probe

test_failed_probe_with_recent_game_refuses() {
    setup_env; echo 1 > "$HOME/probe.rc"
    mkdir -p "$HOME/.local/state/remote-session"
    echo "$(( $(date +%s) - 60 )) vrserver.exe" > "$HOME/.local/state/remote-session/game-check"
    ask 2
    assert_eq 2 "$RC" "the last working check, 1 min ago, saw SteamVR"
    assert_contains "$ERR" "vrserver.exe" "names it"
}
run_test "6: a failed probe refuses when the last working check saw a game" test_failed_probe_with_recent_game_refuses

test_failed_probe_without_history_passes() {
    setup_env; echo 1 > "$HOME/probe.rc"
    ask 2
    assert_eq 0 "$RC" "a failed check with nothing recent fails open"
}
run_test "7: a failed probe with no recent game fails open" test_failed_probe_without_history_passes

test_missing_game_lib_passes() {
    setup_env; echo "X4" > "$HOME/probe.out"; export ASK_GAME_LIB="$HOME/nowhere.sh"
    ask 2
    assert_eq 0 "$RC" "without the game lib nothing is checked"
}
run_test "8: no game lib → no check, the question goes through" test_missing_game_lib_passes

test_dnd_still_parks_first() {
    setup_env; echo "X4" > "$HOME/probe.out"; touch "$HOME/.afd-dnd"
    ask 2
    assert_eq 2 "$RC" "DND blocks"
    assert_contains "$ERR" "DND" "with the DND text, not the game text"
    assert_file_not_exists "$HOME/probe.calls" "and no game check runs under DND"
}
run_test "9: DND parks before the game gate" test_dnd_still_parks_first

suite_summary
