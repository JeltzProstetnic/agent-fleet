#!/usr/bin/env bash
# Tests for global/hooks/lib-care-mode.sh + `care.sh mode` (CFG-1761, the owner 2026-12-25: "caretakers must try to keep
# sessions busy with unattended work from backlog if ordered to burn tokens, just as it has to keep the gpus warm if
# ordered to make good use of compute … for all combinations … a better recipe than just letting everything idle";
# Q-CFG-1761 "Use these recipes"). The work mode is two axes, tokens burn|save and compute warm|cold, kept in its own file
# beside ~/.afd-care (never in the care state dir, which every arming wipes), so a fresh shift defaults to the last mode
# set and, with none ever set, to save+warm — said so. `afx care mode [<burn|save>] [<warm|cold>]` sets or reads it; the
# user's words in a typed line ('burn tokens', 'save tokens', 'keep the GPUs warm', 'free the GPUs') set it through the
# real afk-deactivate.sh; harness-delivered turns never do; CARE_ARMED and `care.sh status` name the mode.
# Every case runs in a temp HOME with every CARE_* path, a fixture /proc, a fixed claude pid and a fixture registry: the
# real ~/.afd-care, ~/.afd-care.mode, ~/.afd-care.d, afk.log and afd server are never read or written.
source "$(dirname "$0")/test-helpers.sh"

CMD="$REPO_ROOT/setup/scripts/care.sh"
HOOK="$REPO_ROOT/global/hooks/afk-deactivate.sh"
REPO_LIB="$REPO_ROOT/global/hooks/lib-care.sh"
MODE_LIB="$REPO_ROOT/global/hooks/lib-care-mode.sh"

suite_header "lib-care-mode.sh + care.sh mode — the caretaker's work mode, tokens × compute (CFG-1761)"

R_BW="every idle session gets backlog work, parallel builders allowed, GPU queues kept full"
R_BC="builders yes, no GPU jobs started"
R_SW="no new agents, sessions do only due items, GPU batch jobs (renders, training) kept running"
R_SC="only due items and the user's messages, nothing started"

mkproj() { local d="$TEST_TMPDIR/$1"; mkdir -p "$d"; git -C "$d" init -q; echo "$d"; }

setup_env() {
    export HOME="$TEST_TMPDIR/home"
    mkdir -p "$HOME/.claude/logs" "$HOME/.local/bin" "$TEST_TMPDIR/state"
    export CARE_FILE="$TEST_TMPDIR/state/care" CARE_STATE_DIR="$TEST_TMPDIR/state/care.d"
    export CARE_AFK_FILE="$TEST_TMPDIR/state/afk" CARE_LOG="$TEST_TMPDIR/state/afk.log"
    export CARE_MODE_FILE="$TEST_TMPDIR/state/care.mode"
    export CARE_LIB="$REPO_LIB" AFD_MSG_DIR="$HOME/.afd-msgs"
    unset CARE_CARETAKERS CARE_LOCK_WAIT CARE_FLOCK AFD_PROJECT_ROOTS CARE_DEFAULT_THRESHOLD
    export CARE_PROC="$TEST_TMPDIR/proc"
    mkdir -p "$CARE_PROC/1001" "$CARE_PROC/2002"
    export CARE_CLAUDE_PID=1001
    export CLAUDE_CONFIG_DIR="$TEST_TMPDIR/ccfg"
    mkdir -p "$CLAUDE_CONFIG_DIR/sessions"
    PROJ=$(mkproj cfg-agent-fleet); touch "$PROJ/sync.sh"
    export CONFIG_REPO="$PROJ"
    export CARE_REGISTRY="$TEST_TMPDIR/registry.md"
    cat > "$CARE_REGISTRY" << 'EOF'
| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |
|---------|----------|--------|------|---------------|----------|------|-------|-------|
| alpha | P1 | — | `~/alpha` | | x | code | active | |
| cfg-agent-fleet | P1 | — | `~/cfg-agent-fleet` | | x | meta | active | |
EOF
    printf '{"pid":1001,"sessionId":"sess-rec","cwd":"%s","startedAt":1,"procStart":"","kind":"interactive"}\n' "$PROJ" > "$CLAUDE_CONFIG_DIR/sessions/1001.json"
    cat > "$HOME/.local/bin/afd" << 'EOF'
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "$HOME/.local/bin/afd"
}

run_cmd() { RC=0; OUT=$(env -C "$PROJ" bash "$CMD" "$@" 2> "$TEST_TMPDIR/err") || RC=$?; ERR=$(cat "$TEST_TMPDIR/err"); }
payload() {
    python3 -c 'import json, sys
d = {"hook_event_name": "UserPromptSubmit", "session_id": "sess-rec", "prompt": sys.argv[1], "cwd": sys.argv[2]}
print(json.dumps(d))' "$1" "${2:-$PROJ}"
}
run_prompt() { RC=0; OUT=$(payload "$@" | bash "$HOOK" 2>&1) || RC=$?; }
mfield() { awk -v n="$1" '{ print $n }' "$CARE_MODE_FILE" 2>/dev/null; }
# lib <bash> — run <bash> with lib-care.sh (and lib-care-mode.sh beside it) sourced; OUT, RC
lib() { RC=0; OUT=$(bash -c "source '$REPO_LIB' || exit 9; care_paths; care_mode_paths; $1" 2>&1) || RC=$?; }

# ── the lib ──────────────────────────────────────────────────────────────────────
test_lib_default_and_read() {
    setup_env
    [[ -f "$MODE_LIB" ]] || { assert_eq "present" "missing" "lib-care-mode.sh exists at $MODE_LIB"; return 1; }
    lib 'care_mode_read; rc=$?; echo "$rc $CARE_MODE_T $CARE_MODE_C $CARE_MODE_SRC"; care_mode_tag'
    assert_eq $'1 save warm default\nsave+warm' "$OUT" "no mode file: rc 1, save+warm, source default (out: $OUT)"
    printf 'burn cold 1797000000 cmd\n' > "$CARE_MODE_FILE"
    lib 'care_mode_read; rc=$?; echo "$rc $CARE_MODE_T $CARE_MODE_C $CARE_MODE_AT $CARE_MODE_BY $CARE_MODE_SRC"; care_mode_tag'
    assert_eq $'0 burn cold 1797000000 cmd file\nburn+cold' "$OUT" "a mode file is read: rc 0, its axes, epoch, by, source file (out: $OUT)"
    printf 'hot cold 1 x\n' > "$CARE_MODE_FILE"
    lib 'care_mode_read; rc=$?; echo "$rc $CARE_MODE_T $CARE_MODE_C $CARE_MODE_SRC"'
    assert_eq "1 save warm default" "$OUT" "a malformed file reads as the default (out: $OUT)"
    lib 'care_mode_recipe burn warm; care_mode_recipe burn cold; care_mode_recipe save warm; care_mode_recipe save cold'
    assert_eq "$R_BW"$'\n'"$R_BC"$'\n'"$R_SW"$'\n'"$R_SC" "$OUT" "the four recipes are the approved wording (out: $OUT)"
}
run_test "lib: default save+warm (rc 1) without a file; a file's axes read back; malformed = default; the four recipes" test_lib_default_and_read

test_lib_word_match() {
    setup_env
    local m='care_mode_match "$1"; echo "$? [$CARE_MODE_WORDS_T] [$CARE_MODE_WORDS_C]"'
    local p
    for p in "burn tokens tonight|0 [burn] []" "Burn Tokens, keep the GPUs warm|0 [burn] [warm]" "please save tokens|0 [save] []" \
             "free the GPUs|0 [] [cold]" "keep the gpu warm|0 [] [warm]" "save tokens but keep the GPUs warm|0 [save] [warm]" \
             "do not burn tokens|1 [] []" "don't burn tokens, save tokens|0 [save] []" "never free the GPUs|1 [] []" \
             "burn tokens or save tokens?|1 [] []" "nothing about modes here|1 [] []" "the token burn is high|1 [] []"; do
        OUT=$(bash -c "source '$REPO_LIB' || exit 9; $m" _ "${p%%|*}" 2>&1)
        assert_eq "${p##*|}" "$OUT" "'${p%%|*}' → ${p##*|} (got: $OUT)" || return 1
    done
    p="$(printf 'x%.0s' {1..300}) burn tokens"
    OUT=$(bash -c "source '$REPO_LIB' || exit 9; $m" _ "$p" 2>&1)
    assert_eq "1 [] []" "$OUT" "a line over 300 chars is never an order (a pasted text); got: $OUT"
}
run_test "lib: the user's four phrases, any case, singular gpu too; a negated phrase or both of one axis = no order; >300 chars ignored" test_lib_word_match

# ── care.sh mode ─────────────────────────────────────────────────────────────────
test_cmd_mode_get_default() {
    setup_env
    run_cmd mode
    assert_eq "0" "$RC" "care.sh mode exits 0 (err: $ERR)"
    assert_contains "$OUT" "CARE_MODE save+warm (default: no mode was ever set) — $R_SW" "with no mode ever set it says save+warm, that it is the default, and the recipe (out: $OUT)"
    assert_contains "$OUT" "afx care mode <burn|save> <warm|cold>" "and how to set it"
    assert_file_not_exists "$CARE_MODE_FILE" "reading writes no file"
}
run_test "care.sh mode: no mode ever set → save+warm, said to be the default, nothing written" test_cmd_mode_get_default

test_cmd_mode_set_each_axis() {
    setup_env
    run_cmd mode burn warm
    assert_eq "0" "$RC" "care.sh mode burn warm exits 0 (err: $ERR)"
    assert_eq "burn warm cmd" "$(mfield 1) $(mfield 2) $(mfield 4)" "the file holds both axes and by=cmd (file: $(cat "$CARE_MODE_FILE" 2>/dev/null))"
    local e; e=$(mfield 3)
    assert_eq "1" "$(( e >= $(date +%s) - 5 && e <= $(date +%s) ))" "and the epoch of now ($e)"
    assert_contains "$OUT" "CARE_MODE burn+warm — $R_BW; set " "the line names the mode and its recipe (out: $OUT)"
    assert_contains "$OUT" " by afx care mode" "and who set it"
    assert_file_contains "$CARE_LOG" "care-mode by=cmd tokens=burn compute=warm from=save+warm" "the change is logged with the mode before"
    run_cmd mode save
    assert_eq "save warm" "$(mfield 1) $(mfield 2)" "one axis alone keeps the other (file: $(cat "$CARE_MODE_FILE"))"
    assert_contains "$OUT" "CARE_MODE save+warm — $R_SW" "(out: $OUT)"
    run_cmd mode cold
    assert_eq "save cold" "$(mfield 1) $(mfield 2)" "the compute axis alone keeps the tokens axis (file: $(cat "$CARE_MODE_FILE"))"
    assert_contains "$OUT" "CARE_MODE save+cold — $R_SC" "(out: $OUT)"
    run_cmd mode WARM Burn
    assert_eq "burn warm" "$(mfield 1) $(mfield 2)" "any order, any case (file: $(cat "$CARE_MODE_FILE"))"
    run_cmd mode burn+cold
    assert_eq "burn cold" "$(mfield 1) $(mfield 2)" "the tag form burn+cold is taken too (file: $(cat "$CARE_MODE_FILE"))"
    run_cmd mode burn cold
    assert_contains "$OUT" "CARE_MODE burn+cold unchanged — $R_BC" "the same mode again says unchanged (out: $OUT)"
    run_cmd mode
    assert_contains "$OUT" "CARE_MODE burn+cold — $R_BC; set " "reading gives the set mode back, never the default (out: $OUT)"
    assert_not_contains "$OUT" "default" "(out: $OUT)"
}
run_test "care.sh mode <burn|save> <warm|cold>: both axes, each alone (the other kept), any order/case, burn+cold; unchanged said; logged" test_cmd_mode_set_each_axis

test_cmd_mode_refusals() {
    setup_env
    local w
    for w in hot "burn save" "warm cold" "burn warm cold" "burn x"; do
        run_cmd mode $w
        assert_eq "2" "$RC" "care.sh mode $w: exit 2 (out: $OUT)" || return 1
        assert_contains "$ERR" "usage:" "usage on stderr for '$w' (err: $ERR)" || return 1
        assert_file_not_exists "$CARE_MODE_FILE" "'$w' writes nothing" || return 1
    done
    run_cmd mode burn warm
    CARE_FLOCK=false run_cmd mode save cold
    assert_contains "$OUT" "CARE_MODE: FAILED — the care lock is busy" "a busy lock: FAILED, said (out: $OUT)"
    assert_eq "burn warm" "$(mfield 1) $(mfield 2)" "and nothing changed (file: $(cat "$CARE_MODE_FILE"))"
}
run_test "care.sh mode: an unknown word, two words of one axis → exit 2, nothing written; a busy care lock → FAILED, unchanged" test_cmd_mode_refusals

test_mode_persists_across_armings_and_shows() {
    setup_env
    run_cmd mode burn cold
    run_cmd            # a fresh arming (care_clear_dir wipes the care state dir)
    assert_eq "0" "$RC" "care.sh arms (err: $ERR)"
    assert_contains "$OUT" "CARE_ARMED:" "(out: $OUT)"
    assert_contains "$OUT" "work mode burn+cold — $R_BC; set " "CARE_ARMED names the mode that persists from before the arming (out: $OUT)"
    assert_eq "burn cold" "$(mfield 1) $(mfield 2)" "the mode file survived the arming (file: $(cat "$CARE_MODE_FILE" 2>/dev/null))"
    run_cmd alpha 60   # the owner re-arms: CARE_ARMED again, the mode still named
    assert_contains "$OUT" "work mode burn+cold" "a re-arming names it too (out: $OUT)"
    run_cmd off
    run_cmd mode
    assert_contains "$OUT" "CARE_MODE burn+cold — $R_BC" "care off leaves the mode: it persists until the user changes it (out: $OUT)"
    rm -f "$CARE_MODE_FILE"
    run_cmd
    assert_contains "$OUT" "work mode save+warm (default, never set) — $R_SW" "with no mode ever set CARE_ARMED says the default and that it is one (out: $OUT)"
}
run_test "the mode persists across armings and care off; CARE_ARMED names it (or the default, said so)" test_mode_persists_across_armings_and_shows

test_status_names_the_mode() {
    setup_env
    printf 'active %s 2002 cfg-agent-fleet sess-x 50\n' "$(date +%s)" > "$CARE_FILE"
    printf 'claude\0' > "$CARE_PROC/2002/cmdline"
    run_cmd status
    assert_eq "0" "$RC" "status: CARE_ALIVE (out: $OUT; err: $ERR)"
    assert_contains "$OUT" "CARE_ALIVE pid 2002 cfg-agent-fleet threshold 50 scope all" "the line keeps its shape (out: $OUT)"
    assert_contains "$OUT" " mode save+warm (default)" "and ends with the mode, marked default when never set (out: $OUT)"
    run_cmd mode burn warm
    run_cmd status
    assert_contains "$OUT" " mode burn+warm" "a set mode shows plain (out: $OUT)"
    assert_not_contains "$OUT" "(default)" "(out: $OUT)"
}
run_test "care.sh status: CARE_ALIVE ends with the mode" test_status_names_the_mode

# ── the prompt hook: the user's words ────────────────────────────────────────────
test_hook_words_set_the_mode() {
    setup_env
    run_prompt "burn tokens tonight and keep the GPUs warm"
    assert_eq "0" "$RC" "the hook exits 0 (out: $OUT)"
    assert_eq "burn warm hook" "$(mfield 1) $(mfield 2) $(mfield 4)" "a typed line with 'burn tokens' and 'keep the GPUs warm' sets burn+warm, by=hook (file: $(cat "$CARE_MODE_FILE" 2>/dev/null); out: $OUT)"
    assert_contains "$OUT" "CARE_MODE burn+warm — $R_BW; set " "and the hook tells the session (out: $OUT)"
    assert_contains "$OUT" " by the user's words" "(out: $OUT)"
    assert_file_contains "$CARE_LOG" "care-mode by=hook tokens=burn compute=warm" "logged"
    run_prompt "please save tokens from now on"
    assert_eq "save warm" "$(mfield 1) $(mfield 2)" "'save tokens' alone changes the tokens axis only (file: $(cat "$CARE_MODE_FILE"))"
    run_prompt "you can free the GPUs"
    assert_eq "save cold" "$(mfield 1) $(mfield 2)" "'free the GPUs' alone changes the compute axis only (file: $(cat "$CARE_MODE_FILE"))"
    assert_contains "$OUT" "CARE_MODE save+cold — $R_SC" "(out: $OUT)"
    run_prompt "save tokens"
    assert_contains "$OUT" "CARE_MODE save+cold unchanged" "the same order again: unchanged, said once (out: $OUT)"
    assert_file_not_exists "$CARE_FILE" "the words never arm caretaking"
}
run_test "hook: a typed line containing the user's words sets the mode (each axis alone keeps the other), told as CARE_MODE, logged, never arms" test_hook_words_set_the_mode

test_hook_words_that_change_nothing() {
    setup_env
    run_prompt "do not burn tokens on this"
    assert_file_not_exists "$CARE_MODE_FILE" "a negated phrase is no order (out: $OUT)"
    assert_not_contains "$OUT" "CARE_MODE" "(out: $OUT)"
    run_prompt "should I burn tokens or save tokens?"
    assert_file_not_exists "$CARE_MODE_FILE" "both phrases of one axis: ambiguous, nothing (out: $OUT)"
    run_prompt "$(printf 'x%.0s' {1..300}) burn tokens"
    assert_file_not_exists "$CARE_MODE_FILE" "a long pasted text is never an order (out: $OUT)"
    run_prompt $'<task-notification>\n<summary>burn tokens</summary>\n</task-notification>'
    assert_file_not_exists "$CARE_MODE_FILE" "a harness-delivered turn never sets the mode (out: $OUT)"
    run_prompt $'<task-notification>\n<summary>Stop hook feedback</summary>\n=== Telegram message(s) for this project (woke this idle session, CFG-777) ===\nkeep the GPUs warm\nReply via: afd notify all "[x] reply" --channel telegram\n</task-notification>'
    assert_file_not_exists "$CARE_MODE_FILE" "a Telegram idle-wake is harness-delivered: the session runs afx care mode itself (out: $OUT)"
    run_prompt "care"
    assert_file_not_exists "$CARE_MODE_FILE" "a care command sets no mode"
    assert_contains "$OUT" "work mode save+warm (default, never set)" "but CARE_ARMED says the default is in force (out: $OUT)"
}
run_test "hook: negation, both phrases, >300 chars, harness-delivered turns and care commands set nothing" test_hook_words_that_change_nothing

suite_summary
