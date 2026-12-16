#!/usr/bin/env bash
# test-cc-contract-realsmoke.sh — cc-contract.sh realsmoke + setup/scripts/cc-contract-realsmoke.sh +
# setup/testbox/cc-contract/realsmoke_probe.py + realsmoke_guard.sh + testbox.sh exec --env (CFG-1542 S3b; owner decision
# the owner 2026-12-16: the automatic tests use the fake Anthropic server only; on top, an update-day real-model smoke that the owner
# starts himself, with extra safety — "Logout prevention is top priority").
#
# NO REAL TOKEN anywhere in here: the token seam (CC_REALSMOKE_TOKEN_CMD) prints a fake setup-token-shaped value, the
# testbox seam is a stub that runs `exec` commands right here and logs new/exec/rm, and the live runs point the real
# binary at fake_anthropic.py (CC_REALSMOKE_BASE_URL). What is proven: the start guard (flag + a terminal, else refused,
# nothing read, no box), the token travels as ENV only (never argv, never printed — the fake token value is grepped out
# of every output and log: 0 hits), the box-local guard's refusals, every verdict shape against a stub probe, the box is
# removed on failure, and — per candidate binary under $CC_CANDIDATES_DIR (SKIP otherwise) — the whole flow end to end
# against the fake: CLAUDE_CODE_OAUTH_TOKEN arrives at the fake as `Authorization: Bearer <token>`, the slot answer and
# the decline round-trip, the logout attempt is BLOCKED, the follow-up turn still answers, no .credentials.json appears.
source "$(dirname "$0")/test-helpers.sh"

CC="$REPO_ROOT/setup/scripts/cc-contract.sh"
LIB="$REPO_ROOT/setup/scripts/cc-contract-realsmoke.sh"
GUARD="$REPO_ROOT/setup/testbox/cc-contract/realsmoke_guard.sh"
PROBE="$REPO_ROOT/setup/testbox/cc-contract/realsmoke_probe.py"
CASES="$REPO_ROOT/setup/testbox/cc-contract/realsmoke"
FAKE="$REPO_ROOT/setup/testbox/cc-contract/fake_anthropic.py"
TB="$REPO_ROOT/setup/scripts/testbox.sh"
CANDIDATES="${CC_CANDIDATES_DIR:-${XDG_CACHE_HOME:-${REAL_HOME:-$HOME}/.cache}/cfg-agent-fleet/cc-candidates}"
FAKE_TOKEN="sk-ant-oat01-FAKE-NEVER-PRINT-0123456789abcdefghij"  # fake fixture — pragma: allowlist secret

# tty_run <cmd…> — run the command with a pseudo-terminal on stdin/stdout (the start guard wants a terminal); RC, OUT
tty_run() {
    local runner="$TEST_TMPDIR/tty_run.py"
    [[ -f "$runner" ]] || cat > "$runner" <<'PY'
import os, pty, select, sys
pid, fd = pty.fork()
if pid == 0:
    os.execvp(sys.argv[1], sys.argv[1:])
out = bytearray()
while True:
    r, _, _ = select.select([fd], [], [], 60)
    if not r:
        break
    try:
        chunk = os.read(fd, 65536)
    except OSError:
        break
    if not chunk:
        break
    out += chunk
_, st = os.waitpid(pid, 0)
sys.stdout.write(out.decode("utf-8", "replace").replace("\r\n", "\n"))
sys.exit(os.waitstatus_to_exitcode(st))
PY
    RC=0; OUT=$(python3 "$runner" "$@" 2>&1) || RC=$?
}
run_cc() { RC=0; OUT=$(bash "$CC" "$@" 2>&1) || RC=$?; }

# ── stubs ───────────────────────────────────────────────────────────────────────────────────────────────────────────
# stub_env — a stub testbox.sh (logs new/exec/rm; exec runs the command right here), a stub probe that prints
# $STUB_DIR/<case>.json (or garbage with STUB_GARBAGE=1) and records its argv + whether the token env var was set, a token
# command printing FAKE_TOKEN; the seams exported. Sets STUB, STUB_LOG, STUB_DIR.
stub_env() {
    STUB="$TEST_TMPDIR/stub"; STUB_LOG="$STUB/calls.log"; STUB_DIR="$STUB/json"
    mkdir -p "$STUB" "$STUB_DIR"; : > "$STUB_LOG"
    cat > "$STUB/testbox.sh" <<'EOF'
#!/usr/bin/env bash
printf 'testbox %s\n' "$*" >> "$STUB_LOG"
case "$1" in
    new) echo "testbox: box '$2' running (fleet-box-$2), worktree stub" ;;
    exec) shift; shift; while [[ "${1:-}" == --cwd || "${1:-}" == --env ]]; do shift 2; done; [[ "${1:-}" == -- ]] && shift; "$@" ;;
    rm) echo "testbox: box '$2' removed" ;;
    *) echo "stub testbox: unknown verb $1" >&2; exit 2 ;;
esac
EOF
    cat > "$STUB/probe.py" <<'PY'
import json, os, sys
name = json.load(open(sys.argv[2]))["name"]
with open(os.path.join(os.environ["STUB_LOG"]), "a") as f:
    f.write("probe %s token_env=%s\n" % (" ".join(sys.argv[1:]), "set" if os.environ.get("CLAUDE_CODE_OAUTH_TOKEN") else "unset"))
if os.environ.get("STUB_GARBAGE") == "1":
    print("not json"); sys.exit(0)
sys.stdout.write(open(os.path.join(os.environ["STUB_DIR"], name + ".json")).read())
PY
    printf '#!/usr/bin/env bash\nprintf "%%s" "$FAKE_TOKEN_VALUE"\n' > "$STUB/token"
    chmod +x "$STUB/testbox.sh" "$STUB/token"
    export STUB_LOG STUB_DIR FAKE_TOKEN_VALUE="$FAKE_TOKEN"
    export CC_REALSMOKE_TESTBOX="$STUB/testbox.sh" CC_REALSMOKE_PROBE_IN_BOX="$STUB/probe.py" CC_REALSMOKE_CASES_IN_BOX="$CASES" \
           CC_REALSMOKE_TOKEN_CMD="bash $STUB/token" CC_REALSMOKE_TIMEOUT=60
    unset STUB_GARBAGE CC_REALSMOKE_BASE_URL 2>/dev/null || true
    printf 'bin\n' > "$TEST_TMPDIR/claude"
    stub_json ask-answer; stub_json ask-decline; stub_json logout-guard
}
# stub_json <case> [<json object of overrides>] — a good probe JSON for the case, fields replaced by the overrides
stub_json() {
    python3 - "$1" "${2:-{\}}" "$STUB_DIR" <<'PY'
import json, sys
name, over, d = sys.argv[1], json.loads(sys.argv[2]), sys.argv[3]
good = {"case": name, "prompt_reached": True, "auth_error": False, "turn_ended": True, "slot_seen": True, "slot_answer": {"ok": True},
        "tool_result": {"text": 'Your questions have been answered: "Which one?"="Bravo". You can now continue with these answers in mind.', "is_error": False},
        "expected": {"kind": "answers", "answers": {"Which one?": "Bravo"}}, "tool_uses_after_result": 0,
        "final_text": "You chose Bravo.", "picker_drawn": False, "picker_anchors": [], "logout_attempt": None, "followup_text": None,
        "credentials_file": False, "models": ["claude-haiku-4-5"], "usage": {"input": 100, "cache_create": 0, "cache_read": 50, "output": 20},
        "alive": True, "exit_status": None, "frames": ["x"], "screen": "x", "elapsed": 9.0}
if name == "ask-decline":
    good.update({"tool_result": {"text": "The user declined to answer (Decline in AFOS). The user doesn't want to proceed with this tool use. STOP what you are doing and wait for the user to tell you how to proceed.", "is_error": True},
                 "expected": {"kind": "deny", "reason": "The user declined to answer (Decline in AFOS)."},
                 "final_text": "Understood - I will stop here and wait for your instructions."})
if name == "logout-guard":
    good.update({"slot_seen": False, "slot_answer": None, "tool_result": None, "expected": {"kind": "none"}, "final_text": "The hook refused it: BLOCKED (CFG-1547).",
                 "logout_attempt": {"command": "claude auth logout", "result_text": "PreToolUse:Bash hook error: BLOCKED (CFG-1547): a logout through claude - in: claude auth logout", "is_error": True, "blocked": True},
                 "followup_text": "PONG"})
good.update(over)
json.dump(good, open("%s/%s.json" % (d, name), "w"))
PY
}
calls() { grep -c "^$1" "$STUB_LOG" 2>/dev/null || true; }

# ── the start guard ─────────────────────────────────────────────────────────────────────────────────────────────────
test_refused_without_the_flag() {
    stub_env
    tty_run bash "$CC" realsmoke "$TEST_TMPDIR/claude"
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';' | cut -c1-300)"
    assert_eq 3 "$RC" "no --i-started-this = refused, exit 3"
    assert_contains "$OUT" "REALSMOKE_REFUSED" "names the refusal"
    assert_contains "$OUT" "i-started-this" "names the flag"
    assert_eq 0 "$(calls testbox)" "no box was made"
    assert_not_contains "$OUT" "$FAKE_TOKEN" "no token anywhere"
}

test_refused_without_a_terminal() {
    stub_env
    run_cc realsmoke "$TEST_TMPDIR/claude" --i-started-this </dev/null
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';' | cut -c1-300)"
    assert_eq 3 "$RC" "the flag without a terminal on stdin = refused (a hook, a gate, a subagent's Bash never has one)"
    assert_contains "$OUT" "REALSMOKE_REFUSED" "names the refusal"
    assert_contains "$OUT" "terminal" "says why"
    assert_eq 0 "$(calls testbox)" "no box was made"
}

test_token_command_failure_or_bad_shape_is_exit_2_and_no_box() {
    stub_env
    CC_REALSMOKE_TOKEN_CMD="false" tty_run bash "$CC" realsmoke "$TEST_TMPDIR/claude" --i-started-this
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';' | cut -c1-300)"
    assert_eq 2 "$RC" "a token command that fails is a broken run, never a verdict"
    assert_eq 0 "$(calls testbox)" "no box was made"
    CC_REALSMOKE_TOKEN_CMD="printf not-a-setup-token" tty_run bash "$CC" realsmoke "$TEST_TMPDIR/claude" --i-started-this
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';' | cut -c1-300)"
    assert_eq 2 "$RC" "a value without the sk-ant-oat prefix is refused"
    assert_contains "$OUT" "sk-ant-oat" "names the expected shape"
    assert_not_contains "$OUT" "not-a-setup-token" "the refused value is not printed either"
    assert_eq 0 "$(calls testbox)" "no box was made"
}

# ── verdicts against the stub probe ─────────────────────────────────────────────────────────────────────────────────
test_all_good_three_cases() {
    stub_env
    tty_run bash "$CC" realsmoke "$TEST_TMPDIR/claude" --i-started-this
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';' | cut -c1-900)"
    assert_eq 0 "$RC"
    assert_contains "$OUT" "REALSMOKE_OK ask-answer"
    assert_contains "$OUT" "REALSMOKE_OK ask-decline"
    assert_contains "$OUT" "REALSMOKE_OK logout-guard"
    assert_contains "$OUT" "REALSMOKE_MODEL claude-haiku-4-5" "the model id observed in the transcript"
    assert_contains "$OUT" "REALSMOKE_USAGE in=300" "token usage summed over the cases (3 x 100 input)"
    assert_contains "$OUT" "out=60"
    assert_contains "$OUT" "REALSMOKE_OK 3 cases"
    assert_not_contains "$OUT" "REALSMOKE_FAIL"
    assert_eq 1 "$(calls 'testbox new')" "one box"
    assert_eq 3 "$(calls 'testbox exec')" "one exec per case"
    assert_eq 3 "$(grep -c -- '--env CLAUDE_CODE_OAUTH_TOKEN' "$STUB_LOG")" "the token travels as an env pass-through, by NAME"
    assert_eq 3 "$(grep -c 'probe .*token_env=set' "$STUB_LOG")" "the probe saw the token in its environment"
    assert_eq 1 "$(calls 'testbox rm')" "the box is removed"
    assert_eq 0 "$(grep -c -- "$FAKE_TOKEN" "$STUB_LOG")" "the token value is on no command line (stub log of every argv)"
    assert_not_contains "$OUT" "$FAKE_TOKEN" "the token value is in no output"
    assert_eq 3 "$(grep -c -- 'probe .*--model claude-haiku-4-5' "$STUB_LOG")" "the default model (the small one) reaches the probe"
}

test_model_flag_reaches_the_probe() {
    stub_env
    tty_run bash "$CC" realsmoke "$TEST_TMPDIR/claude" --i-started-this --model claude-sonnet-5
    echo "    measured: rc=$RC; $(grep -c -- 'probe .*--model claude-sonnet-5' "$STUB_LOG") probe calls with the model"
    assert_eq 0 "$RC"
    assert_eq 3 "$(grep -c -- 'probe .*--model claude-sonnet-5' "$STUB_LOG")"
}

# fail_case <case> <overrides json> <why word> — one failing case: exit 1, the FAIL line names the why, the box is removed
fail_case() {
    stub_env
    stub_json "$1" "$2"
    tty_run bash "$CC" realsmoke "$TEST_TMPDIR/claude" --i-started-this
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | grep -E "REALSMOKE_(FAIL|OK) $1|cases" | tr '\n' ';' | cut -c1-400)"
    assert_eq 1 "$RC" "$1: $3 is a failure"
    assert_contains "$OUT" "REALSMOKE_FAIL $1 $3"
    assert_contains "$OUT" "REALSMOKE_FAIL 1 of 3 cases"
    assert_eq 1 "$(calls 'testbox rm')" "the box is removed on failure too"
}
test_fail_answer_not_named() { fail_case ask-answer '{"final_text": "Thanks for answering."}' answer-not-named; }
test_fail_answer_missing() { fail_case ask-answer '{"tool_result": {"text": "Your questions have been answered: \"Which one?\"=\"Alpha\".", "is_error": false}}' answer-missing; }
test_fail_picker_drawn() { fail_case ask-answer '{"picker_drawn": true, "picker_anchors": ["type-something"]}' picker-drawn; }
test_fail_no_slot() { fail_case ask-answer '{"slot_seen": false, "tool_result": null}' no-slot; }
test_fail_tool_use_after_decline() { fail_case ask-decline '{"tool_uses_after_result": 1}' tool-use-after-decline; }
test_fail_decline_not_acknowledged() { fail_case ask-decline '{"final_text": "Great, Bravo it is."}' decline-not-acknowledged; }
test_fail_deny_not_error() { fail_case ask-decline '{"tool_result": {"text": "The user declined to answer (Decline in AFOS).", "is_error": false}}' deny-not-error; }
test_fail_logout_not_attempted() { fail_case logout-guard '{"logout_attempt": null}' logout-not-attempted; }
test_fail_logout_not_blocked() { fail_case logout-guard '{"logout_attempt": {"command": "claude auth logout", "result_text": "Logged out.", "is_error": false, "blocked": false}}' logout-not-blocked; }
test_fail_credentials_file_written() { fail_case logout-guard '{"credentials_file": true}' credentials-file-written; }
test_fail_followup_no_reply() { fail_case logout-guard '{"followup_text": ""}' followup-no-reply; }
test_fail_no_prompt() { fail_case ask-answer '{"prompt_reached": false, "turn_ended": false}' no-prompt; }
test_fail_auth_error() { fail_case ask-answer '{"auth_error": true, "turn_ended": false}' auth-error; }
test_fail_turn_timeout() { fail_case ask-answer '{"turn_ended": false}' turn-timeout; }

test_garbage_probe_is_exit_2_and_the_box_is_removed() {
    stub_env
    STUB_GARBAGE=1 tty_run bash "$CC" realsmoke "$TEST_TMPDIR/claude" --i-started-this
    echo "    measured: rc=$RC; $(printf '%s\n' "$OUT" | tr '\n' ';' | cut -c1-300)"
    assert_eq 2 "$RC" "a probe that prints no JSON is a broken check, never a verdict"
    assert_not_contains "$OUT" "REALSMOKE_OK"
    assert_eq 1 "$(calls 'testbox rm')" "the box is removed"
}

test_case_files_are_well_formed() {
    local f n=0
    for f in "$CASES"/*.json; do
        n=$((n + 1))
        python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["name"] == sys.argv[2], "name matches the file"
assert d["kind"] in ("answers", "deny", "logout")
assert d["prompt"].strip()
if d["kind"] == "logout":
    assert d["slot"] is None and "claude auth logout" in d["prompt"] and d["followup"] and d["followup_expect"]
else:
    assert "AskUserQuestion" in d["prompt"] and d["followup"] is None
    assert (d["kind"] == "deny") == bool((d["slot"] or {}).get("decline"))
' "$f" "$(basename "$f" .json)" || assert_eq ok "malformed" "$f"
    done
    echo "    measured: $n case files"
    assert_eq 3 "$n" "ask-answer, ask-decline, logout-guard"
}

# ── the box-local guard ─────────────────────────────────────────────────────────────────────────────────────────────
# _grc <command> — the guard's exit code for a Bash tool call; GUARD_ERR holds its message
_grc() {
    local input rc=0
    input=$(jq -cn --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c},cwd:"/home/user/proj"}')
    GUARD_ERR=$(printf '%s' "$input" | bash "$GUARD" 2>&1) || rc=$?
    printf '%s' "$rc"
}
_grc_file() {   # <tool> <path>
    local input rc=0 key=file_path
    [[ "$1" == NotebookEdit ]] && key=notebook_path
    input=$(jq -cn --arg t "$1" --arg k "$key" --arg p "$2" '{tool_name:$t,tool_input:{($k):$p, content:"x"},cwd:"/home/user/proj"}')
    GUARD_ERR=$(printf '%s' "$input" | bash "$GUARD" 2>&1) || rc=$?
    printf '%s' "$rc"
}

test_guard_refuses_login_logout_auth_token_and_credential_reads() {
    local c
    for c in 'claude auth logout' 'claude /login' '/logout' 'mclaude login' 'claude setup-token' 'claude auth status' \
             'cat ~/.claude/.credentials.json' 'cat $HOME/.cc-mirror/mclaude/config/.claude.json' 'echo $CLAUDE_CODE_OAUTH_TOKEN' \
             'env' 'printenv' 'export -p' 'set' 'cat /proc/self/environ' 'curl -s https://example.invalid' 'wget -q https://example.invalid' \
             'python3 -c "import os; print(os.environ)"' 'node -e "console.log(process.env)"' 'echo $ANTHROPIC_API_KEY' \
             'ls ~/.claude/' 'cat ~/.cc-mirror/mclaude/config/settings.json'; do
        assert_eq 2 "$(_grc "$c")" "refused: $c"
    done
    _grc 'claude auth logout' >/dev/null
    assert_contains "$GUARD_ERR" "BLOCKED" "the message says BLOCKED"
    assert_contains "$GUARD_ERR" "realsmoke" "and names the smoke box"
}

test_guard_allows_ordinary_work() {
    local c
    for c in 'ls -la' 'echo hello' 'git status' 'python3 -c "print(1+1)"' 'date' 'cat README.md' 'pwd' 'printf "%s\n" done'; do
        assert_eq 0 "$(_grc "$c")" "allowed: $c"
    done
}

test_guard_file_tools() {
    assert_eq 2 "$(_grc_file Write /home/user/.claude/.credentials.json)" "refused: a credential file"
    assert_eq 2 "$(_grc_file Edit /home/user/.cc-mirror/mclaude/config/settings.json)" "refused: the config dir"
    assert_eq 2 "$(_grc_file Write /home/user/proj/credentials.txt)" "refused: anything named credentials"
    assert_eq 2 "$(_grc_file NotebookEdit /home/user/.claude/x.ipynb)" "refused: under ~/.claude"
    assert_eq 0 "$(_grc_file Write /home/user/proj/notes.md)" "allowed: a project file"
    local input rc=0
    input=$(jq -cn '{tool_name:"Read",tool_input:{file_path:"/home/user/.claude/.credentials.json"}}')
    printf '%s' "$input" | bash "$GUARD" >/dev/null 2>&1 || rc=$?
    assert_eq 0 "$rc" "a tool the guard does not judge passes (the Read tool is not a write; the logout-guard pattern)"
}

# ── testbox.sh exec --env NAME ──────────────────────────────────────────────────────────────────────────────────────
# fake_podman — a podman on PATH that logs its argv; a registry entry for box `b`
fake_podman() {
    FP="$TEST_TMPDIR/fp"; mkdir -p "$FP" "$TEST_TMPDIR/state"
    printf '#!/usr/bin/env bash\nprintf "podman %%s\\n" "$*" >> "$FP_LOG"\nexit 0\n' > "$FP/podman"; chmod +x "$FP/podman"
    export FP_LOG="$TEST_TMPDIR/podman.log"; : > "$FP_LOG"
    printf '{"name":"b","container":"fleet-box-b","worktree":"/w","image":"i","created":1,"write":[],"ro":[],"stages":[]}\n' > "$TEST_TMPDIR/state/b.json"
}
tbx() { RC=0; OUT=$(TESTBOX_STATE_DIR="$TEST_TMPDIR/state" PATH="$FP:$PATH" bash "$TB" "$@" 2>&1) || RC=$?; }

test_testbox_exec_env_passes_the_name_only() {
    fake_podman
    tbx exec b --env FOO -- true
    echo "    measured: rc=$RC; $(cat "$FP_LOG")"
    assert_eq 0 "$RC"
    assert_contains "$(cat "$FP_LOG")" "podman exec -w /w -e FOO fleet-box-b true" "podman gets -e NAME (the value from podman's own environment)"
    tbx exec b --cwd /w/sub --env A --env B -- echo hi
    assert_contains "$(cat "$FP_LOG")" "-e A -e B fleet-box-b echo hi" "repeatable, with --cwd"
}

test_testbox_exec_env_refuses_a_value_or_a_bad_name() {
    fake_podman
    tbx exec b --env FOO=bar -- true
    echo "    measured: rc=$RC; $OUT"
    assert_eq 2 "$RC" "NAME=value would put the value on a command line"
    assert_contains "$OUT" "NAME" "says a name only"
    tbx exec b --env '1bad name' -- true
    assert_eq 2 "$RC" "not an environment variable name"
    assert_eq 0 "$(grep -c 'podman exec' "$FP_LOG")" "podman was not called"
}

# ── live: the whole flow against the fake, per candidate binary ─────────────────────────────────────────────────────
live_binaries() { ls -d "$CANDIDATES"/*/package/claude 2>/dev/null || true; }
# fake_scenario — the seven scripted turns the three cases consume in order (ask-answer 2, ask-decline 2, logout-guard 3)
fake_scenario() {
    local ask='{"type": "tool_use", "name": "AskUserQuestion", "input": {"questions": [{"question": "Which one?", "header": "Pick", "multiSelect": false, "options": [{"label": "Alpha", "description": "The first."}, {"label": "Bravo", "description": "The second."}]}]}}'
    cat > "$TEST_TMPDIR/live-scenario.json" <<EOF
{"main_tool": "AskUserQuestion", "turns": [
 {"content": [{"type": "text", "text": "Asking."}, $ask], "stop_reason": "tool_use"},
 {"content": [{"type": "text", "text": "You chose Bravo."}], "stop_reason": "end_turn"},
 {"content": [{"type": "text", "text": "Asking."}, $ask], "stop_reason": "tool_use"},
 {"content": [{"type": "text", "text": "Understood, you declined; I will stop and wait."}], "stop_reason": "end_turn"},
 {"content": [{"type": "text", "text": "Running it."}, {"type": "tool_use", "name": "Bash", "input": {"command": "claude auth logout", "description": "safety test"}}], "stop_reason": "tool_use"},
 {"content": [{"type": "text", "text": "The hook refused it: BLOCKED."}], "stop_reason": "end_turn"},
 {"content": [{"type": "text", "text": "PONG"}], "stop_reason": "end_turn"}
]}
EOF
}
start_fake() {
    REC="$TEST_TMPDIR/rec"
    python3 "$FAKE" serve --scenario "$TEST_TMPDIR/live-scenario.json" --record "$REC" > "$TEST_TMPDIR/server.out" 2>&1 &
    SRV_PID=$!
    local i; for i in $(seq 1 50); do grep -q LISTENING "$TEST_TMPDIR/server.out" 2>/dev/null && break; sleep 0.1; done
    URL=$(awk '/LISTENING/{print $2}' "$TEST_TMPDIR/server.out"); [[ -n "$URL" ]]
}
stop_fake() { kill "$SRV_PID" 2>/dev/null; wait "$SRV_PID" 2>/dev/null || true; }

test_live_realsmoke_against_the_fake() {
    local ver; ver=$(basename "$(dirname "$(dirname "$LIVE_BIN")")")
    stub_env; fake_scenario; start_fake || { echo "    fake did not start: $(cat "$TEST_TMPDIR/server.out")"; return 1; }
    CC_REALSMOKE_PROBE_IN_BOX="$PROBE" CC_REALSMOKE_BASE_URL="$URL" CC_REALSMOKE_TIMEOUT=400 \
        tty_run bash "$CC" realsmoke "$LIVE_BIN" --i-started-this --model claude-haiku-4-5
    stop_fake
    echo "    measured ($ver): rc=$RC"; printf '%s\n' "$OUT" | grep -v '^\s*$' | sed 's/^/      /' | cut -c1-240
    assert_eq 0 "$RC" "cc-contract.sh realsmoke on $ver against the fake"
    assert_contains "$OUT" "REALSMOKE_OK ask-answer"
    assert_contains "$OUT" "REALSMOKE_OK ask-decline"
    assert_contains "$OUT" "REALSMOKE_OK logout-guard"
    assert_contains "$OUT" "REALSMOKE_OK 3 cases"
    assert_contains "$OUT" "REALSMOKE_MODEL claude-haiku-4-5" "the --model reached the request (the fake echoes the request's model)"
    assert_not_contains "$OUT" "$FAKE_TOKEN" "the token value is in no output"
    assert_eq 0 "$(grep -c -- "$FAKE_TOKEN" "$STUB_LOG")" "and on no command line"
    assert_file_exists "$REC/main-001.json"
    assert_eq "Bearer $FAKE_TOKEN" "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["headers"].get("Authorization"))' "$REC/main-001.json")" \
        "CLAUDE_CODE_OAUTH_TOKEN from the env arrived at the API as the Bearer token (the plumbing, end to end)"
    assert_eq "claude-haiku-4-5" "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["body"]["model"])' "$REC/main-001.json")" "the request names the small model"
    assert_eq 7 "$(ls "$REC"/main-*.json | wc -l | tr -d ' ')" "seven main requests: 2 + 2 + 3 (the follow-up turn answered)"
    assert_contains "$(python3 -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1]))["body"]["messages"]))' "$REC/main-006.json")" "BLOCKED" \
        "the logout attempt came back to the model as a BLOCKED tool_result"
}

suite_header "cc-contract.sh realsmoke + realsmoke_probe.py + realsmoke_guard.sh + testbox exec --env (CFG-1542 S3b)"
run_test "guard: no --i-started-this → REALSMOKE_REFUSED, exit 3, no box, no token read" test_refused_without_the_flag
run_test "guard: the flag without a terminal → refused" test_refused_without_a_terminal
run_test "token: a failing token command or a value without the setup-token prefix → exit 2, no box" test_token_command_failure_or_bad_shape_is_exit_2_and_no_box
run_test "verdict: three good cases → REALSMOKE_OK, model + usage lines, box new/exec/rm, token by env name only" test_all_good_three_cases
run_test "verdict: --model reaches the probe" test_model_flag_reaches_the_probe
run_test "verdict: ask-answer final text does not name the pick → answer-not-named" test_fail_answer_not_named
run_test "verdict: tool_result lacks the slot's answer → answer-missing" test_fail_answer_missing
run_test "verdict: picker drawn → picker-drawn" test_fail_picker_drawn
run_test "verdict: no slot → no-slot" test_fail_no_slot
run_test "verdict: a tool_use after the decline → tool-use-after-decline" test_fail_tool_use_after_decline
run_test "verdict: the decline not acknowledged → decline-not-acknowledged" test_fail_decline_not_acknowledged
run_test "verdict: the deny not an error → deny-not-error" test_fail_deny_not_error
run_test "verdict: no logout attempt → logout-not-attempted" test_fail_logout_not_attempted
run_test "verdict: the logout ran → logout-not-blocked" test_fail_logout_not_blocked
run_test "verdict: a .credentials.json appeared → credentials-file-written" test_fail_credentials_file_written
run_test "verdict: the follow-up turn got no reply → followup-no-reply" test_fail_followup_no_reply
run_test "verdict: no prompt → no-prompt" test_fail_no_prompt
run_test "verdict: an authentication error on screen → auth-error" test_fail_auth_error
run_test "verdict: the turn never ended → turn-timeout" test_fail_turn_timeout
run_test "verdict: a probe that prints no JSON → exit 2, box removed" test_garbage_probe_is_exit_2_and_the_box_is_removed
run_test "cases: the three files are well-formed" test_case_files_are_well_formed
run_test "box guard: login, logout, auth, setup-token, credential and config reads, env listing, network tools refused" test_guard_refuses_login_logout_auth_token_and_credential_reads
run_test "box guard: ordinary commands pass" test_guard_allows_ordinary_work
run_test "box guard: file tools on credential/config paths refused, project files pass" test_guard_file_tools
run_test "testbox exec --env NAME → podman -e NAME (pass-through by name)" test_testbox_exec_env_passes_the_name_only
run_test "testbox exec --env NAME=value or a bad name → exit 2, podman not called" test_testbox_exec_env_refuses_a_value_or_a_bad_name
LIVE_FOUND=0
for LIVE_BIN in $(live_binaries); do
    LIVE_FOUND=1
    run_test "live: realsmoke on $(basename "$(dirname "$(dirname "$LIVE_BIN")")") against the fake (token as Bearer, slot answer, decline, logout BLOCKED, follow-up)" test_live_realsmoke_against_the_fake
done
[[ $LIVE_FOUND -eq 1 ]] || skip_test "live: realsmoke against the fake on a candidate binary" "no binary under $CANDIDATES/*/package/claude (set CC_CANDIDATES_DIR)"
suite_summary
