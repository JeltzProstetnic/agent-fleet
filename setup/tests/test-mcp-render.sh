#!/usr/bin/env bash
# Tests for setup/scripts/mcp-render.py — renders setup/config/mcp.json.template from the vault and this
# machine, and checks a deployed MCP config against it (CFG-1518: after the 2026-12-13 incident both MCP
# config copies held a test fixture's single dummy server and nothing said so; a hand-made restore left
# `__GOOGLE_EMAIL__` in the google-workspace server). Fixtures only: a sandbox repo under TEST_TMPDIR with a
# COPY of the real template, fixture conf files, a fake vault of FIXTURE_ markers and fake npx/uvx/node on
# PATH; HOME is the sandbox. No value here is a credential.
source "$(dirname "$0")/test-helpers.sh"

RENDER="$REPO_ROOT/setup/scripts/mcp-render.py"
TEMPLATE="$REPO_ROOT/setup/config/mcp.json.template"

suite_header "mcp-render.py — MCP template renderer + deployed-config check (CFG-1518)"

_FULL_VAULT=$(cat <<'JSON'
{
  "_meta": {"comment": "test fixture"},
  "github_personal": {"token": "FIXTURE_GH_TOKEN"},
  "google_workspace": {"client_id": "FIXTURE_G_ID", "client_secret": "FIXTURE_G_SECRET", "email": "hostinger-mail@example.invalid", "gmail_email": "fixture@example.invalid"},
  "twitter": {"api_key": "FIXTURE_TW_KEY", "api_secret": "FIXTURE_TW_SECRET", "access_token": "FIXTURE_TW_AT", "access_secret": "FIXTURE_TW_AS"},
  "jira": {"url": "https://jira.fixture.invalid", "username": "jira-user@example.invalid", "api_token": "FIXTURE_JIRA_TOKEN"},
  "postgres": {"url": "postgresql://fixture:FIXTURE_PG_PW@db.fixture.invalid/db"},
  "linkedin": {"client_id": "FIXTURE_LI_ID", "client_secret": "FIXTURE_LI_SECRET", "access_token": "FIXTURE_LI_AT", "server_path": "/vault/linkedin-mcp/index.js"}
}
JSON
)
_SECRETS="FIXTURE_GH_TOKEN FIXTURE_G_SECRET FIXTURE_TW_SECRET FIXTURE_TW_AS FIXTURE_JIRA_TOKEN FIXTURE_PG_PW FIXTURE_LI_AT fixture@example.invalid"

# [vault-json] — sandbox repo R (template copy, fleet conf, machine conf for `fixturebox`, renderer copy),
# fake binaries in BIN, the vault at VAULT, the render target OUT.
_stage() {
    R="$TEST_TMPDIR/repo"; BIN="$TEST_TMPDIR/bin"; VAULT="$TEST_TMPDIR/vault.json"; OUT="$TEST_TMPDIR/cfg/.mcp.json"
    mkdir -p "$R/setup/config/machines/fixturebox" "$R/setup/scripts" "$BIN" "$TEST_TMPDIR/cfg"
    cp "$TEMPLATE" "$R/setup/config/mcp.json.template"
    cp "$RENDER" "$R/setup/scripts/mcp-render.py"
    printf '# fixture fleet conf\noptional postgres linkedin\n' > "$R/setup/config/mcp-servers.conf"
    printf 'exclude memory   # fixture machine conf\n' > "$R/setup/config/machines/fixturebox/mcp-servers.conf"
    local b; for b in npx uvx node; do printf '#!/bin/sh\nexit 0\n' > "$BIN/$b"; chmod +x "$BIN/$b"; done
    printf '%s\n' "${1:-$_FULL_VAULT}" > "$VAULT"
}
# [args…] — run a verb as machine ${MACHINE-fixturebox} (MACHINE= → no machine env at all); RC + OUTPUT
_run() {
    local m="${MACHINE-fixturebox}"
    local -a envargs=(env -u FLEET_MACHINE -u SCHED_MACHINE -u CONFIG_REPO)
    [[ -n "$m" ]] && envargs+=(FLEET_MACHINE="$m")
    RC=0
    OUTPUT=$("${envargs[@]}" PATH="$BIN:$PATH" HOME="$TEST_TMPDIR" MCP_VAULT_PLAIN="$VAULT" python3 -I "$RENDER" "$@" 2>&1) || RC=$?
}
_render() { _run render --repo "$R" --out "$OUT" "$@"; }
_servers() { python3 -c 'import json,sys; print(" ".join(sorted(json.load(open(sys.argv[1]))["mcpServers"])))' "$1"; }
_field() {  # <file> <server> <json path…>
    python3 -c 'import json,sys; v=json.load(open(sys.argv[1]))["mcpServers"][sys.argv[2]]
for k in sys.argv[3:]: v=v[int(k)] if isinstance(v,list) else v[k]
print(v)' "$@"
}
_assert_no_secret_in_output() {
    local s; for s in $_SECRETS; do assert_not_contains "$OUTPUT" "$s" "the output never carries a vault value ($s)" || return 1; done
}
_TEMPLATE_PLACEHOLDERS=$(grep -o '__[A-Z][A-Z0-9_]*__' "$TEMPLATE" | sort -u)
_TEMPLATE_SERVERS=$(python3 -c 'import json,sys; print(" ".join(sorted(json.load(open(sys.argv[1]))["mcpServers"])))' "$TEMPLATE")

# ── placeholders: every __X__ in the template is enumerated with a source ─────────────────────────

test_placeholders_enumerates_the_template() {
    _stage; _run placeholders --template "$R/setup/config/mcp.json.template"
    local n_t n_o; n_t=$(printf '%s\n' "$_TEMPLATE_PLACEHOLDERS" | wc -l | tr -d ' '); n_o=$(grep -c '^__' <<< "$OUTPUT" || true)
    echo "    measured: template holds $n_t distinct placeholders, the verb listed $n_o (rc=$RC)"
    assert_eq "0" "$RC" "placeholders exits 0" || return 1
    assert_eq "$n_t" "$n_o" "one line per distinct placeholder" || return 1
    local p; for p in $_TEMPLATE_PLACEHOLDERS; do assert_contains "$OUTPUT" "$p" "$p is listed" || return 1; done
    assert_not_contains "$OUTPUT" "unmapped" "every placeholder of the real template has a source" || return 1
    assert_contains "$OUTPUT" "__GOOGLE_EMAIL__" "the email placeholder the 2026-12-13 restore left unfilled is known" || return 1
    assert_contains "$OUTPUT" "google_workspace.gmail_email" "and maps to a vault key"
}
run_test "placeholders lists every __X__ of the real template with its source" test_placeholders_enumerates_the_template

# ── render: a full vault fills everything, excluded servers stay out, nothing half-filled ─────────

test_render_full_vault() {
    _stage; _render
    echo "    measured: rc=$RC; servers: [$(_servers "$OUT" 2>/dev/null)]"
    assert_eq "0" "$RC" "render exits 0: $OUTPUT" || return 1
    assert_file_exists "$OUT" "the config is written" || return 1
    assert_eq "600" "$(stat -c %a "$OUT")" "mode 600 — it holds tokens" || return 1
    local want; want=$(tr ' ' '\n' <<< "$_TEMPLATE_SERVERS" | grep -vx memory | tr '\n' ' ' | sed 's/ $//')
    assert_eq "$want" "$(_servers "$OUT")" "every template server except the excluded memory" || return 1
    assert_eq "0" "$(grep -c '__[A-Z][A-Z0-9_]*__' "$OUT" || true)" "no placeholder survives" || return 1
    assert_eq "fixture@example.invalid" "$(_field "$OUT" google-workspace env USER_GOOGLE_EMAIL)" "USER_GOOGLE_EMAIL comes from google_workspace.gmail_email (the Gmail account the OAuth token is for, never the Hostinger address in .email)" || return 1
    assert_eq "FIXTURE_GH_TOKEN" "$(_field "$OUT" github env GITHUB_PERSONAL_ACCESS_TOKEN)" "the GitHub token is filled" || return 1
    assert_eq "$BIN/npx" "$(_field "$OUT" github command)" "npx resolves to the binary on PATH" || return 1
    assert_eq "$BIN/uvx" "$(_field "$OUT" serena command)" "__SERENA_CMD__ is uvx" || return 1
    assert_eq "$BIN/uvx" "$(_field "$OUT" jira command)" "__JIRA_CMD__ is uvx" || return 1
    assert_eq "/vault/linkedin-mcp/index.js" "$(_field "$OUT" linkedin args 0)" "the linkedin server path comes from the vault" || return 1
    assert_contains "$(_field "$OUT" github env PATH)" "$BIN" "the PATH env carries the dir node/npx live in" || return 1
    assert_contains "$OUTPUT" "[SKIP] memory — excluded on fixturebox" "the exclusion is reported" || return 1
    assert_contains "$OUTPUT" "Rendered 10 server(s)" "the summary counts the servers written" || return 1
    _assert_no_secret_in_output
}
run_test "render: full vault → every server but the excluded one, placeholders all filled, mode 600, no value printed" test_render_full_vault

test_render_leaves_out_unfillable_servers_loudly() {
    _stage '{"github_personal": {"token": "FIXTURE_GH_TOKEN"}, "google_workspace": {"client_id": "FIXTURE_G_ID", "client_secret": "FIXTURE_G_SECRET", "email": "hostinger-mail@example.invalid", "gmail_email": "fixture@example.invalid"}, "jira": {"url": "https://jira.fixture.invalid", "username": "u@example.invalid", "api_token": "PASTE_HERE"}}'
    _render
    echo "    measured: rc=$RC; servers: [$(_servers "$OUT" 2>/dev/null)]"
    assert_eq "0" "$RC" "a left-out server is loud, not fatal" || return 1
    assert_eq "context7 diagram github google-workspace playwright serena" "$(_servers "$OUT")" "twitter, jira (PASTE value), postgres, linkedin are absent — never half-filled" || return 1
    assert_contains "$OUTPUT" "WARNING: twitter LEFT OUT" "a required server without values is a WARNING" || return 1
    assert_contains "$OUTPUT" "__TWITTER_API_KEY__" "naming the placeholder" || return 1
    assert_contains "$OUTPUT" "twitter.api_key" "and the vault key that would fill it" || return 1
    assert_contains "$OUTPUT" "WARNING: jira LEFT OUT" "a PASTE_ placeholder value counts as missing" || return 1
    assert_contains "$OUTPUT" "[SKIP] postgres — optional" "an optional server without values is a SKIP, not a warning" || return 1
    assert_contains "$OUTPUT" "[SKIP] linkedin — optional" "same for linkedin" || return 1
    assert_eq "0" "$(grep -c '__[A-Z][A-Z0-9_]*__' "$OUT" || true)" "no placeholder survives in the file" || return 1
    rm -f "$OUT"; _render --strict
    echo "    measured (--strict): rc=$RC, file written: $([[ -e "$OUT" ]] && echo yes || echo no)"
    assert_eq "4" "$RC" "--strict exits 4 when a required server was left out" || return 1
    assert_file_not_exists "$OUT" "and writes nothing"
}
run_test "render: a server whose value is missing or PASTE_ is left out with a WARNING; optional ones with a SKIP; --strict refuses" \
    test_render_leaves_out_unfillable_servers_loudly

test_render_conf_set_wins_and_aliases_follow() {
    _stage
    printf 'exclude memory\nset LINKEDIN_SERVER_PATH /conf/linkedin.js\nset __UVX_CMD__ /opt/uv/uvx\n' > "$R/setup/config/machines/fixturebox/mcp-servers.conf"
    _render
    assert_eq "0" "$RC" "render exits 0: $OUTPUT" || return 1
    assert_eq "/conf/linkedin.js" "$(_field "$OUT" linkedin args 0)" "a conf 'set' beats the vault key" || return 1
    assert_eq "/opt/uv/uvx" "$(_field "$OUT" google-workspace command)" "set UVX_CMD (with or without underscores) is honoured" || return 1
    assert_eq "/opt/uv/uvx" "$(_field "$OUT" serena command)" "__SERENA_CMD__ follows UVX_CMD" || return 1
    assert_eq "/opt/uv/uvx" "$(_field "$OUT" jira command)" "__JIRA_CMD__ follows UVX_CMD" || return 1
    assert_eq "$BIN/npx" "$(_field "$OUT" context7 command)" "unset tools still resolve from PATH"
}
run_test "render: machine conf 'set' overrides a value; SERENA_CMD/JIRA_CMD follow UVX_CMD" test_render_conf_set_wins_and_aliases_follow

test_render_tool_missing_falls_back_to_bare_name() {
    _stage; rm -f "$BIN/uvx"; _render
    assert_eq "0" "$RC" "a missing tool is not fatal: $OUTPUT" || return 1
    assert_eq "uvx" "$(_field "$OUT" serena command)" "the bare tool name is written (as the installer does)" || return 1
    assert_contains "$OUTPUT" "[NOTE] uvx not on PATH" "and said so"
}
run_test "render: a tool missing from PATH is written as its bare name with a NOTE" test_render_tool_missing_falls_back_to_bare_name

test_render_zero_servers_is_fatal_and_writes_nothing() {
    _stage '{}'
    printf '{"mcpServers": {"only": {"command": "__NPX_CMD__", "env": {"TOKEN": "__GITHUB_TOKEN__"}}}}\n' > "$R/setup/config/mcp.json.template"
    _render
    echo "    measured: rc=$RC, file written: $([[ -e "$OUT" ]] && echo yes || echo no)"
    assert_eq "1" "$RC" "nothing renderable is fatal" || return 1
    assert_file_not_exists "$OUT" "an empty server set is never written" || return 1
    assert_contains "$OUTPUT" "0 server" "the message says what happened"
}
run_test "render: when no server can be rendered nothing is written and the exit is 1" test_render_zero_servers_is_fatal_and_writes_nothing

test_render_merge_keeps_extra_servers() {
    _stage
    cat > "$TEST_TMPDIR/existing.json" <<'JSON'
{"mcpServers": {"github": {"command": "old", "env": {"GITHUB_PERSONAL_ACCESS_TOKEN": "OLD_FIXTURE"}},
                "github-work": {"command": "npx", "args": ["-y", "@modelcontextprotocol/server-github"], "env": {"GITHUB_PERSONAL_ACCESS_TOKEN": "FIXTURE_IV_TOKEN"}},
                "ris": {"command": "ris-mcp-ts"},
                "memory": {"command": "npx", "args": ["-y", "@modelcontextprotocol/server-memory"]}}}
JSON
    _render --merge "$TEST_TMPDIR/existing.json"
    echo "    measured: rc=$RC; servers: [$(_servers "$OUT" 2>/dev/null)]"
    assert_eq "0" "$RC" "render exits 0: $OUTPUT" || return 1
    assert_eq "FIXTURE_GH_TOKEN" "$(_field "$OUT" github env GITHUB_PERSONAL_ACCESS_TOKEN)" "a template server is rendered fresh, not kept" || return 1
    assert_eq "FIXTURE_IV_TOKEN" "$(_field "$OUT" github-work env GITHUB_PERSONAL_ACCESS_TOKEN)" "an extra server is kept verbatim" || return 1
    assert_eq "ris-mcp-ts" "$(_field "$OUT" ris command)" "every extra is kept" || return 1
    assert_not_contains "$(_servers "$OUT")" "memory" "an excluded server is dropped even when the old file had it" || return 1
    assert_contains "$OUTPUT" "[KEEP] github-work" "kept extras are reported" || return 1
    assert_contains "$OUTPUT" "[KEEP] ris" "each of them" || return 1
    assert_not_contains "$OUTPUT" "FIXTURE_IV_TOKEN" "without printing a value" || return 1
    printf '{"mcpServers": {"x": {"command": "true"}}}\n' > "$TEST_TMPDIR/fixture.json"
    _render --merge "$TEST_TMPDIR/fixture.json"
    echo "    measured (merge from the fixture-only file): rc=$RC; servers: [$(_servers "$OUT" 2>/dev/null)]"
    assert_eq "0" "$RC" "render exits 0: $OUTPUT" || return 1
    assert_eq "context7 diagram github google-workspace jira linkedin playwright postgres serena twitter" "$(_servers "$OUT")" \
        "a file sharing no server with the template is not a predecessor: its dummy server x is not kept" || return 1
    assert_contains "$OUTPUT" "[NOTE] --merge $TEST_TMPDIR/fixture.json shares no server with the template" "and the renderer says why"
}
run_test "render --merge: servers not in the template are kept verbatim, excluded ones dropped, template ones re-rendered" \
    test_render_merge_keeps_extra_servers

test_render_resolves_repo_from_its_own_location_and_machine_from_argument() {
    _stage
    MACHINE= _run render --out "$OUT" --machine fixturebox                       # the copy in R, no --repo, no machine env
    RC2=$RC; OUTPUT2="$OUTPUT"
    rm -f "$OUT"
    OUTPUT=$(env -u FLEET_MACHINE -u SCHED_MACHINE -u CONFIG_REPO PATH="$BIN:$PATH" HOME="$TEST_TMPDIR" MCP_VAULT_PLAIN="$VAULT" \
        python3 -I "$R/setup/scripts/mcp-render.py" render --out "$OUT" --machine fixturebox 2>&1) || RC=$?
    echo "    measured: rc=$RC; servers: [$(_servers "$OUT" 2>/dev/null)]"
    assert_eq "0" "$RC" "the repo copy finds its template two directories up: $OUTPUT" || return 1
    assert_not_contains "$(_servers "$OUT")" "memory" "--machine selects the machine conf" || return 1
    rm -f "$OUT"
    MACHINE= _run render --repo "$R" --out "$OUT"                                 # no machine at all
    assert_eq "0" "$RC" "an unknown machine still renders: $OUTPUT" || return 1
    assert_contains "$(_servers "$OUT")" "memory" "with the fleet conf only (no exclusion)" || return 1
    assert_contains "$OUTPUT" "machine: unknown" "and says the machine is unknown"
}
run_test "render: the repo is found from the script's location; --machine picks the overlay; no machine = fleet conf only" \
    test_render_resolves_repo_from_its_own_location_and_machine_from_argument

# ── check: the deployed file holds the template's servers for this machine ───────────────────────

_check() { _run check --repo "$R" "$@"; }

test_check_passes_a_rendered_file_and_lists_extras() {
    _stage; _render || true
    python3 - "$OUT" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["mcpServers"]["github-work"] = {"command": "npx"}; d["mcpServers"]["ris"] = {"command": "ris-mcp-ts"}
json.dump(d, open(sys.argv[1], "w"))
PY
    _check --file "$OUT"
    echo "    measured: rc=$RC [$(grep -E '^(OK|FAIL|WARN)' <<< "$OUTPUT" | head -2 | tr '\n' ' ')]"
    assert_eq "0" "$RC" "a conforming file passes" || return 1
    assert_contains "$OUTPUT" "OK: $OUT" "with an OK line naming the file" || return 1
    assert_contains "$OUTPUT" "extras: github-work, ris" "extra servers are listed, never faulted" || return 1
    assert_not_contains "$OUTPUT" "pst-search" "a server outside the template (a project-only server) is never mentioned" || return 1
    assert_not_contains "$OUTPUT" "FAIL" "no FAIL line"
}
run_test "check: a rendered file with extra servers passes; extras listed; pst-search never an issue" test_check_passes_a_rendered_file_and_lists_extras

test_check_fails_the_incident_shapes() {
    _stage
    printf '{"mcpServers": {"x": {"command": "true"}}}\n' > "$TEST_TMPDIR/fixture.json"
    _check --file "$TEST_TMPDIR/fixture.json"
    echo "    measured (fixture-only): rc=$RC [$(grep '^FAIL' <<< "$OUTPUT" | head -1 | cut -c1-160)]"
    assert_eq "1" "$RC" "the 2026-12-13 fixture file fails" || return 1
    assert_contains "$OUTPUT" "FAIL: MCP_MISSING $TEST_TMPDIR/fixture.json" "as MISSING, naming the file" || return 1
    assert_contains "$OUTPUT" "8 of 8 expected" "with the measured count" || return 1
    assert_contains "$OUTPUT" "serena" "and the missing names" || return 1
    printf '{"mcpServers": {}}\n' > "$TEST_TMPDIR/empty.json"; _check --file "$TEST_TMPDIR/empty.json"
    assert_eq "1" "$RC" "0 servers fails" || return 1
    assert_contains "$OUTPUT" "FAIL: MCP_EMPTY $TEST_TMPDIR/empty.json — 0 servers" "as EMPTY with the count" || return 1
    printf 'NOT JSON' > "$TEST_TMPDIR/bad.json"; _check --file "$TEST_TMPDIR/bad.json"
    assert_eq "1" "$RC" "non-JSON fails" || return 1
    assert_contains "$OUTPUT" "FAIL: MCP_INVALID $TEST_TMPDIR/bad.json" "as INVALID" || return 1
    _check --file "$TEST_TMPDIR/absent.json"
    assert_eq "1" "$RC" "a missing file fails" || return 1
    assert_contains "$OUTPUT" "FAIL: MCP_MISSING_FILE $TEST_TMPDIR/absent.json" "as MISSING_FILE"
}
run_test "check: fixture-only, empty, non-JSON and absent files each FAIL with their tag and measured values" test_check_fails_the_incident_shapes

test_check_fails_a_surviving_placeholder() {
    _stage; _render || true
    python3 - "$OUT" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["mcpServers"]["google-workspace"]["env"]["USER_GOOGLE_EMAIL"] = "__GOOGLE_EMAIL__"
json.dump(d, open(sys.argv[1], "w"))
PY
    _check --file "$OUT"
    echo "    measured: rc=$RC [$(grep '^FAIL' <<< "$OUTPUT" | head -1 | cut -c1-160)]"
    assert_eq "1" "$RC" "a surviving placeholder fails" || return 1
    assert_contains "$OUTPUT" "FAIL: MCP_PLACEHOLDER $OUT" "as PLACEHOLDER" || return 1
    assert_contains "$OUTPUT" "google-workspace.env.USER_GOOGLE_EMAIL=__GOOGLE_EMAIL__" "naming where and which" || return 1
    _assert_no_secret_in_output
}
run_test "check: a __X__ left in a deployed server FAILs as PLACEHOLDER, naming server, field and placeholder" test_check_fails_a_surviving_placeholder

test_check_exclusions_and_excluded_present() {
    _stage; _render || true
    _check --file "$OUT" --machine otherbox                        # no machine conf → memory is required
    assert_eq "1" "$RC" "on a machine without the exclusion the file lacks memory" || return 1
    assert_contains "$OUTPUT" "1 of 9 expected" "measured: one of nine" || return 1
    assert_contains "$OUTPUT" "memory" "named" || return 1
    python3 - "$OUT" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["mcpServers"]["memory"] = {"command": "npx"}; json.dump(d, open(sys.argv[1], "w"))
PY
    _check --file "$OUT"
    echo "    measured (excluded present): rc=$RC [$(grep '^WARN' <<< "$OUTPUT" | head -1 | cut -c1-140)]"
    assert_eq "0" "$RC" "an excluded server being present is not a failure" || return 1
    assert_contains "$OUTPUT" "WARN: MCP_EXCLUDED_PRESENT" "but a WARN line" || return 1
    assert_contains "$OUTPUT" "memory" "naming it"
}
run_test "check: the machine conf decides what is expected; an excluded server still present is WARN, not FAIL" test_check_exclusions_and_excluded_present

test_check_default_files_are_the_two_live_copies() {
    _stage; _render || true
    local mirror="$TEST_TMPDIR/.cc-mirror/mclaude/config"; mkdir -p "$mirror"
    cp "$OUT" "$mirror/.mcp.json"
    printf '{"mcpServers": {"x": {"command": "true"}}}\n' > "$TEST_TMPDIR/.mcp.json"
    CC_MIRROR_DIR="$TEST_TMPDIR/.cc-mirror/mclaude" _check
    echo "    measured: rc=$RC [$(grep -E '^(OK|FAIL)' <<< "$OUTPUT" | cut -c1-80 | tr '\n' '|')]"
    assert_eq "1" "$RC" "the home copy holding the fixture fails the check" || return 1
    assert_contains "$OUTPUT" "OK: $mirror/.mcp.json" "the canonical copy is OK" || return 1
    assert_contains "$OUTPUT" "FAIL: MCP_MISSING $TEST_TMPDIR/.mcp.json" "the home copy is the one named" || return 1
    rm -f "$mirror/.mcp.json" "$TEST_TMPDIR/.mcp.json"
    CC_MIRROR_DIR="$TEST_TMPDIR/.cc-mirror/mclaude" _check
    assert_eq "1" "$RC" "no file at all fails" || return 1
    assert_contains "$OUTPUT" "FAIL: MCP_MISSING_FILE $mirror/.mcp.json" "naming the canonical path"
}
run_test "check without --file: the cc-mirror config and ~/.mcp.json are both checked; neither present = MISSING_FILE" \
    test_check_default_files_are_the_two_live_copies

test_expected_lists_the_sets() {
    _stage; _run expected --repo "$R"
    echo "    measured: rc=$RC [$(tr '\n' '|' <<< "$OUTPUT" | cut -c1-200)]"
    assert_eq "0" "$RC" "expected exits 0" || return 1
    assert_contains "$OUTPUT" "required (8): context7 diagram github google-workspace jira playwright serena twitter" "the required set" || return 1
    assert_contains "$OUTPUT" "optional (2): linkedin postgres" "the optional set" || return 1
    assert_contains "$OUTPUT" "excluded (1): memory" "the excluded set" || return 1
    assert_contains "$OUTPUT" "machine: fixturebox" "and the machine"
}
run_test "expected: prints required / optional / excluded for the machine" test_expected_lists_the_sets

test_real_conf_files_parse_and_wsl_excludes_memory() {
    local rc=0 out
    out=$(FLEET_MACHINE=wsl python3 -I "$RENDER" expected --repo "$REPO_ROOT" 2>&1) || rc=$?
    echo "    measured (real repo, machine wsl): rc=$rc [$(tr '\n' '|' <<< "$out" | cut -c1-200)]"
    assert_eq "0" "$rc" "the real conf files parse" || return 1
    assert_contains "$out" "excluded (1): memory" "WSL leaves memory out for good (owner decision, Q-MCP-MEMORY)" || return 1
    assert_contains "$out" "optional (2): linkedin postgres" "the fleet default makes postgres and linkedin optional"
}
run_test "real repo: setup/config/mcp-servers.conf + machines/wsl/mcp-servers.conf parse; wsl excludes memory" \
    test_real_conf_files_parse_and_wsl_excludes_memory

suite_summary
