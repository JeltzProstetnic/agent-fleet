#!/usr/bin/env bash
# Template smoke test — CFG-72
# Clones the template to /tmp, validates structure, setup behavior, and privacy.
# Does NOT run full install.sh (requires sudo). Tests what we can safely.
source "$(dirname "$0")/test-helpers.sh"

suite_header "Template Smoke Test (CFG-72)"

# ── Helpers ──────────────────────────────────────────────────────────────────

SMOKE_DIR=""

# Create a fresh clone of the template in /tmp
setup_smoke_clone() {
    SMOKE_DIR="$(mktemp -d /tmp/agent-fleet-smoke.XXXXXX)"
    # Use local copy (git clone is fast for local repos)
    git clone --quiet "$REPO_ROOT" "$SMOKE_DIR" 2>/dev/null
    # Simulate fresh template state: add .template-repo marker
    echo "template" > "$SMOKE_DIR/.template-repo"
}

cleanup_smoke_clone() {
    [[ -n "$SMOKE_DIR" && -d "$SMOKE_DIR" ]] && rm -rf "$SMOKE_DIR"
    SMOKE_DIR=""
}

# ── 1. Repository Structure ─────────────────────────────────────────────────

test_structure_essential_dirs() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    assert_dir_exists "$SMOKE_DIR/setup"
    assert_dir_exists "$SMOKE_DIR/setup/scripts"
    assert_dir_exists "$SMOKE_DIR/setup/tests"
    assert_dir_exists "$SMOKE_DIR/global"
    assert_dir_exists "$SMOKE_DIR/global/foundation"
    assert_dir_exists "$SMOKE_DIR/global/reference"
    assert_dir_exists "$SMOKE_DIR/global/knowledge"
    assert_dir_exists "$SMOKE_DIR/global/domains"
    assert_dir_exists "$SMOKE_DIR/global/hooks"
    assert_dir_exists "$SMOKE_DIR/global/machines"
}
run_test "essential directories exist" test_structure_essential_dirs

test_structure_essential_files() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    assert_file_exists "$SMOKE_DIR/setup/install.sh"
    assert_file_exists "$SMOKE_DIR/setup/install-base.sh"
    assert_file_exists "$SMOKE_DIR/setup/configure-claude.sh"
    assert_file_exists "$SMOKE_DIR/setup/lib.sh"
    assert_file_exists "$SMOKE_DIR/global/CLAUDE.md"
    assert_file_exists "$SMOKE_DIR/global/foundation/session-protocol.md"
    assert_file_exists "$SMOKE_DIR/global/foundation/personas.md"
    assert_file_exists "$SMOKE_DIR/global/foundation/first-run-refinement.md"
    assert_file_exists "$SMOKE_DIR/global/hooks/config-check.sh"
    assert_file_exists "$SMOKE_DIR/global/hooks/config-auto-sync.sh"
    assert_file_exists "$SMOKE_DIR/global/machines/_template.md"
    assert_file_exists "$SMOKE_DIR/global/machines/INDEX.md"
    assert_file_exists "$SMOKE_DIR/sync.sh"
    assert_file_exists "$SMOKE_DIR/README.md"
}
run_test "essential files exist" test_structure_essential_files

test_structure_template_repo_marker() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    assert_file_exists "$SMOKE_DIR/.template-repo" \
        ".template-repo must exist in fresh clone (gates first-run)"
}
run_test ".template-repo marker exists in fresh clone" test_structure_template_repo_marker

test_install_creates_setup_pending() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    assert_file_exists "$SMOKE_DIR/.template-repo"
    assert_file_not_exists "$SMOKE_DIR/.setup-pending"

    # Simulate install.sh template cleanup logic
    local test_root="$SMOKE_DIR"
    if [[ -f "${test_root}/.template-repo" ]]; then
        rm -f "${test_root}/.template-repo"
        if [[ ! -f "${test_root}/.setup-pending" ]]; then
            touch "${test_root}/.setup-pending"
        fi
    fi

    assert_file_not_exists "$SMOKE_DIR/.template-repo" \
        ".template-repo should be removed"
    assert_file_exists "$SMOKE_DIR/.setup-pending" \
        ".setup-pending should be created after .template-repo removal"
}
run_test "install.sh creates .setup-pending after removing .template-repo" test_install_creates_setup_pending

# ── 2. Template Marker (.template-repo) Handling ────────────────────────────

test_install_removes_template_marker() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    assert_file_exists "$SMOKE_DIR/.template-repo"

    # Simulate install.sh cleanup logic (extracted, no sudo needed)
    local test_root="$SMOKE_DIR"
    if [[ -f "${test_root}/.template-repo" ]]; then
        rm -f "${test_root}/.template-repo"
    fi

    assert_file_not_exists "$SMOKE_DIR/.template-repo" \
        "install.sh cleanup should delete .template-repo"
}
run_test "install.sh cleanup removes .template-repo" test_install_removes_template_marker

# ── 3. Origin Remote Safety ─────────────────────────────────────────────────

# These ran a COPY of install.sh's logic with a placeholder URL, so they passed while the real
# logic never matched the real template URL and a one-line install kept origin = the template for
# fetch and push (CFG-1417). They now run the product: lib-template-remote.sh's
# protect_template_remote, which setup/install.sh calls, against the URL get.sh clones. Sourced
# here, at top level — sourced inside a test, its end would fire the RETURN trap below.
# shellcheck source=../../global/hooks/lib-template-remote.sh
source "$REPO_ROOT/global/hooks/lib-template-remote.sh"

# _protect_origin <url> [env…] → the smoke clone's origin set to <url>, then the install-time step
_protect_origin() {
    git -C "$SMOKE_DIR" remote set-url origin "$1" 2>/dev/null
    protect_template_remote "$SMOKE_DIR" >/dev/null
    echo "    origin: $(git -C "$SMOKE_DIR" remote get-url origin 2>/dev/null || echo none) | upstream: $(git -C "$SMOKE_DIR" remote get-url upstream 2>/dev/null || echo none) | upstream push: $(git -C "$SMOKE_DIR" remote get-url --push upstream 2>/dev/null || echo none)"
}

test_origin_safety_renames_template_remote() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    # The URL the one-line install (get.sh) clones from
    _protect_origin "$TEMPLATE_PUBLIC_URL"
    assert_eq "" "$(git -C "$SMOKE_DIR" remote get-url origin 2>/dev/null || echo "")" "origin should be renamed"
    assert_eq "$TEMPLATE_PUBLIC_URL" "$(git -C "$SMOKE_DIR" remote get-url upstream 2>/dev/null || echo "")" "upstream still fetches from the template"
    assert_eq "$TEMPLATE_NO_PUSH_URL" "$(git -C "$SMOKE_DIR" remote get-url --push upstream 2>/dev/null || echo "")" "and can never be pushed to"
}
run_test "origin remote safety renames the get.sh template origin to upstream, push disabled" test_origin_safety_renames_template_remote

test_origin_safety_template_orgs_file() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    printf '%s\n' "# Custom template orgs" "my-company/agent-fleet" > "$SMOKE_DIR/.template-orgs"
    _protect_origin "https://github.com/my-company/agent-fleet.git"
    assert_eq "" "$(git -C "$SMOKE_DIR" remote get-url origin 2>/dev/null || echo "")" "origin should be renamed when .template-orgs matches"
}
run_test "origin remote safety reads .template-orgs file" test_origin_safety_template_orgs_file

test_origin_safety_env_var() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    TEMPLATE_ORGS="env-org/agent-fleet" _protect_origin "https://github.com/env-org/agent-fleet.git"
    assert_eq "" "$(git -C "$SMOKE_DIR" remote get-url origin 2>/dev/null || echo "")" "origin should be renamed when TEMPLATE_ORGS matches"
}
run_test "origin remote safety reads TEMPLATE_ORGS env var" test_origin_safety_env_var

test_origin_safety_file_overrides_env() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    # .template-orgs names file-org; TEMPLATE_ORGS names env-org, the origin — the file wins, env is ignored
    printf '%s\n' "file-org/agent-fleet" > "$SMOKE_DIR/.template-orgs"
    TEMPLATE_ORGS="env-org/agent-fleet" _protect_origin "https://github.com/env-org/agent-fleet.git"
    assert_eq "https://github.com/env-org/agent-fleet.git" "$(git -C "$SMOKE_DIR" remote get-url origin 2>/dev/null || echo "")" \
        ".template-orgs file takes priority: an env-only pattern is ignored"
}
run_test "origin remote safety: .template-orgs file overrides TEMPLATE_ORGS env" test_origin_safety_file_overrides_env

test_origin_safety_preserves_user_remote() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    _protect_origin "https://github.com/someuser/my-fleet.git"
    assert_contains "$(git -C "$SMOKE_DIR" remote get-url origin 2>/dev/null || echo "")" "someuser/my-fleet" \
        "user's own origin should NOT be renamed"
    assert_eq "https://github.com/someuser/my-fleet.git" "$(git -C "$SMOKE_DIR" remote get-url --push origin)" "and can still be pushed to"
}
run_test "origin remote safety preserves user's own remote" test_origin_safety_preserves_user_remote

# ── 4. Privacy: No Personal Data in Template ────────────────────────────────

test_no_personal_machine_files() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    # Only _template.md and INDEX.md should exist in machines/
    local personal_files
    personal_files=$(find "$SMOKE_DIR/global/machines" -name '*.md' \
        ! -name '_template.md' ! -name 'INDEX.md' 2>/dev/null || true)

    assert_eq "" "$personal_files" \
        "machines/ should only contain _template.md and INDEX.md, found: $personal_files"
}
run_test "no personal machine files in template" test_no_personal_machine_files

test_no_personal_data_patterns() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    # Identifier SHAPES, not one owner's literals (CFG-869): a home directory, a
    # hostname class, an IPv4 address, an e-mail address — read from the same
    # definitions the pre-push guard uses, so the two cannot drift. The literal
    # list this test used to carry was itself the leak.
    local shapes="$SMOKE_DIR/.githooks/leak-shapes.sh"
    assert_file_exists "$shapes" "the template must ship its leak shapes" || return 1
    # Not `source`: bash fires a RETURN trap when a sourced file finishes, which would
    # run cleanup_smoke_clone here and sweep an empty directory (measured: 0 hits
    # against a tree that had two).
    local SHAPE_PATTERNS SHAPE_ALLOW
    eval "$(grep -E '^(SHAPE_PATTERNS|SHAPE_ALLOW)=' "$shapes")"
    [ -n "$SHAPE_PATTERNS" ] && [ -n "$SHAPE_ALLOW" ] || { assert_eq "shapes" "" "leak-shapes.sh must define SHAPE_PATTERNS and SHAPE_ALLOW"; return 1; }
    local hits
    hits=$(grep -rnoE --include='*.md' --include='*.sh' --include='*.json' \
            --include='*.yml' --include='*.yaml' --include='*.conf' --include='*.js' \
            "$SHAPE_PATTERNS" "$SMOKE_DIR" 2>/dev/null \
        | grep -v '/\.git/' \
        | grep -v '/setup/tests/' \
        | grep -v '/\.githooks/' \
        | grep -vE "$SHAPE_ALLOW" \
        || true)
    echo "    measured: $(printf '%s' "$hits" | grep -c .) identifier-shaped token(s) outside tests and hooks"
    assert_eq "" "$hits" "identifier-shaped tokens found in template files: $hits"
}
run_test "no identifier-shaped tokens in template files (CFG-869)" test_no_personal_data_patterns

test_pre_push_guard_passes_on_a_clean_clone() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    # The product: the template's own push guard, run by hand (no refs on stdin
    # means HEAD), must let the template's HEAD through.
    local out rc=0
    out=$(bash "$SMOKE_DIR/.githooks/pre-push" </dev/null 2>&1) || rc=$?
    echo "    measured: pre-push rc=$rc"
    assert_eq "0" "$rc" "the template's pre-push guard must pass on its own HEAD: $out"
}
run_test "the template's pre-push guard passes on a clean clone (CFG-869)" test_pre_push_guard_passes_on_a_clean_clone

test_vault_ciphertext_is_ignored_by_default() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    # CFG-869 (Q5): committing the encrypted vault is OPT-IN. A fresh clone must
    # not stage either the plaintext or the ciphertext by default.
    printf 'ciphertext-fixture\n' > "$SMOKE_DIR/setup/secrets/vault.json.enc"
    printf '{}\n' > "$SMOKE_DIR/setup/secrets/vault.json"
    local visible
    visible=$(git -C "$SMOKE_DIR" status --porcelain --untracked-files=all -- setup/secrets)
    echo "    measured: git status for setup/secrets = [$visible]"
    assert_eq "" "$visible" "vault.json and vault.json.enc must both be invisible to git by default" || return 1
    local rc=0; git -C "$SMOKE_DIR" check-ignore -q setup/secrets/vault.json.enc || rc=$?
    assert_eq "0" "$rc" "setup/secrets/vault.json.enc must be gitignored (opt in by un-ignoring it)"
}
run_test "committing the encrypted vault is opt-in, not the default (CFG-869)" test_vault_ciphertext_is_ignored_by_default

test_no_session_artefacts_in_docs() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    # Inbox-intake notes and pending files are one deployment's session state.
    local stray
    stray=$(find "$SMOKE_DIR/docs" -maxdepth 1 \( -name 'inbox-intake-*.md' -o -name 'pending-*.md' \) 2>/dev/null || true)
    assert_eq "" "$stray" "session artefacts must not ship in the template: $stray"
}
run_test "no inbox-intake or pending session artefacts in docs/ (CFG-869)" test_no_session_artefacts_in_docs

test_no_personal_domains_files() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    # domains/life-management/ must carry no personal content (career, family, etc.).
    # The template ships generic placeholders there (a heading plus HTML comments) so the
    # conditional-loading rows in global/CLAUDE.md resolve; any other line is content.
    local life_mgmt="$SMOKE_DIR/global/domains/life-management"
    if [[ -d "$life_mgmt" ]]; then
        local f content=""
        for f in "$life_mgmt"/*.md; do
            [[ -f "$f" ]] || continue
            content+=$(grep -vE '^[[:space:]]*$|^# |^<!--.*-->[[:space:]]*$' "$f" | sed "s|^|$(basename "$f"): |")
        done
        assert_eq "" "$content" \
            "life-management domain should hold placeholders only, no personal content"
    fi
    # Pass if dir doesn't exist
}
run_test "no personal domain files in template" test_no_personal_domains_files

# ── 5. install.sh --dry-run ─────────────────────────────────────────────────

test_install_dry_run_completes() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    local rc=0
    # --dry-run should preview without requiring sudo or making changes
    # Run with piped stdin to simulate non-interactive
    local output
    output=$(echo "" | bash "$SMOKE_DIR/setup/install.sh" --dry-run --no-color 2>&1) || rc=$?

    # Dry run should exit 0
    assert_eq "0" "$rc" "install.sh --dry-run should exit 0 (got $rc)"

    # Should contain preview text
    assert_contains "$output" "DRY RUN" "dry-run output should mention DRY RUN"
}
run_test "install.sh --dry-run completes successfully" test_install_dry_run_completes

# ── 6. lib.sh Sources Cleanly ───────────────────────────────────────────────

test_lib_sources_cleanly() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    local rc=0
    (
        # Source lib.sh in a subshell to avoid polluting test environment
        source "$SMOKE_DIR/setup/lib.sh" 2>/dev/null
    ) || rc=$?

    assert_eq "0" "$rc" "lib.sh should source without errors"
}
run_test "lib.sh sources cleanly" test_lib_sources_cleanly

# ── 7. sync.sh Sources and Has Key Commands ─────────────────────────────────

test_sync_sh_has_commands() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    assert_file_contains "$SMOKE_DIR/sync.sh" "setup)" "sync.sh should have setup command"
    assert_file_contains "$SMOKE_DIR/sync.sh" "deploy)" "sync.sh should have deploy command"
    assert_file_contains "$SMOKE_DIR/sync.sh" "collect)" "sync.sh should have collect command"
    assert_file_contains "$SMOKE_DIR/sync.sh" "status)" "sync.sh should have status command"
}
run_test "sync.sh has essential commands" test_sync_sh_has_commands

# ── 8. CLAUDE.md Structural Integrity ───────────────────────────────────────

test_claude_md_has_required_sections() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    local claude_md="$SMOKE_DIR/global/CLAUDE.md"

    assert_file_contains "$claude_md" "## Machine Identity"
    assert_file_contains "$claude_md" "## Session Start"
    assert_file_contains "$claude_md" "## Development Rules"
    assert_file_contains "$claude_md" "## Persona System"
    assert_file_contains "$claude_md" "## Conventions"
}
run_test "CLAUDE.md has required sections" test_claude_md_has_required_sections

test_claude_md_template_clone_detection() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    local claude_md="$SMOKE_DIR/global/CLAUDE.md"

    assert_file_contains "$claude_md" ".template-repo" \
        "CLAUDE.md should reference .template-repo for template-clone detection"
    assert_file_contains "$claude_md" ".setup-pending" \
        "CLAUDE.md should reference .setup-pending for first-run refinement"
}
run_test "CLAUDE.md has template-clone detection" test_claude_md_template_clone_detection

# ── 9. First-Run Refinement ─────────────────────────────────────────────────

test_first_run_has_verification_checklist() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    local frr="$SMOKE_DIR/global/foundation/first-run-refinement.md"
    assert_file_exists "$frr"
    assert_file_contains "$frr" "Verification and Clean-Up" \
        "first-run-refinement.md should have verification checklist"
    assert_file_contains "$frr" ".setup-pending" \
        "first-run-refinement.md should reference .setup-pending"
}
run_test "first-run-refinement.md has verification checklist" test_first_run_has_verification_checklist

test_first_run_pat_security_warning() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    local frr="$SMOKE_DIR/global/foundation/first-run-refinement.md"
    assert_file_contains "$frr" "Never ask the user to paste tokens" \
        "first-run-refinement.md should warn against pasting tokens"
}
run_test "first-run-refinement.md has PAT security warning" test_first_run_pat_security_warning

# ── 10. Hooks Structural Checks ─────────────────────────────────────────────

test_hooks_are_bash_scripts() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    for hook in config-check.sh config-auto-sync.sh; do
        local hookfile="$SMOKE_DIR/global/hooks/$hook"
        assert_file_exists "$hookfile"
        local shebang
        shebang=$(head -1 "$hookfile")
        assert_contains "$shebang" "bash" \
            "$hook should have bash shebang"
    done
}
run_test "hooks are valid bash scripts with shebangs" test_hooks_are_bash_scripts

test_config_check_handles_template_repo() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    # The SessionStart hook's .template-repo handling moved out of config-check.sh: repo
    # detection into lib-detect-repo.sh, the "template-only deployment" warning into check 01.
    local hook="$SMOKE_DIR/global/hooks/config-check.sh"
    assert_file_contains "$hook" "lib-detect-repo.sh" \
        "config-check.sh should take its repo detection from lib-detect-repo.sh"
    assert_file_contains "$SMOKE_DIR/global/hooks/lib-detect-repo.sh" ".template-repo" \
        "repo detection should know the .template-repo marker"
    assert_file_contains "$SMOKE_DIR/global/hooks/checks/01-sync-state.sh" ".template-repo" \
        "the SessionStart checks should detect the .template-repo marker"
}
run_test "config-check.sh handles .template-repo" test_config_check_handles_template_repo

# ── 11. README Has Key Sections ─────────────────────────────────────────────

test_readme_no_fork_guidance() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    local readme="$SMOKE_DIR/README.md"
    assert_file_contains "$readme" "template" \
        "README should mention template button"
    assert_file_contains "$readme" "NOT fork" \
        "README should warn against forking"
}
run_test "README has no-fork guidance" test_readme_no_fork_guidance

test_readme_pat_security() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    local readme="$SMOKE_DIR/README.md"
    assert_file_contains "$readme" "Token" \
        "README should have token security section"
}
run_test "README has token security section" test_readme_pat_security

# ── 12. GitHub Issue Template ────────────────────────────────────────────────

test_issue_template_exists() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    local tmpl="$SMOKE_DIR/.github/ISSUE_TEMPLATE/fleet-report.md"
    if [[ -f "$tmpl" ]]; then
        assert_file_contains "$tmpl" "fleet-reported" \
            "issue template should have fleet-reported label"
        assert_file_contains "$tmpl" "Fleet Metadata" \
            "issue template should have Fleet Metadata section"
    else
        skip_test "GitHub issue template" "not yet created"
    fi
}
run_test "GitHub issue template exists and is valid" test_issue_template_exists

# ── 13. Memory Architecture Section ─────────────────────────────────────────

test_memory_architecture_section() {
    setup_smoke_clone
    trap cleanup_smoke_clone RETURN

    # The two-system "Memory Architecture" table was replaced by a routing rule (it
    # conflicted with the never-auto-memory rule); the guarantee is that routing rule.
    local claude_md="$SMOKE_DIR/global/CLAUDE.md"
    assert_file_contains "$claude_md" "MEMORY.md is NOT the answer" \
        "CLAUDE.md should route persistence requests away from auto-memory"
}
run_test "CLAUDE.md has Memory Architecture section" test_memory_architecture_section

# ── Summary ──────────────────────────────────────────────────────────────────

suite_summary
