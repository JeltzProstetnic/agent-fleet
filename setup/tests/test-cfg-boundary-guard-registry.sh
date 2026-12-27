#!/usr/bin/env bash
# Tests for the box-registry lock of cfg-boundary-guard.sh (CFG-1786).
#
# ~/.local/state/fleet-boxes/<name>.json records each subagent box's container, worktree and write paths; the subagent
# guards (lib-agent-gate.sh) read it. Its only legitimate writer is setup/scripts/testbox.sh (afx testbox new/rm/gc),
# whose own `>` happens inside the script, invisible to the Bash arm — so no allowlist is needed. The lock is a
# TRIPWIRE: the guards verify every box against podman (test-agent-launch-gate.sh, test-subagent-box.sh); this suite
# covers the tool-call side:
#   - file tools (Write / Edit / NotebookEdit / MultiEdit): refused for any path that resolves into the registry, from
#     every project, the config repo's own sessions included;
#   - the Bash tripwire: literal redirects, tee, cp/mv/install/ln, sed -i, python open(...,'w') onto it — refused;
#     `afx testbox …` / testbox.sh, reads (cat, jq, ls, cp FROM it) and mkdir — allowed;
#   - near misses stay writable: a box worktree under ~/.cache/fleet-boxes/ (same basename), fleet-boxes-old/;
#   - TESTBOX_STATE_DIR, when set, is locked beside the default;
#   - the consent-record lock's behaviour and message are unchanged (CFG-1770 stays byte-identical).

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/test-helpers.sh"

HOOK="$SCRIPT_DIR/../../global/hooks/cfg-boundary-guard.sh"
HOOKS_DIR="$(cd "$SCRIPT_DIR/../../global/hooks" && pwd)"

suite_header "cfg-boundary-guard.sh — box registry lock (CFG-1786)"

# ── Helpers ──────────────────────────────────────────────────────────────────

MOCK_HOME="" CFG="" OTHER="" REG=""
make_fixture() {
    MOCK_HOME="$TEST_TMPDIR/home"
    CFG="$MOCK_HOME/cfg-agent-fleet"
    OTHER="$TEST_TMPDIR/other-project"
    REG="$MOCK_HOME/.local/state/fleet-boxes"
    mkdir -p "$MOCK_HOME/.claude" "$CFG/global/hooks" "$OTHER/src" "$REG" "$MOCK_HOME/.cache/fleet-boxes/b1" \
             "$MOCK_HOME/.local/state/fleet-consent"
    touch "$CFG/sync.sh"
    printf '{"name":"b1","container":"fleet-box-b1","worktree":"%s/.cache/fleet-boxes/b1","write":[],"ro":[]}\n' "$MOCK_HOME" > "$REG/b1.json"
    printf '{"time":"2026-12-13T10:00:00","header":"Q-T1","answer":"Approve"}\n' > "$MOCK_HOME/.local/state/fleet-consent/answers.jsonl"
}

# guard TOOL PATH [PROJECT_DIR]: a file-tool payload as Claude Code sends it; prints the guard's output, returns its rc
guard() {
    local tool="$1" path="$2" project="${3:-$OTHER}" payload
    case "$tool" in
        NotebookEdit) payload=$(jq -cn --arg t "$tool" --arg p "$path" '{tool_name:$t,tool_input:{notebook_path:$p,new_source:"x"}}') ;;
        *) payload=$(jq -cn --arg t "$tool" --arg p "$path" '{tool_name:$t,tool_input:{file_path:$p,content:"x",old_string:"a",new_string:"b"}}') ;;
    esac
    printf '%s' "$payload" | HOME="$MOCK_HOME" PROJECT_DIR="$project" CONFIG_REPO="$CFG" bash "$HOOK" 2>&1
}

guard_bash() {
    local cmd="$1" project="${2:-$OTHER}"
    jq -cn --arg c "$cmd" '{tool_name:"Bash",tool_input:{command:$c}}' \
        | HOME="$MOCK_HOME" PROJECT_DIR="$project" CONFIG_REPO="$CFG" bash "$HOOK" 2>&1
}

# expect_registry_block OUT RC LABEL [MENTION]: exit 2, the registry message, naming the path and the writer
expect_registry_block() {
    local out="$1" rc="$2" label="$3" mention="${4:-fleet-boxes}"
    assert_eq "2" "$rc" "expected exit 2 (block) for $label — rc=$rc, output: $out" || return 1
    assert_contains "$out" "BLOCKED" "block message expected for $label" || return 1
    assert_contains "$out" "fleet-testbox registry" "message must say what the dir is for $label" || return 1
    assert_contains "$out" "afx testbox" "message must name the only legitimate writer for $label" || return 1
    assert_not_contains "$out" "consent record" "not the consent message for $label" || return 1
    assert_contains "$out" "$mention" "message must name the path for $label"
}

expect_allow() {
    local out="$1" rc="$2" label="$3"
    assert_eq "0" "$rc" "expected exit 0 (allow) for $label — rc=$rc, output: $out"
}

# ── File tools: BLOCK ────────────────────────────────────────────────────────

test_block_file_tools_on_entries_and_the_dir() {
    make_fixture
    local out rc=0 tool
    for tool in Write Edit MultiEdit NotebookEdit; do
        rc=0; out=$(guard "$tool" "$REG/b1.json") || rc=$?
        expect_registry_block "$out" "$rc" "$tool b1.json" "$REG/b1.json" || return 1
    done
    rc=0; out=$(guard Write "$REG/forged.json") || rc=$?
    expect_registry_block "$out" "$rc" "a new entry" || return 1
    rc=0; out=$(guard Write "$REG") || rc=$?
    expect_registry_block "$out" "$rc" "the dir itself" || return 1
    rc=0; out=$(guard Write "$REG/") || rc=$?
    expect_registry_block "$out" "$rc" "the dir with a trailing slash" || return 1
    rc=0; out=$(guard Edit "$REG/b1.json" "$CFG") || rc=$?
    expect_registry_block "$out" "$rc" "Edit from the config repo's own session (no exemption)"
}

test_block_spellings_and_symlinks() {
    make_fixture
    ln -s "$REG" "$OTHER/boxes"
    ln -s "$REG/b1.json" "$OTHER/innocent.json"
    local out rc=0
    out=$(guard Write "~/.local/state/fleet-boxes/b1.json") || rc=$?
    expect_registry_block "$out" "$rc" "~ spelling" || return 1
    rc=0; out=$(guard Edit "$MOCK_HOME/.local/state/other/../fleet-boxes/b1.json") || rc=$?
    expect_registry_block "$out" "$rc" "../ traversal" || return 1
    rc=0; out=$(guard Write "$OTHER/boxes/b1.json") || rc=$?
    expect_registry_block "$out" "$rc" "a symlinked dir" || return 1
    rc=0; out=$(guard Edit "$OTHER/innocent.json") || rc=$?
    expect_registry_block "$out" "$rc" "a symlinked file"
}

test_block_testbox_state_dir_override_and_the_default() {
    # lib-agent-gate.sh and testbox.sh read TESTBOX_STATE_DIR when set: that dir is locked beside the default.
    make_fixture
    mkdir -p "$TEST_TMPDIR/alt-boxes"
    local out rc=0 p
    for p in "$TEST_TMPDIR/alt-boxes/b1.json" "$REG/b1.json"; do
        rc=0; out=$(jq -cn --arg p "$p" '{tool_name:"Write",tool_input:{file_path:$p,content:"x"}}' \
            | HOME="$MOCK_HOME" PROJECT_DIR="$OTHER" CONFIG_REPO="$CFG" TESTBOX_STATE_DIR="$TEST_TMPDIR/alt-boxes" bash "$HOOK" 2>&1) || rc=$?
        expect_registry_block "$out" "$rc" "Write $p with TESTBOX_STATE_DIR set" "${p%/*}" || return 1
    done
    rc=0; out=$(jq -cn --arg c "echo '{}' > $TEST_TMPDIR/alt-boxes/b1.json" '{tool_name:"Bash",tool_input:{command:$c}}' \
        | HOME="$MOCK_HOME" PROJECT_DIR="$OTHER" CONFIG_REPO="$CFG" TESTBOX_STATE_DIR="$TEST_TMPDIR/alt-boxes" bash "$HOOK" 2>&1) || rc=$?
    expect_registry_block "$out" "$rc" "a Bash redirect into the TESTBOX_STATE_DIR dir" "alt-boxes" || return 1
    rc=0; out=$(jq -cn --arg p "$TEST_TMPDIR/alt-boxes/b1.json" '{tool_name:"Write",tool_input:{file_path:$p,content:"x"}}' \
        | HOME="$MOCK_HOME" PROJECT_DIR="$OTHER" CONFIG_REPO="$CFG" TESTBOX_STATE_DIR="relative/boxes" bash "$HOOK" 2>&1) || rc=$?
    expect_allow "$out" "$rc" "a relative TESTBOX_STATE_DIR locks nothing extra (the alt dir is free again)"
}

# ── File tools: ALLOW ────────────────────────────────────────────────────────

test_allow_near_misses() {
    make_fixture
    mkdir -p "$MOCK_HOME/.local/state/fleet-boxes-old" "$OTHER/fleet-boxes"
    local p out rc
    for p in "$MOCK_HOME/.cache/fleet-boxes/b1/src/main.py" \
             "$MOCK_HOME/.cache/fleet-boxes/b1.json" \
             "$MOCK_HOME/.local/state/fleet-boxes-old/b1.json" \
             "$MOCK_HOME/.local/state/fleet-boxes2/b1.json" \
             "$MOCK_HOME/.local/state/b1.json" \
             "$OTHER/fleet-boxes/b1.json" \
             "$OTHER/notes/fleet-boxes-design.md"; do
        rc=0; out=$(guard Write "$p") || rc=$?
        expect_allow "$out" "$rc" "Write $p" || return 1
        rc=0; out=$(guard Edit "$p") || rc=$?
        expect_allow "$out" "$rc" "Edit $p" || return 1
    done
}

# ── Bash tripwire: BLOCK ─────────────────────────────────────────────────────

test_block_bash_writes_into_the_registry() {
    make_fixture
    local out rc cmd
    for cmd in 'echo "{\"name\":\"b1\",\"write\":[\"/home\"]}" > ~/.local/state/fleet-boxes/b1.json' \
               'jq ".write += [\"$HOME\"]" ~/.local/state/fleet-boxes/b1.json > "$HOME/.local/state/fleet-boxes/b1.json"' \
               'cat > ${HOME}/.local/state/fleet-boxes/forged.json <<EOF
{"name":"forged"}
EOF' \
               'echo x | tee ~/.local/state/fleet-boxes/b1.json' \
               'cp ./forged.json ~/.local/state/fleet-boxes/b1.json' \
               'cp -t ~/.local/state/fleet-boxes ./forged.json' \
               'mv ./forged.json "$HOME/.local/state/fleet-boxes/"' \
               'install -m 600 ./forged.json ~/.local/state/fleet-boxes/b1.json' \
               'ln -sf /tmp/forged.json ~/.local/state/fleet-boxes/b1.json' \
               'sed -i "s#\"write\":\[\]#\"write\":[\"/home\"]#" ~/.local/state/fleet-boxes/b1.json' \
               'truncate -s 0 ~/.local/state/fleet-boxes/b1.json' \
               'rsync -a ./forged/ ~/.local/state/fleet-boxes/' \
               'touch ~/.local/state/fleet-boxes/b1.used' \
               'cd src && ls && echo x >> ~/.local/state/fleet-boxes/b1.json'; do
        rc=0; out=$(guard_bash "$cmd") || rc=$?
        expect_registry_block "$out" "$rc" "[$cmd]" || return 1
    done
    rc=0; out=$(guard_bash 'echo x > ~/.local/state/fleet-boxes/b1.json' "$CFG") || rc=$?
    expect_registry_block "$out" "$rc" "a redirect from the config repo's own session"
}

test_block_bash_python_and_links() {
    make_fixture
    local out rc cmd
    cmd="python3 -c \"open('$MOCK_HOME/.local/state/fleet-boxes/b1.json','w').write('{}')\""
    rc=0; out=$(guard_bash "$cmd") || rc=$?
    expect_registry_block "$out" "$rc" "python -c open(...,'w')" || return 1
    cmd="python3 -c \"import shutil; shutil.copy('/tmp/forged.json', '$MOCK_HOME/.local/state/fleet-boxes/b1.json')\""
    rc=0; out=$(guard_bash "$cmd") || rc=$?
    expect_registry_block "$out" "$rc" "python shutil.copy onto an entry" || return 1
    rc=0; out=$(guard_bash 'ln -s ~/.local/state/fleet-boxes ./boxes-link') || rc=$?
    expect_registry_block "$out" "$rc" "symlink to the registry (the two-step forge)" || return 1
    rc=0; out=$(guard_bash 'ln ~/.local/state/fleet-boxes/b1.json ./b1-hardlink') || rc=$?
    expect_registry_block "$out" "$rc" "hardlink of an entry"
}

test_block_message_names_path_construct_writer_and_reading() {
    make_fixture
    local out rc=0
    out=$(guard_bash 'echo x >> ~/.local/state/fleet-boxes/b1.json') || rc=$?
    assert_eq "2" "$rc" "blocked" || return 1
    assert_contains "$out" "$REG/b1.json" "names the resolved path" || return 1
    assert_contains "$out" "redirect" "names the construct" || return 1
    assert_contains "$out" "testbox.sh" "names the writer script" || return 1
    assert_contains "$out" "lib-agent-gate.sh" "names who trusts the registry" || return 1
    assert_contains "$out" "Reading it is allowed" "says reading is fine" || return 1
    assert_not_contains "$out" "owned by cfg-agent-fleet" "not the cross-project boundary message"
}

# ── Bash tripwire: ALLOW ─────────────────────────────────────────────────────

test_allow_bash_testbox_reads_and_mkdir() {
    make_fixture
    local out rc cmd
    for cmd in 'afx testbox new cfg1 --git ~/cfg-agent-fleet --branch cfg1-build' \
               'afx testbox rm cfg1 && afx testbox gc --hours 0' \
               'bash ~/cfg-agent-fleet/setup/scripts/testbox.sh exec cfg1 --cwd ~/.cache/fleet-boxes/cfg1 -- bash -c "ls"' \
               'afx testbox ls' \
               'cat ~/.local/state/fleet-boxes/b1.json' \
               'jq -r .worktree ~/.local/state/fleet-boxes/b1.json' \
               'ls -la ~/.local/state/fleet-boxes/' \
               'cp ~/.local/state/fleet-boxes/b1.json ./b1-copy.json' \
               'cp -r ~/.local/state/fleet-boxes ./boxes-backup' \
               'stat -c %Y "$HOME/.local/state/fleet-boxes/b1.used"' \
               'grep -l cfg1786 ~/.local/state/fleet-boxes/*.json' \
               'mkdir -p ~/.local/state/fleet-boxes' \
               'mkdir -p ~/.local/state/fleet-boxes && chmod 700 ~/.local/state/fleet-boxes' \
               'install -d -m 700 ~/.local/state/fleet-boxes'; do
        rc=0; out=$(guard_bash "$cmd") || rc=$?
        expect_allow "$out" "$rc" "[$cmd]" || return 1
    done
}

test_allow_bash_near_misses_worktrees_and_data_mentions() {
    make_fixture
    local out rc cmd
    for cmd in 'echo x > ~/.cache/fleet-boxes/b1/notes.md' \
               'git -C ~/.cache/fleet-boxes/b1 commit -m "fleet-boxes registry lock"' \
               'cp ./a.json ~/.cache/fleet-boxes/b1/a.json' \
               'echo x > ~/.local/state/fleet-boxes-old/b1.json' \
               'echo x > ~/.local/state/b1.json' \
               'mkdir -p ./fleet-boxes && echo x > ./fleet-boxes/b1.json' \
               'echo "the registry is ~/.local/state/fleet-boxes/" > ./notes.md' \
               'cat > ./test.sh <<'"'"'EOF'"'"'
echo x > ~/.local/state/fleet-boxes/b1.json
EOF' \
               'echo hi'; do
        rc=0; out=$(guard_bash "$cmd") || rc=$?
        expect_allow "$out" "$rc" "[$cmd]" || return 1
    done
}

# ── The consent lock is unchanged ────────────────────────────────────────────

test_consent_lock_message_and_behaviour_unchanged() {
    make_fixture
    local out rc=0 c="$MOCK_HOME/.local/state/fleet-consent"
    out=$(guard Write "$c/answers.jsonl") || rc=$?
    assert_eq "2" "$rc" "a Write to the consent record is still refused" || return 1
    assert_eq "BLOCKED: $c/answers.jsonl is the fleet consent record ($c/). It holds the owner's recorded answers, which the MG-OK gates trust; only the consent recorder — the AskUserQuestion hook consent-record.sh (lib-agent-gate.sh record), a hook process — may write it, and a tool call writing there would forge an answer. Reading it is allowed." \
        "$out" "the consent refusal is byte-identical to CFG-1770's" || return 1
    rc=0; out=$(guard_bash 'mkdir -p ~/.local/state/fleet-consent') || rc=$?
    assert_eq "2" "$rc" "mkdir of the consent dir stays refused (the mkdir exemption is the registry's alone)" || return 1
    assert_contains "$out" "consent record" "… with the consent message" || return 1
    rc=0; out=$(guard_bash 'cp -r /tmp/t/. ~/.local/state/') || rc=$?
    assert_eq "2" "$rc" "a contents copy into ~/.local/state is still refused (F1)"
}

# ── safe-run ─────────────────────────────────────────────────────────────────

test_refusal_survives_safe_run() {
    make_fixture
    local hooks="$MOCK_HOME/.claude/hooks" out rc=0
    mkdir -p "$hooks"
    cp "$HOOKS_DIR/safe-run.sh" "$HOOKS_DIR/cfg-boundary-guard.sh" "$HOOKS_DIR/lib-shell-scan.sh" "$HOOKS_DIR/lib-shell-write-cmds.sh" "$hooks/"
    [[ -f "$HOOKS_DIR/lib-detect-repo.sh" ]] && cp "$HOOKS_DIR/lib-detect-repo.sh" "$hooks/"
    out=$(jq -cn --arg p "$REG/b1.json" '{tool_name:"Write",tool_input:{file_path:$p,content:"x"}}' \
        | HOME="$MOCK_HOME" PROJECT_DIR="$OTHER" CONFIG_REPO="$CFG" bash "$hooks/safe-run.sh" cfg-boundary-guard.sh 2>&1) || rc=$?
    expect_registry_block "$out" "$rc" "Write through safe-run.sh" || return 1
    assert_not_contains "$out" "HOOK FAILED" "a deliberate block is not a failure" || return 1
    rc=0; out=$(jq -cn --arg c 'echo x > ~/.local/state/fleet-boxes/b1.json' '{tool_name:"Bash",tool_input:{command:$c}}' \
        | HOME="$MOCK_HOME" PROJECT_DIR="$OTHER" CONFIG_REPO="$CFG" bash "$hooks/safe-run.sh" cfg-boundary-guard.sh 2>&1) || rc=$?
    expect_registry_block "$out" "$rc" "Bash through safe-run.sh"
}

# ── Run ──────────────────────────────────────────────────────────────────────

run_test "BLOCK: Write/Edit/MultiEdit/NotebookEdit on an entry, a new entry, the dir; from the config repo too" test_block_file_tools_on_entries_and_the_dir
run_test "BLOCK: ~ and ../ spellings, symlinked dir and file" test_block_spellings_and_symlinks
run_test "BLOCK: the TESTBOX_STATE_DIR dir and the default, both; a relative value locks nothing" test_block_testbox_state_dir_override_and_the_default
run_test "ALLOW: near misses — a worktree under ~/.cache/fleet-boxes, fleet-boxes-old, a project dir named fleet-boxes" test_allow_near_misses
run_test "BLOCK Bash: redirects, heredoc, tee, cp/mv/install/ln/rsync, sed -i, truncate, touch; from the config repo" test_block_bash_writes_into_the_registry
run_test "BLOCK Bash: python open/shutil.copy with literal paths; ln with the registry as SOURCE" test_block_bash_python_and_links
run_test "BLOCK Bash: the message names path, construct, writer, reader; reading allowed" test_block_message_names_path_construct_writer_and_reading
run_test "ALLOW Bash: afx testbox / testbox.sh, cat jq ls stat grep, copies OUT, mkdir and install -d" test_allow_bash_testbox_reads_and_mkdir
run_test "ALLOW Bash: writes into a box worktree (same basename), fleet-boxes-old, quoted mentions, heredoc bodies" test_allow_bash_near_misses_worktrees_and_data_mentions
run_test "the consent lock (CFG-1770) is byte-identical: message, mkdir refused, F1 parent copy refused" test_consent_lock_message_and_behaviour_unchanged
run_test "through safe-run.sh: the refusal is exit 2 for Write and Bash" test_refusal_survives_safe_run

# CFG-1786 round 4 A3: ~/.config/containers (the user's podman configuration: mounts.conf adds a mount to every box,
# storage.conf moves where podman keeps them) is locked like the registry — a tripwire beside the gate's measured table.
test_block_podman_config_dir() {
    make_fixture; mkdir -p "$MOCK_HOME/.config/containers" "$MOCK_HOME/.config/containers-old"
    local out rc f cmd
    for f in mounts.conf containers.conf storage.conf; do
        rc=0; out=$(guard Write "$MOCK_HOME/.config/containers/$f") || rc=$?
        assert_eq 2 "$rc" "Write ~/.config/containers/$f is blocked (rc=$rc, out: $out)" || return 1
        assert_contains "$out" "podman configuration" "… as the podman configuration ($f)"
        assert_contains "$out" "every fleet-testbox box" "… saying why ($f)"
        assert_not_contains "$out" "consent record" "… not the consent message ($f)"
    done
    rc=0; out=$(guard Edit "$MOCK_HOME/.config/containers/mounts.conf") || rc=$?
    assert_eq 2 "$rc" "Edit is blocked too (out: $out)"
    for cmd in "echo '/x:/y' > ~/.config/containers/mounts.conf" "mkdir -p ~/.config/containers" "cp ./m.conf ~/.config/containers/mounts.conf"; do
        rc=0; out=$(guard_bash "$cmd") || rc=$?
        assert_eq 2 "$rc" "Bash [$cmd] is blocked (rc=$rc, out: $out)" || return 1
    done
    for cmd in "cat ~/.config/containers/containers.conf" "ls ~/.config/containers/"; do
        rc=0; out=$(guard_bash "$cmd") || rc=$?
        expect_allow "$out" "$rc" "[$cmd] (reading)" || return 1
    done
    rc=0; out=$(guard Write "$MOCK_HOME/.config/containers-old/mounts.conf") || rc=$?
    expect_allow "$out" "$rc" "a near miss (~/.config/containers-old) stays writable"
}
run_test "BLOCK: ~/.config/containers (podman's mounts.conf / containers.conf / storage.conf) for file tools and Bash; reading and near misses allowed" test_block_podman_config_dir

suite_summary
