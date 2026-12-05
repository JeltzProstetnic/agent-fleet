#!/usr/bin/env bash
# Tests for setup/scripts/cc-account-store.sh — per-session Claude account store, CFG-922
# (docs/pending-cfg917-parallel-accounts.md, "CFG-922 design"). Ships with the template since CFG-1174 (S1).
# Everything runs against a fake HOME: fake mirror, fake claude-swap data dir, stub cswap-fleet, and a
# `sleep` process standing in for the af shell that owns a session. No credential VALUE is ever printed.
source "$(dirname "$0")/test-helpers.sh"

suite_header "cc-account-store.sh"

SCRIPT="$REPO_ROOT/setup/scripts/cc-account-store.sh"

# Fixture: home $1 with mirror (default login = max, slot 2), registry with ultra (slot 1) + max (slot 2),
# a bootstrapped ultra profile, and a stub cswap that logs its calls and env; CSWAP_STUB_BOOTSTRAP=1 makes
# `run N --require-session -- --version` create slot N's profile like cswap's bootstrap would.
_fx() {
    local h="$1" m="$1/.cc-mirror/mclaude/config" d="$1/.local/share/claude-swap"
    mkdir -p "$m/sessions" "$d/sessions/1-ultra_example.com" "$1/.local/state" "$1/bin"
    echo '{"claudeAiOauth":{"accessToken":"SECRET-TOKEN-MAX","refreshToken":"SECRET-RT-MAX","expiresAt":1}}' > "$m/.credentials.json"
    echo '{"oauthAccount":{"emailAddress":"max@example.com","organizationUuid":"org-max","accountUuid":"u2"}}' > "$m/.claude.json"
    echo '{"claudeAiOauth":{"accessToken":"SECRET-TOKEN-ULTRA","refreshToken":"SECRET-RT-ULTRA","expiresAt":1}}' > "$d/sessions/1-ultra_example.com/.credentials.json"
    echo '{"oauthAccount":{"emailAddress":"ultra@example.com","organizationUuid":"org-ultra"}}' > "$d/sessions/1-ultra_example.com/.claude.json"
    cat > "$d/sequence.json" <<'EOF'
{"activeAccountNumber": 2, "sequence": [1, 2], "accounts": {
 "1": {"email": "ultra@example.com", "organizationUuid": "org-ultra", "alias": "ultra"},
 "2": {"email": "max@example.com", "organizationUuid": "org-max", "alias": "max"}}}
EOF
    cat > "$1/bin/cswap" <<STUB
#!/usr/bin/env bash
echo "ARGS=\$* SEC=\${CLAUDE_SECURESTORAGE_CONFIG_DIR-unset}" >> "$1/cswap.calls"
if [ "\${CSWAP_STUB_BOOTSTRAP:-}" = 1 ] && [ "\$1" = run ]; then
    p="$d/sessions/\$2-"; case "\$2" in 1) p="\${p}ultra_example.com";; 2) p="\${p}max_example.com";; esac
    mkdir -p "\$p"; echo '{"claudeAiOauth":{"accessToken":"SECRET-BOOT","refreshToken":"SECRET-RT-BOOT"}}' > "\$p/.credentials.json"
    rm -f "$d/sessions/.\$(basename "\$p").cswap-stale-credentials"
fi
STUB
    chmod +x "$1/bin/cswap"
}
# Run the script against home $1 (unset session env first; callers add AFLEET_ACCOUNT_STORE etc.). An in-session
# call (AFLEET_ACCOUNT_STORE=…) also gets CLAUDE_SECURESTORAGE_CONFIG_DIR=<same>, as af exports both — unless the
# caller sets its own or NO_SEC=1 asks for the "store never reached Claude Code" shape.
_st() {
    local h="$1" a sec=(); shift
    for a in "$@"; do case "$a" in
        AFLEET_ACCOUNT_STORE=*) [ "${NO_SEC:-}" = 1 ] || sec=(CLAUDE_SECURESTORAGE_CONFIG_DIR="${a#*=}") ;;
        CLAUDE_SECURESTORAGE_CONFIG_DIR=*) sec=() ;;
    esac; done
    env -u CLAUDE_SECURESTORAGE_CONFIG_DIR -u AFLEET_ACCOUNT_STORE -u CLAUDECODE -u CSWAP_REAL_HOME \
        HOME="$h" XDG_DATA_HOME="$h/.local/share" XDG_STATE_HOME="$h/.local/state" CLAUDE_CONFIG_DIR="$h/.cc-mirror/mclaude/config" \
        CC_STORE_CSWAP="$h/bin/cswap" CC_STORE_LOCK_TIMEOUT="${LOCK_T:-2}" "${sec[@]}" "$@"
}
# A process standing in for the af shell that owns a session. stdout/stderr detached: a background job
# inheriting the $(...) pipe would make the substitution wait for the whole sleep. Long-lived (a slow run
# must not turn a live owner into "exit 5"); every owner is killed at suite exit.
OWNERS_FILE="$(mktemp "${TMPDIR:-/tmp}/cfgtest-owners.XXXXXX")"
# Keep the suite's own status: `xargs kill` on owners a test already killed exits 123, and as the
# trap's last word that became the script's exit code (2026-11-08: 32/32 passed, runner saw a failure).
trap '_rc=$?; xargs -r kill < "$OWNERS_FILE" 2>/dev/null || true; rm -f "$OWNERS_FILE"; exit $_rc' EXIT
_owner() { sleep 600 >/dev/null 2>&1 </dev/null & echo $! >> "$OWNERS_FILE"; echo $!; }
_ticks() { sed 's/.*) //' "/proc/$1/stat" | awk '{print $20}'; }
STORES=".local/state/cswap-fleet/stores"
MIR=".cc-mirror/mclaude/config"
ULTRA=".local/share/claude-swap/sessions/1-ultra_example.com"
_sha() { sha256sum "$1" | cut -c1-16; }

test_init_default() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local o; o=$(_owner)
    local out; out=$(_st "$h" bash "$SCRIPT" init s1 --owner "$o")
    assert_eq "$h/$STORES/sess-s1" "$out" "init prints the per-session store path"
    assert_eq "$h/$MIR" "$(readlink "$h/$STORES/sess-s1")" "a new session starts on the default lineage (the mirror)"
    assert_file_exists "$h/$STORES/sess-s1.json"
    assert_eq "$o" "$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["owner"])' "$h/$STORES/sess-s1.json")"
    kill "$o" 2>/dev/null
}
run_test "init: link → mirror, sidecar records the owner pid, prints the store path" test_init_default

test_init_account_pins() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local o; o=$(_owner)
    local out; out=$(_st "$h" bash "$SCRIPT" init s2 --owner "$o" --account ultra 2>/dev/null)
    assert_eq "$h/$STORES/sess-s2" "$out"
    assert_eq "$h/$ULTRA" "$(readlink "$h/$STORES/sess-s2")" "--account ultra → ultra's cswap profile dir"
    assert_file_exists "$h/$ULTRA/sessions/$o.json" "lease record in the profile (cswap's live-session protocol)"
    local pid; pid=$(python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));print(d["pid"], d["fleetLease"], d["procStart"].isdigit())' "$h/$ULTRA/sessions/$o.json")
    assert_eq "$o s2 True" "$pid" "lease = owner pid, tagged with the session id, procStart from /proc"
    kill "$o" 2>/dev/null
}
run_test "init --account <non-default>: link → profile dir + lease record" test_init_account_pins

test_pin_hot_swap() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local o; o=$(_owner)
    _st "$h" bash "$SCRIPT" init s3 --owner "$o" >/dev/null
    local before_m before_u; before_m=$(_sha "$h/$MIR/.credentials.json"); before_u=$(_sha "$h/$ULTRA/.credentials.json")
    local out; out=$(_st "$h" env AFLEET_ACCOUNT_STORE="$h/$STORES/sess-s3" CLAUDECODE=1 bash "$SCRIPT" pin ultra 2>&1); local rc=$?
    assert_eq "0" "$rc" "pin ultra succeeds: $out"
    assert_eq "$h/$ULTRA" "$(readlink "$h/$STORES/sess-s3")" "link retargeted to ultra's profile"
    assert_file_exists "$h/$ULTRA/sessions/$o.json" "lease written"
    [ -e "$h/$MIR/.oauth_refresh.lock" ] && { echo "refresh lock left behind on the old store"; return 1; }
    [ -e "$h/$MIR.lock" ] && { echo "legacy lock left behind on the old store"; return 1; }
    assert_eq "$before_m" "$(_sha "$h/$MIR/.credentials.json")" "mirror credentials untouched"
    assert_eq "$before_u" "$(_sha "$h/$ULTRA/.credentials.json")" "profile credentials untouched"
    assert_not_contains "$out" "SECRET" "no credential value in the output"
    assert_contains "$out" "ultra"
    assert_file_not_exists "$h/cswap.calls" "a usable profile needs no cswap call"
    kill "$o" 2>/dev/null
}
run_test "pin (in-session): retargets under CC's lock pair, leases, never touches credential bytes" test_pin_hot_swap

test_pin_back_to_default() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local o; o=$(_owner)
    _st "$h" bash "$SCRIPT" init s4 --owner "$o" --account ultra >/dev/null 2>&1
    local out; out=$(_st "$h" env AFLEET_ACCOUNT_STORE="$h/$STORES/sess-s4" CLAUDECODE=1 bash "$SCRIPT" pin max 2>&1)
    assert_eq "$h/$MIR" "$(readlink "$h/$STORES/sess-s4")" "back on the mirror"
    assert_file_not_exists "$h/$ULTRA/sessions/$o.json" "lease removed from the profile we left"
    [ -e "$h/$ULTRA/.oauth_refresh.lock" ] && { echo "lock left on the profile"; return 1; }
    assert_contains "$out" "default"
    kill "$o" 2>/dev/null
}
run_test "pin <default account>: back onto the mirror, lease dropped, locks released" test_pin_back_to_default

test_pin_same_is_noop() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local o; o=$(_owner)
    _st "$h" bash "$SCRIPT" init s5 --owner "$o" >/dev/null
    local out rc; out=$(_st "$h" env AFLEET_ACCOUNT_STORE="$h/$STORES/sess-s5" bash "$SCRIPT" pin max 2>&1); rc=$?
    assert_eq "0" "$rc"; assert_contains "$out" "already"
    kill "$o" 2>/dev/null
}
run_test "pin to the account the session is already on → no-op" test_pin_same_is_noop

test_pin_refuses_without_store() {
    local h="$TEST_TMPDIR/h"; _fx "$h"
    local out rc; out=$(_st "$h" env CLAUDECODE=1 bash "$SCRIPT" pin ultra 2>&1); rc=$?
    assert_eq "3" "$rc" "no AFLEET_ACCOUNT_STORE → exit 3"
    assert_eq "$h/$MIR" "$(readlink -f "$h/$MIR")"   # nothing moved; mirror still a plain dir
    assert_not_contains "$(ls -A "$h/.local/share/claude-swap/sessions/1-ultra_example.com")" "sessions"
}
run_test "pin without a per-session store (plain mclaude session) refuses with exit 3" test_pin_refuses_without_store

test_pin_refuses_when_store_not_active() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local o; o=$(_owner)
    _st "$h" bash "$SCRIPT" init s11 --owner "$o" >/dev/null
    # af exported the link, but Claude Code never received CLAUDE_SECURESTORAGE_CONFIG_DIR (e.g. a launcher
    # dropped it): retargeting would change nothing for CC while reporting success.
    local out rc; out=$(NO_SEC=1 _st "$h" env AFLEET_ACCOUNT_STORE="$h/$STORES/sess-s11" CLAUDECODE=1 bash "$SCRIPT" pin ultra 2>&1); rc=$?
    assert_eq "3" "$rc" "store not active in this session → exit 3"
    assert_eq "$h/$MIR" "$(readlink "$h/$STORES/sess-s11")" "link unchanged"
    assert_contains "$out" "not active"
    kill "$o" 2>/dev/null
}
run_test "pin refuses when CLAUDE_SECURESTORAGE_CONFIG_DIR did not reach Claude Code (link ≠ live store)" test_pin_refuses_when_store_not_active

test_pin_waits_for_cc_lock() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local o; o=$(_owner)
    _st "$h" bash "$SCRIPT" init s6 --owner "$o" >/dev/null
    mkdir "$h/$MIR/.oauth_refresh.lock"   # a live Claude Code refresh in flight on the old store
    local out rc; out=$(LOCK_T=0.3 _st "$h" env AFLEET_ACCOUNT_STORE="$h/$STORES/sess-s6" bash "$SCRIPT" pin ultra 2>&1); rc=$?
    assert_eq "7" "$rc" "held refresh lock → refuse (exit 7), never retarget mid-refresh"
    assert_eq "$h/$MIR" "$(readlink "$h/$STORES/sess-s6")" "link unchanged"
    assert_file_not_exists "$h/$ULTRA/sessions/$o.json" "no lease left behind after a refused move"
    [ -d "$h/$MIR/.oauth_refresh.lock" ] || { echo "a fresh foreign lock must not be removed"; return 1; }
    assert_contains "$out" "refresh"
    kill "$o" 2>/dev/null
}
run_test "pin refuses while CC holds the old store's refresh lock (fresh lock is never stolen)" test_pin_waits_for_cc_lock

test_pin_takes_over_stale_lock() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local o; o=$(_owner)
    _st "$h" bash "$SCRIPT" init s7 --owner "$o" >/dev/null
    mkdir "$h/$MIR/.oauth_refresh.lock"; touch -d '3 minutes ago' "$h/$MIR/.oauth_refresh.lock"
    local rc; _st "$h" env AFLEET_ACCOUNT_STORE="$h/$STORES/sess-s7" bash "$SCRIPT" pin ultra >/dev/null 2>&1; rc=$?
    assert_eq "0" "$rc" "a lock older than CC's 60 s staleness is dead and taken over"
    assert_eq "$h/$ULTRA" "$(readlink "$h/$STORES/sess-s7")"
    [ -e "$h/$MIR/.oauth_refresh.lock" ] && { echo "stale lock not cleaned"; return 1; }
    kill "$o" 2>/dev/null
}
run_test "pin takes over a stale (>60 s) refresh lock, like CC and cswap do" test_pin_takes_over_stale_lock

# S3: CC's write path takes a THIRD lock, <store>/.storage-write.lock (proper-lockfile, stale 15 s), around
# whole-file rewrites; a retarget while it is held could misfile account A's full object into B's profile.
test_pin_waits_for_storage_write_lock() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local o; o=$(_owner)
    _st "$h" bash "$SCRIPT" init w1 --owner "$o" >/dev/null
    mkdir "$h/$MIR/.storage-write.lock"
    local rc; LOCK_T=0.3 _st "$h" env AFLEET_ACCOUNT_STORE="$h/$STORES/sess-w1" bash "$SCRIPT" pin ultra >/dev/null 2>&1; rc=$?
    assert_eq "7" "$rc" "a fresh .storage-write.lock on the old store → refuse"
    assert_eq "$h/$MIR" "$(readlink "$h/$STORES/sess-w1")"
    [ -e "$h/$MIR/.oauth_refresh.lock" ] && { echo "primary lock left behind after a refused move"; return 1; }
    assert_file_not_exists "$h/$ULTRA/sessions/$o.json" "no lease left behind"
    touch -d '20 seconds ago' "$h/$MIR/.storage-write.lock"
    _st "$h" env AFLEET_ACCOUNT_STORE="$h/$STORES/sess-w1" bash "$SCRIPT" pin ultra >/dev/null 2>&1; rc=$?
    assert_eq "0" "$rc" "a .storage-write.lock older than its 15 s staleness is dead and taken over"
    [ -e "$h/$MIR/.storage-write.lock" ] && { echo "stale storage-write lock not cleaned"; return 1; }
    kill "$o" 2>/dev/null
}
run_test "pin honours CC's third lock (.storage-write.lock, stale 15 s)" test_pin_waits_for_storage_write_lock

# S6: a stale-lock takeover is serialized through <lock>.takeover (claude_locks.py:96-125): two waiters that
# both saw a dead holder must not both rmdir+mkdir. A FRESH takeover dir means another waiter is mid-takeover.
test_stale_lock_takeover_is_serialized() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local o; o=$(_owner)
    _st "$h" bash "$SCRIPT" init k1 --owner "$o" >/dev/null
    mkdir "$h/$MIR/.oauth_refresh.lock" "$h/$MIR/.oauth_refresh.lock.takeover"; touch -d '3 minutes ago' "$h/$MIR/.oauth_refresh.lock"
    local rc; LOCK_T=0.4 _st "$h" env AFLEET_ACCOUNT_STORE="$h/$STORES/sess-k1" bash "$SCRIPT" pin ultra >/dev/null 2>&1; rc=$?
    assert_eq "7" "$rc" "another waiter owns the takeover: defer, do not steal"
    [ -d "$h/$MIR/.oauth_refresh.lock" ] || { echo "stale lock removed although a fresh takeover dir existed"; return 1; }
    touch -d '10 seconds ago' "$h/$MIR/.oauth_refresh.lock.takeover"   # that waiter died mid-takeover (>5 s)
    _st "$h" env AFLEET_ACCOUNT_STORE="$h/$STORES/sess-k1" bash "$SCRIPT" pin ultra >/dev/null 2>&1; rc=$?
    assert_eq "0" "$rc" "a dead takeover is cleared and the stale lock taken over"
    [ -e "$h/$MIR/.oauth_refresh.lock.takeover" ] && { echo "takeover dir left behind"; return 1; }
    kill "$o" 2>/dev/null
}
run_test "stale-lock takeover goes through <lock>.takeover (never two takers)" test_stale_lock_takeover_is_serialized

# S7: a failed retarget must not leave the new lease (an orphan lease keeps the slot read-only in cswap),
# and a recycled owner pid (same number, different start ticks) is not a live owner.
test_failed_retarget_drops_new_lease() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local o; o=$(_owner)
    _st "$h" bash "$SCRIPT" init r7 --owner "$o" >/dev/null
    chmod 500 "$h/$STORES"   # the link's directory refuses the temp link → retarget fails
    local rc; _st "$h" env AFLEET_ACCOUNT_STORE="$h/$STORES/sess-r7" bash "$SCRIPT" pin ultra >/dev/null 2>&1; rc=$?
    chmod 700 "$h/$STORES"
    assert_neq "0" "$rc" "retarget failed → non-zero"
    assert_file_not_exists "$h/$ULTRA/sessions/$o.json" "new lease withdrawn after the failed retarget"
    [ -e "$h/$MIR/.oauth_refresh.lock" ] && { echo "lock left behind"; return 1; }
    kill "$o" 2>/dev/null
}
run_test "a failed retarget withdraws the new lease and releases the locks" test_failed_retarget_drops_new_lease

test_pin_refuses_recycled_owner_pid() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local o; o=$(_owner)
    _st "$h" bash "$SCRIPT" init r8 --owner "$o" >/dev/null
    python3 - "$h/$STORES/sess-r8.json" <<'EOF'
import json,sys; f=sys.argv[1]; d=json.load(open(f)); d["ownerStart"]="1"; json.dump(d,open(f,"w"))
EOF
    local rc; _st "$h" env AFLEET_ACCOUNT_STORE="$h/$STORES/sess-r8" bash "$SCRIPT" pin ultra >/dev/null 2>&1; rc=$?
    assert_eq "5" "$rc" "pid alive but start ticks differ → not our owner → exit 5"
    assert_file_not_exists "$h/$ULTRA/sessions/$o.json"
    kill "$o" 2>/dev/null
}
run_test "pin refuses when the recorded owner pid was recycled (start ticks mismatch)" test_pin_refuses_recycled_owner_pid

# S4: the poller may consume a dormant profile between our usable-check and our lease; the lease must land
# BEFORE the decision to use the profile stands, and the profile is re-verified after the lease.
# CC_STORE_TEST_AFTER_LEASE runs a command right after the lease is written (test seam).
test_pin_reverifies_profile_after_lease() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local o; o=$(_owner)
    _st "$h" bash "$SCRIPT" init s4a --owner "$o" >/dev/null
    local rc; CC_STORE_TEST_AFTER_LEASE="rm -f $h/$ULTRA/.credentials.json" \
        _st "$h" env AFLEET_ACCOUNT_STORE="$h/$STORES/sess-s4a" bash "$SCRIPT" pin ultra >/dev/null 2>&1; rc=$?
    assert_eq "6" "$rc" "profile invalidated under us and no bootstrap possible → refuse"
    assert_eq "$h/$MIR" "$(readlink "$h/$STORES/sess-s4a")" "link unchanged"
    assert_file_not_exists "$h/$ULTRA/sessions/$o.json" "lease withdrawn on refusal"
    kill "$o" 2>/dev/null
}
run_test "pin re-verifies the profile after leasing it (poller consumed it in between → refuse, no lease)" test_pin_reverifies_profile_after_lease

test_pin_reseeds_stale_quiescent_profile() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local o; o=$(_owner)
    _st "$h" bash "$SCRIPT" init s4b --owner "$o" >/dev/null
    touch "$h/.local/share/claude-swap/sessions/.1-ultra_example.com.cswap-stale-credentials"
    local rc; CSWAP_STUB_BOOTSTRAP=1 _st "$h" env AFLEET_ACCOUNT_STORE="$h/$STORES/sess-s4b" bash "$SCRIPT" pin ultra >/dev/null 2>&1; rc=$?
    assert_eq "0" "$rc"
    assert_file_contains "$h/cswap.calls" "ARGS=run 1 --require-session -- --version" "a stale-marked, quiescent profile is re-seeded by cswap (a consumed generation must never be pinned)"
    assert_file_not_exists "$h/.local/share/claude-swap/sessions/.1-ultra_example.com.cswap-stale-credentials"
    assert_file_exists "$h/$ULTRA/sessions/$o.json"
    kill "$o" 2>/dev/null
}
run_test "pin re-seeds a stale-marked quiescent profile before leasing it" test_pin_reseeds_stale_quiescent_profile

test_pin_joins_stale_but_live_profile() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local o other; o=$(_owner); other=$(_owner)
    _st "$h" bash "$SCRIPT" init s4c --owner "$o" >/dev/null
    touch "$h/.local/share/claude-swap/sessions/.1-ultra_example.com.cswap-stale-credentials"
    mkdir -p "$h/$ULTRA/sessions"; echo "{\"pid\": $other, \"procStart\": \"$(_ticks "$other")\", \"sessionId\": \"x\"}" > "$h/$ULTRA/sessions/$other.json"
    local rc; _st "$h" env AFLEET_ACCOUNT_STORE="$h/$STORES/sess-s4c" bash "$SCRIPT" pin ultra >/dev/null 2>&1; rc=$?
    assert_eq "0" "$rc" "another live holder owns the stale-marked lineage: join it"
    assert_file_not_exists "$h/cswap.calls" "no bootstrap under a live holder"
    kill "$o" "$other" 2>/dev/null
}
run_test "pin joins a stale-marked profile that another live session holds (no re-seed)" test_pin_joins_stale_but_live_profile

test_pin_bootstraps_missing_profile() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local o; o=$(_owner)
    # make ultra the default (mirror = ultra) so max is the non-default account without a profile
    echo '{"oauthAccount":{"emailAddress":"ultra@example.com","organizationUuid":"org-ultra"}}' > "$h/$MIR/.claude.json"
    python3 - "$h/.local/share/claude-swap/sequence.json" <<'EOF'
import json,sys; f=sys.argv[1]; d=json.load(open(f)); d["activeAccountNumber"]=1; json.dump(d,open(f,"w"))
EOF
    _st "$h" bash "$SCRIPT" init s8 --owner "$o" >/dev/null
    local rc; CSWAP_STUB_BOOTSTRAP=1 _st "$h" env AFLEET_ACCOUNT_STORE="$h/$STORES/sess-s8" bash "$SCRIPT" pin max >/dev/null 2>&1; rc=$?
    assert_eq "0" "$rc"
    assert_file_contains "$h/cswap.calls" "ARGS=run 2 --require-session -- --version" "bootstrap through cswap's own session setup, never the fast path"
    assert_eq "$h/.local/share/claude-swap/sessions/2-max_example.com" "$(readlink "$h/$STORES/sess-s8")"
    kill "$o" 2>/dev/null
}
run_test "pin to an account without a profile bootstraps it via cswap run --require-session" test_pin_bootstraps_missing_profile

test_pin_refuses_when_bootstrap_fails() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local o; o=$(_owner)
    rm -rf "$h/$ULTRA"   # ultra has no profile and the stub cswap does not create one
    _st "$h" bash "$SCRIPT" init s9 --owner "$o" >/dev/null
    local rc; _st "$h" env AFLEET_ACCOUNT_STORE="$h/$STORES/sess-s9" bash "$SCRIPT" pin ultra >/dev/null 2>&1; rc=$?
    assert_eq "6" "$rc" "no usable profile after bootstrap → exit 6"
    assert_eq "$h/$MIR" "$(readlink "$h/$STORES/sess-s9")" "link unchanged"
    kill "$o" 2>/dev/null
}
run_test "pin refuses (exit 6) when the profile cannot be bootstrapped; link unchanged" test_pin_refuses_when_bootstrap_fails

# CFG-1301 live bug (Z8, 2026-12-05): a FRESH machine has no claude-swap sessions/ dir at all. `readlink -f` cannot
# resolve a path whose parent is missing, so is_profile() said "not a profile", the bootstrap was skipped and the link
# was pinned to a directory that did not exist — Claude Code then said "Not logged in" (localva's brain.sh … max).
_fresh_machine() {  # $1 home: ultra is the default (mirror), and claude-swap has never made a session profile
    echo '{"oauthAccount":{"emailAddress":"ultra@example.com","organizationUuid":"org-ultra"}}' > "$1/$MIR/.claude.json"
    python3 - "$1/.local/share/claude-swap/sequence.json" <<'EOF'
import json,sys; f=sys.argv[1]; d=json.load(open(f)); d["activeAccountNumber"]=1; json.dump(d,open(f,"w"))
EOF
    rm -rf "$1/.local/share/claude-swap/sessions"
}
test_init_account_bootstraps_on_a_fresh_machine() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; _fresh_machine "$h"; local o; o=$(_owner)
    local out rc; out=$(CSWAP_STUB_BOOTSTRAP=1 _st "$h" bash "$SCRIPT" init s20 --owner "$o" --account max 2>/dev/null); rc=$?
    assert_eq "0" "$rc" "init --account max succeeds once the profile is bootstrapped"
    assert_file_contains "$h/cswap.calls" "ARGS=run 2 --require-session -- --version" "the missing profile is bootstrapped, not skipped"
    assert_eq "$h/.local/share/claude-swap/sessions/2-max_example.com" "$(readlink "$h/$STORES/sess-s20")"
    assert_file_exists "$h/.local/share/claude-swap/sessions/2-max_example.com/.credentials.json" "the link names a profile that holds a login"
    kill "$o" 2>/dev/null
}
run_test "init --account <non-default> on a fresh machine (no sessions/ dir) bootstraps the profile" test_init_account_bootstraps_on_a_fresh_machine

test_init_account_refuses_missing_profile_on_a_fresh_machine() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; _fresh_machine "$h"; local o; o=$(_owner)
    local rc; _st "$h" bash "$SCRIPT" init s21 --owner "$o" --account max >/dev/null 2>&1; rc=$?   # stub makes no profile
    assert_eq "6" "$rc" "no profile could be made → exit 6, never a pin to a missing directory"
    assert_eq "$h/$MIR" "$(readlink "$h/$STORES/sess-s21")" "the link stays on the default lineage"
    kill "$o" 2>/dev/null
}
run_test "init --account on a fresh machine refuses (exit 6) when the bootstrap makes no profile" test_init_account_refuses_missing_profile_on_a_fresh_machine

test_pin_refuses_registry_disagreement() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local o; o=$(_owner)
    _st "$h" bash "$SCRIPT" init s10 --owner "$o" >/dev/null
    # cswap's registry says slot 1 is active, the mirror's login says max (slot 2): two canonical sources disagree
    python3 - "$h/.local/share/claude-swap/sequence.json" <<'EOF'
import json,sys; f=sys.argv[1]; d=json.load(open(f)); d["activeAccountNumber"]=1; json.dump(d,open(f,"w"))
EOF
    local out rc; out=$(_st "$h" env AFLEET_ACCOUNT_STORE="$h/$STORES/sess-s10" bash "$SCRIPT" pin ultra 2>&1); rc=$?
    assert_eq "4" "$rc"; assert_contains "$out" "disagree"
    assert_eq "$h/$MIR" "$(readlink "$h/$STORES/sess-s10")"
    kill "$o" 2>/dev/null
}
run_test "pin stops (exit 4) when the mirror login and cswap's registry disagree about the default" test_pin_refuses_registry_disagreement

test_unpin_all() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local a b c; a=$(_owner); b=$(_owner); c=$(_owner)
    _st "$h" bash "$SCRIPT" init u1 --owner "$a" --account ultra >/dev/null 2>&1
    _st "$h" bash "$SCRIPT" init u2 --owner "$b" --account ultra >/dev/null 2>&1
    _st "$h" bash "$SCRIPT" init u3 --owner "$c" >/dev/null
    local out; out=$(_st "$h" bash "$SCRIPT" unpin-all ultra 2>&1)
    assert_eq "$h/$MIR" "$(readlink "$h/$STORES/sess-u1")"; assert_eq "$h/$MIR" "$(readlink "$h/$STORES/sess-u2")"
    assert_eq "$h/$MIR" "$(readlink "$h/$STORES/sess-u3")"
    assert_file_not_exists "$h/$ULTRA/sessions/$a.json"; assert_file_not_exists "$h/$ULTRA/sessions/$b.json"
    assert_contains "$out" "moved 2 session(s) off ultra"
    [ -e "$h/$ULTRA/.oauth_refresh.lock" ] && { echo "lock left behind"; return 1; }
    local ids; ids=$(_st "$h" bash "$SCRIPT" init u4 --owner "$a" --account ultra >/dev/null 2>&1; _st "$h" bash "$SCRIPT" unpin-all ultra --ids 2>/dev/null)
    assert_eq "u4" "$ids" "--ids prints the moved session ids (for repin on a failed switch)"
    kill "$a" "$b" "$c" 2>/dev/null
}
run_test "unpin-all <acct>: every session pinned to it joins the default lineage, leases dropped" test_unpin_all

test_repin_and_pinned() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local a b; a=$(_owner); b=$(_owner)
    _st "$h" bash "$SCRIPT" init q1 --owner "$a" --account ultra >/dev/null 2>&1
    _st "$h" bash "$SCRIPT" init q2 --owner "$b" >/dev/null
    assert_eq "q1 ultra" "$(_st "$h" bash "$SCRIPT" pinned)" "pinned lists '<id> <alias>' for sessions off the default lineage"
    _st "$h" bash "$SCRIPT" unpin-all ultra >/dev/null 2>&1
    assert_eq "" "$(_st "$h" bash "$SCRIPT" pinned)"
    local rc; _st "$h" bash "$SCRIPT" repin ultra q1 >/dev/null 2>&1; rc=$?
    assert_eq "0" "$rc"; assert_eq "$h/$ULTRA" "$(readlink "$h/$STORES/sess-q1")" "repin puts the named sessions back on the profile"
    assert_file_exists "$h/$ULTRA/sessions/$a.json" "lease restored"
    assert_eq "$h/$MIR" "$(readlink "$h/$STORES/sess-q2")" "unnamed sessions untouched"
    kill "$a" "$b" 2>/dev/null
}
run_test "pinned lists pinned sessions; repin <acct> <ids> restores them after a failed switch" test_repin_and_pinned

test_pinned_long() {
    # `swap` (any terminal) shows which project each hot-swapped session belongs to: the owner (af shell) cwd.
    local h="$TEST_TMPDIR/hl"; _fx "$h"; local p="$TEST_TMPDIR/projL"; mkdir -p "$p"
    local a; a=$(cd "$p" && _owner)
    _st "$h" bash "$SCRIPT" init l1 --owner "$a" --account ultra >/dev/null 2>&1
    assert_eq "l1 ultra $p" "$(_st "$h" bash "$SCRIPT" pinned --long)" "pinned --long adds the owner's working directory"
    assert_eq "l1 ultra" "$(_st "$h" bash "$SCRIPT" pinned)" "plain pinned output is unchanged"
    kill "$a" 2>/dev/null
}
run_test "pinned --long adds each session's project directory" test_pinned_long

test_unpin_all_refuses_on_registry_disagreement() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local a; a=$(_owner)
    _st "$h" bash "$SCRIPT" init d1 --owner "$a" --account ultra >/dev/null 2>&1
    echo '{"oauthAccount":{"emailAddress":"ultra@example.com","organizationUuid":"org-ultra"}}' > "$h/$MIR/.claude.json"  # identity drifted (S8)
    local rc; _st "$h" bash "$SCRIPT" unpin-all max >/dev/null 2>&1; rc=$?
    assert_eq "4" "$rc" "a drifted mirror identity stops every default-switch path (exit 4)"
    assert_eq "$h/$ULTRA" "$(readlink "$h/$STORES/sess-d1")"
    kill "$a" 2>/dev/null
}
run_test "unpin-all stops (exit 4) when the mirror identity and cswap's registry disagree" test_unpin_all_refuses_on_registry_disagreement

test_unpin_all_default_noop() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local a; a=$(_owner)
    _st "$h" bash "$SCRIPT" init v1 --owner "$a" --account ultra >/dev/null 2>&1
    local rc; _st "$h" bash "$SCRIPT" unpin-all max >/dev/null 2>&1; rc=$?
    assert_eq "0" "$rc"; assert_eq "$h/$ULTRA" "$(readlink "$h/$STORES/sess-v1")" "pinned-to-ultra sessions untouched by unpin-all max"
    kill "$a" 2>/dev/null
}
run_test "unpin-all <current default> is a no-op and leaves other pins alone" test_unpin_all_default_noop

test_prune_dead_sessions() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local live dead; live=$(_owner); dead=$(_owner)
    _st "$h" bash "$SCRIPT" init p1 --owner "$live" --account ultra >/dev/null 2>&1
    _st "$h" bash "$SCRIPT" init p2 --owner "$dead" --account ultra >/dev/null 2>&1
    kill "$dead"; wait "$dead" 2>/dev/null
    ln -s "$h/$MIR" "$h/$STORES/sess-orphan"   # link without a sidecar
    _st "$h" bash "$SCRIPT" prune >/dev/null 2>&1
    [ -L "$h/$STORES/sess-p1" ] || { echo "live session pruned"; return 1; }
    assert_file_exists "$h/$ULTRA/sessions/$live.json" "live lease kept"
    [ -L "$h/$STORES/sess-p2" ] && { echo "dead session link kept"; return 1; }
    assert_file_not_exists "$h/$STORES/sess-p2.json"; assert_file_not_exists "$h/$ULTRA/sessions/$dead.json"
    [ -L "$h/$STORES/sess-orphan" ] && { echo "orphan link kept"; return 1; }
    kill "$live" 2>/dev/null
}
run_test "prune: dead owner → link, sidecar and lease removed; live session and orphan handling" test_prune_dead_sessions

test_prune_never_touches_cc_records() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; mkdir -p "$h/$ULTRA/sessions"
    echo '{"pid": 1, "procStart": "0", "sessionId": "x"}' > "$h/$ULTRA/sessions/1.json"   # a record CC wrote, not ours
    _st "$h" bash "$SCRIPT" prune >/dev/null 2>&1
    assert_file_exists "$h/$ULTRA/sessions/1.json" "records without fleetLease belong to Claude Code / cswap"
}
run_test "prune leaves Claude Code's own session records alone" test_prune_never_touches_cc_records

# B2: a release while the owner (af shell) is alive and the caller is not that owner would delete the link
# under a running Claude Code (ENOENT → logout; CC's mkdir(_S()) then recreates it as a stray real dir).
# af's post_session_cleanup IS the owner (parent of the call) and runs after CC exited.
test_release_refuses_under_live_owner() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local a; a=$(_owner)
    _st "$h" bash "$SCRIPT" init r1 --owner "$a" --account ultra >/dev/null 2>&1
    local out rc; out=$(_st "$h" bash "$SCRIPT" release r1 2>&1); rc=$?
    assert_eq "8" "$rc" "owner alive, caller is not the owner → exit 8"
    [ -L "$h/$STORES/sess-r1" ] || { echo "link removed under a live owner"; return 1; }
    assert_file_exists "$h/$ULTRA/sessions/$a.json" "lease kept"
    assert_contains "$out" "still running"
    _st "$h" bash "$SCRIPT" release r1 --force >/dev/null 2>&1
    [ -L "$h/$STORES/sess-r1" ] && { echo "--force did not release"; return 1; }
    assert_file_not_exists "$h/$STORES/sess-r1.json"; assert_file_not_exists "$h/$ULTRA/sessions/$a.json"
    kill "$a" 2>/dev/null
}
run_test "release refuses while the owner lives (exit 8) unless --force; dead owner / --force → link, sidecar, lease gone" test_release_refuses_under_live_owner

test_release_after_owner_exit() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local a; a=$(_owner)
    _st "$h" bash "$SCRIPT" init r2 --owner "$a" --account ultra >/dev/null 2>&1
    kill "$a"; wait "$a" 2>/dev/null
    local rc; _st "$h" bash "$SCRIPT" release r2 >/dev/null 2>&1; rc=$?
    assert_eq "0" "$rc"; [ -L "$h/$STORES/sess-r2" ] && { echo "link kept"; return 1; }
    assert_file_not_exists "$h/$ULTRA/sessions/$a.json"
}
run_test "release <id> after the owner exited: link, sidecar and lease gone" test_release_after_owner_exit

test_status_warns_on_identity_drift() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local a; a=$(_owner)
    _st "$h" bash "$SCRIPT" init i1 --owner "$a" >/dev/null
    echo '{"oauthAccount":{"emailAddress":"ultra@example.com","organizationUuid":"org-ultra"}}' > "$h/$MIR/.claude.json"
    local out; out=$(_st "$h" env AFLEET_ACCOUNT_STORE="$h/$STORES/sess-i1" bash "$SCRIPT" status 2>&1)
    assert_contains "$out" "WARNING"; assert_contains "$out" "disagree"
    kill "$a" 2>/dev/null
}
run_test "status warns loudly when the mirror identity file and cswap's registry disagree (S8 detection)" test_status_warns_on_identity_drift

test_status() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local a; a=$(_owner)
    _st "$h" bash "$SCRIPT" init t1 --owner "$a" >/dev/null
    assert_contains "$(_st "$h" env AFLEET_ACCOUNT_STORE="$h/$STORES/sess-t1" bash "$SCRIPT" status)" "max"
    _st "$h" env AFLEET_ACCOUNT_STORE="$h/$STORES/sess-t1" bash "$SCRIPT" pin ultra >/dev/null 2>&1
    local out; out=$(_st "$h" env AFLEET_ACCOUNT_STORE="$h/$STORES/sess-t1" bash "$SCRIPT" status)
    assert_contains "$out" "ultra"; assert_contains "$out" "pinned"
    assert_contains "$(_st "$h" bash "$SCRIPT" status)" "default"
    kill "$a" 2>/dev/null
}
run_test "status names this session's account (default / pinned / plain session)" test_status

test_same_mtime_nudge() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local a; a=$(_owner)
    _st "$h" bash "$SCRIPT" init n1 --owner "$a" >/dev/null
    touch -d '2026-01-01 00:00:00.000000000' "$h/$MIR/.credentials.json" "$h/$ULTRA/.credentials.json"
    _st "$h" env AFLEET_ACCOUNT_STORE="$h/$STORES/sess-n1" bash "$SCRIPT" pin ultra >/dev/null 2>&1
    assert_neq "$(stat -c %.9Y "$h/$MIR/.credentials.json")" "$(stat -c %.9Y "$h/$ULTRA/.credentials.json")" \
        "CC detects a store change by mtimeMs alone — identical mtimes must be nudged apart"
    kill "$a" 2>/dev/null
}
run_test "pin nudges the new store's mtime when it equals the old one's (CC compares mtimeMs only)" test_same_mtime_nudge

test_cswap_env_clean() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local a; a=$(_owner); rm -rf "$h/$ULTRA"
    _st "$h" bash "$SCRIPT" init e1 --owner "$a" >/dev/null
    CSWAP_STUB_BOOTSTRAP=1 _st "$h" env AFLEET_ACCOUNT_STORE="$h/$STORES/sess-e1" CLAUDE_SECURESTORAGE_CONFIG_DIR="$h/$STORES/sess-e1" \
        bash "$SCRIPT" pin ultra >/dev/null 2>&1
    assert_file_contains "$h/cswap.calls" "SEC=unset" "cswap must never inherit the session's store (store-unmirrored refusals, wrong probe reads)"
    kill "$a" 2>/dev/null
}
run_test "cswap is invoked without CLAUDE_SECURESTORAGE_CONFIG_DIR" test_cswap_env_clean

# 2026-11-11 (CFG-946): a session started with `swap ultra` (cswap session mode: CLAUDE_CONFIG_DIR = ultra's
# PROFILE dir, the lineage itself) lost its login 5 min after `swap global ultra` copied the same refresh generation
# into the mirror. unpin-all folds hot-swap PINS only; a session-mode claude has no store link to fold. `holders`
# (cc-account-holders.py) names such processes from a proc root (CC_STORE_PROC — a fixture here, never the live
# /proc, except the smoke test below): by EXECUTABLE (the claude binary, never a command-line pattern) + environ, AND
# by Claude Code's own <profile>/sessions/<pid>.json records (catches a node/cli.js claude); a process whose
# CLAUDE_SECURESTORAGE_CONFIG_DIR is a live fleet store link (`af --account X --hotswap`) is NOT a holder — unpin-all
# folds that link onto the mirror, so it survives the switch; an unreadable environ is reported, never skipped silently.
_proc() {  # root pid exe ccd cwd [extra-environ-entry] [start-ticks] — one fake /proc entry (NULs written by printf, never held in a var)
    mkdir -p "$1/$2"; ln -s "$3" "$1/$2/exe"; ln -s "$5" "$1/$2/cwd"
    { printf 'HOME=/h\0CLAUDE_CONFIG_DIR=%s\0' "$4"; [ -z "${6:-}" ] || printf '%s\0' "$6"; printf 'TERM=x\0'; } > "$1/$2/environ"
    printf '%s (claude) S 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 0 0 0 0 %s 0 0\n' "$2" "${7:-4242}" > "$1/$2/stat"
}
_rec() {  # profile pid ticks cwd [extra-json] — a Claude Code session record as CC writes it (procStart = stat field 22)
    mkdir -p "$1/sessions"; printf '{"pid": %s, "procStart": "%s", "cwd": "%s", "kind": "interactive", "entrypoint": "cli"%s}\n' "$2" "$3" "$4" "${5:-}" > "$1/sessions/$2.json"
}
_fx_proc() {  # $1 home → fake proc root at $1/proc (prints nothing)
    local h="$1" P="$1/proc" CC="$1/.cc-mirror/mclaude/npm/node_modules/@anthropic-ai/claude-code/bin/claude.exe" MAXP="$1/.local/share/claude-swap/sessions/2-max_example.com"
    _proc "$P" 101 "$CC" "$h/$ULTRA" "/home/x/alpha"           # session-mode claude on ultra → a holder
    _proc "$P" 102 /usr/bin/bash "$h/$ULTRA" /home/x/alpha       # a shell carrying the dir (Bash tool, hook, the switch itself): not a claude
    _proc "$P" 103 "$CC" "$h/$MIR" /home/x/cfg                      # a default-lineage session
    _proc "$P" 104 "$h/.cc-mirror/mclaude/native/claude" "$MAXP" "/home/x/my life"   # native binary, other account, cwd with a space
    _proc "$P" 105 "$CC (deleted)" "$h/$ULTRA/" /home/x/beta        # binary replaced by a CC update, trailing slash → still a holder
    _proc "$P" 106 "$CC" "$h/$ULTRA" /home/x/other; chmod 000 "$P/106/environ"   # another user's process: unreadable → REPORTED
    mkdir -p "$P/107" "$P/self"; printf 'CLAUDE_CONFIG_DIR=%s\0' "$h/$ULTRA" > "$P/107/environ"   # no exe (zombie, kernel thread)
    _proc "$P" 108 "$CC" "$h/$ULTRA" /home/x/social "CLAUDE_SECURESTORAGE_CONFIG_DIR=$h/$STORES/sess-hs"   # af --account ultra --hotswap
    mkdir -p "$h/$STORES"; ln -s "$h/$ULTRA" "$h/$STORES/sess-hs"
    _proc "$P" 109 /usr/bin/node "$h/$ULTRA" /home/x/muse "" 777;  _rec "$h/$ULTRA" 109 777 /home/x/muse   # cli.js-era claude: only CC's record tells
    _rec "$h/$ULTRA" 110 5 /home/x/dead                              # record of an exited pid: no /proc entry
    _proc "$P" 111 /usr/bin/node "$h/$ULTRA" /home/x/reused "" 9;   _rec "$h/$ULTRA" 111 8 /home/x/reused  # pid reused: procStart differs
    _proc "$P" 112 /usr/bin/bash "$h/$ULTRA" /home/x/lease "" 33;    _rec "$h/$ULTRA" 112 33 /home/x/lease ', "fleetLease": "s9"'  # our lease, not CC's
}
test_holders() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; _fx_proc "$h"; local P="$h/proc" out err rc
    out=$(_st "$h" env CC_STORE_PROC="$P" bash "$SCRIPT" holders ultra 2>"$h/err"); rc=$?; err=$(cat "$h/err")
    assert_eq "0" "$rc" "holders is a report, not a refusal: $out $err"
    assert_eq "101 1 /home/x/alpha
105 1 /home/x/beta
109 1 /home/x/muse" "$out" "exe-matched claudes + CC's live record, on ultra's profile dir only: pid slot cwd"
    assert_contains "$err" "106" "an unreadable environ is reported, not skipped silently"; assert_contains "$err" "unreadable"
    assert_contains "$err" "CC_STORE_PROC" "a substitute proc root is announced (never silently in production)"
    out=$(_st "$h" env CC_STORE_PROC="$P" bash "$SCRIPT" holders max 2>/dev/null); rc=$?
    assert_eq "0" "$rc"; assert_eq "104 2 /home/x/my life" "$out" "max's holder (native binary), cwd with a space intact"
    out=$(_st "$h" env CC_STORE_PROC="$P" bash "$SCRIPT" holders --any 2>/dev/null); rc=$?
    assert_eq "0" "$rc"; assert_eq "101 1 /home/x/alpha
104 2 /home/x/my life
105 1 /home/x/beta
109 1 /home/x/muse" "$out" "--any: every claude on any cswap profile dir (a rotation may land on either account)"
    rm "$h/$STORES/sess-hs"
    out=$(_st "$h" env CC_STORE_PROC="$P" bash "$SCRIPT" holders ultra 2>/dev/null)
    assert_contains "$out" "108 1 /home/x/social" "once its store link is gone (released), the hot-swap session IS a holder"
    _st "$h" env CC_STORE_PROC="$P" bash "$SCRIPT" holders nobody >/dev/null 2>&1; rc=$?; assert_eq "2" "$rc" "unknown account → exit 2"
    rm "$h/.local/share/claude-swap/sequence.json"
    out=$(_st "$h" env CC_STORE_PROC="$P" bash "$SCRIPT" holders ultra 2>/dev/null); rc=$?
    assert_eq "0 " "$rc $out" "no cswap registry: nothing can be held"
}
run_test "holders <acct>|--any: claudes by exe+environ and by CC's own session records on a profile dir; hot-swap stores, leases, dead pids excluded" test_holders

test_holders_real_proc() {
    # The only test that reads the live /proc: a real process whose executable is named `claude`, started with the
    # fixture profile dir as CLAUDE_CONFIG_DIR, must be found — and nothing else on this box points at that dir.
    local h="$TEST_TMPDIR/h"; _fx "$h"; cp /bin/sleep "$h/claude"; mkdir -p "$h/proj dir"
    (cd "$h/proj dir" && CLAUDE_CONFIG_DIR="$h/$ULTRA" exec "$h/claude" 600) >/dev/null 2>&1 </dev/null &
    local p=$!; echo "$p" >> "$OWNERS_FILE"
    local out; out=$(_st "$h" bash "$SCRIPT" holders ultra 2>/dev/null)
    assert_eq "$p 1 $h/proj dir" "$out" "found in the live /proc by executable + environ (no CC_STORE_PROC)"
    kill "$p" 2>/dev/null; sleep 0.3
    if kill -0 "$p" 2>/dev/null; then echo "test process $p still alive after kill"; return 1; fi
    echo "  test pid $p killed, verified with kill -0"
}
run_test "holders: real-/proc smoke test — a process named claude on the fixture profile dir is found, then killed by pid" test_holders_real_proc

# Night supervisor (2026-11-12): `pin-pid <pid> <acct>` hot-swaps ANOTHER session, named by its Claude Code pid. The
# target's own environ names its store (both variables, equal, a live $STATE link with a sidecar); the sidecar's owner
# must be the target or one of its ancestors (af's shell), else the environment is stale or borrowed. Real /proc:
# _target starts a bash in af's place whose child is a binary named `claude` carrying the given environment.
_target() {  # home dir [VAR=val]... → "<owner-pid> <claude-pid>"
    local h="$1" d="$2" o c i; shift 2; cp /bin/sleep "$h/claude"; rm -f "$h/claude.pid"
    (cd "$d" && exec bash -c 'env -u AFLEET_ACCOUNT_STORE -u CLAUDE_SECURESTORAGE_CONFIG_DIR "${@:2}" "$1" 600 & echo $! > "$1.pid"; wait' _ "$h/claude" "$@") >/dev/null 2>&1 </dev/null &
    o=$!; echo "$o" >> "$OWNERS_FILE"
    for i in $(seq 1 50); do [ -s "$h/claude.pid" ] && break; sleep 0.1; done
    c=$(cat "$h/claude.pid"); echo "$c" >> "$OWNERS_FILE"; echo "$o $c"
}
test_pin_pid_moves_target() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local p="$TEST_TMPDIR/alpha"; mkdir -p "$p"; local me; me=$(_owner)
    local L="$h/$STORES/sess-pp1" oc; oc=$(_target "$h" "$p" AFLEET_ACCOUNT_STORE="$L" CLAUDE_SECURESTORAGE_CONFIG_DIR="$L")
    local o=${oc% *} c=${oc#* }
    _st "$h" bash "$SCRIPT" init pp1 --owner "$o" >/dev/null; _st "$h" bash "$SCRIPT" init pp0 --owner "$me" >/dev/null
    local out rc; out=$(_st "$h" env AFLEET_ACCOUNT_STORE="$h/$STORES/sess-pp0" bash "$SCRIPT" pin-pid "$c" ultra 2>&1); rc=$?
    assert_eq "0" "$rc" "pin-pid succeeds: $out"
    assert_eq "$h/$ULTRA" "$(readlink "$L")" "the TARGET's store link moved to ultra's profile"
    assert_file_exists "$h/$ULTRA/sessions/$o.json" "lease under the target's owner (the af shell above it)"
    assert_eq "$h/$MIR" "$(readlink "$h/$STORES/sess-pp0")" "the caller's own store is untouched"
    assert_contains "$out" "session $c (alpha) is on ultra" "messages name the other session"
    assert_not_contains "$out" "this session"
    out=$(_st "$h" bash "$SCRIPT" pin-pid "$c" ultra 2>&1)
    assert_contains "$out" "session $c (alpha) is already on ultra"
    kill "$c" "$o" "$me" 2>/dev/null
}
run_test "pin-pid <pid> <acct>: moves the target session's store (lock-safe pin_link), names it, leaves the caller alone" test_pin_pid_moves_target
test_pin_pid_refuses_without_store() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local p="$TEST_TMPDIR/alpha"; mkdir -p "$p"
    local oc; oc=$(_target "$h" "$p"); local o=${oc% *} c=${oc#* }
    local out rc; out=$(_st "$h" bash "$SCRIPT" pin-pid "$c" ultra 2>&1); rc=$?
    assert_eq "3" "$rc" "no store in the target's environ → exit 3"
    assert_contains "$out" "swap: session $c (alpha) is not hot-swappable (not started by af --hotswap) — restart it onto ultra: remote-session.sh alpha relaunch --account ultra [--caretaker <pid>] (care shift or the user's explicit order only)"
    kill "$c" "$o" 2>/dev/null
}
run_test "pin-pid refuses (exit 3) a session not started by af --hotswap and names the relaunch command" test_pin_pid_refuses_without_store
test_pin_pid_refuses_mismatched_env() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local p="$TEST_TMPDIR/alpha"; mkdir -p "$p"; local L="$h/$STORES/sess-pm" rc oc
    oc=$(_target "$h" "$p" AFLEET_ACCOUNT_STORE="$L" CLAUDE_SECURESTORAGE_CONFIG_DIR="$h/$MIR"); local o=${oc% *} c=${oc#* }
    _st "$h" bash "$SCRIPT" init pm --owner "$o" >/dev/null
    _st "$h" bash "$SCRIPT" pin-pid "$c" ultra >/dev/null 2>&1; rc=$?
    assert_eq "3" "$rc" "the store link never reached Claude Code (variables differ) → exit 3"
    assert_eq "$h/$MIR" "$(readlink "$L")" "link unchanged"; kill "$c" "$o" 2>/dev/null
    oc=$(_target "$h" "$p" AFLEET_ACCOUNT_STORE="$L"); o=${oc% *} c=${oc#* }
    _st "$h" bash "$SCRIPT" pin-pid "$c" ultra >/dev/null 2>&1; rc=$?
    assert_eq "3" "$rc" "AFLEET_ACCOUNT_STORE without CLAUDE_SECURESTORAGE_CONFIG_DIR → exit 3"; kill "$c" "$o" 2>/dev/null
    ln -s "$h/$MIR" "$TEST_TMPDIR/elsewhere"
    oc=$(_target "$h" "$p" AFLEET_ACCOUNT_STORE="$TEST_TMPDIR/elsewhere" CLAUDE_SECURESTORAGE_CONFIG_DIR="$TEST_TMPDIR/elsewhere"); o=${oc% *} c=${oc#* }
    _st "$h" bash "$SCRIPT" pin-pid "$c" ultra >/dev/null 2>&1; rc=$?
    assert_eq "3" "$rc" "a link outside the fleet store dir → exit 3"
    assert_eq "$h/$MIR" "$(readlink "$TEST_TMPDIR/elsewhere")" "foreign link unchanged"
    kill "$c" "$o" 2>/dev/null
}
run_test "pin-pid refuses (exit 3) mismatched store variables or a link outside the store dir" test_pin_pid_refuses_mismatched_env
test_pin_pid_refuses_unrelated_owner() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local p="$TEST_TMPDIR/alpha"; mkdir -p "$p"; local L="$h/$STORES/sess-pu" stranger
    local oc; oc=$(_target "$h" "$p" AFLEET_ACCOUNT_STORE="$L" CLAUDE_SECURESTORAGE_CONFIG_DIR="$L"); local o=${oc% *} c=${oc#* }
    stranger=$(_owner); _st "$h" bash "$SCRIPT" init pu --owner "$stranger" >/dev/null
    local out rc; out=$(_st "$h" bash "$SCRIPT" pin-pid "$c" ultra 2>&1); rc=$?
    assert_eq "5" "$rc" "the store's owner is neither the target nor its ancestor → stale/borrowed env, exit 5"
    assert_eq "$h/$MIR" "$(readlink "$L")" "link unchanged"
    assert_file_not_exists "$h/$ULTRA/sessions/$stranger.json" "no lease written"
    assert_contains "$out" "ancestor"
    kill "$c" "$o" "$stranger" 2>/dev/null
}
run_test "pin-pid refuses (exit 5) when the store's recorded owner is unrelated to the target pid" test_pin_pid_refuses_unrelated_owner
test_pin_pid_refuses_dead_or_foreign_pid() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local p="$TEST_TMPDIR/alpha"; mkdir -p "$p"; local L="$h/$STORES/sess-pd" rc s
    local oc; oc=$(_target "$h" "$p" AFLEET_ACCOUNT_STORE="$L" CLAUDE_SECURESTORAGE_CONFIG_DIR="$L"); local o=${oc% *} c=${oc#* }
    _st "$h" bash "$SCRIPT" init pd --owner "$o" >/dev/null
    kill "$c"; local i; for i in $(seq 1 30); do kill -0 "$c" 2>/dev/null || break; sleep 0.1; done
    local out; out=$(_st "$h" bash "$SCRIPT" pin-pid "$c" ultra 2>&1); rc=$?
    assert_eq "2" "$rc" "a dead pid → exit 2"; assert_contains "$out" "pid $c is not a live Claude Code session"
    s=$(_owner); out=$(_st "$h" bash "$SCRIPT" pin-pid "$s" ultra 2>&1); rc=$?
    assert_eq "2" "$rc" "a live process that is not claude → exit 2"; assert_contains "$out" "pid $s is not a live Claude Code session"
    _st "$h" bash "$SCRIPT" pin-pid alpha ultra >/dev/null 2>&1; rc=$?; assert_eq "2" "$rc" "a non-numeric pid → exit 2"
    assert_eq "$h/$MIR" "$(readlink "$L")" "link unchanged"
    kill "$o" "$s" 2>/dev/null
}
run_test "pin-pid refuses (exit 2) a dead pid, a non-claude process and a non-numeric pid" test_pin_pid_refuses_dead_or_foreign_pid

# CFG-1174 S1: a template machine without claude-swap has no registry (sequence.json). `af --hotswap` must still get
# its per-session store — link → the mirror, the only lineage there is — and `status` must read as a plain default.
test_init_and_status_without_cswap_registry() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; rm "$h/.local/share/claude-swap/sequence.json"; local o; o=$(_owner)
    local out rc; out=$(_st "$h" bash "$SCRIPT" init n0 --owner "$o" 2>&1); rc=$?
    assert_eq "0" "$rc" "init without a cswap registry: $out"
    assert_eq "$h/$STORES/sess-n0" "$out" "prints the store link"
    assert_eq "$h/$MIR" "$(readlink "$h/$STORES/sess-n0")" "link → the mirror"
    out=$(_st "$h" env AFLEET_ACCOUNT_STORE="$h/$STORES/sess-n0" bash "$SCRIPT" status 2>&1); rc=$?
    assert_eq "0" "$rc"; assert_contains "$out" "default lineage"; assert_not_contains "$out" "WARNING" "no drift warning without a registry"
    assert_file_not_exists "$h/cswap.calls" "cswap is never called"
    kill "$o" 2>/dev/null
}
run_test "no claude-swap registry: init links the mirror (exit 0), status says default lineage, cswap untouched" test_init_and_status_without_cswap_registry

# CFG-1174 D17: native Windows is unmeasured (/proc, symlink stores) — refuse before the state dir exists.
test_native_windows_refused() {
    local h="$TEST_TMPDIR/h"; _fx "$h"; local out rc
    out=$(PLATFORM=windows _st "$h" bash "$SCRIPT" status 2>&1); rc=$?
    assert_eq "2" "$rc"; assert_contains "$out" "Linux/WSL only"
    [ -e "$h/.local/state/cswap-fleet" ] && { echo "state dir created on native Windows"; return 1; }
    echo "  measured: rc=$rc, no state dir"
}
run_test "native Windows (PLATFORM=windows) → exit 2 'Linux/WSL only', nothing touched" test_native_windows_refused

test_function_size_and_script_size() {
    local n; n=$(wc -l < "$SCRIPT")
    [ "$n" -le 400 ] || { echo "script is $n lines (warn at 400)"; return 1; }
    echo "  cc-account-store.sh: $n lines"
    local bad; bad=$(awk '/^[a-z_]+\(\) *\{/{name=$1; start=NR} /^\}/{ if (name!="" && NR-start>51) print name" "NR-start; name=""}' "$SCRIPT")
    assert_eq "" "$bad" "functions over 50 lines: $bad"
}
run_test "scaling thresholds: script ≤ 400 lines, functions ≤ 50 lines" test_function_size_and_script_size

suite_summary
