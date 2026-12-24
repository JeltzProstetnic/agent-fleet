#!/usr/bin/env bash
# Tests for afleet.sh session-lock prompt and worktree flow.
# Covers CFG bug: second afleet launch on locked project was launching CC anyway
# after user declined the prompt. New flow: worktree-or-quit, no steal.
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/lib-orphan-fixture.sh"

SCRIPT="$REPO_ROOT/setup/scripts/afleet.sh"

suite_header "afleet.sh: session-lock prompt + worktree mode"

# ── Shared fixture ────────────────────────────────────────────────────────────
# Builds a CONFIG_REPO sandbox with registry, session-lock.sh library,
# git-sync-check stub, and a mock mclaude that records invocation.

build_env() {
    local env="$TEST_TMPDIR/env"
    local home="$TEST_TMPDIR/home"
    mkdir -p "$env/setup/scripts" "$env/cross-project" "$home/.local/bin"

    cat > "$env/registry.md" << 'EOF'
# Project Registry

## Projects

| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |
|---------|----------|--------|------|--------------|----------|------|-------|-------|
| alpha | P1 | — | `~/alpha` | `t/alpha` | m1 | code | active | |
EOF

    cat > "$env/cross-project/dashboard-cache.md" << 'EOF'
# Dashboard Cache

| Project | Priority | Parent | Path | Type | Tasks | Size | Deadline | P1Names | LastDone |
|---------|----------|--------|------|------|-------|------|----------|---------|----------|
| alpha | P1 | — | ~/alpha | code | 1 open | 1M |  |  |  |
EOF

    # Copy the real session-lock.sh so the library being tested is the actual one.
    cp "$REPO_ROOT/setup/scripts/session-lock.sh" "$env/setup/scripts/session-lock.sh"

    # Stub git-sync-check.sh so pre_launch_sync doesn't try to hit the network
    cat > "$env/setup/scripts/git-sync-check.sh" << 'STUB'
#!/usr/bin/env bash
exit 0
STUB
    chmod +x "$env/setup/scripts/git-sync-check.sh"

    # Stub sync.sh (deploy is a no-op in tests)
    cat > "$env/sync.sh" << 'STUB'
#!/usr/bin/env bash
exit 0
STUB
    chmod +x "$env/sync.sh"

    # Mock mclaude — writes a marker so we can assert whether CC was launched
    cat > "$home/.local/bin/mclaude" << MOCK
#!/usr/bin/env bash
echo "MOCK_MCLAUDE_CALLED cwd=\$(pwd)" >> "$TEST_TMPDIR/mclaude.log"
MOCK
    chmod +x "$home/.local/bin/mclaude"

    echo "$env|$home"
}

# Initialize a target project as a real git repo so `git worktree` works
init_project() {
    local dir="$1"
    mkdir -p "$dir/.claude"
    touch "$dir/CLAUDE.md"
    git -C "$dir" init -q -b main
    git -C "$dir" add -A
    git -C "$dir" -c user.name=test -c user.email=t@t commit -q -m "init"
}

# Create a lock file pointing at a live PID (a local sleep we start + trap clean)
write_live_lock() {
    local project_dir="$1"
    local pid="$2"
    local host
    host=$(cat /etc/hostname 2>/dev/null || hostname)
    cat > "$project_dir/.claude/.session-lock" <<JSON
{"machine":"$host","pid":$pid,"user":"test","sessionId":"other-sess-$pid","timestamp":"$(date -u +"%Y-%m-%dT%H:%M:%SZ")"}
JSON
}

# Run a shell function under a wall-clock bound (CFG-474). `timeout` cannot wrap
# a function, and post_session_cleanup calls exit, so it needs a subshell anyway.
# The bound is the point: a prompt that blocks must FAIL this suite, never hang
# it — the original defect cost 128 tests with no summary and no exit code.
run_bounded() {
    local secs="$1"; shift
    ( "$@" >/dev/null 2>&1 ) &
    local pid=$! waited=0
    while kill -0 "$pid" 2>/dev/null && [ "$waited" -lt "$secs" ]; do
        sleep 1; waited=$((waited + 1))
    done
    if kill -0 "$pid" 2>/dev/null; then
        kill -9 "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
        printf "${RED}    BLOCKED: call did not return within ${secs}s${RESET}\n" >&2
        return 124
    fi
    wait "$pid" 2>/dev/null || true
    return 0
}

# ── Case 1: no lock → mclaude is launched ─────────────────────────────────────

test_no_lock_launches_mclaude() {
    local pair env home
    pair=$(build_env); env="${pair%|*}"; home="${pair#*|}"
    local project="$home/alpha"
    init_project "$project"

    CONFIG_REPO="$env" HOME="$home" PATH="$home/.local/bin:$PATH" AFLEET_DRY_RUN=1 \
        bash "$SCRIPT" alpha </dev/null >/dev/null 2>&1 || true

    # DRY_RUN prints the "would cd" line so mclaude.log won't appear — look at stdout instead.
    local out
    out=$(CONFIG_REPO="$env" HOME="$home" PATH="$home/.local/bin:$PATH" AFLEET_DRY_RUN=1 \
        bash "$SCRIPT" alpha </dev/null 2>&1)
    assert_contains "$out" "DRY_RUN: would cd to $project" "no-lock path must reach launch" || return 1
}
run_test "no lock → launches normally" test_no_lock_launches_mclaude

# ── CFG-649: the AFD lock names the machine even without `hostname` ──────────
# afleet passed `$(hostname)` with no fallback into afd_lock_acquire, so on a
# SteamOS box without the binary the session mutex recorded an EMPTY machine —
# the one place where a wrong answer is a double-leader.

test_afd_lock_machine_name_without_hostname_binary() {
    local pair env home
    pair=$(build_env); env="${pair%|*}"; home="${pair#*|}"
    local project="$home/alpha"
    init_project "$project"
    # Stub afd-lib.sh: record the machine argument instead of calling a server.
    mkdir -p "$env/afd/lib"
    cat > "$env/afd/lib/afd-lib.sh" <<'STUB'
afd_lock_acquire() { printf '%s\n' "${2:-}" > "$AFD_STUB_RECORD"; return 0; }
STUB
    local me; me=$(uname -n)
    [[ -n "$me" ]] || { echo "FAIL: uname -n gave nothing; cannot run this case"; return 1; }
    local record="$TEST_TMPDIR/afd-machine"

    CONFIG_REPO="$env" HOME="$home" PATH="$(shadow_hostname_missing):$home/.local/bin:$PATH" \
        AFD_TOKEN="stub-token" AFD_STUB_RECORD="$record" AFLEET_DRY_RUN=1 \
        bash "$SCRIPT" alpha </dev/null >/dev/null 2>&1 || true

    assert_file_exists "$record" "precondition: the afd lock path must have been reached" || return 1
    assert_eq "$me" "$(cat "$record")" "the lock must record the machine name resolved without the hostname binary"
}
run_test "afd lock records the machine name without the hostname binary (CFG-649)" \
    test_afd_lock_machine_name_without_hostname_binary

# ── CFG-1664 S0: the lock names the fleet machine id the afd client speaks as ──
# AFD_MACHINE (the environment, else ~/.afd-env), else the hostname — never SCHED_MACHINE (review H3: that is the
# machine overlay's name, "steamos" on BOTH Decks).
test_afd_lock_machine_from_fleet_id() {
    local pair env home
    pair=$(build_env); env="${pair%|*}"; home="${pair#*|}"
    local project="$home/alpha"
    init_project "$project"
    mkdir -p "$env/afd/lib"
    cat > "$env/afd/lib/afd-lib.sh" <<'STUB'
afd_lock_acquire() { printf '%s\n' "${2:-}" > "$AFD_STUB_RECORD"; return 0; }
STUB
    local record="$TEST_TMPDIR/afd-machine-id"
    CONFIG_REPO="$env" HOME="$home" PATH="$home/.local/bin:$PATH" AFD_TOKEN="stub-token" AFD_STUB_RECORD="$record" \
        AFD_MACHINE="wsl" AFLEET_DRY_RUN=1 bash "$SCRIPT" alpha </dev/null >/dev/null 2>&1 || true
    assert_eq "wsl" "$(cat "$record" 2>/dev/null)" "AFD_MACHINE in the environment names the lock's machine"
    printf 'AFD_URL=http://[::1]:9\nAFD_TOKEN=x\nAFD_MACHINE=z8\n' > "$home/.afd-env"
    CONFIG_REPO="$env" HOME="$home" PATH="$home/.local/bin:$PATH" AFD_TOKEN="stub-token" AFD_STUB_RECORD="$record" \
        SCHED_MACHINE="deck" AFLEET_DRY_RUN=1 env -u AFD_MACHINE bash "$SCRIPT" alpha </dev/null >/dev/null 2>&1 || true
    assert_eq "z8" "$(cat "$record" 2>/dev/null)" "…else ~/.afd-env's AFD_MACHINE (SCHED_MACHINE in the environment is ignored)"
    rm -f "$home/.afd-env"
    CONFIG_REPO="$env" HOME="$home" PATH="$home/.local/bin:$PATH" AFD_TOKEN="stub-token" AFD_STUB_RECORD="$record" \
        SCHED_MACHINE="steamos" AFLEET_DRY_RUN=1 env -u AFD_MACHINE bash "$SCRIPT" alpha </dev/null >/dev/null 2>&1 || true
    assert_neq "steamos" "$(cat "$record" 2>/dev/null)" "…never SCHED_MACHINE (the shared overlay name, review H3)"
    assert_eq "$(hostname)" "$(cat "$record" 2>/dev/null)" "…else the hostname, as before CFG-1664"
}
run_test "afd lock records AFD_MACHINE / ~/.afd-env, else the hostname — never SCHED_MACHINE (CFG-1664 S0, H3)" \
    test_afd_lock_machine_from_fleet_id

# ── Case 2: live lock + 'q' → no launch, exit 0 ───────────────────────────────

test_live_lock_q_aborts() {
    local pair env home
    pair=$(build_env); env="${pair%|*}"; home="${pair#*|}"
    local project="$home/alpha"
    init_project "$project"

    sleep 60 & local other_pid=$!
    write_live_lock "$project" "$other_pid"

    # CFG-670: feed through the prompt's own seam, not stdin. The real read
    # targets /dev/tty, which wins over a pipe wherever a controlling terminal
    # exists — so a piped answer is silently ignored and this blocks forever
    # under tmux, while passing under a Claude Code Bash call, which has no tty.
    printf 'q\n' > "$TEST_TMPDIR/answer-q-abort"
    local out rc=0
    out=$(CONFIG_REPO="$env" HOME="$home" PATH="$home/.local/bin:$PATH" \
        AFLEET_PROMPT_INPUT="$TEST_TMPDIR/answer-q-abort" \
        AFLEET_DRY_RUN=1 bash "$SCRIPT" alpha </dev/null 2>&1) || rc=$?

    kill "$other_pid" 2>/dev/null || true
    wait "$other_pid" 2>/dev/null || true

    assert_eq "0" "$rc" "quit path should exit 0 (clean no-op)" || return 1
    assert_not_contains "$out" "DRY_RUN: would cd" "mclaude must NOT be launched after 'q'" || return 1
    assert_not_contains "$out" "launching anyway" "must not fall through to 'launching anyway' branch" || return 1
}
run_test "live lock + 'q' → abort, no launch" test_live_lock_q_aborts

# ── Case 3: live lock + empty (Enter) → private copy, NOT quit ────────────────
# CFG-533. Was "Enter = quit". A user new to the fleet (2026-08-21)
# read the prompt, did not know what a worktree was, pressed Enter, and reported
# the multi-session feature as broken. Enter must now take the safe path, which is
# the one that loses no work: a private copy. Quitting is the destructive answer
# here — it throws away the user's intent to work.

test_live_lock_enter_takes_private_copy() {
    local pair env home
    pair=$(build_env); env="${pair%|*}"; home="${pair#*|}"
    local project="$home/alpha"
    init_project "$project"

    sleep 60 & local other_pid=$!
    write_live_lock "$project" "$other_pid"

    printf '\n' > "$TEST_TMPDIR/answer-enter"
    local out rc=0
    out=$(CONFIG_REPO="$env" HOME="$home" PATH="$home/.local/bin:$PATH" \
        AFLEET_PROMPT_INPUT="$TEST_TMPDIR/answer-enter" \
        AFLEET_DRY_RUN=1 bash "$SCRIPT" alpha 2>&1) || rc=$?

    kill "$other_pid" 2>/dev/null || true
    wait "$other_pid" 2>/dev/null || true

    assert_eq "0" "$rc" || return 1
    assert_contains "$out" "DRY_RUN: would cd to $home/.afleet-worktrees/alpha-" \
        "Enter must open a private copy, not quit" || return 1
    # The other session's lock must survive untouched.
    local lock_content
    lock_content=$(cat "$project/.claude/.session-lock")
    assert_contains "$lock_content" "\"pid\":$other_pid" "main lock must not be clobbered" || return 1
}
run_test "live lock + Enter → private copy (not quit)" test_live_lock_enter_takes_private_copy

# ── Case 3b: 'j' and 'y' are accepted as yes ──────────────────────────────────
# The user is Austrian and the fleet is bilingual; 'j' for ja must not silently quit.

test_live_lock_ja_takes_private_copy() {
    local pair env home
    pair=$(build_env); env="${pair%|*}"; home="${pair#*|}"
    local project="$home/alpha"
    init_project "$project"

    sleep 60 & local other_pid=$!
    write_live_lock "$project" "$other_pid"

    printf 'j\n' > "$TEST_TMPDIR/answer-ja"
    local out rc=0
    out=$(CONFIG_REPO="$env" HOME="$home" PATH="$home/.local/bin:$PATH" \
        AFLEET_PROMPT_INPUT="$TEST_TMPDIR/answer-ja" \
        AFLEET_DRY_RUN=1 bash "$SCRIPT" alpha 2>&1) || rc=$?

    kill "$other_pid" 2>/dev/null || true
    wait "$other_pid" 2>/dev/null || true

    assert_contains "$out" "DRY_RUN: would cd to $home/.afleet-worktrees/alpha-" \
        "'j' (ja) must open a private copy" || return 1
}
run_test "live lock + 'j' → private copy" test_live_lock_ja_takes_private_copy

# ── Case 4: unknown input re-asks instead of silently quitting ────────────────
# The old prompt mapped EVERY unrecognised keystroke to quit with no feedback, so
# a user who typed anything hopeful ('?', 'help', 'yes') was told only
# "Session not started." Unknown input must say so and re-offer the choice.

test_live_lock_garbage_reprompts_then_quits() {
    local pair env home
    pair=$(build_env); env="${pair%|*}"; home="${pair#*|}"
    local project="$home/alpha"
    init_project "$project"

    sleep 60 & local other_pid=$!
    write_live_lock "$project" "$other_pid"

    # garbage, then an explicit quit
    printf 'xyz\nq\n' > "$TEST_TMPDIR/answer-garbage"
    local out rc=0
    out=$(CONFIG_REPO="$env" HOME="$home" PATH="$home/.local/bin:$PATH" \
        AFLEET_PROMPT_INPUT="$TEST_TMPDIR/answer-garbage" \
        AFLEET_DRY_RUN=1 bash "$SCRIPT" alpha 2>&1) || rc=$?

    kill "$other_pid" 2>/dev/null || true
    wait "$other_pid" 2>/dev/null || true

    assert_eq "0" "$rc" || return 1
    assert_contains "$out" "not one of the options" "garbage must be named as such, not silently quit" || return 1
    assert_not_contains "$out" "DRY_RUN: would cd" "explicit quit after garbage must not launch" || return 1
}
run_test "live lock + garbage → re-asks, then quits on 'q'" test_live_lock_garbage_reprompts_then_quits

# ── Case 4b: '?' explains without scolding ───────────────────────────────────

test_live_lock_question_mark_explains() {
    local pair env home
    pair=$(build_env); env="${pair%|*}"; home="${pair#*|}"
    local project="$home/alpha"
    init_project "$project"

    sleep 60 & local other_pid=$!
    write_live_lock "$project" "$other_pid"

    printf '?\nq\n' > "$TEST_TMPDIR/answer-help"
    local out
    out=$(CONFIG_REPO="$env" HOME="$home" PATH="$home/.local/bin:$PATH" \
        AFLEET_PROMPT_INPUT="$TEST_TMPDIR/answer-help" \
        AFLEET_DRY_RUN=1 bash "$SCRIPT" alpha 2>&1) || true

    kill "$other_pid" 2>/dev/null || true
    wait "$other_pid" 2>/dev/null || true

    assert_not_contains "$out" "not one of the options" "'?' is a valid request, not an error" || return 1
    # explanation appears at least twice: once up front, once for '?'
    local n
    n=$(printf '%s\n' "$out" | grep -c 'private copy' || true)
    [ "${n:-0}" -ge 2 ] || { printf "    expected explanation twice, saw %s\n" "$n" >&2; return 1; }
}
run_test "live lock + '?' → explains again, no scolding" test_live_lock_question_mark_explains

# ── Case 4c: prompt is comprehensible to someone who does not know the jargon ──
# The regression this whole group exists for: the prompt described the safe option
# ONLY as "Open in isolated git worktree (follower mode)" — three unexplained terms.

test_prompt_explains_in_plain_language() {
    local pair env home
    pair=$(build_env); env="${pair%|*}"; home="${pair#*|}"
    local project="$home/alpha"
    init_project "$project"

    sleep 60 & local other_pid=$!
    write_live_lock "$project" "$other_pid"

    printf 'q\n' > "$TEST_TMPDIR/answer-plain"
    local out
    out=$(CONFIG_REPO="$env" HOME="$home" PATH="$home/.local/bin:$PATH" \
        AFLEET_PROMPT_INPUT="$TEST_TMPDIR/answer-plain" \
        AFLEET_DRY_RUN=1 bash "$SCRIPT" alpha 2>&1) || true

    kill "$other_pid" 2>/dev/null || true
    wait "$other_pid" 2>/dev/null || true

    assert_contains "$out" "private copy" "safe option must be described in plain words" || return 1
    assert_contains "$out" "not disturbed" "must say the other session is unaffected" || return 1
    assert_contains "$out" "[?]" "must offer a way to ask what this means" || return 1
}
run_test "prompt explains itself in plain language" test_prompt_explains_in_plain_language

# ── Case 4d: no interactive terminal → quit, never an unattended worktree ─────

test_no_tty_does_not_create_worktree() {
    local pair env home
    pair=$(build_env); env="${pair%|*}"; home="${pair#*|}"
    local project="$home/alpha"
    init_project "$project"

    sleep 60 & local other_pid=$!
    write_live_lock "$project" "$other_pid"

    : > "$TEST_TMPDIR/answer-empty"   # immediate EOF
    local out rc=0
    out=$(CONFIG_REPO="$env" HOME="$home" PATH="$home/.local/bin:$PATH" \
        AFLEET_PROMPT_INPUT="$TEST_TMPDIR/answer-empty" \
        AFLEET_DRY_RUN=1 bash "$SCRIPT" alpha </dev/null 2>&1) || rc=$?

    kill "$other_pid" 2>/dev/null || true
    wait "$other_pid" 2>/dev/null || true

    assert_eq "0" "$rc" || return 1
    assert_not_contains "$out" "DRY_RUN: would cd" "EOF must not launch" || return 1
    if [ -d "$home/.afleet-worktrees" ]; then
        printf "    EOF must not create a worktree unattended\n" >&2
        return 1
    fi
}
run_test "no answer possible (EOF) → quit, no worktree" test_no_tty_does_not_create_worktree

# ── Case 5: prompt must NOT offer steal / continue-anyway ─────────────────────

test_prompt_has_no_steal_option() {
    local pair env home
    pair=$(build_env); env="${pair%|*}"; home="${pair#*|}"
    local project="$home/alpha"
    init_project "$project"

    sleep 60 & local other_pid=$!
    write_live_lock "$project" "$other_pid"

    # CFG-670: same seam, same reason as case 2 above.
    printf 'q\n' > "$TEST_TMPDIR/answer-q-nosteal"
    local out
    out=$(CONFIG_REPO="$env" HOME="$home" PATH="$home/.local/bin:$PATH" \
        AFLEET_PROMPT_INPUT="$TEST_TMPDIR/answer-q-nosteal" \
        AFLEET_DRY_RUN=1 bash "$SCRIPT" alpha </dev/null 2>&1) || true

    kill "$other_pid" 2>/dev/null || true
    wait "$other_pid" 2>/dev/null || true

    assert_not_contains "$out" "Continue anyway" "old Y/N prompt text must be gone" || return 1
    assert_not_contains "$out" "(y/N)" "no y/N prompt" || return 1
    assert_contains "$out" "worktree" "must mention worktree option" || return 1
}
run_test "prompt has no steal option, mentions worktree" test_prompt_has_no_steal_option

# ── Case 6: live lock + 'w' → creates worktree under ~/.afleet-worktrees ──────

test_live_lock_w_creates_worktree() {
    local pair env home
    pair=$(build_env); env="${pair%|*}"; home="${pair#*|}"
    local project="$home/alpha"
    init_project "$project"

    sleep 60 & local other_pid=$!
    write_live_lock "$project" "$other_pid"

    local out
    # The answer goes through the AFLEET_PROMPT_INPUT seam like every other prompt test: afleet reads /dev/tty first, so
    # an answer piped on stdin let a run inside a tmux job read the REAL pane terminal and stop on SIGTTIN (2026-11-30).
    printf 'w\n' > "$TEST_TMPDIR/answer-w"
    out=$(CONFIG_REPO="$env" HOME="$home" PATH="$home/.local/bin:$PATH" AFLEET_PROMPT_INPUT="$TEST_TMPDIR/answer-w" \
        AFLEET_DRY_RUN=1 bash "$SCRIPT" alpha 2>&1 </dev/null) || true

    kill "$other_pid" 2>/dev/null || true
    wait "$other_pid" 2>/dev/null || true

    # Worktree dir must exist under the sandbox HOME
    local wt_root="$home/.afleet-worktrees"
    assert_dir_exists "$wt_root" "worktree root must be under \$HOME/.afleet-worktrees" || return 1
    # At least one alpha worktree subdirectory
    local count
    count=$(find "$wt_root" -maxdepth 1 -mindepth 1 -type d -name 'alpha-*' 2>/dev/null | wc -l)
    assert_neq "0" "$count" "at least one alpha-* worktree subdir must be created" || return 1

    # DRY_RUN must now target the worktree path, not the main repo
    assert_contains "$out" "DRY_RUN: would cd to $wt_root/alpha-" \
        "DRY_RUN should cd into worktree, not main project" || return 1

    # Main project's lock file must be UNTOUCHED (still the other session's)
    assert_file_exists "$project/.claude/.session-lock" || return 1
    local lock_content
    lock_content=$(cat "$project/.claude/.session-lock")
    assert_contains "$lock_content" "\"pid\":$other_pid" "main lock must not be clobbered" || return 1
}
run_test "live lock + 'w' → worktree created, main lock preserved" test_live_lock_w_creates_worktree

# ── Case 7: stale lock (dead PID) → auto-clears, launches normally ────────────

test_stale_lock_auto_clears() {
    local pair env home
    pair=$(build_env); env="${pair%|*}"; home="${pair#*|}"
    local project="$home/alpha"
    init_project "$project"

    # Pick a PID that's definitely dead — spawn and wait for it
    ( : ) & local dead_pid=$!
    wait "$dead_pid" 2>/dev/null || true
    write_live_lock "$project" "$dead_pid"

    local out rc=0
    out=$(CONFIG_REPO="$env" HOME="$home" PATH="$home/.local/bin:$PATH" \
        AFLEET_DRY_RUN=1 bash "$SCRIPT" alpha </dev/null 2>&1) || rc=$?

    assert_eq "0" "$rc" "stale lock must not block" || return 1
    assert_contains "$out" "DRY_RUN: would cd to $project" "stale lock should auto-clear and launch" || return 1
}
run_test "stale lock (dead PID) auto-clears and launches" test_stale_lock_auto_clears

# ── Case 8: post_session_cleanup with empty worktree → auto-removes ───────────

test_cleanup_removes_empty_worktree() {
    local pair env home
    pair=$(build_env); env="${pair%|*}"; home="${pair#*|}"
    local project="$home/alpha"
    init_project "$project"

    # Manually create a worktree as the fix's code would
    local wt="$home/.afleet-worktrees/alpha-testempty"
    git -C "$project" worktree add -q -b afleet-wt-testempty "$wt"

    # Source afleet.sh in library mode
    AFLEET_SOURCE_ONLY=1 CONFIG_REPO="$env" HOME="$home" \
        source "$SCRIPT" 2>/dev/null

    TARGET_DIR="$wt"
    TARGET_NAME="alpha"
    AFLEET_WORKTREE_MODE=1
    AFLEET_WORKTREE_MAIN="$project"
    AFLEET_WORKTREE_BRANCH="afleet-wt-testempty"
    MCLAUDE_EXIT=0

    # Run cleanup — should remove worktree since it's empty
    # Subshell because post_session_cleanup ends with `exit $MCLAUDE_EXIT`
    ( post_session_cleanup </dev/null >/dev/null 2>&1 ) || true

    assert_file_not_exists "$wt/CLAUDE.md" "empty worktree should be removed" || return 1
    # Branch should also be gone
    if git -C "$project" rev-parse --verify afleet-wt-testempty >/dev/null 2>&1; then
        printf "${RED}    branch afleet-wt-testempty should have been deleted${RESET}\n" >&2
        return 1
    fi
}
run_test "cleanup removes empty worktree and branch" test_cleanup_removes_empty_worktree

# ── Case 9: cleanup with commits + 'n' → preserves worktree ──────────────────

test_cleanup_preserves_worktree_on_no() {
    local pair env home
    pair=$(build_env); env="${pair%|*}"; home="${pair#*|}"
    local project="$home/alpha"
    init_project "$project"

    local wt="$home/.afleet-worktrees/alpha-testpreserve"
    git -C "$project" worktree add -q -b afleet-wt-testpreserve "$wt"
    echo "content" > "$wt/file.txt"
    git -C "$wt" add -A
    git -C "$wt" -c user.name=t -c user.email=t@t commit -q -m "wt commit"

    AFLEET_SOURCE_ONLY=1 CONFIG_REPO="$env" HOME="$home" \
        source "$SCRIPT" 2>/dev/null

    TARGET_DIR="$wt"
    TARGET_NAME="alpha"
    AFLEET_WORKTREE_MODE=1
    AFLEET_WORKTREE_MAIN="$project"
    AFLEET_WORKTREE_BRANCH="afleet-wt-testpreserve"
    MCLAUDE_EXIT=0

    # Feed the answer through the prompt's own input seam, not stdin: the real
    # read targets /dev/tty, which wins over a pipe wherever a controlling
    # terminal exists (CFG-474).
    printf 'n\n' > "$TEST_TMPDIR/answer-n"
    AFLEET_PROMPT_INPUT="$TEST_TMPDIR/answer-n" run_bounded 15 post_session_cleanup || return 1

    assert_file_exists "$wt/file.txt" "worktree should be preserved after 'n' answer" || return 1
    if ! git -C "$project" rev-parse --verify afleet-wt-testpreserve >/dev/null 2>&1; then
        printf "${RED}    branch afleet-wt-testpreserve should still exist${RESET}\n" >&2
        return 1
    fi
}
run_test "cleanup preserves worktree after 'n'" test_cleanup_preserves_worktree_on_no

# ── Case 10: cleanup with commits + 'y' ff-mergeable → merges and removes ─────

test_cleanup_merges_on_yes() {
    local pair env home
    pair=$(build_env); env="${pair%|*}"; home="${pair#*|}"
    local project="$home/alpha"
    init_project "$project"

    local wt="$home/.afleet-worktrees/alpha-testmerge"
    git -C "$project" worktree add -q -b afleet-wt-testmerge "$wt"
    echo "merged content" > "$wt/merged.txt"
    git -C "$wt" add -A
    git -C "$wt" -c user.name=t -c user.email=t@t commit -q -m "wt merge commit"

    AFLEET_SOURCE_ONLY=1 CONFIG_REPO="$env" HOME="$home" \
        source "$SCRIPT" 2>/dev/null

    TARGET_DIR="$wt"
    TARGET_NAME="alpha"
    AFLEET_WORKTREE_MODE=1
    AFLEET_WORKTREE_MAIN="$project"
    AFLEET_WORKTREE_BRANCH="afleet-wt-testmerge"
    MCLAUDE_EXIT=0

    printf 'y\n' > "$TEST_TMPDIR/answer-y"
    AFLEET_PROMPT_INPUT="$TEST_TMPDIR/answer-y" run_bounded 15 post_session_cleanup || return 1

    # Main repo main branch should now contain merged.txt
    assert_file_exists "$project/merged.txt" "merged file should now be in main branch" || return 1
    # Worktree and branch should be gone
    assert_file_not_exists "$wt/merged.txt" "worktree should be removed after merge" || return 1
    if git -C "$project" rev-parse --verify afleet-wt-testmerge >/dev/null 2>&1; then
        printf "${RED}    branch afleet-wt-testmerge should have been deleted${RESET}\n" >&2
        return 1
    fi
}
run_test "cleanup ff-merges worktree and removes on 'y'" test_cleanup_merges_on_yes

# ── Case 11 (CFG-474): the prompt must not block when a real terminal exists ──
# The cleanup prompt reads /dev/tty, which wins over a pipe. Every runner that
# lacks a controlling terminal silently took the fallback path, so this suite
# passed in CI and hung forever the moment a human ran it — 128 tests in, with
# no summary and no exit code. `script` allocates a pty, reproducing that exact
# condition, so this test fails by timeout if the input seam ever regresses.

test_prompt_does_not_block_under_a_real_tty() {
    local pair env home
    pair=$(build_env); env="${pair%|*}"; home="${pair#*|}"
    local project="$home/alpha"
    init_project "$project"

    local wt="$home/.afleet-worktrees/alpha-ttyseam"
    git -C "$project" worktree add -q -b afleet-wt-ttyseam "$wt"
    echo "content" > "$wt/file.txt"
    git -C "$wt" add -A
    git -C "$wt" -c user.name=t -c user.email=t@t commit -q -m "wt commit"

    printf 'n\n' > "$TEST_TMPDIR/answer-tty"

    cat > "$TEST_TMPDIR/run-cleanup.sh" << EOF
#!/usr/bin/env bash
AFLEET_SOURCE_ONLY=1 CONFIG_REPO="$env" HOME="$home" source "$SCRIPT" 2>/dev/null
TARGET_DIR="$wt"
TARGET_NAME="alpha"
AFLEET_WORKTREE_MODE=1
AFLEET_WORKTREE_MAIN="$project"
AFLEET_WORKTREE_BRANCH="afleet-wt-ttyseam"
MCLAUDE_EXIT=0
( AFLEET_PROMPT_INPUT="$TEST_TMPDIR/answer-tty" post_session_cleanup >/dev/null 2>&1 ) || true
touch "$TEST_TMPDIR/cleanup-returned"
EOF
    chmod +x "$TEST_TMPDIR/run-cleanup.sh"

    # Assert on a marker FILE, not on script(1)'s stdout: whether `script`
    # mirrors to a pipe varies with whether the caller itself owns a terminal,
    # which made an stdout-based assertion pass standalone and fail under
    # run.sh in tmux. stdin is /dev/null so script never contends for the
    # caller's terminal; the child still gets its own pty, which is the whole
    # point of the reproduction.
    timeout 20 script -q -e -c "bash $TEST_TMPDIR/run-cleanup.sh" /dev/null \
        </dev/null >/dev/null 2>&1 || true

    assert_file_exists "$TEST_TMPDIR/cleanup-returned" \
        "cleanup prompt must return when a controlling terminal exists" || return 1
    assert_file_exists "$wt/file.txt" "'n' answer must still preserve the worktree" || return 1
}
run_test "cleanup prompt does not block under a real tty (CFG-474)" test_prompt_does_not_block_under_a_real_tty

# ── CFG-788: a dry run leaves NO lock behind (local or afd) ──────────────────
# Measured 2026-10-20: AFLEET_DRY_RUN=1 took the afd lock + the local .session-lock and
# never released either, so the next REAL launch saw "another session is working here".

test_dry_run_releases_locks() {
    local pair env home
    pair=$(build_env); env="${pair%|*}"; home="${pair#*|}"
    local project="$home/alpha"
    init_project "$project"
    mkdir -p "$env/afd/lib"
    cat > "$env/afd/lib/afd-lib.sh" <<'STUB'
afd_lock_acquire() { echo "acquire $1" >> "$AFD_STUB_RECORD"; return 0; }
afd_lock_release() { echo "release $1" >> "$AFD_STUB_RECORD"; return 0; }
STUB
    local record="$TEST_TMPDIR/afd-calls"; : > "$record"
    CONFIG_REPO="$env" HOME="$home" PATH="$home/.local/bin:$PATH" \
        AFD_TOKEN="stub-token" AFD_STUB_RECORD="$record" AFLEET_DRY_RUN=1 \
        bash "$SCRIPT" alpha </dev/null >/dev/null 2>&1 || true
    assert_file_not_exists "$project/.claude/.session-lock" "dry run leaves no local .session-lock" || return 1
    assert_file_contains "$record" "acquire alpha" "precondition: the dry run exercised the afd lock path" || return 1
    assert_file_contains "$record" "release alpha" "dry run releases the afd lock it took"
}
run_test "CFG-788: AFLEET_DRY_RUN=1 releases the local and afd locks it took" test_dry_run_releases_locks

test_dry_run_flag() {
    local pair env home
    pair=$(build_env); env="${pair%|*}"; home="${pair#*|}"
    local project="$home/alpha"
    init_project "$project"
    local out
    out=$(CONFIG_REPO="$env" HOME="$home" PATH="$home/.local/bin:$PATH" \
        bash "$SCRIPT" --dry-run alpha </dev/null 2>&1)
    assert_contains "$out" "DRY_RUN: would cd to $project" "--dry-run is accepted as a flag" || return 1
    assert_file_not_exists "$project/.claude/.session-lock" "--dry-run leaves no local lock"
}
run_test "CFG-788: --dry-run flag works like AFLEET_DRY_RUN=1" test_dry_run_flag

# ── CFG-1150: a session left behind by its closed terminal can be ended from the prompt ──────────────────
# The user, 2026-11-29: "why dont we have an option to remove a stale lock and clean up the hung session, after all it
# was detected as stale for some reason." The lock's pid is dead (the af that wrote it went with its terminal),
# but Claude Code lives on under a script(1) that has no terminal — an ORPHAN. Only then does the prompt offer
# [e]: end it (a clean /exit when possible, else the hangup its terminal never delivered) and start here.

orphan_env() {   # <env> — the orphan library beside the copied session-lock.sh
    cp "$REPO_ROOT/setup/scripts/session-orphan.sh" "$1/setup/scripts/session-orphan.sh"
}
dead_pid() { sleep 0 & local p=$!; wait "$p" 2>/dev/null; echo "$p"; }

test_orphan_offered_and_ended() {
    local pair env home; pair=$(build_env); env="${pair%|*}"; home="${pair#*|}"; orphan_env "$env"
    local project="$home/alpha"; init_project "$project"
    write_live_lock "$project" "$(dead_pid)"
    local s c h; read -r s c h < <(orphan_spawn orphan "$project")
    printf 'e\n' > "$TEST_TMPDIR/answer-e"
    local out rc=0
    out=$(CONFIG_REPO="$env" HOME="$home" PATH="$home/.local/bin:$PATH" _CC_PROC_RE="^$ORPHAN_CC_NAME" \
        AFLEET_PROMPT_INPUT="$TEST_TMPDIR/answer-e" AFLEET_DRY_RUN=1 bash "$SCRIPT" alpha </dev/null 2>&1) || rc=$?
    local st; kill -0 "$c" 2>/dev/null && st=alive || st=gone
    orphan_cleanup
    assert_contains "$out" "[e]" "the prompt offers [e] for a session left without a terminal" || return 1
    assert_contains "$out" "$c" "naming its pid" || return 1
    assert_eq "gone" "$st" "after 'e' the orphan is gone" || return 1
    assert_contains "$out" "DRY_RUN: would cd to $project" "and af starts here: $out"
}
run_test "CFG-1150: stale lock + orphaned session → [e] offered; 'e' ends it and af starts here" test_orphan_offered_and_ended

test_orphan_q_leaves_it_alone() {
    local pair env home; pair=$(build_env); env="${pair%|*}"; home="${pair#*|}"; orphan_env "$env"
    local project="$home/alpha"; init_project "$project"
    write_live_lock "$project" "$(dead_pid)"
    local s c h; read -r s c h < <(orphan_spawn orphan "$project")
    printf 'q\n' > "$TEST_TMPDIR/answer-q"
    local out; out=$(CONFIG_REPO="$env" HOME="$home" PATH="$home/.local/bin:$PATH" _CC_PROC_RE="^$ORPHAN_CC_NAME" \
        AFLEET_PROMPT_INPUT="$TEST_TMPDIR/answer-q" AFLEET_DRY_RUN=1 bash "$SCRIPT" alpha </dev/null 2>&1)
    local st; kill -0 "$c" 2>/dev/null && st=alive || st=gone
    orphan_cleanup
    assert_eq "alive" "$st" "'q' touches nothing" || return 1
    assert_not_contains "$out" "DRY_RUN: would cd" "and starts nothing"
}
run_test "CFG-1150: orphaned session + 'q' → left alone, nothing started" test_orphan_q_leaves_it_alone

test_attached_session_no_e() {
    local pair env home; pair=$(build_env); env="${pair%|*}"; home="${pair#*|}"; orphan_env "$env"
    local project="$home/alpha"; init_project "$project"
    write_live_lock "$project" "$(dead_pid)"
    local s c h; read -r s c h < <(orphan_spawn attached "$project")
    printf 'e\nq\n' > "$TEST_TMPDIR/answer-eq"
    local out; out=$(CONFIG_REPO="$env" HOME="$home" PATH="$home/.local/bin:$PATH" _CC_PROC_RE="^$ORPHAN_CC_NAME" \
        AFLEET_PROMPT_INPUT="$TEST_TMPDIR/answer-eq" AFLEET_DRY_RUN=1 bash "$SCRIPT" alpha </dev/null 2>&1)
    local st; kill -0 "$c" 2>/dev/null && st=alive || st=gone
    orphan_cleanup
    assert_not_contains "$out" "[e]" "a session that still has its terminal is never offered for ending" || return 1
    assert_eq "alive" "$st" "and an 'e' typed anyway touches nothing" || return 1
    assert_not_contains "$out" "DRY_RUN: would cd" "nothing started"
}
run_test "CFG-1150: a session with its terminal holds the project → no [e]; a typed 'e' touches nothing" test_attached_session_no_e

# ── CFG-1150 part A (MG Q-1150-HUP "End with terminal"): af's own launch passes a closed terminal's hangup on ──────
# The real afleet.sh in a real pty, its mclaude a fake CC that would run 300 s: closing the terminal must end it,
# as it ends a plain Claude Code. Before the fix util-linux script kept it alive, invisible, holding the project.
test_closed_terminal_ends_af_session() {
    local pair env home; pair=$(build_env); env="${pair%|*}"; home="${pair#*|}"
    local project="$home/alpha"; init_project "$project"
    printf '#!/usr/bin/env bash\nexec -a %s sleep 300\n' "$ORPHAN_CC_NAME" > "$home/.local/bin/mclaude"
    chmod +x "$home/.local/bin/mclaude"
    cat > "$TEST_TMPDIR/af-pty.py" <<'PY'
import os, pty, select, sys, time
script, home, env, name, out = sys.argv[1:6]
pid, fd = pty.fork()
if pid == 0:
    os.environ.update(CONFIG_REPO=env, HOME=home, PATH=f"{home}/.local/bin:" + os.environ["PATH"],
                      AFLEET_HANGUP_POLL="0.2", SHELL="/bin/bash")
    os.environ.pop("AFD_TOKEN", None)
    os.execvp("bash", ["bash", script, "alpha"])
def find_cc():
    for d in os.listdir("/proc"):
        if d.isdigit():
            try:
                if open(f"/proc/{d}/cmdline").read().startswith(name):
                    e = open(f"/proc/{d}/environ").read()
                    if f"HOME={home}\0" in e:
                        return d
            except OSError:
                pass
    return ""
cc = ""
for _ in range(300):                  # af's pre-launch steps, then script, then the fake CC
    try:                              # drain af's output without ever blocking (a blocking read could outlast it)
        if select.select([fd], [], [], 0)[0]:
            os.read(fd, 65536)
    except OSError:
        pass
    cc = find_cc()
    if cc:
        break
    time.sleep(0.1)
open(out, "w").write(cc + "\n")
time.sleep(1.5)                       # the watcher is up
os.close(fd)                          # the terminal is closed
PY
    timeout 60 python3 "$TEST_TMPDIR/af-pty.py" "$SCRIPT" "$home" "$env" "$ORPHAN_CC_NAME" "$TEST_TMPDIR/af-cc" >/dev/null 2>&1
    local c; c=$(cat "$TEST_TMPDIR/af-cc" 2>/dev/null)
    echo "$c" >> "$TEST_TMPDIR/orphan-pids"
    [[ "$c" =~ ^[0-9]+$ ]] || { echo "    af never started the fake CC"; orphan_cleanup; return 1; }
    local i st=alive; for i in $(seq 1 60); do kill -0 "$c" 2>/dev/null || { st=gone; break; }; sleep 0.1; done
    orphan_cleanup
    assert_eq "gone" "$st" "closing af's terminal ends the Claude Code under its script(1)"
}
run_test "CFG-1150: closing the terminal of a real af launch ends its session (Q-1150-HUP)" test_closed_terminal_ends_af_session

# ── CFG-1152: the project's session runs in tmux (a headless start) → [a] attaches instead of a second session ─────
# A voice assistant starts sessions headless while a game runs (fleet-session.sh start --headless → tmux session fleet-<project>).
# `af <project>` then found the lock held and offered only a private copy — a SECOND session. [a] attaches this
# terminal to the one that is there. tmux on a PRIVATE server (TMUX_TMPDIR); the user's sessions are never touched.
lp_tmux() { mkdir -p "$TEST_TMPDIR/tmux"; env -u TMUX TMUX_TMPDIR="$TEST_TMPDIR/tmux" tmux "$@"; }
lp_tmux_cc() {   # <session> <dir> → the fake CC pid under script(1) in that tmux session (recorded for cleanup)
    lp_tmux new-session -d -s "$1" -c "$2" "script -q -f -e -c 'exec -a $ORPHAN_CC_NAME sleep 300' /dev/null"
    local i d c=""; for i in $(seq 1 50); do
        for d in /proc/[0-9]*; do
            { tr '\0' ' ' < "$d/cmdline"; } 2>/dev/null | grep -q "^$ORPHAN_CC_NAME 300" || continue
            [[ "$(readlink "$d/cwd" 2>/dev/null)" == "$2" ]] && { c=${d#/proc/}; break 2; }
        done; sleep 0.1
    done
    [[ -n "$c" ]] && echo "$c" >> "$TEST_TMPDIR/orphan-pids"
    echo "$c"
}

test_tmux_held_offers_attach() {
    local pair env home; pair=$(build_env); env="${pair%|*}"; home="${pair#*|}"; orphan_env "$env"
    local project="$home/alpha"; init_project "$project"
    write_live_lock "$project" "$(dead_pid)"
    local c; c=$(lp_tmux_cc fleet-alpha "$project")
    [[ "$c" =~ ^[0-9]+$ ]] || { echo "    no tmux-held fake CC"; orphan_cleanup; lp_tmux kill-server; return 1; }
    printf 'a\n' > "$TEST_TMPDIR/answer-a"
    local out; out=$(env -u TMUX CONFIG_REPO="$env" HOME="$home" PATH="$home/.local/bin:$PATH" _CC_PROC_RE="^$ORPHAN_CC_NAME" \
        TMUX_TMPDIR="$TEST_TMPDIR/tmux" AFLEET_PROMPT_INPUT="$TEST_TMPDIR/answer-a" AFLEET_DRY_RUN=1 bash "$SCRIPT" alpha </dev/null 2>&1)
    local st; kill -0 "$c" 2>/dev/null && st=alive || st=gone
    orphan_cleanup; lp_tmux kill-server 2>/dev/null
    assert_contains "$out" "[a]" "the prompt offers [a] for a session held in tmux" || return 1
    assert_contains "$out" "fleet-alpha" "naming its tmux session" || return 1
    assert_not_contains "$out" "[e]" "a tmux-held session has its terminal: never offered for ending" || return 1
    assert_contains "$out" "would attach to tmux session fleet-alpha" "'a' attaches (dry run: says so)" || return 1
    assert_not_contains "$out" "DRY_RUN: would cd" "and no second session starts" || return 1
    assert_eq "alive" "$st" "the held session is untouched"
}
run_test "CFG-1152: lock held by a session in tmux → [a] offered; 'a' attaches, no second session" test_tmux_held_offers_attach

test_window_held_no_attach() {
    local pair env home; pair=$(build_env); env="${pair%|*}"; home="${pair#*|}"; orphan_env "$env"
    local project="$home/alpha"; init_project "$project"
    write_live_lock "$project" "$(dead_pid)"
    local s c h; read -r s c h < <(orphan_spawn attached "$project")
    [[ "$c" =~ ^[0-9]+$ ]] || { echo "    fixture started no fake CC"; orphan_cleanup; return 1; }
    printf 'q\n' > "$TEST_TMPDIR/answer-q2"
    local out; out=$(env -u TMUX CONFIG_REPO="$env" HOME="$home" PATH="$home/.local/bin:$PATH" _CC_PROC_RE="^$ORPHAN_CC_NAME" \
        AFLEET_PROMPT_INPUT="$TEST_TMPDIR/answer-q2" AFLEET_DRY_RUN=1 bash "$SCRIPT" alpha </dev/null 2>&1)
    orphan_cleanup
    assert_not_contains "$out" "[a]" "a session in a normal window is not attachable from here — no [a]"
}
run_test "CFG-1152: lock held by a session in a terminal window → no [a]" test_window_held_no_attach

suite_summary
