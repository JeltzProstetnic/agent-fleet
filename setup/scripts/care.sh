#!/usr/bin/env bash
# care.sh — the typed `care` / `care off` (CFG-1021), run by the model for THIS session (CFG-1031).
#
# The prompt hook (afk-deactivate.sh §1b) acts only when the user's WHOLE message is
# `care [projects] [50-90]` or `care off`. When a sentence clearly orders caretaking now ("take care
# of the alpha session for the night"), the model decides, and runs this from the session's own Bash:
#   care.sh                          arm: every live session, restart threshold 75 %
#   care.sh <project>… [<50-90>]     arm: those registry projects (a unique prefix works), that threshold
#   care.sh off                      end caretaking (any state, any session)
#   care.sh status                   CFG-1051: CARE_ALIVE (exit 0) / CARE_NONE / CARE_NOT_ACTIVE / CARE_DEAD (exit 1),
#                                    read-only — what a cared session checks before it sends RESTART
#   care.sh takeover                 CFG-1634: this session takes over the running caretaking without ending it
#   care.sh ledger add|done|list …   the caretaker's ledger of conditional orders (CFG-1467): handed to
#                                    care-ledger.sh beside this script, its exit code and output through; it
#                                    never arms or ends anything (`afx care ledger …`)
# It does exactly what that typed message does in the calling session: "care <words>" goes through
# lib-care.sh's own care_on_prompt, as a turn that is never harness-delivered — the same match, care
# lock, state file, owner and CARE_ARMED / CARE_ACTIVE / CARE_HELD / CARE_OFF / FAILED line on
# stdout, logged by=hook. The caller = the nearest ancestor whose comm starts with claude
# (care_my_pid). Where the hook reads its payload, care.sh reads that session's record,
# $CLAUDE_CONFIG_DIR/sessions/<pid>.json (default ~/.cc-mirror/mclaude/config): sessionId, and cwd
# (else $PWD), which names the project as the hook names it. A record whose procStart is not that
# pid's start time is an earlier process's and is ignored (session id unknown, as without one).
#
# Exit: 0 lib-care.sh answered (its CARE_* line is the result, a FAILED one included); 2 words a
# typed `care` would not act on (usage on stderr, nothing changed); 3 no Claude Code process among
# the callers (stderr; nothing armed for nobody); 4 lib-care.sh missing or bash older than 4.2.
# Env: CARE_LIB (default the DEPLOYED ~/.claude/hooks/lib-care.sh, never another copy; tests point
# it at the repo's), CLAUDE_CONFIG_DIR, and lib-care.sh's knobs (CARE_FILE, CARE_STATE_DIR,
# CARE_AFK_FILE, CARE_LOG, CARE_PROC, CARE_CLAUDE_PID, CARE_LOCK_WAIT, CARE_FLOCK, CARE_REGISTRY,
# CARE_CARETAKERS).
# Tests: setup/tests/test-care-cmd.sh

usage() {
    echo "usage: care.sh [off | <project>... [<50-90>] | status | takeover | ledger add|done|list …] — the words after a typed care: registry projects (a unique prefix works) and one restart threshold 50-90 (default: the machine's care default, else 75); off ends caretaking; ledger … keeps the caretaker's ledger (care-ledger.sh)" >&2
    exit 2
}

# load_lib — lib-care.sh (and lib-afd-msg.sh beside it, for afd_project_of, as the hook has it)
load_lib() {
    CARE_LIB="${CARE_LIB:-$HOME/.claude/hooks/lib-care.sh}"
    if (( BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 2) )) \
       && source "$CARE_LIB" 2>/dev/null; then
        source "$(dirname "$CARE_LIB")/lib-afd-msg.sh" 2>/dev/null || true
        return 0
    fi
    echo "CARE_CMD_BROKEN: lib-care.sh not loaded from $CARE_LIB (missing, or bash ${BASH_VERSION} is older than 4.2); nothing changed." >&2
    exit 4
}

# words_ok <prompt> — lib-care.sh would act on this message: `care off`, or `care` with words that
# resolve (care_on_prompt's own two tests). Checked first: an unmatched prompt would take its other
# path, which can consume the caretaker's tombstone.
words_ok() {
    care_match "$1"
    [[ "$CARE_MATCH" == off ]] && return 0
    [[ "$CARE_MATCH" == arm ]] && care_resolve_words ${CARE_WORDS[@]+"${CARE_WORDS[@]}"}
}

# read_record <pid> — REC_SID / REC_CWD from that session's record, when it is that pid's
read_record() {
    local js="" ps="" st="" f=() cfg="${CLAUDE_CONFIG_DIR:-$HOME/.cc-mirror/mclaude/config}"
    REC_SID="" REC_CWD=""
    { IFS= read -r -d '' js < "$cfg/sessions/$1.json"; } 2>/dev/null
    [[ -n "$js" ]] || return 0
    [[ "$js" =~ \"procStart\"[[:space:]]*:[[:space:]]*\"?([0-9]+) ]] && ps="${BASH_REMATCH[1]}"
    if [[ -n "$ps" ]] && { read -r st < "$CARE_P/$1/stat"; } 2>/dev/null; then
        st="${st##*) }"; read -r -a f <<< "$st"
        [[ "${f[19]-}" == "$ps" ]] || return 0     # field 22, the start time: an earlier process's record
    fi
    [[ "$js" =~ \"sessionId\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]] && REC_SID="${BASH_REMATCH[1]}"
    [[ "$js" =~ \"cwd\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" ]] && REC_CWD="${BASH_REMATCH[1]}"
    return 0
}

# status — CFG-1051 part 1: may a cared session send RESTART? One line, read-only: CARE_ALIVE (exit 0) only while
# caretaking is active and its caretaker pid still runs Claude Code (care_alive: a reused pid is dead too); else
# CARE_NONE / CARE_NOT_ACTIVE <state> / CARE_DEAD (exit 1) — then the session asks the user and sends one Telegram line.
status() {
    load_lib
    care_paths
    if ! care_read; then
        [[ -f "$CARE_F" ]] && { echo "CARE_NOT_ACTIVE off — no caretaker; ask the user"; return 1; }
        echo "CARE_NONE — no caretaker; ask the user"; return 1
    fi
    if [[ "$CARE_STATE" != active ]]; then echo "CARE_NOT_ACTIVE $CARE_STATE — no caretaker yet; ask the user"; return 1; fi
    if care_alive "$CARE_OWNER"; then
        echo "CARE_ALIVE pid $CARE_OWNER $CARE_PROJECT threshold $CARE_THRESHOLD scope ${CARE_SCOPE:-all}"; return 0
    fi
    echo "CARE_DEAD pid $CARE_OWNER ($CARE_PROJECT) is gone — ask the user and send one Telegram line; do not send RESTART"
    return 1
}

# takeover — CFG-1634: this session takes over the running (or armed) caretaking without ending it (lib-care's care_takeover)
takeover() {
    local cwd me
    load_lib
    care_paths
    care_my_pid
    if [[ -z "$CARE_MY_PID" ]]; then
        echo "care.sh: no Claude Code process among this command's callers, so there is no session to hand the shift to; nothing changed." >&2
        return 3
    fi
    read_record "$CARE_MY_PID"
    cwd="${REC_CWD:-$PWD}"
    me=$(afd_project_of "$cwd" 2>/dev/null || basename "$cwd")
    care_takeover "$me" "$REC_SID"
}

main() {
    local prompt="care" w cwd me
    # CFG-1467: `care ledger …` is the ledger command, never a care word; its exit code is ours
    if [[ "${1-}" == ledger ]]; then shift; exec "${BASH:-bash}" "$(dirname "${BASH_SOURCE[0]}")/care-ledger.sh" "$@"; fi
    if [[ "${1-}" == status && $# -eq 1 ]]; then status; exit $?; fi
    if [[ "${1-}" == takeover && $# -eq 1 ]]; then takeover; exit $?; fi
    for w in "$@"; do prompt="$prompt $w"; done
    load_lib
    words_ok "$prompt" || usage
    care_paths
    care_my_pid
    if [[ -z "$CARE_MY_PID" ]]; then
        echo "care.sh: no Claude Code process among this command's callers, so there is no session to make the caretaker; nothing changed. Run it from the session's own Bash tool." >&2
        exit 3
    fi
    read_record "$CARE_MY_PID"
    cwd="${REC_CWD:-$PWD}"
    me=$(afd_project_of "$cwd" 2>/dev/null || basename "$cwd")
    care_on_prompt "$prompt" "$me" "$REC_SID" ""
}

main "$@"
exit 0
