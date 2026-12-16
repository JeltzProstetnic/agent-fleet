#!/usr/bin/env bash
# Tests for the SessionStart check that reports a broken deployed MCP config as a WARNING (CFG-1518):
# "MCP: 0 servers", a file holding fewer servers than setup/config/mcp.json.template expects for this
# machine, or a `__X__` placeholder that survived into a deployed server. 2026-12-13: both MCP config copies
# held a test fixture's single dummy server for 14 hours and no session said a word.
#
# Spec: the module runs every SessionStart (filesystem only, milliseconds, no network), calls
# setup/scripts/mcp-render.py check and forwards its FAIL lines to WARNINGS as `MCP: …` with the fix named
# (`afx vault deploy --rebuild-mcp`). Quiet when the config conforms. Extra servers are never a warning.
#
# Harness: the real config-check.sh with all modules (test-check-helpers.sh), a mock config repo holding a COPY
# of the real template + renderer + fleet conf, a mock HOME with the cc-mirror config dir. FLEET_MACHINE names a
# fixture machine so no machine map is consulted.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/test-helpers.sh"
source "$SCRIPT_DIR/test-check-helpers.sh"

suite_header "SessionStart check: deployed MCP config vs the template (CFG-1518)"

# Mock config repo + mock HOME; the canonical MCP file is $MCPF. Sets globals for run_check.
fx() {
    CONFIG_REPO_DIR="$TEST_TMPDIR/config-repo"
    MOCK_HOME="$TEST_TMPDIR/home"
    PROJECT_DIR="$TEST_TMPDIR/project"
    MCPF="$MOCK_HOME/.cc-mirror/mclaude/config/.mcp.json"
    mkdir -p "$MOCK_HOME/.claude" "$MOCK_HOME/.cc-mirror/mclaude/config" "$PROJECT_DIR" \
             "$CONFIG_REPO_DIR/global/hooks" "$CONFIG_REPO_DIR/setup/config/machines/fixturebox"
    create_mock_config_repo "$CONFIG_REPO_DIR"
    cp "$REPO_ROOT/global/hooks/lib-portable.sh" "$TEST_TMPDIR/"
    cp "$REPO_ROOT/global/hooks/lib-portable.sh" "$CONFIG_REPO_DIR/global/hooks/"
    touch "$CONFIG_REPO_DIR/CLAUDE.md"
    ln -sf "$CONFIG_REPO_DIR/CLAUDE.md" "$MOCK_HOME/.claude/CLAUDE.md"
    cp "$REPO_ROOT/setup/scripts/sched-lib.sh" "$CONFIG_REPO_DIR/setup/scripts/"
    cp "$REPO_ROOT/setup/config/mcp.json.template" "$CONFIG_REPO_DIR/setup/config/"
    cp "$REPO_ROOT/setup/config/mcp-servers.conf" "$CONFIG_REPO_DIR/setup/config/"
    printf 'exclude memory\n' > "$CONFIG_REPO_DIR/setup/config/machines/fixturebox/mcp-servers.conf"
    if [[ -f "$REPO_ROOT/setup/scripts/mcp-render.py" ]]; then
        cp "$REPO_ROOT/setup/scripts/mcp-render.py" "$CONFIG_REPO_DIR/setup/scripts/"
    fi
}

# <server…> — write a canonical MCP file holding exactly these servers, fully filled
write_mcp() {
    python3 - "$MCPF" "$@" <<'PY'
import json, sys
servers = {n: {"command": "/fixture/bin/npx", "args": ["-y", "pkg-" + n], "env": {"PATH": "/fixture/bin", "TOKEN": "FIXTURE_" + n.upper()}}
           for n in sys.argv[2:]}
json.dump({"mcpServers": servers}, open(sys.argv[1], "w"), indent=2)
PY
}
CONFORMING="serena github google-workspace context7 twitter jira playwright diagram"   # template minus memory (excluded) minus optional

run_check() {
    local patched
    patched=$(create_patched_script "$CONFIG_REPO_DIR" "$MOCK_HOME" "$PROJECT_DIR")
    CTX=$(extract_additional_context "$(FLEET_MACHINE=fixturebox SCHED_MARKER_DIR="$TEST_TMPDIR/sched" \
          XDG_CACHE_HOME="$TEST_TMPDIR/cache" run_hook "$patched")")
    echo "    measured MCP slice: [$(printf '%s' "$CTX" | grep -o -E 'MCP:[^|]{0,140}' | head -1 || echo none)]"
}

test_fixture_only_file_warns() {
    fx; printf '{"mcpServers": {"x": {"command": "true"}}}\n' > "$MCPF"
    run_check
    assert_contains "$CTX" "WARNING" "goes through WARNINGS so the session acts on it" || return 1
    assert_contains "$CTX" "MCP:" "as an MCP field" || return 1
    assert_contains "$CTX" "MCP_MISSING" "with the tag" || return 1
    assert_contains "$CTX" "8 of 8 expected" "and the measured count" || return 1
    assert_contains "$CTX" "afx vault deploy --rebuild-mcp" "naming the fix"
}
run_test "the 2026-12-13 fixture-only file reaches additionalContext as WARNING MCP: … MCP_MISSING … with the fix" test_fixture_only_file_warns

test_zero_servers_warns() {
    fx; printf '{"mcpServers": {}}\n' > "$MCPF"
    run_check
    assert_contains "$CTX" "MCP:" "an MCP field" || return 1
    assert_contains "$CTX" "MCP_EMPTY" "0 servers is EMPTY" || return 1
    assert_contains "$CTX" "0 servers" "with the count"
}
run_test "MCP: 0 servers is a WARNING" test_zero_servers_warns

test_surviving_placeholder_warns() {
    fx; write_mcp $CONFORMING
    python3 - "$MCPF" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["mcpServers"]["google-workspace"]["env"]["USER_GOOGLE_EMAIL"] = "__GOOGLE_EMAIL__"; json.dump(d, open(sys.argv[1], "w"))
PY
    run_check
    assert_contains "$CTX" "MCP:" "an MCP field" || return 1
    assert_contains "$CTX" "MCP_PLACEHOLDER" "a surviving placeholder" || return 1
    assert_contains "$CTX" "__GOOGLE_EMAIL__" "named"
}
run_test "a __X__ left in a deployed server is a WARNING naming it" test_surviving_placeholder_warns

test_home_copy_is_checked_too() {
    fx; write_mcp $CONFORMING
    printf '{"mcpServers": {"x": {"command": "true"}}}\n' > "$MOCK_HOME/.mcp.json"
    run_check
    assert_contains "$CTX" "MCP:" "the home copy counts" || return 1
    assert_contains "$CTX" "$MOCK_HOME/.mcp.json" "and is the file named"
}
run_test "~/.mcp.json holding the fixture while the canonical copy is fine is still a WARNING" test_home_copy_is_checked_too

test_conforming_file_is_quiet() {
    fx; write_mcp $CONFORMING github-work ris                    # extras are never faulted
    run_check
    assert_not_contains "$CTX" "MCP:" "a conforming config says nothing" || return 1
    assert_not_contains "$CTX" "MCP_" "no tag either"
}
run_test "a conforming config with extra servers: quiet" test_conforming_file_is_quiet

test_no_cc_mirror_is_quiet() {
    fx; rm -rf "$MOCK_HOME/.cc-mirror"
    run_check
    assert_not_contains "$CTX" "MCP:" "no cc-mirror install → nothing to check"
}
run_test "without a cc-mirror config dir the check stays silent" test_no_cc_mirror_is_quiet

test_module_size_within_hook_limit() {
    local f="$REPO_ROOT/global/hooks/checks/24b-mcp-config.sh" n
    [[ -f "$f" ]] || { echo "  module $f missing"; return 1; }
    n=$(wc -l < "$f" | tr -d ' '); echo "    measured: $n lines (hook-check soft limit 100, hard 150)"
    [[ "$n" -le 100 ]] || { echo "  module exceeds the 100-line hook-check limit"; return 1; }
    bash -n "$f" || return 1
}
run_test "module 24b exists, parses, and stays under the 100-line hook-check limit" test_module_size_within_hook_limit

suite_summary
