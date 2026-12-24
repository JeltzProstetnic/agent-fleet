#!/usr/bin/env bash
# Tests for CFG-238: Telegram-to-inbox pre-launch automation
source "$(dirname "$0")/test-helpers.sh"

SCRIPT="$REPO_ROOT/setup/scripts/afleet.sh"

suite_header "telegram-inbox (CFG-238)"

# ── Helpers ──────────────────────────────────────────────────────────────────

create_telegram_env() {
    local dir="$TEST_TMPDIR/env"
    mkdir -p "$dir/cross-project"
    # Create empty inbox
    cat > "$dir/cross-project/inbox.md" << 'EOF'
# Cross-Project Inbox

| Source | Target | Task | Date | Parent |
|--------|--------|------|------|--------|
EOF
    # Create registry
    cat > "$dir/registry.md" << 'EOF'
# Project Registry

## Projects

| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |
|---------|----------|--------|------|--------------|----------|------|-------|-------|
| Alpha | P1 | — | `~/Alpha` | `example-user/Alpha` | wsl-host | research | active | |
| cfg-agent-fleet | P1 | — | `~/cfg-agent-fleet` | `example-user/cfg-agent-fleet` | wsl-host | meta | active | |
| social | P1 | — | `~/social` | `example-user/social` | wsl-host | marketing | active | |
| muse | P2 | — | `~/muse` | `example-user/muse` | wsl-host | code | active | |
EOF
    echo "$dir"
}

# Source afleet once; override env vars to use mock directories
_telegram_sourced=0
setup_telegram_test() {
    local env_dir="$1"
    if [[ "$_telegram_sourced" -eq 0 ]]; then
        AFLEET_SOURCE_ONLY=1 source "$SCRIPT"
        _telegram_sourced=1
    fi
    # Override paths to point at mock env
    INBOX_FILE="$env_dir/cross-project/inbox.md"
    REGISTRY="$env_dir/registry.md"
}

# Mock afd that returns canned JSON messages
create_mock_afd() {
    local dir="$1"
    local messages="$2"
    mkdir -p "$dir"
    cat > "$dir/afd" << MOCK
#!/usr/bin/env bash
if [[ "\$1" == "messages" ]]; then
    cat << 'MESSAGES'
$messages
MESSAGES
elif [[ "\$1" == "health" ]]; then
    echo "Status: ok  Uptime: 100s"
fi
MOCK
    chmod +x "$dir/afd"
}

# ── 1. No messages → no action ──────────────────────────────────────────────

test_no_messages_no_action() {
    local env_dir
    env_dir=$(create_telegram_env)

    create_mock_afd "$TEST_TMPDIR/bin" ""

    setup_telegram_test "$env_dir"

    local output
    output=$(PATH="$TEST_TMPDIR/bin:$PATH" telegram_inbox_check 2>&1)
    local rc=$?

    assert_eq "0" "$rc" "should return 0 when no messages"
    # Inbox should be unchanged (no new entries)
    local inbox_lines
    inbox_lines=$(grep -c '^\- \[ \]' "$env_dir/cross-project/inbox.md" 2>/dev/null; true)
    assert_eq "0" "$inbox_lines" "inbox should have no new entries"
}
run_test "no Telegram messages → no inbox entries" test_no_messages_no_action

# ── 2. Message with @project tag → correct project inbox entry ──────────────

test_tagged_message_creates_inbox_entry() {
    local env_dir
    env_dir=$(create_telegram_env)

    create_mock_afd "$TEST_TMPDIR/bin" '{"id":1,"message":"@social check the latest post engagement","timestamp":"2026-03-19T10:00:00Z","persona":null}'

    setup_telegram_test "$env_dir"

    local output
    output=$(PATH="$TEST_TMPDIR/bin:$PATH" telegram_inbox_check 2>&1)

    # CFG-1091: filed through inbox-file.sh into the per-project file, typed.
    local pf="$env_dir/cross-project/inbox/social.md"
    assert_file_exists "$pf" "per-project file for social must be created"
    assert_file_contains "$pf" '\*\*social\*\* \[work\]' "entry carries the project and a [work] tag"
    assert_file_contains "$pf" "check the latest post engagement" "inbox should contain message text"
    assert_file_contains "$pf" "Telegram" "inbox should note Telegram source"
    local legacy_lines
    legacy_lines=$(grep -c '^\- \[ \]' "$env_dir/cross-project/inbox.md" 2>/dev/null; true)
    assert_eq "0" "$legacy_lines" "the legacy inbox.md receives nothing"
}
run_test "message with @social tag → social inbox entry" test_tagged_message_creates_inbox_entry

# ── 3. Message without @tag → fallback to cfg-agent-fleet ───────────────────

test_untagged_message_goes_to_cfg() {
    local env_dir
    env_dir=$(create_telegram_env)

    create_mock_afd "$TEST_TMPDIR/bin" '{"id":2,"message":"remember to check the NAS backup","timestamp":"2026-03-19T10:05:00Z","persona":null}'

    setup_telegram_test "$env_dir"

    local output
    output=$(PATH="$TEST_TMPDIR/bin:$PATH" telegram_inbox_check 2>&1)

    local pf="$env_dir/cross-project/inbox/cfg-agent-fleet.md"
    assert_file_contains "$pf" "cfg-agent-fleet" "untagged message should go to cfg-agent-fleet"
    assert_file_contains "$pf" "remember to check the NAS backup" "inbox should contain message text"
}
run_test "message without @tag → cfg-agent-fleet inbox entry" test_untagged_message_goes_to_cfg

# ── 4. Message with @nonexistent tag → fallback to cfg-agent-fleet ──────────

test_unknown_tag_falls_back() {
    local env_dir
    env_dir=$(create_telegram_env)

    create_mock_afd "$TEST_TMPDIR/bin" '{"id":3,"message":"@nonexistent do something","timestamp":"2026-03-19T10:10:00Z","persona":null}'

    setup_telegram_test "$env_dir"

    local output
    output=$(PATH="$TEST_TMPDIR/bin:$PATH" telegram_inbox_check 2>&1)

    local pf="$env_dir/cross-project/inbox/cfg-agent-fleet.md"
    assert_file_contains "$pf" "cfg-agent-fleet" "unknown tag should fallback to cfg-agent-fleet"
    assert_file_contains "$pf" "@nonexistent do something" "inbox should preserve full message including unknown tag"
}
run_test "message with @nonexistent tag → cfg-agent-fleet fallback" test_unknown_tag_falls_back

# ── 5. Multiple messages → multiple inbox entries ───────────────────────────

test_multiple_messages() {
    local env_dir
    env_dir=$(create_telegram_env)

    create_mock_afd "$TEST_TMPDIR/bin" '{"id":4,"message":"@social post update","timestamp":"2026-03-19T10:00:00Z","persona":null}
{"id":5,"message":"@Alpha check submission status","timestamp":"2026-03-19T10:01:00Z","persona":null}
{"id":6,"message":"general reminder","timestamp":"2026-03-19T10:02:00Z","persona":null}'

    setup_telegram_test "$env_dir"

    local output
    output=$(PATH="$TEST_TMPDIR/bin:$PATH" telegram_inbox_check 2>&1)

    local entry_count
    entry_count=$(cat "$env_dir"/cross-project/inbox/*.md 2>/dev/null | grep -c '^\- \[ \]'; true)
    assert_eq "3" "$entry_count" "should create 3 inbox entries across the per-project files"

    assert_file_contains "$env_dir/cross-project/inbox/social.md" "social" "should have social entry"
    assert_file_contains "$env_dir/cross-project/inbox/alpha.md" "Alpha" "should have Alpha entry (file name folded)"
    assert_file_contains "$env_dir/cross-project/inbox/cfg-agent-fleet.md" "cfg-agent-fleet" "should have cfg fallback entry"

    # Check summary output
    assert_contains "$output" "3" "summary should mention count"
    assert_contains "$output" "Telegram" "summary should mention Telegram"
}
run_test "multiple messages → multiple inbox entries with summary" test_multiple_messages

# ── 6. Summary output format ────────────────────────────────────────────────

test_summary_shows_project_routing() {
    local env_dir
    env_dir=$(create_telegram_env)

    create_mock_afd "$TEST_TMPDIR/bin" '{"id":7,"message":"@social check metrics","timestamp":"2026-03-19T10:00:00Z","persona":null}
{"id":8,"message":"@social update profile","timestamp":"2026-03-19T10:01:00Z","persona":null}'

    setup_telegram_test "$env_dir"

    local output
    output=$(PATH="$TEST_TMPDIR/bin:$PATH" telegram_inbox_check 2>&1)

    assert_contains "$output" "social" "summary should list target projects"
}
run_test "summary shows project routing" test_summary_shows_project_routing

# ── 7. afd not available → graceful skip ────────────────────────────────────

test_afd_unavailable_skips() {
    local env_dir
    env_dir=$(create_telegram_env)

    # No mock afd — remove from PATH
    setup_telegram_test "$env_dir"

    local output
    output=$(PATH="/usr/bin:/bin" telegram_inbox_check 2>&1)
    local rc=$?

    assert_eq "0" "$rc" "should return 0 when afd unavailable"
    # Inbox unchanged
    local inbox_lines
    inbox_lines=$(grep -c '^\- \[ \]' "$env_dir/cross-project/inbox.md" 2>/dev/null; true)
    assert_eq "0" "$inbox_lines" "inbox should have no entries when afd unavailable"
}
run_test "afd not available → graceful skip" test_afd_unavailable_skips

# ── 7b. CFG-1664 (review H3): afd refuses to poll without a fleet id (exit 2) → one warning, nothing filed ────

test_afd_no_machine_id_warns() {
    local env_dir
    env_dir=$(create_telegram_env)
    mkdir -p "$TEST_TMPDIR/bin"
    cat > "$TEST_TMPDIR/bin/afd" << 'MOCK'
#!/usr/bin/env bash
if [[ "$1" == "messages" ]]; then
    echo "afd messages: AFD_MACHINE is not set — this machine has no fleet id (fixture). Nothing was polled." >&2
    exit 2
fi
MOCK
    chmod +x "$TEST_TMPDIR/bin/afd"
    setup_telegram_test "$env_dir"

    local output rc
    output=$(PATH="$TEST_TMPDIR/bin:/usr/bin:/bin" telegram_inbox_check 2>&1); rc=$?
    assert_eq "0" "$rc" "the launch goes on (return 0)"
    assert_contains "$output" "Warning: afd messages: AFD_MACHINE is not set" "the refusal is said once, not swallowed"
    local inbox_lines
    inbox_lines=$(grep -c '^\- \[ \]' "$env_dir/cross-project/inbox.md" 2>/dev/null; true)
    assert_eq "0" "$inbox_lines" "nothing filed"
}
run_test "CFG-1664 H3: afd refusing to poll without AFD_MACHINE → one warning, launch goes on" test_afd_no_machine_id_warns

# ── 8. Message with @tag at different positions ─────────────────────────────

test_tag_not_at_start() {
    local env_dir
    env_dir=$(create_telegram_env)

    create_mock_afd "$TEST_TMPDIR/bin" '{"id":9,"message":"hey @muse check gallery deployment","timestamp":"2026-03-19T10:00:00Z","persona":null}'

    setup_telegram_test "$env_dir"

    local output
    output=$(PATH="$TEST_TMPDIR/bin:$PATH" telegram_inbox_check 2>&1)

    assert_file_contains "$env_dir/cross-project/inbox/muse.md" "muse" "should find @tag even in middle of message"
}
run_test "@tag in middle of message still routes correctly" test_tag_not_at_start

# ── 9. Case-insensitive tag matching ────────────────────────────────────────

test_case_insensitive_tag() {
    local env_dir
    env_dir=$(create_telegram_env)

    create_mock_afd "$TEST_TMPDIR/bin" '{"id":10,"message":"@Social update bio","timestamp":"2026-03-19T10:00:00Z","persona":null}'

    setup_telegram_test "$env_dir"

    local output
    output=$(PATH="$TEST_TMPDIR/bin:$PATH" telegram_inbox_check 2>&1)

    assert_file_contains "$env_dir/cross-project/inbox/social.md" "social" "should match case-insensitive"
}
run_test "case-insensitive @tag matching" test_case_insensitive_tag

# ── 10. Inbox entry format ──────────────────────────────────────────────────

test_inbox_entry_format() {
    local env_dir
    env_dir=$(create_telegram_env)

    create_mock_afd "$TEST_TMPDIR/bin" '{"id":11,"message":"@Alpha review chapter 3 edits","timestamp":"2026-03-19T14:30:00Z","persona":null}'

    setup_telegram_test "$env_dir"

    PATH="$TEST_TMPDIR/bin:$PATH" telegram_inbox_check >/dev/null 2>&1

    # Entry format (inbox-file.sh, CFG-541/CFG-1091):
    #   - [ ] **project** [type] (P2; from Telegram YYYY-MM-DD): message text
    local entry
    entry=$(grep '^\- \[ \]' "$env_dir/cross-project/inbox/alpha.md" | head -1)
    assert_contains "$entry" "**Alpha**" "entry should have bold project name"
    assert_contains "$entry" "[work]" "a plain Telegram task is typed [work]"
    assert_contains "$entry" "review chapter 3 edits" "entry should have message text without @tag"
    assert_contains "$entry" "Telegram" "entry should note Telegram source"
    local today
    today=$(date +%Y-%m-%d)
    assert_contains "$entry" "$today" "entry should have date"
}
run_test "inbox entry follows standard format" test_inbox_entry_format

# ── 11. A leading [type] token picks the inbox type (CFG-1091) ───────────────
# The 11-03 Telegram items arrived untagged, which is what makes a queue undrainable
# (CFG-541). "[fact] @social …" files a fact; the token is not part of the body.

test_type_prefix_selects_type() {
    local env_dir
    env_dir=$(create_telegram_env)

    create_mock_afd "$TEST_TMPDIR/bin" '{"id":12,"message":"[fact] @social the handle changed to @fmt_theory","timestamp":"2026-03-19T14:30:00Z","persona":null}'

    setup_telegram_test "$env_dir"
    PATH="$TEST_TMPDIR/bin:$PATH" telegram_inbox_check >/dev/null 2>&1

    local entry
    entry=$(grep '^\- \[ \]' "$env_dir/cross-project/inbox/social.md" | head -1)
    assert_contains "$entry" "**social** [fact]" "the [fact] prefix becomes the type tag"
    assert_contains "$entry" "the handle changed to @fmt_theory" "body keeps the message"
    assert_not_contains "${entry#*): }" "[fact]" "the prefix token is not repeated in the body"
}
run_test "[type] prefix in a Telegram message selects the inbox type" test_type_prefix_selects_type

# ── Summary ──────────────────────────────────────────────────────────────────

suite_summary
