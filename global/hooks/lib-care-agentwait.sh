#!/usr/bin/env bash
# lib-care-agentwait.sh — watched sessions parked in Claude Code's foreground wait for their background agents (CFG-1775), beside lib-care.sh.
#
# A watched session, 2026-12-25 ~21:2x–22:1x: it ended a turn while its last background agent still ran (it polled a test log for
# 1.5 h); Claude Code drew "✻ Waiting for 1 background agent to finish", held the turn and took no line — SendMessage, AFOS lines and
# the caretaker's idle wakes reached it only when the agent ended. Its record said shell or busy; its transcript's turn_duration row
# carried pendingBackgroundAgentCount, which lib-rs-turn.py (CFG-1752's one rule) answers as mid-turn "waiting for N background
# agents to finish since <epoch|-> (oldest launched <epoch|->) — …". care_turn_state (lib-care-restart.sh, CFG-1700) puts that reason
# into LIVE_WHY[sid] for every shell or busy record, so such a session is never idle here — no CARE_IDLE, no restart; a wanted restart
# is CARE_RESTART_BLOCKED with that reason — and this lib tells the caretaker about the wait instead. Sourced by
# setup/scripts/care-watch.sh after lib-care-mode.sh; S is emit's mark set, LIVE its "pid sid label idle-since-ms pct status turn" lines.
# Event (into the watch's stdout):
#   CARE_AGENT_WAIT_<label>_<pid> <min> min (agents: <n>, oldest <age>)
#                                  the session has sat in that wait <min> whole minutes — once the wait has lasted CARE_AGENT_WAIT_MIN
#                                  minutes (15), then again every CARE_AGENT_WAIT_REPEAT minutes (30) while it lasts; <min> counted from
#                                  the turn's end (the turn_duration row's time; the record's statusUpdatedAt when the row has none),
#                                  <n> the agents Claude Code waits for, <age> how long the oldest of them has run ("1h31m", "17m";
#                                  "-" when the transcript's tail no longer holds its launch). Mark "agentwait <sid> <since> <k>", k
#                                  the lines told; pruned when the wait ends (a new turn, a new since, a new session id, gone).
# Knobs: CARE_AGENT_WAIT_MIN (min, 15; 0 or garbage = 15), CARE_AGENT_WAIT_REPEAT (min, 30; likewise), CARE_NOW (tests).
# Tests: setup/tests/test-care-agentwait.sh (the lib, and the watch end to end).

_CA_MIN="${CARE_AGENT_WAIT_MIN:-15}"; [[ "$_CA_MIN" =~ ^[0-9]+$ ]] && (( _CA_MIN > 0 )) || _CA_MIN=15
_CA_REPEAT="${CARE_AGENT_WAIT_REPEAT:-30}"; [[ "$_CA_REPEAT" =~ ^[0-9]+$ ]] && (( _CA_REPEAT > 0 )) || _CA_REPEAT=30
# lib-rs-turn.py's FORMAT (its module docstring; remote-session-nudge.sh rs_agent_reason parses the same)
_CA_RE='waiting for ([0-9]+) background agents? to finish since ([0-9]+|-) \(oldest launched ([0-9]+|-)\)'

# care_agentwait_parse <why> — AW_N, AW_SINCE (epoch s, or -), AW_LAUNCHED (epoch s, or -) from the transcript's reason; 1 for another reason
care_agentwait_parse() {
    AW_N="" AW_SINCE="" AW_LAUNCHED=""
    [[ "$1" =~ $_CA_RE ]] || return 1
    AW_N="${BASH_REMATCH[1]}" AW_SINCE="${BASH_REMATCH[2]}" AW_LAUNCHED="${BASH_REMATCH[3]}"
}

# care_agentwait_age <epoch|-> <now> — "<h>h<m>m" / "<m>m" since that epoch; "-" without one, or for a time ahead of the clock
care_agentwait_age() {
    local s
    [[ "$1" =~ ^[0-9]+$ ]] && (( $2 >= $1 )) || { echo -; return 0; }
    s=$(( $2 - $1 ))
    if (( s >= 3600 )); then echo "$(( s / 3600 ))h$(( s % 3600 / 60 ))m"; else echo "$(( s / 60 ))m"; fi
}

# _care_aw_told <agentwait sid since> — told = the lines told for that wait: its mark's k, else 0
_care_aw_told() {
    local k
    told=0
    for k in "${!S[@]}"; do [[ "$k" == "$1 "* && "${k##* }" =~ ^[0-9]+$ ]] && told="${k##* }"; done
    return 0
}

# care_agentwait_events — (S is emit's; LIVE, LIVE_WHY, LIVE_TSINCE) CARE_AGENT_WAIT_<label>_<pid> for every watched session whose turn
# ended into the agent wait CARE_AGENT_WAIT_MIN minutes ago or more, again every CARE_AGENT_WAIT_REPEAT; the marks of ended waits are pruned
care_agentwait_events() {
    local now l pid sid label since min n k told cur=" "
    printf -v now '%(%s)T' -1; now="${CARE_NOW:-$now}"
    for l in ${LIVE[@]+"${LIVE[@]}"}; do
        read -r pid sid label _ <<< "$l"
        care_agentwait_parse "${LIVE_WHY[$sid]:-}" || continue
        since="$AW_SINCE"
        [[ "$since" =~ ^[0-9]+$ ]] || { [[ "${LIVE_TSINCE[$sid]:-}" =~ ^[0-9]+$ ]] && since=$(( LIVE_TSINCE[$sid] / 1000 )); }
        [[ "$since" =~ ^[0-9]+$ ]] || continue
        k="agentwait $sid $since"; cur="$cur$k "
        (( now >= since )) || continue
        min=$(( (now - since) / 60 ))
        (( min >= _CA_MIN )) || continue
        n=$(( (min - _CA_MIN) / _CA_REPEAT + 1 ))
        _care_aw_told "$k"; (( n > told )) || continue
        echo "CARE_AGENT_WAIT_${label}_$pid $min min (agents: $AW_N, oldest $(care_agentwait_age "$AW_LAUNCHED" "$now"))"
        unset "S[$k $told]"; S["$k $n"]=1
    done
    for k in "${!S[@]}"; do
        [[ "$k" == "agentwait "* ]] || continue
        read -r _ sid since _ <<< "$k"
        [[ "$cur" == *" agentwait $sid $since "* ]] || unset 'S[$k]'
    done
    return 0
}
