#!/usr/bin/env bash
# Tests for setup/scripts/cc-install-invariants.sh — the local, network-free post-condition
# check for the Claude Code install under ~/.cc-mirror/<variant>.
#
# TDD: written 2026-09-23 BEFORE the script exists. Every test is RED until the main
# session implements it. The script is specified here, not elsewhere:
#
#   cc-install-invariants.sh [--expect-version X.Y.Z] [--write-snapshot]
#     env: CC_MIRROR_DIR         (default $HOME/.cc-mirror/mclaude)
#          CC_LAUNCHER           (default $HOME/.local/bin/mclaude)
#          CC_INSTALL_SNAPSHOT   (default ${XDG_CACHE_HOME:-$HOME/.cache}/cfg-agent-fleet/cc-install.snapshot)
#          CC_SETTINGS_TEMPLATE  (default <repo>/setup/config/settings.json)
#
#   Reads ONLY the filesystem. Never calls npm, never calls cc-mirror, never touches the
#   network — the daily `npm view` gate in check 4.6 must not be able to silence this.
#   Prints one line per check, each carrying the MEASURED values:
#     OK: …            FAIL: <TAG> …          WARN: …          INFO: …
#   Tags: DOWNGRADE (installed < snapshot), RANGE (installed outside npm/package.json
#   range), VARIANT (variant.json npmVersion != installed), LAUNCHER (exec target missing),
#   UNREQUESTED (teamModeEnabled or skill set changed vs snapshot), SETTINGS (live env key
#   absent from the repo template), EXPECT (--expect-version mismatch), UNKNOWN (no
#   version determinable — LOUD, never silent). Exit 1 on any FAIL, else 0.
#   Snapshot format (key=value): version=, teamModeEnabled=, skills=<csv, sorted>.
#   With no snapshot the run is a baseline: no DOWNGRADE/UNREQUESTED can fire, and
#   --write-snapshot records the current state.
#
# Why each check exists — measured on WSL 2026-09-23 after `cc-mirror update`:
#   installed 2.1.274 → 2.1.1 (a reset to variant.json's creation-time pin), exit 0;
#   npm/package.json still declared ^2.1.274; variant.json npmVersion rewritten to 2.1.1;
#   launcher rewritten to `exec node …/cli.js`; teamModeEnabled re-asserted; orchestration
#   and task-manager skills reinstalled. Check 4.6 had already spent its daily gate at
#   10:56, so no SessionStart that day could have reported any of it.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/test-helpers.sh"
source "$SCRIPT_DIR/lib-cc-install-fixture.sh"

GUARD="$REPO_ROOT/setup/scripts/cc-install-invariants.sh"

suite_header "cc-install-invariants.sh (local CC install post-conditions)"

# ── Per-test fixture ─────────────────────────────────────────────────────────
# Sets MIRROR, LAUNCHER, SNAP, TMPL, MOCKBIN, NPM_MARKER, CCM_MARKER for the current test.
# A recording npm mock (network DOWN) and a recording cc-mirror mock sit first on PATH so
# every test also proves the guard is local: neither marker may ever appear.
fx() {
    local version="$1" range="$2" team="$3" layout="${4:-npm}"
    MIRROR="$HOME/.cc-mirror/mclaude"
    LAUNCHER="$HOME/.local/bin/mclaude"
    SNAP="$TEST_TMPDIR/cache/cfg-agent-fleet/cc-install.snapshot"
    TMPL="$TEST_TMPDIR/template/settings.json"
    MOCKBIN="$TEST_TMPDIR/mockbin"
    NPM_MARKER="$TEST_TMPDIR/npm-was-called"
    CCM_MARKER="$TEST_TMPDIR/cc-mirror-was-called"
    make_cc_mirror_fixture "$MIRROR" "$LAUNCHER" "$version" "$range" "$team" "$layout"
    make_settings_template "$TMPL"
    mock_npm "$MOCKBIN" "$NPM_MARKER"
    printf '#!/usr/bin/env bash\ntouch "%s"\nexit 0\n' "$CCM_MARKER" > "$MOCKBIN/cc-mirror"
    chmod +x "$MOCKBIN/cc-mirror"
}

guard() {
    local rc=0
    OUT=$(PATH="$MOCKBIN:$PATH" CC_MIRROR_DIR="$MIRROR" CC_LAUNCHER="$LAUNCHER" \
          CC_INSTALL_SNAPSHOT="$SNAP" CC_SETTINGS_TEMPLATE="$TMPL" \
          bash "$GUARD" "$@" 2>&1) || rc=$?
    RC=$rc
    echo "    measured rc=$RC; first FAIL line: [$(printf '%s\n' "$OUT" | grep -m1 '^FAIL:' || echo none)]"
}

# ── 1. A consistent install passes and prints what it measured ───────────────
test_consistent_install_passes() {
    fx 2.1.280 '^2.1.280' false
    guard
    assert_eq "0" "$RC" "consistent npm-layout install must exit 0" || return 1
    assert_contains "$OUT" "OK:" "must print OK lines" || return 1
    assert_contains "$OUT" "2.1.280" "must print the measured installed version"
}
run_test "consistent install: exit 0, prints measured version" test_consistent_install_passes

# ── 2. DOWNGRADE: installed below the last-known-good snapshot ────────────────
test_downgrade_vs_snapshot_fails() {
    fx 2.1.1 '^2.1.1' false
    write_cc_snapshot "$SNAP" 2.1.274 false
    guard
    assert_neq "0" "$RC" "installed 2.1.1 with snapshot 2.1.274 must FAIL" || return 1
    assert_contains "$OUT" "DOWNGRADE" "must name the failure DOWNGRADE" || return 1
    assert_contains "$OUT" "2.1.274" "must print the snapshot version" || return 1
    assert_contains "$OUT" "2.1.1" "must print the installed version"
}
run_test "DOWNGRADE: installed 2.1.1 < snapshot 2.1.274 fails, both values printed" test_downgrade_vs_snapshot_fails

# ── 3. An upgrade is not a downgrade ─────────────────────────────────────────
test_upgrade_vs_snapshot_passes() {
    fx 2.1.280 '^2.1.280' false
    write_cc_snapshot "$SNAP" 2.1.274 false
    guard
    assert_eq "0" "$RC" "2.1.274 → 2.1.280 must pass" || return 1
    assert_not_contains "$OUT" "DOWNGRADE" "an upgrade must not be reported as DOWNGRADE"
}
run_test "upgrade 2.1.274 → 2.1.280 passes" test_upgrade_vs_snapshot_passes

# ── 4. Comparison is ordinal (sort -V), not lexical ───────────────────────────
test_version_compare_is_ordinal() {
    fx 2.1.10 '^2.1.10' false
    write_cc_snapshot "$SNAP" 2.1.9 false
    guard
    assert_eq "0" "$RC" "2.1.9 → 2.1.10 is an upgrade (lexically it looks like a downgrade)" || return 1
    assert_not_contains "$OUT" "DOWNGRADE" "must compare ordinally, not as strings"
}
run_test "ordinal compare: 2.1.9 → 2.1.10 is not a downgrade" test_version_compare_is_ordinal

# ── 5. RANGE: installed outside the mirror's own declared dependency range ────
test_declared_range_violation_fails() {
    fx 2.1.1 '^2.1.274' false
    guard
    assert_neq "0" "$RC" "installed 2.1.1 vs declared ^2.1.274 must FAIL" || return 1
    assert_contains "$OUT" "RANGE" "must name the failure RANGE" || return 1
    assert_contains "$OUT" "^2.1.274" "must print the declared range"
}
run_test "RANGE: installed 2.1.1 violates npm/package.json ^2.1.274" test_declared_range_violation_fails

# ── 6. VARIANT: variant.json disagrees with the installed package ─────────────
test_variant_json_mismatch_fails() {
    fx 2.1.280 '^2.1.280' false
    fixture_set_variant_field "$MIRROR" npmVersion '"2.1.1"'
    guard
    assert_neq "0" "$RC" "variant.json npmVersion 2.1.1 vs installed 2.1.280 must FAIL" || return 1
    assert_contains "$OUT" "VARIANT" "must name the failure VARIANT"
}
run_test "VARIANT: variant.json npmVersion != installed package version" test_variant_json_mismatch_fails

# ── 7. LAUNCHER: the exec target does not exist ───────────────────────────────
test_launcher_target_missing_fails() {
    fx 2.1.280 '^2.1.280' false
    fixture_set_launcher_target "$LAUNCHER" \
        "$MIRROR/npm/node_modules/@anthropic-ai/claude-code/cli.js" node
    guard
    assert_neq "0" "$RC" "launcher exec'ing a missing cli.js must FAIL" || return 1
    assert_contains "$OUT" "LAUNCHER" "must name the failure LAUNCHER" || return 1
    assert_contains "$OUT" "cli.js" "must print the missing target"
}
run_test "LAUNCHER: exec target (cli.js) missing" test_launcher_target_missing_fails

# ── 8. UNREQUESTED: teamModeEnabled flipped since the snapshot ────────────────
test_team_mode_flip_fails() {
    fx 2.1.280 '^2.1.280' true
    write_cc_snapshot "$SNAP" 2.1.280 false
    guard
    assert_neq "0" "$RC" "teamModeEnabled false → true must FAIL" || return 1
    assert_contains "$OUT" "UNREQUESTED" "must name the failure UNREQUESTED" || return 1
    assert_contains "$OUT" "teamModeEnabled" "must say which field changed"
}
run_test "UNREQUESTED: teamModeEnabled flipped vs snapshot" test_team_mode_flip_fails

# ── 9. UNREQUESTED: skills appeared that were not there at the snapshot ───────
test_skills_added_fails() {
    fx 2.1.280 '^2.1.280' false
    write_cc_snapshot "$SNAP" 2.1.280 false "lrn,simopt"
    fixture_add_skill "$MIRROR" orchestration
    fixture_add_skill "$MIRROR" task-manager
    guard
    assert_neq "0" "$RC" "new orchestration/task-manager skills must FAIL" || return 1
    assert_contains "$OUT" "UNREQUESTED" "must name the failure UNREQUESTED" || return 1
    assert_contains "$OUT" "orchestration" "must name the added skill"
}
run_test "UNREQUESTED: orchestration + task-manager skills added vs snapshot" test_skills_added_fails

# ── 10. SETTINGS: live env key that the repo template does not declare ────────
test_settings_env_not_in_template_fails() {
    fx 2.1.280 '^2.1.280' false
    fixture_settings_env "$MIRROR" CLAUDE_CODE_TEAM_MODE 1
    guard
    assert_neq "0" "$RC" "live CLAUDE_CODE_TEAM_MODE absent from template must FAIL" || return 1
    assert_contains "$OUT" "SETTINGS" "must name the failure SETTINGS" || return 1
    assert_contains "$OUT" "CLAUDE_CODE_TEAM_MODE" "must name the leaked key"
}
run_test "SETTINGS: live env CLAUDE_CODE_TEAM_MODE not declared by template" test_settings_env_not_in_template_fails

test_settings_env_declared_by_template_passes() {
    fx 2.1.280 '^2.1.280' false
    fixture_settings_env "$MIRROR" CLAUDE_CODE_TEAM_MODE 1
    make_settings_template "$TMPL" CLAUDE_CODE_TEAM_MODE 1
    guard
    assert_eq "0" "$RC" "a key the template declares is policy, not drift" || return 1
    assert_not_contains "$OUT" "SETTINGS" "must not report a template-declared key"
}
run_test "SETTINGS: key declared by template is not drift (template is the policy)" test_settings_env_declared_by_template_passes

# ── 10a. SETTINGS: the corporate-CA keys corporate-ca.sh persists are policy (CFG-1414) ──
# corporate-ca.sh persist-settings writes NODE_EXTRA_CA_CERTS, SSL_CERT_FILE, CURL_CA_BUNDLE,
# GIT_SSL_CAINFO and REQUESTS_CA_BUNDLE into every Claude Code settings.json env behind a
# TLS-inspecting proxy; measured 2026-12-10 on a corporate WSL install: cc-update's post-check
# FAILed SETTINGS on exactly these five, so the first install could not become the baseline.
test_settings_corporate_ca_keys_are_policy() {
    fx 2.1.282 '^2.1.282' false
    local k
    for k in NODE_EXTRA_CA_CERTS SSL_CERT_FILE CURL_CA_BUNDLE GIT_SSL_CAINFO REQUESTS_CA_BUNDLE; do
        fixture_settings_env "$MIRROR" "$k" "/home/u/.certs/ca-bundle.pem"
    done
    mkdir -p "$TEST_TMPDIR/no-overlays"   # as in the public template: no machine overlay declares them
    CC_SETTINGS_OVERLAY_DIR="$TEST_TMPDIR/no-overlays" guard
    assert_eq "0" "$RC" "the five keys corporate-ca.sh writes are fleet policy" || return 1
    assert_not_contains "$OUT" "FAIL: SETTINGS" "must not report them as drift"
}
run_test "SETTINGS: the corporate-CA keys corporate-ca.sh persists are not drift (CFG-1414)" test_settings_corporate_ca_keys_are_policy

test_settings_other_key_still_fails_with_ca_keys() {
    fx 2.1.282 '^2.1.282' false
    fixture_settings_env "$MIRROR" NODE_EXTRA_CA_CERTS "/home/u/.certs/corporate-ca.pem"
    fixture_settings_env "$MIRROR" SOME_ROGUE_KEY 1
    mkdir -p "$TEST_TMPDIR/no-overlays"
    CC_SETTINGS_OVERLAY_DIR="$TEST_TMPDIR/no-overlays" guard
    assert_neq "0" "$RC" "an undeclared key next to the CA keys still FAILs" || return 1
    assert_contains "$OUT" "SOME_ROGUE_KEY" "names the rogue key" || return 1
    assert_not_contains "$(printf '%s\n' "$OUT" | grep '^FAIL: SETTINGS')" "NODE_EXTRA_CA_CERTS" "but not the CA key"
}
run_test "SETTINGS: an undeclared key next to the CA keys still FAILs (CFG-1414)" test_settings_other_key_still_fails_with_ca_keys

# ── 10b. SETTINGS: vault-injected keys are found in BOTH repo layouts (CFG-869) ──
# VAULT_MANAGE defaulted to <repo>/secrets/vault-manage.sh — the private config
# repo's layout. The public template ships setup/secrets/, so in a template clone
# the keys vault deploy injects were never read as policy and SETTINGS false-failed
# on every one of them. Prove it with a copy of the guard inside a scratch checkout.
_layout_guard() {  # _layout_guard <root> ; copies the guard to <root>/setup/scripts and runs it
    local root="$1" rc=0
    mkdir -p "$root/setup/scripts"
    cp "$GUARD" "$root/setup/scripts/cc-install-invariants.sh"
    OUT=$(PATH="$MOCKBIN:$PATH" CC_MIRROR_DIR="$MIRROR" CC_LAUNCHER="$LAUNCHER" \
          CC_INSTALL_SNAPSHOT="$SNAP" CC_SETTINGS_TEMPLATE="$TMPL" CC_VAULT_MANAGE= \
          bash "$root/setup/scripts/cc-install-invariants.sh" 2>&1) || rc=$?
    RC=$rc
    echo "    measured rc=$RC; SETTINGS FAIL count=[$(printf '%s' "$OUT" | grep -c '^FAIL: SETTINGS')]"
}
# ── CFG-1087 slice 2: the launcher location is platform-aware (lib-portable _cc_launcher_find) ──
test_cmd_launcher_is_found_and_not_parsed() {
    fx 2.1.280 '^2.1.280' false
    mkdir -p "$HOME/.cc-mirror/bin"
    mv "$LAUNCHER" "$HOME/.cc-mirror/bin/mclaude.cmd"
    LAUNCHER=""                               # no CC_LAUNCHER: the guard resolves it
    guard
    assert_not_contains "$OUT" "FAIL: LAUNCHER" "a .cmd launcher where cc-mirror puts it on Windows is not 'missing'" || return 1
    assert_contains "$OUT" "INFO: launcher is a Windows .cmd" "a .cmd has no bash exec line to parse — said, not failed" || return 1
    assert_contains "$OUT" "launcher=$HOME/.cc-mirror/bin/mclaude.cmd" "RESULT names the launcher it used" || return 1
    assert_eq "0" "$RC" "no FAIL → exit 0"
}
run_test "launcher: ~/.cc-mirror/bin/mclaude.cmd is found without CC_LAUNCHER and reported, not parsed" test_cmd_launcher_is_found_and_not_parsed

test_no_launcher_anywhere_names_platform_default() {
    fx 2.1.280 '^2.1.280' false
    rm -f "$LAUNCHER"
    LAUNCHER=""
    guard
    assert_contains "$OUT" "FAIL: LAUNCHER launcher missing at $HOME/.local/bin/mclaude" "Linux default path is the one named (unchanged behaviour)" || return 1
    assert_eq "1" "$RC"
}
run_test "launcher: none anywhere → FAIL names this platform's default path" test_no_launcher_anywhere_names_platform_default

test_vault_keys_read_from_setup_secrets_layout() {
    fx 2.1.280 '^2.1.280' false
    local root="$TEST_TMPDIR/tplclone"
    mkdir -p "$root/setup/secrets"
    printf "env['ZZ_KEY_FROM_VAULT_DEPLOY'] = 'x'\n" > "$root/setup/secrets/vault-manage.sh"
    fixture_settings_env "$MIRROR" ZZ_KEY_FROM_VAULT_DEPLOY 1
    _layout_guard "$root"
    assert_not_contains "$OUT" "FAIL: SETTINGS" "a key declared by setup/secrets/vault-manage.sh is policy in a template clone"
}
run_test "SETTINGS: vault-injected keys are read from setup/secrets/ (template layout, CFG-869)" \
    test_vault_keys_read_from_setup_secrets_layout

test_vault_keys_absent_without_any_vault_manage_still_fail() {
    # The counter-case: the same key with NO vault-manage.sh in either layout must
    # still be drift — otherwise the test above would pass for the wrong reason.
    fx 2.1.280 '^2.1.280' false
    local root="$TEST_TMPDIR/novault"
    fixture_settings_env "$MIRROR" ZZ_KEY_FROM_VAULT_DEPLOY 1
    _layout_guard "$root"
    assert_contains "$OUT" "FAIL: SETTINGS" "with no vault-manage.sh anywhere the key is undeclared and must fail"
}
run_test "SETTINGS: the same key with no vault-manage.sh in either layout still fails (CFG-869)" \
    test_vault_keys_absent_without_any_vault_manage_still_fail

# ── 10c. SETTINGS: the cc-mirror-managed env keys are policy, not drift ───────
# cc-mirror injects a fixed quiet-mode/feature env set into the live settings.json on
# every install/update. sync.sh's env merge PRESERVES them but never writes them, and the
# fleet template deliberately omits them (they are cc-mirror's, not fleet policy). The
# checker must carry them as a 4th, enumerated policy source or every update rolls back.
CC_MIRROR_MANAGED_KEYS=(
    CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC
    CLAUDE_CODE_ENABLE_GATEWAY_MODEL_DISCOVERY
    DISABLE_AUTO_MIGRATE_TO_NATIVE
    DISABLE_BUG_COMMAND
    DISABLE_ERROR_REPORTING
    DISABLE_FEEDBACK_COMMAND
    DISABLE_GROWTHBOOK
    DISABLE_INSTALLATION_CHECKS
    DISABLE_TELEMETRY
    DISABLE_UPDATES
    DISABLE_UPGRADE_COMMAND
    ENABLE_CLAUDEAI_MCP_SERVERS
    ENABLE_TOOL_SEARCH
)

test_cc_mirror_managed_env_keys_pass() {
    fx 2.1.280 '^2.1.280' false
    fixture_settings_env_keys "$MIRROR" "${CC_MIRROR_MANAGED_KEYS[@]}"
    guard
    echo "    measured: injected ${#CC_MIRROR_MANAGED_KEYS[@]} cc-mirror keys; SETTINGS FAIL present=[$(printf '%s' "$OUT" | grep -c '^FAIL: SETTINGS')]"
    assert_eq "0" "$RC" "the cc-mirror-managed env key set must PASS (not drift)" || return 1
    assert_not_contains "$OUT" "FAIL: SETTINGS" "cc-mirror-managed keys must not trip SETTINGS"
}
run_test "SETTINGS: the 13 cc-mirror-managed env keys are policy, not drift" test_cc_mirror_managed_env_keys_pass

# ── 10c2. SETTINGS: CLAUDE_CODE_DISABLE_AUTO_MEMORY is FLEET policy (CFG-201) ──
# It used to sit in the cc-mirror-managed allowlist; since CFG-201 the fleet template sets it
# (owner decision: nothing may rely on auto-memory). Its only policy source is the template.
test_auto_memory_key_is_template_policy() {
    fx 2.1.280 '^2.1.280' false
    make_settings_template "$TMPL" CLAUDE_CODE_DISABLE_AUTO_MEMORY 1
    fixture_settings_env "$MIRROR" CLAUDE_CODE_DISABLE_AUTO_MEMORY 1
    guard
    assert_not_contains "$OUT" "FAIL: SETTINGS" "the key set by the template must pass as policy"
}
run_test "SETTINGS: CLAUDE_CODE_DISABLE_AUTO_MEMORY passes when the template sets it (CFG-201)" test_auto_memory_key_is_template_policy

test_auto_memory_key_not_exempt_without_template() {
    fx 2.1.280 '^2.1.280' false
    fixture_settings_env "$MIRROR" CLAUDE_CODE_DISABLE_AUTO_MEMORY 1
    guard
    assert_contains "$OUT" "CLAUDE_CODE_DISABLE_AUTO_MEMORY" "without the template the key is no longer cc-mirror-exempt and must be named"
}
run_test "SETTINGS: CLAUDE_CODE_DISABLE_AUTO_MEMORY is no longer cc-mirror-exempt (CFG-201)" test_auto_memory_key_not_exempt_without_template

# ── 10c3. SETTINGS: CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL is FLEET policy (CFG-1542 S5b) ──
# It too sat in the cc-mirror-managed allowlist; since 2026-12-16 (MG Q-1542-13 "Block it") the fleet template sets it,
# because cc-mirror's copy reaches only cc-mirror installs and the official-marketplace clone must stay closed on every
# machine. Its only policy source is the template.
test_marketplace_key_is_template_policy() {
    fx 2.1.280 '^2.1.280' false
    make_settings_template "$TMPL" CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL 1
    fixture_settings_env "$MIRROR" CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL 1
    guard
    assert_not_contains "$OUT" "FAIL: SETTINGS" "the key set by the template must pass as policy"
}
run_test "SETTINGS: CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL passes when the template sets it (CFG-1542)" test_marketplace_key_is_template_policy

test_marketplace_key_not_exempt_without_template() {
    fx 2.1.280 '^2.1.280' false
    fixture_settings_env "$MIRROR" CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL 1
    guard
    assert_contains "$OUT" "CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL" "without the template the key is no longer cc-mirror-exempt and must be named"
}
run_test "SETTINGS: CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL is no longer cc-mirror-exempt (CFG-1542)" test_marketplace_key_not_exempt_without_template

# ── 10d. SETTINGS: the allowlist stays a tripwire — an UNKNOWN key still fails ─
test_cc_mirror_allowlist_still_a_tripwire() {
    fx 2.1.280 '^2.1.280' false
    fixture_settings_env_keys "$MIRROR" "${CC_MIRROR_MANAGED_KEYS[@]}"
    fixture_settings_env "$MIRROR" TOTALLY_UNEXPECTED_KEY 1
    guard
    echo "    measured: cc-mirror set + 1 unknown key; SETTINGS FAIL count=[$(printf '%s' "$OUT" | grep -c '^FAIL: SETTINGS')]"
    assert_neq "0" "$RC" "an unknown key alongside the allowlist must still FAIL" || return 1
    assert_contains "$OUT" "SETTINGS" "must still name SETTINGS" || return 1
    assert_contains "$OUT" "TOTALLY_UNEXPECTED_KEY" "must name the unknown key, not the allowlisted ones" || return 1
    assert_not_contains "$OUT" "DISABLE_TELEMETRY" "must NOT list an allowlisted cc-mirror key as leaked"
}
run_test "SETTINGS: cc-mirror allowlist is precise — a new unknown key still fails" test_cc_mirror_allowlist_still_a_tripwire

# ── 10e. SETTINGS: a leaked credential is NOT allowlisted and still fails ──────
# GITHUB_PERSONAL_ACCESS_TOKEN belongs in .mcp.json (vault deploy_mcp_tokens), never in
# settings.json. Its presence in the live env is a credential outside vault/sync control —
# exactly what §5 exists to catch. The fix must NOT allowlist it; the tripwire must fire.
test_github_pat_in_settings_still_fails() {
    fx 2.1.280 '^2.1.280' false
    fixture_settings_env_keys "$MIRROR" "${CC_MIRROR_MANAGED_KEYS[@]}"
    fixture_settings_env "$MIRROR" GITHUB_PERSONAL_ACCESS_TOKEN 1
    guard
    echo "    measured: cc-mirror set + GitHub PAT; SETTINGS FAIL count=[$(printf '%s' "$OUT" | grep -c '^FAIL: SETTINGS')]"
    assert_neq "0" "$RC" "a GitHub PAT in settings.json env must still FAIL — it is a leaked credential" || return 1
    assert_contains "$OUT" "SETTINGS" "must name SETTINGS" || return 1
    assert_contains "$OUT" "GITHUB_PERSONAL_ACCESS_TOKEN" "must name the leaked credential key"
}
run_test "SETTINGS: GITHUB_PERSONAL_ACCESS_TOKEN is a leak, not allowlisted — still fails" test_github_pat_in_settings_still_fails

# ── 11. EXPECT: caller states the version it just installed ───────────────────
test_expect_version_mismatch_fails() {
    fx 2.1.1 '^2.1.1' false
    guard --expect-version 2.1.280
    assert_neq "0" "$RC" "installed 2.1.1 vs --expect-version 2.1.280 must FAIL" || return 1
    assert_contains "$OUT" "EXPECT" "must name the failure EXPECT" || return 1
    assert_contains "$OUT" "2.1.280" "must print the expected version"
}
run_test "EXPECT: --expect-version 2.1.280 vs installed 2.1.1" test_expect_version_mismatch_fails

# ── 12. Baseline + snapshot round trip ───────────────────────────────────────
test_baseline_writes_snapshot_and_round_trips() {
    fx 2.1.280 '^2.1.280' false
    guard --write-snapshot
    assert_eq "0" "$RC" "first run with no snapshot is a baseline and must pass" || return 1
    assert_not_contains "$OUT" "DOWNGRADE" "no snapshot → nothing to be below" || return 1
    assert_file_exists "$SNAP" "--write-snapshot must create the snapshot" || return 1
    assert_file_contains "$SNAP" "^version=2.1.280$" "snapshot records version=" || return 1
    assert_file_contains "$SNAP" "^teamModeEnabled=false$" "snapshot records teamModeEnabled=" || return 1
    guard
    assert_eq "0" "$RC" "second run against its own snapshot must pass"
}
run_test "baseline: --write-snapshot records version + teamModeEnabled, round-trips clean" test_baseline_writes_snapshot_and_round_trips

# ── 13. Native layout (Deck/NUC/office): no npm/, version from the binary ─────
test_native_layout_passes_without_range_check() {
    fx 2.1.240 '' false native
    guard
    assert_eq "0" "$RC" "native layout with consistent state must pass" || return 1
    assert_not_contains "$OUT" "RANGE" "no npm/package.json → no RANGE failure" || return 1
    assert_contains "$OUT" "2.1.240" "must print the version read from the binary"
}
run_test "native layout: passes, version from native/claude --version, no RANGE" test_native_layout_passes_without_range_check

# ── 14. UNKNOWN is loud ──────────────────────────────────────────────────────
test_unknown_version_is_loud() {
    fx 2.1.280 '^2.1.280' false
    rm -rf "$MIRROR/npm" "$MIRROR/native"
    fixture_set_variant_field "$MIRROR" npmVersion '"latest"'
    fixture_set_variant_field "$MIRROR" claudeOrig '"npm:@anthropic-ai/claude-code@latest"'
    fixture_set_variant_field "$MIRROR" binaryPath '"/nonexistent/claude"'
    guard
    assert_neq "0" "$RC" "no determinable version must FAIL, never pass silently" || return 1
    assert_contains "$OUT" "UNKNOWN" "must say UNKNOWN"
}
run_test "UNKNOWN: no version anywhere → loud FAIL, not silence" test_unknown_version_is_loud

# ── 15/16. Local only: never npm, never cc-mirror ────────────────────────────
test_never_calls_npm() {
    fx 2.1.1 '^2.1.274' false
    write_cc_snapshot "$SNAP" 2.1.274 false
    guard
    assert_file_not_exists "$NPM_MARKER" "the guard must not invoke npm (no network, no daily gate)"
}
run_test "local only: npm is never invoked" test_never_calls_npm

test_never_calls_cc_mirror() {
    fx 2.1.1 '^2.1.274' true
    guard --write-snapshot
    assert_file_not_exists "$CCM_MARKER" "the guard must never invoke cc-mirror"
}
run_test "local only: cc-mirror is never invoked" test_never_calls_cc_mirror

suite_summary
