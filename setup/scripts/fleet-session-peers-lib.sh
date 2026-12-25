#!/usr/bin/env bash
# fleet-session-peers-lib.sh — fleet-session.sh's send / read / list reach a session on the fleet's OTHER machine (CFG-1731).
# `send <project>` on one machine said "no live session" while the project's session ran on the other one, and the caller filed
# the line to the inbox. Now, when THIS machine has no session for the project, the machine where it runs is found and the verb
# runs there (fleet-session-peers.py: the AFOS hop, ssh with the pair's key to that machine's afos-remote.sh, whose fleet-session.sh
# applies the typing gate and logs the user's words there). Only when no machine runs it does the caller hear "no live session".
# `list` adds the other machines' sessions as "on <label>: <line>" (a shape AFOS's list parser skips).
# Never asked: with FLEET_SESSION_PEERS=off (AFOS, which reaches the machines itself, and afos-remote.sh, so a hop never hops
# back), inside an ssh forced command, without a machines config, or for a pid. Sourced by fleet-session.sh; not run.
# Env: FLEET_SESSION_PEERS, FLEET_SESSION_MACHINES, FLEET_SESSION_PEERS_PY, + fleet-session-peers.py's. Tests: test-fleet-session-peers-lib.sh

FS_PEERS_PY="${FLEET_SESSION_PEERS_PY:-$SCRIPT_DIR/fleet-session-peers.py}"
FP_RC=0 FP_LABEL="" FP_OUT="" FP_ERR="" FP_NOTE=""

# fp_on — 0 when the other machines may be asked (see the header)
fp_on() {
    [[ "${FLEET_SESSION_PEERS:-on}" != off && -z "${SSH_ORIGINAL_COMMAND-}" ]] || return 1
    [[ -f "${FLEET_SESSION_MACHINES:-$HOME/.config/afos/machines.json}" ]]
}

# fp_reach <verb> [k=v …] — <verb> for TARGET on the one other machine running it: FP_RC, FP_LABEL, FP_OUT, FP_ERR. 1 when no
# machine runs it (or none may be asked); FP_NOTE then names the machines that did not answer, for the "no live session" line.
fp_reach() {
    local o
    FP_RC=0 FP_LABEL="" FP_OUT="" FP_ERR="" FP_NOTE=""
    fp_on && [[ ! "$TARGET" =~ ^[0-9]+$ ]] || return 1
    o=$(python3 -I "$FS_PEERS_PY" route "$1" "$TARGET" "${@:2}" 2> "$FS_TMP") || FP_RC=$?
    FP_ERR=$(cat "$FS_TMP")
    if (( FP_RC == 1 )); then
        [[ -z "$FP_ERR" ]] || FP_NOTE=" ($(paste -sd';' <<< "$FP_ERR" | sed 's/;/; /g'))"
        return 1
    fi
    FP_LABEL="${o%%$'\n'*}"; FP_OUT=""; [[ "$o" != *$'\n'* ]] || FP_OUT="${o#*$'\n'}"
    return 0
}

# fp_answer [mark] — the other machine's answer as a local one: its stdout ("mark": " (on <label>)" after the first line), or its
# refusal's last line through die with its exit code (2 / 3 / 4; anything else is 4)
fp_answer() {
    local msg first
    if (( FP_RC != 0 )); then
        msg=$(grep -v '^$' <<< "$FP_ERR" | tail -n 1); msg="${msg#fleet-session: }"
        case "$FP_RC" in 2|3|4) ;; *) FP_RC=4 ;; esac
        die "${msg:-the other machine gave no reason}${FP_LABEL:+ (on $FP_LABEL)}" "$FP_RC"
    fi
    [[ -n "$FP_OUT" ]] || return 0
    if [[ "${1:-}" == mark ]]; then
        first="${FP_OUT%%$'\n'*}"; echo "$first (on $FP_LABEL)"
        [[ "$FP_OUT" != *$'\n'* ]] || printf '%s\n' "${FP_OUT#*$'\n'}"
    else printf '%s\n' "$FP_OUT"; fi
}

# fp_list — the other machines' sessions, "on <label>: <line>" (and "on <label>: not reachable (…)"); nothing when not asked
fp_list() { fp_on || return 0; python3 -I "$FS_PEERS_PY" list 2>/dev/null; return 0; }
