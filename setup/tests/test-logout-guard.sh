#!/usr/bin/env bash
# Tests for global/hooks/logout-guard.sh (CFG-1547): the PreToolUse guard against a Claude-initiated logout.
#
# The owner, 2026-12-16: "Logout prevention is top priority to me obviously." No session ever logs out unless the user
# types `/logout` himself at the console: `/logout` can revoke the stored refresh token (it can kill a cswap-stored
# account), Claude Code 2.1.347 revokes MCP logins with it ("some servers also sign you out on your other computers"),
# and 2.1.348 signs out the HOST when a container that mounts .credentials.json logs out. The typing paths (remote-session,
# tty-inject.py, AFOS) refuse a typed /logout line in their own libs; this hook closes what a session can do from the
# Bash tool and from the file tools:
#   Bash  — a Claude Code or cswap binary beside the word logout (`claude auth logout`, `mclaude logout`, `claude -p
#           /logout`, inside ssh/bash -c payloads too); the word `/logout` typed anywhere by other means (tmux send-keys,
#           a redirect into /dev/pts, the injector called directly); cswap's account-removal verbs; a write primitive or
#           redirect aimed at a `.credentials.json`.
#   Write / Edit / MultiEdit / NotebookEdit — a file path that is a `.credentials.json`.
# Reading, searching and prose pass: grep/rg/cat/ls/stat on the words, `git log --grep`, a commit message naming them, a
# heredoc fed to a non-shell interpreter. The console is untouched: a built-in slash command typed by the user fires no
# hook at all (shutdown-follow.sh header, measured), and this hook is registered on PreToolUse only.
# Exit 2 = block (stderr names the command, CFG-1547 and the console as the one place). Exit 0 = allow.
source "$(dirname "$0")/test-helpers.sh"

HOOK="$REPO_ROOT/global/hooks/logout-guard.sh"
TEMPLATE="$REPO_ROOT/setup/config/settings.json"

suite_header "logout-guard.sh (PreToolUse: no Claude-initiated logout, account removal or credential-file write — CFG-1547)"

# _rc <command> — the hook's exit code for a Bash tool call; HOOK_STDERR holds its message
_rc() {
    local input rc=0
    input=$(jq -cn --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c},cwd:"/home/user/proj"}')
    HOOK_STDERR=$(printf '%s' "$input" | bash "$HOOK" 2>&1) || rc=$?
    printf '%s' "$rc"
}
# _rc_file <tool> <path> — the same for a file tool (Write / Edit / MultiEdit / NotebookEdit)
_rc_file() {
    local input rc=0 key=file_path
    [[ "$1" == NotebookEdit ]] && key=notebook_path
    input=$(jq -cn --arg t "$1" --arg k "$key" --arg p "$2" '{tool_name:$t,tool_input:{($k):$p, content:"x"},cwd:"/home/user/proj"}')
    HOOK_STDERR=$(printf '%s' "$input" | bash "$HOOK" 2>&1) || rc=$?
    printf '%s' "$rc"
}

# ── MUST BLOCK: a logout through a Claude Code / cswap binary ─────────────────────────────────────────────────
test_blocks_claude_auth_logout() {
    local c rc
    for c in 'claude auth logout' 'mclaude logout' 'claude -p /logout' "ssh z8 'claude auth logout'" 'bash -c "mclaude auth logout"' \
             'cd /tmp && claude auth logout' 'echo ok; claude logout' 'npx @anthropic-ai/claude-code auth logout' \
             '~/.local/bin/claude auth logout' 'af cfg-agent-fleet --account max logout' 'cswap logout 2'; do
        rc=$(_rc "$c")
        assert_eq 2 "$rc" "refused: $c"
    done
}
run_test "blocks 'claude auth logout', 'mclaude logout', 'claude -p /logout' — bare, in ssh / bash -c payloads, after another command" test_blocks_claude_auth_logout

test_blocks_cswap_account_removal() {
    local c rc
    for c in 'cswap remove 2' 'swap delete ultra' 'cswap rm 1' 'bash setup/scripts/cswap-fleet.sh remove 2' 'cswap forget max'; do
        rc=$(_rc "$c")
        assert_eq 2 "$rc" "refused: $c"
    done
}
run_test "blocks cswap / swap account-removal verbs (remove, rm, delete, forget)" test_blocks_cswap_account_removal

# ── MUST BLOCK: /logout typed into a session by other means ───────────────────────────────────────────────────
test_blocks_logout_typed_by_other_means() {
    local c rc
    for c in "tmux send-keys -t cfg -l '/logout' Enter" "printf '/logout\r' > /dev/pts/3" 'echo /logout >> /dev/pts/7' \
             'python3 setup/scripts/tty-inject.py /dev/pts/3 /logout' "wsl.exe -u root -e python3 /home/x/tty-inject.py --expect-pid 12 /dev/pts/4 '/logout'" \
             "qdbus org.kde.konsole-1 /Sessions/2 org.kde.konsole.Session.sendText '/logout'" 'bash setup/scripts/remote-session.sh 4242 send "/logout" --ordered "x"'; do
        rc=$(_rc "$c")
        assert_eq 2 "$rc" "refused: $c"
    done
}
run_test "blocks the word /logout typed by any other means (tmux send-keys, a redirect into /dev/pts, the injector, qdbus, remote-session send)" test_blocks_logout_typed_by_other_means

# ── MUST BLOCK: a credential file deleted or overwritten ──────────────────────────────────────────────────────
test_blocks_credential_file_writes() {
    local c rc
    for c in 'rm ~/.claude/.credentials.json' 'rm -f $CLAUDE_CONFIG_DIR/.credentials.json' ': > ~/.cc-mirror/mclaude/config/.credentials.json' \
             'echo {} > ~/.claude/.credentials.json' 'truncate -s0 ~/.claude/.credentials.json' 'shred -u ~/.claude/.credentials.json' \
             'find ~ -name .credentials.json -delete' 'bash -c "rm /home/user/.claude/.credentials.json"' 'mv /tmp/x ~/.claude/.credentials.json' \
             'cp /tmp/x /home/user/.cc-mirror/mclaude/config/.credentials.json' 'tee ~/.claude/.credentials.json < /tmp/x' \
             'install -m 600 /tmp/x ~/.claude/.credentials.json' 'ln -sf /tmp/x ~/.claude/.credentials.json' 'sed -i s/a/b/ ~/.claude/.credentials.json' \
             'unlink /home/user/.claude/.credentials.json' 'find ~/.claude -name .credentials.json -exec rm {} \;'; do
        rc=$(_rc "$c")
        assert_eq 2 "$rc" "refused: $c"
    done
}
run_test "blocks rm / redirect / truncate / shred / mv / cp / tee / install / ln / sed -i / find -delete aimed at a .credentials.json" test_blocks_credential_file_writes

test_blocks_file_tools_on_a_credential_file() {
    assert_eq 2 "$(_rc_file Write "$HOME/.claude/.credentials.json")" "Write on ~/.claude/.credentials.json is refused"
    assert_eq 2 "$(_rc_file Edit "$HOME/.cc-mirror/mclaude/config/.credentials.json")" "Edit on the mirror's .credentials.json is refused"
    assert_eq 2 "$(_rc_file MultiEdit "/home/user/.claude/.credentials.json")" "MultiEdit too"
    assert_eq 2 "$(_rc_file NotebookEdit "/home/user/.claude/.credentials.json")" "NotebookEdit too"
    assert_eq 2 "$(_rc_file Write "/tmp/box/.credentials.json")" "a copy anywhere is a token (CFG-960's rule): refused"
}
run_test "blocks Write / Edit / MultiEdit / NotebookEdit whose path is a .credentials.json" test_blocks_file_tools_on_a_credential_file

# ── MUST ALLOW: reading, searching, prose, the binaries' other verbs, the console path ────────────────────────
test_allows_reading_and_searching() {
    local c rc
    for c in 'grep -rn logout docs/' 'rg "/logout" setup/' 'cat docs/research/logout-notes.md' 'git log --grep logout --oneline' \
             'ls -la ~/.claude/.credentials.json' 'stat ~/.claude/.credentials.json' 'test -f ~/.claude/.credentials.json && echo yes' \
             'grep -rn credentials.json setup/tests/' 'head -5 docs/cswap-remove-notes.md'; do
        rc=$(_rc "$c")
        assert_eq 0 "$rc" "allowed: $c"
    done
}
run_test "allows reading and searching for the words (grep, rg, cat, git log --grep, ls, stat, test -f)" test_allows_reading_and_searching

test_allows_prose_and_other_verbs() {
    local c rc
    for c in 'git commit -m "CFG-1547 logout guard" -m "refuses claude auth logout"' 'git -C /tmp/x commit -m "testbox refuses .credentials.json mounts"' \
             $'python3 - <<\'PY\'\nprint("logout is refused; rm .credentials.json too")\nPY' 'echo hello' 'claude --version' 'mclaude --help' \
             'cswap list' 'swap global ultra' 'cswap switch 2' 'swap' 'af cfg-agent-fleet' 'claude -p "summarise the logout guard design"' \
             'bash setup/tests/test-logout-guard.sh' 'tmux send-keys -t cfg -l "startup" Enter' 'rm -f /tmp/credentials.json.bak' \
             'afd notify all "logout guard shipped" --channel telegram' 'curl -s https://example.org/logout-policy'; do
        rc=$(_rc "$c")
        assert_eq 0 "$rc" "allowed: $c"
    done
}
run_test "allows prose (commit messages, heredocs to non-shells, -p prompts), the binaries' other verbs, unrelated files" test_allows_prose_and_other_verbs

test_allows_other_tools_and_other_files() {
    local input rc=0
    assert_eq 0 "$(_rc_file Write "$HOME/.claude/settings.json")" "a settings.json is not this guard's business"
    assert_eq 0 "$(_rc_file Edit "/home/user/proj/notes-on-credentials.json.md")" "a file that merely mentions the name passes"
    input=$(jq -cn '{tool_name:"Read",tool_input:{file_path:"/home/user/.claude/.credentials.json"}}')
    printf '%s' "$input" | bash "$HOOK" >/dev/null 2>&1 || rc=$?
    assert_eq 0 "$rc" "Read is credential-read-guard's tool, not this hook's (exit 0)"
}
run_test "allows Write/Edit on other files and ignores tools it is not registered for" test_allows_other_tools_and_other_files

test_console_path_is_untouched() {
    local n
    n=$(jq -r '[.hooks.UserPromptSubmit[]?.hooks[]?.command | select(test("logout"))] | length' "$TEMPLATE")
    assert_eq 0 "$n" "no UserPromptSubmit hook judges a typed line for /logout (measured $n): the user's own console /logout stays his"
    n=$(grep -c "logout" "$REPO_ROOT/global/hooks/shutdown-follow.sh" "$REPO_ROOT/global/hooks/context-budget.sh" \
                          "$REPO_ROOT/global/hooks/inbox-watch.sh" "$REPO_ROOT/global/hooks/afk-deactivate.sh" | awk -F: '{s+=$2} END {print s+0}')
    assert_eq 0 "$n" "none of the four prompt hooks reads the prompt for logout (measured $n)"
}
run_test "the console path is untouched: no prompt hook looks for /logout (a built-in command fires none anyway)" test_console_path_is_untouched

# ── the message and the registration ─────────────────────────────────────────────────────────────────────────
test_message_names_the_rule_and_the_console() {
    _rc 'claude auth logout' >/dev/null
    assert_contains "$HOOK_STDERR" "CFG-1547" "the message names the item"
    assert_contains "$HOOK_STDERR" "console" "and the console as the one place a logout happens"
    assert_contains "$HOOK_STDERR" "claude auth logout" "and quotes the refused command"
    _rc 'rm ~/.claude/.credentials.json' >/dev/null
    assert_contains "$HOOK_STDERR" ".credentials.json" "a credential-file refusal names the file class"
    assert_not_contains "$HOOK_STDERR" "/home/" "but never prints a resolved home path"
}
run_test "the refusal names CFG-1547, the console and the refused command" test_message_names_the_rule_and_the_console

test_registered_in_template_via_safe_run() {
    local matchers m bash_ok=0 write_ok=0 edit_ok=0
    matchers=$(jq -r '.hooks.PreToolUse[] | select(.hooks[].command | test("safe-run\\.sh logout-guard\\.sh")) | .matcher' "$TEMPLATE" 2>/dev/null)
    echo "    measured: matchers=[$(tr '\n' ' ' <<<"$matchers")]"
    while IFS= read -r m; do
        [[ -n "$m" ]] || continue
        grep -qE "^($m)$" <<<"Bash" && bash_ok=1
        grep -qE "^($m)$" <<<"Write" && write_ok=1
        grep -qE "^($m)$" <<<"Edit" && edit_ok=1
    done <<<"$matchers"
    assert_eq "1 1 1" "$bash_ok $write_ok $edit_ok" "registered through safe-run.sh with matchers covering Bash, Write and Edit (bash write edit = $bash_ok $write_ok $edit_ok)"
    assert_eq 0 "$(jq -r '[.hooks[] | .[] | .hooks[] | .command | select(test("logout-guard") and (test("safe-run") | not))] | length' "$TEMPLATE")" \
        "never registered without safe-run.sh"
}
run_test "registered in setup/config/settings.json via safe-run.sh under PreToolUse for Bash and for Write/Edit" test_registered_in_template_via_safe_run

test_hook_size_within_cap() {
    local h; assert_file_exists "$HOOK" "the hook exists"
    h=$(wc -l < "$HOOK" 2>/dev/null | tr -d ' '); h="${h:-0}"
    assert_eq 1 "$(( h > 0 && h <= 400 ))" "logout-guard.sh is $h lines (bash-script warn threshold 400, CFG-171)"
    bash -n "$HOOK" 2>/dev/null; assert_eq 0 $? "and parses (safe-run.sh syntax-checks it before every run)"
}
run_test "the hook stays under the bash-script size threshold" test_hook_size_within_cap

suite_summary
