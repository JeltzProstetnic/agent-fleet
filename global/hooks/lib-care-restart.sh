#!/usr/bin/env bash
# lib-care-restart.sh — caretaker-driven restarts and `afx care ask` (CFG-1638), beside lib-care.sh.
#
# The owner 2026-12-21: "i would prefer a solution with less token use on each single session. The caretaking project
# should carry the main cognitive load for caretaking mechanics. Also automation would be better than rules as always"
# … "Keep it tiny." No session sends RESTART any more. The caretaker's watch (care-watch.sh, which sources this) restarts
# a watched session itself once it is past the stored threshold and it has been idle for CARE_RESTART_IDLE_MIN minutes (15,
# the owner's choice) — idle by its own record ("idle": not busy, not "waiting" at a dialog), or, since CFG-1700, by its
# transcript while the record says "shell" (a background Bash, Monitor or agent still runs after the turn): then the last turn
# must have ended (lib-rs-turn.py `over`, CFG-1752's ONE rule — never a second judgement here; CARE_TURN_PY) and the idle time
# runs from the transcript's last write (fleet-care F13). The owner 2026-12-24: a session's handover was pushed and it sat
# idle from ~16:17, but a 22 h old background until-loop kept its record on "shell", so the watch never ran its restart asks —
# "this shouldnt have required my intervention!". The route is the one the caretaker used by hand: `remote-session.sh <pid>
# cls-restart --caretaker <caretaker pid>` (by pid: two sessions of one project would be ambiguous by name; --caretaker passes
# the typing gate, CFG-1028), launched as a detached tmux-launch.sh job, so a cls-restart that runs for minutes never blocks
# the poll; its shutdown wait needs a not-busy record, so a "busy" record is never driven here — not even a Workflow wait
# whose turn is over (CFG-1752), which is told as BLOCKED instead. A session asks for more with `afx care ask "<request>"`
# (care.sh): a request that is only "restart" / "early restart" (care_ask_kind) is that session's restart at its next idle
# moment — no minutes, no threshold, no LLM; anything else is one CARE_ASK line for the caretaker to answer.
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
#   CARE_RESTARTING_<label>_<pid> [record shell, turn over; background: <shells> — left running, not killed]
#                                                                 the job was launched; the suffix (CFG-1700) when the record said
#                                                                 shell: the shell children of the claude pid (care_bg_shells —
#                                                                 "pid <p> (<comm>, <age>)", oldest first, or "no shell child found
#                                                                 (a Monitor or a background agent?)"); the watch kills none of them
#   CARE_RESTART_BLOCKED_<label>_<pid> status <shell|busy|waiting> (asked <n> min ago | past the threshold <n> min): <why>; background: <shells> — nothing typed, nothing killed
#                                                                 CFG-1700: a restart is wanted (an ask, or the threshold reached)
#                                                                 but the record is not idle and the transcript does not say the turn
#                                                                 is over — the model is answering, a tool call runs, a dialog is up, a
#                                                                 Workflow wait (busy: "restart it by hand once the workflow ends") —
#                                                                 for CARE_RESTART_IDLE_MIN minutes since the ask, else since the record's
#                                                                 status changed; once per such stretch (mark "blocked <sid> <from>")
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
# CARE_SCRIPTS (the watch's setup/scripts dir), CARE_TURN_PY (lib-rs-turn.py, default beside CARE_SCRIPTS), CARE_BG_MIN_AGE (s,
# 30: a younger shell child is a statusline or hook), CARE_NOW (tests: the clock). Needs lib-care.sh (care_paths, care_read);
# the watch's LIVE lines are "pid sid label idle pct status turn" (idle: ms, or -; pct: %, or -; turn: over | mid | -) with
# LIVE_WHY[sid] (the transcript's reason) and LIVE_TSINCE[sid] (the record's statusUpdatedAt, ms).
# Tests: setup/tests/test-care-watch.sh (CFG-1638 and CFG-1700 cases), test-care-cmd.sh (ask).

_CR_IDLE_MIN="${CARE_RESTART_IDLE_MIN:-15}"; [[ "$_CR_IDLE_MIN" =~ ^[0-9]+$ ]] || _CR_IDLE_MIN=15
_CR_RETRY="${CARE_RESTART_RETRY:-600}"; [[ "$_CR_RETRY" =~ ^[0-9]+$ ]] || _CR_RETRY=600
_CR_BG_MIN_AGE="${CARE_BG_MIN_AGE:-30}"; [[ "$_CR_BG_MIN_AGE" =~ ^[0-9]+$ ]] || _CR_BG_MIN_AGE=30
RESTART_QUEUE=()
declare -A RESTART_NOTE=()   # sid → the suffix of its CARE_RESTARTING line (CFG-1700)

# care_turn_state <status> <transcript|-> — CFG-1700: TURN = over | mid | -, TURN_WHY, TURN_SINCE (ms: the transcript's last write)
# for a record that says shell or busy, judged by lib-rs-turn.py `over` on the transcript (CFG-1752's one rule). A shell record
# whose turn is over is idle (TURN over); a busy record is never over HERE — cls-restart's shutdown wait needs a not-busy record —
# so a Workflow wait is mid with a reason for the caretaker. Any other status, no transcript, or an unreadable one: -.
care_turn_state() {
    local status="$1" tr="$2" why rc=0 m
    TURN=- TURN_WHY="" TURN_SINCE=-
    [[ "$status" == shell || "$status" == busy ]] && [[ -n "$tr" && "$tr" != - && -f "$tr" ]] || return 0
    why=$(python3 -I "${CARE_TURN_PY:-${CARE_SCRIPTS:-${CONFIG_REPO:-$HOME/cfg-agent-fleet}/setup/scripts}/lib-rs-turn.py}" over "$tr" 2>/dev/null) || rc=$?
    (( rc == 0 || rc == 1 )) || return 0
    why="${why#*: }"
    if (( rc == 1 )); then TURN=mid TURN_WHY="turn not over — $why"; return 0; fi
    if [[ "$status" == busy ]]; then
        TURN=mid TURN_WHY="the transcript's turn ended but the record says busy — a slash command, /compact or a load in progress"
        [[ "$why" == *Workflow* ]] && TURN_WHY="the turn is over but for a Workflow call (CFG-1752), yet cls-restart's shutdown wait needs a not-busy record — restart it by hand once the workflow ends"
        return 0
    fi
    m=$(stat -c %Y "$tr" 2>/dev/null); [[ "$m" =~ ^[0-9]+$ ]] || return 0
    TURN=over TURN_WHY="$why" TURN_SINCE=$(( m * 1000 ))
}

_care_age() {   # <seconds> → "22 h 3 min" | "16 min" | "45 s"
    if (( $1 >= 3600 )); then echo "$(( $1 / 3600 )) h $(( $1 % 3600 / 60 )) min"
    elif (( $1 >= 60 )); then echo "$(( $1 / 60 )) min"
    else echo "$1 s"; fi
}

# care_bg_shells <claude pid> — BG = its shell children (comm bash, sh, dash or zsh: the Bash and Monitor tools run every command
# through a shell; MCP servers and the like are not shells) that are CARE_BG_MIN_AGE s or older — a statusline or hook child is
# younger — as "pid <p> (<comm>, <age>)" joined by "; ", oldest first; else "no shell child found (a Monitor or a background
# agent?)". Age = $CARE_P/uptime minus the child's start time (stat field 22, clock ticks). Read only: nothing is signalled.
care_bg_shells() {
    local up="" tck d p s comm age f=() rows=() out=""
    BG="no shell child found (a Monitor or a background agent?)"
    { read -r up _ < "$CARE_P/uptime"; } 2>/dev/null; up="${up%%.*}"
    [[ "$up" =~ ^[0-9]+$ ]] || return 0
    tck=$(getconf CLK_TCK 2>/dev/null); [[ "$tck" =~ ^[0-9]+$ && "$tck" != 0 ]] || tck=100
    for d in "$CARE_P"/[0-9]*; do
        p="${d##*/}"; s=""; { read -r s < "$d/stat"; } 2>/dev/null; [[ -n "$s" ]] || continue
        comm="${s#*(}"; comm="${comm%)*}"; s="${s##*) }"; read -r -a f <<< "$s"
        [[ "${f[1]-}" == "$1" && "${f[19]-}" =~ ^[0-9]+$ ]] || continue
        case "$comm" in bash|sh|dash|zsh) ;; *) continue ;; esac
        age=$(( up - f[19] / tck )); (( age >= _CR_BG_MIN_AGE )) || continue
        rows+=("$age pid $p ($comm, $(_care_age "$age"))")
    done
    (( ${#rows[@]} )) || return 0
    while read -r _ s; do out="${out:+$out; }$s"; done < <(printf '%s\n' "${rows[@]}" | sort -rn)
    BG="$out"
}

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

# care_restart_events — (S is emit's; LIVE = "pid sid label idle-since-ms pct status turn" per watched live session;
# CARE_THRESHOLD loaded) under the care lock, in the active shift:
# 1. CARE_ASK once per new request of a live watched session (mark "ask <id>"); restart requests make their session wanted
# 2. jobs: a finished one is reported (CARE_RESTARTED / CARE_RESTART_FAILED) and its record rewritten; a running one
#    keeps its pid off the candidates (never two restarts of one session at once)
# 3. a wanted session that is idle, or one past the threshold and idle CARE_RESTART_IDLE_MIN minutes — idle by its record, or
#    (CFG-1700) a shell record whose turn is over, since the transcript's last write — with no record in the way (one per
#    session id; a refused one again CARE_RESTART_RETRY s later), is queued: its record is written state=queued HERE,
#    RESTART_QUEUE gets "<sid> <pid> <label>", RESTART_NOTE[sid] the shell suffix, care_restart_launch runs it after the lock
# 4. a wanted session, or one past the threshold, that is NOT idle is told once per stretch (_care_restart_blocked)
care_restart_events() {
    local now f l pid sid label since pct status turn want=" " busy=" " cur=" "
    local -A LBL=() WANT_AT=()
    RESTART_QUEUE=() RESTART_NOTE=()
    printf -v now '%(%s)T' -1; now="${CARE_NOW:-$now}"
    for l in ${LIVE[@]+"${LIVE[@]}"}; do read -r pid sid label _ <<< "$l"; LBL["$sid"]="$label"; done
    _care_restart_asks
    _care_restart_jobs
    for l in ${LIVE[@]+"${LIVE[@]}"}; do
        read -r pid sid label since pct status turn _ <<< "$l"
        [[ "$busy" == *" $pid "* ]] && continue            # a restart of this session runs
        if _care_kv "$CARE_D/restart.$sid"; then           # once per session id; a refused one again after the retry time
            [[ "$K_state" == refused && "$K_at" =~ ^[0-9]+$ ]] && (( now - K_at >= _CR_RETRY )) || continue
        fi
        if [[ ! "$since" =~ ^[0-9]+$ ]]; then               # not idle by its record, nor a shell record with its turn over (CFG-1700)
            _care_restart_blocked "$sid" "$pid" "$label" "$pct" "$status" "$turn" "${WANT_AT[$sid]:-}"; continue
        fi
        if [[ "$want" != *" $sid "* ]]; then
            [[ "$pct" =~ ^[0-9]+$ ]] && (( pct >= CARE_THRESHOLD )) || continue
            (( now >= since / 1000 && (now - since / 1000) / 60 >= _CR_IDLE_MIN )) || continue
        fi
        _care_restart_write "$sid" queued "$pid" "$label" "" "" "$now" "" "" || continue
        RESTART_QUEUE+=("$sid $pid $label")
        [[ "$status" == shell ]] && { care_bg_shells "$pid"; RESTART_NOTE["$sid"]="record shell, turn over; background: $BG — left running, not killed"; }
        busy="$busy$pid "
    done
    for f in "${!S[@]}"; do [[ "$f" == "blocked "* && "$cur" != *" $f "* ]] && unset 'S[$f]'; done   # ended stretches
    return 0
}

# _care_restart_asks — (S, LBL, want, WANT_AT are care_restart_events's) step 1: CARE_ASK once per new request of a live
# watched session; a restart request makes its session wanted, WANT_AT[sid] = the oldest such request's time (BLOCKED's clock)
_care_restart_asks() {
    local f
    for f in "$CARE_D"/ask/*; do
        _care_kv "$f" && [[ -n "$K_id" && -n "$K_sid" ]] || continue
        if [[ "$K_sid" == - ]]; then   # CFG-1699: a note from no session (a start remote-session.sh refused): told once under its project, never a restart
            [[ -n "${S["ask $K_id"]+x}" ]] && continue
            S["ask $K_id"]=1; echo "CARE_ASK ${K_project:--} $K_id (pid -, - %): $K_text"; continue
        fi
        [[ -n "${LBL[$K_sid]+x}" ]] || continue   # a request of a live, watched session
        if [[ "$K_kind" == restart ]]; then
            want="$want$K_sid "
            [[ "$K_at" =~ ^[0-9]+$ ]] && { [[ -z "${WANT_AT[$K_sid]+x}" ]] || (( K_at < WANT_AT[$K_sid] )); } && WANT_AT["$K_sid"]="$K_at"
        fi
        [[ -n "${S["ask $K_id"]+x}" ]] && continue
        S["ask $K_id"]=1
        if [[ "$K_kind" == restart ]]; then echo "CARE_ASK ${LBL[$K_sid]} $K_id (pid $K_pid, ${K_pct:--} %) restart — auto: cls-restart at its next idle moment"
        else echo "CARE_ASK ${LBL[$K_sid]} $K_id (pid $K_pid, ${K_pct:--} %): $K_text"; fi
    done
    return 0
}

# _care_restart_jobs — (busy is care_restart_events's) step 2: finished jobs reported and rewritten; running ones keep their pid busy
_care_restart_jobs() {
    local f sid
    for f in "$CARE_D"/restart.*; do
        [[ "$f" == *.tmp.* ]] && continue
        _care_kv "$f" || continue
        sid="${f##*/restart.}"
        case "$K_state" in
            launched) if _care_job_ended "$K_log"; then _care_restart_finish "$sid"; else busy="$busy$K_pid "; fi ;;
            queued) busy="$busy$K_pid " ;;
        esac
    done
    return 0
}

# _care_restart_blocked <sid> <pid> <label> <pct> <status> <turn> <oldest ask at|""> — (S, now, cur are care_restart_events's)
# CFG-1700 step 4: a restart is wanted (an ask, else the threshold reached) but the session is not idle — the record says shell
# (turn not over), busy or waiting: CARE_RESTART_BLOCKED once per stretch, _CR_IDLE_MIN minutes after the ask, else after the
# record's status changed (LIVE_TSINCE), with the transcript's reason (LIVE_WHY) and the pid's shell children; nothing typed.
_care_restart_blocked() {
    local sid="$1" pid="$2" label="$3" pct="$4" status="$5" turn="$6" at="$7" from k how why
    if [[ "$at" =~ ^[0-9]+$ ]]; then from="$at" how="asked %s min ago"
    elif [[ "$pct" =~ ^[0-9]+$ ]] && (( pct >= CARE_THRESHOLD )) && [[ "${LIVE_TSINCE[$sid]:-}" =~ ^[0-9]+$ ]]; then from=$(( LIVE_TSINCE[$sid] / 1000 )) how="past the threshold %s min"
    else return 0; fi
    case "$status" in shell|busy|waiting) ;; *) return 0 ;; esac
    k="blocked $sid $from"; cur="$cur$k "
    [[ -z "${S[$k]+x}" ]] && (( now >= from && (now - from) / 60 >= _CR_IDLE_MIN )) || return 0
    S[$k]=1
    case "$status" in
        waiting) why="a dialog is up (record status waiting)" ;;
        *) if [[ "$turn" == mid ]]; then why="${LIVE_WHY[$sid]:-turn not over}"; else why="no transcript to judge the turn by"; fi ;;
    esac
    care_bg_shells "$pid"
    # shellcheck disable=SC2059 — how carries the %s for the minutes
    echo "CARE_RESTART_BLOCKED_${label}_$pid status $status ($(printf "$how" "$(( (now - from) / 60 ))")): $why; background: $BG — nothing typed, nothing killed"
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
            echo "CARE_RESTARTING_${label}_$pid${RESTART_NOTE[$sid]:+ ${RESTART_NOTE[$sid]}}"   # CFG-1700: the shell suffix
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
