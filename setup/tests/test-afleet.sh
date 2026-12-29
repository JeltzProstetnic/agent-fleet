#!/usr/bin/env bash
# Tests for setup/scripts/afleet.sh — unified agent fleet launcher
source "$(dirname "$0")/test-helpers.sh"

SCRIPT="$REPO_ROOT/setup/scripts/afleet.sh"

suite_header "afleet.sh (agent fleet launcher)"

# ── Helpers ──────────────────────────────────────────────────────────────────

create_mock_registry() {
    local dir="$1"
    cat > "$dir/registry.md" << 'EOF'
# Project Registry

## Projects

| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |
|---------|----------|--------|------|--------------|----------|------|-------|-------|
| project-alpha | P1 | — | `~/project-alpha` | `testuser/project-alpha` | dev-main, dev-office | research | active | |
| my-config | P1 | — | `~/my-config` | `testuser/my-config` | dev-main, dev-portable | meta | active | |
| project-beta | P1 | — | `~/project-beta` | `testuser/project-beta` | dev-main | marketing | active | |
| project-gamma | P2 | — | `~/project-gamma` | `testuser/project-gamma` | dev-main, dev-server | code | active | |
| infrastructure | P2 | my-config | `~/infrastructure` | `testuser/infrastructure` | dev-main | infra | active | |
EOF
}

create_mock_dashboard_cache() {
    local dir="$1"
    mkdir -p "$dir/cross-project"
    cat > "$dir/cross-project/dashboard-cache.md" << 'EOF'
# Dashboard Cache

Last refreshed: 2026-03-09 12:00 UTC on dev-main

| Project | Priority | Parent | Path | Type | Tasks | Size | Deadline | P1Names | LastDone |
|---------|----------|--------|------|------|-------|------|----------|---------|----------|
| project-alpha | P1 | — | ~/project-alpha | research (p) | 21 open | 444M | Mar 27 | ALF-16 Fellowship | Submitted paper |
| my-config | P1 | — | ~/my-config | meta/config | 51 open | 153M |  |  | Hook expansion |
| project-beta | P1 | — | ~/project-beta | engagement | 18 open | 1.9M |  | Day 10 | Email audit |
| project-gamma | P2 | — | ~/project-gamma | code | — | — |  |  | Gallery v2 |
| project-delta | P2 | — | ~/project-delta | tooling | 15 open | 11G |  |  |  |
| infrastructure | P2 | my-config | ~/infrastructure | infra | 9 open | 27M |  |  |  |
| project-epsilon | P2 | project-alpha | ~/project-epsilon | code | — | — |  |  |  |
| agent-fleet | P3 | my-config | ~/agent-fleet | template | ~50 drift | 7.2M |  |  |  |
| project-zeta | P1 | project-delta | ~/project-delta/project-zeta | code | 10 open | 995M |  | ZET-7 deploy |  |
| project-eta | P3 | — | ~/project-eta | code | — | — |  |  |  |
| project-theta | P4 | — | ~/project-theta | media | — | — |  |  |  |
| project-iota | P5 | — | ~/project-iota | code | — | — |  |  |  |
EOF
}

create_full_mock_env() {
    local dir="$TEST_TMPDIR/env"
    local home="$TEST_TMPDIR/home"
    mkdir -p "$dir/cross-project" "$home/.local/bin" "$home/.claude"
    create_mock_registry "$dir"
    create_mock_dashboard_cache "$dir"
    # Create a fake mclaude
    cat > "$home/.local/bin/mclaude" << 'MOCK'
#!/usr/bin/env bash
echo "MOCK_MCLAUDE_CALLED dir=$(pwd)"
MOCK
    chmod +x "$home/.local/bin/mclaude"
    echo "$dir"
}

create_mock_env() {
    local dir="$TEST_TMPDIR/env"
    local home="$TEST_TMPDIR/home"
    mkdir -p "$dir" "$home"
    create_mock_registry "$dir"
    # Create a fake mclaude
    mkdir -p "$home/.local/bin"
    cat > "$home/.local/bin/mclaude" << 'MOCK'
#!/usr/bin/env bash
echo "MOCK_MCLAUDE_CALLED dir=$(pwd)"
MOCK
    chmod +x "$home/.local/bin/mclaude"
    echo "$dir"
}

# ── 1. Basic CLI ─────────────────────────────────────────────────────────────

test_help_flag() {
    local output
    output=$(bash "$SCRIPT" --help 2>&1)
    assert_contains "$output" "Usage" "should show usage info"
    assert_contains "$output" "afleet" "should mention afleet"
}
run_test "help flag shows usage" test_help_flag

test_list_flag() {
    local env_dir
    env_dir=$(create_mock_env)
    local output
    output=$(CONFIG_REPO="$env_dir" bash "$SCRIPT" --list 2>&1)
    assert_contains "$output" "project-alpha" "should list project-alpha"
    assert_contains "$output" "my-config" "should list my-config"
    assert_contains "$output" "project-beta" "should list project-beta"
}
run_test "list flag shows all projects" test_list_flag

# ── 2. Project detection from CWD ───────────────────────────────────────────

test_detect_project_from_claude_dir() {
    local env_dir
    env_dir=$(create_mock_env)
    local project_dir="$TEST_TMPDIR/home/myproject"
    mkdir -p "$project_dir/.claude"
    touch "$project_dir/CLAUDE.md"

    local output
    output=$(CONFIG_REPO="$env_dir" AFLEET_DRY_RUN=1 bash "$SCRIPT" --cwd "$project_dir" 2>&1)
    assert_contains "$output" "myproject" "should detect project from .claude/ dir + CLAUDE.md"
}
run_test "detects project from .claude/ directory in CWD" test_detect_project_from_claude_dir

test_detect_project_by_registry_name() {
    local env_dir
    env_dir=$(create_mock_env)
    local home="$TEST_TMPDIR/home"
    mkdir -p "$home/project-alpha"

    local output
    output=$(CONFIG_REPO="$env_dir" HOME="$home" AFLEET_DRY_RUN=1 bash "$SCRIPT" project-alpha 2>&1)
    assert_contains "$output" "project-alpha" "should find project by registry name"
}
run_test "finds project by name from registry" test_detect_project_by_registry_name

test_unknown_project_name_errors() {
    local env_dir
    env_dir=$(create_mock_env)

    local output
    local rc=0
    output=$(CONFIG_REPO="$env_dir" bash "$SCRIPT" nonexistent 2>&1) || rc=$?
    assert_contains "$output" "not found" "should report project not found"
    assert_neq "0" "$rc" "should exit non-zero"
}
run_test "unknown project name exits with error" test_unknown_project_name_errors

# ── 3. Pre-launch git sync ──────────────────────────────────────────────────

test_git_sync_check_runs() {
    local env_dir
    env_dir=$(create_mock_env)
    local home="$TEST_TMPDIR/home"
    mkdir -p "$home/my-config/.git"
    # Create mock git-sync-check.sh that writes a marker file (stdout is redirected)
    mkdir -p "$env_dir/setup/scripts"
    local marker="$TEST_TMPDIR/sync_called"
    cat > "$env_dir/setup/scripts/git-sync-check.sh" << MOCK
#!/usr/bin/env bash
echo "SYNC_CHECK_CALLED path=\$2" >> "$marker"
MOCK
    chmod +x "$env_dir/setup/scripts/git-sync-check.sh"

    CONFIG_REPO="$env_dir" HOME="$home" AFLEET_DRY_RUN=1 bash "$SCRIPT" my-config >/dev/null 2>&1 || true
    assert_file_exists "$marker" "should call git-sync-check before launch"
    assert_file_contains "$marker" "SYNC_CHECK_CALLED" "marker should contain sync call record"
}
run_test "runs git-sync-check before launching mclaude" test_git_sync_check_runs

# ── 4. Base project fallback ────────────────────────────────────────────────

test_bare_afleet_opens_base_project() {
    local env_dir
    env_dir=$(create_mock_env)
    local home="$TEST_TMPDIR/home"
    mkdir -p "$home/agent-fleet"

    local output
    output=$(CONFIG_REPO="$env_dir" HOME="$home" AFLEET_DRY_RUN=1 bash "$SCRIPT" --cwd "/tmp" 2>&1)
    assert_contains "$output" "agent-fleet" "should fall back to base project"
}
run_test "bare afleet with no project in CWD falls back to base project" test_bare_afleet_opens_base_project

test_base_project_error_when_no_fleet_dir() {
    local env_dir
    env_dir=$(create_mock_env)
    local home="$TEST_TMPDIR/home"
    # No agent-fleet directory at all

    local rc=0
    output=$(CONFIG_REPO="$env_dir" HOME="$home" AFLEET_DRY_RUN=1 bash "$SCRIPT" --cwd "/tmp" 2>&1) || rc=$?
    assert_eq "1" "$rc" "should exit 1 when no base project found"
}
run_test "bare afleet errors when no base project directory exists" test_base_project_error_when_no_fleet_dir

# ── 5. Picker mode (replaces dashboard marker) ────────────────────────────

test_dash_flag_is_picker_alias() {
    local env_dir
    env_dir=$(create_mock_env)
    local home="$TEST_TMPDIR/home"
    mkdir -p "$home/my-config" "$home/.claude"
    mkdir -p "$env_dir/cross-project"
    create_mock_dashboard_cache "$env_dir"

    # --dash is now an alias for --pick — should not create old marker file
    CONFIG_REPO="$env_dir" HOME="$home" AFLEET_DRY_RUN=1 bash "$SCRIPT" --dash < /dev/null 2>&1 || true
    assert_file_not_exists "$home/.claude/.afleet-show-dash" \
        "should NOT write old dashboard marker — picker replaces it"
}
run_test "dash flag is picker alias (no old marker)" test_dash_flag_is_picker_alias

# ── 6. Fallback triggers picker ───────────────────────────────────────────

test_explicit_project_no_picker() {
    local env_dir
    env_dir=$(create_mock_env)
    local home="$TEST_TMPDIR/home"
    mkdir -p "$home/project-alpha" "$home/.claude"

    local output
    output=$(CONFIG_REPO="$env_dir" HOME="$home" AFLEET_DRY_RUN=1 bash "$SCRIPT" project-alpha 2>&1)
    assert_not_contains "$output" "P1 CRITICAL" "explicit project should not show picker"
}
run_test "explicit project arg does not show picker" test_explicit_project_no_picker

test_cwd_detected_project_no_picker() {
    local env_dir
    env_dir=$(create_mock_env)
    local home="$TEST_TMPDIR/home"
    local project_dir="$home/myproject"
    mkdir -p "$project_dir/.claude" "$home/.claude"
    touch "$project_dir/CLAUDE.md"

    local output
    output=$(CONFIG_REPO="$env_dir" HOME="$home" AFLEET_DRY_RUN=1 bash "$SCRIPT" --cwd "$project_dir" 2>&1)
    assert_not_contains "$output" "P1 CRITICAL" "CWD project should not show picker"
}
run_test "CWD-detected project does not show picker" test_cwd_detected_project_no_picker

# ── 7. Dashboard cache parsing ─────────────────────────────────────────────

test_parse_dashboard_cache() {
    local env_dir
    env_dir=$(create_full_mock_env)

    # Source afleet.sh functions
    AFLEET_SOURCE_ONLY=1 CONFIG_REPO="$env_dir" source "$SCRIPT"

    local output
    output=$(parse_dashboard_cache)

    assert_contains "$output" "project-alpha|P1|—" "should parse project-alpha as P1"
    assert_contains "$output" "project-zeta|P1|project-delta" "should parse project-zeta as P1 with parent project-delta"
    assert_contains "$output" "infrastructure|P2|my-config" "should parse infrastructure with parent"
    assert_contains "$output" "project-theta|P4|—" "should parse P4 project"
}
run_test "parse_dashboard_cache extracts project data" test_parse_dashboard_cache

test_build_display_list_tier_grouping() {
    local env_dir
    env_dir=$(create_full_mock_env)

    AFLEET_SOURCE_ONLY=1 CONFIG_REPO="$env_dir" source "$SCRIPT"

    local cache_data
    cache_data=$(parse_dashboard_cache)

    # build_display_list outputs: label|name|type|tasks|size|priority|is_child|parent|path
    local output
    output=$(echo "$cache_data" | build_display_list)

    # Parents get numbers
    assert_contains "$output" "1|project-alpha|" "project-alpha should get number 1"
    assert_contains "$output" "2|my-config|" "cfg should get number 2"
    assert_contains "$output" "3|project-beta|" "project-beta should get number 3"

    # project-zeta is P1 child of P2 project-delta — stays nested under its parent
    local zeta_row
    zeta_row=$(echo "$output" | awk -F'|' '$2 == "project-zeta" {print $1 "|" $7 "|" $8}')
    assert_contains "$zeta_row" "|1|project-delta" "project-zeta should be nested under project-delta"
    assert_not_contains "$zeta_row" "4|" "project-zeta should not be promoted to number 4"

    # Children of P1 parents get letters
    assert_contains "$output" "a|project-epsilon|" "project-epsilon should get letter a"
}
run_test "build_display_list assigns numbers to parents and letters to children" test_build_display_list_tier_grouping

test_build_display_list_p4p5_excluded_by_default() {
    local env_dir
    env_dir=$(create_full_mock_env)

    AFLEET_SOURCE_ONLY=1 CONFIG_REPO="$env_dir" source "$SCRIPT"

    local cache_data
    cache_data=$(parse_dashboard_cache)

    local output
    output=$(echo "$cache_data" | build_display_list)

    assert_not_contains "$output" "project-theta" "P4 should not appear by default"
    assert_not_contains "$output" "project-iota" "P5 should not appear by default"
}
run_test "build_display_list excludes P4-P5 by default" test_build_display_list_p4p5_excluded_by_default

test_build_display_list_show_all() {
    local env_dir
    env_dir=$(create_full_mock_env)

    AFLEET_SOURCE_ONLY=1 CONFIG_REPO="$env_dir" source "$SCRIPT"

    local cache_data
    cache_data=$(parse_dashboard_cache)

    local output
    output=$(echo "$cache_data" | PICKER_SHOW_ALL=1 build_display_list)

    assert_contains "$output" "project-theta" "P4 should appear with show_all"
    assert_contains "$output" "project-iota" "P5 should appear with show_all"
}
run_test "build_display_list includes P4-P5 with PICKER_SHOW_ALL" test_build_display_list_show_all

test_render_picker_has_box_drawing() {
    local env_dir
    env_dir=$(create_full_mock_env)

    AFLEET_SOURCE_ONLY=1 CONFIG_REPO="$env_dir" source "$SCRIPT"

    local cache_data
    cache_data=$(parse_dashboard_cache)
    local display_list
    display_list=$(echo "$cache_data" | build_display_list)

    local output
    output=$(echo "$display_list" | COLUMNS=100 render_picker 2>/dev/null)

    assert_contains "$output" "P1 CRITICAL" "should have P1 tier header"
    assert_contains "$output" "P2 ACTIVE" "should have P2 tier header"
    assert_contains "$output" "project-alpha" "should show project-alpha"
    assert_contains "$output" "my-config" "should show my-config"
    # Box drawing chars
    assert_contains "$output" "┌" "should have box-drawing top-left"
    assert_contains "$output" "└" "should have box-drawing bottom-left"
    assert_contains "$output" "│" "should have box-drawing vertical"
}
run_test "render_picker produces box-drawing output with tier headers" test_render_picker_has_box_drawing

test_render_picker_child_indentation() {
    local env_dir
    env_dir=$(create_full_mock_env)

    AFLEET_SOURCE_ONLY=1 CONFIG_REPO="$env_dir" source "$SCRIPT"

    local cache_data
    cache_data=$(parse_dashboard_cache)
    local display_list
    display_list=$(echo "$cache_data" | build_display_list)

    local output
    output=$(echo "$display_list" | COLUMNS=100 render_picker 2>/dev/null)

    # Children should have tree chars
    assert_contains "$output" "├─" "should have tree branch chars for children"
    assert_contains "$output" "└─" "should have tree end chars for last child"
}
run_test "render_picker shows tree characters for children" test_render_picker_child_indentation

test_resolve_selection_number() {
    local env_dir
    env_dir=$(create_full_mock_env)
    local home="$TEST_TMPDIR/home"

    AFLEET_SOURCE_ONLY=1 CONFIG_REPO="$env_dir" HOME="$home" source "$SCRIPT"

    local cache_data
    cache_data=$(parse_dashboard_cache)
    local display_list
    display_list=$(echo "$cache_data" | build_display_list)

    local result
    result=$(echo "$display_list" | resolve_selection "1")
    assert_contains "$result" "project-alpha" "selection 1 should resolve to project-alpha"

    result=$(echo "$display_list" | resolve_selection "2")
    assert_contains "$result" "my-config" "selection 2 should resolve to my-config"
}
run_test "resolve_selection maps numbers to parent projects" test_resolve_selection_number

test_resolve_selection_letter() {
    local env_dir
    env_dir=$(create_full_mock_env)
    local home="$TEST_TMPDIR/home"

    AFLEET_SOURCE_ONLY=1 CONFIG_REPO="$env_dir" HOME="$home" source "$SCRIPT"

    local cache_data
    cache_data=$(parse_dashboard_cache)
    local display_list
    display_list=$(echo "$cache_data" | build_display_list)

    local result
    result=$(echo "$display_list" | resolve_selection "a")
    assert_contains "$result" "project-epsilon" "selection 'a' should resolve to first child"
}
run_test "resolve_selection maps letters to child projects" test_resolve_selection_letter

test_resolve_selection_invalid() {
    local env_dir
    env_dir=$(create_full_mock_env)
    local home="$TEST_TMPDIR/home"

    AFLEET_SOURCE_ONLY=1 CONFIG_REPO="$env_dir" HOME="$home" source "$SCRIPT"

    local cache_data
    cache_data=$(parse_dashboard_cache)
    local display_list
    display_list=$(echo "$cache_data" | build_display_list)

    local result
    result=$(echo "$display_list" | resolve_selection "99" || echo "EMPTY")
    assert_eq "EMPTY" "$result" "invalid selection should return empty"
}
run_test "resolve_selection returns empty for invalid input" test_resolve_selection_invalid

test_promoted_child_has_parent_suffix() {
    local env_dir
    env_dir=$(create_full_mock_env)

    AFLEET_SOURCE_ONLY=1 CONFIG_REPO="$env_dir" source "$SCRIPT"

    local cache_data
    cache_data=$(parse_dashboard_cache)
    local display_list
    display_list=$(echo "$cache_data" | build_display_list)

    local output
    output=$(echo "$display_list" | COLUMNS=100 render_picker 2>/dev/null)

    # project-zeta (P1) is nested under project-delta (P2): its row must follow the parent's row
    local delta_line zeta_line
    delta_line=$(echo "$output" | grep -n "project-delta" | head -1 | cut -d: -f1)
    zeta_line=$(echo "$output" | grep -n "project-zeta" | head -1 | cut -d: -f1)
    assert_eq "1" "$(( zeta_line > delta_line ))" "nested child project-zeta (line $zeta_line) should render below parent project-delta (line $delta_line)"
}
run_test "a child that outranks its parent renders below the parent" test_promoted_child_has_parent_suffix

# ── --account (CFG-917: this terminal on another claude-swap account) ─────────

test_account_dry_run() {
    local env_dir; env_dir=$(create_mock_env)
    local home="$TEST_TMPDIR/home"; mkdir -p "$home/project-alpha"
    local output
    output=$(CONFIG_REPO="$env_dir" HOME="$home" AFLEET_DRY_RUN=1 bash "$SCRIPT" --account max --continue project-alpha 2>&1)
    assert_contains "$output" "as account max (continuing)" "dry run should name the account session"
}
run_test "--account <alias> --continue reaches launch as an account session" test_account_dry_run

test_account_requires_value() {
    local env_dir; env_dir=$(create_mock_env)
    local rc=0; CONFIG_REPO="$env_dir" AFLEET_DRY_RUN=1 bash "$SCRIPT" --account >/dev/null 2>&1 || rc=$?
    assert_eq "1" "$rc" "--account without a value must fail"
}
run_test "--account without an alias fails" test_account_requires_value

test_continue_requires_account() {
    local env_dir; env_dir=$(create_mock_env)
    local home="$TEST_TMPDIR/home"; mkdir -p "$home/project-alpha"
    local output rc=0
    output=$(CONFIG_REPO="$env_dir" HOME="$home" AFLEET_DRY_RUN=1 bash "$SCRIPT" --continue project-alpha 2>&1) || rc=$?
    assert_eq "1" "$rc" "--continue alone is not supported"
    assert_contains "$output" "--account"
}
run_test "--continue without --account fails and says why" test_continue_requires_account

test_hotswap_dry_run() {
    local env_dir; env_dir=$(create_mock_env)
    local home="$TEST_TMPDIR/home"; mkdir -p "$home/project-alpha"
    local output
    output=$(CONFIG_REPO="$env_dir" HOME="$home" AFLEET_DRY_RUN=1 bash "$SCRIPT" --hotswap project-alpha 2>&1)
    assert_contains "$output" "with a hot-swap account store" "--hotswap must reach launch as an opt-in store session"
}
run_test "--hotswap (CFG-922, opt-in) reaches launch with a per-session account store" test_hotswap_dry_run

test_default_launch_has_store() {
    local env_dir; env_dir=$(create_mock_env)
    local home="$TEST_TMPDIR/home"; mkdir -p "$home/project-alpha"
    local output
    output=$(CONFIG_REPO="$env_dir" HOME="$home" AFLEET_DRY_RUN=1 bash "$SCRIPT" project-alpha 2>&1)
    assert_contains "$output" "with a hot-swap account store" "every af launch is hot-swappable by default (CFG-926a, the owner 2026-12-20)"
}
run_test "a plain af launch gets a hot-swap store by default (CFG-926a)" test_default_launch_has_store

test_no_hotswap_opts_out() {
    local env_dir; env_dir=$(create_mock_env)
    local home="$TEST_TMPDIR/home"; mkdir -p "$home/project-alpha"
    local output
    output=$(CONFIG_REPO="$env_dir" HOME="$home" AFLEET_DRY_RUN=1 bash "$SCRIPT" --no-hotswap project-alpha 2>&1)
    assert_not_contains "$output" "hot-swap" "--no-hotswap launches without a store"
    assert_contains "$output" "DRY_RUN: would cd" "--no-hotswap still launches"
    output=$(CONFIG_REPO="$env_dir" HOME="$home" AFLEET_HOTSWAP=0 AFLEET_DRY_RUN=1 bash "$SCRIPT" project-alpha 2>&1)
    assert_not_contains "$output" "hot-swap" "AFLEET_HOTSWAP=0 launches without a store"
    assert_contains "$output" "DRY_RUN: would cd" "AFLEET_HOTSWAP=0 still launches"
}
run_test "--no-hotswap / AFLEET_HOTSWAP=0 opt out of the default store" test_no_hotswap_opts_out

# ── CFG-1635: `af --account` is an af session on the MIRROR config dir with its store pinned to the account ──
# Measured 2026-12-21: sessions started through cswap session mode (CLAUDE_CONFIG_DIR = the account's claude-swap
# profile) keep their `sessions/<pid>.json` in that profile, so ListAgents / SendMessage could not see them from the
# mirror and the other way round, and the caretaker's session discovery broke across stores. Since CFG-1635 every af
# launch — `--account` included — runs on the mirror; the account travels in the per-session store (CFG-922) only.
test_account_is_a_store_session_on_the_mirror() {
    local env_dir; env_dir=$(create_mock_env)
    local home="$TEST_TMPDIR/home"; mkdir -p "$home/project-alpha"
    local output
    output=$(CONFIG_REPO="$env_dir" HOME="$home" AFLEET_DRY_RUN=1 bash "$SCRIPT" --account max --continue project-alpha 2>&1)
    assert_contains "$output" "as account max (continuing) with a hot-swap account store" "the account rides in the store (out: $output)"
    assert_not_contains "$output" "cswap-launch" "no cswap session mode: the session would record itself in the profile, invisible to ListAgents (out: $output)"
}
run_test "--account <alias> launches on the mirror with the store pinned, never cswap session mode (CFG-1635)" test_account_is_a_store_session_on_the_mirror

test_account_without_store_refused() {
    local env_dir; env_dir=$(create_mock_env)
    local home="$TEST_TMPDIR/home"; mkdir -p "$home/project-alpha"
    local output rc=0
    output=$(CONFIG_REPO="$env_dir" HOME="$home" AFLEET_DRY_RUN=1 bash "$SCRIPT" --account max --no-hotswap project-alpha 2>&1) || rc=$?
    assert_eq "1" "$rc" "--account with --no-hotswap: nothing could carry the account — refused (measured $rc; out: $output)"
    assert_contains "$output" "--account" "names --account (out: $output)"
    assert_contains "$output" "--no-hotswap" "names --no-hotswap (out: $output)"
    rc=0; output=$(CONFIG_REPO="$env_dir" HOME="$home" AFLEET_HOTSWAP=0 AFLEET_DRY_RUN=1 bash "$SCRIPT" --account max project-alpha 2>&1) || rc=$?
    assert_eq "1" "$rc" "--account with AFLEET_HOTSWAP=0: refused the same way (measured $rc; out: $output)"
}
run_test "--account with the store switched off is refused, not silently launched on the default account" test_account_without_store_refused

test_no_cswap_session_mode_left_in_af() {
    assert_file_not_contains "$SCRIPT" "cswap-launch" "afleet.sh no longer launches cswap session mode"
    [[ -e "$REPO_ROOT/setup/scripts/cswap-launch.sh" ]] && { echo "setup/scripts/cswap-launch.sh still exists — a second session registry per account is one launch away"; return 1; }
    return 0
}
run_test "cswap session mode is gone from the launcher and the script tree (CFG-1635)" test_no_cswap_session_mode_left_in_af

# ── --ide / `af ide …` (CFG-991 step 1: IDE terminal mode) ───────────────────

test_ide_flag_reaches_launch() {
    local env_dir; env_dir=$(create_mock_env)
    local home="$TEST_TMPDIR/home"; mkdir -p "$home/project-alpha"
    local output
    output=$(CONFIG_REPO="$env_dir" HOME="$home" AFLEET_DRY_RUN=1 bash "$SCRIPT" --ide project-alpha 2>&1)
    assert_contains "$output" "exec mclaude" "--ide still launches the normal fleet session" || return 1
    assert_contains "$output" "with --ide" "and hands --ide through to the CLI"
}
run_test "--ide (CFG-991) reaches the launch as a passthrough flag" test_ide_flag_reaches_launch

# ── --launcher / two launchers found (CFG-1118) ───────────────────────────────
# With ~/.local/bin/mclaude AND ~/.cc-mirror/bin/mclaude.cmd (Git Bash) af asks once which one to run,
# saves the answer in ~/.claude/.cc-launcher and launches it from then on; `af --launcher` asks again;
# CC_LAUNCHER overrides; nobody able to answer → first found, nothing saved, the launch still happens.

_second_launcher() {   # adds ~/.cc-mirror/bin/mclaude.cmd beside the mock ~/.local/bin/mclaude
    local home="$TEST_TMPDIR/home"
    mkdir -p "$home/.cc-mirror/bin" "$home/.claude/hooks"
    printf '@echo off\n' > "$home/.cc-mirror/bin/mclaude.cmd"; chmod +x "$home/.cc-mirror/bin/mclaude.cmd"
    # the deployed hook lib, as on a real machine — afleet.sh sources it from ~/.claude/hooks/ when the
    # config repo (a mock here) has none; the chooser lives on its _cc_launcher_scan
    cp "$REPO_ROOT/global/hooks/lib-portable.sh" "$home/.claude/hooks/"
}
# The scan lists the platform default first: the .cmd on Git Bash (this suite also runs there), ~/.local/bin
# elsewhere — so "first"/"second" here, not fixed paths. <home> → path.
_lx_first()  { if [[ "${OSTYPE:-}" == msys* || "${OSTYPE:-}" == cygwin* ]]; then echo "$1/.cc-mirror/bin/mclaude.cmd"; else echo "$1/.local/bin/mclaude"; fi; }
_lx_second() { if [[ "${OSTYPE:-}" == msys* || "${OSTYPE:-}" == cygwin* ]]; then echo "$1/.local/bin/mclaude"; else echo "$1/.cc-mirror/bin/mclaude.cmd"; fi; }

test_help_mentions_launcher_flag() {
    local output; output=$(bash "$SCRIPT" --help 2>&1)
    assert_contains "$output" "--launcher" "help lists the re-ask flag" || return 1
    assert_contains "$output" "CC_LAUNCHER" "and the override variable"
}
run_test "--help lists --launcher and CC_LAUNCHER (CFG-1118)" test_help_mentions_launcher_flag

test_two_launchers_ask_once_then_remember() {
    local env_dir; env_dir=$(create_mock_env)
    local home="$TEST_TMPDIR/home"; mkdir -p "$home/project-alpha"; _second_launcher
    printf '2\n' > "$TEST_TMPDIR/answer"
    local output
    output=$(CONFIG_REPO="$env_dir" HOME="$home" AFLEET_DRY_RUN=1 AFLEET_PROMPT_INPUT="$TEST_TMPDIR/answer" \
             bash "$SCRIPT" project-alpha </dev/null 2>&1)
    assert_contains "$output" "2 Claude Code launchers found" "af asks" || return 1
    assert_contains "$output" "1) $(_lx_first "$home")" "with a numbered list, the platform default first" || return 1
    assert_contains "$output" "2) $(_lx_second "$home")" "and the other one second" || return 1
    assert_contains "$output" "DRY_RUN: would cd to $home/project-alpha" "and still launches" || return 1
    assert_contains "$output" "via $(_lx_second "$home")" "the chosen launcher (answer 2)" || return 1
    assert_eq "$(_lx_second "$home")" "$(cat "$home/.claude/.cc-launcher" 2>/dev/null)" "saved in ~/.claude/.cc-launcher" || return 1
    # second launch: nobody could answer now, and nobody needs to
    output=$(CONFIG_REPO="$env_dir" HOME="$home" AFLEET_DRY_RUN=1 AFLEET_PROMPT_INPUT=/dev/null \
             bash "$SCRIPT" project-alpha </dev/null 2>&1)
    assert_not_contains "$output" "launchers found" "asked once only" || return 1
    assert_contains "$output" "via $(_lx_second "$home")" "the saved choice is launched"
}
run_test "two launchers found → af asks once, saves, and remembers on the next launch" test_two_launchers_ask_once_then_remember

test_two_launchers_nobody_answers_still_launches() {
    local env_dir; env_dir=$(create_mock_env)
    local home="$TEST_TMPDIR/home"; mkdir -p "$home/project-alpha"; _second_launcher
    local output rc=0
    output=$(CONFIG_REPO="$env_dir" HOME="$home" AFLEET_DRY_RUN=1 AFLEET_PROMPT_INPUT=/dev/null \
             bash "$SCRIPT" project-alpha </dev/null 2>&1) || rc=$?
    assert_eq "0" "$rc" || return 1
    assert_contains "$output" "DRY_RUN: would cd to $home/project-alpha" "the launch is not blocked" || return 1
    assert_contains "$output" "via $(_lx_first "$home")" "the first found, as before" || return 1
    assert_file_not_exists "$home/.claude/.cc-launcher" "nothing saved unasked"
}
run_test "two launchers, no terminal to answer on → launches the first found, saves nothing" test_two_launchers_nobody_answers_still_launches

test_launcher_flag_asks_again() {
    local env_dir; env_dir=$(create_mock_env)
    local home="$TEST_TMPDIR/home"; mkdir -p "$home/project-alpha"; _second_launcher
    _lx_second "$home" > "$home/.claude/.cc-launcher"
    printf '1\n' > "$TEST_TMPDIR/answer"
    local output
    output=$(CONFIG_REPO="$env_dir" HOME="$home" AFLEET_DRY_RUN=1 AFLEET_PROMPT_INPUT="$TEST_TMPDIR/answer" \
             bash "$SCRIPT" --launcher project-alpha </dev/null 2>&1)
    assert_not_contains "$output" "Unknown option" "--launcher is a known flag" || return 1
    assert_contains "$output" "Your choice [1]:" "asks although a choice is saved" || return 1
    assert_contains "$output" "via $(_lx_first "$home")" "runs the new answer (1 = the platform default)" || return 1
    assert_eq "$(_lx_first "$home")" "$(cat "$home/.claude/.cc-launcher")" "and saves it"
}
run_test "af --launcher asks again on request" test_launcher_flag_asks_again

test_one_launcher_unchanged() {
    local env_dir; env_dir=$(create_mock_env)
    local home="$TEST_TMPDIR/home"; mkdir -p "$home/project-alpha"
    local output
    output=$(CONFIG_REPO="$env_dir" HOME="$home" AFLEET_DRY_RUN=1 AFLEET_PROMPT_INPUT=/dev/null \
             bash "$SCRIPT" project-alpha </dev/null 2>&1)
    assert_not_contains "$output" "launchers found" "one launcher: no question" || return 1
    assert_contains "$output" "via $home/.local/bin/mclaude" || return 1
    assert_file_not_exists "$home/.claude/.cc-launcher" "nothing saved"
}
run_test "one launcher found → nothing changes, no prompt" test_one_launcher_unchanged

test_cc_launcher_env_overrides() {
    local env_dir; env_dir=$(create_mock_env)
    local home="$TEST_TMPDIR/home"; mkdir -p "$home/project-alpha"; _second_launcher
    _lx_first "$home" > "$home/.claude/.cc-launcher"
    local output
    output=$(CONFIG_REPO="$env_dir" HOME="$home" AFLEET_DRY_RUN=1 AFLEET_PROMPT_INPUT=/dev/null \
             CC_LAUNCHER="$(_lx_second "$home")" bash "$SCRIPT" project-alpha </dev/null 2>&1)
    assert_not_contains "$output" "launchers found" || return 1
    assert_contains "$output" "via $(_lx_second "$home")" "CC_LAUNCHER wins over the saved choice"
}
run_test "CC_LAUNCHER overrides the saved choice at launch" test_cc_launcher_env_overrides

test_default_launch_has_no_ide_flag() {
    local env_dir; env_dir=$(create_mock_env)
    local home="$TEST_TMPDIR/home"; mkdir -p "$home/project-alpha"
    local output
    output=$(CONFIG_REPO="$env_dir" HOME="$home" AFLEET_DRY_RUN=1 bash "$SCRIPT" project-alpha 2>&1)
    assert_not_contains "$output" "--ide" "a plain af launch must not connect to an IDE or mention the flag"
}
run_test "a normal af launch passes no --ide (default behaviour unchanged)" test_default_launch_has_no_ide_flag

test_ide_extra_args_helper() {
    local env_dir; env_dir=$(create_full_mock_env)
    AFLEET_SOURCE_ONLY=1 CONFIG_REPO="$env_dir" source "$SCRIPT"
    assert_eq "" "$(AFLEET_IDE=0 _afleet_cc_extra_args)" "no extra CLI args by default" || return 1
    assert_eq " --ide" "$(AFLEET_IDE=1 _afleet_cc_extra_args)" "--ide is the one extra arg in IDE mode"
}
run_test "_afleet_cc_extra_args: empty by default, ' --ide' in IDE mode" test_ide_extra_args_helper

test_every_cli_launch_line_carries_extra_args() {
    # launch_mclaude starts the CLI six ways (GNU script, BSD script, no script; with and
    # without an initial prompt). Each must carry the extra args, or --ide works on one
    # platform and silently not on another.
    local n_launch n_extra
    # launch_mclaude lives in afleet-launch.sh since the 600-line split (CFG-1799).
    local launch_file; launch_file="$(dirname "$SCRIPT")/afleet-launch.sh"
    n_launch=$(grep -c -E '(-c "\$MCLAUDE|^[[:space:]]+"\$MCLAUDE")' "$launch_file")
    n_extra=$(grep -c -E '(-c "\$MCLAUDE|^[[:space:]]+"\$MCLAUDE").*_cc_extra' "$launch_file")
    assert_eq "6" "$n_launch" "six CLI launch lines are expected (measured $n_launch)" || return 1
    assert_eq "$n_launch" "$n_extra" "every CLI launch line passes \$_cc_extra (launch lines: $n_launch, with the extra args: $n_extra)"
}
run_test "every CLI launch line in launch_mclaude carries the extra args" test_every_cli_launch_line_carries_extra_args

test_ide_subcommand_dispatch() {
    local env_dir; env_dir=$(create_mock_env)
    local home="$TEST_TMPDIR/home"
    local output
    output=$(CONFIG_REPO="$env_dir" HOME="$home" bash "$SCRIPT" ide lock-dirs 2>&1)
    assert_contains "$output" "$home/.claude/ide" "af ide <verb> dispatches to afleet-ide.sh with the sandboxed home's lock dir" || return 1
    assert_not_contains "$output" "MOCK_MCLAUDE_CALLED" "and does not launch a session" || return 1
    # `af ide …` is a query, not a launch: it must not trigger the pre-picker config pull.
    grep -qE 'case "\$_a" in [^)]*\bide\b[^)]*\) _afleet_pre_picker=0' "$SCRIPT" \
        || { echo "FAIL: 'ide' missing from the pre-picker no-pull list"; return 1; }
}
run_test "af ide <verb> dispatches to afleet-ide.sh, launches nothing, pulls nothing" test_ide_subcommand_dispatch

test_help_mentions_ide() {
    local output
    output=$(bash "$SCRIPT" --help 2>&1)
    assert_contains "$output" "--ide" "help names the flag" || return 1
    assert_contains "$output" "afleet ide" "help names the subcommand"
}
run_test "help lists --ide and af ide" test_help_mentions_ide

# ── Summary ──────────────────────────────────────────────────────────────────

suite_summary
