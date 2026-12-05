#!/usr/bin/env bash
# Tests for setup/scripts/cswap-poll.sh — the cswap-auto.timer job: status for the statusline,
# switch PROPOSALS only (the user confirms with `cswap confirm`), one notification per proposal.
source "$(dirname "$0")/test-helpers.sh"

suite_header "cswap-poll.sh"

SCRIPT="$REPO_ROOT/setup/scripts/cswap-poll.sh"

# Stub cswap + afd in $1/bin. STUB_AUTO = lines the stub prints for `auto`.
_setup() {
    local h="$1"; mkdir -p "$h/bin"
    cat > "$h/bin/cswap" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$HOME/cswap.calls"
case "$1" in
    list) echo '{"schemaVersion":1,"activeAccountNumber":1,"accounts":[{"number":1,"alias":"ultra","active":true,"usage":{"sevenDay":{"pct":96.0}}}]}' ;;
    auto) printf '%s\n' "${STUB_AUTO:-}" ;;
esac
STUB
    printf '#!/usr/bin/env bash\necho "$*" >> "$HOME/afd.calls"\n' > "$h/bin/afd"
    chmod +x "$h/bin/cswap" "$h/bin/afd"
}
_poll() { local h="$1"; HOME="$h" CSWAP_BIN="$h/bin/cswap" AFD_BIN="$h/bin/afd" XDG_STATE_HOME="$h/state" bash "$SCRIPT"; }
PROPOSAL='{"event":"switch","dryRun":true,"trigger":"proactive","to":{"number":2,"email":"m@example.com"},"ts":"t"}'

test_writes_status_no_proposal() {
    local h="$TEST_TMPDIR/p1"; _setup "$h"
    STUB_AUTO='{"event":"no-switch"}' _poll "$h"
    assert_file_contains "$h/state/cswap-fleet/status.json" '"alias":"ultra"'
    assert_file_not_exists "$h/state/cswap-fleet/pending.json"
    assert_file_not_exists "$h/afd.calls"
}
run_test "no proposal: status.json written, no pending, no notification" test_writes_status_no_proposal

test_proposal_written_and_notified() {
    local h="$TEST_TMPDIR/p2"; _setup "$h"
    STUB_AUTO="$PROPOSAL" _poll "$h"
    assert_file_contains "$h/state/cswap-fleet/pending.json" '"number": 2'
    assert_file_contains "$h/afd.calls" "cswap confirm"
}
run_test "proposal: pending.json + one Telegram notification naming cswap confirm" test_proposal_written_and_notified

test_proposal_notified_once() {
    local h="$TEST_TMPDIR/p3"; _setup "$h"
    STUB_AUTO="$PROPOSAL" _poll "$h"; STUB_AUTO="$PROPOSAL" _poll "$h"
    assert_grep_count "$h/afd.calls" "notify" 1
}
run_test "same proposal on the next poll is not re-notified" test_proposal_notified_once

test_proposal_cleared() {
    local h="$TEST_TMPDIR/p4"; _setup "$h"
    STUB_AUTO="$PROPOSAL" _poll "$h"; STUB_AUTO='{"event":"no-switch"}' _poll "$h"
    assert_file_not_exists "$h/state/cswap-fleet/pending.json"
}
run_test "proposal disappears when cswap no longer proposes it" test_proposal_cleared

test_never_switches() {
    local h="$TEST_TMPDIR/p5"; _setup "$h"
    STUB_AUTO="$PROPOSAL" _poll "$h"
    local bad; bad=$(grep -E '^switch|^auto' "$h/cswap.calls" | grep -v -- '--dry-run' || true)
    assert_eq "" "$bad" "every auto call must carry --dry-run and no switch may run"
}
run_test "poll never switches (auto always --dry-run, no switch call)" test_never_switches

# CFG-1174 S1: the template ships no AFD CLI — a proposal is still recorded and printed (journal), nothing notified.
test_proposal_without_afd() {
    local h="$TEST_TMPDIR/p6"; _setup "$h"; rm "$h/bin/afd"
    local out rc; out=$(STUB_AUTO="$PROPOSAL" _poll "$h"); rc=$?
    assert_eq "0" "$rc" "no afd CLI → still exit 0"
    assert_file_contains "$h/state/cswap-fleet/pending.json" '"number": 2' "the proposal is recorded for 'swap confirm'"
    assert_file_not_exists "$h/afd.calls" "nothing to notify with"
    assert_contains "$out" "cswap confirm" "the proposal line still goes to stdout (the timer's journal)"
}
run_test "proposal while afd is absent → pending.json written, line printed, no notify, exit 0" test_proposal_without_afd

# CFG-1174 D16: generic wording, and it says plainly that staying on the account may draw on paid extra usage.
test_proposal_wording() {
    local h="$TEST_TMPDIR/p7"; _setup "$h"
    local out; out=$(STUB_AUTO="$PROPOSAL" _poll "$h")
    assert_contains "$out" "keep using the active account"; assert_contains "$out" "paid"
    assert_not_contains "$out" "extra-usage credits" "the old owner-specific phrase is gone"
}
run_test "the proposal sentence is generic and names the paid extra-usage consequence (D16)" test_proposal_wording

# CFG-1301 (MG Q-Z8-PROPOSE "Z8: status only"): a second machine on the same accounts keeps its status.json fresh but
# never proposes — the proposal and its Telegram message come from one machine only.
test_status_only() {
    local h="$TEST_TMPDIR/p8"; _setup "$h"
    local out rc; out=$(HOME="$h" CSWAP_BIN="$h/bin/cswap" AFD_BIN="$h/bin/afd" XDG_STATE_HOME="$h/state" STUB_AUTO="$PROPOSAL" bash "$SCRIPT" --status-only); rc=$?
    assert_eq "0" "$rc" "$out"
    assert_file_contains "$h/state/cswap-fleet/status.json" '"alias":"ultra"' "status.json still written"
    assert_file_not_exists "$h/state/cswap-fleet/pending.json" "no proposal recorded"
    assert_file_not_exists "$h/afd.calls" "no notification"
    assert_not_contains "$(cat "$h/cswap.calls")" "auto" "cswap auto is not even asked"
    assert_eq "" "$out" "nothing printed"
}
run_test "--status-only: status.json written; no auto call, no pending.json, no notify (CFG-1301)" test_status_only

test_status_only_drops_stale_pending() {
    local h="$TEST_TMPDIR/p9"; _setup "$h"
    STUB_AUTO="$PROPOSAL" _poll "$h"
    HOME="$h" CSWAP_BIN="$h/bin/cswap" AFD_BIN="$h/bin/afd" XDG_STATE_HOME="$h/state" STUB_AUTO="$PROPOSAL" bash "$SCRIPT" --status-only >/dev/null
    assert_file_not_exists "$h/state/cswap-fleet/pending.json" "a proposal left from before the switch to status-only must not linger for 'swap confirm'"
}
run_test "--status-only removes a pending.json left from an earlier proposing run" test_status_only_drops_stale_pending

test_unknown_arg() {
    local h="$TEST_TMPDIR/p10"; _setup "$h"
    local rc; HOME="$h" CSWAP_BIN="$h/bin/cswap" AFD_BIN="$h/bin/afd" XDG_STATE_HOME="$h/state" bash "$SCRIPT" --frob >/dev/null 2>&1; rc=$?
    assert_eq "2" "$rc" "unknown argument → exit 2"
    assert_file_not_exists "$h/cswap.calls" "nothing run"
}
run_test "an unknown argument exits 2 before calling cswap" test_unknown_arg

suite_summary
