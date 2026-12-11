#!/usr/bin/env bash
# Tests for global/hooks/agent-budget-gate.sh — CFG-1435 (owner decision Q-LRN-1210, 2026-12-10; lrn F1).
#
# A session started several builders shortly before the account ran out of its weekly tokens. This
# PreToolUse hook on Agent|Task reads the cswap status file and, when the ACTIVE account is at or above
# 90 % of its 7-day limit, refuses the launch ONCE (exit 2) with a line naming the account, the
# percentage and the reset clock, and "start only what the user explicitly ordered; ask the user first".
# The identical call (same session, same tool_input) within 10 minutes goes through, once. The wording
# names no person (the owner, 2026-12-11: "Neutral wording, ship it to the template").
#
# Fail open: missing / unreadable / malformed status file, no active account, no 7-day pct, a state
# dir it cannot write, malformed stdin or a broken python → exit 0, silent.
#
# The status fixture is the real file's shape (`cswap list --json`, schemaVersion 1, read-only
# 2026-12-10): account 1 `ultra` inactive at 100 %, account 2 `max` active, sevenDay carries
# pct / resetsAt / countdown / clock. The payload is the Agent tool_input shape fork-guard's suite
# records (description / prompt / run_in_background / subagent_type) inside the PreToolUse envelope.
source "$(dirname "$0")/test-helpers.sh"

# The hook's defaults sit under XDG_STATE_HOME when it is set: keep every default inside the sandbox HOME.
unset XDG_STATE_HOME CSWAP_STATUS_FILE AGENT_BUDGET_GATE_STATE_DIR

HOOK="$REPO_ROOT/global/hooks/agent-budget-gate.sh"
SAFE_RUN="$REPO_ROOT/global/hooks/safe-run.sh"
SETTINGS="$REPO_ROOT/setup/config/settings.json"

suite_header "agent-budget-gate.sh (CFG-1435: no builder launch at >= 90 % of the weekly limit without asking)"

SID="sess-budget-1435"

# payload <prompt> [tool_name] [session_id] — the PreToolUse JSON for an Agent launch.
payload() {
    python3 - "${1:-Build slice 1}" "${2:-Agent}" "${3:-$SID}" "$TEST_TMPDIR" <<'PY'
import json, sys
prompt, tool, sid, cwd = sys.argv[1:5]
ti = {"description": "Build slice", "prompt": prompt, "subagent_type": "general-purpose",
      "run_in_background": False}
print(json.dumps({"session_id": sid, "transcript_path": cwd + "/t.jsonl", "cwd": cwd,
                  "hook_event_name": "PreToolUse", "tool_name": tool, "tool_input": ti}))
PY
}

# write_status <active pct|null> [path] [clock|-] — status.json in the real file's shape; `null` writes
# "pct": null, a clock of `-` drops the clock field (resetsAt stays).
write_status() {
    local p="${2:-$TEST_TMPDIR/status.json}"
    mkdir -p "$(dirname "$p")"
    python3 - "$1" "$p" "${3:-Dec 17 20:00}" <<'PY'
import json, sys
pct, path, clock = sys.argv[1], sys.argv[2], sys.argv[3]
seven = {"pct": None if pct == "null" else float(pct), "resetsAt": "2026-12-17T19:00:00.934518+00:00",
         "countdown": "6d 23h", "clock": clock}
if clock == "-":
    del seven["clock"]
d = {"schemaVersion": 1, "activeAccountNumber": 2, "accounts": [
    {"number": 1, "email": "a@example.test", "active": False, "usageStatus": "ok", "alias": "ultra",
     "threshold": 95.0, "usage": {"sevenDay": {"pct": 100.0, "resetsAt": "2026-12-15T21:00:00+00:00",
                                               "countdown": "5d 1h", "clock": "Dec 15 22:00"}}},
    {"number": 2, "email": "b@example.test", "active": True, "usageStatus": "ok", "alias": "max",
     "threshold": None, "usage": {"sevenDay": seven}}]}
with open(path, "w") as fh:
    json.dump(d, fh)
PY
}

state_dir() { printf '%s' "$TEST_TMPDIR/gate-state"; }

# run_hook <payload-json> — with the status file and state dir inside the sandbox; sets RC, OUT, ERR.
run_hook() {
    local errf="$TEST_TMPDIR/err.txt"
    RC=0
    OUT=$(printf '%s' "$1" | CSWAP_STATUS_FILE="${CSWAP_STATUS_FILE:-$TEST_TMPDIR/status.json}" \
          AGENT_BUDGET_GATE_STATE_DIR="${AGENT_BUDGET_GATE_STATE_DIR:-$(state_dir)}" \
          bash "$HOOK" 2>"$errf") || RC=$?
    ERR=$(cat "$errf")
}

measured() { echo "    measured: rc=$RC stdout=[${OUT:0:60}] stderr=[${ERR:0:200}]"; }

markers() { find "$(state_dir)" -type f 2>/dev/null | wc -l | tr -d ' '; }

# ── BLOCK ONCE, PASS THE IDENTICAL RETRY ─────────────────────────────────────

test_at_90_blocks_with_pct_and_reset() {
    write_status 90
    run_hook "$(payload)"
    measured
    assert_eq "2" "$RC" "the active account at exactly 90 % refuses the launch" || return 1
    assert_eq "" "$OUT" "nothing on stdout (the refusal is stderr, the PreToolUse convention)" || return 1
    assert_contains "$ERR" "agent-budget-gate (CFG-1435)" "names itself and the backlog item" || return 1
    assert_contains "$ERR" "max" "names the active account's alias" || return 1
    assert_contains "$ERR" "90%" "names the percentage" || return 1
    assert_contains "$ERR" "Dec 17 20:00" "names the reset clock" || return 1
    assert_contains "$ERR" "start only what the user explicitly ordered; ask the user first" "the instruction, verbatim" || return 1
    assert_contains "$ERR" "If the user ordered this launch" "the retry condition names the user, not a person" || return 1
    assert_contains "$ERR" "10 minutes" "says the identical call within 10 minutes goes through" || return 1
    assert_not_contains "$ERR" "ultra" "the inactive account is not reported" || return 1
    assert_not_contains "$ERR" "example.test" "no email address in the hook output"
}
run_test "active account at 90 %: blocked, exit 2, message names account, %, reset and the instruction" \
    test_at_90_blocks_with_pct_and_reset

test_identical_retry_passes() {
    write_status 97.5
    run_hook "$(payload "Build CFG-1 slice 2")"
    measured
    assert_eq "2" "$RC" "first launch at 97.5 % is refused" || return 1
    assert_contains "$ERR" "97.5%" "a fractional percentage is shown as measured" || return 1
    run_hook "$(payload "Build CFG-1 slice 2")"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "the identical retry goes through, silently"
}
run_test "identical retry (same session, same tool_input) within the window passes silently" \
    test_identical_retry_passes

test_retry_is_one_launch_only() {
    write_status 95
    run_hook "$(payload)"
    run_hook "$(payload)"
    assert_eq "0" "$RC" "the retry passes" || return 1
    run_hook "$(payload)"
    measured
    assert_eq "2" "$RC" "a third identical launch is refused again: one warning buys one launch"
}
run_test "the passing retry consumes the warning: a third identical launch is refused again" \
    test_retry_is_one_launch_only

test_different_prompt_blocks_again() {
    write_status 92
    run_hook "$(payload "Build slice A")"
    assert_eq "2" "$RC" "launch A refused" || return 1
    run_hook "$(payload "Build slice B")"
    measured
    assert_eq "2" "$RC" "a DIFFERENT prompt is a different launch: refused on its own" || return 1
    run_hook "$(payload "Build slice B")"
    assert_eq "0" "$RC" "and B's own retry passes" || return 1
    run_hook "$(payload "Build slice A")"
    assert_eq "0" "$RC" "A's warning is still on record: A's retry passes too"
}
run_test "a different prompt at >= 90 % is refused again; each launch gets its own warning" \
    test_different_prompt_blocks_again

test_other_session_blocks() {
    write_status 92
    run_hook "$(payload "Build slice A" Agent sess-one)"
    assert_eq "2" "$RC" || return 1
    run_hook "$(payload "Build slice A" Agent sess-two)"
    measured
    assert_eq "2" "$RC" "another session has not seen the warning: its identical prompt is refused"
}
run_test "the warning is per session: the identical prompt from another session is refused" \
    test_other_session_blocks

test_retry_after_window_blocks() {
    write_status 92
    run_hook "$(payload)"
    assert_eq "2" "$RC" || return 1
    local m
    m=$(find "$(state_dir)" -type f | head -1)
    echo "    measured: marker=[${m##*/}]"
    [[ -n "$m" ]] || { echo "    no warning marker recorded" >&2; return 1; }
    touch -d '11 minutes ago' "$m"
    run_hook "$(payload)"
    measured
    assert_eq "2" "$RC" "a retry 11 minutes later is outside the window: refused again"
}
run_test "a retry after the 10-minute window is refused again" test_retry_after_window_blocks

test_prunes_old_markers() {
    write_status 92
    mkdir -p "$(state_dir)"
    local old="$(state_dir)/$(printf 'a%.0s' {1..64})" fresh="$(state_dir)/$(printf 'b%.0s' {1..64})"
    local other="$(state_dir)/README"
    : > "$old"; : > "$fresh"; : > "$other"
    touch -d '2 hours ago' "$old" "$other"
    run_hook "$(payload)"
    assert_eq "2" "$RC" || return 1
    echo "    measured: old=$([[ -e "$old" ]] && echo kept || echo pruned) fresh=$([[ -e "$fresh" ]] && echo kept || echo pruned) files=$(markers)"
    assert_file_not_exists "$old" "a marker older than the window is pruned" || return 1
    assert_file_exists "$fresh" "a marker inside the window is kept" || return 1
    assert_file_exists "$other" "a file that is not a marker is never touched" || return 1
    assert_eq "3" "$(markers)" "fresh + README + the new warning"
}
run_test "old warning markers are pruned; fresh ones and foreign files stay" test_prunes_old_markers

test_task_tool_gated() {
    write_status 92
    run_hook "$(payload "Build slice" Task)"
    measured
    assert_eq "2" "$RC" "the pre-rename tool name Task is gated like Agent"
}
run_test "tool_name Task (the older name) is gated like Agent" test_task_tool_gated

test_fallback_active_account_number() {
    write_status 93
    python3 - "$TEST_TMPDIR/status.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
for a in d["accounts"]:
    a.pop("active")
json.dump(d, open(p, "w"))
PY
    run_hook "$(payload)"
    measured
    assert_eq "2" "$RC" "no active flag on any account: activeAccountNumber picks the account" || return 1
    assert_contains "$ERR" "max" "account #2 is max" || return 1
    assert_contains "$ERR" "93%"
}
run_test "no active flag anywhere: activeAccountNumber names the active account" test_fallback_active_account_number

test_reset_falls_back_to_resets_at() {
    write_status 91 "" -
    run_hook "$(payload)"
    measured
    assert_eq "2" "$RC" || return 1
    assert_contains "$ERR" "2026-12-17T19:00" "no clock field: the reset is named from resetsAt"
}
run_test "no clock field: the reset time comes from resetsAt" test_reset_falls_back_to_resets_at

test_default_paths() {
    write_status 92 "$HOME/.local/state/cswap-fleet/status.json"
    local errf="$TEST_TMPDIR/err.txt"
    RC=0
    OUT=$(printf '%s' "$(payload)" | bash "$HOOK" 2>"$errf") || RC=$?
    ERR=$(cat "$errf")
    measured
    assert_eq "2" "$RC" "with no overrides the hook reads ~/.local/state/cswap-fleet/status.json" || return 1
    local n
    n=$(find "$HOME/.local/state/agent-budget-gate" -type f 2>/dev/null | wc -l | tr -d ' ')
    assert_eq "1" "$n" "and records the warning under ~/.local/state/agent-budget-gate"
}
run_test "default paths: status from ~/.local/state/cswap-fleet, state in ~/.local/state/agent-budget-gate" \
    test_default_paths

# ── PASS SILENTLY ────────────────────────────────────────────────────────────

test_below_90_passes() {
    write_status 89.9
    run_hook "$(payload)"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "89.9 % passes silently" || return 1
    assert_eq "0" "$(markers)" "and below the line no state is written"
}
run_test "active account below 90 % (89.9): silent, exit 0, no state written" test_below_90_passes

test_inactive_account_high_passes() {
    write_status 3
    run_hook "$(payload)"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "the INACTIVE account at 100 % does not gate the active one at 3 %"
}
run_test "an inactive account at 100 % does not gate (the active one is at 3 %)" test_inactive_account_high_passes

test_missing_status_passes() {
    run_hook "$(payload)"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "no status file: pass, silent"
}
run_test "missing status file: silent, exit 0" test_missing_status_passes

test_malformed_status_passes() {
    local body
    for body in '{"accounts": [not json' '' '[1, 2]' '{"accounts": "max"}' '{"accounts": [{"active": true, "usage": "x"}]}'; do
        printf '%s' "$body" > "$TEST_TMPDIR/status.json"
        run_hook "$(payload)"
        assert_eq "0||" "$RC|$OUT|$ERR" "status body [$body]: pass, silent" || return 1
    done
    measured
}
run_test "malformed, empty or wrongly shaped status file: silent, exit 0" test_malformed_status_passes

test_unreadable_status_passes() {
    write_status 95
    chmod 000 "$TEST_TMPDIR/status.json"
    if cat "$TEST_TMPDIR/status.json" >/dev/null 2>&1; then
        chmod 600 "$TEST_TMPDIR/status.json"
        echo "    running as a user that reads mode-000 files (root): case not reproducible here"
        return 0
    fi
    run_hook "$(payload)"
    measured
    chmod 600 "$TEST_TMPDIR/status.json"
    assert_eq "0||" "$RC|$OUT|$ERR" "unreadable status file: pass, silent"
}
run_test "unreadable status file: silent, exit 0" test_unreadable_status_passes

test_no_active_account_passes() {
    write_status 99
    python3 - "$TEST_TMPDIR/status.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
for a in d["accounts"]:
    a["active"] = False
d["activeAccountNumber"] = 7
json.dump(d, open(p, "w"))
PY
    run_hook "$(payload)"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "no account is active and activeAccountNumber names none: pass" || return 1
    python3 - "$TEST_TMPDIR/status.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d.pop("activeAccountNumber")
json.dump(d, open(p, "w"))
PY
    run_hook "$(payload)"
    assert_eq "0||" "$RC|$OUT|$ERR" "no active flag and no activeAccountNumber: pass"
}
run_test "no active account: silent, exit 0" test_no_active_account_passes

test_no_pct_passes() {
    write_status null
    run_hook "$(payload)"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "pct null: pass" || return 1
    python3 - "$TEST_TMPDIR/status.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["accounts"][1]["usage"] = {"fiveHour": {"pct": 99.0}}
json.dump(d, open(p, "w"))
PY
    run_hook "$(payload)"
    assert_eq "0||" "$RC|$OUT|$ERR" "no sevenDay block (a 5-hour pct does not count): pass" || return 1
    python3 - "$TEST_TMPDIR/status.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["accounts"][1]["usage"] = {"sevenDay": {"pct": "lots"}}
json.dump(d, open(p, "w"))
PY
    run_hook "$(payload)"
    assert_eq "0||" "$RC|$OUT|$ERR" "a non-numeric pct: pass"
}
run_test "no usable 7-day pct (null, absent, non-numeric): silent, exit 0" test_no_pct_passes

test_other_tool_passes() {
    write_status 99
    local p
    p=$(python3 -c 'import json,sys; print(json.dumps({"session_id": sys.argv[1], "hook_event_name": "PreToolUse",
        "tool_name": "Bash", "tool_input": {"command": "echo Agent", "prompt": "x"}}))' "$SID")
    run_hook "$p"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "a tool that is not Agent/Task is not gated"
}
run_test "a tool other than Agent/Task passes at 99 %" test_other_tool_passes

test_unwritable_state_passes() {
    write_status 95
    : > "$TEST_TMPDIR/not-a-dir"
    AGENT_BUDGET_GATE_STATE_DIR="$TEST_TMPDIR/not-a-dir/state" run_hook "$(payload)"
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "the warning cannot be recorded, so a refusal could never be retried: pass"
}
run_test "state dir cannot be written: fail open (a block it cannot lift would lock the Agent tool)" \
    test_unwritable_state_passes

test_malformed_stdin_passes() {
    write_status 99
    run_hook '{"tool_name": "Agent", "tool_input": {"prompt": "x"'
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "truncated JSON: pass, silent" || return 1
    run_hook ''
    assert_eq "0||" "$RC|$OUT|$ERR" "empty stdin: pass, silent" || return 1
    run_hook '["Agent"]'
    assert_eq "0||" "$RC|$OUT|$ERR" "JSON that is not an object: pass, silent" || return 1
    run_hook '{"tool_name": "Agent", "tool_input": "Build it"}'
    assert_eq "0||" "$RC|$OUT|$ERR" "tool_input that is not an object: pass, silent"
}
run_test "malformed, empty or non-object stdin: silent, exit 0" test_malformed_stdin_passes

test_python_failure_passes() {
    write_status 99
    local shim="$TEST_TMPDIR/shimbin"
    mkdir -p "$shim"
    printf '#!/usr/bin/env bash\necho "python3: broken on purpose" >&2\nexit 1\n' > "$shim/python3"
    chmod +x "$shim/python3"
    local pl errf="$TEST_TMPDIR/err2.txt"
    pl=$(payload)
    RC=0
    OUT=$(printf '%s' "$pl" | PATH="$shim:$PATH" CSWAP_STATUS_FILE="$TEST_TMPDIR/status.json" \
          AGENT_BUDGET_GATE_STATE_DIR="$(state_dir)" bash "$HOOK" 2>"$errf") || RC=$?
    ERR=$(cat "$errf")
    measured
    assert_eq "0" "$RC" "the hook's own failure never blocks an Agent call" || return 1
    assert_eq "" "$OUT" "and prints nothing"
}
run_test "python3 failing: the hook degrades to allow (exit 0)" test_python_failure_passes

# ── Through safe-run.sh, as registered ───────────────────────────────────────

test_through_safe_run() {
    [[ -f "$HOOK" ]] || { echo "    hook not built yet" >&2; return 1; }
    mkdir -p "$HOME/.claude/hooks"
    cp "$SAFE_RUN" "$HOOK" "$REPO_ROOT/global/hooks/lib-portable.sh" "$HOME/.claude/hooks/"
    write_status 95 "$HOME/.local/state/cswap-fleet/status.json"
    local pl errf="$TEST_TMPDIR/err3.txt"
    pl=$(payload)
    RC=0
    OUT=$(printf '%s' "$pl" | bash "$HOME/.claude/hooks/safe-run.sh" agent-budget-gate.sh 2>"$errf") || RC=$?
    ERR=$(cat "$errf")
    measured
    assert_eq "2" "$RC" "safe-run passes the deliberate block through" || return 1
    assert_contains "$ERR" "agent-budget-gate (CFG-1435)" "with its message on stderr" || return 1
    RC=0
    OUT=$(printf '%s' "$pl" | bash "$HOME/.claude/hooks/safe-run.sh" agent-budget-gate.sh 2>"$errf") || RC=$?
    ERR=$(cat "$errf")
    measured
    assert_eq "0||" "$RC|$OUT|$ERR" "and the identical retry passes silently through safe-run"
}
run_test "through safe-run.sh: block passes through as exit 2, the retry stays silent" test_through_safe_run

# ── Registration ─────────────────────────────────────────────────────────────

test_settings_registration() {
    local m
    m=$(python3 -c "
import json
s = json.load(open('$SETTINGS'))
for g in s['hooks']['PreToolUse']:
    for h in g['hooks']:
        if h.get('type') == 'command' and h['command'] == 'bash ~/.claude/hooks/safe-run.sh agent-budget-gate.sh':
            print(g['matcher'])")
    echo "    measured: matcher='$m'"
    [[ -n "$m" && "$m" != *$'\n'* && "Agent" =~ ^($m)$ && "Task" =~ ^($m)$ && ! "Bash" =~ ^($m)$ ]] && ok=0 || ok=1
    assert_eq "0" "$ok" "registered once, via safe-run.sh, with a matcher covering Agent and Task but not Bash (matcher: '$m')"
}
run_test "settings template: registered once via safe-run.sh under a matcher covering Agent and Task" \
    test_settings_registration

test_hook_size() {
    [[ -f "$HOOK" ]] || return 1
    local lines
    lines=$(wc -l < "$HOOK" | tr -d ' ')
    echo "    measured: $lines lines (check 13 warns at 200, splits at 300)"
    [[ "$lines" -le 200 ]] || { echo "    hook over check 13's 200-line warning" >&2; return 1; }
}
run_test "hook stays under check 13's 200-line warning" test_hook_size

# The hook ships to the public template (the owner, 2026-12-11): neither its message nor its comments
# name a person. The owner's initials as a word and a he/him pronoun for the user were the owner-specific wording.
test_hook_names_no_person() {
    [[ -f "$HOOK" ]] || return 1
    local hits
    hits=$(grep -nwE 'MG|him|his|he' "$HOOK" || true)
    echo "    measured: ${hits:-no hit}"
    assert_eq "" "$hits" "no 'MG' and no he/him/his for the user anywhere in the hook"
}
run_test "the hook names no person (owner-neutral wording, ships to the template)" test_hook_names_no_person

suite_summary
