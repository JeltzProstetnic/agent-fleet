#!/usr/bin/env bash
# Tests for global/hooks/fork-guard.sh — CFG-1159 (owner decisions Q-FORK-HOOK / Q-FORK-SWAP, 2026-11-30).
#
# A `fork` subagent copies the WHOLE parent conversation into the new agent (measured in a project
# session). The Agent tool's own description invites forks, so prose alone loses (Pattern 10): this
# PreToolUse hook on Agent|Task refuses `subagent_type == "fork"` once the parent context is above
# FORK_GUARD_MAX_TOKENS (default 100000), names the tokens the fork would copy, says to relaunch as a
# fresh agent with a self-contained brief, and appends the active cswap account + its 7-day usage.
#
# Token measurement is the CONTEXT_BUDGET one (context-budget.sh): the statusline's per-session
# sidecar `~/.claude/.context-budget-<session_id>.json` (`used_k`). Without a sidecar the hook reads
# the transcript's last assistant `usage` record with the statusline's own formula
# (input + cache_creation + cache_read). Nothing measurable → the fork passes (never block on a
# missing file).
#
# The payload shape: tool_input keys measured in a CC 2.1.280 transcript (tool_use name "Agent",
# input keys description/prompt/run_in_background/subagent_type); the hook envelope (session_id,
# transcript_path, cwd, hook_event_name, tool_name, tool_input) follows Claude Code's hook schema —
# a captured live PreToolUse payload for Agent has not been recorded yet (backlog CFG-1159).
source "$(dirname "$0")/test-helpers.sh"

HOOK="$REPO_ROOT/global/hooks/fork-guard.sh"
SAFE_RUN="$REPO_ROOT/global/hooks/safe-run.sh"
SETTINGS="$REPO_ROOT/setup/config/settings.json"

suite_header "fork-guard.sh (CFG-1159: no fork above the context threshold)"

SID="sess-fork-1159"

# payload <subagent_type|-> [transcript_path] [tool_name] — the PreToolUse JSON; `-` omits subagent_type.
payload() {
    python3 - "$SID" "${1:-}" "${2:-}" "${3:-Agent}" "$TEST_TMPDIR" <<'PY'
import json, sys
sid, st, tp, tool, cwd = sys.argv[1:6]
ti = {"description": "Review the diff", "prompt": "Review the staged diff for bugs.", "run_in_background": False}
if st != "-":
    ti["subagent_type"] = st
d = {"session_id": sid, "cwd": cwd, "hook_event_name": "PreToolUse", "tool_name": tool, "tool_input": ti}
if tp:
    d["transcript_path"] = tp
print(json.dumps(d))
PY
}

# write_sidecar <used_k> [session_id] — the statusline's sidecar, shape as statusline-command.sh writes it.
write_sidecar() {
    local sid="${2:-$SID}"
    mkdir -p "$HOME/.claude"
    printf '{"pct": %d, "remaining": %d, "size": 1000000, "used_k": %d, "cols": 138, "cols_src": "COLUMNS"}' \
        "$(( $1 / 10 ))" "$(( 100 - $1 / 10 ))" "$1" > "$HOME/.claude/.context-budget-$sid.json"
}

# write_transcript <path> <cache_read> — JSONL whose LAST assistant usage sums to 2 + 2809 + <cache_read>.
write_transcript() {
    python3 - "$1" "$2" <<'PY'
import json, sys
path, cache_read = sys.argv[1], int(sys.argv[2])
def asst(inp, cc, cr):
    return {"type": "assistant", "sessionId": "sess-fork-1159", "version": "2.1.280",
            "message": {"role": "assistant", "content": [{"type": "text", "text": "ok"}],
                        "usage": {"input_tokens": inp, "cache_creation_input_tokens": cc,
                                  "cache_read_input_tokens": cr, "output_tokens": 62,
                                  "iterations": [{"input_tokens": inp, "output_tokens": 62}]}}}
rows = [{"type": "user", "message": {"role": "user", "content": "hello"}},
        asst(3, 12000, 0),
        {"type": "attachment", "attachment": {"type": "hook"}},
        asst(2, 900, 11999),
        {"type": "user", "message": {"role": "user", "content": "go on"}},
        asst(2, 2809, cache_read)]
with open(path, "w") as fh:
    for r in rows:
        fh.write(json.dumps(r) + "\n")
    fh.write("\n")   # a trailing blank line, as a transcript being appended to can have
PY
}

# write_status [path] — a cswap-fleet status.json in the real file's shape (checked read-only 2026-12-02):
# account 1 `ultra` active at 7 %, account 2 `max` inactive at 97 %.
write_status() {
    local p="${1:-$HOME/.local/state/cswap-fleet/status.json}"
    mkdir -p "$(dirname "$p")"
    cat > "$p" <<'JSON'
{"schemaVersion": 1, "activeAccountNumber": 1, "accounts": [
 {"number": 1, "email": "a@example.test", "active": true, "usageStatus": "ok", "alias": "ultra", "threshold": 95.0,
  "usage": {"sevenDay": {"pct": 7.0, "resetsAt": "2026-12-08T20:59:59+00:00", "countdown": "6d 18h"},
            "scoped": [{"pct": 6.0, "name": "Fable"}]}},
 {"number": 2, "email": "b@example.test", "active": false, "usageStatus": "ok", "alias": "max", "threshold": 95.0,
  "usage": {"fiveHour": {"pct": 0.0}, "sevenDay": {"pct": 97.0, "resetsAt": "2026-12-03T18:59:59+00:00"},
            "scoped": [{"pct": 82.0, "name": "Fable"}]}}]}
JSON
}

# run_hook <payload-json> — sets RC, OUT (stdout), ERR (stderr).
run_hook() {
    local errf="$TEST_TMPDIR/err.txt"
    RC=0
    OUT=$(printf '%s' "$1" | bash "$HOOK" 2>"$errf") || RC=$?
    ERR=$(cat "$errf")
}

measured() { echo "    measured: rc=$RC stdout=[${OUT:0:60}] stderr=[${ERR:0:160}]"; }

# ── MUST BLOCK ────────────────────────────────────────────────────────────────

test_fork_above_threshold_sidecar() {
    write_sidecar 450
    run_hook "$(payload fork)"
    measured
    assert_eq "2" "$RC" "a fork with the sidecar at 450k tokens is refused" || return 1
    assert_eq "" "$OUT" "nothing on stdout (the refusal is stderr, the PreToolUse convention)" || return 1
    assert_contains "$ERR" "fork-guard (CFG-1159): BLOCKED" "names itself and the backlog item" || return 1
    assert_contains "$ERR" "450,000 tokens" "names the tokens the fork would copy (sidecar used_k * 1000)" || return 1
    assert_contains "$ERR" "FORK_GUARD_MAX_TOKENS=100000" "names the threshold it was measured against" || return 1
    assert_contains "$ERR" "context-budget sidecar" "says where the number came from" || return 1
    assert_contains "$ERR" "fresh agent" "says to relaunch as a fresh agent" || return 1
    assert_contains "$ERR" "except fork" "any non-fork subagent_type is the alternative" || return 1
    assert_contains "$ERR" "self-contained brief" "and that the brief must be self-contained"
}
run_test "fork above the threshold (sidecar 450k): refused, exit 2, message names tokens + alternative" \
    test_fork_above_threshold_sidecar

test_fork_above_threshold_transcript_fallback() {
    local tp="$TEST_TMPDIR/transcript.jsonl"
    write_transcript "$tp" 445251          # 2 + 2809 + 445251 = 448,062 — a real session's last usage
    run_hook "$(payload fork "$tp")"
    measured
    assert_eq "2" "$RC" "no sidecar: the transcript's last usage record decides" || return 1
    assert_contains "$ERR" "448,062 tokens" "input + cache_creation + cache_read of the LAST assistant record" || return 1
    assert_not_contains "$ERR" "14,000" "an earlier record is not the measurement" || return 1
    assert_contains "$ERR" "transcript" "says the number came from the transcript"
}
run_test "fork above the threshold, no sidecar: the transcript's last usage record is measured" \
    test_fork_above_threshold_transcript_fallback

test_old_tool_name_task_is_covered() {
    write_sidecar 450
    run_hook "$(payload fork "" Task)"
    measured
    assert_eq "2" "$RC" "the pre-rename tool name Task is judged the same way"
}
run_test "tool_name Task (the older name) is judged like Agent" test_old_tool_name_task_is_covered

test_env_threshold_lowers() {
    write_sidecar 42
    FORK_GUARD_MAX_TOKENS=40000 run_hook "$(payload fork)"
    measured
    assert_eq "2" "$RC" "42k is above a 40000 threshold" || return 1
    assert_contains "$ERR" "FORK_GUARD_MAX_TOKENS=40000" "the message names the threshold in force" || return 1
    assert_contains "$ERR" "42,000 tokens"
}
run_test "FORK_GUARD_MAX_TOKENS lowers the threshold (42k refused at 40000)" test_env_threshold_lowers

test_account_line_from_status() {
    write_sidecar 450
    write_status
    run_hook "$(payload fork)"
    measured
    assert_eq "2" "$RC" || return 1
    assert_contains "$ERR" "Account: ultra (active), 7-day usage 7%." "the ACTIVE account's alias and 7-day pct" || return 1
    assert_not_contains "$ERR" "97%" "the inactive account's usage is not reported" || return 1
    assert_not_contains "$ERR" "example.test" "no email address in the hook output"
}
run_test "the account line names the active cswap account and its 7-day usage" test_account_line_from_status

test_status_path_override() {
    write_sidecar 450
    write_status "$TEST_TMPDIR/elsewhere/status.json"
    FORK_GUARD_CSWAP_STATUS="$TEST_TMPDIR/elsewhere/status.json" run_hook "$(payload fork)"
    assert_eq "2" "$RC" || return 1
    assert_contains "$ERR" "Account: ultra (active), 7-day usage 7%." "FORK_GUARD_CSWAP_STATUS points at the status file"
}
run_test "FORK_GUARD_CSWAP_STATUS overrides the status.json location" test_status_path_override

test_missing_status_omits_account_line() {
    write_sidecar 450
    run_hook "$(payload fork)"
    measured
    assert_eq "2" "$RC" "the refusal does not depend on status.json" || return 1
    assert_not_contains "$ERR" "Account:" "no status.json: the account line is simply omitted"
}
run_test "missing status.json: refusal stands, account line omitted" test_missing_status_omits_account_line

test_malformed_status_omits_account_line() {
    write_sidecar 450
    mkdir -p "$HOME/.local/state/cswap-fleet"
    printf '{"accounts": [not json' > "$HOME/.local/state/cswap-fleet/status.json"
    run_hook "$(payload fork)"
    measured
    assert_eq "2" "$RC" || return 1
    assert_not_contains "$ERR" "Account:" "unreadable status.json: omitted, never a failure"
}
run_test "malformed status.json: refusal stands, account line omitted" test_malformed_status_omits_account_line

test_context_budget_path_env() {
    mkdir -p "$HOME/.claude"
    printf '{"pct": 30, "remaining": 70, "size": 1000000, "used_k": 300}' > "$TEST_TMPDIR/budget.json"
    CONTEXT_BUDGET_PATH="$TEST_TMPDIR/budget.json" run_hook "$(payload fork)"
    measured
    assert_eq "2" "$RC" "CONTEXT_BUDGET_PATH is honoured exactly as context-budget.sh honours it" || return 1
    assert_contains "$ERR" "300,000 tokens"
}
run_test "CONTEXT_BUDGET_PATH (the context-budget.sh knob) names the sidecar" test_context_budget_path_env

# ── MUST ALLOW ────────────────────────────────────────────────────────────────

test_fork_below_threshold_sidecar() {
    write_sidecar 42
    run_hook "$(payload fork)"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "a fork at 42k passes silently"
}
run_test "fork below the threshold (sidecar 42k): silent, exit 0" test_fork_below_threshold_sidecar

test_fork_at_threshold_passes() {
    write_sidecar 100
    run_hook "$(payload fork)"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "exactly 100000 is not ABOVE 100000"
}
run_test "fork exactly at the threshold passes (above means strictly greater)" test_fork_at_threshold_passes

test_fork_small_transcript_passes() {
    local tp="$TEST_TMPDIR/transcript.jsonl"
    write_transcript "$tp" 27189          # 2 + 2809 + 27189 = 30,000
    run_hook "$(payload fork "$tp")"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "a 30k transcript passes silently"
}
run_test "fork with a small transcript and no sidecar: silent, exit 0" test_fork_small_transcript_passes

test_sidecar_outranks_transcript() {
    local tp="$TEST_TMPDIR/transcript.jsonl"
    write_sidecar 42
    write_transcript "$tp" 445251
    run_hook "$(payload fork "$tp")"
    measured
    assert_eq "0" "$RC" "the sidecar is the CONTEXT_BUDGET number; the transcript is only the fallback"
}
run_test "sidecar present: it decides, the transcript is not read" test_sidecar_outranks_transcript

test_env_threshold_raises() {
    write_sidecar 450
    FORK_GUARD_MAX_TOKENS=500000 run_hook "$(payload fork)"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "450k passes under a 500000 threshold"
}
run_test "FORK_GUARD_MAX_TOKENS raises the threshold (450k passes at 500000)" test_env_threshold_raises

test_unmeasurable_passes() {
    # No sidecar, no transcript_path in the payload.
    run_hook "$(payload fork)"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "nothing to measure: the fork passes (never block on a missing file)" || return 1
    # No sidecar, transcript_path names a file that does not exist.
    run_hook "$(payload fork "$TEST_TMPDIR/no-such-transcript.jsonl")"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "a missing transcript file is the same: pass" || return 1
    # No sidecar, a transcript with no usage record at all.
    printf '{"type":"user","message":{"role":"user","content":"hi"}}\n' > "$TEST_TMPDIR/empty.jsonl"
    run_hook "$(payload fork "$TEST_TMPDIR/empty.jsonl")"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "a transcript without a usage record cannot be measured: pass"
}
run_test "unmeasurable (no sidecar; transcript path missing, absent or usage-less): silent, exit 0" \
    test_unmeasurable_passes

test_non_fork_types_pass() {
    write_sidecar 450
    local t
    for t in general-purpose fable writer Explore Plan cheap-coder claude; do
        run_hook "$(payload "$t")"
        assert_eq "0||" "$RC|$OUT|$ERR" "subagent_type $t passes at 450k" || return 1
    done
    run_hook "$(payload -)"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "no subagent_type at all (the tool's default agent) passes"
}
run_test "every non-fork subagent_type, and none, passes silently at 450k" test_non_fork_types_pass

test_fork_word_elsewhere_passes() {
    write_sidecar 450
    local p
    p=$(python3 -c 'import json,sys; print(json.dumps({"session_id": sys.argv[1], "hook_event_name": "PreToolUse",
        "tool_name": "Agent", "tool_input": {"subagent_type": "general-purpose", "description": "fork the repo",
        "prompt": "Explain subagent_type \"fork\" to the user; mention fork-guard."}}))' "$SID")
    run_hook "$p"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "the word fork in the prompt is not subagent_type fork" || return 1
    p=$(python3 -c 'import json,sys; print(json.dumps({"session_id": sys.argv[1], "hook_event_name": "PreToolUse",
        "tool_name": "Bash", "tool_input": {"command": "git fork; echo subagent_type=fork", "subagent_type": "fork"}}))' "$SID")
    run_hook "$p"
    assert_eq "0||" "$RC|$OUT|$ERR" "a tool that is not Agent/Task is not judged"
}
run_test "the word fork in a prompt, or on another tool, is not a fork" test_fork_word_elsewhere_passes

test_malformed_stdin_passes() {
    write_sidecar 450
    run_hook '{"tool_name": "Agent", "tool_input": {"subagent_type": "fork"'
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "truncated JSON naming fork: pass, silent" || return 1
    run_hook ''
    assert_eq "0||" "$RC|$OUT|$ERR" "empty stdin: pass, silent" || return 1
    run_hook 'subagent_type fork but not json at all'
    assert_eq "0||" "$RC|$OUT|$ERR" "non-JSON text: pass, silent" || return 1
    run_hook '["fork"]'
    assert_eq "0||" "$RC|$OUT|$ERR" "JSON that is not an object: pass, silent"
}
run_test "malformed, empty or non-object stdin: silent, exit 0" test_malformed_stdin_passes

test_bad_threshold_value_falls_back() {
    write_sidecar 450
    FORK_GUARD_MAX_TOKENS="lots" run_hook "$(payload fork)"
    measured
    assert_eq "2" "$RC" "a non-numeric FORK_GUARD_MAX_TOKENS falls back to the default, it does not disable the guard" || return 1
    assert_contains "$ERR" "FORK_GUARD_MAX_TOKENS=100000"
}
run_test "a non-numeric FORK_GUARD_MAX_TOKENS falls back to 100000" test_bad_threshold_value_falls_back

test_python_failure_degrades_to_allow() {
    write_sidecar 450
    local shim="$TEST_TMPDIR/shimbin"
    mkdir -p "$shim"
    printf '#!/usr/bin/env bash\necho "python3: broken on purpose" >&2\nexit 1\n' > "$shim/python3"
    chmod +x "$shim/python3"
    local errf="$TEST_TMPDIR/err2.txt"
    RC=0
    OUT=$(printf '%s' "$(payload fork)" | PATH="$shim:$PATH" bash "$HOOK" 2>"$errf") || RC=$?
    ERR=$(cat "$errf")
    measured
    assert_eq "0" "$RC" "the hook's own failure must never block an Agent call" || return 1
    assert_eq "" "$OUT" "and prints nothing"
}
run_test "python3 failing: the hook degrades to allow (exit 0), never blocks on its own error" \
    test_python_failure_degrades_to_allow

# ── Through safe-run.sh, as registered ───────────────────────────────────────

test_through_safe_run() {
    [[ -f "$HOOK" ]] || { echo "    hook not built yet" >&2; return 1; }
    mkdir -p "$HOME/.claude/hooks"
    cp "$SAFE_RUN" "$HOOK" "$REPO_ROOT/global/hooks/lib-portable.sh" "$HOME/.claude/hooks/"
    write_sidecar 450
    local errf="$TEST_TMPDIR/err3.txt"
    RC=0
    OUT=$(printf '%s' "$(payload fork)" | bash "$HOME/.claude/hooks/safe-run.sh" fork-guard.sh 2>"$errf") || RC=$?
    ERR=$(cat "$errf")
    measured
    assert_eq "2" "$RC" "safe-run passes the deliberate block through" || return 1
    assert_contains "$ERR" "fork-guard (CFG-1159): BLOCKED" "with its message on stderr" || return 1
    write_sidecar 42
    RC=0
    OUT=$(printf '%s' "$(payload fork)" | bash "$HOME/.claude/hooks/safe-run.sh" fork-guard.sh 2>"$errf") || RC=$?
    ERR=$(cat "$errf")
    assert_eq "0||" "$RC|$OUT|$ERR" "and a passing fork stays silent through safe-run"
}
run_test "through safe-run.sh: block passes through as exit 2, pass stays silent" test_through_safe_run

# ── Registration ─────────────────────────────────────────────────────────────

test_settings_registration() {
    local m
    m=$(python3 -c "
import json
s = json.load(open('$SETTINGS'))
for g in s['hooks']['PreToolUse']:
    for h in g['hooks']:
        if h.get('type') == 'command' and h['command'] == 'bash ~/.claude/hooks/safe-run.sh fork-guard.sh':
            print(g['matcher'])")
    echo "    measured: matcher='$m'"
    [[ -n "$m" && "Agent" =~ ^($m)$ && "Task" =~ ^($m)$ && ! "Bash" =~ ^($m)$ ]] && ok=0 || ok=1
    assert_eq "0" "$ok" "registered once, via safe-run.sh, with a matcher covering Agent and Task but not Bash (matcher: '$m')"
}
run_test "settings template: registered via safe-run.sh under a matcher covering Agent and Task" \
    test_settings_registration

test_hook_size() {
    [[ -f "$HOOK" ]] || return 1
    local lines
    lines=$(wc -l < "$HOOK" | tr -d ' ')
    echo "    measured: $lines lines (check 13 warns at 200, splits at 300)"
    [[ "$lines" -le 300 ]] || { echo "    hook over the 300-line hard limit" >&2; return 1; }
}
run_test "hook stays under check 13's 300-line hard limit" test_hook_size

suite_summary
