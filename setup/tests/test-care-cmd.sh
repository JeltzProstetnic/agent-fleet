#!/usr/bin/env bash
# Tests for setup/scripts/care.sh (CFG-1031): the model's entry point to `care` / `care off` when a
# sentence orders caretaking without being the whole message. care.sh must do exactly what the typed
# command does in the calling session (same lock, state file, owner, CARE_* lines — compared against
# the real afk-deactivate.sh), take the session id from that session's record
# ($CLAUDE_CONFIG_DIR/sessions/<claude pid>.json), refuse words a typed `care` would not take
# (exit 2) and a caller with no Claude Code ancestor (exit 3).
# Every case runs in a temp HOME with every CARE_* path, CLAUDE_CONFIG_DIR, a fixture /proc
# (CARE_PROC), a fixed claude pid (CARE_CLAUDE_PID) and a fixture registry pointing into it: the
# real ~/.afd-care, ~/.afd-care.d, ~/.afd-afk and afk.log are never read or written.
source "$(dirname "$0")/test-helpers.sh"

CMD="$REPO_ROOT/setup/scripts/care.sh"
HOOK="$REPO_ROOT/global/hooks/afk-deactivate.sh"
REPO_LIB="$REPO_ROOT/global/hooks/lib-care.sh"

suite_header "care.sh — the typed care / care off, for the model (CFG-1031)"

mkproj() { local d="$TEST_TMPDIR/$1"; mkdir -p "$d"; git -C "$d" init -q; echo "$d"; }

setup_env() {
    export HOME="$TEST_TMPDIR/home"
    mkdir -p "$HOME/.claude/logs" "$TEST_TMPDIR/state"
    export CARE_FILE="$TEST_TMPDIR/state/care" CARE_STATE_DIR="$TEST_TMPDIR/state/care.d"
    export CARE_AFK_FILE="$TEST_TMPDIR/state/afk" CARE_LOG="$TEST_TMPDIR/state/afk.log"
    export CARE_LIB="$REPO_LIB" AFD_MSG_DIR="$HOME/.afd-msgs"
    unset CARE_CARETAKERS CARE_LOCK_WAIT CARE_FLOCK AFD_PROJECT_ROOTS CARE_DEFAULT_THRESHOLD   # a machine overlay may set another default (CFG-1458)
    export CARE_PROC="$TEST_TMPDIR/proc"
    mkdir -p "$CARE_PROC/1001" "$CARE_PROC/2002"     # 1001 = this session's claude, 2002 = another live one
    export CARE_CLAUDE_PID=1001
    export CLAUDE_CONFIG_DIR="$TEST_TMPDIR/ccfg"
    mkdir -p "$CLAUDE_CONFIG_DIR/sessions"
    PROJ=$(mkproj cfg-agent-fleet); touch "$PROJ/sync.sh"
    export CONFIG_REPO="$PROJ"                        # the config repo is a default caretaker
    export CARE_REGISTRY="$TEST_TMPDIR/registry.md"
    cat > "$CARE_REGISTRY" << 'EOF'
| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |
|---------|----------|--------|------|---------------|----------|------|-------|-------|
| alpha | P1 | — | `~/alpha` | | x | code | active | |
| bravo | P2 | — | `~/bravo` | | x | code | active | |
| charlie-tools | P3 | — | `~/work/chtools` | | x | code | active | |
| cfg-agent-fleet | P1 | — | `~/cfg-agent-fleet` | | x | meta | active | |
| notes | P4 | — | `~/notes` | | x | writing | active | |
EOF
    record 1001 sess-rec "$PROJ"
}

# record <pid> <session id> <cwd> [procStart] [config dir] — a Claude Code session record
record() {
    local dir="${5:-$CLAUDE_CONFIG_DIR}"
    mkdir -p "$dir/sessions"
    printf '{"pid":%s,"sessionId":"%s","cwd":"%s","startedAt":1,"procStart":"%s","kind":"interactive"}\n' \
        "$1" "$2" "$3" "${4:-}" > "$dir/sessions/$1.json"
}

# run_cmd [words…] [-C dir] — care.sh as the model runs it; RC, OUT (stdout), ERR (stderr)
run_cmd() {
    local dir="$PWD"
    if [[ "${1-}" == -C ]]; then dir="$2"; shift 2; fi
    RC=0
    OUT=$(cd "$dir" && bash "$CMD" "$@" 2> "$TEST_TMPDIR/err") || RC=$?
    ERR=$(cat "$TEST_TMPDIR/err")
}

field() { awk -v n="$1" '{ print $n }' "$CARE_FILE" 2>/dev/null; }
nfields() { awk '{ print NF }' "$CARE_FILE" 2>/dev/null; }
set_state() { printf '%s\n' "$*" > "$CARE_FILE"; }
now() { date +%s; }

# ── arming ───────────────────────────────────────────────────────────────────────
test_no_words_arms_all() {
    setup_env
    run_cmd
    assert_eq "0" "$RC" "care.sh with no words exits 0 (measured $RC; err: $ERR)"
    assert_eq "armed" "$(field 1)" "it arms caretaking (file: $(cat "$CARE_FILE" 2>/dev/null))"
    assert_eq "1001" "$(field 3)" "owned by this session's claude pid (file: $(cat "$CARE_FILE" 2>/dev/null))"
    assert_eq "cfg-agent-fleet" "$(field 4)" "named by the project of the record's cwd (file: $(cat "$CARE_FILE" 2>/dev/null))"
    assert_eq "sess-rec" "$(field 5)" "with the session id from sessions/1001.json (file: $(cat "$CARE_FILE" 2>/dev/null))"
    assert_eq "75" "$(field 6)" "at the default threshold (file: $(cat "$CARE_FILE" 2>/dev/null))"
    assert_eq "6" "$(nfields)" "with no scope: every live session (file: $(cat "$CARE_FILE" 2>/dev/null))"
    local e; e=$(field 2)
    assert_eq "1" "$(( e >= $(now) - 5 && e <= $(now) ))" "the armed epoch is now (epoch $e, now $(now))"
    assert_contains "$OUT" "CARE_ARMED: this session (cfg-agent-fleet, pid 1001) is the caretaker" "the hook's armed line (out: $OUT)"
    assert_file_contains "$CARE_LOG" "care-armed by=hook project=cfg-agent-fleet pid=1001 threshold=75 scope=all" "the transition is logged (log: $(cat "$CARE_LOG" 2>/dev/null))"
    assert_file_not_exists "$CARE_AFK_FILE" "arming never switches AFK (afk: $(ls -A "$TEST_TMPDIR/state"))"
}
run_test "no words: arms every session at 75 %, owner = claude pid, session id from its record" test_no_words_arms_all

test_projects_and_threshold() {
    setup_env
    run_cmd alpha br 80
    assert_eq "0 armed 80 alpha bravo" "$RC $(field 1) $(field 6) $(field 7) $(field 8)" "projects (a unique prefix too) and a threshold (err: $ERR; file: $(cat "$CARE_FILE" 2>/dev/null))"
    assert_contains "$OUT" "scope: alpha bravo; restart threshold 80 %" "the line names scope and threshold (out: $OUT)"
    rm -f "$CARE_FILE"
    run_cmd CHARLIE-TOOLS 60%
    assert_eq "60 chtools 7" "$(field 6) $(field 7) $(nfields)" "a project is stored as its session label, an optional % is taken (file: $(cat "$CARE_FILE" 2>/dev/null))"
    rm -f "$CARE_FILE"
    run_cmd "alpha bravo" 70
    assert_eq "70 alpha bravo" "$(field 6) $(field 7) $(field 8)" "words in one argument count as words, as typed (file: $(cat "$CARE_FILE" 2>/dev/null))"
    rm -f "$CARE_FILE"
    run_cmd alpha 50          # CFG-1458: the range starts at 50
    assert_eq "0 50 alpha" "$RC $(field 6) $(field 7)" "care.sh alpha 50 arms at 50 (rc $RC; err: $ERR; file: $(cat "$CARE_FILE" 2>/dev/null))"
}
run_test "<projects> <50-90>: scope and threshold are stored as a typed care stores them" test_projects_and_threshold

# ── off ──────────────────────────────────────────────────────────────────────────
test_off() {
    setup_env
    printf 'stamp\n' > "$CARE_AFK_FILE"; cp "$CARE_AFK_FILE" "$TEST_TMPDIR/afk-before"
    set_state "active 1700000000 1001 cfg-agent-fleet sess-rec 75"
    run_cmd off
    assert_eq "0" "$RC" "care.sh off exits 0 (measured $RC; err: $ERR)"
    assert_file_not_exists "$CARE_FILE" "it ends the shift (file: $(cat "$CARE_FILE" 2>/dev/null))"
    assert_contains "$OUT" "CARE_OFF: caretaking ended (was active, caretaker cfg-agent-fleet pid 1001)" "the hook's off line (out: $OUT)"
    assert_contains "$OUT" "You are the caretaker: run §Stop" "the caretaker is told to stop (out: $OUT)"
    assert_success cmp -s "$TEST_TMPDIR/afk-before" "$CARE_AFK_FILE"
    assert_file_contains "$CARE_LOG" "care-off by=hook project=cfg-agent-fleet was=active from=cfg-agent-fleet" "logged (log: $(cat "$CARE_LOG" 2>/dev/null))"
    run_cmd OFF
    assert_eq "0" "$RC" "off with nothing armed exits 0 (measured $RC)"
    assert_contains "$OUT" "CARE_OFF: caretaking was not on; nothing changed." "and says so (out: $OUT)"
}
run_test "off: ends the shift, says so, leaves AFK alone" test_off

# ── one caretaker ────────────────────────────────────────────────────────────────
test_other_live_owner_held() {
    setup_env
    set_state "active 1700000000 2002 alpha sess-o 75"
    cp "$CARE_FILE" "$TEST_TMPDIR/before"
    run_cmd bravo 80
    assert_eq "0" "$RC" "a held arming exits 0 (measured $RC; err: $ERR)"
    assert_success cmp -s "$TEST_TMPDIR/before" "$CARE_FILE"
    assert_contains "$OUT" "CARE_HELD: alpha (pid 2002) is the caretaker (active); nothing changed." "the hook's held line (out: $OUT)"
    assert_file_not_contains "$CARE_LOG" "care-armed" "nothing is logged (log: $(cat "$CARE_LOG" 2>/dev/null))"
}
run_test "a second arming while another live owner holds care: CARE_HELD, file byte-identical" test_other_live_owner_held

test_lock_busy() {
    setup_env
    local lock="$CARE_STATE_DIR/lock" holder i
    mkdir -p "$CARE_STATE_DIR"
    bash -c 'exec 9>>"$1"; flock 9; exec sleep 30' _ "$lock" &
    holder=$!
    for i in $(seq 1 50); do flock -n "$lock" true 2>/dev/null || break; sleep 0.1; done
    set_state "armed 1700000000 1001 cfg-agent-fleet sess-rec 75 alpha"
    cp "$CARE_FILE" "$TEST_TMPDIR/before"
    CARE_LOCK_WAIT=1 run_cmd bravo
    assert_contains "$OUT" "CARE_ARMED: FAILED — the care lock is busy" "an arming without the lock says FAILED (rc $RC, out: $OUT)"
    assert_success cmp -s "$TEST_TMPDIR/before" "$CARE_FILE"
    CARE_LOCK_WAIT=1 run_cmd off
    assert_contains "$OUT" "CARE_OFF: FAILED — the care lock is busy" "an off without the lock says FAILED (rc $RC, out: $OUT)"
    assert_success cmp -s "$TEST_TMPDIR/before" "$CARE_FILE"
    rm -f "$CARE_FILE"
    CARE_LOCK_WAIT=1 run_cmd
    assert_contains "$OUT" "CARE_ARMED: FAILED" "a fresh arming without the lock says FAILED (rc $RC, out: $OUT)"
    assert_file_not_exists "$CARE_FILE" "and writes nothing (file: $(cat "$CARE_FILE" 2>/dev/null))"
    kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null || true
    CARE_FLOCK=/nonexistent/flock run_cmd
    assert_contains "$OUT" "CARE_ARMED: FAILED" "without flock nothing is armed either (rc $RC, out: $OUT)"
    assert_file_not_exists "$CARE_FILE" "and nothing written (file: $(cat "$CARE_FILE" 2>/dev/null))"
    assert_file_not_exists "$CARE_LOG" "no transition is logged (log: $(cat "$CARE_LOG" 2>/dev/null))"
}
run_test "a busy care lock (or no flock): the FAILED line, nothing changed" test_lock_busy

# ── exactly the typed command ────────────────────────────────────────────────────
# _payload <prompt> — the UserPromptSubmit JSON a typed message in this session produces
_payload() {
    python3 -c 'import json, sys
print(json.dumps({"hook_event_name": "UserPromptSubmit", "session_id": "sess-rec", "prompt": sys.argv[1], "cwd": sys.argv[2]}))' "$1" "$CASE_CWD"
}
_reset() { rm -rf "$TEST_TMPDIR/state"; mkdir -p "$TEST_TMPDIR/state"; }
# _snap <prefix> <t0> — <prefix>_LINES / _STATE (an epoch >= t0 shown as NOW) / _TOMBS / _LOG / _DIR
_snap() {
    local p=$1 f tombs=""
    printf -v "${p}_LINES" '%s' "$(grep '^CARE_' <<< "$OUT" || true)"
    printf -v "${p}_STATE" '%s' "$(awk -v t="$2" '{ if ($2 >= t) $2 = "NOW"; print }' "$CARE_FILE" 2>/dev/null)"
    for f in "$CARE_FILE".off.*; do [[ -f "$f" ]] && tombs="$tombs${f##*/}: $(cat "$f");"; done
    printf -v "${p}_TOMBS" '%s' "$tombs"
    printf -v "${p}_LOG" '%s' "$(cut -d' ' -f2- "$CARE_LOG" 2>/dev/null)"
    printf -v "${p}_DIR" '%s' "$(ls -A "$CARE_STATE_DIR" 2>/dev/null | tr '\n' ' ')"
}
prep_none() { :; }
prep_own_armed() { set_state "armed 1700000000 1001 cfg-agent-fleet sess-old 80 alpha"; }
prep_own_active() { set_state "active 1700000000 1001 cfg-agent-fleet sess-rec 75 alpha"; }
prep_other_live() { set_state "active 1700000000 2002 alpha sess-o 75"; }
prep_other_dead() { set_state "active 1700000000 3003 alpha sess-o 70 bravo"; mkdir -p "$CARE_STATE_DIR"; echo "ctx old" > "$CARE_STATE_DIR/seen"; }
prep_own_tomb() { printf '1001 sess-rec hook active alpha\n' > "$CARE_FILE.off.1001"; printf '2002 sess-o hook active alpha\n' > "$CARE_FILE.off.2002"; }
prep_afk_on() { touch "$CARE_AFK_FILE"; }

# _both <prep> <typed message> [care.sh words…] — the typed message through the real hook, then
# care.sh from the same starting state; every observable must match.
_both() {
    local prep=$1 typed=$2 t0 k a b
    shift 2
    t0=$(now)
    _reset; "$prep"
    OUT=$(_payload "$typed" | CARE_CLAUDE_PID=1001 bash "$HOOK" 2>&1)
    _snap HOOK "$t0"
    _reset; "$prep"
    run_cmd -C "$CASE_CWD" "$@"
    _snap CMD "$t0"
    assert_contains "$HOOK_LINES" "CARE_" "the typed '$typed' printed a care line (hook: $HOOK_LINES)"
    assert_eq "0" "$RC" "care.sh $* exits 0 (measured $RC; err: $ERR)"
    for k in LINES STATE TOMBS LOG DIR; do
        a="HOOK_$k" b="CMD_$k"
        assert_eq "${!a}" "${!b}" "[$prep] care.sh $* gives the typed '$typed' $k (care.sh: ${!b})"
    done
}

test_same_as_typed() {
    setup_env
    CASE_CWD="$PROJ"
    _both prep_none "care"
    _both prep_none "care alpha br 80%" alpha br 80%
    _both prep_own_armed "care bravo" bravo
    _both prep_own_active "care 85" 85
    _both prep_own_active "care" ""
    _both prep_other_live "care"
    _both prep_other_dead "care"
    _both prep_other_live "care off" off
    _both prep_own_active "care off" off
    _both prep_none "care off" off
    _both prep_own_tomb "care"
    _both prep_afk_on "care"
    CASE_CWD=$(mkproj notes); record 1001 sess-rec "$CASE_CWD"
    _both prep_none "care"
    assert_contains "$CMD_LINES" "WARNING: notes is not the ideal context" "a non-caretaker project gets the hook's warning (care.sh: $CMD_LINES)"
}
run_test "care.sh acts exactly as the typed command: lines, state, tombstones, log, watch dir" test_same_as_typed

# ── refusals ─────────────────────────────────────────────────────────────────────
test_bad_words_exit_2() {
    setup_env
    local w
    for w in "95" "49" "70 80" "off alpha" "nosuchproject" "c" "--help" "the alpha session" "alpha about"; do
        rm -rf "$TEST_TMPDIR/state"; mkdir -p "$TEST_TMPDIR/state"
        # shellcheck disable=SC2086  # the words are split on purpose
        run_cmd $w
        assert_eq "2" "$RC" "care.sh $w exits 2 (measured $RC; out: $OUT; err: $ERR)"
        assert_contains "$ERR" "usage: care.sh" "with a usage line on stderr (err: $ERR)"
        assert_not_contains "$OUT" "CARE_" "and no care line (out: $OUT)"
        assert_eq "" "$(ls -A "$TEST_TMPDIR/state")" "and nothing written (state dir: $(ls -A "$TEST_TMPDIR/state"))"
    done
    set_state "active 1700000000 2002 alpha sess-o 75"
    cp "$CARE_FILE" "$TEST_TMPDIR/before"
    printf '2002 sess-o hook active alpha\n' > "$CARE_FILE.off.1001"
    run_cmd off alpha
    assert_eq "2" "$RC" "'off alpha' exits 2 with care on (measured $RC)"
    assert_success cmp -s "$TEST_TMPDIR/before" "$CARE_FILE"
    assert_file_exists "$CARE_FILE.off.1001" "a refusal consumes no tombstone (state dir: $(ls -A "$TEST_TMPDIR/state"))"
}
run_test "words a typed care would not take: exit 2, usage, nothing changed" test_bad_words_exit_2

# _orphan_run <outdir> <command…> — the command in a process whose parent has exited (setsid -f):
# nothing above it is the test's Claude Code session. Writes rc, out, chain (ancestor comms).
_orphan_run() {
    local d=$1 i; shift
    setsid -f bash -c '
        p=$PPID; while [[ "$p" =~ ^[0-9]+$ && $p -gt 1 ]]; do
            read -r c < "/proc/$p/comm" || break; echo "$c" >> "$1/chain"
            s=$(cat "/proc/$p/stat"); s="${s##*) }"; s="${s#* }"; p="${s%% *}"
        done
        d=$1; shift; "$@" > "$d/out" 2>&1; echo $? > "$d/rc"' _ "$d" "$@" < /dev/null > /dev/null 2>&1
    for i in $(seq 1 100); do [[ -f "$d/rc" ]] && return 0; sleep 0.1; done
    return 1
}

test_no_claude_ancestor_exit_3() {
    setup_env
    unset CARE_CLAUDE_PID
    mkdir -p "$TEST_TMPDIR/orphan"
    assert_success _orphan_run "$TEST_TMPDIR/orphan" bash "$CMD"
    assert_eq "3" "$(cat "$TEST_TMPDIR/orphan/rc" 2>/dev/null)" "care.sh with no claude ancestor exits 3 (out: $(cat "$TEST_TMPDIR/orphan/out" 2>/dev/null); ancestors: $(tr '\n' ' ' 2>/dev/null < "$TEST_TMPDIR/orphan/chain"))"
    assert_contains "$(cat "$TEST_TMPDIR/orphan/out" 2>/dev/null)" "no Claude Code process" "and says why (out: $(cat "$TEST_TMPDIR/orphan/out" 2>/dev/null))"
    assert_eq "" "$(ls -A "$TEST_TMPDIR/state")" "and arms nothing for nobody (state dir: $(ls -A "$TEST_TMPDIR/state"))"
}
# The case needs an orphan whose ancestors include no claude process (true on Linux and WSL, where
# orphans go to init or a subreaper); probe that first, running nothing but `true`, rather than
# pass or fail on a quirk.
_probe_dir=$(mktemp -d "${TMPDIR:-/tmp}/carecmd-probe.XXXXXX")
if command -v setsid >/dev/null 2>&1 && _orphan_run "$_probe_dir" true && ! grep -q '^claude' "$_probe_dir/chain" 2>/dev/null; then
    run_test "no Claude Code ancestor: exit 3, nothing armed" test_no_claude_ancestor_exit_3
    test_ask_without_claude_ancestor_exit_3() {   # CFG-1638: `care ask` from a plain shell has no session to ask for
        setup_env
        unset CARE_CLAUDE_PID
        printf 'claude\0--hotswap\0' > "$CARE_PROC/2002/cmdline"
        set_state "active $(now) 2002 coord sess-x 50"
        mkdir -p "$TEST_TMPDIR/orphan"
        assert_success _orphan_run "$TEST_TMPDIR/orphan" bash "$CMD" ask "boot the Z8"
        assert_eq "3" "$(cat "$TEST_TMPDIR/orphan/rc" 2>/dev/null)" "care.sh ask with no claude ancestor exits 3 (out: $(cat "$TEST_TMPDIR/orphan/out" 2>/dev/null))"
        assert_contains "$(cat "$TEST_TMPDIR/orphan/out" 2>/dev/null)" "no Claude Code process" "and says why"
        assert_file_not_exists "$CARE_STATE_DIR/ask" "and queues nothing"
    }
    run_test "ask with no Claude Code ancestor: exit 3, nothing queued (CFG-1638)" test_ask_without_claude_ancestor_exit_3
else
    skip_test "no Claude Code ancestor: exit 3, nothing armed" "no setsid, or an orphan here still has a claude ancestor"
    skip_test "ask with no Claude Code ancestor: exit 3, nothing queued (CFG-1638)" "no setsid, or an orphan here still has a claude ancestor"
fi
rm -rf "$_probe_dir"

# ── the caller and its record ────────────────────────────────────────────────────
# The stand-in is a bash named claude-fake: its comm starts with claude, as care_my_pid asks, but
# its argv0 is not claude, so a real care watch running on this machine never counts it as a session.
test_owner_is_nearest_claude_ancestor() {
    setup_env
    unset CARE_CLAUDE_PID
    mkdir -p "$TEST_TMPDIR/bin"
    cp "$(command -v bash)" "$TEST_TMPDIR/bin/claude-fake"
    RC=0
    OUT=$("$TEST_TMPDIR/bin/claude-fake" -c '
        printf "{\"pid\":%s,\"sessionId\":\"sess-fake\",\"cwd\":\"%s\",\"kind\":\"interactive\"}" $$ "$3" > "$CLAUDE_CONFIG_DIR/sessions/$$.json"
        echo $$ > "$2"; bash "$1"; exit $?' _ "$CMD" "$TEST_TMPDIR/fakepid" "$PROJ" 2>&1) || RC=$?
    local fake; fake=$(cat "$TEST_TMPDIR/fakepid" 2>/dev/null)
    assert_eq "0" "$RC" "care.sh under a process named claude exits 0 (measured $RC; out: $OUT)"
    assert_eq "$fake sess-fake" "$(field 3) $(field 5)" "the owner is that ancestor's pid, the session id its record's (file: $(cat "$CARE_FILE" 2>/dev/null))"
    assert_contains "$OUT" "pid $fake" "the armed line names it (out: $OUT)"
}
run_test "the owner is the nearest ancestor whose comm starts with claude; its record gives the session id" test_owner_is_nearest_claude_ancestor

test_default_config_dir() {
    setup_env
    unset CLAUDE_CONFIG_DIR
    record 1001 sess-default "$PROJ" "" "$HOME/.cc-mirror/mclaude/config"
    run_cmd
    assert_eq "sess-default" "$(field 5)" "without CLAUDE_CONFIG_DIR the record is read from ~/.cc-mirror/mclaude/config (file: $(cat "$CARE_FILE" 2>/dev/null))"
}
run_test "CLAUDE_CONFIG_DIR unset: the record comes from ~/.cc-mirror/mclaude/config/sessions" test_default_config_dir

test_record_cwd_names_the_project() {
    setup_env
    local notes; notes=$(mkproj notes)
    run_cmd -C "$notes"
    assert_eq "cfg-agent-fleet" "$(field 4)" "the record's cwd names the project, not the shell's working dir (file: $(cat "$CARE_FILE" 2>/dev/null))"
    assert_not_contains "$OUT" "WARNING" "so the caretaker warning is the session's (out: $OUT)"
    rm -f "$CARE_FILE"
    git -C "$PROJ" commit -q --allow-empty -m init
    git -C "$PROJ" worktree add -q "$PROJ/.claude/worktrees/w1" 2>/dev/null
    record 1001 sess-rec "$PROJ/.claude/worktrees/w1"
    run_cmd -C "$notes"
    assert_eq "cfg-agent-fleet" "$(field 4)" "a worktree cwd names its main repo, as the hook does (file: $(cat "$CARE_FILE" 2>/dev/null))"
}
run_test "the record's cwd (a worktree: its main repo) names the caretaker project" test_record_cwd_names_the_project

test_missing_or_foreign_record() {
    setup_env
    local notes; notes=$(mkproj notes)
    rm -f "$CLAUDE_CONFIG_DIR/sessions/1001.json"
    run_cmd -C "$notes"
    assert_eq "0 armed 1001 notes -" "$RC $(field 1) $(field 3) $(field 4) $(field 5)" "no record: owned by the pid, session id unknown, project from the working dir (file: $(cat "$CARE_FILE" 2>/dev/null))"
    rm -f "$CARE_FILE"
    printf '1001 (claude) S 1 1001 1001 0 -1 4194560 0 0 0 0 0 0 0 0 20 0 1 0 555 0 0\n' > "$CARE_PROC/1001/stat"
    record 1001 sess-stale "$PROJ" 999
    run_cmd -C "$notes"
    assert_eq "notes -" "$(field 4) $(field 5)" "a record whose procStart is not the pid's start time is an earlier process's: ignored (file: $(cat "$CARE_FILE" 2>/dev/null))"
    rm -f "$CARE_FILE"
    record 1001 sess-rec "$PROJ" 555
    run_cmd -C "$notes"
    assert_eq "cfg-agent-fleet sess-rec" "$(field 4) $(field 5)" "a record whose procStart matches is used (file: $(cat "$CARE_FILE" 2>/dev/null))"
}
run_test "no record, or another process's record: the pid owns it, the session id is unknown" test_missing_or_foreign_record

test_deployed_lib_by_default() {
    setup_env
    unset CARE_LIB
    run_cmd
    assert_eq "4" "$RC" "with no deployed ~/.claude/hooks/lib-care.sh care.sh refuses (measured $RC; out: $OUT; err: $ERR)"
    assert_contains "$ERR" "lib-care.sh" "naming the missing lib (err: $ERR)"
    assert_eq "" "$(ls -A "$TEST_TMPDIR/state")" "and changes nothing: no fallback to another copy (state dir: $(ls -A "$TEST_TMPDIR/state"))"
    local f
    mkdir -p "$HOME/.claude/hooks"
    for f in lib-care.sh lib-care-match.sh lib-detect-repo.sh lib-portable.sh lib-afd-msg.sh lib-afd-msg-modes.sh lib-afd-msg-reroute.sh lib-afd-msg-wake.sh lib-afd-pool.sh; do
        cp "$REPO_ROOT/global/hooks/$f" "$HOME/.claude/hooks/"
    done
    run_cmd alpha
    assert_eq "0 armed alpha" "$RC $(field 1) $(field 7)" "with the deployed libs in place it arms (err: $ERR; file: $(cat "$CARE_FILE" 2>/dev/null))"
}
run_test "production sources the DEPLOYED ~/.claude/hooks/lib-care.sh; missing: exit 4, nothing changed" test_deployed_lib_by_default

# ── status (CFG-1051 part 1): a cared session asks whether its caretaker still lives ───────────────
test_status_reports_each_state() {
    setup_env
    run_cmd status
    assert_eq "1" "$RC" "no care file: exit 1 (measured $RC; out: $OUT)"
    assert_contains "$OUT" "CARE_NONE" "no care file: CARE_NONE (out: $OUT)"
    set_state "armed $(now) 2002 cfg-agent-fleet sess-x 50 alpha"
    run_cmd status
    assert_eq "1" "$RC" "armed: exit 1 (measured $RC)"
    assert_contains "$OUT" "CARE_NOT_ACTIVE armed" "armed: CARE_NOT_ACTIVE armed (out: $OUT)"
    printf 'claude\0--hotswap\0' > "$CARE_PROC/2002/cmdline"
    set_state "active $(now) 2002 cfg-agent-fleet sess-x 50 alpha bravo"
    run_cmd status
    assert_eq "0" "$RC" "active + caretaker alive: exit 0 (measured $RC; out: $OUT; err: $ERR)"
    assert_contains "$OUT" "CARE_ALIVE pid 2002 cfg-agent-fleet threshold 50 scope alpha bravo" "names pid, project, threshold, scope (out: $OUT)"
    printf 'bash\0-c\0x\0' > "$CARE_PROC/2002/cmdline"   # the pid now runs something else (reused)
    run_cmd status
    assert_eq "1" "$RC" "active + pid reused by a non-claude process: exit 1 (measured $RC; out: $OUT)"
    assert_contains "$OUT" "CARE_DEAD pid 2002" "a reused pid counts as dead (out: $OUT)"
    set_state "active $(now) 3003 cfg-agent-fleet sess-x 50"
    run_cmd status
    assert_eq "1" "$RC" "active + caretaker pid gone: exit 1 (measured $RC; out: $OUT)"
    assert_contains "$OUT" "CARE_DEAD pid 3003" "a gone pid: CARE_DEAD (out: $OUT)"
    assert_contains "$OUT" "ask the user" "and says what to do (out: $OUT)"
    assert_eq "active $(field 2) 3003 cfg-agent-fleet sess-x 50" "$(cat "$CARE_FILE")" "status changes nothing (file: $(cat "$CARE_FILE"))"
}
run_test "status: CARE_NONE / CARE_NOT_ACTIVE / CARE_ALIVE / CARE_DEAD (gone or reused pid), read-only (CFG-1051)" test_status_reports_each_state

# ── address (CFG-1635): the caretaker's SendMessage address, read from its record at call time ─────────────────
# Claude Code names a session after its first task and renames it on every /clear (record `name`, nameSource auto,
# formerNames), so a name copied into the care brief goes stale within the shift. `care address` reads the
# caretaker's CURRENT name from its own session record (its config dir from /proc/<pid>/environ, else the
# caller's), and CARE_ALIVE carries it too, so a cared session gets the address in the check it already runs.
_named_record() {  # <dir> <pid> <name> [procStart] — a Claude Code record carrying a display name
    mkdir -p "$1/sessions"
    printf '{"pid":%s,"sessionId":"sess-ct","cwd":"%s","startedAt":1,"procStart":"%s","kind":"interactive","name":"%s","nameSource":"auto"}\n' \
        "$2" "$PROJ" "${4:-}" "$3" > "$1/sessions/$2.json"
}

test_address_follows_the_caretakers_current_name() {
    setup_env
    run_cmd address
    assert_eq "1" "$RC" "no care file: exit 1 (measured $RC; out: $OUT)"
    assert_contains "$OUT$ERR" "CARE_NONE" "no care file: says CARE_NONE (out: $OUT; err: $ERR)"
    printf 'claude\0--hotswap\0' > "$CARE_PROC/2002/cmdline"
    set_state "active $(now) 2002 cfg-agent-fleet sess-x 50 alpha bravo"
    _named_record "$CLAUDE_CONFIG_DIR" 2002 "Compute utilization overnight and console focus"
    run_cmd address
    assert_eq "0" "$RC" "active caretaker with a named record: exit 0 (measured $RC; out: $OUT; err: $ERR)"
    assert_eq "Compute utilization overnight and console focus" "$OUT" "prints the record's current name, nothing else"
    run_cmd status
    assert_contains "$OUT" 'CARE_ALIVE pid 2002 cfg-agent-fleet threshold 50 scope alpha bravo address "Compute utilization overnight and console focus"' "CARE_ALIVE carries the address (out: $OUT)"
    _named_record "$CLAUDE_CONFIG_DIR" 2002 "Fleet-care reboot postponement"   # Claude Code renamed the session
    run_cmd address
    assert_eq "Fleet-care reboot postponement" "$OUT" "after a rename the NEW name is printed: resolved at call time, never cached"
}
run_test "address: the caretaker's current record name, exit 1 with the CARE_* reason when there is no caretaker (CFG-1635)" test_address_follows_the_caretakers_current_name

test_address_reads_the_caretakers_own_config_dir() {
    setup_env
    local other="$TEST_TMPDIR/other-cfg"
    printf 'claude\0--hotswap\0' > "$CARE_PROC/2002/cmdline"
    printf 'CLAUDE_CONFIG_DIR=%s\0HOME=%s\0' "$other" "$HOME" > "$CARE_PROC/2002/environ"
    set_state "active $(now) 2002 cfg-agent-fleet sess-x 50"
    _named_record "$other" 2002 "Caretaker on another store"
    run_cmd address
    assert_eq "0 Caretaker on another store" "$RC $OUT" "the record is read from the caretaker's own CLAUDE_CONFIG_DIR (out: $OUT; err: $ERR)"
    rm -f "$other/sessions/2002.json"
    run_cmd address
    assert_eq "1" "$RC" "no record anywhere: exit 1 (measured $RC; out: $OUT)"
    assert_contains "$ERR" "no session record" "says why (err: $ERR)"
    run_cmd status
    assert_eq "0" "$RC" "status still answers CARE_ALIVE without an address (measured $RC; out: $OUT)"
    assert_contains "$OUT" "CARE_ALIVE pid 2002 cfg-agent-fleet threshold 50 scope all" "the line keeps its shape (out: $OUT)"
    assert_not_contains "$OUT" "address" "no address claimed when the record is missing (out: $OUT)"
    printf '1001 (claude) S 1 1001 1001 0 -1 4194560 0 0 0 0 0 0 0 0 20 0 1 0 777 0 0\n' > "$CARE_PROC/2002/stat"
    _named_record "$other" 2002 "Earlier process at this pid" 555
    run_cmd address
    assert_eq "1" "$RC" "a record whose procStart is not this pid's start time is an earlier process's: not an address (measured $RC; out: $OUT)"
}
run_test "address: read from the caretaker's own config dir; no record or a stale one → exit 1, CARE_ALIVE stays" test_address_reads_the_caretakers_own_config_dir

# ── takeover (CFG-1634): a running shift moves to this session without ending ───────────────────────
test_takeover_moves_the_running_shift() {
    setup_env
    run_cmd takeover
    assert_eq "1" "$RC" "no shift: exit 1 (measured $RC; out: $OUT)"
    assert_contains "$OUT" "CARE_TAKEOVER: FAILED" "no shift: CARE_TAKEOVER: FAILED (out: $OUT)"
    printf 'claude\0x\0' > "$CARE_PROC/2002/cmdline"
    set_state "active 1797000000 2002 bravo sess-old 50 alpha charlie-tools"
    mkdir -p "$CARE_STATE_DIR"; echo "1 2 3" > "$CARE_STATE_DIR/beat"; touch "$CARE_STATE_DIR/ctx.sess-a.50"
    run_cmd takeover
    assert_eq "0" "$RC" "takeover: exit 0 (measured $RC; out: $OUT; err: $ERR)"
    assert_eq "active 1797000000 1001 cfg-agent-fleet sess-rec 50 alpha charlie-tools" "$(cat "$CARE_FILE")" "same state, epoch, threshold, scope — this session the owner (file: $(cat "$CARE_FILE"))"
    assert_contains "$OUT" "CARE_TAKEOVER: this session (cfg-agent-fleet, pid 1001) holds the running shift" "says it holds the shift (out: $OUT)"
    assert_contains "$OUT" "from bravo (pid 2002)" "names the previous caretaker (out: $OUT)"
    [[ ! -e "$CARE_STATE_DIR/beat" ]]; assert_eq "0" "$?" "the old watch's heartbeat is gone, so the new caretaker arms its own watch"
    assert_file_exists "$CARE_STATE_DIR/ctx.sess-a.50" "the watch's dedupe marks stay (no repeated alerts)"
    assert_contains "$(cat "$CARE_LOG")" "care-takeover" "logged (log: $(cat "$CARE_LOG" 2>/dev/null))"
    run_cmd takeover
    assert_eq "0" "$RC" "taking over one's own shift: exit 0, nothing changed"
    assert_contains "$OUT" "already" "says it already holds it (out: $OUT)"
    set_state "armed 1797000000 2002 bravo sess-old 50"
    run_cmd takeover
    assert_eq "0 armed" "$RC $(awk '{print $1}' "$CARE_FILE")" "an armed (not yet started) caretaking is taken over too, still armed (out: $OUT)"
}
run_test "takeover: a running (or armed) shift moves here unchanged, old heartbeat dropped, marks kept (CFG-1634)" test_takeover_moves_the_running_shift

# ── ask (CFG-1638): a cared session's request to its caretaker ─────────────────────────────────────────────────
# The owner 2026-12-21: "If caretaking start would just inject the info that an early restart can be requested somehow
# that would restore the only thing you called lost. Also it would be better if sessions know that they have a
# caretaker that can help them communicate with other remote sessions, restarts, machine boots and whatever caretaking
# offers now or will offer in the future. Keep it tiny." `care ask "<request>"` queues the request in the care state
# dir with this session's pid, project, session id and context %; the caretaker's watch prints CARE_ASK to it, and a
# request that is only "restart" / "early restart" is this session's restart at its next idle moment, by the watch.
ask_file() { ls "$CARE_STATE_DIR/ask/"* 2>/dev/null | tail -1; }
ask_field() { sed -n "s/^$1=//p" "$(ask_file)" 2>/dev/null; }

test_ask_queues_a_request() {
    setup_env
    export CONTEXT_BUDGET_DIR="$TEST_TMPDIR/sidecars"; mkdir -p "$CONTEXT_BUDGET_DIR"
    printf '{"pct": 42, "remaining": 58, "size": 1000000, "used_k": 420}' > "$CONTEXT_BUDGET_DIR/.context-budget-sess-rec.json"
    run_cmd ask "please boot the Z8"
    assert_eq "1" "$RC" "no care file: exit 1 (measured $RC; out: $OUT; err: $ERR)"
    assert_contains "$OUT" "CARE_NONE" "and says there is no caretaker (out: $OUT)"
    set_state "armed $(now) 2002 coord sess-x 50"
    run_cmd ask "please boot the Z8"
    assert_eq "1" "$RC" "armed only: exit 1 (measured $RC; out: $OUT)"
    assert_contains "$OUT" "CARE_NOT_ACTIVE armed" "no shift yet (out: $OUT)"
    set_state "active $(now) 3003 coord sess-x 50"
    run_cmd ask "please boot the Z8"
    assert_eq "1" "$RC" "a caretaker whose pid is gone: exit 1 (measured $RC; out: $OUT)"
    assert_contains "$OUT" "CARE_DEAD pid 3003" "CARE_DEAD (out: $OUT)"
    assert_not_contains "$OUT" "RESTART" "and no word of the retired RESTART protocol (out: $OUT)"
    assert_file_not_exists "$CARE_STATE_DIR/ask" "nothing queued so far"
    printf 'claude\0--hotswap\0' > "$CARE_PROC/2002/cmdline"
    set_state "active $(now) 2002 coord sess-x 50 alpha"
    run_cmd ask "please boot the Z8"
    assert_eq "1" "$RC" "a shift whose scope leaves this session out: exit 1 (measured $RC; out: $OUT)"
    assert_contains "$OUT" "CARE_NOT_COVERED" "CARE_NOT_COVERED (out: $OUT)"
    assert_contains "$OUT" "alpha" "naming the scope (out: $OUT)"
    assert_file_not_exists "$CARE_STATE_DIR/ask" "and queues nothing"
    local before
    set_state "active $(now) 2002 coord sess-x 50 alpha cfg-agent-fleet"; before=$(cat "$CARE_FILE")
    run_cmd ask "please boot the Z8"
    assert_eq "0" "$RC" "an active, live caretaker whose scope covers this session: exit 0 (measured $RC; out: $OUT; err: $ERR)"
    assert_eq "1" "$(ls "$CARE_STATE_DIR/ask" | wc -l)" "one request file (dir: $(ls "$CARE_STATE_DIR/ask" 2>/dev/null))"
    assert_eq "1001|cfg-agent-fleet|sess-rec|42|other|please boot the Z8" "$(ask_field pid)|$(ask_field project)|$(ask_field sid)|$(ask_field pct)|$(ask_field kind)|$(ask_field text)" "with this session's pid, project, session id, context % and the text (file: $(cat "$(ask_file)"))"
    assert_eq "$(basename "$(ask_file)")" "$(ask_field id)" "the file is named by the request's id"
    assert_contains "$OUT" "CARE_ASKED $(ask_field id)" "the line carries the id (out: $OUT)"
    assert_contains "$OUT" "coord" "and names the caretaker (out: $OUT)"
    assert_eq "$before" "$(cat "$CARE_FILE")" "the care file is untouched"
    run_cmd ask "tell the infra session" "the Z8 is booted"
    assert_eq "0" "$RC" "words in several arguments are one request (measured $RC; err: $ERR)"
    assert_eq "tell the infra session the Z8 is booted" "$(ask_field text)" "joined (file: $(cat "$(ask_file)"))"
    rm -f "$CONTEXT_BUDGET_DIR/.context-budget-sess-rec.json"
    run_cmd ask "x"
    assert_eq "-" "$(ask_field pct)" "no sidecar: the context % is '-' (file: $(cat "$(ask_file)"))"
    run_cmd ask
    assert_eq "2" "$RC" "ask without a request: usage, exit 2 (measured $RC; out: $OUT)"
    run_cmd ask "   "
    assert_eq "2" "$RC" "a blank request: exit 2 (measured $RC)"
    assert_eq "3" "$(ls "$CARE_STATE_DIR/ask" | wc -l)" "and nothing more queued"
}
run_test "ask: exit 1 (CARE_NONE / CARE_NOT_ACTIVE / CARE_DEAD / CARE_NOT_COVERED) without a live caretaker for this session; else one request file (CFG-1638)" test_ask_queues_a_request

test_ask_restart_kind() {
    setup_env
    printf 'claude\0--hotswap\0' > "$CARE_PROC/2002/cmdline"
    set_state "active $(now) 2002 coord sess-x 50"
    local t
    for t in restart Restart "early restart" "restart me" "restart now, please" "an early restart please" "RESTART!"; do
        run_cmd ask "$t"
        assert_eq "0 restart" "$RC $(ask_field kind)" "'$t' is a restart request (out: $OUT; file: $(cat "$(ask_file)" 2>/dev/null))"
        assert_contains "$OUT" "next idle moment" "and the line says the watch restarts this session at its next idle moment (out: $OUT)"
    done
    for t in "restart the NUC's voice assistant" "do not restart me" "boot the Z8" "a restart of the infra session"; do
        run_cmd ask "$t"
        assert_eq "0 other" "$RC $(ask_field kind)" "'$t' is for the caretaker (file: $(cat "$(ask_file)" 2>/dev/null))"
        assert_not_contains "$OUT" "next idle moment" "and no restart is announced (out: $OUT)"
    done
}
run_test "ask: a request that is only 'restart' / 'early restart' is kind restart; one that mentions a restart is not (CFG-1638)" test_ask_restart_kind

# ── peer: the fleet-care-to-fleet-care channel (CFG-1634 slice 2 A) — `afx care peer <machine> <kind> [text]` ──
test_peer_hands_off_to_care_peer() {
    setup_env
    export CARE_PEER_DIR="$TEST_TMPDIR/peer.d" CARE_PEER_LOG="$TEST_TMPDIR/peer.log" CARE_PEER_THIS=wsl
    export CARE_PEER_RUNNER="$TEST_TMPDIR/hop" HOP_BODY="$TEST_TMPDIR/hop.body" HOP_REC="$TEST_TMPDIR/hop.calls"
    printf '#!/usr/bin/env bash\nprintf "%%s %%s\\n" "$1" "$2" >> "$HOP_REC"; cat > "$HOP_BODY"\necho %s\n' \
        "'"'{"ok": true, "rc": 0, "out": "{\"ok\": true}", "err": ""}'"'" > "$CARE_PEER_RUNNER"
    chmod +x "$CARE_PEER_RUNNER"
    body() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$HOP_BODY" "$1" 2>/dev/null; }
    run_cmd peer z8 note hello there Z8
    assert_eq "0" "$RC" "care.sh peer z8 note <words>: exit 0 (out: $OUT; err: $ERR)"
    assert_eq "z8 care.peer" "$(cat "$HOP_REC")" "one hop to z8 with care.peer (calls: $(cat "$HOP_REC" 2>/dev/null))"
    assert_eq "note|wsl|hello there Z8" "$(body 'd["kind"]')|$(body 'd["from"]')|$(body 'd["text"]')" "the words after the kind are the text (body: $(cat "$HOP_BODY" 2>/dev/null))"
    assert_contains "$OUT" '"ok": true' "care-peer.sh's own answer is the output (out: $OUT)"
    run_cmd peer z8 going-down kernel update --ordered "reboot the z8 tonight"
    assert_eq "0|kernel update|reboot the z8 tonight" "$RC|$(body 'd["text"]')|$(body 'd["ordered"]')" "--ordered passes through beside the text (out: $OUT; err: $ERR)"
    run_cmd peer z8 going-down kernel update
    assert_eq "2" "$RC" "a going-down without --ordered is refused by care-peer.sh: exit 2 (out: $OUT)"
    assert_eq "2" "$(grep -c . "$HOP_REC")" "no hop for it"
    run_cmd peer z8
    assert_eq "2" "$RC" "peer without a kind: usage, exit 2 (out: $OUT)"
    run_cmd peer retry
    assert_eq "0|2" "$RC|$(grep -c . "$HOP_REC")" "peer retry runs care-peer.sh retry: an empty outbox, no hop (out: $OUT; err: $ERR)"
    assert_file_not_exists "$CARE_FILE" "peer never arms or ends caretaking"
}
run_test "peer <machine> <kind> [text…] [--ordered <words>] hands off to care-peer.sh out; peer retry to its retry (CFG-1634 S2)" test_peer_hands_off_to_care_peer

# ── CFG-1667: a typed care / care off is the fleet's care switch too ──
test_typed_care_pushes_fleet() {
    setup_env
    mkdir -p "$HOME/.local/bin"
    cat > "$HOME/.local/bin/afd" << 'EOF'
#!/usr/bin/env bash
echo "$*" >> "$HOME/afd-argv"
echo "fleet: care on — fleet rev 3: AFK off, DND off, care on (threshold 65 %), lead -"
EOF
    chmod +x "$HOME/.local/bin/afd"
    record 1001 sess-1 "$PROJ"
    RC=0; OUT=$(bash "$CMD" alpha 65 2>/dev/null) || RC=$?
    assert_contains "$OUT" "CARE_ARMED" "armed (out: $OUT)"
    assert_file_contains "$HOME/afd-argv" "mode set care on --threshold 65 --scope alpha --by hook" "the arming is the fleet's care switch too (CFG-1667)"
    OUT=$(bash "$CMD" off 2>/dev/null)
    assert_file_contains "$HOME/afd-argv" "mode set care off --by hook" "…and so is care off"
    rm -f "$HOME/afd-argv"
    cat > "$HOME/.local/bin/afd" << 'EOF'
#!/usr/bin/env bash
echo "$*" >> "$HOME/afd-argv"
echo "fleet: care on — fleet rev 4: AFK off, DND off, care on (threshold 60 %), lead z8"
EOF
    OUT=$(bash "$CMD" 2>/dev/null)
    assert_eq "60" "$(awk '{print $6}' "$CARE_FILE")" "a bare care takes the fleet's threshold when the server has one (got: $(cat "$CARE_FILE"))"
}
run_test "CFG-1667: a typed care / care off switches the fleet's care through the CLI; a bare care takes the fleet's threshold" test_typed_care_pushes_fleet

suite_summary
