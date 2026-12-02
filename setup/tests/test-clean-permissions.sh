#!/usr/bin/env bash
# Tests for clean-permissions.sh — removes stale permissions blocks from settings.local.json
source "$(dirname "$0")/test-helpers.sh"

CLEAN_SCRIPT="$REPO_ROOT/setup/scripts/clean-permissions.sh"

# CFG-1180: the script writes its backups under ${XDG_STATE_HOME:-$HOME/.local/state}.
# setup_test sandboxes HOME, but an inherited XDG_STATE_HOME (or a leftover override)
# would still point every test's backup at the REAL state dir — drop both here.
unset XDG_STATE_HOME CLEAN_PERMS_BACKUP_ROOT

suite_header "Clean Permissions Tests"

# ── Core behavior ────────────────────────────────────────────────────────────

test_removes_permissions_block() {
    local slj="$TEST_TMPDIR/project/.claude/settings.local.json"
    mkdir -p "$(dirname "$slj")"
    cat > "$slj" << 'EOF'
{
  "enableAllProjectMcpServers": true,
  "permissions": {
    "allow": [
      "Bash(echo:*)"
    ]
  },
  "enabledMcpjsonServers": ["serena"]
}
EOF

    bash "$CLEAN_SCRIPT" "$TEST_TMPDIR" 2>/dev/null
    assert_file_not_contains "$slj" '"permissions"'
    assert_file_contains "$slj" '"enableAllProjectMcpServers"'
    assert_file_contains "$slj" '"enabledMcpjsonServers"'
}
run_test "removes permissions block, preserves other keys" test_removes_permissions_block

test_no_permissions_block_noop() {
    local slj="$TEST_TMPDIR/project/.claude/settings.local.json"
    mkdir -p "$(dirname "$slj")"
    cat > "$slj" << 'EOF'
{
  "enableAllProjectMcpServers": true,
  "enabledMcpjsonServers": ["serena"]
}
EOF

    local before
    before=$(cat "$slj")
    bash "$CLEAN_SCRIPT" "$TEST_TMPDIR" 2>/dev/null
    local after
    after=$(cat "$slj")
    assert_eq "$before" "$after"
}
run_test "no-op when no permissions block exists" test_no_permissions_block_noop

test_handles_multiple_projects() {
    for proj in alpha beta gamma; do
        local slj="$TEST_TMPDIR/$proj/.claude/settings.local.json"
        mkdir -p "$(dirname "$slj")"
        cat > "$slj" << 'EOF'
{
  "enableAllProjectMcpServers": true,
  "permissions": {
    "allow": ["Bash(cat:*)"]
  }
}
EOF
    done

    bash "$CLEAN_SCRIPT" "$TEST_TMPDIR" 2>/dev/null

    for proj in alpha beta gamma; do
        local slj="$TEST_TMPDIR/$proj/.claude/settings.local.json"
        assert_file_not_contains "$slj" '"permissions"'
        assert_file_contains "$slj" '"enableAllProjectMcpServers"'
    done
}
run_test "cleans permissions from multiple projects" test_handles_multiple_projects

test_skips_files_without_permissions() {
    # One with permissions, one without
    local slj1="$TEST_TMPDIR/dirty/.claude/settings.local.json"
    local slj2="$TEST_TMPDIR/clean/.claude/settings.local.json"
    mkdir -p "$(dirname "$slj1")" "$(dirname "$slj2")"

    cat > "$slj1" << 'EOF'
{
  "permissions": { "allow": ["Bash(ls:*)"] },
  "enabledMcpjsonServers": ["serena"]
}
EOF
    cat > "$slj2" << 'EOF'
{
  "enabledMcpjsonServers": ["serena"]
}
EOF

    local clean_before
    clean_before=$(cat "$slj2")
    bash "$CLEAN_SCRIPT" "$TEST_TMPDIR" 2>/dev/null
    assert_file_not_contains "$slj1" '"permissions"'
    local clean_after
    clean_after=$(cat "$slj2")
    assert_eq "$clean_before" "$clean_after"
}
run_test "only modifies files that have permissions blocks" test_skips_files_without_permissions

test_reports_cleaned_count() {
    for proj in a b; do
        local slj="$TEST_TMPDIR/$proj/.claude/settings.local.json"
        mkdir -p "$(dirname "$slj")"
        cat > "$slj" << 'EOF'
{
  "permissions": { "allow": [] }
}
EOF
    done

    local output
    output=$(bash "$CLEAN_SCRIPT" "$TEST_TMPDIR" 2>&1)
    assert_contains "$output" "2"
}
run_test "reports number of cleaned files" test_reports_cleaned_count

test_no_output_when_nothing_to_clean() {
    local slj="$TEST_TMPDIR/proj/.claude/settings.local.json"
    mkdir -p "$(dirname "$slj")"
    echo '{"enabledMcpjsonServers": []}' > "$slj"

    local output
    output=$(bash "$CLEAN_SCRIPT" "$TEST_TMPDIR" 2>&1)
    assert_eq "" "$output"
}
run_test "silent when nothing to clean" test_no_output_when_nothing_to_clean

test_exits_zero_always() {
    # Even with no files found
    assert_exit_code 0 bash "$CLEAN_SCRIPT" "$TEST_TMPDIR"
}
run_test "exits 0 even when no settings files found" test_exits_zero_always

test_default_scans_home() {
    # When called without args, should default to $HOME
    # We can't test the actual $HOME behavior in isolation, but verify it runs
    assert_exit_code 0 bash "$CLEAN_SCRIPT"
}
run_test "runs without arguments (defaults to HOME)" test_default_scans_home


# ─────────────────────────────────────────────────────────────────────────────
# CFG-468-adjacent / inbox 2026-08-15: AUTHORED-BLOCK PROTECTION
#
# Everything above pins the script's ORIGINAL purpose and predates this work.
# What follows pins the fix for the defect that made it destructive: it deleted
# the whole `permissions` key from every project unconditionally, so a block the user
# authored on 2026-08-15 (a project allow-list, so an unattended GPU run would
# not stop on prompts) was written, verified, and deleted at the next session
# start. A user-authored permissions block could not survive one session boundary.
#
# The contract added here:
#   1. `<project>/.claude/.permissions-authored` protects a block absolutely.
#   2. An unmarked block is still cleaned, but backed up first, so the operation
#      stops being unrecoverable.
#   3. One unparseable file no longer aborts the whole sweep.
#
# Cleaning is deliberately all-or-nothing: per knowledge/claude-code-permissions.md
# a project-level `permissions` key REPLACES the global one rather than merging,
# so a partial block left behind would still shadow global and re-create the
# prompt storm. There is no half-clean that works.
# ─────────────────────────────────────────────────────────────────────────────

CLEAN="$CLEAN_SCRIPT"
MARKER=".permissions-authored"

# Build <root>/<name>/.claude/settings.local.json with the given JSON body.
_mk_proj() {
    local root="$1" name="$2" body="$3"
    mkdir -p "$root/$name/.claude"
    printf '%s\n' "$body" > "$root/$name/.claude/settings.local.json"
}

_PERMS_JSON='{
  "enabledPlugins": {},
  "permissions": { "allow": ["Bash(python3:*)"], "deny": [] }
}'

_has_perms() { grep -q '"permissions"' "$1" 2>/dev/null; }

# ── the original purpose must still work ─────────────────────────────────────

test_unmarked_block_is_cleaned() {
    local root="$TEST_TMPDIR/r1"
    _mk_proj "$root" proj "$_PERMS_JSON"
    bash "$CLEAN" "$root" >/dev/null 2>&1
    local f="$root/proj/.claude/settings.local.json"
    _has_perms "$f" && { printf "    unmarked permissions block survived\n"; return 1; }
    return 0
}
run_test "unmarked: accumulated block is still cleaned" test_unmarked_block_is_cleaned

test_cleaning_preserves_other_keys() {
    local root="$TEST_TMPDIR/r2"
    _mk_proj "$root" proj '{"enabledPlugins":{"a":true},"enableAllProjectMcpServers":true,"permissions":{"allow":["Bash(ls:*)"]}}'
    bash "$CLEAN" "$root" >/dev/null 2>&1
    local f="$root/proj/.claude/settings.local.json"
    assert_file_contains "$f" "enabledPlugins" "unrelated keys survive the clean" \
      && assert_file_contains "$f" "enableAllProjectMcpServers" "all unrelated keys survive, not just the first"
}
run_test "unmarked: cleaning leaves every other key intact" test_cleaning_preserves_other_keys

# ── the defect this suite was written for ────────────────────────────────────

test_authored_block_survives() {
    local root="$TEST_TMPDIR/r3"
    _mk_proj "$root" proj "$_PERMS_JSON"
    touch "$root/proj/.claude/$MARKER"          # the user declared this block theirs
    bash "$CLEAN" "$root" >/dev/null 2>&1
    local f="$root/proj/.claude/settings.local.json"
    _has_perms "$f" || { printf "    AUTHORED permissions block was deleted\n"; return 1; }
    assert_file_contains "$f" "Bash(python3" "the authored rules themselves are intact, not just the key"
}
run_test "authored: a marked block is never deleted" test_authored_block_survives

test_authored_block_survives_repeated_runs() {
    # The failure was per-session-start, so surviving ONE run proves nothing.
    local root="$TEST_TMPDIR/r4"
    _mk_proj "$root" proj "$_PERMS_JSON"
    touch "$root/proj/.claude/$MARKER"
    local i
    for i in 1 2 3 4 5; do bash "$CLEAN" "$root" >/dev/null 2>&1; done
    local f="$root/proj/.claude/settings.local.json"
    _has_perms "$f" || { printf "    authored block eroded after repeated runs\n"; return 1; }
    return 0
}
run_test "authored: survives five consecutive session starts" test_authored_block_survives_repeated_runs

test_marker_is_per_project() {
    # A marker in one project must not shield another.
    local root="$TEST_TMPDIR/r5"
    _mk_proj "$root" kept "$_PERMS_JSON";  touch "$root/kept/.claude/$MARKER"
    _mk_proj "$root" swept "$_PERMS_JSON"
    bash "$CLEAN" "$root" >/dev/null 2>&1
    _has_perms "$root/kept/.claude/settings.local.json"  || { printf "    marked project was swept\n"; return 1; }
    _has_perms "$root/swept/.claude/settings.local.json" && { printf "    unmarked project was shielded\n"; return 1; }
    return 0
}
run_test "authored: the marker protects one project only" test_marker_is_per_project

# ── deletion must stop being unrecoverable ───────────────────────────────────
# CFG-1180 moved the backups OUT of the project (they used to land in
# <project>/.claude/, where an untracked file made ~/agent-fleet dirty and the shutdown
# template-push abort on every shutdown since 2026-11-30). They now go to
# ${XDG_STATE_HOME:-$HOME/.local/state}/agent-fleet/permissions-backups/<project>/.
# Every test here pins XDG_STATE_HOME inside its sandbox and counts backups in BOTH
# places: the state dir (where they belong) and <project>/.claude (where none may appear).

# Backups of <project-name> under state dir $1 (one path per line).
_state_backups() { find "$1/agent-fleet/permissions-backups/$2" -name '.permissions-backup-*.json' -type f 2>/dev/null; }
# Backups left INSIDE a project's .claude dir — the CFG-1180 defect.
_project_backups() { find "$1/.claude" -name '.permissions-backup-*.json' -type f 2>/dev/null; }

test_cleaned_block_is_backed_up() {
    local root="$TEST_TMPDIR/r6" state="$TEST_TMPDIR/r6-state"
    _mk_proj "$root" proj "$_PERMS_JSON"
    XDG_STATE_HOME="$state" bash "$CLEAN" "$root" >/dev/null 2>&1
    local n
    n=$(_state_backups "$state" proj | wc -l | tr -d ' ')
    assert_eq "1" "$n" "the removed block is written to a backup under the state dir before deletion" || return 1
    local b
    b=$(_state_backups "$state" proj | head -1)
    assert_file_contains "$b" "Bash(python3" "the backup actually contains the removed rules"
    assert_eq "0" "$(_project_backups "$root/proj" | wc -l | tr -d ' ')" "no backup is left inside the project (CFG-1180)"
}
run_test "recovery: a cleaned block is backed up first, outside the project" test_cleaned_block_is_backed_up

test_no_backup_when_nothing_removed() {
    local root="$TEST_TMPDIR/r7" state="$TEST_TMPDIR/r7-state"
    _mk_proj "$root" proj '{"enabledPlugins":{}}'      # no permissions key at all
    XDG_STATE_HOME="$state" bash "$CLEAN" "$root" >/dev/null 2>&1
    local n
    n=$( { _state_backups "$state" proj; _project_backups "$root/proj"; } | wc -l | tr -d ' ')
    assert_eq "0" "$n" "no backup churn anywhere when there was nothing to remove"
}
run_test "recovery: no backup written when there is no block" test_no_backup_when_nothing_removed

test_no_backup_for_authored() {
    local root="$TEST_TMPDIR/r8" state="$TEST_TMPDIR/r8-state"
    _mk_proj "$root" proj "$_PERMS_JSON"
    touch "$root/proj/.claude/$MARKER"
    XDG_STATE_HOME="$state" bash "$CLEAN" "$root" >/dev/null 2>&1
    local n
    n=$( { _state_backups "$state" proj; _project_backups "$root/proj"; } | wc -l | tr -d ' ')
    assert_eq "0" "$n" "a protected project produces no backup churn anywhere either"
}
run_test "recovery: no backup churn for a protected project" test_no_backup_for_authored

# ── safety ───────────────────────────────────────────────────────────────────

test_malformed_json_left_alone() {
    local root="$TEST_TMPDIR/r9"
    _mk_proj "$root" proj '{"permissions": {"allow": [ BROKEN'
    bash "$CLEAN" "$root" >/dev/null 2>&1
    assert_file_contains "$root/proj/.claude/settings.local.json" "BROKEN" \
        "unparseable settings are left exactly as found, never truncated"
}
run_test "safety: malformed JSON is not rewritten" test_malformed_json_left_alone

test_exits_zero_on_malformed() {
    # It runs from a SessionStart hook; a non-zero exit must never break startup.
    local root="$TEST_TMPDIR/r10"
    _mk_proj "$root" proj '{"permissions": {"allow": [ BROKEN'
    local rc=0
    bash "$CLEAN" "$root" >/dev/null 2>&1 || rc=$?
    assert_eq "0" "$rc" "always exits 0 so a SessionStart hook can never be broken by it"
}
run_test "safety: always exits 0 on malformed input" test_exits_zero_on_malformed

# ─────────────────────────────────────────────────────────────────────────────
# CFG-1179: STRIP `allow` ONLY — deny / ask / every other key stay
#
# The sweep used to delete the WHOLE `permissions` key. The accumulated rules live in
# `permissions.allow` (that is what "Always allow" appends); a `deny` such as
# `"deny": ["Artifact"]` (fleet state since 2026-12-01) or an `ask` is deliberate and
# was wiped with them. Contract now: remove `allow`; leave `deny`, `ask` and any other
# key (e.g. `additionalDirectories`, CFG-1029) exactly as found; an empty `deny: []` /
# `ask: []` carries no rule and does not keep the block alive; a block with nothing
# left in it is removed. The `.permissions-authored` marker still protects everything.
# ─────────────────────────────────────────────────────────────────────────────

_DENY_JSON='{
  "enableAllProjectMcpServers": true,
  "permissions": {
    "allow": ["Bash(ls:*)"],
    "deny": ["Artifact"],
    "ask": ["Bash(rm:*)"],
    "additionalDirectories": ["/mnt/nas/__FMS__/Personal/proj"]
  }
}'

_json_ok() { python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$1" 2>/dev/null; }

test_allow_removed_deny_kept() {
    local root="$TEST_TMPDIR/r11"
    _mk_proj "$root" proj "$_DENY_JSON"
    bash "$CLEAN" "$root" >/dev/null 2>&1
    local f="$root/proj/.claude/settings.local.json"
    assert_file_not_contains "$f" 'Bash(ls:' "the accumulated allow rule is removed"
    assert_file_not_contains "$f" '"allow"' "the allow key itself is removed"
    assert_file_contains "$f" '"Artifact"' "the deny RULE survives the sweep"
    assert_file_contains "$f" '"deny"' "the deny KEY survives the sweep"
    _json_ok "$f" || { printf "    settings.local.json is no longer valid JSON\n"; return 1; }
}
run_test "allow-only: allow is stripped, deny is kept" test_allow_removed_deny_kept

test_ask_kept() {
    local root="$TEST_TMPDIR/r12"
    _mk_proj "$root" proj "$_DENY_JSON"
    bash "$CLEAN" "$root" >/dev/null 2>&1
    local f="$root/proj/.claude/settings.local.json"
    assert_file_contains "$f" '"ask"' "the ask key survives the sweep"
    assert_file_contains "$f" 'Bash(rm:' "the ask rule survives the sweep"
}
run_test "allow-only: ask is kept" test_ask_kept

test_other_permission_keys_kept() {
    local root="$TEST_TMPDIR/r13"
    _mk_proj "$root" proj "$_DENY_JSON"
    bash "$CLEAN" "$root" >/dev/null 2>&1
    local f="$root/proj/.claude/settings.local.json"
    assert_file_contains "$f" '"additionalDirectories"' "keys other than allow are untouched (CFG-1029)"
    assert_file_contains "$f" '/mnt/nas/__FMS__/Personal/proj' "their values are untouched too"
    assert_file_contains "$f" '"enableAllProjectMcpServers"' "top-level keys still survive"
}
run_test "allow-only: additionalDirectories and other keys are kept" test_other_permission_keys_kept

test_deny_only_block_left_alone() {
    # The fleet state since 2026-12-01: settings.local.json holding ONLY a deny.
    local root="$TEST_TMPDIR/r14" state="$TEST_TMPDIR/r14-state"
    _mk_proj "$root" proj '{"permissions": {"deny": ["Artifact"]}}'
    local before after output
    before=$(cat "$root/proj/.claude/settings.local.json")
    output=$(XDG_STATE_HOME="$state" bash "$CLEAN" "$root" 2>&1)
    after=$(cat "$root/proj/.claude/settings.local.json")
    assert_eq "$before" "$after" "a block without allow is not rewritten at all"
    assert_eq "" "$output" "nothing to clean ⇒ silent"
    assert_eq "0" "$( { _state_backups "$state" proj; _project_backups "$root/proj"; } | wc -l | tr -d ' ')" \
        "nothing removed ⇒ no backup"
}
run_test "allow-only: a deny-only block is left alone, silently, without backup" test_deny_only_block_left_alone

test_block_removed_when_only_allow() {
    local root="$TEST_TMPDIR/r15"
    _mk_proj "$root" proj '{"enabledPlugins":{},"permissions":{"allow":["Bash(ls:*)"]}}'
    bash "$CLEAN" "$root" >/dev/null 2>&1
    local f="$root/proj/.claude/settings.local.json"
    assert_file_not_contains "$f" '"permissions"' "an emptied permissions block is removed, not left as {}"
    assert_file_contains "$f" '"enabledPlugins"' "the rest of the file is intact"
}
run_test "allow-only: a block holding only allow disappears entirely" test_block_removed_when_only_allow

test_empty_deny_does_not_keep_block() {
    # Claude Code has written `"deny": []` next to the allow it appends; an empty list is
    # no rule and must not leave a {"permissions": {"deny": []}} husk behind.
    local root="$TEST_TMPDIR/r16"
    _mk_proj "$root" proj '{"permissions":{"allow":["Bash(ls:*)"],"deny":[],"ask":[]}}'
    bash "$CLEAN" "$root" >/dev/null 2>&1
    assert_file_not_contains "$root/proj/.claude/settings.local.json" '"permissions"' \
        "empty deny/ask lists do not keep the block alive"
}
run_test "allow-only: empty deny/ask lists do not keep the block alive" test_empty_deny_does_not_keep_block

test_marker_protects_allow_too() {
    local root="$TEST_TMPDIR/r17"
    _mk_proj "$root" proj "$_DENY_JSON"
    touch "$root/proj/.claude/$MARKER"
    bash "$CLEAN" "$root" >/dev/null 2>&1
    local f="$root/proj/.claude/settings.local.json"
    assert_file_contains "$f" 'Bash(ls:' "with the marker, even the allow list is left alone"
    assert_file_contains "$f" '"Artifact"' "and so is the deny"
}
run_test "allow-only: the authored marker still protects the whole block" test_marker_protects_allow_too

test_mixed_projects_each_handled() {
    # One project with allow+deny, one allow-only, one deny-only, one protected — in one sweep.
    local root="$TEST_TMPDIR/r18" state="$TEST_TMPDIR/r18-state"
    _mk_proj "$root" mixed "$_DENY_JSON"
    _mk_proj "$root" allowonly '{"permissions":{"allow":["Bash(ls:*)"]}}'
    _mk_proj "$root" denyonly '{"permissions":{"deny":["Artifact"]}}'
    _mk_proj "$root" kept "$_DENY_JSON"; touch "$root/kept/.claude/$MARKER"
    local output
    output=$(XDG_STATE_HOME="$state" bash "$CLEAN" "$root" 2>&1)
    assert_file_contains     "$root/mixed/.claude/settings.local.json" '"Artifact"' "mixed: deny kept"
    assert_file_not_contains "$root/mixed/.claude/settings.local.json" '"allow"'    "mixed: allow gone"
    assert_file_not_contains "$root/allowonly/.claude/settings.local.json" '"permissions"' "allow-only: block gone"
    assert_file_contains     "$root/denyonly/.claude/settings.local.json" '"Artifact"' "deny-only: untouched"
    assert_file_contains     "$root/kept/.claude/settings.local.json" 'Bash(ls:' "protected: untouched"
    assert_contains "$output" "2" "two files were cleaned (mixed, allowonly)"
    assert_contains "$output" "Kept 1" "one protected block reported"
}
run_test "allow-only: a mixed sweep handles every project on its own terms" test_mixed_projects_each_handled

test_node_fallback_strips_allow_only() {
    # Machines without python3 take the node branch; it must implement the same contract.
    local root="$TEST_TMPDIR/r19" state="$TEST_TMPDIR/r19-state" nbin="$TEST_TMPDIR/r19-bin" t
    mkdir -p "$nbin"
    for t in node bash grep find dirname basename date mkdir rm; do
        ln -s "$(type -P "$t")" "$nbin/$t"    # type -P: immune to a same-named shell function
    done
    if PATH="$nbin" command -v python3 >/dev/null 2>&1; then
        echo "test setup error: python3 still resolvable under the restricted PATH" >&2
        return 1
    fi
    _mk_proj "$root" proj "$_DENY_JSON"
    PATH="$nbin" XDG_STATE_HOME="$state" bash "$CLEAN" "$root" >/dev/null 2>&1
    local f="$root/proj/.claude/settings.local.json"
    assert_file_not_contains "$f" '"allow"' "node branch: allow is stripped"
    assert_file_contains "$f" '"Artifact"' "node branch: deny is kept"
    assert_file_contains "$f" '"additionalDirectories"' "node branch: other keys are kept"
    assert_eq "1" "$(_state_backups "$state" proj | wc -l | tr -d ' ')" "node branch: one backup under the state dir"
    _json_ok "$f" || { printf "    node branch left invalid JSON\n"; return 1; }
}
if command -v node >/dev/null 2>&1; then
    run_test "allow-only: the node fallback implements the same contract" test_node_fallback_strips_allow_only
else
    skip_test "allow-only: the node fallback implements the same contract" "node not installed"
fi

# ─────────────────────────────────────────────────────────────────────────────
# CFG-1180: BACKUPS LIVE OUTSIDE THE REPO
#
# <project>/.claude/.permissions-backup-<ts>.json sat inside the project repo. In
# ~/agent-fleet (no .gitignore line for it) that untracked file made the shutdown
# template-push abort with "Template repo has uncommitted changes" on every shutdown
# since 2026-11-30. Backups now go to
# ${XDG_STATE_HOME:-$HOME/.local/state}/agent-fleet/permissions-backups/<project>/,
# overridable with CLEAN_PERMS_BACKUP_ROOT; the file name format is unchanged.
# ─────────────────────────────────────────────────────────────────────────────

test_backup_lands_in_state_dir() {
    local root="$TEST_TMPDIR/r20" state="$TEST_TMPDIR/r20-state"
    _mk_proj "$root" myproj "$_PERMS_JSON"
    XDG_STATE_HOME="$state" bash "$CLEAN" "$root" >/dev/null 2>&1
    local b
    b=$(_state_backups "$state" myproj | head -1)
    assert_file_exists "$state/agent-fleet/permissions-backups/myproj/$(basename "${b:-missing}")" \
        "backup is under <XDG_STATE_HOME>/agent-fleet/permissions-backups/<project-name>/"
    if [[ ! "$(basename "${b:-}")" =~ ^\.permissions-backup-[0-9]{8}T[0-9]{6}\.json$ ]]; then
        printf "    backup file name '%s' does not keep the .permissions-backup-<YYYYMMDDTHHMMSS>.json format\n" "$(basename "${b:-}")"
        return 1
    fi
}
run_test "backup location: lands under the XDG state dir, same file name format" test_backup_lands_in_state_dir

test_nothing_new_inside_project_claude_dir() {
    local root="$TEST_TMPDIR/r21" state="$TEST_TMPDIR/r21-state"
    _mk_proj "$root" proj "$_PERMS_JSON"
    local before after
    before=$(ls -A "$root/proj/.claude" | sort)
    XDG_STATE_HOME="$state" bash "$CLEAN" "$root" >/dev/null 2>&1
    after=$(ls -A "$root/proj/.claude" | sort)
    assert_eq "$before" "$after" "the sweep adds no file to <project>/.claude/ (the repo stays clean)"
}
run_test "backup location: nothing new appears under <project>/.claude/" test_nothing_new_inside_project_claude_dir

test_default_state_dir_without_xdg() {
    # XDG_STATE_HOME unset ⇒ $HOME/.local/state (HOME is the sandbox, see setup_test).
    local root="$TEST_TMPDIR/r22"
    _mk_proj "$root" proj "$_PERMS_JSON"
    env -u XDG_STATE_HOME bash "$CLEAN" "$root" >/dev/null 2>&1
    assert_eq "1" "$(_state_backups "$HOME/.local/state" proj | wc -l | tr -d ' ')" \
        "without XDG_STATE_HOME the backup goes to \$HOME/.local/state/agent-fleet/permissions-backups/<project>/"
}
run_test "backup location: defaults to \$HOME/.local/state when XDG_STATE_HOME is unset" test_default_state_dir_without_xdg

test_backup_root_override() {
    local root="$TEST_TMPDIR/r23" ovr="$TEST_TMPDIR/r23-override"
    _mk_proj "$root" proj "$_PERMS_JSON"
    CLEAN_PERMS_BACKUP_ROOT="$ovr" XDG_STATE_HOME="$TEST_TMPDIR/r23-state" bash "$CLEAN" "$root" >/dev/null 2>&1
    assert_eq "1" "$(find "$ovr/proj" -name '.permissions-backup-*.json' -type f 2>/dev/null | wc -l | tr -d ' ')" \
        "CLEAN_PERMS_BACKUP_ROOT overrides the XDG-derived root"
    assert_eq "0" "$(_state_backups "$TEST_TMPDIR/r23-state" proj | wc -l | tr -d ' ')" "and nothing lands in the XDG root then"
}
run_test "backup location: CLEAN_PERMS_BACKUP_ROOT overrides it" test_backup_root_override

test_backup_holds_the_whole_block() {
    # Restore = paste the block back; so the backup carries the block as it was, deny included.
    local root="$TEST_TMPDIR/r24" state="$TEST_TMPDIR/r24-state"
    _mk_proj "$root" proj "$_DENY_JSON"
    XDG_STATE_HOME="$state" bash "$CLEAN" "$root" >/dev/null 2>&1
    local b
    b=$(_state_backups "$state" proj | head -1)
    assert_file_contains "$b" 'Bash(ls:' "the backup holds the removed allow rule"
    assert_file_contains "$b" '"Artifact"' "the backup holds the pre-strip block, deny included"
    _json_ok "$b" || { printf "    backup is not valid JSON\n"; return 1; }
}
run_test "backup location: the backup is the whole pre-strip block" test_backup_holds_the_whole_block

test_output_names_backup_root() {
    local root="$TEST_TMPDIR/r25" state="$TEST_TMPDIR/r25-state"
    _mk_proj "$root" proj "$_PERMS_JSON"
    local output
    output=$(XDG_STATE_HOME="$state" bash "$CLEAN" "$root" 2>&1)
    assert_contains "$output" "$state/agent-fleet/permissions-backups" "the report says where the backups went"
    assert_not_contains "$output" "alongside" "the old 'backed up alongside each' wording is gone"
}
run_test "backup location: the report names the backup root" test_output_names_backup_root

# ── Summary ──────────────────────────────────────────────────────────────────

suite_summary
