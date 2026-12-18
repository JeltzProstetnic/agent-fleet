#!/usr/bin/env bash
# loop.sh — the `loop` quick command for the model, for THIS session (CFG-1257; the pattern of care.sh, CFG-1031).
#
# The prompt hook (afk-deactivate.sh §1d, lib-loop.sh) acts when the user's WHOLE message is
# `loop [limits]` or `loop off`. The model runs this from the session's own Bash for the rest:
#   loop.sh [<restarts 1-99>] [HH:MM] [PRJ-NN…] [plan|backlog]   arm (or change the limits of) this session's loop
#   loop.sh off                        end it (LOOP_END: loop off)
#   loop.sh status                     the state, human-readable (exit 1 when not looping)
#   loop.sh no-work                    declare "no work left" — the stop condition the owner named: the handover has no
#                                      next task. Concretely: session-context.md's `## Next Session Task` (else
#                                      next-session-task.md) says `task: false`. With `task: true` it refuses
#                                      (exit 2): there IS a next task, the loop goes on.
#   loop.sh verdict <continue|end> "<reasoning>"   the stuck judgement before a restart (the owner: "this needs
#                                      intelligence" — the model judges over loop-check.sh's evidence; this only
#                                      records it): continue = recorded, the restart may follow; end = the loop
#                                      ends with that reasoning (LOOP_END).
# `loop …` and `off` go through lib-loop.sh's own loop_on_prompt, as a turn that is never harness-delivered:
# the same match, lock, state file and LOOP_* line on stdout. The session = the nearest claude ancestor
# (care_my_pid); its session id and cwd come from $CLAUDE_CONFIG_DIR/sessions/<pid>.json (as care.sh reads it).
# Exit: 0 the LOOP_* line is the result (a FAILED one included); 1 status: not looping; 2 bad words or a
# refused no-work; 3 no Claude Code process among the callers; 4 lib-loop.sh missing or bash < 4.2.
# Env: LOOP_LIB (default the DEPLOYED ~/.claude/hooks/lib-loop.sh; tests point it at the repo's),
# CLAUDE_CONFIG_DIR, LOOP_CWD (overrides the record's cwd), and lib-loop.sh's / lib-care.sh's knobs.
# Tests: setup/tests/test-loop-cmd.sh

usage() {
    echo "usage: loop.sh [<restarts 1-99>] [HH:MM] [PRJ-NN…] [plan|backlog] | off | status | no-work | verdict <continue|end> \"<reasoning>\"" >&2
    exit 2
}

load_lib() {
    LOOP_LIB="${LOOP_LIB:-$HOME/.claude/hooks/lib-loop.sh}"
    if (( BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 2) )) && source "$LOOP_LIB" 2>/dev/null; then
        source "$(dirname "$LOOP_LIB")/lib-afd-msg.sh" 2>/dev/null || true
        return 0
    fi
    echo "LOOP_CMD_BROKEN: lib-loop.sh not loaded from $LOOP_LIB (missing, or bash ${BASH_VERSION} is older than 4.2); nothing changed." >&2
    exit 4
}

# read_record <pid> — REC_SID / REC_CWD from that session's record, when it is that pid's (care.sh's reader)
read_record() {
    local js="" ps="" st="" f=() cfg="${CLAUDE_CONFIG_DIR:-$HOME/.cc-mirror/mclaude/config}"
    REC_SID="" REC_CWD=""
    { IFS= read -r -d '' js < "$cfg/sessions/$1.json"; } 2>/dev/null
    [[ -n "$js" ]] || return 0
    [[ "$js" =~ \"procStart\"[[:space:]]*:[[:space:]]*\"?([0-9]+) ]] && ps="${BASH_REMATCH[1]}"
    if [[ -n "$ps" ]] && { read -r st < "$CARE_P/$1/stat"; } 2>/dev/null; then
        st="${st##*) }"; read -r -a f <<< "$st"
        [[ "${f[19]-}" == "$ps" ]] || return 0
    fi
    [[ "$js" =~ \"sessionId\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]] && REC_SID="${BASH_REMATCH[1]}"
    [[ "$js" =~ \"cwd\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" ]] && REC_CWD="${BASH_REMATCH[1]}"
    return 0
}

session() {
    loop_paths; care_my_pid
    if [[ -z "$CARE_MY_PID" ]]; then
        echo "loop.sh: no Claude Code process among this command's callers, so there is no session to loop; nothing changed. Run it from the session's own Bash tool." >&2
        exit 3
    fi
    read_record "$CARE_MY_PID"
    CWD="${LOOP_CWD:-${REC_CWD:-$PWD}}"
    ME=$(afd_project_of "$CWD" 2>/dev/null || basename "$CWD")
}

# next_task_declared <cwd> — 0 with NT_STATE=true|false|none: the handover's `task:` (session-context.md's
# ## Next Session Task block first — the live handover — else next-session-task.md)
next_task_declared() {
    local t=""
    NT_STATE=none
    [[ -f "$1/session-context.md" ]] && t=$(sed -n '/^## Next Session Task/,/^## /p' "$1/session-context.md" | sed -n 's/^[-* ]*task:[[:space:]]*//p' | head -1)
    [[ -n "$t" || ! -f "$1/next-session-task.md" ]] || t=$(sed -n 's/^task:[[:space:]]*//p' "$1/next-session-task.md" | head -1)
    case "${t,,}" in true*) NT_STATE=true ;; false*) NT_STATE=false ;; esac
}

cmd_status() {
    loop_read "$CARE_MY_PID" || { echo "not looping (pid $CARE_MY_PID, $ME)"; exit 1; }
    echo "loop $LOOP_STATE: $ME (pid $CARE_MY_PID), round $LOOP_ROUND, restarts $LOOP_RESTARTS of ${LOOP_MAX/-/unlimited}, until ${LOOP_UNTIL/-/-}, items ${LOOP_ITEMS}, work $LOOP_WORK, threshold $LOOP_THRESHOLD %, armed $(_loop_hhmm "$LOOP_ARMED"), reason ${LOOP_REASON:--}, verdict ${LOOP_VERDICT:--}"
    [[ "$LOOP_STATE" == active ]] || exit 1
}

_nowork_locked() {
    loop_read "$CARE_MY_PID" && [[ "$LOOP_STATE" == active ]] || { echo "LOOP_OFF: no loop was active here; nothing changed."; return 0; }
    loop_end "$CARE_MY_PID" "no work" "no work is left — the handover declares no next task (task: false)" hook
    echo "$LOOP_END_LINE"
}
cmd_no_work() {
    next_task_declared "$CWD"
    case "$NT_STATE" in
        false) loop_locked _nowork_locked || echo "LOOP_END: FAILED — the loop lock is busy; run loop.sh no-work again." ;;
        true)  echo "loop.sh no-work REFUSED: the handover names a next task (task: true in $CWD/session-context.md or next-session-task.md), so work is left; carry on, or end the loop with loop.sh verdict end \"<why>\" / loop off." >&2; exit 2 ;;
        *)     echo "loop.sh no-work REFUSED: no '## Next Session Task' with task: true|false found in $CWD/session-context.md or next-session-task.md — write the handover first (task: false when nothing is left)." >&2; exit 2 ;;
    esac
}

_verdict_locked() {
    loop_read "$CARE_MY_PID" && [[ "$LOOP_STATE" == active ]] || { echo "LOOP_OFF: no loop was active here; nothing changed."; return 0; }
    LOOP_VERDICT="round $LOOP_ROUND: $1 — $2"
    printf '%s\tverdict\t%s\t%s\n' "$LOOP_ROUND" "$1" "$2" >> "$LOOP_D/$CARE_MY_PID.rounds" 2>/dev/null
    if [[ "$1" == end ]]; then loop_end "$CARE_MY_PID" judged "the stuck judgement ended it: $2" hook; echo "$LOOP_END_LINE"; return 0; fi
    loop_write "$CARE_MY_PID" || true
    care_log "loop-verdict by=hook project=$ME pid=$CARE_MY_PID round=$LOOP_ROUND verdict=$1"
    echo "LOOP_VERDICT recorded (round $LOOP_ROUND: $1 — $2). Write the same reasoning into the handover; the restart may follow."
}
cmd_verdict() {
    [[ "${1-}" == continue || "${1-}" == end ]] && [[ -n "${2-}" ]] || usage
    loop_locked _verdict_locked "$1" "$2" || echo "LOOP_VERDICT: FAILED — the loop lock is busy; run it again."
}

main() {
    local prompt="loop" w
    load_lib
    session
    case "${1-}" in
        status)  cmd_status ;;
        no-work) cmd_no_work ;;
        verdict) shift; cmd_verdict "$@" ;;
        *)  for w in "$@"; do prompt="$prompt $w"; done
            loop_match "$prompt"
            if [[ "$LOOP_MATCH" == arm ]]; then LOOP_BACKLOG="$CWD/backlog.md"; loop_resolve_words ${LOOP_WORDS[@]+"${LOOP_WORDS[@]}"} || { echo "loop.sh: $LOOP_ERR" >&2; usage; }
            elif [[ "$LOOP_MATCH" != off ]]; then usage; fi
            loop_on_prompt "$prompt" "$ME" "$REC_SID" "$CWD" "" "" ;;
    esac
}

main "$@"
exit 0
