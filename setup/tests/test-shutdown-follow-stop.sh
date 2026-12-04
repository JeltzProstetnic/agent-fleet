#!/usr/bin/env bash
# Tests for CFG-1201 — a shutdown the session starts ITSELF is followed by its /clear or /exit too:
# global/hooks/shutdown-follow-stop.sh (Stop hook) arms the shutdown-follow watcher when the turn that just ended
# has "Shutdown complete. Next: …" as its final assistant text and no watcher is armed for the pid, and
# rs_shutdown_stop_turn (remote-session-follow-lib.sh) is its judge. Sibling of test-shutdown-follow.sh (the prompt
# hook and the watcher); the hook sandbox (h_setup & co., Layer H) and the transcript builders come from
# lib-remote-session-fixture.sh. The watcher is a recording stub; no real Claude Code session is ever touched.
# Why: 2026-12-03 09:4x (cfg-agent-fleet) the caretaker's self-restart ran the checklist with no typed cls and
# ended on "Shutdown complete. Next: /clear" — no watcher armed, the user had to type /clear himself.
# Transcripts are built as Claude Code has written them when a Stop hook runs (measured 2026-12-03, CC 2.1.280):
# the turn's rows up to its final text and NO turn_duration row yet — that row and stop_hook_summary land ~20 ms
# after the Stop hooks return. The final TEXT row is not guaranteed either (the live proof of 13:27 failed on
# exactly that: the hook ran, the tail held no completion, nothing was armed; a replay on the finished bytes armed),
# so the hook judges the Stop payload's own `last_assistant_message` (CC 2.1.280: the last assistant message's text
# blocks joined, trimmed, omitted when empty) when the field is there — s_stop_msg sends it, s_stop (no field) is
# the older Claude Code.
source "$(dirname "$0")/test-helpers.sh"
source "$(dirname "$0")/lib-remote-session-fixture.sh"

HOOK="$REPO_ROOT/global/hooks/shutdown-follow.sh"          # the prompt hook: h_prompt arms through it (the never-twice case)
STOP_HOOK="$REPO_ROOT/global/hooks/shutdown-follow-stop.sh"
SAFE_RUN="$REPO_ROOT/global/hooks/safe-run.sh"

suite_header "shutdown-follow-stop (CFG-1201: a shutdown the session started itself is followed too)"

# ── S: the Stop hook ──────────────────────────────────────────────────────────
# s_setup: h_setup's sandbox (fixed pid 4242, recording stub watcher) plus the judge lib from the repo (the hook
# reads it beside the watcher, which is a stub elsewhere here) and an empty transcript.
s_setup() {
    h_setup; export SHUTDOWN_FOLLOW_LIB="$REPO_ROOT/setup/scripts/remote-session-follow-lib.sh"; : > "$H_TR"
    source "$SHUTDOWN_FOLLOW_LIB"   # rs_shutdown_turn for the assertions (what the watcher judges from the record)
}
s_teardown() { unset SHUTDOWN_FOLLOW_LIB; h_teardown; }
# s_stop [transcript] [session id] — the Stop hook on Claude Code's Stop payload; OUT = stdout, RC = exit code
s_stop() {
    local json; json=$(python3 -c 'import json,sys
print(json.dumps({"hook_event_name": "Stop", "session_id": sys.argv[2], "transcript_path": sys.argv[1], "cwd": "/home/user/x", "stop_hook_active": False}))' "${1:-$H_TR}" "${2:-sess-h}")
    OUT=$(printf '%s' "$json" | bash "$STOP_HOOK" 2>"$TEST_TMPDIR/stop.err"); RC=$?
}
# s_stop_msg <last_assistant_message> [transcript] [session id] — the Stop payload as CC 2.1.280 sends it: the turn's
# final text in last_assistant_message (trimmed, as CC does), whether or not the transcript holds that row yet
s_stop_msg() {
    local json; json=$(python3 -c 'import json,sys
print(json.dumps({"hook_event_name": "Stop", "session_id": sys.argv[3], "transcript_path": sys.argv[2], "cwd": "/home/user/x",
                  "stop_hook_active": False, "last_assistant_message": sys.argv[1].strip(), "background_tasks": [], "session_crons": []}))' \
        "$1" "${2:-$H_TR}" "${3:-sess-h}")
    OUT=$(printf '%s' "$json" | bash "$STOP_HOOK" 2>"$TEST_TMPDIR/stop.err"); RC=$?
}
# s_turn <prompt> <final text> [tool result] — one turn as it stands at Stop time: the prompt row, a tool call and
# its result, the final text, no turn_duration; echoes the byte offset where the turn began
s_turn() { local at; at=$(t_size "$H_TR"); t_user "$H_TR" "$1"; t_tool "$H_TR"; t_result "$H_TR" "${3:-ok}"; t_text "$H_TR" "$2"; echo "$at"; }
s_done_turn() { s_turn "$1" "$2" >/dev/null; t_end "$H_TR"; }   # an earlier, ended turn
# s_open_turn <prompt> [tool result] — the turn as the 13:27 race left it at Stop time: the prompt row, a tool call and
# its result, and NOT yet the final text row; echoes the byte offset where the turn began
s_open_turn() { local at; at=$(t_size "$H_TR"); t_user "$H_TR" "$1"; t_tool "$H_TR"; t_result "$H_TR" "${2:-ok}"; echo "$at"; }

test_stop_arms_on_completion_turn() {
    s_setup; s_done_turn "hello" "Working on it."
    s_done_turn "end" "Shutdown complete. Next: /exit"   # an OLD completion before this turn: must not decide anything
    local at; at=$(s_turn "please wrap up now" $'**Repo:** pushed.\n\nShutdown complete. Next: /clear')
    s_stop
    assert_eq 0 "$RC" "exit 0"; assert_eq "" "$OUT" "nothing on stdout (it would become model context)"
    assert_file_exists "$H_STATE" "a pending watcher is recorded for the claude pid"
    assert_eq cls "$(h_state 2)" "Next: /clear → recorded as cls (the keyword the watcher falls back on)"
    assert_eq "$H_TR" "$(h_state 3)" "the transcript from the payload"
    assert_eq "$at" "$(h_state 4)" "the arming offset is where THIS turn began (byte $at), not the transcript's end"
    assert_eq sess-h "$(h_state 5)" "the session id"
    assert_success h_wait_launch; local tok; tok=$(h_state 1)
    assert_contains "$(cat "$H_LAUNCH")" "--pid 4242 --token $tok" "the watcher is launched for the pid with the fresh token"
    assert_file_contains "$SHUTDOWN_FOLLOW_LOG" "armed (cls)" "logged"
    t_end "$H_TR"   # the turn_duration row lands after the hook returned
    assert_eq clear "$(rs_shutdown_turn "$H_TR" "$(h_state 4)")" "from the recorded offset the watcher's judge finds THIS turn, with its own hint (not the old /exit)"
    s_teardown
}
run_test "stop hook: a turn ending on 'Shutdown complete. Next: /clear' arms the watcher once, offset = this turn's start" test_stop_arms_on_completion_turn

test_stop_exit_hint() {
    s_setup; s_turn "x" $'Handover written.\n\nShutdown complete. Next: /exit' >/dev/null; s_stop
    assert_eq end "$(h_state 2)" "Next: /exit → recorded as end"
    t_end "$H_TR"; assert_eq exit "$(rs_shutdown_turn "$H_TR" "$(h_state 4)")" "and the watcher's judge agrees from the recorded offset"
    s_teardown
}
run_test "stop hook: 'Next: /exit' → the exit action" test_stop_exit_hint

test_stop_never_arms_twice() {
    s_setup; h_prompt "cls"; assert_file_exists "$H_STATE"; local tok; tok=$(h_state 1); assert_success h_wait_launch; rm -f "$H_LAUNCH"
    s_turn "cls" "Shutdown complete. Next: /clear" >/dev/null; s_stop
    assert_eq 0 "$RC"; assert_eq "$tok" "$(h_state 1)" "the prompt hook's watcher stays, same token"
    assert_file_not_exists "$H_LAUNCH" "no second watcher launched"
    assert_file_contains "$SHUTDOWN_FOLLOW_LOG" "already armed" "logged"
    s_teardown
}
run_test "stop hook: a watcher the prompt hook armed (the typed cls) is never doubled" test_stop_never_arms_twice

test_stop_quoted_or_reported_line_never_arms() {
    s_setup; local txt
    for txt in $'The row reads:\n```\nShutdown complete. Next: /clear\n```\nShall I?' \
               $'You wrote:\n> Shutdown complete. Next: /exit\n\nbut nothing is done.' \
               'The checklist ends with the line "Shutdown complete. Next: /clear" — not there yet.'; do
        : > "$H_TR"; rm -f "$H_STATE" "$H_LAUNCH"; s_turn "q" "$txt" >/dev/null; s_stop
        assert_eq 0 "$RC"; assert_file_not_exists "$H_STATE" "a fenced, quoted or mid-sentence completion never arms ($(printf '%.30s' "$txt")...)"
    done
    : > "$H_TR"; s_turn "read the checklist" "Read it, starting the checklist." 'Step 9: say "Shutdown complete. Next: /clear"' >/dev/null; s_stop
    assert_file_not_exists "$H_STATE" "the line inside a tool result (the checklist just read) is not the session's own completion"
    assert_file_not_exists "$H_LAUNCH" "nothing launched"
    s_teardown
}
run_test "stop hook: the line in a fence, a > quote, mid-sentence or in a tool result never arms" test_stop_quoted_or_reported_line_never_arms

test_stop_without_completion_is_fast_and_silent() {
    s_setup; s_turn "hello" "Working on it." >/dev/null
    local s e; s=$(date +%s%N); s_stop; e=$(date +%s%N)
    assert_eq 0 "$RC" "exit 0"; assert_eq "" "$OUT" "nothing on stdout"; assert_eq "" "$(cat "$TEST_TMPDIR/stop.err")" "nothing on stderr"
    assert_file_not_exists "$H_STATE" "nothing armed"; assert_file_not_exists "$H_LAUNCH" "nothing launched"
    assert_file_not_exists "$SHUTDOWN_FOLLOW_LOG" "and no log line: an ordinary turn end is not an event"
    assert_eq 1 "$(( (e - s) / 1000000 < 1000 ))" "the common path returns in under a second (measured $(( (e - s) / 1000000 )) ms)"
    s_stop "$TEST_TMPDIR/missing.jsonl"; assert_eq 0 "$RC" "a transcript that does not exist: exit 0"; assert_file_not_exists "$H_STATE"
    OUT=$(printf '%s' '{"hook_event_name":"Stop","session_id":"sess-h","cwd":"/x"}' | bash "$STOP_HOOK" 2>/dev/null); RC=$?
    assert_eq 0 "$RC" "a payload without transcript_path: exit 0"; assert_eq "" "$OUT"
    s_teardown
}
run_test "stop hook: no completion line → exit 0 at once, nothing armed, launched or logged" test_stop_without_completion_is_fast_and_silent

# The bug's own shape (cfg-agent-fleet transcript d1f9f11a, 2026-12-03 09:4x): the turn's prompt row was a harness
# task notification (the care Monitor expiring), the session ran the shutdown by itself and ended on the completion
# line — no cls anywhere. The watcher's judge never asked where a turn came from (F5); neither does this hook.
test_stop_arms_after_a_harness_delivered_turn() {
    s_setup; local at
    at=$(s_turn $'<task-notification>\n<task-id>br29g8vne</task-id>\n<summary>Monitor event: "care watch"</summary>\n<event>[Monitor expired]</event>\n</task-notification>' \
                $'Context at 71 %: restarting myself as the care protocol says.\n\nShutdown complete. Next: /clear')
    s_stop
    assert_file_exists "$H_STATE" "armed: the prompt's origin does not matter, the session's own completion does"
    assert_eq cls "$(h_state 2)"; assert_eq "$at" "$(h_state 4)" "offset at the notification row"
    assert_success h_wait_launch
    s_teardown
}
run_test "stop hook: a self-started shutdown after a harness-delivered turn (the 2026-12-03 bug) is armed" test_stop_arms_after_a_harness_delivered_turn

test_stop_completion_without_hint_arms_nothing() {
    s_setup; s_turn "x" "Shutdown complete." >/dev/null; s_stop
    assert_eq 0 "$RC"; assert_file_not_exists "$H_STATE" "no Next: hint → nothing to type → nothing armed"
    assert_file_not_exists "$H_LAUNCH"; assert_file_contains "$SHUTDOWN_FOLLOW_LOG" "hint" "the log says why"
    s_teardown
}
run_test "stop hook: a completion without 'Next: /clear' or '/exit' arms nothing, logged" test_stop_completion_without_hint_arms_nothing

test_stop_stale_record_is_replaced() {
    s_setup; mkdir -p "$SHUTDOWN_FOLLOW_DIR"
    printf '%s\n%s\n%s\n%s\n%s\n%s\n' tok-old cls "$H_TR" 0 sess-old "$(( $(date +%s) - 7200 ))" > "$H_STATE"
    s_turn "x" "Shutdown complete. Next: /clear" >/dev/null; s_stop
    assert_neq tok-old "$(h_state 1)" "a record older than any watcher lives (a crashed watcher) is replaced"
    assert_success h_wait_launch; assert_file_contains "$SHUTDOWN_FOLLOW_LOG" "stale" "logged as stale"
    rm -f "$H_LAUNCH"; printf '%s\n%s\n%s\n%s\n%s\n%s\n' tok-fresh cls "$H_TR" 0 sess-h "$(date +%s)" > "$H_STATE"; s_stop
    assert_eq tok-fresh "$(h_state 1)" "a fresh record stays"; assert_file_not_exists "$H_LAUNCH" "and launches nothing"
    s_teardown
}
run_test "stop hook: a stale record (older than a watcher can live) is replaced, a fresh one kept" test_stop_stale_record_is_replaced

test_stop_without_proc_or_lib_degrades() {
    s_setup; unset SHUTDOWN_FOLLOW_PID; mkdir -p "$TEST_TMPDIR/noproc"
    s_turn "x" "Shutdown complete. Next: /clear" >/dev/null
    local json; json=$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"Stop","session_id":"sess-h","transcript_path":sys.argv[1],"cwd":"/x"}))' "$H_TR")
    OUT=$(printf '%s' "$json" | SHUTDOWN_FOLLOW_PROC="$TEST_TMPDIR/noproc" bash "$STOP_HOOK" 2>"$TEST_TMPDIR/stop.err"); RC=$?
    assert_eq 0 "$RC"; assert_eq "" "$OUT"; assert_eq "" "$(cat "$TEST_TMPDIR/stop.err")"
    assert_eq 0 "$(ls "$SHUTDOWN_FOLLOW_DIR" 2>/dev/null | grep -c .)" "no claude ancestor on the walk: nothing armed"
    assert_file_not_exists "$SHUTDOWN_FOLLOW_LOG" "and nothing logged"
    export SHUTDOWN_FOLLOW_PID=4242 SHUTDOWN_FOLLOW_LIB="$TEST_TMPDIR/no-such-lib.sh"; s_stop
    assert_eq 0 "$RC"; assert_file_not_exists "$H_STATE" "no judge lib: nothing armed"
    assert_file_contains "$SHUTDOWN_FOLLOW_LOG" "missing" "but the log says so (this turn WAS a candidate)"
    s_teardown
}
run_test "stop hook: no readable /proc → silent exit 0; a missing judge lib → nothing armed, logged" test_stop_without_proc_or_lib_degrades

test_stop_detaches_under_safe_run() {
    s_setup; cp "$STOP_HOOK" "$REPO_ROOT/global/hooks/lib-shutdown-follow.sh" "$HOME/.claude/hooks/"
    s_turn "x" "Shutdown complete. Next: /clear" >/dev/null; export H_SLEEP=3; local s e json
    json=$(python3 -c 'import json,sys; print(json.dumps({"hook_event_name":"Stop","session_id":"sess-h","transcript_path":sys.argv[1],"cwd":"/x"}))' "$H_TR")
    s=$(date +%s); OUT=$(printf '%s' "$json" | bash "$SAFE_RUN" shutdown-follow-stop.sh 2>&1); e=$(date +%s)
    assert_eq "" "$OUT" "nothing reaches the model through safe-run"
    assert_eq 1 "$(( e - s < 3 ))" "the hook returned before its watcher ended ($(( e - s )) s): the capture did not wait for it"
    local i; for i in $(seq 1 60); do [[ -f "$H_LAUNCH.done" ]] && break; sleep 0.1; done
    assert_file_exists "$H_LAUNCH.done" "the watcher outlived the hook"
    s_teardown
}
run_test "stop hook: through safe-run.sh the watcher is detached and the hook returns at once" test_stop_detaches_under_safe_run

test_stop_hook_registered_through_safe_run() {
    local cmds; cmds=$(python3 -c 'import json,sys
d = json.load(open(sys.argv[1]))
for g in d.get("hooks", {}).get("Stop", []):
    for h in g.get("hooks", []): print(h.get("command", ""))' "$REPO_ROOT/setup/config/settings.json")
    assert_contains "$cmds" "bash ~/.claude/hooks/safe-run.sh shutdown-follow-stop.sh" "the settings template registers the Stop hook through safe-run.sh"
    assert_not_contains "$cmds" "hooks/shutdown-follow-stop.sh" "and never as a direct bash call (the lockout invariant)"
}
run_test "stop hook: registered under Stop in the settings template, through safe-run.sh" test_stop_hook_registered_through_safe_run

# ── P: the Stop payload's own text — the 2026-12-03 13:27 race ───────────────────
# The live proof failed: the hook ran (21 ms, no error) and armed nothing, because the turn's final text row was
# not on disk yet when it read the transcript's tail. Claude Code 2.1.280 sends that text itself, as
# last_assistant_message; the hook judges it with the transcript judge's rules and takes only the OFFSET from the
# transcript — this turn's prompt row, which IS on disk at turn start.
test_stop_payload_arms_before_the_text_row_lands() {
    s_setup; s_done_turn "hello" "Working on it."
    s_done_turn "end" "Shutdown complete. Next: /exit"   # an OLD completion before this turn: must not decide anything
    local at size; at=$(s_open_turn "please wrap up now"); size=$(t_size "$H_TR")
    s_stop_msg $'**Repo:** pushed.\n\nShutdown complete. Next: /clear'
    assert_eq 0 "$RC" "exit 0"; assert_eq "" "$OUT" "nothing on stdout"; assert_eq "" "$(cat "$TEST_TMPDIR/stop.err")" "nothing on stderr"
    assert_eq "$size" "$(t_size "$H_TR")" "the transcript still lacks the final text row when the hook returns (the race, measured $size bytes)"
    assert_file_exists "$H_STATE" "armed from the payload's last_assistant_message although the transcript has no completion yet"
    assert_eq cls "$(h_state 2)" "Next: /clear → cls"; assert_eq "$H_TR" "$(h_state 3)"
    assert_eq "$at" "$(h_state 4)" "the arming offset is where THIS turn's prompt row begins (byte $at), found without the text row"
    assert_eq sess-h "$(h_state 5)" "the session id"
    assert_success h_wait_launch; local tok; tok=$(h_state 1)
    assert_contains "$(cat "$H_LAUNCH")" "--pid 4242 --token $tok" "the watcher is launched for the pid with the fresh token"
    assert_file_contains "$SHUTDOWN_FOLLOW_LOG" "armed (cls)" "logged"
    assert_file_contains "$SHUTDOWN_FOLLOW_LOG" "last_assistant_message" "and the log says the payload decided, the row being absent"
    assert_failure rs_shutdown_turn "$H_TR" "$at"   # the watcher's judge sees no completed turn yet: it keeps waiting
    t_text "$H_TR" $'**Repo:** pushed.\n\nShutdown complete. Next: /clear'; t_end "$H_TR"   # Claude Code catches up
    assert_eq clear "$(rs_shutdown_turn "$H_TR" "$at")" "once the text and turn_duration rows land, the watcher's judge finds THIS turn from the offset, with its own hint (not the old /exit)"
    : > "$H_TR"; rm -f "$H_STATE" "$H_LAUNCH"; at=$(s_open_turn "end"); s_stop_msg $'Handover written.\n\nShutdown complete. Next: /exit'
    assert_eq end "$(h_state 2)" "Next: /exit → end"; assert_eq "$at" "$(h_state 4)"
    s_teardown
}
run_test "stop hook: the payload's last_assistant_message is a completion, the transcript has the prompt row but not the text row yet → armed at this turn's offset (the 2026-12-03 13:27 race)" test_stop_payload_arms_before_the_text_row_lands

test_stop_payload_text_row_lands_while_the_hook_runs() {
    s_setup; local at w before after; at=$(s_open_turn "cls"); before=$(t_size "$H_TR")
    ( sleep 0.4; t_text "$H_TR" "Shutdown complete. Next: /clear"; t_end "$H_TR" ) & w=$!   # Claude Code, writing the rows late
    s_stop_msg "Shutdown complete. Next: /clear"; after=$(t_size "$H_TR")
    assert_eq 0 "$RC"; assert_file_exists "$H_STATE" "armed (the text row was $([[ "$after" == "$before" ]] && echo 'still in flight' || echo 'already down') when the hook returned)"
    assert_eq cls "$(h_state 2)"; assert_eq "$at" "$(h_state 4)" "offset = this turn's prompt row"
    assert_success h_wait_launch
    wait "$w"; assert_eq clear "$(rs_shutdown_turn "$H_TR" "$at")" "the watcher's judge finds the turn once the rows are down"
    s_teardown
}
run_test "stop hook: the final text row written by a background writer after the hook started → armed all the same" test_stop_payload_text_row_lands_while_the_hook_runs

test_stop_payload_quoted_or_mid_sentence_never_arms() {
    s_setup; local txt
    for txt in $'The row reads:\n```\nShutdown complete. Next: /clear\n```\nShall I?' \
               $'You wrote:\n> Shutdown complete. Next: /exit\n\nbut nothing is done.' \
               'The checklist ends with the line "Shutdown complete. Next: /clear" — not there yet.'; do
        : > "$H_TR"; rm -f "$H_STATE" "$H_LAUNCH"; s_open_turn "q" >/dev/null; s_stop_msg "$txt"
        assert_eq 0 "$RC"; assert_eq "" "$OUT"
        assert_file_not_exists "$H_STATE" "the payload's completion in a fence, a > quote or mid-sentence never arms ($(printf '%.30s' "$txt")...)"
        assert_file_not_exists "$H_LAUNCH" "nothing launched"
    done
    # the payload's text is an ordinary answer while the transcript's tail still holds an OLD completion: the payload
    # is this turn's text and decides — nothing armed, and nothing logged (not a shutdown turn)
    : > "$H_TR"; s_done_turn "end" "Shutdown complete. Next: /exit"; s_open_turn "and now?" >/dev/null; s_stop_msg "Noted, carrying on."
    assert_eq 0 "$RC"; assert_file_not_exists "$H_STATE" "an old completion in the tail does not make this turn one"
    assert_file_not_exists "$SHUTDOWN_FOLLOW_LOG" "and nothing logged"
    s_teardown
}
run_test "stop hook: the payload's line in a fence, a > quote or mid-sentence never arms; an old completion in the tail does not either" test_stop_payload_quoted_or_mid_sentence_never_arms

test_stop_payload_completion_without_hint_arms_nothing() {
    s_setup; s_open_turn "x" >/dev/null; s_stop_msg "Shutdown complete."
    assert_eq 0 "$RC"; assert_file_not_exists "$H_STATE" "no Next: hint in the payload → nothing to type → nothing armed"
    assert_file_not_exists "$H_LAUNCH"; assert_file_contains "$SHUTDOWN_FOLLOW_LOG" "hint" "the log says why"
    s_teardown
}
run_test "stop hook: the payload's completion without 'Next: /clear' or '/exit' arms nothing, logged" test_stop_payload_completion_without_hint_arms_nothing

test_stop_payload_never_arms_twice() {
    s_setup; h_prompt "cls"; assert_file_exists "$H_STATE"; local tok; tok=$(h_state 1); assert_success h_wait_launch; rm -f "$H_LAUNCH"
    s_open_turn "cls" >/dev/null; s_stop_msg "Shutdown complete. Next: /clear"
    assert_eq 0 "$RC"; assert_eq "$tok" "$(h_state 1)" "the prompt hook's fresh watcher stays, same token"
    assert_file_not_exists "$H_LAUNCH" "no second watcher launched"
    assert_file_contains "$SHUTDOWN_FOLLOW_LOG" "already armed" "logged"
    s_teardown
}
run_test "stop hook: with the payload too, a fresh record (the typed cls) is never doubled" test_stop_payload_never_arms_twice

test_stop_payload_without_completion_is_fast_and_silent() {
    s_setup; s_open_turn "hello" >/dev/null
    local s e; s=$(date +%s%N); s_stop_msg "Working on it."; e=$(date +%s%N)
    assert_eq 0 "$RC"; assert_eq "" "$OUT"; assert_eq "" "$(cat "$TEST_TMPDIR/stop.err")" "nothing on stderr"
    assert_file_not_exists "$H_STATE" "nothing armed"; assert_file_not_exists "$H_LAUNCH"
    assert_file_not_exists "$SHUTDOWN_FOLLOW_LOG" "no log line: an ordinary turn end is not an event"
    assert_eq 1 "$(( (e - s) / 1000000 < 1000 ))" "the common path returns in under a second (measured $(( (e - s) / 1000000 )) ms)"
    s_teardown
}
run_test "stop hook: a payload text without the completion line → exit 0 at once, nothing armed or logged" test_stop_payload_without_completion_is_fast_and_silent

# Without the field (an older Claude Code) the transcript decides exactly as before: the row there → armed; the row
# not there yet → silence. The race stays open there, and this test documents it.
test_stop_without_field_the_transcript_decides_as_before() {
    s_setup; local at; at=$(s_open_turn "cls"); s_stop
    assert_eq 0 "$RC"; assert_eq "" "$OUT"; assert_file_not_exists "$H_STATE" "no field, no text row yet: nothing armed (the older Claude Code's race)"
    assert_file_not_exists "$SHUTDOWN_FOLLOW_LOG" "and nothing logged"
    t_text "$H_TR" "Shutdown complete. Next: /clear"; s_stop
    assert_file_exists "$H_STATE" "no field, the row there: armed from the transcript as before"
    assert_eq cls "$(h_state 2)"; assert_eq "$at" "$(h_state 4)" "same offset"
    assert_success h_wait_launch
    s_teardown
}
run_test "stop hook: without last_assistant_message the transcript decides as before (row → armed, no row → silent)" test_stop_without_field_the_transcript_decides_as_before

# CFG-1277 (2026-12-04 09:52): the caretaker's relaunch typed `end` — stamped, so the prompt hook armed nothing — and THIS
# hook armed a watcher on the completion with no way to know a driver was waiting to type /exit itself; both typed it.
# The driver now holds driver.<pid> while it drives; this hook arms nothing while that driver lives.
test_stop_live_driver_arms_nothing() {
    s_setup; local drv; drv=$(x_sleeper); x_driver_marker 4242 "$drv" relaunch
    s_turn "end" $'Handover pushed.\n\nShutdown complete. Next: /exit' >/dev/null; s_stop_msg $'Handover pushed.\n\nShutdown complete. Next: /exit'
    assert_eq 0 "$RC" "exit 0"; assert_eq "" "$OUT" "nothing on stdout"
    assert_file_not_exists "$H_STATE" "nothing armed: the driver types the /exit"
    assert_file_not_exists "$H_LAUNCH" "no watcher launched"
    assert_file_contains "$SHUTDOWN_FOLLOW_LOG" "driver (pid $drv, relaunch)" "the log names the driver and its action"
    kill "$drv"; wait "$drv" 2>/dev/null
    s_stop_msg $'Handover pushed.\n\nShutdown complete. Next: /exit'
    assert_file_exists "$H_STATE" "the driver gone (its marker stale) → armed as before"
    assert_eq end "$(h_state 2)"; assert_success h_wait_launch
    assert_file_not_exists "$SHUTDOWN_FOLLOW_DIR/driver.4242" "the stale marker was removed"
    a_teardown; s_teardown
}
run_test "stop hook (CFG-1277): a completion while a live remote-session driver holds the shutdown → nothing armed, logged; the driver gone → armed" test_stop_live_driver_arms_nothing

# ── rs_shutdown_stop_turn: the Stop hook's judge ──────────────────────────────
# The LAST turn, ended or still open (Claude Code writes the turn_duration row only after its Stop hooks return),
# and the byte where that turn began. With a third argument — the Stop payload's own text — that text is judged as
# the turn's final text and only the offset is read from the transcript.
test_shutdown_stop_turn_with_given_text() {
    a_setup; local t="$TEST_TMPDIR/t.jsonl"; : > "$t"; local at
    t_user "$t" "cls"; t_text "$t" "Shutdown complete. Next: /exit"; t_end "$t"   # an older completion
    at=$(t_size "$t"); t_user "$t" "wrap up — ü"; t_tool "$t"; t_result "$t" "ok"   # the open turn, its text row not down yet
    assert_failure rs_shutdown_stop_turn "$t"   # from the transcript alone there is nothing to judge — the race's silent miss
    assert_eq "$at clear" "$(rs_shutdown_stop_turn "$t" "" $'Pushed.\n\nShutdown complete. Next: /clear')" "the given text judged as the turn's final text, the offset (bytes) from the transcript's prompt row"
    assert_eq "$at none" "$(rs_shutdown_stop_turn "$t" "" "Shutdown complete.")" "no hint → none"
    assert_failure rs_shutdown_stop_turn "$t" "" $'```\nShutdown complete. Next: /clear\n```'
    assert_failure rs_shutdown_stop_turn "$t" "" $'> Shutdown complete. Next: /clear'
    assert_failure rs_shutdown_stop_turn "$t" "" 'It will say "Shutdown complete. Next: /clear" later.'
    assert_failure rs_shutdown_stop_turn "$t" "" "Noted."
    # a text longer than one environment string may be (128 KiB, MAX_ARG_STRLEN): still judged — not passed as a value
    local big; big="$(printf 'line %0200d\n' $(seq 1 700))"$'\n'"Shutdown complete. Next: /clear"
    assert_eq "$at clear" "$(rs_shutdown_stop_turn "$t" "" "$big")" "a ${#big}-byte text (over the 128 KiB env limit) is judged all the same"
    t_text "$t" "Shutdown complete. Next: /clear"
    assert_eq "$at clear" "$(rs_shutdown_stop_turn "$t" "")" "an empty text = none given: the transcript's own row decides"
    assert_eq "$at exit" "$(rs_shutdown_stop_turn "$t" "" "Shutdown complete. Next: /exit")" "a text given is what Claude Code says the turn ended on — it wins over the row"
    t_end "$t"; assert_eq clear "$(rs_shutdown_turn "$t" "$at")" "and the watcher's judge, from that offset, finds exactly this turn once its turn_duration row is down"
    assert_failure rs_shutdown_stop_turn "$TEST_TMPDIR/missing.jsonl" "" "Shutdown complete. Next: /clear"   # no transcript, no offset
    a_teardown
}
run_test "rs_shutdown_stop_turn: a given text is judged by the same rules, the offset still comes from the transcript" test_shutdown_stop_turn_with_given_text

test_shutdown_stop_turn() {
    a_setup; local t="$TEST_TMPDIR/t.jsonl"; : > "$t"; local at
    t_user "$t" "cls"; t_text "$t" "Shutdown complete. Next: /exit"; t_end "$t"   # an older completion
    at=$(t_size "$t"); t_user "$t" "wrap up — ü"; t_tool "$t"; t_result "$t" "ok"; t_text "$t" $'Pushed.\n\nShutdown complete. Next: /clear'
    assert_eq "$at clear" "$(rs_shutdown_stop_turn "$t")" "the OPEN last turn (no turn_duration yet): its start byte and hint — bytes, not characters"
    t_end "$t"; assert_eq "$at clear" "$(rs_shutdown_stop_turn "$t")" "the same once the row landed"
    assert_eq clear "$(rs_shutdown_turn "$t" "$at")" "and the watcher's judge, from that offset, finds exactly this turn"
    t_user "$t" "thanks"; t_text "$t" "Noted."; t_end "$t"
    assert_failure rs_shutdown_stop_turn "$t"   # here the LAST turn decides: a later turn voids it (the watcher keeps first-after-offset)
    : > "$t"; t_user "$t" "x"; t_text "$t" "Shutdown complete. Next: /clear"; t_tool "$t"
    assert_failure rs_shutdown_stop_turn "$t"   # the line followed by a tool call is not the turn's final text
    : > "$t"; t_user "$t" "x"; t_text "$t" "Shutdown complete."
    assert_eq "0 none" "$(rs_shutdown_stop_turn "$t")" "no hint → none"
    assert_failure rs_shutdown_stop_turn "$TEST_TMPDIR/missing.jsonl"
    # a window shorter than the turn: the offset is the window's start (inside the turn, mid-row), and the watcher's
    # judge still finds the completion from there — a cut first row is skipped
    : > "$t"; t_user "$t" "x"; t_tool "$t"; t_result "$t" "$(printf '%0600d' 0)"; t_text "$t" "Shutdown complete. Next: /exit"; t_end "$t"
    local out off; out=$(rs_shutdown_stop_turn "$t" 300); off="${out%% *}"
    assert_eq exit "${out##* }" "the hint through a 300-byte window"
    assert_eq 1 "$(( off == $(t_size "$t") - 300 ))" "offset = the window's start when the prompt row lies outside it (got $off, size $(t_size "$t"))"
    assert_eq exit "$(rs_shutdown_turn "$t" "$off")" "the watcher's judge from that mid-turn offset still sees the completion"
    a_teardown
}
run_test "rs_shutdown_stop_turn: the last turn, open or ended, with its start byte and hint; a later turn or a tool call after the line voids it" test_shutdown_stop_turn

suite_summary
