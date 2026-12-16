#!/usr/bin/env bash
# test-check-cc-configdir-claudemd.sh — SessionStart check 24c (global/hooks/checks/24c-cc-configdir-claudemd.sh,
# CFG-1545): with CLAUDE_CONFIG_DIR set, Claude Code >= 2.1.347 reads $CLAUDE_CONFIG_DIR/CLAUDE.md and no longer
# ~/.claude/CLAUDE.md or ~/.claude/rules. The check runs `cc-configdir-claudemd.sh check` with the installed version
# (read as cc-install-invariants.sh reads it) and puts MISSING into WARNINGS with the fix command; it stays quiet
# when the file imports the global, below 2.1.347, and when the config dir IS ~/.claude (the office).
#
# Harness: the real config-check.sh with all modules, patched via test-check-helpers.sh (as test-check-cc-install.sh).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/test-helpers.sh"
source "$SCRIPT_DIR/test-check-helpers.sh"
source "$SCRIPT_DIR/lib-cc-install-fixture.sh"

suite_header "SessionStart check 24c: config-dir CLAUDE.md import (CFG-1545)"

# fx <installed version> — config repo, mock home, cc-mirror fixture at that version; sets the globals run_check uses
fx() {
    local version="$1"
    CONFIG_REPO_DIR="$TEST_TMPDIR/config-repo"
    MOCK_HOME="$TEST_TMPDIR/home"
    PROJECT_DIR="$TEST_TMPDIR/project"
    MIRROR="$MOCK_HOME/.cc-mirror/mclaude"
    CFG="$MIRROR/config"
    LAUNCHER="$MOCK_HOME/.local/bin/mclaude"
    MOCKBIN="$TEST_TMPDIR/mockbin"
    mkdir -p "$MOCK_HOME/.claude" "$PROJECT_DIR" "$CONFIG_REPO_DIR/global/hooks"
    create_mock_config_repo "$CONFIG_REPO_DIR"
    cp "$REPO_ROOT/global/hooks/lib-portable.sh" "$TEST_TMPDIR/"
    cp "$REPO_ROOT/global/hooks/lib-portable.sh" "$CONFIG_REPO_DIR/global/hooks/"
    cp "$REPO_ROOT/setup/scripts/sched-lib.sh" "$CONFIG_REPO_DIR/setup/scripts/"
    [[ -f "$REPO_ROOT/setup/scripts/cc-configdir-claudemd.sh" ]] \
        && cp "$REPO_ROOT/setup/scripts/cc-configdir-claudemd.sh" "$CONFIG_REPO_DIR/setup/scripts/"
    touch "$CONFIG_REPO_DIR/CLAUDE.md"
    ln -sf "$CONFIG_REPO_DIR/CLAUDE.md" "$MOCK_HOME/.claude/CLAUDE.md"
    make_cc_mirror_fixture "$MIRROR" "$LAUNCHER" "$version" "^$version" false
    make_settings_template "$CONFIG_REPO_DIR/setup/config/settings.json"
    mock_npm "$MOCKBIN" "$TEST_TMPDIR/npm-was-called" "$version"   # check 4.6 stays silent and off the network
}

run_check() {
    local patched
    patched=$(create_patched_script "$CONFIG_REPO_DIR" "$MOCK_HOME" "$PROJECT_DIR")
    CTX=$(extract_additional_context "$(PATH="$MOCKBIN:$PATH" SCHED_MARKER_DIR="$TEST_TMPDIR/sched" \
          CC_INSTALL_SNAPSHOT="$TEST_TMPDIR/cache/cfg-agent-fleet/cc-install.snapshot" CC_LAUNCHER="$LAUNCHER" \
          XDG_CACHE_HOME="$TEST_TMPDIR/cache" run_hook "$patched")")
    echo "    measured context slice: [$(printf '%s' "$CTX" | grep -o -E 'CC_CONFIGDIR_CLAUDEMD[^|]{0,200}' | head -1 || echo none)]"
}

test_missing_on_348_reaches_additional_context() {
    fx 2.1.348
    run_check
    assert_contains "$CTX" "CC_CONFIGDIR_CLAUDEMD" "the check names itself" || return 1
    assert_contains "$CTX" "MISSING" "the measured state" || return 1
    assert_contains "$CTX" "afx cc-configdir-claudemd ensure $CFG 2.1.348" "the fix with its arguments" || return 1
    assert_contains "$CTX" "WARNING" "must go through WARNINGS so the session acts on it"
}
run_test "2.1.348 without the import file → WARNING with the fix named" test_missing_on_348_reaches_additional_context

test_present_on_348_is_quiet() {
    fx 2.1.348
    printf '@~/.claude/CLAUDE.md\n' > "$CFG/CLAUDE.md"
    run_check
    assert_not_contains "$CTX" "CC_CONFIGDIR_CLAUDEMD" "an import file that is in place is not reported"
}
run_test "2.1.348 with the import file → quiet" test_present_on_348_is_quiet

test_below_347_is_quiet() {
    fx 2.1.280
    run_check
    assert_not_contains "$CTX" "CC_CONFIGDIR_CLAUDEMD" "below 2.1.347 nothing is needed (and nothing may be written)"
}
run_test "2.1.280 without the file → quiet (not needed)" test_below_347_is_quiet

test_config_dir_is_the_global_dir_is_quiet() {   # the office: the config dir is a symlink to ~/.claude
    fx 2.1.348
    rm -rf "$CFG"; ln -s "$MOCK_HOME/.claude" "$CFG"
    run_check
    assert_not_contains "$CTX" "CC_CONFIGDIR_CLAUDEMD" "a config dir that IS ~/.claude needs no import"
}
run_test "config dir symlinked to ~/.claude (office) → quiet" test_config_dir_is_the_global_dir_is_quiet

test_check_never_writes_the_file() {
    fx 2.1.348
    run_check
    assert_file_not_exists "$CFG/CLAUDE.md" "a SessionStart check reports; only ensure (cc-update.sh / afx) writes"
}
run_test "the check never writes the import file itself" test_check_never_writes_the_file

suite_summary
