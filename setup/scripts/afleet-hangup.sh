#!/usr/bin/env bash
# afleet-hangup.sh — a closed terminal ends the af session, as it ends plain Claude Code (CFG-1150 part A,
# MG Q-1150-HUP "End with terminal").
#
# af runs Claude Code under script(1) for the terminal log. util-linux script survives its terminal's hangup and
# never passes it on, so a closed tab, a VS Code terminal's trash icon or a dropped SSH connection left the session
# running invisibly, holding the project (VS Code live test 2026-11-29). afleet_hangup_watch runs in the background
# beside script: when af's terminal goes — the kernel then detaches the controlling tty from every process of the
# session, this watcher included (tty_nr 0 in /proc/<pid>/stat) — it sends SIGHUP to the process group of script's
# child, the hangup a plain Claude Code would have received. Claude Code answers it with its graceful shutdown and
# runs its SessionEnd hooks as children in that group (rotation, deploy, commit — up to ~55 s), so nothing more goes
# to the group: only if Claude Code itself is still there after the exit grace (AFLEET_HANGUP_GRACE, default 120 s)
# does it alone get SIGTERM (Fable pass 2, docs/research/cfg1150-fable-review-2026-11-29.md). Never SIGKILL.
# It stands down at once when af has no controlling terminal at all (setsid, CI — nohup keeps the terminal, so a
# later close still ends the session), when script never appears, and it exits with script. Every signal is sent only
# while that pid is still script(1) in the process group recorded at start (pid reuse). A tmux pane, a VS Code window
# reload and a detached tmux client keep their terminal: nothing fires.
# Linux /proc only; elsewhere it stands down. Test seam: AFLEET_HANGUP_POLL (seconds between looks, default 2).

_ahw_stat() {   # <pid> <field n ≥ 3> — /proc/<pid>/stat field n, counted as proc(5) does
    local st; { read -r st < "/proc/$1/stat"; } 2>/dev/null || return 1
    st="${st##*) }"                       # comm may hold spaces and ')': fields 3… start after the LAST ') '
    local -a f; read -r -a f <<< "$st"
    [[ -n "${f[$(( $2 - 3 ))]:-}" ]] || return 1
    printf '%s\n' "${f[$(( $2 - 3 ))]}"
}

_ahw_children() { cat "/proc/$1/task/$1/children" 2>/dev/null; }

_ahw_script_of() {   # <af pid> — af's script(1) child
    local c; for c in $(_ahw_children "$1"); do
        [[ "$(cat "/proc/$c/comm" 2>/dev/null)" == script ]] && { printf '%s\n' "$c"; return 0; }
    done; return 1
}

# _ahw_still_script <pid> <pgrp> — rc 0 while <pid> is script(1) in process group <pgrp> (the one recorded when the
# watcher found it): a pid reused by a stranger within one poll is never signalled
_ahw_still_script() {
    [[ "$(cat "/proc/$1/comm" 2>/dev/null)" == script ]] && [[ "$(_ahw_stat "$1" 5)" == "$2" ]]
}

# _ahw_hangup <script pid> <its pgrp> — SIGHUP to each child's process group (Claude Code is session leader on
# script's pty), as the closed terminal would have sent; then wait the exit grace for its graceful shutdown and
# SessionEnd hooks; SIGTERM only to a child itself still there after it (never to the group, never SIGKILL)
_ahw_hangup() {
    local s="$1" pg0="$2" c pg i n
    _ahw_still_script "$s" "$pg0" || return 0
    for c in $(_ahw_children "$s"); do
        pg="$(_ahw_stat "$c" 5)" || pg="$c"
        kill -HUP -- "-$pg" 2>/dev/null || kill -HUP "$c" 2>/dev/null
    done
    n=$(( ${AFLEET_HANGUP_GRACE:-120} * 10 ))
    for (( i = 0; i < n; i++ )); do _ahw_still_script "$s" "$pg0" || return 0; sleep 0.1; done
    _ahw_still_script "$s" "$pg0" || return 0
    for c in $(_ahw_children "$s"); do kill -TERM "$c" 2>/dev/null; done
    return 0
}

# afleet_hangup_watch <af pid> — run in the background right before af starts script(1)
afleet_hangup_watch() {
    trap '' HUP                           # outlive the hangup that ends af's terminal: it is what this waits for
    local af="$1" poll="${AFLEET_HANGUP_POLL:-2}" me="$BASHPID" s="" pg0="" i tty
    tty="$(_ahw_stat "$me" 7)" || return 0
    [[ "$tty" != 0 ]] || return 0         # af has no terminal to lose: never read that as a hangup
    for (( i = 0; i < 300; i++ )); do     # script appears as af's child within moments
        s="$(_ahw_script_of "$af")" && break
        kill -0 "$af" 2>/dev/null || return 0
        sleep 0.1
    done
    [[ -n "$s" ]] || return 0
    pg0="$(_ahw_stat "$s" 5)" || return 0
    while _ahw_still_script "$s" "$pg0"; do
        tty="$(_ahw_stat "$me" 7)" || return 0
        if [[ "$tty" == 0 ]]; then _ahw_hangup "$s" "$pg0"; return 0; fi
        sleep "$poll"
    done
    return 0
}
