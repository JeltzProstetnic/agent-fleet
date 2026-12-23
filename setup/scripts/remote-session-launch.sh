#!/usr/bin/env bash
# remote-session-launch.sh — how remote-session.sh opens a NEW session: which project and dir (and whether that dir is a
# git checkout at all — start_dir_check, CFG-1699), window or headless, and the terminal (sourced; moved out of
# remote-session.sh at its 600-line limit, CFG-171). Needs rs_is_wsl / rs_tmux_pane
# (remote-session-lib.sh), parse_registry (afleet-lib.sh) and printf %q.
#
# Default (WSL): a Windows Terminal tab (afleet-nav's form), started from a Windows cwd, titled <project> with the
# application's own title suppressed (the user's choice, 2026-11-14). Windows Terminal always comes to the front — no wt flag stops it
# (research 2026-11-29: PR microsoft/terminal#20734 closed unmerged, issue #20692) — which threw a game out of
# exclusive fullscreen when a voice assistant started a session in game.
# HEADLESS=1 (--headless, CFG-1151): no window at all — `af` runs in a detached tmux session `fleet-<project>` on the
# default tmux server, attachable with `tmux attach -t=fleet-<project>`; works on any Linux with tmux, not only WSL.
# Neither --headless nor --window (WINDOW=1): headless BY ITSELF while a game or VR runs on the Windows host (launch_mode,
# CFG-1398: remote-session-game-lib.sh). RS_LAUNCH (tests) replaces the opener and receives "<dir> <af line>".
# Elsewhere without --headless: return 1 — the caller prints the af line for a human instead of guessing which terminal to open.
# A caller on the Z8 model (AFLEET_Z8_SESSION=1, exported by z8-session.sh — CFG-1530 follow-up 3, the owner: "sessions on
# the Z8 model must start their children on the Z8 model too"): the child goes through that launcher (z8_launch_cmd),
# always its own detached tmux session <project>-z8 (headless_name), never `af` on a Claude account; --window is set
# aside, --account refused, a missing launcher refused — no silent fallback. A normal caller sees none of this.

RS_LAUNCH_LIB_DIR="$(dirname "${BASH_SOURCE[0]}")"
# shellcheck source=remote-session-game-lib.sh
source "$RS_LAUNCH_LIB_DIR/remote-session-game-lib.sh"

# project_name <dir> — the registry's project name for <dir> (af resolves projects by that name, which
# can differ from the directory's), else the directory's basename.
project_name() {
    local reg="${RS_REGISTRY:-$SCRIPT_DIR/../../registry.md}" n=""
    [[ -f "$reg" ]] && n=$(awk -F'|' -v d="$1" -v h="$HOME" '/^\|/ && match($5, /`[^`]+`/) {
        p = substr($5, RSTART + 1, RLENGTH - 2); sub(/^~/, h, p); sub(/\/$/, "", p)
        if (p == d) { n = $2; gsub(/^ +| +$/, "", n); print n; exit } }' "$reg")
    echo "${n:-${1##*/}}"
}

# resolve_project <name> — PROJ_NAME / PROJ_DIR of the registry project <name>, resolved as af resolves
# it (afleet.sh resolve_project over afleet-lib.sh's parse_registry: an exact name ignoring case, else a
# unique prefix ignoring case). 1 no such project; 2 a prefix shared by several (RS_REASON lists them).
resolve_project() {
    local reg="${RS_REGISTRY:-$SCRIPT_DIR/../../registry.md}" rows m
    PROJ_NAME="" PROJ_DIR=""
    [[ -n "$1" && -f "$reg" ]] || return 1   # never let parse_registry run on a missing file: it would create one
    rows=$(REGISTRY="$reg" parse_registry 2>/dev/null)
    m=$(awk -F'|' -v w="$1" 'tolower($1) == tolower(w) { print; exit }' <<<"$rows")
    [[ -n "$m" ]] || m=$(awk -F'|' -v w="$1" 'index(tolower($1), tolower(w)) == 1' <<<"$rows")
    [[ -n "$m" ]] || return 1
    if [[ "$m" == *$'\n'* ]]; then
        RS_REASON="project prefix '$1' matches $(wc -l <<<"$m") registry projects ($(cut -d'|' -f1 <<<"$m" | paste -sd, | sed 's/,/, /g')) — name one"
        return 2
    fi
    PROJ_NAME="${m%%|*}"; PROJ_DIR="${m#*|}"; PROJ_DIR="${PROJ_DIR%/}"
}

# start_dir_check <project> <dir> [<caller pid> <caretaker marker> <ordered words>] — the dir a start would open must exist
# AND be a git checkout (.git there: a dir, or a linked worktree's file). Else 1 with RS_REASON the one refusal line: a
# missing dir as before; a dir without .git — a deployment copy, a plain folder (CFG-1699: a project's live
# deployment, 2026-12-22 23:24 — AFOS's start opened a session there whose startup ran git-sync-check into it; the session
# undid that, filed a bug and ended: a whole startup for nothing, "especially not under the caretaker") — names the dir, this
# machine and where registry.md lists the project (checkout_machines), or says that it names none, never a guess; during an
# active care shift the caretaker is told (rs_care_tell, the care ask dir) and the line says so.
start_dir_check() {
    local core where
    RS_REASON=""
    [[ -d "$2" ]] || { RS_REASON="project '$1': directory $2 does not exist on this machine — nothing done"; return 1; }
    in_checkout "$2" && return 0
    core="$2 on $(rs_host) is not a git checkout (no .git)"
    where=$(checkout_machines "$1"); where="${where:+registry.md lists it on: $where}"; where="${where:-registry.md names no machine with a checkout of it}"
    RS_REASON="project '$1': $core — nothing started; $where"
    declare -F rs_care_tell >/dev/null 2>&1 && RS_REASON+=$(rs_care_tell "$1" "start of $1 refused: $core; $where${5:+ (ordered: $5)}" "${3:-}" "${4:-}")
    return 1
}

# in_checkout <dir> — 0 when <dir> or a parent of it holds .git (a dir, or a linked worktree's file): a nested project inside
# its parent's checkout counts (registry: fleet-auditor = ~/cfg-agent-fleet/auditor, no .git of its own — review 2026-12-23)
in_checkout() {
    local d; d=$(cd "$1" 2>/dev/null && pwd -P) || return 1
    while :; do
        [[ -e "$d/.git" ]] && return 0
        [[ "$d" == / || -z "$d" ]] && return 1
        d="${d%/*}"; d="${d:-/}"
    done
}

# checkout_machines <project> — the Machines column of the project's registry row (RS_REGISTRY), verbatim: the fleet's own
# record of where it is checked out. setup/config/z8-projects.list is NOT read: it lists what SHOULD be checked out on the
# Z8 — a project whose Z8 dir is a live deployment included, the very dir this check refuses. Nothing when the row or the column is missing.
checkout_machines() {
    local reg="${RS_REGISTRY:-$SCRIPT_DIR/../../registry.md}"
    [[ -f "$reg" ]] || return 0
    awk -F'|' -v w="$1" '/^\|/ { n = $2; gsub(/^[ \t]+|[ \t]+$/, "", n)
        if (tolower(n) == tolower(w)) { m = (NF >= 8) ? $7 : ""; gsub(/^[ \t]+|[ \t]+$/, "", m); print m; exit } }' "$reg"
}

# rs_host — this machine's name as the fleet names it elsewhere (afleet-lib.sh's chain: `hostname` is not guaranteed, CFG-649)
rs_host() { hostname 2>/dev/null || uname -n 2>/dev/null || cat /proc/sys/kernel/hostname 2>/dev/null || echo "${HOSTNAME:-unknown}"; }

# launch_mode <project> [<pid>] — window or headless for a start (no pid) or the relaunch of <pid> (CFG-1398): --headless
# (HEADLESS=1) and --window (WINDOW=1) are the caller's and nothing is checked; a relaunched session that runs in its
# project's headless tmux session stays headless (M3, LAUNCH_KEPT=1); else game_check decides, and says what it decided.
launch_mode() {
    LAUNCH_KEPT=0 GAME_REASON="" GAME_FAILED=""
    if [[ -n "${AFLEET_Z8_SESSION:-}" ]]; then   # CFG-1530: a Z8 caller's child is the Z8 launcher's own tmux session — no window exists
        (( ${WINDOW:-0} )) && echo "remote-session: this session runs on the Z8 model, so its child runs in tmux $(headless_name "$1") — --window set aside" >&2
        HEADLESS=1 WINDOW=0; return 0
    fi
    (( ${HEADLESS:-0} || ${WINDOW:-0} )) && return 0
    if [[ -n "${2:-}" ]] && rs_in_headless "$2" "$1"; then HEADLESS=1 LAUNCH_KEPT=1; return 0; fi
    # a Linux box that is not WSL has no terminal this script can open (the Z8, 2026-12-21: "launch command: none on this
    # platform", the start refused): headless there, the only way a session starts on it
    if [[ -z "${RS_LAUNCH:-}" ]] && ! rs_is_wsl; then
        echo "remote-session: no terminal to open on this machine (not WSL) — starting headless in tmux $(headless_name "$1")" >&2
        HEADLESS=1; return 0
    fi
    game_check
    [[ -z "$GAME_REASON" ]] || echo "remote-session: game check: $GAME_REASON — starting headless, no window (--window forces one)" >&2
    [[ -z "$GAME_FAILED" ]] || echo "remote-session: game check: $GAME_FAILED — opening a window as before (--headless avoids it)" >&2
    return 0
}

# rs_in_headless <pid> <project> — rc 0 when the session runs in its project's headless tmux session fleet-<project>
# (a pane proven to drive it, rs_tmux_pane) — not the user's own tmux, not a window (Fable pass 3, M3)
rs_in_headless() {
    local pane; pane=$(rs_tmux_pane "$1") || return 1
    [[ -n "$pane" && "$("$RS_TMUX" display -p -t "$pane" '#{session_name}' 2>/dev/null)" == "$(headless_name "$2")" ]]
}

# headless_look — where a stalled headless start is: "it runs headless: tmux attach -t=<name> (last lines: …)" (M5)
headless_look() {
    local n last; n=$(headless_name "$PROJ_NAME")
    last=$("$RS_TMUX" capture-pane -p -t "=$n:" 2>/dev/null | grep -v '^[[:space:]]*$' | tail -3 | tr '\n' ' ' | tr -s ' ')
    printf 'it runs headless — look at it: tmux attach -t=%s%s' "$n" "${last:+ (its last lines: ${last% })}"
}

# headless_note — what the start/relaunch line says after "af --hotswap": "; on the Z8 model (z8-session): tmux attach
# -t=<project>-z8" for a Z8 caller (CFG-1530), "; <game reason>: started headless — attach with: tmux attach
# -t=fleet-<project>" (CFG-1398, game_note_in reads it back), "; <failed check>: opened a window as before",
# ", headless: tmux attach -t=fleet-<project>" for --headless or a kept headless session (CFG-1151), else nothing
headless_note() {
    local n; n=$(headless_name "$PROJ_NAME")
    if [[ -n "${AFLEET_Z8_SESSION:-}" ]]; then printf '; on the Z8 model (z8-session): tmux attach -t=%s' "$n"
    elif [[ -n "${GAME_REASON:-}" ]]; then printf '; %s: started headless — attach with: tmux attach -t=%s' "$GAME_REASON" "$n"
    elif [[ -n "${GAME_FAILED:-}" ]]; then printf '; %s: opened a window as before' "$GAME_FAILED"
    elif (( HEADLESS )); then printf ', headless: tmux attach -t=%s' "$n"; fi
    return 0
}

# headless_name <project> — the tmux session name: fleet-<project>, or <project>-z8 for a Z8 caller (the name z8-session.sh
# gives its session, so the taken check, the look and the note all mean that one), tmux-safe ([A-Za-z0-9_-]; '.' and ':'
# are forbidden in tmux session names and a session named with them never starts, knowledge/wsl-known-issues.md)
headless_name() {
    local n; if [[ -n "${AFLEET_Z8_SESSION:-}" ]]; then n="$1-z8"; else n="fleet-$1"; fi
    printf '%s\n' "${n//[^A-Za-z0-9_-]/-}"
}

# headless_taken <project> — rc 0 when a tmux session of that name already exists (exact match: -t= never prefixes)
headless_taken() { "$RS_TMUX" has-session -t="$(headless_name "$1")" 2>/dev/null; }

# headless_pane_cmd <af line> — the pane's command: a clean login environment, as `wsl.exe -- bash -l` gives the
# window path. A tmux session otherwise inherits the SERVER's environment, and a server started from a Claude Code
# Bash call carries CLAUDECODE, CLAUDE_CODE_CHILD_SESSION (Claude Code then runs as a child session), a dead session's
# ids and token, AFLEET_* and a dead WSL_INTEROP (Fable pass 3, B1). Kept from the CALLER: a short whitelist and PATH;
# a caller without Windows dirs on PATH (an `env -i` brain) gets the server's /mnt entries, else the system ones.
# WSL_INTEROP is left unset (interop then uses init's socket). TMUX, TMUX_PANE and TERM are the pane's OWN — tmux sets
# them for this command — so they pass the env -i, expanded at run time inside the pane, never the caller's values: without
# them session_tmux_holder (af's [a] attach) and remote-session's pane path cannot find the session (CFG-1152).
headless_pane_cmd() {
    local v p="${PATH:-/usr/local/bin:/usr/bin:/bin}" win="" args=()
    for v in HOME USER LOGNAME SHELL LANG LC_ALL LC_CTYPE DISPLAY WAYLAND_DISPLAY XDG_RUNTIME_DIR PULSE_SERVER \
             WSL_DISTRO_NAME WSLENV NAME HOSTTYPE; do
        [[ -n "${!v:-}" ]] && args+=("$v=${!v}")
    done
    if rs_is_wsl && [[ ":$p:" != *":/mnt/"* ]]; then
        win=$("$RS_TMUX" show-environment -g PATH 2>/dev/null | sed -n 's/^PATH=//p' | tr ':' '\n' | grep '^/mnt/' | paste -sd: -)
        [[ -n "$win" ]] || win="/mnt/c/WINDOWS/system32:/mnt/c/WINDOWS:/mnt/c/WINDOWS/System32/WindowsPowerShell/v1.0"
        p="$p:$win"
    fi
    args+=("PATH=$p" bash -l -c "$1")
    # shellcheck disable=SC2016  # expanded by the pane's shell, not here
    printf '%s ' 'env -i ${TMUX:+"TMUX=$TMUX"} ${TMUX_PANE:+"TMUX_PANE=$TMUX_PANE"} ${TERM:+"TERM=$TERM"}'
    printf '%q ' "${args[@]}"
}

# z8_launch_cmd <dir> <project> — launch_cmd for a caller on the Z8 model (AFLEET_Z8_SESSION, CFG-1530 follow-up 3): the
# child through the Z8 launcher (RS_Z8_LAUNCHER, default z8-session.sh beside this file; RS_LAUNCH replaces it in tests)
# as its own tmux session <project>-z8 in <dir> — never `af` on a Claude account. Refused (1, RS_REASON) with --account,
# which means nothing there, and when the launcher is missing: no silent fallback to a Claude-account child.
z8_launch_cmd() {
    local z="${RS_Z8_LAUNCHER:-$RS_LAUNCH_LIB_DIR/z8-session.sh}"
    AFCMD="afx z8-session $(printf %q "$2") --dir $(printf %q "$1")"; LAUNCH=()
    [[ -z "${ACCOUNT:-}" ]] || { RS_REASON="this session runs on the Z8 model, so its child does too — --account $ACCOUNT does not apply"; return 1; }
    [[ -f "$z" ]] || { RS_REASON="this session runs on the Z8 model, but the Z8 launcher $z is missing — no child on a Claude account instead"; return 1; }
    if [[ -n "${RS_LAUNCH:-}" ]]; then LAUNCH=($RS_LAUNCH "$1" "$AFCMD"); else LAUNCH=(bash "$z" "$2" --dir "$1"); fi
}

# launch_cmd <dir> <project> — AFCMD = the af line; LAUNCH = the command that opens it in <dir> (a Z8 caller: z8_launch_cmd)
launch_cmd() {
    RS_REASON=""
    if [[ -n "${AFLEET_Z8_SESSION:-}" ]]; then z8_launch_cmd "$1" "$2"; return; fi
    AFCMD="af --hotswap${ACCOUNT:+ --account $(printf %q "$ACCOUNT")} $(printf %q "$2")"
    if [[ -n "${RS_LAUNCH:-}" ]]; then LAUNCH=($RS_LAUNCH "$1" "$AFCMD")
    elif (( ${HEADLESS:-0} )); then
        LAUNCH=(setsid "$RS_TMUX" new-session -d -s "$(headless_name "$2")" -c "$1" "$(headless_pane_cmd "$AFCMD")")
    elif rs_is_wsl; then LAUNCH=(env -C /mnt/c wt.exe -w 0 nt --title "$2" --suppressApplicationTitle wsl.exe --cd "$1" -- bash -l -c "$AFCMD")
    else LAUNCH=(); return 1; fi
}

# launch_opener — the program LAUNCH runs: LAUNCH[0], past `env` and its options (-C <dir>, -u <var>, NAME=value)
# and past `setsid`
launch_opener() {
    local i=0
    if [[ "${LAUNCH[0]:-}" == env ]]; then
        i=1
        while (( i < ${#LAUNCH[@]} )); do
            case "${LAUNCH[$i]}" in -C|-u) i=$((i + 2)) ;; -*|*=*) i=$((i + 1)) ;; *) break ;; esac
        done
    fi
    [[ "${LAUNCH[$i]:-}" == setsid ]] && i=$((i + 1))
    printf '%s\n' "${LAUNCH[$i]:-}"
}

# launch_reachable — 0 when the opener resolves (on PATH, or an executable path); else 1 with RS_REASON one speakable
# line. CFG-1137: a headless caller without Windows interop (env -i: no /mnt/c dirs on PATH) used to get no answer at
# all — the opener failed and the start waited out --start-wait while the caller had already given up.
launch_reachable() {
    local op; op=$(launch_opener)
    command -v "$op" >/dev/null 2>&1 && return 0
    if (( ${HEADLESS:-0} )); then RS_REASON="cannot start a headless session: $(basename "${op:-?}") not found (install tmux)"
    else
        RS_REASON="cannot open a window: $(basename "${op:-?}") not reachable"
        [[ "$op" == *.exe ]] && RS_REASON+=" (no Windows interop here: the Windows dirs are not on PATH)"
    fi
    return 1
}
