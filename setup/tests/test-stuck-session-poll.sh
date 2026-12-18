#!/usr/bin/env bash
# Tests for setup/scripts/stuck-session-poll.sh — CFG-1522: detect stuck sessions (waiting at
# a dialog ≥ STUCK_MIN minutes, or at a usage-limit stop) and send ONE critical Telegram alert
# per waiting stretch per session. Skip questions the AFK relay already sent to Telegram.
source "$(dirname "$0")/test-helpers.sh"

suite_header "stuck-session-poll.sh"

SCRIPT="$REPO_ROOT/setup/scripts/stuck-session-poll.sh"

# _make_session <dir> <pid> <status> <statusUpdatedAt_ms> <cwd> <sessionId> [kind]
# Creates a fake /proc/<pid> and sessions/<pid>.json that stuck-session-poll.sh can discover.
_make_session() {
    local h="$1" pid="$2" status="$3" updated="$4" cwd="$5" sid="$6" kind="${7:-interactive}"
    mkdir -p "$h/proc/$pid" "$h/cc/sessions"
    # a live process: comm = claude, stat field 22 (starttime) = 1000
    # After stripping "pid (comm) ", state is f[0]; starttime is f[19] (field 22 minus 3)
    echo "claude" > "$h/proc/$pid/comm"
    printf 'claude\0--resume\0' > "$h/proc/$pid/cmdline"
    echo "$pid (claude) S 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1000 1 1 1" > "$h/proc/$pid/stat"
    # the session record
    cat > "$h/cc/sessions/$pid.json" <<JSON
{"kind":"$kind","sessionId":"$sid","cwd":"$cwd","status":"$status","statusUpdatedAt":$updated,"procStart":1000}
JSON
}

# _make_transcript <dir> <sessionId> <project> <lines…>
# Creates a fake transcript file (one JSONL line per arg after the third).
_make_transcript() {
    local h="$1" sid="$2" proj="$3"; shift 3
    mkdir -p "$h/cc/projects/$proj"
    local f="$h/cc/projects/$proj/$sid.jsonl"
    printf '' > "$f"
    for line in "$@"; do printf '%s\n' "$line" >> "$f"; done
}

# A usage-limit stop transcript line (Claude Code's synthetic assistant line)
LIMIT_STOP='{"type":"assistant","isApiErrorMessage":true,"error":"rate_limit","apiErrorStatus":429,"quotaLimits":true,"message":{"content":"rate limit"}}'
NORMAL_ASSISTANT='{"type":"assistant","message":{"content":"hello","usage":{"input_tokens":100}}}'

# _setup_env <homedir>: create stubs for afd and remote-session.sh dialog, set vars
_setup_env() {
    local h="$1"
    mkdir -p "$h/bin" "$h/.local/state/cswap-fleet" "$h/afd-msgs"
    # stub afd: logs calls
    cat > "$h/bin/afd" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$HOME/afd.calls"
STUB
    chmod +x "$h/bin/afd"
    # stub remote-session.sh: the dialog verb; controlled by STUB_RS_DIALOG_<pid>
    cat > "$h/bin/remote-session.sh" <<'STUB'
#!/usr/bin/env bash
# remote-session.sh stub for stuck-session-poll tests
pid="$1"; action="$2"
if [ "$action" = "dialog" ]; then
    var="STUB_RS_DIALOG_${pid}"
    out="${!var:-}"
    if [ -n "$out" ]; then echo "$out"; exit 0; fi
    exit 1
fi
exit 1
STUB
    chmod +x "$h/bin/remote-session.sh"
}

# _run <homedir> [VAR=val…] — run the script with all overrides
_run() {
    local h="$1"; shift
    env \
        HOME="$h" \
        STUCK_PROC="$h/proc" \
        STUCK_CC_DIR="$h/cc" \
        STUCK_STATE="$h/.local/state/cswap-fleet/stuck" \
        STUCK_RS="$h/bin/remote-session.sh" \
        AFD_BIN="$h/bin/afd" \
        AFD_MSG_DIR="$h/afd-msgs" \
        "$@" \
        bash "$SCRIPT"
}

# ── Tests ───────────────────────────────────────────────────────────────────

test_waiting_below_threshold() {
    local h="$TEST_TMPDIR/t1"; _setup_env "$h"
    local now=$(($(date +%s) * 1000))
    # waiting for 9 minutes (540 s) — below the default 10-minute threshold
    local updated=$(( now - 540000 ))
    _make_session "$h" 1001 waiting "$updated" "/home/u/myproj" "sid-1001"
    _run "$h" STUCK_NOW="$(( now / 1000 ))"
    assert_file_not_exists "$h/afd.calls" "below threshold: no alert"
}
run_test "waiting 9 min: no alert (below 10-min default)" test_waiting_below_threshold

test_waiting_above_threshold() {
    local h="$TEST_TMPDIR/t2"; _setup_env "$h"
    local now=$(($(date +%s) * 1000))
    # waiting for 11 minutes (660 s)
    local updated=$(( now - 660000 ))
    _make_session "$h" 1002 waiting "$updated" "/home/u/projA" "sid-1002"
    _make_transcript "$h" "sid-1002" "projA" "$NORMAL_ASSISTANT"
    local out; out=$(_run "$h" STUCK_NOW="$(( now / 1000 ))")
    assert_file_exists "$h/afd.calls" "above threshold: alert sent"
    assert_file_contains "$h/afd.calls" "--channel telegram"
    assert_file_contains "$h/afd.calls" "--critical"
    assert_file_contains "$h/afd.calls" "projA"
    assert_contains "$out" "projA"
}
run_test "waiting 11 min: one alert naming the project" test_waiting_above_threshold

# The confidential family (setup/config/fleet-session-confidential.conf: confidential_root) never sends its content to
# Telegram: a stuck session there is named, its dialog / question text is not (session-care.md Run 7, Q-CARE-IVO).
test_confidential_session_named_only() {
    local h="$TEST_TMPDIR/tc"; _setup_env "$h"
    local now=$(($(date +%s) * 1000)) updated
    updated=$(( now - 660000 ))
    mkdir -p "$h/corp/projC"
    printf 'confidential_root=%s\nconfidential_parent=corp\n' "$h/corp" > "$h/confidential.conf"
    _make_session "$h" 1077 waiting "$updated" "$h/corp/projC" "sid-1077"
    _make_transcript "$h" "sid-1077" "projC" "$NORMAL_ASSISTANT"
    _run "$h" STUCK_NOW="$(( now / 1000 ))" STUCK_CONFIDENTIAL_CONF="$h/confidential.conf" \
        STUB_RS_DIALOG_1077="question: SECRET-CORP-TEXT 1. yes 2. no" >/dev/null
    assert_file_exists "$h/afd.calls" "confidential: still alerted"
    assert_file_contains "$h/afd.calls" "projC"
    assert_file_not_contains "$h/afd.calls" "SECRET-CORP-TEXT"
}
run_test "a confidential-family session is alerted by name only, never its dialog text" test_confidential_session_named_only

test_no_re_alert_next_minute() {
    local h="$TEST_TMPDIR/t3"; _setup_env "$h"
    local now=$(($(date +%s) * 1000))
    local updated=$(( now - 660000 ))
    _make_session "$h" 1003 waiting "$updated" "/home/u/projB" "sid-1003"
    _make_transcript "$h" "sid-1003" "projB" "$NORMAL_ASSISTANT"
    _run "$h" STUCK_NOW="$(( now / 1000 ))" >/dev/null
    # Next minute: same session still waiting
    _run "$h" STUCK_NOW="$(( now / 1000 + 60 ))" >/dev/null
    assert_grep_count "$h/afd.calls" "notify" 1 "one alert per waiting stretch, not per minute"
}
run_test "next minute, same waiting stretch: no re-alert" test_no_re_alert_next_minute

test_new_alert_after_answered_then_waiting_again() {
    local h="$TEST_TMPDIR/t4"; _setup_env "$h"
    local now_s=$(date +%s)
    local now_ms=$(( now_s * 1000 ))
    # First: waiting 11 min
    local updated1=$(( now_ms - 660000 ))
    _make_session "$h" 1004 waiting "$updated1" "/home/u/projC" "sid-1004"
    _make_transcript "$h" "sid-1004" "projC" "$NORMAL_ASSISTANT"
    _run "$h" STUCK_NOW="$now_s" >/dev/null
    # Then: answered (status changes to busy/idle)
    _make_session "$h" 1004 busy "$(( now_ms - 300000 ))" "/home/u/projC" "sid-1004"
    _run "$h" STUCK_NOW="$(( now_s + 120 ))" >/dev/null
    # Then: waiting again, 11 min later
    local updated2=$(( now_ms + 120000 ))
    _make_session "$h" 1004 waiting "$updated2" "/home/u/projC" "sid-1004"
    _run "$h" STUCK_NOW="$(( now_s + 120 + 660 ))" >/dev/null
    assert_grep_count "$h/afd.calls" "notify" 2 "answered then waiting again: a new alert"
}
run_test "answered then waiting again: a new alert" test_new_alert_after_answered_then_waiting_again

test_limit_stop_transcript() {
    local h="$TEST_TMPDIR/t5"; _setup_env "$h"
    local now_s=$(date +%s)
    local now_ms=$(( now_s * 1000 ))
    # Session is idle (not waiting), but its transcript ends on a limit stop
    _make_session "$h" 1005 idle "$(( now_ms - 60000 ))" "/home/u/projD" "sid-1005"
    _make_transcript "$h" "sid-1005" "projD" "$NORMAL_ASSISTANT" "$LIMIT_STOP"
    local out; out=$(_run "$h" STUCK_NOW="$now_s")
    assert_file_exists "$h/afd.calls" "limit-stop: alert sent"
    assert_file_contains "$h/afd.calls" "--critical"
    assert_file_contains "$h/afd.calls" "projD"
    assert_contains "$out" "limit"
}
run_test "transcript ends on limit stop: alert naming it" test_limit_stop_transcript

test_afk_relayed_question_skipped() {
    local h="$TEST_TMPDIR/t6"; _setup_env "$h"
    local now_s=$(date +%s)
    local now_ms=$(( now_s * 1000 ))
    local updated=$(( now_ms - 660000 ))
    _make_session "$h" 1006 waiting "$updated" "/home/u/projE" "sid-1006"
    _make_transcript "$h" "sid-1006" "projE" "$NORMAL_ASSISTANT"
    # The AFK relay marker: .waiting/<project> with a live pid (this shell's $$)
    mkdir -p "$h/afd-msgs/.waiting"
    echo "$$ Q-1006" > "$h/afd-msgs/.waiting/projE"
    _run "$h" STUCK_NOW="$now_s" >/dev/null
    assert_file_not_exists "$h/afd.calls" "AFK-relayed question: no alert"
}
run_test "AFK-relayed question: no alert" test_afk_relayed_question_skipped

test_dead_relay_not_skipped() {
    local h="$TEST_TMPDIR/t7"; _setup_env "$h"
    local now_s=$(date +%s)
    local now_ms=$(( now_s * 1000 ))
    local updated=$(( now_ms - 660000 ))
    _make_session "$h" 1007 waiting "$updated" "/home/u/projF" "sid-1007"
    _make_transcript "$h" "sid-1007" "projF" "$NORMAL_ASSISTANT"
    # Dead relay marker: a pid that does not exist
    mkdir -p "$h/afd-msgs/.waiting"
    echo "999999 Q-1007" > "$h/afd-msgs/.waiting/projF"
    local out; out=$(_run "$h" STUCK_NOW="$now_s")
    assert_file_exists "$h/afd.calls" "dead relay: alert sent"
    assert_file_contains "$h/afd.calls" "projF"
}
run_test "dead relay marker: alert still sent" test_dead_relay_not_skipped

test_busy_session_not_alerted() {
    local h="$TEST_TMPDIR/t8"; _setup_env "$h"
    local now_s=$(date +%s)
    local now_ms=$(( now_s * 1000 ))
    _make_session "$h" 1008 busy "$(( now_ms - 900000 ))" "/home/u/projG" "sid-1008"
    _make_transcript "$h" "sid-1008" "projG" "$NORMAL_ASSISTANT"
    _run "$h" STUCK_NOW="$now_s" >/dev/null
    assert_file_not_exists "$h/afd.calls" "busy session: no alert"
}
run_test "busy session: no alert" test_busy_session_not_alerted

test_sdk_session_skipped() {
    local h="$TEST_TMPDIR/t9"; _setup_env "$h"
    local now_s=$(date +%s)
    local now_ms=$(( now_s * 1000 ))
    local updated=$(( now_ms - 660000 ))
    mkdir -p "$h/proc/1009" "$h/cc/sessions"
    echo "claude" > "$h/proc/1009/comm"
    printf 'claude\0--resume\0' > "$h/proc/1009/cmdline"
    echo "1009 (claude) S 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1000 1 1 1" > "$h/proc/1009/stat"
    # SDK entrypoint: not a real session
    cat > "$h/cc/sessions/1009.json" <<JSON
{"kind":"interactive","entrypoint":"sdk-headless","sessionId":"sid-1009","cwd":"/home/u/projH","status":"waiting","statusUpdatedAt":$updated,"procStart":1000}
JSON
    _run "$h" STUCK_NOW="$now_s" >/dev/null
    assert_file_not_exists "$h/afd.calls" "SDK session: no alert"
}
run_test "SDK session (entrypoint sdk-*): skipped" test_sdk_session_skipped

test_dialog_name_in_alert() {
    local h="$TEST_TMPDIR/t10"; _setup_env "$h"
    local now_s=$(date +%s)
    local now_ms=$(( now_s * 1000 ))
    local updated=$(( now_ms - 660000 ))
    _make_session "$h" 1010 waiting "$updated" "/home/u/projI" "sid-1010"
    _make_transcript "$h" "sid-1010" "projI" "$NORMAL_ASSISTANT"
    # Stub remote-session.sh to return a dialog description for this pid
    local out; out=$(STUB_RS_DIALOG_1010="1. Allow  2. Deny" _run "$h" STUCK_NOW="$now_s")
    assert_file_contains "$h/afd.calls" "projI"
    # The alert should include some indication of what waits
    assert_contains "$out" "projI"
}
run_test "alert names the project and what waits" test_dialog_name_in_alert

test_custom_stuck_min() {
    local h="$TEST_TMPDIR/t11"; _setup_env "$h"
    local now_s=$(date +%s)
    local now_ms=$(( now_s * 1000 ))
    # waiting 4 min with STUCK_MIN=3
    local updated=$(( now_ms - 240000 ))
    _make_session "$h" 1011 waiting "$updated" "/home/u/projJ" "sid-1011"
    _make_transcript "$h" "sid-1011" "projJ" "$NORMAL_ASSISTANT"
    local out; out=$(_run "$h" STUCK_MIN=3 STUCK_NOW="$now_s")
    assert_file_exists "$h/afd.calls" "custom STUCK_MIN=3: alert at 4 min"
}
run_test "custom STUCK_MIN=3: alert at 4 min" test_custom_stuck_min

test_no_afd_still_prints() {
    local h="$TEST_TMPDIR/t12"; _setup_env "$h"
    rm "$h/bin/afd"
    local now_s=$(date +%s)
    local now_ms=$(( now_s * 1000 ))
    local updated=$(( now_ms - 660000 ))
    _make_session "$h" 1012 waiting "$updated" "/home/u/projK" "sid-1012"
    _make_transcript "$h" "sid-1012" "projK" "$NORMAL_ASSISTANT"
    local out rc; out=$(_run "$h" STUCK_NOW="$now_s"); rc=$?
    assert_eq "0" "$rc" "no afd: exit 0"
    assert_contains "$out" "projK" "the alert goes to stdout (the timer's journal)"
}
run_test "no afd CLI: alert printed to stdout, exit 0" test_no_afd_still_prints

test_multiple_sessions() {
    local h="$TEST_TMPDIR/t13"; _setup_env "$h"
    local now_s=$(date +%s)
    local now_ms=$(( now_s * 1000 ))
    local updated=$(( now_ms - 660000 ))
    _make_session "$h" 1013 waiting "$updated" "/home/u/proj1" "sid-1013"
    _make_transcript "$h" "sid-1013" "proj1" "$NORMAL_ASSISTANT"
    _make_session "$h" 1014 waiting "$updated" "/home/u/proj2" "sid-1014"
    _make_transcript "$h" "sid-1014" "proj2" "$NORMAL_ASSISTANT"
    local out; out=$(_run "$h" STUCK_NOW="$now_s")
    # One alert covering both sessions (or one per session — both named)
    assert_file_contains "$h/afd.calls" "proj1"
    assert_file_contains "$h/afd.calls" "proj2"
}
run_test "multiple stuck sessions: all named in alert(s)" test_multiple_sessions

suite_summary
