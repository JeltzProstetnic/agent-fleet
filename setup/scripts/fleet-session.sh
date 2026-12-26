#!/usr/bin/env bash
# fleet-session.sh — ONE non-interactive command for a headless caller (a voice assistant's brain, a `claude -p`)
# to list, start, talk to, read, stop fleet project sessions and run caretaking (CFG-1130). It types nothing
# itself: every key into a session goes through remote-session.sh and its typing gate (CFG-1028), caretaking
# through the caretaker project's session (the `care` prompt hook) or care.sh — so the caller never becomes the caretaker.
#
# Rules carried as written from the owner's decisions of 2026-11-25 (E47 / E49 / E54):
#   - a state change — start, stop, any line typed into a session, care on / off — happens only on the user's spoken
#     yes: those verbs REQUIRE --ordered "<the user's words>" (exit 3 before anything runs) and pass them to
#     remote-session.sh, whose gate logs them (~/.claude/logs/remote-session.log). The gate is never bypassed here.
#   - every registered project may be started and talked to, but NO content of the CONFIDENTIAL family reaches the caller:
#     `read` of a session under the conf's confidential_root, or of a registry project that is confidential_parent or has it as
#     Parent, returns its status only, never reply text (setup/config/fleet-session-confidential.conf, CFG-1174 D6; no conf = all readable).
#   - caretaking runs through the existing caretaker (care.sh, knowledge/session-care.md): `care on` hands the
#     `care …` line to the caretaker project's session — the config repo this script lives in, FLEET_SESSION_CARETAKER
#     overrides (D7): sent to a live one, else it is started with that first line — then switches AFK on so the shift
#     starts at once (E58); `care off` runs care.sh off, which any session may do, and leaves AFK alone; `care status`
#     reads ~/.afd-care.
#
# Usage:
#   fleet-session.sh list                                      live sessions: project, status, pid, context %, worktree (CFG-1531)
#   fleet-session.sh start <project> [--headless|--window] --ordered "<words>"   remote-session.sh start <project> … --then startup
#                                    (--headless, CFG-1151: no window — a detached tmux session fleet-<project>; neither: headless by
#                                    itself while a game runs, its note in the line, CFG-1398; --window: a tab anyway; care on alike)
#   fleet-session.sh show <project>                            a headless session as a Windows Terminal tab attached to
#                                    tmux session fleet-<project> (CFG-1152; types nothing, no --ordered; off WSL: names the attach)
#   fleet-session.sh send <project> "<text>" --ordered "<words>"   one line (newlines become spaces)
#   fleet-session.sh read <project|pid> [--wait S]             its latest finished reply (read-only, no --ordered)
#                                    list / send / read reach a session on the fleet's OTHER machine when this one has none
#                                    (fleet-session-peers-lib.sh, CFG-1731); FLEET_SESSION_PEERS=off keeps them on this machine
#   fleet-session.sh stop <project> --ordered "<words>" [--end-wait S]   remote-session.sh end-exit
#   fleet-session.sh interrupt <project> --ordered "<words>"   remote-session.sh interrupt: stop its running shutdown (CFG-1451)
#   fleet-session.sh care on [<project>…] [<50-90>] --ordered "<words>"   + afd afk on
#   fleet-session.sh care off --ordered "<words>"
#   fleet-session.sh care status
# Output: plain text, one fact per line, speakable; a reply longer than FLEET_SESSION_MAX_CHARS (4000) is cut and
# says so. A headless `claude -p` record (entrypoint sdk-*) is not a session here (CFG-1131).
# Exit: 0 ok (a busy or empty `read` included — it says so), 2 usage / unknown project / no or several live
# sessions, 3 refused (no --ordered, the typing gate, a dialog, no transcript), 4 the action failed
# (remote-session's or care.sh's message passed through).
# Env (tests): FLEET_SESSION_RS (remote-session.sh), FLEET_SESSION_CARE (care.sh), FLEET_SESSION_AFD (afd), FLEET_SESSION_MAX_CHARS,
# FLEET_SESSION_SIDECARS (the statusline's .context-budget-<sid>.json dir), FLEET_SESSION_CONF (the conf), FLEET_SESSION_CONFIDENTIAL_ROOT /
# FLEET_SESSION_CONFIDENTIAL_PARENT (override its keys), FLEET_SESSION_CARETAKER, RS_REGISTRY, CARE_LIB, plus remote-session-lib.sh's
# (RS_PROC, RS_CC_DIR, RS_POLL …) and lib-care.sh's (CARE_FILE …) knobs. Tests: setup/tests/test-fleet-session.sh

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# CFG-1174 D17: Linux/WSL only for now (/proc, ptys, tmux); the native Windows port is CFG-1178. lib-portable.sh ships.
source "$SCRIPT_DIR/../../global/hooks/lib-portable.sh" 2>/dev/null && _is_native_windows && { echo "fleet-session: Linux/WSL only for now (native Windows is CFG-1178)" >&2; exit 2; }
# shellcheck source=remote-session-lib.sh
source "$SCRIPT_DIR/remote-session-lib.sh"   # discovery across every config dir (CFG-1032), records, transcripts
# shellcheck source=afleet-lib.sh
source "$SCRIPT_DIR/afleet-lib.sh"           # parse_registry: the rows af resolves project names from
# shellcheck source=remote-session-launch.sh
source "$SCRIPT_DIR/remote-session-launch.sh"  # headless_name: the tmux session a --headless start made (CFG-1151)
# shellcheck source=fleet-session-read-lib.sh
source "$SCRIPT_DIR/fleet-session-read-lib.sh"  # the read verb and its reply judge (moved out at the 400-line limit, CFG-1451)
# shellcheck source=fleet-session-list-lib.sh
source "$SCRIPT_DIR/fleet-session-list-lib.sh"  # the live sessions and the registry, read once per call (CFG-1738)
# shellcheck source=fleet-session-peers-lib.sh
source "$SCRIPT_DIR/fleet-session-peers-lib.sh"  # send / read / list reach the other machine's sessions (CFG-1731)

FS_RS="${FLEET_SESSION_RS:-$SCRIPT_DIR/remote-session.sh}"
FS_NUDGE="${FLEET_SESSION_NUDGE:-$SCRIPT_DIR/remote-session-nudge.sh}"   # the one-word wake of an idle session (CFG-1705 S4)
FS_CARE="${FLEET_SESSION_CARE:-$SCRIPT_DIR/care.sh}"
FS_AFD="${FLEET_SESSION_AFD:-$(command -v afd 2>/dev/null || echo "$HOME/.local/bin/afd")}"
FS_MAX="${FLEET_SESSION_MAX_CHARS:-4000}"
FS_SIDECARS="${FLEET_SESSION_SIDECARS:-${CONTEXT_BUDGET_DIR:-$HOME/.claude}}"
FS_REG="${RS_REGISTRY:-$SCRIPT_DIR/../../registry.md}"
FS_CONF="${FLEET_SESSION_CONF:-$SCRIPT_DIR/../config/fleet-session-confidential.conf}"   # the confidential family (D6); absent = none
FS_CARETAKER="${FLEET_SESSION_CARETAKER:-$(basename "$(cd "$SCRIPT_DIR/../.." && pwd)")}"   # the config repo this script lives in (D7)
FS_CONFIDENTIAL_ROOT="" FS_CONFIDENTIAL_PARENT=""
VERB="" TARGET="" TEXT="" ORDERED="" WAIT="" END_WAIT="" WORDS=() FS_TMP="" HEADLESS=0 WINDOW=0 HOW=() LINE="" HAS_LINE=0
FS_PID="" FS_CWD="" FS_HITS=0 FS_REASON="" FS_NAME="" RS_RC=0 RS_OUT="" RS_ERR=""

die()   { echo "fleet-session: ${1:-failed with no reason recorded — a bug in fleet-session.sh}" >&2; exit "${2:-2}"; }
usage() { die "usage: fleet-session.sh list | start <project> [--headless|--window] --ordered W | show <project> | send <project> \"<text>\" --ordered W | nudge <project> --ordered W [--line \"<text>\"] | read <project|pid> [--wait S] | stop <project> --ordered W [--end-wait S] | interrupt <project> --ordered W | care on [<project>…] [<50-90>] [--headless|--window] --ordered W | care off --ordered W | care status${1:+ — $1}" 2; }

parse_args() {
    local pos=()
    while (( $# )); do
        case "$1" in
            --ordered)  (( $# >= 2 )) || usage "--ordered needs the user's words"; ORDERED="$2"; shift ;;
            --line)     (( $# >= 2 )) || usage "--line needs the text"; take_line "$2"; shift ;;   # CFG-1768: nudge types his whole line
            --wait)     [[ "${2:-}" =~ ^[0-9]+$ ]] || usage "--wait needs seconds"; WAIT="$2"; shift ;;
            --end-wait) [[ "${2:-}" =~ ^[0-9]+$ ]] || usage "--end-wait needs seconds"; END_WAIT="$2"; shift ;;
            --headless) HEADLESS=1 HOW+=(--headless) ;;   # start, care on (CFG-1151): af in a detached tmux session, no window
            --window)   WINDOW=1 HOW+=(--window) ;;       # start, care on (CFG-1398): a tab even while a game runs
            -h|--help)  sed -n '2,/^$/p' "$0"; exit 0 ;;
            --*)        usage "unknown option '$1'" ;;
            *)          pos+=("$1") ;;
        esac
        shift
    done
    (( ${#pos[@]} )) || usage
    VERB="${pos[0]}"; TARGET="${pos[1]:-}"
    case "$VERB" in
        list)  (( ${#pos[@]} == 1 )) || usage "list takes no argument"; (( ! ${#HOW[@]} )) || usage "--headless / --window belong to start and care on" ;;
        start|stop|read|show|interrupt|nudge) (( ${#pos[@]} == 2 )) && [[ -n "$TARGET" ]] || usage "$VERB takes one project" ;;&
        start) ;;
        stop|read|show|interrupt|nudge) (( ! ${#HOW[@]} )) || usage "--headless / --window belong to start and care on" ;;
        send)  (( ${#pos[@]} == 3 )) || usage "send takes a project and ONE quoted text"; (( ! ${#HOW[@]} )) || usage "--headless / --window belong to start and care on"; take_text "${pos[2]}" ;;
        care)  WORDS=("${pos[@]:2}")
               case "$TARGET" in on) ;; off|status) (( ${#pos[@]} == 2 )) || usage "care $TARGET takes no words"
                                 (( ! ${#HOW[@]} )) || usage "--headless / --window belong to start and care on" ;;
                                 *) usage "care on | off | status (got '${TARGET:-nothing}')" ;; esac ;;
        *)     usage "unknown verb '$VERB'" ;;
    esac
    (( HEADLESS && WINDOW )) && usage "--headless and --window exclude each other"
    (( HAS_LINE )) && [[ "$VERB" != nudge ]] && usage "--line applies to nudge only"
    [[ -n "$WAIT" && "$VERB" != read ]] && usage "--wait applies to read only"
    [[ -n "$END_WAIT" && "$VERB" != stop ]] && usage "--end-wait applies to stop only"
    return 0
}

# take_text <text> — TEXT: ONE line. A prompt is one line (a newline would act as Enter mid-order), so control
# characters become spaces and runs of whitespace one space (read -a: no globbing); empty → usage.
take_text() {
    local w=(); read -r -a w <<< "${1//[[:cntrl:]]/ }"
    TEXT="${w[*]+${w[*]}}"
    [[ -n "$TEXT" ]] || usage "send needs non-empty text"
}
# take_line <text> — LINE for nudge --line (CFG-1768): the same one-line rule as take_text; empty → usage
take_line() {
    local w=(); read -r -a w <<< "${1//[[:cntrl:]]/ }"
    LINE="${w[*]+${w[*]}}"; HAS_LINE=1
    [[ -n "$LINE" ]] || usage "--line needs non-empty text"
}

# need_ordered <what> — the user's spoken yes, as words (E47): without them nothing runs (exit 3)
need_ordered() {
    [[ -n "${ORDERED//[[:space:]]/}" ]] && return 0
    die "$1 changes a session's state, which happens only on the user's spoken yes — pass --ordered \"<the user's words>\" (CFG-1028); nothing done" 3
}

# run_rs <args…> — remote-session.sh; RS_RC, RS_OUT (stdout), RS_ERR (stderr without its "remote-session: " prefix)
run_rs() {
    RS_RC=0; RS_OUT=$(bash "$FS_RS" "$@" 2> "$FS_TMP") || RS_RC=$?
    RS_ERR=$(sed 's/^remote-session: //' "$FS_TMP")
}
# pass_through — remote-session failed: its last message line, with its exit code (2 / 3 / 4; anything else is 4)
pass_through() {
    local msg; msg=$(grep -v '^$' <<< "$RS_ERR" | tail -1)
    [[ -n "$msg" ]] || msg="${RS_OUT:-remote-session exited $RS_RC with no message}"
    msg+="$FP_NOTE"   # the other machines that could not be asked (CFG-1731)
    case "$RS_RC" in 2|3|4) die "$msg" "$RS_RC" ;; *) die "$msg (remote-session exit $RS_RC)" 4 ;; esac
}

# ── sessions ─────────────────────────────────────────────────────────────────
# fs_load_sessions / fs_sessions (the live sessions, read once per call), fs_registry_row / fs_label (the registry, read
# once per call): fleet-session-list-lib.sh (CFG-1738: one python and one registry read per call, not one per session)
# fs_conf — FS_CONFIDENTIAL_ROOT / FS_CONFIDENTIAL_PARENT from the conf (`key=value` lines, # comments, ~ allowed); the env wins (D6)
fs_conf() {
    local k v
    [[ -f "$FS_CONF" ]] && while IFS='=' read -r k v; do
        k="${k//[[:space:]]/}"; v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
        case "$k" in confidential_root) FS_CONFIDENTIAL_ROOT="${v/#\~/$HOME}" ;; confidential_parent) FS_CONFIDENTIAL_PARENT="$v" ;; esac
    done < <(grep -v '^[[:space:]]*#' "$FS_CONF")
    [[ -z "${FLEET_SESSION_CONFIDENTIAL_ROOT:-}" ]] || FS_CONFIDENTIAL_ROOT="${FLEET_SESSION_CONFIDENTIAL_ROOT/#\~/$HOME}"
    [[ -z "${FLEET_SESSION_CONFIDENTIAL_PARENT:-}" ]] || FS_CONFIDENTIAL_PARENT="$FLEET_SESSION_CONFIDENTIAL_PARENT"
    FS_CONFIDENTIAL_ROOT="${FS_CONFIDENTIAL_ROOT%/}"
}
# fs_confidential <cwd> — 0 when the session belongs to the confidential family (D6): under confidential_root, or its registry project
# is confidential_parent or has it as Parent. Nothing configured → never.
fs_confidential() {
    local d r; d=$(sw_root "$1"); fs_load_registry   # loaded here, so the $(…) below reads the table (CFG-1738)
    [[ -n "$FS_CONFIDENTIAL_ROOT" ]] && [[ "$d" == "$FS_CONFIDENTIAL_ROOT" || "$d" == "$FS_CONFIDENTIAL_ROOT"/* ]] && return 0
    [[ -n "$FS_CONFIDENTIAL_PARENT" ]] || return 1
    r=$(fs_registry_row "$1"); [[ "${r%%|*}" == "$FS_CONFIDENTIAL_PARENT" || "${r#*|}" == "$FS_CONFIDENTIAL_PARENT" ]]
}
# fs_ctx <sessionId> — the statusline's context % for that session, when its sidecar exists (cheap; else nothing)
fs_ctx() {
    local f="$FS_SIDECARS/.context-budget-$1.json" js=""
    [[ -f "$f" ]] || return 0
    { IFS= read -r -d '' js < "$f"; } 2>/dev/null
    [[ "$js" =~ \"pct\"[[:space:]]*:[[:space:]]*([0-9]+) ]] && echo "${BASH_REMATCH[1]}"; return 0
}

# fs_resolve <project|pid> — FS_PID / FS_CWD of the ONE live session for <want>: a pid, or a name matching the
# session's registry project, its dir basename or ~/<name> (case-insensitive). FS_HITS = matches; else FS_REASON, 1.
fs_resolve() {
    local want="$1" pid cwd st sid hits=() where=() rows=()
    FS_PID="" FS_CWD="" FS_STATUS="" FS_SID="" FS_REASON="" FS_HITS=0
    fs_load_sessions
    while IFS='|' read -r pid cwd st sid; do
        [[ -n "$pid" ]] || continue
        if [[ "$want" =~ ^[0-9]+$ ]]; then [[ "$pid" == "$want" ]] || continue
        elif [[ "${cwd##*/}" != "$want" && "$cwd" != "$HOME/$want" ]]; then fs_label_into "$cwd"; [[ "$FS_LABEL" == "${want,,}" ]] || continue; fi
        hits+=("$pid"); where+=("$pid in $cwd"); rows+=("$cwd|$st|$sid")
    done <<< "$FS_ROWS"
    FS_HITS=${#hits[@]}
    (( FS_HITS == 1 )) && { FS_PID="${hits[0]}"; IFS='|' read -r FS_CWD FS_STATUS FS_SID <<< "${rows[0]}"; return 0; }
    if (( FS_HITS == 0 )); then FS_REASON="no live session for '$want'"
    else FS_REASON="'$want' has $FS_HITS live sessions ($(printf '%s; ' "${where[@]}")) — name a pid"; fi
    return 1
}

# fs_registry_name <word> — FS_NAME: the registry project <word> names, as af resolves it (exact ignoring case, else a
# unique prefix); else FS_REASON, 1
fs_registry_name() {
    local rows m
    FS_NAME="" FS_REASON=""
    [[ -f "$FS_REG" ]] && rows=$(REGISTRY="$FS_REG" parse_registry 2>/dev/null) || rows=""
    m=$(awk -F'|' -v w="$1" 'tolower($1) == tolower(w) { print $1; exit }' <<< "$rows")
    [[ -n "$m" ]] || m=$(awk -F'|' -v w="$1" 'index(tolower($1), tolower(w)) == 1 { print $1 }' <<< "$rows")
    [[ -n "$m" ]] || { FS_REASON="no project '$1' in the registry"; return 1; }
    [[ "$m" == *$'\n'* ]] && { FS_REASON="'$1' is a prefix of $(wc -l <<< "$m") projects ($(paste -sd, <<< "$m" | sed 's/,/, /g')) — name one"; return 1; }
    FS_NAME="$m"
}

# fs_wait_idle <pid> <seconds> — 0 once the session's record is not busy (idle, or waiting at a dialog); 1 on timeout
fs_wait_idle() {
    local end=$(( SECONDS + $2 ))
    while [[ "$(rs_session_field "$1" status)" == busy ]]; do
        (( SECONDS >= end )) && return 1
        sleep "$RS_POLL"
    done
}

# The reply judge FS_READ_PY and do_read: fleet-session-read-lib.sh (moved there at the 400-line limit, CFG-1451)

# ── verbs ────────────────────────────────────────────────────────────────────
do_list() {
    local pid cwd status sid ctx lines=()
    fs_load_sessions
    while IFS='|' read -r pid cwd status sid; do
        [[ -n "$pid" ]] || continue
        ctx=$(fs_ctx "$sid"); fs_label_into "$cwd"
        lines+=("$FS_LABEL: ${status:-unknown}, pid $pid${ctx:+, context $ctx %}$(sw_list_note "$cwd")")   # in a worktree: noted (CFG-1531)
    done <<< "$FS_ROWS"
    local far=(); mapfile -t far < <(fp_list)   # the other machines' sessions, "on <label>: …" (CFG-1731)
    (( ${#lines[@]} )) && printf '%s\n' "${lines[@]}" | sort
    (( ${#lines[@]} )) || [[ "${far[*]-}" == *", pid "* ]] || echo "no live sessions"
    (( ! ${#far[@]} )) || printf '%s\n' "${far[@]}"
}

do_start() {
    need_ordered start
    run_rs start "$TARGET" ${HOW[@]+"${HOW[@]}"} --then startup --ordered "$ORDERED"
    (( RS_RC == 0 )) || pass_through
    local pid="" how=submitted attach="" note; note=$(game_note_in "$RS_OUT")   # CFG-1398: headless by itself, or a failed check
    [[ "$RS_OUT" =~ new\ pid\ ([0-9]+) ]] && pid="${BASH_REMATCH[1]}"
    [[ "$RS_OUT" == *queued* ]] && how=queued
    [[ "$RS_OUT" =~ (tmux\ attach\ -t=[A-Za-z0-9_-]+) ]] && attach="${BASH_REMATCH[1]}"
    [[ -n "$pid" ]] || { echo "$RS_OUT"; return 0; }
    if (( HEADLESS )); then echo "started $TARGET headless (no window): pid $pid, startup $how — see it with: ${attach:-tmux attach}"
    else echo "started $TARGET: pid $pid, startup $how${note:+ — $note}"; fi
}

do_send() {
    need_ordered send
    run_rs "$TARGET" send "$TEXT" --ordered "$ORDERED"
    # none here: the machine where it runs (CFG-1731); "no live session" only when no machine has one
    if (( RS_RC == 2 )) && [[ "$RS_ERR" == *"no live claude session has project"* ]] && fp_reach send text="$TEXT" ordered="$ORDERED"; then
        fp_answer mark; return 0
    fi
    (( RS_RC == 0 )) || pass_through
    local pid=""; [[ "$RS_ERR" =~ pid\ ([0-9]+) ]] && pid="${BASH_REMATCH[1]}"
    if [[ "$RS_ERR" == *queued* ]]; then echo "queued in $TARGET (pid ${pid:-?}): it is busy, the line has not run yet"
    else echo "sent to $TARGET (pid ${pid:-?})"; fi
}

# do_nudge — CFG-1705 S4: wake an idle session with one fixed word (remote-session-nudge.sh: two writes, no clear, no wait); the line
# waits in its outbox for its hook; a refusal passes through at once. CFG-1768: with --line his whole line is typed as the prompt instead
do_nudge() {
    need_ordered nudge
    local extra=(); (( HAS_LINE )) && extra=(--line "$LINE")
    RS_RC=0; RS_OUT=$(bash "$FS_NUDGE" "$TARGET" --ordered "$ORDERED" ${extra[@]+"${extra[@]}"} 2> "$FS_TMP") || RS_RC=$?; RS_ERR=$(sed 's/^remote-session: //' "$FS_TMP")
    (( RS_RC == 0 )) || pass_through
    if (( HAS_LINE )); then echo "typed the line into $TARGET ($(grep -o 'pid [0-9]*' <<<"$RS_OUT" | head -1)) as its prompt"
    else echo "woke $TARGET ($(grep -o 'pid [0-9]*' <<<"$RS_OUT" | head -1)) with one word — its outbox holds the line"; fi
}

# do_show — CFG-1152: a session started with `start --headless` as one Windows Terminal tab attached to its tmux
# session fleet-<project>. Types nothing (no --ordered). Off WSL there is no tab to open: it names the attach command.
# FLEET_SESSION_SHOW_OPENER (tests) replaces the tab opener and receives "<project> tmux attach -t=<name>".
do_show() {
    fs_registry_name "$TARGET" || die "$FS_REASON" 2   # the name start used: the registry project, resolved as af does
    local name; name=$(headless_name "$FS_NAME")
    "$RS_TMUX" has-session -t="$name" 2>/dev/null \
        || die "no headless session $name — one is made by: fleet-session.sh start $TARGET --headless --ordered \"<words>\"" 2
    if [[ -n "${FLEET_SESSION_SHOW_OPENER:-}" ]]; then
        "$FLEET_SESSION_SHOW_OPENER" "$FS_NAME" "tmux attach -t=$name" || die "could not open a tab for $name — attach by hand: tmux attach -t=$name" 4
    elif rs_is_wsl; then
        env -C /mnt/c wt.exe -w 0 nt --title "$FS_NAME" --suppressApplicationTitle wsl.exe -- tmux attach -t="$name" </dev/null >/dev/null 2>&1 \
            || die "could not open a Windows Terminal tab — attach by hand: tmux attach -t=$name" 4
    else echo "$FS_NAME: headless session $name — attach it with: tmux attach -t=$name"; return 0; fi
    echo "showing $FS_NAME: a Windows Terminal tab attached to tmux session $name"
}

do_stop() {
    need_ordered stop
    local extra=(); [[ -z "$END_WAIT" ]] || extra=(--end-wait "$END_WAIT")
    run_rs "$TARGET" end-exit --ordered "$ORDERED" ${extra[@]+"${extra[@]}"}
    (( RS_RC == 0 )) || pass_through
    local pid=""; [[ "$RS_ERR" =~ pid\ ([0-9]+)\ gone ]] && pid="${BASH_REMATCH[1]}"
    echo "stopped $TARGET: pid ${pid:-?} gone"
}

# do_interrupt — CFG-1451: AFOS's session tab × clicked again while the session shuts down → remote-session.sh interrupt
# (the driver ended, the watcher cancelled, ONE Esc, the session told); its done line is the answer
do_interrupt() {
    need_ordered interrupt
    run_rs "$TARGET" interrupt --ordered "$ORDERED"
    (( RS_RC == 0 )) || pass_through
    local done; done=$(grep -v '^$' <<< "$RS_ERR" | tail -1)
    echo "interrupted $TARGET's shutdown: ${done#interrupt done: }"
}

# care_line — CARE_LINE: `care [<registry names>] [<50-90>]` from WORDS, each word checked before anything runs
care_line() {
    local w thr="" names=()
    for w in ${WORDS[@]+"${WORDS[@]}"}; do
        if [[ "$w" =~ ^[0-9]+$ ]]; then
            [[ -z "$thr" ]] || die "care on takes ONE restart threshold (got $thr and $w)" 2
            case "$w" in 5[0-9]|6[0-9]|7[0-9]|8[0-9]|90) thr="$w" ;; *) die "the restart threshold is 50-90 (got $w)" 2 ;; esac
        else fs_registry_name "$w" || die "$FS_REASON" 2; names+=("$FS_NAME"); fi
    done
    CARE_LINE="care${names[*]+ ${names[*]}}${thr:+ $thr}"
}

# do_care_on — the caretaker project's session (FS_CARETAKER: the config repo this script lives in, D7) becomes the
# caretaker: the care line goes to a live one (send), else one is started with it as its first line. Both are typing:
# --ordered required and passed through (E47, E54).
do_care_on() {
    need_ordered "care on"
    local CARE_LINE pid=""; care_line
    if fs_resolve "$FS_CARETAKER"; then
        run_rs "$FS_PID" send "$CARE_LINE" --ordered "$ORDERED"
        (( RS_RC == 0 )) || pass_through
        if [[ "$RS_ERR" == *queued* ]]; then echo "care line queued in $FS_CARETAKER (pid $FS_PID): $CARE_LINE"
        else echo "care line sent to $FS_CARETAKER (pid $FS_PID): $CARE_LINE"; fi
    else
        (( FS_HITS == 0 )) || die "$FS_REASON" 2
        run_rs start "$FS_CARETAKER" ${HOW[@]+"${HOW[@]}"} --then "$CARE_LINE" --ordered "$ORDERED"   # in game: no window (M2, CFG-1398)
        (( RS_RC == 0 )) || pass_through
        [[ "$RS_OUT" =~ new\ pid\ ([0-9]+) ]] && pid="${BASH_REMATCH[1]}"
        local note; note=$(game_note_in "$RS_OUT")
        echo "$FS_CARETAKER started (pid ${pid:-?}) with: $CARE_LINE${note:+ — $note}"
    fi
    # E58 (2026-11-26): "care on + AFK on" in one command, so the shift starts at once. Only after the care line
    # went: a refused line (above, exit) leaves AFK alone.
    if "$FS_AFD" afk on >/dev/null 2>"$FS_TMP"; then echo "AFK on: the shift starts now"
    else
        echo "AFK could not be switched on ($(tr '\n' ' ' < "$FS_TMP" | head -c 200)) — care is armed, the shift starts at the next afk" >&2
        exit 4
    fi
}

# do_care_off — care.sh off: ending caretaking is allowed from any session (lib-care.sh); the former caretaker is told
# by its tombstone. No typing, but a state change: --ordered required (E47) and logged to the gate log.
do_care_off() {
    need_ordered "care off"
    rs_gate_log "passed care-off → care.sh off caller=$PPID by=ordered words=\"$ORDERED\""
    local out rc=0; out=$(bash "$FS_CARE" off 2> "$FS_TMP") || rc=$?
    case "$rc" in
        0) echo "$out" ;;
        2) die "$(tr '\n' ' ' < "$FS_TMP")" 2 ;;
        *) die "care off did not run (care.sh exit $rc): $(tr '\n' ' ' < "$FS_TMP")" 4 ;;
    esac
}

# fs_care_lib — lib-care.sh (CARE_LIB, the repo copy beside this script, else the deployed one); 1 when none
fs_care_lib() {
    declare -F care_read >/dev/null 2>&1 && return 0
    { [[ -n "${CARE_LIB:-}" ]] && source "$CARE_LIB" 2>/dev/null; } \
        || source "$SCRIPT_DIR/../../global/hooks/lib-care.sh" 2>/dev/null || source "$HOME/.claude/hooks/lib-care.sh" 2>/dev/null
}
do_care_status() {
    fs_care_lib || die "lib-care.sh not found — cannot read the care state" 4
    care_paths
    care_read || { echo "care: off"; return 0; }
    local alive=gone afk=off
    care_alive "$CARE_OWNER" && alive=alive
    [[ -f "$CARE_AFK" ]] && afk=on
    echo "care: $CARE_STATE, caretaker $CARE_PROJECT pid $CARE_OWNER ($alive), threshold $CARE_THRESHOLD %, scope ${CARE_SCOPE:-every live session}, AFK $afk"
}

main() {
    parse_args "$@"
    FS_TMP=$(mktemp "${TMPDIR:-/tmp}/fleet-session.XXXXXX") || die "cannot create a temp file" 4
    trap 'rm -f "$FS_TMP"' EXIT
    case "$VERB" in
        list)  do_list ;;
        start) do_start ;;
        send)  do_send ;;
        nudge) do_nudge ;;
        read)  do_read ;;
        show)  do_show ;;
        stop)  do_stop ;;
        interrupt) do_interrupt ;;
        care)  case "$TARGET" in on) do_care_on ;; off) do_care_off ;; status) do_care_status ;; esac ;;
    esac
}

[[ "${BASH_SOURCE[0]}" == "$0" ]] || return 0
main "$@"
