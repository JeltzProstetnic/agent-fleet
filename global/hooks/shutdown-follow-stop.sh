#!/usr/bin/env bash
# shutdown-follow-stop.sh — Stop hook (CFG-1201): a shutdown the session ran WITHOUT a typed `cls` / `end` is
# followed by its /clear or /exit too. The UserPromptSubmit hook (shutdown-follow.sh) arms the watcher only when a
# real prompt holds one of the words; a shutdown the session starts itself — the caretaker's self-restart near the
# context limit (session-care.md §Failures 5), a `cls` decided after a harness-delivered turn — ended on "Shutdown
# complete. Next: /clear" with no watcher armed (2026-12-03 09:4x, agent-fleet: the user had to type /clear;
# the log's last entry was 2026-12-02 23:44). This hook runs at every turn end and arms the same watcher
# (setup/scripts/shutdown-follow.sh, through lib-shutdown-follow.sh's sf_arm) when the turn that just ended has
# the completion line as its final assistant text and no watcher is armed for this claude pid.
#   The turn's final text is the Stop payload's own `last_assistant_message` (CC 2.1.280: the last assistant
#   message's text blocks joined, trimmed; omitted when empty, absent on older versions) — the transcript's final
#   text row is NOT reliably on disk when the Stop hook runs: 2026-12-03 13:27 (the live proof) the hook ran, its
#   tail held no "Shutdown complete", it took the silent fast path and armed nothing, while a replay on the finished
#   bytes armed. Without the field the transcript's last text is judged as before (the race stays open there).
#   The judge is the watcher's own (rs_shutdown_stop_turn, remote-session-follow-lib.sh), the payload text passed
#   in: the line inside a ``` fence or a > quote, inside a tool result, or mid-sentence never counts. Its "Next:
#   /clear" / "Next: /exit" hint picks the action, recorded as cls / end (the keyword the watcher falls back on); a
#   completion without the hint arms nothing, logged.
#   The arming offset is the byte where this turn began (its prompt row, on disk at turn start — so it is found
#   whether or not the text row is): the watcher judges the FIRST completed turn after the offset, so it sees THIS
#   turn as soon as Claude Code writes its turn_duration row (rs_shutdown_turn counts a turn only at that row, so a
#   late text row is simply waited for, poll by poll). Measured 2026-12-03 (CC 2.1.280): that row — and
#   stop_hook_summary — lands ~20 ms AFTER the Stop hooks return.
#   Whether the turn's prompt was typed or harness-delivered does not matter: the watcher's judge never asked (F5),
#   and the self-restart's prompt row IS a task notification.
#   A record already present and fresh (sf_record_fresh) — the prompt hook armed on the user's `cls` — means
#   nothing to do; a stale one (older than any watcher lives: a crashed watcher) is replaced. A live remote-session
#   driver holding this pid's shutdown (driver.<pid>, CFG-1277) means nothing to do either: it types the follow-up.
# FAST, exit 0 always, nothing on stdout (stdout is model context). The common path — no "Shutdown complete" in
# the raw payload nor in the transcript's last SHUTDOWN_FOLLOW_TAIL bytes (64 KiB) — is one substring test and one
# tail + grep, 2 ms measured, and logs nothing. Only then the pid walk, the payload's field (python: the text is an
# escaped multi-line JSON string, no regex reads it), the judge (python over the last SHUTDOWN_FOLLOW_WINDOW bytes,
# 1 MiB: 19 ms measured on a 17.9 MB transcript) and the arm. The judge lib is read from the repo
# (SHUTDOWN_FOLLOW_LIB, default beside the watcher); a missing lib logs and arms nothing. Where no /proc can be
# read, no session pid is found: exit 0 at once.
# Env (tests): SHUTDOWN_FOLLOW_PID, SHUTDOWN_FOLLOW_PROC, SHUTDOWN_FOLLOW_SCRIPT, SHUTDOWN_FOLLOW_DIR,
# SHUTDOWN_FOLLOW_LOG, SHUTDOWN_FOLLOW_LIB, SHUTDOWN_FOLLOW_TAIL, SHUTDOWN_FOLLOW_WINDOW.

INPUT=""
[[ -t 0 ]] || INPUT=$(timeout 2 cat 2>/dev/null)
[[ -n "$INPUT" ]] || exit 0

# The transcript path, read in bash (a Claude Code transcript path holds no quote or backslash; one that does is
# not judged). No path, or no file yet → nothing to judge.
TRANSCRIPT=""
[[ "$INPUT" =~ \"transcript_path\"[[:space:]]*:[[:space:]]*\"([^\"\\]+)\" ]] && TRANSCRIPT="${BASH_REMATCH[1]}"
[[ -n "$TRANSCRIPT" && -f "$TRANSCRIPT" ]] || exit 0

# Fast path: the completion line neither in the payload (its last_assistant_message) nor near the end of the
# transcript (older Claude Code, no field) → not a shutdown turn.
if [[ "$INPUT" != *'Shutdown complete'* ]]; then
    tail -c "${SHUTDOWN_FOLLOW_TAIL:-65536}" "$TRANSCRIPT" 2>/dev/null | grep -qF 'Shutdown complete' || exit 0
fi

source "$(dirname "${BASH_SOURCE[0]}")/lib-shutdown-follow.sh" 2>/dev/null || exit 0
SF_TAG=stop-hook
PID=$(sf_claude_pid) || exit 0
STATE="$DIR/$PID"

JUDGE="${SHUTDOWN_FOLLOW_LIB:-${WATCHER%/*}/remote-session-follow-lib.sh}"
source "$JUDGE" 2>/dev/null || { sf_log "cannot judge the turn: judge lib missing ($JUDGE)"; exit 0; }

# The turn's final text as Claude Code reports it (empty: field absent or empty → the transcript's text is judged).
TEXT=""
{ TEXT=$(printf '%s' "$INPUT" | python3 -I -c 'import json,sys
try: t = json.load(sys.stdin).get("last_assistant_message")
except Exception: t = None
sys.stdout.write(t if isinstance(t, str) else "")'); } 2>/dev/null

# Not the session's own completion as the turn's final text → silence: a quoted line, a tool result.
OUT=$(rs_shutdown_stop_turn "$TRANSCRIPT" "${SHUTDOWN_FOLLOW_WINDOW:-}" "$TEXT") || exit 0
OFFSET="${OUT%% *}"; HINT="${OUT##* }"
case "$HINT" in
    clear) WORDS=cls ;;
    exit)  WORDS=end ;;
    *)     sf_log "completion turn without a 'Next: /clear' or 'Next: /exit' hint — nothing to type, nothing armed"; exit 0 ;;
esac
# The race, when it happened, on record: the transcript alone (the judge without the payload text) says otherwise.
if [[ -n "$TEXT" && "$(rs_shutdown_stop_turn "$TRANSCRIPT" "${SHUTDOWN_FOLLOW_WINDOW:-}")" != "$OUT" ]]; then
    sf_log "completion turn ($WORDS): the transcript alone would not arm — its final text row is not down yet (the 2026-12-03 race); judged from the payload's last_assistant_message"
fi

# CFG-1277: a live remote-session driver (end-exit / cls-restart / relaunch) holds this pid's shutdown — it typed the
# `end` / `cls` (stamped, so the prompt hook armed nothing) and types the follow-up itself; arming here doubled the
# /exit on 2026-12-04 09:52 (`/exit/exit` went out as a message). Nothing is armed while that driver lives.
if sf_driver_live; then
    sf_log "completion turn ($WORDS): a live remote-session driver (pid $RS_DRIVER_PID, $RS_DRIVER_ACTION) holds this shutdown and types the follow-up itself — nothing armed"; exit 0
fi

if [[ -e "$STATE" ]]; then
    if sf_record_fresh "$STATE"; then
        TOKEN=""; { read -r TOKEN < "$STATE"; } 2>/dev/null
        sf_log "completion turn ($WORDS): a watcher is already armed (token $TOKEN) — nothing to do"; exit 0
    fi
    sf_log "completion turn ($WORDS): the record in $STATE is stale (older than any watcher lives) — replacing it"
fi

SID=""
[[ "$INPUT" =~ \"session_id\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]] && SID="${BASH_REMATCH[1]}"
sf_arm "$WORDS" "$TRANSCRIPT" "$OFFSET" "$SID"
exit 0
