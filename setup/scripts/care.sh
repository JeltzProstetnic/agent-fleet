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
#                                    read-only — is there a live caretaker, and for whom; CARE_ALIVE ends with
#                                    `address "<name>"`, the caretaker's current SendMessage address (CFG-1635)
#   care.sh address                  CFG-1635: the caretaker's CURRENT session name alone (its `sessions/<pid>.json`
#                                    `name`, read from its own config dir at call time — Claude Code renames a session
#                                    on every /clear, so a copied name goes stale); exit 1 + the CARE_* line on stderr
#                                    when there is no live caretaker, or no record with a name. For a message to the
#                                    caretaker; a request for something caretaking does goes through `ask` (below)
#   care.sh ask "<request>"          CFG-1638: queue a request for the caretaker (lib-care-restart.sh care_ask_add, in
#                                    the care state dir, with this session's pid, project, session id and context %);
#                                    the caretaker's watch prints CARE_ASK <label> <id> … to it at its next poll (2 min).
#                                    A request that is only "restart" / "early restart" is THIS session's restart at its
#                                    next idle moment, run by the watch itself (`cls-restart`), no caretaker turn needed.
#                                    Exit 1 with the status line (CARE_NONE / CARE_NOT_ACTIVE / CARE_DEAD) when nobody is
#                                    caretaking, or CARE_NOT_COVERED when the shift's scope leaves this session out
#   care.sh takeover                 CFG-1634: this session takes over the running caretaking without ending it
#   care.sh ledger add|done|list …   the caretaker's ledger of conditional orders (CFG-1467): handed to
#                                    care-ledger.sh beside this script, its exit code and output through; it
#                                    never arms or ends anything (`afx care ledger …`)
#   care.sh peer <machine> <kind> [text…] [--ordered <words>] [--sessions <json>]
#                                    CFG-1634 slice 2: one message to another machine's caretaker over the forced-command
#                                    key (`afx care peer z8 note "the GPU is free"`): handed to care-peer.sh beside this
#                                    script as `out <machine> <kind> --text "<the words>" …`, its exit code and JSON answer
#                                    through; `peer retry` resends its outbox. Nothing is typed anywhere; never arms or ends
#                                    anything; a going-down needs --ordered "<the user's words>"
#   care.sh mode [<burn|save>] [<warm|cold>]
#                                    CFG-1761: the caretaker's work mode — tokens burn|save × compute warm|cold (lib-care-mode.sh,
#                                    ~/.afd-care.mode, persists until changed; none ever set = save+warm, said so). No words:
#                                    read it (one CARE_MODE line). Words, in any order and case, each axis at most once (also
#                                    burn+warm): set the named axes, the other kept; under the care lock, logged. Never arms or
#                                    ends anything; needs no Claude Code ancestor. The user's typed words ('burn tokens', 'save
#                                    tokens', 'keep the GPUs warm', 'free the GPUs') set it through the prompt hook by themselves
#   care.sh gpu                      CFG-1761: a READ-ONLY summary of the fleet's GPU resources (care-gpu.sh beside this script):
#                                    one CARE_GPU line per registered GPU, then CARE_GPU_SUMMARY with the mode's GPU recipe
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
# typed `care` would not act on (usage on stderr, nothing changed), or `ask` without a request; 3 no Claude Code
# process among the callers (stderr; nothing armed or queued for nobody); 4 lib-care.sh (or, for `ask`,
# lib-care-restart.sh beside it) missing or bash older than 4.2.
# Env: CARE_LIB (default the DEPLOYED ~/.claude/hooks/lib-care.sh, never another copy; tests point
# it at the repo's), CLAUDE_CONFIG_DIR, and lib-care.sh's knobs (CARE_FILE, CARE_STATE_DIR,
# CARE_AFK_FILE, CARE_LOG, CARE_PROC, CARE_CLAUDE_PID, CARE_LOCK_WAIT, CARE_FLOCK, CARE_REGISTRY,
# CARE_CARETAKERS).
# Tests: setup/tests/test-care-cmd.sh

usage() {
    echo "usage: care.sh [off | <project>... [<50-90>] | status | address | ask \"<request>\" | takeover | ledger add|done|list … | peer <machine> <kind> [text…] [--ordered <words>] [--sessions <json>] | peer retry | mode [<burn|save>] [<warm|cold>] | gpu] — the words after a typed care: registry projects (a unique prefix works) and one restart threshold 50-90 (default: the machine's care default, else 75); off ends caretaking; status / address are read-only (the caretaker's state / its current SendMessage name); ask queues a request for the caretaker (\"restart\" = this session's restart at its next idle moment); ledger … keeps the caretaker's ledger (care-ledger.sh); peer … sends one message to another machine's caretaker (care-peer.sh); mode reads or sets the work mode, tokens burn|save and compute warm|cold, each axis at most once (CFG-1761); gpu is the read-only GPU summary (care-gpu.sh)" >&2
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

# record_dir_of <pid> — the config dir that pid records itself in: CLAUDE_CONFIG_DIR from its environ (a session on
# another account store, CFG-1635), else this shell's, else the mirror
record_dir_of() {
    local kv
    while IFS= read -r -d '' kv; do
        [[ "$kv" == CLAUDE_CONFIG_DIR=* ]] && { echo "${kv#*=}"; return 0; }
    done 2>/dev/null < "$CARE_P/$1/environ"
    echo "${CLAUDE_CONFIG_DIR:-$HOME/.cc-mirror/mclaude/config}"
}

# read_record <pid> — REC_SID / REC_CWD / REC_NAME (its current display name, as ListAgents shows it) from that
# session's record in its own config dir, when it is that pid's; REC_DIR = the dir read
read_record() {
    local js="" ps="" st="" f=()
    REC_SID="" REC_CWD="" REC_NAME=""; REC_DIR=$(record_dir_of "$1")
    { IFS= read -r -d '' js < "$REC_DIR/sessions/$1.json"; } 2>/dev/null
    [[ -n "$js" ]] || return 0
    [[ "$js" =~ \"procStart\"[[:space:]]*:[[:space:]]*\"?([0-9]+) ]] && ps="${BASH_REMATCH[1]}"
    if [[ -n "$ps" ]] && { read -r st < "$CARE_P/$1/stat"; } 2>/dev/null; then
        st="${st##*) }"; read -r -a f <<< "$st"
        [[ "${f[19]-}" == "$ps" ]] || return 0     # field 22, the start time: an earlier process's record
    fi
    [[ "$js" =~ \"sessionId\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]] && REC_SID="${BASH_REMATCH[1]}"
    [[ "$js" =~ \"cwd\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" ]] && REC_CWD="${BASH_REMATCH[1]}"
    [[ "$js" =~ \"name\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" ]] && REC_NAME="${BASH_REMATCH[1]}"   # up to an escaped quote
    return 0
}

# status — CFG-1051 part 1: is there a live caretaker? One line, read-only: CARE_ALIVE (exit 0) only while caretaking is
# active and its caretaker pid still runs Claude Code (care_alive: a reused pid is dead too); else CARE_NONE /
# CARE_NOT_ACTIVE <state> / CARE_DEAD (exit 1) — then a session that needs something asks the user instead (`ask` says so).
status_eval() {   # STATUS_LINE + status's exit code, in THIS shell (care_read's state and the caretaker's record stay loaded)
    load_lib
    care_paths
    if ! care_read; then
        [[ -f "$CARE_F" ]] && { STATUS_LINE="CARE_NOT_ACTIVE off — no caretaker; ask the user"; return 1; }
        STATUS_LINE="CARE_NONE — no caretaker; ask the user"; return 1
    fi
    if [[ "$CARE_STATE" != active ]]; then STATUS_LINE="CARE_NOT_ACTIVE $CARE_STATE — no caretaker yet; ask the user"; return 1; fi
    if care_alive "$CARE_OWNER"; then
        # CFG-1635: the caretaker's current SendMessage address, read now — never the name it had when it briefed you
        read_record "$CARE_OWNER"
        STATUS_LINE="CARE_ALIVE pid $CARE_OWNER $CARE_PROJECT threshold $CARE_THRESHOLD scope ${CARE_SCOPE:-all}${REC_NAME:+ address \"$REC_NAME\"}$(fleet_lead_note)$(mode_note)"; return 0
    fi
    STATUS_LINE="CARE_DEAD pid $CARE_OWNER ($CARE_PROJECT) is gone — no caretaker; ask the user and send one Telegram line"
    return 1
}
status() { local rc=0; status_eval || rc=$?; echo "$STATUS_LINE"; return "$rc"; }

# fleet_lead_note — CFG-1667 S4: " fleet-lead <machine>" from the CLI's cache of the fleet's care switch
# (~/.afd-care.fleet: "on|off <since> <threshold|-> <lead|->"); nothing without the cache or a lead
fleet_lead_note() {
    local st="" since="" th="" lead=""
    { read -r st since th lead < "$HOME/.afd-care.fleet"; } 2>/dev/null || return 0
    [[ -n "$lead" && "$lead" != - ]] && printf ' fleet-lead %s' "$lead"
    return 0
}

# mode_note — CFG-1761: " mode <tag>" for the status line, "(default)" added while no mode was ever set; "" without the lib
mode_note() {
    declare -F care_mode_read >/dev/null || return 0
    care_mode_read || { printf ' mode %s+%s (default)' "$CARE_MODE_T" "$CARE_MODE_C"; return 0; }
    printf ' mode %s+%s' "$CARE_MODE_T" "$CARE_MODE_C"
}

# mode [<burn|save>] [<warm|cold>] — CFG-1761: read (no words) or set the work mode (lib-care-mode.sh care_mode_set, under the
# care lock, logged); words in any order and case, `burn+warm` split on +, each axis at most once, anything else is usage
mode() {
    local w p t="" c=""
    load_lib
    if ! declare -F care_mode_set >/dev/null; then
        echo "CARE_CMD_BROKEN: lib-care-mode.sh not found beside $CARE_LIB (redeploy: sync.sh deploy); nothing changed." >&2
        return 4
    fi
    care_paths; care_mode_paths
    if (( $# == 0 )); then care_mode_read || true; echo "CARE_MODE $(care_mode_text)"; return 0; fi
    for w in "$@"; do
        for p in ${w//+/ }; do
            case "${p,,}" in
                burn|save) [[ -z "$t" ]] || usage; t="${p,,}" ;;
                warm|cold) [[ -z "$c" ]] || usage; c="${p,,}" ;;
                *) usage ;;
            esac
        done
    done
    care_mode_set "$t" "$c" cmd
}

# ask <request> — CFG-1638: queue the request for the caretaker (care_ask_add, lib-care-restart.sh beside lib-care.sh): the
# watch prints CARE_ASK to it at its next poll; a request that is only "restart" / "early restart" is this session's own
# restart at its next idle moment, by the watch. Exit 1 + the status line when nobody is caretaking, or CARE_NOT_COVERED when
# the shift's scope leaves this session's label out; 2 without a request; 3 with no claude ancestor; 4 without the lib.
ask() {
    local text="${1-}" cwd me label pct="-" js="" f
    [[ -n "${text//[[:space:]]/}" ]] || usage
    if ! status_eval; then echo "$STATUS_LINE"; return 1; fi
    care_my_pid
    if [[ -z "$CARE_MY_PID" ]]; then
        echo "care.sh: no Claude Code process among this command's callers, so there is no session to ask for; nothing queued. Run it from the session's own Bash tool." >&2
        return 3
    fi
    if ! source "$(dirname "$CARE_LIB")/lib-care-restart.sh" 2>/dev/null; then
        echo "CARE_CMD_BROKEN: lib-care-restart.sh not found beside $CARE_LIB (redeploy: sync.sh deploy); nothing queued." >&2
        return 4
    fi
    read_record "$CARE_MY_PID"
    cwd="${REC_CWD:-$PWD}"
    me=$(afd_project_of "$cwd" 2>/dev/null || basename "$cwd")
    label="${cwd%/}"; label="${label%%/.claude/worktrees/*}"; label="${label##*/}"
    if [[ -n "$CARE_SCOPE" && " $CARE_SCOPE " != *" $label "* ]]; then
        echo "CARE_NOT_COVERED: caretaking ($CARE_PROJECT, pid $CARE_OWNER) covers $CARE_SCOPE, not $label — no caretaker for this session; ask the user"
        return 1
    fi
    f="${CONTEXT_BUDGET_DIR:-$HOME/.claude}/.context-budget-${REC_SID:-none}.json"
    { IFS= read -r -d '' js < "$f"; } 2>/dev/null
    [[ "$js" =~ \"pct\"[[:space:]]*:[[:space:]]*([0-9]+) ]] && pct="${BASH_REMATCH[1]}"
    if ! care_ask_add "$CARE_MY_PID" "$me" "${REC_SID:--}" "$pct" "$text"; then
        echo "CARE_ASK: FAILED — $CARE_D/ask could not be written; nothing queued."
        return 1
    fi
    if [[ "$ASK_KIND" == restart ]]; then
        echo "CARE_ASKED $ASK_ID (restart): the caretaker's ($CARE_PROJECT) watch restarts this session by cls at its next idle moment — its next poll (2 min) after your turn has ended; push your handover first, then end the turn."
    else
        echo "CARE_ASKED $ASK_ID: the caretaker ($CARE_PROJECT, pid $CARE_OWNER) is told at its next poll (2 min) and answers you: $text"
    fi
}

# address — CFG-1635: the caretaker's current session name, the `to` of a SendMessage to it, on stdout alone (exit 0).
# Exit 1 with status's own CARE_* line on stderr when nobody is caretaking, or with one line when the live caretaker's
# record (in its own config dir) is missing, another process's, or carries no name yet.
address() {
    if ! status_eval; then echo "$STATUS_LINE" >&2; return 1; fi
    if [[ -z "$REC_NAME" ]]; then
        echo "care address: no session record with a name for caretaker pid $CARE_OWNER ($CARE_PROJECT) in $REC_DIR/sessions — SendMessage by its ListAgents name, or wait for Claude Code to write its record" >&2
        return 1
    fi
    echo "$REC_NAME"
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

# peer <machine> <kind> [text…] [--ordered <words>] [--sessions <json>] | peer retry — CFG-1634 S2: the words that are not
# options are the message text; handed to care-peer.sh out (or retry) beside this script, which does the rest
peer() {
    local cp text="" to kind args=()
    cp="$(dirname "${BASH_SOURCE[0]}")/care-peer.sh"
    if [[ "${1-}" == retry && $# -eq 1 ]]; then exec "${BASH:-bash}" "$cp" retry; fi
    (( $# >= 2 )) || usage
    to="$1" kind="$2"; shift 2
    # CFG-1793: `peer <machine> order <project> "<text>"` — the first word is the project
    if [[ "$kind" == order && $# -ge 1 && "$1" != --* ]]; then args+=(--sessions "[\"$1\"]"); shift; fi
    while (( $# )); do
        case "$1" in
            --text|--ordered|--sessions) (( $# >= 2 )) || usage; args+=("$1" "$2"); shift 2 ;;
            *) text="${text:+$text }$1"; shift ;;
        esac
    done
    [[ -z "$text" ]] || args+=(--text "$text")
    exec "${BASH:-bash}" "$cp" out "$to" "$kind" ${args[@]+"${args[@]}"}
}

main() {
    local prompt="care" w cwd me
    # CFG-1467: `care ledger …` is the ledger command, never a care word; its exit code is ours
    if [[ "${1-}" == ledger ]]; then shift; exec "${BASH:-bash}" "$(dirname "${BASH_SOURCE[0]}")/care-ledger.sh" "$@"; fi
    if [[ "${1-}" == peer ]]; then shift; peer "$@"; fi   # CFG-1634 S2: execs care-peer.sh, or usage (exit 2)
    if [[ "${1-}" == mode ]]; then shift; mode "$@"; exit $?; fi   # CFG-1761: the work mode
    if [[ "${1-}" == gpu ]]; then (( $# == 1 )) || usage; exec "${BASH:-bash}" "$(dirname "${BASH_SOURCE[0]}")/care-gpu.sh"; fi
    if [[ "${1-}" == status && $# -eq 1 ]]; then status; exit $?; fi
    if [[ "${1-}" == address && $# -eq 1 ]]; then address; exit $?; fi
    if [[ "${1-}" == ask ]]; then shift; ask "$*"; exit $?; fi   # CFG-1638: the words after ask are the request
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
