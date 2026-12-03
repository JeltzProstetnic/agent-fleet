#!/usr/bin/env bash
# shutdown-follow-stop.sh — Stop hook (CFG-1201): a shutdown the session ran WITHOUT a typed `cls` / `end` is
# followed by its /clear or /exit too. The UserPromptSubmit hook (shutdown-follow.sh) arms the watcher only when a
# real prompt holds one of the words; a shutdown the session starts itself — the caretaker's self-restart near the
# context limit (session-care.md §Failures 5), a `cls` decided after a harness-delivered turn — ended on "Shutdown
# complete. Next: /clear" with no watcher armed (2026-12-03 09:4x, agent-fleet: the user had to type /clear;
# the log's last entry was 2026-12-02 23:44). This hook runs at every turn end and arms the same watcher
# (setup/scripts/shutdown-follow.sh, through lib-shutdown-follow.sh's sf_arm) when the turn that just ended has
# the completion line as its final assistant text and no watcher is armed for this claude pid.
#   The judge is the watcher's own (rs_shutdown_stop_turn, remote-session-follow-lib.sh): the line inside a ```
#   fence or a > quote, inside a tool result, or mid-sentence never counts. Its "Next: /clear" / "Next: /exit"
#   hint picks the action, recorded as cls / end (the keyword the watcher falls back on); a completion without the
#   hint arms nothing, logged.
#   The arming offset is the byte where this turn began (its prompt row): the watcher judges the FIRST completed
#   turn after the offset, so it sees THIS turn as soon as Claude Code writes its turn_duration row. Measured
#   2026-12-03 (CC 2.1.280): that row — and stop_hook_summary — lands ~20 ms AFTER the Stop hooks return, so the
#   turn is judged here on its final text alone and the watcher waits for the row.
#   Whether the turn's prompt was typed or harness-delivered does not matter: the watcher's judge never asked (F5),
#   and the self-restart's prompt row IS a task notification.
#   A record already present and fresh (sf_record_fresh) — the prompt hook armed on the user's `cls` — means
#   nothing to do; a stale one (older than any watcher lives: a crashed watcher) is replaced.
# FAST, exit 0 always, nothing on stdout (stdout is model context). The common path — no "Shutdown complete" in
# the transcript's last SHUTDOWN_FOLLOW_TAIL bytes (64 KiB) — is one tail + grep, 2 ms measured, and logs nothing.
# Only then the pid walk, the judge (python over the last SHUTDOWN_FOLLOW_WINDOW bytes, 1 MiB: 19 ms measured on a
# 17.9 MB transcript) and the arm. The judge lib is read from the repo (SHUTDOWN_FOLLOW_LIB, default beside the
# watcher); a missing lib logs and arms nothing. Where no /proc can be read, no session pid is found: exit 0 at once.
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

# Fast path: the completion line is nowhere near the end of the transcript → not a shutdown turn.
tail -c "${SHUTDOWN_FOLLOW_TAIL:-65536}" "$TRANSCRIPT" 2>/dev/null | grep -qF 'Shutdown complete' || exit 0

source "$(dirname "${BASH_SOURCE[0]}")/lib-shutdown-follow.sh" 2>/dev/null || exit 0
SF_TAG=stop-hook
PID=$(sf_claude_pid) || exit 0
STATE="$DIR/$PID"

JUDGE="${SHUTDOWN_FOLLOW_LIB:-${WATCHER%/*}/remote-session-follow-lib.sh}"
source "$JUDGE" 2>/dev/null || { sf_log "cannot judge the turn: judge lib missing ($JUDGE)"; exit 0; }

# Not the session's own completion as the turn's final text → silence: a quoted line, a tool result.
OUT=$(rs_shutdown_stop_turn "$TRANSCRIPT" "${SHUTDOWN_FOLLOW_WINDOW:-}") || exit 0
OFFSET="${OUT%% *}"; HINT="${OUT##* }"
case "$HINT" in
    clear) WORDS=cls ;;
    exit)  WORDS=end ;;
    *)     sf_log "completion turn without a 'Next: /clear' or 'Next: /exit' hint — nothing to type, nothing armed"; exit 0 ;;
esac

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
