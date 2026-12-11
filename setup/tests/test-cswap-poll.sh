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

# ── 5-hour window notice (Q-1335-NOTICE) ───────────────────────────────────

# Stub with fiveHour data in status.json. STUB_5H_PCT, STUB_5H_RESETS_AT, STUB_5H_COUNTDOWN, STUB_5H_CLOCK
# control the fiveHour object; unset STUB_5H_PCT for no fiveHour.
_setup_5h() {
    local h="$1"; mkdir -p "$h/bin"
    cat > "$h/bin/cswap" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$HOME/cswap.calls"
case "$1" in
    list)
        pct="${STUB_5H_PCT:-}"
        if [ -n "$pct" ]; then
            resets="${STUB_5H_RESETS_AT:-2026-12-08T01:29:59+00:00}"
            countdown="${STUB_5H_COUNTDOWN:-51m}"
            clock="${STUB_5H_CLOCK:-01:29}"
            echo '{"schemaVersion":1,"activeAccountNumber":1,"accounts":[{"number":1,"alias":"ultra","active":true,"usage":{"sevenDay":{"pct":50.0},"fiveHour":{"pct":'"$pct"',"resetsAt":"'"$resets"'","countdown":"'"$countdown"'","clock":"'"$clock"'"}}}]}'
        elif [ "${STUB_5H_NULL:-}" = "1" ]; then
            echo '{"schemaVersion":1,"activeAccountNumber":1,"accounts":[{"number":1,"alias":"ultra","active":true,"usage":{"sevenDay":{"pct":50.0},"fiveHour":null}}]}'
        else
            echo '{"schemaVersion":1,"activeAccountNumber":1,"accounts":[{"number":1,"alias":"ultra","active":true,"usage":{"sevenDay":{"pct":50.0}}}]}'
        fi ;;
    auto) printf '%s\n' "${STUB_AUTO:-}" ;;
esac
STUB
    printf '#!/usr/bin/env bash\necho "$*" >> "$HOME/afd.calls"\n' > "$h/bin/afd"
    chmod +x "$h/bin/cswap" "$h/bin/afd"
}
_poll_5h() {
    local h="$1"; shift
    HOME="$h" CSWAP_BIN="$h/bin/cswap" AFD_BIN="$h/bin/afd" XDG_STATE_HOME="$h/state" \
        STUB_5H_PCT="${STUB_5H_PCT:-}" STUB_5H_RESETS_AT="${STUB_5H_RESETS_AT:-}" \
        STUB_5H_COUNTDOWN="${STUB_5H_COUNTDOWN:-}" STUB_5H_CLOCK="${STUB_5H_CLOCK:-}" \
        STUB_5H_NULL="${STUB_5H_NULL:-}" STUB_AUTO="${STUB_AUTO:-}" \
        CSWAP_5H_NOTICE_PCT="${CSWAP_5H_NOTICE_PCT:-}" \
        CSWAP_5H_NOW="${CSWAP_5H_NOW:-}" \
        TZ="${TZ:-UTC}" \
        bash "$SCRIPT" "$@"
}

test_5h_below_threshold() {
    local h="$TEST_TMPDIR/5h1"; _setup_5h "$h"
    local out; out=$(STUB_5H_PCT=80 _poll_5h "$h")
    assert_not_contains "$out" "5-hour" "below 90 % → no notice"
    assert_file_not_exists "$h/afd.calls"
}
run_test "5h: below threshold (80%) sends no notice" test_5h_below_threshold

test_5h_at_threshold() {
    local h="$TEST_TMPDIR/5h2"; _setup_5h "$h"
    local out; out=$(STUB_5H_PCT=91 STUB_5H_RESETS_AT="2026-12-08T01:29:59+00:00" TZ=UTC _poll_5h "$h")
    assert_contains "$out" "5-hour window at 91" "the pct appears"
    assert_contains "$out" "resumes at 01:29" "resetsAt in local time"
    assert_file_contains "$h/afd.calls" "--channel telegram"
}
run_test "5h: at threshold (91%) sends one Telegram notice with pct and resume time" test_5h_at_threshold

test_5h_not_resent_same_window() {
    local h="$TEST_TMPDIR/5h3"; _setup_5h "$h"
    STUB_5H_PCT=91 STUB_5H_RESETS_AT="2026-12-08T01:29:59+00:00" _poll_5h "$h" >/dev/null
    STUB_5H_PCT=95 STUB_5H_RESETS_AT="2026-12-08T01:29:59+00:00" _poll_5h "$h" >/dev/null
    assert_grep_count "$h/afd.calls" "notify" 1 "only one notification per window"
}
run_test "5h: second run in the same window does not resend" test_5h_not_resent_same_window

test_5h_new_window_resends() {
    local h="$TEST_TMPDIR/5h4"; _setup_5h "$h"
    STUB_5H_PCT=91 STUB_5H_RESETS_AT="2026-12-08T01:29:59+00:00" _poll_5h "$h" >/dev/null
    STUB_5H_PCT=92 STUB_5H_RESETS_AT="2026-12-08T06:29:59+00:00" _poll_5h "$h" >/dev/null
    assert_grep_count "$h/afd.calls" "notify" 2 "new resetsAt = new window = second notification"
}
run_test "5h: a new resetsAt triggers a new notification" test_5h_new_window_resends

# Regression: the user got the notice every minute while the 5h window ran full.
# cswap reports the SAME window's resetsAt with sub-second jitter across a minute boundary
# (measured: 14:59:59.81 / 15:00:00.29 / 14:59:59.40 on consecutive polls) — one window, one notice.
test_5h_jittered_resets_at_same_window() {
    local h="$TEST_TMPDIR/5h4j"; _setup_5h "$h"
    STUB_5H_PCT=91 STUB_5H_RESETS_AT="2026-12-11T14:59:59.812596+00:00" _poll_5h "$h" >/dev/null
    STUB_5H_PCT=93 STUB_5H_RESETS_AT="2026-12-11T15:00:00.297942+00:00" _poll_5h "$h" >/dev/null
    STUB_5H_PCT=96 STUB_5H_RESETS_AT="2026-12-11T14:59:59.401113+00:00" _poll_5h "$h" >/dev/null
    STUB_5H_PCT=99 STUB_5H_RESETS_AT="2026-12-11T15:00:00.917000+00:00" _poll_5h "$h" >/dev/null
    assert_grep_count "$h/afd.calls" "notify" 1 "four polls of one jittering window = one notification"
}
run_test "5h: a resetsAt jittering by a second is the same window (one notice)" test_5h_jittered_resets_at_same_window

test_5h_status_only_no_notice() {
    local h="$TEST_TMPDIR/5h5"; _setup_5h "$h"
    local out; out=$(STUB_5H_PCT=95 STUB_5H_RESETS_AT="2026-12-08T01:29:59+00:00" _poll_5h "$h" --status-only)
    assert_eq "" "$out" "nothing printed"
    assert_file_not_exists "$h/afd.calls" "no notification"
}
run_test "5h: --status-only sends no notice even above threshold" test_5h_status_only_no_notice

test_5h_missing_fivehour() {
    local h="$TEST_TMPDIR/5h6"; _setup_5h "$h"
    local out rc; out=$(_poll_5h "$h" 2>&1); rc=$?
    assert_eq "0" "$rc" "no error on missing fiveHour"
    assert_not_contains "$out" "5-hour"
}
run_test "5h: missing fiveHour field causes no error and no notice" test_5h_missing_fivehour

test_5h_null_fivehour() {
    local h="$TEST_TMPDIR/5h7"; _setup_5h "$h"
    local out rc; out=$(STUB_5H_NULL=1 _poll_5h "$h" 2>&1); rc=$?
    assert_eq "0" "$rc" "no error on null fiveHour"
    assert_not_contains "$out" "5-hour"
}
run_test "5h: null fiveHour field causes no error and no notice" test_5h_null_fivehour

test_5h_pace_estimate() {
    local h="$TEST_TMPDIR/5h8"; _setup_5h "$h"
    # First sighting at t=1000, pct=85 (below threshold, no notice but recorded)
    # Second sighting at t=1600, pct=91 (above threshold, sends notice)
    # pace = (91-85)/(1600-1000) = 6/600 = 0.01 pct/s
    # projected full = 1600 + (100-91)/0.01 = 1600 + 900 = 2500
    # epoch 2500 in UTC = 1970-01-01 00:41:40
    STUB_5H_PCT=85 STUB_5H_RESETS_AT="2026-12-08T01:29:59+00:00" CSWAP_5H_NOW=1000 TZ=UTC _poll_5h "$h" >/dev/null
    local out; out=$(STUB_5H_PCT=91 STUB_5H_RESETS_AT="2026-12-08T01:29:59+00:00" CSWAP_5H_NOW=1600 TZ=UTC _poll_5h "$h")
    assert_contains "$out" "about 00:41" "projected full time from pace"
}
run_test "5h: pace estimate projects the correct full-time" test_5h_pace_estimate

test_5h_pace_unknown_first_sighting() {
    local h="$TEST_TMPDIR/5h9"; _setup_5h "$h"
    # First sighting IS above threshold, no prior data → unknown pace
    local out; out=$(STUB_5H_PCT=92 STUB_5H_RESETS_AT="2026-12-08T01:29:59+00:00" TZ=UTC _poll_5h "$h")
    assert_contains "$out" "work stops when it is full (soon)" "first sighting, no pace data"
}
run_test "5h: first sighting above threshold says 'soon' (no pace)" test_5h_pace_unknown_first_sighting

test_5h_resumes_at_local_tz() {
    local h="$TEST_TMPDIR/5h10"; _setup_5h "$h"
    # resetsAt is 01:29 UTC; in CET (UTC+1) that is 02:29
    local out; out=$(STUB_5H_PCT=91 STUB_5H_RESETS_AT="2026-12-08T01:29:59+00:00" TZ=CET _poll_5h "$h")
    assert_contains "$out" "resumes at 02:29" "CET = UTC+1 → 02:29"
}
run_test "5h: resumes-at respects local TZ (CET)" test_5h_resumes_at_local_tz

suite_summary
