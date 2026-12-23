#!/usr/bin/env bash
# lib-care-restart.sh — caretaker-driven restarts and `afx care ask` (CFG-1638), beside lib-care.sh.
#
# The owner 2026-12-21: "i would prefer a solution with less token use on each single session. The caretaking project
# should carry the main cognitive load for caretaking mechanics. Also automation would be better than rules as always"
# … "Keep it tiny." No session sends RESTART any more. The caretaker's watch (care-watch.sh, which sources this) restarts
# a watched session itself once it is past the stored threshold and its own record has said idle — not busy, not
# "shell" (a background Bash or Monitor runs), not "waiting" (a dialog is up) — for CARE_RESTART_IDLE_MIN minutes (15, the owner's choice),
# through the route the caretaker used by hand: `remote-session.sh <pid> cls-restart --caretaker <caretaker pid>` (by
# pid: two sessions of one project would be ambiguous by name; --caretaker passes the typing gate, CFG-1028), launched
# as a detached tmux-launch.sh job, so a cls-restart that runs for minutes never blocks the poll. A session asks for
# more with `afx care ask "<request>"` (care.sh): a request that is only "restart" / "early restart" (care_ask_kind) is
# that session's restart at its next idle moment — no minutes, no threshold, no LLM; anything else is one CARE_ASK line
# for the caretaker to answer.
#
# State in $CARE_D (lib-care.sh's care state dir; every new arming clears it, so nothing outlives a shift):
#   ask/<id>        one request — key=value lines id at pid project sid pct kind text (care_ask_add; id <epoch>-<pid>; pid and
#                   sid `-` from a fleet script with no session, CFG-1699)
#   restart.<sid>   one restart per session id — state=queued|launched|done|refused, pid, label, name, log, at, rc, told
#   <name>.log      the job's log (tmux-launch --log), <name>.log.exit its exit file
# Events (into the watch's stdout, each once):
#   CARE_ASK <label> <id> (pid <pid>, <pct> %): <text>           a new request of a watched live session; a restart one
#                                                                 ends "restart — auto: cls-restart at its next idle moment";
#                                                                 `(pid -, - %)` under a project = a note from no session (sid -:
#                                                                 a start remote-session.sh refused, CFG-1699), never a restart
#   CARE_RESTARTING_<label>_<pid>                                 the job was launched
#   CARE_RESTARTED_<label>_<pid>                                  it ended with exit 0 (the pid runs on with a new session id)
#   CARE_RESTART_FAILED_<label>_<pid> rc <rc>: <log's last line> (log <path>…)
#                                                                 it ended otherwise. rc 3 = refused before a key was typed (a
#                                                                 dialog, a question held for AFOS — CFG-1595, the driver hold):
#                                                                 said once, then retried every CARE_RESTART_RETRY s (600) while
#                                                                 the session is idle. Any other rc touched the session: final for
#                                                                 that session id, the caretaker reads the log. "launch: <reason>"
#                                                                 = the launcher itself refused: final too.
# Decisions are taken under the care lock (care_restart_events, from the watch's emit): the record is written
# state=queued there, so a second watch racing never launches the same session; the launches run after the lock
# (care_restart_launch). Knobs: CARE_RESTART_IDLE_MIN (15), CARE_RESTART_RETRY (600), CARE_RESTART_LAUNCH (the launcher,
# default $CARE_SCRIPTS/tmux-launch.sh; tests pass a stand-in), CARE_RS_CMD (default $CARE_SCRIPTS/remote-session.sh),
# CARE_SCRIPTS (the watch's setup/scripts dir), CARE_NOW (tests: the clock). Needs lib-care.sh (care_paths, care_read).
# Tests: setup/tests/test-care-watch.sh (CFG-1638 cases), test-care-cmd.sh (ask).

_CR_IDLE_MIN="${CARE_RESTART_IDLE_MIN:-15}"; [[ "$_CR_IDLE_MIN" =~ ^[0-9]+$ ]] || _CR_IDLE_MIN=15
_CR_RETRY="${CARE_RESTART_RETRY:-600}"; [[ "$_CR_RETRY" =~ ^[0-9]+$ ]] || _CR_RETRY=600
RESTART_QUEUE=()

# care_ask_kind <text> — ASK_KIND = restart when the request is only a restart ("restart", "early restart", "restart me
# now, please" …); else other ("restart the NUC's assistant", "do not restart me" are for the caretaker)
care_ask_kind() {
    local t="${1,,}"
    t="${t//[[:space:]]/ }"; while [[ "$t" == *"  "* ]]; do t="${t//  / }"; done; t="${t# }"; t="${t% }"
    ASK_KIND=other
    [[ "$t" =~ ^(an? )?(early )?restart(,? ?(me|now|please|soon|early|asap))*[.!]*$ ]] && ASK_KIND=restart
    return 0
}

# care_ask_add <pid> <project> <sid> <pct> <text> — queue one request; ASK_ID and ASK_KIND. 1 when nothing was written.
care_ask_add() {
    local now id f tmp n=1 text="${5-}"
    printf -v now '%(%s)T' -1; now="${CARE_NOW:-$now}"
    text="${text//$'\n'/ }"; text="${text//$'\r'/ }"
    care_ask_kind "$text"
    mkdir -p "$CARE_D/ask" 2>/dev/null || return 1
    id="$now-$1"; f="$CARE_D/ask/$id"
    while [[ -e "$f" ]]; do n=$(( n + 1 )); id="$now-$1-$n"; f="$CARE_D/ask/$id"; done
    tmp="$CARE_D/ask.tmp.$$"
    printf 'id=%s\nat=%s\npid=%s\nproject=%s\nsid=%s\npct=%s\nkind=%s\ntext=%s\n' \
        "$id" "$now" "$1" "$2" "$3" "${4:--}" "$ASK_KIND" "$text" > "$tmp" 2>/dev/null \
        && mv -f "$tmp" "$f" 2>/dev/null || { rm -f "$tmp" 2>/dev/null; return 1; }
    ASK_ID="$id"
}

# _care_kv <file> — K_<key> = value for each key=value line of a request or restart record
_care_kv() {
    local line k
    K_id="" K_at="" K_pid="" K_project="" K_sid="" K_pct="" K_kind="" K_text="" K_state="" K_label="" K_name="" K_log="" K_rc="" K_told=""
    [[ -f "$1" ]] || return 1
    while IFS= read -r line || [[ -n "$line" ]]; do
        k="${line%%=*}"
        [[ "$line" == *=* && "$k" =~ ^[a-z]+$ ]] || continue
        printf -v "K_$k" '%s' "${line#*=}"
    done < "$1" 2>/dev/null
    return 0
}

# _care_restart_write <sid> <state> <pid> <label> <name> <log> <at> <rc> <told> — the restart record, atomically
_care_restart_write() {
    local tmp="$CARE_D/restart.tmp.$$"
    printf 'state=%s\npid=%s\nlabel=%s\nname=%s\nlog=%s\nat=%s\nrc=%s\ntold=%s\n' "$2" "$3" "$4" "$5" "$6" "$7" "$8" "$9" > "$tmp" 2>/dev/null \
        && mv -f "$tmp" "$CARE_D/restart.$1" 2>/dev/null || { rm -f "$tmp" 2>/dev/null; return 1; }
}

# _care_job_ended <log> — the tmux-launch job on <log> has ended: its <log>.exit, or the log's own EXIT_CODE line
_care_job_ended() { [[ -n "$1" ]] && { [[ -f "$1.exit" ]] || grep -q '^EXIT_CODE: ' "$1" 2>/dev/null; }; }

# _care_job_rc <log> — the job's rc: <log>.exit ("exit <rc>…"; "died at launch" = 1), else the log's EXIT_CODE line, else 1
_care_job_rc() {
    local x="" rc=""
    { read -r x < "$1.exit"; } 2>/dev/null
    case "$x" in exit\ *) rc="${x#exit }"; rc="${rc%% *}" ;; died*) rc=1 ;; esac
    [[ "$rc" =~ ^[0-9]+$ ]] || { rc=$(grep '^EXIT_CODE: ' "$1" 2>/dev/null | tail -1); rc="${rc#EXIT_CODE: }"; }
    [[ "$rc" =~ ^[0-9]+$ ]] && echo "$rc" || echo 1
}

# _care_job_last <log> — the log's last line that is neither blank nor the EXIT_CODE line, at most 200 characters
_care_job_last() {
    local l; l=$(grep -v '^EXIT_CODE: ' "$1" 2>/dev/null | grep -v '^[[:space:]]*$' | tail -1)
    echo "${l:0:200}"
}

# _care_restart_finish <sid> — (K_* loaded from its record) the job ended: say so, rewrite the record
_care_restart_finish() {
    local rc now; rc=$(_care_job_rc "$K_log")
    printf -v now '%(%s)T' -1; now="${CARE_NOW:-$now}"
    if (( rc == 0 )); then
        echo "CARE_RESTARTED_${K_label}_$K_pid"
        _care_restart_write "$1" done "$K_pid" "$K_label" "$K_name" "$K_log" "$now" 0 1
    elif (( rc == 3 )); then
        [[ -n "$K_told" ]] || echo "CARE_RESTART_FAILED_${K_label}_$K_pid rc 3 (refused, nothing typed): $(_care_job_last "$K_log") — retried every $(( _CR_RETRY / 60 )) min while it is idle (log $K_log)"
        _care_restart_write "$1" refused "$K_pid" "$K_label" "$K_name" "$K_log" "$now" 3 1
    else
        echo "CARE_RESTART_FAILED_${K_label}_$K_pid rc $rc: $(_care_job_last "$K_log") (log $K_log; the session was touched, so the watch leaves it to you)"
        _care_restart_write "$1" done "$K_pid" "$K_label" "$K_name" "$K_log" "$now" "$rc" 1
    fi
}

# care_restart_events — (S is emit's; LIVE = "pid sid label idle-since-ms pct" per watched live session; CARE_THRESHOLD
# loaded) under the care lock, in the active shift:
# 1. CARE_ASK once per new request of a live watched session (mark "ask <id>"); restart requests make their session wanted
# 2. jobs: a finished one is reported (CARE_RESTARTED / CARE_RESTART_FAILED) and its record rewritten; a running one
#    keeps its pid off the candidates (never two restarts of one session at once)
# 3. a wanted session whose record says idle, or one past the threshold and idle CARE_RESTART_IDLE_MIN minutes, with no
#    record in the way (one per session id; a refused one again CARE_RESTART_RETRY s later), is queued: its record is
#    written state=queued HERE, RESTART_QUEUE gets "<sid> <pid> <label>", care_restart_launch runs it after the lock
care_restart_events() {
    local now f l pid sid label since pct want=" " busy=" "
    local -A LBL=()
    RESTART_QUEUE=()
    printf -v now '%(%s)T' -1; now="${CARE_NOW:-$now}"
    for l in ${LIVE[@]+"${LIVE[@]}"}; do read -r pid sid label _ <<< "$l"; LBL["$sid"]="$label"; done
    for f in "$CARE_D"/ask/*; do
        _care_kv "$f" && [[ -n "$K_id" && -n "$K_sid" ]] || continue
        if [[ "$K_sid" == - ]]; then   # CFG-1699: a note from no session (a start remote-session.sh refused): told once under its project, never a restart
            [[ -n "${S["ask $K_id"]+x}" ]] && continue
            S["ask $K_id"]=1; echo "CARE_ASK ${K_project:--} $K_id (pid -, - %): $K_text"; continue
        fi
        [[ -n "${LBL[$K_sid]+x}" ]] || continue   # a request of a live, watched session
        [[ "$K_kind" == restart ]] && want="$want$K_sid "
        [[ -n "${S["ask $K_id"]+x}" ]] && continue
        S["ask $K_id"]=1
        if [[ "$K_kind" == restart ]]; then echo "CARE_ASK ${LBL[$K_sid]} $K_id (pid $K_pid, ${K_pct:--} %) restart — auto: cls-restart at its next idle moment"
        else echo "CARE_ASK ${LBL[$K_sid]} $K_id (pid $K_pid, ${K_pct:--} %): $K_text"; fi
    done
    for f in "$CARE_D"/restart.*; do
        [[ "$f" == *.tmp.* ]] && continue
        _care_kv "$f" || continue
        sid="${f##*/restart.}"
        case "$K_state" in
            launched) if _care_job_ended "$K_log"; then _care_restart_finish "$sid"; else busy="$busy$K_pid "; fi ;;
            queued) busy="$busy$K_pid " ;;
        esac
    done
    for l in ${LIVE[@]+"${LIVE[@]}"}; do
        read -r pid sid label since pct <<< "$l"
        [[ "$since" =~ ^[0-9]+$ ]] || continue            # only a record that says idle (not busy, shell or waiting)
        [[ "$busy" == *" $pid "* ]] && continue            # a restart of this session runs
        if _care_kv "$CARE_D/restart.$sid"; then           # once per session id; a refused one again after the retry time
            [[ "$K_state" == refused && "$K_at" =~ ^[0-9]+$ ]] && (( now - K_at >= _CR_RETRY )) || continue
        fi
        if [[ "$want" != *" $sid "* ]]; then
            [[ "$pct" =~ ^[0-9]+$ ]] && (( pct >= CARE_THRESHOLD )) || continue
            (( now >= since / 1000 && (now - since / 1000) / 60 >= _CR_IDLE_MIN )) || continue
        fi
        _care_restart_write "$sid" queued "$pid" "$label" "" "" "$now" "" "" || continue
        RESTART_QUEUE+=("$sid $pid $label")
        busy="$busy$pid "
    done
    return 0
}

# care_restart_launch — after the lock: one detached job per queued restart; CARE_RESTARTING, or CARE_RESTART_FAILED …
# launch: when the launcher refuses (final for that session id). A shift that ended or changed hands meanwhile (care off,
# takeover) launches nothing and drops the queued records: the typing gate would refuse the job anyway.
care_restart_launch() {
    local q sid pid label name log out rc now rs launcher scripts
    (( ${#RESTART_QUEUE[@]} )) || return 0
    printf -v now '%(%s)T' -1; now="${CARE_NOW:-$now}"
    scripts="${CARE_SCRIPTS:-${CONFIG_REPO:-$HOME/cfg-agent-fleet}/setup/scripts}"
    launcher="${CARE_RESTART_LAUNCH:-$scripts/tmux-launch.sh}"; rs="${CARE_RS_CMD:-$scripts/remote-session.sh}"
    for q in "${RESTART_QUEUE[@]}"; do
        read -r sid pid label <<< "$q"
        if ! care_read || [[ "$CARE_STATE" != active ]]; then rm -f "$CARE_D/restart.$sid" 2>/dev/null; continue; fi
        name="care-restart-${label//[.:]/-}-$pid"; log="$CARE_D/$name.log"
        rm -f "$log" "$log.exit" 2>/dev/null
        rc=0; out=$("$launcher" "$name" "care restart $label" --log "$log" "$(printf '%q' "$rs") $pid cls-restart --caretaker $CARE_OWNER" 2>&1 </dev/null) || rc=$?
        if (( rc == 0 )); then
            echo "CARE_RESTARTING_${label}_$pid"
            _care_restart_write "$sid" launched "$pid" "$label" "$name" "$log" "$now" "" ""
        else
            out="${out//$'\n'/ }"
            echo "CARE_RESTART_FAILED_${label}_$pid launch: ${out:0:200}"
            _care_restart_write "$sid" done "$pid" "$label" "$name" "$log" "$now" launch 1
        fi
    done
    RESTART_QUEUE=()
    return 0
}
