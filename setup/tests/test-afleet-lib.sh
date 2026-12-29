#!/usr/bin/env bash
# Tests for setup/scripts/afleet-lib.sh — shared library for agent fleet launcher
# Tests pure utility functions: registry parsing, dashboard cache parsing,
# display list building, selection resolution. Skips TUI/interactive functions.
source "$(dirname "$0")/test-helpers.sh"

SCRIPT="$REPO_ROOT/setup/scripts/afleet-lib.sh"

suite_header "afleet-lib.sh (shared library functions)"

# ── Basic Validation ─────────────────────────────────────────────────────────

test_script_exists() {
    assert_file_exists "$SCRIPT"
}
run_test "script exists" test_script_exists

test_shebang() {
    local first_line
    first_line=$(head -1 "$SCRIPT")
    assert_eq "#!/usr/bin/env bash" "$first_line"
}
run_test "has correct shebang" test_shebang

test_not_executable_directly() {
    # afleet-lib.sh says "not meant to be executed directly" — verify it's a library
    assert_file_contains "$SCRIPT" "Sourced by" "should indicate it is sourced, not executed"
}
run_test "documents that it is sourced, not executed directly" test_not_executable_directly

# ── Helper to source the library with required globals ───────────────────────

# Source afleet-lib.sh in a subshell with necessary variables set
# Usage: source_lib <registry_path> <dashboard_cache_path> <config_repo_path>
source_lib_and_run() {
    local registry="$1" cache="$2" config_repo="$3"
    shift 3
    (
        export NO_COLOR=1
        export REGISTRY="$registry"
        export DASHBOARD_CACHE="$cache"
        export CONFIG_REPO="$config_repo"
        export INBOX_FILE="$config_repo/cross-project/inbox.md"
        source "$SCRIPT"
        "$@"
    )
}

# ── parse_registry tests ────────────────────────────────────────────────────

test_parse_registry_basic() {
    local reg="$TEST_TMPDIR/registry.md"
    cat > "$reg" << 'EOF'
# Project Registry

## Projects

| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |
|---------|----------|--------|------|--------------|----------|------|-------|-------|
| cfg-agent-fleet | P1 | — | `~/cfg-agent-fleet` | | all | meta | active | Config |
| social | P2 | — | `~/social` | | wsl | web | active | Social |
EOF

    local output
    output=$(source_lib_and_run "$reg" "/dev/null" "$TEST_TMPDIR" parse_registry)

    assert_contains "$output" "cfg-agent-fleet|" "should parse first project"
    assert_contains "$output" "social|" "should parse second project"
    assert_contains "$output" "$HOME/cfg-agent-fleet" "should expand ~ to HOME"
    assert_contains "$output" "$HOME/social" "should expand ~ for social"
}
run_test "parse_registry extracts name|path from registry.md" test_parse_registry_basic

test_parse_registry_skips_headers() {
    local reg="$TEST_TMPDIR/registry.md"
    cat > "$reg" << 'EOF'
| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |
|---------|----------|--------|------|--------------|----------|------|-------|-------|
| cfg | P1 | — | `~/cfg` | | all | meta | active | Config |
EOF

    local output
    output=$(source_lib_and_run "$reg" "/dev/null" "$TEST_TMPDIR" parse_registry)
    local line_count
    line_count=$(echo "$output" | grep -c '|')

    assert_eq "1" "$line_count" "should only parse data rows, not headers"
}
run_test "parse_registry skips header and separator rows" test_parse_registry_skips_headers

# CFG-1174 D8: registry.md is runtime state (gitignored in the template), so a fresh install gets the registry
# parse_registry writes when it is missing; `af <project>`, `remote-session.sh start <project>` and `care <project>`
# resolve names from it, so that registry must yield its own row through the same parser.
test_parse_registry_auto_created_registry_parses() {
    local reg="$TEST_TMPDIR/fresh/registry.md" output n
    source_lib_and_run "$reg" "/dev/null" "$TEST_TMPDIR/fleet-x" parse_registry >/dev/null 2>&1
    assert_file_exists "$reg" "parse_registry wrote a registry" || return 1
    output=$(source_lib_and_run "$reg" "/dev/null" "$TEST_TMPDIR/fleet-x" parse_registry 2>/dev/null)
    n=$(grep -c . <<<"$output")
    assert_eq 1 "$(( n >= 1 ))" "the auto-created registry yields at least one name|path row (measured $n)" || return 1
    assert_eq "fleet-x|$HOME/fleet-x" "$(head -1 <<<"$output")" "its row names the config repo and its absolute path"
}
run_test "parse_registry's auto-created registry parses (CFG-1174 D8)" test_parse_registry_auto_created_registry_parses

test_parse_registry_missing_creates_minimal() {
    local reg="$TEST_TMPDIR/no-such-registry.md"

    local output
    output=$(source_lib_and_run "$reg" "/dev/null" "$TEST_TMPDIR" parse_registry 2>&1)

    assert_file_exists "$reg" "should auto-create registry"
    assert_file_contains "$reg" "Project Registry" "auto-created registry should have header"
}
run_test "parse_registry auto-creates minimal registry when missing" test_parse_registry_missing_creates_minimal

# CFG-649: with `hostname` absent (SteamOS after an update) the auto-created row
# wrote "unknown" into the Machines column. The fallback chain must name the
# machine instead.
test_parse_registry_autocreate_names_machine_without_hostname_binary() {
    local reg="$TEST_TMPDIR/no-such-registry.md"
    local me; me=$(uname -n)
    [[ -n "$me" ]] || { echo "FAIL: uname -n gave nothing; cannot run this case"; return 1; }
    (
        export PATH="$(shadow_hostname_missing):$PATH"
        source_lib_and_run "$reg" "/dev/null" "$TEST_TMPDIR" parse_registry >/dev/null 2>&1
    )
    assert_file_exists "$reg" "precondition: registry auto-created" || return 1
    if ! grep -qF "| ${me} |" "$reg"; then
        echo "FAIL: Machines column does not carry '$me'"; cat "$reg"; return 1
    fi
    if grep -qF "| unknown |" "$reg"; then
        echo "FAIL: Machines column degraded to 'unknown'"; cat "$reg"; return 1
    fi
}
run_test "auto-created registry row names the machine without the hostname binary (CFG-649)" \
    test_parse_registry_autocreate_names_machine_without_hostname_binary

test_parse_registry_empty_on_first_run() {
    local config="$TEST_TMPDIR/config"
    mkdir -p "$config"
    touch "$config/.setup-pending"
    local reg="$config/registry.md"

    local output
    output=$(source_lib_and_run "$reg" "/dev/null" "$config" parse_registry)

    # Should return empty (no error) when .setup-pending exists
    assert_eq "" "$output" "should return empty on first run"
}
run_test "parse_registry returns empty during first run" test_parse_registry_empty_on_first_run

# ── parse_dashboard_cache tests ──────────────────────────────────────────────

test_parse_dashboard_cache_basic() {
    local cache="$TEST_TMPDIR/dashboard-cache.md"
    cat > "$cache" << 'EOF'
| Project | Priority | Parent | Path | Type | Tasks | Size | Machines | P1 Names | Last Done |
|---------|----------|--------|------|------|-------|------|----------|----------|-----------|
| cfg-agent-fleet | P1 | — | `~/cfg-agent-fleet` | meta | 3/12 | 2.1M | all | CFG-1; CFG-2 | 2026-04-10 |
| social | P2 | — | `~/social` | web | 1/5 | 500K | wsl | SOC-1 | 2026-04-09 |
EOF

    local output
    output=$(source_lib_and_run "/dev/null" "$cache" "$TEST_TMPDIR" parse_dashboard_cache)

    assert_contains "$output" "cfg-agent-fleet|P1|" "should parse project with priority"
    assert_contains "$output" "social|P2|" "should parse second project"
    assert_contains "$output" "3/12" "should include task counts"
    assert_contains "$output" "CFG-1; CFG-2" "should include P1 names"
}
run_test "parse_dashboard_cache extracts project data" test_parse_dashboard_cache_basic

test_parse_dashboard_cache_missing_file() {
    local output
    output=$(source_lib_and_run "/dev/null" "$TEST_TMPDIR/no-cache.md" "$TEST_TMPDIR" parse_dashboard_cache 2>&1)
    local rc=$?

    assert_neq "0" "$rc" "should fail when cache missing"
    assert_contains "$output" "Error" "should report error"
}
run_test "parse_dashboard_cache fails gracefully when file missing" test_parse_dashboard_cache_missing_file

# ── build_display_list tests ─────────────────────────────────────────────────

test_build_display_list_numbers_parents() {
    local cache="$TEST_TMPDIR/dashboard-cache.md"
    cat > "$cache" << 'EOF'
| Project | Priority | Parent | Path | Type | Tasks | Size | Machines | P1 Names | Last Done |
|---------|----------|--------|------|------|-------|------|----------|----------|-----------|
| alpha | P1 | — | `~/alpha` | meta | 3/12 | 1M | all | A-1 | 2026-04-10 |
| beta | P2 | — | `~/beta` | web | 1/5 | 500K | wsl | B-1 | 2026-04-09 |
EOF

    local output
    output=$(source_lib_and_run "/dev/null" "$cache" "$TEST_TMPDIR" bash -c '
        source "'"$SCRIPT"'"
        parse_dashboard_cache | build_display_list
    ')

    # First parent should get label "1", second "2"
    local first_line
    first_line=$(echo "$output" | head -1)
    assert_contains "$first_line" "1|alpha" "first parent should be labeled 1"

    local second_line
    second_line=$(echo "$output" | sed -n '2p')
    assert_contains "$second_line" "2|beta" "second parent should be labeled 2"
}
run_test "build_display_list assigns numbers to parents" test_build_display_list_numbers_parents

test_build_display_list_children_get_letters() {
    local cache="$TEST_TMPDIR/dashboard-cache.md"
    cat > "$cache" << 'EOF'
| Project | Priority | Parent | Path | Type | Tasks | Size | Machines | P1 Names | Last Done |
|---------|----------|--------|------|------|-------|------|----------|----------|-----------|
| parent | P1 | — | `~/parent` | meta | 3/12 | 1M | all | P-1 | 2026-04-10 |
| child1 | P1 | parent | `~/child1` | web | 1/5 | 500K | wsl | C-1 | 2026-04-09 |
| child2 | P2 | parent | `~/child2` | web | 0/3 | 200K | wsl | — | 2026-04-08 |
EOF

    local output
    output=$(source_lib_and_run "/dev/null" "$cache" "$TEST_TMPDIR" bash -c '
        export NO_COLOR=1
        export REGISTRY="/dev/null"
        export DASHBOARD_CACHE="'"$cache"'"
        export CONFIG_REPO="'"$TEST_TMPDIR"'"
        source "'"$SCRIPT"'"
        parse_dashboard_cache | build_display_list
    ')

    # Children nested under parent should get letters
    assert_contains "$output" "a|child1" "first child should be labeled 'a'"
}
run_test "build_display_list assigns letters to children" test_build_display_list_children_get_letters

test_build_display_list_higher_prio_child_stays_nested() {
    # A child outranking its parent (P1 child under a P2 parent) must stay
    # nested under the parent, not be promoted to its own number.
    local cache="$TEST_TMPDIR/dashboard-cache.md"
    cat > "$cache" << 'EOF'
| Project | Priority | Parent | Path | Type | Tasks | Size | Machines | P1 Names | Last Done |
|---------|----------|--------|------|------|-------|------|----------|----------|-----------|
| parent | P2 | — | `~/parent` | meta | 3/12 | 1M | all | — | 2026-04-10 |
| urgent | P1 | parent | `~/urgent` | code | 1/5 | 500K | wsl | U-1 | 2026-04-09 |
EOF

    local output
    output=$(source_lib_and_run "/dev/null" "$cache" "$TEST_TMPDIR" bash -c '
        export NO_COLOR=1
        export REGISTRY="/dev/null"
        export DASHBOARD_CACHE="'"$cache"'"
        export CONFIG_REPO="'"$TEST_TMPDIR"'"
        source "'"$SCRIPT"'"
        parse_dashboard_cache | build_display_list
    ')

    assert_contains "$output" "a|urgent|code|" "higher-priority child should be nested as 'a'"
    assert_eq "1|parent" "$(echo "$output" | sed -n '1p' | cut -d'|' -f1,2)" "parent should be row 1"
}
run_test "build_display_list nests a child that outranks its parent" test_build_display_list_higher_prio_child_stays_nested

test_build_display_list_child_of_hidden_parent_promoted() {
    # A P1 child whose parent is P4 (hidden by default) must still be listed.
    local cache="$TEST_TMPDIR/dashboard-cache.md"
    cat > "$cache" << 'EOF'
| Project | Priority | Parent | Path | Type | Tasks | Size | Machines | P1 Names | Last Done |
|---------|----------|--------|------|------|-------|------|----------|----------|-----------|
| dormant | P4 | — | `~/dormant` | meta | 0/1 | 1M | all | — | 2026-04-10 |
| urgent | P1 | dormant | `~/urgent` | code | 1/5 | 500K | wsl | U-1 | 2026-04-09 |
EOF

    local output
    output=$(source_lib_and_run "/dev/null" "$cache" "$TEST_TMPDIR" bash -c '
        export NO_COLOR=1
        export REGISTRY="/dev/null"
        export DASHBOARD_CACHE="'"$cache"'"
        export CONFIG_REPO="'"$TEST_TMPDIR"'"
        source "'"$SCRIPT"'"
        parse_dashboard_cache | build_display_list
    ')

    assert_contains "$output" "1|urgent|code (dormant)|" "child of a hidden parent should be promoted"
}
run_test "build_display_list promotes a child whose parent tier is hidden" test_build_display_list_child_of_hidden_parent_promoted

test_build_display_list_excludes_p4p5() {
    local cache="$TEST_TMPDIR/dashboard-cache.md"
    cat > "$cache" << 'EOF'
| Project | Priority | Parent | Path | Type | Tasks | Size | Machines | P1 Names | Last Done |
|---------|----------|--------|------|------|-------|------|----------|----------|-----------|
| active | P1 | — | `~/active` | meta | 1/1 | 1M | all | — | 2026-04-10 |
| paused | P4 | — | `~/paused` | web | 0/0 | 100K | wsl | — | 2026-03-01 |
| dormant | P5 | — | `~/dormant` | web | 0/0 | 50K | wsl | — | 2026-01-01 |
EOF

    local output
    output=$(source_lib_and_run "/dev/null" "$cache" "$TEST_TMPDIR" bash -c '
        export NO_COLOR=1
        export REGISTRY="/dev/null"
        export DASHBOARD_CACHE="'"$cache"'"
        export CONFIG_REPO="'"$TEST_TMPDIR"'"
        export PICKER_SHOW_ALL=0
        source "'"$SCRIPT"'"
        parse_dashboard_cache | build_display_list
    ')

    assert_contains "$output" "active" "should include P1 projects"
    assert_not_contains "$output" "paused" "should exclude P4 by default"
    assert_not_contains "$output" "dormant" "should exclude P5 by default"
}
run_test "build_display_list excludes P4-P5 by default" test_build_display_list_excludes_p4p5

test_build_display_list_includes_p4p5_with_show_all() {
    local cache="$TEST_TMPDIR/dashboard-cache.md"
    cat > "$cache" << 'EOF'
| Project | Priority | Parent | Path | Type | Tasks | Size | Machines | P1 Names | Last Done |
|---------|----------|--------|------|------|-------|------|----------|----------|-----------|
| active | P1 | — | `~/active` | meta | 1/1 | 1M | all | — | 2026-04-10 |
| paused | P4 | — | `~/paused` | web | 0/0 | 100K | wsl | — | 2026-03-01 |
EOF

    local output
    output=$(source_lib_and_run "/dev/null" "$cache" "$TEST_TMPDIR" bash -c '
        export NO_COLOR=1
        export REGISTRY="/dev/null"
        export DASHBOARD_CACHE="'"$cache"'"
        export CONFIG_REPO="'"$TEST_TMPDIR"'"
        export PICKER_SHOW_ALL=1
        source "'"$SCRIPT"'"
        parse_dashboard_cache | build_display_list
    ')

    assert_contains "$output" "paused" "should include P4 when PICKER_SHOW_ALL=1"
}
run_test "build_display_list includes P4-P5 with PICKER_SHOW_ALL=1" test_build_display_list_includes_p4p5_with_show_all

# ── resolve_selection tests ──────────────────────────────────────────────────

test_resolve_selection_by_number() {
    local input="1|alpha|meta|3/12|1M|P1|0|—|/home/test/alpha|A-1
2|beta|web|1/5|500K|P2|0|—|/home/test/beta|B-1"

    local output
    output=$(echo "$input" | (
        export NO_COLOR=1
        source "$SCRIPT"
        resolve_selection "2"
    ))

    assert_eq "beta|/home/test/beta" "$output" "should resolve number 2 to beta"
}
run_test "resolve_selection finds project by number label" test_resolve_selection_by_number

test_resolve_selection_by_letter() {
    local input="1|parent|meta|3/12|1M|P1|0|—|/home/test/parent|P-1
a|child|web|1/5|500K|P1|1|parent|/home/test/child|C-1"

    local output
    output=$(echo "$input" | (
        export NO_COLOR=1
        source "$SCRIPT"
        resolve_selection "a"
    ))

    assert_eq "child|/home/test/child" "$output" "should resolve letter 'a' to child"
}
run_test "resolve_selection finds project by letter label" test_resolve_selection_by_letter

test_resolve_selection_not_found() {
    local input="1|alpha|meta|3/12|1M|P1|0|—|/home/test/alpha|A-1"

    local output rc=0
    output=$(echo "$input" | (
        export NO_COLOR=1
        source "$SCRIPT"
        resolve_selection "99"
    )) || rc=$?

    assert_neq "0" "$rc" "should return non-zero for unknown selection"
}
run_test "resolve_selection returns non-zero for unknown label" test_resolve_selection_not_found

# ── Color handling ───────────────────────────────────────────────────────────

test_no_color_support() {
    # When NO_COLOR=1, all color variables should be empty
    local output
    output=$(
        export NO_COLOR=1
        source "$SCRIPT"
        echo "RED=${C_RED}END"
    )
    assert_eq "RED=END" "$output" "colors should be empty when NO_COLOR=1"
}
run_test "respects NO_COLOR=1 environment variable" test_no_color_support

# ── ensure_dashboard_cache_fresh (CFG-816) ──────────────────────────────────
# First-run onboarding writes registry.md but never regenerates dashboard-cache.md,
# so the picker showed an empty list on a fresh install (Mac, 2026-10-23).

_mk_refresh_stub() {
    local repo="$1"
    mkdir -p "$repo/setup/scripts" "$repo/cross-project"
    cat > "$repo/setup/scripts/lsd-refresh.sh" << 'EOF'
#!/usr/bin/env bash
echo called >> "$(dirname "$0")/../../refresh.calls"
EOF
}

test_refresh_when_cache_missing() {
    local repo="$TEST_TMPDIR/fresh1"
    _mk_refresh_stub "$repo"
    echo "| x | P1 |" > "$repo/registry.md"
    source_lib_and_run "$repo/registry.md" "$repo/cross-project/dashboard-cache.md" "$repo" ensure_dashboard_cache_fresh
    assert_file_exists "$repo/refresh.calls" "lsd-refresh must run when the cache is missing"
}
run_test "refreshes the dashboard cache when it is missing" test_refresh_when_cache_missing

test_refresh_when_registry_newer() {
    local repo="$TEST_TMPDIR/fresh2"
    _mk_refresh_stub "$repo"
    echo "cache" > "$repo/cross-project/dashboard-cache.md"
    touch -d '2 hours ago' "$repo/cross-project/dashboard-cache.md"
    echo "| x | P1 |" > "$repo/registry.md"
    source_lib_and_run "$repo/registry.md" "$repo/cross-project/dashboard-cache.md" "$repo" ensure_dashboard_cache_fresh
    assert_file_exists "$repo/refresh.calls" "lsd-refresh must run when registry.md is newer than the cache"
}
run_test "refreshes the dashboard cache when registry.md is newer" test_refresh_when_registry_newer

test_no_refresh_when_cache_current() {
    local repo="$TEST_TMPDIR/fresh3"
    _mk_refresh_stub "$repo"
    echo "| x | P1 |" > "$repo/registry.md"
    touch -d '2 hours ago' "$repo/registry.md"
    echo "cache" > "$repo/cross-project/dashboard-cache.md"
    source_lib_and_run "$repo/registry.md" "$repo/cross-project/dashboard-cache.md" "$repo" ensure_dashboard_cache_fresh
    if [[ -f "$repo/refresh.calls" ]]; then
        echo "lsd-refresh ran although the cache is newer than registry.md"; return 1
    fi
}
run_test "does not refresh when the cache is newer than registry.md" test_no_refresh_when_cache_current

test_no_refresh_without_registry() {
    local repo="$TEST_TMPDIR/fresh4"
    _mk_refresh_stub "$repo"
    source_lib_and_run "$repo/registry.md" "$repo/cross-project/dashboard-cache.md" "$repo" ensure_dashboard_cache_fresh
    if [[ -f "$repo/refresh.calls" ]]; then
        echo "lsd-refresh ran with no registry.md"; return 1
    fi
}
run_test "does nothing when there is no registry.md" test_no_refresh_without_registry

test_picker_calls_freshness_check() {
    assert_file_contains "$REPO_ROOT/setup/scripts/afleet-pre.sh" "ensure_dashboard_cache_fresh" "run_picker must refresh a stale cache"
}
run_test "afleet-pre.sh picker calls ensure_dashboard_cache_fresh" test_picker_calls_freshness_check

# ── afleet_project_preflight (CFG-817) ──────────────────────────────────────
# A project set up by hand (no new-project.sh) still gets its MCP choice
# pre-decided before launch; a missing CLAUDE.md or tmp/ ignore only warns.

_preflight_fixture() {
    PF="$TEST_TMPDIR/pf"; rm -rf "$PF"; mkdir -p "$PF/home/proj/.claude" "$PF/cfg/setup/scripts"
    cat > "$PF/registry.md" << 'REG'
| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |
|---------|----------|--------|------|--------------|----------|------|-------|-------|
| proj | P2 | — | `~/proj` | | wsl | business + writing | new | n |
REG
    # Stub new-project.sh: records its arguments and writes a choice like the real one.
    cat > "$PF/cfg/setup/scripts/new-project.sh" << 'STUB'
#!/usr/bin/env bash
echo "$*" > "$(dirname "$0")/np-args"
p=""; while [[ $# -gt 0 ]]; do [[ "$1" == "--path" ]] && p="$2"; shift; done
echo '{"enabledMcpjsonServers":["github"],"disabledMcpjsonServers":["serena"]}' > "$p/.claude/settings.local.json"
STUB
}

test_preflight_decides_missing_mcp() {
    _preflight_fixture
    local err
    err=$(source_lib_and_run "$PF/registry.md" /dev/null "$PF/cfg" afleet_project_preflight "$PF/home/proj" proj 2>&1 >/dev/null)
    assert_file_contains "$PF/cfg/setup/scripts/np-args" "--mcp-only" "calls new-project.sh in --mcp-only mode"
    assert_file_contains "$PF/cfg/setup/scripts/np-args" "--type business + writing" "passes the registry type"
    assert_contains "$err" "MCP" "says it set the MCP choice"
}
run_test "preflight: missing MCP choice is pre-decided via new-project.sh --mcp-only" test_preflight_decides_missing_mcp

test_preflight_keeps_existing_mcp() {
    _preflight_fixture
    echo '{"enabledMcpjsonServers":["twitter"]}' > "$PF/home/proj/.claude/settings.local.json"
    printf 'tmp/\n' > "$PF/home/proj/.gitignore"; echo x > "$PF/home/proj/CLAUDE.md"
    local err
    err=$(source_lib_and_run "$PF/registry.md" /dev/null "$PF/cfg" afleet_project_preflight "$PF/home/proj" proj 2>&1 >/dev/null)
    assert_eq "no" "$([[ -f "$PF/cfg/setup/scripts/np-args" ]] && echo yes || echo no)" "new-project.sh not called"
    assert_eq '["twitter"]' "$(jq -c .enabledMcpjsonServers "$PF/home/proj/.claude/settings.local.json")" "existing choice untouched"
    assert_eq "" "$err" "a ready project is silent"
}
run_test "preflight: existing MCP choice untouched, ready project silent" test_preflight_keeps_existing_mcp

test_preflight_warns_but_returns_zero() {
    _preflight_fixture
    echo '{"enabledMcpjsonServers":[]}' > "$PF/home/proj/.claude/settings.local.json"
    local err rc=0
    err=$(source_lib_and_run "$PF/registry.md" /dev/null "$PF/cfg" afleet_project_preflight "$PF/home/proj" proj 2>&1 >/dev/null) || rc=$?
    assert_eq "0" "$rc" "warnings never stop the launch"
    assert_contains "$err" "CLAUDE.md" "warns about the missing CLAUDE.md"
    assert_contains "$err" "tmp/" "warns about the missing tmp/ ignore"
    echo x > "$PF/home/proj/.claude/CLAUDE.md"; printf '/tmp/\n' > "$PF/home/proj/.gitignore"
    err=$(source_lib_and_run "$PF/registry.md" /dev/null "$PF/cfg" afleet_project_preflight "$PF/home/proj" proj 2>&1 >/dev/null)
    assert_eq "" "$err" ".claude/CLAUDE.md and /tmp/ count as present"
}
run_test "preflight: missing CLAUDE.md / tmp/ ignore warn, launch continues" test_preflight_warns_but_returns_zero

# CFG-941: af logs everything typed in a session to docs/terminal-logs/ (once a sudo password);
# projects older than new-project.sh's ignore line committed those logs. The preflight adds the
# ignore line silently, and warns only when logs are already tracked.
_pf_run() { source_lib_and_run "$PF/registry.md" /dev/null "$PF/cfg" afleet_project_preflight "$PF/home/proj" proj 2>&1 >/dev/null; }

test_preflight_ignores_terminal_logs() {
    _preflight_fixture
    echo '{"enabledMcpjsonServers":[]}' > "$PF/home/proj/.claude/settings.local.json"; echo x > "$PF/home/proj/CLAUDE.md"
    printf 'tmp/\nnode_modules/' > "$PF/home/proj/.gitignore"   # no trailing newline
    local err; err=$(_pf_run)
    assert_eq $'tmp/\nnode_modules/\ndocs/terminal-logs/' "$(cat "$PF/home/proj/.gitignore")" \
        "line appended on its own line, existing lines kept" || return 1
    assert_eq "" "$err" "adding the ignore line is a silent auto-fix" || return 1
    _pf_run >/dev/null
    assert_eq "1" "$(grep -c 'terminal-logs' "$PF/home/proj/.gitignore")" "a second launch does not duplicate it"
}
run_test "preflight (CFG-941): appends docs/terminal-logs/ to .gitignore once" test_preflight_ignores_terminal_logs

test_preflight_terminal_logs_existing_forms() {
    _preflight_fixture
    echo '{"enabledMcpjsonServers":[]}' > "$PF/home/proj/.claude/settings.local.json"; echo x > "$PF/home/proj/CLAUDE.md"
    printf 'tmp/\n/docs/terminal-logs\n' > "$PF/home/proj/.gitignore"
    _pf_run >/dev/null
    assert_eq "1" "$(grep -c 'terminal-logs' "$PF/home/proj/.gitignore")" "/docs/terminal-logs already counts" || return 1
    rm "$PF/home/proj/.gitignore"
    _pf_run >/dev/null
    assert_file_contains "$PF/home/proj/.gitignore" "docs/terminal-logs/" "a project with no .gitignore gets one"
}
run_test "preflight (CFG-941): existing ignore forms respected, missing .gitignore created" test_preflight_terminal_logs_existing_forms

test_preflight_warns_on_tracked_terminal_logs() {
    _preflight_fixture
    local p="$PF/home/proj"
    echo '{"enabledMcpjsonServers":[]}' > "$p/.claude/settings.local.json"; echo x > "$p/CLAUDE.md"
    printf 'tmp/\n' > "$p/.gitignore"; mkdir -p "$p/docs/terminal-logs"; echo typed > "$p/docs/terminal-logs/a.log"
    git -C "$p" init -q && git -C "$p" add -A && git -C "$p" commit -qm init
    local err; err=$(_pf_run)
    assert_contains "$err" "1 terminal log" "names how many logs git already tracks" || return 1
    assert_contains "$err" "git rm -r --cached docs/terminal-logs" "names the untrack command"
}
run_test "preflight (CFG-941): warns when terminal logs are already tracked" test_preflight_warns_on_tracked_terminal_logs

# CFG-1116: a CRLF .gitignore (Windows editors) ends every line in CR, which `grep -qx` never
# matches — one project got an LF duplicate of the ignore line on every launch, and the tmp/
# check warned although tmp/ was ignored. The match strips CR; an append keeps the file's ending.
test_preflight_crlf_gitignore_not_duplicated() {
    _preflight_fixture
    echo '{"enabledMcpjsonServers":[]}' > "$PF/home/proj/.claude/settings.local.json"; echo x > "$PF/home/proj/CLAUDE.md"
    printf 'tmp/\r\nnode_modules/\r\ndocs/terminal-logs/\r\n' > "$PF/home/proj/.gitignore"
    local before; before=$(od -c "$PF/home/proj/.gitignore")
    local err; err=$(_pf_run)
    assert_eq "1" "$(grep -c 'terminal-logs' "$PF/home/proj/.gitignore")" \
        "a CRLF line that already ignores the logs is recognised (measured count)" || return 1
    assert_eq "$before" "$(od -c "$PF/home/proj/.gitignore")" "the CRLF file is left byte-identical" || return 1
    assert_not_contains "$err" "does not gitignore tmp/" "a CRLF tmp/ line counts as ignored"
}
run_test "preflight (CFG-1116): a CRLF .gitignore that already has the line is not appended to" test_preflight_crlf_gitignore_not_duplicated

test_preflight_crlf_gitignore_append_keeps_ending() {
    _preflight_fixture
    echo '{"enabledMcpjsonServers":[]}' > "$PF/home/proj/.claude/settings.local.json"; echo x > "$PF/home/proj/CLAUDE.md"
    printf 'tmp/\r\nnode_modules/\r\n' > "$PF/home/proj/.gitignore"
    _pf_run >/dev/null
    assert_eq $'tmp/\r\nnode_modules/\r\ndocs/terminal-logs/\r\nx' "$(cat "$PF/home/proj/.gitignore"; echo x)" \
        "the appended line uses the file's CRLF ending (no mixed endings)" || return 1
    _pf_run >/dev/null
    assert_eq "1" "$(grep -c 'terminal-logs' "$PF/home/proj/.gitignore")" "a second launch does not duplicate it"
}
run_test "preflight (CFG-1116): appending to a CRLF .gitignore keeps CRLF and stays idempotent" test_preflight_crlf_gitignore_append_keeps_ending

test_afleet_calls_preflight() {
    assert_file_contains "$REPO_ROOT/setup/scripts/afleet.sh" 'afleet_project_preflight "$TARGET_DIR" "$TARGET_NAME"' "pre_launch_sync runs the preflight"
}
run_test "afleet.sh runs the preflight before launch" test_afleet_calls_preflight

# ── Hot-swap store by default (CFG-926a, the owner 2026-12-20 "should anyways be default") ──

_hs_stub() {   # a stand-in for cc-account-store.sh: $1 = exit code; prints a store path on success, records its args
    local f="$TEST_TMPDIR/store-$1.sh"
    printf '#!/usr/bin/env bash\necho "$*" > "%s/store-args"\n[ %s -eq 0 ] && echo /tmp/store-ok\nexit %s\n' "$TEST_TMPDIR" "$1" "$1" > "$f"
    echo "$f"
}

test_hotswap_store_default_ok() {
    local out rc=0 stub; stub=$(_hs_stub 0)
    out=$( (source "$SCRIPT"; afleet_hotswap_store default "$stub" sid-1 4242 "") 2>&1) || rc=$?
    assert_eq "0" "$rc" "default store set up: rc 0"
    assert_eq "/tmp/store-ok" "$out" "prints the store path"
    assert_eq "init sid-1 --owner 4242" "$(cat "$TEST_TMPDIR/store-args")" "init gets id and owner"
    (source "$SCRIPT"; afleet_hotswap_store default "$stub" sid-2 7 ultra) >/dev/null 2>&1
    assert_eq "init sid-2 --owner 7 --account ultra" "$(cat "$TEST_TMPDIR/store-args")" "an account reaches init"
}
run_test "afleet_hotswap_store: the default store is set up and its path printed" test_hotswap_store_default_ok

test_hotswap_store_default_fails_soft() {
    local out err rc=0 stub; stub=$(_hs_stub 2)
    out=$( (source "$SCRIPT"; afleet_hotswap_store default "$stub" sid-1 4242 "") 2>"$TEST_TMPDIR/err") || rc=$?
    err=$(cat "$TEST_TMPDIR/err")
    assert_eq "2" "$rc" "a default store that cannot be set up: rc 2 (launch goes on without it)"
    assert_eq "" "$out" "no store path"
    assert_contains "$err" "without a hot-swap" "says the session starts without one"
}
run_test "afleet_hotswap_store: a default store that fails never blocks the launch (native Windows, no cswap)" test_hotswap_store_default_fails_soft

test_hotswap_store_explicit_fails_hard() {
    local rc=0 stub; stub=$(_hs_stub 1)
    (source "$SCRIPT"; afleet_hotswap_store explicit "$stub" sid-1 4242 "") >/dev/null 2>&1 || rc=$?
    assert_eq "1" "$rc" "an explicit --hotswap that fails stays fatal"
}
run_test "afleet_hotswap_store: an explicit --hotswap that fails is fatal" test_hotswap_store_explicit_fails_hard

# ── afleet_continue_arg (CFG-1635): `--continue` only for a conversation this directory had in the last 30 min ──
# Moved here from cswap-launch.sh when `af --account` stopped using cswap session mode: an older transcript would
# reload a stale session, so `swap <acct>` in a plain terminal continues only what the user just left.
_transcript() {  # $1 config dir, $2 project dir, $3 touch -d spec — Claude Code's transcript dir for a cwd
    local enc="${2//[^a-zA-Z0-9]/-}"
    mkdir -p "$1/projects/$enc"; touch -d "$3" "$1/projects/$enc/conv.jsonl"
}

test_continue_arg_fresh_conversation() {
    local cfg="$TEST_TMPDIR/cfg-a" p="$TEST_TMPDIR/proj-a" out rc=0; mkdir -p "$p"
    _transcript "$cfg" "$p" "5 minutes ago"
    out=$( (source "$SCRIPT"; afleet_continue_arg "$p" "$cfg") 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq "0" "$rc" "rc 0"
    assert_eq "--continue" "$out" "a conversation from 5 min ago is continued"
    assert_eq "" "$(cat "$TEST_TMPDIR/err")" "silent when it continues"
}
run_test "afleet_continue_arg: a conversation from the last 30 min → --continue" test_continue_arg_fresh_conversation

test_continue_arg_stale_conversation() {
    local cfg="$TEST_TMPDIR/cfg-b" p="$TEST_TMPDIR/proj-b" out rc=0; mkdir -p "$p"
    _transcript "$cfg" "$p" "3 hours ago"
    out=$( (source "$SCRIPT"; afleet_continue_arg "$p" "$cfg") 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq "0" "$rc" "rc 0 (not continuing is not an error)"
    assert_eq "" "$out" "an old conversation is not resumed"
    assert_contains "$(cat "$TEST_TMPDIR/err")" "fresh" "says a fresh session starts"
    out=$( (source "$SCRIPT"; SWAP_CONTINUE_MAX_AGE_MIN=300 afleet_continue_arg "$p" "$cfg") 2>/dev/null)
    assert_eq "--continue" "$out" "SWAP_CONTINUE_MAX_AGE_MIN widens the window"
}
run_test "afleet_continue_arg: older than 30 min → nothing, one 'fresh' note; the window is tunable" test_continue_arg_stale_conversation

test_continue_arg_no_conversation() {
    local cfg="$TEST_TMPDIR/cfg-c" p="$TEST_TMPDIR/proj-c" out; mkdir -p "$p" "$cfg"
    out=$( (source "$SCRIPT"; afleet_continue_arg "$p" "$cfg") 2>/dev/null)
    assert_eq "" "$out" "no transcript dir → nothing"
    out=$( (source "$SCRIPT"; afleet_continue_arg "$p" "$TEST_TMPDIR/no-such-config") 2>/dev/null)
    assert_eq "" "$out" "no config dir at all → nothing, no error"
}
run_test "afleet_continue_arg: no conversation in this directory → nothing" test_continue_arg_no_conversation

# ── Summary ──────────────────────────────────────────────────────────────────

suite_summary
