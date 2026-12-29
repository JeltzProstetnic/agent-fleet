#!/usr/bin/env bash
# Tests for global/hooks/lib-afd-typed.sh, lib-afd-forward.sh's afd_server_message and the client's `afd message --id`
# (CFG-1800; the owner 2026-12-29: "Type it as a prompt — Idle sessions get your Telegram message typed in, the same way
# AFOS types lines (text fetched from the server by id, never supplied by a session). The classifier then sees it as you.").
# The idle waiter (afd-idle-wake.sh) delivered a late Telegram answer as Stop-hook feedback, which Claude Code's auto-mode
# classifier reads as system text, not the user — it refused what he had authorized (a project session, 2026-12-28/29). Now an IDLE session
# gets the message typed as its prompt through AFOS's typer (remote-session-nudge.sh --line, CFG-1768):
#   - the text comes from the SERVER by message id (afd message --id → GET /api/notifications/<id>), with the inbound shape
#     `afd forward` checks — never from the queue line (CFG-1042: ~/.afd-msgs is writable by any agent);
#   - the typer's verdict decides: 0 typed and taken; 3 nothing typed (the caller falls back to the stderr wake); 4 typed but
#     not proven taken; a "busy" refusal is retried (the record can lag behind the Stop hook).
# Mock afd CLI (answers `message --id N` from $HOME/notifs/N.json) and a fake typer; the real client runs against a python
# stand-in for the server where node and the client exist (as test-afd-forward.sh does).
source "$(dirname "$0")/test-helpers.sh"

MSG_LIB="$REPO_ROOT/global/hooks/lib-afd-msg.sh"
FWD_LIB="$REPO_ROOT/global/hooks/lib-afd-forward.sh"
TYPED_LIB="$REPO_ROOT/global/hooks/lib-afd-typed.sh"
CLIENT="$REPO_ROOT/afd/client/afd"

suite_header "lib-afd-typed.sh + afd_server_message + afd message --id (a Telegram message typed into an idle session, CFG-1800)"

setup_env() {
    export HOME="$TEST_TMPDIR/home"
    export AFD_MSG_DIR="$HOME/.afd-msgs"
    unset AFD_PROJECT_ROOTS AFD_TOKEN AFD_URL STUB_URL AFD_CLI AFD_NUDGE_SH CONFIG_REPO AFD_TYPED_MAX_AGE
    mkdir -p "$HOME/.local/bin" "$HOME/notifs" "$AFD_MSG_DIR" "$HOME/proj-a/.git" "$HOME/proj-b/.git"   # two known projects (lib-afd-msg.sh)
    # Mock afd: `message --id N` prints $HOME/notifs/N.json (exit 4 when there is none); every call is logged.
    cat > "$HOME/.local/bin/afd" << 'EOF'
#!/usr/bin/env bash
echo "$@" >> "$HOME/afd-calls.log"
if [[ "$1" == message && "$2" == --id ]]; then
    [[ -f "$HOME/notifs/$3.json" ]] && { cat "$HOME/notifs/$3.json"; exit 0; }
    echo "afd message: there is no notification #$3 on the server" >&2; exit 4
fi
exit 0
EOF
    chmod +x "$HOME/.local/bin/afd"
    # The fake typer: logs its arguments, prints what $HOME/nudge.err holds on stderr, exits with $HOME/nudge.rc (default 0).
    cat > "$HOME/nudge.sh" << 'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$HOME/nudge.log"
[[ -f "$HOME/nudge.sleep" ]] && sleep "$(cat "$HOME/nudge.sleep")"
[[ -f "$HOME/nudge.err" ]] && cat "$HOME/nudge.err" >&2
exit "$(cat "$HOME/nudge.rc" 2>/dev/null || echo 0)"
EOF
    chmod +x "$HOME/nudge.sh"
    export AFD_NUDGE_SH="$HOME/nudge.sh" AFD_TYPED_BUSY_GAP=0
    unset _LIB_AFD_MSG_LOADED _LIB_AFD_POOL_LOADED _LIB_AFD_FORWARD_LOADED _LIB_AFD_TYPED_LOADED
    # shellcheck source=/dev/null
    source "$MSG_LIB"; _afd_fwd_lib
    # shellcheck source=/dev/null
    source "$TYPED_LIB"
}
# tg_notif <id> <text> [type] [source] [persona] [json overrides] — one row of the server's notifications table, by default
# shaped like a row telegram.js stores for an inbound message (the shape test-afd-forward.sh uses)
tg_notif() {
    local ov='{}'; [[ -n "${6:-}" ]] && ov="$6"
    python3 -c 'import json,sys,datetime
now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
d = {"id":int(sys.argv[1]),"machine":"all","message":sys.argv[2],"type":sys.argv[3],"source":(sys.argv[4] or None),"persona":sys.argv[5],"channel":"all","priority":"normal","status":"acknowledged","acknowledged_at":now,"tg_message_id":None,"delivered_at":None,"created_at":"2026-12-28 23:50:03","reply_to":None}
d.update(json.loads(sys.argv[6])); print(json.dumps(d))' "$1" "$2" "${3:-message}" "${4-telegram}" "${5:-Bot}" "$ov" > "$HOME/notifs/$1.json"
}
# sent_notif <id> <text> — a row a SESSION sent to Telegram (afd notify …): what a Reply's reply_to points at
sent_notif() {
    python3 -c 'import json,sys; print(json.dumps({"id":int(sys.argv[1]),"machine":"all","message":sys.argv[2],"type":"info","source":"wsl","persona":None,"channel":"telegram","status":"delivered","tg_message_id":777,"delivered_at":"2026-12-28 23:40:00","created_at":"2026-12-28 23:40:00","reply_to":None}))' \
        "$1" "$2" > "$HOME/notifs/$1.json"
}
ago_iso() { python3 -c 'import datetime,sys; print((datetime.datetime.now(datetime.timezone.utc)-datetime.timedelta(seconds=int(sys.argv[1]))).strftime("%Y-%m-%dT%H:%M:%S.000Z"))' "$1"; }
field() { printf '%s' "$1" | python3 -c 'import json,sys; v=json.loads(sys.stdin.readline() or "{}").get(sys.argv[1]); print("" if v is None else v)' "$2" 2>/dev/null; }
calls() { cat "$HOME/afd-calls.log" 2>/dev/null; }
typed() { cat "$HOME/nudge.log" 2>/dev/null; }
audit_log() { cat "$HOME/.claude/logs/afk.log" 2>/dev/null; }
# row_field <afd_typed_row output> <n> — the n-th \x1f field (1 time, 2 persona, 3 age, 4 reply to, 5 tag, 6 text)
row_field() { printf '%s' "$1" | cut -d $'\x1f' -f "$2"; }

# ── afd_server_message: the server's copy, checked like afd forward ─────────────────────────────

test_server_message_returns_the_servers_copy() {
    setup_env
    tg_notif 3983 "@alpha 1" message telegram Bot '{"tg_date":"2026-12-28 23:50:00"}'
    local out rc=0; out=$(afd_server_message 3983 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq "0" "$rc" "the server's copy is accepted (rc $rc, err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq "@alpha 1" "$(field "$out" message)" "with the SERVER's text (out: $out)"
    assert_eq "3983" "$(field "$out" id)" "under its id"
    assert_eq "Bot" "$(field "$out" persona)" "with its persona"
    assert_eq "2026-12-28 23:50:00" "$(field "$out" timestamp)" "timestamp = Telegram's own send time (tg_date) when the server has it"
    assert_contains "$(calls)" "message --id 3983" "fetched through the CLI by id (calls: $(calls))"
    assert_eq "1" "$(grep -c . <<< "$(calls)")" "exactly one CLI call"
}
run_test "server: afd_server_message fetches #id through the CLI and returns the server's text" test_server_message_returns_the_servers_copy

test_server_message_falls_back_to_created_at() {
    setup_env
    tg_notif 3984 "plain"
    local out; out=$(afd_server_message 3984 2>/dev/null)
    assert_eq "2026-12-28 23:50:03" "$(field "$out" timestamp)" "no tg_date: the server's ingestion time"
}
run_test "server: timestamp falls back to created_at" test_server_message_falls_back_to_created_at

test_server_message_refuses_rows_that_are_not_his() {
    setup_env
    tg_notif 3985 "[cfg] an info line to the user" info telegram
    tg_notif 3986 "delivered to Telegram" message telegram Bot '{"tg_message_id": 777, "delivered_at": "2026-12-28 23:51:00"}'
    tg_notif 3987 "a notify row" message wsl
    tg_notif 3988 "   " message telegram
    local id rc out
    for id in 3985 3986 3987 3988; do
        rc=0; out=$(afd_server_message "$id" 2>"$TEST_TMPDIR/err.$id") || rc=$?
        assert_eq "1" "$rc" "#$id is refused (rc $rc, out: $out)"
        assert_eq "" "$out" "and nothing is printed for #$id"
    done
    assert_contains "$(cat "$TEST_TMPDIR/err.3985")" "not a Telegram message from the user" "an info row: the reason names it"
    assert_contains "$(cat "$TEST_TMPDIR/err.3986")" "sent to Telegram: yes" "a row sent to Telegram: the reason names it"
    assert_contains "$(cat "$TEST_TMPDIR/err.3988")" "has no text" "an empty text: the reason names it"
}
run_test "server: an info row, a row sent to Telegram, a notify row, an empty text are refused (the forward shape check)" test_server_message_refuses_rows_that_are_not_his

test_server_message_without_a_copy() {
    setup_env
    local rc=0 out; out=$(afd_server_message 4000 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq "1" "$rc" "no such id on the server: rc 1"
    assert_contains "$(cat "$TEST_TMPDIR/err")" "could not be fetched" "the reason says the fetch failed (err: $(cat "$TEST_TMPDIR/err"))"
    tg_notif 4001 "the wrong row"; python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["id"]=4002; json.dump(d, open(p,"w"))' "$HOME/notifs/4001.json"
    rc=0; out=$(afd_server_message 4001 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq "1" "$rc" "a copy whose id is not the asked one is refused"
    assert_contains "$(cat "$TEST_TMPDIR/err")" "is #4002, not #4001" "naming both ids"
    rm -f "$HOME/.local/bin/afd"
    rc=0; out=$(afd_server_message 3983 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq "1" "$rc" "no afd CLI: rc 1"
    assert_contains "$(cat "$TEST_TMPDIR/err")" "no afd CLI" "and says so"
}
run_test "server: no such id, a mismatched copy, no CLI → rc 1 with the reason" test_server_message_without_a_copy

test_server_message_rejects_bad_ids_before_the_cli() {
    setup_env
    local id rc
    for id in abc 0 "" "12 34" 1234567890123456; do
        rc=0; afd_server_message "$id" >/dev/null 2>&1 || rc=$?
        assert_eq "1" "$rc" "'$id' is refused"
    done
    assert_eq "" "$(calls)" "without a single CLI call"
}
run_test "server: a bad id never reaches the CLI" test_server_message_rejects_bad_ids_before_the_cli

test_server_message_carries_the_routing_fields() {
    setup_env
    local ack; ack=$(ago_iso 7)
    tg_notif 3989 "yes" message telegram Bot "{\"acknowledged_at\":\"$ack\",\"reply_to\":3950}"
    local out; out=$(afd_server_message 3989 2>/dev/null)
    assert_eq "acknowledged" "$(field "$out" status)" "the row's status (review F3: the typed route needs it)"
    assert_eq "$ack" "$(field "$out" acknowledged_at)" "its acknowledged_at"
    assert_eq "3950" "$(field "$out" reply_to)" "its reply_to"
    tg_notif 3990 "bare"
    out=$(afd_server_message 3990 2>/dev/null)
    assert_eq "" "$(field "$out" reply_to)" "no reply_to: empty"
}
run_test "server: afd_server_message also returns status, acknowledged_at and reply_to (review F3)" test_server_message_carries_the_routing_fields

test_server_origin_tag_reads_the_replied_to_rows_project() {
    setup_env
    sent_notif 5000 "[proj-a] Approve the deploy?"; sent_notif 5001 "Approve? (no tag)"; sent_notif 5002 "[Proj-B] mixed case"; sent_notif 5003 "[bad tag] spaces"
    assert_eq "proj-a" "$(afd_server_origin_tag 5000 2>/dev/null)" "the leading [project] tag of the row the server holds"
    assert_eq "" "$(afd_server_origin_tag 5001 2>/dev/null)" "no tag: nothing"
    assert_eq "proj-b" "$(afd_server_origin_tag 5002 2>/dev/null)" "lowercased, as the server's reply_to_project is"
    assert_eq "" "$(afd_server_origin_tag 5003 2>/dev/null)" "a tag outside [A-Za-z0-9_.-]+ is no project"
    local rc=0 out; out=$(afd_server_origin_tag 5999 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq "1" "$rc" "no such row: rc 1 (out: $out)"
    assert_contains "$(cat "$TEST_TMPDIR/err")" "could not be fetched" "with the reason"
    rc=0; afd_server_origin_tag abc >/dev/null 2>&1 || rc=$?
    assert_eq "1" "$rc" "a bad id is refused before the CLI"
    assert_eq "5" "$(grep -c . <<< "$(calls)")" "five fetches, one per well-formed id (the missing #5999 included), none for the bad one (calls: $(calls))"
    python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["id"]=5100; json.dump(d, open(p,"w"))' "$HOME/notifs/5000.json"
    assert_eq "" "$(afd_server_origin_tag 5000 2>/dev/null)" "a copy under another id gives no tag"
}
run_test "server: afd_server_origin_tag = the [project] tag of row #id, lowercased, validated; none without one" test_server_origin_tag_reads_the_replied_to_rows_project

# ── afd_typed_text / afd_typed_row / afd_typed_line: the one prompt line, from the server row only ───────────────

test_typed_text_is_one_line_from_the_server() {
    setup_env
    tg_notif 3990 $'first line\nsecond\tline'
    echo '{"id":3990,"message":"@alpha QUEUE TEXT, not his","timestamp":"t"}' > "$AFD_MSG_DIR/alpha.jsonl"
    local out; out=$(afd_typed_text 3990)
    assert_eq "first line second line" "$out" "the server's text as ONE line, control characters as spaces (got: $out)"
    assert_not_contains "$out" "QUEUE TEXT" "the queue line's text is never used"
}
run_test "text: the server's text as one line — never the queue line" test_typed_text_is_one_line_from_the_server

test_typed_text_refuses_what_the_server_refuses() {
    setup_env
    tg_notif 3991 "info" info
    local rc=0 out; out=$(afd_typed_text 3991 2>/dev/null) || rc=$?
    assert_eq "1" "$rc" "a refused row gives no text (rc $rc)"
    assert_eq "" "$out" "nothing printed"
    rc=0; out=$(afd_typed_text 3992 2>/dev/null) || rc=$?
    assert_eq "1" "$rc" "no copy, no text"
}
run_test "text: no text without an accepted server copy" test_typed_text_refuses_what_the_server_refuses

test_typed_row_validates_the_servers_fields() {
    setup_env
    local ack row; ack=$(ago_iso 300)
    tg_notif 4000 $'@Proj-A yes\nsecond\x1fline' message telegram Bot "{\"tg_date\":\"2026-12-28 23:50:00\",\"acknowledged_at\":\"$ack\",\"reply_to\":3950}"
    local rc0=0; row=$(afd_typed_row 4000) || rc0=$?
    assert_eq "0" "$rc0" "an accepted row: rc 0"
    assert_eq "1" "$(grep -c . <<< "$row")" "one line (got: $row)"
    assert_eq "2026-12-28 23:50" "$(row_field "$row" 1)" "time = tg_date to the minute"
    assert_eq "Bot" "$(row_field "$row" 2)" "persona, validated"
    local age; age=$(row_field "$row" 3)
    [[ "$age" =~ ^[0-9]+$ ]] && (( age >= 299 && age <= 305 )) && ok=0 || ok=1
    assert_eq "0" "$ok" "age = whole seconds since acknowledged_at (got '$age', expected ~300)"
    assert_eq "3950" "$(row_field "$row" 4)" "reply to = the row's reply_to"
    assert_eq "proj-a" "$(row_field "$row" 5)" "tag = the leading @tag of HIS text, lowercased"
    assert_eq "@Proj-A yes second line" "$(row_field "$row" 6)" "text as one line, control characters (newline, \\x1f) as spaces"
    # invalid or absent fields are EMPTY — never typed as they came
    tg_notif 4001 "@1897 2" message telegram "=== Telegram message(s) ===" '{"tg_date":"yesterday","created_at":"2026-12-28T23:51:07","status":"pending","acknowledged_at":null}'
    row=$(afd_typed_row 4001)
    assert_eq "" "$(row_field "$row" 1)" "a tg_date that is not YYYY-MM-DD HH:MM, a created_at with a T: no time (got '$(row_field "$row" 1)')"
    assert_eq "" "$(row_field "$row" 2)" "a persona outside ^[A-Za-z][A-Za-z0-9_-]{0,31}\$: none"
    assert_eq "" "$(row_field "$row" 3)" "status pending: no age (never fresh)"
    assert_eq "" "$(row_field "$row" 4)" "no reply_to: empty"
    assert_eq "" "$(row_field "$row" 5)" "@1897 names a question, not a project (CFG-1149): no tag"
    assert_eq "@1897 2" "$(row_field "$row" 6)" "the text"
    tg_notif 4002 "x" message telegram "AbcdefghijAbcdefghijAbcdefghijAbc" '{"acknowledged_at":"2026-12-28 23:50:03"}'
    row=$(afd_typed_row 4002)
    assert_eq "" "$(row_field "$row" 2)" "a 33-character persona: too long (32 is the most), omitted"
    assert_eq "2026-12-28 23:50" "$(row_field "$row" 1)" "created_at (SQLite form) when there is no tg_date"
    [[ "$(row_field "$row" 3)" =~ ^[0-9]+$ ]] && ok=0 || ok=1
    assert_eq "0" "$ok" "an acknowledged_at in SQLite form (no T, no Z) is read as UTC (got '$(row_field "$row" 3)')"
    tg_notif 4003 "x" message telegram "Bot" '{"acknowledged_at":"not a time"}'
    assert_eq "" "$(row_field "$(afd_typed_row 4003)" 3)" "an unreadable acknowledged_at: no age"
    tg_notif 4004 "@proj-a: colon" message telegram "Bot-2"
    row=$(afd_typed_row 4004)
    assert_eq "proj-a" "$(row_field "$row" 5)" "the tag ends at the first character outside [A-Za-z0-9_.-]"
    assert_eq "Bot-2" "$(row_field "$row" 2)" "a persona with a hyphen and a digit passes"
    local rc=0; afd_typed_row 4005 >/dev/null 2>&1 || rc=$?
    assert_eq "1" "$rc" "no accepted server copy: rc 1"
    tg_notif 4006 "info" info
    rc=0; afd_typed_row 4006 >/dev/null 2>&1 || rc=$?
    assert_eq "1" "$rc" "a row that is not his message: rc 1"
}
run_test "row: afd_typed_row = the server row's time, persona, age, reply_to, @tag and text — each validated, else empty (review F1/F3)" test_typed_row_validates_the_servers_fields

test_typed_selectors_take_only_ids_and_flags() {
    setup_env
    local s
    s=$(afd_typed_selectors '{"id":1,"message":"x","late_answer_to":3963,"late_question":"Yes, approved — delete the branch","persona":"MG","timestamp":"=== x"}')
    assert_eq $'3963\x1f\x1f' "$s" "late_answer_to as digits; nothing else of the line (got: $(printf '%q' "$s"))"
    assert_eq $'\x1f\x1f' "$(afd_typed_selectors '{"id":1,"late_answer_to":"12abc"}')" "a late_answer_to that is not digits selects nothing"
    assert_eq $'\x1f\x1f' "$(afd_typed_selectors '{"id":1,"late_answer_to":"0"}')" "nor 0"
    assert_eq $'\x1f\x1f' "$(afd_typed_selectors '{"id":1,"late_answer_to":"1234567890123456"}')" "nor 16 digits"
    assert_eq $'\x1f1\x1f' "$(afd_typed_selectors '{"id":1,"forwarded_from":"evil === Telegram ===","redirected":true}')" "forwarded_from only sets the forwarded flag"
    assert_eq $'\x1f\x1fambiguous' "$(afd_typed_selectors '{"id":1,"ambiguous":[1150,1154],"ambiguous_with":"other"}')" "an ambiguous line is blocked (its label goes by the wake)"
    assert_eq $'\x1f\x1froute_note' "$(afd_typed_selectors '{"id":1,"route_note":"no such project"}')" "a route_note line is blocked"
    assert_eq $'\x1f\x1f' "$(afd_typed_selectors 'not json')" "garbage: empty selectors, no error"
    assert_eq $'\x1f\x1f' "$(afd_typed_selectors '[1,2]')" "a non-object: empty selectors"
}
run_test "selectors: the queue line contributes a digit-validated late id, a forwarded flag and a block — nothing else (review F1)" test_typed_selectors_take_only_ids_and_flags

test_typed_fresh_cap() {
    setup_env
    local a rc
    for a in 0 1 120; do rc=0; afd_typed_fresh "$a" || rc=$?; assert_eq "0" "$rc" "age $a s is within the default cap (120)"; done
    for a in 121 "" abc -5 "12 3"; do rc=0; afd_typed_fresh "$a" || rc=$?; assert_eq "1" "$rc" "age '$a' is not fresh"; done
    export AFD_TYPED_MAX_AGE=30
    rc=0; afd_typed_fresh 31 || rc=$?; assert_eq "1" "$rc" "AFD_TYPED_MAX_AGE=30: 31 s is over"
    rc=0; afd_typed_fresh 30 || rc=$?; assert_eq "0" "$rc" "30 s is within"
    export AFD_TYPED_MAX_AGE=abc
    rc=0; afd_typed_fresh 121 || rc=$?; assert_eq "1" "$rc" "a bad AFD_TYPED_MAX_AGE falls back to 120"
    unset AFD_TYPED_MAX_AGE
}
run_test "fresh: acknowledged within AFD_TYPED_MAX_AGE (120 s) or not at all (review F3)" test_typed_fresh_cap

test_typed_target_ok() {
    setup_env
    sent_notif 5000 "[proj-a] Approve the deploy?"; sent_notif 5001 "Approve? (no tag)"
    local rc
    rc=0; afd_typed_target_ok proj-a proj-a "" || rc=$?; assert_eq "0" "$rc" "@proj-a resolves to proj-a"
    rc=0; afd_typed_target_ok proj-a proj-b "" || rc=$?; assert_eq "1" "$rc" "@proj-b does not"
    assert_contains "$AFD_TYPED_REASON" "@proj-b" "with a reason naming the tag (got: $AFD_TYPED_REASON)"
    rc=0; afd_typed_target_ok proj-a nosuch "" || rc=$?; assert_eq "1" "$rc" "an unknown @tag does not"
    rc=0; afd_typed_target_ok proj-a "" 5000 || rc=$?; assert_eq "0" "$rc" "no tag, a Reply to [proj-a]'s row: ok"
    rc=0; afd_typed_target_ok proj-b "" 5000 || rc=$?; assert_eq "1" "$rc" "the same Reply for proj-b: not ok"
    assert_contains "$AFD_TYPED_REASON" "proj-a" "the reason names the origin's project (got: $AFD_TYPED_REASON)"
    rc=0; afd_typed_target_ok proj-a "" 5001 || rc=$?; assert_eq "1" "$rc" "a Reply to an untagged row: not ok (fail closed)"
    rc=0; afd_typed_target_ok proj-a "" 5999 || rc=$?; assert_eq "1" "$rc" "a Reply to a row the server does not have: not ok"
    rc=0; afd_typed_target_ok proj-a proj-b 5000 || rc=$?; assert_eq "1" "$rc" "an @tag wins over the Reply, as routing has it: @proj-b + a Reply to [proj-a] is not ok for proj-a"
    rc=0; afd_typed_target_ok proj-a "" "" || rc=$?; assert_eq "0" "$rc" "no tag, no Reply (bare): ok"
    rm -f "$HOME/afd-calls.log"
    rc=0; afd_typed_target_ok proj-a proj-a 5000 || rc=$?; assert_eq "0" "$rc" "a matching tag needs no fetch"
    assert_eq "" "$(calls)" "— none was made"
}
run_test "target: @tag → this project; else the Reply's origin [project] → this project; else bare — anything else is not ok (review F3)" test_typed_target_ok

test_typed_entry_and_vocabulary() {
    setup_env
    assert_eq "[2026-12-28 23:50] (persona: Bot) (late answer to your AFK question #3963) 1" "$(afd_typed_entry "2026-12-28 23:50" Bot "(late answer to your AFK question #3963)" 1)" "time, persona, labels, text"
    assert_eq "plain" "$(afd_typed_entry "" "" "" plain)" "nothing but the text when the rest is empty"
    assert_eq "[2026-12-28 23:50] x" "$(afd_typed_entry "2026-12-28 23:50" "" "" x)" "time only"
    assert_eq "(reply to #4390) yes" "$(afd_typed_entry "" "" "(reply to #4390)" yes)" "label only"
}
run_test "entry: [time] (persona: X) (label) text — empty parts omitted" test_typed_entry_and_vocabulary

test_typed_line_frames_like_the_stderr_wake() {
    setup_env
    local line; line=$(afd_typed_line alpha 3983 '[2026-12-28 23:50] (persona: Bot) (late answer to your AFK question #3963) 1' '[2026-12-28 23:52] second one')
    assert_eq "1" "$(grep -c . <<< "$line")" "exactly one line (got $(grep -c . <<< "$line"))"
    assert_contains "$line" "=== Telegram message(s) from the user for this project (" "the CFG-777 header, adapted"
    assert_contains "$line" "CFG-1800" "naming CFG-1800"
    assert_contains "$line" '(late answer to your AFK question #3963) 1' "the late-answer label and the answer"
    assert_contains "$line" " | [2026-12-28 23:52] second one" "the entries separated"
    assert_contains "$line" 'Reply via: afd notify all "[alpha] your reply" --channel telegram --reply-to 3983' "the reply hint with --reply-to"
    line=$(afd_typed_line alpha "" $'with\nnewline')
    assert_eq "1" "$(grep -c . <<< "$line")" "an entry with a newline still gives one line"
    assert_contains "$line" 'afd notify all "[alpha] your reply" --channel telegram ===' "no --reply-to without an id"
}
run_test "line: header, entries, reply hint — one line" test_typed_line_frames_like_the_stderr_wake

test_typed_line_never_starts_with_slash_or_bang() {
    setup_env
    local line
    line=$(afd_typed_line alpha 1 '/exit'); assert_eq "===" "${line:0:3}" "an entry that is a slash command: the line still starts with the frame (got: ${line:0:30})"
    line=$(afd_typed_line alpha 1 '!rm -rf /'); assert_eq "===" "${line:0:3}" "a shell line: the frame first"
    # the typer side refuses such a line outright, should one ever be built another way
    local rc=0; afd_typed_type 4242 "/exit" "words" || rc=$?
    assert_eq "3" "$rc" "a line starting with / is never typed: rc 3 (nothing typed)"
    assert_contains "$AFD_TYPED_REASON" "starts with" "with a reason (got: $AFD_TYPED_REASON)"
    rc=0; afd_typed_type 4242 "  !ls" "words" || rc=$?
    assert_eq "3" "$rc" "nor one starting with ! after spaces"
    assert_eq "" "$(typed)" "the typer was not called"
}
run_test "F6: the typed line never starts with / or ! — the frame leads, and the typer refuses such a line" test_typed_line_never_starts_with_slash_or_bang

test_typed_audit_line() {
    setup_env
    afd_typed_audit proj-a 4242 "3983,3984" 0 ""
    assert_contains "$(audit_log)" " typed-prompt project=proj-a pid=4242 ids=3983,3984 rc=0" "one line in ~/.claude/logs/afk.log (the AFK/afd log the hooks write): ids, project, target pid, rc (got: $(audit_log))"
    assert_eq "1" "$(grep -c . <<< "$(audit_log)")" "one line"
    afd_typed_audit proj-a 4242 3985 wake $'stale\nsecond line'
    assert_eq "2" "$(grep -c . <<< "$(audit_log)")" "a why with a newline is still one line"
    assert_contains "$(audit_log)" "ids=3985 rc=wake why=stale second line" "with the reason"
    [[ "$(audit_log)" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T ]] && ok=0 || ok=1
    assert_eq "0" "$ok" "timestamped like the other afk.log lines"
}
run_test "audit: afd_typed_audit writes one timestamped line per batch to the AFK/afd log (review F4)" test_typed_audit_line

# ── afd_typed_type: the typer's verdict ─────────────────────────────────────────────────────

test_typed_type_calls_the_typer_with_self_ordered_and_line() {
    setup_env
    local rc=0; afd_typed_type 4242 "=== the line ===" "his words" || rc=$?
    assert_eq "0" "$rc" "typed and taken: rc 0"
    assert_eq "4242 --self --ordered his words --line === the line ===" "$(typed)" "the typer got the pid, --self, --ordered <his words>, --line <the line> (got: $(typed))"
    assert_eq "" "$AFD_TYPED_REASON" "no reason on success"
    assert_eq "" "$(audit_log)" "without a project and ids (the lib called on its own) no audit line"
    rc=0; afd_typed_type 4242 "=== the line ===" "his words" proj-a "3983,3984" || rc=$?
    assert_contains "$(audit_log)" "typed-prompt project=proj-a pid=4242 ids=3983,3984 rc=0" "with them, the batch's audit line (review F4; got: $(audit_log))"
}
run_test "type: the typer is called once with --self, --ordered and --line; rc 0 = typed and taken; audited" test_typed_type_calls_the_typer_with_self_ordered_and_line

test_typed_type_busy_is_retried_then_refused() {
    setup_env
    echo 3 > "$HOME/nudge.rc"; echo "remote-session: not typed: pid 4242 is busy — only an idle session takes his line; a busy one reads its outbox at its next step" > "$HOME/nudge.err"
    local rc=0; afd_typed_type 4242 "line" "words" || rc=$?
    assert_eq "3" "$rc" "busy: rc 3"
    assert_eq "3" "$(grep -c . <<< "$(typed)")" "tried AFD_TYPED_BUSY_TRIES (3) times — the record can lag behind the Stop hook (got $(grep -c . <<< "$(typed)"))"
    assert_contains "$AFD_TYPED_REASON" "pid 4242 is busy" "the typer's reason, without the remote-session: prefix (got: $AFD_TYPED_REASON)"
    assert_not_contains "$AFD_TYPED_REASON" "remote-session:" "prefix stripped"
    rm -f "$HOME/nudge.log"; export AFD_TYPED_BUSY_TRIES=1
    rc=0; afd_typed_type 4242 "line" "words" || rc=$?
    assert_eq "1" "$(grep -c . <<< "$(typed)")" "AFD_TYPED_BUSY_TRIES=1: one try"
    unset AFD_TYPED_BUSY_TRIES
}
run_test "type: a busy refusal is retried 3 times, then rc 3 with the reason" test_typed_type_busy_is_retried_then_refused

test_typed_type_other_refusals_are_not_retried() {
    setup_env
    echo 3 > "$HOME/nudge.rc"; echo "remote-session: not typed: pid 4242's input box is not empty — the line waits in AFOS until the box is clear" > "$HOME/nudge.err"
    local rc=0; afd_typed_type 4242 "line" "words" || rc=$?
    assert_eq "3" "$rc" "a draft in the box: rc 3"
    assert_eq "1" "$(grep -c . <<< "$(typed)")" "no retry for a refusal that is not 'busy'"
    assert_contains "$AFD_TYPED_REASON" "input box is not empty" "with its reason"
    echo 4 > "$HOME/nudge.rc"; echo "remote-session: his line was typed into pid 4242 but Enter could not be delivered — press Enter there" > "$HOME/nudge.err"
    rc=0; afd_typed_type 4242 "line" "words" || rc=$?
    assert_eq "4" "$rc" "typed but not proven taken: rc 4"
    assert_contains "$AFD_TYPED_REASON" "Enter could not be delivered" "with the typer's reason"
    echo 2 > "$HOME/nudge.rc"; echo "remote-session: no live claude session has project 'x'" > "$HOME/nudge.err"
    rc=0; afd_typed_type 4242 "line" "words" || rc=$?
    assert_eq "3" "$rc" "a usage / no-session answer counts as nothing typed (rc 3)"
}
run_test "type: box not empty → rc 3 once; Enter failed → rc 4; usage → rc 3" test_typed_type_other_refusals_are_not_retried

test_typed_type_without_a_typer() {
    setup_env
    export AFD_NUDGE_SH="$HOME/missing-nudge.sh"
    local rc=0; afd_typed_type 4242 "line" "words" || rc=$?
    assert_eq "3" "$rc" "no typer: rc 3 (nothing typed, the stderr wake takes over)"
    assert_contains "$AFD_TYPED_REASON" "remote-session-nudge.sh" "the reason names the missing typer (got: $AFD_TYPED_REASON)"
    unset AFD_NUDGE_SH
    export CONFIG_REPO="$TEST_TMPDIR/repo"; mkdir -p "$CONFIG_REPO/setup/scripts"; : > "$CONFIG_REPO/sync.sh"
    cp "$HOME/nudge.sh" "$CONFIG_REPO/setup/scripts/remote-session-nudge.sh"; rm -f "$HOME/nudge.log"
    rc=0; afd_typed_type 4242 "line" "words" || rc=$?
    assert_eq "0" "$rc" "without AFD_NUDGE_SH the config repo's setup/scripts/remote-session-nudge.sh is the typer (rc $rc, reason: $AFD_TYPED_REASON)"
    assert_contains "$(typed)" "--line line" "and it was called"
    unset CONFIG_REPO
}
run_test "type: no typer → rc 3; the default typer is the config repo's remote-session-nudge.sh" test_typed_type_without_a_typer

test_typed_type_timeout_counts_as_unproven() {
    setup_env
    echo 2 > "$HOME/nudge.sleep"; export AFD_TYPED_TIMEOUT=1
    local rc=0; afd_typed_type 4242 "line" "words" || rc=$?
    assert_eq "4" "$rc" "a typer that does not answer in AFD_TYPED_TIMEOUT s: rc 4 — it may have typed (rc $rc)"
    assert_contains "$AFD_TYPED_REASON" "did not answer" "with a reason saying so (got: $AFD_TYPED_REASON)"
    unset AFD_TYPED_TIMEOUT
}
run_test "type: a hung typer is rc 4 (unproven), never a silent drop" test_typed_type_timeout_counts_as_unproven

# ── the real typer: afd_typed_type through remote-session-nudge.sh on a fixture session ────────
# lib-remote-session-fixture.sh (a_*: fixture /proc + session records) and the fake tmux of test-remote-session-nudge.sh:
# no real session, no real tmux server. Proves the argument contract — a pid target, --self, --ordered, --line — and that
# the whole line goes in as ONE bracketed paste (over RS_TEXT_LONG bytes) followed by Enter, taken (the box reads empty).
# Production shape (review F4): the hook runs UNDER the session it types into, so the typer's caller (rs_caller_pid, from
# RS_START_PID) IS the target pid — the typing gate is skipped (Q-TYPE-SELF) and writes no gate log; the hook's own audit
# line in the AFK/afd log is the record of the typing.
source "$(dirname "$0")/lib-remote-session-fixture.sh"
RULE="────────────────────────────────────────────────────────────────────────────────"
test_real_typer_contract() {
    setup_env
    a_setup
    N="$TEST_TMPDIR/n"; mkdir -p "$N" "$TEST_TMPDIR/msgs/.ask" "$TEST_TMPDIR/follow"
    cat > "$N/tmux" <<'T'
#!/usr/bin/env bash
echo "$*" >> "$N_LOG"
case "$1" in
  display) case "$*" in *pane_in_mode*) echo 0 ;; *) echo "/dev/pts/40" ;; esac ;;
  capture-pane) cat "$N_SCREEN" ;;
  load-buffer) cat > "$N_LOG.buffer" ;;
esac
exit 0
T
    chmod +x "$N/tmux"
    export N_LOG="$N/log" N_SCREEN="$N/screen" RS_TMUX="$N/tmux" RS_NUDGE_LINE_GAP=0 RS_NUDGE_PROOF_GAP=0 RS_NUDGE_PROOF_TRIES=1
    export AFD_MSG_DIR="$TEST_TMPDIR/msgs" SHUTDOWN_FOLLOW_DIR="$TEST_TMPDIR/follow" RS_GATE_LOG="$TEST_TMPDIR/gate.log"
    : > "$N_LOG"
    local pid; pid=$(a_spawn claude /dev/pts/40 /home/user/x claude)
    printf 'TMUX_PANE=%%7\0' > "$PROC/$pid/environ"
    printf '%s\n' "● done" "" "$RULE" "❯ " "$RULE" "  x [Opus] ▓░░ 21%" > "$N_SCREEN"
    export AFD_NUDGE_SH="$REPO_ROOT/setup/scripts/remote-session-nudge.sh"
    export RS_START_PID="$pid"   # the typer is launched from under the session it types into: caller == target (production shape)
    local line rc=0; line=$(afd_typed_line proj-a 3983 '[2026-12-28 23:50] (persona: Bot) (late answer to your AFK question #3963) 1')
    afd_typed_type "$pid" "$line" "1" proj-a 3983 || rc=$?
    assert_eq "0" "$rc" "the real typer takes the pid, --self, --ordered and --line and reports typed + taken (rc $rc, reason: $AFD_TYPED_REASON; tmux log: $(cat "$N_LOG"))"
    assert_eq "$line" "$(cat "$N_LOG.buffer" 2>/dev/null)" "the WHOLE line went in as one bracketed paste (load-buffer), byte for byte"
    assert_contains "$(cat "$N_LOG")" "paste-buffer -d -p" "pasted into the pane"
    assert_contains "$(cat "$N_LOG")" "send-keys -t %7 Enter" "then Enter"
    assert_eq "1" "$(grep -c '^send-keys' "$N_LOG")" "exactly one key write besides the paste (Enter) — no clear, nothing else"
    assert_not_contains "$(cat "$RS_GATE_LOG" 2>/dev/null)" "passed line" "caller == target: the typing gate is skipped (Q-TYPE-SELF) and logs no pass (gate log: $(cat "$RS_GATE_LOG" 2>/dev/null))"
    assert_contains "$(audit_log)" "typed-prompt project=proj-a pid=$pid ids=3983 rc=0" "so the hook's audit line in the AFK/afd log is the record of the typing (review F4; log: $(audit_log))"
    # the same session busy: the real typer refuses, nothing typed
    : > "$N_LOG"; printf '{"pid":%s,"sessionId":"sid-%s","status":"busy"}\n' "$pid" "$pid" > "$CC/sessions/$pid.json"
    export AFD_TYPED_BUSY_TRIES=1
    rc=0; afd_typed_type "$pid" "$line" "1" proj-a 3983 || rc=$?
    assert_eq "3" "$rc" "a busy record: rc 3 from the real typer (reason: $AFD_TYPED_REASON)"
    assert_eq "" "$(grep '^send-keys\|^paste-buffer' "$N_LOG" || true)" "and nothing typed"
    assert_contains "$AFD_TYPED_REASON" "is busy" "with the busy reason"
    assert_contains "$(audit_log)" "ids=3983 rc=3 why=" "the refusal is audited with its reason (log: $(audit_log))"
    unset N_LOG N_SCREEN RS_TMUX RS_NUDGE_LINE_GAP RS_NUDGE_PROOF_GAP RS_NUDGE_PROOF_TRIES SHUTDOWN_FOLLOW_DIR RS_GATE_LOG AFD_NUDGE_SH AFD_TYPED_BUSY_TRIES RS_START_PID
    a_teardown
}
run_test "real typer: remote-session-nudge.sh takes --self --ordered --line for a pid (caller == target) — one paste + Enter, taken, audited; busy → rc 3" test_real_typer_contract

# ── the real client: afd message --id against a stand-in server ─────────────────────────────

have_client() { command -v node >/dev/null 2>&1 && [[ -f "$CLIENT" ]]; }
stub_start() {
    mkdir -p "$TEST_TMPDIR/notifs"; cp "$HOME"/notifs/*.json "$TEST_TMPDIR/notifs/" 2>/dev/null
    python3 - "$TEST_TMPDIR" << 'PY' &
import http.server, json, os, sys
d = sys.argv[1]
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def send(self, code, body):
        b = json.dumps(body).encode()
        self.send_response(code); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def do_GET(self):
        with open(os.path.join(d, "stub.log"), "a") as f: f.write("%s %s %s\n" % (self.command, self.path, self.headers.get("Authorization")))
        if self.headers.get("Authorization") != "Bearer test-token": return self.send(401, {"error": "Unauthorized"})
        p = self.path.split("/")
        f = os.path.join(d, "notifs", (p[3] if len(p) == 4 else "none") + ".json")
        if p[1:3] == ["api", "notifications"] and os.path.isfile(f): return self.send(200, json.load(open(f)))
        self.send(404, {"error": "Notification not found"})
s = http.server.HTTPServer(("127.0.0.1", 0), H)
with open(os.path.join(d, "stub.port.tmp"), "w") as f: f.write(str(s.server_address[1]))
os.replace(os.path.join(d, "stub.port.tmp"), os.path.join(d, "stub.port"))
s.serve_forever()
PY
    STUB_PID=$!
    local i; for i in $(seq 1 100); do [[ -s "$TEST_TMPDIR/stub.port" ]] && break; sleep 0.05; done
    STUB_URL="http://127.0.0.1:$(cat "$TEST_TMPDIR/stub.port" 2>/dev/null)"
}
stub_stop() { [[ -n "${STUB_PID:-}" ]] && { kill "$STUB_PID" 2>/dev/null; wait "$STUB_PID" 2>/dev/null; }; STUB_PID=""; return 0; }

test_client_message_id_fetches_the_row() {
    have_client || { skip_test "node or afd/client/afd absent (the template)"; return 0; }
    setup_env
    tg_notif 3983 "@alpha 1" message telegram Bot '{"tg_date":"2026-12-28 23:50:00"}'
    stub_start
    local out rc=0; out=$(AFD_URL="$STUB_URL" AFD_TOKEN=test-token node "$CLIENT" message --id 3983 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq "0" "$rc" "afd message --id exits 0 (rc $rc, err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq "1" "$(grep -c . <<< "$out")" "one JSON line"
    assert_eq "3983" "$(field "$out" id)" "the row's id (out: $out)"
    assert_eq "@alpha 1" "$(field "$out" message)" "its text"
    assert_eq "telegram" "$(field "$out" source)" "its source — the shape check reads it"
    assert_contains "$(cat "$TEST_TMPDIR/stub.log" 2>/dev/null)" "GET /api/notifications/3983 Bearer test-token" "one GET by id with the token (stub log: $(cat "$TEST_TMPDIR/stub.log" 2>/dev/null))"
    assert_eq "1" "$(grep -c . "$TEST_TMPDIR/stub.log")" "and nothing else was asked of the server"
    rc=0; out=$(AFD_URL="$STUB_URL" AFD_TOKEN=test-token node "$CLIENT" message --id 4000 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq "4" "$rc" "no such id: exit 4 (rc $rc)"
    assert_contains "$(cat "$TEST_TMPDIR/err")" "no notification #4000" "saying so"
    rc=0; out=$(AFD_URL="$STUB_URL" AFD_TOKEN=test-token node "$CLIENT" message --id abc 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq "2" "$rc" "a bad id: exit 2 (rc $rc)"
    rc=0; out=$(AFD_URL="$STUB_URL" AFD_TOKEN=test-token node "$CLIENT" message 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq "2" "$rc" "no --id: exit 2 (rc $rc)"
    assert_eq "0" "$(grep -c 'notifications/abc\|notifications/$' "$TEST_TMPDIR/stub.log" || true)" "a bad or missing id never reaches the server"
    # the lib through the real client: a wrapper at the CLI path hands the env over
    printf '#!/usr/bin/env bash\nAFD_URL=%q AFD_TOKEN=test-token exec node %q "$@"\n' "$STUB_URL" "$CLIENT" > "$HOME/.local/bin/afd"; chmod +x "$HOME/.local/bin/afd"
    rc=0; out=$(afd_server_message 3983 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq "0" "$rc" "afd_server_message through the real client (rc $rc, err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq "@alpha 1" "$(field "$out" message)" "returns the server's text"
    assert_eq "@alpha 1" "$(afd_typed_text 3983 2>/dev/null)" "and afd_typed_text its one line"
    stub_stop
}
run_test "client: afd message --id = one GET by id, the row as JSON; 404 → 4, bad id → 2 before any request" test_client_message_id_fetches_the_row

test_client_lists_message_in_usage() {
    have_client || { skip_test "node or afd/client/afd absent (the template)"; return 0; }
    local u; u=$(node "$CLIENT" --help 2>&1)
    assert_contains "$u" "message --id <N>" "the usage lists message --id"
}
run_test "client: the usage lists message --id" test_client_lists_message_in_usage

suite_summary
