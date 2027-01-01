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
#                        relays claim from it, lib-afd-pool.sh), else the consumer. CFG-1782 (MG Q-CFG-1782
#                        "Strict binding"): the SERVER hands an untagged free-text line to a machine only while
#                        exactly ONE question is open fleet-wide (a relay waiting anywhere, or a question a machine
#                        reported timed out and unanswered within the hour — `--timed-out` below); with several
#                        open it delivers it to nobody and tells the user once to Reply or prefix #id/@tag, so the
#                        pool's `single` take (lib-afd-ask.sh) only ever sees the one open question's answer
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
# Every function is a silent no-op when the afd CLI is absent. Split into parts beside it (CFG-1788, see the loader below):
# lib-afd-msg-modes.sh, lib-afd-msg-reroute.sh, lib-afd-msg-wake.sh — callers source this file alone.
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

# CFG-1788: this file was split at 600 lines (CFG-171) into parts beside it, moved unchanged and sourced here before any
# function of this file is defined: lib-afd-msg-modes.sh (the Telegram mode commands, the fleet events, the slow commands
# after a batch), lib-afd-msg-reroute.sh (question reroute, late-answer route, delivery label) and lib-afd-msg-wake.sh (the
# wake hint). Callers source this file alone. Fail closed: when a part cannot be sourced, every function the parts defined
# on the way is removed again and this file returns 1 with none of its own defined and the guard unset — what a caller
# sees without the lib (as when the pool lib above fails), never a half-loaded library that silently skips a route.
_afd_msg_parts_load() {
    local d fn before
    d=$(dirname "${BASH_SOURCE[0]}")
    before=$'\n'"$(compgen -A function || true)"$'\n'
    # each part named literally, so template-push's call graph sees the files it must ship (CFG-1788)
    source "$d/lib-afd-msg-modes.sh" && source "$d/lib-afd-msg-reroute.sh" && source "$d/lib-afd-msg-wake.sh" && return 0
    while IFS= read -r fn; do
        [[ -n "$fn" && "$before" != *$'\n'"$fn"$'\n'* ]] && unset -f "$fn"
    done < <(compgen -A function)
    return 1
}
_afd_msg_parts_load || { unset -f _afd_msg_parts_load; return 1; }
unset -f _afd_msg_parts_load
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

# The Telegram mode commands (afk / dnd / care off / loop off / re-ask), the fleet events and the slow commands after a
# batch live in lib-afd-msg-modes.sh; the question reroute, the late-answer route and the delivery label in
# lib-afd-msg-reroute.sh (both sourced above, CFG-1788).

# afd_route_messages <me> — consume pending messages, file each into its queue.
# Prints "afk:on"/"afk:off" for a Telegram AFK switch, "dnd:on|dnd:off[:failed]" for a Telegram
# DND switch (CFG-1035), "care:off[:owner|:none|:failed]"
# for a Telegram `care off` (CFG-1021, see _afd_care_off) and "reask:<n>:<m>" for a Telegram
# `re-ask` (CFG-1034), then every OTHER project it queued messages for, once each (the pool is
# not a project and is not printed).
afd_route_messages() {
    local me="$1" cli="$HOME/.local/bin/afd" dir line text target waiters timed="" raw foreign="" cmd status="" care="" loopoff="" bare later="" tag numtag _AFD_RR_NOTICES="" _AFD_DND_ME="$1" _AFD_FLEET_TOKENS=""
    [[ -x "$cli" && -n "$me" ]] || return 0
    dir=$(_afd_msg_dir)
    waiters=$(_afd_live_waiters)
    # CFG-1782: this machine's timed-out questions still open within the hour (lib-afd-asked.sh) — the server counts them,
    # with every waiting relay fleet-wide, as the open questions an untagged free-text line is judged against; none → ""
    # (the server clears this machine's report); without the lib nothing is reported either
    _afd_asked_lib && timed=$(afd_asked_open_timeouts | _afd_csv)
    # CFG-1664 S2/S5: the server routes — this poll names the consumer's project, its waiting relays and this
    # machine's registry list, and gets only this machine's rows (an old server: every row, as before)
    raw=$(timeout -k 2 3 "$cli" messages --me "$me" --waiting "$(_afd_csv <<< "$waiters")" --timed-out "$timed" --projects "$(_afd_known_projects | _afd_csv)" 2>/dev/null) || true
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

# afd_wake_hint and _afd_live_session (the TELEGRAM_UNDELIVERED hint, CFG-776/1636) live in lib-afd-msg-wake.sh (CFG-1788).
