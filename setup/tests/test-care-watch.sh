#!/usr/bin/env bash
# Tests for setup/scripts/care-watch.sh (CFG-1021): the caretaker's Monitor watch. Standby prints
# only CARE_START (the first AFK switch-on after `care`, any channel, exactly once, under the care
# lock) and CARE_OFF; the active shift prints CARE_CTX_/CARE_GONE_/CARE_BACK_/CARE_ACCOUNT_AT_/
# CARE_STATUS_UNREADABLE/CARE_5H_RESET/CARE_7D_RESET/CARE_IDLE_/CARE_JOB_DONE_ from session discovery, each once
# (CARE_IDLE_ again every CARE_IDLE_MIN while the session stays idle, Q-CFG-IDLE), so a re-armed watch repeats
# nothing; CARE_MODE with CARE_START and once per change of the work mode, the idle lines ending with it (CFG-1761).
# CARE_NOW fixes the clock the 5-hour, 7-day, idle and job checks read (CFG-1335, CFG-1376, CFG-1410).
# Every case runs in a temp HOME with a fixture /proc (CARE_PROC), fixture Claude Code config dirs,
# sidecars and account status, and CARE_ONCE=1 (one loop) unless it tests the loop: no real
# session, transcript, AFK flag, afd server or account state is read or written.
source "$(dirname "$0")/test-helpers.sh"

WATCH="$REPO_ROOT/setup/scripts/care-watch.sh"

suite_header "care-watch.sh (the caretaker's Monitor watch, CFG-1021)"

setup_env() {
    export HOME="$TEST_TMPDIR/home"
    unset CARE_FILE CARE_STATE_DIR CARE_AFK_FILE CARE_LOG CARE_LIB CARE_ONCE CARE_TEST_HOLD CARE_ACCOUNT CARE_MODE_FILE \
          CARE_ACCOUNT_PCT CARE_CTX_WINDOW CARE_LOCK_WAIT CARE_SCOPE AFD_PROJECT_ROOTS \
          CARE_5H_PCT CARE_5H_GRACE CARE_NOW CARE_IDLE_MIN CARE_LEDGER_FILE CARE_LEDGER_REMIND CARE_REGISTRY
    mkdir -p "$HOME/.claude/logs" "$HOME/.local/bin"
    export CARE_PROC="$TEST_TMPDIR/proc" CARE_CLAUDE_PID=1001 CARE_POLL=1
    export CARE_CC_DIR="$TEST_TMPDIR/cc" CARE_SIDECAR_DIR="$TEST_TMPDIR/sidecars"
    export CARE_STATUS_FILE="$TEST_TMPDIR/accounts/status.json"
    export TMP_INODES_PCT=101   # CFG-1767: the host's real /tmp use never adds a line here (test-care-watch-tmp.sh tests it)
    # CFG-1467: the ledger is read from the caretaker project's care pending file — a fixture dir here, never
    # the registry's real row; the tmux job records likewise
    export CARE_LEDGER_DIR="$TEST_TMPDIR/cfg-agent-fleet" CARE_JOBS_DIR="$TEST_TMPDIR/jobs"
    mkdir -p "$CARE_PROC" "$CARE_CC_DIR/sessions" "$CARE_SIDECAR_DIR"
    CARE_F="$HOME/.afd-care"; CARE_DIR="$HOME/.afd-care.d"; AFK="$HOME/.afd-afk"
    AFKLOG="$HOME/.claude/logs/afk.log"
    session 1001 sess-own "$TEST_TMPDIR/cfg-agent-fleet"   # the caretaker itself: never an event
    sidecar sess-own 99
}

now() { date +%s; }
# arm <state> [epoch] [threshold] [scope…] — the state file as lib-care.sh writes it, owner 1001
arm() { local s="$1" e="${2:-$(now)}" t="${3:-75}"; shift; shift || true; shift || true
        printf '%s %s 1001 cfg-agent-fleet sess-own %s%s\n' "$s" "$e" "$t" "${*:+ $*}" > "$CARE_F"; }
# session <pid> <session id> <cwd> [config dir] [argv0] — a live claude process (argv0 claude, comm
# claude.exe, /proc stat start time = pid*10) with its session record (procStart = the same)
session() {
    local pid="$1" sid="$2" cwd="$3" cfg="${4:-}" argv0="${5:-claude}" rec="${4:-$CARE_CC_DIR}"
    mkdir -p "$CARE_PROC/$pid" "$rec/sessions"
    printf 'claude.exe\n' > "$CARE_PROC/$pid/comm"
    printf '%s\0--x\0' "$argv0" > "$CARE_PROC/$pid/cmdline"
    printf '%s (claude.exe) S 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 %s 0 0\n' "$pid" "$(( pid * 10 ))" > "$CARE_PROC/$pid/stat"
    if [[ -n "$cfg" ]]; then printf 'PWD=%s\0CLAUDE_CONFIG_DIR=%s\0' "$cwd" "$cfg"; else printf 'PWD=%s\0' "$cwd"; fi > "$CARE_PROC/$pid/environ"
    printf '{"pid":%s,"sessionId":"%s","cwd":"%s","procStart":"%s","status":"idle"}' "$pid" "$sid" "$cwd" "$(( pid * 10 ))" > "$rec/sessions/$pid.json"
}
sidecar() { printf '{"pct": %s, "remaining": 1, "size": 1000000, "used_k": 1}' "$2" > "$CARE_SIDECAR_DIR/.context-budget-$1.json"; }
status_json() {   # <main pct> [spare pct] [main resetsAt] — the account status file (main is active)
    mkdir -p "$(dirname "$CARE_STATUS_FILE")"
    printf '{"schemaVersion":1,"activeAccountNumber":1,"accounts":[{"number":1,"alias":"main","active":true,"usageStatus":"ok","usage":{"sevenDay":{"pct":%s,"resetsAt":"%s"}}},{"number":2,"alias":"spare","active":false,"usageStatus":"ok","usage":{"sevenDay":{"pct":%s,"resetsAt":"2030-01-02T00:00:00+00:00"}}}]}' "$1" "${3:-2030-01-01T00:00:00+00:00}" "${2:-10.0}" > "$CARE_STATUS_FILE"
}
gate_afk() { mkdir -p "$CARE_DIR"; : > "$CARE_DIR/start-at-afk"; }   # 'care … afk': the shift waits for AFK (standby)
watch_once() { RC=0; OUT=$(CARE_ONCE=1 bash "$WATCH" 2>"$TEST_TMPDIR/err") || RC=$?; }
# CFG-1761: the shift's start says the work mode too — CARE_START, then CARE_MODE; with no mode ever set, the default and that it is one
R_SW="no new agents, sessions do only due items, GPU batch jobs (renders, training) kept running"
START_DEFAULT=$'CARE_START\nCARE_MODE save+warm (default: no mode was ever set) — '"$R_SW"$'; the user\'s words set it (burn tokens / save tokens / keep the GPUs warm / free the GPUs), or afx care mode <burn|save> <warm|cold>'
field() { awk -v n="$1" '{ print $n }' "$CARE_F" 2>/dev/null; }
count() { grep -c -- "$2" <<< "$1" || true; }

# ── standby ──────────────────────────────────────────────────────────────────────
test_armed_starts_at_once() {   # the owner 2026-12-20: "care on means the shift starts from now on"
    setup_env
    arm armed
    watch_once
    assert_eq "$START_DEFAULT" "$OUT" "a plain arming starts the shift at the first poll, AFK off, and says the work mode (out: $OUT; err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq "active" "$(field 1)" "the care file is active"
    assert_file_not_exists "$AFK" "AFK stays off"
}
run_test "12a: armed without the afk word → CARE_START at the first poll, no AFK needed" test_armed_starts_at_once

test_standby_silent() {
    setup_env
    arm armed; gate_afk
    session 2001 sess-a "$TEST_TMPDIR/alpha"; sidecar sess-a 95
    status_json 99
    watch_once
    assert_eq "0" "$RC" "the watch runs (err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq "" "$OUT" "standby without a fresh AFK switch-on prints nothing, no session or account event"
    assert_eq "armed" "$(field 1)" "and stays armed"
    local be=0 bp="" bw=""; read -r be bp bw < "$CARE_DIR/beat" 2>/dev/null || true
    assert_eq "1 1" "$(( ${be:-0} >= $(now) - 5 )) $bp" "the heartbeat holds '<epoch> <poll> <pid>' (beat: $be $bp $bw)"
    assert_eq "1" "$([[ "$bw" =~ ^[0-9]+$ ]] && echo 1 || echo 0)" "including the watch's own pid (beat pid: '$bw')"
}
run_test "12: standby ('care … afk', AFK off) is silent and beats" test_standby_silent

test_flock_missing_is_broken() {
    setup_env
    arm armed; touch "$AFK"
    RC=0; OUT=$(CARE_ONCE=1 CARE_FLOCK=/nonexistent/flock bash "$WATCH" 2>&1) || RC=$?
    assert_eq "2" "$RC" "no flock: exit 2 (out: $OUT)"
    assert_eq "CARE_WATCH_BROKEN: flock missing" "$OUT" "on stdout, as its one event"
    assert_file_not_exists "$CARE_DIR/beat" "before it ever beats"
    assert_eq "armed" "$(field 1)" "and nothing is started"
}
run_test "9: no flock → CARE_WATCH_BROKEN, exit 2, no beat" test_flock_missing_is_broken

test_real_afk_on_starts_once() {
    setup_env
    arm armed
    # The client wants some token before it dispatches; `afk on` never calls the API, and the URL is dead.
    AFD_URL="http://127.0.0.1:9" AFD_TOKEN="sandbox-not-a-token" node "$REPO_ROOT/afd/client/afd" afk on >/dev/null 2>&1
    assert_file_exists "$AFK" "the real afd client wrote the AFK flag in the sandbox HOME"
    watch_once
    assert_eq "$START_DEFAULT" "$OUT" "the first AFK switch-on after arming prints exactly one CARE_START (and the mode)"
    assert_eq "active" "$(field 1)" "and the shift is active"
    assert_file_contains "$AFKLOG" "care-active by=watch project=cfg-agent-fleet" "logged by the watch"
    watch_once
    assert_eq "0" "$(count "$OUT" CARE_START)" "a second loop prints no second CARE_START (out: $OUT)"
}
if command -v node >/dev/null 2>&1 && [[ -f "$REPO_ROOT/afd/client/afd" ]]; then
    run_test "13: a real 'afd afk on' starts the shift exactly once" test_real_afk_on_starts_once
else
    skip_test "13: a real 'afd afk on' starts the shift exactly once" "node or afd/client/afd not here"
fi

test_afk_on_before_care_starts_at_once() {
    # CFG-1078 (the owner 2026-11-18): "if care is ordered after afk is already on, care must not wait for afk to start."
    setup_env
    local e; e=$(now)
    arm armed "$e"
    touch -d "@$(( e - 100 ))" "$AFK"
    watch_once
    assert_eq "$START_DEFAULT" "$OUT" "AFK switched on BEFORE 'care' starts the shift at the first poll (out: $OUT)"
    assert_eq "active" "$(field 1)" "the care file is active"
    watch_once
    assert_eq "" "$OUT" "and only once (out: $OUT)"
}
run_test "14: AFK that was on before 'care' starts the shift at once (CFG-1078)" test_afk_on_before_care_starts_at_once

test_afk_off_at_arming_waits() {
    setup_env
    arm armed; gate_afk
    rm -f "$AFK"
    watch_once
    assert_eq "" "$OUT" "AFK off: the shift waits (out: $OUT)"
    assert_eq "armed" "$(field 1)" "it stays armed"
    touch "$AFK"
    watch_once
    assert_eq "$START_DEFAULT" "$OUT" "the next AFK switch-on starts it (out: $OUT)"
}
run_test "14b: with AFK off the shift waits for the next AFK switch-on" test_afk_off_at_arming_waits

test_toggles_never_repeat_start() {
    setup_env
    arm armed; touch "$AFK"
    watch_once
    assert_eq "$START_DEFAULT" "$OUT" "the shift starts"
    local before; before=$(cat "$CARE_F")
    rm -f "$AFK"; watch_once
    assert_eq "" "$OUT" "afk off changes nothing (out: $OUT)"
    touch "$AFK"; watch_once
    assert_eq "" "$OUT" "afk on again prints no second CARE_START (out: $OUT)"
    assert_eq "$before" "$(cat "$CARE_F")" "the care file is unchanged by AFK toggles"
}
run_test "15: later afk off / afk on never repeat CARE_START" test_toggles_never_repeat_start

test_telegram_afk_starts_shift() {
    setup_env
    arm armed
    cat > "$HOME/.local/bin/afd" << 'EOF'
#!/usr/bin/env bash
[[ "$1" == "messages" && -f "$HOME/pending.jsonl" ]] && { cat "$HOME/pending.jsonl"; rm -f "$HOME/pending.jsonl"; }
exit 0
EOF
    chmod +x "$HOME/.local/bin/afd"
    printf '%s\n' '{"id":9,"message":"@cfg afk","timestamp":"t","persona":"Bot"}' > "$HOME/pending.jsonl"
    local tok; tok=$(AFD_MSG_DIR="$HOME/.afd-msgs" bash -c 'source "$1"; afd_route_messages cfg-agent-fleet' _ "$REPO_ROOT/global/hooks/lib-afd-msg.sh")
    assert_eq "afk:on" "$tok" "the real routing switched AFK on from Telegram"
    watch_once
    assert_eq "$START_DEFAULT" "$OUT" "a Telegram-only afk starts the shift"
}
run_test "16: a Telegram-only 'afk' (real afd_route_messages) starts the shift" test_telegram_afk_starts_shift

# ── CARE_OFF and the loop ────────────────────────────────────────────────────────
test_care_gone_prints_off() {
    setup_env
    watch_once
    assert_eq "CARE_OFF 0" "$OUT $RC" "with no care file the watch prints CARE_OFF and exits 0"
    arm armed; gate_afk
    CARE_POLL=1 bash "$WATCH" > "$TEST_TMPDIR/loop.out" 2>&1 &
    local pid=$! i rc=0
    sleep 1.5
    kill -0 "$pid" 2>/dev/null && assert_eq "" "$(cat "$TEST_TMPDIR/loop.out")" "the loop runs silently while armed"
    rm -f "$CARE_F"
    for i in $(seq 1 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
    if kill -0 "$pid" 2>/dev/null; then kill "$pid" 2>/dev/null; fi
    wait "$pid" || rc=$?
    assert_eq "0" "$rc" "the loop exits 0 once 'care off' removed the file"
    assert_eq "CARE_OFF" "$(cat "$TEST_TMPDIR/loop.out")" "after printing CARE_OFF"
    arm active 1700000000
    CARE_POLL=1 bash "$WATCH" > "$TEST_TMPDIR/loop2.out" 2>&1 &
    pid=$!; rc=0
    sleep 1.5
    arm armed "$(now)"     # a new arming replaced the one this watch started under
    for i in $(seq 1 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
    if kill -0 "$pid" 2>/dev/null; then kill "$pid" 2>/dev/null; fi
    wait "$pid" || rc=$?
    assert_eq "0 CARE_OFF" "$rc $(cat "$TEST_TMPDIR/loop2.out")" "a replaced arming ends this watch with CARE_OFF"
}
run_test "17: care file gone (or replaced) → CARE_OFF and exit 0" test_care_gone_prints_off

test_taken_over_is_not_care_off() {
    setup_env
    arm active "$(now)" 50 alpha
    local e; e=$(field 2)
    CARE_POLL=1 bash "$WATCH" > "$TEST_TMPDIR/loop3.out" 2>&1 &
    local pid=$! i rc=0
    sleep 1.5
    printf 'active %s 2002 fleet-care sess-fc 50 alpha\n' "$e" > "$CARE_F"   # care takeover: same shift, new owner
    for i in $(seq 1 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
    if kill -0 "$pid" 2>/dev/null; then kill "$pid" 2>/dev/null; fi
    wait "$pid" || rc=$?
    local out; out=$(cat "$TEST_TMPDIR/loop3.out")
    assert_eq "0" "$rc" "the old caretaker's watch exits 0 after a takeover (measured $rc; out: $out)"
    assert_contains "$out" "CARE_TAKEN_OVER: fleet-care (pid 2002)" "it says who holds the shift now (out: $out)"
    assert_not_contains "$out" "CARE_OFF" "never CARE_OFF: the shift did not end, so the old caretaker must not run §Stop (out: $out)"
}
run_test "17b (CFG-1634): the same shift under a new owner → CARE_TAKEN_OVER, never CARE_OFF" test_taken_over_is_not_care_off

test_rearmed_watch_repeats_nothing() {
    setup_env
    arm active 1700000000 75 alpha delta
    session 2001 sess-a "$TEST_TMPDIR/alpha"; sidecar sess-a 80
    status_json 96
    watch_once
    assert_eq "1 1 1" "$(count "$OUT" '^CARE_CTX_alpha_80$') $(count "$OUT" '^CARE_GONE_delta$') $(count "$OUT" '^CARE_ACCOUNT_AT_96$')" "first loop: CTX, GONE for a scoped project with no session, ACCOUNT (out: $OUT)"
    watch_once
    assert_eq "" "$OUT" "a re-armed watch (new process) repeats nothing"
}
run_test "18: a re-armed watch repeats nothing" test_rearmed_watch_repeats_nothing

test_two_watches_race_one_start() {
    setup_env
    arm armed; touch "$AFK"
    CARE_ONCE=1 CARE_TEST_HOLD=1 bash "$WATCH" > "$TEST_TMPDIR/a.out" 2>&1 &
    local a=$!
    CARE_ONCE=1 CARE_TEST_HOLD=1 bash "$WATCH" > "$TEST_TMPDIR/b.out" 2>&1 &
    local b=$!
    wait "$a" || true; wait "$b" || true
    local all; all=$(cat "$TEST_TMPDIR/a.out" "$TEST_TMPDIR/b.out")
    assert_eq "1" "$(count "$all" '^CARE_START$')" "two watches racing print one CARE_START between them (out: $all)"
    assert_eq "active" "$(field 1)" "and the shift is active"
}
run_test "19: two watches racing → one CARE_START (flock)" test_two_watches_race_one_start

# Case 20 (the captured Monitor-expiry turn) is a hook test: test-care.sh.

# Finding 3: a `care off` that lands while the watch is between collect and emit must not let the
# old shift print events or recreate its dedupe file. The session's /proc cmdline is a FIFO, so
# collect blocks on it until the test has ended caretaking.
test_no_events_after_care_off_mid_scan() {
    setup_env
    arm active 1700000000
    session 2001 sess-a "$TEST_TMPDIR/alpha"; sidecar sess-a 90
    rm -f "$CARE_PROC/2001/cmdline"; mkfifo "$CARE_PROC/2001/cmdline"
    CARE_ONCE=1 timeout 20 bash "$WATCH" > "$TEST_TMPDIR/w.out" 2>&1 &
    local wpid=$! i
    for i in $(seq 1 50); do [[ -f "$CARE_DIR/beat" ]] && break; sleep 0.1; done
    bash -c 'source "$1"; care_disarm hook' _ "$REPO_ROOT/global/hooks/lib-care.sh" > /dev/null
    assert_file_not_exists "$CARE_F" "care is off while the watch is paused in collect"
    timeout 5 bash -c 'printf "claude\0--x\0" > "$1"' _ "$CARE_PROC/2001/cmdline"   # unblocks the reader
    wait "$wpid" || true
    assert_eq "" "$(cat "$TEST_TMPDIR/w.out")" "the old shift prints no event after care off"
    assert_file_not_exists "$CARE_DIR/seen" "and does not recreate its dedupe file"
}
run_test "3: no event and no dedupe file after a care off mid-scan" test_no_events_after_care_off_mid_scan

# ── active: session events ───────────────────────────────────────────────────────
test_ctx_once_per_session_id() {
    setup_env
    arm active 1700000000
    session 2001 sess-a "$TEST_TMPDIR/alpha"; sidecar sess-a 80
    session 2002 sess-b "$TEST_TMPDIR/bravo"; sidecar sess-b 40
    watch_once
    assert_eq "CARE_CTX_alpha_80" "$OUT" "only the session at or above 75 % is reported; the caretaker's own session never is"
    watch_once
    assert_eq "" "$OUT" "once per session id"
    session 2001 sess-a2 "$TEST_TMPDIR/alpha"; sidecar sess-a2 81
    watch_once
    assert_eq "CARE_CTX_alpha_81" "$OUT" "the same pid with a new session id (after cls) is reported again"
}
run_test "CARE_CTX_<label>_<pct>: once per session id, at the threshold, never the caretaker" test_ctx_once_per_session_id

test_ctx_threshold_from_state() {
    setup_env
    arm active 1700000000 85
    session 2001 sess-a "$TEST_TMPDIR/alpha"; sidecar sess-a 80
    watch_once
    assert_eq "" "$OUT" "80 % is below a stored threshold of 85"
    sidecar sess-a 85
    watch_once
    assert_eq "CARE_CTX_alpha_85" "$OUT" "85 % reaches it"
}
run_test "the CTX threshold is the stored one" test_ctx_threshold_from_state

test_gone_and_back() {
    setup_env
    arm active 1700000000
    session 2001 sess-a "$TEST_TMPDIR/alpha"; sidecar sess-a 10
    session 2002 sess-b "$TEST_TMPDIR/bravo"; sidecar sess-b 10
    watch_once
    assert_eq "" "$OUT" "the first active loop records the live sessions silently"
    rm -rf "${CARE_PROC:?}/2002"
    watch_once
    assert_eq "CARE_GONE_bravo" "$OUT" "a session whose process is gone is reported"
    watch_once
    assert_eq "" "$OUT" "once"
    session 2003 sess-c "$TEST_TMPDIR/bravo"; sidecar sess-c 10
    watch_once
    assert_eq "CARE_BACK_bravo_2003" "$OUT" "and its return, with the new pid"
}
run_test "CARE_GONE_<label> once, CARE_BACK_<label>_<pid> on return" test_gone_and_back

test_scope_restricts_sessions() {
    setup_env
    arm active 1700000000 75 alpha
    session 2001 sess-a "$TEST_TMPDIR/alpha"; sidecar sess-a 80
    session 2002 sess-b "$TEST_TMPDIR/bravo"; sidecar sess-b 95
    watch_once
    assert_eq "CARE_CTX_alpha_80" "$OUT" "a scope restricts the watch to its projects"
    rm -rf "${CARE_PROC:?}/2002"
    watch_once
    assert_eq "" "$OUT" "an unscoped session leaving is not reported"
}
run_test "a stored scope restricts the watched sessions" test_scope_restricts_sessions

# Finding 6: narrowing the scope mid-shift (a new `care <projects>`) forgets the projects that left
# it — no GONE for them, no marks kept; widening it again starts them fresh.
test_scope_narrowed_mid_shift() {
    setup_env
    arm active 1700000000 75 alpha bravo
    session 2001 sess-a "$TEST_TMPDIR/alpha"; sidecar sess-a 10
    session 2002 sess-b "$TEST_TMPDIR/bravo"; sidecar sess-b 10
    watch_once
    assert_eq "" "$OUT" "both scoped sessions are recorded silently"
    arm active 1700000000 75 alpha
    rm -rf "${CARE_PROC:?}/2002"
    watch_once
    assert_eq "" "$OUT" "a project that left the scope is not reported GONE when its session ends (out: $OUT)"
    assert_eq "0" "$(grep -c bravo "$CARE_DIR/seen" || true)" "and its marks are dropped"
    arm active 1700000000 75
    session 2003 sess-c "$TEST_TMPDIR/bravo"; sidecar sess-c 10
    watch_once
    assert_eq "" "$OUT" "widened to every session, a new bravo session is recorded silently, not as BACK (out: $OUT)"
}
run_test "6: a narrowed scope drops the projects that left it, without GONE" test_scope_narrowed_mid_shift

# Re-review N3: a scope change that lands while collect runs must not compare the old scope's
# sessions with the new scope's marks (a spurious GONE now, BACK next loop): emit skips that loop.
test_scope_change_mid_scan_is_skipped() {
    setup_env
    arm active 1700000000 75 alpha bravo
    session 2001 sess-a "$TEST_TMPDIR/alpha"; sidecar sess-a 10
    session 2002 sess-b "$TEST_TMPDIR/bravo"; sidecar sess-b 10
    watch_once
    assert_eq "" "$OUT" "both scoped sessions are recorded silently"
    arm active 1700000000 75 alpha                       # collect runs under this scope…
    rm -f "$CARE_PROC/2001/cmdline" "$CARE_DIR/beat"; mkfifo "$CARE_PROC/2001/cmdline"
    CARE_ONCE=1 timeout 20 bash "$WATCH" > "$TEST_TMPDIR/w.out" 2>&1 &
    local wpid=$! i
    for i in $(seq 1 50); do [[ -f "$CARE_DIR/beat" ]] && break; sleep 0.1; done   # it beats after reading the scope
    arm active 1700000000 75 alpha bravo                 # …and the scope is widened before emit
    timeout 5 bash -c 'printf "claude\0--x\0" > "$1"' _ "$CARE_PROC/2001/cmdline"
    wait "$wpid" || true
    assert_eq "" "$(cat "$TEST_TMPDIR/w.out")" "no spurious GONE for a session the old scope left out"
    rm -f "$CARE_PROC/2001/cmdline"; printf 'claude\0--x\0' > "$CARE_PROC/2001/cmdline"
    watch_once
    assert_eq "" "$OUT" "and no BACK on the next loop (out: $OUT)"
}
run_test "N3: a scope change during collect skips that loop's events" test_scope_change_mid_scan_is_skipped

test_discovery() {
    setup_env
    arm active 1700000000
    mkdir -p "$CARE_CC_DIR/sessions"
    printf '{"pid":2009,"sessionId":"sess-dead","cwd":"/x/dead"}' > "$CARE_CC_DIR/sessions/2009.json"; sidecar sess-dead 99
    session 2004 sess-n "$TEST_TMPDIR/notclaude" "" sleep; sidecar sess-n 99
    session 2005 sess-g "$TEST_TMPDIR/gamma" "$TEST_TMPDIR/profiles/acct2"; sidecar sess-g 90
    session 2006 sess-w "$TEST_TMPDIR/delta/.claude/worktrees/agent-x"; sidecar sess-w 91
    session 2007 sess-bg "$TEST_TMPDIR/echo"; sidecar sess-bg 97
    printf '{"pid":2007,"sessionId":"sess-bg","cwd":"%s","kind":"bg"}' "$TEST_TMPDIR/echo" > "$CARE_CC_DIR/sessions/2007.json"
    session 2008 sess-i "$TEST_TMPDIR/foxtrot"; sidecar sess-i 92
    printf '{"pid":2008,"sessionId":"sess-i","cwd":"%s","kind":"interactive"}' "$TEST_TMPDIR/foxtrot" > "$CARE_CC_DIR/sessions/2008.json"
    # Finding 10: Claude Code's ugrep helpers run as comm claude.exe with argv0 ugrep, and a stale
    # record can carry a pid reused since: argv0 decides, and the record's procStart must be the pid's.
    session 2010 sess-u "$TEST_TMPDIR/golf" "" ugrep; sidecar sess-u 93
    session 2011 sess-r "$TEST_TMPDIR/hotel"; sidecar sess-r 94
    printf '{"pid":2011,"sessionId":"sess-r","cwd":"%s","procStart":"999"}' "$TEST_TMPDIR/hotel" > "$CARE_CC_DIR/sessions/2011.json"
    # CFG-1131: a headless `claude -p` (a voice assistant's brain) writes kind interactive + entrypoint sdk-cli — no terminal
    session 2012 sess-sdk "$TEST_TMPDIR/india"; sidecar sess-sdk 95
    printf '{"pid":2012,"sessionId":"sess-sdk","cwd":"%s","kind":"interactive","entrypoint":"sdk-cli","procStart":"20120"}' "$TEST_TMPDIR/india" > "$CARE_CC_DIR/sessions/2012.json"
    watch_once
    assert_eq "$(printf 'CARE_CTX_delta_91\nCARE_CTX_foxtrot_92\nCARE_CTX_gamma_90')" "$(sort <<< "$OUT")" "a session in another config dir (af --account) is found, a worktree session is labelled by its project; a stale record, a non-claude pid, a non-interactive (bg) session, a ugrep helper, a headless sdk-* process (CFG-1131) and a record whose procStart is another process's are not"
}
run_test "sessions by discovery: own config dirs, worktree labels; stale, helper and non-interactive records ignored" test_discovery

test_transcript_fallback() {
    setup_env
    arm active 1700000000
    session 2001 sess-t "$TEST_TMPDIR/alpha"
    mkdir -p "$CARE_CC_DIR/projects/-x-alpha"
    printf '%s\n' '{"type":"assistant","message":{"usage":{"input_tokens":1000,"cache_read_input_tokens":500000,"cache_creation_input_tokens":0}}}' \
        'not json' \
        '{"type":"assistant","message":{"usage":{"input_tokens":2000,"cache_read_input_tokens":800000,"cache_creation_input_tokens":18000}}}' \
        > "$CARE_CC_DIR/projects/-x-alpha/sess-t.jsonl"
    watch_once
    assert_eq "CARE_CTX_alpha_82" "$OUT" "without a sidecar the last usage in the transcript gives the context % (window 1M)"
}
run_test "context % falls back to the transcript" test_transcript_fallback

test_account_events() {
    setup_env
    arm active 1700000000
    status_json 50
    watch_once
    assert_eq "" "$OUT" "below 95 % nothing"
    status_json 96.4
    watch_once
    assert_eq "CARE_ACCOUNT_AT_96" "$OUT" "the active account at 95 % or more is reported"
    watch_once
    assert_eq "" "$OUT" "once per account"
    status_json 10 97
    CARE_ACCOUNT=spare watch_once
    assert_eq "CARE_ACCOUNT_AT_97" "$OUT" "CARE_ACCOUNT names the account to watch"
    printf 'garbage' > "$CARE_STATUS_FILE"
    watch_once
    assert_eq "CARE_STATUS_UNREADABLE" "$OUT" "an unreadable status file is reported"
    watch_once
    assert_eq "" "$OUT" "once per spell"
    status_json 10; watch_once
    printf '{}' > "$CARE_STATUS_FILE"; watch_once
    assert_eq "CARE_STATUS_UNREADABLE" "$OUT" "a new spell is reported again"
    rm -rf "$(dirname "$CARE_STATUS_FILE")"
    watch_once
    assert_eq "" "$OUT" "no account state at all (no cswap layer) is silent"
}
run_test "CARE_ACCOUNT_AT_<pct> and CARE_STATUS_UNREADABLE" test_account_events

# Finding 1: cswap re-fetches usage every few minutes and resetsAt jitters around the reset second
# (measured 20:59:59.737581 / 21:00:00.322989 / 21:00:00.268301), so the mark is per account only,
# cleared when the account drops below the line again.
test_ultra_dedupe_survives_reset_jitter() {
    setup_env
    arm active 1700000000
    local r n=0
    for r in 2030-01-01T20:59:59.737581+00:00 2030-01-01T21:00:00.322989+00:00 2030-01-01T21:00:00.268301+00:00 2030-01-01T20:59:59.999999+00:00; do
        status_json 96 10 "$r"; watch_once
        n=$(( n + $(count "$OUT" '^CARE_ACCOUNT_AT_96$') ))
    done
    assert_eq "1" "$n" "four re-fetches with a jittering resetsAt report the account once"
    status_json 40 10 2030-01-08T21:00:00.111111+00:00; watch_once
    assert_eq "" "$OUT" "below the line nothing, and the mark is cleared"
    status_json 95 10 2030-01-08T20:59:59.222222+00:00; watch_once
    assert_eq "CARE_ACCOUNT_AT_95" "$OUT" "crossing the line again is reported again"
}
run_test "1: CARE_ACCOUNT_AT once per account despite resetsAt jitter, again after dropping below" test_ultra_dedupe_survives_reset_jitter

# ── active: the 5-hour window (CFG-1335) ─────────────────────────────────────────
# The owner 2026-12-07: "make sure to not get stuck idle when the 5h window recovers". A full 5-hour window
# stops every session with a 429; the watch wakes the caretaker once at the first poll after it reset.
R5=1796581800   # a 5-hour reset on a :30 boundary, as Claude Code's windows reset
iso() { printf '%s.%s+00:00' "$(date -u -d "@$1" '+%Y-%m-%dT%H:%M:%S')" "${2:-123456}"; }   # <epoch> [µs]
# status_5h <5h pct|none> [5h reset epoch|none] [µs] — main active (7-day 10 %) with cswap's fiveHour block
status_5h() {
    local fh=""
    mkdir -p "$(dirname "$CARE_STATUS_FILE")"
    if [[ "$1" != none && "${2:-none}" == none ]]; then fh="\"fiveHour\":{\"pct\":$1},"
    elif [[ "$1" != none ]]; then fh="\"fiveHour\":{\"pct\":$1,\"resetsAt\":\"$(iso "$2" "${3:-}")\",\"countdown\":\"x\"},"; fi
    printf '{"schemaVersion":1,"activeAccountNumber":1,"accounts":[{"number":1,"alias":"main","active":true,"usageStatus":"ok","usage":{%s"sevenDay":{"pct":10.0,"resetsAt":"2030-01-01T00:00:00+00:00"}}}]}' "$fh" > "$CARE_STATUS_FILE"
}
# transcript <session id> <limit|plain|resumed|servererr|padded> [config dir] — a transcript with the SHAPE
# Claude Code 2.1.280 writes (measured 2026-12-06, no real text): a usage-limit stop is a synthetic assistant
# line with isApiErrorMessage true, error "rate_limit", apiErrorStatus 429 and quotaLimits.rateLimitType
# "five_hour", followed by bookkeeping lines (system, queue-operation, last-prompt, cost-state).
transcript() {
    local d="${3:-$CARE_CC_DIR}/projects/-x-$1" i
    local user='{"type":"user","message":{"role":"user","content":"fixture prompt"}}'
    local asst='{"type":"assistant","message":{"model":"m","role":"assistant","content":[{"type":"text","text":"fixture"}],"usage":{"input_tokens":10,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}'
    local stop='{"type":"assistant","isSidechain":false,"message":{"model":"<synthetic>","role":"assistant","stop_reason":"stop_sequence","content":[{"type":"text","text":"fixture limit"}],"usage":{"input_tokens":0,"output_tokens":0,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}},"quotaLimits":{"status":"rejected","resetsAt":1796581800,"rateLimitType":"five_hour"},"error":"rate_limit","isApiErrorMessage":true,"apiErrorStatus":429}'
    local serr='{"type":"assistant","message":{"model":"<synthetic>","role":"assistant","content":[{"type":"text","text":"fixture error"}]},"error":"server_error","isApiErrorMessage":true}'
    local book=('{"type":"system","subtype":"informational","level":"notice"}' '{"type":"system","subtype":"turn_duration"}' '{"type":"queue-operation","operation":"enqueue"}' '{"type":"last-prompt"}' '{"type":"cost-state"}')
    mkdir -p "$d"
    case "$2" in
        limit)     printf '%s\n' "$user" "$asst" "$user" "$stop" "${book[@]}" ;;
        plain)     printf '%s\n' "$user" "$stop" "${book[@]}" "$user" "$asst" "${book[@]}" ;;
        resumed)   printf '%s\n' "$user" "$stop" "${book[@]}" '{"type":"user","isMeta":true,"message":{"role":"user","content":"fixture resume"}}' ;;
        servererr) printf '%s\n' "$user" "$serr" "${book[@]}" ;;
        padded)    for i in $(seq 1 400); do printf '%s\n' "$asst"; done; printf '%s\n' "$user" "$stop" "${book[@]}" ;;
    esac > "$d/$1.jsonl"
}
seen_count() { count "$(cat "$CARE_DIR/seen" 2>/dev/null)" "$1"; }

test_5h_reset_once() {
    setup_env
    arm active 1700000000
    status_5h 97 $(( R5 - 1 )) 737581
    CARE_NOW=$(( R5 - 600 )) watch_once
    assert_eq "" "$OUT" "a full 5-hour window before its reset prints nothing (out: $OUT)"
    status_5h 98 "$R5" 322989            # cswap re-fetched: the same window, resetsAt jittered across the second
    CARE_NOW=$(( R5 + 30 )) watch_once
    assert_eq "" "$OUT" "within CARE_5H_GRACE (60 s) of the reset nothing yet (out: $OUT)"
    CARE_NOW=$(( R5 + 61 )) watch_once
    assert_eq "CARE_5H_RESET" "$OUT" "the first poll after reset + grace prints one CARE_5H_RESET, no session stopped (rc $RC, err: $(cat "$TEST_TMPDIR/err"))"
    CARE_NOW=$(( R5 + 200 )) watch_once
    assert_eq "" "$OUT" "a re-armed watch (new process) never repeats it for that window (out: $OUT)"
    assert_eq "0" "$(seen_count "^5h full")" "the window's mark is flipped to done, not left full (seen: $(cat "$CARE_DIR/seen"))"
}
run_test "CARE_5H_RESET: a full 5-hour window → one event after its reset, never repeated (jitter-proof)" test_5h_reset_once

test_5h_below_line_and_knobs() {
    setup_env
    arm active 1700000000
    status_5h 94 "$R5"
    CARE_NOW=$(( R5 - 60 )) watch_once; CARE_NOW=$(( R5 + 120 )) watch_once
    assert_eq "" "$OUT" "a window below CARE_5H_PCT (95) prints nothing at its reset (out: $OUT)"
    status_5h 85 $(( R5 + 18000 ))
    CARE_NOW=$(( R5 + 17000 )) CARE_5H_PCT=80 watch_once
    CARE_NOW=$(( R5 + 18061 )) CARE_5H_PCT=80 CARE_5H_GRACE=300 watch_once
    assert_eq "" "$OUT" "CARE_5H_GRACE=300 waits longer (out: $OUT)"
    CARE_NOW=$(( R5 + 18301 )) CARE_5H_PCT=80 CARE_5H_GRACE=300 watch_once
    assert_eq "CARE_5H_RESET" "$OUT" "CARE_5H_PCT=80 makes 85 % a full window (out: $OUT)"
}
run_test "CARE_5H_RESET: nothing below the line; CARE_5H_PCT and CARE_5H_GRACE" test_5h_below_line_and_knobs

test_5h_absent_is_silent() {
    setup_env
    arm active 1700000000
    status_json 10
    CARE_NOW=$(( R5 - 60 )) watch_once; CARE_NOW=$(( R5 + 120 )) watch_once
    assert_eq "0||" "$RC|$OUT|$(cat "$TEST_TMPDIR/err")" "an account without fiveHour: no event, no error"
    status_5h 0
    CARE_NOW=$(( R5 + 200 )) watch_once
    assert_eq "0||" "$RC|$OUT|$(cat "$TEST_TMPDIR/err")" "a fiveHour without resetsAt (the idle-window shape cswap writes): no event, no error"
    status_5h 99
    CARE_NOW=$(( R5 + 300 )) watch_once
    assert_eq "0|" "$RC|$OUT" "a full fiveHour without resetsAt cannot be timed: no event"
    status_json 96
    CARE_NOW=$(( R5 + 400 )) watch_once
    assert_eq "CARE_ACCOUNT_AT_96" "$OUT" "the 7-day event is unchanged"
}
run_test "CARE_5H_RESET: an account without a timed fiveHour is silent; the 7-day event is unchanged" test_5h_absent_is_silent

test_5h_stale_after_reset() {
    setup_env
    arm active 1700000000
    status_5h 99 "$R5"                    # cswap has not re-fetched since the reset
    CARE_NOW=$(( R5 + 300 )) watch_once
    assert_eq "CARE_5H_RESET" "$OUT" "a stale file still showing the full window after its reset: the clock decides (out: $OUT)"
    CARE_NOW=$(( R5 + 420 )) watch_once
    assert_eq "" "$OUT" "once (out: $OUT)"
}
run_test "CARE_5H_RESET: a status file still stale after the reset" test_5h_stale_after_reset

test_5h_refreshed_after_mark() {
    setup_env
    arm active 1700000000
    status_5h 97 "$R5"
    CARE_NOW=$(( R5 - 60 )) watch_once
    status_5h 2 $(( R5 + 18000 ))         # re-fetched into the new window before the watch polled again
    CARE_NOW=$(( R5 + 90 )) watch_once
    assert_eq "CARE_5H_RESET" "$OUT" "the mark recorded before the reset fires though the file shows the new window (out: $OUT)"
    status_5h 97 $(( R5 + 18000 ))        # the next window fills too…
    CARE_NOW=$(( R5 + 17900 )) watch_once
    printf 'garbage' > "$CARE_STATUS_FILE"   # …and the file is unreadable when it resets
    CARE_NOW=$(( R5 + 18090 )) watch_once
    assert_eq "$(printf 'CARE_5H_RESET\nCARE_STATUS_UNREADABLE')" "$(sort <<< "$OUT")" "an unreadable file at the reset still lets the mark fire (out: $OUT)"
}
run_test "CARE_5H_RESET: a file already refreshed (or unreadable) after the mark was recorded" test_5h_refreshed_after_mark

test_5h_lists_limit_stopped_sessions() {
    setup_env
    arm active 1700000000 75 alpha bravo charlie delta echo foxtrot gamma
    session 2001 sess-a "$TEST_TMPDIR/alpha"; sidecar sess-a 10; transcript sess-a limit
    session 2002 sess-b "$TEST_TMPDIR/bravo"; sidecar sess-b 10; transcript sess-b plain
    session 2003 sess-c "$TEST_TMPDIR/charlie"; sidecar sess-c 10; transcript sess-c resumed
    session 2004 sess-d "$TEST_TMPDIR/delta"; sidecar sess-d 10                 # no transcript at all
    session 2005 sess-e "$TEST_TMPDIR/echo"; sidecar sess-e 10; transcript sess-e servererr
    session 2006 sess-f "$TEST_TMPDIR/foxtrot/.claude/worktrees/agent-y"; sidecar sess-f 10; transcript sess-f padded
    session 2007 sess-g "$TEST_TMPDIR/gamma" "$TEST_TMPDIR/profiles/acct2"; sidecar sess-g 10
    transcript sess-g limit "$TEST_TMPDIR/profiles/acct2"                        # an af --account profile
    session 2008 sess-h "$TEST_TMPDIR/hotel"; sidecar sess-h 10; transcript sess-h limit   # outside the scope
    transcript sess-own limit                                                    # the caretaker itself
    status_5h 99 "$R5"
    CARE_NOW=$(( R5 - 60 )) watch_once
    assert_eq "" "$OUT" "before the reset nothing (out: $OUT)"
    CARE_NOW=$(( R5 + 61 )) watch_once
    assert_eq "CARE_5H_RESET alpha foxtrot gamma" "$OUT" "the event lists the watched sessions whose transcript tail ends on a usage-limit stop: not one that ran on after it, was resumed, has no transcript or a non-limit API error, nor one outside the scope or the caretaker"
}
run_test "CARE_5H_RESET <labels>: the watched sessions whose transcript ends on a usage-limit stop" test_5h_lists_limit_stopped_sessions

test_5h_standby_silent() {
    setup_env
    arm armed; gate_afk
    session 2001 sess-a "$TEST_TMPDIR/alpha"; sidecar sess-a 10; transcript sess-a limit
    status_5h 99 "$R5"
    CARE_NOW=$(( R5 - 60 )) watch_once
    CARE_NOW=$(( R5 + 120 )) watch_once
    assert_eq "|armed" "$OUT|$(field 1)" "standby (armed, AFK off) prints no 5-hour event"
    assert_eq "0" "$(seen_count '^5h')" "and records no 5-hour mark"
}
run_test "CARE_5H_RESET: nothing in standby" test_5h_standby_silent

test_5h_marks_pruned() {
    setup_env
    arm active 1700000000
    status_5h 97 "$R5"
    CARE_NOW=$(( R5 - 60 )) watch_once
    assert_eq "1" "$(seen_count "^5h .*main $R5\$")" "a full window leaves one mark for account + reset (seen: $(cat "$CARE_DIR/seen"))"
    CARE_NOW=$(( R5 + 61 )) watch_once
    assert_eq "CARE_5H_RESET" "$OUT" "it fires"
    CARE_NOW=$(( R5 + 6 * 3600 - 60 )) watch_once
    assert_eq "|1" "$OUT|$(seen_count '^5h ')" "within 6 h the done mark stays and the stale file prints nothing"
    CARE_NOW=$(( R5 + 6 * 3600 + 60 )) watch_once
    assert_eq "|0" "$OUT|$(seen_count '^5h ')" "a done mark more than 6 h past its reset is pruned, and the still-stale file is not marked again"
    CARE_NOW=$(( R5 + 7 * 3600 )) watch_once
    assert_eq "" "$OUT" "so the stale file never repeats the event (out: $OUT)"
}
run_test "CARE_5H_RESET: done marks older than 6 h are pruned without a repeat" test_5h_marks_pruned

# ── active: the 7-day window (CFG-1376) ──────────────────────────────────────────
# The owner 2026-12-08 23:1x: "hm you should absolutely not be still waiting..." — the active account's 7-day window refilled
# at 22:00 and nothing woke the caretaker for 74 min. The watch marks every account that is active (or
# named by CARE_ACCOUNT) or at CARE_7D_PCT, and prints CARE_7D_RESET <account> once at the first poll
# CARE_7D_GRACE s after that account's sevenDay.resetsAt, by the clock alone.
R7=1797368400   # a 7-day reset on the hour (2026-12-15T21:00:00Z, the shape of a real account's reset)
sd() {   # <pct> <reset epoch|none> [µs] — one sevenDay block
    if [[ "${2:-none}" == none ]]; then printf '{"pct":%s}' "$1"
    else printf '{"pct":%s,"resetsAt":"%s","countdown":"x"}' "$1" "$(iso "$2" "${3:-}")"; fi
}
# status_7d <main pct> <main reset|none> <spare pct> <spare reset|none> [active: main|spare|none] [µs]
status_7d() {
    local am=true as=false
    case "${5:-main}" in spare) am=false; as=true ;; none) am=false ;; esac
    mkdir -p "$(dirname "$CARE_STATUS_FILE")"
    printf '{"schemaVersion":1,"activeAccountNumber":1,"accounts":[{"number":1,"alias":"main","active":%s,"usageStatus":"ok","usage":{"sevenDay":%s}},{"number":2,"alias":"spare","active":%s,"usageStatus":"ok","usage":{"sevenDay":%s}}]}' \
        "$am" "$(sd "$1" "$2" "${6:-}")" "$as" "$(sd "$3" "$4" "${6:-}")" > "$CARE_STATUS_FILE"
}

test_7d_reset_once_marked_or_active() {
    setup_env
    arm active 1700000000
    status_7d 3 $(( R7 + 86400 )) 97.5 $(( R7 - 1 )) main 870528    # main active and nearly empty; spare full, inactive
    CARE_NOW=$(( R7 - 3600 )) watch_once
    assert_eq "" "$OUT" "before the reset nothing (out: $OUT)"
    assert_eq "1 1" "$(seen_count "^7d full spare $R7\$") $(seen_count "^7d full main $(( R7 + 86400 ))\$")" "both the full inactive account and the active one are marked for their reset, rounded to the minute (seen: $(cat "$CARE_DIR/seen"))"
    status_7d 3 $(( R7 + 86400 )) 98 "$R7" main 322989                # re-fetched: the same window, resetsAt jittered across the second
    CARE_NOW=$(( R7 + 30 )) watch_once
    assert_eq "" "$OUT" "within CARE_7D_GRACE (60 s) of the reset nothing yet (out: $OUT)"
    CARE_NOW=$(( R7 + 61 )) watch_once
    assert_eq "CARE_7D_RESET spare" "$OUT" "the first poll after reset + grace prints one CARE_7D_RESET naming the account (rc $RC, err: $(cat "$TEST_TMPDIR/err"))"
    CARE_NOW=$(( R7 + 300 )) watch_once
    assert_eq "" "$OUT" "a re-armed watch (new process) never repeats it for that window (out: $OUT)"
    assert_eq "0 1" "$(seen_count "^7d full spare") $(seen_count "^7d done spare $R7\$")" "the mark is flipped to done (seen: $(cat "$CARE_DIR/seen"))"
    CARE_NOW=$(( R7 + 86400 + 61 )) watch_once
    assert_eq "CARE_7D_RESET main" "$OUT" "the active account fires at its own reset though it never reached the line (out: $OUT)"
    CARE_NOW=$(( R7 + 86400 + 200 )) watch_once
    assert_eq "" "$OUT" "once (out: $OUT)"
}
run_test "CARE_7D_RESET <account>: a full or active account → one event after its reset, never repeated (jitter-proof)" test_7d_reset_once_marked_or_active

test_7d_unmarked_inactive_is_silent() {
    setup_env
    arm active 1700000000
    status_7d 3 $(( R7 + 86400 )) 50 "$R7"                          # spare: inactive and well below the line
    CARE_NOW=$(( R7 - 60 )) watch_once; CARE_NOW=$(( R7 + 120 )) watch_once
    assert_eq "|0" "$OUT|$(seen_count '^7d .*spare')" "an inactive account below CARE_7D_PCT (95) is neither marked nor reported at its reset (out: $OUT)"
    status_7d 3 $(( R7 + 86400 )) 90 $(( R7 + 7200 ))
    CARE_NOW=$(( R7 + 7000 )) CARE_7D_PCT=90 watch_once
    CARE_NOW=$(( R7 + 7261 )) CARE_7D_PCT=90 watch_once
    assert_eq "CARE_7D_RESET spare" "$OUT" "CARE_7D_PCT=90 makes 90 % a tracked account (out: $OUT)"
    status_7d 3 $(( R7 + 86400 )) 10 $(( R7 + 14400 ))
    CARE_NOW=$(( R7 + 14000 )) CARE_ACCOUNT=spare watch_once
    CARE_NOW=$(( R7 + 14461 )) CARE_7D_GRACE=300 watch_once
    assert_eq "" "$OUT" "CARE_7D_GRACE=300 waits longer (out: $OUT)"
    CARE_NOW=$(( R7 + 14701 )) CARE_7D_GRACE=300 watch_once
    assert_eq "CARE_7D_RESET spare" "$OUT" "an idle account CARE_ACCOUNT names is tracked like the active one (out: $OUT)"
}
run_test "CARE_7D_RESET: nothing for an unmarked inactive account; CARE_7D_PCT, CARE_7D_GRACE, CARE_ACCOUNT" test_7d_unmarked_inactive_is_silent

test_7d_stale_refreshed_unreadable() {
    setup_env
    arm active 1700000000
    status_7d 0 $(( R7 + 86400 )) 99 "$R7"                           # cswap has not re-fetched since spare's reset
    CARE_NOW=$(( R7 + 900 )) watch_once
    assert_eq "CARE_7D_RESET spare" "$OUT" "a stale file still showing the full window after its reset: the clock decides (out: $OUT)"
    CARE_NOW=$(( R7 + 1000 )) watch_once
    assert_eq "" "$OUT" "once (out: $OUT)"
    status_7d 0 $(( R7 + 86400 )) 96 $(( R7 + 604800 ))               # the next week fills too…
    CARE_NOW=$(( R7 + 604000 )) watch_once
    status_7d 0 $(( R7 + 86400 )) 0 $(( R7 + 1209600 ))               # …and the file is refreshed into the new window before the watch polls
    CARE_NOW=$(( R7 + 604890 )) watch_once
    assert_eq "CARE_7D_RESET spare" "$OUT" "the mark recorded before the reset fires though the file shows the new window (out: $OUT)"
    status_7d 0 $(( R7 + 86400 )) 97 $(( R7 + 1209600 ))
    CARE_NOW=$(( R7 + 1209000 )) watch_once
    printf 'garbage' > "$CARE_STATUS_FILE"                            # unreadable when it resets
    CARE_NOW=$(( R7 + 1209690 )) watch_once
    assert_eq "$(printf 'CARE_7D_RESET spare\nCARE_STATUS_UNREADABLE')" "$(sort <<< "$OUT")" "an unreadable file at the reset still lets the mark fire (out: $OUT)"
}
run_test "CARE_7D_RESET: a stale, already-refreshed or unreadable status file after the mark was recorded" test_7d_stale_refreshed_unreadable

test_7d_absent_standby_pruned() {
    setup_env
    arm active 1700000000
    status_7d 50 none 99 none                                         # no resetsAt at all (main below the ULTRA line)
    CARE_NOW=$(( R7 + 120 )) watch_once
    assert_eq "0||" "$RC|$OUT|$(cat "$TEST_TMPDIR/err")" "a sevenDay without resetsAt cannot be timed: no event, no error"
    rm -rf "$(dirname "$CARE_STATUS_FILE")"
    CARE_NOW=$(( R7 + 180 )) watch_once
    assert_eq "0||" "$RC|$OUT|$(cat "$TEST_TMPDIR/err")" "no account state at all (no cswap layer) is silent"
    arm armed; rm -rf "$CARE_DIR"; gate_afk
    status_7d 99 "$R7" 99 "$R7"
    CARE_NOW=$(( R7 - 60 )) watch_once; CARE_NOW=$(( R7 + 120 )) watch_once
    assert_eq "|armed|0" "$OUT|$(field 1)|$(seen_count '^7d')" "standby (armed, AFK off) prints no 7-day event and records no mark"
    arm active 1700000000
    status_7d 50 "$R7" 10 none                                        # the active account, below every line
    CARE_NOW=$(( R7 - 60 )) watch_once
    CARE_NOW=$(( R7 + 61 )) watch_once
    assert_eq "CARE_7D_RESET main" "$OUT" "it fires"
    CARE_NOW=$(( R7 + 6 * 3600 - 60 )) watch_once
    assert_eq "|1" "$OUT|$(seen_count '^7d ')" "within 6 h the done mark stays and the stale file prints nothing"
    CARE_NOW=$(( R7 + 6 * 3600 + 60 )) watch_once
    assert_eq "|0" "$OUT|$(seen_count '^7d ')" "a done mark more than 6 h past its reset is pruned, and the still-stale file is not marked again"
    CARE_NOW=$(( R7 + 7 * 3600 )) watch_once
    assert_eq "" "$OUT" "so the stale file never repeats the event (out: $OUT)"
}
run_test "CARE_7D_RESET: untimed sevenDay and standby are silent; done marks older than 6 h are pruned without a repeat" test_7d_absent_standby_pruned

test_7d_and_5h_same_poll() {
    setup_env
    arm active 1700000000 75 alpha
    session 2001 sess-a "$TEST_TMPDIR/alpha"; sidecar sess-a 10; transcript sess-a limit
    mkdir -p "$(dirname "$CARE_STATUS_FILE")"
    printf '{"schemaVersion":1,"activeAccountNumber":1,"accounts":[{"number":1,"alias":"main","active":true,"usageStatus":"ok","usage":{"fiveHour":{"pct":99,"resetsAt":"%s"},"sevenDay":{"pct":40.0,"resetsAt":"%s"}}}]}' \
        "$(iso "$R7")" "$(iso "$R7")" > "$CARE_STATUS_FILE"
    CARE_NOW=$(( R7 - 60 )) watch_once
    assert_eq "" "$OUT" "before the shared reset nothing (out: $OUT)"
    CARE_NOW=$(( R7 + 61 )) watch_once
    assert_eq "$(printf 'CARE_5H_RESET alpha\nCARE_7D_RESET main')" "$(sort <<< "$OUT")" "a 5-hour and a 7-day window resetting together print one line each, each a whole line for the Monitor (out: $OUT)"
    CARE_NOW=$(( R7 + 200 )) watch_once
    assert_eq "" "$OUT" "neither repeats (out: $OUT)"
}
run_test "CARE_7D_RESET beside CARE_5H_RESET: both windows resetting together print one line each" test_7d_and_5h_same_poll

# ── active: long-idle sessions (CFG-1410) ────────────────────────────────────────
# The owner 2026-12-09: "check for long idling sessions once in a while and then decide if it is better aligned with the
# user to end them or to wake them up". Q-1410-IDLE: 30 min. The session's own record decides, as Claude Code's
# own fleet view does: status "idle" (not busy, not "shell" = idle with a background Bash or Monitor running,
# not "waiting" at a dialog), idle since statusUpdatedAt (ms), else updatedAt for a record without it.
TI=1797000000
# rec <pid> <sid> <cwd> <status> <statusUpdatedAt s|none> [updatedAt s] [config dir] — a live session whose record
# carries the presence fields Claude Code 2.1.280 writes (measured 2026-12-09; ms epochs, waitingFor while waiting)
rec() {
    local pid="$1" sid="$2" cwd="$3" st="$4" su="${5:-none}" up="${6:-}" cfg="${7:-}" f=""
    session "$pid" "$sid" "$cwd" "$cfg"
    [[ "$su" != none ]] && f="$f,\"statusUpdatedAt\":${su}000"
    [[ -n "$up" ]] && f="$f,\"updatedAt\":${up}000"
    [[ "$st" == waiting ]] && f="$f,\"waitingFor\":\"dialog open\""
    printf '{"pid":%s,"sessionId":"%s","cwd":"%s","procStart":"%s","kind":"interactive","entrypoint":"cli","status":"%s"%s}' \
        "$pid" "$sid" "$cwd" "$(( pid * 10 ))" "$st" "$f" > "${cfg:-$CARE_CC_DIR}/sessions/$pid.json"
}

test_idle_repeats_every_period() {   # Q-CFG-IDLE (the owner 2026-12-25): told again every CARE_IDLE_MIN while it stays idle, <min> growing
    setup_env
    arm active 1700000000
    rec 2001 sess-a "$TEST_TMPDIR/alpha" idle "$TI" "$TI"
    CARE_NOW=$(( TI + 29 * 60 + 59 )) watch_once
    assert_eq "" "$OUT" "idle 29 min 59 s is below CARE_IDLE_MIN (30): nothing (out: $OUT)"
    CARE_NOW=$(( TI + 31 * 60 + 5 )) watch_once
    assert_eq "CARE_IDLE_alpha_31 save+warm" "$OUT" "idle 31 min: one line with its whole minutes and the work mode (CFG-1761) (rc $RC, err: $(cat "$TEST_TMPDIR/err"))"
    CARE_NOW=$(( TI + 45 * 60 )) watch_once
    assert_eq "" "$OUT" "45 min: told for this half hour already — a re-armed watch (new process) repeats nothing (out: $OUT)"
    CARE_NOW=$(( TI + 60 * 60 )) watch_once
    assert_eq "CARE_IDLE_alpha_60 save+warm" "$OUT" "60 min, still idle: told again, the minutes growing (out: $OUT)"
    CARE_NOW=$(( TI + 61 * 60 )) watch_once
    assert_eq "" "$OUT" "61 min: not again within the same half hour (out: $OUT)"
    CARE_NOW=$(( TI + 90 * 60 + 30 )) watch_once
    assert_eq "CARE_IDLE_alpha_90 save+warm" "$OUT" "90 min: a third time — the night of 2026-12-25 every session was told once, then never again (out: $OUT)"
    assert_eq "1" "$(seen_count '^idle sess-a ')" "one mark per stretch, carrying the last half hour told (seen: $(cat "$CARE_DIR/seen"))"
    rec 2001 sess-a "$TEST_TMPDIR/alpha" busy $(( TI + 95 * 60 )) $(( TI + 95 * 60 ))
    CARE_NOW=$(( TI + 200 * 60 )) watch_once
    assert_eq "|0" "$OUT|$(seen_count '^idle ')" "a busy session (here a 105-minute turn) prints nothing, and the ended stretch's mark is pruned (seen: $(cat "$CARE_DIR/seen"))"
    rec 2001 sess-a "$TEST_TMPDIR/alpha" idle $(( TI + 201 * 60 )) $(( TI + 201 * 60 ))
    CARE_NOW=$(( TI + 231 * 60 )) watch_once
    assert_eq "CARE_IDLE_alpha_30 save+warm" "$OUT" "idle again after work: a new stretch, reported at exactly 30 min (out: $OUT)"
    rec 2001 sess-a "$TEST_TMPDIR/alpha" idle $(( TI + 240 * 60 )) $(( TI + 240 * 60 ))   # busy between two polls
    CARE_NOW=$(( TI + 275 * 60 )) watch_once
    assert_eq "CARE_IDLE_alpha_35 save+warm" "$OUT" "a turn the watch never saw still ends the stretch: its record's idle-since moved (out: $OUT)"
    rec 2001 sess-a2 "$TEST_TMPDIR/alpha" idle $(( TI + 240 * 60 )) $(( TI + 240 * 60 ))  # cls: same pid, new session id
    CARE_NOW=$(( TI + 276 * 60 )) watch_once
    assert_eq "CARE_IDLE_alpha_36 save+warm" "$OUT" "a new session id is a new stretch (out: $OUT)"
    rm -rf "${CARE_PROC:?}/2001"
    CARE_NOW=$(( TI + 280 * 60 )) watch_once
    assert_eq "CARE_GONE_alpha|0" "$OUT|$(seen_count '^idle ')" "a gone session leaves no idle mark behind (seen: $(cat "$CARE_DIR/seen"))"
}
run_test "CARE_IDLE_<label>_<min>: at CARE_IDLE_MIN and again every CARE_IDLE_MIN while the session stays idle, <min> growing; busy again or a new session id starts a new stretch" test_idle_repeats_every_period

test_idle_which_sessions() {
    setup_env
    arm active 1700000000
    rec 1001 sess-own "$TEST_TMPDIR/cfg-agent-fleet" idle $(( TI - 7200 )) $(( TI - 7200 ))   # the caretaker itself
    rec 2001 sess-a "$TEST_TMPDIR/alpha" waiting $(( TI - 7200 )) $(( TI - 7200 ))            # at a dialog for 2 h
    rec 2002 sess-b "$TEST_TMPDIR/bravo" shell $(( TI - 7200 )) $(( TI - 7200 ))              # a background Bash/Monitor runs
    rec 2003 sess-c "$TEST_TMPDIR/charlie" busy $(( TI - 7200 )) $(( TI - 7200 ))             # a 2-hour turn
    rec 2004 sess-d "$TEST_TMPDIR/delta" idle none                                            # untimed
    rec 2005 sess-e "$TEST_TMPDIR/echo" idle $(( TI + 600 )) $(( TI + 600 ))                  # ahead of the clock
    rec 2006 sess-f "$TEST_TMPDIR/foxtrot" idle none $(( TI - 3600 ))                         # an older CC: updatedAt only
    rec 2007 sess-g "$TEST_TMPDIR/gamma" idle $(( TI - 2400 )) $(( TI - 60 )) "$TEST_TMPDIR/profiles/acct2"
    rec 2008 sess-w "$TEST_TMPDIR/hotel/.claude/worktrees/agent-z" idle $(( TI - 1800 )) $(( TI - 1800 ))
    CARE_NOW=$TI watch_once
    assert_eq "$(printf 'CARE_IDLE_foxtrot_60 save+warm\nCARE_IDLE_gamma_40 save+warm\nCARE_IDLE_hotel_30 save+warm')" "$(sort <<< "$OUT")" "only idle records count: an af --account profile measured from statusUpdatedAt though updatedAt is newer, an older record by its updatedAt, a worktree by its project; never the caretaker, a session at a dialog, one with a background shell, a busy, an untimed or a future one (rc $RC, err: $(cat "$TEST_TMPDIR/err"))"
}
run_test "CARE_IDLE: only the record's own idle; never the caretaker, a dialog, a background shell or an untimed record" test_idle_which_sessions

test_idle_standby_scope_knob() {
    setup_env
    arm armed; gate_afk
    rec 2001 sess-a "$TEST_TMPDIR/alpha" idle $(( TI - 7200 )) $(( TI - 7200 ))
    CARE_NOW=$TI watch_once
    assert_eq "|armed|0" "$OUT|$(field 1)|$(seen_count '^idle ')" "standby (armed, AFK off) prints no idle event and records no mark"
    arm active 1700000000 75 alpha
    rec 2002 sess-b "$TEST_TMPDIR/bravo" idle $(( TI - 7200 )) $(( TI - 7200 ))               # outside the scope
    CARE_IDLE_MIN=45 CARE_NOW=$(( TI - 7200 + 44 * 60 )) watch_once
    assert_eq "" "$OUT" "CARE_IDLE_MIN=45: 44 min is not yet long idle (out: $OUT)"
    CARE_IDLE_MIN=45 CARE_NOW=$(( TI - 7200 + 46 * 60 )) watch_once
    assert_eq "CARE_IDLE_alpha_46 save+warm" "$OUT" "46 min is, and only for the scoped project (out: $OUT)"
}
run_test "CARE_IDLE: silent in standby; the scope and CARE_IDLE_MIN apply" test_idle_standby_scope_knob

test_foreign_watch_refuses() {
    setup_env
    arm armed; touch "$AFK"
    RC=0; OUT=$(CARE_ONCE=1 CARE_CLAUDE_PID=2002 bash "$WATCH" 2>&1) || RC=$?
    assert_eq "3" "$RC" "a watch in a session that is not the caretaker refuses (out: $OUT)"
    assert_contains "$OUT" "CARE_WATCH_FOREIGN" "and says why"
    assert_eq "armed" "$(field 1)" "without starting the shift"
}
run_test "a watch outside the caretaker's session refuses" test_foreign_watch_refuses

test_missing_lib_is_reported() {
    setup_env
    arm armed
    RC=0; OUT=$(CARE_ONCE=1 CARE_LIB="$TEST_TMPDIR/nope.sh" bash "$WATCH" 2>&1) || RC=$?
    assert_eq "2" "$RC" "no lib-care.sh: exit 2 (out: $OUT)"
    assert_contains "$OUT" "CARE_WATCH_BROKEN" "on stdout, so the Monitor shows it"
    # CFG-1467: lib-care-ledger.sh is deployed beside lib-care.sh; a partial deploy without it is BROKEN too
    mkdir -p "$TEST_TMPDIR/libs"
    cp "$REPO_ROOT/global/hooks/lib-care.sh" "$REPO_ROOT/global/hooks/lib-care-match.sh" "$TEST_TMPDIR/libs/"
    RC=0; OUT=$(CARE_ONCE=1 CARE_LIB="$TEST_TMPDIR/libs/lib-care.sh" bash "$WATCH" 2>&1) || RC=$?
    assert_eq "2" "$RC" "lib-care.sh without lib-care-ledger.sh beside it: exit 2 (out: $OUT)"
    assert_contains "$OUT" "CARE_WATCH_BROKEN: lib-care-ledger.sh" "naming the missing lib"
    # CFG-1638: lib-care-restart.sh (the caretaker-driven restarts and `afx care ask`) is deployed beside them too
    cp "$REPO_ROOT/global/hooks/lib-care-ledger.sh" "$TEST_TMPDIR/libs/"
    RC=0; OUT=$(CARE_ONCE=1 CARE_LIB="$TEST_TMPDIR/libs/lib-care.sh" bash "$WATCH" 2>&1) || RC=$?
    assert_eq "2" "$RC" "lib-care.sh without lib-care-restart.sh beside it: exit 2 (out: $OUT)"
    assert_contains "$OUT" "CARE_WATCH_BROKEN: lib-care-restart.sh" "naming the missing lib"
    # CFG-1634 S2: lib-care-peer.sh (the fleet-care-to-fleet-care channel) is deployed beside them too
    cp "$REPO_ROOT/global/hooks/lib-care-restart.sh" "$TEST_TMPDIR/libs/"
    RC=0; OUT=$(CARE_ONCE=1 CARE_LIB="$TEST_TMPDIR/libs/lib-care.sh" bash "$WATCH" 2>&1) || RC=$?
    assert_eq "2" "$RC" "lib-care.sh without lib-care-peer.sh beside it: exit 2 (out: $OUT)"
    assert_contains "$OUT" "CARE_WATCH_BROKEN: lib-care-peer.sh" "naming the missing lib"
    # CFG-1793: lib-care-order.sh (peer orders typed here and confirmed back) is deployed beside them too
    cp "$REPO_ROOT/global/hooks/lib-care-peer.sh" "$TEST_TMPDIR/libs/"
    RC=0; OUT=$(CARE_ONCE=1 CARE_LIB="$TEST_TMPDIR/libs/lib-care.sh" bash "$WATCH" 2>&1) || RC=$?
    assert_eq "2" "$RC" "lib-care.sh without lib-care-order.sh beside it: exit 2 (out: $OUT)"
    assert_contains "$OUT" "CARE_WATCH_BROKEN: lib-care-order.sh" "naming the missing lib"
    # Q-CFG-IDLE: lib-care-idle.sh (the idle sessions and the jobs they wait for) is deployed beside them too
    cp "$REPO_ROOT/global/hooks/lib-care-order.sh" "$TEST_TMPDIR/libs/"
    RC=0; OUT=$(CARE_ONCE=1 CARE_LIB="$TEST_TMPDIR/libs/lib-care.sh" bash "$WATCH" 2>&1) || RC=$?
    assert_eq "2" "$RC" "lib-care.sh without lib-care-idle.sh beside it: exit 2 (out: $OUT)"
    assert_contains "$OUT" "CARE_WATCH_BROKEN: lib-care-idle.sh" "naming the missing lib"
    # CFG-1761: lib-care-mode.sh (the work mode the idle lines and CARE_MODE carry) is deployed beside them too
    cp "$REPO_ROOT/global/hooks/lib-care-idle.sh" "$TEST_TMPDIR/libs/"
    RC=0; OUT=$(CARE_ONCE=1 CARE_LIB="$TEST_TMPDIR/libs/lib-care.sh" bash "$WATCH" 2>&1) || RC=$?
    assert_eq "2" "$RC" "lib-care.sh without lib-care-mode.sh beside it: exit 2 (out: $OUT)"
    assert_contains "$OUT" "CARE_WATCH_BROKEN: lib-care-mode.sh" "naming the missing lib"
    # CFG-171 split (2026-12-28): lib-care-usage.sh (the account / 5-hour / 7-day / ledger events) is deployed beside them too
    cp "$REPO_ROOT"/global/hooks/lib-care-{mode,agentwait,remote}.sh "$TEST_TMPDIR/libs/"
    RC=0; OUT=$(CARE_ONCE=1 CARE_LIB="$TEST_TMPDIR/libs/lib-care.sh" bash "$WATCH" 2>&1) || RC=$?
    assert_eq "2" "$RC" "lib-care.sh without lib-care-usage.sh beside it: exit 2 (out: $OUT)"
    assert_contains "$OUT" "CARE_WATCH_BROKEN: lib-care-usage.sh" "naming the missing lib"
}
run_test "a missing lib-care.sh (or lib-care-ledger.sh, lib-care-restart.sh, lib-care-peer.sh, lib-care-idle.sh, lib-care-mode.sh) is an event, not silence" test_missing_lib_is_reported

# ── active: the work mode (CFG-1761) ─────────────────────────────────────────────
# The owner 2026-12-25: "caretakers must try to keep sessions busy with unattended work from backlog if ordered to burn
# tokens, just as it has to keep the gpus warm if ordered to make good use of compute … for all combinations … a better
# recipe than just letting everything idle." The mode lives in its own file beside ~/.afd-care (every arming wipes the
# state dir); the watch says CARE_MODE at the shift's start and whenever the file changes, once each; the idle lines carry it.
test_mode_at_start_and_on_change() {
    setup_env
    arm armed
    watch_once
    assert_eq "$START_DEFAULT" "$OUT" "the shift's start: CARE_START, then the default mode, said to be one (out: $OUT)"
    watch_once
    assert_eq "" "$OUT" "the next poll repeats nothing (out: $OUT)"
    printf 'burn warm 1797000000 cmd\n' > "$HOME/.afd-care.mode"   # afx care mode burn warm, in any session
    watch_once
    assert_eq "1" "$(wc -l <<< "$OUT")" "a changed mode: one line (out: $OUT)"
    assert_contains "$OUT" "CARE_MODE burn+warm — every idle session gets backlog work, parallel builders allowed, GPU queues kept full; set " "naming the mode and its recipe (out: $OUT)"
    assert_contains "$OUT" " by afx care mode" "and who set it (out: $OUT)"
    assert_eq "1" "$(seen_count '^mode burn+warm$')" "marked, so a re-armed watch repeats nothing (seen: $(cat "$CARE_DIR/seen"))"
    watch_once
    assert_eq "" "$OUT" "once (out: $OUT)"
    printf 'burn cold 1797000100 hook\n' > "$HOME/.afd-care.mode"   # the user's words 'free the GPUs' in some session
    watch_once
    assert_contains "$OUT" "CARE_MODE burn+cold — builders yes, no GPU jobs started; set " "the next change is told (out: $OUT)"
    assert_contains "$OUT" " by the user's words" "(out: $OUT)"
    assert_eq "1|0" "$(seen_count '^mode burn+cold$')|$(seen_count '^mode burn+warm$')" "the old mark replaced (seen: $(cat "$CARE_DIR/seen"))"
    printf 'burn cold 1797000100 hook\n' > "$HOME/.afd-care.mode"   # rewritten, same mode
    watch_once
    assert_eq "" "$OUT" "the same mode written again is no change (out: $OUT)"
}
run_test "CARE_MODE: at the shift's start (the default, said so) and once per change of the mode file" test_mode_at_start_and_on_change

test_mode_set_before_the_shift_and_idle_lines() {
    setup_env
    printf 'save cold 1797000000 cmd\n' > "$HOME/.afd-care.mode"   # set during an earlier shift: it persists
    arm armed
    watch_once
    assert_eq "CARE_START" "$(sed -n 1p <<< "$OUT")" "CARE_START first (out: $OUT)"
    assert_contains "$(sed -n 2p <<< "$OUT")" "CARE_MODE save+cold — only due items and the user's messages, nothing started; set " "then the mode that persisted from before — a fresh shift defaults to the last mode set (out: $OUT)"
    assert_eq "2" "$(wc -l <<< "$OUT")" "(out: $OUT)"
    rec 2001 sess-a "$TEST_TMPDIR/alpha" idle "$TI" "$TI"
    CARE_NOW=$(( TI + 31 * 60 )) watch_once
    assert_eq "CARE_IDLE_alpha_31 save+cold" "$OUT" "under save+cold an idle session is still reported, the line carrying the mode — the recipe (§Work modes) says leave it alone unless a due item exists (out: $OUT)"
    # a fixture already active with a mode file but no CARE_START seen (a watch re-armed after a deploy): told at its first poll
    setup_env; rm -rf "$CARE_DIR"   # a clean state dir: the first part's idle mark would read as told
    printf 'burn warm 1797000000 cmd\n' > "$HOME/.afd-care.mode"
    arm active 1700000000
    rec 2001 sess-a "$TEST_TMPDIR/alpha" idle "$TI" "$TI"
    CARE_NOW=$(( TI + 31 * 60 )) watch_once
    assert_eq "CARE_MODE burn+warm|CARE_IDLE_alpha_31 burn+warm" "$(sed -n 1p <<< "$OUT" | cut -d' ' -f1-2)|$(sed -n 2p <<< "$OUT")" "the mode first, then the idle line with it (out: $OUT)"
    # with no mode file and no start seen, nothing: the default was said at CARE_START, the idle lines carry it
    setup_env; rm -rf "$CARE_DIR" "$HOME/.afd-care.mode"
    arm active 1700000000
    rec 2001 sess-a "$TEST_TMPDIR/alpha" idle "$TI" "$TI"
    CARE_NOW=$(( TI + 31 * 60 )) watch_once
    assert_eq "CARE_IDLE_alpha_31 save+warm" "$OUT" "no mode file, no CARE_MODE line of its own; the idle line names the default (out: $OUT)"
}
run_test "CARE_MODE: a mode set before the shift is the shift's mode; CARE_IDLE lines carry it, under save+cold too" test_mode_set_before_the_shift_and_idle_lines

# ── active: the ledger (CFG-1467) ────────────────────────────────────────────────
# The owner 2026-12-12: "keep a caretaking ledger that tracks caretaking jobs, like a scratchpad that you check with
# a timer … combined with timers that check on other sessions and token limits like the 5h limit". The watch
# reads the `## Ledger` section of the care pending file every poll: CARE_LEDGER_DUE <id> <trigger> once when
# a machine-checkable trigger holds, CARE_LEDGER_OPEN <n> <ids> every CARE_LEDGER_REMIND s (30 min) while any
# item is open.
LEDGER_CMD="$REPO_ROOT/setup/scripts/care-ledger.sh"
epoch() { date -d "$1" +%s; }
ledger() {   # [item lines…] — the caretaker project's care pending file with those ledger items
    mkdir -p "$CARE_LEDGER_DIR/docs"
    { printf '<!-- Action: present -->\n<!-- Work: stage=care; status=open; next=watch; approved=2026-12-12 owner -->\n\n# Care fixture\n\n## Ledger — conditional orders\n'
      (( $# )) && printf '%s\n' "$@"; printf '\n## Log\n- [x] armed\n'; } > "$CARE_LEDGER_DIR/docs/pending-care-2026-12-12.md"
}
no_open() { grep -v '^CARE_LEDGER_OPEN' <<< "$OUT" || true; }

test_ledger_due_at_once() {
    setup_env
    arm active 1700000000
    local tl; tl=$(epoch "2026-12-12 19:00")
    ledger '- L-1 · trigger: at 19:00 2026-12-12 · action: tell alpha the GPU is its · order: owner: in about one hour'
    CARE_NOW=$(( tl - 120 )) watch_once
    assert_eq "CARE_LEDGER_OPEN 1 L-1" "$OUT" "the first poll with an open item reminds the caretaker at once (rc $RC, err: $(cat "$TEST_TMPDIR/err"))"
    CARE_NOW=$tl watch_once
    assert_eq "CARE_LEDGER_DUE L-1 at 19:00 2026-12-12" "$OUT" "at the minute: one DUE line with id and trigger, no second OPEN within 30 min (out: $OUT)"
    CARE_NOW=$(( tl + 120 )) watch_once
    assert_eq "" "$OUT" "once: a re-armed watch (new process) never repeats a DUE (out: $OUT)"
    assert_eq "1" "$(seen_count '^ledger due L-1$')" "the item is remembered as fired (seen: $(cat "$CARE_DIR/seen"))"
    RC=0; CARE_LIB="$REPO_ROOT/global/hooks/lib-care.sh" CARE_NOW=$(( tl + 1830 )) bash "$LEDGER_CMD" done L-1 "told" >/dev/null 2>"$TEST_TMPDIR/err" || RC=$?
    assert_eq "0" "$RC" "afx care ledger done struck the item (err: $(cat "$TEST_TMPDIR/err"))"
    CARE_NOW=$(( tl + 1860 )) watch_once
    assert_eq "" "$OUT" "a struck item is neither due nor open: no OPEN at the 30-minute mark either (out: $OUT)"
    assert_eq "0" "$(seen_count '^ledger ')" "and its marks are pruned (seen: $(cat "$CARE_DIR/seen"))"
}
run_test "CARE_LEDGER_DUE <id> <trigger>: an 'at' item fires once by the clock; a struck item leaves no mark" test_ledger_due_at_once

test_ledger_open_reminder() {
    setup_env
    arm active 1700000000
    local t0=1797000000
    ledger "- L-4 (REACHED 19:00) · trigger: 19:00 or the owner's word · action: check with the owner before long PC jobs" \
           '- L-5 · trigger: primary weekly 97 % (owner 18:26: "pause at 97") · action: PAUSE all work' \
           '- ~~L-2~~ done 18:13 (released) · trigger: at 15:49 2026-12-12 · action: integrate · order: owner: go'
    CARE_NOW=$t0 watch_once
    assert_eq "CARE_LEDGER_OPEN 2 L-4 L-5" "$OUT" "open items with free-text triggers are listed, the struck one is not, and nothing is DUE (out: $OUT)"
    CARE_NOW=$(( t0 + 600 )) watch_once
    assert_eq "" "$OUT" "10 min later nothing (out: $OUT)"
    CARE_NOW=$(( t0 + 1799 )) watch_once
    assert_eq "" "$OUT" "29:59 later nothing (out: $OUT)"
    CARE_NOW=$(( t0 + 1800 )) watch_once
    assert_eq "CARE_LEDGER_OPEN 2 L-4 L-5" "$OUT" "30 min later the reminder again (out: $OUT)"
    CARE_NOW=$(( t0 + 2400 )) CARE_LEDGER_REMIND=600 watch_once
    assert_eq "CARE_LEDGER_OPEN 2 L-4 L-5" "$OUT" "CARE_LEDGER_REMIND sets the interval (out: $OUT)"
    CARE_NOW=$(( t0 + 2500 )) watch_once
    assert_eq "" "$OUT" "free text never fires a DUE, whatever the clock (out: $OUT)"
}
run_test "CARE_LEDGER_OPEN <n> <ids>: every 30 min while items are open; free-text items are listed, never fired" test_ledger_open_reminder

test_ledger_account_triggers() {
    setup_env
    arm active 1700000000
    ledger '- L-1 · trigger: spare 7d >= 97 % · action: move sessions · order: owner: at 97' \
           '- L-2 · trigger: 7d >= 90 % · action: pause · order: owner: pause at 90' \
           '- L-3 · trigger: 5h >= 90 % · action: expect a stop · order: owner: watch the 5h'
    mkdir -p "$(dirname "$CARE_STATUS_FILE")"
    acct() {   # <main 7d> <main 5h> <spare 7d>
        printf '{"schemaVersion":1,"activeAccountNumber":1,"accounts":[{"number":1,"alias":"main","active":true,"usageStatus":"ok","usage":{"fiveHour":{"pct":%s,"resetsAt":"2030-01-01T00:00:00+00:00"},"sevenDay":{"pct":%s,"resetsAt":"2030-01-01T00:00:00+00:00"}}},{"number":2,"alias":"spare","active":false,"usageStatus":"ok","usage":{"sevenDay":{"pct":%s,"resetsAt":"2030-01-02T00:00:00+00:00"}}}]}' "$2" "$1" "$3" > "$CARE_STATUS_FILE"
    }
    acct 64 50 96.9
    CARE_NOW=1797000000 watch_once
    assert_eq "CARE_LEDGER_OPEN 3 L-1 L-2 L-3" "$OUT" "below every line: only the reminder (out: $OUT)"
    acct 64 92.4 97.2
    CARE_NOW=1797000120 watch_once
    assert_eq "$(printf 'CARE_LEDGER_DUE L-1 spare 7d >= 97 %%\nCARE_LEDGER_DUE L-3 5h >= 90 %%')" "$(sort <<< "$OUT")" "an inactive account at its line and the watched account's 5-hour figure fire, the watched 7-day figure (64) does not (out: $OUT)"
    acct 91 92 97
    CARE_NOW=1797000240 watch_once
    assert_eq "CARE_LEDGER_DUE L-2 7d >= 90 %" "$OUT" "the watched account crossing its line fires that item alone; the others fired already (out: $OUT)"
    acct 91 92 97
    CARE_NOW=1797000360 watch_once
    assert_eq "" "$OUT" "nothing repeats (out: $OUT)"
}
run_test "CARE_LEDGER_DUE from the account figures: [acct] 7d >= N % per account, 5h >= N % on the watched account, each once" test_ledger_account_triggers

test_ledger_job_and_resets() {
    setup_env
    arm active 1700000000 75 alpha
    session 2001 sess-a "$TEST_TMPDIR/alpha"; sidecar sess-a 10; transcript sess-a limit
    ledger '- L-1 · trigger: job gate1467 done · action: read its log, then ask the release go · order: owner: ship once green' \
           '- L-2 · trigger: 5h reset · action: resume the builders · order: owner: do not get stuck idle' \
           '- L-3 · trigger: 7d reset spare · action: move sessions back · order: owner: when spare refills'
    mkdir -p "$CARE_JOBS_DIR" "$TEST_TMPDIR/logs"
    local log="$TEST_TMPDIR/logs/gate1467.log"
    printf '%s\n%s.exit\npane 4242 123\n' "$log" "$log" > "$CARE_JOBS_DIR/gate1467.log-path"
    printf '=== Log ===\nrunning, EXIT_CODE: 0 quoted in prose\n' > "$log"
    status_5h 99 "$R5"
    CARE_NOW=$(( R5 - 600 )) watch_once
    assert_eq "" "$(no_open)" "a running job and a full 5-hour window before its reset: nothing due (out: $OUT)"
    printf 'EXIT_CODE: 0\n' >> "$log"
    CARE_NOW=$(( R5 - 480 )) watch_once
    assert_eq "CARE_LEDGER_DUE L-1 job gate1467 done" "$(no_open)" "the log's own EXIT_CODE line: the job item fires (out: $OUT)"
    CARE_NOW=$(( R5 + 61 )) watch_once
    assert_eq "$(printf 'CARE_5H_RESET alpha\nCARE_LEDGER_DUE L-2 5h reset')" "$(no_open | sort)" "the 5-hour reset fires the reset item on the same poll as CARE_5H_RESET (out: $OUT)"
    CARE_NOW=$(( R5 + 180 )) watch_once
    assert_eq "" "$(no_open)" "neither repeats (out: $OUT)"
    status_7d 10 $(( R7 + 86400 )) 99 "$R7"
    CARE_NOW=$(( R7 - 600 )) watch_once
    assert_eq "" "$(no_open)" "the full spare account before its 7-day reset: nothing (out: $OUT)"
    CARE_NOW=$(( R7 + 61 )) watch_once
    assert_eq "$(printf 'CARE_7D_RESET spare\nCARE_LEDGER_DUE L-3 7d reset spare')" "$(no_open | sort)" "the 7-day reset of that account fires its item with CARE_7D_RESET (out: $OUT)"
    CARE_NOW=$(( R7 + 86400 + 61 )) watch_once
    assert_eq "CARE_7D_RESET main" "$(no_open)" "the main account's own reset does not fire an item that names spare, and L-3 fired already (out: $OUT)"
}
run_test "CARE_LEDGER_DUE from events: job <name> done by the tmux-launch record; 5h reset / 7d reset <acct> on the poll the reset fires" test_ledger_job_and_resets

test_ledger_standby_and_absent() {
    setup_env
    arm armed; gate_afk
    ledger '- L-1 · trigger: at 19:00 2026-12-12 · action: x · order: owner: y'
    CARE_NOW=$(epoch "2026-12-13 03:00") watch_once
    assert_eq "|armed|0" "$OUT|$(field 1)|$(seen_count '^ledger')" "standby (armed, AFK off) prints no ledger line and records no mark"
    arm active 1700000000
    rm -rf "$CARE_LEDGER_DIR/docs"
    CARE_NOW=$(epoch "2026-12-13 03:00") watch_once
    assert_eq "0||" "$RC|$OUT|$(cat "$TEST_TMPDIR/err")" "no care pending file at all: silent, no error"
    ledger '- L-1 · trigger: at 19:00 2026-12-12 · action: x · order: owner: y'
    sed -i 's/Action: present/Action: reference/' "$CARE_LEDGER_DIR/docs/pending-care-2026-12-12.md"
    CARE_NOW=$(epoch "2026-12-13 03:00") watch_once
    assert_eq "" "$OUT" "a demoted (reference) care file is a finished shift: its ledger is not read (out: $OUT)"
    mkdir -p "$TEST_TMPDIR/elsewhere/docs"
    cp "$CARE_LEDGER_DIR/docs/pending-care-2026-12-12.md" "$TEST_TMPDIR/elsewhere/docs/pending-care-2026-12-12.md"
    sed -i 's/Action: reference/Action: present/' "$TEST_TMPDIR/elsewhere/docs/pending-care-2026-12-12.md"
    CARE_LEDGER_FILE="$TEST_TMPDIR/elsewhere/docs/pending-care-2026-12-12.md" CARE_NOW=$(epoch "2026-12-13 03:00") watch_once
    assert_eq "$(printf 'CARE_LEDGER_DUE L-1 at 19:00 2026-12-12\nCARE_LEDGER_OPEN 1 L-1')" "$(sort <<< "$OUT")" "CARE_LEDGER_FILE names the ledger file outright (out: $OUT)"
}
run_test "the ledger: silent in standby, without a care pending file, or with a demoted one; CARE_LEDGER_FILE overrides" test_ledger_standby_and_absent

test_idle_carries_ledger_orders() {   # CFG-1801 (fleet-care lrn FC-5 F1): the standing order reaches the caretaker with the idle line
    setup_env
    arm active 1700000000
    ledger '- L-73 · trigger: always · action: alpha never idle: next GPU job · order: owner: max work' \
        '- L-74 · trigger: at 19:00 2099-01-01 · action: beta only · order: owner: y'
    rec 2001 sess-a "$TEST_TMPDIR/alpha" idle "$TI" "$TI"
    CARE_NOW=$(( TI + 31 * 60 )) watch_once
    assert_eq "$(printf '%s\n' "CARE_IDLE_alpha_31 save+warm" "CARE_IDLE_ORDER_alpha L-73: alpha never idle: next GPU job")" \
        "$(grep '^CARE_IDLE' <<< "$OUT")" "the idle line, then alpha's open ledger order; beta's is not shown (out: $OUT) (err: $(cat "$TEST_TMPDIR/err"))"
}
run_test "CARE_IDLE is followed by CARE_IDLE_ORDER_<label> for each open ledger item naming the project (CFG-1801)" test_idle_carries_ledger_orders

# ── active: caretaker-driven restarts and `afx care ask` (CFG-1638) ─────────────
# The owner 2026-12-21: "i would prefer a solution with less token use on each single session. The caretaking project
# should carry the main cognitive load for caretaking mechanics. Also automation would be better than rules as always"
# … "Keep it tiny." No session sends RESTART any more: the watch restarts a watched session itself once it is past the
# stored threshold and its own record has said idle (not busy, not shell, not waiting) for CARE_RESTART_IDLE_MIN
# minutes (15), by the existing route — remote-session.sh <pid> cls-restart --caretaker <caretaker pid> — launched as a
# detached tmux-launch.sh job (CARE_RESTART_LAUNCH stands in for it here), so a cls-restart that runs for minutes never
# blocks the poll. `afx care ask restart` from a session restarts it at its next idle moment; any other ask is one
# CARE_ASK line for the caretaker. Once per session id, never two restarts of one session at once, nothing in standby.
RESTART_LIB="$REPO_ROOT/global/hooks/lib-care-restart.sh"
launcher() {   # the stand-in for tmux-launch.sh: records "<name> <label> --log <log> <command>", writes the log's head, starts no job
    export CARE_RESTART_LAUNCH="$TEST_TMPDIR/launch.sh" LAUNCH_REC="$TEST_TMPDIR/launches"
    cat > "$CARE_RESTART_LAUNCH" << 'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$LAUNCH_REC"
[[ -f "$LAUNCH_REC.fail" ]] && { echo "tmux-launch: no tmux server here" >&2; exit 1; }
name=$1; shift 2; log=""
while [[ $# -gt 1 ]]; do case "$1" in --log) log=$2; shift 2 ;; *) shift ;; esac; done
[[ -n "$log" ]] && printf 'launched %s: %s\n' "$name" "$1" > "$log"
exit 0
EOF
    chmod +x "$CARE_RESTART_LAUNCH"
}
launches() { cat "$LAUNCH_REC" 2>/dev/null; }
nlaunch() { count "$(launches)" 'cls-restart'; }
last_log() { grep -o -- '--log [^ ]*' "$LAUNCH_REC" 2>/dev/null | tail -1 | cut -d' ' -f2; }
job_end() {   # <log> <rc> [last line] — the job ended as tmux-launch records it: the log's EXIT_CODE line and <log>.exit
    [[ -n "${1:-}" ]] || { echo "job_end: no log was launched (launches: $(launches))" >&2; return 1; }   # never a stray .exit in the cwd
    [[ -n "${3:-}" ]] && printf '%s\n' "$3" >> "$1"
    printf 'EXIT_CODE: %s\n' "$2" >> "$1"; printf 'exit %s\n' "$2" > "$1.exit"
}
ask_add() {   # <pid> <project> <sid> <pct> <text> — a request as `afx care ask` queues it (the lib's care_ask_add); prints its id
    bash -c 'source "$1" && source "$2" && care_paths && care_ask_add "${@:3}" && echo "$ASK_ID"' _ "$REPO_ROOT/global/hooks/lib-care.sh" "$RESTART_LIB" "$@"
}

test_restart_past_threshold_once_idle() {
    setup_env; launcher
    arm active 1700000000 75
    rec 2001 sess-a "$TEST_TMPDIR/alpha" idle $(( TI - 1200 )) $(( TI - 1200 )); sidecar sess-a 80   # idle 20 min at 80 %
    CARE_NOW=$TI watch_once
    assert_eq "$(printf 'CARE_CTX_alpha_80\nCARE_RESTARTING_alpha_2001')" "$(sort <<< "$OUT")" "past the threshold and idle 20 min: the CTX line and the restart's launch (rc $RC; err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq "1" "$(nlaunch)" "one job launched (launches: $(launches))"
    assert_contains "$(launches)" "care-restart-alpha-2001 care restart alpha --log $CARE_DIR/care-restart-alpha-2001.log " "named after the session, its log in the care state dir (launches: $(launches))"
    assert_contains "$(launches)" "/remote-session.sh 2001 cls-restart --caretaker 1001" "the existing route — by pid (two sessions of one project would be ambiguous), with the caretaker's pid for the typing gate (launches: $(launches))"
    assert_file_exists "$CARE_DIR/restart.sess-a" "the restart is recorded per session id"
    assert_file_contains "$CARE_DIR/restart.sess-a" "^state=launched$" "as launched (record: $(cat "$CARE_DIR/restart.sess-a"))"
    local log; log=$(last_log)
    CARE_NOW=$(( TI + 120 )) watch_once
    assert_eq "|1" "$OUT|$(nlaunch)" "while the job runs: nothing, and no second launch for the same session (out: $OUT)"
    job_end "$log" 0 "cls-restart done: pid 2001 cleared; startup submitted (confirmed in its transcript)"
    CARE_NOW=$(( TI + 240 )) watch_once
    assert_eq "CARE_RESTARTED_alpha_2001" "$OUT" "the job's exit 0: one CARE_RESTARTED line (out: $OUT)"
    CARE_NOW=$(( TI + 360 )) watch_once
    assert_eq "|1" "$OUT|$(nlaunch)" "once per session id: the same session id is never restarted again (out: $OUT)"
    # after the cls the pid runs on with a new session id: a fresh session, restarted again only at the threshold
    rec 2001 sess-a2 "$TEST_TMPDIR/alpha" idle $(( TI - 360 )) $(( TI - 360 )); sidecar sess-a2 10
    CARE_NOW=$(( TI + 480 )) watch_once
    assert_eq "|1" "$OUT|$(nlaunch)" "the new session id at 10 %: nothing (out: $OUT)"
    sidecar sess-a2 90
    CARE_NOW=$(( TI + 600 )) watch_once
    assert_eq "$(printf 'CARE_CTX_alpha_90\nCARE_RESTARTING_alpha_2001')|2" "$(sort <<< "$OUT")|$(nlaunch)" "the new session id at 90 %, idle: restarted again (out: $OUT)"
}
run_test "CFG-1638: past the threshold + idle CARE_RESTART_IDLE_MIN → one cls-restart job per session id; CARE_RESTARTING / CARE_RESTARTED" test_restart_past_threshold_once_idle

test_restart_needs_idle_minutes_and_an_idle_record() {
    setup_env; launcher
    arm active 1700000000 75
    rec 2001 sess-a "$TEST_TMPDIR/alpha" idle $(( TI - 120 )) $(( TI - 120 )); sidecar sess-a 80   # idle 2 min
    rec 2002 sess-b "$TEST_TMPDIR/bravo" busy none; sidecar sess-b 90                            # working
    rec 2003 sess-c "$TEST_TMPDIR/charlie" waiting $(( TI - 7200 )) $(( TI - 7200 )); sidecar sess-c 90   # at a dialog
    rec 2004 sess-d "$TEST_TMPDIR/delta" shell $(( TI - 7200 )) $(( TI - 7200 )); sidecar sess-d 90       # a background Bash/Monitor runs
    rec 2005 sess-e "$TEST_TMPDIR/echo" idle $(( TI - 600 )) $(( TI - 600 )); sidecar sess-e 74           # below the threshold
    CARE_NOW=$TI watch_once
    assert_eq "$(printf 'CARE_CTX_alpha_80\nCARE_CTX_bravo_90\nCARE_CTX_charlie_90\nCARE_CTX_delta_90\nCARE_RESTART_BLOCKED_charlie_2003 status waiting (past the threshold 120 min): a dialog is up (record status waiting); background: no shell child found (a Monitor or a background agent?) — nothing typed, nothing killed\nCARE_RESTART_BLOCKED_delta_2004 status shell (past the threshold 120 min): no transcript to judge the turn by; background: no shell child found (a Monitor or a background agent?) — nothing typed, nothing killed')" "$(sort <<< "$OUT")" "CTX lines, and (CFG-1700) one BLOCKED line each for the 2-hour dialog and the transcript-less shell record past the threshold — no restart: idle 2 min is under 15, busy (untimed) / waiting / shell are not idle, 74 % is under the threshold (out: $OUT)"
    assert_eq "0" "$(nlaunch)" "nothing launched (launches: $(launches))"
    CARE_NOW=$(( TI + 770 )) watch_once
    assert_eq "|0" "$OUT|$(nlaunch)" "idle 14 min 50 s: still nothing — the default is 15 min (the owner's choice) (out: $OUT)"
    CARE_NOW=$(( TI + 780 )) watch_once
    assert_eq "CARE_RESTARTING_alpha_2001|1" "$OUT|$(nlaunch)" "idle 15 min: the restart (out: $OUT)"
    assert_contains "$(launches)" " 2001 cls-restart" "of that session alone (launches: $(launches))"
    rec 2006 sess-f "$TEST_TMPDIR/foxtrot" idle $(( TI - 90 )) $(( TI - 90 )); sidecar sess-f 85          # idle 1.5 min at 85 %
    CARE_RESTART_IDLE_MIN=1 CARE_NOW=$TI watch_once
    assert_eq "$(printf 'CARE_CTX_foxtrot_85\nCARE_RESTARTING_foxtrot_2006')|2" "$(sort <<< "$OUT")|$(nlaunch)" "CARE_RESTART_IDLE_MIN=1 restarts after one idle minute (out: $OUT)"
}
run_test "CFG-1638: no restart under CARE_RESTART_IDLE_MIN idle minutes, for busy / waiting / shell records, or below the threshold" test_restart_needs_idle_minutes_and_an_idle_record

test_restart_failed_final_and_refused_retried() {
    setup_env; launcher
    export CARE_IDLE_MIN=120   # the sessions here sit idle past 30 min: no CARE_IDLE lines among the restart events
    arm active 1700000000 75
    rec 2001 sess-a "$TEST_TMPDIR/alpha" idle $(( TI - 1200 )) $(( TI - 1200 )); sidecar sess-a 80
    CARE_NOW=$TI watch_once
    assert_eq "$(printf 'CARE_CTX_alpha_80\nCARE_RESTARTING_alpha_2001')" "$(sort <<< "$OUT")" "launched (out: $OUT)"
    job_end "$(last_log)" 4 "remote-session: cls-restart step 'cls': NOT typing /clear: the shutdown has not reported done ('Shutdown complete') within 1200s"
    CARE_NOW=$(( TI + 120 )) watch_once
    assert_contains "$OUT" "CARE_RESTART_FAILED_alpha_2001 rc 4: remote-session: cls-restart step 'cls': NOT typing /clear" "exit 4: one FAILED line with the rc and the log's last line (out: $OUT)"
    assert_contains "$OUT" "$CARE_DIR/care-restart-alpha-2001.log" "naming the log (out: $OUT)"
    assert_eq "1" "$(count "$OUT" CARE_RESTART_FAILED)" "once (out: $OUT)"
    CARE_NOW=$(( TI + 240 )) watch_once
    assert_eq "|1" "$OUT|$(nlaunch)" "a session the job touched (rc 4) is never retried by the watch: the caretaker reads the log (out: $OUT)"
    rec 2002 sess-b "$TEST_TMPDIR/bravo" idle $(( TI - 1200 )) $(( TI - 1200 )); sidecar sess-b 85
    CARE_NOW=$(( TI + 360 )) watch_once
    assert_eq "$(printf 'CARE_CTX_bravo_85\nCARE_RESTARTING_bravo_2002')|2" "$(sort <<< "$OUT")|$(nlaunch)" "a second session: launched (out: $OUT)"
    job_end "$(last_log)" 3 "remote-session: refused: the question its hook holds for AFOS is open — nothing typed"
    CARE_NOW=$(( TI + 480 )) watch_once
    assert_contains "$OUT" "CARE_RESTART_FAILED_bravo_2002 rc 3 (refused, nothing typed): remote-session: refused: the question its hook holds" "exit 3 (nothing typed, CFG-1595): one FAILED line (out: $OUT)"
    assert_contains "$OUT" "retried" "saying it is retried (out: $OUT)"
    CARE_NOW=$(( TI + 600 )) watch_once
    assert_eq "|2" "$OUT|$(nlaunch)" "2 min later: not yet (out: $OUT)"
    CARE_NOW=$(( TI + 480 + 600 )) watch_once
    assert_eq "CARE_RESTARTING_bravo_2002|3" "$OUT|$(nlaunch)" "CARE_RESTART_RETRY (600 s) after the refusal, still idle: launched again, no second FAILED (out: $OUT)"
    job_end "$(last_log)" 0
    CARE_NOW=$(( TI + 1200 )) watch_once
    assert_eq "CARE_RESTARTED_bravo_2002" "$OUT" "and this time it went through (out: $OUT)"
    rec 2003 sess-c "$TEST_TMPDIR/charlie" idle $(( TI - 1200 )) $(( TI - 1200 )); sidecar sess-c 80
    touch "$LAUNCH_REC.fail"
    CARE_NOW=$(( TI + 1320 )) watch_once
    assert_eq "$(printf 'CARE_CTX_charlie_80\nCARE_RESTART_FAILED_charlie_2003 launch: tmux-launch: no tmux server here')" "$(sort <<< "$OUT")" "a launcher that fails: FAILED launch, no RESTARTING (out: $OUT)"
    CARE_NOW=$(( TI + 1440 )) watch_once
    assert_eq "|4" "$OUT|$(nlaunch)" "and not tried again for that session id (out: $OUT; launches: $(launches))"
}
run_test "CFG-1638: exit 4 / a failed launch are final per session id; exit 3 (refused, nothing typed) is retried after CARE_RESTART_RETRY" test_restart_failed_final_and_refused_retried

test_ask_lines_and_restart_asks() {
    setup_env; launcher
    arm active 1700000000 75 alpha bravo
    rec 2001 sess-a "$TEST_TMPDIR/alpha" idle $(( TI - 60 )) $(( TI - 60 )); sidecar sess-a 20
    rec 2002 sess-b "$TEST_TMPDIR/bravo" busy none; sidecar sess-b 30
    local id1 id2
    id1=$(CARE_NOW=$(( TI - 100 )) ask_add 2002 bravo sess-b 30 "please boot the Z8 and tell the infra session")
    id2=$(CARE_NOW=$(( TI - 50 )) ask_add 2001 alpha sess-a 20 "early restart")
    assert_eq "1" "$([[ -n "$id1" && -n "$id2" && "$id1" != "$id2" ]] && echo 1 || echo 0)" "two requests, two ids ($id1, $id2)"
    CARE_NOW=$TI watch_once
    assert_eq "$(printf 'CARE_ASK alpha %s (pid 2001, 20 %%) restart — auto: cls-restart at its next idle moment\nCARE_ASK bravo %s (pid 2002, 30 %%): please boot the Z8 and tell the infra session\nCARE_RESTARTING_alpha_2001' "$id2" "$id1")" "$(sort <<< "$OUT")" "one CARE_ASK per request with pid, context and text; the restart request of an idle session is launched at once, under the threshold and without the idle minutes (rc $RC; out: $OUT; err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq "1" "$(nlaunch)" "one job (launches: $(launches))"
    CARE_NOW=$(( TI + 120 )) watch_once
    assert_eq "|1" "$OUT|$(nlaunch)" "the asks are told once; the job runs (out: $OUT)"
    job_end "$(last_log)" 0
    CARE_NOW=$(( TI + 240 )) watch_once
    assert_eq "CARE_RESTARTED_alpha_2001" "$OUT" "the asked restart went through (out: $OUT)"
    rec 2002 sess-b "$TEST_TMPDIR/bravo" idle $(( TI - 600 )) $(( TI - 600 ))
    CARE_NOW=$(( TI + 360 )) watch_once
    assert_eq "|1" "$OUT|$(nlaunch)" "an ask that is not a restart never restarts its session, idle or not (out: $OUT)"
    local id3; id3=$(CARE_NOW=$(( TI + 400 )) ask_add 2002 bravo sess-b 30 "restart the NUC's voice assistant")
    CARE_NOW=$(( TI + 480 )) watch_once
    assert_eq "CARE_ASK bravo $id3 (pid 2002, 30 %): restart the NUC's voice assistant|1" "$OUT|$(nlaunch)" "a request that only mentions a restart is for the caretaker, not an auto-restart (out: $OUT)"
}
run_test "CFG-1638: CARE_ASK <label> <id> once per request; a request that is only 'restart' / 'early restart' is restarted at its next idle moment" test_ask_lines_and_restart_asks

test_ask_from_a_fleet_script_without_a_session() {   # CFG-1699: a start remote-session.sh refused tells the caretaker through the same ask dir
    setup_env; launcher
    arm active 1700000000 75
    rec 2001 sess-a "$TEST_TMPDIR/alpha" idle $(( TI - 60 )) $(( TI - 60 )); sidecar sess-a 20
    local id1 id2 why="start of demo refused: /home/x/demo on z8 is not a git checkout (no .git); registry.md lists it on: host-a"
    id1=$(CARE_NOW=$(( TI - 100 )) ask_add - demo - - "$why")
    id2=$(CARE_NOW=$(( TI - 50 )) ask_add - demo - - "restart")   # a note that reads like a restart request: no session to restart
    CARE_NOW=$TI watch_once
    assert_eq "$(printf 'CARE_ASK demo %s (pid -, - %%): %s\nCARE_ASK demo %s (pid -, - %%): restart' "$id1" "$why" "$id2")" "$(sort <<< "$OUT")" \
        "a note from no session (sid -) is told with its project as the label, pid and context '-' (rc $RC; out: $OUT; err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq "0" "$(nlaunch)" "and launches no restart (launches: $(launches))"
    CARE_NOW=$(( TI + 120 )) watch_once
    assert_eq "" "$OUT" "told once (out: $OUT)"
}
run_test "CFG-1699: a CARE_ASK from no session (sid -) — a refused start — is told once under its project and restarts nothing" test_ask_from_a_fleet_script_without_a_session

test_restart_standby_and_scope() {
    setup_env; launcher
    arm armed; gate_afk
    rec 2001 sess-a "$TEST_TMPDIR/alpha" idle $(( TI - 600 )) $(( TI - 600 )); sidecar sess-a 90
    ask_add 2001 alpha sess-a 90 restart >/dev/null
    CARE_NOW=$TI watch_once
    assert_eq "|armed|0" "$OUT|$(field 1)|$(nlaunch)" "standby: no restart, no CARE_ASK, no launch (out: $OUT)"
    arm active 1700000000 75 bravo
    CARE_NOW=$TI watch_once
    assert_eq "CARE_GONE_bravo|0" "$OUT|$(nlaunch)" "a session outside the scope is never restarted, asked or not (out: $OUT)"
    arm active 1700000000 75
    CARE_NOW=$TI watch_once
    assert_eq "2|1" "$(count "$OUT" 'CARE_RESTARTING_alpha_2001\|CARE_ASK alpha')|$(nlaunch)" "in scope: the ask is told and the restart launched (out: $OUT)"
}
run_test "CFG-1638: nothing in standby or outside the scope" test_restart_standby_and_scope

# ── active: a record that says shell or busy while the turn is over (CFG-1700) ──
# The owner 2026-12-24 17:1x: "report this issue to cfg after the restart; this shouldnt have required my intervention!" — a
# session's handover was pushed and it sat idle from ~16:17, but its record said "shell" for a 22 h old background Bash (an
# open-ended until-loop), so the watch never ran its restart asks (14:08, 15:44). Now the transcript decides (lib-rs-turn.py,
# CFG-1752's one rule, CARE_TURN_PY): a shell record whose last turn has ended is idle — for the asks, the threshold restarts and
# CARE_IDLE (F13) alike — since the transcript's last write; the restart's line names the shell children of the claude pid with
# their ages and kills nothing. A wanted session still mid-turn is told once per stretch as CARE_RESTART_BLOCKED, 15 min in. A
# busy record is never driven: cls-restart's shutdown wait needs a not-busy record, so a Workflow wait is BLOCKED, by hand.
UPTIME=500000   # the fixture /proc's uptime (s); a child's age = uptime - its stat start time / CLK_TCK
tr_path() { echo "$CARE_CC_DIR/projects/-x-$1/$1.jsonl"; }
tr_rows() {   # <sid> <kind>… — a transcript of lib-rs-turn.py's row kinds (test-rs-turn.sh's shapes), no usage, in CARE_CC_DIR
    mkdir -p "$(dirname "$(tr_path "$1")")"
    python3 - "$(tr_path "$1")" "${@:2}" <<'PY'
import json, sys
f, kinds = sys.argv[1], sys.argv[2:]
R = {
  "prompt": {"type": "user", "message": {"role": "user", "content": "run the sweep"}, "origin": {"kind": "human"}},
  "reply": {"type": "assistant", "message": {"role": "assistant", "id": "m1", "content": [{"type": "text", "text": "On it."}]}},
  "workflow": {"type": "assistant", "message": {"role": "assistant", "id": "m2", "content": [{"type": "tool_use", "id": "wf1", "name": "Workflow", "input": {}}]}},
  "bash": {"type": "assistant", "message": {"role": "assistant", "id": "m2", "content": [{"type": "tool_use", "id": "b1", "name": "Bash", "input": {"command": "ls"}}]}},
  "bash-result": {"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "b1", "content": "x"}]}},
  "ended": {"type": "system", "subtype": "turn_duration", "durationMs": 1200, "content": "Turn duration: 1200 ms"},
}
with open(f, "w", encoding="utf-8") as fh:
    for i, k in enumerate(kinds):
        fh.write(json.dumps(dict(R[k], uuid=f"r{i}", timestamp="2026-12-24T16:17:00.000Z")) + "\n")
PY
}
uptime_fx() { printf '%s.00 1.00\n' "$UPTIME" > "$CARE_PROC/uptime"; }
bg_proc() {   # <pid> <ppid> <comm> <age s> — a child of a claude pid in the fixture /proc, started <age> s ago (same stat layout as session)
    local tck; tck=$(getconf CLK_TCK 2>/dev/null || echo 100)
    mkdir -p "$CARE_PROC/$1"
    printf '%s\n' "$3" > "$CARE_PROC/$1/comm"
    printf '%s\0-c\0sleep 1\0' "$3" > "$CARE_PROC/$1/cmdline"
    printf '%s (%s) S %s 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 %s 0 0\n' "$1" "$3" "$2" "$(( (UPTIME - $4) * tck ))" > "$CARE_PROC/$1/stat"
}

test_shell_turn_over_runs_the_asked_restart() {   # the 16:17 case
    setup_env; launcher; uptime_fx
    arm active 1700000000 75
    rec 2001 sess-a "$TEST_TMPDIR/alpha" shell $(( TI - 1800 )) $(( TI - 1800 )); sidecar sess-a 80
    tr_rows sess-a prompt reply ended; touch -d "@$(( TI - 1500 ))" "$(tr_path sess-a)"   # the handover turn ended 25 min ago
    bg_proc 3001 2001 bash $(( 22 * 3600 + 180 ))   # the 22 h old background until-loop that keeps the record on shell
    bg_proc 3002 2001 node 90000                     # an MCP server: no shell, never listed
    bg_proc 3003 2001 bash 5                         # a statusline or hook child: under 30 s, not listed
    local id; id=$(CARE_NOW=$(( TI - 1700 )) ask_add 2001 alpha sess-a 80 restart)
    CARE_NOW=$TI watch_once
    assert_contains "$OUT" "CARE_ASK alpha $id (pid 2001, 80 %) restart — auto" "the ask is told (rc $RC; out: $OUT; err: $(cat "$TEST_TMPDIR/err"))"
    local line; line=$(grep '^CARE_RESTARTING_alpha_2001' <<< "$OUT")
    assert_contains "$line" "CARE_RESTARTING_alpha_2001 record shell, turn over" "the asked restart goes ahead: the record says shell, but the transcript's last turn has ended (out: $OUT)"
    assert_contains "$line" "background: pid 3001 (bash, 22 h 3 min)" "naming the shell child under the claude pid and its age (line: $line)"
    assert_not_contains "$line" "3002" "not the MCP server (line: $line)"
    assert_not_contains "$line" "3003" "nor a child under 30 s (line: $line)"
    assert_contains "$line" "not killed" "and that the watch leaves it running (line: $line)"
    assert_eq "1" "$(nlaunch)" "one cls-restart job (launches: $(launches))"
    assert_contains "$(launches)" " 2001 cls-restart --caretaker 1001" "by the existing route (launches: $(launches))"
    assert_dir_exists "$CARE_PROC/3001" "the background shell was not touched"
    job_end "$(last_log)" 0
    CARE_NOW=$(( TI + 120 )) watch_once
    assert_eq "CARE_RESTARTED_alpha_2001" "$OUT" "and the job went through (out: $OUT)"
}
run_test "CFG-1700: a shell record whose turn is over runs the asked restart, naming the background shell by pid and age, killing nothing" test_shell_turn_over_runs_the_asked_restart

test_shell_turn_over_threshold_restart() {
    setup_env; launcher; uptime_fx
    export CARE_IDLE_MIN=120
    arm active 1700000000 75
    rec 2001 sess-a "$TEST_TMPDIR/alpha" shell $(( TI - 7200 )) $(( TI - 7200 )); sidecar sess-a 80
    tr_rows sess-a prompt reply ended; touch -d "@$(( TI - 600 ))" "$(tr_path sess-a)"   # a Monitor runs; the last turn ended 10 min ago
    CARE_NOW=$TI watch_once
    assert_eq "CARE_CTX_alpha_80|0" "$OUT|$(nlaunch)" "shell, turn over, 10 min since the transcript's last write: the CTX line, no restart yet (out: $OUT)"
    CARE_NOW=$(( TI + 300 )) watch_once
    assert_contains "$OUT" "CARE_RESTARTING_alpha_2001 record shell, turn over" "15 min after the transcript's last write: the threshold restart (out: $OUT)"
    assert_contains "$OUT" "no shell child found" "no shell child under the pid (a Monitor or a background agent): said so (out: $OUT)"
    assert_eq "1" "$(nlaunch)" "one job (launches: $(launches))"
}
run_test "CFG-1700: a shell record whose turn is over is restarted past the threshold after CARE_RESTART_IDLE_MIN since the transcript's last write" test_shell_turn_over_threshold_restart

test_mid_turn_is_blocked_nothing_typed() {
    setup_env; launcher; uptime_fx
    export CARE_IDLE_MIN=120
    arm active 1700000000 75
    rec 2001 sess-a "$TEST_TMPDIR/alpha" shell $(( TI - 3000 )) $(( TI - 3000 )); sidecar sess-a 80
    tr_rows sess-a prompt bash                      # a Bash call still open: the turn is not over
    bg_proc 3001 2001 bash $(( 22 * 3600 + 180 ))
    local id; id=$(CARE_NOW=$(( TI - 300 )) ask_add 2001 alpha sess-a 80 restart)
    CARE_NOW=$TI watch_once
    assert_eq "$(printf 'CARE_ASK alpha %s (pid 2001, 80 %%) restart — auto: cls-restart at its next idle moment\nCARE_CTX_alpha_80' "$id")" "$(sort <<< "$OUT")" "5 min after the ask, mid-turn: the ask and CTX lines only — no restart, no BLOCKED yet (out: $OUT)"
    assert_eq "0" "$(nlaunch)" "nothing launched (launches: $(launches))"
    CARE_NOW=$(( TI + 600 )) watch_once
    local line; line=$(grep '^CARE_RESTART_BLOCKED_alpha_2001' <<< "$OUT")
    assert_contains "$line" "CARE_RESTART_BLOCKED_alpha_2001 status shell (asked 15 min ago): turn not over — a tool call is still running (Bash)" "15 min after the ask and still mid-turn: one BLOCKED line with the record's status and the transcript's reason (out: $OUT)"
    assert_contains "$line" "background: pid 3001 (bash, 22 h 3 min)" "with the shell child and its age (line: $line)"
    assert_contains "$line" "nothing typed, nothing killed" "and what the watch did not do (line: $line)"
    assert_eq "0" "$(nlaunch)" "nothing typed (launches: $(launches))"
    CARE_NOW=$(( TI + 900 )) watch_once
    assert_eq "|0" "$OUT|$(nlaunch)" "once per stretch (out: $OUT)"
    tr_rows sess-a prompt bash bash-result reply ended; touch -d "@$(( TI + 1000 ))" "$(tr_path sess-a)"   # the turn ends
    CARE_NOW=$(( TI + 1020 )) watch_once
    assert_contains "$OUT" "CARE_RESTARTING_alpha_2001 record shell, turn over" "its turn over: the asked restart goes ahead at once (out: $OUT)"
    assert_eq "1" "$(nlaunch)" "one job (launches: $(launches))"
}
run_test "CFG-1700: a wanted session still mid-turn is told once as CARE_RESTART_BLOCKED (status, reason, shell children) and never typed into" test_mid_turn_is_blocked_nothing_typed

test_busy_record_is_never_driven() {
    setup_env; launcher; uptime_fx
    export CARE_IDLE_MIN=120
    arm active 1700000000 75
    rec 2001 sess-a "$TEST_TMPDIR/alpha" busy $(( TI - 1200 )) $(( TI - 1200 )); sidecar sess-a 80   # CFG-1752: only a Workflow runs
    tr_rows sess-a prompt reply workflow
    rec 2002 sess-b "$TEST_TMPDIR/bravo" busy $(( TI - 1200 )) $(( TI - 1200 )); sidecar sess-b 80   # a 20-min tool call past the threshold
    tr_rows sess-b prompt bash; bg_proc 3002 2002 bash 1000
    rec 2003 sess-c "$TEST_TMPDIR/charlie" waiting $(( TI - 1200 )) $(( TI - 1200 )); sidecar sess-c 80   # at a dialog
    rec 2004 sess-d "$TEST_TMPDIR/delta" busy $(( TI - 1200 )) $(( TI - 1200 )); sidecar sess-d 40    # below the threshold, no ask
    tr_rows sess-d prompt bash
    CARE_NOW=$TI watch_once
    assert_eq "0" "$(nlaunch)" "no busy or waiting record is driven (launches: $(launches))"
    local a b c; a=$(grep '^CARE_RESTART_BLOCKED_alpha_2001' <<< "$OUT"); b=$(grep '^CARE_RESTART_BLOCKED_bravo_2002' <<< "$OUT"); c=$(grep '^CARE_RESTART_BLOCKED_charlie_2003' <<< "$OUT")
    assert_contains "$a" "CARE_RESTART_BLOCKED_alpha_2001 status busy (past the threshold 20 min): the turn is over but for a Workflow call" "the Workflow wait is BLOCKED, not driven (out: $OUT)"
    assert_contains "$a" "by hand" "the caretaker's call: cls-restart's shutdown wait needs a not-busy record (line: $a)"
    assert_contains "$b" "CARE_RESTART_BLOCKED_bravo_2002 status busy (past the threshold 20 min): turn not over — a tool call is still running (Bash); background: pid 3002 (bash, 16 min)" "a 20-min turn past the threshold: BLOCKED once, with its shell child (out: $OUT)"
    assert_contains "$c" "CARE_RESTART_BLOCKED_charlie_2003 status waiting (past the threshold 20 min): a dialog is up" "a dialog past the threshold: BLOCKED once (out: $OUT)"
    assert_not_contains "$OUT" "CARE_RESTART_BLOCKED_delta" "below the threshold and unasked, a busy session is nobody's business (out: $OUT)"
    CARE_NOW=$(( TI + 120 )) watch_once
    assert_eq "|0" "$OUT|$(nlaunch)" "once per stretch (out: $OUT)"
    rec 2002 sess-b "$TEST_TMPDIR/bravo" idle $(( TI + 200 )) $(( TI + 200 ))
    CARE_NOW=$(( TI + 1200 )) watch_once
    assert_eq "CARE_RESTARTING_bravo_2002|1" "$OUT|$(nlaunch)" "idle by its record 16 min later: the plain restart line, as before (out: $OUT)"
}
run_test "CFG-1700: a busy or waiting record is never driven — a Workflow wait, a long turn or a dialog past the threshold is BLOCKED once per stretch" test_busy_record_is_never_driven

test_shell_turn_over_is_idle_for_care_idle() {   # F13 (fleet-care lrn round 5, approved 2026-12-23)
    setup_env; uptime_fx
    arm active 1700000000 75
    rec 2001 sess-a "$TEST_TMPDIR/alpha" shell $(( TI - 7200 )) $(( TI - 7200 ))   # a Monitor runs; no sidecar, no usage: context unknown
    tr_rows sess-a prompt reply ended; touch -d "@$(( TI - 31 * 60 ))" "$(tr_path sess-a)"
    rec 2002 sess-b "$TEST_TMPDIR/bravo" shell $(( TI - 7200 )) $(( TI - 7200 ))
    tr_rows sess-b prompt bash; touch -d "@$(( TI - 7200 ))" "$(tr_path sess-b)"       # mid-turn by its transcript
    rec 2003 sess-c "$TEST_TMPDIR/charlie" shell $(( TI - 7200 )) $(( TI - 7200 ))    # no transcript at all
    CARE_NOW=$TI watch_once
    assert_eq "CARE_IDLE_alpha_31 save+warm" "$OUT" "F13: a shell record whose last turn has ended is idle since the transcript's last write; a mid-turn one is not, nor one without a transcript (rc $RC; out: $OUT; err: $(cat "$TEST_TMPDIR/err"))"
    CARE_NOW=$(( TI + 120 )) watch_once
    assert_eq "" "$OUT" "not again within the same half hour (out: $OUT)"
    CARE_NOW=$(( TI + 29 * 60 )) watch_once
    assert_eq "CARE_IDLE_alpha_60 save+warm" "$OUT" "60 min since the transcript's last write: told again (Q-CFG-IDLE; out: $OUT)"
    tr_rows sess-a prompt reply ended; touch -d "@$(( TI + 200 ))" "$(tr_path sess-a)"   # a later turn ended: a new stretch
    CARE_NOW=$(( TI + 200 + 31 * 60 )) watch_once
    assert_eq "CARE_IDLE_alpha_31 save+warm" "$OUT" "a new transcript write starts a new stretch (out: $OUT)"
}
run_test "CFG-1700 F13: CARE_IDLE counts a shell record whose turn is over, idle since the transcript's last write" test_shell_turn_over_is_idle_for_care_idle

# ── active: a finished tmux-launch job of an idle session (Q-CFG-IDLE) ──────────────────────────────
# The owner 2026-12-25 (the Z8 night): cfg ended its turn waiting on tmux-launch gate jobs; their end wrote EXIT_CODE to a log
# nobody read, so cfg was never woken. tmux-launch.sh now records the launching Claude session in the job's .meta (session_id:,
# session_project:); the watch tells the caretaker once per launch when such a job ended while that session sits idle — by the
# jobs record ($CARE_JOBS_DIR/<name>.log-path → the log, <log>.meta, <log>.exit), the end at or after the idle stretch began.
job_rec() {   # <name> <log> [sid] [launch id] — a tmux-launch record, log and .meta as the launcher writes them at a launch (session lines only with a sid)
    mkdir -p "$CARE_JOBS_DIR" "$(dirname "$2")"
    rm -f "$2.exit"   # a launch clears an earlier run's exit file (CFG-1437)
    printf '%s\n%s.exit\npane 4242 123\n' "$2" "$2" > "$CARE_JOBS_DIR/$1.log-path"
    { printf 'session: %s\nstarted: 2026-12-25T03:00:00+01:00\nlaunch_id: %s\ncommand: bash gate.sh\ncaller: 7:bash\n' "$1" "${4:-1766628000000000000-7}"
      [[ -n "${3:-}" ]] && printf 'claude_pid: 2001\nsession_id: %s\nsession_project: alpha\n' "$3"; true; } > "$2.meta"
    printf '=== tmux-launch ===\nSession: %s\n\nrunning\n' "$1" > "$2"
}
job_done_at() {   # <log> <rc> <epoch> — the job ended then: the log's EXIT_CODE line and <log>.exit, both dated
    printf 'EXIT_CODE: %s\n' "$2" >> "$1"; printf 'exit %s\n' "$2" > "$1.exit"; touch -d "@$3" "$1" "$1.exit"
}

test_job_done_for_an_idle_launcher() {
    setup_env
    export CARE_IDLE_MIN=600   # no CARE_IDLE lines among these
    arm active 1700000000 75
    rec 2001 sess-a "$TEST_TMPDIR/alpha" idle $(( TI - 600 )) $(( TI - 600 ))   # idle for 10 min when the job runs
    local log="$TEST_TMPDIR/logs/gate1.log"
    job_rec gate1 "$log" sess-a
    CARE_NOW=$TI watch_once
    assert_eq "" "$OUT" "the job runs: nothing (rc $RC; out: $OUT; err: $(cat "$TEST_TMPDIR/err"))"
    job_done_at "$log" 0 $(( TI + 100 ))
    CARE_NOW=$(( TI + 120 )) watch_once
    assert_eq "CARE_JOB_DONE_alpha_gate1 0 (log $log)" "$OUT" "the job ended while its launcher sits idle: one line with the exit code and the log (out: $OUT)"
    CARE_NOW=$(( TI + 240 )) watch_once
    assert_eq "" "$OUT" "once per launch: a re-armed watch (new process) repeats nothing (out: $OUT)"
    job_rec gate1 "$log" sess-a 1766628999000000000-9   # relaunched under the same name: a new launch
    CARE_NOW=$(( TI + 360 )) watch_once
    assert_eq "" "$OUT" "relaunched and running: nothing (out: $OUT)"
    job_done_at "$log" 3 $(( TI + 400 ))
    CARE_NOW=$(( TI + 480 )) watch_once
    assert_eq "CARE_JOB_DONE_alpha_gate1 3 (log $log)" "$OUT" "the relaunch's end: told once more, with its own exit code (out: $OUT)"
    assert_eq "1" "$(seen_count '^job ')" "the old launch's mark is pruned (seen: $(cat "$CARE_DIR/seen"))"
}
run_test "Q-CFG-IDLE: CARE_JOB_DONE_<label>_<job> <rc> (log <path>) once per launch of a tmux-launch job that ended while the session that launched it sits idle" test_job_done_for_an_idle_launcher

test_job_done_not_for_busy_unknown_or_earlier() {
    setup_env
    export CARE_IDLE_MIN=600
    arm active 1700000000 75
    rec 2001 sess-a "$TEST_TMPDIR/alpha" busy $(( TI - 600 )) $(( TI - 600 )); tr_rows sess-a prompt bash   # mid-turn
    rec 2002 sess-b "$TEST_TMPDIR/bravo" idle $(( TI - 600 )) $(( TI - 600 ))
    rec 2003 sess-c "$TEST_TMPDIR/charlie" idle $(( TI - 600 )) $(( TI - 600 ))
    local L="$TEST_TMPDIR/logs"
    job_rec job-a "$L/a.log" sess-a; job_done_at "$L/a.log" 0 $(( TI - 60 ))       # its launcher is busy
    job_rec job-b "$L/b.log" ""; job_done_at "$L/b.log" 0 $(( TI - 60 ))           # no session id: a launch from a plain shell
    job_rec job-c "$L/c.log" sess-gone; job_done_at "$L/c.log" 0 $(( TI - 60 ))    # its session is gone (or restarted: a new id)
    job_rec job-d "$L/d.log" sess-b; job_done_at "$L/d.log" 0 $(( TI - 900 ))      # ended before bravo's idle stretch began: bravo had a turn since
    job_rec job-e "$L/e.log" sess-own; job_done_at "$L/e.log" 0 $(( TI - 60 ))     # the caretaker's own job
    job_rec job-f "$L/f.log" sess-c                                                 # charlie's, still running
    CARE_NOW=$TI watch_once
    assert_eq "" "$OUT" "nothing for a busy launcher, a job no session launched, a gone session, an end before the idle stretch, the caretaker's own job or a running one (rc $RC; out: $OUT; err: $(cat "$TEST_TMPDIR/err"))"
    rec 2001 sess-a "$TEST_TMPDIR/alpha" idle $(( TI + 300 )) $(( TI + 300 ))   # alpha's turn ended after job-a did: it had its turn to read the log
    CARE_NOW=$(( TI + 420 )) watch_once
    assert_eq "" "$OUT" "a launcher that went idle after its job ended had its turn to read the log: nothing (out: $OUT)"
    job_done_at "$L/f.log" 1 $(( TI + 500 ))
    CARE_NOW=$(( TI + 600 )) watch_once
    assert_eq "CARE_JOB_DONE_charlie_job-f 1 (log $L/f.log)" "$OUT" "charlie's job ending while charlie is idle: told (out: $OUT)"
    arm armed; gate_afk
    job_rec job-g "$L/g.log" sess-c; job_done_at "$L/g.log" 0 $(( TI + 700 ))
    CARE_NOW=$(( TI + 720 )) watch_once
    assert_eq "|armed" "$OUT|$(field 1)" "standby: silent (out: $OUT)"
}
run_test "Q-CFG-IDLE: no CARE_JOB_DONE for a busy launcher, a job without a session id, a gone session, an end before the idle stretch, the caretaker's own job, or in standby" test_job_done_not_for_busy_unknown_or_earlier

test_missing_turn_lib_is_reported() {
    setup_env
    arm active 1700000000
    RC=0; OUT=$(CARE_ONCE=1 CARE_TURN_PY="$TEST_TMPDIR/nope.py" bash "$WATCH" 2>&1) || RC=$?
    assert_eq "2" "$RC" "no lib-rs-turn.py: exit 2 (out: $OUT)"
    assert_contains "$OUT" "CARE_WATCH_BROKEN: lib-rs-turn.py" "naming it, so a shell record never silently stops counting as idle again"
}
run_test "CFG-1700: a missing lib-rs-turn.py is an event, not silence" test_missing_turn_lib_is_reported

# ── active: the fleet-care-to-fleet-care channel (CFG-1634 slice 2 A) ────────────
# Another machine's caretaker sent a message over the key (afos-remote.sh care.peer → care-peer.sh in → the peer dir, which
# lives OUTSIDE ~/.afd-care.d so no arming's care_clear_dir wipes it); the watch surfaces each once as
# CARE_PEER_<kind>_<from> <id> <text…> and marks told= in the file itself, so a re-armed watch (new seen file) repeats
# nothing. Each poll also runs `care-peer.sh retry` for what this machine could not deliver.
PEER_CMD="$REPO_ROOT/setup/scripts/care-peer.sh"
peer_env() {   # the channel's dirs and the hop stand-in in the temp HOME (never ssh)
    export CARE_PEER_DIR="$HOME/.afd-care.peer.d" CARE_PEER_LOG="$HOME/.claude/logs/care-peer.log" CARE_PEER_THIS=wsl
    export CARE_PEER_RUNNER="$TEST_TMPDIR/hop" HOP_REC="$TEST_TMPDIR/hop.calls"
    printf '#!/usr/bin/env bash\nprintf "%%s %%s\\n" "$1" "$2" >> "$HOP_REC"; cat > /dev/null\n[[ -f "$CARE_PEER_RUNNER.down" ]] && exit 255\necho %s\n' \
        "'"'{"ok": true, "rc": 0, "out": "{\"ok\": true}", "err": ""}'"'" > "$CARE_PEER_RUNNER"
    chmod +x "$CARE_PEER_RUNNER"
}
peer_in() { bash "$PEER_CMD" in "$@" >/dev/null 2>&1; }   # a message as the dispatcher delivers it
hops() { local n; n=$(grep -c . "$HOP_REC" 2>/dev/null); echo "${n:-0}"; }

test_peer_message_once_across_armings() {
    setup_env; peer_env
    arm active 1700000000
    peer_in --kind note --id z8-1797000000-7 --from z8 --text "hello from the Z8"
    peer_in --kind going-down --id z8-1797000000-8 --from z8 --text "kernel update" --sessions "alpha bravo" --ordered "reboot the z8 tonight"
    CARE_NOW=$TI watch_once
    assert_eq "$(printf 'CARE_PEER_going-down_z8 z8-1797000000-8 kernel update [sessions: alpha bravo] (ordered: reboot the z8 tonight)\nCARE_PEER_note_z8 z8-1797000000-7 hello from the Z8')" "$(sort <<< "$OUT")" "one line per received message (rc $RC; err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq "told=$TI" "$(grep '^told=' "$CARE_PEER_DIR/in/z8-1797000000-7")" "marked told in the message file"
    CARE_NOW=$(( TI + 120 )) watch_once
    assert_eq "" "$OUT" "the next poll repeats nothing (out: $OUT)"
    arm active 1700000500; rm -f "$CARE_DIR/seen"   # a new arming: care_clear_dir forgot every seen mark
    CARE_NOW=$(( TI + 240 )) watch_once
    assert_eq "" "$OUT" "a new shift's watch repeats nothing either: the mark lives with the message (out: $OUT)"
    assert_file_exists "$CARE_PEER_DIR/in/z8-1797000000-7" "the message survives the re-arming (outside ~/.afd-care.d)"
    peer_in --kind lead-offer --id z8-1797000000-9 --from z8
    CARE_NOW=$(( TI + 360 )) watch_once
    assert_eq "CARE_PEER_lead-offer_z8 z8-1797000000-9" "$OUT" "a message without text is its kind, from and id alone (out: $OUT)"
    assert_eq "0" "$(hops)" "the watch sent nothing: an empty outbox means no hop (hops: $(hops))"
}
run_test "CFG-1634 S2: CARE_PEER_<kind>_<from> <id> <text> once per received message, across re-armings; nothing typed, no hop" test_peer_message_once_across_armings

test_peer_standby_and_retry() {
    setup_env; peer_env
    arm armed; gate_afk
    peer_in --kind note --id z8-1-1 --from z8 --text "early"
    CARE_NOW=$TI watch_once
    assert_eq "|armed" "$OUT|$(field 1)" "standby: the message waits, nothing printed (out: $OUT)"
    assert_eq "" "$(grep '^told=' "$CARE_PEER_DIR/in/z8-1-1")" "and is not marked"
    : > "$CARE_PEER_RUNNER.down"
    RC=0; OUT=$(bash "$PEER_CMD" out z8 note --text "to the Z8" 2>/dev/null) || RC=$?
    assert_eq "5|1" "$RC|$(ls "$CARE_PEER_DIR/out" | wc -l)" "a message this machine could not deliver waits in the outbox (out: $OUT)"
    CARE_NOW=$(( TI + 120 )) watch_once
    assert_eq "|2" "$OUT|$(hops)" "standby: the watch still retries the outbox once per poll, silently (out: $OUT; hops: $(hops))"
    assert_eq "1" "$(ls "$CARE_PEER_DIR/out" | wc -l)" "kept while the machine is down"
    rm -f "$CARE_PEER_RUNNER.down"
    arm active 1700000000
    CARE_NOW=$(( TI + 240 )) watch_once
    assert_eq "CARE_PEER_note_z8 z8-1-1 early|3|0" "$OUT|$(hops)|$(ls "$CARE_PEER_DIR/out" | wc -l)" "the shift starts: the waiting message is told, the outbox delivered by the retry and emptied (out: $OUT)"
    CARE_NOW=$(( TI + 360 )) watch_once
    assert_eq "|3" "$OUT|$(hops)" "an empty outbox: no hop (hops: $(hops))"
}
run_test "CFG-1634 S2: standby prints no peer line; the watch runs care-peer.sh retry once per poll until the outbox is delivered" test_peer_standby_and_retry

# CFG-1634 slice 2 B (design §3): another machine's caretaker asks for a restart of one of THIS machine's sessions —
# `afx care peer <here> restart-request <pid> <project>`. This watch queues it exactly as the session's own
# `afx care ask restart` would (care_ask_add, kind restart): A decides whether, B (this watch, its own gate) decides when.
# Only a live, watched session whose pid AND project match is queued; anything else is told and queues nothing.
test_peer_restart_request_queues_a_restart() {
    setup_env; peer_env; launcher
    arm active 1700000000 75 alpha bravo
    rec 2001 sess-a "$TEST_TMPDIR/alpha" idle $(( TI - 60 )) $(( TI - 60 )); sidecar sess-a 20
    peer_in --kind restart-request --id z8-1797000000-11 --from z8 --text "2001 alpha"
    CARE_NOW=$TI watch_once
    local ask; ask=$(ls "$CARE_DIR/ask" 2>/dev/null | head -1)
    assert_eq "1" "$([[ -n "$ask" ]] && echo 1 || echo 0)" "one restart request queued in the care ask dir (ls: $(ls "$CARE_DIR/ask" 2>/dev/null); err: $(cat "$TEST_TMPDIR/err"))"
    assert_file_contains "$CARE_DIR/ask/$ask" "kind=restart" "as a restart"
    assert_file_contains "$CARE_DIR/ask/$ask" "sid=sess-a" "for alpha's session id"
    assert_file_contains "$CARE_DIR/ask/$ask" "^pct=20$" "with the session's context % alone (the LIVE line's later fields never leak into it, CFG-1700)"
    assert_contains "$OUT" "CARE_PEER_restart-request_z8 z8-1797000000-11 2001 alpha — queued as restart ask $ask" "told once, naming the queued ask (out: $OUT)"
    assert_contains "$OUT" "CARE_RESTARTING_alpha_2001" "and the idle session's restart launched in the same poll (out: $OUT)"
    assert_eq "1" "$(nlaunch)" "one job (launches: $(launches))"
    CARE_NOW=$(( TI + 120 )) watch_once
    assert_eq "1" "$(nlaunch)" "the next poll neither re-queues nor relaunches (out: $OUT; launches: $(launches))"
    assert_eq "1" "$(ls "$CARE_DIR/ask" | wc -l)" "still one ask"
}
run_test "CFG-1634 S2 B: a peer's restart-request '<pid> <project>' of a live watched session queues one restart ask" test_peer_restart_request_queues_a_restart

test_peer_restart_request_refused_cases() {
    setup_env; peer_env; launcher
    arm active 1700000000 75 alpha bravo
    rec 2001 sess-a "$TEST_TMPDIR/alpha" idle $(( TI - 60 )) $(( TI - 60 )); sidecar sess-a 20
    peer_in --kind restart-request --id z8-1-21 --from z8 --text "2001 bravo"      # pid alive, but another project
    peer_in --kind restart-request --id z8-1-22 --from z8 --text "2999 alpha"      # no such pid here
    peer_in --kind restart-request --id z8-1-23 --from z8 --text "restart alpha"   # not '<pid> <project>'
    CARE_NOW=$TI watch_once
    assert_file_not_exists "$CARE_DIR/ask" "nothing queued (ls: $(ls "$CARE_DIR/ask" 2>/dev/null))"
    assert_eq "0" "$(nlaunch)" "nothing launched (launches: $(launches))"
    assert_contains "$OUT" "CARE_PEER_restart-request_z8 z8-1-21 2001 bravo — no live watched session bravo with pid 2001 here; nothing queued" "pid/project mismatch (out: $OUT)"
    assert_contains "$OUT" "CARE_PEER_restart-request_z8 z8-1-22 2999 alpha — no live watched session alpha with pid 2999 here; nothing queued" "unknown pid"
    assert_contains "$OUT" "CARE_PEER_restart-request_z8 z8-1-23 restart alpha — not '<pid> <project>'; nothing queued" "malformed text"
}
run_test "CFG-1634 S2 B: a restart-request whose pid and project do not match one live watched session queues nothing and says why" test_peer_restart_request_refused_cases

# ── CFG-1667 S4: the beat to the server; the fleet's care switch applied to this machine's shift ──
fake_afd() {   # <line the fake prints for every call>
    cat > "$HOME/.local/bin/afd" << EOF
#!/usr/bin/env bash
echo "\$*" >> "\$HOME/afd-argv"
echo "$1"
EOF
    chmod +x "$HOME/.local/bin/afd"
    export CARE_AFD="$HOME/.local/bin/afd"
}
test_fleet_beat_explicit_off_ends_shift() {
    setup_env
    arm active
    fake_afd "lead z8; fleet rev 7: AFK off, DND off, care off, lead z8"
    watch_once
    assert_file_contains "$HOME/afd-argv" "fleet beat --care" "the watch beats to the server as this machine's caretaker"
    assert_file_not_exists "$CARE_F" "an explicit fleet-wide care off ends this machine's shift"
    assert_file_contains "$AFKLOG" "care-off by=fleet" "logged by=fleet"
    assert_contains "$OUT" "CARE_OFF" "the watch reports the end (out: $OUT)"
    unset CARE_AFD
}
run_test "CFG-1667 S4: the watch's beat; an explicit fleet-wide care off ends the shift" test_fleet_beat_explicit_off_ends_shift

test_fleet_beat_never_switched_keeps_shift() {
    setup_env
    arm active
    fake_afd "lead -; fleet rev 0: AFK off, DND off, care off (never switched), lead -"
    watch_once
    assert_file_exists "$CARE_F" "a fleet switch nobody ever used is no verdict: the shift goes on"
    assert_not_contains "$OUT" "CARE_OFF" "…and nothing is reported (out: $OUT)"
    unset CARE_AFD
}
run_test "CFG-1667 S4: a never-switched fleet care leaves the local shift alone" test_fleet_beat_never_switched_keeps_shift

test_fleet_threshold_taken() {
    setup_env
    arm active "" 75
    fake_afd "lead wsl; fleet rev 9: AFK on, DND off, care on (threshold 60 %), lead wsl"
    watch_once
    assert_eq "60" "$(field 6)" "the shift takes the fleet's threshold"
    assert_file_contains "$AFKLOG" "care-threshold by=fleet" "…logged"
    unset CARE_AFD
}
run_test "CFG-1667 S4: the fleet's threshold is taken into the local shift" test_fleet_threshold_taken

test_fleet_no_cli_unchanged() {
    setup_env
    arm active "" 75
    rm -f "$HOME/.local/bin/afd"; unset CARE_AFD
    watch_once
    assert_file_exists "$CARE_F" "no CLI: the local shift is the state, as before"
    assert_eq "75" "$(field 6)" "threshold unchanged"
}
run_test "CFG-1667 S4: without the afd CLI nothing changes" test_fleet_no_cli_unchanged

suite_summary
