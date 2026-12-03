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
# after the Stop hooks return.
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
# s_turn <prompt> <final text> [tool result] — one turn as it stands at Stop time: the prompt row, a tool call and
# its result, the final text, no turn_duration; echoes the byte offset where the turn began
s_turn() { local at; at=$(t_size "$H_TR"); t_user "$H_TR" "$1"; t_tool "$H_TR"; t_result "$H_TR" "${3:-ok}"; t_text "$H_TR" "$2"; echo "$at"; }
s_done_turn() { s_turn "$1" "$2" >/dev/null; t_end "$H_TR"; }   # an earlier, ended turn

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

# ── rs_shutdown_stop_turn: the Stop hook's judge ──────────────────────────────
# The LAST turn, ended or still open (Claude Code writes the turn_duration row only after its Stop hooks return),
# and the byte where that turn began.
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
