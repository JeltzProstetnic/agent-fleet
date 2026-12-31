# shellcheck shell=bash
# lib-afd-msg-modes.sh — part of lib-afd-msg.sh: the Telegram mode commands (`afk`, `dnd`, `care off`, `loop off`,
# `re-ask`), the fleet events the CLI mirrored here (CFG-1667) and the slow commands run once a batch is filed.
# Moved unchanged out of lib-afd-msg.sh at its 600-line split (CFG-171, CFG-1788, 2026-12-31). Sourced only by
# lib-afd-msg.sh, which fails closed without it; callers keep sourcing lib-afd-msg.sh alone.

# _afd_afk_switch <on|off> [afd cli] — set or clear the AFK flag from Telegram, logged, confirmed by the CLI (CFG-1662). A switch-off leaves
# its time in ~/.afd-afk.off, which the other sessions' AFK_CHANGED line shows (CFG-1036).
_afd_afk_switch() {
    if [[ "$1" == on ]]; then
        date -Iseconds > "$HOME/.afd-afk" 2>/dev/null
    else
        rm -f "$HOME/.afd-afk"
        date '+%Y-%m-%dT%H:%M:%S%z' > "$HOME/.afd-afk.off" 2>/dev/null
        _afd_parked_lib && parked_user_back afk-off   # CFG-1430: the user's return asks the parked decisions
    fi
    # CFG-1662: confirm on Telegram, naming the host (the CLI posts past the DND hold); _AFD_AFK_TOKEN = afk:<on|off>, :noack
    # when that failed — the consuming session is then told to confirm itself
    _AFD_AFK_TOKEN="afk:$1"
    [[ -x "${2:-}" ]] && { timeout -k 2 45 "$2" afk "$1" --ack >/dev/null 2>&1 || _AFD_AFK_TOKEN="afk:$1:noack"; }
    mkdir -p "$HOME/.claude/logs" 2>/dev/null
    echo "$(date +%Y-%m-%dT%H:%M:%S%z) afk-$1 by=telegram${_AFD_AFK_TOKEN#afk:$1}" >> "$HOME/.claude/logs/afk.log" 2>/dev/null
}

# _afd_dnd_switch <cli> <on|off> — a Telegram-only `dnd` / `dnd off` (CFG-1035): the CLI sets or
# clears ~/.afd-dnd and, at off, sends the digest (bounded: one network call per persona; a kill
# loses nothing, the CLI recovers the claim next time). --ack: the flag is per machine and the
# command landed on whichever one polled first, so the CLI tells the user which host it took
# effect on. Logged. _AFD_DND_TOKEN = dnd:on | dnd:off; :noack when the switch took effect but the
# acknowledgement could not be sent (CLI exit 3), :failed when the CLI did not succeed.
_afd_dnd_switch() {
    local rc=0
    _AFD_DND_TOKEN="dnd:$2"
    timeout -k 2 45 "$1" dnd "$2" --ack >/dev/null 2>&1 || rc=$?
    case "$rc" in 0) ;; 3) _AFD_DND_TOKEN="dnd:$2:noack" ;; *) _AFD_DND_TOKEN="dnd:$2:failed" ;; esac
    mkdir -p "$HOME/.claude/logs" 2>/dev/null
    echo "$(date +%Y-%m-%dT%H:%M:%S%z) dnd-$2 by=telegram${_AFD_DND_TOKEN##dnd:$2}" >> "$HOME/.claude/logs/afk.log" 2>/dev/null
    return 0
}

# _afd_care_off [by] — a Telegram-only `care off` (by=telegram, the default), or the fleet's (by=fleet, CFG-1667): end
# caretaking through lib-care.sh (logged by=<by>). _AFD_CARE_TOKEN = care:off (another session was the caretaker),
# care:off:owner (this one was), care:off:none (it was not on) or care:off:failed (the care lock was busy).
# 1 when the lib cannot be loaded (or bash < 4.2): the caller queues the text.
_afd_care_off() {
    _afd_fleet_care_lib || return 1
    care_disarm "${1:-telegram}" >/dev/null 2>&1 || true
    case "${CARE_OFF_RESULT:-}" in
        owner|none|failed) _AFD_CARE_TOKEN="care:off:$CARE_OFF_RESULT" ;;
        *) _AFD_CARE_TOKEN="care:off" ;;
    esac
    return 0
}

# _afd_fleet_care_lib — lib-care.sh on first need (bash 4.2+); 1 when it cannot load
_afd_fleet_care_lib() {
    (( BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 2) )) || return 1
    declare -F care_disarm >/dev/null || source "$(dirname "${BASH_SOURCE[0]}")/lib-care.sh" 2>/dev/null || return 1
    declare -F care_disarm >/dev/null
}

_afd_fleet_log() { mkdir -p "$HOME/.claude/logs" 2>/dev/null; echo "$(date +%Y-%m-%dT%H:%M:%S%z) $*" >> "$HOME/.claude/logs/afk.log" 2>/dev/null; return 0; }

# _afd_csv — stdin lines → one comma-separated line (no trailing newline; empty lines dropped)
_afd_csv() { local out="" l; while IFS= read -r l; do [[ -n "$l" ]] && out="${out:+$out,}$l"; done; printf '%s' "$out"; }

# _afd_fleet_dnd_end <me> — DND ended elsewhere in the fleet (CFG-1667): lib-dnd.sh's end for this machine — the flag
# is gone already and AFK follows the server; this stamps the end (DND_END wakes the sessions holding parked decisions)
# and, with AFK staying on, the one Telegram line of lib-parked.sh. This machine's own digest is the CLI's `dnd flush`,
# spawned by the poll that mirrored the change (Q-1667-DIGEST: one per machine for now).
_afd_fleet_dnd_end() {
    declare -F dnd_end_extras >/dev/null || source "$(dirname "${BASH_SOURCE[0]}")/lib-dnd.sh" 2>/dev/null || return 0
    declare -F dnd_end_extras >/dev/null && { dnd_paths; dnd_end_extras fleet "${1:-}"; }
    return 0
}

# _afd_fleet_care_on <threshold|-> — care switched on fleet-wide (CFG-1667; Q-1667-CAREUP, the owner: "Start it
# automatically"): this machine gets its shift — fleet-care running here: care-self-arm.sh for its pid (a live caretaker
# of any session: untouched); fleet-care stopped: fleet-care.sh up, detached (it self-arms at its start). _AFD_FC_RESULT =
# armed | takeover | held | starting | none (no fleet-care script on this machine) | failed. The scripts: AFD_FLEET_CARE_SH /
# AFD_CARE_SELF_ARM_SH (tests), else the config repo's setup/scripts (lib-detect-repo.sh).
_afd_fleet_care_on() {
    local t="${1:-}" repo="" fc sa st pid="" out rc=0
    _AFD_FC_RESULT=none
    source "$(dirname "${BASH_SOURCE[0]}")/lib-detect-repo.sh" 2>/dev/null && repo=$(_detect_config_repo 2>/dev/null)
    fc="${AFD_FLEET_CARE_SH:-${repo:+$repo/setup/scripts/fleet-care.sh}}"
    sa="${AFD_CARE_SELF_ARM_SH:-${repo:+$repo/setup/scripts/care-self-arm.sh}}"
    [[ -n "$fc" && -f "$fc" ]] || return 0
    st=$(timeout -k 1 10 bash "$fc" status 2>/dev/null </dev/null) || true
    [[ "$st" =~ running\ pid=([0-9]+) ]] && pid="${BASH_REMATCH[1]}"
    if [[ -n "$pid" && -f "$sa" ]]; then
        [[ "$t" =~ ^(5[0-9]|6[0-9]|7[0-9]|8[0-9]|90)$ ]] && export CARE_FLEET_THRESHOLD="$t"
        out=$(timeout -k 2 20 bash "$sa" "$pid" 2>/dev/null </dev/null) || rc=$?
        unset CARE_FLEET_THRESHOLD
        case "$rc $out" in
            "0 CARE_TAKEOVER"*) _AFD_FC_RESULT=takeover ;;
            "0 CARE_ARMED"*)    _AFD_FC_RESULT=armed ;;
            "0 ")               _AFD_FC_RESULT=held ;;      # a live caretaker holds this machine's shift already
            *)                  _AFD_FC_RESULT=failed ;;
        esac
    else
        (setsid bash "$fc" up </dev/null >/dev/null 2>&1 &)
        _AFD_FC_RESULT=starting
    fi
    return 0
}

# _afd_fleet_care_threshold <n> — the fleet's restart threshold changed while care is on: this machine's shift takes it
_afd_fleet_care_threshold() {
    [[ "${1:-}" =~ ^(5[0-9]|6[0-9]|7[0-9]|8[0-9]|90)$ ]] && _afd_fleet_care_lib || return 0
    care_paths
    [[ -f "$CARE_F" ]] || return 0
    care_locked _care_set_threshold "$1" >/dev/null 2>&1 || true
    return 0
}

# _afd_fleet_events <me> — CFG-1667: the fleet transitions the CLI mirrored into this machine's flags on this poll
# ($AFD_MSG_DIR/.fleet/events, one line each; taken by rename, so a second hook polling at once sees nothing): the bash
# side effects a local switch runs, and one token per line in _AFD_FLEET_TOKENS (space-separated) for the caller:
#   afk off            the user's return (lib-parked.sh parked_user_back)      fleet:afk:off
#   afk on                                                                    fleet:afk:on
#   dnd on             (the CLI wrote the flag and ~/.afd-dnd.afk-before)      fleet:dnd:on
#   dnd off            lib-dnd.sh's end (_afd_fleet_dnd_end)                  fleet:dnd:off
#   care on <t>        this machine's shift (_afd_fleet_care_on)              fleet:care:on:<armed|takeover|held|starting|none|failed>
#   care off           care_disarm fleet                                      fleet:care:off[:owner|:none|:failed|:nolib]
#   care threshold <n> this machine's shift takes it                          fleet:care:threshold:<n>
#   dropped <m> <on|off>  an offline switch the server did not take           fleet:dropped:<m>:<on|off>
_afd_fleet_events() {
    local f="$(_afd_msg_dir)/.fleet/events" mine line kind a b old pid now
    _AFD_FLEET_TOKENS=""
    # Review L1: a hook killed mid-way (SIGKILL and Claude Code's hook timeout skip traps) strands its taken copy
    # events.<pid> with the transitions in it — a dead owner's lines (or a copy older than 2 min, whatever its pid
    # says) are queued again here; a live hook's copy is its own.
    now=$(date +%s)
    for old in "$f".[0-9]*; do
        [[ -f "$old" ]] || continue
        pid="${old##*.}"
        [[ "$pid" =~ ^[0-9]+$ && "$pid" != "$$" ]] || continue
        if kill -0 "$pid" 2>/dev/null && (( now - $(stat -c %Y "$old" 2>/dev/null || echo "$now") < 120 )); then continue; fi
        cat "$old" >> "$f" 2>/dev/null && rm -f "$old"
    done
    [[ -s "$f" ]] || return 0
    mine="$f.$$"
    mv -f "$f" "$mine" 2>/dev/null || return 0
    while IFS= read -r line; do
        read -r kind a b <<< "$line"
        case "$kind $a" in
            "afk off")        _afd_parked_lib && parked_user_back afk-off; _afd_fleet_log "afk-off by=fleet"; _AFD_FLEET_TOKENS+=" fleet:afk:off" ;;
            "afk on")         _afd_fleet_log "afk-on by=fleet"; _AFD_FLEET_TOKENS+=" fleet:afk:on" ;;
            "dnd on")         _afd_fleet_log "dnd-on by=fleet"; _AFD_FLEET_TOKENS+=" fleet:dnd:on" ;;
            "dnd off")        _afd_fleet_dnd_end "$1"; _AFD_FLEET_TOKENS+=" fleet:dnd:off" ;;
            "care on")        _afd_fleet_care_on "$b"; _AFD_FLEET_TOKENS+=" fleet:care:on:$_AFD_FC_RESULT" ;;
            "care off")       if _afd_care_off fleet; then _AFD_FLEET_TOKENS+=" fleet:${_AFD_CARE_TOKEN}"; else _AFD_FLEET_TOKENS+=" fleet:care:off:nolib"; fi ;;
            "care threshold") _afd_fleet_care_threshold "$b"; _AFD_FLEET_TOKENS+=" fleet:care:threshold:$b" ;;
            "dropped "*)      [[ -n "$a" && -n "$b" ]] && _AFD_FLEET_TOKENS+=" fleet:dropped:$a:$b" ;;
        esac
    done < "$mine"
    rm -f "$mine"
    _AFD_FLEET_TOKENS="${_AFD_FLEET_TOKENS# }"
    return 0
}

# _afd_loop_off <tag> — a Telegram-only `loop off` (CFG-1257): end the loops of the project <tag> names (a
# unique prefix works), every loop on this machine without one. _AFD_LOOP_TOKEN = loop:off:<n ended>. 1 when
# lib-loop.sh cannot load (or bash < 4.2): the caller queues the text.
_afd_loop_off() {
    local scope=all
    (( BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 2) )) || return 1
    declare -F loop_disarm >/dev/null || source "$(dirname "${BASH_SOURCE[0]}")/lib-loop.sh" 2>/dev/null || return 1
    declare -F loop_disarm >/dev/null || return 1
    [[ -z "${1-}" ]] || scope=$(_afd_resolve_target "${1,,}"); scope="${scope:-$1}"
    loop_disarm telegram "$scope" >/dev/null 2>&1 || true
    _AFD_LOOP_TOKEN="loop:off:${LOOP_OFF_N:-0}"
}

# _afd_parked_lib — load lib-parked.sh (CFG-1430: the user's return stamps) on first need; 1 when it cannot load
_afd_parked_lib() {
    declare -F parked_user_back >/dev/null || source "$(dirname "${BASH_SOURCE[0]}")/lib-parked.sh" 2>/dev/null || return 1
    declare -F parked_user_back >/dev/null
}

# _afd_dnd_end — DND ended by the user's Telegram message (CFG-1257): lib-dnd.sh's end after the CLI's `dnd off`
_afd_dnd_end() {
    declare -F dnd_end_extras >/dev/null || source "$(dirname "${BASH_SOURCE[0]}")/lib-dnd.sh" 2>/dev/null || return 0
    declare -F dnd_end_extras >/dev/null && { dnd_paths; dnd_end_extras telegram "${_AFD_DND_ME:-}"; }   # the consumer: the notice's tag
    return 0
}

# _afd_asked_lib — load lib-afd-asked.sh (CFG-1034) on first need; 1 when it cannot load.
_afd_asked_lib() {
    declare -F afd_reask >/dev/null || source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-asked.sh" 2>/dev/null
    declare -F afd_reask >/dev/null
}

# _afd_reask <cli> — a Telegram-only `re-ask`: _AFD_REASK_TOKEN = reask:<re-sent>:<defaults
# summarised>. 1 when the lib cannot be loaded: the caller queues the text.
_afd_reask() {
    local n="" m=""
    _afd_asked_lib || return 1
    read -r n m <<< "$(afd_reask "$1")"
    _AFD_REASK_TOKEN="reask:${n:-0}:${m:-0}"
}

# _afd_run_later <cli> <command>… — the slow Telegram commands (a dnd switch with its digest, re-ask
# with one call per question), in order, only once every consumed line is filed: `afd messages`
# has already acknowledged the batch on the server, so a kill while they ran lost the lines after
# them (review #6). Sets _AFD_LATER_DND and _AFD_LATER_REASK to their status tokens. Then it sends the
# notices of messages that answered neither of two waiting questions (CFG-1039, Q-1039-4), one line
# each from afd_route_messages' _AFD_RR_NOTICES, each already tagged with the project the message
# pointed at (review 3 N-1), so a Telegram Reply to it goes there.
_afd_run_later() {
    local cli="$1" c n; shift
    _AFD_LATER_DND="" _AFD_LATER_REASK=""
    for c in "$@"; do
        case "$c" in
            dnd:end) _afd_dnd_switch "$cli" off; _afd_dnd_end; _AFD_LATER_DND="dnd:end${_AFD_DND_TOKEN#dnd:off}" ;;
            dnd:*) _afd_dnd_switch "$cli" "${c#dnd:}"; _AFD_LATER_DND="$_AFD_DND_TOKEN" ;;
            reask) _afd_reask "$cli" && _AFD_LATER_REASK="$_AFD_REASK_TOKEN" ;;
        esac
    done
    while IFS= read -r n; do
        [[ -n "$n" ]] && timeout -k 2 45 "$cli" notify all "$n" --channel telegram --type info >/dev/null 2>&1
    done <<< "${_AFD_RR_NOTICES:-}"
    return 0
}
