#!/usr/bin/env bash
# Tests for global/hooks/bg-bash-guard.sh — CFG-1748.
#
# A subagent waited on a result with Claude Code's own background Bash (`run_in_background: true`,
# `until [ -s file ]; do sleep …; done`, no timeout). The file never appeared; the loop ran 22 hours,
# kept the parent session's record at status "shell" (which blocked the care watch's restarts,
# CFG-1700) and survived the parent's /clear as an inherited background task. The CLAUDE.md ban on
# run_in_background loses to the Bash tool's own description at the moment of use, so this is a hook.
#
# Contract: a Bash call with run_in_background=true is refused (exit 2, one stderr line) unless its
# first word is `timeout [opts] <duration>` with a duration of 1 s .. 2 h. Foreground calls, calls
# without the field, other tools and malformed payloads pass silently (exit 0, no output); main
# session and subagent payloads (agent_id) are judged alike.
source "$(dirname "$0")/test-helpers.sh"

suite_header "bg-bash-guard.sh (CFG-1748: background Bash needs a bounded timeout)"

HOOK="$REPO_ROOT/global/hooks/bg-bash-guard.sh"
SETTINGS="$REPO_ROOT/setup/config/settings.json"

# payload <command> <bg: true|false|omit> [tool_name] — a PreToolUse JSON in the real shape. PL_AGENT
# adds agent_id + agent_type (the call comes from inside a subagent).
payload() {
    python3 -I - "$1" "$2" "${3:-Bash}" "${PL_AGENT:-}" <<'PY'
import json, sys
cmd, bg, tool, agent = sys.argv[1:5]
ti = {"command": cmd, "description": "test call"}
if bg == "true":
    ti["run_in_background"] = True
elif bg == "false":
    ti["run_in_background"] = False
d = {"session_id": "sess-1748", "transcript_path": "/tmp/t.jsonl", "cwd": "/tmp",
     "permission_mode": "default", "hook_event_name": "PreToolUse", "tool_name": tool, "tool_input": ti}
if agent:
    d["agent_id"], d["agent_type"] = agent, "general-purpose"
print(json.dumps(d))
PY
}

# run_raw <json> — feeds the hook; sets RC, OUT (stdout), ERR (stderr).
run_raw() {
    local errf; errf=$(mktemp "$TEST_TMPDIR/err.XXXXXX")
    RC=0; OUT=$(printf '%s' "$1" | bash "$HOOK" 2>"$errf") || RC=$?
    ERR=$(cat "$errf")
}
# run_cmd <command> <bg> [tool_name]
run_cmd() { run_raw "$(payload "$@")"; }

# ── MUST BLOCK ────────────────────────────────────────────────────────────────

t_blocks_bg_without_timeout() {
    run_cmd 'until [ -s /tmp/result ]; do sleep 30; done' true
    echo "    measured rc=$RC, stderr: ${ERR:0:120}"
    assert_eq "2" "$RC" "run_in_background without timeout must be refused"
    assert_contains "$ERR" 'timeout <N>' "the refusal names the timeout wrapper"
    assert_contains "$ERR" 'afx tmux-launch' "the refusal names tmux-launch for long jobs"
    assert_eq "" "$OUT" "a block writes nothing to stdout"
}
run_test "blocks run_in_background=true without timeout (the 22 h loop)" t_blocks_bg_without_timeout

t_blocks_timeout_over_two_hours() {
    run_cmd 'timeout 9h bash -c "until [ -s /tmp/r ]; do sleep 5; done"' true
    echo "    measured rc=$RC for timeout 9h"
    assert_eq "2" "$RC" "a 9 h timeout is over the 2 h ceiling"
    run_cmd 'timeout 7201 sleep 1' true
    assert_eq "2" "$RC" "7201 s is one second over the ceiling"
    run_cmd 'timeout 121m sleep 1' true
    assert_eq "2" "$RC" "121 m is over the ceiling"
    run_cmd 'timeout 1d sleep 1' true
    assert_eq "2" "$RC" "a day suffix is over the ceiling"
}
run_test "blocks a timeout longer than 2 h (9h, 7201, 121m, 1d)" t_blocks_timeout_over_two_hours

t_blocks_timeout_zero() {
    run_cmd 'timeout 0 bash -c "until false; do sleep 5; done"' true
    echo "    measured rc=$RC for timeout 0 (GNU: 0 disables the limit)"
    assert_eq "2" "$RC" "timeout 0 disables the limit and is no deadline"
    run_cmd 'timeout 0s sleep 1' true
    assert_eq "2" "$RC" "timeout 0s is the same"
}
run_test "blocks timeout 0 (disables the limit)" t_blocks_timeout_zero

# risk review 2026-12-25: a value option as the LAST word (`timeout -k`) made `shift 2` fail without shifting, so the
# option loop spun until Claude Code's 60 s hook timeout cancelled the hook and the untimed call ran — it must answer
# at once and block (no duration)
t_dangling_option_answers_at_once() {
    local o start end
    for o in '-k' '-s' '--kill-after' '--signal'; do
        start=$(date +%s)
        RC=0; OUT=$(timeout 10 bash "$HOOK" <<< "$(payload "timeout $o" true)" 2>/dev/null) || RC=$?
        end=$(date +%s)
        echo "    measured: 'timeout $o' rc=$RC in $((end - start)) s"
        assert_eq "2" "$RC" "'timeout $o' with no value: blocked at once (124 = it hung)" || return 1
    done
}
run_test "a dangling timeout option answers at once and blocks" t_dangling_option_answers_at_once

t_blocks_timeout_not_first_word() {
    run_cmd 'nice -n 19 timeout 600 sleep 1' true
    echo "    measured rc=$RC for a timeout that is not the first word"
    assert_eq "2" "$RC" "only a leading timeout bounds the whole command"
    run_cmd 'sleep 1; timeout 600 sleep 1' true
    assert_eq "2" "$RC" "a timeout after a separator does not bound the first command"
    run_cmd 'timeout' true
    assert_eq "2" "$RC" "a bare timeout has no duration"
    run_cmd 'timeout -k 5 sleep 1' true
    assert_eq "2" "$RC" "-k 5 is the kill delay, not the duration; 'sleep' is no duration"
    run_cmd 'timeout 5s5 sleep 1' true
    assert_eq "2" "$RC" "a malformed duration is not read as its leading digits"
}
run_test "blocks when timeout is not the first word or has no valid duration" t_blocks_timeout_not_first_word

t_subagent_payload_same_rules() {
    PL_AGENT="a2905dd94d65da4c8" run_cmd 'until [ -s /tmp/result ]; do sleep 30; done' true
    echo "    measured rc=$RC for a subagent payload (agent_id) without timeout"
    assert_eq "2" "$RC" "a subagent's background wait is refused like the main session's"
    PL_AGENT="a2905dd94d65da4c8" run_cmd 'timeout 600 bash -c "until [ -s /tmp/r ]; do sleep 5; done"' true
    assert_eq "0|" "$RC|$ERR" "a subagent's bounded wait passes like the main session's"
}
run_test "subagent payload (agent_id): the same rules" t_subagent_payload_same_rules

# ── MUST ALLOW ────────────────────────────────────────────────────────────────

t_allows_timeout_within_limit() {
    run_cmd 'timeout 600 bash -c "until [ -s /tmp/r ]; do sleep 5; done"' true
    echo "    measured rc=$RC for timeout 600"
    assert_eq "0||" "$RC|$OUT|$ERR" "timeout 600 passes silently"
    run_cmd 'timeout -k 5 300 bash /tmp/job.sh' true
    assert_eq "0||" "$RC|$OUT|$ERR" "timeout -k 5 300 passes silently"
    run_cmd 'timeout --kill-after=5 -s TERM --foreground 1800 python3 x.py' true
    assert_eq "0||" "$RC|$OUT|$ERR" "long options before the duration are skipped"
    run_cmd 'timeout 2h sleep 1' true
    assert_eq "0" "$RC" "2h is exactly the ceiling"
    run_cmd 'timeout 7200 sleep 1' true
    assert_eq "0" "$RC" "7200 s is exactly the ceiling"
    run_cmd 'timeout 120m sleep 1' true
    assert_eq "0" "$RC" "120 m is exactly the ceiling"
    run_cmd 'timeout 1.5h sleep 1' true
    assert_eq "0" "$RC" "a fractional duration under the ceiling passes"
    run_cmd '  timeout 600 sleep 1' true
    assert_eq "0" "$RC" "leading whitespace does not hide the timeout"
}
run_test "allows a leading timeout of at most 2 h (600, -k 5 300, long opts, 2h, 7200, 120m, 1.5h)" \
    t_allows_timeout_within_limit

t_allows_foreground_and_missing_field() {
    run_cmd 'until [ -s /tmp/result ]; do sleep 30; done' false
    assert_eq "0||" "$RC|$OUT|$ERR" "run_in_background=false is a foreground call"
    run_cmd 'until [ -s /tmp/result ]; do sleep 30; done' omit
    assert_eq "0||" "$RC|$OUT|$ERR" "no run_in_background field is a foreground call"
    run_cmd 'ls -la' omit
    assert_eq "0||" "$RC|$OUT|$ERR" "an ordinary command passes"
}
run_test "allows foreground calls (false or field missing)" t_allows_foreground_and_missing_field

t_allows_other_tools() {
    run_cmd 'ignored' true Read
    assert_eq "0||" "$RC|$OUT|$ERR" "a non-Bash tool is never inspected"
    # The Agent tool has its own run_in_background parameter: a background subagent is not a shell.
    run_raw '{"tool_name":"Agent","tool_input":{"prompt":"x","run_in_background":true}}'
    assert_eq "0||" "$RC|$OUT|$ERR" "Agent run_in_background is not a Bash shell"
}
run_test "allows other tools, including Agent with run_in_background" t_allows_other_tools

t_allows_malformed_payloads() {
    run_raw 'not json at all'
    assert_eq "0||" "$RC|$OUT|$ERR" "garbage passes"
    run_raw '{"tool_name":"Bash","tool_input":{"command":"sleep 99","run_in_background":true'
    assert_eq "0||" "$RC|$OUT|$ERR" "a truncated Bash payload naming the field still passes (cannot be judged)"
    run_raw '{"tool_name":"Bash","tool_input":{"run_in_background":true}}'
    assert_eq "0||" "$RC|$OUT|$ERR" "no command: nothing to judge"
    run_raw ''
    assert_eq "0||" "$RC|$OUT|$ERR" "empty stdin passes"
}
run_test "allows malformed payloads (garbage, truncated JSON, no command, empty)" t_allows_malformed_payloads

# ── Fallback chain: jq, then python3 -I, then allow ──────────────────────────

_shadow() {   # _shadow <name>… — a PATH dir whose <name> exits 127 (absent)
    local d="$TEST_TMPDIR/absent-bin" n
    mkdir -p "$d"
    for n in "$@"; do
        printf '#!/usr/bin/env bash\necho "bash: %s: command not found" >&2\nexit 127\n' "$n" > "$d/$n"
        chmod +x "$d/$n"
    done
    echo "$d"
}

t_without_jq_python_decides() {
    local p errf; p=$(payload 'until [ -s /tmp/result ]; do sleep 30; done' true)
    errf=$(mktemp "$TEST_TMPDIR/err.XXXXXX")
    RC=0; OUT=$(printf '%s' "$p" | PATH="$(_shadow jq):$PATH" bash "$HOOK" 2>"$errf") || RC=$?
    echo "    measured rc=$RC with jq absent"
    assert_eq "2" "$RC" "without jq the python3 -I fallback still refuses"
    p=$(payload 'timeout 600 sleep 1' true)
    RC=0; OUT=$(printf '%s' "$p" | PATH="$(_shadow jq):$PATH" bash "$HOOK" 2>"$errf") || RC=$?
    assert_eq "0" "$RC" "without jq the python3 -I fallback still allows a bounded call"
}
run_test "without jq, python3 -I decides the same" t_without_jq_python_decides

t_without_jq_and_python_allows() {
    local p errf; p=$(payload 'until [ -s /tmp/result ]; do sleep 30; done' true)
    errf=$(mktemp "$TEST_TMPDIR/err.XXXXXX")
    RC=0; OUT=$(printf '%s' "$p" | PATH="$(_shadow jq python3 python):$PATH" bash "$HOOK" 2>"$errf") || RC=$?
    echo "    measured rc=$RC with jq and python3 absent (stderr: $(cat "$errf"))"
    assert_eq "0|" "$RC|$OUT" "with no parser the hook fails open: exit 0, no stdout"
}
run_test "without jq and python3 the hook fails open (exit 0)" t_without_jq_and_python_allows

# ── Registered path, registration, size, speed ──────────────────────────────

t_safe_run_passes_the_block_through() {
    mkdir -p "$HOME/.claude/hooks"
    cp "$HOOK" "$HOME/.claude/hooks/bg-bash-guard.sh"
    cp "$REPO_ROOT/global/hooks/lib-portable.sh" "$HOME/.claude/hooks/" 2>/dev/null || true
    local rc=0 err
    err=$(payload 'until [ -s /tmp/result ]; do sleep 30; done' true \
        | bash "$REPO_ROOT/global/hooks/safe-run.sh" bg-bash-guard.sh 2>&1 >/dev/null) || rc=$?
    echo "    measured rc=$rc through safe-run.sh"
    assert_eq "2" "$rc" "safe-run.sh passes exit 2 through"
    assert_contains "$err" "bg-bash-guard" "the message reaches the caller through safe-run.sh"
}
run_test "registered path: safe-run passes the block through" t_safe_run_passes_the_block_through

t_settings_registration() {
    local m
    m=$(python3 -I -c '
import json, sys
s = json.load(open(sys.argv[1]))
for g in s["hooks"]["PreToolUse"]:
    for h in g["hooks"]:
        if h.get("type") == "command" and h["command"] == "bash ~/.claude/hooks/safe-run.sh bg-bash-guard.sh":
            print(g["matcher"])' "$SETTINGS")
    echo "    measured: matcher='$m'"
    assert_eq "Bash" "$m" "registered exactly once, via safe-run.sh, under the Bash matcher"
}
run_test "settings template: registered once via safe-run.sh under matcher Bash" t_settings_registration

t_hook_size() {
    [[ -f "$HOOK" ]] || return 1
    local lines; lines=$(wc -l < "$HOOK" | tr -d ' ')
    echo "    measured: $lines lines (check 13 warns at 100 for hook checks, 200 for hooks)"
    [[ "$lines" -le 150 ]] || { echo "    hook over 150 lines — this guard is meant to stay tiny" >&2; return 1; }
}
run_test "hook stays tiny (<= 150 lines)" t_hook_size

t_hook_is_fast() {
    [[ -f "$HOOK" ]] || return 1
    local p i t0 t1 ms
    p=$(payload 'until [ -s /tmp/result ]; do sleep 30; done' true)
    printf '%s' "$p" | bash "$HOOK" >/dev/null 2>&1 || true   # warm the page cache
    t0=$(date +%s%N)
    for i in 1 2 3 4 5; do printf '%s' "$p" | bash "$HOOK" >/dev/null 2>&1 || true; done
    t1=$(date +%s%N)
    ms=$(( (t1 - t0) / 5000000 ))
    echo "    measured: $ms ms per blocked call (mean of 5; budget 50 ms, asserted < 500 ms for loaded hosts)"
    [[ "$ms" -lt 500 ]] || { echo "    hook too slow: $ms ms" >&2; return 1; }
}
run_test "hook runs fast (measured, asserted under 500 ms)" t_hook_is_fast

t_names_no_person() {
    [[ -f "$HOOK" ]] || return 1
    local hits
    hits=$(grep -n -i -E '\bMG\b|Matthias|Gruber|jeltz' "$HOOK" || true)
    assert_eq "" "$hits" "the hook ships to the template and names no person (hits: $hits)"
}
run_test "hook names no person" t_names_no_person

suite_summary
