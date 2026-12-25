#!/usr/bin/env bash
# lib-care.sh — session caretaking state behind `care` / `care off` (CFG-1021).
#
# State: $CARE_FILE (default ~/.afd-care, beside the AFK flag), one line; no file = off:
#   <state> <armed_epoch> <owner_pid> <project> <session_id> <threshold> [scope…]
# armed = prepared, waiting for AFK to be on (switched on after arming, or already on — CFG-1078); active = the shift runs.
# owner_pid = the caretaker's Claude Code pid (it survives cls → /clear, the session id does not),
# "-" when unknown (then the session id decides). threshold = restart % (50–90 since CFG-1458, default 75).
# scope = the session labels (project dir basenames, as remote-session.sh resolves) the latest
# `care` named; none = every live session.
#
# Every change happens under the care lock ($CARE_STATE_DIR/lock, flock); without the lock in time
# (or without flock) nothing changes and a FAILED line says so. Each transition is logged to the AFK
# log as `care-armed|care-active|care-off by=<hook|watch|telegram>`:
#   off → armed          a typed `care` that is the WHOLE message (care_on_prompt)
#   armed|active, owner  `care` again: epoch and state kept, scope = the projects it names (none = all)
#   any, live owner      `care` from another session: CARE_HELD, the file left byte-identical
#   any, dead owner      `care` takes over as a fresh arming
#   armed → active       ONLY setup/scripts/care-watch.sh, once the AFK flag exists (on before arming counts, CFG-1078)
#   any → off            a typed `care off` in ANY session, or a Telegram-only one (lib-afd-msg.sh);
#                        never touches the AFK flag. Ended from another session or from Telegram, it
#                        leaves the former caretaker a one-shot tombstone ($CARE_FILE.off.<its pid>) that
#                        its next turn reports as CARE_OFF; only that caretaker's own turn or arming drops it.
# `afk off` / `afk on` never change care state; harness-delivered turns never arm or disarm.
#
# Sourced by afk-deactivate.sh (§1b), lib-afd-msg.sh (Telegram `care off`) and care-watch.sh; needs
# bash 4.2+ (callers check) and lib-care-match.sh beside it; lib-care-mode.sh beside it (CFG-1761: the
# work mode tokens × compute, the user's words for it, the "; work mode …" clause of the CARE_ARMED /
# CARE_ACTIVE / CARE_TAKEOVER lines) is sourced softly — absent, care works and the mode is unsaid.
# Fast path (no state file, no tombstone, no care command, no mode words): pure bash, no subprocess —
# it runs on every Enter. Paths come from the environment on every public call. Knobs: CARE_FILE,
# CARE_STATE_DIR, CARE_AFK_FILE, CARE_LOG, CARE_PROC (a /proc root), CARE_CLAUDE_PID (tests),
# CARE_LOCK_WAIT, CARE_FLOCK, plus the match lib's and the mode lib's CARE_MODE_FILE.

source "$(dirname "${BASH_SOURCE[0]}")/lib-care-match.sh" 2>/dev/null || return 1
# CFG-1761: the work mode (tokens × compute) and the user's words for it; soft — without the file care works, the mode is unsaid
source "$(dirname "${BASH_SOURCE[0]}")/lib-care-mode.sh" 2>/dev/null || true
_care_mode_note() { declare -F care_mode_brief >/dev/null && echo "; work mode $(care_mode_brief)"; return 0; }   # "" without the lib

# The bare-`care` threshold: the number set in AFOS Settings (~/.afd-care-default — CARE_DEFAULT_FILE; CFG-1242, the
# owner 2026-12-03 "that number goes under settings in afos") when its first line is an integer 50–90, else the machine's
# CARE_DEFAULT_THRESHOLD (its settings overlay env, setup/config/machines/<machine>/settings.json — CFG-1050; 50–90 since
# CFG-1458, the owner Q-CTX-THRESH 2026-12-11 "At 50 %") when that is one, else 75. Pure bash, one file read: this file
# runs on every Enter.
_care_dflt=""; { read -r _care_dflt < "${CARE_DEFAULT_FILE:-$HOME/.afd-care-default}"; } 2>/dev/null || true
case "${_care_dflt:-}" in
    5[0-9]|6[0-9]|7[0-9]|8[0-9]|90) CARE_DEFAULT_THRESHOLD="$_care_dflt" ;;
esac
unset _care_dflt
case "${CARE_DEFAULT_THRESHOLD:-}" in
    5[0-9]|6[0-9]|7[0-9]|8[0-9]|90) ;;
    *) CARE_DEFAULT_THRESHOLD=75 ;;
esac
# CFG-1667: the fleet's own threshold (the server's care switch, handed down by lib-afd-msg.sh's `care on` event to
# care-self-arm.sh as CARE_FLEET_THRESHOLD) beats every local default while set.
case "${CARE_FLEET_THRESHOLD:-}" in
    5[0-9]|6[0-9]|7[0-9]|8[0-9]|90) CARE_DEFAULT_THRESHOLD="$CARE_FLEET_THRESHOLD" ;;
esac
CARE_DOC="~/.claude/knowledge/session-care.md"
CARE_LOCK_BUSY=75

care_paths() {
    CARE_F="${CARE_FILE:-$HOME/.afd-care}"
    CARE_D="${CARE_STATE_DIR:-$HOME/.afd-care.d}"
    CARE_AFK="${CARE_AFK_FILE:-$HOME/.afd-afk}"
    CARE_L="${CARE_LOG:-$HOME/.claude/logs/afk.log}"
    CARE_P="${CARE_PROC:-/proc}"
}

# care_read — load the state file into CARE_STATE CARE_EPOCH CARE_OWNER CARE_PROJECT CARE_SID
# CARE_THRESHOLD CARE_SCOPE. 1 when there is none or it is malformed (both mean off).
care_read() {
    local line="" s e o p i t rest
    CARE_STATE="" CARE_EPOCH="" CARE_OWNER="" CARE_PROJECT="" CARE_SID="" CARE_THRESHOLD="" CARE_SCOPE=""
    [[ -f "$CARE_F" ]] || return 1
    { IFS= read -r line || [[ -n "$line" ]]; } 2>/dev/null < "$CARE_F" || return 1
    read -r s e o p i t rest <<< "$line" || true
    [[ "$s" == armed || "$s" == active ]] || return 1
    [[ "$e" =~ ^[0-9]+$ && "$t" =~ ^[0-9]+$ && -n "$i" && ( "$o" =~ ^[0-9]+$ || "$o" == - ) ]] || return 1
    CARE_STATE=$s CARE_EPOCH=$e CARE_OWNER=$o CARE_PROJECT=$p CARE_SID=$i CARE_THRESHOLD=$t CARE_SCOPE=$rest
}

# care_write <state> <epoch> <owner> <project> <sid> <threshold> <scope or ""> — atomic (temp + rename).
care_write() {
    local line="$1 $2 $3 $4 $5 $6" tmp="$CARE_F.tmp.$$"
    [[ -z "${7-}" ]] || line="$line $7"
    if printf '%s\n' "$line" > "$tmp" 2>/dev/null && mv -f "$tmp" "$CARE_F" 2>/dev/null; then return 0; fi
    rm -f "$tmp" 2>/dev/null; return 1
}

# care_locked <fn> [args…] — run <fn> in this shell holding the care lock ($CARE_D/lock, at most
# CARE_LOCK_WAIT s, default 2: the prompt hook must stay fast). Returns 75 without running <fn> when
# the lock is not had in time or flock (CARE_FLOCK) is missing: care state never changes unlocked.
care_locked() {
    local fd rc=0 fl="${CARE_FLOCK:-flock}"
    command -v "$fl" >/dev/null 2>&1 || return "$CARE_LOCK_BUSY"
    mkdir -p "$CARE_D" 2>/dev/null || true
    { exec {fd}>>"$CARE_D/lock"; } 2>/dev/null || return "$CARE_LOCK_BUSY"
    if ! "$fl" -w "${CARE_LOCK_WAIT:-2}" "$fd" 2>/dev/null; then exec {fd}>&-; return "$CARE_LOCK_BUSY"; fi
    "$@" || rc=$?
    exec {fd}>&-
    return "$rc"
}

# care_alive <pid> — the pid runs a Claude Code session process: argv0 claude or claude.exe (its
# ugrep helpers share comm claude.exe, never argv0); comm claude* only when no cmdline is readable.
care_alive() {
    local a="" c=""
    [[ "${1-}" =~ ^[0-9]+$ && "$1" != 0 && -d "$CARE_P/$1" ]] || return 1
    { IFS= read -r -d '' a < "$CARE_P/$1/cmdline"; } 2>/dev/null
    if [[ -n "$a" ]]; then a="${a##*/}"; [[ "$a" == claude || "$a" == claude.exe ]]; return; fi
    { read -r c < "$CARE_P/$1/comm"; } 2>/dev/null || return 0
    [[ "$c" == claude* ]]
}

# care_my_pid — CARE_MY_PID = the nearest ancestor whose comm starts with "claude" (CARE_CLAUDE_PID wins).
care_my_pid() {
    local p=$PPID c="" s=""
    CARE_MY_PID="${CARE_CLAUDE_PID:-}"
    [[ -z "$CARE_MY_PID" ]] || return 0
    while [[ "$p" =~ ^[0-9]+$ && "$p" -gt 1 ]]; do
        read -r c < "/proc/$p/comm" 2>/dev/null || break
        [[ "$c" == claude* ]] && { CARE_MY_PID=$p; return 0; }
        read -r s < "/proc/$p/stat" 2>/dev/null || break
        s="${s##*) }"; s="${s#* }"; p="${s%% *}"
    done
    return 0
}

# care_is_owner <my session id> — after care_read and care_my_pid: is this session the caretaker?
# The claude pid decides (it survives cls); the session id only when a pid is unknown.
care_is_owner() {
    [[ -n "$CARE_MY_PID" && "$CARE_OWNER" != - ]] && { [[ "$CARE_OWNER" == "$CARE_MY_PID" ]]; return; }
    [[ -n "${1-}" && "$CARE_SID" == "$1" ]]
}

care_log() {
    mkdir -p "$(dirname "$CARE_L")" 2>/dev/null || true
    echo "$(date +%Y-%m-%dT%H:%M:%S%z) $*" >> "$CARE_L" 2>/dev/null || true
}

# care_fleet_push <on|off> <by> [threshold] [scope words] — CFG-1667 (the owner 2026-12-22: "afk and dnd and care are
# always global"): a shift armed or ended here is the fleet's care switch too — through the afd CLI (`afd mode set
# care …`: server first, the local cache from its answer); an old server, an unreachable one or no CLI: a no-op, the
# shift here is the state as before. Bounded (8 s), never inside the care lock. With no threshold named, the fleet's
# own (when the server has one) is taken into this machine's shift. CARE_AFD names the CLI (tests: a stand-in, or none);
# CARE_FLEET_PUSH=0 switches the push off.
care_fleet_push() {
    local cli="${CARE_AFD:-$HOME/.local/bin/afd}" on="$1" by="${2:-hook}" t="${3:-}" s="${4:-}" out="" args=()
    [[ "${CARE_FLEET_PUSH:-1}" != 0 && -x "$cli" ]] || return 0
    [[ -n "$t" ]] && args+=(--threshold "$t")
    [[ -n "$s" ]] && args+=(--scope "${s// /,}")
    out=$(timeout -k 2 8 "$cli" mode set care "$on" ${args[@]+"${args[@]}"} --by "$by" 2>/dev/null </dev/null) || return 0
    if [[ "$on" == on && -z "$t" && "$out" =~ threshold\ ([0-9]+)\ % ]]; then
        care_locked _care_set_threshold "${BASH_REMATCH[1]}" >/dev/null 2>&1 || true
    fi
    return 0
}

# _care_set_threshold <n> — under the lock: the armed or running shift takes the fleet's threshold (CFG-1667); 1 when
# there is no shift or it could not be written
_care_set_threshold() {
    care_read || return 1
    [[ "$CARE_THRESHOLD" == "$1" ]] && return 0
    care_write "$CARE_STATE" "$CARE_EPOCH" "$CARE_OWNER" "$CARE_PROJECT" "$CARE_SID" "$1" "$CARE_SCOPE" || return 1
    care_log "care-threshold by=fleet project=$CARE_PROJECT from=$CARE_THRESHOLD to=$1"
}

# care_clear_dir — forget the watch's state (dedupe marks, heartbeat); the lock file stays.
care_clear_dir() {
    local f
    [[ -d "$CARE_D" ]] || return 0
    for f in "$CARE_D"/* "$CARE_D"/.[!.]*; do
        [[ -e "$f" && "${f##*/}" != lock ]] || continue
        rm -rf "$f" 2>/dev/null || true
    done
    return 0
}

_care_scope_text() { echo "scope: ${1:-every live session}; restart threshold $2 %"; }

# _care_tomb <owner pid> <sid> — CARE_TOMB = that caretaker's own tombstone (by pid, else session id)
_care_tomb() {
    if [[ "${1-}" =~ ^[0-9]+$ ]]; then CARE_TOMB="$CARE_F.off.$1"; else CARE_TOMB="$CARE_F.off.s-${2//[^A-Za-z0-9_-]/_}"; fi
}

# _care_my_tombs <sid> — CARE_MY_TOMBS = the tombstone paths that would name this session (after care_my_pid)
_care_my_tombs() {
    CARE_MY_TOMBS=()
    [[ -z "$CARE_MY_PID" ]] || CARE_MY_TOMBS+=("$CARE_F.off.$CARE_MY_PID")
    [[ -z "${1-}" ]] || CARE_MY_TOMBS+=("$CARE_F.off.s-${1//[^A-Za-z0-9_-]/_}")
}

# _care_arm_locked <me> <sid> — the typed `care`, under the lock (CARE_NEW_* already resolved).
_care_arm_locked() {
    local me="$1" sid="$2" now owner prev="" t s note="" ct
    printf -v now '%(%s)T' -1
    care_my_pid
    if care_read; then
        if care_is_owner "$sid"; then _care_rearm "$sid"; return 0; fi
        if care_alive "$CARE_OWNER"; then
            echo "CARE_HELD: $CARE_PROJECT (pid $CARE_OWNER) is the caretaker ($CARE_STATE); nothing changed. Type care off first (in any session) to move caretaking here."
            return 0
        fi
        prev="took over from $CARE_PROJECT (pid $CARE_OWNER, no longer running); "
    fi
    owner="${CARE_MY_PID:--}" t="${CARE_NEW_THRESHOLD:-$CARE_DEFAULT_THRESHOLD}" s="$CARE_NEW_SCOPE"
    care_write armed "$now" "$owner" "$me" "${sid:--}" "$t" "$s" || { echo "CARE_ARMED: FAILED — $CARE_F could not be written; caretaking is NOT armed."; return 0; }
    CARE_PUSH=on CARE_PUSH_T="${CARE_NEW_THRESHOLD:-}" CARE_PUSH_S="$s"   # CFG-1667: the fleet switch follows, after the lock
    care_clear_dir
    _care_at_afk_mark
    _care_my_tombs "$sid"; rm -f ${CARE_MY_TOMBS[@]+"${CARE_MY_TOMBS[@]}"} 2>/dev/null   # this session's own, never another's
    ct="${s:-all}"
    care_log "care-armed by=hook project=$me pid=$owner threshold=$t scope=${ct// /,}${CARE_NEW_AT_AFK:+ at-afk}${prev:+ takeover-from=$CARE_PROJECT}"
    [[ -n "${CARE_NEW_AT_AFK:-}" && -f "$CARE_AFK" ]] && note=" AFK is already on: the shift starts at once — CARE_START comes from the watch's first poll (§Prepare step 6)."
    ct=" $(care_caretakers) "
    [[ "${ct,,}" == *" ${me,,} "* ]] || note="$note WARNING: $me is not the ideal context for caretaking (intended:${ct%% }); tell the user once."
    echo "CARE_ARMED: ${prev}this session ($me, pid $owner) is the caretaker; $(_care_scope_text "$s" "$t")$(_care_mode_note). Once the work in flight is done, load $CARE_DOC and run §Prepare; $(_care_start_text); type care off to stop.$note"
}

# care_takeover <me> <sid> — CFG-1634: this session takes over the running (or armed) caretaking WITHOUT ending it (a
# caretaker that cannot go on hands its shift to another session): state, epoch, threshold and scope stay, the owner becomes
# this session; the old watch's heartbeat goes (that watch sees the new owner and says CARE_TAKEN_OVER, never CARE_OFF), its
# dedupe marks stay so no alert repeats. Prints one CARE_TAKEOVER line; rc 1 when there is nothing to take over.
care_takeover() {
    local rc=0
    care_paths
    care_locked _care_takeover_locked "$@" || rc=$?
    (( rc != CARE_LOCK_BUSY )) || { echo "CARE_TAKEOVER: FAILED — the care lock is busy (or flock is missing); nothing changed."; return 1; }
    return "$rc"
}
_care_takeover_locked() {
    local me="$1" sid="$2" prev
    care_my_pid
    if ! care_read; then echo "CARE_TAKEOVER: FAILED — no caretaking is armed or running, so there is nothing to take over; nothing changed."; return 1; fi
    if care_is_owner "$sid"; then echo "CARE_TAKEOVER: this session already holds the $CARE_STATE caretaking; nothing changed."; return 0; fi
    prev="$CARE_PROJECT (pid $CARE_OWNER)"
    care_write "$CARE_STATE" "$CARE_EPOCH" "${CARE_MY_PID:--}" "$me" "${sid:--}" "$CARE_THRESHOLD" "$CARE_SCOPE" \
        || { echo "CARE_TAKEOVER: FAILED — $CARE_F could not be written; nothing changed."; return 1; }
    rm -f "$CARE_D/beat" 2>/dev/null || true
    care_log "care-takeover by=hook project=$me pid=${CARE_MY_PID:--} from=$CARE_PROJECT/$CARE_OWNER state=$CARE_STATE"
    echo "CARE_TAKEOVER: this session ($me, pid ${CARE_MY_PID:--}) holds the running shift from $prev — $CARE_STATE; $(_care_scope_text "$CARE_SCOPE" "$CARE_THRESHOLD")$(_care_mode_note). Load $CARE_DOC: arm the watch (§Watch) and take over the ledger from the old caretaker's care file; the sessions need nothing — their hook and afx care ask read the care file, which names you now."
}

# _care_at_afk_mark — after an arming's words were resolved: the AFK gate (`care … afk`) set, or lifted when the words lack it
_care_at_afk_mark() {
    mkdir -p "$CARE_D" 2>/dev/null || true
    if [[ -n "${CARE_NEW_AT_AFK:-}" ]]; then : > "$CARE_D/start-at-afk" 2>/dev/null || true
    else rm -f "$CARE_D/start-at-afk" 2>/dev/null || true; fi
}
_care_start_text() {
    if [[ -n "${CARE_NEW_AT_AFK:-}" ]]; then echo "you said afk: the shift starts at the next AFK switch-on (afk, from any console or Telegram), or at once when AFK already is on"
    else echo "the shift starts at the watch's first poll (the owner 2026-12-20: care on starts it now; add afk to the command to wait for AFK instead)"; fi
}

# _care_rearm <sid> — the owner typed `care` again: state and epoch kept, the threshold only when it
# names one, the scope always (the projects it names; none = every session), the line re-emitted.
_care_rearm() {
    local t="${CARE_NEW_THRESHOLD:-$CARE_THRESHOLD}" s="$CARE_NEW_SCOPE" since text
    _care_at_afk_mark
    if ! care_write "$CARE_STATE" "$CARE_EPOCH" "$CARE_OWNER" "$CARE_PROJECT" "${1:-$CARE_SID}" "$t" "$s"; then
        echo "CARE_ARMED: FAILED — $CARE_F could not be written; caretaking is unchanged ($CARE_STATE). Type care again."
        return 0
    fi
    CARE_PUSH=on CARE_PUSH_T="${CARE_NEW_THRESHOLD:-}" CARE_PUSH_S="$s"   # CFG-1667
    printf -v since '%(%H:%M)T' "$CARE_EPOCH"
    text=$(_care_scope_text "$s" "$t")
    [[ -n "$CARE_SCOPE" && -z "$s" ]] && text="scope widened to every live session; restart threshold $t %"
    text="$text$(_care_mode_note)"
    if [[ "$CARE_STATE" == armed ]]; then
        local note=""
        [[ -n "${CARE_NEW_AT_AFK:-}" && -f "$CARE_AFK" ]] && note=" AFK is already on: the shift starts at once — CARE_START comes from the watch's first poll (§Prepare step 6)."
        echo "CARE_ARMED: you are already the caretaker (armed $since; $text). Re-run §Prepare of $CARE_DOC once the work in flight is done; $(_care_start_text); type care off to stop.$note"
    else
        echo "CARE_ACTIVE: the shift is running (armed $since; $text). Re-run the inventory of $CARE_DOC §Prepare; the sessions need nothing from you — each one's prompt hook tells it once (CARETAKER_NOTICE)."
    fi
}

# care_disarm <by> [me] [sid] — `care off` from any session and any state (hook or telegram). Prints
# the CARE_OFF line; CARE_OFF_RESULT = owner (this session was the caretaker), other, none (it was not
# on) or failed (the lock was busy: nothing changed). The AFK flag is never touched.
care_disarm() {
    local rc=0
    care_paths
    CARE_OFF_RESULT=none
    if [[ ! -e "$CARE_F" ]]; then echo "CARE_OFF: caretaking was not on; nothing changed."; return 0; fi
    care_locked _care_disarm_locked "$@" || rc=$?
    if (( rc == CARE_LOCK_BUSY )); then
        CARE_OFF_RESULT=failed
        echo "CARE_OFF: FAILED — the care lock is busy (or flock is missing), caretaking is unchanged; type care off again."
    fi
    # CFG-1667: a shift ended here ends the fleet's care too — unless the fleet's own switch ended it (by=fleet)
    [[ "$CARE_OFF_RESULT" == owner || "$CARE_OFF_RESULT" == other ]] && [[ "${1:-}" != fleet ]] && care_fleet_push off "${1:-hook}"
    return 0
}

_care_disarm_locked() {
    local by="$1" me="${2:-}" sid="${3:-}" tail
    if ! care_read; then
        rm -f "$CARE_F" 2>/dev/null; care_clear_dir
        echo "CARE_OFF: caretaking was not on; nothing changed."
        return 0
    fi
    rm -f "$CARE_F" 2>/dev/null
    if [[ -e "$CARE_F" ]]; then
        CARE_OFF_RESULT=failed; echo "CARE_OFF: FAILED — $CARE_F could not be removed, caretaking is unchanged; type care off again."; return 0
    fi
    care_clear_dir
    care_log "care-off by=$by project=$CARE_PROJECT was=$CARE_STATE${me:+ from=$me}"
    care_my_pid
    _care_tomb "$CARE_OWNER" "$CARE_SID"
    CARE_OFF_RESULT=other
    tail="The caretaker ($CARE_PROJECT) is told by its watch or on its next turn, and runs §Stop of $CARE_DOC."
    if care_is_owner "$sid"; then
        CARE_OFF_RESULT=owner
        tail="You are the caretaker: run §Stop of $CARE_DOC now (TaskStop the watch first)."
    fi
    # A tombstone unless the caretaker typed it; always from Telegram (its own background hooks discard output).
    if [[ "$CARE_OFF_RESULT" == other || "$by" == telegram ]]; then
        printf '%s %s %s %s %s\n' "$CARE_OWNER" "$CARE_SID" "$by" "$CARE_STATE" "$CARE_PROJECT" > "$CARE_TOMB" 2>/dev/null || true
    else
        rm -f "$CARE_TOMB" 2>/dev/null
    fi
    echo "CARE_OFF: caretaking ended (was $CARE_STATE, caretaker $CARE_PROJECT pid $CARE_OWNER); AFK is unchanged. $tail"
}

# care_tombstone_check <sid> — the former caretaker's next turn after a `care off` from elsewhere or Telegram:
# one CARE_OFF line, then its tombstone ("<owner pid> <sid> <by> <was> <project>") is gone. Pure bash.
care_tombstone_check() {
    local f o="" i="" by="" was="" p=""
    care_my_pid
    _care_my_tombs "${1-}"
    for f in ${CARE_MY_TOMBS[@]+"${CARE_MY_TOMBS[@]}"}; do
        { read -r o i by was p < "$f"; } 2>/dev/null || continue
        rm -f "$f" 2>/dev/null
        echo "CARE_OFF: caretaking was ended by $by (it was $was) while you were the caretaker ($p); AFK is unchanged. Run §Stop of $CARE_DOC now (TaskStop the watch first); a second CARE_OFF for the same shift needs no second §Stop."
        return 0
    done
    return 0
}

# _care_watch_alive <pid> — the watch that wrote the beat still runs (its cmdline names care-watch,
# whenever a cmdline is readable: a reused pid is not the watch).
_care_watch_alive() {
    local w
    [[ -d "$CARE_P/$1" ]] || return 1
    [[ -r "$CARE_P/$1/cmdline" ]] || return 0
    while IFS= read -r -d '' w; do [[ "$w" == *care-watch* ]] && return 0; done 2>/dev/null < "$CARE_P/$1/cmdline"
    return 1
}

# care_stale_check <sid> — the caretaker's safety net, on any turn (synthetic ones too): while this
# session owns an armed or active care, say so when the watch's heartbeat ($CARE_D/beat,
# "<epoch> <poll> <watch pid>") is missing, names a watch that has stopped, or is older than 3 polls.
care_stale_check() {
    local now be="" bp="" bw="" age stop=" (or type care off to stop)."
    care_read || return 0
    care_my_pid
    care_is_owner "${1-}" || return 0
    printf -v now '%(%s)T' -1
    { read -r be bp bw < "$CARE_D/beat"; } 2>/dev/null
    if ! [[ "$be" =~ ^[0-9]+$ && "$bp" =~ ^[0-9]+$ ]]; then
        echo "CARE_WATCH_STALE: you are the caretaker ($CARE_STATE) but no care watch is beating: arm it ($CARE_DOC §Watch)$stop"
    elif [[ "$bw" =~ ^[0-9]+$ ]] && ! _care_watch_alive "$bw"; then
        echo "CARE_WATCH_STALE: you are the caretaker ($CARE_STATE) but the care watch (pid $bw) has stopped: re-arm it ($CARE_DOC §Watch)$stop"
    elif age=$(( now - be )); (( age > 3 * bp )); then
        echo "CARE_WATCH_STALE: you are the caretaker ($CARE_STATE) but the care watch last beat ${age} s ago (limit $(( 3 * bp )) s): re-arm it ($CARE_DOC §Watch)$stop"
    fi
    return 0
}

# care_notice_check <sid> <label> — CFG-1638 (the owner 2026-12-21: "If caretaking start would just inject the info that an
# early restart can be requested … sessions know that they have a caretaker … Keep it tiny."): a session an ACTIVE shift
# covers (<label> in the scope, or no scope; not the caretaker, by pid; its caretaker pid alive) is told ONCE per session
# id and shift what caretaking does for it and how to ask for more — the marker $CARE_D/noticed/<sid> goes with the next
# arming (care_clear_dir). The caretaker briefs nobody. After care_read. Pure bash, plus one mkdir on the turn that tells.
care_notice_check() {
    local sid="${1-}" label="${2-}" m
    [[ "$CARE_STATE" == active && -n "$sid" ]] || return 0
    care_my_pid
    care_is_owner "$sid" && return 0
    [[ -z "$CARE_SCOPE" || " $CARE_SCOPE " == *" $label "* ]] || return 0
    [[ "$CARE_OWNER" == - ]] || care_alive "$CARE_OWNER" || return 0
    m="$CARE_D/noticed/${sid//[^A-Za-z0-9_-]/_}"
    [[ -e "$m" ]] && return 0
    { mkdir -p "$CARE_D/noticed" && : > "$m"; } 2>/dev/null || true
    echo "CARETAKER_NOTICE: caretaking is on ($CARE_PROJECT): past $CARE_THRESHOLD % context it restarts you by cls once you have been idle ${CARE_RESTART_IDLE_MIN:-15} min (a CARETAKER_LIMIT line comes at the threshold). At the limit, once your handover is pushed, or for an early restart: afx care ask restart. For anything else it offers — reaching another session or machine, a boot, … — afx care ask \"<what you need>\"."
}

# _care_turn_synth <fn> — the turn is harness-delivered (the caller's test fn says so)
_care_turn_synth() { [[ -n "${1-}" ]] && declare -F "$1" >/dev/null && "$1"; }

# care_on_prompt <prompt> <me> <sid> <synthetic-test-fn> [cwd] — afk-deactivate.sh §1b. A care command
# from a harness-delivered turn (the fn returns 0) arms or ends nothing; the tombstone, the stale
# reminder and the one-time notice (CFG-1638; <cwd> gives the session's label, else <me>) run on every
# turn except the one that armed or disarmed. CFG-1761: any other typed line that carries the user's
# mode words ('burn tokens', 'save tokens', 'keep the GPUs warm', 'free the GPUs') sets the work mode
# (lib-care-mode.sh care_mode_match, pure bash) — never a harness-delivered one.
care_on_prompt() {
    local prompt="${1-}" me="${2-}" sid="${3-}" synth="${4-}" cwd="${5-}" rc=0 label
    CARE_PUSH="" CARE_PUSH_T="" CARE_PUSH_S=""
    care_paths
    care_match "$prompt"
    if [[ "$CARE_MATCH" == arm ]]; then
        care_resolve_words ${CARE_WORDS[@]+"${CARE_WORDS[@]}"} || CARE_MATCH=""
    fi
    if [[ -n "$CARE_MATCH" ]] && _care_turn_synth "$synth"; then
        CARE_MATCH=""
    fi
    case "$CARE_MATCH" in
        off) care_disarm hook "$me" "$sid" ;;
        arm) care_locked _care_arm_locked "$me" "$sid" || rc=$?
             (( rc != CARE_LOCK_BUSY )) || echo "CARE_ARMED: FAILED — the care lock is busy (or flock is missing); nothing changed. Type care again."
             [[ "$CARE_PUSH" == on ]] && care_fleet_push on hook "$CARE_PUSH_T" "$CARE_PUSH_S" ;;   # CFG-1667: after the lock
        *)   if declare -F care_mode_match >/dev/null && care_mode_match "$prompt" && ! _care_turn_synth "$synth"; then
                 care_mode_set "$CARE_MODE_WORDS_T" "$CARE_MODE_WORDS_C" hook
             fi
             compgen -G "$CARE_F.off.*" >/dev/null && care_tombstone_check "$sid"
             if [[ -f "$CARE_F" ]] && care_read; then
                 care_stale_check "$sid"
                 label="${cwd:-$me}"; label="${label%/}"; label="${label%%/.claude/worktrees/*}"; label="${label##*/}"
                 care_notice_check "$sid" "${label:-$me}"
             fi ;;
    esac
    return 0
}
