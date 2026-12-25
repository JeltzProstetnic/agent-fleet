#!/usr/bin/env bash
# lib-care-idle.sh — idle watched sessions and the jobs they wait for (Q-CFG-IDLE, the owner 2026-12-25), beside lib-care.sh.
#
# The night of 2026-12-24/25 on the Z8: every watched session sat idle from 07:04 to 12:40 under a max-work order. The watch
# had said CARE_IDLE once per idle stretch (CFG-1410), the caretaker answered "left idle" twice, and from then on no line came
# at all — while cfg had ended its turn waiting on tmux-launch gate jobs whose EXIT_CODE went to a log nobody read. The owner:
# repeat the idle line ("point one part one yes"), never an alarm for all sessions idle ("it should never again come that
# far"), the rule and the job wake (points 2 and 3). Sourced by setup/scripts/care-watch.sh after lib-care-restart.sh (whose
# _care_job_ended / _care_job_rc read a job's end); S is emit's mark set, LIVE its "pid sid label idle-since-ms pct status
# turn" lines (idle-since: ms, or - when not idle).
# Events (into the watch's stdout):
#   CARE_IDLE_<label>_<min> <mode> the session has been idle <min> minutes — at CARE_IDLE_MIN (30) and again every CARE_IDLE_MIN
#                                  while it stays idle (30, 60, 90 …); idle = the LIVE line's since (the record's idle, or a
#                                  shell record with its turn over, CFG-1700). Mark "idle <sid> <since> <n>", n the half hours
#                                  told (an older "idle <sid> <since>" mark reads as 1); pruned when the stretch ends (busy, a
#                                  new since, a new session id, gone). <mode> = the work mode, "burn+warm" … (CFG-1761,
#                                  lib-care-mode.sh care_mode_tag), so the caretaker's recipe needs no lookup
#   CARE_JOB_DONE_<label>_<job> <rc> (log <path>)
#                                  a tmux-launch.sh job whose .meta names a watched live session (session_id:, written by the
#                                  launcher from the claude above the launching shell) ended — <log>.exit, else the log's own
#                                  EXIT_CODE line — at or after that session's idle stretch began, while it is idle now: once
#                                  per launch (mark "job <launch_id>"; a relaunch under the same name is a new launch_id).
#                                  Nothing for a job no session launched, for a session that is busy, gone, restarted (a new
#                                  id) or the caretaker (not in LIVE), nor for an end before the stretch began (the session had
#                                  a turn since — it read the log itself, or CARE_IDLE covers it). Marks are pruned when the
#                                  record ($CARE_JOBS_DIR/<name>.log-path) or its launch goes.
# Knobs: CARE_IDLE_MIN (min, 30; 0 or garbage = 30), CARE_JOBS_DIR (tmux-launch's TMUX_LAUNCH_JOBS_DIR), CARE_NOW (tests).
# Tests: setup/tests/test-care-idle.sh (the lib), test-care-watch.sh (through the watch).

_CI_IDLE_MIN="${CARE_IDLE_MIN:-30}"; [[ "$_CI_IDLE_MIN" =~ ^[0-9]+$ ]] && (( _CI_IDLE_MIN > 0 )) || _CI_IDLE_MIN=30   # Q-1410-IDLE
_CI_JOBS_DIR="${CARE_JOBS_DIR:-${TMUX_LAUNCH_JOBS_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/cfg-agent-fleet/tmux-jobs}}"

# care_idle_events — (S is emit's) CARE_IDLE_<label>_<min> for every watched session idle CARE_IDLE_MIN minutes or more, again
# each time another CARE_IDLE_MIN has passed; the marks of stretches that ended are pruned
care_idle_events() {
    local now l sid label since min n k told cur=" " lim="" limd="" tag=""
    printf -v now '%(%s)T' -1; now="${CARE_NOW:-$now}"
    declare -F care_mode_tag >/dev/null && tag=" $(care_mode_tag)"   # CFG-1761: the line carries the work mode (lib-care-mode.sh)
    for l in ${LIVE[@]+"${LIVE[@]}"}; do
        read -r _ sid label since _ <<< "$l"
        [[ "$since" =~ ^[0-9]+$ ]] || continue
        k="idle $sid $since"; cur="$cur$k "
        (( now >= since / 1000 )) || continue
        min=$(( (now - since / 1000) / 60 )); n=$(( min / _CI_IDLE_MIN ))
        _care_idle_told "$k"; (( n >= 1 && n > told )) || continue
        if (( told >= 1 )) && declare -F limit_stopped > /dev/null; then   # a repeat: never for a usage-limit stop (item 20)
            [[ -n "$limd" ]] || { lim=" $(limit_stopped | tr '\n' ' ') "; limd=1; }   # read once per poll, only when a repeat is due
            [[ "$lim" == *" $label "* ]] && continue
        fi
        echo "CARE_IDLE_${label}_$min$tag"
        unset "S[$k]" "S[$k $told]"; S["$k $n"]=1
    done
    for k in "${!S[@]}"; do
        [[ "$k" == "idle "* ]] || continue
        read -r _ sid since _ <<< "$k"
        [[ "$cur" == *" idle $sid $since "* ]] || unset 'S[$k]'
    done
    return 0
}

# _care_idle_told <idle sid since> — told = the half hours told for that stretch: its mark's n, 1 for an old three-field mark, 0 for none
_care_idle_told() {
    local k
    told=0
    [[ -n "${S[$1]+x}" ]] && told=1
    for k in "${!S[@]}"; do [[ "$k" == "$1 "* && "${k##* }" =~ ^[0-9]+$ ]] && told="${k##* }"; done
    return 0
}

# care_job_meta <.meta> — JM_LID (launch_id), JM_SID (session_id), JM_PROJECT (session_project) from a tmux-launch .meta; 1 without the file
care_job_meta() {
    local line
    JM_LID="" JM_SID="" JM_PROJECT=""
    [[ -f "$1" ]] || return 1
    while IFS= read -r line || [[ -n "$line" ]]; do
        case "$line" in
            "launch_id: "*) JM_LID="${line#launch_id: }" ;;
            "session_id: "*) JM_SID="${line#session_id: }" ;;
            "session_project: "*) JM_PROJECT="${line#session_project: }" ;;
        esac
    done < "$1"
    return 0
}

# _care_job_ended_at <log> — the job's end (epoch s): <log>.exit's mtime, else the log's (its EXIT_CODE line was its last write); 1 when unknown
_care_job_ended_at() {
    local m
    m=$(stat -c %Y "$1.exit" 2>/dev/null) || m=$(stat -c %Y "$1" 2>/dev/null) || return 1
    [[ "$m" =~ ^[0-9]+$ ]] && echo "$m"
}

# care_job_events — (S is emit's; LIVE) CARE_JOB_DONE_<label>_<job> <rc> (log <path>) once per launch of a job whose .meta names
# a watched live session that is idle now, when the job ended at or after that idle stretch began; marks of launches that went are pruned
care_job_events() {
    local f name log l pid sid label since rc at k cur=" "
    local -A LBL=() SINCE=()
    for l in ${LIVE[@]+"${LIVE[@]}"}; do read -r pid sid label since _ <<< "$l"; LBL["$sid"]="$label"; SINCE["$sid"]="$since"; done
    for f in "$_CI_JOBS_DIR"/*.log-path; do
        [[ -f "$f" ]] || continue
        name="${f##*/}"; name="${name%.log-path}"
        log=""; { read -r log < "$f"; } 2>/dev/null; [[ -n "$log" ]] || continue
        care_job_meta "$log.meta" && [[ -n "$JM_SID" && -n "$JM_LID" ]] || continue
        k="job $JM_LID"; cur="$cur$k "
        [[ -z "${S[$k]+x}" && -n "${LBL[$JM_SID]+x}" && "${SINCE[$JM_SID]:-}" =~ ^[0-9]+$ ]] || continue
        _care_job_ended "$log" || continue
        at=$(_care_job_ended_at "$log") && (( at >= SINCE[$JM_SID] / 1000 )) || continue
        rc=$(_care_job_rc "$log")
        echo "CARE_JOB_DONE_${LBL[$JM_SID]}_$name $rc (log $log)"
        S[$k]=1
    done
    for k in "${!S[@]}"; do [[ "$k" == "job "* && "$cur" != *" $k "* ]] && unset 'S[$k]'; done
    return 0
}
