#!/usr/bin/env bash
# Tests for setup/scripts/care-peer.sh + global/hooks/lib-care-peer.sh (CFG-1634 slice 2 A): the fleet-care-to-fleet-care
# channel. `in` (the receiving side, run by afos-remote.sh's care.peer verb) writes one message file per id, idempotently,
# and types or starts nothing; `out` writes the outbox file FIRST, then runs the hop (ssh from machines.json, or the
# CARE_PEER_RUNNER stand-in) and removes the outbox file only on a delivered answer; `retry` resends the outbox.
# Every case runs in a temp HOME with a fixture machines.json, a recording stand-in for the hop and, for the hop itself, a
# fake `ssh` on PATH: no ssh, no key, no network, no real ~/.afd-care.peer.d anywhere.
source "$(dirname "$0")/test-helpers.sh"

CP="$REPO_ROOT/setup/scripts/care-peer.sh"
LIB="$REPO_ROOT/global/hooks/lib-care-peer.sh"
AR="$REPO_ROOT/setup/scripts/afos-remote.sh"

suite_header "care-peer.sh + lib-care-peer.sh — the fleet-care-to-fleet-care channel (CFG-1634 S2 A)"

setup_env() {
    export HOME="$TEST_TMPDIR/home"
    mkdir -p "$HOME/.claude/logs" "$HOME/.config/afos" "$HOME/.ssh"
    unset CARE_PEER_DIR CARE_PEER_LOG CARE_PEER_RUNNER CARE_PEER_THIS CARE_PEER_MACHINES CARE_PEER_KEEP CARE_NOW
    cat > "$HOME/.config/afos/machines.json" << 'EOF'
{"this": "wsl", "start_default": "wsl", "machines": [{"id": "wsl", "label": "WSL"},
 {"id": "z8", "label": "Z8", "host": "z8", "user": "user", "key": "~/.ssh/afos_z8_ed25519"}]}
EOF
    PEER_D="$HOME/.afd-care.peer.d"; IN="$PEER_D/in"; OUTBOX="$PEER_D/out"; LOG="$HOME/.claude/logs/care-peer.log"
}
# runner — the stand-in for the hop: records "<machine> <verb>" and the body, answers the .answer file, exits .rc
runner() {
    export CARE_PEER_RUNNER="$TEST_TMPDIR/runner" RUNNER_REC="$TEST_TMPDIR/runner.calls" RUNNER_BODIES="$TEST_TMPDIR/runner.bodies"
    cat > "$CARE_PEER_RUNNER" << 'EOF'
#!/usr/bin/env bash
printf '%s %s\n' "$1" "$2" >> "$RUNNER_REC"
cat >> "$RUNNER_BODIES"; echo >> "$RUNNER_BODIES"
[[ -f "$CARE_PEER_RUNNER.answer" ]] && cat "$CARE_PEER_RUNNER.answer"
rc=0; [[ -f "$CARE_PEER_RUNNER.rc" ]] && rc=$(cat "$CARE_PEER_RUNNER.rc"); exit "$rc"
EOF
    chmod +x "$CARE_PEER_RUNNER"; answer_ok
}
answer_ok() { printf '{"ok": true, "rc": 0, "out": "{\\"ok\\": true, \\"id\\": \\"x\\"}\\n", "err": ""}\n' > "$CARE_PEER_RUNNER.answer"; rm -f "$CARE_PEER_RUNNER.rc"; }
answer_down() { : > "$CARE_PEER_RUNNER.answer"; echo 255 > "$CARE_PEER_RUNNER.rc"; }
answer_refused() { printf '{"ok": false, "error": "unknown verb"}\n' > "$CARE_PEER_RUNNER.answer"; echo 2 > "$CARE_PEER_RUNNER.rc"; }
calls() { cat "$RUNNER_REC" 2>/dev/null; }
ncalls() { local n; n=$(grep -c . "$RUNNER_REC" 2>/dev/null); echo "${n:-0}"; }
last_body() { grep . "$RUNNER_BODIES" 2>/dev/null | tail -1; }
run_cp() { RC=0; OUT=$(bash "$CP" "$@" 2>"$TEST_TMPDIR/err") || RC=$?; ERR=$(cat "$TEST_TMPDIR/err"); }
field() { python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(eval(sys.argv[2]))' "$1" "$2" 2>/dev/null; }
kv() { grep -s "^$2=" "$1" | cut -d= -f2-; }
in_files() { ls "$IN" 2>/dev/null | tr '\n' ' '; }
out_files() { ls "$OUTBOX" 2>/dev/null | tr '\n' ' '; }

# ── structure (CFG-171) ──────────────────────────────────────────────────────
test_structure() {
    local f lines longest
    for f in "$CP" "$LIB"; do
        lines=$(wc -l < "$f")
        assert_eq 1 "$(( lines < 400 ))" "$(basename "$f") under 400 lines (measured $lines)"
        longest=$(awk '/^[a-z_]+\(\) *\{/ { n = 0; name = $1 } n >= 0 { n++ } /^\}/ { if (n > max) { max = n; who = name }; n = -1 } END { print max " " who }' "$f")
        assert_eq 1 "$(( ${longest%% *} <= 52 ))" "$(basename "$f"): every function at most 50 body lines (longest: $longest)"
        bash -n "$f"; assert_eq 0 "$?" "$(basename "$f"): bash -n passes"
    done
    assert_eq 1 "$(( $(wc -l < "$0") < 800 ))" "this test file under 800 lines"
}
run_test "structure: both files under 400 lines, functions at most 50 lines, syntax ok" test_structure

# ── in: the receiving side ───────────────────────────────────────────────────
test_in_writes_once_and_idempotently() {
    setup_env
    run_cp in --kind note --id z8-1700000000-42 --from z8 --text "hello from the Z8"
    assert_eq 0 "$RC" "in: exit 0 (out: $OUT; err: $ERR)"
    assert_eq "True" "$(field "$OUT" 'd["ok"]')" "answers {ok: true, …} (out: $OUT)"
    assert_eq "z8-1700000000-42" "$(field "$OUT" 'd["id"]')" "… with the id"
    local f="$IN/z8-1700000000-42"
    assert_file_exists "$f" "the message file in/<id>, outside ~/.afd-care.d (in: $(in_files))"
    assert_eq "note|z8|hello from the Z8|z8-1700000000-42" "$(kv "$f" kind)|$(kv "$f" from)|$(kv "$f" text)|$(kv "$f" id)" "key=value lines kind, from, text, id"
    assert_eq 1 "$([[ "$(kv "$f" at)" =~ ^[0-9]+$ ]] && echo 1 || echo 0)" "at=<epoch> (at: $(kv "$f" at))"
    assert_eq "" "$(kv "$f" told)" "not told yet: the watch marks that"
    assert_file_not_exists "$HOME/.afd-care" "nothing armed, nothing typed, nothing started"
    assert_file_contains "$LOG" "in: note z8-1700000000-42 from=z8" "logged"
    local before; before=$(cat "$f")
    run_cp in --kind note --id z8-1700000000-42 --from z8 --text "hello from the Z8"
    assert_eq "0|True" "$RC|$(field "$OUT" 'd["ok"]')" "the same message under the same id again: ok (idempotent; out: $OUT)"
    assert_eq "$before" "$(cat "$f")" "the file is byte-identical"
    run_cp in --kind note --id z8-1700000000-42 --from z8 --text "a DIFFERENT message"
    assert_eq "2|False" "$RC|$(field "$OUT" 'd["ok"]')" "a different message under the same id is refused, exit 2 (out: $OUT)"
    assert_contains "$(field "$OUT" 'd["error"]')" "different message" "… saying why"
    assert_eq "$before" "$(cat "$f")" "and never overwrites the first"
    assert_eq "1" "$(ls "$IN" | wc -l)" "one file (in: $(in_files))"
}
run_test "in: writes in/<id> as key=value lines, answers {ok, id}; the same id again is idempotent, a different message under it is refused" test_in_writes_once_and_idempotently

test_in_fields_and_going_down() {
    setup_env
    run_cp in --kind down-ready --id z8-1-1 --from z8 --sessions "alpha bravo" --text "two sessions ended"
    assert_eq "0|alpha bravo" "$RC|$(kv "$IN/z8-1-1" sessions)" "sessions kept as given (out: $OUT; err: $ERR)"
    run_cp in --kind going-down --id z8-1-2 --from z8 --text "kernel update"
    assert_eq "2|False" "$RC|$(field "$OUT" 'd["ok"]')" "going-down without the user words is REFUSED (out: $OUT)"
    assert_file_not_exists "$IN/z8-1-2" "nothing written"
    run_cp in --kind going-down --id z8-1-2 --from z8 --text "kernel update" --ordered "   "
    assert_eq 2 "$RC" "… and with blank words too"
    run_cp in --kind going-down --id z8-1-2 --from z8 --text "kernel update" --ordered "reboot the z8 tonight"
    assert_eq "0|reboot the z8 tonight" "$RC|$(kv "$IN/z8-1-2" ordered)" "with the words it is taken and the words kept (out: $OUT)"
    assert_file_contains "$LOG" 'going-down z8-1-2 from=z8 ordered="reboot the z8 tonight"' "the words are logged like the gate logs them"
    run_cp in --kind note --id z8-1-3 --from z8 --text $'line one\nline two'
    assert_eq "line one line two" "$(kv "$IN/z8-1-3" text)" "a newline in the text becomes a space: one key=value line"
    assert_eq "111" "$(grep -c '^text=' "$IN/z8-1-3")$(grep -c '^kind=' "$IN/z8-1-3")$(grep -c '^from=' "$IN/z8-1-3")" "each key once"
}
run_test "in: sessions and the text are kept; going-down needs non-blank user words; a newline never splits a line" test_in_fields_and_going_down

test_in_refusals() {
    setup_env
    local line args
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        eval "args=($line)"
        run_cp in "${args[@]}"
        assert_eq 2 "$RC" "refused, exit 2: in $line (out: $OUT; err: $ERR)"
        assert_eq "False" "$(field "$OUT" 'd["ok"]')" "… as {ok: false, error} on stdout: in $line (out: $OUT)"
    done << 'EOF'
--kind reboot --id a-1 --from z8
--kind note --id ../a --from z8
--kind note --id a/b --from z8
--kind note --id -a --from z8
--kind note --id .hidden --from z8
--kind note --id "" --from z8
--kind note --id a-1 --from Z8
--kind note --id a-1 --from "z8 x"
--kind note --id a-1 --from z8@host
--kind note --id a-1
--kind note --from z8
--id a-1 --from z8
--kind note --id a-1 --from z8 --caretaker 4242
--kind note --id a-1 --from z8 --self
--kind note --id a-1 --from z8 --marker x
--kind note --id a-1 --from z8 --ordered
--kind note --id a-1 --from z8 extra
EOF
    run_cp in --kind note --id "$(printf 'a%.0s' {1..65})" --from z8
    assert_eq 2 "$RC" "an id over 64 characters is refused"
    assert_eq "" "$(in_files)" "nothing was written by any refusal (in: $(in_files))"
    run_cp in --kind note --id a-1 --from z8 --text "--caretaker 4242"
    assert_eq "0|--caretaker 4242" "$RC|$(kv "$IN/a-1" text)" "an option-shaped TEXT is data, kept verbatim (out: $OUT)"
}
run_test "in: a bad kind, id (path, hidden, option-shaped, over 64), from, a missing field or any option but the six is refused, nothing written" test_in_refusals

# ── out: the sending side ────────────────────────────────────────────────────
test_out_queues_then_sends() {
    setup_env; runner
    run_cp out z8 note --text "hello Z8"
    assert_eq 0 "$RC" "out: exit 0 (out: $OUT; err: $ERR)"
    assert_eq "True|z8" "$(field "$OUT" 'd["ok"]')|$(field "$OUT" 'd["to"]')" "answers {ok: true, id, to}"
    local id; id=$(field "$OUT" 'd["id"]')
    assert_eq 1 "$([[ "$id" =~ ^wsl-[0-9]+-[0-9]+$ ]] && echo 1 || echo 0)" "the id is <this machine>-<epoch>-<pid> (id: $id)"
    assert_eq "z8 care.peer" "$(calls)" "one hop to z8 with the care.peer verb (calls: $(calls))"
    assert_eq "note|$id|wsl|hello Z8" "$(field "$(last_body)" 'd["kind"]')|$(field "$(last_body)" 'd["id"]')|$(field "$(last_body)" 'd["from"]')|$(field "$(last_body)" 'd["text"]')" "the body: kind, id, from = this machine (machines.json's this), text (body: $(last_body))"
    assert_eq "['from', 'id', 'kind', 'text']" "$(field "$(last_body)" 'sorted(d)')" "and nothing else — no caretaker, self or marker field"
    assert_eq "" "$(out_files)" "delivered: the outbox file is gone (out: $(out_files))"
    assert_file_contains "$LOG" "sent: note $id to=z8" "logged"
}
run_test "out <machine> <kind> --text: one hop with the care.peer body (kind, id, from, text only), the outbox file removed on {ok: true}" test_out_queues_then_sends

test_out_unreachable_keeps_and_retry_resends() {
    setup_env; runner; answer_down
    run_cp out z8 going-down --text "kernel update" --ordered "reboot the z8 tonight"
    assert_eq 5 "$RC" "unreachable (ssh 255): exit 5 (out: $OUT; err: $ERR)"
    assert_eq "False" "$(field "$OUT" 'd["ok"]')" "… {ok: false, error}"
    assert_contains "$(field "$OUT" 'd["error"]')" "outbox" "… naming the outbox the message waits in"
    local id; id=$(field "$OUT" 'd["id"]')
    assert_file_exists "$OUTBOX/$id" "the outbox file was written BEFORE the hop and is kept (out: $(out_files))"
    assert_eq "z8|going-down|reboot the z8 tonight" "$(kv "$OUTBOX/$id" to)|$(kv "$OUTBOX/$id" kind)|$(kv "$OUTBOX/$id" ordered)" "to, kind and the words in it"
    assert_eq "reboot the z8 tonight" "$(field "$(last_body)" 'd["ordered"]')" "the body carried the words"
    assert_eq 1 "$(ncalls)" "one hop so far"
    run_cp retry
    assert_eq 5 "$RC" "retry while still unreachable: exit 5, kept (out: $OUT)"
    assert_eq 2 "$(ncalls)" "it tried once more"
    assert_file_exists "$OUTBOX/$id" "and kept the file"
    answer_ok
    run_cp retry
    assert_eq 0 "$RC" "retry once the machine answers: exit 0 (out: $OUT)"
    assert_eq "3|" "$(ncalls)|$(out_files)" "one more hop, the outbox empty"
    assert_eq "$id" "$(field "$(last_body)" 'd["id"]')" "resent under the SAME id (the receiver dedupes on it)"
    run_cp retry
    assert_eq "0|3" "$RC|$(ncalls)" "an empty outbox: nothing to do, no hop"
}
run_test "out while the machine is down keeps the outbox file (exit 5); retry resends it under the same id until delivered" test_out_unreachable_keeps_and_retry_resends

test_out_refused_is_final() {
    setup_env; runner; answer_refused
    run_cp out z8 note --text "x"
    assert_eq 3 "$RC" "the dispatcher there refused: exit 3 (out: $OUT)"
    local id; id=$(field "$OUT" 'd["id"]')
    assert_file_not_exists "$OUTBOX/$id" "not in the outbox any more"
    assert_file_exists "$OUTBOX/$id.refused" "kept as <id>.refused for the caretaker to read (out: $(out_files))"
    assert_contains "$(kv "$OUTBOX/$id.refused" error)" "unknown verb" "with the error"
    printf '{"ok": true, "rc": 2, "out": "{\\"ok\\": false, \\"error\\": \\"id x already carries a different message here\\"}\\n", "err": ""}\n' > "$CARE_PEER_RUNNER.answer"; rm -f "$CARE_PEER_RUNNER.rc"
    run_cp out z8 note --text "y"
    assert_eq 3 "$RC" "care-peer.sh in refused over there (envelope ok, rc 2): final too (out: $OUT)"
    assert_eq 2 "$(ls "$OUTBOX" | grep -c '\.refused$')" "two refused files (out: $(out_files))"
    answer_ok
    run_cp retry
    assert_eq "0|2" "$RC|$(ncalls)" "retry never resends a refused message (calls: $(calls))"
}
run_test "a refusal by the other side is final: the file becomes <id>.refused with the error, retry skips it" test_out_refused_is_final

test_out_refusals_here() {
    setup_env; runner
    run_cp out z8 going-down --text "kernel update"
    assert_eq "2|False" "$RC|$(field "$OUT" 'd["ok"]')" "going-down without --ordered: refused here, exit 2 (out: $OUT)"
    run_cp out z8 going-down --ordered "  "
    assert_eq 2 "$RC" "… blank words too"
    run_cp out z8 reboot
    assert_eq 2 "$RC" "an unknown kind (out: $OUT)"
    run_cp out Z8 note
    assert_eq 2 "$RC" "a machine that is not an id token (out: $OUT)"
    run_cp out z8 note --sessions '["alpha", "../x"]'
    assert_eq 2 "$RC" "--sessions with a label that is not a plain name (out: $OUT)"
    run_cp out z8 note --sessions 'alpha bravo'
    assert_eq 2 "$RC" "--sessions that is not a JSON list (out: $OUT)"
    run_cp out z8 note --caretaker 4242
    assert_eq 2 "$RC" "a --caretaker option (out: $OUT)"
    run_cp out z8
    assert_eq 2 "$RC" "no kind"
    assert_eq "0|" "$(ncalls)|$(out_files)" "no hop, nothing queued by any refusal (calls: $(calls); out: $(out_files))"
    unset CARE_PEER_RUNNER
    run_cp out nuc note --text x
    assert_eq 4 "$RC" "a machine missing from machines.json cannot be reached: exit 4, nothing queued (out: $OUT)"
    assert_eq "" "$(out_files)"
    rm -f "$HOME/.config/afos/machines.json"
    run_cp out z8 note --text x
    assert_eq 4 "$RC" "no machines.json: exit 4 (out: $OUT)"
}
run_test "out: a going-down without words, a bad kind, machine or sessions, a --caretaker, an unknown machine or no machines.json: nothing queued, no hop" test_out_refusals_here

test_out_sessions_list() {
    setup_env; runner
    run_cp out z8 bring-back --sessions '["alpha", "bravo"]'
    assert_eq 0 "$RC" "bring-back with a sessions list (out: $OUT; err: $ERR)"
    assert_eq "['alpha', 'bravo']" "$(field "$(last_body)" 'd["sessions"]')" "the body carries the list (body: $(last_body))"
    assert_eq "['from', 'id', 'kind', 'sessions']" "$(field "$(last_body)" 'sorted(d)')" "no empty text or ordered field"
    CARE_PEER_THIS=nuc run_cp out z8 note --text x
    assert_eq "nuc" "$(field "$(last_body)" 'd["from"]')" "CARE_PEER_THIS names this machine ahead of machines.json"
}
run_test "out --sessions <json list> travels as a list; CARE_PEER_THIS overrides this machine's id" test_out_sessions_list

# ── the hop itself: ssh from machines.json ───────────────────────────────────
test_hop_is_ssh_from_machines_json() {
    setup_env
    mkdir -p "$TEST_TMPDIR/bin"
    cat > "$TEST_TMPDIR/bin/ssh" << 'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$SSH_REC"; cat > "$SSH_REC.body"
printf '{"ok": true, "rc": 0, "out": "{\\"ok\\": true}", "err": ""}\n'
EOF
    chmod +x "$TEST_TMPDIR/bin/ssh"
    export SSH_REC="$TEST_TMPDIR/ssh.argv"
    RC=0; OUT=$(PATH="$TEST_TMPDIR/bin:$PATH" bash "$CP" out z8 note --text "over ssh" 2>"$TEST_TMPDIR/err") || RC=$?
    assert_eq 0 "$RC" "delivered through the fake ssh (out: $OUT; err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq "$(printf -- '-o\nBatchMode=yes\n-o\nConnectTimeout=3\n-o\nIdentitiesOnly=yes\n-i\n%s/.ssh/afos_z8_ed25519\nuser@z8\ncare.peer' "$HOME")" "$(cat "$SSH_REC")" "ssh argv as AFOS's machines.py builds it: BatchMode, 3 s connect, only the dedicated key, user@host, the verb alone"
    assert_eq "over ssh" "$(field "$(cat "$SSH_REC.body")" 'd["text"]')" "the body on ssh's stdin"
    assert_eq "" "$(out_files)" "outbox empty"
}
run_test "without CARE_PEER_RUNNER the hop is ssh with the machine's host, user and key from machines.json" test_hop_is_ssh_from_machines_json

test_loopback_through_the_dispatcher() {   # out → afos-remote.sh (care.peer) → in, on one box: the whole chain, no ssh
    setup_env
    local recv="$TEST_TMPDIR/receiver"
    export RECV="$recv" AR_PATH="$AR" CP_PATH="$CP"
    cat > "$TEST_TMPDIR/loop-runner" << 'EOF'
#!/usr/bin/env bash
SSH_ORIGINAL_COMMAND="$2" CARE_PEER_DIR="$RECV/.afd-care.peer.d" CARE_PEER_LOG="$RECV/care-peer.log" AFOS_REMOTE_CARE_PEER="$CP_PATH" AFOS_REMOTE_LOG="$RECV/afos-remote.log" bash "$AR_PATH"
EOF
    chmod +x "$TEST_TMPDIR/loop-runner"
    export CARE_PEER_RUNNER="$TEST_TMPDIR/loop-runner"
    run_cp out z8 restart-request --text "alpha pid 4242 is at 91 %" --sessions '["alpha"]'
    assert_eq 0 "$RC" "delivered through the real dispatcher into the real in (out: $OUT; err: $ERR)"
    local id; id=$(field "$OUT" 'd["id"]')
    assert_file_exists "$recv/.afd-care.peer.d/in/$id" "the receiver holds in/<id> (recv: $(ls "$recv/.afd-care.peer.d/in" 2>/dev/null))"
    assert_eq "restart-request|wsl|alpha|alpha pid 4242 is at 91 %" "$(kv "$recv/.afd-care.peer.d/in/$id" kind)|$(kv "$recv/.afd-care.peer.d/in/$id" from)|$(kv "$recv/.afd-care.peer.d/in/$id" sessions)|$(kv "$recv/.afd-care.peer.d/in/$id" text)" "with every field"
    assert_eq "" "$(out_files)" "the sender's outbox is empty"
    assert_file_contains "$recv/afos-remote.log" "verb=care.peer" "the dispatcher logged the call"
}
run_test "loopback: out → afos-remote.sh care.peer → in on one box delivers the message and clears the outbox" test_loopback_through_the_dispatcher

# ── the lib's watch side ─────────────────────────────────────────────────────
test_lib_events_once_with_told_mark() {
    setup_env
    run_cp in --kind note --id z8-1-1 --from z8 --text "hello"
    run_cp in --kind going-down --id z8-1-2 --from z8 --text "kernel update" --sessions "alpha bravo" --ordered "reboot the z8 tonight"
    run_cp in --kind lead-offer --id z8-1-3 --from z8
    local ev; ev='source "$1" && care_peer_events'
    RC=0; OUT=$(CARE_NOW=1797000000 bash -c "$ev" _ "$LIB" 2>"$TEST_TMPDIR/err") || RC=$?
    assert_eq 0 "$RC" "care_peer_events runs (err: $(cat "$TEST_TMPDIR/err"))"
    assert_eq "$(printf 'CARE_PEER_going-down_z8 z8-1-2 kernel update [sessions: alpha bravo] (ordered: reboot the z8 tonight)\nCARE_PEER_lead-offer_z8 z8-1-3\nCARE_PEER_note_z8 z8-1-1 hello')" "$(sort <<< "$OUT")" "one line per message: CARE_PEER_<kind>_<from> <id> <text> [sessions] (ordered) (out: $OUT)"
    assert_eq "1797000000" "$(kv "$IN/z8-1-1" told)" "each file is marked told=<now> (file: $(cat "$IN/z8-1-1"))"
    OUT=$(CARE_NOW=1797000120 bash -c "$ev" _ "$LIB" 2>&1)
    assert_eq "" "$OUT" "a second run prints nothing: the mark lives with the message, not in any shift's seen file (out: $OUT)"
    run_cp in --kind note --id z8-1-1 --from z8 --text "hello"
    OUT=$(CARE_NOW=1797000240 bash -c "$ev" _ "$LIB" 2>&1)
    assert_eq "|1797000000" "$OUT|$(kv "$IN/z8-1-1" told)" "the same message delivered again (a resend) stays told"
    OUT=$(CARE_NOW=$(( 1797000000 + 8 * 86400 )) bash -c "$ev" _ "$LIB" 2>&1)
    assert_eq "" "$(in_files)" "told messages older than CARE_PEER_KEEP (7 days) are pruned (in: $(in_files))"
}
run_test "lib: care_peer_events prints each received message once and marks told= in the file; told files are pruned after 7 days" test_lib_events_once_with_told_mark

suite_summary
