#!/usr/bin/env bash
# Tests for secrets/vault-manage.sh deploy_mcp_tokens — the MCP config conformance check and `deploy --rebuild-mcp`
# (CFG-1518). 2026-12-13: both MCP config copies held a test fixture's single dummy server `x`; deploy_mcp_tokens
# wrote tokens into no server, copied the fixture over ~/.mcp.json and said "Done". Fixtures only: a sandbox repo
# (template copy, fleet conf, renderer copy), a sandbox copy of the script with an encrypted fixture vault, a fake
# HOME with both config copies, fake npx/uvx/node on PATH, FIXTURE_ values; FLEET_MACHINE fixes the machine so no
# machine map is consulted. The real vault, the real configs and the real ~/.mcp.json are never touched.
source "$(dirname "$0")/test-helpers.sh"

VAULT_SCRIPT="$REPO_ROOT/secrets/vault-manage.sh"

suite_header "vault-manage.sh deploy_mcp_tokens — refuse a non-conforming MCP config, --rebuild-mcp (CFG-1518)"

_MCP_VAULT='{"_meta": {"comment": "test fixture"}, "github_personal": {"token": "FIXTURE_GH_TOKEN"}, "google_workspace": {"client_id": "FIXTURE_G_ID", "client_secret": "FIXTURE_G_SECRET", "email": "hostinger-mail@example.invalid", "gmail_email": "fixture@example.invalid"}, "twitter": {"api_key": "FIXTURE_TW_KEY", "api_secret": "FIXTURE_TW_SECRET", "access_token": "FIXTURE_TW_AT", "access_secret": "FIXTURE_TW_AS"}, "jira": {"url": "https://jira.fixture.invalid", "username": "u@example.invalid", "api_token": "FIXTURE_JIRA_TOKEN"}}'
_FIXTURE_MCP='{"mcpServers": {"x": {"command": "true"}}}'

_mcp_sandbox() {   # [vault-json] → SB (secrets sandbox, encrypted fixture vault), H (fake home), MCPF (canonical file), MREPO
    SB="$TEST_TMPDIR/msecrets"; H="$TEST_TMPDIR/home"; MREPO="$TEST_TMPDIR/mrepo"; MCPF="$H/.cc-mirror/mclaude/config/.mcp.json"
    rm -rf "$SB" "$H" "$MREPO"
    mkdir -p "$SB" "$H/.cc-mirror/mclaude/config" "$TEST_TMPDIR/shm" "$TEST_TMPDIR/bin" "$MREPO/setup/config" "$MREPO/setup/scripts"
    cp "$VAULT_SCRIPT" "$SB/vault-manage.sh"
    printf '%s\n' "${1:-$_MCP_VAULT}" > "$SB/vault.json"
    VAULT_SHM_DIR="$TEST_TMPDIR/shm" VAULT_PASS="deploypass123" VAULT_PASS_CONFIRM="deploypass123" \
        bash "$SB/vault-manage.sh" encrypt >/dev/null 2>&1 || return 1
    cp "$REPO_ROOT/setup/config/mcp.json.template" "$MREPO/setup/config/"
    cp "$REPO_ROOT/setup/config/mcp-servers.conf" "$MREPO/setup/config/"
    cp "$REPO_ROOT/setup/scripts/mcp-render.py" "$MREPO/setup/scripts/"
    local b; for b in npx uvx node; do printf '#!/bin/sh\nexit 0\n' > "$TEST_TMPDIR/bin/$b"; chmod +x "$TEST_TMPDIR/bin/$b"; done
}
_mcp_deploy() {  # [deploy args…] — a non-interactive deploy in the sandbox; DEPLOY_RC, output in $SB/out
    DEPLOY_RC=0
    env -u CC_MIRROR_DIR -u CLAUDE_CONFIG_DIR -u CLAUDE_SECURESTORAGE_CONFIG_DIR -u SCHED_MACHINE SHELL=/bin/sh \
        HOME="$H" PATH="$TEST_TMPDIR/bin:$PATH" CONFIG_REPO="$MREPO" FLEET_MACHINE=fixturebox \
        VAULT_SHM_DIR="$TEST_TMPDIR/shm" VAULT_PASS="deploypass123" \
        bash "$SB/vault-manage.sh" deploy "$@" < /dev/null > "$SB/out" 2>&1 || DEPLOY_RC=$?
}
_mcp_servers() { python3 -c 'import json,sys; print(" ".join(sorted(json.load(open(sys.argv[1]))["mcpServers"])))' "$1" 2>/dev/null; }
_mcp_field() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["mcpServers"][sys.argv[2]]["env"][sys.argv[3]])' "$@" 2>/dev/null; }

test_deploy_refuses_fixture_only_mcp_config() {
    _mcp_sandbox || { echo "  fixture encrypt failed"; return 1; }
    printf '%s\n' "$_FIXTURE_MCP" > "$MCPF"; printf '%s\n' "$_FIXTURE_MCP" > "$H/.mcp.json"
    _mcp_deploy
    local out; out=$(cat "$SB/out")
    echo "    measured: rc=$DEPLOY_RC [$(grep -E 'REFUSED|FAIL: MCP' <<< "$out" | head -1 | cut -c1-150)]"
    assert_neq "0" "$DEPLOY_RC" "a fixture-only MCP config makes deploy FAIL (2026-12-13 it said Done)" || return 1
    assert_contains "$out" "FAIL: MCP_MISSING $MCPF" "the check names the file and the tag" || return 1
    assert_contains "$out" "REFUSED" "and deploy says it refused" || return 1
    assert_contains "$out" "deploy --rebuild-mcp" "naming the rebuild verb" || return 1
    assert_eq "$_FIXTURE_MCP" "$(cat "$MCPF")" "the canonical file is untouched" || return 1
    assert_eq "$_FIXTURE_MCP" "$(cat "$H/.mcp.json")" "and the home copy too (2026-12-13 the fixture was copied over it)" || return 1
    assert_file_not_exists "$MCPF.bak" "no token-fill backup was written: the fill never ran" || return 1
    assert_file_not_exists "$SB/vault.json" "the decrypted vault is removed on the refusal" || return 1
    assert_not_contains "$out" "FIXTURE_GH_TOKEN" "no value in the output"
}
run_test "deploy REFUSES (non-zero, loud) an MCP config holding only a fixture server; both copies untouched" \
    test_deploy_refuses_fixture_only_mcp_config

test_deploy_rebuild_mcp_renders_from_template() {
    _mcp_sandbox || { echo "  fixture encrypt failed"; return 1; }
    printf '%s\n' "$_FIXTURE_MCP" > "$MCPF"; printf '%s\n' "$_FIXTURE_MCP" > "$H/.mcp.json"
    _mcp_deploy --rebuild-mcp
    local out; out=$(cat "$SB/out")
    echo "    measured: rc=$DEPLOY_RC; servers: [$(_mcp_servers "$MCPF")]; backups: $(ls -A "$H/.cc-mirror/mclaude/config/" | grep -c before-rebuild)"
    assert_eq "0" "$DEPLOY_RC" "the rebuild deploy completes: $(tail -5 "$SB/out")" || return 1
    assert_eq "context7 diagram github google-workspace jira memory playwright serena twitter" "$(_mcp_servers "$MCPF")" \
        "the template's servers (postgres, linkedin optional and valueless → absent; memory not excluded on fixturebox; the fixture's x not kept)" || return 1
    assert_eq "0" "$(grep -c '__[A-Z][A-Z0-9_]*__' "$MCPF" || true)" "no placeholder survives" || return 1
    assert_eq "FIXTURE_GH_TOKEN" "$(_mcp_field "$MCPF" github GITHUB_PERSONAL_ACCESS_TOKEN)" "tokens come from the vault" || return 1
    assert_eq "fixture@example.invalid" "$(_mcp_field "$MCPF" google-workspace USER_GOOGLE_EMAIL)" "USER_GOOGLE_EMAIL is filled" || return 1
    local bak; bak=$(ls "$H/.cc-mirror/mclaude/config/".mcp.json.before-rebuild-* 2>/dev/null | head -1)
    [[ -n "$bak" ]] || { echo "  no .mcp.json.before-rebuild-* backup beside the file"; return 1; }
    assert_eq "$_FIXTURE_MCP" "$(cat "$bak")" "the backup holds the replaced file" || return 1
    cmp -s "$MCPF" "$H/.mcp.json" || { echo "  ~/.mcp.json was not synced from the rebuilt canonical file"; return 1; }
    assert_contains "$out" "Rendered 9 server(s)" "the renderer reported its count" || return 1
    assert_contains "$out" "Tokens deployed." "the deploy ran to its end" || return 1
    assert_not_contains "$out" "FIXTURE_GH_TOKEN" "no value in the output" || return 1
    assert_not_contains "$out" "FIXTURE_G_SECRET" "none" || return 1
    _mcp_deploy; echo "    measured (plain deploy after the rebuild): rc=$DEPLOY_RC"
    assert_eq "0" "$DEPLOY_RC" "the rebuilt file is accepted by the next plain deploy"
}
run_test "deploy --rebuild-mcp renders the template (backup kept, tokens + email filled, home copy synced); the next deploy accepts it" \
    test_deploy_rebuild_mcp_renders_from_template

test_deploy_rebuild_keeps_extra_servers() {
    _mcp_sandbox || { echo "  fixture encrypt failed"; return 1; }
    cat > "$MCPF" <<'JSON'
{"mcpServers": {"serena": {"command": "old"}, "github": {"command": "old", "env": {"GITHUB_PERSONAL_ACCESS_TOKEN": "OLD_FIXTURE"}},
                "github-work": {"command": "npx", "env": {"GITHUB_PERSONAL_ACCESS_TOKEN": "FIXTURE_IV_OLD"}}, "ris": {"command": "ris-mcp-ts"}}}
JSON
    _mcp_deploy --rebuild-mcp
    echo "    measured: rc=$DEPLOY_RC; servers: [$(_mcp_servers "$MCPF")]"
    assert_eq "0" "$DEPLOY_RC" "the rebuild completes: $(tail -3 "$SB/out")" || return 1
    assert_contains "$(_mcp_servers "$MCPF")" "github-work" "github-work (not in the template) survives the rebuild" || return 1
    assert_contains "$(_mcp_servers "$MCPF")" "ris" "so does ris" || return 1
    assert_eq "FIXTURE_GH_TOKEN" "$(_mcp_field "$MCPF" github GITHUB_PERSONAL_ACCESS_TOKEN)" "template servers are rendered fresh" || return 1
    assert_contains "$(cat "$SB/out")" "[KEEP] github-work" "and the kept extras are reported" || return 1
    assert_not_contains "$(cat "$SB/out")" "FIXTURE_IV_OLD" "without a value"
}
run_test "deploy --rebuild-mcp keeps servers the template does not know (github-work, ris) and says so" \
    test_deploy_rebuild_keeps_extra_servers

test_deploy_fills_google_email_or_leaves_server_out() {
    _mcp_sandbox || { echo "  fixture encrypt failed"; return 1; }
    _mcp_deploy --rebuild-mcp; [[ $DEPLOY_RC == 0 ]] || { echo "  setup rebuild failed: $(tail -3 "$SB/out")"; return 1; }
    python3 - "$MCPF" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["mcpServers"]["google-workspace"]["env"]["USER_GOOGLE_EMAIL"] = "__GOOGLE_EMAIL__"; json.dump(d, open(sys.argv[1], "w"))
PY
    _mcp_deploy
    echo "    measured (email in vault): rc=$DEPLOY_RC, USER_GOOGLE_EMAIL=$(_mcp_field "$MCPF" google-workspace USER_GOOGLE_EMAIL)"
    assert_eq "0" "$DEPLOY_RC" "a conforming file with the 2026-12-13 leftover placeholder is accepted" || return 1
    assert_eq "fixture@example.invalid" "$(_mcp_field "$MCPF" google-workspace USER_GOOGLE_EMAIL)" "and the token fill fills USER_GOOGLE_EMAIL from google_workspace.gmail_email (the Gmail account the OAuth token is for, never the Hostinger address in .email)" || return 1
    _mcp_sandbox '{"github_personal": {"token": "FIXTURE_GH_TOKEN"}, "google_workspace": {"client_id": "FIXTURE_G_ID", "client_secret": "FIXTURE_G_SECRET"}, "twitter": {"api_key": "FIXTURE_TW_KEY", "api_secret": "FIXTURE_TW_SECRET", "access_token": "FIXTURE_TW_AT", "access_secret": "FIXTURE_TW_AS"}, "jira": {"url": "https://jira.fixture.invalid", "username": "u@example.invalid", "api_token": "FIXTURE_JIRA_TOKEN"}}' || return 1
    _mcp_deploy --rebuild-mcp
    local out; out=$(cat "$SB/out")
    echo "    measured (no email key): rc=$DEPLOY_RC; servers: [$(_mcp_servers "$MCPF")] [$(grep 'LEFT OUT' <<< "$out" | head -1 | cut -c1-120)]"
    assert_eq "0" "$DEPLOY_RC" "the rebuild still completes" || return 1
    assert_not_contains "$(_mcp_servers "$MCPF")" "google-workspace" "google-workspace is LEFT OUT rather than written with __GOOGLE_EMAIL__" || return 1
    assert_contains "$out" "WARNING: google-workspace LEFT OUT" "loudly" || return 1
    assert_contains "$out" "google_workspace.gmail_email" "naming the vault key to set"
}
run_test "a plain deploy fills USER_GOOGLE_EMAIL from the vault; a rebuild without that key leaves google-workspace out, loudly" \
    test_deploy_fills_google_email_or_leaves_server_out

test_deploy_without_mcp_file_still_warns_and_continues() {
    _mcp_sandbox || { echo "  fixture encrypt failed"; return 1; }
    rmdir "$H/.cc-mirror/mclaude/config"
    _mcp_deploy
    echo "    measured: rc=$DEPLOY_RC [$(grep -E 'No MCP config' "$SB/out" | head -1 | cut -c1-100)]"
    assert_eq "0" "$DEPLOY_RC" "no MCP file at all is a warning, not a refusal (unchanged)" || return 1
    assert_contains "$(cat "$SB/out")" "No MCP config found" "the old warning" || return 1
    assert_contains "$(cat "$SB/out")" "deploy --rebuild-mcp" "now also names the way to create one"
}
run_test "with no MCP config at all deploy still warns and continues, naming --rebuild-mcp" \
    test_deploy_without_mcp_file_still_warns_and_continues

test_deploy_rejects_unknown_flag() {
    _mcp_sandbox || { echo "  fixture encrypt failed"; return 1; }
    _mcp_deploy --rebuild-everything
    echo "    measured: rc=$DEPLOY_RC"
    assert_eq "2" "$DEPLOY_RC" "an unknown deploy flag is a usage error" || return 1
    assert_file_not_exists "$SB/vault.json" "and nothing was decrypted"
}
run_test "deploy with an unknown flag exits 2 before touching the vault" test_deploy_rejects_unknown_flag

suite_summary
