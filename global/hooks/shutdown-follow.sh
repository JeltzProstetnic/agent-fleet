#!/usr/bin/env bash
# shutdown-follow.sh — UserPromptSubmit hook: after a `cls` / `end` shutdown the follow-up command is
# typed into this session by itself (CFG-1043 cls → /clear [+ startup during care], CFG-1044 end → /exit).
#
# Arms whenever a REAL prompt holds `cls` or `end` as a word, anywhere, any case (Q-CLS-WHOLE): letters,
# digits, `_` and `-` are word characters, so `end-to-end`, `backend`, `cls_x` never arm and `the end.`
# does. A false arm is harmless — the watcher (setup/scripts/shutdown-follow.sh, launched detached) types
# nothing unless the transcript shows a turn that ENDED on "Shutdown complete" after this prompt. Any
# later real prompt cancels the pending watcher (Q-CLS-CANCEL); one with a keyword re-arms (new token,
# the old watcher stops). Harness-delivered turns — hand-backs, task notifications, scheduled fires
# (hook_prompt_is_synthetic, lib-hook-stdin.sh) — neither arm nor cancel.
# A line remote-session.sh typed itself (the caretaker's `cls`, a brief holding "end") carries a stamp
# left by its typing primitive (remote-session-follow-lib.sh: "<line>\n<epoch>\n<token>" at
# $DIR/stamp.<pid>): such a prompt cancels the pending watcher and never arms; one whose stamp carries the
# pending watcher's own token (its /clear, its `startup`) changes nothing. The stamp is consumed once;
# older than SHUTDOWN_FOLLOW_STAMP_TTL (3600 s: a line typed into a BUSY session is queued, and this hook
# fires only when the queued prompt runs) it is ignored.
#
# FAST: it runs on every Enter. The fast path — no keyword anywhere in the payload, no pending watcher
# for this pid — is pure bash. Prints NOTHING to stdout (stdout is model context); every event goes to
# $SHUTDOWN_FOLLOW_LOG. State: $SHUTDOWN_FOLLOW_DIR/<claude pid> = the pending watcher (6 lines: token,
# keyword(s), transcript, byte offset at arming, session id, epoch) — the watcher re-reads the token
# every poll and, with the record's status and session id, right before its clearing keys, its text and
# its Enter (sf_may_type), so cancellation never needs a kill (tmux kill-session does not stop a job here).
# The user's own /clear or /exit fires no prompt hook (a built-in command, knowledge/hook-behavior.md): the
# session id in the record is what tells the watcher the session was already cleared.
# Where no /proc can be read (macOS, a sandbox) no session pid is found and the hook exits 0 at once,
# silently: there is nothing to arm. The watcher itself stands down, log-only, on a machine with no way to
# type into the session (no tmux pane, no Konsole tab, not WSL).
# A shutdown the session starts ITSELF (no typed cls/end — the caretaker's self-restart) is armed by the sibling
# Stop hook, shutdown-follow-stop.sh (CFG-1201), on the completion turn; the paths, the pid walk and the arm
# (sf_arm) are shared through lib-shutdown-follow.sh.
# Env (tests): SHUTDOWN_FOLLOW_PID, SHUTDOWN_FOLLOW_PROC, SHUTDOWN_FOLLOW_SCRIPT, SHUTDOWN_FOLLOW_DIR,
# SHUTDOWN_FOLLOW_LOG.

INPUT=""
[[ -t 0 ]] || INPUT=$(timeout 2 cat 2>/dev/null)
[[ -n "$INPUT" ]] || exit 0

# DIR, PROC, LOG, WATCHER, sf_log, sf_claude_pid, sf_arm — pure bash, nothing runs at source time
source "$(dirname "${BASH_SOURCE[0]}")/lib-shutdown-follow.sh" 2>/dev/null || exit 0
TTL="${SHUTDOWN_FOLLOW_STAMP_TTL:-3600}"
CLS_RE='(^|[^[:alnum:]_-])[Cc][Ll][Ss]([^[:alnum:]_-]|$)'
END_RE='(^|[^[:alnum:]_-])[Ee][Nn][Dd]([^[:alnum:]_-]|$)'
# The pre-filter runs on the RAW payload, where a newline or tab is the two characters \n / \t: those
# count as a boundary before the word too (the decoded check above stays strict).
RAW_CLS_RE='(^|[^[:alnum:]_-]|\\[ntr])[Cc][Ll][Ss]([^[:alnum:]_-]|$)'
RAW_END_RE='(^|[^[:alnum:]_-]|\\[ntr])[Ee][Nn][Dd]([^[:alnum:]_-]|$)'

PID=$(sf_claude_pid) || exit 0
STATE="$DIR/$PID"

# Fast path: no pending watcher and no keyword anywhere in the raw payload → nothing to do.
[[ -e "$STATE" || "$INPUT" =~ $RAW_CLS_RE || "$INPUT" =~ $RAW_END_RE ]] || exit 0

source "$(dirname "${BASH_SOURCE[0]}")/lib-hook-stdin.sh" 2>/dev/null || exit 0
hook_prompt_is_synthetic "$INPUT" && exit 0   # a harness-delivered turn neither arms nor cancels
# _python3 (lib-portable.sh, CFG-1087): on native Windows a bare python3 can be the Microsoft Store
# stub; everywhere else it is python3, unchanged. Loaded here, past the pure-bash fast path.
source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

# The payload's fields, one python call: session id, transcript path, then the prompt (may span lines).
FIELDS=$(printf '%s' "$INPUT" | _python3 -I -c '
import json, sys
try: d = json.load(sys.stdin)
except Exception: d = {}
d = d if isinstance(d, dict) else {}
f = lambda k: d.get(k) if isinstance(d.get(k), str) else ""
sys.stdout.write(f("session_id").replace("\n", " ") + "\n" + f("transcript_path").replace("\n", " ") + "\n" + f("prompt") + ".")' 2>/dev/null) || exit 0
FIELDS="${FIELDS%.}"
SID="${FIELDS%%$'\n'*}"; REST="${FIELDS#*$'\n'}"
TRANSCRIPT="${REST%%$'\n'*}"; PROMPT="${REST#*$'\n'}"
[[ "$REST" == *$'\n'* ]] || PROMPT=""

# sf_trim <text> — without leading and trailing whitespace (for the stamp comparison)
sf_trim() { local t="$1"; t="${t#"${t%%[![:space:]]*}"}"; t="${t%"${t##*[![:space:]]}"}"; printf '%s' "$t"; }

sf_cancel() { [[ -e "$STATE" ]] || return 0; rm -f "$STATE" 2>/dev/null; sf_log "cancelled pending watcher ($1)"; }

# A fresh stamp for exactly this line: remote-session typed it. Consumed once. The trim runs only when the
# lengths are close (a stamped line is one short line; trimming a multi-megabyte prompt costs a second).
STAMP="$DIR/stamp.$PID"
if [[ -f "$STAMP" ]]; then
    { IFS= read -r s_line; IFS= read -r s_epoch; IFS= read -r s_token; } < "$STAMP" 2>/dev/null
    printf -v now '%(%s)T' -1
    if (( ${#PROMPT} <= ${#s_line} + 64 )) && [[ "$(sf_trim "$s_line")" == "$(sf_trim "$PROMPT")" && "$s_epoch" =~ ^[0-9]+$ ]] \
       && (( now - s_epoch <= TTL )); then
        rm -f "$STAMP" 2>/dev/null
        if [[ -n "$s_token" && -e "$STATE" && "$(head -n1 "$STATE" 2>/dev/null)" == "$s_token" ]]; then
            sf_log "own line of the pending watcher ($s_token): unchanged"
        else
            sf_cancel "the line was typed by remote-session"
        fi
        exit 0
    fi
fi

WORDS=""
[[ "$PROMPT" =~ $CLS_RE ]] && WORDS="cls"
[[ "$PROMPT" =~ $END_RE ]] && WORDS="${WORDS:+$WORDS }end"

sf_cancel "a new prompt"
[[ -n "$WORDS" ]] || exit 0

# CFG-1277: a live remote-session driver holds this pid's shutdown (driver.<pid>, written before its `end` / `cls`; the
# stamp above is consumed first) — it types the follow-up itself, so nothing is armed beside it, whoever typed this.
if sf_driver_live; then sf_log "NOT armed ($WORDS): a live remote-session driver (pid $RS_DRIVER_PID, $RS_DRIVER_ACTION) holds this pid's shutdown and types the follow-up itself"; exit 0; fi

# Arm (sf_arm, lib-shutdown-follow.sh): record the pending watcher from the transcript's size now — the turn this
# prompt starts lies after it — then launch the watcher detached.
OFFSET=0; [[ -n "$TRANSCRIPT" && -f "$TRANSCRIPT" ]] && OFFSET=$(stat -c %s "$TRANSCRIPT" 2>/dev/null || echo 0)
sf_arm "$WORDS" "$TRANSCRIPT" "$OFFSET" "$SID"
exit 0
