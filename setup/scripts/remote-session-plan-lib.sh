#!/usr/bin/env bash
# remote-session-plan-lib.sh — print_plan, the --dry-run report of remote-session.sh (moved out of it verbatim at the
# 600-line limit, CFG-1451, as remote-session-launch.sh was). Sourced by remote-session.sh; not run. Reads the driver's
# globals (ACTION, TEXT, PID, MAX_WAIT, START_WAIT, HEADLESS, PROJ_NAME, AFCMD, LAUNCH, START_LINE, ANS_*, RS_ROUND_N) and
# prints what a real run WOULD do — nothing is typed, launched or signalled here.

print_plan() {  # <tty> <project> <dir>
    local plan sub="submit (text, Enter, confirm in its transcript):" first="type nothing into it (not caretaking, no --then: CFG-1028)"
    [[ -z "$START_LINE" ]] || first="$sub $START_LINE into the NEW pid"
    case "$ACTION" in
        send)        plan="$sub $TEXT" ;;
        exit)        plan="type: /exit ; wait ${MAX_WAIT}s for exit" ;;
        end-exit)    plan="type: end ; wait shutdown ; type: /exit ; wait exit" ;;
        cls-restart) plan="type: cls ; wait shutdown ; type: /clear ; wait reset ; $sub startup" ;;
        relaunch)    plan="type: end ; wait shutdown ; type: /exit ; wait exit ; $( (( HEADLESS )) && echo "start a detached tmux session $(headless_name "$PROJ_NAME") (no window) in $3 running: $AFCMD" || echo "open a new terminal in $3 running: $AFCMD") ; wait ${START_WAIT}s for a new claude there + its idle prompt ; $sub startup into the NEW pid" ;;
        start)       plan="$( (( HEADLESS )) && echo "start a detached tmux session $(headless_name "$2") (no window) in $3 running: $AFCMD" || echo "open a new terminal in $3 running: $AFCMD") ; wait ${START_WAIT}s for a new claude there + its idle prompt ; $first" ;;
        answer-dialog) plan="answer the $ANS_LABEL dialog with ${ANS_OPTS[*]}: one verified arrow/space key at a time, then Enter once"
                     rs_dialog_report "$PID" || echo "  (no dialog with options on its screen now — a real run refuses, exit 3)" ;;
        answer)      plan="answer the question${ANS_QUESTION:+ '$ANS_QUESTION'} with ${ANS_OPTS[*]:-no option}${ANS_TEXT:+ and text '$ANS_TEXT'}: verified keys, Enter once per page"
                     rs_answer_dry "$PID" ;;
        answer-all)  plan="answer the $RS_ROUND_N-question round, each question pinned to its text: verified keys, Enter once per page"
                     rs_round_dry "$PID" ;;
        decline)     plan="decline the open question${ANS_QUESTION:+ '$ANS_QUESTION'}: Esc once, then the question must be gone"
                     rs_decline_dry "$PID" ;;   # on a picker whose options cannot be read: from the transcript (CFG-1476)
        chat-about)  plan="press NO key (chat-about is retired as a keystroke, CFG-1542 S6: Claude Code 2.1.339+ draws no 'Chat about this' line) — write the slot's chat record while the hook holds the question, else refuse (exit 3) and name decline + send" ;;
        interrupt)   plan="stop the running shutdown of pid $PID (CFG-1451): SIGTERM a live end-exit/cls-restart/relaunch driver, cancel a pending shutdown-follow watcher, ONE Esc while the session is busy, then $sub the interruption line"
                     rs_interrupt_dry "$PID" ;;
    esac
    case "$ACTION" in answer|answer-all|decline|chat-about) declare -F rs_held_dry >/dev/null && rs_held_dry "$PID" ;; esac
    case "$ACTION" in answer|answer-all|decline|answer-dialog) declare -F rs_keystroke_dry >/dev/null && rs_keystroke_dry "$PID" ;; esac   # CFG-1542 S6
    if [[ "$ACTION" == start ]]; then echo "remote-session DRY-RUN: project=$2 dir=$3 action=start"
    else echo "remote-session DRY-RUN: project=$2 pid=$PID tty=$1 action=$ACTION"; fi
    echo "  would $plan"
    [[ "$ACTION" == relaunch || "$ACTION" == start ]] || return 0
    if (( ${#LAUNCH[@]} )); then echo "  launch command: $(printf '%q ' "${LAUNCH[@]}")"
    else echo "  launch command: none on this platform — a real run refuses (exit 4) before touching anything"; fi
}
