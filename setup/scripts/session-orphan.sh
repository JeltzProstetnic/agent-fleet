#!/usr/bin/env bash
# session-orphan.sh — a fleet session its terminal left behind (CFG-1150).
#
# af runs Claude Code under script(1) for the terminal log. When the terminal goes (VS Code's terminal trash icon,
# a closed tab), script is hung up but util-linux script SURVIVES the hangup with no controlling terminal, and the
# Claude Code under it lives on, on script's own pty: invisible, holding the project. The next `af` then finds
# a live session in the project and could only offer a private copy (the user, 2026-11-29: "why dont we have an option to
# remove a stale lock and clean up the hung session"). This library lets af tell such an ORPHAN from a session that
# still has a terminal, and end it on the user's word.
#
# Orphan = a Claude Code process whose nearest script(1) ancestor has no controlling terminal (tty_nr 0 in
# /proc/<pid>/stat). A CC with no script above it (headless, SDK, tests) is never one: no terminal ≠ left behind.
# Linux /proc only; elsewhere nothing is ever an orphan.
#
# Needs session-lock.sh sourced first (_enumerate_pids, _pid_is_cc, _pid_cwd, _ppid_of, _pid_is_descendant_of).
# Test seams: SO_REMOTE_SESSION (path of remote-session.sh), SO_END_WAIT (seconds per signal step, default 10).

# _so_stat_field <pid> <n> — field n (n ≥ 3) of /proc/<pid>/stat, counted as proc(5) does; rc 1 unreadable
_so_stat_field() {
    local st; { read -r st < "/proc/$1/stat"; } 2>/dev/null || return 1
    st="${st##*) }"                      # comm may hold spaces and ')': fields 3… start after the LAST ') '
    local -a f; read -r -a f <<< "$st"
    [[ -n "${f[$(( $2 - 3 ))]:-}" ]] || return 1
    printf '%s\n' "${f[$(( $2 - 3 ))]}"
}

# session_is_orphan <cc pid> — rc 0 when its nearest script(1) ancestor has lost its terminal
session_is_orphan() {
    local p comm tty guard=0
    [[ -d "/proc/$1" ]] || return 1
    p="$(_ppid_of "$1")"
    while [[ -n "$p" && "$p" != 0 && "$p" != 1 && $guard -lt 40 ]]; do
        comm="$(cat "/proc/$p/comm" 2>/dev/null)" || return 1
        if [[ "$comm" == script ]]; then
            tty="$(_so_stat_field "$p" 7)" || return 1
            [[ "$tty" == 0 ]]; return
        fi
        p="$(_ppid_of "$p")"; guard=$((guard + 1))
    done
    return 1
}

# session_orphans <project dir> <exclude pid> — the live CC pids cwd'd in the project, space-separated, when EVERY
# one of them is an orphan (ending them frees the project); rc 1 when there is none, or one still has a terminal.
# <exclude pid> and its descendants are skipped, as in _project_has_live_cc.
session_orphans() {
    local target pids p cwd out=""
    target="$(realpath "$1" 2>/dev/null)" || target="$1"
    pids="$(_enumerate_pids)" || return 1
    for p in $pids; do
        [[ -n "${2:-}" ]] && _pid_is_descendant_of "$p" "$2" && continue
        _pid_is_cc "$p" || continue
        cwd="$(_pid_cwd "$p")" || continue
        [[ "$cwd" == "$target" ]] || continue
        session_is_orphan "$p" || return 1
        out+="$p "
    done
    [[ -n "$out" ]] || return 1
    printf '%s\n' "${out% }"
}

# _so_script_ancestor <pid> — the nearest script(1) ancestor's pid; rc 1 when there is none
_so_script_ancestor() {
    local p guard=0; p="$(_ppid_of "$1")"
    while [[ -n "$p" && "$p" != 0 && "$p" != 1 && $guard -lt 40 ]]; do
        [[ "$(cat "/proc/$p/comm" 2>/dev/null)" == script ]] && { printf '%s\n' "$p"; return 0; }
        p="$(_ppid_of "$p")"; guard=$((guard + 1))
    done
    return 1
}

# session_tmux_holder <project dir> <exclude pid> — "<tmux session>|<server socket>" when every live CC cwd'd in the
# project runs in ONE tmux session whose pane provably drives it (CFG-1152): the pane named by the CC's TMUX_PANE, on
# the server named by its TMUX, has as pane_tty the tty of the CC's script(1) ancestor (or the CC's own tty). A pane
# merely inherited by a process started from a tmux job does not count (the wrong-session hazard). rc 1 otherwise.
session_tmux_holder() {
    local target pids p cwd env pane sock ptty sp tty n name="" out=""
    command -v tmux >/dev/null 2>&1 || return 1
    target="$(realpath "$1" 2>/dev/null)" || target="$1"
    pids="$(_enumerate_pids)" || return 1
    for p in $pids; do
        [[ -n "${2:-}" ]] && _pid_is_descendant_of "$p" "$2" && continue
        _pid_is_cc "$p" || continue
        cwd="$(_pid_cwd "$p")" || continue
        [[ "$cwd" == "$target" ]] || continue
        # a print-mode CC (`claude -p`, a batch job's pane) is no session to attach a user to (Fable pass 3, m7)
        { tr '\0' '\n' < "/proc/$p/cmdline"; } 2>/dev/null | grep -qxE -- '-p|--print' && return 1
        env="$({ tr '\0' '\n' < "/proc/$p/environ"; } 2>/dev/null)"
        pane="$(sed -n 's/^TMUX_PANE=//p' <<< "$env" | head -1)"; sock="$(sed -n 's/^TMUX=//p' <<< "$env" | head -1)"
        sock="${sock%%,*}"
        [[ -n "$pane" && -S "$sock" ]] || return 1
        ptty="$(tmux -S "$sock" display -p -t "$pane" '#{pane_tty}' 2>/dev/null)" || return 1
        if sp="$(_so_script_ancestor "$p")"; then tty="$(readlink "/proc/$sp/fd/0" 2>/dev/null)"
        else tty="$(readlink "/proc/$p/fd/0" 2>/dev/null)"; fi
        [[ -n "$ptty" && "$ptty" == "$tty" ]] || return 1
        n="$(tmux -S "$sock" display -p -t "$pane" '#{session_name}' 2>/dev/null)" || return 1
        [[ -z "$name" || "$name|$sock" == "$out" ]] || return 1
        name="$n"; out="$n|$sock"
    done
    [[ -n "$out" ]] || return 1
    printf '%s\n' "$out"
}

_so_wait_gone() {   # <pid> <seconds>
    local i n=$(( ${2:-10} * 4 ))
    for (( i = 0; i < n; i++ )); do kill -0 "$1" 2>/dev/null || return 0; sleep 0.25; done
    ! kill -0 "$1" 2>/dev/null
}

# _so_still_orphan <pid> — the re-check before anything is typed or signalled (a reused pid, or a session that has
# a terminal again, is never touched)
_so_still_orphan() { _pid_is_cc "$1" && session_is_orphan "$1"; }

# _so_signal <pid> <SIG> — to the orphan's process group (CC is session leader on script's pty, as a closing
# terminal would reach it), re-checked right before the kill
_so_signal() {
    local pg; _so_still_orphan "$1" || return 1
    pg="$(_so_stat_field "$1" 5)" || pg="$1"
    kill "-$2" -- "-$pg" 2>/dev/null || kill "-$2" "$1" 2>/dev/null
}

# session_end_orphans <project> <the user's words> <pid>… — end each orphan: re-checked first (a session that is no
# longer an orphan, or no longer a CC, is refused and left alone); then a clean /exit through remote-session.sh —
# when /exit went in (rc 4: entered, the shutdown still running) it is waited for (SO_EXIT_GRACE, default 120 s)
# before any signal; then the hangup its terminal never delivered (SIGHUP to its process group); then SIGTERM.
# Never SIGKILL. rc 0 when all are gone, 1 when one was refused or survived (named on stderr).
session_end_orphans() {
    local project="${1:-}" words="${2:-}" pid rrc rs="${SO_REMOTE_SESSION:-$(dirname "${BASH_SOURCE[0]}")/remote-session.sh}"
    local wait="${SO_END_WAIT:-10}" grace="${SO_EXIT_GRACE:-120}" rc=0
    shift 2 2>/dev/null || return 1
    for pid in "$@"; do
        if ! _so_still_orphan "$pid"; then
            echo "  ✖ pid $pid is not a session left without a terminal (any more) — not touched." >&2; rc=1; continue
        fi
        if [[ -x "$rs" ]]; then
            echo "  Ending pid $pid with /exit (remote-session.sh)…" >&2
            rrc=0; timeout 120 bash "$rs" "$pid" exit --ordered "$words" --max-wait 90 >/dev/null 2>&1 || rrc=$?
            if (( rrc == 0 || rrc == 4 )) && _so_wait_gone "$pid" $(( rrc == 0 ? 2 : grace )); then
                echo "  ✓ pid $pid ended with /exit." >&2; continue
            fi
        fi
        echo "  Ending pid $pid with the hangup its closed terminal never delivered (SIGHUP)…" >&2
        _so_signal "$pid" HUP && _so_wait_gone "$pid" "$wait" && { echo "  ✓ pid $pid ended (hangup)." >&2; continue; }
        kill -0 "$pid" 2>/dev/null || { echo "  ✓ pid $pid ended." >&2; continue; }
        _so_signal "$pid" TERM && _so_wait_gone "$pid" "$wait" && { echo "  ✓ pid $pid ended (SIGTERM)." >&2; continue; }
        kill -0 "$pid" 2>/dev/null || { echo "  ✓ pid $pid ended." >&2; continue; }
        echo "  ✖ pid $pid ($project) is still running after a hangup and SIGTERM — not killed. End it by hand: kill -9 $pid" >&2
        rc=1
    done
    return $rc
}
