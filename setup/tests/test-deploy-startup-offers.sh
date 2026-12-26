#!/usr/bin/env bash
# Tests for deploy_startup_offers (sync-lib/deploy-offers.sh, CFG-1596 follow-up).
# cc-startup-offers.py answers Claude Code's one-time "Teach auto mode about your environment?" offer in a config dir's
# .claude.json — but only cc-update.sh and the cswap shim called it, so a machine that had no update since the fix kept
# an open offer: the Z8 on 2026-12-26 03:5x had autoModeEnvSetup {denials: 5} and no answer, one startup away from a
# dialog nobody can answer. `sync.sh deploy` runs on every machine at every session end, so it answers it there too.
# These run the REAL deploy_startup_offers in a sandbox HOME against the REAL seeder.
source "$(dirname "$0")/test-helpers.sh"

suite_header "deploy_startup_offers (the auto-mode environment offer answered at every deploy)"

run_deploy_offers() {   # run_deploy_offers [CLAUDE_CONFIG_DIR]
    mkdir -p "$TEST_TMPDIR/home"
    (
        export HOME="$TEST_TMPDIR/home"
        [[ -n "${1:-}" ]] && export CLAUDE_CONFIG_DIR="$1" || unset CLAUDE_CONFIG_DIR
        SCRIPT_DIR="$REPO_ROOT"; GLOBAL_DIR="$REPO_ROOT/global"; PLATFORM=linux
        log_info()  { echo "[INFO] $*"; }
        log_warn()  { echo "[WARN] $*"; }
        log_error() { echo "[ERROR] $*"; }
        # shellcheck disable=SC1091
        source "$REPO_ROOT/sync-lib/common.sh"
        # shellcheck disable=SC1091
        source "$REPO_ROOT/sync-lib/deploy-offers.sh"
        deploy_startup_offers
    ) > "$TEST_TMPDIR/deploy.log" 2>&1
    echo $?
}

mkconf() {   # mkconf <dir> <json>
    mkdir -p "$1"; printf '%s\n' "$2" > "$1/.claude.json"
}
offer_of() { python3 -I -c "import json,sys; print(json.dumps(json.load(open(sys.argv[1])).get('autoModeEnvSetup'), sort_keys=True))" "$1/.claude.json"; }

test_answers_open_offer() {
    local d="$TEST_TMPDIR/home/.cc-mirror/mclaude/config"
    mkconf "$d" '{"numStartups": 9, "autoModeEnvSetup": {"denials": 5}, "keep": 1}'
    local rc; rc=$(run_deploy_offers "$d")
    echo "    measured rc=$rc, offer now $(offer_of "$d")"
    assert_eq '{"denials": 5, "dismissed": true}' "$(offer_of "$d")" "an open offer is answered with dismissed: true, the binary's own keys kept" || return 1
    assert_eq "1" "$(python3 -I -c "import json,sys; print(json.load(open(sys.argv[1]))['keep'])" "$d/.claude.json")" "every other key untouched"
}
run_test "answers an open offer in CLAUDE_CONFIG_DIR's .claude.json" test_answers_open_offer

test_default_mirror_dir() {
    local d="$TEST_TMPDIR/home/.cc-mirror/mclaude/config"
    mkconf "$d" '{"numStartups": 9}'
    local rc; rc=$(run_deploy_offers "")
    echo "    measured rc=$rc, offer now $(offer_of "$d")"
    assert_eq '{"dismissed": true}' "$(offer_of "$d")" "without CLAUDE_CONFIG_DIR the mclaude config dir is answered"
}
run_test "without CLAUDE_CONFIG_DIR: the mclaude config dir" test_default_mirror_dir

test_already_answered_untouched() {
    local d="$TEST_TMPDIR/home/cfgA"
    mkconf "$d" '{"autoModeEnvSetup": {"dismissed": true}}'
    local before; before=$(stat -c %Y "$d/.claude.json"); sleep 1
    run_deploy_offers "$d" >/dev/null
    assert_eq "$before" "$(stat -c %Y "$d/.claude.json")" "an answered file is not rewritten"
}
run_test "an already answered file is left alone" test_already_answered_untouched

test_never_fails_deploy() {
    local d="$TEST_TMPDIR/home/cfgB"; mkdir -p "$d"; printf 'not json' > "$d/.claude.json"
    local rc; rc=$(run_deploy_offers "$d")
    echo "    measured rc=$rc; log: $(tr '\n' ' ' < "$TEST_TMPDIR/deploy.log" | cut -c1-160)"
    assert_eq "0" "$rc" "an unreadable config is a warning, never a failed deploy" || return 1
    assert_file_contains "$TEST_TMPDIR/deploy.log" "WARN"
}
run_test "a bad .claude.json is a warning, deploy goes on" test_never_fails_deploy

test_no_config_nothing() {
    local rc; rc=$(run_deploy_offers "$TEST_TMPDIR/home/none")
    assert_eq "0" "$rc" "no config dir: nothing to do, exit 0" || return 1
    [[ ! -e "$TEST_TMPDIR/home/none/.claude.json" ]] || { echo "    created a .claude.json"; return 1; }
}
run_test "no .claude.json: nothing created" test_no_config_nothing

test_wired_into_deploy() {
    assert_file_contains "$REPO_ROOT/sync-lib/deploy.sh" "^    deploy_startup_offers$" || return 1
    assert_file_contains "$REPO_ROOT/sync-lib/deploy.sh" 'deploy-offers.sh'
}
run_test "deploy_startup_offers runs in sync.sh deploy" test_wired_into_deploy

suite_summary
