#!/usr/bin/env bash
# Tests for global/hooks/lib-care-agentwait.sh (CFG-1775): the care watch's line for a session parked in Claude Code's foreground
# wait for its background agents. A watched session, 2026-12-25 ~21:2x–22:1x: a turn ended while its last background agent still ran (a test
# log polled for 1.5 h); Claude Code drew "✻ Waiting for 1 background agent to finish", held the turn and took no line — SendMessage,
# AFOS lines and the caretaker's idle wakes reached the session only when the agent ended. The transcript's turn_duration row carries
# pendingBackgroundAgentCount; lib-rs-turn.py answers mid-turn with a parsed FORMAT, care_turn_state carries it in LIVE_WHY, and this
# lib tells the caretaker at 15 min and every 30 after. Part 1 calls the lib as the watch does (LIVE lines + LIVE_WHY + emit's S
# marks); part 2 runs care-watch.sh end to end in a temp HOME with a fixture /proc, a session record and a transcript of real-shape
# rows — no live session, AFK flag or account state is read or written.
source "$(dirname "$0")/test-helpers.sh"

LIB="$REPO_ROOT/global/hooks/lib-care-agentwait.sh"
WATCH="$REPO_ROOT/setup/scripts/care-watch.sh"
suite_header "lib-care-agentwait.sh (CFG-1775: a turn held for background agents)"

TI=1797000000
WHY1="turn not over — waiting for 1 background agent to finish since $TI (oldest launched $(( TI - 1200 ))) — Claude Code holds the turn and takes no line until they end (CFG-1775)"
WHY2="turn not over — waiting for 2 background agents to finish since - (oldest launched -) — Claude Code holds the turn and takes no line until they end (CFG-1775)"

# ── part 1: the lib as the watch calls it ────────────────────────────────────────
# run_lib <now> <live line>|<why>… — care_agentwait_events over those LIVE lines (each with its LIVE_WHY after `|`, and LIVE_TSINCE
# = the line's idle-since field) with the marks of $SEEN; OUT = the events, SEEN rewritten with the marks after
run_lib() {
    local now="$1"; shift
    SEEN="$TEST_TMPDIR/seen"; [[ -f "$SEEN" ]] || : > "$SEEN"
    OUT=$(LIVE_LINES="$(printf '%s\n' "$@")" CARE_NOW="$now" bash -c '
        source "$1" || exit 9
        declare -A S=() LIVE_WHY=() LIVE_TSINCE=(); LIVE=()
        while IFS= read -r l; do [[ -n "$l" ]] && S["$l"]=1; done < "$2"
        while IFS="|" read -r line why; do
            [[ -n "$line" ]] || continue
            LIVE+=("$line"); read -r _ sid _ since _ <<< "$line"; LIVE_WHY["$sid"]="$why"; LIVE_TSINCE["$sid"]="$since"
        done <<< "$LIVE_LINES"
        care_agentwait_events
        { (( ${#S[@]} == 0 )) || printf "%s\n" "${!S[@]}"; } > "$2"' _ "$LIB" "$SEEN" 2>"$TEST_TMPDIR/err") || OUT="rc=$? $OUT $(cat "$TEST_TMPDIR/err")"
}
seen() { sort "$SEEN" 2>/dev/null | tr '\n' '|'; }
live() { echo "$1 $2 $3 ${4:--} - ${5:-shell} ${6:-mid}|${7:-}"; }   # <pid> <sid> <label> [tsince ms] [status] [turn] [why]

test_told_at_15_then_every_30() {
    unset CARE_AGENT_WAIT_MIN CARE_AGENT_WAIT_REPEAT
    local a; a=$(live 2001 sess-a alpha "${TI}000" shell mid "$WHY1")
    run_lib $(( TI + 14 * 60 + 59 )) "$a"
    assert_eq "|" "$OUT|$(seen)" "14 min 59 s: nothing yet, no mark before the first line"
    run_lib $(( TI + 16 * 60 )) "$a"
    assert_eq "CARE_AGENT_WAIT_alpha_2001 16 min (agents: 1, oldest 36m)|agentwait sess-a $TI 1|" "$OUT|$(seen)" "16 min: one line — the minutes since the turn ended, the count, the oldest agent's age (launched 20 min before the turn ended); marked told once"
    run_lib $(( TI + 30 * 60 )) "$a"
    assert_eq "|agentwait sess-a $TI 1|" "$OUT|$(seen)" "30 min: not again within the first 30-minute period (a re-armed watch repeats nothing)"
    run_lib $(( TI + 45 * 60 )) "$a"
    assert_eq "CARE_AGENT_WAIT_alpha_2001 45 min (agents: 1, oldest 1h5m)|agentwait sess-a $TI 2|" "$OUT|$(seen)" "45 min: told again, the age now in hours and minutes"
    run_lib $(( TI + 74 * 60 )) "$a"
    assert_eq "|agentwait sess-a $TI 2|" "$OUT|$(seen)" "74 min: not yet a third time"
    run_lib $(( TI + 75 * 60 )) "$a"
    assert_eq "CARE_AGENT_WAIT_alpha_2001 75 min (agents: 1, oldest 1h35m)|agentwait sess-a $TI 3|" "$OUT|$(seen)" "75 min: the third"
    run_lib $(( TI + 76 * 60 )) "$(live 2001 sess-a alpha "${TI}000" busy mid "turn not over — a prompt or notice waits for its reply")"
    assert_eq "|" "$OUT|$(seen)" "the agents' notification arrived (another reason): nothing, the wait's mark pruned"
    run_lib $(( TI + 77 * 60 )) "$(live 2001 sess-a alpha "${TI}000" idle - "")"
    assert_eq "|" "$OUT|$(seen)" "idle again: nothing"
}
run_test "care_agentwait_events: nothing before 15 min, then one line, again every 30 min; the mark counts the lines; pruned when the wait ends" test_told_at_15_then_every_30

test_since_fallback_knobs_and_pruning() {
    unset CARE_AGENT_WAIT_MIN CARE_AGENT_WAIT_REPEAT
    local b; b=$(live 2002 sess-b bravo "$(( TI - 1800 ))000" busy mid "$WHY2")
    run_lib $(( TI + 60 )) "$b"
    assert_eq "CARE_AGENT_WAIT_bravo_2002 31 min (agents: 2, oldest -)|agentwait sess-b $(( TI - 1800 )) 1|" "$OUT|$(seen)" "a turn_duration row without a time: since = the record's statusUpdatedAt; no launch known: oldest -"
    rm -f "$SEEN"
    run_lib $(( TI + 60 )) "$(live 2002 sess-b bravo - busy mid "$WHY2")"
    assert_eq "|" "$OUT|$(seen)" "no time at all: nothing can be counted, nothing said, no mark"
    rm -f "$SEEN"
    local a; a=$(live 2001 sess-a alpha "${TI}000" shell mid "$WHY1")
    CARE_AGENT_WAIT_MIN=5 CARE_AGENT_WAIT_REPEAT=10 run_lib $(( TI + 5 * 60 )) "$a"
    assert_eq "CARE_AGENT_WAIT_alpha_2001 5 min (agents: 1, oldest 25m)" "$OUT" "CARE_AGENT_WAIT_MIN=5: told at 5 min"
    CARE_AGENT_WAIT_MIN=5 CARE_AGENT_WAIT_REPEAT=10 run_lib $(( TI + 15 * 60 )) "$a"
    assert_eq "CARE_AGENT_WAIT_alpha_2001 15 min (agents: 1, oldest 35m)" "$OUT" "CARE_AGENT_WAIT_REPEAT=10: again at 15"
    rm -f "$SEEN"
    CARE_AGENT_WAIT_MIN=0 run_lib $(( TI + 14 * 60 )) "$a"
    assert_eq "" "$OUT" "CARE_AGENT_WAIT_MIN=0 is the default 15: 14 min is nothing (out: $OUT)"
    CARE_AGENT_WAIT_MIN=abc CARE_AGENT_WAIT_REPEAT=xyz run_lib $(( TI + 15 * 60 )) "$a"
    assert_eq "CARE_AGENT_WAIT_alpha_2001 15 min (agents: 1, oldest 35m)" "$OUT" "garbage knobs are the defaults too"
    run_lib $(( TI + 16 * 60 )) "$(live 2001 sess-a2 alpha "${TI}000" shell mid "$WHY1")"
    assert_eq "CARE_AGENT_WAIT_alpha_2001 16 min (agents: 1, oldest 36m)|agentwait sess-a2 $TI 1|" "$OUT|$(seen)" "the same pid with a new session id (after cls) in a wait of its own: a new wait, told at once; the old id's mark pruned (out: $OUT)"
}
run_test "care_agentwait_events: since falls back to the record's time; nothing without one; the knobs and their fallbacks; a new session id is a new wait" test_since_fallback_knobs_and_pruning

test_parse_and_age() {
    OUT=$(bash -c 'source "$1"; care_agentwait_parse "$2" && printf "%s|%s|%s" "$AW_N" "$AW_SINCE" "$AW_LAUNCHED"' _ "$LIB" "$WHY1")
    assert_eq "1|$TI|$(( TI - 1200 ))" "$OUT" "the count, the since and the oldest launch from the reason"
    OUT=$(bash -c 'source "$1"; care_agentwait_parse "$2" && printf "%s|%s|%s" "$AW_N" "$AW_SINCE" "$AW_LAUNCHED"' _ "$LIB" "$WHY2")
    assert_eq "2|-|-" "$OUT" "dashes stay dashes"
    OUT=$(bash -c 'source "$1"; care_agentwait_parse "$2"; echo "rc=$?"' _ "$LIB" "turn not over — a tool call is still running (Bash)")
    assert_eq "rc=1" "$OUT" "another reason: 1"
    OUT=$(bash -c 'source "$1"; care_agentwait_age "$2" "$3"' _ "$LIB" "$TI" $(( TI + 59 )))
    assert_eq "0m" "$OUT" "under a minute: 0m"
    OUT=$(bash -c 'source "$1"; care_agentwait_age "$2" "$3"' _ "$LIB" "$TI" $(( TI + 3600 * 2 + 60 * 7 )))
    assert_eq "2h7m" "$OUT" "hours and minutes"
    OUT=$(bash -c 'source "$1"; care_agentwait_age "$2" "$3"' _ "$LIB" - "$TI")
    assert_eq "-" "$OUT" "no launch known: -"
    OUT=$(bash -c 'source "$1"; care_agentwait_age "$2" "$3"' _ "$LIB" $(( TI + 10 )) "$TI")
    assert_eq "-" "$OUT" "a launch ahead of the clock: -"
}
run_test "care_agentwait_parse / care_agentwait_age: the reason's three numbers; ages in h and m; - when unknown" test_parse_and_age

# ── part 2: the watch end to end ──────────────────────────────────────────────────
setup_env() {
    export HOME="$TEST_TMPDIR/home"
    unset CARE_FILE CARE_STATE_DIR CARE_AFK_FILE CARE_LOG CARE_LIB CARE_ONCE CARE_ACCOUNT CARE_MODE_FILE CARE_SCOPE AFD_PROJECT_ROOTS \
          CARE_NOW CARE_IDLE_MIN CARE_LEDGER_FILE CARE_AGENT_WAIT_MIN CARE_AGENT_WAIT_REPEAT
    mkdir -p "$HOME/.claude/logs" "$HOME/.local/bin"
    export CARE_PROC="$TEST_TMPDIR/proc" CARE_CLAUDE_PID=1001 CARE_POLL=1
    export CARE_CC_DIR="$TEST_TMPDIR/cc" CARE_SIDECAR_DIR="$TEST_TMPDIR/sidecars" CARE_STATUS_FILE="$TEST_TMPDIR/accounts/status.json"
    export CARE_LEDGER_DIR="$TEST_TMPDIR/cfg-agent-fleet" CARE_JOBS_DIR="$TEST_TMPDIR/jobs"
    mkdir -p "$CARE_PROC" "$CARE_CC_DIR/sessions" "$CARE_SIDECAR_DIR"
    CARE_F="$HOME/.afd-care"; CARE_DIR="$HOME/.afd-care.d"
    rec 1001 sess-own "$TEST_TMPDIR/cfg-agent-fleet" idle "$TI"; sidecar sess-own 99   # the caretaker itself: never an event
    export CARE_RESTART_LAUNCH="$TEST_TMPDIR/launch.sh"; printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s"\nexit 0\n' "$TEST_TMPDIR/launches" > "$CARE_RESTART_LAUNCH"; chmod +x "$CARE_RESTART_LAUNCH"
}
arm() { printf 'active %s 1001 cfg-agent-fleet sess-own %s\n' "$(date +%s)" "${1:-75}" > "$CARE_F"; }
# rec <pid> <sid> <cwd> <status> <statusUpdatedAt s> — a live claude process (argv0 claude, /proc stat start = pid*10) with its record
rec() {
    local pid="$1" sid="$2" cwd="$3" st="$4" su="$5"
    mkdir -p "$CARE_PROC/$pid"
    printf 'claude.exe\n' > "$CARE_PROC/$pid/comm"; printf 'claude\0--x\0' > "$CARE_PROC/$pid/cmdline"
    printf '%s (claude.exe) S 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 %s 0 0\n' "$pid" "$(( pid * 10 ))" > "$CARE_PROC/$pid/stat"
    printf 'PWD=%s\0' "$cwd" > "$CARE_PROC/$pid/environ"
    printf '{"pid":%s,"sessionId":"%s","cwd":"%s","procStart":"%s","kind":"interactive","entrypoint":"cli","status":"%s","statusUpdatedAt":%s000}' \
        "$pid" "$sid" "$cwd" "$(( pid * 10 ))" "$st" "$su" > "$CARE_CC_DIR/sessions/$pid.json"
}
sidecar() { printf '{"pct": %s, "remaining": 1, "size": 1000000, "used_k": 1}' "$2" > "$CARE_SIDECAR_DIR/.context-budget-$1.json"; }
# transcript <sid> <kind>… — the session's transcript of real-shape rows; the Agent launch 20 min before the turn's end at TI
transcript() {
    local f="$CARE_CC_DIR/projects/-x-alpha/$1.jsonl"; shift
    mkdir -p "$(dirname "$f")"
    python3 - "$f" "$TI" "$@" <<'PY'
import json, sys
from datetime import datetime, timezone
f, t0, kinds = sys.argv[1], int(sys.argv[2]), sys.argv[3:]
iso = lambda t: datetime.fromtimestamp(t, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
R = {
  "prompt": ({"type": "user", "message": {"role": "user", "content": "run the gate"}, "origin": {"kind": "human"}}, t0 - 1300),
  "agent": ({"type": "assistant", "message": {"role": "assistant", "id": "m3", "content": [{"type": "tool_use", "id": "ag-call", "name": "Agent", "input": {"description": "gate", "run_in_background": "true", "prompt": "x"}}]}}, t0 - 1200),
  "launched": ({"type": "user", "message": {"role": "user", "content": [{"tool_use_id": "ag-call", "type": "tool_result", "content": "Async agent launched successfully.\nagentId: ag1"}]}, "toolUseResult": {"isAsync": True, "status": "async_launched", "agentId": "ag1"}}, t0 - 1200),
  "reply": ({"type": "assistant", "message": {"role": "assistant", "id": "m4", "content": [{"type": "text", "text": "A builder is on it."}]}}, t0 - 1),
  "ended-pending": ({"type": "system", "subtype": "turn_duration", "durationMs": 1200, "messageCount": 9, "pendingBackgroundAgentCount": 1}, t0),
  "notice": ({"type": "user", "message": {"role": "user", "content": "<task-notification>\n<task-id>ag1</task-id>\n<tool-use-id>ag-call</tool-use-id>\n<status>completed</status>\n</task-notification>"}, "origin": {"kind": "task-notification"}}, t0 + 4600),
  "reply2": ({"type": "assistant", "message": {"role": "assistant", "id": "m5", "content": [{"type": "text", "text": "Done."}]}}, t0 + 4620),
  "ended": ({"type": "system", "subtype": "turn_duration", "durationMs": 1200, "messageCount": 11}, t0 + 4621),
}
with open(f, "w", encoding="utf-8") as fh:
    for i, k in enumerate(kinds):
        row, t = R[k]
        fh.write(json.dumps(dict(row, uuid=f"r{i}", timestamp=iso(t))) + "\n")
PY
}
watch_once() { RC=0; OUT=$(CARE_ONCE=1 bash "$WATCH" 2>"$TEST_TMPDIR/err") || RC=$?; }
count() { grep -c -- "$2" <<< "$1" || true; }

test_watch_end_to_end() {
    setup_env; arm 75
    rec 2001 sess-a "$TEST_TMPDIR/alpha" shell "$TI"; sidecar sess-a 10
    transcript sess-a prompt agent launched reply ended-pending
    CARE_NOW=$(( TI + 10 * 60 )) watch_once
    assert_eq "" "$OUT" "10 min into the wait: nothing (rc $RC; err: $(cat "$TEST_TMPDIR/err"))"
    CARE_NOW=$(( TI + 16 * 60 )) watch_once
    assert_eq "CARE_AGENT_WAIT_alpha_2001 16 min (agents: 1, oldest 36m)" "$OUT" "16 min: the line, through the real lib-rs-turn.py and care_turn_state (rc $RC; err: $(cat "$TEST_TMPDIR/err"))"
    CARE_NOW=$(( TI + 40 * 60 )) watch_once
    assert_eq "" "$OUT" "40 min: a shell record 40 min old, its turn held — NO CARE_IDLE (it is not idle), no second wait line yet (out: $OUT)"
    sidecar sess-a 90
    CARE_NOW=$(( TI + 46 * 60 )) watch_once
    assert_eq "2" "$(count "$OUT" 'CARE_AGENT_WAIT_alpha_2001 46 min (agents: 1, oldest 1h6m)\|CARE_CTX_alpha_90')" "46 min, past the threshold: the second wait line and the CTX line (out: $OUT)"
    assert_contains "$OUT" "CARE_RESTART_BLOCKED_alpha_2001 status shell (past the threshold 46 min): turn not over — waiting for 1 background agent to finish since $TI (oldest launched $(( TI - 1200 )))" "a wanted restart is BLOCKED with the wait as its reason — nothing typed into a session that takes no line (out: $OUT)"
    assert_file_not_exists "$TEST_TMPDIR/launches" "no restart job launched"
    transcript sess-a prompt agent launched reply ended-pending notice reply2 ended
    rec 2001 sess-a "$TEST_TMPDIR/alpha" idle $(( TI + 4621 )); sidecar sess-a 10
    CARE_NOW=$(( TI + 4621 + 60 )) watch_once
    assert_eq "" "$OUT" "the agent ended, the session answered and went idle: nothing, the wait's mark pruned (out: $OUT)"
    assert_eq "0" "$(grep -c '^agentwait ' "$CARE_DIR/seen" || true)" "(seen: $(cat "$CARE_DIR/seen"))"
    CARE_NOW=$(( TI + 4621 + 31 * 60 )) watch_once
    assert_eq "CARE_IDLE_alpha_31 save+warm" "$OUT" "idle 31 min after that: CARE_IDLE as before (out: $OUT)"
}
run_test "care-watch.sh end to end: CARE_AGENT_WAIT at 16 and 46 min from a real-shape transcript, no CARE_IDLE meanwhile, a restart BLOCKED with the reason; idle again afterwards" test_watch_end_to_end

test_missing_lib_is_broken() {
    setup_env; arm 75
    mkdir -p "$TEST_TMPDIR/libs"
    cp "$REPO_ROOT"/global/hooks/lib-care.sh "$REPO_ROOT"/global/hooks/lib-care-{match,ledger,restart,peer,order,idle,mode,remote,usage}.sh "$TEST_TMPDIR/libs/"
    RC=0; OUT=$(CARE_ONCE=1 CARE_LIB="$TEST_TMPDIR/libs/lib-care.sh" bash "$WATCH" 2>&1) || RC=$?
    assert_eq "2" "$RC" "lib-care.sh without lib-care-agentwait.sh beside it: exit 2 (out: $OUT)"
    assert_contains "$OUT" "CARE_WATCH_BROKEN: lib-care-agentwait.sh" "naming the missing lib"
    cp "$REPO_ROOT/global/hooks/lib-care-agentwait.sh" "$TEST_TMPDIR/libs/"
    RC=0; OUT=$(CARE_ONCE=1 CARE_LIB="$TEST_TMPDIR/libs/lib-care.sh" bash "$WATCH" 2>&1) || RC=$?
    assert_eq "0" "$RC" "with it: the watch runs (out: $OUT)"
}
run_test "a deploy without lib-care-agentwait.sh is CARE_WATCH_BROKEN, naming it" test_missing_lib_is_broken

suite_summary
