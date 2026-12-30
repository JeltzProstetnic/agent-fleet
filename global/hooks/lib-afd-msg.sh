#!/usr/bin/env bash
# lib-afd-msg.sh — route consumed Telegram messages to the project they address.
#
# `afd messages` CONSUMES every pending Telegram message on the server, so the
# first session whose hook polls receives all of them — including answers meant
# for a different session (2026-10-18: an "@<project> …" answer was eaten by one
# session while the project it named sat blocked on its question). Every consumer therefore files each
# message into a per-project queue, and each session takes only its own:
#   - `@<project> …`  → that project (a unique name prefix works: `@cfg`)
#   - a Telegram Reply → the project that SENT the replied-to message (`reply_to_project`
#                        from the server, CFG-838), unless it can be the answer or verdict
#                        that project's waiting relay is after (then the pool, lib-afd-pool.sh)
#   - untagged        → the shared pool while any relay waits on a Telegram question
#                        (marker $AFD_MSG_DIR/.waiting/<project>, CFG-779: the waiting
#                        relays claim from it, lib-afd-pool.sh), else the consumer
#   - a message naming the number of the OPEN question of a waiting relay → that relay's project,
#                        bound to the question, also when its @tag or Reply points at a project
#                        without that open question (CFG-1039, lib-afd-forward.sh; loaded lazily,
#                        and without it routing is as before). `afd forward` lives there too.
#   - unknown `@name` → the consumer, text intact (e.g. a bot mention)
#   - a message that is only `afk` / `afk on` / `afk off` (optionally after an
#     @tag) switches the global AFK flag instead of being queued
#   - a message that is only `care off` (optionally after an @tag) ends session caretaking
#     (lib-care.sh, CFG-1021) instead of being queued; it never touches AFK. A Telegram
#     `care` does NOT arm caretaking: it is an ordinary message. Without lib-care.sh beside
#     this file `care off` is queued like any other message.
#   - a message that is only `dnd` / `dnd on` / `dnd off` (optionally after an @tag) switches
#     DND through `afd dnd on|off` (CFG-1035; off sends the digest) instead of being queued
#   - a message that is only `loop off` (optionally after an @tag naming the project) ends the self-restarting
#     loops of that project — every loop on this machine without a tag — (lib-loop.sh, CFG-1257) instead of
#     being queued; a Telegram `loop …` never arms one: it is an ordinary message
#   - under DND (CFG-1257), any OTHER message of the user's — one that is queued — ends DND: `afd dnd off`
#     (the digest) and lib-dnd.sh's end (AFK restored, DND_END for sessions holding parked decisions)
#   - a Telegram `afk off` is his return (CFG-1430, lib-parked.sh): it stamps ~/.afd-back, and the project holding open
#     parked decisions gets USER_BACK once; a queued message is NOT a return (the owner 2026-12-11, Q-1430-B2)
#   - his Reply to the DND-end line (DND ended while AFK stays on, lib-parked.sh parked_dnd_end_notice, Q-1430-B7) is an
#     ordinary message routed by CFG-838 to the project that sent it; that session gets it with a PARKED_REPLY hint
#     (afk-deactivate.sh / afd-idle-wake.sh, parked_reply_hint) and decides from his words — no keyword (the owner,
#     Q-1430-C1: "i am talking to an llm, right? so why can i not just answer in plain text???"); `afx parked ask-now` is its command
#   - a message that is only `re-ask` (optionally after an @tag) re-sends every timed-out AFK
#     question still open and one summary of the defaults taken (lib-afd-asked.sh, CFG-1034)
#     instead of being queued
#   - a LATE ANSWER (CFG-1784 redesign, lib-afd-late-bind.sh, _afd_late_route): a Telegram Reply to a question or
#     its re-send, a line naming a question's number (`1910 2`, `#1910: later`, `@1910 2`, `2 for #1910`) or its
#     ID (`Q-CFG-REL6 2`), or a bare option number after his @tag (`@cfg 2`) with exactly one question of that
#     project open when he sent it, is judged from the SERVER's rows (his message, the questions, re-fetched by id),
#     recorded in the consent record there and filed with its project labelled late_answer_to, so no waiting relay
#     takes it for a newer question; a refusal is filed with why (late_why) and ONE Telegram line names the resend
#     forms; a message already on record as an answer, or an option pick for a question already answered (at the
#     console, in AFOS, on Telegram — CFG-1363's notice lives here now), is dropped with one line back. An @tag of
#     digits only names a question, never a project.
#
# Queue: $AFD_MSG_DIR/<project>.jsonl (default ~/.afd-msgs), one `afd messages`
# JSON line per message. Project = lowercased name of the main git repo of a dir.
# Every function is a silent no-op when the afd CLI is absent.
#
# CFG-1664 S2/S5 (docs/design/cfg1664-1667-fleet-modes.md): the SERVER routes. `afd messages --me <me> --waiting …
# --projects …` names this consumer's project, its waiting relays and this machine's registry list; the server hands
# this machine only the rows for projects live here (a unique name prefix resolved there, '@loc' → localva), parks a
# row for a project with no live session anywhere until that project's next start, and gives an ambiguous or unknown
# tag to the care lead with a route_note the delivery label shows. The per-project queue below stays: a consumer still
# files what it got for the other projects of THIS machine. An old server hands out every row as before, and the
# command parsing below stays for it (Telegram `afk` / `dnd` / `care off` / `loop off` / `re-ask` as text); with
# AFD_FLEET_MODES=1 the server takes the mode words itself and they never arrive here.
# CFG-1667: the fleet modes the CLI mirrored into this machine's flags on that poll arrive as lines in
# $AFD_MSG_DIR/.fleet/events; _afd_fleet_events runs their bash side effects and reports one token each.

# _python3 (lib-portable.sh, CFG-1087): on native Windows a bare python3 can be the Microsoft Store
# stub; everywhere else it is python3, unchanged. Fallback for a hooks dir without the lib.
source "$(dirname "${BASH_SOURCE[0]}")/lib-portable.sh" 2>/dev/null || true
type _python3 >/dev/null 2>&1 || _python3() { python3 "$@"; }

[[ "${_LIB_AFD_MSG_LOADED:-}" == "true" ]] && return 0

_afd_msg_dir() { echo "${AFD_MSG_DIR:-$HOME/.afd-msgs}"; }

# Pool, claims and locked queue operations (CFG-779/781); every function here that
# writes a queue goes through its lock. The load guard is set only once this succeeded,
# so a failed load does not poison the next attempt in the same shell.
source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-pool.sh" || return 1
_LIB_AFD_MSG_LOADED="true"

# afd_project_of <dir> — lowercased name of the MAIN git repo containing <dir>
# (a worktree resolves to its main repo), else of <dir> itself.
afd_project_of() {
    local dir="${1:-$PWD}" common root
    common=$(git -C "$dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
    if [[ -n "$common" && "$(basename "$common")" == ".git" ]]; then
        root=$(dirname "$common")
    else
        root=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null) || root="$dir"
    fi
    basename "$root" | tr '[:upper:]' '[:lower:]'
}

# _afd_known_projects — lowercased names of the git repos directly under $AFD_PROJECT_ROOTS
# (space-separated dirs, default $HOME). CFG-1103: only a dir with a .git (dir or file) is a
# project — a `<name>-backups` folder once made a short @tag ambiguous and the user's line fell to
# the consumer.
_afd_known_projects() {
    local r d
    for r in ${AFD_PROJECT_ROOTS:-$HOME}; do
        [[ -d "$r" ]] || continue
        for d in "$r"/*/; do
            [[ -d "$d" && -e "${d}.git" ]] && basename "$d" | tr '[:upper:]' '[:lower:]'
        done
    done | sort -u
}

# _afd_registered_projects — lowercased names of the projects REGISTERED in the fleet's registry.md (AFD_REGISTRY, else the
# config repo's — lib-detect-repo.sh): the Project column and the Path's basename of every P1–P5 row, read as care_registry_rows
# does. CFG-1809 (review LOW-2): a delivery label may name a project only by a registered name — a `.git` under $HOME (what
# _afd_known_projects counts, for routing) is something any agent can make. No registry: nobody is named.
_afd_registered_projects() {
    local reg="${AFD_REGISTRY:-}"
    if [[ -z "$reg" ]]; then
        declare -F _detect_config_repo >/dev/null || source "$(dirname "${BASH_SOURCE[0]}")/lib-detect-repo.sh" 2>/dev/null || return 0
        reg="$(_detect_config_repo 2>/dev/null)/registry.md"
    fi
    [[ -f "$reg" ]] || return 0
    awk -F'|' '/^\|/ {
        p = $3; gsub(/^[ \t]+|[ \t]+$/, "", p); if (p !~ /^P[1-5]$/) next
        n = $2; d = $5; gsub(/^[ \t]+|[ \t]+$/, "", n); gsub(/^[ \t]+|[ \t]+$/, "", d); gsub(/`/, "", d)
        sub(/[ \t].*$/, "", d); sub(/\/+$/, "", d); sub(/.*\//, "", d)
        if (n != "") print tolower(n); if (d != "") print tolower(d) }' "$reg" 2>/dev/null | sort -u
}

# _afd_resolve_target <name> — the known project <name> means (exact, else a
# unique prefix), or nothing.
_afd_resolve_target() {
    local want="$1" known matches
    known=$(_afd_known_projects)
    if grep -qxF -- "$want" <<< "$known"; then echo "$want"; return; fi
    matches=$(grep -E "^$(printf '%s' "$want" | sed 's/[.]/\\./g')" <<< "$known" || true)
    [[ -n "$matches" && $(wc -l <<< "$matches") -eq 1 ]] && echo "$matches"
}

# afd_short_name <project> — the shortest prefix (3+ chars) that _afd_resolve_target
# maps back to <project>, for the "@<tag>" hint in a Telegram question; empty when no
# tag routes to <project> (it is not under AFD_PROJECT_ROOTS).
afd_short_name() {
    local p="$1" n
    [[ "$(_afd_resolve_target "$p")" == "$p" ]] || return 0   # no tag routes here
    for (( n = 3; n < ${#p}; n++ )); do
        [[ "$(_afd_resolve_target "${p:0:n}")" == "$p" ]] && { echo "${p:0:n}"; return; }
    done
    echo "$p"
}

# afd_marker_write <marker> <content> — write a waiting marker atomically (dot-prefixed temp
# file in the same dir, then rename): no reader ever sees it empty or half-written.
afd_marker_write() {
    local tmp; tmp="$(dirname "$1")/.$(basename "$1").tmp.$$"
    printf '%s\n' "$2" > "$tmp" 2>/dev/null && mv -f "$tmp" "$1" 2>/dev/null
}

# _afd_marker_live <marker> — 0 while the relay that wrote it ("<pid> <question id>")
# is alive. A dead relay's marker (SIGKILL skips its EXIT trap) is removed here. An EMPTY
# marker is not live but is never deleted: a truncating rewrite once let a reader delete a
# live relay's marker and demote it to non-waiter (review 2026-10-25).
_afd_marker_live() {
    local pid
    pid=$(cut -d' ' -f1 "$1" 2>/dev/null)
    [[ -n "$pid" ]] || return 1
    [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null && return 0
    rm -f "$1"
    return 1
}

# _afd_live_waiters — every project whose relay is waiting on a Telegram question, one
# per line (dead relays' markers are removed on the way).
_afd_live_waiters() {
    local w="$(_afd_msg_dir)/.waiting" f
    [[ -d "$w" ]] || return 0
    for f in "$w"/*; do
        [[ -f "$f" ]] && _afd_marker_live "$f" && basename "$f"
    done
    return 0
}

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

# _afd_fwd_lib — load lib-afd-forward.sh (CFG-1039) on first need; 1 when it cannot load.
_afd_fwd_lib() {
    declare -F afd_question_route >/dev/null || source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-forward.sh" 2>/dev/null
    declare -F afd_question_route >/dev/null
}

# afd_delivery_label <json line> <me> — "<time>\x1f<persona>\x1f<label>", then the text, for a line
# the prompt hook or the idle waiter delivers (lib-afd-forward.sh); without that lib, no label.
afd_delivery_label() {
    _afd_fwd_lib && { _afd_fwd_delivery "$@"; return; }
    printf '%s' "$1" | _python3 -I -c 'import json,sys; d=json.load(sys.stdin); print("%s\x1f%s\x1f" % (str(d.get("timestamp",""))[:16], d.get("persona") or "")); print(d.get("message",""))' 2>/dev/null
}

# _afd_question_reroute <json line> <text> <live waiters> — CFG-1039: 0 with _AFD_RR_TARGET (the
# project) and _AFD_RR_LINE (the line, bound to its question or marked ambiguous) when the text starts
# with a question number of a waiting relay (lib-afd-forward.sh); 1 otherwise. An ambiguous line's
# notice for the user is added to afd_route_messages' _AFD_RR_NOTICES, which _afd_run_later sends.
# Fast path: no relay waiting or no digit in the text, no python.
_afd_question_reroute() {
    local out first
    [[ -n "$3" && "$2" =~ [0-9] ]] || return 1
    _afd_fwd_lib || return 1
    out=$(afd_question_route "$1" "$3"); first="${out%%$'\n'*}"
    [[ "$first" == *' {'* ]] || return 1
    _AFD_RR_TARGET="${first%% *}"; _AFD_RR_LINE="${first#* }"
    [[ "$out" == *$'\n'"NOTICE "* ]] && _AFD_RR_NOTICES+="${out#*$'\n'NOTICE }"$'\n'
    return 0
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

# _afd_late_lib — lib-afd-late-bind.sh (CFG-1784) on first need; 1 when it cannot load.
_afd_late_lib() {
    declare -F afd_late_bind >/dev/null || source "$(dirname "${BASH_SOURCE[0]}")/lib-afd-late-bind.sh" 2>/dev/null
    declare -F afd_late_bind >/dev/null
}

# _afd_late_candidate <line> <text> — 0 when the line may be a late answer (lib-afd-late-bind.sh judges it): a Telegram
# Reply (reply_to a number), a leading or bare number after an optional @tag, a "#N", or a question ID (Q-…). Pure bash;
# anything else never reaches the server.
_afd_late_candidate() {
    local t="${2#"${2%%[![:space:]]*}"}" reply='"reply_to":[[:space:]]*[1-9]' num='^(@[A-Za-z0-9_.-]+[[:space:]:,]*)?[#@]?[0-9]+[:,.)]?([[:space:]]|$)' qid='[Qq]-[A-Za-z0-9]'
    [[ "$1" =~ $reply ]] && return 0
    [[ "$t" =~ $num ]] && return 0
    [[ "$t" == *'#'[0-9]* ]] && return 0
    [[ "$t" =~ $qid ]] && return 0
    return 1
}

# _afd_late_route <line> <me> <live waiters> — CFG-1784: the verdict of lib-afd-late-bind.sh on a consumed line, judged
# from the server's rows and recorded there (never here): 0 with _AFD_LB_VERB (BIND | SKIP | OPEN | DROP), _AFD_LB_TARGET
# (the project the line is filed for), _AFD_LB_LINE (the line, labelled) and _AFD_LB_NOTICE (one Telegram line for the
# user, or empty); 1 for NONE — today's routing. Fast path: _afd_late_candidate first, no python otherwise.
_afd_late_route() {
    local out first
    _AFD_LB_VERB="" _AFD_LB_TARGET="" _AFD_LB_LINE="" _AFD_LB_NOTICE=""
    _afd_late_lib || return 1
    out=$(afd_late_bind "$1" "$2" "$3"); first="${out%%$'\n'*}"
    case "$first" in BIND\ *|SKIP\ *|OPEN\ *|DROP\ *) ;; *) return 1 ;; esac
    _AFD_LB_VERB="${first%% *}"; first="${first#* }"
    _AFD_LB_TARGET="${first%% *}"; _AFD_LB_LINE="${first#* }"
    [[ "$_AFD_LB_TARGET" == - ]] && _AFD_LB_TARGET=""
    [[ "$out" == *$'\n'"NOTICE "* ]] && { _AFD_LB_NOTICE="${out#*$'\n'NOTICE }"; _AFD_LB_NOTICE="${_AFD_LB_NOTICE%%$'\n'*}"; }
    return 0
}

# afd_route_messages <me> — consume pending messages, file each into its queue.
# Prints "afk:on"/"afk:off" for a Telegram AFK switch, "dnd:on|dnd:off[:failed]" for a Telegram
# DND switch (CFG-1035), "care:off[:owner|:none|:failed]"
# for a Telegram `care off` (CFG-1021, see _afd_care_off) and "reask:<n>:<m>" for a Telegram
# `re-ask` (CFG-1034), then every OTHER project it queued messages for, once each (the pool is
# not a project and is not printed).
afd_route_messages() {
    local me="$1" cli="$HOME/.local/bin/afd" dir line text target waiters raw foreign="" cmd status="" care="" loopoff="" bare later="" tag numtag _AFD_RR_NOTICES="" _AFD_DND_ME="$1" _AFD_FLEET_TOKENS=""
    [[ -x "$cli" && -n "$me" ]] || return 0
    dir=$(_afd_msg_dir)
    waiters=$(_afd_live_waiters)
    # CFG-1664 S2/S5: the server routes — this poll names the consumer's project, its waiting relays and this
    # machine's registry list, and gets only this machine's rows (an old server: every row, as before)
    raw=$(timeout -k 2 3 "$cli" messages --me "$me" --waiting "$(_afd_csv <<< "$waiters")" --projects "$(_afd_known_projects | _afd_csv)" 2>/dev/null) || true
    _afd_fleet_events "$me"   # CFG-1667: the fleet modes that poll mirrored here
    [[ -n "$raw" || -n "$_AFD_FLEET_TOKENS" ]] || return 0
    mkdir -p "$dir"
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        text=$(printf '%s' "$line" | _python3 -I -c "import sys,json; print(json.load(sys.stdin).get('message',''))" 2>/dev/null)
        cmd=$(printf '%s' "$text" | sed -E 's/^@[A-Za-z0-9_.-]+[[:space:]]*//; s/^[[:space:]]+//; s/[[:space:]!.]+$//' | tr '[:upper:]' '[:lower:]')
        case "$cmd" in
            afk|"afk on") _afd_afk_switch on "$cli";  status="$_AFD_AFK_TOKEN"; continue ;;
            "afk off")    _afd_afk_switch off "$cli"; status="$_AFD_AFK_TOKEN"; continue ;;
            dnd|"dnd on") later="$later dnd:on";  continue ;;   # slow: after the loop (_afd_run_later)
            "dnd off")    later="$later dnd:off"; continue ;;
        esac
        if [[ "$cmd" =~ ^care[[:space:]]+off$ ]] && _afd_care_off; then care="$_AFD_CARE_TOKEN"; continue; fi
        tag=""; [[ "$text" =~ ^@([A-Za-z0-9_.-]+) ]] && tag="${BASH_REMATCH[1]}"
        if [[ "$cmd" =~ ^loop[[:space:]]+off$ ]] && _afd_loop_off "$tag"; then loopoff="$_AFD_LOOP_TOKEN"; continue; fi
        if [[ "$cmd" == re-ask ]] && _afd_asked_lib; then later="$later reask"; continue; fi
        # CFG-1257: any other message of the user's ends DND (once per batch; a `dnd` command in it wins)
        [[ -f "$HOME/.afd-dnd" && "$later" != *dnd:* ]] && later="$later dnd:end"
        # A bare "@project" (nothing, or only a "#number", after the tag) while a relay waits is a
        # redirect verdict for that relay's ask-back: pooled too. Otherwise a line naming a waiting
        # relay's open question goes to it (CFG-1039); an explicit @tag wins over a Reply's project.
        target=""; bare=false; [[ "$cmd" =~ ^(#[0-9]+[[:space:]]*)*$ ]] && bare=true
        # An @tag of digits only ("@1897 later") names a question, not a project (CFG-1149).
        tag=""; [[ "$text" =~ ^@([A-Za-z0-9_.-]+) ]] && tag="${BASH_REMATCH[1]}"
        [[ "$tag" =~ ^[0-9]+$ ]] && tag=""
        if ! $bare && _afd_question_reroute "$line" "$text" "$waiters"; then
            target="$_AFD_RR_TARGET"; line="$_AFD_RR_LINE"
        elif _afd_late_candidate "$line" "$text" && _afd_late_route "$line" "$me" "$waiters"; then
            # CFG-1784: a late answer — a Reply to a question, "#N" / "N <answer>", a question ID, a bare option number
            # after his @tag — is bound from the server's rows and recorded by lib-afd-late-bind.sh (BIND), filed with
            # why it was not (SKIP), handed to the live relay a leading ID names (OPEN), or dropped as a message already
            # on record or an option pick for an answered question (DROP) — one Telegram line per refusal or drop,
            # sent after the loop (replaces the CFG-1363 console notice and the CFG-1149 late-number label)
            [[ -n "$_AFD_LB_NOTICE" ]] && _AFD_RR_NOTICES+="$_AFD_LB_NOTICE"$'\n'
            [[ "$_AFD_LB_VERB" == DROP ]] && continue
            target="$_AFD_LB_TARGET"; line="$_AFD_LB_LINE"
            [[ -n "$target" ]] || { [[ -n "$tag" ]] && target=$(_afd_resolve_target "$(printf '%s' "$tag" | tr '[:upper:]' '[:lower:]')"); }
        elif [[ -n "$tag" ]] && { ! $bare || [[ -z "$waiters" ]]; }; then
            target=$(_afd_resolve_target "$(printf '%s' "$tag" | tr '[:upper:]' '[:lower:]')")
            target="${target:-$me}"              # unknown @name: the consumer, text intact
        else
            numtag=false; [[ "$text" =~ ^@[0-9]+([[:space:]:,]|$) ]] && numtag=true
            target=$(_afd_reply_origin "$line")  # a Reply: the session that sent what it answers (CFG-838)
            if [[ -z "$target" ]] && $numtag && ! $bare; then
                target="$me"                     # an @number naming no question: the consumer, never the pool (S2)
            elif [[ -z "$target" && -n "$waiters" ]]; then
                afd_pool_add "$line"; continue   # a waiting relay claims it (CFG-779)
            fi
        fi
        target="${target:-$me}"
        _afd_locked _afd_append_line "$dir/$target.jsonl" "$line"
        [[ "$target" != "$me" && " $foreign " != *" $target "* ]] && foreign="$foreign $target"
    done <<< "$raw"
    # shellcheck disable=SC2086 — the command words are ours, space-separated
    _afd_run_later "$cli" $later
    [[ -n "$status" ]] && echo "$status"
    [[ -n "$_AFD_LATER_DND" ]] && echo "$_AFD_LATER_DND"
    [[ -n "$care" ]] && echo "$care"
    [[ -n "$loopoff" ]] && echo "$loopoff"
    [[ -n "$_AFD_LATER_REASK" ]] && echo "$_AFD_LATER_REASK"
    for target in $_AFD_FLEET_TOKENS; do echo "$target"; done   # CFG-1667: fleet:<mode>:… tokens
    for target in $foreign; do echo "$target"; done
    return 0
}

# afd_question_waiting <me> — true while <me>'s AskUserQuestion relay waits for a
# Telegram answer. The relay then owns the queue: any other consumer taking from it
# could eat the answer and leave the relay blocked (2026-10-20, #406/#408). Liveness
# comes from the relay pid in the marker, so a killed relay never silences a project.
afd_question_waiting() {
    local m
    m="$(_afd_msg_dir)/.waiting/$1"
    [[ -n "$1" && -f "$m" ]] && _afd_marker_live "$m"
}

# afd_claude_pid — the Claude Code process this hook runs under: the nearest
# ancestor whose command name starts with "claude". Empty when there is none.
afd_claude_pid() {
    local p=$PPID c
    while [[ -n "$p" && "$p" -gt 1 ]]; do
        c=$(cat "/proc/$p/comm" 2>/dev/null) || return 1
        [[ "$c" == claude* ]] && { echo "$p"; return 0; }
        p=$(awk '{print $4}' "/proc/$p/stat" 2>/dev/null)
    done
    return 1
}

# afd_take_messages <me> — print and remove this project's queued lines, plus the untagged
# pool once no relay waits any more (zero waiters: untagged belongs to the consumer, as it
# did before the pool), or the pooled lines every live waiter has already rejected — except a
# pooled Reply to ANOTHER project's message, which is re-filed there (CFG-838, lib-afd-pool.sh).
# Consumers other than the waiting relay check afd_question_waiting first; the relay itself
# peeks and deletes by id (lib-afd-ask.sh) and never takes. CFG-1809 (a): a forwarded line (`afd forward` filed) stays queued —
# it is type-only; with --only-forwarded (the idle waiter, which types it, once its ordinary take came back empty — review
# MED-3: a batch is never mixed) ONLY the forwarded lines of this project's queue are taken, never the pool. CFG-1809 (b): so
# does a relay line (`afd relay-answer` filed, a relay_q key; lib-afd-relay.sh) — --only-relay takes those alone.
afd_take_messages() {
    local me="$1" live
    [[ -n "$me" ]] || return 0
    if [[ "${2:-}" == --only-forwarded ]]; then _afd_locked _afd_take_file_only_forwarded "$(_afd_msg_dir)/$me.jsonl"; return 0; fi
    if [[ "${2:-}" == --only-relay ]]; then _afd_locked _afd_take_file_only_relay "$(_afd_msg_dir)/$me.jsonl"; return 0; fi
    _afd_locked _afd_take_file_but_forwarded "$(_afd_msg_dir)/$me.jsonl"
    live=$(_afd_live_waiters)
    if [[ -z "$live" ]]; then
        _afd_locked _afd_take_file "$(_afd_pool_file)"
    else
        _afd_locked _afd_pool_take_rejected "$live"
    fi | _afd_refile_replies "$me"
    return 0
}

# afd_message_text <json line> — the message text with a leading @<project> stripped.
afd_message_text() {
    printf '%s' "$1" | _python3 -I -c "
import sys, json, re
m = json.load(sys.stdin).get('message', '')
print(re.sub(r'^@[A-Za-z0-9_.-]+[\s:,]*', '', m).strip())" 2>/dev/null
}

# afd_message_id <json line> — the numeric id, or 0.
afd_message_id() {
    printf '%s' "$1" | _python3 -I -c "
import sys, json
try: print(int(json.load(sys.stdin).get('id', 0)))
except Exception: print(0)" 2>/dev/null
}

# afd_wake_hint <me> <session_id> — CFG-776. A session drains its queue only on its
# own next prompt, so a message filed for an IDLE session waits forever unless some
# other session wakes it (2026-10-19: the user's @aiware messages sat 10+ min). Hooks
# cannot call SendMessage, so every hook that sees the model prints this hint: one
# line naming each OTHER project whose queue has been undelivered for longer than
# AFD_WAKE_AFTER seconds (default 30), at most once per session per message id.
# Fast path: no queue files → no output, no python.
afd_wake_hint() {
    local me="$1" sid="${2:-nosession}" dir q p after now told ids new out=""
    dir=$(_afd_msg_dir)
    compgen -G "$dir/*.jsonl" >/dev/null || return 0
    after="${AFD_WAKE_AFTER:-30}"; now=$(date +%s)
    told="$dir/.told/${sid//[^A-Za-z0-9_-]/_}"
    for q in "$dir"/*.jsonl; do
        p=$(basename "$q" .jsonl)
        [[ "$p" == "$me" || ! -s "$q" ]] && continue
        (( now - $(stat -c %Y "$q" 2>/dev/null || echo "$now") >= after )) || continue
        ids=$(_python3 -I -c "
import sys, json
for l in open(sys.argv[1]):
    try: i = int(json.loads(l).get('id', 0) or 0)
    except Exception: continue
    if i > 0: print(i)   # a relay line (CFG-1809 (b): relay_q, no id) is no Telegram message of his" "$q" 2>/dev/null)
        new=""
        for id in $ids; do
            grep -qx "$p:$id" "$told" 2>/dev/null && continue
            new="$new #$id"
            mkdir -p "$dir/.told" && echo "$p:$id" >> "$told"
        done
        [[ -n "$new" ]] && out="$out @$p:$new ($(_afd_live_session "$p"));"
    done
    [[ -n "$out" ]] || return 0
    echo "TELEGRAM_UNDELIVERED (CFG-776):${out%;} — Telegram message(s) from the user are queued for another project whose session has not picked them up (it is probably idle; a session drains its queue only on its next prompt). Do not act on them. For each one named live: SendMessage to the quoted name (its current ListAgents name, resolved by pid — never search by project name): \"Telegram message(s) are queued for you; your prompt hook delivers them.\" For each with no live session, tell the user: afd notify all \"[$me] @<project> has no live session; your message waits for its next start\" --channel telegram"
}

# _afd_live_session <project> — CFG-1636: "live as pid <pid>, ListAgents name \"<name>\"" for each live pid whose Claude
# Code session record has that project as its cwd (basename, or the project above a .claude/worktrees/ path), else "no
# live session". ListAgents shows the record's auto title, never the project name, and records live in every config dir
# (the mirror, claude-swap stores), so all are read; only a record with a messagingSocketPath is a session (a claude-swap
# lease record has the af shell's pid and no socket). AFD_SESSION_DIRS (colon-separated) replaces the defaults (tests).
_afd_live_session() {
    local dirs="${AFD_SESSION_DIRS:-${CLAUDE_CONFIG_DIR:+$CLAUDE_CONFIG_DIR/sessions:}$HOME/.cc-mirror/mclaude/config/sessions:$HOME/.local/share/claude-swap/sessions/*/sessions}"
    _python3 -I -c '
import glob, json, os, re, sys
p, seen, out = sys.argv[1], set(), []
for d in sys.argv[2].split(":"):
    for f in glob.glob(os.path.join(d, "*.json")):
        try: r = json.load(open(f))
        except Exception: continue
        pid, cwd = r.get("pid"), r.get("cwd") or ""
        m = re.match(r"(.*)/\.claude/worktrees/", cwd)
        if not r.get("messagingSocketPath") or not isinstance(pid, int) or pid in seen or os.path.basename(m.group(1) if m else cwd.rstrip("/")) != p: continue
        try: os.kill(pid, 0)
        except Exception: continue
        seen.add(pid); out.append("live as pid %d, ListAgents name \"%s\"" % (pid, r.get("name") or "?"))
print("; ".join(out) or "no live session")' "$1" "$dirs" 2>/dev/null || echo "liveness unknown"
}
