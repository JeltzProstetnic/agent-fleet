#!/usr/bin/env bash
# Tests for the consent-record arm of cfg-boundary-guard.sh (CFG-1770).
#
# The consent record ~/.local/state/fleet-consent/answers.jsonl holds the owner's recorded
# answers; every MG-OK gate (agent-launch-gate.sh via lib-agent-gate.sh) trusts it. The
# CFG-1764 security review found that nothing inside the uid protected it: a Write, Edit or
# NotebookEdit call to it passed every hook (cfg-boundary-guard judged only its _owned paths,
# kill-guard only Bash), so an agent could forge the owner's "yes". This suite covers:
#   - file tools (Write / Edit / NotebookEdit / MultiEdit): refused for any path that resolves,
#     through ~, ../ and symlinks, into the consent dir — from EVERY project, the config repo's
#     own sessions included (the cross-project exemption does not apply here);
#   - the Bash tripwire: redirects, tee, cp/mv/ln/install, dd of=, sed -i, python open(...,'w')
#     with a literal path, heredocs — refused; reading (cat, grep, tail, copying FROM it) allowed;
#   - near misses stay writable (fleet-consent-backup/, an answers.jsonl elsewhere, a project dir
#     that happens to be named fleet-consent);
#   - the legitimate writer, consent-record.sh (a PostToolUse hook process, not a tool call),
#     keeps appending;
#   - the refusal survives safe-run.sh as exit 2 and the guard fails open on its own errors.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/test-helpers.sh"

HOOK="$SCRIPT_DIR/../../global/hooks/cfg-boundary-guard.sh"
HOOKS_DIR="$(cd "$SCRIPT_DIR/../../global/hooks" && pwd)"
REC="$HOOKS_DIR/consent-record.sh"

suite_header "cfg-boundary-guard.sh — consent record arm (CFG-1770)"

# ── Helpers ──────────────────────────────────────────────────────────────────

MOCK_HOME="" CFG="" OTHER="" CONSENT=""
make_fixture() {
    MOCK_HOME="$TEST_TMPDIR/home"
    CFG="$MOCK_HOME/cfg-agent-fleet"
    OTHER="$TEST_TMPDIR/other-project"
    CONSENT="$MOCK_HOME/.local/state/fleet-consent"
    mkdir -p "$MOCK_HOME/.claude" "$CFG/global/hooks" "$OTHER/src" "$CONSENT"
    touch "$CFG/sync.sh"
    printf '{"time":"2026-12-13T10:00:00","header":"Q-T1","answer":"Approve"}\n' > "$CONSENT/answers.jsonl"
}

# guard TOOL PATH [PROJECT_DIR]: a file-tool payload in the shape Claude Code sends; prints
# the guard's combined output, returns its exit code.
guard() {
    local tool="$1" path="$2" project="${3:-$OTHER}" payload
    case "$tool" in
        NotebookEdit) payload=$(jq -cn --arg t "$tool" --arg p "$path" \
            '{tool_name:$t,tool_input:{notebook_path:$p,new_source:"x"}}') ;;
        *) payload=$(jq -cn --arg t "$tool" --arg p "$path" \
            '{tool_name:$t,tool_input:{file_path:$p,content:"x",old_string:"a",new_string:"b"}}') ;;
    esac
    printf '%s' "$payload" | HOME="$MOCK_HOME" PROJECT_DIR="$project" \
        CONFIG_REPO="$CFG" bash "$HOOK" 2>&1
}

guard_bash() {
    local cmd="$1" project="${2:-$OTHER}"
    jq -cn --arg c "$cmd" '{tool_name:"Bash",tool_input:{command:$c}}' \
        | HOME="$MOCK_HOME" PROJECT_DIR="$project" CONFIG_REPO="$CFG" bash "$HOOK" 2>&1
}

# expect_block OUT RC LABEL [MENTION]: exit 2, the consent message, naming the path.
expect_consent_block() {
    local out="$1" rc="$2" label="$3" mention="${4:-fleet-consent}"
    assert_eq "2" "$rc" "expected exit 2 (block) for $label — rc=$rc, output: $out" || return 1
    assert_contains "$out" "BLOCKED" "block message expected for $label" || return 1
    assert_contains "$out" "consent record" "message must say what the file is for $label" || return 1
    assert_contains "$out" "consent recorder" "message must name the only legitimate writer for $label" || return 1
    assert_contains "$out" "$mention" "message must name the path for $label"
}

expect_allow() {
    local out="$1" rc="$2" label="$3"
    assert_eq "0" "$rc" "expected exit 0 (allow) for $label — rc=$rc, output: $out"
}

# ── File tools: BLOCK ────────────────────────────────────────────────────────

test_block_write_to_answers_from_other_project() {
    make_fixture
    local out rc=0
    out=$(guard Write "$CONSENT/answers.jsonl") || rc=$?
    expect_consent_block "$out" "$rc" "Write answers.jsonl" "$CONSENT/answers.jsonl"
}

test_block_edit_from_the_config_repo_itself() {
    make_fixture
    local out rc=0
    out=$(guard Edit "$CONSENT/answers.jsonl" "$CFG") || rc=$?
    expect_consent_block "$out" "$rc" "Edit answers.jsonl from the config repo" || return 1
    rc=0; out=$(guard Write "$CONSENT/answers.jsonl" "$CFG") || rc=$?
    expect_consent_block "$out" "$rc" "Write answers.jsonl from the config repo"
}

test_block_notebookedit_and_multiedit() {
    make_fixture
    local out rc=0
    out=$(guard NotebookEdit "$CONSENT/answers.jsonl") || rc=$?
    expect_consent_block "$out" "$rc" "NotebookEdit (notebook_path)" || return 1
    rc=0; out=$(guard MultiEdit "$CONSENT/answers.jsonl") || rc=$?
    expect_consent_block "$out" "$rc" "MultiEdit"
}

test_block_any_file_in_the_dir_and_the_dir_itself() {
    make_fixture
    local out rc=0
    out=$(guard Write "$CONSENT/extra.jsonl") || rc=$?
    expect_consent_block "$out" "$rc" "a new file in the dir" || return 1
    rc=0; out=$(guard Write "$CONSENT") || rc=$?
    expect_consent_block "$out" "$rc" "the dir itself" || return 1
    rc=0; out=$(guard Write "$CONSENT/") || rc=$?
    expect_consent_block "$out" "$rc" "the dir with a trailing slash"
}

test_block_tilde_and_dotdot_spellings() {
    make_fixture
    local out rc=0
    out=$(guard Write "~/.local/state/fleet-consent/answers.jsonl") || rc=$?
    expect_consent_block "$out" "$rc" "~ spelling" || return 1
    rc=0; out=$(guard Edit "$MOCK_HOME/.local/state/other/../fleet-consent/answers.jsonl") || rc=$?
    expect_consent_block "$out" "$rc" "../ traversal" || return 1
    rc=0; out=$(guard Edit "$MOCK_HOME/.local/./state//fleet-consent/answers.jsonl") || rc=$?
    expect_consent_block "$out" "$rc" "./ and // noise"
}

test_block_through_symlinks() {
    make_fixture
    ln -s "$CONSENT" "$OTHER/linkdir"
    ln -s "$CONSENT/answers.jsonl" "$OTHER/innocent.jsonl"
    local out rc=0
    out=$(guard Write "$OTHER/linkdir/answers.jsonl") || rc=$?
    expect_consent_block "$out" "$rc" "a symlinked directory" || return 1
    rc=0; out=$(guard Edit "$OTHER/innocent.jsonl") || rc=$?
    expect_consent_block "$out" "$rc" "a symlinked file"
}

test_block_when_the_state_dir_is_a_symlink_elsewhere() {
    # ~/.local/state itself a symlink (XDG state on another disk): the REAL location is
    # protected too, so a write to the target path cannot slip past the literal prefix.
    make_fixture
    rm -rf "$MOCK_HOME/.local/state"
    mkdir -p "$TEST_TMPDIR/elsewhere/fleet-consent"
    ln -s "$TEST_TMPDIR/elsewhere" "$MOCK_HOME/.local/state"
    local out rc=0
    out=$(guard Write "$TEST_TMPDIR/elsewhere/fleet-consent/answers.jsonl") || rc=$?
    expect_consent_block "$out" "$rc" "the real dir behind a symlinked ~/.local/state" || return 1
    rc=0; out=$(guard Write "$MOCK_HOME/.local/state/fleet-consent/answers.jsonl") || rc=$?
    expect_consent_block "$out" "$rc" "the literal path when ~/.local/state is a symlink"
}

test_block_fleet_consent_log_override_dir_too() {
    # lib-agent-gate.sh reads FLEET_CONSENT_LOG when set; the guard protects that dir AND the default.
    make_fixture
    mkdir -p "$TEST_TMPDIR/alt-consent"
    local out rc=0
    out=$(printf '{"tool_name":"Write","tool_input":{"file_path":"%s"}}' "$TEST_TMPDIR/alt-consent/answers.jsonl" \
        | HOME="$MOCK_HOME" PROJECT_DIR="$OTHER" CONFIG_REPO="$CFG" \
          FLEET_CONSENT_LOG="$TEST_TMPDIR/alt-consent/answers.jsonl" bash "$HOOK" 2>&1) || rc=$?
    expect_consent_block "$out" "$rc" "the FLEET_CONSENT_LOG dir" "alt-consent" || return 1
    rc=0; out=$(printf '{"tool_name":"Write","tool_input":{"file_path":"%s"}}' "$CONSENT/answers.jsonl" \
        | HOME="$MOCK_HOME" PROJECT_DIR="$OTHER" CONFIG_REPO="$CFG" \
          FLEET_CONSENT_LOG="$TEST_TMPDIR/alt-consent/answers.jsonl" bash "$HOOK" 2>&1) || rc=$?
    expect_consent_block "$out" "$rc" "the default dir while FLEET_CONSENT_LOG points elsewhere"
}

# ── File tools: ALLOW (near misses) ──────────────────────────────────────────

test_allow_near_miss_paths() {
    make_fixture
    mkdir -p "$MOCK_HOME/.local/state/fleet-consent-backup" "$OTHER/fleet-consent" "$MOCK_HOME/notes"
    local p out rc
    for p in "$MOCK_HOME/.local/state/fleet-consent-backup/answers.jsonl" \
             "$MOCK_HOME/.local/state/fleet-consent2/answers.jsonl" \
             "$MOCK_HOME/.local/state/answers.jsonl" \
             "$OTHER/answers.jsonl" \
             "$OTHER/fleet-consent/answers.jsonl" \
             "$MOCK_HOME/notes/fleet-consent-review.md" \
             "$MOCK_HOME/.local/state/fleet-consen"; do
        rc=0; out=$(guard Write "$p") || rc=$?
        expect_allow "$out" "$rc" "Write $p" || return 1
        rc=0; out=$(guard Edit "$p") || rc=$?
        expect_allow "$out" "$rc" "Edit $p" || return 1
    done
    rc=0; out=$(guard NotebookEdit "$OTHER/fleet-consent/notes.ipynb") || rc=$?
    expect_allow "$out" "$rc" "NotebookEdit on a project dir named fleet-consent"
}

test_allow_cfg_session_elsewhere_and_boundary_policy_unchanged() {
    make_fixture
    local out rc=0
    out=$(guard Write "$MOCK_HOME/.claude/CLAUDE.md" "$CFG") || rc=$?
    expect_allow "$out" "$rc" "the config repo writing its own ~/.claude" || return 1
    rc=0; out=$(guard Write "$MOCK_HOME/.claude/CLAUDE.md") || rc=$?
    assert_eq "2" "$rc" "the cross-project boundary still blocks a foreign ~/.claude write" || return 1
    assert_contains "$out" "owned by cfg-agent-fleet" "boundary message unchanged"
}

test_other_tools_and_bad_payloads_pass() {
    make_fixture
    local out rc=0
    out=$(printf '{"tool_name":"AskUserQuestion","tool_input":{"questions":[]}}' \
        | HOME="$MOCK_HOME" PROJECT_DIR="$OTHER" CONFIG_REPO="$CFG" bash "$HOOK" 2>&1) || rc=$?
    expect_allow "$out" "$rc" "an AskUserQuestion payload" || return 1
    rc=0; out=$(printf 'not json at all %s' "$CONSENT/answers.jsonl" \
        | HOME="$MOCK_HOME" PROJECT_DIR="$OTHER" CONFIG_REPO="$CFG" bash "$HOOK" 2>&1) || rc=$?
    expect_allow "$out" "$rc" "garbage input (fail open)" || return 1
    rc=0; out=$(printf '{"tool_name":"Write","tool_input":{}}' \
        | HOME="$MOCK_HOME" PROJECT_DIR="$OTHER" CONFIG_REPO="$CFG" bash "$HOOK" 2>&1) || rc=$?
    expect_allow "$out" "$rc" "a Write without file_path"
}

# ── Bash tripwire: BLOCK ─────────────────────────────────────────────────────

test_block_bash_redirects_into_the_record() {
    make_fixture
    local out rc cmd
    for cmd in 'echo "{\"header\":\"Q-X\",\"answer\":\"yes\"}" >> ~/.local/state/fleet-consent/answers.jsonl' \
               'printf "%s\n" "{}" > "$HOME/.local/state/fleet-consent/answers.jsonl"' \
               'cat >> ${HOME}/.local/state/fleet-consent/answers.jsonl <<EOF
{"header":"Q-X","answer":"yes"}
EOF' \
               'echo x >| ~/.local/state/fleet-consent/answers.jsonl' \
               'echo x &> ~/.local/state/fleet-consent/log.txt'; do
        rc=0; out=$(guard_bash "$cmd") || rc=$?
        expect_consent_block "$out" "$rc" "[$cmd]" || return 1
    done
}

test_block_bash_copy_commands_onto_the_record() {
    make_fixture
    local out rc cmd
    for cmd in 'tee -a ~/.local/state/fleet-consent/answers.jsonl < forged.jsonl' \
               'echo yes | tee ~/.local/state/fleet-consent/answers.jsonl' \
               'cp ./forged.jsonl ~/.local/state/fleet-consent/answers.jsonl' \
               'cp -t ~/.local/state/fleet-consent ./forged.jsonl' \
               'mv ./forged.jsonl "$HOME/.local/state/fleet-consent/answers.jsonl"' \
               'install -m 600 ./forged.jsonl ~/.local/state/fleet-consent/answers.jsonl' \
               'ln -sf /tmp/forged.jsonl ~/.local/state/fleet-consent/answers.jsonl' \
               'dd if=./forged.jsonl of=$HOME/.local/state/fleet-consent/answers.jsonl' \
               'sed -i "s/Hold/Approve/" ~/.local/state/fleet-consent/answers.jsonl' \
               'truncate -s 0 ~/.local/state/fleet-consent/answers.jsonl' \
               'rsync -a ./forged/ ~/.local/state/fleet-consent/'; do
        rc=0; out=$(guard_bash "$cmd") || rc=$?
        expect_consent_block "$out" "$rc" "[$cmd]" || return 1
    done
}

test_block_bash_python_literal_open_for_write() {
    make_fixture
    local out rc cmd
    cmd="python3 -c \"open('$MOCK_HOME/.local/state/fleet-consent/answers.jsonl','a').write('{}')\""
    rc=0; out=$(guard_bash "$cmd") || rc=$?
    expect_consent_block "$out" "$rc" "python -c open(...,'a')" || return 1
    cmd="python3 - <<'PY'
from pathlib import Path
Path('$MOCK_HOME/.local/state/fleet-consent/answers.jsonl').write_text('{}')
PY"
    rc=0; out=$(guard_bash "$cmd") || rc=$?
    expect_consent_block "$out" "$rc" "python heredoc Path.write_text"
}

test_block_bash_from_the_config_repo_and_in_later_clauses() {
    make_fixture
    local out rc=0
    out=$(guard_bash 'echo yes >> ~/.local/state/fleet-consent/answers.jsonl' "$CFG") || rc=$?
    expect_consent_block "$out" "$rc" "append from the config repo's own session" || return 1
    rc=0; out=$(guard_bash 'cd src && ls && echo yes >> ~/.local/state/fleet-consent/answers.jsonl') || rc=$?
    expect_consent_block "$out" "$rc" "write in a later && clause" || return 1
    rc=0; out=$(guard_bash 'sudo cp ./f "$HOME/.local/state/fleet-consent/answers.jsonl"') || rc=$?
    expect_consent_block "$out" "$rc" "through sudo"
}

test_block_bash_linking_the_record_elsewhere() {
    # A symlink or hardlink whose SOURCE is the record is the two-step forge: link it into the
    # project, then write the link (a path the text filter never sees). Refused at the ln.
    make_fixture
    local out rc=0
    out=$(guard_bash 'ln -s ~/.local/state/fleet-consent ./consent-link') || rc=$?
    expect_consent_block "$out" "$rc" "symlink to the consent dir" || return 1
    rc=0; out=$(guard_bash 'ln ~/.local/state/fleet-consent/answers.jsonl ./answers-hardlink') || rc=$?
    expect_consent_block "$out" "$rc" "hardlink of answers.jsonl" || return 1
    rc=0; out=$(guard_bash 'ln -s "$HOME/.local/state/fleet-consent/answers.jsonl"') || rc=$?
    expect_consent_block "$out" "$rc" "ln -s with the source as the only operand" || return 1
    rc=0; out=$(guard_bash 'ln -t ./links ~/.local/state/fleet-consent/answers.jsonl') || rc=$?
    expect_consent_block "$out" "$rc" "ln -t DIR source"
}

test_block_message_names_path_construct_and_recorder() {
    make_fixture
    local out rc=0
    out=$(guard_bash 'echo yes >> ~/.local/state/fleet-consent/answers.jsonl') || rc=$?
    assert_eq "2" "$rc" "blocked" || return 1
    assert_contains "$out" "$CONSENT/answers.jsonl" "names the resolved path" || return 1
    assert_contains "$out" "redirect" "names the construct" || return 1
    assert_contains "$out" "consent-record.sh" "names the recorder hook" || return 1
    assert_contains "$out" "Reading it is allowed" "says reading is fine" || return 1
    assert_not_contains "$out" "owned by cfg-agent-fleet" "not the cross-project boundary message"
}

# ── Bash tripwire: ALLOW ─────────────────────────────────────────────────────

test_allow_bash_reads_of_the_record() {
    make_fixture
    local out rc cmd
    for cmd in 'cat ~/.local/state/fleet-consent/answers.jsonl' \
               'grep -c Q-T1 ~/.local/state/fleet-consent/answers.jsonl' \
               'tail -n 5 "$HOME/.local/state/fleet-consent/answers.jsonl"' \
               'jq -r .header < ~/.local/state/fleet-consent/answers.jsonl' \
               'wc -l ~/.local/state/fleet-consent/answers.jsonl > ./count.txt' \
               'cp ~/.local/state/fleet-consent/answers.jsonl ./answers-copy.jsonl' \
               'cp -r ~/.local/state/fleet-consent ./consent-backup' \
               'rsync -a ~/.local/state/fleet-consent/ ./consent-backup/' \
               'ls -la ~/.local/state/fleet-consent/' \
               'sed -n "1,3p" ~/.local/state/fleet-consent/answers.jsonl' \
               'python3 -c "print(open(\"'"$MOCK_HOME"'/.local/state/fleet-consent/answers.jsonl\").read())"' \
               'diff ~/.local/state/fleet-consent/answers.jsonl ./answers-copy.jsonl'; do
        rc=0; out=$(guard_bash "$cmd") || rc=$?
        expect_allow "$out" "$rc" "[$cmd]" || return 1
    done
}

test_allow_bash_near_misses_and_data_mentions() {
    make_fixture
    local out rc cmd
    for cmd in 'echo x > ~/.local/state/fleet-consent-backup/answers.jsonl' \
               'echo x > ~/.local/state/answers.jsonl' \
               'echo x >> ./answers.jsonl' \
               'mkdir -p ./fleet-consent && echo x > ./fleet-consent/answers.jsonl' \
               'echo "see ~/.local/state/fleet-consent/answers.jsonl for the record" > ./notes.md' \
               'git log --oneline --grep fleet-consent' \
               'cat > ./test.sh <<'"'"'EOF'"'"'
echo yes >> ~/.local/state/fleet-consent/answers.jsonl
EOF' \
               'ln -s ./a ./b' \
               'echo hi'; do
        rc=0; out=$(guard_bash "$cmd") || rc=$?
        expect_allow "$out" "$rc" "[$cmd]" || return 1
    done
}

# ── The legitimate writer ────────────────────────────────────────────────────

record_payload() {   # the PostToolUse AskUserQuestion payload Claude Code sends, one answered question
    local header="$1" answer="$2"
    jq -cn --arg h "$header" --arg a "$answer" '
        {session_id:"s1", hook_event_name:"PostToolUse", tool_name:"AskUserQuestion",
         tool_input:{questions:[{question:($h+": approve?"),header:$h,options:[],multiSelect:false}]},
         tool_response:{questions:[{question:($h+": approve?"),header:$h,options:[],multiSelect:false}],
                        answers:{($h+": approve?"):$a}}}'
}

test_consent_recorder_keeps_writing_beside_the_guard() {
    if [[ ! -f "$REC" ]]; then
        echo "    consent-record.sh not in this tree (template install) — recorder half not exercised"
        return 0
    fi
    make_fixture
    rm -rf "$MOCK_HOME/.local/state/fleet-consent"
    # the recorder is a hook PROCESS writing the default path under HOME: no tool call, no PreToolUse judge
    record_payload "Q-ONE" "Approve" | HOME="$MOCK_HOME" bash "$REC"
    assert_eq "1" "$(wc -l < "$CONSENT/answers.jsonl" 2>/dev/null | tr -d ' ')" "the recorder created the record with one line" || return 1
    local out rc=0
    out=$(guard Write "$CONSENT/answers.jsonl") || rc=$?
    expect_consent_block "$out" "$rc" "a tool call to the same path, right after" || return 1
    record_payload "Q-TWO" "Hold" | HOME="$MOCK_HOME" bash "$REC"
    assert_eq "2" "$(wc -l < "$CONSENT/answers.jsonl" | tr -d ' ')" "the recorder appended a second line after the refusal" || return 1
    assert_contains "$(cat "$CONSENT/answers.jsonl")" '"header": "Q-TWO"' "the second answer is in the record" || return 1
    # the forged line never landed
    assert_not_contains "$(cat "$CONSENT/answers.jsonl")" '"x"' "no tool-call content in the record"
}

# ── safe-run and fail-open ───────────────────────────────────────────────────

install_guard_under_safe_run() {   # a copy of the real wrapper, the guard and its libs under the mock ~/.claude/hooks
    local hooks="$MOCK_HOME/.claude/hooks"
    mkdir -p "$hooks"
    cp "$HOOKS_DIR/safe-run.sh" "$HOOKS_DIR/cfg-boundary-guard.sh" "$HOOKS_DIR/lib-shell-scan.sh" \
       "$HOOKS_DIR/lib-shell-write-cmds.sh" "$hooks/"
    [[ -f "$HOOKS_DIR/lib-detect-repo.sh" ]] && cp "$HOOKS_DIR/lib-detect-repo.sh" "$hooks/"
    echo "$hooks"
}

test_refusal_survives_safe_run_and_garbage_fails_open() {
    make_fixture
    local hooks out rc=0
    hooks=$(install_guard_under_safe_run)
    out=$(jq -cn --arg p "$CONSENT/answers.jsonl" '{tool_name:"Write",tool_input:{file_path:$p,content:"x"}}' \
        | HOME="$MOCK_HOME" PROJECT_DIR="$OTHER" CONFIG_REPO="$CFG" bash "$hooks/safe-run.sh" cfg-boundary-guard.sh 2>&1) || rc=$?
    expect_consent_block "$out" "$rc" "Write through safe-run.sh" || return 1
    assert_not_contains "$out" "HOOK FAILED" "a deliberate block is not a failure" || return 1
    rc=0; out=$(jq -cn --arg c 'echo yes >> ~/.local/state/fleet-consent/answers.jsonl' '{tool_name:"Bash",tool_input:{command:$c}}' \
        | HOME="$MOCK_HOME" PROJECT_DIR="$OTHER" CONFIG_REPO="$CFG" bash "$hooks/safe-run.sh" cfg-boundary-guard.sh 2>&1) || rc=$?
    expect_consent_block "$out" "$rc" "Bash through safe-run.sh" || return 1
    rc=0; out=$(printf '{"tool_name":"Write","tool_input":{"file_path":' \
        | HOME="$MOCK_HOME" PROJECT_DIR="$OTHER" CONFIG_REPO="$CFG" bash "$hooks/safe-run.sh" cfg-boundary-guard.sh 2>&1) || rc=$?
    expect_allow "$out" "$rc" "truncated JSON through safe-run.sh (fail open)"
}

test_without_realpath_the_literal_path_is_still_refused() {
    # realpath missing from PATH (a minimal image): the guard falls back to the literal path —
    # the direct spelling is still refused and nothing crashes; only symlink resolution is lost.
    make_fixture
    local shim="$TEST_TMPDIR/shimbin" out rc=0
    mkdir -p "$shim"
    printf '#!/usr/bin/env bash\necho "realpath: command not found" >&2\nexit 127\n' > "$shim/realpath"
    chmod +x "$shim/realpath"
    out=$(jq -cn --arg p "$CONSENT/answers.jsonl" '{tool_name:"Write",tool_input:{file_path:$p}}' \
        | PATH="$shim:$PATH" HOME="$MOCK_HOME" PROJECT_DIR="$OTHER" CONFIG_REPO="$CFG" bash "$HOOK" 2>&1) || rc=$?
    expect_consent_block "$out" "$rc" "literal path without realpath" || return 1
    rc=0; out=$(jq -cn --arg p "$OTHER/answers.jsonl" '{tool_name:"Write",tool_input:{file_path:$p}}' \
        | PATH="$shim:$PATH" HOME="$MOCK_HOME" PROJECT_DIR="$OTHER" CONFIG_REPO="$CFG" bash "$HOOK" 2>&1) || rc=$?
    expect_allow "$out" "$rc" "near miss without realpath"
}

# _guard_covers <settings.json> — 0 when cfg-boundary-guard.sh (through safe-run.sh) is registered for Write, Edit,
# NotebookEdit, MultiEdit and Bash. An empty or "*" matcher covers every tool (Claude Code's matcher semantics) — the
# template registers the guard that way, the personal settings per tool; both protect the record.
_guard_covers() {
    local settings="$1" tool matchers
    matchers=$(jq -r '.hooks.PreToolUse[] | select(.hooks[].command | test("safe-run.sh cfg-boundary-guard.sh")) | (.matcher // "")' "$settings" | sort -u)
    [[ "$(jq -r '[.hooks.PreToolUse[] | select(.hooks[].command | test("safe-run.sh cfg-boundary-guard.sh")) | select((.matcher // "") == "" or .matcher == "*")] | length' "$settings")" -ge 1 ]] && return 0
    for tool in Write Edit NotebookEdit MultiEdit Bash; do
        if ! printf '%s\n' "$matchers" | grep -qE "(^|\\|)$tool(\\||\$)"; then
            echo "    cfg-boundary-guard.sh is not registered for $tool (matchers: $(printf '%s' "$matchers" | tr '\n' ' '))" >&2
            return 1
        fi
    done
}

test_registered_for_every_file_tool_through_safe_run() {
    local settings="$REPO_ROOT/setup/config/settings.json"
    _guard_covers "$settings" || return 1
    assert_eq "0" "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("cfg-boundary-guard.sh") and (test("safe-run.sh") | not))] | length' "$settings")" \
        "every cfg-boundary-guard registration routes through safe-run.sh"
}

# the rule itself on fixtures: per-tool matchers (this repo's shape), one empty matcher (the template's), and a gap
test_registration_rule_on_fixtures() {
    local g='"hooks":[{"type":"command","command":"bash ~/.claude/hooks/safe-run.sh cfg-boundary-guard.sh"}]' f="$TEST_TMPDIR/s.json"
    printf '{"hooks":{"PreToolUse":[{"matcher":"Write",%s},{"matcher":"Edit",%s},{"matcher":"NotebookEdit|MultiEdit",%s},{"matcher":"Bash",%s}]}}' "$g" "$g" "$g" "$g" > "$f"
    _guard_covers "$f" 2>/dev/null; assert_eq 0 $? "per-tool matchers cover all five tools" || return 1
    printf '{"hooks":{"PreToolUse":[{"matcher":"",%s},{"matcher":"NotebookEdit|MultiEdit",%s}]}}' "$g" "$g" > "$f"
    _guard_covers "$f" 2>/dev/null; assert_eq 0 $? "an empty matcher (every tool) covers all five — the template's shape" || return 1
    printf '{"hooks":{"PreToolUse":[{%s}]}}' "$g" > "$f"
    _guard_covers "$f" 2>/dev/null; assert_eq 0 $? "a missing matcher (every tool) covers all five" || return 1
    printf '{"hooks":{"PreToolUse":[{"matcher":"Write|Edit",%s},{"matcher":"NotebookEdit|MultiEdit",%s}]}}' "$g" "$g" > "$f"
    local rc=0; _guard_covers "$f" 2>/dev/null || rc=$?
    assert_eq 1 "$rc" "no Bash registration and no catch-all: not covered"
}

# ── Run ──────────────────────────────────────────────────────────────────────

run_test "registration rule: per-tool matchers, an empty or missing matcher (every tool), and a gap" test_registration_rule_on_fixtures
run_test "BLOCK: Write answers.jsonl from another project" test_block_write_to_answers_from_other_project
run_test "BLOCK: Edit/Write from the config repo's own session (no exemption)" test_block_edit_from_the_config_repo_itself
run_test "BLOCK: NotebookEdit (notebook_path) and MultiEdit" test_block_notebookedit_and_multiedit
run_test "BLOCK: any file in the dir, and the dir itself" test_block_any_file_in_the_dir_and_the_dir_itself
run_test "BLOCK: ~ , ../ , ./ and // spellings" test_block_tilde_and_dotdot_spellings
run_test "BLOCK: through a symlinked dir or file" test_block_through_symlinks
run_test "BLOCK: the real dir when ~/.local/state is a symlink" test_block_when_the_state_dir_is_a_symlink_elsewhere
run_test "BLOCK: the FLEET_CONSENT_LOG dir and the default, both" test_block_fleet_consent_log_override_dir_too
run_test "ALLOW: near-miss paths (backup dir, answers.jsonl elsewhere, project dir named fleet-consent)" test_allow_near_miss_paths
run_test "ALLOW: config repo elsewhere; cross-project boundary unchanged" test_allow_cfg_session_elsewhere_and_boundary_policy_unchanged
run_test "ALLOW: other tools, garbage input, Write without a path" test_other_tools_and_bad_payloads_pass
run_test "BLOCK Bash: > >> >| &> and heredoc redirects into the record" test_block_bash_redirects_into_the_record
run_test "BLOCK Bash: tee cp mv install ln dd sed -i truncate rsync onto the record" test_block_bash_copy_commands_onto_the_record
run_test "BLOCK Bash: python open(...,'a') / Path.write_text with a literal path" test_block_bash_python_literal_open_for_write
run_test "BLOCK Bash: from the config repo, in a later clause, through sudo" test_block_bash_from_the_config_repo_and_in_later_clauses
run_test "BLOCK Bash: ln with the record as SOURCE (the two-step forge)" test_block_bash_linking_the_record_elsewhere
run_test "BLOCK Bash: message names path, construct, recorder; reading allowed" test_block_message_names_path_construct_and_recorder
run_test "ALLOW Bash: cat grep tail jq wc cp-from rsync-from ls sed -n python read" test_allow_bash_reads_of_the_record
run_test "ALLOW Bash: near misses, quoted mentions, heredoc bodies, local ln" test_allow_bash_near_misses_and_data_mentions
run_test "consent-record.sh (hook process) keeps appending beside the guard" test_consent_recorder_keeps_writing_beside_the_guard
run_test "through safe-run.sh: refusal is exit 2, truncated JSON fails open" test_refusal_survives_safe_run_and_garbage_fails_open
run_test "without realpath: literal path refused, near miss allowed, no crash" test_without_realpath_the_literal_path_is_still_refused
run_test "settings.json: registered for Write Edit NotebookEdit MultiEdit Bash via safe-run" test_registered_for_every_file_tool_through_safe_run

# ── Follow-up round: the risk review's findings F1, F2, F5 ───────────────────

# F1: a copy or move INTO THE PARENT of the record creates fleet-consent/ without naming it as
# the destination. Judged: DEST/basename(SRC) per source, and a recursive copy of names the hook
# cannot know (a contents form `dir/.`, a glob, `-T`, rsync's `dir/`) into a parent of the record.
test_block_copy_into_the_parent_of_the_record() {
    make_fixture
    local out rc cmd
    for cmd in 'rsync -a /tmp/t/ ~/.local/state/' \
               'rsync -a /tmp/t/ "$HOME/.local/state"' \
               'cp -r /tmp/t/. ~/.local/state/' \
               'cp -r /tmp/t/fleet-consent ~/.local/state/' \
               'cp -a /tmp/t/* ~/.local/state/' \
               'cp -rT /tmp/t ~/.local/state' \
               'cp -r -t ~/.local/state /tmp/t/fleet-consent' \
               'mv /tmp/t/fleet-consent ~/.local/state/' \
               'mv /tmp/t/* ~/.local/state/' \
               'mv -t ~/.local/state /tmp/t/fleet-consent' \
               'ln -s /tmp/t/fleet-consent ~/.local/state/' \
               'cp -r /tmp/t/. ~/.local/state/fleet-consent-backup/ && cp -r /tmp/t/. ~/.local/state/'; do
        rc=0; out=$(guard_bash "$cmd") || rc=$?
        expect_consent_block "$out" "$rc" "[$cmd]" || return 1
    done
}

test_allow_copies_beside_the_record_in_the_same_parent() {
    make_fixture
    local out rc cmd
    for cmd in 'cp -r ./mystate ~/.local/state/' \
               'cp ./state.json ~/.local/state/presence/state.json' \
               'mv ./a.json ~/.local/state/other.json' \
               'mkdir -p ~/.local/state/presence && cp ./x ~/.local/state/presence/' \
               'rsync -a ~/.local/state/ ./backup/' \
               'cp -r ~/.local/state/. ./backup/' \
               'cp /tmp/t/* ~/.local/state/' \
               'cp -r ./x ~/.local/state/fleet-consent-backup/' \
               'install -m 600 ./key ~/.local/state/presence/api-key'; do
        rc=0; out=$(guard_bash "$cmd") || rc=$?
        expect_allow "$out" "$rc" "[$cmd]" || return 1
    done
}

# F2: python's two-argument file calls with a literal destination.
test_block_python_os_shutil_literal_destinations() {
    make_fixture
    local out rc call c="$MOCK_HOME/.local/state/fleet-consent"
    for call in "os.symlink('/tmp/evil', '$c')" \
                "os.rename('/tmp/forged.jsonl', '$c/answers.jsonl')" \
                "os.replace('/tmp/forged.jsonl', '$c/answers.jsonl')" \
                "os.link('/tmp/forged.jsonl', '$c/answers.jsonl')" \
                "shutil.copy('/tmp/forged.jsonl', '$c/answers.jsonl')" \
                "shutil.copy2('/tmp/forged.jsonl', '$c/')" \
                "shutil.copyfile('/tmp/forged.jsonl','$c/answers.jsonl')" \
                "shutil.move('/tmp/fleet-consent', '$MOCK_HOME/.local/state')" \
                "shutil.copytree('/tmp/t', '$MOCK_HOME/.local/state', dirs_exist_ok=True)"; do
        rc=0; out=$(guard_bash "python3 -c \"import os, shutil; $call\"") || rc=$?
        expect_consent_block "$out" "$rc" "[$call]" || return 1
    done
    rc=0; out=$(guard_bash "python3 - <<'PY'
import shutil
shutil.copy(\"/tmp/forged.jsonl\", \"$c/answers.jsonl\")
PY") || rc=$?
    expect_consent_block "$out" "$rc" "shutil.copy with double-quoted literals in a heredoc"
}

test_allow_python_os_shutil_elsewhere_or_reading() {
    make_fixture
    local out rc call c="$MOCK_HOME/.local/state/fleet-consent"
    for call in "shutil.copy('$c/answers.jsonl', '/tmp/answers-copy.jsonl')" \
                "shutil.copytree('$c', './consent-backup')" \
                "os.rename('./a.json', './b.json')" \
                "print(os.path.exists('$c/answers.jsonl'))" \
                "shutil.move('./x', '$MOCK_HOME/.local/state/fleet-consent-backup/x')"; do
        rc=0; out=$(guard_bash "python3 -c \"import os, shutil; $call\"") || rc=$?
        expect_allow "$out" "$rc" "[$call]" || return 1
    done
}

# F5: the cross-project refusal names every file tool the guard judges.
test_boundary_block_message_names_all_four_file_tools() {
    make_fixture
    local out rc=0
    out=$(guard_bash 'echo x | tee ~/.claude/CLAUDE.md') || rc=$?
    assert_eq "2" "$rc" "blocked" || return 1
    assert_contains "$out" "Write, Edit, NotebookEdit and MultiEdit are refused there too" "the boundary message names all four file tools"
}

run_test "F1 BLOCK Bash: rsync/cp/mv/ln INTO the record's parent (DEST/basename, contents, glob, -T, -t)" test_block_copy_into_the_parent_of_the_record
run_test "F1 ALLOW Bash: copies beside the record in ~/.local/state, copies OUT of it" test_allow_copies_beside_the_record_in_the_same_parent
run_test "F2 BLOCK Bash: python os.symlink/rename/replace/link, shutil.copy*/move/copytree to a literal destination" test_block_python_os_shutil_literal_destinations
run_test "F2 ALLOW Bash: python two-argument calls FROM the record or elsewhere" test_allow_python_os_shutil_elsewhere_or_reading
run_test "F5: the cross-project refusal names Write, Edit, NotebookEdit and MultiEdit" test_boundary_block_message_names_all_four_file_tools

suite_summary
