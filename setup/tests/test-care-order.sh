#!/usr/bin/env bash
# Tests for CFG-1793 (owner-approved 2026-12-26, lrn F1): a caretaker's peer ORDER is no longer
# fire-and-forget. `afx care peer <machine> order <project> "<text>"`:
#   sender (A)  care-peer.sh out writes the outbox message (kind order, sessions = the one project) and a sent record
#               (~/.afd-care.peer.d/sent/<id>); A's watch says CARE_PEER_ORDER_TAKEN_<to> when B confirms, and
#               CARE_PEER_ORDER_STALE_<to> when B reports the session not busy on it within 5 min, or when no confirmation
#               came from B within 5 min of sending — once each.
#   receiver (B) its watch surfaces the order (CARE_PEER_order_<from> … as every peer message) and queues it
#               (~/.afd-care.peer.d/orders/<id>); outside the care lock it types the order into the project's live session
#               through remote-session.sh <pid> send "<text>" --caretaker <owner> (the typing gate of a care shift), says
#               CARE_PEER_ORDER_TAKEN_<from> and sends order-taken back; no live session or a refused send stays queued and
#               goes stale after 5 min; a typed order the session has not been busy on within 5 min (still idle since before
#               the typing) goes stale; either stale says CARE_PEER_ORDER_STALE_<from> here and sends order-stale back.
# Fakes only: CARE_PEER_RUNNER records the hop (the body on stdin), CARE_RS_CMD records the typing, CARE_NOW is the clock,
# LIVE lines are the watch's "pid sid label idle-since-ms pct status turn".
source "$(dirname "$0")/test-helpers.sh"
suite_header "care peer orders (CFG-1793: typed on the other machine, confirmed back, stale after 5 min)"

T0=1798400000

setup_env() {
    export CARE_PEER_DIR="$TEST_TMPDIR/peer" CARE_PEER_LOG="$TEST_TMPDIR/peer.log" CARE_PEER_THIS=z8
    export CARE_PEER_RUNNER="$TEST_TMPDIR/runner" CARE_RS_CMD="$TEST_TMPDIR/rs" CARE_SCRIPTS="$REPO_ROOT/setup/scripts"
    export CARE_MODE_FILE="$TEST_TMPDIR/care.mode"
    export HOPS_FILE="$TEST_TMPDIR/hops" TYPED_FILE="$TEST_TMPDIR/typed"
    # the hop stand-in: records "<machine> <verb> <body>" and answers what the dispatcher would around in's {"ok": true}
    cat > "$CARE_PEER_RUNNER" <<'EOF'
#!/usr/bin/env bash
b=$(cat); printf '%s %s %s\n' "$1" "$2" "$b" >> "$HOPS_FILE"
echo '{"ok": true, "rc": 0, "out": "{\"ok\": true}"}'
EOF
    # the typing stand-in: records its argv; exits RS_RC (default 0)
    cat > "$CARE_RS_CMD" <<'EOF'
#!/usr/bin/env bash
printf '%s|' "$@" >> "$TYPED_FILE"; echo >> "$TYPED_FILE"
[ -n "${RS_RC:-}" ] && { echo "refused: busy dialog" >&2; exit "$RS_RC"; }
exit 0
EOF
    chmod +x "$CARE_PEER_RUNNER" "$CARE_RS_CMD"
    : > "$TEST_TMPDIR/seen"
}

# run_lib <now> <fn…> — the lib functions as the watch calls them, with LIVE from LIVE_LINES and S from the seen file;
# OUT = what they printed; CARE_OWNER is the caretaker's pid
run_lib() {
    local now="$1"; shift
    OUT=$(CARE_NOW="$now" CARE_OWNER=4242 bash -c '
        r="$1"; shift
        source "$r/global/hooks/lib-care.sh" && source "$r/global/hooks/lib-care-peer.sh" && source "$r/global/hooks/lib-care-order.sh" || exit 9
        declare -A S=(); LIVE=()
        while IFS= read -r l; do [[ -n "$l" ]] && LIVE+=("$l"); done <<< "${LIVE_LINES:-}"
        for f in "$@"; do "$f"; done' _ "$REPO_ROOT" "$@" 2>&1)
    echo "    measured: [$OUT]"
}

# incoming <id> <kind> <from> <text> [sessions] — a message as care-peer.sh in writes it
incoming() {
    mkdir -p "$CARE_PEER_DIR/in"
    printf 'id=%s\nat=%s\nkind=%s\nfrom=%s\ntext=%s\n' "$1" "$T0" "$2" "$3" "$4" > "$CARE_PEER_DIR/in/$1"
    [[ -z "${5:-}" ]] || printf 'sessions=%s\n' "$5" >> "$CARE_PEER_DIR/in/$1"
}
kv() { sed -n "s/^$2=//p" "$1" 2>/dev/null; }
hops() { cat "$TEST_TMPDIR/hops" 2>/dev/null; }
typed() { cat "$TEST_TMPDIR/typed" 2>/dev/null; }

# ── receiver ────────────────────────────────────────────────────────────────

test_order_is_surfaced_and_queued() {
    setup_env; incoming wsl-1-1 order wsl "deploy ITEM-1 and restart the bot" proj-a
    run_lib "$T0" care_peer_events
    assert_contains "$OUT" "CARE_PEER_order_wsl wsl-1-1 deploy ITEM-1 and restart the bot [sessions: proj-a]" "surfaced as every peer message" || return 1
    assert_eq "queued" "$(kv "$CARE_PEER_DIR/orders/wsl-1-1" state)" "queued for delivery outside the lock" || return 1
    assert_eq "" "$(typed)" "nothing typed under the lock"
}
run_test "receiver: an order is surfaced and queued, nothing typed under the lock" test_order_is_surfaced_and_queued

test_order_typed_and_confirmed() {
    setup_env; incoming wsl-1-1 order wsl "deploy ITEM-1" proj-a
    run_lib "$T0" care_peer_events
    LIVE_LINES="111 sid-a proj-a 1798399000000 40 idle -" run_lib "$((T0 + 60))" care_order_deliver
    assert_eq "111|send|deploy ITEM-1|--caretaker|4242|" "$(typed)" "typed into the project's live session with the care typing gate" || return 1
    assert_contains "$OUT" "CARE_PEER_ORDER_TAKEN_wsl wsl-1-1 proj-a (typed into pid 111)" "says it was taken" || return 1
    assert_eq "typed" "$(kv "$CARE_PEER_DIR/orders/wsl-1-1" state)" "the order is typed" || return 1
    assert_contains "$(hops)" "wsl care.peer" "a confirmation goes back to the sender" || return 1
    assert_contains "$(hops)" '"kind": "order-taken"' "… as order-taken" || return 1
    assert_contains "$(hops)" '"text": "wsl-1-1 proj-a 111"' "… naming the order, the project and the pid"
}
run_test "receiver: a queued order is typed into the live session and confirmed back" test_order_typed_and_confirmed

test_no_session_stays_queued_then_stale() {
    setup_env; incoming wsl-1-1 order wsl "deploy" proj-a
    run_lib "$T0" care_peer_events
    LIVE_LINES="222 sid-b proj-b - 40 busy mid" run_lib "$((T0 + 120))" care_order_deliver
    assert_eq "queued" "$(kv "$CARE_PEER_DIR/orders/wsl-1-1" state)" "no live proj-a session: stays queued" || return 1
    assert_eq "" "$OUT" "and says nothing yet" || return 1
    LIVE_LINES="222 sid-b proj-b - 40 busy mid" run_lib "$((T0 + 301))" care_order_deliver
    assert_contains "$OUT" "CARE_PEER_ORDER_STALE_wsl wsl-1-1 proj-a no live proj-a session here" "stale after 5 min" || return 1
    assert_contains "$(hops)" '"kind": "order-stale"' "the sender is told" || return 1
    LIVE_LINES="" run_lib "$((T0 + 400))" care_order_deliver
    assert_eq "" "$OUT" "once"
}
run_test "receiver: an order with no live session stays queued, then goes stale once at 5 min" test_no_session_stays_queued_then_stale

test_refused_send_retried_then_stale() {
    setup_env; incoming wsl-1-1 order wsl "deploy" proj-a
    run_lib "$T0" care_peer_events
    RS_RC=3 LIVE_LINES="111 sid-a proj-a 1798399000000 40 idle -" run_lib "$((T0 + 60))" care_order_deliver
    assert_eq "queued" "$(kv "$CARE_PEER_DIR/orders/wsl-1-1" state)" "a refused send stays queued (retried next poll)" || return 1
    RS_RC=3 LIVE_LINES="111 sid-a proj-a 1798399000000 40 idle -" run_lib "$((T0 + 310))" care_order_deliver
    assert_contains "$OUT" "CARE_PEER_ORDER_STALE_wsl wsl-1-1 proj-a" "stale after 5 min" || return 1
    assert_contains "$OUT" "refused: busy dialog" "naming the refusal"
}
run_test "receiver: a refused send is retried, then goes stale with the reason" test_refused_send_retried_then_stale

test_typed_then_busy_is_done() {
    setup_env; incoming wsl-1-1 order wsl "deploy" proj-a
    run_lib "$T0" care_peer_events
    LIVE_LINES="111 sid-a proj-a 1798399000000 40 idle -" run_lib "$((T0 + 60))" care_order_deliver
    LIVE_LINES="111 sid-a proj-a - 40 busy mid" run_lib "$((T0 + 180))" care_order_deliver
    assert_eq "working" "$(kv "$CARE_PEER_DIR/orders/wsl-1-1" state)" "busy after the typing: working on it" || return 1
    LIVE_LINES="111 sid-a proj-a 1798399000000 40 idle -" run_lib "$((T0 + 400))" care_order_deliver
    assert_not_contains "$OUT" "STALE" "never stale after that"
}
run_test "receiver: a typed order the session got busy on is done, never stale" test_typed_then_busy_is_done

test_typed_then_idle_after_typing_is_done() {
    setup_env; incoming wsl-1-1 order wsl "deploy" proj-a
    run_lib "$T0" care_peer_events
    LIVE_LINES="111 sid-a proj-a 1798399000000 40 idle -" run_lib "$((T0 + 60))" care_order_deliver
    LIVE_LINES="111 sid-a proj-a $(( (T0 + 200) * 1000 )) 40 idle -" run_lib "$((T0 + 400))" care_order_deliver
    assert_eq "working" "$(kv "$CARE_PEER_DIR/orders/wsl-1-1" state)" "idle again since after the typing: it had a turn on it (missed between polls)" || return 1
    assert_not_contains "$OUT" "STALE" "no stale line"
}
run_test "receiver: a session idle again since after the typing had its turn (missed between polls)" test_typed_then_idle_after_typing_is_done

test_typed_never_busy_goes_stale() {
    setup_env; incoming wsl-1-1 order wsl "deploy" proj-a
    run_lib "$T0" care_peer_events
    LIVE_LINES="111 sid-a proj-a 1798399000000 40 idle -" run_lib "$((T0 + 60))" care_order_deliver
    LIVE_LINES="111 sid-a proj-a 1798399000000 40 idle -" run_lib "$((T0 + 200))" care_order_deliver
    assert_eq "" "$OUT" "before 5 min: silent" || return 1
    LIVE_LINES="111 sid-a proj-a 1798399000000 40 idle -" run_lib "$((T0 + 361))" care_order_deliver
    assert_contains "$OUT" "CARE_PEER_ORDER_STALE_wsl wsl-1-1 proj-a" "still idle since before the typing at 5 min: stale" || return 1
    assert_contains "$OUT" "not busy on it within 5 min" "saying why" || return 1
    assert_contains "$(hops)" '"kind": "order-stale"' "the sender is told"
}
run_test "receiver: a typed order the session never got busy on goes stale at 5 min" test_typed_never_busy_goes_stale

# ── sender ──────────────────────────────────────────────────────────────────

test_out_order_writes_sent_record() {
    setup_env
    RC=0; OUT=$(bash "$REPO_ROOT/setup/scripts/care.sh" peer wsl order proj-a deploy ITEM-1 2>&1) || RC=$?
    echo "    measured: rc=$RC out=[$OUT] hops=[$(hops)]"
    assert_eq 0 "$RC" "afx care peer wsl order proj-a <text> is sent" || return 1
    assert_contains "$(hops)" '"kind": "order"' "as kind order" || return 1
    assert_contains "$(hops)" '"sessions": ["proj-a"]' "the first word is the project" || return 1
    assert_contains "$(hops)" '"text": "deploy ITEM-1"' "the rest is the order" || return 1
    local s; s=$(ls "$CARE_PEER_DIR/sent/" 2>/dev/null | head -n 1)
    assert_eq "sent" "$(kv "$CARE_PEER_DIR/sent/$s" state)" "a sent record waits for the confirmation" || return 1
    assert_eq "wsl" "$(kv "$CARE_PEER_DIR/sent/$s" to)" "… naming the machine" || return 1
    assert_eq "proj-a" "$(kv "$CARE_PEER_DIR/sent/$s" project)" "… and the project"
}
run_test "sender: afx care peer <m> order <project> <text> sends it and records it as sent" test_out_order_writes_sent_record

test_out_order_needs_project_and_text() {
    setup_env
    RC=0; bash "$REPO_ROOT/setup/scripts/care-peer.sh" out wsl order --text "x" >/dev/null 2>&1 || RC=$?
    assert_eq 2 "$RC" "an order without a project is refused" || return 1
    RC=0; bash "$REPO_ROOT/setup/scripts/care-peer.sh" out wsl order --sessions '["a","b"]' --text "x" >/dev/null 2>&1 || RC=$?
    assert_eq 2 "$RC" "an order for two projects is refused" || return 1
    RC=0; bash "$REPO_ROOT/setup/scripts/care-peer.sh" out wsl order --sessions '["a"]' >/dev/null 2>&1 || RC=$?
    assert_eq 2 "$RC" "an order without text is refused" || return 1
    RC=0; bash "$REPO_ROOT/setup/scripts/care-peer.sh" in --kind order --id x-1 --from wsl --text "t" >/dev/null 2>&1 || RC=$?
    assert_eq 2 "$RC" "the receiving side refuses an order without its project too"
}
run_test "an order needs exactly one project and a text, on both sides" test_out_order_needs_project_and_text

sent_rec() {   # <id> <at> — a sent record as care-peer.sh out writes it
    mkdir -p "$CARE_PEER_DIR/sent"
    printf 'id=%s\nat=%s\nto=wsl\nproject=proj-a\ntext=deploy\nstate=sent\n' "$1" "$2" > "$CARE_PEER_DIR/sent/$1"
}

test_taken_confirmation_is_told() {
    setup_env; sent_rec z8-1-1 "$T0"; incoming wsl-9-9 order-taken wsl "z8-1-1 proj-a 111"
    run_lib "$((T0 + 30))" care_peer_events
    assert_contains "$OUT" "CARE_PEER_ORDER_TAKEN_wsl z8-1-1 proj-a (typed into pid 111)" "the confirmation is told" || return 1
    assert_not_contains "$OUT" "CARE_PEER_order-taken" "as its own line, not the generic one" || return 1
    assert_eq "taken" "$(kv "$CARE_PEER_DIR/sent/z8-1-1" state)" "the sent record is marked taken" || return 1
    run_lib "$((T0 + 400))" care_peer_events
    assert_not_contains "$OUT" "STALE" "a taken order never goes stale on the sender's clock"
}
run_test "sender: order-taken from the other side is told and marks the order taken" test_taken_confirmation_is_told

test_no_confirmation_goes_stale_once() {
    setup_env; sent_rec z8-1-1 "$T0"
    run_lib "$((T0 + 299))" care_peer_events
    assert_eq "" "$OUT" "before 5 min: silent" || return 1
    run_lib "$((T0 + 301))" care_peer_events
    assert_contains "$OUT" "CARE_PEER_ORDER_STALE_wsl z8-1-1 proj-a no confirmation from wsl within 5 min" "stale at 5 min without a confirmation" || return 1
    run_lib "$((T0 + 500))" care_peer_events
    assert_eq "" "$OUT" "once"
}
run_test "sender: no confirmation within 5 min makes the order stale, once" test_no_confirmation_goes_stale_once

test_stale_report_is_told() {
    setup_env; sent_rec z8-1-1 "$T0"; incoming wsl-9-8 order-stale wsl "z8-1-1 proj-a not busy on it within 5 min"
    run_lib "$((T0 + 30))" care_peer_events
    assert_contains "$OUT" "CARE_PEER_ORDER_STALE_wsl z8-1-1 proj-a not busy on it within 5 min" "the other side's stale report is told" || return 1
    assert_eq "stale" "$(kv "$CARE_PEER_DIR/sent/z8-1-1" state)" "the sent record is marked stale"
}
run_test "sender: order-stale from the other side is told with its reason" test_stale_report_is_told

suite_summary
