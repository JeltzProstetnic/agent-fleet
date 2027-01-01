#!/usr/bin/env bash
# Tests for global/hooks/lib-afd-msg.sh — per-project routing of Telegram messages.
# `afd messages` consumes every pending message on the server, so whichever
# session's hook polls first used to receive ALL of them, including answers
# meant for another session (2026-10-18: "@alpha add" landed in cfg).
# The lib files each consumed message into the queue of the project it names.
source "$(dirname "$0")/test-helpers.sh"

LIB="$REPO_ROOT/global/hooks/lib-afd-msg.sh"

suite_header "lib-afd-msg.sh (Telegram message routing per project)"

setup_env() {
    export HOME="$TEST_TMPDIR/home"
    export AFD_MSG_DIR="$HOME/.afd-msgs"
    unset AFD_PROJECT_ROOTS   # the live settings env must not leak into the sandbox
    mkdir -p "$HOME/.local/bin"
    MOCK_AFD="$HOME/.local/bin/afd"
    # Mock: `afd messages` prints whatever is in $HOME/pending.jsonl once, then empties it.
    cat > "$MOCK_AFD" << 'EOF'
#!/usr/bin/env bash
if [[ "$1" == "messages" && -f "$HOME/pending.jsonl" ]]; then
    cat "$HOME/pending.jsonl"; rm -f "$HOME/pending.jsonl"
fi
exit 0
EOF
    chmod +x "$MOCK_AFD"
    # Projects are git repos (CFG-1103): a bare `.git` dir is enough for _afd_known_projects.
    mkdir -p "$HOME/Alpha/.git" "$HOME/config-repo/.git" "$HOME/beta/.git" "$HOME/gamma-radar/.git"
    unset _LIB_AFD_MSG_LOADED
    # shellcheck source=/dev/null
    source "$LIB"
}

pending() { printf '%s\n' "$@" > "$HOME/pending.jsonl"; }

test_unaddressed_goes_to_me() {
    setup_env
    pending '{"id":1,"message":"hello","timestamp":"t","persona":"Bot"}'
    afd_route_messages "config-repo"
    local got; got=$(afd_take_messages "config-repo")
    assert_contains "$got" '"message":"hello"' "unaddressed message delivered to the consuming project (got: $got)"
}
run_test "unaddressed message stays with the consuming project" test_unaddressed_goes_to_me

test_addressed_goes_to_target() {
    setup_env
    pending '{"id":2,"message":"@alpha add","timestamp":"t","persona":"Bot"}'
    afd_route_messages "config-repo"
    local mine theirs
    mine=$(afd_take_messages "config-repo")
    theirs=$(afd_take_messages "alpha")
    assert_eq "" "$mine" "@alpha message not delivered to cfg (got: $mine)"
    assert_contains "$theirs" '@alpha add' "@alpha message queued for alpha (got: $theirs)"
}
run_test "@project message is queued for that project, not the consumer" test_addressed_goes_to_target

test_address_case_insensitive() {
    setup_env
    pending '{"id":3,"message":"@Alpha Quickly explain","timestamp":"t","persona":"Bot"}'
    afd_route_messages "config-repo"
    local theirs; theirs=$(afd_take_messages "alpha")
    assert_contains "$theirs" 'Quickly explain' "@Alpha matches project alpha (got: $theirs)"
}
run_test "@Project addressing is case-insensitive" test_address_case_insensitive

test_take_empties_queue() {
    setup_env
    pending '{"id":4,"message":"one","timestamp":"t","persona":"Bot"}' '{"id":5,"message":"two","timestamp":"t","persona":"Bot"}'
    afd_route_messages "beta"
    local first second n
    first=$(afd_take_messages "beta")
    n=$(printf '%s\n' "$first" | grep -c '"message"')
    second=$(afd_take_messages "beta")
    assert_eq "2" "$n" "both messages taken (got: $n)"
    assert_eq "" "$second" "queue empty after take (got: $second)"
}
run_test "take returns all queued lines and empties the queue" test_take_empties_queue

test_project_of_git_repo() {
    setup_env
    local repo="$TEST_TMPDIR/Alpha"
    mkdir -p "$repo/sub" && git -C "$repo" init -q
    local got; got=$(afd_project_of "$repo/sub")
    assert_eq "alpha" "$got" "project = lowercased repo root name (got: $got)"
}
run_test "project name is the lowercased git repo root" test_project_of_git_repo

test_project_of_plain_dir() {
    setup_env
    mkdir -p "$TEST_TMPDIR/Plain"
    local got; got=$(afd_project_of "$TEST_TMPDIR/Plain")
    assert_eq "plain" "$got" "non-git dir falls back to its lowercased name (got: $got)"
}
run_test "project name falls back to the directory name" test_project_of_plain_dir

test_no_afd_cli_is_silent() {
    setup_env
    rm -f "$MOCK_AFD"
    local rc=0
    afd_route_messages "config-repo" || rc=$?
    assert_eq "0" "$rc" "no afd CLI: routing is a no-op (rc=$rc)"
}
run_test "missing afd CLI is a silent no-op" test_no_afd_cli_is_silent


test_unknown_target_stays_with_consumer() {
    setup_env
    pending '{"id":6,"message":"@SomeBot hi","timestamp":"t","persona":"Bot"}'
    afd_route_messages "beta" >/dev/null
    local mine; mine=$(afd_take_messages "beta")
    assert_contains "$mine" "@SomeBot hi" "unknown @target delivered to the consumer, @ intact (got: $mine)"
    assert_file_not_exists "$AFD_MSG_DIR/somebot.jsonl" "no orphan queue for an unknown target"
}
run_test "unknown @target stays with the consumer" test_unknown_target_stays_with_consumer

test_unique_prefix_alias() {
    setup_env
    pending '{"id":7,"message":"@conf fix afk","timestamp":"t","persona":"Bot"}'
    afd_route_messages "alpha" >/dev/null
    local got; got=$(afd_take_messages "config-repo")
    assert_contains "$got" "fix afk" "@cfg resolves to the unique project config-repo (got: $got)"
}
run_test "a unique project-name prefix works as an alias" test_unique_prefix_alias

test_route_reports_foreign_targets() {
    setup_env
    pending '{"id":8,"message":"@alpha add","timestamp":"t","persona":"Bot"}' '{"id":9,"message":"mine","timestamp":"t","persona":"Bot"}'
    local out; out=$(afd_route_messages "config-repo")
    assert_eq "alpha" "$out" "route prints each foreign target once (got: $out)"
}
run_test "routing reports the projects it queued messages for" test_route_reports_foreign_targets

# CFG-779 (2026-10-24): with two sessions waiting, an untagged answer fell to the consumer,
# which took it as its own. Untagged lines now go to a shared pool while any relay waits;
# the waiting relays claim from it (lib-afd-pool.sh). The waiter's own queue is for @tags.
POOL() { echo "$AFD_MSG_DIR/.untagged.jsonl"; }

test_untagged_pooled_for_single_waiter() {
    setup_env
    mkdir -p "$AFD_MSG_DIR/.waiting"; echo "$$ 3" > "$AFD_MSG_DIR/.waiting/alpha"
    pending '{"id":10,"message":"yes","timestamp":"t","persona":"Bot"}'
    afd_route_messages "config-repo" >/dev/null
    assert_file_contains "$(POOL)" '"yes"' "untagged reply goes to the pool while a relay waits"
    assert_file_contains "$(POOL)" '"pooled": *[0-9]' "with the time it was pooled (tier-2 grace runs from it)"
    assert_file_not_exists "$AFD_MSG_DIR/alpha.jsonl" "not straight into the waiter's queue"
    assert_file_not_exists "$AFD_MSG_DIR/config-repo.jsonl" "and not to the consumer"
}
run_test "untagged message with one waiting project goes to the pool" test_untagged_pooled_for_single_waiter

test_untagged_two_waiters_pooled() {
    setup_env
    mkdir -p "$AFD_MSG_DIR/.waiting"; echo "$$ 3" > "$AFD_MSG_DIR/.waiting/alpha"; echo "$$ 4" > "$AFD_MSG_DIR/.waiting/beta"
    pending '{"id":11,"message":"yes","timestamp":"t","persona":"Bot"}'
    afd_route_messages "config-repo" >/dev/null
    assert_file_contains "$(POOL)" '"yes"' "two waiters: the untagged reply is pooled, not taken by the consumer"
    assert_eq "" "$(afd_take_messages "config-repo")" "the consumer gets nothing while relays wait (the 2026-10-24 defect)"
}
run_test "untagged message with two waiting projects goes to the pool" test_untagged_two_waiters_pooled

test_bare_tag_is_a_verdict_while_waiting() {
    setup_env
    mkdir -p "$AFD_MSG_DIR/.waiting"; echo "$$ 3 claimed 10 11" > "$AFD_MSG_DIR/.waiting/alpha"
    pending '{"id":12,"message":"@beta","timestamp":"t","persona":"Bot"}' '{"id":13,"message":"@beta do this","timestamp":"t","persona":"Bot"}'
    afd_route_messages "config-repo" >/dev/null
    assert_file_contains "$(POOL)" '"@beta"' "a bare @project while a relay waits is its redirect verdict: pooled"
    assert_file_not_contains "$AFD_MSG_DIR/beta.jsonl" '"@beta"' "not an (empty) message for beta"
    assert_file_contains "$AFD_MSG_DIR/beta.jsonl" '"@beta do this"' "a tag with text is still a message for beta"
    pending '{"id":15,"message":"@beta #11","timestamp":"t","persona":"Bot"}'
    afd_route_messages "config-repo" >/dev/null
    assert_file_contains "$(POOL)" '"@beta #11"' "a tag followed only by a #number is a targeted redirect verdict: pooled too (review MAJOR 3)"
    rm -f "$AFD_MSG_DIR/.waiting/alpha"
    pending '{"id":14,"message":"@beta","timestamp":"t","persona":"Bot"}'
    afd_route_messages "config-repo" >/dev/null
    assert_file_contains "$AFD_MSG_DIR/beta.jsonl" '"id":14' "with no relay waiting a bare @project goes to that project, as before"
}
run_test "a bare @project is pooled as a verdict only while a relay waits" test_bare_tag_is_a_verdict_while_waiting

test_pool_drained_only_when_no_waiter() {
    setup_env
    mkdir -p "$AFD_MSG_DIR/.waiting"; echo "$$ 3" > "$AFD_MSG_DIR/.waiting/alpha"
    pending '{"id":12,"message":"chat","timestamp":"t","persona":"Bot"}'
    afd_route_messages "config-repo" >/dev/null
    assert_eq "" "$(afd_take_messages "beta")" "a consumer never drains the pool while a relay waits"
    rm -f "$AFD_MSG_DIR/.waiting/alpha"
    assert_contains "$(afd_take_messages "beta")" '"chat"' "with no waiter left, the next consumer takes the pool (zero waiters = consumer, as before)"
    assert_file_not_exists "$(POOL)" "and the pool is emptied"
}
run_test "pool: drained by a consumer only when no relay waits" test_pool_drained_only_when_no_waiter

test_claim_is_atomic() {
    setup_env
    mkdir -p "$AFD_MSG_DIR"
    local i rc1 rc2 t=0
    # Two live claimers race for the same id; each passes its own pid and stays alive a while.
    ( afd_claim 50 alpha "$BASHPID"; echo $? > "$TEST_TMPDIR/rc1"; sleep 2 ) &
    ( afd_claim 50 beta "$BASHPID"; echo $? > "$TEST_TMPDIR/rc2"; sleep 2 ) &
    while [[ ! -s "$TEST_TMPDIR/rc1" || ! -s "$TEST_TMPDIR/rc2" ]] && (( t++ < 50 )); do sleep 0.1; done
    rc1=$(cat "$TEST_TMPDIR/rc1"); rc2=$(cat "$TEST_TMPDIR/rc2")
    assert_eq "1" "$(( (rc1 == 0) + (rc2 == 0) ))" "exactly one of two concurrent claimers wins (rc1=$rc1 rc2=$rc2)"
    assert_file_exists "$AFD_MSG_DIR/.claims/50/owner" "the claim records its owner"
    afd_claim 50 gamma "$$" && i=0 || i=1
    assert_eq "1" "$i" "a third claimer is refused while the owner is alive"
    wait
}
run_test "claim: two concurrent claimers, exactly one wins" test_claim_is_atomic

test_claim_reaps_dead_owner() {
    setup_env
    local dead; sleep 0 & dead=$!; wait "$dead"
    mkdir -p "$AFD_MSG_DIR/.claims/51"; echo "$dead alpha" > "$AFD_MSG_DIR/.claims/51/owner"
    afd_claim 51 beta "$$" && r=0 || r=1
    assert_eq "0" "$r" "a dead relay's claim is reaped and taken over"
    assert_eq "$$ beta" "$(cat "$AFD_MSG_DIR/.claims/51/owner")" "the new owner is recorded"
    afd_claim 51 beta "$$" && r=0 || r=1
    assert_eq "0" "$r" "re-claiming one's own claim succeeds"
    afd_release_claim 51 "$dead"
    assert_dir_exists "$AFD_MSG_DIR/.claims/51" "release by a non-owner is ignored"
    afd_release_claim 51 "$$"
    [[ -d "$AFD_MSG_DIR/.claims/51" ]] && r=1 || r=0
    assert_eq "0" "$r" "the owner's release removes the claim"
}
run_test "claim: a dead owner's claim is reaped; only the owner releases" test_claim_reaps_dead_owner

test_queue_peek_and_delete_by_id() {
    setup_env
    mkdir -p "$AFD_MSG_DIR"
    local q="$AFD_MSG_DIR/alpha.jsonl"
    printf '%s\n' '{"id":5,"message":"old","timestamp":"t"}' '{"id":70,"message":"@alpha a","timestamp":"t"}' \
                  '{"id":71,"message":"@alpha b","timestamp":"t"}' > "$q"
    assert_contains "$(afd_queue_first_after "$q" 60)" '"@alpha a"' "peek: the first line newer than the question"
    assert_eq "" "$(afd_queue_first_after "$q" 71)" "peek: nothing newer"
    afd_queue_delete "$q" 70
    assert_file_not_contains "$q" '"@alpha a"' "delete by id removes only that line"
    assert_file_contains "$q" '"old"' "older lines stay in place (no take-and-requeue, CFG-781)"
    assert_file_contains "$q" '"@alpha b"' "newer lines stay too"
    assert_eq "2" "$(wc -l < "$q" | tr -d ' ')" "exactly one line gone"
}
run_test "queue: peek first-after-id and delete by id leave the rest in place" test_queue_peek_and_delete_by_id

test_pool_reject_and_redirect() {
    setup_env
    mkdir -p "$AFD_MSG_DIR"
    printf '%s\n' '{"id":80,"message":"maybe","timestamp":"t","pooled":1}' '{"id":81,"message":"other","timestamp":"t","pooled":1}' > "$(POOL)"
    afd_pool_reject 80 institute
    assert_file_contains "$(POOL)" '"rejected": *\["institute"\]' "reject marks the line with the project that said n"
    afd_pool_reject 80 gamma
    assert_file_contains "$(POOL)" '"institute", *"gamma"' "a second rejection is appended"
    afd_pool_redirect 80 alpha
    assert_file_not_contains "$(POOL)" '"maybe"' "redirect removes the line from the pool"
    assert_file_contains "$(POOL)" '"other"' "the other pool line is untouched"
    assert_file_contains "$AFD_MSG_DIR/alpha.jsonl" '"maybe"' "and files it into the target's queue"
    assert_file_contains "$AFD_MSG_DIR/alpha.jsonl" '"redirected": *true' "flagged redirected, so the target skips its own ask-back"
    assert_file_not_contains "$AFD_MSG_DIR/alpha.jsonl" '"rejected"' "the rejections do not travel with it"
}
run_test "pool: reject marks, redirect re-files with the redirected flag" test_pool_reject_and_redirect

test_locked_ops_lose_nothing() {
    setup_env
    mkdir -p "$AFD_MSG_DIR"
    local q="$AFD_MSG_DIR/alpha.jsonl" i n
    # Appends race deletes: 40 appends in one process while another deletes every even id.
    for i in $(seq 1 40); do printf '{"id":%s,"message":"m%s"}\n' "$i" "$i" >> "$q"; done
    ( for i in $(seq 41 80); do _afd_locked _afd_append_line "$q" "{\"id\":$i,\"message\":\"m$i\"}"; done ) &
    ( for i in $(seq 2 2 40); do afd_queue_delete "$q" "$i"; done ) &
    wait
    n=$(wc -l < "$q" | tr -d ' ')
    assert_eq "60" "$n" "40 appends and 20 deletes under the lock: 60 lines, none lost or duplicated (got $n)"
    for i in 1 39 41 80; do assert_file_contains "$q" "\"m$i\"" "line m$i present"; done
    assert_file_not_contains "$q" '"m40"' "deleted lines are gone"
}
run_test "lock: concurrent appends and deletes lose nothing" test_locked_ops_lose_nothing

test_lock_survives_killed_holder() {
    setup_env
    mkdir -p "$AFD_MSG_DIR"
    local q="$AFD_MSG_DIR/alpha.jsonl"
    printf '%s\n' '{"id":1,"message":"keep"}' > "$q"
    # A real mid-hold kill: the holder owns the only descriptor on the lock (its sleep has fd 9
    # closed), so SIGKILL must free the lock at once — no fallback wait, no stale lock file.
    ( exec 9>>"$AFD_MSG_DIR/.lock"; flock 9; sleep 31.7 9>&- ) & local holder=$!
    sleep 0.3
    kill -9 "$holder"; wait "$holder" 2>/dev/null || true
    local t0=$SECONDS
    afd_queue_delete "$q" 999
    local took=$(( SECONDS - t0 ))
    assert_eq "0" "$(( took > 1 ))" "the lock is free the moment its holder dies (took ${took}s, no 3 s fallback)"
    assert_file_contains "$q" '"keep"' "the queue is intact after the kill (nothing was mid-flight outside the file)"
    assert_eq "" "$(ls "$AFD_MSG_DIR"/*.tmp "$AFD_MSG_DIR"/*.taking.* 2>/dev/null)" "no half-written temp file is left behind"
    pkill -f 'sleep 31.7' 2>/dev/null || true
}
run_test "lock: a killed holder releases the lock; the file is never outside itself" test_lock_survives_killed_holder

# ── Fable review 2026-10-25 (MERGE-AFTER-FIXES) ──────────────────────────────

# MAJOR 2: a wedged lock made _afd_locked skip the operation, and a server-consumed line
# (already acknowledged, never resent) vanished. Wait a little, then do it unlocked.
test_wedged_lock_never_drops_a_line() {
    setup_env
    mkdir -p "$AFD_MSG_DIR"
    ( exec 9>>"$AFD_MSG_DIR/.lock"; flock 9; sleep 9.3 9>&- ) & local holder=$!
    sleep 0.3
    local t0=$SECONDS
    afd_pool_add '{"id":200,"message":"must not vanish"}'
    _afd_locked _afd_append_line "$AFD_MSG_DIR/alpha.jsonl" '{"id":201,"message":"@alpha must not vanish"}'
    local took=$(( SECONDS - t0 ))
    assert_file_contains "$(POOL)" '"must not vanish"' "a wedged lock never drops a pooled line: the add falls back to an unlocked append"
    assert_file_contains "$AFD_MSG_DIR/alpha.jsonl" '"@alpha must not vanish"' "same for a queue append"
    [[ $took -ge 2 && $took -le 7 ]] && r=0 || r=1
    assert_eq "0" "$r" "each op waits ~3 s for the lock, no more (both took ${took}s; the lock was held 9.3 s)"
    kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null || true
    pkill -f 'sleep 9.3' 2>/dev/null || true
}
run_test "lock: a wedged lock delays an append by 3 s but never drops it" test_wedged_lock_never_drops_a_line

# Second review pass, A4: an append that fell back to unlocked (lock wedged > 3 s) landed in
# the file a slow rewriter had already parsed; its later os.replace dropped the line. The
# rewriter now re-appends whatever reached the old inode after it parsed.
test_slow_rewrite_keeps_a_fallback_append() {
    setup_env
    mkdir -p "$AFD_MSG_DIR"
    local q="$AFD_MSG_DIR/alpha.jsonl"
    printf '%s\n' '{"id":1,"message":"keep"}' '{"id":2,"message":"drop me"}' > "$q"
    _AFD_REWRITE_DELAY=5 afd_queue_delete "$q" 2 & local rewriter=$!   # holds the lock ~5 s before replacing
    sleep 0.5
    _afd_locked _afd_append_line "$q" '{"id":3,"message":"appended during wedge"}'
    wait "$rewriter"
    assert_eq "2" "$(grep -c . "$q")" "the deleted line is gone and the fallback append survives (got: $(tr '\n' ' ' < "$q"))"
    assert_file_contains "$q" '"appended during wedge"' "the line appended while the rewrite stalled is still there"
    assert_file_not_contains "$q" '"drop me"' "and the delete happened"
}
run_test "lock: a rewrite that finishes after a fallback append keeps the appended line" test_slow_rewrite_keeps_a_fallback_append

# MINOR 4: the marker was rewritten with a truncating `echo >`, and a reader that caught it
# empty deleted it — a live relay demoted to non-waiter, the original bug. Markers are
# written via temp file + rename, and an empty marker is never deleted.
test_empty_marker_is_never_deleted() {
    setup_env
    mkdir -p "$AFD_MSG_DIR/.waiting"; : > "$AFD_MSG_DIR/.waiting/zeta"
    _afd_marker_live "$AFD_MSG_DIR/.waiting/zeta" && r=0 || r=1
    assert_eq "1" "$r" "an empty marker is not a live waiter"
    assert_file_exists "$AFD_MSG_DIR/.waiting/zeta" "but it is never deleted"
    afd_marker_write "$AFD_MSG_DIR/.waiting/alpha" "$$ 7 claimed 10 11"
    assert_eq "$$ 7 claimed 10 11" "$(cat "$AFD_MSG_DIR/.waiting/alpha")" "afd_marker_write writes the whole marker"
    assert_eq "alpha zeta" "$(ls "$AFD_MSG_DIR/.waiting" | tr '\n' ' ' | sed 's/ $//')" "through a temp file that is renamed away (none left)"
    afd_question_waiting alpha && r=0 || r=1
    assert_eq "0" "$r" "and the marker is live"
}
run_test "marker: written atomically; an empty marker is never deleted" test_empty_marker_is_never_deleted

# MINOR 8: the load guard was set before `source lib-afd-pool.sh || return 1`, so a failed
# first load poisoned every later one in the same shell.
test_lib_guard_set_only_after_pool_lib_loads() {
    setup_env
    local d="$TEST_TMPDIR/libs"; mkdir -p "$d"; cp "$LIB" "$REPO_ROOT/global/hooks/"lib-afd-msg-*.sh "$d/"   # its parts (CFG-1788)
    local out
    out=$(bash -c 'source "$1/lib-afd-msg.sh" 2>/dev/null; echo "rc=$? loaded=${_LIB_AFD_MSG_LOADED:-no}"; cp "$2" "$1/"; source "$1/lib-afd-msg.sh" && declare -F afd_claim >/dev/null && echo retry-ok' _ "$d" "$REPO_ROOT/global/hooks/lib-afd-pool.sh")
    assert_contains "$out" "rc=1 loaded=no" "a failed pool-lib source leaves the msg lib unloaded (out: $out)"
    assert_contains "$out" "retry-ok" "so the next source, pool lib present, loads everything"
}
run_test "lib: the load guard is set only once the pool lib loaded" test_lib_guard_set_only_after_pool_lib_loads

# MINOR 9: a pooled line every live waiter said n to waited until the last relay exited.
test_pool_line_rejected_by_all_waiters_goes_to_consumer() {
    setup_env
    mkdir -p "$AFD_MSG_DIR/.waiting"; echo "$$ 3" > "$AFD_MSG_DIR/.waiting/alpha"; echo "$$ 4" > "$AFD_MSG_DIR/.waiting/beta"
    printf '%s\n' '{"id":80,"message":"maybe","pooled":1,"rejected":["alpha","beta"]}' \
                  '{"id":81,"message":"still open","pooled":1,"rejected":["alpha"]}' > "$(POOL)"
    local got; got=$(afd_take_messages gamma)
    assert_contains "$got" '"maybe"' "a line every live waiter rejected reaches the consumer (got: $got)"
    assert_not_contains "$got" '"still open"' "a line some waiter has not judged does not"
    assert_file_contains "$(POOL)" '"still open"' "it stays pooled"
    assert_file_not_contains "$(POOL)" '"maybe"' "and the delivered line is gone from the pool"
}
run_test "pool: a line rejected by every live waiter goes to the consumer" test_pool_line_rejected_by_all_waiters_goes_to_consumer

test_project_of_worktree() {
    setup_env
    local repo="$TEST_TMPDIR/config-repo"
    mkdir -p "$repo" && git -C "$repo" init -q && git -C "$repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m i
    git -C "$repo" worktree add -q "$repo/.claude/worktrees/agent-x" 2>/dev/null
    local got; got=$(afd_project_of "$repo/.claude/worktrees/agent-x")
    assert_eq "config-repo" "$got" "a worktree resolves to its main repo (got: $got)"
}
run_test "project name of a git worktree is the main repo" test_project_of_worktree


test_telegram_afk_on() {
    setup_env
    pending '{"id":20,"message":"afk","timestamp":"t","persona":"Bot"}'
    local out; out=$(afd_route_messages "config-repo")
    assert_file_exists "$HOME/.afd-afk" "a Telegram 'afk' switches AFK on"
    assert_contains "$out" "afk:on" "routing reports it (got: $out)"
    assert_eq "" "$(afd_take_messages "config-repo")" "the command is not queued as a message"
}
run_test "Telegram 'afk' switches AFK on" test_telegram_afk_on

# CFG-1662: the switch confirms on Telegram itself (`afd afk on|off --ack`, naming the host) — before, only a prompt hook's
# model was asked to confirm, and a switch consumed by an idle watcher or the question hook went unanswered (01:51 twice).
test_telegram_afk_acks() {
    setup_env
    printf '#!/usr/bin/env bash\n[[ "$1" == afk ]] && { echo "$*" >> "$HOME/afk.calls"; [[ -f "$HOME/ack.fail" ]] && exit 3; }\nif [[ "$1" == messages && -f "$HOME/pending.jsonl" ]]; then cat "$HOME/pending.jsonl"; rm -f "$HOME/pending.jsonl"; fi\nexit 0\n' > "$MOCK_AFD"
    pending '{"id":21,"message":"@cfg afk","timestamp":"t","persona":"Bot"}'
    local out; out=$(afd_route_messages "config-repo")
    assert_eq "afk on --ack" "$(cat "$HOME/afk.calls" 2>/dev/null)" "the CLI confirms on Telegram"
    assert_contains "$out" "afk:on" "routing reports it (got: $out)"
    assert_not_contains "$out" "noack" "confirmed (got: $out)"
    : > "$HOME/ack.fail"
    pending '{"id":22,"message":"afk off","timestamp":"t","persona":"Bot"}'
    out=$(afd_route_messages "config-repo")
    assert_file_not_exists "$HOME/.afd-afk" "AFK off although the ack failed"
    assert_contains "$out" "afk:off:noack" "a failed confirmation is reported, so the session confirms instead (got: $out)"
}
run_test "Telegram 'afk' / 'afk off' are confirmed by the CLI; a failed ack is reported as :noack (CFG-1662)" test_telegram_afk_acks

test_telegram_afk_off() {
    setup_env
    touch "$HOME/.afd-afk"
    pending '{"id":21,"message":"AFK off","timestamp":"t","persona":"Bot"}'
    local out; out=$(afd_route_messages "config-repo")
    assert_file_not_exists "$HOME/.afd-afk" "a Telegram 'afk off' switches AFK off"
    assert_contains "$out" "afk:off" "routing reports it (got: $out)"
}
run_test "Telegram 'afk off' switches AFK off" test_telegram_afk_off

test_telegram_afk_in_sentence_is_a_message() {
    setup_env
    pending '{"id":22,"message":"is afk working now?","timestamp":"t","persona":"Bot"}'
    afd_route_messages "config-repo" >/dev/null
    assert_file_not_exists "$HOME/.afd-afk" "'afk' inside a sentence is not a command"
    assert_contains "$(afd_take_messages "config-repo")" "is afk working" "it is delivered as a message"
}
run_test "'afk' inside a sentence is an ordinary message" test_telegram_afk_in_sentence_is_a_message

# CFG-1021: a Telegram-only `care off` ends session caretaking (lib-care.sh) like `afk off` ends
# AFK; a Telegram `care` never arms it and stays an ordinary message.
test_telegram_care_off() {
    setup_env
    local CARE_PROC="$TEST_TMPDIR/proc" CARE_CLAUDE_PID=1001   # in-shell knobs for lib-care.sh
    mkdir -p "$CARE_PROC/4242"
    printf 'active 1700000000 4242 alpha sess-x 75\n' > "$HOME/.afd-care"
    touch "$HOME/.afd-afk"
    pending '{"id":23,"message":"@alpha care off!","timestamp":"t","persona":"Bot"}'
    local out; out=$(afd_route_messages "config-repo")
    assert_file_not_exists "$HOME/.afd-care" "a Telegram 'care off' ends caretaking"
    assert_file_exists "$HOME/.afd-afk" "and never touches AFK"
    assert_eq "care:off" "$out" "routing reports it, caretaker elsewhere (got: $out)"
    assert_eq "" "$(afd_take_messages "config-repo")$(afd_take_messages "alpha")" "the command is not queued as a message"
    assert_file_contains "$HOME/.claude/logs/afk.log" "care-off by=telegram project=alpha" "it is logged"
    pending '{"id":26,"message":"care off","timestamp":"t","persona":"Bot"}'
    out=$(afd_route_messages "config-repo")
    assert_eq "care:off:none" "$out" "with nothing armed it reports 'was not on' (got: $out)"
    printf 'armed 1700000000 1001 config-repo sess-y 75\n' > "$HOME/.afd-care"
    pending '{"id":27,"message":"care off","timestamp":"t","persona":"Bot"}'
    out=$(afd_route_messages "config-repo")
    assert_eq "care:off:owner" "$out" "consumed by the caretaker itself it says so (got: $out)"
}
if [[ -f "$REPO_ROOT/global/hooks/lib-care.sh" ]]; then
    run_test "CFG-1021: Telegram 'care off' ends caretaking and says whether it was on" test_telegram_care_off
else
    skip_test "CFG-1021: Telegram 'care off' ends caretaking and says whether it was on" "lib-care.sh is not part of this repo"
fi

# Where lib-care.sh is not deployed (the template), a Telegram `care off` stays an ordinary message.
test_telegram_care_off_inert_without_lib() {
    setup_env
    local d="$TEST_TMPDIR/hooks-no-care" out
    mkdir -p "$d"; cp "$LIB" "$REPO_ROOT/global/hooks/"lib-afd-msg-*.sh "$REPO_ROOT/global/hooks/lib-afd-pool.sh" "$d/"
    printf 'active 1700000000 4242 alpha sess-x 75\n' > "$HOME/.afd-care"
    pending '{"id":28,"message":"care off","timestamp":"t","persona":"Bot"}'
    out=$(bash -c 'source "$1"; afd_route_messages config-repo; afd_take_messages config-repo' _ "$d/lib-afd-msg.sh")
    assert_contains "$out" '"message":"care off"' "without lib-care.sh it is delivered as a message (got: $out)"
    assert_not_contains "$out" "care:off" "and no care status is printed"
    assert_file_exists "$HOME/.afd-care" "nothing else is touched"
}
run_test "CFG-1021: without lib-care.sh a Telegram 'care off' is an ordinary message" test_telegram_care_off_inert_without_lib

test_telegram_care_is_a_message() {
    setup_env
    pending '{"id":24,"message":"care","timestamp":"t","persona":"Bot"}' '{"id":25,"message":"afk","timestamp":"t","persona":"Bot"}'
    local out; out=$(afd_route_messages "config-repo")
    assert_file_not_exists "$HOME/.afd-care" "a Telegram 'care' never arms caretaking"
    assert_contains "$(afd_take_messages "config-repo")" '"message":"care"' "it is delivered as a message"
    assert_contains "$out" "afk:on" "the AFK switch next to it still works (got: $out)"
    assert_not_contains "$out" "care:" "and no care status is printed"
}
run_test "CFG-1021: Telegram 'care' is an ordinary message" test_telegram_care_is_a_message

# ── CFG-776: an idle session never drains its queue; another session must wake it ──
# 2026-10-19: the user's @aiware messages sat 10+ min in aiware.jsonl because aiware was
# idle and the session that routed them was blocked in an AFK wait loop.

queue_for() {  # queue_for <project> <age e.g. '-2 minutes'|now> <id>...
    local p="$1" age="$2"; shift 2
    mkdir -p "$AFD_MSG_DIR"
    for id in "$@"; do
        printf '{"id":%s,"message":"@%s hi","timestamp":"t","persona":"Bot"}\n' "$id" "$p" >> "$AFD_MSG_DIR/$p.jsonl"
    done
    [[ "$age" == now ]] || touch -d "$age" "$AFD_MSG_DIR/$p.jsonl"
}

test_wake_hint_names_stale_foreign_queue() {
    setup_env
    queue_for alpha '-2 minutes' 379 381
    local got; got=$(afd_wake_hint "config-repo" "sess-1")
    assert_contains "$got" "alpha" "the stale project is named (got: $got)"
    assert_contains "$got" "SendMessage" "the hint says how to wake it (got: $got)"
    assert_contains "$got" "379" "the waiting message ids are named (got: $got)"
}
run_test "wake hint: a foreign queue undelivered > threshold is named" test_wake_hint_names_stale_foreign_queue

test_wake_hint_silent_for_fresh_queue() {
    setup_env
    queue_for alpha now 5
    assert_eq "" "$(afd_wake_hint "config-repo" "sess-1")" "a just-filed message gets time to be picked up"
}
run_test "wake hint: silent for a queue younger than the threshold" test_wake_hint_silent_for_fresh_queue

test_wake_hint_ignores_own_queue() {
    setup_env
    queue_for config-repo '-2 minutes' 6
    assert_eq "" "$(afd_wake_hint "config-repo" "sess-1")" "a session is not told to wake itself"
}
run_test "wake hint: own queue is not reported" test_wake_hint_ignores_own_queue

test_wake_hint_once_per_session_per_message() {
    setup_env
    queue_for alpha '-2 minutes' 7
    afd_wake_hint "config-repo" "sess-1" >/dev/null
    assert_eq "" "$(afd_wake_hint "config-repo" "sess-1")" "the same session is told about a message once"
    assert_contains "$(afd_wake_hint "config-repo" "sess-2")" "alpha" "another session is still told"
    queue_for alpha '-2 minutes' 8
    assert_contains "$(afd_wake_hint "config-repo" "sess-1")" "8" "a NEW message is reported again"
}
run_test "wake hint: once per session per message, new messages re-hint" test_wake_hint_once_per_session_per_message

test_wake_hint_silent_without_queues() {
    setup_env
    assert_eq "" "$(afd_wake_hint "config-repo" "sess-1")" "no queues, no output"
}
run_test "wake hint: silent when nothing is queued" test_wake_hint_silent_without_queues

# CFG-1636 (2026-12-21, the user misled twice): the hint said "Run ListAgents and SendMessage each named project's
# session", but ListAgents shows Claude Code's auto TITLE (project A = "Voice stack local fallback"), so another session
# found no "A" and told the user "@A has no live session" while A's session ran. The hook resolves the session itself: a live pid whose
# session record's cwd is the project, named with its pid and its current record name; no such pid = said as a fact.
session_rec() {  # session_rec <dir> <pid> <cwd> <name>
    mkdir -p "$1"; printf '{"pid":%s,"cwd":"%s","name":"%s","kind":"interactive","messagingSocketPath":"/run/x/%s.sock"}\n' "$2" "$3" "$4" "$2" > "$1/$2.json"
}

test_wake_hint_names_live_session_by_pid_and_title() {
    setup_env
    local d1="$TEST_TMPDIR/cc-a/sessions" d2="$TEST_TMPDIR/cc-b/sessions" got
    session_rec "$d2" "$$" "/home/u/alpha" "Voice stack local fallback"
    export AFD_SESSION_DIRS="$d1:$d2"
    queue_for alpha '-2 minutes' 379
    got=$(afd_wake_hint "config-repo" "sess-1")
    assert_contains "$got" "pid $$" "the live session is named by pid (got: $got)" || return 1
    assert_contains "$got" '"Voice stack local fallback"' "and by its current ListAgents name (got: $got)" || return 1
    assert_not_contains "$got" "each named project's session" "no guessing a session from a project name (got: $got)"
}
run_test "wake hint: a live session is named by pid and current title, from any config dir (CFG-1636)" test_wake_hint_names_live_session_by_pid_and_title

test_wake_hint_says_no_live_session_by_pid() {
    setup_env
    local d="$TEST_TMPDIR/cc-a/sessions" got
    session_rec "$d" 999999 "/home/u/alpha" "Old title"        # a dead pid's leftover record
    session_rec "$d" "$$" "/home/u/beta" "Some other project"  # live, but another project
    printf '{"pid":%s,"cwd":"/home/u/alpha","fleetLease":"x"}\n' "$$" > "$TEST_TMPDIR/cc-a/sessions/lease.json"  # a claude-swap lease (pid = the af shell): no socket, not a session
    export AFD_SESSION_DIRS="$d"
    queue_for alpha '-2 minutes' 380
    got=$(afd_wake_hint "config-repo" "sess-1")
    assert_contains "$got" "@alpha: #380 (no live session)" "no live pid with that project's cwd = no live session, as a fact (got: $got)" || return 1
    assert_not_contains "$got" "Old title" "a dead pid's record is never offered as an address (got: $got)"
}
run_test "wake hint: no live pid for the project = 'no live session', never a dead record (CFG-1636)" test_wake_hint_says_no_live_session_by_pid

test_question_waiting() {
    setup_env
    afd_question_waiting alpha && r=0 || r=1
    assert_eq "1" "$r" "no marker: not waiting"
    mkdir -p "$AFD_MSG_DIR/.waiting"; echo "$$ 7" > "$AFD_MSG_DIR/.waiting/alpha"
    afd_question_waiting alpha && r=0 || r=1
    assert_eq "0" "$r" "marker of a live relay: waiting"
    afd_question_waiting beta && r=0 || r=1
    assert_eq "1" "$r" "another project's marker does not count"
    local dead; sleep 0 & dead=$!; wait "$dead"
    echo "$dead 7" > "$AFD_MSG_DIR/.waiting/alpha"
    afd_question_waiting alpha && r=0 || r=1
    assert_eq "1" "$r" "a dead relay's marker is a leftover"
    assert_file_not_exists "$AFD_MSG_DIR/.waiting/alpha" "and is removed where it is found"
    echo "7" > "$AFD_MSG_DIR/.waiting/alpha"
    afd_question_waiting alpha && r=0 || r=1
    assert_eq "1" "$r" "a marker without a pid is a leftover"
}
run_test "question waiting: only a live relay's marker counts" test_question_waiting

# 2026-10-20 user request: "I should not have to type the whole project name, just what the af
# matcher would also accept" — the question text suggests the shortest tag that routes.
test_short_name() {
    setup_env
    assert_eq "con" "$(afd_short_name config-repo)" "shortest unique prefix, at least 3 chars"
    assert_eq "gam" "$(afd_short_name gamma-radar)" "unique prefix"
    assert_eq "bet" "$(afd_short_name beta)" "3 chars is the floor"
    mkdir -p "$HOME/abc/.git"
    assert_eq "abc" "$(afd_short_name abc)" "a 3-char name stays whole"
    mkdir -p "$HOME/conflux/.git"
    assert_eq "confi" "$(afd_short_name config-repo)" "grows past a shared prefix (conflux)"
    assert_eq "config-repo" "$(_afd_resolve_target "$(afd_short_name config-repo)")" "the suggested tag routes back to the project"
}
run_test "short name: shortest prefix that still routes here" test_short_name


# Review finding (2026-10-20): a dead relay's marker kept attracting untagged replies.
test_single_waiter_ignores_dead_marker() {
    setup_env
    local dead; sleep 0 & dead=$!; wait "$dead"
    mkdir -p "$AFD_MSG_DIR/.waiting"; echo "$dead 3" > "$AFD_MSG_DIR/.waiting/alpha"
    pending '{"id":12,"message":"yes","timestamp":"t","persona":"Bot"}'
    afd_route_messages "config-repo" >/dev/null
    assert_contains "$(afd_take_messages "config-repo")" '"yes"' "a dead waiter does not receive untagged replies"
}
run_test "untagged reply skips a dead waiter" test_single_waiter_ignores_dead_marker

test_short_name_unroutable() {
    setup_env
    assert_eq "" "$(afd_short_name not-a-known-project)" "no tag that routes: empty"
}
run_test "short name: empty when the project does not route" test_short_name_unroutable

# CFG-1103 (2026-11-23): every home folder counted as a project, so a `<name>-backups` sibling made a
# short @tag ambiguous and the user's line fell to the consumer instead of reaching the project.
test_non_repo_folder_is_no_project() {
    setup_env
    mkdir -p "$HOME/reactor/.git" "$HOME/reactor-backups" "$HOME/Downloads"
    assert_eq "reactor" "$(_afd_resolve_target rea)" "a folder without .git must not make the prefix ambiguous"
    assert_eq "reactor" "$(_afd_resolve_target reac)" "nor a longer prefix"
    assert_eq "" "$(_afd_resolve_target downloads)" "a plain folder is no target, even by its full name"
    assert_eq "rea" "$(afd_short_name reactor)" "the suggested tag is the short one again"
    mkdir -p "$HOME/worktree-proj" && : > "$HOME/worktree-proj/.git"
    assert_eq "worktree-proj" "$(_afd_resolve_target worktree-proj)" "a .git FILE (worktree/submodule) still counts"
}
run_test "a folder without .git is no project (<name>-backups case)" test_non_repo_folder_is_no_project

test_routes_tag_past_non_repo_sibling() {
    setup_env
    mkdir -p "$HOME/reactor/.git" "$HOME/reactor-backups"
    pending '{"id":1555,"message":"@rea status?","timestamp":"t","persona":"Bot"}'
    afd_route_messages "config-repo" >/dev/null
    assert_contains "$(afd_take_messages "reactor")" '"id":1555' "@rea reaches reactor"
    assert_not_contains "$(afd_take_messages "config-repo")" '"id":1555' "not the consumer"
}
run_test "a short tag reaches its project despite a <name>-backups sibling" test_routes_tag_past_non_repo_sibling

test_real_home_counts_only_repos() {
    # Real artifact (Pattern 11): this box's own home, where the miss happened. Every name the router
    # knows must be a folder with a .git; at least one real repo must be known.
    local known n=0 bad=""
    known=$(AFD_PROJECT_ROOTS="$REAL_HOME" bash -c 'unset _LIB_AFD_MSG_LOADED; source "$1"; _afd_known_projects' _ "$LIB")
    while IFS= read -r k; do
        [[ -n "$k" ]] || continue; n=$((n + 1))
        local d; d=$(find "$REAL_HOME" -maxdepth 1 -mindepth 1 -type d -iname "$k" -print -quit)
        [[ -e "$d/.git" ]] || bad="$bad $k"
    done <<<"$known"
    assert_neq "0" "$n" "the real home must yield at least one project"
    assert_eq "" "$bad" "folders without .git counted as projects:$bad"
}
# CFG-1788: the "at least one" assertion measures the runner's home, not the lib — a test box's home (this sandbox's
# /home/tester, the Z8 gate's container) holds no git repo, so the lib rightly knows none and the test failed there. Where
# no non-hidden dir directly under the real home has a .git (found by find, not by the lib) there is nothing real to count:
# skipped with the measured reason; wherever one exists both assertions run unchanged.
_RH="${REAL_HOME:-$HOME}"   # setup_test sets REAL_HOME; between tests HOME is the real one again
_REAL_REPO=$(find "$_RH" -mindepth 2 -maxdepth 2 -name .git -not -path "$_RH/.*" -print -quit 2>/dev/null || true)
if [[ -n "$_REAL_REPO" ]]; then
    run_test "real home: only git repos count as projects" test_real_home_counts_only_repos
else
    skip_test "real home: only git repos count as projects" "measured: no git repo directly under $_RH (a test box's home), nothing real to count"
fi

# ── CFG-838: a Telegram Reply belongs to the session that SENT the replied-to message ──
# 2026-10-25: the user replied "Test" to config-repo's info message #529. The server stored
# reply_to=529, but no config-repo relay waited, so the line counted as untagged and the first
# consumer (another project) took it. The server now adds reply_to_project (the replied-to
# message's leading [tag]); routing files such a line into that project's queue as if tagged —
# unless that project's waiting relay reads the line itself (a Reply to its question, or any
# Reply while its ask-back is out), which stays in the pool for the relay's claim.
reply() {  # reply <id> <text> <reply_to> [reply_to_project] — one `afd messages` line
    local p=""; [[ -n "${4:-}" ]] && p=",\"reply_to_project\":\"$4\""
    printf '{"id":%s,"message":"%s","timestamp":"t","persona":"Bot","reply_to":%s%s}' "$1" "$2" "$3" "$p"
}

test_reply_routes_to_the_sender_project() {
    setup_env
    pending "$(reply 530 Test 529 config-repo)"
    local out; out=$(afd_route_messages "beta")          # the other project's hook polls first
    assert_eq "config-repo" "$out" "routing reports the Reply's origin project as a foreign target (got: $out)"
    assert_eq "" "$(afd_take_messages "beta")" "the consumer does NOT get the Reply (the 2026-10-25 defect)"
    assert_contains "$(afd_take_messages "config-repo")" '"id":530' "the project that sent #529 gets it, no relay waiting"
}
run_test "2026-10-25: a Reply to config-repo's info #529, consumed by another project, routes to config-repo" test_reply_routes_to_the_sender_project

test_reply_creates_the_target_queue() {
    setup_env
    pending "$(reply 31 ok 30 gamma-radar)"
    afd_route_messages "beta" >/dev/null
    assert_file_exists "$AFD_MSG_DIR/gamma-radar.jsonl" "a project with no queue yet gets one, like a tagged message would"
    assert_file_contains "$AFD_MSG_DIR/gamma-radar.jsonl" '"id":31' "holding the Reply"
}
run_test "a Reply to a project with no queue file yet creates it" test_reply_creates_the_target_queue

test_reply_to_the_waiting_question_is_pooled_for_tier0() {
    setup_env
    mkdir -p "$AFD_MSG_DIR/.waiting"; echo "$$ 529" > "$AFD_MSG_DIR/.waiting/config-repo"
    pending "$(reply 530 y 529 config-repo)"
    afd_route_messages "beta" >/dev/null
    assert_file_contains "$(POOL)" '"id": *530' "a Reply to the question its relay waits on is pooled (the relay's tier-0 claim)"
    assert_file_not_exists "$AFD_MSG_DIR/config-repo.jsonl" "not filed into the project's queue"
    source "$REPO_ROOT/global/hooks/lib-afd-scan.sh"
    local ME=config-repo NOTIF_ID=529 ASK_M="" ASK_C="" ASK_QN=1
    assert_eq "0 530 0" "$(_afd_ask_scan candidate)" "and that relay's scan picks it at tier 0 (reply_to == Q)"
}
run_test "a Reply to the question a relay waits on stays pooled; its scan claims it at tier 0" test_reply_to_the_waiting_question_is_pooled_for_tier0

# Review MAJOR 1 (2026-10-25): pooling EVERY Reply to a project mid-ask-back re-created the defect —
# once that relay exited, the next consumer drained the pool and took the Reply. Only a Reply that can
# be the relay's verdict or answer is pooled: to its question Q, to its ask-back C, or naming #C / #M.
test_reply_during_an_askback_pooled_only_as_verdict() {
    setup_env
    mkdir -p "$AFD_MSG_DIR/.waiting"; echo "$$ 529 claimed 540 541" > "$AFD_MSG_DIR/.waiting/config-repo"
    pending "$(reply 542 y 541 config-repo)" "$(reply 543 'y #540' 538 config-repo)" \
            "$(reply 544 skip 529 config-repo)" "$(reply 545 2 500 config-repo)"
    afd_route_messages "beta" >/dev/null
    assert_file_contains "$(POOL)" '"id": *542' "a Reply to the open ask-back (#541) is its verdict: pooled"
    assert_file_contains "$(POOL)" '"id": *543' "a Reply naming the claimed message (#540) is a verdict too: pooled"
    assert_file_contains "$(POOL)" '"id": *544' "a Reply to the question itself (#529) stays tier 0: pooled"
    assert_file_not_contains "$(POOL)" '"id": *545' "a Reply to an UNRELATED older message (#500) of that project is NOT pooled (MAJOR 1)"
    assert_file_contains "$AFD_MSG_DIR/config-repo.jsonl" '"id":545' "it goes to the project's queue, as a tagged line would"
    assert_file_not_contains "$AFD_MSG_DIR/config-repo.jsonl" '"id":54[234]' "the verdict-shaped Replies do not"
}
run_test "mid-ask-back, only a Reply that can be the verdict or answer stays pooled" test_reply_during_an_askback_pooled_only_as_verdict

# Review MAJOR 1(b): a relay exits (answered, timed out, killed) and leaves pooled Replies behind —
# a tier-0 Reply to its question it never claimed, a Reply to its ask-back the verdict scan left
# alone — and the next consumer drained the whole pool. The drain re-files such lines to their origin.
test_pool_drain_refiles_replies_to_their_origin() {
    setup_env
    mkdir -p "$AFD_MSG_DIR"
    printf '%s\n' '{"id":600,"message":"2","timestamp":"t","pooled":1,"reply_to":500,"reply_to_project":"alpha"}' \
                  '{"id":601,"message":"chat","timestamp":"t","pooled":1}' \
                  '{"id":602,"message":"skip","timestamp":"t","pooled":1,"reply_to":529,"reply_to_project":"config-repo"}' \
                  '{"id":603,"message":"x","timestamp":"t","pooled":1,"reply_to":7,"reply_to_project":"beta"}' \
                  '{"id":604,"message":"to nobody","timestamp":"t","pooled":1,"reply_to":8,"reply_to_project":"not-a-project"}' > "$(POOL)"
    local got; got=$(afd_take_messages "beta")        # no relay waits: the consumer drains the pool
    assert_contains "$got" '"id":601' "an untagged pooled line reaches the consumer, as before (got: $got)"
    assert_contains "$got" '"id":603' "a Reply to the consumer's OWN message reaches the consumer"
    assert_contains "$got" '"id":604' "a Reply whose origin is no known project reaches the consumer, as before"
    assert_not_contains "$got" '"id":600' "a Reply to alpha's message does NOT go to the consumer (the CFG-838 misroute, re-created by the drain)"
    assert_not_contains "$got" '"id":602' "nor a tier-0 Reply to config-repo's question its relay never claimed"
    assert_file_contains "$AFD_MSG_DIR/alpha.jsonl" '"id": *600' "it is re-filed into alpha's queue"
    assert_file_not_contains "$AFD_MSG_DIR/alpha.jsonl" '"pooled"' "without the pool bookkeeping"
    assert_file_contains "$AFD_MSG_DIR/config-repo.jsonl" '"id": *602' "and the tier-0 Reply into config-repo's queue"
    assert_file_not_exists "$(POOL)" "the pool is emptied"
}
run_test "pool drain (no waiter): Replies are re-filed to their origin project, not handed to the consumer" test_pool_drain_refiles_replies_to_their_origin

test_rejected_by_all_drain_refiles_replies_too() {
    setup_env
    mkdir -p "$AFD_MSG_DIR/.waiting"; echo "$$ 3" > "$AFD_MSG_DIR/.waiting/alpha"; echo "$$ 4" > "$AFD_MSG_DIR/.waiting/beta"
    printf '%s\n' '{"id":610,"message":"maybe","timestamp":"t","pooled":1,"rejected":["alpha","beta"],"reply_to":500,"reply_to_project":"config-repo"}' \
                  '{"id":611,"message":"other","timestamp":"t","pooled":1,"rejected":["alpha","beta"]}' > "$(POOL)"
    local got; got=$(afd_take_messages "gamma-radar")
    assert_contains "$got" '"id":611' "a line every waiter rejected reaches the consumer, as before (got: $got)"
    assert_not_contains "$got" '"id":610' "unless it is a Reply to another project's message"
    assert_file_contains "$AFD_MSG_DIR/config-repo.jsonl" '"id": *610' "which is re-filed to that project"
    assert_file_not_contains "$AFD_MSG_DIR/config-repo.jsonl" '"rejected"' "without the rejections"
    assert_file_not_contains "$(POOL)" '"id": *61[01]' "both left the pool"
}
run_test "pool drain (rejected by every waiter): Replies are re-filed to their origin project" test_rejected_by_all_drain_refiles_replies_too

# Review MINOR 3: reply_to_project is machine-written (the sender's full "[$ME]" tag), so it is
# matched EXACTLY (case-insensitive) — never as a prefix the way a human's @tag is.
test_reply_origin_requires_the_exact_project_name() {
    setup_env
    pending "$(reply 530 Test 529 conf)" "$(reply 531 Test 529 Config-Repo)"
    afd_route_messages "beta" >/dev/null
    assert_contains "$(afd_take_messages "beta")" '"id":530' "a prefix (conf) is not a project: the consumer, as untagged today"
    assert_file_not_contains "$AFD_MSG_DIR/config-repo.jsonl" '"id":530' "it is NOT routed to config-repo by prefix"
    assert_file_contains "$AFD_MSG_DIR/config-repo.jsonl" '"id":531' "the full name, any case, routes"
}
run_test "reply_to_project matches a project name exactly, never as a prefix" test_reply_origin_requires_the_exact_project_name

test_reply_to_an_older_message_of_a_waiting_project_is_queued() {
    setup_env
    mkdir -p "$AFD_MSG_DIR/.waiting"; echo "$$ 529" > "$AFD_MSG_DIR/.waiting/config-repo"; echo "$$ 520" > "$AFD_MSG_DIR/.waiting/alpha"
    pending "$(reply 530 skip 500 config-repo)"
    afd_route_messages "beta" >/dev/null
    assert_file_contains "$AFD_MSG_DIR/config-repo.jsonl" '"id":530' "a Reply to an older message of a project whose relay waits on a DIFFERENT question goes to that project's queue"
    assert_file_not_exists "$(POOL)" "not to the pool, although two relays wait"
}
run_test "a Reply to a waiting project's other message is queued for it, not pooled" test_reply_to_an_older_message_of_a_waiting_project_is_queued

test_unknown_reply_origin_is_untagged() {
    setup_env
    pending "$(reply 530 Test 529 not-a-project)"
    afd_route_messages "beta" >/dev/null
    assert_contains "$(afd_take_messages "beta")" '"id":530' "an unknown reply_to_project: the consumer, as an untagged line today"
    mkdir -p "$AFD_MSG_DIR/.waiting"; echo "$$ 3" > "$AFD_MSG_DIR/.waiting/alpha"
    pending "$(reply 531 Test 529 not-a-project)" "$(reply 532 Test 529)"
    afd_route_messages "beta" >/dev/null
    assert_file_contains "$(POOL)" '"id": *531' "…and pooled while a relay waits, as an untagged line today"
    assert_file_contains "$(POOL)" '"id": *532' "a Reply with no reply_to_project (an untagged original, or the user's own message): untagged, as today"
    assert_file_not_exists "$AFD_MSG_DIR/not-a-project.jsonl" "no orphan queue for an unknown origin"
}
run_test "unknown or absent reply_to_project keeps today's untagged behaviour" test_unknown_reply_origin_is_untagged

test_explicit_tag_beats_reply_origin() {
    setup_env
    pending "$(reply 530 '@alpha do this' 529 config-repo)" "$(reply 531 'AFK off' 529 config-repo)"
    touch "$HOME/.afd-afk"
    local out; out=$(afd_route_messages "beta")
    assert_file_contains "$AFD_MSG_DIR/alpha.jsonl" '"id":530' "an explicit @tag on a Reply wins over the replied-to project"
    assert_file_not_exists "$AFD_MSG_DIR/config-repo.jsonl" "the origin project does not get it"
    assert_file_not_exists "$HOME/.afd-afk" "an AFK switch sent as a Reply is still a switch (got: $out)"
}
run_test "a Reply carrying an @tag or an AFK command keeps those meanings" test_explicit_tag_beats_reply_origin

# ── CFG-1664 S2/S5 + CFG-1667: the server routes; the fleet events the CLI mirrored run their side effects ──
setup_fleet() {   # the mock afd records its argv and prints whatever pending.jsonl holds
    setup_env
    cat > "$MOCK_AFD" << 'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$HOME/afd-argv"
if [[ "$1" == "messages" && -f "$HOME/pending.jsonl" ]]; then cat "$HOME/pending.jsonl"; rm -f "$HOME/pending.jsonl"; fi
exit 0
EOF
}
test_poll_names_me_waiting_projects() {
    setup_fleet
    mkdir -p "$AFD_MSG_DIR/.waiting"; echo "$$ 77" > "$AFD_MSG_DIR/.waiting/alpha"   # a live relay of alpha waits
    afd_route_messages "config-repo"
    local argv; argv=$(cat "$HOME/afd-argv")
    assert_contains "$argv" "messages --me config-repo --waiting alpha --timed-out  --projects alpha,beta,config-repo,gamma-radar" \
        "the poll names the consumer, its waiting relays, its timed-out open questions (none here, CFG-1782) and this machine's registry list (got: $argv)"
}
run_test "CFG-1664 S2: the poll carries me, the waiting relays and the known projects" test_poll_names_me_waiting_projects

test_fleet_events_run_side_effects() {
    setup_fleet
    mkdir -p "$AFD_MSG_DIR/.fleet"
    printf 'afk off\ncare off\ndropped dnd on\n' > "$AFD_MSG_DIR/.fleet/events"
    local out; out=$(afd_route_messages "config-repo")
    assert_contains "$out" "fleet:afk:off" "an afk off mirrored from the fleet is reported (got: $out)"
    assert_file_exists "$HOME/.afd-back" "…and is the user's return (lib-parked.sh's stamp)"
    assert_contains "$out" "fleet:care:off:none" "care off with no shift here: none"
    assert_contains "$out" "fleet:dropped:dnd:on" "a dropped offline switch is reported"
    assert_file_not_exists "$AFD_MSG_DIR/.fleet/events" "the events file is consumed"
    assert_file_contains "$HOME/.claude/logs/afk.log" "afk-off by=fleet" "logged by=fleet"
    out=$(afd_route_messages "config-repo")
    assert_eq "" "$out" "nothing is reported twice (got: $out)"
}
run_test "CFG-1667: fleet events mirrored by the CLI run their bash side effects once and are reported" test_fleet_events_run_side_effects

# Review L1: a hook killed mid-way (SIGKILL skips traps, so does Claude Code's hook timeout) leaves its taken copy
# events.<pid> behind with the transitions in it — the next poll queues a dead owner's lines again; a live owner's
# copy (another hook mid-processing) is left alone.
test_fleet_events_stranded_copy_recovered() {
    setup_fleet
    mkdir -p "$AFD_MSG_DIR/.fleet"
    sleep 30 & local live=$!
    printf 'afk off\n' > "$AFD_MSG_DIR/.fleet/events.4000000"      # a dead hook's copy (no such pid)
    printf 'dropped afk on\n' > "$AFD_MSG_DIR/.fleet/events.$live"  # a live hook's copy, mid-processing
    local out; out=$(afd_route_messages "config-repo")
    kill "$live" 2>/dev/null; wait "$live" 2>/dev/null
    assert_contains "$out" "fleet:afk:off" "the dead hook's stranded 'afk off' is queued again and runs (got: $out)"
    assert_not_contains "$out" "fleet:dropped" "a live hook's copy is not taken from it"
    assert_file_not_exists "$AFD_MSG_DIR/.fleet/events.4000000" "the dead owner's copy is gone"
    assert_file_exists "$AFD_MSG_DIR/.fleet/events.$live" "the live owner's copy stays"
    assert_file_not_exists "$AFD_MSG_DIR/.fleet/events" "nothing left queued"
    rm -f "$AFD_MSG_DIR/.fleet/events.$live"
}
run_test "CFG-1667 (L1): a killed hook's stranded events copy is recovered by the next poll" test_fleet_events_stranded_copy_recovered

test_fleet_care_on_arms_fleet_care() {
    setup_fleet
    cat > "$HOME/fleet-care.sh" << 'EOF'
#!/usr/bin/env bash
[[ "$1" == status ]] && { echo "running pid=4242 tmux=fleet-fleet-care"; exit 0; }
echo "$*" >> "$HOME/fc-argv"
EOF
    cat > "$HOME/self-arm.sh" << 'EOF'
#!/usr/bin/env bash
echo "pid=$1 threshold=${CARE_FLEET_THRESHOLD:-none}" >> "$HOME/sa-argv"
echo "CARE_ARMED: this session (fleet-care, pid $1) is the caretaker [self-armed]"
EOF
    export AFD_FLEET_CARE_SH="$HOME/fleet-care.sh" AFD_CARE_SELF_ARM_SH="$HOME/self-arm.sh"
    mkdir -p "$AFD_MSG_DIR/.fleet"; printf 'care on 65\n' > "$AFD_MSG_DIR/.fleet/events"
    local out; out=$(afd_route_messages "config-repo")
    assert_contains "$out" "fleet:care:on:armed" "care on fleet-wide → this machine's running fleet-care self-arms (got: $out)"
    assert_file_contains "$HOME/sa-argv" "pid=4242 threshold=65" "care-self-arm.sh ran for fleet-care's pid with the fleet's threshold"
    printf 'stopped\n' > "$HOME/fc-status"
    cat > "$HOME/fleet-care.sh" << 'EOF'
#!/usr/bin/env bash
[[ "$1" == status ]] && { echo stopped; exit 1; }
echo "$*" >> "$HOME/fc-argv"
EOF
    printf 'care on -\n' > "$AFD_MSG_DIR/.fleet/events"
    out=$(afd_route_messages "config-repo")
    assert_contains "$out" "fleet:care:on:starting" "fleet-care stopped → it is started, detached (got: $out)"
    sleep 0.5
    assert_file_contains "$HOME/fc-argv" "up" "fleet-care.sh up was run"
    unset AFD_FLEET_CARE_SH AFD_CARE_SELF_ARM_SH
}
run_test "CFG-1667 (Q-1667-CAREUP): care on fleet-wide arms this machine's fleet-care, or starts it" test_fleet_care_on_arms_fleet_care

# ── CFG-1809 fix round (review 2026-12-29): a forwarded line is type-only — the take leaves it (fail closed, LOW-1), the idle
# waiter takes forwarded lines alone (MED-3); a label names REGISTERED projects only (LOW-2) ──
fwd_line() { printf '{"id":%s,"message":"%s","timestamp":"t","persona":"Bot","redirected":true,"forwarded_from":"gamma"}' "$1" "$2"; }
ord_line() { printf '{"id":%s,"message":"%s","timestamp":"t","persona":"Bot"}' "$1" "$2"; }
line_ids() { python3 -c 'import json,sys; print(",".join(str(json.loads(l)["id"]) for l in sys.stdin if l.strip()))'; }

test_take_leaves_forwarded_and_only_forwarded_takes_them() {
    setup_env; mkdir -p "$AFD_MSG_DIR"
    printf '%s\n' "$(ord_line 700 one)" "$(fwd_line 701 fwd-one)" "$(ord_line 702 two)" "$(fwd_line 703 fwd-two)" > "$AFD_MSG_DIR/beta.jsonl"
    local got; got=$(afd_take_messages beta)
    assert_eq "700,702" "$(line_ids <<< "$got")" "the ordinary lines are taken, in order (got: $got)"
    assert_not_contains "$got" "forwarded_from" "a forwarded line is not: type-only (CFG-1809)"
    assert_eq "701,703" "$(line_ids < "$AFD_MSG_DIR/beta.jsonl")" "the forwarded lines stay queued, in order (queue: $(cat "$AFD_MSG_DIR/beta.jsonl"))"
    assert_eq "" "$(ls "$AFD_MSG_DIR"/beta.jsonl.* 2>/dev/null)" "no temp file left behind"
    got=$(afd_take_messages beta --only-forwarded)
    assert_eq "701,703" "$(line_ids <<< "$got")" "--only-forwarded takes them (got: $got)"
    assert_eq "" "$(cat "$AFD_MSG_DIR/beta.jsonl" 2>/dev/null)" "and leaves the queue empty"
    # --only-forwarded takes nothing ordinary and never the pool
    printf '%s\n' "$(ord_line 704 three)" > "$AFD_MSG_DIR/beta.jsonl"
    echo '{"id":705,"message":"pooled","timestamp":"t","persona":"Bot","pooled":1}' > "$AFD_MSG_DIR/.untagged.jsonl"
    assert_eq "" "$(afd_take_messages beta --only-forwarded)" "no forwarded line: nothing"
    assert_eq "704" "$(line_ids < "$AFD_MSG_DIR/beta.jsonl")" "the ordinary line untouched"
    assert_file_contains "$AFD_MSG_DIR/.untagged.jsonl" '"pooled"' "the pool untouched"
    printf '%s\n' "$(fwd_line 706 fwd-three)" >> "$AFD_MSG_DIR/beta.jsonl"
    assert_eq "706" "$(line_ids <<< "$(afd_take_messages beta --only-forwarded)")" "a forwarded line among ordinary ones: it alone"
    assert_eq "704" "$(line_ids < "$AFD_MSG_DIR/beta.jsonl")" "the ordinary line still there"
    assert_file_contains "$AFD_MSG_DIR/.untagged.jsonl" '"pooled"' "the pool still untouched"
}
run_test "CFG-1809 MED-3: a take leaves forwarded lines; --only-forwarded takes only them, never the pool" test_take_leaves_forwarded_and_only_forwarded_takes_them

test_take_split_fails_closed() {
    setup_env; mkdir -p "$AFD_MSG_DIR"
    printf '%s\n' "$(ord_line 710 one)" "$(fwd_line 711 fwd)" > "$AFD_MSG_DIR/beta.jsonl"
    local before saved got; before=$(cat "$AFD_MSG_DIR/beta.jsonl"); saved=$(declare -f _python3)
    _python3() { return 1; }   # python fails mid-take
    got=$(afd_take_messages beta)
    assert_eq "" "$got" "python failed: NOTHING is handed out — a forwarded line never reaches the prompt hook as context (LOW-1; got: $got)"
    assert_eq "$before" "$(cat "$AFD_MSG_DIR/beta.jsonl")" "the queue is as it was: no line lost, none doubled"
    got=$(afd_take_messages beta --only-forwarded)
    assert_eq "" "$got" "nor by the forwarded take (got: $got)"
    assert_eq "$before" "$(cat "$AFD_MSG_DIR/beta.jsonl")" "the queue still as it was"
    eval "$saved"
    assert_eq "" "$(ls "$AFD_MSG_DIR"/beta.jsonl.* 2>/dev/null)" "no temp file left behind"
    assert_eq "710" "$(line_ids <<< "$(afd_take_messages beta)")" "python back: the ordinary line is taken"
}
run_test "CFG-1809 LOW-1: a failed split hands out nothing and leaves the queue untouched" test_take_split_fails_closed

test_registered_projects_from_the_registry() {
    setup_env
    export AFD_REGISTRY="$HOME/registry.md"
    cat > "$AFD_REGISTRY" << 'EOF'
| Machine ID | Platform | Home | Location | Claude Code | Notes |
|---|---|---|---|---|---|
| `box-one` | Linux | `/home/user/` | Home | Deployed | Primary |

| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |
|---------|----------|--------|------|--------------|----------|------|-------|-------|
| MixedCase | P1 | — | `~/MixedCase` | `x/MixedCase` (public) | box-one | research | active | notes |
| child-proj | P3 | parent-proj | `~/parent-proj/subdir` | — | box-one | code | active | — |
| odd-path | P2 | — | `~/odd-path (build/canonical)` | — | box-one | config | active | — |
| retired | P6 | — | `~/retired` | — | — | — | — | — |
EOF
    local got; got=$(_afd_registered_projects)
    assert_eq $'child-proj\nmixedcase\nodd-path\nsubdir' "$got" "the Project column and the Path's basename of every P1–P5 row, lowercased, sorted; machines and other rows not (got: $got)"
    rm -f "$AFD_REGISTRY"
    assert_eq "" "$(_afd_registered_projects)" "no registry: nothing"
    unset AFD_REGISTRY; export CONFIG_REPO="$TEST_TMPDIR/repo"; mkdir -p "$CONFIG_REPO"; : > "$CONFIG_REPO/sync.sh"
    printf '%s\n' "| Project | Priority | Parent | Path | GitHub Remote | Machines | Type | Phase | Notes |" "|---|---|---|---|---|---|---|---|---|" \
        "| beta | P2 | — | \`~/beta\` | — | — | — | — | — |" > "$CONFIG_REPO/registry.md"
    assert_eq "beta" "$(_afd_registered_projects)" "else the config repo's registry.md (lib-detect-repo.sh)"
    unset CONFIG_REPO
}
run_test "CFG-1809 LOW-2: _afd_registered_projects reads the registry's project rows (AFD_REGISTRY, else the config repo's)" test_registered_projects_from_the_registry

# CFG-1782: every poll reports this machine's timed-out questions still open (lib-afd-asked.sh afd_asked_open_timeouts), so
# the server counts them among the open questions untagged free text is judged against; nothing recorded → the flag is sent
# empty (the server clears that machine's report).
test_poll_reports_timed_out_questions() {
    setup_env
    cat > "$MOCK_AFD" << 'EOF'
#!/usr/bin/env bash
echo "$@" >> "$HOME/afd-args.log"
exit 0
EOF
    chmod +x "$MOCK_AFD"
    afd_route_messages "config-repo"
    assert_file_contains "$HOME/afd-args.log" "--timed-out  --projects" "the poll carries the flag, empty, with nothing recorded"
    mkdir -p "$AFD_MSG_DIR"
    python3 -c '
import json, sys, time
now = int(time.time())
ev = [{"ev":"asked","q":42,"project":"alpha","sid":"s","pid":"","question":"Q?","wait":2700,"at":now-3000},
      {"ev":"outcome","q":42,"outcome":"timeout","told":"x","at":now-300},
      {"ev":"asked","q":43,"project":"beta","sid":"s","pid":"","question":"Q2?","wait":2700,"at":now-9000},
      {"ev":"outcome","q":43,"outcome":"timeout","told":"x","at":now-7200}]
with open(sys.argv[1], "w") as f:
    for e in ev: f.write(json.dumps(e) + "\n")' "$AFD_MSG_DIR/.asked.jsonl"
    : > "$HOME/afd-args.log"
    afd_route_messages "config-repo"
    assert_file_contains "$HOME/afd-args.log" "--timed-out 42 --projects" "the timeout of 5 min ago is reported; the two-hour-old one is not"
}
run_test "CFG-1782: the poll reports this machine's timed-out questions still open" test_poll_reports_timed_out_questions

suite_summary
