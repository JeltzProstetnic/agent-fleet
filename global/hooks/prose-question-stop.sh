#!/usr/bin/env bash
# prose-question-stop.sh — Stop hook (CFG-1776): a turn that ends with a question to the owner written as PROSE
# ("…should I apply it?", "tell me which…") while he is at AFOS or AFK is blocked ONCE, so the session asks it through
# AskUserQuestion instead. He reads questions in AFOS (the fleet's web console) or on Telegram (AFK) — only AskUserQuestion
# cards reach him there; a prose question at the console is lost (2026-12-25: six in one day across three sessions; the owner:
# "why are you asking at the console??? you should ask in afos").
#   The judge is setup/scripts/lib-prose-question.py (PROSE_QUESTION_LIB, default under CONFIG_REPO / ~/cfg-agent-fleet, as
#   shutdown-follow-stop.sh reads its judge): the detector over the turn's final text — the payload's last_assistant_message
#   (CC 2.1.280), else the transcript's last text — and the transcript's tail for the turn key, an AskUserQuestion in this turn
#   (then nothing is blocked: the question went where it belongs) and the channel of the last human word (the afos-lines tag,
#   the AFOS answer note, the wake word → AFOS). AFK is the flag ~/.afd-afk (lib-afd-mode.sh's). A subagent's stop
#   (agent_id in the payload) is never judged.
#   Once per turn: the state file $STATE_DIR/<session id> holds "<turn key> <epoch>"; a Stop of the same turn (the key the
#   judge computed from the last prompt row — this hook's own feedback row is not a prompt) passes. Belt and braces for a
#   feedback shape the judge does not know: stop_hook_active true within PROSE_QUESTION_GUARD s (300) of this session's last
#   block passes too. No loops.
#   Block = exit 2 with the one-line reason on stderr (the Stop-hook convention safe-run.sh passes through). Everything else
#   exit 0 and silent; a missing or crashing judge fails open (logged). FAST on the common path — pure bash: no payload, a
#   subagent, no transcript, no "?" and no marker phrase in the payload's text, or neither AFK nor any AFOS trace in the
#   transcript's tail (one tail + grep) → exit 0 before python runs.
#   Optional second check (OFF; PROSE_QUESTION_CARE_WARN=1): care mode burn (~/.afd-care.mode, lib-care-mode.sh) and the turn
#   ends with 0 running agents or tasks (the payload's background_tasks is []) and 0 jobs (gpi ops that are not services) →
#   ONE stderr warning, exit 0, never a block. NOTE: on exit 0 safe-run.sh discards stderr, so through it the warning reaches
#   only the log; it shows on stderr in a direct run (tests) — the brief asked for stderr, the log keeps the record.
# Env (tests): PROSE_QUESTION_LIB, PROSE_QUESTION_STATE_DIR, PROSE_QUESTION_LOG, PROSE_QUESTION_WINDOW, PROSE_QUESTION_GUARD,
#              PROSE_QUESTION_CARE_WARN, CARE_MODE_FILE, GPI_STATE, AFOS_WAKE_WORD.

source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

INPUT=""
[[ -t 0 ]] || INPUT=$(timeout 2 cat 2>/dev/null)
[[ -n "$INPUT" ]] || exit 0
case "$INPUT" in *'"agent_id"'*) exit 0 ;; esac   # a subagent's stop: its text goes to the main session, never to the owner

LIB="${PROSE_QUESTION_LIB:-${CONFIG_REPO:-$HOME/cfg-agent-fleet}/setup/scripts/lib-prose-question.py}"
LOG="${PROSE_QUESTION_LOG:-$HOME/.claude/logs/prose-question-stop.log}"
STATE_DIR="${PROSE_QUESTION_STATE_DIR:-$HOME/.local/state/prose-question-stop}"
WINDOW="${PROSE_QUESTION_WINDOW:-1048576}"
SID=nosession
[[ "$INPUT" =~ \"session_id\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]] && SID="${BASH_REMATCH[1]}"
pq_log() { mkdir -p "${LOG%/*}" 2>/dev/null; local t; printf -v t '%(%FT%T)T' -1; echo "$t sid=$SID $*" >> "$LOG" 2>/dev/null; }

# care_burn_idle_warn — the optional check: one stderr line, never a block (see header)
care_burn_idle_warn() {
    [[ "${PROSE_QUESTION_CARE_WARN:-0}" == 1 ]] || return 0
    local t rest gpi n=0
    { read -r t rest < "${CARE_MODE_FILE:-$HOME/.afd-care.mode}"; } 2>/dev/null || return 0
    [[ "$t" == burn ]] || return 0
    [[ "$INPUT" =~ \"background_tasks\"[[:space:]]*:[[:space:]]*\[[[:space:]]*\] ]] || return 0   # a task still runs, or an older CC
    gpi="${GPI_STATE:-$HOME/.claude/.gpi-state.json}"
    [[ -f "$gpi" ]] && n=$(_python3 -I -c 'import json,sys
try: ops = json.load(open(sys.argv[1])).get("ops") or {}
except Exception: ops = {}
ops = ops.values() if isinstance(ops, dict) else ops
print(sum(1 for o in ops if isinstance(o, dict) and o.get("kind") != "service"))' "$gpi" 2>/dev/null || echo 0)
    [[ "$n" == 0 ]] || return 0
    echo "CARE_BURN_IDLE (CFG-1776): care mode is burn and this turn ends with 0 running agents and 0 jobs — in burn mode leave work running (a builder, a job) before you stop." >&2
    pq_log "care-burn idle warning (0 agents, 0 jobs)"
}
care_burn_idle_warn

TRANSCRIPT=""
[[ "$INPUT" =~ \"transcript_path\"[[:space:]]*:[[:space:]]*\"([^\"\\]+)\" ]] && TRANSCRIPT="${BASH_REMATCH[1]}"
[[ -n "$TRANSCRIPT" && -f "$TRANSCRIPT" ]] || exit 0

# Fast path 1: the payload carries the turn's final text and it holds no "?" and no marker phrase → no question.
if [[ "$INPUT" == *'"last_assistant_message"'* && "$INPUT" != *'?'* ]] \
   && ! grep -qiE 'tell me|let me know|should i|shall i|want me to|do you want' <<< "$INPUT"; then
    exit 0
fi
# Fast path 2: not AFK and no trace of AFOS in the transcript's tail → the owner is at this console (or unknown): nothing to block.
AFK=0; [[ -f "$HOME/.afd-afk" ]] && AFK=1
if (( ! AFK )) && ! tail -c "$WINDOW" "$TRANSCRIPT" 2>/dev/null | grep -qF -e '=== AFOS from ' -e 'answered this question in AFOS' -e "\"${AFOS_WAKE_WORD:-afos}\""; then
    exit 0
fi

[[ -f "$LIB" ]] || { pq_log "judge failed: lib missing ($LIB) — nothing blocked"; exit 0; }
AFK_FLAG=(); (( AFK )) && AFK_FLAG=(--afk)
ERRF="${TMPDIR:-/tmp}/pq-err.$$"
VERDICT=$(printf '%s' "$INPUT" | PROSE_QUESTION_WINDOW="$WINDOW" _python3 -I "$LIB" judge "${AFK_FLAG[@]}" 2>"$ERRF") \
    || { pq_log "judge failed (exit $?): $(head -c 300 "$ERRF" 2>/dev/null | tr '\n' ' ') — nothing blocked"; rm -f "$ERRF"; exit 0; }
rm -f "$ERRF"
[[ "$VERDICT" =~ \"block\":[[:space:]]*true ]] || exit 0
KEY=none; [[ "$VERDICT" =~ \"key\":[[:space:]]*\"([^\"]+)\" ]] && KEY="${BASH_REMATCH[1]}"
HIT=""; [[ "$VERDICT" =~ \"hit\":[[:space:]]*\"((\\.|[^\"\\])*)\" ]] && HIT="${BASH_REMATCH[1]}"

# Once per turn (and the stop_hook_active guard) — the state file of this session.
STATE="$STATE_DIR/${SID//[^A-Za-z0-9_-]/_}"
REC_KEY=""; REC_AT=0
{ read -r REC_KEY REC_AT _ < "$STATE"; } 2>/dev/null
printf -v NOW '%(%s)T' -1
if [[ -n "$REC_KEY" && "$REC_KEY" == "$KEY" ]]; then
    pq_log "same turn ($KEY) already blocked — passing"; exit 0
fi
if [[ "$INPUT" =~ \"stop_hook_active\"[[:space:]]*:[[:space:]]*true && "$REC_AT" =~ ^[0-9]+$ ]] && (( NOW - REC_AT < ${PROSE_QUESTION_GUARD:-300} )); then
    pq_log "stop_hook_active within the guard of this session's last block ($(( NOW - REC_AT )) s) — passing"; exit 0
fi
mkdir -p "$STATE_DIR" 2>/dev/null && printf '%s %s\n' "$KEY" "$NOW" > "$STATE.tmp.$$" 2>/dev/null && mv -f "$STATE.tmp.$$" "$STATE" 2>/dev/null \
    || { rm -f "$STATE.tmp.$$" 2>/dev/null; pq_log "cannot record the block in $STATE — passing (a block that cannot be remembered could repeat)"; exit 0; }
pq_log "blocked turn $KEY (afk=$AFK, ${VERDICT//\"/})"
echo "prose-question-stop (CFG-1776): put that question in AskUserQuestion — the owner reads questions in AFOS/Telegram, not this console. Your last paragraph asked: ${HIT:0:300}" >&2
exit 2
