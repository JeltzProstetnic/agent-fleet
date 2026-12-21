#!/usr/bin/env bash
# lib-loop.sh — a self-restarting session behind `loop [limits]` / `loop off` (CFG-1257, "self caretaking
# without a caretaker"). Sourced by afk-deactivate.sh (§1d), context-budget.sh, afd-relay.sh, lib-afd-msg.sh
# (Telegram `loop off`), setup/scripts/loop.sh and loop-check.sh. Needs bash 4.2+, lib-care.sh (care_my_pid,
# care_paths, care_read, the log, CARE_DEFAULT_THRESHOLD) and lib-loop-match.sh beside it.
#
# State: one file per looping session, $LOOP_STATE_DIR/<claude pid> (default ~/.afd-loop.d), key=value lines —
# keyed by the claude pid because it survives cls → /clear while the session id does not; a new session id on
# that pid is the next round. Keys: state (active|ended) armed pid project cwd work (plan|backlog|items)
# threshold max (restarts, or -) until (epoch, or -) items (ids, or -) restarts round round_sid round_start
# round_head transcript round_offset cls_sid (LOOP_CLS_DUE given this round) reason verdict.
# Beside it: <pid>.rounds (one tab-separated line per round: round, sid, start, head, next task — read by
# loop-check.sh), kw.<sid> (the prompt was the `loop` keyword — cloud-routine-guard.sh blocks a Skill(loop)
# in that turn), off.<pid> (a `loop off` from Telegram, reported once on the owner's next turn), lock (flock).
# Every write holds the lock; a FAILED line says when it was not had. Transitions are logged to the AFK log as
# loop-armed | loop-round | loop-end. Fast path (no state dir entries, no loop command): pure bash.
# Stop conditions (LOOP_END): count (restarts used up, judged at the threshold — context-budget.sh), time
# (every turn), items done ([x]/[?], every turn), tokens (the active cswap account at its switch line, judged
# at a round start and at the threshold — never a switch), no work (declared with loop.sh no-work), loop off,
# and the model's own stuck judgement (loop.sh verdict end). The owner (Q-LOOP-STALL2): "two restarts with no commit
# and the same next task" is EVIDENCE loop-check.sh prints, never an automatic end.
# Knobs: LOOP_STATE_DIR, LOOP_STATUS_FILE (cswap status.json), LOOP_LOCK_WAIT, plus lib-care.sh's.

_LOOP_LIB_DIR="$(dirname "${BASH_SOURCE[0]}")"
declare -F care_my_pid >/dev/null || source "$_LOOP_LIB_DIR/lib-care.sh" 2>/dev/null || return 1
source "$_LOOP_LIB_DIR/lib-loop-match.sh" 2>/dev/null || return 1
LOOP_DOC="~/.claude/knowledge/session-care.md §Loop"
LOOP_LOCK_BUSY=76
_LOOP_KEYS="state armed pid project cwd work threshold max until items restarts round round_sid round_start round_head transcript round_offset cls_sid reason verdict"

loop_paths() {
    care_paths
    LOOP_D="${LOOP_STATE_DIR:-$HOME/.afd-loop.d}"
    LOOP_STATUS="${LOOP_STATUS_FILE:-$HOME/.local/state/cswap-fleet/status.json}"
}

# loop_read <pid> — the state into LOOP_<KEY> (upper-cased keys); 1 when there is none or no state line.
loop_read() {
    local k v f="$LOOP_D/$1"
    for k in $_LOOP_KEYS; do printf -v "LOOP_${k^^}" '%s' ""; done
    [[ -f "$f" ]] || return 1
    while IFS='=' read -r k v || [[ -n "$k" ]]; do
        [[ " $_LOOP_KEYS " == *" $k "* ]] && printf -v "LOOP_${k^^}" '%s' "$v"
    done < "$f" 2>/dev/null
    [[ "$LOOP_STATE" == active || "$LOOP_STATE" == ended ]]
}

# loop_write <pid> — the LOOP_<KEY> vars into the state file, atomically (temp + rename).
loop_write() {
    local k v tmp="$LOOP_D/$1.tmp.$$" out=""
    for k in $_LOOP_KEYS; do v="LOOP_${k^^}"; out+="$k=${!v}"$'\n'; done
    mkdir -p "$LOOP_D" 2>/dev/null
    if printf '%s' "$out" > "$tmp" 2>/dev/null && mv -f "$tmp" "$LOOP_D/$1" 2>/dev/null; then return 0; fi
    rm -f "$tmp" 2>/dev/null; return 1
}

# loop_locked <fn> [args…] — <fn> in this shell under $LOOP_D/lock (at most LOOP_LOCK_WAIT s, default 2);
# 76 without the lock or flock: loop state never changes unlocked.
loop_locked() {
    local fd rc=0 fl="${CARE_FLOCK:-flock}"
    command -v "$fl" >/dev/null 2>&1 || return "$LOOP_LOCK_BUSY"
    mkdir -p "$LOOP_D" 2>/dev/null || true
    { exec {fd}>>"$LOOP_D/lock"; } 2>/dev/null || return "$LOOP_LOCK_BUSY"
    if ! "$fl" -w "${LOOP_LOCK_WAIT:-2}" "$fd" 2>/dev/null; then exec {fd}>&-; return "$LOOP_LOCK_BUSY"; fi
    "$@" || rc=$?
    exec {fd}>&-
    return "$rc"
}

_loop_head() { git -C "${1:-.}" rev-parse HEAD 2>/dev/null || echo -; }
_loop_hhmm() { local t; printf -v t '%(%H:%M)T' "$1"; echo "$t"; }

# _loop_next_task <cwd> — the handover's next task as the round starts (next-session-task.md, task: true)
_loop_next_task() {
    local f="$1/next-session-task.md" t="" d=""
    [[ -f "$f" ]] || { echo -; return 0; }
    t=$(sed -n 's/^task:[[:space:]]*//p' "$f" 2>/dev/null | head -1)
    [[ "$t" == true ]] || { echo "none (task: ${t:-?})"; return 0; }
    d=$(sed -n 's/^description:[[:space:]]*//p' "$f" 2>/dev/null | head -1)
    echo "${d:--}"
}

# _loop_project_work <cwd> — the per-project setting (<cwd>/.claude/loop.conf, work=plan|backlog); plan by default
_loop_project_work() {
    local k v w=plan
    [[ -f "$1/.claude/loop.conf" ]] && while IFS='=' read -r k v; do
        [[ "$k" == work && ( "$v" == plan || "$v" == backlog ) ]] && w="$v"
    done < "$1/.claude/loop.conf" 2>/dev/null
    echo "$w"
}

_loop_work_text() {
    case "$1" in
        backlog) echo "the open backlog items by priority (${2:+$2 — }.claude/loop.conf work=backlog)" ;;
        items)   echo "the named items" ;;
        *)       echo "the current plan and its handover chain only (the project default; .claude/loop.conf work=backlog opts in to the next open backlog items)" ;;
    esac
}

# _loop_ends_text — "… restarts are used up, the time reaches HH:MM, ITEMS are done ([x] or [?]), …" from LOOP_*
_loop_ends_text() {
    local t=""
    [[ "$LOOP_MAX" == - ]] || t="$LOOP_MAX restarts are used up"
    [[ "$LOOP_UNTIL" == - ]] || t="${t:+$t, }the time reaches $(_loop_hhmm "$LOOP_UNTIL")"
    [[ "$LOOP_ITEMS" == - ]] || t="${t:+$t, }${LOOP_ITEMS// /, } are done ([x] or [?])"
    echo "${t:+$t, }work or the account's tokens run out, or you type loop off"
}

# _loop_left_text — what is left, for LOOP_ACTIVE
_loop_left_text() {
    local t="" n
    if [[ "$LOOP_MAX" == - ]]; then t="restarts unlimited"; else n=$(( LOOP_MAX - LOOP_RESTARTS )); t="$n restart(s) left of $LOOP_MAX"; fi
    [[ "$LOOP_UNTIL" == - ]] || t="$t; until $(_loop_hhmm "$LOOP_UNTIL")"
    if [[ "$LOOP_ITEMS" != - ]]; then LOOP_BACKLOG="$LOOP_CWD/backlog.md"; loop_items_state "$LOOP_ITEMS"; t="$t; items: $LOOP_ITEMS_TEXT"; fi
    echo "$t"
}

# _loop_care_note — under an active care shift that covers this session, restarts are the caretaker's
_loop_care_note() {
    local label
    care_read || return 0
    [[ "$CARE_STATE" == active && "$CARE_OWNER" != "$CARE_MY_PID" ]] || return 0
    label="${LOOP_CWD%/}"; label="${label##*/}"
    [[ -z "$CARE_SCOPE" || " $CARE_SCOPE " == *" $label "* ]] || return 0
    echo " Care is active and covers this session: its watch restarts you by cls past the care threshold once you are idle (CARETAKER_LIMIT tells you when; push your handover, then afx care ask restart) — no LOOP_CLS_DUE; the loop's own limits still end it."
}

# _loop_arm_locked <me> <sid> <cwd> <transcript> — a typed `loop …` (LOOP_NEW_* resolved), under the lock
_loop_arm_locked() {
    local me="$1" sid="$2" cwd="$3" tr="$4" now what=armed
    printf -v now '%(%s)T' -1
    care_my_pid
    if loop_read "$CARE_MY_PID" && [[ "$LOOP_STATE" == active ]]; then
        what=updated
    else
        LOOP_STATE=active LOOP_ARMED=$now LOOP_PID=$CARE_MY_PID LOOP_PROJECT=$me LOOP_CWD=$cwd LOOP_RESTARTS=0 LOOP_ROUND=1
        LOOP_ROUND_SID=$sid LOOP_ROUND_START=$now LOOP_ROUND_HEAD=$(_loop_head "$cwd") LOOP_TRANSCRIPT="${tr:--}"
        LOOP_ROUND_OFFSET=0; [[ -n "$tr" && -f "$tr" ]] && LOOP_ROUND_OFFSET=$(stat -c %s "$tr" 2>/dev/null || echo 0)
        LOOP_CLS_SID=- LOOP_REASON=- LOOP_VERDICT=-
        LOOP_THRESHOLD="$CARE_DEFAULT_THRESHOLD"
        rm -f "$LOOP_D/$CARE_MY_PID.rounds" "$LOOP_D/off.$CARE_MY_PID" 2>/dev/null
        printf '%s\t%s\t%s\t%s\t%s\n' 1 "$sid" "$now" "$LOOP_ROUND_HEAD" "$(_loop_next_task "$cwd")" >> "$LOOP_D/$CARE_MY_PID.rounds" 2>/dev/null
    fi
    LOOP_MAX="$LOOP_NEW_MAX" LOOP_UNTIL="$LOOP_NEW_UNTIL" LOOP_ITEMS="$LOOP_NEW_ITEMS"
    LOOP_WORK="${LOOP_NEW_WORK:-$(_loop_project_work "$cwd")}"
    loop_write "$CARE_MY_PID" || { echo "LOOP_ARMED: FAILED — $LOOP_D/$CARE_MY_PID could not be written; nothing loops."; return 0; }
    : > "$LOOP_D/kw.${sid//[^A-Za-z0-9_-]/_}" 2>/dev/null
    care_log "loop-$what by=hook project=$me pid=$CARE_MY_PID max=$LOOP_MAX until=$LOOP_UNTIL items=${LOOP_ITEMS// /,} work=$LOOP_WORK threshold=$LOOP_THRESHOLD"
    echo "LOOP_ARMED: this session ($me, pid $CARE_MY_PID) loops${what/updated/ — limits updated}: at $LOOP_THRESHOLD % context (or earlier, when the next piece of work would not fit below it) it runs the full cls itself, the watcher types /clear and startup, and it carries on from its handover; it ends when $(_loop_ends_text); work: $(_loop_work_text "$LOOP_WORK" "$me"). Before each restart judge from afx loop-check's evidence whether it is stuck (loop.sh verdict continue|end \"<why>\", and the reasoning into the handover). Under DND a decision only the user can make is parked, never defaulted. Type loop off to stop. Load $LOOP_DOC.$(_loop_care_note)"
}

# loop_end <pid> <key> <text> <by> — state=ended, logged; LOOP_END_LINE = the line for the model (not printed)
loop_end() {
    LOOP_STATE=ended LOOP_REASON="$2: $3"
    loop_write "$1" || true
    care_log "loop-end by=$4 project=$LOOP_PROJECT reason=$2 pid=$1 round=$LOOP_ROUND restarts=$LOOP_RESTARTS"
    LOOP_END_LINE="LOOP_END: $3. The loop is over: push the handover (keep its resume: line), send ONE Telegram line — afd notify all \"[$LOOP_PROJECT] loop ended: $2; parked decisions: <IDs or none>\" --channel telegram — then stay idle: no cls, no new work."
}

# loop_tokens_out — 0 when the active cswap account is at or past its switch line (never switches anything)
loop_tokens_out() {
    [[ -f "$LOOP_STATUS" ]] || return 1
    python3 -I - "$LOOP_STATUS" << 'PY' 2>/dev/null
import json, sys
d = json.load(open(sys.argv[1])); a = [x for x in d.get("accounts") or [] if x.get("active")]
a = a or [x for x in d.get("accounts") or [] if x.get("number") == d.get("activeAccountNumber")]
s = a[0]["usage"]["sevenDay"]; sys.exit(0 if float(s["pct"]) >= float(a[0].get("threshold") or 95) else 1)
PY
}

# _loop_stop_locked <sid> — time, items (every turn) and tokens (<new round> = 1) → loop_end; 0 when ended
_loop_stop_locked() {
    local now
    loop_read "$CARE_MY_PID" && [[ "$LOOP_STATE" == active ]] || return 1
    printf -v now '%(%s)T' -1
    if [[ "$LOOP_UNTIL" != - ]] && (( now >= LOOP_UNTIL )); then
        loop_end "$CARE_MY_PID" time "the time $(_loop_hhmm "$LOOP_UNTIL") was reached" hook; return 0; fi
    if [[ "$LOOP_ITEMS" != - ]]; then
        LOOP_BACKLOG="$LOOP_CWD/backlog.md"; loop_items_state "$LOOP_ITEMS"
        (( LOOP_ITEMS_OPEN > 0 )) || { loop_end "$CARE_MY_PID" items "the named items are done ($LOOP_ITEMS_TEXT)" hook; return 0; }
    fi
    if [[ "${1-}" == 1 ]] && loop_tokens_out; then
        loop_end "$CARE_MY_PID" tokens "the active account is at its switch line (tokens; never switch accounts yourself)" hook; return 0; fi
    return 1
}

# _loop_round_locked <sid> <transcript> — a new session id on this pid: the next round, recorded
_loop_round_locked() {
    local now
    loop_read "$CARE_MY_PID" && [[ "$LOOP_STATE" == active && "$LOOP_ROUND_SID" != "$1" ]] || return 1
    printf -v now '%(%s)T' -1
    LOOP_RESTARTS=$(( LOOP_RESTARTS + 1 )) LOOP_ROUND=$(( LOOP_ROUND + 1 )) LOOP_ROUND_SID="$1" LOOP_ROUND_START=$now
    LOOP_ROUND_HEAD=$(_loop_head "$LOOP_CWD") LOOP_CLS_SID=- LOOP_TRANSCRIPT="${2:-$LOOP_TRANSCRIPT}"
    LOOP_ROUND_OFFSET=0; [[ -n "$2" && -f "$2" ]] && LOOP_ROUND_OFFSET=$(stat -c %s "$2" 2>/dev/null || echo 0)
    loop_write "$CARE_MY_PID" || return 1
    printf '%s\t%s\t%s\t%s\t%s\n' "$LOOP_ROUND" "$1" "$now" "$LOOP_ROUND_HEAD" "$(_loop_next_task "$LOOP_CWD")" >> "$LOOP_D/$CARE_MY_PID.rounds" 2>/dev/null
    care_log "loop-round by=hook project=$LOOP_PROJECT pid=$CARE_MY_PID round=$LOOP_ROUND restarts=$LOOP_RESTARTS"
    echo "LOOP_ACTIVE: round $LOOP_ROUND (restart $LOOP_RESTARTS of ${LOOP_MAX/-/unlimited}; $(_loop_left_text)) — looping since $(_loop_hhmm "$LOOP_ARMED"); work: $(_loop_work_text "$LOOP_WORK" "$LOOP_PROJECT"); threshold $LOOP_THRESHOLD %. Carry on from your handover (HANDOFF / resume: line); before the next restart judge from afx loop-check's evidence whether the loop is stuck; type loop off to stop. $LOOP_DOC.$(_loop_care_note)"
}

# _loop_off_locked <by> <scope> — `loop off`: scope = my (this session's loop), all, or a project name
# (Telegram). LOOP_OFF_N = loops ended. Another session's loop gets a tombstone, reported on its next turn.
_loop_off_locked() {
    local by="$1" scope="$2" f p
    LOOP_OFF_N=0
    for f in "$LOOP_D"/[0-9]*; do
        [[ -f "$f" && "$f" != *.rounds && "$f" != *.tmp.* ]] || continue
        p="${f##*/}"; loop_read "$p" && [[ "$LOOP_STATE" == active ]] || continue
        case "$scope" in my) [[ "$p" == "$CARE_MY_PID" ]] || continue ;; all) ;; *) [[ "${LOOP_PROJECT,,}" == "${scope,,}" ]] || continue ;; esac
        loop_end "$p" "loop off" "loop off${by/hook/ (typed here)}" "$by"
        if [[ "$p" == "$CARE_MY_PID" && "$by" == hook ]]; then rm -f "$f" "$f.rounds" 2>/dev/null; echo "$LOOP_END_LINE"
        else echo "$by" > "$LOOP_D/off.$p" 2>/dev/null; fi
        LOOP_OFF_N=$(( LOOP_OFF_N + 1 ))
    done
    return 0
}

# loop_disarm <by> <scope> — see _loop_off_locked; prints the lines; LOOP_OFF_N (or "failed")
loop_disarm() {
    local rc=0
    loop_paths; care_my_pid; LOOP_OFF_N=0
    compgen -G "$LOOP_D/[0-9]*" >/dev/null || { [[ "$1" == hook ]] && echo "LOOP_OFF: no loop was active here; nothing changed."; return 0; }
    loop_locked _loop_off_locked "$1" "$2" || rc=$?
    if (( rc == LOOP_LOCK_BUSY )); then LOOP_OFF_N=failed; echo "LOOP_OFF: FAILED — the loop lock is busy (or flock is missing); nothing changed. Type loop off again."
    elif [[ "$1" == hook && "$LOOP_OFF_N" == 0 ]]; then echo "LOOP_OFF: no loop was active here; nothing changed."; fi
    return 0
}

# loop_on_prompt <prompt> <me> <sid> <cwd> <transcript> <synthetic-test-fn> — afk-deactivate.sh §1d
loop_on_prompt() {
    local prompt="${1-}" me="${2-}" sid="${3-}" cwd="${4-}" tr="${5-}" synth="${6-}" rc=0 by
    loop_paths
    loop_match "$prompt"
    if [[ -n "$LOOP_MATCH" && -n "$synth" ]] && declare -F "$synth" >/dev/null && "$synth"; then LOOP_MATCH=""; fi
    case "$LOOP_MATCH" in
        off) loop_disarm hook my; return 0 ;;
        arm) LOOP_BACKLOG="$cwd/backlog.md"
             if ! loop_resolve_words ${LOOP_WORDS[@]+"${LOOP_WORDS[@]}"}; then
                 # a malformed LIMIT is reported; a sentence after `loop` ("loop the loop") is no command: silent
                 loop_words_look_like_limits ${LOOP_WORDS[@]+"${LOOP_WORDS[@]}"} && echo "LOOP_ARMED: FAILED — $LOOP_ERR; nothing loops. Syntax: loop [<restarts 1-99>] [HH:MM] [PRJ-NN…] [plan|backlog] | loop off."
                 return 0
             fi
             loop_locked _loop_arm_locked "$me" "$sid" "$cwd" "$tr" || rc=$?
             (( rc != LOOP_LOCK_BUSY )) || echo "LOOP_ARMED: FAILED — the loop lock is busy (or flock is missing); nothing loops. Type loop again."
             return 0 ;;
    esac
    compgen -G "$LOOP_D/*" >/dev/null || return 0
    care_my_pid; [[ -n "$CARE_MY_PID" ]] || return 0
    rm -f "$LOOP_D/kw.${sid//[^A-Za-z0-9_-]/_}" 2>/dev/null
    if [[ -f "$LOOP_D/off.$CARE_MY_PID" ]]; then
        read -r by < "$LOOP_D/off.$CARE_MY_PID" 2>/dev/null; rm -f "$LOOP_D/off.$CARE_MY_PID" "$LOOP_D/$CARE_MY_PID" "$LOOP_D/$CARE_MY_PID.rounds" 2>/dev/null
        LOOP_PROJECT="$me"; loop_end "$CARE_MY_PID" "loop off" "loop off from ${by:-elsewhere}" "${by:-elsewhere}" 2>/dev/null; rm -f "$LOOP_D/$CARE_MY_PID" 2>/dev/null
        echo "$LOOP_END_LINE"; return 0
    fi
    _loop_sweep
    loop_read "$CARE_MY_PID" && [[ "$LOOP_STATE" == active ]] || return 0
    loop_locked _loop_round_locked "$sid" "$tr" && rc=1 || rc=0
    loop_locked _loop_stop_locked "$rc" && echo "$LOOP_END_LINE"
    return 0
}

# _loop_sweep — forget what no longer loops, so the machine's sessions get their pure-bash fast path back: this
# session's own ended loop (its LOOP_END was printed in the turn that ended it) and the files of claude pids
# that are gone (a session that exited without loop off). Pure bash; the rounds history goes with the state.
_loop_sweep() {
    local f p
    for f in "$LOOP_D"/[0-9]*; do
        [[ -f "$f" && "$f" != *.rounds && "$f" != *.tmp.* ]] || continue
        p="${f##*/}"
        if [[ "$p" == "$CARE_MY_PID" ]]; then loop_read "$p" && [[ "$LOOP_STATE" == ended ]] || continue
        else care_alive "$p" && continue; fi
        rm -f "$f" "$f.rounds" "$LOOP_D/off.$p" 2>/dev/null
    done
    return 0
}

# loop_active_here — 0 when this session's claude pid has an active loop (afd-relay.sh: park, never default)
loop_active_here() { loop_paths; compgen -G "$LOOP_D/[0-9]*" >/dev/null || return 1; care_my_pid; loop_read "$CARE_MY_PID" && [[ "$LOOP_STATE" == active ]]; }

# _loop_ctx_locked <sid> <pct> <under care 0|1> — the threshold logic, under the lock
_loop_ctx_locked() {
    loop_read "$CARE_MY_PID" && [[ "$LOOP_STATE" == active ]] || return 0
    LOOP_LOOPING=1
    (( $2 >= LOOP_THRESHOLD )) || return 0
    [[ "$LOOP_CLS_SID" != "$1" ]] || return 0
    if [[ "$LOOP_MAX" != - ]] && (( LOOP_RESTARTS >= LOOP_MAX )); then loop_end "$CARE_MY_PID" count "the $LOOP_MAX restarts are used up (context at $2 %)" hook; LOOP_CTX_LINE="$LOOP_END_LINE"; return 0; fi
    if loop_tokens_out; then loop_end "$CARE_MY_PID" tokens "the active account is at its switch line (tokens; never switch accounts yourself)" hook; LOOP_CTX_LINE="$LOOP_END_LINE"; return 0; fi
    (( $3 )) && return 0      # under care the hook's CARETAKER_LIMIT gives the limit and the caretaker's watch restarts (CFG-1638)
    LOOP_CLS_SID="$1"; loop_write "$CARE_MY_PID" || true
    LOOP_CTX_LINE="LOOP_CLS_DUE: context at $2 % (loop threshold $LOOP_THRESHOLD %, round $LOOP_ROUND; $(_loop_left_text)). Finish the step in flight, run afx loop-check and judge from its evidence whether this loop is stuck — continue, change approach, or end (loop.sh verdict continue|end \"<reasoning>\", the reasoning into the handover) — then run the FULL cls checklist with a resume: line in the handover and end on the completion line alone, with no summary; the watcher types /clear and startup, and round $(( LOOP_ROUND + 1 )) carries on. $LOOP_DOC."
}

# loop_ctx_check <sid> <pct> <under care 0|1> — context-budget.sh: LOOP_LOOPING=1 while this session loops
# (no CLS_DUE then), LOOP_CTX_LINE = LOOP_CLS_DUE once per round at the threshold, or the LOOP_END for count/tokens.
loop_ctx_check() {
    LOOP_LOOPING=0 LOOP_CTX_LINE=""
    loop_paths
    compgen -G "$LOOP_D/[0-9]*" >/dev/null || return 0
    care_my_pid; [[ -n "$CARE_MY_PID" && "${2-}" =~ ^[0-9]+$ ]] || return 0
    loop_locked _loop_ctx_locked "${1-}" "$2" "${3:-0}" || true
    return 0
}
