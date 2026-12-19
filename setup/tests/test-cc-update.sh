#!/usr/bin/env bash
# Tests for setup/scripts/cc-update.sh — Claude Code update script
# TDD: tests written first, implementation makes them pass.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/test-helpers.sh"

CC_UPDATE="$REPO_ROOT/setup/scripts/cc-update.sh"

suite_header "cc-update.sh"

# ── Contract gate stub (CFG-1542 S2) ────────────────────────────────────────
# Phase 0.5 runs cc-update-gate.sh before anything is installed; the real gate needs podman, a candidate download and
# minutes. This suite tests the WRAPPER, so the gate is a stub found through CC_UPDATE_GATE (the env seam, same as
# CC_INSTALL_INVARIANTS / CC_CONFIGDIR_CLAUDEMD). Default: PASS for whatever version it is asked about. The gate's own
# verdicts live in test-cc-update-gate.sh. GATE_STUBS outlives TEST_TMPDIR (one dir per suite run).
GATE_STUBS="$(mktemp -d "${TMPDIR:-/tmp}/ccgate-stubs.XXXXXX")"
trap 'rm -rf "$GATE_STUBS"' EXIT
# make_gate_stub <file> <PASS|FAIL> [<detail after "<v>: ">] — prints a check line, logs its argv to $GATE_LOG when set,
# then the verdict for the version in argv[2]; exit 0 for PASS, 1 for FAIL
make_gate_stub() {
    local detail="${3:-}"
    cat > "$1" <<EOF
#!/usr/bin/env bash
[[ -n "\${GATE_LOG:-}" ]] && printf 'gate %s\n' "\$*" >> "\$GATE_LOG"
echo "GATE strings: OK (stub)"
if [[ "$2" == PASS ]]; then echo "CONTRACT_GATE PASS \$2"; exit 0; fi
echo "CONTRACT_GATE FAIL \$2: $detail"; exit 1
EOF
    chmod +x "$1"
}
make_gate_stub "$GATE_STUBS/pass.sh" PASS
export CC_UPDATE_GATE="$GATE_STUBS/pass.sh"
UPDATE_LOG_REL=".cc-mirror/mclaude/cc-update.log"

# ── Sandbox helper ──────────────────────────────────────────────────────────

# Creates a realistic cc-mirror sandbox structure in $HOME.
# After calling this, the sandbox looks like:
#   $HOME/.cc-mirror/mclaude/
#     npm/node_modules/@anthropic-ai/claude-code/
#       package.json   (version: 2.1.111)
#       cli.js         (dummy executable)
#     variant.json
#     tweakcc/config.json
#   $HOME/.local/bin/
#     mclaude          (launcher with exec node ... cli.js)
create_cc_mirror_sandbox() {
    local version="${1:-2.1.111}"
    local mirror_root="$HOME/.cc-mirror/mclaude"
    local pkg_dir="$mirror_root/npm/node_modules/@anthropic-ai/claude-code"

    mkdir -p "$pkg_dir/bin"
    mkdir -p "$mirror_root/tweakcc"
    mkdir -p "$HOME/.local/bin"

    # package.json
    cat > "$pkg_dir/package.json" << PKGEOF
{
  "name": "@anthropic-ai/claude-code",
  "version": "$version"
}
PKGEOF

    # cli.js — dummy legacy entry point
    cat > "$pkg_dir/cli.js" << 'CLIEOF'
#!/usr/bin/env node
console.log("2.1.111 (Claude Code)");
CLIEOF
    chmod +x "$pkg_dir/cli.js"

    # variant.json
    cat > "$mirror_root/variant.json" << VAREOF
{
  "name": "mclaude",
  "provider": "mirror",
  "binaryPath": "$pkg_dir/cli.js",
  "configDir": "$mirror_root/config",
  "tweakDir": "$mirror_root/tweakcc",
  "installType": "npm",
  "npmDir": "$mirror_root/npm",
  "npmPackage": "@anthropic-ai/claude-code",
  "npmVersion": "$version",
  "updatedAt": "2026-01-01T00:00:00.000Z"
}
VAREOF

    # tweakcc config
    cat > "$mirror_root/tweakcc/config.json" << 'TWEOF'
{
  "patches": []
}
TWEOF

    # Launcher script
    cat > "$HOME/.local/bin/mclaude" << LAUNCHEOF
#!/usr/bin/env bash
set -euo pipefail
export CLAUDE_CONFIG_DIR="$mirror_root/config"
export TWEAKCC_CONFIG_DIR="$mirror_root/tweakcc"
# Run Claude Code
exec node "$pkg_dir/cli.js" "\$@"
LAUNCHEOF
    chmod +x "$HOME/.local/bin/mclaude"
}

# Add a native binary entry point (bin/claude.exe) to the sandbox.
# Simulates a post-2.2 package that ships a native binary.
add_native_binary() {
    local pkg_dir="$HOME/.cc-mirror/mclaude/npm/node_modules/@anthropic-ai/claude-code"
    cat > "$pkg_dir/bin/claude.exe" << 'BINEOF'
#!/bin/sh
echo "claude native binary stub"
BINEOF
    chmod +x "$pkg_dir/bin/claude.exe"
}

# Add bin/claude (no .exe) to simulate a Linux native binary
add_native_binary_linux() {
    local pkg_dir="$HOME/.cc-mirror/mclaude/npm/node_modules/@anthropic-ai/claude-code"
    cat > "$pkg_dir/bin/claude" << 'BINEOF'
#!/bin/sh
echo "claude native binary stub"
BINEOF
    chmod +x "$pkg_dir/bin/claude"
}

# Install a mock npm binary that simulates a successful install by
# updating package.json to the target version and optionally adding a native binary.
# This gets called BY the script during Phase 2, not before.
setup_mock_npm() {
    local target_version="$1"
    local add_binary="${2:-true}"
    local pkg_dir="$HOME/.cc-mirror/mclaude/npm/node_modules/@anthropic-ai/claude-code"

    mkdir -p "$TEST_TMPDIR/mockbin"
    cat > "$TEST_TMPDIR/mockbin/npm" << NPMEOF
#!/bin/sh
# Mock npm: update package.json to target version
cat > "$pkg_dir/package.json" << INNER
{
  "name": "@anthropic-ai/claude-code",
  "version": "$target_version"
}
INNER
NPMEOF
    if [[ "$add_binary" == "true" ]]; then
        cat >> "$TEST_TMPDIR/mockbin/npm" << NPMEOF2
# Add native binary
mkdir -p "$pkg_dir/bin"
printf '#!/bin/sh\necho "%s (Claude Code)"\n' "$target_version" > "$pkg_dir/bin/claude.exe"
chmod +x "$pkg_dir/bin/claude.exe"
NPMEOF2
    fi
    chmod +x "$TEST_TMPDIR/mockbin/npm"
    export PATH="$TEST_TMPDIR/mockbin:$PATH"
}

# ══════════════════════════════════════════════════════════════════════════════
# TEST 1: Refuses to run inside Claude Code
# ══════════════════════════════════════════════════════════════════════════════

test_refuses_inside_cc() {
    create_cc_mirror_sandbox

    export CLAUDE_CONFIG_DIR="$HOME/.cc-mirror/mclaude/config"
    local output rc=0
    output=$(bash "$CC_UPDATE" --skip-npm 2>&1) || rc=$?

    assert_neq "0" "$rc" "should exit non-zero when CLAUDE_CONFIG_DIR is set"
    assert_contains "$output" "inside" "should mention running inside CC"
}
run_test "refuses to run inside Claude Code" test_refuses_inside_cc

# ══════════════════════════════════════════════════════════════════════════════
# TEST 2: Detects current version from package.json
# ══════════════════════════════════════════════════════════════════════════════

test_detects_current_version() {
    create_cc_mirror_sandbox "2.1.111"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true

    local output
    output=$(bash "$CC_UPDATE" --dry-run --skip-npm 2>&1) || true

    assert_contains "$output" "2.1.111" "should detect and display current version"
}
run_test "detects current version from package.json" test_detects_current_version

# ══════════════════════════════════════════════════════════════════════════════
# TEST 3: Dry run makes no changes
# ══════════════════════════════════════════════════════════════════════════════

test_dry_run_no_changes() {
    create_cc_mirror_sandbox "2.1.111"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true

    # Snapshot files before
    local launcher_before variant_before pkg_before
    launcher_before=$(cat "$HOME/.local/bin/mclaude")
    variant_before=$(cat "$HOME/.cc-mirror/mclaude/variant.json")
    pkg_before=$(cat "$HOME/.cc-mirror/mclaude/npm/node_modules/@anthropic-ai/claude-code/package.json")

    local output
    output=$(bash "$CC_UPDATE" --dry-run --version 2.2.0 --skip-npm 2>&1) || true

    # All files unchanged
    local launcher_after variant_after pkg_after
    launcher_after=$(cat "$HOME/.local/bin/mclaude")
    variant_after=$(cat "$HOME/.cc-mirror/mclaude/variant.json")
    pkg_after=$(cat "$HOME/.cc-mirror/mclaude/npm/node_modules/@anthropic-ai/claude-code/package.json")

    assert_eq "$launcher_before" "$launcher_after" "launcher unchanged in dry run"
    assert_eq "$variant_before" "$variant_after" "variant.json unchanged in dry run"
    assert_eq "$pkg_before" "$pkg_after" "package.json unchanged in dry run"
    assert_contains "$output" "dry" "should indicate dry run mode"
}
run_test "dry run makes no changes" test_dry_run_no_changes

# ══════════════════════════════════════════════════════════════════════════════
# TEST 4: Creates backups before updating
# ══════════════════════════════════════════════════════════════════════════════

test_creates_backups() {
    create_cc_mirror_sandbox "2.1.111"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true

    setup_mock_npm "2.2.0"

    bash "$CC_UPDATE" --version 2.2.0 2>&1 || true

    assert_file_exists "$HOME/.local/bin/mclaude-backup-2.1.111" \
        "launcher backup should exist with version suffix"
    assert_file_exists "$HOME/.cc-mirror/mclaude/variant.json-backup-2.1.111" \
        "variant.json backup should exist with version suffix"
}
run_test "creates backups with version suffix" test_creates_backups

# ══════════════════════════════════════════════════════════════════════════════
# TEST 5: Detects native binary (bin/claude.exe)
# ══════════════════════════════════════════════════════════════════════════════

test_detects_native_binary() {
    create_cc_mirror_sandbox "2.1.111"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    add_native_binary

    local output
    output=$(bash "$CC_UPDATE" --dry-run --version 2.2.0 2>&1) || true

    assert_contains "$output" "claude.exe" "should detect bin/claude.exe"
}
run_test "detects native binary (bin/claude.exe)" test_detects_native_binary

# ══════════════════════════════════════════════════════════════════════════════
# TEST 6: Detects legacy cli.js entry point
# ══════════════════════════════════════════════════════════════════════════════

test_detects_legacy_cli() {
    create_cc_mirror_sandbox "2.1.111"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true

    local output
    output=$(bash "$CC_UPDATE" --dry-run --version 2.2.0 2>&1) || true

    assert_contains "$output" "cli.js" "should detect cli.js as legacy entry point"
}
run_test "detects legacy cli.js entry point" test_detects_legacy_cli

# ══════════════════════════════════════════════════════════════════════════════
# TEST 7: Updates launcher exec line to native binary
# ══════════════════════════════════════════════════════════════════════════════

test_updates_launcher_exec_line() {
    create_cc_mirror_sandbox "2.1.111"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true

    setup_mock_npm "2.2.0"

    bash "$CC_UPDATE" --version 2.2.0 2>&1 || true

    local launcher="$HOME/.local/bin/mclaude"
    local last_line
    last_line=$(tail -1 "$launcher")

    # Last line should now exec the native binary, not node + cli.js
    assert_contains "$last_line" "claude.exe" "last line should reference claude.exe"
    assert_contains "$last_line" "exec" "last line should still use exec"
    assert_not_contains "$last_line" "cli.js" "last line should NOT reference cli.js"
}
run_test "updates launcher exec line to native binary" test_updates_launcher_exec_line

# ══════════════════════════════════════════════════════════════════════════════
# TEST 8: Launcher preserves header (everything before exec line)
# ══════════════════════════════════════════════════════════════════════════════

test_launcher_preserves_header() {
    create_cc_mirror_sandbox "2.1.111"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true

    local launcher="$HOME/.local/bin/mclaude"
    local header_before
    header_before=$(head -n -1 "$launcher")

    setup_mock_npm "2.2.0"

    bash "$CC_UPDATE" --version 2.2.0 2>&1 || true

    local header_after
    header_after=$(head -n -1 "$launcher")

    assert_eq "$header_before" "$header_after" "launcher header should be preserved"
}
run_test "launcher preserves header (before exec line)" test_launcher_preserves_header

# ══════════════════════════════════════════════════════════════════════════════
# TEST 9: Updates variant.json fields
# ══════════════════════════════════════════════════════════════════════════════

test_updates_variant_json() {
    create_cc_mirror_sandbox "2.1.111"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true

    setup_mock_npm "2.2.0"

    bash "$CC_UPDATE" --version 2.2.0 2>&1 || true

    local variant="$HOME/.cc-mirror/mclaude/variant.json"
    assert_file_contains "$variant" '"npmVersion"' "variant.json should have npmVersion"
    assert_file_contains "$variant" '2.2.0' "variant.json should contain new version"
    assert_file_contains "$variant" 'claude.exe' "variant.json binaryPath should reference native binary"
    assert_file_not_contains "$variant" '2.1.111' "variant.json should not contain old version"
}
run_test "updates variant.json (binaryPath, npmVersion)" test_updates_variant_json

# ══════════════════════════════════════════════════════════════════════════════
# TEST 10: Rollback instructions shown in output
# ══════════════════════════════════════════════════════════════════════════════

test_rollback_instructions_shown() {
    create_cc_mirror_sandbox "2.1.111"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true

    setup_mock_npm "2.2.0"

    local output
    output=$(bash "$CC_UPDATE" --version 2.2.0 2>&1) || true

    assert_contains "$output" "Rollback" "output should contain rollback instructions"
    assert_contains "$output" "2.1.111" "rollback should reference the old version"
}
run_test "rollback instructions shown in output" test_rollback_instructions_shown

# Owner decision 2026-12-16: next steps name the user's own launcher and config project, ask for an
# after-update check there, and never mention mclaude, hook checks or variant.json.
test_next_steps_user_facing() {
    create_cc_mirror_sandbox "2.1.111"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    setup_mock_npm "2.2.0"
    local output steps cfgname
    output=$(bash "$CC_UPDATE" --version 2.2.0 2>&1) || true
    cfgname="$(basename "$(cd "$(dirname "$CC_UPDATE")/../.." && pwd)")"
    steps="$(printf '%s\n' "$output" | sed -n '/^Next steps:/,/^Rollback:/p')"
    echo "next-steps block: $steps"
    assert_contains "$steps" "af $cfgname" "next steps must start the fleet in the config project" || return 1
    assert_contains "$steps" "after-update check" "next steps must ask for an after-update check" || return 1
    [[ "$steps" != *mclaude* ]] || { echo "FAIL: mentions mclaude"; return 1; }
    [[ "$steps" != *variant.json* ]] || { echo "FAIL: mentions variant.json"; return 1; }
    [[ "$steps" != *hooks* ]] || { echo "FAIL: asks the user to check hooks"; return 1; }
}
run_test "next steps are user-facing (af <cfg project>, after-update check)" test_next_steps_user_facing

# ══════════════════════════════════════════════════════════════════════════════
# TEST 11: --skip-npm skips the npm install step
# ══════════════════════════════════════════════════════════════════════════════

test_skip_npm_flag() {
    create_cc_mirror_sandbox "2.1.111"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true

    # Override npm to track whether it was called
    local npm_marker="$TEST_TMPDIR/npm_was_called"
    export PATH="$TEST_TMPDIR/mockbin:$PATH"
    mkdir -p "$TEST_TMPDIR/mockbin"
    cat > "$TEST_TMPDIR/mockbin/npm" << NPMEOF
#!/bin/sh
touch "$npm_marker"
NPMEOF
    chmod +x "$TEST_TMPDIR/mockbin/npm"

    bash "$CC_UPDATE" --skip-npm --dry-run --version 2.2.0 2>&1 || true

    assert_file_not_exists "$npm_marker" "npm should not be called with --skip-npm"
}
run_test "--skip-npm skips npm install" test_skip_npm_flag

# ══════════════════════════════════════════════════════════════════════════════
# TEST 12: Already up to date exits cleanly
# ══════════════════════════════════════════════════════════════════════════════

test_already_up_to_date() {
    create_cc_mirror_sandbox "2.2.0"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true

    local output rc=0
    output=$(bash "$CC_UPDATE" --skip-npm --version 2.2.0 2>&1) || rc=$?

    assert_eq "0" "$rc" "should exit 0 when already up to date"
    assert_contains "$output" "up to date" "should indicate already up to date"
}
run_test "already up to date exits 0 with message" test_already_up_to_date

# ══════════════════════════════════════════════════════════════════════════════
# TEST 13: claudeOrig pin is rewritten to the installed version (added 2026-09-23)
# ══════════════════════════════════════════════════════════════════════════════
# Measured 2026-09-23: claudeOrig had read `…@2.1.1` since 2026-02-09 in every backup —
# cc-update.sh never touched it — so a cc-mirror re-provision reinstalled 2.1.1 over
# 2.1.274 deterministically. The pin must follow every verified update.

test_rewrites_claude_orig_pin() {
    create_cc_mirror_sandbox "2.1.111"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    python3 - "$HOME/.cc-mirror/mclaude/variant.json" <<'PY'
import json, sys
p = sys.argv[1]; d = json.load(open(p))
d["claudeOrig"] = "npm:@anthropic-ai/claude-code@2.1.1"
open(p, "w").write(json.dumps(d, indent=2) + "\n")
PY
    setup_mock_npm "2.2.0"
    bash "$CC_UPDATE" --version 2.2.0 2>&1 || true
    local orig
    orig=$(grep -o '"claudeOrig": *"[^"]*"' "$HOME/.cc-mirror/mclaude/variant.json" || echo "<absent>")
    echo "    measured claudeOrig after update: [$orig]"
    assert_contains "$orig" "@2.2.0" "claudeOrig must carry the installed version" || return 1
    assert_not_contains "$orig" "2.1.1" "the creation-time pin must be gone"
}
run_test "rewrites variant.json claudeOrig to the installed version" test_rewrites_claude_orig_pin

# ══════════════════════════════════════════════════════════════════════════════
# TEST 14: update-checker is wired into the launcher when the fleet repo exists
# ══════════════════════════════════════════════════════════════════════════════
# Measured 2026-09-23: the live launcher contained ZERO references to update-checker.sh
# and its daily marker read 2026-02-09 — the checker had never run. Test 8 proves the
# header is untouched when no repo exists under $HOME; this proves the wiring when it does.

test_wires_update_checker_when_repo_present() {
    create_cc_mirror_sandbox "2.1.111"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    mkdir -p "$HOME/cfg-agent-fleet/setup/scripts"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$HOME/cfg-agent-fleet/setup/scripts/update-checker.sh"
    setup_mock_npm "2.2.0"
    bash "$CC_UPDATE" --version 2.2.0 2>&1 || true
    local launcher="$HOME/.local/bin/mclaude" line_no exec_no
    line_no=$(grep -n 'update-checker.sh' "$launcher" | head -1 | cut -d: -f1 || true)
    exec_no=$(grep -n '^exec ' "$launcher" | tail -1 | cut -d: -f1 || true)
    echo "    measured: update-checker at line ${line_no:-<none>}, exec at line ${exec_no:-<none>}"
    [[ -n "$line_no" ]] || { echo "    launcher does not invoke update-checker.sh" >&2; return 1; }
    [[ "$line_no" -lt "$exec_no" ]] || { echo "    update-checker must run BEFORE exec" >&2; return 1; }
    assert_contains "$(tail -1 "$launcher")" "exec" "exec must remain the last line" || return 1
    # A second update on the SAME install must not wire it twice
    setup_mock_npm "2.3.0"
    bash "$CC_UPDATE" --version 2.3.0 >/dev/null 2>&1 || true
    echo "    measured after second update: $(grep -c 'update-checker.sh' "$launcher") invocation line(s), exec target $(tail -1 "$launcher" | cut -c1-60)"
    assert_eq "1" "$(grep -c 'update-checker.sh' "$launcher")" "wiring must be idempotent (one invocation line)"
}
run_test "wires update-checker.sh into the launcher before exec (idempotent)" test_wires_update_checker_when_repo_present

# ══════════════════════════════════════════════════════════════════════════════

# ── Native-layout sandbox (Deck / NUC: no npm/ tree, one binary) ─────────────

create_native_sandbox() {
    local version="${1:-2.1.113}"
    local mirror_root="$HOME/.cc-mirror/mclaude"
    mkdir -p "$mirror_root/native" "$mirror_root/tweakcc" "$HOME/.local/bin"
    printf '#!/bin/sh\necho "%s (Claude Code)"\n' "$version" > "$mirror_root/native/claude"
    chmod +x "$mirror_root/native/claude"
    cat > "$mirror_root/variant.json" << VAREOF
{
  "name": "mclaude",
  "provider": "mirror",
  "binaryPath": "$mirror_root/native/claude",
  "configDir": "$mirror_root/config",
  "tweakDir": "$mirror_root/tweakcc",
  "installType": "native",
  "claudeOrig": "native:$version",
  "updatedAt": "2026-01-01T00:00:00.000Z"
}
VAREOF
    printf '{\n  "patches": []\n}\n' > "$mirror_root/tweakcc/config.json"
    cat > "$HOME/.local/bin/mclaude" << LAUNCHEOF
#!/usr/bin/env bash
set -euo pipefail
export CLAUDE_CONFIG_DIR="$mirror_root/config"
exec "$mirror_root/native/claude" "\$@"
LAUNCHEOF
    chmod +x "$HOME/.local/bin/mclaude"
}

# A stand-in for the ELF shipped in the npm tarball: reports <version> on --version.
make_stub_binary() {  # <path> <version>
    printf '#!/bin/sh\necho "%s (Claude Code)"\n' "$2" > "$1"
    chmod +x "$1"
}

# ══════════════════════════════════════════════════════════════════════════════
# TEST 15: --via binary refuses without a usable source binary
# ══════════════════════════════════════════════════════════════════════════════
# The binary road exists because BOTH Decks have no node and no npx on PATH
# (measured 2026-09-23: `bash -lc 'command -v node'` empty on deck and deck2),
# so the --via cc-mirror road cannot run there at all.

test_binary_requires_source() {
    create_native_sandbox "2.1.113"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    local out rc=0
    out=$(bash "$CC_UPDATE" --via binary --version 2.1.280 2>&1) || rc=$?
    echo "    measured rc=$rc out=$(printf '%s' "$out" | tail -1 | cut -c1-90)"
    [[ "$rc" -ne 0 ]] || { echo "    must refuse when --binary is absent" >&2; return 1; }
    assert_contains "$out" "--binary" "the error must name the missing flag" || return 1

    rc=0
    out=$(bash "$CC_UPDATE" --via binary --binary "$TEST_TMPDIR/does-not-exist" --version 2.1.280 2>&1) || rc=$?
    echo "    measured rc=$rc for a nonexistent path"
    [[ "$rc" -ne 0 ]] || { echo "    must refuse a nonexistent --binary path" >&2; return 1; }
    assert_contains "$(cat "$HOME/.cc-mirror/mclaude/native/claude")" "2.1.113" "the installed binary must be untouched"
}
run_test "--via binary refuses without a usable source binary" test_binary_requires_source

# ══════════════════════════════════════════════════════════════════════════════
# TEST 16: --via binary VERIFIES the source before swapping
# ══════════════════════════════════════════════════════════════════════════════
# Handover 2026-09-23 step 4: "chmod +x then ./claude.new --version must print the
# intended version. Abort if not." A swap-then-check would leave a Deck dead.

test_binary_verifies_before_swap() {
    create_native_sandbox "2.1.113"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    make_stub_binary "$TEST_TMPDIR/claude.new" "2.1.99"   # WRONG version on purpose
    local out rc=0
    out=$(bash "$CC_UPDATE" --via binary --binary "$TEST_TMPDIR/claude.new" --version 2.1.280 2>&1) || rc=$?
    local installed; installed=$("$HOME/.cc-mirror/mclaude/native/claude")
    echo "    measured rc=$rc, installed binary still reports: $installed"
    [[ "$rc" -ne 0 ]] || { echo "    must refuse a source that reports the wrong version" >&2; return 1; }
    assert_contains "$out" "2.1.99" "the error must print what the source actually reported" || return 1
    assert_contains "$installed" "2.1.113" "the old binary must still be in place (no swap)"
}
run_test "--via binary verifies the source version before swapping" test_binary_verifies_before_swap

# ══════════════════════════════════════════════════════════════════════════════
# TEST 17: --via binary installs, rewires the launcher and re-pins variant.json
# ══════════════════════════════════════════════════════════════════════════════

test_binary_happy_path() {
    create_native_sandbox "2.1.113"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    make_stub_binary "$TEST_TMPDIR/claude.new" "2.1.280"
    bash "$CC_UPDATE" --via binary --binary "$TEST_TMPDIR/claude.new" --version 2.1.280 >/dev/null 2>&1 || true
    local native="$HOME/.cc-mirror/mclaude/native/claude"
    local reported; reported=$("$native" 2>/dev/null || echo "<dead>")
    local orig; orig=$(grep -o '"claudeOrig": *"[^"]*"' "$HOME/.cc-mirror/mclaude/variant.json" || echo "<absent>")
    local execline; execline=$(tail -1 "$HOME/.local/bin/mclaude")
    echo "    measured installed=[$reported] claudeOrig=[$orig] exec=[$(printf '%s' "$execline" | cut -c1-70)]"
    assert_contains "$reported" "2.1.280" "the installed binary must report the target" || return 1
    assert_contains "$orig" "native:2.1.280" "claudeOrig must be re-pinned to the installed version" || return 1
    assert_contains "$execline" "native/claude" "the launcher must exec the native binary" || return 1
    assert_not_contains "$execline" "exec node" "a native install must not be exec'd through node"
}
run_test "--via binary installs, rewires launcher, re-pins variant.json" test_binary_happy_path

# ══════════════════════════════════════════════════════════════════════════════
# TEST 18: the replaced binary is backed up (a Deck must be recoverable)
# ══════════════════════════════════════════════════════════════════════════════

test_binary_backs_up_old() {
    create_native_sandbox "2.1.113"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    make_stub_binary "$TEST_TMPDIR/claude.new" "2.1.280"
    bash "$CC_UPDATE" --via binary --binary "$TEST_TMPDIR/claude.new" --version 2.1.280 >/dev/null 2>&1 || true
    local backup; backup=$(ls -d "$HOME/.cc-mirror/mclaude/native"* 2>/dev/null | grep -v '/native$' | head -1 || true)
    echo "    measured backup dir: ${backup:-<none>}"
    [[ -n "$backup" ]] || { echo "    no native/ backup was taken" >&2; return 1; }
    assert_contains "$("$backup/claude" 2>/dev/null || echo '<dead>')" "2.1.113" "the backup must hold the PREVIOUS binary"
}
run_test "--via binary backs up the replaced binary" test_binary_backs_up_old

# ══════════════════════════════════════════════════════════════════════════════
# TEST 19: --via auto picks the binary road when a source binary is supplied
# ══════════════════════════════════════════════════════════════════════════════
# A node-less Deck must never be routed to `npx -y cc-mirror` — there is no npx.

test_auto_prefers_binary_when_supplied() {
    create_native_sandbox "2.1.113"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    make_stub_binary "$TEST_TMPDIR/claude.new" "2.1.280"
    local out
    out=$(bash "$CC_UPDATE" --binary "$TEST_TMPDIR/claude.new" --version 2.1.280 --dry-run 2>&1 || true)
    echo "    measured: $(printf '%s' "$out" | grep -iE 'via|installer' | head -2 | tr '\n' ' ' | cut -c1-110)"
    assert_contains "$out" "via binary" "auto must resolve to the binary road when --binary is given" || return 1
    assert_not_contains "$out" "npx" "a node-less machine must not be routed through npx"
}
run_test "--via auto prefers the binary road when --binary is supplied" test_auto_prefers_binary_when_supplied

# ══════════════════════════════════════════════════════════════════════════════
# TEST 20: a FOREIGN update-checker reference must not block the fleet's wiring
# ══════════════════════════════════════════════════════════════════════════════
# MEASURED on deck2, 2026-09-23: its launcher carried a cc-mirror-generated block calling
# ~/.cc-mirror/mclaude/scripts/update-checker.sh. The old guard tested for the bare string
# "update-checker.sh", matched that foreign line, and concluded "already wired" — so the
# FLEET checker was never installed. The foreign one cannot fire on that machine either
# (it reads the version through `node -e` from an npm/ tree a native layout does not have,
# and deck2 has no node on PATH), and it prints `npm update` as the remedy. Net effect:
# deck2 silently fell 142 releases behind while looking correctly wired.

test_foreign_update_checker_does_not_block_wiring() {
    create_cc_mirror_sandbox "2.1.111"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    mkdir -p "$HOME/cfg-agent-fleet/setup/scripts"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$HOME/cfg-agent-fleet/setup/scripts/update-checker.sh"
    # A foreign checker, wired above the exec line exactly as cc-mirror leaves it.
    local launcher="$HOME/.local/bin/mclaude" n
    n=$(grep -n '^exec ' "$launcher" | tail -1 | cut -d: -f1)
    { head -n $((n - 1)) "$launcher"
      printf '%s\n' 'if [[ -x "$HOME/.cc-mirror/mclaude/scripts/update-checker.sh" ]]; then'
      printf '%s\n' '  "$HOME/.cc-mirror/mclaude/scripts/update-checker.sh" || true'
      printf '%s\n' 'fi'
      tail -n +"$n" "$launcher"; } > "$launcher.tmp"
    mv "$launcher.tmp" "$launcher"; chmod +x "$launcher"

    setup_mock_npm "2.2.0"
    bash "$CC_UPDATE" --version 2.2.0 >/dev/null 2>&1 || true
    local fleet_lines; fleet_lines=$(grep -c 'CONFIG_REPO' "$launcher" || true)
    echo "    measured: fleet block lines=${fleet_lines:-0}, foreign lines=$(grep -c 'cc-mirror/mclaude/scripts/update-checker' "$launcher" || true)"
    [[ "${fleet_lines:-0}" -ge 1 ]] || { echo "    the fleet checker was NOT wired (foreign reference masked it)" >&2; return 1; }

    # And still idempotent: a second update must not add a second fleet block.
    setup_mock_npm "2.3.0"
    bash "$CC_UPDATE" --version 2.3.0 >/dev/null 2>&1 || true
    echo "    measured after second update: fleet block lines=$(grep -c 'CONFIG_REPO' "$launcher" || true)"
    assert_eq "$fleet_lines" "$(grep -c 'CONFIG_REPO' "$launcher" || true)" "wiring must stay idempotent"
}
run_test "a foreign update-checker reference does not block the fleet wiring" test_foreign_update_checker_does_not_block_wiring

# ══════════════════════════════════════════════════════════════════════════════
# TEST 21: an already-up-to-date install still gets the fleet checker wired
# ══════════════════════════════════════════════════════════════════════════════
# deck2 was AT the target version with no fleet checker. If "already up to date" exits
# before the wiring, the one machine that most needs the nag is the one that never gets it.

test_up_to_date_still_wires_checker() {
    create_cc_mirror_sandbox "2.2.0"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    mkdir -p "$HOME/cfg-agent-fleet/setup/scripts"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$HOME/cfg-agent-fleet/setup/scripts/update-checker.sh"
    local launcher="$HOME/.local/bin/mclaude"
    local before; before=$(grep -c 'CONFIG_REPO' "$launcher" || true)
    local out; out=$(bash "$CC_UPDATE" --version 2.2.0 2>&1 || true)
    local after; after=$(grep -c 'CONFIG_REPO' "$launcher" || true)
    echo "    measured: up-to-date path, fleet block lines ${before:-0} → ${after:-0}"
    assert_contains "$out" "Already up to date" "this must be the up-to-date path" || return 1
    [[ "${after:-0}" -ge 1 ]] || { echo "    an up-to-date install was left unwired" >&2; return 1; }
    assert_contains "$(tail -1 "$launcher")" "exec" "exec must remain the last line"
}
run_test "an already-up-to-date install still gets the checker wired" test_up_to_date_still_wires_checker

# ══════════════════════════════════════════════════════════════════════════════
# CFG-1545: the config-dir CLAUDE.md import rides on every update to >= 2.1.347
# ══════════════════════════════════════════════════════════════════════════════
# Claude Code >= 2.1.347 stops reading ~/.claude/CLAUDE.md (and ~/.claude/rules) when CLAUDE_CONFIG_DIR
# is set — every fleet rule would silently vanish. cc-update.sh runs cc-configdir-claudemd.sh ensure
# AFTER the installed version is verified and BEFORE the post-condition (Phase 8.5), and the helper
# writes nothing for a target below 2.1.347 (a config-dir CLAUDE.md on 2.1.280 is unmeasured for
# projects under $HOME). An ensure that fails rolls the update back: exit 0 must mean "rules load".

CONFIGDIR_FILE_REL=".cc-mirror/mclaude/config/CLAUDE.md"

test_update_to_348_writes_the_configdir_claudemd() {
    create_cc_mirror_sandbox "2.1.280"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    setup_mock_npm "2.1.348"
    local out; out=$(bash "$CC_UPDATE" --version 2.1.348 2>&1 || true)
    local f="$HOME/$CONFIGDIR_FILE_REL"
    echo "    measured: $(printf '%s\n' "$out" | grep -E 'Phase 8.5|WRITTEN' | head -2 | tr '\n' ';' | cut -c1-220)"
    assert_file_exists "$f" "the config-dir CLAUDE.md exists after an update to 2.1.348" || return 1
    assert_file_contains "$f" '^@~/.claude/CLAUDE.md$' "it imports the global"
    assert_contains "$out" "Update complete" "the update still completes"
    local n_install n_ensure n_post
    n_install=$(printf '%s\n' "$out" | grep -n 'Phase 3:' | head -1 | cut -d: -f1)
    n_ensure=$(printf '%s\n' "$out" | grep -n 'Phase 8.5:' | head -1 | cut -d: -f1)
    n_post=$(printf '%s\n' "$out" | grep -n 'Phase 9:' | head -1 | cut -d: -f1)
    echo "    measured line order: verified install=$n_install ensure=${n_ensure:-<none>} post-condition=$n_post"
    [[ -n "$n_ensure" ]] || { echo "    no Phase 8.5 line in the output" >&2; return 1; }
    [[ "$n_install" -lt "$n_ensure" && "$n_ensure" -lt "$n_post" ]] \
        || { echo "    ensure must run after the verified install and before the post-condition" >&2; return 1; }
}
run_test "CFG-1545: an update to 2.1.348 writes the config-dir CLAUDE.md import (after install, before post-condition)" test_update_to_348_writes_the_configdir_claudemd

test_update_below_347_writes_no_configdir_claudemd() {
    create_cc_mirror_sandbox "2.1.111"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    setup_mock_npm "2.1.300"
    local out; out=$(bash "$CC_UPDATE" --version 2.1.300 2>&1 || true)
    echo "    measured: $(printf '%s\n' "$out" | grep -E 'NOT_NEEDED' | head -1 | cut -c1-200)"
    assert_file_not_exists "$HOME/$CONFIGDIR_FILE_REL" "nothing is written for a target below 2.1.347"
    assert_contains "$out" "NOT_NEEDED" "the step says why it did nothing"
    assert_contains "$out" "Update complete"
}
run_test "CFG-1545: an update to a version below 2.1.347 writes no config-dir CLAUDE.md and says so" test_update_below_347_writes_no_configdir_claudemd

test_up_to_date_at_348_still_ensures_the_configdir_claudemd() {
    create_cc_mirror_sandbox "2.1.348"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    local out; out=$(bash "$CC_UPDATE" --skip-npm --version 2.1.348 2>&1 || true)
    echo "    measured: $(printf '%s\n' "$out" | grep -E 'up to date|WRITTEN' | head -2 | tr '\n' ';' | cut -c1-200)"
    assert_contains "$out" "Already up to date"
    assert_file_exists "$HOME/$CONFIGDIR_FILE_REL" "an up-to-date >= 2.1.347 install gets the import file too (idempotent, like the checker wiring)"
}
run_test "CFG-1545: an already-up-to-date 2.1.348 install still gets the import file" test_up_to_date_at_348_still_ensures_the_configdir_claudemd

test_dry_run_names_the_configdir_step_and_writes_nothing() {
    create_cc_mirror_sandbox "2.1.280"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    local out; out=$(bash "$CC_UPDATE" --dry-run --skip-npm --version 2.1.348 2>&1 || true)
    echo "    measured: $(printf '%s\n' "$out" | grep -i 'configdir' | head -1 | cut -c1-200)"
    assert_contains "$out" "cc-configdir-claudemd" "the dry run names the step"
    assert_file_not_exists "$HOME/$CONFIGDIR_FILE_REL" "a dry run writes nothing"
}
run_test "CFG-1545: --dry-run names the config-dir step and writes nothing" test_dry_run_names_the_configdir_step_and_writes_nothing

test_configdir_ensure_failure_rolls_back() {
    create_cc_mirror_sandbox "2.1.280"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    setup_mock_npm "2.1.348"
    printf '#!/usr/bin/env bash\necho "ERROR: cannot write (stub)"; exit 1\n' > "$TEST_TMPDIR/ensure-fails.sh"
    local out rc=0
    out=$(CC_CONFIGDIR_CLAUDEMD="$TEST_TMPDIR/ensure-fails.sh" bash "$CC_UPDATE" --version 2.1.348 2>&1) || rc=$?
    local ver; ver=$(grep -o '"version": *"[^"]*"' "$HOME/.cc-mirror/mclaude/npm/node_modules/@anthropic-ai/claude-code/package.json")
    echo "    measured: rc=$rc; package.json $ver"
    assert_neq 0 "$rc" "an update whose rules would not load must not exit 0"
    assert_contains "$out" "ROLLED BACK"
    assert_contains "$ver" "2.1.280" "the install is back at the previous version"
}
run_test "CFG-1545: a failing ensure rolls the update back (exit 0 means the rules load)" test_configdir_ensure_failure_rolls_back

test_missing_helper_warns_with_the_fix_named() {
    # cc-update.sh shipped to a host (cc-update-fleet.sh staging) without the configdir helper beside it and no fleet
    # repo under $HOME: the update completes, and the output names the exact command that restores the rules. Since
    # CFG-1542 S2 the fleet ships cc-update-gate.sh beside the wrapper (its Phase 0.5 is sourced from it), so it is
    # here too; the gate run itself is the suite's PASS stub.
    create_cc_mirror_sandbox "2.1.280"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    setup_mock_npm "2.1.348"
    mkdir -p "$TEST_TMPDIR/alone"; cp "$CC_UPDATE" "$REPO_ROOT/setup/scripts/cc-update-gate.sh" "$TEST_TMPDIR/alone/"
    local out rc=0; out=$(bash "$TEST_TMPDIR/alone/cc-update.sh" --version 2.1.348 2>&1) || rc=$?
    echo "    measured: rc=$rc; $(printf '%s\n' "$out" | grep -i 'cc-configdir-claudemd' | head -1 | cut -c1-200)"
    assert_eq 0 "$rc" "a missing helper is a warning, not a rollback"
    assert_contains "$out" "WARNING" || return 1
    assert_contains "$out" "afx cc-configdir-claudemd ensure $HOME/.cc-mirror/mclaude/config 2.1.348" "the fix is named with its arguments"
    assert_file_not_exists "$HOME/$CONFIGDIR_FILE_REL"
}
run_test "CFG-1545: without the helper beside it the wrapper warns and names the fix" test_missing_helper_warns_with_the_fix_named

# ── CFG-1545 follow-up: a ROLLBACK below 2.1.347 retracts the import file ensure wrote ──────────────────────
# On 2.1.280 a config-dir CLAUDE.md is unmeasured for projects under $HOME, so Phase 8.5 is version-switched:
# ensure for a target >= 2.1.347, retract below it. retract moves ONLY the file ensure wrote (exact content) to a
# dated backup and says so; a hand-edited file is left alone with a WARNING naming it.
CONFIGDIR_HELPER="$REPO_ROOT/setup/scripts/cc-configdir-claudemd.sh"
CONFIGDIR_DIR_REL=".cc-mirror/mclaude/config"
n_configdir_baks() { ls "$HOME/$CONFIGDIR_DIR_REL"/CLAUDE.md.bak-* 2>/dev/null | wc -l | tr -d ' '; }

test_rollback_to_280_retracts_the_configdir_claudemd() {
    create_cc_mirror_sandbox "2.1.348"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    local f="$HOME/$CONFIGDIR_FILE_REL" before bak out rc=0
    bash "$CONFIGDIR_HELPER" ensure "$HOME/$CONFIGDIR_DIR_REL" 2.1.348 >/dev/null
    before=$(cat "$f")
    setup_mock_npm "2.1.280"
    out=$(bash "$CC_UPDATE" --allow-downgrade --version 2.1.280 2>&1) || rc=$?
    bak=$(ls "$HOME/$CONFIGDIR_DIR_REL"/CLAUDE.md.bak-* 2>/dev/null | head -1 || true)
    echo "    measured: rc=$rc; backup=${bak:-<none>}; $(printf '%s\n' "$out" | grep -E 'Phase 8.5|RETRACTED' | head -2 | tr '\n' ';' | cut -c1-240)"
    assert_eq 0 "$rc" "the rollback completes" || return 1
    assert_contains "$out" "Update complete"
    assert_file_not_exists "$f" "the import file ensure wrote is gone on 2.1.280"
    [[ -n "$bak" ]] || { echo "    no dated backup of the retracted file" >&2; return 1; }
    assert_eq "$before" "$(cat "$bak")" "the backup holds exactly what ensure wrote"
    assert_contains "$out" "$bak" "cc-update's output names the backup"
}
run_test "CFG-1545: a rollback to 2.1.280 moves the ensure-written config-dir CLAUDE.md to a dated backup and says so" test_rollback_to_280_retracts_the_configdir_claudemd

test_rollback_to_280_leaves_a_hand_edited_configdir_claudemd() {
    create_cc_mirror_sandbox "2.1.348"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    local f="$HOME/$CONFIGDIR_FILE_REL" out rc=0
    mkdir -p "$HOME/$CONFIGDIR_DIR_REL"; printf '# mine\n@~/.claude/CLAUDE.md\n' > "$f"
    setup_mock_npm "2.1.280"
    out=$(bash "$CC_UPDATE" --allow-downgrade --version 2.1.280 2>&1) || rc=$?
    echo "    measured: rc=$rc; $(printf '%s\n' "$out" | grep -E 'WARNING' | head -1 | cut -c1-240)"
    assert_eq 0 "$rc" "a foreign file is a warning, not a failure" || return 1
    assert_contains "$out" "Update complete"
    assert_eq "$(printf '# mine\n@~/.claude/CLAUDE.md')" "$(cat "$f")" "a hand-edited file is left as it is"
    assert_eq 0 "$(n_configdir_baks)" "no backup of a file that is not ours"
    assert_contains "$out" "WARNING" || return 1
    assert_contains "$out" "$f" "the warning names the file"
}
run_test "CFG-1545: a rollback to 2.1.280 leaves a hand-edited config-dir CLAUDE.md alone, WARNING names it" test_rollback_to_280_leaves_a_hand_edited_configdir_claudemd

test_up_to_date_at_348_leaves_the_configdir_claudemd_untouched() {
    create_cc_mirror_sandbox "2.1.348"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    local f="$HOME/$CONFIGDIR_FILE_REL" before out rc=0
    bash "$CONFIGDIR_HELPER" ensure "$HOME/$CONFIGDIR_DIR_REL" 2.1.348 >/dev/null
    before=$(cat "$f")
    out=$(bash "$CC_UPDATE" --skip-npm --version 2.1.348 2>&1) || rc=$?
    echo "    measured: rc=$rc; $(printf '%s\n' "$out" | grep -E 'up to date|UNCHANGED|RETRACTED' | head -2 | tr '\n' ';' | cut -c1-200)"
    assert_eq 0 "$rc"
    assert_contains "$out" "Already up to date"
    assert_eq "$before" "$(cat "$f")" "the import file is byte-identical"
    assert_eq 0 "$(n_configdir_baks)" "no backup was made"
    assert_not_contains "$out" "RETRACTED" "nothing was retracted at 2.1.348"
}
run_test "CFG-1545: an up-to-date 2.1.348 install leaves the ensure-written config-dir CLAUDE.md untouched" test_up_to_date_at_348_leaves_the_configdir_claudemd_untouched

test_dry_run_of_a_rollback_names_retract_and_writes_nothing() {
    create_cc_mirror_sandbox "2.1.348"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    local f="$HOME/$CONFIGDIR_FILE_REL" before out
    bash "$CONFIGDIR_HELPER" ensure "$HOME/$CONFIGDIR_DIR_REL" 2.1.348 >/dev/null
    before=$(cat "$f")
    out=$(bash "$CC_UPDATE" --dry-run --skip-npm --allow-downgrade --version 2.1.280 2>&1 || true)
    echo "    measured: $(printf '%s\n' "$out" | grep -i 'configdir' | head -1 | cut -c1-200)"
    assert_contains "$out" "retract" "the dry run names the retract step for a target below 2.1.347"
    assert_eq "$before" "$(cat "$f")" "a dry run writes nothing"
    assert_eq 0 "$(n_configdir_baks)" "a dry run moves nothing"
}
run_test "CFG-1545: --dry-run of a rollback names the retract step and writes nothing" test_dry_run_of_a_rollback_names_retract_and_writes_nothing

# ══════════════════════════════════════════════════════════════════════════════
# CFG-1087 slice 2: the launcher path comes from lib-portable (_cc_launcher_find), so a
# ~/.cc-mirror/bin/mclaude.cmd (where cc-mirror writes it on native Windows) is the one
# backed up and reported — not a hardcoded ~/.local/bin/mclaude.
# ══════════════════════════════════════════════════════════════════════════════

test_dry_run_names_cmd_launcher() {
    create_cc_mirror_sandbox "2.1.111"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    mkdir -p "$HOME/.cc-mirror/bin"
    mv "$HOME/.local/bin/mclaude" "$HOME/.cc-mirror/bin/mclaude.cmd"

    local output launcher_line
    output=$(bash "$CC_UPDATE" --dry-run --version 2.2.0 --skip-npm 2>&1) || true
    launcher_line=$(printf '%s\n' "$output" | grep -E 'Launcher:' | head -1)
    echo "    measured: [$launcher_line]"
    assert_contains "$launcher_line" "$HOME/.cc-mirror/bin/mclaude.cmd" "the existing .cmd launcher is the one named" || return 1
    assert_not_contains "$launcher_line" ".local/bin/mclaude" "no hardcoded Linux path when only the .cmd exists"
}
run_test "dry run names the ~/.cc-mirror/bin/mclaude.cmd launcher when that is the one installed" test_dry_run_names_cmd_launcher

test_dry_run_default_launcher_unchanged() {
    create_cc_mirror_sandbox "2.1.111"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    local output
    output=$(bash "$CC_UPDATE" --dry-run --version 2.2.0 --skip-npm 2>&1) || true
    assert_contains "$(printf '%s\n' "$output" | grep -E 'Launcher:' | head -1)" "$HOME/.local/bin/mclaude" "Linux: ~/.local/bin/mclaude as before"
}
run_test "dry run still names ~/.local/bin/mclaude on Linux (unchanged)" test_dry_run_default_launcher_unchanged

# ══════════════════════════════════════════════════════════════════════════════
# CFG-1542 S2 — Phase 0.5: the contract gate (MG Q-1542-2 "Refuse, override flag")
# ══════════════════════════════════════════════════════════════════════════════
# Before Phase 1 cc-update.sh runs cc-update-gate.sh for the target. Anything but `CONTRACT_GATE PASS <target>` refuses
# the update BEFORE anything is installed (exit 4: nothing backed up, npm never called); one line names the failed check
# and what it protects. Only --accept-contract-failure "<reason>" installs anyway, and that use is logged with the reason
# in ~/.cc-mirror/mclaude/cc-update.log (where every real run logs its verdict). --dry-run runs the gate and prints the
# verdict, installs nothing, logs nothing. A gated driver (cc-update-fleet.sh) ships its verdict as --contract-verdict
# <file> instead of re-running the gate on the target machine.

gate_phase_line() { printf '%s\n' "$1" | grep -n 'Phase 0.5' | head -1 | cut -d: -f1; }
phase1_line()     { printf '%s\n' "$1" | grep -n 'Phase 1:' | head -1 | cut -d: -f1; }
pkg_version()     { grep -o '"version": *"[^"]*"' "$HOME/.cc-mirror/mclaude/npm/node_modules/@anthropic-ai/claude-code/package.json"; }

test_gate_pass_runs_before_phase1_and_is_logged() {
    create_cc_mirror_sandbox "2.1.111"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    export GATE_LOG="$TEST_TMPDIR/gate-calls.log"
    setup_mock_npm "2.2.0"
    local out rc=0; out=$(bash "$CC_UPDATE" --version 2.2.0 2>&1) || rc=$?
    echo "    measured: rc=$rc; gate at line $(gate_phase_line "$out"), Phase 1 at line $(phase1_line "$out"); gate argv: $(cat "$GATE_LOG" 2>/dev/null | cut -c1-120)"
    assert_eq 0 "$rc"
    assert_contains "$out" "CONTRACT_GATE PASS 2.2.0" "the verdict is shown"
    [[ -n "$(gate_phase_line "$out")" && "$(gate_phase_line "$out")" -lt "$(phase1_line "$out")" ]] \
        || { echo "    Phase 0.5 must print before Phase 1" >&2; return 1; }
    assert_contains "$(cat "$GATE_LOG")" "gate run 2.2.0" "the gate is asked about the TARGET version"
    assert_contains "$out" "Update complete"
    assert_file_contains "$HOME/$UPDATE_LOG_REL" "CONTRACT_GATE PASS 2.2.0" "a real run logs its verdict"
    unset GATE_LOG
}
run_test "CFG-1542: gate PASS → Phase 0.5 before Phase 1, verdict shown, update completes, verdict logged" test_gate_pass_runs_before_phase1_and_is_logged

test_gate_fail_refuses_before_anything_is_installed() {
    create_cc_mirror_sandbox "2.1.111"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    local marker="$TEST_TMPDIR/npm_was_called"
    mkdir -p "$TEST_TMPDIR/mockbin"; printf '#!/bin/sh\ntouch "%s"\n' "$marker" > "$TEST_TMPDIR/mockbin/npm"; chmod +x "$TEST_TMPDIR/mockbin/npm"
    export PATH="$TEST_TMPDIR/mockbin:$PATH"
    local check verdict out rc
    for check in "strings — CONTRACT_MISSING switch FAKE_DISABLE_ACCOUNT_DIALOG — the account dialog's off switch" \
                 "pty — PTY_FAIL seeded mcp-server; protects a seeded start that reaches the prompt with no trust/MCP/imports dialog" \
                 "turns — TURNS_FAIL ask-single no-tool-result; protects an AskUserQuestion answered from the AFOS slot" \
                 "box — no podman on this machine, so pty and turns were not run; manual path: afx cc-update-gate run 2.2.0 on a machine with podman"; do
        make_gate_stub "$TEST_TMPDIR/fail.sh" FAIL "$check"
        rc=0; out=$(CC_UPDATE_GATE="$TEST_TMPDIR/fail.sh" bash "$CC_UPDATE" --version 2.2.0 2>&1) || rc=$?
        echo "    measured [${check%% *}]: rc=$rc; $(printf '%s\n' "$out" | grep -E 'REFUSED' | head -1 | cut -c1-150)"
        assert_eq 4 "$rc" "a contract failure is exit 4 (3 is the downgrade refusal)"
        assert_contains "$out" "CONTRACT_GATE FAIL 2.2.0: $check" "the one line names the check and what it protects"
        assert_contains "$out" "REFUSED" ; assert_contains "$out" "--accept-contract-failure" "the only way through is named"
        assert_not_contains "$out" "Phase 1:" "nothing after the gate ran"
    done
    assert_file_not_exists "$marker" "npm was never called"
    assert_file_not_exists "$HOME/.local/bin/mclaude-backup-2.1.111" "no backup was taken — nothing changed"
    [[ ! -d "$HOME/.cc-mirror/mclaude/npm-backup-2.1.111" ]] || { echo "    npm/ was backed up — Phase 1 ran" >&2; return 1; }
    assert_contains "$(pkg_version)" "2.1.111" "the install is untouched"
    assert_file_contains "$HOME/$UPDATE_LOG_REL" "CONTRACT_GATE FAIL 2.2.0: box" "a refused real run logs its verdict too"
}
run_test "CFG-1542: gate FAIL (strings / pty / turns / no podman) → REFUSED exit 4 before Phase 1, nothing installed" test_gate_fail_refuses_before_anything_is_installed

test_accept_contract_failure_installs_and_logs_the_reason() {
    create_cc_mirror_sandbox "2.1.111"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    make_gate_stub "$TEST_TMPDIR/fail.sh" FAIL "pty — PTY_FAIL seeded mcp-server; protects the dialog-free start"
    setup_mock_npm "2.2.0"
    local out rc=0
    out=$(CC_UPDATE_GATE="$TEST_TMPDIR/fail.sh" bash "$CC_UPDATE" --version 2.2.0 --accept-contract-failure "MCP dialog verified by hand on the Deck" 2>&1) || rc=$?
    echo "    measured: rc=$rc; $(printf '%s\n' "$out" | grep -E 'OVERRIDE' | head -1 | cut -c1-160)"
    echo "    measured log: $(grep -E 'OVERRIDE|FAIL' "$HOME/$UPDATE_LOG_REL" 2>/dev/null | cut -c1-160 | tr '\n' ';')"
    assert_eq 0 "$rc" "the override installs"
    assert_contains "$out" "CONTRACT_GATE FAIL 2.2.0: pty" "the failure is still shown"
    assert_contains "$out" "CONTRACT_GATE OVERRIDE 2.2.0: MCP dialog verified by hand on the Deck" "the override names the reason"
    assert_contains "$out" "Update complete"
    assert_contains "$(pkg_version)" "2.2.0"
    assert_file_contains "$HOME/$UPDATE_LOG_REL" "CONTRACT_GATE OVERRIDE 2.2.0: MCP dialog verified by hand on the Deck" "the override is logged with its reason"
    assert_file_contains "$HOME/$UPDATE_LOG_REL" "CONTRACT_GATE FAIL 2.2.0: pty" "and the verdict it overrode"
    assert_file_contains "$HOME/$UPDATE_LOG_REL" '^[0-9]\{4\}-[0-9]\{2\}-[0-9]\{2\}T' "log lines carry a timestamp"
}
run_test "CFG-1542: --accept-contract-failure \"<reason>\" installs anyway; reason + overridden verdict logged" test_accept_contract_failure_installs_and_logs_the_reason

test_accept_contract_failure_needs_a_reason() {
    create_cc_mirror_sandbox "2.1.111"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    setup_mock_npm "2.2.0"
    local out rc=0
    out=$(bash "$CC_UPDATE" --version 2.2.0 --accept-contract-failure 2>&1) || rc=$?
    echo "    measured (no reason): rc=$rc; $(printf '%s\n' "$out" | head -1 | cut -c1-120)"
    assert_neq 0 "$rc" "a bare flag is an error"
    assert_contains "$out" "reason" "the error says a reason is required"
    assert_contains "$(pkg_version)" "2.1.111"
    rc=0; out=$(bash "$CC_UPDATE" --version 2.2.0 --accept-contract-failure "" 2>&1) || rc=$?
    echo "    measured (empty reason): rc=$rc"
    assert_neq 0 "$rc" "an empty reason is an error"
}
run_test "CFG-1542: --accept-contract-failure without a reason is refused before anything runs" test_accept_contract_failure_needs_a_reason

test_dry_run_runs_the_gate_prints_the_verdict_installs_and_logs_nothing() {
    create_cc_mirror_sandbox "2.1.111"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    export GATE_LOG="$TEST_TMPDIR/gate-calls.log"
    local out rc=0
    out=$(bash "$CC_UPDATE" --dry-run --skip-npm --version 2.2.0 2>&1) || rc=$?
    echo "    measured PASS: rc=$rc; $(printf '%s\n' "$out" | grep -E 'dry-run\] Contract gate' | head -1 | cut -c1-140)"
    assert_eq 0 "$rc"
    assert_eq 1 "$(grep -c 'gate run 2.2.0' "$GATE_LOG")" "the gate ran once in the dry run"
    assert_contains "$out" "[dry-run] Contract gate: CONTRACT_GATE PASS 2.2.0" "the dry run prints the verdict"
    assert_contains "$(pkg_version)" "2.1.111"
    assert_file_not_exists "$HOME/$UPDATE_LOG_REL" "a dry run logs nothing"

    make_gate_stub "$TEST_TMPDIR/fail.sh" FAIL "turns — TURNS_FAIL ask-decline reason-missing; protects the decline path"
    rc=0; out=$(CC_UPDATE_GATE="$TEST_TMPDIR/fail.sh" bash "$CC_UPDATE" --dry-run --skip-npm --version 2.2.0 2>&1) || rc=$?
    echo "    measured FAIL: rc=$rc; $(printf '%s\n' "$out" | grep -E 'CONTRACT_GATE FAIL' | head -1 | cut -c1-140)"
    assert_eq 4 "$rc" "a dry run of a failing candidate refuses the same way"
    assert_contains "$out" "CONTRACT_GATE FAIL 2.2.0: turns"
    assert_file_not_exists "$HOME/$UPDATE_LOG_REL" "still nothing logged"
    unset GATE_LOG
}
run_test "CFG-1542: --dry-run runs the gate, prints the verdict, installs nothing, logs nothing (FAIL still exit 4)" test_dry_run_runs_the_gate_prints_the_verdict_installs_and_logs_nothing

test_gate_gets_the_installed_binary_and_the_binary_road_candidate() {
    create_cc_mirror_sandbox "2.1.111"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    add_native_binary
    export GATE_LOG="$TEST_TMPDIR/gate-calls.log"
    bash "$CC_UPDATE" --dry-run --skip-npm --version 2.2.0 >/dev/null 2>&1 || true
    echo "    measured npm layout: $(cat "$GATE_LOG" | cut -c1-200)"
    assert_contains "$(cat "$GATE_LOG")" "--installed $HOME/.cc-mirror/mclaude/npm/node_modules/@anthropic-ai/claude-code/bin/claude.exe" "the installed native binary feeds the diff"
    assert_not_contains "$(cat "$GATE_LOG")" "--candidate" "the npm road has no local candidate: the gate fetches"

    : > "$GATE_LOG"
    rm -rf "$HOME/.cc-mirror/mclaude/npm"   # a native-layout install has no npm/ tree
    create_native_sandbox "2.1.113"
    make_stub_binary "$TEST_TMPDIR/claude.new" "2.1.280"
    bash "$CC_UPDATE" --via binary --binary "$TEST_TMPDIR/claude.new" --version 2.1.280 --dry-run >/dev/null 2>&1 || true
    echo "    measured binary road: $(cat "$GATE_LOG" | cut -c1-200)"
    assert_contains "$(cat "$GATE_LOG")" "gate run 2.1.280 " "the target version"
    assert_contains "$(cat "$GATE_LOG")" "--installed $HOME/.cc-mirror/mclaude/native/claude"
    assert_contains "$(cat "$GATE_LOG")" "--candidate $TEST_TMPDIR/claude.new" "the shipped binary IS the candidate — gated as is, not fetched"
    unset GATE_LOG
}
run_test "CFG-1542: the gate gets --installed <entry point> and, on the binary road, --candidate <the shipped binary>" test_gate_gets_the_installed_binary_and_the_binary_road_candidate

test_contract_verdict_file_replaces_the_gate_run() {
    create_cc_mirror_sandbox "2.1.111"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    export GATE_LOG="$TEST_TMPDIR/gate-calls.log"
    setup_mock_npm "2.2.0"
    printf '# contract gate run on driver-host at 2026-12-16T10:00:00Z for 2.2.0\nGATE strings: OK\nNEW_SWITCH disableFooBar\nCONTRACT_GATE PASS 2.2.0\n' > "$TEST_TMPDIR/verdict"
    local out rc=0
    out=$(bash "$CC_UPDATE" --version 2.2.0 --contract-verdict "$TEST_TMPDIR/verdict" 2>&1) || rc=$?
    echo "    measured (PASS file): rc=$rc; gate calls=$(wc -l < "$GATE_LOG" 2>/dev/null || echo 0)"
    assert_eq 0 "$rc"
    [[ ! -s "$GATE_LOG" ]] || { echo "    the gate ran although a verdict was given" >&2; return 1; }
    assert_contains "$out" "CONTRACT_GATE PASS 2.2.0"
    assert_contains "$out" "driver-host" "the verdict's provenance line is shown"
    assert_contains "$out" "Update complete"

    create_cc_mirror_sandbox "2.1.111"
    printf 'CONTRACT_GATE PASS 2.1.347\n' > "$TEST_TMPDIR/verdict-other"
    rc=0; out=$(bash "$CC_UPDATE" --version 2.2.0 --contract-verdict "$TEST_TMPDIR/verdict-other" 2>&1) || rc=$?
    echo "    measured (other version): rc=$rc; $(printf '%s\n' "$out" | grep CONTRACT_GATE | tail -1 | cut -c1-140)"
    assert_eq 4 "$rc" "a PASS for another version is no PASS for this one"
    assert_contains "$out" "2.1.347" "the mismatch is named"
    assert_contains "$(pkg_version)" "2.1.111"

    rc=0; out=$(bash "$CC_UPDATE" --version 2.2.0 --contract-verdict "$TEST_TMPDIR/absent" 2>&1) || rc=$?
    echo "    measured (missing file): rc=$rc"
    assert_eq 4 "$rc" "a missing verdict file refuses"
    unset GATE_LOG
}
run_test "CFG-1542: --contract-verdict <file> (from a gated driver) replaces the gate run; another version or a missing file refuses" test_contract_verdict_file_replaces_the_gate_run

test_missing_gate_script_refuses_unless_overridden() {
    create_cc_mirror_sandbox "2.1.111"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    setup_mock_npm "2.2.0"
    mkdir -p "$TEST_TMPDIR/alone"; cp "$CC_UPDATE" "$TEST_TMPDIR/alone/cc-update.sh"
    local out rc=0
    out=$(env -u CC_UPDATE_GATE bash "$TEST_TMPDIR/alone/cc-update.sh" --version 2.2.0 2>&1) || rc=$?
    echo "    measured: rc=$rc; $(printf '%s\n' "$out" | grep CONTRACT_GATE | head -1 | cut -c1-160)"
    assert_eq 4 "$rc" "no gate, no verdict → refused (an unchecked install is what the gate exists to stop)"
    assert_contains "$out" "cc-update-gate.sh" "the missing script is named"
    assert_contains "$out" "--contract-verdict" "and the way a gated driver passes its proof"
    assert_contains "$(pkg_version)" "2.1.111"
    rc=0; out=$(env -u CC_UPDATE_GATE bash "$TEST_TMPDIR/alone/cc-update.sh" --version 2.2.0 --accept-contract-failure "gated on the driver by hand" 2>&1) || rc=$?
    echo "    measured with override: rc=$rc"
    assert_eq 0 "$rc"
    assert_contains "$(pkg_version)" "2.2.0"
}
run_test "CFG-1542: wrapper alone (no gate script, no verdict) refuses; --accept-contract-failure installs" test_missing_gate_script_refuses_unless_overridden

test_up_to_date_path_never_runs_the_gate() {
    create_cc_mirror_sandbox "2.2.0"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    export GATE_LOG="$TEST_TMPDIR/gate-calls.log"
    local out rc=0
    out=$(bash "$CC_UPDATE" --skip-npm --version 2.2.0 2>&1) || rc=$?
    echo "    measured up to date: rc=$rc; gate calls=$(wc -l < "$GATE_LOG" 2>/dev/null || echo 0)"
    assert_eq 0 "$rc"
    [[ ! -s "$GATE_LOG" ]] || { echo "    the gate ran on the up-to-date path (nothing is installed there, no candidate to gate)" >&2; return 1; }
    assert_contains "$out" "Already up to date"
    assert_file_not_exists "$HOME/$UPDATE_LOG_REL" "nothing to log: no verdict was needed"
    unset GATE_LOG
}
run_test "CFG-1542: the up-to-date path (nothing installed) never runs the gate" test_up_to_date_path_never_runs_the_gate

# The contract can never pass on an OLDER binary (S0: 2.1.280 lacks two later switches), so gating a downgrade would
# refuse exactly the emergency rollback the new version's breakage calls for. A downgrade (target < installed, sort -V)
# skips the gate with a SKIPPED verdict, logged like any verdict. Strictly below: the same version is not a downgrade.
test_downgrade_skips_the_gate_and_logs_skipped() {
    create_cc_mirror_sandbox "2.1.348"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    export GATE_LOG="$TEST_TMPDIR/gate-calls.log"
    make_gate_stub "$TEST_TMPDIR/fail.sh" FAIL "strings — CONTRACT_MISSING switch CLAUDE_CODE_DISABLE_ACCOUNT_DIALOG — the account dialog's off switch (absent in 2.1.280, S0)"
    setup_mock_npm "2.1.280"
    local out rc=0
    out=$(CC_UPDATE_GATE="$TEST_TMPDIR/fail.sh" bash "$CC_UPDATE" --allow-downgrade --version 2.1.280 2>&1) || rc=$?
    echo "    measured: rc=$rc; $(printf '%s\n' "$out" | grep -E 'CONTRACT_GATE' | head -1 | cut -c1-160); gate calls=$(wc -l < "$GATE_LOG" 2>/dev/null || echo 0)"
    assert_eq 0 "$rc" "an emergency rollback is never refused by the contract"
    assert_contains "$out" "CONTRACT_GATE SKIPPED 2.1.280: downgrade from 2.1.348 — the contract gates upgrades only"
    [[ ! -s "$GATE_LOG" ]] || { echo "    the gate ran on a downgrade" >&2; return 1; }
    assert_not_contains "$out" "CONTRACT_GATE FAIL" "the FAIL stub was never consulted"
    assert_contains "$out" "Update complete"
    assert_contains "$(pkg_version)" "2.1.280"
    assert_file_contains "$HOME/$UPDATE_LOG_REL" "CONTRACT_GATE SKIPPED 2.1.280: downgrade from 2.1.348" "the skip is logged like a verdict"
    # --dry-run of the same rollback shows SKIPPED and logs nothing
    create_cc_mirror_sandbox "2.1.348"; rm -f "$HOME/$UPDATE_LOG_REL"
    rc=0; out=$(CC_UPDATE_GATE="$TEST_TMPDIR/fail.sh" bash "$CC_UPDATE" --dry-run --skip-npm --allow-downgrade --version 2.1.280 2>&1) || rc=$?
    echo "    measured dry-run: rc=$rc; $(printf '%s\n' "$out" | grep -E 'dry-run\] Contract gate' | head -1 | cut -c1-140)"
    assert_eq 0 "$rc"
    assert_contains "$out" "[dry-run] Contract gate: CONTRACT_GATE SKIPPED 2.1.280: downgrade from 2.1.348"
    assert_file_not_exists "$HOME/$UPDATE_LOG_REL" "a dry run logs nothing"
    unset GATE_LOG
}
run_test "CFG-1542: a downgrade (2.1.348 → 2.1.280) skips the gate — SKIPPED shown and logged, FAIL stub never consulted, install proceeds" test_downgrade_skips_the_gate_and_logs_skipped

test_wrapper_alone_still_lets_a_downgrade_through() {
    # the emergency rollback must work even with the wrapper shipped alone (no gate library beside it)
    create_cc_mirror_sandbox "2.1.348"
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    setup_mock_npm "2.1.280"
    mkdir -p "$TEST_TMPDIR/alone"; cp "$CC_UPDATE" "$TEST_TMPDIR/alone/cc-update.sh"
    local out rc=0
    out=$(env -u CC_UPDATE_GATE bash "$TEST_TMPDIR/alone/cc-update.sh" --allow-downgrade --version 2.1.280 2>&1) || rc=$?
    echo "    measured: rc=$rc; $(printf '%s\n' "$out" | grep CONTRACT_GATE | head -1 | cut -c1-140)"
    assert_eq 0 "$rc"
    assert_contains "$out" "CONTRACT_GATE SKIPPED 2.1.280: downgrade from 2.1.348"
    assert_contains "$(pkg_version)" "2.1.280"
}
run_test "CFG-1542: wrapper alone (no gate library) still lets a downgrade through with SKIPPED" test_wrapper_alone_still_lets_a_downgrade_through

# ══════════════════════════════════════════════════════════════════════════════
# CFG-1596: Claude Code's one-time startup offers (today 2.1.348's "Teach auto mode about your environment?") hold a
# headless session nobody can answer. Phase 8.6 runs cc-startup-offers.py ensure on the config dir's .claude.json after
# every update and on the "already up to date" path. A failure there is a WARNING naming the fix, never a rollback: the
# install is sound, only the offer may come back.
OFFERS_CFG_REL=".cc-mirror/mclaude/config/.claude.json"
offers_cfg() { mkdir -p "$HOME/.cc-mirror/mclaude/config"; printf '{"numStartups": 9, "projects": {}}\n' > "$HOME/$OFFERS_CFG_REL"; }
offer_answer() { python3 -c 'import json,sys; print(json.dumps((json.load(open(sys.argv[1])).get("autoModeEnvSetup") or {}).get("dismissed")))' "$HOME/$OFFERS_CFG_REL" 2>&1; }

test_update_answers_the_startup_offers() {
    create_cc_mirror_sandbox "2.1.280"; offers_cfg
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    setup_mock_npm "2.1.348"
    local out rc=0; out=$(bash "$CC_UPDATE" --version 2.1.348 2>&1) || rc=$?
    echo "    measured: rc=$rc; $(printf '%s\n' "$out" | grep -E 'Phase 8.6|DISMISSED' | head -2 | tr '\n' ';' | cut -c1-220); dismissed=$(offer_answer)"
    assert_eq 0 "$rc"
    assert_contains "$out" "Phase 8.6: startup offers"
    assert_contains "$out" "DISMISSED $HOME/$OFFERS_CFG_REL"
    assert_eq "true" "$(offer_answer)" "the config dir's .claude.json carries the answer"
    assert_contains "$out" "Update complete"
}
run_test "CFG-1596: an update answers the auto-mode environment offer in the config dir's .claude.json" test_update_answers_the_startup_offers

test_up_to_date_still_answers_the_startup_offers() {
    create_cc_mirror_sandbox "2.1.348"; offers_cfg
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    local out rc=0; out=$(bash "$CC_UPDATE" --skip-npm --version 2.1.348 2>&1) || rc=$?
    echo "    measured: rc=$rc; $(printf '%s\n' "$out" | grep -E 'up to date|DISMISSED' | head -2 | tr '\n' ';' | cut -c1-200); dismissed=$(offer_answer)"
    assert_eq 0 "$rc"
    assert_contains "$out" "Already up to date"
    assert_eq "true" "$(offer_answer)" "an up-to-date install gets the answer too (how the live machines get it)"
}
run_test "CFG-1596: an already-up-to-date install still answers the startup offers" test_up_to_date_still_answers_the_startup_offers

test_failing_offer_seeder_warns_and_never_rolls_back() {
    create_cc_mirror_sandbox "2.1.280"; offers_cfg
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    setup_mock_npm "2.1.348"
    mkdir -p "$TEST_TMPDIR/fail"
    printf '#!/usr/bin/env python3\nprint("SKIPPED x: stub")\nraise SystemExit(1)\n' > "$TEST_TMPDIR/fail/cc-startup-offers.py"
    local out rc=0; out=$(CC_STARTUP_OFFERS="$TEST_TMPDIR/fail/cc-startup-offers.py" bash "$CC_UPDATE" --version 2.1.348 2>&1) || rc=$?
    echo "    measured: rc=$rc; $(printf '%s\n' "$out" | grep -E 'WARNING.*offer' | head -1 | cut -c1-240)"
    assert_eq 0 "$rc" "the install is sound; only the offer may come back"
    assert_contains "$out" "Update complete"
    assert_not_contains "$out" "ROLLED BACK"
    assert_contains "$out" "WARNING: the startup offers could not be answered"
    assert_contains "$out" "cc-startup-offers.py ensure $HOME/$OFFERS_CFG_REL" "the fix is named with its argument"
}
run_test "CFG-1596: a failing offer seeder is a WARNING with the fix, never a rollback" test_failing_offer_seeder_warns_and_never_rolls_back

test_dry_run_names_the_offer_step_and_writes_nothing() {
    create_cc_mirror_sandbox "2.1.280"; offers_cfg
    unset CLAUDE_CONFIG_DIR 2>/dev/null || true
    local out; out=$(bash "$CC_UPDATE" --dry-run --version 2.1.348 2>&1 || true)
    echo "    measured: $(printf '%s\n' "$out" | grep -i 'startup offers' | head -1 | cut -c1-200)"
    assert_contains "$out" "[dry-run] Startup offers:"
    assert_eq "null" "$(offer_answer)" "a dry run writes nothing"
}
run_test "CFG-1596: --dry-run names the startup-offers step and writes nothing" test_dry_run_names_the_offer_step_and_writes_nothing

# ══════════════════════════════════════════════════════════════════════════════

suite_summary
