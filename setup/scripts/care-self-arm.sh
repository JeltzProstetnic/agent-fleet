#!/usr/bin/env bash
# care-self-arm.sh — fleet-care arms care for ITSELF at its own start (CFG-1634 slice 2 A0; closes CFG-1643).
#
# The owner 2026-12-22 (Q-1634-Z8FC): "fleet-care arms care at its own start when no live caretaker exists". Run by
# setup/scripts/fleet-care.sh (fc_care_start → fc_self_arm) at the background fleet-care's FIRST SessionStart — never for
# a hand-started session, never on a later SessionStart (a /clear) of the same process, so a `care off` the user typed
# stays off until fleet-care itself starts again (a reboot, an `up` after an `end`).
#   care-self-arm.sh <claude pid> [<cwd>]
# <claude pid> is fleet-care's own Claude Code process — the hook's ancestor walk found it (fc_claude_above) and proved it
# sits in the fleet-fleet-care pane. It becomes CARE_CLAUDE_PID, so lib-care.sh's care_my_pid names it and the owner
# written to ~/.afd-care (field 3) is exactly the pid a `care` typed in that session would record: the watch's `mine`,
# the typing gate's caretaker check and `afx care status` all key on it. <cwd> names the project when no record exists yet.
# Under ONE care lock (care_locked), reading the same state the prompt hook reads:
#   no ~/.afd-care, or one that is off      → _care_arm_locked with no words: a fresh arming at the bare-`care` default
#                                             (~/.afd-care-default, else CARE_DEFAULT_THRESHOLD, else 75), every session
#   a shift whose owner pid is dead (or -)   → _care_takeover_locked: state, epoch, threshold and scope kept, owner = <pid>
#                                             (the CFG-1643 case: a reboot left the shift to a dead caretaker)
#   a shift whose owner lives, or is <pid>   → nothing, byte-identical (a live caretaker, any session, is never touched)
# stdout: the lib's own CARE_ARMED / CARE_TAKEOVER line (the line a typed care gives, so session-care.md §Prepare and
# §Takeover apply unchanged) with ` [self-armed at fleet-care's start (CFG-1634): <why>]` appended — ONE line, which
# check 99 (global/hooks/checks/99-fleet-care.sh) carries into fleet-care's SessionStart context; nothing when nothing
# changed; `CARE_SELF_ARM: FAILED …` when the lock was busy or the file could not be written. One care-log line always:
# `care-self-arm by=fleet-care project=<me> pid=<pid> why=none|off|dead-owner|held|own result=armed|takeover|held|own|failed
# [from=<project>/<pid>]`. No Telegram, nothing typed anywhere.
# Exit: 0 done or nothing to do; 1 FAILED (nothing changed); 2 usage; 3 <pid> is not a live Claude Code process; 4
# lib-care.sh missing (CARE_LIB) or bash older than 4.2.
# Env: CARE_LIB (default the DEPLOYED ~/.claude/hooks/lib-care.sh, as care.sh; tests point it at the repo's) and
# lib-care.sh's knobs (CARE_FILE, CARE_STATE_DIR, CARE_LOG, CARE_PROC, CARE_LOCK_WAIT, CARE_DEFAULT_FILE, …).
# Tests: setup/tests/test-care-self-arm.sh; the call from fleet-care.sh: setup/tests/test-fleet-care.sh.

usage() {
    echo "usage: care-self-arm.sh <claude pid> [<cwd>] — arm care for that Claude Code session (fleet-care at its own start) unless a live caretaker holds this machine's shift; a dead owner's shift is taken over unchanged" >&2
    exit 2
}

# load_lib — lib-care.sh (and lib-afd-msg.sh beside it, for afd_project_of), as care.sh loads them
load_lib() {
    CARE_LIB="${CARE_LIB:-$HOME/.claude/hooks/lib-care.sh}"
    if (( BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 2) )) \
       && source "$CARE_LIB" 2>/dev/null; then
        source "$(dirname "$CARE_LIB")/lib-afd-msg.sh" 2>/dev/null || true
        return 0
    fi
    echo "CARE_SELF_ARM_BROKEN: lib-care.sh not loaded from $CARE_LIB (missing, or bash ${BASH_VERSION} is older than 4.2); nothing armed." >&2
    exit 4
}

# sa_record <pid> — SA_SID / SA_CWD from that session's record in its own config dir (CLAUDE_CONFIG_DIR from its environ,
# else this shell's, else the mirror), only when the record's procStart is that pid's start time (as care.sh read_record:
# an earlier process's record is ignored). Empty when there is none yet — Claude Code may write it after SessionStart.
sa_record() {
    local kv dir="" js="" ps="" st="" f=()
    SA_SID="" SA_CWD=""
    while IFS= read -r -d '' kv; do
        [[ "$kv" == CLAUDE_CONFIG_DIR=* ]] && { dir="${kv#*=}"; break; }
    done 2>/dev/null < "$CARE_P/$1/environ"
    dir="${dir:-${CLAUDE_CONFIG_DIR:-$HOME/.cc-mirror/mclaude/config}}"
    { IFS= read -r -d '' js < "$dir/sessions/$1.json"; } 2>/dev/null
    [[ -n "$js" ]] || return 0
    [[ "$js" =~ \"procStart\"[[:space:]]*:[[:space:]]*\"?([0-9]+) ]] && ps="${BASH_REMATCH[1]}"
    if [[ -n "$ps" ]] && { read -r st < "$CARE_P/$1/stat"; } 2>/dev/null; then
        st="${st##*) }"; read -r -a f <<< "$st"
        [[ "${f[19]-}" == "$ps" ]] || return 0     # field 22, the start time: an earlier process's record
    fi
    [[ "$js" =~ \"sessionId\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]] && SA_SID="${BASH_REMATCH[1]}"
    [[ "$js" =~ \"cwd\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" ]] && SA_CWD="${BASH_REMATCH[1]}"
    return 0
}

# fleet_gate <pid> — CFG-1667: the fleet's care switch decides first. `afd mode sync` (8 s; CARE_AFD names the CLI —
# tests a stand-in; none, an old server or an unreachable one: no gate, today's rule alone): an EXPLICIT fleet-wide care
# off (someone switched it; a never-switched fleet is no verdict) → nothing armed, one line says so (return 1); care on
# with a threshold → this machine's shift takes that threshold (the lib's default for this run).
fleet_gate() {
    local cli="${CARE_AFD:-$HOME/.local/bin/afd}" out
    [[ -x "$cli" ]] || return 0
    out=$(timeout -k 2 8 "$cli" mode sync 2>/dev/null </dev/null) || return 0
    [[ "$out" == *"fleet rev "* ]] || return 0
    if [[ "$out" == *"care off"* && "$out" != *"(never switched)"* ]]; then
        care_log "care-self-arm by=fleet-care pid=$1 why=fleet-off result=none"
        echo "CARE_SELF_ARM: the fleet-wide care switch is off (${out#*: }); nothing armed here — a typed care, afx care or a Telegram care switches it on for every machine (CFG-1667)."
        return 1
    fi
    [[ "$out" =~ care\ on\ \(threshold\ ([0-9]+)\ % ]] && CARE_DEFAULT_THRESHOLD="${BASH_REMATCH[1]}"
    return 0
}

# sa_locked <me> <sid> — under the care lock: read, decide, act. SA_WHY / SA_RESULT / SA_FROM / SA_NOTE set, the lib's
# line in SA_LINE (its side effects — care file, dedupe dir, beat, its own log line — happen as for a typed care).
# 1 when the lib reported FAILED.
sa_locked() {
    local me="$1" sid="$2"
    SA_WHY="" SA_RESULT="" SA_FROM="" SA_NOTE="" SA_LINE=""
    care_my_pid
    if care_read; then
        SA_FROM="$CARE_PROJECT/$CARE_OWNER"
        if care_is_owner "$sid"; then SA_WHY=own SA_RESULT=own; return 0; fi
        if care_alive "$CARE_OWNER"; then SA_WHY=held SA_RESULT=held; return 0; fi
        SA_WHY=dead-owner SA_NOTE="the caretaker $CARE_PROJECT (pid $CARE_OWNER) is gone"
        SA_LINE=$(_care_takeover_locked "$me" "$sid") && [[ "$SA_LINE" != *FAILED* ]] && SA_RESULT=takeover
    else
        if [[ -f "$CARE_F" ]]; then SA_WHY=off SA_NOTE="the care file held no armed or active shift"
        else SA_WHY=none SA_NOTE="no caretaking was on"; fi
        care_resolve_words      # no words: the bare-`care` default threshold, every live session, no AFK gate
        SA_LINE=$(_care_arm_locked "$me" "$sid") && [[ "$SA_LINE" != *FAILED* ]] && SA_RESULT=armed
    fi
    [[ -n "$SA_RESULT" ]] || { SA_RESULT=failed; return 1; }
}

main() {
    local pid="${1-}" cwd="${2-}" me rc=0
    [[ "$pid" =~ ^[0-9]+$ ]] || usage
    load_lib
    care_paths
    if ! care_alive "$pid"; then
        echo "care-self-arm: pid $pid is not a live Claude Code process, so it cannot own a shift; nothing armed." >&2
        exit 3
    fi
    export CARE_CLAUDE_PID="$pid"    # care_my_pid: the owner is the session this is run for, not this shell's ancestor
    fleet_gate "$pid" || exit 0      # CFG-1667: an explicit fleet-wide care off arms nothing
    sa_record "$pid"
    cwd="${SA_CWD:-${cwd:-$PWD}}"
    me=$(afd_project_of "$cwd" 2>/dev/null || basename "$cwd")
    care_locked sa_locked "$me" "$SA_SID" || rc=$?
    [[ "$SA_RESULT" == armed ]] && care_fleet_push on self-arm   # CFG-1667: the fleet switch follows a fresh arming (a no-op when on)
    if (( rc == CARE_LOCK_BUSY )); then
        SA_WHY="${SA_WHY:-lock-busy}" SA_RESULT=failed SA_FROM=""
        SA_LINE="CARE_SELF_ARM: FAILED — the care lock was busy (or flock is missing) at fleet-care's start; nothing armed. Check afx care status, and arm with afx care when nobody is caretaking."
    fi
    care_log "care-self-arm by=fleet-care project=$me pid=$pid why=$SA_WHY result=$SA_RESULT${SA_FROM:+ from=$SA_FROM}"
    case "$SA_RESULT" in
        armed|takeover) echo "$SA_LINE [self-armed at fleet-care's start (CFG-1634): $SA_NOTE]" ;;
        failed)         echo "$SA_LINE"; exit 1 ;;
    esac
    exit 0
}

main "$@"
