#!/usr/bin/env bash
# lib-autocls.sh — AFOS's automatic cls, the session's own side (CFG-1242 S2). Sourced by context-budget.sh
# (UserPromptSubmit) and afd-idle-wake.sh (Stop: the idle waiter); setup/scripts/shutdown-follow.sh reads the same
# flag in pure bash (sf_autocls_active). Needs lib-care.sh beside it for the claude pid (care_my_pid).
#
# The typing gate (CFG-1028) lets no keystroke into another session on a consent given once in advance, and AFOS's
# Settings switch "automatic cls" is exactly that — so AFOS never types `cls`. It RECORDS the due cls as a flag the
# session's own hooks read, the session runs its own full `cls`, and after "Shutdown complete. Next: /clear" the
# shutdown-follow watcher — a session typing into ITSELF, not gated — types /clear and `startup`. The owner (2026-12-04
# ~00:4x): cls at 60 % once the session has been idle more than 15 min; at 80 % after a 10-second countdown a click
# postpones to the end of the session's next turn; at 90 % at once; a session under care is care's, a looping one
# the loop's (AFOS writes no flag for them: aos/autocls.py).
# The flag: $AUTOCLS_STATE_DIR/<claude pid> (default ~/.afd-autocls.d), key=value lines like the loop's state, keyed
# by the claude pid because it survives cls → /clear while the session id does not. Keys: state sid pct reason at
# ends turn_at postponed woken_at. States:
#   countdown  AFOS: 80 % reached, the 10-second countdown runs (ends=<epoch>) — AFOS's clock, the hooks leave it
#   due        AFOS: the cls is due (reason idle | countdown | immediate) — the waiter wakes an IDLE session with
#              AUTO_CLS_DUE on stderr (exit 2), or the prompt hook says it in the next turn; either way once
#   postponed  AFOS: the countdown was clicked — the cls moves to the end of the session's NEXT turn: the prompt hook
#              stamps that turn's start (turn_at) and says AUTO_CLS_POSTPONED; the waiter that started at its end
#              (its own start >= turn_at — an older waiter alive through the turn never qualifies) turns it due
#   woken      the waiter woke the session; the prompt hook of that turn marks it running and adds nothing
#   running    the session was told once; nothing is said again (AFOS drops a flag whose cls never came)
# A flag whose sid is not this session's is a finished cls (the session was cleared): removed, nothing said. A
# session whose record (CLAUDE_CONFIG_DIR/sessions/<pid>.json) is busy or waiting at a dialog is never woken: the
# turn's own end starts the next waiter. Fast path (no state dir entries): pure bash, nothing read.
# Knobs: AUTOCLS_STATE_DIR, CLAUDE_CONFIG_DIR (the record), lib-care.sh's CARE_CLAUDE_PID (tests).

_AUTOCLS_LIB_DIR="$(dirname "${BASH_SOURCE[0]}")"
_AUTOCLS_KEYS="state sid pct reason at ends turn_at postponed woken_at"
AUTOCLS_DOC="knowledge/session-care.md §Automatic cls"
AUTOCLS_LINE=""

autocls_paths() { AUTOCLS_D="${AUTOCLS_STATE_DIR:-$HOME/.afd-autocls.d}"; }

# autocls_any — 0 when any session's flag exists (else the pure-bash fast path: nothing to do)
autocls_any() { autocls_paths; compgen -G "$AUTOCLS_D/[0-9]*" >/dev/null; }

# autocls_read <pid> — the flag into AC_<KEY> (upper-cased keys); 1 when there is none or no state line
autocls_read() {
    local k v f="$AUTOCLS_D/$1"
    for k in $_AUTOCLS_KEYS; do printf -v "AC_${k^^}" '%s' ""; done
    [[ -f "$f" ]] || return 1
    while IFS='=' read -r k v || [[ -n "$k" ]]; do
        [[ " $_AUTOCLS_KEYS " == *" $k "* ]] && printf -v "AC_${k^^}" '%s' "$v"
    done < "$f" 2>/dev/null
    [[ -n "$AC_STATE" ]]
}

# autocls_write <pid> — the AC_<KEY> vars into the flag, atomically (temp + rename); 1 when it cannot be written
autocls_write() {
    local k v tmp="$AUTOCLS_D/$1.tmp.$$" out=""
    for k in $_AUTOCLS_KEYS; do v="AC_${k^^}"; out+="$k=${!v}"$'\n'; done
    mkdir -p "$AUTOCLS_D" 2>/dev/null
    if printf '%s' "$out" > "$tmp" 2>/dev/null && mv -f "$tmp" "$AUTOCLS_D/$1" 2>/dev/null; then return 0; fi
    rm -f "$tmp" 2>/dev/null; return 1
}

# autocls_pid — AC_PID = this session's claude pid (lib-care.sh care_my_pid: the claude ancestor, CARE_CLAUDE_PID in tests)
autocls_pid() {
    declare -F care_my_pid >/dev/null || source "$_AUTOCLS_LIB_DIR/lib-care.sh" 2>/dev/null || return 1
    care_my_pid; AC_PID="${CARE_MY_PID:-}"
    [[ -n "$AC_PID" ]]
}

# autocls_record_status <pid> — AC_STATUS = the session record's status (idle | busy | waiting; empty when unreadable)
autocls_record_status() {
    local f="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/sessions/$1.json" js=""
    AC_STATUS=""
    { IFS= read -r -d '' js < "$f"; } 2>/dev/null
    [[ "$js" =~ \"status\"[[:space:]]*:[[:space:]]*\"([a-z]+)\" ]] && AC_STATUS="${BASH_REMATCH[1]}"
    return 0
}

# _autocls_stale <pid> <sid> — 0 (and the flag removed) when the flag names another session id: that cls happened
_autocls_stale() {
    [[ -n "$AC_SID" && -n "$2" && "$AC_SID" != "$2" ]] || return 1
    rm -f "$AUTOCLS_D/$1" 2>/dev/null
    return 0
}

_autocls_reason_text() {
    case "$1" in
        idle) echo "idle more than 15 min at 60 % or more" ;;
        countdown) echo "the 10-second countdown at 80 % ran out" ;;
        immediate) echo "90 % reached" ;;
        postponed) echo "postponed once, the turn is over" ;;
        *) echo "due" ;;
    esac
}

# _autocls_due_line — AUTOCLS_LINE = the AUTO_CLS_DUE text from AC_PCT / AC_REASON
_autocls_due_line() {
    AUTOCLS_LINE="AUTO_CLS_DUE: context at ${AC_PCT:-?} % — AFOS's automatic cls ($(_autocls_reason_text "$AC_REASON")). Run the FULL cls checklist now (Read foundation/session-shutdown.md), before any other work; a message that arrived with this line goes into the handover as the next task, not into this session's work; end on 'Shutdown complete. Next: /clear' — the watcher types /clear and startup. $AUTOCLS_DOC."
}

# autocls_prompt_check <sid> — context-budget.sh: AUTOCLS_LINE for this turn. due → AUTO_CLS_DUE once (the flag turns
# running); woken → running, nothing said (the wake's own line said it); postponed → AUTO_CLS_POSTPONED once, this
# turn's start stamped (turn_at); a former session's flag → removed. Pure bash; never fails the hook.
autocls_prompt_check() {
    local sid="${1-}" now
    AUTOCLS_LINE=""
    autocls_any || return 0
    autocls_pid || return 0
    autocls_read "$AC_PID" || return 0
    _autocls_stale "$AC_PID" "$sid" && return 0
    printf -v now '%(%s)T' -1
    case "$AC_STATE" in
        due) AC_STATE=running; autocls_write "$AC_PID" || true; _autocls_due_line ;;
        woken) AC_STATE=running; autocls_write "$AC_PID" || true ;;
        postponed)
            [[ -z "$AC_TURN_AT" ]] || return 0
            AC_TURN_AT=$now; autocls_write "$AC_PID" || true
            AUTOCLS_LINE="AUTO_CLS_POSTPONED: context at ${AC_PCT:-?} % — AFOS's automatic cls was postponed to the end of this turn (the countdown was clicked). Keep this turn short and commit what you can; when it ends you are woken with AUTO_CLS_DUE and run the full cls then. $AUTOCLS_DOC." ;;
    esac
    return 0
}

# autocls_wake_check <sid> <waiter start epoch> <pid> — afd-idle-wake.sh, each poll: 0 = wake now (AUTOCLS_LINE the
# stderr text; the flag turns woken), else 1. A postponed flag whose turn started at or before this waiter did turns
# due first; only an idle record (or none) is woken.
autocls_wake_check() {
    local sid="${1-}" start="${2-}" pid="${3-}" now
    AUTOCLS_LINE=""
    autocls_any || return 1
    [[ -n "$pid" ]] && autocls_read "$pid" || return 1
    _autocls_stale "$pid" "$sid" && return 1
    printf -v now '%(%s)T' -1
    if [[ "$AC_STATE" == postponed && "$AC_TURN_AT" =~ ^[0-9]+$ && "$start" =~ ^[0-9]+$ ]] && (( AC_TURN_AT <= start )); then
        AC_STATE=due AC_REASON=postponed AC_AT=$now
        autocls_write "$pid" || return 1
    fi
    [[ "$AC_STATE" == due ]] || return 1
    autocls_record_status "$pid"
    [[ -z "$AC_STATUS" || "$AC_STATUS" == idle ]] || return 1
    AC_STATE=woken AC_WOKEN_AT=$now
    autocls_write "$pid" || return 1
    _autocls_due_line
    return 0
}
