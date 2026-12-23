#!/usr/bin/env bash
# remote-session-gate-lib.sh — the TYPING GATE (CFG-1028): keystrokes go into another Claude Code session only
# during a care shift, or when the user explicitly ordered it. Sourced by remote-session-lib.sh (at its end, like
# the submit and follow libs), so every path that types into a session — a remote-session driver, the
# shutdown-follow watcher, a remote power-off — meets it in rs_safety_check; not run.
#
# Keystrokes go into ANOTHER session only
#   (a) during an ACTIVE care shift, typed by the caretaker (Q-TYPE-CALLER): the care state file (~/.afd-care,
#       one line "<state> <epoch> <caretaker pid> ...") says `active` and its caretaker pid (field 3) is alive.
#       It is read through the care machinery's own reader (lib-care.sh, care_read) where that lib exists, else
#       by this lib itself (rs_care_read: first and third word) — a deployment without session caretaking has
#       no such file, so the gate refuses there unless the user ordered the typing. The caller is the caretaker
#       when its claude ancestor (rs_caller_pid) IS that pid, or when it passes that pid as the caretaker marker
#       (a care job runs detached, where no claude is above it). `armed` is not a shift, and neither is `active`
#       with a dead caretaker.
#   (b) on the user's explicit order, passed as --ordered "<the user's words>" (Q-TYPE-EXPLICIT: a per-instance
#       order that names the typing, or one for an action that types by design). The script cannot judge the
#       words; it requires them, and logs them.
# A session typing into ITSELF is not gated (Q-TYPE-SELF): rs_safety_check skips the gate when caller == pid
# (a driver's --self, the shutdown-follow watcher, a power-off /exit-ing its own caller). Keystrokes only:
# messages between sessions are not typing (Q-TYPE-SENDMSG). After `care off` the shift is over — there is no
# tombstone window (the caretaker's "caretaking ended" line goes as a message, not as keys).
# Every refusal and every --ordered use is logged (rs_gate_log): RS_GATE_LOG, default
# ~/.claude/logs/remote-session.log. A "gate passed" line means the gate was PASSED for that target, not that a
# key was typed: it is written before the tty-sharer check, and start/relaunch write one before launching and one
# for the new pid. Control characters in the logged words become spaces (one line per decision; CFG-1083 F7).
# Overridable for tests: RS_GATE_LOG, RS_GATE_WHAT (the action named in the log), the care lib's CARE_FILE
# (default ~/.afd-care — tests sandbox HOME).
#
# The pass is ARMED, not implied (CFG-1083 F1): rs_safety_check records the pid it passed for in RS_GATE_OK
# (rs_gate_arm), and every key primitive — rs_type_text, rs_press_enter, rs_clear_input, rs_type_line,
# rs_inject_wsl, remote-poweroff's type_line / press_enter — refuses (rc 3, RS_REASON, a "refused key" log line)
# a pid that is not RS_GATE_OK (rs_gate_armed). Sourcing the lib gets nobody past the gate.
# The words of a pass by (b) are kept in RS_GATE_ORDERED (CFG-1274): the typing stamp (remote-session-follow-lib.sh,
# rs_stamp_typed) marks a line equal to them as typed on the user's OWN words — the AFOS chat passes his line as
# --ordered — and lib-dnd.sh then counts that line as the user's message (it ends DND); every other verdict — the
# caretaker's pass, a refusal, a session typing into itself — leaves none.
#
# One line no pass opens (CFG-1547): `/logout`. It can revoke the stored refresh token (a cswap-stored account's too),
# Claude Code 2.1.347 revokes MCP logins with it, and 2.1.348 signs out the HOST when a container that mounts
# .credentials.json logs out. Only the user, typing it at the session's own console, logs a session out — a built-in
# command typed there fires no hook, so nothing of the fleet stands in his way. The judge is rs_logout_line, shared by
# every typing path: the sender (rs_submit_refusal, exit 2 before any key), the key primitives through rs_gate_armed's
# text argument (rc 3, a "refused key" log line), the AFOS client (aos/fleet.py) and the injector (tty-inject.py) carry
# the same rule. A slash PREFIX of /logout (/l … /logou) counts too: Claude Code's command menu completes a typed
# prefix on Enter, so `/logo` + Enter would run it. /login is not this rule's business.

RS_CARE_STATE="" RS_CARE_OWNER=""   # rs_care_read
RS_GATE_OK=""                       # the one pid the gate was last passed for (rs_safety_check → rs_gate_arm)
RS_GATE_ORDERED=""                  # the user's words the last pass was granted on (rs_typing_allowed), else empty
RS_LOGOUT_RE='^[[:space:]]*/(l|lo|log|logo|logou|logout)([[:space:]]|$)'   # lower-cased text; the same rule as tty-inject.py / aos/fleet.py
RS_LOGOUT_WHY="'/logout' (or a slash prefix Claude Code's command menu completes to it) is never typed into a session — only the user, at its own console, logs it out (CFG-1547)"

# rs_logout_line <text> — 0 when <text> is a /logout line: its first token is /logout or a slash prefix of it, in any
# case; 1 for everything else (/login, /clear, /exit, prose that names /logout later in the line, a bash-mode line).
rs_logout_line() {
    local t="${1:-}"; t="${t,,}"
    [[ "$t" =~ $RS_LOGOUT_RE ]]
}

# rs_gate_log <text> — one line in the gate log (control characters in <text> become spaces); never fails the caller
rs_gate_log() {
    local f t w="$*"; f="${RS_GATE_LOG:-$HOME/.claude/logs/remote-session.log}"
    mkdir -p "${f%/*}" 2>/dev/null; printf -v t '%(%FT%T)T' -1
    echo "$t gate ${w//[[:cntrl:]]/ }" >> "$f" 2>/dev/null; return 0
}

# rs_gate_arm <pid> — the gate was passed for <pid>: the key primitives may type into it (and into no other)
rs_gate_arm() { RS_GATE_OK="${1:-}"; }

# rs_gate_armed <pid> [text] — 0 when the gate was passed for exactly <pid> and [text] is not a /logout line; else 3,
# RS_REASON and a log line (CFG-1083 F1; the text rule CFG-1547 — a key primitive passes the text it is about to type)
rs_gate_armed() {
    if [[ -n "${1:-}" && "$1" == "$RS_GATE_OK" ]]; then
        rs_logout_line "${2:-}" || return 0
        RS_REASON="refused: $RS_LOGOUT_WHY; nothing typed"
    else
        RS_REASON="refused: no gate passed for pid ${1:-?} (rs_safety_check ${RS_GATE_OK:+passed for pid $RS_GATE_OK, }not for it) — a key reaches a session only after its gate; nothing typed"
    fi
    rs_gate_log "refused key → pid ${1:-?}: $RS_REASON"
    return 3
}

# rs_care_read — RS_CARE_STATE / RS_CARE_OWNER from the care state file through the care lib's reader (the repo
# copy beside this lib, else the deployed one); without the lib — a fleet without session caretaking — the
# line's first and third word. Both empty (and 1) when there is no state or it is malformed: both mean off.
rs_care_read() {
    local f w _e o
    RS_CARE_STATE="" RS_CARE_OWNER=""
    if declare -F care_read >/dev/null 2>&1 || source "$RS_LIB_DIR/../../global/hooks/lib-care.sh" 2>/dev/null \
        || source "$HOME/.claude/hooks/lib-care.sh" 2>/dev/null; then
        care_paths; care_read || return 1
        RS_CARE_STATE="$CARE_STATE" RS_CARE_OWNER="$CARE_OWNER"; return 0
    fi
    f="${CARE_FILE:-$HOME/.afd-care}"
    { read -r w _e o _ < "$f"; } 2>/dev/null || return 1
    [[ "$w" == armed || "$w" == active ]] || return 1
    RS_CARE_STATE="$w" RS_CARE_OWNER="$o"
}

# rs_care_caretaker <caller pid> <caretaker marker> — 0 when a care shift is ACTIVE with a live caretaker and
# <caller> or <marker> is that caretaker; else 1 with RS_REASON saying what is missing.
rs_care_caretaker() {
    local caller="${1:-}" marker="${2:-}"
    [[ "$caller" == 0 ]] && caller=""
    rs_care_read
    if [[ "$RS_CARE_STATE" != active ]]; then
        RS_REASON="no care shift is active${RS_CARE_STATE:+ (care state: $RS_CARE_STATE)}"; return 1
    fi
    if ! [[ "$RS_CARE_OWNER" =~ ^[0-9]+$ ]]; then
        RS_REASON="care state is active but the care line names no caretaker pid (field 3: ${RS_CARE_OWNER:-empty}) — no care shift"; return 1
    fi
    if ! rs_alive "$RS_CARE_OWNER"; then
        RS_REASON="care state is active but its caretaker pid $RS_CARE_OWNER is gone — no care shift"; return 1
    fi
    [[ -n "$caller" && "$caller" == "$RS_CARE_OWNER" ]] && return 0
    [[ -n "$marker" && "$marker" == "$RS_CARE_OWNER" ]] && return 0
    RS_REASON="a care shift is active, but the caller (claude pid ${caller:-unknown}${marker:+, caretaker marker $marker}) is not the caretaker (pid $RS_CARE_OWNER) — only the caretaker types during a shift"
    return 1
}

# rs_care_tell <project> <text> <caller pid> <caretaker marker> — CFG-1699: during an ACTIVE shift with a live caretaker that
# is NOT the caller, queue <text> for the caretaker the way `afx care ask` does (care_ask_add, lib-care-restart.sh beside the
# care lib) — from no session: pid and sid "-", <project> as its label; the caretaker's watch prints `CARE_ASK <project> <id>
# (pid -, - %): <text>` at its next poll. Echoes the clause for the caller's refusal line ("; the caretaker … is told …", or
# why it could not be); nothing at all when care is off or only armed, the shift's scope leaves <project> out, or the caller
# is the caretaker (its own result carries the refusal). Never fails the caller; RS_REASON is left as it was.
rs_care_tell() {
    local keep="${RS_REASON:-}" d
    if rs_care_caretaker "$3" "$4"; then RS_REASON="$keep"; return 0; fi
    RS_REASON="$keep"
    [[ "$RS_CARE_STATE" == active && "$RS_CARE_OWNER" =~ ^[0-9]+$ ]] && rs_alive "$RS_CARE_OWNER" || return 0
    declare -F care_read >/dev/null 2>&1 || { echo "; the caretaker could not be told (no care lib beside this script)"; return 0; }
    [[ -z "${CARE_SCOPE:-}" || " ${CARE_SCOPE:-} " == *" $1 "* ]] || return 0
    for d in "$RS_LIB_DIR/../../global/hooks" "$HOME/.claude/hooks"; do
        [[ -f "$d/lib-care-restart.sh" ]] && { source "$d/lib-care-restart.sh"; break; }
    done
    declare -F care_ask_add >/dev/null 2>&1 || { echo "; the caretaker could not be told (lib-care-restart.sh is missing)"; return 0; }
    if care_ask_add - "$1" - - "$2"; then echo "; the caretaker (${CARE_PROJECT:-?}, pid $RS_CARE_OWNER) is told at its next poll"
    else echo "; the caretaker could not be told (${CARE_D:-the care state dir}/ask is not writable)"; fi
}

# rs_typing_allowed <target> <caller pid> <ordered words> <caretaker marker> — the gate for typing into <target>
# (a label for the log: "pid N", "new session", "other sessions"): 0 when the user's words were passed or the
# caller is the caretaker of an active shift, logged as "gate passed" (passed, not typed); else 3 with RS_REASON —
# one line naming --ordered "<the user's words>" as the way for an order the user gave — and a log line.
# RS_GATE_WHAT names the action in the log (default: typing). The pass is recorded for the keys by the CALLER
# (rs_safety_check → rs_gate_arm); a pass on the user's words keeps them in RS_GATE_ORDERED (CFG-1274).
rs_typing_allowed() {
    local tgt="${1:-?}" caller="${2:-}" ordered="${3:-}" marker="${4:-}" what="${RS_GATE_WHAT:-typing}"
    [[ "$caller" == 0 ]] && caller=""
    RS_GATE_ORDERED=""
    if [[ -n "${ordered//[[:space:]]/}" ]]; then
        rs_gate_log "passed $what → $tgt caller=${caller:-none}${marker:+ marker=$marker} by=ordered words=\"$ordered\""
        RS_GATE_ORDERED="$ordered"
        return 0
    fi
    if rs_care_caretaker "$caller" "$marker"; then
        rs_gate_log "passed $what → $tgt caller=${caller:-none}${marker:+ marker=$marker} by=caretaker (care active, caretaker pid $RS_CARE_OWNER)"
        return 0
    fi
    RS_REASON="refused: $RS_REASON; typing into a Claude Code session is for the caretaker during an active care shift or for an order the user gave — pass --ordered \"<the user's words>\" for that order (CFG-1028) — nothing typed"
    rs_gate_log "refused $what → $tgt caller=${caller:-none}${marker:+ marker=$marker}: $RS_REASON"
    return 3
}
